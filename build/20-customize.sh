#!/usr/bin/env bash
# tomos :: 20-customize.sh — make the rootfs into tomos.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
trap 'echo "tomos: customize failed at: $BASH_COMMAND (status $?)" >&2' ERR

# The shell ships as vendor/caelestia-shell plus build/patches, so the two must
# agree. Checked before any work so a drifted tree stops the build instead of
# shipping QML the live harness never saw.
bash "$HERE/build/check-patches.sh"

A="$WORK/assets"
mkdir -p "$A"

# --- branding assets --------------------------------------------------------
# rsvg-convert is the one host tool this stage needs. When it is unavailable a
# cached render may be reused, but only if it is newer than the artwork it came
# from: a stale cache once shipped the LIVE live-session wallpaper (and a NEON
# wallpaper into the live session) into shipped images. An out-of-date render
# without the tool is a hard error, never a silent reuse.
render() {
	local src="$1" w="$2" h="$3" out="$4"
	if [ ! -e "$src" ]; then
		echo "tomos: artwork source $src is missing" >&2
		exit 1
	fi
	if command -v rsvg-convert >/dev/null 2>&1; then
		rsvg-convert -w "$w" -h "$h" "$src" -o "$out"
		return 0
	fi
	if [ ! -s "$out" ]; then
		echo "tomos: need rsvg-convert (librsvg2-bin) to render $src -> $out" >&2
		exit 1
	fi
	if [ "$out" -ot "$src" ]; then
		echo "tomos: $out is older than $src and rsvg-convert (librsvg2-bin) is missing;" >&2
		echo "tomos: install it and re-run this stage instead of shipping stale artwork" >&2
		exit 1
	fi
}

say "rendering artwork"
command -v rsvg-convert >/dev/null 2>&1 || warn "rsvg-convert missing; reusing up-to-date artwork in $A"
render "$HERE/branding/artwork/tomos-wallpaper.svg" 3840 2160 "$A/wallpaper.png"
# the live session advertises itself; installs get the plain neon wallpaper.
# Rewrite the live SVG only when the wording really changed, so its mtime stays
# put and the cached render below is still provably up to date when
# rsvg-convert is missing.
live_svg="$WORK/tomos-wallpaper-live.svg"
sed 's/HYPRLAND · NEON/HYPRLAND · LIVE/' "$HERE/branding/artwork/tomos-wallpaper.svg" \
	> "$WORK/.tomos-wallpaper-live.svg"
if ! cmp -s "$WORK/.tomos-wallpaper-live.svg" "$live_svg"; then
	mv -f "$WORK/.tomos-wallpaper-live.svg" "$live_svg"
else
	rm -f "$WORK/.tomos-wallpaper-live.svg"
fi
render "$live_svg" 3840 2160 "$A/wallpaper-live.png"
render "$HERE/branding/artwork/tomos-grub-bg.svg"   1920 1080 "$A/grub-bg.png"
render "$HERE/branding/artwork/tomos-logo.svg"       512  512 "$A/logo.png"
render "$HERE/branding/artwork/plymouth-bar.svg"     720    4 "$A/bar-bg.png"
render "$HERE/branding/artwork/plymouth-scan.svg"    120   18 "$A/scan.png"

# GRUB slices its highlight into nine pieces; render each from the same art.
for spec in c:48x48 n:48x8 s:48x8 e:8x48 w:8x48 nw:8x8 ne:8x8 sw:8x8 se:8x8; do
	name="${spec%%:*}"; dim="${spec#*:}"
	render "$HERE/branding/grub/select.svg" "${dim%x*}" "${dim#*x}" "$A/select_$name.png"
done

# --- dotfiles ---------------------------------------------------------------
# Older package selections pulled the GNOME applet stack (and geoclue), which
# cannot configure in the build namespace and weighs ~100 MB. Drop it.
if in_rootfs "dpkg -s gnome-shell" >/dev/null 2>&1; then
	say "removing the GNOME applet stack"
	in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y gnome-shell gnome-control-center gnome-settings-daemon network-manager-applet network-manager-gnome nm-connection-editor geoclue-2.0 libgeoclue-2-0 gir1.2-geoclue-2.0" >/dev/null 2>&1 \
		|| in_rootfs "dpkg --purge --force-all gnome-shell gnome-control-center gnome-settings-daemon network-manager-applet network-manager-gnome nm-connection-editor geoclue-2.0 libgeoclue-2-0 gir1.2-geoclue-2.0" >/dev/null 2>&1 \
		|| true
	in_rootfs "dpkg --configure -a" >/dev/null 2>&1 || true
fi

say "installing dotfiles into /etc/skel"
SKEL="$ROOTFS/etc/skel"
mkdir -p "$SKEL/.config"
for app in hypr kitty; do
	rm -rf "$SKEL/.config/$app"
	cp -r "$HERE/config/$app" "$SKEL/.config/$app"
done
# earlier images shipped a waybar/wofi/mako desktop; the caelestia shell
# replaces all three, so drop the leftover configs and packages from a rootfs
# that predates the change
rm -rf "$SKEL/.config/waybar" "$SKEL/.config/wofi" "$SKEL/.config/mako"
if in_rootfs "dpkg -s waybar >/dev/null 2>&1 || dpkg -s wofi >/dev/null 2>&1 || dpkg -s mako-notifier >/dev/null 2>&1"; then
	say "removing waybar/wofi/mako-notifier"
	in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y waybar wofi mako-notifier" >/dev/null 2>&1 \
		|| warn "could not purge waybar/wofi/mako-notifier"
fi
# hyprpaper, hyprlock and hypridle only served the pre-caelestia desktop; the
# shell now draws the wallpaper, the lock screen and idle handling itself
if in_rootfs "dpkg -s hyprpaper >/dev/null 2>&1 || dpkg -s hyprlock >/dev/null 2>&1 || dpkg -s hypridle >/dev/null 2>&1"; then
	say "removing hyprpaper/hyprlock/hypridle"
	in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y hyprpaper hyprlock hypridle" >/dev/null 2>&1 \
		|| warn "could not purge hyprpaper/hyprlock/hypridle"
fi

# ly resolves ~/.local/state for its session log before creating the directory,
# and aborts the session with FileNotFound when a fresh home lacks it.
mkdir -p "$SKEL/.local/state"

# A slightly slimmer bar than the 40px stock thickness. This is the user's
# token config, so it stays editable from Settings > Taskbar > Bar size.
install -Dm644 "$HERE/config/caelestia/tokens.json" "$SKEL/.config/caelestia/tokens.json"

# Status pills shipped with the image. The shell's plugin host reads Main.qml
# from ~/.config/caelestia/plugins/<name> and only loads what the state file
# enables, so both the folders and that file have to be in the skeleton.
say "installing caelestia plugins"
rm -rf "$SKEL/.config/caelestia/plugins"
mkdir -p "$SKEL/.config/caelestia/plugins" "$SKEL/.local/state/caelestia"
cp -r "$HERE/config/caelestia/plugins/." "$SKEL/.config/caelestia/plugins/"
install -Dm644 "$HERE/config/caelestia/plugins-state.json" \
	"$SKEL/.local/state/caelestia/plugins.json"

mkdir -p "$SKEL/.config/gtk-3.0" "$SKEL/.config/gtk-4.0"
cp "$HERE/config/gtk/gtk-3.0/"* "$SKEL/.config/gtk-3.0/"
cp "$HERE/config/gtk/gtk-4.0/"* "$SKEL/.config/gtk-4.0/"
cp "$HERE/config/bash/bashrc" "$SKEL/.bashrc"
cp "$HERE/config/bash/bash_profile" "$SKEL/.bash_profile"
chmod 0755 "$SKEL/.bashrc" "$SKEL/.bash_profile"

install -Dm755 "$HERE/config/bin/tomos-polkit" "$ROOTFS/usr/local/bin/tomos-polkit"
install -Dm755 "$HERE/config/bin/tomos-session" "$ROOTFS/usr/local/bin/tomos-session"
install -Dm755 "$HERE/config/bin/tomos-shell" "$ROOTFS/usr/local/bin/tomos-shell"
install -Dm755 "$HERE/config/bin/tomos-live-apps" "$ROOTFS/usr/local/bin/tomos-live-apps"
install -Dm755 "$HERE/config/bin/tomos-wallpaper" "$ROOTFS/usr/local/bin/tomos-wallpaper"
install -Dm755 "$HERE/config/bin/tomos-auto-updates" "$ROOTFS/usr/local/bin/tomos-auto-updates"

# --- system identity --------------------------------------------------------
say "branding the system"
install -Dm644 "$HERE/branding/os-release" "$ROOTFS/etc/os-release"
install -Dm644 "$HERE/branding/os-release" "$ROOTFS/usr/lib/os-release"
install -Dm644 "$HERE/branding/issue" "$ROOTFS/etc/issue"
install -Dm644 "$HERE/branding/issue" "$ROOTFS/etc/issue.net"
cat >"$ROOTFS/etc/lsb-release" <<-EOF
	DISTRIB_ID=tomos
	DISTRIB_RELEASE=1.0
	DISTRIB_CODENAME=neon
	DISTRIB_DESCRIPTION="tomos 1.0 (neon)"
EOF
# The image is the installed wording; the live session adds "live session" to
# these three files at boot (config/live/tomos-live-setup), the same way it swaps
# in the LIVE wallpaper, so installs never advertise themselves as live media.
cat >"$ROOTFS/etc/motd" <<-'EOF'

  tomos 1.0 neon :: hyprland
  super+return terminal   super+d launcher   super+q close   super+l lock

EOF
printf 'tomos\n' >"$ROOTFS/etc/hostname"
cat >"$ROOTFS/etc/hosts" <<-EOF
	127.0.0.1 localhost
	127.0.1.1 tomos

	::1 localhost ip6-localhost ip6-loopback
	ff02::1 ip6-allnodes
	ff02::2 ip6-allrouters
EOF

install -Dm755 "$HERE/branding/sudoers-tomos" "$ROOTFS/etc/sudoers.d/90-tomos-live"
chmod 0440 "$ROOTFS/etc/sudoers.d/90-tomos-live"

