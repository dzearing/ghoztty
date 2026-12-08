# Audit-8, area M: memory and leaks (T4194)

- **Area:** M, memory and leaks (whole app and agent, Windows build)
- **Date:** 2026-12-08
- **Audit:** audit-8, a re-audit of `../audit-7/M-findings.md`
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)
- **Input:** `../audit-7/M-findings.md` (PA-M01..PA-M28), `../audit-7.md`
  (the PA-id to task map), and the task files of every PA-M id plus T3023,
  T3024, T3026-T3031, T3047, T4187, T4190 and T4191
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, no test run, no app launch: every cost below is computed or
  inferred from the code, or quoted from a fix commit or a task file. None
  was measured this turn.

**Method.** `git log 12df5318b0..5ff1a09fa7` (25 commits, 11 of them code)
and `git diff --stat` were read. The whole `src/` diff outside `src/viewer`
(2,732 lines, 25 files) was read line by line, and `src/viewer/assets.js`
and the `viewer.js`, `viewer.html` and `diff.js` hunks after it. Each PA-M
id was then checked at HEAD by reading its cited lines; where a cited file
is not in the diff stat the lines were still re-read and the row says "file
unchanged". No verdict is taken from a commit message or a task status.

Confidence markers: **V** = read and traced at HEAD; **I** = inferred from
documented platform behavior or from a figure quoted from a task file, on
top of code that was read.

## What moved since audit-7

One PA-M task closed (T3012, PA-M12). The other ten code commits are area
I's and area V's fixes; all were read for what they keep, free or bound.

| File | Change | Commit (task) |
|---|---|---|
| `src/apprt/win32/Window.zig`, `RenameDialog.zig`, `BannerDialog.zig`, `MachineChooser.zig`, `CloseUndo.zig` | +44, +/-24, +/-22, +8, +/-12 | ec009ebdba (T3012): one `dismissDialogs` on every window teardown path. Closes PA-M12. Lines moved for PA-M01, M13, M22, M25, M26, M27 |
| `src/remote/agent/pty_child.zig` | +63 | 32957e5357 (T3030, PA-I16): an ended session closes its shell's process handle |
| `src/remote/agent/pty_holder_child.zig` | +37 | 0b1e8146f7 (T3029, PA-I15): the agent hangs up on a holder whose shell exited; also T3023's `foregroundShellPid` |
| `src/remote/agent/server.zig`, `src/remote/connection.zig` | +320, +116 | a8108bd61b (T3028, PA-I14): attach and relaunch replay go through the bounded catch-up; the app's outbound queue gets a 16 MiB bound |
| `src/remote/pipe_stream.zig` | +273 | 1be609e642 (T3026, PA-I12): one cached overlapped event per direction per pipe stream |
| `src/remote/agent/foreground.zig`, `proc.zig`, `session.zig` | +/-230, +29, +104 | bea77bb091 (T3023): one process-table query per foreground refresh |
| `src/apprt/win32/IpcServer.zig`, `ipc_session_await.zig`, `src/termio/bringup_signal.zig` (new), `Remote.zig` | +/-42, +/-8, +85, +9 | ea2d5023b6 (T3024): the IPC session wait sleeps on a futex |
| `src/apprt/win32/LocalAgent.zig`, `App.zig` | +225, +33 | 3e883d1651 (T3027): the bundled-agent `--version` probe runs on a worker thread |
| `src/viewer/assets.js` (new), `viewer.js`, `viewer.html`, `diff.js`, `src/apprt/win32/viewer_bridge.zig`, `ViewerPane.zig` (tests only), `viewer_content.zig` | +88, +/-73, +/-5, +4, +34, +159, +4 | 4d3c4b7b85 (T3047, PA-V15): the viewer template loads a vendor library on first use |

**T3030, T3031 and T3047 map to no PA-M id.** They are PA-I16, PA-I17 and
PA-V15. T3031 closed with no code this round (309f836590 is a task-file
commit): its cost had already been taken by PA-M03's fix (T3003), so PA-M03
stays as it was.

