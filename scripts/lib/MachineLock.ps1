# MachineLock.ps1 - the box-wide locks two loop lanes take turns on (T1982).
#
# Two loop lanes (T1937) share one box. Almost everything they do can overlap:
# each has its own worktree, zig-out and test endpoints. Two things cannot:
#
#   timing  Global\GhozttyTimingTest - a script that declares
#           `# @timing-sensitive` measures a wall-clock or CPU budget (resize
#           flicker, drag perf, ingest lag, soak). The other lane's compile
#           makes that measurement read wrong, so a timing script holds this
#           for its whole run. test\win32\lib\CleanSlate.ps1 takes it for any
#           script carrying the marker, so the marker IS the opt-in: a script
#           without it never waits.
#   floor   Global\GhozttyHarnessFloor - `floor-lane.ps1 -Lane harness` is
#           fifteen-plus minutes of source scanning; two at once halve both.
#   testrun Global\GhozttyTestRun-<worktree> - PER WORKTREE, not box-wide
#           (T1658). `acceptance-parallel.ps1`, `floor-lane.ps1` and a direct
#           `harness-floor.ps1` (T2151) hold it for their whole run, and
#           CleanSlate.ps1 warns a hand-run script that starts beside it, so a batch a previous turn backgrounded and then
#           reset away from is still visible: the next turn's run WAITS for it
#           instead of overlapping it (go.md step 3 forbids the overlap, and on
#           2026-09-18 and 2026-11-04 it scored green scripts red), and the
#           loop's claim names it (`TEST RUN IN FLIGHT`, Get-TestRunInFlight).
#           A run started INSIDE the holder's run (a harness that drives
#           floor-lane or acceptance-parallel itself, a parallel floor's
#           children) is nested: the holder exports GHOZTTY_TESTRUN_OWNER=<pid>
#           and a child that inherits a live owner does not take the lock, so
#           nesting never deadlocks.
#
# Waiting is BOUNDED and PRINTED, never silent: the first line names who holds
# the lock (from a holder file written beside it), a line every -PollSeconds
# says it is still waiting, and the end says how long it took. A wait that runs
# out returns Acquired=$false and the caller decides - a timing script reports
# ASSERTED NOTHING (a measurement under the other lane's load is not evidence),
# the floor runs anyway and says so.
#
# A process that dies holding a lock abandons the mutex; the next waiter gets
# AbandonedMutexException, which is ownership, so a crash never wedges a lane.
# The mutex is thread-affine and held until Exit-MachineLock or process exit.
#
# Test seams: GHOZTTY_MACHINE_LOCK_SCOPE suffixes every mutex name and
# GHOZTTY_MACHINE_LOCK_DIR moves the holder files, so the acceptance harness
# (test\win32\machine-lock.ps1) never contends with a real lane.

$script:MachineLockKinds = @{
    timing = @{ Base = 'GhozttyTimingTest'; Label = 'TIMING LOCK'; WaitMinutes = 20 }
    floor  = @{ Base = 'GhozttyHarnessFloor'; Label = 'FLOOR LOCK'; WaitMinutes = 45 }
    # A full due sweep runs 20-40 minutes, so the wait covers one.
    testrun = @{ Base = 'GhozttyTestRun'; Label = 'TEST RUN LOCK'; WaitMinutes = 60; PerWorktree = $true }
    # T3915: scripts\linux\wsl-run.ps1 -Repo clone resets ONE checkout inside
    # the distro ($HOME/ghoztty-l), whichever worktree calls it, so this is
    # box-wide. wsl-run never waits on it (WaitMinutes 0): a second run is
    # refused with the holder named, because on 2026-11-28 four stacked runs
    # from reset turns wedged the WSL service.
    wslclone = @{ Base = 'GhozttyWslClone'; Label = 'WSL CLONE LOCK'; WaitMinutes = 0 }
}

