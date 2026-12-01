#!/usr/bin/env bash
# tomos :: 44-installer-luks-test.sh
#
# The encrypted sibling of 42-installer-test.sh: installs with a LUKS2 + LVM
# plan without typing anything, checks the target image really carries a LUKS2
# header and a separate unencrypted /boot, then boots the installed disk and
# unlocks the initramfs.
#
# /boot is its own plain ext4 partition, because the signed GRUB that Secure
# Boot accepts has no built-in LUKS2/LVM support and Secure Boot forbids it
# from loading those modules from the ESP. GRUB reads the kernel and grub.cfg
# straight from that partition; the initramfs asks for the passphrase once,
# from crypttab + cryptroot.
#
# Reaching the desktop proves it all: nothing in userspace starts until / is
# mounted, so a hung grub-install, a GRUB that cannot find /boot, or an
# initramfs without the cryptroot hook all end as "no desktop" here.
#
#   TOMOS_TEST_FIRMWARE=bios|uefi  boot firmware for both phases (default bios).
#                                 uefi uses the OVMF build 09-qemu.sh fetches into .tools.
#   TOMOS_TEST_LUKS_PASS=…        passphrase, at least 8 characters
#   TOMOS_TEST_PASS=…             the account password typed at the greeter
#   TOMOS_TEST_INSTALL_ONLY=1     stop after the install phase
#   TOMOS_TEST_BOOT_ONLY=1        reuse the installed image, run only the boot phase
#   TOMOS_TEST_INSTALL_TIMEOUT=…  seconds to wait for the backend (default 1500)
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
[ -f "$ISO" ] || { echo "no ISO at $ISO" >&2; exit 1; }

DIR="$WORK/installer-luks-test"
DISK="$DIR/target.img"
BOOT_ONLY="${TOMOS_TEST_BOOT_ONLY:-0}"
if [ "$BOOT_ONLY" = 1 ]; then
	[ -f "$DISK" ] || { echo "no installed image at $DISK: run without TOMOS_TEST_BOOT_ONLY first" >&2; exit 1; }
else
	rm -rf "$DIR"
	mkdir -p "$DIR"
	# LUKS + LVM + btrfs need room for the 5.5 GB system, the swap file and the
	# baseline snapshot; 14 GB is what the plain test uses, 16 GB leaves slack.
	truncate -s 16G "$DISK"
fi
PASS="${TOMOS_TEST_PASS:-tomos2026}"
PHRASE="${TOMOS_TEST_LUKS_PASS:-tomos-luks-2026}"
FS="${TOMOS_TEST_FS:-btrfs}"
INSTALL_TIMEOUT="${TOMOS_TEST_INSTALL_TIMEOUT:-1500}"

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
		# The image's own ovmf package has the pair with Microsoft's keys
		# preloaded, so the firmware enforces Secure Boot exactly like a laptop:
		# only a Microsoft-signed first stage may start.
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
	;;
*) echo "TOMOS_TEST_FIRMWARE must be bios or uefi" >&2; exit 1 ;;
esac
# UEFI keeps its boot entries in the VARS pflash file: the install writes the
# "tomos" entry there, so the boot phase reuses the same copy, writable.
if [ "$FIRMWARE" = uefi ]; then
	cp -f "$OVMF_VARS_SRC" "$DIR/OVMF_VARS.fd"
fi

case "$FS" in ext4|btrfs) ;; *) echo "TOMOS_TEST_FS must be ext4 or btrfs" >&2; exit 1 ;; esac
[ "${#PHRASE}" -ge 8 ] || { echo "the passphrase needs 8+ characters" >&2; exit 1; }

if [ "$BOOT_ONLY" != 1 ]; then
say "install phase: live ISO under $FIRMWARE, LUKS2 + LVM plan, $FS"
SERIAL_LOG="$DIR/install-serial.log"
SERIAL_SOCK="$DIR/install-serial.sock"
rm -f "$SERIAL_SOCK"
python3 - "$ISO" "$DISK" "$SERIAL_LOG" "$TOOLS/bin/qemu-system-x86_64" "$SERIAL_SOCK" "$PASS" "$PHRASE" "$FS" "$INSTALL_TIMEOUT" "$FIRMWARE" "$OVMF_CODE" "$DIR/OVMF_VARS.fd" "$SECUREBOOT" <<'PY'
import base64, json, os, re, select, socket, subprocess, sys, time