Unchanged since audit-7 (not in the diff stat): `src/renderer/*`,
`src/terminal/*`, `src/font/*`, `src/os/*`, `src/apprt/win32/Surface.zig`,
`PaneDesk.zig`, `chrome_comp.zig`, `viewer_toc_comp.zig`,
`viewer_toc_place.zig`, `sbs_launcher_main.zig`,
`src/remote/agent/holder_image.zig`, `scripts/perf-baseline.ps1`.
`ViewerPane.zig` changed only from line 9096 down (test helpers), so every
cite into it stands. `src/remote/agent/main.zig` gained two lines at 3379.

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | **Fixed** (V), as audit-7 | `src/apprt/win32/Surface.zig:3259-3279`; `src/apprt/win32/Window.zig:14482-14491` (`releaseIdleSnapshots`), called at `:14521`, `:9100`, `:9888` | Window lines moved only | - | T3001 stays done |
| PA-M02 | **Fixed**, as audit-7 | `src/apprt/win32/PaneDesk.zig:341-353`, `:3466-3526`, `:1305-1326` | file unchanged | - | T3002 stays done |
| PA-M03 | **Fixed**, as audit-7 | `src/terminal/PageList.zig:40`, `:84-87`; `page_pool.zig:140-154` | files unchanged. T3031 (PA-I17) closed this round on this fix's evidence: q, the agent's per-session emulator is ~0.4 MB | - | T3003 stays done |
| PA-M04 | **Fixed** on Windows, as audit-7 | `src/terminal/PageList.zig:53`, `:3509-3520` | files unchanged | - | T3004 stays done. Mac half T3013 still `todo` |
| PA-M05 | **Fixed**, as audit-7 | `scripts/perf-baseline.ps1:101-104`, `:784`, `:802` | file unchanged | - | T3005 stays done |
| PA-M06 | **Fixed** by 6f2b5b9d69, T3006, as audit-7 | `src/apprt/ipc/screen_tail.zig:43-62`; `core_terminal.zig:36-55`; `verbs.zig:182` | files unchanged | - | T3006 stays done |
| PA-M07 | **Fixed** by 073c924a7, T1590 (V), as audit-7 | `src/apprt/win32/App.zig:10519-10531` (the app-scoped gate) | lines moved only (+21) | - | T3007 stays done |
| PA-M08 | **Fixed** by 1ca3165c11, T3008, as audit-7 | `src/apprt/win32/DirectoryProbe.zig:158-163`; `AgentIntegration.zig:159-163`, `:175-179`, `:386-391`, `:515-520`; `src/os/reusable_thread.zig:164-177`, `:215-220` | files unchanged. T3075's class (default-stack `.{}` spawns) at HEAD: `chooser_load_conn.zig:322`, `agent_session_count.zig:116`, `crash_auto_send.zig:288`, `msi_migrate.zig:567`, `App.zig:13345` (was `:13324`), `App.zig:13925` (was `:13904`), and one new this round: `LocalAgent.zig:625` (the version probe, once per launch) | - | T3008 stays done; T3075: new App lines, add `LocalAgent.zig:625` |
| PA-M09 | **Fixed-incomplete** (V), as audit-7 | `src/renderer/Thread.zig:299-302` (`destroyMailbox` drains); `src/renderer/message.zig:131-143` (`Message.deinit`: arms for `change_config` and `pane_backdrop`, `else => {}`) | files unchanged. The two search-result messages still have no free arm (T4191, `todo`); the search thread's own mailbox and `cf_release` still do not drain (T4185, `todo`) | i: one search-result arena per pane closed with one still queued; rare | T3009 stays done; T4185, T4191 open |
| PA-M12 | **Fixed** by ec009ebdba, T3012 (V, high); complete. **Was Fixed-incomplete** | `src/apprt/win32/Window.zig:2928-2932` (`dismissDialogs`), called at `:2864` (`deinit`), `:8118` (`surrenderWindow`), `:25335` (`close`), `:25374` (`closeNow`), `:25456` (`onDestroy`); `CloseUndo.zig:322`, `:378`; `RenameDialog.zig:622`, `:629-652`; `BannerDialog.zig:547`, `:554-575`; `MachineChooser.zig:5261`, `:5311-5375` | see Fix-commit review. The drag-thread half was already fixed (4c41cac4b8): `close` stops it at `:25330-25331`, `releaseWindowBound` joins it at `:2959-2962` | was i: a dialog object, its fonts and, for the chooser, a pool lease and its subscriptions per window closed with one open | T3012 done |
| PA-M13 | **Still open** (V, high) | `src/renderer/Thread.zig:664-666` (`drawFrame` returns while hidden, before `armStorageTrim` at `:681`); `src/renderer/OpenGL.zig:1926-1939`; `src/renderer/gl_comp_present.zig:1077-1082`, `:819`; `src/apprt/win32/Window.zig:8084-8092` (`parkPaneHidden`), `:8154` | renderer files unchanged; Window lines moved (+16, +14) | c: 2 x w x h x 4 per hidden pane: ~10 MB at 1400x900, ~66 MB full-window at 4K | T3096 (`todo`): new Window lines |
| PA-M14 | **Still open** (V for the code, I for the mechanism) | `src/renderer/gl_comp_present.zig:1250-1276` (`releaseCom`), `:1077-1099` | file unchanged: a commit before the DComp device goes (`:1264-1267`), still no `Flush` or `ClearState` on the context released at `:1274` | i: not measured in the idle case | T3097 (`todo`) |
| PA-M15 | **Still open** (V), as audit-7 | `src/renderer/opengl/buffer.zig:11`, `:41`, `:85-90`, `:116`, `:146`; `src/renderer/upload_diff.zig:46-55` | files unchanged | as audit-3 | T3098 (`todo`) |
| PA-M16 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:5102-5116` (`releaseSnapshot`: `exact_want` cleared at `:5108`, the in-flight return at `:5110`); `:5017-5071` (the fit check at `:5049` is skipped once `exact_want` is null; the DIB is committed at `:5065-5069`) | lines unchanged | c: w x h x 4 per viewer this happens to: ~5 MB at 1400x900, ~33 MB at 4K | T3145 (`todo`) |
| PA-M17 | **Still open**, as audit-7 (V) | `src/apprt/win32/PaneDesk.zig:3109`, `:2946-2972`, `:341-353` | file unchanged | i: one allocation and free of under 1.5 MB on some focus changes at 4K | T3150 (`todo`): fold into T4132 |
| PA-M18 | **Still open**, expected cost none (V for the code, I for the mechanism) | `src/apprt/win32/viewer_toc_comp.zig:170-185` (commit at `:176`, releases `:177-183`); `viewer_toc_place.zig:592-597` | files unchanged | i: probably none | T3308 (`todo`), P3 |
| PA-M19 | **Fixed** by f936f22e0f, as audit-7 | `src/apprt/win32/chrome_comp.zig:3368-3405` | file unchanged | - | T3309 stays done |
| PA-M20 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:821`, `:8134-8141` (`glassPixels`: grows to `n + n / 4`, never shrinks), `:8143-8146`, callers `:1069`, `:4734`, `:5106` | lines unchanged | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310 (`todo`) |
| PA-M21 | **Still open** (V) | `src/remote/agent/main.zig:172`, `:189` | two test-import lines added far below | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244 (`todo`) |
| PA-M22 | **Still open** (V for the code; I for reachability) | `src/apprt/win32/Window.zig:1273` (the field), `:25812-25814` (made on the first `WM_GETOBJECT`), `:26183-26186` (its only release, in the `WM_DESTROY` arm); `:8114-8169` (`surrenderWindow` clears `GWLP_USERDATA` at `:8160` and `hwnd` at `:8161`, leaves `strip_uia_root`); `:25356` (`closeNow`); `strip_uia_provider.zig:336`, `:358` | lines moved only (+28 at the far end); `strip_uia_root` still appears at four places and nowhere else. T3012's `dismissDialogs` did not touch it | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869 (`todo`): new lines |
| PA-M23 | **Still open** (V) | `src/renderer/gl_comp_present.zig:430-438`, `:452` (`pool_max = 8`), `:471-502`, `:510-514` | file unchanged | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open | T3864 (`todo`) |
| PA-M24 | **Still open** (V, high) | `src/renderer/OpenGL.zig:119-129`, `:2149-2218`, `:2295-2304` (the only delete), `:602`; `src/apprt/win32/Surface.zig:3259-3279` | files unchanged | c: 2 x w x h x 4 per terminal pane that has been in one glide: ~10 MB at 1400x900, ~66 MB at 4K | T4124 (`todo`) |
| PA-M25 | **Still open** (V, high) | `src/apprt/win32/PaneDesk.zig:526-531`, `:2768-2779`, `:2795-2812`, `:3018-3044`, `:1313-1315` (the only frees), `:334`; `src/apprt/win32/Window.zig:10771` (the one caller of `glowLayer`), `:10827` (`glowAtRest`), `:10910` (`dropGlowLayers`) | `PaneDesk.zig` unchanged; Window lines moved (+14). Raised to P2 by audit-7; T4179 still `todo`, so the 6.16 + 4.11 MB hypothesis is still untested | i: about 10 MB per window once a lit card has been the whole desk | T4132 (`todo`, P2): new Window lines |
| PA-M26 | **Still open** (V for the code; the on-screen half still needs a run) | `src/apprt/win32/Window.zig:8114-8169` (`surrenderWindow`: `parkPaneHidden` at `:8154`, `releaseWindowBound` at `:8157`), `:8084-8092`, `:2955-2971` (the host's `deinit` at `:2970`; no walk of the panes' tree visuals), `:8175` (`adoptWindow`); `src/apprt/win32/Surface.zig:2391-2400` (`syncTreeVisual` returns at `:2394` with no HWND, before the stale-host check at `:2398-2399`), `:2416`, `:2794-2812`, `:1105` | Window lines moved only; `Surface.zig` unchanged | as audit-6 | T4126 (`todo`): new lines |
| PA-M27 | **Still open** (V for the code; I for the effect) | `src/apprt/win32/chrome_comp.zig:1422`, `:1799-1803` (`armIdleTrim`), `:1808-1824`, `:1830-1834` (`trimDevice`); `src/apprt/win32/Window.zig:18895-18901` (`chromeIdleTrimTick`), `:25893`, `:8035-8042` (the timer is in `window_timer_ids`) | `chrome_comp.zig` unchanged; Window lines moved | i: churn, not retained memory; unmeasured | T4187 (`todo`, P3; also R36 and W30): new Window lines |
| PA-M28 | **Still open** (V that the processes stand; I for the size) | `src/apprt/win32/sbs_launcher_main.zig:59-67`, `:118-131`, `:140`; `src/remote/agent/holder_image.zig:110-121`, `:175-227`; `src/remote/agent/pty_holder_child.zig:955` (was `:918-931`); `src/apprt/win32/LocalAgent.zig:1143` | launcher and holder-image files unchanged. 0b1e8146f7 shortens a holder's life after its shell exits; it does not change what a live holder shares | i: ~1 MB per launcher, two per installed app; the agent image's pages once more per machine | T4190 (`todo`, P3): new lines |

