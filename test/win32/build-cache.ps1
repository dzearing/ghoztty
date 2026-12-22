<#
.SYNOPSIS
    build-cache acceptance (T1054): the build cache is cleared on a cadence the
    loop owns, and a near-full drive is named as a near-full drive.

.DESCRIPTION
    On 2026-08-21 D: hit exactly 0 bytes free - 31,359 entries and 1,235 GB in
    `.zig-cache\o`, which nothing had ever evicted - and every floor lane then
    died in five seconds with a bare `error: Unexpected` from zig. That message
    reads as red code, so the failure mode is not "the box is full", it is "a
    turn spends its context debugging a compiler error that is really a disk".

    Sections:

      A. The cheap state question (`Get-BuildCacheState`) against FIXTURE cache
         directories: under the limits it says ok, over the entry ceiling it
         says over and names `entries`, and the free-space trigger wins over the
         entry one when both apply.
      B. The clear is WHOLE. Pruning `o\` alone leaves Zig's manifests in `h\`
         naming outputs that no longer exist, which is how the first attempt at
         this broke the next lane with `failed to spawn build runner ...
         FileNotFound`. So: every subdirectory goes, not just `o`.
      C. `build-cache.ps1` on the wire, over fixtures - `sweep` clears an
         over-limit cache, `sweep` leaves an under-limit one ALONE (the half
         that stops this from being a daily cold rebuild), `clear` refuses
         without -Force, and every action exits 0 because this runs inside the
         claim.
      D. `floor-lane.ps1`'s disk pre-flight: with the floor set above the real
         free space it fails with the disk message and NEVER launches zig; with
         the floor at its default it does not fire on a healthy box.
      E. The claim reports it, and the cost is bounded: `go-loop-exec.ps1` calls
         the sweeper, and a state check over a large fixture cache stays well
         inside a second.
      F. The OTHER drive (T1431). Zig's C/C++ compile steps scratch in %TEMP%,
         which on this box is C: while everything the cache sweeper measures is
         on D: - so on 2026-09-07 a claim printed a terabyte free while C: held
         0.1 GB and every lane died with the same bare `error: Unexpected`.
         Two halves: the build shells scratch on the REPO's drive so a full C:
         cannot stop a build at all, and the drive %TEMP% is really on is
         measured and named so the box state is visible before a turn spends its
         context on a fake compile error.
      G. Torn generated sources (T999). Both torn-cache incidents followed a
         hard reboot and left an options.zig under `c\<hash>\` empty, full of
         NULs or cut short. The scan names exactly those shapes, skips a file
         young enough to be mid-write, `check` reports without deleting,
         `sweep` (the claim) deletes only the torn entries, and the live repo
         cache reads clean so the rule costs a healthy box nothing.
      H. A clear is DEFERRED while a build is using the cache (T1061): the
         other Claude window, or the other loop lane, may be mid-build, and a
         whole clear under it fails that build on a vanished generated file.
         A fixture standing in for a cache-resident test binary and one
         standing in for a compiler each defer `sweep` (exit 0, named pid,
         cache intact); `-IgnoreBusy` and `clear -Force` go ahead, the latter
         with a warning; with the build gone, the next sweep clears.
      I. Stale scratch dirs (T1062). Live outputs (`.dumps`, `zig-out-release*`)
         and zig's own `p\`/`b\` are not leftovers; `sweep` (the claim) names a
         leftover only while it is new and then stops repeating it; `check`
         and `scratch` still list every one, and nothing deletes.
      J. Hung compilers and idle lanes (T4519). A compiler-named process with
         no child and almost no CPU over -HungMinutes is HUNG: never a reason
         to defer (one held every clear for nine hours while D: fell to 6 GB),
         and STOPPED before the clear (T4547; a 35-hour one held the cache
         until a turn stopped it by hand), named with its start time and
         parent; `-KeepHung` only names it, and a pid whose start time no
         longer matches is never killed. With a child it is a build and still
         defers. And lane a's sweep clears the tree caches of every OTHER lane
         that is stopped or stale (not live, not draining), over
         -IdleLaneMinGB, unless something names that tree on its command line;
         `check` only measures, and the `lane caches:` line names each lane.

    Launches no GUI and touches no real cache: every section works on throwaway
    directories under $TEMP. Section D runs the real `floor-lane.ps1` but only
    on the path that refuses before launching anything.

.NOTES
    # persistence: launches no GUI and no app - this exercises scripts.
#>
[CmdletBinding()]
param(
    # Invert one assertion, to prove a green run here is evidence rather than a
    # script that asserts nothing (T221's shape).
    [switch]$NegativeControl
)

$ErrorActionPreference = 'Continue'
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

. (Join-Path $PSScriptRoot 'lib\TestScore.ps1')
. (Join-Path $repo 'scripts\lib\BuildCache.ps1')

$script:pass = 0
$script:skipped = 0
$script:fail = 0
$script:negReached = $false

function Assert([string]$name, [bool]$cond) {
    if ($cond) { Write-Host "  PASS $name"; $script:pass++ }
    else { Write-Host "  FAIL $name" -ForegroundColor Red; $script:fail++ }
}
function AssertEq([string]$name, $expected, $actual) {
    if ($expected -eq $actual) { Write-Host "  PASS $name"; $script:pass++ }
    else {
        Write-Host "  FAIL $name (expected '$expected', got '$actual')" -ForegroundColor Red
        $script:fail++
    }
}

$tmp = Join-Path $env:TEMP "ghoztty-buildcache-$PID"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force $tmp | Out-Null

# A throwaway cache shaped like a real one: `o\<hash>` output entries plus the
# `h\` manifests and `c\` generated sources that make a partial prune dangerous.
function New-FixtureCache([string]$name, [int]$entries) {
    $root = Join-Path $tmp $name
    foreach ($d in @('o', 'h', 'c', 'tmp')) { New-Item -ItemType Directory -Force (Join-Path $root $d) | Out-Null }
    for ($i = 0; $i -lt $entries; $i++) {
        $e = Join-Path $root ("o\{0:x16}" -f $i)
        New-Item -ItemType Directory -Force $e | Out-Null
        Set-Content -LiteralPath (Join-Path $e 'artifact.bin') -Value "entry $i" -Encoding ascii
    }
    Set-Content -LiteralPath (Join-Path $root 'h\manifest.txt') -Value 'points at o\ entries' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $root 'c\options.zig') -Value 'const a = 1;' -Encoding ascii
    return $root
}

try {

# ===========================================================================
Write-Host ''
Write-Host '== A: the cheap state question'
# ===========================================================================

$small = New-FixtureCache 'cache-small' 5
$big = New-FixtureCache 'cache-big' 40

$okState = Get-BuildCacheState -CacheDirs @($small) -MinFreeGB 0 -MaxEntries 1000
AssertEq 'A1 an under-limit cache is not over' $false ([bool]$okState.Over)
AssertEq 'A2 and it counted the entries it has' 5 $okState.Entries
Assert 'A3 and its summary says ok' ($okState.Summary -match '^build cache ok:')

$overState = Get-BuildCacheState -CacheDirs @($big) -MinFreeGB 0 -MaxEntries 40
AssertEq 'A4 an at-ceiling cache is over' $true ([bool]$overState.Over)
AssertEq 'A5 and names the entry ceiling as the reason' 'entries' $overState.Reason

# The free-space trigger is the one that matters on the day it matters, so it
# must WIN when both apply: the message a full drive produces has to say
# free-space, not entries.
$bothState = Get-BuildCacheState -CacheDirs @($big) -MinFreeGB 999999 -MaxEntries 40
AssertEq 'A6 free space wins over the entry ceiling when both trip' 'free-space' $bothState.Reason
Assert 'A7 and the summary names the free-space floor' ($bothState.Summary -match 'floor 999999 GB')

# The warning band: not over, but close enough that the next few days of
# building will get there. It has to be distinguishable from ok.
$warnState = Get-BuildCacheState -CacheDirs @($small) -MinFreeGB 1 -MaxEntries 1000 -WarnFreeGB 999999
AssertEq 'A8 the warning band is not "over"' $false ([bool]$warnState.Over)
AssertEq 'A9 but it is flagged as a warning' $true ([bool]$warnState.Warn)
Assert 'A10 and says so in words' ($warnState.Summary -match 'getting large')

# The whole point of the design: no full walk. A state check over the biggest
# fixture here must not stat its way through the tree.
$multi = Get-BuildCacheState -CacheDirs @($small, $big) -MinFreeGB 0 -MaxEntries 1000
AssertEq 'A11 several caches report the largest entry count' 40 $multi.Entries
AssertEq 'A12 and one record per cache' 2 @($multi.Caches).Count

# A cache directory that does not exist is a normal state (a fresh clone, or
# the turn right after a clear) and must not throw or read as enormous.
$absent = Get-BuildCacheState -CacheDirs @((Join-Path $tmp 'no-such-cache')) -MinFreeGB 0 -MaxEntries 1000
AssertEq 'A13 an absent cache counts zero entries and is not over' $false ([bool]$absent.Over)

# ===========================================================================
Write-Host ''
Write-Host '== B: the clear is whole, not an age prune of o\'
# ===========================================================================

$whole = New-FixtureCache 'cache-whole' 6
$cleared = Clear-BuildCache -CacheDir $whole
AssertEq 'B1 the clear reports the directory removed' $true ([bool]$cleared.Removed)
Assert 'B2 and the cache directory is gone' (-not (Test-Path -LiteralPath $whole))
# The specific failure this prevents: `h\` surviving a prune of `o\` makes zig
# resolve a manifest hit to an output that no longer exists, and the next build
# dies with `failed to spawn build runner ... FileNotFound`.
Assert 'B3 the manifest directory went with it (no dangling h\ entries)' `
    (-not (Test-Path -LiteralPath (Join-Path $whole 'h')))
Assert 'B4 and so did the generated-source directory' `
    (-not (Test-Path -LiteralPath (Join-Path $whole 'c')))

$missing = Clear-BuildCache -CacheDir (Join-Path $tmp 'never-existed')
AssertEq 'B5 clearing an absent cache is not an error' 'absent' $missing.Error

# ===========================================================================
Write-Host ''
Write-Host '== C: build-cache.ps1 on the wire'
# ===========================================================================

$cacheScript = Join-Path $repo 'scripts\build-cache.ps1'
Assert 'C1 the sweeper exists' (Test-Path -LiteralPath $cacheScript)

function Invoke-Sweeper([string[]]$sweeperArgs) {
    # Stringify PER RECORD, never format the merged stream (T883): a merged
    # native stream handed to Out-String arrives as ErrorRecord blocks whose
    # wrapping tracks the console width, so an assertion over its text would
    # pass or fail by terminal size.
    $out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $cacheScript @sweeperArgs 2>&1 |
        ForEach-Object { $_.ToString() }) -join "`n"

    return [pscustomobject]@{ Out = $out; Code = $LASTEXITCODE }
}

# The half that clears.
$sweepOver = New-FixtureCache 'sweep-over' 12
# -ZigName: a real lane building in another window must not turn this into a
# deferral (section H owns that behavior).
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $sweepOver, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'no-such-compiler.exe')
AssertEq 'C2 sweep over the limit exits 0 (a claim must never fail over housekeeping)' 0 $r.Code
Assert 'C3 and says it cleared, with the reason' ($r.Out -match 'BUILD CACHE CLEARED over limit \(entries\)')
Assert 'C4 and the cache is actually gone' (-not (Test-Path -LiteralPath $sweepOver))

# The half that does NOT clear - without this the loop would pay a cold
# rebuild every single turn, which is a worse bug than the one being fixed.
$sweepUnder = New-FixtureCache 'sweep-under' 3
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $sweepUnder, '-MinFreeGB', '0', '-MaxEntries', '1000')
$underKept = (Test-Path -LiteralPath (Join-Path $sweepUnder 'o'))
if ($NegativeControl) { $script:negReached = $true; $underKept = -not $underKept }
Assert 'C5 sweep under the limit leaves the cache alone' $underKept
Assert 'C6 and reports it as ok rather than silently' ($r.Out -match 'build cache ok:')
AssertEq 'C7 and exits 0' 0 $r.Code

# `check` never deletes, whatever the numbers say.
$checkOver = New-FixtureCache 'check-over' 8
$r = Invoke-Sweeper @('check', '-Repo', $tmp, '-CacheDir', $checkOver, '-MinFreeGB', '0', '-MaxEntries', '8')
Assert 'C8 check reports over-limit' ($r.Out -match 'build cache over limit')
Assert 'C9 but deletes nothing' (Test-Path -LiteralPath (Join-Path $checkOver 'o'))

# `clear` is the manual hatch and it costs a cold rebuild, so it asks.
$manual = New-FixtureCache 'clear-manual' 2
$r = Invoke-Sweeper @('clear', '-Repo', $tmp, '-CacheDir', $manual, '-MinFreeGB', '0', '-MaxEntries', '1000')
Assert 'C10 clear without -Force refuses' ($r.Out -match 'refusing to clear without -Force')
Assert 'C11 and leaves the cache in place' (Test-Path -LiteralPath (Join-Path $manual 'o'))
$r = Invoke-Sweeper @('clear', '-Force', '-Repo', $tmp, '-CacheDir', $manual, '-MinFreeGB', '0', '-MaxEntries', '1000')
Assert 'C12 clear -Force clears on request' (-not (Test-Path -LiteralPath $manual))
Assert 'C13 and says it was on request' ($r.Out -match 'CLEARED on request')

# Stale scratch dirs are REPORTED and never deleted - they sit outside a cache,
# so "entirely regenerable" is an assumption rather than a fact.
$scratchRepo = Join-Path $tmp 'scratch-repo'
New-Item -ItemType Directory -Force (Join-Path $scratchRepo 'zig-out-t999') | Out-Null
New-Item -ItemType Directory -Force (Join-Path $scratchRepo 'zig-out') | Out-Null
$r = Invoke-Sweeper @('check', '-Repo', $scratchRepo, '-CacheDir', (Join-Path $scratchRepo '.zig-cache'), '-MinFreeGB', '0', '-MaxEntries', '1000')
Assert 'C14 a stale scratch dir is reported' ($r.Out -match 'stale scratch dirs: 1')
Assert 'C15 and it is left on disk' (Test-Path -LiteralPath (Join-Path $scratchRepo 'zig-out-t999'))
Assert 'C16 while the live zig-out is not reported as stale' ($r.Out -notmatch '\(zig-out,')

