# T2687 acceptance: Settings > Sessions & Agent counts the running agent's
# live sessions (Mac "Running - 3 sessions") without dialing, spawning or
# blocking.
#
#   A  a real agent, under persistence, holding the window's one session
#   B  the page reports a session count once the agent has answered, and it
#      agrees with an INDEPENDENT source: `+sessions --json`'s alive rows
#   C  a new pane is a new session, and the page's count follows it
#   D  the window answered throughout (the request is not on its thread)
#
# The count is asked on the app's LIVE shared connection, on a worker; the
# answer lands as a window message. `--op=state` is only the reader here.
#
# -NegativeControl expects one session too many in B - that run MUST fail.
#
# Runs on the BACKGROUND test desktop (lib\TestDesktop.ps1), so it never
# steals the user's foreground. Only touches ghoztty processes running from
# this repo's zig-out*.
param([string]$ExePath, [switch]$NegativeControl)

. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')
$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$exe = Join-Path $repo 'zig-out\bin\ghoztty.exe'
if (-not (Test-Path $exe)) { $exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe' }
if ($ExePath) { $exe = $ExePath }
$env:GHOZTTY_PIPE_SUFFIX = "-t2687$PID"

. (Join-Path $PSScriptRoot 'lib\TestDesktop.ps1')
. (Join-Path $PSScriptRoot 'lib\PaneCapture.ps1')   # Invoke-GhozttyIpc
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\AgentLineage.ps1')

[void](Assert-GhozttyIsolatedBuild -Exe $exe)
# This run's own agent: nothing else's sessions can be counted, and nothing
# has to be killed for that to hold.
[void](Set-GhozttyTestAgentLineage -Tag 't2687')

$script:pass = 0
$script:fail = 0
$script:skipped = 0
function Assert([bool]$cond, [string]$label) {
    if ($cond) { $script:pass++; Write-Host "PASS  $label" }
    else { $script:fail++; Write-Host "FAIL  $label" -ForegroundColor Red }
}

# `ghoztty +verb > file` writes nothing from PowerShell (T245): read a pipe.
function Get-AliveCount {
    $out = (& $exe +sessions --json 2>$null | Out-String)
    if (-not $out -or $out.Trim().Length -eq 0) { return -1 }
    try { $j = $out | ConvertFrom-Json } catch { return -1 }
    return @(@($j) | ForEach-Object { $_ } | Where-Object { $_.alive }).Count
}

function Get-PageAgent {
    $s = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=state', '--page=session')
    if (-not $s -or -not $s.data -or -not $s.data.live) { return $null }
    return $s.data.live.agent
}

# Re-read the page until its count is `$want` (or, with $want -lt 0, any
# count at all). Each read re-snaps the page, which re-asks the agent once the
# probe's 2 s gap has passed, so this also exercises the re-ask.
function Wait-PageSessions([int]$want, [int]$timeoutMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ag = $null
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        $ag = Get-PageAgent
        if ($ag -and $null -ne $ag.sessions) {
            if ($want -lt 0 -or [int]$ag.sessions -eq $want) { return $ag }
        }
        Start-Sleep -Milliseconds 400
    }
    return $ag
}

$errlog = Join-Path $env:TEMP "ghoztty-t2687-stderr-$PID.log"
Remove-Item $errlog -ErrorAction SilentlyContinue
New-TestDesktop | Out-Null

try {
    [void](Reset-GhozttyTestState -Exe $exe -SettleMs 500)
    Write-Host 'A. a real agent holding the window''s session'
    $app = Start-OnTestDesktop -Exe $exe -Arguments @('--window-width=100', '--window-height=30', '--session-persistence=true') -StdErr $errlog
    $top = Wait-TestWindow -ProcessId $app.Pid -Class 'GhozttyWindow'
    if ($app.Process -and $app.Process.HasExited) { Write-TestAssertedNothing -Reason 'the GUI died at launch' -Skipped $script:skipped }
    if ($top -eq [IntPtr]::Zero) { Write-TestAssertedNothing -Reason 'no top window' -Skipped $script:skipped }

    $alive0 = -1
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000) {
        $alive0 = Get-AliveCount
        if ($alive0 -ge 1) { break }
        Start-Sleep -Milliseconds 400
    }
    Assert ($alive0 -ge 1) "A the agent lists the window's session as alive (+sessions: $alive0)"
    if ($alive0 -lt 1) { Write-TestAssertedNothing -Reason 'no agent session came up' -Skipped $script:skipped }

    Write-Host 'B. the page counts them'
    # Open Settings the way Ctrl+, does (`--op=state` refuses with none open).
    $open = Invoke-GhozttyIpc -Action 'settings' -Arguments @('--op=action')
    Assert ($open -and [bool]$open.success -and [bool]$open.data.open) 'B the Settings window opens'
    $ag = Wait-PageSessions -1 8000
    Assert ($ag -and [bool]$ag.running) "B Sessions & Agent reads the agent as running (running=$($ag.running) pid=$($ag.pid))"
    $want = if ($NegativeControl) { $alive0 + 1 } else { $alive0 }
    $got = if ($ag -and $null -ne $ag.sessions) { [int]$ag.sessions } else { -1 }
    Assert ($got -eq $want) "B the page's count agrees with +sessions --json (page=$got, alive=$alive0)"

    Write-Host 'C. a new pane is a new session, and the count follows'
    & $exe +split --direction=right --name=t2687pane 2>$null | Out-Null
    $alive1 = -1
    $sw2 = [Diagnostics.Stopwatch]::StartNew()
    while ($sw2.ElapsedMilliseconds -lt 10000) {
        $alive1 = Get-AliveCount
        if ($alive1 -gt $alive0) { break }
        Start-Sleep -Milliseconds 400
    }
    Assert ($alive1 -eq $alive0 + 1) "C the agent lists one more alive session ($alive0 -> $alive1)"
    $ag = Wait-PageSessions $alive1 10000
    $got1 = if ($ag -and $null -ne $ag.sessions) { [int]$ag.sessions } else { -1 }
    Assert ($got1 -eq $alive1) "C the page's count followed it (page=$got1, alive=$alive1)"

    Write-Host 'D. the window answered throughout'
    $t = [Diagnostics.Stopwatch]::StartNew()
    $ag = Get-PageAgent
    Assert ($ag -and $t.ElapsedMilliseconds -lt 1000) "D a page read returns promptly ($($t.ElapsedMilliseconds) ms)"
    Assert (-not ($app.Process -and $app.Process.HasExited)) 'D the app is still running'
    Complete-TestBody
} finally {
    [void](Stop-RepoGhoztty -Exe $exe -SettleMs 500)
    Remove-TestDesktop
}

Write-Host ''
if ($script:fail -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard settings-agent-sessions -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped
