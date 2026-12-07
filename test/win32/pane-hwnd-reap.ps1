# T681 acceptance: a closed split pane's child HWND is destroyed, not leaked.
#
# WHAT THE DEFECT WAS. Every terminal pane is a WS_CHILD `GhozttyTerminal`
# window that WGL renders into. `Surface.deinit` deliberately never called
# `DestroyWindow` on it - the first win32 commit recorded a segfault inside
# OPENGL32.dll's window-destruction hook when it did - and left the reap to the
# parent window's own teardown. So `+close` on a pane hid the window and walked
# away from it: measured while building T126's acceptance script, ten seconds
# after the close the dead pane was still enumerable under the top window,
# hidden, at its last size. One USER object per closed pane, held for the life
# of the app, against a per-process quota of 10k - on a box whose sessions run
# for days.
#
# THE FIX, and what that means for the oracle. The handle is now POSTED to the
# app's message-only window and destroyed from the top of the message loop
# (`App.reapSurfaceHwnd` -> `performSurfaceReap`), so the destroy no longer
# shares a stack with the WGL teardown. Deferral is what makes arm C matter:
# closing a WINDOW deinits every pane and then destroys the parent, and Win32
# frees the children with it, so those posted reaps arrive at handles that are
# already gone and may have been recycled. `surface_reap.reapable` is the
# two-factor gate that keeps them safe (class + a cleared GWLP_USERDATA), and
# arm C is what proves the app survives that path rather than destroying
# somebody else's window.
#
# AND SINCE T2597 a closed plain pane's window is usually not reaped at all: it
# is parked, hidden, in its top-level's pool for the next pane to take
# (`pane_pool.zig`). A parked window and a T681-leaked one look identical to an
# enumeration - both hidden children - so arm B proves the pool by REUSE (the
# next panes take the parked windows and the count does not grow), and arm D
# proves the reap itself with the pool switched off (T2921: this script and two
# undo harnesses went red for three weeks asserting "destroyed" over a window
# the pool was holding on purpose).
#
# Arms:
#   A. control - three panes, three GhozttyTerminal children (reuse on, the
#      default).
#   B. close two (default composition path): one pane left on screen, both
#      closed windows destroyed and none parked, the app alive, the survivor
#      LIVE; then two new splits - three children, none hidden - one LIVE.
#   C. close the whole window, then open a fresh one: the app is still running
#      and the new pane is LIVE.
#   D. GHOZTTY_PANE_REUSE=0, fresh app: close two, exactly one child remains
#      with no hidden leftovers (the T681 reap), and the survivor is LIVE.
#   E. GHOZTTY_COMP_PRESENT=0 + GHOZTTY_PANE_LAYER=0 (the plain SwapBuffers
#      child), reuse on: the two closed
#      windows are parked, the next two splits take them, and a pane on one is
#      LIVE - the T2597 pool on the path whose windows carry its allocation.
#
# Since T3000 arm B is the default composition path, where a pane's context
# stays on a hidden helper and its window never takes a pixel format: there
# the closed windows are DESTROYED with reuse on, because parking them saved
# nothing and held a USER object each.
#
# -NegativeControl inverts B2's destroy check, D2's count and E5's reuse check
# and MUST fail.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\pane-hwnd-reap.ps1
param([string]$ExePath, [switch]$NegativeControl, [switch]$Interactive)

# T351: the shared reset/kill helpers (Stop-RepoGhoztty). Dot-sourced HERE, ahead
# of any isolation setup, because it drops an inherited $GHOZTTY_IPC_SOCKET - a
# test never wants the caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')   # T271/T1768: arms the run, so the stamp below is refused for a body that unwound or asserted nothing
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-panereap$PID"
$errlog = Join-Path $env:TEMP 'ghoztty-pane-reap-stderr.log'
$tmp = Join-Path $env:TEMP "ghoztty-t681-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

