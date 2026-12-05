# Audit-6, area M: memory and leaks (T3877)

- **Area:** M, memory and leaks (whole app, Windows build)
- **Date:** 2026-12-05
- **This file:** audit-6, a re-audit of `../audit-5/M-findings.md`
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** `../audit-5/M-findings.md` (PA-M01..PA-M23), `../audit-5.md`
  (the PA-id to task map), and `../audit-1/M-findings.md` ..
  `../audit-4/M-findings.md` for the original descriptions
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, no test run, no app launch: every cost below is computed or
  inferred from the code, or quoted from a fix commit, a task file or an
  earlier baseline. None was measured this turn.

**Method.** Every cited line was read at HEAD, not grepped. `git diff --stat
5eaac0760a 20800f5d47` was read over `src/apprt/win32`, `src/renderer`,
`src/termio`, `src/remote`, `src/terminal`, `src/font`, `src/os`,
`src/apprt/ipc` and `scripts/perf-baseline.ps1`. The task file of every id
was checked for status and commits. For each commit since audit-5 that
changes what memory is held or how it is freed (T2816, T2978/T3010, T3309,
T2843, T3954, T4015, T2930, T2980, T2977, T2955, T4071, T2900, T4077-T4099)
the source hunks were read and the code at HEAD traced. Every added line
that creates a thread, a handle, a GDI object, a timer or a heap block
(`git diff` filtered for the creating calls) was matched to its release.
No fix is claimed from a commit message.

Confidence markers: **V** = read and traced at HEAD; **I** = inferred from
documented platform behavior, or from a mechanism this repo measured on a
sibling path, on top of code that was read.

## What moved since audit-5

605 commits, 128 of them touching this area's directories. Two defaults
changed under every finding here: the window chrome runs on the compositor
unless `GHOZTTY_COMP_CHROME=0` (5b90c1d9e7, T3954), and terminal panes
present into the window's composition tree unless `GHOZTTY_COMP_PANE_TREE=0`
(b7d263be27, T4015). Code that audit-5 sized as "opt-in knob only" now runs
for every user.

| File | Change | Commits (task) |
|---|---|---|
| `src/renderer/cell.zig` | +/- 232 | 1915807420 (T2978, T3010): a resize keeps the rows it has; a new row starts at 1x columns. Closes PA-M10 |
| `src/apprt/win32/chrome_comp.zig` | +688 | f936f22e0f (T3309, teardown commits after the releases; PA-M19), 5b90c1d9e7 (T3954, on by default), the T2843 series (glow layer updates in place), 696a6bb024 (T2834), T4077/T4084 (viewer containers) |
| `src/apprt/win32/PaneDesk.zig` | +1267 | T2843 series (16cb712bb7 .. 85ea0e180c): `glow_keep`, `glow_spare`, the unlit picture read from `comp`; d243111215 (T2955: `quarter_buf` became `glass_copy_buf`, an eighth of the pane at 4K); T4023/T4024/T4026; T2774 (region blits) |
| `src/apprt/win32/Window.zig` | +1707 | 4c41cac4b8 (T2816: `close` and `releaseWindowBound` stop the drag thread; PA-M12), T2843 (`syncGlowLayers`, `glowAtRest`), T2856, T3968/T4083, T4085/T4097; lines moved for PA-M01, M12, M13, M22 |
| `src/apprt/win32/Surface.zig` | +/- 362 | T2930 (snapshot request), T2981 (pixel format moved to `gl_pixel_format.zig`), T2833 (glass card rides whole), T2885 (ramp fonts) |
| `src/apprt/win32/ViewerPane.zig` | +/- 3405 | acc2e9bdfa (T3962: the feedback composer deleted, most of the line count); d17a0ad640 .. 5d2fed668e (T4077-T4099: a composition-hosted page, behind `GHOZTTY_VIEWER_COMP=1`); lines moved for PA-M16, M20 |
| `src/apprt/win32/viewer_comp.zig`, `viewer_band_comp.zig`, `viewer_cards_comp.zig`, `viewer_uia_host.zig`, `webview2_iface.zig` | new | T4077, T4078, T4080, T4084, T4092, T4099 (opt-in) |
| `src/apprt/win32/shadow_layer.zig` | +679 | 8bad91cf2f (T2832), 7a3048c53a (T2833): card shadows drawn once and stretched |
| `src/apprt/win32/config_watch.zig` | new | 7909c1bfd2 (T4071): one directory watcher per loaded config file, at most 8 |
| `src/apprt/win32/chooser_load_conn.zig`, `MachineChooser.zig` | new, +203 | 1fedb8bcfa (T2900): a metrics connection per visible relay row while the chooser is open |
| `src/apprt/win32/agent_session_count.zig`, `crash_auto_send.zig`, `update_check.zig` | new | T2687, T4103, T3991: one worker thread each, short-lived |
| `src/apprt/win32/WindowPresenter.zig`, `src/renderer/gl_window_presenter.zig` | +92, +56 | 3eb2c3435c (T3970): a high-resolution waitable timer on the presenter thread |
| `src/renderer/OpenGL.zig` | +422 | 0365df128f (T2930: thumbnail readback through a pixel-pack buffer), 1e1a8d5051 (T2980: capture objects deleted at thread exit), face99a07e (T2977), 339231bc80 (T4040), b7d263be27 (T4015) |
| `src/renderer/opengl/Pipeline.zig` | +7 | 1e1a8d5051 (T2980): `deinit` deletes the framebuffer and vertex array too |
| `src/renderer/generic.zig`, `Thread.zig` | +217, +46 | T2930 (collect timer), T4017; lines moved for PA-M09, M13 |
| `src/renderer/gl_comp_present.zig` | +75 | T2977 (`shows_last_target`), T4015 (`tree_default_on`); the device pool is untouched |
| `src/remote/agent/single_instance.zig`, `grid_snapshot.zig`, `holder_adopt.zig` | +55, +22, +8 | T2916 (sliced heartbeat wait), T2901 (a measurement seam), T4089 (a log line); no memory change |
| `scripts/perf-baseline.ps1` | +45 | T3880 (`-Exe` honoured), T3881 (viewer growth scored like against like) |

