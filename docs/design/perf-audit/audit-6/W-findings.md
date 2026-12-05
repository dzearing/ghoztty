# Audit-6, area W: the win32 frontend (T3877)

- **Date:** 2026-12-05
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** audit-6, a re-audit of `../audit-5/W-findings.md` (PA-W01..PA-W26),
  with `../audit-1..4/W-findings.md` for each id's original description
- **Scope:** `src/apprt/win32/` without the renderer presenters and the viewer
  panes (the viewer's composition hosting, T4077-T4099, was read only where
  `Window.zig` carries it)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured this turn. Every verdict is from reading the code
at HEAD and the diffs since audit-5; every cost is either quoted from a commit
message, a task file or an earlier audit (and said to be) or computed/inferred
from the code.

## Method

1. Read audit-5's file whole; took its 26 ids as the list to reconcile.
2. Task states from the task files' front matter
   (`docs/design/windows-parity-tasks/T*.md`). **Three PA-W tasks closed since
   audit-5**: T2991 (PA-W07, f96c6723d6), T2992 (PA-W08, 98c45a3027), T2993
   (PA-W09, 3a599e2ce9). Every other one that was `todo` is still `todo` with
   `commits: []`. The three audit-5 findings have tasks now: T3866 (PA-W24),
   T3867 (PA-W25), T3868 (PA-W26), all `todo`, P3.
3. `git diff --stat 5eaac0760a 20800f5d47 -- src/apprt/win32` and
   `git log 5eaac0760a..20800f5d47 -- src/apprt/win32` (117 commits), then
   each open finding's functions re-located at HEAD by name and re-read.
4. Read the three fix commits' diffs in full.
5. For new findings: read the edge-drag / commit-at-frame diffs (b61fe52bdc,
   cf9073343f, 5da9a58557, 147ab7d87d, 5fc3563261, and the sidebar-drag model
   of 5292ea507e), the default flip of the compositor chrome (5b90c1d9e7),
   the config watch (7909c1bfd2), the sidebar sheen text layer (8481cd136b),
   the slow-IPC report (834d4684a5), the whole-desk shared compose
   (69fb6b39cc), the covered-hero hold (d7f9df951c), the session count probe
   (8f1f7d9ff0) and the chooser load probes (1fedb8bcfa); and searched the
   area diff (viewer files left out) for every added `SetTimer`,
   `FrameClock.arm`, `Thread.spawn`, pool spawn, `CreateFontW`,
   `CreateDIBSection`, `CreateEventW`, registry open and environment read.

## What moved since audit-5

`git diff --stat 5eaac0760a 20800f5d47 -- src/apprt/win32`: 132 files, +17142 /
-12852. About 7,000 of the removed lines are the retired viewer feedback
composer (T3960-T3963) and `RegionSelector.zig`; most of the added volume is
the viewer's composition hosting (out of scope), `PaneDesk.zig` (+1267),
`Window.zig` (+1707), `SettingsWindow.zig` (+1025), `shadow_layer.zig` (+679),
`chrome_comp.zig` (+688) and `PaneSidebar.zig` (+619). In scope, by what it
does to cost:

| Commit(s) | Task | PA | What it did in this area |
|---|---|---|---|
| f96c6723d6 | T2991 | PA-W07 | the visibility poll parks (`KillTimer`) while the session is hidden or every window is minimized, and re-arms on a restore, a new or undone window and a session change |
| 98c45a3027 | T2992 | PA-W08 | a shown grab handle over a still terminal stops its 50 ms timer once a `TME_LEAVE` watch is armed on the window under the pointer |
| 3a599e2ce9 | T2993 | PA-W09 | the light/dark answer is cached beside the accent (`system_colors.usesLightTheme`), and `chrome_theme.resolve` is memoized on its two inputs |
| 5b90c1d9e7 | T3954 | none (default flip) | `chrome_comp.default_on = true`: every window gets a chrome compositor host unless `GHOZTTY_COMP_CHROME=0`. Changes the reach of PA-W25 and the size of PA-W20; see PA-W29 |
| 16cb712bb7, 0d41db2e1e, 4b8084398e, a897a2998b, 9614bac9a5, 54423947fe, 85ea0e180c, 0b513e7689 | T2843 | none (perf) | the compositor chrome's fold-glide tick, quoted by the commits as 7.9 ms down to 3.65 ms: glow layer updated in place and only while a fade runs, the desk no longer painted twice, no overlay copy nothing paints |
| 69fb6b39cc, 8b2d9f9647, cc44fa9fa6 | T4024, T4023, T4026 | none (perf) | a whole desk compose is shared among the sheet workers by row bands; a blade-open click no longer rebuilds the glow or re-sends the whole desk |
| d7f9df951c | T2982 | none (perf) | a covered hero window stops its thumbnail requests; `SIZE_RESTORED` no longer re-shows hidden panes on each size step. Narrows PA-W19's reach |
| 5da3e47902, beefae50c5, 4aa4364a02 | T2774, T2744, T2729 | none (perf) | less background copying per resize step; a sidebar edge drag pulling outward repaints the panel less |
| 5292ea507e, 5fc3563261, 43a148c188 | T2815, T4097, T4085 | none (feature) | a sidebar-edge drag hands its panes (and composition-hosted viewer pages) to the drag composition thread; each move measures the layout two or three times. Touches PA-W10 |
| b61fe52bdc, cf9073343f, 5da9a58557, 147ab7d87d | T3968, T4083, T4093 | none (feature, knob) | commit-at-frame: an edge step's chrome commits, pane frames and viewer moves are held to `WM_WINDOWPOSCHANGED`. Off unless `GHOZTTY_RESIZE_COMMIT_AT_FRAME` is set |
| 7909c1bfd2 | T4071 | none (feature) | the config files are watched and a change outside the app reloads: PA-W27 |
| 8481cd136b | T2844 | none (feature) | a busy sidebar row's name and icon are a text layer over its compositor sheen: PA-W28 |
| 8f1f7d9ff0, 1fedb8bcfa, 202287ebfa | T2687, T2900, T4103 | none (feature) | three more default-stack worker spawns (session count, chooser load dial, crash send). Counted under PA-W01 |
| 834d4684a5 | T2934 | none (tooling) | a slow IPC request logs its stage; a timed wait on the IPC thread only |
| 0365df128f | T2930 | area R | a thumbnail readback is collected asynchronously; the landing buffer's free/re-alloc (PA-W19) is unchanged |

