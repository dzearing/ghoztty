# cleanslate-audit acceptance (T351): one shared kill for the app under test and
# its sibling agent, and no private copies anywhere in the harness.
#
#   powershell -NoProfile -File test\win32\cleanslate-audit.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state: the subject is
# the HARNESS, so this reads .ps1 text - plus, in section D, one copy of cmd.exe
# it creates under temp\ and kills itself, so the wait loop is measured against a
# real process without a real Ghoztty ever being started or stopped.
#
# Why it exists. T248 hoisted the pre-fixture reset into lib\CleanSlate.ps1 and
# converted 19 scripts to it. By the time T351 looked, 133 scripts carried a
# private kill again, under six names (Kill-RepoInstances, Stop-TestProcs,
# Stop-RepoInstances, Stop-DebugGhoztty, Stop-AppOnly, Stop-RepoProcesses) and
# four different filters - and four of them had redefined `Stop-RepoGhoztty`
# itself, shadowing the shared one in the same process. A sweep alone would have
# put the count back to zero and left nothing standing between here and the next
# copy, which is exactly the history T248 already has.
#
# A: the analyzer catches the shapes it exists for, and only those shapes.
# B: the sweep - no acceptance script carries an unexplained ghoztty kill.
# C: the shared helper does what the copies were doing, on real processes.
# D: the kill WAITS for the processes to go, and says so when they do not -
#    and raises a victim's idle-priority threads so the wait is short (T4619).
# E: no script arms the real update applier at the repo build (T1272).
# F: loading the clean slate drops the inherited cmd PROMPT and IPC socket, in a
#    child process that starts with both set (T3357).
#
# `-TeethCheck` proves section B can go red at all: it synthesizes a violator no
# exemption covers and PASSES only if the assertion turns over. A green sweep
# whose red path nobody has seen is the same claim this script exists to
# distrust.
param([switch]$TeethCheck)

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer, and the dot-source is also what ARMS the run - a
# body that unwinds before `Complete-TestBody` may not print a pass, and the
# guard-stamping child below reads the same state and refuses to write.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

. (Join-Path $PSScriptRoot 'lib\CleanSlateAudit.ps1')

# The `@()` is load-bearing (PS 5.1): the analyzer's result unrolls, so without
# it a one-finding result arrives as a scalar whose `.Count` is $null and every
# assertion below silently passes.
function Findings($lines) { $r = @(Get-CleanSlateFindings -Text $lines); return , $r }
function KindsOf($lines) { return ((Findings $lines) | ForEach-Object { $_.Kind }) -join ',' }

# ============================================================================
"== A: the analyzer catches the shapes it exists for, and only those shapes"
# ============================================================================
# Fixtures are the literal text of the copies this task deleted, so they read as
# the code being judged rather than as regex trivia.

$appOnly = @(
    'function Kill-RepoInstances {',
    '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        Where-Object { $_.ExecutablePath -like (Join-Path $repo ''zig-out*'') } |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }',
    '    Start-Sleep -Milliseconds 500',
    '}')
Assert 'A1 the 30-copy app-only shape is a finding' ((KindsOf $appOnly) -eq 'private-kill')
Assert 'A2 the finding points at the query line' ((Findings $appOnly)[0].Line -eq 2)

$both = @(
    'function Stop-TestProcs {',
    '    foreach ($n in @(''ghoztty.exe'', ''ghoztty-agent.exe'')) {',
    '        Get-CimInstance Win32_Process -Filter "Name=''$n''" |',
    '            Where-Object { $_.ExecutablePath -eq $Exe } |',
    '            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }',
    '    }',
    '}')
Assert 'A3 the app+agent loop shape is a finding' ((KindsOf $both) -eq 'private-kill')

