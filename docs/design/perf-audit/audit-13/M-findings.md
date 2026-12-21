# Audit-13, area M: memory and leaks (T4356)

- **Area:** M - memory and leaks, whole app and agent, Windows build
- **Date:** 2026-12-21
- **Audit:** audit-13 (T4356, umbrella T2957)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2)
- **Input:** `audit-12/M-findings.md`, `audit-12.md`, the task files for every PA-M id, and `git log b48f1993f2..4f4797eecd` (393 commits; 128 touch `src/` outside the gtk tree)

Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured. Every number below is quoted from an earlier measurement (q), computed from the code (c) or inferred (i), and says which. (V) marks a claim whose code was read at HEAD; (I) marks one inferred from a diff or a search.

## Method

1. Listed the range. About 75 of the 128 `src/` commits are the file splits (`Window.zig`, `App.zig`, `PaneSidebar.zig`, `remote/connection.zig` into about 90 smaller files, T3448-T3494, T4433-T4471). Those were treated as moves: not diffed line by line, only used to find where each cited line went.
2. Read, in full, the diff of every other commit that touches allocation, ownership or a retained resource (the review table below).
3. For every PA-M id that is not closed, re-read at least one cited line at HEAD and corrected the file and line. Status comes from the task front matter.
4. For every fix commit: is the fix whole, what did it leave, what does it now cost.
5. New findings come only from code changed since b48f1993f2. They start at PA-M37.

## What moved since audit-12

