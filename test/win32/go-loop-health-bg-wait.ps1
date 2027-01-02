# T4620 acceptance - go-loop-health does not call a live loop DOWN while that
# loop is waiting on its own background command.
#
#   powershell -NoProfile -File test\win32\go-loop-health-bg-wait.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state.
#
# isolation: none - no ghoztty binary is run and no CLI verb is invoked; the
# subject is scripts\go-loop-health.ps1 run read-only against a fixture lock,
# transcript and background-task folder under %TEMP% (-LockPath, -NoPaneProbe,
# -BackgroundTasksRoot). (T680 meta-check reads this marker.)
#
# WHY IT EXISTS
#
# 2026-12-26 14:39: health answered `DOWN ... state=stale-heartbeat` for a
# loop whose claude was alive and whose turn had started a 50-minute
# `acceptance-parallel due` in the background and gone quiet waiting for its
# notification. The transcript was quiet past -StaleMinutes, so the lock read
# stale-heartbeat, and health treated every non-`held` state as dead. The
# start-go rule for DOWN is "re-enter the loop", which opens a SECOND loop
# window beside a working one. The watchdog already knew better (`bg=1
# bgdead=0`); health never asked.
#
# A - stale-heartbeat + owner alive + a background task still RUNNING (its
#     output file held by a writer): DEGRADED (exit 1), and the note names
#     the task. RED on the pre-fix code, which says DOWN.
# B - the same lock with that task's output file released (the command
#     finished and the notification was lost): DOWN (exit 2).
# C - the same lock with no background task in the transcript: DOWN.
# D - the owner process is dead (stale-dead), even with a running task: DOWN.
# E - a fresh held lock: never DOWN (the positive control for the fixture).
# F - the subject and this script are ASCII-only.
param(
    [string]$Repo
)

$ErrorActionPreference = 'Continue'
if (-not $Repo) { $Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent }

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skips = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) { Write-Host "  PASS $name"; $script:passes++ }
    else { Write-Host "  FAIL $name $detail" -ForegroundColor Red; $script:failures++ }
}
function Say($m) { Write-Host $m }

$Health = Join-Path $Repo 'scripts\go-loop-health.ps1'
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ("gz-t4620-$PID-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
$fxRepo = Join-Path $sandbox 'repo'
$fxLock = Join-Path $sandbox 'go-loop.lock.json'
$fxTranscript = Join-Path $sandbox 'transcript.jsonl'
$fxTasksRoot = Join-Path $sandbox 'claude'
$fxTaskDir = Join-Path $fxTasksRoot 'proj\sess\tasks'
$fxTaskId = 'bt4620fixture'
$fxOutput = Join-Path $fxTaskDir "$fxTaskId.output"
$fxWatermark = Join-Path $sandbox 'daily-publish'
$now = Get-Date
$iso = 'yyyy-MM-ddTHH:mm:ss.fffffffK'
$self = Get-Process -Id $PID
$holder = $null

function Write-Fixture {
    param([int]$QuietMinutes, [switch]$WithTask, [switch]$DeadOwner)
    $quietAt = $now.AddMinutes(-$QuietMinutes)
    $lines = @('{"type":"user","message":{"content":"go"}}')
    if ($WithTask) {
        $lines += ('{"type":"user","toolUseResult":{"stdout":"","backgroundTaskId":"' + $fxTaskId + '"}}')
    }
    [IO.File]::WriteAllText($fxTranscript, (($lines -join "`n") + "`n"))
    (Get-Item -LiteralPath $fxTranscript).LastWriteTime = $quietAt
    $o = [ordered]@{
        version      = 1
        pane_id      = 'T4620-FIXTURE-PANE'
        claude_pid   = $PID
        claude_name  = $self.ProcessName
        claude_start = $(if ($DeadOwner) { '2001-01-01T00:00:00.0000000-08:00' } else { $self.StartTime.ToString($iso) })
        session_id   = 't4620-fixture'
        transcript   = $fxTranscript
        host         = $env:COMPUTERNAME
        repo         = $fxRepo
        acquired     = $now.AddDays(-1).ToString($iso)
        heartbeat    = $quietAt.ToString($iso)
        turn_started = $quietAt.ToString($iso)
        turn         = 18
        reason       = 'own-lock'
    }
    [IO.File]::WriteAllText($fxLock, ($o | ConvertTo-Json -Depth 4))
}

function Invoke-Health {
    $a = @('-Repo', $fxRepo, '-LockPath', $fxLock, '-NoPaneProbe', '-Json',
           '-BackgroundTasksRoot', $fxTasksRoot,
           '-DigestAsOf', $now.ToString('o'), '-PublishAsOf', $now.ToString('o'),
           '-PublishWatermark', $fxWatermark)
    $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Health @a 2>&1 | ForEach-Object { $_.ToString() })
    $code = $LASTEXITCODE
    $j = $null
    try { $j = (($out -join "`n") | ConvertFrom-Json) } catch { }
    $notes = @()
    if ($j) { $notes = @($j.notes | ForEach-Object { [string]$_ }) }
    return [pscustomobject]@{ Code = $code; Json = $j; Notes = $notes; Text = ($out -join "`n") }
}