# The per-task scratch dirs this project leaves behind (`t508-*`) sit under the
# REPO cache, not the global one, so the report has to look at every cache it
# manages rather than only the one zig owns.
$scratchCache = Join-Path $scratchRepo '.zig-cache'
foreach ($d in @('o', 'h', 't999-scratch')) { New-Item -ItemType Directory -Force (Join-Path $scratchCache $d) | Out-Null }
$r = Invoke-Sweeper @('check', '-Repo', $scratchRepo, '-CacheDir', $scratchCache, '-MinFreeGB', '0', '-MaxEntries', '1000')
Assert 'C17 a scratch dir under a cache is reported too' ($r.Out -match 't999-scratch')
Assert "C18 but zig's own o\ and h\ are not called scratch" ($r.Out -notmatch 'stale scratch dirs: [3-9]')

# ===========================================================================
Write-Host ''
Write-Host '== I: the claim names a scratch dir while it is new, then stops (T1062)'
# ===========================================================================

# Live outputs and zig's own global-cache dirs are not leftovers: before T1062
# the claim named `.dumps`, `zig-out-release`, `p` and `b` every single turn.
$liveRepo = Join-Path $tmp 'live-repo'
foreach ($d in @('.dumps', 'zig-out-release', 'zig-out-release-stale', 'zig-out-t1062')) {
    New-Item -ItemType Directory -Force (Join-Path $liveRepo $d) | Out-Null
}
$liveGlobal = Join-Path $tmp 'live-global'
foreach ($d in @('o', 'h', 'p', 'b', 'z', 'tmp', 'leftover-cache')) {
    New-Item -ItemType Directory -Force (Join-Path $liveGlobal $d) | Out-Null
}
$found = @(Get-StaleScratchDir -Repo $liveRepo -CacheDirs @($liveGlobal))
$foundNames = @($found | ForEach-Object { $_.Name }) -join ','
AssertEq 'I1 only the real leftovers are scratch (no .dumps/zig-out-release*/p/b)' 'zig-out-t1062,leftover-cache' $foundNames

# The stamp: first seen now -> new; first seen 25h ago -> quiet.
$statePath = Join-Path $tmp 'seen\scratch-dirs-seen.json'
$now = Get-Date
$first = @(Update-ScratchDirSeen -Dirs $found -StatePath $statePath -Now $now)
AssertEq 'I2 a dir seen for the first time is new' 2 @($first | Where-Object { $_.New }).Count
Assert 'I3 and the stamp file was written' (Test-Path -LiteralPath $statePath)
$later = @(Update-ScratchDirSeen -Dirs $found -StatePath $statePath -Now $now.AddHours(25))
$laterNew = @($later | Where-Object { $_.New }).Count
if ($NegativeControl) { $script:negReached = $true; $laterNew = 2 - $laterNew }
AssertEq 'I4 a day later the same dirs are no longer new' 0 $laterNew
AssertEq 'I5 and the first-seen date did not move' $now.ToString('o') $later[0].FirstSeen.ToString('o')
# A dir that went away and came back is new again.
$onlyOne = @($found | Select-Object -First 1)
$null = Update-ScratchDirSeen -Dirs $onlyOne -StatePath $statePath -Now $now.AddHours(26)
$back = @(Update-ScratchDirSeen -Dirs $found -StatePath $statePath -Now $now.AddHours(27))
AssertEq 'I6 a dir that vanished and returned is new again' 1 @($back | Where-Object { $_.New }).Count
# A torn stamp file never fails the claim; it re-announces instead.
Set-Content -LiteralPath $statePath -Value '{ not json' -Encoding ascii
$torn2 = @(Update-ScratchDirSeen -Dirs $found -StatePath $statePath -Now $now)
AssertEq 'I7 a torn stamp file reads as "all new", not as an error' 2 @($torn2 | Where-Object { $_.New }).Count
# A box with no leftovers hands it an empty list, which arrives as $null.
$noneErr = $null
try { $none = @(Update-ScratchDirSeen -Dirs @(Get-StaleScratchDir -Repo (Join-Path $tmp 'no-such-repo')) -StatePath $statePath -Now $now) } catch { $noneErr = $_ }
Assert 'I7b no leftovers at all is an empty answer, not a refused parameter' (($null -eq $noneErr) -and $none.Count -eq 0)

