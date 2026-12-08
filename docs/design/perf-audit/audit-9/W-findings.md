# Audit-9, area W: the win32 frontend (T4202)

- **Date:** 2026-12-08
- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, message loop, timers, polls)
- **Audit:** audit-9, a re-audit of `../audit-8/W-findings.md`
  (PA-W01..PA-W31), with `../audit-1..7/W-findings.md` for each id's original
  description
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)
- **Scope:** `src/apprt/win32/` without the renderer presenters (area R) and
  the viewer panes (area V)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured this turn. Every verdict is from reading the code
at HEAD and the diffs since audit-8; every cost is either quoted from a commit
message, a task file or an earlier audit (and said to be) or computed/inferred
from the code.

## Method

1. Read audit-8's file whole; took its 31 ids as the list to reconcile.
2. Task states from the task files' front matter. **No PA-W task closed since
   audit-8.** Every open one is still `todo` with `commits: []`: T3075, T3116,
   T3117, T3118, T3119, T3120, T3122, T3143, T3144, T3304, T3305, T3306,
   T3307, T3866, T3867, T3868, T4125, T4130, T4131, T4181, T4187, T4188,
   T4192, T4193.
3. `git diff --stat 5ff1a09fa7 f049aa58e2 -- src/apprt/win32` (15 files,
   +1090 / -167) and `git log 5ff1a09fa7..f049aa58e2` (31 commits, 9 of them
   touching the area: T3048, T4153, T3049, T3050, T3053, T3054, T3055, T3056,
   T3066).
