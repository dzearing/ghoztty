<#
.SYNOPSIS
    Size accounting and the per-lane cap for the idle soak daemon's private
    zig caches (T4518).

.DESCRIPTION
    Each soak lane builds into its own `--cache-dir`
    (`<scratch>\<lane>\zig-cache`, scripts\soak-daemon.ps1
    Get-RoundLaneCommand) so the lanes do not evict each other. Zig never
    evicts either, and nothing trimmed those caches: after 15,487 rounds
    (2026-09-18 -> 2026-12-21) `D:\ghoztty-idle-soak` held 382.7 GB, D: was
    down to 8.3 GB, and the floor refused to run (FLOOR PREFLIGHT FAIL).
    The repo's own caches were already capped by build-cache.ps1 (T1054); the
    soak's live outside the repo and nothing looked at them.

    Two rules, both borrowed from lib\BuildCache.ps1 rather than re-derived:

    - **Measure cheaply.** The size is the ENTRY COUNT of `o\` (one
      non-recursive enumeration), never a walk. Measured on 2026-12-21 the
      soak's entries ran 13-42 MB each (win32-releasesafe 48.0 GB / 3,822,
      none 169.5 GB / 3,997), so the cap is an entry count and the GB shown is
      the BuildCache estimate at 40 MB an entry, an upper bound.
    - **Clear WHOLE, never by age.** Pruning `o\` alone leaves manifests in
      `h\` naming outputs that are gone, and the next build dies with
      `failed to spawn build runner ... FileNotFound`. A lane over its cap is
      removed entirely by Clear-BuildCache and rebuilds from the shared global
      cache on its next round - one cold round in many hundred.

    The daemon is the only writer of these directories (they carry its
    marker), and it clears a lane's cache only between that lane's rounds, so
    no build is ever using a cache this file removes.

.NOTES
    Functions only; no side effects at load.
#>

. (Join-Path $PSScriptRoot 'BuildCache.ps1')

# Per lane. ~1 new entry a round per lane (15,487 rounds over four lanes left
# ~3,900-4,000 entries in each), so 500 is several hundred rounds of warm
# cache and at most ~20 GB (est.) a lane, ~80 GB for the default four.
$script:SOAK_CACHE_MAX_ENTRIES = 500
# A round refuses to START below this much free on the scratch drive. Above the
# floor's own 10 GB preflight on purpose: a soak round writes several GB, and
# idle-time soak must never be what takes the floor below ITS line.
$script:SOAK_CACHE_MIN_FREE_GB = 25

function Get-SoakLaneCacheDir {
    param(
        [Parameter(Mandatory = $true)][string]$ScratchDir,
        [Parameter(Mandatory = $true)][string]$Lane
    )
    return (Join-Path $ScratchDir ($Lane + '\zig-cache'))
}

function Get-SoakCacheState {
    <#
        Every lane cache under the scratch dir that exists (any lane name, not
        only the configured ones - a lane dropped from -Lanes still holds its
        disk), plus free space. Returns a hashtable:
          Lanes    - records: Lane, Path, Entries, EstGB, Over
          Entries  - total entries
          EstGB    - total estimated GB
          FreeGB   - free GB on the scratch drive ($null when unknown)
          LowDisk  - $true when FreeGB is under MinFreeGB
          Summary  - one line, safe to print from a claim
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ScratchDir,
        [int]$MaxEntries = $script:SOAK_CACHE_MAX_ENTRIES,
        [double]$MinFreeGB = $script:SOAK_CACHE_MIN_FREE_GB
    )
    $records = @()
    if (Test-Path -LiteralPath $ScratchDir) {
        foreach ($d in @(Get-ChildItem -LiteralPath $ScratchDir -Directory -ErrorAction SilentlyContinue)) {
            $c = Join-Path $d.FullName 'zig-cache'
            if (-not (Test-Path -LiteralPath $c)) { continue }
            $n = Get-BuildCacheEntryCount -CacheDir $c
            $records += [pscustomobject]@{
                Lane    = $d.Name
                Path    = $c
                Entries = $n
                EstGB   = [math]::Round(($n * $script:BUILDCACHE_MB_PER_ENTRY) / 1024.0, 1)
                Over    = ($n -gt $MaxEntries)
            }
        }
    }
    $total = 0
    foreach ($r in $records) { $total += $r.Entries }
    $est = [math]::Round(($total * $script:BUILDCACHE_MB_PER_ENTRY) / 1024.0, 1)
    $free = Get-DriveFreeGB -Path $(if (Test-Path -LiteralPath $ScratchDir) { $ScratchDir } else { Split-Path -Qualifier $ScratchDir })
    $low = ($null -ne $free) -and ($free -lt $MinFreeGB)
    $overLanes = @($records | Where-Object { $_.Over } | ForEach-Object { $_.Lane })
    $freeText = if ($null -eq $free) { 'unknown' } else { "$free GB" }
    $summary =
        if ($records.Count -eq 0) {
            "soak cache empty: $ScratchDir ($freeText free)"
        } elseif ($overLanes.Count -gt 0) {
            ("SOAK CACHE {0} entries (up to ~{1} GB) in {2}; over the {3}-entry lane cap: {4} - " +
                "each is cleared before its next round; to trim now: " +
                "powershell -NoProfile -File scripts\soak-daemon.ps1 prune") -f
                $total, $est, $ScratchDir, $MaxEntries, ($overLanes -join ',')
        } else {
            "soak cache ok: $total entries (up to ~$est GB) in $ScratchDir, $freeText free"
        }
    return @{
        Lanes   = $records
        Entries = $total
        EstGB   = $est
        FreeGB  = $free
        LowDisk = $low
        Summary = $summary
    }
}

function Invoke-SoakCachePrune {
    <#
        Clear (whole) every lane cache over its cap; with -All, every lane
        cache. Returns the Clear-BuildCache records for what it removed.
        -WhatIf reports without removing.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ScratchDir,
        [string]$Lane = '',
        [int]$MaxEntries = $script:SOAK_CACHE_MAX_ENTRIES,
        [switch]$All,
        [switch]$WhatIf
    )
    $state = Get-SoakCacheState -ScratchDir $ScratchDir -MaxEntries $MaxEntries
    $out = @()
    foreach ($r in $state.Lanes) {
        if ($Lane -and $r.Lane -ne $Lane) { continue }
        if (-not $All -and -not $r.Over) { continue }
        $res = Clear-BuildCache -CacheDir $r.Path -WhatIf:$WhatIf
        $out += [pscustomobject]@{
            Lane = $r.Lane; Path = $r.Path; Entries = $r.Entries
            Removed = $res.Removed; FreedGB = $res.FreedGB; Error = $res.Error
        }
    }
    # Plain return: callers wrap in @(); `return ,` on an empty array counts
    # as one element there.
    return $out
}
