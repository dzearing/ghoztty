#!/usr/bin/env bash
# new-tab-shell.sh - T3789 acceptance (the Linux half of win32's T3753 + T3768,
# test/win32/new-tab-shell.ps1): the new-tab split button's dropdown (the
# chevron beside "+", in the header bar and in the tab bar) opens on a "New
# Tab" section - Default Shell, then the installed shells (the Settings >
# Shell list: zsh, bash, fish, nu - whichever PATH holds) - above the "New
# Split" section it always had, and the main menu's New Tab is a submenu with
# the same rows. Picking a shell opens a new tab on it, in the folder a new
# tab from the current pane starts in; Default Shell opens the default one. In
# a remote machine's window the shell rows are hidden (their shells are this
# machine's) and a pick is refused.
#
# Driven by the debug-only `main-menu` seam (IpcHandlers.mainMenuSeam): it
# reads window.blp's menu models as the open popover shows them (after the
# same `syncActions` re-check opening a menu runs) and activates a row's
# action with its target from the window, as a click does. The harness has no
# seat for a real pointer, so the popover itself is NOT RUN. The pane's shell
# is read from the process `+list` names (/proc/<pid>/exe), its folder from
# /proc/<pid>/cwd.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\new-tab-shell.sh
#
# Both session-persistence paths run: off (pass B, a plain PTY), then on (pass
# A, the default - every pane is hosted by ghoztty-agent). Section R opens a
# remote window on a loopback TCP agent. The default shell is /bin/sh, so a
# pane that comes up on bash can only be the pick.
#
# NEGATIVE=1 picks Default Shell where the test picks bash, so every
# <pass>.6.b and <pass>.7.b must go red: the check can fail.
#
# Output: one PASS/FAIL line per check, then 'NEW TAB SHELL: ALL PASS' or
# 'NEW TAB SHELL: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="NEW TAB SHELL"

log=/tmp/new-tab-shell-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "P1 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

bash_path=$(command -v bash)
bash_real=$(readlink -f "$bash_path")
[ -n "$bash_path" ] && [ "$(readlink -f /bin/sh)" != "$bash_real" ]
hl_check "P2 bash is installed and /bin/sh is not bash (so a bash pane can only be the pick)" $? "bash=$bash_path sh=$(readlink -f /bin/sh)"

hl_start
hl_check "P3 a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
agent_bin="$(dirname "$app")/ghoztty-agent"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID "$app" "$@"; }
cfg_dir="$XDG_CONFIG_HOME/ghostty"
dev="$cfg_dir/config-debug.ghostty"
mkdir -p "$cfg_dir"
export SHELL=/bin/sh

jget() { printf '%s' "$1" | python3 -I -c 'import json,sys; r=json.load(sys.stdin); d=r.get("data",r); v=eval(sys.argv[1]); print(json.dumps(v) if isinstance(v,(dict,list,bool)) or v is None else v)' "$2" 2>/dev/null; }

# panes: every terminal leaf as "<window-index> <tab-index> <pid> <id>", one a line.
panes() {
    cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
def walk(n):
    if n["type"] == "split":
        yield from walk(n["left"]); yield from walk(n["right"])
    else:
        yield n["terminal"]
for wi, w in enumerate(d["windows"]):
    for ti, t in enumerate(w["tabs"]):
        for l in walk(t["splits"]):
            print(wi, ti, l.get("pid") or 0, l.get("id") or "-")
' 2>/dev/null
}
exe_of() { readlink -f "/proc/$1/exe" 2>/dev/null; }
cwd_of() { readlink -f "/proc/$1/cwd" 2>/dev/null; }
count() { printf '%s\n' "$1" | grep -c .; }

# The "New Tab" rows of a menu reply as python tuples (label, action, target, enabled).
SPLIT_ROWS='[(i["label"], i["action"], i["target"], i["enabled"]) for i in d["items"] if i.get("section_label")=="New Tab"]'
MAIN_ROWS='[(i["label"], i["action"], i["target"], i["enabled"]) for i in d["items"] if i.get("submenu")=="New Tab"]'