4. Read the whole diff of every area file that changed outside area V:
   `Surface.zig` (+40), `Window.zig` (+20), `comp_drag.zig`,
   `hero_snap_schedule.zig`, `hidden_poll.zig`, and the core half of T3066
   (`src/Surface.zig`, +43 / -11, area C's file) as far as the win32 key path
   calls into it. The ten viewer files (`ViewerPane.zig`,
   `ViewerDiffProbe.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
   `viewer_diff.zig`, `viewer_toc_paint.zig`, `viewer_toc_place.zig`,
   `webview2.zig`, `webview2_iface.zig`, `whats_new_notes.zig`) were only
   searched for added threads, timers and GDI creates.
5. Re-located every finding's cited lines at HEAD. Of the changed files only
   `Window.zig` and `Surface.zig` are cited by a finding. Every cited
   `Window.zig` site was printed at its new line and matched to its function;
   every `Surface.zig` cite sits above the first changed line (6392) and
   stands. `App.zig`, `PaneSidebar.zig`, `chrome_comp.zig`,
   `src/os/thread_stack.zig`, `scripts/perf-baseline.ps1` and every other
   cited file are byte-identical to audit-8's (not in the diff stat).
6. For new findings: searched the area diff for every added `SetTimer`,
   `KillTimer`, `Thread.spawn`, `Thread.sleep`, GDI create, `page_allocator`
   use, posted message and invalidation, and read each non-viewer one.

## What moved since audit-8

| Commit | Task | PA | What it did in this area |
|---|---|---|---|
| f92d7eb517 | T3066 | PA-C12 (area C) | `handleKeyEvent` reads Win32 Input Mode and the key-encoder options under one priority lock (`Surface.zig:6398`, `keyModeSnapshot` `:7658`) and hands them to the core (`keyCallbackOpts`, `Surface.zig:6409`) and to the kitty bridge (`:6426`, now lock-free `:7750`). Quoted from the commit subject: one renderer-lock wait per key press where there were three. Remainder: PA-W32 below |
| dd563c6ac6 | T4153 | none (a correctness fix on T4149) | `preplaceDragVisuals` (`Window.zig:19004`) classifies each composition-hosted viewer page against the dragged gutter (`:19086`) and no longer hands a page whose origin is on the gutter to the drag thread on a still step (`comp_drag.viewerGoesAhead`, `comp_drag.zig:371`). One new read-once env switch (`viewerStillAheadOn`, `Window.zig:18770`) |
| beccd4da37 | T3050 | PA-V18 (area V) | `hero_snap_schedule.zig` gains `settledIntervalMs` (`:76`) and `shouldCaptureTile` (`:126`): a viewer tile whose last capture matched its picture waits 10 s, not 1 s, until the user does something. Terminal tiles (`Surface.zig:3087`, the PA-W19 path) keep their cadence |
| 1df5854c1e | T3049 | area V | `hidden_poll.Gate` gains a hide clock (`hidden_poll.zig:28`, `hide` `:44`, `reveal` `:53`) so the viewer can stop its 2 s diff timer while hidden. The timer itself is `ViewerPane.zig`'s |
| f430c25f6c, 4c62a0cea3, c2beef6fe8, 24a791aeae, 81aaf7dddc | T3048, T3053, T3054, T3055, T3056 | area V | viewer, diff pane and What's New only |

Line shifts: `Window.zig` +0 below line 18760, +15 from 18775 to 19083, +18
after 19087. `Surface.zig` +4 after 6395, +28 after 7644, +24 after 7749; no
finding cites a `Surface.zig` line past 6392. `App.zig` and every other file a
finding cites are unchanged, so their line numbers stand.

## Verdicts

Confidence is **high** unless a row says otherwise. Costs are as the earlier
audits recorded them where the mechanism did not change (it changed nowhere
this round).

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | **fixed (incomplete)**, unchanged | `src/os/thread_stack.zig:26-30`; still default: 41 `Thread.spawn(.{}` sites in 28 files (41 in 28 at audit-8, counted at both commits), e.g. `App.zig:12241`, `:13124`, `:13345`, `:13925`, `:14759`, `LocalAgent.zig:625`, `msi_migrate.zig:567`, `crash_auto_send.zig:288` | no spawn added or removed in the range | T2985 stays closed. Remainder T3075 (todo, P2) |
| PA-W02 | **fixed** (2fe99e84f, T2986), unchanged | `Window.zig:23498` (`dropDeskCanvas`), `:23511` (`noteSizeStep`), `:23531` (`settleSizeBurst`) | same shape | T2986 closed. T3116 (todo) owns the measurement |
| PA-W03 | **fixed (incomplete)**, unchanged | gate `Window.zig:21802-21805`, `chromeBandReach` `:21847`; still over-wide: `invalidateTabBar` `:21052-21059`, `invalidateCaption` `:21075-21080` | remainder unchanged: PA-W18; `measureTitleText` `:21373` every strip paint (T3117); the per-tab region `:22329` (PA-W14's rest) | T2987 closed; T3117, T3143 (todo) |
| PA-W04 | **fixed** (f51045ceb, T2988), unchanged | `Window.zig:20898` (`onPaneTitleChanged`), `:16188` (`invalidateTuckedStripName`) | unchanged | T2988 closed. T3118 (todo) |
| PA-W05 | **fixed** (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` (no diff since audit-8) | tooling; not re-read line by line | T2989 closed. T3119, T3120 (todo) |
| PA-W06 | **fixed** (c23205794, T2990), unchanged | `activity_sample.zig:157`, `:167`; `ActivityMonitor.zig:548` | files unchanged | T2990 closed. T3122 (todo) |
| PA-W07 | **fixed** (f96c6723d6, T2991), unchanged | `App.zig:1643` (`pollVisibility`), `:1673` (`visibilityPollParks`), `:1681`, `:1694` | file unchanged; PA-W31 still spends part of it | T2991 closed |
| PA-W08 | **fixed (incomplete)** (98c45a3027, T2992), unchanged | `pane_grab_handle.zig:231-234` (`if (p.over_viewer) return true` `:234`); `PaneGrabHandle.zig:170`, `:297`; `App.zig:2988` (`routeGrabLeave`) | the 50 ms timer still never stops over a viewer pane | T2992 closed. Remainder still has no task; small |
| PA-W09 | **fixed** (3a599e2ce9, T2993), unchanged | `system_colors.zig:84`, `:160`, `:169`; `Window.zig:1872`, `:1897` | unchanged | T2993 closed |
| PA-W10 | **fixed (incomplete)** (fe2c0e6131, T2994), unchanged | memo `Window.zig:973`, `stackGrid` `:13100-13105`, scope `:13113-13119`, opened `:15139-15140` (`paintMovedBands`) and `:21790-21791` (`paintChromeRaw`), bypass `:9818`. Not covered: `stackGridShifted` `:13145-13151` (calls `stackGridOfTabIn` `:13153` directly), `noteStackRows` arena `:13192-13197`, `sidebarDragModel` `:19197`, `preplaceDragVisuals` `:19004` | the sidebar-edge drag probes and the `stackGrid()` call sites outside a paint still build per call. T4153's edit to `preplaceDragVisuals` adds one `gutterEdges` classify per viewer page per step and no grid build | T2994 closed. Remainder T4192 (todo, P3); line refs `+15` / `+18` |
| PA-W11 | **fixed** (c0141b7d82, T2995), unchanged | `PaneSidebar.zig:6083`, `:6096-6098`, `:6108-6110`; `CardCache` `:792`; `pane_sidebar_card_surface.zig:24` | file unchanged | T2995 closed |
| PA-W12 | **fixed** (ce6ebe5701, T2996), unchanged | `Window.zig:15700` (`paintStripBandsAndNames`, brushes `:15713-15714`, fonts `:15716-15717`), `stripLabelFont` `:16161`, `refreshStripLabelFonts` `:16148`, `stripFont` `:15897`; fields `:1287-1288`, released `:2980-2981` | no strip paint path creates a font or brush | T2996 closed |
| PA-W13 | **fixed** (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356`, `tick` `:591-598`, `ensureDib` `:743`; `ReadonlyBadge.zig:236`, `:379` | files unchanged | T2997 closed |
| PA-W14 | **fixed (incomplete)** (f2f1070beb, T2998), unchanged | converted: `Window.zig:21992-21996`, `:22043`; `PaneSidebar.zig:2557`, `:2564`, `:2577`; cache `brush_cache.zig:114-131`. Still per call: region per tab per strip paint `Window.zig:22329`, tab color stripe brush `:22350`, remote pill's two regions and two brushes `:21612-21644`, caption button slab brush `:21736`, divider gutter brushes `:15209`, `:15213`, and `:15267`, `:15407`, `:15584`, `:17014`, `:17591`, `:17621`; `PaneSidebar.zig:2575`; `BannerOverlay.zig:1439-1444`, `:2730`, `:2766`, `:3007` | each `Window.zig` site re-read: still `CreateSolidBrush` / `CreateRoundRectRgn` inline | T2998 closed. Remainder T4193 (todo, P3); `Window.zig` refs past 19087 `+18` |
| PA-W15 | **fixed** (b8d2947706, T2999), unchanged | `Surface.zig:978`, events `:1043`, `:1046`, `errdefer` `:1050`; `Window.zig:4485-4488` | unchanged | T2999 closed |
| PA-W16 | **fixed** (b96d0604d1, T3000), unchanged | `Surface.zig:1772-1790` (`.carries_format` `:1786`); `pane_pool.zig:75-80` | unchanged | T3000 closed |
| PA-W17 | **fixed** (99efd0c58, T3095), unchanged | `sheet_workers.zig:36` | file unchanged | T3095 closed |
| PA-W18 | still open | `Window.zig:21052-21059`, `:21075-21080` (both `right = 10000`); gate `:21802-21805`; `mergedChrome` `:3098` | both bodies re-read at HEAD | T3143 (todo, P2); update line refs (`+18`) |
| PA-W19 | still open | `Surface.zig:3249`, `:3282-3286`, `:3056-3060`; scheduler call `:3087`; driver `Window.zig:9098` (`heroSnapTick`), `HERO_SNAP_INTERVAL_MS` = 150 `:357` | T3050 slowed only viewer tiles: a terminal tile still calls `shouldCapture` (which passes `unchanged = false`), and `settledIntervalMs(.terminal)` is the live cadence anyway | T3144 (todo, P2) |
| PA-W20 | still open | `Window.zig:8114` (`surrenderWindow`), `:2955` (`releaseWindowBound`), `:8175` (`adoptWindow`, host created `:8191-8195`); `WindowBound` `:8047`; `window_timer_ids` `:8035`; `App.zig:8613` (`showWorkspace`); `chrome_comp.zig:96` | unchanged | T3304 (todo, P2) |
| PA-W21 | still open (as audit-7 left it: smaller) | `Surface.zig:1772-1790`, `takeParkedWindow` `:1799`; `pane_pool.zig:34`, `drain` `:161` | files unchanged below the key path | T3305 (todo, P3) |
| PA-W22 | still open | `HeroCarousel.zig:140`, `:326`; `hero_tile_card.zig:132`; trigger `Window.zig:9183` (`heroOnSnapReady`) | files unchanged | T3306 (todo, P3) |
| PA-W23 | still open (as audit-7 left it: smaller) | `Window.zig:11092` (`deskFadeTick`); `PaneSidebar.zig:1148-1152`; `desk_fade.zig:17` | unchanged | T3307 (todo, P3) |
| PA-W24 | still open | `SettingsWindow.zig:2251`, `:2269`; `settings_controls.zig:357`; callers `Surface.zig:4697`, `new_tab_shell.zig:40`, `pane_restart.zig:78`, `ipc_settings.zig:478`, `SettingsWindow.zig:1441`, `:1459`, `:2430` | unchanged | T3866 (todo, P3) |
| PA-W25 | still open | `PaneDesk.zig:3352`, `:3367`; `chrome_comp.zig:2149`; `Window.zig:17090` (`syncLightsApart`) | unchanged | T3867 (todo, P2) |
| PA-W26 | still open | `pane_sidebar.zig:580`; `PaneSidebar.zig:704` | unchanged | T3868 (todo, P3) |
| PA-W27 | still open | `config_watch.zig:44`, `:125`; `viewer_watcher.zig:83`, `:171`; `App.zig:12119` (`rearmConfigWatch`), callers `:1248`, `:1740`, `:10874`, `reloadConfigIfChangedOnDisk` `:12156`; `SettingsSources.zig:125` | files unchanged | T4130 (todo, P3) |
| PA-W28 | still open | `PaneSidebar.zig:4885-4922` (`Dib32.create` `:4893`, `:4895`, alloc `:4916`), callers `:5353`, `:5682`, `:5948`, `:5975`; `pane_sidebar_sheen_comp.zig:111` | unchanged | T4131 (todo, P3) |
| PA-W29 | still open | `chrome_comp.zig:96`, `deskUpload` `:1726`, re-create `:1736`, census `:1509`; `Window.zig:16816` (`deskOnVisual`), `:17075` (`deskSinkUpload`), `applyView` `:5351`, `applyOcclusion` `:5377` | still no release while the window is hidden | T4125 (todo, P2), T4181 (todo, P3) |
| PA-W30 | still open | `chrome_comp.zig:1156` (`IdleTrim`), `tick` `:1182`, `commit` `:1780-1788`, `armIdleTrim` `:1799-1803`, `idleTrimTick` `:1808`, `trimDevice` `:1830-1834`; `Window.zig:18910-18916` (`chromeIdleTrimTick`), dispatched `:25911` | `chrome_comp.zig` unchanged | T4187 (todo, P3); update the two `Window.zig` refs (`+15`, `+18`) |
| PA-W31 | still open | `hang_watchdog.zig:37-38`, `:79`, `run` `:95-120`; `App.zig:2662-2663` | files unchanged | T4188 (todo, P3) |

No item is **wrong**. No item was fixed since audit-8, and none changed in
mechanism or size.

## Fix-commit review

No PA-W fix landed. The four commits that touched the area outside the viewer
were read for cost:

### f92d7eb517 (T3066, PA-C12): the Win32 Input Mode key path, one lock

- `handleKeyEvent` (`Surface.zig:6398`) calls `keyModeSnapshot` (`:7658`):
  one `lockPriority` cycle that reads `modes.get(.win32_input)` and builds
  `key_encode.Options.fromTerminal`.
- In Win32 Input Mode (every ConPTY-backed pane once conhost has asked for
  mode 9001) a non-modifier key goes to `keyCallbackOpts(..., .{ .win32_input
  = true })` (`:6409`); the core's `encodeKey` returns at the hint without
  touching the mutex (`src/Surface.zig:4559`), and
  `sendKittyBridgedKey` (`:7750`) takes the options as a parameter. Lock
  cycles on the GUI thread per such key event: 1, plus the KAM read
  (`src/Surface.zig:4036-4042`) only under `vt-kam-allowed`, which defaults
  to false (`src/config/Config.zig:3047`). Computed from the code; matches
  the commit's "once instead of three times".
- The three remaining plain locks on the core key path became priority locks
  (`src/Surface.zig:4039`, `:4178`, and `encodeKey` `:4562`).
- What it left: the path for a pane that is **not** in Win32 Input Mode
  throws the snapshot away. PA-W32.
- A modifier-only key in Win32 Input Mode builds the encoder options and
  never uses them (`:6403` skips to `sendWin32InputEvent`). A few field
  reads under a lock the event takes anyway; noted, not filed.

### dd563c6ac6 (T4153): no cost

- `viewerGoesAhead` gained one boolean and one comparison
  (`comp_drag.zig:371-375`).
- `preplaceDragVisuals` computes `gutterEdges(axis, p.rect, g).lo` once more
  per visible composition-hosted viewer page per divider-drag step
  (`Window.zig:19086`); the same classify already ran for that page a few
  lines on (`:19095`). Four integer comparisons.
- `viewerStillAheadOn` (`Window.zig:18770-18776`) reads the environment once
  and caches it in a file-scope optional.
- Effect on the drag thread: on a still step a page right of or below the
  dragged divider is now left to the window pass (`continue` at `:19087`),
  which is the fix. No timer, thread or allocation.

### beccd4da37 (T3050) and 1df5854c1e (T3049): pure schedulers

- `hero_snap_schedule.zig` and `hidden_poll.zig` are arithmetic on
  timestamps; their callers (`ViewerPane.zig:4923`, the diff timer) are
  area V's. `shouldCapture` is now a forwarding call to `shouldCaptureTile`
  with `unchanged = false`, so the terminal tile path is the same decisions
  as before.
- `HERO_SNAP_TIMER_ID` still fires every 150 ms while hero mode is up
  whether or not any tile is due (`Window.zig:357`, `:9098`); T3050 cut what
  a tick does for a settled viewer, not the tick. Part of PA-W19's driver as
  recorded; no new finding.

## New findings

### PA-W32: a key event in a pane outside Win32 Input Mode still takes the renderer lock twice for the same two reads (proposed P3)

- **Where:** `src/apprt/win32/Surface.zig:6398` (`keyModeSnapshot`, result
  used only at `:6399` on this path) and `:6522`
  (`self.core_surface.keyCallback(event)`, no opts);
  `src/Surface.zig:3965-3970` (`keyCallback` passes `.{}`), `:4561-4566`
  (`encodeKey` with a null hint takes `lockPriority` and re-reads
  `modes.get(.win32_input)` and `Options.fromTerminal`).
- **Mechanism:** T3066 built the snapshot so the mode and the encoder
  options are read once per key event, but only the Win32 Input Mode branch
  hands it on. When the mode is off, `handleKeyEvent` falls through to the
  ToUnicode path and calls plain `keyCallback`, so the core reads the same
  mode and builds the same options under a second lock cycle. The snapshot's
  `encode` field is discarded.
- **Cost (computed):** per press, repeat and release in such a pane, 2 lock
  cycles on the GUI thread for the reads (snapshot + `encodeKey`) where 1
  would do, plus the cycle at `src/Surface.zig:4178` for the selection clear
  and scroll-to-bottom on a non-modifier key that encoded: 3 in all, 2
  achievable. Before T3066 the same path took 4 (`isWin32InputMode`, two in
  `encodeKey`, the clear), so this is a remainder, not a regression. Each
  cycle is a possible wait behind a flooding IO thread, which is the latency
  PA-C12 was filed for (inferred; not measured).
- **Reach (inferred, confidence medium):** panes whose program never asked
  for mode 9001: a remote non-Windows machine's panes (no conhost in the
  path), and any pane in the window before conhost's `\x1b[?9001h` arrives.
  Local ConPTY panes are in the mode and take the one-lock path.
- **Confidence:** high on the mechanism, medium on how many panes it reaches.
- **Fix shape:** let `KeyCallbackOpts` carry the encoder options as well
  (`?input.key_encode.Options`), pass `key_modes` at `:6522`, and have
  `encodeKey` skip its lock when both are present. The options are a
  snapshot either way; the lock at `:4178` stays.
- **Priority:** P3. Belongs with PA-C12 (T3066); if area C records the same
  remainder, file one task for both.

Candidates read and dropped: the unused options build for a modifier-only
key (above); the second `gutterEdges` per viewer page per drag step
(above); `viewerStillAheadOn`'s `log.info` (once per process, only with the
env switch set); the 150 ms hero timer ticking over settled tiles (PA-W19's
existing driver); `Gate.hide` / `reveal` (two integer compares per
hide/show).

No `SetTimer`, `Thread.spawn`, `Thread.sleep`, GDI create, DIB section,
`page_allocator` use or posted message was added in the area's non-viewer
diff. The one added `SetTimer` in the area diff is the viewer's diff poll
re-arm in `ViewerPane.zig` (T3049, area V), paired with a `KillTimer` on
hide.

## Checked and found clean

- `keyModeSnapshot` holds the priority lock for two reads and returns by
  value; nothing after it touches `io.terminal` without its own lock.
- `keyCallbackOpts` with `.win32_input = true` cannot drop a key the mode no
  longer covers: the apprt sends the key record itself on that branch
  (`Surface.zig:6430`), exactly as before the change.
- `maybeHandleBinding`'s queued-sequence encode passes a null hint
  (`src/Surface.zig:4287`) and so still reads the mode under the lock.
- `viewerGoesAhead` with `origin_on_gutter = false` is the audit-8 function
  bit for bit; the sidebar-edge drag (`!self.dragging_split`) never reaches
  the new branch.
- `shouldCapture`'s result for a terminal tile is unchanged for every input
  (`unchanged = false` selects `minimumIntervalMs`).
- The default-stack spawn count is 41 sites in 28 files at both commits.
- `App.zig`, `PaneSidebar.zig`, `chrome_comp.zig`, `hang_watchdog.zig`,
  `brush_cache.zig`, `pane_pool.zig`, `pane_grab_handle.zig`,
  `src/os/thread_stack.zig` and every other file an open finding cites
  outside `Window.zig` / `Surface.zig` are byte-identical to audit-8's.

## Not covered

- No build, test or measurement. PA-W30's hitch, PA-W20's switch cost and
  PA-W32's reach still need a number.
- The viewer diff (`ViewerPane.zig` +326, `whats_new_notes.zig` +293,
  `ViewerTOCPanel.zig`, `ViewerDiffProbe.zig`, `ViewerFindBar.zig`,
  `viewer_diff.zig`, `viewer_toc_*.zig`, `webview2*.zig`; T3048-T3050,
  T3053-T3056): area V. Only searched here for threads, timers and GDI.
- The core half of T3066 (`src/Surface.zig`) and T3065, T3067
  (`src/renderer`, `src/font`): areas C and R. Read here only where the
  win32 key path calls in.
- T4151 (39a92af66c): test and proof scripts only, no file in the area diff.
- `scripts/perf-baseline.ps1` (PA-W05): unchanged, not re-read.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 17 | 5 | 14 | 0 | 0 | 1 |

- **Fixed (complete):** 12 (PA-W02, PA-W04, PA-W05, PA-W06, PA-W07, PA-W09,
  PA-W11, PA-W12, PA-W13, PA-W15, PA-W16, PA-W17); new this round: none
- **Fixed (incomplete):** 5 (PA-W01: remainder T3075, 41 sites; PA-W03:
  T3117 and PA-W18/T3143; PA-W08: 20 Hz remains over a viewer, no task;
  PA-W10: T4192; PA-W14: T4193)
- **Still open:** 14 (PA-W18 to PA-W31)
- **Changed:** 0
- **Wrong:** 0
- **New:** 1 (PA-W32, proposed P3)

Open P0/P1 in area W: none.

Open P2: PA-W18 (T3143), PA-W19 (T3144), PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), and the follow-ups T3075, T3116, T3117, T3118, T3119, T3120,
T3122. Open P3: PA-W21 (T3305), PA-W22 (T3306), PA-W23 (T3307), PA-W24
(T3866), PA-W26 (T3868), PA-W27 (T4130), PA-W28 (T4131), PA-W30 (T4187),
PA-W31 (T4188), PA-W10's rest (T4192), PA-W14's rest (T4193), T4181, and the
new PA-W32 (no task yet). PA-W08's remainder is still without a task.

Nothing in the area regressed since audit-8. The day's ten closed PA tasks
were area C, R and V items; one of them (T3066) changed this area's key path
and left the one remainder above. Tracker edits this audit asks for: file
PA-W32 (or fold it into area C's PA-C12 remainder), and move the
`Window.zig` line references in the open PA-W tasks by 15 (lines 18760 to
19083) or 18 (past 19087). `App.zig` references stand.