# On the wire: the first sweep names it, a sweep with a back-dated stamp does
# not, and `check` still names it either way.
$wireRepo = Join-Path $tmp 'wire-repo'
New-Item -ItemType Directory -Force (Join-Path $wireRepo 'zig-out-t1062') | Out-Null
$wireCache = Join-Path $wireRepo '.zig-cache'
$wireArgs = @('-Repo', $wireRepo, '-CacheDir', $wireCache, '-MinFreeGB', '0', '-MaxEntries', '1000')
$r = Invoke-Sweeper (@('sweep') + $wireArgs)
Assert 'I8 the first sweep names the new leftover' ($r.Out -match 'new scratch dirs: 1 \(zig-out-t1062\)')
$wireState = Join-Path $wireRepo 'temp\scratch-dirs-seen.json'
$old = [ordered]@{ (Join-Path $wireRepo 'zig-out-t1062') = (Get-Date).AddDays(-3).ToString('o') }
[IO.File]::WriteAllText($wireState, ($old | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
$r = Invoke-Sweeper (@('sweep') + $wireArgs)
Assert 'I9 a sweep after the new window is quiet about it' ($r.Out -notmatch 'scratch dirs')
AssertEq 'I10 and exits 0' 0 $r.Code
$r = Invoke-Sweeper (@('check') + $wireArgs)
Assert 'I11 check still names every leftover' ($r.Out -match 'stale scratch dirs: 1 \(zig-out-t1062\)')
Assert 'I12 the leftover is still on disk (nothing deletes)' (Test-Path -LiteralPath (Join-Path $wireRepo 'zig-out-t1062'))

# `scratch` lists it with a size, and outside a git repo says it cannot tell
# what references it rather than calling it a delete candidate.
$r = Invoke-Sweeper (@('scratch') + $wireArgs)
Assert 'I13 scratch lists the leftover with its size' ($r.Out -match 'zig-out-t1062\s+\d+ MB')
Assert 'I14 and outside git it does not offer a delete' (($r.Out -match 'references unknown') -and ($r.Out -notmatch 'Remove-Item'))
# In the real repo the reference check answers: build-cache.ps1 names
# zig-out-release, a made-up name is named by nothing.
$refHit = Get-ScratchDirReference -Repo $repo -Name 'zig-out-release'
Assert 'I15 a dir a script names is reported as referenced' ($refHit.Known -and @($refHit.Files).Count -gt 0)
# Built at run time: a literal here would be named by this very file.
$refMiss = Get-ScratchDirReference -Repo $repo -Name ('zig-out-nosuch' + $PID + 'x' + (Get-Random))
# Known must be true: "named by nothing" and "could not ask" are different
# answers, and the first build of this read them as the same one.
Assert 'I16 a dir nothing names is unreferenced (a candidate), not "unknown"' ($refMiss.Known -and @($refMiss.Files).Count -eq 0)
# ===========================================================================
Write-Host ''
Write-Host '== D: the floor lane says "disk", not "error: Unexpected"'
# ===========================================================================

$floor = Join-Path $repo 'scripts\floor-lane.ps1'
# Where Invoke-Lane actually writes: $env:TEMP\floor-lane-<lane>-<stamp>.log.
# Counting the wrong directory would make D6 below compare 0 with 0 and pass
# whatever the pre-flight did - the exact fail-open shape T1039/T962 closed.
$laneLogGlob = 'floor-lane-*.log'
function Measure-LaneLog { @(Get-ChildItem -LiteralPath $env:TEMP -Filter $laneLogGlob -ErrorAction SilentlyContinue).Count }
# Positive control for the probe itself, so D6 cannot pass by looking in a
# directory where nothing is ever written (0 == 0 forever) - the exact fail-open
# shape T1039/T962 closed. A sentinel named like a lane log must be SEEN.
$sentinel = Join-Path $env:TEMP "floor-lane-probe-$PID.log"
$countNoSentinel = Measure-LaneLog
Set-Content -LiteralPath $sentinel -Value 'probe' -Encoding ascii
$countWithSentinel = Measure-LaneLog
Remove-Item -LiteralPath $sentinel -Force -ErrorAction SilentlyContinue
AssertEq 'D0 the lane-log probe sees a file where lanes actually log' ($countNoSentinel + 1) $countWithSentinel
$laneLogsBefore = Measure-LaneLog

# A floor nothing can satisfy: the pre-flight must fire.
$out = (& powershell -NoProfile -ExecutionPolicy Bypass -File $floor -Lane lib -MinFreeGB 9999999 2>&1 |
    ForEach-Object { $_.ToString() }) -join "`n"
$code = $LASTEXITCODE
Assert 'D1 an impossible free-space floor refuses the run' ($out -match 'FLOOR PREFLIGHT FAIL')
Assert 'D2 and the message names the disk, not the compiler' ($out -match 'DISK: .* has .* GB free')
Assert 'D3 and points at the remedy' ($out -match 'build-cache\.ps1 clear -Force')
Assert 'D4 and says no lane was launched' ($out -match 'no lane was launched')
AssertEq 'D5 and exits FAIL' 1 $code
# The claim in D4 has to be true, not just printed: a refused run must not have
# produced a lane log.
$laneLogsAfter = Measure-LaneLog
AssertEq 'D6 and really launched nothing (no new lane log)' $laneLogsBefore $laneLogsAfter
Assert 'D7 the same drive is reported once, not once per path' `
    (@([regex]::Matches($out, 'DISK: ')).Count -eq 1)

# The default must not fire on a healthy box, or the gate is just a new outage.
$state = Get-BuildCacheState -CacheDirs @((Join-Path $repo '.zig-cache')) -MinFreeGB 0 -MaxEntries 999999
if ($null -eq $state.FreeGB) {
    Write-Host '  SKIP D8: could not read free space on the repo drive'; $script:skipped++
} else {
    Assert 'D8 the repo drive is above the 10 GB default, so ordinary runs are unaffected' ($state.FreeGB -gt 10)
}

# ===========================================================================
Write-Host ''
Write-Host '== E: the loop owns the cadence, and it is cheap'
# ===========================================================================

$exec = Get-Content -LiteralPath (Join-Path $repo 'scripts\go-loop-exec.ps1') -Raw
Assert 'E1 the claim runs the sweeper' ($exec -match "build-cache\.ps1")
Assert 'E2 as a sweep, so being over the limit is what authorizes the clear' ($exec -match "cacheScript sweep")

$lane = Get-Content -LiteralPath $floor -Raw
Assert 'E3 floor-lane derives the global cache from the one shared rule' ($lane -match 'Resolve-ZigGlobalCacheDir')
Assert 'E4 and there is no second copy of that rule left in it' `
    ($lane -notmatch "return \(Join-Path \`$drive '\\\\zig-global-cache'\)")

# Bounded cost: the check on a healthy box must not walk the cache. 40 fixture
# entries in well under a second is a weak bound on its own, so the assertion
# that carries the weight is the REAL repo cache below.
$sw = [Diagnostics.Stopwatch]::StartNew()
$realState = Get-BuildCacheState -CacheDirs @((Join-Path $repo '.zig-cache'), (Resolve-ZigGlobalCacheDir -RepoPath $repo)) `
    -MinFreeGB 0 -MaxEntries 999999
$sw.Stop()
Write-Host "  (state of the real caches: $($realState.Entries) entries, $($realState.FreeGB) GB free, $($sw.ElapsedMilliseconds) ms)"
Assert 'E5 a state check on the real caches costs under a second' ($sw.ElapsedMilliseconds -lt 1000)

# ===========================================================================
Write-Host ''
Write-Host '== F: the drive %TEMP% is on is measured too, and builds do not scratch there'
# ===========================================================================

# The rule, and the fact that there is exactly ONE of it.
$repoDrive = Split-Path -Qualifier $repo
AssertEq 'F1 the build temp dir sits on the repo drive' `
    $repoDrive (Split-Path -Qualifier (Resolve-BuildTempDir -RepoPath $repo))
AssertEq 'F2 and an explicit path is left alone' `
    'X:\somewhere' (Resolve-BuildTempDir -RepoPath $repo -Explicit 'X:\somewhere')
$prevEnvTemp = $env:GHOZTTY_BUILD_TEMP
try {
    $env:GHOZTTY_BUILD_TEMP = 'Y:\from-env'
    AssertEq 'F3 and GHOZTTY_BUILD_TEMP overrides, which is what lets a harness drive a fixture' `
        'Y:\from-env' (Resolve-BuildTempDir -RepoPath $repo)
} finally { $env:GHOZTTY_BUILD_TEMP = $prevEnvTemp }

# Push/Pop actually moves TMP and TEMP, creates the directory, and puts back
# exactly what was there - a helper that leaked would relocate the %TEMP% of
# every acceptance script that loads BuildFresh.
$fixtureTemp = Join-Path $tmp 'buildtemp-fixture'
$beforeTmp = $env:TMP
$beforeTemp = $env:TEMP
$token = Push-BuildTempEnv -RepoPath $repo -Explicit $fixtureTemp
AssertEq 'F4 the push points TMP at the build scratch dir' $fixtureTemp $env:TMP
AssertEq 'F5 and TEMP with it - zig reads both' $fixtureTemp $env:TEMP
Assert 'F6 and creates it, so the first build does not fail on a missing directory' `
    (Test-Path -LiteralPath $fixtureTemp)
Pop-BuildTempEnv -Previous $token
AssertEq 'F7 the pop restores TMP' $beforeTmp $env:TMP
AssertEq 'F8 and TEMP' $beforeTemp $env:TEMP
$env:TMP = 'Z:\scratch'
Pop-BuildTempEnv -Previous $null
AssertEq 'F9 a null token is a no-op, so a finally can call it unconditionally' 'Z:\scratch' $env:TMP
$env:TMP = $beforeTmp

# The reporting half: a full %TEMP% drive is NAMED, and the summary says
# whether it would actually stop a build.
$low = Get-SystemTempState -RepoPath $repo -LowFreeGB 99999999 -CriticalFreeGB 0
Assert 'F10 an out-of-room %TEMP% drive reads as low' ([bool]$low.Low)
Assert 'F11 and the summary names the drive rather than the compiler' `
    ($low.Summary -match 'system temp low: \w:.*free')
$onRepoDrive = Get-SystemTempState -RepoPath $repo -TempPath $repo -LowFreeGB 99999999 -CriticalFreeGB 0
Assert 'F12 %TEMP% already on the repo drive is not "redirected"' (-not $onRepoDrive.Redirected)
Assert 'F13 and that case says a build WILL fail, because nothing moves it elsewhere' `
    ($onRepoDrive.Summary -match "error: Unexpected")
$healthy = Get-SystemTempState -RepoPath $repo -LowFreeGB 0
Assert 'F14 a healthy box reads ok and still names where builds scratch' `
    ((-not $healthy.Low) -and ($healthy.Summary -match 'system temp ok'))
# T3937: below the critical floor the redirect does not save the build (C: at
# 0.2 GB failed every redirected zig build), so the summary must stop saying it
# does - whichever drive the scratch is on.
$critical = Get-SystemTempState -RepoPath $repo -LowFreeGB 99999999 -CriticalFreeGB 99999999
Assert 'F14b a nearly full system drive reads critical' ([bool]$critical.Critical)
Assert 'F14c and the summary no longer claims the redirect saves the build' `
    (($critical.Summary -match 'SYSTEM DRIVE FULL') -and ($critical.Summary -notmatch 'does not stop a build'))
$notCritical = Get-SystemTempState -RepoPath $repo -LowFreeGB 99999999 -CriticalFreeGB 0
Assert 'F14d negative control: above the floor it is not critical' (-not $notCritical.Critical)

# And the wiring: the sweeper the claim runs asks the question, and the build
# paths take the answer.
$sweeper = Get-Content -LiteralPath (Join-Path $repo 'scripts\build-cache.ps1') -Raw
Assert 'F15 the sweeper the claim runs measures the %TEMP% drive' ($sweeper -match 'Get-SystemTempState')
Assert 'F16 floor-lane resolves the build temp from the shared rule' ($lane -match 'Resolve-BuildTempDir')
Assert 'F17 and sets TMP and TEMP on the build shell it spawns' `
    ($lane -match 'set .*TMP=' -and $lane -match 'set .*TEMP=')
Assert 'F18 and its disk pre-flight covers that directory too' ($lane -match '\$Repo, \$cacheDir, \$buildTemp')
$fresh = Get-Content -LiteralPath (Join-Path $repo 'test\win32\lib\BuildFresh.ps1') -Raw
Assert 'F19 the acceptance rebuild scratches there as well' ($fresh -match 'Push-BuildTempEnv')
Assert 'F20 and restores what it replaced' ($fresh -match 'Pop-BuildTempEnv')
# F21 retired with the on-box release build (T1328): a release is built only by
# CI now, on a runner whose %TEMP% is not this box's C:.
$upgrade = Get-Content -LiteralPath (Join-Path $repo 'scripts\launch-upgrade.ps1') -Raw
Assert 'F22 and the staging build the delivery makes' ($upgrade -match 'Push-BuildTempEnv')
$databreak = Get-Content -LiteralPath (Join-Path $repo 'scripts\crash-databreak.ps1') -Raw
Assert 'F22b and the lane the databreak runner drives through its own .cmd' `
    ($databreak -match 'Resolve-BuildTempDir' -and $databreak -match 'set .*TMP=')

# END TO END, because F16-F22 only read source. The wrapper really is asked for
# a command and the CHILD SHELL really answers with the repo drive - which is
# the only assertion here that would have caught the quoting trap the
# ZIG_GLOBAL_CACHE_DIR line beside it carries a comment about. `/v:on` and
# `!TMP!` on purpose: `%TMP%` would be expanded by the OUTER cmd while it parses
# the line, i.e. before `set` has run, and the arm would read C: and fail for a
# reason that has nothing to do with the code.
$probe = (& powershell -NoProfile -ExecutionPolicy Bypass -File $floor `
        -Command 'cmd /v:on /c echo TMPIS-!TMP! TEMPIS-!TEMP!' 2>&1 |
    ForEach-Object { $_.ToString() }) -join "`n"
