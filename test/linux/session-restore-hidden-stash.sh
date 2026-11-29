#!/usr/bin/env bash
# session-restore-hidden-stash.sh - T3805 acceptance: a pane that was stashed
# in a tab that is NOT on show comes back from a crash relaunch stashed AND
# running. A GTK terminal starts when its GL area is first realized, a tab
# that is not selected never realizes its panes, and a stashed pane gets no
# card - so before T3805 the relaunch's stash waited out its 10 s clock and
# applied over a pane whose shell never ran and whose agent session was never
# re-attached, until the user restored it by hand. Now such a pane starts
# without a window (the T3786 undrawn start, SplitTree.PendingStash.tick),
# at the size of the tab on show.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\session-restore-hidden-stash.sh
#
# NEGATIVE=1 relaunches with GHOZTTY_DEBUG_NO_PARKED_START=1 (debug builds:
# the undrawn start refuses, the pre-T3805 behaviour), so HS7, HS8 and HS10
# must go red (pb still ends up stashed, by the 10 s give-up, so HS6 passes).
#
# Everything runs inside the private headless Weston (test/linux/lib/headless.sh),
# whose private XDG_CONFIG_HOME holds the agent's state dir and the manifest.
# The two-tab layout is written into the manifest while the app is down (GTK
# has no CLI verb that opens a tab), the way session-restore.sh section 3b
# writes a window size.
#
# Output: one PASS/FAIL line per check, then 'SESSION RESTORE HIDDEN STASH: ALL
# PASS' or '... <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="SESSION RESTORE HIDDEN STASH"

log=/tmp/session-restore-hidden-stash-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "HS1 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
app=$(hl_ghoztty) || hl_finish "$L"
manifest="$XDG_CONFIG_HOME/ghoztty/session-layout-debug.json"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }
serving() { cli +list > /dev/null 2>&1; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
export SHELL=/bin/sh

# list_q <python expr>: evaluate against +list's data, with `d` the data,
# `wa` window wa (None when absent) and `leaf(name)` the named pane.
list_q() {
    cli +list --json 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)["data"]
def walk(n):
    if n["type"] == "split":
        yield from walk(n["left"]); yield from walk(n["right"])
    else:
        yield n["terminal"]
wa = next((w for w in d["windows"] if w.get("target") == "wa"), None)
def leaf(name):
    for w in d["windows"]:
        for t in w["tabs"]:
            for l in walk(t["splits"]):
                if l.get("name") == name: return l
    return {}
def tab_of(name):
    for i, t in enumerate((wa or {}).get("tabs", [])):
        if any(l.get("name") == name for l in walk(t["splits"])): return i
    return None
def selected():
    return next((i for i, t in enumerate((wa or {}).get("tabs", [])) if t.get("selected")), None)
print(eval(sys.argv[1]))
' "$1" 2>/dev/null
}
manifest_q() {
    python3 -c '
import json, sys
try: m = json.load(open(sys.argv[1]))
except Exception: m = None
leaves = [n["leaf"] for w in (m or {}).get("windows", []) for t in w["tabs"] for n in t["nodes"] if "leaf" in n]
print(eval(sys.argv[2]))
' "$manifest" "$1" 2>/dev/null
}

# ---- 1. pa | (pb over pc) in window wa, pb stashed --------------------------
hl_launch APP "$app" --gtk-single-instance=false
hl_wait_for 30 serving
hl_check "HS2 the app serves its socket" $?
pA="$HL_RUNTIME/pA"; pB="$HL_RUNTIME/pB"; pC="$HL_RUNTIME/pC"
cli +new-window --target=wa --name=pa --command="echo ready-pa; echo \$\$ > $pA; exec sleep 100000" > /dev/null 2>&1
hl_wait_for 20 test -s "$pA"
cli +split --pane=pa --name=pb --direction=right --command="echo ready-pb; echo \$\$ > $pB; exec sleep 100000" > /dev/null 2>&1
cli +split --pane=pb --name=pc --direction=down --command="echo ready-pc; echo \$\$ > $pC; exec sleep 100000" > /dev/null 2>&1
hl_wait_for 20 sh -c "test -s $pB && test -s $pC"
hl_check "HS3 three named agent-hosted panes run in window wa" $? "pA=$(cat "$pA" 2>/dev/null) pB=$(cat "$pB" 2>/dev/null) pC=$(cat "$pC" 2>/dev/null)"
cli +stash --target=pb > /dev/null 2>&1
recorded() { [ "$(manifest_q '[(l.get("ipc_name"), l.get("stash_index"), bool(l.get("session_id"))) for l in leaves if l.get("ipc_name") == "pb"]')" = "[('pb', 0, True)]" ]; }
hl_wait_for 10 recorded
hl_check "HS4 the manifest records pb stashed (stash_index 0) with its session id" $? "$(manifest_q '[(l.get("ipc_name"), l.get("stash_index")) for l in leaves]')"
pidB=$(list_q 'leaf("pb").get("pid") or 0')
idB=$(list_q 'leaf("pb").get("id")')

