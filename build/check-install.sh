#!/usr/bin/env bash
# tomos :: check-install.sh — install.sh parses and its vendor pins still exist.
#
# The README's one-line build is only as good as the commits install.sh fetches:
# an upstream force-push or a deleted branch breaks it for every new user. This
# checks the syntax and that each pinned commit can still be fetched, without
# cloning the trees into vendor/ or building anything.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REVS="$HERE/build/vendor.revs"

bash -n "$HERE/install.sh"
echo "install.sh parses"

[ -f "$REVS" ] || { echo "no $REVS" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

count=0
while read -r name url rev; do
	case "$name" in ''|\#*) continue ;; esac
	count=$((count + 1))
	if [ "${#rev}" -ne 40 ] || ! printf '%s' "$rev" | grep -qE '^[0-9a-f]{40}$'; then
		echo "vendor.revs: $name needs a full 40-char commit, not '$rev'" >&2
		exit 1
	fi
	git init -q --bare "$tmp/$name"
	git -C "$tmp/$name" remote add origin "$url"
	if ! git -C "$tmp/$name" fetch -q --depth 1 --no-tags origin "$rev"; then
		echo "vendor.revs: $name: $url no longer serves $rev" >&2
		exit 1
	fi
	got="$(git -C "$tmp/$name" rev-parse FETCH_HEAD)"
	if [ "$got" != "$rev" ]; then
		echo "vendor.revs: $name: fetched $got, wanted $rev" >&2
		exit 1
	fi
	echo "$name ${rev:0:7} resolves"
done <"$REVS"

[ "$count" -gt 0 ] || { echo "vendor.revs lists no sources" >&2; exit 1; }
echo "install.sh parses and $count vendor pins resolve"