function Kill-RepoInstances {
    # T351: one shared, path-exact kill (lib\CleanSlate.ps1) instead of a private
    # copy - the filter this replaced also matched a detached instance running from
    # zig-out-release (T53b), and every copy answered "does the agent go too" alone.
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

# Every GhozttyTerminal child of the top window, hidden ones included - a
# leaked pane window is hidden by `Surface.unref` before it is abandoned, so
# counting only the visible ones would have passed against the defect.
function Get-PaneWindows([int64]$top) {
    return @(Get-TestChildWindows -Window ([IntPtr]$top) -Class 'GhozttyTerminal')
}

# Poll until the child count settles at $want (the reap is posted, so it lands
# a message-loop turn after `+close` returns), then report what we actually saw.
#
# Both PowerShell 5.1 array traps are live in these six lines, in opposite
# directions, and each one produced a red arm over a build that was correct:
#   * a bare `return $seen` UNROLLS a one-element array, and a lone
#     PSCustomObject's `.Count` is $null - not 1 - so the poll burns its whole
#     timeout and the caller reads "saw ";
#   * `return , $seen` stops that, but then wrapping the CALL in @() re-wraps
#     the array inside another one and every count reads 1.
# So: comma on the way out, no @() on the way in.
function Wait-PaneCount([int64]$top, [int]$want, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $seen = @()
    do {
        $seen = @(Get-PaneWindows $top)
        if ($seen.Count -eq $want) { return , $seen }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return , $seen
}

# Every CLI call, under Continue: the script runs under Stop, and there a
# stderr line from a redirected native call throws in PowerShell 5.1 (T2176,
# native-stderr-audit). The verbs' answers are not read; the window count is.
function Invoke-Ghz {
    $ErrorActionPreference = 'Continue'
    & $exe @args 2>&1 | Out-Null
}

# How many lines of the app's stderr log match $Pattern (0 when there is no log
# yet). Arms count the difference across their own run.
function Get-LogCount([string]$Pattern) {
    if (-not (Test-Path $errlog)) { return 0 }
    return @(Select-String -Path $errlog -Pattern $Pattern -ErrorAction SilentlyContinue).Count
}

function Wait-Until([scriptblock]$Cond, [int]$timeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    do {
        if (& $Cond) { return $true }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    return $false
}

# Launch the app on the test desktop (persistence off - this script closes
# panes and windows and then counts what is left; a restore of the previous
# run's layout would seed panes nobody in here created), size its window, and
# build the three-pane control. Returns the top-level handle, or throws.
function Start-ThreePanes([string]$Tag) {
    $script:app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments @(
        '--config-default-files=false', '--session-persistence=false')
    $script:appPid = $script:app.Pid
    Assert (-not (Test-TestDesktopLeak -ProcessId $script:appPid)) "$Tag GUI is NOT enumerable on the interactive desktop"

    $t = Wait-TestWindow -ProcessId $script:appPid -Class 'GhozttyWindow' -TimeoutMs 20000
    Assert ($t -ne [IntPtr]::Zero) "$Tag top-level window appeared"
    if ($t -eq [IntPtr]::Zero) { throw 'no window' }
    [void](Set-TestWindowPos -Window ([IntPtr]$t) -X 40 -Y 40 -Width 1200 -Height 820)

    # One split at a time, each waited for: the second names the pane the first
    # created, and a `+split` fired before the window has its first pane is a
    # race that shows up as a missing pane three assertions later.
    $base = Wait-PaneCount ([int64]$t) 1
    Assert ($base.Count -eq 1) "${Tag}0 the window starts with one pane (saw $($base.Count))"
    Invoke-Ghz +split --target=window-1 --name=t681b --direction=right
    [void](Wait-PaneCount ([int64]$t) 2)
    Invoke-Ghz +split --pane=t681b --name=t681c --direction=down
    $panes = Wait-PaneCount ([int64]$t) 3
    Assert ($panes.Count -eq 3) "${Tag}1 three panes are three child windows (saw $($panes.Count))"
    if ($panes.Count -ne 3) { throw 'splits did not land' }
    return $t
}

$td = New-TestDesktop -Interactive:$Interactive
Kill-RepoInstances

try {
    # ---- A/B. the default: a helper-path pane's window is DESTROYED (T3000) -
    # On the default composition path a pane's GL context lives on a hidden
    # helper (T2788) and its own window never takes a pixel format, so it
    # never presents into the top-level's redirection surface and holds none
    # of the allocation T2597's pool exists to bound. Parking it only held a
    # USER object (audit PA-W16), so since T3000 it is reaped the T681 way,
    # reuse still ON. Arm E proves the pool on the path it pays on.
    Remove-Item Env:GHOZTTY_PANE_REUSE -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_PANE_LAYER -ErrorAction SilentlyContinue
    $top = Start-ThreePanes 'A'
    # Counted after the launch: the app may start its stderr log afresh.
    $parkedBefore = Get-LogCount 'terminal pane window parked for reuse'

    Invoke-Ghz +close --target=t681c
    Invoke-Ghz +close --target=t681b
    # A `+close` first holds the pane for its 6s close-undo (T1791); only when
    # that expires is the pane freed and its window reaped.
    $left = Wait-PaneCount ([int64]$top) 1
    $parkedB = (Get-LogCount 'terminal pane window parked for reuse') - $parkedBefore
    $visible = @($left | Where-Object { $_.Visible })
    Assert ($visible.Count -eq 1) "B1 one pane is left on screen (saw $($visible.Count) visible of $($left.Count))"
    $destroyedOk = ($parkedB -eq 0 -and $left.Count -eq 1)
    if ($NegativeControl) { $destroyedOk = -not $destroyedOk }
    Assert $destroyedOk `
        "B2 reuse on, helper path: both closed windows are destroyed, none parked (log: $parkedB parked; $($left.Count) children)"

    $alive = Get-Process -Id $appPid -ErrorAction SilentlyContinue
    Assert ($null -ne $alive) 'B3 the app survived the closes (no OPENGL32 teardown crash)'

    Assert (Test-PaneLive -Exe $exe -Target 'window-1' -Tmp $tmp -Tag 'B') `
        'B4 the surviving pane is LIVE: input reaches the child, output returns'

    Invoke-Ghz +split --target=window-1 --name=t681d --direction=right
    [void](Wait-Until { @(Get-PaneWindows ([int64]$top) | Where-Object { $_.Visible }).Count -eq 2 } 20)
    Invoke-Ghz +split --pane=t681d --name=t681e --direction=down
    [void](Wait-Until { @(Get-PaneWindows ([int64]$top) | Where-Object { $_.Visible }).Count -eq 3 } 20)
    $again = @(Get-PaneWindows ([int64]$top))
    Assert ($again.Count -eq 3 -and @($again | Where-Object { -not $_.Visible }).Count -eq 0) `
        "B5 two new panes on fresh windows: three children, none hidden (saw $($again.Count), $(@($again | Where-Object { -not $_.Visible }).Count) hidden)"
    Assert (Test-PaneLive -Exe $exe -Target 't681e' -Tmp $tmp -Tag 'B6') `
        'B6 a new pane is LIVE'

    # ---- C. the whole-window close, where the reaps land after the free ---
    Invoke-Ghz +close --target=window-1
    Start-Sleep -Seconds 3
    $alive = Get-Process -Id $appPid -ErrorAction SilentlyContinue
    Assert ($null -ne $alive) 'C1 the app survived closing a whole window of panes'

    Invoke-Ghz +new-window --target=t681w2
    $top2 = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow' -TimeoutMs 20000
    Assert ($top2 -ne [IntPtr]::Zero) 'C2 a fresh window opens afterwards'
    Assert (Test-PaneLive -Exe $exe -Target 't681w2' -Tmp $tmp -Tag 'C') `
        'C3 the fresh pane is LIVE - no reap took its window'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'C4 GUI never became visible on the interactive desktop'
    Kill-RepoInstances

    # ---- D. the reap itself (T681), with the pool switched off ------------
    # GHOZTTY_PANE_REUSE=0 is the A/B knob, not a workaround: with it the
    # closed pane's window takes the T681 path - posted to the message-only
    # window and destroyed from the top of the loop - and that path is still
    # live for a layered pane, a presenter pane, and a full pool.
    $env:GHOZTTY_PANE_REUSE = '0'
    $topD = Start-ThreePanes 'D'
    Invoke-Ghz +close --target=t681c
    Invoke-Ghz +close --target=t681b
    $leftD = Wait-PaneCount ([int64]$topD) 1
    $countOk = ($leftD.Count -eq 1)
    if ($NegativeControl) { $countOk = -not $countOk }
    Assert $countOk "D2 reuse off: the two closed panes' child windows are gone (saw $($leftD.Count), want 1)"
    Assert (@($leftD | Where-Object { -not $_.Visible }).Count -eq 0) `
        'D3 reuse off: nothing hidden is left behind under the window'
    Assert ($null -ne (Get-Process -Id $appPid -ErrorAction SilentlyContinue)) `
        'D4 the app survived the destroys (no OPENGL32 teardown crash)'
    Assert (Test-PaneLive -Exe $exe -Target 'window-1' -Tmp $tmp -Tag 'D') `
        'D5 the surviving pane is LIVE: a reap took no wrong window'
    Kill-RepoInstances

    # ---- E. the SwapBuffers path: closed pane windows are POOLED (T2597) --
    # With composition off and no layer of its own (GHOZTTY_PANE_LAYER=0; a
    # layered child's surface dies with it and is never parked) every pane is
    # the plain WGL child T2597 was built for: it draws into its own window,
    # which takes a pixel format and leaves the top-level-sized allocation the
    # pool bounds. A
    # closed one is parked, hidden, and the next panes TAKE it: the child count
    # after re-splitting is back at three, not five. A window leaked the T681
    # way would be hidden too, and would never be taken; that is the
    # difference E5 measures. (T2921)
    Remove-Item Env:GHOZTTY_PANE_REUSE -ErrorAction SilentlyContinue
    $env:GHOZTTY_COMP_PRESENT = '0'
    $env:GHOZTTY_PANE_LAYER = '0'
    $topE = Start-ThreePanes 'E'
    $parkedBefore = Get-LogCount 'terminal pane window parked for reuse'
    $reusedBefore = Get-LogCount 'terminal pane reuses a parked window'
    Invoke-Ghz +close --target=t681c
    Invoke-Ghz +close --target=t681b
    $parkedE = 0
    [void](Wait-Until {
            $script:parkedE = (Get-LogCount 'terminal pane window parked for reuse') - $parkedBefore
            $script:parkedE -ge 2 } 20)
    $leftE = @(Get-PaneWindows ([int64]$topE))
    Assert (@($leftE | Where-Object { $_.Visible }).Count -eq 1) "E2a one pane is left on screen (saw $(@($leftE | Where-Object { $_.Visible }).Count) visible)"
    Assert ($script:parkedE -eq 2 -and $leftE.Count -eq 3) `
        "E2 once the undo expires both closed windows are parked, no more (log: $($script:parkedE) parked; $($leftE.Count) children)"
    Invoke-Ghz +split --target=window-1 --name=t681d --direction=right
    [void](Wait-Until { @(Get-PaneWindows ([int64]$topE) | Where-Object { $_.Visible }).Count -eq 2 } 20)
    Invoke-Ghz +split --pane=t681d --name=t681e --direction=down
    [void](Wait-Until { @(Get-PaneWindows ([int64]$topE) | Where-Object { $_.Visible }).Count -eq 3 } 20)
    $againE = @(Get-PaneWindows ([int64]$topE))
    $reuseE = (Get-LogCount 'terminal pane reuses a parked window') - $reusedBefore
    $reusedOk = ($againE.Count -eq 3 -and @($againE | Where-Object { -not $_.Visible }).Count -eq 0 -and $reuseE -eq 2)
    if ($NegativeControl) { $reusedOk = -not $reusedOk }
    Assert $reusedOk "E5 two new panes take the parked windows: three children, none hidden (saw $($againE.Count), $(@($againE | Where-Object { -not $_.Visible }).Count) hidden; log: $reuseE reused)"
    Assert (Test-PaneLive -Exe $exe -Target 't681e' -Tmp $tmp -Tag 'E6') `
        'E6 a pane on a reused window is LIVE'
    Remove-Item Env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_PANE_LAYER -ErrorAction SilentlyContinue

    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI never became visible on the interactive desktop'
    # The try's last statement (body-complete-audit D1): an unwind above skips
    # it, so the verdict reads DID NOT FINISH instead of green.
    Complete-TestBody
}
finally {
    Remove-Item Env:GHOZTTY_PANE_REUSE -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_COMP_PRESENT -ErrorAction SilentlyContinue
    Remove-Item Env:GHOZTTY_PANE_LAYER -ErrorAction SilentlyContinue
    Kill-RepoInstances
    Remove-TestDesktop
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:fail -eq 0 -and -not $NegativeControl) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    # Continue: under Stop, a stderr line from the native call through 2>&1
    # would throw in PowerShell 5.1.
    $ErrorActionPreference = 'Continue'
    $gdRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $gdRepo 'scripts\guard-due.ps1') `
        update -Guard pane-hwnd-reap -Repo $gdRepo 2>&1 | ForEach-Object { "  $_" }
}
Write-TestVerdict -Label 'T681 PANE HWND REAP' -Pass $script:pass -Fail $script:fail
