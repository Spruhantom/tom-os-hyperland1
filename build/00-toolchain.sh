#!/usr/bin/env bash
# tomos :: 00-toolchain.sh
#
# Collects the ISO-building tools (squashfs-tools, xorriso, grub, mtools)
# into .tools/ so the distro can be built without root and without installing
# anything system-wide. Everything is unpacked from distro packages into a
# private prefix.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$HERE/.tools"
PKGS="$TOOLS/pkgs"
ROOT="$TOOLS/root"
BIN="$TOOLS/bin"
MIRROR="${TOMOS_ARCH_MIRROR:-https://fastly.mirror.pkgbuild.com}"
API="https://archlinux.org/packages/search/json"

mkdir -p "$PKGS" "$ROOT" "$BIN"

say() { printf '\033[1;36m::\033[0m %s\n' "$*"; }

fetch_pkg() {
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
	if [ -z "$filename" ]; then
		return 1
	fi
	repo="$(printf '%s' "$meta" | python3 -c 'import json,sys; print(json.load(sys.stdin)["results"][0]["repo"].lower())')"
	say "fetch $filename"
	curl -fsSL --retry 3 --retry-delay 2 -o "$PKGS/$filename" \
		"$MIRROR/$repo/os/x86_64/$filename"
}

# xorriso lives inside libisoburn on Arch, so it is not fetched by name;
# grub-mkimage links against libdevmapper from device-mapper.
for pkg in squashfs-tools libisoburn libisofs libburn grub mtools device-mapper; do
	fetch_pkg "$pkg" || { echo "tomos: could not fetch $pkg" >&2; exit 1; }
done

# Arch packages are zstd tarballs; prefer bsdtar but fall back to GNU tar so
# the toolchain still bootstraps on a host without libarchive's bsdtar.
unpack() {
	if command -v bsdtar >/dev/null 2>&1; then
		bsdtar -xf "$1" -C "$ROOT"
	else
		tar --zstd -xf "$1" -C "$ROOT"
	fi
}

say "extracting packages"
for f in "$PKGS"/*.pkg.tar.zst; do
	unpack "$f"
done

# grub-mkrescue bakes in absolute packaging paths; repoint them at our private
# prefix so it finds the module tree and helpers we just unpacked.
if [ -f "$ROOT/usr/bin/grub-mkrescue" ]; then
	sed -i \
		-e "s#/usr/lib/grub#$ROOT/usr/lib/grub#g" \
		-e "s#/usr/share/grub#$ROOT/usr/share/grub#g" \
		-e "s#/usr/bin/grub-mkimage#$BIN/grub-mkimage#g" \
		-e "s#^libdir=.*#libdir=\"$ROOT/usr/lib/grub\"#" \
		"$ROOT/usr/bin/grub-mkrescue"
fi

say "writing wrappers"
make_wrapper() {
	local name="$1" target="$2"
	cat >"$BIN/$name" <<-EOF
		#!/bin/sh
		export LD_LIBRARY_PATH="$ROOT/usr/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
		exec "$target" "\$@"
	EOF
	chmod +x "$BIN/$name"
}

# mformat/mcopy/mmd come from the mtools multi-call binary and are only
# reachable through these wrappers, which also set LD_LIBRARY_PATH.
for tool in mtools mksquashfs unsquashfs xorriso grub-mkimage grub-mkrescue \
	grub-mkstandalone grub-editenv mformat mcopy mmd mdel mtype; do
	if [ -x "$ROOT/usr/bin/$tool" ]; then
		make_wrapper "$tool" "$ROOT/usr/bin/$tool"
	fi
done

say "checking toolchain"
export PATH="$BIN:$PATH"
mksquashfs -version | head -1
xorriso -version 2>&1 | head -2 | tail -1
grub-mkimage --version
mtools --version | head -1
ls "$ROOT/usr/lib/grub" | tr '\n' ' '; echo
say "toolchain ready in .tools/bin"
