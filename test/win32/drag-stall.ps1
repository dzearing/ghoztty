# @timing-sensitive - it measures frame-by-frame motion against a stalled UI thread, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# T2770 acceptance: a divider drag keeps moving through a UI-thread stall
# (and since T2815, a pane-sidebar edge drag too).
#
# THE DEFECT. Since T2769 a divider drag in the composition tree writes the
# pane visuals before its layout pass - on the window's own thread. Anything
# that blocks that thread (a slow paint, a handler that takes half a second)
# froze the edge under the hand until it came back.
#
# THE FIX. While a divider drag is live a composition thread
# (src/apprt/win32/CompDragThread.zig) wakes on the compositor clock, reads
# the cursor, extrapolates the dragged gutter from the model the window
# thread published at its last move (comp_drag.zig), and writes and commits
# the moving visuals itself, under a device lock the window thread shares.
#
# THE ORACLE. At button-up the app prints (GHOZTTY_PERF):
#
#   divider drag thread ticks=.. writes=.. ticks_in_stall=.. writes_in_stall=..
#                       clamped=.. lag_p95_us=.. lag_max_us=..
#
# `GHOZTTY_DEBUG_DRAG_STALL_MS` blocks the window thread at the drag's 6th
# move with a flag up, so the thread counts the frames it woke for inside the
# stall and the ones it wrote a new position in. The test desktop has no
# cursor, so `GHOZTTY_DEBUG_DRAG_CURSOR_FILE` points the thread at a file this
# script keeps writing the pointer's screen position into - from a thread of
# its own, on the same time-based path the posted moves follow, so the
# "cursor" keeps moving while the posted moves sit in the stalled queue.
#
# ARMS.
#   thread    : stall -StallMs, thread on. Every frame inside the stall writes.
#   off       : stall -StallMs, GHOZTTY_COMP_DRAG_THREAD=0. No thread at all:
#               nobody can move the edge until the window thread is back.
#   frozen    : stall -StallMs, thread on, but the pointer never leaves the
#               grab point - the oracle's own negative: an edge that does
#               not move must score zero writes in the stall.
#   nostall   : no stall, thread on: the thread's cursor-to-commit lag, held
#               under 2 ms, and its device-lock wait under 0.5 ms (T2814:
#               the `divider drag thread lag split` line), the window-thread
#               path's own figure from the same drag's comp line beside it.
#   sidebar   : T2815. The pane sidebar's EDGE dragged instead of a divider,
#               stall -StallMs, thread on. A sidebar-edge drag moves every
#               pane (each edge by its share of the width the panel takes),
#               so the thread follows a model measured from two layouts a few
#               px apart. Every frame inside the stall writes, and at
#               button-up every pane lands on its slot (`sidebar drag comp
#               landed=N off=0`): what the thread extrapolated is replaced by
#               the truth.
#   sidebar-off : the same with GHOZTTY_COMP_DRAG_THREAD=0: no thread at all
#               (the negative control - before T2815 this was every
#               sidebar-edge drag).
#   viewer    : T4085. A viewer split in on the right, its page hosted in
#               the window's composition tree (GHOZTTY_VIEWER_COMP=1), stall
#               -StallMs, thread on, commit-coherence oracle on
#               (GHOZTTY_COMMIT_COHERENCE=1). T4332: the page's leading edge is
#               on the gutter, which the desk draws, so the page (and the
#               address band and card mirror riding its offset) waits for the
#               window pass instead of riding the thread - `divider drag thread
#               viewers pages=N moving=N held=N` reads held>=1 - and no commit
#               carries the page apart from the bar (`drag commit coherence
#               ... gutter_splits=0`). The divider keeps advancing through the
#               stall with the terminal on the thread. Under T4085 the thread
#               carried the page, a tick ahead of the bar on 95-125 commits.
#   viewer-hwnd : the same with the knob off (the control): the page is a
#               child window, so the thread is given no viewer page at all.
#   sidebar-viewer : T4097. The viewer arm's scene, but the pane SIDEBAR's
#               edge dragged (the sidebar arm's drag): the sidebar model
#               measures the page like a terminal and carries it, band and
#               card mirror riding it - `sidebar drag thread viewers pages=N
#               moving=N` reads pages>=1 moving>=1, and every frame inside the
#               stall still writes.
#   sidebar-viewer-hwnd : the same with the knob off (the control): pages=0.
#   caploss, close, glide : T2816 - a drag ended by capture loss, by the
#               window closing, and a drag that folds/unfolds panes under the
#               live thread (described at Invoke-LifeArm). The close arm went
#               red on its first run: the thread outlived the window.
#
#   powershell -NoProfile -File test\win32\drag-stall.ps1            # -StallMs 500
#   powershell -NoProfile -File test\win32\drag-stall.ps1 -StallMs 50
param(
    [string]$ExePath,
    [int]$StallMs = 500,
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-dragstall$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $env:TEMP "ghoztty-drag-stall\$stamp-$PID"
New-Item -ItemType Directory -Force $outDir | Out-Null
$report = Join-Path $outDir 'report.txt'

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Rep([string]$m) { $m | Tee-Object -FilePath $report -Append | Write-Host }
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Rep "PASS  $label" }
    else { $script:fail++; $host.UI.WriteErrorLine("FAIL  $label"); "FAIL  $label" | Out-File -Append $report }
}
function Skip([string]$label) { $script:skipped++; Rep "SKIP  $label" }

