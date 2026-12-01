#!/usr/bin/env bash
# tomos :: 41-boot-test.sh — boot the ISO headless and capture what the screen shows.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
[ -f "$ISO" ] || { echo "no ISO at $ISO" >&2; exit 1; }

SHOTS="$WORK/boot"
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
SOCK="$SHOTS/monitor.sock"
SERIAL="$SHOTS/serial.log"

ACCEL=()
[ -r /dev/kvm ] && ACCEL=(-enable-kvm -cpu host)

# bochs VGA: its kernel driver gives the guest KMS (Hyprland) and qemu's
# screendump tracks it, unlike virtio-gpu's scanout with -display none.
DISPLAY_ARGS=(-device VGA -display none)

say "booting $ISO"
qemu-system-x86_64 "${ACCEL[@]}" -m 3072 -smp 4 -machine q35 \
	"${DISPLAY_ARGS[@]}" \
	-cdrom "$ISO" -boot d -no-reboot \
	-monitor "unix:$SOCK,server,nowait" \
	-serial "file:$SERIAL" \
	-nic user,model=e1000 \
	> "$SHOTS/qemu.out" 2>&1 &
QPID=$!
trap 'kill $QPID 2>/dev/null || true' EXIT

snap() {
	local out="$1"
	python3 - "$SOCK" "$out" <<-'PY'
		import socket, sys, time
		sock, out = sys.argv[1], sys.argv[2]
		for _ in range(50):
		    try:
		        s = socket.socket(socket.AF_UNIX)
		        s.connect(sock)
		        break
		    except OSError:
		        time.sleep(0.2)
		else:
		    sys.exit(1)
		time.sleep(0.2)
		s.sendall(("screendump %s\n" % out).encode())
		time.sleep(1.2)
		try:
		    s.recv(65536)
		except Exception:
		    pass
		s.close()
	PY
}

# PPM (P6) -> PNG without any python imaging libraries
ppm2png() {
	python3 - "$1" "$2" <<-'PY'
		import struct, sys, zlib
		src, dst = sys.argv[1], sys.argv[2]
		data = open(src, "rb").read()
		parts = data.split(b"\n", 3)
		assert parts[0].strip() == b"P6", parts[0]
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

# type at the ly prompt: ly prefills the last user, so typing replaces it;
# Tab moves from the login field to the password field, Enter submits.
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

shoot() {
	snap "$SHOTS/frame.$1.ppm" || true
	if [ -f "$SHOTS/frame.$1.ppm" ]; then
		ppm2png "$SHOTS/frame.$1.ppm" "$SHOTS/frame.$1.png"
		say "captured $1"
	fi
}

for moment in 4 12 18 24 30 40 60 95; do
	sleep_for=$(( moment - ${shot_done:-0} ))
	[ "$sleep_for" -gt 0 ] && sleep "$sleep_for"
	shot_done=$moment
	snap "$SHOTS/frame.$moment.ppm" || true
	if [ -f "$SHOTS/frame.$moment.ppm" ]; then
		ppm2png "$SHOTS/frame.$moment.ppm" "$SHOTS/frame.$moment.png"
		say "captured ${moment}s"
	fi
done

say "signing in at the ly login screen"
sendkeys t o m o s || true
sendkeys tab || true
sleep 2; shoot login-prompt
sendkeys n e o n || true
sendkeys ret || true
sleep 45; shoot desktop

# the installer should already be up; close it so the next checks are visible
sendkeys meta_l-q || true
sleep 3

say "opening a terminal (fastfetch) and the word editor"
sendkeys meta_l-ret || true
sleep 12; shoot shell
sendkeys meta_l-d || true
sleep 4
sendkeys w o r d || true
sleep 2
sendkeys ret || true
sleep 25; shoot word

say "serial log"
tail -20 "$SERIAL" 2>/dev/null || true
say "screenshots in $SHOTS"
