# T4119 acceptance: under the side-by-side install, what the app REGISTERS names
# the stable root launcher, never the app-<version> folder it is running from.
#
# WHY. The side-by-side layout (T4088) runs the app from
# <root>\app-<v>\ghoztty.exe behind a launcher at <root>\ghoztty.exe (T4117). A
# registration is a launch Windows performs LATER - a ghoztty:// click, the
# agent's Run entry at the next sign-in - after any number of updates, and
# app-<v> is the folder an update stops using and garbage collection (T4121)
# deletes. Before T4119 every registration site named the running image, so the
# first update after a side-by-side install would have left the link handler
# and the sign-in agent pointing at a folder on its way out.
#
# WHAT IT LAYS OUT. A sandbox root OUTSIDE the checkout (the location gates
# refuse build output, so a zig-out launch registers nothing to look at):
#
#     <root>\ghoztty.exe, ghoztty.com, ghoztty-agent.exe   the T4117 launcher
#     <root>\current.json                                   {"version":"9.9.9"}
#     <root>\app-9.9.9\ghoztty.exe, ghoztty.com, ghoztty-agent.exe   this build
#
# and launches <root>\app-9.9.9\ghoztty.exe directly, the image the launcher
# would have started.
#
# Sections:
#   A  WITH the root launchers: the agent's Run value names
#      <root>\ghoztty-agent.exe (A1), the ghoztty-debug:// handler names
#      <root>\ghoztty.exe (A2), and the agent the app SPAWNED is still this
#      build's own app-9.9.9\ghoztty-agent.exe (A3): a spawn wants the agent of
#      the same build, with no waiting launcher in front of it.
#   B  CONTROL, the root launchers removed: the same launch now names the
#      app-9.9.9 images (B1, B2). This proves the probe can see the other answer,
#      so a green A is not a blind read, and that a folder merely CALLED
#      app-<v> with no launcher above it keeps the path that works.
#
# ORACLE. Registry reads (the redirected Run key, HKCU\Software\Classes) and
# process image paths, never the app's log.
#
# isolation: debug build only. Run writes go to the private test key
# (Set-GhozttyTestIsolation, T2917); the handler written is the debug lineage's
# ghoztty-debug class (url-scheme.ps1 writes the same one), and its value from
# before the run is put back at the end. Other debug runs may write that class
# at the same moment (a parallel worker's launch), so the read accepts only a
# value naming this run's sandbox. Every process runs on the test desktop
# with its own LOCALAPPDATA.
#
#   powershell -NoProfile -File test\win32\sbs-registrations.ps1

param(
    [string]$Exe = '',
    [string]$AgentExe = '',
    [string]$LauncherExe = '',
    [string]$LauncherCom = ''
)

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'zig-out\bin'
if (-not $Exe) { $Exe = Join-Path $bin 'ghoztty.exe' }
if (-not $AgentExe) { $AgentExe = Join-Path $bin 'ghoztty-agent.exe' }
if (-not $LauncherExe) { $LauncherExe = Join-Path $bin 'ghoztty-launcher.exe' }
if (-not $LauncherCom) { $LauncherCom = Join-Path $bin 'ghoztty-launcher.com' }
$Com = Join-Path (Split-Path -Parent $Exe) 'ghoztty.com'

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
[void](Set-GhozttyTestAgentLineage -Tag 'sbsreg')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'sbsreg')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$ErrorActionPreference = 'Continue'
$script:failures = 0
$script:passes = 0

function Assert($name, $cond, $detail = '') {
    if ($cond) { $script:passes++; "  PASS $name" }
    else { $script:failures++; "  FAIL $name$(if ($detail) { " - $detail" })" }
}

foreach ($f in @($Exe, $Com, $AgentExe, $LauncherExe, $LauncherCom)) {
    if (-not (Test-Path $f)) {
        "  FAIL missing build output: $f (zig build -Dapp-runtime=win32 -Doptimize=Debug)"
        Write-TestVerdict -Pass 0 -Fail 1
        exit 1
    }
}