# T2815: a sleeping display composes nothing, so the compositor clock the
# thread waits on barely ticks (2026-12-01 00:44, display off: 7 ticks in a
# 1.8 s drag, every arm, the unchanged divider arm too). Frame counts taken
# then measure the monitor, not the thread: those assertions SKIP with the
# reason instead of failing.
. (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
$display = 'unknown'
try { $display = Get-DisplayState } catch { }
$dark = ($display -eq 'off' -or $display -eq 'dimmed')
# The display state is only the EXCUSE; the tick count is the evidence. On
# 2026-12-01 11:07 Get-DisplayState read 'off' while the clock ticked normally
# (210 ticks per drag, 62 inside the stall), so skipping on $dark alone would
# never judge the check on this box. Skip only when the display is dark AND the
# arm saw fewer frames in the stall than the bar needs; with the frames there,
# the writes are judged whatever the display reports.
function ClockIdle($t, [int]$min) { $dark -and ($null -eq $t -or $t.TicksInStall -lt $min) }

$knobs = 'GHOZTTY_COMP_PANE_TREE', 'GHOZTTY_COMP_CHROME', 'GHOZTTY_PERF', 'GHOZTTY_COMP_DRAG_THREAD',
'GHOZTTY_DEBUG_DRAG_STALL_MS', 'GHOZTTY_DEBUG_DRAG_CURSOR_FILE', 'GHOZTTY_VIEWER_COMP', 'GHOZTTY_DIVIDER_GUTTER_VISUAL'
# The pointer the composition thread reads (GHOZTTY_DEBUG_DRAG_CURSOR_FILE),
# written on its own .NET thread every 2 ms along the drag's path.
Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Threading;
using System.Diagnostics;
public static class T2770CursorWriter {
    static Thread th;
    static volatile bool stop;
    public static volatile int Writes, Fails;
    public static Stopwatch Clock = new Stopwatch();
    public static void Start(string file, int x0, int y0, double speed, int halfMs, double holdTo) {
        stop = false; Writes = 0; Fails = 0; Clock.Reset();
        var ready = new ManualResetEvent(false);
        th = new Thread(() => {
            Clock.Start();
            ready.Set();
            string last = "";
            while (!stop && Clock.ElapsedMilliseconds < 2 * halfMs + 300) {
                double ms = Clock.Elapsed.TotalMilliseconds;
                int d = ms < holdTo ? 0 : ms <= halfMs ? (int)(speed * ms / 1000.0) : (int)(speed * Math.Max(0, 2 * halfMs - ms) / 1000.0);
                string line = (x0 + d) + " " + y0;
                if (line != last) {
                    try { File.WriteAllText(file, line); last = line; Writes++; } catch { Fails++; }
                }
                double next = ms + 2;
                while (!stop && Clock.Elapsed.TotalMilliseconds < next) Thread.SpinWait(64);
            }
        });
        th.IsBackground = true;
        th.Priority = ThreadPriority.AboveNormal;
        th.Start();
        ready.WaitOne(5000);
    }
    public static void Join() {
        stop = true;
        if (th != null) { th.Join(3000); th = null; }
    }
}
"@
# The caller's own oracle switch, put back on every arm but 'viewer' (T4332).
$callerCoherence = $env:GHOZTTY_COMMIT_COHERENCE
function Clear-Knobs { foreach ($k in $knobs) { Remove-Item "env:$k" -ErrorAction SilentlyContinue } }

function Kill-RepoInstances { [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500) }

function Get-VisiblePanes([IntPtr]$top) {
    return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
}

# The two panes an arm drags between: terminals, or (T4085) the terminal and
# the viewer host split in beside it.
function Get-ArmPanes([IntPtr]$top, [bool]$viewer) {
    $out = @(Get-VisiblePanes $top)
    if ($viewer) { $out += @(Get-TestChildWindows -Window $top -Class 'GhozttyViewer' | Where-Object Visible) }
    return @($out)
}

function Get-ThreadLines([string]$log, [string]$kind = 'divider') {
    $out = @()
    if (-not (Test-Path $log)) { return @() }
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag thread ticks=(\d+) writes=(\d+) ticks_in_stall=(\d+) ' +
                'writes_in_stall=(\d+) clamped=(\d+) lag_p95_us=(\d+) lag_max_us=(\d+)')) {
            $out += [pscustomobject]@{
                Ticks = [int]$Matches[1]; Writes = [int]$Matches[2]
                TicksInStall = [int]$Matches[3]; WritesInStall = [int]$Matches[4]
                Clamped = [int]$Matches[5]; LagP95 = [int]$Matches[6]; LagMax = [int]$Matches[7]
            }
        }
    }
    return @($out)
}

# T2814: the same lag split into lock wait, pose writes and the device Commit
# (plus the cursor read, which precedes the sample and is outside the lag).
function Get-SplitLine([string]$log, [string]$kind = 'divider') {
    if (-not (Test-Path $log)) { return $null }
    $last = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag thread lag split lock_p95_us=(\d+) lock_max_us=(\d+) write_p95_us=(\d+) ' +
                'write_max_us=(\d+) commit_p95_us=(\d+) commit_max_us=(\d+) read_p95_us=(\d+) read_max_us=(\d+)')) {
            $last = [pscustomobject]@{
                LockP95 = [int]$Matches[1]; LockMax = [int]$Matches[2]
                WriteP95 = [int]$Matches[3]; WriteMax = [int]$Matches[4]
                CommitP95 = [int]$Matches[5]; CommitMax = [int]$Matches[6]
                ReadP95 = [int]$Matches[7]; ReadMax = [int]$Matches[8]
            }
        }
    }
    return $last
}

function Get-CompLine([string]$log, [string]$kind = 'divider') {
    if (-not (Test-Path $log)) { return $null }
    $last = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag comp commits=(\d+) mean_commit_us=(\d+) max_commit_us=(\d+)')) {
            $last = [pscustomobject]@{ Commits = [int]$Matches[1]; MeanUs = [int]$Matches[2]; MaxUs = [int]$Matches[3] }
        }
    }
    return $last
}

# T4085: the composition-hosted viewer pages the thread moved with the
# panes (`<kind> drag thread viewers pages=N moving=N held=N`), the last
# drag's. Held (T4332): pages on the desk-drawn gutter left to the pass; -1
# from a build that predates the field.
function Get-ViewerLine([string]$log, [string]$kind = 'divider') {
    if (-not (Test-Path $log)) { return $null }
    $last = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag thread viewers pages=(\d+) moving=(\d+)(?: held=(\d+))?')) {
            $held = if ($Matches[3]) { [int]$Matches[3] } else { -1 }
            $last = [pscustomobject]@{ Pages = [int]$Matches[1]; Moving = [int]$Matches[2]; Held = $held }
        }
    }
    return $last
}

# T4330/T4332: the commit-coherence oracle's summary for the last drag
# (`<kind> drag commit coherence commits=N splits=N gutter_splits=N
# gutter_pairs=N`), when GHOZTTY_COMMIT_COHERENCE was on.
function Get-CoherenceLine([string]$log, [string]$kind = 'divider') {
    if (-not (Test-Path $log)) { return $null }
    $last = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag commit coherence commits=(\d+) splits=(\d+) gutter_splits=(\d+) gutter_pairs=(\d+)')) {
            $last = [pscustomobject]@{ Commits = [int]$Matches[1]; Splits = [int]$Matches[2]; GutterSplits = [int]$Matches[3]; GutterPairs = [int]$Matches[4] }
        }
    }
    return $last
}

# Where the drag left the panes (T2769's `<kind> drag comp landed=N off=N`).
function Get-LandLine([string]$log, [string]$kind) {
    if (-not (Test-Path $log)) { return $null }
    $last = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ($kind + ' drag comp landed=(\d+) off=(\d+)')) {
            $last = [pscustomobject]@{ Landed = [int]$Matches[1]; Off = [int]$Matches[2] }
        }
    }
    return $last
}

# The pointer's path, in px from the grab point, at t ms: out at $speed px/s
# for $halfMs, then back.
$speed = 300.0
$halfMs = 900
function PathAt([double]$ms, [double]$holdTo = -1, [double]$v = $speed) {
    # The frozen arm holds the pointer still at the grab point until $holdTo.
    if ($ms -lt $holdTo) { return 0 }
    if ($ms -le $halfMs) { return [int]($v * $ms / 1000.0) }
    $back = [math]::Max(0, 2 * $halfMs - $ms)
    return [int]($v * $back / 1000.0)
}

# The sidebar arms' pointer speed (T2815), px/s: slower than a divider's so
# the panel stays inside its 180..380 DIP range through the stall, still past
# a px per frame at 120 Hz. Signed: toward whichever side has more room.
$sidebarSpeed = 150.0

