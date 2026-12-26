<#
.SYNOPSIS
    Find and remove the comparison worktrees the loop leaves behind, and say
    how much room is left on the repo's drive (T4602).

.DESCRIPTION
    Every A/B, base and bisect run makes a worktree beside the lanes
    (D:\git\ghoztty-t1473base, ghoztty-t4583-head, .t1036-control ...) and
    nothing ever took one away. On 2026-12-25 there were 50 such folders, 70
    registered worktrees, and their .zig-cache + zig-out held 65.2 GB; D: was
    down to 10 GB and the controller had to pause the loop.

    A worktree is SWEEPABLE only when every one of these holds:
      - it is not a lane: never the main worktree, never `ghoztty` or
        `ghoztty-<one letter>` (the lane trees), never the tree this runs in;
      - its folder name carries a task id (`t1473`, `T4583`), that task's file
        exists, and its status is closed (`done` or `skipped...`) - an open
        task, an unknown task or no id at all keeps the tree;
      - nothing has written to it for -MinAgeHours (24 by default);
      - its HEAD is already on a remote-tracking branch, so removing the tree
        cannot lose a commit.
    Everything else is listed with the reason it is kept.

    Removal is `Remove-TreeHard` on the folder (a .zig-cache defeats plain
    Remove-Item often enough to matter; HardDelete.ps1 says why), then
    `git worktree prune` so the registry agrees with the disk.
#>

. (Join-Path $PSScriptRoot 'HardDelete.ps1')

function Get-WorktreeTaskId {
    param([Parameter(Mandatory)][string]$Name)
    $m = [regex]::Match($Name, '(?i)(?:^|[^a-z0-9])t(\d{2,5})(?=$|[^0-9])')
    if ($m.Success) { return "T$($m.Groups[1].Value)" }
    return ''
}

function Test-WorktreeIsLaneName {
    param([Parameter(Mandatory)][string]$Name)
    return ($Name -match '^(?i)ghoztty(-[a-z])?$')
}

function Get-TaskStatusFromFile {
    param([Parameter(Mandatory)][string]$TasksDir, [Parameter(Mandatory)][string]$TaskId)
    $f = Join-Path $TasksDir "$TaskId.md"
    if (-not (Test-Path -LiteralPath $f)) { return '' }
    $seen = $false
    foreach ($line in [System.IO.File]::ReadLines($f)) {
        if ($line -match '^status:\s*"?([^"]*)"?\s*$') { return $Matches[1].Trim() }
        if ($line -eq '---' -and $seen) { break }
        if ($line -eq '---') { $seen = $true }
    }
    return ''
}

function Get-WorktreeLastWrite {
    # NOT the folder's own mtime: deleting a .zig-cache to free space bumps it,
    # and on 2026-12-25 that made 50 month-old trees read "written 19 h ago".
    # What moves when the tree is USED is git's per-worktree index/HEAD (any
    # checkout, status or commit) and zig's build output (every build adds
    # manifests under .zig-cache\h and objects under .zig-cache\o).
    param([Parameter(Mandatory)][string]$Path)
    $newest = [datetime]::MinValue
    $probe = @((Join-Path $Path '.zig-cache\h'), (Join-Path $Path '.zig-cache\o'), (Join-Path $Path 'zig-out\bin'))
    $gf = Join-Path $Path '.git'
    if (Test-Path -LiteralPath $gf -PathType Leaf) {
        $txt = [System.IO.File]::ReadAllText($gf)
        if ($txt -match 'gitdir:\s*(.+)') {
            $gd = $Matches[1].Trim()
            if (-not [System.IO.Path]::IsPathRooted($gd)) { $gd = Join-Path $Path $gd }
            $probe += @((Join-Path $gd 'index'), (Join-Path $gd 'HEAD'))
        }
    }
    $found = $false
    foreach ($p in $probe) {
        if (Test-Path -LiteralPath $p) {
            $t = (Get-Item -LiteralPath $p -Force).LastWriteTime
            if ($t -gt $newest) { $newest = $t }
            $found = $true
        }
    }
    # Nothing to read (a pruned orphan with no build output): fall back to the
    # folder itself rather than calling it infinitely old.
    if (-not $found) { $newest = (Get-Item -LiteralPath $Path -Force).LastWriteTime }
    return $newest
}

