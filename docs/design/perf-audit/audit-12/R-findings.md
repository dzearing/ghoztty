# Audit-12, area R: renderer and GPU (T4259)

- **Area:** R, renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device, `App.zig` and
  `display_state.zig` for the display-asleep hide, and this round
  `PaneView.zig`, `pane_tabs.zig` and `commit_coherence.zig` where they decide
  what a pane's renderer is told or what a commit costs)
- **Date:** 2026-12-14
- **Audit: audit-12, a re-audit of `../audit-11/R-findings.md`**
  (PA-R01..PA-R42)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75)
- **Input:** `../audit-11/R-findings.md`, `../audit-11.md`, `../README.md`,
  the task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-11; every cost is *quoted* (from a commit or
task), *computed* (from the code) or *inferred*, and says which.

## Method

1. `git log --oneline 8d6825ed75..b48f1993f2` (259 commits) and
   `git diff --stat 8d6825ed75 b48f1993f2 -- src/` (75 files).
2. Read in full: the diffs of `renderer/Thread.zig`,
   `renderer/wake_coalesce.zig`, `termio/stream_handler.zig`,
   `termio/Remote.zig`, `termio/mailbox.zig`, `src/Surface.zig`,
   `apprt/win32/Surface.zig`, `WindowPresenter.zig`, `App.zig`,
   `PaneView.zig`, `chrome_comp.zig`, `PaneDesk.zig`, `CompDragThread.zig`,
   `window_active.zig`, and the new `commit_coherence.zig`.
3. `apprt/win32/Window.zig` changed by about 2,600 lines (43 commits: pane
   headers, pane tabs, pane-drag undo, the divider-drag gutter and viewer
   work). Its diff was **not** read in full. It was searched for every hunk
   that tells a pane's renderer something, arms a timer, or uploads or
   commits on the chrome device (`setVisible`, `hideReleasing`,
   `setWindowHidden`, `syncPace`, `SetTimer`, the presenter, `gutterUpload`,
   the header repaint), and those hunks and the functions they call were
   read at HEAD. The rest is area W's and V's.
4. For each PA-R id: its task file's front matter (`status:`, `commits:`).
   T3298, T3299 and T4348 were read in full.
5. Every id that is not closed had at least one cited line re-read at HEAD.
   `renderer/generic.zig`, `OpenGL.zig`, `gl_comp_present.zig`,
   `gl_window_presenter.zig`, `opengl/Target.zig`, `storage_trim.zig`,
   `gl_pixel_format.zig`, `resize_burst.zig`, `busy_light.zig`,
   `display_state.zig`, `main_ghostty.zig` and `os/log_*.zig` have no diff in
   the range, so audit-11's line numbers hold there.
6. New findings only from area code changed since 8d6825ed75 and from what a
   fix commit left behind.

Confidence per row: **high** = cited lines read at HEAD and the mechanism
traced; **medium** = lines read, but a runtime fact (driver, DWM, thread
timing, a default) decides the size. Ids audit-8 already had as fixed were not
traced again line by line.

## What moved since audit-11

259 commits. One closes a PA-R id; five more touch what a pane's renderer or
the chrome device does.

| Commit | Task | PA id | What |
|---|---|---|---|
| 0c8c9ee8ec | T3298 | R23 (= C24) | the output-wakeup flag is cleared when a frame is built, not at the top of every wakeup; a hidden or pace-held pane is no longer woken per output batch |
| bcac188316, ed7fd94b0b and the T4276..T4322 series | T4303, T4304 | none; reaches R09 | pane tabs: the tabs behind the one on show are told `visible = false` and kept at the place's frame, without the hidden release (PA-R43 below) |
| 842fe0eb92, 9250a42d7f, f93251dd23 | T4273, T4275, T4274 | none; reaches R36 | every pane wears a header (default on); a retitle or a banner change repaints all headers outside the paint cycle (PA-R44 below) |
| ae4a8c7b31 | T3195 | touches R29/R33's path | single-window mode keeps a workspace's window presenter across a switch (`WindowPresenter.reparent`); opt-in path |
| 5ea62d900e | T3150 | (area M, PA-M17) | the focus glow's buffers keep their capacity across focus moves and are fitted when the window changes size |
| fe3175c1ce | T4294 | none | a dragged divider's gutter can go up as its own composition visual; behind `GHOZTTY_DIVIDER_GUTTER_VISUAL`, off |
| d4305525b7, 3e8433f933 | T4074, T4330 | none | the commit-coherence oracle is called from every pose write and every chrome commit; off unless `GHOZTTY_COMMIT_COHERENCE=1` |
| e7edde8cb2 | T3228 | (area C/I) | the agent drain grows its slice from 1 KiB to 4 KiB on quiet output. Read only for its effect on renderer wakeups: none (`queueRender` is per parse, coalesced) |
| f039770139 | T3274 | (area W) | `onInputDesktop` is re-asked once a second and on a session change |

Measurement-only or tracker-only in the area: c7898d0324 (T3302, the baseline
gains the agent busy path), 50f4c05a4f (T3157, which answered T4243).

Line shifts in cited files:

