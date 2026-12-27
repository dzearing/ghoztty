# T4615 acceptance - the repo's own temp\ folder is pruned by a retention rule,
# and the health line says how big it is.
#
#   powershell -NoProfile -File test\win32\temp-sweep.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state.
#
# isolation: none - no ghoztty binary is run and no CLI verb is invoked; the
# subjects are powershell scripts run against a private fake temp\ root and
# task folder under %TEMP%. The C section runs go-loop-health read-only with a
# faked disk reading. (T680 meta-check reads this marker.)
#
# WHY IT EXISTS
#
# On 2026-12-26 the repo temp\ held 98 GB (night films, repro captures, A/B
# release builds, harness-floor run folders back to September) and nothing ever
# removed any of it. The sweep deletes folders, so what it must never get wrong
# is WHICH ones.
#
# A - classification: a closed task's folder idle 3+ days and an id-less folder
#     idle 14+ days are sweepable; a closed task's fresh folder, an open task's
#     folder, a folder an open task's file names, a fresh id-less folder and a
#     junction are kept, each with its reason. A container (harness-floor) is
#     pruned by child: the container and the files in it stay.
# B - sweep: -DryRun removes nothing and records nothing; a real sweep removes
#     exactly the sweepable folders (a junction's target survives), records
#     temp_gb, and -IfDueHours makes a repeat a no-op.
# C - health: the line carries `temp=`; the record reads back as a size; a
#     low-disk note names the temp sweep.
# D - wiring: the watchdog starts the sweep from lane a through the windowless
#     helper, the helper is launch-gated, and the subjects are ASCII.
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

$Subject = Join-Path $Repo 'scripts\temp-sweep.ps1'
$Lib = Join-Path $Repo 'scripts\lib\TempRetention.ps1'
$Health = Join-Path $Repo 'scripts\go-loop-health.ps1'

