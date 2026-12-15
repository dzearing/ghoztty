# Audit-12, area M: memory and leaks (T4259)

- **Area:** M - memory and leaks, whole app and agent, Windows build
- **Date:** 2026-12-14
- **Audit:** audit-12 (T4259, umbrella T2957)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75)
- **Input:** `audit-11/M-findings.md`, `audit-11.md`, the task files for every PA-M id, and `git log 8d6825ed75..b48f1993f2` (259 commits; 75 files under `src/`, +10,111/-393)

Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured. Every number below is quoted from an earlier measurement (q), computed from the code (c) or inferred (i), and says which. (V) marks a claim whose code was read at HEAD; (I) marks one inferred from a diff or a search.

## Method

1. Listed the range and read, in full, the diff of every commit that touches allocation, ownership or a retained resource in `src/` (the gtk tree excluded): the ten area fixes and the pane-header / pane-tab / move-undo / viewer-title feature train (see the review table).
2. For every PA-M id that is not closed, re-read at least one cited line at HEAD and corrected the line numbers. Status comes from the task front matter, not from the audit-11 text.
3. For every fix commit: is the fix whole, what did it leave, what does it now cost.
4. New findings come only from code changed since 8d6825ed75, or from what a fix left behind. They start at PA-M34.

## What moved since audit-11

| File | Change | Commit (task) |
|---|---|---|
| `src/apprt/win32/PaneDesk.zig` | glow buffers keep their capacity between hover steps (`growList` `:366`), released when the desk changes size (`fitGlowBuffers` `:3498`) | 5ea62d900e (T3150) |
| `src/apprt/win32/IpcServer.zig`, `ipc_pipe_io.zig` | 16 blocked listener threads become one overlapped acceptor; **each connection is served on a newly created, detached thread** (`:534-535`) | 76ab4c24e2 (T3152) |
| `src/remote/agent/mux.zig` | the pump's re-encode buffer and a drained lane fifo give back anything over 256 KiB (`:154`, `:206`) | 69b74ae581 (T3158) |
| `src/remote/agent/server.zig`, `session.zig` | ATTACH snapshot and reboot history are serialized outside the store lock under an `emu_busy` borrow | 0cde7481bb (T3165), c7f669de8d (T3166) |
| `src/apprt/win32/ipc_remote_dial.zig`, `relay_account.zig` | the relay token is renewed on the dial worker; the job owns the token | 8b98f0d037 (T3167) |
| `src/apprt/win32/Window.zig`, `WindowPresenter.zig` | a parked workspace keeps its window presenter (`Window.zig:8733-8742`); opt-in path only | ae4a8c7b31 (T3195) |
| `src/termio/Remote.zig` | drain slice 1 KiB -> 4 KiB, on the stack (`:2314`) | e7edde8cb2 (T3228) |
| `src/renderer/Thread.zig` | wake flag cleared in `renderCallback`; no memory, +10 lines after `:831` | 0c8c9ee8ec (T3298) |
| `src/apprt/win32/Window.zig`, `pane_tabs.zig`, `pane_header_*.zig`, `header_drop_slot.zig`, `vacated_headers.zig` | pane headers, pane tabs, header menu, header drop slot (about +3,700 lines in Window.zig) | 842fe0eb92 (T4273) .. 8b47a9c2db (T4320) |
| `src/apprt/win32/MoveUndo.zig` (new), `CloseUndo.zig`, `close_undo.zig` | a pane drag is an undoable step | f9e01d73f5 (T4317), 77a388c73b (T4321), c364f39dff (T4322) |
| `src/apprt/win32/ViewerPane.zig`, `gdiplus_decode.zig` | page title and favicon in the header; drag fade; parked-viewer scale | 9250a42d7f (T4275), d4305525b7/f19d7744c7 (T4074), e9e264320b (T3218) |
| `src/apprt/win32/viewer_comp.zig` | the composition-hosted viewer page is the default | 94d7e0508e (T4081) |
| `src/apprt/win32/chrome_comp.zig`, `commit_coherence.zig` (new) | dragged-gutter visual (knob off), commit oracle (fixed tables) | fe3175c1ce (T4294), 3e8433f933 (T4330) |

