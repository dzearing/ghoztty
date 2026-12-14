# build-fresh-guard acceptance (T1028): an acceptance run refuses, BEFORE it
# launches or types anything, to GRADE a zig-out exe that is older than the
# sources it is being asked to measure.
#
#   powershell -NoProfile -File test\win32\build-fresh-guard.ps1
#   powershell -NoProfile -File test\win32\build-fresh-guard.ps1 -NegativeControl
#
# Non-interactive and launches nothing: the subject is the gate itself. Both
# sides of it are played inside a THROWAWAY REPO under $TEMP - a `src\` tree,
# a `build.zig`, and a `zig-out\bin\ghoztty.cmd` stub that answers `+version`
# the way the real exe does - so the stale case can be produced by writing a
# file rather than by waiting for the real tree to drift, and the fresh case is
# the same fixture with the timestamps the other way round. The real zig-out
# exe still gets a positive control in section F: without it this file could
# pass while the gate rejected every ordinary run.
#
# isolation: none - the only verb ever run is `+version`, which prints the build banner and opens no pipe; no app is launched.
param(
    [string]$Exe = 'D:\git\ghoztty\zig-out\bin\ghoztty.exe',

    # Invert one assertion, to prove a green run here is evidence and not a
    # script that asserts nothing (T221's shape).
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'

# T1511: the shared scorer, and the dot-source is also what ARMS the run - a
# body that unwinds before `Complete-TestBody` may not print a pass, and the
# guard-stamping child below reads the same state and refuses to write.
. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')

$script:failures = 0
$script:passes = 0
$script:skipped = 0
$script:negReached = $false
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$tmp = Join-Path $env:TEMP "ghoztty-buildfresh-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Assert($name, $cond) {
    if ($cond) { "  PASS $name"; $script:passes++ } else { "  FAIL $name"; $script:failures++ }
}

# Run a scriptblock and return the exception message it threw, or $null.
function Get-Throw($block) {
    try { & $block | Out-Null; return $null } catch { return "$($_.Exception.Message)" }
}

# A throwaway repo: src\ with two .zig files, a docs-only .md, a gtk file, a
# build.zig, and a zig-out\bin stub exe that answers `+version` as Debug.
function New-FixtureRepo($name) {
    $root = Join-Path $tmp $name
    foreach ($d in @('src', 'src\apprt\win32', 'src\apprt\gtk', 'zig-out\bin')) {
        New-Item -ItemType Directory -Force (Join-Path $root $d) | Out-Null
    }
    Set-Content -LiteralPath (Join-Path $root 'build.zig') -Value 'pub fn build() void {}' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $root 'src\main.zig') -Value 'const a = 1;' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $root 'src\apprt\win32\App.zig') -Value 'const b = 2;' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $root 'src\notes.md') -Value '# docs only' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $root 'src\apprt\gtk\App.zig') -Value 'const c = 3;' -Encoding ascii
    $exe = Join-Path $root 'zig-out\bin\ghoztty.cmd'
    Set-Content -LiteralPath $exe -Encoding ascii -Value @(
        '@echo off',
        'echo Ghostty 1.4.0-stub',
        'echo Build Config',
        'echo   - build mode    : .Debug',
        'echo   - app runtime   : .win32'
    )
    # Every fixture file starts four hours old, so a section that ages ONE file
    # is measuring that file. Without this the just-written ones all carry
    # "now" and hold the high-water mark themselves.
    foreach ($f in [System.IO.Directory]::EnumerateFiles($root, '*', 'AllDirectories')) {
        [System.IO.File]::SetLastWriteTimeUtc($f, [datetime]::UtcNow.AddMinutes(-240))
    }
    return [pscustomobject]@{ Root = $root; Exe = $exe }
}

# Stamp a file's mtime, in minutes relative to now.
function Set-Age($path, $minutesAgo) {
    [System.IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.AddMinutes(-$minutesAgo))
}

# The high-water scan is cached per repo per process; a fixture that moves its
# own timestamps has to drop that cache to be measured again.
function Reset-FreshCache {
    if ($script:GhozttyFreshCache) { $script:GhozttyFreshCache.Clear() }
}

