#!/usr/bin/env bash
# tomos :: 47-auto-update-click-test.sh — click the Updates page's
# "Install updates automatically" switch with a real pointer and assert the
# system followed, then click it back off.
#
# The VM gets a USB tablet (qemu-xhci + usb-tablet), which the compositor sees
# as an ordinary mouse, and the pointer is driven with QMP absolute axis events
# — the same path a real tablet takes. Nothing here calls the helper to change
# the setting: every state change has to come from the click.
#
# Each click is accepted only when three independent things agree:
#   * /usr/local/bin/tomos-auto-updates status reports the new state,
#   * /etc/apt/apt.conf.d/20auto-upgrades carries both switches,
#   * both apt-daily timers are enabled (on) or disabled (off).
# The page must also redraw under the click, and after the second click the
# frame has to match the first one again, so a switch that moved out from under
# the pointer fails instead of passing on the helper's state alone.
#
# The image ships 20auto-upgrades switched off but leaves Ubuntu's own apt-daily
# timers enabled, so the boot state is read and reported rather than assumed:
# the off click is the one that has to disable both timers.
#
# Nexus is told to open on the Updates page through a copy of the shell config
# in the live user's ~/.config (the page index is not persisted), because the
# nav pane has no IPC entry.
#
#   TOMOS_TEST_LIVE_PASS=neon   the live session's password
#   TOMOS_TEST_SWITCH_X=1171    the switch's position on the 1280x800 console;
#   TOMOS_TEST_SWITCH_Y=607     move these if the Updates page layout changes
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
require_iso_matches_build "$ISO" || exit 1

DIR="$WORK/auto-update-click-test"
rm -rf "$DIR"
mkdir -p "$DIR"

ACCEL=()
[ -r /dev/kvm ] && ACCEL=(-enable-kvm -cpu host)

# bochs VGA gives the guest KMS for Hyprland and a scanout qemu's screendump
# can read. The tablet is what turns the pointer from nothing into a mouse.
say "booting $ISO with a USB tablet pointer"
qemu-system-x86_64 "${ACCEL[@]}" -m 3072 -smp 4 -machine q35 \
	-device VGA -display none \
	-device qemu-xhci -device usb-tablet \
	-cdrom "$ISO" -boot d -no-reboot \
	-monitor "unix:$DIR/monitor.sock,server,nowait" \
	-qmp "unix:$DIR/qmp.sock,server,nowait" \
	-serial "unix:$DIR/serial.sock,server,nowait" \
	-nic user,model=e1000 \
	> "$DIR/qemu.log" 2>&1 &
QPID=$!
trap 'kill $QPID 2>/dev/null || true' EXIT

python3 - "$DIR" "${TOMOS_TEST_LIVE_PASS:-neon}" \
	"${TOMOS_TEST_SWITCH_X:-1171}" "${TOMOS_TEST_SWITCH_Y:-607}" <<'PY'
import json, os, re, select, socket, struct, sys, time, zlib

DIR, LIVE_PASS = sys.argv[1], sys.argv[2]
SW_X, SW_Y = int(sys.argv[3]), int(sys.argv[4])
CFG = "/home/tomos/.config/quickshell/caelestia"
HYPR = ("XDG_RUNTIME_DIR=/run/user/1000 "
        "HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1) hyprctl")
# qs has to be told which Wayland display to look on; the serial login has no
# WAYLAND_DISPLAY of its own.
QS = ("XDG_RUNTIME_DIR=/run/user/1000 "
      "WAYLAND_DISPLAY=$(basename $(ls /run/user/1000/wayland-* | head -1)) qs")


def die(message):
    sys.exit("FAIL: " + message)


def need(condition, message):
    if not condition:
        die(message)


def connect(name, timeout=60):
    path = os.path.join(DIR, name)
    end = time.time() + timeout
    while time.time() < end:
        try:
            sock = socket.socket(socket.AF_UNIX)
            sock.connect(path)
            return sock
        except OSError:
            time.sleep(0.2)
    die("no socket at %s" % path)


ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x1b]*\x1b\\")


