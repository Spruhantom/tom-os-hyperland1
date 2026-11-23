#!/usr/bin/env bash
# tomos :: 40-verify.sh — inspect the finished ISO.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set +e

ISO="$OUT/$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
[ -f "$ISO" ] || { echo "no ISO at $ISO" >&2; exit 1; }

say "artifact"
ls -lh "$ISO"
(cd "$OUT" && sha256sum -c "$DISTRO-$VERSION-$CODENAME-$ARCH.iso.sha256")

say "volume"
xorriso -indev "$ISO" -pvd_info 2>/dev/null | grep -E 'Volume id|Media summary|Boot record'

say "boot catalog"
xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null | grep -vE '^xorriso|^Drive|^Media|^$' | head -25

say "payload"
xorriso -indev "$ISO" -find / -maxdepth 2 -type f -exec lsdl 2>/dev/null | head -20

say "menu"
xorriso -osirrox on -indev "$ISO" -extract /boot/grub/grub.cfg /tmp/tomos-grub.cfg >/dev/null 2>&1
grep -E '^menuentry|linux ' /tmp/tomos-grub.cfg
