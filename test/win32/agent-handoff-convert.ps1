# T4666 acceptance: the session manager follows the FIRST conversion from a flat
# install to a versioned one, without losing a shell.
#
# In the user's terms: the update that turns an old-style install (one folder of
# files) into a versioned one also updates the background process that keeps
# their terminals alive. Nothing closes, and nothing waits for the next update.
#
# WHAT WENT WRONG
#
# Both converters rename the RUNNING `<root>\ghoztty-agent.exe` aside and put the
# stable LAUNCHER at that name; the new build is `<root>\app-<v>\ghoztty-agent.exe`.
# The supervisor (src\remote\agent\handoff.zig) did not know the MSI converter's
# `.msi-old-<pid>` at all, so that agent never moved. It did know the portable
# converter's `.old-<pid>`, and took the file at the old name for the new build:
# it handed off THROUGH the launcher, which then lingered for the agent's life.
#
# WHAT THIS SCRIPT MEASURES - the real converters, a real older-stamped agent,
# live holder-backed shells. Never FORCE: the stamp comparison is part of it.
#
#   M. msi_migrate, app closed, one-second poll. A conversion that rolls back
#      leaves the old manager serving; one that stopped part way
#      (msi-migrate.pending) does too; once it is complete the manager moves
#      to the activated payload by itself.
#   P. portable_migrate, FIVE-MINUTE poll, so only the new app's pathless
#      HANDOFF request can be what moved it. The launcher is not in the chain.
#   L. portable_migrate over a session the agent owns directly (holders off).
#      It cannot be carried, so the old manager must go on serving it.
#
# The MSI converter runs with its msiexec seam, and with APPDATA pointing at a
# FILE, so placement fails at the Start-menu shortcut - after the launchers are
# in place and before any PATH or Apps and Features entry is written. That is
# the converter's own "stopped part way" state, and it means this script writes
# nothing outside its per-run folder. test\win32\msi-migrate.ps1 owns the real
# msiexec half.
#
# `-NegativeControl` inverts the two "it moved" arms and nothing else.
#
# Hermetic: a per-run LOCALAPPDATA and IPC endpoint, per-run copies of the
# agent, and only processes running from the per-run folder - or the exe under
# test - are ever stopped.
#
#   powershell -NoProfile -File test\win32\agent-handoff-convert.ps1
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:passes = 0
$script:failures = 0
$script:skipped = 0
function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

$bin = Split-Path -Parent $Exe
$Com = Join-Path $bin 'ghoztty.com'
$AgentExe = Join-Path $bin 'ghoztty-agent.exe'
$LauncherGui = Join-Path $bin 'ghoztty-launcher.exe'
$LauncherCon = Join-Path $bin 'ghoztty-launcher.com'
$Uninstaller = Join-Path $bin 'ghoztty-uninstall.exe'
foreach ($f in @($Exe, $Com, $AgentExe, $LauncherGui, $LauncherCon, $Uninstaller)) {
    if (-not (Test-Path $f)) {
        Write-TestAssertedNothing -Label 'AGENT-HANDOFF-CONVERT' -Reason "not found: $f (build with: zig build -Dapp-runtime=win32 -Doptimize=Debug)"
    }
}

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null
Assert-GhozttyIsolatedAgent -Exe $AgentExe | Out-Null
. (Join-Path $PSScriptRoot 'lib\PaneLiveness.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$root = Join-Path $env:TEMP "ghoztty-handoff-convert-$PID"
$tmp = Join-Path $root 'run'
$version = '9.9.9'
$productCode = '{0F6A1B2C-3D4E-5F60-7182-93A4B5C6D7E8}'  # never installed
$staleStamp = '20200101-1111111111'
$zip = Join-Path $root "Ghoztty-portable-$version-x64.zip"

$saved = @{}
foreach ($n in @('LOCALAPPDATA', 'GHOSTTY_LOCAL_AGENT_BIN', 'GHOZTTY_AGENT_PTY_HOLDER',
        'GHOZTTY_AGENT_HANDOFF_FORCE', 'GHOZTTY_AGENT_HANDOFF_INTERVAL_MS')) {
    $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process')
}
function Set-Env([string]$name, $value) { [Environment]::SetEnvironmentVariable($name, $value, 'Process') }

# --- processes: matched on ExecutablePath, never on a name alone ---------------
function Get-RunAgentProcs {
    return , @(Get-CimInstance Win32_Process -Filter "Name LIKE 'ghoztty-agent%'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$root\", 'OrdinalIgnoreCase') })
}
function Get-Managers {
    return , @((Get-RunAgentProcs) | Where-Object { $_.CommandLine -notmatch '--pty-host' })
}
function Get-TestApps {
    return , @(Get-CimInstance Win32_Process -Filter "Name='ghoztty.exe'" | Where-Object { $_.ExecutablePath -eq $Exe })
}
function Test-Alive([int]$procId) {
    return ($procId -gt 0) -and ($null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue))
}
function Stop-Apps {
    foreach ($p in (Get-TestApps)) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
        Wait-Process -Id $p.ProcessId -Timeout 10 -ErrorAction SilentlyContinue
    }
}
function Stop-Everything {
    Stop-Apps
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline) {
        $left = Get-RunAgentProcs
        if ($left.Count -eq 0) { return }
        foreach ($p in $left) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 300
    }
}