- `renderer/Thread.zig`: +2 below `:839`, +10 below `:969`. `wakeupCallback`
  is `:822-892` (the wait-error return `:828-831`, `hiddenWake` `:851-857`,
  the pace timer `:864-869`), `drawCallback` `:912-934`, `renderCallback`
  `:936-1010` (the hidden return `:957-960`, `consume` `:969`, the blink
  restart `:983`), `released_max_skip_ns` `:1035`, `shouldPresent`
  `:1040-1055`, `releasedOf` `:1059`, `presentDecision` `:1066`,
  `cursorBlinkWanted` `:1125-1127`, `cursorTimerCallback` `:1208` (its notify
  `:1241`). Above `:831` nothing moved (`syncDrawTimer` `:426`, the message
  handler `:497-534`, `drawFrame` `:665-667`, `trimCallback` `:732-745`).
- `apprt/win32/Surface.zig`: +8 below `:426`, +13 below `:2903`, +17 below
  `:2955`, +35 below `:2966`. The pixel-format call is `:2026-2033`, `setPace`
  `:2134`, `heroSnapTick` `:3130-3143` (`snap_repeating = true` `:3139`),
  `windowMinimized` `:3155`, `heroSnapPublish` `:3278-3314`
  (`keepLandingBuffer` `:3311`), `releaseSnapshot` `:3322-3344`, the
  `keyModeSnapshot` call `:6462`, `keyCallback(event)` `:6586`,
  `keyModeSnapshot` `:7722`.
- `apprt/win32/Window.zig`: every cite moved, by +194 at `applyView` up to
  about +2,400 at the window procedure. `setTabSurfacesVisible` `:5223`,
  `setActiveTabVisible` `:5534-5541`, `applyView` `:5554-5558`, `syncPace`
  `:5566-5578`, `applyOcclusion` `:5580-5597`, `refreshOcclusion`
  `:5606-5612`, `showTabIndex` `:5627`, `repaintRearrangeHeaders`
  `:7396-7412`, `heroSnapTick` `:9716-9730`, `inUse` `:11737`, `inUseChanged`
  `:11744-11750`, the busy light pass `:11757-11776` (the clip to
  `lightBounds()` `:11770`), `releaseIdleSnapshots` `:15279-15288`,
  `placeTabs` `:15925-15938`, `lightsSinkUpload` `:18091-18109`,
  `overlayPass` `:18255-18280`, `rearrangeHeadersBox` `:18294-18308`,
  `notePaneHeaderStale` `:19364-19374`, `chromeIdleTrimTick` `:20976-20982`,
  `onPaneTitleChanged` `:23260`, `growLatchGuard` `:25576` (the spin
  `:25609-25617`), the idle-trim `WM_TIMER` case `:28407-28410`,
  `WM_ACTIVATE` `:29182` (the `inUseChanged` call `:29210-29213`).
- `apprt/win32/App.zig`: `VISIBILITY_POLL_MS` `:386`, `onDisplayState`
  `:1671-1681`, `nothingSeen` `:1685-1687`, `pollVisibility` `:1692`.
- `apprt/win32/chrome_comp.zig`: `fitList` `:641`, `FlatDesk.ensure` `:687`,
  `IdleTrim` `:1164`, `armIdleTrim` `:1819`, `idleTrimTick` `:1828-1844`,
  `ovlUpload` `:1981-2019`.
- `src/Surface.zig`: `paceCallback` is `:4891-4899` (was `:4839-4847`).

