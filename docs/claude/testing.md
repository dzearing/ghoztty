# Testing: lanes, acceptance scripts, harness rules

> Progressive-disclosure doc routed from `/CLAUDE.md`. Load this before
> writing or running ANY test — unit lanes, `test/win32/` acceptance scripts,
> or scripts that drive the GUI. The audit rules in here (exit-code, skip,
> verdict, asserted-nothing, body-completion, one-shared-kill,
> foreground/desktop, persistence declaration, liveness, PS 5.1 argv fidelity,
> env-seam classification) are enforced by sweeps that fail the suite.

### Test lanes and acceptance scripts

The floor for any change — all of these green, on the platform you changed:

```powershell
zig build test -Dapp-runtime=none      # pure logic, no app runtime
zig build test -Dapp-runtime=win32     # win32 apprt units (Windows)
zig build test-agent                   # ghoztty-agent, incl. real-pty tests
zig build -Dapp-runtime=none           # compiles lib ghostty (Windows canary)
```

`zig build test` with no `-Dapp-runtime` is the `none` lane on macOS and the
`win32` lane on Windows, so **name the lane explicitly** rather than assuming
the bare command covers both.

The fourth is a **build**, not a test, and it is a lane because nothing else on
Windows compiles the shared core into the msvc-target `lib ghostty` artifact
(T475). POSIX-only code can therefore land in `src/` with all three test lanes
green: `posix.pipe2`, `posix.kill`, an `fd >= 0` against a HANDLE and a `{d}`
over a pid all sat in `src/remote/ssh_transport.zig` for weeks, invisible
because the tests that reach them `SkipZigTest` on Windows — and a comptime-true
`return error.SkipZigTest` stops Zig analyzing the rest of the body, so the
test lane never even looked. Cached it costs about a second; it compiles only
when the shared core moved.

On Windows, run them through the watchdog rather than bare (T430):

```powershell
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane all
```

It sets `ZIG_GLOBAL_CACHE_DIR` on the repo's drive inside the launched command,
logs unbuffered through `cmd.exe`, and — the reason it exists — **tells a slow
lane from a wedged one**: a lane that is computing burns CPU, a lane that is
blocked does not, so zero CPU delta across the process tree with no new output
is reported as `STALL` with a diagnostic (process tree, per-thread wait reasons,
WebView2 hosts, log tail) instead of hanging forever with nothing to read. Exit
0 pass / 1 fail / 2 wedged / 3 wall-clock cap; `-Lane <one>`, `-Repeat N`,
`-Filter <test-filter>`, `-SelfTest` to prove the detector itself.

**Acceptance scripts get the same hang detector** (2026-10-29).
`suite-run.ps1`, and so `harness-floor.ps1` and the parallel runner, kill a
script whose whole process tree shows no CPU and no new output for
`-IdleSec` (default 300 s). It is scored `stall` with an `IDLE-KILLED` line
right away, not at its wall-clock cap, so one hung script no longer holds the
floor lock for the full 15 minutes. A script that is burning CPU or writing
output is never idle-killed, however long it runs. A script that waits silently
on purpose declares its own window with `# suite-idle-sec: <N>` (0 = off).
The detector is `scripts\lib\TreeIdle.ps1`. It reuses floor-lane's tree and
CPU functions by AST, so the two cannot drift.

**`-Lane all` runs its lanes side by side** (T1959). Each lane is an
`-Isolated` child of the script with its own build root,
`zig-lanes\<lane>\.zig-cache` and `zig-lanes\<lane>\zig-out`, and the set takes
the time of its slowest lane. The roots must be separate: a lane's leak sweep
reaps every test binary under its own root (T1648), so lanes sharing
`.zig-cache` would kill each other's tests. Each lane must also judge only its
own crashes (`lib\CrashDiag.ps1`). How many lanes start at once depends on free
commit (about 16 GB a lane, T453), and each lane gets a share of the cores as
zig's `-j`. A lane with neighbours never heals the shared global cache. A lane
that is not green side by side is **re-run alone**, and that verdict stands. The
summary token says `[side by side: FAIL]`, and `FLOOR PARALLEL CONTENTION` names
any lane that passed only alone. That re-run exists because the first cold run
failed on `SystemResources`, with four lanes compiling the same C dependencies
at once. That was the box, not the code. `-Serial` runs the old path,
unchanged. Acceptance: `test\win32\floor-lane-parallel.ps1`. Lanes beside lanes
are fine. Lanes beside acceptance scripts are still not (T401).

**One test run per worktree, enforced** (T1658). `floor-lane.ps1`,
`acceptance-parallel.ps1` and a direct `harness-floor.ps1` (T2151) each hold
this worktree's test-run lock
(`Global\GhozttyTestRun-<worktree>`, `scripts\lib\MachineLock.ps1`) for their
whole run, so a batch a previous turn backgrounded and then reset away from is
WAITED for (up to 60 min, printed, `GHOZTTY_TESTRUN_LOCK_WAIT_MIN` overrides)
rather than overlapped - and the loop's claim prints `TEST RUN IN FLIGHT`
naming it and where its logs land. Out of wait, acceptance-parallel exits 5 and
floor-lane `FLOOR NOT GREEN`, nothing launched. A run started inside another
one is part of it: the holder exports `GHOZTTY_TESTRUN_OWNER`, and
`test\win32\lib\TestScore.ps1` makes every harness the owner for what it
launches, so a harness that drives floor-lane or acceptance-parallel itself
never queues behind its own children. A single harness run directly (not
through a runner) does not wait - an hour's block on every hand-run script is
worse than the overlap - but `CleanSlate.ps1` prints `WARNING TEST RUN IN
FLIGHT` naming the holder before it launches anything (T2151), so a red from it
is read as suspect rather than filed. Acceptance: section I
of `test\win32\machine-lock.ps1`.

**The floor compiles its tests at Debug, and Debug provides correctness the
shipping build does not** (T846). That is not a theory: T477 found two live
defects at once behind 26 consecutive green Debug runs — a `free()` on an
`undefined` slice in `src/renderer/cell.zig`, which the *shipping* renderer also
executes on its first `resize()`, and a test returning a pointer into a dead
stack frame that segfaulted 10/10 once the frame was reused. So the same two
test lanes exist compiled the way real builds are compiled:

```powershell
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane releasesafe
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane win32-releasesafe -Seed 0xa1f74462
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane releasesafe -DryRun
```

Three things worth knowing about them:

- **They are a sweep, not a floor member**, and deliberately not in `-Lane all`.
  Measured 2026-09-18 from a cold optimize-mode cache: 545s for
  `none-releasesafe`, 695s for `win32-releasesafe`, against ~3m for the whole
  Debug floor — and a separate optimize mode is a separate cache, so a turn that
  touches `src/` pays most of it again. Run the pair when you have changed
  allocation, lifetime or pointer-shaped code.
- **The standing cadence is idle time**: `scripts\soak-daemon.ps1` rotates both
  lanes by default, yielding the whole round the moment a turn wants the box.
  The installed tick task passes no `-Lanes`, so that default *is* the coverage.
- **Every ReleaseSafe run names its `--seed`**, random per run and printed on the
  `LANE ...` line, because this failure class depends on the order the tests run
  in: the first red these lanes produced was green on the very next unfiltered
  run of identical code, and `-Seed <the one from the red run>` is what brings it
  back. A soak round records its seed in the ledger for the same reason.

Acceptance: `test\win32\floor-lane-releasesafe.ps1`, which asserts the flags
through both scripts' dry-run paths (seconds, not forty minutes) and is guarded
by the `lane-releasesafe` row.

**A filtered run that matches NOTHING now fails** (T631). `-Dtest-filter` is
the cheap way to prove a new test really runs — break it, run the filter, watch
it go red — and until now it reported green whether the pattern matched or not,
so it could certify code nobody executed. The reason it looked green is that an
unnamed `test {}` block (the `_ = @import(…)` aggregators this repo is built
out of) is compiled in whatever the filter says: `zig build test
-Dapp-runtime=win32 -Dtest-filter=zzz_nonexistent` reported *83/83 tests
passed* while running not one thing the caller asked for. So a **test-filter
guard** step now hangs off `test`, `test-agent` and `test-lib-vt`, reads the
test names the runner reported, and fails when none of them matched the
filters, naming the filters. Per top-level step, not per binary — a real filter
routinely matches in one of a step's binaries and not the others. The
unfiltered lane grows no step and is unchanged. `src\build\TestFilterGuard.zig`
carries the rule; acceptance: `test\win32\test-filter-guard.ps1`.

**So write the filter as a MODULE name, not as the words of the test** (T733).
A filtered run proves only that the tests the compiler chose to compile in
passed — and zig's choice is not the plain substring of the name the runner
prints, whatever the failure output suggests. Measured on 0.15.2:
`-Dtest-filter=translate_policy` compiles in all nine tests of
`src\apprt\win32\translate_policy.zig`, while `T64:`, `VK_PACKET`,
`win32.translate_policy` and even the entire printed name
`apprt.win32.translate_policy.test.T64: VK_PACKET is translated even on a
terminal surface` each compile in **none** of them. That is the 2026-08-11
observation T733 was filed for: `-Dtest-filter=T64` exited 0 with no output
over a deliberately broken predicate that the unfiltered lane failed on
immediately. Two things follow, and neither asks you to know zig's rule:

- Reach for the **module or file segment** (`translate_policy`, `viewer_bridge`)
  when a title-shaped filter comes back suspiciously quiet.
- **`GHOZTTY_TEST_FILTER_DUMP=1`** on any filtered build prints
  `test-filter: <name>` for every test the binaries really contain, which is
  the only place those names exist — they are in the run's metadata, not on
  disk. It is what established the paragraph above.

The guard is what makes this survivable rather than something to remember: a
filter that selects nothing now fails the build instead of exiting 0, so the
worst case is a wasted minute, not a green run over code nobody executed. Its
limit is worth knowing — it answers *did anything match*, not *did what you
meant match*. `-Dtest-filter=T64`, T733's own command, is green today because
`apprt.win32.viewer_bridge.test.T641: …` matches it, which is a different test
from the four the caller had in mind. The dump is how you check that.
Section F of `test-filter-guard.ps1` holds the invariant — such a filter is
honoured or refused, never silently green — so a zig release that starts
matching the printed name keeps the section green rather than breaking it.

**A module filter that matches nothing does not mean the lane skips that
module** (T2041). A file's tests reach the binary when the file is analyzed,
and there are two routes: an unnamed `test {}` aggregator imports it, or code
that IS analyzed calls into it — in a test build, usually another module's
named tests. A filter drops those named tests, so a file reached only the
second way is never analyzed under ANY filter, and the guard says "matched no
tests" — while the unfiltered lane runs every one of its tests. Measured on
0.15.2 with `mac_layout_blob.zig` (reached only through `layout_blobs.zig`'s
tests): `-Dtest-filter=mac_layout_blob` matched nothing, yet the unfiltered
win32 lane carried all its test names and went red on a planted failing test.
T1979 read the first observation as "its tests never ran" and added an
aggregator line for a module that was already covered, and T1348 did the same
with `chrome_reposition.zig` (T2238 then planted a failing test at the parent
commit: the unfiltered lane went red on it). To ask whether a
module's tests run, read the unfiltered binary — that is what
`test\win32\test-reach-audit.ps1` does — and keep the filter for running tests
you already know are compiled in. Adding the aggregator line is still worth
it: it makes the module filterable and stops its coverage hanging on another
file's tests.

**And a red lane says whether it is the code or the box** (T1170). A lane that
fails is re-run immediately, narrowed to the tests it blamed, and the summary
carries the answer: `agent#1=FAIL [alone: PASS alone - NOT reproduced ->
harness/timing, not the product]`. This is the T1137 rule applied to lanes
instead of to the acceptance suite, and it exists because a whole task went on
establishing by hand that three reds and one green differed only in how loaded
the box was. **The answer never changes the verdict** - red stays red and the
exit code stays non-zero; "passes alone" is a diagnosis, not a pass. The
narrowed re-run is cheap (measured: 414 s loaded, 36 s narrowed). It is skipped
when the log names no failing test (a build break or a crash), when more than
three tests failed (a lane-wide break, not one slow wait), when `-Filter` is
already narrowing the run, and under `-NoSoloConfirm`. Acceptance:
`test\win32\floor-lane-solo-confirm.ps1`.

**And a red lane carries its own evidence down to the verdict** (T776). The
log path and the first `error:` lines used to be printed where the lane RAN,
hundreds of lines above `FLOOR SUMMARY` — so a caller keeping only the tail,
which is every caller under the context rule, kept the word FAIL and lost both
the reason and the pointer to it. That is how the 2026-08-11 `agent#1=FAIL`
became unrecoverable and indistinguishable from a flake. Now a red lane's
summary token carries its log (`agent#1=FAIL [alone: …] [log: …\agent.log]`),
and a `-- FLOOR FAILURE DETAIL --` block prints immediately above the summary
with the first errors from THAT lane's log. Every line in it is prefixed
`lane <name>:`, which settles the other half of the same report: a console
line can no longer be un-attributable, so the summary and the visible errors
cannot appear to disagree. Acceptance:
`test\win32\floor-lane-verdict-detail.ps1`, whose last arm drives a real red
run and then reads only its last twelve lines — the T776 pipeline exactly.

A related trap the same task cleared: the agent lane's log carried
`ghoztty-agent: --relay url must start with https:// …` on **every** run, green
or red. It was never a failure — it was stderr from the deliberately-refusing
case of a PASSING unit test, printed by `wssBase` on its way out. The message
now belongs to the CLI call sites, so a negative test no longer plants an
argument-validation error in a green lane's log for the next reader to chase.