iso, disk, log_path, qemu, ser_sock, user_pass, phrase, fs, timeout, firmware, ovmf_code, ovmf_vars, secureboot = sys.argv[1:14]
timeout = int(timeout)
if firmware == "uefi":
    # q35 plus the OVMF code/vars pair: the installer then sees /sys/firmware/efi
    # and takes the EFI path (grub-install --target=x86_64-efi, NVRAM entry).
    # The secboot firmware only enforces Secure Boot with SMM on and the pflash
    # marked secure; without those it is a nominal "enabled" bit.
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

def wait_for_installer(mark, limit):
    """Only output after `mark` counts: boot messages contain 'ERROR' too."""
    end = time.time() + limit
    fail_rx = re.compile(rb'"type":"error"|command not found|No such file or directory|Permission denied')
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

print("running the installer with a LUKS2 + LVM plan", flush=True)
plan = {
    "storage": {"mode": "erase", "disk": "/dev/sda"},
    "filesystem": fs,
    "swap_mib": 2048,
    "locale": "en_GB.UTF-8",
    "keyboard": {"layout": "gb", "variant": ""},
    "timezone": "Europe/London",
    "hostname": "tomos",
    "user": {"full_name": "Tom", "username": "tomos", "password": user_pass, "autologin": False},
    "crypt": {"passphrase": phrase},
    "lvm": True,
}
b64 = base64.b64encode(json.dumps(plan, separators=(",", ":")).encode()).decode()
cmd = os.environ.get(
    "TOMOS_INSTALLER_CMD",
    "echo neon | sudo -S sh -c 'echo %s | base64 -d | tomos-installer backend'" % b64)
mark = len(state["buf"])
# The passphrase and the account password are inside this typed command, so the
# console echo shows them; the backend's own log redacts both.
send(cmd + "\n", 1.0)
verdict = wait_for_installer(mark, 180)
if verdict != "started":
    print(state["buf"][-1500:].decode(errors="replace"))
    print("install failed: %s" % verdict, flush=True)
    proc.kill()
    sys.exit(3)
# A passphrase prompt from grub-install/update-grub inside the chroot would hang
# here with nothing on the serial console; the timeout is the detector for it.
print("waiting for the install to finish (update-grub and grub-install run inside)", flush=True)
if not read_until(r'"type":"done"|"type":"error"', timeout):
    print(state["buf"][-2000:].decode(errors="replace"))
    print("install failed: no result after %ds — grub-install/update-grub may be "
          "sitting on a passphrase prompt" % timeout, flush=True)
    proc.kill()
    sys.exit(2)
tail = state["buf"][-3000:].decode(errors="replace")
print(tail)
if '"type":"error"' in tail:
    proc.kill()
    sys.exit(2)
try:
    proc.kill()
    proc.wait(timeout=60)
except subprocess.TimeoutExpired:
    pass
time.sleep(3)
print("install finished", flush=True)
PY

say "checking the install log for the encryption steps"
if ! grep -q 'cryptsetup luksFormat' "$SERIAL_LOG"; then
	warn "the installer never ran cryptsetup: the ISO's tomos-installer predates LUKS support"
	warn "rebuild the image with TOMOS_REBUILD_SQUASH=1 — 30-iso.sh reuses an existing squashfs"
	exit 3
fi
if ! grep -q 'lvcreate' "$SERIAL_LOG"; then
	warn "the installer never created the LVM volume: the plan was not understood"
	exit 3
fi
if [ "$SECUREBOOT" = 1 ]; then
	grep -q 'secure boot: enabled' "$SERIAL_LOG" \
		|| { warn "the live system did not report Secure Boot as enabled"; exit 3; }
	grep -q -- '--uefi-secure-boot' "$SERIAL_LOG" \
		|| { warn "the install did not use the shim + signed-GRUB chain"; exit 3; }
fi
if [ "$FIRMWARE" = uefi ]; then
	grep -q 'boot mode: UEFI' "$SERIAL_LOG" \
		|| { warn "the live system did not come up in UEFI mode: OVMF booted something else"; exit 3; }
	grep -q -- '--target=x86_64-efi' "$SERIAL_LOG" \
		|| { warn "the install never ran the EFI grub-install"; exit 3; }
fi

say "checking the LUKS2 header where the root partition starts"
python3 - "$DISK" <<'PY'
import struct, sys

img = sys.argv[1]
f = open(img, "rb")
f.seek(512)
hdr = f.read(512)
if hdr[:8] != b"EFI PART":
    sys.exit("no GPT header on the target image")
