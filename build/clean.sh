#!/usr/bin/env bash
# tomos :: clean.sh — reclaim disk space from rebuildable build output.
#
# The project grows a 16 GB disk image per installer run and a multi-GB ISO tree
# per boot test, none of which the next build needs. Everything removed here is
# produced again by the stage scripts; nothing in the repository is touched, and
# out/ (the last ISO), work/rootfs (the customised system) and work/cache
# (downloads) are kept unless --all is given.
#
#   ./build/clean.sh         test images, ISO tree copies, extra boot harnesses
#   ./build/clean.sh --all   also rootfs, its squashfs and the download cache
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# VM disks, installed targets and throwaway ISO trees: 25-30 GB on a machine
# that has run the test suites a few times.
ARTIFACTS=(
	uefi uefi2 uefi-boot
	nvme nvme-boot nvme-run.sh
	isoxp isoxp.sh
	installer-test installer-test-prev installer-luks-test
	snapboot vm-test ti-test ti-diag
	efi efiimg efi-vars.fd
)

before_kb="$(du -sk "$HERE" 2>/dev/null | cut -f1 || echo 0)"
for a in "${ARTIFACTS[@]}"; do
	rm -rf "${WORK:?}/$a"
done

if [ "${1:-}" = "--all" ]; then
	# The customised rootfs is the expensive stage to rebuild (~10 min), so it
	# only goes when explicitly asked for; the squashfs and the staging tree are
	# always cheaper to recreate than to keep.
	for a in rootfs iso filesystem.squashfs filesystem.squashfs.rootfs ly.key iso-run.log cache/build; do
		rm -rf "${WORK:?}/$a"
	done
fi

# Measured as before/after disk usage: summing per-directory `du -sb` counts the
# hardlinked squashfs and ISO copies more than once and over-reports wildly.
after_kb="$(du -sk "$HERE" 2>/dev/null | cut -f1 || echo 0)"
say "freed $(( (before_kb - after_kb) / 1024 )) MB (project was $(numfmt --to=iec $((before_kb * 1024)) 2>/dev/null || echo "$before_kb KB"), now $(du -sh "$HERE" 2>/dev/null | cut -f1))"
say "kept: out/ (last ISO), work/rootfs, work/cache$([ "${1:-}" = "--all" ] && echo '' || echo ' — use --all to drop them too')"
