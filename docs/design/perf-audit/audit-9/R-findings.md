# Audit-9, area R: renderer and GPU (T4202)

- **Date:** 2026-12-08
- **Area:** R: renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device)
- **Audit:** audit-9 re-audit of `../audit-8/R-findings.md`
  (PA-R01..PA-R36)
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git diff --stat 5ff1a09fa7 f049aa58e2` over the area's files and
the subjects of the 31 commits in between, then the task file of every PA-R
id (`status:`, `commits:`). For every id that is not closed, the cited lines
were read again at HEAD; the `Window.zig` cites below the two changed hunks
were carried across the diff and read at the line they landed on. Nothing
was built, run or measured. A cost is marked *quoted*, *computed* or
*inferred* as in audit-8. Confidence per row: **high** = cited lines read at
HEAD and the mechanism traced; **medium** = lines read, but a runtime fact
(driver, DWM, thread timing) decides the size. Ids audit-8 already had as
fixed were not traced again line by line: their files have an empty diff,
which is the evidence given.

## What moved since audit-8

31 commits, same day. They are viewer-pane work (T3048..T3050,
T3053..T3056, T4151, T4153), the night window (T4204), a release-notes
commit, and three shared-core fixes at the end of the range: T3065
(PA-C11), T3066 (PA-C12) and T3067 (PA-C13/PA-C14). Inside this area:

| File | Change |
|---|---|
| everything under `src/renderer/` | **unchanged** (empty diff), `Thread.zig`, `State.zig`, `OpenGL.zig`, `generic.zig` and `gl_comp_present.zig` included |
| `src/apprt/win32/chrome_comp.zig`, `WindowPresenter.zig`, `PaneView.zig`, `PaneDesk.zig`, `busy_light.zig`, `pane_pool.zig`, `gl_pixel_format.zig`, `occlusion.zig`, `App.zig` | **unchanged** |
| `src/apprt/win32/Surface.zig` | +29 -11, all of it T3066 (f92d7eb517): `keyModeSnapshot` (`:7648-7666`) reads Win32 Input Mode and the key-encoder options under one priority lock; `handleKeyEvent` calls it at `:6398` and hands the results to `keyCallbackOpts` (`:6409-6416`) and `sendKittyBridgedKey` (`:6426`, `:7750`), which no longer locks. Every area cite in this file is above `:6392`, so none moved |
| `src/apprt/win32/Window.zig` | +19 -1, all of it T4153 (dd563c6ac6): `viewerStillAheadOn` (`:18763-18776`, an env switch read once) and one changed condition in `preplaceDragVisuals` (`:19084-19087`). The area's cites above `:18760` did not move; those below moved +15 (to `:19081`) or +18 (below it) |
| `src/apprt/win32/hero_snap_schedule.zig` | +73 -1 (T3050, beccd4da37): `settledIntervalMs`, `shouldCaptureTile`, `interactedSince`. `shouldCapture` keeps its signature and passes `unchanged = false`, so the terminal tile's caller (`Surface.zig:3087`) behaves as before; the new argument is used by `ViewerPane.zig:4923` only (area V) |
| `src/Surface.zig` | +42 -12 (T3066): `keyCallbackOpts`, `KeyCallbackOpts`, `encodeKey`'s `win32_input_hint`; the KAM read and the post-encode block now use `lockPriority`. Area C owns it; read here because the apprt half is this area's |
| `src/font/shaper/harfbuzz.zig` | +96 -44 (T3067): the HarfBuzz buffer is filled in `shape()` (a cache miss only), and the shape call runs under the grid's SHARED lock plus the face's own `ft_mutex`. Area C owns it; read here because it runs on the renderer thread |
| `src/terminal/Screen.zig` | +54 (T3065): `select` returns early for an untracked selection equal to the current one. Area C |

Commits that touch the area's files:

| Commit | Task | What |
|---|---|---|
| f92d7eb517 | T3066 (PA-C12) | (Surface.zig) one priority lock per key event in Win32 Input Mode |
| dd563c6ac6 | T4153 | (Window.zig) a still divider-drag step leaves a composition-hosted page on the gutter to the window pass |
| beccd4da37 | T3050 (PA-V18) | (hero_snap_schedule.zig) an unchanged viewer tile is re-captured every 10 s, not every second |

Task state: **no PA-R task closed.** T4064, T4065, T4066, T3091, T3092,
T3096, T3098, T3110, T3141, T3142, T3144, T3298, T3299, T3300,
T3862..T3865, T4123, T4124, T4127, T4128, T4129, T4137, T4186 and T4187 are
all `todo` with `commits: []`. T2979 stays `skipped`, T4067 `todo`, T4181
`todo`. T3065, T3066 and T3067 are `done`, but each is a PA-C id, not a PA-R
one.

## Verdicts

Every verdict is audit-8's, unchanged. "As audit-8" in the Where column
means the cited files have an empty diff, so the line numbers stand.

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-8 | 8d2be0f7b. Unchanged file. | T2967 closed |
| R02 | **fixed** (high) | as audit-8 | 29302f08c, 1cde0416f. Unchanged files. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:542-557`, `:1430`; `generic.zig:498`, `:607-628`, `:2398-2416` | Re-read: each pane's renderer thread still makes its own context current and builds its own shaders; `releaseAtlases` still swaps in a 1x1 texture only. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** (high) | as audit-8 | 2cdc77abe. | T2970 closed |
| R05 | **fixed** (high) | as audit-8 | 5672c7165. | T2971 closed |
| R06 | **fixed** for uploads (high) | as audit-8 | 60ae989a0. Grow-only half is R19. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-8 | 396aac1db. Idle caveat is R20. | T2973 closed |
| R08 | **fixed** (high), hole R30 still open | as audit-8 | 6711c4e45. | T2974 closed |
| R09 | **fixed (incomplete)** (high) | `apprt/win32/Window.zig:5437-5447` (tab switch hides the old tab's panes), `:5036` (`setTabSurfacesVisible`), `:8084-8086` (`parkPaneHidden`); `PaneView.zig:354`; `OpenGL.zig:1926-1938` | Re-read `hiddenTargetsReleased`: the staging texture goes, "the swap chain stays". Still held for a pane behind a tab: the composition swap chain (T3091) and the window-presenter slot textures (T3092). | T3091, T3092 todo, P2 |
| R10 | **changed** (audit-3's verdict stands): closed as not ours (medium) | no renderer source | Nothing new. | T3110 todo, P2 |
| R11 | **fixed** for the composition path (high) | as audit-8 | face99a07e. Side effects R30 and T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-8 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement (high for the code) | as audit-8 | Unchanged. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-8 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2003-2017` | 69b5de77f6. Side effect R32 open. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/Window.zig:25981-25982` (`WM_SIZE` re-asks only when `window.occluded`), `:9098-9112` (`heroSnapTick` returns while covered or iconic); other callers `:8229`, `:26664` | d7f9df951c. The two cites below `:19081` moved +18; read at the new lines. | T2982 closed |
| R17 | **fixed** (high) | as audit-8 | d6732bc4da. | T2983 closed |
| R18 | **changed** (audit-6's verdict stands): larger on the composition path (high) | `OpenGL.zig:1503-1506`, `:1952-1956`; `generic.zig:2280-2286`; `storage_trim.zig:114-119`, `:27` | Re-read: an idle pane's trim frame takes the `!needs_redraw` branch into `presentLastTarget`, which returns at the skipped repeat; up to `max_attempts = 3` such frames per settle. | T3096 todo, P2 |
| R19 | **still open** (high) | `renderer/opengl/buffer.zig:114-121`, `:144-151`, `:83-90` | Re-read: both `sync` paths only ever grow `self.len` (to twice the need), and the shadow copy is sized to it. | T3098 todo, P2 |
| R20 | **still open** (high mechanism, medium size) | as audit-8 | Unchanged, still not timed. | T3141 todo, P2 |
| R21 | **still open** (high) | `OpenGL.zig:1537-1545`; `opengl/Target.zig:34-37` | Re-read: `grow_only` is on for every win32 target and `capacityFor` rounds up to a bucket. | T3142 todo, P2 |
| R22 | **still open** (high) | `apprt/win32/Surface.zig:3055-3063` (allocates when the length differs), `:3138` (flag cleared first), `:3249` (publish frees the buffer when no request is pending) | Re-read; alloc and free of a pane-sized buffer per snapshot. T3050's settled cadence applies to viewer tiles only, so a terminal tile still churns at the live cadence (`hero_snap_schedule.zig:76-81`). | T3144 todo, P2 |
| R23 | **still open** (high mechanism, medium size) | `renderer/Thread.zig:836` (`consume` on every wakeup), `:853-858` (a capped pane arms a timer and returns), `:946-949` (hidden returns); `wake_coalesce.zig:41-52` | Re-read. A hidden or capped pane still takes one loop wakeup per burst of output. | T3298 todo, P2 |
| R24 | **still open** (high) | `renderer/Thread.zig:827-830` (error return) above `:836` | Re-read: the error path returns before the flag is cleared. | T3299 todo, P3 |
| R25 | **changed**: larger (audit-7's verdict stands; nothing added this round) (medium) | `gl_comp_present.zig:440-447`, `:1184-1205`; `chrome_comp.zig:1422`, `:2284-2321` | Re-read: the pane's copy and `Present` and the chrome's `BeginDraw`/`UpdateSubresource`/`EndDraw` are on one multithread-protected device. Still untimed. | T3300 todo, P3 |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26629-26660` (`WM_ACTIVATE` -> `inUseChanged`), `:11011-11017`, `:5363-5376` (`syncPace`); `apprt/win32/Surface.zig:2114-2121`; `renderer/Thread.zig:496`, `:588`; `generic.zig:2265-2297` | `WM_ACTIVATE` moved +18; read at the new lines. A pace message still forces a frame on every pane of the active tab at each activation change. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5369-5375` (active tab only), `:5424` (`showTabIndex` does not call `syncPace`; the callers are `:5354` and `:11016`); `apprt/win32/App.zig:382` (250 ms poll) | Re-read; none of these lines moved. | T3863 todo, P3 |
| R28 | **still open** (high mechanism, medium size) | `renderer/gl_comp_present.zig:452` (`pool_max = 8`), `:471-500`, `:510-514`, `:776-785` | Re-read: pooled devices are only dropped when removed. | T3864 todo, P3 |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2017-2024`, `:2120`; `apprt/win32/WindowPresenter.zig:319`, `:60` | Re-read. | T3865 todo, P3 |
| R30 | **still open** (high mechanism) | `renderer/Thread.zig:731-744` (`trimCallback` forces a frame); `OpenGL.zig:1506`, `:1952-1956`; `generic.zig:2280-2286`; `storage_trim.zig:27`, `:114-119` | Re-read; same path as R18. | T4123 todo, P2 |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2158-2172` (`snap_rbo`), `:2201-2216` (`snap_pbo`), `:1926-1938`; `apprt/win32/Surface.zig:3259-3280` | Re-read: `releaseSnapshot` frees the CPU buffer and the DIB; `hiddenTargetsReleased` does not touch the snapshot renderbuffer or pack buffer. | T4124 todo, P2 |
| R32 | **still open** (high mechanism) | `apprt/win32/Surface.zig:2003-2017`; `gl_pixel_format.zig:69` `choose` | Re-read: `choose` runs on every `setupGlPixelFormat`, no cache. | T4127 todo, P3 |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:352`, `:364-367`; `WindowPresenter.zig` as audit-8 | Re-read; opt-in path. | T4128 todo, P3 |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:278-279`, `:296-299`; rest as audit-8 | Re-read. | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | `apprt/win32/chrome_comp.zig:287-299` (`dirtyBounds`), `:2186-2189` (lights: one `drawRect` over the bounds), `:2284-2321`; `busy_light.zig:232-260`, `:51`; `apprt/win32/Window.zig:17105-17115` (`lightsSinkUpload`), `:17125-17142` (`deskSinkSend`), `:10776-10784` (glow bands) | Re-read; none of these lines moved. Audit-8's narrowing stands: only the `.ring` light uploads the whole card. | T4186 todo, P2 |
| R36 | **still open** (high sequence, medium trim cost) | `apprt/win32/chrome_comp.zig:1780-1794`, `:1799-1803`, `:1808-1824`, `:1830-1834`, `:1422`; `apprt/win32/Window.zig:18910-18916`, `:25911-25914` | Re-read; `Window.zig` cites moved +15 and +18. `chromeIdleTrimTick` and its `WM_TIMER` case are byte-identical at the new lines. | T4187 todo, P3; re-cite |

## Notes on individual items

### PA-R22: T3050 does not reach it

T3050 slowed the hero-mode capture of an unchanged tile, which is the
trigger of PA-R22's alloc-and-free per snapshot. It did so for viewers
only: `settledIntervalMs(.terminal)` returns the live interval
(`hero_snap_schedule.zig:76-81`), and the terminal's caller still uses
`shouldCapture` (`Surface.zig:3087`). The terminal tile's buffer churn is as
audit-3 found it. Not a change of verdict.

### PA-R10, PA-R13, PA-R18, PA-R25, PA-R35

As audit-8; nothing in their code or tasks moved.

## Fix-commit review

No commit in the range fixes a PA-R item. The three that touch the area's
files, and the two core fixes that run on this area's threads, were read for
side effects:

- **f92d7eb517 (T3066, PA-C12):** traced for a pane in Win32 Input Mode (the
  ConPTY default). `handleKeyEvent` takes the renderer mutex once, in
  `keyModeSnapshot` (`Surface.zig:6398`). `keyCallbackOpts` then takes none:
  `vt-kam-allowed` defaults to false (`config/Config.zig:3047`), `encodeKey`
  returns at the hint without locking (`src/Surface.zig:4558-4559`), and the
  `null` return sends `keyCallbackOpts` out at `.ignored`
  (`src/Surface.zig:4167-4170`) before the post-encode lock at `:4178`. The
  kitty bridge takes none. One cycle per event, as the commit says. The path
  the fix did not finish is the pane NOT in that mode: PA-R37 below.
  On the renderer side: every key-path lock is now a `lockPriority`, so a
  flooding producer steps aside for the GUI thread as it does for the
  renderer's own `updateFrame` (`renderer/generic.zig:1758`). Two priority
  waiters queue on an ordinary mutex; nothing in `State.zig` changed, and
  the producer's handoff stays bounded by `max_handoff_ns` (2 ms,
  `State.zig:65`). No added renderer cost.
- **dd563c6ac6 (T4153):** `preplaceDragVisuals` computes `gutterEdges` once
  more per composition-hosted viewer per divider-drag step
  (`Window.zig:19086`, again at `:19095`): a handful of integer compares. A
  still step now skips the page's preplace and model entry, which is fewer
  composition writes, not more. `viewerStillAheadOn` reads its env var once.
- **beccd4da37 (T3050):** the `hero_snap_schedule.zig` part is pure
  arithmetic with unit tests. It can only lengthen a viewer tile's interval.
- **ff322a6524 (T3067, PA-C13/C14; area C's file, the renderer thread's
  time):** `shapeLocked` (`font/shaper/harfbuzz.zig:291-327`) takes the
  grid's shared lock and the face's `ft_mutex`, in the order `renderGlyph`
  uses, so a shaping miss in one pane no longer stops another pane's
  renderer at the grid lock; two panes shaping with the SAME face still
  serialize on that face's mutex, which FreeType requires. `fillBuffer`
  (`:256-278`) does on a miss exactly what the iterator hooks did on every
  run. `renderer/generic.zig`'s cache lookup is unchanged. No regression
  found.
- **2288f9c7c5 (T3065, PA-C11; area C):** `Screen.select`'s early return
  (`terminal/Screen.zig:2428-2432`) leaves `dirty.selection` clear, so the
  renderer's next `updateFrame` no longer rebuilds every row for a sub-cell
  mouse move. Whether the drag path still queues a render for such a move
  was not traced here (area C's code, unchanged in range).

## New findings

### PA-R37: a pane outside Win32 Input Mode still reads its key state twice per key event (remainder of T3066)

- **Where:** `src/apprt/win32/Surface.zig:6398` (`keyModeSnapshot` runs
  before the mode check and builds `encode` for every event), `:6432-6524`
  (the non-Win32-Input branch never uses `key_modes.encode`), `:6522`
  (`keyCallback(event)`: no hint, no options handed on);
  `src/Surface.zig:4561-4566` (`encodeKey` takes `lockPriority` again,
  re-reads `win32_input` and rebuilds the same `Options.fromTerminal`), then
  `:4178` (post-encode cycle on a non-modifier key that encoded bytes).
- **Mechanism:** T3066 made the snapshot hold both values and passed them on
  only inside the `if (key_modes.win32_input)` branch. For a pane whose
  program has not set DEC 9001, the snapshot's lock cycle buys one boolean;
  its seven-field `encode` is dropped, and the core takes a second priority
  cycle to read the same state. That is 3 priority cycles on the GUI thread
  per press that types (snapshot, encode, post-encode) and 2 per release,
  where 2 and 1 would do if `keyCallbackOpts` carried `win32_input = false`
  and the options. Before T3066 the same press took 4, so this is a
  remainder, not a regression.
- **Which panes:** not the ConPTY-backed local ones, where conhost asks for
  9001. Panes whose far end is a PTY (a Mac or Linux machine through
  `ghoztty-agent`) and any pane in the moment before 9001 arrives.
  *Inferred* from the mode's source; not counted on a box.
- **Cost:** *inferred*, not measured. Uncontended, one cycle is an atomic
  add, a futex-free lock and seven mode reads: tens of nanoseconds. While
  the pane's producer floods, each cycle waits for one producer hold to end
  (the T3068 handoff), so the extra cycle adds one such wait to the key's
  latency, bounded per cycle by the producer's hold time. Also on every
  event in every mode: `Options.fromTerminal` now runs under the lock for
  modifier-only keys and releases, which only the bridged-key branch
  (`:6426`) reads; a few loads inside the hold.
- **Confidence:** high for the cycle count (both files read and traced at
  HEAD), medium for reach and size.
- **Proposed priority:** P3. Overlaps PA-C12's scope; file once, with area
  C's finding if it reports the same lines.

The next free id is PA-R38.

## Checked and found clean

| Checked | Result |
|---|---|
| `Surface.keyModeSnapshot` in Win32 Input Mode | One priority lock per key event end to end (trace above); `sendKittyBridgedKey` locks nothing. |
| `App.zig:15406` and `Surface.zig:7560` (`isWin32InputMode` callers left) | Injected `WM_CHAR` and IME commit only; neither runs for an ordinary key press. |
| `Window.preplaceDragVisuals` hunk (`:19081-19087`) | Integer compares per viewer per drag step; a still step writes less. |
| `Window.viewerStillAheadOn` (`:18770-18776`) | Env var read once, cached in a file-level optional. |
| `hero_snap_schedule.shouldCapture` wrapper | Same result as before for the terminal caller (`unchanged = false`). |
| `harfbuzz.zig` `shapeLocked` lock order | Grid lock then face mutex, as `renderGlyph`; the exclusive retake happens only for a face not yet loaded. |
| Idle-trim timer (R36) after the `Window.zig` shift | Byte-identical at `:18910-18916` and `:25911-25914`. |

## Not covered

- Nothing was measured. PA-R35's CPU share, PA-R36's trim time, PA-R20's
  first frame, PA-R25's lock wait and PA-R37's reach all still need a box.
- Ids audit-8 held as fixed (R01, R02, R04..R08, R11, R12, R14, R15, R17)
  were confirmed by empty diff, not by a fresh trace of the fix.
- `src/Surface.zig`, `src/font/shaper/harfbuzz.zig` and
  `src/terminal/Screen.zig` belong to area C; they were read only as far as
  the apprt key path and the renderer thread reach into them. Whether a
  selection drag still wakes the renderer on an unchanged move is area C's
  to trace.
- `ViewerPane.zig`, `ViewerDiffProbe.zig`, `ViewerFindBar.zig`,
  `ViewerTOCPanel.zig`, `viewer_diff.zig`, `viewer_toc_*.zig`,
  `webview2*.zig`, `hidden_poll.zig` and `whats_new_notes.zig` belong to
  areas V and W; `comp_drag.zig` (T4153's pure half) to area W.

## Summary

Counts over the 36 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 14 | 1 (R09) | 18 | 4 (R10, R13, R18, R25, as audit-8) | 0 | 1 (R37) |

- **fixed (all rounds):** 14 (R01, R02, R04, R05, R06, R07, R08, R09, R11,
  R12, R14, R15, R16, R17). **New this round: none.**
- **incomplete:** 1 of those 14 (R09; the remainder is T3091 and T3092)
- **still open:** 18 (R03, R19, R20, R21, R22, R23, R24, R26, R27, R28, R29,
  R30, R31, R32, R33, R34, R35, R36), all unchanged code; the `Window.zig`
  cites of R16, R26 and R36 re-pinned
- **changed:** 4 (R10, R13, R18, R25), each as audit-8 had it
- **wrong:** 0
- **new:** 1 (R37, P3: the non-Win32-Input half of T3066)

No verdict differs from audit-8. No renderer or presenter source changed;
the area's two changed files carry a key-path fix (T3066) and a divider-drag
fix (T4153), neither on a frame or present path. The one new item is what
T3066 left on the pane that is not in Win32 Input Mode.

Open P0/P1 in this area: none. PA-R20 (T3141) and PA-R35 (T4186) remain the
two that a measurement could raise to P1.
