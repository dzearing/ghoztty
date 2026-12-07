# T4159 acceptance: under the side-by-side install, every check that names the
# agent by its process picks the app-<v> agent, never the root launcher that
# waits in front of it - and ending the agent never leaves that launcher behind.
#
#   powershell -NoProfile -File test\win32\sbs-identity.ps1
#
# WHY. The T4117 launcher carries the product's own name and WAITS for the
# child it starts, so under the side-by-side layout two live processes are
# called ghoztty-agent.exe: <root>\ghoztty-agent.exe (the launcher the sign-in
# Run entry names) and <root>\app-<v>\ghoztty-agent.exe (the agent). A kill
# aimed at the agent that lands on the launcher instead orphans the agent with
# the single-instance guard still held; a kill that takes the agent must let the
# launcher go too, not leave it waiting for nothing.
#
# WHAT IT LAYS OUT. A sandbox root OUTSIDE the checkout:
#
#     <root>\ghoztty-agent.exe              the T4117 launcher
#     <root>\current.json                   {"version":"9.9.9"}
#     <root>\app-9.9.9\ghoztty-agent.exe    this build's agent
#
# Sections:
#   A  The agent started THROUGH the launcher, the way the Run entry starts it:
#      the launcher's one child is the app-9.9.9 image (A1, A2), with the
#      command line intact (A3), and the identities the kill paths read - the
#      heartbeat (single_instance takeover) and port.json
#      (LocalAgent.terminateAgent) - name that child, not the launcher (A4, A5).
#   B  A forced takeover through a SECOND launcher: the old agent is killed
#      (B1), its launcher exits on its own (B2), the new agent holds the
#      heartbeat (B3), and the new launcher is untouched (B4).
#   C  Ending the agent by its port.json pid, as the app's stale-agent restart
#      does: the launcher exits (C1) with the agent's exit code (C2).
#   D  THE GATE. A heartbeat that names the LAUNCHER's pid (a recycled or
#      forged record) and a forced challenger: the challenger refuses (D1) and
#      both the launcher and its agent are still running (D2, D3). Before T4159
#      the image check accepted the launcher by its name and killed it, leaving
#      the agent orphaned with the guard held. Section B is the positive
#      control: the same forced takeover against the agent's own pid kills.
#
# ORACLE. Process image paths and parentage (Win32_Process), the heartbeat and
# port.json files the agents write, and process exit codes - never a log line.
#
# isolation: none - this script never dials the app IPC endpoint. It runs agents
# it starts itself on a pipe it names, with LOCALAPPDATA and
# GHOZTTY_AGENT_INSTANCE redirected, so every guard name, heartbeat and state
# file is this run's own and the user's agents are unreachable by construction.
# Every process it kills is one it started (by pid) or one whose image lives in
# this run's sandbox.
param(
    [string]$AgentExe = (Join-Path $PSScriptRoot '..\..\zig-out\bin\ghoztty-agent.exe'),
    [string]$LauncherExe = (Join-Path $PSScriptRoot '..\..\zig-out\bin\ghoztty-launcher.exe')
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

$script:passes = 0
$script:failures = 0
function Assert([string]$name, [bool]$cond, [string]$detail = '') {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name$(if ($detail) { " - $detail" })" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

foreach ($f in @($AgentExe, $LauncherExe)) {
    if (-not (Test-Path $f)) {
        Write-TestAssertedNothing -Label 'SBS-IDENTITY' `
            -Reason "missing build output: $f (zig build -Dapp-runtime=win32 -Doptimize=Debug)"
    }
}
$AgentExe = (Resolve-Path $AgentExe).Path
$LauncherExe = (Resolve-Path $LauncherExe).Path
Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null

$savedLocalAppData = $env:LOCALAPPDATA
$savedInstance = $env:GHOZTTY_AGENT_INSTANCE
$savedHeartbeat = $env:GHOSTTY_AGENT_HEARTBEAT
$inst = 't4159' + ([guid]::NewGuid().ToString('N').Substring(0, 8))
$work = Join-Path $env:TEMP "ghoztty-sbsid-$inst"
$sbsRoot = Join-Path $work 'Ghoztty'
$appDir = Join-Path $sbsRoot 'app-9.9.9'
$rootLauncher = Join-Path $sbsRoot 'ghoztty-agent.exe'
$appAgent = Join-Path $appDir 'ghoztty-agent.exe'
$started = New-Object System.Collections.ArrayList

function Get-Proc([int]$procId) {
    if ($procId -le 0) { return $null }
    return Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue | Select-Object -First 1
}

function Test-Alive([int]$procId) {
    if ($procId -le 0) { return $false }
    return $null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue)
}

# The launcher's child running the app-<v> image, waited for.
function Wait-Child([int]$parentPid, [int]$timeoutMs = 15000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$parentPid" -ErrorAction SilentlyContinue |
            Where-Object { $_.ExecutablePath -ieq $appAgent })
        if ($kids.Count -gt 0) { return $kids }
        Start-Sleep -Milliseconds 200
    }
    return @()
}

function Wait-FileMatch([string]$path, [string]$pattern, [int]$timeoutMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if (Test-Path $path) {
            $t = [string](Get-Content $path -Raw -ErrorAction SilentlyContinue)
            if ($t -match $pattern) { return $true }
        }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

# Start the ROOT launcher with agent arguments, the heartbeat at $hb. Returns
# the Process with its handle cached (the PS Start-Process ExitCode trap).
function Start-ThroughLauncher([string]$tag, [string[]]$agentArgs, [string]$hb) {
    $env:GHOSTTY_AGENT_HEARTBEAT = $hb
    try {
        $p = Start-Process -FilePath $rootLauncher -PassThru -WindowStyle Hidden `
            -ArgumentList $agentArgs `
            -RedirectStandardOutput (Join-Path $work "$tag.out.txt") `
            -RedirectStandardError (Join-Path $work "$tag.err.txt")
    } finally { $env:GHOSTTY_AGENT_HEARTBEAT = $savedHeartbeat }
    $null = $p.Handle
    [void]$started.Add($p)
    return $p
}

function Stop-Sandbox {
    foreach ($p in $started) {
        if ($null -ne $p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
    @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') }) |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

try {
    New-Item -ItemType Directory -Force $appDir | Out-Null
    Copy-Item $AgentExe $appAgent -Force
    Copy-Item $LauncherExe $rootLauncher -Force
    [System.IO.File]::WriteAllText((Join-Path $sbsRoot 'current.json'), '{"version":"9.9.9"}')
    New-Item -ItemType Directory -Force (Join-Path $work 'ghoztty') | Out-Null
    $env:LOCALAPPDATA = $work
    $env:GHOZTTY_AGENT_INSTANCE = $inst
    $stateDir = Get-GhozttyAgentStateDir -Root $work -Instance $inst
    New-Item -ItemType Directory -Force $stateDir | Out-Null

    $pipe = '\\.\pipe\ghoztty-agent-' + $inst
    $portFile = Join-Path $stateDir 'port.json'
    $hb = Join-Path $work 'session.heartbeat'
    $agentArgs = @("--listen-pipe=$pipe", "--port-file=$portFile",
        "--sessions-file=$(Join-Path $stateDir 'sessions.json')", '--headless')

    # ---------------------------------------------------------------------
    Say '== A: the agent started through its root launcher'
    # ---------------------------------------------------------------------
    $l1 = Start-ThroughLauncher 'l1' $agentArgs $hb
    $kids = @(Wait-Child $l1.Id)
    $l1Proc = Get-Proc $l1.Id
    Assert 'A1 the launcher runs from the root image' ($l1Proc -and $l1Proc.ExecutablePath -ieq $rootLauncher) `
        "image '$($l1Proc.ExecutablePath)'"
    Assert 'A2 the launcher has exactly one child, the app-9.9.9 agent' ($kids.Count -eq 1) "children: $($kids.Count)"
    $a1 = if ($kids.Count -ge 1) { [int]$kids[0].ProcessId } else { 0 }
    Assert 'A3 the agent got the command line the launcher was given' (
        $kids.Count -ge 1 -and $kids[0].CommandLine -like "*--listen-pipe=$pipe*")
    Assert 'A4 the heartbeat names the agent, not the launcher' (
        $a1 -gt 0 -and (Wait-FileMatch $hb "^$a1\r?\nrole=listen-pipe" 15000))
    $portPid = 0
    if (Wait-FileMatch $portFile '"pid"\s*:\s*\d+' 15000) {
        try { $portPid = [int]((Get-Content $portFile -Raw | ConvertFrom-Json).pid) } catch { $portPid = 0 }
    }
    Assert 'A5 port.json names the agent, not the launcher' ($a1 -gt 0 -and $portPid -eq $a1) `
        "port.json pid $portPid, agent $a1, launcher $($l1.Id)"

    # ---------------------------------------------------------------------
    Say '== D: a heartbeat naming the LAUNCHER never gets the launcher killed'
    # ---------------------------------------------------------------------
    # Run before B so the agent under test is still A's. The forged file sits at
    # its own path: the live agent keeps rewriting its real heartbeat.
    $forged = Join-Path $work 'forged.heartbeat'
    [System.IO.File]::WriteAllText($forged, "$($l1.Id)`nrole=listen-pipe`n")
    $chal = Start-ThroughLauncher 'chal' ($agentArgs + @('--force-replace')) $forged
    $chalExited = $chal.WaitForExit(20000)
    Assert 'D1 the forced challenger refused and exited' $chalExited
    Assert 'D2 the launcher the forged heartbeat named is still running' (Test-Alive $l1.Id)
    Assert 'D3 its agent is still running' (Test-Alive $a1)

    # ---------------------------------------------------------------------
    Say '== B: a forced takeover kills the agent, and its launcher goes with it'
    # ---------------------------------------------------------------------
    $l2 = Start-ThroughLauncher 'l2' ($agentArgs + @('--force-replace')) $hb
    $kids2 = @(Wait-Child $l2.Id 20000)
    $a2 = if ($kids2.Count -ge 1) { [int]$kids2[0].ProcessId } else { 0 }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000 -and (Test-Alive $a1)) { Start-Sleep -Milliseconds 200 }
    Assert 'B1 the old agent was killed' (-not (Test-Alive $a1))
    Assert 'B2 the old launcher exited on its own (not left waiting)' ($l1.WaitForExit(10000))
    Assert 'B3 the new agent holds the heartbeat' (
        $a2 -gt 0 -and (Wait-FileMatch $hb "^$a2\r?\nrole=listen-pipe" 15000))
    Assert 'B4 the new launcher was not touched' (Test-Alive $l2.Id)

    # ---------------------------------------------------------------------
    Say '== C: ending the agent by its port.json pid ends its launcher'
    # ---------------------------------------------------------------------
    $portPid2 = 0
    if (Wait-FileMatch $portFile ('"pid"\s*:\s*' + $a2 + '\b') 15000) { $portPid2 = $a2 }
    $exitWant = $null
    if ($portPid2 -gt 0) {
        $victim = Get-Process -Id $portPid2 -ErrorAction SilentlyContinue
        if ($victim) {
            $null = $victim.Handle
            $victim.Kill()
            [void]$victim.WaitForExit(10000)
            $exitWant = $victim.ExitCode
        }
    }
    $l2Exited = $l2.WaitForExit(10000)
    Assert 'C1 the launcher exited once its agent was gone' ($portPid2 -gt 0 -and $l2Exited)
    Assert 'C2 the launcher exited with the agent''s exit code' (
        $l2Exited -and $null -ne $exitWant -and $l2.ExitCode -eq $exitWant) "agent $exitWant, launcher $($l2.ExitCode)"
    Complete-TestBody
}
finally {
    Stop-Sandbox
    $env:LOCALAPPDATA = $savedLocalAppData
    $env:GHOZTTY_AGENT_INSTANCE = $savedInstance
    $env:GHOSTTY_AGENT_HEARTBEAT = $savedHeartbeat
    # The sandbox images stay locked until their processes are gone.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') }).Count -gt 0) {
        Start-Sleep -Milliseconds 200
    }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

if ($script:failures -eq 0 -and $script:passes -gt 0) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard sbs-identity -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Pass $script:passes -Fail $script:failures -Label 'SBS-IDENTITY'
