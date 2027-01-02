# Audit-14, area C: shared Zig core

- **Area:** C, shared Zig core paths that are hot on Windows: `src/Surface.zig`,
  `src/surface_*.zig`, `src/termio/`, `src/terminal/`, `src/input/`, `src/os/`,
  `src/App.zig`, the renderer thread's mailbox and wakeup code, link hover and
  link matching (`src/renderer/link.zig`, the link block of
  `src/renderer/generic.zig`), plus the lines of `src/renderer/` and
  `src/apprt/win32/` that the area's ids cite.
- **Date:** 2027-01-01
- **Audit: audit-14, a re-audit of `../audit-13/C-findings.md`**
  (PA-C01..PA-C36; PA-C30 was never used)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd).
- **Input:** `../audit-13/C-findings.md`, `../audit-13.md`, the task files
  under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-13; every cost is quoted from a commit or task,
computed from the code, or estimated, and says which.

## Method

1. `git log --oneline 4f4797eecd..HEAD` (387 commits) limited to `src/` with
   `src/apprt/win32` and `src/remote/agent` excluded, and the `--stat` of the
   same range: 25 files, +4542 / -3286 (most of it `src/remote/connection.zig`
   test code moving to new files, which is not this area).
2. **Twelve commits touch the area's paths.** Three change hot code:
   - 31d7ea19fe (T4677, T4685): plain hover and plain click on terminal links
     on Windows. `src/input/Link.zig`, `src/Surface.zig`,
     `src/surface_mouse.zig`, `src/renderer/generic.zig`,
     `src/config/Config.zig`, `src/apprt/win32/terminal_link*.zig`.
   - b85ed15637 (T4687): the hover is checked against the live cells before a
     click. `src/Surface.zig`, `src/surface_mouse.zig`.
   - 37bb3ae5cc (T4680): `src/renderer/gl_trace.zig` (new), marks on every
     frame stage in `src/renderer/OpenGL.zig`.

   The rest: 31ed101c18 and 9f6f23b922 (T4511: `comp_stale_drop.zig` deleted),
   3ac2b5089a (T4675: `comp_hold.zig` new, `comp_overlay.zig`), 22700d46dd
   (T4676: `gl_robust.zig` recovery guard), a3b58027bf (T4664: a Debug-only
   delay in `comp_tree.zig`), 7d2c8e94e8 / 9bc4487641 / 799e768af4 / 9893eee3e0
   / 06bb8292d5 (split direction keybinds, `split_tree.zig`, `curveAt` made
   public).
3. Read in full: the range's diff for `src/Surface.zig` (749 lines),
   `src/input/Link.zig`, `src/renderer/generic.zig`, `src/renderer/OpenGL.zig`,
   `src/renderer/comp_overlay.zig`, `src/renderer/comp_tree.zig`,
   `src/config/Config.zig`; all of `src/surface_mouse.zig` (657 lines) and
   `src/renderer/comp_hold.zig`; `src/renderer/gl_trace.zig:1-300`; the added
   lines of `src/renderer/gl_robust.zig`; `src/apprt/win32/terminal_link.zig`
   (179 lines). Then at HEAD: `src/Surface.zig:2447-2651`, `:4160-4219`,
   `:6128-6192`, `:6303-6537`; `src/renderer/generic.zig:1840-2019`;
   `src/renderer/link.zig:50-264`; `src/apprt/win32/Surface.zig:2103-2131`,
   `:4283-4345`; `src/apprt/win32/app_actions.zig:415-436`.
4. **No diff in the range** for `src/terminal/`, `src/termio/`, `src/os/`,
   `src/App.zig`, `src/font/`, `src/crash/`, `src/pty.zig`,
   `src/datastruct/blocking_queue.zig`, `src/renderer/Thread.zig`,
   `src/renderer/wake_coalesce.zig`, `src/renderer/link.zig`,
   `src/apprt/win32/hang_watchdog.zig`, `crash_auto_send.zig`. Cites in those
   files rest on that, with one line re-read for each open id.
5. Every PA-C task file's `status:` and `commits:` read. **None closed since
   audit-13.** T4529 (PA-C36) is still `todo` although its code is gone.
6. New findings from code changed in the range. The open-task directory was
   searched for `hover_run`, `HoverRun`, `plain_hover`, `plain hover`,
   `canHighlight` and `link_matches` before anything was called new.

## What moved since audit-13