# One arm: a fresh instance, one split, one drag along the path - of the root
# divider, or (the sidebar arms, T2815) of the expanded pane sidebar's edge.
# Returns @{ Thread = <line or $null>; Comp = <line>; Started = <n>; ... }.
function Invoke-Arm([string]$arm) {
    $log = Join-Path $outDir "$arm-stderr.log"
    $cursorFile = Join-Path $outDir "$arm-cursor.txt"
    $kind = if ($arm -like 'sidebar*') { 'sidebar' } else { 'divider' }
    Kill-RepoInstances
    Clear-Knobs
    $env:GHOZTTY_COMP_PANE_TREE = '1'
    $env:GHOZTTY_COMP_CHROME = '1'
    $env:GHOZTTY_PERF = '1'
    $env:GHOZTTY_DEBUG_DRAG_CURSOR_FILE = $cursorFile
    if ($arm -ne 'nostall') { $env:GHOZTTY_DEBUG_DRAG_STALL_MS = "$StallMs" }
    if ($arm -eq 'off' -or $arm -eq 'sidebar-off') { $env:GHOZTTY_COMP_DRAG_THREAD = '0' }
    # T4085: the viewer arms split a viewer in on the right instead of a
    # terminal - its page composition-hosted in 'viewer', a child window in
    # 'viewer-hwnd' (the negative control: nothing for the thread to take).
    # T4097: the sidebar-viewer arms are the same scene under a sidebar drag.
    $viewerArm = ($arm -like 'viewer*' -or $arm -like 'sidebar-viewer*')
    $viewerComp = ($arm -eq 'viewer' -or $arm -eq 'sidebar-viewer')
    # T4081: composition is the default, so the child-window controls opt out.
    if ($viewerComp) { $env:GHOZTTY_VIEWER_COMP = '1' } elseif ($viewerArm) { $env:GHOZTTY_VIEWER_COMP = '0' }
    # T4332: the divider viewer arm scores its commits with the oracle; every
    # other arm runs with whatever the caller set.
    if ($arm -eq 'viewer') { $env:GHOZTTY_COMMIT_COHERENCE = '1' }
    elseif ($null -ne $callerCoherence) { $env:GHOZTTY_COMMIT_COHERENCE = $callerCoherence }
    else { Remove-Item env:GHOZTTY_COMMIT_COHERENCE -ErrorAction SilentlyContinue }
    # T4294: the gutter arms drag in the flat style, whose gutter carries a
    # line and bar; 'gutter' puts the dragged gutter up as its own visual.
    $gutterArm = ($arm -like 'gutter*')
    # On by default since 2026-12-18; the control opts out with =0.
    if ($arm -eq 'gutter') { $env:GHOZTTY_DIVIDER_GUTTER_VISUAL = '1' } elseif ($arm -eq 'gutter-off') { $env:GHOZTTY_DIVIDER_GUTTER_VISUAL = '0' }
    $page = Join-Path $outDir "$arm-page.html"
    if ($viewerArm) { Set-Content -LiteralPath $page -Value '<!doctype html><html><body style="background:#2a6"><h1>T4085</h1></body></html>' -Encoding ascii }
    $launch = @('--config-default-files=false', '--background=#101014', '--session-persistence=false')
    if ($kind -eq 'sidebar') { $launch += '--macos-pane-sidebar=expanded' }
    if ($gutterArm) { $launch += '--macos-pane-style=flat' }
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -Arguments $launch
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { throw "no window for arm $arm" }
        # Wide enough for the expanded panel (720 DIP and up) at any scale
        # this box runs.
        $width = if ($kind -eq 'sidebar') { 1600 } else { 1400 }
        [void](Set-TestWindowPos -Window ([IntPtr]$top) -X 40 -Y 40 -Width $width -Height 800)
        Start-Sleep -Milliseconds 800
        if ($viewerArm) { [void](Invoke-Cli @('+split', '--direction=right', "--view=$page")) }
        else { & $exe +split --direction=right 2>&1 | Out-Null }
        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            if (@(Get-ArmPanes ([IntPtr]$top) $viewerArm).Count -ge 2) { break }
        }
        # A viewer's page is hung in the tree once its web view is up.
        if ($viewerComp) {
            for ($t = 0; $t -lt 60; $t++) {
                if (@(Select-String -LiteralPath $log -Pattern 'page hosted in the window.s composition tree' -ErrorAction SilentlyContinue).Count -ge 1) { break }
                Start-Sleep -Milliseconds 250
            }
        }
        Start-Sleep -Milliseconds 600
        $panes = @(Get-ArmPanes ([IntPtr]$top) $viewerArm | Sort-Object Left)
        if ($panes.Count -lt 2) { throw "arm ${arm}: the split never showed two panes" }
        $target = [IntPtr]$top
        $v = $speed
        if ($kind -eq 'sidebar') {
            $sb = @(Get-TestChildWindows -Window ([IntPtr]$top) -Class 'GhozttyPaneSidebar' | Where-Object Visible) | Select-Object -First 1
            if ($null -eq $sb) { throw "arm ${arm}: no visible pane sidebar" }
            # The grip (drag-perf.ps1's sidebar shape): elevated, the window's
            # gutter between the panel's card and the first pane; flat, the
            # last pixels inside the sidebar's own column.
            if ($panes[0].Left - $sb.Right -ge 2) {
                $x0 = [int](($sb.Right + $panes[0].Left) / 2)
            } else {
                $target = [IntPtr]$sb.Hwnd
                $x0 = $sb.Right - 2
            }
            $y0 = [int](($sb.Top + $sb.Bottom) / 2)
        } else {
            $x0 = [int](($panes[0].Right + $panes[1].Left) / 2)
            $y0 = [int](($panes[0].Top + $panes[0].Bottom) / 2)
        }
        Set-Content -LiteralPath $cursorFile -Value "$x0 $y0" -Encoding ascii

        $logFrom = @(Get-Content $log -ErrorAction SilentlyContinue).Count
        [void](Send-TestMouse -Window $top -Target $target -X $x0 -Y $y0 -Action down -HoldMs 0)
        Start-Sleep -Milliseconds 120
        $fromDip = $null
        if ($kind -eq 'sidebar') {
            # The panel's width at the press (its `edge drag start ... from=`
            # line): drag toward the side with more room, so the stall's
            # frames never sit at the 180/380 DIP bound.
            for ($t = 0; $t -lt 20 -and $null -eq $fromDip; $t++) {
                foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue | Select-Object -Skip $logFrom)) {
                    if ($l -match 'pane sidebar edge drag start .* from=(\d+)') { $fromDip = [int]$Matches[1] }
                }
                if ($null -eq $fromDip) { Start-Sleep -Milliseconds 100 }
            }
            if ($null -eq $fromDip) { throw "arm ${arm}: the press did not start a sidebar edge drag" }
            $v = if ((380 - $fromDip) -ge ($fromDip - 180)) { $sidebarSpeed } else { -$sidebarSpeed }
        }

        # The cursor-file writer: a compiled thread of its own, so it keeps the
        # "cursor" moving while a posted move waits behind the stall. (A
        # PowerShell runspace was tried first: it came up hundreds of ms late
        # and was starved at random, and a cursor that did not move scored as
        # a thread that did not write.) The frozen arm never leaves the grab
        # point, posted moves and cursor alike.
        $holdTo = if ($arm -eq 'frozen') { 1e9 } else { -1 }
        [T2770CursorWriter]::Start($cursorFile, $x0, $y0, $v, $halfMs, $holdTo)
        $clock = [T2770CursorWriter]::Clock

        # The posted moves on the same path until the path is done. One may
        # block for the whole stall; the next one picks the path up where the
        # clock says it is.
        while ($clock.ElapsedMilliseconds -lt (2 * $halfMs)) {
            $d = PathAt $clock.ElapsedMilliseconds $holdTo $v
            [void](Send-TestMouse -Window $top -Target $target -X ($x0 + $d) -Y $y0 -Action move -HoldMs 0)
            Start-Sleep -Milliseconds 10
        }
        [void](Send-TestMouse -Window $top -Target $target -X $x0 -Y $y0 -Action up -HoldMs 0)
        [T2770CursorWriter]::Join()
        Rep ("  {0,-8} cursor writer: {1} writes, {2} collisions{3}" -f $arm, [T2770CursorWriter]::Writes, [T2770CursorWriter]::Fails,
            $(if ($null -ne $fromDip) { "; panel from $fromDip DIP, pointer $v px/s" } else { '' }))

        $off = ($arm -eq 'off' -or $arm -eq 'sidebar-off')
        $th = $null; $comp = $null
        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            $comp = Get-CompLine $log $kind
            $lines = @(Get-ThreadLines $log $kind)
            if ($lines.Count -gt 0) { $th = $lines[$lines.Count - 1] }
            if ($null -ne $comp -and ($off -or $null -ne $th)) { break }
        }
        $started = @(Select-String -LiteralPath $log -Pattern "$kind drag composition thread started" -ErrorAction SilentlyContinue).Count
        $stalls = @(Select-String -LiteralPath $log -Pattern "drag debug stall ms=$StallMs" -ErrorAction SilentlyContinue).Count
        # Why a stall tick wrote nothing (same travel / no model / dead / no cursor).
        $skips = @(Select-String -LiteralPath $log -Pattern "$kind drag thread stall skips (.*)$" -ErrorAction SilentlyContinue |
            ForEach-Object { $_.Matches[0].Groups[1].Value }) | Select-Object -Last 1
        $hosted = @(Select-String -LiteralPath $log -Pattern 'page hosted in the window.s composition tree' -ErrorAction SilentlyContinue).Count
        # T4294: the dragged gutter's own visual, up and down, and any failure.
        $gutter = @{
            Up     = (Get-Count $log 'divider gutter visual up at')
            Down   = (Get-Count $log 'divider gutter visual down')
            Failed = (Get-Count $log 'chrome gutter visual failed')
        }
        return @{ Thread = $th; Comp = $comp; Split = (Get-SplitLine $log $kind); Started = $started; Stalls = $stalls
            Lines = @(Get-ThreadLines $log $kind).Count; Skips = $skips; Land = (Get-LandLine $log $kind)
            Viewers = (Get-ViewerLine $log $kind); Hosted = $hosted; Gutter = $gutter; Coherence = (Get-CoherenceLine $log $kind)
            # T4074: the viewer host faded across a divider drag, and put back.
            Fade = @{ Faded = (Get-Count $log 'host faded for the drag'); Shown = (Get-Count $log 'host shown again after the drag') } }
    } finally {
        [T2770CursorWriter]::Join()
        Kill-RepoInstances
        Clear-Knobs
    }
}

