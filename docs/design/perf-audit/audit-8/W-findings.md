# Audit-8, area W: the win32 frontend (T4194)

- **Date:** 2026-12-08
- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, message loop, timers, polls)
- **Audit:** audit-8, a re-audit of `../audit-7/W-findings.md`
  (PA-W01..PA-W31), with `../audit-1..6/W-findings.md` for each id's original
  description
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)
- **Scope:** `src/apprt/win32/` without the renderer presenters (area R) and
  the viewer panes (area V)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured this turn. Every verdict is from reading the code
at HEAD and the diffs since audit-7; every cost is either quoted from a commit
message, a task file or an earlier audit (and said to be) or computed/inferred
from the code.

## Method

1. Read audit-7's file whole; took its 31 ids as the list to reconcile.
2. Task states from the task files' front matter. **No PA-W task closed since
   audit-7.** Every open one is still `todo` with `commits: []`: T3075, T3116,
   T3117, T3118, T3119, T3120, T3122, T3143, T3144, T3304, T3305, T3306,
   T3307, T3866, T3867, T3868, T4125, T4130, T4131, T4181, and the four
   audit-7 filed: T4187 (PA-W30), T4188 (PA-W31), T4192 (PA-W10's rest),
   T4193 (PA-W14's rest).
3. `git diff --stat 12df5318b0 5ff1a09fa7 -- src/apprt/win32` (12 files,
   +539 / -76) and `git log 12df5318b0..5ff1a09fa7` (25 commits, 4 of them
   touching the area).
4. Read the whole diff of every area file that changed outside area V:
   `App.zig`, `Window.zig`, `BannerDialog.zig`, `RenameDialog.zig`,
   `MachineChooser.zig`, `CloseUndo.zig`, `ipc_session_await.zig`, and (for
   threads, timers and GUI-thread wakeups only; they are area I's)
   `LocalAgent.zig`, `IpcServer.zig` and the new `src/termio/bringup_signal.zig`.
5. Re-located every finding's cited lines at HEAD. Ten of the twelve changed
   files are not cited by any finding; `Window.zig` and `App.zig` are, and
   each cited site there was printed at its new line and matched to its
   function. Every other cited file is byte-identical to audit-7's (not in
   the diff stat), and its cited lines were printed again and matched.
6. For new findings: searched the area diff for every added `SetTimer`,
   `Thread.spawn`, `Thread.sleep`, GDI create, `page_allocator` use and
   posted message, and read each.

## What moved since audit-7

| Commit | Task | PA | What it did in this area |
|---|---|---|---|
| ec009ebdba | T3012 | area M | one `Window.dismissDialogs` (`Window.zig:2928`) replaces four copies and is now also called from `close`, `closeNow` and `onDestroy`; the dialogs gain a `dismiss` that skips the refocus. A leak fix (dialog heap state, fonts, the chooser's pool lease on `+close --force`); three null tests per close, no new cost |
| ea2d5023b6 | T3024 | area I | the IPC listener holding a `+new-window` / `+split` reply sleeps on a futex generation (`bringup_signal`) instead of posting to the GUI thread every 15 ms (quoted from the new file: about 67 GUI wakeups a second, up to 200 per verb, gone) |
| 3e883d1651 | T3027 | area I | `ghoztty-agent --version` runs on a worker started in `App.init` (`App.zig:1357`), not on the GUI thread; the spawn poll went 100 ms -> 10 ms. One new default-stack spawn (`LocalAgent.zig:625`), counted under PA-W01 |
| 4d3c4b7b85 | T3047 | area V | viewer only |

Line shifts: `Window.zig` +0 below line 2863, +16 from 2928 to 8114, +14 to
25329, then +18 / +22 / +28; `App.zig` +6 after 971, +9 after 1352, +10 after
3102, +21 after 7060, +31 after 16094. Every other file a finding cites is
unchanged, so its line numbers stand.

## Verdicts

Confidence is **high** unless a row says otherwise. Costs are as the earlier
audits recorded them where the mechanism did not change (it changed nowhere
this round).

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | **fixed (incomplete)**, remainder one site larger | `src/os/thread_stack.zig:26-30`; still default: 41 `Thread.spawn(.{}` sites in 28 files (40 in 28 at audit-7), e.g. `App.zig:12241`, `:13124`, `:13345`, `:13925`, `:14759`, `msi_migrate.zig:567`, `crash_auto_send.zig:288` | New: `LocalAgent.zig:625` (`probeWorker`, 3e883d1651, T3027), once per launch with session persistence, alive for one `ghoztty-agent --version` run; a 16 MB commit for that time (computed from PA-W01's mechanism). `IpcServer.zig:272`, `:481` still pass `thread_stack.config` | T2985 stays closed. Remainder T3075 (todo, P2): add the one site |
| PA-W02 | **fixed** (2fe99e84f, T2986), unchanged | `Window.zig:23480` (`dropDeskCanvas`), `:23493` (`noteSizeStep`), `:23513` (`settleSizeBurst`) | same shape | T2986 closed. T3116 (todo) owns the measurement |
| PA-W03 | **fixed (incomplete)**, unchanged | gate `Window.zig:21784-21787`, `chromeBandReach` `:21829`; still over-wide: `invalidateTabBar` `:21034-21041`, `invalidateCaption` `:21057-21062` | remainder unchanged: PA-W18; `measureTitleText` `:21355` every strip paint (T3117); the per-tab region `:22311` (PA-W14's rest) | T2987 closed; T3117, T3143 (todo) |
| PA-W04 | **fixed** (f51045ceb, T2988), unchanged | `Window.zig:20880` (`onPaneTitleChanged`), `:16188` (`invalidateTuckedStripName`) | unchanged | T2988 closed. T3118 (todo) |
| PA-W05 | **fixed** (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` (no diff since audit-7) | tooling; not re-read line by line | T2989 closed. T3119, T3120 (todo) |
| PA-W06 | **fixed** (c23205794, T2990), unchanged | `activity_sample.zig:157`, `:167`; `ActivityMonitor.zig:548` | files unchanged | T2990 closed. T3122 (todo) |
| PA-W07 | **fixed** (f96c6723d6, T2991), unchanged | `App.zig:1643` (`pollVisibility`), `:1673` (`visibilityPollParks`), `:1681`, `:1694` | unchanged; PA-W31 still spends part of it | T2991 closed |
| PA-W08 | **fixed (incomplete)** (98c45a3027, T2992), unchanged | `pane_grab_handle.zig:231-234` (`if (p.over_viewer) return true` `:234`); `PaneGrabHandle.zig:170`, `:297`; `App.zig:2988` (`routeGrabLeave`) | the 50 ms timer still never stops over a viewer pane | T2992 closed. Remainder still has no task; small |
| PA-W09 | **fixed** (3a599e2ce9, T2993), unchanged | `system_colors.zig:84`, `:160`, `:169`; `Window.zig:1872`, `:1897` | unchanged | T2993 closed |
| PA-W10 | **fixed (incomplete)** (fe2c0e6131, T2994), unchanged | memo `Window.zig:973`, `stackGrid` `:13100-13105`, scope `:13113-13119`, opened `:15139-15140` (`paintMovedBands`) and `:21772-21773` (`paintChromeRaw`), bypass `:9818`. Not covered: `stackGridShifted` `:13145-13151` (calls `stackGridOfTabIn` `:13153` directly), `noteStackRows` arena `:13192-13197`, `sidebarDragModel` `:19179-19192`, `preplaceDragVisuals` `:18989` | the sidebar-edge drag probes and the 24 `stackGrid()` call sites outside a paint still build per call | T2994 closed. Remainder T4192 (todo, P3); line refs `+14` |
| PA-W11 | **fixed** (c0141b7d82, T2995), unchanged | `PaneSidebar.zig:6083`, `:6096-6098`, `:6108-6110`; `CardCache` `:792`; `pane_sidebar_card_surface.zig:24` | file unchanged | T2995 closed |
| PA-W12 | **fixed** (ce6ebe5701, T2996), unchanged | `Window.zig:15700` (`paintStripBandsAndNames`, brushes `:15713-15714`, fonts `:15716-15717`), `stripLabelFont` `:16161`, `refreshStripLabelFonts` `:16148-16157`, `stripFont` `:15897`; `:11533`, `:11861`, `:12048`; fields `:1287-1288`, released `:2980-2981` | no strip paint path creates a font or brush | T2996 closed |
| PA-W13 | **fixed** (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356`, `tick` `:591-598`, `ensureDib` `:743`; `ReadonlyBadge.zig:236`, `:379` | files unchanged | T2997 closed |
| PA-W14 | **fixed (incomplete)** (f2f1070beb, T2998), unchanged | converted: `Window.zig:21974-21978`, `:22025`; `PaneSidebar.zig:2557`, `:2564`, `:2577`; cache `brush_cache.zig:114-131`. Still per call: region per tab per strip paint `Window.zig:22311`, tab color stripe brush `:22332`, remote pill's two regions and two brushes `:21594-21626`, caption button slab brush `:21718`, divider gutter brushes `:15209`, `:15213`, and `:15267`, `:15407`, `:15584`, `:17014`, `:17591`, `:17621`; `PaneSidebar.zig:2575`; `BannerOverlay.zig:1439-1444`, `:2730`, `:2766`, `:3007` | each site re-read: still `CreateSolidBrush` / `CreateRoundRectRgn` inline | T2998 closed. Remainder T4193 (todo, P3); line refs `+14` |
| PA-W15 | **fixed** (b8d2947706, T2999), unchanged | `Surface.zig:978`, events `:1043`, `:1046`, `errdefer` `:1050`; `Window.zig:4485-4488` | unchanged | T2999 closed |
| PA-W16 | **fixed** (b96d0604d1, T3000), unchanged | `Surface.zig:1772-1790` (`.carries_format` `:1786`); `pane_pool.zig:75-80` | unchanged | T3000 closed |
| PA-W17 | **fixed** (99efd0c58, T3095), unchanged | `sheet_workers.zig:36` | still the area's only `Thread.Pool` | T3095 closed |
| PA-W18 | still open | `Window.zig:21034-21041`, `:21057-21062` (both `right = 10000`); gate `:21784-21787`; `mergedChrome` `:3098` | `invalidateTabBar()` has 23 references in `Window.zig`, as before | T3143 (todo, P2); update line refs |
| PA-W19 | still open | `Surface.zig:3249`, `:3282-3286`, `:3056-3060`; driver `Window.zig:9098-9112` (`heroSnapTick`), `HERO_SNAP_INTERVAL_MS` = 150 `:357` | unchanged | T3144 (todo, P2); update line refs |
| PA-W20 | still open | `Window.zig:8114` (`surrenderWindow`), `:2955` (`releaseWindowBound`), `:8175` (`adoptWindow`, host created `:8191-8195`); `WindowBound` `:8047`; `window_timer_ids` `:8035`; `App.zig:8613` (`showWorkspace`); `chrome_comp.zig:96` | same list destroyed and rebuilt per workspace switch. `surrenderWindow` now calls `dismissDialogs` (`:8118`) in place of three inline cancels: same work | T3304 (todo, P2); update line refs |
| PA-W21 | still open (as audit-7 left it: smaller) | `Surface.zig:1772-1790`, `takeParkedWindow` `:1799`; `pane_pool.zig:34`, `drain` `:161` | `drain` still has no caller outside its own test (`pane_pool.zig:236`; the other `.drain()` calls are `rim_cache`'s) | T3305 (todo, P3 since audit-7) |
| PA-W22 | still open | `HeroCarousel.zig:140`, `:326`; `hero_tile_card.zig:132`; trigger `Window.zig:9183` (`heroOnSnapReady`) | files unchanged | T3306 (todo, P3) |
| PA-W23 | still open (as audit-7 left it: smaller) | `Window.zig:11092` (`deskFadeTick`); `PaneSidebar.zig:1148-1152`; `desk_fade.zig:17` | a full desk render per fade frame; the sidebar half stays fixed by T2995 | T3307 (todo, P3) |
| PA-W24 | still open | `SettingsWindow.zig:2251`, `:2269`; `settings_controls.zig:357`; callers `Surface.zig:4697`, `new_tab_shell.zig:40`, `pane_restart.zig:78`, `ipc_settings.zig:478`, `SettingsWindow.zig:1441`, `:1459`, `:2430` | unchanged | T3866 (todo, P3) |
| PA-W25 | still open | `PaneDesk.zig:3352`, `:3367`; `chrome_comp.zig:2149`; `Window.zig:17090-17100` (`syncLightsApart`) | unchanged | T3867 (todo, P2); update line refs |
| PA-W26 | still open | `pane_sidebar.zig:580`; `PaneSidebar.zig:704` | unchanged | T3868 (todo, P3) |
| PA-W27 | still open | `config_watch.zig:44`, `:125`; `viewer_watcher.zig:83`, `:171`; `App.zig:12119` (`rearmConfigWatch`), callers `:1248`, `:1740`, `:10874`, `reloadConfigIfChangedOnDisk` `:12156`; `SettingsSources.zig:125` | unchanged | T4130 (todo, P3); update line refs |
| PA-W28 | still open | `PaneSidebar.zig:4885-4922` (`Dib32.create` `:4893`, `:4895`, alloc `:4916`), callers `:5353`, `:5682`, `:5948`, `:5975`; `pane_sidebar_sheen_comp.zig:111` | unchanged | T4131 (todo, P3) |
| PA-W29 | still open | `chrome_comp.zig:96`, `deskUpload` `:1726`, re-create `:1736`, census `:1509`; `Window.zig:16816` (`deskOnVisual`), `:17075` (`deskSinkUpload`), `applyView` `:5351`, `applyOcclusion` `:5377` | still no release while the window is hidden | T4125 (todo, P2), T4181 (todo, P3); update line refs |
| PA-W30 | still open | `chrome_comp.zig:1156` (`IdleTrim`), `tick` `:1182`, `commit` `:1780-1788`, `armIdleTrim` `:1799-1803`, `idleTrimTick` `:1808`, `trimDevice` `:1830-1834`; `Window.zig:18895-18901`, dispatched `:25893` | `chrome_comp.zig` unchanged; still 3 timer wakes, 3 bare commits, 2 `Trim` calls per quiet spell | T4187 (todo, P3); update the two `Window.zig` refs |
| PA-W31 | still open | `hang_watchdog.zig:37-38`, `:79`, `run` `:95-120`; `App.zig:2662-2663` | file unchanged; still one `Sleep(1000)` + `SendMessageTimeoutW(WM_NULL)` per second in every state | T4188 (todo, P3); update the `App.zig` ref |

No item is **wrong**. No item was fixed since audit-7, and none changed in
mechanism or size beyond PA-W01's one added spawn site. PA-W21 and PA-W23,
which audit-7 marked changed (smaller), are as audit-7 left them.

## Fix-commit review

No PA-W fix landed. The three commits that touched the area outside the
viewer were read for cost:

### ec009ebdba (T3012): no cost, one leak closed

- `dismissDialogs` (`Window.zig:2928-2932`) is three optional tests. It now
  runs in `deinit`, `close` (`:25335`), `closeNow` (`:25374`), `onDestroy`
  (`:25456`), `surrenderWindow` (`:8118`) and CloseUndo's two parks; each
  dismissal nulls its field, so a second call does nothing.
- `dismiss` differs from `cancel` only in skipping `SetForegroundWindow` and
  the deferred focus, so a closing window does one fewer foreground change.

### ea2d5023b6 (T3024): a GUI-thread wakeup source removed

- `awaitSessions` (`IpcServer.zig:434-463`) reads the generation, asks the
  GUI thread once, and on "not ready" sleeps in `bringup_signal.waitPast`
  for the rest of the 3 s budget. `Remote.threadEnter` bumps the generation
  after storing `bringup_settled`, so the order (flag, then wake) cannot lose
  a settle.
- Cost left: one GUI round trip per unrelated remote pane that settles while
  a verb waits (a session restore of N panes during a `+new-window` costs up
  to N extra checks, bounded by `capacity` and the budget), and one
  `log.info` line per wait. Both smaller than what was removed.
- `IpcServer.deinit` bumps the signal so a parked listener sees the shutdown.

### 3e883d1651 (T3027): the version probe is off the GUI thread

- `startBundledVersionProbe` spawns `probeWorker` once per launch
  (`LocalAgent.zig:625`, default stack: PA-W01). The thread is joined in
  `LocalAgent.deinit`; until then its handle stays open (one handle).
- `refreshLocalAgentIfStale` (`App.zig:7026`) parks on `.pending` and is
  re-run by `WM_APP_AGENT_VERSION_PROBED` (`App.zig:16097-16105`): one posted
  message per launch.
- `poll_interval_ms` 100 -> 10 (`LocalAgent.zig:93`): `findOrSpawn`'s wait
  for a freshly spawned agent (`:1430-1448`) now runs up to 200 polls in its
  2 s deadline (`spawn_deadline_ms` `:65`) where it ran 20, each a
  `gui_pump.pump()` and a `dialExisting` (an info-file read, and a pipe dial
  when the file names one). On a healthy cold start the loop ends at the
  first poll that dials, sooner than before. The worst case is the one its
  own comment names: an agent suspended across a relaunch, where every poll
  fails for the whole 2 s. Bounded, once per spawn, area I's file: noted
  here, not filed.

## New findings

None.

Candidates read and dropped: `probeWorker`'s default stack (one site, short
life; folded into PA-W01); the 10 ms spawn poll (above; bounded by 2 s, cold
start or a failed spawn only, area I); the listener's re-check per unrelated
settle and its `log.info` per wait (smaller than the 15 ms poll it replaced);
`bringup_signal.bump`'s futex wake per remote pane bring-up (one call per
pane); `dismissDialogs` on every close path (three null tests);
`bundled_version_buf` (128 bytes per app); `probeBundledVersion`'s
`page_allocator` arena (once per launch, freed on return).

No `SetTimer`, `FrameClock.arm`, GDI create, DIB section or `CreateEventW`
was added in the area's non-viewer diff.

## Checked and found clean

- `dismissDialogs` is idempotent and never refocuses a window that is going
  away; `onDestroy` calling it after `closeNow` did is a no-op.
- The probe worker cannot post to a destroyed window: `App.terminate` clears
  `version_probe_notify` (`App.zig:3105`) before the message window goes, and
  `deinit` joins the thread before `bundled_version_buf` dies.
- A deferred upgrade check stores only a string literal's slice and is
  cleared before it re-runs, so it cannot loop.
- `waitPast` absorbs spurious futex wakeups and re-reads the generation
  before each sleep; a settle between the GUI check and the sleep ends the
  sleep at once.
- `hang_watchdog.zig`, `chrome_comp.zig`, `PaneSidebar.zig`, `Surface.zig`,
  `brush_cache.zig`, `pane_pool.zig` and every other file an open finding
  cites outside `Window.zig` / `App.zig` are byte-identical to audit-7's.

## Not covered

- No build, test or measurement. PA-W30's hitch and PA-W20's switch cost
  still need a number.
- The viewer diff (`ViewerPane.zig` +159, `viewer_bridge.zig`,
  `viewer_content.zig`, T3047): area V.
- `LocalAgent.zig`, `IpcServer.zig`, `ipc_session_await.zig`,
  `src/termio/bringup_signal.zig` beyond threads, sleeps and GUI-thread
  wakeups: area I.
- `src/remote/` (T3023, T3026, T3028-T3031): area I.
- `scripts/perf-baseline.ps1` (PA-W05): unchanged, not re-read.

## Summary

- **Fixed (all rounds):** 12 (PA-W02, PA-W04, PA-W05, PA-W06, PA-W07,
  PA-W09, PA-W11, PA-W12, PA-W13, PA-W15, PA-W16, PA-W17); new this round:
  none
- **Fixed (incomplete):** 5 (PA-W01: remainder T3075, now 41 sites; PA-W03:
  T3117 and PA-W18/T3143; PA-W08: 20 Hz remains over a viewer, no task;
  PA-W10: T4192; PA-W14: T4193)
- **Still open:** 14 (PA-W18 to PA-W31)
- **Changed:** 0 (PA-W21 and PA-W23 stay at the smaller size audit-7
  recorded; PA-W01's remainder grew by one site)
- **Wrong:** 0
- **New:** 0

Open P0/P1 in area W: none.

Open P2: PA-W18 (T3143), PA-W19 (T3144), PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), and the follow-ups T3075, T3116, T3117, T3118, T3119, T3120,
T3122. Open P3: PA-W21 (T3305), PA-W22 (T3306), PA-W23 (T3307), PA-W24
(T3866), PA-W26 (T3868), PA-W27 (T4130), PA-W28 (T4131), PA-W30 (T4187),
PA-W31 (T4188), PA-W10's rest (T4192), PA-W14's rest (T4193), T4181.
PA-W08's remainder is the one item still without a task.

Nothing in the area regressed since audit-7. The week's ten closed PA tasks
were area I, M and V items; two of them (T3024, T3027) took work off the GUI
thread in this area's files, and one (T3027) added a default-stack spawn that
belongs on T3075's list. The only edit this audit asks of the tracker is line
numbers: every `Window.zig` reference in an open PA-W task moved by 14 to 28
lines and every `App.zig` reference by 6 to 31.
