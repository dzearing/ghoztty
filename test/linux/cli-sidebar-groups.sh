#!/usr/bin/env bash
# cli-sidebar-groups.sh - L10e (T3608) acceptance for editing groups from the
# GTK pane sidebar's all-windows list (docs/reference/pane-sidebar.md "All
# windows"):
#
#   - a window row's right-click menu: Create Group..., Move to Group (the
#     other groups, only when there is one) and Remove from Group (grouped
#     windows only);
#   - Move to Group retitles the window `<group>: <its name>` and it lists
#     under that group; Remove from Group puts its own name back;
#   - Create Group... opens an empty in-place field (placeholder "Group
#     name") where the row's name was; Return makes the window `<typed>:
#     <name>`, Escape or nothing typed changes nothing, and a name that could
#     not head a group (a `: ` of its own) changes nothing;
#   - the field keeps what was typed across a redraw;
#   - the Ungrouped header's pencil (first of its buttons) opens the same
#     field, and Return names every lone window as that group;
#   - a title the sidebar pinned is the user's (T3702): a script's +rename
#     of that window is refused naming it - whether the pin is the window's
#     own or its tab's - while a script's own title is still renamed;
#   - Change Window Title (T3837, the main menu item, through the debug
#     `title-dialog` seam) edits the WINDOW pin: it holds the pin up, OK pins
#     what was typed as the user's, an emptied field clears it so +rename
#     works again, and Cancel changes nothing.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-groups.sh
#
# (-Repo clone, the default, tests the committed HEAD.) Everything runs inside
# the private headless Weston (test/linux/lib/headless.sh), so no window ever
# reaches WSLg or the user's desktop. The harness has no pointer: the debug
# build's `pane-sidebar` IPC seam (IpcHandlers.zig) pops a row's menu
# (`--menu`), picks from it (`--menu-pick`), types into the field (`--edit`)
# and presses Return or Escape in it (`--edit-key`), through the live
# widgets' own code.
#
# NEGATIVE=1 never presses Return after typing the new group's name, which
# must FAIL G9 (and G17-G18, which rename the window that was to be grouped).
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR GROUPS: ALL PASS' or
# 'CLI SIDEBAR GROUPS: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR GROUPS"

log=/tmp/cli-sidebar-groups-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "G0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "G0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

fixture="$HL_RUNTIME/sidebar-groups-fixture"
mkdir -p "$fixture/proj"
export SHELL=/bin/sh
export HOME="$fixture"

rm -f "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded \
    --working-directory="$fixture/proj" -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
