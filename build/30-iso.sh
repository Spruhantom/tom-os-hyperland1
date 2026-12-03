#!/usr/bin/env bash
# tomos :: 30-iso.sh — squash the rootfs and master a hybrid BIOS+UEFI ISO.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

A="$WORK/assets"
ISO_NAME="$DISTRO-$VERSION-$CODENAME-$ARCH.iso"
GRUBLIB="$TOOLS/root/usr/lib/grub"

# Nothing may be mounted inside the tree we are about to squash: a leftover
# /proc or /sys would be copied into the image.
mounts_down
trap - EXIT
for d in proc sys dev; do
	if mountpoint -q "$ROOTFS/$d"; then
		echo "tomos: $ROOTFS/$d is still a mount point; refusing to squash" >&2
		exit 1
	fi
done

say "locating kernel"
mapfile -t kernels < <(cd "$ROOTFS/boot" && ls vmlinuz-* 2>/dev/null | sed 's/^vmlinuz-//' | sort -V)
[ "${#kernels[@]}" -gt 0 ] || { echo "no kernel in rootfs" >&2; exit 1; }
KVER="${kernels[-1]}"
say "kernel $KVER"

rm -rf "$ISO_TREE"
mkdir -p "$ISO_TREE/live" "$ISO_TREE/boot/grub/themes/tomos" \
	"$ISO_TREE/boot/grub/fonts" "$ISO_TREE/boot/grub/i386-pc" "$ISO_TREE/.disk"
cp "$ROOTFS/boot/vmlinuz-$KVER" "$ISO_TREE/live/vmlinuz"
cp "$ROOTFS/boot/initrd.img-$KVER" "$ISO_TREE/live/initrd.img"
printf 'tomos 1.0 neon | hyprland live | %s\n' "$(date -u +%Y-%m-%d)" >"$ISO_TREE/.disk/info"

cp "$HERE/branding/grub/grub.cfg" "$ISO_TREE/boot/grub/grub.cfg"
cp "$HERE/branding/grub/theme.txt" "$ISO_TREE/boot/grub/themes/tomos/theme.txt"
cp "$A/grub-bg.png" "$ISO_TREE/boot/grub/themes/tomos/background.png"
cp "$A"/select_*.png "$ISO_TREE/boot/grub/themes/tomos/"
[ -f "$TOOLS/root/usr/share/grub/unicode.pf2" ] &&
	cp "$TOOLS/root/usr/share/grub/unicode.pf2" "$ISO_TREE/boot/grub/fonts/unicode.pf2"

# -all-root normalises the tree (the build ran as fake root), then the pseudo
# table restores the few ownerships that matter at runtime.
SQ="$WORK/filesystem.squashfs"
# Reuse the squashfs only when it was made from this exact rootfs content.
# mtimes cannot answer that: a warm build.sh rewrites apt config and logs and
# leaves work/rootfs/tmp, /dev and /run newer than the image even when no
# payload changed, so an mtime check squashed a 1.2 GB tree on every warm build.
# Compare the content instead. Reusing an older squashfs once shipped an ISO
# whose installer predated the fix it was meant to carry, so the packaging check
# below still compares the squashfs' installer with the rootfs one.
say "fingerprinting rootfs"
ROOTFS_SHA="$(rootfs_hash)"
if [ -s "$SQ" ] && [ "${TOMOS_REBUILD_SQUASH:-0}" != 1 ] \
	&& [ -f "$SQ.rootfs" ] && [ "$(cat "$SQ.rootfs")" = "$ROOTFS_SHA" ]; then
	say "reusing squashfs ($(du -h "$SQ" | cut -f1), rootfs unchanged)"
else
	if [ ! -s "$SQ" ]; then
		:
	elif [ -f "$SQ.rootfs" ]; then
		say "the rootfs differs from the one squashed ($ROOTFS_SHA, cached $(cat "$SQ.rootfs")): squashing it again"
	else
		say "no rootfs fingerprint beside the squashfs: squashing it again"
	fi
	PF="$WORK/squashfs-pf.txt"
	: >"$PF"
	MSG_GID="$(awk -F: '$1=="messagebus"{print $3}' "$ROOTFS/etc/group" 2>/dev/null || true)"
	if [ -n "$MSG_GID" ] && [ -e "$ROOTFS/usr/lib/dbus-1.0/dbus-daemon-launch-helper" ]; then
		printf '/usr/lib/dbus-1.0/dbus-daemon-launch-helper m 4754 0 %s\n' "$MSG_GID" >>"$PF"
	fi
	# The live root must own /dev, /run, /sys, /proc and /tmp as empty mount
