# Audit-11, area C: shared Zig core (T4238)

- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/`, `src/renderer/`, `src/viewer/` and `src/remote/`:
  `src/Surface.zig`, `src/termio/`, `src/terminal/`, `src/font/`,
  `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, plus
  the lines of `src/renderer/` and `src/apprt/win32/` that the area's ids
  cite)
- **Date:** 2026-12-10
- **Audit: audit-11, a re-audit of `../audit-10/C-findings.md`**
  (PA-C01..PA-C33; PA-C30 was never used)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107). `src/` at HEAD
  d7f785e597 is identical (`git diff --stat 8d6825ed75 HEAD -- src` is empty).
- **Input:** `../audit-10/C-findings.md`, `../audit-10.md`, the task files
  under `docs/design/windows-parity-tasks/`, `../audit-3/C-findings.md` for
  one older cite

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 source files; with
   `src/apprt`, `src/renderer` and `src/remote` excluded, 2 files, +389 / -84).
2. **One commit touches the area: f77bdb51a5 (T3149)**, in
   `src/font/WindowsFontIndex.zig`, `src/font/discovery.zig` and six lines of
   `src/apprt/win32/App.zig`. Its diff was read in full, then all of
   `WindowsFontIndex.zig` at HEAD (888 lines), `discovery.zig:895-1010`
   (`Windows.discover` and its iterator), `SharedGridSet.zig:155-250`
   (`collection`, the caller on the GUI thread) and `:585-650` (how the four
   style descriptors are derived), `CodepointResolver.zig:160-190` and
   `SharedGrid.zig:222-262` (the fallback caller under the grid lock).
3. Out-of-area diffs read because an id cites the file: all of
   `git diff 2c97a82107 8d6825ed75 -- src/renderer/` (T3112 b48554a625, T3141
   258f9f9123, T3142 e2ced74c0c) and all of
   `git diff ... -- src/apprt/win32/Surface.zig` (T3144; snapshot buffer only,
   nothing on the key path).
4. Every PA-C task file's `status:` and `commits:` read. **Two closed since
   audit-10: T3149 (PA-C19, f77bdb51a5) and T3141 (PA-C20 / PA-R20,
   258f9f9123).** Still `todo` with no commits: T3228, T3298, T3299, T3301,
   T3302, T3303, T3875, T4136, T4188, T4211, T4212, T4213, T4236 (PA-C31),
   T4237 (PA-C32, PA-C33).
5. For every id that is not closed, at least one cited line was re-read at
   HEAD; the verdict table marks which ("re-read"). Cites without it rest on
   the file having no diff in the range.
6. New findings only from code changed in the range. The rest of the area has
   an empty diff and was not re-hunted (see Not covered).

## What moved since audit-10

