# Audit-13, area R: renderer and GPU (T4356)

- **Area:** R, renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig` and the `window_*.zig` files it
  was split into, `WindowPresenter.zig`, `chrome_comp.zig` for its use of
  the shared device, `App.zig` / `app_lifecycle.zig` and `display_state.zig`
  for the display-asleep hide, `PaneView.zig`, `pane_tabs.zig`,
  `commit_coherence.zig`, and this round `window_pane_header.zig`,
  `window_pane_header_cmds.zig`, `header_drop_slot.zig`, `MoveUndo.zig`,
  `comp_stale_drop.zig`, `gl_comp_pool.zig` and `pane_floor.zig`)
- **Date:** 2026-12-21
- **Audit: audit-13, a re-audit of `../audit-12/R-findings.md`**
  (PA-R01..PA-R44)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2)
- **Input:** `../audit-12/R-findings.md`, `../audit-12.md`, `../README.md`,
  the task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-12; every cost is *quoted* (from a commit or
task), *computed* (from the code) or *inferred*, and says which.

## Method

1. `git log --oneline b48f1993f2..4f4797eecd` (393 commits) and
   `git diff --stat` over `src/renderer`, `src/termio`, `src/Surface.zig` and
   `src/apprt/win32`.
2. Read in full: the diffs of `renderer/OpenGL.zig`,
   `renderer/gl_comp_present.zig`, `renderer/wake_coalesce.zig`,
   `termio/Termio.zig`, `src/Surface.zig`, `apprt/win32/Surface.zig` and
   `apprt/win32/chrome_comp.zig`; the new files
   `renderer/comp_stale_drop.zig`, `renderer/gl_comp_pool.zig`,
   `apprt/win32/pane_floor.zig` and the cache half of
   `apprt/win32/gl_pixel_format.zig`.
3. **`Window.zig` and `App.zig` were split in this range** (`Window.zig` is
   3,487 lines at HEAD; it was about 29,000). A diff of them is not readable,
   so every function audit-12 cited was found again by name in the
   `window_*.zig` / `app_*.zig` files and read at HEAD. Every `Window.zig`
   and `App.zig` line cite in audit-12 and in the open tasks is dead; the
   table below gives the new file and line.
4. The special brief: `window_pane_header.zig` (`paintRearrangeHeaders`,
   `paintRearrangeHeader`, `paintPaneHeaderContent`, `paintPaneHeaderTabs`,
   `paintPaneHeaderInfo`) was read in full; so were the header drop slot in
   `window_pane_header_cmds.zig:696-870` with its timer case
   (`window_wndproc.zig:571-574`) and its caller
   (`window_rearrange_drag.zig:331-352`), `MoveUndo.zig` (all 624 lines) and
   its callers, and `paintPaneDesk` (`window_desk_paint.zig:47-388`), which
   audit-12 left untraced inside PA-R44.
5. For each PA-R id: its task file's front matter (`status:`, `commits:`).
6. Every id that is not closed had at least one cited line re-read at HEAD.
   `renderer/Thread.zig`, `generic.zig`, `storage_trim.zig`,
   `opengl/Target.zig`, `gl_window_presenter.zig` and
   `apprt/win32/WindowPresenter.zig` have no diff in the range, so audit-12's
   line numbers hold there.
7. New findings only from area code changed since b48f1993f2, from the three
   places audit-12 named as not covered, and from what a fix commit left
   behind.

Confidence per row: **high** = cited lines read at HEAD and the mechanism
traced; **medium** = lines read, but a runtime fact (driver, DWM, message
order, a default) decides the size. Ids audit-8 already had as fixed were not
traced again line by line.

## What moved since audit-12

393 commits. One closes a PA-R id (R32), one fixes the regression audit-12's
area C found in R23's fix, and several change what a pane's presenter or the
chrome device does.

| Commit | Task | PA id | What |
|---|---|---|---|
| e48b45e551 | T4349 | C35 (R23's regression) | the two GUI-thread pushes (`.visible`, `.pace`) and the three termio resize pushes wake the renderer before blocking on a full mailbox; the cursor-blink reset wakes it once the mailbox is half full |
| 98a7284c34 | T4506 | R32 | the pane pixel format is picked once per GL implementation and re-checked with one `DescribePixelFormat` per pane open |
| 3a40a42a69, 8742edb6f0 | T4506 | reaches R28, R25 | each pooled D3D11 device takes at most 5 GL interop opens (was: until the driver refused, 15 on NVIDIA); a full device is skipped without asking the driver; the pool holds up to 24 devices (was 8) |
| f7c2217d3b | T4511 | none | a composition frame whose pane was resized while it waited for its swap-chain slot can be dropped at the resize; behind `GHOZTTY_RESIZE_STALE_DROP=1`, off |
| 0170a22738 | T4388 | reaches R44 | an overlay pass whose clip bounds its painters paints over the clip alone; the overlay tracks where it holds ink; the row loops run 8 pixels at a time |
| e8592e67d9 | T4418 | none | windows open without a redirection surface by default (`GHOZTTY_COMP_NOREDIR`, now default on) |
| 456b034c2e | T4436 | none | each tree pane's child window gets a composition target and a one-pixel floor visual, rooted only while a divider drag is live |
| 54914474b6 | T4366 | none; PA-R46 below | a pane's background fills (the uncovered strips, the erase before a first frame) paint the glass sheet instead of the flat config colour |
| the 2026-12-18 default flip, bd16f8bb4d, f21a8a7f28 | T4294, T4440, T4438 | none; PA-R47 below | a dragged divider's gutter (flat) or accent bar (elevated) goes up as its own visual on every drag move; on by default now |
| b3f2d2a993 | T4427 | reaches R44 | the flat style's pane headers are pixels of the flat desk visual (`flatPass`) |
| ac597a0ad9, 2a6024b038 | T4368, T4425 | touches R29/R33's path | `Host.epoch` replaces `Host.rebuilds` as the identity a pane visual records; a single-window workspace switch no longer leaks a viewer's GPU surfaces. Opt-in path |
| bec0f1ed30, fb169e1613, a1c8d94ef0, 59dda97c50 | T4229, T4389 | reaches R40 | a held grow's first step guards a 6 ms span; an opening hold and a high aim exist behind knobs, both off |
| 7b54c883ae | T4315 | none; PA-R45 below | the header drop slot and its 16 ms clock (in range of audit-12, not read then) |
| f9e01d73f5, 77a388c73b | T4317, T4321 | none | pane-drag undo (`MoveUndo.zig`); clean, below |

Measurement-only or tracker-only in the area: db7afff0e5 (T4511's trace),
85abea3462 (T4520: a log entry and a task edit, no code).

Where audit-12's cites are now:

- `renderer/Thread.zig`, `generic.zig`: unchanged, every audit-12 line holds.
- `renderer/OpenGL.zig`: +5 below `:143`, +6 below `:854`, +9 below `:1645`,
  +32 below `:1749`. `driver_faults` `:291-292`, `:309-312`; the snapshot
  frees `:1102-1107`; the storage trim `:1517-1523`, `:1576-1581`;
  `compBegin` `:1719-1760`, `compStaleDrop` `:1765-1779`;
  `releaseHiddenTargetsNow` `:1883-1888`; `hiddenTargetsReleased`
  `:2011-2041`; the T2977 copy `:2052-2062`; the window-presenter draw
  `:2120-2127`; the thumbnail buffers `:2300-2318`, `:2345-2352`.
- `renderer/gl_comp_present.zig`: +15 below `:127`, +21 below `:810`, +25
  below `:1274`. The device rule comment `:455-462`, `DeviceCache`
  `:463-529` (`pool_max` `:467`, `acquireAt` `:486-520`), `nextPoolIndex`
  `:535-539`, `buffer_count = 2` `:840`, `shrinkSwap` `:1115-1127`, `begin`
  `:1161`, the latency wait `:1168-1169`.
- `apprt/win32/Surface.zig`: `resize_wake` `:343`; the pixel-format call
  `:2062`; `setVisible` `:2140`, `setPace` `:2164`; `setPaneBanner`
  `:2931-2975` (the header repaint `:2949-2950`); `bannerLayoutInset`
  `:2991` (the `setHidden` `:3001`); `heroSnapTick` `:3170`
  (`snap_repeating = true` `:3179`), `windowMinimized` `:3195`,
  `heroSnapPublish` `:3318` (`keepLandingBuffer` `:3351`), `releaseSnapshot`
  `:3362`; `fillUncoveredStrips` `:6092-6117`, `paintBackgroundRect`
  `:6133-6142`, `paintGlassRect` `:6148-6182`, `handleResize` `:6185`; the
  `keyModeSnapshot` call `:6570`, `keyModeSnapshot` `:7830`.
- `src/Surface.zig`: `occlusionCallback` `:4878-4889`, `paceCallback`
  `:4894-4905`.
- What was `Window.zig`:
  - `window_tab_close.zig`: `setTabSurfacesVisible` `:131`,
    `setActiveTabVisible` `:442-449`, `applyView` `:462-466`, `syncPace`
    `:474-486`, `applyOcclusion` `:488-505`, `refreshOcclusion` `:514-520`,
    `showTabIndex` `:535`.
  - `window_overlays.zig`: `inUse` `:772-775`, `inUseChanged` `:779-785`,
    `busyLightTick` `:792-815` (the clip to `lightBounds()` `:805-808`).
  - `window_desk_paint.zig`: `paintPaneDesk` `:47-388`, `lightsSinkUpload`
    `:730-748`, `overlayRoute` `:885-888`, `overlayPass` `:896-925`,
    `rearrangeHeadersBox` `:998-1012`, `syncGlassBackdrops` `:1064`.
  - `window_rearrange_drag.zig`: `repaintRearrangeHeaders` `:608-635`,
    `endRearrangeDrag` `:639`.
  - `window_gutters_strips.zig`: `paintMovedBands` `:93-126`.
  - `window_pane_header.zig`: `paintRearrangeHeaders` `:230-254`,
    `paintRearrangeHeader` `:327-457`.
  - `window_pane_header_cmds.zig`: `notePaneHeaderStale` `:561-571`,
    `measureHeaderTabTitle` `:678-694`, `noteHeaderSlot` `:762-813`,
    `armHeaderSlotClock` `:815-819`, `headerSlotTick` `:823-849`,
    `clearHeaderSlots` `:853-858`.
  - `window_pane_sidebar.zig`: `scheduleSidebarSync` `:81-89`, the coalesced
    header repaint `:112-115`.
  - `window_titles.zig`: `onPaneTitleChanged` `:678-684`.
  - `window_hero.zig`: `heroSnapTick` `:593-610`; the hero-mode tab hide
    `:809`. `window_layout.zig`: the zoom tab hide `:686-691`.
  - `window_stack_slide.zig`: `releaseIdleSnapshots` `:770-779`.
  - `window_divider_drag.zig`: `compDragMove` `:427`, `chromeIdleTrimTick`
    `:537-543`, the gutter in `preplaceDragVisuals` `:806-813`,
    `dividerGutterVisualOn` `:911-919`, `placeDragGutter` `:956-986`,
    `renderDragGutter` `:1005-1036`, `renderDragBar` `:1054-1077`.
  - `window_resize.zig`: `growLatchGuard` `:632-684` (the spin `:673-679`),
    `openingHold` `:726-757`.
  - `window_wndproc.zig`: the header-slot timer `:571-574`, the idle-trim
    timer `:599-600`, `WM_ACTIVATE` `:1390` (the `inUseChanged` call
    `:1421`).
  - Still in `Window.zig`: `HEADER_SLOT_TIMER_ID` `:1624`, `SIDEBAR_SYNC_MS`
    `:1626`, `pane_header_stale` `:2528`, `placeTabs` `:3314-3328`,
    `headerBandsDirty` `:3390-3406`.
- What was `App.zig`: `VISIBILITY_POLL_MS` is `App.zig:877`;
  `onDisplayState` `app_lifecycle.zig:419-429`, `nothingSeen` `:433-435`,
  `pollVisibility` `:440`.
- `apprt/win32/chrome_comp.zig`: `prefill` `:797`, `merge` `:812-823`,
  `IdleTrim` `:1362`, `commit` `:2004` (`armIdleTrim` after it `:2013`),
  `armIdleTrim` `:2024`, `idleTrimTick` `:2033-2050`, `ovlUpload` `:2186`,
  `lightsUpload` `:2374`, `gutterUpload` `:2739-2793`.
- `apprt/win32/PaneView.zig`: `setVisible` `:310-319`, `hideReleasing`
  `:363-366`, `setWindowHidden` `:370`.
- `src/config/Config.zig`: `macos-pane-style = .elevated` `:3400`,
  `macos-pane-glass = true` `:3417`, `macos-pane-header = true` `:3433`.

Task state at HEAD: T4349 is `done` with e48b45e551; T4358 `done` with
7382a2e908; T4229 `done` with bec0f1ed30 and e8592e67d9; T4506 `done` with
8742edb6f0. Still `todo` with `commits: []`: every task audit-12 listed as
todo, T4127 included (see the hygiene list: its fix landed under T4506),
plus T4353 (PA-R44), T4348, T4357 and T4389. T2979 stays `skipped`. T4220,
T4230, T4511 and T4520 are `blocked` on the night window.

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-8 | 8d2be0f7b. | T2967 closed |
| R02 | **fixed** (high) | as audit-8 | 29302f08c, 1cde0416f. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:555-562`, `:1444`; `generic.zig:513-576`, `:622-643` | Each pane still has its own context, programs and atlas copies. T4506 pulls the other way: panes are now spread over more devices (5 each), so one share group for all panes is further off. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** (high) | as audit-8 | 2cdc77abe. Its hidden-pane remainder is PA-R42. | T2970 closed |
| R05 | **fixed** (high) | as audit-8 | 5672c7165. | T2971 closed |
| R06 | **fixed** (high) | as audit-8 | 60ae989a0. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-8 | 396aac1db. | T2973 closed |
| R08 | **fixed** (high) | `OpenGL.zig:1517-1523`, `:1576-1581` | 6711c4e45, f2ae0f7506. | T2974 closed |
| R09 | **fixed (incomplete)** (high) | `generic.zig:1592-1606`; `OpenGL.zig:1883-1888` (re-read), `:2011-2041`; `gl_comp_present.zig:1115-1127` (re-read) | No hunk touches the release. The idle-first pane and every pane tab behind another (PA-R43) still miss it. | T3091, T3092 done; T4221 todo, P2 |
| R10 | **fixed (incomplete)** (high for the code) | `generic.zig:2578-2588` | 12194a466d. File unchanged; the remainder is R03's. | T3110 done; rest on T4064, T4066 |
| R11 | **fixed** for the composition path (high) | `OpenGL.zig:2052-2062` | face99a07e. T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-8 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement, as audit-9 (high for the code) | `generic.zig` glide backdrop code, unchanged | No hunk in it. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-8 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2062` (re-read) | 69b5de77f6. Its side effect R32 is fixed this round. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/window_hero.zig:593-610` (re-read: the heartbeat returns for an occluded or minimized window) | d7f9df951c. | T2982 closed |
| R17 | **fixed** (high) | as audit-8 | d6732bc4da. | T2983 closed |
| R18 | **fixed** (high) | `storage_trim.zig:156-166`, `:188-194`; `generic.zig:2373` | f2ae0f7506. Files unchanged. | T3096 done; T4223 todo |
| R19 | **fixed** (high) | `generic.zig:2502-2527` | 7c98db7b80. | T3098 done |
| R20 | **changed**: measured and closed by decision, as audit-11 (high for the code, the size is *quoted*) | `generic.zig:2386-2402`, `:2600-2602` | 258f9f9123 (T3141). File unchanged. | T3141 done |
| R21 | **fixed** (high) | `renderer/opengl/Target.zig:34-42`, `:97-103` | e2ced74c0c. Files unchanged. | T3142 done |
| R22 | **fixed** (high) | `apprt/win32/Surface.zig:3179`, `:3351`, `:3362` (re-read); `window_stack_slide.zig:770-779` | a32359b6ee. | T3144 done |
| R23 | **fixed** (high) | `renderer/Thread.zig:834-839`, `:957-960`, `:864-869`, `:969` (unchanged; `:822-870` and `:950-972` re-read) | 0c8c9ee8ec (T3298). The freeze it caused (PA-C35) is fixed by e48b45e551 (T4349); reviewed below. | T3298 done; T4348 (mac check) todo |
| R24 | **changed**: smaller (high) | `renderer/Thread.zig:828-831`; `renderer/wake_coalesce.zig:87-92`; `termio/Termio.zig:1235-1239` | The wait-error return still leaves the flag set. Since T4349 the blink reset notifies directly once the mailbox holds 32 messages, and a wakeup of a visible pane goes on to build a frame and clear the flag (`Thread.zig:969`). So output wakes that renderer again after at most 32 resets = about 16 s of output (*computed*: one reset per 500 ms), sooner if a blink or pace timer runs. It was "never" before. The one-line fix is unchanged. | T3299 todo, P3; title and Summary still cite the pre-T3298 lines |
| R25 | **changed**: both ways since audit-12 (medium) | `gl_comp_present.zig:455-462`, `:1117`, `:1168-1169` | Smaller: at most 5 panes share device 0 with the chrome now (T4506), not 15, so fewer presents take the lock the GUI-thread chrome draws take. Larger, as audit-12: PA-R44's uploads are still there, and PA-R45 and PA-R47 add GUI-thread uploads on the same device during drags. Still untimed. | T3300 todo, P3 |
| R26 | **still open** (high) | `window_wndproc.zig:1390`, `:1421` (`WM_ACTIVATE` -> `inUseChanged`); `window_overlays.zig:779-785`; `window_tab_close.zig:474-486`; `apprt/win32/Surface.zig:2164`; `src/Surface.zig:4894-4905`; `renderer/Thread.zig:497` (re-read) | Same code in new files. The pace push is now `pushNotified` (T4349); the forced frame is as before. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `window_tab_close.zig:483-485` (active tab only), `:535`; the only callers of `syncPace` are `window_tab_close.zig:465` and `window_overlays.zig:784` (grep, re-read); `App.zig:877` | Unchanged. | T3863 todo, P3; re-cite |
| R28 | **changed**: the refused open is fixed, the held devices are more (high mechanism, medium size) | `renderer/gl_comp_present.zig:463-529` (`pool_max = 24` `:467`; nothing but a removed device drops an entry, `:498-499`, `:519-529`), `:136-142` (`openPooled`), `:791-805`; `renderer/gl_comp_pool.zig:26`, `:47-57` | 8742edb6f0 (T4506). A pane past a full device no longer asks the driver and collects a refusal: `tryReserve` says no first. But a device is now full at 5 panes, not 15, so the 6th, 11th, 16th ... pane each create a D3D11 device that lives for the process. A user with 6 to 15 panes held one pooled device before and holds two or three now; nothing releases one when its panes close. Size per device not measured; T4181 quotes about 10 MB of dedicated GPU memory for the chrome's device with its DirectComposition device (*quoted*, a different device, so *inferred* here). | T3864 todo, P3; title's second half is fixed, its first half grew |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2120-2127` (re-read); `WindowPresenter.zig` `composed` `:315-319` | Unchanged; opt-in path. | T3865 todo, P3 |
| R30 | **changed**: smaller, as audit-10 (high mechanism) | `renderer/Thread.zig:732-745`; `generic.zig:2355-2382`; `OpenGL.zig:1576-1581` | Unchanged. | T4123 todo, P2; still carries the pre-T3096 title |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2300-2318`, `:2345-2352`, the only frees at `:1102-1107` (re-read) | Unchanged but for the shift. | T4124 todo, P2 |
| R32 | **fixed** (high) | `apprt/win32/gl_pixel_format.zig:135-158` (`chooseCached`); `apprt/win32/Surface.zig:2062` | 98a7284c34 (T4506). The first pane per GL implementation runs the full pick; every later pane does one `DescribePixelFormat` on the remembered format and reuses it. *Quoted*: "one driver call instead of about 600". An implementation with no `DescribePixelFormat` still takes the full pick each time (a standalone fallback). | T4127 is still `todo` with `commits: []`: close it on 98a7284c34 |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:392`, `:404-407` | File unchanged; opt-in path. | T4128 todo, P3 |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:291-292`, `:309-312` (re-read) | Unchanged. T4506's cap makes the GPU reset that sets this off rarer (*quoted*: 4 of 5 runs crashing to none in twenty at 40 windows). | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | `window_overlays.zig:805-808` (the pass clips to `lightBounds()`, one box), `window_desk_paint.zig:730-748` (`lightsSinkUpload`) (re-read) | Same code in new files. | T4186 todo, P2; re-cite |
| R36 | **still open** (high sequence, medium trim cost) | `chrome_comp.zig:2013` (`armIdleTrim` after every commit), `:2024`, `:2033-2050`; `window_divider_drag.zig:537-543`; `window_wndproc.zig:599-600` (re-read) | Same code. PA-R44's four commits a second per spinning window still keep the trim from its quiet spell. | T4187 todo, P3; re-cite |
| R37 | **still open** (high for the cycle count) | `apprt/win32/Surface.zig:6570`, `:7830` (re-read) | Unchanged at moved lines. | T4212 todo, P3; re-cite |
| R38 | **still open** (high mechanism) | `renderer/generic.zig:2058`; `renderer/Thread.zig:957-960` | Unchanged. | T4234 todo, P3 |
| R39 | **still open** (high that the calls happen, low for their size) | `renderer/generic.zig:1395-1414`, `:1650`; `OpenGL.zig:2025-2027`; `gl_comp_present.zig:1117`, `:1168-1169` | Unchanged. | T4235 todo, P3 |
| R40 | **still open**, the first step a little larger (high for the spin and its bounds) | `window_resize.zig:632-684` (`growLatchGuard`), the spin `:673-679` (re-read); `resize_burst.zig:118`, `:134`, `:139-142`, `:216-229` | The spin is as before, bounded by one compose period. Since bec0f1ed30 (T4229) a drag's first step guards at least 6 ms (`frame_span_first_us`), not the 3 ms default, so its wait lands differently; the bound is the same. Two more spins exist behind knobs that are off: `openingHold` (`:726-757`, up to two compose periods on three steps) and the high aim (T4389). | T4231 todo, P2; re-cite |
| R41 | **still open** (high for the lines and the sink) | `src/renderer/generic.zig:1653`, `:2365`, `:2397`; `src/main_ghostty.zig:438-491` | No file in it changed. | T4257 todo, P3 |
| R42 | **still open** (high mechanism) | `src/renderer/Thread.zig:1125-1127`, `:1208-1241`, `:426`, `:912-934`, `:665-667` | Unchanged. T4349 adds one more waker of a hidden pane, by design: a direct notify once per 32 blink resets, about every 16 s of hidden output (*computed*). | T4258 todo, P3 |
| R43 | **still open** (high mechanism) | `apprt/win32/Window.zig:3314-3328` (`placeTabs`, the bare `setVisible(false)` `:3325`), `window_hero.zig:809`, `window_layout.zig:686-691` (all re-read); `PaneView.zig:310-319`, `:363-366`; `OpenGL.zig:1883-1888`; `gl_comp_present.zig:840` | Same three sites, same code, in new files. | folded into T4221 (todo, P2); its note cites `Window.zig:15925-15938`, `:9932`, `:10620` |
| R44 | **still open**; the CPU side a little smaller (high sequence, medium size) | `window_titles.zig:678-684`; `window_pane_header_cmds.zig:561-571`; `window_pane_sidebar.zig:112-115`; `window_rearrange_drag.zig:608-635`; `window_gutters_strips.zig:93-126`; `window_desk_paint.zig:896-925`, `:998-1012`; `apprt/win32/Surface.zig:2949-2950` (all re-read) | No fix. 0170a22738 (T4388) touched the same pass for the resize case: `prefill` and `merge` now run 8 pixels a step, and the paint is held to the clip. For a retitle the clip is still the box round every header and the upload is still that box, so audit-12's sizes stand. The desk paint ahead of the headers, which audit-12 did not trace, is traced below: it runs in full on every pass. Nothing gates the pass on the window being seen. | T4353 todo, P2; cites `Window.zig:23260-23266` |