$runKey = Get-GhozttyRunKeyPath
Assert-RunKeyRedirected
$valueName = 'GhozttyAgent-debug'
if (Get-GhozttyAgentLineage) { $valueName = "GhozttyAgent-debug-$(Get-GhozttyAgentLineage)" }
$schemeKey = 'HKCU:\Software\Classes\ghoztty-debug\shell\open\command'

function Get-RunValue {
    try { (Get-ItemProperty -Path $runKey -Name $valueName -ErrorAction Stop).$valueName } catch { $null }
}
function Get-SchemeCommand {
    try { (Get-ItemProperty -Path $schemeKey -Name '(default)' -ErrorAction Stop).'(default)' } catch { $null }
}

$savedScheme = Get-SchemeCommand
$savedRun = Get-RunValue
$savedLocalAppData = $env:LOCALAPPDATA
$savedAutostart = $env:GHOZTTY_AGENT_AUTOSTART
$savedAgentBin = $env:GHOSTTY_LOCAL_AGENT_BIN

$work = Join-Path $env:TEMP "ghoztty-sbsreg-$PID"
$sbsRoot = Join-Path $work 'Ghoztty'
$appDir = Join-Path $sbsRoot 'app-9.9.9'
New-Item -ItemType Directory -Force $appDir | Out-Null
Copy-Item $Exe (Join-Path $appDir 'ghoztty.exe') -Force
Copy-Item $Com (Join-Path $appDir 'ghoztty.com') -Force
Copy-Item $AgentExe (Join-Path $appDir 'ghoztty-agent.exe') -Force
$glDir = Join-Path $bin 'gl'
if (Test-Path $glDir) { Copy-Item $glDir (Join-Path $appDir 'gl') -Recurse -Force }
[System.IO.File]::WriteAllText((Join-Path $sbsRoot 'current.json'), '{"version":"9.9.9"}')

function Install-Launchers {
    Copy-Item $LauncherExe (Join-Path $sbsRoot 'ghoztty.exe') -Force
    Copy-Item $LauncherCom (Join-Path $sbsRoot 'ghoztty.com') -Force
    Copy-Item $LauncherExe (Join-Path $sbsRoot 'ghoztty-agent.exe') -Force
}

function Stop-SandboxProcs {
    # cleanslate-exempt: the shared kill is path-exact and refuses an exe outside
    # the repo by design, and this harness's subject is a layout deliberately
    # placed outside it. Matched on THIS RUN's sandbox, so it never reaches
    # zig-out or an installed Ghoztty.
    $names = @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe')
    $mine = {
        foreach ($n in $names) {
            # cleanslate-exempt: the sandbox kill described above, scoped to $work
            Get-CimInstance Win32_Process -Filter "Name='$n'" |
                Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') }
        }
    }
    & $mine | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    # Wait until none of this run's processes is left (their images are about
    # to be deleted or replaced), bounded so a stuck one cannot hang the run.
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and @(& $mine).Count -gt 0) { Start-Sleep -Milliseconds 200 }
}

function Invoke-Launch($label) {
    Stop-SandboxProcs
    Remove-ItemProperty -Path $runKey -Name $valueName -ErrorAction SilentlyContinue
    # The default value cannot be removed by name, and other debug runs (a
    # parallel worker's zig-out launch) write the same class: blank it, then
    # accept only a value naming THIS run's sandbox.
    if (Test-Path $schemeKey) { Set-ItemProperty -Path $schemeKey -Name '(default)' -Value '' }
    $tmp = Join-Path $work "state-$label"
    New-Item -ItemType Directory -Force (Get-GhozttyAgentStateDir -Root $tmp) | Out-Null
    $env:LOCALAPPDATA = $tmp
    # persistence: on (default) - the Run value is written when the agent
    # connection engages, and this launch has its own empty LOCALAPPDATA.
    $p = Start-OnTestDesktop -Exe (Join-Path $appDir 'ghoztty.exe') -Arguments @("--title=t4119-$label")
    $run = $null; $scheme = $null; $agent = $null
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not $run) { $run = Get-RunValue }
        if (-not $scheme) {
            $v = Get-SchemeCommand
            if ($v -and $v.StartsWith("`"$work", 'OrdinalIgnoreCase')) { $scheme = $v }
        }
        if (-not $agent) {
            $agent = Get-CimInstance Win32_Process -Filter "Name='ghoztty-agent.exe'" |
                Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($work, 'OrdinalIgnoreCase') } |
                Select-Object -First 1
        }
        if ($run -and $scheme -and $agent) { break }
        Start-Sleep -Milliseconds 500
    }
    $env:LOCALAPPDATA = $savedLocalAppData
    return @{ Run = $run; Scheme = $scheme; Agent = $agent; Proc = $p }
}