| File | Change | Commit (task) |
|---|---|---|
| `src/apprt/win32/viewer_toc_comp.zig` | the contents card's host commits after it releases its layers, and logs the device's leftover count (`:176-197`) | 52fc543c51 (T3308) |
| `src/apprt/win32/ViewerPane.zig` | the glass buffer is freed on hide (`:1561`) and shrinks past 1.5x the client (`glassBufLen`, `:8834-8858`) | 9bd82b5dfa (T3310) |
| `src/apprt/win32/window_pane_handoff.zig`, `Surface.zig`, `ViewerPane.zig`, `window_layout.zig` | a parking pane gives back its tree visual and a viewer its composition page while the chrome host is still up (`parkPaneHidden` `:155-169`, `parkCompPage` `ViewerPane.zig:6340`) | 2a6024b038 (T4425) |
| `src/apprt/win32/chrome_comp.zig`, `Surface.zig`, `ViewerPane.zig` | a chrome host is told apart by a process-wide `epoch`, not its rebuild count | ac597a0ad9 (T4368) |
| `src/apprt/win32/window_pane_handoff.zig` | the window-sized paint buffers travel with the shared window on a workspace switch (`giveBuffers` `:189`, `takeBuffers` `:212`) | 1d44b1b1ae (T3304) |
| `src/apprt/win32/worker_handoff.zig` (new), `ViewerDocumentRead.zig`, `ViewerImageDecode.zig`, `ViewerResourceServe.zig` | a closing viewer no longer joins a read still out; the worker frees the job | 425e1efb46 (T3311) |
| `src/renderer/gl_comp_pool.zig` (new), `gl_comp_present.zig` | each pooled D3D11 device takes 5 GL interop opens (was the driver's 15); the pool holds 24 devices (was 8) | 3a40a42a69, 8742edb6f0 (T4506) |
| `src/apprt/win32/gl_pixel_format.zig` | one driver call picks a pane's pixel format | 98a7284c34 (T4506) |
| `src/apprt/win32/Surface.zig`, `resize_paint.zig` | a glass pane's erase and strip fills paint the sheet, from a new kept buffer `fill_sheet_buf` (`:503`, `:6147-6180`) | 54914474b6 (T4366) |
| `src/apprt/win32/sidebar_symbol_dc.zig`, `chrome_comp.zig` | a per-thread cache of 8 symbol masks (`:24-26`); overlay erase bounded to its ink | 0170a22738 (T4388) |
| `src/apprt/win32/pane_floor.zig` (new), `Surface.zig` | each tree terminal gets a DComp target and visual of its own on a window with no redirection surface | 456b034c2e (T4436) |
| `src/renderer/comp_stale_drop.zig` (new), `OpenGL.zig`, `Surface.zig` | opt-in early drop of a stale frame; one event handle per pane when on | f7c2217d3b (T4511) |
| `src/renderer/wake_coalesce.zig`, `src/Surface.zig`, `termio/Termio.zig` | mailbox pushes that notify instead of blocking | e48b45e551 (T4349) |
| `src/apprt/win32/hung_owner.zig` (new), `App.zig` | a launch that finds a frozen owner asks to end it | 30806e2ac4 (T4372) |
| `src/os/stderr_sink.zig` (new) | Debug stderr writes that cannot recurse | c5c7200751 (T3378) |
| `src/remote/inbound_ring.zig`, `connection.zig`, `termio/Remote.zig` | a second ATTACH of a live session is refused | 335b6b1c95 (T4373) |
| `src/remote/agent/pty_child.zig`, `pty_host.zig` | bare-shell launch, exit gate | b9e1e716dd (T3356), f596dbfc69 (T3360) |
| `src/apprt/win32/window_divider_drag.zig`, `drag_bar_backing.zig`, `gutter_bar.zig`, `paint_clip.zig` | the dragged bar and gutter as their own visual; no-redirection paint clips | bd16f8bb4d (T4440), f21a8a7f28 (T4438), 52988912eb (T4426), e8592e67d9 (T4418) |

**No code change** in the range: `renderer/Thread.zig`, `renderer/message.zig`, `renderer/generic.zig`, `PaneDesk.zig`, `IpcServer.zig`, `ipc_pipe_io.zig`, `PaneView.zig`, `WindowPresenter.zig`, `gl_window_presenter.zig`, `strip_uia_provider.zig`, `pane_tabs.zig`, `MoveUndo.zig`, `CloseUndo.zig`, `sbs_launcher_main.zig`, `remote/agent/holder_image.zig`, `whats_new_notes.zig`, `layout_writer.zig`, `remote/agent/mux.zig`, `session.zig`. Every audit-12 citation into those files stands as written (spot-read: (V) for each one cited in the table below).

**Line carry** (audit-12 line -> HEAD). `Window.zig` and `App.zig` were split, so most of these change file:

- `Window.zig:1341` (the UIA root field) -> `Window.zig:2513`; `:28322-28323` (its creation) -> `window_wndproc.zig:514-516`; `:28705-28708` (its only release) -> `window_wndproc.zig:913-914`.
- `Window.zig:8690-8745` (`surrenderWindow`) -> `window_pane_handoff.zig:240-296`; `:8733-8742` (the kept presenter) -> `window_pane_handoff.zig:283-293`; `:9985-9998` (a workspace born parked) -> `window_layout.zig:48-60`.
- `Window.zig:20976-20982` (the idle-trim timer) -> `window_divider_drag.zig:537-543`, `window_wndproc.zig:599-600`.
- `Window.zig:15925-15938` (`placeTabs`) -> `Window.zig:3314-3327` (hide at `:3324`); `:9932` -> `window_hero.zig:809`.
- `chrome_comp.zig:1816-1855` -> `:2033-2059` (`idleTrimTick`, `trimDevice`); `IdleTrim` itself at `:1362-1400`.
- `ViewerPane.zig:904` -> `:906`; `:7727-7748` (`restartBrowser`) -> `:7776-7797`; `:8786-8798` -> `:8834-8863`.
- `OpenGL.zig:119-129` -> `:120-130`; `:1851` -> `:1887`; `:1979-2002` -> `:2011-2040`; `:2270-2281`, `:2406-2412` -> `:2293-2365`, `:2439-2445`.
- `Surface.zig:3322-3343` -> `:3362-3384`.
- `remote/agent/main.zig:172`, `:189` -> `:173`, `:190`.
- `gl_comp_present.zig:430-438` -> `:446-467`; `pool_max` at `:467`.
- `App.zig:3468-3473` -> `app_layout_sync.zig:276-282` (the clear with persistence off), `:378-390` (`layoutWriter`).
- `remote/agent/server.zig:900-922`, `PaneDesk.zig` (all), `IpcServer.zig:522-540`, `renderer/Thread.zig:300-303`, `renderer/generic.zig:1600-1606`, `:1650`, `:2058`: unchanged.

## Verdicts

Cost column: q = quoted from an earlier measurement, c = computed, i = inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| M01-M08 | fixed (audit-10 and before) | - | T3001-T3008 done | - | none |
| M09 | fixed-incomplete | `renderer/Thread.zig:300-303`, `message.zig:131-143` | unchanged; `Message.deinit` still has arms for `change_config` and `pane_backdrop` only (V) | small, at close (i) | T4185, T4191 stay todo P3 |
| M10-M12 | fixed | - | T3075, T3012, T3098 done | - | none |
| M13 | fixed-incomplete | `renderer/generic.zig:1600-1606`, `:1650`; `OpenGL.zig:2011-2040` | the idle-first early return still skips `hiddenTargetsReleased(true)` (V) | 2 window-size buffers per pane hidden after going idle (c) | T4221 stays todo P2 |
| M14 | wrong | - | T3097 skipped(not reproduced) | - | none |
| M15, M16 | fixed | - | T3145, T3309 done | - | none |
| M17 | fixed (audit-12) | `PaneDesk.zig:366`, `:3498-3502` | file unchanged | - | none |
| **M18** | **fixed this round** | `viewer_toc_comp.zig:176-197` | 52fc543c51; T3308 done. Releases, then one commit, then the device; `dcomp_refs_left` logged (V) | was an inferred DComp leak per contents slide; T3308 measured it not to leak on either order (q) | none |
| M19 | fixed | - | T3309 done | - | none |
| **M20** | **fixed this round** | `ViewerPane.zig:1561`, `:8834-8858`, `:8860-8863` | 9bd82b5dfa; T3310 done. Freed on hide; shrinks once over 1.5x the client (V) | was one window-size u32 buffer + 25% per glass viewer, 41 MB after one 4K maximize (c) | none; PA-M37 is the same shape on terminals |
| M21 | still open | `remote/agent/main.zig:173`, `:190` | one import line added above; logic unchanged (V) | as audit-11 (q: agent 9.3 -> 17.7 MB) | T3244 still `blocked` on T4341 (hygiene) |
| M22 | still open | `Window.zig:2513`, `window_wndproc.zig:514-516`, `:913-914`, `window_pane_handoff.zig:240-296` | the root is created on the first `WM_GETOBJECT` and detached only in the `WM_DESTROY` arm; `strip_uia_root` appears nowhere else (V) | one provider per workspace that was ever asked (i) | T3869 todo P2: new file and lines |
| **M23** | **changed: larger, and half fixed** | `gl_comp_present.zig:446-467`, `:480-530`, `:788-813`; `gl_comp_pool.zig:23-27` | T4506 (3a40a42a69, 8742edb6f0). The refused-open half is fixed: a full device is skipped without asking the driver. The retention half grew: a device now fills at 5 panes, not 15, and still lives for the process (`:453`, `dropEntry` reached only for a removed device) (V) | devices kept = ceil(peak panes / 5), was / 15: 10 panes keep 2 (was 1), 30 keep 6 (was 2) (c). Per device: about 54 driver threads and tens of MB (q, T2968 via audit-6) | T3864 todo P3: raise to P2, drop the refused-open half, add the new arithmetic |
| M24 | still open | `OpenGL.zig:120-130`, `:2293-2365`, `:2439-2445` (called only from `threadExit`, `:615`); `Surface.zig:3362-3384` | lines moved only (V) | as audit-11 | T4124 todo P2 |
| M25 | still open | `PaneDesk.zig:555-560`, `:1344` | file unchanged (V) | as audit-12 | T4132 todo P2 |
| **M26** | **fixed this round** | `window_pane_handoff.zig:155-169`; `Surface.zig:2441-2450`, `:2849-2869`; `ViewerPane.zig:6340-6362` | leak half: 2a6024b038 (T4425). Stale-host half: ac597a0ad9 (T4368, the `epoch` compare at `Surface.zig:2448`). T4425 measured 41 of 41 teardowns at 0 references and GPU memory 86.5 -> 84.7 MB over 40 switches (q) (V) | was about 6 MB of GPU memory per workspace switch, 95 -> 361 MB over 40 (q, T4425) | T4126 is still `todo`: close it against these two commits (hygiene) |
| M27 | still open | `chrome_comp.zig:2033-2059`, `:1362-1400`; `window_divider_drag.zig:537-543` | logic unchanged (V) | as audit-11 | T4187 todo P3 |
| M28 | still open | `sbs_launcher_main.zig:140`, `remote/agent/holder_image.zig:110-121` | files unchanged (V) | as audit-11 | T4190 todo P3 |
| M29 | still open | `remote/agent/server.zig:900-922` | `enqueueOwned` still counts only DATA bytes (`:920`) (V) | as audit-11 | T4200 todo P3 |
| M30 | still open | `whats_new_notes.zig:100-101`, `:168`, `:450` | file unchanged (V) | as audit-11 | T4214 todo P3 |
| M31 | still open | `renderer/generic.zig:2058`, `Thread.zig:965-968` | files unchanged (V) | as audit-11 | T4234 todo P3 |
| M32 | still open | `layout_writer.zig:94`, `app_layout_sync.zig:276-282`, `:378-390` | moved, unchanged (V) | as audit-11 | T4232 todo P3 |
| M33 | still open | `ViewerPane.zig:7776-7797` | `restartBrowser` still ends in `self.start` whatever the visibility (V) | as audit-11 | T4255 todo P3 |
| M34 | still open | `IpcServer.zig:534-535` | file unchanged (V) | as audit-12: 64 KB per request on NVIDIA (q, T2644), unmeasured on this path | T4350 todo P2; PA-M38 adds a little to each thread |
| M35 | still open | `Window.zig:3314-3327` (`:3324`), `window_hero.zig:809`; `OpenGL.zig:1887`, `:2011-2040` | an inactive pane tab still gets `setVisible(false)` and never the hidden release (V) | as audit-12 | T4221 (note) todo P2 |
| M36 | still open | `window_pane_handoff.zig:283-293`, `window_layout.zig:48-60` | unchanged apart from the buffer hand-off line (V); opt-in | as audit-12 | T4355 todo P3 |

Counts: 36 ids. Fixed in earlier rounds 15 (M01-M08, M10-M12, M15-M17, M19), fixed this round 3 (M18, M20, M26), fixed-incomplete 2 (M09, M13), wrong 1 (M14), changed 1 (M23), still open 14 (M21, M22, M24, M25, M27-M36).

## Notes

### PA-M23 (changed)

Before T4506 a pane opened the GL interop on pooled device 0 until the driver refused (the 16th open on NVIDIA), then asked the next device. T4506 found those refusals preceded a GPU reset and a crash at about 40 windows, and capped each device at 5 opens (`gl_comp_pool.default_opens_per_device`), counted in `pool_opens` and released on pane close and context loss (`gl_comp_present.zig:1274-1277`, `:1291`). The pool went from 8 to 24 devices so it still holds 120 panes. (V)

That is the right trade for the crash. Its memory side was not weighed in T4506: a device, once made, is never released, so the high-water mark of open panes now buys three times as many permanent devices. A slot freed on a low device is reused first (`acquire` starts at 0), so the count does not creep; it is set by the peak. The baseline `cycle` phase opens 10 panes: it now ends with two devices where baseline-12 ended with one. Read a rise in that phase's "after close" threads and private bytes against this before calling it a leak.

Fix in brief: release a pooled device above index 0 when its open count returns to 0 (the count now exists, which is what the old code lacked), after a delay so a close-and-reopen does not churn it.

### PA-M26 (fixed, and what it says about this audit)

Audit-6 through audit-12 carried this as P2 with an inferred cost. Measured by T4425 it was about 6 MB of GPU memory on every workspace switch, without bound. Audit-12 called the code "unchanged" and the cost "as audit-11". The finding was right; its priority was not. An open id whose cost is only inferred, on a path a user repeats, should be measured once rather than re-confirmed by reading.

### PA-M20 (fixed)

Whole. `setVisible(false)` frees the buffer after the early return for "already in that state", which is correct: a pane that was never visible painted no sheet. A partial repaint cannot shrink the buffer (the shrink is keyed on the client size), so a caret blink does not reallocate.

## Review of the commits that touched the area

| Commit | Task | Verdict |
|---|---|---|
| 52fc543c51 | T3308 | Full fix of PA-M18's order. The context and device are released after the logged count, as before. |
| 9bd82b5dfa | T3310 | Full fix of PA-M20. Unit and on-box tests cover grow, shrink, band and hide. |
| 2a6024b038 | T4425 | Full fix of PA-M26's leak. A parked viewer's band, cards, round and page visuals are dropped with the container; `unparkCompPage` re-attaches from `resyncPaneTree` (`window_layout.zig:1080-1081`). A pane closed while parked finds nothing left to drop. |
| ac597a0ad9 | T4368 | The host `epoch` is a process-wide counter, so an adopter's fresh host can no longer compare equal to the one a pane's visual was made on. No memory of its own. |
| 1d44b1b1ae | T3304 | Clean. Five buffers move by value; the giver's fields are emptied first, so `releaseWindowBound` frees nothing twice. Both callers adopt at once (`app_workspace.zig:341-346`, `:509-510`), so a handed set cannot be dropped. |
| 425e1efb46 | T3311 | Clean. Exactly one side frees a job (`Handoff`'s swap). The WebView2 deferral and args are completed and released on the GUI thread before the pane lets go; the worker frees only memory, an HGLOBAL and a staged file. `ViewerResourceServe`'s shared state moved to a heap `Core` the orphaned worker destroys. Residue: a read of a path that never answers now keeps one pooled worker thread and its job for good, where it used to freeze the close. One per such close; not filed. |
| 3a40a42a69, 8742edb6f0 | T4506 | Reservation and release are paired on every path read (open failure, init `errdefer`, `deinit`, `abandon`). Enlarges PA-M23 (above). |
| 98a7284c34 | T4506 | No retained state. |
| 54914474b6 | T4366 | **New retained buffer per glass terminal pane - PA-M37.** |
| 0170a22738 | T4388 | The overlay change adds one rect. **The symbol mask cache is `threadlocal` - PA-M38.** |
| 456b034c2e | T4436 | A DComp target and visual per tree terminal, sharing the host's backstop surface; dropped with the tree visual (`Surface.zig:2854-2858`), which T4425 now runs before a host teardown. Small standing cost per pane (i), no leak found. |
| f7c2217d3b | T4511 | Opt-in. One event per pane, closed in `deinit` (`Surface.zig:1675`) and on a failed init (`:1085`). |
| e48b45e551 | T4349 | Clean. The only best-effort message is `reset_cursor_blink`, which owns nothing, so a dropped push leaks nothing. |
| 30806e2ac4 | T4372 | Launch-time only. The probe struct (one page), the mode string and the prompt text are not freed; the launch then exits or becomes the app, once. Process handles are closed. Not filed. |
| c5c7200751 | T3378 | Clean. Stack buffers; one `NUL` handle for the process, opened at most once. |
| 335b6b1c95 | T4373 | Clean, and closes a latent hazard: `register` used to overwrite a live channel's table entry. `ChannelInUse` returns before the deregister `errdefer` is armed, and the ring is freed by the two above it (`connection_attach.zig:178-184`). |
| b9e1e716dd, f596dbfc69 | T3356, T3360 | The replaced argv entry is freed before the swap. Atomics only otherwise. |
| bd16f8bb4d, f21a8a7f28 | T4440, T4438 | The bar's pixel buffer is freed by `defer` after the upload (`window_divider_drag.zig:972-973`). Fixed arrays otherwise. |
| 52988912eb, e8592e67d9, b3f2d2a993 | T4426, T4418, T4427 | The probe region is deleted by `defer` (`window_caption.zig:925-926`). Windows now open without a redirection surface by default: that removes a window-sized bitmap from DWM, not from this process. |
| 6acd3e23f3, ac83cada60, 82e612a04b, fb169e1613, bc86364e53, 5f74c0bf51, 6253c90a40, 2cabdec586, a1c8d94ef0, bec0f1ed30, 59dda97c50, 8685c96232, f24705e167, f4cbe70f87, 6b28707a7c, 1667fef118, 8daf1864ab, 0dc3189768, 97a0070bd2, 5e888673c6, c76c1787bb | T4384, T3973, T4385, T4229, T4383, T4389, T4419, T4392, T4510, T4430, T4441, T4442, T4409, T4420, T4294 | Timing, ordering and geometry. No allocation, handle or timer added (I: searched the added lines for every create and alloc call; none). |
| the file splits | T3448-T3494, T4433-T4471 | Moves. Not reviewed for behavior. |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M37 | P2 | Every glass terminal pane keeps a client-sized pixel buffer (x1.25) from its first-frame erase until it closes |
| PA-M38 | P3 | The sidebar symbol mask cache is thread-local, so every thread in the app carries about 33 KB for a cache only the paint thread uses |

### PA-M37: a glass terminal pane's fill buffer is client-sized and never given back (P2, regression)

- **Where (V):** `src/apprt/win32/Surface.zig:501-503` (`fill_sheet_buf`: "grow-only, freed in `deinit`"), `:6147-6180` (`paintGlassRect`; the grow at `:6161-6165`), `:1628-1631` (the only free). Callers: `app_surface_wndproc.zig:514-522` (the erase, whole client rect) and `Surface.zig:6092-6110` (`fillUncoveredStrips`). `window_desk_paint.zig:1140-1143` sets `glass_fill` "before the key check ... a pane whose renderer is not up yet still erases".
- **Code relied on:**
  ```zig
  if (self.fill_sheet_buf.len < n) {
      const next = std.heap.page_allocator.alloc(u32, n + n / 4) catch return false;
  ```
- **Mechanism:** T4366 made a pane's background fills paint the glass sheet. The strip fills during a drag are small, and a kept buffer is right for them. But the same buffer serves `WM_ERASEBKGND`, which fills the whole client while the pane has no presented frame (`resize_paint.shouldFillBackground`, `:43-49`) - by design the first erase of every new pane (T4366's ticked goal "the first-frame erase of a pane paints the same sheet"). `has_presented_frame` is only ever set true (`Surface.zig:8163`), so that whole-client fill happens once, and the buffer it sized is then held for the life of the pane with nothing but thin strips to serve. It does not shrink when the pane does and is not freed when the pane is hidden, stashed or parked.
- **Cost:** w x h x 4 x 1.25 per glass terminal pane, at the size it had when it first erased: 6.3 MB for one pane filling a 1400x900 window, 41 MB at 4K (c). Panes made by splitting keep the size they were born at, so a window split into four holds more than one window's worth. Glass is the default (`macos-pane-glass = true`, `Config.zig:3417`, with the default elevated style). How often the first erase lands with `glass_fill` already set is by design but not counted here (i). This is PA-M20's shape, on terminals, added in the same range that fixed PA-M20.
- **Trigger:** open a terminal pane on the default look.
- **Fix in brief:** free `fill_sheet_buf` when the first frame is presented (beside the `has_presented_frame` store), and cap what the strip path keeps (for example, free it when a drag ends, or reuse `ViewerPane.glassBufLen`'s shrink rule). Or paint the erase in bands through a small buffer: the sheet routine already takes a region origin.
- **Risk:** low. The strip fill must still not allocate on every tick of a drag.
- **Introduced by:** 54914474b6 (T4366).
- **Cross-area:** R (strip fills during a grow).
- **Confidence:** high on the retention (V); medium on the per-pane size, which needs one private-bytes reading of a fresh pane with `--macos-pane-glass` on and off. If baseline-13's idle private bytes rose by about 6 MB, this is the first place to look.

### PA-M38: the symbol mask cache is per thread (P3)

- **Where (V):** `src/apprt/win32/sidebar_symbol_dc.zig:18` (`max_px = 64`), `:24-26`.
- **Code relied on:**
  ```zig
  const MaskEntry = struct { sym: sidebar_symbol.Symbol, n: usize, mask: [max_px * max_px]u8 };
  threadlocal var mask_cache: [8]?MaskEntry = .{null} ** 8;
  ```
- **Mechanism:** each entry holds a fixed 4,096-byte mask whatever the symbol's real size (a 15 DIP icon at 100% needs 225 bytes), and there are 8, so the array is about 33 KB (c). It is `threadlocal`, so it sits in the executable's TLS template, and Windows allocates a copy of the whole template for every thread the process creates, used or not. Only threads that paint headers and the sidebar ever touch it. The other thread-locals in the app total a few KB (`brush_cache.zig:115-116` is the next largest at about 1.6 KB).
- **Cost:** about 33 KB of private bytes per thread (c for the size; i for the loader committing all of it). At the 80 idle threads T3152 measured (q) that is about 2.6 MB; each further pooled D3D11 device's driver threads (PA-M23) and each per-request IPC thread (PA-M34) pays it too, the latter as an allocate and free per request. The CLI and helper processes built from the same image pay it once per thread as well.
- **Trigger:** always, since T4388.
- **Fix in brief:** keep a thread-local pointer and allocate the table on first use, or size each mask to `n * n` in one small arena. If every caller is on the GUI thread, a plain `var` is enough.
- **Risk:** none.
- **Introduced by:** 0170a22738 (T4388).
- **Confidence:** high on the declaration (V); medium on the cost, which rests on how the loader commits a TLS block.

## Measured this round and not attributed (no id)

Nothing was measured by this auditor. When baseline-13 lands, three rows bear on this area:

- idle private bytes (PA-M37 would add about 6 MB for the one 1400x900 pane; PA-M38 about 2-3 MB);
- the `cycle` phase's threads, handles and private bytes after close (PA-M23: two pooled devices now, one before);
- the `viewer` phase's hidden and after-close memory (T3310 frees the glass buffer on hide, so `hidden` should fall).

## Checked and found clean

- `worker_handoff.zig` and the three viewer workers: every job has exactly one owner at every point; the leak-checked tests wait on `outstanding`.
- `window_pane_handoff.zig` buffer hand-off (T3304) and park/unpark (T4425).
- `gl_comp_pool.zig` slot accounting against `gl_comp_present.zig`'s four release sites.
- `comp_stale_drop.zig`, `pane_floor.zig`, `drag_bar_backing.zig`, `gutter_bar.zig`, `paint_clip.zig`, `pane_layer_z.zig`, `update_click.zig`, `resize_paint.zig`: fixed storage, or a buffer freed by `defer` in the function that made it. Knob reads free their string, or run once.
- `stderr_sink.zig`: no heap.
- `inbound_ring.zig` / `connection_attach.zig`: the refused second ATTACH frees its ring and table slot.
- `hung_owner.zig`: both process handles and the token are closed.
- Agent: `pty_child.zig` argv swap; no new retained state in `server.zig` (one log line).

**Not covered:** the gtk tree and `macos/`; `scripts/` and `test/`; the file-split commits beyond locating moved lines (a behavior change hidden in a move would not have been seen); `app_update_check.zig` / `update_click.zig` beyond an allocation scan; `resize_burst.zig`, `grip_frame_hold.zig`, `pane_stack_slide.zig` beyond the same scan; Debug-only allocator behavior. No leak detector, heap snapshot or baseline was run.

## Summary

| | Count | Ids |
|---|---|---|
| Fixed (earlier rounds) | 15 | M01-M08, M10-M12, M15-M17, M19 |
| Fixed this round | 3 | M18 (52fc543c51, T3308), M20 (9bd82b5dfa, T3310), M26 (2a6024b038, T4425; ac597a0ad9, T4368) |
| Fixed-incomplete | 2 | M09 (T4185, T4191), M13 (T4221) |
| Wrong | 1 | M14 (T3097) |
| Changed | 1 | M23 (larger; T3864) |
| Still open | 14 | M21, M22, M24, M25, M27-M36 |
| New | 2 | M37 (P2), M38 (P3) |

- Three fixes this round, all whole. PA-M26 turned out to be the area's one unbounded leak (6 MB per workspace switch, measured) after seven rounds at P2.
- Two regressions in retained memory, both from fixes for other things: PA-M37 (T4366 gives every glass terminal a client-sized buffer for life, the shape T3310 removed from viewers in the same range) and PA-M23's growth (T4506 makes three times as many permanent D3D11 devices for the same peak pane count).
- PA-M34 (a thread per IPC request, T4350) is untouched for a second round and PA-M38 makes each of those threads a little dearer.
- Fourteen ids are open; eleven have been open three rounds or more.

**Suggested filing**

- New task, P2: PA-M37 - free the terminal's glass fill buffer after the first presented frame and bound what the strip path keeps; test reads `fill_sheet_buf.len` after a first frame and after a hide.
- New task, P3: PA-M38 - take the symbol mask cache out of the TLS template.
- T3864 (PA-M23): raise to P2; rewrite for T4506 (the refused-open half is done; release an emptied pooled device).
- Close T4126 (PA-M26) as done by 2a6024b038 and ac597a0ad9.

**Task hygiene**

- T4126 is `todo` with `commits: []`, but its defect was fixed under T4425 and T4368; neither task names PA-M26 or T4126.
- T3864's title still describes the refused open that T4506 removed; T4506 does not mention T3864 or PA-M23. T4506's `commits:` lists 8742edb6f0 only; 3a40a42a69 and 98a7284c34 are also its.
- T3244 (PA-M21) is still `blocked` on T4341 (C: free space, `seat: linux`, `todo`): a box condition, not a code dependency. Flagged in audit-12, unchanged.
- T3274 is `done` with `commits: []` (the fix is f039770139); T2990 still lists `"pending"` in `commits:`. Both flagged in audit-12, unchanged.
- Stale cites after the `Window.zig` / `App.zig` splits: every open task that names a `Window.zig` line is now wrong in file as well as line - T3869 (PA-M22), T4126, T4187 (`Window.zig:18881-18887` is now `window_divider_drag.zig:537-543`). T4124 (`OpenGL.zig:2149-2218`), T4132 (`PaneDesk.zig:526-531`) and T4190 (`holder_image.zig:175-227`) were already stale by line.
- audit-12's own counts did not add up: it reported "Fixed 17" for a list of 15 ids (M09 and M13 were counted as fixed and again as fixed-incomplete). The table above counts each id once.

The next free id is PA-M39.