function Invoke-Cli([string[]]$argv) {
    $out = Join-Path $outDir "cli-$PID.txt"
    $quoted = ($argv | ForEach-Object { '"' + $_.Replace('"', '\"') + '"' }) -join ' '
    cmd /c "`"$exe`" $quoted > `"$out`" 2>&1" | Out-Null
    $raw = if (Test-Path $out) { Get-Content $out -Raw } else { '' }
    Remove-Item $out -ErrorAction SilentlyContinue
    if ($null -eq $raw) { return '' }
    return $raw.Trim()
}

# The window's first (leftmost) pane id, from +list --json.
function Get-FirstPaneId([IntPtr]$top) {
    $j = try { Invoke-Cli @('+list', '--json') | ConvertFrom-Json } catch { $null }
    if ($null -eq $j -or -not $j.success) { return $null }
    foreach ($w in @($j.data.windows | ForEach-Object { $_ })) {
        if ([string]$w.id -ne [string]$top.ToInt64()) { continue }
        $n = @($w.tabs | ForEach-Object { $_ })[0].splits
        while ($n -and $n.type -ne 'leaf') { $n = $n.left }
        if ($n) { return [string]$n.terminal.id }
    }
    return $null
}

function Get-Count([string]$log, [string]$pattern) {
    return @(Select-String -LiteralPath $log -Pattern $pattern -ErrorAction SilentlyContinue).Count
}

# What a crashed app leaves in its stderr: a Zig panic (a failed
# std.debug.assert included - CompDragThread.publish/invalidate assert the
# device lock, T2770) or an access violation.
$crashPattern = 'panic:|reached unreachable|assertion failure|Segmentation fault|access violation|0xc0000005'

