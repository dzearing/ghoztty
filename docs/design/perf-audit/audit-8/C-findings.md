# Audit-8, area C: shared Zig core (T4194)

- **Date:** 2026-12-08
- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/` and `src/remote/`: `src/Surface.zig`, `src/termio/`,
  `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/os/`,
  `src/crash/`, `src/pty.zig`, plus the shared parts of `src/renderer/` that
  the area's findings cite)
- **Audit:** audit-8, a re-audit of `../audit-7/C-findings.md`
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)
- **Input:** `../audit-7/C-findings.md` (PA-C01..PA-C27), `../audit-7.md`
  (PA id to task map), the task files under `../../windows-parity-tasks/`
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, test or app run; every verdict below comes from reading the code at
  HEAD and the source diff since audit-7.

## Method

1. `git diff --stat 12df5318b0 5ff1a09fa7 -- src ':!src/apprt' ':!src/remote'`
   to see which files moved; `git log --oneline` subjects for the range (25
   commits).
2. Every PA-C task file's `status:` and `commits:` read. **No PA-C task
   closed since audit-7**: T3065, T3066, T3067, T3069, T3099, T3100, T3141,
   T3149, T3228, T3298, T3299, T3301, T3302, T3303, T3875, T3886, T4136 and
   T4188 are all `todo` with no commits. **T3012, which closed in this range
   (ec009ebdba), is PA-M12** (`Window.onDestroy` / `Window.deinit`), an area
   M id in `src/apprt/win32/Window.zig`; it maps to no PA-C id.
3. The area diff is three Zig files: `src/termio.zig` (+2),
   `src/termio/Remote.zig` (+8 / -1) and the new
   `src/termio/bringup_signal.zig` (85 lines), all from one commit,
   ea2d5023b6 (T3024). Everything else in the area has an **empty diff**:
   `src/Surface.zig`, `src/terminal/`, `src/font/`, `src/input/`,
   `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, `src/renderer/`
   (all of it), `termio/Exec.zig`, `Termio.zig`, `stream_handler.zig`,
   `read_coalesce.zig`, `mailbox.zig`, `Thread.zig`, and
   `scripts/perf-baseline.ps1`. Audit-7's line numbers in those files are
   unchanged.
4. Despite the empty diff, the cited lines were read again at HEAD for every
   open id (C11-C14, C16-C27) and for C15. Of the fixed ids, C01
   (`Surface.zig:2433-2463`), C03 (`Exec.zig:1619-1645`) and C04
   (`renderer/Thread.zig:821-862`, `Termio.zig:1106-1115`) were re-read; C02
   and C05-C10 rest on the empty diff.
5. The whole area diff was read, and the new signal's two callers outside
   the area (`apprt/win32/IpcServer.zig:295`, `:435-462`) and the readiness
   predicate behind them (`IpcHandlers.zig:1136-1148`,
   `apprt/win32/Surface.zig:1540`) were followed far enough to check that the
   bump covers every state the waiter sleeps on.
6. Costs are the tasks' own measurements where quoted; nothing was measured
   this turn.

## What moved since audit-7

