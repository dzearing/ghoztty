<#
.SYNOPSIS
  Run acceptance scripts about four at a time - normally the guard-due set a
  turn owes - with every worker isolated from every other (T1960).

.DESCRIPTION
  A turn's due acceptance used to run one script at a time: 21 harnesses took
  16 minutes on T1874. This runs them side by side, each worker in its own
  mirror of the repo (junctions to the real tree, its own hard-linked zig-out,
  its own LOCALAPPDATA, agent lineage and app pipe), so no worker's clean-slate
  can reach another worker's app. How, and what may not run in a worker, is in
  scripts\lib\AcceptanceParallel.ps1.

    due       run every blocking `GUARD DUE` harness (scripts\guard-due.ps1),
              -Width at a time. This is the step-3 command.
    run       run -Scripts (comma-separated, relative to the repo or to
              test\win32), -Width at a time.
    classify  print each script's class (parallel / main / exclusive) and why,
              without running anything. -Scripts narrows it; default is every
              top-level test\win32 script.

  -List (with due or run) prints the queue in run order, each script's class
  beside it, and exits 0 without checking the build or starting anything
  (T1086). A red row's summary line names its log file.

  A script on the @input-desktop-exception list (test\win32\lib\TestDesktop.ps1)
  is never started, by `due` or `run` (T3839): go.md forbids the loop to run
  one. It prints as NOT RUN (input-desktop-exception) with its declared reason
  and does not make the run red; a person runs it directly while the user is
  away. Rules: scripts\lib\InputDesktopExceptions.ps1.

  `due` does not run a row ACKED to an open task (parity-tasks.ps1 guard-ack)
  unless that task is in-progress (T3326): the red is owned and validate
  already passes on it, so re-running it only re-confirms it. It prints as
  ACKED, not run (<task>, <status>) and does not make the run red; the turn
  working the owning task, or -IncludeAcked, runs it.

  -Width 1 runs the same set strictly one at a time, from the real repo, with
  your environment - the serial baseline, for comparing verdicts.

  A script declares `# @timing-sensitive` when it measures a wall-clock budget:
  it then runs with nothing beside it. `# @parallel-unsafe` is the general
  opt-out. Every non-green row is re-run alone before the run ends; red beside
  others and green alone is reported PARALLEL-SENSITIVE with the marker to add,
  and the alone verdict is the one that counts.

  BEFORE ANY SCRIPT STARTS (T1961) the run settles whether zig-out is the code
  under test: a stale or missing ghoztty.exe is rebuilt once (Debug), and a
  failed rebuild - or any stale exe under -NoRebuild - refuses the whole run
  with nothing launched. Without this every worker met the same stale exe and
  the turn read a page of red rows about one cause.

  THE MACHINE IS LEFT AS IT WAS FOUND (T1230): a snapshot of every durable
  surface a run could change - startup programs, the user PATH, the ghoztty://
  handler, scheduled tasks, the Start Menu, the installed product, test hives
  (test\win32\lib\PersistentState.ps1 lists them and why) - is taken before
  the first script starts and compared after the last one ends. A difference
  that is still there after a settle delay is printed as PERSISTENT STATE
  CHANGED and turns the run RED (exit 1). -NoStateCheck skips the comparison
  and says so.

  -FailFast stops starting scripts at the first red (running ones finish, the
  red is still confirmed alone) and names every script it never ran. `due`
  orders the most specific harness first, so the changed feature's own
  acceptance is the first to answer. The step-3 order is in go.md.

  Exit 0: every script passed or skipped. Exit 1: something is red, or
  -FailFast left scripts unrun. Exit 3: the schedule was violated (an exclusive
  script overlapped another) - a runner defect, never a script's. Exit 4: the
  build is stale and was not (or could not be) rebuilt - nothing ran. Exit 5:
  another test run in this worktree (acceptance-parallel or floor-lane, often a
  batch a previous turn backgrounded before a reset) held the test-run lock for
  the whole wait - nothing ran (T1658; scripts\lib\MachineLock.ps1).