| File | Change | Task / commit |
|---|---|---|
| `src/input/Link.zig` (+33) | `plain_hover` (`:35`): true for the win32 exe. `default_highlight` (`:39-42`): `.hover` there, `.hover_mods = ctrlOrSuper` elsewhere. `allowsClick` (`:66-71`). | T4677 (31d7ea19fe) |
| `src/config/Config.zig` | The built-in URL link uses `Link.default_highlight` (`:4197`), so on Windows it lights on a bare hover. | T4677 |
| `src/Surface.zig` (+233 / -254) | `linkHoverEnabled` is always true on Windows (`:2504-2507`), also in a mouse-reporting TUI. `mouseRefreshLinks` keeps the hovered target in `mouse.hover_target` (`:2596-2602`). `linkAtPin` takes a `hover` flag and records the line in `mouse.hover_run` (`:6134-6192`). `linkTargetAt` / `linkMenuTargetAt` / `linkSnapshot` / `syncLinkHover` (`:6063-6098`). A left press and release each match the line afresh (`:5482-5496`, `:5567-5586`). `cursorPosCallback` consults `hover_run` (`:6410-6451`). `LinkHoverState`, `linkHoverRefresh`, `samePin` and the line selection moved out. | T4677, T4687 |
| `src/surface_mouse.zig` (+321) | `linkLine` (`:131-139`), `samePin` (`:142`), `linkHoverRefresh` (`:172-181`), `HoverRun` (`:248-344`: `remember`, `covers`, `unchanged`), `LinkPress` (`:407-420`), `uriChanged` (`:424-427`). | T4677, T4687 |
| `src/renderer/generic.zig` (+15) | OSC 8 hover and the regex gate use `default_highlight` (`:1925`, `:1946-1949`, `:1982-2004`); with an OSC 8 hit the regex pass runs with no mouse point. | T4677 |
| `src/renderer/gl_trace.zig` (new, 428), `OpenGL.zig` | A process-wide ring of 4096 marks; `traceStage` adds marks at six named stages, `drawFrameEnd` one more (`OpenGL.zig:654-656`, `:885`). Always on, release too. | T4680 (37bb3ae5cc) |
| `src/renderer/comp_stale_drop.zig` (deleted), `OpenGL.zig` | The stale-frame drop and its wait loop are gone; no `resize_wake`, `comp_stale_drop` or `RESIZE_STALE_DROP` is left under `src/`. | T4511 (31ed101c18) |
| `src/renderer/comp_hold.zig` (new, 107), `comp_overlay.zig` | Every overlay commit asks `holds.deferred` first: one atomic load when nothing is held. | T4675 (3ac2b5089a) |
| `src/renderer/gl_robust.zig` (+167) | A process-wide `RecoveryGuard`; `recovering()` is one mutex and one `Instant.now()`, called from context creation, `rebuildContext` and the two target-release predicates. | T4676 (22700d46dd) |
| **No change** | See Method 4. | |

Line shifts in cited files (all re-read or found by grep at HEAD):

- `src/Surface.zig`: `modsChanged` `:2449`, its compare `:2454`, its plain
  lock `:2463`; `linkHighlightFlips` `:2493-2500`; the hover dirty flag
  `:2614` (and a second one `:2637`); `queueRender` `:3828`; `setFontSize`
  `:3787`, the grid ref `:3794`, the `.font_grid` push `:3808-3815`;
  `lockPriority` `:4155`, `:4308`, `:4692`; the key path's mods compare
  `:4173`, its plain lock `:4200`; `occlusionCallback` `:4876`, its push
  `:4883`; `paceCallback` `:4892`, `:4898`; `focusCallback`'s push
  `:4917-4919`; `direct_argv` `:1264-1281` (`agentExecArgv` `:1277`);
  `cursorPosCallback` `:6316`, its mods compare `:6366`, its plain lock
  `:6379`; the drag's `queueRender` `:6493`.
- `src/apprt/win32/Surface.zig`: `keyModeSnapshot` call `:6579`, body
  `:7839-7841`; plain `keyCallback` `:6703`, `:6748`, `:7574`, `:7773`;
  `lockPriority` `:7096`, `:7824`, `:7840`; `.min_contrast` push `:7336`;
  `.pane_backdrop` push `:7426`.
- `src/apprt/win32/`: `font_discovery.prewarm()` `App.zig:1531`;
  `announceCrashReopen()` call `app_run.zig:317`, body
  `app_update_apply.zig:1046`, `crash_auto_send.begin` `:1051`;
  `hang_watchdog.start` `app_run.zig:354`.
- No shift: `termio/Exec.zig`, `termio/Remote.zig`, `stream_handler.zig`,
  `mailbox.zig`, `renderer/Thread.zig`, `renderer/wake_coalesce.zig`,
  `font/`. `renderer/generic.zig`: `link_matches.invalidate()` is still
  `:1879`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range. Cost column: quoted, computed or estimated.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | fixed (dacab7bec, T3058), lines moved | `src/Surface.zig:2454`, `:4173`, `:6366` (re-read) | The `bindingEqual` compares are intact | n/a | closed |
