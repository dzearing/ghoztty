#!/usr/bin/env bash
# cli-sidebar-hover-tint.sh - L10g (T3823) acceptance for the pane sidebar's
# hover tint on the GTK debug app (docs/reference/pane-sidebar.md "Rows and
# tiles"; Mac PaneSidebarHover / PaneSidebarHoverTint, win32 T2278):
#
#   - hovering a pane's row tints THAT pane in its own hue: a 10% wash and a
#     2 px 45% rim, faded in (0.12 s) to full;
#   - one pane holds the tint at a time; moving to another row moves it, and
#     neighbours never share a hue;
#   - a window header, a stashed pane's row and the pointer leaving tint
#     nothing;
#   - in the all-windows list another window's pane row tints that pane;
#   - the paint is real: the pane's own render (capture-pane) carries the rim
#     and the wash in the reported colour at the reported strength.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-hover-tint.sh
#
# (-Repo clone, the default, tests the committed HEAD.) Everything runs inside
# the private headless Weston (test/linux/lib/headless.sh), so no window ever
# reaches WSLg or the user's desktop. The harness has no pointer: the debug
# build's `pane-sidebar` IPC seam moves it onto a row (`--hover=<row id>`, the
# motion controller's enter) and reads back `tint` - the pane holding the
# tint as that pane's own state says, not merely what a row asked for.
#
# NEGATIVE=1 never hovers the row, which must FAIL H2 (the harness can see a
# tint that never arrives).
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR HOVER TINT: ALL
# PASS' or '... <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR HOVER TINT"

log=/tmp/cli-sidebar-hover-tint-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "H0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "H0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

fixture="$HL_RUNTIME/sidebar-tint-fixture"
mkdir -p "$fixture/proj"
export SHELL=/bin/sh
export HOME="$fixture"

rm -f "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded \
    --working-directory="$fixture/proj" -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