mkdir -p "$ROOTFS/usr/share/tomos/wallpapers" "$ROOTFS/usr/share/pixmaps"
install -Dm644 "$A/wallpaper.png" "$ROOTFS/usr/share/tomos/wallpapers/tomos-neon.png"
install -Dm644 "$A/wallpaper-live.png" "$ROOTFS/usr/share/tomos/wallpapers/tomos-neon-live.png"
# Alternates in the same palette, shipped so a user can switch with anything
# that takes a file path (swaybg, hyprpaper, the image viewer). The rendered
# neon wallpaper above stays the default; these are artwork checked in as JPEGs
# because they are photographs of a render, not something rsvg can draw.
for wp in "$HERE"/branding/artwork/wallpapers/*.jpg; do
	[ -f "$wp" ] || continue
	install -Dm644 "$wp" "$ROOTFS/usr/share/tomos/wallpapers/$(basename "$wp")"
done
install -Dm644 "$A/logo.png" "$ROOTFS/usr/share/tomos/logo.png"
install -Dm644 "$A/logo.png" "$ROOTFS/usr/share/pixmaps/tomos.png"
install -Dm644 "$A/logo.png" "$ROOTFS/usr/share/icons/hicolor/512x512/apps/tomos.png"
# The custom icon set: every launchable app gets a mark, so no stock theme
# icon sits next to ours in the launcher. branding/icons/marks owns the list;
# the checker and the boot harness read the same file, so they cannot drift.
ICON_MARKS="$(grep -v '^#' "$HERE/branding/icons/marks" | tr '\n' ' ')"
for icon in $ICON_MARKS; do
	install -Dm644 "$HERE/branding/icons/tomos-$icon.svg" \
		"$ROOTFS/usr/share/icons/hicolor/scalable/apps/tomos-$icon.svg"
done
# Two packages make the shell's icons work properly, and an older rootfs being
# rebuilt in place will not have them yet:
#  * qt6-svg-plugins supplies Qt's qsvg imageformat/iconengine plugins. Without
#    it libqt6svg6 is only a library, and every SVG-only icon in a Qt app (the
#    launcher included) is blank.
#  * librsvg2-bin renders the hicolor PNGs inside the rootfs, so the build no
#    longer depends on the host having rsvg-convert.
# A rootfs that was already customised once has had its apt lists cleared;
# refresh them before asking for the two packages below.
if [ -z "$(ls -A "$ROOTFS/var/lib/apt/lists" 2>/dev/null)" ]; then
	say "refreshing the package index"
	in_rootfs "apt-get update -qq" || { echo "tomos: apt-get update failed" >&2; exit 1; }
fi
if [ ! -f "$ROOTFS/usr/lib/x86_64-linux-gnu/qt6/plugins/imageformats/libqsvg.so" ]; then
	say "installing the Qt SVG icon engine"
	in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends qt6-svg-plugins" \
		|| { echo "tomos: could not install qt6-svg-plugins" >&2; exit 1; }
fi
if [ ! -x "$ROOTFS/usr/bin/rsvg-convert" ]; then
	say "installing librsvg for icon rendering"
	in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends librsvg2-bin" \
		|| { echo "tomos: could not install librsvg2-bin" >&2; exit 1; }
fi
for size in 16 24 32 48 64 128 256 512; do
	install -d "$ROOTFS/usr/share/icons/hicolor/${size}x${size}/apps"
done
# Render inside the rootfs: no host tool, and the same source SVGs the build
# installs. The extra 16/24 px sizes are what a dense launcher or HiDPI downscale
# can ask for; the checker below fails the build if they stop reading.
say "rendering the custom icons"
in_rootfs "for icon in $ICON_MARKS; do for size in 16 24 32 48 64 128 256 512; do rsvg-convert -w \$size -h \$size /usr/share/icons/hicolor/scalable/apps/tomos-\$icon.svg -o /usr/share/icons/hicolor/\${size}x\${size}/apps/tomos-\$icon.png || exit 1; done; done" \
	|| { echo "tomos: icon rendering failed" >&2; exit 1; }
install -Dm755 "$HERE/build/check-icons.py" "$ROOTFS/tmp/check-icons.py"
install -Dm644 "$HERE/branding/icons/marks" "$ROOTFS/tmp/tomos-marks"
say "checking icon legibility at 16/24/32 px"
in_rootfs "python3 /tmp/check-icons.py /usr/share/icons/hicolor 16 24 32 --marks /tmp/tomos-marks" \
	|| { echo "tomos: the custom icons do not read at small sizes" >&2; exit 1; }
rm -f "$ROOTFS/tmp/check-icons.py" "$ROOTFS/tmp/tomos-marks"

# Put the remaining marks on the stock entries. Editing them in place is
# simpler than a /usr/local override layer and does not depend on the launcher
# reading that directory. Epiphany is the secondary web browser, so the browser
# mark does not overwrite Chrome's brand.
while IFS=: read -r entry icon; do
	if [ ! -f "$ROOTFS/usr/share/applications/$entry" ]; then
		warn "no $entry; not wiring $icon"
		continue
	fi
	sed -i "s/^Icon=.*/Icon=$icon/" "$ROOTFS/usr/share/applications/$entry"
done <<'EOF'
kitty.desktop:tomos-terminal
thunar.desktop:tomos-files
thunar-bulk-rename.desktop:tomos-files
org.gnome.Epiphany.desktop:tomos-browser
org.xfce.mousepad.desktop:tomos-editor
vim.desktop:tomos-terminal
mpv.desktop:tomos-video
imv.desktop:tomos-images
imv-dir.desktop:tomos-images
org.gnome.FileRoller.desktop:tomos-archive
org.pwmt.zathura.desktop:tomos-reader
org.pwmt.zathura-pdf-poppler.desktop:tomos-reader
org.pulseaudio.pavucontrol.desktop:tomos-audio
blueman-manager.desktop:tomos-bluetooth
blueman-adapters.desktop:tomos-bluetooth
org.gnome.DiskUtility.desktop:tomos-disks
gnome-disk-image-mounter.desktop:tomos-disks
gnome-disk-image-writer.desktop:tomos-disks
org.gnome.seahorse.Application.desktop:tomos-passwords
gcr-prompter.desktop:tomos-passwords
virt-manager.desktop:tomos-vms
qemu.desktop:tomos-vms
btop.desktop:tomos-monitor
htop.desktop:tomos-monitor
galculator.desktop:tomos-calculator
thunar-settings.desktop:tomos-settings
org.xfce.mousepad-settings.desktop:tomos-settings
EOF

# --- live session -----------------------------------------------------------
say "configuring live session"
install -Dm644 "$HERE/branding/live-config/tomos.conf" "$ROOTFS/etc/live/config.conf.d/tomos.conf"
install -Dm755 "$HERE/config/live/tomos-live-setup" "$ROOTFS/usr/local/sbin/tomos-live-setup"
# Snapshots and the GRUB entries to boot them; the installer wires it up on btrfs.
install -Dm755 "$HERE/config/snapshot/tomos-snapshot" "$ROOTFS/usr/local/sbin/tomos-snapshot"
install -Dm644 "$HERE/config/systemd/tomos-live-setup.service" \
	"$ROOTFS/etc/systemd/system/tomos-live-setup.service"
# systemd-zram-generator turns /dev/zram0 into swap during early boot, in the
# live session and on installed systems alike.
install -Dm644 "$HERE/config/systemd/zram-generator.conf" \
	"$ROOTFS/etc/systemd/zram-generator.conf"


# --- installer --------------------------------------------------------------
# The GTK installer is built from the vendored source inside the chroot
# and installed as the packaged .deb; the launcher on the live desktop and
# in the app grid is the same entry.
say "installing the tomos installer"
# the installer's own wallpaper search paths
install -d "$ROOTFS/usr/share/backgrounds/tomos"
install -Dm644 "$A/wallpaper.png" "$ROOTFS/usr/share/backgrounds/tomos/wallpaper.png"

# the old shell installer lived here and would shadow the GUI .deb binary in
# /usr/bin for anything that resolves tomos-installer through PATH
rm -f "$ROOTFS/usr/local/bin/tomos-installer"

# --- fastfetch --------------------------------------------------------------
install -Dm644 "$HERE/config/fastfetch/config.jsonc" "$ROOTFS/etc/fastfetch/config.jsonc"
install -Dm644 "$HERE/config/fastfetch/tomos.txt" "$ROOTFS/usr/share/tomos/fastfetch-tomos.txt"

# the installer restores this theme into the installed /boot/grub
install -d "$ROOTFS/usr/share/tomos/grub-theme"
cp "$HERE/branding/grub/theme.txt" "$ROOTFS/usr/share/tomos/grub-theme/theme.txt"
cp "$A/grub-bg.png" "$ROOTFS/usr/share/tomos/grub-theme/background.png"
cp "$A"/select_*.png "$ROOTFS/usr/share/tomos/grub-theme/"
[ -f "$ROOTFS/usr/share/grub/unicode.pf2" ] &&
	mkdir -p "$ROOTFS/usr/share/tomos/grub-theme/fonts" &&
	cp "$ROOTFS/usr/share/grub/unicode.pf2" "$ROOTFS/usr/share/tomos/grub-theme/fonts/unicode.pf2"

# --- boot splash ------------------------------------------------------------
say "installing plymouth theme"
PLY="$ROOTFS/usr/share/plymouth/themes/tomos"
install -d "$PLY"
install -m644 "$HERE/branding/plymouth/tomos/tomos.plymouth" "$PLY/tomos.plymouth"
install -m644 "$HERE/branding/plymouth/tomos/tomos.script" "$PLY/tomos.script"
install -m644 "$A/logo.png" "$PLY/logo.png"
install -m644 "$A/bar-bg.png" "$PLY/bar-bg.png"
install -m644 "$A/scan.png" "$PLY/scan.png"
install -Dm644 "$HERE/branding/plymouth/plymouthd.conf" "$ROOTFS/etc/plymouth/plymouthd.conf"
install -Dm755 "$HERE/config/initramfs/tomos-theme.hook" "$ROOTFS/etc/initramfs-tools/hooks/tomos-theme"
# TPM2 unlock: the token plugin, and the script that tries it before cryptroot
# asks for the passphrase. The 00- prefix keeps it ahead of cryptroot.
install -Dm755 "$HERE/config/initramfs/tomos-tpm2.hook" "$ROOTFS/etc/initramfs-tools/hooks/tomos-tpm2"
install -Dm755 "$HERE/config/initramfs/tomos-tpm2-unlock" "$ROOTFS/etc/initramfs-tools/scripts/local-top/00-tomos-tpm2"

# The initramfs is built from the theme registered through update-alternatives,
# not from plymouthd.conf, so register the tomos theme before the initramfs runs.
if in_rootfs "update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth /usr/share/plymouth/themes/tomos/tomos.plymouth 200 && update-alternatives --set default.plymouth /usr/share/plymouth/themes/tomos/tomos.plymouth"; then
	say "plymouth theme active: tomos"
else
	warn "could not register the plymouth theme"
fi