| File | Change | Task / commit |
|---|---|---|
| `src/font/WindowsFontIndex.zig` (+377 / -84) | Builds only on a `font-index` thread (`startBuildLocked` `:296-306`, `buildMain` `:308-327`). `candidates` (`:190-240`) never waits for one: no snapshot -> `probe` of the folders (`:384-437`); stale snapshot -> old entries plus a probe of files not in `Snapshot.files`; snapshots are refcounted (`acquire` / `release` / `dropLocked`, `:274-294`) so the mutex is not held across a scan, a probe or a build. Two tests changed, one added. | T3149 (f77bdb51a5) |
| `src/font/discovery.zig` (+10 / -2) | `discovery.prewarm()` (`:26-28`), a no-op off `freetype_windows`. | T3149 |
| `src/apprt/win32/App.zig:1041-1044` (area W's file) | `font_discovery.prewarm()` in `App.init`, before `Config.load`. | T3149 |
| `src/renderer/generic.zig`, `Thread.zig`, `opengl/Target.zig` (area R's files) | T3141: two `info` lines time the first frame after a release and the one after it. T3112: an unchanged frame over released storage is skipped for 30 s, not 500 ms. T3142: a released frame's 1x1 placeholder is no longer rounded up to 256x256. | 258f9f9123, b48554a625, e2ced74c0c |
| **No change** | `src/Surface.zig`, `src/terminal/`, `src/termio/`, `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, `src/font/` apart from the two files above, `hang_watchdog.zig`, `crash_auto_send.zig`. | |

Line shifts in cited files:

- `src/Surface.zig`, `src/termio/*`, `src/font/SharedGrid.zig`,
  `src/font/shaper/*`: none.
- `src/font/WindowsFontIndex.zig`: rewritten around the query path;
  audit-10's `:152`, `:193-207` and `:388-403` no longer exist. See the T3149
  review for the HEAD lines.
- `src/renderer/generic.zig`: +3 from old `:253`, +10 from `:1425`, +23 from
  `:1443`, +24 from `:2336`, +44 from `:2358`, +47 from `:2553`.
  `idle_release_ns` `:1471`; `releaseFrameResources` `:1543`;
  `releaseFramesNow` `:1592`; the renderer's priority lock `:1797`;
  `link_matches.invalidate()` `:1879` and `:3118`; `trimAtlases` call `:2058`;
  `redraw_after_release` `:2359-2365`; `frame.resize` `:2484`; the
  `isEmpty` placeholder `:2578`; the shaping cache lookups `:3952` and `:4221`.
- `src/renderer/Thread.zig`: +1 from old `:146`. The wait-error return is
  `:828-831`, `consume` `:837`, `hiddenWake` `:852-853`, the pace block
  `:862-867`, `paceDelayMs` `:1004-1013`.
- `src/apprt/win32/Surface.zig`: +12 through the key path. `keyModeSnapshot`
  call `:6427`; plain `keyCallback` `:6551`, `:6596`, `:7422`, `:7621`;
  `lockPriority` `:6944`, `:7672`, `:7688`.
- `src/apprt/win32/App.zig`: `announceCrashReopen()` call `:2667`, its body
  `:14153`, `crash_auto_send.begin` `:14158`; `hang_watchdog.start` `:2709`.
- `scripts/perf-baseline.ps1` (+318, T3116 / T3120 / T3123):
  `-BusyPersistence` `:134`; the pty counter regex `:1307`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-10's mechanism holds. Cost column: quoted (a
task's or commit's own number), computed (from constants or a count in the
code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | fixed (dacab7bec, T3058), unchanged | `src/Surface.zig:2438`, `:4122`, `:6320` | File unchanged | n/a | closed |
| C02 | fixed (74539ebe0, T3059), unchanged | `scripts/perf-baseline.ps1` | The busy phase's counters survive the +318 lines (`:1307-1312`, re-read). Gap stands as C22 | n/a | closed |
| C03 | fixed (09c94632b, T3060), unchanged | `termio/Exec.zig:1621`, `:1629-1644` (re-read) | File unchanged | quoted (T3060): batches 29.2k -> 647/s | closed |
| C04 | fixed (5059acb10, T3061), unchanged | `termio/stream_handler.zig:197-200`; `renderer/Thread.zig:837` (re-read) | `consume` moved +1 | quoted (T3061): 31.5k/s -> 119 notifies/s | closed |
| C05 | fixed (09c94632b, T3062), unchanged | `src/pty.zig:422` | File unchanged | n/a | closed |
| C06 | fixed (fb7b961ec, T3011), holds with one new exception | `font/WindowsFontIndex.zig:208-214`, `:384-437` | With a current snapshot an uncovered codepoint still opens nothing. New in T3149: before the first snapshot lands, and for files added since a stale one, the query opens faces directly (`probe`). Bounded by the build; see the T3149 review | quoted (T3149): 48 ms for one full no-snapshot probe, cut short when the snapshot lands | closed |
| C07 | fixed (fb7b961ec, T3011), unchanged | `src/Surface.zig:3736`; `font/SharedGridSet.zig:195` (re-read) | As C06 | n/a | closed |
| C08 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:6063-6093` | File unchanged | n/a | closed |
| C09 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:6063-6078` | File unchanged | n/a | closed |
| C10 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:5991-6000` | File unchanged | n/a | closed |
| C11 | fixed (incomplete), unchanged | `src/Surface.zig:6434` (re-read: `try self.queueRender();` under "All roads lead to requiring a re-render") | File unchanged | inferred: one renderer wake and one re-present per unchanged drag event | T3065 closed; remainder P3, unowned |
| C12 | fixed (incomplete), unchanged | `src/Surface.zig:2447` (re-read: plain `self.renderer_state.mutex.lock()` in `modsChanged`), `:4149` (re-read) | File unchanged | computed: 1 plain lock cycle per modifier press or release | T3066, T3099 closed; `:2447` unowned, P3 |
| C13 | fixed (ff322a6524, T3067), unchanged | `font/shaper/harfbuzz.zig:292-327` | File unchanged | quoted (T3067) | closed |
| C14 | fixed (incomplete), unchanged | `font/shaper/run.zig:221` (re-read: `indexForCell` per cell); `font/SharedGrid.zig:238` (re-read: shared lock); `renderer/generic.zig:3952`, `:4221` | Area files unchanged; the renderer lines moved +47 | quoted (T3067): about 400 us per cached 120x40 rebuild remains | T4211 todo P2 |
| C15 | fixed (incomplete), unchanged | `termio/Remote.zig:2710` (re-read: `const slice_bytes = 1024;`), `:2742` (re-read), `:2397` | File unchanged. `lockPriority` sites now: `apprt/ipc/core_terminal.zig:42`, `apprt/win32/Surface.zig:6944`, `:7672`, `:7688`, `renderer/generic.zig:1797`, `src/Surface.zig:4104`, `:4257`, `:4641` (grep, same eight) | computed: 512 lock cycles per 512 KiB wake | T3228 todo P2 |
| C16 | fixed (c7ff8eab01, T3069), unchanged | `termio/stream_handler.zig:1342-1349` | File unchanged | n/a | closed |
| C17 | fixed (15c308d6c5, T3099), unchanged | `src/Surface.zig:2445-2469` (start re-read) | File unchanged | n/a | closed |
| C18 | fixed (incomplete), unchanged | `renderer/generic.zig:1877-1880` (re-read: any dirty frame calls `link_matches.invalidate()`) | Remainder is C31 | see C31 | T3100 closed; T4236 |
| C19 | **fixed (f77bdb51a5, T3149)** | `font/WindowsFontIndex.zig:190-240`, `:274-327`, `:384-437`; `apprt/win32/App.zig:1041-1044` (all read) | Both halves of the id are gone: no query waits on the mutex for a build, and a rebuild after a font install runs on the `font-index` thread with the caller answering from the old snapshot plus the new files. What the first window can still pay is PA-C34 | quoted (T3149, Debug, this box): first family query with no snapshot 8-11 ms against a 54.5 ms build; with a snapshot 0.16 ms | T3149 done |
| C20 | **closed by decision, cost now measured** (258f9f9123, T3141) | `renderer/generic.zig:1471`, `:1543`, `:1592`, `:2359-2365`, `:2484` (re-read: the mechanism is all still there) | T3141 changed no behaviour. It timed the first frame after a release and kept the release. T3112 (b48554a625) makes the cycle rarer for a pane whose only output is title changes (`Thread.zig:1025`, `released_max_skip_ns = 30 s`) | quoted (T3141, Debug, 4 panes 630x404): 2.4-3.5 ms for the first frame back against 1.1-1.7 ms for the next, so 1.0-1.9 ms extra, on the render thread | T3141 done. Not re-opened: the number is under the task's own 2 ms bar |
| C21 | still open | `termio/Exec.zig:1676` (re-read: one `processOutput` over `buf[0..filled]`); `termio/Remote.zig:2397` (re-read, still the only `yieldToPriorityWaiters` caller outside `State.zig`) | Files unchanged | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 todo P3 |
| C22 | still open, lines moved | `scripts/perf-baseline.ps1:134` (re-read: `[switch]$BusyPersistence`, still opt-in), `:1307` (re-read: the regex stops at `kb_per_s`); `termio/Exec.zig:1656` (re-read: the line prints `coalesce_waits_per_s`) | The script's +318 lines are display-state, object-type and animation work; the busy phase default and the regex are as they were | measurement gap | T3302 todo P2; its `:116` is `:134` |
| C23 | still open | `termio/Exec.zig:1629-1644` (re-read); `termio/read_coalesce.zig:38-49` (re-read) | Files unchanged | computed: up to 1 ms on a burst's tail | T3303 todo P3 |
| C24 | still open, lines moved | `renderer/Thread.zig:837`, `:862-867`, `:1004-1013` (all re-read) | T3112 touched only `shouldPresent`; the wake and pace lines are the same code one line lower. T4240 (3f7c806510) stops drawing while the display sleeps; it is in `src/apprt/win32/` and was not read here | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 todo P2 |
| C25 | still open | `src/Surface.zig:1252-1256` (re-read) | File unchanged | inferred: 10-30 ms once per such pane open | T3875 todo P3 |
| C26 | still open, lines moved | `apprt/win32/App.zig:2667`, `:14153-14158`; `crash_auto_send.zig:65-78` (re-read: `pendingAuto(a)` runs before the setting is consulted) | `crash_auto_send.zig` unchanged; the `App.zig` call sites are +37 / +38 | inferred: 6-20 ms once per launch at about 200 files | T4136 todo P3 |
| C27 | still open, line moved | `apprt/win32/hang_watchdog.zig:37` (re-read: `poll_ms: u32 = 1_000`); `App.zig:2709` | `hang_watchdog.zig` unchanged | computed: +2 wakeups/s per app process | T4188 todo P3 (= PA-W31); its `App.zig` line is `:2709` |
| C28 | still open, lines moved | `apprt/win32/Surface.zig:6427`, `:6551`, `:7688` (re-read by grep); `src/Surface.zig:4641-4642`, `:4257-4258` | The win32 diff in the range is the hero snapshot buffer only | computed: 3 priority lock cycles per encoded key press outside Win32 Input Mode, where 1 would do | T4212 todo P3 (= PA-W32 = PA-R37) |
| C29 | still open | `font/shaper/harfbuzz.zig:320-323` (re-read: `face.ft_mutex.lock()` around `harfbuzz.shape`) | File unchanged. Confidence low on the cost mattering | inferred: one shape call per wait | T4213 todo P3 |
| C31 | still open | `src/Surface.zig:2615` (re-read); `terminal/render.zig:287-289` (re-read); `renderer/generic.zig:1877-1880` (re-read) | No diff at any of the three sites | inferred: one viewport string and every link regex per cell crossed on a link | T4236 todo P3; its `generic.zig` cite `:1854-1857` is `:1877-1880` |
| C32 | still open | `font/SharedGrid.zig:108-116`, `:119-123`, `:446-462` (all re-read) | File unchanged | inferred, as audit-10 | T4237 todo P3 |
| C33 | still open | `font/SharedGrid.zig:475-482` (re-read) | File unchanged | inferred: bounded and small | T4237 todo P3 |

## Fixed this round

### PA-C19: fixed by f77bdb51a5 (T3149)

- **Was** (2c97a82107): `candidates` took the index mutex and called
  `currentLocked`, which built the whole snapshot on the calling thread when it
  was missing or stale. The prewarm thread held the same mutex for its build,
  so the first query waited for it.
- **Now:**
  - `App.init` starts the build before config load
    (`apprt/win32/App.zig:1044`); `warm` (`:244-248`) spawns the build thread
    and returns.
  - `candidates` reads the folder stamp, takes a counted hold on whatever
    snapshot exists (`acquire`, `:274-281`) and scans it with the mutex
    released. If the snapshot is current it is done.
  - No snapshot yet: `probe` (`:384-437`) walks the folders and opens faces
    itself. A family query returns at the first face of exactly the wanted
    style (`:431-432`). Any no-snapshot probe returns `.superseded` as soon as
    `ready` flips (`:410`), and the loop answers from the snapshot instead.
  - Stale snapshot: the old entries are used and `probe` opens only files that
    are not in `Snapshot.files` (`:414`), while a build thread replaces the
    snapshot (`buildMain`, `:317-326`).
- **The mutex is never held across file I/O.** Every critical section is a
  pointer read, a counter and at most one thread spawn (`:274-306`), or the
  swap (`:317-326`).
- **Quoted from T3149 (Debug build, this box, a temporary test, not
  committed):** first family query with no snapshot 8-11 ms (Consolas 10.0,
  Cascadia Mono 8.2, Courier New 11.4) against 54.5 ms for a build; with the
  snapshot 0.16 ms; an uncovered codepoint with no snapshot probes in 48 ms.
- **Complete for what the id said.** What is left of the first-window cost is
  PA-C34.

### PA-C20: closed by T3141 (258f9f9123) on a measurement

Not a fix: the release and the re-create are as audit-10 described them. T3141
added two `info` lines around the first frame after a release
(`renderer/generic.zig:2385-2403`, `:2600-2602`; `timed_start` `:2389`) and measured 1.0-1.9 ms of
extra cost in Debug on the render thread, under its own 2 ms bar for doing
anything. The id is closed by that decision. Area R owns the timing code.

## Review of the commit that touched the area: f77bdb51a5 (T3149)

- **No query can wait for a build.** `candidates` calls only `readStamp`,
  `acquire`, `release` and `probe`. The only waits on `built` are `deinit`
  (`:166`), `refresh` (`:261`) and `waitIdle` (`:269`); `refresh` and
  `waitIdle` have no caller outside the tests (grep, then read), and the shared
  index is never deinitialized.
- **Lifetime.** A query's hold is taken and dropped under the mutex; the build
  thread drops the index's own hold on the old snapshot when it installs the
  new one (`:320`), so an old snapshot lives until its last reader releases.
  `buildMain` touches `self` last inside the lock, which is what lets `deinit`
  return when `building` clears.
- **The retry loop ends.** `.superseded` is only returned with no `known`
  snapshot and `ready` set; `ready` is set under the mutex together with
  `snapshot` (`:321-323`), so the next `acquire` finds one, and a probe with a
  `known` snapshot always returns `.complete`.
- **Lock hold is shorter than before** for the common case: the entry scan and
  the path copies used to run under the index mutex, so two grids' cache
  misses queued behind each other; now they run in parallel. The price is two
  mutex round trips per query instead of one.
- **New cost in the stale window (computed, not filed).** Until the rebuild
  lands, each query creates a FreeType library (`:393`), lists both folders and
  formats and hashes one path per font file (`:412-414`), under the caller's
  grid lock when the caller is a fallback lookup. That is a directory listing
  per first-seen codepoint for the tens of milliseconds a rebuild takes after
  a font install. Before, the same caller held the grid lock for the whole
  rebuild.
- **New cost per rebuild (computed, not filed).** One detached thread per
  build (`:298-305`) where there was one for the life of the process. The
  first is created before any window exists. A later one, after a font
  install, is created while GL contexts are alive; this build thread never
  makes a context current, which is the condition `os/reusable_thread.zig:5-9`
  gives for the NVIDIA driver's per-thread residue, so nothing is expected to
  be stranded. An installer that writes many files can cause a few builds in a
  row; they are serialized by `building` and only started by a query.
- **Memory:** `Snapshot.files` adds one hash slot per font file; the keys are
  the path strings the entries already own. A second snapshot exists only
  between a rebuild's end and the last old reader's release.
- **Failure paths, read:** a thread that will not start leaves queries probing
  and the next query retries (`:298-302`). A build that fails with out of
  memory installs nothing, so every query then probes the whole folder; rare
  enough not to file.
- **Matched faces are opened twice on the probe path:** once in `probe`
  (`:418`) and again by discovery's re-check (`discovery.zig:977`). One or two
  faces per query; negligible.
- **Tests, quoted from T3149, not run here:** the new test holds the build at
  a gate and asserts `builds == 0` after every style and a covered and an
  uncovered codepoint; the install test asserts the new font is returned while
  `builds` is still 1.

## New findings

One, P3, in code written by T3149. The next free id after it is PA-C35.

### PA-C34 (P3): before the font index lands, the first window still makes four separate folder walks on the GUI thread, and for a font installed per-user or a family without all four styles each walk is a full one

- **From:** f77bdb51a5 (T3149); it is what PA-C19's fix left.
- **Where:** `src/font/SharedGridSet.zig:191-195` (one `disco.discover` per
  style per `font-family` entry, on the thread creating the grid);
  `src/font/WindowsFontIndex.zig:403-432` (`probe`), `:576-593`
  (`globalInit`: the system folder first, the per-user folder second).
- **Code relied on:**
  - `SharedGridSet.zig:191-195`:
    `inline for (@typeInfo(Style).@"enum".fields) |field| {` ...
    `for (key.descriptorsForStyle(style)) |desc| {` ...
    `var disco_it = try disco.discover(self.alloc, desc);`
  - `WindowsFontIndex.zig:403`: `for (self.dirs) |dir_path| {` and `:410`:
    `if (known == null and self.ready.load(.acquire)) return .superseded;`
  - `:431-432`:
    `if (known == null and family != null and info.style.score(want) == perfect)`
    / `return .complete;`
  - `:579-589`: `SYSTEMROOT\Fonts` is `global_dirs[0]`,
    `LOCALAPPDATA\Microsoft\Windows\Fonts` is `global_dirs[1]`.
- **What happens:** each of the four style lookups (regular, bold, italic,
  bold italic) is its own `candidates` call, and with no snapshot each one
  starts its own `probe`: a new FreeType library and a walk from the first
  file of the system folder, opening every face it passes. The early exit
  needs a face of the family with exactly the wanted style. Three cases:
  1. **A system font with all four styles** (the case T3149 measured): each
     walk stops at that face. Four walks, not one.
  2. **A font installed for the current user only** (what a font's
     "Install" does on current Windows, and where most developer fonts land):
     the family's files are in the second folder, so every walk first opens
     every face in `C:\Windows\Fonts`.
  3. **A family with no face of the wanted style** (a variable font shipped
     as one upright and one italic file, a family with no bold italic, a
     `font-family` that is not installed): `score(want) == perfect` is never
     true, so the walk goes to the end of both folders.

  In cases 2 and 3 only `ready` flipping stops the walk, so the GUI thread
  is busy until the build thread finishes: the wait PA-C19 described, less
  the head start the build got from `App.init`, with the GUI thread opening
  the same files the build thread is opening.
- **Cost:**
  - quoted (T3149): one early-exit family walk 8-11 ms; one full walk 48 ms;
    one build 54.5 ms (Debug, this box).
  - computed from those: case 1 is up to 4 x 8-11 = 32-44 ms on the GUI
    thread if the build has not landed, against the 8-11 ms the task's
    summary states; cases 2 and 3 are the remaining build time (a full walk
    costs about what the build does).
  - **not measured:** how much of the build is already done when the first
    window's grid is created (the time from `App.zig:1044` through config
    load and window creation). If that is more than the build takes, none of
    this happens and every lookup is the 0.16 ms snapshot path. T3149 did
    not record it.
- **Not a regression:** before T3149 every case waited for the whole build.
- **Fix shape (any one):**
  - Give the no-snapshot path a short bounded wait on `built` before probing
    (the original task's "wait only on what is left"), and probe only if the
    build is still far off. Needs the measurement above to pick the bound.
  - Make one probe serve all four styles: on the first no-snapshot family
    query collect every face of the family until all wanted styles are seen,
    and keep that small result for the next three queries.
  - For a family query with no snapshot, walk the per-user folder first.
    It is small, and it is where case 2's files are.
- **Risk:** low for the folder order and the shared probe (ordering among
  equal-score faces could differ from a fresh index until the snapshot lands,
  which the function's comment already allows). The bounded wait puts a wait
  back on the GUI thread and should not be done without the number.
- **Confidence:** high on the mechanism (all cited lines read at HEAD), none
  on how often the build is still running at the first lookup.
- **Duplicate elsewhere:** none known.

## Checked and found clean

- **`candidates` with a current snapshot** (`:203-217`): one stamp read (two
  directory opens, as since T3011; audit-3 "Residual 3"), two short mutex
  holds, the scan and the copies outside the lock.
- **`acquire` / `release` / `dropLocked`**: every `refs` change is under the
  mutex; a snapshot cannot be freed under a reader.
- **`buildMain`**: one build at a time; `ready` and `snapshot` change in the
  same critical section.
- **`probe`'s superseded check** is one atomic load per font file.
- **Negative results are still cached by the grid**
  (`font/SharedGrid.zig:252`, "This even caches negative matches"), so a
  codepoint that probed to nothing is not probed again.
- **`discovery.prewarm`** (`discovery.zig:26-28`) compiles to nothing on
  other backends; `Windows.init`'s second call (`:917`) is a mutex take and a
  null check.
- **Unchanged files:** audit-10's clean list stands.

## Not covered

- No measurement. PA-C34's head start, PA-C31's per-cell cost, PA-C32's
  threshold, PA-C24's wake rate and PA-C26's launch cost are unmeasured.
- The unchanged part of the area was not hunted again for findings missed in
  earlier rounds; ten rounds have read it and nothing in it moved. The one
  older item checked against the record is the per-query `readStamp`, which
  audit-3 already noted.
- `src/renderer/` beyond the three diffs listed in Method step 3 is area R's:
  the T3141 timing code, T3112's `presentRedrawsReleased` (a `draw_mutex`
  take on the render thread per unchanged, unforced present decision) and
  T3142's storage accounting were read as diffs only.
- `src/apprt/win32/` was read only for the shifted lines C15, C26, C27 and
  C28 cite, the `App.init` prewarm call and the `Surface.zig` diff. T4240's
  display-sleep gate, which may bear on PA-C24, is area W's.
- The Mac and GTK builds of the shared changes; FreeType, HarfBuzz and
  Oniguruma sources; `src/build/` and `src/cli/`.

## Task hygiene

- **T3149:** its summary and commit message give "8-11 ms" for the first
  lookup. That is one of four style lookups, for a system font that has the
  wanted style (PA-C34).
- **T3141:** closed with no behaviour change; PA-C20 is closed by decision,
  not fixed. If the release is ever reconsidered the two log lines are the
  measurement.
- **T4236 (PA-C31):** its `renderer/generic.zig:1854-1857` is `:1877-1880`;
  the config-reload invalidation `:3071` is `:3118`.
- **Line numbers in open tasks (carried and new):** T3298's title cites
  `renderer/Thread.zig:744` (`consume` is `:837`); T3299's `:735-738` is
  `:828-831`; T3301's `Exec.zig:1681` is `:1676`; T3303's `:1635-1650` is
  `:1629-1644`; T3302's `perf-baseline.ps1:116` is `:134`; T4136's `App.zig`
  lines are `:2667` and `:14153-14158`; T4188's `App.zig:2653` is `:2709`;
  T4212's are `win32/Surface.zig:6427`, `:6551` and `Surface.zig:4640-4645`.
- **Carried, unowned:** the drag's unconditional `queueRender`
  (`src/Surface.zig:6434`, T3065's remainder); `modsChanged`'s plain lock
  (`src/Surface.zig:2447`); `sendOverflow`'s per-message notify
  (`termio/mailbox.zig:261-262`, re-read; file unchanged). T3228 still counts
  "render posts" that T3061 removed.
- **Old note still open:** `wakeupCallback` returns `.rearm` on a wait error
  at `renderer/Thread.zig:828-831`, before `consume` at `:837`. T3299 (todo,
  P3).

## Summary

Counts over the 32 existing ids (C01-C29, C31-C33) plus this round's new one,
counted as `../audit-10.md` counts them ("fixed" includes the incomplete
ones); PA-C20 is counted apart as closed by decision.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| C: shared Zig core | 19 | 5 (C11, C12, C14, C15, C18) | 12 | 1 (C20: measured, closed by decision) | 0 | 1 (C34) |

- **Fixed since audit-10:** 1. PA-C19 (f77bdb51a5, T3149).
- **Fixed (all rounds):** 19. C01-C19, of which 14 complete and 5 incomplete:
  C11 (the drag's `queueRender`), C12 (one plain lock per modifier change),
  C14 (per-cell `getIndex` and hashing, T4211), C15 (the 1 KiB slice, T3228),
  C18 (the hover invalidates its own cache, PA-C31 / T4236).
- **Still open:** 12. C21 (T3301), C22 (T3302), C23 (T3303), C24 (T3298),
  C25 (T3875), C26 (T4136), C27 (T4188), C28 (T4212), C29 (T4213), C31
  (T4236), C32 and C33 (T4237). No mechanism changed; six have moved lines.
- **Changed:** 1. C20: its cost is now quoted (1.0-1.9 ms extra on the first
  frame after a release, Debug) and T3141 closed it without a code change.
- **Wrong:** 0.
- **New:** 1. PA-C34 (P3): with no font index yet, the first window's four
  style lookups each walk the Fonts folders on the GUI thread, and for a
  per-user font or a family missing a style each walk runs until the build
  lands.
- **Regressions from fixes:** none. T3149 adds a per-query directory listing
  only during the tens of milliseconds after a font install, where there used
  to be a whole rebuild under the grid lock.
- **Open P0:** none. **Open P1:** none in this area. The highest open items
  are P2: C14's remainder (T4211), C15's (T3228), C22 (T3302) and C24 (T3298).

Tracker corrections this implies: file PA-C34 as a P3 task (its first step is
the missing measurement: time from `App.init`'s prewarm to the first
`candidates` call against the build time).

The next free id is PA-C35.
