# Audit-12, area C: shared Zig core (T4259)

- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/`, `src/renderer/`, `src/viewer/` and `src/remote/`:
  `src/Surface.zig`, `src/termio/`, `src/terminal/`, `src/font/`,
  `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, plus
  the lines of `src/renderer/` and `src/apprt/win32/` that the area's ids
  cite)
- **Date:** 2026-12-14
- **Audit: audit-12, a re-audit of `../audit-11/C-findings.md`**
  (PA-C01..PA-C34; PA-C30 was never used)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75).
- **Input:** `../audit-11/C-findings.md`, `../audit-11.md`, `../README.md`,
  the task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-11; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 8d6825ed75..b48f1993f2` (259 commits) and
   `git diff --stat 8d6825ed75 b48f1993f2 -- src/` (75 source files; with
   `src/apprt`, `src/renderer`, `src/viewer` and `src/remote` excluded, 8
   files, +223 / -38).
2. **Eight commits touch the area.** Three are perf fixes for this area's ids:
   - e7edde8cb2 (T3228, PA-C15): `src/termio/Remote.zig`,
     `src/termio/mailbox.zig`.
   - 0c8c9ee8ec (T3298, PA-C24 = PA-R23): `src/renderer/Thread.zig`,
     `src/renderer/wake_coalesce.zig`, a comment in
     `src/termio/stream_handler.zig`.
   - c7898d0324 (T3302, PA-C22): `scripts/perf-baseline.ps1`,
     `scripts/lib/PerfCounters.ps1` (no Zig).

   The other five are feature work: 02582b50d9 (T4251, `src/Surface.zig`),
   3da3457b81 (T4305, `src/cli/`), f3bf167714 (T3171,
   `src/build/GhosttyReleaseNotes.zig`), and the Mac merge d63b6771eb with its
   two Mac commits (`src/config/Config.zig`, `src/cli/`).
3. Read in full: `git diff 8d6825ed75 b48f1993f2` for `src/Surface.zig`,
   `src/config/Config.zig`, `src/termio/`, `src/cli/` and `src/renderer/`.
   Then at HEAD: `termio/Remote.zig:2294-2401` and `:2706-2877` (`feedSlices`,
   `nextDrainSlice`, `drainRing`), `termio/mailbox.zig:150-303`,
   `renderer/Thread.zig:468-600` (the mailbox drain's `.visible`, `.pace`,
   `.reset_cursor_blink` arms), `:695-745`, `:822-1055` (`wakeupCallback`,
   `renderCallback`, `paceDelayMs`, `shouldPresent`), `:1136-1250` (the cursor
   and idle timers), all of `renderer/wake_coalesce.zig`,
   `termio/Termio.zig:675-736` and `:1205-1236`,
   `datastruct/blocking_queue.zig:105-180`, `renderer/OpenGL.zig:2196-2206`
   (`hiddenWake`).
4. Every producer of the renderer mailbox was listed by grep and each push
   site read (`src/Surface.zig`, `src/termio/`, `src/apprt/win32/Surface.zig`),
   because the T3298 review turned on it. The win32 reveal path was read only
   as far as `Window.applyOcclusion` (`apprt/win32/Window.zig:5580-5597`),
   `PaneView.setVisible` (`PaneView.zig:310-319`) and `Surface.setVisible` /
   `setPace` (`win32/Surface.zig:2110-2141`).
5. Every PA-C task file's `status:` and `commits:` read. **Three closed since
   audit-11: T3228 (e7edde8cb2), T3298 (0c8c9ee8ec), T3302 (c7898d0324).**
   Still `todo` with no commits: T3299, T3301, T3303, T3875, T4136, T4188,
   T4211, T4212, T4213, T4216, T4236, T4237, T4253 (PA-C34), T4348 (the Mac
   check for T3298).
6. For every id that is not closed, at least one cited line was re-read at
   HEAD; the verdict table marks which ("re-read"). Cites without it rest on
   the file having no diff in the range.
7. New findings only from code changed in the range and from what a fix left.
   The rest of the area has an empty diff and was not re-hunted (see Not
   covered).

## What moved since audit-11

| File | Change | Task / commit |
|---|---|---|
| `src/termio/Remote.zig` (+93 / -13) | `drainRing` pops `slice_len` bytes, starting at `slice_bytes` (1 KiB, `:2710`) every wake and doubling up to `slice_bytes_max` (= `max_parse_slice`, 4 KiB, `:2718`) while `nextDrainSlice` (`:2733-2737`) sees the last slice post few enough mailbox messages. A wake's byte budget is explicit (`max_bytes_per_wake`, `:2723`; loop condition `:2777`). Two tests added, one updated. | T3228 (e7edde8cb2) |
| `src/termio/mailbox.zig` (+13) | `Mailbox.queued()` (`:287-291`) and `Mailbox.capacity` (`:294`). | T3228 |
| `src/renderer/Thread.zig` (+14 / -4; area R's file) | `wake_coalesce.consume` moved from the top of `wakeupCallback` to `renderCallback` (`:969`), after the hidden return (`:957-960`). A wakeup that builds no frame leaves the flag set. | T3298 (0c8c9ee8ec) |
| `src/renderer/wake_coalesce.zig`, `src/termio/stream_handler.zig:55-57` | Comments for the above. | T3298 |
| `scripts/perf-baseline.ps1`, `scripts/lib/PerfCounters.ps1` (new) | `-BusyPath both\|exec\|agent`, default `both` (`perf-baseline.ps1:187`); the busy phase runs persistence-off into `busy` / `resize` and through the agent into `busy_agent` / `resize_agent`. The counter parser moved to `PerfCounters.ps1` and reads `coalesce_waits_per_s` (`:30`). | T3302 (c7898d0324) |
| `src/Surface.zig` (+56 / -6) | `forwardsCommand` (`:3049-3057`): a shell picked by the apprt is not overridden by the configured `command`. One bool per pane open, plus a test. | T4251 (02582b50d9) |
| `src/config/Config.zig` (+16) | `macos-pane-header` (a bool, Mac only). | Mac merge d63b6771eb |
| `src/cli/split.zig`, `src/cli/verb_flags.zig` | `+split --tab`: a flag name and help text. | T4305 (3da3457b81) |
| `src/build/GhosttyReleaseNotes.zig` | Build-time only. | T3171 |
| **No change** | `src/terminal/`, `src/font/`, `src/input/`, `src/os/`, `src/crash/`, `src/pty.zig`, `src/termio/Exec.zig`, `Termio.zig`, `read_coalesce.zig`, `src/renderer/generic.zig`, `hang_watchdog.zig`, `crash_auto_send.zig`, `src/datastruct/`. | |

Line shifts in cited files:

- `src/Surface.zig`: +3 from old `:1156` to `:2888`, +52 from old `:3031` on.
  `modsChanged`'s plain lock `:2450`; `mouseRefreshLinks`' hover dirty flag
  `:2618`; `lockPriority` `:4156`, `:4309`, `:4693`; the plain lock in the
  modifier link refresh `:4201`; the drag's `queueRender` `:6486`;
  `occlusionCallback`'s push `:4882`, `paceCallback`'s `:4895`,
  `focusCallback`'s `:4915`. The closed ids' cites move the same way (C01
  `:2441`, `:4174`, `:6372`; C07 `:3788`; C08-C10 `:6043-6052`, `:6115-6145`;
  C17 `:2448-2472`; computed from the diff's offsets, not re-read).
- `src/termio/stream_handler.zig`: +1 from `:57`. `queueRender` `:198-201`.
- `src/termio/Remote.zig`: none before `:2706`. `slice_bytes` `:2710`; the
  drain buffer `:2772`; the pop `:2808`; the `yieldToPriorityWaiters` call is
  still `:2397`.
- `src/termio/mailbox.zig`: none before `:283`. `sendOverflow`'s notify is
  still `:261-262`.
- `src/renderer/Thread.zig`: the wait-error return is still `:828-831`;
  `hiddenWake` `:854-855`; the pace block `:864-869`; `consume` `:969`;
  `paceDelayMs` `:1014-1023`; `released_max_skip_ns` `:1035`.
- `src/renderer/generic.zig`: none.
- `src/apprt/win32/Surface.zig`: +35 through the key path. `keyModeSnapshot`
  call `:6462`, its body `:7722-7724`; plain `keyCallback` `:6586`, `:6631`,
  `:7457`, `:7656`; `lockPriority` `:6979`, `:7707`, `:7723`.
- `src/apprt/win32/App.zig`: `font_discovery.prewarm()` `:1045`;
  `announceCrashReopen()` call `:2670`, its body `:14193`,
  `crash_auto_send.begin` `:14198`; `hang_watchdog.start` `:2712`.
- `scripts/perf-baseline.ps1`: `-BusyPath` `:187`, `-BusyPersistence` `:189`
  (now an alias, `:542`); the pty counter regex is
  `scripts/lib/PerfCounters.ps1:30`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-11's mechanism holds. Cost column: quoted (a
task's or commit's own number), computed (from constants or a count in the
code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | fixed (dacab7bec, T3058), unchanged | `src/Surface.zig:2441`, `:4174`, `:6372` | The range's `Surface.zig` diff is T4251 only | n/a | closed |
| C02 | fixed (74539ebe0, T3059), unchanged | `scripts/lib/PerfCounters.ps1:30` (re-read) | The parser moved files and still reads the busy counters | n/a | closed |
| C03 | fixed (09c94632b, T3060), unchanged | `termio/Exec.zig:1621`, `:1629-1644` (start re-read) | File unchanged | quoted (T3060): batches 29.2k -> 647/s | closed |
| C04 | fixed (5059acb10, T3061), **contract changed by T3298** | `termio/stream_handler.zig:198-201` (re-read); `renderer/Thread.zig:969` (re-read) | The flag is now cleared when a frame is built, not per wakeup. The one-notify-per-frame gain holds; what it costs is PA-C35 | quoted (T3061): 31.5k/s -> 119 notifies/s | closed |
| C05 | fixed (09c94632b, T3062), unchanged | `src/pty.zig:422` | File unchanged | n/a | closed |
| C06 | fixed (fb7b961ec, T3011), unchanged | `font/WindowsFontIndex.zig:208-214`, `:384-437` | File unchanged | n/a | closed |
| C07 | fixed (fb7b961ec, T3011), unchanged | `src/Surface.zig:3788`; `font/SharedGridSet.zig:195` (re-read) | As C06 | n/a | closed |
| C08 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:6115-6145` | No diff near it | n/a | closed |
| C09 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:6115-6130` | No diff near it | n/a | closed |
| C10 | fixed (ccc103ce7, T3064), unchanged | `src/Surface.zig:6043-6052` | No diff near it | n/a | closed |
| C11 | fixed (incomplete), line moved | `src/Surface.zig:6485-6486` (re-read: `try self.queueRender();` under "All roads lead to requiring a re-render") | No diff near it | inferred: one renderer wake and one re-present per unchanged drag event | T3065 closed; remainder is **T4216** (todo, P3), not unowned as audit-11 said; its `:6355` is `:6486` |
| C12 | fixed (incomplete), line moved | `src/Surface.zig:2450` (re-read: plain `self.renderer_state.mutex.lock()` in `modsChanged`), `:4201` (re-read) | No diff near it | computed: 1 plain lock cycle per modifier press or release | T3066, T3099 closed; `:2450` was handed to **T4212** by audit-10 (its progress log), so it is owned |
| C13 | fixed (ff322a6524, T3067), unchanged | `font/shaper/harfbuzz.zig:292-327` | File unchanged | quoted (T3067) | closed |
| C14 | fixed (incomplete), unchanged | `font/shaper/run.zig:221` (re-read: `indexForCell` per cell); `font/SharedGrid.zig:238` (re-read: shared lock); `renderer/generic.zig:3952`, `:4221` | Files unchanged | quoted (T3067): about 400 us per cached 120x40 rebuild remains | T4211 todo P2 |
| C15 | **fixed, now complete (e7edde8cb2, T3228)** | `termio/Remote.zig:2710-2737`, `:2772-2777`, `:2808`, `:2836-2865` (all read) | The slice grows 1 -> 2 -> 4 KiB on output that posts little to the mailbox; one pop is still one parse slice and one handoff point. See the review | quoted (T3228, Debug, ring forced to back up): 1,775 B per lock cycle against the old 1,024 ceiling. computed: about 130 lock cycles per 512 KiB wake of plain text, was 512 | T3228 done |
| C16 | fixed (c7ff8eab01, T3069), line moved | `termio/stream_handler.zig:1343-1350` | Comment-only diff above it | n/a | closed |
| C17 | fixed (15c308d6c5, T3099), lines moved | `src/Surface.zig:2448-2472` (start re-read) | No diff near it | n/a | closed |
| C18 | fixed (incomplete), unchanged | `renderer/generic.zig:1877-1880` (re-read: any dirty frame calls `link_matches.invalidate()`) | Remainder is C31 | see C31 | T3100 closed; T4236 |
| C19 | fixed (f77bdb51a5, T3149), unchanged | `font/WindowsFontIndex.zig:190-240`; `apprt/win32/App.zig:1045` (re-read) | Font files unchanged | quoted (T3149) | closed |
| C20 | closed by decision (258f9f9123, T3141), unchanged | `renderer/generic.zig:1471`, `:1543`, `:2359-2365` | File unchanged | quoted (T3141): 1.0-1.9 ms extra on the first frame after a release, Debug | closed, not re-opened |
| C21 | still open | `termio/Exec.zig:1676` (re-read: one `processOutput` over `buf[0..filled]`); `termio/Remote.zig:2397` (re-read, still the only `yieldToPriorityWaiters` caller outside `State.zig`) | `Exec.zig` unchanged | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 todo P3 |
| C22 | **fixed (c7898d0324, T3302)** | `scripts/perf-baseline.ps1:187` (re-read: `$BusyPath = 'both'`), `:542`; `scripts/lib/PerfCounters.ps1:30` (re-read: the regex takes an optional `coalesce_waits_per_s`); `docs/design/perf-audit/README.md:16`, `:90-96` | Both halves of the id are gone: a default run measures the agent path into `busy_agent`, and the reader's coalescing counter is parsed | quoted (T3302, Debug, one run): `busy_agent` 1,916 slices/s, `busy` 605 coalesce waits/s | T3302 done |
| C23 | still open | `termio/Exec.zig:1629-1632` (re-read); `termio/read_coalesce.zig:38-49` | Files unchanged | computed: up to 1 ms on a burst's tail | T3303 todo P3 |
| C24 | **fixed (0c8c9ee8ec, T3298)**, with a new hazard | `renderer/Thread.zig:834-839`, `:864-869`, `:957-969` (all read) | A paced or hidden pane keeps the flag set until a frame is built, so output no longer wakes it per batch. What the fix left is PA-C35 | quoted (T3298): 669 wakeups/s before; 3/s paced and 0/s minimized after; 119/s on restore | T3298 done; file PA-C35 |
| C25 | still open, lines moved | `src/Surface.zig:1255-1271` (re-read: the `direct_argv` block and `agentExecArgv` at `:1268`) | T4251 changed the gate above it (`:1159-1164`), not this block | inferred: 10-30 ms once per such pane open | T3875 todo P3 |
| C26 | still open, lines moved | `apprt/win32/App.zig:2670`, `:14193-14198`; `crash_auto_send.zig:65-78` (re-read: `pendingAuto(a)` runs before the setting is consulted) | `crash_auto_send.zig` unchanged | inferred: 6-20 ms once per launch at about 200 files | T4136 todo P3 |
| C27 | still open, line moved | `apprt/win32/hang_watchdog.zig:37` (re-read: `poll_ms: u32 = 1_000`); `App.zig:2712` | `hang_watchdog.zig` unchanged | computed: +2 wakeups/s per app process | T4188 todo P3 (= PA-W31) |
| C28 | still open, lines moved | `apprt/win32/Surface.zig:6462`, `:6586`, `:7722-7724` (re-read by grep); `src/Surface.zig:4693-4694`, `:4309-4310` | The win32 diff in the range is outside the key path | computed: 3 priority lock cycles per encoded key press outside Win32 Input Mode, where 1 would do | T4212 todo P3 (= PA-W32 = PA-R37) |
| C29 | still open | `font/shaper/harfbuzz.zig:320-323` (re-read: `face.ft_mutex.lock()` around `harfbuzz.shape`) | File unchanged. Confidence low on the cost mattering | inferred: one shape call per wait | T4213 todo P3 |
| C31 | still open, line moved | `src/Surface.zig:2618` (re-read: `dirty.hyperlink_hover = true`); `terminal/render.zig:287-289` (re-read); `renderer/generic.zig:1877-1880` (re-read) | No diff at any of the three sites | inferred: one viewport string and every link regex per cell crossed on a link | T4236 todo P3 |
| C32 | still open | `font/SharedGrid.zig:108-116` (start re-read), `:119-123`, `:446-462` | File unchanged | inferred, as audit-10 | T4237 todo P3 |
| C33 | still open | `font/SharedGrid.zig:475-482` (start re-read) | File unchanged | inferred: bounded and small | T4237 todo P3 |
| C34 | still open | `font/SharedGridSet.zig:191-195` (re-read); `font/WindowsFontIndex.zig:403-432` | Files unchanged | quoted / computed as audit-11; the head start is still unmeasured | T4253 todo P3 (filed by audit-11) |

## Fixed this round

### PA-C15: complete with e7edde8cb2 (T3228)

- **Was** (8d6825ed75): `drainRing` popped a fixed 1 KiB per iteration, one
  renderer-mutex lock cycle each: 512 cycles for a 512 KiB wake.
- **Now:** every wake starts at 1 KiB. After each slice `nextDrainSlice`
  compares the IO mailbox's occupancy before and after it: if
  `after + 2 * added < capacity / 2` the next pop doubles, up to 4 KiB;
  otherwise it drops to 1 KiB at once. The cap equals `max_parse_slice`, so a
  pop is never cut into two parse slices and the hold per lock cycle is not
  longer than `feedSliced` already allowed.
- **Quoted from T3228 (Debug, test desktop, app suspended 3 s mid-flood so the
  ring backs up):** 4,065 KB/s at 2,345 slices/s = 1,775 B per lock cycle; no
  overflow or drop lines in the log.
- **Complete for what the id said.** The task's own note stands: a restore no
  longer replays a raw ring, and live streaming arrives about 430 B per wake,
  so the growth engages only on a backlog.

### PA-C22: fixed by c7898d0324 (T3302)

- A default `perf-baseline.ps1` run now measures the busy phase on both
  output paths; `-Compare` scores `busy_agent.perf.agent_feed.*` and re-keys a
  pre-T3302 `-BusyPersistence` document to `busy_agent`.
- The pty line's `coalesce_waits_per_s` (`termio/Exec.zig:1656`) is parsed.
- No Zig changed. Area C has nothing more to say about the script's internals
  (see Not covered).

### PA-C24: fixed by 0c8c9ee8ec (T3298)

- **Was:** `wakeupCallback` cleared the coalescing flag at its top, so a pane
  that then returned without a frame (hidden, or held for its pace timer) was
  notified again by the next output batch.
- **Now:** the flag is cleared only in `renderCallback`, after the hidden
  return and before `updateFrame` reads the terminal (`Thread.zig:957-969`).
- **Quoted from T3298 (`test\win32\hidden-wake.ps1`, about 670 output batches
  a second):** 669 wakeups/s before; 3/s paced, 0/s minimized, 119/s after
  restore.
- **The id's mechanism is gone.** The fix removed more than the redundant
  wakeups, though: see PA-C35.

## Review of the commits that touched the area

### e7edde8cb2 (T3228): the drain's growing slice

- **One pop is still one lock cycle and one handoff point.**
  `slice_bytes_max = max_parse_slice` (`:2718`), `feedSlices` runs
  `afterSlice` after every slice (`:2338-2344`), and the T3068 test now asserts
  against `slice_bytes_max`. A chunk split at the attach boundary
  (`:2852-2857`) is two feeds, as before.
- **The wake's bounds hold.** `drained < max_bytes_per_wake` (`:2777`) stops a
  wake at 512 KiB whatever the slice size; `max_chunks_per_wake` is still 512.
  `closing` and `underPressure` are checked before every pop, as before.
- **The guard looks backward, not forward (inferred, not filed).** The size of
  the next slice is decided by what the last one posted. A 4 KiB slice reached
  on plain text can meet a dense run of queries or `?2026h` and post four times
  what a 1 KiB slice would have. The queue was under half full when it started
  (`underPressure`), so this can fill the 64 slots in one slice. Since the
  mailbox got its consumer overflow list this is neither a wait nor a drop
  (`mailbox.zig:177-190`, re-read); each overflowed message costs one
  allocation and one `wakeup.notify` (`sendOverflow`, `:253-262`, the carried
  unowned note). The wake then ends at the next `underPressure`. T3228 says the
  backlog run logged no overflow and that it was not replayed against a real
  Claude Code ring.
- **New cost per slice (computed):** two more `queue.count()` calls, each a
  lock and unlock of the queue's mutex (`blocking_queue.zig:175-179`), on top
  of the one in `underPressure`: three uncontended queue-mutex cycles per
  slice. Small against a renderer-mutex cycle and a parse.
- **Stack:** the drain buffer is 4 KiB, was 1 KiB (`:2772`).
- **Not validated by the task:** keystroke latency during a backlog ("NOT RUN:
  no harness measures" it, in the task's own words). The argument that it is
  unchanged (same hold, same handoff) reads correctly.

### 0c8c9ee8ec (T3298): the coalescing flag is cleared when a frame is built

Read as the consumer of a flag the area's code sets
(`stream_handler.queueRender`, `:198-201`). Area R owns the file.

- **No frame is lost on the three paths the commit describes.**
  - Visible, not paced: `wakeupCallback` runs `renderCallback` directly
    (`:872`), which clears the flag before `updateFrame` (`:969-978`). Output
    parsed after the clear notifies again.
  - Paced: the flag stays set while the timer runs; the timer's
    `renderCallback` clears it. The next output batch then notifies and arms
    the next timer: one wakeup and one timer per paced frame.
  - Hidden: `.visible` is a mailbox message whose producer notifies directly
    (`src/Surface.zig:4882-4885`); the post-drain render clears the flag.
- **Only `stream_handler.queueRender` goes through the flag** (grep for
  `wake_coalesce.request`: one call). Every forced frame (`Surface.queueRender`
  at `src/Surface.zig:3829-3831`, resize, WM_PAINT, the presenter's
  `kickRenderer` and `wakeRenderer`) notifies the Async directly, so none of
  them can be swallowed by a flag that is set.
- **`hiddenWake` does not depend on output wakeups:** the presenter wakes the
  renderer itself when the drop is owed (`apprt/win32/Surface.zig:1991-1993`,
  `WindowPresenter.zig:752`).
- **A pace that lifts without a message** (low-power mode ending) leaves the
  pending timer and a set flag; the frame comes when the timer fires, at most
  one cap late. Before, the next batch drew at once. Bounded; not filed.
- **Left behind 1, filed as PA-C35:** the renderer mailbox of a hidden pane is
  no longer drained by output, and one producer posts to it without a wakeup.
- **Left behind 2 (already recorded in T3299):** the wait-error return
  (`:828-831`) now leaves the flag set with no frame coming. The task's
  progress log has the new fix shape (clear the flag in the error path).
- **Left behind 3, stale comments:** `wake_coalesce.zig:32-34` still says "a
  wakeup always clears the flag" and the doc on `consume` (`:61-62`) still
  says it is called "at the top of its wakeup callback". Both are false since
  this commit, and the first is the sentence a reader would rely on to rule
  out PA-C35.
- **Test coverage, read not run:** `hidden-wake.ps1` holds the pane minimized
  for a few seconds (`:174-187`), under the 32 s PA-C35 needs.

### c7898d0324 (T3302): the baseline's agent-path busy run

- Script and docs only. A default run's busy phase now runs twice. A document
  from before the change has no `busy_agent`, so its first compare against a
  new one reports `BUSY PATH` for that key (by design, per the task).

### 02582b50d9 (T4251), 3da3457b81 (T4305), d63b6771eb, f3bf167714 (T3171)

- `forwardsCommand` is four bools evaluated once per pane open; `apprt_shell`
  is one more field in a struct built once. No hot path.
- A config bool, a CLI flag name and a build-time path. Nothing to cost.

## New findings

One, in what T3298 left. The next free id after it is PA-C36.

### PA-C35 (P1): a hidden pane that keeps printing fills its renderer mailbox with cursor-blink resets nobody drains, and the next blocking push to that mailbox waits with no wakeup on its way

- **From:** 0c8c9ee8ec (T3298). Before it, every output batch to a hidden
  pane woke the renderer, and every wakeup drains the mailbox.
- **Where:**
  - `src/termio/Termio.zig:1222-1232` (the producer; file unchanged in the
    range): `_ = self.renderer_mailbox.push(.{ .reset_cursor_blink = {} }, .{ .instant = {} });`
    at most once per 500 ms of output (`:1224`), **with no notify**. It has
    always relied on the `queueRender` that follows the parse to get the
    message drained.
  - `src/termio/stream_handler.zig:198-201`: that `queueRender` is
    `wake_coalesce.request`, which notifies only when the flag was clear.
  - `src/renderer/Thread.zig:957-960`: `if (!t.flags.visible) { ...
    return .disarm; }` comes before `wake_coalesce.consume` at `:969`, so a
    hidden pane's flag is set by its first output batch and stays set.
  - `src/renderer/Thread.zig:42`: `pub const Mailbox = BlockingQueue(rendererpkg.Message, 64);`
    and `:848`: `drainMailbox` has one caller, `wakeupCallback`.
  - The blocking producers, each a push **before** its notify:
    `src/Surface.zig:4882-4885` (`occlusionCallback`: `.visible`, `.forever`,
    then `queueRender`), `:4895-4898` (`paceCallback`), `:4915-4917`
    (`focusCallback`), `:2768` (config change), `:3809` (font grid);
    `src/termio/Termio.zig:684-685`, `:709-710`, `:734-735` (`.resize`, on the
    IO thread); `apprt/win32/Surface.zig:7218`, `:7309`.
  - `src/datastruct/blocking_queue.zig:117-126`: a `.forever` push on a full
    queue waits on `cond_not_full`, which only a pop signals.
- **What happens:**
  1. A pane is hidden (minimized window, covered window, background tab) and
     its program keeps printing. The first batch sets the flag and wakes the
     renderer once; it returns hidden and the flag stays set.
  2. From then on output wakes nothing. Each 500 ms window that has output
     adds one `reset_cursor_blink` to the renderer mailbox.
  3. After 64 such windows (they need not be consecutive) the mailbox is full.
     Further resets are dropped by the `.instant` push, harmlessly.
  4. The next `.forever` producer blocks in `push` before it reaches its own
     `notify`. On a reveal that is the GUI thread, in `paceCallback` or
     `occlusionCallback`: `Window.applyOcclusion` calls `inUseChanged()` and
     then `setActiveTabVisible(true)` (`apprt/win32/Window.zig:5591-5595`).
     Nothing else is on its way to wake the renderer: output is coalesced
     away, the cursor timer is stopped for an unfocused pane (`:1236-1239`),
     and the idle, trim and draw timers do not drain the mailbox.
  5. The mailbox drains only if some direct notify reaches the renderer first:
     a WM_PAINT or WM_SIZE for the pane (`apprt/win32/App.zig:15462-15463`,
     `win32/Surface.zig:6272`, `:6305`), a key or `+send-keys` to the pane, the
     presenter's `kickRenderer`. If one does, the 64 stale resets are handled
     in one drain and nothing is visible.
- **Cost:**
  - computed: 2 messages/s against 64 slots = full after 32 s of output while
    hidden (cumulative).
  - inferred: when the first blocking push comes from the GUI thread with no
    direct notify ahead of it, the GUI thread waits forever - a frozen app,
    which the freeze watchdog would dump and restart. When it comes from the
    IO thread (`Termio.resize`), that pane's IO thread waits instead and its
    close joins it.
  - **not established by reading:** whether every reveal path delivers a
    direct notify to the pane's renderer before its first mailbox push. The
    visibility poll's reveal of a covered window (`applyOcclusion`) shows no
    such notify in the lines read; the restore-from-minimized path was not
    traced through its WM_SIZE / WM_PAINT order.
  - `../audit-11.md` records that T4240's display-asleep hide puts every
    window in the hidden state for hours each night. If that hide goes through
    the same `visible` flag (area W's code, not read here), every pane with
    output overnight is past step 3 when the display wakes.
- **Why P1 is suggested:** the mechanism is certain and the trigger is
  ordinary (a build or a Claude Code session in a window that is not on show
  for half a minute). The outcome ranges from nothing to a GUI hang depending
  on an ordering that was not established. If the repro below hangs, it is a
  P0.
- **First step:** reproduce on the box. Flood a pane, hide its window for more
  than 40 s (minimize it; separately, cover it fully and let the poll hide
  it), then reveal it. `hidden-wake.ps1` already has the harness; it needs the
  longer hold and an assertion that the GUI still answers.
- **Fix shape (any one closes it; the first is the smallest):**
  - `Termio.processOutputLocked`: when the `reset_cursor_blink` push returns a
    size at or over half the queue (the push returns the size after it), call
    `renderer_wakeup.notify()` directly. One wakeup per 16 s of hidden output.
  - Do not send the reset to a renderer whose cursor timer is not running:
    the message only matters then (`Thread.zig:591-600`). Needs a flag the IO
    thread can read.
  - Make the blocking producers notify before they wait, the way
    `termio.Mailbox.send` does (`termio/mailbox.zig:196`). Many call sites.
- **Risk of the fix:** low for the first shape; it only adds a wakeup.
- **Mac:** the code is shared; T4348 (the Mac check for T3298) should carry
  the same long-hide case.
- **Confidence:** high on steps 1-3 (every cited line read at HEAD; the only
  un-notified producer was confirmed by reading every push site;
  `rendererMessageWriter` at `stream_handler.zig:299-325` has no caller).
  Medium on step 4 being reached in practice, for the reason given.
- **Duplicate elsewhere:** area R audits `renderer/Thread.zig` and may report
  the same lines.

## Checked and found clean

- **`nextDrainSlice`**: saturating subtraction for the occupancy delta, growth
  capped by `@min`, reset to 1 KiB on any slice that could take the queue past
  half if doubled. The tests' boundary values (10 grows, 11 drops) match the
  inequality.
- **`drainRing`'s early exits** (`closing`, `underPressure`, an empty pop) are
  unchanged and still run before the pop.
- **`Mailbox.queued`** does not count the overflow list; `underPressure`
  already yields the wake when that is non-empty.
- **Forced frames bypass the coalescing flag** (see the T3298 review).
- **`forwardsCommand`** and the `FreshShellInputs` field: evaluated at pane
  open only.
- **`macos-pane-header`**, `+split --tab`: no runtime cost in the area.
- **Unchanged files:** audit-11's clean list stands.

## Not covered

- No measurement. PA-C35's reveal ordering, PA-C34's head start, PA-C31's
  per-cell cost and PA-C32's threshold are unmeasured.
- The unchanged part of the area was not hunted again for findings missed in
  earlier rounds.
- `src/renderer/` beyond `Thread.zig`'s wakeup, render, timer and mailbox
  code and `wake_coalesce.zig` is area R's.
- `src/apprt/win32/` was read only for the shifted lines C19, C26, C27 and C28
  cite and for the reveal path named in Method step 4. Its 44-line `App.zig`
  and 37-line `Surface.zig` diffs, T4240's display-sleep hide and the IPC
  changes for `+split --tab` are area W's and I's.
- `scripts/perf-baseline.ps1` (+1,219 / -172 in the range) was read only at
  the lines PA-C22 cites; the rest is measurement tooling, not product code.
- The Mac and GTK builds of the shared changes; FreeType, HarfBuzz and
  Oniguruma sources; `src/build/` and `src/cli/` beyond the diff.

## Task hygiene

- **T3298:** closed with a test that hides the pane for a few seconds. PA-C35
  needs more than 32 s hidden. The commit also left two comments in
  `renderer/wake_coalesce.zig` (`:32-34`, `:61-62`) that describe the old
  contract.
- **T3228:** closed with one validation criterion unticked and marked NOT RUN
  (keystroke latency under a backlog), and with "not replayed against a real
  Claude Code ring" in the second. Its title still counts "render posts" that
  T3061 removed.
- **T3299:** its title cites `renderer/Thread.zig:735-738`; the return is
  `:828-831`. Its progress log already has the post-T3298 fix shape. PA-C35's
  first fix shape does not cover it.
- **T4216 owns PA-C11's remainder** (filed by audit-9). Audit-11 listed that
  remainder as unowned; that was wrong. Its `src/Surface.zig:6355` is `:6486`.
- **T4212 owns PA-C12's remainder** (audit-10 wrote it into the task's
  progress log). Audit-11 listed it as unowned; that was wrong. The line is
  `src/Surface.zig:2450`.
- **Line numbers in open tasks (carried and new):** T3301's `Exec.zig:1681`
  is `:1676`; T3303's `:1635-1650` is `:1629-1644`; T4136's `App.zig` lines
  are `:2670` and `:14193-14198`; T4188's `App.zig:2653` is `:2712`; T4212's
  are `win32/Surface.zig:6462`, `:6586` and `src/Surface.zig:4693-4694`;
  T4236's `src/Surface.zig` hover line is `:2618`.
- **Carried, unowned:** `sendOverflow`'s per-message notify
  (`termio/mailbox.zig:261-262`, re-read). T3228's larger slice can reach it
  more easily (see the review).
- **T4348** (Mac check for T3298, todo) has no validation criteria yet; the
  long-hide case belongs in it.

## Summary

Counts over the 33 existing ids (C01-C29, C31-C34) plus this round's new one,
counted as `../audit-11.md` counts them ("fixed" includes the incomplete
ones); PA-C20 is counted apart as closed by decision.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| C: shared Zig core | 21 | 4 (C11, C12, C14, C18) | 11 | 1 (C20: closed by decision, carried) | 0 | 1 (C35) |

- **Fixed since audit-11:** 2. PA-C22 (c7898d0324, T3302) and PA-C24
  (0c8c9ee8ec, T3298). PA-C15 also moved from fixed-incomplete to complete
  (e7edde8cb2, T3228).
- **Fixed (all rounds):** 21. C01-C19, C22, C24, of which 17 complete and 4
  incomplete: C11 (the drag's `queueRender`, T4216), C12 (one plain lock per
  modifier change, T4212), C14 (per-cell `getIndex` and hashing, T4211), C18
  (the hover invalidates its own cache, PA-C31 / T4236).
- **Still open:** 11. C21 (T3301), C23 (T3303), C25 (T3875), C26 (T4136), C27
  (T4188), C28 (T4212), C29 (T4213), C31 (T4236), C32 and C33 (T4237), C34
  (T4253). No mechanism changed; five have moved lines.
- **Changed:** 1. C20, carried from audit-11 (closed by decision, T3141).
- **Wrong:** 0.
- **New:** 1. PA-C35 (P1 suggested): since T3298 a hidden pane's output no
  longer wakes its renderer, so the un-notified `reset_cursor_blink` messages
  fill the 64-slot renderer mailbox after 32 s of hidden output, and the next
  blocking push (the GUI thread's `.pace` or `.visible` on reveal) waits with
  no wakeup coming unless a direct notify got there first.
- **Regressions from fixes:** one, PA-C35, from T3298. T3228 and T3302 have
  none.
- **Open P0:** none confirmed. **Open P1:** PA-C35 (suggested; P0 if the
  repro hangs). The highest other open item is P2: C14's remainder (T4211).

Tracker corrections this implies: file PA-C35 (first step: the long-hide
repro); record T4216 and T4212 as the owners of the C11 and C12 remainders.

The next free id is PA-C36.
