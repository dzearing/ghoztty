#!/usr/bin/env bash
# activity-monitor.sh - T3818 acceptance for the GTK Remote Activity Monitor:
# a CONNECTED remote window's pill opens it on the window's own connection.
# win32's halves: test/win32/activity-*.ps1; Mac: RemoteActivityMonitor.swift.
#
# Same rig as remote-reconnect.sh: a loopback ghoztty-agent on TCP, reached
# THROUGH a python relay this script owns, so killing the relay drops the
# link while the far shells live on, and restarting it is the machine back.
#
#   A1  a remote window rr (two panes) opens through the relay
#   A2  a click on its green pill opens ONE panel, titled for the machine
#   A3  the panel samples the far agent: header readouts, both of rr's shells
#       listed and attributed to their panes, pushed CPU frames arriving
#   A4  spawned-only by default ("N of M"); Show all lists everything
#   A5  the filter narrows by pid; a filter that matches nothing says so
#   A6  a header click sorts by that column, a second flips it
#   A7  a second click on the pill focuses the open panel, no duplicate
#   A8  the link drops and comes back (a reconnect swap): the panel follows
#       the panes onto the fresh transport - frames and samples keep coming
#   A9  closing the panel leaves no panel and logs it
#   A10 a panel whose link closes (its last pane gone) says Couldn't connect
#
# The panel is read through the DEBUG-ONLY `activity-monitor` seam
# (`src/apprt/gtk/ipc_activity_monitor.zig`) and opened by the pill's own
# `clicked` (`remote-pill --op=click`): the headless harness has no pointer.
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\activity-monitor.sh
#
# NEGATIVE=1 runs the app with GHOZTTY_TEST_ACTIVITY_NO_REBIND=1, so the panel
# stays subscribed to the retired transport and A8 must FAIL.
#
# Output: one PASS/FAIL line per check, then 'ACTIVITY MONITOR: ALL PASS' or
# 'ACTIVITY MONITOR: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="ACTIVITY MONITOR"

log=/tmp/activity-monitor-build.log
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
not_listening() { ! listening "$1"; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }

aport=$(free_port)
rport=$(free_port)
hl_launch RAGENT "$agent_bin" --listen "127.0.0.1:$aport" --headless
hl_wait_for 20 listening "$aport"
hl_check "S3 a ghoztty-agent listens on 127.0.0.1:$aport" $? "$(tail -5 "$RAGENT_LOG" 2>/dev/null | tr '\n' ' ')"

relay_py="$HL_RUNTIME/relay.py"
cat > "$relay_py" <<'PY'
import socket, sys, threading
lport, aport = int(sys.argv[1]), int(sys.argv[2])
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", lport))
srv.listen(16)
def pipe(a, b):
    try:
        while True:
            d = a.recv(65536)
            if not d: break
            b.sendall(d)
    except OSError:
        pass
    for s in (a, b):
        try: s.shutdown(socket.SHUT_RDWR)
        except OSError: pass
while True:
    c, _ = srv.accept()
    try:
        u = socket.create_connection(("127.0.0.1", aport))
    except OSError:
        c.close(); continue
    for x, y in ((c, u), (u, c)):
        threading.Thread(target=pipe, args=(x, y), daemon=True).start()
PY
RELAY=""
relay_up() {
    hl_launch RELAY python3 -I "$relay_py" "$rport" "$aport"
    hl_wait_for 10 listening "$rport"
}
relay_down() {
    [ -n "$RELAY" ] && kill -9 "$RELAY" 2>/dev/null
    RELAY=""
    hl_wait_for 10 not_listening "$rport"
}
relay_up
hl_check "S4 the TCP relay listens on 127.0.0.1:$rport" $?

export SHELL=/bin/sh
export GHOSTTY_ACCOUNT_STORE="$HL_RUNTIME/no-account.dat"
export GHOSTTY_ACCOUNT_KEYRING=off
unset GHOSTTY_RELAY_TOKEN
if [ "${NEGATIVE:-}" = 1 ]; then export GHOZTTY_TEST_ACTIVITY_NO_REBIND=1; fi
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
s5=$?
hl_check "S5 the app serves its socket" $s5
[ $s5 = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

pane_pid() {
    cli +list --json 2>/dev/null | python3 -c '
import json, sys
want, arg = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "")
d = json.load(sys.stdin)["data"]
def leaves(n):
    if n["type"] == "split":
        yield from leaves(n["left"]); yield from leaves(n["right"])
    else:
        yield n["terminal"]
for w in d["windows"]:
    if (w.get("target") or "") != want: continue
    for t in w["tabs"]:
        for l in leaves(t["splits"]):
            if arg == "" or l.get("name") == arg:
                p = l.get("pid") or 0
                if p: print(p); sys.exit(0)
sys.exit(1)
' "$@" 2>/dev/null
}
field() { printf '%s' "$1" | python3 -c '
import json, sys
v = json.load(sys.stdin)
v = v.get("data", v) if isinstance(v, dict) else v
for k in sys.argv[1].split("."):
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else (str(v).lower() if isinstance(v, bool) else v))' "$2" 2>/dev/null; }
pill() { hl_ipc remote-pill "--target=$1" "${2:---op=state}" 2>&1; }
pill_is() { [ "$(field "$(pill "$1")" "$2")" = "$3" ]; }
mon() { hl_ipc activity-monitor "$@" 2>&1; }
mon_is() { [ "$(field "$(mon)" "$1")" = "$2" ]; }
# rows_py <python expr over `rows` and `d`>: true when it holds on the panel.
rows_py() {
    mon | python3 -c '
import json, sys
d = json.load(sys.stdin).get("data", {})
rows = d.get("rows") or []
sys.exit(0 if eval(sys.argv[1]) else 1)' "$1" 2>/dev/null
}
num() { field "$(mon)" "$1"; }

