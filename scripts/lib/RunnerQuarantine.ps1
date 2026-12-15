<#
.SYNOPSIS
    Recognise a zig build that died because its BUILD RUNNER is gone - most
    often Microsoft Defender quarantining our own freshly compiled build.exe -
    say so in one line, and invalidate exactly the cache state that keeps zig
    pointing at the missing exe, so the build can be re-run once (T4370).

.DESCRIPTION
    On 2026-12-15 Defender quarantined
    .zig-cache\o\364944d7ee0b2228a332919f372863aa\build.exe as
    Trojan:Win32/Bearfoos.B!ml (an ML heuristic; a false positive on the build
    runner zig had just compiled from compiler\build_runner.zig + build.zig).
    Every zig build in the tree then failed in two steps:

      failed to spawn build runner .zig-cache\o\<hash>\build.exe: Unexpected
      failed to spawn build runner .zig-cache\o\<hash>\build.exe: FileNotFound

    The first while the scan held the file, the second once it was gone. And
    it STAYED broken: zig's manifest under .zig-cache\h\ still recorded a cache
    hit for that output, so zig never recompiled the runner. Moving the o\ dir
    aside was not enough; the manifests naming compiler\build_runner.zig had to
    go. It surfaced as harness-floor's test-reach-audit going red, which reads
    exactly like a code defect, and cost the turn its diagnosis time.

    The same FileNotFound shape is what an age prune of o\ alone produces
    (T1054), so the repair does not depend on Defender having been the cause:

      Get-SpawnFailedRunner        red log -> the runner exe zig could not start
      Get-DefenderCacheDetection   which Defender detections name that exe
      Get-BuildRunnerManifest      the h\ manifests of build-runner compiles
      Invoke-RunnerSpawnRepair     all of the above, plus the heal and the one
                                   line that says what happened

    The repair fires only when the evidence says the runner itself is the
    fault: the exe is ABSENT on disk now, or a Defender detection names it. A
    spawn failure with the runner present and no detection (out of memory, a
    handle limit) is reported as such and NOT retried, so a genuine failure
    keeps its diagnosis.

    What it never does: restore the quarantined file, or add a Defender
    exclusion. Both are the user's security settings (T4370). The headline
    says so, so nobody reading it reaches for either.

    The unit of repair: every manifest under <cache>\h\ whose first input is
    compiler\build_runner.zig (zig lists the root source first), plus the
    runner's own o\<hash> entry. The manifest cannot be mapped to its o\ dir
    without re-deriving zig's hash state, so every build-runner manifest goes;
    the cost is recompiling the build runner (seconds), and nothing that is
    not regenerable is ever named - the manifest path must be
    <cache>\h\<hex>.txt and the entry <cache>\o\<hex>.
#>

# Resolve-CachePath / Invoke-CacheHeal live in CacheHeal.ps1, which dot-sources
# this file; the functions below resolve those names at call time.

function Get-SpawnFailedRunner {
    <#
    .SYNOPSIS
        The build runner a red zig run could not start, or nothing.
    .OUTPUTS
        One object (the first such line wins - zig dies on it): Runner (full
        path of the exe), Entry (its <cache>\o\<hash> dir), CacheRoot,
        Error (zig's error name), Missing (the exe is absent on disk now),
        Line (the log line, as evidence). Nothing when the log holds no such
        line, or when the named path is not a cache output.
    #>
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][string]$RepoPath,
        [string]$GlobalCacheDir
    )
    if (-not (Test-Path -LiteralPath $LogPath)) { return }
    foreach ($line in @(Get-Content -LiteralPath $LogPath -ErrorAction SilentlyContinue)) {
        if ($line -notmatch 'failed to spawn build runner\s+(?<path>.+?):\s*(?<err>[A-Za-z][A-Za-z0-9_]*)\s*$') { continue }
        $file = $matches['path'].Trim().Trim("'").Trim('"') -replace '/', '\'
        $err = $matches['err']
        $resolved = Resolve-CachePath -FilePath $file -RepoPath $RepoPath -GlobalCacheDir $GlobalCacheDir
        if (-not $resolved) { continue }
        # Only an OUTPUT entry holds a build runner.
        if ($resolved.Entry -notmatch '(?i)\\o\\[0-9a-f]{16,64}$') { continue }
        $root = Split-Path -Parent (Split-Path -Parent $resolved.Entry)
        return [pscustomobject]@{
            Runner    = $resolved.FullPath
            Entry     = $resolved.Entry
            CacheRoot = $root
            Error     = $err
            Missing   = -not (Test-Path -LiteralPath $resolved.FullPath -PathType Leaf)
            Line      = $line.Trim()
        }
    }
}

