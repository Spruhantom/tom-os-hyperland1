#!/usr/bin/env bash
# tomos :: install.sh — fetch what the repository does not carry, then build.
#
#   ./install.sh            build everything: toolchain, rootfs, iso
#   ./install.sh iso        run a single build stage (see build/build.sh)
#   ./install.sh --fetch-only   fetch the vendored sources and stop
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
# clone/archive/user-namespace set. --fetch-only needs git and nothing else,
# since CI runs it on a runner that has no business installing the build tools.
fetch_only=0
[ "${1:-}" = "--fetch-only" ] && fetch_only=1
missing=()
if [ "$fetch_only" -eq 1 ]; then
	tools=(git)
else
	tools=(git curl python3 tar unshare patch perl rsvg-convert)
fi
for tool in "${tools[@]}"; do
	command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
	die "missing host tools: ${missing[*]}
  Debian/Ubuntu: sudo apt install git curl python3 zstd patch perl librsvg2-bin util-linux
  Fedora:        sudo dnf install git curl python3 zstd patch perl librsvg2-tools util-linux
  tar also needs zstd on hosts whose tar does not bundle it."
fi

# --- vendored sources --------------------------------------------------------
# build/vendor.revs pins the trees the repository does not carry; caelestia-shell's
# pin is the commit build/patches applies to, not the patched working tree,
# because 20-customize.sh copies the tree and applies the patches.
VENDOR_REVS="$HERE/build/vendor.revs"
[ -f "$VENDOR_REVS" ] || die "no $VENDOR_REVS in this checkout"

while read -r name url rev; do
	case "$name" in ''|\#*) continue ;; esac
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
done <"$VENDOR_REVS"

if [ "$fetch_only" -eq 1 ]; then
	say "vendor sources ready"
	exit 0
fi

say "building out/tomos-1.0-neon-amd64.iso (a cold build takes a while)"
exec bash "$HERE/build/build.sh" "$@"