Task state at HEAD: T3298 is `done` with 0c8c9ee8ec. Still `todo` with
`commits: []`: T4064, T4065, T4066, T3299, T3300, T3862, T3863, T3864, T3865,
T4123, T4124, T4127, T4128, T4129, T4137, T4186, T4187, T4212, T4067, T4181,
T4221, T4223, T4226, T4227, T4234, T4235, T4231, T4257 (PA-R41), T4258
(PA-R42), T4239, T4241, T4245. T2979 stays `skipped`; T4220 and T4229 are
`blocked` on the night window. T4243 is `done` by measurement (50f4c05a4f,
through T3157). Filed by this round's fix: T4348 (`seat: mac`, the Mac check
of T3298; todo, P3).

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-8 | 8d2be0f7b. | T2967 closed |
| R02 | **fixed** (high) | as audit-8 | 29302f08c, 1cde0416f. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:550-557`, `:1438`; `generic.zig:513-576`, `:622-643` (re-read `:513`, `:622`) | Each pane still has its own context, programs and atlas copies. No diff touches these files. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** (high) | as audit-8 | 2cdc77abe. Its hidden-pane remainder is PA-R42. | T2970 closed |
| R05 | **fixed** (high) | as audit-8 | 5672c7165. | T2971 closed |
| R06 | **fixed** (high) | as audit-8 | 60ae989a0. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-8 | 396aac1db. | T2973 closed |
| R08 | **fixed** (high) | `OpenGL.zig:1511-1517`, `:1570-1575` | 6711c4e45, f2ae0f7506. File unchanged. | T2974 closed |
| R09 | **fixed (incomplete)**, one more route (high) | `generic.zig:1592-1606` (re-read: the released-first return); `OpenGL.zig:1851-1856` (`releaseHiddenTargetsNow` needs `windowHidden()`), `:1979-2009` (re-read); `gl_comp_present.zig:1092-1105` (re-read) | Unchanged code. Pane tabs (T4303) add a pane that is hidden and never gets the hidden release at all, idle first or not: PA-R43. | T3091, T3092 done; T4221 todo, P2 |
| R10 | **fixed (incomplete)** (high for the code) | `generic.zig:2578-2588` | 12194a466d. File unchanged; the remainder is R03's. | T3110 done; rest on T4064, T4066 |
| R11 | **fixed** for the composition path (high) | `OpenGL.zig:2020-2030` | face99a07e. T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-8 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement, as audit-9 (high for the code) | `generic.zig` glide backdrop code, unchanged | No hunk in it. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-8 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2026-2033` (re-read `:2032`) | 69b5de77f6. Side effect R32 open. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/Window.zig:9716-9730` (re-read: the heartbeat returns for an occluded or minimized window) | d7f9df951c. | T2982 closed |
| R17 | **fixed** (high) | as audit-8 | d6732bc4da. | T2983 closed |
| R18 | **fixed** (high) | `storage_trim.zig:156-166`, `:188-194`; `generic.zig:2373` | f2ae0f7506. Files unchanged. | T3096 done; T4223 todo |
| R19 | **fixed** (high) | `generic.zig:2502-2527` | 7c98db7b80. | T3098 done |
| R20 | **changed**: measured and closed by decision, as audit-11 (high for the code, the size is *quoted*) | `generic.zig:2386-2402`, `:2600-2602` | 258f9f9123 (T3141). File unchanged. Still not read at 4K. | T3141 done |
| R21 | **fixed** (high) | `renderer/opengl/Target.zig:34-42`, `:97-103` | e2ced74c0c. Files unchanged. | T3142 done |
| R22 | **fixed** (high) | `apprt/win32/Surface.zig:3139`, `:3311`, `:3335` (re-read) | a32359b6ee. The by-design remainder (a hidden hero tab keeps its landing buffers) is as audit-11; `releaseIdleSnapshots` is `Window.zig:15279`. | T3144 done |
| R23 | **fixed** (high) | `renderer/Thread.zig:834-839` (no clear in `wakeupCallback`), `:957-960` (hidden return, flag left set), `:864-869` (pace hold, flag left set), `:969` (`consume` before the frame reads the terminal) (all re-read); `wake_coalesce.zig:48-59` | 0c8c9ee8ec (T3298). *Quoted*: a flooding pane at about 670 output batches a second posted 669 wakeups/s before; 3/s paced, 0/s minimized, 119/s again on restore. New `test\win32\hidden-wake.ps1`. Review below. | T3298 done; T4348 (mac check) todo |
| R24 | **still open**, in a new shape (high) | `renderer/Thread.zig:828-831` (re-read) | The wait-error return builds no frame, and since T3298 only a built frame clears the flag (`:969`), so after such an error output still cannot wake that renderer until something else (a message, a timer) builds a frame. Same hazard, same reach; the fix changed from "move the clear above the return" to "clear in the error path". T3299's progress log already says so. | T3299 todo, P3; its title and Summary still cite the pre-T3298 lines |
| R25 | **changed**: larger, as audit-10 (medium) | `gl_comp_present.zig:438-447`, `:1096`, `:1147-1148` | File unchanged. Still untimed. PA-R44 adds a GUI-thread chrome upload at up to 4 a second per window to the draws that take this lock. | T3300 todo, P3 |
| R26 | **still open** (high) | `apprt/win32/Window.zig:29210-29213` (`WM_ACTIVATE` -> `inUseChanged`), `:11744-11750`, `:5566-5578`; `apprt/win32/Surface.zig:2134`; `src/Surface.zig:4891-4899`; `renderer/Thread.zig:497` (re-read) | Unchanged code at moved lines. `syncPace` walks every leaf of the active tab, so a pane tab behind another is sent the pace too; its forced frame returns at the hidden check, one wakeup. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5576-5578` (active tab only), `:5627`; the only callers of `syncPace` are `:5557` and `:11749` (re-read); `apprt/win32/App.zig:386` | Unchanged. | T3863 todo, P3; re-cite |
| R28 | **still open** (high mechanism, medium size) | `renderer/gl_comp_present.zig:448-452`, `:494-500` | File unchanged. | T3864 todo, P3 |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2088-2095`; `WindowPresenter.zig` `composed` `:315-319` (re-read) | The `WindowPresenter.zig` hunks (T3195) add `attachedTo` and `reparent` only. | T3865 todo, P3 |
| R30 | **changed**: smaller, as audit-10 (high mechanism) | `renderer/Thread.zig:732-745` (re-read; the trim's notify at `:743` is direct, not coalesced); `generic.zig:2355-2382`; `OpenGL.zig:1570-1575` | Unchanged. T3298 does not reach it: the trim wakes the thread by its own notify and its frame is forced. | T4123 todo, P2; still carries the pre-T3096 title |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2268-2286`, `:2313-2320`, the only frees at `:1096-1101` | File unchanged. | T4124 todo, P2 |
| R32 | **still open** (high mechanism) | `apprt/win32/Surface.zig:2032` (`gl_pixel_format.choose`, re-read); `gl_pixel_format.zig:69` | Unchanged. | T4127 todo, P3; re-cite (+8) |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:392`, `:404-407` | File unchanged; opt-in path. | T4128 todo, P3 |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:286-287`, `:304-307` | Unchanged. | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | `apprt/win32/Window.zig:11770-11773` (the pass clips to `lightBounds()`, one box), `:18091-18109` (`lightsSinkUpload`) (re-read) | Same code, moved. PA-R44 is the same shape (one bounding box over several small bands) on a different layer. | T4186 todo, P2; re-cite |
| R36 | **still open**, more commits feed it (high sequence, medium trim cost) | `apprt/win32/chrome_comp.zig:1819` (`armIdleTrim` after every commit), `:1828-1844` (`idleTrimTick`); `apprt/win32/Window.zig:20976-20982`, `:28407-28410` (re-read) | Same code. One changed line: the idle-trim commit now reports to the coherence oracle when it succeeds (`:1832`), a cached-bool test when the oracle is off. With pane headers on, a retitle is a chrome commit (PA-R44), so a window with a spinning title re-arms the trim about four times a second and its chrome never reaches the quiet spell. | T4187 todo, P3; re-cite |
| R37 | **still open** (high for the cycle count) | `apprt/win32/Surface.zig:6462`, `:6586`, `:7722` (re-read) | Unchanged at moved lines. | T4212 todo, P3; re-cite |
| R38 | **still open** (high mechanism) | `renderer/generic.zig:2058` (the only caller); `renderer/Thread.zig:957-960` | Unchanged. A pane tab behind another builds no frame either, so it is one more pane that cannot trim. | T4234 todo, P3; `Thread.zig:955-958` is `:957-960` |
| R39 | **still open** (high that the calls happen, low for their size) | `renderer/generic.zig:1395-1414`, `:1650`; `OpenGL.zig:1993-1995`; `gl_comp_present.zig:1096`, `:1147-1148` | Unchanged. A pane-tab switch does **not** add to it: the tab going behind is not told its window is hidden, so it does not shrink (that is PA-R43's other side). | T4235 todo, P3 |
| R40 | **still open** (high for the spin and its bounds) | `apprt/win32/Window.zig:25576` (`growLatchGuard`), the spin `:25609-25617` (re-read); `apprt/win32/resize_burst.zig:173-198` | Unchanged code at moved lines. | T4231 todo, P2 (filed as PA-W33 = PA-V48); re-cite |
| R41 | **still open** (high for the lines and the sink) | `src/renderer/generic.zig:1653`, `:2365`, `:2397` (re-read); `src/main_ghostty.zig:438-491` | No file in it changed. | T4257 todo, P3 |
| R42 | **still open** (high mechanism) | `src/renderer/Thread.zig:1125-1127` (`cursorBlinkWanted` has no visibility term), `:1208-1241` (the blink tick notifies), `:426` (`syncDrawTimer`), `:912-934`, `:665-667`, the upstream comment `:528-533` (re-read) | Unchanged but for the +2/+10 shift. T3298 does not help: the blink tick and the draw timer wake the thread by their own notify and timer, not through the coalesced flag. | T4258 todo, P3; re-cite |

## Notes on individual items

### PA-R23: fixed; traced

Before, `wakeupCallback` cleared the flag at its top, so a wakeup that built
nothing (hidden, or inside the pace cap) left the next output batch free to
notify again. Now (`Thread.zig:957-969`):

```zig
if (!t.flags.visible) {
    t.flags.frame_stale = true;
    return .disarm;
}
t.flags.frame_stale = false;
...
wake_coalesce.consume(&t.wakeup_pending);
```

Traced for a lost frame, which is the only way this change could hurt:

- **Hidden.** The flag stays set; output stops notifying. `.visible = true`
  arrives as a mailbox message with its own direct notify; every message
  forces the next frame (`:497`); `wakeupCallback` drains, then calls
  `renderCallback`, which clears the flag before `updateFrame` reads the
  terminal. No path makes a pane visible without that message.
- **Pace-held.** `wakeupCallback` arms `render_c` and returns (`:864-869`);
  nothing in the file cancels `render_c`; the timer fires `renderCallback`,
  which clears the flag. If the pane is hidden before the timer fires, the
  timer returns at the hidden check and the hidden case applies.
- **Producer side.** `wake_coalesce.request` (`:48-59`) is unchanged, and
  `StreamHandler.queueRender` (`stream_handler.zig:198-201`) is its only
  caller. Everything else that wakes a renderer (the surface's
  `queueRender` after a message, `kickRenderer`, `wakeRenderer` for T3092's
  owed drop, the trim, the blink, the idle arm) notifies directly, so none
  of them can be swallowed by a flag left set.
- **Order.** The clear is still before the terminal read, so T3061's
  contract (T40: no lost wakeup) holds.

### PA-R24: the same hazard, re-described

Before T3298 any successful wakeup cleared the flag; now only one that builds
a frame does. A wait error did neither then and does neither now. The fix is
one line in the `r catch` block: `wake_coalesce.consume(&t.wakeup_pending)`
before the `return .rearm`, so the next output batch retries. T3299's log
entry of 2026-12-14 says this; its title and Summary do not yet.

### PA-R09, PA-R38, PA-R26: pane tabs are one more hidden pane

A pane tab behind the one on show is a terminal with a live renderer that is
told `visible = false` (`Window.zig:15935`, `:10623`, `:9932`). It behaves as
a pane in a covered window does for R38 (no frame build, no atlas trim) and
for R26 (it is sent the pace and wakes once). For R09 it is a new case, and
has its own id below.

## Fix-commit review

- **0c8c9ee8ec (T3298).** Fixes PA-R23 as written, for both halves the task
  names (hidden, and pace-held = PA-C24). Traced above; no lost-frame path
  found.
  - New cost: none. One atomic swap moved from one callback to another.
  - Left behind, small: the doc comment on `consume`
    (`wake_coalesce.zig:61-62`) still reads "Called by the renderer at the
    top of its wakeup callback"; the module header above it was updated, the
    function comment was not.
  - Left behind, known: PA-R24 (above), and the Mac check (T4348). On the
    Mac the same code runs; nothing Mac-specific was read here.
  - What it does not cover: a hidden pane is still woken by everything that
    is not output. PA-R42's blink and draw timers and PA-R26's pace message
    are unchanged.
- **ae4a8c7b31 (T3195).** `WindowPresenter.reparent` (`:624-632`) is one
  `SetParent` and one `sync` per workspace switch, GUI thread; the context
  and links are untouched, so no pane rebuilds. `ensurePresenter` now makes a
  parked workspace's presenter under the park host (`Window.zig`, the
  `self.hwnd orelse self.app.parkHost()` line). `PaneLink.attachedTo`
  (`:365-369`) takes the link mutex and is called from the debug seam only.
  Opt-in path (`GHOZTTY_WINDOW_PRESENTER`); no new steady cost.
