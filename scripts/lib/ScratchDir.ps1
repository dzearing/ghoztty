# Where a probe script writes bulky output (film frames, captures) by default.
#
# T3937: on 2026-11-29 C: reached 0.2 GB free and every zig build on the box
# died with a bare 'error: Unexpected'. Part of what filled it was the
# glide-film probes (scripts\comp-glide-hold-onscreen.ps1,
# scripts\comp-present-glide.ps1) defaulting -OutDir to
# %TEMP%\ghoztty-comp-glide-<pid>: up to ~1 GB of BMP frames per run, on the
# system drive, never pruned. %TEMP% belongs to the user's session and sits on
# C:, which is the drive this box runs out of; the repo drive is where builds
# already live and has the room.
#
# Resolve-RepoScratchDir hands out <repo>\temp\scratch\<Name>-<Tag> (temp\ is
# gitignored) and prunes only its OWN older siblings - directories under that
# same scratch root whose name starts with "<Name>-" - keeping the newest
# $Keep. It never looks outside <repo>\temp\scratch, so it cannot delete
# anything a person or another program put anywhere else.
#
# Acceptance: test\win32\scratch-dir.ps1.

function Get-RepoScratchRoot {
    param([Parameter(Mandatory = $true)][string]$RepoPath)
    return (Join-Path ([System.IO.Path]::GetFullPath($RepoPath)) 'temp\scratch')
}

function Resolve-RepoScratchDir {
    <#
        Create and return <repo>\temp\scratch\<Name>-<Tag>, after pruning older
        "<Name>-*" directories under the same root so at most $Keep remain
        (this new one included). Returns the full path.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$Tag = "$PID",
        # How many runs' output to keep, the new one included. A failed run's
        # frames are the evidence somebody reads next, so this is not 1.
        [int]$Keep = 4
    )
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw "Resolve-RepoScratchDir: unsafe name '$Name'" }
    if ($Tag -notmatch '^[A-Za-z0-9._-]+$') { throw "Resolve-RepoScratchDir: unsafe tag '$Tag'" }
    if ($Keep -lt 1) { $Keep = 1 }

    $root = Get-RepoScratchRoot -RepoPath $RepoPath
    $dir = Join-Path $root "$Name-$Tag"
    if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }

    # A junction is never a run of ours and never a candidate: Remove-Item
    # -Recurse follows one into whatever it points at.
    $older = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name.StartsWith("$Name-", [System.StringComparison]::OrdinalIgnoreCase) -and
            $_.FullName -ne $dir -and
            -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        } |
        Sort-Object LastWriteTimeUtc -Descending)
    $survivors = $Keep - 1
    for ($i = $survivors; $i -lt $older.Count; $i++) {
        $victim = $older[$i]
        # Belt and braces: only a direct child of the scratch root.
        if ((Split-Path -Parent $victim.FullName) -ne $root) { continue }
        try { Remove-Item -LiteralPath $victim.FullName -Recurse -Force -ErrorAction Stop } catch { }
    }

    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

# ---------------------------------------------------------------------------
# T4327: a turn-CHOSEN out dir still landed on C:.
#
# T3937 moved two probes' DEFAULT off %TEMP%, but on 2026-12-13 C: was back at
# 1.1 GB free: 59 directories named t<taskid>-<label>-<pid> (15.5 GB of film
# frames) that turns had passed as -OutDir, plus the other film probes whose
# own defaults still pointed at %TEMP%. So every film probe now resolves its
# -OutDir through Resolve-ProbeOutDir, and the claim names whatever is left in
# %TEMP% (Get-TempProbeOutput) with a command that MOVES it to the repo drive
# (Move-TempProbeOutput). A move is reversible; nothing here deletes.
# ---------------------------------------------------------------------------

function Test-PathUnder {
    param([string]$Path, [string]$Root)
    if (-not $Path -or -not $Root) { return $false }
    $p = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    $r = [System.IO.Path]::GetFullPath($Root).TrimEnd('\')
    return ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase) -or
        $p.StartsWith("$r\", [System.StringComparison]::OrdinalIgnoreCase))
}

function Resolve-ProbeOutDir {
    <#
        Where a film/probe script writes. Returns a full path and creates it.

          - no -OutDir: Resolve-RepoScratchDir (<repo>\temp\scratch\<Name>-<pid>,
            older runs of the same name pruned).
          - an -OutDir under %TEMP% while %TEMP% is on a different drive from
            the repo, and the directory does not already hold files: it is
            REDIRECTED to <repo>\temp\scratch\<its leaf name>, with a line
            saying so. Never pruned - the name was the turn's choice.
          - anything else (on the repo drive, elsewhere, or an existing
            directory being re-scored): used as given.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$OutDir,
        [string]$TempPath = $env:TEMP,
        [switch]$Quiet
    )
    if (-not $OutDir) {
        return (Resolve-RepoScratchDir -RepoPath $RepoPath -Name $Name)
    }
    $full = [System.IO.Path]::GetFullPath($OutDir)
    $repoFull = [System.IO.Path]::GetFullPath($RepoPath)
    $redirect = $false
    if ($TempPath -and (Test-PathUnder -Path $full -Root $TempPath)) {
        $tempDrive = Split-Path -Qualifier ([System.IO.Path]::GetFullPath($TempPath))
        $repoDrive = Split-Path -Qualifier $repoFull
        $hasFiles = $false
        if (Test-Path -LiteralPath $full -PathType Container) {
            $hasFiles = $null -ne (Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue | Select-Object -First 1)
        }
        $redirect = ($tempDrive -ne $repoDrive) -and -not $hasFiles
    }
    if ($redirect) {
        $leaf = Split-Path -Leaf $full
        $leaf = ($leaf -replace '[^A-Za-z0-9._-]', '_')
        if (-not $leaf -or $leaf -match '^\.+$') { $leaf = "$Name-$PID" }
        $target = Join-Path (Get-RepoScratchRoot -RepoPath $RepoPath) $leaf
        if (-not $Quiet) {
            Write-Host "  out dir: $full is under %TEMP% on the system drive - writing to $target instead (T4327)"
        }
        $full = $target
    }
    New-Item -ItemType Directory -Path $full -Force | Out-Null
    return $full
}