# Some maintainer scripts chown to service groups (dnsmasq, qemu, shadow, …)
# whose ids the build's user namespace cannot map, and chown then fails with
# EINVAL. A shim lets those calls through for the duration of one dpkg run.
chown_shim_on() {
	cat >"$ROOTFS/usr/local/bin/chown" <<-'EOF'
		#!/bin/sh
		# tomos build shim: see chown_shim_on in 20-customize.sh
		/usr/bin/chown "$@" || true
		exit 0
	EOF
	chmod 0755 "$ROOTFS/usr/local/bin/chown"
}
chown_shim_off() { rm -f "$ROOTFS/usr/local/bin/chown"; }
# greetd's postinst creates _greetd with `adduser --home /var/lib/greetd`, and
# adduser chowns that home to the new uid. A build that is not root runs in a
# user namespace where only root is mapped, so the chown fails with EINVAL and
# greetd stays unconfigured. These shims create the user and the home without
# touching ownership: the image is squashed -all-root, so the owner is lost
# anyway and the greeter only needs a world-readable home.
dm_user_shim_on() {
	# dpkg runs maintainer scripts with its own PATH, which does not reach
	# /usr/local/bin, so the shim has to sit on the real path. Keep the originals
	# next to it and put them back in dm_user_shim_off.
	for tool in adduser addgroup; do
		if [ -e "$ROOTFS/usr/sbin/$tool" ] && [ ! -e "$ROOTFS/usr/sbin/$tool.tomos-real" ]; then
			mv "$ROOTFS/usr/sbin/$tool" "$ROOTFS/usr/sbin/$tool.tomos-real"
		fi
	done
	cat >"$ROOTFS/usr/sbin/addgroup" <<-'EOF'
		#!/bin/sh
		# tomos build shim: see dm_user_shim_on in 20-customize.sh
		for last; do :; done
		/usr/sbin/groupadd -f -r "$last"
	EOF
	cat >"$ROOTFS/usr/sbin/adduser" <<-'EOF'
		#!/bin/sh
		# tomos build shim: see dm_user_shim_on in 20-customize.sh
		home=
		group=
		while [ "$#" -gt 1 ]; do
			case "$1" in
			--home) home=$2; shift 2 ;;
			--ingroup) group=$2; shift 2 ;;
			*) shift ;;
			esac
		done
		/usr/sbin/useradd -r -M -d "${home:-/nonexistent}" ${group:+-g "$group"} "$1" || true
		[ -n "$home" ] && install -d -m0755 "$home"
		exit 0
	EOF
	chmod 0755 "$ROOTFS/usr/sbin/addgroup" "$ROOTFS/usr/sbin/adduser"
}
dm_user_shim_off() {
	rm -f "$ROOTFS/usr/sbin/addgroup" "$ROOTFS/usr/sbin/adduser"
	for tool in adduser addgroup; do
		if [ -e "$ROOTFS/usr/sbin/$tool.tomos-real" ]; then
			mv "$ROOTFS/usr/sbin/$tool.tomos-real" "$ROOTFS/usr/sbin/$tool"
		fi
	done
}

# A run that stopped mid-install leaves packages unconfigured, which makes every
# later apt call fail before it installs anything. Finish them first.
if in_rootfs "dpkg --audit" | grep -q .; then
	say "finishing packages an earlier run left unconfigured"
	chown_shim_on
	in_rootfs "dpkg --configure -a" || warn "some packages still need configuring"
	chown_shim_off
fi

# --- google chrome ----------------------------------------------------------
say "installing google chrome"
CHROME_DEB="$CACHE/google-chrome-stable_current_amd64.deb"
if [ ! -s "$CHROME_DEB" ]; then
	curl -fL --retry 3 -o "$CHROME_DEB" \
		https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb ||
		{ echo "tomos: could not download google chrome" >&2; exit 1; }
fi
install -Dm644 "$CHROME_DEB" "$ROOTFS/tmp/google-chrome.deb"
# Chrome pulls fonts-liberation from the archive. A stale index makes apt claim
# that dependency is unavailable, so refresh the lists and retry once.
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/google-chrome.deb"; then
	say "refreshing apt lists and retrying google chrome"
	in_rootfs "apt-get update -qq" || true
	if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y /tmp/google-chrome.deb"; then
		echo "tomos: could not install google chrome" >&2
		exit 1
	fi
fi
rm -f "$ROOTFS/tmp/google-chrome.deb"
[ -f "$ROOTFS/opt/google/chrome/chrome" ] ||
	{ echo "tomos: google chrome is not installed" >&2; exit 1; }

# --- tailscale ---------------------------------------------------------------
# Tailscale is not in the Ubuntu archive, so the image carries Tailscale's own
# repository. The key goes in /usr/share/keyrings and the suite mirrors the
# image's, so the CLI and the daemon stay upgradable from apt.
say "installing tailscale"
TS_KEY=/usr/share/keyrings/tailscale-archive-keyring.gpg
mkdir -p "$ROOTFS/usr/share/keyrings"
curl -fsSL --retry 3 -o "$ROOTFS$TS_KEY" \
	"https://pkgs.tailscale.com/stable/ubuntu/$SUITE.noarmor.gpg" ||
	{ echo "tomos: could not fetch the tailscale signing key for $SUITE" >&2; exit 1; }
chmod 0644 "$ROOTFS$TS_KEY"
cat >"$ROOTFS/etc/apt/sources.list.d/tailscale.sources" <<-EOF
	Types: deb
	URIs: https://pkgs.tailscale.com/stable/ubuntu
	Suites: $SUITE
	Components: main
	Signed-By: $TS_KEY
EOF
chown_shim_on
if ! in_rootfs "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends tailscale"; then
	chown_shim_off
	echo "tomos: could not install tailscale from pkgs.tailscale.com" >&2
	exit 1
fi
chown_shim_off
in_rootfs "dpkg -s tailscale >/dev/null 2>&1" ||
	{ echo "tomos: tailscale did not install" >&2; exit 1; }
# The daemon must be running for the shell plugin to read a status at all; the
# package's preset is not applied inside the build chroot, so link it by hand.
TS_UNIT=""
for u in usr/lib/systemd/system/tailscaled.service lib/systemd/system/tailscaled.service; do
	[ -f "$ROOTFS/$u" ] && TS_UNIT="/$u" && break
done
[ -n "$TS_UNIT" ] || { echo "tomos: tailscale installed without tailscaled.service" >&2; exit 1; }
ln -sf "$TS_UNIT" "$ROOTFS/etc/systemd/system/multi-user.target.wants/tailscaled.service"

# --- automatic updates -------------------------------------------------------
# unattended-upgrades is what the apt-daily timers call; the switches live in
# 20auto-upgrades and only tomos-auto-updates writes them, so the Updates page's
# toggle is the single place that decides. A fresh image starts off: nothing
# should install packages at boot until the user asks for it.
say "setting up automatic updates"
chown_shim_on
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends unattended-upgrades"; then
	chown_shim_off
	echo "tomos: could not install unattended-upgrades" >&2
	exit 1
fi
chown_shim_off
in_rootfs "dpkg -s unattended-upgrades >/dev/null 2>&1" ||
	{ echo "tomos: unattended-upgrades did not install" >&2; exit 1; }
[ -x "$ROOTFS/usr/local/bin/tomos-auto-updates" ] ||
	{ echo "tomos: tomos-auto-updates is missing from the image" >&2; exit 1; }
printf 'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Unattended-Upgrade "0";\n' \
	>"$ROOTFS/etc/apt/apt.conf.d/20auto-upgrades"
chmod 0644 "$ROOTFS/etc/apt/apt.conf.d/20auto-upgrades"
# Chrome is the default browser for the live account (created from /etc/skel)
# and for anything that asks xdg for a system-wide default.
cat >"$SKEL/.config/mimeapps.list" <<-'EOF'
	[Default Applications]
	x-scheme-handler/http=google-chrome.desktop
	x-scheme-handler/https=google-chrome.desktop
	x-scheme-handler/about=google-chrome.desktop
	x-scheme-handler/unknown=google-chrome.desktop
	text/html=google-chrome.desktop
	application/xhtml+xml=google-chrome.desktop
EOF
install -Dm644 "$SKEL/.config/mimeapps.list" "$ROOTFS/etc/xdg/mimeapps.list"

# --- display manager (TDM, optional) ----------------------------------------
# ly stays the default login screen; TDM is built and installed so the shell's
# Login screen card (plugins/login) can switch to it with tomos-dm.
# greetd and cage come from the archive, but greetd's postinst cannot create its
# user here; install them with the shim. A failed earlier run can leave greetd
# half-configured, and the postinst would then take its upgrade path, so purge it
# first and start from a fresh install.
say "installing the TDM runtime (greetd, cage)"
if in_rootfs "dpkg-query -W -f='\${Status}' greetd 2>/dev/null | grep -qv 'install ok installed'"; then
	in_rootfs "dpkg --purge --force-all greetd" >/dev/null 2>&1 || true
fi
dm_user_shim_on
if ! in_rootfs "apt-get install -y --no-install-recommends greetd cage libpam-google-authenticator"; then
	dm_user_shim_off
	echo "tomos: could not install greetd/cage" >&2
	exit 1
fi
dm_user_shim_off
# TDM comes from github.com/Spruhantom/tomos-tdm1, vendored under vendor/
# (see VENDORED for the pinned commit). Since 0.2 the greeter runs under
# tdm-session, which starts cage itself and restarts it if the greeter dies.
say "building tomos display manager (tdm)"
rm -rf "$ROOTFS/tmp/tdm-src"
cp -a "$HERE/vendor/Tomos-display-manager" "$ROOTFS/tmp/tdm-src"
# a previous run trims the package lists, so a re-run of this stage needs them back
if ! compgen -G "$ROOTFS/var/lib/apt/lists/*Packages*" >/dev/null; then
	in_rootfs "apt-get update -qq"
fi
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends build-essential pkg-config libgtk-4-dev rustc cargo"; then
	echo "tomos: could not install the TDM build dependencies" >&2
	exit 1
fi
if ! in_rootfs "cd /tmp/tdm-src && CARGO_HOME=/root/.cargo cargo build --release --locked --bins"; then
	echo "tomos: tdm build failed" >&2
	exit 1
fi
install -Dm755 "$ROOTFS/tmp/tdm-src/target/release/tdm" "$ROOTFS/usr/bin/tdm"
install -Dm755 "$ROOTFS/tmp/tdm-src/target/release/tdm-greeter" "$ROOTFS/usr/bin/tdm-greeter"
# from here on these are TDM's own data files, installed the way its install.sh does
install -Dm755 "$HERE/vendor/Tomos-display-manager/data/tdm-session" "$ROOTFS/usr/bin/tdm-session"
# the switcher is TDM's own, adapted here for ly@tty2 and display-manager.service
install -Dm755 "$HERE/config/bin/tomos-dm" "$ROOTFS/usr/bin/tomos-dm"
# the login card's root helper: greeter appearance, display and the 2FA PAM line
install -Dm755 "$HERE/config/bin/tomos-tdm-settings" "$ROOTFS/usr/bin/tomos-tdm-settings"
# the card turns the otpauth line into a QR code; without the binary it still
# shows the line, so a missing package is a warning rather than a failed build
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends qrencode"; then
	warn "qrencode missing: the login card will show the 2FA secret without a QR code"
fi
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/logo.png" "$ROOTFS/usr/share/tdm/logo.png"
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/fonts/TDMIcons.otf" \
	"$ROOTFS/usr/share/fonts/tdm/TDMIcons.otf"
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/fonts/LICENSE-OFL.txt" \
	"$ROOTFS/usr/share/licenses/tdm/TDMIcons-LICENSE-OFL.txt"
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/wallpaper-eclipse.png" \
	"$ROOTFS/usr/share/backgrounds/tomos/wallpaper-eclipse.png"
# the greeter keeps its remembered user in /var/lib/tdm; systemd-tmpfiles creates
# it owned by the greeter account at boot (the build squashes owners to root)
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/tdm.tmpfiles" \
	"$ROOTFS/usr/lib/tmpfiles.d/tdm.conf"
install -Dm644 "$HERE/vendor/Tomos-display-manager/data/50-tdm-greeter.rules" \
	"$ROOTFS/etc/polkit-1/rules.d/50-tdm-greeter.rules"
