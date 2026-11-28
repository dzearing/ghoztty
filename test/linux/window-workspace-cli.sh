#!/usr/bin/env bash
# window-workspace-cli.sh - T3653 acceptance for single-window mode's CLI on
# the GTK debug app (docs/reference/window-modes.md "CLI and scripting";
# Linux L11k6; Mac everyControllerFrontToBack / ScriptWindow.stableID; win32
# T3185).
#
# With `macos-window-mode = single`, the CLI sees no difference: every
# workspace is a window.
# - +list lists every workspace, the one on show FIRST, then the parked ones
#   most recently shown first (the host's order), and only the one on show is
#   `focused` - never the workspace whose own GtkWindow happens to be the
#   shared toplevel while another is on show in it;
# - a workspace's +list id is the same on show or parked, and a parked one's
#   title is its own (held) title;
# - --target names resolve to a parked workspace, and +set-state,
#   +set-banner, +split, +send-keys/+read, +stash/+restore, +close and
#   +close --force reach it WITHOUT putting it on show;
# - a verb with no target and no caller means the workspace on show;
# - --focus on a parked target puts it on show.
#
# Runs on the seat compositor (hl_start_seat, headless sway) with a keyboard
# held on the seat, so the shared toplevel is ACTIVE and `focused` can be
# answered at all: on Weston headless no window is ever active.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\window-workspace-cli.sh
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -Step 'NEGATIVE=1 bash test/linux/window-workspace-cli.sh'
#
# NEGATIVE=1 runs the same steps in `separate` mode, where nothing is parked:
# it must FAIL from C1 on.
#
# Oracles: `+list --json` (order, focused, id, title, panes, banner, state,
# stashed) against the debug-only `workspaces` seam (`active`, `order`,
# per-workspace `parked`). Output: one PASS/FAIL line per check, then
# 'WINDOW WORKSPACE CLI: ALL PASS' or 'WINDOW WORKSPACE CLI: <n> FAILURE(S)'.
# Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="WINDOW WORKSPACE CLI"
NEGATIVE=${NEGATIVE:-0}

log=/tmp/window-workspace-cli-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "C0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start_seat
hl_check "C0b a private headless sway (a seat) is up" $?
[ "${HL_COMPOSITOR:-}" = sway ] || hl_finish "$L"
swaymsg 'workspace_layout tabbed' > /dev/null 2>&1
app=$(hl_ghoztty) || hl_finish "$L"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

cfg_dir="$XDG_CONFIG_HOME/ghostty"
mkdir -p "$cfg_dir"
mode=single
[ "$NEGATIVE" = 1 ] && mode=separate
{
    echo 'window-width = 90'
    echo 'window-height = 24'
    echo 'quit-after-last-window-closed = false'
    echo 'confirm-close-surface = false'
    echo "macos-window-mode = $mode"
} > "$cfg_dir/config.ghostty"
export SHELL=/bin/sh

# ws <python expression over d (the seam's data), row (by window name)>
ws() {
    local expr="$1"; shift
    hl_ipc workspaces "$@" 2>&1 > "$XDG_RUNTIME_DIR/ws-last"
    python3 -I -c '
import json, sys
try:
    r = json.load(open(sys.argv[2]))
except Exception as e:
    print("unparsable:", e); sys.exit(1)
d = r.get("data") or {}
row = {o.get("window"): o for o in d.get("order") or []}
try:
    print(eval(sys.argv[1]))
except Exception as e:
    print("error:", e)
' "$expr" "$XDG_RUNTIME_DIR/ws-last"
}
wsis() { local want="$1"; shift; [ "$(ws "$@")" = "$want" ]; }
last() { cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null; }