## Notes on individual items

### PA-R44: the desk paint inside the pass, traced

`paintMovedBands` (`window_gutters_strips.zig:93-126`) calls `paintDividers`,
which in the elevated style is `paintPaneDesk`
(`window_desk_paint.zig:47-388`). For a retitle with nothing moved, that
function still:

- builds every card, light and tucked-strip record, and builds and frees a
  stack grid to look for a lit gutter bar (`:216-217`, a heap build);
- reads the window's update region (`:241-246`);
- marks every header band dirty, moved or not: `headerBandsDirty`
  (`Window.zig:3390-3406`) returns every band on show now, so
  `desk_overlay.erase` (`window_desk_paint.zig:296-297`) clears every header
  row of the overlay before the headers are laid again;
- runs `syncTreeShadows`, `syncBladeRides`, `pane_desk.paint` (it has a
  memo; not read inside) and `syncGlassBackdrops`, which walks every pane of
  every tab and, for each pane on the grid, calls `GetWindowRect` and two
  `ScreenToClient` before its key test (`window_desk_paint.zig:1077-1118`).

So each of the four passes a second is a full desk prelude plus the header
box's erase, prefill, GDI paint, merge and upload. Audit-12's upload size is
right; the CPU side was under-described.

### PA-R28 and PA-R25: what the 5-pane cap changes