rm -rf "$ROOTFS/tmp/tdm-src"

# --- installer (GTK, same toolchain) ----------------------------------------
say "building the tomos installer"
# the installer's Depends are also in packages.list; install them here too so an
# incremental build over an older rootfs still satisfies dpkg
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends btrfs-progs dosfstools e2fsprogs squashfs-tools rsync parted fdisk cryptsetup cryptsetup-initramfs lvm2"; then
	echo "tomos: could not install the installer's runtime dependencies" >&2
	exit 1
fi
# a previous run trims the package lists, so a re-run of this stage needs them back
if ! compgen -G "$ROOTFS/var/lib/apt/lists/*Packages*" >/dev/null; then
	in_rootfs "apt-get update -qq"
fi
# the installer is a GTK4 Rust binary and is built inside the chroot
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends build-essential pkg-config libgtk-4-dev rustc cargo"; then
	echo "tomos: could not install the installer build dependencies" >&2
	exit 1
fi
rm -rf "$ROOTFS/tmp/ti-src"
cp -a "$HERE/vendor/tomos-installer2" "$ROOTFS/tmp/ti-src"
# cargo decides what to rebuild by timestamps and the tree is copied with them
# intact, so a restored target dir whose sources did not change only relinks.
TI_KEY="$(tree_hash "$HERE/vendor/tomos-installer2" \
	"rustc=$(in_rootfs "rustc --version | cut -d' ' -f2" || echo unknown)")"
cache_restore tomos-installer "$TI_KEY" "$ROOTFS/tmp/ti-src/target" || true
if ! in_rootfs "cd /tmp/ti-src && CARGO_HOME=/root/.cargo sh packaging/build-deb.sh"; then
	echo "tomos: installer build failed" >&2
	exit 1
fi
cache_store tomos-installer "$TI_KEY" "$ROOTFS/tmp/ti-src/target"
if ! in_rootfs "dpkg -i /tmp/ti-src/target/deb/tomos-installer_*_amd64.deb"; then
	echo "tomos: could not install the tomos installer package" >&2
	exit 1
fi
install -Dm644 "$ROOTFS/usr/share/applications/tomos-installer.desktop" \
	"$SKEL/Desktop/install-tomos.desktop"
chmod 0755 "$SKEL/Desktop/install-tomos.desktop"
rm -rf "$ROOTFS/tmp/ti-src"

# --- ly (login screen) ------------------------------------------------------
# ly is not packaged for Ubuntu (Debian has an open ITP), so it is built here with
# the Zig release its build.zig requires. X11 support is off: every session in
# this image is Wayland, which keeps libxcb out of the build.
say "building ly (TUI display manager)"
LY_VER=1.5.0
LY_TAR="$CACHE/ly-$LY_VER.tar.gz"
ZIG_TAR="$CACHE/zig-0.17.0.tar.xz"
if [ ! -s "$LY_TAR" ]; then
	curl -fL --retry 3 -o "$LY_TAR" \
		"https://codeberg.org/fairyglade/ly/archive/v$LY_VER.tar.gz" ||
		{ echo "tomos: could not download the ly source" >&2; exit 1; }
fi
if [ ! -s "$ZIG_TAR" ]; then
	curl -fL --retry 3 -o "$ZIG_TAR" https://ziglang.org/download/0.17.0/zig-x86_64-linux-0.17.0.tar.xz ||
		{ echo "tomos: could not download zig" >&2; exit 1; }
fi
# ly's Zig build embeds a build-cache path hash that differs between two builds
# of the same sources, so rebuilding it on every run would hand each build a
# different /usr/bin/ly and force 30-iso.sh to squash again (it compares content,
# not mtimes). Build it again only when its inputs change: the two tarballs and
# the flags below.
LY_KEY="$(printf '%s\n' \
	"$(sha256sum "$LY_TAR" | cut -d' ' -f1)" \
	"$(sha256sum "$ZIG_TAR" | cut -d' ' -f1)" \
	'-Doptimize=ReleaseSafe -Denable_x11_support=false -Dinit_system=systemd' |
	sha256sum | cut -d' ' -f1)"
PAM_EXTRACTED=0
PAM_PC_DIR="$ROOTFS/usr/lib/x86_64-linux-gnu/pkgconfig"
if [ -x "$ROOTFS/usr/bin/ly" ] && [ "$(cat "$WORK/ly.key" 2>/dev/null)" = "$LY_KEY" ]; then
	say "reusing the ly build (sources unchanged)"
else
	rm -rf "$ROOTFS/tmp/ly-src" "$ROOTFS/tmp/ly-zig-cache" "$ROOTFS"/tmp/zig-x86_64-linux-*
	mkdir -p "$ROOTFS/tmp/ly-src"
	# --no-same-owner: the archives carry uid 1000 entries and the build's user
	# namespace can only map root, so a plain extract fails to chown them
	tar -xzf "$LY_TAR" -C "$ROOTFS/tmp/ly-src" --strip-components=1 --no-same-owner
	tar -xf "$ZIG_TAR" -C "$ROOTFS/tmp" --no-same-owner
	ZIG_BIN="$(basename "$(echo "$ROOTFS"/tmp/zig-x86_64-linux-*)")/zig"
	# ly links against pam. libpam0g-dev cannot be installed here: it upgrades
	# libpam-modules-bin, whose unpack chowns a file to root:shadow, an id this
	# user namespace cannot map. The headers and linker symlinks are taken out
	# of the .deb directly and removed again once ly is built.
	if [ ! -f "$ROOTFS/usr/include/security/pam_appl.h" ]; then
		say "taking the pam headers out of libpam0g-dev"
		in_rootfs "cd /tmp && apt-get download libpam0g-dev" >/dev/null ||
			{ echo "tomos: could not download libpam0g-dev" >&2; exit 1; }
		in_rootfs "cd /tmp && dpkg-deb --fsys-tarfile libpam0g-dev_*.deb | tar -x --no-same-owner -C /" ||
			{ echo "tomos: could not unpack libpam0g-dev" >&2; exit 1; }
		PAM_EXTRACTED=1
	fi
	[ -f "$ROOTFS/usr/include/security/pam_appl.h" ] ||
		{ echo "tomos: the pam headers are missing" >&2; exit 1; }
	# pam.pc lists libaudit as a private requirement and pkg-config aborts
	# without its .pc file; nothing here links libaudit, so a stub is enough.
	AUDIT_STUB=0
	if [ ! -f "$PAM_PC_DIR/audit.pc" ]; then
		install -d "$PAM_PC_DIR"
		printf 'Name: audit\nDescription: tomos build stub\nVersion: 1.0\nLibs:\nCflags:\n' >"$PAM_PC_DIR/audit.pc"
		AUDIT_STUB=1
	fi
	if ! in_rootfs "cd /tmp/ly-src && ZIG_GLOBAL_CACHE_DIR=/tmp/ly-zig-cache ZIG_LOCAL_CACHE_DIR=/tmp/ly-zig-cache /tmp/$ZIG_BIN build -Doptimize=ReleaseSafe -Denable_x11_support=false -Dinit_system=systemd installexe"; then
		echo "tomos: the ly build failed" >&2
		exit 1
	fi
	rm -rf "$ROOTFS/tmp/ly-src" "$ROOTFS/tmp/ly-zig-cache" "$ROOTFS"/tmp/zig-x86_64-linux-* \
		"$ROOTFS"/tmp/libpam0g-dev_*.deb
	if [ "$AUDIT_STUB" = 1 ]; then
		rm -f "$PAM_PC_DIR/audit.pc"
	fi
	printf '%s\n' "$LY_KEY" >"$WORK/ly.key"
fi
for f in usr/bin/ly etc/pam.d/ly usr/lib/systemd/system/ly@.service etc/ly/config.ini; do
	[ -e "$ROOTFS/$f" ] || { echo "tomos: ly did not install $f" >&2; exit 1; }
done
say "ly installed into /usr/bin with its PAM service and systemd unit"

# The tomos login screen: ly ships one commented config.ini, so only the keys
# below change — the rest of upstream's documentation and any option a later
# ly adds stay in place. The ASCII mark itself is drawn by the Lua animation
# hook, which needs the file in /etc/ly for both the live session and installs.
say "theming the ly login screen"
LY_CONF="$ROOTFS/etc/ly/config.ini"
[ -f "$LY_CONF" ] || { echo "tomos: ly installed no /etc/ly/config.ini" >&2; exit 1; }
ly_set() {
	local key="$1" value="$2"
	grep -qE "^${key} = " "$LY_CONF" ||
		{ echo "tomos: ly config has no '${key}' key" >&2; exit 1; }
	sed -i -E "s|^${key} = .*|${key} = ${value}|" "$LY_CONF"
}
ly_set animation lua
ly_set lua_animation_file /etc/ly/tomos.lua
ly_set animation_frame_delay 200
ly_set bg 0x0005080E
ly_set fg 0x00EAFEFF
ly_set border_fg 0x0025DDFF
ly_set error_fg 0x01FF5A6E
ly_set error_bg 0x0005080E
ly_set blank_box true
ly_set box_title tomos
ly_set box_position_h 0.5
ly_set box_position_v 0.62
ly_set clock %H:%M
ly_set asterisk 0x2022
ly_set input_len 32
# A failed sign-in keeps the password by upstream default; starting the next
# attempt empty lets a retype replace it without erasing the old one first.
ly_set clear_password true
ly_set numlock false
ly_set full_color true
ly_set bigclock none
ly_set corner_top_left shutdown,restart,password
ly_set corner_top_right clock
ly_set corner_bottom_left version
ly_set corner_bottom_right null
install -Dm644 "$HERE/config/ly/tomos.lua" "$ROOTFS/etc/ly/tomos.lua"
in_rootfs "ly --validate-config /etc/ly/config.ini" ||
	{ echo "tomos: the themed ly config does not validate" >&2; exit 1; }
say "ly themed: navy/cyan palette, ASCII tomos mark, box below it"
if [ "$PAM_EXTRACTED" = 1 ]; then
	rm -rf "$ROOTFS/usr/include/security" "$PAM_PC_DIR"/pam*.pc
	rm -f "$ROOTFS"/usr/lib/x86_64-linux-gnu/libpam*.so
fi

# --- word editor ------------------------------------------------------------
# The editor needs rustc 1.95 (edition 2024 + egui), newer than 26.04's 1.93, so
# the build uses rustup inside the chroot and throws the toolchain away after.
say "building tomos worddocedit"
rm -rf "$ROOTFS/tmp/wc-src"
cp -a "$HERE/vendor/tomos-worddocedit" "$ROOTFS/tmp/wc-src"
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends cmake clang libssl-dev"; then
	echo "tomos: could not install the word editor build dependencies" >&2
	exit 1
fi
# The toolchain, the crate registry and the target dir are the expensive parts:
# keep them, and skip the rustup download when the restored toolchain is intact.
WC_KEY="$(tree_hash "$HERE/vendor/tomos-worddocedit" "rustup=1.95.0")"
cache_restore worddocedit-cargo "$WC_KEY" "$ROOTFS/root/.cargo" || true
cache_restore worddocedit-rustup "$WC_KEY" "$ROOTFS/root/.rustup" || true
cache_restore worddocedit-target "$WC_KEY" "$ROOTFS/tmp/wc-src/target" || true
if [ ! -x "$ROOTFS/root/.cargo/bin/rustup" ]; then
	if ! in_rootfs "curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain 1.95.0 --no-modify-path"; then
		echo "tomos: could not install the Rust toolchain for the word editor" >&2
		exit 1
	fi
