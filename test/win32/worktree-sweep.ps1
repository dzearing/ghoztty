# T4602 acceptance - the loop's comparison worktrees are swept, and the health
# line says when the repo's drive is running out.
#
#   powershell -NoProfile -File test\win32\worktree-sweep.ps1
#
# Non-interactive. Launches no Ghoztty and touches no user state.
#
# isolation: none - no ghoztty binary is run and no CLI verb is invoked; the
# subjects are powershell scripts run against a private git sandbox under
# %TEMP% (its own repo, bare remote, task files and worktrees). The D section
# runs go-loop-health read-only with a faked disk reading. (T680 meta-check
# reads this marker.)
#
# WHY IT EXISTS
#
# On 2026-12-25 fifty A/B, base and bisect worktrees of long-closed tasks held
# 65 GB on D:, which fell to 10 GB and the loop had to be paused. The sweep
# deletes folders, so what it must never get wrong is WHICH ones.
#
# A - classification: a closed, idle task tree is sweepable; an open task's
#     tree, a lane tree, a closed-but-recent tree and a tree whose HEAD is on no
#     remote branch are kept, each with its reason. Age comes from the tree's
#     git index and build output, NOT the folder (deleting a .zig-cache bumps
#     the folder, which once made month-old trees read as fresh).
# B - sweep: -DryRun removes nothing; a real sweep removes only the sweepable
#     tree, leaves every other one and the main tree, prunes the registry, and
#     records itself; -IfDueHours then makes the next call a no-op.
# C - remove: refuses a lane and an unpushed HEAD; -Force removes the latter.
# D - health: `disk=` is on the line; a reading under the floor is DEGRADED
#     and names the sweep command; a reading over it is not.
# E - wiring: the watchdog starts the sweep (lane a, launch-gated, windowless via
#     wscript - never a powershell window), go.md tells a turn
#     to remove its own comparison tree, and the subjects are ASCII.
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

$Subject = Join-Path $Repo 'scripts\worktree-sweep.ps1'
$Lib = Join-Path $Repo 'scripts\lib\StaleWorktrees.ps1'
$Health = Join-Path $Repo 'scripts\go-loop-health.ps1'

function Invoke-Ps {
    param([string]$File, [string[]]$SubjectArgs)
    $ErrorActionPreference = 'SilentlyContinue'
    $out = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $File @SubjectArgs 2>&1 | ForEach-Object { $_.ToString() })
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n"); Lines = $out }
}
function Invoke-GitQuiet { $ErrorActionPreference = 'SilentlyContinue'; & git.exe @args 2>&1 | ForEach-Object { $_.ToString() } }