# points; initramfs-tools moves the initramfs mounts onto them.
say "preparing mount points"
for d in proc sys dev run tmp; do
	mkdir -p "$ROOTFS/$d"
	find "$ROOTFS/$d" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
done
chmod 0555 "$ROOTFS/proc" "$ROOTFS/sys"
chmod 0755 "$ROOTFS/dev" "$ROOTFS/run"
chmod 1777 "$ROOTFS/tmp"

say "squashing rootfs (this is the slow part)"
	rm -f "$SQ"
	mksquashfs "$ROOTFS" "$SQ" \
		-comp zstd -Xcompression-level 19 -b 1M -noappend -all-root -pf "$PF" -no-progress \
		-e boot -e var/cache/apt -e var/lib/apt/lists
	# Record what this image was made from, so the next build can tell a warm
	# rebuild from an edited tree without trusting mtimes.
	printf '%s\n' "$ROOTFS_SHA" >"$SQ.rootfs"
fi
# The shipped installer must be the binary this run put in the rootfs. A reused
# squashfs once shipped the previous build's installer, so compare the packaged
# file with the rootfs one and fail the build instead of shipping a mismatch.
# Each way the comparison cannot be made gets its own message: under `set -e`
# a bare sha256sum failure would otherwise stop the build saying nothing.
say "checking the squashfs carries this build's installer"
[ -s "$SQ" ] || { echo "tomos: no squashfs at $SQ to check" >&2; exit 1; }
[ -f "$ROOTFS/usr/bin/tomos-installer" ] \
	|| { echo "tomos: the rootfs has no /usr/bin/tomos-installer to ship" >&2; exit 1; }
# `unsquashfs -l` exits 0 for a path it cannot find, so only the extraction
# itself tells a missing file from a present one.
want="$(sha256sum "$ROOTFS/usr/bin/tomos-installer" | cut -d' ' -f1)"
if ! got="$(unsquashfs -cat "$SQ" usr/bin/tomos-installer 2>/dev/null | sha256sum | cut -d' ' -f1)"; then
	echo "tomos: $SQ has no readable usr/bin/tomos-installer to ship" >&2
	exit 1
fi
if [ "$want" != "$got" ]; then
	echo "tomos: the squashfs holds a different tomos-installer ($got) than the rootfs ($want)." >&2
	echo "tomos: rebuild it with TOMOS_REBUILD_SQUASH=1 ./build/build.sh iso" >&2
	exit 1
fi

# A failed sign-in must clear the password field, or the next attempt types
# onto the old text and fails again with no hint why. That behaviour rides on
# one config line, so check the file that ships rather than the one the
# customize stage just wrote: a dropped ly_set would otherwise reach the ISO
# silently.
say "checking the shipped ly config clears a failed password"
ly_conf="$(unsquashfs -cat "$SQ" etc/ly/config.ini 2>/dev/null)"
[ -n "$ly_conf" ] \
	|| { echo "tomos: $SQ has no readable etc/ly/config.ini to ship" >&2; exit 1; }
grep -qx 'clear_password = true' <<<"$ly_conf" || {
	echo "tomos: the shipped /etc/ly/config.ini does not set clear_password = true." >&2
	echo "tomos: keep ly_set clear_password true in build/20-customize.sh and rebuild the squashfs." >&2
	exit 1
}

ln -f "$SQ" "$ISO_TREE/live/filesystem.squashfs" 2>/dev/null ||
	cp "$SQ" "$ISO_TREE/live/filesystem.squashfs"

