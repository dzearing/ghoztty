#!/usr/bin/env bash
# quit-crash.sh - T3821: a SIGTERM quit (a logout, `systemctl stop`, every
# harness's hl_stop) never crashes or hangs in Mesa's d3d12 driver (WSLg).
# T3677 saw about one cli-remote-disconnect.sh run in three end with the app
# segfaulting at 0x8 in libgallium during the quit's window teardown
# (quitNow -> window.destroy -> GLArea unrealize); T3656 saw the same teardown
# block forever (gdk_gl_texture_release -> libgallium futex), which the 8s
# quit backstop now ends. T3796 found the cause on the plain window-close
# path: GTK 4.14's default renderer (ngl) caches every GL-area frame, so an
# unrealize copies the cached textures back from the GPU and Mesa d3d12 dies
# in that copy. Its fix (src/apprt/gtk/wslg_renderer.zig: pick the older gl
# renderer under WSLg) covers every unrealize, the quit's included; this loop
# is the quit-path measurement T3796's window-close loop did not make.
#
# Each round: launch the app with two windows whose panes keep drawing, let
# them draw, SIGTERM it, and require it to exit on its own within 15s with no
# signal death, no segfault in its log and no quit-backstop line (the backstop
# firing means the teardown hung). Run it ONLY through the wrapper:
#
#   powershell -NoProfile -File scripts\linux\wsl-run.ps1 -CommandFile test\linux\quit-crash.sh
#
# NEGATIVE=1 is the negative control: GSK_RENDERER=ngl (a user's choice, which
# the app leaves alone) puts GTK's default back, and some round should crash
# or hang - about one in three if the T3677 rate holds, so give it ROUNDS.
# ROUNDS=<n> (default 12). Q0x checks are the setup; Q1 is every quit clean,
# Q2 no backstop, Q3 no segfault. Output: one PASS/FAIL line per check, then
# 'QUIT CRASH: ALL PASS' or 'QUIT CRASH: <n> FAILURE(S)'. Exit 0 only on ALL
# PASS.
set -u
. "$PWD/test/linux/lib/headless.sh"
hl_check_init
L="QUIT CRASH"
ROUNDS=${ROUNDS:-12}

log=/tmp/quit-crash-build.log
zig build -Dapp-runtime=gtk -Doptimize=Debug -fno-sys=gtk4-layer-shell > "$log" 2>&1
rc=$?
hl_check "Q0 zig build -Dapp-runtime=gtk -Doptimize=Debug exits 0" $rc "$(grep -m3 'error:' "$log" | tr '\n' ' ')"
[ $rc = 0 ] || hl_finish "$L"

hl_start
hl_check "Q0b a private headless Weston is up" $?
app=$(hl_ghoztty) || hl_finish "$L"
cli() { env -u GHOZTTY_IPC_SOCKET -u GHOZTTY_PANE_ID timeout 10 "$app" "$@"; }

mkdir -p "$XDG_CONFIG_HOME/ghostty"
{
    echo 'window-width = 90'
    echo 'window-height = 24'
    echo 'confirm-close-surface = false'
    # Every round starts from nothing: no layout restore, no agent roster.
    echo 'session-persistence = false'
} > "$XDG_CONFIG_HOME/ghostty/config.ghostty"

export SHELL=/bin/sh
draw='i=0; while :; do i=$((i+1)); echo "frame $i $(date +%N)"; sleep 0.05; done'
if [ "${NEGATIVE:-0}" = 1 ]; then export GSK_RENDERER=ngl; else unset GSK_RENDERER; fi

clean=0; backstops=0; segvs=0; launched=0; renderer_ok=0
for r in $(seq 1 "$ROUNDS"); do
    rm -f "$(hl_socket)"
    hl_launch APP "$app" --gtk-single-instance=false -e /bin/sh -c "$draw"
    if ! hl_wait_for 30 test -S "$(hl_socket)"; then
        echo "  round $r: the app never served its socket"
        kill -KILL "$APP" 2>/dev/null; wait "$APP" 2>/dev/null
        continue
    fi
    launched=$((launched + 1))
    if [ "${NEGATIVE:-0}" = 1 ]; then
        grep -q 'wslg: renderer left to the environment' "$APP_LOG" && renderer_ok=$((renderer_ok + 1))
    else
        grep -q 'wslg: setting GSK_RENDERER=gl' "$APP_LOG" && renderer_ok=$((renderer_ok + 1))
    fi
    cli +new-window --target="q$r" --command="$draw" > /dev/null 2>&1
    sleep 1.5    # both windows draw, so GL textures are in flight at teardown

    kill -TERM "$APP" 2>/dev/null
    if hl_wait_for 15 sh -c "! kill -0 $APP 2>/dev/null"; then
        wait "$APP" 2>/dev/null; st=$?
    else
        echo "  round $r: still running 15s after SIGTERM - SIGKILL"
        kill -KILL "$APP" 2>/dev/null; wait "$APP" 2>/dev/null; st=137
    fi
    bad=""
    [ "$st" -gt 128 ] && bad="died of signal $((st - 128))"
    if grep -q 'Segmentation fault' "$APP_LOG"; then segvs=$((segvs + 1)); bad="${bad:+$bad; }segfault"; fi
    if grep -q 'quit backstop:' "$APP_LOG"; then backstops=$((backstops + 1)); bad="${bad:+$bad; }backstop fired (teardown hung)"; fi
    if [ -z "$bad" ]; then
        clean=$((clean + 1))
    else
        echo "  round $r: exit status $st, $bad; the app's log around it:"
        grep -m1 -E 'Segmentation fault|panic|Aborted|quit backstop' "$APP_LOG" | sed 's/^/    /'
        grep -E 'libgallium|^/.*\.zig:[0-9]+' "$APP_LOG" | head -12 | sed 's/^/    /'
    fi
    # The pid is reaped; keep hl_stop from waiting on it again.
    HL_PIDS=${HL_PIDS% $APP}
done

[ "$launched" = "$ROUNDS" ]
hl_check "Q0c the app came up in every round ($launched of $ROUNDS)" $?
[ "$renderer_ok" = "$launched" ] && [ "$launched" -gt 0 ]
if [ "${NEGATIVE:-0}" = 1 ]; then
    hl_check "Q0d the app left the user's GSK_RENDERER=ngl alone ($renderer_ok of $launched)" $?
else
    hl_check "Q0d the app picked the gl renderer for WSLg ($renderer_ok of $launched)" $?
fi
[ "$clean" = "$launched" ] && [ "$launched" -gt 0 ]
hl_check "Q1 every SIGTERM quit exits on its own, cleanly ($clean of $launched)" $?
[ "$backstops" = 0 ]
hl_check "Q2 the quit backstop never had to end a hung teardown ($backstops fired)" $?
[ "$segvs" = 0 ]
hl_check "Q3 no quit segfaulted ($segvs did)" $?

hl_finish "$L"
