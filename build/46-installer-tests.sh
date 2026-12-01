#!/usr/bin/env bash
# tomos :: 46-installer-tests.sh
#
# Runs the installer end to end under enforced Secure Boot in one step:
#   42  unencrypted install, boot and sign-in
#   44  LUKS2 + LVM install, unlock, boot and sign-in
#   45  the manual-encryption refusal on a real enforced machine
#
#   TOMOS_TEST_FIRMWARE=bios   run 42 and 44 on plain firmware instead; 45 needs
#                              UEFI, so it is skipped with a warning
#   TOMOS_TEST_MEM=4096        VM memory, passed through to each test
#
# Every test runs even if an earlier one fails, so one break does not hide the
# others; the exit status is non-zero if any of them failed. Logs are kept in
# work/installer-tests/<test>.log, and each test's own frames stay in its own
# work directory.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FIRMWARE="${TOMOS_TEST_FIRMWARE:-uefi}"
case "$FIRMWARE" in
uefi) SECUREBOOT=1 ;;
bios) SECUREBOOT=0 ;;
*)
	echo "TOMOS_TEST_FIRMWARE must be uefi or bios" >&2
	exit 2
	;;
esac
[ "$SECUREBOOT" = 1 ] && MODE="secure boot" || MODE="plain firmware"

LOGS="$WORK/installer-tests"
rm -rf "$LOGS"
mkdir -p "$LOGS"

tests=(42-installer-test 44-installer-luks-test)
if [ "$SECUREBOOT" = 1 ]; then
	tests+=(45-secureboot-guard-test)
else
	warn "45-secureboot-guard-test needs UEFI with Secure Boot: skipped"
fi

failed=()
for t in "${tests[@]}"; do
	say "$t under $FIRMWARE ($MODE)"
	if TOMOS_TEST_FIRMWARE="$FIRMWARE" TOMOS_TEST_SECUREBOOT="$SECUREBOOT" \
		"$HERE/build/$t.sh" >"$LOGS/$t.log" 2>&1; then
		say "PASS $t"
	else
		failed+=("$t")
		warn "FAIL $t — log: $LOGS/$t.log"
		tail -n 5 "$LOGS/$t.log" | sed 's/^/    /' >&2
	fi
done

if [ ${#failed[@]} -gt 0 ]; then
	warn "failed: ${failed[*]}"
	exit 1
fi
say "PASS: ${tests[*]} under $FIRMWARE ($MODE)"