# GRUB modules: pass only what this GRUB build actually ships.
grub_modules() {
	local plat="$1" m out=""
	for m in all_video at_keyboard biosdisk boot cat chain configfile echo \
		ext2 fat font gettext gfxmenu gfxterm gzio halt iso9660 jpeg \
		keylayouts linux loadenv loopback ls lvm memdisk minicmd normal \
		ntfs part_apple part_gpt part_msdos password png read reboot regexp \
		search search_fs_file search_fs_uuid search_label serial sleep tar \
		test tga true usb_keyboard video video_colors video_fb videoinfo \
		xfs zfs; do
		[ -f "$GRUBLIB/$plat/$m.mod" ] && out="$out $m"
	done
	printf '%s' "$out"
}

EARLY="${TOMOS_GRUB_EARLY:-$HERE/branding/grub/early.cfg}"
say "building BIOS boot image"
if ! grub-mkimage -O i386-pc-eltorito -p /boot/grub -c "$EARLY" -d "$GRUBLIB/i386-pc" \
	-o "$ISO_TREE/boot/grub/i386-pc/eltorito.img" $(grub_modules i386-pc) 2>"$WORK/grub-bios.err"; then
	warn "i386-pc-eltorito target unavailable; assembling from cdboot"
	grub-mkimage -O i386-pc -p /boot/grub -c "$EARLY" -d "$GRUBLIB/i386-pc" \
		-o "$WORK/core.img" $(grub_modules i386-pc)
	cat "$GRUBLIB/i386-pc/cdboot.img" "$WORK/core.img" \
		>"$ISO_TREE/boot/grub/i386-pc/eltorito.img"
fi

say "building UEFI boot image"
rm -rf "$WORK/efi"
mkdir -p "$WORK/efi/EFI/BOOT"
# Secure Boot firmware only starts a Microsoft-signed first stage, so when the
# image carries Canonical's shim the stick boots through it: shim (signed by the
# Microsoft UEFI CA) verifies Canonical's signed GRUB, which verifies Ubuntu's
# signed kernel. grub-mkimage output is unsigned and a Secure Boot laptop refuses
# it outright, so that stays only as the fallback for images built without shim.
SHIM="$(find "$ROOTFS/usr/lib/shim" -maxdepth 1 -name 'shimx64.efi.signed.latest' 2>/dev/null | head -1)"
SIGNED_GRUB="$ROOTFS/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed"
if [ -n "$SHIM" ] && [ -f "$SIGNED_GRUB" ]; then
	say "secure boot chain: shim + signed GRUB"
	cp -f "$SHIM" "$WORK/efi/EFI/BOOT/BOOTX64.EFI"
	cp -f "$SIGNED_GRUB" "$WORK/efi/EFI/BOOT/grubx64.efi"
	[ -f "$ROOTFS/usr/lib/shim/mmx64.efi" ] && \
		cp -f "$ROOTFS/usr/lib/shim/mmx64.efi" "$WORK/efi/EFI/BOOT/mmx64.efi"
	# Canonical's GRUB has its prefix compiled to /EFI/ubuntu and reads the config
	# from there; the El Torito image is too small for the whole /boot/grub tree,
	# so the stub hops to the ISO's own menu and moves prefix to /boot/grub,
	# where the theme, the font and the x86_64-efi module set below live.
	mkdir -p "$WORK/efi/EFI/ubuntu"
	printf '%s\n' \
		'search --no-floppy --label TOMOS_NEON --set=root' \
		'set prefix=($root)/boot/grub' \
		'if [ -f /boot/grub/grub.cfg ]; then' \
		'    configfile /boot/grub/grub.cfg' \
		'else' \
		'    echo "tomos: no /boot/grub/grub.cfg on the ISO"' \
		'    sleep 10' \
		'fi' > "$WORK/efi/EFI/ubuntu/grub.cfg"
else
	warn "no shim-signed/signed GRUB in the image: the UEFI stick will not boot with Secure Boot on"
	grub-mkimage -O x86_64-efi -p /boot/grub -c "$HERE/branding/grub/early.cfg" \
		-d "$GRUBLIB/x86_64-efi" -o "$WORK/efi/EFI/BOOT/BOOTX64.EFI" $(grub_modules x86_64-efi)