# ls_ <python expression over W (the +list windows, in order), by (by
# target), panes(w) (every leaf of every tab of window w)>
ls_() {
    cli +list --json > "$XDG_RUNTIME_DIR/ls-last" 2>&1
    python3 -I -c '
import json, sys
try:
    W = json.load(open(sys.argv[2]))["data"]["windows"]
except Exception as e:
    print("unparsable:", e); sys.exit(1)
by = {(w.get("target") or ""): w for w in W}
def walk(n):
    if n["type"] == "split":
        yield from walk(n["left"]); yield from walk(n["right"])
    else:
        yield n["terminal"]
def panes(w):
    return [l for t in w["tabs"] for l in walk(t["splits"])]
try:
    print(eval(sys.argv[1]))
except Exception as e:
    print("error:", e)
' "$1" "$XDG_RUNTIME_DIR/ls-last"
}
lsis() { local want="$1"; shift; [ "$(ls_ "$@")" = "$want" ]; }
lslast() {
    python3 -I -c '
import json, sys
try:
    W = json.load(open(sys.argv[1]))["data"]["windows"]
    print([(w.get("target"), w.get("id"), w.get("focused"), w.get("title")) for w in W])
except Exception as e:
    print(open(sys.argv[1]).read()[:300])
' "$XDG_RUNTIME_DIR/ls-last"
}
# The first pane id of the window called <target>.
pane_of() { ls_ "panes(by['$1'])[0]['id']"; }
active() { ws 'd["active"]'; }
parked() { ws "(row.get('$1') or {}).get('parked')"; }

hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false
hl_wait_for 30 test -S "$(hl_socket)"
hl_check "C0c the app serves its socket" $?
swaymsg 'layout tabbed' > /dev/null 2>&1
hl_seat_keyboard
hl_wait_for 10 wsis True 'd["toplevel_mapped"] or d["mode"] == "separate"'
first=$(ws 'd["toplevel"]')
[ "$NEGATIVE" = 1 ] && first=$(ls_ 'W[0].get("target") or ""')
echo "first window: $first"

# two opens on show (--focus) and then first comes back on show; three is
# born parked (no --focus). first's own GtkWindow is the shared toplevel.
cli +new-window --target=two --title=two --focus > /dev/null 2>&1
hl_wait_for 10 wsis two 'd["active"]'
hl_ipc workspaces "--show=$(pane_of "$first")" > /dev/null 2>&1
hl_wait_for 10 wsis "$first" 'd["active"]'
cli +new-window --target=three --title=three > /dev/null 2>&1
hl_wait_for 10 wsis True '(row.get("three") or {}).get("parked")'
sleep 2   # sway's own focus of the shared toplevel settles

# ---- 1. +list: every workspace, the one on show first and focused ----------
lsis 3 'len(W)' && wsis "('$first', True, True)" 'd["active"], row["two"]["parked"], row["three"]["parked"]'
hl_check "C1 +list names all three workspaces; $first on show, two and three parked" $? "$(lslast) $(last)"
want_order=$(ws '[o["window"] for o in d["order"]]')
lsis "$want_order" '[w.get("target") for w in W]'
hl_check "C2 +list's order is the host's: on show first, then most recently shown ($want_order)" $? "$(lslast)"
hl_wait_for 5 lsis "['$first']" '[w.get("target") for w in W if w.get("focused")]'
hl_check "C3 only $first (on show, the toplevel active) is focused" $? "$(lslast)"
ids0=$(ls_ 'sorted((w.get("target"), w.get("id")) for w in W)')
lsis three 'by["three"]["title"]'
hl_check "C4 parked three's title is its own (three)" $? "$(lslast)"

# ---- 2. a switch: the new one first and focused, ids unchanged -------------
hl_ipc workspaces "--show=$(pane_of two)" > /dev/null 2>&1
hl_wait_for 10 wsis two 'd["active"]'
hl_wait_for 5 lsis "('two', ['two'])" 'W[0].get("target"), [w.get("target") for w in W if w.get("focused")]'
hl_check "C5 two on show: +list puts it first and only it is focused ($first's own GtkWindow, the toplevel, is not)" $? "$(lslast)"
lsis "$ids0" 'sorted((w.get("target"), w.get("id")) for w in W)'
hl_check "C6 every workspace's +list id is the same on show or parked" $? "before=$ids0 after=$(ls_ 'sorted((w.get("target"), w.get("id")) for w in W)')"
lsis True "by['two']['title'] == 'two' and by['$first']['title'] not in ('', 'two')"
hl_check "C7 parked $first keeps its own title, not the toplevel's (two)" $? "$(lslast)"

# ---- 3. a verb with no target means the workspace on show ------------------
n2=$(ls_ 'len(panes(by["two"]))')
out=$(cli +split --direction=right 2>&1); rc=$?
hl_wait_for 10 lsis $(( n2 + 1 )) 'len(panes(by["two"]))'
hl_check "C8 +split with no target and no caller lands in two, the workspace on show" $? "rc=$rc out=$out $(lslast)"