# Directory names a film/probe run leaves in %TEMP%: the turn-chosen
# t<taskid>-* shape, and the defaults the probes used before T4327.
$script:TempProbeOutputPattern = '^(t\d+-|ghoztty-(bell-fade|comp-[a-z-]*onscreen|comp-glide|comp-onscreen|glow-film|glass-viewer-onscreen|hero-glide|resize-sync|scrollbar-fade|divider-onscreen|sbs-demo)\b)'

function Get-TempProbeOutput {
    <#
        Film/probe output directories sitting in %TEMP%, older than
        -MinAgeHours (a younger one may belong to a run still going). Returns
        objects with Name, Path, Bytes, LastWriteTime. Never a junction.
    #>
    param(
        [string]$TempPath = $env:TEMP,
        [double]$MinAgeHours = 24,
        [switch]$NoSize
    )
    if (-not $TempPath -or -not (Test-Path -LiteralPath $TempPath)) { return @() }
    $cut = (Get-Date).AddHours(-$MinAgeHours)
    $out = @()
    foreach ($d in @(Get-ChildItem -LiteralPath $TempPath -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($d.Name -notmatch $script:TempProbeOutputPattern) { continue }
        if ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
        if ($d.LastWriteTime -gt $cut) { continue }
        $bytes = 0L
        if (-not $NoSize) {
            try {
                foreach ($f in [System.IO.Directory]::EnumerateFiles($d.FullName, '*', [System.IO.SearchOption]::AllDirectories)) {
                    try { $bytes += ([System.IO.FileInfo]::new($f)).Length } catch { }
                }
            } catch { }
        }
        $out += [pscustomobject]@{ Name = $d.Name; Path = $d.FullName; Bytes = $bytes; LastWriteTime = $d.LastWriteTime }
    }
    return $out
}

function Get-TempArchiveRoot {
    param([Parameter(Mandatory = $true)][string]$RepoPath)
    $drive = Split-Path -Qualifier ([System.IO.Path]::GetFullPath($RepoPath))
    return (Join-Path "$drive\" 'ghoztty-temp-archive')
}

function Move-TempProbeOutput {
    <#
        MOVE the given Get-TempProbeOutput items to
        <ArchiveRoot>\<yyyy-MM-dd>\<name>. Cross-volume, so robocopy /MOVE (a
        PS 5.1 Move-Item cannot move a directory between drives). Returns
        Moved, Failed, Bytes, Dest.
    #>
    param(
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()][object[]]$Items,
        [Parameter(Mandatory = $true)][string]$ArchiveRoot
    )
    $dest = Join-Path $ArchiveRoot (Get-Date -Format 'yyyy-MM-dd')
    $moved = 0; $failed = 0; $bytes = 0L
    if ($null -eq $Items) { $Items = @() }
    foreach ($it in $Items) {
        if ($it.Name -notmatch $script:TempProbeOutputPattern) { $failed++; continue }
        $src = $it.Path
        if (-not (Test-Path -LiteralPath $src -PathType Container)) { continue }
        if ((Get-Item -LiteralPath $src -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { $failed++; continue }
        $to = Join-Path $dest $it.Name
        $n = 1
        while (Test-Path -LiteralPath $to) { $to = Join-Path $dest "$($it.Name)~$n"; $n++ }
        New-Item -ItemType Directory -Path $to -Force | Out-Null
        & robocopy.exe $src $to /E /MOVE /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        $rc = $LASTEXITCODE
        if ($rc -lt 8 -and -not (Test-Path -LiteralPath $src)) {
            $moved++; $bytes += [long]$it.Bytes
        } else {
            $failed++
        }
    }
    return [pscustomobject]@{ Moved = $moved; Failed = $failed; Bytes = $bytes; Dest = $dest }
}