h0c=$?
hl_check "H0c the app serves its socket" $h0c
[ $h0c = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
# field <target> <python expr over s (the sidebar), r (its rows), p (its pane
# rows), t (its tint or {}), row(id), head(label[, kind])> [seam args...]
field() {
    local tg=$1 e=$2; shift 2
    sb "$tg" "$@" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
s = d.get("sidebar") or {}
r = s.get("rows") or []
p = [x for x in r if x["kind"] in ("terminal", "viewer")]
t = s.get("tint") or {}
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
# hue <index>: the pane's colour on a dark and a light theme, '#rrggbb #rrggbb'
# (Mac PaneSidebarHue: hue 0.58 + i * golden ratio; s 0.42 b 1 dark, s 0.7 b
# 0.62 light) - computed here independently of the app.
hue() {
    python3 -I -c '
import colorsys, sys
i = int(sys.argv[1]); h = (0.58 + i * 0.61803398875) % 1.0
out = []
for s, v in ((0.42, 1.0), (0.7, 0.62)):
    r, g, b = colorsys.hsv_to_rgb(h, s, v)
    out.append("#%02x%02x%02x" % tuple(int(round(c * 255)) for c in (r, g, b)))
print(" ".join(out))
' "$1"
}
# near <#rrggbb> <#rrggbb ...>: 0 when the first is within 2 per channel of
# any of the others (rounding differs between HSB implementations).
near() {
    python3 -I -c '
import sys
def p(x): return [int(x[i:i+2], 16) for i in (1, 3, 5)]
a = p(sys.argv[1])
sys.exit(0 if any(all(abs(u - v) <= 2 for u, v in zip(a, p(b))) for b in sys.argv[2:]) else 1)
' "$@"
}

# ---- 1. a pane's row tints its pane -----------------------------------------
cli +new-window --target=wa --title=wa > /dev/null 2>&1
hl_wait_for 15 is wa 's["mode"]' expanded
[ "$(field wa 's["all_windows"]')" = True ] && sb wa --click=scope > /dev/null
cli +split --target=wa --name=b > /dev/null 2>&1
hl_wait_for 10 lst_is 'len(ids("wa"))' 2
ids=$(lst '" ".join(ids("wa"))'); a=${ids% *}; b=${ids#* }
hl_wait_for 10 is wa 'len(p)' 2
is wa 's.get("tint")' None
hl_check "H1 at rest no pane is tinted" $? "$(sb wa)"

hover=$a
[ "${NEGATIVE:-0}" = 1 ] && hover=nobody
field wa 'None' "--hover=$hover" > /dev/null
is wa 't.get("pane")' "$a"
hl_check "H2 the pointer over a pane's row tints that pane" $? "$(sb wa)"
ia=$(field wa 't.get("index")'); ra=$(field wa 't.get("rgb")')
near "$ra" $(hue "$ia")
hl_check "H3 in its own hue, by its place in the tree (index $ia: $ra; want one of $(hue "$ia"))" $?
hl_wait_for 5 is wa 't.get("alpha")' 255
hl_check "H4 faded in to full" $? "$(sb wa)"

# The paint: the pane's own render, untinted vs tinted, at a rim pixel (2 px
# in from the left edge, half way down) and a wash pixel (the middle of the
# bottom row band, away from the prompt). Expected = base over the tint.
shot_on="$HL_RUNTIME/tint-on.png"; shot_off="$HL_RUNTIME/tint-off.png"
hl_screenshot "$a" "$shot_on" > /dev/null
s1=$?
field wa 'None' "--hover=" > /dev/null
hl_wait_for 5 is wa 's.get("tint")' None
sleep 0.4   # the 0.2 s fade out has to land before the untinted frame
hl_screenshot "$a" "$shot_off" > /dev/null
s2=$?
hl_check "H5 the pane captures, tinted and not" $(( s1 | s2 ))
dims=$(hl_png_stats "$shot_on" | sed -E 's/^w=([0-9]+) h=([0-9]+).*/\1 \2/')
pw=${dims% *}; ph=${dims#* }
on=$(hl_png_pixel "$shot_on" 1 $((ph / 2)) $((pw / 2)) $((ph - 30)) | tr '\n' ' ')
off=$(hl_png_pixel "$shot_off" 1 $((ph / 2)) $((pw / 2)) $((ph - 30)) | tr '\n' ' ')
python3 -I -c '
import sys
on = [int(v) for v in sys.argv[1].split()]; off = [int(v) for v in sys.argv[2].split()]
hue = [int(sys.argv[3][i:i+2], 16) for i in (1, 3, 5)]
rim_a = 0.45 + 0.1 * (1 - 0.45)  # the rim stroked over the wash
ok = True
for k, a in ((0, rim_a), (3, 0.1)):
    for c in range(3):
        want = off[k + c] * (1 - a) + hue[c] * a
        if abs(on[k + c] - want) > 10: ok = False
    if on[k:k + 3] == off[k:k + 3]: ok = False
sys.exit(0 if ok else 1)
' "$on" "$off" "$ra"
hl_check "H6 the render carries the 45% rim and the 10% wash in that hue" $? "on=[$on] off=[$off] hue=$ra ${pw}x${ph}"

# ---- 2. one pane at a time --------------------------------------------------
field wa 'None' "--hover=$a" > /dev/null
field wa 'None' "--hover=$b" > /dev/null
is wa 't.get("pane")' "$b"
hl_check "H7 moving to another row moves the tint to its pane" $? "$(sb wa)"
rb=$(field wa 't.get("rgb")')
[ -n "$rb" ] && [ "$rb" != "$ra" ]
hl_check "H8 neighbours never share a hue ($ra vs $rb)" $?
grep -q "pane sidebar hover tint off pane=$a" "$APP_LOG"
hl_check "H9 and the pane that had it let go" $?

# ---- 3. what tints nothing --------------------------------------------------
kwa=$(field wa 'head("wa")["pane"]')
field wa 'None' "--hover=$kwa" > /dev/null
is wa 's.get("tint")' None
hl_check "H10 a window header tints nothing" $? "$(sb wa)"
field wa 'None' "--hover=" > /dev/null
sb wa "--click=tool:stash:$b" > /dev/null
hl_wait_for 10 is wa 'row("'"$b"'").get("stashed")' True
field wa 'None' "--hover=$b" > /dev/null
is wa 's.get("tint")' None
hl_check "H11 a stashed pane's row tints nothing (no card to wash)" $? "$(sb wa)"
field wa 'None' "--hover=" > /dev/null
sb wa "--click=tool:restore:$b" > /dev/null
hl_wait_for 10 is wa 'row("'"$b"'").get("stashed")' False

# ---- 4. another window's pane, from the all-windows list --------------------
cli +new-window --target=wb --title=wb > /dev/null 2>&1
hl_wait_for 15 lst_is '"wb" in W' True
pb=$(lst 'ids("wb")[0]')
sb wa --click=scope > /dev/null
hl_wait_for 10 is wa 's["all_windows"]' True
kb=$(field wa 'head("wb")["pane"]')
[ "$(field wa 'head("wb")["folded"]')" = True ] && sb wa "--click=fold:$kb" > /dev/null
hl_wait_for 10 is wa 'bool(row("'"$pb"'"))' True
field wa 'None' "--hover=$pb" > /dev/null
is wa 't.get("pane")' "$pb"
hl_check "H12 another window's pane row tints that window's pane" $? "$(sb wa)"
is wb 't.get("pane")' "$pb"
hl_check "H13 one tint for every window: wb's own sidebar reports it too" $? "$(sb wb)"
field wa 'None' "--hover=" > /dev/null
is wa 's.get("tint")' None
hl_check "H14 the pointer leaving the list lets it go" $? "$(sb wa)"

grep -q "pane sidebar hover tint pane=$a index=" "$APP_LOG"
hl_check "H15 each tint is logged with its pane, index and colour" $?

hl_finish "$L"