fi
if ! in_rootfs "cd /tmp/wc-src && . /root/.cargo/env && cargo build --release --locked -p wordcraft && sh packaging/linux/tomos-deb.sh"; then
	echo "tomos: word editor build failed" >&2
	exit 1
fi
cache_store worddocedit-cargo "$WC_KEY" "$ROOTFS/root/.cargo"
cache_store worddocedit-rustup "$WC_KEY" "$ROOTFS/root/.rustup"
cache_store worddocedit-target "$WC_KEY" "$ROOTFS/tmp/wc-src/target"
if ! in_rootfs "dpkg -i /tmp/wc-src/target/deb/tomos-worddocedit_*_amd64.deb"; then
	echo "tomos: could not install the word editor package" >&2
	exit 1
fi
rm -rf "$ROOTFS/tmp/wc-src" "$ROOTFS/root/.cargo" "$ROOTFS/root/.rustup"
# the toolchain and GTK headers must not stay in the image
in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y build-essential pkg-config libgtk-4-dev rustc cargo cmake clang libssl-dev" >/dev/null 2>&1 \
	|| warn "could not remove the build dependencies"
in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get autoremove -y" >/dev/null 2>&1 || true

# --- hyprmod ----------------------------------------------------------------
# hyprmod's hyprland-* libraries are PyPI-only; install it into a venv that
# still sees the distro's PyGObject, and expose the console script.
say "installing hyprmod"
rm -rf "$ROOTFS/tmp/hyprmod-src" "$ROOTFS/opt/hyprmod"
cp -a "$HERE/vendor/hyprmod" "$ROOTFS/tmp/hyprmod-src"
# --no-deps: PyGObject and pycairo come from the distro (the venv sees them),
# only the PyPI-only hyprland-* libraries are pulled in.
if ! in_rootfs "python3 -m venv --system-site-packages /opt/hyprmod && /opt/hyprmod/bin/pip install --no-cache-dir --disable-pip-version-check --no-deps /tmp/hyprmod-src hyprland-config hyprland-schema hyprland-state hyprland-monitors hyprland-socket"; then
	echo "tomos: could not install hyprmod" >&2
	exit 1
fi
rm -rf "$ROOTFS/tmp/hyprmod-src"
ln -sf /opt/hyprmod/bin/hyprmod "$ROOTFS/usr/bin/hyprmod"
install -Dm644 "$HERE/vendor/hyprmod/data/applications/io.github.bluemancz.hyprmod.desktop" \
	"$ROOTFS/usr/share/applications/io.github.bluemancz.hyprmod.desktop"
# hyprmod is installed after the icon block, so wire its entry here instead.
sed -i "s/^Icon=.*/Icon=tomos-settings/" "$ROOTFS/usr/share/applications/io.github.bluemancz.hyprmod.desktop"
install -Dm644 "$HERE/vendor/hyprmod/data/icons/hicolor/scalable/apps/io.github.bluemancz.hyprmod.svg" \
	"$ROOTFS/usr/share/icons/hicolor/scalable/apps/io.github.bluemancz.hyprmod.svg"
install -Dm644 "$HERE/vendor/hyprmod/data/metainfo/io.github.bluemancz.hyprmod.metainfo.xml" \
	"$ROOTFS/usr/share/metainfo/io.github.bluemancz.hyprmod.metainfo.xml"

# --- caelestia shell --------------------------------------------------------
# quickshell and the Caelestia shell/plugin are vendored and built here; the
# archive ships neither, and 26.04 has no libcava. Four traps are encoded in
# the commands below:
#  * dpkg cannot chgrp a setgid-shadow file inside the build's user namespace,
#    so the pam packages are held for this stage; letting apt upgrade them
#    fails on libpam-modules-bin and leaves the package database half-unpacked.
#  * resolute has no libcava, so cava's cavacore.c is built here. 0.10.7 is the
#    last release whose cava_init takes the 7 arguments this shell passes.
#  * a full -j$(nproc) Qt build OOMs an 8 GB machine (the OOMed binary takes the
#    whole session with it), so the job count is capped at 4.
#  * the runtime libraries the shell links are installed explicitly after the
#    purge: autoremove would otherwise delete libjemalloc2/libqalculate23 and
#    the shell would not start.
say "building quickshell + caelestia shell"
QMLDIR_MA=/usr/lib/x86_64-linux-gnu/qt6/qml
in_rootfs "apt-mark hold libpam0g libpam-runtime libpam-modules libpam-modules-bin" >/dev/null \
	|| warn "could not hold the pam packages"
# The held libpam0g cannot be upgraded here: libpam-modules-bin's postinst
# chgrps pam_extrausers_chkpwd to the shadow group, which is not mapped in the
# build namespace. libpam0g-dev must therefore come from the same version as
# the held library instead of the newer one apt would pick.
PAM_VER="$(in_rootfs "dpkg-query -W -f='\${Version}' libpam0g")"
[ -n "$PAM_VER" ] || { echo "tomos: cannot determine the libpam0g version" >&2; exit 1; }
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends g++ cmake ninja-build pkg-config libcli11-dev libjemalloc-dev libunwind-dev libdwarf-dev libpipewire-0.3-dev libpam0g-dev=$PAM_VER libudev-dev libdrm-dev libgbm-dev libegl-dev libgles-dev libgl-dev libxkbcommon-dev wayland-protocols libxcb-icccm4-dev libxcb-keysyms1-dev libxcb-ewmh-dev libpixman-1-dev libinput-dev libpolkit-agent-1-dev libqalculate-dev libaubio-dev libsensors-dev libfftw3-dev qt6-base-dev qt6-base-private-dev qt6-declarative-dev qt6-declarative-private-dev qt6-wayland-dev qt6-wayland-private-dev qt6-shadertools-dev qt6-svg-dev qt6-multimedia-dev python3-pip"; then
	echo "tomos: could not install the shell build dependencies" >&2
	exit 1
fi

rm -rf "$ROOTFS/tmp/qs-src" "$ROOTFS/tmp/cs-src" "$ROOTFS/tmp/m3-src" "$ROOTFS/tmp/cava-src"
cp -a "$HERE/vendor/quickshell" "$ROOTFS/tmp/qs-src"
cp -a "$HERE/vendor/caelestia-shell" "$ROOTFS/tmp/cs-src"
cp -a "$HERE/vendor/m3shapes" "$ROOTFS/tmp/m3-src"
cp -a "$HERE/vendor/cava" "$ROOTFS/tmp/cava-src"

# tomos keeps the bar across the top of the screen; that layout is not upstream,
# so it travels as a patch against the vendored clone (build/patches, base
# d999d487) and is applied to the copy that gets built. The check is
# idempotent: a pristine checkout patches cleanly, while a vendor tree that was
# already edited by hand is recognised by a reverse dry-run and left alone.
# Anything else is a mismatch and stops the build instead of silently shipping
# a left-hand bar.
say "applying the caelestia top-bar patch"
install -Dm644 "$HERE/build/patches/caelestia-topbar.patch" \
	"$ROOTFS/tmp/caelestia-topbar.patch"
if in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward --dry-run < /tmp/caelestia-topbar.patch >/dev/null"; then
	in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward < /tmp/caelestia-topbar.patch"
elif in_rootfs "cd /tmp/cs-src && patch -p1 --batch --reverse --dry-run < /tmp/caelestia-topbar.patch >/dev/null"; then
	say "top-bar changes already present in the vendored tree"
else
	echo "tomos: the caelestia top-bar patch does not apply" >&2
	exit 1
fi
rm -f "$ROOTFS/tmp/caelestia-topbar.patch"

# Larger launcher icons and a readable, cyan bar mark. Same idempotent pattern:
# a pristine checkout applies forward, one that already carries the edit is
# recognised by the reverse dry-run, anything else stops the build.
say "applying the caelestia icon-size patch"
install -Dm644 "$HERE/build/patches/caelestia-icon-size.patch" \
	"$ROOTFS/tmp/caelestia-icon-size.patch"
if in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward --dry-run < /tmp/caelestia-icon-size.patch >/dev/null"; then
	in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward < /tmp/caelestia-icon-size.patch"
elif in_rootfs "cd /tmp/cs-src && patch -p1 --batch --reverse --dry-run < /tmp/caelestia-icon-size.patch >/dev/null"; then
	say "icon-size changes already present in the vendored tree"
else
	echo "tomos: the caelestia icon-size patch does not apply" >&2
	exit 1
fi
rm -f "$ROOTFS/tmp/caelestia-icon-size.patch"

# The caps/num indicators collapse to a zero-width cell when they are off.
# Left at their glyph width they pushed the status icons against the pill's
# right edge; same idempotent pattern as above.
say "applying the caelestia status-icon spacing patch"
install -Dm644 "$HERE/build/patches/caelestia-status-icons-spacing.patch" \
	"$ROOTFS/tmp/caelestia-status-icons-spacing.patch"
if in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward --dry-run < /tmp/caelestia-status-icons-spacing.patch >/dev/null"; then
	in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward < /tmp/caelestia-status-icons-spacing.patch"
elif in_rootfs "cd /tmp/cs-src && patch -p1 --batch --reverse --dry-run < /tmp/caelestia-status-icons-spacing.patch >/dev/null"; then
	say "status-icon spacing changes already present in the vendored tree"
else
	echo "tomos: the caelestia status-icon spacing patch does not apply" >&2
	exit 1
fi
rm -f "$ROOTFS/tmp/caelestia-status-icons-spacing.patch"

# Nexus updates and plugins pages, the weather location picker, a bar-size
# control, and the plugin host in the shell root. Same idempotent pattern as
# the patches above.
say "applying the caelestia nexus patch"
install -Dm644 "$HERE/build/patches/caelestia-nexus.patch" \
	"$ROOTFS/tmp/caelestia-nexus.patch"
if in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward --dry-run < /tmp/caelestia-nexus.patch >/dev/null"; then
	in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward < /tmp/caelestia-nexus.patch"
elif in_rootfs "cd /tmp/cs-src && patch -p1 --batch --reverse --dry-run < /tmp/caelestia-nexus.patch >/dev/null"; then
	say "nexus changes already present in the vendored tree"
else
	echo "tomos: the caelestia nexus patch does not apply" >&2
	exit 1
fi
rm -f "$ROOTFS/tmp/caelestia-nexus.patch"

# The plugins' status cards live in Nexus > Plugins, next to the other
# settings, and each plugin's Settings.qml is loaded there. Same idempotent
# pattern as the patches above.
say "applying the caelestia plugin-settings patch"
install -Dm644 "$HERE/build/patches/caelestia-plugin-settings.patch" \
	"$ROOTFS/tmp/caelestia-plugin-settings.patch"