Twelve fixed (one new this round: M12), one fixed but incomplete (M09),
fifteen still open (the thirteen of audit-7 plus its two new ids, M27 and
M28), none changed in size, none wrong.

## Fix-commit review

| Commit | Task | Verdict |
|---|---|---|
| ec009ebdba | T3012 (PA-M12) | **Fixes it, complete.** `dismissDialogs` (`Window.zig:2928-2932`) is the one teardown and all seven paths call it: `deinit`, `close`, `closeNow`, `surrenderWindow`, both CloseUndo parks and `onDestroy`. `closeNow` was the path audit-7 traced as missing it; it now dismisses at `:25374`, before `closeWorkspace` and before the HWND goes, and `onDestroy` repeats it at `:25456` for a `DestroyWindow` that came another way (a quick terminal's included). Each `dismiss` is the old `close` with the refocus skipped: it clears the window's field first (so a second call is a no-op), re-enables the owner, destroys the dialog HWND, deletes its fonts and frees the object. The chooser's also kills its two timers, destroys its tooltip popup, and runs `releaseOwned`, `dropSeed`, the parsed roster and the arena (`MachineChooser.zig:5311-5375`), which is where its pool lease and subscriptions go. In `onDestroy` the dialog HWNDs are already gone (owned windows go first); `DestroyWindow` and `KillTimer` on a dead handle fail harmlessly and the heap state is still freed. No new retained state |
| 32957e5357 | T3030 (PA-I16) | **Real handle leak closed, complete for the in-process path.** `PtyChild.terminateFn` closes `self.pid` (on Windows the shell's process HANDLE) at `pty_child.zig:1033`, after the reader and writer are joined and the child reaped, immediately before `destroy`. `CommandCore` closes only `hThread` (`CommandCore.zig:396`), so there is no double close. A failed `cmd.start` has no handle to leak (`pty_child.zig:1611-1614`). Was q: one handle and one retained kernel process object per ended session for the agent's life |
| 0b1e8146f7 | T3029 (PA-I15) | **Returns memory.** Once EXIT is in, the reader thread closes the holder link (`pty_holder_child.zig:521`, `:539-548`), so the holder and its conhost exit at shell exit rather than at pane close (q: 50-65 MB per exited-but-open session). The agent still holds `holder_proc` until `terminate` (`:842`): one handle and a retained process object per such session, bounded by open panes, not filed |
| a8108bd61b | T3028 (PA-I14) | **Bounds what it names; two lanes on the agent are still outside the bound.** App side: `enqueueOwnedLocked` refuses past `queue_limit_bytes` (16 MiB) unless the queue is empty and frees the refused payload through its `errdefer` (`connection.zig:2103-2116`); the writer gives room back only after the batch is written or dropped (`:4010-4018`); teardown zeroes the count (`:2191`); `writeInput` advances the offset only after the frame is queued (`:3375-3379`). The count is payload bytes, so the frame list itself is not counted (about 48 bytes a frame; it would take millions of keystroke-sized frames to matter). Agent side: the attach replay with no snapshot and the relaunch replay go through `catchUpLocked` (`server.zig:1853-1859`, `:2656-2657`), which sends 64 KB pieces only while there is room (`:2750-2784`); the attach replay ahead of a snapshot is trimmed to the room left (`:1822-1826`). The relaunch scratch buffer is freed on its one path (`:2648-2649`). What is left is **PA-M29** |
| 1be609e642 | T3026 (PA-I12) | Clean. Each pipe stream keeps at most one idle event per direction (`pipe_stream.zig:287-288`). An operation takes it by atomic swap and gives it back by compare-and-swap; a surplus event from a concurrent operation is closed in `give` (`:264-272`); `close` drains both slots (`:371-372`), and an operation that puts its event back after `close` drained sees `closed` and drains again (`:270-271`). Every order of `close` against an operation in flight closes each event exactly once. Retained: two kernel events per open stream, freed at `close` |
| bea77bb091 | T3023 | Clean. One process-table buffer per ten-second refresh (512 KB hint, grown to fit; `proc.zig:1333`, `:1369`), freed by `defer` in `snapshotChildrenWindows`; the child list is freed on every error path of `childrenFromProcessInformation` and by `defer` in the store (`session.zig:2490-2491`). It replaces one Toolhelp snapshot plus an `OpenProcess` per candidate per session |
| ea2d5023b6 | T3024 | Clean. One process-wide `u32` and a futex; no allocation, no handle. `IpcServer.deinit` bumps it so a parked listener leaves |
| 3e883d1651 | T3027 | Clean, one small standing object. The probe's scratch is an arena freed on return; the stamp lives in a 128-byte field. The worker's `std.Thread` is kept until `LocalAgent.deinit` joins it (`LocalAgent.zig:625`, `:237`), so one thread handle and its exited kernel thread object stand for the app's life. A default-stack `.{}` spawn, once per launch: T3075's class. Not filed |
| 4d3c4b7b85 | T3047 (PA-V15) | Clean, and smaller. On win32 the template loads `markdown`, `highlight` and `sanitize` on first use (`src/viewer/assets.js`; the flag is injected only for the template's origin, `viewer_bridge.zig:954-956`). Its own test measures the image pane's JS heap with and without the libraries and asserts more than 256 KB saved; the commit subject quotes 700 KB. `loaded` is a three-key map; a failed fetch leaves the group unloaded and retried, nothing accumulates. The page cost is area V's to restate |
| 309f836590 | T3031 (PA-I17) | No code. Closed on PA-M03's fix; nothing for this area to verify beyond PA-M03's row |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M29 | P3 | The agent's outbound bound (T3028) covers ring output only: the attach grid snapshot and every control frame are queued with no room check |

Nothing found this round is a default-path leak or a P0/P1/P2 cost. The
other standing objects this round's commits add (two events per pipe stream,
the probe thread's handle, an exited holder's process handle) are sized in
the review table and not filed.

### PA-M29: the agent's snapshot and control frames are outside T3028's bound (P3)

- **Where (V):** `src/remote/agent/server.zig:889-911` (`enqueueOwned`: appends
  whatever it is handed; counts `.data` bytes at `:909`, refuses nothing),
  `:925-929` (`dataQueueHasRoom`, the only gate, called by the live bridge and
  by `catchUpLocked` alone), `:1897` (the attach grid snapshot goes through
  `sendRepaint` -> `sendDataFramed` -> `enqueueOwned` with no room check),
  `:1850` (the lost-bytes marker, same), `:2864` (the metrics pump pushes a
  control frame every interval while a viewer is subscribed), `:2704` (a pong
  per ping).
- **Mechanism:** T3028 routed the two ring replays through the bounded
  catch-up and trimmed the third. The frames that are not ring output still
  enter the queue unconditionally. A viewer that has stopped reading (the
  wedged-peer or stalled-relay case PA-I14 is about) therefore still grows the
  agent: each ATTACH it manages to send adds one whole grid snapshot (with
  scrollback when the client asked for it) on top of a full DATA queue, and
  the control lane takes one metrics frame per interval for as long as an
  Activity Monitor or chooser subscription is open.
- **Cost (inferred, unmeasured):** not a default-path cost. With a wedged
  subscribed viewer: one metrics frame (a few hundred bytes) per second by the
  protocol's default interval (`protocol.zig:2485`), on the order of tens of
  MB per day in the agent, never freed until the connection closes. Per
  ATTACH past the bound: one snapshot, whose size is the emulator's repaint
  (KBs for a grid, up to MBs with scrollback).
- **Trigger:** a connected viewer whose reads have stopped for hours while it
  stays subscribed, or one that re-attaches without reading.
- **Fix in brief:** count control bytes too and, past a (larger) limit, close
  the connection as dead rather than queue; give the snapshot the same room
  rule the replay ahead of it now has (skip it and let the catch-up path
  deliver the ring when there is no room).
- **Risk:** low; a peer that far behind is already lost.
- **Introduced by:** not introduced this round. The shape predates audit-1
  (PA-I14); a8108bd61b (T3028) closed the task with these two lanes left.
- **Cross-area:** area I owns PA-I14; this is its remainder, and one task
  should carry both ids.
- **Confidence:** high for the code path; low for how often a peer is wedged
  that long.

## Checked and found clean

- Every dialog teardown path of a window (T3012): see the review table.
- The session's shell handle (T3030), the exited holder's link (T3029), the
  cached pipe events under every close order (T3026), the process-table
  buffers (T3023), the bring-up futex (T3024), the version probe's arena and
  thread (T3027), the app's outbound queue accounting (T3028), the viewer's
  lazy loader (T3047): see the review table.
- `App.agent_upgrade_check_deferred` holds a string literal, not an
  allocation (`App.zig:975-980`).

**Not covered:** anything that needs a run - PA-M26's on-screen half, the
sizes of PA-M27, PA-M28 and PA-M29, and the test that would tie PA-M25 to
T4179; the 1,200 new test lines beyond their leak-relevant assertions;
`src/apprt/gtk` and the Mac and Linux paths of shared files; the POSIX arm of
`pipe_stream.zig`; the default-stack spawn sites beyond those named under
PA-M08.

## Summary

| Fixed (all rounds) | Incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 12 (M01, M02, M03, M04, M05, M06, M07, M08, M10, M11, M12, M19) | 1 (M09) | 15 (M13, M14, M15, M16, M17, M18, M20, M21, M22, M23, M24, M25, M26, M27, M28) | 0 | 0 | 1 (M29) |

PA-M10 and PA-M11 (`src/renderer/cell.zig:91-191`;
`src/font/WindowsFontIndex.zig:118-141`, `:179`, `src/font/discovery.zig:917-934`)
are fixed as audit-7 read them; their files are unchanged and are listed
here rather than in the table above.

- **Open P0 in area M:** none.
- **Open P1 in area M:** none.
- **Open P2:** M13 (T3096), M14 (T3097), M15 (T3098), M16 (T3145), M20
  (T3310), M21 (T3244), M22 (T3869), M24 (T4124), M25 (T4132), M26 (T4126).
- **Open P3:** M09's remainder (T4185, T4191), M17 (T3150), M18 (T3308), M23
  (T3864), M27 (T4187), M28 (T4190), and the new M29.
- **Verdict changed since audit-7:** M12, Fixed-incomplete -> Fixed
  (ec009ebdba, T3012). No other id changed.
- **Fix commits that brought a regression:** none.
- **Memory returned by other areas' fixes this round:** one process handle
  per ended session in the agent (T3030); a holder and conhost, 50-65 MB, per
  exited-but-open session (T3029); the vendor scripts an image, code or diff
  viewer never ran (T3047).

Suggested filing:

- **PA-M29** -> new task, P3, seat win, follow-up of T3028; shared with area
  I as PA-I14's remainder
- **T3075** -> add `LocalAgent.zig:625`; `App.zig:13324` is now `:13345`,
  `:13904` is now `:13925`
- **T3096**, **T3869**, **T4126**, **T4132**, **T4187**, **T4190** -> new
  line numbers only
- **T4132** (PA-M25) -> still the first test for T4179; neither moved
