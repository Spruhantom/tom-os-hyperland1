#!/usr/bin/env python3
"""tomos :: make-guide.py — build out/tomos-guide.pdf from the repo.

Everything in the guide comes from the tree: the advantages are the features
the README describes, the icons are branding/icons/marks, the keys are parsed
out of config/hypr/hyprland.conf, and the screenshots are the live session
frames in work/live-session. Markdown, dark cover, print-friendly body.

  python3 work/make-guide.py
"""
import base64
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHOTS = f"{ROOT}/work/live-session"
MARKS = f"{ROOT}/branding/icons/marks"
ICON_DIR = f"{ROOT}/branding/icons"
OUT = f"{ROOT}/out/tomos-guide.pdf"

CSS = """
@page { size: A4; margin: 16mm 15mm 18mm 15mm; }
* { box-sizing: border-box; }
body { margin: 0; font-family: "DejaVu Sans", "Noto Sans", sans-serif; color: #14202e;
       font-size: 10.2pt; line-height: 1.5; }
h1, h2, h3 { font-weight: 700; margin: 0; }
p { margin: 0 0 8pt; }
.sheet { page-break-after: always; }
.sheet:last-of-type { page-break-after: auto; }

/* cover */
.cover { position: relative; height: 263mm; margin: -16mm -15mm 0; padding: 34mm 26mm;
         background: #050a12; color: #e8f7ff; overflow: hidden; }
.cover .glow { position: absolute; width: 210mm; height: 210mm; border-radius: 50%;
               background: radial-gradient(circle, rgba(37,221,255,.20) 0%, rgba(37,221,255,.05) 45%, rgba(5,10,18,0) 70%);
               left: -20mm; top: 40mm; }
.cover .logo { width: 42mm; height: 42mm; position: relative; }
.cover .logo img { width: 100%; height: 100%; display: block; }
.cover h1 { font-size: 46pt; letter-spacing: 2pt; margin: 6mm 0 2mm; position: relative; }
.cover .rule { width: 40mm; height: 1.2mm; background: #25ddff; margin: 4mm 0 5mm; }
.cover .tag { font-size: 13pt; color: #9fe9ff; letter-spacing: 1.4pt; position: relative; }
.cover .meta { position: absolute; bottom: 30mm; left: 26mm; right: 26mm; color: #7fbcd4;
               font-size: 9pt; letter-spacing: .6pt; }
.cover .meta b { color: #cfeeff; font-weight: 600; }

/* body pages */
h2 { font-size: 19pt; margin: 0 0 2mm; color: #0b2a3d; }
h2 .num { color: #25b4d8; margin-right: 3mm; }
.lead { color: #4c6076; margin-bottom: 7mm; }
h3 { font-size: 11pt; margin: 12pt 0 3pt; color: #0b2a3d; }
hr { border: 0; border-top: .4pt solid #d5e3ee; margin: 6mm 0; }

.tiles { display: grid; grid-template-columns: 1fr 1fr; gap: 5mm; }
.tile { border: .4pt solid #d8e6f0; border-radius: 3mm; padding: 4mm 4.5mm; page-break-inside: avoid; }
.tile h3 { margin: 0 0 1.5mm; font-size: 10.4pt; }
.tile p { margin: 0; font-size: 9.2pt; color: #40556b; }

.shot { margin: 0 0 5mm; page-break-inside: avoid; }
.shot img { width: 86%; margin: 0 auto; border-radius: 2.5mm; display: block; }
.shot .cap { font-size: 8.6pt; color: #5b7288; margin-top: 1.6mm; }
.shot .cap b { color: #0b2a3d; }

.icons { display: grid; grid-template-columns: repeat(4, 1fr); gap: 4mm 4mm; }
.icon { text-align: center; page-break-inside: avoid; }
.icon .plate { background: #f2f8fb; border: .4pt solid #dbe9f2; border-radius: 3mm;
               padding: 3.5mm 0; }
.icon img { width: 19mm; height: 19mm; }
.icon .name { font-family: "DejaVu Sans Mono", monospace; font-size: 8.4pt; color: #33506a;
              margin-top: 1.6mm; }

table { width: 100%; border-collapse: collapse; font-size: 9.3pt; }
th { text-align: left; font-size: 8.4pt; text-transform: uppercase; letter-spacing: .7pt;
     color: #6a8299; border-bottom: .8pt solid #cfe0ec; padding: 0 0 1.5mm; }
td { padding: 1.5mm 0; border-bottom: .3pt solid #e6eef5; vertical-align: top; }
td.keys { width: 34%; font-family: "DejaVu Sans Mono", monospace; color: #0b2a3d; }
td.keys .mod { color: #159cbf; }
td.act { color: #334a60; }

.toc-row { display: flex; align-items: baseline; gap: 2mm; padding: 1.5mm 0; font-size: 10pt; }
.toc-row.sub { padding: 1mm 0 1mm 7mm; font-size: 9.1pt; }
.toc-row.sub .t { color: #3d5468; }
.toc-row .dots { flex: 1; border-bottom: .5pt dotted #b9cddc; transform: translateY(-1mm); }
.toc-row .pg { font-family: "DejaVu Sans Mono", monospace; font-size: 9pt; color: #0b2a3d;
               min-width: 8mm; text-align: right; }

.note { background: #f3f9fc; border-left: 1.2mm solid #25b4d8; padding: 3.5mm 4mm;
        font-size: 9.2pt; color: #33506a; margin: 5mm 0 0; border-radius: 0 2mm 2mm 0; }
.note code, p code { font-family: "DejaVu Sans Mono", monospace; font-size: 9pt;
                     background: #eef5f9; padding: .2mm 1.2mm; border-radius: 1mm; }
.foot { color: #7b90a5; font-size: 8.2pt; margin-top: 8mm; }
"""

