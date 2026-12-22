# @timing-sensitive
# T2473 acceptance: closing a window gives back everything the window held.
#
# WHY. Mac 1bc34a8d7 found every closed window kept its panes alive through a
# retain cycle - about 100 MB a window, unbounded, for six releases - and wrote
# the invariant down (docs/reference/memory.md on main, "A closed window frees
# every pane in it": renderer + IO threads, GPU render targets, the child
# process / agent session, and for a viewer its browser process). Windows has
# no ARC to get wrong in that way, but nothing here had ever MEASURED the
# invariant either, and a per-window leak is invisible to every other
# harness: they each open a window or two and quit.
#
# HOW. One app, one anchor window that stays open for the whole run (so the
# app is never at zero windows and nothing is measured across a quit). Each
# CYCLE opens a second window, splits it, adds a markdown viewer pane, lets it
# render, and closes the whole window with `+close`. Two warm-up cycles pay
# the one-time costs (font atlases, the WebView2 environment, shader
# compilation, allocator arenas), then a BASELINE is sampled, then -Cycles
# more, then the END sample. What is asserted is the per-cycle growth,
# (end - baseline) / cycles, against a budget that is a small fraction of what
# one open window actually costs - which this script also measures (the PEAK
# sample, taken with the cycle's window open), so a reader can see both the
# size of a window and how much of it a close left behind.
#
# What is sampled, per process:
#   * the app: private bytes, handle count, GDI and USER objects, threads,
#     GPU dedicated + shared memory (the "GPU Process Memory" counter set);
#   * every DESCENDANT of the app (pane shells, conhost/OpenConsole, the
#     WebView2 browser and its renderers): their count and their private
#     bytes, since a pane whose shell or viewer process outlived its window
#     leaks there and not in the app.
#
# Session persistence is OFF: an agent-backed pane's close is the agent's
# business (T2489 covers the agent side), and with it off the shell is the
# app's own child, so a retained ConPTY shows up as a descendant here.
#
# WHAT IT FOUND (2026-10-29, HEAD 9a289d01a): red on A1/A3 - every closed
# window keeps 4 GDI objects and ~4-8 MB, the desk's DC+DIB pairs that
# `Window.onDestroy` never frees (T2498) - and on A8 - a closed terminal pane
# keeps a window-sized GPU buffer, ~3 MB a window at the default size (T2499).
# The guard is acked to T2498 until both close.
#
# The run also prints the app's kernel handles BY TYPE, baseline -> end
# (T2500): that census named `Thread +2, Process +2` a window - every terminal
# pane's CreateProcessW pair left open - where the bare count said only "4".
#
# Section C (T2607) closes a split four times inside one living window and
# asserts the app still answers: the second close used to crash the debug
# build on a freed pane the sidebar's desk card still named.
#
# WARM-UP IS ADAPTIVE (T2782): after the -Warmup fixed cycles it keeps
# cycling until two in a row each grow private bytes and GPU memory by <= the
# 1 MB budget (cap -MaxWarmup, 0 = fixed warm-up only). A census named the fill
# it waits out: the GPU driver's write-combined upload pool (+12 MB, the
# GpuShMB climb) and ~6 MB of non-heap driver arena, grown in steps over the
# first ~5 windows and flat for 20-30 cycles after; the NT heaps do not move.
#
# -NegativeControl leaves every measured window OPEN instead of closing it.
# The budget asserts MUST go red: it is the proof that this meter can see a
# retained window at all.
#
# THE VERDICT IS A MEDIAN (T2518): a settled sample follows every measured
# cycle, and A1/A8 assert the median of the per-cycle deltas against the 1 MB
# budget, with the old (end - baseline) / cycles mean held to a 3 MB ceiling
# (A1b/A8b). The mean alone straddled its budget for a month - 0.97-1.53 MB a
# window under a parallel sweep, 0.11 alone - because a driver-fill step or a
# heap trim inside ten cycles is a tenth of its size on every window.
#
# TWENTY MEASURED CYCLES, NOT TEN (T4514): the debug build's heap is a
# sawtooth - it grows ~+4 MB in steps and trims -4 to -10 MB about every
# eight windows. Ten cycles cover about one tooth, so where the run starts
# on it decides the median: on one 30-cycle run at 65930ef8b7 (median 0.50,
# mean 0.71), 6 of its 21 ten-cycle windows read over the 1 MB budget (up to
# 2.00) and none of its 11 twenty-cycle windows did (0.20-0.50). Reds of
# 1.45, 1.40 and 1.05 at 10 cycles on 2026-12-20/21 were that, not a leak.
#
# -Report also lists each cycle's open-window PEAK sample in the table.
#
# -Shape narrows what a cycle builds, for bisecting a red run: `single` (one
# terminal), `split` (two terminals), `viewer` (a terminal and a viewer);
# `full`, the default and the verdict, is both splits. -AppArgs appends app
# flags (e.g. `--undo-timeout=0`), and -Resize resizes each cycle's window
# before closing it, and -CloseSplitFirst closes the terminal split on its
# own (and waits out its undo) before the window, for the same purpose.
#
# Only touches ghoztty processes running from this repo's zig-out*.
#   powershell -NoProfile -File test\win32\window-close-memory.ps1
param([string]$ExePath, [ValidateSet('full', 'single', 'split', 'viewer')][string]$Shape = 'full', [int]$Cycles = 20, [int]$Warmup = 2, [int]$MaxWarmup = 10, [string[]]$AppArgs = @(), [switch]$Resize, [switch]$CloseSplitFirst, [switch]$NegativeControl, [switch]$Interactive, [switch]$Report, [switch]$HeapCensus, [string[]]$HeapCensusCommands = @(), [switch]$HeapCensusRegions, [switch]$ReleaseSandbox)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }

$env:GHOZTTY_PIPE_SUFFIX = "-winclosemem$PID"
# -ReleaseSandbox (T2644): measure a RELEASE build (-ExePath), which allocates
# through the C heap rather than the debug build's DebugAllocator - whose
# never-reused slots and whole-64KiB-page retention grow with churn on their
# own. All three isolating knobs, so it never reaches the user's agent/state.
# cdb is resolved first: the Store debugger lives under the REAL LOCALAPPDATA,
# which the sandbox below moves.
$script:cdbPath = $null
if ($HeapCensus) {
    . (Join-Path $repo 'scripts\lib\CrashCatch.ps1')
    $script:cdbPath = Get-CdbPath
}
if ($ReleaseSandbox) {
    . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
    Set-GhozttyTestIsolation -Tag 'winclosemem' -ReleaseSandbox
}
$errlog = Join-Path $env:TEMP "ghoztty-window-close-memory-$PID.log"
$tmp = Join-Path $env:TEMP "ghoztty-t2473-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')

# T1511: arms the run, so an unwound body neither prints a pass nor stamps.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# Get-Sample / Get-Descendants / Get-GpuBytes / Wait-Settled (T2494 moved them
# to a lib so the pane meter measures exactly what this one does).
. (Join-Path $PSScriptRoot 'lib\ProcessMemory.ps1')
. (Join-Path $PSScriptRoot 'lib\MemoryVerdictShape.ps1')  # T2673: which runs may stamp

# Hidden windows count: with `undo-timeout` (5s by default) a closed window is
# PARKED - hidden, every pane intact - until the undo expires, and only then
# torn down. A visible-only count reads a parked window as gone and samples
# memory the close has not been given the chance to free yet.
function Get-TopCount([int]$ProcessId) {
    return @(Get-TestWindows -ProcessId $ProcessId -Class 'GhozttyWindow' -AllowHidden).Count
}

function Wait-TopCount([int]$ProcessId, [int]$Want, [int]$TimeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        if ((Get-TopCount $ProcessId) -eq $Want) { return $true }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}

# A viewer is "up" once a GhozttyViewer child of non-zero size exists under
# the named top window - the WebView2 controller is created for it by then.
function Wait-Viewer([int]$ProcessId, [int]$TimeoutSec = 20) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        foreach ($w in @(Get-TestWindows -ProcessId $ProcessId -Class 'GhozttyWindow')) {
            foreach ($h in @(Get-TestChildWindows -Window ([IntPtr][int64]$w.Hwnd) -Class 'GhozttyViewer')) {
                if ($h.Width -gt 0 -and $h.Height -gt 0) { return $true }
            }
        }
        Start-Sleep -Milliseconds 250
    } while ((Get-Date) -lt $deadline)
    return $false
}

