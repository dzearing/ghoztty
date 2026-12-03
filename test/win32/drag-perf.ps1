# @timing-sensitive - it measures wall-clock cost, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# T1343 acceptance: what a splitter drag COSTS, measured, at several pane
# counts, in both shapes of the frame wait.
#
# THE REPORT THIS EXISTS FOR (user, 2026-09-04): "the windows version is so
# much slower than the mac version. like resizing panes is janky and slow ...
# when I resize panes, they're slow to paint. It feels so unpolished."
#
# THE MECHANISM, because it decides what is measured. One mouse move during a
# divider drag is one `updateDividerDrag` -> `layoutSplitsLive` -> a layout
# pass, all of it on the UI thread, so the wall clock of that call IS the
# drag's frame time. Inside the pass every resized pane blocks on its renderer
# presenting a frame at the new size (`Surface.handleResize`), which is what
# stops DWM stretching stale content across the resize - a real guarantee worth
# keeping. Paid PER PANE it also made the drag degrade with every split: four
# panes meant four 16 ms stalls for one mouse move, about 15 fps of drag.
#
# T1343 collects the panes' frame events during the pass and waits for all of
# them ONCE at the end (`Window.endFrameWaitBatch`), so the guarantee costs one
# frame regardless of pane count. `GHOZTTY_DRAG_SERIAL_WAIT` puts the old
# per-pane wait back, which is what lets this script measure BOTH shapes on one
# build, one box and one afternoon instead of comparing across two builds.
#
# THE ORACLE. The app times its own drag and prints one line per drag at
# `WM_LBUTTONUP` (`Window.reportDragCost`, gated on `GHOZTTY_PERF`), with the
# tick broken into the parts it is actually made of:
#
#   divider drag ticks=.. mean_us=.. max_us=.. mean_wait_us=.. fps=.. panes=..
#                resizes_max=.. waits_max=.. waits_total=.. timeouts=.. stale=..
#                mean_layout_us=.. mean_place_us=.. mean_paint_us=..
#                mean_overlay_us=.. mean_resize_us=.. over_budget=..
#                wait=serial|batched verdict=..
#
# Read from the app rather than photographed from here for the reason
# resize-flicker.ps1 spells out at length: a frame is sub-frame-long and a
# cross-process probe catches it essentially never. The arithmetic behind the
# line (mean/max/fps/verdict, and the two wait ceilings) is pure and asserted
# in every lane by src/apprt/win32/drag_perf.zig.
#
# WHAT IS ASSERTED, and what is only recorded:
#   A. The oracle is live - a drag really reached the handler at every pane
#      count, in both modes, and really moved panes (`resizes/move`).
#   B. THE DEFECT: one mouse move performs ONE frame wait, whatever the pane
#      count. The COUNT is the assertion and the clock is not, because how long
#      a wait costs is a property of the machine (a compositor throttling
#      presents) while how many times the UI thread stopped to wait is a
#      property of the code. Measured on the 'unheld' shape
#      (`GHOZTTY_DRAG_NO_HOLD`, T2690): since T2459 the shipped drag holds the
#      grids and resizes none per move.
#   B2. (T2690) The shipped drag's per-move cost: every pane window moves
#      (resizes/move = pane count) and the UI thread waits for NO frame.
#   C. The shape this replaced really did multiply - 8 waits per move at 8
#      panes - and really did grow with the pane count ('serial', which is
#      the no-hold control plus the per-pane wait). Without C, B passes on a
#      build where the frame wait was simply deleted.
#   D. A batched drag holds two frames or better per move, and the drags being
#      compared really ran (tick counts).
#   F2. (T2813) A burst of posted moves in the composition tree coalesces: a
#      move whose successor is queued skips its pass, the drag still lands
#      every window, and the serial control on the same burst skips nothing.
#   G. (T2368) The pane sidebar's edge drag, on a 4-pane window: it reports
#      the same summary line (led by `sidebar`), relays every pane out per
#      move, waits for a frame once per move, and holds section D's budget.
#   The absolute numbers for every configuration are printed and written to
#   $env:TEMP\ghoztty-drag-perf\<stamp>\report.txt, which is the "measure
#   first, keep the numbers" half of the task. What they said on 2026-09-04,
#   at 8 panes, on this box: the per-pane shape spent 8.8ms of a 20.0ms move
#   waiting (49 fps); batching it spent 2.6ms of a 15.8ms move (63 fps). The
#   rest is pane placement (9.7ms) and the dim/banner overlay refresh (3.3ms),
#   which is T1345's half of the report and not this fix's.
#
# NOT asserted here: that resizing still shows no stale or stretched content.
# That is `test\win32\resize-flicker.ps1`, which owns the erase/clip oracle and
# runs a posted divider drag of its own; duplicating it here would be a second
# weaker copy of a check that already exists.
#
# Runs on the BACKGROUND test desktop (lib\TestDesktop.ps1) - no foreground
# stolen - and drives the drag with POSTED mouse messages, which is why it
# works there at all (SendInput does not).
#
# -NegativeControl inverts assertion B and MUST fail.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\drag-perf.ps1
param(
    [string]$ExePath,
    [int[]]$PaneCounts = @(2, 4, 8),
    [int]$Moves = 24,
    # Section G (T2368): the pane count the sidebar edge drag is measured on.
    [int]$SidebarPanes = 4,
    # Section F2 (T2813): the pane count the burst drag is measured on - 4, so
    # one layout pass is long enough for the posted moves to pile up behind it.
    [int]$BurstPanes = 4,
    [switch]$NegativeControl,
    [switch]$Interactive
)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-dragperf$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
Assert-GhozttyIsolatedBuild -Exe $exe | Out-Null

$WM_LBUTTONDOWN = 0x0201
$WM_LBUTTONUP = 0x0202
$WM_MOUSEMOVE = 0x0200
$MK_LBUTTON = [IntPtr]1
$FRAME_US = 16667

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $env:TEMP "ghoztty-drag-perf\$stamp"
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

function New-LParam([int]$x, [int]$y) {
    return [IntPtr](([int64]$y -shl 16) -bor ($x -band 0xFFFF))
}

# Box GPU 3D load, summed over every engine instance and capped at 100; -1
# when the counter is unavailable. Recorded beside section D because a clock
# verdict is a property of the box as much as of the code (T2241): the
# 2026-10-24 "41.6ms at 8 panes, paint 21ms" reds were taken under a
# GPU-heavy game, and an idle re-run on 2026-11-25 read 14.9ms / paint 1.4ms.
function Get-GpuLoad3D {
    try {
        $s = (Get-Counter '\GPU Engine(*engtype_3D)\Utilization Percentage' -ErrorAction Stop).CounterSamples
        return [int][math]::Min(100, ($s | Measure-Object -Property CookedValue -Sum).Sum)
    } catch { return -1 }
}
$GPU_BUSY_PCT = 50

function Get-VisiblePanes([IntPtr]$top) {
    return @(Get-TestChildWindows -Window $top -Class 'GhozttyTerminal' | Where-Object Visible)
}

function Kill-RepoInstances {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
}