**A lane is run from the repo root, but no test may depend on that** (T820). The sprite-face reference test opened its reference PNGs by the relative path `./src/font/sprite/testdata/...`, so it resolved against the cwd the test binary happened to be launched with: green from the repo root, and from anywhere else it failed on every page for a reason that had nothing to do with the code under test AND dropped 36 actual-image PNGs into that cwd (`src\apprt\win32\`, in the run that found it). It now walks up from the cwd for the `src/font/sprite/testdata` marker, and a failing run writes its actual-image and diff PNGs to `<root>/zig-out/sprite-face-test` — under `zig-out` so the artifacts are easy to find and cannot dirty `git status`. `GHOSTTY_SPRITE_TESTDATA_ROOT` overrides the root for an out-of-tree run. The floor lane is structurally blind to this (it always runs from the root), so the coverage is its own guard: `test\win32\sprite-testdata.ps1`.

**And two lanes never share a browser teardown** (T592). The `win32` and
`agent` lanes each stand up a real WebView2, and `-Lane all` used to start the
next one the instant the previous exited - into a browser tree that was still
unwinding, which answers `hr=0x80004005` and read as a red floor three times in
two days. Every lane now WAITS for the previous one's WebView2 processes to be
gone before it starts, and the end-of-lane sweep waits on its own kills instead
of returning on `Stop-Process`. The tree is identified by the private
`ghoztty-wv2test-<pid>` profile as well as by `--webview-exe-name=`, since the
crash-handler process carries only the first. Silence means there was nothing to
wait for; `waited <n>ms` means there was; `WEBVIEW NOT SETTLED` names T592 and is
the line to read a red lane behind it against. `-WebViewSettleSeconds` bounds the
wait, `-NoSweep` turns it off. The test side of the same fix:
`Failure.isTransient()` in `src/apprt/win32/webview2.zig` splits a box with no
runtime from a runtime that refused us, and the host-floor test asks again -
three times, never for a missing runtime. Acceptance:
`test\win32\floor-lane-webview-settle.ps1`.

A related bound worth knowing, on the other side of the same problem: the
`waitFor` helper the win32 viewer tests pump through measures **stillness, not
wall clock**. Its `timeout_s` is how long the pane may sit completely unchanged;
any observable change starts the count again, up to a hard ceiling of eight
times the bound. A wedged pane still fails as fast as it ever did, and a slow
box no longer fails a wait that two worker round trips were plainly still
satisfying. A timeout prints the whole observable pane state, so the next one is
diagnosable from the log rather than from a re-run.

**When a viewer test needs a USER's click, press — do not `ExecuteScript`**
(T927). `ExecuteScript` carries user activation of its own, so its click reads
as user-initiated to `NavigationStarting` and `NewWindowRequested` exactly like
a person's, while the page sees `isTrusted: false`. It cannot be the control
for "a page acting alone", and it is not a real click either. The real one is
`testPressElement(pane, alloc, "<element id>")` in `ViewerPane.zig`: it measures
the element's box (scrolling it into view), then sends a left press and release
through the DevTools input domain and waits for both to complete. The page sees
a trusted click; it works on the hidden test window with no focus, desktop or
`SendInput`. The DevTools route was once recorded as inert (T825) — it is not;
that attempt pressed coordinates without aiming them. The page-driven case (no
gesture at all) still comes from the page's own load-time script.

**A red lane never ends on a bare exit code** (T444). `std.process.Child`
truncates a Windows exit code to a byte, so a *crashed* child reaches `zig build`
as `NTSTATUS & 0xFF` — `0xC0000005` (access violation) arrives as
`error code 5`, `0x80000003` (Zig's segfault handler aborting) as `code 3` —
which reads as a compile step failing for no reason at all.
`scripts/lib/CrashDiag.ps1` decodes it back and correlates it with the Windows
`Application Error` log, so a FAIL ends with a `-- crash diagnostics --` block
naming the process, exception, module and fault offset. The decode alone is only
a suspicion (a program really can `exit(5)`), so with no crash record behind it
the block says so rather than asserting. Acceptance:
`test\win32\crash-diagnostics.ps1`.

**And when the process that died was the COMPILER, the lane says so and retries**
(T451). `zig.exe` itself takes access violations on this box — eight in the 32
days to 2026-09-04, four of them at the same module-relative offset inside one
minute — and the lane then dies on exactly the bare `error code 5` above, which
reads as broken code. It is not a result: a `COMPILER CRASH` block names the
fault (and names a repeated fault site when it sees one, which is what separates
a compiler bug from a sick machine), the lane is re-run **once**, and the
re-run's verdict is final — the same budget and the same finality as the cache
heal. The rule that keeps it honest is the veto: a crash in one of OUR test
binaries in the same window is never relabelled a toolchain fault, because that
red is the T443 crash hunt's evidence. Classifier in
`scripts\lib\CompilerCrash.ps1`; acceptance:
`test\win32\floor-lane-compiler-crash.ps1`, whose end-to-end arm drives a real
access-violating process named `zig.exe` through the wrapper. The compiler on
this box is byte-identical to the official `zig-x86_64-windows-0.15.2` release,
so this is zig 0.15.2 (or the machine), not a corrupted install.

**A test panic prints its own stack trace** (T919). It used to print
`Unable to dump stack trace: InvalidBlockIndex` on roughly one test build in
five: LLD puts debug data in PDB blocks that zig's own PDB reader refuses. Every
Windows test binary's PDB now goes through `pdb-msf-fix`
(`src/build/pdb_msf_fix.zig`) between the link and the run, which moves those
blocks and leaves the file readable by both zig and cdb. If that message ever
comes back, the step did not run for that binary — look for
`pdb-msf-fix <name>` in `--summary all`.

**And a red lane captures a real stack** (T450). Zig's segfault handler dies in
a recursive panic here, and even when it works it only ever walks the thread
that faulted — never the one that did the damage. So a crash in one of our test
binaries makes `floor-lane.ps1` re-run that binary under **cdb**, which takes
the exception on first chance and writes a full minidump plus `~*kv` for every
thread into `.dumps\`; the console gets a `-- crash stack --` block with source
lines and the name of the test that was running. It gets **one** attempt by
default, so a red lane costs ~10 extra minutes at worst; `-NoCatch` skips it and
`-CatchAttempts 2` buys better odds on a specific intermittent crash. Run it by
hand against an intermittent crash with

```powershell
powershell -NoProfile -File scripts\crash-catch.ps1 -Lane agent -Attempts 6
```

which runs the lane's built test binary directly (~20–110 s a go, no build).
`none` and `win32` both link `ghostty-test.exe`, so "the lane's binary" is
decided by the **lane stamp** the build writes beside it (`<exe>.lane`, from
`src/build/LaneStamp.zig`: lane, optimize mode, any `-Dtest-filter`, bound to
the binary's size and mtime — T952). A build older than the stamp falls back to
the embedded test names in `LANE_MARKERS` (T855). A stamp that disagrees with
its binary is a `CONTRADICTION` and refuses resolution outright; rebuild the
lane.
`cdb` needs no install and no elevation on this box — the Store WinDbg package
ships a console `cdbX64.exe` under `%LOCALAPPDATA%\Microsoft\WindowsApps\`.
Library: `scripts/lib/CrashCatch.ps1`, which documents the three cdb traps
(backslashes eaten inside quoted commands, filters must be armed at the loader
break, cdb echoes its own command back). Acceptance:
`test\win32\crash-stacks.ps1`.

**But a re-run only ever describes a crash that agrees to happen twice** (T460).
The crash that tooling was built for lands on about half of runs, so the
occurrence that actually failed the lane is precisely the one it cannot see, and
an intermittent crash gets diagnosed by trying to provoke it again. Nothing
needed inventing: Windows was already keeping the evidence. WER's **LocalDumps**
is enabled machine-wide here, so a binary that dies leaves a minidump in
`%LOCALAPPDATA%\CrashDumps` **at the moment it dies** — unattended, on the FIRST
crash, at zero cost to a run that does not crash — and nothing read it. A red
lane now reads that dump first (`cdb -z`, about a second) and reaches the
~10-minute re-run only when there is none. By hand:
`crash-catch.ps1 -Last -Lane <lane>`, `-FromDump <path>` for a named dump, and
`-Status` for whether the box is armed at all.

Four things that look like details and are not:

- **A mini dump answers a stack question; a corruption question needs the heap**
  (T808). LocalDumps' default type carries every thread's stack, which is what
  the re-run was bought for, and drops the process memory a heap-corruption
  crash is made of. Full memory is a per-exe `DumpType=2` under **HKLM** and
  therefore elevation — **HKCU is ignored outright**, measured: a `DumpFolder`
  set there was skipped and the dump still landed in the HKLM default folder —
  so it is an OFFER rather than a precondition:
  `crash-catch.ps1 -ArmFull` raises one UAC prompt and writes an entry per
  binary of ours (`-NoElevate` prints the exact `reg add` lines instead and
  exits 2; `-Disarm` removes them again, never the global key). `-Status` names
  the dump type per binary, so "does ghoztty.exe keep its heap?" is answerable
  without reading the registry. The write path is proven for real against an
  HKCU sandbox through the `GHOZTTY_WER_KEY_ROOT` seam, because an elevated act
  is otherwise the kind of thing that only ever gets asserted about.
- **The recorded exception is zig's handler aborting, not the fault.** The
  handler runs first and aborts, so the dump's exception is `0x80000003`; the
  frames that faulted are still on that same thread's stack *under*
  `handleSegfaultWindows`, with every other thread beside them. The block says
  so, rather than leaving a reader chasing a breakpoint that never existed.
- **Whether a dump is a crash is asked of the FILE, not of the debugger.** cdb
  reports `80000003 (Break instruction exception)` off the current context for a
  dump holding no exception at all — indistinguishable, in its output, from a
  real abort — so a T48 freeze-watchdog dump of a *healthy* process would read as
  a crash and manufacture a stack for a bug that never happened.
  `Test-MinidumpHasException` reads the stream directory for an ExceptionStream
  instead.
- **A dump older than the run that is asking is never returned.** A wrong stack
  costs more than no stack: it sends the next investigation somewhere the bug has
  never been.

Library: `scripts/lib/CrashDump.ps1`. Acceptance:
`test\win32\crash-first-chance.ps1`, whose lane arm drives the crasher through
`floor-lane.ps1 -Command` and requires both directions — the dump path when a
dump exists, and, under `GHOZTTY_CRASH_NO_WER=1` (a box with no capture,
reproduced from this same tree), the re-run fallback.

**And the hunt runs in the box's idle time now, not in a turn's** (T841). A turn
can afford about five lane runs; the T443 signal shows up in roughly a fifth of
runs on the days it shows up at all. Turns are the scarce resource and wall
clock is not, so `scripts\soak-daemon.ps1` accumulates rounds between them — a
per-user scheduled task ticks every ten minutes and starts the daemon if it is
down, each round is `test-binary-soak.ps1` in build-runner mode (the only
condition the defect has ever occurred in, T832), and every outcome is appended
to a ledger that outlives the process:

```powershell
powershell -NoProfile -File scripts\soak-daemon.ps1 install   # once, per box
powershell -NoProfile -File scripts\soak-daemon.ps1 status    # what has accumulated
```

Its licence to exist is that it is INTERRUPTIBLE, and that is two mechanisms
rather than a promise. **Isolation**: the measured round is a `zig build` over
its own per-lane cache, global cache and prefix, because a second `zig build` in
this repo takes the lane's cache manifest locks and can stall the very lane a
turn is timing (T401). **Yield**: before each round and every few seconds inside
one, the daemon asks whether the box is wanted — an explicit `pause`, or a live
command line that names foreground work (`floor-lane.ps1`, `suite-run.ps1`,
anything under `test\win32\`, a `zig build`) — and kills the round's whole
process tree when it is. `soak-daemon.ps1 busy` asks that question out loud,
which is both how you find out why nothing is accumulating and how the rule
stays testable. Its own descendants are excluded by the scratch directory's name
appearing in their command lines; without that the daemon would yield to itself
for ever and stay green while accumulating nothing. Acceptance:
`test\win32\soak-daemon.ps1`, which puts a round in flight and requires it dead —
with the foreground process it yielded to untouched.

**A loaded soak CAN run from a turn — as a background task writing to a file**
(T954). Two T860 attempts at `-LoadWorkers 8 -LoadKind build` died about three
minutes in with no verdict, and for five weeks that read as "a turn cannot run
this". Re-run on 2026-09-24 from a background Bash task
(`run_in_background`, stdout redirected to a file under `%TEMP%`), the same
command reached its `SOAK` summary line after eight minutes, exit 0. Never run it
in the foreground under a tool timeout, and wait on the summary line rather than
polling. The daemon above is still the right home for a RATE, which needs more
rounds than a turn can afford; a turn's soak is for one or two confirmation
rounds. And read the `load:` lines, not just `load=N:build`: that run's build
workers failed every first build within a minute (T1718), so the box it
measured was far less loaded than the summary claims.

**A harness must never fabricate a failure, and one shape of that is now
checked** (T197). `Start-Process -PassThru` hands back a process object whose
`ExitCode` reads back **empty** unless something touched `$p.Handle` while the
child was still alive — so `if ($code -ne 0) { fail }` scores a *working* CLI as
broken. A fabricated failure costs more than a missed one: it sends the next
session hunting a defect that is not there, which it did twice (T145, then a
whole T147 turn spent on six red assertions against a build whose complete
`+list` output was sitting in the redirect file).

The trigger is now measured rather than remembered: it fires **only when
`Start-Process` is given `-RedirectStandardOutput` / `-RedirectStandardError`**
(0 of 8 reads survive, whether the handle is cached late or never; 8 of 8 with
it cached first, and 8 of 8 without any redirect). That is why it read as
flakiness — most helpers here redirect *inside* `cmd /c … > file`, which is
unaffected, and the two spellings sit line-for-line next to each other. So the
rule is mechanical and applies to every site:

```powershell
$p = Start-Process ... -PassThru
$null = $p.Handle          # FIRST, before any wait
if (-not $p.WaitForExit($ms)) { ... }
$p.WaitForExit()
return $p.ExitCode
```

Better still, **gate on the OUTPUT when the output is the answer** — parse the
JSON, look for the marker — rather than on a shell-plumbing detail. Exemptions
are `-Wait` (Start-Process holds the handle itself) and an explicit
`# exitcode-audit: <reason>` marker, the same state-your-intent convention the
`# persistence:` markers use. The analyzer is
`test\win32\lib\ExitCodeAudit.ps1`; acceptance (and the sweep that must stay at
zero across `test\win32\` **and** `scripts\`):
`test\win32\harness-exitcode-audit.ps1`.

**PowerShell 5.1 cannot put generated text on a native command line, so don't
let it try** (T279). Its command-line builder is not the inverse of the CRT
parser every C/C++/Zig program uses to split that line back into argv. Measured
with a `GetCommandLineW` oracle, its rule is: an argument is wrapped in `"` only
when whitespace appears at a position preceded by an **even** number of `"`
characters, and an embedded `"` is copied through **unescaped**. Both halves
corrupt silently, at exit 0 — the loop's own relaunch passed
`--command=claude --dangerously-skip-permissions --continue "read go.md and go"`
and ghoztty received `--command=claude … --continue read` plus `go.md`, `and`,
`go` as three stray positionals, so every relaunched session came up with no
loop prompt and nothing said so.

**No escaper fixes this**, and that is a proof rather than a failed attempt.
Escaping `"` as `\"` leaves the `"` character in place, so it still counts
toward PowerShell's parity while the CRT no longer treats it as structural: for
text whose first whitespace is preceded by an ODD number of quotes — `"a quoted
phrase" then more`, an entirely ordinary title or banner — PowerShell declines to
wrap, the CRT splits the argument at the spaces, and the structural open quote
that would fix it adds a second `"` and flips the parity straight back.

So build the command line yourself and hand it to `CreateProcess`:
`ConvertTo-NativeArgToken` / `Invoke-NativeExact` in `scripts\lib\NativeArgv.ps1`
(dot-sourced by `loop-session.ps1`, so the loop, the lock, the upgrade and the
watchdog all have it). That is total, and it fixes every flag of every verb at
once rather than one `--<field>-file=` at a time — which is why this did NOT
grow a `--title-file` / `--banner-file` pair: the defect is in our PowerShell
call sites, not in the product, and a CLI flag is a cross-platform obligation
(the T141 rule) bought to work around one shell. `+send-keys --keys-file=`
stays the transport for a PROMPT, whose bytes must skip key notation as well as
quoting and can exceed a command line's 32767-character cap.
`Invoke-NativeExact` also settles T663 for its callers: reaching CreateProcess
directly captures a GUI-subsystem `ghoztty.exe`'s stdout with no `2>&1` merge,
so a stderr line can no longer land inside a `+list --json` a script parses.
Acceptance: `test\win32\cli-argv-fidelity.ps1`, whose section D re-sends every
payload the old way and requires it to arrive CORRUPTED — a payload that was
never at risk proves nothing — alongside a safe payload that must survive both
ways.

**A section the suite SKIPPED is named in the line anybody reads** (T219).
Skipping is legitimate — pwsh is not installed, there is no network, a release
build compiled the debug oracle out. A skip the RESULT cannot see is not: it is
an un-run assertion wearing a green hat, and an assertion inside one can rot for
months. `ipc-version.ps1` asserted the About box was a `#32770` MessageBox long
after it became a native `GhozttyConfirmDialog`, and every run still printed
`ALL PASS` because the foreground grab kept losing and the whole palette section
took its SKIP branch (T217 found it by making the chord land). Since the loop
reads exactly ONE line (`| Select-Object -Last 1`), a `(2 section(s) SKIPPED)`
line printed *above* the verdict is invisible to the only reader there is — five
scripts printed one there. So the count goes in the verdict itself:

```powershell
Write-Host 'SKIP  pwsh: not installed on this box'; $script:skipped++
...
"ALL PASS$(if ($script:skipped) { " ($script:skipped SKIPPED)" })"
"ALL PASS (12 assertions$(if ($script:skipped) { ", $script:skipped SKIPPED" }))"
```

Consumers match `ALL PASS` as a substring, so the suffix breaks nothing.
Exemptions are narrow and stated: a site that prints and immediately `exit`s is
its own last line, and a `# skip-audit: <reason>` marker is the same
state-your-intent convention `# persistence:` and `# exitcode-audit:` use.
Analyzer: `test\win32\lib\SkipAudit.ps1`, which reports `unreported` (skips
exist, the verdict is silent) and `uncounted` (a site the counter misses — a
number that under-reports is worse than no number, because it reads as
audited). Acceptance: `test\win32\skip-visibility.ps1`, whose `$SkipAuditPending`
list of not-yet-converted scripts can only SHRINK — an entry that no longer
violates fails the run just as an unlisted violator does.

**And a script that PRINTS failure EXITS failure** (T221). The verdict line is
for the human; the exit code is for everything else, and they used to be able to
disagree. `chooser-menu.ps1` and `host-settings.ps1` ended with a bare `if …
{ "ALL PASS" } else { "$fail FAILURE(S)" }` and no `exit` in sight, so a run with
red assertions fell off the end with `$LASTEXITCODE` at 0 — correct on screen, a
pass to any suite driver, `; if ($?)` chain or CI that scored it. (`config-errors.ps1`
had the identical bug, fixed in T217; all three are fixed, so what T221 delivered
is what keeps them fixed.) The rule runs **both** directions: the failure path
must terminate the script nonzero, AND the pass path must not fall into the
failure verdict on its way out — dropping the `exit 0` from the suite's
early-return shape makes a *green* run announce `FAILURE(S)` and exit 1.

Analyzer: `test\win32\lib\VerdictExitAudit.ps1`, reporting `fallthrough` (the
defect), `exits-zero`, `pass-falls-through` (the other direction) and
`no-verdict`. It reads the **AST**, unlike its two sibling audits, and that is
load-bearing rather than stylistic: in most of this suite the exit shares the
verdict's line (`else { "$fail FAILURE(S)"; exit 1 }`), so a line-oriented reader
must decide what "near" means — the first draft of one reported 128 of 160
scripts. Branch membership is a structural question, so ask the parser. What it
deliberately does not claim is a **computed** exit code (`exit ([int]($failures
-gt 0))`, which two scripts legitimately use); section C of the acceptance script
measures real codes on the wire instead, both shapes and both directions, with
the unfixed shape as a negative control. Exemption: the same stated-intent
`# verdict-audit: <reason>` marker, carried today only by `ipc-fake-server.ps1`,
a helper process with nothing to score. Since T1119 the same marker, in the
file's leading comment block, is also what keeps `scripts\suite-run.ps1` from
running a helper as a test (run bare, that one bound the user's live pipe).
Acceptance: `test\win32\verdict-exit-audit.ps1`, whose `-TeethCheck` plants a real violator
inside the swept directory and requires the sweep to find it.

**Those exit codes only reach you if you do not pipe them away** (T982). The
scripts hold up their end; the way an agent runs them routinely does not. In a
POSIX shell `powershell -File x.ps1 | tail -5` reports **tail's** status, so a
run that died mid-way reads as 0 — which is how T1000 came to claim that a floor
run "died mid-lane and STILL EXITED 0" when `-File` had in fact exited 1. Worse,
PowerShell cmdlets are not commands in that shell: `... | Select-String error`
fails with `command not found` while the powershell child **keeps running**,
output going nowhere, so a lane looks like it failed instantly and is still
burning a core when the next one starts. Redirect and then filter —
`powershell -File x.ps1 > out.log 2>&1; echo "EXIT=$?"; grep -E 'PASS|FAIL' out.log`
— and gate on the OUTPUT, which is why every script here ends in one parseable
verdict line.

**And a run that asserted NOTHING is not a pass** (T271). The three audits above
all assume a run happened; this is the one that asks whether it did. A
precondition fails — a port still held by the previous run, a shell flavor not
installed on this box, a staging build missing, no usable `HKCU\Environment\Path`
entry — every assertion is dropped, and the last line still reads `ALL PASS
(0 assertions, 1 skipped)` over exit 0. A run that proved the feature works and
a run that never looked at it are then indistinguishable to the loop, to a suite
driver, and to a human reading a wall of green.

The invariant lives in one place, `test\win32\lib\TestScore.ps1`:
`Write-TestVerdict` owns the verdict wording AND the exit code, and answers three
different pieces of news rather than two — `ALL PASS (N assertions[, K
SKIPPED])` at **0**, `N FAILURE(S)` at **1**, and `ASSERTED NOTHING` at **2**,
because "the product is broken" and "the harness measured nothing" are not the
same result and a caller should not have to parse prose to tell them apart.
Existing consumers are unaffected: they match `ALL PASS` as a substring of the
last line and read any nonzero code as red. `-MinPass` is the strong form (a run
scoring 3 of its 30 assertions reports `ASSERTED TOO LITTLE` and also exits 2);
`-NoExit` returns the verdict instead of exiting, which is how `ipc-p1`–`p3` tee
their failure line into a transcript. `Write-TestAssertedNothing -Reason` is the
sugar for a precondition that failed before anything could be measured.

The sweep is `test\win32\lib\AssertedNothingAudit.ps1` — AST-based, for the
reason `VerdictExitAudit` is — enforcing two kinds at zero: `zero-count` (a
verdict hardcoding a zero count) and `early-green` (a pass verdict that ends the
run with exit 0 anywhere but the final verdict, i.e. an abort branch scoring the
whole run green). A third, `uncounted-final` — a final verdict that prints no
count at all, so nothing can tell a full run from an empty one — is reported with
its number under a ceiling that may only fall, rather than as a 37-name allowlist
nobody would read; **T775** converts those onto the scorer and then promotes the
kind. **A new harness starts on `Write-TestVerdict`** — the ceiling went 2 OVER
for eight days (T962) because the four filed after it was set each hand-rolled
their own verdict, and the fix for an exceeded ceiling is to convert scripts, not
to raise the number. Exemption: the same stated-intent `# asserted-nothing-audit: <reason>`
marker. Acceptance: `test\win32\asserted-nothing.ps1` (the scorer on the wire as
real processes, the analyzer against fixtures both directions, the suite sweep),
whose `-TeethCheck` synthesizes a violator so the sweep keeps its teeth once the
suite is clean.

**And a run that DID NOT FINISH is not a pass either** (T1039). The rule above
asks whether a run asserted anything; this one asks whether it got to the end.
Almost every script here wraps its body in a top-level `try { … } finally { … }`
with **no catch** — the finally is how the app, the agent and the test desktop
get cleaned up. Under `$ErrorActionPreference = 'Continue'` a *statement*-
terminating error inside that try (a division by zero, a bad cast, a method on
`$null` — `Get-Content -Raw` answers `$null` for an empty file) unwinds the try,
runs the finally, and then **execution continues with the statements after it**:
the guard stamp and the verdict, with the failure count still 0. Measured in
T329 on `activity-monitor-dialed.ps1`: a `.Trim()` ended the run at the top of
its last section and the script printed `ALL PASS (27 assertions)` and STAMPED.
95 of 155 scripts were in that exact shape. (`throw` is *script*-terminating and
therefore harmless here — it ends the run with no verdict at all.)

The invariant lives beside the one above in `test\win32\lib\TestScore.ps1`:
**dot-sourcing it ARMS the run**, `Complete-TestBody` as the **last statement of
the top-level try body** marks it finished, and `Write-TestVerdict` refuses a
green verdict without it — `RUN DID NOT FINISH (N assertions passed)` at exit
**2**, the same "the harness measured nothing" news as ASSERTED NOTHING. Arming
is the dot-source rather than a call to remember, because a rule that only
protects the scripts that opted in protects nobody; and the marker is checked
*last*, so it only ever speaks over a verdict that would otherwise be green —
FAILURE(S), ASSERTED NOTHING and ASSERTED TOO LITTLE keep their own wording.
The **stamp** is gated in the same breath: the marker publishes
`GHOZTTY_TEST_BODY` (`pending` → `complete`) into the environment, and
`scripts\guard-due.ps1 update` — a child process of the harness — refuses to
write a stamp while it reads `pending`, because the stamp is the half that
outlives the run. Put the marker **before** the stamp block in scripts that
stamp after their try. `-IgnoreRunState` is the one hatch, for
`test\win32\guard-due.ps1`, whose subject *is* stamping; it prints that it was
used.

A body can also FINISH having scored nothing — the `& { } | Tee-Object` shape
puts `Complete-TestBody` after the teed block, so a body that died inside it
still reads `complete` (T2306). So the marker also publishes
`GHOZTTY_TEST_PASSES`, read from the script's own `$script:passes` /
`$script:pass` counter, and `update` refuses at 0 (`STAMP REFUSED: the calling
run asserted nothing`) without touching the stamp or the guard's ack. Count
into one of those two names. The live transcript `New-TestTranscript` hands
out is per process (`ghoztty-<name>-last-<pid>.log`), so concurrent copies of
one harness — parallel workers, the other lane, a hand run — never share it.

The sweep is `test\win32\lib\BodyCompleteAudit.ps1` — AST-based — enforcing that
every top-level try in a scored script either **scores its own throw in a
`catch`** (T329's shape) or **ends in `Complete-TestBody`**, and that every
scored script marks completion somewhere (`missing`, `uncaught-try`,
`silent-catch`, `parse-error`, all at zero). Only a *measured* try is judged:
one whose body can lose assertions, derived per file from what that file's own
helpers do to a pass/fail/skip counter, so the `try { $x = [int]$s } catch { $x = 0 }`
idiom is not reported. Scope is the 58 scripts scored by `Write-TestVerdict`;
the rest hand-roll their verdict and arrive under this rule as **T775** converts
them. Exemption: the same stated-intent `# body-audit: <reason>` marker.
Acceptance: `test\win32\body-complete-audit.ps1` (the scorer on the wire as real
processes, the stamp gate against a throwaway repo, the analyzer against
fixtures both directions, the suite sweep), whose `-TeethCheck` plants a real
violator so the sweep keeps its teeth.

**A script that cannot START is scored too** (T586). `chrome-theme.ps1` shipped
calling `Test-ExeIsDebugBuild`, a function that exists nowhere in this repo, and
died at line 299 before its first assertion - for a week, because nothing runs
these scripts but a person deciding to, and a script that cannot start reads
exactly like a script nobody ran. `test\win32\command-resolve-audit.ps1` asks
the one question that catches it: **every command name an acceptance script
writes down must resolve** - to a function it defines, a function in a file it
dot-sources (transitively; `Join-Path $PSScriptRoot` and `"$Repo\..."` shapes
are both understood), a cmdlet or alias, or an external program on a fixed list,
so the verdict does not change with the box's PATH. It reads the AST, launches
nothing, and takes about twenty seconds over all 291 roots.

`lib\*.ps1` files are audited **through their consumers** rather than on their
own: a library legitimately calls its siblings' helpers, which the consuming
script dot-sources. B3 reports any library no root reaches, so that consequence
is visible rather than assumed away. The three scripts that load helpers by a
variable path, `Invoke-Expression` or `[scriptblock]::Create` have every `.ps1`
literal they mention treated as dot-sourced - generous on purpose, and narrower
than exempting the file. Exemption: the stated-intent `# resolve-audit: <reason>`
marker. `-TeethCheck` plants a real violator and requires the sweep to name it.
The guard-due row `command-resolve` covers `test\win32\*.ps1` and its libraries,
so touching any script here makes the sweep due and `parity-tasks.ps1 validate`
fails until it has run.

Its first sweep found a second live instance: `release-artifacts.ps1` had one
if/elseif/else chain pasted twice, so the second `} elseif (...) {` parsed as a
**command named `elseif`**. Zero parse errors, a green-looking file, and a run
that threw two thirds of the way through section B with B5-B9 unmeasured.

**And there is exactly ONE way to put the box back to empty** (T248, T351). A
script never writes its own kill of the app under test or its sibling agent:
`Stop-RepoGhoztty` in `test\win32\lib\CleanSlate.ps1` is it, with `-AppOnly` /
`-AgentOnly` for the two narrower scopes, `-ScopeToLineage` for a suite that
owns its own agent lineage (T691, below), and `Reset-GhozttyTestState` on top
when the debug restore state must go too. It matches the EXACT ExecutablePath of the
exe under test and refuses outright an exe that is not under the repo — the
guarantee no private copy ever had, because they all filtered and none of them
refused. This rule has been paid for twice: T248 hoisted the reset and converted
19 scripts, and three weeks later **133** scripts carried a private copy again
under six different names, four of them redefining `Stop-RepoGhoztty` itself so
the private body won inside that process. Two divergences were live in them —
`$_.CommandLine -like '*zig-out*'`, which also kills a detached instance running
from `zig-out-release` (T53b), and app-only copies that left the agent holding a
PTY, so a previous run's pane survived and `+new-window --target=` FOCUSED it
instead of running this run's fixture. Litter that is genuinely one script's own
(a relay stub, a fake agent, marker-ping shells) stays local; the app and its
agent are everybody's. Sweep: `test\win32\lib\CleanSlateAudit.ps1`, reporting
`private-kill` and `empty-exemption` at zero over every harness script, plus a
caller that never dot-sources the library and a script that redefines the shared
name. Exemption: the same stated-intent `# cleanslate-exempt: <reason>` marker,
and a *reasonless* marker is itself a finding so it cannot become a rubber stamp.
Acceptance: `test\win32\cleanslate-audit.ps1`, whose `-TeethCheck` plants a real
violator.

**And the endpoint a script isolates onto is unique to the RUN** (T441, T352).
`Set-GhozttyTestIsolation` is the preferred form and has always appended `$PID`;
the hand-rolled half of the suite wrote `$env:GHOZTTY_PIPE_SUFFIX = '-vptest'`
and 131 scripts pinned one endpoint for all time that way. That isolates the
script from the user's terminal and from its neighbours, but not from its own
previous run: an instance leaked by a run that died before its cleanup is still
answering there with its windows and their `--target=` names registered, and
`+new-window --target=<name>` is idempotent BY DESIGN — it FOCUSES a name it
finds. The next run then grades last run's screen and passes. Keying the suffix
on `$PID` closes that for every name the script registers, now and later, at one
site per script — which is why the `--target=` names themselves were left alone
rather than each given a run-unique prefix of their own. Exemption: a
`# isolation: shared - <why>` marker for a script that genuinely needs an
endpoint a second process names by hand, and a reasonless marker is itself a
finding. Acceptance: `test\win32\isolation-meta.ps1` section C, with synthetic
controls A6–A10 and a real-tree teeth check in T352's own validation.

**And an oracle must read the same text wherever it runs** (T526, T531, T883).
The audits above ask whether a run happened and whether it scored itself
honestly. This one asks whether what it MEASURED was real. `2>&1` does not merge
bytes: it wraps each of a native command's stderr lines in an **ErrorRecord** and
puts the object on the pipeline, so `... 2>&1 | Out-String` hands the FORMATTER
the oracle's input — and formatting is a property of the host. The same
`git --nosuchflag` capture measured 774 characters in this box's tool session
(buffer width 134) and 778 in a consoleless child (width 120), because the
`NormalView` block it pads the message with is wrapped to the host's width and a
phrase an assert matches can land across a wrap. In a host PS 5.1 cannot format
for at all the record renders **blank**: that is what hid 14 red stderr-text
asserts in `viewer-panes.ps1` behind one apparently-stale failure, all of them
silently comparing against `''` (T526). The flip side is worse than a plain red —
the unfixed spelling works in a real console, so the same script is green by hand
and blind in the loop.

Stringify each object BEFORE the formatter and the formatter leaves the path
entirely, since `Out-String` passes plain strings through verbatim (measured: a
300-character string survives it unwrapped at any width):

```powershell
$out = (& $exe @VerbArgs 2>&1 | ForEach-Object { $_.ToString() } | Out-String)
```

`cmd /c "exe args > file 2>&1"` is the other host-independent shape — bytes on
disk, written by cmd, PowerShell never holding an object — and is what
`cli-unknown-flag.ps1` and `ipc-target-exists-note.ps1` use. A PowerShell
redirect to a FILE (`*> $log`) is NOT one of them: it formats on the way to disk
the same way, which is how a launcher refusal that was in fact printed reached
`upgrade-no-fork.ps1`'s L24 as `''` (T531).

The error stream is not the only one that does this. `6>&1` — how a script
captures a PowerShell helper's `Write-Host` output — puts **InformationRecords**
on the pipeline and `Out-String` wraps them at the host width just the same:
measured, a 300-character `LEAK …` line came back with a newline through it and
a `-match` on the whole phrase failed, while the stringified capture kept it
whole. Five sites in the leak-sweep and cache-heal harnesses were in that state,
and no grep for `2>&1` would ever have found them.

The sweep is `test\win32\lib\StderrCaptureAudit.ps1` — AST-based, so a `2>&1` in
a comment or a here-string is not a finding and a stringify three elements
downstream still counts — enforcing `merged-formatted` (a merged stream reaching
`Out-String`/`Format-*` unstringified) at zero across `test\win32\*.ps1` **and**
`test\win32\lib\*.ps1`; the lib is swept because one of T883's 56 converted sites
was in `lib\BuildMode.ps1`. A second kind, `merged-to-file`, is reported under a
ceiling that may only fall rather than enforced: most such sites discard to a
file nobody reads back, and only a human can say which are oracles. Exemption:
the same stated-intent `# capture-audit: <reason>` marker. Acceptance:
`test\win32\stderr-capture-audit.ps1`, which measures both shapes live before it
scores anybody, and whose `-TeethCheck` synthesizes a violator so the sweep keeps
its teeth once the suite is clean.

**And a COUNT has to be able to come out wrong** (T794). The audits above ask
whether a run happened and whether what it measured was real. This one asks
whether an assertion that reads like arithmetic can fail at all. PowerShell 5.1
unrolls a collection on the way out of a function, so a helper that returns ONE
element hands the caller the element itself — and `.Count` on a `PSCustomObject`
is `$null`, because the scalar Count/Length property PS 3.0 added does not cover
PSObject-wrapped custom objects (a string or a hashtable does answer 1, which is
why the trap survives a REPL experiment). `$before = (Get-TopWindows $pid).Count`
then compares `$null` with `$null` and passes whatever the product did: that is
what `chooser-open-chord.ps1` printed on its first run, `( -> )`, on both of its
"and no plain terminal window was opened instead" assertions. Measured here:

```powershell
(Get-One).Count     # -> $null     one element, unrolled
(Get-Two).Count     # -> 2         which is why review sees nothing wrong
@(Get-One).Count    # -> 1         the wrap at the POINT OF USE is the fix
```

The `@()` INSIDE the helper does not survive the return. What DOES is the comma:
`return , @(...)` wraps the array in a one-element outer array, this suite's
existing defence in 49 files, and a count off such a helper is already right —
so `@()` around THAT call is a new defect (`@(CommaTwo).Count` answers 1). A
mechanical pass that did not know the difference turned four green audits red on
2026-09-16 before the floor caught it, which is the whole argument for the sweep
knowing it instead of the author remembering it.

The sweep is `test\win32\lib\UnrollCountAudit.ps1` — AST-based, over
`test\win32` **and** `scripts` — with two kinds: `unwrapped-call`
(`(Get-Thing ...).Count` where `Get-Thing` is a repo helper whose output can be
an array) and `unwrapped-var` (`$v = Get-Thing ...` then `$v.Count`, bound to the
NEAREST preceding assignment). A local definition shadows the repo-wide index in
both directions, since `Findings` is defined in four audits and only one of them
is comma-protected. Exemption: the stated-intent `# count-audit: <reason>`
marker. The existing population is a per-file ratchet
(`unroll-count-audit.baseline.json`, 151 sites over 35 files, worked down by
T1617); a file above its baseline fails, and so does one below it. Acceptance:
`test\win32\unroll-count-audit.ps1`, whose section B measures the trap on this
interpreter before it scores anybody and whose `-TeethCheck` re-plants it.

**And a COMPARISON cannot lean on a value an earlier assertion may not have
produced** (T1401). PowerShell's relational operators coerce `$null` rather than
throw: `5 -gt $null`, `5 -ge $null`, `$null -lt 5` and `$null -le 5` are all
`$true`. So when assertion A (`Assert ($null -ne $before) ...`) fails and the
harness carries on, assertion B (`Assert ($after -gt $before) ...`) passes for
free, and the run reports one red instead of two — the interesting half,
silently disarmed by the boring half. That is what T1392 found in
`viewer-feedback.ps1`. The rule:

- **An assertion that reads a value an earlier step may not have produced guards
  it in its own expression** — `Assert ($null -ne $before -and $null -ne $after
  -and $after -gt $before)` — or the harness stops at the step that failed
  (`throw`, `Write-TestAssertedNothing`). Guard BOTH sides even when only one
  direction is vacuous: the next edit flips `-gt` to `-lt`.
- **A window, control or child that the app creates asynchronously is looked up
  in a bounded poll, never one sample** — WebView2's `Chrome_WidgetWin_*` arrives
  after the host it hangs off. The sibling lookups in the same file are the
  pattern to copy.
- `-eq $null` / `-ne $null` with the variable on the LEFT filters an array
  instead of testing it; write `$null -ne $x`.

The 2026-11-10 sweep (T1401) over all 503 scripts found three vacuous comparisons
(`viewer-feedback.ps1` arms D, `chrome-theme.ps1` G2) and no unpolled async
window lookup; `dpi-change.ps1` B3/B4 read a guarded value but are safe because
the script throws at the baseline. A full check is not mechanical (whether a
helper can return `$null` is data flow), but the two precise shapes — a variable
an earlier assertion null-tested, and a helper with an explicit `return $null`
— are T2886, as a new kind in `UnrollCountAudit.ps1`.

**A DIP length is converted to pixels with `Get-TestChromeDip`** (T1020). The
layout modules round with Zig's `@round` (half away from zero); PowerShell's
bare `[Math]::Round(x)` and an `[int]` cast both round half to even, so a
script that converts with either measures a pixel the app never drew whenever
`dip * scale` lands on .5 - 4 DIP at 112.5%, 18 DIP at 125%, any odd DIP at
150%. `test\win32\lib\ChromeGeometry.ps1`'s `Get-TestChromeDip` is the one
conversion. `test\win32\dip-rounding-audit.ps1` sweeps the idiom over every
script (kinds `bare-round`, `int-cast`, and `shadow` for a second
`Get-TestChromeDip`), lists private `Px` copies as an informational hoist
list, and ratchets the existing population per file
(`dip-rounding-audit.baseline.json`, worked down by T1931). Exemption:
`# dip-audit: <reason>`. What it cannot catch: a number the module COMPOSES
from separately-rounded terms must be composed the same way in the script -
round each term, then add (T314's `text_x`).

**A hook whose doc comment names its caller must have one** (T1034). T1031
found `Surface.signalFrameDrawn` documented "called by the renderer thread
after SwapBuffers" with no call site anywhere, so the wait it fed expired on
its timeout every frame from the day it was written, with every lane green.
`test\win32\unwired-hook-audit.ps1` holds every `///`-documented fn, field or
const under `src\apprt\win32` and `src\remote` whose comment says "called by",
"set by", "posted by" and the like to its word - its name must appear on a
code line somewhere in `src\` outside its declaration and outside a `test`
block (a test is not the caller the comment promises) - and every `WM_APP_*`
message to having both a handler and a sender. No registry and no baseline:
it was zero on arrival, so a finding is new and is fixed by wiring the caller
or deleting the hook with its comment.

**A seam you SET is a statement that the unset case is untested** (T796). Every
GUI section of `test\win32\relay-account.ps1` set `GHOSTTY_GOOGLE_CLIENT_ID` —
legitimately, because a fake relay needs a fake id — and so the configuration
every real user runs, no id at all, was never once launched. A Sign in button
that could not work read as a fully tested feature for months (T747). Any
env/registry/file seam that makes a flow reachable also makes its absence
invisible, and the absent case is usually the one that ships.

What cannot be automated is the judgment: `GHOZTTY_PIPE_SUFFIX` unset is the
user's live endpoints, which the harness is forbidden to touch, while
`GHOSTTY_GOOGLE_CLIENT_ID` unset is a dialog the user meets every day. So the
ENUMERATION is mechanical and the CLASSIFICATION is a reviewed file. Every env
var that `test\win32` sets and `src\` reads (78 at the 2026-09-16 sweep) has one
entry in `test\win32\seam-audit.registry.json` giving what the seam does
(`isolation` / `tuning` / `fault` / `non-default` / `enable`) and — the part the
rule is actually about — what happens to the state it hides:

- `shipped-elsewhere` — the unset state is what every OTHER run already uses.
- `armed` — reached only if somebody aims at it, and `unsetArm`
  (`<script>::<marker>`) names the arm that does; the marker must still be in
  that script, so an arm renamed away fails instead of quietly meaning nothing.
- `gap` — nothing exercises it; `gap` names the OPEN task (T1619, T1620).
- `unreachable` — cannot be exercised here by design (live endpoints, a real
  network service), with the reason in `note`.

**Adding a seam means adding its entry**: a new script that sets a
product-read variable fails the audit as `unregistered` until somebody says
which of those four it is. The gap count is a ceiling that may only fall.
Acceptance: `test\win32\seam-audit.ps1` (`-TeethCheck` re-plants each defect,
`-UpdateCeiling` in the commit that closes a gap).

**And a harness nobody RAN proves nothing either** (T783). The five audits above
all ask what a run said; this one asks whether the run happened at all. Outside
the P1–P3 floor an acceptance script is run when somebody remembers it, so a
harness can go red against code that changed under it and stay red unnoticed:
`b64c3e8aa` prefixed every `scripts\go-loop-lock.ps1` message with an ISO
timestamp, 26 assertions in `test\win32\go-loop-guard.ps1` anchor on the answer's
first word (`^ACQUIRED`, `^held`, `^stale-dead`), and the whole guard was red for
a day against a lock script that was working perfectly. The loop's supervisor is
the one thing whose failure nothing else can catch, which makes its harness the
worst place in the tree for that gap.

`scripts\guard-due.ps1` answers the question from a **committed stamp**: a
coverage table maps a harness to the files it is ABOUT (the `go-loop` row covers
`scripts\go-loop-*.ps1`, `scripts\loop-session.ps1` and the harness itself), a
clean green run of that harness stamps the SHA-256 of each of them, and `check`
compares the tree against the stamp — `GUARD CURRENT` when they match,
`GUARD DUE` naming each file that changed, appeared or vanished when they do not.
Four consequences it was built for:

- **It is a change gate, not a schedule.** A stamp never goes stale with time,
  and a file edited and edited back is not due. Hashing is over CRLF-folded,
  BOM-stripped bytes, because `.ps1` carries no `text` attribute in
  `.gitattributes` — a raw hash would report every file as changed on a
  differently-configured clone, and a gate that cries wolf is a gate nobody
  reads.
- **The stamp is committed**, so the question travels with the change: a
  `git pull` bringing in a loop-script edit made on another seat reads as DUE
  here, which is exactly what a local mtime or a "did this turn touch it" check
  cannot see.
- **Only a CLEAN green run stamps.** A red run leaves the stamp alone (red must
  stay due), and so does a run with skipped sections — a stamp written over
  unmeasured code is the green hat the T219 audit exists to refuse.
- **Two wirings, deliberately different in force.** `go-loop-exec.ps1 claim`
  (go.md step 0) REPORTS and never fails, because a claim that could exit
  nonzero over a stale stamp would wedge the loop, which is the disease and not
  the cure; `parity-tasks.ps1 validate` (go.md step 6, before every commit)
  FAILS, because that is where the remedy — run the harness, or fix what it
  catches — is the work this exists to cause. `-NoGuardDue` is the stated-intent
  hatch; it prints that it was used **and names which rows it excused** (T1189),
  so a turn excusing a harness that cannot run here and a turn excusing a RED
  one no longer leave identical evidence behind them.
- **A row this box cannot answer is `Advisory`** (T1189). The
  `release-artifacts-packaging` row asks whether the MSI still compiles, which
  needs wixl — Linux tooling, therefore Docker, which is deliberately kept down
  on this box. It was due after every `build-msi.sh` edit and the only way past
  the gate was `-NoGuardDue`, every time; a hatch pressed every time carries no
  information. An advisory row is reported everywhere a blocking one is (as
  `GUARD DUE (advisory) …`) and counted against nothing. That is a
  de-escalation, not a hole: `install-launch` covers the same file and still
  blocks, sections B5–B7 of `release-artifacts.ps1` parse the generated WXS
  without Docker, and fork-ci compiles the package on every push while
  `validate` already fails on a red CI verdict (T1219).
- **A row may be cleared from the build machine** (T1189):

  ```
  powershell -NoProfile -File scripts\guard-due.ps1 stamp-ci -Guard release-artifacts-packaging
  ```

  A row declaring `CiEvidence` names the workflow and job whose green run proves
  what the local harness would have. `stamp-ci` finds a successful run of that
  JOB (a green run with the job skipped proves nothing), checks that every
  covered file **at that run's commit** hashes the same as the file on disk now,
  and only then stamps — recording the run url and sha as the stamp's
  provenance, so the `GUARD CURRENT` line says the proof came from CI rather
  than from here. There is no hatch past the content check: a stamp taken from a
  run that built other bytes is the exact lie this mechanism exists to prevent.
- **A harness with no row is counted, not found by accident** (T996). `check`
  can only speak for harnesses that have a row, so the gap used to surface one
  harness at a time (T884, T967, T972, T981, T993). `uncovered` asks the
  inverse:

  ```
  powershell -NoProfile -File scripts\guard-due.ps1 uncovered
  ```

  It sorts every top-level `test\win32\*.ps1` into *has a row*, *harness-floor
  member* (the `harness-floor` row runs them all), *stated exemption*
  (`$UncoveredExempt`, each with its reason — the P1–P3 floor today), or
  **uncovered**, and prints `GUARD COVERAGE <n> of <total> harnesses have no
  row`. An exemption is a claim and is checked: one naming a script that is gone,
  or one that has since grown a row, reads `EXEMPT STALE`. "Nobody has written
  the row yet" is not an exemption; it stays in the count. It is deliberately
  wired into no gate — the number is read at daily triage (go.md step 0.6) and
  worked down by adding rows. When you add a harness, give it a row in the same
  change and the number does not move.
- **A row may declare what its harness reaches** (T2790). By default any byte
  of a covered file moving makes the row due, so one constant changed in a file
  45 rows list (`Window.zig`) obliges 45 harnesses. A row can add
  `Scope = @{ '<covered file>' = @('<decl>', ...) }`, naming the Zig
  `fn`/`const`/`var` or PowerShell `function` declarations the harness actually
  runs, and the stamp then records a scope hash of just those declarations
  (comments dropped). An edit outside all of them is excused, and the
  `GUARD CURRENT` line names the file with `outside scope`. The scope is a claim
  you make, so list the knobs the named functions read as well as the
  functions. A file the scope does not name, and every row without a `Scope`,
  stays byte-exact. A named declaration the file no longer has is a
  `GUARD TABLE FAULT` (the file then compares byte-exact again). Changing the
  list itself changes the hash, so widening a scope never clears an edit the
  last green run did not see. Section SC of `test\win32\guard-due.ps1` proves
  all of it.

It never runs a harness (that would put a multi-minute GUI-launching script
inside whatever called it) and never decides one PASSES — only that one has not
been asked. Acceptance: `test\win32\guard-due.ps1`, whose sections D and E
measure the two forces against each other (the same staleness must fail
`validate` and must not fail `claim`).

**Run the due set four at a time, not one at a time** (T1960). The command that
DOES run the harnesses `check` names is

```
powershell -NoProfile -File scripts\acceptance-parallel.ps1 due
```

which runs every blocking `GUARD DUE` row about four at a time (~16 minutes
serial on T1874). Each worker runs from its own mirror of the repo under
`<repo-parent>\.<repo>-par\w<n>` — a junction per top-level directory, a hard
link per top-level file, and its own `zig-out` of hard links to the real build —
so every path a script derives from `$PSScriptRoot` (the exe it launches, the
prefix its clean-slate kills) names that worker's copy, and its own
`LOCALAPPDATA`, `GHOZTTY_AGENT_INSTANCE` and `GHOZTTY_PIPE_SUFFIX` come from the
environment. A script is classified from its code (comments stripped):
**parallel** (in a worker), **main** (it hardcodes unscoped state such as
`local-agent-debug`, so it runs from the real repo, one main script at a time,
beside the workers), or **exclusive** (clipboard, HKCU, the installer, box-wide
leak counts, builds, nested harnesses — nothing runs beside it). Rules for you:

- **`due` does not re-run a row ACKED to an open task** (T3326). Its red is
  owned and `validate` already passes on it, so the sweep names it as
  `ACKED, not run (<task>, <status>)` and moves on. The turn whose claimed
  (in-progress) task owns the ack DOES run it, and `-IncludeAcked` runs every
  one. On 2026-11-30 that was 11 rows and 175-777s of script time per sweep.
- **A script that measures wall-clock cost declares `# @timing-sensitive`** in
  its header and then runs with nothing beside it; `# @parallel-unsafe` is the
  general opt-out. `classify -Scripts x.ps1` shows how a script will be run and
  why.
- **The same marker takes a box-wide lock** (T1982), so a second loop lane's
  compile cannot skew the measurement: `lib\CleanSlate.ps1` takes
  `Global\GhozttyTimingTest` for any caller carrying the marker and holds it
  until the script exits. A wait prints `TIMING LOCK WAIT` naming the holder,
  is bounded (20 min, `GHOZTTY_TIMING_LOCK_WAIT_MIN`), and a run whose wait
  ran out ends `ASSERTED NOTHING` (exit 2) without measuring. So a timing
  script **must load CleanSlate.ps1** — `test\win32\machine-lock.ps1` section H
  fails one that does not. `floor-lane.ps1 -Lane harness` likewise takes
  `Global\GhozttyHarnessFloor` (45 min, then it sweeps anyway and says so).
  Both live in `scripts\lib\MachineLock.ps1`.
- **The loop's zig builds take a build slot against that lock** (T2944): a
  build waits while a timing run holds it, and a timing run waits for the
  builds already running to finish (`TIMING LOCK WAIT: n build(s) running`,
  `GHOZTTY_BUILD_DRAIN_WAIT_MIN`) or ends `ASSERTED NOTHING`. Covered:
  `scripts\zig-build.ps1` and everything through `Invoke-ZigBuildHealed`,
  floor-lane lanes, the commit guard's build check. A bare `zig build` typed
  into a shell takes no slot, so build through `scripts\zig-build.ps1` when the
  other lane may be measuring. Section J of `test\win32\machine-lock.ps1`.
- **A row red beside others is re-run alone before the run ends.** Red in the
  pool and green alone prints `PARALLEL-SENSITIVE <name>` — add a marker to that
  script (or fix what it shares); the alone verdict is the one that counts, and
  only a green run stamps, as always.
- **The build is settled once, before any script starts** (T1961,
  `scripts\lib\AcceptanceFresh.ps1`). A `zig-out\bin\ghoztty.exe` older than
  the sources (BuildFresh's test) is rebuilt once in Debug and the witness
  written; a failed rebuild, or any stale exe under `-NoRebuild`, is
  `BUILD STALE - REFUSED, nothing launched` and exit 4. The per-script gate
  still stands behind it.
- **`-FailFast` starts nothing after the first red**: running scripts finish,
  the red is still confirmed alone, and `NOT RUN (...)` names the rest (exit 1 -
  a run that skipped scripts is never GREEN). `due` orders the most specific
  harness (fewest covered files) first. go.md step 3 has the turn's order.
- **An `@input-desktop-exception` script is never started** (T3839), by `due`
  or `run`: the list in `test\win32\lib\TestDesktop.ps1` is read through
  `scripts\lib\InputDesktopExceptions.ps1`, and such a job prints
  `NOT RUN (input-desktop-exception) <script>: <reason>` without making the run
  red. guard-due reads its row as advisory for the same reason, so it is owed
  until a person runs the script directly while the user is away - or a lane-a
  turn runs it inside D104's night window (00:00-04:00, user absent, display
  lit), asking `scripts\night-window.ps1 check` before each run (T3952; the
  card that owes it is parked `blocked(night window: ...)`). An entry
  whose reason opens `(T<id>) -<Flag> only:` refuses only the run carrying that
  switch (divider-flicker's `-Live`).
- `-Width 1` is the serial baseline (every script from the real repo, your
  environment), for comparing verdicts. `SCHEDULE VIOLATION` / exit 3 is a
  runner defect, never a script's. Acceptance: `test\win32\acceptance-parallel.ps1`
  (the planted cross-worker kill, the schedule, serial-vs-parallel verdicts).
- Worker roots persist between runs and are re-synced at the start of each.
  Never delete one with `Remove-Item -Recurse`: PowerShell 5.1 follows the
  junctions into the real repo. `Remove-AcceptanceWorkerRoot`
  (`scripts\lib\AcceptanceParallel.ps1`) unlinks them first.

**The audits above are one command, and one guard row** (T725). Every sweep in
this section — exit-code, skip, verdict, asserted-nothing, body-complete,
capture, resolve, reach, isolation, foreground — is a static read of the suite's
own source, and each one used to run only when the turn that wrote it remembered
to. That is not a hypothetical cost: on 2026-09-14 `skip-visibility.ps1` was red
against **13** unlisted violators with a pending list naming two (T1123), and
`asserted-nothing.ps1` was two over its unarmed-stamp ratchet (T1568). Both had
been red for weeks with every floor run green.

```powershell
powershell -NoProfile -File scripts\harness-floor.ps1 -List   # the set, and why each is in it
powershell -NoProfile -File scripts\harness-floor.ps1         # the FULL sweep (~24 min)
powershell -NoProfile -File scripts\harness-floor.ps1 -Scoped -PlanOnly   # what a per-turn sweep would run, and why
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane harness   # the per-turn SCOPED sweep, under the lane watchdog
powershell -NoProfile -File scripts\floor-lane.ps1 -Lane harness -HarnessFull   # the daily full sweep (go.md 0.6)
```

- **A stale app is rebuilt before the sweep, not scored red inside it**
  (T1571). Two members (build-mode-guard, build-fresh-guard) grade the repo's real `zig-out\bin\ghoztty.exe`
  (`NeedsApp` on their rows in `scripts\lib\HarnessFloor.ps1`), and
  `floor-lane.ps1 -Lane all` never builds the app, so after a `.zig` edit they
  used to go red on staleness ten minutes in. When the sweep selects one of
  them, `harness-floor.ps1` asks the T1961 question first: fresh is one line,
  stale is rebuilt once (Debug), and a failed rebuild - or a stale exe under
  `-NoRebuild` - stops the sweep before anything runs, naming the build to
  run. A source-only sweep never builds. Section I of
  `test\win32\harness-floor.ps1` fails a member that runs the real exe without
  the flag.
- **The per-turn sweep is SCOPED** (T1958). `-Lane harness` and the guard row's
  run line both mean `harness-floor.ps1 -Scoped`, which compares the tree with
  what the floor last verified green (`temp\harness-floor\verified.json`) and
  runs every member except the two `daily` ones (`test-reach-audit`,
  `command-resolve-audit`, ~11 min between them, 0 reds in 41 runs), plus any
  member whose own script changed. Every turn member sweeps every script, so
  that is the whole set that covers a script edit. It runs the FULL set instead
  when nothing is verified on the box, when a shared file changed
  (`test\win32\lib\`, the runner, the set, `suite-run.ps1`), or when the last
  green full sweep is over 26 h old — so a missed daily sweep is paid by the
  next turn, never skipped. Nothing changed since the last green sweep: no run,
  the floor stamps `CURRENT` and still ends on `HARNESS FLOOR: ALL PASS`, so a
  runner scoring the row reads it as green (T3278). The daily full sweep runs from the digest step
  (go.md 0.6); a green full sweep restarts that clock, a green scoped one only
  advances the fingerprint.
- **And the heavy members of a scoped sweep read only the changed scripts**
  (T1969). A scoped sweep only happens when no shared file changed, so every
  unchanged top-level script still scores what it scored when the floor last
  read it. The runner puts the changed top-level scripts in
  `$env:GHOZTTY_HARNESS_FLOOR_ONLY` for its suite run, and `foreground-audit`,
  `argv-hazard-audit`, `unroll-count-audit`, `neuter-audit` and
  `persistence-flag` (~8 of the scoped sweep's ~13 minutes) read just those,
  through `test\win32\lib\HarnessScope.ps1`. Each one also takes the list as
  `-Only`. They read the whole suite anyway when the list names a non-top-level
  file, names the audit's own script, or names a script that no longer exists.
  A scoped run never stamps its own guard row, and its last line says
  `(scoped: N script(s))`. What is left to the whole run: the ratchets'
  unchanged files (unroll-count judges only the listed files against their
  baseline entries, and keeps its cross-file index in
  `temp\harness-floor\unroll-index-cache.json`, keyed by content hash, so
  nothing goes stale), `scripts\` (argv-hazard and unroll-count each have their
  own guard row over it), and `src\` for neuter. `test\win32\harness-scope.ps1` proves each audit goes red on
  a changed script and does not read an unchanged one.

- **The set lives in `scripts\lib\HarnessFloor.ps1`**, one row per audit with
  the property it holds. Membership is a line: a static sweep over source or a
  pure-logic check of a shared gate — no GUI, no app launch, no `zig build`
  (which is why `test-filter-guard.ps1` is excluded and why the acceptance
  asserts that it stays excluded). Since T1572 the line is CHECKED for every
  row: section A9 of `test\win32\harness-floor.ps1` fails when a member's own
  source launches the repo's build or runs `zig build`
  (`Get-HarnessFloorLaunch`). `caller-anchor.ps1` (two GUI windows) and the
  live restore control now in `persistence-restore.ps1` left the set for
  guard-due rows, which is how a behavior script stands. That line is what keeps the whole set to
  minutes rather than hours - about 40 serially by 2026-10, which is why the
  floor runs its members four at a time (`-Jobs`, T1657) and why
  `floor-lane -Lane harness` takes the floor's declared 3600s budget as its cap.
- **It runs them through `suite-run.ps1`**, not a scorer of its own: per-script
  timeouts, the verdict contract, the leak sweep and the re-run-red-alone pass
  are already there, and a second implementation of any of them is a second
  thing free to disagree about what green means.
- **A red audit somebody has already filed is PENDING**, listed against its task
  in `$HARNESS_FLOOR_PENDING`: reported on every run, not a floor failure.
  Anything else red IS. The list may only shrink — an entry whose audit has gone
  green fails as STALE, which is what stops a baseline outliving the work it was
  a baseline for.
- **What makes it STANDING is the guard row, not the lane.** `harness-floor`
  covers `test\win32\*.ps1` and `test\win32\lib\*.ps1`, so touching any script
  here puts the floor DUE and `parity-tasks.ps1 validate` refuses the commit
  until it has been run green. `-Lane harness` is therefore deliberately NOT in
  `-Lane all`: the answer can only change when the sources change, guard-due
  already detects exactly that, and paying fifteen minutes on every floor run
  would buy nothing.
- **A red sweep is finished by re-running only its red rows** (T1955). Every
  full or scoped (T1958) run records what it found in `temp\harness-floor\last-full.json`, and
  when it is red it prints the exact `harness-floor.ps1 -Include '<red rows>'`
  command. Fix those, run that: a green re-run that covers every red row
  COMPLETES the full run and stamps the floor (`HARNESS FLOOR COMPLETED ...`),
  instead of costing another 16-25 minute sweep. It refuses — and says why —
  when the re-run misses a red row or is still red, the sweep is over 4 h old
  or already completed once, the red was structural (STALE / NOT RUN / ORPHAN),
  or any SHARED file changed since (`test\win32\lib\`, the floor runner and
  set, `suite-run.ps1`): every member loads those, so only a full sweep can
  clear them. Edits to top-level scripts — the fix itself — are allowed and
  listed.
- Acceptance: `test\win32\harness-floor.ps1` (guard `harness-floor-teeth`),
  which plants summary rows to prove each verdict — unexcused red, excused red,
  stale exception, an audit that never ran, an exception for an audit not in the
  set — and then runs one cheap audit all the way through for real.

**And the SUITE itself is one command now** (T361). The stamp above is per
harness; nothing could ever run the whole of `test\win32\` — 241 top-level
scripts, 136 of which drive a GUI — so a change to a shared harness library
(`lib\TestDesktop.ps1`, `lib\ChromeGeometry.ps1`, `lib\CleanSlate.ps1`) was
validated against the handful a turn happened to think of, and the rest were
found broken by whichever later turn opened one. T267's own Validation asked for
"the GUI suite twice back to back, and then in reverse order" and could not be
discharged, because there was no runner and nobody had measured what a pass
costs.

```powershell
powershell -NoProfile -File scripts\suite-run.ps1 list          # what is in the suite
powershell -NoProfile -File scripts\suite-run.ps1 -Set gui      # run them all
powershell -NoProfile -File scripts\suite-run.ps1 -Set gui -Order reverse
powershell -NoProfile -File scripts\suite-run.ps1 compare -Runs a\summary.json,b\summary.json
```

Each script is its own `powershell -File` child with its stdout and stderr in a
per-script log, scored by the verdict contract above — `pass` / `fail` /
`nothing` (exit 2) / `stall` (killed at `-TimeoutSec`) / `error` (an odd exit
code, or exit 0 with no verdict line, which is the T221 shape and must never
launder as green). Four properties are the ones that matter in practice:

- **It survives being killed.** Every row is written to `summary.json` the
  moment its script ends, so a sweep stopped at script 90 keeps 90 rows, and
  `-Resume <summary.json>` picks up from there. A suite this long is going to be
  interrupted; the design assumes it.
- **One hang costs one script.** The child is killed at the timeout, scored
  `stall`, and the sweep carries on.
- **It sweeps leaks between scripts** — anything still running out of the repo's
  `zig-out`, path-exact and repo-scoped the way `lib\CleanSlate.ps1` is — and
  reports which script leaked. A leaked instance poisons every script after it,
  and the one that leaks is rarely the one that then fails.
- **`compare` is what discharges an order-independence claim.** Forward,
  forward, reverse, then compare the three summaries: a script whose verdict
  moves is reading state a neighbour left behind.

**It is serial by default; `-Jobs 4` runs it side by side** (T1092). Every
script here resolves the app as `<repo>\zig-out\bin\ghoztty.exe` and
`CleanSlate` kills the app under test by exact ExecutablePath, so two workers out
of one `zig-out` would kill each other's app mid-assertion. `-Jobs N` avoids that
without editing a script: it hands the selection to the T1960 engine
(`scripts\lib\AcceptanceParallel.ps1`), where each worker runs from its own
mirror of the repo with its own hard-linked `zig-out`, `LOCALAPPDATA`, agent
lineage and pipe, and a script that cannot share (`# @timing-sensitive`,
`# @parallel-unsafe`, a box-global resource) runs alone. Scoring, `summary.json`
(which records `jobs`), the confirm pass and `compare` are unchanged, so
`compare -Runs <jobs4>,<jobs1>` checks that the two agree. The trade-off: the
leak and modal sweeps run once at the end instead of between scripts, so a
leak cannot be pinned on one script. When that attribution matters, run serial.
Acceptance: `test\win32\suite-run.ps1` (section W).

**A run outside a worker starts from default chrome preferences too** (T2726).
A serial, exclusive, confirm or hand run shares the real `%LOCALAPPDATA%`, where
the debug build remembers chrome tastes (`viewer_sidepanel_width-debug`,
`pane_sidebar-debug`, panel frames, palette history ...) - so one run's drag
used to be the next run's default (T2380 stayed red nine days on a card width).
Loading `lib\TestDesktop.ps1` now arms `lib\ChromePrefVault.ps1` on the real
folder only: the prefs are vaulted, reset to the design defaults, and put back
byte-for-byte when the last concurrent run exits (a killed run's are recovered by
the next). `GHOZTTY_TEST_CHROME_PREFS=keep` opts a hand run out. A new `-debug`
name in `src\apprt\win32` must be classified in the vault's table, or
`test\win32\chrome-pref-vault.ps1` (a harness-floor member) fails.

**A red script is RE-RUN ALONE before it becomes a task** (T1137). "The feature
is broken" and "the test is broken" produce exactly the same red row, and the
sweep of 2026-08-22 filed thirty-one tasks off its red rows without anyone
telling the two apart. The first EIGHT of those to be worked — T1102, T1103,
T1104, T1105, T1106, T1107, T1108, T1110 — were all the harness. Every one had
been priced P1 and written up as a user-facing outage ("Ctrl+T from a viewer pane
no longer opens a tab", "the menu bar disables Close Tab with two tabs open"),
and several were `ALL PASS` on the first re-run, before a line of product code
had been read. A turn each.

So the runner does it, and the answer is in the row rather than in someone's
memory of the run:

```powershell
powershell -NoProfile -File scripts\suite-run.ps1                       # confirms as it goes
powershell -NoProfile -File scripts\suite-run.ps1 confirm -Resume <run>  # an older summary
```

- **Every non-pass script is re-run once, on its own, at the end of the run.**
  Only the reds — a pass is never re-run, so the pass costs the reds' time and
  nothing else. The second run is scored by the same code as the first, and its
  log is kept beside it as `<name>.alone.log`, so two disagreeing runs can be
  diffed rather than argued about.
- **What it decides.** Green alone = an isolation, timing or harness defect,
  which is NOT a user-facing outage and must not be titled or priced as one. Red
  both times = a product-defect candidate, and it keeps its priority. Neither is
  proof; what the pass buys is that the person filing starts from two data points
  instead of one.
- **"Not re-run" is a third answer and never reads as the first.** A row nobody
  confirmed carries an empty `Reproduced`, and the table says `[alone: not
  re-run]` — the one thing a summary must never do is let "we did not ask"
  look like "it did not reproduce".
- **`confirm -Resume <run>` is the retrospective half**, filling the same fields
  into a summary written before the pass existed. That is how a queue of tasks
  already filed off an old sweep is re-priced from evidence.
- **A resumed sweep does not re-confirm what already has an answer**, so the
  pass is idempotent across the interruptions a multi-hour sweep collects.

Acceptance: section P of `test\win32\suite-run.ps1` (a fixture script that is red
once and green after, one that is red however often it runs).

**A web page is tested by CLICKING it, against a stub, with the driver injected**
(T565). The tracker dashboard is the one HTML surface here, and until now its 74k
of inline JS was covered only by "does the script parse" plus the HTTP surface
underneath it: a control that rendered fine and did nothing was found by a human
clicking it. `test\win32\dashboard-dom.ps1` is the shape to copy for any page:

- **Drive the real page in a real browser.** Headless Edge with
  `--virtual-time-budget=<ms> --dump-dom`, and the verdict written into the DOM
  where the dump can read it. No mock DOM: the subject is the page as shipped.
- **Serve it from a STUB, never the live server.** The buttons that matter here
  POST to `/api/status` and `/api/resolve`, which rewrite real task files, and
  the live payload has no guaranteed blocked task, armed watch, stale row or open
  decision to click. `test\win32\lib\dashboard-stub-server.js` serves the real
  page bytes plus a payload captured from the REAL builder
  (`node scripts\task-dashboard.js --once`) with those shapes injected, and it
  RECORDS posts instead of performing them. Capturing the payload rather than
  hand-writing one is what stops the fixture drifting from the shape the page
  actually receives.
- **Judge a click by the request it sent.** The stub hands its recording back
  over `/api/_posted`, and the harness asserts the ids, statuses and answer keys
  from PowerShell — the half of the evidence the page cannot fake by rendering
  convincingly.
- **Inject the driver; never edit the page to be testable.** The stub appends one
  `<script src="/selftest-dom.js">` at serve time, so a green run is evidence
  about the shipped file rather than about test code living inside it.
- **Ship the demonstration that it can fail.** `-NegativeControl` serves the page
  with the two-step unblock guard disarmed and requires the run to go red; it
  fails on exactly the arming checks, which is what makes those checks worth
  having.

**A window under test is identified by the NAME the test gave it, never by "the
one that was not there a moment ago"** (T1103). `viewer-popup.ps1` snapshotted
the set of windows to ignore AFTER the page under test had already had the chance
to open its popup, so the popup was inside the ignore set and the script could
never find it again — filed, at P1, as "a viewer page's `window.open()` popup is
never adopted". The feature worked; the same run's later sections found that
popup by its title and closed it.

The rule, in the order to reach for it:

1. **Name it and ask for it by name.** Every window this suite opens is opened
   with `--target=<name>`, and that name is how it is found again — through
   `+list`, through `Wait-Win`, through its caption. A name the test chose cannot
   be raced by anything the app does on load.
2. **Where a handle really is needed, snapshot BEFORE the call that creates it**
   and diff after — never after an action that could itself have created one.
   The distinction is the whole defect: a set difference is a fine way to find a
   window whose creation you caused and bracketed, and a coin flip otherwise.
3. **Never let the set of things to ignore be gathered late.** An ignore list
   built after the fact hides the very object under test, and the failure it
   produces is "the feature never happened", which is indistinguishable from the
   feature never happening.

Swept 2026-08-23 (T1137): six scripts identify a top-level window by set
difference — `close-confirm-idle.ps1`, `hero-nav.ps1`, `overlay-zorder.ps1`, and
`viewer-panes.ps1` in three places — and all six snapshot before the call that
creates the window, so none is the shape above. Pane-name diffs
(`host-settings.ps1`, `remote-inherit.ps1`, `local-split-no-command-rerun.ps1`,
`chooser-resume-remote.ps1`) bracket a `+split` the script itself issues, which
is rule 2 rather than the defect.

**And a harness that ran against a STALE EXE proves nothing either** (T1028).
The stamp above answers "has this harness been run against the code as it now
stands?" — and until now the run itself never checked. Every `test\win32` script
defaults `-Exe` to `zig-out\bin\ghoztty.exe`; eleven of them build it first and
the rest, the P1–P3 floor included, drive whatever copy is on disk. The false RED
is self-correcting (T316's first `relay-account.ps1` run reported 3 FAILURE(S)
against an exe built four hours earlier, and a rebuild made it green). The false
GREEN is the defect: a change a stale exe still passes exits 0, exiting 0 STAMPS
the guard, and the one question the stamp exists to answer has then been made to
lie without anybody acting in bad faith.

**A script that launches `ghoztty-agent.exe` itself asks the agent, not the
app** (T1036): `Assert-GhozttyIsolatedAgent -Exe $AgentExe` before the first
launch. It reads `ghoztty-agent --build-mode`, whose `- endpoints : debug|release`
line is the agent's own answer. Since T2051 it follows the app's rule (Debug or
ReleaseSafe -> debug), but an agent built before that baked `-Doptimize=Debug`
only, so a stale ReleaseSafe agent still answers `release` — trust the line,
not the mode.
An app-side claim does not count for an agent launch, and
`launch-preflight-audit.ps1` scans for both; `--version`/`--build-mode` queries
are not launches. `-Allow` passes a release agent only under a private
`GHOZTTY_AGENT_INSTANCE`.

`test\win32\lib\BuildFresh.ps1` is the freshness half of the same pre-flight that
already refuses a wrong-MODE build. It is dot-sourced by `lib\BuildMode.ps1` and
called from `Assert-GhozttyIsolatedBuild`, so all 49 scripts that ask the first
question ask the second one too, with no per-script edit:

- **Newest source mtime vs the exe's, not the baked commit.** A commit
  comparison is right for a *delivery* (`upgrade-staleness`) and wrong here in
  both directions: blind to uncommitted work — the state a turn is in for the
  whole of go.md steps 2–4 — and red on a commit that changed nothing, since the
  loop builds, tests and only then commits.
- **Sources are `build.zig`, `build.zig.zon` and `src\` minus `*.md` and
  `src\apprt\gtk\`.** A docs-only edit and Linux's frontend cannot change these
  bytes. ~1258 files in ~17ms, cached per process.
- **Build-graph sources are covered by a build having RUN** (T1564).
  `build.zig` and `src\build\` (except `Config.zig` and its local imports,
  which the exe compiles itself) are read by zig's build runner, not the exe,
  so their edits are judged against the newer of the exe and the newest
  compiled runner (`<repo>\.zig-cache\o\<hash>\build.exe`). A plain
  `zig build` clears a `build.zig` edit; it no longer needs the opt-in below.
- **Only `<repo>\zig-out\` is in scope.** An installed release, a portable copy
  and a `$TEMP` stub are not claimed to be built from this tree, so "older than
  `src\`" says nothing about them.
- **Refuse by default, before anything is launched**, naming the exe, the source
  that outran it, the drift and the build command. Two stated-intent hatches,
  both loud: `GHOZTTY_TEST_REBUILD_STALE=1` builds and writes a witness beside
  the exe (the exit from the one false positive — an edit outside this exe's
  module graph relinks nothing, so the mtime would never move and the refusal
  would never clear), and `GHOZTTY_TEST_ALLOW_STALE=1` accepts a result about
  the old bytes and says so on the way past.
- **A live script names the exe it films** (T4329). `Assert-GhozttyIsolatedBuild
  -Announce` prints one line once the gates pass: baked commit, HEAD, build time,
  the newest source, and FRESH or STALE. Every `-Live`/input-desktop script that
  films the app passes it. **Do not read `+version`'s hash as a staleness
  verdict.** A turn builds before it commits, so a fresh exe routinely bakes
  HEAD's parent. On 2026-12-13 a night film was thrown away as stale for exactly
  that reason, and its log showed the new code had run.

Acceptance: `test\win32\build-fresh-guard.ps1`, which plays both sides in a
throwaway fixture repo under `$TEMP` and keeps a positive control on the real
`zig-out` exe.

**And a harness that needs an ON-DEMAND binary builds it itself** (T359).
`remote-test-client` — the only thing here that speaks the agent protocol
without a GUI — has its own `zig build remote-test-client` step and is reached
by nothing the default install step builds. Six acceptance scripts need it, and
every one used to open by asserting the file exists, so a tree that had only
ever run `zig build -Dapp-runtime=win32` met `FAIL remote-test-client exists`:
a precondition that reads like the agent failed to build, and that two of the
six then `exit 1` on, taking their remaining assertions with them.

`test\win32\lib\TestClient.ps1` is the resolve-or-build half of the pre-flight:

```powershell
. (Join-Path $PSScriptRoot 'lib\TestClient.ps1')
$ClientExe = Resolve-RemoteTestClient -ClientExe $ClientExe
```

- **Resolve EARLY**, next to the `CleanSlate`/`BuildMode` dot-sources, before
  the script redirects `%LOCALAPPDATA%` or takes its isolated endpoint — this
  shells out to zig, and a build launched from inside a live fixture is a
  different experiment than the one the script is running.
- **Debug, and `ZIG_GLOBAL_CACHE_DIR` derived onto the repo's drive**, so the
  client matches the `zig-out` around it (T350) and the build cannot hit the
  cross-drive assert (T243).
- **A failure still names the command.** `Get-RemoteTestClientBuildCommand` is
  the single spelling of `zig build remote-test-client -Doptimize=Debug`, and
  every precondition message interpolates it: a precondition that cannot be
  acted on is half a message. `-NoBuild` is the hatch for a run that must not
  shell out.
- **The default build stays lean.** The prerequisite is declared at the point
  of use rather than bolted onto the install step — the same shape as the
  delivery launcher building its own staging release instead of assuming one.

Acceptance: `test\win32\test-client-build.ps1`, whose section D deletes the real
client and makes the helper put it back, and whose section E re-derives the
consumer list from the tree so a seventh script cannot regress to a bare
existence assert.

**And a script that can only run on the INPUT DESKTOP has to SAY so** (T272,
widened by T276).
T211–T218 moved the GUI suite onto a background desktop because the user's
complaint was that a test run kept stealing their focus, and the buckets closed
at 23 of 23 and 13 of 13 — with two scripts (`overlay-zorder`, `split-dim`) in
neither, still grabbing, because nothing counted the remainder. They were
migrated (T224/T225); what stops the property regrowing is that the *remaining*
exceptions are declared where the reader already is. `lib\TestDesktop.ps1`'s
header carries them as `# @input-desktop-exception: <script> -- <reason>` lines,
and `lib\ForegroundAudit.ps1` **parses that header** rather than restating the
list, so the prose a human reads and the set the check enforces cannot drift.
Three kinds, all enforced at zero: `undeclared` (a grab site on no list),
`stale-declaration` (a declared script that no longer grabs, or no longer
exists — a list naming scripts that need no naming is how a real miss gets waved
through), and `malformed-declaration` (including an empty list, which would turn
every violation into a pass). A grab site is **live code only** — a token that is
neither a PowerShell comment nor a `//` comment inside an `Add-Type`
here-string — because two thirds of the suite MENTIONS `SendInput` in a header
explaining that it is dead off the input desktop, and reading those as violations
would push 22 innocent scripts onto the exception list, which is the same rot
from the other direction. A hardcoded `New-TestDesktop -Interactive` counts too
(the hatch is for debugging by hand, never for scoring a run); forwarding the
switch does not.

**A declared exception never runs over a person using the box** (T1794). On
2026-09-27 `translucent-window` and `background-blur` drew over the user's
fullscreen game and took its keystrokes. `lib\UserPresence.ps1` answers "is
somebody using this desktop?" from three signals: keyboard/mouse input in the
last `GHOZTTY_TEST_PRESENCE_IDLE_SECONDS` (300), the shell's own busy state
(`SHQueryUserNotificationState`: fullscreen app, exclusive Direct3D,
presentation mode), and a foreground window that covers its monitor and is not
from this repo, which catches a borderless game played on a gamepad that
`GetLastInputInfo` never sees. `Assert-TestDesktopCapability -Interactive` asks it
FIRST (before the real-input probe, which is itself injected input) and prints
`SKIP ALL: user-absent ...` with the reason; `rdp-session` and
`test-desktop-spike` call `Assert-UserAbsent` directly. It never waits and never
fails. `GHOZTTY_TEST_FORCE_USER_PRESENCE=present|absent` exists for
`test-desktop-harness.ps1` section B2, which drives both directions, and for
`test\win32\soak-daemon.ps1`, which pins `absent` for its other sections and
drives `present` in section U.

The **soak daemon** asks the same predicate (T1795): `soak-daemon.ps1 busy`
answers `BUSY user present: <reason>` while somebody is at the box, so a round
never starts under them and a round in flight yields when they come back. And
`foreground-audit.ps1` fails any declared input-desktop script that never asks
it (`ungated`; `-TeethCheck` plants one).

**The zig test lanes run on a background desktop too** (T1813). On 2026-10-10 a
single `floor-lane -Lane win32` run put 12 visible test windows (banner
overlays shown `SW_SHOWNOACTIVATE`) on the user's screen over a fullscreen
game. `scripts\lib\LaneDesktop.ps1` starts the lane's root process with
`STARTUPINFO.lpDesktop` = `GhozttyLaneDesktop`; zig, the build runner and every
test binary inherit it, so no test has to know. `floor-lane.ps1` and the soak
daemon's rounds both launch through it, and floor-lane also samples the INPUT
desktop for visible windows the lane's process tree owns: any it sees turns the
lane red (`SHOWED n WINDOW(S) ON THE USER'S DESKTOP`) whatever the tests said.
If the desktop cannot be created the lane falls back to the old hidden launch
and says `LANE DESKTOP UNAVAILABLE`; the verdict line always names the desktop
it ran on. Acceptance: `test\win32\floor-lane-desktop.ps1` (plants its window
on a probe desktop, never the user's) and section L of
`test\win32\soak-daemon.ps1`.

**Stealing focus is one cause of being un-runnable in the loop, not the
definition of it** (T276), so a second family counts toward the same one list: a
read of the **composited screen** — `CopyFromScreen`, or `GetDC`/`GetWindowDC`/
`Graphics.FromHwnd` on a NULL or desktop hwnd — which DWM produces for the input
desktop only. T272's rule was written as "takes the foreground" and its sweep
therefore could not see `color-contrast.ps1`, which called neither watched API
and was input-desktop-only all the same; `split-dim.ps1` used the identical
mechanism and made the list only because it ALSO grabbed focus, which is luck,
not coverage. (Both are moot as findings today — T225 and T275 migrated them —
which is exactly why the check has to hold the property instead of the memory of
it.) The NULL is load-bearing: `GetDC($hwnd)` is a window DC, works fine off the
desktop, and is not a finding, so a P/Invoke *declaration* never trips the rule.
This family needs its own detection pass rather than a longer pattern, because a
screen-DC call site spans several PowerShell tokens (`[Drv]`, `::`, `GetDC`, `(`,
`[IntPtr]`, `::`, `Zero`, `)`) while every watched user32 name is a lone
identifier — it scans the whole source with comment spans blanked
*length-preservingly*, so offsets still name their line. Second reason to flag
one, beyond the desktop it needs: **where a probe reads is not what it reads.**
`split-dim`'s probe was carried as a terminal-content probe by three task files
because it sampled a point over the terminal; what it sampled was a layered
window in front of it. A window capture names its target, a screen DC names a
point.

Acceptance: `test\win32\foreground-audit.ps1`, whose `-TeethCheck` writes real
undeclared violators into the swept directory — one per family — rather than
synthesized findings, since the claim under test is that the sweep notices.

**A synthesized click routes the way Windows routes it** (T263).
`Send-TestMouse` asks the target `WM_NCHITTEST` at the point first and delivers
the `WM_NC*` family whenever the answer is not `HTCLIENT` — the same decision
`DefWindowProc`'s input path makes. Since T254 the caption band is client
PIXELS that the window claims back through its hit test, so the harness's
client-only `WM_LBUTTONDOWN` reached no handler there at all: T260 lost 17
assertions to it against a caption that was painting and hit-testing correctly,
and every script that met it grew a private `WM_NCHITTEST` + posted
`WM_NCLBUTTONDOWN` pair to work around it. Three answers are deliberately NOT
converted — `HTNOWHERE`, `HTTRANSPARENT` (the surface child returns it over the
split-divider grab band) and `HTERROR` — because all three mean "not me", which
is the z-order question this harness deliberately does not ask: it posts to the
hwnd you NAME. Two consequences worth knowing: a click at the window's last
column in the merged row is the CLOSE button and really closes the window, so a
probe whose subject is what the STRIP does with that column passes the
`-Client` escape hatch; and `Get-TestMouseRoute` reports the decision, so a
script can assert "this point is the minimize button" before clicking and read
a moved button as a moved button. `GHOZTTY_TEST_MOUSE_CLIENT=1` reproduces the
pre-T263 harness from the same tree, which is how a red script is told apart
from a routing regression. Acceptance: `test/win32/mouse-nc-routing.ps1`.

**A click is aimed in SCREEN coordinates, and a sweep checks it** (T1032).
`Send-TestMouse` converts a screen point itself, so a client offset passed raw
lands one client origin up and to the left - the post succeeds, the helper
returns `$true`, and the test fails against a feature that works (T318's
`-X $geo.KillX`). Offset by a screen rect: `($cr.Left + $geo.KillX)` with
`$cr = Get-TestWindowRect -Client`. `test\win32\click-coord-audit.ps1` holds
every `-X`/`-Y` in the suite to that, with no baseline (T327 found every site
correct): the value must reach a rect's `Left`/`Top`/`Right`/`Bottom`, a
screen producer (`Get-TestWindowRect`, `Get-TestWindows`, a pixel probe ...),
or a lib helper whose own literal builds it from one (`$m.ClientLeft`). A
geometry object that defines its OWN `Left` (the chooser roster geometry is
client-space) is not a rect, and a property with no visible derivation is
opaque. A point that arrives as a wrapper's parameter is judged at the
wrapper's callers, to a fixpoint. `Send-TestClickStorm` takes CLIENT
coordinates on purpose and is exempt by name. Exemption:
`# click-coord: <reason>`; a point parsed from the app's log is declared
screen-space in the audit's `$Declared` list instead.

**A posted gesture proves it landed** (T1479). A raw `Send-TestRawMessage`
mouse post sits outside that audit, and the trap it invites is the one
T1476 and T1479 found twice: `pane - GetWindowRect` treats the WINDOW origin
as the CLIENT origin, so on a captioned, bordered window the press lands off
its target, nothing is grabbed, and every assertion after it checks a state
nothing changed. Drive a gesture with `Send-TestMouse` in screen coordinates
(a divider is the midpoint of the gap between two pane rects, as
`drag-perf.ps1` and `banner-resize-repaint.ps1` aim it); keep raw posts for
the cases that must be raw - a hover on a painted dialog, aimed in client
space from `Get-TestWindowRect -Client` or the app's own client-space geometry.
Either way the gesture asserts an observable effect of itself before the
script believes anything measured during it: the pane width moved, the focus
or the dim overlay moved, the window minimised. An invariant that "held at
every step" of a drag that never grabbed is not a pass.

**A marker you type is on screen before the command runs** (T1143). The shell
echoes the command line, so `+send-keys "echo $m"` followed by a wait for `$m`
is satisfied by the echo the instant the keys land - T1116's flood wait scored
a flood that had not started. That is fine when the question is "is the pane
live" or "did the scrollback come back", and wrong when it is "did the command
run" or "has it finished". For the second kind, type the marker in halves the
command joins (`'x' + '$head' + '$tail'`, holder-volume.ps1) so only the OUTPUT
holds it whole, or ask for something only the output has (a line of its own,
`"$m\s*$"`, or a literal the command adds, `"READY-$tag"`).
`test\win32\echo-marker-audit.ps1` sweeps for a wait whose needle is nothing but
typed text; the 2026-10-22 sites were read and are presence checks, held as a
per-file baseline. A new one splits its marker or says why the echo is enough:
`# echo-marker: <reason>` on the wait's line or the one above.

**Under `Stop`, wrap a redirected app call in `Invoke-Tolerant`** (T2176). With
`$ErrorActionPreference = 'Stop'`, PowerShell 5.1 turns every stderr line of a
native call whose stderr is redirected (`2>$null`, `2>&1`, `*>`) into a
terminating error - and the CLI prints "Waiting for Ghoztty to answer ..." on
stderr whenever the app is slow, on its way to succeeding. soak.ps1 died that
way at its teardown after every assertion had passed (T1215). Write
`Invoke-Tolerant { & $exe +close --target=x 2>$null | Out-Null }`
(`test\win32\lib\NativeTolerant.ps1`): the call runs under `Continue`, the
caller stays under `Stop`, and `$LASTEXITCODE` comes back.
`test\win32\native-stderr-audit.ps1` sweeps for an unwrapped site; the
2026-11-24 sites are a per-file baseline that only goes down. A call whose
failure IS the assertion says so: `# native-stderr: <reason>`.

**Wait on the condition, never sleep past it** (T2179). A bare `Start-Sleep`
after an action - "by now the window is up" - passes on an idle box and goes
red only when the box is busy (T1164's section-M flake). Wait on the thing the
sleep stands for instead: a `Wait-*` helper or an until-loop with a deadline,
where the sleep is only the poll interval. `test\win32\sleep-handshake-audit.ps1`
classifies every sleep (poll / settle / bare, `test\win32\lib\SleepAudit.ps1`)
and holds the bare count per file to a baseline that only goes down; a new
harness starts at zero. When the product's own timer IS the subject (a
debounce, a coalesce window), say so on the line or the line above:
`# settle: <reason>` - a marker with no reason excuses nothing.

**A pixel aggregate scores its subject, not the whole capture** (T1281). A mean,
a lit-pixel count or a colour set taken over the full window mixes the subject
with chrome, so the chrome alone can pass it - T1115's whole-window mean
luminance did. Bound the walk to the subject's rect.
`test\win32\pixel-oracle-audit.ps1` sweeps for a nested full-width x
full-height walk that accumulates; the 2026-10-24 sites were read and are
crops or shape searches, held as a per-file baseline
(`docs/design/windows-parity-pixel-oracle-inventory.md` has the rest). A new one
narrows its rect or says why the whole capture is the region:
`# pixel-region: <reason>` (`// pixel-region:` in C#) on the walk's line or one
of the two above.

The library's own aggregates hold the same line (T2212): `Get-TestBrightness`,
`Get-TestDistinctColors` and `Get-TestCaptureContent` take `-Rect @(l, t, r, b)`
(screen coordinates) or `-Whole`, and THROW when given neither. `-Whole` is
right when the captured window is itself the subject (a menu, a dialog, a card)
or the read is only the "not a dead flat fill" guard; anything that claims one
region of a window passes that region. `Get-TestHoverCapture`'s `.Changed` is
the one whole-window answer with no region argument (the app computes it):
treat it as "the hover landed somewhere", and read the control's own pixels
for "this control lit". Since T4005 it says WHERE as well: `.ChangedRect`
(window-relative, right/bottom exclusive, with a pixel count) and
`Format-TestHoverChangedRect` for a label - put it in every dead-space
control's message, so a red names whose paint moved. It compares colour only,
and a `-Composed` capture leaves the window's terminal panes out
(`.MaskedPanes`): their caret blinks on the renderer thread, and a dead-space
probe polls long enough to catch it. Section C of `test\win32\test-desktop-harness.ps1`
demonstrates both refusals and the chrome-passes-whole / content-fails-rect
shape.

**A test sandbox can have an agent of its own** (T167). The local agent's
single-instance guard is per-user and per-LINEAGE, and the lineage is a
compile-time fact (`local-debug` for every debug build), so a debug agent
already running refuses a sandbox's agent with exit 183 — and the app then falls
back to plain exec panes *silently*, leaving a suite that reports on session
persistence while exercising the non-persistent path. That is why so many
scripts open by killing every `local-agent-debug` process, which takes the
loop's own panes with it and means two suites can never run at once.
`GHOZTTY_AGENT_INSTANCE=<suffix>` names a distinct lineage instead, and it moves
**every** derivation that spells the lineage out — the guard mutex, the lock and
heartbeat files, the app's state dir (`local-agent-debug-<suffix>`), its agent
pipe (`\\.\pipe\ghoztty-agent-debug-<suffix>-<user>`), the HKCU Run value name,
and the dir `+sessions` reads — because a *half*-isolated sandbox is the bug,
not the fix. Sanitized to a whitelist and capped at 24 characters, with an
over-long value rejected rather than truncated (truncation would silently merge
two sandboxes into one lineage). Unset — every production run — reproduces each
legacy name byte for byte. Rules: `src/remote/agent_lineage.zig`; acceptance:
`test/win32/agent-instance-lineage.ps1` (which carries a `-TeethCheck` self-test
for its own end-to-end arm). The Swift half is T692.

**In a second checkout every run gets a lineage, runner or not** (T1994,
T2006). Every debug build on the box derives the SAME default agent, so in
`D:\git\ghoztty-b` an unscoped run dials LANE A's agent. The runner mints
`apm-<pid>` / `apw<n>-<pid>` for its phases; a script run BY HAND gets
`aph-<pid>` from `test\win32\lib\CheckoutGuard.ps1` (loaded by BuildMode and
TestScore), with its autostart teardown armed. A script that cannot honor a
lineage — the runner's `ApMainPatterns`: an unscoped `local-agent-debug` /
`session-layout-debug`, or dropping the lineage — is REFUSED there by both,
unless it declares `# @lineage-safe - <why>`. The literal checkout is
untouched. Acceptance: section E of `test\win32\checkout-guard.ps1`, which
also fails if the guard and the runner ever disagree about a script.

**And a converted suite kills only what it owns** (T691). Three lines convert
one: `Set-GhozttyTestAgentLineage -Tag '<suite>'` next to the existing
`Set-GhozttyTestIsolation`, `-ScopeToLineage` on every `Stop-RepoGhoztty`, and
`Get-GhozttyAgentStateDir -Root $tmp` in place of a hardcoded
`ghoztty\local-agent-debug` (`test\win32\lib\AgentLineage.ps1`). A scoped kill
takes the agents and ConPTY holders whose COMMAND LINE names this run's lineage,
plus the `ghoztty.exe` pids `lib\TestDesktop.ps1` recorded launching — and it
REFUSES when it cannot scope both halves rather than widening back to the blunt
kill, because a suite built on a guarantee it does not have is worse than one
with no guarantee at all. Two things had to become attributable for that to be
possible: a holder's spawn spec now carries the lineage in its file NAME
(`%TEMP%\ghoztty-ptyhost-<lineage>-<sid>.json`), since a holder escapes its
agent's job and its parent on purpose and nothing else about it says whose it
is; and the session manifest follows the lineage the way the agent state dir
does (`session-layout-debug-<lineage>.json`), so one sandbox's clean slate
cannot throw away the windows another is describing. The payoff is that two
persistence suites run AT THE SAME TIME — measured, not asserted, by
`test\win32\agent-lineage-suites.ps1` section D, whose `-TeethCheck` reverts to
the unscoped kill and requires the bystander-survives arm to go red.

**Tests must never touch live user state.** The WebView2 live-runtime tests run
under `webview2.TestProfile`, which points `LOCALAPPDATA` at a private per-run
root so they cannot contend with — or corrupt — the `EBWebView[-debug]` profile
a real Ghoztty is using. And a test server thread blocked in `accept()` is woken
with a **real connection** before its listener is closed: on Windows
`closesocket` does not signal a blocking call pending in another thread, so
close-then-`join()` is an indefinite hang (`TestPage`/`ReloadPage` in
`ViewerPane.zig`, `keepalive.zig`, `link_control.zig`).

**And the machine is measured, not trusted** (T1230). Every
`acceptance-parallel.ps1` run snapshots the durable surfaces a script could
change — ghoztty startup entries, the user PATH, the `ghoztty://` class,
scheduled tasks, Start Menu/Startup entries, the installed product, fixture
hives — before the first script and after the last, and a change that survives
a settle re-check turns the run RED as `PERSISTENT STATE CHANGED: …`. The
surface list, what each is compared on, and why the release state dir is left
out are in `test\win32\lib\PersistentState.ps1`. A script that must change one
of them puts it back before it exits; a red here means find the writer, not
reach for `-NoStateCheck`.

On Windows, behavior that unit tests cannot reach is covered by non-interactive
PowerShell acceptance scripts in `test/win32/` (80+ of them). The standing
regression floor is P1–P3, which must stay ALL PASS:

```powershell
powershell -NoProfile -File test\win32\ipc-p1.ps1   # +new-window, +list, +close
powershell -NoProfile -File test\win32\ipc-p2.ps1   # +split, +rename, +send-keys
powershell -NoProfile -File test\win32\ipc-p3.ps1   # +read, +set-state, OSC 7777, +rearrange
```

Each prints a single `ALL PASS` / `N FAILURE(S)` line at the end, so
`| Select-Object -Last 1` is enough to read the result. They default to
`-Exe D:\git\ghoztty\zig-out\bin\ghoztty.exe` and only ever touch ghoztty
processes running from that exact path, so they cannot disturb the user's
installed release.

**Everything gets tests**: pure logic → unit tests in the `none` lane;
behavior → an on-box acceptance script. Win32 chrome geometry belongs in the
pure geometry modules and must be asserted at 1.0, 1.25, 1.5 and 2.0 scaling
(see `docs/claude/win32-ui.md` and `docs/design/win32-design-system.md`).

**Every launch in an acceptance script declares its session persistence**
(T158). Persistence is ON by default, so a GUI launched without
`--session-persistence=false` restores whatever panes the last launch left —
and each section writes the manifest the next one restores, so a script
poisons itself on a clean box (T131, then T155, where two scripts failed
`default setup: 2 visible panes` against a build whose geometry was verified
correct by hand). But a third of the suite WANTS it on — the `session-*`,
`agent-*` and restore families — so the rule is not "always pass the flag", it
is **state which you want**: pass the flag, pass something built from it, have
every caller of your helper pass it, or write a `# persistence: <reason>`
marker for a site where none of those fit (a CLI verb, a throwaway-
`LOCALAPPDATA` launch, a forward-and-exit second instance). The value must be
one `parseBool` accepts (`1/t/T/true/on/yes`, `0/f/F/false/off/no`) — anything
else is logged, dropped, and leaves a launch that looks explicit and restores
anyway. **Where the marker may sit** (T697): on the launch statement, anywhere
in the comment block above it (however long the block runs), or on the
ENCLOSING function's header or its comment block — one marker explaining a
helper declares every launch inside it, and the sweep reports that as
`marker:fn:<name>` so a reader can see where it read the declaration. The
window used to be six lines flat, which is one short of a marker on a function
header, and the sweep reported those sites as work nobody had considered; a
false `undeclared` is worse than a missed one, because the fix applied to it
lands on a site that was already correct. Enumerator:
`test/win32/lib/PersistenceSweep.ps1`; acceptance: `test/win32/persistence-flag.ps1`
(static). The live control that the flag really stops a restore is
`test/win32/persistence-restore.ps1` (T1572), a guard-due row of its own.

**Every launch in an acceptance script keeps the app's stderr** (T689). A debug
build writes `std.log` to stderr and nothing else — no event-log record, no
crash dump — so a launch that redirects nowhere discards the whole story at the
moment the GUI dies, which is the moment it matters. `pane-banner.ps1` was in
exactly that state when its instance disappeared mid-run: a red line, no log,
and a re-run with an edit as the only way to learn anything. Half the suite's
launch sites were there when this was written, which is what a per-call-site
convention decays to — so the redirect is now the HELPER's job:
**`Start-OnTestDesktop` fills `-StdErr` in when the caller names none**, one
numbered file per launch under `%TEMP%\ghoztty-test-stderr\<script>-<pid>\`,
kept after the run (the failure this exists for is the one where the run is
already over when someone asks). `Write-TestGuiPostmortem` and the teardown's
died-on-its-own report print its tail with no further edit. Pass `-StdErr`
yourself when an oracle reads the file back, or to give it a name that says
which section it belongs to.

`Start-Process` is PowerShell's own cmdlet and nothing can put a default on it,
so those sites still say it themselves: `-RedirectStandardError <path>`, or a
`# stderr: <reason>` marker where capture is not the answer (a `cmd.exe`
fixture wearing our leaf name, a `node` server). Enumerator: the same
`PersistenceSweep.ps1` (`CapturesStderr` / `StderrHow` per row); acceptance,
including the live proof that the helper's default really lands on disk:
`test/win32/stderr-launch-capture.ps1`.

One launch neither of those can reach: the instance a cold `+new-window`
**auto-launches**. The CLI spawns it detached with no inherited handles, so its
log goes nowhere. Set `GHOZTTY_TEST_STDERR_FILE=<path>` (debug builds only,
T2781) on the CLI call and both the CLI and the app it starts append their
stderr to that file. It survives the CLI-launch probe's console attach, which
otherwise points a detached debug app's stderr at the caller's console halfway
through startup.

**A restore test must prove the pane is LIVE, not painted** (T532, T652). A
pane that came back as a frozen picture is byte-identical to a working one for
every assertion that reads the screen or `+list --json` — a replayed marker is
by definition a recording, a restored banner is a picture of a banner, and the
agent's `alive`/`attached` rows describe a child that may be wired to nothing.
On 2026-08-06 a user hit exactly that, with the whole acceptance suite green
over it. So every script that restores or re-attaches a pane types into it and
requires an answer: `Test-PaneLive` in `test\win32\lib\PaneLiveness.ps1` (an
`echo <token>`, matched **twice** — once as the echoed input line, once as the
command's output, because one hit is only bytes going in). Re-running a script
with `GHOZTTY_TEST_LIVENESS_BREAK=1` makes every liveness arm in it go red and
nothing else move, which is how each arm was teeth-checked. A viewer pane has
no shell; its equivalent claim is that the PAGE still responds — see the
page-server oracle in `test\win32\viewer-restore.ps1`.

The feedback composer's offset switch (`GHOZTTY_TEST_BREAK_UTF16`, T673) and
the `viewer-feedback-utf16.ps1` arms it teeth-checked were deleted with the
composer (T3962).

**A Debug pane's SCREEN keeps up now, but do not wait on it for a burst anyway**
(T1116, T1142, T1169). On 2026-08-23 a Debug pane ingested only **12-15 KB/s**,
and T1142 blamed Debug codegen. T1169 found the real cost: the terminal's slow
integrity checks (`slow_runtime_safety`), which walk whole pages and the whole
page list on nearly every write. The app, agent and libghostty now build without
them unless you pass **`-Dslow-runtime-safety=true`**, and a default Debug pane
ingests **~1.6 MB/s** on a 4.5 MB flood (conhost does 1.9 MB/s). Test binaries
keep the checks in Debug, since every integrity violation ever caught came from
one. If you rebuild with the flag to hunt a corruption, the old 12 KB/s comes
back with it. What still holds for harness authors:

- **The two pane paths differ in who absorbs the backlog, not in speed.** A
  local (`termio.Exec`) pane's ConPTY back-pressures the child down to the app's
  parse rate, so its screen is never more than a second behind. An agent-backed
  pane's inbound ring takes the whole burst and lets the child run on — child
  done at 2.6 s, screen caught up at 18.0 s in the same run. So a flood driven
  to "the marker appeared on screen" pushes **many times** the volume it meant
  to through an agent pane, which is exactly how T1116's marker got evicted from
  the very ring its assertion was about. Drive volume off the ring or the
  snapshot file, never off the app's screen.
- **Budget for it.** A 180 KB burst reaches the screen in ~0.3 s on the default
  Debug build and ~18 s on a `-Dslow-runtime-safety=true` one; scale the timeout
  to the payload and the build, not to intuition.

The standing measurement is `test\win32\pane-ingest-lag.ps1` (guard
`pane-ingest-lag`), which asserts the backlog DRAINS — a catch-up bound, an
ingest floor, and the pane still LIVE afterwards — with regression headroom over
the Debug numbers rather than a claim about how fast the product is. Its 100 KB/s
floor goes red if the slow checks come back into the artifacts by default. Its
`-NegativeControl` hunts for a line the payload never contains, so the catch-up
arms must go red while the setup arms stay green.

**A probe of the terminal GLASS asks the app, not the desktop** (T275). The
acceptance suite runs on a background desktop, where there is no composite to
`GetPixel` and `PrintWindow` of a `GhozttyTerminal` child returns a **flat
fill** — a perfectly valid bitmap, which is why T214 DROPPED three assertions
about rendered content rather than weaken them into something a blank fill
passes. The way around it is the debug-only **`capture-pane`** IPC action: the
pane's own renderer thread reads back its **offscreen** target (the readback
hero mode's carousel thumbnails already use — `Surface.heroSnap*` →
`OpenGL.captureThumb`), and the app writes a PNG. No desktop, no composite, no
window visibility: a pane hidden with `SW_HIDE` captures exactly as a focused
one does. Harness side: `Get-TestPaneCapture` in `test\win32\lib\PaneCapture.ps1`
(route 0 in TestDesktop.ps1's CAPTURE LIMIT header); the three dropped
assertions are back in `hero-mode.ps1` and `window-color.ps1`, and
`color-contrast.ps1` — the accessibility oracle — moved off the input desktop
onto it.

**There is deliberately no `ghoztty +capture-pane`.** `src/cli/ghostty.zig`'s
`Action` enum is shared by every apprt, so a verb there is a cross-platform CLI
surface and a Mac obligation — the T141 rule. This is instrumentation with one
consumer, so it is gated on `build_config.is_debug` and the harness frames the
request itself; a shipped ReleaseFast build answers `unknown action`, which
costs the suite nothing because T350 already requires every acceptance script to
run against a Debug build. It captures ONE PANE and therefore says nothing about
z-order or the strip of parent between two panes — for that, compose (below).
Acceptance: `test\win32\pane-capture.ps1`, whose load-bearing oracle
is two panes with different tints each reporting its OWN tint (a flat fill
cannot answer both), plus section 4 of `test-desktop-harness.ps1`, which reads
the same pane at the same moment through both paths (94 distinct colors vs 1).

**A claim about the PARENT between two panes needs a COMPOSITE** (T778). The
divider band is painted by the parent window, and a `PrintWindow` of the parent
keeps every intermediate line a drag ever painted — the parent never erases and
only repaints the band region, so a HEALTHY build measures 12 divider runs on a
scanline after three drags. Scored that way the test fails over pixels no user
can see, which is why `split-divider.ps1` retired its cross-pane stale-line scan
(T228). `Get-TestWindowComposite` in `test\win32\lib\WindowComposite.ps1` draws
the parent capture and then each pane's own `capture-pane` over its own rect, so
a stale line under a pane is covered exactly as the pane covers it on screen:
the same scanline measures **1**. The placement comes from the app —
`capture-pane` reports `x`/`y`/`client_width`/`client_height` — so the harness
never restates the split layout. The composition lives in the harness because
panes TILE, which makes "each pane's glass over its own rect" the whole of it;
the only thing the product had to supply was where each pane is. Its limit: only
the parent and its panes are in it, so a banner, a pill or a modal (each its own
top-level window) is in neither capture. Acceptance:
`test\win32\window-composite.ps1`, whose load-bearing oracle is a known image —
two differently tinted panes either side of a green band, each color asserted at
its own place, with the same pixel on the RAW capture proving the composite
added it.

**A HOVERED frame needs the same treatment, for a different reason** (T282).
The pixels of the chrome were always capturable; the hovered *frame* was never
painted. On a background desktop there is no real cursor, so `TrackMouseEvent`
makes the OS post `WM_MOUSELEAVE` within a frame of every posted
`WM_MOUSEMOVE`, and `WM_PAINT` is the lowest-priority message in a thread's
queue — the leave is drained FIRST and what gets painted is the un-hovered
state. An ORDERING problem, not a race: T209 measured 300 posted moves in
bursts of 25, interleaved with captures, and never once caught a lit fill. So
every hover fill in the win32 chrome was a `SKIP` or a per-site workaround
through a state that happens to survive a leave (a drag, a press).

`capture-hover` moves the whole probe onto the app's GUI thread, where the
ordering is a property of who is on the stack: hit-test, SEND the move (a sent
message is a direct call to the window procedure when sender and target share a
thread), `RedrawWindow(RDW_UPDATENOW)` — also synchronous — then `PrintWindow`.
The message loop is never reached in between and a posted message is only ever
drained by the message loop, so the leave cannot interleave. Nothing is
un-done: the leave lands on the next pump exactly as before, which is why this
is a capture and not a "suppress the leave while a debug flag is set" switch
whose bad day is a hover stuck lit. Same gate and same no-CLI-verb rule as
`capture-pane`; harness side is `Get-TestHoverCapture`
(`test\win32\lib\HoverCapture.ps1`, route H in `TestDesktop.ps1`'s CAPTURE
LIMIT header). Acceptance: `test\win32\hover-capture.ps1`, whose load-bearing
oracle is two controls and two captures — hovering the "+" must light the "+"
and leave the tab's close "×" dark, and hovering the "×" must do the reverse,
which neither an un-hovered frame nor a latched hover can answer both ways.

One thing the skips were hiding, found by removing them: `T204_NEUTERED` was
consumed as a single global `universalHover()`, so flipping it took the fill
off EVERY icon button — including the "+", which the acceptance scripts
describe as their positive control ("+ lit, × dark" is a product defect;
"neither lit" is a broken control). It is `icon_button.lightsFill(glyph)` now,
answered per glyph. Same shape as the bug T209 found in `glyphCentered()`: a
negative control that answers a question no paint site asks is decoration.


**A PIXEL PROBE CANNOT TELL YOU WHO ASKED FOR THE REPAINT** (T765). This is the
one that quietly weakens assertions all over the suite, so it is worth stating
flatly: `Get-TestWindowPixels` is a `PrintWindow`, and a `PrintWindow` **paints
the whole client from current state** before it hands back a bitmap. The probe
repaints the thing it is about to photograph. So an assertion of the shape
"change some state, then capture, and check the pixels changed" proves only
that *the product would paint the new state if it were asked* — never that the
product asked. Delete the `InvalidateRect` and the assertion still passes,
because the capture invalidates for you.

This was measured the long way round. T252 saw the divider's live re-color
assertion survive the deletion of its own subject and concluded that "something
else in the reload path invalidates the client area" — plausible, written into
three files, and wrong. T765 instrumented every step of `Window.onConfigChange`
on the test desktop: the update region is empty at entry and after every step,
the only invalidation the reload makes is the divider band (`UpdateWindow`ed
away in the same call), and the one full-client `WM_PAINT` in the whole run
arrives seconds later, at the capture. Nothing in the product was doing it.

What to do about it:

- **Pair every "it repainted live" pixel assertion with a log oracle** that
  names the code that asked — the `hero-mode.ps1` idiom, and what
  `refreshAllDividerBands`' `divider bands invalidated count=` line exists for.
  The pixel proves the color; the line proves the caller. Neither alone is the
  assertion you meant to write.
- **Or assert the update region directly.** `Window.logReloadUpdateRegion` is
  the other half in `split-divider.ps1`: what a config reload left dirty, scored
  against the band count from the same reload as its in-band control. A future
  step that starts dirtying the whole client on every reload turns it red and
  names itself.
- **Suspect it whenever a live-update assertion has never been teeth-checked.**
  The tell is an assertion whose subject is an invalidation: "X reloads live",
  "the strip re-fonts", "the banner follows the theme". Compile the invalidate
  out and re-run; if it still passes, the capture is doing the work.

**A CHILD CONTROL's pixels are not reliably part of a synchronous capture**
(T1400). `Get-TestWindowPixels -Sync` photographs a window through
`PrintWindow`, and what the window paints ITSELF — its `WM_PAINT`, which that
call re-runs into a surface of its own (T1287 measured that it sends no
`WM_PRINTCLIENT`) — is deterministic: the same window, unmoved, gives byte-identical pixels every
time. A child `WS_CHILD` control inside that window is not. `viewer-narrow-pane`
measured the viewer nav bar and counted the address field's own background as
ink; eight captures of one unmoved bar, at a constant width and with the
field's rect reading a constant 122px from `GetWindowRect`, came back with the
field's 35 full-height rows present in six and absent in two. The assertion
downstream ("narrowing never ADDS ink to the strip") therefore flipped verdict
run to run on identical code, and because a fresh worktree happened to draw a
different pair of samples the split read as *the working directory decides*,
which sent the investigation to layouts, saved state and per-exe-path
directories for a day.

What to do about it:

- **Measure the child through its RECT, never through the parent's capture.**
  `GetWindowRect` on the child is synchronous and cannot lie — that is where
  "the address field is legible or absent, never a stub" already came from, and
  it never flaked.
- **Bound an ink scan at the child's edge**, so the pixels you count are the
  ones the window painted itself. In `viewer-narrow-pane` that is one `break`
  when a slot box reaches the field's left edge; the numbers went from three
  values across eight captures to one.
- **Suspect this shape whenever an assertion is intermittent at CONSTANT
  geometry.** Print the per-region measurement, not just the total: the ink map
  named the mechanism in one run after four whole-script runs had only
  established that the total moved.
- **The library now says so when you read one** (T1404). Every
  `Get-TestWindowPixels` shot carries `.Children` — each visible descendant's
  class and SCREEN rect — and `Get-TestPixel` warns (once per child per shot)
  when the point is inside one; `Get-TestBrightness` warns when a child covers
  a quarter or more of the rect. `Get-TestCaptureChild -Shot -X -Y` is the
  bound for a hand-rolled scan: stop where it answers non-null. `-ChildOk`
  marks a deliberate read. A `WARNING: ... inside CHILD window` line in a run
  log is this defect pointed at your probe, not noise.
- **What the omission is, measured** (T1404, viewer find card, 30–40 `-Sync`
  captures per row): the field went missing in 4–10 of 30 as shipped (the
  card's own paint shows through), in 8 of 30 with `WS_CLIPCHILDREN` forced on
  the card (a BLACK hole instead), at the same rate with a 0, 265 or 530 ms gap
  between captures, and in 4 of 40 with the field unfocused (no caret). So it
  is the child's OWN paint missing from PrintWindow's surface — not the parent
  overpainting it, not the caret, not timing between captures. `PrintWindow`
  on the child Edit itself fails outright, so it cannot be photographed alone.
- **`-AllowUniform` hides the loud version of it.** A capture that came back
  blank is normally an error; that switch accepts it, and a probe carrying it
  is a probe with nothing left to notice a capture that drew less than it
  should have.

**When you correct a claim about the code, register it so it cannot come back**
(T1342). A sentence that turned false gets copied: T1158 fixed a line saying
the agent pipe had no env override in one file, and the same claim stood in four more for
twelve days, until a turn happened to grep for it (T490). Fixing the copy you
found is half the job. The other half is a row in
`test\win32\lib\RetiredClaims.ps1`: the claim as a pattern, the change that
made it false, the commit that corrected it, where the truth lives, and a
`Proofs` pair (a commit and a path where the claim was present). Then
`test\win32\doc-claims.ps1` fails the tree if the claim shows up again in any
live doc, script, harness header or open task. It also fails if the pattern
stops matching the sentence it retired. The session log, digests, decisions,
closed tasks and progress logs are history and are not scanned. A quoted
mention is allowed.

**A background job's log is appended with `AppendAllText`, never `Add-Content`**
(T1520). Every fake relay and fake HTTP server in the suite runs in a
`Start-Job` and logs what it saw; the harness's oracle reads that file while the
job may still be writing it. `Add-Content` locks the file both ways: measured, it
failed 97% of concurrent `Get-Content` reads and dropped 240 of its own lines in
four seconds, and under `$ErrorActionPreference = 'Continue'` a failed read is an
empty result, so a hit that IS in the log scores as the app never having made
the call (T1517's phantom "RE-ENROLLED this machine"). Inside a job body append
with `[IO.File]::AppendAllText($path, "$line`r`n")`; read with `Read-SharedLog`
(`test\win32\lib\SharedLog.ps1`), which shares the write handle, retries, and
throws a harness error rather than return an empty log. Never
`[IO.File]::ReadAllText` a job's log - it locks the writer out.
`test\win32\job-teardown.ps1` section G runs the race live and section H fails
the suite on any `Start-Job` body that appends with `Add-Content` or
`Out-File -Append`.
