#!/usr/bin/env bash
# tomos :: check-patches.sh — build/patches must reproduce vendor/caelestia-shell.
#
# The customize stage copies vendor/caelestia-shell into the image and applies
# build/patches on top, so the patches — not the working copy — decide which QML
# ships. A hand edit in the vendored tree with no matching hunk means a clean
# build ships something the live harness never tested; that happened once with
# two icon-size hunks missing from the patch, and only a byte comparison catches
# it. Run it by hand, or let 20-customize.sh run it before it touches the rootfs.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$HERE/vendor/caelestia-shell"
PAT="$HERE/build/patches"
GIT=(git -C "$SRC" -c safe.directory=*)

# Apply order matters: each patch is written against the tree the ones before it
# leave behind. A patch file that is not listed here fails the check rather than
# being silently skipped.
PATCHES="caelestia-topbar caelestia-icon-size caelestia-status-icons-spacing caelestia-nexus caelestia-plugin-settings"
# patches a tree other than the vendored shell
OTHER="caelestia-cli-chrome-headless"

[ -d "$SRC" ] || { echo "tomos: $SRC is missing" >&2; exit 1; }
"${GIT[@]}" rev-parse --git-dir >/dev/null 2>&1 \
	|| { echo "tomos: $SRC is not a git clone; cannot check the patch stack" >&2; exit 1; }

known=" $PATCHES $OTHER "
for f in "$PAT"/caelestia-*.patch; do
	name="$(basename "$f" .patch)"
	case "$known" in
	*" $name "*) ;;
	*) echo "tomos: $name is not listed in check-patches.sh; add it in apply order" >&2; exit 1 ;;
	esac
done

tmp="$(mktemp -d)"
base_tree="$(mktemp -d)"
drift="$(mktemp)"
trap 'rm -rf "$tmp" "$base_tree" "$drift"' EXIT

base="$("${GIT[@]}" rev-parse --short HEAD)"
"${GIT[@]}" archive HEAD | tar -x -C "$base_tree"
"${GIT[@]}" archive HEAD | tar -x -C "$tmp"
for name in $PATCHES; do
	if ! patch -p1 --batch --forward --silent -d "$tmp" <"$PAT/$name.patch"; then
		echo "tomos: $PAT/$name.patch does not apply to the vendored clone at $base" >&2
		exit 1
	fi
done

# install.sh fetches this tree fresh from the pin, so a new clone has the base
# commit with no hunk applied and 20-customize.sh patches its own copy. That is
# a valid shape: the patches applying above is the whole check it can offer.
# Every other tree still has to match what the patches produce.
if diff -r -q --exclude=.git "$base_tree" "$SRC" >"$drift"; then
	echo "vendor/caelestia-shell is the pristine base at $base; build/patches apply to it"
	exit 0
fi

if ! diff -r -q --exclude=.git "$tmp" "$SRC" >"$drift"; then
	echo "tomos: vendor/caelestia-shell is not what build/patches produces from $base:" >&2
	sed -e "s|^|  |" "$drift" | head -20 >&2
	echo "tomos: regenerate the matching patch, or drop the hand edit, before building" >&2
	exit 1
fi

echo "patches reproduce vendor/caelestia-shell at $base"
