#!/usr/bin/env bash
# window-workspaces.sh - T3648 acceptance for single-window mode's foundation
# on the GTK debug app (docs/reference/window-modes.md "The rule" and "The
# hand-off"; Linux L11k1; win32 T3181/T3191/T3192): with
# `macos-window-mode = single` the person sees ONE toplevel. Every later
# window is a workspace of it that keeps its own Window; only its content
# moves into the toplevel on show and out (held, unmapped) when parked.
# T3652 (L11k5, "Closing"): closing the workspace on show hands the window to
# the one shown before it, a parked one closes in place, the toplevel's own
# workspace closing keeps its GtkWindow as the frame (one window, never a
# second), the frame's close button closes the workspace on show, the last
# close closes the window, and a close that asks puts a parked workspace on
# show first with its confirmation inside the shared window (K8d-K12c).
# T3790 (L11k5b): with undo on, a closed workspace waits out its undo - the
# shared window's own as the frame - and ctrl+shift+z brings it back ON SHOW
# with the same shell; redo closes it again, the expiry ends it, and the
# last workspace's close ends any still waiting (U1-U9c; NEGATIVE=1 runs
# that section with undo off and must fail).
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\window-workspaces.sh
#
# The oracle is the debug-only `workspaces` seam (IpcHandlers.workspacesSeam):
# which workspace's content root IS the toplevel's content, who is on show,
# who is parked/held/seen, whose own GtkWindow is mapped, and whether every
# pane resolves to its own workspace through the owner-of lookup.
# The last launch (K9) is the negative control: the same steps with the key
# unset must make no workspaces and map the second window itself.
# Output: one PASS/FAIL line per check, then 'WINDOW WORKSPACES: ALL PASS' or
# 'WINDOW WORKSPACES: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="WINDOW WORKSPACES"

log=/tmp/window-workspaces-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "K0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "K0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }

cfg_dir="$XDG_CONFIG_HOME/ghostty"
mkdir -p "$cfg_dir"
cfg="$cfg_dir/config.ghostty"
write_cfg() {
    {
        echo 'window-width = 90'
        echo 'window-height = 24'
        echo 'quit-after-last-window-closed = false'
        echo 'confirm-close-surface = false'
        [ -n "$1" ] && echo "macos-window-mode = $1"
    } > "$cfg"
}
export SHELL=/bin/sh

# ws <python expression over d (the seam's data)> [seam args...]: prints it.
WS_LAST=""
ws() {
    local expr="$1"; shift
    WS_LAST=$(hl_ipc workspaces "$@" 2>&1)
    printf '%s' "$WS_LAST" > "$XDG_RUNTIME_DIR/ws-last"
    printf '%s' "$WS_LAST" | python3 -I -c '
import json, sys
try:
    r = json.load(sys.stdin)
except Exception as e:
    print("unparsable:", e); sys.exit(1)
d = r.get("data") or {}
row = {o.get("window"): o for o in d.get("order") or []}
print(eval(sys.argv[1]))
' "$expr"
}
# wsis <expected> <expr> [seam args...]: exit 0 when the expression prints it.
wsis() { local want="$1"; shift; [ "$(ws "$@")" = "$want" ]; }
stop_app() {
    kill -TERM "$1" 2>/dev/null
    hl_wait_for 5 sh -c "! kill -0 $1 2>/dev/null" || kill -KILL "$1" 2>/dev/null
    hl_wait_for 10 sh -c "! kill -0 $1 2>/dev/null"
}

# ---- 1. the first window loads the shared toplevel -------------------------
write_cfg single
hl_launch APP "$app" --gtk-single-instance=false
hl_wait_for 30 test -S "$(hl_socket)"
hl_check "K0c the app serves its socket" $?
hl_wait_for 10 wsis True 'd["toplevel_mapped"]'
first=$(ws 'd["toplevel"]')
wsis "('single', 1, True)" 'd["mode"], len(d["order"]), d["toplevel"] == d["active"] == d["content"]'
hl_check "K1 the first window loads the toplevel: one workspace, on show, its content in it ($first)" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
grep -q "workspace: window=.* loads the shared window" "$APP_LOG"
hl_check "K1b ...and logs it" $? "$(grep 'workspace:' "$APP_LOG" | head -3)"

