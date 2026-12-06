# T4144 acceptance: an IPC request that is waiting in the queue at the moment
# the app quits is answered, and the app exits.
#
# THE DEFECT. The win32 run loop pulled the next message off the queue and, if
# a quit had been asked for meanwhile, broke out WITHOUT dispatching it. When
# that message was an IPC request (a pane's banner hook firing at the wrong
# instant), its listener thread waited for an answer that could never come;
# quit's IPC shutdown then spun forever waiting for that listener. The app
# stayed half-quit: windows up and painting, every `ghoztty +verb` answering
# "No running Ghoztty instance found", and on the auto-update path the applier
# gave up after two minutes and nothing installed or reopened (2026-12-05,
# release 1.57.20, cdb: main thread in IpcServer.deinit's 1 ms sleep loop).
#
# THE FIX (src/apprt/win32/App.zig run loop + IpcServer.deinit): the message in
# hand is dispatched when it is an IPC request, and the shutdown drain is
# bounded (ipc_stall_report.shutdown_budget_ms) so no lost request can hold a
# quit open again.
#
# HOW IT IS REPRODUCED. The Debug-only handler delay
# (GHOZTTY_TEST_IPC_HANDLER_DELAY_MS) holds the GUI thread inside each request.
#   1. `+close` of the only pane starts; its handler sleeps, then closes the
#      last window, which asks the app to quit.
#   2. While it sleeps, `+list` is sent and sits queued behind it.
#   3. The quit is now pending with `+list` the next message on the queue -
#      the exact half-quit shape.
#
# WHAT IS ASSERTED:
#   A. The race happened: `+list` was sent while `+close` was still inside its
#      delayed handler (otherwise the run proves nothing).
#   B. `+list` is answered (exit 0). Pre-fix: never answered.
#   C. The app exits promptly - well inside the shutdown budget, so it is the
#      dispatch that frees the quit, not the bound. Pre-fix: never exited.
#
# persistence: launches with --session-persistence=false; the defect is in the
# IPC/quit path, which has nothing to do with whether panes persist.
#
#   powershell -NoProfile -File test\win32\quit-queued-ipc.ps1
param(
    [string]$Exe = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'zig-out\bin\ghoztty.exe'),
    [switch]$Interactive,
    # How long C waits for the exit. Raise it past 20 s against a build without
    # the run-loop fix to watch the shutdown bound end the quit on its own.
    [int]$QuitBudgetMs = 12000
)
$ErrorActionPreference = 'Continue'

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$script:failures = 0
$script:passes = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { "  PASS $label"; $script:passes++ } else { "  FAIL $label"; $script:failures++ }
}

if (-not (Test-Path $Exe)) { Write-TestAssertedNothing -Reason "exe not found: $Exe" }

$env:GHOZTTY_PIPE_SUFFIX = "-quitq$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
. (Join-Path $PSScriptRoot 'lib\HarnessLeak.ps1')
Reset-GhozttyTestState -Exe $Exe -SettleMs 500 | Out-Null
Register-RepoBuildTeardown -Exe $Exe | Out-Null

$handlerDelayMs = 2000
# Quit must end far inside ipc_stall_report.shutdown_budget_ms (20 s): a quit
# freed only by the bound would take longer than this.
$quitBudgetMs = $QuitBudgetMs

$appArgs = @('--config-default-files=false', '--session-persistence=false',
    '--confirm-close-surface=false', '--quit-after-last-window-closed=true')

function Ghoz([string[]]$GhozArgs, [int]$TimeoutSec = 30) {
    $r = Invoke-OnTestDesktop -Exe $Exe -Arguments $GhozArgs -TimeoutSec $TimeoutSec
    return [pscustomobject]@{ ExitCode = $r.ExitCode; Output = "$($r.Output)" }
}

function Wait-ProcExit($Proc, [int]$TimeoutMs) {
    if (-not $Proc) { return $false }
    try { return $Proc.WaitForExit($TimeoutMs) } catch { return $false }
}