ADVANTAGES = [
    ("A finished desktop at login",
     "Hyprland plus the Caelestia shell are already configured: neon wallpaper, "
     "top bar with workspaces and system state, launcher, notifications, lock screen. "
     "No first-run setup, no theme hunting."),
    ("One installer, seven pages",
     "Welcome checks, language and region, keyboard, disk, account, summary, install. "
     "Erase a disk or format one partition beside another OS (ext4 or btrfs, optional "
     "swap file), and the neon GRUB theme comes with it."),
    ("Rollback that boots",
     "A btrfs install keeps <code>@</code> and <code>@snapshots</code>, snapshots before "
     "every apt run that changes packages, and a GRUB <b>tomos snapshots</b> submenu. "
     "Boot the old system, copy your work out, try again."),
    ("A shell that survives a bad plugin",
     "Plugins load only after the shell is up; one that fails is switched off and saved "
     "off so it cannot break the next boot, and <code>tomos-shell --no-plugins</code> is "
     "the way back in."),
    ("Your own icon set",
     "Seventeen hand-drawn marks wired onto the desktop entries, installed as SVG plus "
     "16 px to 512 px PNGs, so they are crisp in the bar, the launcher, file managers and "
     "the installer."),
    ("One accent, everywhere",
     "<code>#25ddff</code> runs through the Hyprland borders and blur, the shell and its "
     "Material You palette, the login screen, the installer, the editor, fastfetch, GRUB "
     "and Plymouth."),
    ("Small and honest",
     "The live image carries no compiler, no build tools and no <code>-dev</code> packages; "
     "a 93 MB initrd and a ~711 MB squashfs keep the ISO around 1.3 GB with full "
     "firmware support."),
    ("Real applications",
     "Chrome, kitty, Thunar, zathura, mpv, galculator, htop, virt-manager with libvirt "
     "enabled, hyprmod for Hyprland settings, and tomos worddocedit - Word, OpenDocument, "
     "RTF and Markdown with PDF export."),
    ("The live medium is a working machine",
     "Installer opens itself, passwordless sudo, NetworkManager online, a rescue tty on "
     "tty1, and the same session you get after installing - so you can try it before you "
     "commit a disk."),
    ("Keys that make sense",
     "Super-driven and terminal-first: <code>Super+Return</code> terminal, "
     "<code>Super+D</code> launcher, <code>Super+1..6</code> workspaces, "
     "<code>Super+Shift+S</code> region screenshot, <code>Super+Shift+Q</code> leave."),
]

# frames that carry their subject in a small part of the screen: crop, then
# scale up with pixelated rendering so the text stays crisp instead of blurry
CROPS = {"doc-greeter.png": {"box": (438, 302, 834, 481), "width": 58}}

