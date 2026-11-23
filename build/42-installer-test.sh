#!/usr/bin/env bash
# tomos :: 42-installer-test.sh
#
# Boots the ISO with an empty target disk, drives tomos-installer in --auto
# mode over the serial console, then boots the installed system and captures
# screenshots of the branded GRUB menu and the desktop.
#
#   TOMOS_TEST_FIRMWARE=bios|uefi   boot both phases with that firmware (default
#                                   bios). uefi uses the OVMF build 09-qemu.sh
#                                   fetches into .tools and checks that the live
#                                   system and the installer really took the EFI
#                                   path.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
[ -f "$ISO" ] || { echo "no ISO at $ISO" >&2; exit 1; }

DIR="$WORK/installer-test"
rm -rf "$DIR"
mkdir -p "$DIR"
DISK="$DIR/target.img"
truncate -s 14G "$DISK"
# The password the installer sets and the greeter is later given. Override it to
# check a short password such as the live session's "neon".
PASS="${TOMOS_TEST_PASS:-tomos2026}"

FIRMWARE="${TOMOS_TEST_FIRMWARE:-bios}"
SECUREBOOT="${TOMOS_TEST_SECUREBOOT:-0}"
[ "$SECUREBOOT" = 0 ] || [ "$FIRMWARE" = uefi ] \
	|| { echo "TOMOS_TEST_SECUREBOOT=1 needs TOMOS_TEST_FIRMWARE=uefi" >&2; exit 1; }
OVMF_CODE=""
OVMF_VARS_SRC=""
case "$FIRMWARE" in
bios) ;;
uefi)
	if [ "$SECUREBOOT" = 1 ]; then
		# The image's ovmf package ships the pair with Microsoft's keys, so the
		# firmware enforces Secure Boot like a laptop: only a Microsoft-signed
		# first stage may start.
		OVMF_CODE="$ROOTFS/usr/share/OVMF/OVMF_CODE_4M.secboot.fd"
		OVMF_VARS_SRC="$ROOTFS/usr/share/OVMF/OVMF_VARS_4M.ms.fd"
		[ -f "$OVMF_CODE" ] && [ -f "$OVMF_VARS_SRC" ] \
			|| { echo "no OVMF secboot/MS-key firmware in the image: rebuild it with the ovmf package" >&2; exit 1; }
	else
		# 09-qemu.sh unpacks edk2-ovmf here.
		OVMF_CODE="$(find "$TOOLS" -name 'OVMF_CODE*.fd' ! -name '*secboot*' 2>/dev/null | head -1)"
		OVMF_VARS_SRC="$(find "$TOOLS" -name 'OVMF_VARS*.fd' 2>/dev/null | head -1)"
		[ -n "$OVMF_CODE" ] && [ -n "$OVMF_VARS_SRC" ] \
			|| { echo "no OVMF firmware under $TOOLS: run build/09-qemu.sh first" >&2; exit 1; }
	fi
	# The VARS pflash file holds the boot entries: the install writes the "tomos"
	# one there, so the boot phase must reuse the same writable copy.
	cp -f "$OVMF_VARS_SRC" "$DIR/OVMF_VARS.fd"
	;;
*) echo "TOMOS_TEST_FIRMWARE must be bios or uefi" >&2; exit 1 ;;
esac