$env:GHOZTTY_AGENT_AUTOSTART = 'gate'
Remove-Item env:GHOSTTY_LOCAL_AGENT_BIN -ErrorAction SilentlyContinue
$td = New-TestDesktop

try {
    # ------------------------------------------------------------------ A
    "A: side-by-side root WITH its launchers"
    Install-Launchers
    $a = Invoke-Launch 'a'
    "  run:    $($a.Run)"
    "  scheme: $($a.Scheme)"
    "  agent:  $(if ($a.Agent) { $a.Agent.ExecutablePath })"
    $rootAgent = Join-Path $sbsRoot 'ghoztty-agent.exe'
    $rootExe = Join-Path $sbsRoot 'ghoztty.exe'
    Assert 'A1 the agent Run value names the root launcher' (
        $null -ne $a.Run -and $a.Run -like "`"$rootAgent`" *"
    ) "got: $($a.Run)"
    Assert 'A2 the ghoztty-debug:// handler names the root launcher' (
        $a.Scheme -eq "`"$rootExe`" `"%1`""
    ) "got: $($a.Scheme)"
    Assert 'A3 the agent the app spawned is this build''s own app-9.9.9 image' (
        $null -ne $a.Agent -and $a.Agent.ExecutablePath -ieq (Join-Path $appDir 'ghoztty-agent.exe')
    ) "got: $(if ($a.Agent) { $a.Agent.ExecutablePath } else { 'no agent' })"

    # ------------------------------------------------------------------ B
    "B: CONTROL - the same root with the launchers removed"
    Stop-SandboxProcs
    foreach ($n in @('ghoztty.exe', 'ghoztty.com', 'ghoztty-agent.exe')) {
        Remove-Item (Join-Path $sbsRoot $n) -Force -ErrorAction SilentlyContinue
    }
    $b = Invoke-Launch 'b'
    "  run:    $($b.Run)"
    "  scheme: $($b.Scheme)"
    Assert 'B1 without a launcher the Run value names the app-9.9.9 agent' (
        $null -ne $b.Run -and $b.Run -like "`"$(Join-Path $appDir 'ghoztty-agent.exe')`" *"
    ) "got: $($b.Run)"
    Assert 'B2 without a launcher the handler names the app-9.9.9 exe' (
        $b.Scheme -eq "`"$(Join-Path $appDir 'ghoztty.exe')`" `"%1`""
    ) "got: $($b.Scheme)"
}
catch {
    # An unwind is a red run, never a quiet one that still reaches a verdict.
    "  FAIL the body ran to its end - $_"
    $script:failures++
}
finally {
    Stop-SandboxProcs
    Remove-TestDesktop | Out-Null
    Remove-ItemProperty -Path $runKey -Name $valueName -ErrorAction SilentlyContinue
    if ($null -ne $savedRun) { Set-ItemProperty -Path $runKey -Name $valueName -Value $savedRun }
    if ($null -ne $savedScheme) { Set-ItemProperty -Path $schemeKey -Name '(default)' -Value $savedScheme }
    $env:LOCALAPPDATA = $savedLocalAppData
    if ($null -ne $savedAutostart) { $env:GHOZTTY_AGENT_AUTOSTART = $savedAutostart }
    else { Remove-Item env:GHOZTTY_AGENT_AUTOSTART -ErrorAction SilentlyContinue }
    if ($null -ne $savedAgentBin) { $env:GHOSTTY_LOCAL_AGENT_BIN = $savedAgentBin }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}

Complete-TestBody
if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard sbs-registrations -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures
