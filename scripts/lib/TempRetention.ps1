<#
.SYNOPSIS
    Retention for the repo's own temp\ folder (T4615).

.DESCRIPTION
    temp\ is git-ignored, so nothing in the tracker ever saw it grow: on
    2026-12-26 it held 98 GB in 3,097 entries (night films, repro captures,
    A/B release builds, harness-floor run folders back to September) and it was
    the main reason D: kept falling.

    The candidates are FOLDERS only - the loose files at the top of temp\ are
    locks, stamps, ledgers and logs (60 MB in all) and are never touched:
      - every folder directly under temp\, except the CONTAINERS below;
      - every folder directly inside a container. A container is a folder a
        script writes its runs into (temp\scratch, temp\harness-floor\<stamp>,
        temp\chainfold-live\<stamp> ...). The container itself, and any file
        in it (harness-floor\last-full.json), is never removed.

    A candidate is SWEEPABLE only when every one of these holds:
      - it is not a link (a junction is skipped, never followed);
      - its name is not quoted anywhere in an OPEN task's file;
      - if its name carries a task id (`t2516-before`, `T3484-proof`), that
        task is closed (`done`/`skipped...`) and nothing has written to the
        folder for -ClosedDays (3); an open or unknown task keeps it;
      - with no task id, nothing has written to it for -MaxDays (14).
    A closed task's folder also goes at -MaxDays whatever happened.

    "Written" is the newest mtime of the folder and its immediate children:
    a run folder is written once, and walking every file of a 10 GB film to
    date it would make the list slow for nothing.
#>

. (Join-Path $PSScriptRoot 'HardDelete.ps1')
. (Join-Path $PSScriptRoot 'StaleWorktrees.ps1')

# Folders a script writes its runs INTO. Pruned by child, never removed.
$script:TempContainers = @(
    'scratch', 'harness-floor', 'suite-runs', 'wsl-run',
    'chainfold-live', 'frame-lab', 'divider-flicker', 'divider-ghost',
    'blade-fold-film', 'fullscreen-guard'
)

function Get-TempContainers { return $script:TempContainers }

function Get-OpenTaskText {
    # One lower-cased blob of every open task's file, so "is this folder named
    # by an open task" is a substring test rather than 4,000 file reads per
    # candidate.
    param([Parameter(Mandatory)][string]$TasksDir)
    $sb = New-Object System.Text.StringBuilder
    if (-not (Test-Path -LiteralPath $TasksDir)) { return '' }
    foreach ($f in [System.IO.Directory]::EnumerateFiles($TasksDir, 'T*.md')) {
        $id = [System.IO.Path]::GetFileNameWithoutExtension($f)
        $st = Get-TaskStatusFromFile -TasksDir $TasksDir -TaskId $id
        if ($st -match '^(done|skipped)') { continue }
        [void]$sb.Append([System.IO.File]::ReadAllText($f).ToLowerInvariant()).Append("`n")
    }
    return $sb.ToString()
}

function Get-TempFolderLastWrite {
    param([Parameter(Mandatory)][string]$Path)
    $newest = (Get-Item -LiteralPath $Path -Force).LastWriteTime
    try {
        foreach ($e in [System.IO.Directory]::EnumerateFileSystemEntries((ConvertTo-ExtendedPath -Path $Path))) {
            $t = [System.IO.File]::GetLastWriteTime($e)
            if ($t -gt $newest) { $newest = $t }
        }
    } catch {}
    return $newest
}

function Get-TempFolderBytes {
    param([Parameter(Mandatory)][string]$Path)
    $sum = [long]0
    try {
        foreach ($f in [System.IO.Directory]::EnumerateFiles((ConvertTo-ExtendedPath -Path $Path), '*', [System.IO.SearchOption]::AllDirectories)) {
            try { $sum += ([System.IO.FileInfo]::new($f)).Length } catch {}
        }
    } catch {}
    return $sum
}

