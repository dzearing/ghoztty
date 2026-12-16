# @timing-sensitive - it measures wall-clock cost, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# T2603 acceptance: how fast a WINDOW-EDGE drag can go - the UI thread's cost
# of one step - with and without T2578's pre-layout, on one build.
#
# THE REPORT (user, 2026-11-01, on 1.51.6): "resize feels slower", then
# "resizing a pane or the window both are slow and chonky". Every resize change
# before it was accepted on FILM bad-frame counts (resize-sync-onscreen.ps1);
# none of them measured how many steps per second a drag can deliver, so a
# frame-correctness fix could trade responsiveness away and nothing would say.
# drag-perf.ps1 already clocks a divider drag; this is the window edge's half.
#
# THE ORACLE. Under GHOZTTY_PERF the app times each edge step from its
# WM_WINDOWPOSCHANGING (before T2578's pre-layout runs) to the end of its
# WM_SIZE pass, and prints at WM_EXITSIZEMOVE:
#
#   window drag steps=.. prelayouts=.. mean_prelayout_us=.. mean_size_us=..
#               mean_us=.. fps=..
#
# plus the divider drag's full `window drag ticks=...` cost line. That is the
# time the size loop is held between a pointer move and the next one, which is
# the rate the frame edge can follow the pointer at.
#
# THE DRAGS. Steps are posted to the window's own thread (SWP_ASYNCWINDOWPOS,
# where a real drag's size loop calls SetWindowPos) inside a WM_ENTERSIZEMOVE /
# WM_EXITSIZEMOVE pair, from a thread on the background test desktop. Right
# edge, growing then shrinking, in two scenes: three terminals in a row, and a
# terminal beside a viewer. Each in two modes: `prelayout` (the shipped path)
# and `noprelayout` (GHOZTTY_RESIZE_NOPRELAYOUT, T2578 off).
#
# WHAT IS ASSERTED:
#   A. The oracle is live: every drag printed a summary, and its step count is
#      most of the steps posted (a step that never reached WM_SIZE is not a step).
#   B. The pre-layout really ran on growing steps in `prelayout` mode and never
#      in `noprelayout` - otherwise the comparison below compares nothing.
#   C. THE BUDGET: a growing step costs no more than -GrowBudgetPct of the same
#      step without the pre-layout (T2578 may keep its in-sync grow only if it
#      costs no rate), and every drag holds -MinFps or better.
# Numbers for every drag go to $env:TEMP\ghoztty-edge-drag-rate\<stamp>\report.txt.
#
# -NegativeControl sets the budget to 50 percent, which the shipped pre-layout
# cannot meet: C must go red.
#
# -Burst (T2666) measures GHOZTTY_RESIZE_BURST against the shipped pre-layout,
# both under GHOZTTY_RESIZE_TRACE: each pane's new-size frame is held before
# its swap and released with the others at the end of WM_WINDOWPOSCHANGING.
# What a film decides (whether content and frame share a compose) needs the
# lit input desktop; what this proves off it is that the hold works and costs
# nothing a user would feel:
#   E. burst lays out shrinking steps too (T2580's shrink), frames really were
#      held (`swap-held`), every burst that held anything was released and
#      settled, the chrome's commits were held and released with each burst
#      (T3968), and no pane hit the renderer's hold timeout (every step's
#      frame is released, not timed out), and a burst step costs no more than
#      -BurstBudgetPct of the shipped step and holds -MinFps.
#
# -AtFrame (T3968) measures GHOZTTY_RESIZE_COMMIT_AT_FRAME against the shipped
# pre-layout, both traced: every right/bottom edge step is laid out ahead,
# shrinks included, and the chrome's commits are held to the
# WM_WINDOWPOSCHANGED right after the frame change. Off the input desktop:
#   H. the knob lays shrinking steps out too, logs a `frame-commit` for the
#      steps it laid out (the shipped arm logs none), and a step costs no more
#      than -BurstBudgetPct of the shipped step and holds -MinFps. Since T4083
#      the terminals' frames are held to the frame change too (`swap-held`,
#      `frame-swaps`, no hold timeout) and, in the viewer scene, the viewer
#      host's move (`frame-moves`; none in row3).
#
# -GrowLatch (T4154) measures the grow latch (on by default since the
# 2026-12-09 film) against the same pre-layout with it turned off
# (GHOZTTY_RESIZE_GROW_LATCH=0), both traced: a right/bottom edge GROW is held
# to the frame change, and the end of WM_WINDOWPOSCHANGING first waits until
# the release will land in the band ahead of a compose where frame and page
# share it (resize_burst.releaseWait). Whether the
# frame and the content then share a compose is the night film's question;
# off the input desktop:
#   J. the guard ran on growing steps (`grow-latch-go`) and measured each one
#      (`grow-latch-span`, one per go), the measured span stays in its
#      bounds, each drag's first step stays out of it (T4229), the grow's chrome commit went up at the frame change
#      (`frame-commit`), no held frame ran out the renderer's hold timeout, a
#      viewer host's move was held too (viewer scene), a shrink is laid out
#      ahead and guarded too (the T3968 shrink latch; the arm pins the
#      shrink and moved latches with the grow latch), the latch-off arm
#      (=0) logs no guard at all, a grow step costs no more than the
#      latch-off step plus one 120 Hz compose (the guard's wait is bounded
#      by one), a shrink step no more than -BurstBudgetPct of the latch-off
#      one plus one compose, and both hold -MinFps.
#
# -ContentArms (T2609 step 1) measures instead WHERE a step's time goes: the
# shipped path in three arms of GHOZTTY_RESIZE_NO_CONTENT (src/apprt/win32/
# resize_content.zig) - `content` (`0`: every step resizes the terminals),
# `held` (the default since T2623: the grids hold, no frame wait) and `empty`
# (a pane's resize does nothing; the floor) - and prints each drag's stage
# breakdown from the `window drag ticks=` line. Only A is asserted, plus D:
# the content-free arms really skipped the content (no frame waits). It never
# stamps the guard.
#
# -Trace (T2624) runs every arm under GHOZTTY_RESIZE_TRACE (the ring, so the
# stamps cost ~1 us each, T2600), so each arm's stderr log in the report
# folder carries the phase stamps of every layout pass: where a step's place
# time goes. It never stamps the guard.
#   F (T2601). -Trace also asserts that a terminal frame at a NEW size, drawn
#      4+ ms after the pane's last present, spends its target-ready -> synced
#      stage (the frame's first synchronous GL call) within 0.2 ms of a
#      same-size frame's, medians over the row3 logs. Before T2788 the pane's
#      context was current on its own window, and the driver revalidated that
#      resized drawable on the first sync call: ~0.8 ms median vs ~0.1. With
#      -NegativeControl the drags run with GHOZTTY_PANE_GL_HELPER=0 (the
#      pre-T2788 shape), and F must go red.
#   G (T2773). -Trace also asserts that a viewer window's pane batch
#      (`batch-begin` -> `defer-end`, the EndDeferWindowPos of the pane
#      children) is within 0.5 ms of three terminals', medians over the
#      viewer and row3 logs. Before T2838 held the viewer's bounds sync (nav
#      bar, put_Bounds) out of the batch it ran in the host's WM_SIZE inside
#      it: 1.48 ms against 0.42 (ReleaseFast); held, 0.71 against 0.49. With
#      -NegativeControl the drags also run with GHOZTTY_VIEWER_SYNC_INLINE=1
#      (the pre-T2838 shape), and G must go red.
#   H (T2774). -Trace also asserts that a step's vacated-strip desk paint
#      blits only what changed: at most 25% of `vacated-painted` passes, over
#      every log, carry a `vacated-whole` stamp (a whole-desk blit). Before
#      T2774 the paint was handed the window's invalid BOX, and three panes
#      shrinking leave three thin strips whose box is the desk: ~80% of steps
#      blit the whole desk twice (this paint and the band paint after it),
#      ~0.3 ms each at 1100x800 in ReleaseFast. With -NegativeControl the
#      drags also run with GHOZTTY_ALSO_BLIT_BOX=1 (the pre-T2774 shape), and
#      H must go red.
#
# K (T2995), every run: the sidebar's card is repainted during the drags (its
# premise) and never made a new DIB section - a width drag the column does not
# outgrow repaints the card in the section it has. The `window drag` summary
# carries `sidebar_card_allocs` / `sidebar_card_paints` for it. With
# -NegativeControl the drags also run with GHOZTTY_SIDEBAR_CARD_REALLOC=1 (a
# section per repaint, the pre-T2995 shape), and K must go red.
#
# -ReleaseSandbox runs a release build (-ExePath, e.g. a ReleaseFast
# `--prefix zig-out-perf`) under all three isolating knobs (lib\Isolation.ps1),
# because a Debug build's own pixel loops inflate the very stages being
# compared. It never stamps the guard either.
#
# Runs on the BACKGROUND test desktop (lib\TestDesktop.ps1) - no foreground
# stolen. Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\edge-drag-rate.ps1
param(
    [string]$ExePath,
    [int]$Steps = 40,
    [int]$StepPx = 10,
    [int]$StepMs = 8,
    [int]$GrowBudgetPct = 125,
    [int]$MinFps = 30,
    [switch]$NegativeControl,
    [switch]$ContentArms,
    [switch]$Burst,
    [switch]$AtFrame,
    [switch]$GrowLatch,
    [int]$BurstBudgetPct = 150,
    [switch]$Trace,
    [switch]$ReleaseSandbox,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if ($ExePath) { $exe = $ExePath }
if ($NegativeControl) { $GrowBudgetPct = 50 }

if ($ReleaseSandbox) {
    . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
    [void](Set-GhozttyTestIsolation -Tag 'edgerate' -ReleaseSandbox)
} else {
    $env:GHOZTTY_PIPE_SUFFIX = "-edgerate$PID"
}

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe -Allow:$ReleaseSandbox | Out-Null

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $env:TEMP "ghoztty-edge-drag-rate\$stamp"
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

# T4182: whether the monitor was OFF at any point of the run. With it off for
# hours, DWM stops retiring the chrome's composition buffers, and the first few
# steps of a drag each wait ~200-250 ms inside the chrome commit
# (`chrome_host.flush`, the `flushed=` stamp of GHOZTTY_STACK_TRACE's `vacated
# tail` line) - the 2026-12-06 code read 3.7 ms a shrink step with the display
# lit and 17-42 ms on 2026-12-07 with it off since 21:15 the night before. A
# rate floor missed then measures the box, not the app, so a red on it is a
# SKIP naming the display (a green still counts). -NegativeControl never
# downgrades. GHOZTTY_TEST_FORCE_DISPLAY_STATE=off drives the branch.
. (Join-Path $PSScriptRoot 'lib\UserPresence.ps1')
$script:displaySeen = New-Object System.Collections.Generic.List[string]
function Note-DisplayState { $script:displaySeen.Add((Get-DisplayState)) }
function Test-DisplayWasOff { return ($script:displaySeen -contains 'off') }
function Assert-Rate([bool]$cond, [string]$label) {
    if (-not $cond -and -not $NegativeControl -and (Test-DisplayWasOff)) {
        $script:skipped++
        Rep "SKIP  $label - the display was off during the run ($($script:displaySeen -join ',')), so the rate is the compositor's, not the app's (T4182)"
        return
    }
    Assert $cond $label
}

# T2601: the target-ready -> synced stage of every terminal frame on a resize
# trace, split into new-size frames drawn 4+ ms after the pane's last present
# and same-size frames. Returns @{ NewN; NewMs; SameN; SameMs } (medians, ms).
function Get-SyncStall([string[]]$logs) {
    $freq = [double][Diagnostics.Stopwatch]::Frequency
    $rx = 'resize trace (\S+) hwnd=([0-9a-f]+) qpc=(\d+)(?: size=(\d+x\d+))?'
    $new = New-Object System.Collections.Generic.List[double]
    $same = New-Object System.Collections.Generic.List[double]
    foreach ($log in $logs) {
        if (-not (Test-Path $log)) { continue }
        $panes = @{}
        foreach ($line in [IO.File]::ReadLines($log)) {
            $m = [regex]::Match($line, $rx)
            if (-not $m.Success) { continue }
            $st = $m.Groups[1].Value; $h = $m.Groups[2].Value; $q = [int64]$m.Groups[3].Value
            if (-not $panes.ContainsKey($h)) { $panes[$h] = @{ cur = @{}; lastQ = [int64]0; lastSize = '' } }
            $s = $panes[$h]
            if ($st -eq 'draw-begin') { $s.cur = @{ 'draw-begin' = $q }; continue }
            if ($st -eq 'present') {
                $c = $s.cur; $size = $m.Groups[4].Value
                if ($s.lastQ -ne 0 -and $c.ContainsKey('target-ready') -and $c.ContainsKey('synced')) {
                    $sync = ($c['synced'] - $c['target-ready']) * 1000 / $freq
                    $gap = ($c['draw-begin'] - $s.lastQ) * 1000 / $freq
                    if ($size -ne $s.lastSize) { if ($gap -ge 4) { $new.Add($sync) } }
                    else { $same.Add($sync) }
                }
                $s.lastQ = $q; $s.lastSize = $size; $s.cur = @{}
                continue
            }
            if ($s.cur.ContainsKey('draw-begin') -and -not $s.cur.ContainsKey($st)) { $s.cur[$st] = $q }
        }
    }
    $med = {
        param($xs)
        if ($xs.Count -eq 0) { return [double]::NaN }
        $a = $xs.ToArray(); [Array]::Sort($a); return $a[[int][Math]::Floor($a.Length / 2)]
    }
    return @{ NewN = $new.Count; NewMs = (& $med $new); SameN = $same.Count; SameMs = (& $med $same) }
}

# T2773: the pane batch of every live layout pass on a resize trace - from
# `batch-begin` to `defer-end`, i.e. the EndDeferWindowPos of the pane
# children. Returns @{ N; Ms } (median, ms). A pass with no `defer-end` before
# the next `batch-begin` was not a live batch and is not counted.
function Get-BatchMs([string[]]$logs) {
    $freq = [double][Diagnostics.Stopwatch]::Frequency
    $rx = 'resize trace (batch-begin|defer-end) qpc=(\d+)'
    $xs = New-Object System.Collections.Generic.List[double]
    foreach ($log in $logs) {
        if (-not (Test-Path $log)) { continue }
        $begin = [int64]0
        foreach ($line in [IO.File]::ReadLines($log)) {
            $m = [regex]::Match($line, $rx)
            if (-not $m.Success) { continue }
            $q = [int64]$m.Groups[2].Value
            if ($m.Groups[1].Value -eq 'batch-begin') { $begin = $q; continue }
            if ($begin -ne 0) { $xs.Add(($q - $begin) * 1000 / $freq); $begin = 0 }
        }
    }
    if ($xs.Count -eq 0) { return @{ N = 0; Ms = [double]::NaN } }
    $a = $xs.ToArray(); [Array]::Sort($a)
    return @{ N = $a.Length; Ms = $a[[int][Math]::Floor($a.Length / 2)] }
}

# T2774: how many `resize trace <stamp>` lines the logs hold.
function Get-StampCount([string[]]$logs, [string]$stamp) {
    $rx = "resize trace $([regex]::Escape($stamp)) "
    $n = 0
    foreach ($log in $logs) {
        if (-not (Test-Path $log)) { continue }
        foreach ($line in [IO.File]::ReadLines($log)) { if ($line -match $rx) { $n++ } }
    }
    return $n
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class EdgeRate {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenDesktop(string name, uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool SetThreadDesktop(IntPtr d);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr d);
    static bool Send(IntPtr h, uint msg) {
        IntPtr res;
        return SendMessageTimeout(h, msg, IntPtr.Zero, IntPtr.Zero, 0x0002, 10000, out res) != IntPtr.Zero;
    }
    // One right-edge drag of `steps` posted steps `stepMs` apart, `dw` px each,
    // run on a thread attached to `desk`. Returns the ms from the first step to
    // the last one landing, or -1 when the last never landed.
    public static long Drag(string desk, IntPtr h, int steps, int dw, int stepMs) {
        long result = -2;
        var t = new Thread(delegate() {
            IntPtr d = OpenDesktop(desk, 0, false, 0x01FF);
            if (d == IntPtr.Zero || !SetThreadDesktop(d)) { result = -3; return; }
            try {
                const uint NOZ = 0x0004, NOACT = 0x0010, NOMOVE = 0x0002, ASYNC = 0x4000;
                RECT r; GetWindowRect(h, out r);
                int w = r.R - r.L, hh = r.B - r.T;
                Send(h, 0x0231); // WM_ENTERSIZEMOVE
                var sw = System.Diagnostics.Stopwatch.StartNew();
                for (int i = 1; i <= steps; i++) {
                    SetWindowPos(h, IntPtr.Zero, 0, 0, w + dw * i, hh, NOZ | NOACT | NOMOVE | ASYNC);
                    long due = (long)i * stepMs;
                    while (sw.ElapsedMilliseconds < due) Thread.Sleep(1);
                }
                result = -1;
                while (sw.ElapsedMilliseconds < 20000) {
                    RECT n; GetWindowRect(h, out n);
                    if (n.R - n.L == w + dw * steps) { result = sw.ElapsedMilliseconds; break; }
                    Thread.Sleep(1);
                }
                Send(h, 0x0232); // WM_EXITSIZEMOVE
            } finally { CloseDesktop(d); }
        });
        t.Start();
        t.Join();
        return result;
    }
}
'@

function Kill-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

function Get-RateSamples([string]$log) {
    if (-not (Test-Path $log)) { return @() }
    $out = @()
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match 'window drag steps=(\d+) prelayouts=(\d+) mean_prelayout_us=(\d+) mean_size_us=(\d+) mean_us=(\d+) fps=(\d+)(?: sidebar_card_allocs=(\d+) sidebar_card_paints=(\d+))?') {
            # The sidebar card's counts (T2995) are -1 on a build that predates them.
            $out += [pscustomobject]@{
                Steps = [int]$Matches[1]; Prelayouts = [int]$Matches[2]
                PrelayoutUs = [int]$Matches[3]; SizeUs = [int]$Matches[4]
                MeanUs = [int]$Matches[5]; Fps = [int]$Matches[6]
                CardAllocs = if ($Matches[7]) { [int]$Matches[7] } else { -1 }
                CardPaints = if ($Matches[8]) { [int]$Matches[8] } else { -1 }
            }
        }
    }
    return @($out)
}