if in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward --dry-run < /tmp/caelestia-plugin-settings.patch >/dev/null"; then
	in_rootfs "cd /tmp/cs-src && patch -p1 --batch --forward < /tmp/caelestia-plugin-settings.patch"
elif in_rootfs "cd /tmp/cs-src && patch -p1 --batch --reverse --dry-run < /tmp/caelestia-plugin-settings.patch >/dev/null"; then
	say "plugin-settings changes already present in the vendored tree"
else
	echo "tomos: the caelestia plugin-settings patch does not apply" >&2
	exit 1
fi
rm -f "$ROOTFS/tmp/caelestia-plugin-settings.patch"

# quickshell is the bulk of a build (1331 ninja steps), so its build tree is
# cached; the key covers the sources, the flags below and the toolchain that
# compiles them, since the objects embed all three.
QT_VER="$(in_rootfs "dpkg-query -W -f='\${Version}' qt6-base-dev" || echo unknown)"
GCC_VER="$(in_rootfs "g++ -dumpversion" || echo unknown)"
QS_KEY="$(tree_hash "$HERE/vendor/quickshell" \
	"flags=Release,-DUSE_JEMALLOC=ON,-DCRASH_HANDLER=OFF,-DINSTALL_QMLDIR=$QMLDIR_MA" \
	"qt=$QT_VER" "gcc=$GCC_VER")"
QS_BUILD_DIR="$ROOTFS/tmp/qs-src/build"
# cmake writes absolute paths into its cache; the tree is restored to the same
# /tmp/qs-src/build it was built in, so the cache stays valid.
cache_restore quickshell "$QS_KEY" "$QS_BUILD_DIR" || true
say "building quickshell"
if ! in_rootfs "cd /tmp/qs-src && cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DDISTRIBUTOR=tomos -DCRASH_HANDLER=OFF -DUSE_JEMALLOC=ON -DINSTALL_QMLDIR=$QMLDIR_MA && cmake --build build -j4 && cmake --install build --prefix /usr"; then
	echo "tomos: quickshell build failed" >&2
	exit 1
fi
cache_store quickshell "$QS_KEY" "$QS_BUILD_DIR"

M3_KEY="$(tree_hash "$HERE/vendor/m3shapes" "flags=Release,-DINSTALL_QMLDIR=$QMLDIR_MA" "qt=$QT_VER" "gcc=$GCC_VER")"
cache_restore m3shapes "$M3_KEY" "$ROOTFS/tmp/m3-src/build" || true
say "building m3shapes"
if ! in_rootfs "cd /tmp/m3-src && cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr -DINSTALL_QMLDIR=$QMLDIR_MA && cmake --build build -j4 && cmake --install build"; then
	echo "tomos: m3shapes build failed" >&2
	exit 1
fi
cache_store m3shapes "$M3_KEY" "$ROOTFS/tmp/m3-src/build"

# cava ships its visualiser core as cavacore.c; only that is needed, and the
# shell finds it through pkg-config
say "building libcava"
if ! in_rootfs "mkdir -p /usr/include/cava /usr/lib/x86_64-linux-gnu/pkgconfig && cp /tmp/cava-src/cavacore.h /usr/include/cava/ && cc -shared -fPIC -O2 -o /usr/lib/x86_64-linux-gnu/libcava.so /tmp/cava-src/cavacore.c -lfftw3 -lm && printf 'prefix=/usr\nName: cava\nDescription: cava core\nVersion: 0.10.7\nLibs: -lcava\nCflags: -I/usr/include\n' > /usr/lib/x86_64-linux-gnu/pkgconfig/cava.pc"; then
	echo "tomos: libcava build failed" >&2
	exit 1
fi

# the shell's cmake reads these from git when they are not given, and the
# vendored tree may be a plain copy without .git
CS_REV="$(git -C "$HERE/vendor/caelestia-shell" rev-parse --short HEAD 2>/dev/null || echo unknown)"
CS_VER="$(git -C "$HERE/vendor/caelestia-shell" describe --tags --always 2>/dev/null || echo 0.1.0)"
CS_VER="${CS_VER#v}"
# The shell links the quickshell libraries it installed just above, so its key
# carries the quickshell key: a rebuilt quickshell invalidates this cache rather
# than leaving objects linked against the previous one.
CS_PATCH_KEY="$(cat "$HERE"/build/patches/caelestia-topbar.patch \
	"$HERE"/build/patches/caelestia-icon-size.patch \
	"$HERE"/build/patches/caelestia-status-icons-spacing.patch \
	"$HERE"/build/patches/caelestia-nexus.patch \
	"$HERE"/build/patches/caelestia-plugin-settings.patch | sha256sum | cut -d' ' -f1)"
CS_KEY="$(tree_hash "$HERE/vendor/caelestia-shell" \
	"patches=$CS_PATCH_KEY" "version=$CS_VER-$CS_REV" "quickshell=$QS_KEY")"
cache_restore caelestia "$CS_KEY" "$ROOTFS/tmp/cs-src/build" || true
say "building the caelestia shell $CS_VER"
if ! in_rootfs "cd /tmp/cs-src && cmake -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DVERSION=$CS_VER -DGIT_REVISION=$CS_REV -DDISTRIBUTOR=tomos -DINSTALL_LIBDIR=/usr/lib/caelestia -DINSTALL_QMLDIR=$QMLDIR_MA -DINSTALL_QSCONFDIR=/etc/xdg/quickshell/caelestia && cmake --build build -j4 && cmake --install build --prefix /usr"; then
	echo "tomos: caelestia shell build failed" >&2
	exit 1
fi
cache_store caelestia "$CS_KEY" "$ROOTFS/tmp/cs-src/build"

# the shell draws its icons from Material Symbols Rounded and its clock from
# Rubik; neither is packaged in 26.04, so both are vendored and installed here
say "installing the shell fonts"
install -Dm644 "$HERE/branding/fonts/MaterialSymbolsRounded.ttf" \
	"$ROOTFS/usr/share/fonts/truetype/material-symbols/MaterialSymbolsRounded.ttf"
install -Dm644 "$HERE/branding/fonts/Rubik.ttf" \
	"$ROOTFS/usr/share/fonts/truetype/rubik/Rubik.ttf"
in_rootfs "fc-cache -f" >/dev/null 2>&1 || warn "fc-cache failed"

# Qt 6.11 added DoubleSpinBox to QtQuick.Controls and 26.04 ships Qt 6.10, so
# the settings stepper gets an API-compatible stand-in next to StyledSpinBox
#  * the shell targets Qt 6.11 APIs in three places, so on older Qt it gets a
#    DoubleSpinBox stand-in, an Elevation that accepts per-corner radii, and the
#    inline component that names its id "char" (a reserved word) is renamed.
QT_VER="$(in_rootfs "pkg-config --modversion Qt6Core" 2>/dev/null | tr -d '\r' || true)"
if [ -n "$QT_VER" ] && [ "$(printf '%s\n' "$QT_VER" | cut -d. -f2)" -lt 11 ]; then
	say "backporting the shell's Qt 6.11 APIs for Qt $QT_VER"
	SH="$ROOTFS/etc/xdg/quickshell/caelestia"
	if grep -q 'DoubleSpinBox' "$SH/components/controls/StyledSpinBox.qml"; then
		install -Dm644 "$HERE/config/caelestia/DoubleSpinBox.qml" \
			"$SH/components/controls/DoubleSpinBox.qml"
		install -Dm644 "$HERE/config/caelestia/SpinBoxIndicator.qml" \
			"$SH/components/controls/SpinBoxIndicator.qml"
	fi
	install -Dm644 "$HERE/config/caelestia/Elevation.qml" \
		"$SH/components/effects/Elevation.qml"
	perl -pi -e 's/\bchar\b/charItem/g' "$SH/modules/lock/center/InputField.qml"
fi

# The shell's built-in fallback wallpaper and logo are what it draws before a
# wallpaper is picked and in the dashboard; ship the tomos ones so the shell is
# branded even on a fresh home directory.
say "branding the shell assets"
if ! in_rootfs "python3 -c \"from PIL import Image; Image.open('/usr/share/tomos/wallpapers/tomos-neon.png').convert('RGB').save('/etc/xdg/quickshell/caelestia/assets/wallpaper.webp', 'WEBP', quality=90)\""; then
	cp "$ROOTFS/usr/share/tomos/wallpapers/tomos-neon.png" \
		"$ROOTFS/etc/xdg/quickshell/caelestia/assets/wallpaper.webp"
fi
install -Dm644 "$HERE/branding/artwork/tomos-logo.svg" \
	"$ROOTFS/etc/xdg/quickshell/caelestia/assets/logo.svg"

# the cli is plain python; it generates the Material You palette from the
# wallpaper, so its only dependencies are pillow and materialyoucolor
say "installing the caelestia cli"
if ! in_rootfs "python3 -m pip install --break-system-packages --no-cache-dir --disable-pip-version-check --no-input materialyoucolor"; then
	echo "tomos: could not install materialyoucolor" >&2
	exit 1
fi
rm -rf "$ROOTFS/usr/lib/python3/dist-packages/caelestia"
cp -a "$HERE/vendor/caelestia-cli/src/caelestia" "$ROOTFS/usr/lib/python3/dist-packages/caelestia"
# The theme step refreshes Chrome's colour policy by launching it. With a fresh
# live profile that launch opens Chrome's first-run Terms dialog and waits for a
# click, which blocks the wallpaper/theme step and with it the shell start.
# Headless applies the policy and exits in about a second. Idempotent like the
# top-bar patch: a reverse dry-run recognises a tree that already has it.
CLI_PATCH="$HERE/build/patches/caelestia-cli-chrome-headless.patch"
if patch -p1 --batch --forward --dry-run -d "$ROOTFS/usr/lib/python3/dist-packages" \
	<"$CLI_PATCH" >/dev/null; then
	patch -p1 --batch --forward -d "$ROOTFS/usr/lib/python3/dist-packages" <"$CLI_PATCH"
elif patch -p1 --batch --reverse --dry-run -d "$ROOTFS/usr/lib/python3/dist-packages" \
	<"$CLI_PATCH" >/dev/null; then
	say "caelestia cli chrome policy fix already present"
else
	echo "tomos: the caelestia cli chrome policy patch does not apply" >&2
	exit 1
fi
cat >"$ROOTFS/usr/bin/caelestia" <<-'EOF'
	#!/bin/sh
	# tomos :: caelestia cli (vendored)
	exec /usr/bin/python3 -m caelestia "$@"
EOF
chmod 0755 "$ROOTFS/usr/bin/caelestia"

say "removing the shell build dependencies"
in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y g++ cmake ninja-build pkg-config libcli11-dev libjemalloc-dev libunwind-dev libdwarf-dev libpipewire-0.3-dev libpam0g-dev libudev-dev libdrm-dev libgbm-dev libegl-dev libgles-dev libgl-dev libxkbcommon-dev libxcb-icccm4-dev libxcb-keysyms1-dev libxcb-ewmh-dev libpixman-1-dev libinput-dev libpolkit-agent-1-dev libqalculate-dev libaubio-dev libsensors-dev libfftw3-dev qt6-base-dev qt6-base-private-dev qt6-declarative-dev qt6-declarative-private-dev qt6-wayland-dev qt6-wayland-private-dev qt6-shadertools-dev qt6-svg-dev qt6-multimedia-dev python3-pip" >/dev/null 2>&1 \
	|| warn "could not purge the shell build dependencies"
