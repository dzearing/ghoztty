# Audit-7, area W: the win32 frontend (T4138)

- **Date:** 2026-12-07
- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, message loop, timers, polls)
- **Audit:** audit-7, a re-audit of `../audit-6/W-findings.md`
  (PA-W01..PA-W29), with `../audit-1..5/W-findings.md` for each id's original
  description
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)
- **Scope:** `src/apprt/win32/` without the renderer presenters (area R) and
  the viewer panes (area V; the viewer's composition hosting was read only
  where `Window.zig` and `chrome_comp.zig` carry it)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured this turn. Every verdict is from reading the code
at HEAD and the diffs since audit-6; every cost is either quoted from a commit
message, a task file or an earlier audit (and said to be) or computed/inferred
from the code.

## Method

1. Read audit-6's file whole; took its 29 ids as the list to reconcile.
2. Task states from the task files' front matter
   (`docs/design/windows-parity-tasks/T*.md`). **Seven PA-W tasks closed since
   audit-6**, all on 2026-12-07: T2994 (PA-W10, fe2c0e6131), T2995 (PA-W11,
   c0141b7d82), T2996 (PA-W12, ce6ebe5701), T2997 (PA-W13, 309269f75e), T2998
   (PA-W14, f2f1070beb), T2999 (PA-W15, b8d2947706), T3000 (PA-W16,
   b96d0604d1). Every other PA-W task that was `todo` is still `todo` with
   `commits: []`. The three audit-6 findings have tasks: T4130 (PA-W27),
   T4131 (PA-W28), T4125 (PA-W29), all `todo`.
3. `git diff --stat 20800f5d47 12df5318b0 -- src/apprt/win32` (52 files,
   +6469 / -315) and `git log 20800f5d47..12df5318b0 -- src/apprt/win32`
   (38 commits of 128 in the range).
4. Read the seven fix commits' diffs in full, then each fixed finding's
   functions at HEAD.
5. Re-located every open finding's functions at HEAD by name and re-read the
   cited lines.
6. For new findings: read the whole `chrome_comp.zig` diff (T4170, T4176,
   T4177, and the viewer hooks T4078-T4152 for surfaces and timers only),
   `hang_watchdog.zig` (T4104), `quit_deadline.zig` and its `App.zig` wiring
   (T4147), the `App.zig` diff's update and side-by-side paths (T4118, T4155,
   T4165) for threads and timers, the `Window.zig` hunks of T4149, T4150,
   T4154 and T4113, and searched the area diff for every added `SetTimer`,
   `Thread.spawn`, `CreateDIBSection`, `Dib32.create`, `CreateEventW`,
   environment read and `page_allocator` use.

## What moved since audit-6

In scope, by what it does to cost:

| Commit | Task | PA | What it did in this area |
|---|---|---|---|
| fe2c0e6131 | T2994 | PA-W10 | a chrome paint opens a scope (`paint_memo.PaintMemo`); the first `stackGrid()` in it builds, the rest borrow |
| c0141b7d82 | T2995 | PA-W11 | the sidebar card's DIB section is kept and repainted in place; a new one only on a width change or past a 256-row quantum |
| ce6ebe5701 | T2996 | PA-W12 | all four strip paint paths take the window's cached font pair; the two band brushes are `CachedBrush` fields |
| 309269f75e | T2997 | PA-W13 | pill and badge keep one DIB, skip the re-render on a pure move, skip `SetWindowPos` when in place; the pill's dots repaint only in the window in use |
| f2f1070beb | T2998 | PA-W14 | `brush_cache.solidBrush` / `pen`: two 32-slot per-thread LRU tables; nine call sites converted. Regions stay per paint |
| b8d2947706 | T2999 | PA-W15 | `initOnce` closes both sync events on any failure; `addTab` frees the `Surface` on a failed init |
| b96d0604d1 | T3000 | PA-W16 | only a pane window that carries a pixel format is parked |
| 04cb6f3a8b | T4170 | PA-W29 (measurement) | a per-layer census of the chrome host's live surfaces (`GHOZTTY_COMP_CENSUS`) |
| faf63a7b37 | T4176 | none (perf) | once the chrome has not committed for 1 s: bare commit, bare commit + `IDXGIDevice3::Trim`, the same again, timer killed. See PA-W30 |
| 75fab0af7e | T4177 | none (perf) | desk, glow and lights partial uploads take one `BeginDraw` over the bounds of the dirty rectangles; a per-commit draw ledger |
| a12a8268f0 | T4104 | none (feature) | a watchdog thread asks the GUI thread a question once a second for the life of the process: PA-W31 |
| 1b0d6bebc4, 1d3a3c3153 | T4147, T4144 | none (feature) | a quit somebody waits on gets a 30 s deadline thread (quit only) |
| 4c07d6e88f, 65651a4566, f4e8ce5cd9, 32290dab29, 8335fad825 | T4118, T4155, T4165, T4164, T4119 | none (feature) | side-by-side install and update; one worker per update, one sweep thread per launch. Counted under PA-W01 |
| eda434c8a3 | T4113 | none (feature) | Report a Problem: on a menu click only |
| 289679f55e, 08f463ed72, 4b0828b403 | T4149, T4150, T4154 | area V | a divider drag asks each viewer host's rect per move; a right/bottom edge grow sizes viewer pages a step ahead (default on); the grow latch is behind a knob |
| 1ca3165c11 | T3008 | area M (PA-M08) | chooser directory fetch and agent-setup checks run on the parked worker pool; five default-stack spawns gone |