`git diff --stat` over the area: 7 files, +239 / -27, of which 4 are
`src/viewer/` (area V's, T3047). 25 commits since audit-7; 2 touch `src/`
outside `src/apprt/` and `src/remote/`, and 1 touches this area's code.

| File | Change | Task / commit |
|---|---|---|
| `src/termio/bringup_signal.zig` (new, 85) | A process-wide generation counter with a futex: `current` (`:27-29`), `bump` (`:33-36`, one `fetchAdd` and one wake-all), `waitPast` (`:42-54`). | T3024 (ea2d5023b6) |
| `src/termio/Remote.zig` (+8 / -1) | Import at `:55`; `threadEnter`'s `defer` now stores `bringup_settled` and then calls `bringup_signal.bump()` (`:867-873`). Shifts every line after `:866` by +7 (and `:55`-`:866` by +1). | T3024 (ea2d5023b6) |
| `src/termio.zig` (+2) | Re-export and test reference for the new file. | T3024 (ea2d5023b6) |
| `src/viewer/assets.js`, `diff.js`, `viewer.html`, `viewer.js` | A viewer pane loads only the libraries its content needs. Area V's files; not audited here. | T3047 (4d3c4b7b85) |
| **No change** | `src/Surface.zig`, `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, `src/renderer/` (all), `termio/Exec.zig`, `Termio.zig`, `stream_handler.zig`, `read_coalesce.zig`, `mailbox.zig`, `message.zig`, `Thread.zig`, `scripts/perf-baseline.ps1`. | |

Line shifts since audit-7: `src/termio/Remote.zig` +7 after `:866`
(`feedSlices` 2331 -> 2338, `afterSlice` 2362-2391 -> 2369-2398,
`hasPriorityWaiters` 2388 -> 2395, `yieldToPriorityWaiters` 2390 -> 2397,
`slice_bytes` 2703 -> 2710, the per-wake chunk bound 2735 -> 2742).
Outside the area, `src/apprt/win32/App.zig` moved (+32 / -1):
`announceCrashReopen`'s call 2611 -> 2620, the watchdog start 2653-2654 ->
2662-2663, `announceCrashReopen` 14050 -> 14071 and its
`crash_auto_send.begin` 14055 -> 14076. `apprt/win32/Surface.zig`,
`apprt/ipc/core_terminal.zig`, `hang_watchdog.zig` and `crash_auto_send.zig`
have an empty diff. Every other cited file: no shift.

## Verdicts

Confidence is "high" where the cited lines were read at HEAD and the
mechanism traced end to end. Cost column: quoted (a task's own measurement),
computed (from constants in the code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | **fixed** (high) | `src/Surface.zig:2438`, `:4034`, `:6209`; `src/input/key_mods.zig:99-101` | dacab7bec (T3058). Empty diff, lines unchanged; `:2433-2463` re-read (`bindingEqual` compare intact). | n/a | T3058 stays closed. |
| C02 | **fixed** (high) | `scripts/perf-baseline.ps1` | 74539ebe0 (T3059). Script diff empty. Gap stands as PA-C22. | n/a | T3059 stays closed. |
| C03 | **fixed** (high) | `termio/Exec.zig:1591`, `:1621` (top-up), `:1629-1644` (coalescing wait), `:1674` (`painted` check), `:1684` (`topUp`); `termio/read_coalesce.zig:22-49` | 09c94632b (T3060). Empty diff; `:1619-1645` re-read. Residuals PA-C21, PA-C23 stand. | quoted (T3060: batches 29.2k -> 647/s) | T3060 stays closed. |
| C04 | **fixed** (high) | `termio/stream_handler.zig:187-190`; `termio/Termio.zig:1106-1115`, `:1124-1126`, `:1145`, `:1188`; `renderer/Thread.zig:836` (`consume`); `renderer/wake_coalesce.zig:41-58` | 5059acb10 (T3061). Empty diff; `Thread.zig:821-862` and `Termio.zig:1106-1115` re-read. The capped-pane weakness is PA-C24. | quoted (T3061: 31.5k/s -> 119 notifies/s) | T3061 stays closed. |
| C05 | **fixed** (high) | `src/pty.zig:422` | 09c94632b (T3062). Empty diff, line unchanged. | n/a | T3062 stays closed. |
| C06 | **fixed** (high) | as audit-3 (`src/font/` unchanged) | fb7b961ec (T3011). Empty diff. | n/a | T3011 stays closed. |
| C07 | **fixed** (high) | `src/Surface.zig:3671`; font files as audit-3 | fb7b961ec (T3011). Empty diff. | n/a | T3011 stays closed. |
| C08 | **fixed** (high) | `src/Surface.zig:5944`, `:5952-5982`; `terminal/hard_wrap.zig:268` | ccc103ce7 (T3064). Empty diff. | n/a | T3064 stays closed. |
| C09 | **fixed** (high) | `src/Surface.zig:5952`; `src/input/Link.zig:58-63` | ccc103ce7 (T3064). Empty diff. | n/a | T3064 stays closed. |
| C10 | **fixed** (high) | `src/Surface.zig:5880`, `:6259-6282` | ccc103ce7 (T3064). Empty diff. | n/a | T3064 stays closed. |
| C11 | **still open** (high) | `src/Surface.zig:6323` (unconditional `queueRender`), `:6358-6360` (drag dispatch), `:6466`, `:6475` (`select` with no compare); `terminal/Screen.zig:2414-2428` | Empty diff, lines unchanged, re-read. `select` still tracks the new pins, untracks the old ones and sets `dirty.selection` (`:2427`) with no equality check. | inferred: one full rebuild per mouse event during a drag | T3065 (todo, P2) as written. |
| C12 | **still open** (high) | `src/Surface.zig:4016-4019` (KAM), `:4047-4048`, `:4153-4154`, `:4528-4530`, `:4605-4606`; the apprt's priority read at `apprt/win32/Surface.zig:6911` | Empty diff, lines unchanged, all five sites re-read: plain `mutex.lock`, none with `lockPriority`. | inferred: a keystroke can queue behind the drain's 1 KiB lock cycles during a flood | T3066 (todo, P2) as written. |
| C13 | **still open** (high) | `font/shaper/harfbuzz.zig:137-148` (exclusive grid lock across `harfbuzz.shape`); `renderer/generic.zig:3770-3774`, `:4040-4043` (cache miss -> `shape`) | Empty diff, lines unchanged, re-read. | inferred | T3067 (todo, P2); its `generic.zig` lines are still pre-audit-6. |
| C14 | **still open** (high) | `font/shaper/run.zig:75`, `:306-310`; `harfbuzz.zig:265-298`; `generic.zig:3732-3733` (run iterator fills the buffer), `:3770` (cache consulted after) | As C13. | inferred | T3067 as written. |
| C15 | **fixed (incomplete)** (high) | `termio/Remote.zig:2338` (`feedSlices`), `:2369-2398` (handoff gated on `hasPriorityWaiters` at `:2395`); still `:2710` (`slice_bytes = 1024`), `:2742` (512 chunks per wake). `lockPriority` sites: `apprt/ipc/core_terminal.zig:42`, `apprt/win32/Surface.zig:6911`, `:7639`, `:7727`, `renderer/generic.zig:1758` | 2b92c79da (T3068). The file moved by +7 from T3024's unrelated edit in `threadEnter`; the drain code is byte-identical. The open half stands: one lock cycle per 1 KiB. | computed: 512 lock cycles per 512 KiB wake | T3068 stays closed. T3228 (todo, P2) owns the slice size; its lines move +7. |
| C16 | **still open** (high) | `termio/stream_handler.zig:1301-1443` (`isLocal` at `:1357`, `setPwd` and the surface message at `:1426-1434`); `os/hostname.zig:98-110` | Empty diff, lines unchanged, re-read. | inferred | T3069 (todo, P2) as written. |
| C17 | **still open** (high) | `src/Surface.zig:2433-2463` (`dirty.clear` at `:2455`); key path `:4034-4056` | Empty diff, lines unchanged, re-read. | inferred: one full rebuild per real modifier press and release | T3099 (todo, P2) as written. |
| C18 | **still open** (high) | `renderer/link.zig:63`, `:83`; `renderer/generic.zig:1897-1903` (seams), `:1931` (`renderCellMap`) | Empty diff, lines unchanged, re-read. | inferred | T3100 (todo, P2); its lines are still pre-audit-6. |
| C19 | **still open** (high) | `font/WindowsFontIndex.zig:118-126`, `:152-166`, `:351-363`; `font/SharedGridSet.zig:180`, `:195` | Empty diff, lines unchanged, re-read (`currentLocked` still builds under the mutex on the first asker's thread). | inferred (task quotes 60-75 ms) | T3149 (todo, P2) as written. |
| C20 | **still open** (high on mechanism; cost still unmeasured) | `renderer/generic.zig:1433` (`idle_release_ns` = 3 s), `:1505` (`releaseFrameResources`), `:1554-1621` (`releaseFramesNow`: atlas release `:1588`, `frame.resize(1, 1)` `:1597`), `:2269-2273` (redraw after release), `:2368` (target resized back) | Empty diff, lines unchanged, re-read. | unmeasured | T3141 (todo, P2, shared with PA-R20) as written. |
| C21 | **still open** (high) | `termio/Exec.zig:1581` (64 KiB buffer), `:1621`, `:1641`, `:1676` (`processOutput` of the whole fill); `termio/Termio.zig:1106-1115`; `termio/Remote.zig:2397` (still the only caller of `yieldToPriorityWaiters` outside `State.zig`) | `Exec.zig` and `Termio.zig` unchanged; the `Remote.zig` cite moved +7. | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 (todo, P3) as written. |
| C22 | **still open** (high) | `scripts/perf-baseline.ps1:116` (`-BusyPersistence` still an opt-in switch), `:1429-1434` (busy app start); `config/Config.zig:1222` | Script and config unchanged: `coalesce_waits` has no match in the script, and the default busy run is still persistence off. | measurement gap | T3302 (todo, P2) as written; T3886 (todo) beside it. |
| C23 | **still open** (high) | `termio/Exec.zig:1629-1644`; `termio/read_coalesce.zig:38-49` | Empty diff, lines unchanged, re-read. | computed: up to 1 ms on a burst's tail | T3303 (todo, P3) as written. |
| C24 | **still open** (high on mechanism) | `renderer/Thread.zig:836` (`consume`), `:853-858` (pace check, timer armed, return), `:995-1004` (`paceDelayMs`); `renderer/pace.zig:34`, `:37` | Empty diff, lines unchanged, re-read. | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 (todo, P2); its title still says `:744`. |
| C25 | **still open** (high on mechanism) | `src/Surface.zig:1252-1269`; `src/os/agent_exec_argv.zig:51-77`, `:79-104`, `:106-109` (`statFile`), `:179-186` (PATH and PATHEXT read before the WSL check) | Empty diff, lines unchanged, re-read. | inferred: 10-30 ms once per such pane open, unbounded on a dead network PATH entry | T3875 (todo, P3) as written. |
| C26 | **still open** (high on mechanism) | `src/apprt/win32/App.zig:2620`, `:14071-14076`; `src/apprt/win32/crash_auto_send.zig:63-76` (`resolveDsn` `:70` and `pendingAuto` `:71` both before `auto_send.decide` `:75`), `:227-231`; `src/crash/send.zig:29-35` (`readNames`); `src/crash/dir.zig:22-33`, `:47-63` (`statFile` at `:58`) | `src/crash/` and `crash_auto_send.zig` unchanged; only the two `App.zig` lines moved (+9, +21). | inferred: 6-20 ms once per launch at about 200 files | T4136 (todo, P3); update the `App.zig` lines. |
| C27 | **still open** (high on mechanism) | `src/apprt/win32/hang_watchdog.zig:37-38` (`poll_ms = 1_000`, `probe_timeout_ms = 2_000`), `:79` (thread spawn), `:95-123` (`run`: `Sleep` `:98`, `SendMessageTimeoutW(WM_NULL)` `:103`, `preloadDumpWriter` `:112`); `src/apprt/win32/App.zig:2662-2663` (start and stop); `src/crash/hang_detect.zig:27`, `:48-66`; `src/crash/windows.zig:299-307` | `hang_watchdog.zig` and `src/crash/` unchanged; the `App.zig` start moved 2653 -> 2662. `run` re-read: still one unconditional sent `WM_NULL` per second, no visibility or idle gate. | computed: +2 wakeups/s per app process (1 on the GUI thread) | T4188 (todo, P3; = PA-W31); update the `App.zig` line. |

## Changed items

None. No mechanism or size moved under any open id. The only edit in a file
an id cites (`termio/Remote.zig`) is in `threadEnter`, 1,400 lines above the
drain C15 and C21 describe.

## Fix-commit review

No commit since audit-7 claims a fix for a PA-C id. One commit fixing
another area's id landed code in this area:

### T3024, ea2d5023b6 (the `+new-window` / `+split` reply wait no longer polls the GUI thread): correct in this area's files, no hot-path cost

- `termio/bringup_signal.zig:33-36`: `bump` is one atomic add and one
  `Futex.wake` (wake-all). It runs once per remote pane, when
  `Remote.threadEnter` returns (`Remote.zig:870-873`, in a `defer`, so the
  failed bring-up path bumps too), and once at `IpcServer.deinit`
  (`apprt/win32/IpcServer.zig:295`). Never per byte, per frame or per
  message.
- Ordering is right: `bringup_settled` is stored before the bump
  (`Remote.zig:871-872`), and the waiter reads the generation before it asks
  the GUI thread (`IpcServer.zig:440`), so a settle between the check and
  the sleep ends the sleep at once (`bringup_signal.zig:49`).
- No lost wake found: the predicate the waiter sleeps on
  (`IpcHandlers.zig:1136-1148`) is `core_surface_ready` and
  `remoteBringUpPending`. `core_surface_ready` is set inside the synchronous
  `Surface.init` (`apprt/win32/Surface.zig:1540`), on the GUI thread, before
  the verb's handler returns, so by the first check the only state left to
  change is `bringup_settled`, which bumps.
- Known and accepted by the file's own header (`:15-17`): any pane settling
  wakes every waiter, and a waiter whose own panes are still pending pays
  one GUI round trip per unrelated settle. At most four panes per verb
  (`ipc_session_await.zig` `capacity`), bounded by the 3 s budget. Not
  filed.
- `waitPast` (`:42-54`) loops on a monotonic timer, so a spurious futex
  wake costs one atomic load, not a GUI round trip.

### Old note still open

`wakeupCallback` returns `.rearm` on a wait error at
`renderer/Thread.zig:827-830`, before `consume` at `:836`. Owned by T3299
(todo, P3). File unchanged.

## New findings

None. The area's only new code since 12df5318b0 is the bring-up signal
reviewed above (86 changed lines across three files), and it adds one atomic
add and one futex wake per remote pane bring-up. The next free id stays
PA-C28.

## Checked and found clean

- **`bringup_signal.bump` / `waitPast`** (T3024): see the fix review.
- **`Remote.threadEnter`'s `defer`** (`termio/Remote.zig:867-873`): once per
  pane, on the IO thread.
- **Unchanged files**: audit-7's clean list stands for `Message.deinit` and
  the mailbox drop paths, `reusable_thread`, `crash.windows.*`,
  `send.sendOne`, `resourcesdir.envDirHasSentinel`, `self_exe`, `sbs_root`,
  `path_env`, the `renderer/Thread.zig` wake path, `config/Config.zig`,
  `os/open.zig`, `Surface.paceCallback`, `Exec.execCommand`,
  `page_pool.zig`, `PageList.zig`, `wake_coalesce.zig`, `read_coalesce.zig`.

## Not covered

- No measurement. PA-C20's first-frame cost, PA-C24's wake rate, PA-C26's
  launch cost and PA-C27's share of idle wakeups are still unmeasured.
- `src/viewer/` (T3047's four files) is area V's and was not read.
- `src/renderer/` beyond the lines this area's ids cite belongs to area R
  (and has an empty diff this round).
- `src/apprt/win32/` was read only for `IpcServer.zig:285-297`, `:420-462`,
  `IpcHandlers.zig:1136-1148`, `Surface.zig:1525-1541`, `hang_watchdog.zig`,
  `crash_auto_send.zig:60-78`, `:225-232`, the `App.zig` call sites and the
  `lockPriority` sites. The other 30 lines of `App.zig` that changed are
  other areas'. `src/apprt/gtk/` and `src/remote/` were not read.
- Whether a pane destroyed in the middle of an `awaitSessions` wait can
  leave the listener sleeping to its 3 s budget was not traced (area W's
  code).
- `src/build/` and `src/cli/` were not audited.

## Task hygiene

- **Line numbers (new this round):** T3228 and T3301's `Remote.zig` cites
  move +7 (`slice_bytes` is `:2710`, the yield call `:2397`). T4136's
  `App.zig` lines are `:2620` and `:14071-14076`. T4188's `App.zig` line is
  `:2662`.
- **Line numbers (carried):** T3298's title cites `renderer/Thread.zig:744`;
  `consume` is at `:836`. T3299 cites `:735-738`; the error return is at
  `:827-830`. T3067, T3100 and T3141 carry pre-audit-6 `generic.zig` lines.
  T3301's title cites `Exec.zig:1681` (HEAD `:1676`) and T3303's
  `:1635-1650` (HEAD `:1629-1644`).
- **T3228:** still counts "render posts" that T3061 removed (carried from
  audit-4).
- **T4136:** can note the two newer sources of crash-folder files (T4104,
  T4113), carried from audit-7.
- **Orphaned note (carried):** `sendOverflow`'s per-message notify at
  `termio/mailbox.zig:261` (file unchanged).

## Summary

- **Fixed (all rounds):** 10. C01-C10. None newly fixed this round: no PA-C
  task closed between 12df5318b0 and 5ff1a09fa7 (T3012, which did close, is
  PA-M12), and no commit touched the code any open id cites.
- **Fixed (incomplete):** 1. C15 (2b92c79da, T3068); the 1 KiB slice is
  T3228.
- **Still open:** 16. C11 (T3065), C12 (T3066), C13, C14 (T3067), C16
  (T3069), C17 (T3099), C18 (T3100), C19 (T3149), C20 (T3141), C21
  (T3301), C22 (T3302), C23 (T3303), C24 (folded into T3298), C25 (T3875),
  C26 (T4136), C27 (T4188).
- **Changed:** 0. **Wrong:** 0.
- **New:** 0.
- **Counts:** fixed 10, incomplete 1, still open 16, changed 0, wrong 0,
  new 0 (27 ids).
- **Regressions from fixes:** none. The one fix that touched this area
  (T3024, another area's id) adds one atomic add and one futex wake per
  remote pane bring-up.
- **Open P0:** none. **Open P1:** none in this area; every open item is P2
  or P3.