. (Join-Path $PSScriptRoot 'lib\BuildMode.ps1')
. (Join-Path $PSScriptRoot 'lib\CleanSlate.ps1')

# ============================================================================
"== A: the high-water mark is the newest thing that can change the exe"
# ============================================================================
$fx = New-FixtureRepo 'a'
Set-Age (Join-Path $fx.Root 'src\main.zig') 90
Set-Age (Join-Path $fx.Root 'src\apprt\win32\App.zig') 60
Set-Age (Join-Path $fx.Root 'build.zig') 120
Set-Age (Join-Path $fx.Root 'src\notes.md') 1
Set-Age (Join-Path $fx.Root 'src\apprt\gtk\App.zig') 2
Reset-FreshCache

$high = Get-GhozttySourceHighWater -Repo $fx.Root
Assert "A1 the scan finds a high-water mark" ($null -ne $high)
Assert "A2 it is the newest .zig, not the newest file" ($high.Path -like '*App.zig')
Assert "A3 a docs-only edit under src\ does not raise it" ($high.Path -notlike '*notes.md')
Assert "A4 nor does Linux's frontend, which this exe cannot contain" `
    ($high.Path -notlike '*\gtk\*')
Assert "A5 build.zig is counted as a source" `
    ((Get-GhozttySourceHighWater -Repo $fx.Root).Count -ge 3)

# ============================================================================
"== B: the predicate compares that mark against the exe"
# ============================================================================
$fxB = New-FixtureRepo 'b'
Set-Age (Join-Path $fxB.Root 'src\main.zig') 120
Set-Age $fxB.Exe 30
Reset-FreshCache
$fresh = Test-GhozttyFreshBuild -Exe $fxB.Exe -Repo $fxB.Root
Assert "B1 an exe newer than every source is fresh" ($fresh.Fresh)
Assert "B2 and it is in scope, so the answer means something" ($fresh.InScope)

Set-Age (Join-Path $fxB.Root 'src\main.zig') 5
Reset-FreshCache
$stale = Test-GhozttyFreshBuild -Exe $fxB.Exe -Repo $fxB.Root
Assert "B3 a source edited after the build reads as stale" (-not $stale.Fresh)
Assert "B4 and the drift is reported in seconds" ($stale.DriftSeconds -gt 60)
Assert "B5 naming the file that holds the mark" ($stale.HighWaterPath -like '*main.zig')

# Out of scope: an exe that nobody claims was built from this tree.
$outside = Join-Path $tmp 'elsewhere.cmd'
Set-Content -LiteralPath $outside -Value '@echo off' -Encoding ascii
Assert "B6 an exe outside zig-out is out of scope, not stale" `
    ((Test-GhozttyFreshBuild -Exe $outside -Repo $fxB.Root).Fresh)
Assert "B7 and it says so, rather than claiming to have measured it" `
    (-not (Test-GhozttyFreshBuild -Exe $outside -Repo $fxB.Root).InScope)

# ============================================================================
"== C: the assert refuses a stale exe, and says how to clear it"
# ============================================================================
$msg = Get-Throw { Assert-GhozttyFreshBuild -Exe $fxB.Exe -Repo $fxB.Root }
Assert "C1 a stale exe throws" ($null -ne $msg)
Assert "C2 the message names the exe" ($msg -match [regex]::Escape($fxB.Exe))
Assert "C3 and the source that outran it" ($msg -match 'main\.zig')
Assert "C4 and how old it is" ($msg -match 'minutes|hours|seconds')
Assert "C5 and gives the build command" ($msg -match '-Doptimize=Debug')
Assert "C6 and says why a green would be worse than a red" ($msg -match 'STAMP')
Assert "C7 and names the rebuild opt-in for a no-relink edit" `
    ($msg -match 'GHOZTTY_TEST_REBUILD_STALE')
Assert "C8 and the explicit hatch for a box that cannot build" `
    ($msg -match 'GHOZTTY_TEST_ALLOW_STALE')

