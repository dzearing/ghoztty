<#
.SYNOPSIS
  Acceptance test for scripts\lib\LaneLeak.ps1 and floor-lane.ps1's
  leaked-test-binary reporting (T837).

.DESCRIPTION
  The agent lane was measured leaving its test binaries alive 25 minutes past
  `LANE agent PASS`, and nothing in the floor wrapper looked for them. The
  behavior under test is therefore three things, in this order: a leak is
  COUNTED on every run (so a recurrence is measured, not rediscovered by
  accident), a leak is EXPLAINED with a stack before anything kills it, and
  only then is it swept.

  Everything runs against a FIXTURE that deliberately outlives its lane: a
  private copy of waitfor.exe, blocking on a signal that never arrives -- a
  process with a name of our choosing, no CPU, and no relationship to any real
  test binary. Nothing here can touch a real agent test process: arms 1-7 pass
  the fixture's own name as the only exe name, and the end-to-end arm passes it
  to floor-lane.ps1 via -ExtraTestExeNames.

  Arms 1-3 are the identity rules (name match, pre-existing pids excluded,
  created-before-the-lane excluded), 4-5 the reporting, 6 the real cdb stack
  (SKIPped, loudly, when no cdb is installed), 7 the sweep, 8 the empty case,
  9 end-to-end through floor-lane.ps1 -Command, 10 the parse/wiring arm.

  Arms 15-16 are T982's half: the watchdog must survive its OWN sampling. An
  empty process-tree sample unrolls to $null in PS 5.1, and binding that null
  used to abort the entire floor run mid-lane -- so arm 15 drives the shipped
  Get-ProcessTree with samples that find nothing, and arm 16 injects a fault
  into the watchdog loop and requires the lane to still end with a verdict, a
  summary line, a non-zero exit, and no build tree left running.

  Arms 11-14 are T933's half: a test binary launched BY a test binary is the
  code under test spawning its own image (in a test build, `selfExePath` is the
  test runner), and the wrapper must both NAME that and stop counting its CPU
  as lane progress. Arm 14 stages exactly that shape -- a nested fixture
  spinning while the lane itself does nothing -- and requires the verdict to be
  WEDGED, which is what the detector answered wrongly for as long as any CPU in
  the tree counted.

  Arms 17-18 are T1648's half: two runs of the same lane share the test-binary
  NAME and the clock, so name-plus-clock cannot tell them apart -- and since the
  idle soak daemon (T841) overlaps a turn on purpose, a round reaped a turn's
  ghostty-test.exe and the turn's lane died at exit 255 with nothing printed.
  Arm 17 stages that exact collision with live processes carrying the real
  shared name out of two different cache roots, and requires the UNSCOPED rule
  to still report the foreign one (the negative control: the bug is reproducible
  against the old rule) while the scoped rule reports only its own. Arm 18 runs
  it end to end through floor-lane.ps1 -Command.

  Arms 19-21 are T1432's half: when a sweep DOES kill a binary a running lane
  owns, that lane used to read a bare exit 255 while the explanation sat in
  the sweeper's output. Arm 19 is the top-frame parser (the 2026-09-07
  transcript's shape), arm 20 the box-wide sweep ledger's identity rules
  (root, seen pid, recycled pid, too old), and arm 21 the whole thing: a lane
  running a test binary, the real Invoke-LaneLeakSweep and cdb killing it from
  another process, and the lane's own output saying SWEPT with the binary and
  its main thread's top frame.

  Prints a single ALL PASS / N FAILURE(S) line, like every other script here.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $RepoRoot 'scripts\lib\LaneLeak.ps1')
. (Join-Path $RepoRoot 'scripts\lib\CrashCatch.ps1')   # Get-CdbPath

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:Failures = 0
$script:Skipped = 0
$script:Passes = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host ("PASS  {0}" -f $Name); $script:Passes++ }
    else {
        Write-Host ("FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' }))
        $script:Failures++
    }
}

$Sandbox = Join-Path $env:TEMP ("lane-leak-test-{0}" -f $PID)
if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force }
New-Item -ItemType Directory -Path $Sandbox -Force | Out-Null

# The fixture: waitfor.exe under a name of our own, blocking on a signal that
# is never sent. Blocked, burning no CPU -- the exact shape of the wedged
# binaries T837 recorded.
$FixtureName = 'ghoztty-leaktest-fixture.exe'
$Fixture = Join-Path $Sandbox $FixtureName
Copy-Item -LiteralPath "$env:SystemRoot\System32\waitfor.exe" -Destination $Fixture -Force
$Started = @()