Files the open findings cite that are **byte-identical** to audit-5's:
`KeyStateIndicator.zig`, `ReadonlyBadge.zig`, `HeroCarousel.zig`,
`hero_tile_card.zig`, `desk_fade.zig`, `size_burst.zig`,
`strip_label_memo.zig`, `pane_pool.zig`, `sheet_workers.zig`,
`activity_sample.zig`, `ActivityMonitor.zig`, `pane_sidebar.zig`,
`pane_restart.zig`, `wsl_distros.zig`, `src/os/thread_stack.zig`,
`src/os/reusable_thread.zig`. `Window.zig` grew by 80 to 1,330 lines above
each cited site, `App.zig` by 45 to 360, `PaneSidebar.zig` by 30 to 400,
`PaneDesk.zig` by about 750, `Surface.zig` by about 5 to 20; every line
number below is re-read at HEAD.

## Verdicts

Confidence is **high** (cited lines read at HEAD, mechanism traced) unless a
row says otherwise. Costs are as the earlier audits recorded them (inferred
unless marked) where the mechanism did not change.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | fixed (incomplete), remainder slightly larger | `src/os/thread_stack.zig:33-36`, `:48-50`; still default: 42 `Thread.spawn(.{}` sites in 29 files, e.g. `App.zig:12166`, `:13027`, `:14286` | 90e57ab70 as before. Three new short-lived default-stack spawns: `agent_session_count.zig:116` (T2687, at most one per 2 s while Settings re-lays out), `chooser_load_conn.zig:322` (T2900, one per visible relay row's dial while the chooser is open), `crash_auto_send.zig:208` (T4103, once after a crash; it sleeps before it sends, so it holds the stack longer). Each is a 16 MB commit for its lifetime (computed from PA-W01's mechanism) | T2985 stays closed. Remainder is T3075 (todo, P2); add the three sites |
| PA-W02 | **fixed** (2fe99e84f, T2986), unchanged | `Window.zig:23235-23272` (`dropDeskCanvas`, `noteSizeStep`, `settleSizeBurst`), timer set `:23260`, kill `:23269`, `:25787`, tick `:25555`; id `:429` | Same shape. Commit-at-frame (T3968/T4083) reuses the burst's pane list when its knob is set and does not touch this path otherwise (`prelayoutForPos`, `at_frame = !burst and commitAtFrame()`) | T2986 closed. T3116 (todo) still owns the release measurement |
| PA-W03 | **fixed (incomplete)**, unchanged | gate `Window.zig:21659-21662`, `chromeBandReach` `:21704`; still over-wide: `invalidateTabBar` `:20912-20924`, `invalidateCaption` `:20935-20940` | Remainder unchanged: (a) PA-W18; (b) per-title measurement every strip paint (`:22039` via `measureTitleText` `:21233`), T3117; (c) a region and a brush per tab per strip paint (`:22188`, `:22209`), PA-W14's family | T2987 closed; T3117 (todo), T3143 (todo) open |
| PA-W04 | **fixed** (f51045ceb, T2988), unchanged | `Window.zig:20758` (`onPaneTitleChanged`), `invalidateTuckedStripName` `:16105`; memo field `:1260`; `strip_label_memo.zig` unchanged | Unchanged shape | T2988 closed. T3118 (todo) owns the unproven CPU criterion |
| PA-W05 | **fixed** (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1:852`, `:889`, `:903` | Tooling only; the three functions are present at HEAD. Not re-read line by line | T2989 closed. T3119, T3120 (both todo) |
| PA-W06 | **fixed** (c23205794, T2990), unchanged | `activity_sample.zig:157`, pool `:167`; `ActivityMonitor.zig:548` | both files unchanged | T2990 closed. T3122 (todo, P2) |
| PA-W07 | **fixed** (f96c6723d6, T2991), complete for what it was filed as | `App.zig:1616-1638` (`pollVisibility`), `visibilityPollParks` `:1646`, `armVisibilityPoll` `:1654-1665`, `parkVisibilityPoll` `:1667-1674`; re-arm sites `App.zig:1210`, `:8806`, `Window.zig:25681`, `CloseUndo.zig:676`, `:721`; session change `App.zig:1599-1611` | See the fix-commit review. The timer is killed when the session is hidden or every window with an HWND is minimized. By design it still ticks at 4 Hz while any window is not minimized, a fully covered one included (nothing reports "uncovered"), so a visible idle process keeps its four UI-thread wakeups a second | T2991 closed. No follow-up needed; the covered-window tick is a recorded decision in the code |
| PA-W08 | **fixed (incomplete)** (98c45a3027, T2992) | `pane_grab_handle.zig:214-215`, `keepPolling` `:231-239`, `leaveMoved` `:250`; `PaneGrabHandle.zig:170-177` (`poke`), `:180-209`, `:290`, `watchLeave` `:297-313`, `:315-327`; `App.zig:2884-2886`, `routeGrabLeave` `:2944` | See the fix-commit review. Remainder: the 50 ms timer still never stops while the pointer rests over a viewer pane (`if (p.over_viewer) return true`, handle shown or not), and while a shown handle cannot arm a watch (pointer on a non-client point or on another thread's window, `watchLeave` returns false) | T2992 closed. Remainder is small and has no task; note it on T2997's family or leave it |
| PA-W09 | **fixed** (3a599e2ce9, T2993), complete | `system_colors.zig:84-87` (`invalidate`), `:158-165` (cache), `usesLightThemeLive` `:169`; `Window.zig:1832-1834`, `chromePalette` `:1848-1861`, `chromePaletteFor` `:1873-1880`; invalidation `Window.zig:2384`, `:25424`, `:25462` | See the fix-commit review. `usesLightThemeLive` has no caller outside `system_colors.zig` (searched). A debug build still calls `debugMarkerEnabled` per palette, which is cached (`Window.zig:1808-1810`) | T2993 closed |
| PA-W10 | **changed** (still open; one more hot caller) | `Window.zig:13085-13117` (`stackGridOfTabIn`): `buildWith(gpa, ...)` `:13106`, `defer built.deinit(gpa)` `:13107`; an arena per call in `noteStackRows` `:13124-13129` (called at `:13094`); new callers `stackGridShifted` `:13077-13083`, `sidebarDragModel` `:19057` (probes `{ 8, -8 }`), `preplaceDragVisuals` `:18876` | Same mechanism; 27 call sites of `stackGrid()`/`stackGridOfTab(` (26 at audit-5). New since T2815 (5292ea507e): with the panes in the composition tree, every pointer move of a sidebar-edge drag builds the grid once in `preplaceDragVisuals` and once or twice more in `sidebarDragModel` (one shifted layout per probe until one gives a linear model), each with its own heap build and its own `noteStackRows` arena. So a sidebar drag move pays two or three grid builds before the layout pass pays its own (count computed; time not measured, `grid_cost` `:13404` counts it under the resize trace) | T2994 unchanged in priority; update line refs and add the sidebar-drag caller: a cached grid per (tree generation, rect) removes all of them |
| PA-W11 | still open | `PaneSidebar.zig:6076-6081` (cache stale on a new `desk_gen`, then `cache.release()`), `:1126-1129` (`deskPainted`) | Same mechanism | T2995 unchanged; update line refs |
| PA-W12 | still open | `Window.zig:15640-15652` (two brushes, two `stripFont` fonts per `paintStripBandsAndNames`); also `:11486`, `:11815`, `:12003`; `stripFont` `:15831-15850`; cached pair `:16075-16076` | unchanged shape | T2996 unchanged; update line refs |
| PA-W13 | still open | `KeyStateIndicator.zig:550-554` (`tick`), `:310-319`, `:644`, DIB `:671`, `:706`; `ReadonlyBadge.zig:175`, `:194-203`, `:208`, DIB `:275` | both files unchanged | T2997 unchanged |
| PA-W14 | still open | `Window.zig:21851-21853` (`fillEllipse`: brush + pen), `:21899-21901` (strip button: region + brush), `:22188`, `:22209` (per tab), `:21472-21504`; `PaneSidebar.zig:2535`, `:2543`, `:2555-2557`; `BannerOverlay.zig:1707`, `:1756-1757`, `:2260` | per-call create/delete, unchanged. `brush_cache` is still imported only by dialogs, `Surface.zig` and `App.zig` | T2998 unchanged; update line refs |
| PA-W15 | still open | `Surface.zig:996`, `:999` (two `CreateEventW`), early exits `:1007`, `:1046`, first errdefer `:1048`; closed only in `deinit` `:1583-1590`; `Window.zig:4441-4442` (no destroy on a failed init) vs the guarded siblings `:4870-4874`, `:19363-19367` | unchanged shape | T2999 unchanged; update line refs |
| PA-W16 | still open | `Surface.zig:1719-1722`, `parkWindow` `:1728-1745`, `takeParkedWindow` `:1749-1771`; `pane_pool.zig:30` (`capacity`), `:148` (`drain`) | unchanged | T3000 unchanged |
| PA-W17 | **fixed** (99efd0c58, T3095), unchanged | `sheet_workers.zig:47`; `src/os/thread_stack.zig:48-50` | Still the only `Thread.Pool` in the area. The new whole-desk compose (T4024, `PaneDesk.composeWholeShared`) uses the same pool | T3095 closed |
| PA-W18 | still open | `Window.zig:20912-20924`, `:20935-20940` (both `right = 10000`); gate `:21659-21662`; `mergedChrome` `:3056` | `invalidateTabBar()` has 23 references, as at audit-5 | T3143 (todo, P2) unchanged |
| PA-W19 | still open, reach smaller | `Surface.zig:3190` (free, via `freeSnapBufferLocked` `:3223-3227`), `:2997-3003` (re-alloc); driver `Window.zig:9054-9069`, `HERO_SNAP_INTERVAL_MS` = 150 `:354` | Mechanism unchanged. T2982 (d7f9df951c) holds the heartbeat's requests while the window is covered as well as minimized (`:9062-9068`), so only a hero window somebody can see pays it | T3144 (todo, P2) unchanged |
| PA-W20 | **changed** (still open; larger on the default path) | `Window.zig:8068-8128` (`surrenderWindow`), `:2915-2967` (`releaseWindowBound`), `:8131-8150` (`adoptWindow`, host created `:8147-8151`); `WindowBound` `:8001-8011`; `App.zig:8541` (`showWorkspace`); `chrome_comp.zig:1172-1232` | Same list destroyed and rebuilt. Since T3954 the chrome host in that list exists on every window by default, so each single-window workspace switch now also releases and rebuilds a Direct2D factory, device and context, a DirectComposition device and target, and every surface on them, and the first paint after uploads the whole desk. The D3D11 device is the process's one (`chrome_comp.zig:1179-1190`, T3074), so that part is not rebuilt. Size inferred, not measured | T3304 (todo, P2): add the host to its list and measure a switch with it on |
| PA-W21 | still open | `Surface.zig:1728-1745`, `:1749-1751`; `Window.zig:8068`, `:25183` (`onDestroy`); `pane_pool.zig:148` | `drain` still has no caller in the area (`pane_pool` is referenced only for `give`, `take`, `mayPark`, `reusable`, `enabled`, `contextHome`) | T3305 (todo, P2) unchanged; update line refs |
| PA-W22 | still open | `HeroCarousel.zig:140-262`, `:326-347`; `hero_tile_card.zig:99`, `:132-157`; `pane_elevation.zig:343`; trigger `Window.zig:9139` (`heroOnSnapReady`) | the two carousel files are byte-identical | T3306 (todo, P3) unchanged |
| PA-W23 | still open | `Window.zig:11045-11066` (`deskFadeTick`); `PaneDesk.zig:398-399`, `:3470`, `:3544-3548`; `PaneSidebar.zig:1126-1129`, `:6076-6081`; `desk_fade.zig:17` | unchanged shape | T3307 (todo, P3) unchanged; update line refs |
| PA-W24 | still open | `SettingsWindow.zig:2251-2263` (`shellProblem`), `:2269-2279` (`installedShells`), `:2283-2295`; `settings_controls.zig:357`; callers `Window.zig:23828-23830`, `:24071-24073`, `Surface.zig:4638`, `:4742`, `:6890`, `new_tab_shell.zig:40` | Unchanged. Two more callers, both a click in Settings (`SettingsWindow.zig:1441`, `:1459`, T3910) | T3866 (todo, P3) unchanged; update line refs |
| PA-W25 | **changed** (still open; now on the default path) | `PaneDesk.zig:3352-3361` (`setLightsApart`), `:3367-3406` (`sendLights`); `chrome_comp.zig:1838-1887` (`lightsUpload`), `:1889-1895`; `Window.zig:16602-16603`, `:17007-17017`; default `chrome_comp.zig:96` | Mechanism and sizes unchanged: a window-sized `lights_px` and a window-sized composition surface while any ring is lit. T2843 moved the focus glow back into the desk at rest but `syncLightsApart` is still driven by `glow_capable` (`on_visual and glowOnCompositor()`), not by whether glow layers are up, so the lights stay on their own layer at rest. Reach changed: audit-5 rated this P3 because the host was opt-in and said it becomes P2 the day the host is on by default. That day was 5b90c1d9e7 (T3954) | T3867: raise to P2 and rewrite its triage reason (the "only on compositor chrome" bound is now every window) |
| PA-W26 | still open | `pane_sidebar.zig:580`; `PaneSidebar.zig:702`, `:753`, `:323` | unchanged | T3868 (todo, P3) unchanged |

No item is **wrong**. Three are **changed** (PA-W10, PA-W20, PA-W25), all
larger. Three were fixed since audit-5 (PA-W07 and PA-W09 complete, PA-W08
with a remainder).

## Fix-commit review

### f96c6723d6 (T2991, PA-W07): real fix, no regression found

- `pollVisibility` counts windows that own an HWND and how many are iconic,
  then parks when `session_hidden or iconic >= windows` (`App.zig:1634-1637`).
  Parking is `KillTimer` plus a debug log line.
- Every way out re-arms: `WM_SIZE` to a non-minimized state
  (`Window.zig:25681`), a new window (`App.zig:8806`), both undo-close paths
  (`CloseUndo.zig:676`, `:721`), and `onSessionChange`, which calls
  `pollVisibility` itself (`App.zig:1610`) and so re-arms through its `else`.
- New cost on a hot path: `armVisibilityPoll` on every non-minimized
  `WM_SIZE`, which is one branch while armed (`:1655`). One `IsIconic` per
  window per tick.
- Not covered by it, by design: a fully covered window, and any visible idle
  window. The 4 Hz UI-thread wakeup remains whenever one window is not
  minimized.
- `occlusion.disabled()` returns before the park decision (`:1618`), so with
  the occlusion knob off the timer keeps running and does nothing. Debug knob
  only.

### 98c45a3027 (T2992, PA-W08): real fix for the terminal case, incomplete

- The timer stops only when `keepPolling` sees a still pointer over a
  terminal and `watchLeave` armed `TrackMouseEvent(TME_LEAVE)` on the window
  under the pointer (`PaneGrabHandle.zig:278-290`, `:297-313`).
- Restart paths: a pointer move (`poke`, through `App.routeGrabPointer`), or
  the watched window's `WM_MOUSELEAVE` (`App.zig:2884-2886` to `noteLeave`).
  A leave with the cursor where the last sample saw it re-arms once and does
  not restart the timer (`leaveSeen` `:192-209`), which is what keeps posted
  input from turning the quiet state into a 2 Hz cycle.
- New costs: every `WM_MOUSELEAVE` the thread dequeues runs
  `GetAncestor` + `GetWindow` + a walk of the window list (`routeGrabLeave`);
  a leave is rare. `watchLeave` sends one `WM_NCHITTEST` and is called only
  at the tick that would stop the timer. `SetPropW` on each start/stop.
- Remainder (see the verdict): viewers and unwatchable windows keep 20 Hz.
  The commit says the viewer case is deliberate (the page is another
  process).

### 3a599e2ce9 (T2993, PA-W09): real fix, complete, no regression found

- `usesLightTheme` returns a cached bool; `invalidate()` drops it with the
  accent. Each top-level window's `WM_SETTINGCHANGE` calls `invalidate()`
  before any read (`Window.zig:25424`, and again on the non-color branch
  `:25462`), and `Window.init` calls it (`:2384`). So the registry is read
  once per window per setting broadcast instead of three times per elevated
  chrome paint.
- `chromePaletteFor` is keyed on its inputs, so no second invalidation path
  exists to go stale.
- Risk checked: a flip made while a broadcast is missed (no window open) is
  covered by the `Window.init` invalidate.

### 5b90c1d9e7 (T3954): the default flip moves three opt-in costs onto every window

Not a PA fix. It turns `chrome_comp.default_on` to true. The task file
records frame-time and leak work (T2843, T3309) and no steady-state memory
figure. What it changes for this audit: PA-W25's reach (every window),
PA-W20's size (the host is rebuilt on every workspace switch), and a new
standing cost, PA-W29.

### T2843 series (16cb712bb7 ... 85ea0e180c, 0b513e7689): removes work; one thing to watch

- The glow layers now exist only while a fade runs (`glowAtRest`,
  `Window.zig:10780-10785`, 250 ms after a focus change), and are dropped by
  the next desk paint after that (`:16684-16691`).
- Not traced: whether a paint is guaranteed once the 250 ms are over. If
  none comes, the two glow layers stay allocated until the next desk paint;
  that is memory only, bounded, and not a finding.

### T3968 / T4083 / T4093 / T4097 (commit-at-frame and the edge-drag work): no shipped-path cost found

- Everything commit-at-frame adds runs behind
  `GHOZTTY_RESIZE_COMMIT_AT_FRAME` (`commitAtFrame`, read once). On the
  shipped path the additions are one `frame_hold` test per
  `WM_WINDOWPOSCHANGING`, `WM_WINDOWPOSCHANGED` and `WM_EXITSIZEMOVE`, a new
  `WM_WINDOWPOSCHANGED` arm that otherwise calls `DefWindowProcW`, and 64
  `FrameMove` slots in each `Window` (about 2 KB).
- T4093 (147ab7d87d) is a one-flag change (`RDW_NOCHILDREN`) inside
  `releaseFrameHold`; its 1.3 ms saving is the commit's own measurement and
  is on the knob path only.
- With the knob on, the pane swap holds armed by the pre-layout are released
  at `WM_WINDOWPOSCHANGED`, at the next `WM_WINDOWPOSCHANGING` and at
  `WM_EXITSIZEMOVE`. A `SetWindowPos` that is refused after
  `WM_WINDOWPOSCHANGING` would leave them held until one of the other two.
  Not a finding while the knob is off; worth a line on T3968 before it is
  turned on.
- T4097 (5fc3563261) adds viewer pages to the sidebar-drag model. Its cost
  is the model's, which is T2815's: see PA-W10.
- The drag composition thread (`CompDragThread.zig`) is started on the first
  move of a divider or sidebar drag and joined at button-up, capture loss or
  window teardown (`Window.zig:18793-18800`, `:2919-2922`, T2816). It does
  not run at rest.

### d7f9df951c (T2982), 69fb6b39cc (T4024), 834d4684a5 (T2934): no regression found

- T2982: one bool test per heartbeat tick; the 150 ms timer itself still
  ticks while the hero window is covered (it declines), which the visibility
  poll already made cheap.
- T4024: the shared compose allocates one small closure per band from the
  pool's allocator and blocks the UI thread only until the bands return.
- T2934: the timed wait is on the IPC connection's thread; the GUI thread
  gains one atomic store per request.

## New findings

| PA | P | Where | Cost | Fix |
|---|---|---|---|---|
| PA-W27 | P3 | `config_watch.zig:40-45`, `Set.arm`; `viewer_watcher.zig:83-155`, `:175-215`; `App.zig:12044-12073`, callers `:1229`, `:1713`, `:10802`; `SettingsSources.zig:125-137` | computed: one parked thread, one directory handle and two events per config file for the life of the process (two files in a release build, three in a debug build, up to eight with includes); all default files are in one folder, so each write in it wakes every one | one watcher per distinct directory, matching a list of names |
| PA-W28 | P3 | `PaneSidebar.zig:4866-4904` (`sheenText`), callers `:5334`, `:5663`, `:5929`, `:5956`; `pane_sidebar_sheen_comp.zig:111-133` | computed count, inferred time: every repaint of a row whose sheen is on the compositor paints the row body twice more into two new DIB sections, allocates a row-sized buffer and hashes it; the upload is skipped when unchanged | cache the two DIBs on the sidebar; skip the re-render when the row's inputs did not change |
| PA-W29 | P2 | `chrome_comp.zig:96`, `:115-120`, `deskUpload` `:1454-1482`; `Window.zig:2739`, `:8147-8151`, `:16733` (`deskOnVisual`), `:16992-16994` | computed: since T3954 every window with a desk on the visual holds a window-sized composition surface (8.3 MB at 1920x1080, 33 MB at 3840x2160) beside the CPU desk canvas it is uploaded from; the surface is re-created and re-uploaded whole at every new desk size | measure it; release the surface of a window the visibility poll reports hidden |

### PA-W27: the config watch holds a thread per config file, all on one folder (P3)

- **Where:** `App.rearmConfigWatch` (`App.zig:12044-12073`) arms
  `config_watch.Set` with every file a load reads. `Set.arm`
  (`config_watch.zig`, `max_watched` = 8 at `:45`) starts one
  `viewer_watcher.Watcher` per file. Each `Watcher.start`
  (`viewer_watcher.zig:83-155`) opens the file's directory, creates two
  events and takes a thread from the viewer worker pool, which then waits in
  `WaitForMultipleObjects` on a `ReadDirectoryChangesW` for the directory
  (`:175-215`).
- **Mechanism:** the list is `SettingsSources.defaultFilePaths`
  (`SettingsSources.zig:125-137`): `ghostty/config`, `ghostty/config.ghostty`
  and, in a development build, `ghostty/config-debug.ghostty`
  (`src/config/file_load.zig:12-66`), plus resolved includes. The first two
  or three are in the same directory, so two or three threads each hold their
  own handle to it and each wake for every change in it, then compare the
  changed name with their own (`mentions`) and post only on a match.
- **Cost:** computed: for the life of the process, 2 parked threads (3 in a
  debug build), 2-3 directory handles and 4-6 event handles, where one
  watcher on the folder would do. The threads come from a `reusable_thread`
  pool, so each carries the small commit hint, not 16 MB; each also has a
  16 KiB notification buffer on its stack. Every config reload
  (`App.zig:1713`, `:10802`), which includes every Settings write, stops
  (cancel + join) and restarts all of them on the GUI thread, and the
  notification that follows a Settings write costs one debounce timer and one
  re-read and hash of the config files to find nothing changed
  (`reloadConfigIfChangedOnDisk`, `App.zig:12081-12088`). Wakeups per unrelated
  write in the folder: one per watcher (what else is written there was not
  enumerated).
- **Introduced by:** 7909c1bfd2 (T4071). A feature, not a regression from a
  fix.
- **Fix:** group the paths by directory and run one watcher per directory
  with a name list; keep a watcher whose directory and names did not change
  across a reload instead of stopping and restarting it.
- **Risk:** low.
- **Confidence:** high on the object counts; medium on how often the folder
  is written.
- **Cross-area:** `viewer_watcher.zig` is the viewer's; the per-file shape is
  right there (one document per pane) and wrong only for this caller.

### PA-W28: a busy sidebar row's repaint draws the row three times (P3)

- **Where:** `PaneSidebar.sheenText` (`PaneSidebar.zig:4866-4904`), called
  after each of the four row painters (`:5334` rows, `:5663` heads, `:5929`
  tiles, `:5956` window tiles) when the paint put that row's sheen on the
  compositor (`paint_placed`, set in `sheenFor` `:4937-4939`).
- **Mechanism:** it creates two row-sized DIB sections (`Dib32.create`
  `:4873-4876`), fills one black and one white, runs the row's painter into
  each (`:4889-4896`, with a `GdiFlush` each), allocates a row-sized `u32`
  buffer (`:4897`), recovers the ink from the pair
  (`sheen_layers.recoverInk`, `pane_sidebar_sheen_layers.zig:318`), and hands
  it to `SheenComp.setText`, which hashes every pixel and uploads only when
  the hash moved (`pane_sidebar_sheen_comp.zig:115-118`). The DIBs and the
  buffer are freed on return. Its own comment: "Re-rendered on every repaint
  of the row".
- **Cost:** computed count: per repaint of one busy row, 2 `CreateDIBSection`
  + 2 `DeleteObject`, 2 extra runs of the row painter (text measurement and
  drawing, icon, badges), 1 heap allocation and free, 1 hash over the row. A
  row is about 240x40 dip, so the buffers are tens of KB each; time is
  inferred to be a fraction of a millisecond per row. Trigger: any
  invalidation of a busy row while its sheen is on the compositor, which is
  hover, selection, and every title or activity change of that pane; an
  agent pane with a spinner title changes about 10 times a second (the rate
  PA-W18's audit-3 text quotes), and it is busy for exactly that time.
  Multiply by the number of busy rows repainted.
- **Introduced by:** 8481cd136b (T2844). A visual fix (the glint no longer
  dims the label), not a perf fix.
- **Fix:** keep the black/white pair and the ink buffer on the sidebar, sized
  to the largest row; and key the re-render on what the row draws (text,
  hover, selection, theme, scale) so a repaint that changes none of them
  skips both extra passes, not only the upload.
- **Risk:** low.
- **Confidence:** high on the mechanism; medium on the rate (it depends on
  how often a busy row's rect is in the paint's clip, which was not traced
  past `sheenFor`).
- **Cross-area:** none.

### PA-W29: the compositor chrome, now the default, gives every window a second window-sized copy of its desk (P2)

- **Where:** `chrome_comp.default_on = true` (`chrome_comp.zig:96`, T3954);
  the host is created in `Window` at `:2739` and `:8147-8151`. When the desk
  is on the host's visual (`deskOnVisual`, `Window.zig:16733`), the desk's
  paint uploads through `deskSinkUpload` (`:16992-16994`) to
  `Host.deskUpload` (`chrome_comp.zig:1454-1482`).
- **Mechanism:** `deskUpload` keeps one `w` x `h` BGRA composition surface
  per host and re-creates it whenever `w` or `h` differs from the last
  upload (`:1464-1477`), then draws all of it (`whole = true`). `PaneDesk`
  keeps its own CPU canvas of the same picture, which is what it uploads
  from and what its changed-only memo compares against. Before the flip the
  default path blitted that canvas to the window and held no second copy of
  its own.
- **Cost:** computed: 4 bytes per desk pixel per window as a composition
  surface: 8.3 MB at 1920x1080, 33 MB at 3840x2160, held for the life of the
  window whether or not anybody can see it (nothing releases it when the
  visibility poll reports the window hidden; searched `applyOcclusion` and
  `applyView`, `Window.zig:5305-5345`, for a host call and found none). Fifty
  1080p windows (T3761's scene) is about 415 MB. This is composition-surface
  memory, which is counted against the GPU/DWM side rather than the
  process's private bytes, so `perf-baseline.ps1`'s private-bytes columns
  will not show it. Also computed: outside the paths that hold the desk
  canvas at one size, each new desk size is a surface create plus a
  whole-desk upload; `deskUpload` has a trace for exactly that
  (`desk upload trace create_us=...`, `:1459-1463`), and no figure from it is
  recorded on T3954. PA-W25's lights layer and the overlay surface
  (`chrome_comp.zig:1657-1683`, when headers or a hero split draw over the
  desk) add up to two more window-sized surfaces on the same terms.
- **Introduced by:** 5b90c1d9e7 (T3954), a default flip. The mechanism
  predates audit-5 as an opt-in; audit-5 costed only the lights layer of it
  (PA-W25).
- **Fix:** first measure: dedicated and shared GPU memory per window with
  the host on and off, at 1080p and 4K, and the create/upload time per
  resize step from the existing trace. Then, if it is as computed: release
  the desk, overlay and lights surfaces of a window that is minimized or
  fully covered (the visibility poll already says so, and the next paint
  after a reveal re-uploads), and consider dropping the CPU canvas of a
  hidden window too.
- **Risk:** low for the measurement; medium for the release (the reveal
  must not show a frame without its desk).
- **Confidence:** high on the surface and its size; medium on where the
  memory is charged and on the per-resize cost, which is why this asks for
  a measurement before a change.
- **Cross-area:** area R/M's GPU-memory accounting; the shared D3D11 device
  is theirs (T2968, T3074).

No other new finding survived. Candidates read and dropped as too small, not
on a shipping path, or transient UI: `routeGrabLeave` per `WM_MOUSELEAVE`;
`armVisibilityPoll` per `WM_SIZE`; the commit-at-frame hold (knob off);
`CompDragThread` (drag only); `chrome_comp.enabled()` and
`viewer_comp.enabled()` reading the environment through `page_allocator`
(window and pane creation only); the env knobs added since audit-5
(`GHOZTTY_COMP_GLOW_REST`, `GHOZTTY_FACE_PREFLIGHT`,
`GHOZTTY_RESIZE_BURST_CHROME_HOLD`, `GHOZTTY_DESK_WHOLE_SERIAL`, all read
once; `GHOZTTY_DEBUG_SIDEBAR_LEAVE_DELAY_MS` and the screen-reader test hook,
debug builds only; `GHOZTTY_PRESENT_LAG_MS`, once per pane init);
`activation_trace.logSteal` (one unexplained activation); the paint probe's
counters; the machine chooser's 1 s load timer, its per-row log line and its
dial threads (dialog open only; the threads are counted under PA-W01); the
session count probe (Settings open only, at most one question per 2 s); the
sidebar column glide's `columnPics` / `widenNarrowFrame` allocations (once
per glide start); the IPC stall report.

## Checked and found clean

- The message loop additions (`App.zig:2880-2886`): one message-id compare
  per message.
- `pollVisibility` at HEAD: no allocation, no registry or environment read
  per tick beyond what audit-5 recorded (`occlusion.paceDisabled` is cached).
- `chromePalette` and every caller of it (`Window.zig:8386`, `:8412`,
  `:16374`, `:17428`, `:21325`, `:21447`, `:21951`): no registry read left on
  a paint path.
- `releaseWindowBound` joins the drag composition thread before the host it
  borrows a device from goes (`Window.zig:2919-2922`, T2816): no thread leak
  on a window closed mid-drag.
- `Host.init` takes the process's one D3D11 device (`chrome_comp.zig:1179-1190`):
  the default flip did not add a device, or its driver threads, per window.
- `sheet_workers` remains the area's only `Thread.Pool`, with the small
  stack.
- No new `FrameClock.arm` or process-life `SetTimer` in the non-viewer diff:
  the added timers are the visibility poll's re-arm, the config reload
  debounce (300 ms, one-shot use), the chooser's load tick, a Settings help
  tip and a debug-only sidebar leave delay.
- `hero_snap_schedule.zig`'s one commit since audit-5 (T2930) does not change
  the cadence.

## Not covered

- No build, test or measurement. PA-W29's memory and per-resize figures,
  PA-W20's switch cost with the host on, and PA-W10's grid cost per sidebar
  drag move each need a number.
- The viewer panes and their composition hosting (`ViewerPane.zig`,
  `viewer_comp.zig`, `viewer_band_comp.zig`, `viewer_cards_comp.zig`,
  `viewer_uia_host.zig`, `webview2_iface.zig`; T4077-T4099, T2922) beyond
  the `Window.zig` hunks that place them.
- The renderer side: `WindowPresenter.zig` (T3970), `gl_pixel_format.zig`
  (T2981), the glass backdrop slices (T2955), the async thumbnail readback
  (T2930), the GPU-reset wait (T4040): area R.
- `shadow_layer.zig` (+679) and `blade_layer.zig`: the glass body layers
  (T2833), the stretchable card outline (T2832) and the blade shadows on the
  compositor (T2840) were read at their comments only. Per-card composition
  surfaces and their lifetime after a glide lands were not costed.
- `PaneDesk.zig` (+1267) was read at `sendLights`, `setLightsApart`, the
  shared whole compose and the fade fields; the rest (changed-only blits,
  header resend, full-card notes) was not read line by line.
- `SettingsWindow.zig` (+1025) was read at the shell lists and the session
  count call; the keyboard-focus model (`settings_kbfocus*.zig`, T2678) and
  the per-shell folder table were skimmed for timers and allocations only.
- `PaneSidebar.zig` was read at the sheen text layer, the column pictures
  and the material cache; the tray slide on the compositor (T2849) and the
  own-clock glide (T2856) were not traced frame by frame.
- `crash_auto_send.zig`, `crash_reopen.zig`, `update_check.zig`,
  `restore_pane_verdict.zig`, `sbs_layout.zig` / `sbs_launcher_main.zig`:
  once per launch, crash or update; not read line by line.
- Whether a desk paint always follows the end of a glow fade (see the T2843
  review).

## Summary

- **Fixed (all rounds):** 7 (PA-W02, PA-W04, PA-W05, PA-W06, PA-W07, PA-W09,
  PA-W17); new this round: PA-W07 (f96c6723d6, T2991), PA-W09 (3a599e2ce9,
  T2993)
- **Fixed (incomplete):** 3 (PA-W01: remainder T3075, three more sites;
  PA-W03: remainder T3117 and PA-W18/T3143; PA-W08: fixed by 98c45a3027 for
  terminals, 20 Hz remains over a viewer and where no leave watch can be
  armed)
- **Still open:** 13 (PA-W11 to PA-W16, PA-W18, PA-W19, PA-W21 to PA-W24,
  PA-W26)
- **Changed:** 3, all larger (PA-W10: a sidebar-edge drag move builds the
  grid two or three times; PA-W20: a workspace switch now rebuilds the chrome
  compositor host by default; PA-W25: the lights layer is on the default
  path)
- **Wrong:** 0
- **New:** 3 (PA-W27 P3, PA-W28 P3, PA-W29 P2)

Open P0/P1 in area W: none.

Open P2: PA-W10 to PA-W16 (T2994-T3000), PA-W18 (T3143), PA-W19 (T3144),
PA-W20 (T3304), PA-W21 (T3305), PA-W25 (T3867, raise from P3), PA-W29 (no
task yet), and the follow-ups earlier fixes filed (T3075, T3116, T3117,
T3118, T3119, T3120, T3122). Open P3: PA-W22 (T3306), PA-W23 (T3307), PA-W24
(T3866), PA-W26 (T3868), PA-W27 and PA-W28 (no task yet).

No fix commit since audit-5 introduced a regression that was found. The
three PA fixes are real. Three non-fix commits introduced or enlarged costs:
the compositor chrome's default flip (PA-W29, and the reach of PA-W20 and
PA-W25), the config watch (PA-W27) and the sheen text layer (PA-W28); the
sidebar-drag model added a hot caller to PA-W10.

Still unproven by measurement, per their own task files: the CPU drop of
PA-W02 (T3116) and of PA-W04 (T3118). Newly in need of a measurement:
PA-W29.