Set-Age $fxB.Exe 0
Reset-FreshCache
Assert "C9 a fresh exe passes silently" `
    ($null -eq (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxB.Exe -Repo $fxB.Root }))

# ============================================================================
"== D: the hatches are explicit acts, and the witness clears a no-relink build"
# ============================================================================
$fxD = New-FixtureRepo 'd'
Set-Age $fxD.Exe 60
Set-Age (Join-Path $fxD.Root 'src\main.zig') 5
Reset-FreshCache
Assert "D1 stale by default" `
    ($null -ne (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root }))
Assert "D2 -Allow lets it through" `
    ($null -eq (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root -Allow }))

$env:GHOZTTY_TEST_ALLOW_STALE = '1'
Assert "D3 GHOZTTY_TEST_ALLOW_STALE=1 does the same" `
    ($null -eq (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root }))
Remove-Item Env:GHOZTTY_TEST_ALLOW_STALE -ErrorAction SilentlyContinue
Assert "D4 and clearing it restores the refusal" `
    ($null -ne (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root }))

# The wedge case, played without zig: a build that relinks nothing leaves the
# exe's mtime where it was, so only the witness can clear the drift.
Write-GhozttyFreshWitness -Exe $fxD.Exe -BuiltAtUtc ([datetime]::UtcNow)
Reset-FreshCache
Assert "D5 a witness written by a successful build clears the drift" `
    ((Test-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root).Fresh)
Assert "D6 the witness lives beside the exe, out of the repo's sight" `
    ((Get-GhozttyFreshWitnessPath -Exe $fxD.Exe) -like '*zig-out\bin\.build-fresh-witness.json')

# A real rebuild retires the witness: it is tied to the exe mtime it was
# written against, so it can never vouch for bytes it did not see.
Set-Age $fxD.Exe 90
Set-Age (Join-Path $fxD.Root 'src\main.zig') 1
Reset-FreshCache
Assert "D7 the witness stops applying once the exe itself moves" `
    (-not (Test-GhozttyFreshBuild -Exe $fxD.Exe -Repo $fxD.Root).Fresh)

# ============================================================================
"== E: the gate is wired into the pre-flight every acceptance script calls"
# ============================================================================
# Assert-GhozttyIsolatedBuild is called by 49 scripts directly and by
# CleanSlate/Isolation for the rest. A stale exe has to be refused THERE, with
# no -Repo and no -Exe of the caller's choosing, or the gate is a library
# nobody calls. So the stub for this section lives under the REAL repo's
# zig-out (gitignored, removed at the end): in scope by path, measured against
# the real src\ high-water mark, and old on purpose.
$fxDir = Join-Path $Repo "zig-out\buildfresh-fixture-$PID"
New-Item -ItemType Directory -Force $fxDir | Out-Null
$fxExe = Join-Path $fxDir 'ghoztty.cmd'
Set-Content -LiteralPath $fxExe -Encoding ascii -Value @(
    '@echo off',
    'echo Ghostty 1.4.0-stub',
    'echo Build Config',
    'echo   - build mode    : .Debug'
)
# "Old on purpose" means older than the real src\ high-water mark, not older
# than a fixed age: with no src edit in the last ten hours, a stub aged 600
# minutes is NEWER than every source and reads as fresh (2026-10-10, after a
# 13-day pause - E1/E2/E3/E5/E6/E7 went red on a tree nobody had touched).
function Set-StaleAgainstSrc($path) {
    Reset-FreshCache
    $hw = Get-GhozttySourceHighWater -Repo $Repo
    [System.IO.File]::SetLastWriteTimeUtc($path, $hw.Time.AddMinutes(-10))
}
Set-StaleAgainstSrc $fxExe
Reset-FreshCache

$msgWire = Get-Throw { Assert-GhozttyIsolatedBuild -Exe $fxExe }
Assert "E1 a stale exe under the repo's zig-out is refused by the ordinary pre-flight" `
    ($null -ne $msgWire)
Assert "E2 and it is the freshness gate that speaks, not the build-mode one" `
    ($msgWire -match 'Assert-GhozttyFreshBuild')