say "install phase: booting live ISO under $FIRMWARE with target disk"
SERIAL_LOG="$DIR/install-serial.log"
SERIAL_SOCK="$DIR/install-serial.sock"
rm -f "$SERIAL_SOCK"
python3 - "$ISO" "$DISK" "$SERIAL_LOG" "$TOOLS/bin/qemu-system-x86_64" "$SERIAL_SOCK" "$PASS" "$FIRMWARE" "$OVMF_CODE" "$DIR/OVMF_VARS.fd" "$SECUREBOOT" <<-'PY'
	import base64, json, os, re, select, socket, subprocess, sys, time

	iso, disk, log_path, qemu, ser_sock, user_pass, firmware, ovmf_code, ovmf_vars, secureboot = sys.argv[1:11]
	# 2 GB keeps the install VM friendly to small hosts; both QEMUs at once used
	# to get OOM-killed on a 7 GB machine.
	if firmware == "uefi":
	    # q35 with the OVMF code/vars pair, so the live system sees /sys/firmware/efi
	    # and the installer writes the EFI loader and a "tomos" NVRAM entry.
	    # Secure Boot is only enforced with SMM on and the pflash marked secure.
	    machine = "q35,smm=on" if secureboot == "1" else "q35"
	    firmware_args = ["-machine", machine,
	                     "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_code}",
	                     "-drive", f"if=pflash,format=raw,file={ovmf_vars}"]
	    if secureboot == "1":
	        firmware_args += ["-global", "driver=cfi.pflash01,property=secure,value=on"]
	else:
	    firmware_args = ["-machine", "pc"]
	cmd = [qemu, "-enable-kvm", "-cpu", "host", "-m", os.environ.get("TOMOS_TEST_MEM", "2048"), "-smp", "4",
	       *firmware_args,
	       "-drive", f"file={iso},media=cdrom,readonly=on",
	       "-drive", f"file={disk},format=raw,if=ide",
	       "-boot", "d", "-no-reboot", "-display", "none", "-monitor", "none",
	       "-serial", f"unix:{ser_sock},server,nowait", "-nic", "user,model=e1000"]

	# `-serial pty` announces its device on stdout, so parsing stderr never found
	# it; a named Unix socket is deterministic to attach to and keeps a log.
	qlog = open(os.path.join(os.path.dirname(disk), "install-qemu.log"), "wb")
	proc = subprocess.Popen(cmd, stdout=qlog, stderr=subprocess.STDOUT)
	sock = None
	deadline = time.time() + 30
	while time.time() < deadline:
	    try:
	        s = socket.socket(socket.AF_UNIX)
	        s.connect(ser_sock)
	        sock = s
	        break
	    except OSError:
	        try:
	            s.close()
	        except Exception:
	            pass
	        time.sleep(0.2)
	if sock is None:
	    print("serial socket never appeared", flush=True)
	    proc.kill()
	    sys.exit(1)
	log = open(log_path, "wb")
	state = {"buf": b""}

	def read_until(pattern, timeout):
	    end = time.time() + timeout
	    rx = re.compile(pattern.encode() if isinstance(pattern, str) else pattern)
	    while time.time() < end:
	        r, _, _ = select.select([sock], [], [], 1.0)
	        if r:
	            try:
	                data = sock.recv(65536)
	            except OSError:
	                break
	            if not data:
	                break
	            state["buf"] += data
	            log.write(data)
	            log.flush()
	            if rx.search(state["buf"]):
	                return True
	        if proc.poll() is not None:
	            return False
	    return False

	def send(text, wait=0.4):
	    sock.sendall(text.encode())
	    time.sleep(wait)

	def wait_for_installer(mark, timeout):
	    """Returns once the installer is visibly running, or says why it is not.
	    Only output received after `mark` counts: boot messages may contain
	    'ERROR' and must not be mistaken for an installer failure."""
	    end = time.time() + timeout
	    # The backend prints one JSON event per line (src/events.rs), so a start is
	    # a step/progress event and a failure is an error event.
	    fail_rx = re.compile(rb'"type":"error"|command not found|No such file or directory|Permission denied|Failed to open display')
	    run_rx = re.compile(rb'"type":"(step|progress)"')
	    while time.time() < end:
	        r, _, _ = select.select([sock], [], [], 1.0)
	        if r:
	            try:
	                data = sock.recv(65536)
	            except OSError:
	                return "serial socket closed"
	            if not data:
	                return "serial socket closed"
	            state["buf"] += data
	            log.write(data)
	            log.flush()
	            if fail_rx.search(state["buf"][mark:]):
	                return "installer command failed"
	            if run_rx.search(state["buf"][mark:]):
	                return "started"
	        if proc.poll() is not None:
	            return "qemu exited"
	    return "installer never started"

	print("waiting for login prompt", flush=True)
	if not read_until(r"tomos login:", 300):
	    print("no login prompt", flush=True)
	    proc.kill()
	    sys.exit(1)
	send("tomos\n")
	read_until(r"Password:", 30)
	send("neon\n")
	read_until(r"[$#] ", 60)

	print("running installer", flush=True)
	# -S keeps the harness working even if the image's NOPASSWD rule regresses;
	# TOMOS_INSTALLER_CMD can swap in a traced or log-dumping run.
	plan = {
	    "storage": {"mode": "erase", "disk": "/dev/sda"},
	    "filesystem": "ext4",
	    "swap_mib": 2048,
	    "locale": "en_GB.UTF-8",
	    "keyboard": {"layout": "gb", "variant": ""},
	    "timezone": "Europe/London",
	    "hostname": "tomos",
	    "user": {"full_name": "Tom", "username": "tomos", "password": user_pass, "autologin": False},
	}
	b64 = base64.b64encode(json.dumps(plan, separators=(",", ":")).encode()).decode()
	cmd = os.environ.get(
	    "TOMOS_INSTALLER_CMD",
	    "echo neon | sudo -S sh -c 'echo %s | base64 -d | tomos-installer backend'" % b64)
	mark = len(state["buf"])
	send(cmd + "\n", 1.0)
	# Fail fast when the installer never starts (missing sudo, missing binary,
	# rejected arguments) instead of sitting out the whole install timeout.
	verdict = wait_for_installer(mark, 180)
	if verdict != "started":
	    print(state["buf"][-1500:].decode(errors="replace"))
	    print("install failed: %s" % verdict, flush=True)
	    proc.kill()
	    sys.exit(3)
	if not read_until(r'"type":"done"|"type":"error"', 1500):
	    print(state["buf"][-1500:].decode(errors="replace"))
	    print("install failed: installer did not finish", flush=True)
	    proc.kill()
	    sys.exit(2)
	tail = state["buf"][-1500:].decode(errors="replace")
	print(tail)
	if '"type":"error"' in tail or "Failed to open display" in tail:
	    proc.kill()
	    sys.exit(2)
	# The backend exits when it is done; stop the live VM and reap it. A graceful
	# poweroff can outlast the disk lock, which would make the boot phase fail.
	try:
	    proc.kill()
	    proc.wait(timeout=60)
	except subprocess.TimeoutExpired:
	    pass
	time.sleep(3)
	print("install finished", flush=True)