# --- CLI, on the test desktop --------------------------------------------------
function Out-Text([string]$f) { if (Test-Path $f) { return [string](Get-Content $f -Raw) } return '' }
function Invoke-Cli([string[]]$argv, [int]$timeoutSec = 15) {
    $r = Invoke-OnTestDesktop -Exe $Exe -Arguments $argv -TimeoutSec $timeoutSec
    if ($r.TimedOut -or $r.ExitCode -ne 0) { return '' }
    return [string]$r.Output
}
function Get-Json([string[]]$argv) {
    try { return ((Invoke-Cli $argv) | ConvertFrom-Json) } catch { return $null }
}
function Get-AgentReport { return (Get-Json @('+sessions', '--agent', '--json')) }
function Get-AliveSessions {
    return , @((Get-Json @('+sessions', '--json')) | ForEach-Object { $_ } | Where-Object { $_ -and $_.alive -eq $true })
}
# Retried with a fresh token: a probe typed while the app is swapping panes in
# place after a handoff is typed into a surface about to go (agent-handoff.ps1).
function Test-PaneAnswers([string]$target, [string]$tag) {
    for ($i = 1; $i -le 4; $i++) {
        if (Test-PaneLive -Exe $Exe -Target $target -Tmp $tmp -Tag "$tag$i" -TimeoutSec 20) { return $true }
    }
    return $false
}

# Start the app and wait for it to answer with a live agent-backed pane.
function Start-App([string]$title, [string]$log) {
    # persistence: on - a case's second start restores its first one's sessions;
    # every case has a LOCALAPPDATA of its own.
    [void](Start-OnTestDesktop -Exe $Exe -Arguments @("--title=$title", '--window-width=100', '--window-height=30') -StdErr $log)
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        if ((Invoke-Cli @('+list', '--json') 10) -match '\S') { return $true }
        Start-Sleep -Milliseconds 400
    }
    return $false
}