# pick <tag> <label> <menu args...>: activate the row, then check the new pane
# (its shell, that it is a new tab, its folder). Sets newpid.
pick() {
    local tag=$1 what=$2 want_exe=$3 wd=$4; shift 4
    local before after o w t in_win in_tab
    before=$(panes)
    o=$(hl_ipc main-menu --target="$pane" "$@")
    [ "$(jget "$o" 'd["activated"]')" = true ]
    hl_check "$tag.a $what: the row's action runs" $? "reply=$(printf '%s' "$o" | head -c 300)"
    grown() { after=$(panes); [ "$(count "$after")" -gt "$(count "$before")" ]; }
    hl_wait_for 15 grown
    newpid=$(comm -13 <(printf '%s\n' "$before" | awk '{print $3}' | sort) <(printf '%s\n' "$after" | awk '{print $3}' | sort) | head -1)
    hl_wait_for 10 sh -c "[ \"\$(readlink -f /proc/$newpid/exe 2>/dev/null)\" = \"$want_exe\" ]"
    hl_check "$tag.b $what opens a new pane running $want_exe" $? "new pid=$newpid exe=$(exe_of "$newpid") panes: $(printf '%s' "$before" | tr '\n' ';') -> $(printf '%s' "$after" | tr '\n' ';')"
    w=$(printf '%s\n' "$after" | awk -v p="$newpid" '$3==p {print $1}')
    t=$(printf '%s\n' "$after" | awk -v p="$newpid" '$3==p {print $2}')
    in_win=$(printf '%s\n' "$after" | awk -v w="$w" '$1==w' | grep -c .)
    in_tab=$(printf '%s\n' "$after" | awk -v w="$w" -v t="$t" '$1==w && $2==t' | grep -c .)
    [ -n "$w" ] && [ "$in_tab" = 1 ] && [ "$in_win" -ge 2 ]
    hl_check "$tag.c $what lands in a new tab of the same window" $? "window=$w tab=$t panes in window=$in_win in tab=$in_tab"
    [ "$(cwd_of "$newpid")" = "$(readlink -f "$wd")" ]
    hl_check "$tag.d $what starts in the current pane's folder" $? "cwd=$(cwd_of "$newpid") want=$wd"
}

run_pass() { # run_pass <label> <session-persistence>
    local tag=$1 persist=$2 wd o rows mrows bash_row
    wd="$HL_RUNTIME/wd-$tag"; mkdir -p "$wd"
    printf 'session-persistence = %s\nwindow-inherit-working-directory = true\n' "$persist" > "$dev"
    hl_launch APP "$app" --gtk-single-instance=false --working-directory="$wd"
    hl_wait_for 30 test -S "$(hl_socket)"
    hl_check "$tag.1 the app serves its socket (session-persistence=$persist)" $?
    pane=""; for _ in $(seq 1 50); do pane=$(hl_first_pane "$app"); [ -n "$pane" ] && break; sleep 0.2; done

    # ---- the dropdown: New Tab section, then New Split ------------------------
    o=$(hl_ipc main-menu --target="$pane" --menu=split)
    rows=$(jget "$o" "$SPLIT_ROWS")
    [ "$(jget "$o" "(lambda r: len(r) >= 2 and r[0] == ('Default Shell', 'win.new-tab', None, True) and all(a == 'win.new-tab-with-shell' and t and t.startswith('/') and e for (_, a, t, e) in r[1:]))($SPLIT_ROWS)")" = true ]
    hl_check "$tag.2 the new-tab dropdown opens on a New Tab section: Default Shell (win.new-tab), then shell rows on win.new-tab-with-shell with their paths" $? "rows=$rows"
    [ "$(jget "$o" "any(l == 'bash' and t == '$bash_path' for (l, _, t, _) in $SPLIT_ROWS)")" = true ]
    hl_check "$tag.3 one row is bash, at the path PATH finds ($bash_path)" $? "rows=$rows"
    [ "$(jget "$o" '[(i["label"], i["action"]) for i in d["items"] if i.get("section_label")=="New Split"] == [("Split Up","win.split-up"),("Split Down","win.split-down"),("Split Left","win.split-left"),("Split Right","win.split-right")]')" = true ] \
        && [ "$(jget "$o" 'd["items"][0]["section_label"]')" = "New Tab" ]
    hl_check "$tag.4 the four splits it always had follow, under New Split" $? "items=$(jget "$o" '[(i["label"], i.get("section_label")) for i in d["items"]]')"

    # ---- the main menu: New Tab is a submenu with the same rows ---------------
    o=$(hl_ipc main-menu --target="$pane")
    mrows=$(jget "$o" "$MAIN_ROWS")
    [ -n "$rows" ] && [ "$mrows" = "$rows" ] \
        && [ "$(jget "$o" 'any(i["label"]=="New Tab" and i["action"] is None and i["submenu"] is None for i in d["items"])')" = true ]
    hl_check "$tag.5 the main menu's New Tab is a submenu holding the same rows" $? "main=$mrows dropdown=$rows"

    # ---- picks ---------------------------------------------------------------
    bash_row=bash
    [ "${NEGATIVE:-0}" = 1 ] && { bash_row="Default Shell"; echo "  NEGATIVE CONTROL: picking Default Shell where bash is wanted - .6.b and .7.b MUST fail"; }
    pick "$tag.6" "dropdown > New Tab > bash" "$bash_real" "$wd" --menu=split "--activate=$bash_row"
    pick "$tag.7" "main menu > New Tab > bash" "$bash_real" "$wd" --submenu='New Tab' "--activate=$bash_row"
    pick "$tag.8" "dropdown > New Tab > Default Shell" "$(readlink -f /bin/sh)" "$wd" --menu=split '--activate=Default Shell'

    [ "${NEGATIVE:-0}" = 1 ] || { grep -q 'new-tab menu: new_tab on shell .*bash' "$APP_LOG"; }
    hl_check "$tag.9 the app log names the pick" $?
    kill "$APP" 2>/dev/null; hl_wait_for 10 sh -c "! kill -0 $APP 2>/dev/null"
    rm -f "$(hl_socket)"
}