Unchanged since audit-5: `src/terminal/*`, `src/font/*`, `src/termio/*`,
`src/apprt/ipc/core_terminal.zig`, `src/apprt/ipc/verbs.zig`,
`src/apprt/win32/IpcHandlers.zig`, `DirectoryProbe.zig`,
`AgentIntegration.zig`, `src/remote/agent/main.zig`,
`src/renderer/opengl/buffer.zig`, `upload_diff.zig`,
`src/os/thread_stack.zig`.

**Two PA-M tasks closed since audit-5:** T3010 (PA-M10, 1915807420) and
T3309 (PA-M19, f936f22e0f). T2816 (4c41cac4b8) fixed half of PA-M12 without
closing T3012. T3006, T3008, T3009, T3012, T3096, T3097, T3098, T3145,
T3150, T3244, T3308, T3310, T3864 (PA-M23 = PA-R28) and T3869 (PA-M22) are
`todo` with no commits.

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | **fixed** (V, high), as audit-5 | `src/apprt/win32/Surface.zig:3200-3220` (`releaseSnapshot`); `src/apprt/win32/Window.zig:14414` (`releaseIdleSnapshots`), called at `:14453` (glide end), `:9056` and `:9841` (hero exit) | the CPU buffer and the DIB are still freed. The GL objects the capture leaves behind are not: see PA-M24 | - | T3001 stays done |
| PA-M02 | **fixed** (V, high), as audit-5 | `src/apprt/win32/PaneDesk.zig:341-353` (`fitList`), `:3466-3499` (`ensureDesk`), `:3515-3526` (`scratch_fade`, freed outside a fade), `:1305-1326` (`deinit`); `src/apprt/win32/chrome_comp.zig:458-472` (`Overlay.fit`) | `quarter_buf` is now `glass_copy_buf` (`:470`, fitted at `:1243`), an eighth of the pane's side at 4K since T2955. The glow buffers T2843 added are fitted on the way up but never given back at rest: PA-M25 | - | T3002 stays done |
| PA-M03 | **fixed** (V, high), as audit-5 | `src/terminal/PageList.zig:40`, `:84-87`; `src/terminal/page_pool.zig:140-154` | files unchanged | - | T3003 stays done |
| PA-M04 | **fixed** on Windows (V, high), as audit-5 | `src/terminal/PageList.zig:53`, `:3509-3520`; `src/terminal/page_pool.zig:99-107` | files unchanged | - | T3004 stays done. Mac half T3013 still `todo` |
| PA-M05 | **fixed** (V, high), as audit-5 | `scripts/perf-baseline.ps1:101-104` (`-SettledCycles`), `:784` (`Get-RegionCensus`), `:802` (the slope) | T3880 and T3881 changed which exe is measured and how two documents are compared, not the settle block or the census | - | T3005 stays done |
| PA-M06 | still open (V, high) | `src/apprt/ipc/core_terminal.zig:33-56` (`dumpScreen`); `src/apprt/ipc/verbs.zig:180` (the call), `:188` (the tail taken after the whole dump) | files unchanged | c: unchanged (whole scrollback as text, per `+read`) | T3006 unchanged |
| PA-M07 | **fixed** by 073c924a7, T1590 (V, high), as audit-5 | `src/apprt/win32/App.zig:10448` (the app-scoped gate) | lines moved only | - | T3007 stays done |
| PA-M08 | still open (V, high) | `src/apprt/win32/DirectoryProbe.zig:155`; `src/apprt/win32/AgentIntegration.zig:156`, `:172` | files unchanged. Three more `.{}` spawns of the same class arrived: `chooser_load_conn.zig:322` (one per probe dial, T2900), `agent_session_count.zig:116` (area I files it as PA-I30), `crash_auto_send.zig:208` (once per launch) | q: ~64 KB of driver memory per thread start, never returned (audit-1); 16 MB committed while each lives (T3075) | T3008 unchanged; name the three new sites on T3075 |
| PA-M09 | still open (V, high) | `src/renderer/Thread.zig:292` (`mailbox.destroy` with no drain); `src/termio/Thread.zig:357-361`; `src/termio/mailbox.zig:131-139` | nothing moved but the renderer line | i: one config or backdrop payload per occurrence, rare | T3009: new renderer line |
| PA-M10 | **fixed** by 1915807420, T2978/T3010 (V, high); complete | `src/renderer/cell.zig:91-191` (`resize`) | see Fix-commit review | was c: 3 x columns of `CellText` per row, per pane; now 1 x, grown on demand, capped at 4 x across resizes (`:181`) | T3010 stays done |
| PA-M11 | **fixed** (V, high), as audit-5 | `src/font/WindowsFontIndex.zig:118-141`, `:179`; `src/font/discovery.zig:917-934` | files unchanged | - | T3011 stays done |
| PA-M12 | **fixed, incomplete**, by 4c41cac4b8, T2816 (V, high) | `src/apprt/win32/Window.zig:25067-25073` (`close`: ends a live divider drag and stops the thread), `:2915-2923` (`releaseWindowBound`: joins any thread still alive, before the chrome host goes), `:2836-2843` (`deinit`: stops the thread, cancels three dialogs), `:8068-8074` (`surrenderWindow`: cancels the dialogs), `:25183-25269` (`onDestroy`: no dialog cancel) | the drag-thread half is closed on every path: `close`, `surrenderWindow` and `onDestroy` all reach `releaseWindowBound` (`:8113`, `:2906` from `:25269`). The other half is as audit-4 left it: `close` -> `closeNow` -> `onDestroy` never cancels `rename_dialog`, `banner_dialog` or `machine_chooser`; `:2841-2843` and `:8072-8074` are still the only cancels | i: a dialog object and its back pointer per window closed with one open, rare | T3012: strike the thread half, keep the dialogs and PA-M22 |
| PA-M13 | still open (V, high), in audit-4's shape | `src/renderer/Thread.zig:635-637` (`drawFrame` returns while hidden, before `armStorageTrim` at `:652`); `src/renderer/OpenGL.zig:1926-1939` (`hiddenTargetsReleased`: "The swap chain stays"); `src/renderer/gl_comp_present.zig:1077-1082` (`releaseShared`), `:819` (`buffer_count = 2`); `src/apprt/win32/Window.zig:8038-8046` (`parkPaneHidden`), `:8110` | nothing moved but lines. The tree default (T4015) changes where the chain is shown, not that each pane owns one | c: 2 x w x h x 4 per hidden pane: ~10 MB at 1400x900, ~66 MB full-window at 4K; every pane of every parked workspace | T3096 unchanged |
| PA-M14 | still open (V for the code, I for the mechanism) | `src/renderer/gl_comp_present.zig:1250-1276` (`releaseCom`), `:1077-1099`; `src/renderer/OpenGL.zig:1926-1939` | still no `Flush` or `ClearState` in the file. Evidence against a large cost since audit-5: T2692 re-measured `pane-close-memory.ps1` on 2026-11-28 at a median of 0.00 MB of GPU memory per closed split pane. That harness leaves a pane presenting, so it does not test the case this id names (the last busy pane closes and every other pane is idle) | i: not measured in the idle case | T3097 unchanged; the measurement it asks for is still the first step |
| PA-M15 | still open (V, high) | `src/renderer/opengl/buffer.zig:11`, `:41`, `:85-90`, `:116`, `:146`; `src/renderer/upload_diff.zig:46-55` | files unchanged | as audit-3 | T3098 unchanged |
| PA-M16 | still open (V, high) | `src/apprt/win32/ViewerPane.zig:5086-5100` (`releaseSnapshot`, the in-flight return at `:5094`, `exact_want` cleared at `:5092`); `:5001-5062` (`onCapturePreviewCompleted` commits the DIB at `:5049-5053`; the fit check at `:5033` is skipped once `exact_want` is null) | lines moved (the feedback composer above it was deleted) | c: w x h x 4 per viewer this happens to: ~5 MB at 1400x900, ~33 MB at 4K, until the next glide end, hero exit or drag end on that tab | T3145 (PA-V27), `todo`: new lines |
| PA-M17 | **changed: smaller** (V, high) | `src/apprt/win32/PaneDesk.zig:3109` (`fitList(&self.glow_px, if (under != null) most else 2 * most)`), `:2946-2972` (the pieces), `:341-353` | see Changed items | i: one allocation and free of a band-sized scratch (under 1.5 MB at 4K) on some focus changes; was the whole card twice | T3150: re-size it, or close into PA-M25's task |
| PA-M18 | **changed: expected cost lowered** (V for the code, I for the mechanism) | `src/apprt/win32/viewer_toc_comp.zig:170-184` (`Host.deinit`: `SetRoot(null)`, `Commit` at `:176`, releases `:177-183`, no commit after); `src/apprt/win32/viewer_toc_place.zig:567` (`releaseComp`), called at `:492`, `:545`, `:556`, `:560` | see Changed items | i: probably none; unmeasured on this host | T3308, `todo`: P3; land the release-then-commit order with T3219's sample |
| PA-M19 | **fixed** by f936f22e0f, T3309 (V, high); complete. The leak half of the finding was measured not to happen | `src/apprt/win32/chrome_comp.zig:2849-2888` (`Host.deinit`: releases, then the commit at `:2877`, then the device's last `Release` and its count logged at `:2879`) | see Fix-commit review | was c: up to three window-sized surfaces per teardown, inferred; q: T3309 measured 0 references left and flat GPU memory over 40 workspace-switch teardowns on the old order too | T3309 stays done. PA-M26 is a new way for the same teardown to leave references |
| PA-M20 | still open (V, high) | `src/apprt/win32/ViewerPane.zig:809` (`glass_buf`), `:7943-7950` (`glassPixels`: grows to `n + n / 4`, never shrinks), `:7952-7955` (`releaseGlassBuf`), whose callers are still `deinit` (`:1057`), leaving glass (`:4720`) and `releaseSnapshot` (`:5090`) | lines moved only | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310, `todo`: new lines |
| PA-M21 | still open (V, high) | `src/remote/agent/main.zig:172` (`use_debug_allocator = builtin.mode == .Debug`), `:189` (release takes `std.heap.smp_allocator`) | file unchanged | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244, `todo` |
| PA-M22 | still open (V, high for the code; I for reachability) | `src/apprt/win32/Window.zig:25540-25542` (the provider made on the first `WM_GETOBJECT`), `:25901-25904` (its only release, in the `WM_DESTROY` arm); `:8068-8122` (`surrenderWindow` clears `GWLP_USERDATA` and `hwnd`, leaves `strip_uia_root`); `:25131-25136` (`closeNow`: a workspace closed in place runs `onDestroy` by hand); `src/apprt/win32/strip_uia_provider.zig:336` (`Root.create`), `:358` (`detach`) | `strip_uia_root` still appears at four lines of `Window.zig` and nowhere else. `strip_uia_provider.zig` changed only a comment and one `pub` | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869, `todo`: new lines |
| PA-M23 | still open (V, high) | `src/renderer/gl_comp_present.zig:430-438` (the comment: "lives for the process"), `:452` (`pool_max = 8`), `:471-502` (`acquireAt`), `:510-514` (`dropEntry`, reached only from `deinit` and a removed device), `:531` (the process cache), `:777` (a refused pane asks for the next) | the pool code is unchanged | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open (T2968's figures) | T3864 (= PA-R28), `todo`: new lines |

Nine fixed (two new this round: M10, M19), one fixed but incomplete (M12),
eleven still open, two changed (M17, M18), none wrong. The leak PA-M19
inferred was measured not to occur; the code change it asked for landed
anyway, so it is counted as fixed.

## Changed items

### PA-M17: the scratch is a band now, not the card twice

- **What moved (V):** T2843 (16cb712bb7 and the six commits after it)
  rebuilt `glowLayer`. It composes only the frame round the lit card's
  interior (`PaneDesk.zig:2946-2972`, `frame` is always true from the one
  caller, `Window.zig:10724`), reads the unlit picture out of `comp` when it
  can (`:3104-3109`), and sizes `glow_px` to the largest piece composed
  (`most`, or `2 * most` when the unlit picture must be composed too). The
  old `fitList(&self.glow_px, 2 * n)` with `n` the whole card is gone.
- **Still true (V):** `fitList` (`:341-353`) frees and re-allocates when the
  capacity is more than twice the new length and the slack is at least
  64 K pixels. A piece is a band the width of the card and a few tens of
  pixels deep, so at 1400x900 the slack never reaches the floor and nothing
  is re-allocated. At 4K a full-width band (about 190 K pixels) followed by
  a narrow pane's (about 50 K) still crosses it.
- **Cost (inferred):** one free and one allocation of under 1.5 MB on a
  focus change between a wide and a narrow pane at 4K; none at ordinary
  sizes. It was up to 2 x w x h x 4 (66 MB at 4K) per focus change.
- **What T3150 should now say:** the thrash it names is gone at ordinary
  sizes. What is left of the glow's memory is retention, not churn: PA-M25.
- **Now on by default:** this code ran only under `GHOZTTY_COMP_CHROME=1`
  at audit-5; since T3954 it runs in every window.

### PA-M18: the same order, but the sibling host was measured not to leak

- **Still true (V):** `viewer_toc_comp.zig:170-184` commits, then releases
  the surface, the two visuals, the target and the DComp device, with no
  commit after. It runs after every contents-card slide.
- **What moved:** T3309 measured the same order on the chrome host
  (f936f22e0f): the device's last `Release` returned 0 and GPU memory stayed
  flat over 40 teardowns, "because this interface is the device's last
  reference and its final Release takes the tree with it"
  (`chrome_comp.zig:2868-2876`). This host also holds its device's only
  reference (`:181`), so the same reasoning applies. T3308 carries the note.
- **Cost:** inferred to be none; not measured here (T3219, the measurement,
  is still `todo`).
- **What T3308 should now say:** P3. Reorder to release-then-commit as every
  sibling host does, log the final `Release` count as T3309 did, and close
  on a zero.

## Fix-commit review

| Commit | Task | Verdict |
|---|---|---|
| 1915807420 | T2978, T3010 (PA-M10) | **Fixes it, complete.** Every allocation happens before any state changes (`cell.zig:122-150`), each with its own `errdefer`, and `errdefer comptime unreachable` (`:153`) guards the swap. Rows the grid lost are freed (`:162-164`), the old list array is freed (`:168`), and a kept row holding more than 4 x the new column count is freed outright (`:179-187`). A new row starts at 1 x columns (`:148`). The test at `:646` runs the sequence under `checkAllAllocationFailures`. No new retained cost: the 4 x cap is tighter than the old fixed 3 x only for rows that actually grew |
| f936f22e0f | T3309 (PA-M19) | **Fixes the order, complete.** Releases, one commit, then the device (`chrome_comp.zig:2857-2885`); the final count is logged. Its measurement predates T4015: with panes in the tree the count it logs is no longer zero on a surrender, see **PA-M26** |
| 4c41cac4b8 | T2816 (PA-M12) | **Fixes the thread half.** `close` stops the thread while the panes exist (`Window.zig:25072-25073`); `releaseWindowBound` joins one still alive before the chrome host is torn down (`:2919-2922`), without the pane walk `compDragThreadStop` does (`:18825-18860`), which is right for a path where the surfaces may be gone. Introduces nothing. The dialogs are untouched |
| 1e1a8d5051 | T2980 | **Real fix of two leaks no audit had listed.** `Pipeline.deinit` now deletes the framebuffer and vertex array (five of each leaked per shader rebuild). `threadExit` deletes the thumbnail and corner-probe objects (`OpenGL.zig:596-602`, `:2295-2304`), which in the window presenter's share group outlived the pane until the window closed. A lost context nulls the names first (`:1087-1094`), so nothing is deleted in the wrong context. It frees them only at pane close: **PA-M24** |
| 0365df128f | T2930 | Reference handling is clean: one fence at a time, deleted on drop, finish and loss (`OpenGL.zig:2306-2310`, `:2278`, `:1093-1095`); a stale capture is dropped after `hero_snap_stale_ms`. It adds a pixel-pack buffer the size of the capture that lives as long as the pane: **PA-M24** |
| 16cb712bb7 .. 85ea0e180c | T2843 | Shrinks PA-M17. The kept layers are freed in `deinit` (`PaneDesk.zig:1313-1315`) and nowhere else: **PA-M25** |
| 5b90c1d9e7 | T3954 | No new object kind: it makes the chrome host every window's default. Per window that is a DComp device and a desk surface of w x h x 4 on the GPU beside the CPU `comp` DIB `PaneDesk` already held, plus the caption, overlay, glow, lights and shadow surfaces while each is up. A baseline shift by design, for baseline-6 to size; it also puts PA-M17, PA-M25 and PA-M26 in front of every user |
| b7d263be27 | T4015 | No new object kind either. A pane's visual in the window's tree is dropped at pane close (`Surface.zig:1567`) and when its host is seen to be stale (`:2338-2341`). A surrender is not seen: **PA-M26** |
| 69b5de77f6 | T2981 | Quoted, not traced: 10 panes on the forced fallback path used 10-15 MB less GPU memory. No retained state added (`gl_pixel_format.zig` is the request and the pick) |
| face99a07e | T2977 | No memory change: one bool per presenter (`gl_comp_present.zig:732`) |
| d243111215 | T2955 | Clean. `glass_copy_buf` is fitted (`PaneDesk.zig:1243`) and freed in `deinit` (`:1311`); it is smaller than the buffer it replaced at 4K |
| 7909c1bfd2 | T4071 | Clean. Watchers are fixed storage, at most 8, started through `worker_pool.spawn` (small stack; `viewer_watcher.zig:148`), stopped before a re-arm (`config_watch.zig:126`) and at app teardown (`App.zig:3044`). The fingerprint's file read is freed per file (`config_watch.zig:105`) |
| 1fedb8bcfa | T2900 | Clean. Probe slots are fixed storage; a late dial result whose chooser is gone destroys itself and its connection (`chooser_load_conn.zig:121-125`, `:369`); `stopAll` runs at chooser teardown (`MachineChooser.zig:5287`) and the timer is killed (`:5315`). The dial thread is a `.{}` spawn (PA-M08's class) |
| 3eb2c3435c | T3970 | Clean. The waitable timer is closed when the presenter thread leaves its loop (`WindowPresenter.zig:990-991`, `:1053-1055`) |
| d17a0ad640 .. 5d2fed668e | T4077-T4099 | Opt-in (`GHOZTTY_VIEWER_COMP=1`). Every object the composition page adds has its release in `dropCompPage` (`ViewerPane.zig:6242-6283`), run from `deinit` (`:1099`) and `dropController` (`:7050`); a re-host frees the held address (`:7162`, `:2180`, `:1229`). The container's host is matched by `rebuilds` alone, as a pane's is: the same gap as PA-M26 if the knob becomes the default |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M24 | P2 | A terminal pane's thumbnail renderbuffer and its new pixel-pack buffer stay at the last capture's size until the pane closes; after any glide that is two more copies of the pane |
| PA-M25 | P3 | The focus glow's kept layers are never given back: up to two card-sized buffers per window stay for the life of the window, now on every window |
| PA-M26 | P2 | In single-window mode a parked workspace's pane visuals outlive the chrome host they were made on, holding its DComp device; the adopter's new host is not seen as a different one |

### PA-M24: the capture's GL objects are freed only at pane close (P2)

- **Where (V):** `src/renderer/OpenGL.zig:119-129` (`snap_fbo`, `snap_rbo`,
  `snap_pbo`, `snap_pbo_len`); `:2149-2218` (`captureThumbStart`: the
  renderbuffer is given `w` x `h` RGBA storage at `:2160-2172`, the
  pixel-pack buffer `w * h * 4` bytes at `:2213-2216`); `:2295-2304`
  (`releaseCaptureObjects`, the only delete), called only from `threadExit`
  (`:602`); `:1926-1939` (`hiddenTargetsReleased` frees the staging texture
  and not these). `src/renderer/generic.zig:1554-1600` (`releaseFramesNow`,
  hidden or idle: targets and atlases only). `src/apprt/win32/Surface.zig:3200-3220`
  (`releaseSnapshot`, T3001: frees the CPU buffer and the DIB; it has no way
  to reach the renderer's objects). `src/apprt/win32/PaneView.zig:616`
  (an opening card asks for an exact, pane-sized frame).
- **Mechanism:** a snapshot is blitted into `snap_rbo`, then read into
  `snap_pbo` behind a fence (T2930). Both are sized to the request and kept
  for the next one. A hero tile is small. A fold, an unfold, an opening card
  and a drag ghost ask at pane size - the sizes T3001's own comment gives
  for the two CPU copies it frees (`Surface.zig:3193-3199`). When the glide
  lands, `releaseSnapshot` frees those two and the pane's renderer keeps its
  two: nothing tells it the snapshot is over, and neither the hidden nor the
  idle release touches them. They are resized only by the next capture of a
  different size and deleted only when the pane closes.
- **Cost (computed):** 2 x w x h x 4 per terminal pane that has been in one
  glide: ~10 MB at 1400x900, ~66 MB for a full-window pane at 4K. The
  renderbuffer is GPU memory; the pixel-pack buffer is `GL_STREAM_READ`, so
  the driver may back it with system memory. This is PA-M01's cost again,
  one layer down: T3001 gave back the app's two copies and these are the
  driver's two.
- **Trigger:** every pane, after its first fold, unfold or pane drag; kept
  until it closes.
- **Fix in brief:** when the surface's request is withdrawn
  (`releaseSnapshot` clears `snap_req_w`), have the renderer thread delete
  the three objects on its next wake - a flag beside `snap_requested`, read
  where `heroSnapshot` runs - and add them to `releaseFramesNow`. The next
  capture makes them again (`:2158-2159`, `:2201-2207` already handle a null
  name).
- **Risk:** low; the capture path already rebuilds from nothing after a
  lost context.
- **Regression of:** the pixel-pack half is 0365df128f (T2930). The
  renderbuffer half is older (T59a) and was never listed; T3001 missed it.
  1e1a8d5051 (T2980) fixed the worse form, where they outlived the pane.
  Cross-area: area R may want it under its render-target findings.
- **Confidence:** high for the code; the driver's backing of the
  pixel-pack buffer is the runtime fact that decides which counter moves.

### PA-M25: the glow's kept layers stay for the life of the window (P3)

- **Where (V):** `src/apprt/win32/PaneDesk.zig:526-531` (`glow_px`,
  `glow_spare`, `glow_keep: [2]GlowKeep`), `:2768-2779` (`GlowKeep.px`),
  `:2986-2989` (one keep per lit card, the older one reused), `:3040-3044`
  (a fresh keep is fitted to the whole glow rectangle, interior included,
  and zeroed), `:3026-3039` (a regrown canvas is built in `glow_spare` and
  swapped in, so the spare keeps the old one), `:2795-2812` (`growCanvas`:
  at least doubles, up to the desk), `:1313-1315` (`deinit`, the only
  frees). `src/apprt/win32/Window.zig:10684-10694` (a layer whose pane is no
  longer lit: `glowHide` releases the compositor surface, nothing is said to
  the desk), `:10780-10785` (`glowAtRest`: after the fade the desk composes
  the glow itself and the layers come down), `:10863-10869`
  (`dropGlowLayers`: the same, compositor side only).
- **Mechanism:** T2843 keeps the last layer built for each of up to two lit
  cards so a glide recomposes only the band a moving edge sweeps. The
  compositor surfaces are released when a pane stops being lit and when the
  glow comes to rest in the desk. The CPU pixels they were uploaded from are
  not: `glow_keep[0].px`, `glow_keep[1].px` and `glow_spare` hold their last
  size until the window closes or surrenders (`PaneDesk.deinit`). At rest -
  which is nearly always - nothing reads them.
- **Cost (computed):** each keep is the lit card plus its glow reach, x 4
  bytes: the two last-lit panes of a window. Two side-by-side panes filling
  the window come to about w x h x 4: ~5 MB at 1400x900, ~33 MB at 4K; a
  canvas regrown by a glide can reach the whole desk each, and the spare
  holds one more. Private bytes from the page allocator, per window.
- **Trigger:** the first focus change between two panes of a window; then
  held. Every window, since T3954 made the chrome host the default.
- **Fix in brief:** when `glowAtRest` first answers true (or in
  `dropGlowLayers`), clear the two keeps and the spare with
  `clearAndFree` and mark their memos invalid; the next focus change builds
  fresh, which `:3040-3044` already does for a card it has not seen. Keep
  them across a glide, which is what they are for.
- **Risk:** low. The first frame of the next fade composes the frame once
  more, which T4023 measured as the cheap case.
- **Regression of:** 16cb712bb7 (T2843), made every user's by 5b90c1d9e7
  (T3954).
- **Confidence:** high.

### PA-M26: a parked workspace's pane visuals outlive their chrome host (P2)

- **Where (V):** `src/apprt/win32/Window.zig:8068-8122` (`surrenderWindow`:
  `parkPaneHidden` at `:8110`, `releaseWindowBound` at `:8113`, `hwnd = null`
  after), `:8038-8046` (`parkPaneHidden`: hides the pane, does not touch its
  visual), `:2915-2930` (`releaseWindowBound`: the chrome host's `deinit` at
  `:2930`; nothing walks the panes' tree visuals), `:8150` (`adoptWindow`
  makes the next host with `rebuilds = 0`, as `:2724` and `:2739` do).
  `src/apprt/win32/Surface.zig:2332-2341` (`syncTreeVisual`: returns at
  `:2335` when the window has no HWND, before the stale-host check at
  `:2338-2341`), `:2339` (stale means "no host, or `rebuilds` differs"),
  `:2363` (the overlay slot is handed the host's `dcomp` and `context` with
  references), `:2735-2753` (`dropTreeVisual`: `paneDrop` on the current
  host when the epochs match, else a bare `Release`), `:1054` (`host_ready`
  is stored once, at pane creation). `src/apprt/win32/chrome_comp.zig:2849-2888`
  (`Host.deinit`), `:2500-2504` (`paneDrop`), `:2905` (`rebuilds` as given).
- **Mechanism:** with panes in the window's tree (the default since T4015)
  each terminal `Surface` holds a visual made on its window's chrome host
  device (`tree_visual`), a clip, a shadow, and an overlay tree that holds
  the host's DComp device and D3D context. A window close frees the
  surfaces first, so they drop these against a live host. A workspace
  switch in single-window mode does not: `surrenderWindow` hides the panes,
  tears the host down under them, and nulls `hwnd`. From then on
  `syncTreeVisual` returns before it can notice, so every pane of the parked
  workspace keeps references into a device whose host is gone. T3309's
  "0 references left" no longer holds on this path; the count is in the log
  line at `chrome_comp.zig:2879`.
- **Then, on adopt (V for the code, not run):** the new host is created
  with `rebuilds = 0`, the same number the old one had, and the renderer has
  not republished (hiding does not retract: `OpenGL.zig:1760-1766` runs only
  when the presenter goes). So `:2338-2341` sees neither a stale host nor a
  new generation, keeps the old visual, and `panePlace` (`:2394`) positions a
  visual that is not in the new host's pane layer. If that is what happens
  on screen, a switched-back workspace's terminals do not draw through the
  tree. This needs a run to confirm; it is listed because the memory
  finding and it have one cause.
- **Cost:** while parked, one DComp device with its commit state, plus a
  visual, a clip and an overlay tree per terminal pane, per parked
  workspace. The swap chains under them are PA-M13's, not new. When the
  references do go - at pane close, by `paneDrop` on a host that never held
  them, or by a bare `Release` - no commit can ever run on the old device
  again; T2772 measured that order leaving a device alive and T3309 measured
  it not doing so, so whether each surrender then leaks a device is
  **inferred, unmeasured**.
- **Trigger:** every workspace switch, with `window-mode = single` (not the
  default) and default chrome. Not reachable in the default separate-windows
  mode.
- **Fix in brief:** in `surrenderWindow`, before `releaseWindowBound`, walk
  the panes and drop each tree visual against the still-live host (a
  `PaneView` method beside `hideOverlays`; viewers' composition pages the
  same). Give each host a process-unique epoch instead of a per-window
  rebuild count, so a different host can never compare equal, and refresh
  `host_ready` on adopt.
- **Risk:** medium: the drop must run before the host's teardown and the
  renderer must republish or be re-adopted on the next show.
- **Regression of:** b7d263be27 (T4015) making T2553's path the default,
  meeting T3191's surrender. Cross-area: the possible blank pane belongs to
  area R or W; `comp-chrome.ps1` H1-H4 (T3309's guard) would show the
  reference count if it runs with the tree on.
- **Confidence:** high that the visuals outlive the host and that the epoch
  check cannot tell the two hosts apart; medium for what that costs.

## Checked and found clean

- Renderer row lists (T2978/T3010), chrome host teardown (T3309), drag
  thread stop (T2816), pipeline and capture-object deletes (T2980): see the
  review table.
- Config file watch (T4071), machine chooser load probes (T2900), window
  presenter pacer (T3970), glass copy buffer (T2955): see the review table.
- Composition-hosted viewer page (T4077-T4099, opt-in): every COM object
  has its release in `dropCompPage`; the UIA host is detached, not freed,
  while a client may hold it (`ViewerPane.zig:6255-6259`,
  `viewer_uia_host.zig:207-227`).
- Hover capture's two DIB copies (`ipc_hover.zig:300-301`, `:333-336`) and
  its regions: freed by `defer` in the request.
- New GDI regions in the desk blit (`PaneDesk.zig:1789-1792`) and the
  update-region read (`Window.zig:16280-16281`): deleted by `defer`.
- The viewer's opaque page brush (`ViewerPane.zig:8079-8080`): deleted by
  `defer`.
- Agent: the heartbeat's sliced wait (T2916), the snapshot ceiling seam
  (T2901) and the adopt log line (T4089) hold no new memory. The extra
  wake-ups are area I's PA-I29.
- Crash auto-send (T4103): one job, one `.{}` thread per launch, the DSN
  copy owned by the job.

**Not covered:** anything that needs a run, PA-M26's on-screen half first;
the GPU-reset rebuild path (T4040) beyond the capture-object names it
clears; `gl_pixel_format.zig` (T2981) beyond its commit's figures; the
shadow layer's stretched templates (T2832/T2833) and the sidebar's
compositor transitions (T2849, T2856) beyond their create/release pairs in
`chrome_comp.zig`; `SettingsWindow.zig`'s keyboard focus work (T2678);
`src/apprt/gtk` and the Linux run-time paths of shared files; the remaining
default-stack `std.Thread.spawn(.{}, ...)` sites (T3075's class, not
re-counted beyond the three new ones named under PA-M08); the Mac half of
the shared-core items; how much the chrome host's surfaces add per window
now that they are the default (baseline-6's to measure).

## Summary

| Fixed (all rounds) | Incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 9 (M01, M02, M03, M04, M05, M07, M10, M11, M19) | 1 (M12) | 11 (M06, M08, M09, M13, M14, M15, M16, M20, M21, M22, M23) | 2 (M17, M18) | 0 | 3 (M24, M25, M26) |

- **Open P0 in area M:** none.
- **Open P1 in area M:** none.
- **Open P2:** M06 (T3006), M08 (T3008), M09 (T3009), M12's dialog half
  (T3012), M13 (T3096), M14 (T3097), M15 (T3098), M16 (T3145), M20 (T3310),
  M21 (T3244), M22 (T3869), and the new M24 and M26.
- **Open P3:** M17 (T3150), M18 (T3308, down from P2), M23 (T3864), and the
  new M25.
- **Fixed since audit-5:** M10 by 1915807420 (T2978/T3010); M19 by
  f936f22e0f (T3309); the drag-thread half of M12 by 4c41cac4b8 (T2816).
- **Fix commits that brought a regression:** none of this area's three.
  From other work: 0365df128f (T2930) -> PA-M24's second buffer;
  16cb712bb7 (T2843) with 5b90c1d9e7 (T3954) -> PA-M25; b7d263be27 (T4015)
  -> PA-M26, which also undoes the zero T3309 measured on the surrender
  path.

Suggested filing:

- **PA-M24** -> new task, P2, seat win; cross-reference T3001
- **PA-M25** -> new task, P3, seat win, follow-up of T2843; T3150 can fold
  into it
- **PA-M26** -> new task, P2, seat win, follow-up of T4015 and T3191; run
  `window-mode = single` with default knobs first to settle the on-screen
  half
- **T3012** -> strike the drag thread (done by T2816); the dialogs and
  T3869's detach remain
- **T3308** -> P3; note T3309's measurement and the reorder
- **T3150** -> re-size per PA-M17, or close into PA-M25's task
- **T3075** -> add `chooser_load_conn.zig:322`, `agent_session_count.zig:116`,
  `crash_auto_send.zig:208`
- **T3145**, **T3310**, **T3869**, **T3864**, **T3096**, **T3009** -> new
  line numbers only