$wantTemp = Resolve-BuildTempDir -RepoPath $repo
Assert 'F23 the wrapper announces where the build will scratch' ($probe -match 'build TMP/TEMP=')
Assert 'F24 and the build shell really answers with it for TMP' `
    ($probe -match ('TMPIS-' + [regex]::Escape($wantTemp)))
Assert 'F25 and for TEMP' `
    ($probe -match ('TEMPIS-' + [regex]::Escape($wantTemp)))

# ===========================================================================
Write-Host ''
Write-Host '== G: a torn generated source is found before a build trips on it (T999)'
# ===========================================================================

. (Join-Path $repo 'scripts\lib\CacheHeal.ps1')

# A `c\<hash>\options.zig` in each shape a hard reboot has left on this box,
# plus a whole one, all aged past the in-flight window.
function New-TornFixture([string]$name) {
    $root = Join-Path $tmp $name
    $old = (Get-Date).AddHours(-1)
    $shapes = [ordered]@{
        '00000000000000000000000000000001' = [byte[]]@()                                # empty
        '00000000000000000000000000000002' = [byte[]](@(0) * 2036)                      # T494: 2036 NULs
        '00000000000000000000000000000003' = [Text.Encoding]::ASCII.GetBytes('pub const app_version')  # T973: cut short
        '00000000000000000000000000000004' = [Text.Encoding]::ASCII.GetBytes("pub const x = 1;`n")     # whole
    }
    foreach ($h in $shapes.Keys) {
        $d = Join-Path $root "c\$h"
        New-Item -ItemType Directory -Force $d | Out-Null
        $f = Join-Path $d 'options.zig'
        [IO.File]::WriteAllBytes($f, $shapes[$h])
        (Get-Item -LiteralPath $f).LastWriteTime = $old
    }
    New-Item -ItemType Directory -Force (Join-Path $root 'o') | Out-Null
    return $root
}

$gen = New-TornFixture 'gen-cache'
$found = @(Get-TornGeneratedEntry -CacheDir $gen)
AssertEq 'G1 the scan names exactly the three torn entries' 3 $found.Count
$defects = (@($found | ForEach-Object { $_.Detail }) | Sort-Object) -join ','
AssertEq 'G2 and says which shape each one has' 'empty,no-trailing-newline,nul-bytes' $defects
Assert 'G3 and never names the whole one' (-not ($found | Where-Object { $_.Entry -match '0004$' }))

# The in-flight window: a torn-looking file written seconds ago may be a
# concurrent build mid-write, and deleting under it would break that build.
$fresh = Join-Path $gen 'c\00000000000000000000000000000005'
New-Item -ItemType Directory -Force $fresh | Out-Null
[IO.File]::WriteAllBytes((Join-Path $fresh 'options.zig'), [byte[]]@())
AssertEq 'G4 a file written just now is left alone' 3 @(Get-TornGeneratedEntry -CacheDir $gen).Count
AssertEq 'G5 but is judged once it is past the window' 4 @(Get-TornGeneratedEntry -CacheDir $gen -MinAgeSeconds 0).Count
Remove-Item -Recurse -Force $fresh

