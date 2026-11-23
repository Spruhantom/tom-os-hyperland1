#!/usr/bin/env python3
"""tomos :: boot the ISO, sign in at ly, and check the live session.

The compiler toolchain is gone from the image now, so this verifies the things
it could plausibly have taken with it: Hyprland comes up, the shell bar runs,
the installer opens by itself, Chrome starts and networking works.

Drives the boot framebuffer through the QEMU monitor (sendkey/screendump) and
runs commands in the live system over the serial console, where the kernel
cmdline gives us a login prompt.
"""
import math
import os
import re
import select
import socket
import subprocess
import sys
import tempfile
import time

from PIL import Image

ROOT = "/home/tom/Documents/tom"
ISO = f"{ROOT}/out/tomos-1.0-neon-amd64.iso"
DIR = f"{ROOT}/work/live-session"
MON = f"{DIR}/monitor.sock"
SER = f"{DIR}/serial.sock"
SERLOG = f"{DIR}/serial.log"
QEMULOG = f"{DIR}/qemu.log"

os.makedirs(DIR, exist_ok=True)
for p in (MON, SER, SERLOG, QEMULOG):
    if os.path.exists(p):
        os.unlink(p)


def log(msg):
    print(time.strftime("[%H:%M:%S] ") + msg, flush=True)


def connect(path, timeout=120):
    end = time.time() + timeout
    while time.time() < end:
        try:
            s = socket.socket(socket.AF_UNIX)
            s.connect(path)
            s.settimeout(0.3)
            return s
        except OSError:
            time.sleep(0.2)
    raise SystemExit(f"never connected to {path}")


class Serial:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""
        self.log = open(SERLOG, "wb")
        self.n = 0

    def pump(self, timeout=0.3):
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([self.sock], [], [], 0.2)
            if not r:
                continue
            try:
                data = self.sock.recv(65536)
            except (socket.timeout, BlockingIOError):
                continue
            if not data:
                raise SystemExit("serial console closed")
            self.buf += data
            self.log.write(data)
            self.log.flush()

    def wait(self, pattern, timeout):
        rx = re.compile(pattern.encode() if isinstance(pattern, str) else pattern)
        end = time.time() + timeout
        while time.time() < end:
            if rx.search(self.buf):
                return True
            self.pump(0.3)
        return bool(rx.search(self.buf))

    def send(self, text):
        self.sock.sendall(text.encode())
        time.sleep(0.2)

    def run(self, cmd, timeout=90):
        """Run a shell command and return (exit status, output)."""
        self.n += 1
        tok = f"TOK{self.n}x"
        start = len(self.buf)
        self.send(f"{cmd}; echo {tok}=$?\n")
        rx = re.compile((tok + r"=(\d+)").encode())
        end = time.time() + timeout
        while time.time() < end:
            m = rx.search(self.buf, start)
            if m:
                chunk = self.buf[start:m.start()].decode("utf-8", "replace")
                return int(m.group(1)), clean(chunk, cmd)
            self.pump(0.3)
        chunk = self.buf[start:].decode("utf-8", "replace")
        return None, clean(chunk, cmd) + "\n<timed out>"


# bash shell integration wraps every command in OSC 3008 escapes
ANSI = re.compile(
    r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|"      # OSC ... BEL/ST
    r"\x1b\[[0-9;?]*[a-zA-Z]|"                   # CSI ... letter
    r"\x1b[=>]"                                   # short escapes
)


def clean(chunk, cmd=None):
    """Drop terminal escapes, the echoed command line and tty CR noise."""
    chunk = ANSI.sub("", chunk)
    lines = chunk.replace("\r", "").split("\n")
    # the shell echoes what we typed, including the trailing sentinel echo
    if lines and cmd and cmd.strip()[:40] in lines[0]:
        lines = lines[1:]
    keep = []
    for line in lines:
        if line.strip() in ("", "tomos@tomos:~$", "~$") or line.startswith("echo TOK"):
            continue
        keep.append(line.rstrip())
    return "\n".join(keep).strip()


class Monitor:
    def __init__(self, sock):
        self.sock = sock
        self.sock.settimeout(2.0)
        try:
            self.sock.recv(65536)
        except Exception:
            pass

    def cmd(self, text):
        self.sock.sendall((text + "\n").encode())
        time.sleep(0.2)
        try:
            self.sock.recv(65536)
        except Exception:
            pass

    def keys(self, *keys):
        for k in keys:
            self.cmd(f"sendkey {k}")
            time.sleep(0.18)
        time.sleep(0.4)

    def shot(self, name):
        ppm = f"{DIR}/{name}.ppm"
        self.cmd(f"screendump {ppm}")
        time.sleep(1.2)
        return ppm