The cap fixes a crash (T4506, P1) and is not in question. Its cost side:

- Devices are created at 6, 11, 16 ... live panes instead of 16, 31 ...
  (`gl_comp_pool.zig:26`). A pane tries device 0 first, so slots freed by
  closed panes are refilled before a new device is made, but a device made
  once is kept for the process (`gl_comp_present.zig:443`, `:519-529`).
- Each pane open walks the pool from device 0: per full device one
  `acquireAt` (a mutex, `GetDeviceRemovedReason`, two `AddRef`) and two
  `Release` (`:791-805`). At 40 windows of two panes that is 16 such steps
  for the last pane; cheap (*computed*, no driver call).
- `opensCap()` reads `GHOZTTY_COMP_POOL_OPENS` from the environment with a
  page allocation on every pane open (`gl_comp_pool.zig:37-42`). Small; a
  read-once cache would match the other knobs.
- For PA-R25 it helps: the chrome draws on device 0, and only 5 panes
  present there now.

### PA-R24: self-healing since T4349

Traced: after a wait error the flag is set and output does not notify.
`Termio.processOutputLocked` still pushes `.reset_cursor_blink` every 500 ms
of output through `pushBestEffort`, which notifies directly when the push
returns a length of 32 or more (`wake_coalesce.zig:87-92`). That wakeup
drains the mailbox and, for a visible pane, falls through to
`renderCallback`, which clears the flag. The hazard is now a stall of up to
about 16 s of output, not a pane that never repaints.