def plain(data):
    return ANSI.sub("", data.decode(errors="replace")).replace("\r", "")


class Serial:
    """The ttyS0 console: log in, run commands, read what they printed."""

    def __init__(self):
        self.sock = connect("serial.sock")
        self.buf = bytearray()
        self.log = open(os.path.join(DIR, "serial.log"), "wb")

    def read_until(self, pattern, timeout, start=None):
        rx = re.compile(pattern.encode())
        begin = len(self.buf) if start is None else start
        end = time.time() + timeout
        while True:
            if rx.search(bytes(self.buf[begin:])):
                return True
            left = end - time.time()
            if left <= 0:
                return False
            r, _, _ = select.select([self.sock], [], [], min(0.5, left))
            if not r:
                continue
            data = self.sock.recv(65536)
            if not data:
                return False
            self.buf.extend(data)
            self.log.write(data)
            self.log.flush()

    def send(self, text, delay=0.5):
        self.sock.sendall(text.encode())
        time.sleep(delay)

    def run(self, command, marker, timeout=120):
        start = len(self.buf)
        self.send(command + "; echo " + marker + "=$?\n", 0.4)
        if not self.read_until(marker + r"=[0-9]+", timeout, start):
            die("%s never reported back; the console said:\n%s"
                % (marker, plain(bytes(self.buf[start:]))[-1200:]))
        segment = plain(bytes(self.buf[start:]))
        hit = re.search(marker + r"=([0-9]+)", segment)
        # The first line is the console echoing the command we just sent.
        body = segment.split("\n", 1)[1] if "\n" in segment else ""
        return int(hit.group(1)), body


class Monitor:
    """QEMU's human monitor, used for key presses and screendumps."""

    def __init__(self):
        self.sock = connect("monitor.sock")
        self.sock.settimeout(0.3)

    def drain(self):
        try:
            while self.sock.recv(65536):
                pass
        except (socket.timeout, OSError):
            pass

    def command(self, text):
        self.sock.sendall((text + "\n").encode())


class Pointer:
    """The USB tablet's absolute axes, driven through the QMP socket."""

    def __init__(self, width, height):
        self.sock = connect("qmp.sock")
        self.file = self.sock.makefile("rwb")
        self.width, self.height = width, height
        self.command({"execute": "qmp_capabilities"})

    def command(self, obj):
        self.file.write((json.dumps(obj) + "\n").encode())
        self.file.flush()
        while True:
            line = self.file.readline()
            if not line:
                die("the QMP socket closed")
            answer = json.loads(line)
            if "error" in answer:
                die("QMP refused %s: %s" % (obj["execute"], answer["error"]))
            if "return" in answer:
                return answer["return"]

    def move(self, x, y):
        # usb-tablet reports its axes over 0..0x7fff.
        self.command({"execute": "input-send-event", "arguments": {"events": [
            {"type": "abs", "data": {"axis": "x", "value": round(x * 32767 / (self.width - 1))}},
            {"type": "abs", "data": {"axis": "y", "value": round(y * 32767 / (self.height - 1))}},
        ]}})

    def click(self, x, y):
        self.move(x, y)
        time.sleep(0.5)
        for down in (True, False):
            self.command({"execute": "input-send-event", "arguments": {"events": [
                {"type": "btn", "data": {"down": down, "button": "left"}}]}})
            time.sleep(0.15)
        time.sleep(2.0)


def read_ppm(path):
    data = open(path, "rb").read()
    head = data.split(b"\n", 3)
    need(head[0].strip() == b"P6", "%s is not a binary PPM" % path)
    width, height = map(int, head[1].split())
    need(len(head[3]) >= width * height * 3, "%s is short of pixels" % path)
    return width, height, head[3]


def write_png(path, width, height, pixels):
    rows = bytearray()
    for y in range(height):
        rows += b"\x00" + pixels[y * width * 3:(y + 1) * width * 3]

    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload
                + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF))

    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(bytes(rows), 6))
    data += chunk(b"IEND", b"")
    open(path, "wb").write(data)