function Start-Fixture {
    param([string]$Signal)
    $p = Start-Process -FilePath $Fixture -ArgumentList '/t', '600', $Signal `
        -PassThru -WindowStyle Hidden
    $null = $p.Handle
    $script:Started += $p
    # Win32_Process must be able to see it before an arm asks about it.
    for ($i = 0; $i -lt 50; $i++) {
        if (Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction SilentlyContinue) { break }
        Start-Sleep -Milliseconds 100
    }
    return $p
}

try {
    # -- 1: a live fixture is found by name
    $before = Get-Date
    $fx1 = Start-Fixture -Signal 'GhozttyLaneLeakArm1'
    $seen = @(Get-LaneTestProcess -ExeNames @($FixtureName))
    Check 'a running test binary is found by name' `
        (@($seen | Where-Object { $_.ProcessId -eq $fx1.Id }).Count -eq 1) "found $($seen.Count)"
    $one = @($seen | Where-Object { $_.ProcessId -eq $fx1.Id })[0]
    Check 'the report carries a start time and a cpu number' `
        ($null -ne $one.CreationDate -and $null -ne $one.CpuSeconds) `
        "creation=$($one.CreationDate) cpu=$($one.CpuSeconds)"

    # -- 2: a pid that was already running when the lane started is NEVER a leak
    $leaks = @(Get-LeakedLaneProcess -ExeNames @($FixtureName) -ExcludePids @($fx1.Id) -Since $before)
    Check 'a pre-existing pid is excluded' `
        (@($leaks | Where-Object { $_.ProcessId -eq $fx1.Id }).Count -eq 0) "got $($leaks.Count)"

    # -- 3: a process created BEFORE the lane started is not this lane's leak
    $leaks = @(Get-LeakedLaneProcess -ExeNames @($FixtureName) -Since (Get-Date).AddMinutes(5))
    Check 'a process created before the lane is excluded' `
        (@($leaks | Where-Object { $_.ProcessId -eq $fx1.Id }).Count -eq 0) "got $($leaks.Count)"

    # -- 4: the leak itself -- new since the lane started, not on the exclude list
    $leaks = @(Get-LeakedLaneProcess -ExeNames @($FixtureName) -ExcludePids @() -Since $before)
    Check 'a binary that outlived its lane is reported as a leak' `
        (@($leaks | Where-Object { $_.ProcessId -eq $fx1.Id }).Count -eq 1) "got $($leaks.Count)"

    # -- 5: reporting is loud, and -NoKill leaves the process alone
    $mine = @($leaks | Where-Object { $_.ProcessId -eq $fx1.Id })
    # Stringified before Out-String (T883): `6>&1` puts InformationRecords on
    # the pipeline and Out-String FORMATS them to the host's width, so a
    # `LANE LEAK:` line long enough to wrap fails a -match on a host the author
    # never ran. ToString() keeps the message whole everywhere.
    $out = Invoke-LaneLeakSweep -Leaked $mine -NoStack -NoKill 6>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'the leak prints a LANE LEAK line naming pid and cpu' `
        ($out -match 'LANE LEAK:' -and $out -match "pid=$($fx1.Id)" -and $out -match 'cpu=') $out
    Check '-NoKill leaves the process running' `
        ($null -ne (Get-Process -Id $fx1.Id -ErrorAction SilentlyContinue)) 'fixture died under -NoKill'

    # -- 6: the stack, taken non-invasively, BEFORE anything is killed
    $cdb = Get-CdbPath
    if (-not $cdb) {
        Write-Host 'SKIP  no cdb.exe installed, so the stack arm cannot run'
        $script:Skipped++
    }
    else {
        $stack = Get-LeakedProcessStack -ProcessId $fx1.Id -CdbPath $cdb -OutDir $Sandbox -TimeoutSeconds 90
        Check 'a stack is captured for the leaked process' ($null -ne $stack) 'no transcript'
        if ($stack) {
            $body = Get-Content -LiteralPath $stack -Raw
            Check 'the stack names threads' ($body -match '(?m)^\s*#?\s*\d+\s+Id:') 'no thread header'
        }
        Check 'the non-invasive attach left the process alive' `
            ($null -ne (Get-Process -Id $fx1.Id -ErrorAction SilentlyContinue)) 'the attach killed it'
    }

    # -- 7: the sweep reaps it, and says so
    $out = Invoke-LaneLeakSweep -Leaked $mine -NoStack 6>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Start-Sleep -Milliseconds 500
    Check 'the sweep reaps the leaked process' `
        ($null -eq (Get-Process -Id $fx1.Id -ErrorAction SilentlyContinue)) 'fixture survived the sweep'
    Check 'the sweep says it swept' ($out -match 'swept') $out

    # -- 8: no leaks is a quiet zero, not a crash or a phantom count
    $r = Invoke-LaneLeakSweep -Leaked @() -NoStack
    Check 'an empty leak set counts zero' ($r.Found -eq 0 -and $r.Swept -eq 0) "found=$($r.Found)"

    # -- 9: end to end. A lane that exits clean while its "test binary" keeps
    #       running must still report the leak on its own LANE line, and reap it.
    $sig = 'GhozttyLaneLeakArm9'
    # No quotes anywhere in this command string: it travels PowerShell ->
    # floor-lane.ps1 -> cmd.exe, and an embedded quote is re-tokenized on the
    # first hop (the argument arrived as a positional `/b` and bound to -Lane).
    # The sandbox path has no spaces, so none are needed. `start /b` returns
    # immediately, which is what makes the fixture outlive the lane.
    $cmd = "start /b $Fixture /t 600 $sig"
    $laneOut = & powershell -NoProfile -File (Join-Path $RepoRoot 'scripts\floor-lane.ps1') `
        -Command $cmd -ExtraTestExeNames $FixtureName -NoCatch -SampleSeconds 2 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
    Check 'the lane still passes' ($laneOut -match 'LANE command PASS') $laneOut
    Check 'the LANE line counts the leaked test binary' `
        ($laneOut -match 'leaked test binaries: 1') $laneOut
    Check 'the lane names the leak it found' ($laneOut -match "LANE LEAK: $FixtureName") $laneOut
    Start-Sleep -Milliseconds 500
    Check 'the lane reaped the leak' `
        (@(Get-LaneTestProcess -ExeNames @($FixtureName)).Count -eq 0) 'fixture still running after the lane'

    # -- 11: a test binary UNDER a test binary is a self-spawn, and so is
    #        everything beneath it. The build runner launches each test binary
    #        directly, so this shape only ever means the code under test
    #        launched its own image (T933).
    $tree = @(
        [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; Name = 'cmd.exe' },
        [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; Name = 'zig.exe' },
        [pscustomobject]@{ ProcessId = 102; ParentProcessId = 101; Name = $FixtureName },
        [pscustomobject]@{ ProcessId = 103; ParentProcessId = 102; Name = $FixtureName },
        [pscustomobject]@{ ProcessId = 104; ParentProcessId = 103; Name = 'msedgewebview2.exe' },
        [pscustomobject]@{ ProcessId = 105; ParentProcessId = 102; Name = 'cmd.exe' }
    )
    $nested = @(Get-SelfSpawnedTestPids -Tree $tree -ExeNames @($FixtureName))
    Check 'a test binary launched by a test binary is a self-spawn' `
        ($nested -contains 103) "got [$($nested -join ',')]"
    Check "the self-spawn's own children count as its CPU too" `
        ($nested -contains 104) "got [$($nested -join ',')]"
    Check 'the test binary the BUILD RUNNER launched is not a self-spawn' `
        (-not ($nested -contains 102)) "got [$($nested -join ',')]"
    Check 'an unrelated child of the real test binary is left alone' `
        (-not ($nested -contains 105)) "got [$($nested -join ',')]"
    $none = @(Get-SelfSpawnedTestPids -Tree @($tree[0], $tree[1], $tree[2]) -ExeNames @($FixtureName))
    Check 'a tree with no self-spawn answers empty' ($none.Count -eq 0) "got $($none.Count)"
    $empty = @(Get-SelfSpawnedTestPids -Tree @() -ExeNames @($FixtureName))
    Check 'an empty tree answers empty' ($empty.Count -eq 0) "got $($empty.Count)"

    # -- 11b (T1869): pids are recycled and ParentProcessId is never rewritten,
    #        so a process OLDER than the one now holding its parent pid is a
    #        stranger, not a child. It must not be read as a self-spawn (its CPU
    #        dropped from lane progress), must not be swept in under a real
    #        self-spawn, and must not make an older test binary look like the
    #        parent of a self-spawn. Undated rows keep the pid-only answer --
    #        that is the negative control proving the dates are what decide.
    $t0 = (Get-Date).AddHours(-1)
    $dated = @(
        [pscustomobject]@{ ProcessId = 200; ParentProcessId = 1;   Name = 'cmd.exe';           CreationDate = $t0 },
        [pscustomobject]@{ ProcessId = 201; ParentProcessId = 200; Name = 'zig.exe';           CreationDate = $t0.AddSeconds(1) },
        [pscustomobject]@{ ProcessId = 202; ParentProcessId = 201; Name = $FixtureName;        CreationDate = $t0.AddSeconds(2) },
        # 203: a test binary born BEFORE 202, naming 202's pid (reused).
        [pscustomobject]@{ ProcessId = 203; ParentProcessId = 202; Name = $FixtureName;        CreationDate = $t0.AddSeconds(-30) },
        # 204: a real self-spawn of 202, with one real child and one stranger.
        [pscustomobject]@{ ProcessId = 204; ParentProcessId = 202; Name = $FixtureName;        CreationDate = $t0.AddSeconds(5) },
        [pscustomobject]@{ ProcessId = 205; ParentProcessId = 204; Name = 'msedgewebview2.exe'; CreationDate = $t0.AddSeconds(6) },
        [pscustomobject]@{ ProcessId = 206; ParentProcessId = 204; Name = 'Spotify.exe';       CreationDate = $t0.AddDays(-3) }
    )
    $aged = @(Get-SelfSpawnedTestPids -Tree $dated -ExeNames @($FixtureName))
    Check 'T1869: an older test binary naming a reused pid is not a self-spawn' `
        (-not ($aged -contains 203)) "got [$($aged -join ',')]"
    Check 'T1869: the real self-spawn beside it is still found' `
        ($aged -contains 204) "got [$($aged -join ',')]"
    Check "T1869: the self-spawn's real child still counts" `
        ($aged -contains 205) "got [$($aged -join ',')]"
    Check 'T1869: an older stranger under a self-spawn pid is not swept in' `
        (-not ($aged -contains 206)) "got [$($aged -join ',')]"
    # 302 was born before its claimed test-binary parent 301: the upward walk
    # must stop there, not crown 302 a self-spawn.
    $upward = @(
        [pscustomobject]@{ ProcessId = 301; ParentProcessId = 1;   Name = $FixtureName; CreationDate = $t0 },
        [pscustomobject]@{ ProcessId = 302; ParentProcessId = 301; Name = 'cmd.exe';    CreationDate = $t0.AddSeconds(-60) },
        [pscustomobject]@{ ProcessId = 303; ParentProcessId = 302; Name = $FixtureName; CreationDate = $t0.AddSeconds(-50) }
    )
    $up = @(Get-SelfSpawnedTestPids -Tree $upward -ExeNames @($FixtureName))
    Check 'T1869: the upward walk stops at a link that is older than its parent' `
        ($up.Count -eq 0) "got [$($up -join ',')]"
    # Negative control: the same rows with no dates link exactly as before.
    $undated = @($dated | ForEach-Object {
            [pscustomobject]@{ ProcessId = $_.ProcessId; ParentProcessId = $_.ParentProcessId; Name = $_.Name }
        })
    $plain = @(Get-SelfSpawnedTestPids -Tree $undated -ExeNames @($FixtureName))
    Check 'T1869 control: undated, the reused-pid test binary IS linked (dates decide)' `
        (($plain -contains 203) -and ($plain -contains 206)) "got [$($plain -join ',')]"
    $upPlain = @(Get-SelfSpawnedTestPids -Tree @($upward | ForEach-Object {
                [pscustomobject]@{ ProcessId = $_.ProcessId; ParentProcessId = $_.ParentProcessId; Name = $_.Name } }) `
            -ExeNames @($FixtureName))
    Check 'T1869 control: undated, the upward walk links through' `
        ($upPlain -contains 303) "got [$($upPlain -join ',')]"

    # -- 12: which command line means which launcher. This is the line that
    #        turns "it leaked again" into "the code under test spawned itself".
    Check 'the build runner is recognized by --listen=-' `
        (Test-BuildRunnerCommandLine -CommandLine 'x.exe --cache-dir=. --seed=0x1 --listen=-') ''
    Check 'a self-spawn command line is not the build runner' `
        (-not (Test-BuildRunnerCommandLine -CommandLine 'x.exe --pty-host --spec y.json')) ''
    Check 'an unreadable command line does not accuse' `
        (Test-BuildRunnerCommandLine -CommandLine '') ''

    # -- 13: the sweep NAMES a self-spawn when it reports one, so the cause is
    #        on the same line as the leak.
    $selfLeak = @([pscustomobject]@{
            ProcessId       = 424242
            ParentProcessId = 4
            Name            = $FixtureName
            ExecutablePath  = $Fixture
            CommandLine     = "$Fixture --pty-host --spec nope.json"
            CreationDate    = (Get-Date)
            CpuSeconds      = 12.5
        })
    $out = Invoke-LaneLeakSweep -Leaked $selfLeak -NoStack -NoKill 6>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'the report prints the command line the leak was launched with' `
        ($out -match [regex]::Escape('--pty-host')) $out
    Check 'the report names a self-spawn as one' ($out -match 'SELF-SPAWN') $out

    # -- 14: the stall detector is NOT fooled by a self-spawned copy burning a
    #        core. The staged lane makes no progress of its own while a nested
    #        fixture spins; before T933 that CPU read as work and the lane ran
    #        to completion, so this arm fails on a regression rather than on a
    #        timing accident (the burner outlives the stall window by design).
    $Spinner = Join-Path $Sandbox 'ghoztty-leakspin-fixture.exe'
    Copy-Item -LiteralPath (Join-Path $PSHOME 'powershell.exe') -Destination $Spinner -Force
    $stallCmd = Join-Path $Sandbox 'stall.cmd'
    # A (the parent) is launched by cmd, so it is NOT a self-spawn; B is
    # launched by A, which is exactly the shape under test. Only B burns CPU.
    $burn = "`$e=(Get-Date).AddSeconds(60); while((Get-Date) -lt `$e){ `$null = 1 }"
    @(
        '@echo off',
        ('start /b "" "{0}" -NoProfile -Command "Start-Process -FilePath ''{0}'' -ArgumentList ''-NoProfile'',''-Command'',''{1}'' -WindowStyle Hidden; Start-Sleep -Seconds 60"' -f $Spinner, $burn),
        ('"{0}" /t 60 GhozttyStallArm14' -f $Fixture)
    ) | Set-Content -LiteralPath $stallCmd -Encoding ASCII
    $laneOut = & powershell -NoProfile -File (Join-Path $RepoRoot 'scripts\floor-lane.ps1') `
        -Command $stallCmd -ExtraTestExeNames 'ghoztty-leakspin-fixture.exe' -NoCatch `
        -SampleSeconds 2 -StallSeconds 12 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'a lane whose only CPU is a self-spawned copy is reported WEDGED' `
        ($laneOut -match 'LANE command STALL') $laneOut
    Check 'the lane says whose CPU it stopped counting' `
        ($laneOut -match 'LANE SELF-SPAWN:') $laneOut
    foreach ($sp in @(Get-LaneTestProcess -ExeNames @('ghoztty-leakspin-fixture.exe'))) {
        try { Stop-Process -Id $sp.ProcessId -Force -ErrorAction Stop } catch {}
    }

    # -- 15: a sample that found NOTHING is an empty tree, never a crash (T982).
    #        Get-ProcessTree legitimately comes back empty -- the root exited
    #        between the HasExited check and the CIM query, or the query itself
    #        returned nothing on a loaded box -- and a PS 5.1 function unrolls
    #        that to $null on the way out. Bound to a Mandatory parameter, that
    #        null aborted the whole -Lane all run mid-lane with a binding
    #        exception: no verdict, no summary, and the lanes behind it skipped.
    #        The real function is lifted out of floor-lane.ps1 by the parser, so
    #        this arm exercises the shipped code rather than a copy of it.
    $laneScript = Join-Path $RepoRoot 'scripts\floor-lane.ps1'
    $laneAst = [System.Management.Automation.Language.Parser]::ParseFile($laneScript, [ref]$null, [ref]$null)
    $treeFn = @($laneAst.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $n.Name -eq 'Get-ProcessTree'
            }, $true))
    Check 'floor-lane defines Get-ProcessTree once' ($treeFn.Count -eq 1) "found $($treeFn.Count)"
    if ($treeFn.Count -eq 1) {
        . ([scriptblock]::Create($treeFn[0].Extent.Text))
        # 999999 is not a live pid, so nothing in the snapshot roots the walk.
        $rawTree = Get-ProcessTree -RootPid 999999 -Snapshot @()
        Check 'a sample that matches no process is an empty tree' `
            (@($rawTree).Count -eq 0) "got $(@($rawTree).Count)"
        # ...and the CIM query itself failing (-ErrorAction SilentlyContinue
        # leaves $snapshot null) must read the same way.
        $nullSnap = Get-ProcessTree -RootPid 999999 -Snapshot $null
        Check 'a snapshot that could not be taken is an empty tree' `
            (@($nullSnap).Count -eq 0) "got $(@($nullSnap).Count)"

        $bound = $true
        $ids = @()
        try { $ids = @(Get-SelfSpawnedTestPids -Tree $rawTree -ExeNames @($FixtureName)) }
        catch { $bound = $false; $script:LastBindError = $_.Exception.Message }
        Check 'the empty sample can be handed straight to the self-spawn check' `
            ($bound -and $ids.Count -eq 0) "bound=$bound err=$($script:LastBindError)"

        # -- 15b: a reused parent pid adopts nobody (T1840). Synthetic rows:
        #         the lane root 26328 was born today; 39000 names 26328 as its
        #         parent but was born a week earlier, so its real parent was an
        #         older process that held the same pid. 41000 is a genuine
        #         child, and 42000 is the stranger's own child, which must not
        #         ride in through it.
        $now = Get-Date
        $synth = @(
            [pscustomobject]@{ ProcessId = 26328; ParentProcessId = 1; Name = 'zig.exe'; CreationDate = $now.AddMinutes(-5); UserModeTime = [uint64]100; KernelModeTime = [uint64]0 }
            [pscustomobject]@{ ProcessId = 41000; ParentProcessId = 26328; Name = 'test.exe'; CreationDate = $now.AddMinutes(-4); UserModeTime = [uint64]10; KernelModeTime = [uint64]0 }
            [pscustomobject]@{ ProcessId = 39000; ParentProcessId = 26328; Name = 'Spotify.exe'; CreationDate = $now.AddDays(-8); UserModeTime = [uint64]5000000; KernelModeTime = [uint64]0 }
            [pscustomobject]@{ ProcessId = 42000; ParentProcessId = 39000; Name = 'Spotify.exe'; CreationDate = $now.AddDays(-8).AddSeconds(2); UserModeTime = [uint64]7000000; KernelModeTime = [uint64]0 }
        )
        $walked = @(Get-ProcessTree -RootPid 26328 -Snapshot $synth | ForEach-Object { [int]$_.ProcessId } | Sort-Object)
        Check 'a child older than the parent it names is not in the lane tree (T1840)' `
            (-not ($walked -contains 39000) -and -not ($walked -contains 42000)) "walked=$($walked -join ',')"
        Check 'a genuine younger child still is' `
            (($walked -contains 26328) -and ($walked -contains 41000) -and $walked.Count -eq 2) "walked=$($walked -join ',')"
        # Negative control: the same rows with no CreationDate fall back to the
        # old pid-only walk, which DOES adopt the stranger -- so the check
        # above is measuring the guard, not a walk that never adopts anything.
        $undated = @($synth | ForEach-Object { $o = $_.PSObject.Copy(); $o.CreationDate = $null; $o })
        $loose = @(Get-ProcessTree -RootPid 26328 -Snapshot $undated | ForEach-Object { [int]$_.ProcessId })
        Check 'negative control: without creation dates the stranger is adopted' `
            (($loose -contains 39000) -and ($loose -contains 42000)) "walked=$($loose -join ',')"

        $cpuFn = @($laneAst.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                    $n.Name -eq 'Get-TreeCpu'
                }, $true))
        Check 'floor-lane defines Get-TreeCpu once' ($cpuFn.Count -eq 1) "found $($cpuFn.Count)"
        if ($cpuFn.Count -eq 1) {
            . ([scriptblock]::Create($cpuFn[0].Extent.Text))
            $cpuTree = @(Get-ProcessTree -RootPid 26328 -Snapshot $synth)
            $laneCpu = Get-TreeCpu -Tree $cpuTree -State @{}
            Check "the adopted stranger's CPU is not lane progress (T1840)" `
                ([uint64]$laneCpu -eq [uint64]110) "cpu=$laneCpu (want 110)"
        }
    }
    $r = Invoke-LaneLeakSweep -Leaked $null -NoStack
    Check 'a null leak set counts zero, not one phantom leak' `
        ($r.Found -eq 0 -and $r.Swept -eq 0) "found=$($r.Found)"

    # -- 16: whatever goes wrong inside the watchdog, the lane still ENDS with a
    #        verdict (T982). Before this, an unexpected error escaped Invoke-Lane
    #        under $ErrorActionPreference='Stop' and took the run with it, which
    #        is indistinguishable from "the floor was never run" and leaves the
    #        lane's build tree running under a pid nobody tracks. The fault is
    #        injected because the real ones are rare races.
    $env:GHOZTTY_FLOOR_LANE_FAULT = 'arm16'
    $faultExit = -1
    try {
        $faultOut = & powershell -NoProfile -File $laneScript `
            -Command "$Fixture /t 60 GhozttyFaultArm16" -NoCatch -SampleSeconds 2 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
        $faultExit = $LASTEXITCODE
    }
    finally { Remove-Item Env:\GHOZTTY_FLOOR_LANE_FAULT -ErrorAction SilentlyContinue }
    Check 'an unexpected watchdog error names itself' ($faultOut -match 'WATCHDOG ERROR') $faultOut
    Check 'the lane it happened in is charged FAIL' ($faultOut -match 'LANE command FAIL') $faultOut
    Check 'the run still reaches its summary line' ($faultOut -match 'FLOOR SUMMARY') $faultOut
    Check 'the run exits non-zero, so the gate cannot read as green' ($faultExit -ne 0) "exit=$faultExit"
    Start-Sleep -Milliseconds 500
    Check 'the failed lane took its process tree with it' `
        (@(Get-LaneTestProcess -ExeNames @($FixtureName)).Count -eq 0) 'fixture outlived the watchdog error'

    # -- 17: T1648. A concurrent run's test binary is NOT this run's leak.
    #        The identity rules up to arm 4 are name + clock, and two runs of
    #        the same lane share both -- which is how a soak round reaped a
    #        turn's ghostty-test.exe on 2026-09-18 and left it dead at exit 255
    #        with nothing printed. The separator is the BUILD ROOT.
    Check 'an explicit --cache-dir is the run''s root' `
        (@(Get-LaneBuildRoot -Command 'zig build test --cache-dir D:\soak\none\zig-cache --prefix D:\soak\none\zig-out' `
                -RepoPath 'D:\r') -contains 'D:\soak\none\zig-cache') ''
    Check 'the repo is NOT a root once the command names its own cache' `
        (-not (@(Get-LaneBuildRoot -Command 'zig build test --cache-dir D:\soak\none\zig-cache' `
                    -RepoPath 'D:\r') -contains 'D:\r')) ''
    Check 'a quoted cache path is read whole' `
        (@(Get-LaneBuildRoot -Command 'zig build test --cache-dir "D:\soak dir\zig-cache"' -RepoPath 'D:\r') `
            -contains 'D:\soak dir\zig-cache') ''
    Check 'a lane with no explicit cache builds under the repo' `
        (@(Get-LaneBuildRoot -Command 'set ZIG_GLOBAL_CACHE_DIR=D:\zig-global-cache && zig build test' `
                -RepoPath 'D:\r') -contains 'D:\r') ''
    Check 'the SHARED global cache is never a root' `
        (-not (@(Get-LaneBuildRoot -Command 'zig build test --cache-dir D:\soak\c --global-cache-dir D:\zig-global-cache' `
                    -RepoPath 'D:\r') -contains 'D:\zig-global-cache')) ''
    Check 'a sibling directory is not inside the root' `
        (-not (Test-PathUnderRoot -Path 'D:\zig-out2\x.exe' -Roots @('D:\zig-out'))) ''
    Check 'a file under the root is inside it' `
        (Test-PathUnderRoot -Path 'D:\zig-out\o\ab\x.exe' -Roots @('D:\zig-out')) ''

    # The negative control, live: a real process carrying the SHARED name,
    # running out of a cache root this lane never built into.
    $ForeignDir = Join-Path $Sandbox 'foreign-cache'
    $MineDir = Join-Path $Sandbox 'mine-cache'
    New-Item -ItemType Directory -Path $ForeignDir -Force | Out-Null
    New-Item -ItemType Directory -Path $MineDir -Force | Out-Null
    $SharedName = 'ghostty-test.exe'
    $ForeignExe = Join-Path $ForeignDir $SharedName
    $MineExe = Join-Path $MineDir $SharedName
    Copy-Item -LiteralPath "$env:SystemRoot\System32\waitfor.exe" -Destination $ForeignExe -Force
    Copy-Item -LiteralPath "$env:SystemRoot\System32\waitfor.exe" -Destination $MineExe -Force

    $t17 = Get-Date
    # persistence: not a terminal launch - these are copies of waitfor.exe wearing
    # the test-binary name, so there is no session state and no flag to pass.
    $fgn = Start-Process -FilePath $ForeignExe -ArgumentList '/t', '600', 'GhozttyLaneLeakArm17F' `
        -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $Sandbox 'arm17-foreign.err')
    $null = $fgn.Handle
    $script:Started += $fgn
    # persistence: as above - a renamed waitfor.exe, not the terminal.
    $own = Start-Process -FilePath $MineExe -ArgumentList '/t', '600', 'GhozttyLaneLeakArm17M' `
        -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $Sandbox 'arm17-mine.err')
    $null = $own.Handle
    $script:Started += $own
    for ($i = 0; $i -lt 50; $i++) {
        $seen = @(Get-LaneTestProcess -ExeNames @($SharedName) |
            Where-Object { $_.ProcessId -eq $fgn.Id -or $_.ProcessId -eq $own.Id })
        if ($seen.Count -eq 2) { break }
        Start-Sleep -Milliseconds 100
    }

    # Unscoped -- the rule as it stood before T1648 -- reports BOTH. This is the
    # arm that proves the control reproduces the cross-kill rather than testing
    # a condition that could never happen.
    $unscoped = @(Get-LeakedLaneProcess -ExeNames @($SharedName) -Since $t17)
    Check 'without build-root scoping, the foreign binary IS reported (the T1648 bug)' `
        (@($unscoped | Where-Object { $_.ProcessId -eq $fgn.Id }).Count -eq 1) "got $($unscoped.Count)"

    $scopedLeaks = @(Get-LeakedLaneProcess -ExeNames @($SharedName) -Since $t17 `
            -Roots @($MineDir) -ScopedNames @($SharedName))
    Check 'a test binary from another run''s cache is not this lane''s leak' `
        (@($scopedLeaks | Where-Object { $_.ProcessId -eq $fgn.Id }).Count -eq 0) `
        "got [$(@($scopedLeaks | ForEach-Object { $_.ProcessId }) -join ',')]"
    Check 'this run''s own leak is still reported' `
        (@($scopedLeaks | Where-Object { $_.ProcessId -eq $own.Id }).Count -eq 1) `
        "got [$(@($scopedLeaks | ForEach-Object { $_.ProcessId }) -join ',')]"

    # A fixture name the caller passed in (-ExtraTestExeNames) is private to
    # that harness and lives wherever the harness put it, so scoping must not
    # reach it -- or arm 9's count would go to zero for the wrong reason.
    $fixtureCand = @([pscustomobject]@{
            ProcessId = 4242; Name = $FixtureName; ExecutablePath = $Fixture
            CreationDate = (Get-Date); CpuSeconds = 0.0; CommandLine = ''
        })
    $splitFx = Split-LaneLeakByRoot -Candidates $fixtureCand -Roots @($MineDir) -Names @($SharedName)
    Check 'a caller-named fixture is never scoped out by build root' `
        (@($splitFx.Mine).Count -eq 1 -and @($splitFx.Foreign).Count -eq 0) `
        "mine=$(@($splitFx.Mine).Count) foreign=$(@($splitFx.Foreign).Count)"

    # -- 18: end to end. A lane whose command names its own cache must leave a
    #        foreign test binary ALIVE, say so, and count zero leaks.
    $arm18 = Join-Path $Sandbox 'arm18.cmd'
    @(
        '@echo off',
        ('start /b "" "{0}" /t 600 GhozttyLaneLeakArm18' -f $ForeignExe)
    ) | Set-Content -LiteralPath $arm18 -Encoding ASCII
    $cmd18 = "$arm18 --cache-dir $MineDir"
    $laneOut = & powershell -NoProfile -File (Join-Path $RepoRoot 'scripts\floor-lane.ps1') `
        -Command $cmd18 -NoCatch -SampleSeconds 2 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Start-Sleep -Milliseconds 500
    Check 'the lane leaves the other run''s test binary running' `
        (@(Get-LaneTestProcess -ExeNames @($SharedName) |
            Where-Object { $_.ExecutablePath -eq $ForeignExe }).Count -ge 1) $laneOut
    Check 'the lane says which process it deliberately left alone' `
        ($laneOut -match 'LANE LEAK IGNORED') $laneOut
    Check 'and counts no leak of its own' ($laneOut -match 'leaked test binaries: 0') $laneOut
    foreach ($p in @(Get-LaneTestProcess -ExeNames @($SharedName) |
            Where-Object { $_.ExecutablePath -eq $ForeignExe -or $_.ExecutablePath -eq $MineExe })) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {}
    }

    # -- 19: T1432. Where was the swept binary's main thread? Read from the
    #        shape of the real 2026-09-07 transcript (lane-leak-30468), with a
    #        wait in ntdll planted on top the way a blocked thread reads.
    $tx = @(
        '.  0  Id: 7704.2e68 Suspend: 1 Teb: 0000002d`d3494000 Unfrozen',
        'Child-SP          RetAddr               Call Site',
        '0000002d`d45fb800 00007ff6`896afd00     ntdll!NtWaitForSingleObject+0x14',
        '0000002d`d45fb810 00007ff6`896afd10     KERNELBASE!WaitForSingleObjectEx+0x8e',
        '0000002d`d45fb820 00007ff6`896afdfe     ghostty_test!af_latin_hints_compute_edges+0x59e [D:\c\src\autofit\aflatin.c @ 2376]',
        '0000002d`d45feb40 00007ff6`8705c59f     ghostty_test!add+0xe1 [D:\git\ghoztty\src\font\Collection.zig @ 129]',
        '0000002d`d45fef80 00007ff6`86c11c97     ghostty_test!test.add full+0x22f [D:\git\ghoztty\src\font\Collection.zig @ 964]',
        '(Inline Function) --------`--------     ghostty_test!callMain+0x9 [C:\zig\lib\std\start.zig @ 1]',
        '   1  Id: 7704.a84c Suspend: 1 Teb: 0000002d`d3496000 Unfrozen',
        'Child-SP          RetAddr               Call Site',
        '0000002d`d46fb820 00007ff6`896afdfe     ghostty_test!test.some other test+0x10 [D:\x.zig @ 1]'
    )
    $top19 = Get-LaneStackTopFrame -Lines $tx
    Check 'the top frame skips the ntdll/KERNELBASE wait and names the first frame of ours' `
        ($top19 -and $top19.Frame -eq 'ghostty_test!af_latin_hints_compute_edges+0x59e') "got [$($top19.Frame)]"
    Check 'the test the main thread was inside is named, spaces and all' `
        ($top19 -and $top19.Test -eq 'add full') "got [$($top19.Test)]"
    $noSym = Get-LaneStackTopFrame -Lines @('.  0  Id: 1.2 Suspend: 1 Teb: 0 Unfrozen',
        '0000002d`d45fb800 00007ff6`896afd00     ntdll+0x9f4a4',
        '0000002d`d45fb810 00007ff6`896afd10     ghostty_test+0x1abc')
    Check 'a symbol-less stack still names the module offset, not ntdll' `
        ($noSym -and $noSym.Frame -eq 'ghostty_test+0x1abc') "got [$($noSym.Frame)]"
    Check 'a transcript with no thread 0 yields no frame' `
        ($null -eq (Get-LaneStackTopFrame -Lines @('nothing to see'))) ''

    # -- 20: T1432. The ledger's identity rules. A sweep record names THIS lane
    #        only when it is new enough AND the binary was this lane's.
    $Ledger20 = Join-Path $Sandbox 'arm20-sweeps.jsonl'
    $since20 = (Get-Date).AddSeconds(-30)
    $mk = {
        param($procId, $exe, $created)
        [pscustomobject]@{ ProcessId = $procId; Name = 'ghostty-test.exe'; ExecutablePath = $exe; CreationDate = $created }
    }
    $born = (Get-Date).AddSeconds(-20)
    Add-LaneSweepRecord -Process (& $mk 9101 (Join-Path $MineDir 'o\ab\ghostty-test.exe') $born) `
        -Top $top19 -StackLog 'X:\s.log' -Sweeper 'arm20 sweeper' -LedgerPath $Ledger20
    Add-LaneSweepRecord -Process (& $mk 9102 (Join-Path $ForeignDir 'ghostty-test.exe') $born) `
        -LedgerPath $Ledger20
    Add-LaneSweepRecord -Process (& $mk 9103 'Z:\elsewhere\ghostty-test.exe' $born) -LedgerPath $Ledger20
    Add-LaneSweepRecord -Process (& $mk 9104 'Z:\elsewhere\ghostty-test.exe' $born) -LedgerPath $Ledger20
    $v20 = @(Get-LaneSweepVictim -Since $since20 -Roots @($MineDir) -LedgerPath $Ledger20 `
            -Seen @{ 9103 = $born; 9104 = $born.AddMinutes(-10) })
    $ids20 = @($v20 | ForEach-Object { $_.ProcessId } | Sort-Object)
    Check 'a swept binary under this lane''s build root is this lane''s victim' ($ids20 -contains 9101) "got [$($ids20 -join ',')]"
    Check 'a swept binary from another run''s root is not' (-not ($ids20 -contains 9102)) "got [$($ids20 -join ',')]"
    Check 'a pid this lane''s tree ran, same creation time, is a victim wherever it lives' ($ids20 -contains 9103) "got [$($ids20 -join ',')]"
    Check 'a RECYCLED pid (different creation time) is not' (-not ($ids20 -contains 9104)) "got [$($ids20 -join ',')]"
    $one20 = @($v20 | Where-Object { $_.ProcessId -eq 9101 })[0]
    Check 'the record carries the frame, the test, the stack file and the sweeper' `
        ($one20 -and $one20.Frame -like 'ghostty_test!af_latin*' -and $one20.Test -eq 'add full' -and
            $one20.Stack -eq 'X:\s.log' -and $one20.Sweeper -eq 'arm20 sweeper') ($one20 | Out-String)
    $old20 = @(Get-LaneSweepVictim -Since (Get-Date).AddMinutes(5) -Roots @($MineDir) -LedgerPath $Ledger20)
    Check 'a sweep from before the lane started is not this lane''s' ($old20.Count -eq 0) "got $($old20.Count)"
    Check 'no ledger at all is no victim, not an error' `
        (@(Get-LaneSweepVictim -Since $since20 -Roots @($MineDir) -LedgerPath (Join-Path $Sandbox 'none.jsonl')).Count -eq 0) ''
    $lines20 = @(Format-LaneSweepVictim -Victim $one20 -LaneName 'none') -join "`n"
    Check 'the victim report names the sweep, the binary and where its main thread was' `
        ($lines20 -match 'LANE none SWEPT: ghostty-test\.exe pid=9101' -and $lines20 -match 'UNMEASURED' -and
            $lines20 -match 'main thread was at: ghostty_test!af_latin_hints_compute_edges\+0x59e \(in test ''add full''\)') $lines20

    # -- 21: T1432 end to end. A lane is RUNNING its test binary when another
    #        run's leak sweep (the real Invoke-LaneLeakSweep, real cdb) kills
    #        it. The lane must say SWEPT - not a bare FAIL - and name the
    #        binary and its main thread's top frame, from its OWN output.
    $cdb21 = Get-CdbPath
    if (-not $cdb21) {
        Write-Host 'SKIP  arm 21 (end-to-end sweep victim): no cdb.exe, so no stack to name'
        $script:Skipped++
    }
    else {
        $env:GHOZTTY_LANE_SWEEP_LEDGER = Join-Path $Sandbox 'arm21-sweeps.jsonl'
        $arm21 = Join-Path $Sandbox 'arm21.cmd'
        @(
            '@echo off',
            ('"{0}" /t 300 GhozttyLaneLeakArm21' -f $MineExe),
            'exit /b %errorlevel%'
        ) | Set-Content -LiteralPath $arm21 -Encoding ASCII
        $sweeper21 = Join-Path $Sandbox 'arm21-sweeper.ps1'
        @(
            '$ErrorActionPreference = ''Stop''',
            (". '{0}'" -f (Join-Path $RepoRoot 'scripts\lib\LaneLeak.ps1')),
            (". '{0}'" -f (Join-Path $RepoRoot 'scripts\lib\CrashCatch.ps1')),
            '$deadline = (Get-Date).AddSeconds(90)',
            'while ((Get-Date) -lt $deadline) {',
            ("    `$p = @(Get-LaneTestProcess -ExeNames @('ghostty-test.exe') | Where-Object {{ `$_.ExecutablePath -eq '{0}' }})" -f $MineExe),
            '    if ($p.Count -gt 0) { Start-Sleep -Seconds 2; break }',
            '    Start-Sleep -Milliseconds 250',
            '}',
            ("`$null = Invoke-LaneLeakSweep -Leaked `$p -CdbPath (Get-CdbPath) -OutDir '{0}' -Sweeper 'arm21 other run'" -f $Sandbox)
        ) | Set-Content -LiteralPath $sweeper21 -Encoding ASCII
        # persistence: not a terminal launch - a PowerShell helper standing in
        # for another run's leak sweep.
        $sw21 = Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sweeper21 `
            -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $Sandbox 'arm21-sweeper.out') `
            -RedirectStandardError (Join-Path $Sandbox 'arm21-sweeper.err')
        $null = $sw21.Handle
        $script:Started += $sw21
        $out21 = & powershell -NoProfile -File (Join-Path $RepoRoot 'scripts\floor-lane.ps1') `
            -Command "$arm21 --cache-dir $MineDir" -NoCatch -SampleSeconds 2 2>&1 |
            ForEach-Object { $_.ToString() } | Out-String
        $null = $sw21.WaitForExit(30000)
        $swOut = (Get-Content -LiteralPath (Join-Path $Sandbox 'arm21-sweeper.out') -Raw -ErrorAction SilentlyContinue)
        Remove-Item Env:GHOZTTY_LANE_SWEEP_LEDGER -ErrorAction SilentlyContinue
        Check 'the other run''s sweep really killed the lane''s binary (the staged cause)' `
            ($swOut -match 'swept') "sweeper said: $swOut"
        Check 'the sweeper itself prints where the main thread was' `
            ($swOut -match 'main thread was at: ghostty_test') "sweeper said: $swOut"
        Check 'the victim lane says SWEPT, naming the binary' `
            ($out21 -match 'LANE command SWEPT: ghostty-test\.exe pid=\d+ was killed') $out21
        Check 'the victim lane names where its main thread was' `
            ($out21 -match '(?m)^\s*main thread was at: ghostty_test') $out21
        Check 'the victim lane points at the stack file' ($out21 -match 'stack \(all threads\): .*lane-leak-') $out21
        Check 'the verdict word is SWEPT, not a bare FAIL' ($out21 -match 'FLOOR SUMMARY: command=SWEPT') $out21
        Check 'and the meaning line says another run killed it' ($out21 -match 'ANOTHER RUN KILLED IT') $out21
        Check 'it is still red to every caller (exit 1)' ($LASTEXITCODE -eq 1) "exit $LASTEXITCODE"
    }

    # -- 10: floor-lane.ps1 parses, and its wiring is the wiring described above
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $RepoRoot 'scripts\floor-lane.ps1'), [ref]$tokens, [ref]$errors)
    Check 'floor-lane.ps1 parses' ($errors.Count -eq 0) "$($errors.Count) parse error(s)"
    $src = Get-Content (Join-Path $RepoRoot 'scripts\floor-lane.ps1') -Raw
    Check 'floor-lane dot-sources LaneLeak.ps1' ($src -match 'LaneLeak\.ps1') ''
    Check 'floor-lane snapshots pre-existing test binaries' ($src -match 'preTestPids') ''
    Check 'floor-lane reports the count on every lane line' `
        ($src -match 'leaked test binaries: \$leakedTests') ''
    Check 'floor-lane asks which pids are self-spawned' ($src -match 'Get-SelfSpawnedTestPids') ''
    Check 'floor-lane keeps their CPU out of the progress signal' `
        ($src -match 'Get-TreeCpu -Tree \$tree -IgnorePids') ''
    Check 'floor-lane wraps the tree sample so an empty one cannot become null' `
        ($src -match '\$tree = @\(Get-ProcessTree') ''
    Check 'floor-lane cannot leave its watchdog loop without a verdict' `
        ($src -match 'WATCHDOG ERROR') ''
    Check 'floor-lane asks where THIS run builds' ($src -match 'Get-LaneBuildRoot -Command') ''
    Check 'floor-lane scopes its leak set by that root' `
        ($src -match 'Split-LaneLeakByRoot -Candidates \$leakCandidates') ''
    Check 'floor-lane scopes only the shared test-binary names' `
        ($src -match '-Names \$script:CRASHDIAG_TEST_EXES') ''
    Check 'floor-lane asks the sweep ledger before its own sweep (T1432)' `
        ($src.IndexOf('Get-LaneSweepVictim') -gt 0 -and
            $src.IndexOf('Get-LaneSweepVictim') -lt $src.IndexOf('Invoke-LaneLeakSweep -Leaked')) ''
    Check 'every FAIL/CRASH exit site also carries SWEPT (T1432)' `
        (([regex]::Matches($src, "\`$r -in 'FAIL', 'CRASH'\)")).Count -eq 0 -and
            ([regex]::Matches($src, "\`$_ -in 'FAIL', 'CRASH' \}")).Count -eq 0 -and
            ([regex]::Matches($src, "\`$r -in 'FAIL', 'CRASH', 'SWEPT'\)")).Count -ge 3) ''
    Complete-TestBody  # T1039: the run reached the end of its body
}
finally {
    foreach ($p in $Started) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {}
    }
    # Anything the end-to-end arm started, whatever its pid.
    foreach ($p in @(Get-LaneTestProcess -ExeNames @($FixtureName, 'ghoztty-leakspin-fixture.exe'))) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {}
    }
    # Arm 17/18 run copies carrying the REAL test-binary name, so they are
    # matched by their path under this run's sandbox and never by name alone:
    # a real lane's ghostty-test.exe must not be touched by a cleanup.
    foreach ($p in @(Get-LaneTestProcess -ExeNames @('ghostty-test.exe'))) {
        if (-not $p.ExecutablePath) { continue }
        if (-not $p.ExecutablePath.StartsWith($Sandbox, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {}
    }
    Start-Sleep -Milliseconds 300
    if (Test-Path $Sandbox) { Remove-Item $Sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this harness been run against the sweep library as it now stands?".
# Added by T883: the `lane-leak-sweep` row has existed since T837 but nothing
# here ever wrote its stamp, so the row could only be satisfied by hand and read
# as permanently due after any edit. Red leaves the stamp alone, and so does a
# run that SKIPPED the stack arm - a box with no cdb never looked at the half it
# would be vouching for.
if ($script:Failures -eq 0 -and $script:Skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'scripts\guard-due.ps1') `
        update -Guard lane-leak-sweep -Repo $RepoRoot 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:Passes -Fail $script:Failures -Skipped $script:Skipped