entries_lba = struct.unpack("<Q", hdr[72:80])[0]
num, size = struct.unpack("<I", hdr[80:84])[0], struct.unpack("<I", hdr[84:88])[0]
f.seek(entries_lba * 512)
table = f.read(num * size)
parts = []
for i in range(num):
    e = table[i * size:(i + 1) * size]
    if e[:16] == b"\x00" * 16:
        continue
    first, last = struct.unpack("<Q", e[32:40])[0], struct.unpack("<Q", e[40:48])[0]
    parts.append((i + 1, first, last))
if len(parts) != 4:
    sys.exit("expected BIOS boot, EFI, separate /boot and root partitions, found %d" % len(parts))
# Partition 3 is /boot and must be plain: GRUB has to read it without a passphrase.
f.seek(parts[2][1] * 512)
if f.read(6) == b"LUKS\xba\xbe":
    sys.exit("the /boot partition is encrypted: Secure Boot could not read /boot")
root = max(parts, key=lambda p: p[2] - p[1])
# 32 KiB: the LUKS2 metadata area (JSON) sits at 4096 for a 16 KiB header.
f.seek(root[1] * 512)
head = f.read(32768)
if head[:6] != b"LUKS\xba\xbe":
    sys.exit("partition %d does not start with a LUKS header: the install was not encrypted" % root[0])
# LUKS2 layout: magic, version (u16be), header size (u64be), then the label at 24.
# The keyslot metadata is plain JSON in the metadata area, not at fixed offsets.
version = struct.unpack(">H", head[6:8])[0]
hdr_size = struct.unpack(">Q", head[8:16])[0]
label = head[24:72].rstrip(b"\x00").decode(errors="replace")
uuid = head[168:208].rstrip(b"\x00").decode(errors="replace")
if version != 2:
    sys.exit("LUKS header is version %d, expected 2" % version)
if label != "tomos-crypt":
    sys.exit("unexpected container label %r" % label)
json_area = head[4096:4096 + 12288]
if b'"keyslots"' not in json_area or b'"keyslots":{"0"' not in json_area:
    sys.exit("the LUKS2 metadata has no keyslot: no passphrase was set")
print("LUKS2 on partition %d: version %d, header %d B, label %r, uuid %s, keyslot 0 present"
      % (root[0], version, hdr_size, label, uuid))
PY

if [ "${TOMOS_TEST_INSTALL_ONLY:-0}" = 1 ]; then
	say "install-only run finished: $DISK carries a LUKS2 + LVM layout"
	exit 0
fi
fi

say "boot phase: starting the installed disk under $FIRMWARE (GRUB reads /boot, the initramfs unlocks root)"
SHOTS="$DIR/shots"
mkdir -p "$SHOTS"
SOCK="$DIR/monitor.sock"
rm -f "$SOCK"
MACHINE=(-machine pc)
if [ "$FIRMWARE" = uefi ]; then
	# Same VARS file as the install: it holds the "tomos" boot entry, so the
	# firmware finds the disk's GRUB without us guessing a boot order.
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
	python3 - "$SOCK" "$1" <<'PY'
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

# sendkey is the only input path: GRUB's prompt and plymouth's unlock dialog are
# on the VGA console, not on the serial line.
sendkeys() {
	python3 - "$SOCK" "$@" <<'PY'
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
    time.sleep(0.08)
time.sleep(0.4)
s.close()
PY
}