$sandbox = Join-Path $env:TEMP ("worktree-sweep-T4602-" + $PID + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null

try {
    # ---- fixture ------------------------------------------------------------
    $bare = Join-Path $sandbox 'remote.git'
    $main = Join-Path $sandbox 'proj'
    $tasks = Join-Path $sandbox 'tasks'
    $state = Join-Path $sandbox 'sweep.json'
    New-Item -ItemType Directory -Path $tasks -Force | Out-Null
    Invoke-GitQuiet init -q --bare $bare | Out-Null
    Invoke-GitQuiet init -q -b main $main | Out-Null
    Invoke-GitQuiet -C $main config user.email 'harness@example.invalid' | Out-Null
    Invoke-GitQuiet -C $main config user.name 'harness' | Out-Null
    Set-Content -LiteralPath (Join-Path $main 'a.txt') -Value 'a' -Encoding ASCII
    Invoke-GitQuiet -C $main add a.txt | Out-Null
    Invoke-GitQuiet -C $main commit -q -m base | Out-Null
    Invoke-GitQuiet -C $main remote add origin $bare | Out-Null
    Invoke-GitQuiet -C $main push -q origin main | Out-Null
    Invoke-GitQuiet -C $main fetch -q origin | Out-Null

    foreach ($t in @(@('T9001', 'done'), @('T9002', 'todo'), @('T9003', 'done'), @('T9004', 'skipped(stale)'))) {
        Set-Content -LiteralPath (Join-Path $tasks "$($t[0]).md") -Encoding ASCII -Value @(
            '---', "id: $($t[0])", "status: `"$($t[1])`"", '---', '', "# $($t[0])")
    }
    $wt = @{
        closed  = Join-Path $sandbox 'proj-t9001base'
        open    = Join-Path $sandbox 'proj-t9002base'
        recent  = Join-Path $sandbox 'proj-t9003-head'
        local   = Join-Path $sandbox 'proj-t9004bisect'
        lane    = Join-Path $sandbox 'ghoztty-b'
    }
    foreach ($k in $wt.Keys) { Invoke-GitQuiet -C $main worktree add -q --detach $wt[$k] main | Out-Null }
    # A local commit the remote never saw: removing this tree would lose it.
    Set-Content -LiteralPath (Join-Path $wt.local 'b.txt') -Value 'b' -Encoding ASCII
    Invoke-GitQuiet -C $wt.local add b.txt | Out-Null
    Invoke-GitQuiet -C $wt.local -c user.email=h@example.invalid -c user.name=h commit -q -m local | Out-Null
    # Build output in the closed tree, so the size walk has something to count.
    $h = Join-Path $wt.closed '.zig-cache\h'
    New-Item -ItemType Directory -Path $h -Force | Out-Null
    [System.IO.File]::WriteAllBytes((Join-Path $h 'm.txt'), (New-Object byte[] 4096))
    # Age every tree but `recent` by three days - through the signals the sweep
    # reads (git's per-worktree index/HEAD and the build output). The folders
    # themselves stay fresh, which is the 2026-12-25 trap.
    $old = (Get-Date).AddDays(-3)
    foreach ($k in @('closed', 'open', 'local', 'lane')) {
        $gd = ((Get-Content -LiteralPath (Join-Path $wt[$k] '.git') -Raw) -replace '(?s)^gitdir:\s*', '').Trim()
        foreach ($f in @('index', 'HEAD')) {
            $p = Join-Path $gd $f
            if (Test-Path -LiteralPath $p) { (Get-Item -LiteralPath $p).LastWriteTime = $old }
        }
    }
    (Get-Item -LiteralPath $h).LastWriteTime = $old
    $common = @('-Repo', $main, '-TasksDir', $tasks, '-ScanRoots', $sandbox, '-StatePath', $state)

    # ---- A: classification ---------------------------------------------------
    Say 'A - classification'
    . $Lib
    $rows = @(Get-StaleWorktrees -Repo $main -TasksDir $tasks -ScanRoots $sandbox)
    function RowOf($p) { $rows | Where-Object { $_.Path -ieq $p.TrimEnd('\') } | Select-Object -First 1 }
    $r = RowOf $wt.closed
    Assert 'A1 a closed task idle 3 days is sweepable' ($r -and $r.Sweepable) "($($r.Reason))"
    Assert 'A2 its age comes from git/build output, not the fresh folder' ($r -and $r.AgeHours -ge 70) "(age=$($r.AgeHours))"
    $r = RowOf $wt.open
    Assert 'A3 an open task keeps its tree, saying so' ($r -and -not $r.Sweepable -and $r.Reason -match 'still open') "($($r.Reason))"
    $r = RowOf $wt.lane
    Assert 'A4 a lane tree is kept' ($r -and -not $r.Sweepable -and $r.Reason -match '^lane') "($($r.Reason))"
    $r = RowOf $wt.recent
    Assert 'A5 a closed task used under 24h ago is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'under 24') "($($r.Reason))"
    $r = RowOf $wt.local
    Assert 'A6 a HEAD on no remote branch is kept' ($r -and -not $r.Sweepable -and $r.Reason -match 'no remote') "($($r.Reason))"
    Assert 'A7 the main tree is never a candidate' (-not ($rows | Where-Object { $_.Path -ieq $main -and $_.Sweepable }))
    Assert 'A8 exactly one tree is sweepable' (@($rows | Where-Object Sweepable).Count -eq 1) "($(@($rows | Where-Object Sweepable).Count))"
    Assert 'A9 build bytes are counted' ((Get-TreeBuildBytes -Path $wt.closed) -ge 4096)
    $l = Invoke-Ps $Subject (@('list') + $common)
    Assert 'A10 `list` prints SWEEP for the closed tree and keep for the rest' (
        $l.Code -eq 0 -and $l.Text -match ("SWEEP\s+" + [regex]::Escape($wt.closed)) -and $l.Text -match ("keep\s+" + [regex]::Escape($wt.open))) $l.Text

    # ---- B: sweep ------------------------------------------------------------
    Say 'B - sweep'
    $d = Invoke-Ps $Subject (@('sweep', '-DryRun') + $common)
    Assert 'B1 -DryRun names the tree and removes nothing' ($d.Code -eq 0 -and $d.Text -match 'would remove 1' -and (Test-Path -LiteralPath $wt.closed)) $d.Text
    Assert 'B2 -DryRun writes no sweep record' (-not (Test-Path -LiteralPath $state))
    $s = Invoke-Ps $Subject (@('sweep') + $common)
    Assert 'B3 the sweep removes the closed, idle tree' ($s.Code -eq 0 -and $s.Text -match 'removed 1' -and -not (Test-Path -LiteralPath $wt.closed)) $s.Text
    $left = @('open', 'recent', 'local', 'lane' | Where-Object { -not (Test-Path -LiteralPath $wt[$_]) })
    Assert 'B4 every other tree and the main one are still there' ($left.Count -eq 0 -and (Test-Path -LiteralPath (Join-Path $main 'a.txt'))) "(gone: $($left -join ','))"
    $reg = (Invoke-GitQuiet -C $main worktree list --porcelain) -join "`n"
    Assert 'B5 the registry no longer lists the removed tree' ($reg -notmatch 'proj-t9001base') $reg
    Assert 'B6 the sweep recorded itself' (Test-Path -LiteralPath $state)
    $n = Invoke-Ps $Subject (@('sweep', '-IfDueHours', '6') + $common)
    Assert 'B7 -IfDueHours makes a repeat a no-op' ($n.Code -eq 0 -and $n.Text -match 'SWEEP NOT DUE') $n.Text

    # ---- C: remove -----------------------------------------------------------
    Say 'C - remove'
    $c = Invoke-Ps $Subject @('remove', '-Path', $wt.lane, '-Repo', $main)
    Assert 'C1 remove refuses a lane' ($c.Code -eq 2 -and $c.Text -match 'REFUSED' -and (Test-Path -LiteralPath $wt.lane)) $c.Text
    $c = Invoke-Ps $Subject @('remove', '-Path', $wt.local, '-Repo', $main)
    Assert 'C2 remove refuses a HEAD on no remote branch' ($c.Code -eq 2 -and $c.Text -match 'no remote' -and (Test-Path -LiteralPath $wt.local)) $c.Text
    $c = Invoke-Ps $Subject @('remove', '-Path', $wt.local, '-Repo', $main, '-Force')
    Assert 'C3 -Force removes it and prunes the registry' ($c.Code -eq 0 -and -not (Test-Path -LiteralPath $wt.local) -and
        (((Invoke-GitQuiet -C $main worktree list --porcelain) -join "`n") -notmatch 'proj-t9004bisect')) $c.Text
    $c = Invoke-Ps $Subject @('remove', '-Path', $wt.recent, '-Repo', $main)
    Assert 'C4 a pushed comparison tree is removed at once, whatever its age' ($c.Code -eq 0 -and -not (Test-Path -LiteralPath $wt.recent)) $c.Text

    # ---- D: health -----------------------------------------------------------
    Say 'D - health'
    $lo = Invoke-Ps $Health @('-DiskFreeGB', '5', '-DiskFloorGB', '20')
    Assert 'D1 a reading under the floor shows disk=low(...) on the line' ($lo.Text -match 'disk=low\(5GB\)') $lo.Lines[0]
    Assert 'D2 ...and degrades the run with the sweep command' ($lo.Code -ne 0 -and $lo.Text -match 'floor 20 GB' -and $lo.Text -match 'worktree-sweep\.ps1 sweep') $lo.Text
    $hi = Invoke-Ps $Health @('-DiskFreeGB', '500', '-DiskFloorGB', '20')
    Assert 'D3 a reading over the floor shows disk=<n>GB and no disk note' ($hi.Text -match 'disk=500GB' -and $hi.Text -notmatch 'floor 20 GB') $hi.Lines[0]
    . $Lib
    $ds = Get-RepoDiskState -Repo $Repo -FloorGB 20
    Assert 'D4 the real drive reads a number' ($ds.FreeGB -ge 0 -and $ds.Text -match '^disk=') $ds.Text

    # ---- E: wiring -----------------------------------------------------------
    Say 'E - wiring'
    $wd = Get-Content -LiteralPath (Join-Path $Repo 'scripts\go-loop-watchdog.ps1') -Raw
    Assert 'E1 the watchdog starts the sweep from lane a only, through the windowless helper' (
        $wd -match 'Start-StaleWorktreeSweepIfDue -Repo' -and $wd -match "\`$Lane -eq 'a'" -and $wd -match 'lib\\StaleWorktrees\.ps1')
    # The helper itself, against the sandbox repo (it has no scripts\, so the
    # hidden child it starts exits at once and touches nothing).
    $sStamp = Join-Path $main 'temp\worktree-sweep-launched.txt'
    $first = Start-StaleWorktreeSweepIfDue -Repo $main
    $vbsTxt = if (Test-Path -LiteralPath (Join-Path $main 'temp\worktree-sweep.vbs')) { Get-Content -LiteralPath (Join-Path $main 'temp\worktree-sweep.vbs') -Raw } else { '' }
    Assert 'E1b the helper starts one sweep and stamps the launch' ($first -eq $true -and (Test-Path -LiteralPath $sStamp))
    Assert 'E1c ...windowless: a wscript VBS running it with window style 0' ($vbsTxt -match 'shell\.Run ".*worktree-sweep\.ps1"" sweep .*", 0, False')
    Assert 'E1d a second call inside 6h starts nothing' ((Start-StaleWorktreeSweepIfDue -Repo $main) -eq $false)
    $go = Get-Content -LiteralPath (Join-Path $Repo 'go.md') -Raw
    Assert 'E2 go.md tells a turn to remove its own comparison tree' ($go -match 'worktree-sweep\.ps1 remove' -and $go -match 'T4602')
    foreach ($f in @($Subject, $Lib, $PSCommandPath)) {
        $src = Get-Content -LiteralPath $f -Raw
        Assert "E3 $(Split-Path -Leaf $f) is ASCII-only" ($src -notmatch '[^\x00-\x7F]')
    }
}
catch {
    Write-Host "  FAIL harness crashed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "    at $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
    $script:failures++
}
finally {
    if (Test-Path -LiteralPath $sandbox) {
        . $Lib
        Remove-TreeHard -Path $sandbox | Out-Null
    }
}

Complete-TestBody
if ($script:failures -eq 0 -and $script:skips -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo 'scripts\guard-due.ps1') `
        update -Guard worktree-sweep -Repo $Repo 2>&1 | ForEach-Object { "  $_" }
}

Say ''
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skips -Label 'WORKTREE-SWEEP'
