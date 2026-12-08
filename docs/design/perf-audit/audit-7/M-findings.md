# Audit-7, area M: memory and leaks (T4138)

- **Area:** M, memory and leaks (whole app, Windows build)
- **Date:** 2026-12-07
- **Audit:** audit-7, a re-audit of `../audit-6/M-findings.md`
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)
- **Input:** `../audit-6/M-findings.md` (PA-M01..PA-M26), `../audit-6.md`
  (the PA-id to task map and the two baseline regressions, T4139 and T4140),
  and the task files of every PA-M id plus T4139, T4140, T4170, T4176,
  T4177, T4179, T4181 and T4185
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, no test run, no app launch: every cost below is computed or
  inferred from the code, or quoted from a fix commit or a task file. None
  was measured this turn.

**Method.** `git log 20800f5d47..12df5318b0` (128 commits) and
`git diff --stat` over `src/` and `scripts/perf-baseline.ps1` were read. The
diffs of every changed file that creates, holds or frees memory, a handle, a
GDI object, a thread, a timer or a COM object were read whole:
`chrome_comp.zig`, `Window.zig`, `Surface.zig`, `ViewerPane.zig`,
`viewer_band_comp.zig`, `viewer_cards_comp.zig`, `brush_cache.zig`,
`paint_memo.zig`, `pane_sidebar_card_surface.zig`, `PaneSidebar.zig`,
`KeyStateIndicator.zig`, `ReadonlyBadge.zig`, `BannerOverlay.zig`,
`pane_pool.zig`, `hang_watchdog.zig`, `crash_auto_send.zig`,
`IpcServer.zig`, `src/apprt/ipc/*`, `src/termio/*`,
`src/renderer/Thread.zig`, `src/os/reusable_thread.zig`,
`DirectoryProbe.zig`, `AgentIntegration.zig`, `worker_pool.zig`,
`src/remote/agent/holder_image.zig` and `pty_holder_child.zig`. Each PA-M id
was then checked at HEAD by reading its cited lines. Where a file is
byte-identical to audit-6's (not in the diff stat) the audit-6 read stands
and the row says "file unchanged". No fix is claimed from a commit message.

Confidence markers: **V** = read and traced at HEAD; **I** = inferred from
documented platform behavior or from a measurement quoted from a task file,
on top of code that was read.

## What moved since audit-6

128 commits, about 20 of them touching this area. Three PA-M tasks closed
(T3006, T3008, T3009), both baseline regressions were worked (T4139, T4140,
then T4170, T4176, T4177), and the side-by-side install became what Setup
lays down (T4157, T4162, T4165).

| File | Change | Commits (task) |
|---|---|---|
| `src/apprt/ipc/screen_tail.zig` (new), `core_terminal.zig`, `verbs.zig`, `read_tail.zig` | +173, +/-21, +/-13, +28 | 6f2b5b9d69 (T3006): `+read` formats a suffix of the screen. Closes PA-M06 |
| `src/os/reusable_thread.zig`, `DirectoryProbe.zig`, `AgentIntegration.zig`, `worker_pool.zig` | +60, +9, +11, +3 | 1ca3165c11 (T3008): `Handle.detach`, five spawns moved to the parked pool. Closes PA-M08 |
| `src/renderer/Thread.zig`, `src/termio/mailbox.zig`, `message.zig`, `Thread.zig` | +31, +47, +16, +3 | b7a35b8f71 (T3009): mailboxes drained at destroy, dropped sends freed. PA-M09, incomplete |
| `src/apprt/win32/chrome_comp.zig` | +573 | 04cb6f3a8b (T4170, `Census`), faf63a7b37 (T4176, `IdleTrim`), 75fab0af7e (T4177, `dirtyBounds`, `DrawLedger`); T4151/T4152 (viewer page visual, backdrop), T4094 (card clips), T4095 (contents slide in the pane layer) |
| `src/apprt/win32/Window.zig` | +318 | T4176 (idle-trim timer), T2994 (`grid_memo`), T2996 (strip fonts and brushes kept), T2998 (`brush_cache`), T4150/T4154 (grow latch); lines moved for PA-M01, M12, M22, M26 |
| `src/apprt/win32/Surface.zig` | +85 | b8d2947706 (T2999: a failed pane init closes its two events), b96d0604d1 (T3000: a pane window with no pixel format is not parked); lines moved for PA-M01, M26 |
| `src/apprt/win32/brush_cache.zig`, `paint_memo.zig`, `pane_sidebar_card_surface.zig` | +138, new, new | f2f1070beb (T2998), fe2c0e6131 (T2994), c0141b7d82 (T2995) |
| `KeyStateIndicator.zig`, `ReadonlyBadge.zig` | +/-141, +/-133 | 309269f75e (T2997): one kept DIB per pill and badge |
| `src/apprt/win32/ViewerPane.zig`, `viewer_comp.zig`, `viewer_cards_comp.zig`, `viewer_band_comp.zig`, `viewer_toc_place.zig` | +238, +221, +34, +15, +51 | T4078, T4084, T4094, T4095, T4149-T4154: the composition-hosted page, still behind `GHOZTTY_VIEWER_COMP=1` (`viewer_comp.zig:15`); lines moved for PA-M16, M20 |
| `src/apprt/win32/hang_watchdog.zig` (new), `src/crash/*` | +149, +~600 | a12a8268f0 (T4104): an in-process freeze watchdog thread |
| `src/apprt/win32/App.zig`, `update_sbs.zig`, `msi_migrate.zig`, `setup_sbs.zig`, `quit_deadline.zig` | +475, new | T4118-T4165 (side-by-side install and update), T4147 (quit deadline), T4144 |
| `src/remote/agent/holder_image.zig` (new), `pty_holder_child.zig` | +291, +/-42 | 3f1c8d0fae (T4120): a session holder runs from a frozen copy of the agent image |

