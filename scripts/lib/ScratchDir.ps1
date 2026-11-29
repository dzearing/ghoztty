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
