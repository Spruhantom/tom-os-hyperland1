#!/usr/bin/env bash
# tomos :: 41-boot-test.sh — boot the ISO headless, sign in, open a terminal
# running fastfetch and the word editor, and check the screen really shows them.
#
# Every step below asserts something instead of only saving a picture: the
# desktop frame must differ from the login frame (the sign-in left the greeter),
# the terminal frame must differ from the empty terminal (fastfetch printed), and
# the compositor must list a kitty and a wordcraft window. The window list is
# read over the serial console, where we can log in and run hyprctl, so a
# screenshot that happens to look plausible cannot pass on its own.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
require_iso_matches_build "$ISO" || exit 1

SHOTS="$WORK/boot"
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
SOCK="$SHOTS/monitor.sock"
SER="$SHOTS/serial.sock"
SERIAL="$SHOTS/serial.log"

ACCEL=()
[ -r /dev/kvm ] && ACCEL=(-enable-kvm -cpu host)

# bochs VGA: its kernel driver gives the guest KMS (Hyprland) and qemu's
# screendump tracks it, unlike virtio-gpu's scanout with -display none.
DISPLAY_ARGS=(-device VGA -display none)

say "booting $ISO"
# The serial console is a socket rather than a file: the last step logs in on
# ttyS0 and asks Hyprland which windows exist. Nothing is attached until then,
# which is fine — pressing Enter reprints the getty's prompt.
qemu-system-x86_64 "${ACCEL[@]}" -m 3072 -smp 4 -machine q35 \
	"${DISPLAY_ARGS[@]}" \
	-cdrom "$ISO" -boot d -no-reboot \
	-monitor "unix:$SOCK,server,nowait" \
	-serial "unix:$SER,server,nowait" \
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

