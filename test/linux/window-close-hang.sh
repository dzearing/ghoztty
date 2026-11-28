#!/usr/bin/env bash
# window-close-hang.sh - T3796: closing ONE window while the app keeps running
# never freezes or crashes the app. T3656 found Mesa's d3d12 driver (WSLg)
# blocking a window destroy forever (gtk_widget_unrealize ->
# gdk_gl_texture_release -> libgallium futex) in about one quit in three; a
# quit has an 8s backstop, an ordinary close has none. This loop first caught
# the same teardown SEGFAULTING in libgallium on a plain pane close
# (closeSurfaceNow -> setTree -> tree_bin.setChild(null) -> GLArea unrealize).
# The fix is the glFinish in surface.zig's glareaUnrealize.
#
# NEGATIVE=1 is the negative control: the debug app skips that glFinish
# (GHOZTTY_TEST_NO_UNREALIZE_FINISH=1) and the loop must fail.
#
# The loop: two windows open, each with a drawing GL surface; close one (odd
# rounds `+close --force` on its pane, even rounds the window's own close
# button through the debug close-dialog seam), open a fresh one, and require
# the app to answer +list within 10s after every close. A hang attaches gdb
# (docs/claude/linux.md Crash diagnostics) and prints every thread's stack.
#
# Run it ONLY through the wrapper, from this box:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\window-close-hang.sh
#
# ROUNDS=<n> (default 24) sets the number of closes. C0x checks are the setup;
# C1 is every close answered, C2 every closed window gone, C3 the app alive.
# Output: one PASS/FAIL line per check, then 'WINDOW CLOSE HANG: ALL PASS' or
# 'WINDOW CLOSE HANG: <n> FAILURE(S)'. Exit 0 only on ALL PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="WINDOW CLOSE HANG"
ROUNDS=${ROUNDS:-24}

log=/tmp/window-close-hang-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "C0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "C0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID timeout 10 "$app" "$@"; }

mkdir -p "$XDG_CONFIG_HOME/ghostty"
{
    echo 'window-width = 90'
    echo 'window-height = 24'
    echo 'quit-after-last-window-closed = false'
    echo 'confirm-close-surface = false'
} > "$XDG_CONFIG_HOME/ghostty/config.ghostty"

# Every pane keeps drawing, so each window's GL surface has live frames (and
# textures in flight) at the moment it is torn down.
export SHELL=/bin/sh
draw='i=0; while :; do i=$((i+1)); echo "frame $i $(date +%N)"; sleep 0.05; done'
[ "${NEGATIVE:-0}" = 1 ] && export GHOZTTY_TEST_NO_UNREALIZE_FINISH=1
hl_launch APP "$app" --gtk-single-instance=false -e /bin/sh -c "$draw"
hl_wait_for 30 test -S "$(hl_socket)"
hl_check "C0c the app serves its socket" $?
# Which GL fence path GDK took (GDK_GL_DISABLE=sync turns it off).
grep -m1 -E '^ *sync: ' "$APP_LOG" | sed 's/^ */  gdk gl feature /'

# pane_of <window-target>: the first pane id in that window.
pane_of() {
    cli +list --json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)["data"]
def walk(n):
    if n["type"] == "split":
        yield from walk(n["left"]); yield from walk(n["right"])
    else:
        yield n["terminal"].get("id", "")
for w in d["windows"]:
    if (w.get("target") or "") != sys.argv[1]: continue
    for t in w["tabs"]:
        for i in walk(t["splits"]):
            if i: print(i); sys.exit(0)
' "$1" 2>/dev/null
}
has_window() { cli +list --json 2>/dev/null | grep -q "\"target\":\"$1\""; }
hang_report() {
    if ! kill -0 "$APP" 2>/dev/null; then
        echo "  CRASH: the app died closing $1; the app's own frames from its trace:"
        grep -m1 -E 'Segmentation fault|panic|Aborted' "$APP_LOG" | sed 's/^/    /'
        grep -E '^/.*\.zig:[0-9]+' "$APP_LOG" | head -12 | sed 's/^/    /'
        return
    fi
    echo "  HANG: the app stopped answering after closing $1; every thread's stack:"
    DEBUGINFOD_URLS= timeout 60 gdb -p "$APP" -batch -ex 'thread apply all bt 40' 2>&1 \
        | grep -E '^Thread|^#' | sed 's/^/    /' | head -400
}

o=$(cli +new-window --target=w0 --command="$draw" 2>&1); rc=$?
hl_check "C0d a second window opens" $rc "$o"
hl_wait_for 15 has_window w0
hl_check "C0e ...and is listed" $?

answered=0; gone=0; hung=""
prev=w0
for r in $(seq 1 "$ROUNDS"); do
    next="w$r"
    cli +new-window --target="$next" --command="$draw" > /dev/null 2>&1
    hl_wait_for 15 has_window "$next"
    sleep 1    # let both windows draw a few frames
    p=$(pane_of "$prev")
    if [ $((r % 2)) = 1 ] || [ -z "$p" ]; then
        cli +close --target="${p:-$prev}" --force > /dev/null 2>&1
    else
        hl_ipc close-dialog --target="$prev" --op=window > /dev/null 2>&1
    fi
    # Every probe carries its own timeout: a hung app accepts the
    # connection and never answers, and an untimed +list then blocks the
    # harness forever (T3796: 45 minutes, until someone looked).
    if hl_wait_for 10 sh -c "timeout 3 $app +list --json >/dev/null 2>&1"; then
        answered=$((answered + 1))
    else
        hung="$prev (round $r)"; hang_report "$hung"; break
    fi
    if hl_wait_for 10 sh -c "! timeout 3 $app +list --json 2>/dev/null | grep -q '\"target\":\"$prev\"'"; then
        gone=$((gone + 1))
    else
        echo "  round $r: $prev still listed after its close"
    fi
    prev=$next
done

[ "$answered" = "$ROUNDS" ]
hl_check "C1 the app answers after every one of $ROUNDS window closes ($answered answered${hung:+; hung closing $hung})" $?
[ "$gone" = "$answered" ] && [ "$answered" -gt 0 ]
hl_check "C2 every closed window is gone from +list ($gone of $answered)" $?
kill -0 "$APP" 2>/dev/null && ! grep -qE 'panic|reached unreachable|Segmentation fault' "$APP_LOG"
hl_check "C3 the app is alive and logged no panic or segfault" $? "$(grep -m3 -E 'panic|unreachable|Segmentation fault' "$APP_LOG")"

[ -n "$hung" ] && kill -KILL "$APP" 2>/dev/null
hl_finish "$L"
