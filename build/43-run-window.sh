#!/usr/bin/env bash
# tomos :: 43-run-window.sh
#
# Boots the finished ISO in a QEMU window on the desktop you are sitting at, so
# you can watch GRUB, the splash and the live desktop. Needs the GTK UI plugin
# from build/01-qemu-gui.sh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$HERE/.tools"
QEMU="$TOOLS/bin/qemu-system-x86_64"
ISO="$(ls "$HERE"/out/tomos-*-amd64.iso 2>/dev/null | head -1)"
MEM="${TOMOS_VM_MEM:-4096}"
MON="$HERE/work/logs/qemu-monitor.sock"
SER="$HERE/work/logs/window-serial.log"
rm -f "$MON" "$SER"

[ -x "$QEMU" ] || { echo "tomos: qemu missing - run build/00-toolchain.sh" >&2; exit 1; }
[ -n "$ISO" ] || { echo "tomos: no ISO in out/ - run build/build.sh" >&2; exit 1; }

args=(-enable-kvm -cpu host -m "$MEM" -smp 4 -machine q35
	-nic user,model=e1000 -no-reboot -name "tomos 1.0 (neon)" -device VGA
	-monitor "unix:$MON,server,nowait" -serial "file:$SER")

echo "tomos: booting $(basename "$ISO") with ${MEM}M"
if "$QEMU" -display help 2>&1 | grep -qx gtk; then
	exec "$QEMU" "${args[@]}" -display gtk,gl=off -cdrom "$ISO" -boot d
elif "$QEMU" -display help 2>&1 | grep -qx sdl; then
	exec "$QEMU" "${args[@]}" -display sdl -cdrom "$ISO" -boot d
fi

echo "tomos: qemu has no gtk/sdl backend - run build/01-qemu-gui.sh" >&2
exit 1