fi
EFI_IMG="$ISO_TREE/boot/grub/efi.img"
rm -f "$EFI_IMG"
# mformat without -F picks FAT16 for 16 MB; forcing FAT32 here produced an image
# with 512-byte clusters, below FAT32's minimum, which firmware refuses to read
# ("failed to load Boot0001 ... Not Found") and nothing could UEFI-boot.
dd if=/dev/zero of="$EFI_IMG" bs=1M count=16 status=none
mformat -i "$EFI_IMG" ::
mcopy -s -i "$EFI_IMG" "$WORK/efi/EFI" ::/
# The same loader also lives in the ISO's own file system. Firmware that treats
# the stick as a plain disk (and Ventoy's normal mode) then finds
# /EFI/BOOT/BOOTX64.EFI through the ISO9660 tree, without the El Torito image.
rm -rf "$ISO_TREE/EFI"
cp -a "$WORK/efi/EFI" "$ISO_TREE/EFI"
# Canonical's signed GRUB loads every insmod from $prefix/x86_64-efi, and the
# stub above points $prefix at /boot/grub. Without the module set matching the
# signed 2.14 core, all_video/gfxterm/png never load and the menu drops to text;
# grub-efi-amd64-bin in the rootfs is the same 2.14 build as the signed image.
if [ -f "$ISO_TREE/EFI/ubuntu/grub.cfg" ] && [ -d "$ROOTFS/usr/lib/grub/x86_64-efi" ]; then
	cp -a "$ROOTFS/usr/lib/grub/x86_64-efi" "$ISO_TREE/boot/grub/x86_64-efi"
fi

say "mastering ISO"
rm -f "$OUT/$ISO_NAME"
ISO_ARGS=(-as mkisofs -o "$OUT/$ISO_NAME" -volid TOMOS_NEON
	-J -joliet-long -r -l
	-b boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 -boot-info-table
	--grub2-boot-info
	-eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot
	-isohybrid-gpt-basdat)
if [ -f "$GRUBLIB/i386-pc/boot_hybrid.img" ]; then
	ISO_ARGS+=(-isohybrid-mbr "$GRUBLIB/i386-pc/boot_hybrid.img")
fi
xorriso "${ISO_ARGS[@]}" "$ISO_TREE"

# Hash the finished image once: the .sha256 file, the read-back check and the
# build record below all report this number, and a 1.2 GB pass is not free.
say "checksum"
ISO_SHA="$(sha256sum "$OUT/$ISO_NAME" | cut -d' ' -f1)"
printf '%s  %s\n' "$ISO_SHA" "$ISO_NAME" >"$OUT/$ISO_NAME.sha256"

# Read the squashfs back out of the finished ISO: that is the file the harnesses
# will actually boot, so it — not the one on the build tree — is what decides
# whether the image is current. The record beside the ISO is what
# require_iso_matches_build() checks in the test harnesses.
say "reading the ISO back"
ISO_SQ="$WORK/iso-check.squashfs"
rm -f "$ISO_SQ"
xorriso -osirrox on -indev "$OUT/$ISO_NAME" -extract live/filesystem.squashfs "$ISO_SQ" >/dev/null 2>&1 \
	|| { echo "tomos: cannot read live/filesystem.squashfs back out of the ISO" >&2; exit 1; }
SQ_SHA="$(sha256sum "$SQ" | cut -d' ' -f1)"
ISO_SQ_SHA="$(sha256sum "$ISO_SQ" | cut -d' ' -f1)"
rm -f "$ISO_SQ"
[ "$SQ_SHA" = "$ISO_SQ_SHA" ] \
	|| { echo "tomos: the ISO holds a different squashfs ($ISO_SQ_SHA) than the one built ($SQ_SHA)" >&2; exit 1; }
{
	printf 'iso_sha256=%s\n' "$ISO_SHA"
	printf 'installer_sha256=%s\n' "$(sha256sum "$ROOTFS/usr/bin/tomos-installer" | cut -d' ' -f1)"
	printf 'squashfs_sha256=%s\n' "$SQ_SHA"
	printf 'git=%s\n' "$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo unknown)"
	printf 'dirty=%s\n' "$([ -n "$(git -C "$HERE" status --porcelain 2>/dev/null)" ] && echo 1 || echo 0)"
	printf 'built=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} >"$OUT/$ISO_NAME.build"

say "built $OUT/$ISO_NAME ($(du -h "$OUT/$ISO_NAME" | cut -f1))"