# -HeapCensus (T2644): a non-invasive cdb attach at the baseline and the end
# sample, printing where the app's committed memory lives (`!address -summary`:
# heap vs. VirtualAlloc vs. stack vs. image) and every NT heap's commit
# (`!heap -s`), so a private-bytes drift is attributed to a heap rather than
# guessed at. -HeapCensusCommands appends cdb commands (e.g. `!heap -stat -h 0`).
function Invoke-HeapCensus([int]$ProcessId, [string]$Label) {
    $cdb = $script:cdbPath
    if (-not $cdb) { Write-Host "HEAP CENSUS $Label skipped: no cdb on this box"; return }
    $out = Join-Path $env:TEMP "ghoztty-heapcensus-$PID-$Label.txt"
    # Plain srv*<url>: the Store cdb runs in an app container, and a cache
    # path of our choosing reads back as "not a valid store".
    $sym = 'srv*https://msdl.microsoft.com/download/symbols'
    # -HeapCensusRegions: every private committed region, each followed by its
    # first qwords - the only way to tell an owner by content afterwards.
    $extra = @($HeapCensusCommands)
    if ($HeapCensusRegions) { $extra += '!address -f:MEM_PRIVATE,MEM_COMMIT -c:".echo REGION %1 %3; dq %1 L6"' }
    # A command FILE (-cf), not -c: PS 5.1 mangles embedded quotes on a native argv.
    $cf = Join-Path $env:TEMP "ghoztty-heapcensus-$PID-$Label.cdb"
    (@('!address -summary', '!heap -s') + $extra + @('q')) | Set-Content -Path $cf -Encoding ascii
    & $cdb -pv -p $ProcessId -y $sym -cf $cf 2>&1 | ForEach-Object { "$_" } | Out-File -FilePath $out -Encoding utf8
    Write-Host "HEAP CENSUS $Label -> $out"
}

function Invoke-Verb([string[]]$VerbArgs) {
    $out = @(& $exe @VerbArgs 2>&1 | ForEach-Object { "$_" }) -join "`n"
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = $out.Trim() }
}

$doc = Join-Path $tmp 'doc.md'
$body = (1..40 | ForEach-Object { "## Section $_`n`nSome text under section $_, with a [link](https://example.invalid/$_).`n" }) -join "`n"
Set-Content -Path $doc -Value "# Memory probe`n`n$body" -Encoding utf8

# One cycle: a window with a terminal, a terminal split and a viewer split.
# Returns the PEAK sample (taken while the window is open) when asked.
function Invoke-Cycle([int]$ProcessId, [string]$Name, [bool]$Close, [bool]$SamplePeak) {
    $r = Invoke-Verb @('+new-window', "--target=$Name", "--name=${Name}a")
    if (-not (Wait-TopCount $ProcessId 2 -TimeoutSec 20) -and $Close) {
        throw "cycle ${Name}: the window did not open ($($r.Text))"
    }
    if ($Shape -eq 'full' -or $Shape -eq 'split') {
        $r = Invoke-Verb @('+split', "--target=${Name}a", "--name=${Name}b", '--direction=right')
        if ($r.Code -ne 0) { throw "cycle ${Name}: +split failed: $($r.Text)" }
    }
    if ($Shape -eq 'full' -or $Shape -eq 'viewer') {
        $r = Invoke-Verb @('+split', "--target=${Name}a", "--name=${Name}c", '--direction=down', "--view=$doc")
        if ($r.Code -ne 0) { throw "cycle ${Name}: +split --view failed: $($r.Text)" }
        if (-not (Wait-Viewer $ProcessId)) { throw "cycle ${Name}: the viewer pane never appeared" }
    }
    # Let both terminals start their shells and the viewer render its page, so
    # the window being closed is a window that was fully built.
    Start-Sleep -Milliseconds 2500
    if ($Resize) {
        foreach ($w in @(Get-TestWindows -ProcessId $ProcessId -Class 'GhozttyWindow')) {
            if ([int64]$w.Hwnd -eq [int64]$script:anchor) { continue }
            [void](Set-TestWindowPos -Window ([IntPtr][int64]$w.Hwnd) -X 80 -Y 80 -Width 700 -Height 500)
        }
        Start-Sleep -Milliseconds 1000
    }
    $peak = $null
    if ($SamplePeak) { $peak = Get-Sample $ProcessId "peak $Name" }
    if ($Close -and $CloseSplitFirst -and ($Shape -eq 'full' -or $Shape -eq 'split')) {
        [void](Invoke-Verb @('+close', "--target=${Name}b"))
        Start-Sleep -Milliseconds 7000
    }
    if ($Close) {
        $r = Invoke-Verb @('+close', "--target=$Name")
        if (-not (Wait-TopCount $ProcessId 1 -TimeoutSec 20)) { throw "cycle ${Name}: the window did not close ($($r.Text))" }
    }
    return $peak
}