# The worktree a per-worktree lock is keyed on, as a mutex-name-safe token.
# -Repo when given (a script run with -Repo grades THAT checkout), else the
# worktree this library lives in.
function Get-MachineLockRepoKey {
    param([string]$Repo)
    if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }
    try { $Repo = [IO.Path]::GetFullPath($Repo) } catch { }
    return (($Repo.TrimEnd('\', '/').ToLowerInvariant() -replace '[^a-z0-9]+', '_').Trim('_'))
}

function Get-MachineLockName {
    param([ValidateSet('timing', 'floor', 'testrun', 'wslclone')][string]$Kind, [string]$Repo)
    $name = 'Global\' + $script:MachineLockKinds[$Kind].Base
    if ($script:MachineLockKinds[$Kind].PerWorktree) { $name += '-' + (Get-MachineLockRepoKey -Repo $Repo) }
    $scope = [string]$env:GHOZTTY_MACHINE_LOCK_SCOPE
    if ($scope) { $name += '-' + ($scope -replace '[^A-Za-z0-9_-]', '_') }
    return $name
}

function Get-MachineLockHolderPath {
    param([ValidateSet('timing', 'floor', 'testrun', 'wslclone')][string]$Kind, [string]$Repo)
    $dir = [string]$env:GHOZTTY_MACHINE_LOCK_DIR
    if (-not $dir) { $dir = Join-Path $env:LOCALAPPDATA 'ghoztty\machine-locks' }
    $leaf = (Get-MachineLockName -Kind $Kind -Repo $Repo) -replace '^Global\\', ''
    return (Join-Path $dir ($leaf + '.json'))
}

# Which lane is asking: GHOZTTY_LOOP_LANE when set (LoopLedger.ps1's rule),
# else the worktree the caller runs from.
function Get-MachineLockLane {
    if ($env:GHOZTTY_LOOP_LANE) { return [string]$env:GHOZTTY_LOOP_LANE }
    return (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
}

function Read-MachineLockHolder {
    param([string]$Kind, [string]$Repo)
    $p = Get-MachineLockHolderPath -Kind $Kind -Repo $Repo
    try {
        if (Test-Path -LiteralPath $p) { return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json) }
    } catch { }
    return $null
}

function Format-MachineLockHolder {
    param($Holder)
    if ($null -eq $Holder) { return 'an unnamed holder (no holder file)' }
    # A holder that exits without Exit-MachineLock (the usual case: a timing
    # script holds the lock until its process ends) leaves its file behind.
    # The next holder overwrites it; until then, say it is stale.
    $gone = $null -eq (Get-Process -Id ([int]$Holder.pid) -ErrorAction SilentlyContinue)
    $tail = if ($gone) { '; that pid is gone, so the file is stale' } else { '' }
    $detail = if ($Holder.PSObject.Properties['detail'] -and $Holder.detail) { ", $($Holder.detail)" } else { '' }
    return ("{0} (lane {1}, pid {2}, since {3}{4}{5})" -f $Holder.label, $Holder.lane, $Holder.pid, $Holder.at, $detail, $tail)
}

# T1658: is this process running inside another process's test run? True when
# GHOZTTY_TESTRUN_OWNER names a live process other than this one - the holder
# exports it, so only its descendants inherit it.
function Test-TestRunNested {
    $owner = [string]$env:GHOZTTY_TESTRUN_OWNER
    if ($owner -notmatch '^\d+$' -or [int]$owner -eq $PID) { return $false }
    return ($null -ne (Get-Process -Id ([int]$owner) -ErrorAction SilentlyContinue))
}

function Enter-MachineLock {
    <#
    .SYNOPSIS
        Take a box-wide (or, for testrun, per-worktree) lock, waiting at most
        -WaitMinutes and saying so.
        Returns @{ Acquired; WaitedSeconds; Holder; Kind; Mutex; Reentrant; Nested; Repo }.
        -Detail is written to the holder file (a log dir) so a waiter, and the
        loop's claim, can say where the holder's results will land.
    #>
    param(
        [ValidateSet('timing', 'floor', 'testrun', 'wslclone')][string]$Kind,
        [string]$Label,
        [double]$WaitMinutes = -1,
        [int]$PollSeconds = 30,
        [string]$Repo,
        [string]$Detail,
        # T2944: a build slot passes through the timing lock on every build;
        # say nothing when it got the lock without waiting.
        [switch]$Quiet
    )
    $k = $script:MachineLockKinds[$Kind]
    if ($WaitMinutes -lt 0) {
        $envWait = [string][Environment]::GetEnvironmentVariable("GHOZTTY_$($Kind.ToUpper())_LOCK_WAIT_MIN")
        $WaitMinutes = if ($envWait) { [double]$envWait } else { [double]$k.WaitMinutes }
    }
    if (-not (Get-Variable -Name GhozttyMachineLocks -Scope Global -ErrorAction SilentlyContinue)) {
        $global:GhozttyMachineLocks = @{}
    }
    # Held already by this process (a script that dot-sources CleanSlate twice).
    if ($global:GhozttyMachineLocks.ContainsKey($Kind)) {
        $held = $global:GhozttyMachineLocks[$Kind]
        return [pscustomobject]@{ Acquired = $true; WaitedSeconds = 0; Holder = $null; Kind = $Kind; Mutex = $held; Reentrant = $true; Nested = $false; Repo = $Repo }
    }
    # T1658: a run started inside the holder's own run is part of it.
    if ($Kind -eq 'testrun' -and (Test-TestRunNested)) {
        Write-Host ("{0}: nested inside pid {1}'s run; not taken for {2}" -f $k.Label, $env:GHOZTTY_TESTRUN_OWNER, $Label)
        return [pscustomobject]@{ Acquired = $true; WaitedSeconds = 0; Holder = $null; Kind = $Kind; Mutex = $null; Reentrant = $true; Nested = $true; Repo = $Repo }
    }

    $name = Get-MachineLockName -Kind $Kind -Repo $Repo
    $mutex = New-Object System.Threading.Mutex($false, $name)
    $started = Get-Date
    $deadline = $started.AddMinutes($WaitMinutes)
    $acquired = $false
    $announced = $false
    $holder = $null
    while ($true) {
        $remainingMs = [int][Math]::Max(0, [Math]::Min($PollSeconds * 1000, ($deadline - (Get-Date)).TotalMilliseconds))
        if (-not $announced) { $remainingMs = 0 }   # first try is instant, so the wait can be announced
        try {
            $acquired = $mutex.WaitOne($remainingMs)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
            Write-Host ("{0}: the previous holder died without releasing {1}; taking it" -f $k.Label, $name)
        }
        if ($acquired) { break }
        $holder = Read-MachineLockHolder -Kind $Kind -Repo $Repo
        $waited = [int]((Get-Date) - $started).TotalSeconds
        if (-not $announced) {
            Write-Host ("{0} WAIT: {1} is held by {2}; {3} waits up to {4} min" -f $k.Label, $name, (Format-MachineLockHolder $holder), $Label, $WaitMinutes)
            $announced = $true
            continue
        }
        if ((Get-Date) -ge $deadline) {
            Write-Host ("{0} TIMEOUT after {1}s: {2} is still held by {3}" -f $k.Label, $waited, $name, (Format-MachineLockHolder $holder))
            $mutex.Dispose()
            return [pscustomobject]@{ Acquired = $false; WaitedSeconds = $waited; Holder = $holder; Kind = $Kind; Mutex = $null; Reentrant = $false; Nested = $false; Repo = $Repo }
        }
        Write-Host ("{0}: still waiting for {1} ({2}s)" -f $k.Label, $name, $waited)
    }

    $waitedSec = [int]((Get-Date) - $started).TotalSeconds
    $global:GhozttyMachineLocks[$Kind] = $mutex
    $hp = Get-MachineLockHolderPath -Kind $Kind -Repo $Repo
    try {
        $dir = Split-Path $hp -Parent
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $rec = [ordered]@{ label = $Label; lane = (Get-MachineLockLane); pid = $PID; at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss') }
        if ($Detail) { $rec.detail = $Detail }
        [IO.File]::WriteAllText($hp, ($rec | ConvertTo-Json -Compress))
    } catch { }
    # Descendants inherit this, which is what makes their runs nested.
    if ($Kind -eq 'testrun') { $env:GHOZTTY_TESTRUN_OWNER = [string]$PID }
    if ($announced) {
        Write-Host ("{0} acquired after {1}s: {2} for {3}" -f $k.Label, $waitedSec, $name, $Label)
    } elseif (-not $Quiet) {
        Write-Host ("{0} acquired: {1} for {2}" -f $k.Label, $name, $Label)
    }
    return [pscustomobject]@{ Acquired = $true; WaitedSeconds = $waitedSec; Holder = $holder; Kind = $Kind; Mutex = $mutex; Reentrant = $false; Nested = $false; Repo = $Repo }
}

function Exit-MachineLock {
    param($Lock)
    if ($null -eq $Lock -or -not $Lock.Acquired -or $Lock.Reentrant) { return }
    $lockRepo = if ($Lock.PSObject.Properties['Repo']) { [string]$Lock.Repo } else { '' }
    $hp = Get-MachineLockHolderPath -Kind $Lock.Kind -Repo $lockRepo
    try {
        $h = Read-MachineLockHolder -Kind $Lock.Kind -Repo $lockRepo
        if ($h -and [int]$h.pid -eq $PID) { Remove-Item -LiteralPath $hp -Force -ErrorAction SilentlyContinue }
    } catch { }
    if ($Lock.Kind -eq 'testrun' -and $env:GHOZTTY_TESTRUN_OWNER -eq [string]$PID) { Remove-Item Env:GHOZTTY_TESTRUN_OWNER -ErrorAction SilentlyContinue }
    try { $Lock.Mutex.ReleaseMutex() } catch { }
    try { $Lock.Mutex.Dispose() } catch { }
    if ($global:GhozttyMachineLocks) { $global:GhozttyMachineLocks.Remove($Lock.Kind) }
}

# ---- Build slots (T2944) --------------------------------------------------------
# The timing lock kept the other lane's TIMING scripts out, but not its zig
# builds, and a build is what actually skews a measurement: on 2026-11-12 a 4K
# drag-glide run beside lane B's compile read 55 frames over 16.7 ms (max 68.7
# ms) against 0-2 on a quiet box. So a zig build the loop launches takes a SLOT:
#
#   builder  passes through the timing mutex (so it WAITS while a timing run
#            holds it), drops a marker file naming itself into the slot dir,
#            and lets the mutex go before it compiles. Builds never wait on
#            each other - only on a timing run.
#   timing   once it holds the mutex, waits for the live markers to drain
#            before it measures. No new marker can appear while it holds the
#            mutex, because writing one needs the mutex. A drain that runs out
#            is ASSERTED NOTHING, the same verdict as a lock timeout.
#
# Neither side ever holds the mutex while waiting for the other's work to end
# except the timing run, and builders do not need the mutex to finish, so it
# cannot deadlock. A builder whose wait runs out builds anyway and says the
# timing run's numbers now include its compile.
#
# Pass-through: a build inside the timing run itself (this process holds the
# timing lock, or GHOZTTY_TIMING_OWNER names a live ancestor) takes no slot -
# it is the measurement's own preparation. And a timing script started UNDER a
# builder (GHOZTTY_BUILD_SLOT_PIDS) does not wait on its own ancestor.
#
# Covered builders: Invoke-ZigBuildHealed (scripts\zig-build.ps1, the
# acceptance rebuild in BuildFresh.ps1, the remote test client), every
# floor-lane lane run, and the commit guard's post-pull build check. A bare
# `zig build` typed into a shell is not covered; use scripts\zig-build.ps1.
# Acceptance: section J of test\win32\machine-lock.ps1.

function Get-BuildSlotDir {
    $dir = [string]$env:GHOZTTY_MACHINE_LOCK_DIR
    if (-not $dir) { $dir = Join-Path $env:LOCALAPPDATA 'ghoztty\machine-locks' }
    $leaf = 'build-slots'
    $scope = [string]$env:GHOZTTY_MACHINE_LOCK_SCOPE
    if ($scope) { $leaf += '-' + ($scope -replace '[^A-Za-z0-9_-]', '_') }
    return (Join-Path $dir $leaf)
}

# True when this process is the timing run, or runs inside one.
function Test-InsideTimingRun {
    if ($global:GhozttyMachineLocks -and $global:GhozttyMachineLocks.ContainsKey('timing')) { return $true }
    $owner = [string]$env:GHOZTTY_TIMING_OWNER
    if ($owner -notmatch '^\d+$' -or [int]$owner -eq $PID) { return $false }
    return ($null -ne (Get-Process -Id ([int]$owner) -ErrorAction SilentlyContinue))
}

function Get-ProcessStartStamp([int]$ProcessId) {
    try { return [string](Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToFileTimeUtc() } catch { return '' }
}

function Enter-BuildSlot {
    <#
    .SYNOPSIS
        Register a zig build so a timing run waits for it (T2944). Waits while
        a timing run holds the timing lock. Returns @{ Taken; Path; Reason;
        PrevPids }; hand it to Exit-BuildSlot when the build ends.
    #>
    param([string]$Label = 'zig build', [double]$WaitMinutes = -1)
    $none = [pscustomobject]@{ Taken = $false; Path = $null; Reason = ''; PrevPids = $null }
    if ($env:GHOZTTY_TIMING_LOCK -eq '0' -or $env:GHOZTTY_BUILD_SLOT -eq '0') { $none.Reason = 'disabled'; return $none }
    if (Test-InsideTimingRun) { $none.Reason = 'inside the timing run'; return $none }
    if ($WaitMinutes -lt 0) {
        $envWait = [string]$env:GHOZTTY_BUILD_SLOT_WAIT_MIN
        $WaitMinutes = if ($envWait) { [double]$envWait } else { [double]$script:MachineLockKinds.timing.WaitMinutes }
    }
    $gate = Enter-MachineLock -Kind timing -Label "build slot: $Label" -WaitMinutes $WaitMinutes -Quiet
    if (-not $gate.Acquired) {
        Write-Host ("BUILD SLOT: a timing run held the timing lock for the whole {0} min wait; {1} builds anyway, and that run's numbers now include this compile" -f $WaitMinutes, $Label)
    }
    $path = $null
    try {
        $dir = Get-BuildSlotDir
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $path = Join-Path $dir ("{0}-{1}.json" -f $PID, [guid]::NewGuid().ToString('N').Substring(0, 8))
        $rec = [ordered]@{ label = $Label; lane = (Get-MachineLockLane); pid = $PID; started = (Get-ProcessStartStamp $PID); at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss') }
        [IO.File]::WriteAllText($path, ($rec | ConvertTo-Json -Compress))
    } catch { $path = $null }
    finally { if ($gate.Acquired) { Exit-MachineLock $gate } }
    $prev = $env:GHOZTTY_BUILD_SLOT_PIDS
    $env:GHOZTTY_BUILD_SLOT_PIDS = (@(([string]$prev -split ',') + [string]$PID) | Where-Object { $_ }) -join ','
    return [pscustomobject]@{ Taken = $true; Path = $path; Reason = ''; PrevPids = $prev }
}

function Exit-BuildSlot {
    param($Slot)
    if ($null -eq $Slot -or -not $Slot.Taken) { return }
    if ($Slot.Path) { Remove-Item -LiteralPath $Slot.Path -Force -ErrorAction SilentlyContinue }
    if ($Slot.PrevPids) { $env:GHOZTTY_BUILD_SLOT_PIDS = $Slot.PrevPids }
    else { Remove-Item Env:GHOZTTY_BUILD_SLOT_PIDS -ErrorAction SilentlyContinue }
    $Slot.Taken = $false
}

# The builds registered right now and still alive. A marker whose process is
# gone (or whose pid was reused: the start time differs) is stale; -Prune
# deletes it. This process and the builders it runs under are left out.
function Get-LiveBuildSlots {
    param([switch]$Prune)
    $dir = Get-BuildSlotDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    $mine = @(([string]$env:GHOZTTY_BUILD_SLOT_PIDS -split ',') | Where-Object { $_ }) + [string]$PID
    $live = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $rec = $null
        try { $rec = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json } catch { }
        if ($null -eq $rec -or [string]$rec.pid -notmatch '^\d+$') {
            if ($Prune) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
            continue
        }
        $stamp = Get-ProcessStartStamp ([int]$rec.pid)
        $alive = $stamp -and (-not $rec.started -or [string]$rec.started -eq $stamp)
        if (-not $alive) {
            if ($Prune) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
            continue
        }
        if ($mine -contains [string]$rec.pid) { continue }
        $live += $rec
    }
    # Plain return: callers wrap in @(). (`return ,` of an EMPTY array counts
    # as one element at an @() call site.)
    return $live
}

function Format-BuildSlots($Slots) {
    return ((@($Slots) | ForEach-Object { "{0} (lane {1}, pid {2}, since {3})" -f $_.label, $_.lane, $_.pid, $_.at }) -join '; ')
}

# The timing run's half: holding the timing lock, wait (bounded, printed) for
# the builds already registered to finish. Returns @{ Drained; WaitedSeconds; Slots }.
function Wait-BuildSlotsDrained {
    param([string]$Label, [double]$WaitMinutes = -1, [int]$PollSeconds = 30)
    if ($WaitMinutes -lt 0) {
        $envWait = [string]$env:GHOZTTY_BUILD_DRAIN_WAIT_MIN
        $WaitMinutes = if ($envWait) { [double]$envWait } else { [double]$script:MachineLockKinds.timing.WaitMinutes }
    }
    $started = Get-Date
    $deadline = $started.AddMinutes($WaitMinutes)
    $lastSay = $started
    $announced = $false
    while ($true) {
        $live = @(Get-LiveBuildSlots -Prune)
        $waited = [int]((Get-Date) - $started).TotalSeconds
        if ($live.Count -eq 0) {
            if ($announced) { Write-Host ("TIMING LOCK: the builds finished after {0}s; {1} measures now" -f $waited, $Label) }
            return [pscustomobject]@{ Drained = $true; WaitedSeconds = $waited; Slots = @() }
        }
        if (-not $announced) {
            Write-Host ("TIMING LOCK WAIT: {0} build(s) running - {1}; {2} waits up to {3} min for them to finish before it measures" -f $live.Count, (Format-BuildSlots $live), $Label, $WaitMinutes)
            $announced = $true
        }
        if ((Get-Date) -ge $deadline) {
            Write-Host ("TIMING LOCK TIMEOUT after {0}s: still compiling - {1}" -f $waited, (Format-BuildSlots $live))
            return [pscustomobject]@{ Drained = $false; WaitedSeconds = $waited; Slots = $live }
        }
        if (((Get-Date) - $lastSay).TotalSeconds -ge $PollSeconds) {
            Write-Host ("TIMING LOCK: still waiting for {0} build(s) ({1}s)" -f $live.Count, $waited)
            $lastSay = Get-Date
        }
        Start-Sleep -Milliseconds 500
    }
}

# T1658: the test run holding -Repo's testrun lock right now, or $null when it
# is free. Asks the mutex itself (an instant WaitOne, released at once), so a
# holder file left behind by a finished run never reads as a live one. The
# loop's claim prints the answer as TEST RUN IN FLIGHT.
function Get-TestRunInFlight {
    param([string]$Repo, [ValidateSet('testrun', 'wslclone')][string]$Kind = 'testrun')
    $name = Get-MachineLockName -Kind $Kind -Repo $Repo
    $m = $null
    try { $m = New-Object System.Threading.Mutex($false, $name) } catch { return $null }
    $free = $false
    try { $free = $m.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $free = $true } catch { $free = $true }
    if ($free) {
        try { $m.ReleaseMutex() } catch { }
        $m.Dispose()
        return $null
    }
    $m.Dispose()
    $holder = Read-MachineLockHolder -Kind $Kind -Repo $Repo
    return [pscustomobject]@{ Name = $name; Holder = $holder; Text = (Format-MachineLockHolder $holder) }
}

# The script on the call stack that declares `# @timing-sensitive`, or $null.
# Same marker rule as scripts\lib\AcceptanceParallel.ps1.
function Find-TimingSensitiveCaller {
    foreach ($f in @(Get-PSCallStack)) {
        $p = [string]$f.ScriptName
        if (-not $p -or $p -match '\\lib\\[^\\]+\.ps1$') { continue }
        try {
            $raw = [IO.File]::ReadAllText($p)
            if ($raw -match '(?m)^[ \t]*#[ \t]*@timing-sensitive\b') { return $p }
        } catch { }
    }
    return $null
}

# CleanSlate's hook: a timing-sensitive caller takes the timing lock for the
# rest of its run, or ends with ASSERTED NOTHING (exit 2) when the wait runs out.
function Invoke-TimingLockForCaller {
    if ($env:GHOZTTY_TIMING_LOCK -eq '0') { return }
    $caller = Find-TimingSensitiveCaller
    if (-not $caller) { return }
    $lock = Enter-MachineLock -Kind timing -Label (Split-Path $caller -Leaf)
    if (-not $lock.Acquired) {
        Write-Host ("ASSERTED NOTHING (timing lock: another lane held {0} for the whole wait, and a measurement taken under its load is not evidence; re-run when it is free)" -f (Get-MachineLockName -Kind timing))
        # [Environment]::Exit, not `exit`: this runs while CleanSlate.ps1 is
        # being dot-sourced, and `exit` there only ends the dot-sourced file -
        # the caller would go on and measure under the other lane's load
        # (caught by section B of test\win32\machine-lock.ps1). Nothing has
        # been launched yet at this point, so there is nothing to tear down.
        [Environment]::Exit(2)
    }
    # T2944: builds started inside this run (its own rebuild) take no slot.
    $env:GHOZTTY_TIMING_OWNER = [string]$PID
    $drain = Wait-BuildSlotsDrained -Label (Split-Path $caller -Leaf)
    if (-not $drain.Drained) {
        Write-Host ("ASSERTED NOTHING (build slots: {0} build(s) were still compiling after the whole wait, and a measurement taken beside a compile is not evidence; re-run when they finish)" -f @($drain.Slots).Count)
        [Environment]::Exit(2)
    }
}