.EXAMPLE
  powershell -NoProfile -File scripts\acceptance-parallel.ps1 due
  powershell -NoProfile -File scripts\acceptance-parallel.ps1 run -Scripts viewer-close.ps1 -FailFast
  powershell -NoProfile -File scripts\acceptance-parallel.ps1 run -Scripts kb-actions.ps1,viewer-close.ps1
  powershell -NoProfile -File scripts\acceptance-parallel.ps1 classify -Scripts drag-perf.ps1
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('due', 'run', 'classify')]
    [string]$Action = 'due',

    # Comma-separated, as ONE string: `-File` binds an array parameter's
    # elements unreliably, the reason suite-run.ps1 takes lists the same way.
    [string]$Scripts,

    [int]$Width = 4,
    [int]$TimeoutSec = 1800,
    [string]$LogDir,
    [switch]$NoConfirm,
    [switch]$FailFast,
    [switch]$NoRebuild,
    [switch]$List,
    [switch]$NoStateCheck,
    [int]$StateSettleSeconds = 15,
    [switch]$Json,
    [string]$Repo,
    # T3839: the @input-desktop-exception declarations to honour. Default: the
    # -Repo checkout's test\win32\lib\TestDesktop.ps1. The harness passes a
    # fixture list (its fake repo's lib is a junction to the real one).
    [string]$InputDesktopList,
    # T3326: `due` skips rows ACKED to an open task that is not in-progress
    # (their red is owned); this runs them too.
    [switch]$IncludeAcked,
    # T3326 test seam: read the due rows from this file (the shape of
    # `guard-due.ps1 check -Json`) instead of asking guard-due.
    [string]$GuardJsonFile
)
$ackedNotRun = @()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Off

if (-not $Repo) { $Repo = Split-Path $PSScriptRoot -Parent }
$Repo = (Resolve-Path $Repo).Path
. (Join-Path $PSScriptRoot 'lib\AcceptanceParallel.ps1')
. (Join-Path $PSScriptRoot 'lib\AcceptanceFresh.ps1')
. (Join-Path $PSScriptRoot '..\test\win32\lib\PersistentState.ps1')
. (Join-Path $PSScriptRoot 'lib\MachineLock.ps1')
. (Join-Path $PSScriptRoot 'lib\InputDesktopExceptions.ps1')
. (Join-Path $PSScriptRoot 'lib\GpuResets.ps1')

function Resolve-ApScript {
    param([string]$Name)
    $n = $Name.Trim()
    foreach ($cand in @($n, (Join-Path 'test\win32' $n))) {
        if (Test-Path -LiteralPath (Join-Path $Repo $cand)) { return $cand }
    }
    throw "no such script: $n (looked under the repo and test\win32)"
}