| C02 | fixed (74539ebe0, T3059) | `scripts/lib/PerfCounters.ps1:30` | Not re-read; no area change | n/a | closed |
| C03 | fixed (09c94632b, T3060), unchanged | `termio/Exec.zig:1621-1644` (start re-read) | File unchanged | quoted (T3060) | closed |
| C04 | fixed (5059acb10, T3061), unchanged | `termio/stream_handler.zig:198-201`; `renderer/Thread.zig:969` | Files unchanged | quoted (T3061) | closed |
| C05 | fixed (09c94632b, T3062), unchanged | `src/pty.zig:422` | File unchanged | n/a | closed |
| C06 | fixed (fb7b961ec, T3011), unchanged | `font/WindowsFontIndex.zig:208-214`, `:384-437` | File unchanged | n/a | closed |
| C07 | fixed (fb7b961ec, T3011), line moved | `src/Surface.zig:3794`; `font/SharedGridSet.zig:195` | No diff near it | n/a | closed |
| C08 | fixed (ccc103ce7, T3064), moved to another file | `src/surface_mouse.zig:131-139` (`linkLine`, `max_rows = hard_wrap.max_extend`, re-read); called at `src/Surface.zig:6152` | The bound on the line read holds, and `HoverRun.unchanged` uses the same function | n/a | closed |
| C09 | **changed: the fix no longer applies on Windows** (31d7ea19fe) | `src/Surface.zig:6144-6149` (the modifier early-out, re-read); `src/input/Link.zig:78-83` (`allowsMods`: `.hover => true`); `src/config/Config.zig:4197` | The early-out still exists, but the Windows default link is now `.hover`, which every modifier state allows. The line read and regex run again on a bare mouse move. See PA-C37 | see PA-C37 | T3064 stays closed; PA-C37 is the new work |
| C10 | fixed (ccc103ce7, T3064), moved to another file | `src/surface_mouse.zig:172-181` (`linkHoverRefresh`, re-read); `src/Surface.zig:6417-6450` | A move inside the hovered cell still does not re-match. It now also compares the line's live cells (`:6433-6438`): see PA-C39 | see PA-C39 | closed |
| C11 | fixed (incomplete), line moved | `src/Surface.zig:6492-6493` (re-read: `try self.queueRender();`) | No diff near it | estimated: one renderer wake per unchanged drag event | T4216 todo P3; its line is `:6493` |
| C12 | fixed (incomplete), lines moved | `src/Surface.zig:2463` (re-read: plain lock in `modsChanged`), `:4200` (re-read) | On Windows `:4200` is now reached less: with the `.hover` default no modifier flips a link (`:4186-4191`) | computed: 1 plain lock cycle per modifier press or release | `:2463` is owned by T4212 |
| C13 | fixed (ff322a6524, T3067), unchanged | `font/shaper/harfbuzz.zig:292-327` | File unchanged | quoted (T3067) | closed |
| C14 | fixed (incomplete), unchanged | `font/shaper/run.zig:221`; `font/SharedGrid.zig:238` | Files unchanged | quoted (T3067): about 400 us per cached 120x40 rebuild | T4211 todo P2 |
| C15 | fixed (e7edde8cb2, T3228), unchanged | `termio/Remote.zig:2735-2762` (`slice_bytes` `:2735`, `max_bytes_per_wake` `:2748`, re-read) | File unchanged | quoted (T3228) | closed |
| C16 | fixed (c7ff8eab01, T3069), unchanged | `termio/stream_handler.zig:1343-1350` | File unchanged | n/a | closed |
| C17 | fixed (15c308d6c5, T3099), lines moved | `src/Surface.zig:2462-2486`, `:2493-2500` (re-read) | `linkHighlightFlips` now asks `default_highlight.allowsMods`; on Windows Ctrl no longer forces a full rebuild | n/a | closed |
| C18 | fixed (incomplete), unchanged | `renderer/generic.zig:1877-1880` (re-read) | The cache holds per text change. Its precondition ("while Ctrl is held") is gone on Windows: PA-C31, PA-C38 | see PA-C38 | T3100 closed; T4236 |
| C19 | fixed (f77bdb51a5, T3149), line moved | `apprt/win32/App.zig:1531` (re-read) | Font files unchanged | quoted (T3149) | closed |
| C20 | closed by decision (258f9f9123, T3141) | `renderer/generic.zig:1471`, `:1543` | Not re-read; the diff in the file is the link block only | quoted (T3141) | closed, not re-opened |
| C21 | still open | `termio/Exec.zig:1676` (re-read); `termio/Remote.zig:2422` (re-read: still the only caller outside `State.zig`) | Files unchanged | computed (audit-12): 3.9-4.6 ms hold for a 64 KiB parse | T3301 todo P3 |
| C22 | fixed (c7898d0324, T3302) | `scripts/perf-baseline.ps1` | Not re-read | n/a | closed |
| C23 | still open | `termio/Exec.zig:1629-1632` (re-read) | File unchanged | computed: up to 1 ms on a burst's tail | T3303 todo P3 |
| C24 | fixed (0c8c9ee8ec, T3298), unchanged | `renderer/Thread.zig:834-839`, `:957-969` | File unchanged | quoted (T3298) | closed |
| C25 | still open, lines moved | `src/Surface.zig:1264-1281` (re-read: `agentExecArgv` at `:1277`) | No diff near it | estimated: 10-30 ms once per such pane open | T3875 todo P3 |
| C26 | still open, lines moved | `apprt/win32/app_run.zig:317`, `app_update_apply.zig:1046-1051`; `crash_auto_send.zig:65-73` (re-read: `pendingAuto(a)` at `:73` before the setting is used) | `crash_auto_send.zig` unchanged | estimated: 6-20 ms once per launch at about 200 files | T4136 todo P3 |
| C27 | still open, line moved | `apprt/win32/hang_watchdog.zig:37`, `:98` (re-read); `app_run.zig:354` | `hang_watchdog.zig` unchanged | computed: +2 wakeups/s per app process | T4188 todo P3 |
| C28 | still open, lines moved | `apprt/win32/Surface.zig:6579`, `:6703`, `:7839-7841`; `src/Surface.zig:4692-4693`, `:4308-4309` (re-read) | No change to the key path's locking | computed: 3 priority lock cycles per encoded key press outside Win32 Input Mode | T4212 todo P3 |
| C29 | still open | `font/shaper/harfbuzz.zig:321` | File unchanged. Confidence low on the cost mattering | estimated | T4213 todo P3 |
| C31 | **changed: wider trigger, partly narrowed** | `src/Surface.zig:2612-2629` (re-read: `dirty.hyperlink_hover = true` at `:2614`, `queueRender` at `:2629`); `renderer/generic.zig:1877-1880`, `:1982-1998` | On Windows it no longer needs Ctrl: every cell crossed along a link re-collects the viewport's matches. `HoverRun.covers` (`src/Surface.zig:6425-6432`) skips it only inside one match on a soft-wrapped multi-row line | computed: per cell crossed on a link, one viewport string, one coordinate per byte, every link regex, two apprt actions (`:2615-2627`) and one frame | T4236 todo P3: title says "Ctrl-hovering"; see hygiene |
| C32 | still open | `font/SharedGrid.zig:108-116`, `:446-462` | File unchanged | estimated | T4237 todo P3 |
| C33 | still open | `font/SharedGrid.zig:475-482` | File unchanged | estimated | T4237 todo P3 |
| C34 | still open | `font/SharedGridSet.zig:191-195` | Files unchanged | as audit-11 | T4253 todo P3 |
| C35 | fixed (e48b45e551, T4349), lines moved | `renderer/wake_coalesce.zig:86-103`; `termio/Termio.zig:685`, `:710`, `:735`; `src/Surface.zig:4883`, `:4898` (re-read) | No new producer of the renderer mailbox in the range (grep for `mailbox.push` in the changed files: none added) | as audit-13 | closed |
| C36 | **fixed by removal** (31ed101c18, T4511) | `src/renderer/OpenGL.zig:1750-1787` (`compBegin`, re-read: goes straight to `p.begin`); `comp_stale_drop.zig` is deleted | The loop, `awaitToken`, the knob and `resize_wake` are gone from `src/` (grep, then the diff read). `Presenter.begin`'s own 100 ms wait is the only wait again | n/a | **T4529 is still `todo`, `commits: []`: close it as obsolete** |