- **5ea62d900e (T3150).** Area M's item. Read for the GUI-thread cost only:
  `growList` (`PaneDesk.zig:366-368`) is a `resize` that keeps capacity, and
  `fitGlowBuffers` (`:3498-3502`) runs where the desk's own buffers are
  fitted, on a window size change. By design the glow buffers now hold up to
  one pane's glow at the window's size until the next size change.
- **d4305525b7, 3e8433f933 (T4074, T4330).** `commit_coherence` is called
  from `writePose`, `panePlace`, the band placement, `deskUpload` and every
  `commit` in `chrome_comp.zig`, and from the drag thread's tick. Each call
  starts with `enabled()` (`commit_coherence.zig:238-251`), which reads the
  environment once and then returns a cached bool; off by default. The cache
  is an unsynchronized static read from the GUI thread and the drag thread;
  both write the same value. No cost when off.
- **fe3175c1ce (T4294).** Off by default
  (`dividerGutterVisualOn`, `Window.zig:21328-21333`) and flat style only.
  Recorded for the day the knob flips: `placeDragGutter` (`:21348-21371`)
  calls `renderDragGutter` (`:21386-21420`), which for each call allocates a
  `w*h` buffer, creates a memory DC and a DIB section, runs the whole of
  `paintDividers` into it, copies it out and frees all three, then
  `gutterUpload` draws and commits. If that is per drag step, a cached DIB
  keyed on the gutter's size would remove the allocations. No id while it is
  off.