# --- A1: a remote window with two panes ----------------------------------------
cli +new-remote-window --host=127.0.0.1 --port="$rport" --name=rr > /dev/null 2>&1
hl_wait_for 15 pane_pid rr > /dev/null
p_a=$(pane_pid rr)
cli +split --target=rr --name=rr-b > /dev/null 2>&1
hl_wait_for 15 pane_pid rr rr-b > /dev/null
p_b=$(pane_pid rr rr-b)
[ -n "$p_a" ] && [ -n "$p_b" ] && alive "$p_a" && alive "$p_b" && pill_is rr dot_class success
hl_check "A1 a remote window rr with two panes opens through the relay, pill green" $? "a=$p_a b=$p_b pill=$(pill rr)"

# --- A2: the pill opens one panel ----------------------------------------------
mon_is open false
pre=$?
out=$(pill rr --op=click)
hl_wait_for 5 mon_is open true
r2=$?
m=$(mon)
[ $pre = 0 ] && [ $r2 = 0 ] && [ "$(field "$out" last_click)" = activity ] &&
    [ "$(field "$m" count)" = 1 ] && [ "$(field "$m" title)" = "Activity — 127.0.0.1" ] &&
    [ "$(field "$m" machine)" = 127.0.0.1 ] &&
    grep -q "activity monitor: opened for 127.0.0.1 on the window's own connection" "$APP_LOG"
hl_check "A2 a click on the connected pill opens one panel, 'Activity — 127.0.0.1'" $? "pre=$pre out=$out mon=$m"

# --- A3: it samples the far machine --------------------------------------------
sampled() {
    rows_py "d.get(\"samples\",0) >= 2 and d.get(\"empty\") is None and d.get(\"metrics_frames\",0) >= 1 and any(r[\"pid\"] == $p_a for r in rows) and any(r[\"pid\"] == $p_b for r in rows)"
}
hl_wait_for 20 sampled
r3=$?
m=$(mon)
[ $r3 = 0 ] && field "$m" cpu_label | grep -Eq '^CPU [0-9]+%$' &&
    field "$m" mem_label | grep -Eq '^Memory [0-9]+% · .+ of .+$' &&
    field "$m" subline | grep -Eq '^[0-9]+ cores' && [ "$(field "$m" metrics_live)" = true ]
hl_check "A3a the panel samples 127.0.0.1: CPU/Memory readouts, both of rr's shells listed" $? "r=$r3 mon=$(printf '%s' "$m" | head -c 900)"
rows_py "[r[\"pane\"] for r in rows if r[\"pid\"] in ($p_a, $p_b)] and all(r[\"pane\"] for r in rows if r[\"pid\"] in ($p_a, $p_b)) and len({r[\"pane\"] for r in rows if r[\"pid\"] in ($p_a, $p_b)}) == 2 and d[\"attributed\"] >= 2"
hl_check "A3b both shells are attributed to two DIFFERENT pane labels" $? \
    "$(mon | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print([(r["pid"],r["pane"]) for r in d["rows"]][:8], d.get("attributed"))' 2>&1)"

# --- A4: spawned-only, then Show all -------------------------------------------
m=$(mon)
shown=$(printf '%s' "$m" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]["rows"]))')
total=$(field "$m" total)
[ "$(field "$m" show_all)" = false ] && [ "$shown" -lt "$total" ] &&
    [ "$(field "$m" count_label)" = "$shown of $total" ] &&
    field "$m" count_tooltip | grep -q "Ghoztty-spawned"