# T2816: the drag's ENDINGS the button-up arms never reach, and a drag that
# runs glides while the thread is live.
#   caploss : the capture is taken away mid-drag (WM_CANCELMODE - what Windows
#             itself sends when Alt+Tab or a system modal takes the mouse,
#             whose DefWindowProc releases the capture, so the app gets a real
#             WM_CAPTURECHANGED). No button-up is ever sent until the end: the
#             thread's line must be written by the capture loss alone, and the
#             moves still arriving after it must not start a second thread.
#   close   : the window is closed mid-drag, thread running. The thread is
#             joined before the device it holds goes (deinit, or the capture
#             loss the destroy sends first): its line is written, the app
#             exits, and nothing in its stderr says it crashed.
#   glide   : the stress run. Four equal panes, the first divider dragged
#             720 px out (folding panes into strips, a glide) and back
#             (unfolding, another), twice, thread on. The glides write the
#             same visuals on the window thread while the thread is live; a
#             device-use race trips the lock assertion (a panic in a debug
#             build) or leaves a pane off its slot at button-up.
function Invoke-LifeArm([string]$arm) {
    $log = Join-Path $outDir "$arm-stderr.log"
    $cursorFile = Join-Path $outDir "$arm-cursor.txt"
    Kill-RepoInstances
    Clear-Knobs
    $env:GHOZTTY_COMP_PANE_TREE = '1'
    $env:GHOZTTY_COMP_CHROME = '1'
    $env:GHOZTTY_PERF = '1'
    $env:GHOZTTY_DEBUG_DRAG_CURSOR_FILE = $cursorFile
    $launch = @('--config-default-files=false', '--background=#101014', '--session-persistence=false',
        '--confirm-close-surface=false', '--quit-after-last-window-closed=true')
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -Arguments $launch
    $res = @{ Arm = $arm; Setup = $null; Started = 0; Lines = 0; Thread = $null; Land = $null; Crash = 0
        BeforeUp = -1; StartedBeforeEnd = 0; Exited = $null; Glide = 0; Folded = 0; Unfolded = 0; Leak = 0; SlotDrift = -1; After = 0 }
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { $res.Setup = 'no window'; return $res }
        $top = [IntPtr]$top
        $width = if ($arm -eq 'glide') { 1600 } else { 1400 }
        [void](Set-TestWindowPos -Window $top -X 40 -Y 40 -Width $width -Height 800)
        Start-Sleep -Milliseconds 800 # settle: the window's first layout at the new size, as Invoke-Arm waits
        $want = if ($arm -eq 'glide') { 4 } else { 2 }
        for ($n = 1; $n -lt $want; $n++) {
            # Split the rightmost pane each time, so the row reads p1 | p2 | ...
            $argv = @('+split', '--direction=right', "--name=p$($n + 1)")
            if ($n -gt 1) { $argv += "--pane=p$n" }
            [void](Invoke-Cli $argv)
            for ($t = 0; $t -lt 40; $t++) {
                Start-Sleep -Milliseconds 250
                if (@(Get-VisiblePanes $top).Count -ge ($n + 1)) { break }
            }
        }
        if ($want -gt 2) {
            # Equal widths, so the first divider's 720 px folds the panes past
            # their minimum (drag-glide.ps1's scene, without the viewer).
            $p1 = Get-FirstPaneId $top
            if (-not $p1) { $res.Setup = '+list named no first pane'; return $res }
            $layout = [ordered]@{ direction = 'horizontal'; ratio = 25; left = [ordered]@{ pane = $p1 }
                right = [ordered]@{ direction = 'horizontal'; ratio = 33.3333; left = [ordered]@{ pane = 'p2' }
                    right = [ordered]@{ direction = 'horizontal'; ratio = 50; left = [ordered]@{ pane = 'p3' }; right = [ordered]@{ pane = 'p4' } } } }
            $json = $layout | ConvertTo-Json -Depth 20 -Compress
            $r = Invoke-Cli @('+rearrange', "--target=$p1", "--layout=$json")
            if ($r -match '(?i)error|unknown|not found|invalid') { $res.Setup = "+rearrange: $r"; return $res }
        }
        Start-Sleep -Milliseconds 900 # settle: the split/rearrange layout lands before the panes are measured for the grab point
        $panes = @(Get-VisiblePanes $top | Sort-Object Left)
        if ($panes.Count -lt $want) { $res.Setup = "the splits showed $($panes.Count) panes, want $want"; return $res }
        $x0 = [int](($panes[0].Right + $panes[1].Left) / 2)
        $y0 = [int](($panes[0].Top + $panes[0].Bottom) / 2)
        Set-Content -LiteralPath $cursorFile -Value "$x0 $y0" -Encoding ascii
        Rep ("  {0,-8} row: {1}" -f $arm, (($panes | ForEach-Object { "$($_.Left)-$($_.Right)" }) -join ', '))

        [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y0 -Action down -HoldMs 0)
        Start-Sleep -Milliseconds 120 # settle: the press takes the capture before the first move, as Invoke-Arm does
        $startPat = 'divider drag composition thread started'
        $linePat = 'divider drag thread ticks='

        if ($arm -eq 'glide') {
            # 720 px out in 600 ms and back, twice: each way crosses the fold
            # point, so a glide runs under the live drag each time.
            $gSpeed = 1200.0; $gHalf = 600
            for ($cycle = 0; $cycle -lt 2; $cycle++) {
                [T2770CursorWriter]::Start($cursorFile, $x0, $y0, $gSpeed, $gHalf, -1)
                $clock = [T2770CursorWriter]::Clock
                while ($clock.ElapsedMilliseconds -lt (2 * $gHalf)) {
                    $d = PathAt $clock.ElapsedMilliseconds -1 $gSpeed
                    $ms = $clock.ElapsedMilliseconds
                    if ($ms -gt $gHalf) { $d = [int]($gSpeed * [math]::Max(0, 2 * $gHalf - $ms) / 1000.0) }
                    [void](Send-TestMouse -Window $top -Target $top -X ($x0 + $d) -Y $y0 -Action move -HoldMs 0)
                    Start-Sleep -Milliseconds 10
                }
                [T2770CursorWriter]::Join()
            }
            # The unfold glide lands under the button: hold it until the
            # stack's fold/unfold lines stop coming (a debug build's glide,
            # on a dark display, takes seconds), so the landed line at
            # button-up judges where the drag left the panes rather than a
            # glide still in flight.
            # No new glide for two seconds (at most ten): the posted moves
            # sit queued behind passes that take hundreds of ms here.
            $quiet = 0; $last = -1
            for ($t = 0; $t -lt 33 -and $quiet -lt 7; $t++) {
                Start-Sleep -Milliseconds 300
                $gs = Get-Count $log 'stack glide first tick'
                if ($gs -eq $last) { $quiet++ } else { $quiet = 0; $last = $gs }
            }
            $res.Folded = Get-Count $log 'stack fold'
            $res.Unfolded = Get-Count $log 'stack unfold'
        } else {
            [T2770CursorWriter]::Start($cursorFile, $x0, $y0, $speed, $halfMs, -1)
            $clock = [T2770CursorWriter]::Clock
            # Out for ~450 ms with the thread running, then the ending.
            while ($clock.ElapsedMilliseconds -lt 450) {
                [void](Send-TestMouse -Window $top -Target $top -X ($x0 + (PathAt $clock.ElapsedMilliseconds)) -Y $y0 -Action move -HoldMs 0)
                Start-Sleep -Milliseconds 10
            }
            $res.StartedBeforeEnd = Get-Count $log $startPat
            if ($arm -eq 'caploss') {
                # -NegativeControl leaves the capture alone: the thread is then
                # still live at the check below, which must go red.
                if (-not $NegativeControl) { [void](Invoke-TestMessage -Window $top -Message 0x001F) } # WM_CANCELMODE
                # Moves keep arriving after it, as they would from a hand that
                # has not noticed: none of them may start a drag again.
                while ($clock.ElapsedMilliseconds -lt 900) {
                    [void](Send-TestMouse -Window $top -Target $top -X ($x0 + (PathAt $clock.ElapsedMilliseconds)) -Y $y0 -Action move -HoldMs 0)
                    Start-Sleep -Milliseconds 10
                }
                Start-Sleep -Milliseconds 400 # settle: the queued moves drain, so a second thread would have started by now
                $res.BeforeUp = Get-Count $log $linePat
                [T2770CursorWriter]::Join()
            } else {
                Send-TestWindowClose -Window $top | Out-Null
                [T2770CursorWriter]::Join()
                $deadline = (Get-Date).AddSeconds(20)
                while ((Get-Date) -lt $deadline -and (Get-Process -Id $app.Pid -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 200 }
                $res.Exited = -not (Get-Process -Id $app.Pid -ErrorAction SilentlyContinue)
            }
        }
        if ($arm -ne 'close') {
            [void](Send-TestMouse -Window $top -Target $top -X $x0 -Y $y0 -Action up -HoldMs 0)
        }
        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            if (@(Get-ThreadLines $log).Count -gt 0 -and ($arm -eq 'close' -or $null -ne (Get-LandLine $log 'divider'))) { break }
        }
        Start-Sleep -Milliseconds 300 # settle: the drag's other perf lines follow its thread line
        if ($arm -eq 'glide') {
            # Settled: the glides' rest line (`stack glide child moves=`,
            # once nothing is gliding), then where the windows stand. The
            # pointer came back to the grab point, so every pane is back on
            # the slot it started from.
            for ($t = 0; $t -lt 40 -and (Get-Count $log 'stack glide child moves=') -eq 0; $t++) { Start-Sleep -Milliseconds 250 }
            Start-Sleep -Milliseconds 500 # settle: the landing's last child moves follow its rest line
            $after = @(Get-VisiblePanes $top | Sort-Object Left)
            $res.SlotDrift = -1
            if ($after.Count -eq $panes.Count) {
                $res.SlotDrift = 0
                for ($i = 0; $i -lt $after.Count; $i++) {
                    foreach ($edge in 'Left', 'Right', 'Top', 'Bottom') {
                        $dd = [math]::Abs($after[$i].$edge - $panes[$i].$edge)
                        if ($dd -gt $res.SlotDrift) { $res.SlotDrift = $dd }
                    }
                }
            }
            $res.After = $after.Count
        }
        $lines = @(Get-ThreadLines $log)
        $res.Started = Get-Count $log $startPat
        $res.Lines = $lines.Count
        if ($lines.Count -gt 0) { $res.Thread = $lines[$lines.Count - 1] }
        $res.Land = Get-LandLine $log 'divider'
        $res.Crash = Get-Count $log $crashPattern
        # The debug allocator's leak report at exit names the thread's own
        # allocation when nothing stopped it (the pre-T2816 close).
        $res.Leak = Get-Count $log 'CompDragThread\.zig:\d+:\d+: .* in start'
        $res.Glide = @(Get-Content $log -ErrorAction SilentlyContinue | ForEach-Object {
                if ($_ -match 'divider glide ticks=(\d+)') { [int]$Matches[1] } } | Measure-Object -Sum).Sum
        if ($null -eq $res.Glide) { $res.Glide = 0 }
        return $res
    } finally {
        [T2770CursorWriter]::Join()
        Kill-RepoInstances
        Clear-Knobs
    }
}

