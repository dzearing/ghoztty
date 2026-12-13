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
    D. Every film probe resolves -OutDir through Resolve-ProbeOutDir (T4327).
    E. A turn-chosen -OutDir under %TEMP% on the system drive is redirected to
       the repo drive; an existing dir of films (a re-score) is not.
    F. Get-/Move-TempProbeOutput name and MOVE only old film output.
    G. build-cache.ps1 names it on a low drive and temp-archive moves it.

  Works in a throwaway fake repo under this repo's temp\, never in %TEMP%.
  No exe, no window. ASCII-only by design.

  powershell -NoProfile -File test\win32\scratch-dir.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$script:passes = 0
$script:failures = 0
$script:skipped = 0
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
    '-- D. every film probe resolves -OutDir through Resolve-ProbeOutDir (T4327)'
    $probes = @(Get-ChildItem -LiteralPath (Join-Path $repo 'scripts') -Filter '*-onscreen.ps1' |
        Where-Object { [System.IO.File]::ReadAllText($_.FullName) -match '\[string\]\$OutDir' })
    $probes += Get-Item -LiteralPath (Join-Path $repo 'scripts\comp-present-glide.ps1')
    Assert 'D0 the probe set is the one T4327 measured (17 onscreen + present-glide)' ($probes.Count -ge 18) "found $($probes.Count)"
    $bad = @()
    foreach ($s in $probes) {
        $text = [System.IO.File]::ReadAllText($s.FullName)
        if ($text -notmatch 'OutDir\s*=\s*Resolve-ProbeOutDir\b') { $bad += "$($s.Name): no Resolve-ProbeOutDir" }
        if ($text -match 'OutDir\s*=\s*Join-Path\s+\$env:TEMP') { $bad += "$($s.Name): defaults into %TEMP%" }
    }
    Assert 'D1 each takes -OutDir from Resolve-ProbeOutDir and none defaults into %TEMP%' ($bad.Count -eq 0) ($bad -join '; ')

    ''
    '-- E. Resolve-ProbeOutDir: a turn-chosen dir under %TEMP% is redirected'
    # A fake %TEMP% on the system drive (tiny), the fake repo on the repo drive.
    $sysTemp = Join-Path ([System.IO.Path]::GetTempPath()) "scratch-dir-faketemp-$PID"
    New-Item -ItemType Directory -Path $sysTemp -Force | Out-Null
    $sameDrive = (Split-Path -Qualifier $sysTemp) -eq (Split-Path -Qualifier $fake)
    if ($sameDrive) {
        '  SKIP E1-E4: %TEMP% and the repo share a drive here, so there is nothing to redirect'
        $script:skipped += 4
    } else {
        $asked = Join-Path $sysTemp 't9999-film-123'
        $got = Resolve-ProbeOutDir -RepoPath $fake -Name 'film' -OutDir $asked -TempPath $sysTemp -Quiet
        Assert 'E1 a new dir under %TEMP% lands under <repo>\temp\scratch with its own leaf' ($got -eq (Join-Path $root 't9999-film-123')) "got $got"
        Assert 'E2 and nothing was created under %TEMP%' (-not (Test-Path -LiteralPath $asked)) ''
        $existing = Join-Path $sysTemp 't9999-old-films'
        New-Item -ItemType Directory -Path $existing -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $existing 'f0001.bmp') -Value 'x' -Encoding ascii
        $got = Resolve-ProbeOutDir -RepoPath $fake -Name 'film' -OutDir $existing -TempPath $sysTemp -Quiet
        Assert 'E3 NEGATIVE control: an existing dir holding films (a re-score) is used as given' ($got -eq $existing) "got $got"
        $elsewhere = Join-Path $repo "temp\scratch-dir-elsewhere-$PID"
        $got = Resolve-ProbeOutDir -RepoPath $fake -Name 'film' -OutDir $elsewhere -TempPath $sysTemp -Quiet
        Assert 'E4 a dir outside %TEMP% is used as given' ($got -eq $elsewhere) "got $got"
        Remove-Item -LiteralPath $elsewhere -Recurse -Force -ErrorAction SilentlyContinue
    }
    $got = Resolve-ProbeOutDir -RepoPath $fake -Name 'film' -TempPath $sysTemp
    Assert 'E5 no -OutDir still means Resolve-RepoScratchDir' ($got -eq (Join-Path $root "film-$PID")) "got $got"

    ''
    '-- F. Get-/Move-TempProbeOutput: name and MOVE what runs left in %TEMP%'
    Get-ChildItem -LiteralPath $sysTemp -Force | Remove-Item -Recurse -Force
    New-Aged (Join-Path $sysTemp 't1234-film-1') (60 * 30)
    New-Aged (Join-Path $sysTemp 'ghoztty-hero-glide-77') (60 * 30)
    New-Aged (Join-Path $sysTemp 't1234-fresh-2') 10
    New-Aged (Join-Path $sysTemp 'someone-elses-dir') (60 * 30)
    New-Aged (Join-Path $sysTemp 'ghoztty-upgrade-state') (60 * 30)
    $found = @(Get-TempProbeOutput -TempPath $sysTemp)
    $names = @($found | ForEach-Object { $_.Name } | Sort-Object)
    Assert 'F1 the old t<id>-* and old probe-default dirs are named' (($names -join ',') -eq 'ghoztty-hero-glide-77,t1234-film-1') "got $($names -join ',')"
    Assert 'F2 sizes are measured' (@($found | Where-Object { $_.Bytes -gt 0 }).Count -eq 2) ''
    $arch = Join-Path $fake 'archive'
    $r = Move-TempProbeOutput -Items $found -ArchiveRoot $arch
    Assert 'F3 both were moved, none failed' ($r.Moved -eq 2 -and $r.Failed -eq 0) "moved $($r.Moved) failed $($r.Failed)"
    Assert 'F4 the frames arrived intact under <archive>\<date>\<name>' ((Test-Path -LiteralPath (Join-Path $r.Dest 't1234-film-1\f0001.bmp')) -and (Test-Path -LiteralPath (Join-Path $r.Dest 'ghoztty-hero-glide-77\f0001.bmp'))) ''
    Assert 'F5 and are gone from %TEMP%' (-not (Test-Path -LiteralPath (Join-Path $sysTemp 't1234-film-1')) -and -not (Test-Path -LiteralPath (Join-Path $sysTemp 'ghoztty-hero-glide-77'))) ''
    Assert 'F6 NEGATIVE controls: a fresh run, a stranger''s dir and a non-film ghoztty dir stay' ((Test-Path -LiteralPath (Join-Path $sysTemp 't1234-fresh-2')) -and (Test-Path -LiteralPath (Join-Path $sysTemp 'someone-elses-dir')) -and (Test-Path -LiteralPath (Join-Path $sysTemp 'ghoztty-upgrade-state'))) ''
    $r2 = Move-TempProbeOutput -Items @([pscustomobject]@{ Name = 'someone-elses-dir'; Path = (Join-Path $sysTemp 'someone-elses-dir'); Bytes = 1 }) -ArchiveRoot $arch
    Assert 'F7 a name outside the pattern is refused even when passed in' ($r2.Moved -eq 0 -and (Test-Path -LiteralPath (Join-Path $sysTemp 'someone-elses-dir'))) ''

    ''
    '-- G. the claim names them and offers the move'
    New-Aged (Join-Path $sysTemp 't1234-film-3') (60 * 30)
    $bc = & powershell -NoProfile -File (Join-Path $repo 'scripts\build-cache.ps1') check -Repo $repo -TempPath $sysTemp -ArchiveRoot $arch 2>&1 | ForEach-Object { "$_" } | Out-String
    $sysFree = (Get-PSDrive -Name ((Split-Path -Qualifier $sysTemp).TrimEnd(':'))).Free / 1GB
    if ($sysFree -gt 10) {
        '  SKIP G1-G2: the system drive is not low here, so the claim stays quiet by design'
        $script:skipped += 2
    } else {
        Assert 'G1 a low system drive names the film output' ($bc -match 'TEMP FILM OUTPUT: 1 dir\(s\).*t1234-film-3') $bc
        Assert 'G2 and offers the temp-archive move, without running it on check' (($bc -match 'build-cache\.ps1 temp-archive') -and (Test-Path -LiteralPath (Join-Path $sysTemp 't1234-film-3'))) ''
    }
    $ta = & powershell -NoProfile -File (Join-Path $repo 'scripts\build-cache.ps1') temp-archive -Repo $repo -TempPath $sysTemp -ArchiveRoot $arch 2>&1 | ForEach-Object { "$_" } | Out-String
    Assert 'G3 temp-archive moves it' (($ta -match 'moved 1 dir') -and -not (Test-Path -LiteralPath (Join-Path $sysTemp 't1234-film-3'))) $ta

    Complete-TestBody
}
finally {
    foreach ($p in (Join-Path $fake 'temp\scratch\film-junction')) {
        if (Test-Path -LiteralPath $p) { & cmd.exe /d /c rmdir $p | Out-Null }
    }
    foreach ($p in $fake, $outside, $sysTemp) {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

if ($script:failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard scratch-dir -Repo $repo 2>&1 | ForEach-Object { "  $_" }
}

''
Write-TestVerdict -Label 'T3937 SCRATCH-DIR' -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
