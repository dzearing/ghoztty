<#
.SYNOPSIS
    Remove the comparison worktrees the loop leaves behind (T4602).

.DESCRIPTION
    list    every worktree beside the main one, and whether it is sweepable
            and why (lane / open task / too new / unpushed HEAD ...)
    sweep   remove the sweepable ones, then `git worktree prune`.
            -DryRun names them and removes nothing. -IfDueHours <n> makes it
            a no-op unless n hours have passed since the last sweep (the
            watchdog calls it that way).
    remove  remove ONE comparison worktree now - the turn that made an A/B or
            bisect tree runs this in the same step that records the result.
            Refuses a lane, the tree it runs in, and a tree whose HEAD is on
            no remote branch (pass -Force for a throwaway local commit).
    disk    free space on the repo's drive (`disk=` on go-loop-health).

    The rules are in scripts\lib\StaleWorktrees.ps1. Acceptance:
    test\win32\worktree-sweep.ps1.
#>
param(
    [Parameter(Position = 0)][ValidateSet('list', 'sweep', 'remove', 'disk')][string]$Command = 'list',
    [string]$Path,
    [double]$MinAgeHours = 24,
    [double]$IfDueHours = 0,
    [double]$FloorGB = 20,
    [switch]$DryRun,
    [switch]$Force,
    [string]$Repo,
    [string]$TasksDir,
    [string[]]$ScanRoots,
    [string]$StatePath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\StaleWorktrees.ps1')
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if (-not $TasksDir) { $TasksDir = Join-Path $Repo 'docs\design\windows-parity-tasks' }
if (-not $StatePath) { $StatePath = Join-Path $Repo 'temp\worktree-sweep.json' }

function Format-Row($r) {
    "  $(if ($r.Sweepable) { 'SWEEP' } else { 'keep ' })  $($r.Path)  - $($r.Reason)"
}

switch ($Command) {
    'disk' {
        $d = Get-RepoDiskState -Repo $Repo -FloorGB $FloorGB
        "$($d.Text) drive=$($d.Drive) floor=$($d.FloorGB)GB"
        exit $(if ($d.Low) { 1 } else { 0 })
    }
    'list' {
        $a = @{ Repo = $Repo; TasksDir = $TasksDir; MinAgeHours = $MinAgeHours }
        if ($ScanRoots) { $a.ScanRoots = $ScanRoots }
        $rows = @(Get-StaleWorktrees @a)
        "WORKTREES $($rows.Count) beside the main one, $(@($rows | Where-Object Sweepable).Count) sweepable"
        foreach ($r in $rows) { Format-Row $r }
        exit 0
    }
    'sweep' {
        if ($IfDueHours -gt 0 -and (Test-Path -LiteralPath $StatePath)) {
            try {
                $st = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
                $since = ((Get-Date) - [datetime]$st.at).TotalHours
                if ($since -lt $IfDueHours) {
                    "SWEEP NOT DUE: last sweep $([math]::Round($since, 1))h ago (every $($IfDueHours)h)"
                    exit 0
                }
            } catch {}
        }
        $a = @{ Repo = $Repo; TasksDir = $TasksDir; MinAgeHours = $MinAgeHours; DryRun = $DryRun }
        if ($ScanRoots) { $a.ScanRoots = $ScanRoots }
        $res = Invoke-StaleWorktreeSweep @a
        $verb = if ($DryRun) { 'would remove' } else { 'removed' }
        "SWEEP $verb $($res.Removed.Count), failed $($res.Failed.Count), kept $($res.Kept.Count)$(if ($res.Pruned) { ', worktree registry pruned' })"
        foreach ($r in $res.Removed) { "  $verb $($r.Path) - $($r.Reason)" }
        foreach ($r in $res.Failed) { "  FAILED $($r.Path) - $($r.Error)" }
        if (-not $DryRun) {
            $dir = Split-Path -Parent $StatePath
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            [ordered]@{ at = (Get-Date).ToString('o'); removed = @($res.Removed | ForEach-Object Path); failed = @($res.Failed | ForEach-Object Path) } |
                ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding UTF8
        }
        exit $(if ($res.Failed.Count) { 1 } else { 0 })
    }
    'remove' {
        if (-not $Path) { 'REFUSED: remove needs -Path <worktree>'; exit 2 }
        if (-not (Test-Path -LiteralPath $Path)) { & git -C $Repo worktree prune 2>$null; "ABSENT: $Path (registry pruned)"; exit 0 }
        $full = (Resolve-Path -LiteralPath $Path).Path.TrimEnd('\')
        $name = Split-Path -Leaf $full
        $reg = @(Get-RegisteredWorktrees -Repo $Repo)
        $main = if ($reg.Count) { $reg[0].Path.TrimEnd('\') } else { (Resolve-Path $Repo).Path.TrimEnd('\') }
        $here = (Get-Location).Path.TrimEnd('\')
        if ((Test-WorktreeIsLaneName -Name $name) -or $full -ieq $main -or $full -ieq $here -or
            $full -ieq (Resolve-Path $Repo).Path.TrimEnd('\')) {
            "REFUSED: $full is a lane or the tree this runs in"; exit 2
        }
        $isOurs = $reg | Where-Object { $_.Path.TrimEnd('\') -ieq $full }
        if (-not $isOurs -and -not (Test-Path -LiteralPath (Join-Path $full '.git') -PathType Leaf)) {
            "REFUSED: $full is not a worktree of this repo"; exit 2
        }
        if (-not $Force) {
            $head = (& git -C $full rev-parse HEAD 2>$null)
            if ($head -and @(& git -C $Repo branch -r --contains $head 2>$null).Count -eq 0) {
                "REFUSED: HEAD $head of $full is on no remote branch - push it, or pass -Force to drop it"; exit 2
            }
        }
        $res = Remove-TreeHard -Path $full
        & git -C $Repo worktree prune 2>$null
        if ($res.Removed) { "REMOVED $full ($($res.Method))"; exit 0 }
        "FAILED $full - $($res.Error)"; exit 1
    }
}