# `check` names, never deletes.
$r = Invoke-Sweeper @('check', '-Repo', $tmp, '-CacheDir', $gen, '-MinFreeGB', '0', '-MaxEntries', '1000')
AssertEq 'G6 check exits 0' 0 $r.Code
Assert 'G7 check reports the torn sources' ($r.Out -match 'BUILD CACHE TORN: 3 generated source')
Assert 'G8 and deletes nothing' (Test-Path -LiteralPath (Join-Path $gen 'c\00000000000000000000000000000002'))

# `sweep` - what the claim runs - repairs them, and only them.
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $gen, '-MinFreeGB', '0', '-MaxEntries', '1000')
AssertEq 'G9 sweep exits 0' 0 $r.Code
Assert 'G10 sweep says it deleted all three' ($r.Out -match 'deleted 3 of them')
Assert 'G11 with a loud CACHE HEAL line naming the defect' ($r.Out -match 'CACHE HEAL: deleting torn cache entry' -and $r.Out -match 'is nul-bytes')
$left = @(Get-ChildItem -LiteralPath (Join-Path $gen 'c') -Directory | ForEach-Object { $_.Name })
$leftOk = ($left.Count -eq 1 -and $left[0] -match '0004$')
if ($NegativeControl) { $leftOk = -not $leftOk }
Assert 'G12 the torn entries are gone and the whole one survives' $leftOk
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $gen, '-MinFreeGB', '0', '-MaxEntries', '1000')
Assert 'G13 a second sweep finds nothing to do' ($r.Out -notmatch 'BUILD CACHE TORN')

# Positive control on the live cache: the rule must not fire on a healthy
# box, or every claim would throw away generated sources and pay the rebuild.
$liveCache = Join-Path $repo '.zig-cache'
if (Test-Path -LiteralPath (Join-Path $liveCache 'c')) {
    $live = @(Get-TornGeneratedEntry -CacheDir $liveCache)
    AssertEq 'G14 the real repo cache reads clean (no false positives)' 0 $live.Count
}
else { Write-Host '  (G14 skipped: no repo cache c\ bucket to measure)' }

# Wiring: the claim runs the sweeper, and the sweeper asks this question.
$sweeper = Get-Content -LiteralPath $cacheScript -Raw
Assert 'G15 the sweeper runs the generated-source scan' ($sweeper -match 'Get-TornGeneratedEntry')
$claim = Get-Content -LiteralPath (Join-Path $repo 'scripts\go-loop-exec.ps1') -Raw
Assert 'G16 and the claim runs the sweeper in sweep mode' ($claim -match 'cacheScript sweep')

# ===========================================================================
Write-Host ''
Write-Host '== H: a clear is deferred while a build is using the cache (T1061)'
# ===========================================================================

# A harmless long-lived console program stands in for each kind of cache user.
# ping is used because it runs for as long as it is told to, needs no input, and
# opens no window (-NoNewWindow + redirected output keeps it off the desktop).
$pingSrc = Join-Path $env:SystemRoot 'System32\PING.EXE'
function Start-CacheUser([string]$imagePath) {
    $log = Join-Path $tmp ("user-{0}.out" -f [guid]::NewGuid().ToString('N'))
    $p = Start-Process -FilePath $imagePath -ArgumentList '-n', '120', '127.0.0.1' -NoNewWindow -PassThru `
        -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    $null = $p.Handle
    # Positive control: the fixture must actually be alive, or every deferral
    # assertion below is about a process that never existed.
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and -not (Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)" -ErrorAction SilentlyContinue)) {
        Start-Sleep -Milliseconds 100
    }
    return $p
}

# H1-H6: a test binary running out of the cache (image under the cache dir).
$busyCache = New-FixtureCache 'busy-resident' 12
$resident = Join-Path $busyCache 'o\00000000000000ff\test.exe'
New-Item -ItemType Directory -Force (Split-Path $resident) | Out-Null
Copy-Item -LiteralPath $pingSrc -Destination $resident
$p1 = Start-CacheUser $resident
try {
    Assert 'H1 the cache-resident fixture is running' (-not $p1.HasExited)
    $users = @(Get-BuildCacheUser -CacheDirs @($busyCache) -ZigName @('no-such-compiler.exe'))
    Assert 'H2 Get-BuildCacheUser names the process whose image lives in the cache' `
        (@($users | Where-Object { $_.Pid -eq $p1.Id }).Count -eq 1)
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $busyCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'no-such-compiler.exe')
    AssertEq 'H3 a deferred sweep still exits 0' 0 $r.Code
    Assert 'H4 and says it deferred, with the reason and the pid' `
        ($r.Out -match 'BUILD CACHE CLEAR DEFERRED: over limit \(entries\)' -and $r.Out -match "pid $($p1.Id)")
    $kept = (Test-Path -LiteralPath (Join-Path $busyCache 'h\manifest.txt'))
    if ($NegativeControl) { $script:negReached = $true; $kept = -not $kept }
    Assert 'H5 and the cache is still there' $kept
    $r = Invoke-Sweeper @('sweep', '-IgnoreBusy', '-Repo', $tmp, '-CacheDir', $busyCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'no-such-compiler.exe')
    Assert 'H6 -IgnoreBusy is the override, and it clears' ($r.Out -match 'BUILD CACHE CLEARED' -and -not (Test-Path -LiteralPath (Join-Path $busyCache 'h')))
} finally {
    if (-not $p1.HasExited) { Stop-Process -Id $p1.Id -Force -ErrorAction SilentlyContinue; $p1.WaitForExit(5000) | Out-Null }
}

# H7-H10: a compiler running for some OTHER tree (named like zig, image outside
# every cache) - the other lane building against the shared global cache.
$fakeBin = Join-Path $tmp 'fakebin'
New-Item -ItemType Directory -Force $fakeBin | Out-Null
$fakeZig = Join-Path $fakeBin 'ghz-fake-zig.exe'
Copy-Item -LiteralPath $pingSrc -Destination $fakeZig
$zigCache = New-FixtureCache 'busy-zig' 12
$p2 = Start-CacheUser $fakeZig
try {
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $zigCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'ghz-fake-zig.exe')
    Assert 'H7 a compiler anywhere on the box defers the clear' `
        ($r.Out -match 'CLEAR DEFERRED' -and $r.Out -match "ghz-fake-zig\.exe pid $($p2.Id)")
    Assert 'H8 and the cache is still there' (Test-Path -LiteralPath (Join-Path $zigCache 'o'))
    $r = Invoke-Sweeper @('clear', '-Force', '-Repo', $tmp, '-CacheDir', $zigCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-ZigName', 'ghz-fake-zig.exe')
    Assert 'H9 clear -Force (a person asking) goes ahead' (-not (Test-Path -LiteralPath $zigCache))
    Assert 'H10 but names the build it may have broken' ($r.Out -match 'WARNING: cleared while 1 build process')
} finally {
    if (-not $p2.HasExited) { Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue; $p2.WaitForExit(5000) | Out-Null }
}

