<#
.SYNOPSIS
  Acceptance test for scripts\lib\CacheHeal.ps1 and floor-lane.ps1's
  heal-and-retry-once wiring (T494).

.DESCRIPTION
  A torn zig-cache entry (the observed case: a zero-filled options.zig under
  .zig-cache\c\<hash>\) fails a floor lane as if the code were red. The heal
  must (a) recognize exactly that signature, (b) delete exactly that entry,
  loudly, and (c) never fire on errors that point at real source -- a heal
  that can aim at source files is worse than the phantom FAIL it prevents.

  Arms 1-8 drive the library functions against planted logs and a planted
  fake cache tree (all under a private temp dir; no real cache is touched).
  Arm 9 proves floor-lane.ps1 still parses and dot-sources the library.

  Arms 16-22 cover T1436, the other shape: a half-extracted FETCHED PACKAGE,
  which is reported by the cache layer rather than the compiler and so carries
  no `:line:col:` for the rules above to match. Arm 20 is the integrity scan
  that answers the same question WITHOUT a failing build, arm 21 is its
  reachability from the claim's cache report, and arm 22 is genuinely end to
  end: floor-lane.ps1 -Command drives a real process that fails while the torn
  package exists and passes once it is gone, so a PASS is proof the lane healed
  and re-ran. (Arm 9 could not do that until T1436 lifted the heal policy out
  of the lane loop into a function -Command mode also runs.)

  Prints a single ALL PASS / N FAILURE(S) line, like every other script here.

  ASCII-only by design (PS 5.1 on this box mangles non-ASCII on rewrite).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $RepoRoot 'scripts\lib\CacheHeal.ps1')
# Clear-BuildCache: the whole-cache clear takes the same hard delete (T1499).
. (Join-Path $RepoRoot 'scripts\lib\BuildCache.ps1')
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:Failures = 0
$script:Passes = 0
function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) { Write-Host ("PASS  {0}" -f $Name); $script:Passes++ }
    else {
        Write-Host ("FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' }))
        $script:Failures++
    }
}

# A private sandbox standing in for the repo + both caches.
$Sandbox = Join-Path $env:TEMP ("cache-heal-test-{0}" -f $PID)
# Remove-TreeHard, not Remove-Item: the fixtures below plant the very filename
# (`._.`) that defeats the ordinary recursive delete, so a harness that tore
# down with Remove-Item would leave its own sandbox behind (T1499).
if (Test-Path $Sandbox) { Remove-TreeHard -Path $Sandbox | Out-Null }
$FakeRepo = Join-Path $Sandbox 'repo'
$LocalCache = Join-Path $FakeRepo '.zig-cache'
$GlobalCache = Join-Path $Sandbox 'zig-global-cache'
$Hash = '047ecd4ac00fbb503a242306e56ffc54'
$EntryDir = Join-Path $LocalCache "c\$Hash"
New-Item -ItemType Directory -Path $EntryDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $GlobalCache "o\$Hash") -Force | Out-Null
# The observed corruption: a file of zeros.
[System.IO.File]::WriteAllBytes((Join-Path $EntryDir 'options.zig'), (New-Object byte[] 2036))

function New-Log {
    param([string[]]$Lines)
    $p = Join-Path $Sandbox ("log-{0}.txt" -f ([guid]::NewGuid().ToString('N')))
    Set-Content -Path $p -Value $Lines -Encoding Ascii
    return $p
}