## Fix-commit review

- **e48b45e551 (T4349, PA-C35).** Fixes the freeze as audit-12 described it.
  - `pushNotified` (`wake_coalesce.zig:99-103`) tries an instant push,
    notifies the renderer, then blocks. Used by `occlusionCallback` and
    `paceCallback` (`src/Surface.zig:4885-4887`, `:4900-4902`) and the three
    termio resize pushes (`Termio.zig:685`, `:710`, `:735`).
  - `pushBestEffort` (`:87-92`) keeps the one producer that never notified
    from filling the mailbox: with a renderer that drains on each wakeup the
    mailbox stays under half (its test asserts it).
  - New cost: one direct wakeup of a hidden pane per 32 resets, about every
    16 s of hidden output (*computed*). The wakeup drains and returns at the
    hidden check. Nothing per batch.
  - Left behind, by design: other GUI-thread pushes are still bare
    `.forever` with the notify after them: `.focus`
    (`src/Surface.zig:4920`), the config and font-grid pushes (`:2769`,
    `:3810`), the search pushes (`:2344-2405`), `.min_contrast` and
    `.pane_backdrop` (`apprt/win32/Surface.zig:7326`, `:7417`). They are
    safe only while no producer can fill the mailbox without notifying.
    That holds today (the blink reset was the only one). A second such
    producer would bring the freeze back at those sites; moving them to
    `pushNotified` would remove the dependency.
  - The two stale comments audit-12 named in `wake_coalesce.zig` are
    corrected (`:34-45`, `:72-74`).
