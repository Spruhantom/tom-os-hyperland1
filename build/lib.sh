#!/usr/bin/env bash
# tomos :: shared build helpers, sourced by every stage script.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$HERE/work"
ROOTFS="$WORK/rootfs"
CACHE="$WORK/cache"
OUT="$HERE/out"
ISO_TREE="$WORK/iso"
TOOLS="$HERE/.tools"

DISTRO="tomos"
VERSION="1.0"
CODENAME="neon"
SUITE="${TOMOS_SUITE:-resolute}"
RELEASE="${TOMOS_RELEASE:-26.04}"
MIRROR="${TOMOS_MIRROR:-http://archive.ubuntu.com/ubuntu}"
ARCH="amd64"

export PATH="$TOOLS/bin:$PATH"
export LC_ALL=C

say()  { printf '\033[1;36m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }

# The build runs as fake-root inside a user namespace, so "root" work needs no
# password. bind /proc, /dev, /sys and /run in so apt, dpkg and initramfs-tools
# behave like they would on a real system.
mounts_up() {
	mkdir -p "$ROOTFS/proc" "$ROOTFS/dev" "$ROOTFS/sys" "$ROOTFS/run" "$ROOTFS/dev/pts"
	mountpoint -q "$ROOTFS/proc" || mount -t proc proc "$ROOTFS/proc"
	mountpoint -q "$ROOTFS/dev"  || mount --rbind /dev "$ROOTFS/dev"
	mountpoint -q "$ROOTFS/sys"  || mount --rbind /sys "$ROOTFS/sys"
	mkdir -p "$ROOTFS/etc"
	cp -f /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || true
}

mounts_down() {
	local d
	for d in run sys dev proc; do
		if mountpoint -q "$ROOTFS/$d" 2>/dev/null; then
			umount -R "$ROOTFS/$d" 2>/dev/null || true
		fi
	done
	return 0
}

in_rootfs() {
	mounts_up
	chroot "$ROOTFS" /usr/bin/env -i \
		HOME=/root TERM=dumb PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
		DEBIAN_FRONTEND=noninteractive LC_ALL=C \
		/bin/bash -c "$*"
}

# Refuse an ISO that is not the build in this tree, before a harness boots it.
# 30-iso.sh reads the finished ISO back and writes out/<iso>.build from it; this
# compares that record with the file and with the installer in work/rootfs, so a
# stale image is caught instead of being tested silently.
require_iso_matches_build() {
	local iso="$1" stamp="$1.build" want_inst have_inst
	[ -f "$iso" ] || { echo "no ISO at $iso" >&2; return 1; }
	[ -f "$stamp" ] || { echo "no build record for $iso: rebuild it with ./build/build.sh iso" >&2; return 1; }
	if [ "$(sha256sum "$iso" | cut -d' ' -f1)" != "$(sed -n 's/^iso_sha256=//p' "$stamp")" ]; then
		echo "$iso does not match its build record: edited or replaced since it was built" >&2
		return 1
	fi
	want_inst="$(sed -n 's/^installer_sha256=//p' "$stamp")"
	# The record alone cannot prove the installer is the one this tree builds, so
	# the rootfs has to answer for it. Say which half is missing rather than
	# quietly checking only the ISO hash: no staged rootfs at all means the
	# installer is unverifiable but the image can still be booted, while a rootfs
	# without the binary is a half-staged tree that must not be tested against.
	if [ ! -d "$ROOTFS" ]; then
		warn "no staged rootfs at $ROOTFS: checked the ISO hash only, not the installer inside it"
	elif [ ! -f "$ROOTFS/usr/bin/tomos-installer" ]; then
		echo "$ROOTFS has no usr/bin/tomos-installer, so the installer in the ISO cannot be compared with this tree: restage it with ./build/build.sh rootfs" >&2
		return 1
	else
		have_inst="$(sha256sum "$ROOTFS/usr/bin/tomos-installer" | cut -d' ' -f1)"
		if [ "$want_inst" != "$have_inst" ]; then
			echo "the ISO carries an older tomos-installer than work/rootfs: rebuild with ./build/build.sh iso" >&2
			return 1
		fi
	fi
	say "ISO matches the build record (installer ${want_inst:0:12}, git $(sed -n 's/^git=//p' "$stamp"))"
}

# rootfs_hash DIR — fingerprint of the tree mksquashfs packs.
# Timestamps cannot tell whether a squashfs is current: every stage rewrites apt
# config and logs, and even a warm rebuild that changed no payload leaves
# work/rootfs/tmp, /dev and /run newer than the image. Hash what the image
# carries instead — names, modes, symlink targets and contents — minus the
# paths it never ships: boot (excluded with -e boot) and the scratch trees that
# are emptied before squashing anyway. Regenerable caches are out too: Python's
# __pycache__ stores the source's mtime, and the fontconfig, ldconfig and pip
# caches are rebuilt by their triggers, so they change bytes on every build
# without the system having changed. The sources they cache are still hashed.
rootfs_hash() {
	local dir="${1:-$ROOTFS}"
	local prune=(-path ./boot -o -path ./proc -o -path ./sys -o -path ./dev
		-o -path ./run -o -path ./tmp -o -path ./var/cache
		-o -path ./var/lib/apt/lists -o -path ./var/log
		-o -path ./root/.cache -o -name __pycache__)
	(
		cd "$dir" || exit 1
		find . \( "${prune[@]}" \) -prune -o \
			\( -type d -o -type l -o -type f \) -printf '%y %m %p %l\n' | LC_ALL=C sort
		find . \( "${prune[@]}" \) -prune -o -type f -print0 |
			LC_ALL=C sort -z | xargs -0 -r sha256sum
	) | sha256sum | cut -d' ' -f1
}

# --- build caches ------------------------------------------------------------
# Most of a rebuild is compiling sources that did not change: quickshell alone
# is 1331 ninja steps, the caelestia plugin 223, plus two Rust programs and a
# toolchain download. The compile trees live in work/cache/build and are copied
# into the chroot before the build and back afterwards, so a rebuild whose
# sources are untouched relinks and installs instead of compiling.
#
# Each cache is keyed by a content hash of the source tree, the flags the build
# passes and the toolchain version that will compile it. A key mismatch throws
# the cache away rather than reusing objects built from a different tree; the
# failure mode of a stale build cache is shipping the previous QML, which is
# exactly what the patch checks exist to prevent.
BUILD_CACHE="$CACHE/build"

# tree_hash DIR [EXTRA...] — hash of every file under DIR plus any key parts.
# VCS metadata and build output are excluded so the hash is of the sources.
tree_hash() {
	local dir="$1"
	shift
	{
		(
			cd "$dir" || exit 1
			find . \( -name .git -o -name build -o -name target -o -name node_modules \) -prune -o \
				-type f -print | LC_ALL=C sort | xargs -r sha256sum
		)
		printf '%s\n' "$@"
	} | sha256sum | cut -d' ' -f1
}

# cache_restore NAME KEY DEST — copy a cached tree into DEST if KEY still matches.
cache_restore() {
	local name="$1" key="$2" dest="$3"
	local dir="$BUILD_CACHE/$name" stamp="$BUILD_CACHE/$name.key"
	[ -f "$stamp" ] || return 1
	if [ "$(cat "$stamp")" != "$key" ]; then
		warn "build cache: $name changed sources since it was cached; discarding it"
		rm -rf "$dir" "$stamp"
		return 1
	fi
	[ -d "$dir" ] || return 1
	say "build cache: reusing $name ($(du -sh "$dir" 2>/dev/null | cut -f1))"
	mkdir -p "$dest"
	cp -a "$dir/." "$dest/" || { warn "build cache: could not restore $name"; return 1; }
}

# cache_store NAME KEY SRC — keep SRC under NAME, replacing any older copy.
cache_store() {
	local name="$1" key="$2" src="$3"
	local dir="$BUILD_CACHE/$name"
	[ -d "$src" ] || return 0
	mkdir -p "$BUILD_CACHE"
	rm -rf "$dir.tmp"
	if ! cp -a "$src" "$dir.tmp"; then
		warn "build cache: could not save $name"
		rm -rf "$dir.tmp"
		return 0
	fi
	rm -rf "$dir"
	mv "$dir.tmp" "$dir"
	printf '%s\n' "$key" >"$BUILD_CACHE/$name.key"
	say "build cache: saved $name ($(du -sh "$dir" 2>/dev/null | cut -f1))"
}

trap 'mounts_down || true' EXIT
