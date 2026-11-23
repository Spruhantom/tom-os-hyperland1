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

trap 'mounts_down || true' EXIT