- **98a7284c34, 3a40a42a69, 8742edb6f0 (T4506).** R32 fixed; R28 and R25
  above. `chooseCached` holds a process-wide mutex across the first full
  pick (`gl_pixel_format.zig:141-142`), so panes opening at once on several
  threads queue behind the first; that is the point of it.
- **f7c2217d3b (T4511).** Off by default (`comp_stale_drop.on()`,
  `comp_stale_drop.zig:38-46`, read once; the cache is an unsynchronized
  static written with the same value by every thread). With the knob off:
  one cached-bool test per frame in `compBegin` (`OpenGL.zig:1752`), no
  event is created (`Surface.zig:1084`) and `WM_SIZE` sets nothing
  (`:6230`). Recorded for the day the knob flips:
  - the renderer waits in `compStaleDrop` (`OpenGL.zig:1765-1779`) on the
    latency handle and the pane's resize event, up to 100 ms a round; the
    wait replaces the one in `Presenter.begin`, it does not add one;
  - a dropped frame has already been drawn into the pane's target, so each
    drop is one whole pane draw thrown away, at most one per present
    (`shouldDrop`, `comp_stale_drop.zig:63-65`). On a grow drag that is up
    to one extra frame build per step (*computed*);
  - a resize that does not outrun the frame loops back into the wait, which
    is correct (the event is auto-reset).
