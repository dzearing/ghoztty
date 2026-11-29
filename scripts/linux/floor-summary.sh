#!/usr/bin/env bash
# floor-summary.sh - the red-lane summary scripts/linux/floor.sh prints (T3830).
# Sourced, never run. Pure text in, text out, so test/linux/floor-summary.sh
# can hold it against a real zig log without WSL (it runs in Git Bash too).
#
# Why it exists: zig 0.15.2's build runner names a failing test correctly in
# ONE place, the per-test line it writes when that test's result arrives
# (lib/std/Build/Step/Run.zig:1615-1631):
#
#   error: '<test>' failed: <text>      (or leaked / logged errors, text optional)
#
# The 'while executing test <X>' prefix it adds to its final verdict
# (Run.zig:1370) is built from next_index - 1, the last test it HANDED OUT, so
# in a binary that carries on after a failure it names whatever ran last.
# T3696 lost its diagnosis to that: the old summary was `grep -m12 'error: '`,
# and the reader took the prefix line's spawnChannel test for the failure while
# the keepalive test had failed. Windows' twin is Get-LaneFailedTests in
# scripts/lib/LaneVerdict.ps1.

# The label hung on the prefix line. Kept word for word with LaneVerdict.ps1.
FLOOR_LAST_STARTED_LABEL='[T3830: names the LAST test the runner started, not necessarily the failing one - see FAILED TEST]'

# floor_failed_tests LOG [MAX]
# One 'FAILED TEST: <name> (<label>)' line per test the runner blamed, in log
# order, at most MAX (default 6) plus a '... N more' line. Prints nothing when
# the log has none (a compile error, a crash with no per-test verdict).
# awk with index() rather than a regex: the name ends at the FIRST "' failed",
# "' leaked" or "' logged errors", which ERE's greedy .+ cannot say.
floor_failed_tests() {
    local log=$1 max=${2:-6}
    [ -r "$log" ] || return 0
    awk -v max="$max" '
        index($0, "error: '\''") == 1 {
            rest = substr($0, 9); best = 0; lab = ""
            n = split("failed|leaked|logged errors", labels, "|")
            for (i = 1; i <= n; i++) {
                p = index(rest, "'\'' " labels[i])
                if (p == 0) continue
                after = substr(rest, p + 2 + length(labels[i]), 1)
                if (after != ":" && after != "" && after != " ") continue
                if (best == 0 || p < best) { best = p; lab = labels[i] }
            }
            if (best > 1) {
                count++
                if (count <= max) print "FAILED TEST: " substr(rest, 1, best - 1) " (" lab ")"
            }
        }
        END { if (count > max) print "... " (count - max) " more failed test(s) in that log" }
    ' "$log"
}

# floor_error_lines LOG [MAX]
# The first MAX (default 12) 'error: ' lines, the prefix line labelled.
floor_error_lines() {
    local log=$1 max=${2:-12}
    [ -r "$log" ] || return 0
    grep -m"$max" -E '(^|: )error: ' "$log" |
        awk -v label="$FLOOR_LAST_STARTED_LABEL" '
            { if (index($0, "error: while executing test '\''") > 0) print $0 " " label; else print }'
}

# floor_red_summary LOG
# What floor.sh prints under a red lane, indented: the blamed tests first, then
# the labelled error lines, or the log tail when there are no error lines.
floor_red_summary() {
    local log=$1
    floor_failed_tests "$log" | sed 's/^/    /'
    if grep -qE '(^|: )error: ' "$log" 2>/dev/null; then
        floor_error_lines "$log" | sed 's/^/    /'
    else
        tail -8 "$log" 2>/dev/null | sed 's/^/    /'
    fi
}