# T2053: a victim filter on `zig-out` in the COMMAND LINE takes every debug
# ghoztty on the box - the other loop lane's app included - and no exemption
# excuses it. This is agent-upgrade.ps1's old Stop-TestProcs, marker and all.
$crossLane = @(
    'function Stop-TestProcs {',
    '    foreach ($n in @(''ghoztty.exe'', ''ghoztty-agent%'')) {',
    '        # cleanslate-exempt: LIKE, because the image under test is ghoztty-agent.exe.bak',
    '        Get-CimInstance Win32_Process -Filter "Name LIKE ''$n''" |',
    '            Where-Object {',
    '                $_.CommandLine -like ''*zig-out*'' -or',
    '                $_.ExecutablePath -like "$script:TestProcRoot*"',
    '            } |',
    '            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }',
    '    }',
    '}')
Assert 'A10 a command-line zig-out kill is a cross-lane finding, exemption or not' ((KindsOf $crossLane) -eq 'cross-lane-kill')
$crossLaneBare = @(
    '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        Where-Object { $_.CommandLine -like ''*zig-out*'' } |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }')
Assert 'A11 and without a marker it is still cross-lane, not merely private' ((KindsOf $crossLaneBare) -eq 'cross-lane-kill')
# Counting by command line stays legal: only the KILL takes another lane's app.
$crossLaneCount = @(
    '    @(Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        Where-Object { $_.CommandLine -like ''*zig-out*'' }).Count')
Assert 'A12 a command-line zig-out COUNT is not a finding' ((Findings $crossLaneCount).Count -eq 0)

# The rule is about KILLS. Counting or inspecting processes is normal and stays
# silent - several scripts assert on pids they enumerate.
$enumerate = @(
    'function App-Pids {',
    '    return , @(Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        Where-Object { $_.ExecutablePath -eq $Exe } |',
    '        ForEach-Object { $_.ProcessId })',
    '}')
Assert 'A4 an enumeration is not a finding' ((Findings $enumerate).Count -eq 0)

# A kill of something that is not ours is this script's own litter, and local is
# where it belongs.
$litter = @(
    '    Get-CimInstance Win32_Process -Filter "Name=''remote-test-client.exe''" |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }')
Assert 'A5 a kill of a non-ghoztty process is not a finding' ((Findings $litter).Count -eq 0)

# The shared call itself, which is what every converted script now holds.
$shared = @(
    'function Kill-RepoInstances {',
    '    [void](Stop-RepoGhoztty -Exe $exe -AppOnly -SettleMs 500)',
    '}')
Assert 'A6 the shared call is not a finding' ((Findings $shared).Count -eq 0)

# The exemption, and its teeth: a marker with no reason is worse than no marker,
# because it reads as considered.
$exempt = @(
    'function Stop-TestProcs {',
    '    # cleanslate-exempt: matches the t549 fake agents by run marker, not path',
    '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty-agent.exe''" |',
    '        Where-Object { $_.CommandLine -like ''*t549*'' } |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }',
    '}')
Assert 'A7 an explained kill is exempt' ((Findings $exempt).Count -eq 0)

$blank = @(
    '    # cleanslate-exempt:',
    '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }')
Assert 'A8 a reasonless exemption is itself a finding' ((KindsOf $blank) -eq 'empty-exemption')

# Distance matters: a marker six lines up still governs, one further away does
# not - otherwise an exemption at the top of a file would excuse the whole file.
$faraway = @(
    '    # cleanslate-exempt: about something else entirely',
    '    $a = 1', '    $b = 2', '    $c = 3', '    $d = 4', '    $e = 5', '    $f = 6', '    $g = 7',
    '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
    '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }')
Assert 'A9 a distant exemption does not reach the kill' ((KindsOf $faraway) -eq 'private-kill')

# T1260: the other spelling. Get-Process names the image without `.exe`, and its
# objects carry `.Kill()` - update-real-msi.ps1 and update-graceful.ps1 both held
# exactly this while B2 read "0 files".
$dotKill = @(
    'function Stop-Installed {',
    '    foreach ($p in @(Get-Process -Name ghoztty, ''ghoztty-agent'' -ErrorAction SilentlyContinue)) {',
    '        try { $p.Kill() } catch {}',
    '    }',
    '}')
