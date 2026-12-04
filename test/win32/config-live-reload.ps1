# T4071 acceptance: an edit to the config file made OUTSIDE the app is obeyed
# by the running app, and `auto-update = off` above all.
#
# The defect (user report, 2026-12-03): "I turned off Ghoztty auto update on a
# machine and it still updated itself." The running process only re-read its
# config when asked from inside (the Settings window, the reload keybind,
# `ghoztty +reload`), so an editor's save left it on `download`, and the hourly
# check went on fetching and staging releases.
#
# Sections:
#   A  positive control: under `auto-update = download` the check runs and
#      stages the offered package
#   B  an in-place edit to `auto-update = off` reloads the config on its own
#      (file watch), the policy change is logged, the staged package is
#      named as no longer installing itself, and later checks are refused
#   C  an atomic save (temp file renamed over the config) is seen too
#   D  rewriting identical bytes reloads nothing (content, not timestamps)
#   E  with the watch switched off (GHOZTTY_CONFIG_WATCH=0, Debug seam) the
#      pre-check re-read still catches the edit before the next update check
#
# Off the user's screen (background test desktop) and away from their state
# (Set-GhozttyTestIsolation + a private XDG_CONFIG_HOME). The feed is a file://
# JSON offering win-v9.9.9 with a fake package; nothing installs, because a
# Debug build never auto-installs without GHOZTTY_UPDATE_AUTO_APPLY=1.
#
# -NegativeControl switches the watch off in section B, which MUST go red.
#
#   powershell -NoProfile -File test\win32\config-live-reload.ps1
param(
    [string]$Exe,
    [switch]$NegativeControl
)
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not $Exe) { $Exe = Join-Path $repo 'zig-out\bin\ghoztty.exe' }
if (-not (Test-Path $Exe)) { Write-Host "SETUP FAIL: $Exe missing (zig build first)"; exit 1 }

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$env:GHOZTTY_NO_STARTUP_ESCAPE = '1'
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
[void](Set-GhozttyTestIsolation -Tag 't4071')
Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null

$script:pass = 0
$script:fail = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# ------------------------------------------------------------------ fixtures
$work = Join-Path $env:TEMP "ghoztty-t4071-$PID"
Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null

$cfgHome = Join-Path $work 'xdg'
$cfgDir = Join-Path $cfgHome 'ghostty'
New-Item -ItemType Directory -Force $cfgDir | Out-Null
# A Debug build layers its own file over the shared one; that is the one it
# reads last, so that is the one edited here.
$cfgFile = Join-Path $cfgDir 'config-debug.ghostty'

$assetDir = Join-Path $work 'download\win-v9.9.9'
New-Item -ItemType Directory -Force $assetDir | Out-Null
$msiPath = Join-Path $assetDir 'Ghoztty-9.9.9-x64.msi'
$bytes = New-Object byte[] 8192
[Array]::Copy([byte[]](0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1), $bytes, 8)
[IO.File]::WriteAllBytes($msiPath, $bytes)
$msiUrl = 'file:///' + ($msiPath -replace '\\', '/')
$feedPath = Join-Path $work 'feed.json'
[IO.File]::WriteAllText($feedPath, '[{"tag_name":"win-v9.9.9","assets":[{"browser_download_url":"' + $msiUrl + '"}]}]')
$feedUrl = 'file:///' + ($feedPath -replace '\\', '/')

function Reset-UpdateState {
    foreach ($f in @('ghoztty\update-offer-debug.txt', 'ghoztty\update-auto-apply-debug.txt', 'ghoztty\update_check_at')) {
        Remove-Item (Join-Path $env:LOCALAPPDATA $f) -Force -ErrorAction SilentlyContinue
    }
    $staging = Join-Path $env:LOCALAPPDATA 'ghoztty\updates-debug'
    if (Test-Path $staging) { Remove-Item -Recurse -Force $staging -ErrorAction SilentlyContinue }
}

function Write-Config([string]$Text) {
    # No BOM, LF endings: what an editor writes.
    [IO.File]::WriteAllText($cfgFile, $Text, (New-Object Text.UTF8Encoding $false))
}

function Get-Log([string]$Path) {
    if (Test-Path $Path) { [string](Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue) } else { '' }
}
function Wait-Log([string]$Path, [string]$Pattern, [int]$TimeoutMs = 15000) {
    for ($t = 0; $t -lt $TimeoutMs; $t += 200) {
        if ((Get-Log $Path) -match $Pattern) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}
function Count-Log([string]$Path, [string]$Pattern) {
    return ([regex]::Matches((Get-Log $Path), $Pattern)).Count
}

# Launch with the test feed and a fast re-check, plus any extra env.
function Start-App([string]$Label, [hashtable]$Env = @{}) {
    $errFile = Join-Path $work "$Label.err.txt"
    Remove-Item $errFile -ErrorAction SilentlyContinue
    $all = @{
        XDG_CONFIG_HOME           = $cfgHome
        GHOZTTY_UPDATE_URL        = $feedUrl
        GHOZTTY_UPDATE_RECHECK_MS = '1500'
        GHOZTTY_CONFIG_WATCH      = $null
    }
    foreach ($k in $Env.Keys) { $all[$k] = $Env[$k] }
    $saved = @{}
    foreach ($k in $all.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, $all[$k], 'Process')
    }
    try {
        $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false') -StdErr $errFile
    } finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
    }
    return [pscustomobject]@{ Process = $app.Process; Log = $errFile }
}
function Stop-App($app) {
    try { if (-not $app.Process.HasExited) { $app.Process.Kill(); [void]$app.Process.WaitForExit(5000) } } catch {}
}

