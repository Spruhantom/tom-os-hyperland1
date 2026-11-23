#!/usr/bin/env bash
# tomos :: 10-rootfs.sh — lay down the base system and install the desktop.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

mkdir -p "$WORK" "$CACHE" "$OUT"

BASE_TAR="$CACHE/ubuntu-base-$RELEASE-base-amd64.tar.gz"
if [ ! -s "$BASE_TAR" ]; then
	say "fetching ubuntu-base $RELEASE"
	curl -fL --retry 3 -o "$BASE_TAR" \
		"https://cdimage.ubuntu.com/ubuntu-base/releases/${RELEASE}/release/$(basename "$BASE_TAR")"
fi

if [ ! -f "$ROOTFS/.tomos-base" ]; then
	say "unpacking base rootfs"
	rm -rf "$ROOTFS"
	mkdir -p "$ROOTFS"
	# The build runs in a user namespace where only root is mapped, so group
	# IDs from the tarball cannot be restored. squashfs is built with -all-root
	# afterwards, which normalises ownership inside the ISO.
	tar --no-same-owner -xzf "$BASE_TAR" -C "$ROOTFS"
	touch "$ROOTFS/.tomos-base"
fi

# Some networks cannot reach archive.ubuntu.com at all; apt then keeps an empty
# index and every package looks absent (the guard below refuses that state).
# Probe the configured archive and fall back to a full mirror so a plain
# ./build/build.sh works anywhere. The mirror that answers is the one written
# into sources.list, exactly as $MIRROR always was.
ARCHIVE="$MIRROR"
FALLBACKS="${TOMOS_MIRROR_FALLBACKS-http://mirrors.edge.kernel.org/ubuntu http://azure.archive.ubuntu.com/ubuntu}"
mirror_reachable() {
	curl -fsS -o /dev/null --max-time 15 "$1/dists/$SUITE/InRelease"
}
if ! mirror_reachable "$ARCHIVE"; then
	for candidate in $FALLBACKS; do
		if mirror_reachable "$candidate"; then
			warn "cannot reach $ARCHIVE; building against $candidate"
			MIRROR="$candidate"
			break
		fi
	done
fi

say "configuring apt"
rm -f "$ROOTFS"/etc/apt/sources.list.d/*.sources "$ROOTFS"/etc/apt/sources.list
cat >"$ROOTFS/etc/apt/sources.list.d/tomos.sources" <<-EOF
	Types: deb
	URIs: $MIRROR
	Suites: $SUITE ${SUITE}-updates ${SUITE}-security
	Components: main universe restricted multiverse
	Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF

# The build runs inside a user namespace where only uid 0 is mapped, so apt
# cannot drop privileges to _apt and dpkg cannot start services.
mkdir -p "$ROOTFS/etc/apt/apt.conf.d"
cat >"$ROOTFS/etc/apt/apt.conf.d/99tomos" <<-'EOF'
	APT::Sandbox::User "root";
	Acquire::Retries "3";
	DPkg::Options { "--force-confdef"; "--force-confold"; };
EOF
cat >"$ROOTFS/usr/sbin/policy-rc.d" <<-'EOF'
	#!/bin/sh
	exit 101
EOF
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"

say "updating package index"
in_rootfs "apt-get update -qq"
# A mirror that cannot be reached leaves apt with no index at all; every package
# then looks "not in $SUITE" and is skipped, and the build only fails much later
# on an explicit install. Refuse that state here instead.
pkgnames="$(in_rootfs "apt-cache pkgnames | wc -l" | tr -d '\r')"
if [ "${pkgnames:-0}" -lt 1000 ]; then
	echo "tomos: the package index is empty ($pkgnames names); check that $MIRROR is reachable" >&2
	exit 1
fi

# Ownership shim: only root is mapped inside the build's user namespace, so a
# maintainer script that chowns to a service group makes dpkg-statoverride fail.
# Pre-registering the dbus launcher as root:root keeps dbus' postinst happy;
# 30-iso.sh restores its real group via a squashfs pseudo-definition.
install -d "$ROOTFS/usr/lib/dbus-1.0"
: >"$ROOTFS/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
chmod 4754 "$ROOTFS/usr/lib/dbus-1.0/dbus-daemon-launch-helper"
in_rootfs "dpkg-statoverride --add root root 4754 /usr/lib/dbus-1.0/dbus-daemon-launch-helper" >/dev/null 2>&1 || true

say "resolving manifest against the archive"
declare -A known=()
while read -r pkg; do known["$pkg"]=1; done < <(in_rootfs "apt-cache pkgnames")
mapfile -t wanted < <(grep -hvE '^[[:space:]]*(#|$)' "$HERE/build/packages.list")
available=()
for pkg in "${wanted[@]}"; do
	if [ -n "${known[$pkg]:-}" ]; then
		available+=("$pkg")
	else
		warn "skipping $pkg (not in $SUITE)"
	fi
done
# greetd's postinst runs adduser for its greeter account, and the chown of the
# home to the unmapped greeter uid fails inside the build's user namespace.
# Creating the home first makes adduser skip that chown.
install -d -m0755 "$ROOTFS/var/lib/greetd"

say "installing ${#available[@]} packages"
if ! in_rootfs "apt-get install -y --no-install-recommends ${available[*]}"; then
	warn "some packages did not configure; retrying"
	in_rootfs "dpkg --configure -a" || warn "dpkg still has unconfigured packages"
fi

say "rootfs ready: $(du -sh "$ROOTFS" | cut -f1)"