PY

if [ "$FIRMWARE" = uefi ]; then
	grep -q 'boot mode: UEFI' "$SERIAL_LOG" \
		|| { echo "the live system did not come up in UEFI mode: OVMF booted something else" >&2; exit 3; }
	grep -q -- '--target=x86_64-efi' "$SERIAL_LOG" \
		|| { echo "the install never ran the EFI grub-install" >&2; exit 3; }
fi
if [ "$SECUREBOOT" = 1 ]; then
	grep -q 'secure boot: enabled' "$SERIAL_LOG" \
		|| { echo "the live system did not report Secure Boot as enabled" >&2; exit 3; }
	grep -q -- '--uefi-secure-boot' "$SERIAL_LOG" \
		|| { echo "the install did not use the shim + signed-GRUB chain" >&2; exit 3; }
fi

if [ "${TOMOS_TEST_INSTALL_ONLY:-0}" = 1 ]; then
	say "install-only run finished"
	exit 0
fi

say "boot phase: starting the installed disk under $FIRMWARE"
SHOTS="$DIR/shots"
mkdir -p "$SHOTS"
SOCK="$DIR/monitor.sock"
# Same VARS file as the install: the "tomos" entry the installer added is in it,
# so the firmware finds the disk's GRUB without us guessing a boot order.
MACHINE=(-machine pc)
if [ "$FIRMWARE" = uefi ]; then
	if [ "$SECUREBOOT" = 1 ]; then
		MACHINE=(-machine q35,smm=on
			-global driver=cfi.pflash01,property=secure,value=on
			-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
			-drive "if=pflash,format=raw,file=$DIR/OVMF_VARS.fd")
	else
		MACHINE=(-machine q35
			-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
			-drive "if=pflash,format=raw,file=$DIR/OVMF_VARS.fd")
	fi
fi
qemu-system-x86_64 -enable-kvm -cpu host -m "${TOMOS_TEST_MEM:-2048}" -smp 4 "${MACHINE[@]}" \
	-drive "file=$DISK,format=raw,if=ide" -boot c -no-reboot \
	-device VGA -display none -monitor "unix:$SOCK,server,nowait" \
	-serial "file:$DIR/installed-serial.log" -nic user,model=e1000 \
	> "$DIR/installed-qemu.out" 2>&1 &
QPID=$!
trap 'kill $QPID 2>/dev/null || true' EXIT

snap() {
	python3 - "$SOCK" "$1" <<-'PY'
		import socket, sys, time
		sock, out = sys.argv[1], sys.argv[2]
		for _ in range(50):
		    try:
		        s = socket.socket(socket.AF_UNIX); s.connect(sock); break
		    except OSError:
		        time.sleep(0.2)
		else:
		    sys.exit(1)
		time.sleep(0.2)
		s.sendall(("screendump %s\n" % out).encode())
		time.sleep(1.2)
		try: s.recv(65536)
		except Exception: pass
		s.close()
	PY
}

# type at the greeter: the username typed in TOMOS_TEST_USER, then the password
# given to the installer, then let the desktop come up
sendkeys() {
	python3 - "$SOCK" "$@" <<-'PY'
		import socket, sys, time
		sock, keys = sys.argv[1], sys.argv[2:]
		for _ in range(50):
		    try:
		        s = socket.socket(socket.AF_UNIX); s.connect(sock); break
		    except OSError:
		        time.sleep(0.2)
		else:
		    sys.exit(1)
		for k in keys:
		    s.sendall(("sendkey %s\n" % k).encode())
		    time.sleep(0.15)
		time.sleep(0.5)
		s.close()
	PY
}

