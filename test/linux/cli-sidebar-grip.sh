#!/usr/bin/env bash
# cli-sidebar-grip.sh - L10i (T3825) acceptance for the pane sidebar's edge
# grip on the GTK debug app (docs/reference/pane-sidebar.md "Modes"; Mac
# 543489bca edgeGrip/edgeDrag, SidePanelResizeHandle.gutterBar; win32 T1846 /
# T2299):
#
#   - the gutter right of the card is a grip in both modes, 7 px wide, right
#     against the card, with a gutter bar that lights half on hover and full
#     while dragged;
#   - dragging it resizes the panel between 180 and 380;
#   - pushed under 120 the panel tucks into the rail; the rail pulled past 180
#     comes out as the panel - both within one drag;
#   - the width is every window's, and it is kept in the flags file.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-grip.sh
#
# (-Repo clone, the default, tests the committed HEAD.) Everything runs inside
# the private headless Weston (test/linux/lib/headless.sh), so no window ever
# reaches WSLg or the user's desktop. The harness has no seat to press a
# pointer on the grip, so the debug build's `pane-sidebar` IPC seam drives the
# live drag's own calls: `--grip=<dx>[,<dx>...]` (one drag, stepped to each dx,
# let go at the last) and `--grip-hover=on|off`; the reply's `grip` reads the
# widgets back.
#
# NEGATIVE=1 drags the grip by 0 where it should drag by 60, which must FAIL
# G4 (the harness can see a width that never moves).
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR GRIP: ALL PASS' or
# '... <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR GRIP"

log=/tmp/cli-sidebar-grip-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "G0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "G0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

fixture="$HL_RUNTIME/sidebar-grip-fixture"
mkdir -p "$fixture/proj"
export SHELL=/bin/sh
export HOME="$fixture"
prefs="$XDG_CONFIG_HOME/ghoztty/pane-sidebar-debug"
rm -f "$prefs"

rm -f "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded \
    --working-directory="$fixture/proj" -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
g0c=$?
hl_check "G0c the app serves its socket" $g0c
[ $g0c = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
# field <target> <python expr over s (the sidebar), g (its grip)> [seam args...]
field() {
    local tg=$1 e=$2; shift 2
    sb "$tg" "$@" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
s = d.get("sidebar") or {}
g = s.get("grip") or {}
print(eval(sys.argv[1]))
' "$e" 2>/dev/null
}
is() { [ "$(field "$1" "$2")" = "$3" ]; }
# Drawn geometry lands a frame after a resize: read it with --layout (no
# redraw) until it settles.
geo_is() { [ "$(field "$1" "$2" --layout)" = "$3" ]; }
grip() { field "$1" 'g'; }
drag() { local t=$1; shift; sb "$t" "--grip=$1" > /dev/null; }

# Two windows: the width is every window's.
cli +new-window --target=wa --title=wa > /dev/null 2>&1
hl_wait_for 15 is wa 's["mode"]' expanded
cli +new-window --target=wb --title=wb > /dev/null 2>&1
hl_wait_for 15 is wb 's["mode"]' expanded

# ---- 1. the grip is there, right against the card ---------------------------
hl_wait_for 10 geo_is wa '(g["shown"], g["w"], g["x"] == g["card_right"], g["card_w"])' "(True, 7, True, 240)"
hl_check "G1 expanded at 240, the grip is shown, 7 px, right against the card" $? "$(grip wa)"
is wa '(g["bar"], g["bar_opacity"])' "('none', 0.0)"
hl_check "G2 at rest the grip's gutter bar is out" $? "$(grip wa)"
is wa '(g["bar"], g["bar_opacity"])' "('hover', 0.5)" --grip-hover=on
hl_check "G3 the pointer over the grip lights its bar half" $? "$(grip wa)"
sb wa --grip-hover=off > /dev/null

# ---- 2. it resizes the panel, and every window follows ----------------------
if [ "${NEGATIVE:-0}" = 1 ]; then drag wa 0; else drag wa 60; fi
hl_wait_for 10 geo_is wa '(s["mode"], s["width"], g["card_w"])' "('expanded', 300, 300)"
hl_check "G4 dragged 60 right the panel is 300 wide" $? "$(grip wa)"
hl_wait_for 10 geo_is wb '(s["mode"], s["width"], g["card_w"])' "('expanded', 300, 300)"
hl_check "G5 and the other window's panel is too" $? "$(field wb 's["width"]') $(grip wb)"
is wa '(g["dragging"], g["bar"])' "(False, 'none')"
hl_check "G6 let go, the drag and its bar are over" $? "$(grip wa)"
hl_wait_for 5 grep -q "pane sidebar edge drag end expanded=true width=300 saved" "$APP_LOG"
hl_check "G7 the drag's end is logged with the width" $?
hl_wait_for 5 sh -c "[ \"\$(cut -d' ' -f3 '$prefs' 2>/dev/null)\" = 300 ]"
hl_check "G8 the width is kept in the flags file" $? "$(cat "$prefs" 2>/dev/null)"

# ---- 3. the bounds -----------------------------------------------------------
drag wa 9000
hl_wait_for 10 is wa 's["width"]' 380
hl_check "G9 dragged far right it stops at 380" $? "$(grip wa)"
drag wa -250
hl_wait_for 10 is wa '(s["mode"], s["width"])' "('expanded', 180)"
hl_check "G10 pushed to 130 it stops at 180, still the panel" $? "$(grip wa)"

# ---- 4. tucking into the rail, and out again --------------------------------
drag wa -70
hl_wait_for 10 is wa '(s["mode"], s["expanded"])' "('mini', False)"
hl_check "G11 pushed under 120 the panel tucks into the rail" $? "$(field wa 's["mode"]') $(grip wa)"
hl_wait_for 10 is wb 's["mode"]' mini
hl_check "G12 in every window" $? "$(field wb 's["mode"]')"
grep -q "pane sidebar flags expanded=false hidden=false cause=edge drag" "$APP_LOG"
hl_check "G13 the mode change is logged with its cause" $?
is wa 'g["shown"]' True
hl_check "G14 the rail has the grip too" $? "$(grip wa)"
hl_wait_for 10 geo_is wa 'g["x"] == g["card_right"]' True
hl_check "G15 right against the rail's card" $? "$(grip wa)"
drag wa 200
hl_wait_for 10 is wa '(s["mode"], s["expanded"])' "('expanded', True)"
hl_check "G16 the rail pulled past 180 comes out as the panel" $? "$(grip wa)"
w=$(field wa 's["width"]')
[ "$w" -ge 180 ] && [ "$w" -le 380 ]
hl_check "G17 at the width the pointer asked for, in bounds" $? "width=$w"

# ---- 5. both ways in one drag ------------------------------------------------
drag wa -200
hl_wait_for 10 is wa 's["mode"]' mini
drag wa "200,10"
hl_wait_for 10 is wa '(s["mode"], g["dragging"])' "('mini', False)"
hl_check "G18 out and back in within one drag ends in the rail" $? "$(field wa 's["mode"]') $(grip wa)"
drag wa "200,-10,220"
hl_wait_for 10 is wa 's["mode"]' expanded
hl_check "G19 and in and out again ends as the panel" $? "$(field wa 's["mode"]')"

hl_finish "$L"