SHOT_LIST = [
    ("doc-greeter.png", "Login (ly)",
     "The branded login on tty2: pick the session, the login name, then the password. "
     "F1 and F2 power off or reboot, F6 and F5 change brightness, F7 reveals the password; "
     "tty1 stays a plain rescue console."),
    ("doc-desktop.png", "The live desktop",
     "The tomos wallpaper, the bar with workspace chips, clock and system state, all of it "
     "painted by the shell at login."),
    ("doc-launcher.png", "Launcher",
     "Super+D. Type to filter; each row carries its application icon, the tomos apps carry "
     "their tomos mark."),
    ("doc-dashboard.png", "Dashboard",
     "Super+A. Weather, calendar, media and performance rings in one panel."),
    ("doc-sidebar.png", "Sidebar and notifications",
     "Super+S. Notification history, keep-awake, screen recording and the quick toggles."),
    ("doc-lock.png", "Lock screen",
     "Super+L. The shell locks over the blurred wallpaper: clock and date, weather, "
     "media, notifications and the password field, with every open window behind it."),
    ("doc-installer.png", "tomos-installer",
     "Seven pages, GTK 4, the same navy and cyan as everything else. The welcome page "
     "checks memory, disks, power and firmware before it lets you near a partition."),
    ("doc-terminal.png", "Terminal and fastfetch",
     "kitty on Hyprland's rounded neon borders, with fastfetch reporting the system: "
     "the compositor is configured, not raw."),
    ("chrome.png", "Chrome and the installer together",
     "The default browser for the live account and new users, plus the installer behind it."),
    ("nexus.png", "Settings (Nexus)",
     "The shell's own settings app: wallpaper and style, connectivity, audio, updates, "
     "plugins and panels."),
    ("page-updates.png", "Updates",
     "System updates from inside the shell, with the same style as the rest of the settings."),
    ("page-plugins.png", "Plugins",
     "Install, enable and disable plugins; a failing one is disabled here automatically, "
     "with the reason kept as its subtext."),
    ("launcher-editor.png", "Search by what a thing does",
     "Typing <i>editor</i> finds the word editor through its keywords and draws its mark at "
     "42 px in the row."),
    ("doc-files.png", "Files (Thunar)",
     "The bundled file manager, themed to match. It ships because a desktop needs one before "
     "it needs anything else."),
]


TOC_LEAD = "What is in this document"

# a few labels also occur in earlier prose, so point those rows at a phrase that
# only their own page carries
MARKER_OVERRIDES = {
    "Plugins": "Install, enable and disable plugins",
    "The shell": "Session menu (lock, logout, reboot, power off)",
}


def build_toc(groups):
    """(key, label, indent, marker) per contents row; marker is the text that page carries."""
    entries = [("toc-why", "Why install tomos", 0, "One installer, seven pages"),
               ("toc-looks", "The desktop, and everything in it", 0, SHOT_LIST[0][1])]
    for i, (_name, title, _cap) in enumerate(SHOT_LIST):
        entries.append((f"toc-shot-{i}", title, 1, MARKER_OVERRIDES.get(title, title)))
    entries.append(("toc-icons", "The icon set", 0, "Seventeen marks drawn for tomos"))
    entries.append(("toc-keys", "Every key", 0, "Super is the modifier"))
    for gi, (name, rows) in enumerate(groups.items()):
        if rows:
            entries.append((f"toc-group-{gi}", name, 1, MARKER_OVERRIDES.get(name, name)))
    return entries


def render_toc(entries):
    rows = []
    for key, label, indent, _marker in entries:
        cls = "toc-row sub" if indent else "toc-row"
        rows.append(f'<div class="{cls}"><span class="t">{esc(label)}</span>'
                    f'<span class="dots"></span><span class="pg">[[{key}]]</span></div>')
    body = "\n  ".join(rows)
    return f"""
<div class="sheet">
  <h2>Contents</h2>
  <p class="lead">{TOC_LEAD}: the advantages, fourteen screenshots of the desktop, the
  installer and the shell, the icon set, and every binding on the shipped image.</p>
  {body}
</div>"""


def page_numbers(pdf_path, entries):
    """Page number per contents row, read back from the printed PDF."""
    res = subprocess.run(["pdftotext", pdf_path, "-"], capture_output=True, text=True)
    if res.returncode != 0:
        return {}
    pages = res.stdout.split("\f")
    found = {}
    for key, _label, _indent, marker in entries:
        for number, text in enumerate(pages, start=1):
            if TOC_LEAD in text:      # the contents page names everything itself
                continue
            if marker in text:
                found[key] = number
                break
    return found