$checkRan = 'update check: win-v9\.9\.9 already offered|update available'
$disabled = 'update check disabled \(auto-update = off\)'

$td = New-TestDesktop
try {
    # -- A/B/C/D: the watch ------------------------------------------------
    Reset-UpdateState
    Write-Config "auto-update = download`n"
    $abEnv = @{}
    if ($NegativeControl) { $abEnv['GHOZTTY_CONFIG_WATCH'] = '0'; $abEnv['GHOZTTY_UPDATE_RECHECK_MS'] = '600000' }
    $app = Start-App -Label 'watch' -Env $abEnv
    $log = $app.Log

    Assert (Wait-Log $log 'update staged for win-v9\.9\.9' 20000) 'A: under auto-update = download the check ran and staged the package'
    Assert ((Wait-Log $log 'config watch armed: [1-9]\d* of \d+ file' 5000) -or $NegativeControl) 'A: the config files are being watched'
    # A second check, so "checks keep running" is observed, not assumed.
    Assert (Wait-Log $log 'win-v9\.9\.9 already offered' 10000) 'A: the periodic re-check is running'

    # B: in-place edit to off, nothing else.
    $t0 = Get-Date
    Write-Config "auto-update = off`n"
    $sawReload = Wait-Log $log 'config file changed on disk; reloading \(trigger=file watch\)' 5000
    $elapsed = [int]((Get-Date) - $t0).TotalMilliseconds
    Assert $sawReload "B: an outside edit reloaded the config by itself (file watch, ${elapsed}ms)"
    Assert (Wait-Log $log 'auto-update policy re-read: off \(was download\)' 3000) 'B: the policy change was logged'
    Assert (Wait-Log $log 'auto-update is now off: the staged win-v9\.9\.9 will not install automatically' 1000) 'B: the staged package was named as no longer installing itself'
    Assert (Wait-Log $log $disabled 6000) 'B: the next periodic check was refused'
    $checksAtOff = Count-Log $log $checkRan
    # settle: an absence window - two more 1.5 s re-check ticks must pass with no check run
    Start-Sleep -Milliseconds 4000
    Assert ((Count-Log $log $checkRan) -eq $checksAtOff) "B: no update check ran after auto-update was turned off ($checksAtOff before, $(Count-Log $log $checkRan) after)"

    # C: an atomic save - write a temp file, rename it over the config.
    $tmp = Join-Path $cfgDir 'config-debug.ghostty.tmp'
    [IO.File]::WriteAllText($tmp, "auto-update = check`n", (New-Object Text.UTF8Encoding $false))
    Move-Item -LiteralPath $tmp -Destination $cfgFile -Force
    Assert (Wait-Log $log 'auto-update policy re-read: notify \(was off\)' 5000) 'C: an atomic save (rename over the file) was picked up'

    # D: identical bytes again - no new reload.
    # settle: let section C's notifications drain so they are not counted against D
    Start-Sleep -Milliseconds 1000
    $reloads = Count-Log $log 'config file changed on disk; reloading'
    Write-Config "auto-update = check`n"
    # settle: an absence window - well past the 300 ms debounce, no reload may follow
    Start-Sleep -Milliseconds 2000
    Assert ((Count-Log $log 'config file changed on disk; reloading') -eq $reloads) "D: rewriting the same bytes reloaded nothing ($reloads reload(s))"

    Stop-App $app

    # -- E: the backstop, with no watch at all -----------------------------
    Reset-UpdateState
    Write-Config "auto-update = download`n"
    $app = Start-App -Label 'backstop' -Env @{ GHOZTTY_CONFIG_WATCH = '0' }
    $log = $app.Log
    Assert (Wait-Log $log 'config watch: off \(GHOZTTY_CONFIG_WATCH=0\)' 10000) 'E: the watch is off for this run'
    Assert (Wait-Log $log 'update staged for win-v9\.9\.9' 20000) 'E: the first check staged the package'
    Write-Config "auto-update = off`n"
    Assert (Wait-Log $log 'config file changed on disk; reloading \(trigger=before update check\)' 6000) 'E: the next check re-read the file first'
    Assert (Wait-Log $log $disabled 3000) 'E: and was refused under the new value'
    $checksAtOff = Count-Log $log $checkRan
    # settle: an absence window - two more re-check ticks must pass with no check run
    Start-Sleep -Milliseconds 3500
    Assert ((Count-Log $log $checkRan) -eq $checksAtOff) 'E: no check ran afterwards'
    Stop-App $app
} catch {
    # An unwind is a failure, never a quiet early exit to the verdict.
    Assert $false "harness: the run threw before it finished: $_"
    if ($app) { Stop-App $app }
} finally {
    Remove-TestDesktop | Out-Null
}

Write-Host ''
if ($script:fail -eq 0) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
else { Write-Host "logs kept in $work" }

Complete-TestBody

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard config-live-reload -Repo $repo 2>&1 |
        ForEach-Object { Write-Host "  $_" }
}

Write-TestVerdict -Pass $script:pass -Fail $script:fail