Assert 'A13 a Get-Process + .Kill() kill is a finding' ((KindsOf $dotKill) -eq 'private-kill')
# The same query one helper call removed, which is how Stop-ThrowawayInstances
# kills: the sweep has to follow it or a rename hides any kill.
$viaHelper = @(
    '    $names = @(''ghoztty'', ''ghoztty-agent'')',
    '    foreach ($p in @(Get-ThrowawayProcesses -InstallDir $InstallDir -Names $names)) {',
    '        try { $p.Kill() } catch {}',
    '    }')
Assert 'A14 a .Kill() through a Get-...Processes helper is a finding' ((KindsOf $viaHelper) -eq 'private-kill')
# Our own child's handle is not a ghoztty query: a timed-out +version is killed
# by the Process object Start-Process returned, and that stays legal.
$ownChild = @(
    '    $p = Start-Process $exe -ArgumentList ''+version'' -NoNewWindow -PassThru',
    '    if (-not $p.WaitForExit(15000)) {',
    '        try { $p.Kill() } catch {}',
    '    }')
Assert 'A15 killing a child this script started is not a finding' ((Findings $ownChild).Count -eq 0)
# A CIM query that names 'ghoztty' only to exclude it (the chooser scripts' litter
# kill) must stay silent: the bare-name form counts for Get-Process alone.
$litterExcl = @(
    '    foreach ($name in ($Names | Where-Object { $_ -notin @(''ghoztty'', ''ghoztty-agent'') })) {',
    '        Get-CimInstance Win32_Process -Filter "Name=''$name.exe''" | ForEach-Object {',
    '            try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {}',
    '        }',
    '    }')
Assert 'A16 a CIM litter kill that excludes ghoztty by name is not a finding' ((Findings $litterExcl).Count -eq 0)

# ============================================================================
"== B: the sweep - no acceptance script carries an unexplained ghoztty kill"
# ============================================================================
$scripts = @(Get-CleanSlateAuditScripts -Root $PSScriptRoot)
Assert "B1 the corpus is enumerated ($($scripts.Count) scripts)" ($scripts.Count -gt 100)

$violators = @()
foreach ($s in $scripts) {
    $found = @(Get-CleanSlateFindings -Text (Get-Content $s.FullName))
    if ($found.Count) {
        $violators += [pscustomobject]@{ File = $s.Name; Findings = $found }
    }
}
foreach ($v in $violators) {
    foreach ($f in $v.Findings) {
        "  ---> $($v.File):$($f.Line) [$($f.Kind)] $($f.Text)"
    }
}
Assert "B2 no script carries a private ghoztty kill ($($violators.Count) files)" ($violators.Count -eq 0)

# The shared kill must be reachable from every script that calls it: a converted
# script that forgot the dot-source fails at runtime, not here, and only on the
# path that kills.
$missing = @()
foreach ($s in $scripts) {
    $lines = Get-Content $s.FullName
    # A CALL, not a mention. Comments are dropped because two scripts explain in
    # prose why they keep a private kill; quoted spans are dropped because
    # launch-preflight-audit.ps1 carries the name in a match PATTERN and in a
    # synthesized fixture, and neither invokes anything.
    $calls = @($lines | Where-Object {
        $bare = $_ -replace "'[^']*'", '' -replace '"[^"]*"', ''
        $bare = ($bare -split '#')[0]
        $bare -match '\b(Stop-RepoGhoztty|Reset-GhozttyTestState)\b'
    })
    if (-not $calls.Count) { continue }
    # TestDesktop.ps1 and Isolation.ps1 pull BuildMode in, not CleanSlate; a
    # script that calls the kill must name CleanSlate itself.
    if (($lines -join "`n") -notmatch 'CleanSlate\.ps1') { $missing += $s.Name }
}
Assert "B3 every caller of the shared kill dot-sources it ($($missing -join ', '))" ($missing.Count -eq 0)

