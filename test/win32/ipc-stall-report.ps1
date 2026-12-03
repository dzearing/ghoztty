# T2934 acceptance: a request the GUI thread is slow to answer is REPORTED in
# the app log, naming its stage - still queued, or inside its handler - where it
# used to be a silent wait that only the CLI's 30s timeout ever noticed.
#
#   powershell -NoProfile -File test\win32\ipc-stall-report.ps1
#
# The Debug-only seam GHOZTTY_TEST_IPC_HANDLER_DELAY_MS makes every handler
# sleep on the GUI thread (src\apprt\win32\ipc_stall_report.zig):
#   A  one slow +list: the log says "handling" and then that it was answered;
#      no "queued" line, since nothing was ahead of it.
#   B  a second +list sent behind a slow one: the log says "queued" for it.
#   C  control - the same app WITHOUT the seam: a +list logs no stall line, so
#      the report is quiet on a healthy request.
# Non-interactive; runs on the background test desktop. Only touches ghoztty
# processes from zig-out.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe'
)

$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$script:failures = 0
$script:passes = 0

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\Isolation.ps1')
[void](Set-GhozttyTestIsolation -Tag 'ipcstall')
. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\FloorFixture.ps1')
. (Join-Path $PSScriptRoot 'lib\Transcript.ps1')
$transcript = New-TestTranscript -Name 'ipc-stall-report'

$delayMs = 7000
$log = Join-Path $env:LOCALAPPDATA 'ghoztty\ghoztty-debug.log'

# The app's own log lines (each carries its pid after the timestamp).
function Get-AppLines([int]$AppPid) {
    if (-not (Test-Path -LiteralPath $log)) { return @() }
    $pat = '^\S+ ' + $AppPid + ' '
    return @(Get-Content -LiteralPath $log -Tail 4000 -ErrorAction SilentlyContinue | Where-Object { $_ -match $pat })
}
function Wait-AppLine([int]$AppPid, [string]$Pattern, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        if (@(Get-AppLines $AppPid | Where-Object { $_ -match $Pattern }).Count -gt 0) { return $true }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return $false
}
# Start the app with (or without) the seam and wait for its pipe to bind.
function Start-App([int]$Delay) {
    Reset-GhozttyTestState -Exe $Exe -SettleMs 500 | Out-Null
    if ($Delay -gt 0) { $env:GHOZTTY_TEST_IPC_HANDLER_DELAY_MS = "$Delay" }
    try {
        $app = Start-OnTestDesktop -Exe $Exe -Arguments @('--session-persistence=false')
    } finally {
        Remove-Item Env:GHOZTTY_TEST_IPC_HANDLER_DELAY_MS -ErrorAction SilentlyContinue
    }
    $up = Wait-AppLine $app.Pid 'IPC server listening' 30
    return [pscustomobject]@{ Pid = $app.Pid; Up = $up }
}
# A CLI call that does not block this script, so two can overlap.
function Start-Cli([string[]]$CliArgs) {
    # persistence: a CLI verb against the app Start-App already launched; it launches no GUI.
    return (Start-OnTestDesktop -Exe $Exe -Arguments $CliArgs).Process
}

$td = New-TestDesktop

& {

Invoke-FloorBody {

"== A: one slow request reports 'handling', then its answer"
$a = Start-App $delayMs
Need-Listed 'the seamed app' 'up' ($(if ($a.Up) { 'up' } else { '' }))
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = Invoke-OnTestDesktop -Exe $Exe -Arguments @('+list') -TimeoutSec 40
$ms = $sw.ElapsedMilliseconds
"  +list answered in ${ms}ms (exit $($r.ExitCode))"
Assert "the slow +list still answers" ($r.ExitCode -eq 0)
Assert "it took the seam's delay (>= $($delayMs - 500)ms)" ($ms -ge ($delayMs - 500))
Assert "the log names the stall as 'handling'" (Wait-AppLine $a.Pid 'action=list still waiting after \d+ms - handling' 5)
Assert "the log records when it was answered" (Wait-AppLine $a.Pid 'action=list answered by the GUI thread after \d+ms' 5)
Assert "nothing was reported as queued" (@(Get-AppLines $a.Pid | Where-Object { $_ -match 'still waiting after \d+ms - queued' }).Count -eq 0)

"== B: a request behind a slow one reports 'queued'"
$first = Start-Cli @('+list')
# settle: the second request has to reach the app while the first sits in its 7 s handler, so it queues behind it; 0.4 s is well inside that window.
Start-Sleep -Milliseconds 400
$second = Start-Cli @('+list', '--json')
$bothDone = $first.WaitForExit(40000) -and $second.WaitForExit(40000)
Assert "both overlapping requests are answered" $bothDone
Assert "the one behind is reported 'queued'" (Wait-AppLine $a.Pid 'still waiting after \d+ms - queued' 5)

"== C: control - no seam, no stall line"
$c = Start-App 0
Need-Listed 'the control app' 'up' ($(if ($c.Up) { 'up' } else { '' }))
$r = Invoke-OnTestDesktop -Exe $Exe -Arguments @('+list') -TimeoutSec 30
Assert "the control +list answers" ($r.ExitCode -eq 0)
Assert "a healthy request logs no stall line" (@(Get-AppLines $c.Pid | Where-Object { $_ -match 'still waiting after' }).Count -eq 0)

}  # Invoke-FloorBody

"== teardown"
Reset-GhozttyTestState -Exe $Exe -SettleMs 500 | Out-Null
Remove-TestDesktop | Out-Null

} 2>&1 | Tee-Object -FilePath $transcript

""
Complete-TestBody
if ($script:failures -eq 0) {
    # A clean green run stamps the covered files (T783/T1768); red stays due.
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard ipc-stall-report -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}
exit (Complete-TestTranscript -Name 'ipc-stall-report' -Path $transcript `
        -Label 'IPC STALL REPORT' -Pass $script:passes -Fail $script:failures).Code