# ---- 4. every verb reaches parked three without putting it on show ---------
p3=$(pane_of three)
still() { wsis "('two', True)" 'd["active"], (row.get("three") or {}).get("parked")'; }
out=$(cli +set-banner --target=three 'parked banner' 2>&1); rc=$?
hl_wait_for 5 lsis 'parked banner' "panes(by['three'])[0].get('banner')"
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C9 +set-banner --target=three reaches it, and it stays parked" $? "rc=$rc out=$out $(last)"
out=$(cli +set-state --target=three --state=busy 2>&1); rc=$?
hl_wait_for 5 lsis busy "panes(by['three'])[0].get('state')"
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C10 +set-state --target=three reaches it, and it stays parked" $? "rc=$rc out=$out $(ls_ "panes(by['three'])[0].get('state')") $(last)"
out=$(cli +split --target=three --name=three-b --direction=down 2>&1); rc=$?
hl_wait_for 10 lsis 2 'len(panes(by["three"]))'
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C11 +split --target=three adds a pane to it, and it stays parked" $? "rc=$rc out=$out $(last)"
cli +send-keys --target="$p3" 'echo CLI_$((40+2))_PARKED' Enter > /dev/null 2>&1
read3() { cli +read --name="$p3" --lines=30 2>/dev/null | grep -q 'CLI_42_PARKED'; }
hl_wait_for 10 read3
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C12 +send-keys and +read reach parked three's pane, and it stays parked" $? "$(cli +read --name="$p3" --lines=5 2>&1 | tr '\n' '|' | head -c 200) $(last)"
out=$(cli +stash --target=three-b 2>&1); rc=$?
hl_wait_for 5 lsis True "next(p for p in panes(by['three']) if p.get('name') == 'three-b').get('stashed')"
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C13 +stash of a pane in parked three stashes it, and three stays parked" $? "rc=$rc out=$out $(last)"
out=$(cli +restore --target=three-b 2>&1); rc=$?
hl_wait_for 5 lsis False "bool(next(p for p in panes(by['three']) if p.get('name') == 'three-b').get('stashed'))"
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C14 +restore brings it back, and three stays parked" $? "rc=$rc out=$out stashed=$(ls_ "[p.get('stashed') for p in panes(by['three'])]") $(last)"
out=$(cli +close --target=three-b 2>&1); rc=$?
hl_wait_for 5 lsis 1 'len(panes(by["three"]))'
r=$?; still; s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C15 +close of a pane in parked three closes it, and three stays parked" $? "rc=$rc out=$out $(lslast) $(last)"

# ---- 5. +close / +close --force of a parked workspace close it in place ---
cli +new-window --target=four --title=four > /dev/null 2>&1
hl_wait_for 10 wsis True '(row.get("four") or {}).get("parked")'
out=$(cli +close --target=four 2>&1); rc=$?
hl_wait_for 5 lsis False '"four" in by'
r=$?; [ $r = 0 ] && wsis two 'd["active"]'
hl_check "C16 +close --target=four closes the parked workspace in place; two stays on show" $? "rc=$rc out=$out $(lslast) $(last)"
out=$(cli +close --force --target=three 2>&1); rc=$?
hl_wait_for 5 lsis False '"three" in by'
r=$?; [ $r = 0 ] && wsis two 'd["active"]'
hl_check "C17 +close --force --target=three closes it in place; two stays on show" $? "rc=$rc out=$out $(lslast) $(last)"

# ---- 6. --focus on a parked target puts it on show -------------------------
cli +new-window --target="$first" --focus > /dev/null 2>&1
hl_wait_for 10 wsis "$first" 'd["active"]'
r=$?
hl_wait_for 5 lsis "('$first', ['$first'])" 'W[0].get("target"), [w.get("target") for w in W if w.get("focused")]'
s=$?; [ $r = 0 ] && [ $s = 0 ]
hl_check "C18 +new-window --target=$first --focus puts parked $first on show, first and focused in +list" $? "$(lslast) $(last)"
kill -0 "$APP" 2>/dev/null
hl_check "C19 the app is still running" $? "$(tail -n 40 "$APP_LOG" | tr '\n' '|' | tail -c 3000)"

hl_finish "$L"