# ---- 2. a programmatic open stays parked, out of every window --------------
o=$(cli +new-window --target=two 2>&1); rc=$?
hl_check "K2a +new-window --target=two succeeds" $rc "$o"
hl_wait_for 10 wsis 2 'len(d["order"])'
wsis "('$first', '$first', True, True, False, False)" \
    'd["active"], d["content"], row["two"]["parked"], row["two"]["held"], row["two"]["seen"], row["two"]["mapped"]'
hl_check "K2 two opens parked: held out of every window, unseen, its own window never mapped; $first keeps the toplevel" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
wsis "('$first', 'two')" 'tuple(o["window"] for o in d["order"])'
hl_check "K2b the order is on show first, then the parked one" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
wsis True 'all(o["owner_ok"] for o in d["order"]) and row["two"]["panes"] == 1'
hl_check "K2c every pane resolves to its own workspace, parked included (owner-of)" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# ---- 3. the hand-off: no new window, the content moves ---------------------
wsis True 'd["shown"]' --show=two
hl_check "K3a --show=two is accepted" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
wsis "('$first', 'two', 'two', True, False, True, True, True, False)" \
    'd["toplevel"], d["active"], d["content"], d["toplevel_mapped"], row["two"]["parked"], row["two"]["seen"], row["'$first'"]["parked"], row["'$first'"]["held"], row["'$first'"]["seen"]'