# The shape that made this worst: a script redefining the shared name, so the
# private body wins inside that process and the audit above cannot see it.
$shadow = @()
foreach ($s in $scripts) {
    if ((Get-Content $s.FullName -Raw) -match '(?m)^\s*function\s+(Stop-RepoGhoztty|Reset-GhozttyTestState)\b') {
        $shadow += $s.Name
    }
}
Assert "B4 nothing redefines the shared helpers ($($shadow -join ', '))" ($shadow.Count -eq 0)

if ($TeethCheck) {
    $fake = Join-Path $env:TEMP "cleanslate-teeth-$PID.ps1"
    @(
        'function Kill-RepoInstances {',
        '    Get-CimInstance Win32_Process -Filter "Name=''ghoztty.exe''" |',
        '        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }',
        '}') | Set-Content -Path $fake -Encoding UTF8
    $teeth = @(Get-CleanSlateFindings -Text (Get-Content $fake))
    Remove-Item $fake -Force -ErrorAction SilentlyContinue
    Assert 'B5 (teeth) a synthesized violator is caught' ($teeth.Count -eq 1)

    # T1260: and the .Kill() spelling, through the same file-read path the sweep uses.
    @(
        'function Stop-Installed {',
        '    foreach ($p in @(Get-Process -Name ''ghoztty'' -ErrorAction SilentlyContinue)) {',
        '        try { $p.Kill() } catch {}',
        '    }',
        '}') | Set-Content -Path $fake -Encoding UTF8
    $teeth = @(Get-CleanSlateFindings -Text (Get-Content $fake))
    Remove-Item $fake -Force -ErrorAction SilentlyContinue
    Assert 'B6 (teeth) a synthesized .Kill() violator is caught' ($teeth.Count -eq 1)
}

# ============================================================================
"== C: the shared helper does what the copies were doing, on real processes"
# ============================================================================
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

$exe = Join-Path $Repo 'zig-out\bin\ghoztty.exe'
Assert 'C1 the agent path is the exe''s sibling' `
    ((Get-GhozttyAgentPath -Exe $exe) -eq (Join-Path $Repo 'zig-out\bin\ghoztty-agent.exe'))

# The refusal that makes a mistyped -Exe harmless. This is the guarantee every
# private copy lacked: they filtered, they never refused.
$refused = $false
try { Stop-RepoGhoztty -Exe 'C:\Users\Someone\AppData\Local\Programs\Ghoztty\ghoztty.exe' -SettleMs 0 | Out-Null }
catch { $refused = $true }
Assert 'C2 an exe outside the repo is refused outright' $refused

$contradiction = $false
try { Stop-RepoGhoztty -Exe $exe -AppOnly -AgentOnly -SettleMs 0 | Out-Null }
catch { $contradiction = $true }
Assert 'C3 -AppOnly with -AgentOnly is a contradiction, not a silent no-op' $contradiction

# Both scopes the copies had, on the one function. Read off the command rather
# than exercised: this script kills nothing, and a run that took the repo's debug
# app down would be a side effect nobody asked an audit for.
$params = (Get-Command Stop-RepoGhoztty).Parameters
Assert 'C4 the shared kill offers the app-only scope the copies had' ($params.ContainsKey('AppOnly'))
Assert 'C5 and the agent-only scope agent-pipe needed' ($params.ContainsKey('AgentOnly'))
Assert 'C6 -SettleMs is a caller''s choice, not eight hardcoded sleeps' ($params.ContainsKey('SettleMs'))

# C7/C8 (T1168): the clean slate reaches the REGISTRY too. A run that is killed
# mid-way never reaches its own exit handler, so a leaked
# `HKCU\...\Run\GhozttyAgent-<instance>` startup program outlives it and every
# reboot after it - and the next run's reset is the only thing left that can
# finish the job. Read off the function rather than exercised: this script kills
# nothing and plants nothing, and test\win32\harness-process-leak.ps1 section R
# is where the sweep is on trial against real values.
$resetSrc = (Get-Command Reset-GhozttyTestState).Definition
Assert 'C7 the reset sweeps leaked agent autostart entries' `
    ($resetSrc -match 'Remove-LeakedAgentRunValue')
Assert 'C8 and reports how many it swept, so a silent no-op is visible' `
    ($resetSrc -match 'RunValuesSwept')

# ============================================================================
"== D: the kill WAITS for the processes to go, and says so when they do not"
# ============================================================================
# T688: the shared kill used to stop once, sleep ~500ms and return. When one
# process outlived the sleep, the caller's own launch found the pipe already
# owned, forwarded its new-window and exited - and the script then printed
# `SETUP FAIL: GUI died at launch`, which reads as a crash and is not one.
#
# The states that misread cannot be held on a real box (a -Force stop on a real
# process returns immediately), so D2/D3 drive the poll through the process
# QUERY seam: override `$script:CleanSlateProcQuery`, call, restore. D1 keeps a
# real process in the loop so the seam is not the only thing ever measured.
$fakeDir = Join-Path $Repo 'temp\t688-cleanslate'
$fakeExe = Join-Path $fakeDir 'ghoztty.exe'
New-Item -ItemType Directory -Force -Path $fakeDir | Out-Null
# cleanslate-exempt: cmd.exe under a repo scratch path, wearing our leaf name so
# the path-exact filter sees it. This script's own litter, created three lines up.
Copy-Item -Path (Join-Path $env:WINDIR 'System32\cmd.exe') -Destination $fakeExe -Force
# stderr: n/a - a copy of cmd.exe running ping, not the app under test; it has
# no std.log to lose and the assertion is about whether it is REAPED.
# persistence: n/a - same reason: cmd.exe wearing our leaf name has no session
# to restore, and the flag would not reach anything that reads it.
# isolation: none - cmd.exe wearing our leaf name binds no pipe, so no lane can join it (T1983).
$fake = Start-Process -FilePath $fakeExe -ArgumentList '/c', 'ping -n 30 127.0.0.1 > NUL' `
    -WindowStyle Hidden -PassThru
Start-Sleep -Milliseconds 400
Assert 'D1a a repo-path process wearing our name is seen' `
    ((Get-RepoGhozttyProcess -Paths @($fakeExe)).Count -ge 1)
# T4619: the GPU driver's idle-priority workers starved a killed app's exit for
# up to 10 s on a busy box, so the kill raises a victim's low threads back to
# NORMAL. D4a/D4b run the raise on a REAL thread: lower the fake's thread to
# IDLE, raise it, read the base priority back. (Negative control: before the
# raise the same read says 1, so D4b cannot pass on a thread that was never low.)
$fakeProc = [System.Diagnostics.Process]::GetProcessById($fake.Id)
$lowTid = $null
try { $th = $fakeProc.Threads[0]; $th.PriorityLevel = 'Idle'; $lowTid = $th.Id } catch { }
$fakeProc.Refresh()
$lowBefore = @($fakeProc.Threads | Where-Object { $_.Id -eq $lowTid } | ForEach-Object { $_.BasePriority })
$raised = Set-DyingProcessThreadPriority -ProcessId $fake.Id
$fakeProc.Refresh()
$lowAfter = @($fakeProc.Threads | Where-Object { $_.Id -eq $lowTid } | ForEach-Object { $_.BasePriority })
Assert "D4a a thread set to IDLE reads low before the raise ($lowBefore)" ($lowBefore.Count -eq 1 -and $lowBefore[0] -lt 8)
Assert "D4b and NORMAL after it, counted in the return ($raised raised, now $lowAfter)" `
    ($raised -ge 1 -and $lowAfter.Count -eq 1 -and $lowAfter[0] -eq 8)