# T3292 turn: named by the high-water file itself, not by `\src\`. The newest
# input is not always under src\ - a release-notes JSON committed after the
# last src edit is the high-water mark too (2026-12-14, 1.58.8.json), and the
# old `\src\` match went red on a tree whose gate was working perfectly.
$hwE3 = Get-GhozttySourceHighWater -Repo $Repo
$hwE3Leaf = if ($hwE3 -and $hwE3.Path) { Split-Path $hwE3.Path -Leaf } else { '<no high-water>' }
Assert "E3 naming the source that outran it" `
    ($null -ne $msgWire -and $msgWire.Contains($hwE3Leaf))

Set-Age $fxExe 0
Reset-FreshCache
Assert "E4 the same exe, freshly built, passes the pre-flight" `
    ($null -eq (Get-Throw { Assert-GhozttyIsolatedBuild -Exe $fxExe }))

# And the consequence that matters: a harness that would STAMP its guard dies
# before it gets there. Played end to end in a child process - a synthetic
# harness with the same shape as the real ones (pre-flight, then work, then
# stamp) pointed at the stale stub.
Set-StaleAgainstSrc $fxExe
$marker = Join-Path $tmp 'stamped.txt'
$fakeHarness = Join-Path $tmp 'fake-harness.ps1'
Set-Content -LiteralPath $fakeHarness -Encoding ascii -Value @(
    'param([string]$Exe, [string]$Marker, [string]$Lib)',
    '$ErrorActionPreference = ''Stop''',
    '. (Join-Path $Lib ''BuildMode.ps1'')',
    'Assert-GhozttyIsolatedBuild -Exe $Exe | Out-Null',
    '"ALL PASS"',
    'Set-Content -LiteralPath $Marker -Value ''stamped'' -Encoding ascii',
    'exit 0'
)
$harnessOut = (& powershell -NoProfile -ExecutionPolicy Bypass -File $fakeHarness `
        -Exe $fxExe -Marker $marker -Lib (Join-Path $Repo 'test\win32\lib') 2>&1 |
    ForEach-Object { $_.ToString() } | Out-String)
$harnessExit = $LASTEXITCODE
Assert "E5 a harness run against a stale exe exits non-zero" ($harnessExit -ne 0)
Assert "E6 and never reaches its stamp" (-not (Test-Path -LiteralPath $marker))
Assert "E7 and never printed a verdict either" ($harnessOut -notmatch 'ALL PASS')

Remove-Item -Recurse -Force $fxDir -ErrorAction SilentlyContinue

$modeSrc = Get-Content -LiteralPath (Join-Path $Repo 'test\win32\lib\BuildMode.ps1') -Raw
Assert "E8 BuildMode dot-sources the freshness half" ($modeSrc -match 'BuildFresh\.ps1')
Assert "E9 and calls it on the mode-check pass path" `
    ($modeSrc -match '(?s)Test-GhozttyIsolatedBuildMode -Mode \$mode.*?Assert-GhozttyFreshBuild -Exe \$Exe')

# ============================================================================
"== F: positive control - the real build under test is unaffected"
# ============================================================================
if (Test-Path $Exe) {
    Reset-FreshCache
    $real = Test-GhozttyFreshBuild -Exe $Exe -Repo $Repo
    Assert "F1 the real zig-out exe is in scope" ($real.InScope)
    if ($real.Fresh) {
        $cond = ($null -eq (Get-Throw { Assert-GhozttyIsolatedBuild -Exe $Exe }))
        if ($NegativeControl) {
            $script:negReached = $true
            $cond = -not $cond
        }
        Assert "F2 it is fresh, so the ordinary pre-flight passes as before" $cond
    } else {
        # Not a failure: it is this gate speaking correctly about a tree that
        # has moved since the last build. Say so, and do not stamp.
        "  SKIP F2: zig-out is stale ($($real.DriftSeconds)s behind $($real.HighWaterPath)) - rebuild and re-run"
        $script:skipped++
    }
} else {
    "  SKIP F: $Exe not built"
    $script:skipped++
}

# ============================================================================
"== G: the rule is written down where the build-mode one is"
# ============================================================================
$testingDoc = Get-Content -LiteralPath (Join-Path $Repo 'docs\claude\testing.md') -Raw
Assert "G1 docs/claude/testing.md states the freshness rule" ($testingDoc -match 'BuildFresh\.ps1')
Assert "G2 and names the failure it prevents" ($testingDoc -match 'stale')
Assert "G3 and points at this script" ($testingDoc -match 'build-fresh-guard\.ps1')

# ============================================================================
"== H: build-graph sources are covered by a build having RUN (T1564)"
# ============================================================================
# build.zig and most of src\build\ are read by the build runner, not compiled
# into the exe, so an edit there relinks nothing and the exe's mtime can never
# pass it. A build runner zig compiled AFTER the edit is the proof instead.
$fxH = New-FixtureRepo 'h'
New-Item -ItemType Directory -Force (Join-Path $fxH.Root 'src\build') | Out-Null
$hUnlock = Join-Path $fxH.Root 'src\build\InstallUnlock.zig'
$hConfig = Join-Path $fxH.Root 'src\build\Config.zig'
Set-Content -LiteralPath $hUnlock -Value 'const u = 1;' -Encoding ascii
Set-Content -LiteralPath $hConfig -Value 'const k = 1;' -Encoding ascii
$hRunnerDir = Join-Path $fxH.Root '.zig-cache\o\0123456789abcdef'
New-Item -ItemType Directory -Force $hRunnerDir | Out-Null
$hRunner = Join-Path $hRunnerDir 'build.exe'
Set-Content -LiteralPath $hRunner -Value 'runner' -Encoding ascii
foreach ($f in @($hUnlock, $hConfig, $hRunner)) { Set-Age $f 240 }
$hBuildZig = Join-Path $fxH.Root 'build.zig'
Set-Age $fxH.Exe 60

Assert "H1 build.zig and src\build\ are build-graph sources" `
    ((Test-GhozttyBuildGraphSource -Relative 'build.zig') -and (Test-GhozttyBuildGraphSource -Relative 'src\build\InstallUnlock.zig'))
Assert "H2 but build.zig.zon, src\build\Config.zig and ordinary src\ are not" `
    (-not (Test-GhozttyBuildGraphSource -Relative 'build.zig.zon') -and
     -not (Test-GhozttyBuildGraphSource -Relative 'src\build\Config.zig') -and
     -not (Test-GhozttyBuildGraphSource -Relative 'src\main.zig'))

# build.zig edited after the exe, and no build has run since: still stale.
Set-Age $hBuildZig 10
Reset-FreshCache
$h3 = Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root
Assert "H3 a build.zig edit with no build since reads as stale" (-not $h3.Fresh)
Assert "H4 naming build.zig as the file that outran it" ($h3.HighWaterPath -like '*build.zig')

# A zig build ran after the edit and relinked nothing: the runner is newer.
Set-Age $hRunner 5
Reset-FreshCache
$h5 = Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root
Assert "H5 a build runner compiled after the edit clears it without the opt-in" ($h5.Fresh)
Assert "H6 and says the runner, not the exe, covered it" ($h5.CoveredBy -eq 'build-runner')
Assert "H7 the refusal path agrees: no throw" `
    ($null -eq (Get-Throw { Assert-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root }))

# The T722 case: an edit to a build-graph-only file under src\build\.
Set-Age $hUnlock 3
Reset-FreshCache
Assert "H8 an InstallUnlock.zig edit newer than the runner is stale" `
    (-not (Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root).Fresh)
Set-Age $hRunner 1
Reset-FreshCache
Assert "H9 and the next build's runner clears it" `
    ((Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root).Fresh)

# A src\build\ file the exe itself imports stays on the exe's mark.
Set-Age $hConfig 2
Set-Age $hRunner 0
Reset-FreshCache
$h10 = Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root
Assert "H10 a Config.zig edit is NOT cleared by the runner - the exe compiles it" (-not $h10.Fresh)
Assert "H11 and names Config.zig" ($h10.HighWaterPath -like '*Config.zig')

# Code drift outranks a covered graph mark.
Set-Age $hConfig 240
Set-Age (Join-Path $fxH.Root 'src\main.zig') 2
Reset-FreshCache
$h12 = Test-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root
Assert "H12 an ordinary source edit is still stale with the graph covered" `
    ((-not $h12.Fresh) -and ($h12.HighWaterPath -like '*main.zig'))
Set-Age (Join-Path $fxH.Root 'src\main.zig') 240
Set-Age $hRunner 240
Set-Age $hBuildZig 2
Reset-FreshCache
$hMsg = Get-Throw { Assert-GhozttyFreshBuild -Exe $fxH.Exe -Repo $fxH.Root }
Assert "H13 the refusal says a plain build clears a build-graph source" `
    (($null -ne $hMsg) -and ($hMsg -match 'build runner'))

# ============================================================================
"== I: a live run names the exe it films, and a baked commit behind HEAD is not 'stale' (T4329)"
# ============================================================================
# 2026-12-13: a night-window film was discarded because +version read
# +9a54fc6d85 two commits behind HEAD - but the exe had been built from the
# uncommitted tree those commits recorded, and its own log showed the new code.
$fxI = New-FixtureRepo 'i'
$iExe = Join-Path $fxI.Root 'zig-out\bin\ghoztty-i.cmd'
Set-Content -LiteralPath $iExe -Encoding ascii -Value @(
    '@echo off',
    'echo Ghostty 1.4.0-users-x-+9a54fc6d85',
    'echo Version (this binary)',
    'echo   - version: 1.4.0-users-x-+9a54fc6d85',
    'echo   - commit: 9a54fc6d85 (this binary)',
    'echo Build Config',
    'echo   - build mode    : .Debug'
)
Set-Age (Join-Path $fxI.Root 'src\main.zig') 120
Set-Age $iExe 30
Reset-FreshCache
Assert "I1 the baked commit is read off +version" ((Get-GhozttyBakedCommit -Exe $iExe) -eq '9a54fc6d85')

$iState = Test-GhozttyFreshBuild -Exe $iExe -Repo $fxI.Root
$iFresh = Format-GhozttyExeProvenance -Exe $iExe -Baked '9a54fc6d85' -Head '94d7e0508e' `
    -ExeTime $iState.ExeTime -HighWater $iState.HighWater -HighWaterPath $iState.HighWaterPath -Fresh $true -Repo $fxI.Root
$iCond = ($iFresh -cmatch 'FRESH') -and ($iFresh -cnotmatch 'STALE') -and ($iFresh -match 'not a stale exe')
if ($NegativeControl) { $script:negReached = $true; $iCond = -not $iCond }
Assert "I2 fresh bytes behind HEAD read FRESH, and say why the hash trails" $iCond
Assert "I3 the line names both commits and the newest source, repo-relative" `
    (($iFresh -match '\+9a54fc6d85') -and ($iFresh -match 'HEAD \+94d7e0508e') -and ($iFresh -match 'newest source src\\main\.zig'))
$iSame = Format-GhozttyExeProvenance -Exe $iExe -Baked '9a54fc6d85' -Head '9a54fc6d85' `
    -ExeTime $iState.ExeTime -HighWater $iState.HighWater -HighWaterPath $iState.HighWaterPath -Fresh $true
Assert "I4 a build of HEAD itself carries no explanation" (($iSame -cmatch 'FRESH') -and ($iSame -notmatch 'not a stale exe'))
$iStale = Format-GhozttyExeProvenance -Exe $iExe -Baked '9a54fc6d85' -Head '9a54fc6d85' `
    -ExeTime $iState.ExeTime -HighWater ([datetime]::UtcNow) -HighWaterPath 'src\x.zig' -Fresh $false
Assert "I5 a stale exe says STALE even when its hash IS HEAD" (($iStale -cmatch 'STALE') -and ($iStale -cnotmatch 'FRESH'))

$iLine = Write-GhozttyExeProvenance -Exe $iExe -Repo $fxI.Root 6>$null
Assert "I6 the writer measures the tree it is given" (($iLine -match 'baked \+9a54fc6d85') -and ($iLine -cmatch 'FRESH'))

$modeSrcI = Get-Content -LiteralPath (Join-Path $Repo 'test\win32\lib\BuildMode.ps1') -Raw
Assert "I7 Assert-GhozttyIsolatedBuild prints it on -Announce, after the freshness gate" `
    ($modeSrcI -match '(?s)Assert-GhozttyFreshBuild -Exe \$Exe\s*\r?\n\s*if \(\$Announce\) \{ \[void\]\(Write-GhozttyExeProvenance -Exe \$Exe\) \}')
$iMissing = @()
foreach ($s in @('divider-flicker', 'divider-ghost', 'frame-lab', 'translucent-window', 'background-blur')) {
    $src = Get-Content -LiteralPath (Join-Path $Repo "test\win32\$s.ps1") -Raw
    if ($src -notmatch 'Assert-GhozttyIsolatedBuild -Exe \$\w+ -Announce') { $iMissing += $s }
}
Assert "I8 every live script that films the app announces its exe (missing: $($iMissing -join ', '))" ($iMissing.Count -eq 0)

# ============================================================================
"== J: release notes are embedded in the exe, so they hold the code mark (T3268)"
# ============================================================================
# src\build\GhosttyReleaseNotes.zig @embedFile's every release-notes JSON. On
# 2026-11-19 a notes commit landed after the build, the runner said BUILD
# FRESH, and agent-upgrade J5a failed on an exe with no notes for the version.
$fxJ = New-FixtureRepo 'j'
foreach ($d in @('release-notes\client', 'release-notes\agent', 'release-notes\windows\client')) {
    New-Item -ItemType Directory -Force (Join-Path $fxJ.Root $d) | Out-Null
}
$jAgent = Join-Path $fxJ.Root 'release-notes\agent\1.55.10.json'
$jWin = Join-Path $fxJ.Root 'release-notes\windows\client\1.55.11.json'
$jReadme = Join-Path $fxJ.Root 'release-notes\README.md'
Set-Content -LiteralPath $jAgent -Value '{}' -Encoding ascii
Set-Content -LiteralPath $jWin -Value '{}' -Encoding ascii
Set-Content -LiteralPath $jReadme -Value '# docs' -Encoding ascii
foreach ($f in @($jAgent, $jWin, $jReadme)) { Set-Age $f 240 }
Set-Age (Join-Path $fxJ.Root 'src\main.zig') 120
Set-Age $fxJ.Exe 60
Reset-FreshCache
Assert "J1 notes older than the exe leave it fresh" `
    ((Test-GhozttyFreshBuild -Exe $fxJ.Exe -Repo $fxJ.Root).Fresh)

Set-Age $jAgent 5
Reset-FreshCache
$jStale = Test-GhozttyFreshBuild -Exe $fxJ.Exe -Repo $fxJ.Root
$jCond = (-not $jStale.Fresh)
if ($NegativeControl) { $script:negReached = $true; $jCond = -not $jCond }
Assert "J2 a release-notes JSON landed after the build reads as stale" $jCond
Assert "J3 naming the notes file that holds the mark" ($jStale.HighWaterPath -like '*1.55.10.json')

Set-Age $jAgent 240
Set-Age $jWin 5
Reset-FreshCache
Assert "J4 the Windows notes overlay counts too (T3171's tree)" `
    ((Get-GhozttySourceHighWater -Repo $fxJ.Root).Path -like '*windows\client\1.55.11.json')

Set-Age $jWin 240
Set-Age $jReadme 1
Reset-FreshCache
Assert "J5 the notes README is docs, not embedded, and does not raise the mark" `
    ((Test-GhozttyFreshBuild -Exe $fxJ.Exe -Repo $fxJ.Root).Fresh)

""
if ($NegativeControl -and -not $script:negReached) {
    Assert "NEGATIVE CONTROL never reached its inverted assertion" $false
}

# --- stamp (T783) -----------------------------------------------------------
# A clean green run records the covered files, so guard-due can answer "has
# anyone run this against the code as it stands?". A run with a SKIPPED section
# left the positive control unmeasured and does not stamp; neither does a
# -NegativeControl run, which inverted an assertion on purpose.
Complete-TestBody  # T1039: before the stamp, a child process that reads this run's state
if ($script:failures -eq 0 -and $script:skipped -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass `
        -File (Join-Path $PSScriptRoot '..\..\scripts\guard-due.ps1') `
        update -Guard build-fresh 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
Write-TestVerdict -Pass $script:passes -Fail $script:failures -Skipped $script:skipped
