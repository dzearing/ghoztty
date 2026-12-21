# Audit-13, area W: the win32 frontend (T4356)

- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, input, layout, message loop, timers, polls)
- **Date:** 2026-12-21
- **Audit: audit-13, a re-audit of `../audit-12/W-findings.md`**
  (PA-W01..PA-W38)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2)
- **Input:** `../audit-12/W-findings.md`, `../audit-12.md`, `../README.md`, the
  task files under `docs/design/windows-parity-tasks/`
- **Scope:** `src/apprt/win32/` without the viewer panes (area V), the
  renderer presenters (area R) and the IPC server (area I)
- **Special brief this round:** the pane header paint path, the header drop
  slot timer, pane-drag undo (`MoveUndo.zig`), and the divider-drag and
  resize-drag changes (T4511, T4520 and the commits around them), read for
  GUI-thread cost per mouse move, per paint, and while hidden or
  display-asleep

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-12; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline b48f1993f2..4f4797eecd` (393 commits) and
   `git diff --shortstat b48f1993f2 4f4797eecd -- src/` (132 files,
   +72199 / -56522; 101 of them under `src/apprt/win32/`, +64468 / -50288).
2. 111 commits touch `src/apprt/win32/`. **63 of them only move code**: the
   file-size ratchet split `Window.zig` (to 3487 lines, 40 `window_*.zig`
   files), `App.zig` (to 2316, 19 `app_*.zig` files) and `PaneSidebar.zig`
   (to 1185, 17 `sidebar_*.zig` files). A range diff of those three files is
   a delete and a re-add, so it shows nothing. The other 48 commits were read
   one by one with `git show <commit> -- src/apprt/win32`, which gives each
   behaviour change against the file it was written in. Read in full:
   - workspace switch: 1d44b1b1ae (T3304), 962fa94464 (T4363), 2a6024b038
     (T4425), ac597a0ad9 (T4368, its `Surface.zig` part);
   - header and overlay: 0170a22738 (T4388), 6acd3e23f3 (T4384), b3f2d2a993
     (T4427), 52988912eb (T4426), e8592e67d9 (T4418);
   - divider and grip drags: c76c1787bb (T4294), f21a8a7f28 (T4438),
     456b034c2e (T4436), 6253c90a40, 5f74c0bf51 and ac83cada60 (T3973);
   - window-edge resize: a1c8d94ef0, fb169e1613, bec0f1ed30 and 377e2b2cf3
     (T4229), 59dda97c50 (T4389), f24705e167 (T4392), 54914474b6 (T4366),
     82e612a04b (T4385), f7c2217d3b (T4511, its `Surface.zig` part).
   - By commit message and stat only (correctness fixes on a release or a
     hover, no path added): bd16f8bb4d, 8daf1864ab, 0dc3189768, 1667fef118,
     6b28707a7c, bc86364e53, f4cbe70f87, 8685c96232, 1643c2329e, 5e888673c6,
     97a0070bd2, 2cabdec586, 5784ca88c2, fd61255cae (its font-metric part
     was read), 7c8251172d, 30806e2ac4 and 0d20b2ba28 (their thread and timer
     were read).
3. Read at HEAD for the special brief: `window_pane_header.zig` (whole),
   `window_pane_header_cmds.zig` (the text, key, hit test, tabs, drop slot and
   hover parts), `window_rearrange_drag.zig` (`updateRearrangeDrag`,
   `repaintRearrangeHeaders`), `window_drop_targets.zig` (`collectSlots`,
   `grabHandleProbe`, `dropHeaders`), `MoveUndo.zig` (header, `begin`,
   `commit`, `snapshot`), `window_divider_drag.zig` (`updateDividerHover`,
   `compDragMove`, `preplaceDragVisuals`, `placeDragGutter`,
   `renderDragGutter`, `renderDragBar`, `showPaneFloors`, `endDividerDrag`),
   `window_layout.zig` (`layoutSplitsLive`, `holdDividerFrame`,
   `holdGripFrame`), `window_resize.zig` (`growLatchGuard`, `openingHold`,
   `releaseFrameHold`, `releaseSplitMoves`), `pane_floor.zig`,
   `grip_frame_hold.zig`, `drag_bar_backing.zig` (header and `fill`), the
   `WM_MOUSEMOVE`, `WM_SETCURSOR` and `WM_TIMER` arms of `window_wndproc.zig`.
4. Counted, base against HEAD, in the area's files without `Viewer*`,
   `viewer_*`, `Ipc*`, `ipc_*`: `SetTimer(` 80 -> 81, `Thread.spawn(`
   39 -> 40, `FrameClock.arm(` 22 -> 22, `spinLoopHint` 4 -> 5, `waitCommit()`
   1 -> 2, `CreateSolidBrush(` 56 -> 56, `CreatePen(` 26 -> 26,
   `CreateRoundRectRgn(` 15 -> 15, `CreateRectRgn(` 25 -> 27 (one in a test).
   Each new one was located and read.
5. Not read (other areas): `ViewerPane.zig`, `ViewerResourceServe.zig`,
   `ViewerImageDecode.zig`, `ViewerDocumentRead.zig`, `worker_handoff.zig`,
   `viewer_toc_comp.zig` (area V: T3310, T3311, T3308, the viewer halves of
   T4368, T4377, T4425); `ipc_workspaces.zig` (area I);
   `src/renderer/comp_stale_drop.zig` and `OpenGL.zig` (area R: T4511);
   `gl_pixel_format.zig` (T4506, a startup path).
6. Task states from the task files' front matter (status, commits).
7. Every cited function was located again at HEAD by name, because every
   `Window.zig`, `App.zig` and `PaneSidebar.zig` cite in audit-12 now points
   at another file. The table marks which lines were re-read this round.

## What moved since audit-12

**One PA-W id moved: PA-W20 is fixed in part** (1d44b1b1ae, T3304, `done`).
Its remainder has two new tasks, T4361 and T4362.

**Two ids changed size:** PA-W33 is larger (a1c8d94ef0 narrowed the release
band; cost quoted from T4389), PA-W37 is smaller per pass (0170a22738,
T4388). PA-W10's count is corrected upward; its code did not change.

**Defaults that flipped in the range** (each was a knob in audit-12):

| Default now | Commit, task | What it puts on the default path |
|---|---|---|
| No redirection surface (`chrome_comp.zig:137`, `noredir_default_on = true`) | e8592e67d9, T4418 | Every window-owned pixel reaches the screen through the compositor only; `Window.clipBox` (`window_caption.zig:918`) and a pane floor per terminal (`pane_floor.zig`) exist because of it |
| The dragged gutter as its own visual (`window_divider_drag.zig:911`) | c76c1787bb, T4294 | PA-W40 below |
| The grip hold, in the `split` order (`grip_frame_hold.zig:72`) | 5f74c0bf51, 6253c90a40, T3973 | PA-W39 below |
| The drag bar's opaque backing (`drag_bar_backing.zig:30`) | f21a8a7f28, T4438 | Part of PA-W40 |

**Every cite in audit-12 moved to another file.** The map, by function:

| Function | audit-12 | HEAD |
|---|---|---|
| `createTabFont` | `Window.zig:2435` | `window_chrome_theme.zig:565` |
| `paintAlphaCorrect` | `Window.zig:2244` | `window_chrome_theme.zig:361` |
| `releaseWindowBound` | `Window.zig:3056` | `window_lifecycle.zig:778` |
| `scheduleSidebarSync`, the coalesced sync | `Window.zig:3859` | `window_pane_sidebar.zig:81`, `:99-115` |
| `applyView` | `Window.zig:5554` | `window_tab_close.zig:462` |
| `collectSlots`, `grabHandleProbe`, `dropHeaders` | `Window.zig:6081`, `:6282`, `:6630` | `window_drop_targets.zig:107`, `:316`, `:671` |
| `repaintRearrangeHeaders` | `Window.zig:7396` | `window_rearrange_drag.zig:608` |
| `window_timer_ids`, `WindowBound`, `surrenderWindow`, `adoptWindow`, `paneHeaderOn`, `headerStyle` | `Window.zig:8611`-`:9115` | `window_pane_handoff.zig:89`, `:101`, `:240`, `:309`, `:669`, `:678` |
| `heroSnapTick` | `Window.zig:9716` | `window_hero.zig:593` (armed `:847`) |
| `layoutSplitsLive`, `holdDividerFrame` | `Window.zig:10010`, `:10053` | `window_layout.zig:73`, `:117` |
| `deskFadeTick` | `Window.zig:11825` | `window_overlays.zig:860` |
| `stackGrid`, `stackGridShifted` | `Window.zig:13876`, `:13921` | `window_stack_state.zig:160`, `:205` |
| `paintMovedBands`, `reseedPaintedHeaders`, `paintStripBandsAndNames`, `invalidateTuckedStripName` | `Window.zig:15988`, `:16330`, `:16660`, `:17148` | `window_gutters_strips.zig:93`, `:437`, `:767`, `:1255` |
| `syncLightsApart`, `overlayPass`, `rearrangeHeadersBox` | `Window.zig:18076`, `:18294` | `window_desk_paint.zig:715`, `:896`, `:998` |
| the pane-header painters | `Window.zig:18874`-`:19018` | `window_pane_header.zig:230`-`:758` |
| `abbreviateHome`, `paneHeaderText`, `notePaneHeaderStale`, `hitTestRearrangeHeader`, `paneHeaderTabs`, `measureHeaderTabTitle`, `headerRestTabsIn`, the slot clock, `updateRearrangeHover` | `Window.zig:19288`-`:19803` | `window_pane_header_cmds.zig:485`, `:505`, `:561`, `:605`, `:655`, `:678`, `:732`, `:815`-`:858`, `:989` |
| `hitTestDivider` | `Window.zig:19823` | `window_gutter_input.zig:33` |
| `chromeIdleTrimTick`, `renderDragGutter` | `Window.zig:20976`, `:21386` | `window_divider_drag.zig:537`, `:1005` |
| `onPaneTitleChanged`, `chromeDirtySpans`, `invalidateTabBar`, `invalidateCaption` | `Window.zig:23266`, `:23417`, `:23425`, `:23453` | `window_titles.zig:678`, `:835`, `:843`, `:871` |
| `measureTitleText`, `chromeBandReach` | `Window.zig:23751`, `:24225` | `window_caption.zig:500`, `:998` |
| the tab painters' regions and brushes | `Window.zig:24725`, `:24746` | `window_tab_bar_paint.zig:506`, `:527` |
| the full-screen timer, `fullscreenPollTick` | `Window.zig:24973`, `:25025` | `window_sizing.zig:244`, `:296` |
| `growLatchGuard`, `releaseFrameHold`, `dropDeskCanvas` | `Window.zig:25576`, `:25665`, `:25990` | `window_resize.zig:632`, `:789`, `:1219` |
| the timer dispatch, the `growLatchGuard` call | `Window.zig:28351`-`:28560` | `window_wndproc.zig:524-604`, `:766` |
| `pollVisibility`, `visibilityPollParks` | `App.zig:1692`, `:1723` | `app_lifecycle.zig:440`, `:471` |
| the watchdog start, `routeGrabLeave` | `App.zig:2712`, `:3038` | `app_run.zig:352`, `:678` |
| `syncSessionLayout`'s persistence-off branch | `App.zig:3471` | `app_layout_sync.zig:280-281` |
| `showWorkspace` | `App.zig:8728` | `app_workspace.zig:329` |
| `rearmConfigWatch` | `App.zig:12241` | `app_update_check.zig:364` |
| `sheenText` | `PaneSidebar.zig:4895` | `sidebar_paint_rows.zig:105` |
| `ensureMaterial` (PA-W11) | `PaneSidebar.zig:6093` | `sidebar_paint_tiles.zig:310` |
| `parkWindow`, `keyModeSnapshot`, `snap_repeating` | `Surface.zig:1785`, `:7722`, `:726` | `Surface.zig:1813`, `:7830`, `:746` |
| `IdleTrim`, `deskUpload`, `idleTrimTick`, `lightsUpload` | `chrome_comp.zig:1164`, `:1742`, `:1828`, `:2169` | `chrome_comp.zig:1362`, `:1947`, `:2033`, `:2374` |

No diff in the range (`git diff --stat` empty): `PaneGrabHandle.zig`,
`pane_grab_handle.zig`, `SettingsWindow.zig`, `config_watch.zig`,
`hang_watchdog.zig`, `layout_writer.zig`, `pane_pool.zig`,
`KeyStateIndicator.zig`, `sheet_workers.zig`, `HeroCarousel.zig`,
`hero_tile_card.zig`, `PaneDesk.zig`, `system_colors.zig`,
`session_layout.zig`, `CompDragThread.zig`, `tab_title_width.zig`,
`MoveUndo.zig`, `header_drop_slot.zig`, `fullscreen_exit.zig`,
`activity_sample.zig`, `BannerOverlay.zig`.

**Tasks for PA-W ids still `todo` with `commits: []`:** T3305, T3306, T3307,
T3866, T3867, T3868, T4125, T4130, T4131, T4181, T4187, T4188, T4192, T4193,
T4212, T4231, T4232, T4233, T4241, T4254, T4353, T4354, and the new T4361 and
T4362.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means no commit in
the range changed the mechanism (a file move is not a change). "Re-read" marks
lines read at HEAD this round.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | Fixed (90e57ab70, T2985; 140e512323, T3075), unchanged | `src/os/thread_stack.zig` | One `std.Thread.spawn` was added in the area: `app_launch.zig:394` (T4372's owner probe), with an explicit 256 KB stack, in the second-launch process only | closed |
| PA-W02 | Fixed (2fe99e84f, T2986), unchanged | `window_resize.zig:1219` (`dropDeskCanvas`) | Moved, not edited | closed |
| PA-W03 | Fixed, complete (T2987, T3117, T3143), unchanged | `chromeBandReach` `window_caption.zig:998`; the paint's grid scope `:940-941` (re-read); the width cache `window_tab_bar_paint.zig:358` (re-read) | Unchanged. The carried note still stands: `tab_title_widths` has two uses in the tree (`Window.zig:1908`, `window_tab_bar_paint.zig:358`) and neither is a `clear()`; `createTabFont` (`window_chrome_theme.zig:565-577`, re-read) does not drop it | closed |
| PA-W04 | Fixed (f51045ceb, T2988), unchanged | `window_gutters_strips.zig:1255`; the title path `window_titles.zig:678-689` (re-read) | Unchanged. The header half is PA-W37 | closed |
| PA-W05 | Fixed (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` | Tooling, not re-read | closed |
| PA-W06 | Fixed (c23205794, T2990; 36e677db95, T3122), unchanged | `activity_sample.zig` | File unchanged | closed |
| PA-W07 | Fixed (f96c6723d6, T2991; T4240), unchanged | `app_lifecycle.zig:440-463` (re-read), `:471` | Moved, not edited | closed |
| PA-W08 | Fixed-incomplete, remainder unchanged | `pane_grab_handle.zig:231-239` (file unchanged); `window_drop_targets.zig:316-345` (re-read: `self.headerStyle() != null` is `suppressed`'s first argument `:326`; `collectPaneSlots` `:343`) | As audit-12 left it: with the pane header on, the 50 ms poll serves a handle that cannot appear, and each tick builds the grid. Computed: 20 wakeups and 20 grid builds a second for 10 ticks after each pointer move, and for as long as the pointer rests over a viewer | T4233 (todo P3). Its fix text still lacks "stop the poll while `probe.suppressed`" |
| PA-W09 | Fixed (3a599e2ce9, T2993), unchanged | `system_colors.zig:72`, `:191` | File unchanged | closed |
| PA-W10 | Fixed-incomplete; **Changed: audit-12's count was low** (no code change) | `stackGrid` `window_stack_state.zig:160-165` (re-read); the two scopes `window_gutters_strips.zig:95-96`, `window_caption.zig:940-941` (re-read: still the only two `beginPaintGrid` calls); `collectSlots` `window_drop_targets.zig:122` (re-read) | See the note below the table. Computed: 6 to 8 heap grid builds per pointer move over the window's own pixels (audit-12 said 2), 4 to 5 over the tab strip, one per layout pass in `reseedPaintedHeaders` (`window_gutters_strips.zig:437-441`, re-read; in the elevated style nothing reads the record, `:394-395`), one more per divider-drag move (PA-W40) | T4192 (todo P3). Its title cite `Window.zig:13131` is `window_stack_state.zig:205`. Add the `WM_SETCURSOR` arm |
| PA-W11 | Fixed (c0141b7d82, T2995), unchanged | `sidebar_paint_tiles.zig:310` (`ensureMaterial`) | Moved, not edited | closed |
| PA-W12 | Fixed (ce6ebe5701, T2996), unchanged | `window_gutters_strips.zig:767` | Moved, not edited | closed |
| PA-W13 | Fixed (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356` | File unchanged | closed |
| PA-W14 | Fixed-incomplete, **Changed: remainder slightly larger** | old sites `window_tab_bar_paint.zig:506` (`CreateRoundRectRgn` per tab), `:527`; `window_caption.zig:739`, `:748`, `:762`, `:771`, `:863`, `:1192`; header sites `window_pane_header.zig:352`, `:382`, `:702`, `:744` (`CreateSolidBrush`), `:613` (`CreateRoundRectRgn` per pane tab), `:650`, `:718`, `:746` (`CreatePen`); `window_gutters_strips.zig:464` (all re-read) | The counts of `CreateSolidBrush`, `CreatePen` and `CreateRoundRectRgn` in the area are the same as at b48f1993f2 (Method 4). One site is new: on a window with no redirection surface (now the default) `clipBox` creates and deletes a region for every `GetDC`-pass call whose DC is not the `BeginPaint` one (`window_caption.zig:925-928`, re-read). Computed: one region per `clipBox` call in a moved-bands or header pass | T4193 (todo P3). Its cites `Window.zig:22297`, `:22318` are `window_tab_bar_paint.zig:506`, `:527` |
| PA-W15 | Fixed (b8d2947706, T2999), unchanged | `Surface.zig:1083` (re-read: `errdefer closeSyncEvents(...)`), `window_tab_open.zig:375`, `:382` | T4511's new event has its own `errdefer` (`Surface.zig:1084-1085`, re-read), and is only created with the knob on | closed |
| PA-W16 | Fixed (b96d0604d1, T3000), unchanged | `Surface.zig:1813-1831` (`.carries_format` `:1827`, re-read) | +28 | closed |
| PA-W17 | Fixed (99efd0c58, T3095), unchanged | `sheet_workers.zig` | File unchanged | closed |
| PA-W18 | Fixed (cb15a776e1, T3143), unchanged | `window_titles.zig:835`, `:843`, `:871` | Moved, not edited | closed |
| PA-W19 | Fixed (a32359b6ee, T3144), unchanged | `Surface.zig:746`, `:3179`, `:3351`, `:3375` | +20 / +40 | closed |
| PA-W20 | **Fixed-incomplete (1d44b1b1ae, T3304)** | `giveBuffers` `window_pane_handoff.zig:189-203`, `takeBuffers` `:212-226`, the hand-over `:290`, `:323`; still rebuilt: the sidebar, the grab handle and the resize overlay `:265-276`, the chrome host `:326-330`, the fonts `:333`, and through `releaseWindowBound` (`window_lifecycle.zig:778`) the pane desk (all re-read) | The five window-sized paint buffers now travel with the window. Quoted from the commit: a switch measured 84 ms before and 71 ms after on ReleaseSafe (Debug 38.5 -> 32 ms); "the pane desk and chrome host are still rebuilt". 2a6024b038 (T4425) and ac597a0ad9 (T4368) add a per-pane visual drop on surrender (`:167-168`) and a `resyncPaneTree` on adopt (`:383`): correctness, and inferred small | T3304 done. Remainder: **T4361** (pane desk, todo P2), **T4362** (chrome host, todo P2) |
| PA-W21 | Still open | `Surface.zig:1813-1835` (`parkWindow`, re-read); `pane_pool.zig:34` (`capacity = 16`, re-read) | Unchanged | T3305 (todo P3); its title cite `Surface.zig:1554` is `:1813` |
| PA-W22 | Still open | `HeroCarousel.zig:141` (`paint`) | File unchanged | T3306 (todo P3) |
| PA-W23 | Still open | `window_overlays.zig:860-881` (`deskFadeTick`, re-read: `repaintPaneDesk()` and `sb.repaint()` per frame `:879-880`) | Moved, not edited | T3307 (todo P3); its title cite is `window_overlays.zig:860` |
| PA-W24 | Still open | `SettingsWindow.zig:2270` (`installedShells`) | File unchanged | T3866 (todo P3) |
| PA-W25 | Still open | `PaneDesk.zig:3381`, `:3396` (file unchanged); `chrome_comp.zig:2374` (`lightsUpload`); `window_desk_paint.zig:715-725` (`syncLightsApart`, re-read), `:730-745` | Unchanged | T3867 (todo P2) |
| PA-W26 | Still open | `pane_sidebar.zig:580` (`max_items = 512`, re-read) | The file's +46 is T4378's `opticalDrop` | T3868 (todo P3) |
| PA-W27 | Still open | `config_watch.zig:44` (`max_watched = 8`, re-read); `app_update_check.zig:364` | Unchanged | T4130 (todo P3) |
| PA-W28 | Still open | `sidebar_paint_rows.zig:105` (`sheenText`, start re-read) | Moved, not edited | T4131 (todo P3) |
| PA-W29 | Still open | `chrome_comp.zig:98` (`default_on = true`), `:1947` (`deskUpload`), `:1957` (re-read: the surface is rebuilt only on a size change) | Unchanged. T3304 hands the CPU-side overlay across a switch, not this surface | T4125 (todo P2), T4181 (todo P3) |
| PA-W30 | Still open | `chrome_comp.zig:1362` (`IdleTrim`), `:2033-2049` (`idleTrimTick`, re-read); `window_divider_drag.zig:537-543` (re-read), dispatched `window_wndproc.zig:599-601` (re-read) | Unchanged | T4187 (todo P3) |
| PA-W31 | Still open | `hang_watchdog.zig:37` (`poll_ms = 1_000`), `:79` (256 KB stack), `:98` (file unchanged); `app_run.zig:352` (re-read) | Unchanged | T4188 (todo P3); its title cite `App.zig:2653` is `app_run.zig:352` |
| PA-W32 | Still open | `Surface.zig:7830-7838` (`keyModeSnapshot`, re-read: `lockPriority` / `unlockPriority`) | Unchanged | T4212 (todo P3); its cite `:7675` is `:7830` |
| PA-W33 | Still open, **Changed: larger** | `window_resize.zig:632-685` (`growLatchGuard`, re-read; the spin `:673-679`), called `window_wndproc.zig:766`; the band `resize_burst.zig` (`release_ahead_min_us = 800`, `release_ahead_max_us = 4000`, `release_ahead_aim_us = 2400`; `frame_span_first_us = 6000`) | a1c8d94ef0 (T4229) narrowed the band a release may land in from 0.3-5.5 ms to 0.8-4.0 ms, so more steps wait, and each wait is a spin. Quoted from T4389: the viewer scene's grow step went from 22.3 ms to 24.4-25.3 ms (44 -> 40 fps), and "the guard spun on 26 of 41 viewer grow steps for 5.4 ms on average". 59dda97c50 (T4389) adds `GHOZTTY_RESIZE_HIGH_AIM=1` (`window_resize.zig:649-652`, `:692-700`), which shortens each spin by 0.7 ms; off until a night film passes it. A second spin, `openingHold` (`:726-755`, up to two compose periods on a drag's first three steps), is off by default (377e2b2cf3) | T4231 (todo P2): its cite `Window.zig:23180-23224` is `window_resize.zig:632-685`. T4389 (todo P1) owns the regression |
| PA-W34 | Still open | `app_layout_sync.zig:280-281` (re-read: `session_layout.clear(gpa, self.layoutWriter());`); `session_layout.zig:700-708` (file unchanged) | Moved, not edited | T4232 (todo P3); its cite `App.zig:3430` is `app_layout_sync.zig:281` |
| PA-W35 | Still open | armed `window_sizing.zig:244`, killed `:252`, `fullscreenPollTick` `:296-301` (re-read), dispatched `window_wndproc.zig:595-597` | Moved, not edited | T4254 (todo P3) |
| PA-W36 | Still open | `window_hero.zig:593-607` (re-read: `if (hidden) return;` `:607`), armed `:847`, dispatched `window_wndproc.zig:543-545`; `HERO_SNAP_INTERVAL_MS` `Window.zig:1528` | Moved, not edited | T4254 (todo P3) |
| PA-W37 | Still open, **Changed: smaller per pass** | `window_titles.zig:684` (re-read), `notePaneHeaderStale` `window_pane_header_cmds.zig:561-571` (re-read), the sync `window_pane_sidebar.zig:112-115` (re-read), `repaintRearrangeHeaders` `window_rearrange_drag.zig:608-635` (re-read), `paintMovedBands` `window_gutters_strips.zig:93-126` (re-read) | Rate and gate are as audit-12 read them: up to 4 passes a second, every header, and the only gate is the pane's `IsWindowVisible` (`:563`), not `self.occluded`. The pass itself got cheaper: 0170a22738 (T4388) makes the overlay pass paint only the headers' own box (`overlayPassRects`, called `window_desk_paint.zig:903`), remembers where the overlay has ink so an erase elsewhere uploads nothing, and caches the header glyph's mask (`sidebar_symbol_dc.zig`). Quoted: the pass "processed the whole desk (~800K pixels) to redraw a 38-pixel header row"; a Debug grow step went 13.5 ms -> 5.8-6.2 ms. In the flat style (b3f2d2a993) the repaint is clipped to the headers' box (`window_rearrange_drag.zig:622-631`) | T4353 (todo P2). Its cite `Window.zig:23260-23266` is `window_titles.zig:678-684` |
| PA-W38 | Still open | `abbreviateHome` `window_pane_header_cmds.zig:485-490` (re-read: `getEnvVarOwned(..., "USERPROFILE")` `:488`), `paneHeaderText` `:505`, `paneHeaderTabs` `:655-674` (re-read), `measureHeaderTabTitle` `:678-694` (re-read: `GetDC` `:687`), `headerRestTabsIn` `:732-745`, `dropHeaders` `window_drop_targets.zig:671-710` (re-read) | Unchanged | T4354 (todo P3). Its cites are `window_pane_header_cmds.zig:485-488`, `:687` |

No item is **wrong**.

### PA-W10: the pointer-move count, read again

Audit-12 counted "one more grid build per mouse move over the window's own
pixels (two over the pane area)". Reading both message arms at HEAD gives
more. None of this code changed in the range; the count was low.

- `WM_SETCURSOR` reaches the top-level window for every pointer move over its
  own pixels (headers, gutters, the desk margin, the tab strip). A terminal
  pane answers its own (`Surface.handleSetCursor`, `Surface.zig:4256`), so
  moves over terminal text do not get here. The arm
  (`window_wndproc.zig:1313-1378`) calls, in order and outside any grid
  scope: `hitTestDivider` (`:1339`; builds at `window_gutter_input.zig:41`
  once the tab is visibly split), `stackStripAt` (`:1354`; builds at
  `window_gutters_strips.zig:1273`), `hitTestStackGrip` (`:1361`; builds at
  `window_gutter_input.zig:79`), `hitTestRearrangeHeader` (`:1373`; builds in
  `collectPaneSlots`).
- `WM_MOUSEMOVE` (`:1280-1297`) then calls `updateDividerHover`
  (`window_divider_drag.zig:63-81`: `hitTestDivider` `:76`,
  `hitTestStackGrip` `:79`, `stackStripAt` `:80`) and `updateRearrangeHover`
  (`window_pane_header_cmds.zig:989-990`).
- **Cost (computed, not measured):** over a header or a gutter, 8 grid
  builds per pointer move on a split tab and 6 on a one-pane tab; over the tab
  strip, 5 and 4. Each build allocates (`pane_stack_grid.buildWith`,
  `window_stack_state.zig:234`). `grid_cost` (`:214-221`) already counts
  builds and their time under the resize trace; reading it over a pointer
  sweep gives the number.
- **Fix:** open one grid scope around each of the two arms
  (`beginPaintGrid` / `endPaintGrid` is nestable and lends the grid), which
  takes 8 to 2; better, keep the last grid until the next layout or focus
  change, which takes it to 0.

## Fix-commit review

### 1d44b1b1ae (T3304): PA-W20, part

- **What it does:** `surrenderWindow` moves the caption mirror, the caption
  and strip double buffers, the desk overlay and the overlay scratch into
  `WindowBound.buffers`; `adoptWindow` takes them, marks the caption mirror
  invalid and resets the overlay (`window_pane_handoff.zig:212-226`).
- **Complete for what it names.** `takeBuffers` frees the adopter's own
  buffers first, so nothing leaks; the handed overlay is `reset()`, so the
  adopter cannot show the surrendering workspace's ink.
- **Left behind:** everything else `releaseWindowBound` frees (the pane desk,
  T4361) and the chrome host with its device objects (T4362). Quoted from the
  commit: freeing the desk overlay alone was ~5.8 ms of a switch.
- **Added on the hot path:** three `Instant.now()` calls and one `log.info`
  per switch (`app_workspace.zig`, `showWorkspace`). Negligible.
- **Tests quoted, not run:** single-window-mode B4b ("the caption buffer
  handle travels 4 of 4; 0 of 4 on a build without it").

### 0170a22738 (T4388): the header overlay pass (touches PA-W37)

- **A real gain as read.** `chrome_comp.overlayPassRects` separates what the
  painters repaint from what is uploaded; `Overlay.inked` makes an erase
  outside the ink a no-op; the row loops run 8 pixels at a time.
- **Risk read and found handled:** a pass whose clip does not bound its
  painters still paints everything it uploads (`clip_bounds_painter` is true
  only for the moved-bands pass, `window_gutters_strips.zig:117`).
- **Left behind:** the pass still runs for every header when one title
  changed, and still runs unseen (PA-W37's two open halves).

### a1c8d94ef0, bec0f1ed30, fb169e1613, 377e2b2cf3 (T4229): the grow latch's band

- A correctness fix for filmed frames, paid for in GUI-thread spin: see
  PA-W33. T4389 quotes the cost and holds the candidate that gives part of it
  back. **This is the one perf regression in the range, and it is tracked.**
- `openingHold` is compiled in and off; while off it is two flag tests per
  step (`window_resize.zig:727-729`).

### f24705e167 (T4392): one-click resizes wait three frames

- A maximize, the restore out of one, and a DPI change raise the layout
  pass's frame-wait budget from 16 ms to `drag_perf.discrete_wait_ms`
  (48 ms, `drag_perf.zig:53`). Computed: the GUI thread can block up to 48 ms
  once per such click. By design, and the same budget a tab switch has had
  since T2738. Not a finding.

### 6acd3e23f3 (T4384): header bands erased on every desk paint

- Every desk paint on the compositor now erases every header band on the
  overlay, where it is and where it was, not only on a changed-only paint.
  With `Overlay.inked` (T4388) the erase is bounded by the ink. Inferred
  small. Its oracle (`overlayCheck`, `window_desk_paint.zig:921`) is one
  cached flag test while off.

### 54914474b6 (T4366): glass panes fill with the sheet

- See PA-W41 for what it holds. Per drag tick the strips are a few pixels
  wide, so the per-pixel sheet is small there.
- `syncGlassBackdrops` now builds each glass pane's `spec` before the key
  check (`window_desk_paint.zig:1143`), on every desk paint. One palette
  lookup and a struct copy per pane. Negligible.

### 456b034c2e (T4436): pane floors

- One composition target and one visual per terminal pane on a window with a
  backstop (`pane_floor.zig`, made in `Surface.syncTreeVisual`). They show
  the backstop's one pixel, so they hold no surface of their own. Rooted only
  while a divider or grip drag is live: `showPaneFloors`
  (`window_divider_drag.zig:1280-1293`) walks every tab's tree at the start
  and the end of a drag and commits once. Not per move. Clean.

### 82e612a04b (T4385): a growing neighbour resizes as the glide starts

- `placeGrid` adds one `childClientRect` per sliding pane per glide frame to
  decide `flush_next_resize`. Inferred negligible. The resize it flushes was
  already happening, 100-200 ms later.

## New findings

### PA-W39: every blade fold or unfold step now blocks the window thread until DWM has taken the commit

- **Priority:** P3. **Confidence:** high on the code; the wait's length is
  inferred. **From:** 5f74c0bf51, ac83cada60, 6253c90a40 (T3973), the grip
  hold made default in the `split` order.
- **Where:** `src/apprt/win32/grip_frame_hold.zig:72` (`default_mode =
  .split`), `window_layout.zig:118` and `:168-183` (`holdGripFrame`),
  `window_resize.zig:820-823` and `:877-924` (`releaseSplitMoves`),
  `chrome_comp.zig:3138-3140` (`waitCommit`).
- **Code relied on:**

  ```zig
  // window_resize.zig:913-914
  host.releaseHold() catch self.deskVisualFailed();
  host.waitCommit();
  ```

- **What happens:** during a grip drag, each layout pass holds every card
  move and the chrome's commits (`holdGripFrame`), then `releaseSplitMoves`
  moves the shrinking windows, commits the desk with the growing cards'
  visuals, calls `IDCompositionDevice::WaitForCommitCompletion` on the window
  thread, and only then moves the growing windows. A step with no growing
  card on the tree path returns before the wait (`:895`), but a fold or an
  unfold almost always grows one card as it shrinks another.
- **Cost (inferred, not measured):** the window thread sleeps until the
  compositor has processed the commit, which can be up to one compose period
  per step (16.7 ms at 60 Hz, 8.3 ms at 120 Hz). It is a sleep, not a spin.
  It caps a grip drag's step rate near the display's rate, and no input or
  timer is served during it. `splitGrowingCard` (`:929-942`) adds one tree
  walk and one `childClientRect` per held move.
- **Why it is P3 and not higher:** it is the trade the task chose and
  filmed. Quoted from `grip_frame_hold.zig`: bar-less frames `split` 1 of
  328, `moves` 4-5 of ~320, no hold 20 of 323. No one has reported a slower
  fold.
- **Fix:** measure first: the grip stamps exist (`gripStamp("split-commit")`
  to `"split-taken"`, `:912-915`) and need `GHOZTTY_STACK_TRACE`. If the wait
  is a large share of a step, skip it when the step's growth is under a pixel
  threshold, or when a newer `WM_MOUSEMOVE` is already queued
  (`newerMoveQueued`, `window_divider_drag.zig:417`).
- **Duplicate elsewhere:** none known. `GHOZTTY_GRIP_FRAME_HOLD=desk` has
  the other `waitCommit` (`:807`) and is not the default.

### PA-W40: every pointer move of a divider drag renders the gutter picture again, uploads it, and builds one more grid

- **Priority:** P3. **Confidence:** high on the code; the cost is computed.
  **From:** c76c1787bb (T4294, the knob made default), f21a8a7f28 (T4438),
  bd16f8bb4d (T4440). Audit-12 named it while it was off: "worth a cached
  surface before it is made the default".
- **Where:** `src/apprt/win32/window_divider_drag.zig:341` (the move),
  `:427-428` (`compDragMove`), `:806-813` (the call), `:956-989`
  (`placeDragGutter`), `:1005-1040` (`renderDragGutter`), `:1054-1077`
  (`renderDragBar`); `chrome_comp.zig:2739-2784` (`gutterUpload`),
  `:2509-2546` (`drawRect`).
- **Code relied on:**

  ```zig
  // window_divider_drag.zig:972-974
  const px = (if (elevated) self.renderDragBar(r, gr, axis) else self.renderDragGutter(r)) orelse return null;
  defer self.app.core_app.alloc.free(px);
  const vis = host.gutterUpload(px, r.left, r.top, w, h, elevated) catch return null;
  ```

- **What happens:** `preplaceDragVisuals` runs on every `WM_MOUSEMOVE` of a
  divider drag, before the coalescer decides whether the layout pass runs
  (`compDragMove`). With no viewer on show it calls `placeDragGutter`, which
  has no memo:
  1. Elevated (the default): `renderDragBar` builds its own grid
     (`:1055`) although its caller holds one (`:671`), allocates a
     gutter-sized buffer, copies the desk's pixels into it
     (`drag_bar_backing.fill`), copies the two cards' rims, paints the bar.
  2. Flat: `renderDragGutter` allocates the buffer, creates a memory DC and
     a DIB section, runs the whole `paintDividers` into it (which builds
     another grid and creates two brushes, `window_gutters_strips.zig:167`,
     `:171`, `:180`), then copies and frees.
  3. `gutterUpload` draws the whole picture into the surface
     (`BeginDraw` / `UpdateSubresource` / `EndDraw`) and sets the offset,
     under the drag composition thread's device lock (`:697-699`).
- **Cost (computed, not measured):** per pointer move, one heap buffer of
  gutter width x pane height (a 14 px gutter beside a 1300 px pane is about
  18K pixels, 73 KB), one or two grid builds, one GPU upload of the same
  size, and in the flat style a DC and a DIB section. The drag thread waits
  on the lock for the length of it; that thread exists to keep the edge
  moving between passes.
- **Fix:** keep the rendered picture while its inputs hold (size, scale,
  bar colour and strength; in the backed case the desk generation and the
  gutter's place), and when only the place changed write the offset alone -
  the drag thread already slides the visual. Hand `renderDragBar` its
  caller's grid.
- **Risk:** low for the flat picture, which does not depend on the place.
  The backed elevated bar carries the desk's gradient at its place, so it
  must be re-rendered when the gutter moves across a gradient; a memo keyed
  on the place still saves every move that does not move it.
- **Duplicate elsewhere:** the grid build is also PA-W10's.

### PA-W41: a glass pane's first erase leaves it holding a pane-sized fill buffer for the life of the pane

- **Priority:** P3. **Confidence:** high on the code; that the first erase
  runs with the glass slice already set is inferred from the commit's own
  comment, not traced. **From:** 54914474b6 (T4366). Area M may hold the
  same item.
- **Where:** `src/apprt/win32/app_surface_wndproc.zig:514-526` (the erase),
  `Surface.zig:6133-6142` (`paintBackgroundRect`), `:6147-6182`
  (`paintGlassRect`), `:503` (`fill_sheet_buf`), `:1628-1631` (freed in
  `deinit` only); `window_desk_paint.zig:1143` (the slice is set).
- **Code relied on:**

  ```zig
  // Surface.zig:6160-6165
  const n: usize = @intCast(rw * rh);
  if (self.fill_sheet_buf.len < n) {
      const next = std.heap.page_allocator.alloc(u32, n + n / 4) catch return false;
      if (self.fill_sheet_buf.len != 0) std.heap.page_allocator.free(self.fill_sheet_buf);
      self.fill_sheet_buf = next;
  }
  ```

- **What happens:** a pane's `WM_ERASEBKGND` fills its whole client rect
  until its first frame is presented (`has_presented_frame` is set once,
  `Surface.zig:8163`, and never cleared). On the default look (elevated,
  `macos-pane-glass = true`, opaque window) that fill is now the glass
  sheet: a per-pixel compose of the whole pane on the window thread, into
  `fill_sheet_buf`. The buffer only grows and is freed with the pane. After
  the first frame it is used for resize strips a few pixels wide.
- **Cost (computed, not measured):** for a 1700 x 1300 pane, 2.21 M pixels
  x 1.25 x 4 bytes = 11 MB of committed memory held per pane until it
  closes, and one whole-pane sheet compose on the window thread at pane
  open. Before, the erase was one `FillRect`.
- **Fix:** free the buffer when a fill ends if it is far larger than the
  strips a drag needs (or after the first presented frame), and cap what a
  strip fill keeps; or fill the first erase in bands with a strip-sized
  buffer.
- **Risk:** low.
- **Measure with:** private bytes before and after opening a glass pane at
  a large size, against `GHOZTTY`-less solid style; the per-type census of
  T3120 does not see `page_allocator` blocks.

Candidates read and dropped: the header slot timer (see below); `MoveUndo`
(per drop, see below); `noteHeaderSlot` on every pane-drag move (two null
tests per window with no slot open, `window_pane_header_cmds.zig:770-772`;
with one open its grid builds and measures are PA-W10's and PA-W38's);
`ConfirmDialog`'s new watch timer (bounded by the hung-owner dialog,
`confirm_dialog_window.zig:645`); the owner-probe thread (second-launch
process only); the quit deadline now armed on every quit (teardown only);
`debugNoTextLift` reading the environment per font build
(`sidebar_drop_paint.zig:334`: compiled out of ReleaseFast, and called from
`ensureFonts` only); `stackGlideMs` reading two environment variables per
glide plan (per glide, not per tick); T4511's `resize_wake` event (created
only with `GHOZTTY_RESIZE_STALE_DROP=1`); `anyViewerShown` and
`holdDividerFrame` walking the tree with `IsWindowVisible` once per drag
move; the stack arrays of `updateRearrangeDrag` (not initialised in a release
build).

## Checked and found clean

- **The pane header paint path** (`window_pane_header.zig`): no allocation,
  no timer, no clock read. Per header: two brushes created and deleted
  (`:352`, `:382`; PA-W14), one `paneHeaderText` (PA-W38), the glyph from a
  per-thread mask cache since T4388, three or four `DrawTextW` calls (one of
  them a measuring `DT_CALCRECT`, `:525`). The two `log.debug` lines
  (`:678`, `:757`) evaluate arguments only in a debug build.
- **The header drop slot timer** (`window_pane_header_cmds.zig:815-858`):
  armed only when a slot opens, moves or starts closing (`:812`); each tick
  repaints the headers; it kills itself on the first tick where nothing moves
  (`:845-847`); `clearHeaderSlots` kills it when the drag ends (`:856`),
  called for every window from `endRearrangeDrag`
  (`window_rearrange_drag.zig:650`); it is in `window_timer_ids`
  (`window_pane_handoff.zig:95`), so a workspace switch kills it. A slide
  lasts `header_drop_slot.slide_ms` = 200 ms. It cannot run on a hidden or
  display-asleep window: it needs a live pane drag.
- **`MoveUndo`** (`MoveUndo.zig`, file unchanged): `begin` runs once per
  drop (`window_rearrange_drag.zig:695`, through `Window.moveUndoBegin`
  `Window.zig:3237-3259`), never per move. It captures at most three tabs'
  layout shapes by pane id and one mark per pane; `commit` takes one more
  snapshot to drop a no-op. A record holds no pane and no pixels and rides
  the close-undo stack and its one timer.
- **The header hover** is still change-driven
  (`window_pane_header_cmds.zig:989-1000`): one repaint when the hit
  changes, none per move.
- **One `SetTimer` and one `Thread.spawn` were added in the area** (Method
  4): the dialog watch and the owner probe, both above. No `FrameClock.arm`
  was added.
- **The divider frame hold cannot leave the drag thread locked:**
  `holdDividerFrame` records the thread it locked (`window_layout.zig:138-141`)
  and `releaseFrameHold` releases it by `defer` (`window_resize.zig:796-798`),
  on the `split` early return too.
- **`holdGripFrame`'s flags are cleared after the release reads them**
  (`window_layout.zig:91-95`), so a hold cannot carry into the next pass.
- **`showPaneFloors`** is per drag begin and end, one commit
  (`window_divider_drag.zig:86`, `:1330`; `window_gutter_input.zig:245`,
  `:321`).
- **T4520 added no code** in the area (85abea3462 is a trace reading and a
  queued film). **T4511's area part** is one `SetEvent` per pane `WM_SIZE`
  behind a null test (`Surface.zig:6230`), with the knob off.
- **PA-W36's gate still holds:** the hero heartbeat returns before any
  snapshot while hidden (`window_hero.zig:602-607`), though it still ticks.

**Not covered:** the viewer panes and their commits (area V); the IPC server
and remote dial (area I); the renderer, its presenters and
`comp_stale_drop.zig` (area R); `src/apprt/gtk/`. The 63 file-move commits
were taken as moves: each cited function was found at HEAD by name and the
lines marked "re-read" were read, but the moved bodies were not diffed line
by line against their old text. The correctness commits listed in Method 2
"by message and stat only" were not read in full. Nothing here was measured:
PA-W39's wait, PA-W40's per-move cost, PA-W41's held bytes and PA-W10's
grid-build rate all need a number, as do PA-W37, PA-W38, PA-W30, PA-W35 and
PA-W36 from earlier rounds. The hunt for older misses was not repeated beyond
the pointer-move arms (PA-W10).

## Summary

Counts over the 38 existing ids plus this round's three new ones (counted as
`../audit-12.md` counts them: "fixed" includes the incomplete ones; a
"changed" id is also counted in its fixed or open column):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| W: the win32 frontend | 20 | 4 (W08, W10, W14, W20) | 18 | 4 (W10 count corrected, W14 slightly larger, W33 larger, W37 smaller) | 0 | 3 (W39, W40, W41) |

- **fixed since audit-12:** 1, in part (PA-W20: 1d44b1b1ae, T3304; remainder
  T4361, T4362)
- **fixed (all rounds):** 20, of which 16 complete (PA-W01, W02, W03, W04,
  W05, W06, W07, W09, W11, W12, W13, W15, W16, W17, W18, W19) and 4
  incomplete (PA-W08: T4233; PA-W10: T4192; PA-W14: T4193; PA-W20: T4361,
  T4362)
- **still open:** 18 (PA-W21 to PA-W38)
- **changed:** 4. PA-W33 larger (the grow latch's band, a1c8d94ef0); PA-W37
  smaller per pass (T4388); PA-W14 one new per-pass region on the
  no-redirection default; PA-W10 the same code, counted again at 6 to 8 grid
  builds per pointer move
- **wrong:** 0
- **new:** 3 (PA-W39, PA-W40, PA-W41; all P3)

**Regression from a fix commit this round:** one, and it has a task.
a1c8d94ef0 (T4229) narrowed the grow latch's release band, so more held grow
steps spin the window thread. Quoted from T4389: the viewer scene's grow step
22.3 ms -> 24.4-25.3 ms (44 -> 40 fps), 26 of 41 steps spinning 5.4 ms on
average. It is PA-W33 grown, not a freeze. T4389 (todo P1) holds the
candidate (`GHOZTTY_RESIZE_HIGH_AIM=1`, 59dda97c50), waiting on a night film.

Line references in open tasks that moved (all of them, since the files
split):

- T4231 (PA-W33): `Window.zig:23180-23224` is `window_resize.zig:632-685`;
  the call is `window_wndproc.zig:766`.
- T4232 (PA-W34): `App.zig:3430-3431` is `app_layout_sync.zig:280-281`.
- T4192 (PA-W10): `Window.zig:13131` is `window_stack_state.zig:205`; its
  caller is `window_divider_drag.zig:1195`.
- T4193 (PA-W14): `Window.zig:22297`, `:22318` are
  `window_tab_bar_paint.zig:506`, `:527`; the header sites are in
  `window_pane_header.zig` (table above).
- T4187 (PA-W30): `chrome_comp.zig` `IdleTrim` is `:1362`, `idleTrimTick`
  `:2033`; the window's tick is `window_divider_drag.zig:537`, dispatched
  `window_wndproc.zig:599`.
- T4125 / T3867 (PA-W29, PA-W25): `deskUpload` is `chrome_comp.zig:1947`,
  `lightsUpload` `:2374`; `syncLightsApart` is `window_desk_paint.zig:715`.
- T4361, T4362 (PA-W20's remainder): `surrenderWindow` is
  `window_pane_handoff.zig:240`, `adoptWindow` `:309`, `releaseWindowBound`
  `window_lifecycle.zig:778`, `showWorkspace` `app_workspace.zig:329`.
- T3305 (PA-W21): `Surface.zig:1554` (title) is `:1813`.
- T3307 (PA-W23): `Window.zig:10409-10430` (title) is
  `window_overlays.zig:860-881`.
- T4130 (PA-W27): `rearmConfigWatch` is `app_update_check.zig:364`.
- T4188 (PA-W31): `App.zig:2653` (title) is `app_run.zig:352`.
- T4212 (PA-W32): `Surface.zig:7675` is `:7830`.
- T4254 (PA-W35, PA-W36): the full-screen timer is `window_sizing.zig:244` /
  `:252` / `:296`, dispatched `window_wndproc.zig:595`; the hero heartbeat is
  `window_hero.zig:593-607`, armed `:847`, dispatched
  `window_wndproc.zig:543`.
- T4353 (PA-W37): `Window.zig:23260-23266` is `window_titles.zig:678-684`;
  the repaint is `window_rearrange_drag.zig:608`.
- T4354 (PA-W38): `Window.zig:19288-19292` is
  `window_pane_header_cmds.zig:485-489`; `:~19490` is `:687`.

Tracker corrections this implies:

- File PA-W39, PA-W40 and PA-W41 (all P3). PA-W41 may be area M's too.
- Widen T4192 (PA-W10) with the `WM_SETCURSOR` arm and the corrected count;
  it is the cheapest large win in the area (two grid scopes).
- Widen T4233 (PA-W08) as audit-12 asked: stop the poll while the handle is
  suppressed. Still not in the task.
- Note in T4231 (PA-W33) that T4389 quotes its cost and owns the candidate.
- Task hygiene, front matter against the log:
  - T3973 is `done` with `commits: []`; 5f74c0bf51, 2cabdec586, 5784ca88c2,
    ac83cada60 and 6253c90a40 carry it.
  - T4453, T4454 and T4455 are `done` with `commits: []`; 19cf2c23cf,
    3fe1e7bc68 and f1f40461c5 carry them.
  - T4389 is `todo` with `commits: []` in its front matter; 59dda97c50
    carries its candidate (63b1cc099d says the task records it).
  - T4511 and T4420 are `blocked` on a night film with `commits: []`
    although f7c2217d3b and db7afff0e5 (T4511) and 5e888673c6 (T4420) have
    landed.
  - Carried from audit-12, unchanged: T3274 is `done` with `commits: []`
    (f039770139); T2516 is `todo` with `commits: []` (21c247c00a); T4345 is
    `blocked` with `commits: []` (29d7eab5b1).
  - Fixed since audit-12: T4229, T4294 and T4295 now list their commits.
  - Carried from audit-11, still open: a `tab_title_widths.clear()` in
    `createTabFont` (`window_chrome_theme.zig:565`).

Open P0/P1 in the area: none filed against a PA-W id (T4389, P1, is PA-W33's
regression). Open P2: PA-W25 (T3867), PA-W29 (T4125), PA-W33 (T4231), PA-W37
(T4353), and PA-W20's remainder (T4361, T4362). Open P3: PA-W21 (T3305),
PA-W22 (T3306), PA-W23 (T3307), PA-W24 (T3866), PA-W26 (T3868), PA-W27
(T4130), PA-W28 (T4131), PA-W30 (T4187), PA-W31 (T4188), PA-W32 (T4212),
PA-W34 (T4232), PA-W35 and PA-W36 (T4254), PA-W38 (T4354), the remainders of
PA-W08 (T4233), PA-W10 (T4192) and PA-W14 (T4193), T4181, and the new PA-W39,
PA-W40 and PA-W41 (no task yet).

The next free id is PA-W42.
