#!/usr/bin/env bash
# tomos :: check-iso-record.sh — require_iso_matches_build(), without a build.
#
# The harnesses trust this guard to say "the ISO you are about to boot is this
# tree's build". Booting costs minutes and a stale image is exactly what the
# guard exists to catch, so this calls it on a few bytes of fake ISO and record
# and checks every way it can answer: matching, no ISO, no record, an edited
# ISO, an older installer, and the two rootfs cases.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

failed=0

check() {
	local desc="$1"
	shift
	if "$@"; then say "ok: $desc"; else warn "FAILED: $desc"; failed=1; fi
}
has() { grep -aq "$1" "$2"; }
lacks() { ! grep -aq "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ROOTFS="$TMP/rootfs"
mkdir -p "$ROOTFS/usr/bin"
printf 'this build\n' >"$ROOTFS/usr/bin/tomos-installer"
INST_SHA="$(sha256sum "$ROOTFS/usr/bin/tomos-installer" | cut -d' ' -f1)"

# A fake ISO and the record 30-iso.sh would write for it.
reset() {
	rm -rf "$TMP/d"
	mkdir -p "$TMP/d"
	printf 'iso bytes\n' >"$TMP/d/test.iso"
	local iso_sha
	iso_sha="$(sha256sum "$TMP/d/test.iso" | cut -d' ' -f1)"
	{
		printf 'iso_sha256=%s\n' "$iso_sha"
		printf 'installer_sha256=%s\n' "$INST_SHA"
		printf 'squashfs_sha256=%064d\n' 0
		printf 'git=abc1234\n'
		printf 'dirty=0\n'
		printf 'built=2026-01-01T00:00:00Z\n'
	} >"$TMP/d/test.iso.build"
}

guard() { # -> status of require_iso_matches_build, output in $TMP/out
	if require_iso_matches_build "$1" >"$TMP/out" 2>&1; then return 0; fi
	return 1
}

say "a record that matches this tree is accepted"
reset
guard "$TMP/d/test.iso" && st=0 || st=$?
check "exits 0" test "$st" = 0
check "names the installer and revision" has "ISO matches the build record (installer ${INST_SHA:0:12}, git abc1234)" "$TMP/out"

say "an ISO that is not there"
guard "$TMP/d/absent.iso" && st=0 || st=$?
check "fails" test "$st" = 1
check "says so" has "no ISO at $TMP/d/absent.iso" "$TMP/out"

say "no build record"
reset
rm -f "$TMP/d/test.iso.build"
guard "$TMP/d/test.iso" && st=0 || st=$?
check "fails" test "$st" = 1
check "says so" has "no build record for $TMP/d/test.iso" "$TMP/out"

say "the ISO changed after it was built"
reset
printf 'iso bytes, edited\n' >"$TMP/d/test.iso"
guard "$TMP/d/test.iso" && st=0 || st=$?
check "fails" test "$st" = 1
check "says so" has "does not match its build record" "$TMP/out"

say "the ISO carries an older installer"
reset
printf 'older installer\n' >>"$ROOTFS/usr/bin/tomos-installer"
guard "$TMP/d/test.iso" && st=0 || st=$?
check "fails" test "$st" = 1
check "says so" has "older tomos-installer" "$TMP/out"
printf 'this build\n' >"$ROOTFS/usr/bin/tomos-installer"

say "a rootfs that was cleaned away is reported, not passed over"
reset
rm -rf "$ROOTFS"
guard "$TMP/d/test.iso" && st=0 || st=$?
check "still accepts the ISO" test "$st" = 0
check "warns the installer was not checked" has "no staged rootfs at $TMP/rootfs" "$TMP/out"

say "a rootfs without the installer is refused"
reset
mkdir -p "$ROOTFS/usr/bin"
guard "$TMP/d/test.iso" && st=0 || st=$?
check "fails" test "$st" = 1
check "names the missing binary" has "has no usr/bin/tomos-installer" "$TMP/out"

say "every harness runs the guard before it boots anything"
for t in 41-boot-test 42-installer-test 44-installer-luks-test 45-secureboot-guard-test; do
	f="$HERE/build/$t.sh"
	guard_line="$(grep -n 'require_iso_matches_build "\$ISO"' "$f" | head -1 | cut -d: -f1)"
	boot_line="$(grep -n 'qemu-system' "$f" | head -1 | cut -d: -f1)"
	check "$t calls the guard" test -n "$guard_line"
	check "$t calls it before QEMU" test "${guard_line:-0}" -lt "${boot_line:-0}"
	check "$t no longer only checks the file exists" lacks 'no ISO at $ISO' "$f"
done

if [ "$failed" != 0 ]; then
	warn "check-iso-record: failures above"
	exit 1
fi
say "PASS: the ISO record guard accepts a match and refuses every mismatch"