- **f93251dd23 (T4274).** `bannerLayoutInset` now calls
  `overlay.setHidden(self.bannerHidden(), false)` on every layout pass
  (`Surface.zig:2961`); not traced into `BannerOverlay` (area W). Its other
  hunk is a trigger of PA-R44.

## New findings

### PA-R43: a pane tab behind the one on show never shrinks its swap chain or drops its spare presenter slot, because it is hidden without being told its window is hidden

- **Priority:** P3 (fold into T4221, which is P2 and owns the same release).
  **Confidence:** high for the mechanism (read at HEAD), medium for the
  size: the buffer count and the pane size are *computed*, and what DXGI
  really commits for them was measured by T3091 for the tab-switch case, not
  for this one. **From:** bcac188316 (T4303) and the hero and zoom branches
  that follow it.
- **Where:** `src/apprt/win32/Window.zig:15925-15938` (`placeTabs`), `:9932`
  (hero mode), `:10620-10624` (a zoomed place); `src/apprt/win32/PaneView.zig:310-319`,
  `:363-366`; `src/renderer/OpenGL.zig:1851-1856`, `:1989-1996`;
  `src/renderer/generic.zig:1414`, `:1543-1552`;
  `src/renderer/gl_comp_present.zig:819` (`buffer_count = 2`), `:1092-1105`.

  ```zig
  view.setVisible(false);
  if (view.hwnd()) |h| self.placeLeaf(hdwp, view, h, winRect(rect), false);
  ```

  ```zig
  if (pane_tabs.isInactive(entry.view)) entry.view.setVisible(false) else entry.view.hideReleasing();
  ```

