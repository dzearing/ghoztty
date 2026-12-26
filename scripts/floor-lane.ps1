<#
.SYNOPSIS
    Run a standing-floor test lane under a watchdog that can tell a SLOW run
    from a WEDGED one, and never returns without an answer (T430).

.DESCRIPTION
    Two of the four standing-floor lanes (`zig build test -Dapp-runtime=win32`
    and `zig build test-agent`) have hung indefinitely with no output and no
    timeout. A hang that cannot be told apart from slowness is worse than a red
    test: a turn either waits forever, or kills its own run and reads the kill
    as a regression it caused.

    This wrapper gives every lane a bounded, diagnosed ending:

      * It sets ZIG_GLOBAL_CACHE_DIR on the repo's own drive before launching,
        because a detached `cmd.exe` does not inherit a `$env:` var set in an
        earlier shell and the resulting failure reads as a corrupt cache
        ("unable to read results of configure phase ... FileNotFound") rather
        than as anything mentioning drives.
      * It logs through cmd.exe redirection (unbuffered), so a killed run still
        has its output on disk. PowerShell's own `*>` buffers, and `Stop-Job`
        discards the buffer -- that is how two earlier hang investigations
        produced zero bytes.
      * It watches CPU, not just the clock. A lane that is *computing* burns
        CPU; a lane that is *wedged* does not. Zero CPU delta across the whole
        process tree for -StallSeconds, with no new log output, is a wedge and
        is reported as one.
      * On a wedge (or the wall-clock cap) it dumps a diagnostic FIRST -- the
        process tree with CPU times, every thread's wait reason, any WebView2
        hosts, and the log tail -- and only then kills the tree.
      * It tells a CRASHED lane from a red one (T955): when one of our test
        binaries died, the verdict word is CRASH rather than FAIL, in the
        `LANE` line and the `FLOOR SUMMARY` both. It exits 1 exactly as FAIL
        does -- the word is new, the exit contract is not.
      * It sweeps leaked `msedgewebview2.exe` processes, which are invisible to
        a sweep that filters on zig-out/zig-cache paths (that exe lives under
        Program Files). Match on `--webview-exe-name=` and on the private
        `ghoztty-wv2test-<pid>` profile the whole browser tree carries.
      * It WAITS for those processes to be gone before starting the next lane
        (T592). Two lanes stand up a real WebView2 environment and `-Lane all`
        starts the next the instant the previous exits; asking for an
        environment through a teardown answers `hr=0x80004005`, which read as a
        red floor three times. See scripts\lib\WebViewLane.ps1.
      * It counts -- and explains, and reaps -- the lane's own TEST BINARIES
        when they outlive the verdict (T837). The agent lane was measured
        leaving `ghoztty-agent-test.exe` and the since-removed (T434)
        `ghoztty-agent-core-test.exe` alive 25 minutes past `LANE agent PASS`,
        wedged with frozen CPU, and
        nothing looked: the webview sweep above filters on a different exe
        entirely. Every run now ends with a `leaked test binaries: N` number,
        so a recurrence is counted rather than noticed by accident, and each
        leak gets a non-invasive `cdb` stack before it is killed. See
        scripts\lib\LaneLeak.ps1.
      * It self-heals a torn zig-cache entry (T494): a FAIL whose compile
        errors point into `.zig-cache\` or the global cache is a half-written
        cache file, not red code -- the entry is deleted (loudly, as
        `CACHE HEAL` lines) and the lane re-run ONCE; the re-run's verdict is
        final. See scripts\lib\CacheHeal.ps1.
      * It says when the COMPILER crashed, and retries once (T451). `zig.exe`
        itself takes access violations on this box -- eight in the 32 days to
        2026-09-04 -- and the lane then dies on a bare `exited with error code
        5` that reads exactly like broken code. A `COMPILER CRASH` block names
        the fault, the lane is re-run once, and the re-run is final. A crash in
        one of OUR test binaries vetoes all of that, because that red is ours.
        See scripts\lib\CompilerCrash.ps1.

.PARAMETER Lane
    none | win32 | agent | lib | vt | harness | none-releasesafe |
    win32-releasesafe | releasesafe | all. Default `all` runs the four zig lanes SIDE BY SIDE
    (T1959): each is an `-Isolated` child with its own build root, scheduled
    against free commit, and a lane that is not green beside the others is
    re-run alone for its final verdict. `-Serial` runs them in sequence, the way
    it ran before. See Invoke-ParallelFloor.

    `vt` is `zig build test-lib-vt` (T2193): libghostty-vt (`src\lib_vt.zig`)
    and its C API (`src\terminal\c\`), two test binaries no other lane
    builds. Measured green on this box 2026-11-24, 140s cold. It is NOT in
    `all`; its guard-due row `lib-vt` makes it due when those sources change,
    and a whole green run stamps that row.

    `none-releasesafe` and `win32-releasesafe` are the `none` and `win32` lanes
    compiled the way real builds are compiled (T846). Every other lane here
    builds its tests at Debug, and Debug's allocation and stack-frame behavior
    accidentally PROVIDES correctness that the shipping build does not: T477
    found two live defects at once behind 26 consecutive green Debug runs - a
    `free()` on an `undefined` slice in `src/renderer/cell.zig` that the
    shipping renderer also executes, and a test returning a pointer into a dead
    stack frame in `src/apprt/win32/App.zig` that segfaulted 10/10 at
    ReleaseSafe. Both lanes are needed because the two victims lived on
    different sides of the apprt split. `releasesafe` runs the pair.

    These crashes take an `int 3` with no stderr message (T478), so the verdict
    is the EXIT CODE, never the presence of output - which is what the wrapper
    has always keyed on, and the reason this lane can live here unchanged.

    They are deliberately NOT part of `all`, for the same reason `harness` is
    not: measured on this box at 2026-09-18, `none-releasesafe` costs ~9m from a
    cold ReleaseSafe cache and `win32-releasesafe` ~11m, against ~3m for the
    whole Debug floor. The optimize mode has its own cache, so a turn that
    touches `src/` pays most of that again. The cadence is therefore a sweep,
    not a per-turn gate: run the pair when you have changed allocation,
    lifetime or pointer-shaped code, and the standing coverage comes from the
    idle soak daemon, which rotates these lanes in the box's idle time and
    yields the moment a turn wants the machine (scripts\soak-daemon.ps1).

    `harness` is the odd one out in the other direction: it compiles nothing and
    tests no product code. It runs the standing HARNESS audits - the sweeps that
    ask whether every acceptance script scores itself, exits the code its verdict
    implies, says out loud when it skipped something, isolates its endpoints
    (T725; the set and the reason for each member live in
    scripts\lib\HarnessFloor.ps1, the runner is scripts\harness-floor.ps1).

    It is deliberately NOT part of `all`. The set is ~15 minutes of pure source
    scanning whose answer can only change when the test sources change, and
    `scripts\guard-due.ps1` already detects exactly that and FAILS
    `parity-tasks.ps1 validate` when an audit is due - so paying it on every
    floor run would buy nothing and cost every turn. Run it when guard-due says
    an audit is due, and when you have touched the harness.

    `lib` is the odd one out: it BUILDS rather than tests, and it is here
    because nothing else on this box compiles the shared core for the
    msvc-target `lib ghostty` artifact. POSIX-only code can therefore enter
    `src/` and every lane people run stays green -- `zig build
    -Dapp-runtime=none` was red for weeks over four such call sites in
    `src/remote/ssh_transport.zig` (T475), and the test lanes could not see it
    because the tests that reach them `SkipZigTest` on Windows, which stops
    Zig analyzing the bodies. A cached run costs about a second; it only
    compiles anything when the shared core actually moved, which is exactly
    when the canary is worth having.

.PARAMETER TimeoutSeconds
    Wall-clock cap per lane run. Default 1800. The `harness` lane, when this is
    not given, takes the larger of 1800 and the budget scripts\harness-floor.ps1
    declares for itself (`# suite-timeout-sec:`), because the 1800s cap cut the
    full sweep off every morning over a run that was still going green (T1657).

.PARAMETER StallSeconds
    Zero-CPU-delta window that counts as wedged. Default 420 -- see the comment
    on the parameter for the measurement that set it.

.PARAMETER Repeat
    Run each lane this many times (T430's validation asks for 10 consecutive
    clean runs). A failing or wedged run stops the repeat.

.PARAMETER Filter
    Narrow the zig lanes to the tests matching this `-Dtest-filter` pattern.

    Write it as a MODULE or FILE segment (`translate_policy`, `viewer_bridge`),
    not as words out of the test's title: zig's compile-time matching is not the
    plain substring of the name a failure prints, and a title-shaped filter
    routinely selects nothing (T733). Nothing is silently proved when it does --
    the T631 guard fails such a run instead of exiting 0 -- and
    `GHOZTTY_TEST_FILTER_DUMP=1` lists the names the binaries really contain.
    A filtered run only ever proves something about the tests it compiled in;
    the floor is the unfiltered lane. See docs\claude\testing.md.

.PARAMETER Seed
    The build runner's `--seed`, which is what orders the tests inside a test
    binary. Only the ReleaseSafe lanes use it, and they ALWAYS run with one:
    given here, or a fresh random one per run, printed on the `LANE ...` line.

    That is not decoration (T846). The first red this lane ever produced was a
    crash that happens on some test orders and not others - green on one run of
    the whole suite, dead on the next - and the only thing separating the two
    was a seed nobody had recorded. A verdict you cannot re-run is not evidence;
    with the seed printed, `-Seed <the one from the red run>` reproduces it
    exactly.

.OUTPUTS
    One `LANE <name> <RESULT> ...` line per run and a final summary line.
    Exit code: 0 all passed, 1 a lane failed, 2 a lane wedged, 3 a lane hit the
    wall-clock cap.