## Notes

- **C36 / T4529.** The finding was against a knob-gated loop. The commit that
  recorded the knob as falsified deleted the loop, the file and the pane's
  resize event. Nothing of PA-C36 is left to fix. The task card does not say
  so.
- **C09 and C31 are one change seen from two threads.** T4677 made the
  built-in link light on a bare hover on Windows. T3064's saving (no line
  read without the modifier) and T3100's premise (the regexes only matter
  while Ctrl is held) both rested on the modifier. T4677 put back a cache for
  the worst case the acceptance test measures, a long soft-wrapped line; the
  common cases are PA-C37 and PA-C38.

## Fix-commit review

### 31d7ea19fe (T4677) and b85ed15637 (T4687): plain hover on Windows

**What one mouse move does now** (GUI thread, `cursorPosCallback`,
`src/Surface.zig:6316`), with the default link set on Windows:

1. Takes the renderer mutex with a plain `lock()` (`:6379`).
2. `linkHoverEnabled` is true whatever the terminal's mouse mode
   (`:2504-2507`).
3. If the cell under the pointer is an OSC 8 cell, looks its URI up
   (`:6414-6416`); no allocation.
4. `linkHoverRefresh` (`surface_mouse.zig:172-181`): same cell and same pin
   gives `.keep` or `.none`; anything else `.refresh`.