hl_check "A4a by default only Ghoztty's processes are listed: '$shown of $total'" $? "count=$(field "$m" count_label) tip=$(field "$m" count_tooltip)"
m=$(mon --op=show-all --value=on)
shown2=$(printf '%s' "$m" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]["rows"]))')
[ "$(field "$m" show_all)" = true ] && [ "$shown2" = "$(field "$m" total)" ] &&
    [ "$(field "$m" count_label)" = "$shown2 processes" ]
hl_check "A4b Show all lists every process: '$shown2 processes'" $? "count=$(field "$m" count_label) total=$(field "$m" total)"
mon --op=show-all --value=off > /dev/null

# --- A5: the filter ------------------------------------------------------------
mon --op=filter --value="$p_b" > /dev/null
rows_py "len(rows) >= 1 and all(\"$p_b\" in str(r[\"pid\"]) or \"$p_b\" in r[\"name\"].lower() for r in rows) and any(r[\"pid\"] == $p_b for r in rows)"
hl_check "A5a filtering by $p_b narrows the table to it" $? "$(mon | head -c 600)"
m=$(mon --op=filter --value=zz-no-such-process)
[ "$(field "$m" empty)" = no_match ] && [ "$(field "$m" empty_title)" = "No processes match" ]
hl_check "A5b a filter matching nothing says 'No processes match'" $? "empty=$(field "$m" empty) title=$(field "$m" empty_title)"
mon --op=filter --value= > /dev/null

# --- A6: sorting ---------------------------------------------------------------
m=$(mon --op=sort --value=pid)
[ "$(field "$m" sort)" = pid ] && [ "$(field "$m" ascending)" = true ] &&
    rows_py "[r[\"pid\"] for r in rows] == sorted(r[\"pid\"] for r in rows)"
a6a=$?
m=$(mon --op=sort --value=pid)
[ $a6a = 0 ] && [ "$(field "$m" ascending)" = false ] &&
    rows_py "[r[\"pid\"] for r in rows] == sorted((r[\"pid\"] for r in rows), reverse=True)"
hl_check "A6 a PID header click sorts ascending, a second click descending (default was % CPU)" $? "sort=$(field "$m" sort) asc=$(field "$m" ascending)"

# --- A7: a second click focuses, never duplicates ------------------------------
pill rr --op=click > /dev/null
[ "$(field "$(mon)" count)" = 1 ] && grep -q "activity monitor: already open for 127.0.0.1; focused" "$APP_LOG"
hl_check "A7 a second pill click brings the open panel forward (still one panel)" $?

# --- A8: the reconnect swap ----------------------------------------------------
relay_down
reconnecting() { field "$(pill rr)" status | grep -q Reconnecting; }
hl_wait_for 15 reconnecting
relay_up
back() { pill_is rr status "" && pill_is rr dot_class success; }
hl_wait_for 30 back
r8=$?
f0=$(num metrics_frames)
s0=$(num samples)
following() {
    local f s
    f=$(num metrics_frames); s=$(num samples)
    [ "$(num rebinds)" = 1 ] && [ "$f" -ge $((f0 + 2)) ] && [ "$s" -ge $((s0 + 2)) ] && mon_is empty ""
}
hl_wait_for 20 following
r8b=$?
[ $r8 = 0 ] && [ $r8b = 0 ] && grep -q "activity monitor: 127.0.0.1's connection was swapped; following it" "$APP_LOG" &&
    rows_py "any(r[\"pid\"] == $p_a and r[\"pane\"] for r in rows)"
hl_check "A8 after a reconnect swap the panel follows: metrics frames and samples keep coming, rr's shell still attributed" $? \
    "back=$r8 follow=$r8b rebinds=$(num rebinds) frames=$f0->$(num metrics_frames) samples=$s0->$(num samples) empty=$(num empty)"
[ "${NEGATIVE:-}" = 1 ] && hl_finish "$L"

# --- A9: close ------------------------------------------------------------------
m=$(mon --op=close)
[ "$(field "$m" open)" = false ] && [ "$(field "$m" count)" = 0 ] && grep -q "activity monitor: closed for 127.0.0.1" "$APP_LOG"
hl_check "A9 closing the panel leaves none open" $? "mon=$m"

# --- A10: the link closes under an open panel ----------------------------------
pill rr --op=click > /dev/null
hl_wait_for 10 mon_is open true
cli +close --target=rr > /dev/null 2>&1
unreachable() { mon_is empty unreachable_source && mon_is empty_title "Couldn't connect"; }
hl_wait_for 15 unreachable
r10=$?
m=$(mon)
[ $r10 = 0 ] && [ "$(field "$m" empty_sub)" = "The 127.0.0.1 source is unreachable." ] &&
    grep -q "activity monitor: 127.0.0.1's link closed" "$APP_LOG"
hl_check "A10 when rr's last pane goes, the panel says 'Couldn't connect'" $? "mon=$(printf '%s' "$m" | head -c 500)"
mon --op=close > /dev/null

hl_finish "$L"