Unchanged since audit-6 (so every cite into them stands as audit-6 read it):
`src/apprt/win32/PaneDesk.zig`, `shadow_layer.zig`, `strip_uia_provider.zig`,
`viewer_toc_comp.zig`, `config_watch.zig`, `chooser_load_conn.zig`,
`src/renderer/OpenGL.zig`, `generic.zig`, `cell.zig`, `gl_comp_present.zig`,
`opengl/*`, `upload_diff.zig`, `message.zig`, `src/terminal/*`, `src/font/*`,
`scripts/perf-baseline.ps1`.

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | **Fixed** (V), as audit-6 | `src/apprt/win32/Surface.zig:3259-3279` (`releaseSnapshot`); `src/apprt/win32/Window.zig:14468-14477` (`releaseIdleSnapshots`), called at `:14507` (glide end), `:9086` and `:9874` (hero exit) | lines moved only. The renderer's own capture objects are PA-M24, still open | - | T3001 stays done (40297c800) |
| PA-M02 | **Fixed**, as audit-6 | `src/apprt/win32/PaneDesk.zig:341-353`, `:3466-3526`, `:1305-1326` | file unchanged | - | T3002 stays done (5a7fa1191) |
| PA-M03 | **Fixed**, as audit-6 | `src/terminal/PageList.zig:40`, `:84-87`; `page_pool.zig:140-154` | files unchanged | - | T3003 stays done (0f71734a4) |
| PA-M04 | **Fixed** on Windows, as audit-6 | `src/terminal/PageList.zig:53`, `:3509-3520` | files unchanged | - | T3004 stays done (ede873611). Mac half T3013 still `todo` |
| PA-M05 | **Fixed**, as audit-6 | `scripts/perf-baseline.ps1:101-104`, `:784`, `:802` | file unchanged. Its "exact" region census is what T4140 used; see "T4139 and T4140" below | - | T3005 stays done (a7554f932) |
| PA-M06 | **Fixed** by 6f2b5b9d69, T3006 (V, high); complete | `src/apprt/ipc/screen_tail.zig:43-62` (`dump`), `:66-74` (`lineStartAbove`); `src/apprt/ipc/core_terminal.zig:36-55`; `src/apprt/ipc/verbs.zig:182` (the call passes `line_count`), `:190` | see Fix-commit review | was c: the whole scrollback as text per `+read` (~6 MB at 50k rows); now the last `lines + rows + 64` rows, widened x4 only when wraps leave it short | T3006 stays done |
| PA-M07 | **Fixed** by 073c924a7, T1590 (V), as audit-6 | `src/apprt/win32/App.zig:10498-10510` (the app-scoped gate) | lines moved only | - | T3007 stays done |
| PA-M08 | **Fixed** by 1ca3165c11, T3008 (V, high); complete for the sites it names | `src/apprt/win32/DirectoryProbe.zig:158-163`; `src/apprt/win32/AgentIntegration.zig:159-163`, `:175-179`, `:386-391`, `:515-520` (all `worker_pool.spawn` then `detach`); `src/os/reusable_thread.zig:164-177` (`Job.refs`), `:215-220` (`Handle.detach`), `:58` (`max_idle = 16`) | see Fix-commit review. The same class at other sites is T3075's, not this id's: `chooser_load_conn.zig:322`, `agent_session_count.zig:116`, `crash_auto_send.zig:288` (was `:208`) are still `.{}` spawns, and three arrived this round (`msi_migrate.zig:567`, every launch; `App.zig:13324`; `App.zig:13904`) | was q: ~64 KB of driver memory per thread start, on every chooser poll tick | T3008 stays done; add the three new sites to T3075 |
| PA-M09 | **Fixed-incomplete** by b7a35b8f71, T3009 (V, high) | `src/renderer/Thread.zig:292` and `:299-302` (`destroyMailbox`: pops and calls `msg.deinit()`); `src/renderer/message.zig:131-143` (`Message.deinit`: frees `change_config` and `pane_backdrop`, `else => {}`), `:63` and `:67` (`search_viewport_matches: SearchMatches`, `search_selected_match: ?SearchMatch`), `:90-93` and `:106-109` (each owns an `ArenaAllocator`); `src/renderer/Thread.zig:623-637` (the handler takes ownership of the arena); `src/termio/mailbox.zig:131-145`; `src/termio/message.zig:119-128`; `src/termio/Thread.zig:360` | the renderer and termio drains landed and the dropped-send paths free their payloads. Two holes remain: (1) the renderer drain frees nothing for a queued search result, whose arena then leaks with the queue - `message.zig` was not changed by the fix; (2) the search thread's own mailbox and `cf_release` keep the old shape, which the fix turn filed as T4185 | i: one search-result arena (the matches of one viewport) per pane closed with a search result still queued; rare | T3009 stays done; add the two search variants to T4185 (it names only `change_needle`) |
| PA-M10 | **Fixed** by 1915807420, as audit-6 | `src/renderer/cell.zig:91-191` | file unchanged | - | T3010 stays done |
| PA-M11 | **Fixed**, as audit-6 | `src/font/WindowsFontIndex.zig:118-141`, `:179`; `src/font/discovery.zig:917-934` | files unchanged | - | T3011 stays done (fb7b961ec) |
| PA-M12 | **Fixed-incomplete** by 4c41cac4b8, T2816 (V, high), as audit-6 | `src/apprt/win32/Window.zig:25310-25318` (`close`: ends the drag, stops the thread), `:2939-2946` (`releaseWindowBound` joins it), `:2865-2867` (`deinit` cancels the three dialogs), `:8102-8104` (`surrenderWindow` cancels them), `:25427-25520` (`onDestroy`: no dialog cancel) | nothing moved but lines. `close` -> `closeNow` -> `onDestroy` still never cancels `rename_dialog`, `banner_dialog` or `machine_chooser` | i: a dialog object and its back pointer per window closed with one open, rare | T3012 (`todo`): new lines |
| PA-M13 | **Still open** (V, high) | `src/renderer/Thread.zig:664-666` (`drawFrame` returns while hidden, before `armStorageTrim` at `:681`); `src/renderer/OpenGL.zig:1926-1939`; `src/renderer/gl_comp_present.zig:1077-1082`, `:819` (`buffer_count = 2`); `src/apprt/win32/Window.zig:8068-8076` (`parkPaneHidden`), `:8140` | only `Thread.zig` moved (+29 lines above it) | c: 2 x w x h x 4 per hidden pane: ~10 MB at 1400x900, ~66 MB full-window at 4K | T3096 (`todo`): new renderer lines |
| PA-M14 | **Still open** (V for the code, I for the mechanism) | `src/renderer/gl_comp_present.zig:1250-1276` (`releaseCom`), `:1077-1099` | file unchanged: still no `Flush` or `ClearState`. New context: since faf63a7b37 every window's chrome host calls `IDXGIDevice3::Trim` on this same shared device about 2 s and 3 s after its commits go quiet (`chrome_comp.zig:1830-1834`). Trim is not a flush of deferred destroys, so it does not settle this id either way; T4177's runs show what a pane cycle leaves (closed minus idle, 47-52 MB) is the same as baseline-5's 49.8 MB | i: not measured in the idle case | T3097 (`todo`): the measurement it asks for is still the first step; run it with and without `GHOZTTY_COMP_IDLE_TRIM=0` |
| PA-M15 | **Still open** (V), as audit-6 | `src/renderer/opengl/buffer.zig:11`, `:41`, `:85-90`, `:116`, `:146`; `src/renderer/upload_diff.zig:46-55` | files unchanged | as audit-3 | T3098 (`todo`) |
| PA-M16 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:5102-5116` (`releaseSnapshot`: `exact_want` cleared at `:5108`, the in-flight return at `:5110`); `:5017-5071` (`onCapturePreviewCompleted`: the fit check at `:5049` is skipped once `exact_want` is null, the DIB is committed at `:5065-5069`) | lines moved only | c: w x h x 4 per viewer this happens to: ~5 MB at 1400x900, ~33 MB at 4K, until the next glide end, hero exit or drag end on that tab | T3145 (`todo`): new lines |
| PA-M17 | **Still open**, at the size audit-6 left it (V) | `src/apprt/win32/PaneDesk.zig:3109`, `:2946-2972`, `:341-353` | file unchanged | i: one allocation and free of under 1.5 MB on some focus changes at 4K; none at ordinary sizes | T3150 (`todo`): fold into T4132 |
| PA-M18 | **Still open**, expected cost none (V for the code, I for the mechanism) | `src/apprt/win32/viewer_toc_comp.zig:170-185` (commit at `:176`, releases `:177-183`); `src/apprt/win32/viewer_toc_place.zig:592-597` (`releaseComp`), called at `:482`, `:517`, `:570`, `:581`, `:585` | `viewer_toc_comp.zig` unchanged. `releaseComp` now also takes down the pane-layer slide visual (`compSlideDrop`, T4095), opt-in | i: probably none | T3308 (`todo`), P3 |
| PA-M19 | **Fixed** by f936f22e0f, as audit-6 | `src/apprt/win32/chrome_comp.zig:3368-3405` (`Host.deinit`: the commit after the releases at `:3396`, the count logged at `:3398`) | lines moved only | - | T3309 stays done |
| PA-M20 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:821` (`glass_buf`), `:8134-8141` (`glassPixels`: grows to `n + n / 4`, never shrinks), `:8143-8146` (`releaseGlassBuf`), callers `:1069` (`deinit`), `:4734` (leaving glass), `:5106` (`releaseSnapshot`) | lines moved only | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310 (`todo`): new lines |
| PA-M21 | **Still open** (V) | `src/remote/agent/main.zig:172`, `:189` | the file gained one test import | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244 (`todo`) |
| PA-M22 | **Still open** (V for the code; I for reachability) | `src/apprt/win32/Window.zig:1273` (the field), `:25784-25786` (made on the first `WM_GETOBJECT`), `:26155-26158` (its only release, in the `WM_DESTROY` arm); `:8098-8155` (`surrenderWindow` clears `GWLP_USERDATA` and `hwnd`, leaves `strip_uia_root`); `:25338` (`closeNow`); `src/apprt/win32/strip_uia_provider.zig:336`, `:358` | `strip_uia_root` still appears at four lines and nowhere else | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869 (`todo`): new lines |
| PA-M23 | **Still open** (V) | `src/renderer/gl_comp_present.zig:430-438`, `:452` (`pool_max = 8`), `:471-502`, `:510-514` | file unchanged | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open | T3864 (`todo`) |
| PA-M24 | **Still open** (V, high) | `src/renderer/OpenGL.zig:119-129`, `:2149-2218`, `:2295-2304` (the only delete), `:602`; `src/apprt/win32/Surface.zig:3259-3279` | `OpenGL.zig` and `generic.zig` unchanged; the surface side moved only | c: 2 x w x h x 4 per terminal pane that has been in one glide: ~10 MB at 1400x900, ~66 MB at 4K | T4124 (`todo`): new Surface lines |
| PA-M25 | **Still open** (V, high); the cost estimate is raised on T4140's evidence (I) | `src/apprt/win32/PaneDesk.zig:526-531`, `:2768-2779`, `:2795-2812` (`growCanvas`), `:3018-3044`, `:1313-1315` (the only frees), `:334` (`light_alloc = std.heap.page_allocator`); `src/apprt/win32/Window.zig:10757` (the one caller of `glowLayer`), `:10813` (`glowAtRest`), `:10896` (`dropGlowLayers`) | file unchanged. See "T4139 and T4140": the two page-allocator regions T4140 found but could not name (6.16 MB and 4.11 MB, chrome-only, one-time) fit these buffers | was c: ~5 MB at 1400x900; i: about 10 MB per window once a lit card has been the whole desk (one keep at desk size plus the spare holding the canvas before it) | T4132 (`todo`): raise to P2 and make it T4179's first test |
| PA-M26 | **Still open** (V for the code; the on-screen half still needs a run) | `src/apprt/win32/Window.zig:8098-8155` (`surrenderWindow`: `parkPaneHidden` at `:8140`, `releaseWindowBound` at `:8143`), `:8068-8076`, `:2939-2954` (the host's `deinit` at `:2954`; no walk of the panes' tree visuals), `:8161` (`adoptWindow`); `src/apprt/win32/Surface.zig:2391-2400` (`syncTreeVisual`: returns at `:2394` with no HWND, before the stale-host check at `:2398-2399`), `:2416`, `:2794-2812` (`dropTreeVisual`), `:1105` (`host_ready` stored once) | lines moved only. The idle-trim timer is in `window_timer_ids` (`Window.zig:8025`), so a surrender kills it with the others | as audit-6 | T4126 (`todo`): new lines |