# Differing pixels between two frames, in parts per thousand. A few channels
# are allowed to drift by 8 so the cursor and dithering do not count.
pixdiff() {
	python3 - "$1" "$2" <<-'PY'
		import sys
		def load(path):
		    data = open(path, "rb").read()
		    parts = data.split(b"\n", 3)
		    if parts[0].strip() != b"P6":
		        sys.exit(1)
		    w, h = map(int, parts[1].split())
		    return w, h, parts[3]
		wa, ha, a = load(sys.argv[1])
		wb, hb, b = load(sys.argv[2])
		if (wa, ha) != (wb, hb):
		    print(1000)
		    sys.exit(0)
		px = wa * ha
		differ = 0
		for i in range(px):
		    j = i * 3
		    if (abs(a[j] - b[j]) > 8 or abs(a[j + 1] - b[j + 1]) > 8
		            or abs(a[j + 2] - b[j + 2]) > 8):
		        differ += 1
		print(1000 * differ // max(px, 1))
	PY
}

# type on the keyboard: ly prefills the last user, so typing replaces it; Tab
# moves from the login field to the password field, Enter submits.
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

typed() { # type a word one key at a time; qemu names punctuation
	local word="$1" i ch
	for (( i = 0; i < ${#word}; i++ )); do
		ch="${word:$i:1}"
		case "$ch" in
			-) ch=minus ;;
			.) ch=dot ;;
			/) ch=slash ;;
		esac
		sendkeys "$ch" || true
	done
}

fail() {
	warn "$1"
	warn "screenshots and logs in $SHOTS"
	exit 1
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
[ -f "$SHOTS/frame.login-prompt.ppm" ] && [ -f "$SHOTS/frame.desktop.ppm" ] \
	|| fail "the greeter and the desktop were not both captured"
desktop_diff="$(pixdiff "$SHOTS/frame.login-prompt.ppm" "$SHOTS/frame.desktop.ppm")"
[ "$desktop_diff" -ge 20 ] \
	|| fail "the screen after signing in still looks like the login screen (only ${desktop_diff}‰ of pixels changed)"
say "PASS: signing in left the login screen (${desktop_diff}‰ of the screen changed)"

# the installer should already be up; close it so the next checks are visible
sendkeys meta_l-q || true
sleep 3

say "opening a terminal (fastfetch)"
# SUPER+Return is $terminal (kitty) in /etc/skel/.config/hypr/hyprland.conf
sendkeys meta_l-ret || true
sleep 12; shoot shell-empty
typed fastfetch
sendkeys ret || true
sleep 12; shoot shell
[ -f "$SHOTS/frame.shell-empty.ppm" ] && [ -f "$SHOTS/frame.shell.ppm" ] \
	|| fail "the terminal was not captured before and after fastfetch"
fetch_diff="$(pixdiff "$SHOTS/frame.shell-empty.ppm" "$SHOTS/frame.shell.ppm")"
[ "$fetch_diff" -ge 5 ] \
	|| fail "the terminal did not change when fastfetch was typed into it (${fetch_diff}‰ of pixels changed)"
say "PASS: fastfetch printed in the terminal (${fetch_diff}‰ of the screen changed)"

say "opening the word editor"
# Started by name from the terminal kitty: the caelestia launcher searches
# application names only ("worddocedit" gets "No results", and "word" picks
# Passwords and Keys), so the command is the one thing that names this app.
typed tomos-worddocedit
sendkeys ret || true
sleep 25; shoot word

say "asking the running session which windows exist"
# Log in on ttyS0 (the same live user) and query the compositor. The marker is
# computed in the guest so the echoed command line cannot match it.
python3 - "$SER" "$SHOTS" "${TOMOS_TEST_LIVE_PASS:-neon}" <<-'PY'
	import json, os, re, select, socket, sys, time

	ser_sock, out_dir, live_pass = sys.argv[1:4]
	sock = None
	deadline = time.time() + 30
	while time.time() < deadline:
	    try:
	        sock = socket.socket(socket.AF_UNIX)
	        sock.connect(ser_sock)
	        break
	    except OSError:
	        sock = None
	        time.sleep(0.2)
	if sock is None:
	    sys.exit("serial: the console socket never appeared")

	log = open(os.path.join(out_dir, "serial.log"), "wb", buffering=0)
	buf = bytearray()

	def wait_for(pattern, timeout, start=None):
	    end = time.time() + timeout
	    rx = re.compile(pattern.encode())
	    begin = len(buf) if start is None else start
	    while time.time() < end:
	        r, _, _ = select.select([sock], [], [], 0.5)
	        if not r:
	            continue
	        try:
	            data = sock.recv(65536)
	        except OSError:
	            return False
	        if not data:
	            return False
	        buf.extend(data)
	        log.write(data)
	        if rx.search(bytes(buf[begin:])):
	            return True
	    return False

	def send(text):
	    sock.sendall(text.encode())
	    time.sleep(0.5)

	def run(command, marker, timeout=120):
	    mark = len(buf)
	    send("%s; echo %s=$?\n" % (command, marker))
	    if not wait_for(marker + r"=[0-9]", timeout, mark):
	        sys.stderr.write(bytes(buf[mark:]).decode(errors="replace")[-1500:])
	        sys.exit("serial: %s never reported back" % marker)
	    # The first line is the console echoing the command we just sent.
	    echo_and_out = bytes(buf[mark:]).decode(errors="replace")
	    return echo_and_out.split("\n", 1)[1] if "\n" in echo_and_out else echo_and_out

	# The getty printed its prompt before we attached, so ask for another one.
	send("\n")
	if not wait_for(r"login:", 60):
	    sys.exit("serial: the live system never offered a login prompt")
	send("tomos\n")
	if not wait_for(r"Password:", 30):
	    sys.exit("serial: the live system never asked for the password")
	send(live_pass + "\n")
	if not wait_for(r"[$#] ", 60):
	    sys.exit("serial: could not log in to the live session")

	hypr = run("pgrep -u tomos -x Hyprland >/dev/null && echo HYPR_RUNNING || echo HYPR_MISSING",
	           "HYPR_DONE")
	if "HYPR_RUNNING" not in hypr:
	    sys.exit("serial: no Hyprland process is running for the live user")

	clients = run("sig=$(ls /run/user/1000/hypr | head -1); "
	              "XDG_RUNTIME_DIR=/run/user/1000 HYPRLAND_INSTANCE_SIGNATURE=$sig "
	              "hyprctl clients -j", "CLIENTS_DONE")
	# Strip the console's escape sequences first: the paste-bracketing
	# "\x1b[?2004l" that precedes the reply also contains a bracket.
	plain = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x1b]*\x1b\\\\", "", clients)
	start, end = plain.find("["), plain.rfind("]")
	if start < 0 or end < start:
	    sys.exit("serial: no window list in the hyprctl output")
	blob = plain[start:end + 1].replace("\r", "")
	try:
	    windows = json.loads(blob)
	except ValueError as err:
	    sys.exit("serial: could not read the window list (%s)" % err)
	if not isinstance(windows, list):
	    sys.exit("serial: the window list is %r, not a list" % type(windows).__name__)
	classes = [w.get("class", "") for w in windows]
	open(os.path.join(out_dir, "clients.txt"), "w").write("\n".join(classes) + "\n")
	for wanted, label in (("kitty", "terminal"), ("ai.storyteller.wordcraft", "word editor")):
	    if wanted not in classes:
	        sys.exit("serial: no %s window (%s); the compositor lists %r"
	                 % (label, wanted, classes))
PY
say "PASS: Hyprland is running and lists a kitty terminal and the word editor"

say "serial log"
tail -5 "$SERIAL" 2>/dev/null || true
say "screenshots in $SHOTS"
say "PASS: the live ISO boots to a desktop, a terminal and the word editor"