- **Mechanism:** a stashed pane, a pane behind a zoom and a pane of a
  background window tab are hidden through `hideReleasing` or
  `setWindowHidden(true)` first, so `releaseHiddenTargetsNow` says yes and
  the hidden release frees the targets, the atlas copies and the shared
  texture and shrinks the swap chain to 1x1 (T3091) or drops the spare slot
  (T3092). A pane tab behind another gets `setVisible(false)` alone:
  - at the hide, `releaseFrameResources(.hidden)` asks
    `releaseHiddenTargetsNow`, which returns `windowHidden()` = false, so
    nothing is released;
  - three seconds after its last draw the idle timer releases the targets
    and atlas copies with reason `.idle`, which calls
    `hiddenTargetsReleased(false)`: the shared texture goes, the swap chain
    does not shrink;
  - when the whole window is later hidden (another window tab, minimized,
    covered, the display asleep), `showTabIndex` and `setActiveTabVisible`
    do set `window_hidden` and call `setVisible(false)` on it, but
    `Surface.setVisible` forwards changes only (`Surface.zig:2124`), the
    renderer hears nothing, and no release runs. This is exactly T4221's
    idle-first case, reached by every inactive pane tab every time.
  The stated reason for skipping the release (`Window.zig:15920-15924`,
  "it keeps its renderer, so the switch shows a frame at once") does not
  hold past three seconds: the idle release has freed the targets by then,
  and the first frame back is the full redraw T3141 timed. What the swap
  chain keeps is only the last picture, which a shrunk flip-model chain also
  keeps on screen until the next Present (`gl_comp_present.zig:1084-1091`).
- **Cost:** *computed*: two swap-chain buffers of the place's size per
  inactive pane tab, held for as long as it stays behind: 2 x 1400 x 860 x 4
  = 9.6 MB for a tab in a full 1400x900 window, about 66 MB at 4K
  maximized. On the opt-in window presenter path, one spare pane-sized slot
  texture instead. Not counted: a tab added behind (`+split --tab` without
  `--focus`) that has never drawn; whether its chain is already at the
  place's size was not traced.
- **Fix:** hide an inactive tab the way a stashed pane is hidden
  (`hideReleasing`) in `placeTabs`, the hero branch and the zoom branch.
  `Surface.setVisible(true)` already clears `window_hidden` when the tab
  comes on show. If the first three seconds of an instant switch-back are
  wanted, do the T4221 fix instead (let the idle-first return in
  `releaseFramesNow` still run the hidden half when the pane is hidden) and
  set `window_hidden` for an inactive tab so it qualifies.