def painted(ppm):
    """Fraction of sampled pixels that are not black.

    ly draws white text on a black tty, so mean brightness stays near zero on a
    perfectly good login screen; how much of the screen is lit is the useful
    question, not how bright it is on average.
    """
    try:
        data = open(ppm, "rb").read()
    except OSError:
        return 0.0
    parts = data.split(b"\n", 3)
    try:
        raw = parts[3]
    except IndexError:
        return 0.0
    sample = raw[::101]
    return sum(1 for b in sample if b > 8) / max(1, len(sample))


def workspace_dot(ppm):
    """Return the centre of the only blue pixel cluster in the workspace bar.

    Chips are neutral grey and the active shape is off-white, so the primary
    dot is the only primary-coloured ink in this strip.
    """
    try:
        shot = Image.open(ppm).convert("RGB").crop(WORKSPACE_BAR)
    except OSError:
        return None

    points = []
    for y in range(shot.height):
        for x in range(shot.width):
            r, g, b = shot.getpixel((x, y))
            if b >= 170 and b - r >= 35 and b - g >= 35:
                points.append((x, y))
    if not points:
        return None

    xs = [p[0] for p in points]
    ys = [p[1] for p in points]
    return (sum(xs) / len(xs) + WORKSPACE_BAR[0],
            sum(ys) / len(ys) + WORKSPACE_BAR[1])


# branding/icons/marks owns the mark list and build/20-customize.sh owns the
# entry wiring table. Reading both from the repo keeps this harness from
# drifting away from what the image builds.
with open(os.path.join(ROOT, "branding", "icons", "marks"), encoding="utf-8") as _marks:
    ICON_NAMES = tuple(line.strip() for line in _marks
                       if line.strip() and not line.strip().startswith("#"))


def wiring_table():
    """The entry -> mark table the build applies, read from the build script."""
    with open(os.path.join(ROOT, "build", "20-customize.sh"), encoding="utf-8") as script:
        text = script.read()
    for body in re.findall(r"<<'EOF'\n(.*?)\nEOF\n", text, re.S):
        rows = [line.split(":", 1) for line in body.splitlines() if ":tomos-" in line]
        if rows:
            return dict(rows)
    raise SystemExit("cannot find the icon wiring table in build/20-customize.sh")
# The leading icon of a launcher row, excluding the title text on the right.
ICON_SLOT = (350, 658, 402, 715)
# Workspace chips in the fixed 1280x800 live session; five chips, 36px apart.
WORKSPACE_BAR = (55, 0, 270, 55)
WORKSPACE_FIRST_CHIP_X = 71.5
WORKSPACE_CHIP_SPACING = 36
ICON_SCALES = (40, 42, 44)
ICON_REF_SIZE = 42
ICON_REF_DIR = f"{ROOT}/branding/icons/launcher"
ICON_REF_BG = (19, 19, 23)
ICON_MIN_SCORE = 0.55
ICON_MIN_MARGIN = 0.12
ICON_MIN_SIZE = 30
ICON_MAX_SIZE = 48
_ICON_REFS = None


def _ncc(template, mean, norm, values):
    """Normalized cross-correlation of one template against a window."""
    mean_b = sum(values) / len(values)
    diff_b = [v - mean_b for v in values]
    norm_b = math.sqrt(sum(v * v for v in diff_b))
    if not norm or not norm_b:
        return -1.0
    return sum((a - mean) * b for a, b in zip(template, diff_b)) / (norm * norm_b)


def _match(shot, template):
    """Return (score, x, y) for the best placement of a template."""
    tp = template.load()
    sp = shot.load()
    tw, th = template.size
    sw, sh = shot.size
    values = [tp[x, y] for y in range(th) for x in range(tw)]
    mean = sum(values) / len(values)
    norm = math.sqrt(sum((v - mean) ** 2 for v in values))
    best = (-2.0, 0, 0)
    for ox in range(sw - tw + 1):
        for oy in range(sh - th + 1):
            window = [sp[ox + x, oy + y] for y in range(th) for x in range(tw)]
            score = _ncc(values, mean, norm, window)
            if score > best[0]:
                best = (score, ox, oy)
    return best


def _load_icon_refs():
    """Load the checked-in launcher references once, for identity matching."""
    global _ICON_REFS
    if _ICON_REFS is not None:
        return
    refs = {}
    for name in ICON_NAMES:
        png = f"{ICON_REF_DIR}/tomos-{name}-{ICON_REF_SIZE}.png"
        try:
            icon = Image.open(png).convert("RGBA")
        except OSError as exc:
            raise SystemExit(f"cannot read launcher reference {png}: {exc}")
        for size in ICON_SCALES:
            scaled = icon if size == ICON_REF_SIZE else icon.resize((size, size), Image.LANCZOS)
            bounds = scaled.getbbox()
            if bounds is None:
                raise SystemExit(f"{png} has no visible mark at {size}px")
            canvas = Image.new("RGB", (size, size), ICON_REF_BG)
            canvas.paste(scaled, (0, 0), scaled)
            refs[(name, size)] = (canvas.convert("L"), bounds)
    _ICON_REFS = refs


def launcher_icon(ppm, expected):
    """Assert the launcher row shows the expected mark, at the right size and place.

    Counting cyan only proved that some ink was present; every mark shares the
    same plate, so it could not tell a folder from sliders. Match the slot
    against each SVG at launcher size instead: the expected mark must win with
    a clear margin, and its rendered bounds must look like a row-sized icon
    centred in the slot.
    """
    try:
        shot = Image.open(ppm).convert("RGB").crop(ICON_SLOT)
    except OSError as exc:
        return False, f"cannot read {ppm}: {exc}"
    _load_icon_refs()
    gray = shot.convert("L")

    matches = {}
    for (name, size), (template, bounds) in _ICON_REFS.items():
        score, ox, oy = _match(gray, template)
        if name not in matches or score > matches[name][0]:
            matches[name] = (score, size, bounds, ox, oy)

    score, size, bounds, ox, oy = matches[expected]
    other_name = max((name for name in ICON_NAMES if name != expected),
                     key=lambda name: matches[name][0])
    other_score = matches[other_name][0]
    margin = score - other_score

    ax0, ay0, ax1, ay1 = bounds
    width, height = ax1 - ax0, ay1 - ay0
    cx = ox + (ax0 + ax1) / 2
    cy = oy + (ay0 + ay1) / 2
    slot_w, slot_h = shot.size
    centred = (slot_w * 0.15 <= cx <= slot_w * 0.85 and
               slot_h * 0.15 <= cy <= slot_h * 0.85)

    problems = []
    if score < ICON_MIN_SCORE:
        problems.append(f"match {score:.2f}<{ICON_MIN_SCORE:.2f}")
    if margin < ICON_MIN_MARGIN:
        problems.append(f"leads {other_name} by only {margin:.2f}")
    if not (ICON_MIN_SIZE <= width <= ICON_MAX_SIZE and
            ICON_MIN_SIZE <= height <= ICON_MAX_SIZE and
            0.8 <= width / height <= 1.25):
        problems.append(f"mark is {width}x{height}px")
    if not centred:
        problems.append(f"mark centre ({cx:.0f},{cy:.0f}) is outside the slot")

    detail = (f"{expected} match={score:.2f}, {other_name}={other_score:.2f}, "
              f"margin={margin:.2f}, size={size}px, bbox={width}x{height} "
              f"at ({cx:.0f},{cy:.0f})")
    if problems:
        detail += " :: " + "; ".join(problems)
    return not problems, detail


def launcher_icon_selftest():
    """Prove the matcher accepts the right mark but rejects blank and wrong ones."""
    with tempfile.TemporaryDirectory(prefix="tomos-launcher-selftest-") as tmp:
        blank_path = os.path.join(tmp, "blank.png")
        Image.new("RGB", (1280, 800), ICON_REF_BG).save(blank_path)
        blank_ok, blank_detail = launcher_icon(blank_path, "editor")

        icon = Image.open(f"{ICON_REF_DIR}/tomos-editor-{ICON_REF_SIZE}.png").convert("RGBA")
        shot = Image.new("RGB", (1280, 800), ICON_REF_BG)
        shot.paste(icon, ICON_SLOT[:2], icon)
        crop_path = os.path.join(tmp, "editor-slot.png")
        shot.save(crop_path)
        right_ok, right_detail = launcher_icon(crop_path, "editor")
        wrong_ok, wrong_detail = launcher_icon(crop_path, "terminal")

    ok = right_ok and not blank_ok and not wrong_ok
    detail = (f"editor={'matched' if right_ok else 'rejected'}; "
              f"blank={'rejected' if not blank_ok else 'matched'}; "
              f"terminal={'rejected' if not wrong_ok else 'matched'}")
    if not ok:
        detail += f" :: right[{right_detail}] blank[{blank_detail}] wrong[{wrong_detail}]"
    return ok, detail


def main():
    log("booting the ISO")
    qlog = open(QEMULOG, "wb")
    qemu = subprocess.Popen([
        "qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-m", "3072", "-smp", "4",
        "-machine", "q35", "-device", "VGA", "-display", "none",
        "-cdrom", ISO, "-boot", "d", "-no-reboot",
        "-monitor", f"unix:{MON},server,nowait",
        "-serial", f"unix:{SER},server,nowait",
        "-nic", "user,model=e1000",
    ], stdout=qlog, stderr=subprocess.STDOUT)
    try:
        ser = Serial(connect(SER, 60))
        mon = Monitor(connect(MON, 60))
        return run_checks(ser, mon)
    finally:
        qemu.terminate()
        try:
            qemu.wait(timeout=15)
        except subprocess.TimeoutExpired:
            qemu.kill()
        qlog.close()


def run_checks(ser, mon):
    results = []

    def check(name, ok, detail=""):
        results.append((name, ok, detail))
        log(("PASS " if ok else "FAIL ") + name + (("  :: " + detail.splitlines()[0]) if detail else ""))
        return ok

    # The icon matcher is only useful if it can fail; run it on a blank slot
    # and on the wrong mark before trusting it on the live launcher.
    selftest_ok, selftest_detail = launcher_icon_selftest()
    check("the launcher icon matcher rejects blank and mismatched crops",
          selftest_ok, selftest_detail)

    # --- boot to the live login prompt ---------------------------------------
    if not ser.wait(r"tomos login:", 300):
        check("live system reaches a login prompt", False, ser.buf[-800:].decode("utf-8", "replace"))
        return finish(results)
    log("at the live login prompt; signing in on the serial console")
    ser.send("tomos\n")
    ser.wait(r"Password:", 30)
    ser.send("neon\n")
    # only output after the login counts: boot text can contain prompt-like noise
    ser.buf = b""
    if not ser.wait(r"[$#]\s", 90):
        check("serial login as the live user", False, ser.buf[-800:].decode("utf-8", "replace"))
        return finish(results)
    check("live system boots to a login prompt and accepts the live user", True)

    # --- graphical sign-in at ly --------------------------------------------
    st, out = ser.run("systemctl is-active ly@tty2.service", 30)
    check("ly is the live display manager", out.strip() == "active", out)
    time.sleep(6)

    # give ly time to paint, then confirm the framebuffer is not blank
    for _ in range(60):
        ppm = mon.shot("greeter")
        if painted(ppm) > 0.002:
            break
        time.sleep(2)
    greeter = ppm
    check("ly paints a login screen", painted(greeter) > 0.002, f"lit={painted(greeter):.4%}")

    log("typing the live credentials at ly")
    mon.keys(*(["backspace"] * 12))
    mon.keys(*list("tomos"))
    time.sleep(0.6)
    mon.keys("tab")
    time.sleep(0.6)
    mon.keys(*list("neon"))
    time.sleep(0.6)
    mon.keys("ret")

    hypr = None
    for _ in range(90):
        st, out = ser.run("pgrep -x Hyprland", 15)
        if out.strip().isdigit():
            hypr = out.strip()
            break
        time.sleep(1)
    check("Hyprland starts after signing in", hypr is not None, out)

    HYPRENV = ('export XDG_RUNTIME_DIR=/run/user/1000; '
               'export WAYLAND_DISPLAY=$(basename $(ls /run/user/1000/wayland-* 2>/dev/null | head -1)); '
               'export HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr 2>/dev/null | head -1); ')

    # the wallpaper and the installer both take a while on software rendering:
    # wait for a window to actually be drawn rather than sampling once
    desktop = None
    for _ in range(60):
        time.sleep(3)
        desktop = mon.shot("desktop")
        if painted(desktop) > 0.05:
            break
    check("the desktop paints", painted(desktop or "") > 0.05, f"lit={painted(desktop or ''):.2%}")

    if hypr:
        st, out = ser.run(HYPRENV + "hyprctl version", 30)
        check("hyprctl can talk to the running compositor", st == 0 and "Hyprland" in out, out)
        st, out = ser.run(HYPRENV + "hyprctl monitors", 30)
        check("the compositor has a working output",
              "Monitor" in out and "disabled: false" in out and "focused: yes" in out, out[:400])
        st, out = ser.run(HYPRENV + "hyprctl clients | grep -E '^Window|class:'", 30)
        log("windows at startup:\n" + out)

    # --- the shell bar -------------------------------------------------------
    # tomos-shell seeds the wallpaper with the Python CLI before exec'ing
    # quickshell, which takes a while on software rendering. Wait for the real
    # process: the wallpaper helper also matches "caelestia" and made the old
    # check pass while the bar was still missing.
    shell = None
    for _ in range(120):
        st, out = ser.run("pgrep -x quickshell", 15)
        if out.strip().isdigit():
            shell = out.strip()
            break
        time.sleep(2)
    check("the caelestia shell process starts", shell is not None, out)
    if shell is None:
        st, journal = ser.run("journalctl -b --no-pager | grep -iE 'quickshell|caelestia|tomos-shell' | tail -30", 45)
        log("shell journal:\n" + journal)
    # quickshell maps the bar a moment after the process appears; poll briefly
    # instead of sampling once and calling a startup race a missing bar.
    layer = ""
    for _ in range(30):
        st, layer = ser.run(HYPRENV + "hyprctl layers | grep -i caelestia | head -6", 30)
        if "caelestia" in layer.lower():
            break
        time.sleep(2)
    check("the shell has a layer surface (bar)", "caelestia" in layer.lower(), layer)
    st, out = ser.run("pgrep -af cava | head -2", 20)
    log("cava: " + (out or "(not running)"))
    st, out = ser.run("ldd /usr/bin/quickshell | grep 'not found' || echo libs-ok", 30)
    check("quickshell has no missing libraries", "libs-ok" in out, out)

    # --- active workspace dot ------------------------------------------------
    # Neither the chip id nor Hyprland's keybinds were reliable here, so focus
    # workspaces through hyprctl and inspect the bar's primary accent directly.
    if hypr:
        log("switching workspaces to check the active-workspace dot")
        ok = True
        positions = []
        for ws in (1, 3, 5):
            ser.run(HYPRENV + f"hyprctl dispatch workspace {ws}", 30)
            active_ws = None
            for _ in range(20):
                st, active = ser.run(HYPRENV + "hyprctl activeworkspace", 20)
                match = re.search(r"workspace ID (\d+)", active)
                active_ws = int(match.group(1)) if match else None
                if active_ws == ws:
                    break
                time.sleep(0.5)
            time.sleep(1.5)  # let the chip and its dot finish moving
            dot = workspace_dot(mon.shot(f"workspace-{ws}"))
            expected = WORKSPACE_FIRST_CHIP_X + (ws - 1) * WORKSPACE_CHIP_SPACING
            ok = ok and active_ws == ws and dot is not None and abs(dot[0] - expected) <= 6
            positions.append(f"ws{ws}: active={active_ws}, dot={dot}, expected x={expected:.0f}")
        ser.run(HYPRENV + "hyprctl dispatch workspace 1", 30)
        time.sleep(1)
        check("the active-workspace dot follows the focused chip", ok, "; ".join(positions))

    # --- installer -----------------------------------------------------------
    installer = False
    for _ in range(30):
        st, out = ser.run("pgrep -af tomos-installer | head -2", 20)
        if out.strip():
            installer = bool(re.search(r"tomos-installer", out))
            break
        time.sleep(2)
    check("the installer opens by itself on live media", installer, out)
    if hypr:
        # the process starts before its window maps, so poll instead of sampling
        window = ""
        for _ in range(60):
            st, window = ser.run(HYPRENV + "hyprctl clients | grep -iE '^Window|class:'", 20)
            if "org.tomos.Installer" in window:
                break
            time.sleep(2)
        check("the installer has a window on the desktop", "org.tomos.Installer" in window, window)

    # --- custom icon set -----------------------------------------------------
    icon_names = tuple(f"tomos-{n}" for n in ICON_NAMES)
    st, out = ser.run(f"for i in {' '.join(ICON_NAMES)}; do "
                      "test -s /usr/share/icons/hicolor/scalable/apps/tomos-$i.svg && echo $i; done", 30)
    check("every custom icon is installed in hicolor",
          all(i in out.split() for i in ICON_NAMES), out)
    st, out = ser.run("grep -h '^Icon=' /usr/share/applications/tomos-installer.desktop "
                      "/usr/share/applications/tomos-worddocedit.desktop", 30)
    check("installer and editor desktop entries use the custom icons",
          "Icon=tomos-installer" in out and "Icon=tomos-editor" in out, out)
    # Every row of the build's wiring table must land on the entry it names.
    # One check covers all of them, including the entries the launcher never
    # lists (imv and qemu are NoDisplay) and the secondary ones (disk image
    # mounter, gcr prompter, bulk rename).
    wiring = wiring_table()
    st, out = ser.run("for e in " + " ".join(wiring) +
                      "; do echo \"$e $(grep -m1 '^Icon=' /usr/share/applications/$e)\"; done", 40)
    got = {}
    for entry_line in out.strip().splitlines():
        parts = entry_line.split()
        if len(parts) == 2:
            got[parts[0]] = parts[1]
    wrong = [f"{e} -> {got.get(e, 'missing')}" for e, icon in wiring.items()
             if got.get(e) != f"Icon={icon}"]
    check("every wired desktop entry names its tomos mark", not wrong,
          "; ".join(wrong) or f"{len(wiring)} entries ok")
    st, out = ser.run("test -s /usr/lib/x86_64-linux-gnu/qt6/plugins/imageformats/libqsvg.so && "
                      "test -s /usr/lib/x86_64-linux-gnu/qt6/plugins/iconengines/libqsvgicon.so "
                      "&& echo qsvg-ok", 20)
    check("Qt has the SVG image and icon engine plugins", "qsvg-ok" in out, out)
    st, out = ser.run("missing=; for i in " + " ".join(ICON_NAMES) +
                      "; do for s in 16 24 32; do test -s "
                      "/usr/share/icons/hicolor/${s}x${s}/apps/tomos-$i.png "
                      "|| missing=\"$missing $i/${s}px\"; done; done; "
                      "echo \"${missing:-all-present}\"", 30)
    check("every mark is rasterised at 16/24/32 px", "all-present" in out, out)
    # Resolve the names the way the launcher does when it draws the app grid;
    # this also proves the rebuilt hicolor cache indexes the new files.
    pycheck = ("python3 -c \"import gi; gi.require_version('Gtk', '4.0'); "
               "from gi.repository import Gtk; t = Gtk.IconTheme.new(); "
               "t.add_search_path('/usr/share/icons'); t.set_theme_name('hicolor'); "
               f"print(' '.join(n for n in {icon_names!r} if t.has_icon(n)))\"")
    st, out = ser.run(pycheck, 45)
    resolved = out.split()
    check("GTK resolves every icon from the installed theme",
          all(n in resolved for n in icon_names), out)

    if hypr:
        # The launcher is the app grid the entries and icons feed. Toggle it
        # through the shell's own IPC: a QEMU key chord did not reach
        # Hyprland's global shortcut, so a screenshot then just showed the
        # desktop. Search is typed into the launcher once it is open.
        log("opening the launcher to look at the app icons")
        st, out = ser.run(HYPRENV + "qs -c caelestia ipc show | head -10", 30)
        log(f"shell ipc list (status {st}):\n{out}")
        st, out = ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 45)
        log(f"toggle launcher (status {st}): {out!r}")
        time.sleep(4)
        st, is_open = ser.run(HYPRENV + "qs -c caelestia ipc call drawers isOpen launcher", 20)
        check("the shell's drawer IPC opens the launcher", is_open.strip() == "1",
              f"status={st} out={is_open!r}")

        launcher = mon.shot("launcher")
        check("the launcher paints over the desktop", painted(launcher) > 0.05,
              f"lit={painted(launcher):.2%}")

        # "editor" is not in the entry's Name; this exercises the Keywords line.
        mon.keys(*list("editor"))
        time.sleep(3)
        st, is_open = ser.run(HYPRENV + "qs -c caelestia ipc call drawers isOpen launcher", 20)
        editor_shot = mon.shot("launcher-editor")
        editor_icon, editor_detail = launcher_icon(editor_shot, "editor")
        check("the launcher stays up and filters for the editor",
              is_open.strip() == "1" and painted(editor_shot) > 0.05 and editor_icon,
              f"open={is_open.strip()} lit={painted(editor_shot):.2%} {editor_detail}")

        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(1)
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(3)
        mon.keys("ctrl-a", "backspace")
        mon.keys(*list("install"))
        time.sleep(3)
        st, is_open = ser.run(HYPRENV + "qs -c caelestia ipc call drawers isOpen launcher", 20)
        installer_shot = mon.shot("launcher-installer")
        installer_icon, installer_detail = launcher_icon(installer_shot, "installer")
        check("the launcher stays up and filters for the installer",
              is_open.strip() == "1" and painted(installer_shot) > 0.05 and installer_icon,
              f"open={is_open.strip()} lit={painted(installer_shot):.2%} {installer_detail}")

        # Look the entries up by the name the launcher actually searches, and
        # keep a screenshot of each row.
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(1)
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(3)
        for term, icon in (("kitty", "terminal"), ("thunar", "files"),
                           ("hyprmod", "settings"), ("web", "browser"),
                           # a spread of the rest: enough to prove the
                           # launcher paints the new shapes at 42 px; the
                           # wiring check above covers every entry
                           ("mpv", "video"), ("zathura", "reader"),
                           ("virtual", "vms"), ("roller", "archive"),
                           ("htop", "monitor"), ("galculator", "calculator")):
            mon.keys("ctrl-a", "backspace")
            mon.keys(*list(term))
            time.sleep(2)
            shot = mon.shot(f"launcher-{term}")
            icon_ok, icon_detail = launcher_icon(shot, icon)
            check(f"the launcher lists the {term} entry with its tomos icon",
                  painted(shot) > 0.05 and icon_ok,
                  f"lit={painted(shot):.2%} {icon_detail}")
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(1)

    # --- networking ----------------------------------------------------------
    net_ok = False
    detail = ""
    for _ in range(60):
        st, out = ser.run("ip -4 -o addr show scope global | head -3", 20)
        detail = out
        if re.search(r"inet (\d+\.)", out):
            net_ok = True
            break
        time.sleep(2)
    check("the wired interface gets an address from NetworkManager", net_ok, detail)
    st, out = ser.run("nmcli -t -f DEVICE,TYPE,STATE device | head -5", 30)
    log("nmcli:\n" + out)
    st, out = ser.run("ip route show default", 20)
    check("there is a default route", "default via" in out, out)
    # this resolv.conf answers with AAAA first, so an IPv4-only match is wrong
    st, out = ser.run("getent hosts deb.debian.org || resolvectl query deb.debian.org 2>&1 | head -3", 40)
    check("names resolve (DNS)",
          bool(re.search(r"\b\d+\.\d+\.\d+\.\d+\b|\b[0-9a-f]+:[0-9a-f:]+\b", out))
          and "not found" not in out.lower() and "nxdomain" not in out.lower(), out)
    st, out = ser.run("curl -sS -m 20 -o /dev/null -w 'HTTP %{http_code}' https://deb.debian.org/", 40)
    check("an https fetch over the network succeeds", "HTTP 200" in out or "HTTP 301" in out, out)

    # --- chrome --------------------------------------------------------------
    st, out = ser.run("google-chrome-stable --version", 60)
    check("chrome reports its version", "Google Chrome" in out, out)
    st, out = ser.run("ldd /opt/google/chrome/chrome | grep 'not found' || echo libs-ok", 60)
    check("chrome has no missing libraries", "libs-ok" in out, out)

    if hypr:
        log("launching chrome in the session")
        ser.run(HYPRENV + 'hyprctl dispatch exec "google-chrome-stable --no-first-run '
                '--no-default-browser-check"', 30)
        # A cold first start with software rendering takes a couple of minutes;
        # the window itself is the proof, not a stray chrome helper process.
        chrome = False
        for _ in range(75):
            st, out = ser.run(HYPRENV + "hyprctl clients | grep -iE '^Window|class:'", 20)
            # Chrome's first-run terms window has an empty class, so the title is
            # the reliable marker as well as the class of ordinary windows
            if re.search(r"chrome|google", out, re.I):
                chrome = True
                break
            time.sleep(2)
        log("windows with chrome started:\n" + out)
        check("chrome opens a browser window on the desktop", chrome, out)
        chrome_shot = mon.shot("chrome")
        check("the screen shows the desktop with chrome on it", painted(chrome_shot) > 0.05,
              f"lit={painted(chrome_shot):.2%}")

    # --- the toolchain really is gone ---------------------------------------
    st, out = ser.run("for c in gcc g++ cc clang; do command -v $c || echo no-$c; done", 30)
    check("no C/C++ compiler in the live image",
          not re.search(r"(/usr/bin/|/usr/sbin/)(gcc|g\+\+|cc|clang)\b", out), out)
    # Build tools are not -dev packages, so they have their own sweep: the ones
    # nothing depends on must be gone. binutils is kept only because hyprland
    # declares it, and that exception has to stay justified.
    st, out = ser.run("for c in make cmake ninja pkg-config autoconf automake libtool; "
                      "do command -v $c || echo no-$c; done", 30)
    check("no build tools nothing depends on",
          not re.search(r"(/usr/bin/|/usr/sbin/)(make|cmake|ninja|pkg-config|autoconf|automake|libtool)\b", out), out)
    st, out = ser.run("dpkg-query -W -f='${db:Status-Abbrev}' binutils 2>/dev/null; echo; "
                      "dpkg -s hyprland | grep -o 'binutils' | head -1", 30)
    binutils_justified = "ii" in out and "binutils" in out
    check("remaining binutils is a declared dependency of an installed package",
          binutils_justified, out)
    st, out = ser.run("for c in ld as; do command -v $c || echo no-$c; done", 30)
    log("assembler/linker present only via hyprland's binutils dependency:\n" + out)
    st, out = ser.run("dpkg -l | awk '$1==\"ii\" && $2 ~ /-dev$/ {print $2}' | head -20; "
                      "dpkg -l | awk '$1==\"ii\" && $2 ~ /-dev$/ {n++} END {print \"count=\" n+0}'", 40)
    check("no -dev packages installed", "count=0" in out, out)

    # --- plugin containment -------------------------------------------------
    # A healthy plugin must still load through the deferral, a broken one must
    # cost only itself, and --no-plugins must load nothing at all. Each case is
    # a shell restart, because the plugin gate only runs at startup.
    if hypr:
        marker = "/tmp/tomos-plugin-marker"
        plugins_dir = "~/.config/caelestia/plugins"
        plugins_json = "~/.local/state/caelestia/plugins.json"

        def set_enabled(names):
            files = ",".join(f'"{name}":true' for name in names)
            ser.run(f"printf '%s' '{{\"enabled\":{{{files}}}}}' > {plugins_json}", 20)

        def shell_state():
            st, state = ser.run(f"cat {plugins_json} 2>/dev/null || echo none", 20)
            return state.strip()

        def marker_present():
            st, out = ser.run(f"test -e {marker} && echo yes || echo no", 15)
            return "yes" in out

        def restart_shell(extra=""):
            ser.run("pkill -x quickshell", 20)
            for _ in range(30):
                st, alive = ser.run("pgrep -x quickshell || true", 15)
                if not alive.strip():
                    break
                time.sleep(1)
            # the subshell keeps the `&` off the end of the line: ser.run appends
            # "; echo TOK=$?", which does not parse after a bare background job
            ser.run(HYPRENV + "( sleep 0.1; /usr/local/bin/tomos-shell " + extra +
                    "< /dev/null > /tmp/tomos-shell-restart.log 2>&1 & )", 20)
            out = ""
            for _ in range(30):
                time.sleep(2)
                # IPC answering is the shell being up. A pgrep hit was required
                # here too, which races a restart that is still opening its
                # socket and failed a run where the shell was in fact serving.
                st, out = ser.run(HYPRENV + "qs -c caelestia ipc show 2>&1 | head -3", 20)
                if out.strip() and "error" not in out.lower():
                    return True, out
            return False, out

        st, out = ser.run(f"mkdir -p {plugins_dir}/Marker {plugins_dir}/Broken && "
                          "printf '%s\\n' 'import QtQuick' 'import Quickshell' 'Item {' "
                          f"'    Component.onCompleted: Quickshell.execDetached([\"touch\", \"{marker}\"])' '}}' "
                          f"> {plugins_dir}/Marker/Main.qml && "
                          "printf '%s\\n' 'import QtQuick' 'Item {' '    not qml at all' '}' "
                          f"> {plugins_dir}/Broken/Main.qml && echo plugins-written", 30)
        check("a healthy and a broken plugin can be installed", "plugins-written" in out, out)

        # 1. a healthy plugin still loads through the deferral: the gate must not
        #    turn into a switch that silently loads nothing
        set_enabled(["Marker"])
        ser.run(f"rm -f {marker}", 15)
        up, ipc = restart_shell()
        time.sleep(4)
        check("the shell starts with a plugin enabled", up, ipc)
        present = marker_present()
        check("a healthy plugin still loads", present, "marker present" if present else "no marker")

        # 2. the broken one is switched off and saved off; the shell stays up
        set_enabled(["Marker", "Broken"])
        ser.run(f"rm -f {marker}", 15)
        up, ipc = restart_shell()
        check("the shell restarts with a broken plugin enabled", up, ipc)
        time.sleep(6)
        state = shell_state()
        check("a plugin that fails to load is switched off and saved off",
              "Broken" not in state, state)
        present = marker_present()
        check("the healthy plugin still loads beside it", present,
              "marker present" if present else "no marker")
        st, ipc = ser.run(HYPRENV + "qs -c caelestia ipc call drawers isOpen launcher", 25)
        check("the shell still answers IPC after the failure", ipc.strip() in ("0", "1"), ipc)
        log("shell log after the failed plugin:\n" + ser.run("tail -20 /tmp/tomos-shell-restart.log", 20)[1])

        # 3. --no-plugins loads nothing, and leaves the saved state alone
        set_enabled(["Marker", "Broken"])
        ser.run(f"rm -f {marker}", 15)
        up, ipc = restart_shell("--no-plugins")
        check("the shell starts with --no-plugins", up, ipc)
        time.sleep(5)
        present = marker_present()
        check("--no-plugins loads no plugins at all", not present, "marker present" if present else "no marker")
        state = shell_state()
        check("--no-plugins leaves the saved state alone",
              "Marker" in state and "Broken" in state, state)

        # leave the session as it was: no plugin folders, no saved state
        ser.run(f"rm -rf {plugins_dir}/Marker {plugins_dir}/Broken", 20)
        ser.run(f"printf '%s' '{{\"enabled\":{{}}}}' > {plugins_json}", 20)

    return finish(results)


def finish(results):
    for name in ("greeter", "desktop", "chrome", "launcher", "launcher-editor", "launcher-installer",
                 "workspace-1", "workspace-3", "workspace-5"):
        p = f"{DIR}/{name}.ppm"
        if os.path.exists(p):
            Image.open(p).save(f"{DIR}/{name}.png")
    passed = sum(1 for _, ok, _ in results if ok)
    log(f"{passed}/{len(results)} checks passed")
    for name, ok, _ in results:
        print(("  PASS  " if ok else "  FAIL  ") + name)
    print("\nscreenshots and logs in " + DIR)
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