- **85abea3462 (T4520).** No code. Nothing to review.
- **0170a22738 (T4388).** The overlay's `inked` bounds
  (`chrome_comp.zig:650-656`) make an erase outside the ink free, and
  `overlayPassRects` (`:390-399`) keeps the moved-bands pass's paint to the
  header box. *Quoted*: about 3 ms of a grow step in Debug. It does not
  help PA-R44's retitle case, where the dirty area and the clip are the
  same box.
- **e8592e67d9 (T4418).** A window with no redirection surface shows only
  its visual tree. Read for renderer cost: none added per frame. It is why
  T4436's pane floor and T4427's flat header pass exist.
- **456b034c2e (T4436).** Per tree pane: one DirectComposition target on
  the pane's child window and one visual showing the window backstop's one
  pixel (`pane_floor.zig:129-150`); made when the pane joins the tree
  (`Surface.zig:2467-2471`), dropped when it leaves (`:2854-2858`), rooted
  only while a divider drag is live. No surface of its own, no per-frame
  work.
- **f9e01d73f5, 77a388c73b (T4317, T4321), `MoveUndo.zig`.** Clean for this
  area. A record is taken at the drop, not during the drag
  (`Window.zig:3259`, `window_rearrange_drag.zig:694-697`); it holds tab
  shapes by pane identity and keeps no pane, renderer, snapshot or GPU
  object alive. Applying one swaps trees, re-parents panes that changed
  window (`Window.adoptPane`), hides the tabs that are not on show through
  `setTabSurfacesVisible(t, false)` (which sets `window_hidden` first, so
  the hidden release runs, `window_tab_close.zig:131-141`) and lays each
  window out once. No timer, no repaint loop.

## New findings

### PA-R45: while a pane is dragged over another pane's header, the drop slot's 16 ms clock repaints every header of the window, and uploads the box round all of them, on every tick

- **Priority:** P3 (the fix is fix (a) of T4353; do them together).
  **Confidence:** high for the sequence (read at HEAD), medium for the size
  (same basis as PA-R44: layout and compositor state decide it). **From:**
  7b54c883ae (T4315).
- **Where:** `src/apprt/win32/window_pane_header_cmds.zig:762-813`
  (`noteHeaderSlot`), `:815-819` (`armHeaderSlotClock`), `:823-849`
  (`headerSlotTick`), `:853-858`; `src/apprt/win32/window_wndproc.zig:571-574`;
  `src/apprt/win32/window_rearrange_drag.zig:348`, `:608-635`;
  `src/apprt/win32/header_drop_slot.zig:36-39` (`slide_ms = 200`,
  `frame_ms = 16`).

  ```zig
  pub fn armHeaderSlotClock(self: *Window) void {
      const h = self.hwnd orelse return;
      _ = w32.SetTimer(h, HEADER_SLOT_TIMER_ID, header_drop_slot.frame_ms, null);
      self.repaintRearrangeHeaders();
  }
  ```

  ```zig
  if (!moving) if (self.hwnd) |h| {
      _ = w32.KillTimer(h, HEADER_SLOT_TIMER_ID);
  };
  self.repaintRearrangeHeaders();
  ```

- **Mechanism:**
  1. A drag over a header's tab strip opens a slot there; each change of
     the slot's index, and each slot that starts closing, re-arms a 16 ms
     timer and repaints at once.
  2. Each tick calls `repaintRearrangeHeaders`, which is not per header: in
     the elevated style (the default) it is the whole moved-bands pass of
     PA-R44: the desk paint's prelude, the erase of every header row, then
     prefill, GDI paint, merge and upload of the box round every header,
     and a chrome commit. Only one header's tab strip is moving.
  3. A slide lasts 200 ms, so each slot change is about 13 passes; a drag
     that crosses several tab boundaries chains them.
  4. Separately, `noteHeaderSlot` runs on every drag mouse move for every
     window the drag can reach (`window_rearrange_drag.zig:348`). While the
     pointer is over a header it lays the header out, measures its tabs and
     measures the dragged pane's title with a fresh `GetDC`
     (`window_pane_header_cmds.zig:678-694`, `:784-786`) before it decides
     nothing changed.
- **Not a hidden-window cost:** the timer is killed when no slot moves
  (`:845-847`) and when the drag ends (`:853-858`, called for every window
  from `endRearrangeDrag`, `window_rearrange_drag.zig:650`). It cannot run
  in a window nobody is dragging over.
- **Cost:** *computed*, on PA-R44's basis: a 2x2 grid in a 1400x900 window
  has a header box of about 1400 x 460 px = 2.6 MB, so one slide is about
  13 x 2.6 MB = 34 MB of upload and three times that in CPU pixel walks in
  200 ms, plus 13 chrome commits on the device the panes present on, during
  a drag that is also moving a ghost. One row of panes: about 0.16 MB a
  tick.
- **Fix:** pass the slot's own header band as the clip (the per-pane clip
  T4353's fix (a) needs anyway), and skip the desk paint on a tick, since
  no layout moved. For item 4, keep the last `(place, index)` and return
  before measuring when it has not changed.
- **Risk:** the elevated band shares rounded corners with the desk; a
  per-header clip must include them (the same note as T4353).
- **Duplicate elsewhere:** area W may report item 4 (it is PA-W38's
  measuring, on a new caller).

### PA-R46: on the default glass look, each terminal pane keeps a grow-only CPU buffer for its background fills, up to its own size plus a quarter, until the pane closes