$d1 = Stop-RepoGhoztty -Exe $fakeExe -AppOnly -SettleMs 0
Assert 'D1b the kill reports it stopped it' ($d1 -ge 1)
Assert 'D1c and it is gone by the time the kill returns' `
    ((Get-RepoGhozttyProcess -Paths @($fakeExe)).Count -eq 0)
if (-not $fake.HasExited) { Stop-Process -Id $fake.Id -Force -ErrorAction SilentlyContinue }
Remove-Item $fakeDir -Recurse -Force -ErrorAction SilentlyContinue

$saved = $script:CleanSlateProcQuery
$savedRaise = $script:CleanSlateRaiseDying
try {
    # D4c (T4619): the kill raises EVERY victim it stops, through the seam.
    $script:raisedPids = @()
    $script:CleanSlateRaiseDying = { param([int]$ProcessId) $script:raisedPids += $ProcessId; return 0 }
    $script:linger = [System.Diagnostics.Stopwatch]::StartNew()
    $script:CleanSlateProcQuery = {
        param([string[]]$Paths)
        if ($script:linger.ElapsedMilliseconds -lt 300) {
            return @([pscustomobject]@{ ProcessId = 999990; ExecutablePath = $Paths[0] })
        }
        return @()
    }
    [void](Stop-RepoGhoztty -Exe (Join-Path $Repo 'zig-out\bin\ghoztty.exe') -AppOnly -SettleMs 0 -TimeoutMs 3000)
    Assert "D4c the kill raised the victim it stopped ($($script:raisedPids -join ','))" ($script:raisedPids -contains 999990)
    $script:CleanSlateRaiseDying = $savedRaise

    # A survivor that outlasts the old 500ms sleep and then goes. The kill must
    # still be waiting when it does, and must not have returned at 500ms.
    $script:linger = [System.Diagnostics.Stopwatch]::StartNew()
    $script:CleanSlateProcQuery = {
        param([string[]]$Paths)
        if ($script:linger.ElapsedMilliseconds -lt 1200) {
            return @([pscustomobject]@{ ProcessId = 999991; ExecutablePath = $Paths[0] })
        }
        return @()
    }
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $d2 = Stop-RepoGhoztty -Exe (Join-Path $Repo 'zig-out\bin\ghoztty.exe') -AppOnly -SettleMs 0 -TimeoutMs 6000
    $waited = $clock.ElapsedMilliseconds
    Assert "D2a the kill waited for the survivor, not 500ms ($waited ms)" ($waited -ge 1000)
    Assert 'D2b and reported the stop once it took' ($d2 -ge 1)

    # A survivor that never goes. This is the misread's own state, and the point
    # of the task: it has to end the run loudly, naming who is still there.
    $script:CleanSlateProcQuery = {
        param([string[]]$Paths)
        return @([pscustomobject]@{ ProcessId = 999992; ExecutablePath = $Paths[0] })
    }
    $msg = $null
    try {
        Stop-RepoGhoztty -Exe (Join-Path $Repo 'zig-out\bin\ghoztty.exe') -AppOnly `
            -SettleMs 0 -TimeoutMs 400 -PollMs 50 | Out-Null
    } catch { $msg = $_.Exception.Message }
    Assert 'D3a a process that never goes throws instead of returning' ($null -ne $msg)
    Assert 'D3b and the message names the surviving pid' ($msg -match '999992')
    Assert 'D3c and says the box is not clean, not that the GUI died' `
        ($msg -match 'not clean')
} catch {
    # T1511: score the throw rather than unwinding past it to a green verdict.
    Assert "the run threw and did not finish: $($_.Exception.Message)" $false
    $_.ScriptStackTrace
} finally {
    $script:CleanSlateProcQuery = $saved
    $script:CleanSlateRaiseDying = $savedRaise
}

# ============================================================================
"== E: no script arms the update applier at the repo build (T1272)"
# ============================================================================
# T1268 and T1271 each found a harness handing the real applier zig-out\bin as
# its install directory; on a rejected package the applier renames ghoztty.exe
# aside and the rest of the turn has no build. lib\ApplierSandbox.ps1 is the
# fix, and this is what makes using it a rule rather than a comment.
function AKinds($lines) { return (@(Get-ApplierTargetFindings -Text $lines) | ForEach-Object { $_.Kind }) -join ',' }

$preT1268 = @(
    '$exe = Join-Path $repo ''zig-out\bin\ghoztty.exe''',
    '$env:GHOZTTY_UPDATE_APPLY = "$deadPid|$applyMsi|$exe"')
Assert 'E1 update-apply''s pre-T1268 shape (spec straight at the build) is a finding' ((AKinds $preT1268) -eq 'repo-build-target')
$oneHop = @(
    '$exe = Join-Path $repo ''zig-out\bin\ghoztty.exe''',
    '$installExe = $exe',
    '$env:GHOZTTY_UPDATE_APPLY = "$deadPid|$applyMsi|$installExe"')
Assert 'E2 and through a renaming variable' ((AKinds $oneHop) -eq 'repo-build-target')
$viaParam = @(
    'param(',
    '    [string]$Exe = ''D:\git\ghoztty\zig-out\bin\ghoztty.exe'',',
    '    [switch]$KeepScratch',
    ')',
    'function Start-Applier($tag, $spec) {',
    '    $env:GHOZTTY_UPDATE_APPLY = $spec',
    '}',
    '$appA = Start-Applier ''a'' "$(New-DeadPid)|$msiA|$Exe"')
Assert 'E3 update-failure-visible''s pre-T1271 shape (spec via a parameter) is a finding' ((AKinds $viaParam) -eq 'repo-build-target')
$sandboxed = @(
    '$exe = Join-Path $repo ''zig-out\bin\ghoztty.exe''',
    '$sandbox = New-ApplierSandbox -Exe $exe -Root $work',
    '$installExe = $sandbox.Exe',
    '$env:GHOZTTY_UPDATE_APPLY = "$deadPid|$applyMsi|$installExe"',
    '$env:GHOZTTY_UPDATE_APPLY = "$deadPid|$applyMsi|$($sandbox.Exe)"')
Assert 'E4 a sandbox copy is not a finding, though it was copied FROM the build' ((AKinds $sandboxed) -eq '')
$throwaway = @(
    '$installDir = Get-ThrowawayInstallDir -RealLocalAppData $realLocalAppData -Identity $Identity',
    '$testExe = Join-Path $installDir ''ghoztty.exe''',
    '$env:GHOZTTY_UPDATE_APPLY = "$($dead.Id)|$staged|$testExe"')
Assert 'E5 a throwaway product install is not a finding' ((AKinds $throwaway) -eq '')
$restore = @(
    '$savedApply = $env:GHOZTTY_UPDATE_APPLY',
    'if ($savedApply) { $env:GHOZTTY_UPDATE_APPLY = $savedApply }',
    '$env:GHOZTTY_UPDATE_APPLY = ''this is not a spec''')
Assert 'E6 a save/restore and a malformed-spec literal arm nothing' ((AKinds $restore) -eq '')
$untraced = @(
    '$target = Get-SomeDir',
    '$env:GHOZTTY_UPDATE_APPLY = "$p|$m|$target"')
Assert 'E7 a target traced to neither a scratch provider nor the build is a finding' ((AKinds $untraced) -eq 'untraced-target')
Assert 'E8 which a reasoned applier-target marker excuses' `
    ((AKinds (@('# applier-target: a dir this script created and owns') + $untraced)) -eq '')