# A flat install: one older-stamped agent at <case>\ghoztty-agent.exe, hosting
# a named pane. Returns what the case compares against afterwards.
function Start-FlatCase([string]$name, [string]$intervalMs, $holderFlag) {
    Stop-Everything
    $dir = Join-Path $root $name
    New-Item -ItemType Directory -Force $dir, (Join-Path $root "state-$name") | Out-Null
    $flat = Join-Path $dir 'ghoztty-agent.exe'
    Copy-Item -LiteralPath $staleAgent -Destination $flat -ErrorAction Stop
    Set-Env 'LOCALAPPDATA' (Join-Path $root "state-$name")
    Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $flat
    Set-Env 'GHOZTTY_AGENT_HANDOFF_INTERVAL_MS' $intervalMs
    Set-Env 'GHOZTTY_AGENT_PTY_HOLDER' $holderFlag

    $pane = "t4666$name"
    $up = Start-App "t4666-$name-old" (Join-Path $tmp "$name-old.log")
    [void](Invoke-Cli @('+new-window', "--name=$pane") 20)
    $live = $up -and (Test-PaneAnswers $pane "$name-a")
    $report = Get-AgentReport
    $managerPid = [int]$report.agent_pid
    $manager = @((Get-Managers) | Where-Object { $_.ProcessId -eq $managerPid })
    Assert "${name}1 a live pane is hosted by the older flat agent (pid $managerPid, $($report.running))" (
        $live -and $manager.Count -eq 1 -and $manager[0].ExecutablePath -eq $flat -and $report.running -eq $staleStamp)
    $stateDir = Get-GhozttyAgentStateDir -Root $env:LOCALAPPDATA -Exe $Exe
    return [pscustomobject]@{
        Name = $name; Dir = $dir; Flat = $flat; Pane = $pane; Pid = $managerPid
        Handoff = [string]$report.handoff
        Sessions = (Get-AliveSessions)
        Log = (Join-Path $stateDir 'agent.log')
        Payload = (Join-Path $dir "app-$version\ghoztty-agent.exe")
    }
}

# Run a converter's Debug entry to completion. Returns its verdict line.
function Invoke-Converter([string]$name, [string]$spec, $forceCode, $appData) {
    $savedAppData = $env:APPDATA
    try {
        Set-Env $name $spec
        Set-Env 'GHOZTTY_MSI_MIGRATE_FORCE_CODE' $forceCode
        if ($appData) { Set-Env 'APPDATA' $appData }
        # persistence: n/a - the converter entry only, never the terminal (no window to restore).
        $r = Invoke-OnTestDesktop -Exe $Com -TimeoutSec 60
        if ($r.TimedOut) { return 'TIMED OUT' }
    } finally {
        Set-Env $name $null
        Set-Env 'GHOZTTY_MSI_MIGRATE_FORCE_CODE' $null
        Set-Env 'APPDATA' $savedAppData
    }
    return [string]($r.Output -split "`r?`n" | Where-Object { $_ -match ' MIGRATE (OK|FAILED|MALFORMED)' } | Select-Object -Last 1)
}

# The old manager is the only one, and it is still the one answering.
function Test-StillServing($case) {
    $others = @((Get-Managers) | Where-Object { [int]$_.ProcessId -ne $case.Pid })
    return (Test-Alive $case.Pid) -and $others.Count -eq 0 -and ([int](Get-AgentReport).agent_pid -eq $case.Pid)
}

# Wait for another manager to answer and the old one to be gone, then assert
# WHO took over and that every shell is the process it was.
function Assert-Moved($case, [int]$timeoutSec) {
    $n = $case.Name
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $now = 0
    while ($clock.Elapsed.TotalSeconds -lt $timeoutSec) {
        $now = [int](Get-AgentReport).agent_pid
        if ($now -gt 0 -and $now -ne $case.Pid -and -not (Test-Alive $case.Pid)) { break }
        Start-Sleep -Milliseconds 300
    }
    $moved = $now -gt 0 -and $now -ne $case.Pid -and -not (Test-Alive $case.Pid)
    Assert "${n}5 the manager replaced itself ($($case.Pid) -> $now in $([math]::Round($clock.Elapsed.TotalSeconds, 1))s)" ($moved -ne [bool]$NegativeControl)
    if (-not $moved) { return $false }

    $managers = Get-Managers
    $serving = @($managers | Where-Object { [int]$_.ProcessId -eq $now })
    Assert "${n}6 the successor is the activated payload, started by the old manager" (
        $serving.Count -eq 1 -and $serving[0].ExecutablePath -eq $case.Payload -and
        $serving[0].CommandLine -match '--handoff-successor=' -and
        (Out-Text $case.Log) -match " $($case.Pid) .*handoff: successor pid $now .* is taking over")
    # The launcher at the old name waits on whatever it starts, so a handoff
    # through it shows up as a second manager process for the agent's life.
    Assert "${n}7 no launcher is in the chain ($($managers.Count) manager process(es))" (
        $managers.Count -eq 1 -and [int]$serving[0].ParentProcessId -ne 0 -and
        @($managers | Where-Object { $_.ExecutablePath -eq $case.Flat }).Count -eq 0)
    $live = Get-AliveSessions
    $kept = @($case.Sessions | Where-Object {
            $was = $_
            (Test-Alive ([int]$was.pid)) -and @($live | Where-Object { $_.id -eq $was.id -and $_.pid -eq $was.pid }).Count -eq 1
        })
    Assert "${n}8 every session kept its id and its shell pid ($($kept.Count) of $($case.Sessions.Count))" (
        $case.Sessions.Count -ge 1 -and $kept.Count -eq $case.Sessions.Count)
    return $true
}

