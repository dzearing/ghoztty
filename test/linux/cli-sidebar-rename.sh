#!/usr/bin/env bash
# cli-sidebar-rename.sh - L10k (T3828) acceptance for the GTK pane sidebar's
# rename in place (docs/reference/pane-sidebar.md "Rename in place - windows,
# groups, panes"; win32 T2339 `pane_sidebar_rename`):
#
#   - hovered, a window header, a project header and a terminal's row offer
#     the pencil first among their buttons; a viewer's row does not;
#   - the pencil turns the name into a field holding it, all of it selected,
#     that takes the caret; Return keeps what was typed, Escape changes
#     nothing, an unchanged name pins nothing;
#   - a window: an ungrouped one's field holds its whole title, and renaming
#     it never moves it in the list; a grouped one's holds its own name alone
#     and keeps its `<project>: ` (empty changes nothing); typing a
#     `<project>: ` moves it into that group;
#   - a group: each of its windows is retitled `<new>: <its name>`, its fold
#     follows it, and emptied its windows go back to their own names;
#   - a terminal: its title, as Change Pane Title sets it; emptied, back to
#     what its program reports.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\cli-sidebar-rename.sh
#
# (-Repo clone, the default, tests the committed HEAD.) Everything runs inside
# the private headless Weston (test/linux/lib/headless.sh), so no window ever
# reaches WSLg or the user's desktop. The harness has no pointer: the debug
# build's `pane-sidebar` IPC seam (IpcHandlers.zig) clicks a row's pencil
# (`--click=tool:rename:<row id>`), types into the field (`--edit`) and
# presses Return or Escape in it (`--edit-key`), through the live widgets'
# own code.
#
# NEGATIVE=1 never presses Return after typing the window's new name, which
# must FAIL R4 and R5.
#
# Output: one PASS/FAIL line per check, then 'CLI SIDEBAR RENAME: ALL PASS' or
# 'CLI SIDEBAR RENAME: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="CLI SIDEBAR RENAME"

log=/tmp/cli-sidebar-rename-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "R0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "R0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
sock="$XDG_RUNTIME_DIR/ghostty-debug-$(id -u).sock"

cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }

fixture="$HL_RUNTIME/sidebar-rename-fixture"
mkdir -p "$fixture/proj"
printf '# doc\n' > "$fixture/proj/a.md"
export SHELL=/bin/sh
export HOME="$fixture"

rm -f "$sock"
hl_launch APP "$app" --gtk-single-instance=false --session-persistence=false \
    --macos-pane-sidebar=expanded \
    --working-directory="$fixture/proj" -e /bin/sh -c 'PS1="hl$ " exec /bin/sh -i'
hl_wait_for 30 test -S "$sock"
r0c=$?
hl_check "R0c the app serves its socket" $r0c
[ $r0c = 0 ] || { echo "--- app log tail:"; tail -40 "$APP_LOG"; hl_finish "$L"; }

# sb <target> [seam args...]: the seam's report for that target's window.
sb() { local t=$1; shift; hl_ipc pane-sidebar "--target=$t" "$@" 2>/dev/null; }
# field <target> <python expr over s (the sidebar), r (its rows), row(id),
# head(label[, kind]), heads() (the window/project rows' ids in list order),
# under(label) and e (the field or {})> [seam args...]
field() {
    local t=$1 x=$2; shift 2
    sb "$t" "$@" | python3 -I -c '
import json, sys
d = json.loads(sys.stdin.read() or "{}")
s = d.get("sidebar") or {}
r = s.get("rows") or []
e = s.get("editing") or {}
def row(i):
    return next((x for x in r if x["pane"] == i), {})
def head(label, kind="window"):
    return next((x for x in r if x["label"] == label and x["kind"] == kind), {})
def heads():
    return [x["pane"] for x in r if x["kind"] in ("window", "project", "ungrouped")]
def under(label):
    p = None
    for x in r:
        if x["kind"] == "project": p = x["label"]
        elif x["kind"] == "ungrouped": p = None
        elif x["kind"] == "window" and x["label"] == label: return p
    return "missing"
print(eval(sys.argv[1]))
' "$x" 2>/dev/null
}
is() { [ "$(field "$1" "$2")" = "$3" ]; }
# lst <python expr over W (windows by target), T (every window's title) and
# ids(target) (its panes)>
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
def ids(t):
    w = W.get(t)
    if not w: return []
    tab = next((x for x in w["tabs"] if x.get("selected")), w["tabs"][0])
    return [l["id"] for l in leaves(tab["splits"])]