Assert 'E9 and a reasonless one does not' ((AKinds (@('# applier-target:') + $untraced)) -eq 'empty-exemption')
Assert 'E10 no marker excuses the repo build' `
    ((AKinds (@('# applier-target: trust me') + $preT1268)) -eq 'repo-build-target')

$armers = @()
$applierViolators = @()
foreach ($s in $scripts) {
    $lines = Get-Content $s.FullName
    if (@($lines | Where-Object { $_ -notmatch '^\s*#' -and $_ -match 'GHOZTTY_UPDATE_APPLY[''"]?\s*=(?!=)' }).Count) {
        $armers += $s.Name
    }
    $found = @(Get-ApplierTargetFindings -Text $lines)
    foreach ($f in $found) { "  ---> $($s.Name):$($f.Line) [$($f.Kind)] $($f.Text)" }
    if ($found.Count) { $applierViolators += $s.Name }
}
# Four scripts arm it today; a sweep that found none would be judging nothing.
Assert "E11 the sweep sees the scripts that arm the applier ($($armers -join ', '))" ($armers.Count -ge 4)
Assert "E12 none of them aims it at anything but a scratch install ($($applierViolators -join ', '))" ($applierViolators.Count -eq 0)

if ($TeethCheck) {
    $fake = Join-Path $env:TEMP "applier-teeth-$PID.ps1"
    $preT1268 | Set-Content -Path $fake -Encoding UTF8
    $teeth = @(Get-ApplierTargetFindings -Text (Get-Content $fake))
    Remove-Item $fake -Force -ErrorAction SilentlyContinue
    Assert 'E13 (teeth) a synthesized repo-build arming is caught through the file-read path' `
        ($teeth.Count -eq 1 -and $teeth[0].Kind -eq 'repo-build-target')
}

