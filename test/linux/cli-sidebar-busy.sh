#!/usr/bin/env bash
# cli-sidebar-busy.sh - L10h (T3824) acceptance for the pane sidebar's busy
# sheen on the GTK debug app (docs/reference/pane-sidebar.md "Activity"; Mac
# PaneView.isWorking, PaneSidebarBusySheen, PaneSidebarWindowActivity; win32
# T2279 / T2447):
#
#   - a pane is busy while a program in it reports progress (OSC 9;4), and
#     its row sheens; a remove, or 15 s with no renewal, ends it;
#   - a pane is busy while its activity state says so (+set-state busy);
#   - a window rolls its panes' busy up, stashed ones included: its header
#     sheens only while folded, its all-windows rail tile always;
#   - a pane that is not working never sheens beside one that is.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-busy.sh
#
# (-Repo clone, the default, tests the committed HEAD.) Everything runs inside
# the private headless Weston (test/linux/lib/headless.sh), so no window ever
# reaches WSLg or the user's desktop. The debug build's `pane-sidebar` IPC seam
# reads each row's `working` (the pane's own state, a window's roll-up) and
# `busy` (its pill carries the sheen's style class now).
#
# NEGATIVE=1 sends a REMOVE where the busy report should go, which must FAIL
# B2 (the harness can see a sheen that never arrives).
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR BUSY: ALL PASS' or
# '... <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR BUSY"

log=/tmp/cli-sidebar-busy-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "B0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "B0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

fixture="$HL_RUNTIME/sidebar-busy-fixture"
mkdir -p "$fixture/proj"
export SHELL=/bin/sh
export HOME="$fixture"
# The OSC 9;4 report, from a file so no quoting stands between the test and
# the escape: osc94 <state> [<progress>].
cat > "$fixture/osc94.sh" <<'SH'
if [ -n "${2:-}" ]; then printf '\033]9;4;%s;%s\007' "$1" "$2"; else printf '\033]9;4;%s\007' "$1"; fi
SH

rm -f "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded \
    --working-directory="$fixture/proj" -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
b0c=$?
hl_check "B0c the app serves its socket" $b0c
[ $b0c = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
# field <target> <python expr over s (the sidebar), r (its rows), p (its pane
# rows), row(id), head(label[, kind])> [seam args...]
field() {
    local tg=$1 e=$2; shift 2
    sb "$tg" "$@" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
s = d.get("sidebar") or {}
r = s.get("rows") or []
p = [x for x in r if x["kind"] in ("terminal", "viewer")]
def row(i):
    return next((x for x in r if x["pane"] == i), {})
def head(label, kind="window"):
    return next((x for x in r if x["label"] == label and x["kind"] == kind), {})
print(eval(sys.argv[1]))
' "$e" 2>/dev/null
}
is() { [ "$(field "$1" "$2")" = "$3" ]; }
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
def panes(t):
    w = W.get(t)
    if not w: return []
    tab = next((x for x in w["tabs"] if x.get("selected")), w["tabs"][0])
    return list(leaves(tab["splits"]))
def ids(t): return [l["id"] for l in panes(t)]
print(eval(sys.argv[1]))
' "$1" 2>/dev/null
}
lst_is() { [ "$(lst "$1")" = "$2" ]; }
osc() { local pane=$1; shift; cli +send-keys "--target=$pane" "sh $fixture/osc94.sh $*" Enter > /dev/null 2>&1; }
# rowstate <target> <row id>: '<working> <busy>'
rowstate() { field "$1" 'str(row("'"$2"'").get("working")) + " " + str(row("'"$2"'").get("busy"))'; }
rs_is() { [ "$(rowstate "$1" "$2")" = "$3" ]; }
headstate() { field "$1" 'str(head("'"$2"'").get("working")) + " " + str(head("'"$2"'").get("busy"))'; }
hs_is() { [ "$(headstate "$1" "$2")" = "$3" ]; }

