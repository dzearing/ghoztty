<#
.SYNOPSIS
  Acceptance test for scripts\lib\ScratchDir.ps1 (T3937).

.DESCRIPTION
  The glide-film probes used to write up to ~1 GB of frames per run into
  %TEMP% on C:, and C: running out stopped every build on the box. They now
  take their default output directory from Resolve-RepoScratchDir, which puts
  it under <repo>\temp\scratch and prunes older runs. Pruning is a delete, so
  this checks the parts that could delete the wrong thing:

    A. Where it puts the directory (under the repo's temp\scratch, created).
    B. Pruning keeps the newest -Keep runs of the SAME name and nothing else:
       another name sharing a prefix, and a junction pointing out of the
       scratch root, both survive. NEGATIVE control: a large -Keep prunes
       nothing, so B's deletions are the pruning and not some other cause.
    C. An unsafe name or tag (a path separator, '..') is refused.
    D. Both probe scripts take their default from it, not from %TEMP%.

  Works in a throwaway fake repo under this repo's temp\, never in %TEMP%.
  No exe, no window. ASCII-only by design.

  powershell -NoProfile -File test\win32\scratch-dir.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$script:passes = 0
$script:failures = 0
function Assert($name, $cond, $detail = '') {
    if ($cond) {
        "  PASS $name"
        $script:passes++
    } else {
        "  FAIL $name$(if ($detail) { " -- $detail" })"
        $script:failures++
    }
}

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repo 'scripts\lib\ScratchDir.ps1')

$fake = Join-Path $repo "temp\scratch-dir-test-$PID"
$outside = Join-Path $repo "temp\scratch-dir-outside-$PID"
function New-Aged([string]$path, [int]$minutesAgo) {
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $path 'f0001.bmp') -Value 'x' -Encoding ascii
    (Get-Item -LiteralPath $path).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddMinutes(-$minutesAgo)
}

try {
    ''
    '-- A. where it goes'
    $d = Resolve-RepoScratchDir -RepoPath $fake -Name 'film' -Tag 'a1'
    $root = Join-Path $fake 'temp\scratch'
    Assert 'A1 the directory is <repo>\temp\scratch\<name>-<tag>' ($d -eq (Join-Path $root 'film-a1')) "got $d"
    Assert 'A2 and it exists' (Test-Path -LiteralPath $d -PathType Container) ''
    $tempRoot = [System.IO.Path]::GetFullPath($env:TEMP)
    Assert 'A3 it is not under %TEMP%' (-not $d.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) "got $d"
    Remove-Item -LiteralPath $d -Recurse -Force

    ''
    '-- B. pruning'
    New-Aged (Join-Path $root 'film-old1') 30
    New-Aged (Join-Path $root 'film-old2') 20
    New-Aged (Join-Path $root 'film-old3') 10
    New-Aged (Join-Path $root 'films-other') 60
    New-Aged $outside 5
    & cmd.exe /d /c mklink /J (Join-Path $root 'film-junction') $outside | Out-Null
    (Get-Item -LiteralPath (Join-Path $root 'film-junction')).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddMinutes(-90)

    $d = Resolve-RepoScratchDir -RepoPath $fake -Name 'film' -Tag 'neg' -Keep 50
    $n = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object { $_.Name -like 'film-old*' }).Count
    Assert 'B0 negative control: -Keep 50 prunes nothing' ($n -eq 3) "found $n of 3"
    Remove-Item -LiteralPath $d -Recurse -Force

    $d = Resolve-RepoScratchDir -RepoPath $fake -Name 'film' -Tag 'new' -Keep 2
    Assert 'B1 the new directory exists' (Test-Path -LiteralPath $d) ''
    Assert 'B2 the newest older run is kept (Keep 2 = it + the new one)' (Test-Path -LiteralPath (Join-Path $root 'film-old3')) ''
    Assert 'B3 the two older runs are gone' (-not (Test-Path -LiteralPath (Join-Path $root 'film-old2')) -and -not (Test-Path -LiteralPath (Join-Path $root 'film-old1'))) ''
    Assert 'B4 a different name sharing the prefix is untouched' (Test-Path -LiteralPath (Join-Path $root 'films-other\f0001.bmp')) ''
    Assert 'B5 a junction is never followed: what it points at survives' (Test-Path -LiteralPath (Join-Path $outside 'f0001.bmp')) ''

    ''
    '-- C. refusals'
    $threw = $false
    try { Resolve-RepoScratchDir -RepoPath $fake -Name '..\up' | Out-Null } catch { $threw = $true }
    Assert 'C1 a name with a path separator is refused' $threw ''
    $threw = $false
    try { Resolve-RepoScratchDir -RepoPath $fake -Name 'film' -Tag 'a\b' | Out-Null } catch { $threw = $true }
    Assert 'C2 a tag with a path separator is refused' $threw ''

    ''
    '-- D. the probes use it'
    foreach ($s in 'scripts\comp-glide-hold-onscreen.ps1', 'scripts\comp-present-glide.ps1') {
        $text = [System.IO.File]::ReadAllText((Join-Path $repo $s))
        Assert "D1 $s takes its default -OutDir from Resolve-RepoScratchDir" ($text -match 'OutDir\s*=\s*Resolve-RepoScratchDir') ''
        Assert "D2 $s no longer defaults -OutDir into %TEMP%" ($text -notmatch 'OutDir\s*=\s*Join-Path\s+\$env:TEMP') ''
    }

    Complete-TestBody
}
finally {
    foreach ($p in (Join-Path $fake 'temp\scratch\film-junction')) {
        if (Test-Path -LiteralPath $p) { & cmd.exe /d /c rmdir $p | Out-Null }
    }
    foreach ($p in $fake, $outside) {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard scratch-dir -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T3937 SCRATCH-DIR' -Pass $script:passes -Fail $script:failures