g0c=$?
hl_check "G0c the app serves its socket" $g0c
[ $g0c = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

# sb <target> [seam args...]: the seam's report for that target's window.
sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
# field <target> <python expr over s (the sidebar), r (its rows), row(id),
# head(label[, kind]), heads(kind), m (the menu or {}) and e (the field or
# {})> [seam args...]
field() {
    local t=$1 e=$2; shift 2
    sb "$t" "$@" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
s = d.get("sidebar") or {}
r = s.get("rows") or []
m = s.get("menu") or {}
e = s.get("editing") or {}
def row(i):
    return next((x for x in r if x["pane"] == i), {})
def head(label, kind="window"):
    return next((x for x in r if x["label"] == label and x["kind"] == kind), {})
def heads(kind):
    return [x["label"] for x in r if x["kind"] == kind]
def under(label):
    # The project header a window row is listed under (None: ungrouped).
    p = None
    for x in r:
        if x["kind"] == "project": p = x["label"]
        elif x["kind"] == "ungrouped": p = None
        elif x["kind"] == "window" and x["label"] == label: return p
    return "missing"
print(eval(sys.argv[1]))
' "$e" 2>/dev/null
}
is() { [ "$(field "$1" "$2")" = "$3" ]; }
# isa <target> <expr> <want> [seam args...]: is, after those seam args.
isa() { local t=$1 x=$2 w=$3; shift 3; [ "$(field "$t" "$x" "$@")" = "$w" ]; }
# lst <python expr over W (windows by target) and T (every window's title)>
lst() {
    cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
W = {(w.get("target") or ""): w for w in d["windows"]}
T = [w.get("title") or "" for w in d["windows"]]
print(eval(sys.argv[1]))
' "$1" 2>/dev/null
}
lst_is() { [ "$(lst "$1")" = "$2" ]; }

# ---- 0. three windows: two lone, one grouped ---------------------------------
cli +new-window --target=wa --title=wa > /dev/null 2>&1
cli +new-window --target=wb --title=wb > /dev/null 2>&1
cli +new-window --target=p1 --title="grp: one" > /dev/null 2>&1
hl_wait_for 15 lst_is 'all(t in W for t in ("wa", "wb", "p1"))' True
[ "$(field wa 's["all_windows"]')" = True ] || sb wa --click=scope > /dev/null
hl_wait_for 10 is wa '(s["all_windows"], under("wb"), under("one"))' "(True, None, 'grp')"
hl_check "G1 all windows lists wb ungrouped and 'grp: one' under grp" $? "$(sb wa)"
kb=$(field wa 'head("wb")["pane"]')
k1=$(field wa 'head("one")["pane"]')

# ---- 1. the menu ---------------------------------------------------------------
isa wa '(m.get("row"), m.get("items"), m.get("groups"))' "('$kb', ['Create Group…', 'Move to Group'], ['grp'])" "--menu=$kb"
hl_check "G2 a lone window's menu: Create Group..., Move to Group with the one group, no Remove" $? "$(sb wa)"
isa wa '(m.get("items"), m.get("groups"))' "(['Create Group…', 'Remove from Group'], [])" "--menu=$k1"
hl_check "G3 a grouped window's: no Move (its own group is the only one), and Remove from Group" $? "$(sb wa)"
grep -q 'pane sidebar window menu open title=grp: one groups=0 remove=true' "$APP_LOG"
hl_check "G3b the live menu was popped (logged)" $? "$(grep -a 'window menu' "$APP_LOG" | tail -3 | tr '\n' ' ')"

# ---- 2. Move to Group, Remove from Group -------------------------------------
sb wa "--menu=$kb" --menu-pick=move:grp > /dev/null
hl_wait_for 10 lst_is '"grp: wb" in T' True
hl_check "G4 Move to Group retitles the window <group>: <its name>" $? "$(lst 'T')"
hl_wait_for 10 is wa 'under("wb")' grp
hl_check "G5 and it lists under that group" $? "$(sb wa)"
isa wa 'm.get("items")' "['Create Group…', 'Remove from Group']" "--menu=$kb"
hl_check "G6 its menu now offers Remove from Group" $? "$(sb wa)"
sb wa --menu-pick=remove > /dev/null
hl_wait_for 10 lst_is '("wb" in T, "grp: wb" in T)' "(True, False)"
hl_check "G7 Remove from Group puts its own name back" $? "$(lst 'T')"
hl_wait_for 10 is wa 'under("wb")' None
hl_check "G7b back among the ungrouped windows" $? "$(sb wa)"

# ---- 3. Create Group... and its field -----------------------------------------
sb wa "--menu=$kb" --menu-pick=create > /dev/null
is wa '(e.get("row"), e.get("purpose"), e.get("placeholder"), e.get("text"), e.get("shown"))' "('$kb', 'create_group', 'Group name', '', True)"
hl_check "G8 Create Group... opens an empty field with the placeholder, in the row" $? "$(sb wa)"
hl_wait_for 5 is wa 'e.get("focused")' True
hl_check "G8b the field takes the caret" $? "$(sb wa)"
sb wa --edit=newg > /dev/null
hl_wait_for 10 is wa '(e.get("text"), e.get("shown"))' "('newg', True)"
hl_check "G8c it keeps what was typed across a redraw" $? "$(sb wa)"
[ "${NEGATIVE:-0}" = 1 ] || sb wa --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '"newg: wb" in T' True
hl_check "G9 Return makes the window <typed>: <its name>" $? "$(lst 'T')"
hl_wait_for 10 is wa '(under("wb"), e == {})' "('newg', True)"
hl_check "G9b under the new group, and the field is gone" $? "$(sb wa)"
[ "${NEGATIVE:-0}" = 1 ] && sb wa --edit-key=escape > /dev/null

ka=$(field wa 'head("wa")["pane"]')
sb wa "--menu=$ka" --menu-pick=create > /dev/null
sb wa --edit=zzz > /dev/null
sb wa --edit-key=escape > /dev/null
hl_wait_for 10 is wa 'e == {}' True
lst_is '"wa" in T' True
hl_check "G10 Escape closes the field and changes nothing" $? "$(lst 'T') $(sb wa)"
sb wa "--menu=$ka" --menu-pick=create > /dev/null
sb wa --edit-key=enter > /dev/null
hl_wait_for 10 is wa 'e == {}' True
lst_is '"wa" in T' True
hl_check "G11 Return with nothing typed changes nothing" $? "$(lst 'T')"
sb wa "--menu=$ka" --menu-pick=create > /dev/null
sb wa "--edit=a: b" --edit-key=enter > /dev/null
hl_wait_for 10 is wa 'e == {}' True
lst_is '"wa" in T' True
hl_check "G12 a name with a ': ' of its own cannot head a group: nothing changes" $? "$(lst 'T')"
grep -q 'pane sidebar window group unchanged: not a group name' "$APP_LOG"
hl_check "G12b and the refusal is logged" $?

# ---- 4. the Ungrouped header's pencil ------------------------------------------
hl_wait_for 10 is wa 'row("ungrouped").get("tools")' "['rename', 'add', 'close']"
hl_check "G13 the Ungrouped header offers the pencil first, then + and x" $? "$(sb wa)"
lone=$(field wa 'sorted(x["label"] for x in r if x["kind"] == "window" and under(x["label"]) is None)')
sb wa --click=tool:rename:ungrouped > /dev/null
is wa '(e.get("row"), e.get("purpose"), e.get("placeholder"), e.get("text"))' "('ungrouped', 'ungrouped', 'Group name', '')"
hl_check "G14 its pencil opens the empty Group name field" $? "$(sb wa)"
sb wa --edit=team --edit-key=enter > /dev/null
hl_wait_for 10 is wa '("ungrouped" in [x["kind"] for x in r], sorted(x["label"] for x in r if x["kind"] == "window" and under(x["label"]) == "team"))' "(False, $lone)"
hl_check "G15 Return names every lone window as that group, and the Ungrouped header goes" $? "lone=$lone $(sb wa)"
hl_wait_for 10 lst_is '"team: wa" in T' True
hl_check "G16 each retitled <group>: <its title>" $? "$(lst 'T')"
grep -q 'pane sidebar ungrouped grouped windows=' "$APP_LOG"
hl_check "G16b logged" $?

# ---- 5. a title the sidebar pinned is the user's (T3702) -----------------------
# wb carried a script's window-wide pin (+new-window --title), so Create
# Group rewrote THAT pin, as the user's.
out=$(cli +rename --target=wb --title=scripted 2>&1); rc=$?
[ $rc != 0 ] && printf '%s' "$out" | grep -q "was renamed by the user ('newg: wb')"
hl_check "G17 +rename of a window the user grouped (window pin) is refused, naming its title" $? "rc=$rc out=$out"
lst_is '("newg: wb" in T, "scripted" in T, W["wb"].get("title_set_by_user"))' "(True, False, True)"
hl_check "G18 its title stays, and +list says the user set it" $? "$(lst '[(t, w.get("title"), w.get("title_set_by_user")) for t, w in W.items()]')"
# The launch window had no window pin: the Ungrouped pencil pinned its TAB.
lw=$(lst '[t for t, w in W.items() if (w.get("title") or "").startswith("team: ") and t != "wa"][0]')
lt=$(lst "W['$lw']['title']")
out=$(cli +rename --target="$lw" --title=scripted 2>&1); rc=$?
[ -n "$lw" ] && [ $rc != 0 ] && printf '%s' "$out" | grep -q "was renamed by the user ('$lt')"
hl_check "G19 +rename of a window whose tab the user grouped is refused, naming the tab's title" $? "lw=$lw lt=$lt rc=$rc out=$out"
lst_is "(W['$lw']['title'], W['$lw'].get('title_set_by_user'))" "('$lt', False)"
hl_check "G19b its title stays (the window itself carries no pin)" $? "$(lst "W.get('$lw')")"
grep -q "IPC rename kept the user's title=$lt" "$APP_LOG"
hl_check "G19c the refusal is logged" $? "$(grep -a 'IPC rename' "$APP_LOG" | tail -3 | tr '\n' ' ')"
# Positive control: p1's title is still the script's own, so it renames.
out=$(cli +rename --target=p1 --title=scripted 2>&1); rc=$?
hl_wait_for 10 lst_is '(W["p1"]["title"], W["p1"].get("title_set_by_user"))' "('scripted', False)"
hl_check "G20 a script's own title is still renamed by a script" $? "rc=$rc out=$out $(lst 'W.get("p1")')"

# ---- 6. Change Window Title edits the window pin (T3837) -----------------------
# Mac `promptWindowTitle`: the prompt holds the window-wide pin, OK pins what
# was typed as the user's, and an emptied field clears it, after which a
# script's +rename goes through again. Before T3837 GTK opened the TAB's
# prompt here, so the user could never change or clear wb's pin.
# td <target> <python expr over d (the seam's reply)> [seam args...]
td() {
    local t=$1 x=$2; shift 2
    hl_ipc title-dialog "--target=$t" "$@" 2>/dev/null | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
print(eval(sys.argv[1]))
' "$x" 2>/dev/null
}
td_is() { [ "$(td "$1" "$2")" = "$3" ]; }
wtitle='Change Window Title…'
mm=$(hl_ipc main-menu --target=wb 2>/dev/null)
printf '%s' "$mm" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
sys.exit(0 if any(i["label"] == sys.argv[1] and i["action"] == "win.prompt-window-title" and i.get("enabled") is not False for i in d["items"]) else 1)
' "$wtitle"
hl_check "G21 the main menu offers Change Window Title..., enabled" $? "$mm"
hl_ipc main-menu --target=wb "--activate=$wtitle" > /dev/null 2>&1
hl_wait_for 10 td_is wb '(d.get("open"), d.get("target"), d.get("heading"), d.get("text"))' "(True, 'window', 'Change Window Title', 'newg: wb')"
hl_check "G22 it opens the WINDOW's prompt, holding the user's window pin" $? "$(td wb 'd')"
grep -q 'window title prompt opened pinned=newg: wb' "$APP_LOG"
hl_check "G22b the window prompt's opening is logged" $? "$(grep -a 'window title prompt' "$APP_LOG" | tail -3 | tr '\n' ' ')"
td wb 'd' --text= > /dev/null
td wb 'd' --answer=ok > /dev/null
hl_wait_for 10 lst_is '("newg: wb" in T, bool(W["wb"].get("title_set_by_user")))' "(False, False)"
hl_check "G23 OK on an emptied field clears the pin: the title goes, and it is nobody's" $? "$(lst 'W.get("wb")')"
hl_wait_for 10 td_is wb 'd.get("open")' False
hl_check "G23b and the prompt is gone" $? "$(td wb 'd')"
hl_wait_for 10 is wa '"newg" in heads("project")' False
hl_check "G23c the sidebar's newg group goes with it (wb was its only window)" $? "$(sb wa)"
out=$(cli +rename --target=wb --title=scripted 2>&1); rc=$?
hl_wait_for 10 lst_is '(W["wb"]["title"], bool(W["wb"].get("title_set_by_user")))' "('scripted', False)"
hl_check "G24 once the user cleared it, a script's +rename goes through again" $? "rc=$rc out=$out $(lst 'W.get("wb")')"
hl_ipc main-menu --target=wb "--activate=$wtitle" > /dev/null 2>&1
hl_wait_for 10 td_is wb '(d.get("open"), d.get("text"))' "(True, 'scripted')"
hl_check "G25 the prompt holds a script's pin too" $? "$(td wb 'd')"
td wb 'd' --text=mine > /dev/null
td wb 'd' --answer=ok > /dev/null
hl_wait_for 10 lst_is '(W["wb"]["title"], W["wb"].get("title_set_by_user"))' "('mine', True)"
hl_check "G26 OK pins what was typed over the script's, as the user's" $? "$(lst 'W.get("wb")')"
out=$(cli +rename --target=wb --title=scripted 2>&1); rc=$?
[ $rc != 0 ] && printf '%s' "$out" | grep -q "was renamed by the user ('mine')"
hl_check "G27 and a script's +rename is then refused, naming it" $? "rc=$rc out=$out"
hl_ipc main-menu --target=wb "--activate=$wtitle" > /dev/null 2>&1
hl_wait_for 10 td_is wb 'd.get("open")' True
td wb 'd' --text=nope > /dev/null
td wb 'd' --answer=cancel > /dev/null
hl_wait_for 10 td_is wb 'd.get("open")' False
lst_is 'W["wb"]["title"]' mine
hl_check "G28 Cancel changes nothing" $? "$(lst 'W.get("wb")') $(td wb 'd')"
# The launch window carries no window pin, only its tab's: the window prompt
# starts empty, and OK pins the WINDOW, over its tab's title.
hl_ipc main-menu --target="$lw" "--activate=$wtitle" > /dev/null 2>&1
hl_wait_for 10 td_is "$lw" '(d.get("open"), d.get("target"), d.get("text"))' "(True, 'window', '')"
hl_check "G29 a window with no window pin opens the window prompt empty" $? "lw=$lw $(td "$lw" 'd')"
td "$lw" 'd' --text=whole > /dev/null
td "$lw" 'd' --answer=ok > /dev/null
hl_wait_for 10 lst_is "(W['$lw']['title'], W['$lw'].get('title_set_by_user'))" "('whole', True)"
hl_check "G29b OK pins the window as the user's, over its tab's title" $? "$(lst "W.get('$lw')")"

hl_finish "$L"
