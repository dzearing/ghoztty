# Audit-12, area W: the win32 frontend (T4259)

- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, input, layout, message loop, timers, polls)
- **Date:** 2026-12-14
- **Audit: audit-12, a re-audit of `../audit-11/W-findings.md`**
  (PA-W01..PA-W36)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75)
- **Input:** `../audit-11/W-findings.md`, `../audit-11.md`, `../README.md`, the
  task files under `docs/design/windows-parity-tasks/`
- **Scope:** `src/apprt/win32/` without the viewer panes (area V), the
  renderer presenters (area R) and the IPC server (area I)

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-11; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 8d6825ed75..b48f1993f2` (259 commits) and
   `git diff --shortstat 8d6825ed75 b48f1993f2 -- src/` (75 files,
   +10111 / -393; 53 of them under `src/apprt/win32/`, +9040 / -300).
2. 38 commits touch `src/apprt/win32/`. Read in full: the whole range diff of
   `Window.zig` (+2609, 3747 diff lines) and of `App.zig`, `Surface.zig`,
   `PaneDesk.zig`, `PaneSidebar.zig`, `PaneView.zig`, `chrome_comp.zig`,
   `WindowPresenter.zig`, `BannerOverlay.zig`, `HeroCarousel.zig`,
   `CloseUndo.zig`, `CompDragThread.zig`, `win32.zig`, `window_active.zig`,
   `system_colors.zig`, `drag_hold.zig`, `pane_stack_grid.zig`,
   `pane_stash.zig`, `ipc_workspaces.zig`, `session_layout.zig`. That covers
   the area's part of these commits:
   - the pane header and pane tabs: 842fe0eb92 (T4273), f93251dd23 (T4274),
     9250a42d7f (T4275), 622b6134a1 (T4276), 8a527a6414 (T4277), a0d2eb08c6
     (T4280), 1e324f8998 (T4281), bcac188316 (T4303), ed7fd94b0b (T4304),
     3da3457b81 (T4305), 9433824e12 (T4306), e87ad5da6e (T4314), 7b54c883ae
     (T4315), f9e01d73f5 (T4317), 8b47a9c2db (T4320), 77a388c73b (T4321),
     c364f39dff (T4322);
   - drags and frame holds: 21c247c00a (T2516), f1ee114f6b (T4300),
     fe3175c1ce (T4294), 28f22f7ed4 (T4295), bb7780d051 (T4298), d4305525b7
     and f19d7744c7 (T4074), 3e8433f933 (T4330), 3dc8441516 (T4332),
     9b86fa92e2 (T3973), 29d7eab5b1 (T4345);
   - single-window mode: ae4a8c7b31 (T3195), e9e264320b (T3218, its
     `Window.zig` part);
   - 5ea62d900e (T3150, `PaneDesk.zig`), f039770139 (T3274), a24e05f850
     (T4331).
3. Searched, not read line by line: the new pure modules (`pane_tabs.zig`,
   `pane_header_tabs.zig`, `pane_header_menu.zig`, `header_drop_slot.zig`,
   `vacated_headers.zig`, `pane_minimize.zig`, `pane_drop.zig`,
   `pane_stack_slide.zig`, `rearrange_header.zig`, `grip_frame_hold.zig`,
   `layout_undo.zig`, `close_undo.zig`) for allocation, timers, threads, GDI
   and clock calls: none. `MoveUndo.zig` (624 lines, new) and
   `commit_coherence.zig` (470 lines, new): header, entry points and the
   off-path read.
4. Not read (other areas): `ViewerPane.zig`, `viewer_comp.zig`,
   `viewer_band_comp.zig`, `viewer_cards_comp.zig`, `webview2_iface.zig`,
   `gdiplus_decode.zig` (area V: T4081, the viewer halves of T4074, T4275,
   T3218, T4330); `IpcServer.zig`, `ipc_pipe_io.zig`, `ipc_remote_dial.zig`,
   `ipc_remote_window.zig`, `IpcHandlers.zig`, `ipc_list.zig` (area I: T3152,
   T3167); f3bf167714 (build) and c85fbcec37 (skill text).
5. Task states from the task files' front matter (status, commits).
6. Every cited function was located again at HEAD by name. For every id that
   is not closed at least one cited line was re-read at HEAD; the table marks
   which ("re-read"). Cites of closed ids were moved by the line shift and not
   re-read unless a commit in the range touched them.
7. New findings: the area diff only, then the code the pane header (on by
   default since T4273) now reaches on paths that used to return at
   `if (!self.rearrange_mode)`.

## What moved since audit-11

**No PA-W id closed.** No task for a PA-W id changed status in the range.

**The largest change in the area is not a perf fix:** every pane now wears a
header (`macos-pane-header`, `src/config/Config.zig:3433`, default `true`;
`Window.zig:9106` `paneHeaderOn`, `:9115` `headerStyle`). Paths that ran only
in rearrange mode - the header hit test, the header paint, the header repaint
outside the paint cycle - now run in every window. Both new findings and the
three "changed" verdicts below come from that.

**Tasks closed in the range that touch the area (no id changes verdict):**

| Task | Commit | What it settled |
|---|---|---|
| T3150 (PA-M17, area M's id, `PaneDesk.zig`) | 5ea62d900e | The focus glow's three buffers only grow while focus moves and are fitted once per window size. Reviewed below |
| T3274 (no PA id) | f039770139 | `onInputDesktop()` is asked again after 1 s and after a session change. Reviewed below |
| T4243 (PA-W05 follow-up, tooling) | 50f4c05a4f, no `src/` change | Closed with T3157's blink on/off A/B; area R's to quote |
| T3195 (no PA id) | ae4a8c7b31 | Touches PA-W20's mechanism on the opt-in window-presenter path. See the table |

Still `todo` with no commits: T3304, T3305, T3306, T3307, T3866, T3867, T3868,
T4125, T4130, T4131, T4181, T4187, T4188, T4192, T4193, T4212, T4231, T4232,
T4233, T4241, T4254. T4229 is still `blocked` (night film) with `commits: []`.

Line shifts in cited files (HEAD against 8d6825ed75):

- `Window.zig` (+2390 at the end): `createTabFont` 2343 -> 2435; `applyView`
  5360 -> 5554; `window_timer_ids` 8044 -> 8611; `surrenderWindow`
  8123 -> 8690; `adoptWindow` 8184 -> 8758; `heroSnapTick` 9107 -> 9716;
  `deskFadeTick` 11101 -> 11825; `stackGrid` 13109 -> 13876;
  `stackGridShifted` 13154 -> 13921; `paintStripBandsAndNames`
  15709 -> 16660; `syncLightsApart` 17099 -> 18076; `chromeIdleTrimTick`
  18919 -> 20976; +2354 from there to the latch block (`chromeDirtySpans`
  21063 -> 23417, `invalidateTabBar` 21071 -> 23425, `invalidateCaption`
  21099 -> 23453, `measureTitleText` 21397 -> 23751, `chromeBandReach`
  21871 -> 24225, the full-screen timer 22619 -> 24973, `growLatchGuard`
  23222 -> 25576); `dropDeskCanvas` 23604 -> 25990; the timer dispatch
  26013/26018 -> 28403/28407; the `growLatchGuard` call 26170 -> 28560.
- `App.zig`: +3 to 3038 (`pollVisibility` 1689 -> 1692,
  `visibilityPollParks` 1720 -> 1723, `routeGrabLeave` 3035 -> 3038, the
  watchdog start 2709 -> 2712); `syncSessionLayout`'s persistence-off branch
  3468 -> 3472; `showWorkspace` 8695 -> 8728; `rearmConfigWatch`
  12201 -> 12241.
- `Surface.zig`: +8 after 426 (`snap_repeating` 718 -> 726, `parkWindow`
  1777 -> 1785); +35 after 2966 (`keyModeSnapshot` 7687 -> 7722).
- `chrome_comp.zig`: +1 after 57, +2 after 868 (`IdleTrim` 1162 -> 1164), +10
  after 1396 (`deskUpload` 1732 -> 1742), +14 after 1789 (`lightsUpload`
  2155 -> 2169). `PaneDesk.zig`: +28 after 356 (`setLightsApart`
  3353 -> 3381). `PaneSidebar.zig`: +10 after 2086 (`sheenText`
  4885 -> 4895). `HeroCarousel.zig`: +1 (`paint` 140 -> 141).
  `session_layout.zig`: `clear` 672 -> 700.
- No diff: `pane_grab_handle.zig`, `PaneGrabHandle.zig`, `pane_sidebar.zig`,
  `hero_tile_card.zig`, `SettingsWindow.zig`, `config_watch.zig`,
  `hang_watchdog.zig`, `layout_writer.zig`, `pane_pool.zig`,
  `KeyStateIndicator.zig`, `sheet_workers.zig`, `resize_burst.zig`,
  `fullscreen_exit.zig`, `caption_layout.zig`, `tab_title_width.zig`,
  `hero_snap_schedule.zig`, `display_state.zig`, `activity_*.zig`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means no commit in
the range touched the mechanism. "Re-read" marks lines read at HEAD this round.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | fixed (90e57ab70, T2985; 140e512323, T3075), unchanged | `src/os/thread_stack.zig:30-36` | No `std.Thread.spawn` added in the area diff outside area I's `IpcServer.zig` | closed |
| PA-W02 | fixed (2fe99e84f, T2986), unchanged | `Window.zig:25990` (`dropDeskCanvas`) | Code unchanged, +2386 | closed |
| PA-W03 | fixed, complete (T2987, T3117, T3143), unchanged | gate `Window.zig:24180-24183` (re-read), `chromeBandReach` `:24225`; the width cache `:24568-24578` (re-read) | Unchanged. Audit-11's note still stands: nothing calls `tab_title_widths.clear()` (`:750` and `:24577` are its only uses; `createTabFont` `:2435`). The same per-paint measuring is back for PANE tabs: PA-W38 | closed |
| PA-W04 | fixed (f51045ceb, T2988), unchanged in its own path | `invalidateTuckedStripName` `Window.zig:17148`; the title path `:23267-23271` (re-read) | The tucked-strip path is as T2988 left it. The same title change now also drives the pane headers: PA-W37 | closed |
| PA-W05 | fixed (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` | Tooling, not re-read. T4243 closed in the range | closed |
| PA-W06 | fixed (c23205794, T2990; 36e677db95, T3122), unchanged | `activity_sample.zig:157`, `:167` | Files unchanged | closed |
| PA-W07 | fixed (f96c6723d6, T2991; extended by T4240), unchanged | `App.zig:1692-1715` (`pollVisibility`, re-read), `:1723` | +3 only | closed |
| PA-W08 | fixed (incomplete), **changed: the poll now serves a handle the default config never shows** | `pane_grab_handle.zig:231-239` (re-read: `if (p.over_viewer) return true;` `:234`); `Window.zig:6282-6285` (re-read); `PaneGrabHandle.zig:279-290` (re-read) | T4273 passes `self.headerStyle() != null` as `suppressed`'s first argument, so with the pane header on (the default) no handle is ever shown. `keepPolling` does not read `suppressed`: the 50 ms timer still runs for 10 ticks after every pointer move over the window and for as long as the pointer rests over a viewer, and each tick's `grabHandleProbe` builds the pane grid (`collectPaneSlots`, `:6302`). Computed: 20 wakeups and 20 heap grid builds a second for a handle that cannot appear | T2992 closed. **T4233** (todo P3): add "stop the poll when `probe.suppressed` and nothing is dragged" - that removes it for the default config |
| PA-W09 | fixed (3a599e2ce9, T2993), unchanged | `system_colors.zig:84` | a24e05f850 added an `EnumChildWindows` pass to `repaintForColorChange` (`:146`), once per colour-setting change. Not the cached read | closed |
| PA-W10 | fixed (incomplete), **changed: the remainder is larger** | `stackGrid` `Window.zig:13876-13881` (re-read), `collectSlots` `:6081` (re-read: `self.stackGrid()` outside any scope), `stackGridShifted` `:13921-13927`, its caller `:21480`; the two scopes `:15990`, `:24168` | Callers outside a paint scope still build per call, and the range added several: (1) `hitTestRearrangeHeader` (`:19408-19430`) on every `WM_MOUSEMOVE` the window receives, tab strip included (`:29081`, `:29088`), where it returned at `rearrange_mode`; (2) `reseedPaintedHeaders` (`:16330`) on every layout pass that reaches the band paint (`:10819`), plus `excludeShownHeaders` in the flat style, and in the elevated style nothing reads the record it fills (`painted_headers.box()` `:16288` is after the elevated return `:16287`); (3) the grab-handle poll (PA-W08); (4) `headerShownFor`, `paneHeaderLayoutOf` and `dropHeaders` on every pane-drag move over a header. Computed: one more grid build per mouse move over the window's own pixels (two over the pane area: `hitTestDivider` `:19823` was already one) and one more per layout pass | T2994 closed. **T4192** (todo P3): its cite `:13131` is `:13921`; add the callers above. The cheapest three: return from `hitTestRearrangeHeader` when the point is outside `gridRect()`, skip `reseedPaintedHeaders` in the elevated style, and open a grid scope around `updateDividerHover` + `updateRearrangeHover` |
| PA-W11 | fixed (c0141b7d82, T2995), unchanged | `PaneSidebar.zig:6093` | +10 | closed |
| PA-W12 | fixed (ce6ebe5701, T2996), unchanged | `Window.zig:16660` | +951 | closed |
| PA-W13 | fixed (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356` | File unchanged | closed |
| PA-W14 | fixed (incomplete), **changed: the remainder is larger** | old sites `Window.zig:24725` (`CreateRoundRectRgn` per tab, re-read), `:24746`, `:24114`, `:16060` (`CreateSolidBrush`, all re-read); new sites `:18874` (`CreateRoundRectRgn` per pane tab), `:18911`, `:18979`, `:19007` (`CreatePen`), `:18963`, `:19005`, `:16357` (`CreateSolidBrush`) | The pane-header painters (T4274, T4304, T4295) create and delete regions, pens and brushes per paint, the pattern T2998 removed elsewhere. `brush_cache.solidBrush` is used two lines from two of them (`:18876`, `:18911`) | T2998 closed. **T4193** (todo P3): its cites `:22297`, `:22318` are `:24725`, `:24746`; add the new sites |
| PA-W15 | fixed (b8d2947706, T2999), unchanged | `Window.zig` (line moved, not re-read) | Unchanged | closed |
| PA-W16 | fixed (b96d0604d1, T3000), unchanged | `Surface.zig:1785-1802` (`.carries_format` `:1799`, re-read) | +8 | closed |
| PA-W17 | fixed (99efd0c58, T3095), unchanged | `sheet_workers.zig:36` | File unchanged | closed |
| PA-W18 | fixed (cb15a776e1, T3143), unchanged | `chromeDirtySpans` `Window.zig:23417`, `invalidateTabBar` `:23425`, `invalidateCaption` `:23453` | +2354 | closed |
| PA-W19 | fixed (a32359b6ee, T3144), unchanged | `Surface.zig:726`, `:3139`, `:3311`, `:3335` | +8 / +35 | closed |
| PA-W20 | still open; smaller only on an opt-in path | `Window.zig:8690` (`surrenderWindow`), `:8738-8742` (re-read: the presenter is taken out, `releaseWindowBound()` runs, it is put back and re-parented), `releaseWindowBound` `:3056-3075` (re-read), `adoptWindow` `:8758`, `WindowBound` `:8623`, `window_timer_ids` `:8611`; `App.zig:8728` | T3195 keeps the window presenter across a switch. A presenter exists only under `GHOZTTY_WINDOW_PRESENTER` (`src/renderer/gl_window_presenter.zig:25-27`, off by default), so on the default path every switch still destroys and rebuilds the chrome host, the band and desk buffers, the sidebar and the fonts | T3304 (todo P2); cites: `:8123` is `:8690`, `:8166` is `:8740` |
| PA-W21 | still open (smaller, as audit-7 left it) | `Surface.zig:1785-1802` (`parkWindow`, re-read); `pane_pool.zig:34` (`capacity = 16`, re-read) | Unchanged | T3305 (todo P3) |
| PA-W22 | still open | `HeroCarousel.zig:141` (`paint`, re-read); `hero_tile_card.zig:132` | The 3-line diff swaps the stash test for `pane_stash.isHidden` (`:239`); the per-pixel shading is the same | T3306 (todo P3) |
| PA-W23 | still open (smaller, as audit-7 left it) | `Window.zig:11825` (`deskFadeTick`, re-read); `PaneSidebar.zig:1148` | Unchanged | T3307 (todo P3) |
| PA-W24 | still open | `SettingsWindow.zig:2270` (`installedShells`, re-read) | File unchanged | T3866 (todo P3) |
| PA-W25 | still open | `PaneDesk.zig:3381` (`setLightsApart`), `:3396` (`sendLights`); `chrome_comp.zig:2169` (`lightsUpload`); `Window.zig:18076` (`syncLightsApart`), `:18101`, all located at HEAD | T4294 added a third surface kind (the gutter visual, off by default); the lights path is the same | T3867 (todo P2) |
| PA-W26 | still open | `pane_sidebar.zig:580` (`max_items = 512`, re-read) | File unchanged | T3868 (todo P3) |
| PA-W27 | still open | `config_watch.zig:44` (`max_watched = 8`, re-read); `App.zig:12241` | Unchanged | T4130 (todo P3) |
| PA-W28 | still open | `PaneSidebar.zig:4895` (`sheenText`, start re-read) | +10 | T4131 (todo P3) |
| PA-W29 | still open | `chrome_comp.zig:97` (`default_on = true`), `:1742` (`deskUpload`), `:1752` (re-read: `if (self.desk_surface == null or w != self.desk_w or h != self.desk_h)`); `Window.zig:18007`, `:18040`, `:18128` | Unchanged | T4125 (todo P2), T4181 (todo P3) |
| PA-W30 | still open | `chrome_comp.zig:1164` (`IdleTrim`), `:1828` (`idleTrimTick`); `Window.zig:20976-20982` (re-read), dispatched `:28407` (re-read) | Unchanged. One line in `idleTrimTick` (`:1832`) now reports the commit to the coherence oracle, which is off | T4187 (todo P3) |
| PA-W31 | still open | `hang_watchdog.zig:37` (re-read: `poll_ms: u32 = 1_000`), `:79` (re-read: 256 KB stack); `App.zig:2712-2713` (re-read) | Unchanged | T4188 (todo P3) |
| PA-W32 | still open | `src/apprt/win32/Surface.zig:7722-7724` (`keyModeSnapshot`, re-read: `lockPriority` / `unlockPriority`) | +35 | T4212 (todo P3); its cite `:7675` is `:7722` |
| PA-W33 | still open | `Window.zig:25576-25623` (`growLatchGuard`, re-read; the spin `:25612-25617`), called `:28560`; `resize_burst.zig:185` (`releaseWait`) | Unchanged. The divider drag's new frame hold does not use it: `layoutSplitsLive` says so (`:10026-10027`: "Not aimed like an edge step's release") | T4231 (todo P2); its cite `:23180-23224` is `:25576-25623` |
| PA-W34 | still open | `App.zig:3471-3472` (re-read: `session_layout.clear(gpa, self.layoutWriter());`); `session_layout.zig:700-708` (re-read); `layout_writer.zig:94` | Same code, lines moved | T4232 (todo P3, = PA-I35) |
| PA-W35 | still open | `Window.zig:24973` (armed, re-read), `:24981` (re-read), `:25025` (`fullscreenPollTick`, re-read), dispatched `:28403`; `fullscreen_exit.zig:64` | Unchanged, +2354 | T4254 (todo P3) |
| PA-W36 | still open | `Window.zig:9716-9730` (re-read: `if (hidden) return;` `:9730`), armed `:9970`, dispatched `:28351`, `HERO_SNAP_INTERVAL_MS` `:370`; the two `KillTimer` readers `:9718`, `:10612` | Unchanged, +609 | T4254 (todo P3) |

No item is **wrong**. Three changed in size (PA-W08, PA-W10, PA-W14: all
fixed-incomplete ids whose remainder grew with the pane header); none changed
in mechanism.

## Fixed this round

None. No commit in the range closes a PA-W id.

## Review of the commits that touched the area

### 842fe0eb92 .. e87ad5da6e: the pane header and pane tabs (T4273-T4322)

- **What it is:** a header band per pane (glyph or favicon, name, dim
  directory, (i), ..., close), tabs that share one place, drop slots, a menu,
  undo for pane drags. Feature work; the perf consequences are the three
  "changed" rows above and the two findings below.
- **Checked clean:**
  - The one timer added, `HEADER_SLOT_TIMER_ID` (`Window.zig:466`), is armed
    only when a drop slot starts moving (`:19618`), kills itself when nothing
    moves (`:19648-19650`), is killed with the drag (`:19656-19660`) and is in
    `window_timer_ids` (`:8617`). It cannot outlive a drag.
  - `pane_tabs.normalize` runs on every layout (`:10570`). With no group it is
    one tree walk and no allocation (`pane_tabs.zig:507-565`).
  - `placeTabs` (`:15925`) is one tree walk per layout; a tab behind another
    keeps its renderer and its window at its place's frame. Computed: an
    inactive tab is a hidden terminal with its targets held, the price of a
    switch that resizes nothing.
  - The hover repaint runs only when the hit changes (`:19794-19803`).
  - `MoveUndo` records hold layout shapes by pane id, no pane and no pixels,
    on the existing close-undo stack and its timer.
- **Left behind:** PA-W37, PA-W38, and the larger remainders of PA-W08,
  PA-W10 and PA-W14.

### bb7780d051 (T4298): the sidebar-edge drag holds every grid

- A perf gain as read: `setPaneSidebarWidth` sets `sidebar_edge_dragging`
  (`Window.zig:4020-4024`) and `holdGesturing` (`:15583`) now covers it, so
  the terminals reflow at a rest or the release instead of once per pointer
  step. Quoted from the task title: "resizes every terminal on every pointer
  step". The task is `blocked` on a film; no number.
- No new cost found. `syncViewerDragFade` walks every tab's tree at the start
  and the end of the drag.

### f1ee114f6b (T4300), 3dc8441516 (T4332): a divider step beside a viewer is one held commit

- `layoutSplitsLive` (`Window.zig:10010-10032`) holds the chrome's commits
  and the viewer hosts' moves for the pass when a viewer is on show
  (`holdDividerFrame`, `:10053-10079`), and releases them together.
- **New cost (inferred, not measured):** the drag's composition thread is
  locked out for the whole window pass of every such step (`t.acquire()`
  `:10075`, released in `releaseFrameHold` `:25665`), and a page on the dragged
  gutter is no longer handed to the thread at all (`:21182-21188`). Between
  passes those panes and that page do not follow the pointer. That is the
  trade the commit chose (quoted: "ran a tick ahead of the bar on 116 of ~300
  commits"); it applies only with a viewer on show. `GHOZTTY_VIEWER_DRAG_AHEAD`
  restores the old path for an A/B.
- A redrawing held move adds one `RedrawWindow(RDW_UPDATENOW | RDW_NOCHILDREN)`
  per step (`:25707`). Quoted from the comment there, measured for the edge
  drag: about 0.8 ms of a step (2.1 ms before `RDW_NOCHILDREN`).
- `holdDividerFrame` itself: one tree walk with `IsWindowVisible` per step.

### 28f22f7ed4 (T4295): vacated header bands

- Flat style only for the clear; the reseed runs in both styles. Its grid
  builds are counted under PA-W10. The paint creates one brush per pass
  (`:16357`), counted under PA-W14.

### fe3175c1ce (T4294), 9b86fa92e2 (T3973): off by default

- `GHOZTTY_DIVIDER_GUTTER_VISUAL` and `GHOZTTY_GRIP_FRAME_HOLD` are read once
  (`:21328`, `:10084`) and default off. With the gutter knob on, each drag
  step allocates a gutter-sized buffer, a DC and a DIB section
  (`renderDragGutter` `:21386-21420`) and uploads it; worth a cached surface
  before it is made the default. `GRIP_FRAME_HOLD=desk` adds a
  `host.waitCommit()` per grip step (`:25674`). Neither is a finding while off.

### d4305525b7, 3e8433f933 (T4074, T4330): the commit-coherence oracle

- Its hooks sit on hot paths in release builds: every pose write
  (`chrome_comp.zig:871`, `:2769`, `:2960`), every device commit (`:1805`),
  the drag thread's tick (`CompDragThread.zig:350`). Off
  (`GHOZTTY_COMMIT_COHERENCE` unset) each is one read of a cached flag
  (`commit_coherence.zig:238-252`, `:286`). No cost while off.
- Not perf: the flag is a plain `?bool` read by the GUI thread and the drag
  thread with no synchronisation. Both can only write `false`.

### 5ea62d900e (T3150, PA-M17): the focus glow's buffers stop churning

- **Full fix as read:** the four `fitList` calls on the glow build path are
  `growList` (`PaneDesk.zig:3006`, `:3058`, `:3071`, `:3138`), so moving focus
  between a large and a small pane allocates nothing. Quoted from the commit:
  "a few ms per click at 1700x1300" removed.
- **Left behind (computed):** the buffers shrink only in `ensureDesk`'s fit
  branch (`:3522-3528`), which runs when the desk's size, light, variant or
  fade changes and no drag is live. A window that is never resized keeps the
  largest pane's glow buffers: at 1700x1300 the spare layer alone is
  1700 x 1300 x 4 = 8.8 MB, plus the kept layers and the scratch. Before, a
  move to a small pane gave them back. Area M's to weigh.
- Tests quoted, not run: unit test "T3150: growList keeps a large pane's
  buffer through a small pane's build".

### f039770139 (T3274): the input-desktop answer is held for a second

- `onInputDesktop()` (`win32.zig:2885-2891`) asks the OS again once the answer
  is 1 s old (`window_active.zig:110`) and after a session change
  (`App.zig:1653`). Computed: at most one `OpenInputDesktop` +
  `GetUserObjectInformationW` round a second, and only while something asks.
  Before, once per process. Negligible.

### ae4a8c7b31 (T3195), e9e264320b (T3218): single-window mode

- Under `GHOZTTY_WINDOW_PRESENTER` only: a workspace keeps its presenter
  across a switch (`Window.zig:8738-8742`, `WindowPresenter.reparent`
  `WindowPresenter.zig:624`), and a workspace born parked now makes one under
  the park host (`:9989`). Each parked workspace then holds a presenter, its
  thread and its GL context. Inferred, not traced: the thread waits on its
  wake event while parked. Off by default.
- T3218 adds one callback read per viewer scale query. Nothing to add.

### a24e05f850 (T4331)

- One `EnumChildWindows` over the window's descendants per colour-setting
  change, with a `RedrawWindow` for each layered one. Event-driven, rare.

## New findings

### PA-W37: a spinning title in a pane on show repaints every pane header four times a second, through the whole moved-bands pass, seen or not

- **Priority:** P2. **Confidence:** high on the mechanism; the rate is
  computed and the cost per pass is not measured. **From:** 9250a42d7f
  (T4275), on 842fe0eb92's default-on header.
- **Where:** `src/apprt/win32/Window.zig:23266` (the title path),
  `:19364-19374` (`notePaneHeaderStale`), `:3859-3862` (the coalesced sync),
  `:7396-7411` (`repaintRearrangeHeaders`), `:15988-16019`
  (`paintMovedBands`), `SIDEBAR_SYNC_MS` `:468`.
- **Code relied on:**

  ```zig
  // Window.zig:19366-19373
  if (view.hwnd()) |h| if (w32.IsWindowVisible(h) == 0) return;
  ...
  const key = paneHeaderKey(self.paneHeaderText(view, &label_buf, &dir_buf), &key_buf);
  if (self.header_text_painted.shows(@intFromPtr(view), key)) return;
  self.pane_header_stale = true;
  self.scheduleSidebarSync();
  ```

  ```zig
  // Window.zig:3859-3862
  if (self.pane_header_stale) {
      self.pane_header_stale = false;
      if (self.headerStyle() == .pane) self.repaintRearrangeHeaders();
  }
  ```

  ```zig
  // Window.zig:7402-7408
  if (self.paneStyle() == .elevated) {
      self.paintAlphaCorrect(hdc, paintMovedBands);
  } else {
      ...
      self.paintAlphaCorrect(hdc, paintRearrangeHeaders);
  }
  ```

- **What happens:** a header's title is `paneStripLabel` (`:17135`): the
  user's name, else the banner's title, else the terminal's own title,
  spinner glyph included. An agent retitles its pane about ten times a second
  (the repo's own figure, `:23262`). Each new frame is a new key, so the next
  sidebar sync (250 ms) repaints the headers. Three things make that more
  than one band:
  1. `repaintRearrangeHeaders` has one granularity. It repaints every header
     of the active tab, not the one that changed.
  2. In the elevated style (the default, `Config.zig:3400`) it runs
     `paintMovedBands`: the desk paint (`paintDividers` -> `paintPaneDesk`,
     `:16035-16042`), every header through the overlay pass over the union of
     all bands (`:16010-16011`, `:18294-18308`), then the stack strips. A
     translucent window also allocates a clip-box-sized DIB section per pass
     (`paintAlphaCorrect`, `:2244-2284`).
  3. Nothing asks whether the window can be seen. The gate is the pane's
     `IsWindowVisible`, and a covered, minimized or display-asleep window
     keeps its pane windows visible (`Surface.setVisible` `Surface.zig:2110`
     only parks the renderer). So the pass runs all night under T4240's hide
     while an agent works.
- **Not affected:** a pane with a banner title or a user-given name (the
  label does not move), a pane on a background tab (`:23266`), a tucked pane
  (T2988's path).
- **Cost (computed, not measured):** up to 4 moved-bands passes a second per
  window with a spinning title on show, for as long as the agent works. What
  one pass costs when only a title changed (how much of the desk the paint's
  own memo skips) was not traced and needs a number. The same
  whole-window pass also runs once per hover change over a header
  (`:19803`), per `setPaneBanner` with the header on (`Surface.zig:2909-2910`,
  whichever tab the pane is in) and per header click.
- **Fix:** (1) return from `notePaneHeaderStale` and from the sync's repaint
  when `self.occluded` or the window is iconic, and repaint once on the
  reveal; (2) give `repaintRearrangeHeaders` a pane argument and paint that
  header's band only, without the desk and the strips, for the title, hover
  and banner callers; (3) optionally key the header memo without the
  animated glyph, as `tab_title_width.keyFor` does, and let the glyph ride
  the tab strip only.
- **Risk:** low for (1). Medium for (2): the elevated card paint draws the
  band's rounded corners in the band's colour, which is why the desk goes
  first today (`:7399-7401`); a title change does not change that colour, a
  hover or a carry can.
- **Measure with:** a paint counter beside T3118's (`e864100db7`): header
  passes over 4 s of a 10 Hz spinner in a pane on show, lit and with the
  window covered. The baseline's idle phase has no spinner and cannot see it.
- **Duplicate elsewhere:** none known. PA-W04 is the tucked-pane half and is
  fixed.

### PA-W38: every pane-header text asks the environment for `USERPROFILE`, and every pane tab is measured with a fresh DC on each paint, hit test and drag move

- **Priority:** P3. **Confidence:** high on the code; the costs are computed.
  **From:** 842fe0eb92 (T4273), ed7fd94b0b (T4304), 8a527a6414 (T4277),
  7b54c883ae (T4315).
- **Where:** `src/apprt/win32/Window.zig:19288-19293` (`abbreviateHome`),
  `:19308` (`paneHeaderText`), `:19458-19479` (`paneHeaderTabs`),
  `:19481-19497` (`measureHeaderTabTitle`), `:19535-19547`
  (`headerRestTabsIn`), `:6630-6665` (`dropHeaders`).
- **Code relied on:**

  ```zig
  // Window.zig:19288-19292
  fn abbreviateHome(path: []const u8, buf: []u8) []const u8 {
      var home_buf: [512]u8 = undefined;
      var fba = std.heap.FixedBufferAllocator.init(&home_buf);
      const home: ?[]const u8 = std.process.getEnvVarOwned(fba.allocator(), "USERPROFILE") catch null;
  ```

  ```zig
  // Window.zig:19490-19495
  const hdc = w32.GetDC(hwnd) orelse return 0;
  defer _ = w32.ReleaseDC(hwnd, hdc);
  const old = w32.SelectObject(hdc, font);
  defer _ = w32.SelectObject(hdc, old);
  var size: w32.SIZE = undefined;
  if (w32.GetTextExtentPoint32W(hdc, &wide, @intCast(n), &size) == 0) return 0;
  ```

- **What happens:**
  1. `paneHeaderText` runs for every terminal header with a working
     directory, and `abbreviateHome` looks `USERPROFILE` up each time: a
     linear, case-insensitive walk of the process environment block and a
     UTF-16 to UTF-8 conversion. It runs once per header per paint, again per
     tab in `paintPaneHeaderTabs` (`:18884`) and in `measureHeaderTabTitle`,
     and once per title change in `notePaneHeaderStale` (ten times a second
     for a spinning pane, before the memo can answer).
  2. `paneHeaderTabs` measures every tab of a tabbed header with its own
     `GetDC` / `GetTextExtentPoint32W` / `ReleaseDC`, and it is "the ONE
     answer the paint and the hit test share": it runs per header paint, per
     mouse move over a tabbed header's band (`hitTestRearrangeLeaf`,
     `:19440-19443`), and per pane-drag move for every place on show in every
     candidate window (`dropHeaders`, which also measures a lone place's title
     through `headerRestTabsIn`, `:19541`).
- **Cost (computed, not measured):** per header paint, 1 environment walk for
  a lone terminal header and 3 per tab of a tabbed one (text for the measure,
  the paint and the strip), plus 1 DC round trip and 1 text measurement per
  tab. Per pane-drag move, 1 DC round trip, 1 measurement and 1 or 2
  environment walks per pane on show per window the drag can reach. This is
  PA-W03's remainder (T3117: "a spinning tab title no longer re-measures every
  tab's text") reintroduced one level in; `tab_title_width.Cache` is the
  pattern that fixed it.
- **Fix:** read `USERPROFILE` once (a window or app field, refreshed on
  `WM_SETTINGCHANGE` if at all) and pass it to `abbreviatePath`; cache each
  pane's header title width keyed like `tab_title_width.keyFor` (title hash,
  font, scale), so `paneHeaderTabs` measures only on a miss.
- **Risk:** low. The cache must be dropped when the tab font is recreated
  (see the note under PA-W03).
- **Duplicate elsewhere:** none known. The favicon and page-title half of the
  header is area V's.

Candidates read and dropped: the header slot timer (bounded by its drag);
`pane_tabs.normalize` per layout (one walk, no allocation without groups);
`placeTabs` (one walk); `fadeViewerHosts` walking every tab at each drag
begin and end; `MoveUndo.begin` cloning up to three layout shapes per drop
(user action); `onInputDesktop`'s once-a-second re-query; the oracle's
disabled hooks; `renderDragGutter`'s per-step DIB and `GRIP_FRAME_HOLD=desk`'s
`waitCommit` (both behind knobs that are off); the kept glow buffers (area M,
under T3150 above); `BannerOverlay.setHidden` called on every layout pass per
banner (returns at an unchanged state); `paneHeaderMenuFacts` building the
grid once per menu open; `log.debug` lines in the header painters
(`:18939`, `:19018`: argument evaluation only in a release build).

## Checked and found clean

- **One `SetTimer` was added in the area diff outside `ViewerPane.zig`:**
  `HEADER_SLOT_TIMER_ID`, bounded by a drag (above). `git diff` adds no other.
- **No thread was added** in the area's files outside `IpcServer.zig`
  (area I, T3152, which removes fifteen).
- **A pane-tab group gets one grid slot.** `pane_stack_grid.resolve`
  (`pane_stack_grid.zig:100-104`) leaves a tab behind another out of both the
  visible and the full layout, so tabs do not multiply the grid's work.
- **`holdDividerFrame` cannot leave the drag thread locked.** The lock is
  released in `releaseFrameHold` by a `defer` (`Window.zig:25665`) and before
  the thread is joined (`:21026-21029`); `compDragThreadIdle` and
  `preplaceDragVisuals` take it only when not already held (`:21003-21005`,
  `:21136-21138`).
- **`frame_region_owed` is always paid:** in `releaseFrameHold` (`:25695`) and
  again at the end of the size loop (`:28608-28611`).
- **The header hover repaint is change-driven** (`:19794-19803`), not per
  mouse move; only the hit test before it is per move (PA-W10).
- **`recordPaneHeaderText` hashes, it does not store** the text
  (`strip_label_memo.zig`): 32 entries of 16 bytes per window.
- **T4298's hold ends:** `paneSidebarDragEnded` clears
  `sidebar_edge_dragging` and runs `syncDragHolds(false)` (`:4086-4090`).

**Not covered:** the viewer panes and their commits (area V), including the
favicon decode and the page-title plumbing behind the header; the IPC server
and remote dial (area I); the renderer and its presenters (area R);
`src/apprt/gtk/`. The new pure modules were searched, not read line by line
(Method 3). Cites of closed ids outside the files a commit touched were moved
by line shift and not re-read. Nothing here was measured: PA-W37's pass cost
and rate under a real agent, PA-W38's per-paint cost, the grid-build rate
under PA-W10's new callers, and the grab-handle poll under PA-W08 all still
need a number, as do PA-W33, PA-W30, PA-W35 and PA-W36 from earlier rounds.
The hunt for older misses was not repeated; this round read only what the
range changed.

## Summary

Counts over the 36 existing ids plus this round's two new ones (counted as
`../audit-11.md` counts them: "fixed" includes the incomplete ones; a
"changed" id is also counted in its fixed or open column):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| W: the win32 frontend | 19 | 3 (W08, W10, W14) | 17 | 3 (W08, W10, W14: remainders larger) | 0 | 2 (W37, W38) |

- **fixed since audit-11:** 0
- **fixed (all rounds):** 19, of which 16 complete (PA-W01, W02, W03, W04,
  W05, W06, W07, W09, W11, W12, W13, W15, W16, W17, W18, W19) and 3
  incomplete (PA-W08: T4233; PA-W10: T4192; PA-W14: T4193)
- **still open:** 17 (PA-W20 to PA-W36)
- **changed:** 3, all larger, all from the default-on pane header: PA-W08
  (the grab-handle poll now runs for a handle that is never shown), PA-W10
  (a grid build per mouse move and per layout pass), PA-W14 (new per-paint
  GDI objects). PA-W20 is smaller only under `GHOZTTY_WINDOW_PRESENTER`
- **wrong:** 0
- **new:** 2 (PA-W37, P2; PA-W38, P3), both from the pane header commits

Regressions from a fix commit this round: none from a perf fix. T3150 trades
per-click allocation for buffers held until the next window resize (computed
8.8 MB for one 1700x1300 layer). The pane header feature is the source of
every new cost in this file.

Line references in open tasks that moved:

- T4231 (PA-W33): `Window.zig:23180-23224` is `:25576-25623`; the call is
  `:28560`.
- T4232 (PA-W34): `App.zig:3430-3431` is `:3471-3472`; `session_layout.zig`
  `clear` is `:700`.
- T4192 (PA-W10): `stackGridShifted` `Window.zig:13131` is `:13921`; its
  caller is `:21480`.
- T4193 (PA-W14): `Window.zig:22297`, `:22318` are `:24725`, `:24746`;
  `:21704` is `:24114`; `:15195-15199` is `:16060-16064`.
- T4187 (PA-W30): `chrome_comp.zig` `IdleTrim` is `:1164`, `idleTrimTick`
  `:1828`; `Window.zig:18881-18887` is `:20976-20982`, the dispatch `:28407`.
- T4125 / T3867 (PA-W29, PA-W25): `deskUpload` is `chrome_comp.zig:1742`,
  `lightsUpload` `:2169`; `syncLightsApart` is `Window.zig:18076`;
  `PaneDesk.zig` cites +28.
- T3304 (PA-W20): `Window.zig:7675` (title) is `:8690`; `App.zig`
  `showWorkspace` is `:8728`.
- T3305 (PA-W21): `Surface.zig:1554` (title) is `:1785`.
- T3307 (PA-W23): `Window.zig:10409-10430` (title) is `deskFadeTick`
  `:11825`.
- T4130 (PA-W27): `rearmConfigWatch` is `App.zig:12241`.
- T4188 (PA-W31): `App.zig:2653` (title) is `:2712`.
- T4212 (PA-W32): `Surface.zig:7675` is `:7722`.
- T4254 (PA-W35, PA-W36): the full-screen timer is `Window.zig:24973` /
  `:24981` / `:25025`, dispatched `:28403`; the hero heartbeat is
  `:9716-9730`, armed `:9970`, dispatched `:28351`.

Tracker corrections this implies:

- File PA-W37 (P2) and PA-W38 (P3).
- Widen T4233 (PA-W08: stop the poll while the handle is suppressed), T4192
  (PA-W10: the mouse-move hit test, the per-layout reseed, the list above)
  and T4193 (PA-W14: the header painters' regions, pens and brushes).
- T4254's fix can share PA-W37's first step: both need "this window cannot
  be seen" at a timer or sync site.
- Task hygiene, front matter against the log:
  - T3274 is `done` with `commits: []`; f039770139 carries it.
  - T2516 is `todo` with `commits: []`; 21c247c00a ("(T2516)") carries a fix
    for it.
  - T4345 (29d7eab5b1), T3973 (9b86fa92e2), T4294 (fe3175c1ce), T4295
    (28f22f7ed4) and T4229 (c079004423, carried from audit-11) are `blocked`
    on a night film with `commits: []` although their code has landed.
    T4298, in the same state, does list its commit.
  - Carried from audit-11, still open: a `tab_title_widths.clear()` in
    `createTabFont`.

Open P0/P1 in the area: none. Open P2: PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), PA-W33 (T4231), and the new PA-W37 (no task yet). Open P3:
PA-W21 (T3305), PA-W22 (T3306), PA-W23 (T3307), PA-W24 (T3866), PA-W26
(T3868), PA-W27 (T4130), PA-W28 (T4131), PA-W30 (T4187), PA-W31 (T4188),
PA-W32 (T4212), PA-W34 (T4232), PA-W35 and PA-W36 (T4254), the remainders of
PA-W08 (T4233), PA-W10 (T4192) and PA-W14 (T4193), T4181, and the new PA-W38
(no task yet).

The next free id is PA-W39.