try {
    New-Item -ItemType Directory -Force $tmp | Out-Null

    # An older-stamped twin of this tree's agent, built before LOCALAPPDATA moves.
    $twin = Join-Path $root 'stale'
    $staleAgent = Join-Path $twin 'bin\ghoztty-agent.exe'
    $cache = $env:ZIG_GLOBAL_CACHE_DIR
    Push-Location $repo
    try {
        Set-Env 'ZIG_GLOBAL_CACHE_DIR' (Join-Path ([IO.Path]::GetPathRoot($repo)) 'zig-global-cache')
        & zig build agent -Dapp-runtime=win32 -Doptimize=Debug "-Dagent-version=$staleStamp" --prefix $twin
        if ($LASTEXITCODE -ne 0) { throw "older Debug agent build failed: $LASTEXITCODE" }
    } finally {
        Pop-Location
        Set-Env 'ZIG_GLOBAL_CACHE_DIR' $cache
    }
    Assert-GhozttyIsolatedAgent -Exe $staleAgent | Out-Null

    # The release. Nothing here starts its ghoztty.exe, so the small launcher
    # stands in for it; the agent and the root images are the real ones.
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $za = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $entries = [ordered]@{
            'ghoztty.exe' = $LauncherGui; 'ghoztty.com' = $LauncherCon; 'ghoztty-agent.exe' = $AgentExe
            'ghoztty-launcher.exe' = $LauncherGui; 'ghoztty-launcher.com' = $LauncherCon; 'ghoztty-uninstall.exe' = $Uninstaller
        }
        foreach ($k in $entries.Keys) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $entries[$k], "Ghoztty/$k", [IO.Compression.CompressionLevel]::Fastest)
        }
    } finally { $za.Dispose() }
    $notAFolder = Join-Path $root 'appdata-is-a-file'
    [IO.File]::WriteAllText($notAFolder, '')

    Set-Env 'GHOZTTY_AGENT_HANDOFF_FORCE' $null
    Set-Env 'LOCALAPPDATA' (Join-Path $root 'state-boot')
    New-Item -ItemType Directory -Force $env:LOCALAPPDATA | Out-Null
    . (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
    [void](Set-GhozttyTestIsolation -Tag 'hndofcv')
    Assert-GhozttyPrivateEndpoint -Exe $Exe
    . (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
    $td = New-TestDesktop

    # ========================================================================
    Say '== M: the MSI converter, app closed, one-second poll'
    # ========================================================================
    $m = Start-FlatCase 'M' '1000' $null
    Assert-GhozttyIsolated -Exe $Exe
    Assert "M2 its sessions can be carried across ($($m.Handoff))" ($m.Handoff -eq 'ready')
    Stop-Apps
    $spec = "$($m.Dir)|$zip|$version|$productCode"

    $out = Invoke-Converter 'GHOZTTY_MSI_MIGRATE' $spec '1602' $notAFolder
    # settle: nothing may happen - three of the old manager's one-second polls pass
    Start-Sleep -Seconds 3
    Assert "M3 a conversion that rolled back leaves the old manager serving ($($out.Trim()))" (
        $out -match 'FAILED MsiexecFailed' -and -not (Test-Path (Join-Path $m.Dir 'current.json')) -and (Test-StillServing $m))

    $out = Invoke-Converter 'GHOZTTY_MSI_MIGRATE' $spec '0' $notAFolder
    $pending = Join-Path $m.Dir 'msi-migrate.pending'
    $aside = @(Get-ChildItem $m.Dir -Filter 'ghoztty-agent.exe.msi-old-*')
    # settle: nothing may happen - four of the old manager's one-second polls pass
    Start-Sleep -Seconds 4
    Assert "M4 a conversion still being finished leaves it serving too ($($out.Trim()), $($aside.Count) moved aside)" (
        $out -match 'FAILED PlaceFailed' -and $aside.Count -eq 1 -and (Test-Path $pending) -and
        (Get-FileHash $m.Flat).Hash -eq (Get-FileHash $LauncherGui).Hash -and (Test-StillServing $m))

    # What the next start does once the root is fully placed (finishAtStart).
    Remove-Item -LiteralPath $pending -Force -ErrorAction Stop
    if (Assert-Moved $m 30) {
        Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $m.Payload
        [void](Start-App 't4666-M-new' (Join-Path $tmp 'M-new.log'))
        Assert 'M9 the restored pane answers fresh input' (Test-PaneAnswers $m.Pane 'M-b')
    }

    # ========================================================================
    Say '== P: the portable converter, five-minute poll, the new app asks'
    # ========================================================================
    $p = Start-FlatCase 'P' '300000' $null
    Assert "P2 its sessions can be carried across ($($p.Handoff))" ($p.Handoff -eq 'ready')
    Stop-Apps
    $out = Invoke-Converter 'GHOZTTY_PORTABLE_MIGRATE' "$($p.Dir)|$zip|$version" $null $null
    $aside = @(Get-ChildItem $p.Dir -Filter 'ghoztty-agent.exe.old-*')
    Assert "P3 the folder was converted under the running manager ($($out.Trim()))" (
        $out -match 'MIGRATE OK' -and $aside.Count -eq 1 -and (Get-FileHash $p.Flat).Hash -eq (Get-FileHash $LauncherGui).Hash)
    # settle: nothing may happen - its poll is five minutes and no app has asked
    Start-Sleep -Seconds 2
    Assert 'P4 nothing moved before an app asked' (Test-StillServing $p)
    Set-Env 'GHOSTTY_LOCAL_AGENT_BIN' $p.Payload
    $logP = Join-Path $tmp 'P-new.log'
    [void](Start-App 't4666-P-new' $logP)
    if (Assert-Moved $p 60) {
        Assert 'P9 the restored pane answers fresh input' (Test-PaneAnswers $p.Pane 'P-b')
        Assert 'P10 the app never called the handoff overdue' (
            (Out-Text $logP) -match 'agent upgrade check: stale' -and (Out-Text $logP) -notmatch 'handoff overdue')
    }

    # ========================================================================
    Say '== L: a shell the agent owns directly holds the conversion back'
    # ========================================================================
    $l = Start-FlatCase 'L' '1000' '0'
    Assert "L2 its session cannot be carried across ($($l.Handoff))" ($l.Handoff -eq 'draining')
    $out = Invoke-Converter 'GHOZTTY_PORTABLE_MIGRATE' "$($l.Dir)|$zip|$version" $null $null
    # settle: nothing may happen - four of the old manager's one-second polls pass
    Start-Sleep -Seconds 4
    Assert "L3 the folder was converted and the old manager still serves ($($out.Trim()))" (
        $out -match 'MIGRATE OK' -and (Test-StillServing $l))
    Assert 'L4 it is waiting for that shell, by name' (
        (Out-Text $l.Log) -match " $($l.Pid) .*the handoff is waiting: [1-9]")
    Assert 'L5 the pane still answers' (Test-PaneAnswers $l.Pane 'L-b')

    Complete-TestBody
} finally {
    Stop-Everything
    if ($td) { Remove-TestDesktop | Out-Null }
    foreach ($n in $saved.Keys) { Set-Env $n $saved[$n] }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

# --- stamp (T783) -----------------------------------------------------------
if ($script:failures -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard agent-handoff-convert -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

Write-TestVerdict -Label 'AGENT-HANDOFF-CONVERT' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