# Every `<kind> drag ...` summary the app has printed so far, oldest first.
# Both drags report through one `Window.reportDragCost`, so a divider drag's
# line and a sidebar edge drag's (T2359) carry the same fields; only the
# leading word differs.
function Get-DragSamples([string]$log, [string]$Kind = 'divider') {
    if (-not (Test-Path $log)) { return @() }
    $out = @()
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match ("(?<![\w-])$Kind drag ticks=(\d+) mean_us=(\d+) max_us=(\d+) " +
                'mean_wait_us=(\d+) fps=(\d+) panes=(\d+) resizes_max=(\d+) waits_max=(\d+) ' +
                'waits_total=(\d+) timeouts=(\d+) stale=(\d+) (?:woken=\d+ )?mean_layout_us=(\d+) ' +
                'mean_place_us=(\d+) mean_paint_us=(\d+) ' +
                'mean_overlay_us=(\d+) mean_resize_us=(\d+) (?:mean_cards_us=\d+ )?' +
                'chrome_moves=(\d+) chrome_sb=(\d+) chrome_dim=(\d+) ' +
                'chrome_blits=(\d+) chrome_heals=(\d+) ' +
                'chrome_skipped=(\d+) (?:mean_chrome_move_us=\d+ )?over_budget=(\d+) ' +
                'wait=(\w+) chrome=(\w+) verdict=(\w+)')) {
            $o = [pscustomobject]@{
                Ticks       = [int]$Matches[1]
                MeanUs      = [int]$Matches[2]
                MaxUs       = [int]$Matches[3]
                MeanWaitUs  = [int]$Matches[4]
                Fps         = [int]$Matches[5]
                Panes       = [int]$Matches[6]
                ResizesMax  = [int]$Matches[7]
                WaitsMax    = [int]$Matches[8]
                WaitsTotal  = [int]$Matches[9]
                Timeouts    = [int]$Matches[10]
                Stale       = [int]$Matches[11]
                LayoutUs    = [int]$Matches[12]
                PlaceUs     = [int]$Matches[13]
                PaintUs     = [int]$Matches[14]
                OverlayUs   = [int]$Matches[15]
                ResizeUs    = [int]$Matches[16]
                ChromeMoves = [int]$Matches[17]
                ChromeSb    = [int]$Matches[18]
                ChromeDim   = [int]$Matches[19]
                ChromeBlits = [int]$Matches[20]
                ChromeHeals = [int]$Matches[21]
                ChromeSkip  = [int]$Matches[22]
                OverBudget  = [int]$Matches[23]
                Wait        = $Matches[24]
                Chrome      = $Matches[25]
                Verdict     = $Matches[26]
                CardsUs     = 0
                ChromeMoveUs = 0
            }
            # The card-region cut (T1906) - optional so an older build's
            # line still parses.
            if ($l -match 'mean_cards_us=(\d+)') { $o.CardsUs = [int]$Matches[1] }
            # The clock on the chrome moves themselves (T1350), optional for
            # the same reason.
            if ($l -match 'mean_chrome_move_us=(\d+)') { $o.ChromeMoveUs = [int]$Matches[1] }
            $out += $o
        }
    }
    return @($out)
}

# Drive one divider drag with posted mouse messages and hand back the summary
# line it produced, or $null if the app printed none.
function Invoke-DividerDrag([IntPtr]$top, [string]$log, [int]$moves) {
    $before = @(Get-DragSamples $log).Count
    $panes = @(Get-VisiblePanes $top)
    if ($panes.Count -lt 2) { return $null }
    $sorted = @($panes | Sort-Object Left)
    # The ROOT divider: every extra split below goes inside the RIGHT half, so
    # the leftmost pane's right edge is the boundary that owns the whole tree.
    # SCREEN coordinates, and Send-TestMouse does the client conversion per
    # target: the first version of this did the arithmetic itself against
    # GetWindowRect, landed a few pixels off inside the caption frame, and the
    # drag ran for 24 ticks against a ratio that was already clamped - every
    # tick relaying panes at geometry they already had, so nothing resized and
    # the whole measurement was of an empty layout pass.
    $second = @($panes | Where-Object { $_.Left -gt $sorted[0].Left } | Sort-Object Left)[0]
    $x = [int](($sorted[0].Right + $second.Left) / 2)
    $y = [int](($sorted[0].Top + $sorted[0].Bottom) / 2)
    $widthBefore = $sorted[0].Right - $sorted[0].Left

    [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action down -HoldMs 0)
    Start-Sleep -Milliseconds 150
    # Out and back, so the drag never runs into the ratio clamp and stops
    # producing layout work half way through the sample.
    $moved = $false
    for ($i = 1; $i -le $moves; $i++) {
        # 3 px a move: the peak (36 px at the default 24 moves) stays under
        # the 48 DIP a drag must go past a pane's minimum before the row FOLDS
        # that pane into a strip (T2124). At 8 panes the right half is already
        # under its minimum here, so a longer drag measured a fold - fewer
        # panes on screen - instead of the resize this harness is about.
        $dx = if ($i -le ($moves / 2)) { $i * 3 } else { ($moves - $i) * 3 }
        [void](Send-TestMouse -Window $top -Target $top -X ($x + $dx) -Y $y -Action move -HoldMs 0)
        Start-Sleep -Milliseconds 25
        if ($i -eq [int]($moves / 2)) {
            $now = @(Get-VisiblePanes $top | Sort-Object Left)[0]
            $moved = (($now.Right - $now.Left) -ne $widthBefore)
        }
    }
    [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action up -HoldMs 0)

    # The summary is written at button-up and reaches the redirected stderr
    # file when the app's buffer next flushes, which is not instant. Poll
    # rather than sleep-and-hope: the first version of this slept 500 ms and
    # reported NO SAMPLE for drags whose line landed one drag later.
    for ($t = 0; $t -lt 40; $t++) {
        Start-Sleep -Milliseconds 250
        $all = @(Get-DragSamples $log)
        if ($all.Count -gt $before) {
            $s = $all[$all.Count - 1]
            Add-Member -InputObject $s -NotePropertyName Moved -NotePropertyValue $moved -Force
            return $s
        }
    }
    return $null
}

# Grow the window's panes from $have to $want in the one-column stack every
# shape drags (T1854), sizing the window for $most panes on the first call
# ($have 1). Returns the new pane count. Shared by the divider shapes and the
# sidebar drag (T2368), so both measure the same layout.
function Build-PaneColumn([IntPtr]$top, [int]$have, [int]$want, [int]$most, [int]$width) {
    if ($have -eq 1) {
        $height = [math]::Max(900, 360 * ($most - 1) + 160)
        [void](Set-TestWindowPos -Window $top -X 40 -Y 40 -Width $width -Height $height)
        Start-Sleep -Milliseconds 800
    }
    while ($have -lt $want) {
        # First split makes the root boundary; the rest nest inside the
        # right half, so the root divider keeps resizing everything.
        $dir = if ($have -eq 1) { 'right' } else { 'down' }
        & $exe +split --direction=$dir 2>&1 | Out-Null
        $have++
        # Wait for the pane to actually exist rather than guessing at a
        # sleep: the first split has a shell to spawn and the earlier
        # 900 ms guess made the 2-pane drag land on a window that still
        # had one pane, which produced no sample at all.
        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            if (@(Get-VisiblePanes $top).Count -ge $have) { break }
        }
    }
    # settle: the last split's relayout and first shell paint finish before a drag is timed over them
    Start-Sleep -Milliseconds 500
    return $have
}