Eleven fixed (two new this round: M06, M08), two fixed but incomplete
(M09, new this round; M12, as before), thirteen still open, none changed in
code, none wrong.

## Fix-commit review

| Commit | Task | Verdict |
|---|---|---|
| 6f2b5b9d69 | T3006 (PA-M06) | **Fixes it, complete.** `screen_tail.dump` formats from a row that begins a line and holds text, `lines + active_rows + 64` rows up (`screen_tail.zig:54-56`), and widens x4 only when the text holds too few lines (`:59-60`); at the top of the screen it is the whole dump (`:58`). Every retry's text goes to the request arena, so the worst case is the old cost plus a third, and only for a screen of very long wrapped lines. `lines == 0` still formats everything (`:52`), as `tail` reads it. The lock is still the renderer's priority lock; it is held for the short format now. Tests compare the tail of the suffix with the tail of the whole dump for wraps, blank lines and a blank active area. No new retained state |
| 1ca3165c11 | T3008 (PA-M08) | **Fixes it, complete for its sites.** A detached job has two owners (`refs = 2`); whichever of `detach` and the worker's `finish` comes second frees it (`reusable_thread.zig:167-177`, `:218-220`), so there is no leak and no use after free on either order. Past 16 idle threads a worker exits instead of parking (`:146`). The chooser's fetch logs its thread id at info on every poll tick (`DirectoryProbe.zig:177`): a log line per tick, area I's to weigh. Introduces no retained memory beyond the parked thread it is for |
| b7a35b8f71 | T3009 (PA-M09) | **Fixes the two it names; one variant missed.** `destroyMailbox` drains (`renderer/Thread.zig:299-302`); the termio mailbox drains its queue and its overflow list at `deinit` (`termio/mailbox.zig:137-138`) and frees a message it has to drop on a failed wake, a closed queue, a full queue and an out-of-memory overflow push (`:198`, `:231`, `:236`, `:258`); a draining io thread frees what it discards (`termio/Thread.zig:360`). `termio.Message.deinit` covers `change_config` and `write_alloc`, the only two that own heap memory. The renderer's `Message.deinit` predates the fix and has no arm for the two search-result variants: the remainder under PA-M09 above |
| faf63a7b37 | T4176 | **Sound; returns memory, holds none.** `armIdleTrim` re-arms a 1 s window timer on every host commit (`chrome_comp.zig:1799-1803`); three ticks later the timer is killed (`Window.zig:18881-18887`). It is killed with the window's other timers on a surrender (`Window.zig:8025`), and a tick that finds no host kills it (`:18882-18885`). `trimDevice` releases the interface it queries (`chrome_comp.zig:1831-1833`). The trim is on the device the panes share: **PA-M27** |
| 75fab0af7e | T4177 | Clean. `dirtyBounds` and `DrawLedger` are fixed-size state on the host (`chrome_comp.zig:287-300`, `:316-341`); one draw per surface per upload can only lower the copies T4176 measured |
| 04cb6f3a8b | T4170 | Clean. `Census` is computed on demand from sizes the host already keeps; two more `i32` on the host |
| b8d2947706 | T2999 | **Real fix of two leaks no audit-M round had listed** (area W's PA-W15 class): a failed `initOnce` closes `frame_event` and `swap_release` (`Surface.zig:978-988`, `:1050`), and a failed `addTab` frees its `Surface` (`Window.zig:4468-4472`). Two event handles and one allocation per failed pane open |
| b96d0604d1 | T3000 | Clean, and smaller: a pane window that never took a pixel format is destroyed, not parked (`pane_pool.zig:79-81`, `Surface.zig:1786`). One USER object per closed pane on the default path no longer waits in the pool |
| f2f1070beb | T2998 | Bounded by construction. Two thread-local tables of 32 GDI objects each, least recently used out (`brush_cache.zig:115-116`, `:61-103`); never freed, at most 64 handles per painting thread for the life of the process. Callers select a cached object for one primitive and restore, so an evicted handle is not selected when it is deleted |
| ce6ebe5701 | T2996 | Clean. The strip fonts live in the window's existing cached pair; two `CachedBrush` are freed in `releaseWindowBound` (`Window.zig:2964-2965`) |
| fe2c0e6131 | T2994 | Clean. The paint's grid is built once and freed at the outermost `end`, which both paint entries reach through `defer` (`Window.zig:15124-15126`, `:21757-21759`); a `bypass` keeps the lent value alive until then (`paint_memo.zig`). A lent grid's `deinit` is a no-op (`pane_stack_grid.zig:178-184`) |
| c0141b7d82 | T2995 | Trades churn for a small grow-only section: the sidebar card's DIB keeps its tallest height, rounded up to 256 rows, at the current width (`PaneSidebar.zig:6083-6153`, `pane_sidebar_card_surface.zig`). After one maximize on a 4K screen that is about 300 x 2,160 x 4 = 2.6 MB kept by a small window until the column's width changes. Not filed: under 3 MB, one per window, and the old code made a section per resize step |
| 309269f75e | T2997 | Trades churn for one kept DIB and DC per key-state pill and per read-only badge (`KeyStateIndicator.zig:165`, `ReadonlyBadge.zig:79`), freed in `deinit`; a pill is tens of KB. Not filed |
| a12a8268f0 | T4104 | One detached thread with a 256 KB stack for the life of the message loop (`hang_watchdog.zig:79-85`, `App.zig:2653-2654`), fixed state, and `dbghelp.dll` loaded on the first probe the GUI thread does not answer within 2 s and never unloaded (`hang_watchdog.zig:112`, `src/crash/windows.zig:299-307`). Memory is small (the module's private pages after one long stall). Its cost is not memory: it wakes the GUI thread once a second on an idle app (`hang_watchdog.zig:103`) - **for area W or I**, against the idle wakeups/s row of the baseline |
| eda434c8a3 | T4113 | Clean. The sender thread's job owns its DSN copy and frees it; a second sender waits on `send_lock` (`crash_auto_send.zig:273`, `:327-328`). A `.{}` spawn (T3075's class) |
| 1d3a3c3153 | T4144 | By design: an IPC shutdown that gives up after its deadline returns without joining or freeing the listeners (`IpcServer.zig:307-320`). The process is exiting |
| 3f1c8d0fae | T4120 | Under a side-by-side install only. The frozen holder image is one file per build, shared by that build's holders (`holder_image.zig:110-121`, `:175-227`); the digest is computed once per agent with a 64 KB stack buffer. Holders no longer share image pages with the agent they came from: part of **PA-M28** |
| 4cef6ba02f, d3a6145eea, 598a40d618, b0d4879a32 | T4152, T4151, T4094, T4095 | Opt-in (`GHOZTTY_VIEWER_COMP=1`). Each new object has its release: the page visual and the one-pixel backdrop in `dropCompPageVis` (`ViewerPane.zig:6201-6206`), the piece clips in `releaseBand` (`chrome_comp.zig:2853-2859`), the slide visual in `dropCompPage`, on a host rebuild and in `compSlideDrop`; the slide's animation object is released after it is set. PA-M26's epoch gap applies to these as it did to the container |

## T4139 and T4140: what this audit can say

Both tasks are `done` by investigation; neither is fixed to baseline.

**T4139 (GPU dedicated memory).** The chain T4139 -> T4170 -> T4176 -> T4177
attributed the whole regression to the compositor chrome (T3954) and, inside
it, to DirectComposition keeping a whole-surface copy per `BeginDraw` that
nothing gave back. faf63a7b37 gives them back about three seconds after the
chrome goes quiet (measured by its own task: idle 83.6 -> 72.5 MB, closed
~165 -> ~123 MB). What is left is a constant ~15 MB (the host's device plus
the live desk and caption surfaces), filed as T4181 (`todo`). Reading the
code adds three things:

- **PA-W29 (T4125) is the desk surface in that constant** (4.8 MB at
  1400x860 by T4170's census), not a separate cost.
- **None of PA-M24, M25 or M26 is in T4139's numbers.** M24 needs a glide, a
  fold or a pane drag, which the cycle phase does not do; M25 is CPU memory;
  M26 needs `window-mode = single`. Audit-6 named M25 and R31 as candidate
  parts; they are not.
- **The after-close figure depends on when it is read.** The trim runs at 2 s
  and 3 s after the last chrome commit and restarts on every commit
  (`chrome_comp.zig:1799-1803`, `:1808-1824`). A baseline sample taken inside
  that window, or while a busy light or a fade keeps committing, reads the
  untrimmed number. `perf-baseline.ps1` should sample the closed point after
  the `chrome idle trim done` log line, or T4181 will chase noise.

**T4140 (three closed viewers leave ~10 MB more private memory).** T4140
found two "exact" `VirtualAlloc` regions of 6.16 MB and 4.11 MB that exist
only with the chrome host on, are one-time, are not `Window.desk_overlay`,
and could not be told apart from a driver heap. T4179 (`todo`) is to name
them. Two observations from the code and from T4140's own table (I):

- **They are Zig array-list buffers, not a driver heap.** 6.16 / 4.11 = 1.50
  and 4.11 / 2.74 = 1.50, and 2.74 MB is the region baseline-5 and the
  chrome-off arm also hold: three consecutive steps of
  `std.ArrayListUnmanaged`'s growth (capacity x 1.5 + 16). A list whose
  storage comes straight from `std.heap.page_allocator` is exactly what the
  census calls "exact". T4170 logged the desk made at 2.8, then 6.0, then
  4.8 MB during startup: a desk-sized `u32` list that followed it through
  6.0 MB and is not shrunk at 4.8 (`fitList` only gives back when capacity
  exceeds twice the length, `PaneDesk.zig:341-353`) ends at the 6.16 step.
- **PA-M25's buffers are the ones that fit.** The page-allocator `u32` lists
  that exist only with the chrome host are the overlay's two
  (`chrome_comp.zig:465-466`, ruled out by T4140's fix build) and the
  glow's: `glow_px`, `glow_spare` and `glow_keep[2].px`
  (`PaneDesk.zig:526-531`; `glowLayer`'s one caller is the host path,
  `Window.zig:10757`). A kept canvas grows by at least doubling toward the
  desk each time the lit card outgrows it (`:2795-2812`, `:3026-3039`), the
  regrown canvas is built in `glow_spare` and swapped, so the spare keeps
  the one before it, and nothing frees either until the window closes
  (`:1313-1315`). Opening three viewer splits and closing them walks the
  lit card from a quarter of the window back to the whole desk: one
  desk-sized keep (the 6.16 step) and the canvas before it in the spare
  (the 4.11 step). T4140's layer knobs did not include one that stops the
  CPU keeps being built, which is why no arm removed them.

That is inference from sizes and code, not a measurement. The test is one
build: free the two keeps and the spare when `glowAtRest` first answers true
(PA-M25's fix in brief) and re-run `perf-baseline -Phase viewer`. If the
6.16 and 4.11 MB regions go, T4179 and T4132 are one task.

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M27 | P3 | The idle trim calls `IDXGIDevice3::Trim` on the D3D11 device the terminal panes share, from every window, each time its chrome goes quiet |
| PA-M28 | P3 | A side-by-side install keeps one parked launcher process per running app and per agent, and session holders no longer share image pages with the agent |

Nothing found this round is a leak or a P0/P1 default-path cost. The two
kept-buffer trades (the sidebar card's grow-only section, the pill and badge
DIBs) and the freeze watchdog are sized in the review table and not filed.

### PA-M27: the idle trim trims the device the panes render on (P3)

- **Where (V):** `src/apprt/win32/chrome_comp.zig:1422` (the host takes
  `gl_comp_present.processDevice()`, the process's shared D3D11 device),
  `:1799-1803` (`armIdleTrim`, on every host commit), `:1808-1824`
  (`idleTrimTick`: bare commit; bare commit and trim; bare commit and trim),
  `:1830-1834` (`trimDevice`: `IDXGIDevice3::Trim` on `self.device`),
  `:1156-1193` (`IdleTrim`). `src/apprt/win32/Window.zig:18881-18887`
  (`chromeIdleTrimTick`, per window), `:25865-25868`.
  `src/renderer/gl_comp_present.zig:471-502` (pool slot 0 is that same
  device; the first panes present through it).
- **Mechanism:** the trim exists to return DirectComposition's retired
  surface copies. `Trim` is device-wide: the driver is asked to drop
  everything it keeps for the device, the pane presenters' included. A pane
  that is drawing when a window's chrome goes quiet - terminal output with no
  chrome change is the ordinary busy case - has its driver-side pools dropped
  twice, a second apart, and refills them on its next frames. Each window
  runs its own sequence on the one device, so N windows that settle at
  different times trim it up to 2N times.
- **Cost (inferred, unmeasured):** no retained memory; this is churn. Driver
  re-allocation on the renderer threads after each trim, in the seconds after
  any chrome change, and a GPU dedicated-memory figure that saw-tooths rather
  than settles (which also makes the baseline's reading depend on timing).
  T4176 measured only what the trim returns, with one idle window.
- **Trigger:** every chrome commit burst followed by 3 s of quiet, on every
  window, default path.
- **Fix in brief:** measure first - `perf-baseline -Phase busy` with and
  without `GHOZTTY_COMP_IDLE_TRIM=0`, reading frame times and
  `gpu_dedicated_mb` over time, not at one point. If it shows, run the trim
  once per process (the last host to go quiet) rather than once per window,
  or skip the trim while any pane of the process presented in the last
  second; the two bare commits are what retire the copies and can stay per
  host.
- **Risk:** low; the opt-out knob already exists.
- **Introduced by:** faf63a7b37 (T4176).
- **Cross-area:** area R owns the frame-time half (PA-R25 already times the
  shared device lock, T3300).
- **Confidence:** high for the code path; low for the size of the effect.

### PA-M28: the side-by-side install's standing processes (P3)

- **Where (V):** `src/apprt/win32/sbs_launcher_main.zig:59-67` (a
  page-allocator arena never freed), `:74-98` (the root's folder list and
  `current.json` read into it), `:118-131` (`CreateProcessW`), `:140` (waits
  on the child for as long as it lives). `src/remote/agent/holder_image.zig:110-121`
  (`resolve`), `:175-227` (`frozen`: the holder runs from
  `<root>\holder\ghoztty-pty-host-<proto>-<digest>.exe`),
  `src/remote/agent/pty_holder_child.zig:918-931`.
  `src/apprt/win32/LocalAgent.zig:1028-1040` (the launcher "waits on the
  agent").
- **Mechanism:** under the side-by-side layout `<root>\ghoztty.exe` and
  `<root>\ghoztty-agent.exe` are launchers: each starts the real image in
  `app-<v>\` and blocks until it exits, to hand back its exit code. So an
  installed app has two more processes for its whole life - one behind the
  app, one behind the agent - plus one per `ghoztty.com` CLI call while it
  runs. Separately, a holder now runs from its own copy of the agent image,
  so the holders and the agent no longer share that image's pages (the
  holders still share with each other).
- **Cost (inferred):** a launcher is a small no-CRT image with one thread and
  a few KB of arena: on the order of 1 MB of private working set each, two
  per installed app. The un-shared image is the agent executable's resident
  pages once more, per machine, not per session. None of it is in any
  baseline: `perf-baseline.ps1` measures a `zig-out` build, which has no
  launcher and no frozen holder.
- **Trigger:** every install laid down by `Ghoztty-Setup.exe` since
  e21cfac34d (T4162), and every MSI install after its next update
  (f4e8ce5cd9, T4165). Not `zig-out`, not a portable unpack.
- **Fix in brief:** none needed for the holder image (it is what lets an
  update retire a version folder). For the GUI launcher, the exit code of a
  Start-menu launch is read by nobody: it could exit once the child has
  started when it has no console and no inherited std handles, and keep
  waiting only for the `.com` twin and for a caller that waits. The agent's
  launcher is waited on by nothing but the forced-takeover guard (T4159),
  which could name the child instead. First step: measure both launchers'
  private bytes on an installed copy and add the install layout to the
  baseline's method notes.
- **Risk:** medium for the GUI launcher (`Start-Process -Wait ghoztty.exe`
  and the update re-open path rely on the wait today).
- **Introduced by:** 6d4c2b883b (T4117, the launcher) and 3f1c8d0fae (T4120,
  the frozen holder), made the installed default by e21cfac34d (T4162) and
  f4e8ce5cd9 (T4165).
- **Cross-area:** area I (the agent's process tree).
- **Confidence:** high that the processes stand; the size is an estimate.

## Checked and found clean

- `+read`'s bounded dump (T3006), the detached pool job (T3008), the mailbox
  drains (T3009, bar the search variants), the idle trim's timer and COM
  references (T4176), the draw ledger and census (T4177, T4170): see the
  review table.
- A failed pane init's events and a failed new tab's surface (T2999), the
  pane-window pool (T3000): see the review table.
- The brush and pen tables (T2998), the strip label fonts and brushes
  (T2996), the paint's grid memo (T2994): bounded, and freed where they have
  an owner.
- The viewer find bar's corner region: a `SetWindowRgn` that fails now
  deletes the region it was handed (`ViewerFindBar.zig:364-367`), a small GDI
  leak closed by 598a40d618.
- The composition viewer's new objects (page visual, backdrop, piece clips,
  slide visual and its animation): each released; opt-in.
- Report a Problem (T4113) and the crash sender: job-owned memory, freed.
- The quit deadline thread (T4147) and the side-by-side apply thread
  (T4155): short-lived `.{}` spawns, T3075's class.

**Not covered:** anything that needs a run - PA-M26's on-screen half, PA-M27's
size, PA-M28's size, and the test that would tie PA-M25 to T4179;
`update_sbs.zig`, `msi_migrate.zig`, `setup_sbs.zig`, `setup_main.zig` and
`move_image.zig` beyond their thread spawns (they run during an install or
an update, not in a running session); `src/crash/upload.zig`, `send.zig` and
`windows_report.zig` beyond the sender's job; the grow-latch and
commit-at-frame knobs (T4150, T4154: timing, no memory);
`viewer_comp.zig`'s pure geometry; `src/apprt/gtk` and the Linux paths of
shared files; the Mac half of the shared-core items; the remaining
default-stack `std.Thread.spawn(.{}, ...)` sites beyond the three new ones
named under PA-M08.

## Summary

| Fixed (all rounds) | Incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 11 (M01, M02, M03, M04, M05, M06, M07, M08, M10, M11, M19) | 2 (M09, M12) | 13 (M13, M14, M15, M16, M17, M18, M20, M21, M22, M23, M24, M25, M26) | 0 | 0 | 2 (M27, M28) |

- **Open P0 in area M:** none.
- **Open P1 in area M:** none.
- **Open P2:** M12's dialog half (T3012), M13 (T3096), M14 (T3097), M15
  (T3098), M16 (T3145), M20 (T3310), M21 (T3244), M22 (T3869), M24 (T4124),
  M26 (T4126), and M25 (T4132) if it is raised as suggested.
- **Open P3:** M09's remainder (T4185), M17 (T3150), M18 (T3308), M23
  (T3864), and the new M27 and M28.
- **Fixed since audit-6:** M06 by 6f2b5b9d69 (T3006); M08 by 1ca3165c11
  (T3008); M09, incomplete, by b7a35b8f71 (T3009).
- **Fix commits that brought a regression:** none of this area's three.
  From the baseline work: faf63a7b37 (T4176) -> PA-M27, a churn risk, not a
  leak.
- **Baseline regressions:** T4139's remainder is a constant (T4181) and none
  of area M's open items is part of it; T4140's unnamed residue (T4179) is
  most likely PA-M25.

Suggested filing:

- **PA-M27** -> new task, P3, seat win, follow-up of T4176; measure first;
  cross-reference area R
- **PA-M28** -> new task, P3, seat win; measure on an installed copy first
- **T4185** -> add the renderer's `search_viewport_matches` and
  `search_selected_match` arenas (`renderer/message.zig:131-143`)
- **T4132** (PA-M25) -> raise to P2; state the 6.16 + 4.11 MB hypothesis and
  the one-build test; link T4179, which closes into it if the test passes
- **T3150** (PA-M17) -> fold into T4132
- **T4181** -> note that the closed-point sample must follow the idle trim's
  log line
- **T3075** -> add `msi_migrate.zig:567` (every launch), `App.zig:13324`,
  `App.zig:13904`; `crash_auto_send.zig` is now `:288`
- **T3097** (PA-M14) -> measure with and without `GHOZTTY_COMP_IDLE_TRIM=0`
- **T3012**, **T3096**, **T3145**, **T3310**, **T3869**, **T4124**,
  **T4126** -> new line numbers only
- **For area W or I:** the freeze watchdog's one probe a second of the GUI
  thread (`hang_watchdog.zig:103`, a12a8268f0), against the idle wakeups row