function Get-DefenderCacheDetection {
    <#
    .SYNOPSIS
        Defender detections whose resources name one of -Path (or lie under
        one of -Under), newest first. Readable without elevation.
    .DESCRIPTION
        Get-MpThreatDetection lists resources as `file:_<path>`; the prefix is
        stripped before comparing. ThreatName comes from Get-MpThreat by id.

        Returns $null (not an empty list) when Defender cannot be asked at all
        - the cmdlets are missing, or the service refuses - so a caller can
        say "unknown" instead of "no detection". -Detections replaces the
        query with planted objects (the acceptance harness drives it that
        way; this box's real detection history is not a fixture).
    #>
    param(
        [string[]]$Path = @(),
        [string[]]$Under = @(),
        [int]$SinceHours = 72,
        $Detections
    )
    $threatNames = @{}
    if ($PSBoundParameters.ContainsKey('Detections')) {
        $all = @($Detections)
    }
    else {
        try { $all = @(Get-MpThreatDetection -ErrorAction Stop) } catch { return $null }
        try {
            foreach ($t in @(Get-MpThreat -ErrorAction Stop)) { $threatNames[[string]$t.ThreatID] = [string]$t.ThreatName }
        }
        catch { }
    }
    $since = (Get-Date).AddHours(-$SinceHours)
    $wantPaths = @($Path | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() })
    $wantUnder = @($Under | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() + '\' })
    $out = @()
    foreach ($d in $all) {
        if (-not $d) { continue }
        $when = $null
        try { $when = [datetime]$d.InitialDetectionTime } catch { }
        if ($when -and $when -lt $since) { continue }
        foreach ($r in @($d.Resources)) {
            $p = ([string]$r) -replace '^(?i)file:_', ''
            $pl = $p.TrimEnd('\').ToLowerInvariant()
            $hit = $wantPaths -contains $pl
            if (-not $hit) { foreach ($u in $wantUnder) { if ($pl.StartsWith($u)) { $hit = $true; break } } }
            if (-not $hit) { continue }
            $name = $null
            if ($d.PSObject.Properties['ThreatName'] -and $d.ThreatName) { $name = [string]$d.ThreatName }
            elseif ($threatNames.ContainsKey([string]$d.ThreatID)) { $name = $threatNames[[string]$d.ThreatID] }
            if (-not $name) { $name = "threat id $($d.ThreatID)" }
            $out += [pscustomobject]@{
                ThreatName = $name
                Path       = $p
                When       = $when
                Quarantined = [bool]($d.PSObject.Properties['ActionSuccess'] -and $d.ActionSuccess)
            }
            break
        }
    }
    return @($out | Sort-Object -Property When -Descending)
}

function Get-BuildRunnerManifest {
    <#
    .SYNOPSIS
        The manifests under <CacheRoot>\h\ recording a build-runner compile.
    .DESCRIPTION
        A zig manifest is text: a header line, then one input per line, the
        root source first. The build runner's root source is
        compiler\build_runner.zig (lib-relative), so the second line ends with
        it. Only the first 1 KB of each file is read; ~4,600 manifests cost
        well under a second on this box.
    #>
    param([Parameter(Mandatory)][string]$CacheRoot)
    $h = Join-Path $CacheRoot 'h'
    if (-not (Test-Path -LiteralPath $h -PathType Container)) { return @() }
    $out = @()
    $buf = New-Object byte[] 1024
    foreach ($f in [System.IO.Directory]::EnumerateFiles($h, '*.txt')) {
        if ((Split-Path -Leaf $f) -notmatch '^[0-9a-fA-F]{16,64}\.txt$') { continue }
        $n = 0
        try {
            $fs = [System.IO.File]::Open($f, 'Open', 'Read', 'ReadWrite, Delete')
            try { $n = $fs.Read($buf, 0, $buf.Length) } finally { $fs.Dispose() }
        }
        catch { continue }
        $head = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
        $lines = $head -split "`n"
        if ($lines.Count -lt 2) { continue }
        if ($lines[1].TrimEnd("`r") -match '(?i)(?:^|[\s\\/])compiler[\\/]build_runner\.zig$') { $out += $f }
    }
    return $out
}

function Invoke-RunnerSpawnRepair {
    <#
    .SYNOPSIS
        A red build's log -> if zig could not start its build runner because
        the runner is gone or Defender took it, say so in one line, invalidate
        the runner's cache state, and return 1 (retry once). Otherwise 0.
    .DESCRIPTION
        Called from Invoke-TornCacheRepair, so every build path that already
        heals a torn cache (floor lanes, the acceptance rebuild, the staging
        build, scripts\zig-build.ps1) gets this too, with the same retry-once
        rule owned by the caller.
    #>
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][string]$RepoPath,
        [string]$GlobalCacheDir,
        [string]$Label = 'build',
        # Planted detections for the harness; omitted = ask Defender.
        $Detections
    )
    $sf = Get-SpawnFailedRunner -LogPath $LogPath -RepoPath $RepoPath -GlobalCacheDir $GlobalCacheDir
    if (-not $sf) { return 0 }

    $q = @{ Path = @($sf.Runner); Under = @($sf.Entry) }
    if ($PSBoundParameters.ContainsKey('Detections')) { $q.Detections = $Detections }
    $det = Get-DefenderCacheDetection @q
    $hit = if ($null -ne $det) { @($det) | Select-Object -First 1 } else { $null }

    if (-not $sf.Missing -and -not $hit) {
        $asked = if ($null -eq $det) { 'Defender could not be asked' } else { 'no Defender detection names it' }
        Write-Host "BUILD RUNNER SPAWN FAILED ($($sf.Error)): $($sf.Runner) is present and $asked - not a cache fault, no retry."
        return 0
    }

    $manifests = @(Get-BuildRunnerManifest -CacheRoot $sf.CacheRoot)
    $gone = 0
    foreach ($m in $manifests) {
        # Belt and braces: only ever <cache>\h\<hex>.txt.
        if ($m -notmatch '(?i)cache[^\\]*\\h\\[0-9a-f]{16,64}\.txt$') { continue }
        try { Remove-Item -LiteralPath $m -Force -ErrorAction Stop; $gone++ } catch { Write-Host "  could not remove manifest ${m}: $($_.Exception.Message)" }
    }
    $entryNote = ''
    if (Test-Path -LiteralPath $sf.Entry) {
        $healed = Invoke-CacheHeal -Entries @([pscustomobject]@{ Entry = $sf.Entry; Reason = 'runner-gone'; Line = $sf.Line }) 6>$null
        if ($healed -gt 0) { $entryNote = ' and its output dir' }
    }

    $fix = "invalidated $gone build-runner manifest(s)$entryNote so zig recompiles it - $Label re-running once"
    if ($hit) {
        $when = if ($hit.When) { ' at ' + $hit.When.ToString('yyyy-MM-dd HH:mm') } else { '' }
        Write-Host ("BUILD RUNNER QUARANTINED: Defender flagged {0} on {1}{2} (our own freshly built runner - a false positive); {3}. Restoring it or excluding .zig-cache is the user's call, never the loop's (T4370)." -f $hit.ThreatName, $hit.Path, $when, $fix)
    }
    else {
        $asked = if ($null -eq $det) { 'Defender could not be asked' } else { 'no Defender detection names it' }
        Write-Host ("BUILD RUNNER MISSING ({0}): {1} is gone ({2}; a partial cache prune leaves this shape too); {3}." -f $sf.Error, $sf.Runner, $asked, $fix)
    }
    Write-Host "  blamed by: $($sf.Line)"
    return 1
}