function Invoke-Ps {
    param([string]$File, [string[]]$SubjectArgs)
    $ErrorActionPreference = 'SilentlyContinue'
    $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $File @SubjectArgs 2>&1 | ForEach-Object { $_.ToString() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n"); Lines = $out }
}

$sandbox = Join-Path $env:TEMP ("temp-sweep-T4615-" + $PID + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null

function New-AgedFolder {
    param([string]$Path, [double]$Days, [int]$Bytes = 1024)
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
    $f = Join-Path $Path 'frame.bin'
    [System.IO.File]::WriteAllBytes($f, (New-Object byte[] $Bytes))
    $t = (Get-Date).AddDays(-$Days)
    (Get-Item -LiteralPath $f).LastWriteTime = $t
    (Get-Item -LiteralPath $Path).LastWriteTime = $t
}

try {
    # ---- fixture ------------------------------------------------------------
    $tmp = Join-Path $sandbox 'temp'
    $tasks = Join-Path $sandbox 'tasks'
    $outside = Join-Path $sandbox 'outside'
    $state = Join-Path $tmp 'temp-sweep.json'
    New-Item -ItemType Directory -Path $tasks, $outside -Force | Out-Null
    foreach ($t in @(@('T9001', 'done'), @('T9002', 'todo'), @('T9003', 'done'), @('T9004', 'skipped(stale)'))) {
        $body = @('---', "id: $($t[0])", "status: `"$($t[1])`"", '---', '', "# $($t[0])")
        if ($t[0] -eq 'T9002') { $body += 'The before film is in temp\scratch\comp-glide-777 - keep it.' }
        if ($t[0] -eq 'T9004') { $body += 'A closed task naming temp\scratch\old-junk does not protect it.' }
        Set-Content -LiteralPath (Join-Path $tasks "$($t[0]).md") -Encoding ASCII -Value $body
    }
    $f = @{
        closedOld   = Join-Path $tmp 't9001-film'
        closedFresh = Join-Path $tmp 't9003-rel'
        openId      = Join-Path $tmp 't9002-repro'
        named       = Join-Path $tmp 'scratch\comp-glide-777'
        oldJunk     = Join-Path $tmp 'scratch\old-junk'
        freshJunk   = Join-Path $tmp 'misc-new'
        floorRun    = Join-Path $tmp 'harness-floor\20260101-000000'
        unknownId   = Join-Path $tmp 't9999-orphan'
    }
    New-AgedFolder $f.closedOld 5 8192
    New-AgedFolder $f.closedFresh 1
    New-AgedFolder $f.openId 30
    New-AgedFolder $f.named 30
    New-AgedFolder $f.oldJunk 20 4096
    New-AgedFolder $f.freshJunk 5
    New-AgedFolder $f.floorRun 20
    New-AgedFolder $f.unknownId 30
    # A container's own file, and a loose file at the top of temp\.
    $floorFile = Join-Path $tmp 'harness-floor\last-full.json'
    Set-Content -LiteralPath $floorFile -Value '{}' -Encoding ASCII
    (Get-Item -LiteralPath $floorFile).LastWriteTime = (Get-Date).AddDays(-40)
    (Get-Item -LiteralPath (Join-Path $tmp 'harness-floor')).LastWriteTime = (Get-Date).AddDays(-40)
    (Get-Item -LiteralPath (Join-Path $tmp 'scratch')).LastWriteTime = (Get-Date).AddDays(-40)
    $loose = Join-Path $tmp 'go-loop-lock.json'
    Set-Content -LiteralPath $loose -Value '{}' -Encoding ASCII
    (Get-Item -LiteralPath $loose).LastWriteTime = (Get-Date).AddDays(-40)
    # A junction to a folder outside temp\, old enough to qualify by age.
    $keepMe = Join-Path $outside 'precious.txt'
    Set-Content -LiteralPath $keepMe -Value 'x' -Encoding ASCII
    $junction = Join-Path $tmp 'linked-old'
    & cmd.exe /c mklink /J "$junction" "$outside" | Out-Null
    $common = @('-TempRoot', $tmp, '-TasksDir', $tasks, '-StatePath', $state)

    # ---- A: classification ---------------------------------------------------
    Say 'A - classification'
    . $Lib
    $rows = @(Get-TempRetentionRows -TempRoot $tmp -TasksDir $tasks)
    function RowOf($p) { $rows | Where-Object { $_.Path -ieq $p.TrimEnd('\') } | Select-Object -First 1 }
    $r = RowOf $f.closedOld
    Assert 'A1 a closed task''s folder idle 5 days is sweepable' ($r -and $r.Sweepable) "($($r.Reason))"
    $r = RowOf $f.closedFresh
    Assert 'A2 a closed task''s folder written 1 day ago is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'under 3') "($($r.Reason))"
    $r = RowOf $f.openId
    Assert 'A3 an open task''s folder is kept at any age, saying so' ($r -and -not $r.Sweepable -and $r.Reason -match 'still open') "($($r.Reason))"
    $r = RowOf $f.named
    Assert 'A4 a folder an open task''s file names is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'named in an open task') "($($r.Reason))"
    $r = RowOf $f.oldJunk
    Assert 'A5 an id-less folder idle 20 days is sweepable (a CLOSED task naming it does not protect it)' ($r -and $r.Sweepable) "($($r.Reason))"
    $r = RowOf $f.freshJunk
    Assert 'A6 an id-less folder idle 5 days is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'under 14') "($($r.Reason))"
    $r = RowOf $f.floorRun
    Assert 'A7 a container''s old run folder is sweepable' ($r -and $r.Sweepable -and $r.Container -eq 'harness-floor') "($($r.Reason))"
    Assert 'A8 the containers themselves are never candidates' (-not (RowOf (Join-Path $tmp 'harness-floor')) -and -not (RowOf (Join-Path $tmp 'scratch')))
    $r = RowOf $junction
    Assert 'A9 a junction is kept and never followed' ($r -and -not $r.Sweepable -and $r.Reason -match 'link') "($($r.Reason))"
    $r = RowOf $f.unknownId
    Assert 'A10 a task id with no task file is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'no task file') "($($r.Reason))"
    $sw = @($rows | Where-Object Sweepable)
    Assert 'A11 exactly three folders are sweepable' ($sw.Count -eq 3) "($(($sw | ForEach-Object Name) -join ','))"
    $l = Invoke-Ps $Subject (@('list', '-All') + $common)
    Assert 'A12 `list -All` prints SWEEP and keep rows with reasons' (
        $l.Code -eq 0 -and $l.Text -match 'SWEEP\s+t9001-film' -and $l.Text -match 'keep\s+scratch\\comp-glide-777') $l.Text

    # ---- B: sweep ------------------------------------------------------------
    Say 'B - sweep'
    $d = Invoke-Ps $Subject (@('sweep', '-DryRun') + $common)
    Assert 'B1 -DryRun names three and removes nothing' ($d.Code -eq 0 -and $d.Text -match 'would remove 3' -and (Test-Path -LiteralPath $f.closedOld)) $d.Text
    Assert 'B2 -DryRun writes no sweep record' (-not (Test-Path -LiteralPath $state))
    $s = Invoke-Ps $Subject (@('sweep') + $common)
    $gone = @('closedOld', 'oldJunk', 'floorRun' | Where-Object { -not (Test-Path -LiteralPath $f[$_]) })
    Assert 'B3 the sweep removes exactly the three sweepable folders' ($s.Code -eq 0 -and $s.Text -match 'removed 3' -and $gone.Count -eq 3) $s.Text
    $left = @('closedFresh', 'openId', 'named', 'freshJunk', 'unknownId' | Where-Object { -not (Test-Path -LiteralPath $f[$_]) })
    Assert 'B4 every kept folder is still there' ($left.Count -eq 0) "(gone: $($left -join ','))"
    Assert 'B5 the container, its file and the loose top-level file survive' (
        (Test-Path -LiteralPath $floorFile) -and (Test-Path -LiteralPath (Join-Path $tmp 'scratch')) -and (Test-Path -LiteralPath $loose))
    Assert 'B6 the junction and its target survive' ((Test-Path -LiteralPath $junction) -and (Test-Path -LiteralPath $keepMe))
    Assert 'B7 the freed bytes are counted' ($s.Text -match 'freed 0(\.0\d)? GB' -or $s.Text -match 'freed') $s.Text
    $rec = if (Test-Path -LiteralPath $state) { Get-Content -LiteralPath $state -Raw | ConvertFrom-Json } else { $null }
    Assert 'B8 the sweep recorded itself with temp_gb and the removed paths' ($rec -and $null -ne $rec.temp_gb -and @($rec.removed).Count -eq 3) "$($rec | ConvertTo-Json -Compress)"
    $n = Invoke-Ps $Subject (@('sweep', '-IfDueHours', '6') + $common)
    Assert 'B9 -IfDueHours makes a repeat a no-op' ($n.Code -eq 0 -and $n.Text -match 'SWEEP NOT DUE') $n.Text

    # ---- C: health -----------------------------------------------------------
    Say 'C - health'
    $tr = Get-TempSweepRecord -StatePath $state
    Assert 'C1 the record reads back as temp=<n>GB' ($tr.Text -match '^temp=[\d.]+GB$' -and $tr.AgeHours -lt 1) $tr.Text
    $none = Get-TempSweepRecord -StatePath (Join-Path $sandbox 'no-such.json')
    Assert 'C2 no record reads temp=unknown' ($none.Text -eq 'temp=unknown')
    $lo = Invoke-Ps $Health @('-DiskFreeGB', '5', '-DiskFloorGB', '20')
    Assert 'C3 the health line carries temp=' ($lo.Lines[0] -match ' temp=(unknown|[\d.]+GB) ') $lo.Lines[0]
    Assert 'C4 a low-disk note names the temp sweep' ($lo.Text -match 'temp-sweep\.ps1 sweep' -and $lo.Text -match 'repo temp\\') $lo.Text

    # ---- D: wiring -----------------------------------------------------------
    Say 'D - wiring'
    $wd = Get-Content -LiteralPath (Join-Path $Repo 'scripts\go-loop-watchdog.ps1') -Raw
    Assert 'D1 the watchdog starts the sweep from lane a through the windowless helper' (
        $wd -match 'Start-TempSweepIfDue -Repo' -and $wd -match 'lib\\TempRetention\.ps1' -and
        $wd -match "(?s)\`$Lane -eq 'a'.{0,900}Start-TempSweepIfDue")
    # Against the sandbox (it has no scripts\, so the hidden child exits at once).
    $first = Start-TempSweepIfDue -Repo $sandbox
    $vbs = Join-Path $sandbox 'temp\temp-sweep.vbs'
    $vbsTxt = if (Test-Path -LiteralPath $vbs) { Get-Content -LiteralPath $vbs -Raw } else { '' }
    Assert 'D2 the helper starts one sweep and stamps the launch' ($first -eq $true -and (Test-Path -LiteralPath (Join-Path $sandbox 'temp\temp-sweep-launched.txt')))
    Assert 'D3 ...windowless: a wscript VBS with window style 0' ($vbsTxt -match 'shell\.Run ".*temp-sweep\.ps1"" sweep .*", 0, False')
    Assert 'D4 a second call inside 6h starts nothing' ((Start-TempSweepIfDue -Repo $sandbox) -eq $false)
    foreach ($p in @($Subject, $Lib, $PSCommandPath)) {
        $src = Get-Content -LiteralPath $p -Raw
        Assert "D5 $(Split-Path -Leaf $p) is ASCII-only" ($src -notmatch '[^\x00-\x7F]')
    }
}
catch {
    Write-Host "  FAIL harness crashed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
    $script:failures++
}
finally {
    # The junction first, as a link (rmdir never follows it), then the rest.
    $j = Join-Path $sandbox 'temp\linked-old'
    if (Test-Path -LiteralPath $j) { & cmd.exe /c rmdir "$j" | Out-Null }
    if (Test-Path -LiteralPath $sandbox) {
        . $Lib
        Remove-TreeHard -Path $sandbox | Out-Null
    }
}

Complete-TestBody
if ($script:failures -eq 0 -and $script:skips -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard temp-sweep -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

Say ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skips -Label 'TEMP-SWEEP'