function Get-RegisteredWorktrees {
    param([Parameter(Mandatory)][string]$Repo)
    $out = @(& git -C $Repo worktree list --porcelain 2>$null)
    $list = @()
    $cur = $null
    foreach ($l in $out) {
        if ($l -like 'worktree *') {
            if ($cur) { $list += [pscustomobject]$cur }
            $cur = @{ Path = ($l.Substring(9) -replace '/', '\'); Head = ''; Branch = ''; Prunable = $false }
        } elseif ($cur -and $l -like 'HEAD *') { $cur.Head = $l.Substring(5) }
        elseif ($cur -and $l -like 'branch *') { $cur.Branch = $l.Substring(7) }
        elseif ($cur -and $l -like 'prunable*') { $cur.Prunable = $true }
    }
    if ($cur) { $list += [pscustomobject]$cur }
    return $list
}

function Get-StaleWorktrees {
    <#
    .OUTPUTS
        One row per worktree beside the main one: Path, Name, TaskId,
        TaskStatus, LastWrite, AgeHours, Sweepable, Reason.
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$TasksDir = (Join-Path $Repo 'docs\design\windows-parity-tasks'),
        [double]$MinAgeHours = 24,
        [datetime]$Now = (Get-Date),
        # Folders to consider beyond the registry (orphans whose .git file
        # points into this repo but whose registration was already pruned).
        [string[]]$ScanRoots = @((Split-Path -Parent (Resolve-Path -LiteralPath $Repo).Path))
    )
    $repoFull = (Resolve-Path -LiteralPath $Repo).Path.TrimEnd('\')
    $here = (Get-Location).Path.TrimEnd('\')
    $reg = @(Get-RegisteredWorktrees -Repo $repoFull)
    $mainPath = if ($reg.Count) { $reg[0].Path.TrimEnd('\') } else { $repoFull }
    $gitCommon = (& git -C $repoFull rev-parse --path-format=absolute --git-common-dir 2>$null)
    $gitCommon = if ($gitCommon) { ($gitCommon -replace '/', '\').TrimEnd('\') } else { Join-Path $repoFull '.git' }

    $cands = @{}
    foreach ($w in $reg) {
        if (-not (Test-Path -LiteralPath $w.Path)) { continue }   # prune handles these
        $cands[$w.Path.TrimEnd('\').ToLowerInvariant()] = $w
    }
    foreach ($root in $ScanRoots) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
            $key = $d.FullName.TrimEnd('\').ToLowerInvariant()
            if ($cands.ContainsKey($key)) { continue }
            $gf = Join-Path $d.FullName '.git'
            if (-not (Test-Path -LiteralPath $gf -PathType Leaf)) { continue }
            $txt = [System.IO.File]::ReadAllText($gf)
            if ($txt -notmatch 'gitdir:\s*(.+)') { continue }
            $gd = ($Matches[1].Trim() -replace '/', '\')
            if (-not $gd.StartsWith($gitCommon + '\worktrees\', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $cands[$key] = [pscustomobject]@{ Path = $d.FullName; Head = ''; Branch = ''; Prunable = $true }
        }
    }

    $rows = @()
    foreach ($w in $cands.Values) {
        $path = $w.Path.TrimEnd('\')
        $name = Split-Path -Leaf $path
        $lower = $path.ToLowerInvariant()
        $tid = Get-WorktreeTaskId -Name $name
        $status = if ($tid) { Get-TaskStatusFromFile -TasksDir $TasksDir -TaskId $tid } else { '' }
        $last = Get-WorktreeLastWrite -Path $path
        $age = [math]::Round(($Now - $last).TotalHours, 1)
        $reason = ''
        if ($lower -eq $mainPath.ToLowerInvariant() -or $lower -eq $repoFull.ToLowerInvariant() -or $lower -eq $here.ToLowerInvariant()) {
            $reason = 'lane: the main worktree or the one this runs in'
        } elseif (Test-WorktreeIsLaneName -Name $name) {
            $reason = 'lane: a loop lane tree'
        } elseif (-not $tid) {
            $reason = 'no task id in the folder name'
        } elseif (-not $status) {
            $reason = "no task file for $tid"
        } elseif ($status -notmatch '^(done|skipped)') {
            $reason = "$tid is still open ($status)"
        } elseif ($age -lt $MinAgeHours) {
            $reason = "written $age h ago (under $MinAgeHours h)"
        } else {
            $head = $w.Head
            if (-not $head) { $head = (& git -C $path rev-parse HEAD 2>$null) }
            if ($head) {
                $on = @(& git -C $repoFull branch -r --contains $head 2>$null)
                if ($on.Count -eq 0) { $reason = "HEAD $($head.Substring(0, [Math]::Min(10, $head.Length))) is on no remote branch" }
            }
        }
        $rows += [pscustomobject]@{
            Path = $path; Name = $name; TaskId = $tid; TaskStatus = $status
            LastWrite = $last; AgeHours = $age
            Sweepable = (-not $reason); Reason = $(if ($reason) { $reason } else { "$tid closed, idle $age h" })
        }
    }
    return @($rows | Sort-Object AgeHours -Descending)
}

function Get-TreeBuildBytes {
    # Only the build output: that is what fills the drive, and walking a whole
    # source tree would make the health check slow for nothing.
    param([Parameter(Mandatory)][string]$Path)
    $sum = [long]0
    foreach ($sub in @('.zig-cache', 'zig-out')) {
        $p = Join-Path $Path $sub
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            foreach ($f in [System.IO.Directory]::EnumerateFiles((ConvertTo-ExtendedPath -Path $p), '*', [System.IO.SearchOption]::AllDirectories)) {
                try { $sum += ([System.IO.FileInfo]::new($f)).Length } catch {}
            }
        } catch {}
    }
    return $sum
}

function Invoke-StaleWorktreeSweep {
    <#
    .OUTPUTS
        Removed (rows), Failed (rows with Error), Kept (rows), Pruned (bool).
    #>
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$TasksDir = (Join-Path $Repo 'docs\design\windows-parity-tasks'),
        [double]$MinAgeHours = 24,
        [string[]]$ScanRoots,
        [switch]$DryRun
    )
    $args2 = @{ Repo = $Repo; TasksDir = $TasksDir; MinAgeHours = $MinAgeHours }
    if ($PSBoundParameters.ContainsKey('ScanRoots')) { $args2.ScanRoots = $ScanRoots }
    $rows = @(Get-StaleWorktrees @args2)
    $removed = @(); $failed = @()
    foreach ($r in @($rows | Where-Object { $_.Sweepable })) {
        if ($DryRun) { $removed += $r; continue }
        $res = Remove-TreeHard -Path $r.Path
        if ($res.Removed) { $removed += $r }
        else { $failed += ($r | Add-Member -NotePropertyName Error -NotePropertyValue $res.Error -PassThru) }
    }
    $pruned = $false
    if (-not $DryRun) { & git -C $Repo worktree prune 2>$null; $pruned = ($LASTEXITCODE -eq 0) }
    return [pscustomobject]@{
        Removed = $removed; Failed = $failed
        Kept = @($rows | Where-Object { -not $_.Sweepable }); Pruned = $pruned; DryRun = [bool]$DryRun
    }
}

function Get-RepoDiskState {
    <#
    .OUTPUTS
        Drive, FreeGB, FloorGB, Low (bool), Text (`disk=<n>GB` or `disk=low(<n>GB)`).
    #>
    param([Parameter(Mandatory)][string]$Repo, [double]$FloorGB = 20, [double]$FreeGBOverride = -1)
    $root = [System.IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Repo).Path)
    $free = $FreeGBOverride
    if ($free -lt 0) {
        try { $free = [math]::Round(([System.IO.DriveInfo]::new($root)).AvailableFreeSpace / 1GB, 1) } catch { $free = -1 }
    }
    $low = ($free -ge 0 -and $free -lt $FloorGB)
    $text = if ($free -lt 0) { 'disk=unknown' } elseif ($low) { "disk=low($($free)GB)" } else { "disk=$($free)GB" }
    return [pscustomobject]@{ Drive = $root.TrimEnd('\'); FreeGB = $free; FloorGB = $FloorGB; Low = $low; Text = $text }
}

function Start-StaleWorktreeSweepIfDue {
    <#
    .SYNOPSIS
        The watchdog's call (T4602): start `worktree-sweep.ps1 sweep` when 6h
        have passed since the last LAUNCH, with no window.
    .DESCRIPTION
        Gated on the launch stamp, not the sweep's own record, so a sweep that
        dies before writing its record is not relaunched every tick. Started
        the T1198 way - a one-shot VBS under wscript.exe, which has no console -
        because `Start-Process powershell -WindowStyle Hidden` flashes a console
        and can take focus (go-loop-guard X11c refuses it in the watchdog).
    .OUTPUTS
        $true when it started one, $false when not due.
    #>
    param([Parameter(Mandatory)][string]$Repo, [double]$EveryHours = 6)
    $dir = Join-Path $Repo 'temp'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $stamp = Join-Path $dir 'worktree-sweep-launched.txt'
    if ((Test-Path -LiteralPath $stamp) -and
        ((Get-Date) - (Get-Item -LiteralPath $stamp).LastWriteTime).TotalHours -lt $EveryHours) { return $false }
    [System.IO.File]::WriteAllText($stamp, (Get-Date).ToString('o'))
    $script = Join-Path $Repo 'scripts\worktree-sweep.ps1'
    $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" sweep -Repo "{1}" -IfDueHours {2}' -f $script, $Repo, $EveryHours
    $vbs = Join-Path $dir 'worktree-sweep.vbs'
    $body = @(
        "' GENERATED by scripts\lib\StaleWorktrees.ps1 (T4602) - rewritten on every start.",
        'Option Explicit',
        'Dim shell',
        'Set shell = CreateObject("WScript.Shell")',
        ('shell.Run "' + $cmd.Replace('"', '""') + '", 0, False')
    )
    [System.IO.File]::WriteAllText($vbs, (($body -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
    Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', '//Nologo', "`"$vbs`"") | Out-Null
    return $true
}
