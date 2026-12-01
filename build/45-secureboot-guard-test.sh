#!/usr/bin/env bash
# tomos :: 45-secureboot-guard-test.sh
#
# Boots the live ISO under OVMF with Microsoft's keys and SMM enforcement, then
# runs the backend on a manual encrypted plan. The signed GRUB cannot read a
# /boot that lives inside LUKS2/LVM, so the backend must refuse that layout
# before its first step runs instead of writing an unbootable system.
#
# A second plan, identical but unencrypted, must get past the guard and reach
# the preflight step: a guard that refused everything would fail that check.
# No disk is attached, so the control's only failure can be the missing
# /dev/sda, which proves it got past the guard to it.
#
#   TOMOS_TEST_MEM=3072            VM memory in MiB (default 3072)
#   TOMOS_TEST_LIVE_PASS=neon      the live session's password
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
[ -f "$ISO" ] || { echo "no ISO at $ISO" >&2; exit 1; }

# The image's ovmf package ships the pair with Microsoft's keys, so the firmware
# enforces Secure Boot like a laptop: only a Microsoft-signed first stage starts.
OVMF_CODE="$ROOTFS/usr/share/OVMF/OVMF_CODE_4M.secboot.fd"
OVMF_VARS_SRC="$ROOTFS/usr/share/OVMF/OVMF_VARS_4M.ms.fd"
[ -f "$OVMF_CODE" ] && [ -f "$OVMF_VARS_SRC" ] \
	|| { echo "no OVMF secboot/MS-key firmware in the image: rebuild it with the ovmf package" >&2; exit 1; }

DIR="$WORK/secureboot-guard-test"
rm -rf "$DIR"
mkdir -p "$DIR"
cp -f "$OVMF_VARS_SRC" "$DIR/OVMF_VARS.fd"

