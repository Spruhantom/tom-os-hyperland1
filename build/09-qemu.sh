#!/usr/bin/env bash
# tomos :: 09-qemu.sh — optional, rootless QEMU for boot testing.
#
# Pulls qemu-system-x86 and its run-time deps into .tools/ (skipping anything
# the host already provides) so the ISO can be booted without a system install.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$HERE/.tools"
PKGS="$TOOLS/pkgs"
ROOT="$TOOLS/root"
BIN="$TOOLS/bin"
MIRROR="${TOMOS_ARCH_MIRROR:-https://fastly.mirror.pkgbuild.com}"

mkdir -p "$PKGS" "$ROOT" "$BIN"
say()  { printf '\033[1;36m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }

# Prefer a QEMU that already works on this machine: a host binary, or the
# wrapper left by an earlier run. Arch packages are built against a current
# glibc, so on an older host they can neither run nor be allowed to replace a
# wrapper that does.
qemu_works() {
	[ -n "$1" ] && [ -x "$1" ] && "$1" --version >/dev/null 2>&1
}

host_qemu=""
for cand in "$(command -v qemu-system-x86_64 2>/dev/null || true)" /usr/bin/qemu-system-x86_64; do
	[ -n "$cand" ] || continue
	# follow symlinks, so our own wrapper is never mistaken for a host binary
	[ "$(readlink -f "$cand")" = "$(readlink -f "$BIN/qemu-system-x86_64")" ] && continue
	if qemu_works "$cand"; then
		host_qemu="$cand"
		break
	fi
done

if [ -z "$host_qemu" ] && qemu_works "$BIN/qemu-system-x86_64"; then
	say "existing QEMU works; leaving $BIN/qemu-system-x86_64 in place"
	exit 0
fi

if [ -n "$host_qemu" ]; then
	say "using host QEMU: $host_qemu"
	cat >"$BIN/qemu-system-x86_64" <<-EOF
		#!/bin/sh
		exec "$host_qemu" "\$@"
	EOF
	chmod +x "$BIN/qemu-system-x86_64"
	"$BIN/qemu-system-x86_64" --version | head -1
	exit 0
fi

fetch() {
	local name="$1" meta filename repo
	compgen -G "$PKGS/${name}-[0-9]*.pkg.tar.zst" >/dev/null && return 0
	meta="$(curl -fsSL "https://archlinux.org/packages/search/json/?name=$name" || true)"
	filename="$(printf '%s' "$meta" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin)["results"][0]["filename"])
except Exception:
    print("")
')"
	[ -n "$filename" ] || return 1
	repo="$(printf '%s' "$meta" | python3 -c 'import json,sys; print(json.load(sys.stdin)["results"][0]["repo"].lower())')"
	curl -fsSL --retry 3 -o "$PKGS/$filename" "$MIRROR/$repo/os/x86_64/$filename"
}

queue=(qemu-system-x86 qemu-common qemu-img edk2-ovmf)
seen=" "
while [ "${#queue[@]}" -gt 0 ]; do
	pkg="${queue[0]}"
	queue=("${queue[@]:1}")
	case "$seen" in *" $pkg "*) continue ;; esac
	seen="$seen$pkg "
	pacman -Q "$pkg" >/dev/null 2>&1 && continue          # host already has it
	pacman -Si "$pkg" >/dev/null 2>&1 || continue
	say "fetch $pkg"
	fetch "$pkg" || { warn "no package $pkg"; continue; }
	deps="$(pacman -Si "$pkg" | awk -F': ' '/^Depends On/{print $2}')"
	for dep in $deps; do
		queue+=("${dep%%[<>=]*}")
	done
done

say "extracting"
for f in "$PKGS"/*.pkg.tar.zst; do
	if command -v bsdtar >/dev/null 2>&1; then
		bsdtar -xf "$f" -C "$ROOT" 2>/dev/null || true
	else
		tar --zstd -xf "$f" -C "$ROOT" 2>/dev/null || true
	fi
done

cat >"$BIN/qemu-system-x86_64" <<-EOF
	#!/bin/sh
	export LD_LIBRARY_PATH="$ROOT/usr/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
	exec "$ROOT/usr/bin/qemu-system-x86_64" "\$@"
EOF
chmod +x "$BIN/qemu-system-x86_64"

say "check"
LD_LIBRARY_PATH="$ROOT/usr/lib" "$ROOT/usr/bin/qemu-system-x86_64" --version | head -1
ls "$ROOT/usr/share/edk2/x64/OVMF_CODE.4m.fd" 2>/dev/null \
	|| find "$ROOT/usr/share" -name 'OVMF_CODE*.fd' 2>/dev/null | head -3
