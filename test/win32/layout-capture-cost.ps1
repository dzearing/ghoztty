# @timing-sensitive - it measures wall-clock cost, so it runs with nothing beside it (scripts/acceptance-parallel.ps1, T1960).
# T412 acceptance: what one session-layout sync COSTS the UI thread, measured
# on box at the pane counts the user actually runs.
#
# WHY THIS EXISTS. T109 made every layout sync do a per-pane structured VT dump
# (up to 600 rows) under the pane's renderer mutex, and `App.syncSessionLayout`
# runs on the UI thread. Two triggers are not rare:
#
#   * a window DRAG or a maximize/restore writes it synchronously at the end of
#     the gesture (T220 - the manifest is written before the placement memory
#     so a kill between the two cannot strand the frame), and
#   * the T922 refresh writes it up to every two seconds while panes print.
#
# T412 was filed believing the drag re-armed a 250 ms debounce over and over.
# It does not - and has not since T220 - so the question narrowed rather than
# went away: ONE synchronous capture at the end of every gesture, on the thread
# that has to repaint. Nothing measured said whether that was affordable.
#
# WHAT IT FOUND, and what changed because of it. Eight panes printing
# continuously cost **991 ms** per capture, mean 593 ms - a full second of frozen
# UI every time the user let go of a window edge, and again whenever the T922
# refresh fired. Almost none of it was the dump itself (151 KB of VT); it was
# waiting on `renderer_state.mutex`, which the IO thread holds while feeding
# output. So a sync now says whether it needs FRESH screens: a drag, a tab, a
# split, a rename move the topology and carry the last screens forward
# (`ScreenCapture.reuse`, `Surface.last_snapshot`), and only the T922 refresh -
# which waits for quiet first - and the quit/shutdown flush re-dump. Section F
# is what keeps that true.
#
# HOW IT MEASURES. `App.reportLayoutCost` (T412) emits one machine-readable line
# per sync - `session-layout sync total_us=... capture_us=... write_us=...
# push_us=... panes=... snapshot_bytes=... wrote=... fresh_screens=...` - at
# DEBUG, which a Debug
# build writes to stderr and this script redirects to a file. (At INFO, and only
# when the sync missed the frame budget, so a release user's log carries the
# hitch and nothing else.) The script then drives real drag-resize gestures
# through the real WM_ENTERSIZEMOVE/WM_EXITSIZEMOVE path and reads the samples
# those gestures produced.
#
# THE ARMS. Three pane counts (1, 3, 8), each measured twice:
#
#   * IDLE - every pane sitting at a prompt. The floor.
#   * FLOODED - every split printing continuously. This is the interesting one:
#     the dump takes `renderer_state.mutex`, which the IO thread holds while
#     feeding output, so a busy pane is the worst case and an idle one says
#     almost nothing about it.
#
# WHAT T412 LEFT BEHIND, and what section G measures. T412 made every TOPOLOGY
# trigger cheap, and left the one caller that must have fresh screens paying the
# full price: the T922 refresh waits for the panes to go quiet before it
# re-dumps, but that wait has a 30-second ceiling, and a pane that never pauses
# walks into it every time. So a long build in a pane still froze the window for
# about a second every half minute - the shape the user runs daily, and the one
# no arm above could see, because every arm above measures a drag. T1311 turned
# that forced capture into an INCREMENTAL bounded round: it spends one frame on
# the panes the round has not refreshed yet, carries the rest forward, and
# finishes on the following ticks. Section G holds the panes flooded past the
# ceiling and asserts both halves - the forced capture fits the frame, AND every
# busy pane's recorded screen still moves forward while it is held busy.
#
# THE BUDGET is one display frame at 60 Hz (16,667 us), because that is the unit
# the cost is spent in - the sync blocks the message pump, so a sync that fits
# in a frame cannot drop one and a sync that does not is a visible hitch at the
# end of the drag. `src\apprt\win32\layout_cost.zig` owns that number; this
# script asserts against it.
#
# Fully hermetic: a per-run $env:LOCALAPPDATA, a private IPC endpoint, its own
# agent binary, and a background test desktop. It only ever kills ghoztty /
# ghoztty-agent processes launched from this repo's zig-out.
#
#   powershell -NoProfile -File test\win32\layout-capture-cost.ps1