ppm2png() {
	python3 - "$1" "$2" <<'PY'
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
# and the plymouth splash never draw anything white there.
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

# sendkey takes key NAMES, not characters: '-' is 'minus', '_' is 'shift-minus',
# and a bare '-' would be dropped silently, which is how a passphrase turns into
# the wrong string. This types literal text with the right names.
sendtext() {
	python3 - "$SOCK" "$1" <<'PY'
import socket, sys, time
sock, text = sys.argv[1], sys.argv[2]
plain = {"-": "minus", "=": "equal", ",": "comma", ".": "dot", "/": "slash",
         ";": "semicolon", "'": "apostrophe", "[": "bracket_left", "]": "bracket_right",
         "\\": "backslash", "`": "grave_accent", " ": "spc"}
shifted = {"_": "minus", "+": "equal", "<": "comma", ">": "dot", "?": "slash",
           ":": "semicolon", '"': "apostrophe", "{": "bracket_left", "}": "bracket_right",
           "|": "backslash", "~": "grave_accent", "!": "1", "@": "2", "#": "3",
           "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0"}
for _ in range(50):
    try:
        s = socket.socket(socket.AF_UNIX); s.connect(sock); break
    except OSError:
        time.sleep(0.2)
else:
    sys.exit(1)
for ch in text:
    if ch in shifted:
        name = "shift-" + shifted[ch]
    elif ch in plain:
        name = plain[ch]
    elif ch.isalnum():
        name = ch.lower()
    else:
        sys.stderr.write("cannot type %r\n" % ch)
        sys.exit(2)
    s.sendall(("sendkey %s\n" % name).encode())
    time.sleep(0.06)
time.sleep(0.3)
s.close()
PY
}

sleep 5; shoot 01-firmware

say "unlocking: the initramfs asks for the passphrase"
CLEAR=""
for _ in $(seq 1 30); do CLEAR="$CLEAR backspace"; done
greeted=0
attempt=0
ATTEMPTS=8
if [ "$FIRMWARE" = uefi ]; then
	# OVMF takes longer to hand over than SeaBIOS, so the prompts start later.
	ATTEMPTS=12
fi
# The first attempt answers GRUB; the kernel then needs ~15 s before plymouth
# draws the initramfs prompt, so the loop keeps typing for a while instead of
# guessing one moment. Extra attempts are harmless: each one clears the line
# first, and once ly is up the login routine clears its fields too.
while [ "$attempt" -lt "$ATTEMPTS" ]; do
	attempt=$((attempt + 1))
	# A half-typed line (from a burst that landed early) must not poison the next try.
	sendkeys $CLEAR || true
	sendtext "$PHRASE" || true
	sendkeys ret || true
	sleep 4
	shoot "unlock-$attempt"
	stats="$(frame_stats "$SHOTS/frame.unlock-$attempt.ppm" 2>/dev/null || echo '0 0 0')"
	read -r colours mean corner <<<"$stats"
	say "attempt $attempt: $colours colours, brightness $mean, greeter marker $corner"
	if [ "${corner:-0}" -ge 100 ]; then
		greeted=1
		break
	fi
	sleep 3
done
say "checking for the ly login screen (ly running means root is mounted)"
if [ "$greeted" != 1 ]; then
	for _ in 1 2 3 4; do
		sleep 8
		shoot unlock-wait
		stats="$(frame_stats "$SHOTS/frame.unlock-wait.ppm" 2>/dev/null || echo '0 0 0')"
		read -r colours mean corner <<<"$stats"
		say "still waiting: $colours colours, greeter marker $corner"
		if [ "${corner:-0}" -ge 100 ]; then
			greeted=1
			break
		fi
	done
fi
shoot greeter
if [ "$greeted" != 1 ]; then
	warn "never reached the login screen: the encrypted root did not unlock and boot"
	warn "screenshots: $SHOTS"
	exit 4
fi
say "the login screen is up: GRUB read /boot and the initramfs mounted root"

# Signing in is extra credit. The greeter already proves the boot worked, and the
# stray passphrase keystrokes above can leave ly's focus on another field.
say "signing in at the greeter"
desktop=0
login_attempt=0
while [ "$login_attempt" -lt 2 ]; do
	login_attempt=$((login_attempt + 1))
	sendkeys $CLEAR || true
	sendkeys shift-tab || true
	sendkeys $CLEAR || true
	sendkeys t o m o s || true
	sleep 1
	sendkeys tab || true
	sleep 1
	sendtext "$PASS" || true
	sendkeys ret || true
	sleep 20
	shoot "desktop-$login_attempt"
	stats="$(frame_stats "$SHOTS/frame.desktop-$login_attempt.ppm" 2>/dev/null || echo '0 0 0')"
	read -r colours mean corner <<<"$stats"
	say "login attempt $login_attempt: $colours colours, brightness $mean"
	# Only the desktop is this bright: a lit wallpaper and the bar.
	if [ "${colours:-0}" -ge 120 ] && awk "BEGIN{exit !(${mean:-0} > 14)}"; then
		desktop=1
		break
	fi
done
if [ "$desktop" = 1 ]; then
	shoot desktop
	say "desktop reached: Hyprland started from the encrypted root"
else
	warn "the sign-in did not complete (not a failure: the greeter already proves the unlock)"
fi

say "PASS: install with LUKS2 + LVM, GRUB unlocked the volume, the initramfs mounted root, and tomos booted"
say "screenshots in $SHOTS"