# One instance, one wait shape, one drag per pane count. Returns a hashtable of
# paneCount -> sample.
function Measure-DragShape([string]$mode, [int[]]$counts, [int]$moves) {
    $log = Join-Path $outDir "$mode-stderr.log"
    Kill-RepoInstances
    if ($mode -eq 'serial') { $env:GHOZTTY_DRAG_SERIAL_WAIT = '1' }
    else { Remove-Item env:GHOZTTY_DRAG_SERIAL_WAIT -ErrorAction SilentlyContinue }
    # T2690: since T2459/T2623 a divider drag holds every terminal's grid, so
    # the shipped drag resizes no grid and waits for no frame per move at all,
    # and the serial knob alone had nothing left to multiply (0 waits at every
    # pane count). `GHOZTTY_DRAG_NO_HOLD` puts the per-step resize back:
    # 'serial' is then the shape the user reported (one wait per pane per
    # move), 'unheld' is T1343's batched wait (one per move), and 'batched' -
    # the default - is what ships.
    if ($mode -eq 'serial' -or $mode -eq 'unheld') { $env:GHOZTTY_DRAG_NO_HOLD = '1' }
    else { Remove-Item env:GHOZTTY_DRAG_NO_HOLD -ErrorAction SilentlyContinue }
    # T1345's control shape: the pre-fix layered-chrome fan-out, on the same
    # build and the same box, so the two are comparable at all. The wait stays
    # batched here so the only thing that differs from 'batched' is the chrome.
    if ($mode -eq 'fanout') { $env:GHOZTTY_CHROME_FANOUT_LEGACY = '1' }
    else { Remove-Item env:GHOZTTY_CHROME_FANOUT_LEGACY -ErrorAction SilentlyContinue }
    # T2769: the panes in the window's composition tree, pointer first
    # ('tree') and with the old ordering forced back ('treeserial').
    if ($mode -like 'tree*') {
        $env:GHOZTTY_COMP_PANE_TREE = '1'
        $env:GHOZTTY_COMP_CHROME = '1'
    } else {
        # T4015: the pane tree is on by default; these modes measure child-window panes.
        $env:GHOZTTY_COMP_PANE_TREE = '0'
        # T3954: the chrome host is on by default; these modes measure the GDI chrome.
        $env:GHOZTTY_COMP_CHROME = '0'
    }
    if ($mode -eq 'treeserial') { $env:GHOZTTY_COMP_DRAG_SERIAL = '1' }
    else { Remove-Item env:GHOZTTY_COMP_DRAG_SERIAL -ErrorAction SilentlyContinue }
    $env:GHOZTTY_PERF = '1'

    $results = @{}
    # Glass off (T2239): glass panes never dim (T2281), and glass is the
    # default, so a default-config drag has no unfocused-pane washes at all
    # and every chrome/overlay number here read the empty case. With glass
    # off the 7 washes at 8 panes are up on the default ELEVATED cards, which
    # is the shape the overlay term has to stay cheap for.
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -Arguments @(
        '--config-default-files=false', '--background=#101014', '--session-persistence=false',
        '--macos-pane-glass=false')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { throw "no window for the $mode instance" }
        # Every shape stacks the extra panes in one column of a window tall
        # enough that none of them goes under the pane minimum and folds into
        # a strip. The alternating right/down layout this used to build folded
        # at 4 panes and up, and the posted mouse-down then missed the root
        # divider: no drag started, no summary was printed, and every count
        # above 2 was scored with the 2-pane sample or NO SAMPLE (T1854). The
        # tree shapes (T2769) proved the column first.
        $have = 1
        foreach ($want in ($counts | Sort-Object)) {
            $have = Build-PaneColumn ([IntPtr]$top) $have $want (($counts | Measure-Object -Maximum).Maximum) 1400
            $live = @(Get-VisiblePanes ([IntPtr]$top)).Count
            $s = Invoke-DividerDrag ([IntPtr]$top) $log $moves
            if ($null -eq $s) {
                Rep ("  {0,-8} panes={1,-2} NO SAMPLE (the app printed no drag summary)" -f $mode, $live)
            } else {
                # One -f, one format string: concatenating it inline binds the
                # last fragment to -f alone and prints the placeholders.
                $line = '  {0,-8} panes={1,-2} ticks={2,-3} mean={3,6}us max={4,6}us ' +
                'layout={13,6}us place={14,6}us paint={15,6}us cards={22,6}us wait={5,6}us overlay={7,6}us ~{8,4} fps ' +
                'resizes/move={9,-2} waits/move={10,-2} timeouts={11,-3} ' +
                'chrome move={16,-3}(sb {17,-2}/dim {18,-2}) {23,5}us blit={19,-2} heal={20,-3} skip={21,-3} {12}'
                Rep ($line -f $mode, $s.Panes, $s.Ticks, $s.MeanUs, $s.MaxUs,
                    $s.MeanWaitUs, $s.ResizeUs, $s.OverlayUs, $s.Fps, $s.ResizesMax,
                    $s.WaitsMax, $s.Timeouts, $s.Verdict, $s.LayoutUs, $s.PlaceUs, $s.PaintUs,
                    $s.ChromeMoves, $s.ChromeSb, $s.ChromeDim, $s.ChromeBlits,
                    $s.ChromeHeals, $s.ChromeSkip, $s.CardsUs, $s.ChromeMoveUs)
                $results[$want] = $s
            }
        }
    } finally {
        Kill-RepoInstances
        Remove-Item env:GHOZTTY_DRAG_SERIAL_WAIT -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_DRAG_NO_HOLD -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_CHROME_FANOUT_LEGACY -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_COMP_PANE_TREE -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_COMP_DRAG_SERIAL -ErrorAction SilentlyContinue
    }
    # T2769: each drag's compositor line, in the same order as the drags.
    $comp = @(Get-CompSamples $log)
    $i = 0
    foreach ($want in ($counts | Sort-Object)) {
        if (-not $results.ContainsKey($want)) { continue }
        $c = if ($i -lt $comp.Count) { $comp[$i] } else { $null }
        Add-Member -InputObject $results[$want] -NotePropertyName Comp -NotePropertyValue $c -Force
        if ($null -ne $c) {
            Rep ("  {0,-10} panes={1,-2} pointer-to-commit mean={2,5}us max={3,5}us commits={4,-3} passes={5,-3} skipped(queued/frame)={6}/{7} inside-frame={8} landed={9} off={10}" -f
                $mode, $results[$want].Panes, $c.MeanCommitUs, $c.MaxCommitUs, $c.Commits, $c.Passes,
                $c.SkippedQueued, $c.SkippedFrame, $c.InsideFrame, $c.Landed, $c.Off)
        }
        $i++
    }
    return $results
}