# ---- 1. a progress report makes a pane busy ----------------------------------
cli +new-window --target=wa --title=wa > /dev/null 2>&1
hl_wait_for 15 is wa 's["mode"]' expanded
[ "$(field wa 's["all_windows"]')" = True ] && sb wa --click=scope > /dev/null
cli +split --target=wa --name=b > /dev/null 2>&1
hl_wait_for 10 lst_is 'len(ids("wa"))' 2
ids=$(lst '" ".join(ids("wa"))'); a=${ids% *}; b=${ids#* }
hl_wait_for 10 is wa 'len(p)' 2
# Let both shells reach their prompt before typing into them.
sleep 1
is wa '[x.get("busy") for x in p]' '[False, False]'
hl_check "B1 at rest no row sheens" $? "$(sb wa)"

if [ "${NEGATIVE:-0}" = 1 ]; then osc "$a" 0; else osc "$a" 3; fi
hl_wait_for 10 rs_is wa "$a" "True True"
hl_check "B2 an indeterminate OSC 9;4 makes the pane busy and its row sheens" $? "$(rowstate wa "$a")"
rs_is wa "$b" "False False"
hl_check "B3 the pane beside it, not working, does not" $? "$(rowstate wa "$b")"
grep -q "pane busy=true pane=$a" "$APP_LOG"
hl_check "B4 the change is logged with the pane" $?

# ---- 2. a window rolls its panes up -----------------------------------------
hs_is wa wa "True False"
hl_check "B5 the window header, open, is working but does not sheen" $? "$(headstate wa wa)"
kwa=$(field wa 'head("wa")["pane"]')
sb wa "--click=fold:$kwa" > /dev/null
hl_wait_for 10 hs_is wa wa "True True"
hl_check "B6 folded, the header sheens with its panes' busy" $? "$(headstate wa wa)"
sb wa "--click=fold:$kwa" > /dev/null
hl_wait_for 10 hs_is wa wa "True False"

# ---- 3. a remove ends it ----------------------------------------------------
osc "$a" 0
hl_wait_for 10 rs_is wa "$a" "False False"
hl_check "B7 an OSC 9;4 remove ends it" $? "$(rowstate wa "$a")"
hs_is wa wa "False False"
hl_check "B8 and the window is idle again" $? "$(headstate wa wa)"

# ---- 4. the activity state --------------------------------------------------
cli +set-state "--target=$b" --state=busy > /dev/null 2>&1
hl_wait_for 10 rs_is wa "$b" "True True"
hl_check "B9 +set-state busy makes the pane busy" $? "$(rowstate wa "$b")"
cli +set-state "--target=$b" --state=needs_input > /dev/null 2>&1
hl_wait_for 10 rs_is wa "$b" "False False"
hl_check "B10 a question is not work" $? "$(rowstate wa "$b")"
cli +set-state "--target=$b" --state=busy > /dev/null 2>&1
hl_wait_for 10 rs_is wa "$b" "True True"

# ---- 5. a stashed pane still rolls up ---------------------------------------
sb wa "--click=tool:stash:$b" > /dev/null
hl_wait_for 10 is wa 'row("'"$b"'").get("stashed")' True
sb wa "--click=fold:$kwa" > /dev/null
hl_wait_for 10 hs_is wa wa "True True"
hl_check "B11 a busy stashed pane keeps its folded window busy" $? "$(headstate wa wa)"
sb wa "--click=fold:$kwa" > /dev/null
sb wa "--click=tool:restore:$b" > /dev/null
hl_wait_for 10 is wa 'row("'"$b"'").get("stashed")' False
cli +set-state "--target=$b" --state=idle > /dev/null 2>&1
hl_wait_for 10 rs_is wa "$b" "False False"

# ---- 6. the all-windows rail tile -------------------------------------------
cli +new-window --target=wb --title=wb > /dev/null 2>&1
hl_wait_for 15 lst_is '"wb" in W' True
sb wa --click=scope > /dev/null
hl_wait_for 10 is wa 's["all_windows"]' True
sb wa --click=toggle > /dev/null
hl_wait_for 10 is wa 's["mode"]' mini
osc "$a" 1 40
tile() { field wa 'str(next((x.get("working"), x.get("busy")) for x in r if x["kind"] == "tile" and x["label"] == "'"$1"'"))'; }
tile_is() { [ "$(tile "$1")" = "$2" ]; }
hl_wait_for 10 tile_is wa "(True, True)"
hl_check "B12 a busy window's rail tile sheens" $? "$(tile wa)"
tile_is wb "(False, False)"
hl_check "B13 an idle window's tile does not" $? "$(tile wb)"
sb wa --click=toggle > /dev/null
sb wa --click=scope > /dev/null
hl_wait_for 10 is wa 's["mode"]' expanded

# ---- 7. a report that is not renewed lapses ---------------------------------
rs_is wa "$a" "True True"
hl_check "B14 a percentage report is work too" $? "$(rowstate wa "$a")"
hl_wait_for 22 rs_is wa "$a" "False False"
hl_check "B15 15 s with no renewal and the pane is idle again" $? "$(rowstate wa "$a")"

hl_finish "$L"