$td = New-TestDesktop -Interactive:$Interactive
try {
    Rep "T2770 drag through a UI-thread stall, $stamp"
    Rep "  exe: $exe   stall: $StallMs ms   path: $speed px/s out and back, $halfMs ms each way   display: $display"
    $r = @{}
    foreach ($arm in 'thread', 'off', 'frozen', 'nostall', 'sidebar', 'sidebar-off', 'viewer', 'viewer-hwnd', 'sidebar-viewer', 'sidebar-viewer-hwnd', 'gutter', 'gutter-off') {
        $r[$arm] = Invoke-Arm $arm
        $t = $r[$arm].Thread; $c = $r[$arm].Comp
        Rep ("  {0,-11} thread: {1}   comp: {2}   started={3} stalls={4}" -f $arm,
            $(if ($t) { "ticks=$($t.Ticks) writes=$($t.Writes) in_stall=$($t.WritesInStall)/$($t.TicksInStall) clamped=$($t.Clamped) lag_p95=$($t.LagP95)us max=$($t.LagMax)us" } else { 'none' }),
            $(if ($c) { "commits=$($c.Commits) mean=$($c.MeanUs)us max=$($c.MaxUs)us" } else { 'none' }),
            $r[$arm].Started, $r[$arm].Stalls)
        if ($r[$arm].Skips) { Rep ("  {0,-8} stall skips: {1}" -f $arm, $r[$arm].Skips) }
        $sp = $r[$arm].Split
        if ($sp) {
            Rep ("  {0,-8} lag split p95/max us: lock {1}/{2}  write {3}/{4}  commit {5}/{6}   (cursor read, outside the lag: {7}/{8})" -f $arm,
                $sp.LockP95, $sp.LockMax, $sp.WriteP95, $sp.WriteMax, $sp.CommitP95, $sp.CommitMax, $sp.ReadP95, $sp.ReadMax)
        }
    }
    Rep ''
    $th = $r['thread'].Thread
    $stalled = ($StallMs -gt 0)
    if ($stalled) {
        Assert ($r['thread'].Stalls -ge 1 -and $r['off'].Stalls -ge 1) "the seam stalled the window thread $StallMs ms in the thread and off arms"
        # At least 60% of the stall's frames at 60 Hz woke the thread, and
        # every frame of it but two (the stall's edges) wrote a new position.
        $minTicks = [math]::Floor(0.6 * $StallMs / 16.7)
        $adv = ($null -ne $th -and $th.TicksInStall -ge $minTicks -and $th.WritesInStall -ge ($th.TicksInStall - 2) -and $th.WritesInStall -gt 0)
        if ($NegativeControl) { $adv = -not $adv }
        $advLabel = ("thread on: the edge kept advancing through the stall - " +
            "$(if ($th) { "$($th.WritesInStall) writes in $($th.TicksInStall) frames inside it" } else { 'no thread line' }) (want >= $minTicks frames, all but 2 writing)")
        if (ClockIdle $th $minTicks) { Skip "$advLabel - NOT JUDGED: the display is $display, so the compositor clock is not ticking" }
        else { Assert $adv $advLabel }
    }
    Assert ($null -eq $r['off'].Thread -and $r['off'].Started -eq 0 -and $null -ne $r['off'].Comp) `
    ("thread off: no composition thread at all (started=$($r['off'].Started)), the T2769 window-thread path alone " +
        "($(if ($r['off'].Comp) { "$($r['off'].Comp.Commits) commits" } else { 'no comp line' })) - nobody to move the edge in a stall")
    if ($stalled) {
        $fz = $r['frozen'].Thread
        Assert ($null -ne $fz -and $fz.TicksInStall -gt 0 -and $fz.WritesInStall -le 1) `
        ("the oracle can go red: with the cursor held still through the stall the thread wrote " +
            "$(if ($fz) { "$($fz.WritesInStall) times in $($fz.TicksInStall) frames" } else { '(no line)' })")
    }
    $ns = $r['nostall'].Thread
    $nc = $r['nostall'].Comp
    # The bar was half a 60 Hz frame while T2770 read 0.7-4.4 ms p95. T2814
    # split that figure and found it was this script's own cursor FILE read
    # (3-6 ms p95, 42 ms worst), timed inside the lag; from the sample on, the
    # lag is 0.2-0.25 ms p95 in a debug build, lock wait ~1 us, and the rest is
    # the device Commit - the window path's own Commit cost (its comp line:
    # ~130 us mean, ~270 us max). So the bar is 2 ms, and the lock wait gets
    # one of its own: a window thread holding the lock across its layout pass
    # (T2770's first cut) shows up there first, as milliseconds. The
    # window-thread figure beside it is that path's best case - from the
    # move's start, not counting the time the move waited in the queue.
    $nsp = $r['nostall'].Split
    $lagOk = ($null -ne $ns -and $ns.Writes -gt 0 -and $ns.LagP95 -lt 2000)
    if ($NegativeControl) { $lagOk = -not $lagOk }
    Assert $lagOk ("no stall: cursor-to-commit p95 under 2 ms " +
        "($(if ($ns) { "$($ns.LagP95)us p95, $($ns.LagMax)us max over $($ns.Writes) writes" } else { 'no line' }); " +
        "the window-thread path in the same drag: $(if ($nc) { "$($nc.MeanUs)us mean, $($nc.MaxUs)us max" } else { 'no comp line' }))")
    $lockOk = ($null -ne $nsp -and $nsp.LockP95 -lt 500)
    if ($NegativeControl) { $lockOk = -not $lockOk }
    Assert $lockOk ("no stall: the thread's wait for the device lock p95 under 0.5 ms - the window thread holds it " +
        "only around its own writes ($(if ($nsp) { "lock $($nsp.LockP95)us p95 / $($nsp.LockMax)us max, commit $($nsp.CommitP95)us p95" } else { 'no lag split line' }))")
    $life = $true
    foreach ($arm in 'thread', 'frozen', 'nostall') { if ($r[$arm].Started -ne 1 -or $r[$arm].Lines -ne 1) { $life = $false } }
    Assert $life ("one thread per drag, stopped at button-up: started/line counts " +
        (($('thread', 'frozen', 'nostall') | ForEach-Object { "$_ $($r[$_].Started)/$($r[$_].Lines)" }) -join ', '))

    # T2815: the pane sidebar's edge, through the same stall.
    $sbt = $r['sidebar'].Thread
    if ($stalled) {
        Assert ($r['sidebar'].Stalls -ge 1 -and $r['sidebar-off'].Stalls -ge 1) "the seam stalled the window thread $StallMs ms in both sidebar arms"
        $sadv = ($null -ne $sbt -and $sbt.TicksInStall -ge $minTicks -and $sbt.WritesInStall -ge ($sbt.TicksInStall - 2) -and $sbt.WritesInStall -gt 0)
        if ($NegativeControl) { $sadv = -not $sadv }
        $sadvLabel = ("sidebar edge, thread on: the panes kept following the edge through the stall - " +
            "$(if ($sbt) { "$($sbt.WritesInStall) writes in $($sbt.TicksInStall) frames inside it" } else { 'no sidebar thread line' }) (want >= $minTicks frames, all but 2 writing)")
        if (ClockIdle $sbt $minTicks) { Skip "$sadvLabel - NOT JUDGED: the display is $display, so the compositor clock is not ticking" }
        else { Assert $sadv $sadvLabel }
    }
    Assert ($null -eq $r['sidebar-off'].Thread -and $r['sidebar-off'].Started -eq 0 -and $null -ne $r['sidebar-off'].Comp) `
    ("sidebar edge, thread off: no composition thread (started=$($r['sidebar-off'].Started)), the window thread alone " +
        "($(if ($r['sidebar-off'].Comp) { "$($r['sidebar-off'].Comp.Commits) commits" } else { 'no comp line' })) - the pre-T2815 sidebar drag")
    $sl = $r['sidebar'].Land
    Assert ($null -ne $sl -and $sl.Landed -ge 2 -and $sl.Off -eq 0) `
    ("sidebar edge: at button-up every pane is back on its slot, nothing the thread extrapolated left on screen " +
        "($(if ($sl) { "landed=$($sl.Landed) off=$($sl.Off)" } else { 'no landed line' }))")
    Assert ($r['sidebar'].Started -eq 1 -and $r['sidebar'].Lines -eq 1) `
    ("sidebar edge: one thread for the drag, stopped at button-up (started/lines $($r['sidebar'].Started)/$($r['sidebar'].Lines))")

    # T4332: a composition-hosted viewer page whose edge is on the dragged
    # gutter waits for the window pass that draws the gutter, instead of
    # riding the thread a tick ahead of it (T4085's shape, which T4330's
    # oracle caught apart from the bar on 95-125 commits of a drag).
    $vw = $r['viewer']; $vl = $vw.Viewers; $vt = $vw.Thread; $vc = $vw.Coherence
    Assert ($vw.Hosted -ge 1) "viewer, knob on: the page was hosted in the window's composition tree (hosted lines: $($vw.Hosted))"
    $vOk = ($null -ne $vl -and $vl.Held -ge 1 -and $vl.Pages -eq 0)
    if ($NegativeControl) { $vOk = -not $vOk }
    Assert $vOk ("viewer, knob on: the page on the desk-drawn gutter was held to the window pass, not handed to the thread " +
        "($(if ($vl) { "pages=$($vl.Pages) moving=$($vl.Moving) held=$($vl.Held)" } else { 'no viewers line' }))")
    $vcOk = ($null -ne $vc -and $vc.Commits -gt 0 -and $vc.GutterPairs -ge 1 -and $vc.GutterSplits -eq 0)
    if ($NegativeControl) { $vcOk = -not $vcOk }
    Assert $vcOk ("viewer, knob on: no commit carried the page apart from the divider bar " +
        "($(if ($vc) { "commits=$($vc.Commits) splits=$($vc.Splits) gutter_splits=$($vc.GutterSplits) gutter_pairs=$($vc.GutterPairs)" } else { 'no commit coherence line' }))")
    if ($stalled) {
        $vadv = ($null -ne $vt -and $vt.TicksInStall -ge $minTicks -and $vt.WritesInStall -ge ($vt.TicksInStall - 2) -and $vt.WritesInStall -gt 0)
        $vadvLabel = ("viewer, knob on: the divider kept advancing through the stall beside the held page - " +
            "$(if ($vt) { "$($vt.WritesInStall) writes in $($vt.TicksInStall) frames inside it" } else { 'no thread line' }) (want >= $minTicks frames, all but 2 writing)")
        if (ClockIdle $vt $minTicks) { Skip "$vadvLabel - NOT JUDGED: the display is $display, so the compositor clock is not ticking" }
        else { Assert $vadv $vadvLabel }
    }
    $hv = $r['viewer-hwnd'].Viewers
    Assert ($r['viewer-hwnd'].Hosted -eq 0 -and $null -ne $hv -and $hv.Pages -eq 0) `
    ("viewer, knob off (the control): a child-window page gives the thread nothing to move " +
        "($(if ($hv) { "pages=$($hv.Pages)" } else { 'no viewers line' }), hosted lines $($r['viewer-hwnd'].Hosted))")
    # T4074: the host's own GDI band would show a compose ahead of the page
    # when its window-tree move beats the commit, so a composition viewer's
    # host is faded for the drag - and shown again once per fade after it.
    $vf = $vw.Fade
    $vfOk = ($vf.Faded -ge 1 -and $vf.Shown -eq $vf.Faded)
    if ($NegativeControl) { $vfOk = -not $vfOk }
    Assert $vfOk "viewer, knob on: the viewer host was faded for the divider drag and shown again after it (faded=$($vf.Faded) shown=$($vf.Shown))"
    $hf = $r['viewer-hwnd'].Fade
    Assert ($hf.Faded -eq 0) "viewer, knob off (the control): a child-window page's host is never faded, since nothing draws over it (faded=$($hf.Faded))"

    # T4097: the same page under a pane-sidebar edge drag, which moves every
    # pane - the page included, on the sidebar model's measured share.
    $sv = $r['sidebar-viewer']; $svl = $sv.Viewers; $svt = $sv.Thread
    Assert ($sv.Hosted -ge 1) "sidebar edge + viewer, knob on: the page was hosted in the window's composition tree (hosted lines: $($sv.Hosted))"
    $svOk = ($null -ne $svl -and $svl.Pages -ge 1 -and $svl.Moving -ge 1)
    if ($NegativeControl) { $svOk = -not $svOk }
    Assert $svOk ("sidebar edge + viewer, knob on: the sidebar model carried the viewer page with a moving edge " +
        "($(if ($svl) { "pages=$($svl.Pages) moving=$($svl.Moving)" } else { 'no viewers line' }))")
    # T4345: the edge drag moves the same host through the window tree as a
    # divider drag does, so the host is faded across it too - and shown again.
    $svf = $sv.Fade
    $svfOk = ($svf.Faded -ge 1 -and $svf.Shown -eq $svf.Faded)
    if ($NegativeControl) { $svfOk = -not $svfOk }
    Assert $svfOk "sidebar edge + viewer, knob on: the viewer host was faded for the edge drag and shown again after it (faded=$($svf.Faded) shown=$($svf.Shown))"
    $shf = $r['sidebar-viewer-hwnd'].Fade
    Assert ($shf.Faded -eq 0) "sidebar edge + viewer, knob off (the control): a child-window page's host is never faded (faded=$($shf.Faded))"
    if ($stalled) {
        $svadv = ($null -ne $svt -and $svt.TicksInStall -ge $minTicks -and $svt.WritesInStall -ge ($svt.TicksInStall - 2) -and $svt.WritesInStall -gt 0)
        $svadvLabel = ("sidebar edge + viewer, knob on: the panes and the page kept following the edge through the stall - " +
            "$(if ($svt) { "$($svt.WritesInStall) writes in $($svt.TicksInStall) frames inside it" } else { 'no thread line' }) (want >= $minTicks frames, all but 2 writing)")
        if (ClockIdle $svt $minTicks) { Skip "$svadvLabel - NOT JUDGED: the display is $display, so the compositor clock is not ticking" }
        else { Assert $svadv $svadvLabel }
    }
    $svh = $r['sidebar-viewer-hwnd'].Viewers
    Assert ($r['sidebar-viewer-hwnd'].Hosted -eq 0 -and $null -ne $svh -and $svh.Pages -eq 0) `
    ("sidebar edge + viewer, knob off (the control): a child-window page gives the thread nothing to move " +
        "($(if ($svh) { "pages=$($svh.Pages)" } else { 'no viewers line' }), hosted lines $($r['sidebar-viewer-hwnd'].Hosted))")

    # T4294: the dragged gutter as its own visual, riding the thread with the
    # panes beside it (flat style, knob on), and handed back at button-up.
    $gw = $r['gutter']; $gg = $gw.Gutter; $gt = $gw.Thread
    Rep ("  gutter visual: up={0} down={1} failed={2} (knob off: up={3} down={4})" -f $gg.Up, $gg.Down, $gg.Failed, $r['gutter-off'].Gutter.Up, $r['gutter-off'].Gutter.Down)
    $gOk = ($gg.Up -ge 1 -and $gg.Down -ge 1 -and $gg.Failed -eq 0 -and $null -ne $gt -and $gt.Writes -gt 0)
    if ($NegativeControl) { $gOk = -not $gOk }
    Assert $gOk ("gutter, knob on: the dragged gutter went up as its own visual (up lines $($gg.Up)), the thread wrote " +
        "$(if ($gt) { "$($gt.Writes) times" } else { 'never (no thread line)' }), and at button-up it went back to the desk " +
        "(down lines $($gg.Down)) with no failure ($($gg.Failed) failed lines)")
    if ($stalled) {
        $gadv = ($null -ne $gt -and $gt.TicksInStall -ge $minTicks -and $gt.WritesInStall -ge ($gt.TicksInStall - 2) -and $gt.WritesInStall -gt 0)
        $gadvLabel = ("gutter, knob on: the divider kept advancing through the stall with the gutter in the model - " +
            "$(if ($gt) { "$($gt.WritesInStall) writes in $($gt.TicksInStall) frames inside it" } else { 'no thread line' }) (want >= $minTicks frames, all but 2 writing)")
        if (ClockIdle $gt $minTicks) { Skip "$gadvLabel - NOT JUDGED: the display is $display, so the compositor clock is not ticking" }
        else { Assert $gadv $gadvLabel }
    }
    $go = $r['gutter-off']
    Assert ($go.Gutter.Up -eq 0 -and $go.Gutter.Down -eq 0 -and $go.Started -eq 1) `
    ("gutter, knob off (the control): the same flat drag ran its thread (started=$($go.Started)) and the desk kept the gutter " +
        "(up lines $($go.Gutter.Up), down lines $($go.Gutter.Down))")

    # T2816: the endings without a button-up, and the drag+glide stress run.
    Rep ''
    $life = @{}
    foreach ($arm in 'caploss', 'close', 'glide') {
        $life[$arm] = Invoke-LifeArm $arm
        $l = $life[$arm]; $t = $l.Thread
        Rep ("  {0,-8} setup={1} started={2} lines={3} before_up={4} exited={5} glide_ticks={6} fold/unfold={7} crash_lines={8} thread: {9} land: {10}" -f $arm,
            $(if ($l.Setup) { $l.Setup } else { 'ok' }), $l.Started, $l.Lines, $l.BeforeUp, $l.Exited, $l.Glide, "$($l.Folded)/$($l.Unfolded)", $l.Crash,
            $(if ($t) { "ticks=$($t.Ticks) writes=$($t.Writes)" } else { 'none' }),
            $(if ($l.Land) { "landed=$($l.Land.Landed) off=$($l.Land.Off)" } else { 'none' }))
    }
    $c = $life['caploss']
    Assert ($null -eq $c.Setup -and $c.StartedBeforeEnd -eq 1 -and $c.BeforeUp -eq 1) `
    ("capture loss: the thread was running (started=$($c.StartedBeforeEnd)) and WM_CANCELMODE alone stopped it - " +
        "its line was written before any button-up (lines before up: $($c.BeforeUp))$(if ($c.Setup) { "; setup: $($c.Setup)" })")
    Assert ($c.Started -eq 1 -and $c.Lines -eq 1 -and $c.Crash -eq 0) `
    ("capture loss: the moves after it started no second thread (started/lines $($c.Started)/$($c.Lines)), no crash ($($c.Crash) crash lines)")
    Assert ($null -ne $c.Land -and $c.Land.Off -eq 0) `
    ("capture loss: the drag ended where it stood with every pane on its slot ($(if ($c.Land) { "landed=$($c.Land.Landed) off=$($c.Land.Off)" } else { 'no landed line' }))")
    $k = $life['close']
    Assert ($null -eq $k.Setup -and $k.StartedBeforeEnd -eq 1 -and $k.Lines -eq 1 -and $k.Exited -eq $true -and $k.Crash -eq 0 -and $k.Leak -eq 0) `
    ("window close: the thread was running (started=$($k.StartedBeforeEnd)), was joined at the close (lines=$($k.Lines)), " +
        "the app exited (exited=$($k.Exited)), nothing crashed ($($k.Crash) crash lines) and the exit leak report " +
        "does not name the thread ($($k.Leak) lines)$(if ($k.Setup) { "; setup: $($k.Setup)" })")
    $g = $life['glide']
    Assert ($null -eq $g.Setup -and $g.Glide -gt 0 -and $g.Folded -gt 0 -and $g.Unfolded -gt 0) `
    ("drag+glide stress: the drag folded and unfolded the row (stack fold/unfold lines $($g.Folded)/$($g.Unfolded)) and glides ran under it " +
        "(glide ticks $($g.Glide))$(if ($g.Setup) { "; setup: $($g.Setup)" })")
    Assert ($g.Started -eq 1 -and $g.Lines -eq 1 -and $g.Crash -eq 0) `
    ("drag+glide stress: one thread for the whole drag (started/lines $($g.Started)/$($g.Lines)) and no lock assertion or crash ($($g.Crash) crash lines)")
    # The landed line at button-up is reported, not judged, here: a glide the
    # last moves started is legitimately still in flight at the release and
    # reads as `off`. What is judged is where the panes settle.
    Assert ($g.After -eq 4 -and $g.SlotDrift -ge 0 -and $g.SlotDrift -le 4) `
    ("drag+glide stress: once the glides settle all 4 panes are back on the slots they started from " +
        "(visible $($g.After), worst edge drift $($g.SlotDrift) px, want <= 4; at button-up: " +
        "$(if ($g.Land) { "landed=$($g.Land.Landed) off=$($g.Land.Off)" } else { 'no landed line' }))")
    Rep ''
    Rep "report: $report"
    Complete-TestBody
}
finally {
    Kill-RepoInstances
    Remove-TestDesktop
    Clear-Knobs
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl -and $StallMs -eq 500) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard drag-stall -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
