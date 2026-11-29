#!/usr/bin/env bash
# cli-sidebar-remote-add.sh - T3827 acceptance: New Window from a REMOTE GTK
# window opens on that window's machine, from every place it can be asked for
# (docs/reference/pane-sidebar.md "Adding from the sidebar"; Mac
# `newWindowFromSidebar` -> `newWindowInheritingRemote`, win32
# `App.newWindowFrom`'s T68 arm):
#
#   K  Ctrl+Shift+N in a remote window
#   A  the pane sidebar's panel-header +
#   P  a project header's + (the new window is titled into the group)
#   R  the rail's + in all windows
#
# Each opens a second window whose pane is the remote agent's child, not the
# app's. A + from a LOCAL window stays local (L). And when the remote machine
# stops answering, the + opens NO window - never a local stand-in the user
# would take for the remote one - and says why in the app log (X).
#
# Run it ONLY through the wrapper:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-remote-add.sh
#
# Everything runs inside the private headless Weston (test/linux/lib/headless.sh),
# so no window ever reaches WSLg or the user's desktop.
#
# NEGATIVE=1 opens "rem" as a LOCAL window, which must FAIL K2 (and the other
# remote checks).
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR REMOTE ADD: ALL PASS'
# or 'CLI SIDEBAR REMOTE ADD: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR REMOTE ADD"

log=/tmp/cli-sidebar-remote-add-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "S1 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "S2 a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
agent_bin="$(dirname "$app")/ghoztty-agent"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
listening() { python3 -c 'import socket,sys; s=socket.create_connection(("127.0.0.1",int(sys.argv[1])),1)' "$1" 2>/dev/null; }
is_ancestor() { # is_ancestor <ancestor> <pid>: 0 when <ancestor> is <pid> or above it.
    local want=$1 p=$2
    while [ -n "$p" ] && [ "$p" != 0 ] && [ "$p" != 1 ]; do
        [ "$p" = "$want" ] && return 0
        p=$(awk '/^PPid:/ { print $2 }' "/proc/$p/status" 2>/dev/null)
    done
    return 1
}

port=$(free_port)
hl_launch RAGENT "$agent_bin" --listen "127.0.0.1:$port" --headless
hl_wait_for 20 listening "$port"
hl_check "S3 a ghoztty-agent listens on 127.0.0.1:$port" $? "$(tail -5 "$RAGENT_LOG" 2>/dev/null | tr '\n' ' ')"

fixture="$HL_RUNTIME/sidebar-remote-add-fixture"
mkdir -p "$fixture"
export SHELL=/bin/sh
export HOME="$fixture"
export GHOSTTY_ACCOUNT_STORE="$HL_RUNTIME/no-account.dat"
export GHOSTTY_ACCOUNT_KEYRING=off
unset GHOSTTY_RELAY_TOKEN
export GHOSTTY_HOST_DEFAULTS="$HL_RUNTIME/host-defaults.json"
rm -f "$GHOSTTY_HOST_DEFAULTS" "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded --keybind=ctrl+shift+n=new_window \
    -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