**No code change** in the range: `viewer_toc_comp.zig`, `remote/agent/main.zig`, `gl_comp_present.zig`, `OpenGL.zig`, `sbs_launcher_main.zig`, `holder_image.zig`, `whats_new_notes.zig`, `layout_writer.zig`, `renderer/message.zig`, `gl_window_presenter.zig`. Every audit-11 citation into those files stands as written (spot-read: (V) for each).

**Line carry** (audit-11 line -> HEAD):

- `Window.zig`: `:1282` -> `:1341`; `:8123-8180` -> `:8690-8745`; `:18919` -> `:20976`; `:25936` -> `:28322-28323`; `:26311` -> `:28705-28708`.
- `ViewerPane.zig`: `:870` -> `:904`; `:5624-5658` -> `:5642-5679`; `:7495-7498` -> `:7608`; `:7505` -> `:7618`; `:7614-7636` -> `:7727-7748`; `:8539-8546` -> `:8786-8798`.
- `PaneDesk.zig`: `:527-532` -> `:555-560`; `:1314` -> `:1334`; `:3110` -> `:3138`.
- `Surface.zig`: `:3287-3308` -> `:3322-3343`.
- `chrome_comp.zig`: `:1794-1840` -> `:1816-1855`.
- `remote/agent/server.zig`: `:889-911` -> `:900-922`.
- `renderer/Thread.zig`: `:955-958` -> `:965-968` (I: +10 from the T3298 hunk); `:300-303` unchanged.
- `renderer/generic.zig`: unchanged (`:1600-1606`, `:1650`, `:2058`).
- `App.zig`: `:3468-3473` unchanged.

## Verdicts

Cost column: q = quoted from an earlier measurement, c = computed, i = inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| M01-M08 | fixed (audit-10 and before) | - | T3001-T3008 done | - | none |
| M09 | fixed-incomplete | `renderer/Thread.zig:300-303`, `message.zig:131-143` | unchanged; `destroyMailbox` still frees only what is queued at teardown (V) | small, at close (i) | T4185, T4191 stay todo P3 |
| M10-M12 | fixed | - | T3075, T3012, T3098 done | - | none |
| M13 | fixed-incomplete | `renderer/generic.zig:1600-1606`, `:1650`; `OpenGL.zig:1979-2002` | the idle-first early return still skips `hiddenTargetsReleased(true)` (V) | 2 window-size buffers per pane hidden after going idle (c) | T4221 stays todo P2; PA-M35 widens it |
| M14 | wrong | - | T3097 skipped(not reproduced) | - | none |
| M15, M16 | fixed | - | T3145, T3309 done | - | none |
| **M17** | **fixed this round** | `PaneDesk.zig:366`, `:3006`, `:3058`, `:3071`, `:3138`, `:3498-3502`, `:3528` | 5ea62d900e; T3150 done | was a free + fresh commit of up to 2 x the glow area per hover step (c) | none; see the review |
| M18 | still open | `viewer_toc_comp.zig:170-185` | file unchanged (V) | as audit-11 | T3308 todo P2 |
| M19 | fixed | - | T3309 done | - | none |
| M20 | still open | `ViewerPane.zig:904`, `:8786-8798` | `glassPixels` still grows and never shrinks while the pane is shown; released at `:1159`, `:4879`, `:5351` only (V) | one window-size u32 buffer + 25% per glass viewer (c) | T3310 todo P2 |
| M21 | still open | `remote/agent/main.zig:172`, `:189` | file unchanged (V) | as audit-11 | T3244 now blocked on T4341 (see hygiene) |
| M22 | still open | `Window.zig:1341`, `:28322-28323`, `:28705-28708`, `:8690-8745` | the UIA root is detached only on WM_DESTROY; `surrenderWindow` does not touch it (V) | one provider per workspace that was ever asked (i) | T3869 todo P2 |
| M23 | still open | `gl_comp_present.zig:430-438` | file unchanged (V) | as audit-11 | T3864 todo P3 |
| M24 | still open | `OpenGL.zig:119-129`, `:2270-2281`, `:2406-2412`; `Surface.zig:3322-3343` | OpenGL.zig unchanged; Surface side moved +35 only (V) | as audit-11 | T4124 todo P2 |
| M25 | still open | `PaneDesk.zig:555-560`, `:1334-1344` | `glow_keep` still two kept layers until the desk is destroyed; T3150 now also keeps `glow_px`/`glow_spare` between size changes (V) | 2 kept layers + (new) up to 2 x one lit pane's glow area, until the next window resize (c) | T4132 todo P2: note the new retention; T4179 todo P2 |
| M26 | still open | `Window.zig:8690-8745` | the parked workspace still keeps its trees and views; T3195 adds the presenter on the opt-in path (V) | as audit-11, plus PA-M36 on the opt-in path | T4126 todo P2 |
| M27 | still open | `chrome_comp.zig:1816-1855`, `Window.zig:20976-20982` | idle trim logic unchanged apart from the oracle call (V) | as audit-11 | T4187 todo P3 |
| M28 | still open | `sbs_launcher_main.zig:140`, `holder_image.zig:110-121` | files unchanged (V) | as audit-11 | T4190 todo P3 |
| M29 | still open | `remote/agent/server.zig:900-922` | `enqueueOwned` still counts only DATA bytes (`:920`); the control lane is unbounded (V). T3165 moved the snapshot build off the lock, not onto a bound | as audit-11 | T4200 todo P3 |
| M30 | still open | `whats_new_notes.zig:100-101`, `:168-171` | file unchanged (V) | as audit-11 | T4214 todo P3 |
| M31 | still open | `renderer/generic.zig:2058`, `Thread.zig:965-968` | trim still runs only from a frame (V at generic.zig; I at Thread.zig) | as audit-11 | T4234 todo P3 |
| M32 | still open | `layout_writer.zig:94`, `App.zig:3468-3473` | unchanged (V) | as audit-11 | T4232 todo P3 |
| M33 | still open | `ViewerPane.zig:7727-7748`, `:7618`, `:7608` | `restartBrowser` still calls `self.start` whatever the visibility; the T3146 gate still guards only the page reload (V) | as audit-11 | T4255 todo P3 (filed this round) |