5. A `.refresh` on the same row is cancelled when `hover_run.covers` holds
   (`:6425-6432`): the recorded line is a soft-wrapped line of two or more
   rows, with no wide cell on the pointer's row, no grapheme or hyperlink
   row, the pointer is inside the recorded span, and the line's cells are
   byte-equal to the recording (`surface_mouse.zig:278-287`, `:308-333`).
6. A `.keep` on a regex link re-compares the line's cells
   (`:6433-6438`, T4687).
7. Otherwise `mouseRefreshLinks` (`:2549`) runs `linkAtPin` (`:6134`): select
   the line (up to 65 rows), format it with a pin per byte, free the string,
   run the regex, copy the line's cells into `hover_run`.

**What was measured, and on what** (quoted, T4677's log, Debug build,
`test/win32/link-hover-cost.ps1`, a 1 MB unbroken line, a sent
`WM_MOUSEMOVE` round trip, median): 3.130 ms a move before `HoverRun`
existed, against a bound of 2.112 ms; 0.076 ms and then 0.055 ms with it.
The test moves along a soft-wrapped line, which is the one shape `covers`
can reuse.

**The click path.** A left press matches afresh under the mutex
(`linkTargetAt`, `:5487`), and may re-run the hover match once more
(`syncLinkHover`, `:5492`, `:6085-6098`). The release matches afresh again
(`:5581`). `openTerminalLink` runs after `linkSnapshot` has released the
mutex (`:6071-6079`), so the shell call is not made under the terminal lock.
Two or three line matches per click; per click, not per move.

**The modifier-key path is cheaper on Windows than it was.**
`keyCallback`'s refresh (`:4173-4209`) is skipped unless
`linkHighlightFlips`, and with the `.hover` default nothing flips
(`:2493-2500`), so Ctrl no longer re-matches or forces a full rebuild.

### 37bb3ae5cc (T4680): the GPU flight recorder

- `traceStage` now also calls `gl_trace.stage` (`OpenGL.zig:654-656`), which
  is comptime-selected: six stage names add marks (`gl_trace.zig:229-244`),
  the others compile to nothing. With `drawFrameEnd`'s `end(.present)`
  (`OpenGL.zig:885`) that is 8 marks per presented frame on the composition
  path (computed).
- One mark is `std.time.microTimestamp()`, one `fetchAdd` on a counter every
  renderer thread shares, and three atomic stores (`gl_trace.zig:76-87`,
  `:220-226`). No lock, no allocation, no log line.
- The counter and the ring are shared by all panes' renderer threads, so the
  counter's cache line moves between cores 8 times per frame per drawing
  pane. computed: 480 marks/s for one pane at 60 frames/s. Not a finding at
  that rate; area R owns the file.
- `sim.stall` (`OpenGL.zig:975-986`) returns at a comptime check outside
  Debug.

### 3ac2b5089a (T4675), 22700d46dd (T4676), a3b58027bf (T4664)

- `comp_hold.holds.deferred` (`comp_hold.zig:44-53`): one atomic load per
  overlay commit when no window holds; a 16-entry scan under a mutex during
  a workspace switch.
- `gl_robust.recovering()`: a mutex and a clock read. Its callers are
  context creation, `rebuildContext`, and `releaseHiddenTargetsNow` /
  `releaseIdleTargetsNow` (`OpenGL.zig:1893-1920`), which `generic.zig:1545-1550`
  asks when it considers a release, not per drawn frame. Not traced further
  (area R).
- `comp_tree.Slot.publish`'s 250 ms sleep (`comp_tree.zig:54-61`) is behind
  `builtin.mode == .Debug` and an environment variable.

## New findings

Three, all from T4677 / T4687. The next free id after them is PA-C40.

### PA-C37 (P2): on Windows every cell the mouse crosses reads and regex-matches the line under it again, with no modifier held

- **Regression:** yes, from 31d7ea19fe (T4677). It removes what T3064 bought
  for PA-C09 on Windows.
- **Where:** `src/Surface.zig:6134-6192` (`linkAtPin`), reached from
  `cursorPosCallback` `:6410-6440` through `mouseRefreshLinks` `:2596`.
  The gate at `:6144-6149`:
  ```zig
  if (mouse_mods) |mods| {
      for (self.config.links) |link| {
          if (link.highlight.allowsMods(mods)) break;
      } else return null;
  }
  ```
  never returns for the Windows default link, because
  `src/input/Link.zig:78-83` answers `true` for `.hover` and
  `src/config/Config.zig:4197` now gives the built-in link
  `Link.default_highlight` (`.hover` when `plain_hover`).
