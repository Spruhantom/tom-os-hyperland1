#!/usr/bin/env bash
# tomos :: build.sh — orchestrator.
#
#   ./build/build.sh            build everything (toolchain, rootfs, iso)
#   ./build/build.sh rootfs     run a single stage
#
# If it is not run as root it re-executes itself inside a user namespace, so the
# whole build stays password-free and leaves the host untouched.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HERE"

if [ "$(id -u)" -ne 0 ] && [ -z "${TOMOS_NS:-}" ]; then
	exec unshare --map-root-user --mount --pid --fork --mount-proc \
		env TOMOS_NS=1 bash "$HERE/build/build.sh" "$@"
fi

run_stage() {
	local name="$1" script
	case "$name" in
	toolchain) script="$HERE/build/00-toolchain.sh" ;;
	rootfs)    script="$HERE/build/10-rootfs.sh" ;;
	customize) script="$HERE/build/20-customize.sh" ;;
	iso)       script="$HERE/build/30-iso.sh" ;;
	*)         echo "unknown stage: $name" >&2; exit 2 ;;
	esac
	# Every stage gets a private mount namespace. The rootfs stages bind /dev,
	# /proc and /sys into the chroot; those inherited mounts are locked in an
	# unprivileged user namespace and cannot be unmounted again, so without
	# this a stage would leave them behind and the ISO step would try to squash
	# a live /proc and /sys.
	unshare --mount --propagation private bash "$script"
}

if [ $# -eq 0 ]; then
	for stage in toolchain rootfs customize iso; do
		run_stage "$stage"
	done
else
	for stage in "$@"; do
		run_stage "$stage"
	done
fi
