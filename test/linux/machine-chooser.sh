#!/usr/bin/env bash
# machine-chooser.sh - T3674 (Linux L11a-2) acceptance for the GTK machine
# chooser, against a REAL relay: the local rendezvous relay built from relay/
# (DEV_AUTH, the recipe of cli-remote-window.sh section Y), one device enrolled
# on it, and a ghoztty-agent in --relay mode holding that device's token. The
# app has session persistence on, so Local's roster is the local agent's.
#
# What it proves, all through the DEBUG-ONLY `machine-chooser` seam (Wayland
# gives the harness no pointer; every op clicks the chooser's own buttons):
#   K   Ctrl+Shift+N is the chord (the window's own key classifier); Ctrl+N
#       and Ctrl+Alt+Shift+N are not.
#   M   the list: Local first, then the relay's device, online, with the
#       detail, tooltips and Host Settings... where Mac has them; Local's
#       roster lists the app's own pane as Show.
#   N   New Window on the device opens a window whose pane descends from the
#       --relay agent.
#   R   that window Disconnected (T3563), the chooser lists its session as
#       Resume, and Resume opens a window ATTACHED to the SAME far shell.
#   S   the session is then Show, and Show focuses it - no second attach.
#   E   End on a detached session ends its far shell and drops the row.
#   L   a local session left behind by a killed app is Resume, and Resume
#       re-attaches that same local shell.
#   P   T3811 (win32 T461/T710): selecting the device dials it ONCE - counted
#       on the relay's own log, not the app's - and the poll never dials it
#       again; the roster is PUSHED, so a Disconnect elsewhere flips its row
#       to Resume with no refetch; closing the chooser drops the connection.
#   C   T3812 (win32 T462/T602/T812): the device's rows and Local's carry a
#       live CPU meter (the agent's pushed session_cpu stream on the same
#       connection), a busy shell reads danger at a full bar, the Name / CPU
#       headers sort (busiest first, then reversed) with a chevron and the
#       sentence a click will do, and the order persists in
#       $XDG_STATE_HOME/ghoztty/chooser_session_sort-debug across a reopen.
#   F   T3815 (win32 handleKey, Mac MachineChooserView): keyboard-first - focus
#       opens in "Filter machines...", which narrows by name/hostname and says
#       No machines; Up/Down walk machines (clamped), Right enters the roster,
#       the session cursor follows its row through a CPU re-sort, Up above
#       the top and Left leave it, Right in a filter with text is the caret's,
#       Return resumes the cursor's session or opens a New Window (but is a
#       focused button's own), Escape closes.
#
# Run it ONLY through the wrapper (it builds the committed HEAD in the clone):
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\machine-chooser.sh
#
# Everything runs inside the private headless Weston (test/linux/lib/headless.sh).
# NEGATIVE=1 presses New Window where the test means Resume, which must FAIL R4.
# PUSHLESS=1 is the push control (T3811): the --relay agent runs with
# GHOSTTY_AGENT_SUPPRESS_CAPS=sessions_push, so the chooser must NOT be live
# (P2) and P3's row still flips - by the poll's refetch, not by a push.
# NOCPU=1 is the meter control (T3812): the --relay agent does not advertise
# session_cpu, so the device's rows must reserve NO meter column and the CPU
# header must be hidden and unclickable (C0); Local still has its meter.
# Output: one PASS/FAIL line per check, then 'MACHINE CHOOSER: ALL PASS' or
# 'MACHINE CHOOSER: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="MACHINE CHOOSER"

log=/tmp/machine-chooser-build.log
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
is_ancestor() { # is_ancestor <ancestor> <pid>: 0 when <ancestor> is <pid> or above it.
    local want=$1 p=$2
    while [ -n "$p" ] && [ "$p" != 0 ] && [ "$p" != 1 ]; do
        [ "$p" = "$want" ] && return 0
        p=$(awk '/^PPid:/ { print $2 }' "/proc/$p/status" 2>/dev/null)
    done
    return 1
}
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
dead() { ! alive "$1"; }

# --- the relay world (each setup step aborts the run on failure: T1105) ---------
DEV_TOKEN=devtok-chooser
relay_bin="$HL_RUNTIME/ghoztty-relay-chooser"
command -v go > /dev/null
rc=$?
hl_check "S3 go is on PATH (scripts/linux/setup-distro.sh installs it)" $rc "PATH=$PATH"
[ $rc = 0 ] || hl_finish "$L"
( cd relay && go build -o "$relay_bin" . ) > /tmp/machine-chooser-relay-build.log 2>&1
rc=$?
hl_check "S4 the relay builds from relay/" $rc "$(tail -5 /tmp/machine-chooser-relay-build.log | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"
rport=$(free_port)
base="http://127.0.0.1:$rport"
hl_launch RELAY env LISTEN_ADDR="127.0.0.1:$rport" METRICS_ADDR=127.0.0.1:0 DEV_AUTH=true \
    DEV_CLIENT_TOKEN="$DEV_TOKEN" DEV_EMAIL=dev@example.com STATE_DIR="$HL_RUNTIME/relay-state" "$relay_bin"