- **Risk:** the switch then pays one `ResizeBuffers` each way for a tab
  that drew in the last three seconds (PA-R39's unmeasured cost), and T4220
  (no blank frame on a tab switch with the shrink on) is still blocked on a
  night film; the same proof covers this.
- **Duplicate elsewhere:** area M may report the same memory from its side.
  T4221 is the task to extend.

### PA-R44: with pane headers on (the default), a retitle of any pane on show, and every banner set, repaints every header of the window outside the paint cycle; on the compositor the pass covers and uploads one box around all of them, up to four times a second per window, in a covered or display-asleep window too

- **Priority:** P2. **Confidence:** high for the sequence (read at HEAD),
  medium for the size: it depends on the layout (below), on whether the
  compositor desk is live, and on what the desk paint ahead of the headers
  costs, which was not traced. **From:** 842fe0eb92 (T4273), 9250a42d7f
  (T4275), f93251dd23 (T4274). Before them, by the comment that still stands
  at `Window.zig:23266-23268`, "a spinner in a pane on show costs nothing
  here".
- **Where:** `src/apprt/win32/Window.zig:23260-23265` (`onPaneTitleChanged`
  -> `notePaneHeaderStale`), `:19364-19374`, `:3859-3862` (the coalesced
  sync runs the repaint), `:7396-7412` (`repaintRearrangeHeaders`),
  `:15988-16013` (`paintMovedBands`), `:18255-18280` (`overlayPass`),
  `:18294-18308` (`rearrangeHeadersBox`), `:2231-2284` (`paintAlphaCorrect`);
  `src/apprt/win32/chrome_comp.zig:599-626` (`prefill`, `merge`),
  `:1981-2019` (`ovlUpload`); `src/apprt/win32/Surface.zig:2909-2910`
  (`setPaneBanner`); `src/config/Config.zig:3433`
  (`@"macos-pane-header": bool = true`).

  ```zig
  if (self.pane_header_stale) {
      self.pane_header_stale = false;
      if (self.headerStyle() == .pane) self.repaintRearrangeHeaders();
  }
  ```

  ```zig
  if (self.overlayRoute())
      self.overlayPass(hdc, self.rearrangeHeadersBox(), paintRearrangeHeaders)
  ```

  ```zig
  self.clean = false;
  self.dirty = unite(self.dirty, r);
  ```

- **Mechanism:**
  1. A pane's header shows its title. A retitle that would change what the
     header reads (`header_text_painted` memo) sets `pane_header_stale` and
     schedules the sidebar sync, which fires at most every
     `SIDEBAR_SYNC_MS` = 250 ms (`:468`). An agent's spinner changes the
     title about ten times a second (the code's own figure, `:23262`), so a
     window with one such pane on show runs the pass four times a second.
  2. The pass is not per pane. `repaintRearrangeHeaders` takes a `GetDC`
     with no clip and, in the elevated style, runs `paintMovedBands`: the
     desk paint (`paintDividers` -> `paintPaneDesk`), then every header,
     then the stack strips.
  3. On the compositor route the headers go through `overlayPass` with
     `rearrangeHeadersBox()` as the clip: the union of every pane's header
     band. `prefill`, the GDI paint and `merge` each walk that whole box,
     and `merge` marks the whole box dirty, so `ovlUpload` draws the box to
     the overlay surface and commits. For panes in one row the box is one
     header-high strip. For two or more rows it spans from the top row's
     header to the bottom row's, most of the desk.
  4. On a translucent window, `paintAlphaCorrect` first creates a 32-bit DIB
     the size of the DC's clip box (the client area, since nothing narrowed
     it), fills it, resolves it and alpha-blends it back, per pass.
  5. Nothing gates it on the window being seen. `notePaneHeaderStale` skips
     a pane whose own HWND is hidden (`:19366`), but a covered window's and
     a display-asleep window's panes keep their HWNDs visible
     (`applyOcclusion` tells the renderers, it does not hide windows), so
     the pass runs all night in every window that has a spinning pane.
  6. `Surface.setPaneBanner` calls `repaintRearrangeHeaders` directly, not
     coalesced, whenever the header is on (`:2909-2910`), so each
     `+set-banner` is one more whole pass even when the banner is hidden
     under the header and nothing visible changed but the dot.
  7. Each pass ends in at least one chrome commit, which re-arms the idle
     trim (PA-R36) and takes the device lock the panes' presents share
     (PA-R25).
- **Cost:**
  - *Computed*: per pass on the compositor, three walks of the union box
    plus one upload of it. A 2x2 grid in a 1400x900 window: the box is
    about 1400 x 460 px = 2.6 MB, so about 10 MB/s of upload and about
    30 MB/s of CPU-side pixel walks at four passes a second, per window
    with a spinning title, for as long as it spins. One row of panes:
    about 0.16 MB per pass.
  - *Not traced*: the desk paint that precedes the headers in the same
    pass. `PaneDesk` caches; whether a pass with nothing moved returns early
    was not read.
  - *Inferred*: twenty windows of agent panes (the scenario T3761 was
    written for) run eighty such passes a second on the one GUI thread,
    in use or not.
- **Fix:** (a) repaint only what is stale: keep the stale panes (or their
  united bands) instead of one bool and pass that as `overlayPass`'s clip,
  and skip the desk paint when no layout moved; (b) do not run the pass
  while `self.occluded` (leave `pane_header_stale` set and run it from
  `applyOcclusion`'s reveal, as `landHeldTitle` does for the caption);
  (c) route `setPaneBanner` through `notePaneHeaderStale` so it is
  coalesced and memoized like a retitle. Optionally hold the header's text
  to the Mac's cadence if the Mac header drops a leading spinner glyph (not
  checked).
- **Risk:** (a) the elevated style's bands share rounded corners with the
  desk (the comment at `:7399-7401`), so a per-pane clip must include the
  corner pixels; `overlayPass` already prefills from the desk under the
  clip, which is what makes a narrow clip safe there. (b) is the same
  pattern as T2912.
- **Duplicate elsewhere:** very likely area W this round (the lines are
  `Window.zig` chrome paint); it is listed here for the upload, the commit
  and the device lock. PA-R35 is the same "one box over several small
  bands" shape on the lights layer, and a shared fix (upload a rect list)
  would serve both.

The next free id is PA-R45.

## Checked and found clean

| Checked | Result |
|---|---|
| T3298: `.visible` after a hide with the flag set | Direct notify, forced frame, `renderCallback` clears before reading. No frozen pane. |
| T3298: pace hold, then hidden before the timer | Timer returns at the hidden check; flag stays for the `.visible` frame. |
| T3298: every non-output waker | `kickRenderer`, `wakeRenderer` (T3092 owed drop), the trim (`Thread.zig:743`), the blink (`:1241`), `Surface.queueRender` after a message: all notify directly, none through `wake_coalesce.request`. |
| T3298 and T3092's `hiddenWake` | The presenter's `sync` wakes the hidden renderer itself; it never depended on an output wakeup. |
| `commit_coherence` with the knob off | One cached-bool test per pose write and per commit. |
| `WindowPresenter.reparent` (T3195) | One `SetParent` and one `sync` per workspace switch; no context or link rebuild. |
| `growList` / `fitGlowBuffers` (T3150) | No allocation on a focus move; fitted on a window size change. |
| T4294's gutter visual | Off by default; no call reaches `gutterUpload` without the knob. |
| `onInputDesktop` TTL cache (T3274) | One query a second at most, from paints that ask; invalidated on a session change. |
| A pane-tab switch and PA-R39 | The outgoing tab is not shrunk, so the switch itself adds no `ResizeBuffers` pair. |
| `syncPace` over a place's hidden tabs | Each terminal forwards changes only; one wakeup per pace change per hidden tab. |
| Renderer files with no diff | `generic.zig`, `OpenGL.zig`, `gl_comp_present.zig`, `gl_window_presenter.zig`, `opengl/Target.zig`, `storage_trim.zig`, `gl_pixel_format.zig`, `resize_burst.zig`, `busy_light.zig`: cited lines read where the table says re-read. |

## Not covered

- Nothing was measured. PA-R43's held bytes, PA-R44's pass time (and the
  desk paint inside it), PA-R41's per-line time, PA-R42's wakeups, PA-R20 at
  4K, PA-R39's and PA-R40's sizes, PA-R38's frequency, PA-R30's held size,
  PA-R25's lock wait and PA-R35's CPU share all still need a box.
- **`Window.zig`'s diff was not read in full** (about 2,600 lines). Not
  read: the pane header's own paint (`paintRearrangeHeader` and the tab
  strip in it, about 700 new lines), the header drop slot and its
  `HEADER_SLOT_TIMER_ID` animation, the pane-drag undo (`MoveUndo.zig`), the
  header menu, the vacated-header and divider-drag viewer work (T4295,
  T4300, T4332, T4345), `grip_frame_hold.zig` (T3973, off by default) and
  the `releaseFrameHold` changes beyond their comments. These are area W's
  and V's; a renderer-facing cost inside them would have been missed here.