print(eval(sys.argv[1]))
' "$1" 2>/dev/null
}
lst_is() { [ "$(lst "$1")" = "$2" ]; }

# ---- 0. windows: two lone, two in group grp -----------------------------------
cli +new-window --target=wa --title=wa > /dev/null 2>&1
cli +new-window --target=wb --title=wb > /dev/null 2>&1
cli +new-window --target=g2 --title="grp: two" > /dev/null 2>&1
cli +new-window --target=g3 --title="grp: three" > /dev/null 2>&1
hl_wait_for 15 lst_is 'all(t in W for t in ("wa", "wb", "g2", "g3"))' True
[ "$(field wa 's["all_windows"]')" = True ] || sb wa --click=scope > /dev/null
hl_wait_for 10 is wa '(s["all_windows"], under("wa"), under("two"))' "(True, None, 'grp')"
hl_check "R1 all windows lists wa ungrouped and two under grp" $? "$(sb wa)"
ka=$(field wa 'head("wa")["pane"]')
k2=$(field wa 'head("two")["pane"]')

# ---- 1. the pencil -------------------------------------------------------------
is wa '(head("wa")["tools"], head("grp", "project")["tools"])' "(['rename', 'add', 'close'], ['rename', 'add', 'close'])"
hl_check "R2 a window header and a project header offer the pencil first, then + and x" $? "$(sb wa)"

# ---- 2. an ungrouped window ----------------------------------------------------
before=$(field wa 'heads()')
sb wa "--click=tool:rename:$ka" > /dev/null
is wa '(e.get("row"), e.get("purpose"), e.get("text"), e.get("placeholder"), e.get("shown"))' "('$ka', 'window', 'wa', '', True)"
hl_check "R3 its pencil opens the field on its whole title, in its row" $? "$(sb wa)"
hl_wait_for 5 is wa '(e.get("focused"), e.get("selected"))' "(True, True)"
hl_check "R3b the field takes the caret with the name selected" $? "$(sb wa)"
# zzz would sort last by name: it must stay where wa stood.
sb wa --edit=zzz > /dev/null
[ "${NEGATIVE:-0}" = 1 ] || sb wa --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '("zzz" in T, "wa" in T)' "(True, False)"
hl_check "R4 Return renames the window" $? "$(lst 'T')"
hl_wait_for 10 is wa '(e == {}, heads())' "(True, $before)"
hl_check "R5 the field is gone and the window kept its place in the list" $? "before=$before $(sb wa)"
[ "${NEGATIVE:-0}" = 1 ] && sb wa --edit-key=escape > /dev/null

sb wa "--click=tool:rename:$ka" --edit=nope --edit-key=escape > /dev/null
hl_wait_for 10 is wa 'e == {}' True
lst_is '("zzz" in T, "nope" in T)' "(True, False)"
hl_check "R6 Escape closes the field and changes nothing" $? "$(lst 'T')"
sb wa "--click=tool:rename:$ka" --edit-key=enter > /dev/null
hl_wait_for 10 is wa 'e == {}' True
grep -q 'pane sidebar rename window by=return: unchanged' "$APP_LOG"
hl_check "R7 Return on the unchanged name pins nothing (logged)" $? "$(grep -a 'rename window' "$APP_LOG" | tail -3 | tr '\n' ' ')"