in_rootfs "apt-mark unhold libpam0g libpam-runtime libpam-modules libpam-modules-bin" >/dev/null 2>&1 || true
in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get autoremove -y" >/dev/null 2>&1 || true
rm -rf "$ROOTFS/usr/include/cava"

# autoremove takes the shell's runtime libraries with the -dev packages; put
# them back explicitly so the result does not depend on packages.list order
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libjemalloc2 libqalculate23 libaubio5 libsensors5 libfftw3-double3 libpolkit-agent-1-0 libqt6multimedia6 libqt6svg6 libqt6concurrent6 libqt6sql6 libqt6network6 qt6-qpa-plugins qt6-image-formats-plugins python3-pil qml6-module-qtqml qml6-module-qtqml-models qml6-module-qtqml-workerscript qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-dialogs qml6-module-qtquick-effects qml6-module-qtquick-layouts qml6-module-qtquick-shapes qml6-module-qtquick-templates qml6-module-qtquick-window qml6-module-qtmultimedia qml6-module-qt-labs-platform qml6-module-qt-labs-settings qml6-module-qt5compat-graphicaleffects"; then
	echo "tomos: could not install the shell runtime dependencies" >&2
	exit 1
fi
if in_rootfs "ldd /usr/bin/quickshell | grep -q 'not found'"; then
	echo "tomos: quickshell is missing runtime libraries after the purge" >&2
	exit 1
fi
rm -rf "$ROOTFS/tmp/qs-src" "$ROOTFS/tmp/cs-src" "$ROOTFS/tmp/m3-src" "$ROOTFS/tmp/cava-src"

# greetd owns the greeter session; tdm-greeter is its UI, cage hosts GTK.
# It is installed but not enabled: ly is the default login screen.
GREETD_USER=_greetd
if [ -f "$ROOTFS/usr/lib/sysusers.d/greetd.conf" ]; then
	GREETD_USER="$(sed -n 's/^u[[:space:]]\+\([^[:space:]]\+\).*/\1/p' \
		"$ROOTFS/usr/lib/sysusers.d/greetd.conf" | head -1)"
	[ -n "$GREETD_USER" ] || GREETD_USER=_greetd
fi
# cage needs the DRM and input devices; the greetd greeter account is created
# without those groups, so the greeter would exit before creating a session.
for group in video render input; do
	in_rootfs "getent group $group >/dev/null 2>&1 || groupadd -r $group"
done
in_rootfs "usermod -aG video,render,input $GREETD_USER" \
	|| warn "could not add $GREETD_USER to the video/input groups"

# the greeter runs as $GREETD_USER and cannot enter a 0750 home; the image is
# squashed -all-root, so the owner cannot be the greeter and the mode must allow it.
install -d -m0755 "$ROOTFS/var/lib/greetd"
install -d "$ROOTFS/etc/greetd" "$ROOTFS/etc/tdm"
# TDM's own greetd/greeter configuration, with the image's greeter account and
# the session name this image actually installs (hyprland.desktop: Hyprland).
sed -e "s/@GREETD_USER@/$GREETD_USER/g" -e "s/_greetd/$GREETD_USER/g" \
	"$HERE/vendor/Tomos-display-manager/data/greetd-config.toml" >"$ROOTFS/etc/greetd/config.toml"
sed "s/^default_session = .*/default_session = Hyprland/" \
	"$HERE/vendor/Tomos-display-manager/data/greeter.conf" >"$ROOTFS/etc/tdm/greeter.conf"
# greetd's stock PAM service is a bare `@include login`, which hides the
# password step from `tdm 2fa status` and from anyone reading the file; the
# image's own copy spells the shared stack out so the 2FA line has a visible
# place to go (immediately after the password).
install -Dm644 "$HERE/config/pam.d/greetd" "$ROOTFS/etc/pam.d/greetd"

# UWSm is not installed; its session entry would only fail from the login screen.
rm -f "$ROOTFS/usr/share/wayland-sessions/hyprland-uwsm.desktop"

# --- virtualisation ---------------------------------------------------------
# packages.list covers a clean build; install them here too so an incremental
# customize over an older rootfs still ends up with the KVM/QEMU stack.
say "installing the virtualisation stack"
chown_shim_on
if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends qemu-system-x86 qemu-utils qemu-guest-agent libvirt-daemon-system libvirt-clients virt-manager virtinst ovmf swtpm"; then
	chown_shim_off
	echo "tomos: could not install the virtualisation packages" >&2
	exit 1
fi
chown_shim_off
in_rootfs "dpkg --audit" | grep -q . && warn "dpkg still reports unfinished packages"
for p in qemu-system-x86 qemu-guest-agent libvirt-daemon-system virt-manager; do
	in_rootfs "dpkg -s $p >/dev/null 2>&1" ||
		{ echo "tomos: $p did not install" >&2; exit 1; }
done

# The guest agent answers on /dev/virtio-ports/org.qemu.guest_agent.0, which only
# exists in a VM that asked for it; the package's unit is not enabled by its
# postinst, so enable it here for the live session and for installed systems.
# Enabling with a symlink rather than systemctl keeps this working in the chroot.
QGA_UNIT=""
for u in usr/lib/systemd/system/qemu-guest-agent.service lib/systemd/system/qemu-guest-agent.service; do
	[ -f "$ROOTFS/$u" ] && QGA_UNIT="/$u" && break
done
[ -n "$QGA_UNIT" ] || { echo "tomos: qemu-guest-agent installed without its unit" >&2; exit 1; }
mkdir -p "$ROOTFS/etc/systemd/system/multi-user.target.wants"
ln -sf "$QGA_UNIT" "$ROOTFS/etc/systemd/system/multi-user.target.wants/qemu-guest-agent.service"
# The package's unit only tests that it is in a VM, and restarts with no delay;
# a VM without the port would then spin on a daemon that cannot open its
# channel. Require the port itself, so the agent runs exactly when a host asked.
install -d "$ROOTFS/etc/systemd/system/qemu-guest-agent.service.d"
printf '%s\n' '[Unit]' \
	'ConditionPathExists=/dev/virtio-ports/org.qemu.guest_agent.0' \
	>"$ROOTFS/etc/systemd/system/qemu-guest-agent.service.d/no-agent-port.conf"
say "qemu-guest-agent enabled for VMs that attach the guest-agent port"

# --- locales, keyboard, services --------------------------------------------
say "system settings"
printf 'LANG=en_US.UTF-8\n' >"$ROOTFS/etc/default/locale"
cat >"$ROOTFS/etc/default/keyboard" <<-EOF
	XKBMODEL="pc105"
	XKBLAYOUT="us"
	XKBVARIANT=""
	XKBOPTIONS=""
	BACKSPACE="guess"
EOF

rm -f "$ROOTFS"/etc/netplan/*.yaml 2>/dev/null || true
systemctl --root="$ROOTFS" enable NetworkManager.service ly@tty2.service \
	bluetooth.service power-profiles-daemon.service tomos-live-setup.service \
	>/dev/null 2>&1 || warn "could not enable services offline"
# TDM is installed for the shell's Login screen card, but ly is the default.
systemctl --root="$ROOTFS" disable greetd.service >/dev/null 2>&1 || true
# ly is the login screen; the alias is what a bare `systemctl start
# display-manager` resolves, and what the installed system gets as well.
ln -sf /usr/lib/systemd/system/ly@tty2.service \
	"$ROOTFS/etc/systemd/system/display-manager.service"

# virt-manager needs libvirt running and a NAT network to attach guests to. The
# package ships both; enable the daemon (monolithic on this suite, modular
# otherwise) and mark the default network for autostart.
if [ -f "$ROOTFS/usr/lib/systemd/system/libvirtd.service" ]; then
	systemctl --root="$ROOTFS" enable libvirtd.service libvirtd.socket >/dev/null 2>&1 ||
		warn "could not enable libvirtd"
else
	systemctl --root="$ROOTFS" enable virtqemud.socket virtnetworkd.socket >/dev/null 2>&1 ||
		warn "could not enable the modular libvirt daemons"
fi
if [ ! -f "$ROOTFS/etc/libvirt/qemu/networks/default.xml" ]; then
	install -d "$ROOTFS/etc/libvirt/qemu/networks"
	cat >"$ROOTFS/etc/libvirt/qemu/networks/default.xml" <<-'EOF'
		<network>
		  <name>default</name>
		  <uuid>1d9a4f0e-2c53-4d9e-9d7a-6c6f7b2c0001</uuid>
		  <forward mode='nat'/>
		  <bridge name='virbr0' stp='on' delay='0'/>
		  <ip address='192.168.122.1' netmask='255.255.255.0'>
		    <dhcp>
		      <range start='192.168.122.2' end='192.168.122.254'/>
		    </dhcp>
		  </ip>
		</network>
	EOF
fi
install -d "$ROOTFS/etc/libvirt/qemu/networks/autostart"
ln -sf ../default.xml "$ROOTFS/etc/libvirt/qemu/networks/autostart/default.xml"
# live-config would race the deterministic setup unit above
systemctl --root="$ROOTFS" mask live-config.service >/dev/null 2>&1 || true
systemctl --root="$ROOTFS" mask systemd-networkd.service >/dev/null 2>&1 || true
systemctl --root="$ROOTFS" set-default graphical.target >/dev/null 2>&1 || true

# Debian publishes awk, sudo, visudo and editor through update-alternatives;
# the packages' maintainer scripts create those links. A rootfs without them
# boots with no awk and no sudo, which breaks the live session and installer
# silently, so treat it as a build error here rather than repairing it later.
say "checking update-alternatives links"
for link in awk sudo visudo sudoedit; do
	# these are absolute symlinks, so test for the link itself (-L) rather than
	# following it: -e would resolve /etc/alternatives/... against the host
	if [ ! -e "$ROOTFS/usr/bin/$link" ] && [ ! -L "$ROOTFS/usr/bin/$link" ] &&
		[ ! -e "$ROOTFS/usr/sbin/$link" ] && [ ! -L "$ROOTFS/usr/sbin/$link" ]; then
		echo "tomos: /usr/bin/$link is missing (update-alternatives did not run)" >&2
		exit 1
	fi
done

# --- build leftovers --------------------------------------------------------
# The stages above compile the installer, ly, the word editor and the
# shell, so the rootfs collects compilers, -dev packages and build tools. apt
# autoremove only takes the ones it marked automatic, and an image that
# predates a prune keeps older ones marked manual, which is how ~85 orphaned
# -dev packages once shipped. Remove the whole installed -dev set explicitly,
# then the build tools, and fail the build if any survive: this image is not a
# development rootfs.
installed_matching() {
	awk -v re="$1" 'BEGIN { RS = ""; FS = "\n" }
		{
			pkg = ""; status = ""
			for (i = 1; i <= NF; i++) {
				if ($i ~ /^Package: /) pkg = substr($i, 10)
				if ($i ~ /^Status: /) status = $i
			}
			if (pkg ~ re && status ~ /install ok installed/) print pkg
		}' "$ROOTFS/var/lib/dpkg/status" | sort -u
}
installed_devs() {
	installed_matching '-dev$'
}
# Installed packages that depend on $1: removing it would remove them too, or
# leave the rootfs with a dependency apt cannot satisfy.
dependents_of() {
	awk -v want="$1" 'BEGIN { RS = ""; FS = "\n" }
		{
			pkg = ""; status = ""; deps = ""
			for (i = 1; i <= NF; i++) {
				if ($i ~ /^Package: /) pkg = substr($i, 10)
				if ($i ~ /^Status: /) status = $i
				if ($i ~ /^(Pre-)?Depends: /)
					deps = deps "," substr($i, index($i, ":") + 1)
			}
			if (status !~ /install ok installed/) next
			n = split(deps, parts, ",")
			for (i = 1; i <= n; i++) {
				d = parts[i]
				sub(/\(.*/, "", d); gsub(/[ \t]/, "", d); sub(/:.*/, "", d)
				if (d == want) print pkg
			}
		}' "$ROOTFS/var/lib/dpkg/status" | sort -u
}
say "removing leftover -dev packages"
devs="$(installed_devs | tr '\n' ' ')"
if [ -n "$devs" ]; then
	chown_shim_on
	if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y $devs"; then
		warn "could not purge every leftover -dev package"
	fi
	if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y"; then
		warn "autoremove after the -dev purge reported a problem"
	fi
	chown_shim_off
