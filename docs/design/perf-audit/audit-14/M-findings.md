# Audit-14, area M: memory and leaks (T4531)

- **Area:** M - memory and leaks, whole app and agent, Windows build
- **Date:** 2027-01-01
- **Audit:** audit-14 (T4531, umbrella T2957)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd)
- **Input:** `audit-13/M-findings.md`, `audit-13.md`, the task files for every PA-M id, and `git log 4f4797eecd..f31a40a18f` (387 commits; 106 touch `src/`)

Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured. Every number below is quoted from an earlier measurement (q), computed from the code (c) or inferred/estimated (i), and says which. (V) marks a claim whose code was read at HEAD; (I) marks one inferred from a diff or a search.

## Method

1. Listed the range. 21 of the 106 `src/` commits are file splits of `remote/agent/server.zig` and `remote/connection.zig` (T4472-T4493). Those were treated as moves: used only to find where cited lines went.
2. Scanned every added line in the rest of the range for allocation, container, thread, timer, window, GDI, COM and module-level-variable creation (154 hits in 45 files), then read the code around each hit that retains anything.
3. Read in full: `tree_shadow_keep.zig`, `viewer_fade_park.zig`, `viewer_controller_hold.zig`, `viewer_html_history.zig`, `viewer_warm_park.zig`, `comp_hold.zig`, `chrome_host_handoff.zig`; and the retaining parts of `gl_trace.zig`, `gl_robust.zig`, `pane_arrival_comp.zig`, `pane_layer_fade.zig`, `handoff_veil.zig`, `chrome_dc.zig`, `desk_edge_backstop.zig`, `strip_close.zig`, `input_clock_sink.zig`, `app_restore_link.zig`, `window_pane_handoff.zig`, `window_lifecycle.zig`.
4. For every open PA-M id, re-read at least one cited line at HEAD and corrected file and line. Status comes from the task front matter.
5. New findings come only from code changed since 4f4797eecd. They start at PA-M39. The task folder was searched for each before it was called new.

## What moved since audit-13