param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [string]$AgentExe = 'D:\git\ghoztty\zig-out\bin\ghoztty-agent.exe',
    [int]$Gestures = 6,
    # T1516 negative control: score the run against a budget nobody could meet,
    # to prove the cost assertions still go red. 0 = the budget layout_cost.zig owns.
    [int]$BudgetOverrideUs = 0,
    # T3106 A/B: run the app with the pre-T3106 INLINE manifest write
    # (GHOZTTY_LAYOUT_WRITE_INLINE, honoured by Debug builds only), so section H
    # measures what the UI thread paid before the writer thread. Never stamps.
    [switch]$InlineWrite,
    [switch]$Interactive
)

# T351: the shared reset/kill helpers. Dot-sourced ahead of any isolation setup,
# because it drops an inherited $GHOZTTY_IPC_SOCKET - a test never wants the
# caller pane's endpoint.
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

# T1494 (T691 tranche 2): this run's own AGENT lineage, minted ahead of the
# first reset - a run that mints one after it has started an agent has two.
# Without it every reset below killed whatever repo agent was holding the
# box's panes (the dev install's, the other loop lane's) just so this script
# could have one, and no two of these suites could run at the same time.
# lib\TestDesktop.ps1 comes with it: the scoped kill asks it which
# ghoztty.exe pids are OURS, and refuses rather than widening if it cannot.
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestAgentLineage -Tag 'capcost')

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0
$script:rows = @()

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ }
    else { "  FAIL $name"; $script:failures++ }
}

# The budget, kept in step with layout_cost.zig by reading it FROM there. A
# hand-copied constant is a second definition, and the one thing worse than an
# unmeasured cost is a budget that silently stopped matching the code's.
$budgetUs = 16667
$costSrc = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'src\apprt\win32\layout_cost.zig'
if (Test-Path $costSrc) {
    $m = [regex]::Match((Get-Content $costSrc -Raw), 'frame_budget_us:\s*u64\s*=\s*([0-9_]+)')
    if ($m.Success) { $budgetUs = [int]($m.Groups[1].Value -replace '_', '') }
}
if ($BudgetOverrideUs -gt 0) { $budgetUs = $BudgetOverrideUs; "  NOTE: budget overridden to $budgetUs us (negative control)" }

# T1516: how a WALL-CLOCK budget is scored on a box that is also building and
# running other suites. The sync's wall time includes every millisecond the
# scheduler gave the UI thread's core to somebody else, so one sample per arm
# can blow the frame on contention alone - and did, a different assertion each
# run (17.45 ms one run, green the next). What this script guards against is a
# 991 ms freeze coming back, a 60x regression, not a 5% wobble. So:
#   * the MEDIAN sample must fit the frame - the typical sync is the cost the
#     user pays every gesture, and a real regression moves it, load mostly
#     does not (one preempted sample cannot move a median);
#   * the MAX must fit within $headroom frames - a lone preempted sample is
#     tolerated, anything near the old freeze still fails by a mile.
# Each arm also records the box's CPU load while it ran, so a breach names
# whether the box was busy rather than leaving that to be guessed.
$headroom = 3
function Get-MedianUs($samples, [string]$prop) {
    $v = @($samples | ForEach-Object { $_.$prop } | Sort-Object)
    if ($v.Count -eq 0) { return -1 }
    return $v[[int][math]::Floor(($v.Count - 1) / 2)]
}
function Get-BoxLoad {
    try { [int]((Get-CimInstance Win32_Processor -ErrorAction Stop | Measure-Object -Property LoadPercentage -Average).Average) }
    catch { -1 }
}

$root = Join-Path $env:TEMP "ghoztty-t412-$PID"
$tmp = Join-Path $root 'run'
$appLog = Join-Path $root 'app.err'

# ---------------------------------------------------------------------------
# Sample parsing
# ---------------------------------------------------------------------------
$costRe = [regex]'session-layout sync total_us=(\d+) capture_us=(\d+) write_us=(\d+) push_us=(\d+) panes=(\d+) snapshot_bytes=(\d+) wrote=(\w+) fresh_screens=(\w+)(?: mode=(\w+) deferred_screens=(\d+))?'