# Every `divider drag comp ...` pair the app has printed (T2769): the landed
# line, then the cost line, one pair per drag that wrote the visuals first.
function Get-CompSamples([string]$log) {
    if (-not (Test-Path $log)) { return @() }
    $out = @()
    $landed = $null
    foreach ($l in @(Get-Content $log -ErrorAction SilentlyContinue)) {
        if ($l -match 'divider drag comp landed=(\d+) off=(\d+)') {
            $landed = @([int]$Matches[1], [int]$Matches[2])
            continue
        }
        if ($l -match ('divider drag comp commits=(\d+) mean_commit_us=(\d+) max_commit_us=(\d+) ' +
                'passes=(\d+) skipped_queued=(\d+) skipped_frame=(\d+) passes_inside_frame=(\d+)')) {
            $out += [pscustomobject]@{
                Commits       = [int]$Matches[1]
                MeanCommitUs  = [int]$Matches[2]
                MaxCommitUs   = [int]$Matches[3]
                Passes        = [int]$Matches[4]
                SkippedQueued = [int]$Matches[5]
                SkippedFrame  = [int]$Matches[6]
                InsideFrame   = [int]$Matches[7]
                Landed        = if ($landed) { $landed[0] } else { -1 }
                Off           = if ($landed) { $landed[1] } else { -1 }
            }
            $landed = $null
        }
    }
    return @($out)
}