Start-TestForegroundWatch
$td = New-TestDesktop -Interactive:$Interactive
$launched = @()
try {
    # The delay is read once, at startup, by the app; the +verb clients
    # ignore it.
    $env:GHOZTTY_TEST_IPC_HANDLER_DELAY_MS = "$handlerDelayMs"
    Clear-DebugSessionLayout | Out-Null
    $app = Start-OnTestDesktop -Exe $Exe -Arguments $appArgs
    Remove-Item Env:GHOZTTY_TEST_IPC_HANDLER_DELAY_MS -ErrorAction SilentlyContinue
    $launched += $app.Pid
    $top = Wait-TestWindow -ProcessId ([int]$app.Pid) -Class 'GhozttyWindow' -TimeoutMs 25000
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'SETUP FAIL: app window never appeared' }

    # Every request now costs the handler delay; wait for a real round trip.
    $listing = $null
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $l = Ghoz @('+list', '--json') 20
        if ($l.ExitCode -eq 0) { $listing = $l.Output; break }
        Start-Sleep -Milliseconds 300
    }
    Assert ([bool]$listing) 'setup: the app answers +list'
    $paneId = $null
    $m = [regex]::Match("$listing", '"(?:pane_id|id)"\s*:\s*"([0-9A-Fa-f-]{36})"')
    if ($m.Success) { $paneId = $m.Groups[1].Value }
    Assert ([bool]$paneId) "setup: resolved the only pane's id ($paneId)"
    if (-not $paneId) { Write-TestAssertedNothing -Reason 'SETUP FAIL: no pane id' }

    "== the race: +close of the last pane, with +list queued behind it"
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $close = Start-OnTestDesktop -Exe $Exe -Arguments @('+close', "--target=$paneId")
    # settle: the gap IS the scenario - +list must be posted while +close sits inside its delayed handler, and there is no observable for "the handler started" to wait on; assertion A checks the ordering held
    Start-Sleep -Milliseconds ([int]($handlerDelayMs / 3))
    $listSentMs = $sw.ElapsedMilliseconds
    $list = Start-OnTestDesktop -Exe $Exe -Arguments @('+list')

    $closeDone = Wait-ProcExit $close.Process 30000
    $closeMs = $sw.ElapsedMilliseconds
    Assert ($closeDone -and $close.Process.ExitCode -eq 0) "A: +close answered (exit $(if ($closeDone) { $close.Process.ExitCode } else { 'none' }), $closeMs ms)"
    Assert ($closeMs -ge ($handlerDelayMs - 200)) "A: the close handler really was delayed ($closeMs ms >= $($handlerDelayMs - 200) ms; else the race was not set up)"
    Assert ($listSentMs -lt $closeMs) "A: +list was sent ($listSentMs ms) while +close was still in its handler (answered at $closeMs ms)"

    $appExited = Wait-ProcExit $app.Process $quitBudgetMs
    $quitMs = $sw.ElapsedMilliseconds
    $listDone = Wait-ProcExit $list.Process 5000
    $listExit = if ($listDone) { $list.Process.ExitCode } else { 'none' }
    Assert ($listDone -and $listExit -eq 0) "B: the queued +list was answered (exit $listExit; pre-fix: never answered)"
    Assert $appExited "C: the app exited after the quit ($quitMs ms; budget $quitBudgetMs ms; pre-fix: never)"

    Complete-TestBody
} finally {
    Remove-Item Env:GHOZTTY_TEST_IPC_HANDLER_DELAY_MS -ErrorAction SilentlyContinue
    Remove-TestDesktop | Out-Null
    Reset-GhozttyTestState -Exe $Exe -SettleMs 300 | Out-Null
}

$fgSeen = @(Stop-TestForegroundWatch)
if (-not $Interactive -and $env:GHOZTTY_TEST_INTERACTIVE -ne '1') {
    Assert ($fgSeen.Count -gt 0) 'the foreground watcher actually sampled (negative control)'
    $leaked = @(@($launched | Select-Object -Unique) | Where-Object { $fgSeen -contains $_ })
    Assert ($leaked.Count -eq 0) 'no test-desktop app ever became foreground on the interactive desktop'
}
Assert (Test-TestBodyComplete) 'the script ran to the end (no section was skipped by an error)'

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($script:failures -eq 0 -and $script:skipped -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard quit-queued-ipc -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

""
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped ([int]$script:skipped) -Label 'T4144 ACCEPTANCE'