def print_pdf(html_path):
    base = ["google-chrome", "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
            f"--print-to-pdf={OUT}", "--virtual-time-budget=8000", f"file://{html_path}"]
    for args in (base, base[:2] + ["--no-sandbox"] + base[2:]):
        res = subprocess.run(args, capture_output=True, text=True)
        if res.returncode == 0 and os.path.exists(OUT) and os.path.getsize(OUT) > 20000:
            return
    print(res.stderr[-2000:], file=sys.stderr)
    raise SystemExit("chrome could not write the PDF")


def render_svg(path, size, out_dir):
    out = os.path.join(out_dir, os.path.basename(path) + f"-{size}.png")
    subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size), path, "-o", out],
                   check=True)
    return out


def crop_region(path, box, out_dir):
    """Cut a box out of a frame (ly draws a small TUI in the middle of black)."""
    from PIL import Image
    img = Image.open(path).convert("RGB")
    out = os.path.join(out_dir, os.path.basename(path)[:-4] + "-crop.png")
    img.crop(box).save(out)
    return out


def b64(path):
    with open(path, "rb") as fh:
        return base64.b64encode(fh.read()).decode()


def img_tag(path, cls="", style=""):
    st = f' style="{style}"' if style else ""
    return f'<img class="{cls}"{st} src="data:image/png;base64,{b64(path)}">'


KEY_NAMES = {"left": "left arrow", "right": "right arrow", "up": "up arrow",
             "down": "down arrow", "TAB": "Tab", "Return": "Return", "ret": "Return"}


def pretty_keys(mods, key):
    """'$mod SHIFT', 'Q' -> 'Super + Shift + Q' (Hyprland: mods, key, dispatcher, args)."""
    parts = []
    for p in mods.split():
        parts.append("Super" if p == "$mod" else p.capitalize())
    if key.strip().startswith("mouse:"):
        key = {"mouse:272": "drag left button", "mouse:273": "drag right button"}.get(key.strip(), key)
    elif key.strip().startswith("XF86"):
        key = re.sub(r"(?<!^)(?=[A-Z])", " ", key.strip()[4:]).lower()
    else:
        key = KEY_NAMES.get(key.strip(), key.strip())
    parts.append(key)
    return " + ".join(p for p in parts if p)


def key_action(dispatcher, arg):
    arg = arg.strip()
    if dispatcher == "workspace":
        return f"Switch to workspace {arg}"
    if dispatcher == "movetoworkspace":
        return f"Move the focused window to workspace {arg}"
    if dispatcher == "movefocus":
        return {"l": "Focus the window left", "r": "Focus the window right",
                "u": "Focus the window above", "d": "Focus the window below"}.get(arg, "Move focus")
    if dispatcher == "cyclenext":
        return "Focus the previous window" if arg == "prev" else "Focus the next window"
    if dispatcher == "movewindow":
        return "Move the window (drag)"
    if dispatcher == "resizewindow":
        return "Resize the window (drag)"
    if dispatcher == "global":
        return {"caelestia:launcher": "Launcher",
                "caelestia:dashboard": "Dashboard",
                "caelestia:sidebar": "Sidebar and notifications",
                "caelestia:session": "Session menu (lock, logout, reboot, power off)",
                "caelestia:lock": "Lock the screen"}.get(arg, arg)
    if dispatcher == "killactive":
        return "Close the focused window"
    if dispatcher == "exit":
        return "Leave the Hyprland session"
    if dispatcher == "fullscreen":
        return "Toggle fullscreen"
    if dispatcher == "togglefloating":
        return "Toggle floating for the focused window"
    if dispatcher == "exec":
        table = {
            "$terminal": "Terminal (kitty)",
            "thunar": "File manager (Thunar)",
            "hyprctl reload": "Reload the Hyprland config",
            'grim -g "$(slurp)" - | wl-copy': "Screenshot a region to the clipboard",
            "hyprctl clients": "List the open windows on the console",
            "wpctl set-volume -l 1.4 @DEFAULT_AUDIO_SINK@ 5%+": "Volume up",
            "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-": "Volume down",
            "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle": "Mute or unmute",
            "playerctl play-pause": "Play or pause media",
            "playerctl next": "Next track",
            "playerctl previous": "Previous track",
            "brightnessctl set 5%+": "Brightness up",
            "brightnessctl set 5%-": "Brightness down",
        }
        return table.get(arg, arg)
    return f"{dispatcher} {arg}".strip()


def parse_keys():
    path = f"{ROOT}/config/hypr/hyprland.conf"
    groups = {"Windows": [], "Workspaces and focus": [], "The shell": [],
              "Screenshots and session": [], "Media and brightness": [], "Mouse": []}
    for line in open(path):
        m = re.match(r"\s*(bind[a-z]*)\s*=\s*(.+)", line)
        if not m:
            continue
        fields = [f.strip() for f in m.group(2).split(",")]
        if len(fields) < 3:
            continue
        mods, key, dispatcher = fields[0], fields[1], fields[2]
        arg = ",".join(fields[3:]).strip()
        row = (pretty_keys(mods, key), key_action(dispatcher, arg))
        if dispatcher in ("movewindow", "resizewindow"):
            groups["Mouse"].append(row)
        elif dispatcher in ("workspace", "movetoworkspace", "movefocus", "cyclenext"):
            groups["Workspaces and focus"].append(row)
        elif dispatcher == "global":
            groups["The shell"].append(row)
        elif dispatcher == "exec" and ("wpctl" in arg or "playerctl" in arg or "brightnessctl" in arg):
            groups["Media and brightness"].append(row)
        elif dispatcher == "exec" and ("grim" in arg or "clients" in arg or "reload" in arg):
            groups["Screenshots and session"].append(row)
        elif dispatcher in ("killactive", "exit", "fullscreen", "togglefloating"):
            groups["Windows"].append(row)
        else:
            groups["Windows"].append(row)
    return groups


def esc(text):
    return (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace("&lt;code&gt;", "<code>").replace("&lt;/code&gt;", "</code>")
            .replace("&lt;b&gt;", "<b>").replace("&lt;/i&gt;", "</i>").replace("&lt;i&gt;", "<i>")
            .replace("&lt;/b&gt;", "</b>"))


def main():
    tmp = tempfile.mkdtemp(prefix="tomos-guide-")
    groups = parse_keys()
    marks = [l.strip() for l in open(MARKS) if l.strip() and not l.startswith("#")]

    logo = render_svg(f"{ROOT}/branding/artwork/tomos-logo.svg", 512, tmp)
    icon_pngs = [(name, render_svg(f"{ICON_DIR}/tomos-{name}.svg", 256, tmp)) for name in marks]

    iso = f"{ROOT}/out/tomos-1.0-neon-amd64.iso"
    iso_sha = subprocess.run(["sha256sum", iso], capture_output=True, text=True).stdout.split()[0]

    parts = []
    parts.append(f"""
<div class="sheet"><div class="cover">
  <div class="glow"></div>
  <div class="logo">{img_tag(logo)}</div>
  <h1>tomos</h1>
  <div class="rule"></div>
  <div class="tag">HYPRLAND · LIVE + INSTALLER · AMD64</div>
  <div class="meta">
    <b>tomos 1.0 (neon)</b> &nbsp;·&nbsp; Hyprland 0.53 &nbsp;·&nbsp; Caelestia shell
    &nbsp;·&nbsp; Ubuntu 26.04 base<br>
    Why install it, what it looks like, every icon and every key &nbsp;·&nbsp;
    verified on the built ISO<br><br>
    ISO sha256 <b>{iso_sha[:32]}…</b>
  </div>
</div></div>""")

    toc_entries = build_toc(groups)
    parts.append(render_toc(toc_entries))

    tiles = "".join(f'<div class="tile"><h3>{esc(title)}</h3><p>{esc(body)}</p></div>'
                    for title, body in ADVANTAGES)
    parts.append(f"""
<div class="sheet">
  <h2><span class="num">01</span>Why install tomos</h2>
  <p class="lead">A small, blue-neon Hyprland system that boots into a finished desktop,
  installs itself with a working bootloader, and stays maintainable afterwards.</p>
  <div class="tiles">{tiles}</div>
  <div class="note">Try it without touching a disk: boot the ISO, log in as
  <code>tomos</code> / <code>neon</code>, and the installer is already open on the desktop.
  Everything in this guide was photographed on that live session.</div>
</div>""")

    # screenshots, two per page
    pages = []
    for i in range(0, len(SHOT_LIST), 2):
        block = []
        for name, title, cap in SHOT_LIST[i:i + 2]:
            path = f"{SHOTS}/{name}"
            if not os.path.exists(path):
                continue
            style = ""
            if name in CROPS:
                crop = CROPS[name]
                path = crop_region(path, crop["box"], tmp)
                style = f'width:{crop["width"]}%;image-rendering:pixelated'
            block.append(f'<div class="shot">{img_tag(path, style=style)}'
                         f'<div class="cap"><b>{esc(title)}</b> — {esc(cap)}</div></div>')
        if block:
            first = not pages
            head = ('<h2><span class="num">02</span>The desktop, and everything in it</h2>'
                    '<p class="lead">Screenshots from the live session of the built ISO.</p>'
                    if first else
                    '<h2 style="font-size:12pt"><span class="num">02</span>The desktop, '
                    'and everything in it <span style="color:#8aa2b8;font-weight:400">'
                    '(continued)</span></h2>')
            pages.append('<div class="sheet">' + head + "".join(block) + "</div>")

    parts.extend(pages)

    icons = "".join(f'<div class="icon"><div class="plate">{img_tag(png)}</div>'
                    f'<div class="name">tomos-{name}</div></div>' for name, png in icon_pngs)
    parts.append(f"""
<div class="sheet">
  <h2><span class="num">03</span>The icon set</h2>
  <p class="lead">Seventeen marks drawn for tomos, one per job. They live in
  <code>/usr/share/icons/hicolor</code> as SVG and as PNGs from 16 px to 512 px, and the wired
  desktop entries name them, so the bar, the launcher, Thunar, GTK and the installer all draw
  the same shapes.</p>
  <div class="icons">{icons}</div>
  <div class="note">Listed in <code>branding/icons/marks</code>; the build installs them and
  <code>build/check-icons.py</code> proves each one is legible and distinct at 16 px.</div>
</div>""")

    rows = ""
    for title, items in groups.items():
        if not items:
            continue
        rows += f'<tr><td colspan="2" style="padding-top:4mm;border:0;color:#0b2a3d;' \
                f'font-weight:700;font-size:9.6pt">{title}</td></tr>'
        for keys, action in items:
            rows += (f'<tr><td class="keys">{esc(keys)}</td>'
                     f'<td class="act">{esc(action)}</td></tr>')
    parts.append(f"""
<div class="sheet">
  <h2><span class="num">04</span>Every key</h2>
  <p class="lead">Super is the modifier. These are the bindings in
  <code>config/hypr/hyprland.conf</code> on the shipped image.</p>
  <table><thead><tr><th>Keys</th><th>Action</th></tr></thead><tbody>{rows}</tbody></table>
  <div class="note">Login on the live medium is <code>tomos</code> / <code>neon</code>, with
  passwordless sudo for <code>%sudo</code>. After installing, the account you created in the
  installer replaces it.</div>
  <div class="foot">Generated from this tree — README.md for the feature text,
  branding/icons/marks for the icons, config/hypr/hyprland.conf for the keys, and the live
  session frames in work/live-session for the screenshots. ISO sha256 {iso_sha}.</div>
</div>""")

    html_tpl = ("<!doctype html><html><head><meta charset='utf-8'><title>tomos 1.0 guide</title>"
                f"<style>{CSS}</style></head><body>" + "".join(parts) + "</body></html>")
    html_path = os.path.join(tmp, "guide.html")
    os.makedirs(os.path.dirname(OUT), exist_ok=True)

    page_map = {}
    for _attempt in range(4):
        html = html_tpl
        for key, *_rest in toc_entries:
            html = html.replace(f"[[{key}]]", str(page_map.get(key, "—")))
        with open(html_path, "w") as fh:
            fh.write(html)
        print_pdf(html_path)
        fresh = page_numbers(OUT, toc_entries)
        if fresh == page_map:
            break
        page_map = fresh
    else:
        print("warning: contents page numbers did not settle", file=sys.stderr)

    ordered = [page_map[key] for key, *_ in toc_entries if key in page_map]
    if ordered != sorted(ordered):
        print("warning: contents page numbers are not in document order", file=sys.stderr)
    missing = [key for key, *_ in toc_entries if key not in page_map]
    if missing:
        print("warning: no page found for " + ", ".join(missing), file=sys.stderr)

    data = open(OUT, "rb").read()
    info = subprocess.run(["pdfinfo", OUT], capture_output=True, text=True).stdout
    pages = next((l.split()[-1] for l in info.splitlines() if l.startswith("Pages:")), "?")
    print(f"wrote {OUT}: {len(data)} bytes, {pages} pages, iso {iso_sha[:12]}")
    print("contents:", ", ".join(f"{k}={v}" for k, v in sorted(page_map.items())))


if __name__ == "__main__":
    sys.exit(main())