say "booting the live ISO under OVMF with Microsoft's keys"
python3 - "$ISO" "$OVMF_CODE" "$DIR/OVMF_VARS.fd" "$DIR" \
	"${TOMOS_TEST_MEM:-3072}" "${TOMOS_TEST_LIVE_PASS:-neon}" <<-'PY'
	import base64, json, os, re, select, socket, subprocess, sys, time

	iso, ovmf_code, ovmf_vars, out_dir, mem, live_pass = sys.argv[1:7]
	ser_sock = os.path.join(out_dir, "serial.sock")

	cmd = ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-m", mem, "-smp", "4",
	       "-machine", "q35,smm=on",
	       "-global", "driver=cfi.pflash01,property=secure,value=on",
	       "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_code}",
	       "-drive", f"if=pflash,format=raw,file={ovmf_vars}",
	       "-drive", f"file={iso},media=cdrom,readonly=on",
	       "-boot", "d", "-no-reboot", "-display", "none", "-monitor", "none",
	       "-serial", f"unix:{ser_sock},server,nowait"]
	qlog = open(os.path.join(out_dir, "qemu.log"), "wb")
	proc = subprocess.Popen(cmd, stdout=qlog, stderr=subprocess.STDOUT)

	try:
	    sock = None
	    deadline = time.time() + 30
	    while time.time() < deadline:
	        try:
	            s = socket.socket(socket.AF_UNIX)
	            s.connect(ser_sock)
	            sock = s
	            break
	        except OSError:
	            time.sleep(0.2)
	    if sock is None:
	        sys.exit("serial socket never appeared")

	    log = open(os.path.join(out_dir, "serial.log"), "wb")
	    buf = bytearray()

	    def read_until(pattern, timeout):
	        end = time.time() + timeout
	        rx = re.compile(pattern.encode())
	        while time.time() < end:
	            r, _, _ = select.select([sock], [], [], 1.0)
	            if r:
	                try:
	                    data = sock.recv(65536)
	                except OSError:
	                    return False
	                if not data:
	                    return False
	                buf.extend(data)
	                log.write(data)
	                log.flush()
	                if rx.search(bytes(buf)):
	                    return True
	            if proc.poll() is not None:
	                return False
	        return False

	    def send(text):
	        sock.sendall(text.encode())
	        time.sleep(0.6)

	    def phase(name, command, done_rx, timeout=240):
	        """Runs one command on the serial console and keeps its output."""
	        mark = len(buf)
	        send(command + "\n")
	        time.sleep(0.4)
	        finished = read_until(done_rx, timeout)
	        open(os.path.join(out_dir, name + ".out"), "wb").write(bytes(buf[mark:]))
	        if finished:
	            return
	        print(bytes(buf[-2000:]).decode(errors="replace"), file=sys.stderr)
	        sys.exit(f"{name}: the run never finished")

	    if not read_until(r"tomos login:|login:", 420):
	        sys.exit("the live system never offered a login prompt")
	    send("tomos\n")
	    read_until(r"Password:", 60)
	    send(live_pass + "\n")
	    if not read_until(r"[$#] ", 120):
	        sys.exit("could not log in to the live session")

	    plan = {
	        "storage": {"mode": "manual", "root": "/dev/sda5", "esp": "/dev/sda1", "disk": "/dev/sda"},
	        "locale": "en_GB.UTF-8",
	        "keyboard": {"layout": "gb", "variant": ""},
	        "timezone": "Europe/London",
	        "hostname": "tomos",
	        "user": {"full_name": "Tom", "username": "tomos", "password": "tomos2026", "autologin": False},
	        "crypt": {"passphrase": "tomos-luks-2026"},
	        "lvm": True,
	    }

	    def backend(p):
	        b64 = base64.b64encode(json.dumps(p, separators=(",", ":")).encode()).decode()
	        # -S keeps this working if the image's NOPASSWD rule regresses.
	        return f"echo {live_pass} | sudo -S sh -c 'echo {b64} | base64 -d | tomos-installer backend'"

	    # The marker is computed, so the echoed command line cannot match it.
	    phase("efivar", "od -An -tu1 /sys/firmware/efi/efivars/"
	                   "SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c; echo EFIVAR-$((20+2))",
	          r"EFIVAR-22\r?\n", 60)
	    phase("guard", backend(plan) + "; echo GUARD_EXIT=$?", r"GUARD_EXIT=[0-9]")
	    phase("control", backend({**plan, "crypt": None}) + "; echo PLAIN_EXIT=$?", r"PLAIN_EXIT=[0-9]")
	finally:
	    proc.kill()
	    try:
	        proc.wait(timeout=60)
	    except subprocess.TimeoutExpired:
	        pass
PY

expect() { grep -Eq "$1" "$2" || fail "$3"; }
absent() { ! grep -Eq "$1" "$2" || fail "$3"; }
fail() {
	warn "$1"
	warn "logs in $DIR"
	exit 1
}

# Enforcing is a precondition: firmware that is not enforcing proves nothing.
# The od line arrives behind the shell's OSC 3008 marker, so it is not anchored.
expect '6[[:space:]]+0[[:space:]]+0[[:space:]]+0[[:space:]]+1' "$DIR/efivar.out" \
	"the SecureBoot efivar does not read as enforced (want 6 0 0 0 1)"
say "firmware is enforcing Secure Boot (SecureBoot efivar 6 0 0 0 1)"

expect '"type":"error"' "$DIR/guard.out" "the manual encrypted plan was not refused"
expect 'Secure Boot is on' "$DIR/guard.out" "the refusal does not mention Secure Boot"
expect 'GUARD_EXIT=2' "$DIR/guard.out" "the refusal did not exit 2"
absent '"type":"step"' "$DIR/guard.out" "the refusal came after a step had started"
say "the manual encrypted plan was refused before any step (exit 2)"

absent 'Secure Boot is on' "$DIR/control.out" "the unencrypted control was refused too: the guard is too broad"
expect '"type":"step"' "$DIR/control.out" "the unencrypted control never reached a step"
expect '/dev/sda is not a disk' "$DIR/control.out" "the unencrypted control did not stop at preflight"
say "the unencrypted control passed the guard and stopped at preflight"

say "PASS: under enforced Secure Boot the backend refuses a manual encrypted install before any step runs"
say "logs in $DIR"