Counts: 33 ids. Fixed 17 (M01-M08, M10-M12, M15-M17, M19; one of them this round), fixed-incomplete 2 (M09, M13), wrong 1 (M14), still open 13 (M18, M20-M33 less M19). None changed in kind.

### PA-M17 (fixed this round)

`growList` (`PaneDesk.zig:366-368`) is `list.resize` with no shrink, used at the four glow sites (`:3006`, `:3058`, `:3071`, `:3138`) where `fitList` used to free and re-commit a pane-sized buffer on every hover step. `fitGlowBuffers` (`:3498-3502`) drops `glow_px` and `glow_spare` and fits the two kept layers when `ensureDesk` runs with `fit` true (`:3528`), that is whenever the desk is rebuilt outside a drag. (V) The churn is gone.

What it left: `ensureDesk` returns early when the size, theme and fade are unchanged (`:3505-3509`), so `glow_px` (up to 2 x the lit pane's area, `:3138`) and `glow_spare` stay committed from the last hover until the window next changes size, where audit-11's code released them at the next smaller build. Bounded by one window's pixels x 3 x 4 bytes (c: about 15 MB at 1400x900 with one full-window pane, usually far less). This is the same retention PA-M25 already names for `glow_keep`; note it on T4132 rather than file it.

### PA-M13 (fixed-incomplete, wider this round)

Code unchanged. PA-M35 below is a second route to the same kept buffers that T4221's fix as written would not reach.

## Review of the commits that touched the area

| Commit | Task | Verdict |
|---|---|---|
| 5ea62d900e | T3150 | Full fix of PA-M17. Leaves the scratch buffers until the next size change (above). |
| 76ab4c24e2 | T3152 | Fixes what it set out to (16 parked threads, idle 95 -> 80 threads q). **New cost: one OS thread created and exited per IPC request** - PA-M34. Events (16 + wake) are closed in `closeHandles`. |
| 69b74ae581 | T3158 | Clean. Both buffers return to under 256 KiB after a burst (`mux.zig:154`, `:206`). The fifo stays unbounded by design (`:164-167`). |
| 0cde7481bb | T3165 | Clean. Snapshot freed by `defer`; `freeUnlinked` waits out the borrow. PA-M29 untouched. |
| c7f669de8d | T3166 | Clean. History buffer freed by `defer`. |
| 8b98f0d037 | T3167 | Clean. The job frees the fallback token when it takes the renewed one; resolve uses an arena and one dupe. |
| ae4a8c7b31 | T3195 | Correct for its bug. New retention on the opt-in presenter path - PA-M36. |
| e7edde8cb2 | T3228 | No heap. 4 KiB on the IO thread's stack. |
| 0c8c9ee8ec | T3298 | No memory effect. |
| f039770139 | T3274 | Clean. The input-desktop handle is closed by `defer` (`win32.zig:2899-2902`). (T3274's `commits:` field is empty - hygiene.) |
| e9e264320b | T3218 | No retained state. |
| 842fe0eb92, f93251dd23, 622b6134a1, 8a527a6414, 3da3457b81, 9433824e12, e87ad5da6e, 7b54c883ae, 8b47a9c2db | T4273-T4320 | Headers, menu and drop slot are GDI paint with paired create/delete, fixed arrays and timers in `window_timer_ids`. `dashed_well_dc.paint` allocates and frees 2n bytes per paint (`:35-36`), only while a slot animates. Nothing retained found. |
| bcac188316, ed7fd94b0b | T4303, T4304 | Trees are cloned, swapped and the old one deinit'd on every path read (`pane_tabs.tab`, `untab`). A tab behind another keeps its swap chain - PA-M35. |
| f9e01d73f5, 77a388c73b, c364f39dff | T4317, T4321, T4322 | `MoveUndo.Record` owns shape, name, stack and marks; every path (begin errdefer, commit, apply, finalize, dropRedo, closeAgain, finalizeWindow) frees it; entries expire by deadline. Clean. |
| 9250a42d7f | T4275 | Favicon DIB (one small GDI bitmap per live-page viewer) freed on replace, mode change and teardown; the completion handler is one-shot and released. Clean. |
| 94d7e0508e | T4081 | Default flip only. The page, band and cards visuals are dropped in `dropCompPage` (`ViewerPane.zig:6786-6828`), called from `releaseWebView` (`:1201`). No new retention found by reading; unmeasured (see below). |
| fe3175c1ce, 3e8433f933 | T4294, T4330 | Gutter visual released in `gutterHide` and host teardown; knob off. Oracle uses fixed tables (24 pairs). Clean. |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M34 | P2 | Every IPC request is served on a newly created thread; on the NVIDIA driver each strands about 64 KB for the life of the process |
| PA-M35 | P3 | A pane tab behind another never takes the hidden release, so it keeps its swap chain's window-sized buffers for as long as it stays behind |
| PA-M36 | P3 | Under `GHOZTTY_WINDOW_PRESENTER`, every parked workspace now keeps a live presenter (thread, GL context, child window) |

### PA-M34: one OS thread per IPC request (P2)

- **Where (V):** `src/apprt/win32/IpcServer.zig:522-540` (`dispatch`), `:534-535`.
- **Code relied on:**
  ```zig
  if (std.Thread.spawn(thread_stack.config, serveWorker, .{ self, idx })) |thread| {
      thread.detach();
  ```
- **Mechanism:** before T3152 the server held 16 long-lived listener threads, created once. Now the acceptor creates a thread for each connected client and the thread exits after one request. T2644 established that with `nvoglv64` loaded and a GL context alive, each thread the process creates costs about 64 KB that the driver never returns (`worker_pool.zig:3-5`). The app has a GL context whenever a terminal pane exists. This is the same class T2990, T3008 and T3122 cured with `reusable_thread.Pool`.
- **Cost:** 64 KB per request (q, T2644), so 1,000 requests is about 64 MB and it never comes back (c). Requests are the fork's main use: status and banner hooks fire `+set-state` / `+set-banner` several times per agent turn per pane, plus `+list`, `+read`, `+send-keys`. NVIDIA only; not measured on this path (i). Thread create/exit per request is also a small CPU cost on every driver.
- **Trigger:** any CLI verb against a running app with a terminal pane.
- **Fix in brief:** serve on a parked pool: a module-level `reusable_thread.Pool` (as `activity_pool.zig` does) with `spawn(...).detach()` and a small `max_idle` (4 is enough; 16 is the instance cap). Idle then parks a few threads instead of 16, and a burst reuses them. Keep the serve-on-acceptor fallback. Add IPC requests to `scripts/idle-thread-growth.ps1` or a thread-creation count test (`pool.created` after N requests).
- **Risk:** low; the pool's `detach` already exists for this use (T3008). `listeners_live` accounting must still drop as the job's last act.
- **Introduced by:** 76ab4c24e2 (T3152).
- **Cross-area:** W (threads), I (IPC latency: a parked thread starts faster than a new one).
- **Confidence:** high on the mechanism (V); medium on the size, which rests on T2644's figure and is not re-measured here. P1 if a measurement confirms the per-request growth at hook rates.

### PA-M35: a pane tab behind another keeps its swap chain (P3)

- **Where (V):** `src/apprt/win32/Window.zig:15925-15938` (`placeTabs`, `view.setVisible(false)` at `:15935`), `:9932` (`if (pane_tabs.isInactive(entry.view)) entry.view.setVisible(false) else entry.view.hideReleasing();`); `PaneView.zig:363-372`; `OpenGL.zig:1851`, `:1994`, `:2002`.
- **Mechanism:** the swap-chain shrink and the presenter's spare slot are released only when the surface reports `windowHidden()` (`OpenGL.zig:1851`, `:1994`), which is set only by `PaneView.hideReleasing` / `setWindowHidden`. A stashed pane and a background window tab go through `hideReleasing`; an inactive pane tab deliberately does not ("it keeps its renderer, so the switch shows a frame at once"). Its renderer gets `setVisible(false)` -> `releaseFrameResources(.hidden)`, which frees the frames, but `hiddenTargetsReleased(true)` then finds `windowHidden()` false and keeps the swap chain at full size.
- **Cost:** the PA-M13 quantity per hidden tab: about 2 x w x h x 4 bytes, 10 MB at 1400x900 and 66 MB at 4K (c), for as long as the tab stays behind. Up to 63 hidden tabs per group (`pane_tabs.max_tabs` = 64). Unmeasured (i); how much of it is committed GPU memory versus address space depends on the driver.
- **Trigger:** drop a pane on another pane's header (T4303) and leave it behind.
- **Fix in brief:** give an inactive tab the hidden release after a delay (for example when its 3 s idle release fires, or N seconds after it went behind), by setting `window_hidden` then and clearing it on activate; the first frame back already redraws in full after an idle release. Or record on T4221 that its fix must cover a pane whose `window_hidden` is never set.
- **Risk:** the first frame after a switch to a long-hidden tab pays a swap-chain resize; T4303's "shows a frame at once" must be re-checked.
- **Introduced by:** bcac188316 (T4303).
- **Cross-area:** R (first frame on tab switch).
- **Confidence:** high on the path (V); the cost is computed, not measured.

### PA-M36: a parked workspace keeps its window presenter, opt-in path (P3)

- **Where (V):** `src/apprt/win32/Window.zig:8733-8742` (`surrenderWindow` keeps `self.presenter` across `releaseWindowBound` and re-parents it to the park host), `:9985-9998` (a workspace born parked creates one), `WindowPresenter.zig:624-632`; knob `gl_window_presenter.zig:25-31` (off by default).
- **Mechanism:** before T3195 `releaseWindowBound` (`:3065-3068`) destroyed the presenter on surrender. Now each parked workspace holds its presenter until the workspace is destroyed: one thread, one GL context in the panes' share group, one child window, and whatever slot textures the panes have not released.
- **Cost:** per parked workspace, one thread stack reservation and one GL context (i: a few MB of driver memory each; not measured). Zero on the default path.
- **Trigger:** `GHOZTTY_WINDOW_PRESENTER=1` with single-window mode and more than one workspace.
- **Fix in brief:** nothing now. Before T2610 step 5 makes the presenter the default, either park the presenter's thread and drop its slot textures while its workspace is parked, or re-link panes to one presenter per window. Note it on T4126 (PA-M26) and on T2610.
- **Risk:** none while opt-in.
- **Introduced by:** ae4a8c7b31 (T3195).
- **Confidence:** high on the retention (V); low on the size.

## Measured this round and not attributed (no id)

Nothing was measured by this auditor. baseline-12 is taken separately; when it lands, two things in it bear on this area and should be read against the above:

- the viewer open/close residue (T4179), now on the composition-hosted page by default (T4081) - a shift there is that flip, not a new leak, until shown otherwise;
- private bytes over a run that drives many CLI requests on the NVIDIA box, which is where PA-M34 would show.

## Checked and found clean

- `MoveUndo.zig` (all 624 lines), `CloseUndo.zig` and `close_undo.zig` changes: no path leaves a record, a saved stack or a name unfreed; redo and expiry both deinit.
- `pane_tabs.tab` / `untab`: every intermediate tree is deinit'd, including on error.
- `ViewerPane.zig` favicon and title: DIB, GDI+ images and the COM handler are released on every exit read.
- `commit_coherence.zig`: fixed arrays, one env read freed by `defer` (`:243-247`); `viewer_comp.enabled` / `dragFadeEnabled` likewise.
- `chrome_comp.zig` gutter visual: surface replaced with release on resize, freed in `gutterHide` and in host teardown.
- `strip_label_memo`, `vacated_headers`, `header_drop_slot`, `pane_header_tabs`, `pane_header_menu`, `pane_minimize`, `pane_stack_slide`: no allocation.
- `BannerOverlay` under a header (T4274): the hidden overlay is kept, not rebuilt; nothing new allocated.
- Agent: `emu_busy` borrows (T3165, T3166) free their buffers by `defer` and block `freeUnlinked` until done.
- `win32.zig` `queryOnInputDesktop`: desktop handle closed each call.

**Not covered:** the gtk tree and `macos/`; `scripts/` and `test/` changes (T3302, T3242 baseline tooling); `IpcHandlers.zig`, `ipc_list.zig`, `PaneSidebar.zig`, `session_layout.zig` and `Config.zig` hunks were skimmed for allocation sites only, not traced; 2089ce385e (T3265) agent hunks beyond the store-lock paths; Debug-only allocator behavior. No leak detector or heap snapshot was run.

## Summary

| | Count | Ids |
|---|---|---|
| Fixed (earlier rounds) | 16 | M01-M08, M10-M12, M15, M16, M19 |
| Fixed this round | 1 | M17 (5ea62d900e, T3150) |
| Fixed-incomplete | 2 | M09 (T4185, T4191), M13 (T4221) |
| Wrong | 1 | M14 (T3097) |
| Still open | 13 | M18, M20-M33 |
| New | 3 | M34 (P2), M35 (P3), M36 (P3) |

- The one fix this round is whole. Its only residue folds into PA-M25.
- The round's real regression is PA-M34: a thread-count fix (T3152) reintroduced per-event thread creation, the pattern T2644 priced and three earlier tasks removed.
- The pane-tab feature added a second way to hold a hidden pane's swap chain (PA-M35) next to PA-M13's.
- No open id moved in kind; only line numbers did. Thirteen ids have now been open for two or more rounds, ten of them P3.

**Suggested filing**

- New task, P2: PA-M34 - serve IPC connections on a parked pool; test counts threads created across N requests. Raise to P1 if baseline-12 or a targeted run shows the growth.
- New task, P3: PA-M35 - an inactive pane tab takes the hidden release after a delay (or fold into T4221 with an explicit note and test case).
- Note on T4126 and T2610: PA-M36, to settle before the window presenter becomes the default.
- Note on T4132: T3150's `growList` keeps `glow_px` / `glow_spare` until the next desk size change.
- Hygiene: T3244 (PA-M21) is `blocked` on T4341 (C: free space), a box condition rather than a code dependency - it should go back to `todo` so it is not parked. T3274 is `done` with an empty `commits:` (the fix is f039770139). T2990 still lists `"pending"` in `commits:`. T3152 closed without weighing T2644's rule. Of the open-id tasks, only T4221 and T4255 carry an audit-11 note; the rest have no per-round log line, which is acceptable but makes "re-confirmed at audit-N" invisible in the tracker.

The next free id is PA-M37.