healthy() { curl -fsS -o /dev/null --max-time 2 "$base/healthz" 2>/dev/null; }
hl_wait_for 30 healthy
rc=$?
hl_check "S5 the relay is healthy on $base" $rc "$(tail -5 "$RELAY_LOG" 2>/dev/null | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"
enroll=$(curl -fsS --max-time 10 -X POST -H "Authorization: Bearer $DEV_TOKEN" \
    -H 'Content-Type: application/json' -d '{"name":"chooser-box"}' "$base/v1/client/devices" 2>&1)
dev_id=$(printf '%s' "$enroll" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])' 2>/dev/null)
dev_tok=$(printf '%s' "$enroll" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' 2>/dev/null)
[ -n "$dev_id" ] && [ -n "$dev_tok" ]
rc=$?
hl_check "S6 a device is enrolled (id + token)" $rc "answer=$enroll"
[ $rc = 0 ] || hl_finish "$L"
suppress=""
[ "${PUSHLESS:-0}" = 1 ] && suppress=sessions_push && echo "  PUSH CONTROL: the --relay agent will not advertise sessions_push"
[ "${NOCPU:-0}" = 1 ] && suppress="${suppress:+$suppress,}session_cpu" && echo "  METER CONTROL: the --relay agent will not advertise session_cpu"
hl_launch RLAGENT env GHOSTTY_DEVICE_TOKEN="$dev_tok" GHOZTTY_AGENT_INSTANCE="hlchooser$$"     GHOSTTY_AGENT_SUPPRESS_CAPS="$suppress" \
    GHOSTTY_AGENT_HEARTBEAT="$HL_RUNTIME/relay-agent.heartbeat" "$agent_bin" --relay="$base" --headless
online() {
    curl -fsS --max-time 2 -H "Authorization: Bearer $DEV_TOKEN" "$base/v1/client/devices" 2>/dev/null |
        python3 -c '
import json, sys
d = json.load(sys.stdin)
ds = d.get("devices", d) if isinstance(d, dict) else d
sys.exit(0 if any(x.get("id") == sys.argv[1] and x.get("online") for x in ds) else 1)' "$dev_id"
}
hl_wait_for 30 online
rc=$?
hl_check "S7 the --relay agent is up and the relay reports the device online" $rc "$(tail -5 "$RLAGENT_LOG" 2>/dev/null | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

# --- the app: signed in by the environment, every store private -------------------
export SHELL=/bin/sh
export GHOSTTY_ACCOUNT_STORE="$HL_RUNTIME/no-account.dat"
export GHOSTTY_ACCOUNT_KEYRING=off
export GHOSTTY_RELAY_TOKEN="$DEV_TOKEN"
export GHOSTTY_RELAY_BASE="$base"
export GHOSTTY_HOST_DEFAULTS="$HL_RUNTIME/host-defaults.json"
export XDG_CACHE_HOME="$HL_RUNTIME/cache"
# The chooser's sort preference (T3812) lives in the XDG state dir: never the
# user's own ~/.local/state.
export XDG_STATE_HOME="$HL_RUNTIME/state"
sort_pref="$XDG_STATE_HOME/ghoztty/chooser_session_sort-debug"
lpid="$HL_RUNTIME/local-pid"
printf '#!/bin/sh\necho $$ > %s\nPS1="hl$ " exec /bin/sh -i\n' "$lpid" > "$HL_RUNTIME/local.sh"
chmod +x "$HL_RUNTIME/local.sh"
hl_launch APP "$app" --gtk-single-instance=false -e "$HL_RUNTIME/local.sh"
hl_wait_for 30 test -S "$sock"
f=$?
hl_check "S8 the app serves its socket" $f
[ $f = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }
hl_wait_for 20 test -s "$lpid"
local1=$(cat "$lpid" 2>/dev/null)

# mc [op args]: the seam's reply. q <json> <python expr over d>: one value.
mc() { hl_ipc machine-chooser "$@" 2>&1; }
q() { printf '%s' "$1" | python3 -c '
import json, sys
try: d = json.load(sys.stdin).get("data", {})
except Exception: d = {}
try: v = eval(sys.argv[1])
except Exception: v = ""
print("" if v is None else (str(v).lower() if isinstance(v, bool) else v))' "$2" 2>/dev/null; }
# remote_windows: one line per window with a machine: "<target> <first pid>".
remote_windows() {
    cli +list --json 2>/dev/null | python3 -c '
import json, sys
def leaves(n):
    if n["type"] == "split":
        yield from leaves(n["left"]); yield from leaves(n["right"])
    else:
        yield n["terminal"]
for w in json.load(sys.stdin)["data"]["windows"]:
    if w.get("machine"):
        pids = [str(l.get("pid") or "") for t in w["tabs"] for l in leaves(t["splits"])]
        print(w.get("target") or "", pids[0] if pids else "")' 2>/dev/null
}
nremote_is() { [ "$(remote_windows | grep -c .)" = "$1" ]; }
# remote_pid_shown: every remote window's first pane reports its shell pid.
remote_pid_shown() { [ -n "$(remote_windows | head -1)" ] && ! remote_windows | awk '{ if ($2 == "") bad = 1 } END { exit !bad }'; }
roster_loaded() { [ "$(q "$(mc)" 'd.get("roster_state")')" = loaded ]; }
device_online() { [ "$(q "$(mc)" '[m["presence"] for m in d["machines"] if m["id"]=="'"$dev_id"'"][0]')" = online ]; }
# sessions_n <n>: the selected machine's roster shows <n> sessions.
sessions_n() { local s; s=$(mc); [ "$(q "$s" 'd.get("roster_state")')" = loaded ] && [ "$(q "$s" 'len(d["sessions"])')" = "$1" ]; }
pid_listed() { [ "$(q "$(mc)" '[x["pid"] for x in d["sessions"] if x["pid"]=='"$1"'][0]')" = "$1" ]; }
# A LOCAL session's pid is the top of its process tree (the agent's wrapper),
# so a local shell is matched by ancestry. local_sid <json> <shell pid>: the
# id of the roster row whose session holds that shell.
local_sid() {
    local id pid
    while read -r id pid; do
        [ -n "$pid" ] && is_ancestor "$pid" "$2" && { printf '%s' "$id"; return 0; }
    done <<EOF
$(q "$1" '"\n".join(x["id"] + " " + str(x["pid"]) for x in d["sessions"])')
EOF
    return 1
}
local_listed() { local_sid "$(mc)" "$1" > /dev/null; }
# sfield <json> <session id> <field>: one field of that roster row.
sfield() { q "$1" '[x["'"$3"'"] for x in d["sessions"] if x["id"]=="'"$2"'"][0]'; }

# --- K: the chord ---------------------------------------------------------------
out=$(mc --op=chord --key=ctrl+n)
[ "$(q "$out" 'd["did"]')" = false ] && [ "$(q "$out" 'd["open"]')" = false ]
hl_check "K1 Ctrl+N is not the chooser chord" $? "out=$out"
out=$(mc --op=chord --key=ctrl+alt+shift+n)
[ "$(q "$out" 'd["did"]')" = false ] && [ "$(q "$out" 'd["open"]')" = false ]
hl_check "K2 an extra Alt is not the chord either" $? "out=$out"
out=$(mc --op=chord --key=ctrl+shift+n)
[ "$(q "$out" 'd["did"]')" = true ] && [ "$(q "$out" 'd["open"]')" = true ]
hl_check "K3 Ctrl+Shift+N opens the chooser" $? "out=$out"

# --- M: the list and the detail ------------------------------------------------------
out=$(mc)
[ "$(q "$out" 'd["machines"][0]["id"]')" = local ] && [ "$(q "$out" 'd["machines"][0]["title"]')" = Local ] &&
    [ "$(q "$out" 'd["selected"]')" = local ] && [ "$(q "$out" 'd["detail_title"]')" = "This Computer" ] &&
    [ "$(q "$out" 'd["new_window_tooltip"]')" = "Open a new window on This Computer" ] &&
    [ "$(q "$out" 'd["host_settings"]')" = false ]
hl_check "M1 Local is first and selected: This Computer, its New Window tooltip, no Host Settings" $? "out=$out"
[ "$(q "$out" 'd["account"]')" != "Not signed in" ] && [ -n "$(q "$out" 'd["account"]')" ]
hl_check "M2 the account line reads signed in" $? "account=$(q "$out" 'd["account"]')"
hl_wait_for 15 device_online
out=$(mc)
[ "$(q "$out" '[m["title"] for m in d["machines"] if m["id"]=="'"$dev_id"'"][0]')" = chooser-box ]
hl_check "M3 the relay's device is listed by name and online" $? "out=$out"
hl_wait_for 15 roster_loaded
hl_wait_for 10 local_listed "$local1"
out=$(mc)
lsid0=$(local_sid "$out" "$local1")
[ -n "$lsid0" ] && [ "$(sfield "$out" "$lsid0" action)" = Show ] &&
    [ "$(sfield "$out" "$lsid0" action_tooltip)" = "Bring this session's window to the front" ] &&
    [ "$(sfield "$out" "$lsid0" end_tooltip)" = "End this session (terminates its process)" ]
hl_check "M4 Local's roster lists the app's own pane as Show, with Mac's tooltips" $? "local=$local1 sid=$lsid0 out=$out"

out=$(mc --op=select --value="$dev_id")
hl_wait_for 15 roster_loaded
out=$(mc)
[ "$(q "$out" 'd["selected"]')" = "$dev_id" ] && [ "$(q "$out" 'd["detail_title"]')" = chooser-box ] &&
    q "$out" 'd["detail_subtitle"]' | grep -q Online &&
    [ "$(q "$out" 'd["host_settings"]')" = true ] &&
    [ "$(q "$out" 'd["new_window_tooltip"]')" = "Open a new window on chooser-box" ] &&
    [ "$(q "$out" 'd["placeholder"]')" = "No active sessions" ]
hl_check "M5 selecting the device: its name, Online, Host Settings..., and No active sessions" $? "out=$out"

# --- P: one warm connection, and a pushed roster (T3811) -----------------------------
# relay_dials: the relay's own count of client connects to the device.
relay_dials() { grep -c "client connecting.*$dev_id" "$RELAY_LOG" 2>/dev/null; }
app_count() { grep -c "$1" "$APP_LOG" 2>/dev/null; }
hl_wait_for 10 sh -c "grep -q 'machine pool: warm connection ready relay:.*|$dev_id' '$APP_LOG'"
c1=$(relay_dials)
# Two poll ticks and a directory refresh: the pre-pool chooser dialed on each.
sleep 11
c2=$(relay_dials)
out=$(mc)
[ "$c1" -ge 1 ] && [ "$c2" = "$c1" ] && [ "$(q "$out" 'd["leased"]')" = true ] &&
    [ "$(q "$out" 'd["pool_warm"]')" = 1 ] &&
    [ "$(app_count "machine pool: warm connection ready relay:.*|$dev_id")" = 1 ]
hl_check "P1 the device is dialed once, and two poll ticks dial it zero more times" $? "relay connects $c1 then $c2; leased=$(q "$out" 'd["leased"]') warm=$(q "$out" 'd["pool_warm"]')"
if [ "${PUSHLESS:-0}" = 1 ]; then
    [ "$(q "$out" 'd["push_live"]')" = false ] && [ "$(app_count 'no pushed roster from this agent')" -ge 1 ]
    hl_check "P2 against an agent without sessions_push the roster is not live (it polls)" $? "push_live=$(q "$out" 'd["push_live"]')"
else
    [ "$(q "$out" 'd["push_live"]')" = true ] && [ "$(app_count 'subscribed to the pushed roster')" -ge 1 ]
    hl_check "P2 the device's roster is pushed (subscribed on the warm connection)" $? "push_live=$(q "$out" 'd["push_live"]')"
fi

# --- N: New Window on the device ----------------------------------------------------
out=$(mc --op=new-window)
hl_wait_for 20 nremote_is 1
hl_wait_for 15 remote_pid_shown
read -r rwin rp1 <<EOF
$(remote_windows | head -1)
EOF
[ "$(q "$out" 'd["open"]')" = false ] && q "$out" 'd["last"]' | grep -q "^new-window $dev_id" &&
    [ -n "$rp1" ] && is_ancestor "$RLAGENT" "$rp1"
hl_check "N1 New Window closes the chooser and opens a window on the relayed agent" $? "out=$out win=$rwin pid=$rp1"

# --- O: the other two ways in: the window menu and Settings ---------------------------
pane1=$(hl_first_pane "$app")
o=$(hl_ipc main-menu --target="$pane1" '--activate=New Remote Window…' 2>&1)
sleep 0.5
[ "$(q "$o" 'd["activated"]')" = true ] && [ "$(q "$(mc)" 'd["open"]')" = true ]
hl_check "O1 the window menu's New Remote Window… opens the chooser" $? "reply=$(printf '%s' "$o" | head -c 300)"
mc --op=close > /dev/null
hl_ipc settings --op=action > /dev/null 2>&1
hl_ipc settings --op=state --page=remote > /dev/null 2>&1
o=$(hl_ipc settings --op=new_remote_window 2>&1)
sleep 0.5
[ "$(q "$(mc)" 'd["open"]')" = true ]
hl_check "O2 Settings > Remote Machines' New Remote Window… opens the chooser" $? "reply=$(printf '%s' "$o" | head -c 300)"
mc --op=close > /dev/null

# --- R: Disconnect it, then Resume it from the chooser -------------------------------
dialog() { local t=$1; shift; hl_ipc close-dialog "--target=$t" "$@" 2>&1; }
dialog "$rwin" --op=window > /dev/null
out=$(dialog "$rwin" --answer=disconnect)
hl_wait_for 10 nremote_is 0
gone=$?
sleep 2
[ $gone = 0 ] && alive "$rp1"
hl_check "R1 Disconnect closes the window and its far shell keeps running" $? "out=$out pid=$rp1"

mc --op=open > /dev/null
mc --op=select --value="$dev_id" > /dev/null
hl_wait_for 20 pid_listed "$rp1"
out=$(mc)
sid=$(q "$out" '[x["id"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')
[ -n "$sid" ] && [ "$(q "$out" '[x["action"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')" = Resume ] &&
    [ "$(q "$out" '[x["action_tooltip"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')" = "Resume this session in a new window" ]
hl_check "R2 the chooser lists the disconnected session as Resume" $? "sid=$sid out=$out"
q "$out" 'd["detail_subtitle"]' | grep -q '^1 session'
hl_check "R3 the detail counts it: 1 session" $? "subtitle=$(q "$out" 'd["detail_subtitle"]')"

# C0 (T3812): the device's meter rides the warm connection - or, under NOCPU=1,
# an agent that cannot serve the stream gets no column and no CPU header.
hdr() { q "$1" '[h["'"$3"'"] for h in d["headers"] if h["key"]=="'"$2"'"][0]'; }
if [ "${NOCPU:-0}" = 1 ]; then
    sleep 3
    out=$(mc)
    [ "$(q "$out" 'd["cpu_column"]')" = false ] && [ "$(hdr "$out" cpu visible)" = false ] &&
        [ "$(q "$out" '"cpu" in d["sessions"][0]')" = false ] &&
        [ "$(app_count 'no per-session CPU stream from this agent')" -ge 1 ] &&
        [ "$(q "$(mc --op=sort --value=cpu)" 'd["did"]')" = false ]
    hl_check "C0 against an agent without session_cpu the device reserves no meter and hides the CPU header" $? "out=$out"
else
    cpu_frames2() { [ "$(q "$(mc)" 'd["cpu_frames"] >= 2')" = true ]; }
    hl_wait_for 12 cpu_frames2
    out=$(mc)
    [ "$(q "$out" 'd["cpu_column"]')" = true ] && [ "$(hdr "$out" cpu visible)" = true ] &&
        q "$out" '[x["cpu"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]' | grep -Eq '^[0-9]+%$' &&
        [ "$(q "$out" 'd["cpu_interval_ms"] >= 2000')" = true ]
    hl_check "C0 the device's rows carry a live CPU meter on the warm connection" $? "frames=$(q "$out" 'd["cpu_frames"]') out=$out"
fi

if [ "${NEGATIVE:-0}" = 1 ]; then
    echo "  NEGATIVE CONTROL: pressing New Window where Resume is meant - this run MUST fail R4"
    out=$(mc --op=new-window)
else
    out=$(mc --op=resume --value="$sid")
fi
hl_wait_for 20 nremote_is 1
hl_wait_for 15 remote_pid_shown
read -r rwin2 rp2 <<EOF
$(remote_windows | head -1)
EOF
[ "$(q "$out" 'd["open"]')" = false ] && [ "$rp2" = "$rp1" ]
hl_check "R4 Resume closes the chooser and attaches the SAME far shell in a new window" $? "out=$out pid=$rp2 want=$rp1"
cli +send-keys --target="$rwin2" 'echo resumed-$((6*7))' Enter > /dev/null 2>&1
hl_wait_for 10 sh -c "env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID '$app' +read --name='$rwin2' 2>/dev/null | grep -q resumed-42"
hl_check "R5 keys reach the resumed shell and its output reads back" $? "$(cli +read --name="$rwin2" 2>&1 | tail -3 | tr '\n' ' ')"

# --- S: now it is open here, so it is Show -------------------------------------------
mc --op=open > /dev/null
mc --op=select --value="$dev_id" > /dev/null
hl_wait_for 20 pid_listed "$rp1"
out=$(mc)
[ "$(q "$out" '[x["action"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')" = Show ] &&
    [ "$(q "$out" '[x["open_locally"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')" = true ]
hl_check "S9 a session open in one of our windows is Show" $? "out=$out"
out=$(mc --op=resume --value="$sid")
sleep 1
[ "$(q "$out" 'd["open"]')" = false ] && q "$out" 'd["last"]' | grep -q "^show $sid" && nremote_is 1
hl_check "S10 Show focuses it and closes the chooser - no second attach" $? "out=$out windows=$(remote_windows | tr '\n' ';')"

# --- E: End a detached session -------------------------------------------------------
mc --op=open > /dev/null
mc --op=select --value="$dev_id" > /dev/null
hl_wait_for 15 roster_loaded
mc --op=new-window > /dev/null
hl_wait_for 20 nremote_is 2
hl_wait_for 15 remote_pid_shown
read -r ewin ep <<EOF
$(remote_windows | grep -v "^$rwin2 " | head -1)
EOF
dialog "$ewin" --op=window > /dev/null
dialog "$ewin" --answer=disconnect > /dev/null
hl_wait_for 10 nremote_is 1
sleep 2
mc --op=open > /dev/null
mc --op=select --value="$dev_id" > /dev/null
hl_wait_for 20 pid_listed "$ep"
out=$(mc)
esid=$(q "$out" '[x["id"] for x in d["sessions"] if x["pid"]=='"$ep"'][0]')
[ -n "$ep" ] && alive "$ep" && [ -n "$esid" ]
hl_check "E1 a second session, disconnected, is listed with its shell running" $? "pid=$ep sid=$esid"
out=$(mc --op=end --value="$esid")
hl_wait_for 10 dead "$ep"
d1=$?
hl_wait_for 15 sessions_n 1
d2=$?
out=$(mc)
[ $d1 = 0 ] && [ $d2 = 0 ] && q "$out" 'd["last"]' | grep -q "^end $esid" && [ "$(q "$out" 'd["open"]')" = true ]
hl_check "E2 End ends its far shell, drops the row, and the chooser stays open" $? "pid=$ep dead=$d1 rows=$d2 out=$out"
alive "$rp1"
hl_check "E3 the other session's shell is untouched" $?

# P3: the chooser stays open on the device while rp1's window is Disconnected
# somewhere else. With the roster pushed nothing refetches it, so the row
# flipping to Resume IS the push; under PUSHLESS=1 the poll flips it instead.
pushes0=$(app_count "roster for $dev_id adopted from a push")
action_is() { [ "$(q "$(mc)" '[x["action"] for x in d["sessions"] if x["pid"]=='"$rp1"'][0]')" = "$1" ]; }
action_is Show
pre=$?
dialog "$rwin2" --op=window > /dev/null
dialog "$rwin2" --answer=disconnect > /dev/null
hl_wait_for 12 action_is Resume
flip=$?
pushes1=$(app_count "roster for $dev_id adopted from a push")
if [ "${PUSHLESS:-0}" = 1 ]; then
    [ $pre = 0 ] && [ $flip = 0 ] && [ "$pushes1" = "$pushes0" ]
    hl_check "P3 without pushes the poll's refetch still flips the row to Resume" $? "pre=$pre flip=$flip pushes $pushes0 -> $pushes1"
else
    [ $pre = 0 ] && [ $flip = 0 ] && [ "$pushes1" -gt "$pushes0" ]
    hl_check "P3 a Disconnect elsewhere flips the row to Resume through a push" $? "pre=$pre flip=$flip pushes $pushes0 -> $pushes1"
fi
mc --op=close > /dev/null
pool_empty() { [ "$(q "$(mc)" 'd["pool_warm"]')" = 0 ]; }
hl_wait_for 5 pool_empty
hl_check "P4 closing the chooser releases the lease and drops the warm connection" $? "pool_warm=$(q "$(mc)" 'd["pool_warm"]')"

# --- L: a local session a killed app left behind -------------------------------------
kill -KILL "$APP" 2>/dev/null; wait "$APP" 2>/dev/null
rm -f "$XDG_CONFIG_HOME"/ghoztty/session-layout-debug*.json "$sock"
sleep 1
alive "$local1"
hl_check "L1 the local shell outlives the SIGKILLed app" $? "pid=$local1"
printf '#!/bin/sh\nPS1="hl2$ " exec /bin/sh -i\n' > "$HL_RUNTIME/local2.sh"
chmod +x "$HL_RUNTIME/local2.sh"
hl_launch APP2 "$app" --gtk-single-instance=false -e "$HL_RUNTIME/local2.sh"
hl_wait_for 30 sh -c "env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID '$app' +list > /dev/null 2>&1"
hl_check "L2 a second app serves its socket" $? "$(tail -20 "$APP2_LOG" 2>/dev/null | tr '\n' ' ')"
# A pane of this app holds the local shell: some pane's pid is it or above it.
local_has() {
    local p
    for p in $(cli +list --json 2>/dev/null | grep -o '"pid":[0-9]*' | cut -d: -f2); do
        [ "$p" != 0 ] && is_ancestor "$p" "$local1" && return 0
    done
    return 1
}
! local_has
hl_check "L3a no pane of the new app holds the orphaned shell yet" $?
mc --op=open > /dev/null
hl_wait_for 20 local_listed "$local1"
out=$(mc)
lsid=$(local_sid "$out" "$local1")
[ -n "$lsid" ] && [ "$(sfield "$out" "$lsid" action)" = Resume ] && [ "$(sfield "$out" "$lsid" attached)" = false ]
hl_check "L3 Local lists the orphaned session as Resume" $? "sid=$lsid out=$out"
mc --op=resume --value="$lsid" > /dev/null
hl_wait_for 20 local_has
hl_check "L4 Resume re-attaches that same local shell in a new window" $? "pid=$local1 $(cli +list --json 2>/dev/null | head -c 400)"
alive "$local1"
hl_check "L5 the re-attached local shell is still the same live process" $? "pid=$local1"

# --- C: the CPU meter and the sortable headers, on Local (T3812) --------------------
# Two local sessions are open here now (APP2's own pane and the re-attached
# one). One is made busy; the meter must say so and a CPU sort must lead with it.
busy=$(hl_first_pane "$app")
cli +send-keys --target="$busy" 'while :; do :; done' Enter > /dev/null 2>&1
mc --op=open > /dev/null
mc --op=select --value=local > /dev/null
hl_wait_for 15 roster_loaded
# danger_row: the id of a row whose meter reads danger at a full bar.
danger_row() { q "$(mc)" '[x["id"] for x in d["sessions"] if x.get("cpu_tone")=="danger" and x.get("cpu_fraction")==1.0][0]'; }
has_danger() { [ -n "$(danger_row)" ]; }
hl_wait_for 20 has_danger
out=$(mc)
hot=$(danger_row)
cool=$(q "$out" '[x["id"] for x in d["sessions"] if x["id"]!="'"$hot"'"][0]')
[ "$(q "$out" 'd["cpu_column"]')" = true ] && [ -n "$hot" ] && [ -n "$cool" ] &&
    [ "$(q "$out" 'int(str([x["cpu"] for x in d["sessions"] if x["id"]=="'"$hot"'"][0]).rstrip("%")) >= 90')" = true ] &&
    [ "$(sfield "$out" "$cool" cpu_tone)" = neutral ] &&
    sfield "$out" "$hot" cpu_tooltip | grep -q '(100% = one core)'
hl_check "C1 a busy local shell's meter reads danger at a full bar; the idle one stays neutral" $? "hot=$hot cool=$cool out=$out"

# The first run has no preference: Name, A-Z, chevron on Name only.
[ "$(q "$out" 'd["sort"]')" = name ] && [ "$(q "$out" 'd["sort_ascending"]')" = true ] &&
    [ "$(hdr "$out" name chevron)" = pan-up-symbolic ] && [ -z "$(hdr "$out" cpu chevron)" ] &&
    [ "$(hdr "$out" cpu tooltip)" = "Sort by cpu" ] && [ ! -e "$sort_pref" ]
hl_check "C2 with no saved preference the list is by Name A-Z, and the CPU header offers its sort" $? "out=$out pref=$(cat "$sort_pref" 2>/dev/null)"

out=$(mc --op=sort --value=cpu)
[ "$(q "$out" 'd["did"]')" = true ] && [ "$(q "$out" 'd["sort"]')" = cpu ] && [ "$(q "$out" 'd["sort_ascending"]')" = false ] &&
    [ "$(q "$out" 'd["sessions"][0]["id"]')" = "$hot" ] && [ "$(hdr "$out" cpu chevron)" = pan-down-symbolic ] &&
    [ -z "$(hdr "$out" name chevron)" ] &&
    [ "$(hdr "$out" cpu tooltip)" = "Sorted by cpu, descending — click to reverse" ]
hl_check "C3 the CPU header sorts busiest first, with its chevron and sentence" $? "out=$out"
out=$(mc --op=sort --value=cpu)
[ "$(q "$out" 'd["sort"]')" = cpu ] && [ "$(q "$out" 'd["sort_ascending"]')" = true ] &&
    [ "$(q "$out" 'd["sessions"][-1]["id"]')" = "$hot" ] && [ "$(hdr "$out" cpu chevron)" = pan-up-symbolic ] &&
    grep -qx 'cpu asc' "$sort_pref"
hl_check "C4 clicking it again reverses it, and the order is saved" $? "out=$out pref=$(cat "$sort_pref" 2>/dev/null)"

mc --op=close > /dev/null
mc --op=open > /dev/null
mc --op=select --value=local > /dev/null
hl_wait_for 15 roster_loaded
out=$(mc)
[ "$(q "$out" 'd["sort"]')" = cpu ] && [ "$(q "$out" 'd["sort_ascending"]')" = true ]
hl_check "C5 a reopened chooser keeps the saved order" $? "out=$out"
out=$(mc --op=sort --value=name)
[ "$(q "$out" 'd["sort"]')" = name ] && [ "$(q "$out" 'd["sort_ascending"]')" = true ] && grep -qx 'name asc' "$sort_pref"
hl_check "C6 the Name header goes back to A-Z in its natural direction" $? "out=$out pref=$(cat "$sort_pref" 2>/dev/null)"
mc --op=close > /dev/null

# --- F: keyboard-first (T3815, win32 handleKey, Mac MachineChooserView) -------------
# Every key goes through the dialog's own routing (`--op=key`, the handler a
# bare key press reaches). The busy shell from C is still spinning, so a CPU
# sort really moves the cursor's row.
key() { mc --op=key --value="$1"; }
vis() { q "$1" '",".join(d["visible"])'; }
idx_of() { q "$1" '[x["id"] for x in d["sessions"]].index("'"$2"'")'; }
drawn_only() { q "$1" '[x["id"] for x in d["sessions"] if x.get("cursor_drawn")] == ["'"$2"'"]'; }
mc --op=open > /dev/null
out=$(mc)
[ "$(q "$out" 'd["filter_focused"]')" = true ] && [ "$(q "$out" 'd["filter"]')" = "" ] &&
    [ "$(vis "$out")" = "local,$dev_id" ] && [ "$(q "$out" 'd["no_machines"]')" = false ]
hl_check "F1 the chooser opens with focus in an empty filter and every machine listed" $? "out=$out"

out=$(mc --op=filter --value=CHOOSER)
[ "$(vis "$out")" = "$dev_id" ] && [ "$(q "$out" 'd["selected"]')" = "$dev_id" ]
f1=$?
out=$(mc --op=filter --value=zzz)
[ "$(vis "$out")" = "" ] && [ "$(q "$out" 'd["no_machines"]')" = true ] &&
    [ "$(q "$out" 'd["new_window"]')" = false ] && [ -z "$(q "$out" 'd["selected"]')" ]
f2=$?
out=$(mc --op=filter --value=loc)
[ "$(vis "$out")" = local ] && [ "$(q "$out" 'd["selected"]')" = local ] && [ "$(q "$out" 'd["new_window"]')" = true ]
f3=$?
[ $f1 = 0 ] && [ $f2 = 0 ] && [ $f3 = 0 ]
hl_check "F2 the filter narrows by name case-insensitively, says No machines with no actions, and Local matches 'loc'" $? "f=$f1$f2$f3 out=$out"

# Right with text in the filter is a caret key, not navigation.
out=$(key right)
[ "$(q "$out" 'd["did"]')" = false ] && [ -z "$(q "$out" 'd["cursor"]')" ]
hl_check "F3 Right in a filter holding text moves the caret, not the cursor" $? "out=$out"
mc --op=filter --value= > /dev/null

key up > /dev/null
s0=$(q "$(mc)" 'd["selected"]')
s1=$(q "$(key down)" 'd["selected"]')
s2=$(q "$(key down)" 'd["selected"]')
s3=$(q "$(key up)" 'd["selected"]')
[ "$s0" = local ] && [ "$s1" = "$dev_id" ] && [ "$s2" = "$dev_id" ] && [ "$s3" = local ]
hl_check "F4 Up/Down walk the machines and clamp at the ends" $? "local->$s1->$s2->$s3 (from $s0)"

hl_wait_for 15 roster_loaded
out=$(key right)
first=$(q "$out" 'd["sessions"][0]["id"]')
[ "$(q "$out" 'd["did"]')" = true ] && [ -n "$first" ] && [ "$(q "$out" 'd["cursor"]')" = "$first" ] &&
    [ "$(drawn_only "$out" "$first")" = true ] && [ "$(q "$out" 'd["selected"]')" = local ]
hl_check "F5 Right steps into the roster at its first row, highlighted, the machine kept" $? "out=$out"

# Walk to the busy row, then re-sort under it: the cursor follows the session.
n=$(q "$out" 'len(d["sessions"])')
[ "$first" = "$hot" ] || out=$(key down)
on_hot=$(q "$out" 'd["cursor"]')
last=$(q "$(key down)" 'd["cursor"]')
[ "$(q "$(key down)" 'd["cursor"]')" = "$last" ]
clamp=$?
# Back onto the busy row from wherever the clamp left it.
for _ in $(seq 1 "$n"); do [ "$(q "$(mc)" 'd["cursor"]')" = "$hot" ] && break; key up > /dev/null; done
d1=$(mc --op=sort --value=cpu)
d2=$(mc --op=sort --value=cpu)
[ "$on_hot" = "$hot" ] && [ $clamp = 0 ] &&
    [ "$(q "$d1" 'd["cursor"]')" = "$hot" ] && [ "$(idx_of "$d1" "$hot")" = 0 ] && [ "$(drawn_only "$d1" "$hot")" = true ] &&
    [ "$(q "$d2" 'd["cursor"]')" = "$hot" ] && [ "$(idx_of "$d2" "$hot")" = "$((n - 1))" ] && [ "$(drawn_only "$d2" "$hot")" = true ]
hl_check "F6 Down clamps at the last row, and the cursor follows its session through a re-sort" $? "hot=$hot on=$on_hot clamp=$clamp d1=$d1 d2=$d2"
mc --op=sort --value=name > /dev/null

# Up from the first row hands navigation back to the machines; Left steps out.
for _ in $(seq 1 "$n"); do key up > /dev/null; done
out=$(mc)
[ -z "$(q "$out" 'd["cursor"]')" ] && [ "$(q "$out" 'd["selected"]')" = local ] &&
    [ "$(q "$out" '[x for x in d["sessions"] if x.get("cursor_drawn")] == []')" = true ]
u=$?
key right > /dev/null
out=$(key left)
[ $u = 0 ] && [ "$(q "$out" 'd["did"]')" = true ] && [ -z "$(q "$out" 'd["cursor"]')" ] &&
    [ "$(q "$(key down)" 'd["selected"]')" = "$dev_id" ]
hl_check "F7 Up above the first row and Left both leave the roster; Up/Down move machines again" $? "up=$u out=$out"
key up > /dev/null

# Return on a focused button is the button's, not the chooser's.
mc --op=focus --value=new-window > /dev/null
out=$(key enter)
[ "$(q "$out" 'd["did"]')" = false ] && [ "$(q "$out" 'd["open"]')" = true ]
hl_check "F8 Return on a focused button is left to the button" $? "out=$out"
mc --op=focus --value=filter > /dev/null

# Return with the cursor on a row resumes THAT row (a Show here: our pane holds it).
hl_wait_for 15 roster_loaded
key right > /dev/null
sid=$(q "$(mc)" 'd["cursor"]')
key enter > /dev/null
closed() { [ "$(q "$(mc)" 'd["open"]')" = false ]; }
hl_wait_for 5 closed
out=$(mc)
[ -n "$sid" ] && [ "$(q "$out" 'd["open"]')" = false ] && q "$out" 'd["last"]' | grep -Eq "^(show|resume) $sid$"
hl_check "F9 Return resumes the session under the cursor and closes the chooser" $? "sid=$sid out=$out"

# Return with no cursor is the machine's primary action: New Window.
nwin() { cli +list --json 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]["windows"]))' 2>/dev/null; }
w0=$(nwin)
mc --op=open > /dev/null
mc --op=select --value=local > /dev/null
key enter > /dev/null
more() { [ "$(nwin)" -gt "$w0" ]; }
hl_wait_for 10 more
m=$?
hl_wait_for 5 closed
out=$(mc)
[ $m = 0 ] && [ "$(q "$out" 'd["open"]')" = false ] && [ "$(q "$out" 'd["last"]')" = "new-window local" ]
hl_check "F10 Return with no session cursor opens a New Window on the selected machine" $? "w0=$w0 w=$(nwin) out=$out"

mc --op=open > /dev/null
out=$(key escape)
hl_wait_for 5 closed
[ "$(q "$out" 'd["did"]')" = true ] && closed
hl_check "F11 Escape closes the chooser" $? "out=$out"

cli +send-keys --target="$busy" C-c > /dev/null 2>&1

hl_finish "$L"