ppm2png() {
	python3 - "$1" "$2" <<-'PY'
		import struct, sys, zlib
		src, dst = sys.argv[1], sys.argv[2]
		data = open(src, "rb").read()
		parts = data.split(b"\n", 3)
		w, h = map(int, parts[1].split())
		raw = parts[3]
		rows = bytearray()
		for y in range(h):
		    rows += b"\x00" + raw[y * w * 3:(y + 1) * w * 3]
		def chunk(tag, payload):
		    return (struct.pack(">I", len(payload)) + tag + payload
		            + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF))
		png = b"\x89PNG\r\n\x1a\n"
		png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
		png += chunk(b"IDAT", zlib.compress(bytes(rows), 6))
		png += chunk(b"IEND", b"")
		open(dst, "wb").write(png)
	PY
}

shoot() {
	snap "$SHOTS/frame.$1.ppm" || true
	if [ -f "$SHOTS/frame.$1.ppm" ]; then
		ppm2png "$SHOTS/frame.$1.ppm" "$SHOTS/frame.$1.png"
		say "captured $1"
	fi
}

# colours, brightness and a greeter marker. The marker counts near-white pixels
# in the bottom-left corner, where ly prints "ly version 1.5.0"; firmware, GRUB
# and the plymouth splash never draw anything white there, and the installed
# system has no serial console to wait on.
frame_stats() {
	python3 - "$1" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
parts = data.split(b"\n", 3)
w, h = map(int, parts[1].split())
px = parts[3][:w * h * 3]
cols, lum, n, corner = set(), 0.0, 0, 0
for i in range(0, w * h, 37):
    r, g, b = px[3 * i:3 * i + 3]
    cols.add((r >> 4, g >> 4, b >> 4))
    lum += (r + g + b) / 3.0
    n += 1
for y in range(max(0, h - 60), h):
    for x in range(0, min(360, w)):
        i = y * w + x
        r, g, b = px[3 * i:3 * i + 3]
        if r >= 190 and g >= 190 and b >= 190:
            corner += 1
print("%d %.1f %d" % (len(cols), lum / max(n, 1), corner))
PY
}

sleep 6; shoot 06
sleep 8; shoot 14

# Wait for the display manager before typing: ly draws on its own VT, so keys
# sent too early land on the boot console instead of the login prompt. Its
# "ly version" text is the marker; OVMF is just slower to get there, which the
# polling absorbs.
say "waiting for the ly login screen"
greeted=0
for _ in $(seq 1 36); do
	sleep 5
	snap "$SHOTS/frame.wait.ppm" || true
	if [ -f "$SHOTS/frame.wait.ppm" ]; then
		stats="$(frame_stats "$SHOTS/frame.wait.ppm" 2>/dev/null || echo '0 0 0')"
		read -r colours mean corner <<<"$stats"
		if [ "${corner:-0}" -ge 100 ]; then
			greeted=1
			break
		fi
	fi
done
if [ "$greeted" != 1 ]; then
	warn "no login screen appeared under $FIRMWARE within 180 s"
	warn "screenshots: $SHOTS"
	exit 4
fi
shoot greeter

# ly opens with the username field focused (default_input = login), Tab moves to
# the password field and Enter signs in; the session checkbox is left alone so
# ly launches the first Wayland session, Hyprland.
say "typing the username at the ly login screen"
# ly pre-fills the login field, so empty it before typing
sendkeys backspace backspace backspace backspace backspace backspace backspace backspace backspace backspace || true
sendkeys t o m o s || true
sleep 1
sendkeys tab || true
sleep 1
shoot prompt
say "typing the password at the ly login screen"
PASSKEYS=""
for c in $(printf '%s' "$PASS" | fold -w1); do
	PASSKEYS="$PASSKEYS $c"
done
sendkeys $PASSKEYS || true
sendkeys ret || true
sleep 25
shoot desktop

STATS="$(frame_stats "$SHOTS/frame.desktop.ppm" 2>/dev/null || echo '0 0 0')"
read -r COLOURS MEAN CORNER <<<"$STATS"
say "desktop frame: $COLOURS colours, brightness $MEAN"
if [ "${COLOURS:-0}" -lt 120 ] || ! awk "BEGIN{exit !(${MEAN:-0} > 14)}"; then
	warn "the desktop never appeared under $FIRMWARE"
	warn "screenshots: $SHOTS"
	exit 4
fi

say "PASS ($FIRMWARE): install, boot and the sign-in all reached the desktop"
say "screenshots in $SHOTS"