Files the open findings cite that are **byte-identical** to audit-6's:
`HeroCarousel.zig`, `hero_tile_card.zig`, `pane_elevation.zig`,
`desk_fade.zig`, `PaneDesk.zig`, `SettingsWindow.zig`,
`settings_controls.zig`, `new_tab_shell.zig`, `pane_sidebar.zig`,
`config_watch.zig`, `viewer_watcher.zig`, `SettingsSources.zig`,
`pane_sidebar_sheen_comp.zig`, `PaneGrabHandle.zig`, `pane_grab_handle.zig`,
`system_colors.zig`, `sheet_workers.zig`, `activity_sample.zig`,
`ActivityMonitor.zig`, `strip_label_memo.zig`, `size_burst.zig`,
`src/os/thread_stack.zig`, `scripts/perf-baseline.ps1`. `Window.zig` grew by
about 25 to 240 lines above each cited site, `App.zig` by 18 to 55 below
line 12000 and more above it, `PaneSidebar.zig` by about 20, `Surface.zig` by
about 55, `chrome_comp.zig` by about 270; every line number below is re-read
at HEAD.

## Verdicts

Confidence is **high** (cited lines read at HEAD, mechanism traced) unless a
row says otherwise. Costs are as the earlier audits recorded them (inferred
unless marked) where the mechanism did not change.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | **fixed (incomplete)**, remainder slightly smaller | `src/os/thread_stack.zig:26-30`; still default: 40 `Thread.spawn(.{}` sites in 28 files (42 in 29 at audit-6), e.g. `App.zig:12220`, `:13103`, `:14738` | T3008 (1ca3165c11) moved five sites to the parked pool (`AgentIntegration.zig` four, `DirectoryProbe.zig` one). Three new default-stack spawns: `App.zig:13324` (`sbsApplyThread`, T4155, once per side-by-side update, alive for the unpack), `App.zig:13904` (`quitDeadlineThread`, T4147, at a quit-to-install or restart, alive until exit), `msi_migrate.zig:567` (`tidyThread`, T4165, once per launch, returns at once unless the copy runs from a side-by-side root). Each is a 16 MB commit for its lifetime (computed from PA-W01's mechanism). `crash_auto_send`'s site moved to `:288` | T2985 stays closed. Remainder is T3075 (todo, P2); add the three sites, drop the five |
| PA-W02 | **fixed** (2fe99e84f, T2986), unchanged | `Window.zig:23466` (`dropDeskCanvas`), `:23479` (`noteSizeStep`), `:23499` (`settleSizeBurst`) | Same shape. T4154's grow latch is behind `GHOZTTY_RESIZE_GROW_LATCH` and does not touch the burst | T2986 closed. T3116 (todo) still owns the release measurement |
| PA-W03 | **fixed (incomplete)**, unchanged | gate `Window.zig:21770-21773`, `chromeBandReach` `:21815`; still over-wide: `invalidateTabBar` `:21020-21027`, `invalidateCaption` `:21043-21048` | Remainder unchanged: (a) PA-W18; (b) per-title measurement every strip paint (`measureTitleText` `:21341`), T3117; (c) a region per tab per strip paint (`:22297`), now PA-W14's remainder | T2987 closed; T3117 (todo), T3143 (todo) open |
| PA-W04 | **fixed** (f51045ceb, T2988), unchanged | `Window.zig:20866` (`onPaneTitleChanged`), `invalidateTuckedStripName` `:16174`; `strip_label_memo.zig` unchanged | Unchanged shape | T2988 closed. T3118 (todo) owns the unproven CPU criterion |
| PA-W05 | **fixed** (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` (unchanged since audit-6) | Tooling only; not re-read line by line | T2989 closed. T3119, T3120 (both todo) |
| PA-W06 | **fixed** (c23205794, T2990), unchanged | `activity_sample.zig:157`, `:167`; `ActivityMonitor.zig:548` | both files unchanged | T2990 closed. T3122 (todo, P2) |
| PA-W07 | **fixed** (f96c6723d6, T2991), unchanged | `App.zig:1634-1656` (`pollVisibility`), `visibilityPollParks` `:1664`, `armVisibilityPoll` `:1672`, `parkVisibilityPoll` `:1685` | Unchanged. What it bought (no UI-thread wakeup in a hidden or all-minimized process) is now partly spent again by the hang watchdog's 1 Hz question: PA-W31 | T2991 closed |
| PA-W08 | **fixed (incomplete)** (98c45a3027, T2992), unchanged | `pane_grab_handle.zig:231-234` (`keepPolling`, `if (p.over_viewer) return true`); `PaneGrabHandle.zig:170` (`poke`), `:297` (`watchLeave`); `App.zig:2979` (`routeGrabLeave`) | Both files unchanged. Remainder as audit-6: the 50 ms timer never stops over a viewer pane, nor where no leave watch can be armed | T2992 closed. Remainder still has no task; small |
| PA-W09 | **fixed** (3a599e2ce9, T2993), unchanged | `system_colors.zig:84` (`invalidate`), `:160` (`usesLightTheme`), `:169`; `Window.zig:1872` (`chromePalette`), `:1897` (`chromePaletteFor`) | Unchanged | T2993 closed |
| PA-W10 | **fixed (incomplete)** (fe2c0e6131, T2994) | memo `Window.zig:973`, `stackGrid` `:13086-13091`, scope `:13099-13105`, opened at `:15125-15126` (`paintMovedBands`) and `:21758-21759` (`paintChromeRaw`), bypass `:9804` (`layoutSplits`); `paint_memo.zig`; `pane_stack_grid.zig` (`lent`). Not covered: `stackGridShifted` `:13131-13137`, `stackGridOfTabIn` `:13139-13171` (`buildWith(gpa, ...)`, `noteStackRows` arena `:13178-13183`), `sidebarDragModel` `:19165-19178`, `preplaceDragVisuals` `:18975` | See the fix-commit review. Fixed for what it was filed as: the four or five builds inside one chrome paint are one. The part audit-6 added is untouched: a sidebar-edge drag move runs outside any paint scope, so `preplaceDragVisuals` builds the grid once and `sidebarDragModel` once or twice more through `stackGridShifted`, which calls `stackGridOfTabIn` directly and never reads the memo. The other 24 `stackGrid()` call sites outside a paint (hit tests, layout, drag) each still build and free | T2994 closed. File the sidebar-drag remainder (P3: a drag only) or note it on T2815's follow-ups |
| PA-W11 | **fixed** (c0141b7d82, T2995) | `PaneSidebar.zig:6083` (`ensureMaterial`), staleness `:6096-6098`, reuse `:6108-6110`; `CardCache` `:792`; `pane_sidebar_card_surface.zig:24` (`height_quantum` = 256) | See the fix-commit review. The section is created once per width and per 256-row growth; a stale cache repaints into it. `paintMaterial` still runs once per height step and per desk generation (that is the picture changing, not the allocation the finding named) | T2995 closed |
| PA-W12 | **fixed** (ce6ebe5701, T2996) | `Window.zig:15686` (`paintStripBandsAndNames`, brushes `:15699-15700`, fonts `:15702-15703`), `stripLabelFont` `:16147`, `refreshStripLabelFonts` `:16134-16143`, `stripFont` `:15883`; `:11519`, `:11847`, `:12034`; fields `:1287-1288`, released `:2964-2965` | See the fix-commit review. No strip paint path creates a font or brush; `stripFont` is reached only from `refreshStripLabelFonts` | T2996 closed |
| PA-W13 | **fixed** (309269f75e, T2997) | `KeyStateIndicator.zig:356` (`rerenderNeeded`), `tick` `:591-598`, `ensureDib` `:743`; `ReadonlyBadge.zig:236`, `ensureDib` `:379`; `chrome_fanout.zig` (`shouldRerender`, `animationTickRuns`); `Surface.zig` (`keyStateWindowInUse`) | See the fix-commit review. Left by design: the pill's 100 ms timer keeps firing while its window is not in use and returns before painting, so ten wakeups a second remain for as long as a key sequence is pending in a background window (bounded by the sequence timeout; not a finding) | T2997 closed |
| PA-W14 | **fixed (incomplete)** (f2f1070beb, T2998) | converted: `Window.zig:21960-21964` (`fillEllipse`, cached at `:21963-21964`), `:22011` (icon button fill); `PaneSidebar.zig:2557`, `:2564`, `:2577`; `BannerOverlay.zig` (five sites); cache `brush_cache.zig:114-131`. Still per call: a region per tab per strip paint `Window.zig:22297`, the tab color stripe's brush `:22318`, the remote pill's two regions and two brushes `:21580-21612`, the caption button slab brush `:21704`, the divider gutter's two brushes `:15195`, `:15199`, and `:15253`, `:15393`, `:15570`, `:17000`, `:17577`, `:17607`; `PaneSidebar.zig:2575` and `BannerOverlay.zig:1439-1444`, `:2730`, `:2766`, `:3007` (regions, one brush) | See the fix-commit review. The commit says regions stay per paint, and it converted the helper functions, not the painters that create a brush inline. The per-tab region is the hottest one left (every strip paint, every tab) | T2998 closed. Remainder: fold the inline brush sites into `brush_cache.solidBrush` and replace the per-tab clip region (P3; no task yet, T3117's family) |
| PA-W15 | **fixed** (b8d2947706, T2999) | `Surface.zig:978-987` (`closeSyncEvents`), events `:1043`, `:1046`, `errdefer` `:1050`; `Window.zig:4469-4472` (`addTab`) | See the fix-commit review. Complete | T2999 closed |
| PA-W16 | **fixed** (b96d0604d1, T3000) | `Surface.zig:1772-1790` (`parkWindow`, `.carries_format = windowPixelFormat(hwnd) != 0` `:1786`); `pane_pool.zig:75-80` (`mayPark`) | See the fix-commit review. Complete: on the default composition path nothing is parked. The commit quotes USER objects after closing all panes 111 -> 103 (same-session Debug A/B) | T3000 closed |
| PA-W17 | **fixed** (99efd0c58, T3095), unchanged | `sheet_workers.zig:36`; `src/os/thread_stack.zig` | Still the only `Thread.Pool` in the area | T3095 closed |
| PA-W18 | still open | `Window.zig:21020-21027`, `:21043-21048` (both `right = 10000`); gate `:21770-21773`; `mergedChrome` `:3082` | `invalidateTabBar()` has 23 references, as at audit-6 | T3143 (todo, P2) unchanged; update line refs |
| PA-W19 | still open | `Surface.zig:3249` (free, via `freeSnapBufferLocked` `:3282-3286`), `:3056-3060` (re-alloc); driver `Window.zig:9084-9098` (`heroSnapTick`), `HERO_SNAP_INTERVAL_MS` = 150 `:357` | Mechanism unchanged | T3144 (todo, P2) unchanged; update line refs |
| PA-W20 | still open (as audit-6 left it: larger on the default path) | `Window.zig:8098` (`surrenderWindow`), `:2939` (`releaseWindowBound`), `:8161` (`adoptWindow`, host created `:8177-8181`); `WindowBound` `:8031`; `App.zig:8592` (`showWorkspace`); `chrome_comp.zig:96` | Same list destroyed and rebuilt. Two more things now go with it, both small: the strip brushes (`:2964-2965`) and the idle-trim timer (`window_timer_ids` `:8025`) | T3304 (todo, P2) unchanged; update line refs |
| PA-W21 | **changed** (still open; smaller) | `Surface.zig:1772-1790`, `takeParkedWindow` `:1799`; `pane_pool.zig:34` (`capacity` = 16), `:161` (`drain`) | `drain` still has no caller in the area (searched; the two other `.drain()` calls are `rim_cache`'s). But since T3000 only a window that took a pixel format is parked, so on the default composition path the pool stays empty and there is nothing to leak when a workspace closes in place. It now applies only to the plain SwapBuffers child and to a composition pane that fell back to it | T3305 (todo, P2): lower to P3 and say so in its triage reason |
| PA-W22 | still open | `HeroCarousel.zig:140-262`, `:326-347`; `hero_tile_card.zig:99`, `:132-157`; trigger `Window.zig:9169` (`heroOnSnapReady`) | the two carousel files are byte-identical | T3306 (todo, P3) unchanged |
| PA-W23 | **changed** (still open; smaller) | `Window.zig:11078-11099` (`deskFadeTick`); `PaneSidebar.zig:1148-1152` (`deskPainted`), `:6096-6110`; `desk_fade.zig:17` | The desk half is unchanged (`PaneDesk.zig` byte-identical): a full desk render per fade frame. The sidebar half is smaller: each frame's new desk generation used to free and re-create the card's DIB section; since T2995 it repaints the material into the kept section | T3307 (todo, P3): strike the "rebuilds the sidebar material's bitmap" half, keep the per-frame full desk |
| PA-W24 | still open | `SettingsWindow.zig:2251-2263` (`shellProblem`), `:2269-2279` (`installedShells`); `settings_controls.zig:357`; callers `Surface.zig:4697`, `new_tab_shell.zig:40`, `pane_restart.zig:78`, `ipc_settings.zig:478`, `SettingsWindow.zig:1441`, `:1459`, `:2430` | Unchanged (`SettingsWindow.zig` byte-identical) | T3866 (todo, P3) unchanged; update line refs |
| PA-W25 | still open | `PaneDesk.zig:3352-3361` (`setLightsApart`), `:3367` (`sendLights`); `chrome_comp.zig:2149` (`lightsUpload`); `Window.zig:17076-17086` (`syncLightsApart`); default `chrome_comp.zig:96` | Mechanism and sizes unchanged. T4177 changed only how a partial lights upload draws (one `BeginDraw` over the bounds). T4170's census read `lights_kb=0` in an idle and a cycle run, which had no busy pane, so it neither confirms nor refutes the lit-ring size | T3867 (todo, P2 since audit-6) unchanged; update line refs |
| PA-W26 | still open | `pane_sidebar.zig:580` (`max_items` = 512); `PaneSidebar.zig:704` (`tip_text`) | unchanged | T3868 (todo, P3) unchanged |
| PA-W27 | still open | `config_watch.zig:44` (`max_watched`), `Set.arm` `:125`; `viewer_watcher.zig:83`, `:171-198`; `App.zig:12098` (`rearmConfigWatch`), callers `:1242`, `:1731`, `:10853`, `reloadConfigIfChangedOnDisk` `:12135`; `SettingsSources.zig:125` | unchanged (`config_watch.zig`, `viewer_watcher.zig` byte-identical). New this round: `App.terminate` joins these watchers under the quit deadline's `config_watch` stage (T4147), which bounds a hang there and changes no cost | T4130 (todo, P3) unchanged; update line refs |
| PA-W28 | still open | `PaneSidebar.zig:4885-4922` (`sheenText`), callers `:5353`, `:5682`, `:5948`, `:5975`; `pane_sidebar_sheen_comp.zig:111-118` | unchanged shape: two `Dib32.create` (`:4893`, `:4895`), two extra body paints, one row-sized allocation (`:4916`), one hash per repaint of a composed busy row | T4131 (todo, P3) unchanged; update line refs |
| PA-W29 | still open; now measured | `chrome_comp.zig:96`, `deskUpload` `:1726-1763` (surface re-created at a new size `:1736-1751`), census `:1509-1520`; `Window.zig:16802` (`deskOnVisual`), `:17061` (`deskSinkUpload`), `applyView` `:5335`, `applyOcclusion` `:5361` | The surface is as audit-6 computed it: T4170's census read `desk` 4,810 KB plus `cap` 269 KB at 1400x860 (quoted from T4170), 4 bytes a pixel. It is still never released while the window is hidden (no host call in `applyView` / `applyOcclusion`). T4170 also showed the live surface was the small part of baseline-6's +26 MB: the rest was copies DirectComposition retires and keeps, which T4176 now trims at idle (quoted: idle 83.6 -> 72.5 MB, after a 10-pane cycle 162-167 -> 123 MB). What is left over baseline-5 is T4181's "fixed ~15 MB" (device about 10 MB, live desk and caption about 5 MB, quoted from T4181's title) | T4125 (todo, P2): record T4170's figure as its measurement; its release-while-hidden half is unchanged. T4181 (todo, P3) covers the same live surfaces from the other side; link the two or fold T4125's measure step into it |

No item is **wrong**. Seven were fixed since audit-6: five complete (PA-W11,
PA-W12, PA-W13, PA-W15, PA-W16) and two with a remainder (PA-W10, PA-W14).
Two are **changed**, both smaller, both as a side effect of those fixes
(PA-W21 by T3000, PA-W23 by T2995).

## Fix-commit review

### fe2c0e6131 (T2994, PA-W10): real fix for the paint, incomplete for the drag

- `PaintMemo(T)` holds a depth, a built flag and a value. `stackGrid()`
  (`Window.zig:13086`) asks it; inside a scope the first call builds through
  `stackGridOf(.visible)` and later calls get a copy with `lent = true`,
  whose `deinit` returns at once (`pane_stack_grid.zig`, `Grid.deinit`). The
  outermost `end` frees the one built.
- Scopes: `paintChromeRaw` and `paintMovedBands`. A `layoutSplits` run from
  inside a paint calls `bypass()`, after which that scope builds fresh and
  the caller owns the result, so no reader sees geometry from before the
  layout. The stale value is kept until the scope ends because a reader up
  the stack may hold the lent copy.
- A lent grid skips `stackGridOfTabIn` whole, so it also skips
  `noteStackRows` and its arena. The first build in the scope runs it, which
  is enough: nothing a paint does changes the trees.
- Only `stackGrid()` (the active tab, visible panes) is memoized.
  `stackGridOf(.all)`, `stackGridOfTab` for another tab and
  `stackGridShifted` build every time. The last one is the sidebar-edge drag
  model's probe, which is the hot caller audit-6 added to this finding; it
  is not inside a paint and would not be helped by this memo anyway. A cache
  keyed on (tree generation, rect), which audit-6 suggested, would cover it;
  the paint scope was the smaller change.
- No regression found. The memo is 24 bytes plus the grid per window.

### c0141b7d82 (T2995, PA-W11): real fix, complete

- `ensureMaterial` keeps the section when `card_surface.fits` (same width,
  height no taller than the section was made) and repaints the first
  `w * h` pixels; `GdiFlush` first, because a batched blit may still read
  the section.
- Memory: the section is up to 255 rows taller than the material (computed:
  at a 300 px panel about 300 KB, the figure the file's own comment gives),
  and it does not shrink when the window does, so a window once tall keeps a
  tall section until its width changes or the sidebar is destroyed. Small
  and bounded by the tallest the window has been.
- `release` keeps the two counters across a reset, so the drag summary's
  `sidebar_card_allocs` is honest across width changes.
- New cost: two `u32` reads at `WM_ENTERSIZEMOVE` and two more fields in the
  drag log line.

### ce6ebe5701 (T2996, PA-W12): real fix, complete

- The four paint paths (`paintStripFace`, `declareStripFace`,
  `declareMovingStrip`, `paintStripBandsAndNames`) take `stripLabelFont`,
  which returns the window's pair and remakes it only when the scale moves
  the pixel height. The measuring path (`stripLabelDc`) shares the same
  pair.
- `stripFont` now logs one `info` line per face it makes. That is two lines
  per window per scale, not a per-paint cost.
- The brushes are freed with the rest of the window-bound state
  (`releaseWindowBound`), so a workspace switch remakes them: two brushes
  added to PA-W20's list.

### 309269f75e (T2997, PA-W13): real fix, complete

- Three separate savings, each read at HEAD: (1) `update` issues
  `SetWindowPos` and the z-order heal only when `moveNeeded` (not shown, or
  the rect changed); (2) it re-renders only when `rerenderNeeded` (never
  painted, a new size, or new content), so a divider drag's moves reuse the
  layered bitmap; (3) `repaint` draws into a kept `Dib32` and passes a null
  destination DC to `UpdateLayeredWindow`, so a paint creates no DC and no
  DIB section.
- The badge measures its label once per font (`label_size`).
- The dots: `tick` asks the owning window `inUse()` through a function
  pointer and returns before `repaint` when it is not. The timer is not
  killed (see the verdict). `hide` clears `painted`, so the first show after
  a hide always paints.
- Memory: one DC and one DIB section per pane that has ever shown a pill or
  a badge, kept until the pane closes (pill-sized: tens of KB).
- Risk checked: a layered window keeps its bitmap across a move-only
  `SetWindowPos`, which is the premise; a size change is caught by the box
  compare.

### f2f1070beb (T2998, PA-W14): real fix for the helpers, incomplete

- `GdiCache(32)`: a linear scan of 32 slots per lookup, LRU eviction that
  deletes the evicted handle. Callers select a cached object for one
  primitive and restore the previous one, so an evicted object is not
  selected when deleted. Read at each converted call site: true for all
  nine.
- The tables are `threadlocal` and have no caller of `deinit`: up to 64 GDI
  objects per painting thread for the life of the process. Chrome paints on
  the GUI thread, so that is 64 objects, not a leak.
- Not converted: every painter that creates its brush inline rather than
  through `fillRect` / `fillRound` / `fillEllipse`, and every region. The
  verdict row lists them.
- A working set larger than 32 colors in one paint would thrash exactly as
  before; the sidebar's rows paint a handful of theme colors plus one tag
  color per row, so a window with more than about 25 distinct tab or row
  tag colors is the only way there. Not a finding.

### b8d2947706 (T2999, PA-W15): real fix, complete

- The `errdefer` sits directly after the second `CreateEventW`, before any
  step that can fail, and `closeSyncEvents` nulls the fields, so `deinit`
  after a failed init does not close twice.
- `addTab` now destroys the allocation on a failed init, as the split and
  restore paths did.

### b96d0604d1 (T3000, PA-W16): real fix, complete

- `parkWindow` asks `windowPixelFormat(hwnd)` (one `GetDC` /
  `GetPixelFormat` / `ReleaseDC` per pane close) and `mayPark` refuses a
  window without one.
- Side effect on PA-W21: see its verdict.

### 04cb6f3a8b, faf63a7b37, 75fab0af7e (T4170, T4176, T4177): the chrome's GPU memory, measured and partly given back

Not PA fixes, but they are the measurement PA-W29 asked for.

- T4170: the census is a pure sum over the host's live surfaces and logs
  only under `GHOZTTY_COMP_CENSUS`; `logCensus` is one cached bool test at
  each surface create or release.
- T4176: every real commit (`Host.commit`, `chrome_comp.zig:1780-1788`) now
  also calls `armIdleTrim`, which is a `SetTimer` on the window (one call
  per chrome commit, so one per frame of any chrome animation). One second
  after the last commit the timer runs a bare `Commit`; a second later a
  bare `Commit` and `IDXGIDevice3::Trim`; a second later the same again and
  the timer is killed. It restarts from zero while a batch or hold is open
  or the drag thread exists. The trim is on the process's one D3D11 device,
  which the pane renderers share: PA-W30.
- T4177: one draw over the bounding box of the dirty rectangles instead of
  one per rectangle. For rectangles far apart this uploads more pixels than
  before (at most one surface's worth, as its comment says); the commit
  measured no change in memory and zero repeat draws, so the multi-draw
  theory behind it was not the cause. The larger upload is a small CPU cost
  on a partial desk paint whose dirty rectangles are scattered (two rings on
  opposite corners make the bounds nearly the whole desk). Not costed; noted
  for T4180's resize A/B.

### a12a8268f0 (T4104), 1b0d6bebc4 (T4147): two new threads

- The hang watchdog runs for the life of the message loop: PA-W31.
- The quit deadline thread exists only from a quit-to-install or restart to
  process exit and polls until the budget; default stack (counted under
  PA-W01). `markTeardown` is one store per teardown stage.

## New findings

| PA | P | Where | Cost | Fix |
|---|---|---|---|---|
| PA-W30 | P3 | `chrome_comp.zig:1156-1194` (`IdleTrim`), `armIdleTrim` `:1799-1803`, `idleTrimTick` `:1808-1824`, `trimDevice` `:1830-1834`; `Window.zig:18881-18887`, `:25865-25866` | computed: every quiet spell of a window's chrome ends in three timer wakeups, three empty DirectComposition commits and two `IDXGIDevice3::Trim` calls on the D3D11 device every pane renderer shares; a chrome that changes every 3 s or slower (a title per command) pays it each time. The trim's cost to a pane that is drawing at that moment is not measured | measure a streaming pane's frame times across a trim; then trim once, and only when the commits since the last trim are enough to have left copies |
| PA-W31 | P3 | `hang_watchdog.zig:37-38`, `:79`, `run` `:95-120`; `App.zig:2653-2654` | computed: one more thread for the life of the process (256 KB stack) that wakes once a second and wakes the GUI thread once a second with a sent `WM_NULL`, in every state including hidden and all-minimized, where T2991 had brought UI-thread wakeups to zero | have the GUI thread stamp a tick counter from its message loop and the watchdog read it; send the question only when the stamp is old; park the watchdog with the visibility poll |

### PA-W30: the idle trim runs after every quiet spell of the chrome, on the device the panes draw with (P3)

- **Where:** `Host.commit` (`chrome_comp.zig:1780-1788`) calls
  `armIdleTrim` (`:1799-1803`), which resets the stage and calls
  `SetTimer(hwnd, IdleTrim.timer_id, 1000)`. The window routes the timer to
  `chromeIdleTrimTick` (`Window.zig:18881-18887`, dispatched at
  `:25865-25866`), which calls `Host.idleTrimTick` (`chrome_comp.zig:1808-1824`).
- **Mechanism:** `IdleTrim.tick` (`:1182-1193`) steps `commit`,
  `commit_trim`, `last`. `idleTrimTick` runs `commitDevice` at each step and
  `trimDevice` at the second and third, then asks for the timer to be
  killed. `trimDevice` (`:1830-1834`) queries `self.device` for
  `IDXGIDevice3` and calls `Trim`. `self.device` is the process's one D3D11
  device (audit-6: `Host.init` takes it, T3074), the one the pane renderers'
  composition presenters use; the function's own comment says "the renderer
  threads sharing it are safe", which is about locking, not about what the
  driver drops for them.
- **Cost:** computed count: per quiet spell per window, 3 GUI-thread timer
  wakeups, 3 `Commit` calls with nothing changed, 2 `Trim` calls. Plus one
  `SetTimer` per real commit (a chrome animation commits once per frame).
  How often a spell ends: any chrome change followed by 3 s of none, so a
  shell that retitles its tab per command, a hover across the strip, a focus
  change, each busy-light run. With several windows, each host runs its own
  sequence against the same device. Inferred, not measured: `Trim` tells the
  driver to drop what it holds on the application's behalf for the whole
  device, so a pane that is presenting through that device at that moment
  may re-allocate what was dropped; whether that shows as a late frame in a
  streaming pane is the open question. T4176 measured memory only (quoted:
  idle 83.6 -> 72.5 MB, after a cycle 162-167 -> 123 MB), and T4177 then
  found the per-cycle residue back at baseline-5's size.
- **Introduced by:** faf63a7b37 (T4176), a memory fix. The saving is real
  and this does not undo it.
- **Fix:** first measure a busy pane's present intervals across the two
  trims (the resize trace's frame clock is enough). If a hitch shows: trim
  once, not twice; skip the sequence when fewer than a handful of real
  commits happened since the last trim (one title change leaves one retired
  copy, not a pool); and stretch the quiet time so a per-command title does
  not trigger it.
- **Risk:** low.
- **Confidence:** high on the counts and the shared device; low on the
  hitch, which is why the fix starts with a measurement.
- **Cross-area:** area R (the pane presenters on the shared device, T2968 /
  T3074) and T4181 / T4180, which measure the same host.

### PA-W31: the hang watchdog wakes two threads a second for the life of the process (P3)

- **Where:** `App.run` starts it as the message loop begins
  (`App.zig:2653-2654`); `hang_watchdog.start` spawns `run` with a 256 KB
  stack (`hang_watchdog.zig:79`) in every build (only the two environment
  seams are debug-only).
- **Mechanism:** `run` (`:95-120`) loops `Sleep(1000)` then
  `SendMessageTimeoutW(msg_hwnd, WM_NULL, ..., 2000)`. A cross-thread send
  wakes the GUI thread out of its wait to answer, and the watchdog thread
  wakes again when the answer returns. Nothing parks it: not a hidden
  session, not every window minimized, not a window nobody is using.
- **Cost:** computed: 1 watchdog-thread wakeup and 1 GUI-thread wakeup per
  second, always; one thread and 256 KB of stack for the process's life
  (Zig passes `stack_size` to Windows as the commit, per PA-W01's
  mechanism). Against baseline-6's idle figure of about 92 wakeups a second,
  most of them the driver's, this is small. It matters where PA-W07 was
  filed: a minimized or locked process, in which T2991 stopped the last
  periodic UI-thread wakeup, now has one again. The first unanswered probe
  also loads the dump writer (`preloadDumpWriter`), once.
- **Introduced by:** a12a8268f0 (T4104). A feature (hang reports), not a
  regression from a fix.
- **Fix:** let the GUI thread store `GetTickCount64` into an atomic each
  time its loop dequeues a message or returns from its wait, and have the
  watchdog read that; send `WM_NULL` only when the stamp is older than a
  second (an idle loop is not a hung one, so the send stays as the
  tie-break). And stop asking while the visibility poll is parked, or
  lengthen the period there: a process nobody can see cannot be seen to
  hang.
- **Risk:** low; the threshold logic (`hang_detect.Detector`) is unchanged.
- **Confidence:** high.
- **Cross-area:** area C owns `src/crash/` (`hang_detect.zig`,
  `writeHangReport`); the thread and its wakeups are this area's.

No other new finding survived. Candidates read and dropped as too small, not
on a shipping path, or once per event: `armIdleTrim`'s `SetTimer` per commit
(folded into PA-W30); `brush_cache`'s per-thread tables without a `deinit`
(64 objects); the sidebar card section's grow-only height; the pill's and
badge's kept DIB; `windowPixelFormat` per pane close; `stripFont`'s log
line; the quit deadline thread (quit only); `sbsApplyThread` and
`tidyThread` (once per update, once per launch; under PA-W01);
`updateMode` and `msiProductOf` (update check only); Report a Problem (a
menu click); `growLatchGuard`'s QPC spin, up to about 6 ms on the GUI thread
per grow step (behind `GHOZTTY_RESIZE_GROW_LATCH`; worth a line on T4154
before it is turned on); `viewerGoesAhead`'s `childClientRect` per viewer per
divider-drag move; the env knobs added since audit-6
(`GHOZTTY_COMP_IDLE_TRIM`, `GHOZTTY_COMP_CENSUS`,
`GHOZTTY_SIDEBAR_CARD_REALLOC`, `GHOZTTY_RESIZE_GROW_HOLD`,
`GHOZTTY_RESIZE_GROW_LATCH`, `GHOZTTY_RESIZE_NOEDGEPREDICT`,
`GHOZTTY_VIEWER_PREPLACE`, all read once); the draw ledger (16 slots
scanned per draw); `logCensus` (one bool test per surface change).

## Checked and found clean

- `PaintMemo`: a `bypass` never frees a value a reader may still hold, and
  stale state does not carry into the next scope (`end` clears it).
- `closeSyncEvents` is idempotent, so `deinit` after a failed `initOnce`
  closes nothing twice.
- A cached brush or pen is never left selected across another cache lookup
  at any converted call site.
- `idleTrimTick` holds off while `hold`, `defer_commit` or `commit_pending`
  is set or the drag composition thread exists, so a bare commit cannot put
  up half of a batch; the timer id is in `window_timer_ids`, so a
  surrendered window's pending tick does not fire into the adopter.
- The hang watchdog stops reporting before teardown (`defer
  hang_watchdog.stop()`), and exits when the message window is gone.
- No new `FrameClock.arm` and no new process-life `SetTimer` in the
  non-viewer diff other than the idle trim's (self-killing) one.
- `sheet_workers` remains the area's only `Thread.Pool`.
- `pollVisibility` is unchanged since audit-6.

## Not covered

- No build, test or measurement. PA-W30's hitch and PA-W20's switch cost
  with the host on each still need a number; PA-W29's is now T4170's.
- The viewer panes and their composition hosting (`ViewerPane.zig` +238,
  `viewer_comp.zig` +221, `viewer_band_comp.zig`, `viewer_cards_comp.zig`,
  `viewer_toc_place.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`), and
  the viewer hooks added to `chrome_comp.zig` (`viewerPageVisual`,
  `viewerBackdrop`, `mirrorPlace`, `slideUpload`, `slidePlay`), beyond a
  scan for surfaces and timers: area V. T4150's page prediction on a
  right/bottom edge grow is default-on and is theirs to cost.
- `IpcServer.zig`, `IpcHandlers.zig`, `LocalAgent.zig`, `agent_upgrade.zig`,
  `ipc_stall_report.zig`, `ipc_report_problem.zig`: area I.
- `DirectoryProbe.zig`, `AgentIntegration.zig`, `worker_pool.zig`,
  `src/os/reusable_thread.zig` (T3008): area M's PA-M08; read only for the
  spawn count.
- `crash_auto_send.zig` (+98, Report a Problem and the hang tag),
  `src/crash/`: area C.
- `msi_migrate.zig` (+1006), `update_sbs.zig` (+752), `setup_sbs.zig`
  (+761), `setup_main.zig`, `move_image.zig`, `install_restart.zig`,
  `update_apply.zig`, `update_install.zig`: install and update paths, once
  per update or in a separate executable; read only for threads started in
  the app.
- `PaneDesk.zig`, `shadow_layer.zig`, `blade_layer.zig`: unchanged since
  audit-6 and no further read than audit-6 gave them.
- Whether `Trim` on the shared device costs the pane presenters anything
  (PA-W30) is a driver question no reading settles.

## Summary

- **Fixed (all rounds):** 12 (PA-W02, PA-W04, PA-W05, PA-W06, PA-W07,
  PA-W09, PA-W11, PA-W12, PA-W13, PA-W15, PA-W16, PA-W17); new this round:
  PA-W11 (c0141b7d82, T2995), PA-W12 (ce6ebe5701, T2996), PA-W13
  (309269f75e, T2997), PA-W15 (b8d2947706, T2999), PA-W16 (b96d0604d1,
  T3000)
- **Fixed (incomplete):** 5 (PA-W01: remainder T3075, now 40 sites; PA-W03:
  remainder T3117 and PA-W18/T3143; PA-W08: 20 Hz remains over a viewer;
  PA-W10: fixed by fe2c0e6131 for a chrome paint, the sidebar-drag probes
  and every caller outside a paint still build; PA-W14: fixed by f2f1070beb
  for the helper functions, the inline brushes and every region remain)
- **Still open:** 10 (PA-W18, PA-W19, PA-W20, PA-W22, PA-W24 to PA-W29)
- **Changed:** 2, both smaller (PA-W21: since T3000 nothing is parked on the
  default path, so nothing is left behind there; PA-W23: since T2995 the
  crossfade no longer re-creates the sidebar card's bitmap per frame)
- **Wrong:** 0
- **New:** 2 (PA-W30 P3, PA-W31 P3)

Open P0/P1 in area W: none.

Open P2: PA-W18 (T3143), PA-W19 (T3144), PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), and the follow-ups earlier fixes filed (T3075, T3116, T3117,
T3118, T3119, T3120, T3122). Open P3: PA-W21 (T3305, lower from P2), PA-W22
(T3306), PA-W23 (T3307), PA-W24 (T3866), PA-W26 (T3868), PA-W27 (T4130),
PA-W28 (T4131), PA-W30 and PA-W31 (no task yet), and the two unfiled
remainders (PA-W10's sidebar-drag grid builds, PA-W14's inline brushes and
per-tab region).

No fix commit since audit-6 introduced a regression that was found. The
seven PA fixes are real; two stop short of the whole finding. Two non-PA
commits introduced a cost: the idle trim (PA-W30, from the GPU-memory fix
T4176) and the hang watchdog (PA-W31, from T4104). Neither is on a path a
user would notice today; PA-W31 gives back a little of what PA-W07 saved.

Still unproven by measurement, per their own task files: the CPU drop of
PA-W02 (T3116) and of PA-W04 (T3118). Newly in need of a measurement:
PA-W30. Measured since audit-6: PA-W29 (T4170).