f4=$?
hl_check "S4 the app serves its socket" $f4
[ $f4 = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
press() { hl_ipc press-key "--target=$1" "--key=$2" 2>&1; }
# lst <python expr over W (windows by target), T (titles), R (remote windows'
# first-pane pids, by title), N (window count)>
lst() {
    cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
def leaves(n):
    if n["type"] == "split":
        yield from leaves(n["left"]); yield from leaves(n["right"])
    else:
        yield n["terminal"]
W = {(w.get("target") or ""): w for w in d["windows"]}
T = [w.get("title") or "" for w in d["windows"]]
N = len(d["windows"])
def pids(remote):
    out = []
    for w in d["windows"]:
        if bool(w.get("machine")) != remote: continue
        for t in w["tabs"]:
            for l in leaves(t["splits"]):
                if l.get("pid"): out.append(l["pid"])
    return sorted(out)
def first_id(t):
    w = W.get(t)
    return next(leaves(w["tabs"][0]["splits"])).get("id") if w else ""
print(eval(sys.argv[1]))
' "$1" 2>/dev/null
}
lst_is() { [ "$(lst "$1")" = "$2" ]; }
remote_n() { lst 'sum(1 for w in W.values() if w.get("machine"))'; }
remote_n_is() { [ "$(remote_n)" = "$1" ]; }
# new_remote_pid <pids before>: the one remote pane pid not in the list.
new_remote_pid() { comm -13 <(printf '%s\n' $1 | sort) <(lst '"\n".join(map(str, pids(True)))' | sort) | grep -v '^$' | head -1; }
agents_child() { [ -n "$1" ] && is_ancestor "$RAGENT" "$1" && ! is_ancestor "$APP" "$1"; }

# --- the remote window, titled into a group ------------------------------------
if [ "${NEGATIVE:-0}" = 1 ]; then
    echo "  NEGATIVE CONTROL: rem is a LOCAL window - this run MUST fail"
    out=$(cli +new-window --name=rem --title="grp: rem" 2>&1); rc=$?
else
    out=$(cli +new-remote-window --host=127.0.0.1 --port="$port" --name=rem --title="grp: rem" 2>&1); rc=$?
fi
hl_wait_for 15 lst_is '"rem" in W' True
hl_check "S5 window rem is open (rc=$rc)" $? "out=$out"
hl_wait_for 15 lst_is 'bool(pids(True))' True
lw=$(lst 'next((t for t, w in W.items() if not w.get("machine") and t != "rem"), "")')

# --- K: Ctrl+Shift+N in a remote window -----------------------------------------
n0=$(remote_n); before=$(lst '" ".join(map(str, pids(True)))')
out=$(press "$(lst 'first_id("rem")')" ctrl+shift+n)
hl_wait_for 20 remote_n_is $((n0 + 1))
hl_check "K1 ctrl+shift+n in rem opens a second REMOTE window" $? "out=$out remote=$(remote_n) was=$n0"
p=$(new_remote_pid "$before")
agents_child "$p"
hl_check "K2 its pane is the TCP agent's child, not the app's" $? "pid=$p agent=$RAGENT app=$APP"
grep -q 'new window from a remote pane: opening on 127.0.0.1' "$APP_LOG"
hl_check "K3 logged as opened from a remote pane" $? "$(grep -m3 'remote pane' "$APP_LOG" | tr '\n' ' ')"

# --- A: the panel header's + ------------------------------------------------------
n0=$(remote_n); before=$(lst '" ".join(map(str, pids(True)))')
sb rem --click=add > /dev/null
hl_wait_for 20 remote_n_is $((n0 + 1))
hl_check "A1 the panel header's + in rem opens a REMOTE window" $? "remote=$(remote_n) was=$n0 $(sb rem | head -c 300)"
p=$(new_remote_pid "$before")
agents_child "$p"
hl_check "A2 on the TCP agent" $? "pid=$p"

# --- P: a project header's + -------------------------------------------------------
n0=$(remote_n); before=$(lst '" ".join(map(str, pids(True)))')
sb rem "--click=tool:add:project:grp" > /dev/null
hl_wait_for 20 remote_n_is $((n0 + 1))
hl_check "P1 the group's + opens a REMOTE window" $? "remote=$(remote_n) was=$n0 titles=$(lst 'T')"
lst_is '"grp: new" in T' True
hl_check "P2 titled into the group, grp: new" $? "$(lst 'T')"
p=$(new_remote_pid "$before")
agents_child "$p"
hl_check "P3 on the TCP agent" $? "pid=$p"

# --- R: the rail's + in all windows --------------------------------------------------
sb rem --click=toggle > /dev/null
sb rem --click=scope > /dev/null
n0=$(remote_n); before=$(lst '" ".join(map(str, pids(True)))')
sb rem --click=rail-add > /dev/null
hl_wait_for 20 remote_n_is $((n0 + 1))
hl_check "R1 the rail's + (all windows) in rem opens a REMOTE window" $? "remote=$(remote_n) was=$n0 $(sb rem | head -c 300)"
p=$(new_remote_pid "$before")
agents_child "$p"
hl_check "R2 on the TCP agent" $? "pid=$p"

# --- L: a local window's + stays local ------------------------------------------------
nl=$(lst 'N'); r0=$(remote_n)
[ -n "$lw" ] && sb "$lw" --click=add > /dev/null
hl_wait_for 20 lst_is 'N' $((nl + 1))
w=$?
[ $w = 0 ] && remote_n_is "$r0"
hl_check "L1 the header's + in the local window opens a LOCAL window" $? "local=$lw windows=$(lst 'N') was=$nl remote=$(remote_n) was=$r0"

# --- X: the machine stops answering ----------------------------------------------------
kill "$RAGENT" 2>/dev/null
gone() { ! listening "$port"; }
hl_wait_for 10 gone
nx=$(lst 'N')
sb rem --click=rail-add > /dev/null
sleep 3
lst_is 'N' "$nx"
hl_check "X1 with the machine gone, rem's + opens no window at all (no local stand-in)" $? "windows=$(lst 'N') was=$nx"
grep -q 'new window from a remote pane: not opened on 127.0.0.1 failure=unreachable_machine' "$APP_LOG"
hl_check "X2 and says why" $? "$(grep -m3 'remote pane' "$APP_LOG" | tr '\n' ' ')"
cli +list --json > /dev/null 2>&1
hl_check "X3 the app still answers" $?

hl_finish "$L"