def snap(monitor, name):
    path = os.path.join(DIR, "frame.%s.ppm" % name)
    if os.path.exists(path):
        os.remove(path)
    monitor.drain()
    monitor.command("screendump " + path)
    end = time.time() + 15
    last = -1
    while time.time() < end:
        time.sleep(0.25)
        if os.path.exists(path):
            size = os.path.getsize(path)
            if size and size == last:
                break
            last = size
    else:
        die("qemu wrote no screendump for %s" % name)
    width, height, pixels = read_ppm(path)
    write_png(os.path.join(DIR, name + ".png"), width, height, pixels)
    return width, height, pixels


def diff(a, b, tolerance=8):
    """(parts per thousand differing, differing pixels, bounding box)."""
    (wa, ha, pa), (wb, hb, pb) = a, b
    need((wa, ha) == (wb, hb), "the frames are different sizes")
    total = wa * ha
    count = 0
    box = None
    for i in range(total):
        j = i * 3
        if (abs(pa[j] - pb[j]) > tolerance or abs(pa[j + 1] - pb[j + 1]) > tolerance
                or abs(pa[j + 2] - pb[j + 2]) > tolerance):
            count += 1
            x, y = i % wa, i // wa
            if box is None:
                box = [x, y, x, y]
            else:
                box[0], box[1] = min(box[0], x), min(box[1], y)
                box[2], box[3] = max(box[2], x), max(box[3], y)
    return 1000 * count // total, count, box


def meets(box, x, y, dx, dy):
    return bool(box) and box[0] - dx <= x <= box[2] + dx and box[1] - dy <= y <= box[3] + dy


def windows(ser):
    code, out = ser.run(HYPR + " clients -j", "CLIENTSDONE", 60)
    need(code == 0, "hyprctl clients failed: " + out[-300:])
    start, end = out.find("["), out.rfind("]")
    need(start >= 0 and end > start, "no window list in hyprctl clients: " + out[-300:])
    try:
        return json.loads(out[start:end + 1])
    except ValueError as err:
        die("could not read the window list (%s)" % err)


def nexus_window(ser):
    for window in windows(ser):
        if str(window.get("title", "")).startswith("Nexus"):
            return window
    return None


def auto_state(ser):
    code, out = ser.run("sudo -n /usr/local/bin/tomos-auto-updates status", "AUTOSTATE")
    need(code == 0, "tomos-auto-updates status exited %d" % code)
    words = [line.strip() for line in out.split("\n") if line.strip() in ("on", "off")]
    need(words, "tomos-auto-updates status printed neither on nor off:\n" + out[-300:])
    return words[-1]


def apt_switches(ser):
    code, out = ser.run(
        "grep -E 'APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)' "
        "/etc/apt/apt.conf.d/20auto-upgrades", "APTDAILY")
    need(code == 0, "could not read /etc/apt/apt.conf.d/20auto-upgrades")
    values = re.findall(r'"([01])"', out)
    need(len(values) == 2, "20auto-upgrades does not carry both switches:\n" + out[-300:])
    return values


def apt_timers(ser):
    code, out = ser.run(
        "systemctl is-enabled apt-daily.timer apt-daily-upgrade.timer 2>&1 || true",
        "APTTIMERS")
    states = [line.strip() for line in out.split("\n")
              if line.strip() in ("enabled", "disabled", "static", "masked")]
    need(len(states) == 2,
         "systemctl is-enabled did not answer for both timers:\n" + out[-300:])
    return states


def expect_automatic(ser, want, when):
    state = auto_state(ser)
    need(state == want, "the helper reports %r %s, expected %r" % (state, when, want))
    switches = apt_switches(ser)
    value = "1" if want == "on" else "0"
    need(switches == [value, value],
         "20auto-upgrades reads %r %s, expected two %r" % (switches, when, value))
    timers = apt_timers(ser)
    timer = "enabled" if want == "on" else "disabled"
    need(all(t == timer for t in timers),
         "the apt timers read %r %s, expected both %s" % (timers, when, timer))


ser = Serial()
monitor = Monitor()

print(":: waiting for the live system")
if not ser.read_until(r"login:", 420):
    die("the live system never offered a login prompt")

