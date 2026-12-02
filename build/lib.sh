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

trap 'mounts_down || true' EXIT