- `BannerOverlay.setHidden` (T4274) on every layout pass; `ViewerPane.zig`,
  `viewer_comp.zig`, `webview2_iface.zig`, `gdiplus_decode.zig` (area V);
  `IpcServer.zig`, `ipc_*.zig`, `agent/*.zig`, `termio/Remote.zig` beyond
  its wakeup effect (areas I and C).
- Whether the Mac header shows the raw title (PA-R44's optional fix).
- Ids audit-8 held as fixed (R01, R02, R04..R08, R11, R12, R14..R17) were
  not traced again; R15 and R16 were read at their lines.
- macOS and GTK behaviour of the shared `Thread.zig` change (T4348 asks the
  Mac seat).
- T4229's, T4230's and T4220's films.

## Summary

Counts over the 42 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 20 | 2 (R09, R10) | 18 | 4 (R13, R20, R25, R30) | 0 | 2 (R43, R44) |

- **fixed (all rounds):** 20 (R01, R02, R04, R05, R06, R07, R08, R09, R10,
  R11, R12, R14, R15, R16, R17, R18, R19, R21, R22, R23). **New this
  round:** R23 (0c8c9ee8ec, T3298).
- **incomplete:** 2 of those 20 (R09: the idle-first pane, T4221, now also
  every pane tab behind another; R10: the per-context remainder, on PA-R03's
  T4064 and T4066)
- **still open:** 18 (R03, R24, R26, R27, R28, R29, R31, R32, R33, R34, R35,
  R36, R37, R38, R39, R40, R41, R42). R24 has a new shape after T3298; R36
  is fed by one more steady committer (PA-R44).
- **changed:** 4 (R13, R20, R25, R30, all as audit-11)
- **wrong:** 0
- **new:** 2 (R43 P3: a pane tab behind another keeps its full swap chain,
  two pane-sized buffers, because it is hidden without the hidden release;
  R44 P2: with pane headers on, a spinning title or a banner set repaints
  and uploads one box around every header, up to four times a second per
  window, seen or not)

Fixed (all rounds) 20 / of which incomplete 2 / Still open 18 / Changed 4 /
Wrong 0 / New 2.

Line references in open tasks that moved:

- T3299 (PA-R24): the return is still `Thread.zig:828-831`; the clear it
  names is now `:969`, inside `renderCallback`.
- T4258 (PA-R42): `Thread.zig:1113-1117` is `:1125-1127`; `:1225-1238` is
  `:1235-1248`; `:910-932` is `:912-934`; `:973` is `:983`.
- T4234 (PA-R38): `Thread.zig:955-958` is `:957-960`.
- T4123 (PA-R30): `Thread.zig:732-745` holds.
- T3862, T3863 (PA-R26, PA-R27): `Window.zig:29182-29213`, `:11744-11750`,
  `:5566-5578`, `:5627`; `Surface.zig:2134`; `src/Surface.zig:4891-4899`;
  `App.zig:386`.
- T4186, T4187 (PA-R35, PA-R36): `Window.zig:11757-11776`, `:18091-18109`,
  `:20976-20982`, `:28407-28410`; `chrome_comp.zig:1819`, `:1828-1844`.
- T4212 (PA-R37): `Surface.zig:6462`, `:6586`, `:7722`.
- T4124 (PA-R31), T4127 (PA-R32): `Surface.zig` snapshot cites are
  `:3322-3344`; the pixel-format call is `:2026-2033`.
- T4231 (PA-R40): `Window.zig:25576`, the spin `:25609-25617`.
- T4221 (PA-R09): `Window.zig` `showTabIndex` is `:5627`,
  `setActiveTabVisible` `:5534-5541`.

Tracker corrections this implies: file PA-R44 as a P2 task (check area W's
file for the same lines first); add PA-R43 to T4221 or file it P3 with T4221
as a dep; update T3299's title and Summary to the post-T3298 shape; T4123
still needs the retitle audits 10 and 11 asked for; fix the stale comment at
`wake_coalesce.zig:61-62` with T3299. Outside the PA-R ids: T3274 is `done`
with `commits: []` although f039770139 carries its id.

Open P0/P1 in this area: none. PA-R44 is the one new item a user's box pays
for all day; PA-R35 (T4186) and T4221 (now with PA-R43) remain the open
items with the largest known or computable size.