# Every cost sample in $appLog from byte $from onward, plus the new end offset.
function Read-Samples([long]$from) {
    if (-not (Test-Path $appLog)) { return @{ Samples = @(); End = $from } }
    $fs = [System.IO.File]::Open($appLog, 'Open', 'Read', 'ReadWrite')
    try {
        $end = $fs.Length
        if ($end -le $from) { return @{ Samples = @(); End = $end } }
        [void]$fs.Seek($from, 'Begin')
        $buf = New-Object byte[] ($end - $from)
        $n = $fs.Read($buf, 0, $buf.Length)
        $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $n)
    } finally { $fs.Dispose() }
    $out = @()
    foreach ($mm in $costRe.Matches($text)) {
        $out += [pscustomobject]@{
            TotalUs   = [int]$mm.Groups[1].Value
            CaptureUs = [int]$mm.Groups[2].Value
            WriteUs   = [int]$mm.Groups[3].Value
            PushUs    = [int]$mm.Groups[4].Value
            Panes     = [int]$mm.Groups[5].Value
            SnapBytes = [int]$mm.Groups[6].Value
            Wrote     = ($mm.Groups[7].Value -eq 'true')
            Fresh     = ($mm.Groups[8].Value -eq 'true')
            # T1311. Absent on a pre-fix build, which is exactly how the G arm
            # tells "the bounded pass fitted the frame" from "there is no
            # bounded pass".
            Mode      = $(if ($mm.Groups[9].Success) { $mm.Groups[9].Value } else { '' })
            Deferred  = $(if ($mm.Groups[10].Success) { [int]$mm.Groups[10].Value } else { -1 })
        }
    }
    return @{ Samples = $out; End = $end }
}

function Get-LogEnd { if (Test-Path $appLog) { (Get-Item $appLog).Length } else { 0 } }

# ---------------------------------------------------------------------------
# Isolation + launch
# ---------------------------------------------------------------------------
[void](Stop-RepoGhoztty -Exe $Exe -ScopeToLineage -SettleMs 700)
New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null

$savedLocalAppData = $env:LOCALAPPDATA
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN
$env:LOCALAPPDATA = $tmp
$env:GHOSTTY_LOCAL_AGENT_BIN = $AgentExe
if ($InlineWrite) { $env:GHOZTTY_LAYOUT_WRITE_INLINE = '1'; "  NOTE: -InlineWrite - the app writes the manifest on the UI thread (pre-T3106 A/B arm)" }
else { Remove-Item env:GHOZTTY_LAYOUT_WRITE_INLINE -ErrorAction SilentlyContinue }

. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 't412cost')
Assert-GhozttyPrivateEndpoint -Exe $Exe

$td = New-TestDesktop -Interactive:$Interactive

function Run-Cli([string[]]$argv, [int]$timeoutSec = 20) {
    $r = Invoke-OnTestDesktop -Exe $Exe -Arguments $argv -TimeoutSec $timeoutSec
    if ($r.TimedOut) { return $null }
    return $r
}

# A pane runs whatever the app was configured with, so every pane in this run -
# the startup one included - is a known PowerShell. That is what lets one flood
# command drive all of them.
$launchArgs = @(
    '--title=t412-cost',
    '--session-persistence=true',
    '--command=powershell -NoProfile'
)

"== A: launch, and the instrumentation is actually reporting"
$app = Start-OnTestDesktop -Exe $Exe -Arguments $launchArgs -StdErr $appLog
$top = [IntPtr]::Zero
$deadline = (Get-Date).AddSeconds(40)
while ((Get-Date) -lt $deadline) {
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($top -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 500
}
Assert 'A1 the GUI came up' ($top -ne [IntPtr]::Zero)
if ($top -eq [IntPtr]::Zero) {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -ScopeToLineage -SettleMs 500)
    $env:LOCALAPPDATA = $savedLocalAppData
    "LAYOUT-CAPTURE-COST: 1 FAILURE(S)"
    exit 1
}
Start-Sleep -Seconds 4

$listed = Run-Cli @('+list', '--json')
Assert 'A2 the app answers +list on the private endpoint' ($null -ne $listed -and $listed.ExitCode -eq 0)

# The startup window has no IPC name, and `+split --target=` only resolves
# NAMES - so the panes are grown in a named second window. That is not a
# workaround for the measurement: `captureSessionLayout` walks every window in
# the app, so the cost a gesture on the startup window pays already includes
# them, and two windows is the more honest shape anyway.
$made = Run-Cli @('+new-window', '--target=t412w')
Assert 'A3 a named window to grow panes in' ($null -ne $made -and $made.ExitCode -eq 0)
Start-Sleep -Seconds 3

# ---------------------------------------------------------------------------
# The flood: an infinite printer, sent through --keys-file so PowerShell 5.1's
# native-command quoting cannot mangle it, and stopped with a real C-c.
# ---------------------------------------------------------------------------
$floodFile = Join-Path $root 'flood.txt'
[System.IO.File]::WriteAllText(
    $floodFile,
    'while ($true) { 1..200 | ForEach-Object { "T412 flood line $_ ' + ('x' * 40) + '" }; Start-Sleep -Milliseconds 10 }')

