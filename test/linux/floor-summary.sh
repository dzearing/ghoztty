#!/usr/bin/env bash
# floor-summary.sh - acceptance for scripts/linux/floor-summary.sh (T3830).
#
# Pure text, no WSL needed: it runs in WSL through
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\floor-summary.sh
# and in Git Bash on the Windows box as plain `bash test/linux/floor-summary.sh`.
#
# The fixture test/linux/fixtures/zig-test-runner-failed.txt is REAL zig 0.15.2
# build-runner output (paths shortened): a binary whose FIRST test fails and
# whose second leaks, with two passing tests after them, so the runner's
# 'while executing test' prefix names 't.test.last passing test'. One line was
# added by hand: "error: 't.test.quiet test' failed", the no-text form of
# Run.zig:1631, which a test that prints nothing produces.
#
# The negative control replays the OLD summary (grep -m12 'error: ') against
# the same log and checks it names no failing test but does show the
# last-started one - the T3696 misreading this task exists to end.
#
# Prints one ALL PASS / N FAILURE(S) line; exit 0 only on ALL PASS.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
. "$root/scripts/linux/floor-summary.sh"
fx="$root/test/linux/fixtures/zig-test-runner-failed.txt"
pass=0; fail=0
check() { # name, condition-exit-status, detail
    if [ "$2" = 0 ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1${3:+ - $3}"; fail=$((fail+1)); fi
}
has() { printf '%s\n' "$1" | grep -q -- "$2"; }

[ -r "$fx" ]; check 'the real zig fixture is present' $? "$fx"

ft=$(floor_failed_tests "$fx")
first=$(printf '%s\n' "$ft" | head -1)
[ "$first" = "FAILED TEST: t.test.early failing test (failed)" ]
check 'the FIRST FAILED TEST line is the early failing test, in log order' $? "$first"
has "$ft" "^FAILED TEST: t.test.leaky test (leaked)$"; check 'a leaked test is named with its label' $? "$ft"
has "$ft" "^FAILED TEST: t.test.quiet test (failed)$"; check 'the no-text failed form is named too' $? "$ft"
! has "$ft" "last passing test"; check 'the last-started test is NOT reported as failed' $? "$ft"
[ "$(printf '%s\n' "$ft" | wc -l)" -eq 3 ]; check 'exactly three tests are blamed' $? "$ft"

capped=$(floor_failed_tests "$fx" 1)
has "$capped" "^\.\.\. 2 more failed test(s) in that log$"; check 'a cap names how many it dropped' $? "$capped"

el=$(floor_error_lines "$fx")
has "$el" "while executing test 't.test.last passing test'.*names the LAST test the runner started"
check 'the prefix line is kept and labelled as the last test started' $? "$el"
has "$el" "^error: 't.test.early failing test' failed: note from the early test$"
check 'other error lines come through unchanged' $? "$el"

sum=$(floor_red_summary "$fx")
[ "$(printf '%s\n' "$sum" | head -1)" = "    FAILED TEST: t.test.early failing test (failed)" ]
check 'the red summary LEADS with the failing test' $? "$(printf '%s\n' "$sum" | head -2)"

# A compile-error log has no per-test verdicts: no FAILED TEST line, errors as before.
tmp=$(mktemp)
printf '%s\n' "src/x.zig:3:5: error: use of undeclared identifier 'y'" "error: the following command failed with 1 compilation errors:" > "$tmp"
cs=$(floor_red_summary "$tmp")
! has "$cs" "FAILED TEST"; check 'a compile-error log invents no failing test' $? "$cs"
has "$cs" "^    src/x.zig:3:5: error: use of undeclared identifier 'y'$"; check 'and its errors print as before' $? "$cs"
# A name that contains an apostrophe and a text that repeats the label.
printf '%s\n' "error: 'a.test.don't stop' failed: saw 'x' failed: twice" > "$tmp"
ap=$(floor_failed_tests "$tmp")
[ "$ap" = "FAILED TEST: a.test.don't stop (failed)" ]; check 'the name ends at the first label, not the last' $? "$ap"
rm -f "$tmp"

# Negative control: the pre-T3830 summary on the same log.
old=$(grep -m12 -E '(^|: )error: ' "$fx")
! has "$old" "FAILED TEST"; check 'control: the old summary has no FAILED TEST line' $? ""
has "$old" "while executing test 't.test.last passing test'" && ! has "$old" "names the LAST test"
check 'control: the old summary shows the last-started test unlabelled' $? "$old"

# The wiring: floor.sh sources the helper and calls it on a red lane.
grep -q 'floor-summary.sh' "$root/scripts/linux/floor.sh"; check 'floor.sh sources floor-summary.sh' $? ""
grep -q 'floor_red_summary "\$log"' "$root/scripts/linux/floor.sh"; check 'floor.sh prints floor_red_summary on a red lane' $? ""
# Windows twin keeps the same label text, so the two floors read alike.
lbl=$(grep -o "\[T3830: names the LAST[^]]*\]" "$root/scripts/lib/LaneVerdict.ps1" | head -1)
[ "$lbl" = "$FLOOR_LAST_STARTED_LABEL" ]; check 'the label matches LaneVerdict.ps1 word for word' $? "$lbl"

echo
if [ $fail = 0 ]; then echo "FLOOR-SUMMARY: ALL PASS ($pass checks)"; exit 0; fi
echo "FLOOR-SUMMARY: $fail FAILURE(S) ($pass passed)"; exit 1