hl_check "K3 two is on show IN $first's toplevel; $first is parked, held and unseen" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
wsis "False" 'row["two"]["mapped"]'
hl_check "K3b two's own GtkWindow is still never mapped (one window)" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
grep -q "workspace: show window=two (from " "$APP_LOG"
hl_check "K3c the hand-off is logged" $? "$(grep 'workspace:' "$APP_LOG" | tail -3)"
wsis True 'all(o["owner_ok"] for o in d["order"])'
hl_check "K3d after the hand-off every pane still resolves to its own workspace" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# Its terminal runs inside the borrowed toplevel: keys reach its shell.
mark="$XDG_RUNTIME_DIR/two-ran"
for _ in $(seq 1 20); do
    K4_OUT=$(cli +send-keys --target=two "touch $mark
" 2>&1)
    sleep 0.5
    test -e "$mark" && break
done
test -e "$mark"
hl_check "K4 two's shell runs and takes keys while on show in the shared toplevel" $? "$K4_OUT"

# ---- 4. a split addressed to the parked workspace lands in it --------------
o=$(cli +split --target="$first" --direction=right 2>&1); rc=$?
hl_check "K5a +split into the parked $first succeeds" $rc "$o"
hl_wait_for 10 wsis 2 'row["'$first'"]["panes"]'
wsis "(2, 1, 'two', True)" 'row["'$first'"]["panes"], row["two"]["panes"], d["content"], all(o["owner_ok"] for o in d["order"])'
hl_check "K5 the split lands in $first (parked), not in two which is on show" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# ---- 5. switching back -----------------------------------------------------
wsis "('$first', '$first', True, True, True)" 'd["active"], d["content"], row["two"]["parked"], row["two"]["held"], row["'$first'"]["seen"]' --show="$first"
hl_check "K6 showing $first again puts its content back in its own toplevel and parks two" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# ---- 6. closes keep every workspace whole (the experience is T3652) --------
o=$(cli +close --target=two --force 2>&1); rc=$?
hl_check "K7a +close --force on the parked two succeeds" $rc "$o"
hl_wait_for 10 wsis 1 'len(d["order"])' && wsis "('$first', '$first')" 'd["active"], d["content"]'
hl_check "K7 a parked workspace closes in place; $first is untouched" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
alive "$APP"; hl_check "K7b the app is alive" $?

o=$(cli +new-window --target=three --focus 2>&1); rc=$?
hl_check "K8a +new-window --target=three --focus succeeds" $rc "$o"
hl_wait_for 10 wsis "('three', 'three')" 'd["active"], d["content"]'
hl_check "K8 a --focus open goes on show in the toplevel at once" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(cli +close --target=three --force 2>&1); rc=$?
hl_wait_for 10 wsis "(1, '$first', '$first', True)" 'len(d["order"]), d["active"], d["content"], d["toplevel_mapped"]'
hl_check "K8b closing the workspace on show hands the toplevel back with $first's content" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
alive "$APP"; hl_check "K8c the app is alive" $?

o=$(cli +new-window --target=four --focus 2>&1)
hl_wait_for 10 wsis "four" 'd["content"]'
# $first holds two panes (K5): close them by its name until it is gone.
for _ in 1 2 3; do
    wsis True "'$first' in row" || break
    cli +close --target="$first" --force >/dev/null 2>&1
    sleep 0.5
done
hl_wait_for 10 wsis "(1, None, True, 'four', 'four', True, False, 1, 2)" 'len(d["order"]), d["toplevel"], d["toplevel_frame"], d["active"], d["content"], d["toplevel_mapped"], row["four"]["mapped"], d["mapped_windows"], d["gtk_windows"]'
hl_check "K8d T3652: the toplevel's own workspace closing keeps its window as the frame, four on show in it - one window mapped, four's own never" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
alive "$APP"; hl_check "K8e the app is alive" $?
o=$(cli +list 2>&1)
! printf '%s' "$o" | grep -q "$first"
hl_check "K8f the frame is no window +list shows ($first is gone from it)" $? "$o"

# ---- 6b. T3652: the frame's close button, the hand-off order, the last ----
cli +new-window --target=five >/dev/null 2>&1
cli +new-window --target=six --focus >/dev/null 2>&1
hl_wait_for 10 wsis "('six', 'six', 3)" 'd["active"], d["content"], len(d["order"])'
hl_check "K10a six on show, four and five behind it" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
wsis "('six', 'four', 'five')" 'tuple(o["window"] for o in d["order"])'
hl_check "K10b the order is six, then four (shown before it), then five (never shown)" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(hl_ipc close-dialog --target=six --op=frame 2>&1)
hl_wait_for 10 wsis "(2, 'four', 'four', True, True, 1)" 'len(d["order"]), d["active"], d["content"], row["five"]["parked"], d["toplevel_frame"], d["mapped_windows"]'
hl_check "K10 the shared window's close button closes the workspace on show (six) and hands the window to four, shown before it; five stays parked" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
grep -q "workspace: close window=six hands the shared window to four" "$APP_LOG"
hl_check "K10c the close hand-off is logged" $? "$(grep 'workspace:' "$APP_LOG" | tail -4)"
wsis "True" 'd["desk"] is not None'
hl_check "K10d the frame still draws a desk (the workspace on show's)" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

o=$(cli +close --target=five --force 2>&1)
hl_wait_for 10 wsis "(1, 'four', 'four', 1)" 'len(d["order"]), d["active"], d["content"], d["mapped_windows"]'
hl_check "K11a the parked five closes in place, four untouched in the frame" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(hl_ipc close-dialog --target=four --op=frame 2>&1)
hl_wait_for 10 wsis "(0, None, 0)" 'len(d["order"]), d["toplevel"], d["gtk_windows"]'
hl_check "K11 the last workspace's close (the frame's close button) closes the window: no workspace, no GtkWindow left" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
grep -q "workspace: the last workspace closed; the shared window closes" "$APP_LOG"
hl_check "K11b ...and logs it" $? "$(grep 'workspace:' "$APP_LOG" | tail -3)"
alive "$APP"; hl_check "K11c the app is alive (quit-after-last-window-closed = false)" $?

grep -E 'workspace:|close request|closing|close' "$APP_LOG" | tail -30
stop_app "$APP"

# ---- 6c. T3652: a close that asks puts a parked workspace on show first ----
{
    echo 'window-width = 90'
    echo 'window-height = 24'
    echo 'quit-after-last-window-closed = false'
    echo 'confirm-close-surface = true'
    echo 'macos-window-mode = single'
} > "$cfg"
rm -f "$(hl_socket)"
hl_launch APP3 "$app" --gtk-single-instance=false
hl_wait_for 30 test -S "$(hl_socket)"
hl_wait_for 10 wsis True 'd["toplevel_mapped"]'
first3=$(ws 'd["toplevel"]')
# A terminal made while parked starts on first show (T3786), so asker runs
# its busy command on show and is then parked behind $first3.
cli +new-window --target=asker --focus >/dev/null 2>&1
hl_wait_for 10 wsis "('asker', True)" 'd["active"], row["asker"]["grids"][0]["grid"] is not None'
cli +send-keys --target=asker "sleep 600
" >/dev/null 2>&1
sleep 1
hl_wait_for 10 wsis "('$first3', True)" 'd["active"], row["asker"]["parked"]' --show="$first3"
hl_check "K12pre asker runs sleep 600 and is parked behind $first3" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(hl_ipc close-dialog --target=asker --op=window 2>&1)
hl_wait_for 10 wsis "('asker', 'asker')" 'd["active"], d["content"]'
hl_check "K12a closing the parked, busy asker puts it on show first" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(hl_ipc close-dialog --target=asker 2>&1)
printf '%s' "$o" | grep -q '"open":true' && printf '%s' "$o" | grep -q '"scope":"window"'
hl_check "K12 ...with its Close Window? confirmation up inside the shared window" $? "$o"
hl_ipc close-dialog --target=asker --answer=cancel >/dev/null 2>&1
sleep 0.5
wsis "(2, 'asker')" 'len(d["order"]), d["active"]'
hl_check "K12b Cancel keeps it, on show" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
hl_ipc close-dialog --target=asker --op=window >/dev/null 2>&1
sleep 0.5
o=$(hl_ipc close-dialog --target=asker --answer=close 2>&1)
hl_wait_for 10 wsis "(1, '$first3', '$first3', 1)" 'len(d["order"]), d["active"], d["content"], d["mapped_windows"]'
hl_check "K12c Close closes it and hands the window back to $first3" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
stop_app "$APP3"
# T3790: asker waited out its undo when the quit came; it must end whole.
! grep -q "still alive after the run loop ended" "$APP3_LOG"
hl_check "K12d the quit leaves no pane alive" $? "$(grep -A2 'still alive' "$APP3_LOG" | head -4)"

# ---- 6d. T3790: undo of a workspace close brings it back on show ----------
# NEGATIVE=1 runs this section with undo-timeout = 0 (undo off): U1-U9 must
# then fail.
undo_s=12
[ "${NEGATIVE:-0}" = 1 ] && { undo_s=0; echo "  NEGATIVE CONTROL: undo-timeout=0 - U checks MUST fail"; }
{
    echo 'window-width = 90'
    echo 'window-height = 24'
    echo 'quit-after-last-window-closed = false'
    echo 'confirm-close-surface = false'
    echo "undo-timeout = ${undo_s}s"
    echo 'macos-window-mode = single'
} > "$cfg"
rm -f "$(hl_socket)"
hl_launch APP4 "$app" --gtk-single-instance=false
hl_wait_for 30 test -S "$(hl_socket)"
hl_wait_for 10 wsis True 'd["toplevel_mapped"]'
first4=$(ws 'd["toplevel"]')
# pid_of <window>: the shell pid of the window's first pane, from +list.
pid_of() {
    cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
def leaves(n):
    if n["type"] == "split":
        yield from leaves(n["left"]); yield from leaves(n["right"])
    else:
        yield n["terminal"]
for w in d["windows"]:
    if (w.get("target") or "") == sys.argv[1]:
        for t in w["tabs"]:
            for l in leaves(t["splits"]):
                print(l.get("pid") or ""); sys.exit(0)
' "$1" 2>/dev/null
}
listed() { cli +list --json 2>/dev/null | grep -q "\"target\":\"$1\""; }
press() { hl_ipc press-key "--target=$1" "--key=$2" >/dev/null 2>&1; }

cli +new-window --target=u1 --focus >/dev/null 2>&1
hl_wait_for 10 wsis "('u1', True)" 'd["active"], row["u1"]["grids"][0]["grid"] is not None'
has_pid() { [ -n "$(pid_of "$1")" ]; }
hl_wait_for 10 has_pid u1 && hl_wait_for 10 has_pid "$first4"
pid_u1=$(pid_of u1); pid_f4=$(pid_of "$first4")
echo "  first4=$first4 pid_f4=$pid_f4 pid_u1=$pid_u1"

# U1: u1 is on show; the shared window's close button closes it.
o=$(hl_ipc close-dialog --target=u1 --op=frame 2>&1)
hl_wait_for 10 wsis "(1, '$first4', '$first4', 1)" 'len(d["order"]), d["active"], d["content"], d["closed_for_undo"]'
hl_check "U1 closing the workspace on show hands the window back to $first4 and u1 waits out its undo" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
! listed u1 && alive "$pid_u1" && wsis "(1, 1)" 'd["mapped_windows"], d["gtk_windows"]'
hl_check "U1b while it waits u1 is in no list, its shell runs, and one window is all there is" $? "pid_u1=$pid_u1 / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# U2: undo in the workspace on show brings u1 back ON SHOW, the same shell.
press "$first4" ctrl+shift+z
hl_wait_for 10 wsis "(2, 'u1', 'u1', 0, 1)" 'len(d["order"]), d["active"], d["content"], d["closed_for_undo"], d["mapped_windows"]'
hl_check "U2 ctrl+shift+z brings u1 back on show in the shared window" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
[ "$(pid_of u1)" = "$pid_u1" ] && wsis "(True, False, True)" 'row["u1"]["owner_ok"], row["u1"]["mapped"], row["'"$first4"'"]["parked"]'
hl_check "U2b ...with the same shell ($pid_u1), its own window never mapped, $first4 parked behind it" $? "now=$(pid_of u1) / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
grep -q "undo: closed workspace restored on show" "$APP4_LOG" && grep -q "workspace: undo puts window=u1 back on show" "$APP4_LOG"
hl_check "U2c ...and logs it" $? "$(grep -E 'undo|workspace:' "$APP4_LOG" | tail -5)"

# U3: redo closes it again; U4: undo once more.
press u1 ctrl+shift+y
hl_wait_for 10 wsis "(1, '$first4', 1)" 'len(d["order"]), d["active"], d["closed_for_undo"]'
hl_check "U3 ctrl+shift+y closes u1 again, waiting" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
press "$first4" ctrl+shift+z
hl_wait_for 10 wsis "(2, 'u1', 0)" 'len(d["order"]), d["active"], d["closed_for_undo"]'
hl_check "U4 undo after redo brings it back on show again" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# U5: the shared window's OWN workspace closing waits as the frame.
wsis True 'd["shown"]' --show="$first4" >/dev/null
hl_wait_for 10 wsis "'$first4'" 'd["active"]'
o=$(hl_ipc close-dialog --target="$first4" --op=frame 2>&1)
hl_wait_for 10 wsis "(1, 'u1', 'u1', True, 1, 1)" 'len(d["order"]), d["active"], d["content"], d["toplevel_frame"], d["closed_for_undo"], d["mapped_windows"]'
hl_check "U5 the shared window's own workspace ($first4) closing keeps its window as the frame, u1 on show in it, $first4 waiting" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
! listed "$first4" && alive "$pid_f4"
hl_check "U5b while it waits $first4 is in no list and its shell runs" $? "pid_f4=$pid_f4 / $(cli +list 2>&1)"

# U6: undo brings the toplevel's own workspace back: the frame is its window again.
press u1 ctrl+shift+z
hl_wait_for 10 wsis "(2, '$first4', '$first4', '$first4', False, 0)" 'len(d["order"]), d["toplevel"], d["active"], d["content"], d["toplevel_frame"], d["closed_for_undo"]'
hl_check "U6 undo puts $first4 back on show in its own window, no longer a frame" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
listed "$first4" && [ "$(pid_of "$first4")" = "$pid_f4" ]
hl_check "U6b ...listed again, with the same shell ($pid_f4)" $? "now=$(pid_of "$first4")"

# U7: the expiry of a closed toplevel workspace ends its shell; the frame stays.
o=$(hl_ipc close-dialog --target="$first4" --op=frame 2>&1)
hl_wait_for 10 wsis "(True, 1)" 'd["toplevel_frame"], d["closed_for_undo"]'
hl_wait_for $((undo_s + 10)) sh -c "! kill -0 $pid_f4 2>/dev/null"
hl_check "U7 when the undo runs out, $first4's shell ends" $? "pid_f4=$pid_f4"
wsis "(1, 'u1', 'u1', True, 0, 1)" 'len(d["order"]), d["active"], d["content"], d["toplevel_frame"], d["closed_for_undo"], d["mapped_windows"]'
hl_check "U7b ...and the frame stays, u1 on show in it" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
press u1 ctrl+shift+z
sleep 0.5
wsis "(1, 'u1')" 'len(d["order"]), d["active"]'
hl_check "U7c nothing is left to undo" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"

# U8: a PARKED workspace closes for undo in place; the last close ends it.
cli +new-window --target=u2 >/dev/null 2>&1
hl_wait_for 10 wsis 2 'len(d["order"])'
hl_wait_for 10 has_pid u2
pid_u2=$(pid_of u2)
o=$(cli +close --target=u2 2>&1)
hl_wait_for 10 wsis "(1, 'u1', 1)" 'len(d["order"]), d["active"], d["closed_for_undo"]'
alive "$pid_u2"
hl_check "U8 the parked u2 closes in place and waits, shell running ($pid_u2)" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
o=$(hl_ipc close-dialog --target=u1 --op=frame 2>&1)
hl_wait_for 10 wsis "(0, None, 0, 0)" 'len(d["order"]), d["toplevel"], d["gtk_windows"], d["closed_for_undo"]'
hl_check "U9 the last workspace's close closes the window and ends the one still waiting" $? "$o / $(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
hl_wait_for 5 sh -c "! kill -0 $pid_u2 2>/dev/null"
hl_check "U9b ...its shell ends with it" $? "pid_u2=$pid_u2"
alive "$APP4"; hl_check "U9c the app is alive" $?
grep -E 'workspace:|undo' "$APP4_LOG" | tail -30
stop_app "$APP4"
! grep -q "still alive after the run loop ended" "$APP4_LOG"
hl_check "U10 the quit leaves no pane alive (every closed workspace went whole)" $? "$(grep -A2 'still alive' "$APP4_LOG" | head -4)"

# ---- 7. negative control: separate mode makes no workspaces ----------------
write_cfg ''
rm -f "$(hl_socket)"
hl_launch APP2 "$app" --gtk-single-instance=false
hl_wait_for 30 test -S "$(hl_socket)"
cli +new-window --target=two >/dev/null 2>&1
sleep 1
wsis "('separate', 0, None)" 'd["mode"], len(d["order"]), d["toplevel"]'
hl_check "K9 the same app with the key unset makes no workspaces" $? "$(cat "$XDG_RUNTIME_DIR/ws-last" 2>/dev/null)"
stop_app "$APP2"

hl_finish "$L"