try {
    # -- 1: the observed signature, relative path, is detected and names the entry
    $log = New-Log @(
        ".zig-cache\c\$Hash\options.zig:1:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'relative cache path is detected' ($torn.Count -eq 1) "got $($torn.Count)"
    Check 'entry dir is the hash directory' ($torn.Count -eq 1 -and $torn[0].Entry -ieq $EntryDir) `
        $(if ($torn.Count -ge 1) { $torn[0].Entry } else { '(none)' })

    # -- 2: absolute path into the local cache is detected too
    $log = New-Log @(
        "$LocalCache\c\$Hash\options.zig:7:2: error: invalid byte: 0x00"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'absolute cache path is detected' ($torn.Count -eq 1 -and $torn[0].Entry -ieq $EntryDir) ''

    # -- 3: a path under the GLOBAL cache resolves against -GlobalCacheDir
    $log = New-Log @(
        "$GlobalCache\o\$Hash\cimport.zig:3:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'global cache path is detected' ($torn.Count -eq 1 -and $torn[0].Entry -ieq (Join-Path $GlobalCache "o\$Hash")) ''

    # -- 4: an error in real source must NOT be blamed on the cache
    $log = New-Log @(
        "src\apprt\win32\App.zig:120:5: error: use of undeclared identifier 'nope'"
        "D:\git\ghoztty\src\main.zig:9:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'source-file errors are never detected' ($torn.Count -eq 0) "got $($torn.Count)"

    # -- 5: a cache-adjacent path that is NOT <bucket>\<hash> shaped is refused
    $log = New-Log @(
        ".zig-cache\tmp\scratch.zig:1:1: error: expected type expression, found 'invalid token'"
        ".zig-cache\c\not-a-hash\gen.zig:1:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'non-hash-shaped cache paths are refused' ($torn.Count -eq 0) "got $($torn.Count)"

    # -- 6: duplicate errors in one entry collapse to one heal target
    $log = New-Log @(
        ".zig-cache\c\$Hash\options.zig:1:1: error: expected type expression, found 'invalid token'"
        ".zig-cache\c\$Hash\options.zig:2:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'duplicate lines collapse to one entry' ($torn.Count -eq 1) "got $($torn.Count)"

    # -- 7: the corroborating warning is surfaced, and heal deletes the entry ONCE
    $log = New-Log @(
        'Invalid timestamp in cache entry: 999999999999999999999999999999999999999999999999 err=error.Overflow'
    )
    $warn = @(Get-CacheCorruptionWarning -LogPath $log)
    Check 'timestamp-overflow warning is surfaced' ($warn.Count -eq 1) "got $($warn.Count)"

    # Stringified before Out-String (T883): `6>&1` puts InformationRecords on
    # the pipeline and Out-String FORMATS them to the host's width, so a
    # `CACHE HEAL` line long enough to wrap fails a -match on a host the author
    # never ran. ToString() keeps the message whole everywhere.
    $healOut = Invoke-CacheHeal -Entries $torn 6>&1 | ForEach-Object { $_.ToString() } | Out-String
    Check 'heal deletes the torn entry' (-not (Test-Path $EntryDir)) 'entry dir still exists'
    Check 'heal is loud (CACHE HEAL line names the entry)' ($healOut -match [regex]::Escape($EntryDir)) $healOut

    # a second heal of the same (now missing) entry is a SKIP, not an error
    $healOut2 = Invoke-CacheHeal -Entries $torn 6>&1 | ForEach-Object { $_.ToString() } | Out-String
    Check 'second heal of the same entry is a skip' ($healOut2 -match 'CACHE HEAL SKIP') $healOut2

    # -- 8: Invoke-CacheHeal refuses an entry that is not cache-shaped, even if handed one
    $bogus = [pscustomobject]@{ Entry = (Join-Path $FakeRepo 'src'); File = 'x'; Line = 'y' }
    New-Item -ItemType Directory -Path (Join-Path $FakeRepo 'src') -Force | Out-Null
    $healOut3 = Invoke-CacheHeal -Entries @($bogus) 6>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'heal refuses a non-cache directory' `
        ((Test-Path (Join-Path $FakeRepo 'src')) -and $healOut3 -match 'CACHE HEAL REFUSED') $healOut3

    # -- 9: floor-lane.ps1 still parses and its heal wiring dot-sources cleanly
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $RepoRoot 'scripts\floor-lane.ps1'), [ref]$tokens, [ref]$errors)
    Check 'floor-lane.ps1 parses' ($errors.Count -eq 0) "$($errors.Count) parse error(s)"
    $src = Get-Content (Join-Path $RepoRoot 'scripts\floor-lane.ps1') -Raw
    Check 'floor-lane dot-sources CacheHeal.ps1' ($src -match 'CacheHeal\.ps1') ''
    Check 'floor-lane heals at most once per lane' ($src -match 'healedThisLane') ''
    # T998: the detect/heal half moved into the shared library.
    Check 'floor-lane re-runs after a heal' ($src -match 'Invoke-TornCacheRepair') ''

    # -- 10: Test-CacheFileIntact knows the shapes a half-written file takes
    $probeDir = Join-Path $Sandbox 'probe'
    New-Item -ItemType Directory -Path $probeDir -Force | Out-Null
    $whole = Join-Path $probeDir 'whole.zig'
    Set-Content -Path $whole -Value 'pub const x: bool = false;' -Encoding Ascii  # adds the newline
    $empty = Join-Path $probeDir 'empty.zig'
    [System.IO.File]::WriteAllBytes($empty, (New-Object byte[] 0))
    $zeros = Join-Path $probeDir 'zeros.zig'
    [System.IO.File]::WriteAllBytes($zeros, (New-Object byte[] 2036))
    $cut = Join-Path $probeDir 'cut.zig'
    [System.IO.File]::WriteAllText($cut, "pub const x: bool = false;`npub const y")
    Check 'intact file reads as intact' (Test-CacheFileIntact -Path $whole) ''
    Check 'empty file reads as torn' (-not (Test-CacheFileIntact -Path $empty)) ''
    Check 'zero-filled file reads as torn' (-not (Test-CacheFileIntact -Path $zeros)) ''
    Check 'unterminated file reads as torn' (-not (Test-CacheFileIntact -Path $cut)) ''
    Check 'missing file reads as torn' (-not (Test-CacheFileIntact -Path (Join-Path $probeDir 'gone.zig'))) ''

    # -- 11: the T973 shape -- the cache is named ONLY by a declaration note,
    # every error: line points at intact source. Lines are the 2026-08-18
    # win32-lane log verbatim.
    $h11 = '0b3c0f31d02be43a2a65f80447be46bd'
    $e11 = Join-Path $LocalCache "c\$h11"
    New-Item -ItemType Directory -Path $e11 -Force | Out-Null
    # The truncated file still PARSES and is newline-terminated, so only the
    # note rule can see it: this arm fails if the heal leans on the disk check.
    Set-Content -Path (Join-Path $e11 'options.zig') -Value 'pub const flatpak: bool = false;' -Encoding Ascii
    $log = New-Log @(
        "src\build\Config.zig:689:27: error: root source file struct 'options' has no member named 'app_version'"
        '        .version = options.app_version,'
        '                   ~~~~~~~^~~~~~~~~~~~'
        ".zig-cache\c\$h11\options.zig:1:1: note: struct declared here"
        'pub const flatpak: bool = false;'
        'src\build_config.zig:37:39: note: called at comptime here'
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'the 2026-08-18 log names its entry' ($torn.Count -eq 1 -and $torn[0].Entry -ieq $e11) `
        $(if ($torn.Count -ge 1) { "$($torn.Count): $($torn[0].Entry)" } else { '(none)' })
    Check 'and says which rule fired' ($torn.Count -eq 1 -and $torn[0].Reason -eq 'declared-in-cache') `
        $(if ($torn.Count -ge 1) { $torn[0].Reason } else { '(none)' })

    # -- 12: a note that merely PASSES THROUGH intact generated code heals
    # nothing -- otherwise every genuine error with a generated frame in its
    # note chain would cost a rebuild.
    $log = New-Log @(
        "src\apprt\win32\App.zig:12:5: error: expected type 'u8', found 'bool'"
        ".zig-cache\c\$h11\options.zig:4:9: note: called at comptime here"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'a pass-through note on an intact file heals nothing' ($torn.Count -eq 0) "got $($torn.Count)"

    # -- 13: the same pass-through note DOES heal once the file is torn on disk
    [System.IO.File]::WriteAllBytes((Join-Path $e11 'options.zig'), (New-Object byte[] 2036))
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'a torn-on-disk file heals whatever line named it' `
        ($torn.Count -eq 1 -and $torn[0].Reason -eq 'corrupt-on-disk') `
        $(if ($torn.Count -ge 1) { $torn[0].Reason } else { "got $($torn.Count)" })

    # -- 14: a declaration note in REAL SOURCE is still never a heal target
    $log = New-Log @(
        "src\apprt\win32\App.zig:12:5: error: no field named 'nope' in struct 'Surface'"
        'D:\git\ghoztty\src\Surface.zig:40:1: note: struct declared here'
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'a declaration note in source is never detected' ($torn.Count -eq 0) "got $($torn.Count)"

    # -- 15: the /z ZIR store keeps one FILE per hash; that file is the entry
    $h15 = '5c2e7ab90d4f18e3aa71b6c0d9e4f2a1'
    $zFile = Join-Path $LocalCache "z\$h15"
    New-Item -ItemType Directory -Path (Join-Path $LocalCache 'z') -Force | Out-Null
    [System.IO.File]::WriteAllBytes($zFile, (New-Object byte[] 512))
    $log = New-Log @(
        ".zig-cache\z\${h15}:1:1: error: expected type expression, found 'invalid token'"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'a hash-file entry resolves to the file itself' ($torn.Count -eq 1 -and $torn[0].Entry -ieq $zFile) `
        $(if ($torn.Count -ge 1) { $torn[0].Entry } else { '(none)' })
    $healOut4 = Invoke-CacheHeal -Entries $torn 6>&1 | ForEach-Object { $_.ToString() } | Out-String
    Check 'heal deletes a hash-file entry' (-not (Test-Path $zFile)) $healOut4
    Check 'heal names the rule that fired' ($healOut4 -match 'rule: error-in-cache') $healOut4
    # =====================================================================
    # T1436: a torn FETCHED PACKAGE. The 2026-09-07 outage -- every build and
    # all four floor lanes red at once -- came through a shape none of the
    # arms above can see: no `:line:col:`, and an entry under `p\` whose name
    # is a package hash rather than a hex digest. Fixtures below reproduce the
    # real package directory's contents exactly (four AppleDouble sidecars,
    # AUTHORS.txt and OFL.txt, and no `fonts/`), which is what is still sitting
    # on the box as `<hash>.torn-20260907`.
    # =====================================================================

    $PkgAnon = 'N-V-__8AAIC5lwAVPJJzxnCAahSvZTIlG-HhtOvnM1uh-66x'
    $PkgNamed = 'libxev-0.0.0-86vtc4IcEwCqEYxEYoN_3KXmc6A9VLcm22aVImfvecYs'

    # T1499: written through a `\\?\` path, because `Set-Content` CANNOT
    # create a file named `._.` -- it strips the trailing dot and silently
    # leaves `._` instead. That is why every arm below was green while the
    # real heal could not delete the real package: the fixture had never
    # contained the one name that defeats the delete.
    function New-CacheFile {
        param([string]$Dir, [string]$Name, [string]$Content = 'x')
        [System.IO.File]::WriteAllText((ConvertTo-ExtendedPath -Path (Join-Path $Dir $Name)), $Content)
    }

    function New-TornPackageDir {
        param([string]$Root, [string]$Name)
        $d = Join-Path $Root "p\$Name"
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        foreach ($f in '._.', '._AUTHORS.txt', '._fonts', '._OFL.txt', 'AUTHORS.txt', 'OFL.txt') {
            New-CacheFile -Dir $d -Name $f
        }
        return $d
    }

    # -- 16: the real error line names the PACKAGE directory, both name shapes
    foreach ($pkg in @($PkgAnon, $PkgNamed)) {
        $pd = New-TornPackageDir -Root $GlobalCache -Name $pkg
        $log = New-Log @(
            "error: failed to check cache: '$pd\fonts\ttf\JetBrainsMono-Regular.ttf' file_hash FileNotFound"
        )
        $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
        Check "torn package is detected ($($pkg.Substring(0,6))...)" ($torn.Count -eq 1) "got $($torn.Count)"
        Check "and the entry is the package dir, not the file ($($pkg.Substring(0,6))...)" `
            ($torn.Count -eq 1 -and $torn[0].Entry -ieq $pd) `
            $(if ($torn.Count -ge 1) { $torn[0].Entry } else { '(none)' })
        Check "and says which rule fired ($($pkg.Substring(0,6))...)" `
            ($torn.Count -eq 1 -and $torn[0].Reason -eq 'torn-package') `
            $(if ($torn.Count -ge 1) { $torn[0].Reason } else { '(none)' })
    }

    # -- 17: NEGATIVE CONTROL -- the same line naming a path outside any cache
    # heals nothing. This is the arm that says the rule is about the cache and
    # not about the words "failed to check cache".
    $log = New-Log @(
        "error: failed to check cache: 'D:\git\ghoztty\src\font\res\JetBrainsMono-Regular.ttf' file_hash FileNotFound"
        "error: failed to check cache: 'C:\Users\someone\Downloads\thing.ttf' file_hash FileNotFound"
    )
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    Check 'a fetch-check line outside the cache heals nothing' ($torn.Count -eq 0) "got $($torn.Count)"

    # -- 18: NEGATIVE CONTROL -- a directory under `p\` whose name is not a
    # package hash is refused. The set-aside copy this box makes by hand is the
    # live example, and deleting one of those would destroy the evidence.
    foreach ($bad in @("$PkgAnon.torn-20260907", 'tmp', 'not-a-hash')) {
        $bd = Join-Path $GlobalCache "p\$bad"
        New-Item -ItemType Directory -Path $bd -Force | Out-Null
        $log = New-Log @("error: failed to check cache: '$bd\fonts\x.ttf' file_hash FileNotFound")
        $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
        Check "a non-package dir under p\ is refused ($bad)" ($torn.Count -eq 0) "got $($torn.Count)"
    }
    Check 'Test-PackageEntryName accepts the anonymous hash' (Test-PackageEntryName -Name $PkgAnon) ''
    Check 'Test-PackageEntryName accepts a named hash' (Test-PackageEntryName -Name $PkgNamed) ''
    Check 'Test-PackageEntryName rejects the set-aside copy' `
        (-not (Test-PackageEntryName -Name "$PkgAnon.torn-20260907")) ''

    # -- 19: the heal deletes the package directory, and refuses a p-bucket
    # path that is not package-shaped even when handed one directly.
    $pd = Join-Path $GlobalCache "p\$PkgAnon"
    $log = New-Log @("error: failed to check cache: '$pd\fonts\ttf\x.ttf' file_hash FileNotFound")
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $GlobalCache)
    $healOut5 = Invoke-CacheHeal -Entries $torn 6>&1 | ForEach-Object { $_.ToString() } | Out-String
    Check 'heal deletes the torn package directory' (-not (Test-Path $pd)) $healOut5
    Check 'heal names the torn-package rule' ($healOut5 -match 'rule: torn-package') $healOut5
    $bogusPkg = [pscustomobject]@{
        Entry  = (Join-Path $GlobalCache 'p\not-a-hash')
        File   = 'x'; Reason = 'torn-package'; Line = 'y'
    }
    $healOut6 = Invoke-CacheHeal -Entries @($bogusPkg) 6>&1 | ForEach-Object { $_.ToString() } | Out-String
    Check 'heal refuses a p-bucket dir that is not package-shaped' `
        ((Test-Path $bogusPkg.Entry) -and $healOut6 -match 'CACHE HEAL REFUSED') $healOut6

    # -- 20: Get-TornPackage -- the integrity question, asked WITHOUT a build.
    $ScanCache = Join-Path $Sandbox 'scan-cache'
    $tornPkg = New-TornPackageDir -Root $ScanCache -Name $PkgAnon
    $emptyPkg = Join-Path $ScanCache "p\$PkgNamed"
    New-Item -ItemType Directory -Path $emptyPkg -Force | Out-Null
    $found = @(Get-TornPackage -GlobalCacheDir $ScanCache)
    Check 'the scan finds both suspect packages' ($found.Count -eq 2) "got $($found.Count)"
    Check 'and names the orphan sidecar' `
        (@($found | Where-Object { $_.Reason -eq 'orphan-sidecar' -and $_.Entry -ieq $tornPkg }).Count -eq 1) `
        (($found | ForEach-Object { "$($_.Reason):$($_.Entry)" }) -join '; ')
    Check 'and names the empty package' `
        (@($found | Where-Object { $_.Reason -eq 'empty-package' -and $_.Entry -ieq $emptyPkg }).Count -eq 1) ''

    # NEGATIVE CONTROL for the scan: an intact package (including the `._.`
    # root sidecar, which ships in three of this box's real packages and names
    # no sibling) and a non-package directory are both left alone.
    $CleanCache = Join-Path $Sandbox 'clean-cache'
    $good = Join-Path $CleanCache "p\$PkgAnon"
    New-Item -ItemType Directory -Path (Join-Path $good 'fonts') -Force | Out-Null
    foreach ($f in '._.', '._fonts', '._OFL.txt', 'OFL.txt') {
        New-CacheFile -Dir $good -Name $f
    }
    New-Item -ItemType Directory -Path (Join-Path $CleanCache 'p\tmp') -Force | Out-Null
    Check 'an intact package (with a ._. root sidecar) is not flagged' `
        ((@(Get-TornPackage -GlobalCacheDir $CleanCache)).Count -eq 0) `
        ((@(Get-TornPackage -GlobalCacheDir $CleanCache) | ForEach-Object { "$($_.Reason):$($_.Detail)" }) -join '; ')
    Check 'a cache with no p\ at all scans clean' `
        ((@(Get-TornPackage -GlobalCacheDir (Join-Path $Sandbox 'no-such-cache'))).Count -eq 0) ''

    # -- 21: the claim's cache report can tell "big" from "torn". build-cache
    # `check` is what go-loop-exec.ps1 claim runs (as `sweep`), so this is the
    # reachability arm for that goal.
    $bcScript = Join-Path $RepoRoot 'scripts\build-cache.ps1'
    $bcTorn = & powershell -NoProfile -ExecutionPolicy Bypass -File $bcScript check `
        -Repo $FakeRepo -CacheDir $ScanCache -MinFreeGB 0 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'build-cache check reports a torn package' ($bcTorn -match 'BUILD CACHE TORN: 2 fetched package') $bcTorn
    Check 'and names the entry to delete' ($bcTorn -match [regex]::Escape($tornPkg)) $bcTorn
    $bcClean = & powershell -NoProfile -ExecutionPolicy Bypass -File $bcScript check `
        -Repo $FakeRepo -CacheDir $CleanCache -MinFreeGB 0 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'a healthy cache prints no torn line' ($bcClean -notmatch 'BUILD CACHE TORN') $bcClean

    # -- 22: end to end. floor-lane runs a command that fails exactly the way
    # 2026-09-07 failed while the package directory exists, and succeeds once
    # it is gone -- so a PASS here is proof the lane healed and re-ran rather
    # than reporting a bare FAIL. This is the arm arm 9 could not be.
    $E2ECache = Join-Path $Sandbox 'e2e-cache'
    $e2ePkg = New-TornPackageDir -Root $E2ECache -Name $PkgAnon
    $failScript = Join-Path $Sandbox 'e2e-fail.ps1'
    @(
        "if (Test-Path '$e2ePkg') {"
        "  Write-Host `"error: failed to check cache: '$e2ePkg\fonts\ttf\JetBrainsMono-Regular.ttf' file_hash FileNotFound`""
        "  exit 1"
        "}"
        "Write-Host 'rebuilt clean'"
        "exit 0"
    ) | Set-Content -Path $failScript -Encoding Ascii
    $laneOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'scripts\floor-lane.ps1') `
        -Command "powershell -NoProfile -File $failScript" -CacheDir $E2ECache -MinFreeGB 0 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'floor-lane heals the torn package it was handed' (-not (Test-Path $e2ePkg)) $laneOut
    Check 'floor-lane says it healed and re-ran' ($laneOut -match 'healed 1 torn cache entr') $laneOut
    Check 'and the re-run passes, so the lane is not a bare FAIL' ($laneOut -match 'FLOOR SUMMARY: command=PASS') $laneOut

    # =====================================================================
    # T1499: the delete has to be able to WIN. On 2026-09-12 all four floor
    # lanes died on a real torn package, the heal FOUND it, and the delete
    # then threw on the AppleDouble file named `._.` -- so the lane re-ran
    # into the same failure and the box stayed red until a human deleted it
    # by hand with a `\\?\` path. Arms 23-26 are that failure as a test.
    # =====================================================================

    # -- 23: the hard case is real. The ordinary recursive delete cannot
    # remove a directory holding `._.`, and this arm is the proof: without it
    # the arms below could pass against a delete that never needed fixing.
    $HardCache = Join-Path $Sandbox 'hard-cache'
    $hardPkg = New-TornPackageDir -Root $HardCache -Name $PkgAnon
    $ordinaryFailed = $false
    try { Remove-Item -LiteralPath $hardPkg -Recurse -Force -ErrorAction Stop }
    catch { $ordinaryFailed = $true }
    Check 'Remove-Item cannot delete a package holding a ._. file' `
        ($ordinaryFailed -and (Test-Path -LiteralPath $hardPkg)) `
        "threw=$ordinaryFailed still-there=$(Test-Path -LiteralPath $hardPkg)"

    # -- 24: the heal deletes it anyway, and says which path it needed.
    $log = New-Log @("error: failed to check cache: '$hardPkg\fonts\ttf\x.ttf' file_hash FileNotFound")
    $torn = @(Get-TornCacheEntry -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $HardCache)
    $hardHeal = @(Invoke-CacheHeal -Entries $torn 6>&1)
    $hardOut = ($hardHeal | ForEach-Object { $_.ToString() }) -join "`n"
    $hardCount = @($hardHeal | Where-Object { $_ -is [int] })
    Check 'the heal deletes a package holding a ._. file' (-not (Test-Path -LiteralPath $hardPkg)) $hardOut
    Check 'and reports one entry healed, not zero' `
        ($hardCount.Count -eq 1 -and $hardCount[0] -eq 1) "$($hardCount -join ',')`n$hardOut"
    Check 'and names the extended-path fallback it needed' ($hardOut -match 'extended-delete') $hardOut

    # Remove-TreeHard on its own terms: a nested `._.`, and an absent path.
    $nest = Join-Path $Sandbox 'nested\sub\deeper'
    New-Item -ItemType Directory -Path $nest -Force | Out-Null
    New-CacheFile -Dir $nest -Name '._.'
    New-CacheFile -Dir (Split-Path -Parent $nest) -Name '._.'
    $rh = Remove-TreeHard -Path (Join-Path $Sandbox 'nested')
    Check 'Remove-TreeHard removes a nested ._. tree whole' `
        ($rh.Removed -and -not (Test-Path -LiteralPath (Join-Path $Sandbox 'nested'))) "$($rh.Method) $($rh.Error)"
    $rhAbsent = Remove-TreeHard -Path (Join-Path $Sandbox 'no-such-thing')
    Check 'Remove-TreeHard on an absent path is a no-op success' `
        ($rhAbsent.Removed -and $rhAbsent.Method -eq 'absent') $rhAbsent.Method

    # -- 25: a heal that genuinely cannot finish leaves a tell, so the next
    # `build-cache check` cannot call the half-removed package clean. That was
    # the second half of the 2026-09-12 hour: the partial delete had taken the
    # `._fonts` sidecar with it, which was the only thing the integrity scan
    # could see, and the report then said the cache was fine.
    $MarkCache = Join-Path $Sandbox 'marker-cache'
    $markPkg = Join-Path $MarkCache "p\$PkgAnon"
    New-Item -ItemType Directory -Path $markPkg -Force | Out-Null
    New-CacheFile -Dir $markPkg -Name 'AUTHORS.txt'
    Check 'a package with no sidecar tell scans clean before the marker' `
        ((@(Get-TornPackage -GlobalCacheDir $MarkCache)).Count -eq 0) ''
    Set-CacheHealFailedMarker -Entry $markPkg
    $marked = @(Get-TornPackage -GlobalCacheDir $MarkCache)
    Check 'a failed heal makes the same package report torn' `
        ($marked.Count -eq 1 -and $marked[0].Reason -eq 'heal-failed') `
        (($marked | ForEach-Object { "$($_.Reason):$($_.Detail)" }) -join '; ')
    $bcMarked = & powershell -NoProfile -ExecutionPolicy Bypass -File $bcScript check `
        -Repo $FakeRepo -CacheDir $MarkCache -MinFreeGB 0 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    Check 'build-cache check names the failed heal' ($bcMarked -match 'heal-failed') $bcMarked

    # -- 26: the whole-cache clear takes the same route, so `build-cache
    # clear` cannot be defeated by the same filename.
    $ClearCache = Join-Path $Sandbox 'clear-cache'
    New-TornPackageDir -Root $ClearCache -Name $PkgAnon | Out-Null
    $cleared = Clear-BuildCache -CacheDir $ClearCache
    Check 'Clear-BuildCache removes a cache holding a ._. file' `
        ($cleared.Removed -and -not (Test-Path -LiteralPath $ClearCache)) `
        "removed=$($cleared.Removed) err=$($cleared.Error)"

    # =====================================================================
    # T998: every build path heals, not only the floor lanes. The policy
    # lived in floor-lane.ps1's lane loop, so the delivery's staging build,
    # the harnesses' own rebuild and a hand-run `zig build` met the same torn
    # entry with no recognition and reported red code. Arms 27-31 drive the
    # shared functions and the hand-run wrapper end to end with a stand-in
    # zig that fails while a planted torn entry exists and passes once it is
    # gone -- so a pass is proof of heal-and-re-run, not of a green build.
    # =====================================================================
    $T998Cache = Join-Path $Sandbox 't998-cache'
    $t998Entry = Join-Path $T998Cache "c\$Hash"
    $t998File = Join-Path $t998Entry 'options.zig'
    $runCount = Join-Path $Sandbox 't998-runs.txt'
    $argsSeen = Join-Path $Sandbox 't998-args.txt'
    $fakeZig = Join-Path $Sandbox 'fake-zig.ps1'
    @(
        "Add-Content -Path '$runCount' -Value 'run'"
        "Set-Content -Path '$argsSeen' -Value (`$args -join ' ')"
        "if (Test-Path '$t998File') {"
        "  Write-Host `"${t998File}:1:1: error: expected type expression, found 'invalid token'`""
        "  exit 1"
        "}"
        "Write-Host 'rebuilt clean'"
        "exit 0"
    ) | Set-Content -Path $fakeZig -Encoding Ascii
    $fakeSrcErr = Join-Path $Sandbox 'fake-zig-source-error.ps1'
    @(
        "Add-Content -Path '$runCount' -Value 'run'"
        "Write-Host 'src\Surface.zig:12:5: error: use of undeclared identifier ''oops'''"
        "exit 1"
    ) | Set-Content -Path $fakeSrcErr -Encoding Ascii
    $fakePrefix = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File')
    function Reset-T998 {
        New-Item -ItemType Directory -Path $t998Entry -Force | Out-Null
        [System.IO.File]::WriteAllBytes($t998File, (New-Object byte[] 2036))
        if (Test-Path $runCount) { Remove-Item -LiteralPath $runCount -Force }
    }
    function Get-T998Runs { if (Test-Path $runCount) { @(Get-Content $runCount).Count } else { 0 } }

    # -- 27: Invoke-TornCacheRepair is the lane policy's detect/heal half,
    # callable from anywhere: blames and deletes the entry, names who healed.
    Reset-T998
    $log = New-Log @("${t998File}:1:1: error: expected type expression, found 'invalid token'")
    $rep = @(Invoke-TornCacheRepair -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $T998Cache -Label 'unit build' 6>&1)
    $repOut = ($rep | ForEach-Object { $_.ToString() }) -join "`n"
    $repN = @($rep | Where-Object { $_ -is [int] })
    Check 'T998 repair blames one entry and asks for a retry' ($repN.Count -eq 1 -and $repN[0] -eq 1) "$($repN -join ',')`n$repOut"
    Check 'T998 repair deletes the torn entry' (-not (Test-Path $t998Entry)) $repOut
    Check 'T998 repair names who healed' ($repOut -match 'unit build healed 1 torn cache entr') $repOut
    $log = New-Log @("src\Surface.zig:12:5: error: use of undeclared identifier 'oops'")
    $rep0 = @(Invoke-TornCacheRepair -LogPath $log -RepoPath $FakeRepo -GlobalCacheDir $T998Cache 6>&1)
    $rep0N = @($rep0 | Where-Object { $_ -is [int] })
    Check 'T998 repair of a source error blames nothing (no retry)' ($rep0N.Count -eq 1 -and $rep0N[0] -eq 0) "$($rep0N -join ',')"

    # -- 28: Invoke-ZigBuildHealed, end to end: red on the torn entry, healed,
    # re-run once, green.
    Reset-T998
    $hb = Invoke-ZigBuildHealed -Arguments ($fakePrefix + @($fakeZig, 'build')) -RepoPath $FakeRepo `
        -GlobalCacheDir $T998Cache -ZigExe 'powershell' -Label 'unit build' 6>$null
    Check 'T998 healed build re-runs to green' ($hb.ExitCode -eq 0 -and $hb.Healed) "exit=$($hb.ExitCode) healed=$($hb.Healed) out=$($hb.Output)"
    Check 'T998 healed build ran exactly twice' ((Get-T998Runs) -eq 2) "runs=$(Get-T998Runs)"
    Check 'T998 healed build keeps the red run as evidence' `
        ($hb.FirstLog -and (Test-Path $hb.FirstLog) -and ((Get-Content $hb.FirstLog -Raw) -match 'invalid token')) "log=$($hb.FirstLog)"
    Check 'T998 healed build output is the re-run''s' ($hb.Output -match 'rebuilt clean') $hb.Output

    # -- 29: the negative. A genuine source error is NOT retried: one run,
    # the red exit code, nothing healed.
    Reset-T998
    $hn = Invoke-ZigBuildHealed -Arguments ($fakePrefix + @($fakeSrcErr, 'build')) -RepoPath $FakeRepo `
        -GlobalCacheDir $T998Cache -ZigExe 'powershell' 6>$null
    Check 'T998 a source error stays red and unhealed' ($hn.ExitCode -eq 1 -and -not $hn.Healed) "exit=$($hn.ExitCode) healed=$($hn.Healed)"
    Check 'T998 a source error runs exactly once' ((Get-T998Runs) -eq 1) "runs=$(Get-T998Runs)"
    Check 'T998 and leaves unrelated cache entries alone' (Test-Path $t998File) ''

    # -- 30: scripts\zig-build.ps1, the hand-run path, end to end through a
    # real child process; and the `-D...` flags reach zig untouched, which is
    # the reason the wrapper has no param block.
    Reset-T998
    $zbOut = & powershell -NoProfile -ExecutionPolicy Bypass -Command (
        "`$env:ZIG_GLOBAL_CACHE_DIR = '$T998Cache'; " +
        "`$env:GHOZTTY_BUILD_TEMP = '$(Join-Path $Sandbox 't998-temp')'; " +
        "`$env:GHOZTTY_ZIG_BUILD_EXE = 'powershell'; " +
        "`$env:GHOZTTY_ZIG_BUILD_PREFIX = '$(($fakePrefix + @($fakeZig)) -join '|')'; " +
        "& '$(Join-Path $RepoRoot 'scripts\zig-build.ps1')' -Dapp-runtime=win32 -Doptimize=Debug; exit `$LASTEXITCODE") 2>&1 |
        ForEach-Object { $_.ToString() } | Out-String
    $zbExit = $LASTEXITCODE
    Check 'T998 zig-build.ps1 heals and exits 0' ($zbExit -eq 0 -and -not (Test-Path $t998Entry)) "exit=$zbExit`n$zbOut"
    Check 'T998 zig-build.ps1 says it healed and re-ran' ($zbOut -match 'zig-build: healed a torn cache entry and re-ran; the re-run PASSED') $zbOut
    Check 'T998 zig-build.ps1 streams zig''s own output' ($zbOut -match 'invalid token' -and $zbOut -match 'rebuilt clean') $zbOut
    $seen = if (Test-Path $argsSeen) { (Get-Content $argsSeen -Raw).Trim() } else { '' }
    Check 'T998 zig-build.ps1 forwards -D flags verbatim' ($seen -eq 'build -Dapp-runtime=win32 -Doptimize=Debug') "saw '$seen'"

    # -- 31: the wiring. Every other build path calls the shared heal.
    foreach ($w in @(
            @{ File = 'scripts\launch-upgrade.ps1'; Fn = 'Invoke-TornCacheRepair' },
            @{ File = 'scripts\floor-lane.ps1'; Fn = 'Invoke-TornCacheRepair' },
            @{ File = 'test\win32\lib\BuildFresh.ps1'; Fn = 'Invoke-ZigBuildHealed' },
            @{ File = 'test\win32\lib\TestClient.ps1'; Fn = 'Invoke-ZigBuildHealed' })) {
        $wp = Join-Path $RepoRoot $w.File
        $werr = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($wp, [ref]$null, [ref]$werr)
        $wsrc = Get-Content $wp -Raw
        Check "T998 $($w.File) parses, loads CacheHeal.ps1 and calls $($w.Fn)" `
            ($werr.Count -eq 0 -and $wsrc -match 'CacheHeal\.ps1' -and $wsrc -match [regex]::Escape($w.Fn)) `
            "parse errors=$($werr.Count)"
    }

    # -- 32-38: T4370. Defender quarantined the build runner zig had just
    # compiled; zig's h\ manifest kept claiming it, so every build died with
    # `failed to spawn build runner ...: FileNotFound` until the manifests
    # naming compiler\build_runner.zig were removed. Planted tree, planted
    # detections - the box's real Defender history is never a fixture.
    $rqRepo = Join-Path $Sandbox 'rq-repo'
    $rqCache = Join-Path $rqRepo '.zig-cache'
    $rqHash = '364944d7ee0b2228a332919f372863aa'
    $rqEntry = Join-Path $rqCache "o\$rqHash"
    $rqExe = Join-Path $rqEntry 'build.exe'
    $rqH = Join-Path $rqCache 'h'
    $rqRunnerMan = Join-Path $rqH '023b1ef3e3b24716b31b4c2b9bc0e007.txt'
    $rqOtherMan = Join-Path $rqH 'aaaa1ef3e3b24716b31b4c2b9bc0e007.txt'
    $rqAside = Join-Path $rqH 'ffebd5b11dcabf160610fff079d6ed1a.txt.t3319-aside'
    function Reset-T4370 {
        param([switch]$RunnerPresent)
        if (Test-Path $rqRepo) { Remove-TreeHard -Path $rqRepo | Out-Null }
        New-Item -ItemType Directory -Path $rqEntry, $rqH -Force | Out-Null
        Set-Content -Path (Join-Path $rqEntry 'build.pdb') -Value 'pdb' -Encoding Ascii
        if ($RunnerPresent) { Set-Content -Path $rqExe -Value 'exe' -Encoding Ascii }
        # The real manifest shape: header, then the root source first.
        Set-Content -Path $rqRunnerMan -Encoding Ascii -Value @('0',
            '66312 9851624187430689 1760180002000000000 14fae37210c02c5e37e12220a8d796e3 1 compiler\build_runner.zig',
            '33161 25332747905186771 1796618694195737000 dddfc9bb7118b530ce3d01bd15324f80 0 build.zig')
        Set-Content -Path $rqOtherMan -Encoding Ascii -Value @('0',
            '1200 1 1 14fae37210c02c5e37e12220a8d796e3 0 src\main_ghostty.zig',
            '1201 1 1 14fae37210c02c5e37e12220a8d796e3 1 compiler\build_runner.zig')
        Set-Content -Path $rqAside -Encoding Ascii -Value @('0',
            '1 1 1 14fae37210c02c5e37e12220a8d796e3 1 compiler\build_runner.zig')
    }
    $rqLine = "error: failed to spawn build runner .zig-cache\o\$rqHash\build.exe: FileNotFound"
    $rqDet = @([pscustomobject]@{
            ThreatID = 2147731849; ThreatName = 'Trojan:Win32/Bearfoos.B!ml'
            InitialDetectionTime = (Get-Date).AddMinutes(-5); ActionSuccess = $true
            Resources = @("file:_$rqExe") })

    # -- 32: the observed line is parsed, resolved into the cache, and the
    # runner is known to be absent.
    Reset-T4370
    $log = New-Log @('some build noise', $rqLine)
    $sf = Get-SpawnFailedRunner -LogPath $log -RepoPath $rqRepo
    Check 'T4370 spawn failure names the runner and its o\ entry' `
        ($sf -and $sf.Entry -ieq $rqEntry -and $sf.Runner -ieq $rqExe -and $sf.Error -eq 'FileNotFound' -and $sf.Missing) `
        "$($sf | Out-String)"
    $sfOut = Get-SpawnFailedRunner -LogPath (New-Log @('error: failed to spawn build runner C:\tools\build.exe: FileNotFound')) -RepoPath $rqRepo
    Check 'T4370 NEGATIVE CONTROL: a runner path outside any cache is never named' (-not $sfOut) "$($sfOut | Out-String)"

    # -- 33: the manifests are recognised by their ROOT source (line 2), so
    # a manifest that merely imports build_runner.zig later, and a set-aside
    # copy, are left alone.
    $man = @(Get-BuildRunnerManifest -CacheRoot $rqCache)
    Check 'T4370 exactly the build-runner manifest is found' `
        ($man.Count -eq 1 -and $man[0] -ieq $rqRunnerMan) "found: $($man -join '; ')"

    # -- 34: Defender named it -> one QUARANTINED line, manifest + output dir
    # gone, everything else kept, retry asked for.
    $rqOut = @(Invoke-RunnerSpawnRepair -LogPath $log -RepoPath $rqRepo -Label 'LANE win32' -Detections $rqDet 6>&1)
    $rqN = @($rqOut | Where-Object { $_ -is [int] })
    $rqText = ($rqOut | ForEach-Object { $_.ToString() }) -join "`n"
    Check 'T4370 quarantine asks for one retry' ($rqN.Count -eq 1 -and $rqN[0] -eq 1) "$($rqN -join ',')`n$rqText"
    Check 'T4370 quarantine headline names the threat, the file and the user''s call' `
        ($rqText -match 'BUILD RUNNER QUARANTINED: Defender flagged Trojan:Win32/Bearfoos\.B!ml' -and
        $rqText -match [regex]::Escape($rqExe) -and $rqText -match 'user''s call') $rqText
    Check 'T4370 quarantine removes the runner manifest and output dir' `
        (-not (Test-Path $rqRunnerMan) -and -not (Test-Path $rqEntry)) $rqText
    Check 'T4370 quarantine leaves other manifests and set-aside copies alone' `
        ((Test-Path $rqOtherMan) -and (Test-Path $rqAside)) $rqText

    # -- 35: NEGATIVE CONTROL. Runner present, no detection: the spawn failed
    # for some other reason. Named, not retried, nothing touched.
    Reset-T4370 -RunnerPresent
    $rqOut = @(Invoke-RunnerSpawnRepair -LogPath (New-Log @(($rqLine -replace 'FileNotFound', 'SystemResources'))) `
            -RepoPath $rqRepo -Detections @() 6>&1)
    $rqN = @($rqOut | Where-Object { $_ -is [int] })
    $rqText = ($rqOut | ForEach-Object { $_.ToString() }) -join "`n"
    Check 'T4370 NEGATIVE CONTROL: a present runner with no detection is not retried' `
        ($rqN.Count -eq 1 -and $rqN[0] -eq 0 -and $rqText -match 'not a cache fault') "$($rqN -join ',')`n$rqText"
    Check 'T4370 NEGATIVE CONTROL: and nothing is removed' ((Test-Path $rqRunnerMan) -and (Test-Path $rqExe)) $rqText

    # -- 36: runner present but Defender flagged it (the `Unexpected` step,
    # while the scan still holds the file) - that is the runner's fault too.
    $rqOut = @(Invoke-RunnerSpawnRepair -LogPath (New-Log @(($rqLine -replace 'FileNotFound', 'Unexpected'))) `
            -RepoPath $rqRepo -Detections $rqDet 6>&1)
    $rqN = @($rqOut | Where-Object { $_ -is [int] })
    Check 'T4370 a flagged runner still on disk is repaired too' `
        ($rqN.Count -eq 1 -and $rqN[0] -eq 1 -and -not (Test-Path $rqRunnerMan)) "$($rqN -join ',')"

    # -- 37: gone with no detection (the T1054 partial-prune shape): MISSING.
    Reset-T4370
    $rqOut = @(Invoke-RunnerSpawnRepair -LogPath $log -RepoPath $rqRepo -Detections @() 6>&1)
    $rqN = @($rqOut | Where-Object { $_ -is [int] })
    $rqText = ($rqOut | ForEach-Object { $_.ToString() }) -join "`n"
    Check 'T4370 a runner gone without a detection reads MISSING and retries' `
        ($rqN.Count -eq 1 -and $rqN[0] -eq 1 -and $rqText -match 'BUILD RUNNER MISSING \(FileNotFound\)' -and -not (Test-Path $rqRunnerMan)) `
        "$($rqN -join ',')`n$rqText"

    # -- 38: the wiring. Invoke-TornCacheRepair - the one call every build
    # path makes - routes a spawn failure here and asks for the retry. Real
    # Defender is asked (read-only); it names nothing in this sandbox, so the
    # verdict is MISSING, or "could not be asked" on a box without it.
    Reset-T4370
    $rqOut = @(Invoke-TornCacheRepair -LogPath $log -RepoPath $rqRepo -Label 'LANE win32' 6>&1)
    $rqN = @($rqOut | Where-Object { $_ -is [int] })
    $rqText = ($rqOut | ForEach-Object { $_.ToString() }) -join "`n"
    Check 'T4370 Invoke-TornCacheRepair heals a vanished build runner' `
        ($rqN.Count -eq 1 -and $rqN[0] -eq 1 -and $rqText -match 'BUILD RUNNER MISSING' -and -not (Test-Path $rqRunnerMan)) `
        "$($rqN -join ',')`n$rqText"

    Complete-TestBody  # T1039: the run reached the end of its body
}
finally {
    if (Test-Path $Sandbox) { Remove-TreeHard -Path $Sandbox | Out-Null }
}

# A clean green run stamps the covered files (T783) so scripts\guard-due.ps1 can
# answer "has this harness been run against the heal library as it now stands?".
# Added by T883: the `cache-heal` row has existed since T494 but nothing here
# ever wrote its stamp, so the row could only be satisfied by hand and read as
# permanently due after any edit. Red leaves the stamp alone (red stays due).
if ($script:Failures -eq 0) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'scripts\guard-due.ps1') `
        update -Guard cache-heal -Repo $RepoRoot 2>&1 | ForEach-Object { "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:Passes -Fail $script:Failures