- **Priority:** P3. **Confidence:** high for the buffer and its lifetime
  (read at HEAD); medium for how large it gets, which depends on whether a
  pane's first erase arrives after the desk paint that sets its glass slice
  (message order, not traced; needs a box). **From:** 54914474b6 (T4366).
- **Where:** `src/apprt/win32/Surface.zig:503` (`fill_sheet_buf`),
  `:6133-6142` (`paintBackgroundRect`), `:6148-6182` (`paintGlassRect`, the
  growth `:6160-6165`), `:1628-1631` (the only free, in `deinit`);
  `src/apprt/win32/app_surface_wndproc.zig:514-522` (the erase of a pane
  with no frame yet fills the whole client rect);
  `src/apprt/win32/window_desk_paint.zig:1143` (`glass_fill` set on every
  desk paint for a pane on the grid).

  ```zig
  if (self.fill_sheet_buf.len < n) {
      const next = std.heap.page_allocator.alloc(u32, n + n / 4) catch return false;
      if (self.fill_sheet_buf.len != 0) std.heap.page_allocator.free(self.fill_sheet_buf);
      self.fill_sheet_buf = next;
  }
  ```

- **Mechanism:** the buffer is sized to the largest rectangle the pane has
  ever been asked to fill, times 1.25, and is never shrunk. Two callers:
  the uncovered strips of a live resize (thin, unless the renderer is
  several steps behind) and `WM_ERASEBKGND` before the pane's first
  presented frame, which fills the whole client rect. Glass is the default
  (`macos-pane-style = .elevated`, `macos-pane-glass = true`,
  `Config.zig:3400`, `:3417`) on an opaque window.
- **Cost:** *computed*, upper bound per pane: a 1400x860 pane is
  1400 x 860 x 4 x 1.25 = 6.0 MB of private memory; a maximized 4K pane
  about 41 MB. If the first erase comes before the first desk paint, only
  the strips size it and it stays in the tens of kilobytes. Per fill, on
  the GUI thread inside the resize batch: `GetWindowRect`,
  `ScreenToClient`, a per-pixel sheet composite and one `StretchDIBits`,
  where there was one `FillRect`; that part is the feature.
- **Fix:** free the buffer when the pane presents its first frame and at
  the end of a live resize (or cap what is kept at a strip's size and
  allocate the rare whole-pane fill transiently).
- **Risk:** none for correctness; the comment's reason for keeping it (no
  allocation per drag tick) holds for the strips only, which the cap keeps.
- **Duplicate elsewhere:** area M may report the same bytes.

### PA-R47: every move of a divider drag renders the dragged gutter or its bar into a fresh heap buffer and uploads and commits it on the chrome device; on by default since the 2026-12-18 flip

- **Priority:** P3. **Confidence:** high (read at HEAD). **From:** T4294's
  default flip, bd16f8bb4d (T4440), f21a8a7f28 (T4438). Audit-12 recorded
  this "for the day the knob flips"; it has.
- **Where:** `src/apprt/win32/window_divider_drag.zig:427` (`compDragMove`
  -> `preplaceDragVisuals`), `:806-813`, `:911-919` (default on),
  `:956-986` (`placeDragGutter`), `:1005-1036` (`renderDragGutter`),
  `:1054-1077` (`renderDragBar`); `src/apprt/win32/chrome_comp.zig:2739-2793`
  (`gutterUpload`).

  ```zig
  const px = (if (elevated) self.renderDragBar(r, gr, axis) else self.renderDragGutter(r)) orelse return null;
  defer self.app.core_app.alloc.free(px);
  const vis = host.gutterUpload(px, r.left, r.top, w, h, elevated) catch return null;
  ```