- **Mechanism:** each move to a new cell that `HoverRun.covers` does not
  excuse runs, on the GUI thread and under the renderer mutex:
  `selectLine` with hard-wrap joining (up to 32 rows each side,
  `surface_mouse.zig:131-139`), `selectionString` of that line with a pin per
  byte and an allocate-and-free of the string (`:6157-6162`), the regex over
  it (`:6169-6188`), and a copy of the line's cells into `hover_run`
  (`surface_mouse.zig:283-296`).
- **What `covers` does not excuse** (`surface_mouse.zig:278-287`, `:308-311`,
  and the unit test at `:371-392`, "One short row: never reused across
  columns"):
  - any line that fits on one row, which is most shell output;
  - any move to another row (`src/Surface.zig:6426`);
  - a line a TUI hard-wrapped (a row without the soft-wrap flag inside the
    line clears `span`), which is what `linkLine` joins for Claude Code and
    similar output;
  - a row with a wide character, a grapheme row, or an OSC 8 row;
  - a move that crosses a match's edge, or from a miss to a hit;
  - any configuration with more than one link rule, for misses (`cache`,
    `:6147-6148`).
- **Also new:** the same work now runs in a mouse-reporting TUI
  (`linkHoverEnabled`, `:2504-2507`), where link hover used to be off, in
  addition to the mouse report.
- **Cost:**
  - computed: per cell crossed, one line selection, one string of the line's
    bytes, one pin per byte, one regex search, one cell copy of
    `rows x cols x 8` bytes. For a one-row line of 120 columns that is about
    120 bytes of text and 960 bytes of cells; for a 65-row joined block,
    about 7.8 KB of text and 62 KB of cells.
  - quoted (T4677 log, Debug build, 1 MB line so the 65-row cap applies,
    before the reuse was added): 3.130 ms median per sent move. That is the
    un-reused cost at the cap; it is what a hard-wrapped 65-row block still
    pays per cell. The one-row cost was not measured.
  - not established: the release-build cost, and how often a real pointer
    crosses cells (the message rate bounds it).
  - The renderer mutex is held for all of it, so the IO thread's parse and
    the renderer's frame update wait behind each one.
- **Fix shape:** let the recorded line answer for a one-row line too (the
  cells are already compared byte for byte, so the `!sameRow(start, end)`
  condition is the only thing in the way for plain rows), and key the
  negative answer on the line's cells rather than on the row, so a move to a
  new cell of an unchanged line with no match costs one compare. Keep hard
  wraps, graphemes and OSC 8 rows on the slow path, as T4677 decided.
- **Risk:** the reuse decides what a click may open only through the hover
  bubble; a press still matches afresh (`:5487`), so a wrong reuse shows a
  stale underline, not a wrong destination.
- **Mac / Linux:** not affected today (`plain_hover` is false). T4683 and
  T4684 port the plain hover and will bring this with them.
- **Confidence:** high on the mechanism (the unit test asserts it);
  medium on the cost mattering outside large hard-wrapped blocks.
- **Test gap:** `test/win32/link-hover-cost.ps1` measures only the
  soft-wrapped 1 MB line. Its header (`:10-11`) still says the default link
  is Ctrl-hover and "can never match".

### PA-C38 (P2): a pointer resting on a link makes every dirty frame re-collect the whole viewport's link matches, with no modifier held

- **Regression:** yes, from 31d7ea19fe (T4677), by widening when T3100's
  cache is consulted. The renderer code itself changed by four lines.
- **Where:** `src/renderer/generic.zig:1877-1880` (every frame with a dirty
  terminal state invalidates `link_matches`), `:1941-1956` (the hard-wrap
  seams of every viewport row, built under the terminal lock when the cache
  is invalid), `:1982-1998` (`collect`); `src/renderer/link.zig:63-75`
  (`canHighlight`: `.hover => if (mouse_viewport != null) return true`) and
  `:117-176` (`collect`: the viewport as a string, one coordinate per byte,
  every regex over it).
- **Mechanism:** `renderer_state.mouse.point` is set while the pointer is
  over a link (`src/Surface.zig:2612`, `:6446`) and is only cleared by the
  next mouse event (`:6394`, `:6337`). With the `.hover` default that alone
  makes `canHighlight` true. So while the pointer rests on a URL or path in
  a pane that is printing, each frame pays the seams walk under the lock and
  a full `collect` outside it. Before T4677 this needed Ctrl held.
- **The point outlives the link.** Output that scrolls the link away from
  under a still pointer sends no mouse event, so `mouse.point` stays set and
  the per-frame collect goes on until the pointer moves.
- **Trigger:** Windows, default links, the pointer left over any URL or file
  path in a pane with continuous output or a redrawing TUI (a spinner is
  enough to dirty a frame).
- **Cost:**
  - computed: per dirty frame, `cols x rows` bytes of text, one
    coordinate per byte, one regex pass over the viewport, plus
    `hard_wrap.seams` over every viewport row under the terminal lock.
    For 120x40 that is about 4.8 KB of text per frame.
  - not measured. T2971's attempt to see the same string build in
    `perf-baseline.ps1 -Phase busy` was inconclusive (quoted: T2971, run to
    run noise of 2x on one binary).
- **Fix shape:** two independent parts. (a) When output moves the text under
  a resting pointer, drop `mouse.point` (the GUI side already detects a
  changed line in `HoverRun.unchanged`; the renderer can compare the pin it
  was given). (b) Collect for the hovered line only when the one rule is a
  `.hover` rule: the renderer needs the match under the pointer, not every
  match in the viewport.
- **Risk:** (b) changes which cells the regex sees; a link broken across a
  TUI hard wrap needs the seam rows included, as `linkLine` does.
- **Mac / Linux:** not affected until T4683 / T4684.
- **Confidence:** high on the mechanism; the cost per frame is the same
  work PA-R05 and PA-C18 were filed for.
- **Related:** PA-C31 (T4236) is the per-cell-crossed form of the same
  collect. Fix (b) closes both.

### PA-C39 (P3): a pointer moving inside a link's cell re-selects and compares the whole line on every mouse message, and each pane keeps the hover buffer

- **Regression:** a small one, from b85ed15637 (T4687). Before it a move
  inside the hovered cell did no work at all (PA-C10's fix).
- **Where:** `src/Surface.zig:6433-6438` and
  `src/surface_mouse.zig:314-333` (`HoverRun.unchanged`): `linkLine` walks
  the line again (up to 65 rows), then `take` compares every row's cells.
  Also `covers` at `src/Surface.zig:6428`, which calls `unchanged` on each
  same-row cell change.
- **Cost:** computed: one line selection and a compare of
  `rows x cols x 8` bytes per mouse message while over a regex link, under
  the renderer mutex; no allocation. At the 65-row cap, about 62 KB
  compared per message.
- **Memory:** `hover_run.cells` is cleared with its capacity kept
  (`surface_mouse.zig:282`) and freed only at surface deinit
  (`src/Surface.zig:1549`): up to 512 KiB a pane (`max_bytes`, `:262`),
  sized by the largest line ever hovered. computed.
- **Fix shape:** compare only when something could have changed: the
  terminal already has a per-row dirty flag the GUI cannot trust (the
  renderer consumes it), so a cheap generation counter bumped by the parser
  would let `unchanged` return at once on a quiet pane. Shrink the buffer
  when a hover ends.
- **Priority:** P3. It buys the correctness T4687 asked for; the cost is
  bounded and small next to PA-C37.

## Checked and found clean

- **The modifier path on Windows** (`src/Surface.zig:4173-4209`): no
  re-match on Shift, Ctrl or Alt with the default link.
- **The press and release matches** are per click and release the mutex
  before `openTerminalLink`.
- **`uriChanged`** (`surface_mouse.zig:424-427`): one string compare per
  move over an OSC 8 cell, no allocation.
- **Mouse leave** (`src/Surface.zig:6329-6359`): one lock, two assignments;
  on Windows it now returns before the rest of the callback when no drag is
  held, which is less work than before.
- **`focusCallback`'s new lines** (`:4923-4932`): no lock, no allocation
  unless a link press was held.
- **`gl_trace`**: no lock, allocation or log on the frame path; see the
  review for the shared counter.
- **`comp_hold.deferred`**: one atomic load when nothing is held.
- **No new producer of the renderer mailbox**, so audit-13's PA-C35 argument
  stands: the new code pushes to the IO mailbox only
  (`cancelLinkPress`, `src/Surface.zig:5434-5443`, `queueIo`).
- **Unchanged files:** audit-13's clean list stands.

## Not covered

- No measurement. PA-C37's one-row cost, PA-C38's per-frame cost and every
  release-build figure are unmeasured.
- `src/terminal/`, `src/termio/`, `src/os/`, `src/App.zig`, `src/font/` have
  no diff in the range and were not hunted again for findings missed in
  earlier rounds. audit-13 listed the same gap; it is still open.
- `src/renderer/` beyond the link block of `generic.zig`, `link.zig`,
  `gl_trace.zig`'s mark path, `comp_hold.zig`, and the `OpenGL.zig` and
  `gl_robust.zig` diffs is area R's. `gl_trace.report` and the recovery
  guard's effect on rebuild timing were not reviewed. Whether
  `releaseIdleTargetsNow` is reached per frame was not traced past
  `generic.zig:1545-1550`.
- `src/apprt/win32/terminal_link.zig` was read for what runs under the
  terminal lock (nothing). `launch.tryOpenUrl`, `process_cwd.fromPid`
  (`livePwd`, a click on a relative path) and `localDocumentExists`' stat
  per path component run on the GUI thread per click and were not costed.
  `setMouseOverLink` (`apprt/win32/Surface.zig:4286`) was read for its
  first 60 lines only: each hover refresh on a previewed link sets the
  bubble's text and measures it again; not costed.
- `src/remote/connection*.zig`, `src/datastruct/split_tree.zig`,
  `src/apprt/win32.zig`, `src/cli/`, the scripts, the Mac and GTK builds.
- `regex` itself: whether the built-in URL pattern backtracks badly on some
  line was not examined.

## Task hygiene

- **T4529** (PA-C36) is `todo`, P3, `commits: []`. Its code was deleted by
  31ed101c18. Close it as obsolete, naming that commit.
- **T4511** is `done` with `commits: ["1cf7bf5d95"]`. At least four more
  commits carry it: db7afff0e5, f7c2217d3b (audit-13 reported these two
  missing), 31ed101c18, 9f6f23b922.
- **T4236** (PA-C31): the title says "Ctrl-hovering". On Windows it is now
  any hover along a link, and PA-C38 shares its fix. Re-title it and
  consider P2.
- **T3064** (PA-C08/C09/C10) is `done`; PA-C09's half no longer holds on
  Windows. Do not re-open it: file PA-C37 and link it.
- **T4677** and **T4687** record the 1 MB hover bound as the performance
  criterion. Neither names the one-row, hard-wrap or resting-pointer cases,
  and no open task does (searched: `hover_run`, `HoverRun`, `plain_hover`,
  `plain hover`, `canHighlight`, `link_matches`).
- **`test/win32/link-hover-cost.ps1:10-11`**: the header still describes the
  default link as Ctrl-hover that "can never match" without the modifier.
- **T4683 / T4684** (Mac and Linux plain hover, todo): they should carry
  PA-C37 and PA-C38 so the ports do not repeat them.
- **T4348** (Mac check for T3298): still no validation criteria and no
  mention of T4349, as audit-13 reported.
- **T3299**: title still cites `renderer/Thread.zig:735-738`; the return is
  `:828-831` (file unchanged since audit-13).
- **Line numbers in open tasks:** T3301's `Exec.zig:1681` is `:1676`;
  T3303's `:1635-1650` is `:1629-1644`; T4136's and T4188's lines are
  `app_run.zig:317`, `:354` and `app_update_apply.zig:1046-1051`; T4212's
  are `win32/Surface.zig:6579`, `:6703` and `src/Surface.zig:4692-4693`;
  T4216's is `src/Surface.zig:6493`; T4236's hover line is
  `src/Surface.zig:2614`.
- **Carried, unowned:** `sendOverflow`'s per-message notify
  (`termio/mailbox.zig:261-262`; file unchanged, not re-read this round).

## Summary

Counts over the 35 existing ids (C01-C29, C31-C36).

| Area | Fixed, complete | Fixed, incomplete | Still open | Changed | Closed by decision | Wrong | New |
|---|---|---|---|---|---|---|---|
| C: shared Zig core | 18 | 4 (C11, C12, C14, C18) | 10 | 2 (C09, C31) | 1 (C20) | 0 | 3 (C37, C38, C39) |

- **Fixed since audit-13:** 1. PA-C36, by removal of the code (31ed101c18).
- **Fixed, complete:** 18. C01-C08, C10, C13, C15, C16, C17, C19, C22, C24,
  C35, C36.
- **Fixed, incomplete:** 4. C11 (T4216), C12 (T4212), C14 (T4211), C18
  (T4236 and PA-C38).
- **Still open:** 10. C21 (T3301), C23 (T3303), C25 (T3875), C26 (T4136),
  C27 (T4188), C28 (T4212), C29 (T4213), C32 and C33 (T4237), C34 (T4253).
  No mechanism changed.
- **Changed:** 2. C09: its fix no longer applies on Windows (see PA-C37).
  C31: no longer needs Ctrl on Windows, and is skipped inside one match on a
  soft-wrapped line.
- **Wrong:** 0.
- **New:** 3. PA-C37 (P2), PA-C38 (P2), PA-C39 (P3).
- **Regressions:** 3, all from the plain-hover work: PA-C37 and PA-C38 from
  31d7ea19fe (T4677), PA-C39 from b85ed15637 (T4687).
- **Open P0:** none. **Open P1:** none in the area. Open P2: C14's remainder
  (T4211), PA-C37, PA-C38.

Tracker corrections this implies: close T4529; file PA-C37, PA-C38 and
PA-C39; re-title T4236; add the missing commits to T4511; carry PA-C37 and
PA-C38 into T4683 and T4684.

The next free id is PA-C40.