[void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$app = $null
$samples = New-Object System.Collections.ArrayList

try {
    $launchArgs = @('--config-default-files=false', '--session-persistence=false', '--confirm-close-surface=false') + $AppArgs
    $app = Start-OnTestDesktop -Exe $exe -StdErr $errlog -Arguments $launchArgs
    $appPid = $app.Pid
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'GUI is NOT enumerable on the interactive desktop'
    $anchor = Wait-TestWindow -ProcessId $appPid -Class 'GhozttyWindow' -TimeoutMs 20000
    $script:anchor = $anchor
    Assert ($anchor -ne [IntPtr]::Zero) 'the anchor window appeared'
    if ($anchor -eq [IntPtr]::Zero) { throw 'no anchor window' }
    [void](Set-TestWindowPos -Window ([IntPtr]$anchor) -X 40 -Y 40 -Width 1000 -Height 700)
    Start-Sleep -Seconds 2

    $gpuReadable = $null -ne (Get-GpuBytes $appPid)
    Write-Host "GPU process-memory counters readable: $gpuReadable"

    # ---- warm-up: pay every one-time cost before the baseline ------------
    for ($i = 1; $i -le $Warmup; $i++) {
        [void](Invoke-Cycle $appPid "wcmw$i" $true $false)
    }
    # T2782: the GPU driver grows its write-combined upload pool (GPU shared
    # memory) and a few MB of private arena in steps over the first ~5 windows
    # after the fixed warm-ups, then stops - ~15 MB of bounded fill that a
    # fixed 2 warm-ups put inside the measured slope. So keep warming until
    # TWO consecutive cycles each grow private bytes AND GPU memory by no more
    # than the per-window budget. A real leak grows every cycle, never settles,
    # runs to -MaxWarmup and is then measured exactly as before.
    $prevS = Wait-Settled $appPid 'warm'
    $quiet = 0
    $extra = 0
    while ($quiet -lt 2 -and $extra -lt $MaxWarmup) {
        $extra++
        [void](Invoke-Cycle $appPid "wcmx$extra" $true $false)
        $s = Wait-Settled $appPid 'warm'
        $dPriv = $s.PrivMB - $prevS.PrivMB
        $dGpu = ($s.GpuDedMB + $s.GpuShMB) - ($prevS.GpuDedMB + $prevS.GpuShMB)
        if ($dPriv -le 1.0 -and $dGpu -le 1.0) { $quiet++ } else { $quiet = 0 }
        $prevS = $s
    }
    $settledNote = if ($MaxWarmup -le 0) { 'adaptive warm-up off' } elseif ($quiet -ge 2) { 'settled' } else { "NEVER settled (cap $MaxWarmup) - measuring anyway" }
    Write-Host "warm-up: $Warmup fixed + $extra adaptive cycles, $settledNote"
    $base = Wait-Settled $appPid 'baseline'
    [void]$samples.Add($base)
    $baseTypes = Get-HandleTypes $appPid
    if ($HeapCensus) { Invoke-HeapCensus $appPid 'baseline' }

    # ---- measured cycles ---------------------------------------------------
    # T2518: a settled sample after EVERY cycle - the verdict is the median
    # per-cycle delta over them (Get-LeakRate), which a driver-fill step or a
    # heap trim cannot move the way it moved (end - baseline) / cycles.
    $peak = $null
    $settled = New-Object System.Collections.ArrayList
    [void]$settled.Add($base)
    for ($i = 1; $i -le $Cycles; $i++) {
        $close = -not $NegativeControl
        $pk = Invoke-Cycle $appPid "wcm$i" $close ($i -eq 1)
        if ($pk) { $peak = $pk; if ($Report) { [void]$samples.Add($pk) } }
        $s = Wait-Settled $appPid $(if ($i -eq $Cycles) { 'end' } else { "after $i" })
        [void]$settled.Add($s)
        [void]$samples.Add($s)
    }
    $end = $settled[$settled.Count - 1]
    $endTypes = Get-HandleTypes $appPid
    if ($HeapCensus) { Invoke-HeapCensus $appPid 'end' }

    Write-Host ''
    $samples | Format-Table Label, PrivMB, Handles, Gdi, User, Threads, GpuDedMB, GpuShMB, Procs, ProcMB -AutoSize | Out-String -Width 200 | Write-Host
    Write-Host "baseline descendants: $($base.ProcNames)"
    Write-Host "end      descendants: $($end.ProcNames)"
    # T2500: a handle-count drift names its kind, not just its size.
    Write-Host "handle types baseline -> end: $(Format-HandleDelta $baseTypes $endTypes)"
    Write-Host ''

    # ---- what one open window costs (context for the budgets) ------------
    $winPriv = $peak.PrivMB - $base.PrivMB
    $winHandles = $peak.Handles - $base.Handles
    $winProcs = $peak.Procs - $base.Procs
    Write-Host ("one open window costs: +{0} MB private, +{1} handles, +{2} GDI, +{3} USER, +{4} threads, +{5} processes ({6} MB)" -f `
        $winPriv, $winHandles, ($peak.Gdi - $base.Gdi), ($peak.User - $base.User), ($peak.Threads - $base.Threads), $winProcs, ($peak.ProcMB - $base.ProcMB))
    if ($gpuReadable) {
        Write-Host ("                       +{0} MB GPU dedicated, +{1} MB GPU shared" -f ($peak.GpuDedMB - $base.GpuDedMB), ($peak.GpuShMB - $base.GpuShMB))
    }

    # ---- the verdict: per-cycle growth against a budget ------------------
    $n = [double]$Cycles
    $privRate = Get-LeakRate $settled 'PrivMB'
    $perPriv = $privRate.Mean
    $perHandles = ($end.Handles - $base.Handles) / $n
    $perGdi = ($end.Gdi - $base.Gdi) / $n
    $perUser = ($end.User - $base.User) / $n
    $perThreads = ($end.Threads - $base.Threads) / $n
    $perProcMB = ($end.ProcMB - $base.ProcMB) / $n
    Write-Host ("per closed window left behind: {0:N2} MB private, {1:N1} handles, {2:N1} GDI, {3:N1} USER, {4:N1} threads, {5} processes, {6:N2} MB in descendants" -f `
        $perPriv, $perHandles, $perGdi, $perUser, $perThreads, ($end.Procs - $base.Procs), $perProcMB)
    Write-Host ("private bytes per cycle (MB): {0}  median {1:N2}, mean {2:N2}" -f (($privRate.Deltas | ForEach-Object { '{0:N1}' -f $_ }) -join ' '), $privRate.Median, $privRate.Mean)
    Write-Host ''

    # Budgets. A window here costs tens of MB and hundreds of handles; what a
    # close may leave behind is allocator slack, never a pane. 1 MB of private
    # bytes a window over ten cycles is 10 MB of drift - a leaked pane is many
    # times that on its own. T2518: the budget holds the MEDIAN per-cycle
    # growth (a leak grows every cycle; the driver's bounded fill and a heap
    # trim arrive as a few steps), and A1b holds the endpoint mean to a gross
    # ceiling, for a leak that lands on only some cycles.
    Assert ($privRate.Median -le 1.0) ("A1 private bytes per closed window <= 1 MB, median per cycle (left {0:N2} MB a window; mean {1:N2})" -f $privRate.Median, $privRate.Mean)
    Assert ($privRate.Mean -le 3.0) ("A1b private bytes per closed window <= 3 MB, endpoint mean - no leak that skips cycles (left {0:N2} MB a window)" -f $privRate.Mean)
    Assert ($perHandles -le 5) ("A2 kernel handles per closed window <= 5 (left {0:N1})" -f $perHandles)
    Assert ($perGdi -le 1) ("A3 GDI objects per closed window <= 1 (left {0:N1})" -f $perGdi)
    Assert ($perUser -le 1) ("A4 USER objects per closed window <= 1 (left {0:N1})" -f $perUser)
    Assert ($perThreads -le 0.5) ("A5 threads per closed window <= 0.5 - every renderer/IO thread joined (left {0:N1})" -f $perThreads)
    Assert ($end.Procs -le $base.Procs) "A6 no child process outlives its window (descendants $($base.Procs) -> $($end.Procs))"
    Assert ($perProcMB -le 1.0) ("A7 descendant private bytes per closed window <= 1 MB (left {0:N2} MB)" -f $perProcMB)
    if ($gpuReadable) {
        $gpuRate = Get-LeakRate $settled { param($x) $x.GpuDedMB + $x.GpuShMB }
        Assert ($gpuRate.Median -le 1.0) ("A8 GPU memory per closed window <= 1 MB, median per cycle - every swap chain released (left {0:N2} MB; mean {1:N2})" -f $gpuRate.Median, $gpuRate.Mean)
        Assert ($gpuRate.Mean -le 3.0) ("A8b GPU memory per closed window <= 3 MB, endpoint mean (left {0:N2} MB)" -f $gpuRate.Mean)
    } else {
        $script:skipped++
        Write-Host 'SKIP  A8 GPU memory: the GPU Process Memory counters are not readable on this box'
    }

    # ---- C: close a split again and again inside one living window (T2607) --
    # The close's own layout pass painted the sidebar's desk card from a roster
    # that still named the pane just freed; the second close in a window read
    # it and the debug build died in PaneSidebar.rawLayout.
    if (-not $NegativeControl) {
        $r = Invoke-Verb @('+new-window', '--target=wcmsc', '--name=wcmsca')
        $opened = Wait-TopCount $appPid 2 -TimeoutSec 20
        Assert $opened "C1 the split-close window opened ($($r.Text))"
        $answered = 0
        if ($opened) {
            for ($i = 1; $i -le 4; $i++) {
                [void](Invoke-Verb @('+split', '--target=wcmsca', "--name=wcmscb$i", '--direction=right'))
                Start-Sleep -Milliseconds 1500
                [void](Invoke-Verb @('+close', "--target=wcmscb$i"))
                Start-Sleep -Milliseconds 800
                if ((Invoke-Verb @('+list')).Code -eq 0) { $answered++ } else { break }
            }
            [void](Invoke-Verb @('+close', '--target=wcmsc'))
        }
        Assert ($answered -eq 4) "C2 the app answered +list after each of 4 split closes in one window (answered $answered)"
        $crashed = (Test-Path $errlog) -and (Select-String -Path $errlog -Pattern 'Segmentation fault|panic' -Quiet)
        Assert (-not $crashed) 'C3 no segfault or panic in the app log'
    }

    $alive = Get-Process -Id $appPid -ErrorAction SilentlyContinue
    Assert ($null -ne $alive) 'B1 the app survived every open/close cycle'
    Assert (-not (Test-TestDesktopLeak -ProcessId $appPid)) 'B2 GUI never became visible on the interactive desktop'
}
catch {
    # T1511: the foreground-leak check below is part of this run too, so this
    # try cannot END in `Complete-TestBody`. It SCORES its own throw instead.
    Assert $false "the run threw and did not finish its sections: $($_.Exception.Message)"
}
finally {
    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)
    Remove-TestDesktop
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$fgSeen = @(Stop-TestForegroundWatch)
$leaked = @(Get-TestLaunchedPids | Where-Object { $fgSeen -contains $_ })
Assert ($leaked.Count -eq 0) "no test-desktop app ever became foreground on the interactive desktop (saw $($leaked -join ','))"

Complete-TestBody  # T1039/T1511: before the stamp, which is a child process reading this run's state

# A green run stamps the covered files (T783). Only the verdict shape stamps:
# a bisect run (-Shape, -Resize, -CloseSplitFirst, -AppArgs), a short one, or
# a diagnostic one answers a narrower question than the guard asks. T2673: on
# 2026-11-03 two `-ReleaseSandbox -Report` runs against a ReleaseFast -ExePath
# stamped this guard green - and cleared its ack - while the default debug
# verdict at the same code was red (A1 1.53 MB, A8 1.20 MB). So the release
# sandbox, a foreign exe, a changed warm-up, -Report and every census switch
# are diagnostic too, and say so instead of stamping silently.
$diag = @(Get-WindowCloseMemoryDiagnosticReason -Repo $repo -ExePath $ExePath -Shape $Shape -Cycles $Cycles `
        -Warmup $Warmup -MaxWarmup $MaxWarmup -AppArgs $AppArgs -Resize:$Resize -CloseSplitFirst:$CloseSplitFirst `
        -Report:$Report -HeapCensus:$HeapCensus -HeapCensusCommands $HeapCensusCommands `
        -HeapCensusRegions:$HeapCensusRegions -ReleaseSandbox:$ReleaseSandbox -NegativeControl:$NegativeControl)
if ($script:fail -eq 0 -and $diag.Count -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard window-close-memory -Repo $repo 2>&1 | ForEach-Object { "  $_" }
} elseif ($diag.Count -gt 0) {
    Write-Host "  NOT STAMPED (diagnostic run: $($diag -join ', '))"
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'WINDOW-CLOSE-MEMORY'