print(":: signing in at the ly greeter")
for key in ("t", "o", "m", "o", "s"):
    monitor.command("sendkey " + key)
    time.sleep(0.15)
monitor.command("sendkey tab")
time.sleep(0.4)
for key in ("n", "e", "o", "n"):
    monitor.command("sendkey " + key)
    time.sleep(0.15)
monitor.command("sendkey ret")

# The serial console is a second login for the same live user; everything the
# test asserts is read from here.
ser.send("\n", 0.6)
if not ser.read_until(r"login:", 30):
    die("the serial console never offered a login prompt")
ser.send("tomos\n", 1.0)
if not ser.read_until(r"Password:", 30):
    die("the serial console never asked for a password")
ser.send(LIVE_PASS + "\n", 1.5)
if not ser.read_until(r"[$#] ", 60):
    die("could not log in to the live session")

end = time.time() + 180
while time.time() < end:
    code, out = ser.run(
        "pgrep -u tomos -x Hyprland >/dev/null && echo COMPOSITOR_UP || echo COMPOSITOR_DOWN",
        "HYPRDONE")
    if "COMPOSITOR_UP" in out:
        break
    time.sleep(5)
else:
    die("Hyprland never started after signing in")
print("PASS: Hyprland started after the greeter sign-in")

code, out = ser.run(HYPR + " devices", "DEVICESDONE")
need("mice:" in out, "the compositor lists no mice section:\n" + out[-800:])
need(re.search(r"(?i)usb[-_ ]?tablet", out),
     "the compositor sees no USB tablet pointer:\n" + out[-800:])
print("PASS: the compositor sees the USB tablet as a mouse")

state = auto_state(ser)
need(state == "off", "the helper reports %r before any click, expected 'off'" % state)
switches = apt_switches(ser)
need(switches == ["0", "0"],
     "20auto-upgrades reads %r before any click, expected two \"0\"" % switches)
print("PASS: automatic updates start off (helper and 20auto-upgrades agree)")
print(":: the apt-daily timers are %s at boot" % " / ".join(apt_timers(ser)))

# Point the shell at the Updates page. The page index is not saved anywhere, so
# the copy of the config in the live user's home gives Nexus a start page; the
# index comes from the page registry rather than a constant.
print(":: restarting the shell on the Updates page")
for command, marker in (
        ("rm -rf " + CFG, "RMCFG"),
        ("mkdir -p /home/tomos/.config/quickshell", "MKCFG"),
        ("cp -a /etc/xdg/quickshell/caelestia " + CFG, "CPCFG")):
    code, out = ser.run(command, marker, 120)
    need(code == 0, "%s failed: %s" % (marker, out[-300:]))

code, _ = ser.run(
    "awk '/^            label: Tr.tr\\(/ { if ($0 ~ /\"Updates\"\\)/) { print n; exit } n++ }' "
    + CFG + "/modules/nexus/PageRegistry.qml > /tmp/tomos-updates-page", "IDXDONE")
need(code == 0, "could not read the shell's page registry")
code, out = ser.run("cat /tmp/tomos-updates-page", "IDXREAD")
need(code == 0, "could not read the Updates page index")
# The console echoes the command and the marker after the output, so the number
# is the only line that is nothing but digits.
numbers = [line.strip() for line in out.split("\n") if line.strip().isdigit()]
need(numbers, "the shell's page registry has no Updates page: %r" % out[-200:])
index = numbers[0]

code, out = ser.run(
    "awk -v idx=" + index + " '/^        id: nState$/ { print; print \"        currentPageIdx: \" idx; next } { print }' "
    + CFG + "/modules/nexus/Nexus.qml > /tmp/tomos-nexus.qml"
    " && mv /tmp/tomos-nexus.qml " + CFG + "/modules/nexus/Nexus.qml", "PAGEDONE")
need(code == 0, "could not set the start page in Nexus.qml: " + out[-300:])

ser.run("pkill -x quickshell || true", "PKILLED", 30)
time.sleep(3)
code, out = ser.run(HYPR + " dispatch exec tomos-shell", "SHELLDONE", 30)
need(code == 0, "could not start tomos-shell: " + out[-300:])