function Show($r) { "(exit=$($r.Code) verdict=$(if ($r.Json) { $r.Json.verdict } else { '?' }) state=$(if ($r.Json) { $r.Json.state } else { '?' }) notes=[$($r.Notes -join ' | ')])" }

try {
    New-Item -ItemType Directory -Force -Path (Join-Path $fxRepo 'temp') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $fxRepo 'docs\design\windows-parity-digests') | Out-Null
    New-Item -ItemType Directory -Force -Path $fxTaskDir | Out-Null
    [IO.File]::WriteAllText($fxWatermark, ('{"date":"' + $now.ToString('yyyy-MM-dd') + '","tag":"win-vT4620","result":"published"}'))
    [IO.File]::WriteAllText($fxOutput, "harness-floor ...`n")

    # A writer holds the output file: exactly what Claude Code's tool host does
    # while the command runs. This process is its holder, and it is not an
    # orphan, so the T2805 hung check leaves it live.
    $holder = [System.IO.File]::Open($fxOutput, 'Open', 'Write', 'ReadWrite')

    Say 'A. stale-heartbeat, owner alive, background task still running'
    Write-Fixture -QuietMinutes 60 -WithTask
    $r = Invoke-Health
    Assert 'A1 the lock reads stale-heartbeat (the fixture is the 14:39 shape)' ($r.Json -and $r.Json.state -eq 'stale-heartbeat') (Show $r)
    Assert 'A2 health is DEGRADED (exit 1), not DOWN' ($r.Code -eq 1 -and $r.Json.verdict -eq 'degraded') (Show $r)
    Assert 'A3 and a note names the background task it is waiting on' (@($r.Notes | Where-Object { $_ -match [regex]::Escape($fxTaskId) -and $_ -match 'background' }).Count -ge 1) (Show $r)
    Assert 'A4 and no note calls the owner dead' (@($r.Notes | Where-Object { $_ -match '^loop owner is ' }).Count -eq 0) (Show $r)

    Say 'B. the same lock, the task finished (output file released)'
    $holder.Dispose(); $holder = $null
    $r = Invoke-Health
    Assert 'B1 a finished task with a lost notification is no excuse: DOWN (exit 2)' ($r.Code -eq 2 -and $r.Json.verdict -eq 'down') (Show $r)

    Say 'C. the same lock, no background task at all'
    Write-Fixture -QuietMinutes 60
    $r = Invoke-Health
    Assert 'C1 a quiet session waiting on nothing is DOWN (exit 2)' ($r.Code -eq 2 -and $r.Json.verdict -eq 'down') (Show $r)

    Say 'D. the owner process is dead, a task still running'
    $holder = [System.IO.File]::Open($fxOutput, 'Open', 'Write', 'ReadWrite')
    Write-Fixture -QuietMinutes 60 -WithTask -DeadOwner
    $r = Invoke-Health
    Assert 'D1 the lock reads stale-dead' ($r.Json -and $r.Json.state -eq 'stale-dead') (Show $r)
    Assert 'D2 a dead owner is DOWN whatever its tasks are doing (exit 2)' ($r.Code -eq 2 -and $r.Json.verdict -eq 'down') (Show $r)

    Say 'E. positive control: a fresh held lock'
    Write-Fixture -QuietMinutes 2 -WithTask
    $r = Invoke-Health
    Assert 'E1 the lock reads held' ($r.Json -and $r.Json.state -eq 'held') (Show $r)
    Assert 'E2 and health is not DOWN' ($r.Code -ne 2 -and $r.Json.verdict -ne 'down') (Show $r)
    Assert 'E3 and a held loop gets no background-wait note' (@($r.Notes | Where-Object { $_ -match [regex]::Escape($fxTaskId) }).Count -eq 0) (Show $r)

    # 2027-01-01: releases were on hold for the user's word, and the request
    # they were holding turned every 2-hourly check DEGRADED.
    Say 'G. a release on hold is the user''s choice, not a fault'
    $fxHold = "$fxWatermark-hold"
    $fxRequest = "$fxWatermark-request"
    [IO.File]::WriteAllText($fxRequest, ('{"at":"' + $now.AddHours(-9).ToString($iso) + '","reason":"fx waiting fix","commit":"abc1234"}'))
    $r = Invoke-Health
    Assert 'G1 control: with no hold, an old request is a note' (@($r.Notes | Where-Object { $_ -match 'fx waiting fix' }).Count -eq 1) (Show $r)
    [IO.File]::WriteAllText($fxHold, 'held')
    $r = Invoke-Health
    Assert 'G2 with the hold, the same request is no note' ($r.Json -and @($r.Notes | Where-Object { $_ -match 'fx waiting fix' }).Count -eq 0) (Show $r)
    Assert 'G3 and it is still reported as held and waiting' ($r.Json -and $r.Json.publish_held -eq $true -and $r.Json.publish_request -eq 'fx waiting fix') (Show $r)
    $fxOld = $now.AddDays(-5).ToString('yyyy-MM-dd')
    [IO.File]::WriteAllText($fxWatermark, ('{"date":"' + $fxOld + '","tag":"win-vT4620","result":"published"}'))
    $r = Invoke-Health
    Assert 'G4 a quiet stretch under the hold is no note either' ($r.Json -and $r.Json.publish -eq 'stale-5d' -and @($r.Notes | Where-Object { $_ -match 'nothing has shipped' }).Count -eq 0) (Show $r)
    [IO.File]::WriteAllText($fxWatermark, ('{"date":"' + $fxOld + '","tag":"win-vT4620","result":"failed"}'))
    $r = Invoke-Health
    Assert 'G5 but a failed release still is, hold or not' (@($r.Notes | Where-Object { $_ -match 'did not land' }).Count -eq 1) (Show $r)

    Say 'F. hygiene'
    foreach ($p in @($Health, $PSCommandPath)) {
        $src = Get-Content -LiteralPath $p -Raw
        Assert "F1 $(Split-Path -Leaf $p) is ASCII-only" ($src -notmatch '[^\x00-\x7F]')
    }
}
catch {
    Write-Host "  FAIL harness crashed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
    $script:failures++
}
finally {
    if ($holder) { $holder.Dispose() }
    if (Test-Path -LiteralPath $sandbox) { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
}

Complete-TestBody
if ($script:failures -eq 0 -and $script:skips -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard go-loop-health-bg-wait -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

Say ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skips -Label 'GO-LOOP-HEALTH-BG-WAIT'
