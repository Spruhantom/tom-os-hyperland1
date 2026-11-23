#!/usr/bin/env python3
"""tomos :: doc-shots.py — capture the screenshots the guide needs.

Boots the built ISO in QEMU, signs in on the serial console, then drives the
running session through hyprctl and the shell's own IPC to photograph each
aspect of it: the installer, the clean desktop, a terminal, the launcher, the
dashboard and the sidebar. Frames land in work/live-session/doc-*.png.

  python3 work/doc-shots.py
"""
import os
import re
import select
import socket
import subprocess
import sys
import time

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ISO = f"{ROOT}/out/tomos-1.0-neon-amd64.iso"
DIR = f"{ROOT}/work/live-session"
MON = f"{DIR}/monitor.sock"
SER = f"{DIR}/serial.sock"
QEMULOG = f"{DIR}/doc-qemu.log"

HYPRENV = ('export XDG_RUNTIME_DIR=/run/user/1000; '
           'export WAYLAND_DISPLAY=$(basename $(ls /run/user/1000/wayland-* 2>/dev/null | head -1)); '
           'export HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr 2>/dev/null | head -1); ')


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def connect(path, timeout):
    end = time.time() + timeout
    while time.time() < end:
        try:
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(2.0)
            sock.connect(path)
            return sock
        except (FileNotFoundError, ConnectionRefusedError, socket.timeout):
            sock.close()
            time.sleep(0.5)
    raise SystemExit(f"cannot connect to {path}")


ANSI = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-9;?]*[a-zA-Z]|\x1b[=>]")


class Serial:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""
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

    def wait(self, pattern, timeout):
        rx = re.compile(pattern.encode() if isinstance(pattern, str) else pattern)
        end = time.time() + timeout
        while time.time() < end:
            if rx.search(self.buf):
                return True
            self.pump(0.3)
        return bool(rx.search(self.buf))

    def run(self, cmd, timeout=90):
        self.n += 1
        tok = f"TOK{self.n}x"
        start = len(self.buf)
        self.sock.sendall(f"{cmd}; echo {tok}=$?\n".encode())
        rx = re.compile((tok + r"=(\d+)").encode())
        end = time.time() + timeout
        while time.time() < end:
            m = rx.search(self.buf, start)
            if m:
                chunk = self.buf[start:m.start()].decode("utf-8", "replace")
                return int(m.group(1)), ANSI.sub("", chunk).replace("\r", "")
            self.pump(0.3)
        return None, "<timed out>"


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
        png = f"{DIR}/{name}.png"
        Image.open(ppm).convert("RGB").save(png)
        os.unlink(ppm)
        return png


def main():
    for path in (MON, SER):
        if os.path.exists(path):
            os.unlink(path)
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

        log("waiting for the login prompt")
        if not ser.wait(r"tomos login:", 300):
            raise SystemExit("no login prompt")
        ser.sock.sendall(b"tomos\n")
        ser.wait(r"Password:", 30)
        ser.sock.sendall(b"neon\n")

        # the graphical session starts at the ly screen on the framebuffer,
        # which is signed in with key events, not over the serial console
        log("waiting for ly to paint")
        greeter_ok = False
        for _ in range(60):
            time.sleep(2)
            frame = Image.open(mon.shot("doc-greeter-probe")).convert("L")
            lit = sum(1 for v in frame.getdata() if v > 8) / (frame.width * frame.height)
            if lit > 0.002:
                greeter_ok = True
                break
        time.sleep(3)
        log("shot: login screen")
        mon.shot("doc-greeter")
        log("signing in at ly")
        mon.keys(*(["backspace"] * 12))
        mon.keys(*list("tomos"))
        time.sleep(0.6)
        mon.keys("tab")
        time.sleep(0.6)
        mon.keys(*list("neon"))
        time.sleep(0.6)
        mon.keys("ret")

        log("waiting for the shell")
        up = False
        for _ in range(60):
            time.sleep(3)
            st, out = ser.run(HYPRENV + "qs -c caelestia ipc show 2>&1 | head -2", 20)
            if out.strip() and "error" not in out.lower():
                up = True
                break
        if not up:
            raise SystemExit("the shell never came up")

        # the installer opens itself on live media; photograph it first
        log("waiting for the installer window")
        for _ in range(40):
            st, out = ser.run(HYPRENV + "hyprctl clients -j | grep -c org.tomos.Installer", 20)
            if out.strip().isdigit() and int(out.strip()) > 0:
                break
            time.sleep(2)
        time.sleep(4)
        log("shot: installer")
        mon.shot("doc-installer")

        log("closing it for a clean desktop")
        ser.run(HYPRENV + "hyprctl dispatch closewindow class:org.tomos.Installer", 20)
        time.sleep(3)
        mon.shot("doc-desktop")

        log("shot: terminal")
        ser.run(HYPRENV + "hyprctl dispatch exec kitty", 20)
        time.sleep(5)
        mon.keys(*list("fastfetch"))
        time.sleep(0.5)
        mon.keys("ret")
        time.sleep(6)
        mon.shot("doc-terminal")
        ser.run(HYPRENV + "hyprctl dispatch killactive", 20)
        time.sleep(2)

        log("shot: files")
        ser.run(HYPRENV + "hyprctl dispatch exec thunar", 20)
        time.sleep(6)
        mon.shot("doc-files")
        ser.run(HYPRENV + "hyprctl dispatch killactive", 20)
        time.sleep(2)

        log("shot: launcher")
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(4)
        mon.shot("doc-launcher")
        ser.run(HYPRENV + "qs -c caelestia ipc call drawers toggle launcher", 30)
        time.sleep(2)

        for drawer in ("dashboard", "sidebar"):
            log(f"shot: {drawer}")
            ser.run(HYPRENV + f"qs -c caelestia ipc call drawers toggle {drawer}", 30)
            time.sleep(4)
            mon.shot(f"doc-{drawer}")
            ser.run(HYPRENV + f"qs -c caelestia ipc call drawers toggle {drawer}", 30)
            time.sleep(2)

        log("shot: lock screen")
        st, out = ser.run(HYPRENV + "hyprctl dispatch global caelestia:lock", 20)
        time.sleep(5)
        mon.shot("doc-lock")
        st, out = ser.run(HYPRENV + "hyprctl clients -j | grep -o 'class: [^\"]*' | head -5", 20)
        log("windows after lock: " + out.strip().replace("\n", " "))

        log("saved frames to " + DIR)
    finally:
        qemu.terminate()
        try:
            qemu.wait(timeout=15)
        except subprocess.TimeoutExpired:
            qemu.kill()
        qlog.close()


if __name__ == "__main__":
    sys.exit(main())