| File | Change | Commit (task) |
|---|---|---|
| `window_pane_handoff.zig`, `window_lifecycle.zig`, `chrome_host_handoff.zig` (new) | the chrome host (the window's device and targets) is handed to the adopting workspace and reset, not torn down, on a single-window switch (`releaseWindowBoundKeepHost` `window_lifecycle.zig:789`, `resetForAdopter`) | 2fe164b551 (T4607) |
| `viewer_warm_park.zig` (new), `workspace_host.zig:265-274`, `window_pane_handoff.zig:248-260` | the 3 most recently shown parked workspaces are retained: their viewer pages skip the memory trim and the suspend | a9bfc50afc (T4636) |
| `window_lifecycle.zig:816-823`, `window_pane_handoff.zig:251-252` | a retained parked workspace keeps its `PaneDesk` (was freed at every surrender) | 78ddad143c (T4640) |
| `tree_shadow_keep.zig` (new), `Surface.zig:434`, `:1660`, `:2594` | a parked pane keeps its card-shadow composition surface and a reference on the device | 8f9e1f0a70 (T4658) |
| `pane_layer_fade.zig` (new), `viewer_fade_park.zig` (new) | the leaving workspace's pane layer fades out over the adopter's; a viewer page is held in it | 0bdffe1f4d (T4622), 2cf904c8f0 (T4624) |
| `comp_hold.zig` (new), `chrome_comp.zig:2072-2094`, `:3666` | a process-wide table of composition devices whose commits are held | 3ac2b5089a (T4675) |
| `handoff_veil.zig` (new) | a window region per pane for the length of a switch | 3ac2b5089a (T4675) |
| `app_restore_build.zig:695-703`, `ViewerPane.zig:5614` | restore starts the web view of every viewer in a parked workspace's front tab | 35812041db (T4633) |
| `pane_arrival.zig`, `pane_arrival_comp.zig` (new) | up to 8 arriving panes hold a reference on their tree visual plus an effect group | 4adf78c2a5 (T4580), 40a013ecc4 (T4593) |
| `gl_trace.zig` (new), `gl_robust.zig`, `OpenGL.zig` | an always-on flight recorder ring; a process-wide recovery guard after a GPU reset | 37bb3ae5cc (T4680), 22700d46dd (T4676) |
| `comp_stale_drop.zig` (deleted), `OpenGL.zig`, `Surface.zig` | the opt-in stale-drop and its per-pane event are gone | 31ed101c18 (T4511) |
| `input_clock_sink.zig` (new) | a raw-input listener thread | 6fca46a8f3 (T4566) |
| `viewer_html_history.zig` (new) | per viewer, at most 64 remembered local pages | 3369785e5e (T4674) |
| `surface_mouse.zig:248-262`, `src/Surface.zig:395`, `:1549` | a per-surface copy of the hovered line's cells | b85ed15637 (T4687), 31d7ea19fe (T4677) |
| `chrome_button.zig`, `text_button.zig`, `strip_close.zig` (new) | shared button painters; two small coverage masks per window | b782f8b0b1 (T4549) and following, 6575cf0ea5 (T4533) |
| `held_file.zig`, `portable_migrate.zig`, `app_update_apply.zig`, `remote/agent/handoff.zig` | update apply and agent hand-off | 52ea29d1b6 (T4704), 6f33e26e09 (T3403), 123425b7e9 (T4646), d36324a632 (T4666) |
| `app_restore_link.zig` (new), `app_restore.zig` | a restore pass that lost its agent link remembers held session ids | f1ac081826 (T4670) |
| `remote/agent/server_*.zig`, `remote/connection_*.zig` | file splits | T4472-T4493 |

**No code change** in the range: `renderer/Thread.zig`, `renderer/message.zig`, `renderer/gl_comp_present.zig`, `renderer/gl_comp_pool.zig`, `IpcServer.zig`, `sbs_launcher_main.zig`, `remote/agent/holder_image.zig`, `whats_new_notes.zig`, `layout_writer.zig`, `sidebar_symbol_dc.zig`. Every audit-13 citation into those files stands as written.

**Line carry** (audit-13 line -> HEAD):

- `Window.zig:2513` (the UIA root field) -> `Window.zig:2520`; `window_wndproc.zig:514-516` -> `:518-520`; `:913-914` -> `:943-946`.
- `Window.zig:3314-3327` (`placeTabs`) -> `:3325-3337` (hide at `:3335`); `window_hero.zig:809` -> `:830`.
- `window_pane_handoff.zig:155-169` (`parkPaneHidden`) -> `:183-206`; `:240-296` (`surrenderWindow`) -> `:331-440`; `:283-293` (the kept presenter) -> `:418-424`.
- `chrome_comp.zig:2033-2059` -> `:2037-2063`; `IdleTrim` `:1362` -> `:1364`; `window_divider_drag.zig:537-543` -> `:545`.
- `OpenGL.zig:120-130` -> `:118-131`; `:2011-2040` -> `:2027`; `:2439-2445` -> `:2457-2462` (`releaseCaptureObjects`); `threadExit` at `:579`.
- `renderer/generic.zig:2058` -> `:2061`; `:1600-1606` and `:1650` unchanged.
- `PaneDesk.zig:555-560`, `:1344` -> `:562-565`, `:1348-1349`.
- `ViewerPane.zig:7776-7797` (`restartBrowser`) -> `:7713-7733`.
- `Surface.zig:501-503` (`fill_sheet_buf`) -> `:505`; `:6161-6165` -> `:6171-6176`; `:1628-1631` -> `:1629-1631`.
- `remote/agent/main.zig:173`, `:190` -> `:185`, `:190`.
- `remote/agent/server.zig:900-922` (`enqueueOwned`) -> `server_io.zig:45-65` (DATA-only count at `:65`).
- `app_layout_sync.zig:276-282`, `:378-390`: unchanged.

## Verdicts

Cost column: q = quoted from an earlier measurement, c = computed, i = inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| M01-M08 | fixed (audit-10 and before) | - | T3001-T3008 done | - | none |
| M09 | fixed-incomplete | `renderer/Thread.zig:300-303`, `message.zig:131-143` | files unchanged (V) | small, at close (i) | T4185, T4191 stay todo P3 |
| M10-M12 | fixed | - | T3075, T3012, T3098 done | - | none |
| M13 | fixed-incomplete | `renderer/generic.zig:1600-1606`, `:1650`; `OpenGL.zig:2027` | the idle-first early return still skips `hiddenTargetsReleased(true)` (V). T4676 adds a second, rare miss: see the note | 2 window-size buffers per pane hidden after going idle (c) | T4221 stays todo P2 |
| M14 | wrong | - | T3097 skipped(not reproduced) | - | none |
| M15, M16 | fixed | - | T3145, T3309 done | - | none |
| M17 | fixed (audit-12) | `PaneDesk.zig:366` | - | - | none |
| M18 | fixed (audit-13) | `viewer_toc_comp.zig` | file unchanged in the range | - | none |
| M19 | fixed | - | T3309 done | - | none |
| M20 | fixed (audit-13) | `ViewerPane.zig` (`glassBufLen`) | not re-read; T3310 done | - | none |
| M21 | still open | `remote/agent/main.zig:185`, `:190` | allocator choice unchanged; the range only threads a hand-off callback through `serveOne` (V) | as audit-11 (q: agent 9.3 -> 17.7 MB) | T3244 still `blocked` on T4341 (hygiene) |
| M22 | still open | `Window.zig:2520`, `window_wndproc.zig:518-520`, `:943-946` | the root is still detached only in the `WM_DESTROY` arm; `strip_uia_root` appears nowhere else (V). T4537 added child `Strip` elements for the close button; they are ordinary counted COM objects (`strip_uia_provider.zig:599-612`) | one provider per workspace that was ever asked (i) | T3869 todo P2 |
| M23 | still open (as changed in audit-13) | `gl_comp_present.zig:446-467`, `gl_comp_pool.zig:23-27` | both files unchanged (V) | devices kept = ceil(peak panes / 5) (c) | T3864 todo P2 |
| M24 | still open | `OpenGL.zig:118-131`, `:2457-2462`, called from `threadExit` (`:579`, `:605`) | lines moved only (V) | as audit-11 | T4124 todo P2 |
| **M25** | **changed: now also held by parked workspaces** | `PaneDesk.zig:562-565`, `:1348-1349`; `window_lifecycle.zig:816-823` | the glow layers and spares are still freed only in `PaneDesk.deinit`. Since T4640 a retained parked workspace does not run it at surrender, so up to 3 parked workspaces hold theirs too (V). Part of PA-M39 | as audit-12, times up to 4 (c) | T4132 todo P2: add the note |
| M26 | fixed (audit-13), and the path changed under it | `window_pane_handoff.zig:183-212`; `chrome_host_handoff.zig` | T4607 no longer tears the host down on a switch, so the leaked-device shape cannot recur there. `parkPaneHidden` still drops each pane's tree visual, before the hide when a hold is up (T4675) (V). T4624 defers a viewer page's park to the end of the 50 ms fade; every exit (fade end, early unpark, pane release, host deinit) reaches `viewer_fade_park.finish` (V) | - | T4126 is still `todo` (hygiene, second round) |
| M27 | still open | `chrome_comp.zig:2037-2063`, `:1364`; `window_divider_drag.zig:545` | logic unchanged (V) | as audit-11 | T4187 todo P3 |
| M28 | still open | `sbs_launcher_main.zig:140`, `holder_image.zig:110-121` | files unchanged | as audit-11 | T4190 todo P3 |
| M29 | still open | `remote/agent/server_io.zig:45-65` | moved by T4479; `enqueueOwned` still counts only DATA bytes (`:65`) (V) | as audit-11 | T4200 todo P3: new file |
| M30 | still open | `whats_new_notes.zig:100-101`, `:168`, `:450` | file unchanged | as audit-11 | T4214 todo P3 |
| M31 | still open | `renderer/generic.zig:2061` | moved 3 lines (V) | as audit-11 | T4234 todo P3 |
| M32 | still open | `layout_writer.zig:94`, `app_layout_sync.zig:280-282`, `:378` | unchanged (V) | as audit-11 | T4232 todo P3 |
| M33 | still open | `ViewerPane.zig:7713-7733` | `restartBrowser` still ends in `self.start` whatever the visibility (V) | as audit-11 | T4255 todo P3 |
| M34 | still open | `IpcServer.zig:534` | file unchanged (V) | as audit-12 | T4350 todo P2, third round untouched |
| M35 | still open | `Window.zig:3325-3337` (`:3335`), `window_hero.zig:830` | an inactive pane tab still gets `setVisible(false)` without `setWindowHidden(true)`; the hero line now says so in a comment (T4303) (V) | as audit-12 | T4221 (note) todo P2 |
| M36 | still open | `window_pane_handoff.zig:418-424` | unchanged; opt-in (V) | as audit-12 | T4355 todo P3 |
| M37 | still open | `apprt/win32/Surface.zig:505`, `:6171-6176`, `:1629-1631` | grow-only, one free in `deinit` (V) | 6.3 MB per glass pane at 1400x900, 41 MB at 4K (c, audit-13) | T4522 todo P2 |
| M38 | still open | `sidebar_symbol_dc.zig:18`, `:24-26` | file unchanged | about 33 KB per thread (c) | T4527 todo P3. PA-M41 adds one more thread that pays it |

Counts: 38 ids. Fixed in earlier rounds 18 (M01-M08, M10-M12, M15-M20, M26), fixed this round 0, fixed-incomplete 2 (M09, M13), wrong 1 (M14), changed 1 (M25), still open 16 (M21-M24, M27-M38).

## Notes

### PA-M13 (a second miss, rare)

`releaseHiddenTargetsNow` and `releaseIdleTargetsNow` now return false while the process-wide recovery guard is up after a GPU reset (`OpenGL.zig:1897-1899`, `:1916-1918`; 22700d46dd, T4676). The hidden release is asked once, on the hide (`generic.zig:1414`), and `releaseFrameResources` returns silently when refused (`:1548-1552`). So a pane hidden inside the guard's window (4 to 10 s after a reset, `gl_robust.RecoveryGuard`) keeps its targets until it is shown and hidden again. The pane's renderer is usually being rebuilt in that window anyway, so this is recorded here and not given an id. T4221's fix (re-ask on the next loop turn) would cover it.

### PA-M26 (path changed)

The single-window switch was rebuilt in this range (T4607, T4622, T4624, T4636, T4640, T4658, T4675). What the M26 fix relied on still holds: every pane gives back its tree visual on the park. The device is no longer torn down per switch, so the 6 MB-per-switch leak has no place to recur. The new cost is not a leak but retention, and it is PA-M39.

## Review of the commits that touched the area

| Commit | Task | Verdict |
|---|---|---|
| 2fe164b551 | T4607 | Clean. The handed host releases the leaving workspace's desk, face root and gutter visual and takes a new epoch, so every per-pane visual made on it reads as stale (`chrome_host_handoff.zig`). `stack_arrivals`, the presenter, the paint buffers and the desk-edge column are released before the host leaves (`window_lifecycle.zig:789-812`). |
| a9bfc50afc | T4636 | Bounded by `viewer_warm_park.default_keep = 3` (max 16). `evictIfCold` runs on every window after a switch (`app_workspace.zig:364`). Its memory cost is described in the task, not measured. Part of PA-M39. |
| 78ddad143c | T4640 | **A retained parked workspace keeps its whole `PaneDesk` - PA-M39.** |
| 8f9e1f0a70 | T4658 | **And each of its panes keeps a card-sized composition surface - PA-M39.** Ownership is right: `park` adds one reference each on the surface and the device; `reuse` moves the surface's to the new visual and drops the device's; `Kept.release` runs in `Surface.deinit` (`:1660`), in `evictIfCold` and on a key or device mismatch. |
| 0bdffe1f4d, d1faeac530 | T4622, T4634 | Clean. One leaving root and one effect group per host; released by `end` (timer, or the next `detachLeaving`) and by `deinit`. |
| 2cf904c8f0 | T4624 | Clean. `held` is a fixed table of 32; full, a page parks at once. A pane going away calls `release` from `releaseWebView` (`ViewerPane.zig:1213`). |
| 3ac2b5089a | T4675 | Clean. `comp_hold.holds` is a fixed table of 16 device pointers; `Host.deinit` ends its own entry (`chrome_comp.zig:3666`), so a freed device's pointer cannot stay in it. The veil's region is owned by the system once `SetWindowRgn` succeeds and deleted when it fails (`handoff_veil.zig:85-89`). |
| 35812041db | T4633 | **Restore now starts a web view for every parked workspace's front-tab viewers - PA-M40.** |
| 4adf78c2a5, 40a013ecc4, 06bb8292d5 | T4580, T4593, T4581 | Clean. At most 8 arrivals per window, each one visual reference and one effect group, released at the fade's end, at the landing, and in `releaseWindowBoundKeepHost` before the device. |
| 37bb3ae5cc | T4680 | Fixed storage: a 4,096-slot ring and a report copy, 64 KB each, in zeroed static data (c). No per-pane state; a pane is named by its HWND. |
| 22700d46dd | T4676 | No retained state. Adds the PA-M13 note above. |
| 31ed101c18 | T4511 | Removes audit-13's opt-in stale drop and its per-pane event. `resize_wake` appears nowhere at HEAD (V). |
| 6fca46a8f3 | T4566 | **A listener thread that never stops - PA-M41.** |
| 3369785e5e | T4674 | Clean. 64 pages per viewer, oldest dropped; freed in `ViewerPane.deinit` (`:1382`); the armed copy is freed by every path that ends the walk. |
| b85ed15637, 31d7ea19fe | T4687, T4677 | `HoverRun.cells` keeps its capacity between hovers, capped at 512 KB per surface and normally one line (a few KB); freed in `Surface.deinit` (`src/Surface.zig:1549`). Not filed. |
| b782f8b0b1 and the button commits | T4549-T4560 | No caches. `strip_close` keeps two side x side masks per window, rebuilt on a scale change, freed in `releaseWindowBoundKeepHost`. |
| 7b12859c02 | T4537 | Counted COM objects handed to UIA; each holds a reference on the root. |
| 52ea29d1b6, 6f33e26e09, 7cd7ec302d | T4704, T3403, T4601 | Arena-scoped, at update time only. |
| 123425b7e9, d36324a632 | T4646, T4666 | The agent's version probe caches one path and one stamp and frees the old pair first (`handoff.zig:690-714`). `persistMetaForHandoff` frees its record list on every early return (`session.zig:3555-3559`). |
| f1ac081826 | T4670 | `restore_unfinished.held` owns its keys and is freed at app exit (`app_run.zig:874`); it only grows during a restore that lost its link. |
| 1cf7bf5d95, bea53a9cc4, e672eb2c53, 9f6f23b922 | T4511 | `desk_edge_backstop` keeps one 1x128 surface and one visual per window, dropped on a host epoch change and on release. |
| the splits | T4472-T4493 | Moves. Not reviewed for behavior. |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M39 | P2 | Up to three parked workspaces now each keep a whole window's worth of desk buffers and a card-sized GPU surface per pane; nobody has measured it |
| PA-M40 | P2 | A relaunch starts a WebView2 page for every parked workspace's front-tab viewers, retained or not, undoing T3036 for single-window mode |
| PA-M41 | P3 | Once an update is staged, a raw-input listener thread runs for the rest of the process and wakes on every mouse and key event on the desktop |

### PA-M39: retained parked workspaces hold window-sized buffers (P2, regression by design)

- **Where (V):** `src/apprt/win32/window_lifecycle.zig:816-823` (the pane desk is no longer freed in `releaseWindowBoundKeepHost`); `window_pane_handoff.zig:248-260` (`evictIfCold`, the only release for a parked workspace); `viewer_warm_park.zig:28` (`default_keep = 3`); `workspace_host.zig:265-274` (`retains`); `PaneDesk.zig:425` (`desk_buf`, "kept at its largest size"), `:446` (`comp`), `:1339-1360` (`deinit`); `tree_shadow_keep.zig:67-76` (`park`).
- **Mechanism:** before this range a workspace that surrendered the shared window freed its `PaneDesk` and every pane's shadow visual and surface. Three commits now keep them for the 3 most recently shown parked workspaces, to make a switch back cheap: T4640 the desk (7-9 ms saved per switch, q), T4658 the shadow surfaces (44-65 ms, q), T4636 the viewer pages' renderer memory. `PaneDesk` holds at least two window-sized 32-bit buffers (`desk_buf` and the `comp` DIB), plus the glow layers of PA-M25, the light layer and scratch buffers at whatever size they last grew to. Each kept shadow surface is a composition surface the size of its card plus margins, and it holds a reference on the device.
- **Cost:** per retained workspace, at least 2 x w x h x 4 bytes of private memory and about w x h x 4 bytes of GPU memory summed over its cards: 10 MB + 5 MB at 1400x900, 66 MB + 33 MB at 4K (c). With the default of 3 retained: 30 MB + 15 MB, or about 200 MB + 100 MB at 4K (c). Bounded, and zero in multi-window mode or with `GHOZTTY_WORKSPACE_RETAIN=0`. T4636 states its viewer cost in words; T4640 and T4658 state none. Nothing has been measured.
- **Trigger:** single-window mode with more than one workspace, after a switch.
- **Fix in brief:** measure it first (private bytes and GPU memory after 4 switches, retain 3 against 0). Then keep only what the switch-back reads: the `comp` picture, not `desk_buf`, the glow spares or the scratch buffers (`PaneDesk` could give those back on a park and keep its memo). Consider lowering the default on a large window.
- **Risk:** low; the switch timing tests (T4643) say whether a trimmed desk still hits the memo.
- **Introduced by:** 78ddad143c (T4640), 8f9e1f0a70 (T4658), on the policy of a9bfc50afc (T4636).
- **Cross-area:** W (switch cost), V (T4644, blocked, would keep the viewer's composition container too).
- **Confidence:** high on the retention (V); the sizes are computed from the field declarations, not from a heap reading.

### PA-M40: restore starts a web view for every parked workspace (P2, regression)

- **Where (V):** `src/apprt/win32/app_restore_build.zig:695-703`; `ViewerPane.zig:5614-5621` (`payDeferredStart`), `:6950` (a controller born hidden gets the trim and the delayed suspend).
- **Code relied on:**
  ```zig
  if (window.isParked() and window.tab_count != 0) {
      var it = window.tab_trees[window.active_tab].iterator();
      while (it.next()) |entry| {
          if (entry.view.viewer()) |viewer| _ = viewer.payDeferredStart();
      }
  }
  ```
- **Mechanism:** T3036 (PA-V04) made a viewer that is rebuilt out of sight wait for its first show before it starts its browser page. T4633 pays that start at restore for every viewer in the front tab of every parked workspace, so the first switch to it shows a loaded page. It does so for all of them, not only the 3 the retention policy (PA-M39) would keep warm. Each is trimmed and suspended 30 s later, but its renderer process and controller stay.
- **Cost:** one renderer and one full page load per restored front-tab viewer in a parked workspace, at launch. T3036 put a never-shown viewer at 50-150 MB (q, itself an estimate). Ten workspaces with one viewer each is ten renderers at launch where audit-13's code started one (c for the count).
- **Trigger:** relaunch in single-window mode with saved workspaces that have a viewer in their front tab.
- **Fix in brief:** prepare only the workspaces the retention policy would keep (`workspaces.retains(window, viewer_warm_park.keep())`), and let the rest keep T3036's deferred start. Or start the others one at a time when the app is idle.
- **Risk:** the first switch to an unprepared workspace shows a page load, which is what T4633 set out to remove; the retained set covers the likely targets.
- **Introduced by:** 35812041db (T4633).
- **Cross-area:** V (launch cost; T4665 tracks a switch while the controller is still starting).
- **Confidence:** high on the code (V); the per-page memory is quoted from an estimate.

### PA-M41: the update idle check leaves a raw-input listener running (P3, regression)

- **Where (V):** `src/apprt/win32/input_clock_sink.zig:69-77` (`start`: one spawn, detached, never stopped), `:111-114` (mouse and keyboard registered with `RIDEV_INPUTSINK`), `:129-132` (the message loop); started from `app_update_apply.zig:506` when auto-apply is enabled and an update is staged.
- **Mechanism:** to tell a person from a keep-awake program (T4566), the app registers a message-only window for raw mouse and keyboard input with the sink flag, which delivers every such event on the desktop whether or not the app is in front. The thread has no stop: it lasts until the process exits. The update normally restarts the app once the user is idle, but an install that keeps being put off (a recent attempt, a held file, a user who is never idle for long) keeps the listener for days.
- **Cost:** one thread (its stack, and PA-M38's 33 KB), and one wake of that thread per raw input event anywhere on the desktop: up to the mouse's report rate while the pointer moves (i). Not measured.
- **Trigger:** an update staged with auto-apply on.
- **Fix in brief:** stop the listener when nothing is staged or after a failed attempt, or only listen in the minutes before a planned install; drop the keyboard registration if only the mouse shape is tested (`onInput` classifies mouse records only).
- **Risk:** low.
- **Introduced by:** 6fca46a8f3 (T4566).
- **Cross-area:** W, C (idle CPU).
- **Confidence:** high on the lifetime (V); the wake rate is inferred.

## Measured this round and not attributed (no id)

Nothing was measured by this auditor. When baseline-14 lands, these rows bear on the area:

- idle private bytes and threads (PA-M37, PA-M38 unchanged; `gl_trace` adds about 64 KB of touched static data);
- any single-window switch phase: private bytes and GPU memory after switches (PA-M39);
- launch with restored workspaces: process count and total working set of the WebView2 children (PA-M40).

The baseline has no single-window phase with several workspaces, so PA-M39 and PA-M40 will not show unless one is added.

## Checked and found clean

- `tree_shadow_keep.zig`: reference counts on every path (park, reuse hit, reuse miss, evict, surface teardown).
- `viewer_fade_park.zig`, `pane_layer_fade.zig`: every held page is finished; the leaving root and effect are released on every exit.
- `comp_hold.zig`: fixed table; ended in `Host.deinit`.
- `chrome_host_handoff.zig`, `window_lifecycle.releaseWindowBoundKeepHost`: nothing of the leaving workspace stays on the handed host.
- `pane_arrival_comp.zig`: bounded at 8, released before the device.
- `handoff_veil.zig`, `chrome_dc.zig`: regions deleted or owned by the system; the DC helper's callers were not each checked for `ReleaseDC`.
- `gl_trace.zig`, `gl_robust.zig`: static storage only.
- `viewer_html_history.zig`, `viewer_controller_hold.zig` (Debug only), `viewer_warm_park.zig` (one env read, freed).
- `strip_close.zig`, `desk_edge_backstop.zig`, `strip_uia_provider.zig` (new `Strip` elements).
- `held_file.zig`, `portable_migrate.zig`: arenas.
- Agent: `handoff.zig` probe cache, `session.zig` `persistMetaForHandoff`.
- `app_restore_link.zig`: owned keys, freed at exit.

**Not covered:** the gtk tree and `macos/`; `scripts/` and `test/`; the `server_*.zig` and `connection_*.zig` splits beyond locating moved lines (a behavior change hidden in a move would not have been seen); the pane-stack layout files (`pane_stack_*.zig`, `window_stack_sweep.zig`: fixed arrays and short-lived allocations by the scan, not read); `chrome_button.zig`, `text_button.zig`, `settings_button.zig`, `terminal_link*.zig`, `session_link.zig`, `chooser_restore.zig`, `relay_manifest.zig`, `handoff_profile.zig`, `switch_timing.zig`, `adopt_redraw.zig`, `viewer_reveal_wait.zig`, `viewer_crash_probe.zig`, `sbs_apply_job.zig`, `update_sbs.zig` beyond the allocation scan; `frame_clock.zig` subscriptions and the new window timers (`Scrollbar.zig:542`, `window_pane_sidebar.zig:446`, `app_restore.zig:895`) for a missing kill; a closed workspace waiting in the undo stack (whether it keeps its desk and shadows until the undo expires was not traced); Debug-only allocator behavior. No leak detector, heap snapshot or baseline was run.

## Summary

| | Count | Ids |
|---|---|---|
| Fixed (earlier rounds) | 18 | M01-M08, M10-M12, M15-M20, M26 |
| Fixed this round | 0 | - |
| Fixed-incomplete | 2 | M09 (T4185, T4191), M13 (T4221) |
| Wrong | 1 | M14 (T3097) |
| Changed | 1 | M25 (now also held by retained parked workspaces; T4132) |
| Still open | 16 | M21-M24, M27-M38 |
| New | 3 | M39 (P2), M40 (P2), M41 (P3) |

- No PA-M task closed in this range. The range was spent on the single-window switch, and every one of its speed-ups is a retention: the host, the desk, the shadows, the viewer pages. None of it leaks; none of it has a measured memory cost.
- Two retained-memory regressions, both deliberate trades for switch time: PA-M39 (up to 3 parked workspaces each hold a window's worth of buffers) and PA-M40 (every parked workspace's viewers start at launch).
- Audit-13's two new findings (PA-M37, T4522; PA-M38, T4527) and its raised PA-M23 (T3864) are untouched. PA-M34 (T4350) is untouched for a third round.
- Sixteen ids are open; eleven have been open four rounds or more.

**Suggested filing**

- New task, P2: PA-M39 - measure what the retained set holds (retain 3 against 0) and trim the parked `PaneDesk` to its composed picture.
- New task, P2: PA-M40 - prepare only the retained workspaces' viewers at restore.
- New task, P3: PA-M41 - stop the raw-input listener when no install is pending.
- T4132 (PA-M25): note that a retained parked workspace now holds the glow layers too.
- T4221 (PA-M13): note the recovery-guard miss.
- Close T4126 (PA-M26) against 2a6024b038 and ac597a0ad9; T4607 removed the per-switch teardown it describes.

**Task hygiene**

- T4126 is `todo` with `commits: []` for a second round; fixed under T4425 and T4368.
- T4636 and T4622 are `done` with `commits: []` (their commits are a9bfc50afc and 0bdffe1f4d).
- T4634 and T4389 are `skipped` with `commits: []` though d1faeac530 and 5a5d04b9b3 landed under them; T4643 and T4657 are `blocked` with commits on the branch (d873099754, 435f98da1a) and list none.
- T4506 still lists 8742edb6f0 only (3a40a42a69 and 98a7284c34 are also its). T3274 (`done`, `commits: []`) and T2990 (`"pending"` in `commits:`) are unchanged since audit-12.
- T3244 (PA-M21) is still `blocked` on T4341 (C: free space, `seat: linux`): a box condition, not a code dependency. Third round.
- T4200 (PA-M29) cites `server.zig:900-922`; the code is now `server_io.zig:45-65`. T3869, T4187, T4124, T4132 and T4190 keep the stale cites audit-13 listed.
- T4640 and T4658 record the time they save and no memory cost; T4636's is in words only.

The next free id is PA-M42.