# H11: once the build has exited, the next claim's sweep does clear - the
# deferral is a retry, not a permanent stand-off.
$afterCache = New-FixtureCache 'busy-after' 12
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $afterCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'ghz-fake-zig.exe')
Assert 'H11 with the build gone, the sweep clears' ($r.Out -match 'BUILD CACHE CLEARED' -and -not (Test-Path -LiteralPath $afterCache))

# ===========================================================================
Write-Host ''
Write-Host '== J: a hung compiler defers nothing, and stopped lanes are swept (T4519)'
# ===========================================================================

# J1-J4: a compiler-named process with no child and almost no CPU is HUNG.
# -HungMinutes 0 stands in for the hours the real one sat; ping stands in for
# the shim (idle, childless). The same fake WITH a child (cmd running ping) is
# a build, and still defers.
$hungCache = New-FixtureCache 'hung-zig' 12
# Start-CacheUser already waits for the process to exist; -HungCpuPercent 50
# leaves room for its start-up CPU, so no settle is needed here.
$p3 = Start-CacheUser $fakeZig
try {
    $users = @(Get-BuildCacheUser -CacheDirs @($hungCache) -ZigName @('ghz-fake-zig.exe') -HungMinutes 0 -HungCpuPercent 50)
    $me = @($users | Where-Object { $_.Pid -eq $p3.Id })
    Assert 'J1 Get-BuildCacheUser marks a childless, idle compiler Hung' ($me.Count -eq 1 -and $me[0].Hung -and $me[0].Children -eq 0)
    $users = @(Get-BuildCacheUser -CacheDirs @($hungCache) -ZigName @('ghz-fake-zig.exe'))
    $me = @($users | Where-Object { $_.Pid -eq $p3.Id })
    Assert 'J2 but not before -HungMinutes (default 60): a young one is a build' ($me.Count -eq 1 -and -not $me[0].Hung)
    # J4b-J4c (T4547): -KeepHung is the T4519 behaviour - named with the stop
    # command, left running - and the clause says when it started and who
    # started it (the harness, here; a Claude tool shell, the real one).
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $hungCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'ghz-fake-zig.exe', '-HungMinutes', '0', '-HungCpuPercent', '50', '-NoLaneSweep', '-KeepHung')
    Assert 'J4b -KeepHung clears, names it HUNG with the stop command, and leaves it running' `
        ($r.Out -match 'BUILD CACHE CLEARED' -and -not (Test-Path -LiteralPath $hungCache) -and
         $r.Out -match "HUNG compiler\(s\) not counted as a build: ghz-fake-zig\.exe pid $($p3.Id) " -and
         $r.Out -match "Stop-Process -Id $($p3.Id)" -and -not $p3.HasExited)
    $startText = $p3.StartTime.ToString('yyyy-MM-dd HH:mm')
    Assert 'J4c the clause names its start time and its parent' `
        ($r.Out -match "pid $($p3.Id) \(started $([regex]::Escape($startText)), " -and $r.Out -match "parent (powershell|pwsh)\.exe pid $PID\)")
    # J4d: the pid is re-read before the stop; a record whose start time is not
    # the live process's (a reused pid) is refused and the process lives.
    $rec = @(Get-BuildCacheUser -CacheDirs @() -ZigName @('ghz-fake-zig.exe') -HungMinutes 0 -HungCpuPercent 50 | Where-Object { $_.Pid -eq $p3.Id })
    $fake = $null
    if ($rec.Count -eq 1) { $fake = $rec[0].PSObject.Copy(); $fake.StartTime = ([datetime]$rec[0].StartTime).AddHours(-1) }
    $s = @(Stop-HungBuildUser -Users @($fake))
    Assert 'J4d a reused pid (start time differs) is left alone, never killed' `
        ($rec.Count -eq 1 -and $s.Count -eq 1 -and -not $s[0].Stopped -and $s[0].Reason -match 'different process' -and -not $p3.HasExited)
    # J3/J4: the default stops it before the clear.
    $hungCache2 = New-FixtureCache 'hung-zig2' 12
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $hungCache2, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'ghz-fake-zig.exe', '-HungMinutes', '0', '-HungCpuPercent', '50', '-NoLaneSweep')
    $cleared = ($r.Out -match 'BUILD CACHE CLEARED' -and -not (Test-Path -LiteralPath $hungCache2))
    Assert 'J3 a hung compiler does not defer the clear' $cleared
    $gone = $p3.WaitForExit(5000)
    Assert 'J4 and the sweep STOPS it first, saying so with its pid (T4547)' `
        ($gone -and $r.Out -match "HUNG compiler\(s\) STOPPED before the clear \(not a build\): ghz-fake-zig\.exe pid $($p3.Id) " -and
         $r.Out -notmatch "Stop-Process -Id $($p3.Id)")
} finally {
    if (-not $p3.HasExited) { Stop-Process -Id $p3.Id -Force -ErrorAction SilentlyContinue; $p3.WaitForExit(5000) | Out-Null }
}

$cmdSrc = Join-Path $env:SystemRoot 'System32\cmd.exe'
$fakeShim = Join-Path $fakeBin 'ghz-fake-shim.exe'
Copy-Item -LiteralPath $cmdSrc -Destination $fakeShim
$parentCache = New-FixtureCache 'parent-zig' 12
$shimLog = Join-Path $tmp 'shim.out'
$p4 = Start-Process -FilePath $fakeShim -ArgumentList '/d', '/c', 'ping -n 120 127.0.0.1 >nul' -NoNewWindow -PassThru `
    -RedirectStandardOutput $shimLog -RedirectStandardError "$shimLog.err"
$null = $p4.Handle
$kid = @()
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline -and $kid.Count -eq 0) {
    $kid = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p4.Id)" -ErrorAction SilentlyContinue)
    if ($kid.Count -eq 0) { Start-Sleep -Milliseconds 100 }
}
try {
    Assert 'J5 positive control: the fake shim has a live child' ($kid.Count -ge 1)
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $parentCache, '-MinFreeGB', '0', '-MaxEntries', '12', '-ZigName', 'ghz-fake-shim.exe', '-HungMinutes', '0', '-HungCpuPercent', '50', '-NoLaneSweep')
    Assert 'J6 a compiler with a child is a build, however old: the clear defers' `
        ($r.Out -match "CLEAR DEFERRED" -and $r.Out -match "ghz-fake-shim\.exe pid $($p4.Id)" -and (Test-Path -LiteralPath (Join-Path $parentCache 'o')))
} finally {
    if (-not $p4.HasExited) {
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p4.Id)" -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Stop-Process -Id $p4.Id -Force -ErrorAction SilentlyContinue; $p4.WaitForExit(5000) | Out-Null
    }
}

# J7-J14: the other lanes' trees. -LaneSpec stands in for the worktree list
# and each lane's lock/stop state; -IdleLaneMinGB 0 makes a 12-entry fixture
# big enough to clear.
function New-LaneTree([string]$name) {
    $root = Join-Path $tmp $name
    New-Item -ItemType Directory -Force $root | Out-Null
    $null = New-FixtureCache "$name\.zig-cache" 12
    $null = New-FixtureCache "$name\zig-lanes\win32\.zig-cache" 12
    return $root
}
$ownCache = New-FixtureCache 'own-under' 2
$laneB = New-LaneTree 'lane-b'
$laneC = New-LaneTree 'lane-c'
$laneD = New-LaneTree 'lane-d'
$laneS = New-LaneTree 'lane-s'
$specs = @("b|$laneB|stopped", "c|$laneC|live", "d|$laneD|draining", "s|$laneS|stale")