- **Mechanism:** per drag move, with the composition drag thread on (the
  default) and no viewer on show:
  - elevated style (the default): `renderDragBar` builds and frees a stack
    grid, allocates `w*h` pixels, fills them from the desk's cached picture
    and its last composite (`carryDragRims`), paints the bar, and frees the
    buffer after the upload;
  - flat style: `renderDragGutter` allocates `w*h` pixels, creates a memory
    DC and a DIB section, runs the whole of `paintDividers` into it, copies
    it out and frees all three;
  - `gutterUpload` reuses its surface while the size holds, draws the
    buffer and commits (inside the move's batch).
- **Cost:** *computed*: the gutter is a gap wide and a pane high, about
  20 x 860 px = 69 KB a move in the elevated style, so the bytes are small.
  The cost is the per-move work: one heap allocation and free, one grid
  build, and in the flat style two GDI object creations and a full divider
  paint, on the GUI thread at mouse-move rate.
- **Fix:** keep the buffer (and in the flat style the DIB) on the window,
  keyed on the gutter's size, for the length of the drag; skip the render
  and upload when the size and the bar's look have not changed since the
  last move (the drag thread already slides the visual).
- **Risk:** the backed bar copies the cards' rims from where they are now,
  so "unchanged" must include the neighbouring cards' positions.

The next free id is PA-R48.

## Checked and found clean

| Checked | Result |
|---|---|
| T4349: a hidden pane printing for minutes | The blink reset notifies at 32 queued messages; the wakeup drains and returns at the hidden check. One wakeup per about 16 s of output. |
| T4349: `.visible` and `.pace` into a full mailbox | Instant push, notify, then block; the renderer drains on the notify. |
| `HEADER_SLOT_TIMER_ID` while hidden or asleep | Armed only by a drag over a header; killed when no slot moves and at every drag end, in every window. |
| `MoveUndo.zig` | Taken at the drop; holds shapes by identity only; no pane, snapshot or GPU object kept; no timer. Tabs it puts behind are hidden through the releasing path. |
| `paintRearrangeHeader` and its tab strip, for uploads, commits and timers | Pure GDI into the DC it is given; no upload, commit or timer of its own. Its GDI objects per paint are area W's (PA-W14, PA-W38). |
| T4511's knob off | One cached-bool test per frame; no event, no `SetEvent`. |
| T4436's pane floor | One target and one visual per pane, no surface; rooted only during a divider drag. |
| T4418 (no redirection surface) | No per-frame cost added in this area. |
| T4368's `Host.epoch` | An atomic counter read at host creation; compared where `rebuilds` was. |
| T4506's `tryReserve` / `release` pairing | Released on a failed open, on `init`'s error path, in `deinit` and in the lost-device path (`gl_comp_present.zig:136-142`, `:813`, `:1277-1280`, `:1294`). No path found that keeps a slot after its pane is gone. |
| T4388's `inked` bounds | `merge` is the only writer of ink and unites into it; `clear` and a size change forget it. |
| Renderer files with no diff | `Thread.zig`, `generic.zig`, `storage_trim.zig`, `opengl/Target.zig`, `gl_window_presenter.zig`, `WindowPresenter.zig`. |

## Not covered

- Nothing was measured. PA-R45's pass time, PA-R46's real buffer size,
  PA-R47's per-move time, PA-R28's bytes per pooled device, PA-R44's pass
  time, and every size audit-12 listed as needing a box still need one.
- `pane_desk.paint`'s memo (`PaneDesk.zig`) was not read inside; PA-R44 and
  PA-R45 say "the prelude runs in full" and stop there.
- The `window_*.zig` and `app_*.zig` split was not checked for behaviour
  changes: the functions this area cites were read at HEAD, the rest of the
  roughly 60,000 moved lines were not.
- The header menu, the vacated-header and divider-drag viewer work (T4295,
  T4300, T4332, T4345), `grip_frame_hold.zig` beyond its commit titles,
  `drag_bar_backing.zig` beyond its two callers, the sidebar files, and
  `ViewerPane.zig`'s T4425 hunk (area V).
- `BannerOverlay.setHidden` on every layout pass (carried from audit-12).
- T4358's fix (7382a2e908, the agent busy stall): areas C and I.
- Ids audit-8 held as fixed were not traced again; R15, R16 and R22 were
  read at their lines.
- macOS and GTK behaviour of the shared `wake_coalesce.zig`, `Termio.zig`
  and `src/Surface.zig` changes (T4348 still asks the Mac seat about
  T3298; T4349's change runs there too).
- T4511's, T4520's, T4220's and T4230's films.

## Summary

Counts over the 44 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 21 | 2 (R09, R10) | 17 | 6 (R13, R20, R24, R25, R28, R30) | 0 | 3 (R45, R46, R47) |

- **fixed (all rounds):** 21 (R01, R02, R04, R05, R06, R07, R08, R09, R10,
  R11, R12, R14, R15, R16, R17, R18, R19, R21, R22, R23, R32). **New this
  round:** R32 (98a7284c34, T4506).
- **incomplete:** 2 of those 21 (R09: T4221, with PA-R43; R10: on PA-R03's
  T4064 and T4066)
- **still open:** 17 (R03, R26, R27, R29, R31, R33, R34, R35, R36, R37, R38,
  R39, R40, R41, R42, R43, R44)
- **changed:** 6 (R13, R20, R30 as audit-12; R24 smaller: it heals within
  about 16 s of output since T4349; R25 both ways; R28: the refused open is
  fixed, the process-lifetime devices now start at the 6th pane)
- **wrong:** 0
- **new:** 3 (R45 P3: the header drop slot's 16 ms clock repaints and
  uploads every header; R46 P3: a grow-only, up to pane-sized background
  fill buffer per glass pane; R47 P3: a divider drag renders, uploads and
  commits its gutter or bar on every move)

Fixed (all rounds) 21 / of which incomplete 2 / Still open 17 / Changed 6 /
Wrong 0 / New 3.

**Regressions:** none found in this area. PA-C35, the regression audit-12
reported from R23's fix, is fixed (e48b45e551) and the fix reads correct.

Task hygiene:

- **T4127 (PA-R32)** is `todo` with `commits: []`, but 98a7284c34 fixes it
  under T4506. Close it on that commit.
- **T4506** lists only 8742edb6f0; 98a7284c34 and 3a40a42a69 carry it too.
- **T3864 (PA-R28)**: the title's "pays a refused open first" is fixed by
  T4506; what is left is the devices that are never released, which now
  start at the 6th pane. Retitle; consider P2 once a device's size is
  measured.
- **T3299 (PA-R24)**: title and Summary still describe the pre-T3298 shape,
  and the hazard is now a stall of up to about 16 s, not a dead pane.
- **T4123 (PA-R30)** still carries the pre-T3096 title (asked for since
  audit-10).
- **T3274** is still `done` with `commits: []` (f039770139 carries it;
  carried from audit-12).
- **Every open task that cites `Window.zig` or `App.zig` lines is stale**
  since the split: T4353 (`Window.zig:23260-23266`), T4221's PA-R43 note
  (`:15925-15938`, `:9932`, `:10620`), T4187 (`Window.zig:18881-18887`),
  T3862, T3863, T4186, T4231. The current files and lines are in "What
  moved" above.
- `OpenGL.zig` cites in T4123, T4124, T4129 and T4137 moved by +5 to +32
  (list above); `gl_comp_present.zig` cites in T3300 and T3864 by +15 to
  +25; `gl_pixel_format.zig:69-93` in T4127 is the old full pick, now
  behind `chooseCached` at `:135`.
- A stray, git-ignored build tree sits inside the source folder:
  `src/apprt/win32/zig-out-perf/` (about 225 MB, dated 2026-11-06). A plain
  `grep -r` over `src` reads its binaries.

Tracker corrections this implies: file PA-R45 with T4353 as a dep (or add
it to T4353, since one fix serves both); file PA-R46 and PA-R47 as P3
(check areas M and W for the same lines first); close T4127; retitle T3864,
T3299 and T4123.

Open P0/P1 in this area: none. PA-R44 (T4353, P2) is still the one item a
user's box pays for all day; PA-R35 (T4186) and T4221 (with PA-R43) remain
the open items with the largest known or computable size.