#>
[CmdletBinding()]
param(
    [ValidateSet('none', 'win32', 'agent', 'lib', 'vt', 'harness',
        'none-releasesafe', 'win32-releasesafe', 'releasesafe', 'all')]
    [string]$Lane = 'all',
    # T1958: `-Lane harness` runs the SCOPED sweep (what changed since the
    # floor was last verified green). This runs the full set instead - the
    # digest step's daily sweep (go.md 0.6).
    [switch]$HarnessFull,
    [int]$TimeoutSeconds = 1800,
    # 420s, not 180: the agent lane was measured (2026-08-03) sitting in a
    # LEGITIMATE fully-blocked wait for ~173s -- a Chromium preconnect the test
    # server was reading from, since fixed -- and then finishing green. A
    # threshold that would have called that a wedge is worse than useless: a
    # false STALL is indistinguishable from the bug it is looking for.
    [int]$StallSeconds = 420,
    [int]$SampleSeconds = 5,
    [int]$Repeat = 1,
    [string]$Filter,
    # The build runner's --seed for the ReleaseSafe lanes; see .PARAMETER Seed.
    [string]$Seed,
    # Print the command each selected lane would run and exit 0, building
    # nothing. What `-LoadDryRun` is to test-binary-soak.ps1 and `dry-run` is to
    # soak-daemon.ps1: a way to check the flags a lane carries without paying
    # the lane. It is also what makes the lane SET testable in seconds -- an
    # acceptance script can assert that the ReleaseSafe lanes carry
    # `-Dtest-optimize=ReleaseSafe` and a seed, and that the Debug floor lanes
    # carry neither, without a ten-minute compile per assertion.
    [switch]$DryRun,
    # Resolved in the body: the worktree this copy lives in (T2026). The literal
    # 'D:\git\ghoztty' it used to default to made every lane-B floor build and
    # grade lane A's checkout and report ALL LANES PASS about the wrong tree.
    [string]$Repo,
    [string]$CacheDir,
    [switch]$NoSweep,
    # A crashed lane re-runs its test binary under cdb to capture a stack (T450).
    # On by default: the crash it exists for is intermittent, so "remember to
    # pass a flag next time" means the evidence is gone until it happens again.
    [switch]$NoCatch,
    # ONE attempt by default, not two (user, decision D6, 2026-08-04). A red
    # lane may spend ~10 minutes capturing a stack, not ~20: one attempt still
    # catches roughly half of a 50%-flaky crash, and the user would rather have
    # the lane back sooner and catch it on the next red run. `-CatchAttempts 2`
    # when you are hunting a specific intermittent crash and want the odds.
    [int]$CatchAttempts = 1,
    [int]$CatchTimeoutSeconds = 600,
    # Run this command as if it were a lane, instead of a zig lane. The whole
    # watchdog (CPU/stall/timeout) and the whole crash path apply to it, which
    # is what makes the crash wiring testable end to end without staging a real
    # red lane: point it at a binary that dies and watch which evidence path the
    # script takes.
    [string]$Command,
    # Extra image names to treat as lane test binaries for the leak sweep.
    # For the acceptance harness (test\win32\floor-lane-leak-sweep.ps1), which
    # stages a process that deliberately outlives its lane: it must be able to
    # do that with a fixture of its own rather than by leaking a real agent
    # test binary, which is the thing under investigation.
    [string[]]$ExtraTestExeNames = @(),
    # How long a lane waits for the PREVIOUS lane's WebView2 browser processes
    # to exit before it starts (T592). 20s covers every teardown measured here;
    # the wait costs nothing when there is nothing to wait for, and a lane that
    # runs out says so rather than failing. The acceptance harness
    # (test\win32\floor-lane-webview-settle.ps1) lowers it to exercise the
    # give-up path without staging a 20-second wedge.
    [int]$WebViewSettleSeconds = 20,
    # Refuse to launch a zig lane when the repo or global cache drive has less
    # than this free (T1054). 10 GB, not 1: zig needs room for a whole cache
    # entry plus link output, and a lane that starts and dies at 500 MB free
    # produces the same unreadable `error: Unexpected` as one that starts at
    # zero. -MinFreeGB 0 disables the gate.
    [double]$MinFreeGB = 10,
    # Refuse to launch a zig lane when system COMMIT free is below this, and
    # warn below -WarnCommitFreeGB (T453). 8 GB, not 16: a lane draws about
    # 16 GB, so 8 is where it cannot finish rather than where it is merely
    # tight -- free commit is a whole-machine number a browser can move by
    # 12 GB, and a refusal keyed on "tight" would wedge the loop for a
    # condition that had already passed. -MinCommitFreeGB 0 disables the gate.
    [double]$MinCommitFreeGB = 8,
    [double]$WarnCommitFreeGB = 24,
    # How long a reading under -MinCommitFreeGB is WAITED out before it is a
    # refusal (T1459): another process moves free commit by tens of GB in
    # minutes, so the first low reading is a reason to wait, not to give up.
    # Polled every -CommitPollSeconds. 0 restores the immediate refusal.
    [int]$CommitWaitSeconds = 600,
    [int]$CommitPollSeconds = 15,
    # Skip the solo confirm pass a red lane triggers (T1170). It costs one
    # narrowed re-run of an already-red lane, and it is on by default for the
    # same reason -NoCatch is: "remember to pass a flag next time" means the
    # answer is gone until the flake comes back.
    [switch]$NoSoloConfirm,
    # Run a multi-lane set (`all`, `releasesafe`) one lane after another, the
    # way it ran before T1959. The default runs them SIDE BY SIDE: each lane is
    # a child of this script with its own build root (`-Isolated`), the set
    # finishes in the time of its slowest lane, and the verdict is the same
    # FLOOR SUMMARY. See Invoke-ParallelFloor.
    [switch]$Serial,
    # Build this lane into its own root, `<repo>\zig-lanes\<lane>` (its own
    # `--cache-dir` and `--prefix`), and judge crash records by that root
    # (T1959). What a parallel parent passes to each child; useful by hand to
    # reproduce exactly what one lane of a parallel run did.
    [switch]$Isolated,
    # Commit one lane is budgeted for when the parallel parent decides how many
    # lanes fit at once. 16 GB is T453's measurement of a test lane; `lib` is a
    # compile of one library and is budgeted at a quarter of it. A lane that
    # does not fit waits for a running one to finish instead of starting into
    # an allocation failure that reads as broken code.
    [double]$LaneCommitGB = 16,
    # zig's `-j<N>` for each lane. 0 (the default) lets zig use every core,
    # which is right for a lane that has the box to itself. The parallel parent
    # hands each child a SHARE: four cold builds each fanning out a clang per
    # core for the same C dependencies died of SystemResources on 2026-10-15
    # (T1959), where the same builds one at a time never have.
    [int]$ZigJobs = 0,
    # Other lanes are running beside this one (set by the parallel parent on
    # its side-by-side children, never on the alone re-run). Keeps the cache
    # heal out of the shared global cache; see the heal call below.
    [switch]$Concurrent,
    [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path $PSScriptRoot -Parent }

# Decodes a crashed child's truncated exit code and reads the Windows crash log
# (T444). Without it a lane can end on a bare "exited with error code 5".
. "$PSScriptRoot\lib\CrashDiag.ps1"
# Decides whether a red lane is red because zig.exe itself crashed (T451). The
# decode above NAMES the process that died; this is what the wrapper does with
# the answer, which until T451 was nothing.
. "$PSScriptRoot\lib\CompilerCrash.ps1"
# Re-runs a crashed test binary under cdb for a dump and every thread's stack
# (T450). Zig's own handler dies in a recursive panic, so without this a crash
# leaves no stack at all -- see scripts/lib/CrashCatch.ps1.
. "$PSScriptRoot\lib\CrashCatch.ps1"
# Reads the dump Windows already wrote at the moment of the crash (T460), which
# is the same evidence without the re-run -- and is the ONLY thing that works
# for a crash that does not reproduce.
. "$PSScriptRoot\lib\CrashDump.ps1"
# Recognizes a torn zig-cache entry (a zero-filled generated file failing the
# compile as if the code were red) and deletes exactly that entry, so a lane
# can heal itself and retry once instead of reporting a phantom FAIL (T494).
. "$PSScriptRoot\lib\CacheHeal.ps1"
# Counts, explains and reaps test binaries that are still running after their
# lane reported a verdict (T837) -- a leak the webview sweep below cannot see.
. "$PSScriptRoot\lib\LaneLeak.ps1"
# Free-space accounting for the build caches (T1054), so a lane that cannot
# possibly build says "the drive is full" instead of relaying zig's
# `error: Unexpected`.
. "$PSScriptRoot\lib\BuildCache.ps1"
# The same question asked of MEMORY rather than disk (T453): a lane launched
# with less than a lane's worth of commit free dies mid-compile in a fault that
# reads as broken code.
. "$PSScriptRoot\lib\CommitHeadroom.ps1"
# Names the tests a red lane blamed, and words the verdict of the narrowed
# re-run that follows (T1170) -- the pure half of the solo confirm pass below.
. "$PSScriptRoot\lib\LaneSolo.ps1"
# What the parallel floor compares before it calls a side-by-side red
# "contention": the build inputs each run started from (T2191).
. "$PSScriptRoot\lib\FloorSource.ps1"
# Identifies a test lane's WebView2 browser processes and WAITS for them to
# exit, so the next lane does not ask for an environment through the previous
# one's teardown and get hr=0x80004005 for it (T592).
. "$PSScriptRoot\lib\WebViewLane.ps1"
# Carries a red lane's log path and first errors DOWN to the verdict (T776), so
# a caller keeping only the tail - which is every caller under the context rule
# - still has the pointer and the reason, instead of the bare word FAIL.
. "$PSScriptRoot\lib\LaneVerdict.ps1"
# Runs each lane on a background desktop so the windows its tests open can
# never reach the user's screen, and checks the input desktop to prove it
# (T1813).
. "$PSScriptRoot\lib\LaneDesktop.ps1"
# T1982: the box-wide floor lock, so two loop lanes never sweep the harness
# floor at once.
. "$PSScriptRoot\lib\MachineLock.ps1"
# T1657: the `# suite-timeout-sec:` reader, so the harness lane's cap is the
# budget harness-floor.ps1 declares rather than a second number kept here.
. "$PSScriptRoot\lib\RunVerdict.ps1"

<#
The wall-clock cap for the harness lane (T1657). An explicit -TimeoutSeconds
always wins. Otherwise it is the larger of the lane default and the budget the
floor script declares in its own header: the 1800s zig-lane cap killed the full
sweep at 25-27 of 33 members, every one green, on at least eight runs between
2026-10-17 and 10-26, and the number that knew better was already written
beside the code that spends it.
#>
function Get-HarnessLaneTimeout {
    param([int]$Requested, [bool]$Explicit, [string]$FloorScript)
    if ($Explicit) { return $Requested }
    $declared = 0
    if ($FloorScript -and (Test-Path -LiteralPath $FloorScript)) {
        $declared = Get-ScriptTimeout -Text ([IO.File]::ReadAllText($FloorScript))
    }
    return [math]::Max($Requested, $declared)
}

# Exit codes, named so a caller does not have to guess.
$EXIT_PASS = 0
# FAIL and CRASH share this code (T955). CRASH is a new WORD - a test binary
# died, as opposed to a test that answered wrong - but the exit code is a
# compatibility surface, and every caller already reads 1 as "red".
$EXIT_FAIL = 1
$EXIT_STALL = 2
# How much of a watchdog diagnostic the verdict replays (T815). 60 lines carries
# the header, the process tree and the first thread wait reasons - the part that
# answers "wedged or slow" - without turning the tail a caller keeps into the
# scrollback it was supposed to replace.
$DIAG_REPLAY_MAX = 60
$EXIT_TIMEOUT = 3

# ---------------------------------------------------------------- lane table

function Get-LaneArgs {
    param([string]$Name)
    switch ($Name) {
        'none' { return 'test -Dapp-runtime=none' }      # pure logic
        'win32' { return 'test -Dapp-runtime=win32' }     # win32 apprt units
        'agent' { return 'test-agent' }                   # incl. real-pty
        'lib' { return '-Dapp-runtime=none' }             # compiles lib ghostty
        'vt' { return 'test-lib-vt' }                     # libghostty-vt + C API (T2193)
        # The same two test lanes, compiled the way real builds are compiled
        # (T846). A separate optimize mode is a separate cache, so these are
        # sweeps rather than floor members -- see .PARAMETER Lane.
        'none-releasesafe' { return 'test -Dapp-runtime=none -Dtest-optimize=ReleaseSafe' }
        'win32-releasesafe' { return 'test -Dapp-runtime=win32 -Dtest-optimize=ReleaseSafe' }
    }
    throw "unknown lane: $Name"
}

# Test binaries the zig lanes produce. Used to name the processes in a
# diagnostic and to match the WebView2 hosts they leak. Seeded from
# lib\CrashDiag.ps1 rather than re-listed here: the soak classifies a round by
# asking the same question of the same names (T877), and two copies of this list
# is exactly the drift that would let the two answers disagree.
$TEST_EXE_NAMES = @($script:CRASHDIAG_TEST_EXES)
foreach ($n in @($ExtraTestExeNames)) { if ($n) { $TEST_EXE_NAMES += $n } }

# ------------------------------------------------------------------ helpers

function Resolve-CacheDir {
    param([string]$RepoPath, [string]$Explicit)
    # One copy of the rule, in lib\BuildCache.ps1 (T1054). It used to live here
    # too, and the cache sweeper needs the same answer: two spellings of "where
    # is the global cache" are two things free to disagree about which pile to
    # measure and which to clear.
    return (Resolve-ZigGlobalCacheDir -RepoPath $RepoPath -Explicit $Explicit)
}

function Get-ProcessTree {
    # Every live descendant of $RootPid, plus the root itself. One CIM query,
    # walked in memory: a per-process query per level is far slower and the
    # tree can change under us mid-walk.
    param([int]$RootPid, $Snapshot)
    $byParent = @{}
    foreach ($p in $Snapshot) {
        $key = [int]$p.ParentProcessId
        if (-not $byParent.ContainsKey($key)) { $byParent[$key] = New-Object System.Collections.ArrayList }
        $null = $byParent[$key].Add($p)
    }
    $out = New-Object System.Collections.ArrayList
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($RootPid)
    $seen = @{}
    while ($queue.Count -gt 0) {
        $cur = [int]$queue.Dequeue()
        if ($seen.ContainsKey($cur)) { continue }
        $seen[$cur] = $true
        $self = @($Snapshot | Where-Object { [int]$_.ProcessId -eq $cur })
        foreach ($s in $self) { $null = $out.Add($s) }
        if ($byParent.ContainsKey($cur)) {
            # A child must be YOUNGER than the parent it names (T1840). Windows
            # reuses pids and never rewrites ParentProcessId, so a process
            # whose real parent died days ago "becomes" the child of whatever
            # lane process is later handed that pid. On 2026-10-11 that put
            # the user's own Spotify in the win32 lane's tree: the T1813
            # window check scored the lane red on it, its CPU counted as lane
            # progress, and Stop-Tree would have killed it. A missing
            # CreationDate on either side keeps the old answer (adopt).
            $born = $null
            if ($self.Count -gt 0) { $born = $self[0].CreationDate }
            foreach ($c in $byParent[$cur]) {
                if ($null -ne $born -and $null -ne $c.CreationDate -and
                    [datetime]$c.CreationDate -lt [datetime]$born) { continue }
                $queue.Enqueue([int]$c.ProcessId)
            }
        }
    }
    # Plain return, no comma, and callers WRAP IN @() (T982): an empty result
    # unrolls to $null on the way out, and the sample legitimately comes back
    # empty -- the root exited between the HasExited check and the CIM query, or
    # the query itself returned nothing on a loaded box. `return ,$out` would fix
    # the null and break the other end, since an empty comma-return counts as one
    # item at an @() call site (PS 5.1).
    return $out
}

function Get-TreeCpu {
    <#
        The lane's CPU, which is what the stall detector reads as progress.
        -IgnorePids drops processes whose CPU is NOT the lane working: a test
        binary spawned by a test binary is a copy of the suite the code under
        test launched (T933), and it burns a whole core running every test
        again. Counting it turns a wedged lane into one that looks busy for as
        long as the copy lives, which is exactly the reading that hid 40 minutes
        of dead time per floor run.

        -State makes the number CUMULATIVE and therefore MONOTONIC (T848): the
        hashtable remembers the highest CPU ever seen for each pid, and the total
        is the sum over every pid the lane has ever owned. Without it the number
        is "CPU of the processes visible in THIS sample", which moves for two
        reasons that are not work: a process that exits takes its CPU out of the
        tree, and a sample that comes back short -- the CIM query returns nothing
        or a partial list on a loaded box -- takes out everything it missed. The
        stall detector read any CHANGE as progress, so a sample that flapped
        empty and back reset the clock every time: on a box still flushing two
        ~100 MB minidumps, `floor-lane -SelfTest` reported TIMEOUT where it had
        just proved STALL, and the assertion in crash-stacks.ps1 went red for a
        reason that had nothing to do with either script.
    #>
    param($Tree, [int[]]$IgnorePids = @(), $State = $null)
    $skip = @{}
    foreach ($i in @($IgnorePids)) { $skip[[int]$i] = $true }
    if ($null -eq $State) {
        $total = [uint64]0
        foreach ($p in $Tree) {
            if ($null -eq $p) { continue }
            if ($skip.ContainsKey([int]$p.ProcessId)) { continue }
            if ($null -ne $p.UserModeTime) { $total += [uint64]$p.UserModeTime }
            if ($null -ne $p.KernelModeTime) { $total += [uint64]$p.KernelModeTime }
        }
        return $total
    }

    # An ignored pid stays ignored for the rest of the lane: self-spawn is a
    # property of how the process was started, and a sample that happens not to
    # see the parent must not let the copy's CPU back into the signal.
    if (-not $State.ContainsKey('__ignored')) { $State['__ignored'] = @{} }
    foreach ($i in @($IgnorePids)) { $State['__ignored'][[int]$i] = $true }

    foreach ($p in $Tree) {
        if ($null -eq $p) { continue }
        $procId = [int]$p.ProcessId
        $c = [uint64]0
        if ($null -ne $p.UserModeTime) { $c += [uint64]$p.UserModeTime }
        if ($null -ne $p.KernelModeTime) { $c += [uint64]$p.KernelModeTime }
        # High-water per pid: CPU time only ever grows for a live process, so a
        # lower reading is a bad sample, never a rollback.
        if (-not $State.ContainsKey($procId) -or [uint64]$State[$procId] -lt $c) { $State[$procId] = $c }
    }

    $total = [uint64]0
    foreach ($k in @($State.Keys)) {
        if ($k -isnot [int]) { continue }
        if ($State['__ignored'].ContainsKey([int]$k)) { continue }
        $total += [uint64]$State[$k]
    }
    return $total
}

function Write-Diagnostic {
    <#
        Everything a human needs to tell "this test is slow" from "this test is
        wedged", written before anything is killed. The thread wait reasons are
        the part that survives having no debugger installed: a wedged thread
        names what it is waiting on.

        It is also CAPTURED, into $script:LastLaneDiagnostic, so the verdict can
        replay it (T815). Printing it here is not enough on its own: in a
        `-Lane all` run the wedge is detected thousands of lines above
        `FLOOR SUMMARY`, and a caller keeping only the tail - which is every
        caller under the context rule - keeps the word STALL and none of this.
        The header names the LANE for the same reason: three lanes run in one
        invocation and an unattributed diagnostic block cannot say which of them
        it describes, which is the whole of T815's title.
    #>
    param([string]$Reason, $Tree, [string]$LogPath, [int]$ElapsedSeconds, [string]$LaneName)

    $emit = { param([string]$t) $script:__diagLines += $t; Write-Host $t }
    $script:__diagLines = @()

    Write-Host ""
    $who = if ($LaneName) { "lane $LaneName" } else { 'lane' }
    & $emit "=============================================================="
    & $emit "FLOOR LANE DIAGNOSTIC ($who): $Reason after ${ElapsedSeconds}s"
    & $emit "=============================================================="

    & $emit "-- process tree --"
    # `foreach ($p in $null)` iterates ONCE with $p = $null in PS 5.1, so every
    # loop over a tree skips nulls explicitly (T982) -- otherwise a diagnostic
    # taken from an empty sample prints a row for a process that never existed.
    foreach ($p in @($Tree)) {
        if ($null -eq $p) { continue }
        $cpuSec = 0
        if ($null -ne $p.UserModeTime) {
            $cpuSec = [math]::Round(([double]$p.UserModeTime + [double]$p.KernelModeTime) / 10000000.0, 1)
        }
        & $emit ("  pid={0,-7} {1,-32} cpu={2,8}s" -f $p.ProcessId, $p.Name, $cpuSec)
    }

    & $emit "-- threads of the test binaries (state / wait reason) --"
    $anyThreads = $false
    foreach ($p in @($Tree)) {
        if ($null -eq $p) { continue }
        if ($TEST_EXE_NAMES -notcontains $p.Name) { continue }
        $anyThreads = $true
        & $emit ("  [{0}] pid={1}" -f $p.Name, $p.ProcessId)
        $threads = Get-CimInstance Win32_Thread -Filter "ProcessHandle='$($p.ProcessId)'" -ErrorAction SilentlyContinue
        foreach ($t in $threads) {
            & $emit ("    tid={0,-7} state={1,-3} waitReason={2,-3} userMs={3}" -f `
                    $t.Handle, $t.ThreadState, $t.ThreadWaitReason, $t.UserModeTime)
        }
    }
    if (-not $anyThreads) { & $emit "  (no test binary alive in the tree)" }

    $wv = @(Get-WebViewLaneHost -ExeNames $TEST_EXE_NAMES)
    & $emit "-- WebView2 processes owned by test binaries: $($wv.Count) --"
    foreach ($h in $wv) {
        $udd = ''
        if ($h.CommandLine -match '--user-data-dir="([^"]+)"') { $udd = $matches[1] }
        & $emit ("  pid={0,-7} user-data-dir={1}" -f $h.ProcessId, $udd)
    }

    if (Test-Path $LogPath) {
        & $emit "-- log tail (40) --"
        Get-Content $LogPath -Tail 40 -ErrorAction SilentlyContinue | ForEach-Object { & $emit "  $_" }
    }
    & $emit "=============================================================="
    Write-Host ""

    # Capped, because this is replayed under the verdict and a real lane's tree
    # can run to dozens of processes and hundreds of threads. The head of the
    # block is the part that answers "wedged or slow"; a reader who needs the
    # rest has the log path two lines above it.
    $lines = @($script:__diagLines)
    if ($lines.Count -gt $DIAG_REPLAY_MAX) {
        $dropped = $lines.Count - $DIAG_REPLAY_MAX
        $lines = @($lines[0..($DIAG_REPLAY_MAX - 1)]) + @("... $dropped more diagnostic line(s); the full block is in the scrollback above")
    }
    $script:LastLaneDiagnostic = $lines
}

function Stop-Tree {
    param($Tree)
    # Children first: killing the root first orphans the test binaries, and an
    # orphaned test binary keeps its WebView2 hosts alive under a pid nobody is
    # tracking any more.
    $ordered = @(@($Tree) | Where-Object { $null -ne $_ })
    [array]::Reverse($ordered)
    foreach ($p in $ordered) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {}
    }
}

function Invoke-WebViewSweep {
    # Kill this lane's leaked WebView2 processes, WAIT for them to be gone, and
    # only then remove the private profiles they were holding. The wait is
    # T592's half: `Stop-Process` returns before the process dies, and the next
    # lane used to start on that return -- straight into the teardown it had
    # just asked for. lib\WebViewLane.ps1 owns all three steps.
    #
    # ...and only the hosts THIS run owns (T1649). Both markers the sweep
    # identifies a host by are shared by every concurrent run, so an unscoped
    # sweep at the end of a soak round kills the browser processes a turn's lane
    # is driving right now -- T1648's cross-kill on a second resource.
    param([switch]$Quiet, [string[]]$Roots = @())
    # The profiles are under the TEMP the test binaries were GIVEN, which is
    # the build temp (line `set TEMP=$buildTemp` below), not this process's
    # own -- so the sweep looks in both (T4614: 30 GB leaked on D:).
    $profileRoots = @($env:TEMP, $script:buildTemp) | Where-Object { $_ }
    $r = Invoke-WebViewLaneSweep -ExeNames $TEST_EXE_NAMES -TimeoutSeconds $WebViewSettleSeconds -Roots $Roots -ProfileRoots $profileRoots
    if (-not $Quiet -and $r.Killed -gt 0) {
        Write-Host "swept $($r.Killed) leaked WebView2 process(es) owned by test binaries"
    }
    foreach ($f in @($r.Foreign)) {
        if ($Quiet) { break }
        Write-Host ("  WEBVIEW HOST IGNORED: pid={0} belongs to another run's test binary; left alone (T1649)" -f `
                $f.ProcessId)
    }
    if (-not $Quiet) {
        $line = Format-WebViewSettle -Settle $r
        if ($line) { Write-Host $line }
    }
    return $r.Killed
}

# ------------------------------------------------------------------- runner

function Get-LaneBuildArgs {
    # Everything after `zig build` for one lane run, in one place, so the
    # command a dry run PRINTS is the command a real run RUNS (T846). Two
    # spellings of it would be two things free to disagree about the very flag
    # the dry run exists to show.
    param([string]$Name, [string[]]$OverrideFilter)

    $buildArgs = Get-LaneArgs -Name $Name
    # `lib` runs no tests, so a test filter would only mislead the log line
    # into claiming a filtered run happened.
    $filters = if ($OverrideFilter) { @($OverrideFilter) } elseif ($Filter) { @($Filter) } else { @() }
    if ($Name -eq 'lib') { $filters = @() }
    foreach ($f in $filters) { $buildArgs = "$buildArgs -Dtest-filter=`"$f`"" }

    # The ReleaseSafe lanes always name their seed (T846). The crash class they
    # exist for depends on the order the tests run in, so a verdict without a
    # seed is a verdict nobody can re-run: the first red this lane produced was
    # green on the very next unfiltered run, and only `--seed 0xa1f74462` off
    # the failing build's own command line brought it back. Random per run so
    # the sweep keeps covering new orders; printed so any run is replayable.
    if ($Name -like '*-releasesafe') {
        $laneSeed = if ($Seed) { $Seed } else { '0x{0:x8}' -f (Get-Random -Minimum 1 -Maximum ([int]::MaxValue)) }
        $buildArgs = "$buildArgs --seed $laneSeed"
    }
    # A lane of a parallel floor builds into its own root (T1959). Spelled as
    # `--cache-dir` / `--prefix` on the command line on purpose: that is what
    # Get-LaneBuildRoot reads to decide which test binaries and browser trees
    # are this lane's, so the isolation and the attribution cannot disagree.
    if ($Isolated) {
        $root = Get-FloorLaneRoot -RepoPath $Repo -Lane $Name
        $buildArgs = "$buildArgs --cache-dir `"$(Join-Path $root '.zig-cache')`" --prefix `"$(Join-Path $root 'zig-out')`""
    }
    if ($ZigJobs -gt 0) { $buildArgs = "$buildArgs -j$ZigJobs" }
    return $buildArgs
}

function Invoke-Lane {
    # $OverrideFilter replaces -Filter for ONE call, which is what the solo
    # confirm pass below needs: the same lane, narrowed to the tests that just
    # went red (T1170). One element per -Dtest-filter, since build.zig declares
    # the option as a list.
    param([string]$Name, [int]$Iteration, [string]$RawCommand, [string[]]$OverrideFilter)

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $log = Join-Path $env:TEMP "floor-lane-$Name-$stamp.log"
    # The caller's cache-heal check (T494) needs the log of the run that just
    # failed; the return value stays a bare verdict string on purpose.
    $script:LastLaneLog = $log
    # Likewise the caller's compiler-crash retry (T451): the verdict is computed
    # here, where the crash log has already been waited on, and the RETRY POLICY
    # is the caller's. Cleared per run so a previous lane's crash cannot be read
    # as this one's.
    $script:LastLaneCompilerCrash = $null
    # Cleared per run for the same reason (T815): a previous lane's wedge
    # replayed under THIS lane's verdict is worse than no diagnostic at all.
    $script:LastLaneDiagnostic = @()

    if ($RawCommand) {
        # Self-test: the same watchdog loop over a synthetic command, so the
        # detector is exercised without waiting on a real 30-minute wedge.
        # It carries the same build environment as a real lane, because the
        # harnesses that drive builds through `-Command` (crash-databreak,
        # floor-lane-compiler-crash) really are running builds, and covering a
        # build under a different environment than the one it ships with is a
        # gap the next full C: would find (T1431).
        $cmd = "set `"TMP=$buildTemp`" && set `"TEMP=$buildTemp`" && $RawCommand > `"$log`" 2>&1"
        Write-Host "LANE $Name run $Iteration/$Repeat : $RawCommand"
    }
    else {
        $buildArgs = Get-LaneBuildArgs -Name $Name -OverrideFilter $OverrideFilter

        # `set "VAR=value"` -- the quotes are load-bearing: without them cmd folds
        # the space before && into the value and the link step then fails on a path
        # with a stray space, which names neither the variable nor the cause.
        $cmd = "set `"ZIG_GLOBAL_CACHE_DIR=$cacheDir`" && set `"TMP=$buildTemp`" && set `"TEMP=$buildTemp`" && cd /d `"$Repo`" && zig build $buildArgs > `"$log`" 2>&1"
        Write-Host "LANE $Name run $Iteration/$Repeat : zig build $buildArgs"
    }
    Write-Host "  log: $log"

    # Where THIS run builds, which is the only thing that separates it from a
    # concurrent run of the same lane: the test binaries it leaks (T1648) and
    # the WebView2 hosts those binaries own (T1649) are both identified by it.
    # Derived here, before the lane starts, because the pre-lane settle below
    # needs it too -- a wait that counted another run's live browser tree would
    # burn its whole deadline and then report a teardown that never happened.
    $laneRoots = @(Get-LaneBuildRoot -Command $cmd -RepoPath $Repo)

    # Do not start into the previous lane's teardown (T592). Two of these lanes
    # stand up a REAL WebView2 environment, `-Lane all` starts the next one the
    # instant the previous exits, and asking for an environment while the old
    # browser tree is still unwinding answers hr=0x80004005 -- which the
    # host-floor test reported as a failure three times, each costing a turn.
    # The sweep at the end of the previous lane already waits; this is the same
    # wait asked for whatever ran BEFORE this process (a hand-run acceptance
    # script, a lane from another invocation), and it is free when there is
    # nothing to wait for.
    #
    # `-IncludeAppTeardown` is the half that was missing (T678): an acceptance
    # script opens VIEWER panes in a repo build and kills it on the way out, and
    # that browser tree carries none of the test-lane markers -- so the wait
    # above saw "nothing to settle" in exactly the case it was written for, and
    # the host-floor test timed out behind it. Only an ORPHANED debug-profile
    # tree counts, so a dev Ghoztty left open costs nothing and the user's own
    # release terminal is never even looked at.
    if (-not $NoSweep) {
        $settle = Wait-WebViewLaneSettle -ExeNames $TEST_EXE_NAMES -TimeoutSeconds $WebViewSettleSeconds -IncludeAppTeardown -Roots $laneRoots
        $settleLine = Format-WebViewSettle -Settle $settle
        if ($settleLine) { Write-Host "  $settleLine" }
    }

    # Which test binaries were ALREADY running, and from when. Anything holding
    # one of those names afterwards that is not on this list, and started after
    # this moment, is this lane's leak and nobody else's (T837).
    $preTestPids = @(Get-LaneTestProcess -ExeNames $TEST_EXE_NAMES | ForEach-Object { $_.ProcessId })
    $laneStart = Get-Date
    # The test binaries this lane's tree actually ran, pid -> creation time
    # (T1432): how the lane recognises its own binary in the sweep ledger even
    # when it cannot say where it built.
    $seenTestPids = @{}
    $testNameSet = @{}
    foreach ($n in $TEST_EXE_NAMES) { if ($n) { $testNameSet[$n.ToLowerInvariant()] = $true } }

    # On a background desktop, not the user's (T1813): every process the lane
    # starts inherits it, so a test that shows a window shows it THERE. The
    # 2026-10-10 baseline was 12 test windows on the user's screen per win32
    # run, over a fullscreen game. Start-LaneProcess caches the handle (without
    # it $proc.ExitCode reads empty after the child exits, which is how gating
    # on exit codes fabricates failures).
    $script:LastLaneExitCode = $null
    # A build slot for the whole lane run (T2944): a timing run on the box waits
    # for this compile to finish, and this waits while a timing run measures.
    $buildSlot = Enter-BuildSlot -Label "floor-lane $Name ($(Split-Path -Leaf $Repo))"
    $proc = Start-LaneProcess -CommandLine ('cmd.exe /c ' + $cmd)
    $rootPid = $proc.Id
    # Windows this lane's tree showed on the INPUT desktop, keyed by hwnd. The
    # desktop above should keep this empty by construction; this is the check
    # that says so, and it turns a regression into a red lane (T1813).
    $inputWindows = [ordered]@{}
    $inputLookFailed = $false

    $started = Get-Date
    $selfSpawnNoted = $false
    $lastCpu = [uint64]0
    $lastLogLen = [int64]0
    $lastProgress = Get-Date
    # Per-pid CPU high-water marks, so the progress signal cannot move for any
    # reason but work (T848). See Get-TreeCpu's -State.
    $cpuState = @{}
    # Seconds inside the current no-progress window during which the box could
    # not be sampled at all. A wedge verdict is "I watched and saw nothing"; time
    # spent unable to watch is not evidence of either answer, so it is subtracted
    # rather than counted (T848).
    $blindSeconds = 0
    $blindNoted = $false
    $sampleNo = 0
    $result = $null

    # The watchdog's own contract (T982): this lane ALWAYS ends with a verdict.
    # An unexpected error in here used to escape Invoke-Lane under
    # $ErrorActionPreference='Stop', which killed the whole -Lane all run before
    # the summary line, skipped the lanes behind it, and left the lane's build
    # tree running under a pid nobody was tracking any more. A watchdog that can
    # die on its own instrumentation turns the standing gate into a coin flip on
    # a loaded box, so the error is reported loudly and charged to THIS lane.
    try {
        while ($true) {
            Start-Sleep -Seconds ([math]::Max(1, $SampleSeconds))

            if ($proc.HasExited) {
                # Kept (T1824): the full code is what tells a kill from a crash
                # from zig's ordinary exit 1 when the log names no test.
                $script:LastLaneExitCode = $proc.ExitCode
                $result = if ($proc.ExitCode -eq 0) { 'PASS' } else { 'FAIL' }
                break
            }

            $elapsed = [int]((Get-Date) - $started).TotalSeconds
            $snapshot = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue
            # Fault injection for the acceptance harness: the only way to stage an
            # unexpected watchdog error deterministically, since the real ones are
            # rare races. Never set outside test\win32\floor-lane-leak-sweep.ps1.
            if ($env:GHOZTTY_FLOOR_LANE_FAULT) {
                throw "injected watchdog fault (GHOZTTY_FLOOR_LANE_FAULT=$($env:GHOZTTY_FLOOR_LANE_FAULT))"
            }
            # The other fault injection, for the same reason (T848): a short CIM
            # sample is a load artifact nobody can schedule, so the only way to
            # prove the watchdog survives one is to stage it. N means "every Nth
            # sample comes back empty". Never set outside
            # test\win32\floor-lane-stall-sampling.ps1.
            $sampleNo++
            if ($env:GHOZTTY_FLOOR_LANE_BLIND_EVERY) {
                $every = [int]$env:GHOZTTY_FLOOR_LANE_BLIND_EVERY
                if ($every -gt 0 -and ($sampleNo % $every) -eq 0) { $snapshot = @() }
            }
            # @() is load-bearing: an empty sample unrolls to $null, and every
            # consumer below then sees a null tree (T982).
            $tree = @(Get-ProcessTree -RootPid $rootPid -Snapshot $snapshot)
            # A sample that saw nothing is not a sample (T848). The root is still
            # alive -- `HasExited` was checked at the top of this iteration -- so
            # an empty tree means the CIM query came back short, and the honest
            # thing to do with it is nothing at all: no progress, and no stall
            # time charged for the interval either.
            $blind = ($tree.Count -eq 0)
            if ($blind) {
                $blindSeconds += [math]::Max(1, $SampleSeconds)
                if (-not $blindNoted) {
                    Write-Host "  LANE BLIND SAMPLE: the process snapshot came back empty while the lane is still running; not counting it as progress or as stall time (T848)"
                    $blindNoted = $true
                }
            }
            else {
                foreach ($tp in $tree) {
                    if ($tp.Name -and $testNameSet.ContainsKey(([string]$tp.Name).ToLowerInvariant())) {
                        $seenTestPids[[int]$tp.ProcessId] = $tp.CreationDate
                    }
                }
                # A test binary under a test binary is the code under test spawning its
                # own image, not a step of this lane -- so its CPU is not progress (T933).
                $selfSpawned = @(Get-SelfSpawnedTestPids -Tree $tree -ExeNames $TEST_EXE_NAMES)
                if ($selfSpawned.Count -gt 0 -and -not $selfSpawnNoted) {
                    Write-Host ("  LANE SELF-SPAWN: {0} process(es) in this lane's tree are a test binary launched by a test binary; their CPU is NOT counted as progress (T933)" -f $selfSpawned.Count)
                    $selfSpawnNoted = $true
                }
                $cpu = Get-TreeCpu -Tree $tree -IgnorePids $selfSpawned -State $cpuState
                # GHOZTTY_FLOOR_LANE_WINDOW_DESKTOP points the check at a named
                # desktop instead of the input one. Never set outside
                # test\win32\floor-lane-desktop.ps1, which needs to plant a window
                # the check must catch WITHOUT putting one on the user's screen.
                $look = Get-LaneInputDesktopWindow -ProcessId @($tree | ForEach-Object { [int]$_.ProcessId }) `
                    -DesktopName $env:GHOZTTY_FLOOR_LANE_WINDOW_DESKTOP
                if ($look.Looked) { foreach ($w in $look.Windows) { if (-not $inputWindows.Contains($w)) { $inputWindows[$w] = Get-Date } } }
                elseif (-not $inputLookFailed) {
                    # A locked workstation refuses the input desktop: nothing on it
                    # can reach anybody, and "could not look" is said, not scored.
                    Write-Host "  LANE INPUT DESKTOP UNREADABLE ($($look.Error)); the window check is blind for this run (T1813)"
                    $inputLookFailed = $true
                }
                $logLen = 0
                if (Test-Path $log) { $logLen = (Get-Item $log).Length }

                # GREATER, not different (T848). Both numbers are monotonic by
                # construction -- cumulative CPU, and a log that is only appended to
                # -- so a drop is a measurement artifact and reading it as progress
                # is what let a wedged lane look busy forever.
                if ($cpu -gt $lastCpu -or $logLen -gt $lastLogLen) {
                    $lastProgress = Get-Date
                    $lastCpu = $cpu
                    $lastLogLen = $logLen
                    $blindSeconds = 0
                }
            }

            $stalledFor = [int]((Get-Date) - $lastProgress).TotalSeconds - $blindSeconds
            if ($stalledFor -lt 0) { $stalledFor = 0 }

            # The wall-clock cap is checked on EVERY iteration, blind ones
            # included: a box that cannot be sampled at all must still not hold
            # a lane open forever. Its diagnostic re-samples, since the tree this
            # iteration saw is the empty one.
            if ($elapsed -ge $TimeoutSeconds) {
                if ($blind) {
                    $tree = @(Get-ProcessTree -RootPid $rootPid `
                            -Snapshot (Get-CimInstance Win32_Process -ErrorAction SilentlyContinue))
                }
                Write-Diagnostic -Reason 'WALL-CLOCK CAP' -Tree $tree -LogPath $log -ElapsedSeconds $elapsed -LaneName $Name
                Stop-Tree -Tree $tree
                try { Stop-Process -Id $rootPid -Force -ErrorAction Stop } catch {}
                $result = 'TIMEOUT'
                break
            }

            # A wedge is never declared off a blind iteration: the verdict says
            # "I looked and saw nothing", and this iteration did not look.
            if (-not $blind -and $stalledFor -ge $StallSeconds) {
                $blindNote = if ($blindSeconds -gt 0) { ", plus ${blindSeconds}s the box could not be sampled" } else { '' }
                Write-Diagnostic -Reason "WEDGED (no CPU and no output for ${stalledFor}s$blindNote)" `
                    -Tree $tree -LogPath $log -ElapsedSeconds $elapsed -LaneName $Name
                Stop-Tree -Tree $tree
                $result = 'STALL'
                break
            }
        }
    }
    catch {
        Write-Host ("LANE {0} WATCHDOG ERROR: {1}" -f $Name, $_.Exception.Message)
        Write-Host '  the lane could not be watched, so its result cannot be trusted: reporting FAIL and reaping its tree'
        # Re-sample rather than trusting $tree: the error may have come from the
        # sampling itself, and leaving the build running is how a killed floor
        # run poisons the next one. The reap gets its own guard, because a
        # handler that can throw is a handler that does not hold the contract --
        # the root pid is killed either way.
        try {
            $reap = @(Get-ProcessTree -RootPid $rootPid `
                    -Snapshot (Get-CimInstance Win32_Process -ErrorAction SilentlyContinue))
            Stop-Tree -Tree $reap
        }
        catch { Write-Host "  (could not walk the tree to reap it: $($_.Exception.Message))" }
        try { Stop-Process -Id $rootPid -Force -ErrorAction Stop } catch {}
        if (-not $result) { $result = 'FAIL' }
    }

    $elapsed = [int]((Get-Date) - $started).TotalSeconds

    # Did some OTHER run's leak sweep kill a binary this lane was running
    # (T1432)? Asked before this run's own sweep below, whose kills all come
    # after the verdict and so can never be what turned it red. On 2026-09-07
    # the answer sat in another run's output and this lane printed a bare
    # exit 255.
    $sweptBy = @()
    if ($result -eq 'FAIL') {
        $sweptBy = @(Get-LaneSweepVictim -Since $started -Roots $laneRoots -Seen $seenTestPids)
    }

    # The leaked test binaries go FIRST: they own the WebView2 hosts the next
    # sweep looks for, and a host whose owner is already dead is the case that
    # sweep (and its profile-directory cleanup) handles cleanly. Detection runs
    # even under -NoSweep -- the count is the point of T837, the killing is the
    # cleanup -- and the stack is taken before the kill, because cleanup that
    # destroys the evidence guarantees the leak is still unexplained next time.
    #
    # ...and only binaries THIS run built (T1648). The idle soak daemon runs
    # lanes concurrently with a turn on purpose, so "a matching name that was
    # not running when I started" now names the other run's test binary as
    # often as a real leak -- and killing it reads, at the far end, as an
    # unexplained exit 255 in the middle of somebody's floor.
    $leakCandidates = @(Get-LeakedLaneProcess -ExeNames $TEST_EXE_NAMES `
            -ExcludePids $preTestPids -Since $laneStart)
    # Scoped to the SHARED names only: an -ExtraTestExeNames fixture is private
    # to the harness that named it and lives wherever that harness put it, so
    # scoping it by build root would disarm the count it was passed in to make.
    $split = Split-LaneLeakByRoot -Candidates $leakCandidates -Roots $laneRoots `
        -Names $script:CRASHDIAG_TEST_EXES
    foreach ($f in @($split.Foreign)) {
        Write-Host ("  LANE LEAK IGNORED: {0} pid={1} is not this run's ({2}); left alone (T1648)" -f `
                $f.Name, $f.ProcessId, $(if ($f.ExecutablePath) { $f.ExecutablePath } else { 'image path unreadable' }))
    }
    $leakedProcs = @($split.Mine)
    $leakedTests = 0
    if ($leakedProcs.Count -gt 0) {
        $leakReport = Invoke-LaneLeakSweep -Leaked $leakedProcs -CdbPath (Get-CdbPath) `
            -OutDir (Join-Path $Repo '.dumps') -NoStack:$NoCatch -NoKill:$NoSweep `
            -Sweeper ("floor-lane {0} run {1}, {2}" -f $Name, $Iteration, $Repo)
        $leakedTests = $leakReport.Found
    }

    $leaked = 0
    if (-not $NoSweep) { $leaked = Invoke-WebViewSweep -Roots $laneRoots }

    $tail = ''
    if (Test-Path $log) {
        $lines = @(Get-Content $log -ErrorAction SilentlyContinue)
        if ($lines.Count -gt 0) { $tail = $lines[-1] }
        # A clipboard skip for the unexplained wedge (`holder=held_unnamed`,
        # T2346) is the moment to look at who holds it (T2719). Diagnostic
        # only: it never touches the verdict, and prints nothing on a clean log.
        $wedgeCapture = Join-Path $PSScriptRoot 'clipboard-wedge-capture.ps1'
        if (Test-Path $wedgeCapture) {
            try { & $wedgeCapture scan -LogPath $log 6>&1 | ForEach-Object { Write-Host "  lane ${Name}: $_" } } catch {}
        }
    }

    # The verdict line is written AFTER the failure evidence below (T955), not
    # before it: the crash diagnostics are what decide between FAIL and CRASH,
    # and a line printed ahead of them could only ever say FAIL.
    if ($result -eq 'FAIL' -and (Test-Path $log)) {
        # Every line says which lane wrote it (T776). The T776 report spent its
        # evidence arguing about whether the visible errors belonged to the lane
        # the summary had scored red; an unattributed console line cannot answer
        # that, and these come from THIS lane's log by construction.
        Write-Host "-- errors (lane $Name, log $log) --"
        # T3830: lead with the tests the runner itself blamed; zig's `while
        # executing test` line below them names the last test started, not the
        # failing one, and is labelled so.
        $laneLines = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
        foreach ($ft in (Format-LaneFailedTestLines -Tests @(Get-LaneFailedTests -Lines $laneLines))) {
            Write-Host "  lane ${Name}: $ft"
        }
        Select-String -Path $log -Pattern 'error:' -ErrorAction SilentlyContinue |
            Select-Object -First 15 | ForEach-Object { Write-Host "  lane ${Name}: $(Format-LaneErrorLine -Line $_.Line)" }
        Write-Host "  lane ${Name}: the lane process ended with $(Format-ProcessExitCode -Code $script:LastLaneExitCode)"
        # A lane can fail with nothing but "exited with error code 5" -- which is
        # a CRASHED child, not a silent compiler (T444). Decode the code and name
        # the process that died, so a red lane is never a bare number.
        $null = Write-CrashDiagnostic -Since $started -LogPath $log

        # ...and then ACT on which process it named (T451). Write-CrashDiagnostic
        # has already polled for the Application Error record, so by here the
        # window's crashes are readable without waiting again. A crash in zig.exe
        # is a toolchain fault, and the caller retries the lane once on it; a
        # crash in one of OURS vetoes that, because relabelling it would erase
        # the evidence the T443 crash hunt exists to collect.
        $script:LastLaneCompilerCrash = Get-CompilerCrashVerdict `
            -Crashes @(Get-ProcessCrashEvent -Since $started) -TestExeNames $TEST_EXE_NAMES

        # T444 names the crashed process and its fault offset. That is a
        # suspect, not a stack -- and Zig's segfault handler cannot supply one
        # here, because it dies in a recursive panic while walking the stack.
        # So re-run the binary that died under cdb: first-chance, every thread,
        # full dump. The thread that corrupted memory is usually not the thread
        # that faulted, which is the whole reason this is worth the minutes.
        if (-not $NoCatch) { Invoke-LaneCrashCatch -Since $started -LaneLog $log }

        # ...and SAY it (T955). Everything above already knew a test binary
        # died, and the verdict word still read FAIL - the same word as a wrong
        # answer - so `none#1=FAIL` was what got pasted into task files while
        # the block naming the dead process sat in the scrollback. The test is
        # the soak's (T877), so the two instruments cannot disagree about one
        # run. A crashed COMPILER stays FAIL: that verdict is T451's, and its
        # retry policy keys on the word.
        if (Test-LaneTestBinaryCrash -Since $started -LogPath $log `
                -CompilerCrash $script:LastLaneCompilerCrash -ExeNames $TEST_EXE_NAMES) {
            $result = 'CRASH'
        }
    }
    # A binary another run's sweep killed is neither a wrong answer nor a
    # crash (T1432): the run stopped being a measurement at the kill. A third
    # word, on the same exit code 1 as FAIL and CRASH (T955's compatibility
    # rule), so every caller still reads it as red - just not as YOUR bug.
    if ($sweptBy.Count -gt 0 -and $result -in 'FAIL', 'CRASH') {
        foreach ($v in $sweptBy) {
            foreach ($l in (Format-LaneSweepVictim -Victim $v -LaneName $Name)) { Write-Host $l }
        }
        $result = 'SWEPT'
    }
    # A window on the user's screen is a red lane whatever the tests said
    # (T1813): the user directive is that automation never reaches their
    # screen, and a green lane over a window that did is the silent version.
    if ($inputWindows.Count -gt 0) {
        Write-Host "LANE $Name SHOWED $($inputWindows.Count) WINDOW(S) ON THE USER'S DESKTOP (T1813) - the lane must run on its own desktop:"
        foreach ($w in $inputWindows.Keys) { Write-Host "  input-desktop window: $w" }
        if ($result -eq 'PASS') { $result = 'FAIL' }
    }
    $desktopNote = if ($proc.LaneDesktop) { "desktop: $($proc.LaneDesktop)" } else { 'desktop: INPUT (fallback)' }
    Exit-BuildSlot $buildSlot
    Write-Host "LANE $Name $result in ${elapsed}s (leaked webview hosts swept: $leaked; leaked test binaries: $leakedTests; $desktopNote) | $tail"
    return $result
}

# --------------------------------------------- compiler-crash retry (T451)

<#
.SYNOPSIS
Report a lane that died because zig.exe crashed, and re-run it once.

.DESCRIPTION
The retry POLICY, kept apart from the classifier in lib\CompilerCrash.ps1 so
the decision can be tested against planted crash records without running a
lane. It reads the verdict Invoke-Lane left in $script:LastLaneCompilerCrash,
which is why every caller gets the same behaviour whether it came through the
lane loop or through -Command.

The budget is one retry per lane per invocation, exactly like the cache heal:
a compiler that crashes twice over the same code is no longer distinguishable
from code that does not compile, and a wrapper that retries forever cannot
report anything.

.OUTPUTS
@{ Result = <verdict after the policy>; Retried = <bool>; Note = <summary tag> }
#>
function Invoke-CompilerCrashPolicy {
    param(
        [string]$Name,
        [string]$Result,
        [bool]$AlreadyRetried,
        [Parameter(Mandatory)][scriptblock]$Rerun
    )

    $out = @{ Result = $Result; Retried = $AlreadyRetried; Note = '' }
    $cc = $script:LastLaneCompilerCrash
    if ($Result -ne 'FAIL' -or -not $cc -or -not $cc.IsCompilerCrash) { return $out }

    foreach ($line in @(Format-CompilerCrashReport -Verdict $cc -LaneName $Name -WillRetry (-not $AlreadyRetried))) {
        Write-Host $line
    }
    if ($AlreadyRetried) {
        $out.Note = ' [compiler crashed again; retry budget spent]'
        return $out
    }

    $out.Retried = $true
    $out.Result = & $Rerun
    # The re-run has its own verdict, so say whether the toolchain died AGAIN
    # rather than letting a second identical crash read as a code failure.
    $again = $script:LastLaneCompilerCrash
    if ($out.Result -eq 'PASS') {
        $out.Note = ' [compiler crashed; passed on retry]'
    }
    elseif ($again -and $again.IsCompilerCrash) {
        foreach ($line in @(Format-CompilerCrashReport -Verdict $again -LaneName $Name -WillRetry $false)) {
            Write-Host $line
        }
        $out.Note = ' [compiler crashed twice; retry budget spent]'
    }
    else {
        $out.Note = ' [compiler crashed; still red on retry]'
    }
    return $out
}

<#
.SYNOPSIS
Heals a torn cache entry a red run blamed, and re-runs once.

.DESCRIPTION
The T494 policy, lifted out of the lane loop so `-Command` mode runs it too
(T1436). It lived inline in the loop, which meant the only mode a test can
fixture -- `-Command`, which drives a real process through the wrapper -- was
the one mode that could not demonstrate a heal end to end. The rules are
unchanged: at most ONE heal per lane per invocation, and the re-run's verdict
is final, so a genuine failure simply fails again.
#>
function Invoke-CacheHealPolicy {
    param(
        [string]$Name,
        [string]$Result,
        [bool]$AlreadyHealed,
        [string]$LogPath,
        [string]$RepoPath,
        [string]$GlobalCacheDir,
        [Parameter(Mandatory)][scriptblock]$Rerun
    )

    $out = @{ Result = $Result; Healed = $AlreadyHealed }
    if ($Result -ne 'FAIL' -or $AlreadyHealed -or -not $LogPath) { return $out }

    # The detect/corroborate/heal half is shared with every other build path
    # since T998 (scripts\lib\CacheHeal.ps1); what stays here is the lane's
    # retry policy.
    $blamed = Invoke-TornCacheRepair -LogPath $LogPath -RepoPath $RepoPath `
        -GlobalCacheDir $GlobalCacheDir -Label "LANE $Name"
    if ($blamed -eq 0) { return $out }

    $out.Healed = $true
    $out.Result = & $Rerun
    return $out
}

# ------------------------------------------------- solo confirm pass (T1170)

<#
.SYNOPSIS
Re-runs a red lane narrowed to the tests it blamed, and says whether they
reproduce on their own.

.DESCRIPTION
The T1137 rule, applied to lanes instead of to the acceptance suite. A lane
that is red because 5000+ tests and a live WebView2 were competing for the box
is NOT the same event as a lane that is red because the code is broken, and
until this ran every turn had to discover the difference by hand - which is
what T1170 cost. The verdict is unchanged either way: red is still red and the
exit code is still non-zero. What changes is that the answer is IN the run.
#>
function Invoke-SoloConfirm {
    param([string]$Name, [string]$LogPath, [int]$MaxTests = 3)

    $names = @(Get-FailedTestName -LogPath $LogPath)
    if ($names.Count -eq 0) {
        # T1824: say how the lane ended, since that is the one fact left that
        # can tell a kill from a crash from zig's ordinary exit 1.
        $how = Format-ProcessExitCode -Code $script:LastLaneExitCode
        Write-Host "  solo confirm: skipped - the log names no failing test (a build error, a crash, or a shape this parser does not know); the lane ended with $how"
        return "unknown: no test named in the log; ended with $how"
    }
    if ($names.Count -gt $MaxTests) {
        Write-Host "  solo confirm: skipped - $($names.Count) tests failed, which is a lane-wide break rather than one slow wait"
        return "unknown: $($names.Count) tests failed"
    }

    Write-Host "  solo confirm: re-running $($names.Count) failing test(s) alone -> $($names -join ' | ')"
    $laneLogBefore = $script:LastLaneLog
    $r = Invoke-Lane -Name $Name -Iteration 1 -OverrideFilter $names
    $soloLog = $script:LastLaneLog
    # The FIRST log is the evidence; the caller's cache-heal check reads
    # $script:LastLaneLog and must not be handed the confirm run's.
    $script:LastLaneLog = $laneLogBefore

    if ($r -eq 'PASS') {
        Write-Host ""
        Write-Host "LANE $Name FAILED UNDER LOAD, PASSES ALONE - not reproduced on its own."
        Write-Host "  This is a harness/timing failure, not a defect in the code under test."
        Write-Host "  failing test(s): $($names -join ' | ')"
        Write-Host "  loaded run: $laneLogBefore"
        Write-Host "  solo run:   $soloLog"
        Write-Host "  The lane is still RED and this run still exits non-zero: 'passes alone' is"
        Write-Host "  a diagnosis, not a pass. File it as a harness defect, not as broken code."
        return (Get-SoloVerdictNote -SoloResult $r)
    }
    # T1448: a narrowed run that matched no test fails on the T631 guard without
    # running anything. That is "could not narrow", never "reproduced".
    if (Test-FilterMatchedNothing -LogPath $soloLog) {
        Write-Host "  solo confirm: could not narrow - -Dtest-filter matched none of the named tests, so nothing re-ran and nothing was reproduced. The loaded run's verdict stands undiagnosed. ($soloLog)"
        return (Get-SoloVerdictNote -SoloResult $r -FilterMatchedNothing)
    }
    Write-Host "  solo confirm: $r alone - REPRODUCED. This is the code, not the box. ($soloLog)"
    return (Get-SoloVerdictNote -SoloResult $r)
}

function Invoke-LaneCrashCatch {
    <#
    .SYNOPSIS
        Capture a stack for whichever of OUR test binaries just crashed.
    .DESCRIPTION
        Deliberately narrow: it only fires when the Windows Application log
        recorded a crash in a binary this repo builds. A lane that failed on a
        compile error, or one where the compiler itself died (T451), gets
        nothing and costs nothing.
    #>
    param([Parameter(Mandatory)][datetime]$Since, [string]$LaneLog)

    $cdb = Get-CdbPath
    if (-not $cdb) {
        Write-Host '-- crash stack --'
        Write-Host '  no cdb.exe found, so no stack was captured (scripts\crash-catch.ps1 explains where it is looked for)'
        return
    }
    $ours = @(Get-ProcessCrashEvent -Since $Since | Where-Object { $TEST_EXE_NAMES -contains $_.App })
    if ($ours.Count -eq 0) { return }

    $name = $ours[0].App
    # The lane log names the exact binary zig was running; newest-by-write-time
    # is only the fallback, and it can point at the other lane's copy of the
    # same exe name.
    $exe = $null
    if ($LaneLog) { $exe = Get-FailingTestBinaryFromLog -LogPath $LaneLog -Repo $Repo }
    if ($exe -and ((Split-Path -Leaf $exe) -ne $name)) { $exe = $null }
    if (-not $exe) { $exe = Get-NewestBuiltBinary -Name $name -Repo $Repo }
    if (-not $exe) {
        Write-Host "-- crash stack --"
        Write-Host "  $name crashed but no built copy was found under $Repo\.zig-cache\o"
        return
    }
    # FIRST, the crash that actually happened. Windows wrote a dump of it at
    # the moment it died (WER LocalDumps), so the stack is already on disk --
    # every thread, source lines, seconds to read, and no reproduction needed.
    # The re-run below can only ever describe a DIFFERENT crash, and only when
    # the bug obliges by happening twice (T460).
    # The Application Error event has already been logged by the time we get
    # here, so WER has finished writing; 10s is slack, not a poll budget.
    $dump = Find-WerCrashDump -ExeNames @($name) -Since $Since -WaitSeconds 10
    if ($dump) {
        Write-Host "-- reading the dump Windows wrote when $name died (no re-run) --"
        try {
            $sym = Split-Path -Parent $exe
            $r = Invoke-CrashDumpAnalysis -DumpPath $dump.FullName -SymbolPath $sym `
                -Repo $Repo -LaneLog $LaneLog
            if (Write-CrashDumpStack -Result $r) { return }
            Write-Host '  that dump carried no exception, so the re-run below is the fallback'
        }
        catch {
            Write-Host "  reading the dump failed: $($_.Exception.Message)"
        }
    }
    else {
        Write-Host "-- no dump was written when $name died --"
        $null = Write-WerArmedStatus -ExeNames @($name)
    }

    Write-Host "-- capturing a stack for $name under cdb (up to $CatchAttempts attempt(s); -NoCatch to skip) --"
    try {
        $r = Invoke-CrashCatch -Exe $exe -Attempts $CatchAttempts `
            -TimeoutSeconds $CatchTimeoutSeconds -Repo $Repo
        $null = Write-CrashStack -Result $r
    }
    catch {
        Write-Host "  crash-catch failed: $($_.Exception.Message)"
    }
}

# ------------------------------------------------ parallel floor (T1959)

function Get-FakeLaneCommand {
    <#
    .SYNOPSIS
        A planted command to run IN PLACE of one zig lane, or $null.
    .DESCRIPTION
        GHOZTTY_FLOOR_LANE_FAKE is a JSON object, lane name -> command line,
        e.g. {"none":"exit /b 1","win32":"waitfor /t 600 Never"}. A named lane
        runs that command under the whole watchdog instead of `zig build`, so
        the parallel scheduler's verdicts (a red lane fails the set, a wedge is
        STALL, two lanes really overlap) can be proved in seconds rather than a
        floor's worth of compiling. Never set outside
        test\win32\floor-lane-parallel.ps1.
    #>
    param([string]$Name)
    if (-not $env:GHOZTTY_FLOOR_LANE_FAKE) { return $null }
    try { $map = $env:GHOZTTY_FLOOR_LANE_FAKE | ConvertFrom-Json } catch { return $null }
    $p = $map.PSObject.Properties[$Name]
    if ($p -and $p.Value) { return [string]$p.Value }
    return $null
}

function Get-ParallelChildArgs {
    # Everything a child needs to judge its lane exactly the way this process
    # would have. The preflights are switched OFF in the child on purpose: this
    # process already ran them, and the commit gate in particular would refuse a
    # second lane for memory the FIRST lane is legitimately using.
    param([string]$Name, [bool]$Concurrent, [int]$Jobs)
    $a = "-Lane $Name -Isolated -Repo `"$Repo`" -CacheDir `"$cacheDir`"" +
    " -TimeoutSeconds $TimeoutSeconds -StallSeconds $StallSeconds -SampleSeconds $SampleSeconds" +
    " -Repeat $Repeat -CatchAttempts $CatchAttempts -CatchTimeoutSeconds $CatchTimeoutSeconds" +
    " -WebViewSettleSeconds $WebViewSettleSeconds -MinFreeGB 0 -MinCommitFreeGB 0 -WarnCommitFreeGB 0"
    if ($Filter) { $a += " -Filter `"$Filter`"" }
    if ($Seed) { $a += " -Seed $Seed" }
    if ($NoSweep) { $a += ' -NoSweep' }
    if ($NoCatch) { $a += ' -NoCatch' }
    if ($NoSoloConfirm) { $a += ' -NoSoloConfirm' }
    if ($Concurrent) { $a += ' -Concurrent' }
    if ($Jobs -gt 0) { $a += " -ZigJobs $Jobs" }
    return $a
}

function Start-ParallelChild {
    # One child run of this script for one lane, hidden, its console to a file.
    param([string]$Name, [string]$Tag, [bool]$Concurrent, [int]$Jobs)
    $log = Join-Path $env:TEMP ("floor-lane-parallel-{0}-{1}-{2}.log" -f $Name, $Tag, (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $env:WINDIR 'System32\cmd.exe'
    # /s: strip exactly the outer quotes and keep the rest verbatim.
    $psi.Arguments = "/d /s /c `"powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $(Get-ParallelChildArgs -Name $Name -Concurrent $Concurrent -Jobs $Jobs) > `"$log`" 2>&1`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    # Cache the handle now: without it ExitCode reads empty once the child has
    # exited (memory: ps-startprocess-exitcode-trap).
    $null = $p.Handle
    return [pscustomobject]@{ Proc = $p; Log = $log; Start = Get-Date; Weight = 0 }
}

function Wait-ParallelChild {
    # Poll one running child. Returns $null while it runs, else its outcome.
    param($Child, [int]$CapSeconds)
    $secs = [int]((Get-Date) - $Child.Start).TotalSeconds
    if ($Child.Proc.HasExited) {
        $Child.Proc.WaitForExit()
        return [pscustomobject]@{ Code = $Child.Proc.ExitCode; Log = $Child.Log; Seconds = $secs; Killed = $false }
    }
    if ($secs -ge $CapSeconds) {
        Write-Host ("  the child running {0} went past {1}s - killing its tree" -f $Child.Log, $CapSeconds)
        & taskkill.exe /PID $Child.Proc.Id /T /F 2>&1 | Out-Null
        return [pscustomobject]@{ Code = $EXIT_TIMEOUT; Log = $Child.Log; Seconds = $secs; Killed = $true }
    }
    return $null
}

function Read-ParallelOutcome {
    # A finished child, read back: its scrollback cut up, its exit code folded
    # to the floor's set, and its summary tokens (or a token that says it died
    # before writing any).
    param([string]$Name, $Done)
    $lines = @()
    if (Test-Path -LiteralPath $Done.Log) { $lines = @(Get-Content -LiteralPath $Done.Log -ErrorAction SilentlyContinue) }
    $cut = Split-ChildFloorOutput -Lines $lines
    $code = if ($Done.Code -in 0, 1, 2, 3) { [int]$Done.Code } else { $EXIT_FAIL }
    $tokens = $cut.Tokens
    $detail = @($cut.Detail)
    if (-not $tokens) {
        # A child that died before its verdict is red whatever its exit code
        # claims, and says where its output went.
        $why = if ($Done.Killed) { 'TIMEOUT' } else { 'FAIL' }
        $tokens = "$Name#1=$why"
        $detail += "  lane ${Name}: $why - the child run ended without a FLOOR SUMMARY - $($Done.Log)"
        $floorCode = if ($Done.Killed) { $EXIT_TIMEOUT } else { $EXIT_FAIL }
        if ($code -lt $floorCode) { $code = $floorCode }
    }
    $word = [regex]::Match($tokens, '#\d+=(\w+)').Groups[1].Value
    return [pscustomobject]@{ Code = $code; Tokens = $tokens; Word = $word; Body = $cut.Body; Detail = $detail; Done = $Done }
}

function Split-ChildFloorOutput {
    <#
    .SYNOPSIS
        A child's console output, cut into the lane's own scrollback, its
        FLOOR FAILURE DETAIL lines, and its FLOOR SUMMARY tokens.
    .DESCRIPTION
        The parent reprints the bodies lane by lane and then ONE detail block
        and ONE summary line, so the tail a caller keeps under the context rule
        is the same shape a serial run ends with (T776).
    #>
    param([string[]]$Lines)
    $Lines = @($Lines)
    $sumIdx = -1
    for ($i = $Lines.Count - 1; $i -ge 0; $i--) { if ($Lines[$i] -like 'FLOOR SUMMARY:*') { $sumIdx = $i; break } }
    $detIdx = -1
    $stop = if ($sumIdx -ge 0) { $sumIdx } else { $Lines.Count }
    for ($i = $stop - 1; $i -ge 0; $i--) { if ($Lines[$i] -like '-- FLOOR FAILURE DETAIL*') { $detIdx = $i; break } }
    $bodyEnd = if ($detIdx -ge 0) { $detIdx } else { $stop }
    $body = @(); for ($i = 0; $i -lt $bodyEnd; $i++) { $body += $Lines[$i] }
    while ($body.Count -gt 0 -and -not $body[-1].Trim()) { $body = @($body | Select-Object -SkipLast 1) }
    $detail = @()
    if ($detIdx -ge 0) { for ($i = $detIdx + 1; $i -lt $stop; $i++) { if ($Lines[$i].Trim()) { $detail += $Lines[$i] } } }
    $tokens = if ($sumIdx -ge 0) { $Lines[$sumIdx].Substring('FLOOR SUMMARY:'.Length).Trim() } else { '' }
    return [pscustomobject]@{ Body = $body; Detail = $detail; Tokens = $tokens }
}

function Invoke-ParallelFloor {
    <#
    .SYNOPSIS
        Run a multi-lane set side by side and return the floor's exit code.
    .DESCRIPTION
        T1959. Each lane is a CHILD run of this script with `-Isolated`: its own
        watchdog, crash policies, cache heal and solo confirm, all unchanged,
        and its own build root so nothing it reaps or blames can be another
        lane's (lib\BuildCache.ps1 Get-FloorLaneRoot). The set then takes the
        time of its slowest lane instead of the sum of all four.

        How many run at once is a MEMORY decision. A test lane draws about
        -LaneCommitGB of commit (T453), so lanes start in the serial order while
        the free commit measured here, less the floor's own -MinCommitFreeGB,
        still covers them; a lane that does not fit waits for one to finish.
        With nothing running, the next lane always starts, so a tight box
        degrades to the serial floor rather than refusing. Each side-by-side
        child also gets a share of the cores as zig's `-j`, and runs
        `-Concurrent` so its cache heal stays out of the shared global cache.

        A lane that is not green side by side is RE-RUN ALONE once the others
        are done, with the whole box and nothing beside it, and that run's
        verdict is the lane's verdict. The first cold run of this scheduler is
        why: four lanes compiling the same C dependencies at once failed on
        SystemResources, which is the box and not the code. The re-run keeps
        that from reading as red code, and the token says it happened
        (`[side by side: FAIL]`), so contention is reported rather than
        hidden. A genuine red is simply red twice.

        The verdict has the serial shape: each lane's scrollback, ONE failure
        detail block, ONE FLOOR SUMMARY, and the worst exit code (STALL and
        TIMEOUT outrank FAIL exactly as they do serially).
    #>
    param([string[]]$Lanes)

    $commit = Get-SystemCommit
    $freeGB = if ($commit) { [math]::Round($commit.LimitGB - $commit.CommittedGB, 1) } else { $null }
    $budget = if ($null -ne $freeGB) { $freeGB - [math]::Max(0, $MinCommitFreeGB) } else { [double]::MaxValue }
    $budgetText = if ($null -ne $freeGB) { "{0:N1} GB of {1:N1} GB free commit" -f $budget, $freeGB } else { 'commit unreadable, no limit' }
    # `lib` is one library compile and finishes in seconds once warm; the share
    # is split between the lanes that actually hold the box.
    $heavy = [math]::Max(1, @($Lanes | Where-Object { $_ -ne 'lib' }).Count)
    $jobs = if ($ZigJobs -gt 0) { $ZigJobs } else { [math]::Max(2, [int][math]::Ceiling([Environment]::ProcessorCount / $heavy)) }
    Write-Host "FLOOR PARALLEL: $($Lanes -join ', ') side by side, -j$jobs each; budget $budgetText at $LaneCommitGB GB a lane (T1959)"

    # The parent's own cap: a child enforces -TimeoutSeconds per run itself, and
    # may legitimately re-run once for a compiler crash, once for a cache heal
    # and once narrowed for a solo confirm. This only catches a CHILD that hangs.
    $capSeconds = ($TimeoutSeconds * 3 + 900) * [math]::Max(1, $Repeat)

    $pending = New-Object System.Collections.Generic.List[string]
    foreach ($l in $Lanes) { $pending.Add($l) }
    $running = @{}
    $first = @{}
    # T2191: the build inputs each lane's side-by-side run started from.
    $sideSource = @{}
    $peak = 0
    $wallStart = Get-Date

    while ($pending.Count -gt 0 -or $running.Count -gt 0) {
        while ($pending.Count -gt 0) {
            $l = $pending[0]
            $w = if ($l -eq 'lib') { $LaneCommitGB / 4 } else { $LaneCommitGB }
            $inUse = 0; foreach ($r in $running.Values) { $inUse += $r.Weight }
            if ($running.Count -gt 0 -and ($inUse + $w) -gt $budget) { break }
            $sideSource[$l] = Get-FloorSourceFingerprint -Repo $Repo
            $child = Start-ParallelChild -Name $l -Tag 'side' -Concurrent $true -Jobs $jobs
            $child.Weight = $w
            $running[$l] = $child
            $pending.RemoveAt(0)
            Write-Host ("  started lane {0} (pid {1}, {2} running) log: {3}" -f $l, $child.Proc.Id, $running.Count, $child.Log)
            if ($running.Count -gt $peak) { $peak = $running.Count }
        }
        Start-Sleep -Seconds 2
        foreach ($l in @($running.Keys)) {
            $d = Wait-ParallelChild -Child $running[$l] -CapSeconds $capSeconds
            if (-not $d) { continue }
            $running.Remove($l)
            $first[$l] = Read-ParallelOutcome -Name $l -Done $d
            Write-Host ("  lane {0}: {1} side by side in {2}s" -f $l, $first[$l].Word, $d.Seconds)
        }
    }
    $sideWall = [int]((Get-Date) - $wallStart).TotalSeconds

    # Anything not green side by side gets the box to itself, one at a time.
    $final = @{}
    $alone = @()
    $aloneSource = @{}
    foreach ($l in $Lanes) {
        if ($first[$l].Code -eq $EXIT_PASS) { $final[$l] = $first[$l]; continue }
        $alone += $l
        Write-Host ("  lane {0} was {1} side by side; re-running it alone, and that verdict is final" -f $l, $first[$l].Word)
        $aloneSource[$l] = Get-FloorSourceFingerprint -Repo $Repo
        $child = Start-ParallelChild -Name $l -Tag 'alone' -Concurrent $false -Jobs $ZigJobs
        $d = $null
        while (-not $d) { Start-Sleep -Seconds 2; $d = Wait-ParallelChild -Child $child -CapSeconds $capSeconds }
        $final[$l] = Read-ParallelOutcome -Name $l -Done $d
        Write-Host ("  lane {0}: {1} alone in {2}s" -f $l, $final[$l].Word, $d.Seconds)
    }
    $wall = [int]((Get-Date) - $wallStart).TotalSeconds

    $worst = $EXIT_PASS
    $tokens = @()
    $details = @()
    $laneSum = 0
    $contention = @()
    $sourceChanged = @()
    $sourceUnknown = @()
    foreach ($l in $Lanes) {
        $f = $first[$l]
        $o = $final[$l]
        $laneSum += $f.Done.Seconds
        Write-Host ''
        if ($alone -contains $l) {
            # T2191: a green solo run only clears the side-by-side red when
            # both runs built the same sources.
            $cause = Get-FloorRerunCause -SideFingerprint $sideSource[$l] -AloneFingerprint $aloneSource[$l] `
                -AlonePassed ($o.Code -eq $EXIT_PASS)
            $srcNote = ''
            if ($sideSource[$l] -and $aloneSource[$l] -and $sideSource[$l] -ne $aloneSource[$l]) {
                $srcNote = "; source changed between them ($($sideSource[$l]) -> $($aloneSource[$l]))"
            }
            Write-Host ("==== lane {0}: side by side {1} ({2}s, child log {3}); alone {4} ({5}s){6} ====" -f `
                    $l, $f.Word, $f.Done.Seconds, $f.Done.Log, $o.Word, $o.Done.Seconds, $srcNote)
            $sideNote = if ($cause -eq 'source-changed') { "$($f.Word), source changed" } else { $f.Word }
            $tokens += "$($o.Tokens) [side by side: $sideNote]"
            if ($cause -eq 'contention') { $contention += $l }
            elseif ($cause -eq 'source-changed') { $sourceChanged += $l }
            elseif ($cause -eq 'unknown') { $sourceUnknown += $l }
        }
        else {
            Write-Host ("==== lane {0} ({1}s, exit {2}, child log {3}) ====" -f $l, $f.Done.Seconds, $f.Done.Code, $f.Done.Log)
            $tokens += $o.Tokens
        }
        foreach ($b in $o.Body) { Write-Host $b }
        if ($o.Code -gt $worst) { $worst = $o.Code }
        $details += $o.Detail
    }

    if ($details.Count -gt 0) {
        Write-Host ''
        Write-Host '-- FLOOR FAILURE DETAIL (read this, not the scrollback) --'
        foreach ($x in $details) { Write-Host $x }
    }
    Write-Host ''
    if ($contention.Count -gt 0) {
        Write-Host ("FLOOR PARALLEL CONTENTION: {0} failed side by side and passed alone - the box, not the code; the side-by-side log is on its ==== line" -f ($contention -join ', '))
    }
    if ($sourceChanged.Count -gt 0) {
        Write-Host ("FLOOR PARALLEL SOURCE CHANGED: {0} failed side by side and passed alone, but the sources changed between the two runs - the solo green is the verdict for the tree as it stands; the side-by-side red may have been a real defect since fixed, not the box. Read the side-by-side log on its ==== line (T2191)" -f ($sourceChanged -join ', '))
    }
    if ($sourceUnknown.Count -gt 0) {
        Write-Host ("FLOOR PARALLEL RERUN UNEXPLAINED: {0} failed side by side and passed alone, and the sources could not be fingerprinted to tell contention from a code change. Read the side-by-side log on its ==== line (T2191)" -f ($sourceUnknown -join ', '))
    }
    Write-Host ("FLOOR PARALLEL: wall {0}s for {1}s of lanes, up to {2} at once (side by side {3}s, alone re-runs: {4})" -f `
            $wall, $laneSum, $peak, $sideWall, $(if ($alone.Count) { $alone -join ', ' } else { 'none' }))
    Write-Host "FLOOR SUMMARY: $($tokens -join ' ')"
    if ($worst -eq $EXIT_PASS) { Write-Host 'ALL LANES PASS' } else { Write-Host 'FLOOR NOT GREEN' }
    return $worst
}

# --------------------------------------------------------------------- main

$cacheDir = Resolve-CacheDir -RepoPath $Repo -Explicit $CacheDir
if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
Write-Host "FLOOR REPO=$Repo"
Write-Host "ZIG_GLOBAL_CACHE_DIR=$cacheDir"

# T1431. Zig's C/C++ compile steps (glslang, oniguruma, translate-c, helpgen)
# scratch in %TEMP%, which on this box is C: while the cache, the repo and the
# outputs are all on D:. On 2026-09-07 C: was down to 0.1 GB and every lane died
# with the same bare `error: Unexpected` T1054 chased -- on a drive nothing was
# measuring, so the pre-flight below reported a terabyte free and the failure
# still read as broken code. Set on the BUILD SHELL rather than on this process:
# `$env:TEMP` here is where `Invoke-Lane` writes its lane logs, and the
# acceptance harness finds those by path.
$buildTemp = Resolve-BuildTempDir -RepoPath $Repo
if (-not (Test-Path $buildTemp)) { New-Item -ItemType Directory -Path $buildTemp -Force | Out-Null }
Write-Host "build TMP/TEMP=$buildTemp"

if ($SelfTest) {
    # Proves the three verdicts on synthetic commands, so the detector itself is
    # covered without waiting on a real wedge. `waitfor` blocks on a named signal
    # that never arrives: a genuinely blocked wait burning no CPU, which is the
    # shape this watchdog exists to name.
    $StallSeconds = 15
    $SampleSeconds = 5
    $TimeoutSeconds = 120
    $Repeat = 1
    $failures = 0
    $cases = @(
        @{ Name = 'selftest-pass'; Cmd = 'cmd /c exit 0'; Want = 'PASS' },
        @{ Name = 'selftest-fail'; Cmd = 'cmd /c exit 7'; Want = 'FAIL' },
        @{ Name = 'selftest-wedge'; Cmd = 'waitfor /t 600 GhozttyFloorLaneNeverSignalled'; Want = 'STALL' }
    )
    foreach ($c in $cases) {
        $got = Invoke-Lane -Name $c.Name -Iteration 1 -RawCommand $c.Cmd
        if ($got -eq $c.Want) { Write-Host "  PASS $($c.Name): $got" }
        else { Write-Host "  FAIL $($c.Name): wanted $($c.Want), got $got"; $failures++ }
    }
    Write-Host ""
    if ($failures -eq 0) { Write-Host 'ALL PASS'; exit 0 }
    Write-Host "$failures FAILURE(S)"
    exit 1
}

if ($Command) {
    $r = Invoke-Lane -Name 'command' -Iteration 1 -RawCommand $Command
    # -Command gets the same compiler-crash policy the lane loop does (T451):
    # this mode is how the acceptance test drives a real crashing process
    # through the wrapper, so a policy that lived only in the loop would be
    # demonstrated only in the mode nobody can fixture.
    $policy = Invoke-CompilerCrashPolicy -Name 'command' -Result $r -AlreadyRetried $false `
        -Rerun { Invoke-Lane -Name 'command' -Iteration 1 -RawCommand $Command }
    $r = $policy.Result
    # And the cache-heal policy (T1436), for the reason the function's own
    # comment gives: this is the only mode a test can drive a real failing
    # process through, so it is the only place the heal can be demonstrated
    # end to end rather than asserted about the source.
    $heal = Invoke-CacheHealPolicy -Name 'command' -Result $r -AlreadyHealed $false `
        -LogPath $script:LastLaneLog -RepoPath $Repo -GlobalCacheDir $cacheDir `
        -Rerun { Invoke-Lane -Name 'command' -Iteration 1 -RawCommand $Command }
    $r = $heal.Result
    # Same rule as the lane loop (T776): the verdict carries the pointer and the
    # reason, because a caller keeping only the tail keeps nothing else.
    if ($r -ne 'PASS') {
        foreach ($line in (Format-FloorFailureDetail -Details @(
                    Get-LaneFailureDetail -LaneName 'command' -LogPath $script:LastLaneLog `
                        -Result $r -Diagnostic $script:LastLaneDiagnostic `
                    -ExitText $(if ($r -in 'FAIL', 'CRASH', 'SWEPT') { Format-ProcessExitCode -Code $script:LastLaneExitCode } else { '' })))) {
            Write-Host $line
        }
    }
    Write-Host ""
    # The `command=` spelling (no `#<iteration>`) is what this mode has always
    # printed and what its acceptance harnesses match on; only the log pointer
    # is new.
    $cmdPointer = if ($r -ne 'PASS' -and $script:LastLaneLog) { " [log: $($script:LastLaneLog)]" } else { '' }
    Write-Host "FLOOR SUMMARY: command=$r$($policy.Note)$cmdPointer"
    switch ($r) {
        'PASS' { exit $EXIT_PASS }
        'STALL' { exit $EXIT_STALL }
        'TIMEOUT' { exit $EXIT_TIMEOUT }
    }
    exit $EXIT_FAIL
}

# DISK PREFLIGHT (T1054). When the drive is full zig fails in about five
# seconds with a bare `error: Unexpected` and no file, no line and no mention of
# a disk -- which reads as red code and has cost a turn its whole context. This
# is the same class of fix as T243's `GlobalCacheOnDifferentDrive`: when the
# ENVIRONMENT is the fault, say so in the error instead of relaying a message
# about something else. Checked before the first lane launches, so nothing zig
# prints can be mistaken for the reason.
if ($MinFreeGB -gt 0) {
    $short = @()
    $seenDrives = @{}
    foreach ($d in @($Repo, $cacheDir, $buildTemp)) {
        if (-not $d) { continue }
        $qual = Split-Path -Qualifier ([System.IO.Path]::GetFullPath($d))
        # Both paths are normally on the same drive (T243 requires it), and one
        # drive is one number: reporting it twice reads like two problems.
        if ($seenDrives.ContainsKey($qual)) { continue }
        $seenDrives[$qual] = $true
        $free = Get-DriveFreeGB -Path $d
        if ($null -ne $free -and $free -lt $MinFreeGB) {
            $short += "$qual has $free GB free (checked via $d)"
        }
    }
    if ($short.Count -gt 0) {
        Write-Host ''
        foreach ($s in $short) { Write-Host "DISK: $s" }
        Write-Host "FLOOR PREFLIGHT FAIL: less than $MinFreeGB GB free - the build cache needs pruning."
        Write-Host "  powershell -NoProfile -File scripts\build-cache.ps1 clear -Force"
        Write-Host "  (no lane was launched; zig would have failed with a bare 'error: Unexpected')"
        Write-Host ''
        Write-Host "FLOOR SUMMARY: preflight=FAIL"
        Write-Host 'FLOOR NOT GREEN'
        exit $EXIT_FAIL
    }
}

# COMMIT PREFLIGHT (T453). The disk gate above asks whether the build can write
# its output; this asks whether it can allocate. When the commit limit is
# exhausted `VirtualAlloc` returns null, and a compiler that does not check
# every allocation faults on it -- T449 chased exactly that shape of `zig.exe`
# access violation for a whole task before measuring commit and clearing it.
# One lane draws about 16 GB on this box, so a run that starts with less than
# that free is not a result: it is the box, reported as red code.
#
# WARN is the normal voice here and FAIL is the floor, because free commit is a
# whole-machine number -- a browser can move it 12 GB between the check and the
# first compile -- so the refusal is set where a lane cannot complete at all
# rather than where it is merely tight.
if ($MinCommitFreeGB -gt 0 -or $WarnCommitFreeGB -gt 0) {
    # A reading under the floor is waited out, bounded, before it refuses
    # (T1459): on 2026-09-08 the gate gave up at 1.6 GB free and two minutes
    # later 29 GB was free. The wait names the largest committers and never
    # closes one -- those are the user's applications.
    $script:lastCommit = $null
    $readCommit = {
        $c = Get-SystemCommit
        $script:lastCommit = $c
        Get-CommitHeadroomState -CommittedGB $(if ($c) { $c.CommittedGB } else { $null }) `
            -LimitGB $(if ($c) { $c.LimitGB } else { $null }) `
            -FailFreeGB $MinCommitFreeGB -WarnFreeGB $WarnCommitFreeGB
    }
    $wait = Wait-CommitHeadroom -Read $readCommit -MaxWaitSeconds $CommitWaitSeconds -PollSeconds $CommitPollSeconds
    $state = $wait.State
    $commit = $script:lastCommit
    if ($state.Verdict -ne 'ok') {
        $pageFile = Get-PageFileGB
        Write-Host ''
        Write-Host "COMMIT: $($state.Reason)"
        foreach ($a in (Get-CommitHeadroomAdvice -Verdict $state.Verdict -PageFileGB $pageFile `
                    -LimitGB $(if ($commit) { $commit.LimitGB } else { $null }))) {
            Write-Host "  $a"
        }
    }
    if ($state.Verdict -eq 'fail') {
        $waitedText = if ($wait.WaitedSeconds -gt 0) { " after waiting $($wait.WaitedSeconds) s for it to come back" } else { '' }
        Write-Host "FLOOR PREFLIGHT FAIL: less than $MinCommitFreeGB GB of system commit free$waitedText."
        Write-Host '  (no lane was launched; a lane that starts here dies mid-compile in a fault that reads as broken code)'
        Write-Host ''
        Write-Host 'FLOOR SUMMARY: preflight=FAIL'
        Write-Host 'FLOOR NOT GREEN'
        exit $EXIT_FAIL
    }
}

# `lib` runs first: it is the cheapest lane by far and it is a pure compile, so
# a shared-core break is reported in seconds instead of after two test lanes.
# `releasesafe` is a pair, not a lane: the two Debug test lanes recompiled at
# ReleaseSafe (T846). It is NOT folded into `all` -- the measurement that
# settled that cadence is on .PARAMETER Lane.
$lanes = if ($Lane -eq 'all') { @('lib', 'none', 'win32', 'agent') }
elseif ($Lane -eq 'releasesafe') { @('none-releasesafe', 'win32-releasesafe') }
else { @($Lane) }
# Side by side unless told otherwise (T1959). Only a multi-lane set has
# anything to overlap, and a child is never parallel itself. A fixture run that
# names its own test binaries stays serial: that list does not cross a -File
# command line intact, and the harness that uses it runs one lane anyway.
$parallel = ($lanes.Count -gt 1) -and -not $Serial -and -not $Isolated -and
    (@($ExtraTestExeNames | Where-Object { $_ }).Count -eq 0)
if ($DryRun) {
    # Print what each CHILD of a parallel run would build, isolation included.
    if ($parallel) { $Isolated = [switch]$true }
    foreach ($l in $lanes) {
        if ($l -eq 'harness') {
            # Names the repo the real run passes (T2026), so a dry run can prove
            # which checkout the harness floor would grade.
            # And the cap it would run under (T1657).
            $floorScript = Join-Path $Repo 'scripts\harness-floor.ps1'
            $cap = Get-HarnessLaneTimeout -Requested $TimeoutSeconds `
                -Explicit $PSBoundParameters.ContainsKey('TimeoutSeconds') -FloorScript $floorScript
            Write-Host ("DRY-RUN {0}: powershell -NoProfile -File `"{1}`" -Repo `"{2}`"{3} [cap {4}s]" -f $l,
                $floorScript, $Repo, $(if (-not $HarnessFull) { ' -Scoped' }), $cap)
            continue
        }
        Write-Host ("DRY-RUN {0}: zig build {1}" -f $l, (Get-LaneBuildArgs -Name $l))
    }
    exit $EXIT_PASS
}

# T1658: one test run per worktree at a time - the lanes never overlap an
# acceptance run, the T401 rule, which until now nothing could enforce against
# a batch a previous turn backgrounded and then reset away from. An -Isolated
# child is part of its parent's run and inherits its ownership anyway.
if (-not $Isolated) {
    $testRunLock = Enter-MachineLock -Kind testrun -Repo $Repo -Label "floor-lane -Lane $Lane"
    if (-not $testRunLock.Acquired) {
        Write-Host 'TEST RUN BUSY: another test run in this worktree held the lock for the whole wait - no lane was launched. Read its results when it ends, or stop it, then re-run (T1658).'
        Write-Host ''
        Write-Host 'FLOOR SUMMARY: testrun=BUSY'
        Write-Host 'FLOOR NOT GREEN'
        exit $EXIT_FAIL
    }
}

if ($parallel) { exit (Invoke-ParallelFloor -Lanes $lanes) }

$worst = $EXIT_PASS
$summary = @()
# One entry per lane that did not pass, collected so the verdict can carry the
# pointer and the reason (T776) rather than leaving them in the scrollback.
$failureDetails = @()

foreach ($l in $lanes) {
    # An isolated lane judges crash records by its own build root (T1959), so a
    # concurrent lane's crash is not read as this one's. See lib\CrashDiag.ps1.
    $script:CRASHDIAG_LANE_ROOTS = if ($Isolated) { @(Get-FloorLaneRoot -RepoPath $Repo -Lane $l) } else { @() }
    $fakeCmd = Get-FakeLaneCommand -Name $l
    # The harness lane runs no compiler, so none of the zig-specific recovery
    # below applies to it: a cache heal, a compiler-crash retry and a solo
    # confirm all read a zig build log. It gets the watchdog (which is what a
    # lane IS here) and nothing else. A planted fixture command (T1959) takes
    # the same path, for the same reason.
    if ($l -eq 'harness' -or $fakeCmd) {
        $floorScript = Join-Path $Repo 'scripts\harness-floor.ps1'
        # T1958: scoped unless -HarnessFull (the digest step's daily sweep).
        $harnessCmd = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$floorScript`" -Repo `"$Repo`"$(if (-not $HarnessFull) { ' -Scoped' })"
        if ($fakeCmd) { $harnessCmd = $fakeCmd }
        # T1982: one harness sweep on the box at a time. The wait happens HERE,
        # outside the lane watchdog, so it can never read as a stall or eat the
        # sweep's own timeout; the child is told the lock is held so a direct
        # harness-floor.ps1 run takes it and this one does not deadlock on it.
        $floorLock = $null
        if ($l -eq 'harness') {
            $floorLock = Enter-MachineLock -Kind floor -Label "floor-lane -Lane harness ($Repo)"
            if (-not $floorLock.Acquired) {
                Write-Host "FLOOR LOCK: running the sweep anyway - two sweeps at once are slower, not wrong; a TIMEOUT below may be the other lane's load"
            }
            $env:GHOZTTY_FLOOR_LOCK_HELD = '1'
        }
        # T1657: Invoke-Lane reads the script-scope cap; this lane's is the
        # floor's declared budget, restored after so a later lane keeps its own.
        $laneDefaultTimeout = $TimeoutSeconds
        if ($l -eq 'harness') {
            $TimeoutSeconds = Get-HarnessLaneTimeout -Requested $TimeoutSeconds `
                -Explicit $PSBoundParameters.ContainsKey('TimeoutSeconds') -FloorScript $floorScript
            Write-Host "harness lane cap: ${TimeoutSeconds}s"
        }
        for ($i = 1; $i -le $Repeat; $i++) {
            $r = Invoke-Lane -Name $l -Iteration $i -RawCommand $harnessCmd
            $summary += (Format-LaneSummaryToken -LaneName $l -Iteration $i -Result $r -LogPath $script:LastLaneLog)
            if ($r -ne 'PASS') {
                $failureDetails += (Get-LaneFailureDetail -LaneName $l -LogPath $script:LastLaneLog `
                        -Result $r -Diagnostic $script:LastLaneDiagnostic `
                    -ExitText $(if ($r -in 'FAIL', 'CRASH', 'SWEPT') { Format-ProcessExitCode -Code $script:LastLaneExitCode } else { '' }))
            }
            switch ($r) {
                { $_ -in 'FAIL', 'CRASH', 'SWEPT' } { if ($worst -lt $EXIT_FAIL) { $worst = $EXIT_FAIL } }
                'STALL' { if ($worst -lt $EXIT_STALL) { $worst = $EXIT_STALL } }
                'TIMEOUT' { if ($worst -lt $EXIT_TIMEOUT) { $worst = $EXIT_TIMEOUT } }
            }
            if ($r -ne 'PASS') { break }
        }
        $TimeoutSeconds = $laneDefaultTimeout
        if ($l -eq 'harness') {
            Exit-MachineLock $floorLock
            Remove-Item Env:GHOZTTY_FLOOR_LOCK_HELD -ErrorAction SilentlyContinue
        }
        continue
    }

    # At most ONE cache heal per lane per invocation (T494): a FAIL whose
    # compile errors point INTO a zig cache is a torn cache entry, not red
    # code, so delete that entry and re-run once. The re-run's verdict is
    # final -- a genuine failure simply fails again and is reported as such.
    $healedThisLane = $false
    # And at most ONE compiler-crash retry per lane per invocation (T451), for
    # the same reason and with the same finality: a lane whose zig.exe took an
    # access violation is not a result, so it is re-run once and the re-run's
    # verdict stands.
    $compilerRetriedThisLane = $false
    for ($i = 1; $i -le $Repeat; $i++) {
        $r = Invoke-Lane -Name $l -Iteration $i
        $policy = Invoke-CompilerCrashPolicy -Name $l -Result $r `
            -AlreadyRetried $compilerRetriedThisLane -Rerun { Invoke-Lane -Name $l -Iteration $i }
        $r = $policy.Result
        $compilerRetriedThisLane = $policy.Retried
        $note = $policy.Note
        # A lane with neighbours heals only its OWN cache (T1959). The global
        # cache is shared with the lanes running beside it, and on 2026-10-15
        # one lane deleting a package there "healed" the C sources three other
        # lanes were mid-way through compiling, which turned one failure into
        # four. A torn global entry still fails this lane, and the parent's
        # alone re-run - no neighbours, so no -Concurrent - heals it.
        $healGlobal = if ($Concurrent) { $null } else { $cacheDir }
        $heal = Invoke-CacheHealPolicy -Name $l -Result $r -AlreadyHealed $healedThisLane `
            -LogPath $script:LastLaneLog -RepoPath $Repo -GlobalCacheDir $healGlobal `
            -Rerun { Invoke-Lane -Name $l -Iteration $i }
        $r = $heal.Result
        $healedThisLane = $heal.Healed
        # A red lane is re-run narrowed to the tests it blamed, so the run
        # itself answers "is this the code or the box?" (T1170, the T1137 rule
        # applied to lanes). The verdict is NOT changed by the answer.
        if ($r -eq 'FAIL' -and -not $NoSoloConfirm -and -not $Filter -and $l -ne 'lib') {
            $alone = Invoke-SoloConfirm -Name $l -LogPath $script:LastLaneLog
            $summary += (Format-LaneSummaryToken -LaneName $l -Iteration $i -Result $r `
                    -Note "$note [alone: $alone]" -LogPath $script:LastLaneLog)
        }
        else {
            $summary += (Format-LaneSummaryToken -LaneName $l -Iteration $i -Result $r `
                    -Note $note -LogPath $script:LastLaneLog)
        }
        if ($r -ne 'PASS') {
            $failureDetails += (Get-LaneFailureDetail -LaneName $l -LogPath $script:LastLaneLog `
                    -Result $r -Diagnostic $script:LastLaneDiagnostic `
                    -ExitText $(if ($r -in 'FAIL', 'CRASH', 'SWEPT') { Format-ProcessExitCode -Code $script:LastLaneExitCode } else { '' }))
        }
        switch ($r) {
            { $_ -in 'FAIL', 'CRASH', 'SWEPT' } { if ($worst -lt $EXIT_FAIL) { $worst = $EXIT_FAIL } }
            'STALL' { if ($worst -lt $EXIT_STALL) { $worst = $EXIT_STALL } }
            'TIMEOUT' { if ($worst -lt $EXIT_TIMEOUT) { $worst = $EXIT_TIMEOUT } }
        }
        if ($r -ne 'PASS') { break }
    }
}

# The verdict carries its own evidence (T776). Everything below this point is
# what a caller keeping only the tail gets to keep, so the failing lane's log
# path and first errors go HERE rather than staying hundreds of lines up where
# the lane ran.
foreach ($line in (Format-FloorFailureDetail -Details $failureDetails)) { Write-Host $line }

# T2193: `-Lane vt` is not part of `all` (harness-floor.ps1 E3 pins `all` to
# the four zig lanes), so what makes it standing is its guard-due row,
# `lib-vt`: an edit to libghostty-vt's sources puts it DUE and `validate`
# refuses the commit until a green run here re-stamps it. Only a whole,
# unfiltered, non-fixture run proves the module set, so only that stamps.
if ($worst -eq $EXIT_PASS -and $Lane -eq 'vt' -and -not $Filter -and -not $Isolated -and
    -not (Get-FakeLaneCommand -Name 'vt')) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'guard-due.ps1') `
        update -Guard lib-vt -Repo $Repo 2>&1 | ForEach-Object { Write-Host "  $_" }
}

Write-Host ""
Write-Host "FLOOR SUMMARY: $($summary -join ' ')"
if ($worst -eq $EXIT_PASS) { Write-Host 'ALL LANES PASS' } else { Write-Host 'FLOOR NOT GREEN' }
exit $worst