# ============================================================================
"== F: loading the clean slate drops what a Ghoztty pane hands every script (T3357)"
# ============================================================================
# A script inherits its pane's environment. $GHOZTTY_IPC_SOCKET names the user's
# app (T118), and a cmd pane's PROMPT carries the T512 integration - OSC 7 - into
# every cmd.exe the script starts outside the app, so a "bare cmd.exe" fixture is
# not bare. Measured in a child process that starts with both set, exactly as a
# script launched from the loop's own cmd pane does. F1 is the control: without
# the dot-source the probe reads both back, so F2/F3 cannot pass on a probe that
# simply cannot see the variables.
$fProbe = Join-Path $env:TEMP "t3357-cleanslate-probe-$PID.ps1"
@'
param([switch]$Load, [string]$Lib)
if ($Load) { . $Lib }
"PROMPT=[$env:PROMPT]"
"SOCK=[$env:GHOZTTY_IPC_SOCKET]"
'@ | Set-Content -Path $fProbe -Encoding ASCII
$fSaved = @{ prompt = $env:PROMPT; sock = $env:GHOZTTY_IPC_SOCKET }
$fLib = Join-Path $PSScriptRoot 'lib\CleanSlate.ps1'
try {
    $env:PROMPT = '$E]133;A$E\$E]7;kitty-shell-cwd://localhost/$P$E\$P$G$E]133;I$E\'
    $env:GHOZTTY_IPC_SOCKET = '\\.\pipe\t3357-not-the-app-under-test'
    $fBare = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $fProbe 2>&1 | ForEach-Object { "$_" })
    $fLoad = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $fProbe -Load -Lib $fLib 2>&1 | ForEach-Object { "$_" })
} finally {
    $env:PROMPT = $fSaved.prompt
    $env:GHOZTTY_IPC_SOCKET = $fSaved.sock
    Remove-Item $fProbe -Force -ErrorAction SilentlyContinue
}
"  without the clean slate: $($fBare -join ' | ')"
"  with the clean slate:    $($fLoad -join ' | ')"
Assert 'F1 (control) a child that skips the clean slate inherits PROMPT and the socket' `
    ((($fBare -match '^PROMPT=\[.*kitty-shell-cwd.*\]$').Count -eq 1) -and (($fBare -match '^SOCK=\[\\\\\.\\pipe\\t3357').Count -eq 1))
Assert 'F2 the clean slate drops the inherited cmd integration PROMPT' (($fLoad -contains 'PROMPT=[]'))
Assert 'F3 the clean slate drops the inherited IPC socket' (($fLoad -contains 'SOCK=[]'))

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this sweep been run against the suite as it now stands?" - which is
# the whole point of putting a corpus rule behind a guard rather than a memory.
# NOT under -TeethCheck: that run writes a violator into $env:TEMP and scores the
# analyzer for finding it, so while it says nothing false about the suite, it also
# never observed a clean one and must not claim to have.
Complete-TestBody  # T1039: before the stamp, which is a child process reading this run's state
if ($script:failures -eq 0 -and -not $TeethCheck) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard cleanslate -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