fi
devs="$(installed_devs | tr '\n' ' ')"
if [ -n "$devs" ]; then
	echo "tomos: the rootfs still installs -dev packages: $devs" >&2
	exit 1
fi

# Build tools are ordinary packages, so the -dev sweep above cannot reach them.
# Purge the ones nothing in the image depends on, and keep only what an
# installed package declares: hyprland Depends on binutils for its plugin
# manager, and `apt-get purge binutils` takes hyprland with it, so ld and as
# stay behind that declaration. Everything else (make, cmake, ninja,
# pkg-config, autotools) is build-only and goes.
say "removing build tools nothing depends on"
buildtools=""
for pkg in $(installed_matching '^(make|cmake|ninja-build|pkg-config|autoconf|automake|libtool|bison|flex|gperf|binutils)$'); do
	depends_on="$(dependents_of "$pkg" | tr '\n' ' ')"
	if [ -n "$depends_on" ]; then
		say "keeping $pkg: ${depends_on% } depends on it"
	else
		buildtools="$buildtools $pkg"
	fi
done
if [ -n "$buildtools" ]; then
	chown_shim_on
	if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get purge -y $buildtools"; then
		warn "could not purge every build tool"
	fi
	if ! in_rootfs "DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y"; then
		warn "autoremove after the build tool purge reported a problem"
	fi
	chown_shim_off
fi
# A survivor nothing depends on is a leftover, so treat it as a build error.
for pkg in make cmake ninja-build pkg-config autoconf automake libtool bison flex gperf; do
	tool="$(installed_matching "^$pkg\$")"
	[ -n "$tool" ] || continue
	if [ -z "$(dependents_of "$pkg")" ]; then
		echo "tomos: the rootfs still installs the build tool $pkg" >&2
		exit 1
	fi
done

# --- icon cache -------------------------------------------------------------
# hicolor ships an icon-theme.cache from the distro packages. Icons added after
# it was generated are only seen by GTK once the cache is rebuilt.
say "refreshing the hicolor icon cache"
in_rootfs "gtk-update-icon-cache -f -t /usr/share/icons/hicolor" >/dev/null 2>&1 \
	|| warn "could not refresh the hicolor icon cache"

# --- initramfs --------------------------------------------------------------
say "building initramfs"
# Small initramfs: dependency mode plus the pinned module list below, which is
# all the live boot needs to find the squashfs and keep the splash up.
cat >"$ROOTFS/etc/initramfs-tools/initramfs.conf" <<-EOF
	MODULES=dep
	COMPRESS=zstd
	UMASK=0077
	KEYMAP=n
	BUSYBOX=auto
	DEVICE=
	NFSROOT=auto
	RUNSIZE=10%
	FSTYPE=auto
EOF
cat >"$ROOTFS/etc/initramfs-tools/modules" <<-EOF
	# tomos :: storage + drm needed to find the live medium and keep splash up.
	# The vendor GPU drivers stay out on purpose: loading i915/amdgpu/radeon/
	# nouveau here makes initramfs-tools copy their firmware, which took the
	# initrd from ~100 MB to 218 MB and made UEFI run out of memory at 2 GB.
	# efifb/simpledrm carry the splash until the real driver loads from the root.
	squashfs
	overlay
	loop
	sr_mod
	cdrom
	iso9660
	uas
	usb-storage
	sd_mod
	ahci
	libata
	nvme
	ext4
	vfat
	virtio_pci
	virtio_blk
	virtio_scsi
	xhci_hcd
	usbhid
	hid_generic
	drm
	virtio_gpu
	bochs
	qxl
	nls_cp437
	nls_iso8859-1
	nls_utf8
EOF

in_rootfs "locale-gen en_US.UTF-8" || warn "locale-gen failed"

# The build chroot's "/" is a host btrfs subvolume, so initramfs-tools cannot
# resolve it for MODULES=dep. Disable the automatic module walk and rely on the
# pinned module list above: that is what keeps the initrd small. Newer
# initramfs-tools puts the opening brace on its own line, so handle both forms.
HOOKS="$ROOTFS/usr/share/initramfs-tools/hook-functions"
if grep -q '^dep_add_modules()$' "$HOOKS"; then
	sed -i '/^dep_add_modules()$/{n;s/^{$/{ return 0;/}' "$HOOKS"
elif grep -q '^dep_add_modules() {' "$HOOKS"; then
	sed -i 's/^dep_add_modules() {$/dep_add_modules() { return 0;/' "$HOOKS"
else
	warn "dep_add_modules not found; initrd may fall back to MODULES=most"
fi

# The packaged hooks were the other half of the bloat: `kms` unconditionally
# adds i915/radeon/nouveau (nouveau alone drags in the 105 MB nvidia firmware
# set), `live` adds every net driver for network live boot, which this image
# never does, and in dep mode `framebuffer` scans /sys/class/drm — the build
# host's, not the target's — so it pulled the host GPU driver too.
KMS="$ROOTFS/usr/share/initramfs-tools/hooks/kms"
if grep -q '^for module in i915 radeon nouveau ; do$' "$KMS" 2>/dev/null; then
	sed -i '/^for module in i915 radeon nouveau ; do$/,/^done$/d' "$KMS"
fi
LIVE="$ROOTFS/usr/share/initramfs-tools/hooks/live"
if grep -q '^auto_add_modules net$' "$LIVE" 2>/dev/null; then
	sed -i 's|^auto_add_modules net$|# tomos: the live medium is local only, no net drivers here|' "$LIVE"
fi
FRAMEBUFFER="$ROOTFS/usr/share/initramfs-tools/hooks/framebuffer"
if grep -q '^[[:space:]]*class_add_modules drm$' "$FRAMEBUFFER" 2>/dev/null; then
	# The branch still needs a command, or dash rejects the hook with
	# `"fi" unexpected` and the whole framebuffer hook stops running.
	sed -i 's|^[[:space:]]*class_add_modules drm$|\t\t: # tomos: the pinned module list above decides which DRM drivers ship|' "$FRAMEBUFFER"
fi

# "-k all" does nothing with this initramfs-tools when /var/lib/initramfs-tools
# is absent, so generate for the kernel that was actually installed.
KVER="$(ls "$ROOTFS"/boot/vmlinuz-* 2>/dev/null | sed 's/.*vmlinuz-//' | sort -V | tail -1)"
[ -n "$KVER" ] || { echo "tomos: no kernel in rootfs" >&2; exit 1; }
if ! in_rootfs "update-initramfs -u -k $KVER"; then
	warn "dependency-based initramfs failed; retrying with MODULES=most"
	rm -f "$ROOTFS"/boot/initrd.img-*
	sed -i 's/^MODULES=.*/MODULES=most/' "$ROOTFS/etc/initramfs-tools/initramfs.conf"
	in_rootfs "update-initramfs -u -k $KVER" || warn "update-initramfs failed"
fi
[ -s "$ROOTFS/boot/initrd.img-$KVER" ] ||
	{ echo "tomos: no initramfs generated for $KVER" >&2; exit 1; }
say "initramfs: $(du -h "$ROOTFS/boot/initrd.img-$KVER" | cut -f1)"
# The alternative was registered before the initramfs was built; make sure the
# theme really is the active one instead of silently booting the stock splash.
case "$(readlink "$ROOTFS/etc/alternatives/default.plymouth" 2>/dev/null)" in
*/tomos.plymouth) say "plymouth theme verified in initramfs" ;;
*) warn "default.plymouth does not point at the tomos theme" ;;
esac

# The kernel depends on Ubuntu's vendor-split firmware, which is huge. Keep
# what desktops and laptops use; drop server NICs and ARM/modem blobs.
say "trimming docs ($(du -sh "$ROOTFS/usr/share/doc" 2>/dev/null | cut -f1))"
rm -rf "$ROOTFS"/usr/share/doc/* "$ROOTFS"/usr/share/man/* "$ROOTFS"/usr/share/info/*
rm -rf "$ROOTFS"/usr/share/help/* 2>/dev/null || true

say "trimming firmware ($(du -sh "$ROOTFS/usr/lib/firmware" 2>/dev/null | cut -f1))"
for blob in qcom mellanox mrvl netronome qlogic chelsio cavium liquidio \
	bnx2 bnx2x qed tehuti myricom prestera nvidia; do
	rm -rf "$ROOTFS/usr/lib/firmware/$blob"
done
find "$ROOTFS/usr/lib/firmware" -name '*.pkg' -delete 2>/dev/null || true
say "firmware after trim: $(du -sh "$ROOTFS/usr/lib/firmware" 2>/dev/null | cut -f1)"

say "trimming caches"
in_rootfs "apt-get clean" || true
rm -rf "$ROOTFS"/var/lib/apt/lists/* "$ROOTFS"/var/cache/apt/archives/*.deb
rm -rf "$ROOTFS"/var/log/* "$ROOTFS"/tmp/* "$ROOTFS"/root/.bash_history

# Ubuntu's network-manager ships a drop-in that marks every wired device
# unmanaged, because netplan is expected to own them. This image deletes netplan
# and masks systemd-networkd, so nothing did: NICs came up DOWN with no address
# and an installed system could not reach the apt mirrors.
rm -f "$ROOTFS/usr/lib/NetworkManager/conf.d/10-globally-managed-devices.conf"
# /etc/resolv.conf is the build host's, which points at systemd-resolved — not
# installed here — so no resolver answered. NetworkManager rewrites this file as
# it connects, so it only has to be sane before the first link comes up. Last
# write of the build: mounts_up copies the host's file on every in_rootfs call.
printf 'nameserver 1.1.1.1\nnameserver 9.9.9.9\n' >"$ROOTFS/etc/resolv.conf"

say "customized rootfs: $(du -sh "$ROOTFS" | cut -f1)"
