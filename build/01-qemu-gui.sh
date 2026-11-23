#!/usr/bin/env bash
# tomos :: 01-qemu-gui.sh
#
# QEMU 11 ships its display UIs as plugins, and the toolchain only pulls in what
# is needed to build an ISO (no UI backend at all). This fetches the GTK backend
# plus VTE into .tools/root rootlessly, so `build/43-run-window.sh` can open the
# ISO in a real window. GTK3 itself is used from the host.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$HERE/.tools"
PKGS="$TOOLS/pkgs"
ROOT="$TOOLS/root"
MIRROR="${TOMOS_ARCH_MIRROR:-https://fastly.mirror.pkgbuild.com}"
API="https://archlinux.org/packages/search/json"

mkdir -p "$PKGS" "$ROOT"
say() { printf '\033[1;36m::\033[0m %s\n' "$*"; }

fetch() {
	local name="$1" meta filename repo
	if compgen -G "$PKGS/${name}-[0-9]*.pkg.tar.zst" >/dev/null; then
		return 0
	fi
	meta="$(curl -fsSL "$API/?name=$name" || true)"
	filename="$(printf '%s' "$meta" | python3 -c '
import json, sys
try:
    r = json.load(sys.stdin)["results"][0]
except Exception:
    print("")
else:
    print(r["filename"])
')"
	[ -n "$filename" ] || return 1
	repo="$(printf '%s' "$meta" | python3 -c 'import json,sys; print(json.load(sys.stdin)["results"][0]["repo"].lower())')"
	say "fetch $filename"
	curl -fsSL --retry 3 --retry-delay 2 -o "$PKGS/$filename" \
		"$MIRROR/$repo/os/x86_64/$filename"
}

for pkg in qemu-ui-gtk qemu-ui-opengl vte3 vte-common simdutf; do
	fetch "$pkg" || { echo "tomos: could not fetch $pkg" >&2; exit 1; }
done

say "extracting UI plugins"
for pkg in qemu-ui-gtk qemu-ui-opengl vte3 vte-common simdutf; do
	f="$(ls "$PKGS/${pkg}-"*.pkg.tar.zst | head -1)"
	if command -v bsdtar >/dev/null 2>&1; then
		bsdtar -xf "$f" -C "$ROOT"
	else
		tar --zstd -xf "$f" -C "$ROOT"
	fi
done

if "$TOOLS/bin/qemu-system-x86_64" -display help 2>&1 | grep -qx gtk; then
	say "gtk display ready"
else
	echo "tomos: gtk backend still unavailable" >&2
	exit 1
fi