switch ($Action) {
    'classify' {
        $paths = if ($Scripts) {
            @($Scripts -split ',' | Where-Object { $_.Trim() } | ForEach-Object { Join-Path $Repo (Resolve-ApScript $_) })
        } else {
            @(Get-ChildItem -LiteralPath (Join-Path $Repo 'test\win32') -Filter *.ps1 -File | Sort-Object Name | ForEach-Object { $_.FullName })
        }
        # The literal is the fixed spelling, never this repo (T1993): in lane B
        # a literal taken from -Repo recognised none of the scripts' defaults.
        $rows = @(foreach ($p in $paths) { Get-AcceptanceScriptClass -Path $p })
        if ($Json) { ConvertTo-Json -Depth 4 -InputObject @($rows); exit 0 }
        foreach ($r in $rows) {
            "{0,-10} {1}{2}" -f $r.Class, $r.Name, $(if ($r.Reasons.Count) { '  - ' + ($r.Reasons -join '; ') } else { '' })
            foreach ($pin in @($r.Pinned)) { "           PINNED $pin" }
        }
        $g = $rows | Group-Object Class
        $pinnedN = @($rows | Where-Object { @($_.Pinned).Count -gt 0 }).Count
        "CLASSIFY {0} scripts: {1} pinned={2}" -f $rows.Count, (($g | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' '), $pinnedN
        exit 0
    }
}

# ------------------------------------------------------------- the job list

$jobs = @()
if ($Action -eq 'run') {
    if (-not $Scripts) { throw "run needs -Scripts a.ps1,b.ps1" }
    $jobs = @($Scripts -split ',' | Where-Object { $_.Trim() } | ForEach-Object { [pscustomobject]@{ Script = (Resolve-ApScript $_); Args = '' } })
} else {
    $raw = if ($GuardJsonFile) { @(Get-Content -LiteralPath $GuardJsonFile) } else {
        $guard = Join-Path $PSScriptRoot 'guard-due.ps1'
        & powershell -NoProfile -File $guard check -Json -Repo $Repo 2>$null
    }
    try { $jobs = @(Get-AcceptanceDueJobs -GuardJson ($raw -join "`n")) }
    catch { throw "guard-due check -Json did not answer JSON: $($raw | Select-Object -First 3)" }
    if ($jobs.Count -eq 0) { "ACCEPTANCE DUE: nothing is due."; exit 0 }
    # T3326: a row acked to an open task nobody here is working is not this
    # turn's to re-confirm. Named, never silently dropped.
    $split = Split-AcceptanceAckedJobs -Jobs $jobs -IncludeAcked:$IncludeAcked
    $ackedNotRun = @($split.Skipped)
    $jobs = @($split.Run)
    foreach ($a in $ackedNotRun) {
        "  ACKED, not run ({0}, {1}) {2}{3}: its red is owned - the owning task's turn runs it; -IncludeAcked runs it here" -f `
            $a.AckedBy, $a.AckedStatus, (Split-Path -Leaf $a.Script), $(if ($a.Args) { " $($a.Args)" } else { '' })
    }
    if ($jobs.Count -eq 0) {
        "ACCEPTANCE DUE: nothing this turn owes - {0} due script(s) ACKED to open tasks, not run (-IncludeAcked runs them)" -f $ackedNotRun.Count
        exit 0
    }
}

# T3839: a script on the TestDesktop.ps1 @input-desktop-exception list is never
# started from here - go.md forbids the loop to run one, and on 2026-11-26 the
# per-turn sweep ran translucent-window.ps1 over the user's screen. It is
# reported NOT RUN with its declared reason, never scored red; a person runs it
# by hand, directly, while the user is away. The list is read from the checkout
# under test (-Repo), so a fixture repo declares its own.
if (-not $InputDesktopList) { $InputDesktopList = Join-Path $Repo 'test\win32\lib\TestDesktop.ps1' }
$inputDesk = @(Get-InputDesktopExceptions -Path $InputDesktopList)
$deskNotRun = @()
$kept = @()
foreach ($j in $jobs) {
    $e = Get-InputDesktopExceptionFor -Script $j.Script -RunArgs $j.Args -Exceptions $inputDesk
    if ($e) { $deskNotRun += [pscustomobject]@{ Script = $j.Script; Args = $j.Args; Reason = $e.Reason } } else { $kept += $j }
}
$jobs = @($kept)
foreach ($d in $deskNotRun) {
    "  NOT RUN (input-desktop-exception) {0}{1}: {2} - the loop never starts it; run it by hand while the user is away" -f `
        (Split-Path -Leaf $d.Script), $(if ($d.Args) { " $($d.Args)" } else { '' }), $d.Reason
}
if ($jobs.Count -eq 0) {
    "ACCEPTANCE {0}: nothing runnable - {1} script(s) NOT RUN (input-desktop-exception)" -f $Action.ToUpper(), $deskNotRun.Count
    exit 0
}

# T1086: the queue, in run order, and nothing else - no build check, no launch.
if ($List) {
    "ACCEPTANCE LIST {0}: {1} script(s), in the order they would start" -f $Action, $jobs.Count
    $n = 0
    foreach ($j in $jobs) {
        $n++
        $c = Get-AcceptanceScriptClass -Path (Join-Path $Repo $j.Script)
        "  {0,3}. {1,-10} {2}{3}" -f $n, $c.Class, $j.Script, $(if ($j.Args) { " $($j.Args)" } else { '' })
    }
    exit 0
}

if (-not $LogDir) { $LogDir = Join-Path $env:TEMP ("ghoztty-acceptance-parallel\" + (Get-Date -Format 'yyyyMMdd-HHmmss')) }

# T1658: one test run per worktree at a time. A batch a previous turn left
# running behind a reset still holds this, so the run WAITS for it (bounded,
# printed) instead of overlapping it - and before the freshness check, which
# may rebuild the zig-out that batch is still testing. A run nested inside
# another (a harness that drives this script) is part of that run.
$runLock = Enter-MachineLock -Kind testrun -Repo $Repo -Label "acceptance-parallel $Action" -Detail "logs $LogDir"
if (-not $runLock.Acquired) {
    "TEST RUN BUSY: another test run in this worktree held the lock for the whole wait - nothing ran. Read its results when it ends (the holder line above names its logs), or stop it, then re-run (T1658)."
    exit 5
}

# T1961: one freshness answer for the whole run, before anything launches.
$fresh = Invoke-AcceptanceFreshPreflight -Repo $Repo -NoRebuild:$NoRebuild
$fresh.Line
if (-not $fresh.Ok) { exit 4 }

"ACCEPTANCE {0}: {1} script(s), width {2}, logs {3}" -f $Action, $jobs.Count, $Width, $LogDir

# T1230: the before-half of the persistent-state arm, taken after the rebuild
# (a build writes nothing durable) and before any script can.
$stateBefore = if ($NoStateCheck) { $null } else { Get-PersistentStateSnapshot }
# T2452: name this run, so the fixture claims its workers write (inherited
# env) are told apart from another lane's. A run nested inside another keeps
# the outer run's name - it is part of that run.
if (-not $env:GHOZTTY_ACCEPTANCE_RUN) { $env:GHOZTTY_ACCEPTANCE_RUN = [guid]::NewGuid().ToString('N') }

$clock = [Diagnostics.Stopwatch]::StartNew()
$runStart = Get-Date
$results = Invoke-AcceptanceRun -Repo $Repo -Jobs $jobs -Width $Width -LogDir $LogDir -TimeoutSec $TimeoutSec -NoConfirm:$NoConfirm -FailFast:$FailFast -OnResult {
    param($r)
    $where = switch ($r.Class) { 'parallel' { "w$($r.Slot)" } default { $r.Class } }
    $phase = if ($r.Phase -eq 'confirm') { ' alone' } else { '' }
    "  [{0}{1}] {2,-8} {3}  ({4:N0}s)  {5}" -f $where, $phase, $r.Kind.ToUpper(), $r.Name, ($r.Ended - $r.Started).TotalSeconds, $r.Line
}
$clock.Stop()
# T4680: a driver reset during the run is the machine's, not a script's, and a
# script that survived one is still green; name it either way.
$gpuError = $null
$gpuResets = @(try { Join-GpuResetsToRuns -Events @(Get-GpuResetEvents -Since $runStart) -Runs $results } catch { $gpuError = "$_" })

$final = @(Get-AcceptanceFinal -Results $results)
$ranSeq = @($final | ForEach-Object { $_.Seq })
$notRun = @(for ($i = 0; $i -lt $jobs.Count; $i++) { if ($ranSeq -notcontains $i) { Split-Path -Leaf $jobs[$i].Script } })
$overlap = @(Test-AcceptanceOverlap -Results $results)
$stateChanges = @(if ($stateBefore) { Invoke-PersistentStateCheck -Before $stateBefore -SettleSeconds $StateSettleSeconds })
# T2188: the user taking a published update mid-run rewrites the install and
# arp surfaces exactly the way a leak would. Attribute it before judging.
$stateAttr = Resolve-PersistentStateAttribution -Changes $stateChanges
$userUpdate = @($stateAttr.UserUpdate)
$stateChanges = @($stateAttr.Unattributed)
# T2452: and a fixture another lane's live script still holds is that lane's.
$claimAttr = Resolve-PersistentStateClaimAttribution -Changes $stateChanges -RunId $env:GHOZTTY_ACCEPTANCE_RUN
$concurrent = @($claimAttr.Concurrent)
$stateChanges = @($claimAttr.Unattributed)
$busy = ($results | ForEach-Object { ($_.Ended - $_.Started).TotalSeconds } | Measure-Object -Sum).Sum

$summary = [pscustomobject]@{
    action = $Action; width = $Width; repo = $Repo
    # PS 5.1 under Stop turns git's stderr into a terminating error, so a -Repo
    # that is not a checkout (the harness's fixture) used to end the run here.
    commit = $(try { & { $ErrorActionPreference = 'Continue'; git -C $Repo rev-parse --short HEAD 2>$null } } catch { $null })
    wallSeconds = [int]$clock.Elapsed.TotalSeconds; scriptSeconds = [int]$busy
    build = $fresh.State; notRun = $notRun
    inputDesktopNotRun = @($deskNotRun | ForEach-Object { Split-Path -Leaf $_.Script })
    ackedNotRun = @($ackedNotRun | ForEach-Object { [pscustomobject]@{ script = (Split-Path -Leaf $_.Script); args = $_.Args; task = $_.AckedBy; status = $_.AckedStatus } })
    final = $final; runs = @($results | Select-Object Seq, Name, Class, Slot, Phase, Kind, Line, ExitCode,
            @{ n = 'Started'; e = { $_.Started.ToString('o') } }, @{ n = 'Ended'; e = { $_.Ended.ToString('o') } }, Log, ErrLog)
    scheduleViolations = $overlap
    gpuResets = @($gpuResets | ForEach-Object { [pscustomobject]@{ time = $_.Time.ToString('o'); events = $_.Events; running = $_.Running } })
    gpuResetsError = $gpuError
    stateCheck = $(if ($NoStateCheck) { 'skipped' } else { 'ran' })
    stateChanges = @($stateChanges | ForEach-Object { Format-PersistentStateChange $_ })
    concurrentFixtures = @($concurrent | ForEach-Object { Format-PersistentStateChange $_ })
    userUpdate = $(if ($userUpdate.Count -gt 0) { [pscustomobject]@{ version = $stateAttr.Version; changes = @($userUpdate | ForEach-Object { Format-PersistentStateChange $_ }) } } else { $null })
}
$summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $LogDir 'summary.json') -Encoding UTF8

foreach ($f in @($final | Where-Object { $_.ParallelSensitive })) {
    "PARALLEL-SENSITIVE {0}: {1} beside other scripts, {2} alone - add '# @parallel-unsafe' (or '# @timing-sensitive' if it measures time) to its header, or fix what it shares" -f $f.Name, $f.PoolKind, $f.AloneKind
}
foreach ($v in $overlap) { "SCHEDULE VIOLATION: $v" }
foreach ($g in $gpuResets) { Format-GpuReset $g }
if ($gpuError) { "GPU RESETS UNKNOWN: the System event log could not be read ($gpuError)" }
if ($NoStateCheck) { "PERSISTENT STATE: not checked (-NoStateCheck)" }
if ($userUpdate.Count -gt 0) {
    "PERSISTENT STATE USER UPDATE (not a test, does not fail the run): $($stateAttr.Reason)"
    foreach ($c in $userUpdate) { "  user update: $(Format-PersistentStateChange $c)" }
} elseif ($stateChanges.Count -gt 0 -and $stateAttr.Reason) {
    "PERSISTENT STATE: not attributed to a user update - $($stateAttr.Reason)"
}
if ($concurrent.Count -gt 0) {
    "PERSISTENT STATE CONCURRENT FIXTURE (another run's, does not fail this one): $($claimAttr.Reason)"
    foreach ($c in $concurrent) { "  concurrent: $(Format-PersistentStateChange $c)" }
}
foreach ($c in $stateChanges) { "PERSISTENT STATE CHANGED: $(Format-PersistentStateChange $c)" }

$red = @($final | Where-Object { $_.Kind -notin @('pass', 'skip') })
$counts = ($final | Group-Object Kind | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' '
if ($notRun.Count -gt 0) { $counts += " not-run=$($notRun.Count)" }
if ($deskNotRun.Count -gt 0) { $counts += " input-desktop-not-run=$($deskNotRun.Count)" }
if ($ackedNotRun.Count -gt 0) { $counts += " acked-not-run=$($ackedNotRun.Count)" }
if ($stateChanges.Count -gt 0) { $counts += " state-changes=$($stateChanges.Count)" }
"ACCEPTANCE {0}: {1} in {2:N0}s wall ({3:N0}s of script time, width {4}) - {5}" -f $(if ($red.Count -eq 0 -and $overlap.Count -eq 0 -and $notRun.Count -eq 0 -and $stateChanges.Count -eq 0) { 'GREEN' } else { 'RED' }),
    $final.Count, $clock.Elapsed.TotalSeconds, $busy, $Width, $counts
foreach ($r in $red) {
    "  RED {0} ({1}): {2}" -f $r.Name, $r.Kind, $r.Line
    # T1086: a stall's last line is rarely the story; name where the rest is.
    # T2146: and the .err.log beside it, with the FAIL lines quoted - an Assert
    # that writes to stderr leaves the .log holding only a bare verdict.
    $log = @($results | Where-Object { $_.Seq -eq $r.Seq -and $_.Log } | Select-Object -Last 1)
    if ($log.Count) { Get-ApRedDetail -Log $log[0].Log -ErrLog $log[0].ErrLog }
}
if ($notRun.Count -gt 0) { "  NOT RUN (-FailFast stopped at the first red): {0}" -f ($notRun -join ', ') }
if ($overlap.Count -gt 0) { exit 3 }
if ($stateChanges.Count -gt 0) {
    "  The run changed durable state on this machine (above): a script wrote outside its sandbox or did not put back what it changed. Find the writer, fix its isolation or teardown, and restore the item (T1230)."
}
exit ([int]($red.Count -gt 0 -or $notRun.Count -gt 0 -or $stateChanges.Count -gt 0))