# T2813: one divider drag whose moves arrive FASTER than the app handles them,
# in the composition tree - the case T2769's coalescing exists for. Every
# other drag here goes through Send-TestMouse, which asks the target
# WM_NCHITTEST with a synchronous send before it posts, so the script waits
# for the app to drain each move before the next one exists: the queue never
# holds two moves and `skipped_queued` read 0 at every count (2026-11-07).
# Here the moves are POSTED back to back (Send-TestRawMessage - no hit test,
# no sleep), so while the first move's layout pass runs the rest pile up
# behind it, and each of them finds its successor already queued.
# -Serial is the control (`GHOZTTY_COMP_DRAG_SERIAL=1`): the old ordering
# never leaves a pass to a queued move, so the same burst skips nothing.
# Returns the drag's compositor sample (or $null) with the divider summary
# attached as `.Drag`, or $null with the reason on $script:burstWhy.
function Measure-BurstDrag([int]$count, [int]$moves, [switch]$Serial) {
    $tag = if ($Serial) { 'burstserial' } else { 'burst' }
    $log = Join-Path $outDir "$tag-stderr.log"
    $script:burstWhy = ''
    Kill-RepoInstances
    $env:GHOZTTY_PERF = '1'
    $env:GHOZTTY_COMP_PANE_TREE = '1'
    $env:GHOZTTY_COMP_CHROME = '1'
    if ($Serial) { $env:GHOZTTY_COMP_DRAG_SERIAL = '1' }
    else { Remove-Item env:GHOZTTY_COMP_DRAG_SERIAL -ErrorAction SilentlyContinue }
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -Arguments @(
        '--config-default-files=false', '--background=#101014', '--session-persistence=false',
        '--macos-pane-glass=false')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { $script:burstWhy = 'no window'; return $null }
        [void](Build-PaneColumn ([IntPtr]$top) 1 $count $count 1400)
        $panes = @(Get-VisiblePanes ([IntPtr]$top) | Sort-Object Left)
        if ($panes.Count -lt 2) { $script:burstWhy = "only $($panes.Count) pane(s) visible"; return $null }
        $second = @($panes | Where-Object { $_.Left -gt $panes[0].Left } | Sort-Object Left)[0]
        $x = [int](($panes[0].Right + $second.Left) / 2)
        $y = [int](($panes[0].Top + $panes[0].Bottom) / 2)
        # The posted moves carry CLIENT coordinates of the top-level window,
        # which is where Send-TestMouse posts the press (it converts itself).
        $origin = Get-TestWindowRect -Window ([IntPtr]$top) -Client
        $cx = $x - $origin.Left
        $cy = $y - $origin.Top
        $before = @(Get-CompSamples $log).Count
        $dragsBefore = @(Get-DragSamples $log).Count

        [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action down -HoldMs 0)
        # settle: a held press before the burst, the way a hand drags; the summary poll below is the handshake
        Start-Sleep -Milliseconds 150
        # Out and back by 3 px a move, the same path Invoke-DividerDrag takes
        # (inside the fold threshold, never into the ratio clamp), all of it
        # queued before the app has laid the first one out.
        $posted = 0
        for ($i = 1; $i -le $moves; $i++) {
            $dx = if ($i -le ($moves / 2)) { $i * 3 } else { ($moves - $i) * 3 }
            if (Send-TestRawMessage -Window ([IntPtr]$top) -Message $WM_MOUSEMOVE -WParam $MK_LBUTTON `
                    -LParam (New-LParam ($cx + $dx) $cy)) { $posted++ }
        }
        [void](Send-TestMouse -Window $top -Target $top -X $x -Y $y -Action up -HoldMs 0)

        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            $drags = @(Get-DragSamples $log)
            if ($drags.Count -gt $dragsBefore) {
                # The compositor pair is written just before the summary, so
                # it is in the file once the summary is; the serial control
                # writes none.
                $comp = @(Get-CompSamples $log)
                $c = if ($comp.Count -gt $before) { $comp[$comp.Count - 1] } else { $null }
                return [pscustomobject]@{ Comp = $c; Drag = $drags[$drags.Count - 1]; Posted = $posted }
            }
        }
        $script:burstWhy = "the app printed no drag summary ($posted of $moves moves posted)"
        return $null
    } finally {
        Kill-RepoInstances
        Remove-Item env:GHOZTTY_COMP_PANE_TREE -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_COMP_CHROME -ErrorAction SilentlyContinue
        Remove-Item env:GHOZTTY_COMP_DRAG_SERIAL -ErrorAction SilentlyContinue
    }
}

# T2368: the pane sidebar's edge drag on an N-pane window. Since T2359 every
# tick of it relays the grid out on the same live path a divider drag takes
# (`Window.setPaneSidebarWidth` -> `layoutSplitsLive`, timed per tick) and it
# prints the same summary line on release, led by `sidebar` - so the same
# per-tick budget applies, and until this section it was only ever measured
# on pane-sidebar-resize.ps1's 2-pane window.
#
# The panel starts expanded (`macos-pane-sidebar=expanded`, default 200 DIP
# wide), and the drag goes out and back by 3 px a move - 36 px at the peak,
# well inside the panel's 180..380 DIP clamp at any scale, so every tick
# changes the width and resizes the grid. Returns the sample, with
# `EdgeDragStarted` and `Visible` noted on it, or $null with the reason on
# $script:sidebarWhy.
function Measure-SidebarDrag([int]$count, [int]$moves) {
    $log = Join-Path $outDir 'sidebar-stderr.log'
    $script:sidebarWhy = ''
    Kill-RepoInstances
    $env:GHOZTTY_PERF = '1'
    $app = Start-OnTestDesktop -Exe $exe -StdErr $log -Arguments @(
        '--config-default-files=false', '--background=#101014', '--session-persistence=false',
        '--macos-pane-glass=false', '--macos-pane-sidebar=expanded')
    try {
        $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow' -TimeoutMs 20000
        if ($top -eq [IntPtr]::Zero) { $script:sidebarWhy = 'no window'; return $null }
        # The same one-column stack the divider shapes build (T1854), wide
        # enough for the expanded panel (720 DIP and up) at any scale this
        # box runs.
        [void](Build-PaneColumn ([IntPtr]$top) 1 $count $count 1600)
        $visible = @(Get-VisiblePanes ([IntPtr]$top)).Count
        $sb = @(Get-TestChildWindows -Window ([IntPtr]$top) -Class 'GhozttyPaneSidebar' | Where-Object Visible) | Select-Object -First 1
        if ($null -eq $sb) { $script:sidebarWhy = 'no visible pane sidebar'; return $null }
        $before = @(Get-DragSamples $log 'sidebar').Count
        $logFrom = @(Get-Content $log -ErrorAction SilentlyContinue).Count
        # Where the grip is depends on the pane style (`pane_sidebar.
        # pinnedGripInGutter`). Elevated - the default, and what this run
        # launches - it is the window's gutter between the panel's card and
        # the first pane, so the press goes to the top-level window there.
        # Flat, it is the last pixels inside the sidebar's own column
        # (pane-sidebar-resize.ps1's Get-PanelEdgeX).
        $first = @(Get-VisiblePanes ([IntPtr]$top) | Sort-Object Left)[0]
        if ($first.Left - $sb.Right -ge 2) {
            $target = [IntPtr]$top
            $x = [int](($sb.Right + $first.Left) / 2)
        } else {
            $target = [IntPtr]$sb.Hwnd
            $x = $sb.Right - 2
        }
        $y = [int](($sb.Top + $sb.Bottom) / 2)
        [void](Send-TestMouse -Window $top -Target $target -X $x -Y $y -Action down -HoldMs 0)
        # settle: a held press before the first move, the way a hand drags; the summary poll below is the handshake
        Start-Sleep -Milliseconds 150
        for ($i = 1; $i -le $moves; $i++) {
            $dx = if ($i -le ($moves / 2)) { $i * 3 } else { ($moves - $i) * 3 }
            [void](Send-TestMouse -Window $top -Target $target -X ($x + $dx) -Y $y -Action move -HoldMs 0)
            Start-Sleep -Milliseconds 25
        }
        [void](Send-TestMouse -Window $top -Target $target -X $x -Y $y -Action up -HoldMs 0)
        for ($t = 0; $t -lt 40; $t++) {
            Start-Sleep -Milliseconds 250
            $all = @(Get-DragSamples $log 'sidebar')
            if ($all.Count -gt $before) {
                $s = $all[$all.Count - 1]
                $since = @(Get-Content $log -ErrorAction SilentlyContinue | Select-Object -Skip $logFrom)
                $started = @($since | Where-Object { $_ -match 'pane sidebar edge drag start' }).Count -ge 1
                Add-Member -InputObject $s -NotePropertyName EdgeDragStarted -NotePropertyValue $started -Force
                Add-Member -InputObject $s -NotePropertyName Visible -NotePropertyValue $visible -Force
                return $s
            }
        }
        $script:sidebarWhy = "the app printed no sidebar drag summary ($visible panes visible, edge at x=$x)"
        return $null
    } finally {
        Kill-RepoInstances
    }
}

$td = New-TestDesktop -Interactive:$Interactive
try {
    Rep "T1343 splitter-drag cost, $stamp"
    Rep "  exe:   $exe"
    Rep "  moves: $Moves per drag; pane counts: $($PaneCounts -join ', ')"
    Rep ''
    Rep 'measurements (mean = one mouse move, end to end, on the UI thread):'

    # One fresh instance per shape AND pane count (T1854): each N-pane row is
    # then a drag over exactly N panes that nothing earlier in the run could
    # have shaped, and a count whose drag printed nothing stays MISSING from
    # its table - section A fails on it - instead of borrowing another
    # count's sample.
    $gpuStart = Get-GpuLoad3D
    $serial = @{}; $unheld = @{}; $fanout = @{}; $batched = @{}; $tree = @{}; $treeSerial = @{}
    $shapes = [ordered]@{ serial = $serial; unheld = $unheld; fanout = $fanout; batched = $batched; tree = $tree; treeserial = $treeSerial }
    foreach ($mode in $shapes.Keys) {
        foreach ($c in ($PaneCounts | Sort-Object)) {
            $r = Measure-DragShape $mode @($c) $Moves
            if ($r.ContainsKey($c)) { $shapes[$mode][$c] = $r[$c] }
        }
    }
    # T2368: the sidebar edge drag, default (batched) shape.
    $side = Measure-SidebarDrag $SidebarPanes $Moves
    if ($null -eq $side) {
        Rep ("  sidebar  panes={0,-2} NO SAMPLE ({1})" -f $SidebarPanes, $script:sidebarWhy)
    } else {
        $sideFmt = '  sidebar  panes={0,-2} ticks={1,-3} mean={2,6}us max={3,6}us layout={4,6}us place={5,6}us ' +
            'paint={6,6}us wait={7,6}us overlay={8,6}us ~{9,4} fps resizes/move={10,-2} waits/move={11,-2} ' +
            'timeouts={12,-3} over_budget={13} {14}'
        Rep ($sideFmt -f
            $side.Panes, $side.Ticks, $side.MeanUs, $side.MaxUs, $side.LayoutUs, $side.PlaceUs,
            $side.PaintUs, $side.MeanWaitUs, $side.OverlayUs, $side.Fps, $side.ResizesMax,
            $side.WaitsMax, $side.Timeouts, $side.OverBudget, $side.Verdict)
    }
    # T2813: the burst drag, coalescing on and its serial control.
    $burst = Measure-BurstDrag $BurstPanes $Moves
    $burstSerial = Measure-BurstDrag $BurstPanes $Moves -Serial
    foreach ($b in @(@('burst', $burst), @('burstserial', $burstSerial))) {
        $name = $b[0]; $r = $b[1]
        if ($null -eq $r) { Rep ("  {0,-11} panes={1,-2} NO SAMPLE ({2})" -f $name, $BurstPanes, $script:burstWhy); continue }
        if ($null -eq $r.Comp) {
            Rep ("  {0,-11} panes={1,-2} posted={2} ticks={3} no compositor line (mean {4}us)" -f
                $name, $r.Drag.Panes, $r.Posted, $r.Drag.Ticks, $r.Drag.MeanUs)
        } else {
            $c = $r.Comp
            Rep ("  {0,-11} panes={1,-2} posted={2} commits={3} passes={4} skipped(queued/frame)={5}/{6} inside-frame={7} landed={8} off={9}" -f
                $name, $r.Drag.Panes, $r.Posted, $c.Commits, $c.Passes, $c.SkippedQueued, $c.SkippedFrame,
                $c.InsideFrame, $c.Landed, $c.Off)
        }
    }
    $gpuEnd = Get-GpuLoad3D
    Rep "box GPU 3D load: ${gpuStart}% before the drags, ${gpuEnd}% after (-1 = counter unavailable)"
    Rep ''

    # ---- A. the oracle is live in both shapes ---------------------------
    Assert ($serial.Keys.Count -eq $PaneCounts.Count) `
    ("the serial shape produced a drag summary at every pane count " +
        "($($serial.Keys.Count)/$($PaneCounts.Count))")
    Assert ($unheld.Keys.Count -eq $PaneCounts.Count) `
    ("the unheld shape produced a drag summary at every pane count " +
        "($($unheld.Keys.Count)/$($PaneCounts.Count))")
    Assert ($batched.Keys.Count -eq $PaneCounts.Count) `
    ("the batched shape produced a drag summary at every pane count " +
        "($($batched.Keys.Count)/$($PaneCounts.Count))")
    if ($serial.Keys.Count -eq 0 -or $unheld.Keys.Count -eq 0 -or $batched.Keys.Count -eq 0) {
        throw 'no drag samples at all - GHOZTTY_PERF oracle missing (release build?)'
    }
    # Having a row is not having the RIGHT row (T2240): on 2026-10-24 every
    # shape printed two identical panes=2 rows and no panes=4 row while the
    # counts above still read 3/3, because a drag over a folded layout handed
    # back a 2-pane sample under the 4-pane key. The app stamps each summary
    # with the panes the drag actually resized, so a row filed under N must
    # say panes=N.
    $misfiled = @()
    foreach ($mode in $shapes.Keys) {
        foreach ($c in @($shapes[$mode].Keys)) {
            $got = $shapes[$mode][$c].Panes
            if ($got -ne $c) { $misfiled += "$mode $c-pane row reports panes=$got" }
        }
    }
    Assert ($misfiled.Count -eq 0) `
    ("every shape's N-pane row is a drag over N panes, not another count's sample" +
        $(if ($misfiled.Count) { " ($($misfiled -join '; '))" } else { " ($($shapes.Count) shapes x $($PaneCounts.Count) counts)" }))

    $lo = ($PaneCounts | Sort-Object)[0]
    $hi = ($PaneCounts | Sort-Object)[-1]

    # ---- B. the batched pass waits ONCE, whatever the pane count ---------
    #
    # THE COUNT, not the clock, is the assertion. How long one wait costs is a
    # property of the machine - a hidden test desktop presents without the
    # compositor throttling it, so on this box the waits return in microseconds
    # and the very stall being fixed is invisible here (measured: mean_wait_us
    # ~0 in both shapes, timeouts 0). How many times the UI thread agreed to
    # stop and wait is a property of the CODE, it is what multiplies by 16 ms on
    # a real desktop, and it is the same number on any box.
    #
    # Measured on the UNHELD shape (T2690): the shipped drag holds the grids
    # (T2459) and waits for nothing per move, so T1343's batch is only
    # exercised where the grids really resize - a rest mid-drag, the release,
    # and the `GHOZTTY_DRAG_NO_HOLD` control that keeps every step resizing.
    $uLo = $unheld[$lo]; $uHi = $unheld[$hi]
    $bLo = $batched[$lo]; $bHi = $batched[$hi]
    $flat = ($uHi.WaitsMax -le 1 -and $uLo.WaitsMax -le 1)
    if ($NegativeControl) { $flat = -not $flat }
    Assert $flat ("a drag that resizes the grids performs ONE frame wait per move at every pane count " +
        "(unheld: ${lo} panes $($uLo.WaitsMax) wait/move, $hi panes $($uHi.WaitsMax) wait/move)")

    # ---- B2. the shipped drag's per-move cost holds no frame wait (T2690) -
    # What a mouse move costs on the default drag: every pane WINDOW still
    # follows the layout (resizes/move = the pane count, so the move did real
    # work), and the UI thread stops for NO frame - the grids are held and
    # take their size once at a rest or the release. A wait creeping back in
    # is a cost that multiplies by 16 ms on a vsync-throttled desktop.
    $heldFree = ($bHi.WaitsMax -eq 0 -and $bLo.WaitsMax -eq 0 -and
        $bHi.ResizesMax -ge $hi -and $bLo.ResizesMax -ge $lo)
    if ($NegativeControl) { $heldFree = -not $heldFree }
    Assert $heldFree ("the shipped drag moves every pane and waits for no frame per move " +
        "(${lo} panes: $($bLo.ResizesMax) resizes/$($bLo.WaitsMax) waits per move, " +
        "$hi panes: $($bHi.ResizesMax)/$($bHi.WaitsMax))")
    # Reported, not asserted - a clock on this box is not the code's property.
    Rep ("  per-move cost at $hi panes: serial $($serial[$hi].MeanUs)us (wait $($serial[$hi].MeanWaitUs)us), " +
        "unheld $($uHi.MeanUs)us (wait $($uHi.MeanWaitUs)us), held/shipped $($bHi.MeanUs)us (wait $($bHi.MeanWaitUs)us)")

    # ---- C. the shape this replaced really did multiply ------------------
    # Without this, B passes just as happily on a build where the whole frame
    # wait has been deleted, or on one where nothing resizes at all.
    $sLo = $serial[$lo]; $sHi = $serial[$hi]
    Assert ($sHi.WaitsMax -gt $uHi.WaitsMax) `
    ("the per-pane wait this replaced multiplied by the pane count: at $hi panes " +
        "it waited $($sHi.WaitsMax) times per move, the batched pass waits $($uHi.WaitsMax)")
    Assert ($sHi.WaitsMax -gt $sLo.WaitsMax) `
    ("...and it got worse with every split, which is the user's report: " +
        "$($sLo.WaitsMax) waits/move at $lo panes, $($sHi.WaitsMax) at $hi")

    # The cost that multiplication carries on a desktop that throttles presents,
    # stated from the app's own timeout bound rather than from a stopwatch this
    # box cannot honestly hold. `drag_perf.serialWaitCeilingUs` is the same
    # arithmetic, asserted in every test lane.
    Rep ("  worst case on a vsync-throttled desktop: serial $($sHi.WaitsMax) x 16ms = " +
        "$($sHi.WaitsMax * 16)ms per mouse move at $hi panes; batched 16ms flat")

    # ---- D. a batched drag still feels smooth ----------------------------
    # Two frames rather than one: this runs on a background desktop beside a
    # build machine, and the claim being defended is "the drag keeps up", not a
    # 60 fps guarantee the box cannot promise under load.
    $worst = ($batched.Values | Measure-Object -Property MeanUs -Maximum).Maximum
    # The verdict is unchanged by the load; only its label says what the box
    # was doing, so a red under a busy GPU is re-run idle before it is filed.
    $gpuBusy = ([math]::Max($gpuStart, $gpuEnd) -ge $GPU_BUSY_PCT)
    Assert ($worst -le (2 * $FRAME_US)) `
    ("every batched drag holds two frames or better (worst mean ${worst}us, " +
        "budget $(2 * $FRAME_US)us; box GPU 3D load ${gpuStart}%/${gpuEnd}%" +
        $(if ($gpuBusy) { " - GPU-BUSY BOX: re-run idle before filing this as a regression (T2241)" } else { '' }) + ")")
    $script:gpuBusy = $gpuBusy
    $ticks =($batched.Values | Measure-Object -Property Ticks -Minimum).Minimum
    Assert ($ticks -ge 8) `
    ("each measured drag really moved (fewest ticks in a batched drag: $ticks)")

    # ---- E. the layered-chrome fan-out (T1345) ---------------------------
    #
    # Same discipline as B/C above: the COUNT is the assertion, the clock is
    # reported. One mouse move used to re-glue every pane's chrome twice over -
    # `WM_MOVE` and `WM_SIZE` both landed on the scrollbar - and each reposition
    # walked the desktop z-order and re-blitted a layered bitmap that had not
    # changed. `fanout` is that shape, on this build, so the two are comparable
    # on the same box in the same minute rather than against a number written
    # down on a quieter afternoon.
    $fLo = $fanout[$lo]; $fHi = $fanout[$hi]
    Assert ($fanout.Keys.Count -eq $PaneCounts.Count) `
    ("the legacy-chrome shape produced a drag summary at every pane count " +
        "($($fanout.Keys.Count)/$($PaneCounts.Count))")

    # T2690: since T2491 the washes (and the rest of a composition pane's
    # chrome) are child visuals of the pane's own tree, so a drag moves NO
    # chrome popup in either shape - the legacy fan-out has nothing left to
    # fan out (0 moves, 0 walks). Zero is then the best answer, not a dead
    # measurement: section E2 below proves the washes are really up. A popup
    # that comes back must still move less than the legacy shape moves it.
    $fewer = ($bHi.ChromeMoves -eq 0 -or $bHi.ChromeMoves -lt $fHi.ChromeMoves)
    if ($NegativeControl) { $fewer = -not $fewer }
    Assert $fewer ("one mouse move repositions less chrome than it used to, or none: at $hi " +
        "panes legacy $($fHi.ChromeMoves) moves, now $($bHi.ChromeMoves)")

    # Legacy heals on every reposition, so it walks only when something moved.
    Assert ($bHi.ChromeHeals -eq 0 -and ($fHi.ChromeHeals -gt 0 -or $fHi.ChromeMoves -eq 0)) `
    ("a live layout pass no longer walks the z-order for popups that were " +
        "already up (at $hi panes: legacy $($fHi.ChromeHeals) walks/move over " +
        "$($fHi.ChromeMoves) moves -> $($bHi.ChromeHeals))")

    Assert ($bHi.ChromeBlits -lt $fHi.ChromeBlits) `
    ("...and no longer hands the compositor bitmaps it already has (at $hi " +
        "panes: $($fHi.ChromeBlits) layered blits/move -> $($bHi.ChromeBlits))")

    # The skips are counted so a change that quietly stops skipping reads as a
    # number rather than as a feeling.
    Assert ($bHi.ChromeSkip -gt 0) `
    ("the skipped work is accounted for rather than merely absent " +
        "($($bHi.ChromeSkip) declined blits+walks per move at $hi panes)")

    # Timing is REPORTED, not asserted: the difference is a few ms on a box
    # whose run-to-run spread is about that wide, and a perf harness that fails
    # on noise gets disabled rather than believed.
    Rep ("  chrome fan-out at $hi panes: legacy $($fHi.ChromeMoves) moves/" +
        "$($fHi.ChromeBlits) blits/$($fHi.ChromeHeals) z-order walks per mouse move, " +
        "overlay term $($fHi.OverlayUs)us, mean $($fHi.MeanUs)us")
    Rep ("                          now: $($bHi.ChromeMoves) moves/" +
        "$($bHi.ChromeBlits) blits/$($bHi.ChromeHeals) z-order walks, " +
        "overlay term $($bHi.OverlayUs)us, mean $($bHi.MeanUs)us")
    Rep ("                    at $lo panes: legacy $($fLo.ChromeMoves) moves -> " +
        "now $($bLo.ChromeMoves)")

    # ---- E. what the remaining chrome moves cost (T1350) -----------------
    # T1350 asked whether putting each pane's chrome into ONE popup is worth
    # it. The most that could ever give back is the time spent inside the
    # moves that are left, so the app clocks them, and this states the ceiling:
    # one popup per resized pane instead of one per piece. Asserted only that
    # the clock is live - a ceiling read off a dead clock would close the
    # question on a zero nobody measured.
    $clockLive = ($bHi.ChromeMoves -eq 0 -or $bHi.ChromeMoveUs -gt 0)
    if ($NegativeControl) { $clockLive = -not $clockLive }
    Assert $clockLive ("the chrome moves are clocked, not only counted: at $hi panes " +
        "$($bHi.ChromeMoves) moves cost $($bHi.ChromeMoveUs)us per mouse move")
    if ($bHi.ChromeMoves -gt 0 -and $bHi.MeanUs -gt 0) {
        # A pane owns at most one popup of each kind, so the fewest windows a
        # one-popup-per-pane design could still move is the largest per-kind
        # count - which makes the saving below an upper bound, not a guess.
        $other = $bHi.ChromeMoves - $bHi.ChromeSb - $bHi.ChromeDim
        $kept = [math]::Max([math]::Max($bHi.ChromeSb, $bHi.ChromeDim), [math]::Max($other, 1))
        $ceiling = [int]($bHi.ChromeMoveUs * ($bHi.ChromeMoves - $kept) / $bHi.ChromeMoves)
        $pct = [math]::Round(100.0 * $ceiling / $bHi.MeanUs, 2)
        Rep ("  one popup per pane (T1350) at $hi panes: $($bHi.ChromeMoves) chrome moves " +
            "-> at most $kept, saving at most ${ceiling}us of a $($bHi.MeanUs)us move ($pct%)")
    }

    # ---- E2. the washes are really up, and cost what they should (T2239) -
    # Every number in this script is only as good as the chrome it drags. With
    # glass on (the default) nothing dims, so the overlay term measured the
    # empty case and read ~0.2 ms whatever the wash code did. The run now has
    # glass off; this proves the washes actually showed, so a later default or
    # launch-argument change cannot quietly put the empty case back. COUNT,
    # not clock, like B/C: the overlay term is reported beside it.
    $bLog = Join-Path $outDir 'batched-stderr.log'
    $washes = @(Select-String -Path $bLog -Pattern 'dim overlay shown' -ErrorAction SilentlyContinue).Count
    $washesUp = ($washes -ge ($hi - 1))
    if ($NegativeControl) { $washesUp = -not $washesUp }
    Assert $washesUp ("the unfocused panes really dim during the drag: $washes wash(es) shown " +
        "for $hi panes (want >= $($hi - 1)); overlay term $($bHi.OverlayUs)us per mouse move")

    # ---- F. pointer first in the composition tree (T2769) ---------------
    # With the panes in the window's composition tree, a move writes every
    # pane visual where the layout puts it and commits BEFORE the layout pass
    # (the windows and their resizes), which then runs at most once a frame.
    # The app clocks the move from its top to that commit; the T2556
    # measurement had the pointer waiting ~15.7 ms on the whole pass.
    $tLo = $tree[$lo]; $tHi = $tree[$hi]
    $compLo = if ($tLo) { $tLo.Comp } else { $null }
    $compHi = if ($tHi) { $tHi.Comp } else { $null }
    Assert ($null -ne $compLo -and $null -ne $compHi -and $compLo.Commits -gt 0 -and $compHi.Commits -gt 0) `
    ("in the composition tree every drag wrote the visuals ahead of its pass " +
        "($lo panes: $(if ($compLo) { $compLo.Commits } else { 'no line' }) commits, " +
        "$hi panes: $(if ($compHi) { $compHi.Commits } else { 'no line' }))")
    if ($null -ne $compLo -and $null -ne $compHi) {
        $fast = ($compLo.MeanCommitUs -lt 2000 -and $compHi.MeanCommitUs -lt 2000)
        if ($NegativeControl) { $fast = -not $fast }
        Assert $fast ("the card edge reaches the screen within 2 ms of the move: pointer-to-commit " +
            "mean $($compLo.MeanCommitUs)us at $lo panes, $($compHi.MeanCommitUs)us at $hi " +
            "(the whole move: $($tLo.MeanUs)us / $($tHi.MeanUs)us)")
        Assert ($compLo.InsideFrame -eq 0 -and $compHi.InsideFrame -eq 0) `
        ("at most one layout pass per display frame (passes inside a frame of the last: " +
            "$($compLo.InsideFrame) at $lo panes, $($compHi.InsideFrame) at $hi; " +
            "passes $($compLo.Passes)/$($compHi.Passes) for $($compLo.Commits)/$($compHi.Commits) moves)")
        Assert ($compLo.Off -eq 0 -and $compHi.Off -eq 0 -and $compLo.Landed -gt 0 -and $compHi.Landed -gt 0) `
        ("the drag ends with every pane window at its slot and its visual back over it " +
            "($lo panes: $($compLo.Landed) landed/$($compLo.Off) off, $hi panes: $($compHi.Landed)/$($compHi.Off))")
    }
    # The control: the old ordering on the same build writes nothing ahead of
    # its pass, so the pointer waits on the whole move - which is what makes the
    # 2 ms row above a measurement of the fix rather than of the box.
    $sComp = @($treeSerial.Values | Where-Object { $null -ne $_.Comp })
    $sMean = ($treeSerial.Values | Measure-Object -Property MeanUs -Minimum).Minimum
    Assert ($treeSerial.Keys.Count -gt 0 -and $sComp.Count -eq 0) `
    ("GHOZTTY_COMP_DRAG_SERIAL puts the old ordering back: no compositor write ahead of the pass " +
        "in $($treeSerial.Keys.Count) drags, the pointer waits the whole move (fastest mean ${sMean}us)")

    # ---- F2. a burst of moves really coalesces (T2813) -----------------
    # Section F's drags are paced by Send-TestMouse's synchronous hit test, so
    # no move ever finds its successor queued. This one posts every move
    # before the first is laid out: a queued move must leave its pass to the
    # move behind it, and the drag must still end with every window at its
    # slot. The serial control on the same burst skips nothing, which is what
    # makes the skip count a property of T2769's coalescing, not of the burst.
    $bc = if ($burst) { $burst.Comp } else { $null }
    Assert ($null -ne $bc -and $burst.Posted -eq $Moves -and $bc.Commits -gt 0) `
    ("the burst drag ran in the composition tree with every move posted ahead of the app " +
        $(if ($null -eq $burst) { "(no sample: $script:burstWhy)" }
          elseif ($null -eq $bc) { "(no compositor line; $($burst.Posted)/$Moves posted)" }
          else { "($($burst.Posted)/$Moves posted, $($bc.Commits) commits)" }))
    if ($null -ne $bc) {
        $coalesced = ($bc.SkippedQueued -gt 0)
        if ($NegativeControl) { $coalesced = -not $coalesced }
        Assert $coalesced ("a move whose successor is already queued skips its layout pass: " +
            "skipped_queued=$($bc.SkippedQueued) skipped_frame=$($bc.SkippedFrame) " +
            "passes=$($bc.Passes) for $($bc.Commits) moves at $BurstPanes panes")
        Assert ($bc.Landed -gt 0 -and $bc.Off -eq 0) `
        ("...and the coalesced drag still lands every pane window at its slot " +
            "(landed=$($bc.Landed) off=$($bc.Off))")
    }
    $sc = if ($burstSerial) { $burstSerial.Comp } else { $null }
    Assert ($null -ne $burstSerial -and $burstSerial.Drag.Ticks -gt 0 -and
        ($null -eq $sc -or $sc.SkippedQueued -eq 0)) `
    ("control: the same burst under GHOZTTY_COMP_DRAG_SERIAL skips no pass for a queued move " +
        $(if ($null -eq $burstSerial) { "(no sample: $script:burstWhy)" }
          else { "($($burstSerial.Drag.Ticks) ticks, skipped_queued=$(if ($sc) { $sc.SkippedQueued } else { '0 (no compositor line)' }))" }))

    # ---- G. the pane sidebar's edge drag (T2368) -------------------------
    # The same budget a divider drag is held to, on the path T2359 put the
    # sidebar drag on. COUNTS first, like B/C: the drag really started on the
    # edge, really resized every pane on each move, and waited for a frame
    # ONCE per move; then the clock, against the section-D budget.
    Assert ($null -ne $side) `
    ("the sidebar edge drag produced a drag summary on a $SidebarPanes-pane window" +
        $(if ($null -eq $side) { " ($($script:sidebarWhy))" } else { " ($($side.Ticks) ticks)" }))
    if ($null -ne $side) {
        Assert ($side.EdgeDragStarted -and $side.Ticks -ge 8) `
        ("the press landed on the panel's edge and the drag moved it (edge drag start logged: " +
            "$($side.EdgeDragStarted), ticks $($side.Ticks))")
        Assert ($side.Panes -eq $SidebarPanes -and $side.ResizesMax -ge $SidebarPanes) `
        ("each tick relaid the whole grid out: panes=$($side.Panes) resizes/move=$($side.ResizesMax) " +
            "on a $SidebarPanes-pane window ($($side.Visible) visible)")
        $once = ($side.WaitsMax -le 1 -and $side.WaitsTotal -ge 1)
        if ($NegativeControl) { $once = -not $once }
        Assert $once ("a sidebar tick waits for a frame ONCE, not once per pane " +
            "($($side.WaitsMax) wait/move max, $($side.WaitsTotal) over the drag, $($side.Timeouts) timeouts)")
        Assert ($side.MeanUs -le (2 * $FRAME_US)) `
        ("the sidebar edge drag holds two frames or better at $SidebarPanes panes (mean $($side.MeanUs)us, " +
            "max $($side.MaxUs)us, budget $(2 * $FRAME_US)us, verdict $($side.Verdict)" +
            $(if ($script:gpuBusy) { " - GPU-BUSY BOX: re-run idle before filing this as a regression (T2241)" } else { '' }) + ")")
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

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard drag-perf -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
