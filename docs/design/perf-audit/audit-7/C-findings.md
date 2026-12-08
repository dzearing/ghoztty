# Audit-7, area C: shared Zig core (T4138)

- **Date:** 2026-12-07
- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/` and `src/remote/`: `src/Surface.zig`, `src/termio/`,
  `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/os/`,
  `src/crash/`, `src/pty.zig`, plus the shared parts of `src/renderer/` that
  the area's findings cite)
- **Audit:** audit-7, a re-audit of `../audit-6/C-findings.md`
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)
- **Input:** `../audit-6/C-findings.md` (PA-C01..PA-C26), `../audit-6.md`
  (PA id to task map), the task files under `../../windows-parity-tasks/`
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, test or app run; every verdict below comes from reading the code at
  HEAD and the source diff since audit-6.

## Method

1. `git diff --stat 20800f5d47 12df5318b0 -- src ':!src/apprt' ':!src/remote'`
   to see which files moved; `git log --oneline` subjects for the range.
2. Every PA-C task file's `status:` and `commits:` read. **No PA-C task
   closed since audit-6** (T3065, T3066, T3067, T3069, T3099, T3100, T3141,
   T3149, T3228, T3298, T3301, T3302, T3303, T3875, T4136 are all `todo` with
   no commits).
3. The hot-path files have an **empty diff**: `src/Surface.zig`,
   `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/pty.zig`,
   `termio/Exec.zig`, `termio/Termio.zig`, `termio/Remote.zig`,
   `termio/stream_handler.zig`, `termio/read_coalesce.zig`,
   `os/agent_exec_argv.zig`, `os/hostname.zig`, `renderer/generic.zig`,
   `renderer/link.zig`, `renderer/State.zig`, `renderer/wake_coalesce.zig`,
   `renderer/pace.zig`, and `scripts/perf-baseline.ps1`. Audit-6's line
   numbers in them are still exact. The cited lines were read again at HEAD
   for every open id; of the fixed ids, C01, C03, C04 and C15 were re-read
   and the rest rest on the empty diff.
4. The whole area diff was read: `termio/Thread.zig`, `termio/mailbox.zig`,
   `termio/message.zig`, `renderer/Thread.zig`, `os/reusable_thread.zig`,
   `os/path_env.zig`, `os/self_exe.zig`, `os/sbs_root.zig`,
   `os/resourcesdir.zig`, and all of `src/crash/`. Callers in
   `src/apprt/win32/` (`hang_watchdog.zig`, `crash_auto_send.zig`, the two
   `App.zig` call sites) were followed only as far as needed to learn the
   thread and the frequency.
5. Costs are the tasks' own measurements where quoted; nothing was measured
   this turn.

## What moved since audit-6

`git diff --stat` over the area: 19 files, +1156 / -53. 128 commits since
audit-6; 10 touch the area. None touches the terminal, font, input or config
code, `Surface.zig`, or the termio read and parse paths.

| File | Change | Task / commit |
|---|---|---|
| `src/termio/Thread.zig` (+3 / -1), `termio/mailbox.zig` (+47), `termio/message.zig` (+16) | A message that will never be handled frees its payload: `Message.deinit` (`message.zig:119-128`), called when a draining thread discards (`Thread.zig:360`), at mailbox teardown (`mailbox.zig:137-138`) and on each drop path of `send` (`:198`, `:231`, `:236`, `:258`). Area M's PA-M09. | T3009 (b7a35b8f71) |
| `src/renderer/Thread.zig` (+31 / -1) | `destroyMailbox` (`:299-302`) pops and frees what is still queued at `deinit` (`:292`). Shifts every line after `:289` by +29. | T3009 (b7a35b8f71) |
| `src/os/reusable_thread.zig` (+60) | A job gains a two-owner count so a handle can `detach` (`:164-177`, `:219-221`). Area M's PA-M08; the callers are in `src/apprt/win32/`. | T3008 (1ca3165c11) |
| `src/crash/hang_detect.zig` (new, 114), `crash/windows.zig` (+185), `windows_report.zig` (+137), `send.zig`, `main.zig` | A GUI thread that stops answering leaves a hang report. The pure detector is here; the probing thread is `apprt/win32/hang_watchdog.zig`. Its steady cost is PA-C27. | T4104 (a12a8268f0) |
| `src/crash/upload.zig` (+134), `send.zig` (+54), `windows.zig` (`writeFeedbackReport`) | Report a Problem writes a `kind=feedback` report with no dump and sends it as an event envelope. User-initiated. | T4113 (eda434c8a3) |
| `src/os/resourcesdir.zig` (+67) | An inherited `GHOSTTY_RESOURCES_DIR` is trusted on Windows only if its `share\terminfo\ghostty.terminfo` is still there (`:132-145`): one file check per process start. | T4175 (be3668ba0f) |
| `src/os/sbs_root.zig` (new, 131), `os/self_exe.zig` (+55), `os/path_env.zig` (+50) | Side-by-side install: a registration names the root launcher. Path arithmetic plus one file check, at registration time only. | T4119 (8335fad825), T4157 (bb669d36dd), T4159 (56d0cd5cab) |
| `src/build/Config.zig`, `GhosttyLauncher.zig`, `GhosttySetup.zig` | Build steps for the installer and launcher. No runtime code. | T4162, T4163 |
| **No change** | `src/Surface.zig`, `src/terminal/` (all), `src/font/` (all), `src/input/` (all), `src/config/` (all), `src/pty.zig`, `termio/Exec.zig`, `Termio.zig`, `Remote.zig`, `stream_handler.zig`, `read_coalesce.zig`, `os/agent_exec_argv.zig`, `os/hostname.zig`, `renderer/generic.zig`, `link.zig`, `State.zig`, `wake_coalesce.zig`, `pace.zig`, `scripts/perf-baseline.ps1`. | |

Line shifts since audit-6: `src/renderer/Thread.zig` +29 after `:289`
(`wakeupCallback` 792 -> 821, `consume` 807 -> 836, `paceDelayMs` 966 ->
995). `src/apprt/win32/Surface.zig` (cited for `lockPriority`) +67 (6844 ->
6911, 7572 -> 7639, 7660 -> 7727). `src/apprt/ipc/core_terminal.zig` 39 ->
42. `src/apprt/win32/App.zig`: `announceCrashReopen`'s call 2593 -> 2611,
its `crash_auto_send.begin` 13621 -> 14055. `termio/mailbox.zig`
`sendOverflow`'s notify 248 -> 261. Every other cited file: no shift.

## Verdicts

Confidence is "high" where the cited lines were read at HEAD and the
mechanism traced end to end. Cost column: quoted (a task's own measurement),
computed (from constants in the code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | **fixed** (high) | `src/Surface.zig:2438`, `:4034`, `:6209`; `src/input/key_mods.zig:99-101` | dacab7bec, files unchanged; `:2433-2463` re-read. | n/a | T3058 stays closed. |
| C02 | **fixed** (high) | `scripts/perf-baseline.ps1` | 74539ebe0, script unchanged since audit-6. Gap stands as PA-C22. | n/a | T3059 stays closed. |
| C03 | **fixed** (high) | `termio/Exec.zig:1591`, `:1621` (top-up), `:1629-1644` (coalescing wait), `:1674` (`painted` check), `:1684` (`topUp`); `termio/read_coalesce.zig:22-49` | 09c94632b, files unchanged; `:1619-1645` re-read. Residuals PA-C21, PA-C23 stand. | quoted (T3060: batches 29.2k -> 647/s) | T3060 stays closed. |
| C04 | **fixed** (high) | `termio/stream_handler.zig:187-190`; `termio/Termio.zig:1106-1115`, `:1124-1126`, `:1145`, `:1188`; `renderer/Thread.zig:836` (`consume`); `renderer/wake_coalesce.zig:41-58` | 5059acb10. Coalescing intact; `Thread.zig` shifted +29 and `:821-862` was re-read. The capped-pane weakness is PA-C24. | quoted (T3061: 31.5k/s -> 119 notifies/s) | T3061 stays closed. |
| C05 | **fixed** (high) | `src/pty.zig:422` | 09c94632b, file unchanged. | n/a | T3062 stays closed. |
| C06 | **fixed** (high) | as audit-3 (`src/font/` unchanged) | fb7b961ec. | n/a | T3011 stays closed. |
| C07 | **fixed** (high) | `src/Surface.zig:3671`; font files as audit-3 | fb7b961ec. | n/a | T3011 stays closed. |
| C08 | **fixed** (high) | `src/Surface.zig:5944`, `:5952-5982`; `terminal/hard_wrap.zig:268` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C09 | **fixed** (high) | `src/Surface.zig:5952`; `src/input/Link.zig:58-63` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C10 | **fixed** (high) | `src/Surface.zig:5880`, `:6259-6282` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C11 | **still open** (high) | `src/Surface.zig:6323` (unconditional `queueRender`), `:6358-6360` (drag dispatch), `:6466`, `:6475` (`select` with no compare); `terminal/Screen.zig:2414-2428` | Files unchanged. `select` still untracks, tracks and sets `dirty.selection` with no equality check. | inferred: one full rebuild per mouse event during a drag | T3065 (todo, P2) as written. |
| C12 | **still open** (high) | `src/Surface.zig:4016-4019` (KAM), `:4047-4048`, `:4153-4154`, `:4528-4530`, `:4605-4606`; the apprt's priority read now at `apprt/win32/Surface.zig:6911` | Core file unchanged: three to four plain `mutex.lock` cycles per key event, none with `lockPriority`. | inferred: a keystroke can queue behind the drain's 1 KiB lock cycles during a flood | T3066 (todo, P2) as written. |
| C13 | **still open** (high) | `font/shaper/harfbuzz.zig:137-148` (exclusive grid lock across `harfbuzz.shape`); `renderer/generic.zig:3770-3774`, `:4040-4043` (cache miss -> `shape`) | Font files and `generic.zig` unchanged. | inferred | T3067 (todo, P2); its `generic.zig` lines are still pre-audit-6. |
| C14 | **still open** (high) | `font/shaper/run.zig:75`, `:306-310`; `harfbuzz.zig:265-298`; `generic.zig:3732-3733` (run iterator fills the buffer), `:3770` (cache consulted after) | As C13. | inferred | T3067 as written. |
| C15 | **fixed (incomplete)** (high) | `termio/Remote.zig:2331`, `:2362-2391` (handoff gated on `hasPriorityWaiters` at `:2388`); still `:2703` (`slice_bytes = 1024`), `:2735` (512 chunks per wake). `lockPriority` sites at HEAD: `apprt/ipc/core_terminal.zig:42`, `apprt/win32/Surface.zig:6911`, `:7639`, `:7727`, `renderer/generic.zig:1758` | 2b92c79da, file unchanged. The open half stands: one lock cycle per 1 KiB. | computed: 512 lock cycles per 512 KiB wake | T3068 stays closed. T3228 (todo, P2) owns the slice size. |
| C16 | **still open** (high) | `termio/stream_handler.zig:1301-1443` (`isLocal` at `:1357`, `setPwd` and the surface message at `:1426-1434`); `os/hostname.zig:98-110` | Files unchanged. | inferred | T3069 (todo, P2) as written. |
| C17 | **still open** (high) | `src/Surface.zig:2433-2463` (`dirty.clear` at `:2455`); key path `:4034-4056` | Unchanged. | inferred: one full rebuild per real modifier press and release | T3099 (todo, P2) as written. |
| C18 | **still open** (high) | `renderer/link.zig:63`, `:83`; `renderer/generic.zig:1897-1903` (seams), `:1931` (`renderCellMap`) | Both files unchanged. | inferred | T3100 (todo, P2); its lines are still pre-audit-6. |
| C19 | **still open** (high) | `font/WindowsFontIndex.zig:118-126`, `:152-166`, `:351-363`; `font/SharedGridSet.zig:180`, `:195` | `src/font/` unchanged. | inferred (task quotes 60-75 ms) | T3149 (todo, P2) as written. |
| C20 | **still open** (high on mechanism; cost still unmeasured) | `renderer/generic.zig:1433` (`idle_release_ns` = 3 s), `:1505` (`releaseFrameResources`), `:1554-1621` (`releaseFramesNow`: atlas release `:1588`, `frame.resize(1, 1)` `:1597`), `:2269-2273` (redraw after release), `:2368` (target resized back) | `generic.zig` unchanged. The `OpenGL.zig` cites are area R's to re-pin. | unmeasured | T3141 (todo, P2, shared with PA-R20) as written. |
| C21 | **still open** (high) | `termio/Exec.zig:1581` (64 KiB buffer), `:1621`, `:1641`, `:1676` (`processOutput` of the whole fill); `termio/Termio.zig:1106-1115`; `termio/Remote.zig:2390` (still the only caller of `yieldToPriorityWaiters` outside `State.zig`) | Files unchanged. | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 (todo, P3) as written. |
| C22 | **still open** (high) | `scripts/perf-baseline.ps1:116` (`-BusyPersistence` still an opt-in switch), `:1429-1434` (busy app start); `config/Config.zig:1222` | Script and config unchanged: `coalesce_waits_per_s` is still not parsed (no match in the script), and the default busy run is still persistence off. | measurement gap | T3302 (todo, P2) as written; T3886 (todo) beside it. |
| C23 | **still open** (high) | `termio/Exec.zig:1629-1644`; `termio/read_coalesce.zig:38-49` | Files unchanged. | computed: up to 1 ms on a burst's tail | T3303 (todo, P3) as written. |
| C24 | **still open** (high on mechanism) | `renderer/Thread.zig:836` (`consume`), `:853-858` (pace check, timer armed, return), `:995-1004` (`paceDelayMs`); `renderer/pace.zig:34`, `:37` | Folded into T3298, which is `todo` with no commit. The code is the same apart from the +29 shift. | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 (todo, P2); update lines (its title still says `:744`). |
| C25 | **still open** (high on mechanism) | `src/Surface.zig:1252-1269`; `src/os/agent_exec_argv.zig:51-77`, `:79-104`, `:106-109` (`statFile`), `:179-186` (PATH and PATHEXT read before the WSL check) | Files unchanged. | inferred: 10-30 ms once per such pane open, unbounded on a dead network PATH entry | T3875 (todo, P3) as written. |
| C26 | **still open** (high on mechanism) | `src/apprt/win32/App.zig:2611`, `:14050-14055`; `src/apprt/win32/crash_auto_send.zig:63-76` (`resolveDsn` `:70` and `pendingAuto` `:71` both before `auto_send.decide` `:75`), `:227-231`; `src/crash/send.zig:29-35` (`readNames`); `src/crash/dir.zig:22-33`, `:47-63` (`statFile` at `:58`) | `begin` and the iterator are unchanged; only line numbers moved. The folder now has two more writers, so it grows faster: a hang report (T4104: `.txt`, `.dmp`, `.log`) per hang episode and a problem report (T4113: `.txt`, `.log`) per Report a Problem. Not a different mechanism, so not counted as Changed. | inferred: 6-20 ms once per launch at about 200 files | T4136 (todo, P3); update lines and note the two new sources. |

## Changed items

None. No mechanism or size moved under any open id. C26's input (the number
of files in the crash folder) can now grow from two more sources; the
per-launch work per file is the same.

## Fix-commit review

No commit since audit-6 claims a fix for a PA-C id. The two below fix area
M's ids in files this area owns or cites.

### T3009, b7a35b8f71 (PA-M09, mailbox payloads freed): correct, no hot-path cost

- `termio/message.zig:119-128`: `Message.deinit` frees a `change_config` or
  a `write_alloc` and nothing else. `termio/Thread.zig:360` calls it only in
  the draining branch, where messages were already being discarded; the
  handled path (`:365` on) is untouched.
- `termio/mailbox.zig`: the four drop paths of `send` and `sendOverflow`
  (`:198`, `:231`, `:236`, `:258`) free the message they drop. All four are
  failure paths; the fast path (`:185`, one lock-free push) is the same code.
  `send` returns `void`, so no caller could have freed a dropped message
  itself: no double free.
- `renderer/Thread.zig:299-302`: one pop loop at thread teardown.
- Cost: nothing per message handled. The orphaned audit-4 note (one
  `wakeup.notify` per overflowed message) is now at `mailbox.zig:261`.

### T3008, 1ca3165c11 (PA-M08, parked thread reused): correct in this area's file

`os/reusable_thread.zig:164-177`: one atomic count per job, decremented once
by each owner. `Handle.detach` (`:219-221`) is one `fetchSub`. The callers
(`DirectoryProbe.zig`, `AgentIntegration.zig`) are area W's and M's to
judge.

### Old note still open

`wakeupCallback` returns `.rearm` on a wait error at
`renderer/Thread.zig:827-830`, before `consume` at `:836`. Owned by T3299
(todo, P3).

## New findings

### PA-C27: the freeze watchdog wakes its own thread and the GUI thread once a second for the life of the app (P3)

- **Where:** `src/apprt/win32/hang_watchdog.zig:37-38` (`poll_ms = 1_000`,
  `probe_timeout_ms = 2_000`), `:79` (thread spawn, 256 KiB stack), `:95-123`
  (`run`: `Sleep` `:98`, `SendMessageTimeoutW(WM_NULL)` `:103`,
  `preloadDumpWriter` `:112`); `src/apprt/win32/App.zig:2653-2654` (started
  as the message loop starts, in every build mode);
  `src/crash/hang_detect.zig:27` (10 s threshold), `:48-66` (`observe`);
  `src/crash/windows.zig:299-307` (`preloadDumpWriter`).
- **Mechanism:** the watchdog thread sleeps 1 s, then sends `WM_NULL` to the
  app's message window and waits for the answer. A sent message to another
  thread's window wakes that thread out of its message wait to dispatch it.
  So an otherwise idle app gains two thread wakes and two context-switch
  pairs per second, permanently: one on the watchdog thread, one on the GUI
  thread. There is no gate on visibility, focus, power state or idleness,
  and no knob in a release build (the `GHOZTTY_HANG_WATCHDOG_MS` seam is
  read in Debug only, `:65-68`). Second, smaller part: the first probe that
  goes 2 s unanswered loads `dbghelp.dll` and keeps it for the life of the
  process (`windows.zig:301-306`), whether or not a hang follows. A 2 s GUI
  stall is far short of the 10 s report threshold, so a run that never
  writes a hang report can still carry the DLL.
- **Cost:** computed for the wake rate: +2 wakeups/s per app process (1 on
  the GUI thread). The app's release idle wakeups/s was not looked up this
  turn, so the share is unknown; for scale, `../audit-6.md` treats +0.9/s on
  the agent (PA-I29) as worth a task. It also means the GUI thread never
  stays parked for more than a second. CPU per probe is a few microseconds.
  The DLL part is inferred: some hundreds of KiB of private pages plus the
  mapped image, once.
- **Trigger frequency:** once per second per app process, from the start of
  the message loop to its end.
- **Fix:** ask without waking the target: `IsHungAppWindow` reads the
  window manager's own record of when the thread last pumped; or have the
  message loop bump a counter and let the watchdog read it, probing with
  `WM_NULL` only when the counter has not moved. Either way lengthen the
  poll (the threshold is 10 s; a 2-5 s poll still reports in time). Unload
  `dbghelp.dll` on `.recovered` when no report was written.
- **Introduced by:** a12a8268f0 (T4104).
- **Shared with Mac:** `hang_detect.zig` is shared and pure; the probing
  thread is Windows only at HEAD.
- **Cross-area:** the thread and the probe are in `src/apprt/win32/` (area
  W may report the same lines; file once).
- **Priority:** P3. Default path, but about 2 wakes/s and no visible
  symptom. Raise to P2 if the next baseline shows release idle wakeups/s
  moved by it.
- **Confidence:** high on the mechanism; the wake rate is computed, the DLL
  size inferred.

## Checked and found clean

- **`Message.deinit` and the mailbox drop paths** (T3009): failure and
  teardown paths only; see the fix review.
- **`reusable_thread` job count** (T3008): one atomic per spawned job.
- **`crash.windows.writeFeedbackReport`** (`crash/windows.zig:342-351`): on
  the GUI thread, but only when the user confirms Report a Problem. It
  formats one text report and copies a log tail (the static 256 KiB
  `tail_buf`, `:142`); no dump. The send runs on the sender thread
  (`crash_auto_send.zig:191`), now serialized by `send_lock` (`:327-328`).
- **`crash.windows.writeHangReport`, `takeForCrash`** (`:317-331`,
  `:235-248`): run only during a hang or a crash, on the watchdog thread or
  in the crash filter.
- **`send.sendOne` feedback branch, `upload.writeFeedbackEnvelope`**: sender
  thread or CLI only.
- **`resourcesdir.envDirHasSentinel`** (`os/resourcesdir.zig:139-145`): one
  `access` call when `GHOSTTY_RESOURCES_DIR` is inherited. Callers:
  `global.zig:165` (once per process, including each CLI run from inside a
  pane, where the release build used to return with no I/O) and
  `apprt/win32/ViewerPane.zig:5409` (once per viewer pane, cached in
  `resources_dir`). Tens of microseconds per process; not filed.
- **`self_exe.stableExePathAlloc`, `stableExeDirPathAlloc`,
  `sbs_root.*`, `path_env.remove`**: called when a registration is written
  (`url_scheme.zig:155`, `PathInstaller.zig:76`, `LocalAgent.zig:1694`, the
  agent's adopt path) and by the uninstaller. Path arithmetic plus one
  `access`.
- **`renderer/Thread.zig` wake path** (`:821-880`): same code as audit-6
  apart from the shift.
- **Unchanged files**: audit-6's clean list stands for `crash.windows.init`,
  `setContext`, `config/Config.zig`, `os/open.zig`, `Surface.paceCallback`,
  `Exec.execCommand`, `page_pool.zig`, `PageList.zig`, `wake_coalesce.zig`,
  `read_coalesce.zig`.

## Not covered

- No measurement. PA-C20's first-frame cost, PA-C24's wake rate, PA-C26's
  launch cost and PA-C27's share of idle wakeups are unmeasured.
- `src/renderer/` beyond the lines this area's ids cite belongs to area R.
- `src/apprt/win32/` was read only for `hang_watchdog.zig`,
  `crash_auto_send.zig`, the two `App.zig` call sites, the
  `resourcesDir` call in `ViewerPane.zig` and the `lockPriority` sites.
  The new callers of `reusable_thread` (`DirectoryProbe.zig`,
  `AgentIntegration.zig`) are other areas'. `src/apprt/gtk/` and
  `src/remote/` were not read.
- Whether a system sleep and resume can make one probe episode look 10 s
  long (a false hang report, and so a dump write on resume) was not traced.
- `src/build/` and `src/cli/` were not audited.

## Task hygiene

- **Line numbers:** T3298's title cites `renderer/Thread.zig:744`; `consume`
  is at `:836` now. T3299 cites `:735-738`; the error return is at
  `:827-830`. T3067, T3100 and T3141 carry pre-audit-6 `generic.zig` lines
  (the audit-6 table's lines are still exact). T3301's title cites
  `Exec.zig:1681` (HEAD `:1676`) and T3303's `:1635-1650` (HEAD
  `:1629-1644`). T4136's `App.zig` and `crash_auto_send.zig` lines moved
  (see C26).
- **T3228:** still counts "render posts" that T3061 removed (carried from
  audit-4).
- **T4136:** can note the two new sources of crash-folder files (T4104,
  T4113).
- **Orphaned note (carried):** `sendOverflow`'s per-message notify, now at
  `termio/mailbox.zig:261`.

## Summary

- **Fixed (all rounds):** 10. C01-C10. None newly fixed this round: no PA-C
  task closed between 20800f5d47 and 12df5318b0, and no commit touched the
  code any open id cites.
- **Fixed (incomplete):** 1. C15 (2b92c79da, T3068); the 1 KiB slice is
  T3228.
- **Still open:** 15. C11 (T3065), C12 (T3066), C13, C14 (T3067), C16
  (T3069), C17 (T3099), C18 (T3100), C19 (T3149), C20 (T3141), C21
  (T3301), C22 (T3302), C23 (T3303), C24 (folded into T3298), C25 (T3875),
  C26 (T4136).
- **Changed:** 0. **Wrong:** 0.
- **New:** 1. PA-C27 (P3, from T4104).
- **Regressions from fixes:** none. The two fixes that touched this area
  (T3008, T3009, both area M's) add work only on teardown and drop paths.
- **Open P0:** none. **Open P1:** none in this area; every open item is P2
  or P3.