# Plain PTYs first: a pass with the agent leaves sessions a later launch
# would restore.
run_pass B false
run_pass A true
hl_stop_agent

# ---- R: a remote machine's window hides the shell rows ------------------------
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
listening() { python3 -c 'import socket,sys; s=socket.create_connection(("127.0.0.1",int(sys.argv[1])),1)' "$1" 2>/dev/null; }
port=$(free_port)
hl_launch RAGENT "$agent_bin" --listen "127.0.0.1:$port" --headless
hl_wait_for 20 listening "$port"
hl_check "R1 a ghoztty-agent listens on 127.0.0.1:$port (the remote machine)" $? "$(tail -5 "$RAGENT_LOG" 2>/dev/null | tr '\n' ' ')"
printf 'session-persistence = false\n' > "$dev"
hl_launch APP "$app" --gtk-single-instance=false
hl_wait_for 30 test -S "$(hl_socket)"
hl_check "R2 the app serves its socket" $?
out=$(cli +new-remote-window --host=127.0.0.1 --port="$port" --name=rem 2>&1)
rc=$?
rem_id() { cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
def walk(n):
    if n["type"] == "split":
        yield from walk(n["left"]); yield from walk(n["right"])
    else:
        yield n["terminal"]
for w in d["windows"]:
    if w.get("machine"):
        for l in walk(w["tabs"][0]["splits"]): print(l.get("id") or ""); sys.exit(0)
' 2>/dev/null; }
rpane=""; for _ in $(seq 1 75); do rpane=$(rem_id); [ -n "$rpane" ] && break; sleep 0.2; done
[ $rc = 0 ] && [ -n "$rpane" ]
hl_check "R3 +new-remote-window opens a window on it" $? "rc=$rc out=$out pane=$rpane"
o=$(hl_ipc main-menu --target="$rpane" --menu=split)
[ "$(jget "$o" "(lambda r: len(r) >= 2 and r[0][3] is True and all(e is False for (_, _, _, e) in r[1:]))($SPLIT_ROWS)")" = true ]
hl_check "R4 in the remote window the shell rows are disabled (hidden) and Default Shell stays" $? "rows=$(jget "$o" "$SPLIT_ROWS")"
before=$(panes)
o=$(hl_ipc main-menu --target="$rpane" --menu=split --activate=bash)
sleep 1
after=$(panes)
[ "$(jget "$o" 'd["activated"]')" = false ] && [ "$(count "$after")" = "$(count "$before")" ]
hl_check "R5 a bash pick there opens nothing" $? "activated=$(jget "$o" 'd["activated"]') panes $(count "$before") -> $(count "$after")"
# The local window beside it still offers them.
lpane=$(printf '%s\n' "$after" | awk -v r="$rpane" '$4!=r {print $4}' | head -1)
o=$(hl_ipc main-menu --target="$lpane" --menu=split)
[ "$(jget "$o" "all(e is True for (_, _, _, e) in $SPLIT_ROWS)")" = true ]
hl_check "R6 the local window's dropdown still offers every shell row" $? "pane=$lpane rows=$(jget "$o" "$SPLIT_ROWS")"

hl_finish "$L"
