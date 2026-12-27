<#
.SYNOPSIS
    Prune the repo's own temp\ folder (T4615).

.DESCRIPTION
    list    every candidate folder under temp\ and whether it is sweepable
            and why (open task / named in an open task / too new / a link).
    sweep   remove the sweepable ones, measure what temp\ holds afterwards,
            and record both in temp\temp-sweep.json (go-loop-health reads
            `temp=` from it). -DryRun names them and removes nothing.
            -IfDueHours <n> makes it a no-op unless n hours have passed since
            the last sweep (the watchdog calls it that way).
    size    measure temp\ now (walks every file; minutes on a full folder).

    The rules are in scripts\lib\TempRetention.ps1. Acceptance:
    test\win32\temp-sweep.ps1.
#>
param(
    [Parameter(Position = 0)][ValidateSet('list', 'sweep', 'size')][string]$Command = 'list',
    [double]$ClosedDays = 3,
    [double]$MaxDays = 14,
    [double]$IfDueHours = 0,
    [switch]$DryRun,
    [switch]$All,
    [string]$Repo,
    [string]$TempRoot,
    [string]$TasksDir,
    [string]$StatePath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\TempRetention.ps1')
if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }
if (-not $TempRoot) { $TempRoot = Join-Path $Repo 'temp' }
if (-not $TasksDir) { $TasksDir = Join-Path $Repo 'docs\design\windows-parity-tasks' }
if (-not $StatePath) { $StatePath = Join-Path $TempRoot 'temp-sweep.json' }

function Format-Row($r) {
    $where = if ($r.Container) { "$($r.Container)\$($r.Name)" } else { $r.Name }
    "  $(if ($r.Sweepable) { 'SWEEP' } else { 'keep ' })  $where  - $($r.Reason)"
}
function GB([long]$b) { [math]::Round($b / 1GB, 2) }

switch ($Command) {
    'size' {
        "TEMP $(GB (Get-TempFolderBytes -Path $TempRoot)) GB in $TempRoot"
        exit 0
    }
    'list' {
        $rows = @(Get-TempRetentionRows -TempRoot $TempRoot -TasksDir $TasksDir -ClosedDays $ClosedDays -MaxDays $MaxDays)
        "TEMP FOLDERS $($rows.Count) candidates, $(@($rows | Where-Object Sweepable).Count) sweepable (closed task + $ClosedDays d, or $MaxDays d)"
        foreach ($r in $rows) { if ($All -or $r.Sweepable) { Format-Row $r } }
        if (-not $All) { "  (kept rows hidden; -All lists them with their reasons)" }
        exit 0
    }
    'sweep' {
        if ($IfDueHours -gt 0 -and (Test-Path -LiteralPath $StatePath)) {
            try {
                $st = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
                $since = ((Get-Date) - [datetime]$st.at).TotalHours
                if ($since -lt $IfDueHours) {
                    "SWEEP NOT DUE: last temp sweep $([math]::Round($since, 1))h ago (every $($IfDueHours)h)"
                    exit 0
                }
            } catch {}
        }
        $res = Invoke-TempRetentionSweep -TempRoot $TempRoot -TasksDir $TasksDir -ClosedDays $ClosedDays -MaxDays $MaxDays -DryRun:$DryRun
        $verb = if ($DryRun) { 'would remove' } else { 'removed' }
        $freedText = if ($DryRun) { '' } else { ", freed $(GB $res.FreedBytes) GB" }
        "TEMP SWEEP $verb $($res.Removed.Count), failed $($res.Failed.Count), kept $($res.Kept.Count)$freedText"
        foreach ($r in $res.Removed) { "  $verb $($r.Path) - $($r.Reason)" }
        foreach ($r in $res.Failed) { "  FAILED $($r.Path) - $($r.Error)" }
        if (-not $DryRun) {
            $after = Get-TempFolderBytes -Path $TempRoot
            "TEMP now $(GB $after) GB"
            if (-not (Test-Path -LiteralPath $TempRoot)) { New-Item -ItemType Directory -Path $TempRoot -Force | Out-Null }
            [ordered]@{
                at = (Get-Date).ToString('o'); temp_gb = (GB $after); freed_gb = (GB $res.FreedBytes)
                removed = @($res.Removed | ForEach-Object Path); failed = @($res.Failed | ForEach-Object Path)
            } | ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding UTF8
        }
        exit $(if ($res.Failed.Count) { 1 } else { 0 })
    }
}