$script:panes = @()   # IPC names of the splits this run created

function Start-Flood {
    foreach ($p in $script:panes) {
        [void](Run-Cli @('+send-keys', "--target=$p", "--keys-file=$floodFile", 'Enter'))
    }
    Start-Sleep -Seconds 3
    # The control for the whole flooded arm. Since the fix, a flooded capture
    # REUSES the cached screen, so its `snapshot_bytes` no longer prove the
    # panes were busy - and without this, a flood that silently failed to start
    # would make the fix look better than it is by measuring a second idle arm.
    # Read a pane back instead: the words have to be on the screen.
    $r = Run-Cli @('+read', "--name=$($script:panes[0])", '--lines=30')
    return ($null -ne $r -and $r.Output -match 'T412 flood line')
}
function Stop-Flood {
    foreach ($p in $script:panes) { [void](Run-Cli @('+send-keys', "--target=$p", 'C-c')) }
    Start-Sleep -Seconds 2
}

# One measurement arm: $Gestures real drag-resize gestures, alternating the
# delta so the window walks back and forth instead of growing off the screen.
# Each gesture's WM_EXITSIZEMOVE calls syncSessionLayout synchronously.
function Measure-Arm([string]$label, [int]$expectPanes) {
    $mark = Get-LogEnd
    for ($g = 0; $g -lt $Gestures; $g++) {
        $dw = if ($g % 2 -eq 0) { 40 } else { -40 }
        $dh = if ($g % 2 -eq 0) { 30 } else { -30 }
        [void](Invoke-TestDragResize -Window $top -DeltaWidth $dw -DeltaHeight $dh)
        Start-Sleep -Milliseconds 700
    }
    Start-Sleep -Milliseconds 800
    $read = Read-Samples $mark
    $s = @($read.Samples)
    if ($s.Count -eq 0) {
        "    [$label] NO SAMPLES"
        return [pscustomobject]@{ Label = $label; Count = 0; MaxUs = -1; MeanUs = -1; MedianUs = -1; LoadPct = -1; MaxPanes = 0 }
    }
    $max = ($s | Measure-Object -Property TotalUs -Maximum).Maximum
    $mean = [int](($s | Measure-Object -Property TotalUs -Average).Average)
    $median = Get-MedianUs $s 'TotalUs'
    $load = Get-BoxLoad
    $maxCap = ($s | Measure-Object -Property CaptureUs -Maximum).Maximum
    $maxPanes = ($s | Measure-Object -Property Panes -Maximum).Maximum
    $anyFresh = @($s | Where-Object { $_.Fresh }).Count
    # The cheap path's own count. A gesture ALWAYS syncs with `.reuse`, so this
    # is how many of the arm's samples a drag could have produced (T1311: the
    # refresh timer emits its own samples into the same window, so counting
    # fresh ones is not the same question).
    $reuseN = @($s | Where-Object { -not $_.Fresh }).Count
    $maxSnap = ($s | Measure-Object -Property SnapBytes -Maximum).Maximum
    $row = [pscustomobject]@{
        Label    = $label
        Count    = $s.Count
        MaxUs    = $max
        MeanUs   = $mean
        MedianUs = $median
        LoadPct  = $load
        MaxCapUs = $maxCap
        MaxPanes = $maxPanes
        SnapKB   = [int]($maxSnap / 1024)
        Fresh    = $anyFresh
        Reuse    = $reuseN
    }
    $script:rows += $row
    "    [$label] n=$($s.Count) panes=$maxPanes max=$([math]::Round($max/1000,2))ms mean=$([math]::Round($mean/1000,2))ms median=$([math]::Round($median/1000,2))ms box_cpu=$load% capture_max=$([math]::Round($maxCap/1000,2))ms snapshot=$($row.SnapKB)KB fresh=$anyFresh/$($s.Count)"
    return $row
}

# Grow the app's TOTAL pane count to $target: the startup window's one pane,
# plus t412w's root pane, plus one split per call. Splits alternate direction so
# the tree stays roughly square and no pane collapses below a usable size.
function Grow-Panes([int]$target) {
    while (($script:panes.Count + 2) -lt $target) {
        $n = $script:panes.Count + 1
        $name = "t412p$n"
        $dir = if ($n % 2 -eq 0) { 'right' } else { 'down' }
        $r = Run-Cli @('+split', '--target=t412w', "--name=$name", "--direction=$dir")
        if ($null -eq $r -or $r.ExitCode -ne 0) { break }
        $script:panes += $name
        Start-Sleep -Milliseconds 900
    }
    Start-Sleep -Seconds 3
}