# The `window drag ticks=` stage breakdown, one per drag (T2609).
function Get-CostSamples([string]$log) {
    if (-not (Test-Path $log)) { return @() }
    $out = @()
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match 'window drag ticks=(\d+) mean_us=(\d+) max_us=(\d+) mean_wait_us=(\d+) .*waits_total=(\d+) .*mean_layout_us=(\d+) mean_place_us=(\d+) mean_paint_us=(\d+) mean_overlay_us=(\d+) mean_resize_us=(\d+)') {
            $out += [pscustomobject]@{
                Ticks = [int]$Matches[1]; MeanUs = [int]$Matches[2]; MaxUs = [int]$Matches[3]
                WaitUs = [int]$Matches[4]; Waits = [int]$Matches[5]; LayoutUs = [int]$Matches[6]
                PlaceUs = [int]$Matches[7]; PaintUs = [int]$Matches[8]; OverlayUs = [int]$Matches[9]
                ResizeUs = [int]$Matches[10]
            }
        }
    }
    return @($out)
}

# One drag; the summary it printed, with the wall clock the drag took.
function Invoke-EdgeDrag([IntPtr]$top, [string]$log, [int]$dw) {
    $before = @(Get-RateSamples $log).Count
    $wall = [EdgeRate]::Drag($script:deskName, $top, $Steps, $dw, $StepMs)
    for ($t = 0; $t -lt 40; $t++) {
        Start-Sleep -Milliseconds 250
        $all = @(Get-RateSamples $log)
        if ($all.Count -gt $before) {
            $s = $all[$all.Count - 1]
            Add-Member -InputObject $s -NotePropertyName WallMs -NotePropertyValue $wall -Force
            $c = @(Get-CostSamples $log)
            $cost = if ($c.Count -gt 0) { $c[$c.Count - 1] } else { $null }
            Add-Member -InputObject $s -NotePropertyName Cost -NotePropertyValue $cost -Force
            return $s
        }
    }
    return $null
}

