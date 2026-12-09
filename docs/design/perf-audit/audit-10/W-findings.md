# Audit-10, area W: the win32 frontend (T4218)

- **Date:** 2026-12-09
- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, message loop, timers, polls)
- **Audit:** audit-10, a re-audit of `../audit-9/W-findings.md`
  (PA-W01..PA-W32), with `../audit-1..8/W-findings.md` for each id's original
  description
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/W-findings.md`, `../audit-9.md`, the task files'
  front matter, `git log` / `git diff` of f049aa58e2..2c97a82107
- **Scope:** `src/apprt/win32/` without the renderer presenters (area R) and
  the viewer panes (area V)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured this turn. Every verdict is from reading the code
at HEAD and the diffs since audit-9; every cost is either quoted from a commit
message or a task file (and said to be) or computed/inferred from the code.

## Method

1. Read audit-9's file whole; took its 32 ids as the list to reconcile.
2. Task states from the task files' front matter. **One PA-W task closed
   since audit-9:** T3075 (`done`, 140e512323), PA-W01's remainder. Still
   `todo` with `commits: []`: T3116, T3117, T3118, T3119, T3120, T3122,
   T3143, T3144, T3304, T3305, T3306, T3307, T3866, T3867, T3868, T4125,
   T4130, T4131, T4181, T4187, T4188, T4192, T4193, and T4212 (filed by
   audit-9 for PA-W32 = PA-C28 = PA-R37).
3. `git log f049aa58e2..2c97a82107` (44 commits) and
   `git diff --stat ... -- src/` (64 files, +2350 / -194). Seven commits touch
   the area or a file a finding cites: 140e512323 (T3075), 4d06925fe2
   (T3091), d3c88e5ae2 (T3092), d3983b65d5 (T3106), cc77393d2e (T4154),
   1ea63696ce (T3968), 9d56ac261c (T3080, `scripts/perf-baseline.ps1`).
   27d592891f (T4153) changed no file in `src/` (its code landed before
   audit-9 as dd563c6ac6; this commit is the film proof and test gating).
4. Read the whole diff of `App.zig` (+62), `Window.zig` (+102),
   `Surface.zig` (+17), `WindowPresenter.zig` (+47), `resize_prelayout.zig`
   (+37), `session_layout.zig` (+77), and the two new files whole:
   `layout_writer.zig` (301 lines), `resize_burst.zig` (the +98 of T4154's
   `releaseWait`, read with the rest of the file). The 22 other changed area
   files carry only T3075's one-line spawn-config change (plus the import);
   the diff of `SettingsWindow.zig` and `LocalAgent.zig` was printed, the rest
   confirmed by the diff stat (3 to 5 lines each) and a grep at HEAD.
5. Re-located every finding's cited lines at HEAD by function name. Of the
   cited files only `App.zig`, `Window.zig`, `Surface.zig` and
   `SettingsWindow.zig` changed.
6. For new findings: read every added thread, wait loop, allocation and
   per-event path in the area diff at HEAD.

## What moved since audit-9

| Commit | Task | PA | What it did in this area |
|---|---|---|---|
| 140e512323 | T3075 | PA-W01 remainder | every shipped `std.Thread.spawn(.{}` in `src/apprt/win32` now passes `thread_stack.config` (64 KB commit); a new audit (`test\win32\thread-stack-audit.ps1`) fails on a spawn or `Pool.init` without a stack size |
| d3983b65d5 | T3106 | none (main intake) | new `layout_writer.zig`: the session-layout manifest's fsync + rename run on one lazily spawned writer thread, latest body wins; `App.flushSessionLayout` at quit and `WM_ENDSESSION`. Quoted from the commit: 6.34 ms of UI thread per banner change at 8 panes before, 0.70 ms after |
| cc77393d2e | T4154 | none | `resize_burst.releaseWait` (`resize_burst.zig:158`); `growLatchGuard` (`Window.zig:23180`) now aims a held grow's release at a band ahead of the compose; the grow latch is **on by default** |
| 1ea63696ce | T3968 | none | shrink latch and moved latch, both **on by default** (`Window.zig:23128`, `:23148`): every edge-drag step on all four edges is laid out in `WM_WINDOWPOSCHANGING`, held, and run through `growLatchGuard` |
| d3c88e5ae2 | T3092 | area R/M | `WindowPresenter.PaneLink.dropSpareSlots` (`:443`), `drop_owed`, a renderer wake in `sync`; `Surface.wakeRenderer` (`Surface.zig:1978`) |
| 4d06925fe2 | T3091 | area R/M | `Surface.windowMinimized` (`Surface.zig:3111`), one `IsIconic` on the renderer thread at a hidden release |
| 9d56ac261c | T3080 | (PA-W05's tool) | `perf-baseline.ps1` measures busy CPU three times and reports the median |

Line shifts in cited files: `Window.zig` +0 below line 22870, +56 after the
latch block (so `dropDeskCanvas` 23498 -> 23554, the idle-trim dispatch 25911
-> 25968). `App.zig` +1 after line 8, +10 after 562, +11 after 3047, +16
after 3174, +18 after 3497, +44 after 3504. `Surface.zig` +7 after 1972, +17
after 3096. `SettingsWindow.zig` +1 after line 50.

## Verdicts

Confidence is **high** unless a row says otherwise. Costs are as the earlier
audits recorded them where the mechanism did not change.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | **fixed** (90e57ab70, T2985; remainder 140e512323, T3075) | `src/os/thread_stack.zig:30-36`; converted e.g. `App.zig:12285`, `:13168`, `:13389`, `:13969`, `:14803`, `LocalAgent.zig:289`, `:626`, `SettingsWindow.zig:451` | 0 shipped default-stack spawns left in the area: the 7 `Thread.spawn(.{}` remaining in `src/apprt/win32` are all inside `test` blocks (`clipboard_test_lock.zig:177`, `:187`, `:214`, `git_run.zig:536`, `gui_pump.zig:140`, `ipc_pipe_io.zig:266`, `:280`) | T2985, T3075 closed. No remainder. See the fix review for one note |
| PA-W02 | **fixed** (2fe99e84f, T2986), unchanged | `Window.zig:23554` (`dropDeskCanvas`), `:23567` (`noteSizeStep`), `:23587` (`settleSizeBurst`) | same shape; T3968/T4154 changed the in-loop edge drag only | T2986 closed. T3116 (todo) owns the measurement |
| PA-W03 | **fixed (incomplete)**, unchanged | gate `Window.zig:21802-21805`, `chromeBandReach` `:21847`; over-wide `invalidateTabBar` `:21052`, `invalidateCaption` `:21075` | lines below 22870 did not move; remainder is PA-W18 and `measureTitleText` `:21373` | T2987 closed; T3117, T3143 (todo) |
| PA-W04 | **fixed** (f51045ceb, T2988), unchanged | `Window.zig:20898`, `:16188` | unchanged | T2988 closed. T3118 (todo) |
| PA-W05 | **fixed** (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1:919` (`Get-ThreadCtx`), `:956` (`Get-ThreadIdentity`), `:1007` | T3080 added +141 lines around the busy-CPU measurement; the per-thread attribution functions are still there. Tooling, not re-read line by line | T2989 closed. T3119, T3120 (todo) |
| PA-W06 | **fixed** (c23205794, T2990), unchanged | `activity_sample.zig:157`, `:167`; `ActivityMonitor.zig:548` | files unchanged | T2990 closed. T3122 (todo) |
| PA-W07 | **fixed** (f96c6723d6, T2991), unchanged | `App.zig:1653` (`pollVisibility`), `:1683` (`visibilityPollParks`) | body unchanged, +10 lines | T2991 closed |
| PA-W08 | **fixed (incomplete)** (98c45a3027, T2992), unchanged | `pane_grab_handle.zig:231-237` (`if (p.over_viewer) return true;` `:234`); `PaneGrabHandle.zig:283`, `:287`, `:317`; `App.zig:2998` (`routeGrabLeave`) | re-read at HEAD: the 50 ms poll still never stops while the pointer rests over a viewer pane. **Still no task** (searched the task files for `PA-W08` and `over_viewer`: only T2992 itself) | T2992 closed. File the remainder (P3) |
| PA-W09 | **fixed** (3a599e2ce9, T2993), unchanged | `system_colors.zig:84`, `:160`, `:169`; `Window.zig:1872`, `:1897` | unchanged | T2993 closed |
| PA-W10 | **fixed (incomplete)** (fe2c0e6131, T2994), unchanged | `stackGrid` `Window.zig:13100`, `stackGridShifted` `:13145`, `noteStackRows` `:13192`, `sidebarDragModel` `:19197`, `preplaceDragVisuals` `:19004`; also `preSizeViewerPages` `:22993` (`var grid = self.stackGrid() orelse return;`) | non-paint callers still build the grid per call | T2994 closed. Remainder T4192 (todo, P3) |
| PA-W11 | **fixed** (c0141b7d82, T2995), unchanged | `PaneSidebar.zig:6083`, `:6096-6098`; `CardCache` `:792` | file unchanged | T2995 closed |
| PA-W12 | **fixed** (ce6ebe5701, T2996), unchanged | `Window.zig:15700`, `:16161`, `:16148`, `:15897` | unchanged | T2996 closed |
| PA-W13 | **fixed** (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356`, `:591-598`; `ReadonlyBadge.zig:236` | files unchanged | T2997 closed |
| PA-W14 | **fixed (incomplete)** (f2f1070beb, T2998), unchanged | per-call sites as audit-9 listed (`Window.zig:22329`, `:22350`, `:21612-21644`, `:21736`, `:15209`, `:15213`, ...), all below 22870, none moved | no edit in the range | T2998 closed. Remainder T4193 (todo, P3) |
| PA-W15 | **fixed** (b8d2947706, T2999), unchanged | `Surface.zig:978`, `:1043`, `:1046`, `:1050`; `Window.zig:4485-4488` | unchanged | T2999 closed |
| PA-W16 | **fixed** (b96d0604d1, T3000), unchanged | `Surface.zig:1772-1790` (`.carries_format` `:1786`); `pane_pool.zig:75-80` | unchanged | T3000 closed |
| PA-W17 | **fixed** (99efd0c58, T3095), unchanged | `sheet_workers.zig:36` | file unchanged | T3095 closed |
| PA-W18 | still open | `Window.zig:21052-21059`, `:21075-21080`; `mergedChrome` `:3098` | lines did not move | T3143 (todo, P2) |
| PA-W19 | still open | `Surface.zig:3063-3067` (free + alloc), publish free `:3266`, `freeSnapBufferLocked` `:3299-3303`; scheduler call `:3094`; driver `Window.zig:9098`, `HERO_SNAP_INTERVAL_MS` `:357` | re-read at the new lines; same code | T3144 (todo, P2); `Surface.zig` refs `+7` / `+17` |
| PA-W20 | still open | `Window.zig:8114`, `:2955`, `:8175`, `WindowBound` `:8047`, `window_timer_ids` `:8035`; `App.zig:8657` (`showWorkspace`) | unchanged | T3304 (todo, P2); `App.zig` ref `+44` |
| PA-W21 | still open (smaller, as audit-7 left it) | `Surface.zig:1772-1790`, `takeParkedWindow` `:1799`; `pane_pool.zig:34`, `:161` | unchanged | T3305 (todo, P3) |
| PA-W22 | still open | `HeroCarousel.zig:140`, `:326`; `hero_tile_card.zig:132`; `Window.zig:9183` | files unchanged | T3306 (todo, P3) |
| PA-W23 | still open (smaller, as audit-7 left it) | `Window.zig:11092`; `PaneSidebar.zig:1148-1152` | unchanged | T3307 (todo, P3) |
| PA-W24 | still open | `SettingsWindow.zig:2270` (`installedShells`), callers `:1442`, `:1460`, `:2431`, `Surface.zig:4714`, `new_tab_shell.zig:40`, `pane_restart.zig:78`, `ipc_settings.zig:478` | unchanged apart from line shifts | T3866 (todo, P3) |
| PA-W25 | still open | `PaneDesk.zig:3352`, `:3367`; `chrome_comp.zig:2149`; `Window.zig:17090` | unchanged | T3867 (todo, P2) |
| PA-W26 | still open | `pane_sidebar.zig:580`; `PaneSidebar.zig:704` | unchanged | T3868 (todo, P3) |
| PA-W27 | still open | `config_watch.zig:44`, `:125`; `viewer_watcher.zig:83`, `:171`; `App.zig:12163` (`rearmConfigWatch`), `:12200` | unchanged | T4130 (todo, P3); `App.zig` refs `+44` |
| PA-W28 | still open | `PaneSidebar.zig:4885-4922`; `pane_sidebar_sheen_comp.zig:111` | unchanged | T4131 (todo, P3) |
| PA-W29 | still open | `chrome_comp.zig:96`, `:1726`, `:1736`; `Window.zig:16816`, `:17075`, `:5351`, `:5377` | unchanged | T4125 (todo, P2), T4181 (todo, P3) |
| PA-W30 | still open | `chrome_comp.zig:1156`, `:1182`, `:1780-1788`, `:1808`, `:1830-1834`; `Window.zig:18910` (`chromeIdleTrimTick`), dispatched `:25968` | unchanged | T4187 (todo, P3); dispatch ref `+57` |
| PA-W31 | still open | `hang_watchdog.zig:37-38`, `:79`, `:95-120`; `App.zig:2672-2673` | unchanged | T4188 (todo, P3); `App.zig` ref `+10` |
| PA-W32 | still open | `src/apprt/win32/Surface.zig:7675` (`keyModeSnapshot`), plain `keyCallback` at `:6539`; core `src/Surface.zig:4030` (`keyCallback`), `:4615` (`encodeKey`) | T3099's edit to the core key path (`src/Surface.zig:4120-4140`) touched only the mouse-mods block; the second lock cycle is as audit-9 described | T4212 (todo, P3), filed by audit-9 |

No item is **wrong**. None changed in mechanism or size.

## PA-W01: now fixed in full (140e512323, T3075)

- Audit-9 counted 41 default-stack spawn sites in 28 files as the remainder.
  T3075 converted every shipped one to `thread_stack.config`. Quoted from the
  commit: "64 KB commit, the same 16 MB reserve, so stack depth is unchanged".
- At HEAD the area has no shipped `std.Thread.spawn(.{}`; the seven that
  remain are in `test` blocks (listed in the table; each one located under
  its enclosing `test "..."` line).
- The audit row (`thread-stack-audit.ps1`, guard `thread-stack`) is what
  keeps it fixed. Not run here.

## Fix-commit review

### 140e512323 (T3075): complete, one note

- Mechanical: `.{}` -> `thread_stack.config` and one import per file. No new
  cost.
- Note, not filed: the audit accepts any explicit `stack_size`, and two area
  threads name 256 KB rather than the 64 KB hint:
  `hang_watchdog.zig:79` (older) and the new `layout_writer.zig:94`
  (`std.Thread.spawn(.{ .stack_size = 256 * 1024 }, run, .{self})`). Per
  `thread_stack.zig:3-6` that number is the initial commit, so each of those
  two parked threads commits 256 KB where `thread_stack.config` would commit
  64 KB. 192 KB each, two threads per process (computed).

### d3983b65d5 (T3106): the disk half is off the UI thread; one remainder

- `writeIfChanged` (`session_layout.zig:601`) serializes and hashes on the
  UI thread as before and hands `path` + `body` to `LayoutWriter.submit`
  (`layout_writer.zig:82`): one mutex, one `Condition.signal`, no I/O.
- One pending slot, latest wins (`:102-106`), so a burst of changes costs at
  most one write behind the one in flight. One thread per process, spawned on
  the first submit, parked on a condition between jobs (`:152`), joined in
  `terminate` (`App.zig:3177-3180`).
- `flush` (`:113`) blocks the UI thread on the disk at quit and
  `WM_ENDSESSION` (`Window.zig:26224`), by design: the same write that used
  to run inline there.
- What still runs on the UI thread per change: capture, serialize, hash,
  `layoutPath` allocation. Quoted from the commit: 0.70 ms at 8 panes.
- Remainder: the persistence-off branch now queues a delete job on every
  sync. PA-W34 below.

### cc77393d2e (T4154) and 1ea63696ce (T3968): a deliberate wait, now on every edge-drag step

- Before the range the grow latch was off by default and a shrink or a
  left/top edge step was laid out in `WM_SIZE`. At HEAD all three latches
  default on (`envSwitchOn`, `Window.zig:23136-23141`), so every step of an
  edge drag on any edge: lays out in `WM_WINDOWPOSCHANGING`
  (`prelayoutForPos`, `:22849`), holds the chrome commits and the panes'
  swaps (`:22931-22934`), then runs `growLatchGuard` (`:26119`).
- The layout work is moved, not doubled: `prelayout_laid` (`:22943`) lets
  the `WM_SIZE` that follows only paint the desk, as for a right-edge grow
  before. The three switches are read once into file-scope optionals with an
  8-byte stack buffer; no allocation.
- The new cost is the guard's wait: a busy spin on the GUI thread. PA-W33
  below.
- Quoted from T4154's task file (the earlier `latchWait` guard, Debug,
  120 Hz): "viewer grow step 7.4 ms (134 fps) against 5.6 ms shipped", 26 of
  40 steps waited in the viewer scene. The `releaseWait` guard that shipped
  has no quoted step cost in the commit or the task files I read.

### d3c88e5ae2 (T3092) and 4d06925fe2 (T3091): no cost in this area

- `WindowPresenter.sync` (`:721-729`) adds two atomic loads per link per
  sync and one renderer wake for a pane that is owed its spare-slot drop.
  `dropSpareSlots` clears `drop_owed` on the retry, so the wake does not
  repeat.
- `Surface.windowMinimized` is one `IsIconic` per hidden release, on the
  renderer thread. The renderer half is area R's. T4221 (todo) holds the
  case both fixes miss.

### 9d56ac261c (T3080): tooling only

- `perf-baseline.ps1` gained the median-of-three busy CPU measurement.
  PA-W05's per-thread attribution is still present (`:919`, `:956`, `:1007`).

## New findings

### PA-W33: every held edge-drag step can busy-spin the GUI thread for up to most of a compose period, and the band it aims at is fixed in microseconds measured at 120 Hz (proposed P2, measure first)

- **Where:** `src/apprt/win32/Window.zig:23180-23224` (`growLatchGuard`),
  called at `:26119` on every `WM_WINDOWPOSCHANGING`;
  `src/apprt/win32/resize_burst.zig:146-150` (the band) and `:158-171`
  (`releaseWait`). Default-on since cc77393d2e (grow) and 1ea63696ce
  (shrink, left/top).
- **Code relied on:**

  ```zig
  // Window.zig:23212-23218
  const until = now + wait;
  while (true) {
      var t: i64 = 0;
      _ = w32.QueryPerformanceCounter(&t);
      if (t >= until) break;
      std.atomic.spinLoopHint();
  }
  ```

  ```zig
  // resize_burst.zig:146-150, :166-170
  pub const release_ahead_max_us: u64 = 5500;
  pub const release_ahead_min_us: u64 = 300;
  pub const release_ahead_aim_us: u64 = 3500;
  ...
  if (ahead >= lo and ahead <= hi) return 0;
  const wait = if (ahead > hi) ahead - aim else ahead + c.period - aim;
  ```

- **Mechanism:** a step whose release would land outside 0.3 to 5.5 ms ahead
  of the next compose is delayed, inside `WM_WINDOWPOSCHANGING`, until it
  lands 3.5 ms ahead. The delay is a spin loop on the GUI thread (one core
  at 100% for its length), not a sleep. The band is absolute: it does not
  scale with the compose period, and its edges come from films at 120 Hz
  only (`resize_burst.zig:136-145`: "120 Hz, viewer scene").
- **Cost (computed from the code, assuming a step's phase against the
  compose is uniform; not measured):**
  - 120 Hz (period 8.33 ms): 38% of steps wait, 2.0 to 5.1 ms each, mean
    about 1.3 ms per step.
  - 60 Hz (period 16.67 ms): 69% of steps wait, 2.0 to 13.5 ms each, mean
    about 5.3 ms per step.
  - 286 Hz and up: never waits (`if (aim >= c.period) return 0;`).
- **Why it may be more than it needs at 60 Hz (inferred, confidence low):**
  the film's bad zone was a release 6.1 to 8.3 ms ahead, where "the page ...
  needs about 8.7 ms". At 60 Hz a release 9 to 16 ms ahead gives the page
  that time, yet `ahead > hi` still pushes it back to 3.5 ms. Nothing in
  T4154 or T3968 records a 60 Hz film, and `edge-drag-rate.ps1` section J
  budgets "one 120 Hz compose" (`+ 8333`, line 649).
- **Not a regression of a PA fix;** it is the price of T3968/T4154's sync,
  which the films show working at 120 Hz. The finding is the unmeasured
  rate and CPU cost on a 60 Hz display, and that a terminal-only window
  (no viewer page to wait for) pays the same wait.
- **Confidence:** high on the mechanism and the arithmetic; low on the
  user-visible effect.
- **Fix shape:** measure an edge drag at 60 Hz first (step time and the
  `grow-latch-wait-us` trace). Then either express the upper edge as
  "period minus the page's lead" so a long period does not force a wait, or
  skip the upper-edge push when the tab has no viewer.
- **Risk:** the band is film-tuned; any change needs the night film on both
  refresh rates.
- **Priority:** P2 until measured (a 60 Hz panel is the common case); P3 if
  the measured step holds its rate.

### PA-W34: with session persistence off, every layout sync now queues a delete job and wakes the writer thread (proposed P3)

- **Where:** `src/apprt/win32/App.zig:3430-3431` and
  `src/apprt/win32/session_layout.zig:672-680`.
- **Code relied on:**

  ```zig
  // App.zig:3430-3431
  if (!self.config.@"session-persistence") {
      session_layout.clear(gpa, self.layoutWriter());
  ```

  ```zig
  // session_layout.zig:673-677
  const path = layoutPath(alloc) orelse return;
  if (writer) |w| {
      w.submit(.{ .path = path, .body = null });
      return;
  }
  ```

- **Mechanism:** `clear` has no "already deleted" memory (the branch sets
  `layout_body_id = null` right after), so each banner, tab, split or frame
  change with persistence off allocates the path, takes the writer's mutex,
  signals it, and the writer thread wakes to call `deleteFile` on a file
  that is already gone. It also spawns the writer thread in a process that
  will never write a manifest.
- **Cost (computed):** per sync, one thread wake (two context switches) and
  one failing `DeleteFile` on the writer, where audit-9's code made the same
  `DeleteFile` inline. Plus one parked thread (256 KB committed) for the
  life of the process. Before T3106 this path already paid the syscall, so
  the new part is the wake and the thread.
- **Reach:** only `session-persistence = false`; the default is true
  (`src/config/Config.zig:1222`).
- **Confidence:** high on the mechanism; the cost is small.
- **Fix shape:** remember that the delete was submitted (a bool beside
  `layout_body_id`, cleared when persistence comes back on) and return early;
  do not create the writer on this branch until a body exists.
- **Risk:** low. The delete must still be ordered behind a pending write the
  first time.
- **Priority:** P3.

Candidates read and dropped: the 256 KB explicit stack on the writer thread
(noted under T3075); `growLatchOn` repeating `envSwitchOn`'s body
(`Window.zig:23162-23170`, read once per process); the two extra
`QueryPerformanceFrequency` calls per held step; `layoutWriter`'s Debug-only
env read (once); `flush` blocking quit on the disk (by design);
`WindowPresenter.sync`'s per-link atomics.

## Checked and found clean

- `LayoutWriter.submit` frees a superseded body unwritten and never touches
  the disk on the UI thread unless the thread could not be spawned
  (`layout_writer.zig:95-99`).
- A failed write clears `prev` on the next capture (`takeFailure`,
  `session_layout.zig:602-604`), so a lost body is rewritten, not skipped.
- `growLatchGuard` returns at once unless the step is held
  (`if (!self.frame_hold or !self.frame_hold_grow) return;`), and a step is
  held only inside the size loop (`resize_prelayout.pendingClient` requires
  `in_size_loop`), so maximize, snap and programmatic moves never spin.
- `releaseWait` returns 0 with no compose clock, so a box without
  `DCompositionGetStatistics` never waits.
- The moved latch does not add a second layout per step: the pre-laid size
  is recorded (`Window.zig:22943`) for the `WM_SIZE` that follows.
- No `SetTimer` was added in the area diff. The one added thread is the
  layout writer.

## Not covered

- No build, test or measurement. PA-W33's step cost at 60 Hz and PA-W30's
  hitch still need a number.
- The renderer half of T3091/T3092 (`src/renderer/`), T3090/T3110
  (`src/font/`), T3096/T3098/T3100 (`src/renderer/`), T3069
  (`src/termio/`) and T3099's core edit: areas R, M and C. Read here only
  where the win32 frontend calls in.
- `scripts/perf-baseline.ps1`: only checked that PA-W05's functions remain.
- The 22 files that carry only T3075's spawn-config line were not each read
  beyond the diff stat and the HEAD grep.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 17 | 4 | 15 | 0 | 0 | 2 |

- **Fixed (complete):** 13 (PA-W01, PA-W02, PA-W04, PA-W05, PA-W06, PA-W07,
  PA-W09, PA-W11, PA-W12, PA-W13, PA-W15, PA-W16, PA-W17); completed this
  round: PA-W01 (140e512323, T3075)
- **Fixed (incomplete):** 4 (PA-W03: T3117 and PA-W18/T3143; PA-W08: 20 Hz
  remains over a viewer, still no task; PA-W10: T4192; PA-W14: T4193)
- **Still open:** 15 (PA-W18 to PA-W32)
- **Changed:** 0
- **Wrong:** 0
- **New:** 2 (PA-W33, proposed P2 measure-first; PA-W34, proposed P3)

Open P0/P1 in area W: none.

Open P2: PA-W18 (T3143), PA-W19 (T3144), PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), the follow-ups T3116, T3117, T3118, T3119, T3120, T3122, and
the new PA-W33 (no task yet). Open P3: PA-W21 (T3305), PA-W22 (T3306), PA-W23
(T3307), PA-W24 (T3866), PA-W26 (T3868), PA-W27 (T4130), PA-W28 (T4131),
PA-W30 (T4187), PA-W31 (T4188), PA-W32 (T4212), PA-W10's rest (T4192),
PA-W14's rest (T4193), T4181, the new PA-W34 (no task yet), and PA-W08's
remainder (no task yet).

No PA fix in the area regressed. Tracker edits this audit asks for: file
PA-W33 and PA-W34, file PA-W08's remainder (third round without a task), and
move the line references in the open PA-W tasks as the "What moved" section
lists.