try {
    "== B: 2 panes"
    $b1 = Measure-Arm 'n=2 idle' 2
    Assert 'B1 the sync emits a cost sample per gesture (negative control: zero means the instrumentation is not wired)' ($b1.Count -gt 0)
    Assert "B2 the sample counts the live panes (panes=$($b1.MaxPanes))" ($b1.MaxPanes -ge 1)

    "== C: 3 panes"
    Grow-Panes 3
    $c1 = Measure-Arm 'n=3 idle' 3
    $flooded3 = Start-Flood
    Assert 'C1 flood control: the panes are actually printing at n=3' $flooded3
    $c2 = Measure-Arm 'n=3 flooded' 3
    Stop-Flood

    "== D: 8 panes"
    Grow-Panes 8
    $d1 = Measure-Arm 'n=8 idle' 8
    $flooded8 = Start-Flood
    $d2 = Measure-Arm 'n=8 flooded' 8
    Stop-Flood

    Assert "D1 the run actually reached 8 panes (got $($d1.MaxPanes))" ($d1.MaxPanes -ge 8)
    Assert 'D2 the 8-pane arms produced samples' ($d1.Count -gt 0 -and $d2.Count -gt 0)

    # The control for the flooded arm. It cannot be `snapshot_bytes` any more:
    # since the fix a flooded capture REUSES the cached screen, so those bytes
    # say nothing about how busy the panes were. Without this, a flood that
    # silently failed to start would make the fix look better than it is by
    # measuring a second idle arm.
    Assert 'D3 flood control: the panes are actually printing at n=8' $flooded8
    Assert "D4 the captures carry a real screen for every pane ($($d1.SnapKB) KB)" ($d1.SnapKB -gt 0)

    $manifest = Get-GhozttySessionLayoutPath -Root $tmp
    "== H: a banner change, at 8 panes (T3106)"
    # Mac 2a4388ee4 measured 3.6 ms of main thread per banner change at 22 panes
    # and moved the manifest write off it. A banner change is the most frequent
    # layout trigger an agent produces - a status line updated every few
    # seconds - and on Windows each one re-arms the 250 ms debounce, then
    # captures (screens carried forward), serializes, and WRITES: a temp file,
    # FlushFileBuffers, and a publish rename whose retry loop can sleep for
    # seconds on a contended rename. T3106 put that disk half on a writer
    # thread, so what the UI thread pays is `write_us` = serialize + hash +
    # queue. -InlineWrite runs the same arm with the old inline write, which is
    # the "before" number and this section's negative control.
    $hMark = Get-LogEnd
    $bannerTargets = @($script:panes)
    $hN = [math]::Max($Gestures, 8)
    for ($i = 0; $i -lt $hN; $i++) {
        $p = $bannerTargets[$i % $bannerTargets.Count]
        [void](Run-Cli @('+set-banner', "--target=$p", "**T3106** status $i of $hN"))
        # Past the 250 ms debounce, so every change is its own sync.
        Start-Sleep -Milliseconds 700
    }
    # Poll for the last change's sync rather than guessing how long its
    # debounce takes: done once there is a writing sample per change.
    $hSamples = @()
    $hDeadline = (Get-Date).AddSeconds(10)
    do {
        $hSamples = @(@((Read-Samples $hMark).Samples) | Where-Object { $_.Wrote -and -not $_.Fresh })
        if ($hSamples.Count -ge $hN) { break }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $hDeadline)
    $hLoad = Get-BoxLoad
    Assert "H1 every banner change wrote the manifest ($($hSamples.Count) writing samples for $hN changes)" ($hSamples.Count -ge $hN)
    if ($hSamples.Count -gt 0) {
        $hWriteMed = Get-MedianUs $hSamples 'WriteUs'
        $hWriteMax = ($hSamples | Measure-Object -Property WriteUs -Maximum).Maximum
        $hTotalMed = Get-MedianUs $hSamples 'TotalUs'
        $hPanes = ($hSamples | Measure-Object -Property Panes -Maximum).Maximum
        $hMode = if ($InlineWrite) { 'INLINE (pre-T3106)' } else { 'writer thread' }
        "    [banner change, $hMode] n=$($hSamples.Count) panes=$hPanes write_median=$([math]::Round($hWriteMed/1000,3))ms write_max=$([math]::Round($hWriteMax/1000,3))ms total_median=$([math]::Round($hTotalMed/1000,3))ms box_cpu=$hLoad%"
        Assert ("H2 the banner change's total UI-thread sync fits the frame (median {0} ms vs {1} ms)" -f
            [math]::Round($hTotalMed / 1000, 3), [math]::Round($budgetUs / 1000, 2)) ($hTotalMed -le $budgetUs)
        if (-not $InlineWrite) {
            # The claim itself: with the disk half off the UI thread, what is
            # left of `write_us` is serialize + hash + queue, well under 2 ms at
            # 8 panes. The inline write's fsync + rename alone is typically
            # several ms, and its max is unbounded (the rename retry).
            Assert ("H3 the UI thread no longer pays for the disk write (write median {0} ms, max {1} ms; <= 2 ms / 1 frame)" -f
                [math]::Round($hWriteMed / 1000, 3), [math]::Round($hWriteMax / 1000, 3)) ($hWriteMed -le 2000 -and $hWriteMax -le $budgetUs)
        }
    }
    # The writer is latest-wins and asynchronous, so prove the LAST change is
    # what reached disk, not merely that something did. Polled: the write lands
    # on the writer thread a moment after the sample that queued it.
    $hLast = "status $($hN - 1) of $hN"
    $hOnDisk = $false
    $hDeadline = (Get-Date).AddSeconds(10)
    do {
        $hOnDisk = (Test-Path $manifest) -and ((Get-Content $manifest -Raw -ErrorAction SilentlyContinue) -match [regex]::Escape($hLast))
        if ($hOnDisk) { break }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $hDeadline)
    Assert "H4 the newest banner is the one on disk ('$hLast')" $hOnDisk

    "== F: the drag path carries screens forward"
    # T412's fix, stated as a measurement rather than as a claim: every gesture
    # syncs, and every gesture's sync must have taken the cheap path. Counted as
    # "at least one reuse sample per gesture" rather than "zero fresh samples in
    # the window", because the refresh timer emits into the same window and is
    # entitled to re-dump - since T1311 it does so more often, in small bounded
    # passes, and an arm that happened to contain one used to read as a
    # regression it was not. A drag caller that regressed to the 991 ms path
    # would show up here as MISSING reuse samples, which is the actual claim.
    foreach ($r in $script:rows) {
        Assert ("F1 {0}: every gesture's sync carried the screens forward ({1} reuse samples for {2} gestures)" -f
            $r.Label, $r.Reuse, $Gestures) ($r.Reuse -ge $Gestures)
    }

    "== G: the FORCED refresh, with the panes never going quiet (T1311)"
    # The one caller T412 could not make cheap. `layout_refresh.decide` waits
    # for the panes to fall quiet before it re-dumps, which is free - except
    # that the wait has a 30 s ceiling, and a pane that NEVER pauses (a long
    # build, an agent thinking out loud) walks into it every single time. So the
    # user running the one shape this terminal exists for bought a full second
    # of frozen window every half minute, and no arm above could see it: every
    # arm above measures a DRAG, which carries the screens forward.
    #
    # Hold the panes flooded past the ceiling and read the refresh's own
    # samples. A refresh sample is a sync that re-dumped screens
    # (`fresh_screens=true`) with no gesture anywhere near it.
    $manifest = Get-GhozttySessionLayoutPath -Root $tmp
    function Get-PaneOffsets {
        if (-not (Test-Path $manifest)) { return @{} }
        try { $j = Get-Content $manifest -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return @{} }
        # `nodes` is FLAT - a split names its children by index - so every leaf
        # in the tab is simply every node that has one.
        $out = @{}
        foreach ($w in @($j.windows)) {
            foreach ($t in @($w.tabs)) {
                foreach ($n in @($t.nodes)) {
                    if ($null -eq $n.leaf) { continue }
                    if (-not $n.leaf.pane_id) { continue }
                    if ($null -eq $n.leaf.screen_snapshot_offset) { continue }
                    $out[$n.leaf.pane_id] = [int64]$n.leaf.screen_snapshot_offset
                }
            }
        }
        return $out
    }

    $floodedG = Start-Flood
    Assert 'G1 flood control: the panes are actually printing for the forced arm' $floodedG
    # Past the ceiling: the refresh waits up to LAYOUT_REFRESH_MAX_MS (30 s) for
    # quiet that will not come, then forces. Sample from BEFORE the first force
    # so the window is guaranteed to contain one.
    $gMark = Get-LogEnd
    $offsetsBefore = Get-PaneOffsets
    # A pane counts as re-recorded when its offset moved forward, OR when it had
    # no recorded screen at all before the window and has one now (T1516: one
    # red run read "1 of 1 panes advanced" because only one pane had an offset
    # when the window opened - the other seven being recorded for the FIRST
    # time while busy is the same progress, and the old count could not see it).
    function Measure-Advanced($before, $after) {
        $adv = 0
        foreach ($k in $after.Keys) {
            if (-not $before.ContainsKey($k) -or $after[$k] -gt $before[$k]) { $adv++ }
        }
        return [pscustomobject]@{ Advanced = $adv; Checked = $after.Count }
    }
    # Wait for the condition, with a ceiling, rather than a fixed 45 s (T1516).
    # The ceiling forces at 30 s, but only if the panes NEVER go quiet; on a
    # loaded box the flooding PowerShells get starved, a pane pauses, and the
    # refresh legitimately takes its quiet (`mode=fresh`) path instead - which
    # restarts the 30 s. So hold the flood until the forced path has run AND
    # every flooded pane has been re-recorded, minimum 45 s, at most 120 s.
    $gStart = Get-Date
    $gRead = $null
    $offsetsAfter = @{}
    while ($true) {
        Start-Sleep -Seconds 5
        $elapsed = ((Get-Date) - $gStart).TotalSeconds
        if ($elapsed -lt 45) { continue }
        $gRead = Read-Samples $gMark
        $offsetsAfter = Get-PaneOffsets
        $nBounded = @(@($gRead.Samples) | Where-Object { $_.Mode -eq 'bounded' }).Count
        $adv = Measure-Advanced $offsetsBefore $offsetsAfter
        if ($nBounded -gt 0 -and $adv.Advanced -ge $script:panes.Count) { break }
        if ($elapsed -ge 120) { break }
    }
    $gSecs = [int]((Get-Date) - $gStart).TotalSeconds
    $gLoad = Get-BoxLoad
    Stop-Flood

    # The FORCED pass is the `bounded` mode; a `fresh` sample in this window is
    # the quiet path, which is the T412 idle price and not what G measures. The
    # old G4 demanded the window hold bounded samples ONLY, so a starved flood
    # that let the panes pause read as "the bounded pass did not run" (T1516).
    $fresh = @(@($gRead.Samples) | Where-Object { $_.Fresh })
    $forced = @($fresh | Where-Object { $_.Mode -eq 'bounded' })
    $quiet = $fresh.Count - $forced.Count
    Assert "G2 the flooded refresh actually fired (negative control: $($fresh.Count) fresh samples in $gSecs s)" ($fresh.Count -gt 0)
    Assert "G4 the forced refresh ran the bounded pass ($($forced.Count) bounded samples, $quiet quiet-path samples in $gSecs s)" ($forced.Count -gt 0)
    if ($forced.Count -gt 0) {
        $gMax = ($forced | Measure-Object -Property TotalUs -Maximum).Maximum
        $gMean = [int](($forced | Measure-Object -Property TotalUs -Average).Average)
        $gMedian = Get-MedianUs $forced 'TotalUs'
        $gPanes = ($forced | Measure-Object -Property Panes -Maximum).Maximum
        $gDef = ($forced | Measure-Object -Property Deferred -Maximum).Maximum
        "    [forced refresh] n=$($forced.Count) panes=$gPanes max=$([math]::Round($gMax/1000,2))ms mean=$([math]::Round($gMean/1000,2))ms median=$([math]::Round($gMedian/1000,2))ms deferred_max=$gDef box_cpu=$gLoad%"
        # THE ASSERTION THIS SECTION EXISTS FOR. Before the fix this is the
        # ~991 ms capture; after it the pass spends one frame on the panes the
        # round still owes and leaves the rest for the next tick. Scored the
        # T1516 way (median in a frame, max within $headroom frames).
        Assert ("G3 the forced refresh fits the frame budget (median {0} ms vs {1} ms; box cpu {2}%)" -f
            [math]::Round($gMedian / 1000, 2), [math]::Round($budgetUs / 1000, 2), $gLoad) ($gMedian -le $budgetUs)
        Assert ("G3b no forced refresh comes near the old freeze (max {0} ms vs {1} frames = {2} ms; box cpu {3}%)" -f
            [math]::Round($gMax / 1000, 2), $headroom, [math]::Round($headroom * $budgetUs / 1000, 2), $gLoad) ($gMax -le $headroom * $budgetUs)
    }

    # ...and the cost must not have been bought by giving up on the screens.
    # D78 restores what these offsets point at, so a pane held busy for the
    # whole arm still has to be RE-recorded, not merely still present. Only the
    # SPLITS are flooded - the two root panes sit at a prompt, and their offsets
    # standing still is them being idle, not the refresh skipping them.
    $adv = Measure-Advanced $offsetsBefore $offsetsAfter
    Assert ("G5 every busy pane's recorded screen moved forward while it was held busy ({0} of {1} panes advanced, {2} flooded)" -f
        $adv.Advanced, $adv.Checked, $script:panes.Count) ($adv.Checked -gt 0 -and $adv.Advanced -ge $script:panes.Count)

    "== E: the budget"
    # Scored the T1516 way: the median gesture fits the frame, and no gesture
    # comes within $headroom frames of the old freeze.
    foreach ($r in $script:rows) {
        Assert ("E {0}: median sync {1} ms is within the {2} ms frame budget (box cpu {3}%)" -f
            $r.Label, [math]::Round($r.MedianUs / 1000, 2), [math]::Round($budgetUs / 1000, 2), $r.LoadPct) ($r.MedianUs -le $budgetUs)
        Assert ("E {0}: max sync {1} ms is within {2} frames ({3} ms)" -f
            $r.Label, [math]::Round($r.MaxUs / 1000, 2), $headroom, [math]::Round($headroom * $budgetUs / 1000, 2)) ($r.MaxUs -le $headroom * $budgetUs)
    }

    ''
    'measured cost of one session-layout sync:'
    $script:rows | Format-Table Label, Count, MaxPanes, @{n = 'max_ms'; e = { [math]::Round($_.MaxUs / 1000, 2) } },
    @{n = 'mean_ms'; e = { [math]::Round($_.MeanUs / 1000, 2) } },
    @{n = 'median_ms'; e = { [math]::Round($_.MedianUs / 1000, 2) } }, LoadPct,
    @{n = 'capture_max_ms'; e = { [math]::Round($_.MaxCapUs / 1000, 2) } }, SnapKB, Fresh, Reuse | Out-String | Write-Host
    "== I: a quit right after a banner change keeps it (T3106)"
    # The writer flushes before the process may end. The Restart Manager close
    # (WM_QUERYENDSESSION, then WM_ENDSESSION with ENDSESSION_CLOSEAPP) is the
    # harshest quit there is: the app syncs and calls exit() in the same
    # message, inside the 250 ms debounce the banner change just armed. A body
    # still queued to the writer at that moment would die with the process.
    $iText = "quit-flush-$PID"
    [void](Run-Cli @('+set-banner', "--target=$($script:panes[0])", "**T3106** $iText"))
    $iWins = @(Get-TestWindows -ProcessId $app.Pid -Class 'GhozttyWindow' | ForEach-Object { [IntPtr]$_.Hwnd })
    $iProc = Get-Process -Id $app.Pid -ErrorAction SilentlyContinue
    if ($iWins.Count -gt 0) {
        [void](Invoke-TestMessage -Window $iWins[0] -Message ([uint32]0x0011) -WParam ([IntPtr]::Zero) -LParam ([IntPtr]1))
        [void](Invoke-TestMessage -Window $iWins[0] -Message ([uint32]0x0016) -WParam ([IntPtr]1) -LParam ([IntPtr]1))
    }
    $iExited = $false
    if ($iProc) { $iExited = $iProc.WaitForExit(20000) }
    Assert "I1 the app ended on the Restart Manager close ($($iWins.Count) window(s))" $iExited
    $iOnDisk = (Test-Path $manifest) -and ((Get-Content $manifest -Raw) -match [regex]::Escape($iText))
    Assert "I2 the banner set just before the quit is in the manifest it left behind" $iOnDisk

    Complete-TestBody  # T1039/T1511: the last statement of the body, so an unwind cannot reach it
} finally {
    Remove-TestDesktop
    [void](Stop-RepoGhoztty -Exe $Exe -ScopeToLineage -SettleMs 700)
    $env:LOCALAPPDATA = $savedLocalAppData
    Remove-Item env:GHOZTTY_LAYOUT_WRITE_INLINE -ErrorAction SilentlyContinue
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    else { Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue }
    Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has anybody measured the sync cost against the code as it now stands?"
# Red leaves the stamp alone - red stays due.
if ($script:failures -eq 0 -and $BudgetOverrideUs -eq 0 -and -not $InlineWrite) {
    $repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard layout-capture-cost -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Label 'LAYOUT-CAPTURE-COST'
