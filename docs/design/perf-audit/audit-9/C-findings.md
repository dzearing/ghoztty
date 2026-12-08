# Audit-9, area C: shared Zig core (T4202)

- **Date:** 2026-12-08
- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/`, `src/renderer/`, `src/viewer/` and `src/remote/`:
  `src/Surface.zig`, `src/termio/`, `src/terminal/`, `src/font/`,
  `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, plus
  the lines of `src/renderer/` and `src/apprt/win32/` that the area's ids
  cite)
- **Audit:** audit-9, a re-audit of `../audit-8/C-findings.md`
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)
- **Input:** `../audit-8/C-findings.md` (PA-C01..PA-C27), the task files
  under `../../windows-parity-tasks/`
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, test or app run; every verdict below comes from reading the code at
  HEAD and the source diff since audit-8.

## Method

1. `git diff --stat 5ff1a09fa7 f049aa58e2 -- src ':!src/apprt' ':!src/renderer' ':!src/viewer' ':!src/remote'`
   to see which files moved; `git log --oneline` subjects for the range (31
   commits).
2. Every PA-C task file's `status:` and `commits:` read. **Three closed since
   audit-8**: T3065 (PA-C11, 2288f9c7c5), T3066 (PA-C12, f92d7eb517) and
   T3067 (PA-C13 and PA-C14, ff322a6524). T3069, T3099, T3100, T3141, T3149,
   T3228, T3298, T3299, T3301, T3302, T3303, T3875, T3886, T4136 and T4188
   are all `todo` with no commits. T4211 (todo, P2) is new, filed by T3067
   for the part of PA-C14 it left.
3. The area diff is three files, one per fix: `src/Surface.zig` (+43 / -11,
   T3066), `src/terminal/Screen.zig` (+54, T3065) and
   `src/font/shaper/harfbuzz.zig` (+96 / -44, T3067). Everything else in the
   area has an **empty diff**, and so do the out-of-area files the open ids
   cite: `src/renderer/` (all), `src/apprt/win32/App.zig`,
   `hang_watchdog.zig`, `crash_auto_send.zig`, `apprt/ipc/core_terminal.zig`
   and `scripts/perf-baseline.ps1`. T3066 also changed
   `src/apprt/win32/Surface.zig` (+31 / -9); that half was read because it
   is the same fix.
4. All three fix diffs were read whole, and their surroundings at HEAD:
   `Screen.select` and `Selection.eql`, the drag path in `Surface.zig`, the
   whole key path (`keyCallbackOpts`, `encodeKey`, `encodeKeyOpts`, win32
   `handleKeyEvent`, `keyModeSnapshot`, `sendKittyBridgedKey`,
   `sendWin32InputEvent`), `renderer/State.zig`'s priority lock, the
   shaper's `shape` / `fillBuffer` / `shapeLocked` and hooks, the two shaping
   call sites in `renderer/generic.zig`, every `ft_mutex` site in
   `font/face/freetype.zig`, every lock site in `font/SharedGrid.zig`, and
   `Collection.getEntry` / `getFace` / `Entry.getLoaded`.
5. For every open id (C16-C27) and for C15, the cited lines were looked up
   again at HEAD. The files are byte-identical to audit-8 except
   `Surface.zig`, where C17's lines moved.
6. Costs are the tasks' own measurements where quoted; nothing was measured
   this turn.

## What moved since audit-8

`git diff --stat` over the area: 3 files, +193 / -55. 31 commits since
audit-8; 3 touch the area, each a fix for a PA-C id.