# ---- 3. a grouped window -------------------------------------------------------
sb wa "--click=tool:rename:$k2" > /dev/null
is wa '(e.get("purpose"), e.get("text"))' "('window', 'two')"
hl_check "R8 a grouped window's field holds its own name, not its 'grp: '" $? "$(sb wa)"
sb wa --edit=deux --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '"grp: deux" in T' True
hl_check "R9 Return keeps its group: 'grp: deux'" $? "$(lst 'T')"
hl_wait_for 10 is wa 'under("deux")' grp
hl_check "R9b still listed under grp" $? "$(sb wa)"
sb wa "--click=tool:rename:$k2" --edit= --edit-key=enter > /dev/null
hl_wait_for 10 is wa 'e == {}' True
lst_is '"grp: deux" in T' True
hl_check "R10 emptied, a grouped window's name changes nothing" $? "$(lst 'T')"
sb wa "--click=tool:rename:$k2" "--edit=solo: deux" --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '"solo: deux" in T' True
hl_check "R11 typing a '<project>: ' moves it into that group" $? "$(lst 'T')"
hl_wait_for 10 is wa 'under("deux")' solo
hl_check "R11b listed under solo" $? "$(sb wa)"

# ---- 4. a group ----------------------------------------------------------------
fk=project:grp
[ "$(field wa 'row("'"$fk"'")["folded"]')" = True ] || sb wa "--click=fold:$fk" > /dev/null
hl_wait_for 10 is wa 'row("'"$fk"'")["folded"]' True
sb wa "--click=tool:rename:$fk" > /dev/null
is wa '(e.get("row"), e.get("purpose"), e.get("text"))' "('$fk', 'project', 'grp')"
hl_check "R12 a project's pencil opens the field on the group's name" $? "$(sb wa)"
sb wa --edit=team --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '("team: three" in T, any(t.startswith("grp: ") for t in T))' "(True, False)"
hl_check "R13 Return retitles each of its windows '<new>: <its name>'" $? "$(lst 'T')"
hl_wait_for 10 is wa '(row("project:grp") == {}, row("project:team").get("folded"))' "(True, True)"
hl_check "R13b the group is listed by its new name, still folded" $? "$(sb wa)"
sb wa "--click=tool:rename:project:team" --edit= --edit-key=enter > /dev/null
hl_wait_for 10 lst_is '("three" in T, any(t.startswith("team: ") for t in T))' "(True, False)"
hl_check "R14 emptied, its windows go back to their own names" $? "$(lst 'T')"
hl_wait_for 10 is wa '(row("project:team") == {}, under("three"))' "(True, None)"
hl_check "R14b and they list ungrouped" $? "$(sb wa)"

# ---- 5. a terminal, and a viewer -----------------------------------------------
pa=$(lst 'ids("wa")[0]')
[ "$(field wa 'head("zzz")["folded"]')" = True ] && sb wa "--click=fold:$ka" > /dev/null
hl_wait_for 10 is wa 'row("'"$pa"'").get("tools", [])[:1]' "['rename']"
hl_check "R15 a terminal's row offers the pencil first" $? "pa=$pa $(sb wa)"
shown=$(field wa 'row("'"$pa"'")["label"]')
sb wa "--click=tool:rename:$pa" > /dev/null
is wa '(e.get("row"), e.get("purpose"), e.get("text"))' "('$pa', 'pane', '$shown')"
hl_check "R16 its pencil opens the field on the name its row shows" $? "$(sb wa)"
sb wa --edit=mypane --edit-key=enter > /dev/null
hl_wait_for 10 is wa '(e == {}, row("'"$pa"'").get("label"))' "(True, 'mypane')"
hl_check "R17 Return names the pane as Change Pane Title would" $? "$(sb wa)"
sb wa "--click=tool:rename:$pa" --edit= --edit-key=enter > /dev/null
hl_wait_for 10 is wa 'row("'"$pa"'").get("label") != "mypane"' True
hl_check "R18 emptied, it goes back to what its program reports" $? "$(sb wa)"

cli +split --target="$pa" --name=view --view="$fixture/proj/a.md" > /dev/null 2>&1
hl_wait_for 15 is wa 'any(x["kind"] == "viewer" for x in r)' True
vt=$(field wa '[x["tools"] for x in r if x["kind"] == "viewer"][0]')
[ -n "$vt" ] && ! printf '%s' "$vt" | grep -q rename
hl_check "R19 a viewer's row has no pencil" $? "tools=$vt"
vid=$(field wa '[x["pane"] for x in r if x["kind"] == "viewer"][0]')
out=$(sb wa "--click=tool:rename:$vid");
is wa 'e == {}' True
hl_check "R19b clicking for one opens no field" $? "$out"

hl_finish "$L"