# ---- 2. crash; the manifest gets pb's half as a second, unselected tab -----
kill -KILL "$APP" 2>/dev/null; wait "$APP" 2>/dev/null
python3 -c '
import json, sys
p = sys.argv[1]
m = json.load(open(p))
for win in m["windows"]:
    if win.get("ipc_name") != "wa": continue
    nodes = win["tabs"][0]["nodes"]
    def sub(i):  # the flat subtree rooted at nodes[i], re-indexed from 0
        out = []
        def go(j):
            n = dict(nodes[j]); k = len(out); out.append(n)
            if n.get("split"):
                s = dict(n["split"]); s["left"] = go(s["left"]); s["right"] = go(s["right"]); n["split"] = s
            return k
        go(i)
        return out
    root = nodes[0]["split"]
    def names(i):
        return [n["leaf"].get("ipc_name") for n in sub(i) if n.get("leaf")]
    left, right = root["left"], root["right"]
    pa_side, pb_side = (left, right) if "pa" in names(left) else (right, left)
    t0 = {k: v for k, v in win["tabs"][0].items() if k not in ("nodes", "pane_stack", "uuid")}
    win["tabs"] = [dict(t0, nodes=sub(pa_side), active=True), dict(t0, nodes=sub(pb_side), active=False)]
    win["active_tab"] = 0
json.dump(m, open(p, "w"))
' "$manifest"
two_tabs() { [ "$(manifest_q '[(len(w["tabs"]), w.get("active_tab")) for w in m["windows"] if w.get("ipc_name") == "wa"]')" = "[(2, 0)]" ]; }
two_tabs
hl_check "HS5 the manifest now holds wa as two tabs, the first on show, pb and pc in the second" $? "$(manifest_q '[(w.get("ipc_name"), len(w["tabs"]), w.get("active_tab")) for w in m["windows"]]')"

[ "${NEGATIVE:-0}" = 1 ] && export GHOZTTY_DEBUG_NO_PARKED_START=1
hl_launch APP2 "$app" --gtk-single-instance=false
hl_wait_for 30 serving
laid_out() { [ "$(list_q '(selected(), tab_of("pa"), tab_of("pb"))')" = "(0, 0, 1)" ]; }
hl_wait_for 15 laid_out
hl_check "HS5b the relaunch builds wa as two tabs, pa's on show and pb's behind it" $? "$(list_q '(selected(), tab_of("pa"), tab_of("pb"))')"

# ---- 3. the hidden tab's stashed pane is stashed AND running -----------------
pb_stashed() { [ "$(list_q 'bool(leaf("pb").get("stashed"))')" = True ]; }
hl_wait_for 15 pb_stashed
hl_check "HS6 pb comes back stashed" $? "$(list_q 'leaf("pb")')"
# Well inside the stash's 10 s give-up: a pane that waits it out never ran.
pb_back() { [ -n "$pidB" ] && [ "$pidB" != 0 ] && [ "$(list_q 'leaf("pb").get("pid") or 0')" = "$pidB" ]; }
hl_wait_for 6 pb_back
hl_check "HS7 pb is re-attached to the very process it ran before the crash (+list pid), while stashed in a tab not on show" $? "before=$pidB now=$(list_q 'leaf("pb").get("pid")') alive=$(alive "$(cat "$pB")" && echo yes || echo no)"
grep -q "parked start: pane=$idB started undrawn" "$APP2_LOG"
hl_check "HS8 the app logs starting pb without a window" $? "$(grep -m2 -E 'parked start|re-stashed|stash applied' "$APP2_LOG" | tr '\n' '|')"
read_pb() { cli +read --name=pb --lines=50 2>/dev/null | grep -q 'ready-pb'; }
hl_wait_for 10 read_pb
hl_check "HS9 pb's re-attached screen still shows what it printed before the crash" $? "$(cli +read --name=pb --lines=8 2>&1 | tr '\n' '|' | head -c 300)"
# The stash's own clock: give it its whole 10 s, then it must not have given up.
sleep 11
! grep -q 'session layout stash applied before every stashed pane started' "$APP2_LOG"
hl_check "HS10 the relaunch's stash never gave up waiting for a pane" $? "$(grep -m1 'stash applied' "$APP2_LOG")"
[ "$(manifest_q '[(l.get("stash_index"), bool(l.get("session_id"))) for l in leaves if l.get("ipc_name") == "pb"]')" = "[(0, True)]" ]
hl_check "HS11 the running app records pb stashed again, session id and all" $? "$(manifest_q '[l for l in leaves if l.get("ipc_name") == "pb"]')"
alive "$(cat "$pA")" && alive "$(cat "$pC")"
hl_check "HS12 pa and pc outlived the crash too" $?

grep -E 'panic|reached unreachable' "$APP_LOG" "$APP2_LOG" > /dev/null 2>&1
[ $? != 0 ]
hl_check "HS13 no app log carries a panic" $? "$(grep -h -m2 -E 'panic|unreachable' "$APP_LOG" "$APP2_LOG" 2>/dev/null | tr '\n' ' ')"

hl_finish "$L"