| File | Change | Task / commit |
|---|---|---|
| `src/terminal/Screen.zig` (+54) | `select` returns early when an untracked selection equals the current one (`:2428-2432`); one unit test (`:7691-7729`). | T3065 (2288f9c7c5) |
| `src/Surface.zig` (+43 / -11) | New `keyCallbackOpts` and `KeyCallbackOpts` (`:3965-3989`); the KAM read (`:4039-4040`) and the scroll-to-bottom block (`:4178-4179`) take `lockPriority`; `encodeKey` takes a `win32_input_hint` and reads the mode and the encoder options in one priority lock cycle (`:4558-4566`). | T3066 (f92d7eb517) |
| `src/apprt/win32/Surface.zig` (+31 / -9, area W's file) | `keyModeSnapshot` (`:7658-7666`) reads the mode and the encoder options under one priority lock; `handleKeyEvent` uses it (`:6398`) and passes `.win32_input = true` to the core (`:6409-6416`); `sendKittyBridgedKey` takes the options as an argument and no longer locks (`:7750`). | T3066 (f92d7eb517) |
| `src/font/shaper/harfbuzz.zig` (+96 / -44) | The run-iterator hooks only record codepoints (`:336-350`); `shape` fills the HarfBuzz buffer itself (`:138`, `fillBuffer` `:256-278`); `shapeLocked` (`:292-327`) shapes under the grid's shared lock plus the face's `ft_mutex`, retaking the grid lock exclusively only for a face that is not loaded yet. | T3067 (ff322a6524) |
| **No change** | `src/termio/`, `src/font/` (all but the shaper), `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, `src/renderer/` (all), `src/terminal/` (all but `Screen.zig`), `scripts/perf-baseline.ps1`, `apprt/win32/App.zig`, `hang_watchdog.zig`, `crash_auto_send.zig`. | |

Line shifts since audit-8:

- `src/Surface.zig`: none before `:3965`; +21 from old `:3965`; +23 from old
  `:4016`; +24 from old `:4125`; +25 from old `:4150`; +26 from old `:4512`;
  +32 from old `:4540` to the end. So the drag's `queueRender` is 6323 ->
  6355, the drag dispatch 6358-6360 -> 6390-6392, the two `select` calls
  6466 / 6475 -> 6498 / 6507, `linkHoverRefresh` 5880 -> 5912, `linkAtPin`
  5952 -> 5984, and C17's key-path block 4034-4056 -> 4057-4079.
- `src/terminal/Screen.zig`: +14 from old `:2417`; +54 from old `:7675`.
- `src/font/shaper/harfbuzz.zig`: rewritten around `:128-350`; +52 after it.
- `src/apprt/win32/Surface.zig`: +4 from old `:6393`; the `lockPriority`
  sites are now `:6915` (was 6911), `:7643` (`isWin32InputMode`, was 7639)
  and the new `:7659` (`keyModeSnapshot`); the kitty bridge's site (was
  7727) is gone.
- Every other cited file: no shift.

## Verdicts

Confidence is "high" where the cited lines were read at HEAD and the
mechanism traced end to end. Cost column: quoted (a task's own measurement),
computed (from constants or a count in the code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | **fixed** (high) | `src/Surface.zig:2438`, `:4057`, `:6241`; `src/input/key_mods.zig:99-101` | dacab7bec (T3058). The three `bindingEqual` compares are intact; the last two moved with T3066's insertions. | n/a | T3058 stays closed. |
| C02 | **fixed** (high) | `scripts/perf-baseline.ps1` | 74539ebe0 (T3059). Script diff empty. Gap stands as PA-C22. | n/a | T3059 stays closed. |
| C03 | **fixed** (high) | `termio/Exec.zig:1591`, `:1621`, `:1629-1644`, `:1674`, `:1684`; `termio/read_coalesce.zig:22-49` | 09c94632b (T3060). Empty diff. Residuals PA-C21, PA-C23 stand. | quoted (T3060: batches 29.2k -> 647/s) | T3060 stays closed. |
| C04 | **fixed** (high) | `termio/stream_handler.zig:187-190`; `termio/Termio.zig:1106-1115`; `renderer/Thread.zig:836`; `renderer/wake_coalesce.zig:41-58` | 5059acb10 (T3061). Empty diff. The capped-pane weakness is PA-C24. | quoted (T3061: 31.5k/s -> 119 notifies/s) | T3061 stays closed. |
| C05 | **fixed** (high) | `src/pty.zig:422` | 09c94632b (T3062). Empty diff. | n/a | T3062 stays closed. |
| C06 | **fixed** (high) | as audit-3 | fb7b961ec (T3011). T3067 did not touch the files C06 cites. | n/a | T3011 stays closed. |
| C07 | **fixed** (high) | `src/Surface.zig:3671` | fb7b961ec (T3011). Line unchanged (above the first shift). | n/a | T3011 stays closed. |
| C08 | **fixed** (high) | `src/Surface.zig:5976`, `:5984-6014`; `terminal/hard_wrap.zig:268` | ccc103ce7 (T3064). Lines moved +32, code unchanged. | n/a | T3064 stays closed. |
| C09 | **fixed** (high) | `src/Surface.zig:5984`; `src/input/Link.zig:58-63` | ccc103ce7 (T3064). As C08. | n/a | T3064 stays closed. |
| C10 | **fixed** (high) | `src/Surface.zig:5912`, `:6291-6314` | ccc103ce7 (T3064). As C08. | n/a | T3064 stays closed. |
| C11 | **fixed (incomplete)** (high) | `terminal/Screen.zig:2428-2432` (early return), `:2441` (`dirty.selection`); `terminal/Selection.zig:84-88` (`eql`); still `src/Surface.zig:6355` (unconditional `queueRender`) | 2288f9c7c5 (T3065). A drag event that yields the same selection no longer tracks two pins, untracks two and sets `dirty.selection`, so the full rebuild per sub-cell mouse move is gone. See the fix review. What remains: `queueRender` still runs on every drag event, changed selection or not. | remainder, inferred: one renderer wake, one state-lock cycle and one `presentLastTarget` (`renderer/generic.zig:2280-2285`) per unchanged drag event, in place of a rebuild | T3065 stays closed. Remainder is P3; file with PA-C28 or leave. |
| C12 | **fixed (incomplete)** (high) | `src/Surface.zig:4039-4040` (KAM, priority), `:4178-4179` (scroll to bottom, priority), `:4558-4566` (`encodeKey`: hint, then one priority cycle); `apprt/win32/Surface.zig:6398`, `:7658-7666`; still plain: `src/Surface.zig:4070` | f92d7eb517 (T3066). Lock cycles per key event counted at HEAD: Win32 Input Mode 3 -> 1 (2 with `vt-kam-allowed`, default off at `config/Config.zig:3047`), and that one is a priority lock. What remains: the fifth site audit-8 listed, the link refresh on a modifier change, still takes `mutex.lock()` at `:4070`; T3066's goal "every remaining lock on the core key path uses the priority handoff" is ticked but this one does not. It is inside PA-C17's block. The legacy path's leftover is PA-C28. | computed: 1 lock cycle per Win32 Input Mode key event, was 3 | T3066 stays closed. Add the `:4070` lock to T3099 (it owns that block). |
| C13 | **fixed** (high on the lock change; medium on FreeType safety, see review) | `font/shaper/harfbuzz.zig:292-327` (`lockShared` `:296`, upgrade `:307-308`, `ft_mutex` `:320-323`) | ff322a6524 (T3067). A shaping miss no longer takes the grid's exclusive lock, so other panes' shared-lock lookups (`SharedGrid.getIndex` `:165`, `renderGlyph` `:269`, `hasCodepoint` `:204`) proceed during it. Two caveats in the review and in PA-C29. | quoted (T3067, single thread): miss rebuild 908 -> 887 us per 120x40; the cross-pane gain is unmeasured | T3067 stays closed. |
| C14 | **fixed (incomplete)** (high) | `font/shaper/harfbuzz.zig:138` (`fillBuffer` in `shape`), `:256-278`, `:336-350` (hooks record only); `renderer/generic.zig:3771-3774`, `:4040-4043` (cache before `shape`) | ff322a6524 (T3067). A cache hit no longer resets the HarfBuzz buffer, adds each codepoint to it or guesses segment properties. What remains is the other half of C14's original text: one `codepoints.append` and one shared-lock `SharedGrid.getIndex` (`font/shaper/run.zig:221-239`) per cell, and the run hash, all before the cache answers. | quoted (T3067): hit rebuild 447 -> 403 us per 120x40; about 400 us remains | T3067 stays closed. T4211 (todo, P2) owns the rest. |
| C15 | **fixed (incomplete)** (high) | `termio/Remote.zig:2338`, `:2369-2398`; still `:2710` (`slice_bytes = 1024`), `:2742` (512 chunks per wake). `lockPriority` sites now: `apprt/ipc/core_terminal.zig:42`, `apprt/win32/Surface.zig:6915`, `:7643`, `:7659`, `renderer/generic.zig:1758`, `src/Surface.zig:4039`, `:4178`, `:4562` | 2b92c79da (T3068). `Remote.zig` unchanged. T3066 added three core waiters and replaced the kitty bridge's with the snapshot's. The open half stands: one lock cycle per 1 KiB. | computed: 512 lock cycles per 512 KiB wake | T3068 stays closed. T3228 (todo, P2) owns the slice size. |
| C16 | **still open** (high) | `termio/stream_handler.zig:1301-1443` (`isLocal` at `:1357`, `setPwd` at `:1426`); `os/hostname.zig:98-110` | Empty diff. | inferred | T3069 (todo, P2) as written. |
| C17 | **still open** (high) | `src/Surface.zig:2433-2463` (`dirty.clear` at `:2455`); key path now `:4057-4079` (plain lock `:4070`) | `:2433-2463` unchanged. The key-path block moved +23 and is otherwise byte-identical; T3066 did not touch it. | inferred: one full rebuild per real modifier press and release | T3099 (todo, P2); its key-path lines move +23, and it inherits C12's last plain lock. |
| C18 | **still open** (high) | `renderer/link.zig:63`, `:83`; `renderer/generic.zig:1897-1903`, `:1931` | Empty diff. | inferred | T3100 (todo, P2); its lines are still pre-audit-6. |
| C19 | **still open** (high) | `font/WindowsFontIndex.zig:118-126`, `:152-166`, `:351-363`; `font/SharedGridSet.zig:180`, `:195` | Empty diff (T3067 touched only the shaper). | inferred (task quotes 60-75 ms) | T3149 (todo, P2) as written. |
| C20 | **still open** (high on mechanism; cost unmeasured) | `renderer/generic.zig:1433`, `:1505`, `:1554-1621`, `:2269-2273`, `:2368` | Empty diff. | unmeasured | T3141 (todo, P2, shared with PA-R20) as written. |
| C21 | **still open** (high) | `termio/Exec.zig:1581`, `:1621`, `:1641`, `:1676`; `termio/Termio.zig:1106-1115`; `termio/Remote.zig:2397` (still the only caller of `yieldToPriorityWaiters` outside `State.zig`) | Empty diff. Worth more since T3066: every key-path lock is now a priority lock, and on a persistence-off pane nothing honours it, so "always at the front of the queue" holds for agent panes only. | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 (todo, P3) as written. |
| C22 | **still open** (high) | `scripts/perf-baseline.ps1:116`, `:1429-1434`; `config/Config.zig:1222` | Empty diff; `coalesce_waits` still has no match in the script. | measurement gap | T3302 (todo, P2); T3886 (todo) beside it. |
| C23 | **still open** (high) | `termio/Exec.zig:1629-1644`; `termio/read_coalesce.zig:38-49` | Empty diff. | computed: up to 1 ms on a burst's tail | T3303 (todo, P3) as written. |
| C24 | **still open** (high on mechanism) | `renderer/Thread.zig:836`, `:853-858`, `:995-1004`; `renderer/pace.zig:34`, `:37` | Empty diff. | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 (todo, P2); its title still says `:744`. |
| C25 | **still open** (high on mechanism) | `src/Surface.zig:1252-1269`; `src/os/agent_exec_argv.zig:51-109`, `:179-186` | `Surface.zig:1252` is above the first shift; `agent_exec_argv.zig` unchanged. | inferred: 10-30 ms once per such pane open | T3875 (todo, P3) as written. |
| C26 | **still open** (high on mechanism) | `src/apprt/win32/App.zig:2620`, `:14071-14076`; `crash_auto_send.zig:63-76`, `:227-231`; `src/crash/send.zig:29-35`; `src/crash/dir.zig:22-33`, `:47-63` | All four files unchanged. | inferred: 6-20 ms once per launch at about 200 files | T4136 (todo, P3); its `App.zig` lines still need the audit-8 update. |
| C27 | **still open** (high on mechanism) | `src/apprt/win32/hang_watchdog.zig:37-38`, `:79`, `:95-123` (`SendMessageTimeoutW` `:103`); `App.zig:2662-2663`; `src/crash/hang_detect.zig:27`, `:48-66` | All unchanged. | computed: +2 wakeups/s per app process | T4188 (todo, P3; = PA-W31); its `App.zig` line still says 2653. |

## Changed items

None. No mechanism or size moved under any still-open id. C17's key-path
block moved 23 lines down and C21 gained relevance (see its row), but
neither changed in substance.

## Fix-commit review

### T3065, 2288f9c7c5 (PA-C11): correct, one piece of the task's own fix left out

- `Screen.select` (`terminal/Screen.zig:2428-2432`) returns before tracking
  when the incoming selection is untracked and `cur.eql(sel)`.
  `Selection.eql` (`terminal/Selection.zig:84-88`) compares start pin, end
  pin and the rectangle flag, reading the current pins through their tracked
  pointers, so content that scrolled under a held drag compares against
  where the selection is now. A tracked selection always takes the old path,
  so ownership handoff is unchanged.
- No caller depends on `dirty.selection` being set for an unchanged
  selection: `Surface.setSelection` (`src/Surface.zig:3604-3616`) does its
  own previous-versus-new compare for copy-on-select, and the three drag
  functions (`:6498`, `:6507`, and the double-click one) only call `select`.
- No cache to invalidate: the guard compares against live state each call.
- **Left out:** T3065's summary says "skip select and queueRender"; only
  `select` is skipped. `Surface.zig:6355` still queues a render on every
  drag event. With nothing dirty the renderer takes its priority lock, finds
  no work, and `drawFrame` presents the last target again
  (`renderer/generic.zig:2265-2285`). That is far cheaper than the rebuild
  it replaces, and it is why C11 is marked incomplete rather than open.
- Not part of C11 and unchanged: a double- or triple-click drag still runs
  `selectWord` / `selectLine` twice per event before `select` can no-op.

### T3066, f92d7eb517 (PA-C12): correct; one plain lock and one redundant read remain

- **Win32 Input Mode path** (what ConPTY panes use): `handleKeyEvent` takes
  one priority lock in `keyModeSnapshot` (`apprt/win32/Surface.zig:6398`,
  `:7658-7666`). `keyCallbackOpts(..., .{ .win32_input = true })` reaches
  `encodeKey`, which returns at `src/Surface.zig:4558-4560` without locking,
  and `keyCallbackOpts` returns `.ignored` before the scroll-to-bottom lock.
  `sendKittyBridgedKey` and `sendWin32InputEvent` take no lock. One cycle.
- **Stale hint:** the mode is read in the apprt and acted on a few hundred
  lines later. If the program flips mode 9001 in between, the key goes out
  in the form the apprt saw. Before the fix the apprt and the core each read
  the mode and could disagree with each other, which was worse. Not a
  regression.
- **Lock nesting:** none of the three core priority sites is entered with
  the mutex held (`handleKeyEvent` releases the snapshot lock before it
  calls the core), and `lockPriority` is a counter around a plain
  `mutex.lock()` (`renderer/State.zig:70-77`), so there is no new ordering.
- **Non-Windows:** `encodeKey` falls to `encodeKeyOpts` (`:4636-4638`), one
  plain lock as before. The Mac takes no part in the priority handoff; that
  was true before this commit too.
- **Remains, old code:** `src/Surface.zig:4070`, a plain `mutex.lock()`
  around `mouseRefreshLinks`, on every modifier press and release that
  changes the mods while mouse reporting is off. It is PA-C17's block.
- **Remains, new code:** the legacy path reads the same state twice. See
  PA-C28.
- **Scope of the win:** `lockPriority` only helps where the producer calls
  `yieldToPriorityWaiters`, which is `termio/Remote.zig:2397` alone. On a
  persistence-off pane the gain is the two fewer cycles, not the queue
  position (PA-C21).

### T3067, ff322a6524 (PA-C13, PA-C14): correct as far as the code shows; one FreeType exposure to confirm

- **Lazy fill is contract-safe.** Both renderer call sites shape the run
  most recently returned by `run_iter.next` (`renderer/generic.zig:3758-3774`,
  `:4040-4043`), and `prepare` clears `codepoints` at the start of each
  `next` (`harfbuzz.zig:336-338`), so `fillBuffer` always sees the
  codepoints of the run being shaped. `fillBuffer` resets the buffer first
  (`:257`), so a second `shape` of one run is also safe. Special fonts still
  get a filled buffer (`:138` runs before the `special()` test at `:142`).
- **Shaping cache:** untouched. Its key and its invalidation
  (`generic.zig:1651-1653`, `:2906-2908`) are as before.
- **Lock upgrade is sound.** `shapeLocked` reads the entry under the shared
  lock; if the face is not loaded it drops the shared lock, takes the
  exclusive one and calls `getFace`, which looks the entry up again
  (`harfbuzz.zig:303-310`; `font/Collection.zig:195-197`). The `entry`
  pointer from before the gap is not reused. The `defer` at `:298` releases
  whichever lock is held on every exit, including an error from `getEntry`
  (shared) or from `getFace` (exclusive, flag set at `:309` first).
- **Lock order** is grid lock then `ft_mutex`. Every other `ft_mutex` site
  (`font/face/freetype.zig:333`, `:432`, `:974`, `:1027`, `:1037`, `:1051`)
  is inside a `Face` method that never reaches the grid, so there is no
  inversion.
- **FreeType exposure, new, to confirm (not a perf item):** before this
  commit every FreeType call that loads a glyph ran under the grid's
  exclusive lock, so nothing under the shared lock could overlap it. Now
  `harfbuzz.shape` loads glyphs under shared + `ft_mutex`, and
  `SharedGrid.hasCodepoint` (`font/SharedGrid.zig:204-210`) reaches
  `Face.glyphIndex` (`freetype.zig:321-323`, `FT_Get_Char_Index`) under the
  shared lock with **no** `ft_mutex`. Two panes can now run those on one
  `FT_Face` at once. `FT_Get_Char_Index` is a read of the charmap and glyph
  loading does not write it, so this is very likely benign, but that rests
  on FreeType's internals, which were not read. Taking `ft_mutex` in
  `glyphIndex` would make it certain; `hasCodepoint` is only called for
  multi-codepoint graphemes (`font/shaper/run.zig:382-386`), so the cost is
  nil. Medium confidence that it is safe as is.
- **Writer convoy, unchanged in kind:** on Windows `std.Thread.RwLock` is
  the default implementation, where a waiting writer blocks new readers. A
  pane in a long shape (shared) plus any pane needing the exclusive lock (a
  glyph or index cache miss, `SharedGrid.zig:171`, `:275`) still stalls
  every other reader until the shape ends. That needs two kinds of miss at
  once; a shaping miss alone no longer stalls anyone.
- **Measured gain is small** and the task says so: 447 -> 403 us on a hit,
  908 -> 887 us on a miss, single thread. The cross-pane gain, the point of
  C13, has no number.

### Old note still open

`wakeupCallback` returns `.rearm` on a wait error at
`renderer/Thread.zig:827-830`, before `consume` at `:836`. Owned by T3299
(todo, P3). File unchanged.

## New findings

Two, both P3, both in code written by this range's fixes.

### PA-C28 (P3): on the legacy key path the win32 app reads the encoder options under a priority lock, throws them away, and the core takes a second lock to read them again

- **Where:** `src/apprt/win32/Surface.zig:6398` (`keyModeSnapshot`, always),
  `:6522` (`keyCallback(event)` with no opts); `src/Surface.zig:4561-4566`
  (`encodeKey`, hint null: lock, re-read `win32_input`, `fromTerminal`),
  `:4178-4179` (scroll-to-bottom lock).
- **Mechanism:** `keyModeSnapshot` returns both the mode and
  `key_encode.Options`. When the pane is not in Win32 Input Mode the options
  are unused: `handleKeyEvent` falls through to `:6522` and calls the plain
  `keyCallback`, so `encodeKey` gets a null hint, takes its own priority
  lock and reads the mode and the options a second time. `KeyCallbackOpts`
  has no field to carry them. The same shape applies to the three other
  win32 callers that pass no opts (`:6567` typed and IME text, `:7393`
  dropped files, `:7592`, which follows an `isWin32InputMode` lock at
  `:7560`).
- **Cost (computed):** 3 priority lock cycles per encoded key press on a
  pane outside Win32 Input Mode (snapshot, `encodeKey`, scroll to bottom)
  and 2 per release, where 1 and 1 would do. Each cycle can wait for one IO
  lock hold during a flood: about 1 KiB of parse on an agent pane, up to
  3.9-4.6 ms on a persistence-off pane (PA-C21). Not a regression: the count
  was 4 before T3066.
- **Reach (inferred):** small. ConPTY asks for mode 9001, so most panes take
  the one-cycle path; this is the path for a pane whose program has not set
  the mode, and for all typed text that arrives as `WM_CHAR`.
- **Fix shape:** add the snapshot's `Options` to `KeyCallbackOpts` and pass
  `.{ .win32_input = false, .encode = ... }` from `:6522`, so `encodeKey`
  takes no lock at all on Windows when the apprt supplied both.
- **Confidence:** high on the count, medium on reach.

### PA-C29 (P3): two panes that miss the shaping cache on the same font still shape one at a time, now on the face's mutex

- **Where:** `src/font/shaper/harfbuzz.zig:320-323` (`ft_mutex` held across
  the whole `harfbuzz.shape`); other holders `font/face/freetype.zig:333`
  (`isColorGlyph`), `:432` (`renderGlyph`).
- **Mechanism:** T3067 moved the serialization from the grid's exclusive
  lock to the face's `ft_mutex`, and holds it for the entire HarfBuzz call,
  not just the FreeType callbacks inside it. Panes sharing a grid share its
  primary face, which is the face almost every run uses, so concurrent
  misses in two panes still queue on each other; the OpenType layout work,
  which needs no FreeType, waits too. What the fix did free is everything
  under the shared lock: other panes' per-cell `getIndex` and glyph-cache
  lookups, and shaping on a different face.
- **Cost (inferred):** bounded by one shape call per wait (tens of
  microseconds for a typical run), only when two panes on one font both
  scroll new text. T3067's commit subject ("no longer locks the font for
  every other pane") is true for readers and not for a second shaper.
- **Fix shape:** none cheap. HarfBuzz's own OpenType font functions would
  remove FreeType from shaping entirely, at the price of a metrics source
  change. Worth recording, probably not worth doing.
- **Confidence:** high on the mechanism, low on the cost mattering.

## Checked and found clean

- **`Screen.select` early return** (T3065): no stale state, no dependent
  caller; see the review.
- **`keyCallbackOpts` / `encodeKey` hint** (T3066): `maybeHandleBinding`'s
  queued-sequence encode passes null and reads the mode itself
  (`src/Surface.zig:4287`), so a hint never leaks to a later event.
- **`keyModeSnapshot`'s `fromTerminal` on every key event**, modifier-only
  and release included: a handful of field reads inside a lock that was
  already being taken. Not filed.
- **`fillBuffer` on a miss** (T3067): the same HarfBuzz calls as before,
  moved; no added work per miss, and none at all per hit.
- **`shapeLocked`'s exclusive branch**: reached only for a face that is
  still deferred, which `SharedGrid.getIndex` normally loads first.
- **Unchanged files**: audit-8's clean list stands (`bringup_signal`,
  `Message.deinit` and the mailbox drop paths, `reusable_thread`,
  `crash.windows.*`, `send.sendOne`, `resourcesdir.envDirHasSentinel`,
  `self_exe`, `sbs_root`, `path_env`, the `renderer/Thread.zig` wake path,
  `config/Config.zig`, `os/open.zig`, `Surface.paceCallback`,
  `Exec.execCommand`, `page_pool.zig`, `PageList.zig`, `wake_coalesce.zig`,
  `read_coalesce.zig`).

## Not covered

- No measurement. PA-C13's cross-pane gain, PA-C20's first-frame cost,
  PA-C24's wake rate, PA-C26's launch cost, PA-C27's share of idle wakeups,
  and the typing-latency run T3066 deferred (`profile-latency.ps1`, not run
  by the task either) are all unmeasured.
- FreeType's and HarfBuzz's own sources were not read; the thread-safety
  note under T3067 rests on their documented behaviour.
- `src/renderer/` beyond the lines this area's ids and fixes cite belongs to
  area R (empty diff this round). `src/viewer/` and `src/remote/` were not
  read.
- `src/apprt/win32/` was read only for T3066's half of `Surface.zig`
  (`:6380-6530`, `:7640-7760`) and the unchanged lines C26 and C27 cite. The
  other 16 changed files under `src/apprt/` are other areas'.
- The Mac and GTK key paths were not read; T3066 leaves them on plain locks.
- `src/build/` and `src/cli/` were not audited.

## Task hygiene

- **T3066:** the goal "every remaining lock on the core key path uses the
  priority handoff" is ticked, but `src/Surface.zig:4070` is a plain lock.
  Either note it there or move it to T3099.
- **T3065:** its summary's "skip ... queueRender" was not done
  (`src/Surface.zig:6355`); the goals list never claimed it.
- **T3099 (line numbers, new this round):** its key-path block is now
  `src/Surface.zig:4057-4079`.
- **T4211:** already carries C14's remainder; it can cite PA-C14 by id.
- **Line numbers (carried):** T3298's title cites `renderer/Thread.zig:744`
  (`consume` is `:836`); T3299 cites `:735-738` (HEAD `:827-830`); T3100 and
  T3141 carry pre-audit-6 `generic.zig` lines; T3301's title cites
  `Exec.zig:1681` (HEAD `:1676`) and T3303's `:1635-1650` (HEAD
  `:1629-1644`); T3228's and T3301's `Remote.zig` cites are +7 (`:2710`,
  `:2397`); T4136's `App.zig` lines are `:2620` and `:14071-14076`; T4188's
  is `:2662`.
- **T3228:** still counts "render posts" that T3061 removed (carried from
  audit-4).
- **Orphaned note (carried):** `sendOverflow`'s per-message notify at
  `termio/mailbox.zig:261` (file unchanged).

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 15 | 4 | 12 | 0 | 0 | 2 |

- **Fixed (all rounds):** 15. C01-C15. Newly fixed this round: C11
  (2288f9c7c5, T3065), C12 (f92d7eb517, T3066), C13 and C14 (ff322a6524,
  T3067).
- **Of which incomplete:** 4. C11 (the drag's `queueRender` is still
  unconditional), C12 (one plain lock left at `Surface.zig:4070`, inside
  C17's block), C14 (per-cell `getIndex` and hashing, T4211), C15 (the
  1 KiB slice, T3228).
- **Still open:** 12. C16 (T3069), C17 (T3099), C18 (T3100), C19 (T3149),
  C20 (T3141), C21 (T3301), C22 (T3302), C23 (T3303), C24 (folded into
  T3298), C25 (T3875), C26 (T4136), C27 (T4188).
- **Changed:** 0. **Wrong:** 0.
- **New:** 2. PA-C28 (P3, the legacy key path reads the encoder options
  twice) and PA-C29 (P3, same-font shaping misses still serialize, on
  `ft_mutex`). 29 ids in all; the next free id is PA-C30.
- **Regressions from fixes:** no perf regression. One thread-safety exposure
  to confirm from T3067: `Face.glyphIndex` runs without `ft_mutex` and can
  now overlap a shape on the same face.
- **Open P0:** none. **Open P1:** none in this area; every open item is P2
  or P3.