end = time.time() + 60
while time.time() < end:
    code, out = ser.run(
        "pgrep -x quickshell >/dev/null && echo SHELL_UP || echo SHELL_DOWN", "SHELLPOLL")
    if "SHELL_UP" in out:
        break
    time.sleep(3)
else:
    die("the shell did not come back after the restart")
time.sleep(4)

desktop = snap(monitor, "desktop")
width, height, _ = desktop
need(0 <= SW_X < width and 0 <= SW_Y < height,
     "the switch position %d,%d is outside the %dx%d console" % (SW_X, SW_Y, width, height))

print(":: opening Nexus on the Updates page")
opened = False
for _ in range(3):
    code, out = ser.run(QS + " -c caelestia ipc call nexus open", "NEXUSOPEN", 30)
    if code == 0:
        opened = True
        break
    time.sleep(3)
need(opened, "the shell refused to open Nexus: " + out[-400:])

# Nexus opens as a window titled "Nexus — <page>", so the title also proves the
# start page the harness injected was the Updates page.
panel = None
end = time.time() + 45
while time.time() < end:
    panel = nexus_window(ser)
    if panel and "Updates" in str(panel.get("title", "")):
        break
    panel = None
    time.sleep(2)
need(panel, "Nexus never opened on the Updates page; the compositor lists %r"
     % [w.get("title", "") for w in windows(ser)])
wx, wy = panel["at"]
ww, wh = panel["size"]
need(wx - 8 <= SW_X <= wx + ww + 8 and wy - 8 <= SW_Y <= wy + wh + 8,
     "the switch position %d,%d is outside the Nexus window at %d,%d %dx%d; set "
     "TOMOS_TEST_SWITCH_X and TOMOS_TEST_SWITCH_Y for this layout"
     % (SW_X, SW_Y, wx, wy, ww, wh))
print("PASS: Nexus opened on %r at %d,%d %dx%d with the switch inside it"
      % (panel["title"], wx, wy, ww, wh))
time.sleep(1.5)

# A real tablet event moves the cursor; the compositor's own idea of where the
# pointer is has to match the point about to be clicked. The pointer is parked
# on the switch before the baseline is taken, so the row's hover state is the
# same in every frame the test compares.
pointer = Pointer(width, height)
pointer.move(SW_X, SW_Y)
time.sleep(0.6)
code, out = ser.run(HYPR + " cursorpos", "POSDONE", 30)
positions = re.findall(r"(-?\d+),\s*(-?\d+)", out)
need(positions, "hyprctl cursorpos printed no position:\n" + out[-200:])
px, py = int(positions[-1][0]), int(positions[-1][1])
need(abs(px - SW_X) <= 2 and abs(py - SW_Y) <= 2,
     "the USB tablet put the pointer at %d,%d instead of %d,%d" % (px, py, SW_X, SW_Y))
print("PASS: the USB tablet moved the pointer to %d,%d" % (px, py))

time.sleep(0.8)
nexus = snap(monitor, "nexus")

pointer.click(SW_X, SW_Y)
expect_automatic(ser, "on", "the first click")
_, count, box = diff(nexus, snap(monitor, "on"))
need(count >= 200 and meets(box, SW_X, SW_Y, 40, 20),
     "the switch did not redraw under the click (%d pixels changed at %r)" % (count, box))
print("PASS: the first click turned automatic updates on, and the switch redrew")

pointer.click(SW_X, SW_Y)
expect_automatic(ser, "off", "the second click")
changed, _, box = diff(nexus, snap(monitor, "off-again"))
need(changed <= 8,
     "after the second click the page is not back to its first frame (%d‰ differs at %r)"
     % (changed, box))
print("PASS: the second click turned automatic updates off and the page came back")

print("PASS: a real USB tablet clicks the automatic-updates switch on and off, "
      "and the helper, apt config and timers follow every click")
PY

say "screenshots and logs in $DIR"
say "PASS: the automatic-updates switch works under a real pointer"