function Wait-Panes([IntPtr]$top, [string]$class, [int]$want) {
    for ($t = 0; $t -lt 60; $t++) {
        if (@(Get-TestChildWindows -Window $top -Class $class | Where-Object Visible).Count -ge $want) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

# One instance per scene and mode; returns @{ grow = sample; shrink = sample }.
function Measure-Scene([string]$scene, [string]$mode) {
    $log = Join-Path $outDir "$scene-$mode-stderr.log"
    Kill-RepoInstances
    $env:GHOZTTY_PERF = '1'
    if ($mode -eq 'noprelayout') { $env:GHOZTTY_RESIZE_NOPRELAYOUT = '1' }
    else { Remove-Item env:GHOZTTY_RESIZE_NOPRELAYOUT -ErrorAction SilentlyContinue }
    if ($mode -eq 'burst') { $env:GHOZTTY_RESIZE_BURST = '1' }
    else { Remove-Item env:GHOZTTY_RESIZE_BURST -ErrorAction SilentlyContinue }
    if ($mode -eq 'atframe') { $env:GHOZTTY_RESIZE_COMMIT_AT_FRAME = '1' }
    else { Remove-Item env:GHOZTTY_RESIZE_COMMIT_AT_FRAME -ErrorAction SilentlyContinue }
    # T4154: the grow latch is on by default since the 2026-12-09 film, and
    # its grow step includes a deliberate wait (up to one compose) that aims
    # the release at the compose - synchronisation, not work. Every arm but
    # -GrowLatch's own turns it off (=0), so B/C/H keep measuring the
    # pre-layout's own cost; what the latch adds on top, and that the drag
    # still holds -MinFps with it, is section J's (-GrowLatch).
    # T3968: the shrink and moved latches (on by default since the same
    # night's later film) hold a shrink and a left/top edge step the same
    # way, so they are pinned with it: on in -GrowLatch's arm, off in every
    # other arm.
    $latch = if ($mode -eq 'growlatch') { '1' } else { '0' }
    $env:GHOZTTY_RESIZE_GROW_LATCH = $latch
    $env:GHOZTTY_RESIZE_SHRINK_LATCH = $latch
    $env:GHOZTTY_RESIZE_MOVED_LATCH = $latch
    # Both -Burst (and -AtFrame, -GrowLatch) arms trace, so the rate compares like with like.
    if ($Burst -or $AtFrame -or $GrowLatch -or $Trace) { $env:GHOZTTY_RESIZE_TRACE = '1' }
    # T2601's negative control: the pre-T2788 shape, context on the pane window.
    if ($Trace -and $NegativeControl) { $env:GHOZTTY_PANE_GL_HELPER = '0' }
    # T2773's negative control: the viewer's bounds sync back inside the batch.
    if ($Trace -and $NegativeControl) { $env:GHOZTTY_VIEWER_SYNC_INLINE = '1' }
    # T2774's negative control: the vacated paint handed the invalid box again.
    if ($Trace -and $NegativeControl) { $env:GHOZTTY_ALSO_BLIT_BOX = '1' }
    # T2995's negative control: the card back to a new section per repaint.
    if ($NegativeControl) { $env:GHOZTTY_SIDEBAR_CARD_REALLOC = '1' }
    switch ($mode) {
        'held' { $env:GHOZTTY_RESIZE_NO_CONTENT = '1' }
        'empty' { $env:GHOZTTY_RESIZE_NO_CONTENT = 'empty' }
        # Held is the default since T2623; the old per-step resize is `0`.
        'content' { $env:GHOZTTY_RESIZE_NO_CONTENT = '0' }
        default { Remove-Item env:GHOZTTY_RESIZE_NO_CONTENT -ErrorAction SilentlyContinue }
    }
    $res = @{}
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -AllowReleaseBuild:$ReleaseSandbox -Arguments @(
        '--config-default-files=false', '--background=#101014', '--session-persistence=false')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { throw "no window for $scene/$mode" }
        $top = [IntPtr]$top
        [void](Set-TestWindowPos -Window $top -X 40 -Y 40 -Width 1100 -Height 800)
        Start-Sleep -Milliseconds 800
        if ($scene -eq 'row3') {
            & $exe +split --direction=right 2>&1 | Out-Null
            [void](Wait-Panes $top 'GhozttyTerminal' 2)
            & $exe +split --direction=right 2>&1 | Out-Null
            [void](Wait-Panes $top 'GhozttyTerminal' 3)
        } else {
            $page = Join-Path $outDir 'page.md'
            Set-Content -Path $page -Value "# Edge drag`n`nA page for the viewer pane.`n" -Encoding ascii
            & $exe +split --direction=right "--view=$page" 2>&1 | Out-Null
            Start-Sleep -Milliseconds 2500
        }
        Start-Sleep -Milliseconds 800
        $res.grow = Invoke-EdgeDrag $top $log $StepPx
        Start-Sleep -Milliseconds 500
        $res.shrink = Invoke-EdgeDrag $top $log (-$StepPx)
    } finally {
        Kill-RepoInstances
        Remove-Item env:GHOZTTY_RESIZE_NOPRELAYOUT -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_NO_CONTENT -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_BURST -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_COMMIT_AT_FRAME -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_GROW_LATCH -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_SHRINK_LATCH -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_MOVED_LATCH -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_RESIZE_TRACE -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_SIDEBAR_CARD_REALLOC -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_PANE_GL_HELPER -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_VIEWER_SYNC_INLINE -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_ALSO_BLIT_BOX -ErrorAction SilentlyContinue
    }
    $res.log = $log
    return $res
}

$td = New-TestDesktop -Interactive:$Interactive
$script:deskName = $td.Name
$all = @{}
try {
    Rep "T2603 window-edge drag rate, $stamp"
    Rep "  exe:   $exe"
    Rep "  $Steps steps of $StepPx px, posted $StepMs ms apart; budget: grow <= $GrowBudgetPct% of no-prelayout, >= $MinFps fps"
    Rep ''
    $modes = if ($ContentArms) { @('content', 'held', 'empty') } elseif ($Burst) { @('burst', 'prelayout') } elseif ($AtFrame) { @('atframe', 'prelayout') } elseif ($GrowLatch) { @('growlatch', 'prelayout') } else { @('prelayout', 'noprelayout') }
    foreach ($scene in 'row3', 'viewer') {
        foreach ($mode in $modes) {
            Note-DisplayState
            $r = Measure-Scene $scene $mode
            $all["$scene/$mode"] = $r
            foreach ($dir in 'grow', 'shrink') {
                $s = $r[$dir]
                if ($null -eq $s) { Rep ("  {0,-7} {1,-12} {2,-6} NO SAMPLE" -f $scene, $mode, $dir); continue }
                # max: the slowest step (T4182) - a mean of 30 ms can be four
                # 250 ms stalls among 4 ms steps, which is a different defect.
                $maxUs = if ($null -ne $s.Cost) { $s.Cost.MaxUs } else { -1 }
                Rep ("  {0,-7} {1,-12} {2,-6} steps={3,-3} mean={4,6}us max={12,7}us prelayout={5,6}us ({6} ran) size={7,6}us ~{8,4} fps  wall={9} ms  sidebar card: {10} sections / {11} paints" -f
                    $scene, $mode, $dir, $s.Steps, $s.MeanUs, $s.PrelayoutUs, $s.Prelayouts, $s.SizeUs, $s.Fps, $s.WallMs, $s.CardAllocs, $s.CardPaints, $maxUs)
                if ($ContentArms -and $null -ne $s.Cost) {
                    $c = $s.Cost
                    Rep ("  {0,-7} {1,-12} {2,-6}   stages: wait={3}us ({4} waits) layout={5}us place={6}us paint={7}us overlay={8}us resize={9}us max={10}us" -f
                        $scene, $mode, $dir, $c.WaitUs, $c.Waits, $c.LayoutUs, $c.PlaceUs, $c.PaintUs, $c.OverlayUs, $c.ResizeUs, $c.MaxUs)
                }
            }
        }
    }
    Note-DisplayState
    Rep "  display: $($script:displaySeen -join ',') (sampled before each instance and at the end; T4182)"
    Rep ''
    $samples = @($all.Values | ForEach-Object { $_.grow; $_.shrink })
    $live = @($samples | Where-Object { $null -ne $_ })
    $want = 4 * $modes.Count
    Assert ($live.Count -eq $want) "A. every drag printed a window drag summary ($($live.Count)/$want)"
    $short = @($live | Where-Object { $_.Steps -lt [int]($Steps / 2) })
    Assert ($live.Count -gt 0 -and $short.Count -eq 0) "A. every drag reached WM_SIZE for most of its $Steps steps (fewest: $(($live | Measure-Object Steps -Minimum).Minimum))"
    if ($ContentArms) {
        foreach ($scene in 'row3', 'viewer') {
            foreach ($mode in 'held', 'empty') {
                $g = $all["$scene/$mode"].grow
                # Held (T2623) still tells the renderer its new view - a few
                # microseconds, the grid held - and waits for nothing; empty
                # does not even do that.
                $ok = $null -ne $g -and $null -ne $g.Cost -and $g.Cost.Waits -eq 0 -and
                    ($mode -eq 'held' -or $g.Cost.ResizeUs -eq 0)
                Assert $ok "D. $scene/$mode kept the terminals out of the drag (waits=$($g.Cost.Waits) resize=$($g.Cost.ResizeUs)us)"
            }
        }
    }
    if ($Burst) {
        foreach ($scene in 'row3', 'viewer') {
            $b = $all["$scene/burst"]; $p = $all["$scene/prelayout"]
            if ($null -eq $b.shrink -or $null -eq $b.grow -or $null -eq $p.grow) { Assert $false "E. $scene has burst and shipped samples"; continue }
            Assert ($b.shrink.Prelayouts -gt 0 -and $p.shrink.Prelayouts -eq 0) `
                "E. $scene burst lays shrinking steps out too ($($b.shrink.Prelayouts) burst, $($p.shrink.Prelayouts) shipped)"
            $text = if (Test-Path $b.log) { Get-Content $b.log } else { @() }
            $held = @($text | Select-String -SimpleMatch 'swap-held').Count
            $rel = @($text | Select-String -SimpleMatch 'resize trace burst-release').Count
            $set = @($text | Select-String -SimpleMatch 'resize trace burst-settled').Count
            Rep ("  {0,-7} burst trace: swap-held={1} burst-release={2} burst-settled={3}" -f $scene, $held, $rel, $set)
            Assert ($held -gt 0) "E. $scene frames were held for the burst (swap-held=$held)"
            $tout = @($text | Select-String -SimpleMatch 'swap-hold-timeout').Count
            Assert ($tout -eq 0) "E. $scene no held frame ran out the renderer's hold timeout ($tout did)"
            Assert ($rel -gt 0 -and $rel -eq $set) "E. $scene every burst was released and settled ($rel released, $set settled)"
            # T3968: the chrome's commits are held with the frames and go up
            # at the release - once per pre-laid step, never left held.
            $crel = @($text | Select-String -SimpleMatch 'resize trace burst-chrome-release').Count
            Assert ($crel -ge $rel) "E. $scene the chrome's commits were held and released with every burst ($crel chrome releases, $rel bursts)"
            $ptext = if (Test-Path $p.log) { Get-Content $p.log } else { @() }
            Assert (@($ptext | Select-String -SimpleMatch 'swap-held').Count -eq 0) "E. $scene the shipped path holds nothing (negative control for the trace)"
            foreach ($dir in 'grow', 'shrink') {
                $limit = [int]([Math]::Max($p.$dir.MeanUs, 1) * $BurstBudgetPct / 100)
                Assert-Rate ($b.$dir.MeanUs -le $limit -and $b.$dir.Fps -ge $MinFps) `
                    "E. $scene a burst $dir step costs $($b.$dir.MeanUs)us at $($b.$dir.Fps) fps, budget ${limit}us ($BurstBudgetPct% of $($p.$dir.MeanUs)us) and $MinFps fps"
            }
        }
    }
    if ($AtFrame) {
        foreach ($scene in 'row3', 'viewer') {
            $a = $all["$scene/atframe"]; $p = $all["$scene/prelayout"]
            if ($null -eq $a.shrink -or $null -eq $a.grow -or $null -eq $p.grow) { Assert $false "H. $scene has at-frame and shipped samples"; continue }
            Assert ($a.shrink.Prelayouts -gt 0 -and $p.shrink.Prelayouts -eq 0) `
                "H. $scene at-frame lays shrinking steps out too ($($a.shrink.Prelayouts) at-frame, $($p.shrink.Prelayouts) shipped)"
            $text = if (Test-Path $a.log) { Get-Content $a.log } else { @() }
            $fc = @($text | Select-String -SimpleMatch 'resize trace frame-commit').Count
            # Traced against traced: the trace does not cover every drag of a
            # run (the summaries' prelayout counts do), as in E.
            $pre = @($text | Select-String -SimpleMatch 'resize trace prelayout-begin').Count
            Rep ("  {0,-7} at-frame trace: frame-commit={1} prelayout-begin={2}" -f $scene, $fc, $pre)
            # One per pre-laid step: the hold is per step, released at its
            # frame change or, failing that, by the next step or the drag's end.
            Assert ($fc -gt 0 -and $fc -eq $pre) "H. $scene the chrome was committed at the frame change for every traced pre-laid step ($fc commits, $pre steps)"
            $ptext = if (Test-Path $p.log) { Get-Content $p.log } else { @() }
            Assert (@($ptext | Select-String -SimpleMatch 'resize trace frame-commit').Count -eq 0) "H. $scene the shipped path holds nothing to the frame change (negative control for the trace)"
            # T4083: the terminals' new-size frames are held to the frame
            # change too, and released there (never by the renderer's timeout),
            # and a viewer host's move waits for it as well.
            $held = @($text | Select-String -SimpleMatch 'swap-held').Count
            $fsw = @($text | Select-String -SimpleMatch 'resize trace frame-swaps').Count
            $tout = @($text | Select-String -SimpleMatch 'swap-hold-timeout').Count
            $fmv = @($text | Select-String -SimpleMatch 'resize trace frame-moves').Count
            Rep ("  {0,-7} at-frame holds: swap-held={1} frame-swaps={2} timeouts={3} frame-moves={4}" -f $scene, $held, $fsw, $tout, $fmv)
            Assert ($held -gt 0 -and $fsw -gt 0) "H. $scene the terminals' frames were held to the frame change (swap-held=$held, frame-swaps=$fsw) (T4083)"
            Assert ($tout -eq 0) "H. $scene no held frame ran out the renderer's hold timeout ($tout did) (T4083)"
            if ($scene -eq 'viewer') {
                Assert ($fmv -gt 0) "H. viewer the viewer host's move was held to the frame change ($fmv steps) (T4083)"
            } else {
                Assert ($fmv -eq 0) "H. row3 no move is held where there is no viewer ($fmv) (T4083)"
            }
            Assert (@($ptext | Select-String -SimpleMatch 'swap-held').Count -eq 0) "H. $scene the shipped path holds no frame (negative control for the trace) (T4083)"
            foreach ($dir in 'grow', 'shrink') {
                $limit = [int]([Math]::Max($p.$dir.MeanUs, 1) * $BurstBudgetPct / 100)
                Assert-Rate ($a.$dir.MeanUs -le $limit -and $a.$dir.Fps -ge $MinFps) `
                    "H. $scene an at-frame $dir step costs $($a.$dir.MeanUs)us at $($a.$dir.Fps) fps, budget ${limit}us ($BurstBudgetPct% of $($p.$dir.MeanUs)us) and $MinFps fps"
            }
        }
    }
    if ($GrowLatch) {
        foreach ($scene in 'row3', 'viewer') {
            $g = $all["$scene/growlatch"]; $p = $all["$scene/prelayout"]
            if ($null -eq $g.shrink -or $null -eq $g.grow -or $null -eq $p.grow -or $null -eq $p.shrink) { Assert $false "J. $scene has grow-latch and shipped samples"; continue }
            $text = if (Test-Path $g.log) { Get-Content $g.log } else { @() }
            $go = @($text | Select-String -SimpleMatch 'resize trace grow-latch-go').Count
            # A log that ends on a guard with no span after it ends mid-step:
            # the app was stopped with that step in flight (T4229, seen on
            # 2026-12-16), so that one step was never going to release.
            $lastLatch = @($text | Select-String -Pattern 'resize trace grow-latch-(go|span)') | Select-Object -Last 1
            if ($null -ne $lastLatch -and $lastLatch.Line -match 'grow-latch-go') { $go-- }
            $waits = @($text | Select-String -SimpleMatch 'resize trace grow-latch-wait qpc').Count
            $spans = @($text | Select-String -SimpleMatch 'resize trace grow-latch-span').Count
            $fc = @($text | Select-String -SimpleMatch 'resize trace frame-commit').Count
            $tout = @($text | Select-String -SimpleMatch 'swap-hold-timeout').Count
            $fmv = @($text | Select-String -SimpleMatch 'resize trace frame-moves').Count
            $est = @($text | Select-String -Pattern 'grow-latch-span sample_us=(\d+) est_us=(\d+)' | ForEach-Object { [int]$_.Matches[0].Groups[2].Value })
            $lastEst = if ($est.Count -gt 0) { $est[$est.Count - 1] } else { -1 }
            Rep ("  {0,-7} grow-latch trace: go={1} waits={2} spans={3} frame-commit={4} timeouts={5} frame-moves={6} last-est={7}us" -f $scene, $go, $waits, $spans, $fc, $tout, $fmv, $lastEst)
            Assert ($go -gt 0 -and $spans -eq $go) "J. $scene the guard ran on growing and shrinking steps and measured each one (go=$go, spans=$spans)"
            Assert ($lastEst -ge 300 -and $lastEst -le 6000) "J. $scene the measured span stays inside its bounds (last estimate ${lastEst}us)"
            # T4229: a drag's first step is left out of the estimate - the
            # estimate after it is the one before it (0 on the first drag).
            $prevEst = 0; $firsts = 0; $moved = 0
            foreach ($m in @($text | Select-String -Pattern 'grow-latch-span sample_us=(\d+) est_us=(\d+) step=(\d+)')) {
                $e = [int]$m.Matches[0].Groups[2].Value
                if ([int]$m.Matches[0].Groups[3].Value -eq 0) { $firsts++; if ($e -ne $prevEst) { $moved++ } }
                $prevEst = $e
            }
            Assert ($firsts -gt 0 -and $moved -eq 0) "J. $scene each drag's first step stays out of the span estimate ($firsts first steps, $moved moved it) (T4229)"
            # T4229: the opening hold acts on a drag's first three steps only
            # (resize_burst.opening_steps), and wherever the guard had a
            # compose clock to wait on, it had one for the opening steps too.
            $opens = @($text | Select-String -Pattern 'opening-hold-us wait_us=(\d+) step=(\d+)' | ForEach-Object { [int]$_.Matches[0].Groups[2].Value })
            $lateOpens = @($opens | Where-Object { $_ -ge 3 }).Count
            Rep ("  {0,-7} opening holds: {1} (steps {2})" -f $scene, $opens.Count, (($opens | Sort-Object -Unique) -join ','))
            Assert ($lateOpens -eq 0) "J. $scene the opening hold runs on a drag's first 3 steps only ($($opens.Count) holds, $lateOpens past step 2) (T4229)"
            Assert ($waits -eq 0 -or $opens.Count -gt 0) "J. $scene the opening hold ran where the guard had a compose clock ($($opens.Count) holds, $waits guard waits) (T4229)"
            Assert ($fc -ge $go) "J. $scene every guarded grow's chrome was committed at the frame change ($fc commits, $go guarded)"
            Assert ($tout -eq 0) "J. $scene no held frame ran out the renderer's hold timeout ($tout did)"
            if ($scene -eq 'viewer') {
                Assert ($fmv -gt 0) "J. viewer the viewer host's move was held to the frame change ($fmv steps)"
            }
            # T3968: the shrink latch lays a shrink out ahead too; with the
            # latches off a shrink is not pre-laid.
            Assert ($g.shrink.Prelayouts -gt 0 -and $p.shrink.Prelayouts -eq 0) "J. $scene the shrink latch lays shrinking steps out ahead ($($g.shrink.Prelayouts) with the latches, $($p.shrink.Prelayouts) with them off) (T3968)"
            $ptext = if (Test-Path $p.log) { Get-Content $p.log } else { @() }
            Assert (@($ptext | Select-String -Pattern 'grow-latch-|opening-hold').Count -eq 0) "J. $scene the latch-off arm (GHOZTTY_RESIZE_{GROW,SHRINK,MOVED}_LATCH=0) never runs the guard (negative control for the trace and the opt-outs)"
            foreach ($dir in 'grow', 'shrink') {
                # A step's extra is the guard's deliberate wait for the
                # compose (resize_burst.releaseWait): at most one compose
                # period by construction, so that is its budget over the
                # latch-off step (8333us, one period at 120 Hz). Since T3968
                # a shrink is guarded too (the shrink latch); its latch-off
                # step is not pre-laid, so it also carries the pre-layout,
                # budgeted at -BurstBudgetPct of that step on top.
                if ($dir -eq 'grow') {
                    $limit = [int]$p.$dir.MeanUs + 8333
                    $how = "latch-off $($p.$dir.MeanUs)us + one 120 Hz compose"
                } else {
                    $limit = [int]([Math]::Max($p.$dir.MeanUs, 1) * $BurstBudgetPct / 100) + 8333
                    $how = "$BurstBudgetPct% of $($p.$dir.MeanUs)us + one 120 Hz compose"
                }
                Assert-Rate ($g.$dir.MeanUs -le $limit -and $g.$dir.Fps -ge $MinFps) `
                    "J. $scene a grow-latch $dir step costs $($g.$dir.MeanUs)us at $($g.$dir.Fps) fps, budget ${limit}us ($how) and $MinFps fps"
            }
        }
    }
    foreach ($scene in @(if (-not $ContentArms -and -not $Burst -and -not $AtFrame -and -not $GrowLatch) { 'row3', 'viewer' })) {
        $on = $all["$scene/prelayout"]; $off = $all["$scene/noprelayout"]
        if ($null -eq $on.grow -or $null -eq $off.grow) { Assert $false "B/C. $scene has both grow samples"; continue }
        Assert ($on.grow.Prelayouts -gt 0 -and $off.grow.Prelayouts -eq 0) `
            "B. $scene the pre-layout ran on growing steps only when on ($($on.grow.Prelayouts) on, $($off.grow.Prelayouts) off)"
        $limit = [int]($off.grow.MeanUs * $GrowBudgetPct / 100)
        Assert-Rate ($on.grow.MeanUs -le $limit) `
            "C. $scene a growing step costs $($on.grow.MeanUs)us with the pre-layout, budget ${limit}us ($GrowBudgetPct% of $($off.grow.MeanUs)us without)"
    }
    $shipped = if ($ContentArms) { '*/content' } else { '*/prelayout' }
    $slow = @($all.GetEnumerator() | Where-Object { $_.Key -like $shipped } | ForEach-Object { $_.Value.grow; $_.Value.shrink } | Where-Object { $null -ne $_ -and $_.Fps -lt $MinFps })
    Assert-Rate ($slow.Count -eq 0) "C. every shipped-path drag holds $MinFps fps or better ($($slow.Count) below)"
    # K (T2995): the sidebar card is repainted in the section it already has.
    $cards = @($live | Where-Object { $_.CardAllocs -ge 0 })
    if ($cards.Count -gt 0) {
        $painted = @($cards | Measure-Object CardPaints -Sum).Sum
        $made = @($cards | Measure-Object CardAllocs -Sum).Sum
        Assert ($painted -gt 0) "K. the drags repainted the sidebar card at all ($painted paints) - otherwise K tests nothing"
        Assert ($made -eq 0) "K. no drag made the sidebar card a new section ($made sections over $painted repaints)"
    }
    if ($Trace) {
        $rowLogs = @($all.GetEnumerator() | Where-Object { $_.Key -like 'row3/*' } | ForEach-Object { $_.Value.log })
        $st = Get-SyncStall $rowLogs
        Rep ("  row3 first-GL-call stage: new-size (gap>=4ms) n={0} median={1:N3} ms; same-size n={2} median={3:N3} ms" -f $st.NewN, $st.NewMs, $st.SameN, $st.SameMs)
        Assert ($st.NewN -ge 10 -and $st.SameN -ge 10 -and ($st.NewMs - $st.SameMs) -le 0.2) `
            ("F. a new-size terminal frame's first GL call is within 0.2 ms of a same-size frame's ({0:N3} vs {1:N3} ms, n={2}/{3})" -f $st.NewMs, $st.SameMs, $st.NewN, $st.SameN)
        $vLogs = @($all.GetEnumerator() | Where-Object { $_.Key -like 'viewer/*' } | ForEach-Object { $_.Value.log })
        $vb = Get-BatchMs $vLogs
        $rb = Get-BatchMs $rowLogs
        Rep ("  pane batch (batch-begin -> defer-end): viewer n={0} median={1:N3} ms; row3 n={2} median={3:N3} ms" -f $vb.N, $vb.Ms, $rb.N, $rb.Ms)
        Assert ($vb.N -ge 20 -and $rb.N -ge 20 -and ($vb.Ms - $rb.Ms) -le 0.5) `
            ("G. a viewer window's pane batch is within 0.5 ms of three terminals' ({0:N3} vs {1:N3} ms, n={2}/{3})" -f $vb.Ms, $rb.Ms, $vb.N, $rb.N)
        $allLogs = @($all.GetEnumerator() | ForEach-Object { $_.Value.log })
        $vw = Get-StampCount $allLogs 'vacated-whole'
        $vp = Get-StampCount $allLogs 'vacated-painted'
        $pct = if ($vp -gt 0) { [Math]::Round(100.0 * $vw / $vp) } else { 100 }
        Rep ("  vacated paints: {0} of {1} blit the whole desk ({2}%)" -f $vw, $vp, $pct)
        Assert ($vp -ge 40 -and $pct -le 25) `
            ("H. a step's vacated paint blits only what changed: {0} of {1} whole-desk blits ({2}%, at most 25%)" -f $vw, $vp, $pct)
    }
    Rep ''
    Rep "report: $report"
    Complete-TestBody
}
finally {
    Kill-RepoInstances
    Remove-TestDesktop
    Remove-Item env:GHOZTTY_PERF -ErrorAction SilentlyContinue
}

# T4388: a run against another build (-ExePath, e.g. a bisect worktree's) says
# nothing about THIS checkout's code, so its green must not stamp the guard -
# on 2026-12-16 a pre-regression bisect build stamped it green over a red HEAD.
$ownExe = [string]::Equals([IO.Path]::GetFullPath($exe), [IO.Path]::GetFullPath((Join-Path $repo 'zig-out\bin\ghoztty.exe')), [StringComparison]::OrdinalIgnoreCase)
if (-not $ownExe) { Write-Host "  NOT STAMPED (diagnostic run: -ExePath $exe is not this checkout's zig-out build)" }
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl -and -not $ContentArms -and -not $Burst -and -not $Trace -and -not $ReleaseSandbox -and $ownExe -and (Test-TestBodyComplete)) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard edge-drag-rate -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