function Get-TempRetentionRows {
    <#
    .OUTPUTS
        One row per candidate folder: Path, Name, Container, TaskId,
        TaskStatus, LastWrite, AgeDays, Sweepable, Reason.
    #>
    param(
        [Parameter(Mandatory)][string]$TempRoot,
        [Parameter(Mandatory)][string]$TasksDir,
        [double]$ClosedDays = 3,
        [double]$MaxDays = 14,
        [datetime]$Now = (Get-Date)
    )
    if (-not (Test-Path -LiteralPath $TempRoot)) { return @() }
    $open = Get-OpenTaskText -TasksDir $TasksDir
    $cands = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $TempRoot -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($script:TempContainers -contains $d.Name.ToLowerInvariant()) {
            foreach ($c in @(Get-ChildItem -LiteralPath $d.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
                $cands += [pscustomobject]@{ Item = $c; Container = $d.Name }
            }
        } else {
            $cands += [pscustomobject]@{ Item = $d; Container = '' }
        }
    }
    $rows = @()
    foreach ($c in $cands) {
        $d = $c.Item
        $name = $d.Name
        $tid = Get-WorktreeTaskId -Name $name
        $status = if ($tid) { Get-TaskStatusFromFile -TasksDir $TasksDir -TaskId $tid } else { '' }
        $isLink = [bool]($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        $last = if ($isLink) { $d.LastWriteTime } else { Get-TempFolderLastWrite -Path $d.FullName }
        $age = [math]::Round(($Now - $last).TotalDays, 1)
        $closed = ($status -match '^(done|skipped)')
        # A name of three characters or fewer would match half the corpus; such
        # a folder is decided by age alone.
        $named = ($name.Length -ge 4 -and $open.Contains($name.ToLowerInvariant()))
        $reason = ''
        $why = ''
        if ($isLink) { $reason = 'a link (never followed)' }
        elseif ($named) { $reason = 'named in an open task''s file' }
        elseif ($tid -and -not $status) { $reason = "no task file for $tid" }
        elseif ($tid -and -not $closed) { $reason = "$tid is still open ($status)" }
        elseif ($tid -and $age -lt $ClosedDays) { $reason = "$tid closed, but written $age d ago (under $ClosedDays d)" }
        elseif ($tid) { $why = "$tid closed ($status), idle $age d" }
        elseif ($age -lt $MaxDays) { $reason = "no task id, written $age d ago (under $MaxDays d)" }
        else { $why = "no task id, idle $age d (over $MaxDays d)" }
        $rows += [pscustomobject]@{
            Path = $d.FullName; Name = $name; Container = $c.Container
            TaskId = $tid; TaskStatus = $status; LastWrite = $last; AgeDays = $age
            Sweepable = (-not $reason); Reason = $(if ($reason) { $reason } else { $why })
        }
    }
    return @($rows | Sort-Object AgeDays -Descending)
}

function Invoke-TempRetentionSweep {
    <#
    .OUTPUTS
        Removed (rows with Bytes), Failed (rows with Error), Kept (rows),
        FreedBytes, DryRun.
    #>
    param(
        [Parameter(Mandatory)][string]$TempRoot,
        [Parameter(Mandatory)][string]$TasksDir,
        [double]$ClosedDays = 3,
        [double]$MaxDays = 14,
        [switch]$DryRun,
        [switch]$Measure
    )
    $rows = @(Get-TempRetentionRows -TempRoot $TempRoot -TasksDir $TasksDir -ClosedDays $ClosedDays -MaxDays $MaxDays)
    $removed = @(); $failed = @(); $freed = [long]0
    foreach ($r in @($rows | Where-Object { $_.Sweepable })) {
        $bytes = if ($Measure -or -not $DryRun) { Get-TempFolderBytes -Path $r.Path } else { [long]0 }
        $r | Add-Member -NotePropertyName Bytes -NotePropertyValue $bytes -Force
        if ($DryRun) { $removed += $r; $freed += $bytes; continue }
        $res = Remove-TreeHard -Path $r.Path
        if ($res.Removed) { $removed += $r; $freed += $bytes }
        else { $failed += ($r | Add-Member -NotePropertyName Error -NotePropertyValue $res.Error -PassThru -Force) }
    }
    return [pscustomobject]@{
        Removed = $removed; Failed = $failed
        Kept = @($rows | Where-Object { -not $_.Sweepable }); FreedBytes = $freed; DryRun = [bool]$DryRun
    }
}

function Get-TempSweepRecord {
    <#
    .SYNOPSIS
        The last sweep's record, for go-loop-health's `temp=` field: what temp\
        measured after it, and when. Reading it costs one small file, so the
        health line never walks 100 GB to report a size.
    .OUTPUTS
        $null when no sweep has recorded, else At, AgeHours, TempGB, FreedGB,
        Removed, Text (`temp=<n>GB` / `temp=unknown`).
    #>
    param([Parameter(Mandatory)][string]$StatePath)
    if (-not (Test-Path -LiteralPath $StatePath)) {
        return [pscustomobject]@{ At = $null; AgeHours = $null; TempGB = -1; FreedGB = 0; Removed = 0; Text = 'temp=unknown' }
    }
    try {
        $st = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
        $at = [datetime]$st.at
        $gb = [double]$st.temp_gb
        return [pscustomobject]@{
            At = $at; AgeHours = [math]::Round(((Get-Date) - $at).TotalHours, 1)
            TempGB = $gb; FreedGB = [double]$st.freed_gb; Removed = @($st.removed).Count
            Text = $(if ($gb -ge 0) { "temp=$($gb)GB" } else { 'temp=unknown' })
        }
    } catch {
        return [pscustomobject]@{ At = $null; AgeHours = $null; TempGB = -1; FreedGB = 0; Removed = 0; Text = 'temp=unknown' }
    }
}

function Start-TempSweepIfDue {
    <#
    .SYNOPSIS
        The watchdog's call (T4615): start `temp-sweep.ps1 sweep` when 6h have
        passed since the last LAUNCH, with no window - the T4602 shape
        (Start-StaleWorktreeSweepIfDue says why it is a wscript VBS).
    .OUTPUTS
        $true when it started one, $false when not due.
    #>
    param([Parameter(Mandatory)][string]$Repo, [double]$EveryHours = 6)
    $dir = Join-Path $Repo 'temp'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $stamp = Join-Path $dir 'temp-sweep-launched.txt'
    if ((Test-Path -LiteralPath $stamp) -and
        ((Get-Date) - (Get-Item -LiteralPath $stamp).LastWriteTime).TotalHours -lt $EveryHours) { return $false }
    [System.IO.File]::WriteAllText($stamp, (Get-Date).ToString('o'))
    $script = Join-Path $Repo 'scripts\temp-sweep.ps1'
    $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" sweep -Repo "{1}" -IfDueHours {2}' -f $script, $Repo, $EveryHours
    $vbs = Join-Path $dir 'temp-sweep.vbs'
    $body = @(
        "' GENERATED by scripts\lib\TempRetention.ps1 (T4615) - rewritten on every start.",
        'Option Explicit',
        'Dim shell',
        'Set shell = CreateObject("WScript.Shell")',
        ('shell.Run "' + $cmd.Replace('"', '""') + '", 0, False')
    )
    [System.IO.File]::WriteAllText($vbs, (($body -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
    Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', '//Nologo', "`"$vbs`"") | Out-Null
    return $true
}
