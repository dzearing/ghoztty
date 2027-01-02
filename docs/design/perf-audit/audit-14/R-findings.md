# Audit-14, area R: renderer and GPU (T4531)

- **Area:** R, renderer and GPU (`src/renderer/`, `src/font/`, the win32 GL
  and composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig` and its `window_*.zig` files,
  `WindowPresenter.zig`, `chrome_comp.zig`, `PaneView.zig`, and this round
  the single-window hand-off files `window_pane_handoff.zig`,
  `chrome_host_handoff.zig`, `pane_layer_fade.zig`, `handoff_veil.zig`,
  `tree_shadow_keep.zig`, `adopt_redraw.zig`, `handoff_profile.zig`, plus
  `pane_arrival_comp.zig`, `desk_edge_backstop.zig`, `chrome_dc.zig`,
  `grow_commit_probe.zig` and `input_clock_sink.zig`)
- **Date:** 2027-01-01
- **Audit: audit-14, a re-audit of `../audit-13/R-findings.md`**
  (PA-R01..PA-R47)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd)
- **Input:** `../audit-13/R-findings.md`, `../audit-13.md`, the task files
  under `docs/design/windows-parity-tasks/`, and the audit-14 files already
  written for areas C, I and V (read only to avoid double-filing)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-13; every cost is *quoted* (from a commit or
task), *computed* (from the code) or *inferred*, and says which.

## Method

1. `git log --oneline 4f4797eecd..HEAD` (387 commits; 8 touch
   `src/renderer`, `src/Surface.zig` or `src/termio`, 83 touch
   `src/apprt/win32`) and `git diff --stat` over the same paths.
2. Read in full: the diffs of `renderer/OpenGL.zig`, `generic.zig`,
   `comp_overlay.zig`, `comp_tree.zig`, `gl_robust.zig`; the new
   `renderer/gl_trace.zig` and `renderer/comp_hold.zig`; the diffs of
   `apprt/win32/Surface.zig`, `WindowPresenter.zig`, `PaneView.zig`,
   `window_tab_close.zig`, `window_overlays.zig`, `window_divider_drag.zig`,
   `frame_clock.zig`, `app_surface_wndproc.zig`; the non-comment hunks of
   `chrome_comp.zig`, `window_resize.zig`, `resize_burst.zig`,
   `resize_paint.zig`, `window_desk_paint.zig`, `window_card_regions.zig`,
   `window_layout.zig`, `window_pane_header_cmds.zig`,
   `window_rearrange_drag.zig`, `window_hero.zig`, `Scrollbar.zig`,
   `window_stack_slide.zig`.
3. Read at HEAD, whole (tests apart): `window_pane_handoff.zig:1-920`,
   `chrome_host_handoff.zig`, `pane_layer_fade.zig`, `handoff_veil.zig`,
   `tree_shadow_keep.zig`, `adopt_redraw.zig`, `pane_overlay_sync.zig`,
   `handoff_profile.zig:1-290`, `pane_arrival_comp.zig`,
   `desk_edge_backstop.zig`, `chrome_dc.zig`, `viewer_warm_park.zig`,
   `input_clock_sink.zig`, `grow_commit_probe.zig:1-60`.
4. `renderer/comp_stale_drop.zig` was **deleted** in the range (31ed101c18),
   not changed: the T4511 stale-drop knob, its event and its wait are gone.
5. Files with **no diff** in the range (so audit-13's lines hold):
   `renderer/Thread.zig`, `gl_comp_present.zig`, `gl_comp_pool.zig`,
   `storage_trim.zig`, `wake_coalesce.zig`, `opengl/*`,
   `gl_window_presenter.zig`, `termio/*`, `apprt/win32/gl_pixel_format.zig`,
   `src/main_ghostty.zig`, all of `src/font/`.
6. For each PA-R id: its task file's `status:`, `priority:` and `commits:`,
   and at least one cited line re-read at HEAD for every id that is not
   closed.
7. New findings only from code changed since 4f4797eecd. The open task files
   were searched for each before it was numbered (terms listed per finding).

Confidence per row: **high** = cited lines read at HEAD and the mechanism
traced; **medium** = lines read, but a runtime fact decides the size. Ids
audit-8 already had as fixed were not traced again.

## What moved since audit-13

387 commits. None closes a PA-R id. The area's weight this round is the
single-window workspace switch (opt-in: `macos-window-mode = single`,
`Config.zig:3501` defaults to `.separate`), the GPU-reset work (T4676,
T4680), T4511's edge-drag work, and two default-on animation features.

| Commit | Task | PA id | What |
|---|---|---|---|
| 31ed101c18 | T4511 | none | `comp_stale_drop.zig`, `Surface.resize_wake`, `compStaleDrop` and the two `comp_*dropped` fields are removed. `compBegin` is back to its audit-12 shape |
| 1cf7bf5d95 | T4511 | reaches R40 | the go guard: a held grow's frame change never goes in the last 3 ms before a compose; on by default |
| 5a5d04b9b3 | T4389 | reaches R40 | the high-aim knob and its constant are gone |
| 9f6f23b922 | T4511, T4606/7 | none | `desk_edge_backstop.zig`: a 1 x 128 px column of the desk's edge colours under the scene; on by default |
| 20c5a52cbe | T4505 | reaches R35, R44, R45 | every off-cycle chrome paint takes its DC through `chromeDc` (`chrome_dc.zig:17-25`), clipped to the client on a window with no redirection surface, so those passes reach the window again on the default |
| 7cb37ad8c5 | T4410 | none; PA-R48 below | a stack glide is never "all declared" while a pane header shows, so every tick is laid |
| 4adf78c2a5, 40a013ecc4 | T4580, T4593 | none | a new pane is held at opacity 0 on its tree visual, then faded in by DWM; on by default |
| 22700d46dd | T4676 | reaches R34, R09; PA-R49 below | a process-wide quarantine after any reported GPU reset |
| 37bb3ae5cc | T4680 | none | `gl_trace.zig`: an always-on ring of GPU call marks, reported once per loss |
| 3ac2b5089a | T4675 | none | `comp_hold.zig`: pane overlay commits wait while the window's host holds its own; `handoff_veil.zig` |
| 2fe164b551, 0726bf826e | T4607, T4606 | none | the chrome host and the sidebar travel with the shared window across a switch |
| 0bdffe1f4d, d1faeac530 | T4622, T4634 | none | the leaving pane layer stays up and fades out over 50 ms, run by DWM |
| 78ddad143c, 8f9e1f0a70 | T4640, T4658 | none; PA-R51 below | a retained parked workspace keeps its desk picture and each card's shadow surface |
| 328e631b0f, 28faa00367 | T4635, T4658 | none; PA-R50 below | the switch's step profile and its log lines |
| 31d7ea19fe, b85ed15637 | T4677, T4687 | none (PA-C37, PA-C38) | plain hover lights links on Windows with no modifier |
| 6fca46a8f3 | T4566 | none; PA-R52 below | a raw-input listener for the auto-install's idle clock |

Where audit-13's cites are now:

- `renderer/Thread.zig`, `gl_comp_present.zig`, `gl_comp_pool.zig`,
  `storage_trim.zig`, `opengl/Target.zig`, `gl_window_presenter.zig`,
  `wake_coalesce.zig`, `termio/Termio.zig`: unchanged.
- `renderer/generic.zig`: +3 below `:1982`. The atlas trim `:2061`; the
  release-redraw log `:2368`; `storageTrimResolve` `:2376`; the frame-time
  log `:2400`; `releaseIdleFrames` `:1484-1501`, `releaseFrameResources`
  `:1543-1564`, the hidden release call `:1414` (all above the shift).
- `renderer/OpenGL.zig`: `driver_faults` `:287-288`, `:303-308`, `:1066`,
  `:1070`, `:1221`; `traceStage` `:649-657`; `checkDevice` `:1012`;
  `markLost` `:1110` (the snapshot frees `:1125-1132`); the storage trim
  `:1601-1620`; `present` `:1655`; `compBegin` `:1750-1787`; `compInit`
  `:1789`; `releaseHiddenTargetsNow` `:1893-1901`, `releaseIdleTargetsNow`
  `:1913-1920`; `hiddenTargetsReleased` `:2027-2046` (`shrinkSwap` `:2044`);
  the T2977 copy `:2068`; the window-presenter `composed` test `:2138`; the
  thumbnail buffers `:2320-2331`, `:2363-2377`, freed only at `:1125-1132`
  and `:2460-2462`.
- `apprt/win32/Surface.zig`: `fill_sheet_buf` `:505`, its free
  `:1629-1632`; the pixel-format call `:2063`; `setVisible` `:2142`,
  `setPace` `:2166`; `setPaneBanner` `:2938` (the header repaint `:2957`);
  `bannerLayoutInset` `:2998` (the `setHidden` `:3008`); `heroSnapTick`
  `:3180` (`snap_repeating = true` `:3189`), `windowMinimized` `:3205`,
  `heroSnapPublish` `:3328` (`keepLandingBuffer` `:3361`), `releaseSnapshot`
  `:3372`; `fillUncoveredStrips` `:6102`, `paintBackgroundRect` `:6143`,
  `paintGlassRect` `:6157` (the growth `:6171-6175`), `handleResize`
  `:6195`; the `keyModeSnapshot` call `:6579`, `keyModeSnapshot` `:7839`.
- `src/Surface.zig`: `occlusionCallback` `:4876`, `paceCallback` `:4892`.
- `window_tab_close.zig`: `setTabSurfacesVisible` `:132`,
  `setActiveTabVisible` `:442-449`, `applyView` `:462-466`, `syncPace`
  `:474-486`, `applyOcclusion` `:488-505`, `refreshOcclusion` `:514`, the new
  `refreshOcclusionBeforeShow` `:534-545`, `showTabIndex` `:560`.
- `window_overlays.zig`: `inUse` `:773-776`, `inUseChanged` `:780-786`,
  `busyLightTick` `:793-816` (the clip to `lightBounds()` `:806-809`).
- `window_desk_paint.zig`: `paintPaneDesk` `:49`, the stack grid `:220`,
  `headerBandsDirty` `:256`, the overlay erase `:303`, `lightsSinkUpload`
  `:773`, `overlayRoute` `:928`, `overlayPass` `:939`, `rearrangeHeadersBox`
  `:1041`, `syncGlassBackdrops` `:1113` (`GetWindowRect` `:1162`,
  `glass_fill` `:1192`).
- `window_rearrange_drag.zig`: the `noteHeaderSlot` call `:348`,
  `repaintRearrangeHeaders` `:608-637`, `endRearrangeDrag` `:640`
  (`clearHeaderSlots` for every window `:651`).
- `window_gutters_strips.zig`: `paintMovedBands` `:94-127`.
- `window_pane_header.zig`: `paintRearrangeHeaders` `:230`,
  `paintRearrangeHeader` `:339`.
- `window_pane_header_cmds.zig`: `notePaneHeaderStale` `:582-592`,
  `measureHeaderTabTitle` `:703`, `noteHeaderSlot` `:787-838`,
  `armHeaderSlotClock` `:840-844`, `headerSlotTick` `:848-874`,
  `clearHeaderSlots` `:878-883`.
- `window_pane_sidebar.zig`: `scheduleSidebarSync` `:82`, the coalesced
  header repaint `:113-116`. `window_titles.zig`: `onPaneTitleChanged`
  `:684-690`.
- `window_hero.zig`: `heroSnapTick` `:593`; the hero-mode tab hide `:830`.
  `window_layout.zig`: the zoom tab hide `:709`. `window_stack_slide.zig`:
  `releaseIdleSnapshots` `:789`, `glideAllDeclared` `:1182`.
- `window_divider_drag.zig` (+3): `compDragMove` `:430`,
  `chromeIdleTrimTick` `:540`, `preplaceDragVisuals` `:654`,
  `dividerGutterVisualOn` `:914`, `placeDragGutter` `:959` (the upload
  `:977`), `renderDragGutter` `:1008`, `renderDragBar` `:1057`.
- `window_resize.zig`: `goGuardOn` `:630-635`, `growLatchGuard` `:644-702`
  (the spin `:689-696`), `openingHold` `:728` (its spin `:754`),
  `releaseFrameHold` `:791`.
- `window_wndproc.zig`: the header-slot timer `:588-591`, the idle-trim
  timer `:620`, `WM_ACTIVATE` `:1432` (the `inUseChanged` call `:1463`).
- `Window.zig`: `HEADER_SLOT_TIMER_ID` `:1630`, `SIDEBAR_SYNC_MS` `:1632`,
  `pane_header_stale` `:2537`, `placeTabs` `:3325-3338` (the bare
  `setVisible(false)` `:3335`), `headerBandsDirty` `:3401`.
- `App.zig`: `VISIBILITY_POLL_MS` `:877`. `app_lifecycle.zig`:
  `onDisplayState` `:433`, `nothingSeen` `:447`, `pollVisibility` `:454`.
- `chrome_comp.zig`: `prefill` `:799`, `merge` `:814`, `IdleTrim` `:1364`,
  `commit` `:2008-2024` (`armIdleTrim` after it `:2017`), `armIdleTrim`
  `:2028-2032`, `idleTrimTick` `:2037-2053`, `holdCommits` `:2072-2076`,
  `releaseHold` `:2080-2084`, `flush` `:2087-2094`, `ovlUpload` `:2191`,
  `lightsUpload` `:2379`, `gutterUpload` `:2744`.
- `PaneView.zig`: `setVisible` `:314-323`, `hideReleasing` `:367-370`,
  `setWindowHidden` `:374`.
- `src/config/Config.zig`: `macos-pane-style` `:3400`, `macos-pane-glass`
  `:3417`, `macos-pane-header` `:3433`, `macos-window-mode` `:3501`.

Task state at HEAD: every task audit-13 listed as `todo` is still `todo` with
`commits: []`, T4127 included. New since audit-13: T4522 (PA-R46, now P2) and
T4523 (PA-R47, P3) are filed, `todo`; PA-R45 is recorded inside T4353; T4389
is `skipped` (high aim rejected; the spin moved to T4231); T3864 is P2 now.

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** | as audit-8 | 8d2be0f7b | T2967 closed |
| R02 | **fixed** | as audit-8 | 29302f08c, 1cde0416f | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig` per-pane context; `generic.zig:513-576`, `:622-643` | No hunk. T4676 and T4680 were both set off by 40 to 50 pane contexts in one process, which is this item's subject. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** | as audit-8 | 2cdc77abe | T2970 closed |
| R05 | **fixed** | as audit-8 | 5672c7165 | T2971 closed |
| R06 | **fixed** | as audit-8 | 60ae989a0 | T2972 closed |
| R07 | **fixed** for steady state | as audit-8 | 396aac1db | T2973 closed |
| R08 | **fixed** (high) | `OpenGL.zig:1601-1620` | 6711c4e45, f2ae0f7506 | T2974 closed |
| R09 | **fixed (incomplete)**, one more gap (high) | `generic.zig:1414`, `:1543-1564`; `OpenGL.zig:1893-1901`, `:1913-1920`, `:2027-2046`; `gl_comp_present.zig:1115-1127` | The release itself is untouched. The idle-first pane and the pane tab behind another (PA-R43) still miss it, and since 22700d46dd both release predicates answer no during a GPU-reset quarantine, with no retry (PA-R49). | T3091, T3092 done; T4221 todo, P2 |
| R10 | **fixed (incomplete)** | `generic.zig:2581-2591` | 12194a466d. Remainder is R03's. | T3110 done; T4064, T4066 |
| R11 | **fixed** for the composition path | `OpenGL.zig:2068` | face99a07e | T2977 closed; T4137 todo |
| R12 | **fixed** | as audit-8 | 1915807420 | T2978, T3010 closed |
| R13 | **changed**: closed by measurement, as audit-9 | `generic.zig` glide backdrop, no hunk | | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** | as audit-8 | 1e1a8d5051 | T2980 closed |
| R15 | **fixed** where the driver has a matching format | `apprt/win32/Surface.zig:2063` | 69b5de77f6 | T2981 closed |
| R16 | **fixed** | `window_hero.zig:593` | d7f9df951c | T2982 closed |
| R17 | **fixed** | as audit-8 | d6732bc4da | T2983 closed |
| R18 | **fixed** | `storage_trim.zig:156-166`; `generic.zig:2376` | f2ae0f7506 | T3096 done; T4223 todo |
| R19 | **fixed** | `generic.zig:2505-2530` | 7c98db7b80 | T3098 done |
| R20 | **changed**: closed by decision, as audit-11 | `generic.zig:2389-2405`, `:2603-2605` | 258f9f9123 | T3141 done |
| R21 | **fixed** | `opengl/Target.zig:34-42`, `:97-103` | e2ced74c0c | T3142 done |
| R22 | **fixed** | `Surface.zig:3189`, `:3361`, `:3372`; `window_stack_slide.zig:789` | a32359b6ee | T3144 done |
| R23 | **fixed** | `renderer/Thread.zig:834-839`, `:957-960` (unchanged) | 0c8c9ee8ec, e48b45e551 | T3298 done; T4348 todo |
| R24 | **still open**, in audit-13's smaller shape (high) | `renderer/Thread.zig:828-831`; `wake_coalesce.zig:87-92` | No file in it changed. A stall of up to about 16 s of output (*computed* in audit-13). | T3299 todo, P3; title still says "never" |
| R25 | **still open** (medium) | `gl_comp_present.zig:455-462`, `:1117`, `:1168-1169`; `chrome_comp.zig:2008-2024` | Untimed. New GUI-thread work on the shared device this round is small and occasional: the desk-edge column (1 x 128 px, on a change), a split's opacity effect, and in single-window mode one whole-desk upload per switch. | T3300 todo, P3 |
| R26 | **still open** (high) | `window_wndproc.zig:1432`, `:1463`; `window_overlays.zig:780-786`; `window_tab_close.zig:474-486`; `Surface.zig:2166`; `src/Surface.zig:4892` | Same code. `refreshOcclusionBeforeShow` (`window_tab_close.zig:541-544`) is one more caller of `inUseChanged`, once per single-window switch. | T3862 todo, P2; cites `Window.zig:5153-5177` |
| R27 | **still open** (high) | `window_tab_close.zig:483-485`, `:560`; `App.zig:877` | Unchanged. | T3863 todo, P3; cites `Window.zig:5171-5176` |
| R28 | **still open**, in audit-13's shape (high mechanism, medium size) | `gl_comp_present.zig:463-529`; `gl_comp_pool.zig:26`, `:47-57` | No file in it changed: a device per 5 panes, kept for the process. | T3864 todo, now P2; title's second half ("pays a refused open first") was fixed by T4506 |
| R29 | **still open** (high) | `OpenGL.zig:2138`; `WindowPresenter.zig` compose loop | Opt-in path. The only hunk adds a trace mark round `compose` (`WindowPresenter.zig:1089-1091`). | T3865 todo, P3 |
| R30 | **changed**: smaller, as audit-10 | `renderer/Thread.zig:732-745`; `generic.zig:2358-2385`; `OpenGL.zig:1601-1620` | Unchanged. | T4123 todo, P2; pre-T3096 title |
| R31 | **still open** (high) | `OpenGL.zig:2320-2331`, `:2363-2377`; frees only `:1125-1132`, `:2460-2462` | Unchanged but for the shift. | T4124 todo, P2 |
| R32 | **fixed** (high) | `apprt/win32/gl_pixel_format.zig:135-158` (no diff); `Surface.zig:2063` | 98a7284c34 (T4506) | T4127 is STILL `todo`, `commits: []` |
| R33 | **still open** | `gl_window_presenter.zig:392`, `:404-407` | Unchanged; opt-in. | T4128 todo, P3 |
| R34 | **still open** (medium) | `OpenGL.zig:287-288`, `:303-308`, `:1070`, `:1221` | The counter is as it was. T4676 puts every pane's rebuild behind one shared quarantine (`gl_robust.zig:153-217`, `OpenGL.zig:1302-1307`), so rebuilds no longer race a reset still in progress; whether that makes the fault that sets this off rarer is not known. | T4129 todo, P3 |
| R35 | **still open** (high mechanism) | `window_overlays.zig:806-809`; `window_desk_paint.zig:773` | Same code; the DC is `chromeDc` now (T4505). | T4186 todo, P2 |
| R36 | **still open** (high sequence) | `chrome_comp.zig:2017`, `:2028-2032`, `:2037-2053`; `window_divider_drag.zig:540`; `window_wndproc.zig:620` | Same code; `reveal_hold` joins the busy test (`:2038`). | T4187 todo, P3; cites `Window.zig:18881-18887` |
| R37 | **still open** | `Surface.zig:6579`, `:7839` | Unchanged at moved lines. | T4212 todo, P3 |
| R38 | **still open** | `generic.zig:2061`; `Thread.zig:957-960` | Unchanged. | T4234 todo, P3 |
| R39 | **still open** | `generic.zig:1395-1414`; `OpenGL.zig:2044`; `gl_comp_present.zig:1117`, `:1168-1169` | Unchanged. In single-window mode every switch parks the leaving panes hidden (`window_pane_handoff.zig:191-192`) and shows the adopter's, so each switch is this shrink-and-grow for every pane of both workspaces. | T4235 todo, P3 |
| R40 | **changed**: the spin can be longer (high) | `window_resize.zig:644-702`, the spin `:689-696`; `resize_burst.zig` `go_guard_us = 3000`, `go_past_us = 300`, `goGuardWait` | Since 1cf7bf5d95 (T4511) the go guard is on by default (`:630-635`): when the release would go inside the last 3 ms before a compose, the GUI thread spins on until 0.3 ms past it, on top of the band wait. Up to 3.3 ms more per held grow step (*computed* from the constants; `goGuardWait`'s test asserts `w <= guard + past`). The high-aim knob is gone (5a5d04b9b3). `probeGrowCommit` (`:874-905`) blocks in `waitCommit` only with the resize trace and `GHOZTTY_RESIZE_COMMIT_PROBE=1`. | T4231 todo, P2; cites `Window.zig:23180-23224`; does not know the go guard |
| R41 | **still open** | `generic.zig:1653`, `:2368`, `:2400`; `src/main_ghostty.zig:441-491` | No file changed. PA-R50 is the same sink on a new caller. | T4257 todo, P3 |
| R42 | **still open** | `renderer/Thread.zig:1125-1127`, `:1208-1241` | Unchanged. | T4258 todo, P3 |
| R43 | **still open** (high) | `Window.zig:3325-3338` (`:3335`), `window_hero.zig:830`, `window_layout.zig:709`; `PaneView.zig:314-323`, `:367-370` | Same three sites, re-read. | in T4221 (todo, P2); its note cites `Window.zig:15925-15938` |
| R44 | **still open** (high sequence, medium size) | `window_titles.zig:684-690`; `window_pane_header_cmds.zig:582-592`; `window_pane_sidebar.zig:113-116`; `window_rearrange_drag.zig:608-637`; `window_gutters_strips.zig:94-127`; `window_desk_paint.zig:939`, `:1041`; `Surface.zig:2957`, `:3034` | No fix. Hero mode has a header now (T4542), so the pass also runs there, over the hero header's band alone (`window_desk_paint.zig:1043-1047`). | T4353 todo, P2; cites `Window.zig:23260-23266` |
| R45 | **still open** (high sequence) | `window_pane_header_cmds.zig:787-838`, `:840-844`, `:848-874`, `:878-883`; `window_wndproc.zig:588-591`; `window_rearrange_drag.zig:348` | Same code at moved lines. | recorded in T4353; its cite `window_pane_header_cmds.zig:815-849` is 25 lines off |
| R46 | **still open** (high for the buffer) | `Surface.zig:505`, `:6157-6191` (growth `:6171-6175`), free only `:1629-1632`; `app_surface_wndproc.zig:523` | No hunk. | T4522 todo, P2 |
| R47 | **still open** (high) | `window_divider_drag.zig:430`, `:959-989` (`:977`), `:1008`, `:1057`; `chrome_comp.zig:2744` | No hunk but the +3 shift. | T4523 todo, P3 |

## Fix-commit review

- **31ed101c18 (T4511), the stale-drop removal.** Clean. No reference to
  `comp_stale_drop`, `resize_wake` or `comp_dropped_early` is left in
  `src/` (grep, then `OpenGL.zig:1655-1690`, `:1750-1787` and
  `Surface.zig:1084-1090`, `:6237-6240` read). T4529 (PA-C36), filed against
  the knob, has nothing left to fix.
- **37bb3ae5cc (T4680), `gl_trace`.** Always on, release builds included.
  Per presented frame a pane writes 8 marks (`gl_trace.zig:229-244`,
  `OpenGL.zig:885`): each is one `microTimestamp`, one `fetchAdd` on a
  counter every renderer thread shares, and three atomic stores
  (`:76-87`). No lock, no allocation, no log on the frame path. The counter
  and the 16-byte slots share cache lines across threads; at 50 panes x 60
  frames that is 24,000 marks a second (*computed*), which is noise beside a
  `glFinish`. The ring and its report buffer are about 130 KB of zeroed
  static memory. `report` (`:248-274`) takes a mutex and logs up to 42
  lines, once per 10 s, only on a loss. Clean.
- **22700d46dd (T4676), the recovery quarantine.** `recovering()`
  (`gl_robust.zig:214-217`) is one process-wide mutex and one clock read. It
  is not on the frame path: its callers are context creation
  (`:304-329`, `:373-383`), pane and window creation
  (`Surface.zig:1065`, `:1213`, `app_workspace.zig:244`,
  `window_tab_open.zig:347`), the two rebuild paths (`OpenGL.zig:1302-1307`,
  `WindowPresenter.zig:1197-1200`) and the two release predicates. The rebuild
  paths poll at 100 ms while it lasts, bounded by the 10 s cap. Two
  consequences are PA-R49.
- **3ac2b5089a (T4675), `comp_hold` and the veil.** With nothing held,
  `deferred` is one atomic load (`comp_hold.zig:43-44`), on every pane
  overlay commit and every chrome `flush` (`chrome_comp.zig:2091`). Held, it
  takes a mutex and walks 16 entries. `holdCommits` now also registers the
  device (`:2073`), so T3968's per-step resize holds pay the mutex too;
  small. `Host.deinit` ends any hold. The veil's timer is 34 ms, runs at most
  15 ticks per pane, is killed when no pane is veiled
  (`handoff_veil.zig:124-133`) and at every surrender
  (`window_pane_handoff.zig:110`, `:367`). Clean.
- **0bdffe1f4d, d1faeac530 (T4622, T4634), the cross-fade.** One opacity
  animation declared to DWM and one 84 ms one-shot timer
  (`pane_layer_fade.zig:131-143`); nothing per frame on the GUI thread. The
  leaving layer's visuals, and the swap chains they show, live 84 ms longer.
  Clean.
- **4adf78c2a5, 40a013ecc4 (T4580, T4593), the two-beat arrival.** Per new
  pane: one effect group, one animation, two or three commits, one sweep
  timer that takes the effect off again (`pane_arrival_comp.zig:266-284`; the
  comment there names the cost of leaving it on). `adopted` walks the active
  tab only while a pane is arriving (`:205`). Clean.
- **9f6f23b922 (T4511), the desk edge column.** `sync` runs on every
  elevated desk paint (`window_desk_paint.zig:405`): 128 pixel reads and a
  compare; an upload of 128 pixels and a commit only when a colour or the
  column's place changed (`desk_edge_backstop.zig:184-215`). Clean.
- **20c5a52cbe (T4505), `chromeDc`.** One `GetClientRect` and one
  `IntersectClipRect` per off-cycle paint. Its effect on this area: the
  busy-light tick (PA-R35) and the header repaints (PA-R44, PA-R45) reach a
  window with no redirection surface through this DC, so their full cost is
  paid on the default.
- **8f9e1f0a70 (T4658), the kept shadow.** The surface's reference moves
  from the kept record to the new visual on reuse and is released on a
  mismatch, on eviction and in `Surface.deinit`
  (`tree_shadow_keep.zig:57-61`, `:81-102`; `Surface.zig:1660`). No path
  found that keeps one past its workspace's retention. Its size is PA-R51.
- **2fe164b551 (T4607).** The host survives a switch, but its desk surface
  is released at every surrender (`chrome_host_handoff.zig:51`), so every
  switch uploads the whole desk once (`window_pane_handoff.zig:490-493`).
  That is inside `a_show_tab`, which T4660 already tracks.
- **31d7ea19fe (T4677).** The renderer half (`generic.zig:1925`,
  `:1946-1950`, `:1982-2008`) is area C's PA-C38 in this audit; not filed
  again here.

## New findings

### PA-R48: with pane headers on (the default), a stack glide never goes quiet, so every tick runs the whole layout pass and header paint again

- **Priority:** P2. **Confidence:** high for the rule (read at HEAD); the
  counts are *quoted*. **Regression:** yes, of T2828, from 7cb37ad8c5
  (T4410), by design.
- **Where:** `src/apprt/win32/window_stack_slide.zig:1182-1188`
  (`glideAllDeclared`), its one caller `:1352`; `Config.zig:3433`
  (`macos-pane-header = true`).

  ```zig
  if (!headerQuietControl() and self.rearrangeHeadersBox() != null) return false;
  ```

- **Mechanism:** T2828 made a glide whose panes are all declared to the
  compositor run no layout pass per tick: DWM moves the pictures and the
  GUI thread only waits for the landing. The pane headers are GDI painters
  laid by that pass, so they stood still through the glide. T4410 fixed
  that by answering "not all declared" whenever any header shows, which is
  always in the default configuration. Every tick of every sidebar glide,
  fold and unfold is therefore a full live layout pass again
  (`layoutSplitsLive`, the desk paint, the header overlay's erase, prefill,
  paint, merge and upload, a batch flush), and `rearrangeHeadersBox` is
  computed once more per tick just to ask.
- **Cost:** *quoted* from T4410: a stretched glide went from `laid=2
  quiet=129` to 121 laid ticks and `quiet=0`, with 482 header paints. Per
  tick time was not measured after the change.
- **Fix:** give each pane header its own visual (or hang it under the
  pane's tree visual) so it rides the pane's declared glide, and let
  `glideAllDeclared` answer true again. Short of that, lay only the header
  overlay on a quiet tick instead of the whole pass.
- **Risk:** the elevated band shares its rounded corners with the desk
  (T4353's note); a header visual has to carry them.
- **Not already filed:** no open task names `glideAllDeclared`, "quiet
  tick" or "go quiet". T4353's fix (a), a per-header clip, is the first half
  of this one.

### PA-R49: the GPU-reset quarantine drops idle and hidden releases with no retry, and a loss noticed late starts it again for the whole process

- **Priority:** P3 (only after a GPU reset). **Confidence:** high for both
  sequences (read at HEAD); not reproduced. **Regression:** new behaviour
  from 22700d46dd (T4676).
- **Where:** `src/renderer/OpenGL.zig:1893-1901`, `:1913-1920`, `:1118`;
  `src/renderer/generic.zig:1414`, `:1484-1501`, `:1543-1553`;
  `src/renderer/Thread.zig:1194`; `src/renderer/gl_robust.zig:135`
  (`reset_settle_floor_ms = 4000`), `:158-170`, `:214-217`;
  `src/apprt/win32/Surface.zig:1065`, `window_tab_open.zig:347`,
  `app_workspace.zig:244`.
- **Mechanism:**
  1. `releaseHiddenTargetsNow` and `releaseIdleTargetsNow` answer false
     while any pane's quarantine runs. `releaseFrameResources` then returns
     without setting `frames_released`. The hidden release is asked once,
     when visibility turns false (`generic.zig:1414`); the idle release
     returns null, so its timer is not armed again until the pane next
     draws. A healthy pane hidden, or reaching its 3 s idle mark, inside the
     4 to 10 s window keeps its full-size targets, swap chain and atlas
     copies until it is next shown and hidden, or next draws and idles.
  2. A pane asks for its reset status only after a frame it presents
     (`checkDevice`), so a hidden pane notices a reset when it is next
     shown, possibly minutes later. Its `markLost` calls `reportLoss`, and a
     report after the last quarantine ended starts a fresh one
     (`gl_robust.zig:163-167`). For the next 4 s every new tab, split and
     window is refused with `GraphicsDeviceRecovering`, every other pane's
     rebuild waits, and item 1 applies again. With many hidden tabs this
     repeats once per tab the user returns to.
- **Cost:** *computed*: item 1 holds what T3091 and T3103 give back for
  each pane it catches; item 2 is 4 s of refused pane creation per
  late-noticed pane. Neither was measured.
- **Fix:** for item 1, when a release is refused for recovery, re-arm the
  idle timer (return the poll interval from `releaseIdleFrames`) and
  remember a pending hidden release to run when the guard clears. For item
  2, record the process's last reset time and let a pane whose loss is older
  than the last completed quarantine rebuild without publishing a new one.
- **Risk:** item 2's fix must not let a pane rebuild into a second, real
  reset; compare against the guard's own start time, not wall time alone.
- **Not already filed:** no open task names `recovering`, `RecoveryGuard`
  or the release predicates.

### PA-R50: a single-window workspace switch writes nine or more info log lines, each through the open-per-line file sink, before its held commit is released, and about eight more after

- **Priority:** P3 (opt-in mode; the mode the user runs). **Confidence:**
  high for the lines (counted at HEAD), low for their time (*inferred*).
  **Regression:** grew line by line through 328e631b0f (T4635), 78ddad143c
  (T4640), 28faa00367 and 8f9e1f0a70 (T4658).
- **Where:** `src/apprt/win32/window_pane_handoff.zig:438`, `:532`, `:552`,
  `:579`, `:613`, `:618-620` (before the release at `:658`), `:666`;
  `chrome_host_handoff.zig:65`; `tree_shadow_keep.zig:100` (one per terminal
  pane); `pane_layer_fade.zig:142`, `:159`; `app_workspace.zig:367-394`;
  the sink `src/main_ghostty.zig:441-491`.
- **Mechanism:** the release-build log sink reads an environment variable,
  opens the log folder, opens the file for append, writes, asks its size and
  closes both, for every line. A switch logs "surrendered", "handed to the
  adopter", "adopt caret", "adopt sidebar", "adopt desk", "hand-off redraw",
  three profile tables and one line per re-hung card shadow, all on the GUI
  thread between the click and `releaseHold`, which is the span T4643 holds
  to 30 ms. Five more tables and three status lines follow the release.
- **Cost:** *inferred*: about seven system calls and two file opens per
  line, so 9 + panes lines is 60 or more system calls inside the measured
  span. T4643 quotes the span at p90 91 ms against its 30 ms bar; what share
  is logging has not been measured.
- **Fix:** build the tables into one buffer and log once, after the
  release; demote the per-step status lines to debug. T4257's second half
  (keep the sink's handle open) removes most of the rest.
- **Not already filed:** T4257 covers the sink and three renderer lines,
  not this caller; T4643 and T4660 do not name logging.

### PA-R51: each of up to three parked workspaces kept warm holds its whole desk buffer set and one card-sized composition surface per terminal pane, with nothing that releases them short of eviction

- **Priority:** P3 (opt-in mode; bounded). **Confidence:** high for what is
  kept and when it goes; medium for the size. **From:** 78ddad143c (T4640),
  8f9e1f0a70 (T4658). By design.
- **Where:** `src/apprt/win32/window_pane_handoff.zig:208-212`
  (`leaveTree`), `:248-260` (`evictIfCold`); `tree_shadow_keep.zig:67-76`;
  `window_lifecycle.zig` (the surrender no longer frees the pane desk);
  `PaneDesk.zig:1339-1356` (what a desk holds); `viewer_warm_park.zig:28`
  (`default_keep = 3`); `app_workspace.zig:364`.
- **Mechanism:** a surrender used to free the workspace's pane desk and
  drop each card's shadow visual. Now the desk stays and each terminal's
  shadow surface is kept by reference, so coming back is a memo hit and a
  re-hang. They go only when a fourth workspace is shown
  (`evictIfCold` runs after a hand-off and nowhere else) or the pane closes.
  A minimized or covered shared window, or a display asleep, releases none
  of it, though every pane's own targets are given back in those states.
- **Cost:** *computed*: a shadow layer is the card plus its reach in BGRA,
  so about 4.9 MB of GPU memory per 1400x860 terminal pane; a desk buffer
  is the content area in 32-bit pixels, 5.0 MB at 1400x900 and 33 MB at 4K,
  and `PaneDesk.deinit` frees about a dozen buffers of which at least the
  desk and its composite are that size (which others are populated at rest
  was not traced). Three parked workspaces of two panes at 1400x900: about
  30 MB of each kind. Area V's PA-V54 is the viewer half of the same policy.
- **Fix:** at park, keep only the desk's memo picture and free its scratch
  buffers; release the kept pictures when the shared window is hidden,
  minimized or the display sleeps, as the hidden release does for panes.
- **Risk:** the first switch back after such a release pays T4640's 7 ms
  and T4658's 44-65 ms again (both *quoted*).
- **Not already filed:** T4658 and T4640 record the gain, not the held
  memory.

### PA-R52 (belongs to area W or I): once an update is staged, a background thread receives every mouse and keyboard event in the session for the rest of the process's life

- **Priority:** P2. **Confidence:** high for the registration and its
  lifetime (read at HEAD); the rate is the user's hardware. **Regression:**
  new cost from 6fca46a8f3 (T4566).
- **Where:** `src/apprt/win32/input_clock_sink.zig:69-77` (`start`),
  `:111-115` (`RIDEV_INPUTSINK` for mouse and keyboard), `:128-133` (the
  loop), `:136-152`; the one caller `app_update_apply.zig:506`
  (`sessionIdleMs(alloc, enabled and staged)`).
- **Mechanism:** the listener starts the first time an update is staged
  and allowed to install itself, and is never unregistered. With
  `RIDEV_INPUTSINK` its thread is woken for each raw input event whatever
  application has the focus: one `GetMessage`, one `GetRawInputData`, one
  `DispatchMessage` per event. Its header says it lives until the install
  "is about to end" the process, but the install waits for the user to be
  away, and this fork stages a build most days, so the listener runs through
  the working day.
- **Cost:** *computed*: one thread wake per raw input report, which is the
  mouse's polling rate while it moves (1,000 a second on a common gaming
  mouse, up to 8,000), in a terminal that is otherwise idle or in the
  background. Not measured.
- **Fix:** the listener's answer is needed only to tell a keep-awake nudge
  from a person. Unregister (`RIDEV_REMOVE`) on the first human event and
  register again only when `GetLastInputInfo` has been quiet for some
  seconds; a person moving the mouse then costs one event per re-arm, and
  the 50 s nudge is still seen.
- **Risk:** a nudge that lands in the unregistered gap reads as a person,
  which is the safe side the module already takes.
- **Not already filed:** T4566 and T4567 are done; no open task names
  `input_clock` or raw input. Not in the C, I or V files of this audit.

The next free id is PA-R53.

## Checked and found clean

| Checked | Result |
|---|---|
| `gl_trace` on the frame path | 8 lock-free marks a frame; no allocation, no log. |
| `gl_robust.recovering()` | Not on the frame path; one mutex and a clock read per pane open, rebuild poll or release. |
| `comp_hold` with nothing held | One atomic load per commit. |
| T4511's knob removal | No reference left; no event created, no wait. |
| `handoff_veil` timer | 34 ms, at most 15 ticks a pane, killed when no veil is left and at every surrender. |
| `pane_layer_fade` | DWM-run; one 84 ms one-shot timer; superseded fades end first. |
| `pane_arrival_comp` | Effect removed by its sweep timer; no per-frame work. |
| `desk_edge_backstop` | Uploads 128 pixels only on a change. |
| `handoff_profile` laps outside a switch | `show`, `paint`, `flat` and `desk` are armed only inside the adoption (`:146-156`, `:232-254`); a lap on an unarmed table is one null test. |
| `adopt_redraw` | Paints this thread's windows only; skips WebView2's. |
| `comp_tree.Slot.publish` delay | Debug builds only, first publish only (`comp_tree.zig:56-61`). |
| `refreshOcclusionBeforeShow` | Settles the flag without the show-hide-show round trip. |
| `Scrollbar` tree wait | One 500 ms one-shot per held popup, killed when the tree arrives. |

## Not covered

- Nothing was measured. PA-R48's tick time, PA-R50's log share of a switch,
  PA-R51's real buffer set, PA-R52's wake rate and every size audit-13
  listed as needing a box still need one.
- The `pane_stack_*.zig` split and rewrite (pin model, rooms, sweep; about
  2,500 lines), `strip_close.zig`, the shared button files, the sidebar
  files, `update_*` and `portable_migrate.zig`: area W or I. Only
  `window_stack_slide.zig`'s hunks were read.
- `ViewerPane.zig`, `viewer_*.zig`, `viewer_fade_park.zig`,
  `viewer_reveal_wait.zig`: area V.
- T4627's born-parked pane path and T4696's `frame_clock.stalled` callers
  beyond the `window_stack_slide.zig` hunk; `restore_handoff_gate.zig`;
  `app_restore*.zig`; `BannerOverlay.zig`'s 69-line diff;
  `window_pane_handoff.zig:920-1102`; `pane_arrival.zig` (pure rules).
- Whether a flip chain really keeps its last Present across `shrinkSwap`
  while the leaving layer fades (`pane_layer_fade.zig:13-15` says so); a
  film question, T4626.
- `pane_desk.paint`'s memo inside, and which `PaneDesk` buffers are held at
  rest (carried; it bounds PA-R51).
- `WM_ERASEBKGND`'s fill in `app_surface_wndproc.zig` was located
  (`:523`) but not re-read round it for PA-R46.
- Ids audit-8 held as fixed were not traced again.
- macOS and GTK behaviour of the shared `generic.zig` and `src/Surface.zig`
  link changes (`plain_hover` is false there).

## Summary

Counts over the 47 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 21 | 2 (R09, R10) | 22 | 4 (R13, R20, R30, R40) | 0 | 5 (R48..R52) |

- **fixed (all rounds):** 21 (R01, R02, R04-R12, R14-R19, R21-R23, R32).
  None new this round.
- **incomplete:** 2 (R09: T4221 with PA-R43, and now PA-R49's skipped
  release; R10: on PA-R03's tasks)
- **still open:** 22 (R03, R24-R29, R31, R33-R39, R41-R47). R24, R25 and R28
  keep the shape audit-13 called "changed"; no code in them moved.
- **changed:** 4 (R13, R20, R30 as before; R40: the go guard adds up to
  3.3 ms of GUI-thread spin per held grow step, default on, from 1cf7bf5d95)
- **wrong:** 0
- **new:** 5 (R48 P2: pane headers turn every glide tick back into a full
  layout pass; R49 P3: the GPU-reset quarantine drops releases and restarts
  on a late-noticed loss; R50 P3: nine or more log lines inside a workspace
  switch's held span; R51 P3: warm-parked workspaces keep desk buffers and
  card-sized surfaces; R52 P2, area W or I: a raw-input listener wakes on
  every input event once an update is staged)

Fixed (all rounds) 21 / of which incomplete 2 / Still open 22 / Changed 4 /
Wrong 0 / New 5.

**Regressions:** PA-R48 (7cb37ad8c5, T4410, of T2828), PA-R40's longer spin
(1cf7bf5d95, T4511), PA-R49 (22700d46dd, T4676) and PA-R52 (6fca46a8f3,
T4566). Each was a deliberate trade for a visible fix; none has a follow-up
task for its cost.

Task hygiene:

- **T4127 (PA-R32)** is still `todo` with `commits: []`; 98a7284c34 fixed it
  under T4506 (asked for in audit-13).
- **T4529 (PA-C36)** is `todo` against `GHOZTTY_RESIZE_STALE_DROP`, which
  31ed101c18 removed. Close it as moot.
- **T4622** and **T4636** are `done` with `commits: []` (0bdffe1f4d and
  a9bfc50afc carry them). **T3274** is still `done` with `commits: []`
  (carried). **T4615** is `done` with `commits: []` (not this area).
- **T4511** lists only 1cf7bf5d95; 31ed101c18, 9f6f23b922, e672eb2c53 and
  bea53a9cc4 carry it too. **T4506** still lists only 8742edb6f0.
- **T4231 (PA-R40)** does not mention the go guard, which is now part of
  the spin it tracks.
- **T3864 (PA-R28)**: title still says "pays a refused open first" (fixed by
  T4506). **T3299 (PA-R24)** still says "never". **T4123 (PA-R30)** still
  carries the pre-T3096 title. All three carried from audit-13.
- **Stale line cites, still:** T4353 (`Window.zig:23260-23266`, and
  `window_pane_header_cmds.zig:815-849`, now `:840-874`), T4221
  (`Window.zig:15925-15938`), T4187 (`Window.zig:18881-18887`), T3862,
  T3863, T4231. Current places are in "What moved" above.
- The git-ignored build tree `src/apprt/win32/zig-out-perf/` is still
  inside the source folder (carried).

Tracker corrections this implies: file PA-R48 (P2, dep T4353), PA-R49 (P3),
PA-R50 (P3, dep T4257), PA-R51 (P3, with PA-V54) and hand PA-R52 (P2) to
area W or I; close T4127 and T4529; add the go guard to T4231.

Open P0/P1 in this area: none. PA-R48 and PA-R44 (T4353) are the two items
the default configuration pays for on the GUI thread; PA-R52 is the one that
costs while the terminal is idle.
