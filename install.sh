#!/usr/bin/env bash
# tomos :: install.sh — fetch what the repository does not carry, then build.
#
#   ./install.sh            build everything: toolchain, rootfs, iso
#   ./install.sh iso        run a single build stage (see build/build.sh)
#
# The build needs no root: build/build.sh re-executes itself inside a user
# namespace and unpacks xorriso, mksquashfs and GRUB into .tools/. The host
# still supplies the tools checked below, and the five shell/app sources under
# vendor/, which are too big to keep in this repository and are ignored there.
# Re-running is cheap: existing checkouts and build caches are kept.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"

say() { printf '\033[1;36m::\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m!!\033[0m %s\n' "$*" >&2; exit 1; }

# --- host tools --------------------------------------------------------------
# rsvg-convert renders branding/artwork into work/assets before the chroot
# exists; perl rewrites one QML file in place. The rest is the ordinary
# clone/archive/user-namespace set.
missing=()
for tool in git curl python3 tar unshare patch perl rsvg-convert; do
	command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
	die "missing host tools: ${missing[*]}
  Debian/Ubuntu: sudo apt install git curl python3 zstd patch perl librsvg2-bin util-linux
  Fedora:        sudo dnf install git curl python3 zstd patch perl librsvg2-tools util-linux
  tar also needs zstd on hosts whose tar does not bundle it."
fi

# --- vendored sources --------------------------------------------------------
# Pinned to the commits the trees in a working checkout were built from.
# caelestia-shell's pin is the commit build/patches applies to, not the patched
# working tree, because 20-customize.sh copies the tree and applies the patches.
VENDOR_SOURCES=(
	"caelestia-shell|https://github.com/caelestia-dots/shell.git|d999d4878ee4cec134168e60d913714566a8cfa6"
	"quickshell|https://github.com/quickshell-mirror/quickshell.git|9b0f339b19057f4731bf3b48293307d7ef241671"
	"m3shapes|https://github.com/soramanew/m3shapes|32ad9ce328bb77ed349b40a3be10ee9ea610b8ab"
	"cava|https://github.com/karlstav/cava|bbfbd0566bd3ced82b3d2a195d9c343b31b8b419"
	"caelestia-cli|https://github.com/caelestia-dots/cli|6b84ee5090ec50f36aa1a53990d57ab0013925a0"
)

for entry in "${VENDOR_SOURCES[@]}"; do
	IFS='|' read -r name url rev <<<"$entry"
	dir="$HERE/vendor/$name"
	if [ -n "$(ls -A "$dir" 2>/dev/null)" ]; then
		continue
	fi
	say "fetching vendor/$name at ${rev:0:7}"
	rm -rf "$dir"
	mkdir -p "$dir"
	git -C "$dir" init -q
	git -C "$dir" remote add origin "$url"
	if ! git -C "$dir" fetch -q --depth 1 origin "$rev"; then
		rm -rf "$dir"
		die "could not fetch $url at $rev (network down, or the commit is gone)"
	fi
	git -C "$dir" checkout -q --detach FETCH_HEAD
done

say "building out/tomos-1.0-neon-amd64.iso (a cold build takes a while)"
exec bash "$HERE/build/build.sh" "$@"