$r = Invoke-Sweeper @('check', '-Repo', $tmp, '-CacheDir', $ownCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-IdleLaneMinGB', '0', '-ZigName', 'no-such-compiler.exe', '-LaneSpec', ($specs -join ','))
Assert 'J7 check measures every lane and clears none' `
    ($r.Out -match 'lane caches: b ~0\.9 GB \(stopped\), c ~0\.9 GB \(live\), d ~0\.9 GB \(draining\), s ~0\.9 GB \(stale\)' -and
     (Test-Path -LiteralPath (Join-Path $laneB '.zig-cache\o')) -and $r.Out -notmatch 'LANE CACHE CLEARED')

$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $ownCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-ZigName', 'no-such-compiler.exe', '-LaneSpec', ($specs -join ','))
Assert 'J8 a lane under -IdleLaneMinGB (default 10 GB) is kept' `
    ((Test-Path -LiteralPath (Join-Path $laneB '.zig-cache\o')) -and $r.Out -notmatch 'LANE CACHE CLEARED')

$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $ownCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-IdleLaneMinGB', '0', '-ZigName', 'no-such-compiler.exe', '-LaneSpec', ($specs -join ','))
AssertEq 'J9 the lane sweep exits 0' 0 $r.Code
$bGone = (-not (Test-Path -LiteralPath (Join-Path $laneB '.zig-cache'))) -and (-not (Test-Path -LiteralPath (Join-Path $laneB 'zig-lanes\win32\.zig-cache')))
if ($NegativeControl) { $bGone = -not $bGone }
Assert 'J10 a stopped lane has its repo AND floor-lane caches cleared' ($bGone -and $r.Out -match 'LANE CACHE CLEARED lane b \(stopped\)')
Assert 'J11 a stale lane is cleared too' `
    ((-not (Test-Path -LiteralPath (Join-Path $laneS '.zig-cache'))) -and $r.Out -match 'LANE CACHE CLEARED lane s \(stale\)')
Assert 'J12 a live lane and a draining (stopped, turn still running) lane are left alone' `
    ((Test-Path -LiteralPath (Join-Path $laneC '.zig-cache\o')) -and (Test-Path -LiteralPath (Join-Path $laneD '.zig-cache\o')))
Assert 'J13 the own cache under its limits is untouched' (Test-Path -LiteralPath (Join-Path $ownCache 'o'))
Assert 'J14 the lane line names what is left' ($r.Out -match 'lane caches: b ~0 GB \(stopped\), c ~0\.9 GB \(live\), d ~0\.9 GB \(draining\), s ~0 GB \(stale\)')

# J15-J17b: a build IN a stopped tree (its cache path on a command line, the
# way the build runner and every compiler name it) defers that tree's clear; a
# prefix of the path is not it; and a supervisor naming only the TREE - the
# lane's own watchdog, alive for weeks - does not hold it (on the first live
# run lane l's watchdog deferred a 235 GB clear).
function Start-NamingProcess([string]$text) {
    $log = Join-Path $tmp ("naming-{0}.out" -f [guid]::NewGuid().ToString('N'))
    $p = Start-Process -FilePath $cmdSrc -ArgumentList '/d', '/c', "ping -n 120 127.0.0.1 >nul & rem $text" -NoNewWindow -PassThru `
        -RedirectStandardOutput $log -RedirectStandardError "$log.err"
    $null = $p.Handle
    return $p
}
function Stop-NamingProcess($p) {
    if (-not $p.HasExited) {
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" -ErrorAction SilentlyContinue |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; $p.WaitForExit(5000) | Out-Null
    }
}
$laneE = New-LaneTree 'lane-e'
$laneF = New-LaneTree 'lane-f'
$p5 = Start-NamingProcess "--cache-dir $laneE\.zig-cache"
$p6 = Start-NamingProcess "-File $laneF\scripts\go-loop-watchdog.ps1 -Repo $laneF"
$deadline = (Get-Date).AddSeconds(10)
while ((Get-Date) -lt $deadline) {
    $seen = @(Get-CimInstance Win32_Process -Filter "ProcessId=$($p5.Id) OR ProcessId=$($p6.Id)" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine })
    if ($seen.Count -ge 2) { break }
    Start-Sleep -Milliseconds 100
}
try {
    $u = @(Get-BuildCacheUser -CacheDirs @() -ZigName @() -CommandLineRoots @("$laneE\.zig-cache"))
    Assert 'J15 a process naming the tree cache on its command line is a user of that tree' (@($u | Where-Object { $_.Pid -eq $p5.Id }).Count -eq 1)
    $u = @(Get-BuildCacheUser -CacheDirs @() -ZigName @() -CommandLineRoots @("$laneE\.zig-cach"))
    Assert 'J16 a path that is only a PREFIX of it is not' (@($u | Where-Object { $_.Pid -eq $p5.Id }).Count -eq 0)
    $r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $ownCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-IdleLaneMinGB', '0', '-ZigName', 'no-such-compiler.exe', '-LaneSpec', "e|$laneE|stopped,f|$laneF|stale")
    Assert 'J17 so a stopped lane with a build in its tree is deferred, not cleared' `
        ($r.Out -match "LANE CACHE DEFERRED lane e \(stopped\).*pid $($p5.Id)" -and (Test-Path -LiteralPath (Join-Path $laneE '.zig-cache\o')))
    Assert 'J17b but a supervisor naming only the tree does not hold it' `
        ($r.Out -match 'LANE CACHE CLEARED lane f \(stale\)' -and -not (Test-Path -LiteralPath (Join-Path $laneF '.zig-cache')))
} finally {
    Stop-NamingProcess $p5
    Stop-NamingProcess $p6
}
$r = Invoke-Sweeper @('sweep', '-Repo', $tmp, '-CacheDir', $ownCache, '-MinFreeGB', '0', '-MaxEntries', '1000', '-IdleLaneMinGB', '0', '-ZigName', 'no-such-compiler.exe', '-NoLaneSweep', '-LaneSpec', "e|$laneE|stopped")
Assert 'J18 -NoLaneSweep skips the lanes entirely' ($r.Out -notmatch 'lane caches' -and (Test-Path -LiteralPath (Join-Path $laneE '.zig-cache\o')))

Write-Host ''
if ($NegativeControl -and -not $script:negReached) {
    Assert 'NEGATIVE CONTROL never reached its inverted assertion' $false
}

Complete-TestBody  # T1039: the run reached the end of its body
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

# --- stamp (T783) ----------------------------------------------------------
if ($script:fail -eq 0 -and -not $NegativeControl) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'scripts\guard-due.ps1') `
        update -Guard build-cache -Repo $repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
Write-TestVerdict -Pass $script:pass -Fail $script:fail -Skipped $script:skipped -Label 'build-cache' -MinPass 50
