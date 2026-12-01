#!/usr/bin/env bash
# tomos :: check-installer-tests.sh — 46-installer-tests.sh, without the VMs.
#
# 46 decides which installer tests to run, passes the firmware through, keeps a
# log per test and reports failures. Booting three VMs to check that is minutes
# of work, so this runs 46 inside throwaway trees whose 42/44/45 are stubs that
# pass or fail on demand, and checks what it did: the skip on plain firmware,
# the pass run, and a failing test being reported while the next one still runs.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

failed=0

check() {
	local desc="$1"
	shift
	if "$@"; then say "ok: $desc"; else warn "FAILED: $desc"; failed=1; fi
}
has() { grep -aq "$1" "$2"; }

# A tree that looks like the repo to 46: build/ with the real lib.sh and 46, and
# stub tests beside them so $HERE/build/<test>.sh resolves to a stub.
sandbox() {
	local dir="$1"
	rm -rf "$dir"
	mkdir -p "$dir/build" "$dir/work"
	cp "$HERE/build/lib.sh" "$HERE/build/46-installer-tests.sh" "$dir/build/"
	local t
	for t in 42-installer-test 44-installer-luks-test 45-secureboot-guard-test; do
		printf '#!/usr/bin/env bash\necho "stub %s firmware=$TOMOS_TEST_FIRMWARE secureboot=$TOMOS_TEST_SECUREBOOT"\nexit 0\n' \
			"$t" >"$dir/build/$t.sh"
		chmod +x "$dir/build/$t.sh"
	done
}

run() { # dir firmware -> status, output in $dir/out
	local dir="$1" firmware="$2"
	if TOMOS_TEST_FIRMWARE="$firmware" "$dir/build/46-installer-tests.sh" >"$dir/out" 2>&1; then
		return 0
	fi
	return 1
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

say "plain firmware: 42 and 44 run, 45 is skipped"
sandbox "$TMP/bios"
run "$TMP/bios" bios && st=0 || st=$?
check "exits 0" test "$st" = 0
check "warns that 45 is skipped" has "needs UEFI with Secure Boot: skipped" "$TMP/bios/out"
check "runs 42" has "PASS 42-installer-test" "$TMP/bios/out"
check "runs 44" has "PASS 44-installer-luks-test" "$TMP/bios/out"
check "passes the firmware through" has "stub 42-installer-test firmware=bios secureboot=0" "$TMP/bios/work/installer-tests/42-installer-test.log"
check "keeps only two logs" test "$(ls "$TMP/bios/work/installer-tests" | wc -l)" = 2

say "secure boot: all three run"
sandbox "$TMP/uefi"
run "$TMP/uefi" uefi && st=0 || st=$?
check "exits 0" test "$st" = 0
check "runs 45 too" has "PASS 45-secureboot-guard-test" "$TMP/uefi/out"
check "asks for enforcement" has "stub 45-secureboot-guard-test firmware=uefi secureboot=1" "$TMP/uefi/work/installer-tests/45-secureboot-guard-test.log"
check "keeps three logs" test "$(ls "$TMP/uefi/work/installer-tests" | wc -l)" = 3

say "a failing test is reported and the next one still runs"
sandbox "$TMP/fail"
printf '#!/usr/bin/env bash\necho "stub 44 fails"\nexit 1\n' >"$TMP/fail/build/44-installer-luks-test.sh"
run "$TMP/fail" uefi && st=0 || st=$?
check "exits 1" test "$st" = 1
check "names the failed test" has "FAIL 44-installer-luks-test" "$TMP/fail/out"
check "still runs the test after it" has "PASS 45-secureboot-guard-test" "$TMP/fail/out"
check "summarises the failure" has "failed: 44-installer-luks-test" "$TMP/fail/out"

if [ "$failed" != 0 ]; then
	warn "check-installer-tests: failures above"
	exit 1
fi
say "PASS: 46 runs, skips and reports as expected"
