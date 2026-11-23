#!/bin/sh
# Builds tomos-worddocedit_<version>_amd64.deb from a release build.
#
# The deb installs the editor as tomos-worddocedit, so a distro's own
# WordCraft (if any) cannot be shadowed, and ships the tomos desktop entry and
# icons. Run after `cargo build --release -p wordcraft`.
set -eu
cd "$(dirname "$0")/../.."
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
BIN=target/release/wordcraft
[ -x "$BIN" ] || { echo "no $BIN; run cargo build --release -p wordcraft first" >&2; exit 1; }

PKG=target/deb/tomos-worddocedit_${VERSION}_amd64
rm -rf "$PKG"
install -Dm755 "$BIN" "$PKG/usr/bin/tomos-worddocedit"
# the release binary carries symbolic names and egui's embedded fonts metadata;
# stripping halves the download without losing anything the app needs
strip --strip-unneeded "$PKG/usr/bin/tomos-worddocedit" 2>/dev/null || true
install -Dm644 packaging/linux/tomos-worddocedit.desktop \
	"$PKG/usr/share/applications/tomos-worddocedit.desktop"
for size in 16x16 24x24 32x32 48x48 64x64 128x128 256x256 512x512; do
	src="assets/app-icon/hicolor/$size/apps/ai.storyteller.wordcraft.png"
	[ -f "$src" ] || continue
	install -Dm644 "$src" "$PKG/usr/share/icons/hicolor/$size/apps/tomos-worddocedit.png"
done
install -Dm644 assets/app-icon/hicolor/scalable/apps/ai.storyteller.wordcraft.svg \
	"$PKG/usr/share/icons/hicolor/scalable/apps/tomos-worddocedit.svg"
install -Dm644 LICENSE-APACHE "$PKG/usr/share/doc/tomos-worddocedit/LICENSE-APACHE"
install -Dm644 LICENSE-MIT "$PKG/usr/share/doc/tomos-worddocedit/LICENSE-MIT"

mkdir -p "$PKG/DEBIAN"
cat > "$PKG/DEBIAN/control" <<CONTROL
Package: tomos-worddocedit
Version: ${VERSION}
Section: editors
Priority: optional
Architecture: amd64
Maintainer: Spruhantom <156482821+Spruhantom@users.noreply.github.com>
Depends: libc6 (>= 2.38), libgcc-s1, libstdc++6, libfontconfig1, libfreetype6,
 libxkbcommon0, libwayland-client0, libwayland-cursor0, libwayland-egl1,
 libx11-6, libxcb1, libxcursor1, libxi6, libxrandr2, libgl1, libegl1
Homepage: https://github.com/Spruhantom/tomos-worddocedit
Description: tomos worddocedit
 The tomos word processor: a neon-themed edition of WordCraft with Word
 (.docx), OpenDocument, RTF and Markdown support, comments, track changes,
 tables, equations and PDF export.
CONTROL
dpkg-deb --root-owner-group --build "$PKG" >/dev/null
echo "$PKG.deb"
