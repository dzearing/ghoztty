# Audit-6, area C: shared Zig core (T3877)

- **Date:** 2026-12-05
- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/` and `src/remote/`: `src/Surface.zig`, `src/termio/`,
  `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/os/`,
  `src/crash/`, `src/pty.zig`, plus the shared parts of `src/renderer/` that
  the area's findings cite)
- **Audit:** audit-6, a re-audit of `../audit-5/C-findings.md`
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** `../audit-5/C-findings.md` (PA-C01..PA-C25), `../audit-5.md`
  (PA id to task map), the task files under `../../windows-parity-tasks/`
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, test or app run; every verdict below comes from reading the code at
  HEAD and the source diff since audit-5.

## Method

1. `git diff --stat 5eaac0760a 20800f5d47 -- src ':!src/apprt' ':!src/remote'`
   and `scripts/perf-baseline.ps1` to see which files moved; `git log`
   subjects for each.
2. Every PA-C task file's `status:` and `commits:` read. **No PA-C task
   closed since audit-5** (T3065, T3066, T3067, T3069, T3099, T3100, T3141,
   T3149, T3228, T3298, T3301, T3302, T3303, T3875 are all `todo` with no
   commits).
3. The hot-path files have an **empty diff**: `src/Surface.zig`,
   `src/termio/`, `src/terminal/`, `src/font/`, `src/input/`, `src/pty.zig`,
   `src/os/agent_exec_argv.zig`, `src/os/hostname.zig`,
   `renderer/link.zig`, `renderer/State.zig`, `renderer/wake_coalesce.zig`,
   `renderer/pace.zig`. Audit-5's line numbers in them are still exact; the
   cited lines were read again at HEAD for every open id and spot-read for
   the fixed ones.
4. `renderer/Thread.zig` and `renderer/generic.zig` changed (area R's
   commits); the full diff of both was read and every cite in them re-pinned.
5. The rest of the area diff (`src/crash/`, `src/config/Config.zig`,
   `src/os/open.zig`, `src/datastruct/split_tree.zig`, `src/build/`) read
   for new cost; callers in `src/apprt/win32/` followed only as far as
   needed to learn the thread and the frequency.
6. Costs are the tasks' own measurements where quoted; nothing was measured
   this turn.

## What moved since audit-5

`git diff --stat` over the area: 34 files, +3685 / -183, of which 15 files
are `src/renderer/` (area R) and 9 are `src/crash/` and its CLI. 605 commits
since audit-5; 26 touch the area. None touches the terminal, termio, font or
input code.

| File | Change | Task / commit |
|---|---|---|
| `scripts/perf-baseline.ps1` (+45) | `-Exe` was silently ignored (`$exe` is `$Exe` in PowerShell), so every earlier A/B measured the repo's own build; fixed, `-PrintExe` added. `-Compare` scores a pre-T3169 `viewer.open.growth` against `growth_vs_warm`. | T3880 (90bb6b969a), T3881 (bc8ba1b270) |
| `src/crash/upload.zig` (new, 770), `send.zig` (new, 148), `auto_send.zig` (new, 106), `minidump_redact.zig` (new, 397), `windows_report.zig` (+204), `windows.zig` (+248), `dir.zig`, `main.zig`; `src/cli/crash_report.zig` (+111) | Crash reports can be sent: by `+crash-report --send`, and by the next launch (send / ask / nothing). The crash filter copies a log tail and redacts the dump. One launch-time read on the GUI thread: PA-C26. | T4090 (6532f7b8b0), T4102 (5e695f395f), T4103 (202287ebfa), T4107 (8d09f7b191) |
| `src/config/Config.zig` (+24) | The `crash-reports` setting and its enum. Parse time only. `:1222` (`session-persistence`) did not move. | T4103 |
| `src/os/open.zig` (+100) | The Linux opener's environment (snap, AppImage). `openerEnv` returns null on Windows before any environment copy (`:77-81`). | T3797 (9bc87ffb73) |
| `src/datastruct/split_tree.zig` (+70) | The debug diagram is skipped for a deep tree (two float divides in `format`). Log path only. | T3779 (f18aae3aac) |
| `src/build/GhosttyLauncher.zig` (new), `build/Config.zig`, `build/main.zig` | Build steps for the side-by-side launcher. The launcher's own source is `src/apprt/win32/sbs_launcher_main.zig` (area A). | T4117 (6d4c2b883b) |
| `src/renderer/Thread.zig` (+46) | Area R's: a collect timer for the asynchronous thumbnail readback (`:116`, `:660-689`). Shifts the wake path this area cites. | T2930 (0365df128f) |
| `src/renderer/generic.zig` (+217 / -69) | Area R's: asynchronous `heroSnapshot` (T2930), exact snapshot waits for the reflow (T4017), `faultBeforeDraw` (T4040), GTK `dropReleasedFrameRefs` (T3775, comptime absent on win32). | area R |
| `src/renderer/cell.zig`, `OpenGL.zig`, `comp_*.zig`, `gl_*.zig`, `opengl/` | Area R's: row lists kept across a resize (T2978/T3010), no re-present of an unchanged frame (T2977), no depth/stencil (T2981), pane composition tree by default (T4015). Not reviewed here. | area R |
| `src/viewer/*.css`, `*.js` | Viewer assets (feedback composer removed). | T3960, T3962 |
| **No change** | `src/Surface.zig`, `src/termio/` (all), `src/terminal/` (all), `src/font/` (all), `src/input/` (all), `src/pty.zig`, `os/agent_exec_argv.zig`, `os/hostname.zig`, `renderer/link.zig`, `renderer/State.zig`, `renderer/wake_coalesce.zig`, `renderer/pace.zig`, `renderer/message.zig`. | |

Line shifts since audit-5: `src/renderer/Thread.zig` +6 from 113, +11 from
286 to 650, +46 after (`wakeupCallback` 746 -> 792, `paceDelayMs` 920 ->
966). `src/renderer/generic.zig` +5 from 59, +14 from 286, +23 from 1603,
more past 2031 (the `heroSnapshot` rewrite). `src/apprt/win32/Surface.zig`
(cited for `lockPriority`) -15 near 6850, -11 near 7580. Every other cited
file: no shift.

## Verdicts

Confidence is "high" where the cited lines were read at HEAD and the
mechanism traced end to end. Cost column: quoted (a task's own measurement),
computed (from constants in the code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | **fixed** (high) | `src/Surface.zig:2438`, `:4034`, `:6209`; `src/input/key_mods.zig:99-101` | dacab7bec, files unchanged. | n/a | T3058 stays closed. |
| C02 | **fixed** (high) | `scripts/perf-baseline.ps1` | 74539ebe0. The script's `-Exe` override was broken until 90bb6b969a (T3880), which affects A/B runs, not the counters C02 added. Gap stands as PA-C22. | n/a | T3059 stays closed. |
| C03 | **fixed** (high) | `termio/Exec.zig:1591`, `:1621` (top-up), `:1629-1644` (coalescing wait), `:1674` (`painted` check), `:1684` (`topUp`); `termio/read_coalesce.zig:22-49` | 09c94632b, files unchanged. Residuals PA-C21, PA-C23 stand. | quoted (T3060: batches 29.2k -> 647/s) | T3060 stays closed. |
| C04 | **fixed** (high) | `termio/stream_handler.zig:187-190`; `termio/Termio.zig:1106-1115`, `:1124-1126`, `:1145`, `:1188`; `renderer/Thread.zig:807` (`consume`); `renderer/wake_coalesce.zig:41-58` | 5059acb10. Coalescing intact; only `Thread.zig` shifted (+46). The capped-pane weakness is PA-C24. | quoted (T3061: 31.5k/s -> 119 notifies/s) | T3061 stays closed. |
| C05 | **fixed** (high) | `src/pty.zig:422` | 09c94632b, file unchanged. | n/a | T3062 stays closed. |
| C06 | **fixed** (high) | as audit-3 (`src/font/` unchanged) | fb7b961ec. | n/a | T3011 stays closed. |
| C07 | **fixed** (high) | `src/Surface.zig:3671`; font files as audit-3 | fb7b961ec. | n/a | T3011 stays closed. |
| C08 | **fixed** (high) | `src/Surface.zig:5944`, `:5952-5982`; `terminal/hard_wrap.zig:268` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C09 | **fixed** (high) | `src/Surface.zig:5952`; `src/input/Link.zig:58-63` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C10 | **fixed** (high) | `src/Surface.zig:5880`, `:6259-6282` | ccc103ce7, unchanged. | n/a | T3064 stays closed. |
| C11 | **still open** (high) | `src/Surface.zig:6323` (unconditional `queueRender`), `:6358-6360` (drag dispatch), `:6466`, `:6475` (`select` with no compare); `terminal/Screen.zig:2414-2428` | Files unchanged. `select` still untracks, tracks and sets `dirty.selection` with no equality check. | inferred: one full rebuild per mouse event during a drag | T3065 (todo, P2) as written. |
| C12 | **still open** (high) | `src/Surface.zig:4016-4019` (KAM), `:4047-4048`, `:4153-4154`, `:4528-4530`, `:4605-4606`; the apprt's priority read now at `apprt/win32/Surface.zig:6844` | Core file unchanged: three to four plain `mutex.lock` cycles per key event, none with `lockPriority`. | inferred: a keystroke can queue behind the drain's 1 KiB lock cycles during a flood | T3066 (todo, P2) as written. |
| C13 | **still open** (high) | `font/shaper/harfbuzz.zig:137-148` (exclusive grid lock across `harfbuzz.shape`); `renderer/generic.zig:3770-3774`, `:4040-4043` (cache miss -> `shape`) | Font files unchanged; generic re-pinned. | inferred | T3067 (todo, P2); update generic lines. |
| C14 | **still open** (high) | `font/shaper/run.zig:75`, `:306-310`; `harfbuzz.zig:265-298`; `generic.zig:3732-3733` (run iterator fills the buffer), `:3770` (cache consulted after) | As C13. | inferred | T3067 as written. |
| C15 | **fixed (incomplete)** (high) | `termio/Remote.zig:2331`, `:2362-2391` (handoff gated on `hasPriorityWaiters` at `:2388`); still `:2703` (`slice_bytes = 1024`), `:2735` (512 chunks per wake). `lockPriority` sites at HEAD: `apprt/ipc/core_terminal.zig:39`, `apprt/win32/Surface.zig:6844`, `:7572`, `:7660`, `renderer/generic.zig:1758` | 2b92c79da, file unchanged. The open half stands: one lock cycle per 1 KiB. | computed: 512 lock cycles per 512 KiB wake | T3068 stays closed. T3228 (todo, P2) owns the slice size. |
| C16 | **still open** (high) | `termio/stream_handler.zig:1301-1443` (`isLocal` at `:1357`, `setPwd` and the surface message at `:1426-1434`); `os/hostname.zig:98-110` | Files unchanged. | inferred | T3069 (todo, P2) as written. |
| C17 | **still open** (high) | `src/Surface.zig:2433-2463` (`dirty.clear` at `:2455`); key path `:4034-4056` | Unchanged. | inferred: one full rebuild per real modifier press and release | T3099 (todo, P2) as written. |
| C18 | **still open** (high) | `renderer/link.zig:63`, `:83`; `renderer/generic.zig:1897-1903` (seams), `:1931` (`renderCellMap`) | link.zig unchanged; generic shifted +23. | inferred | T3100 (todo, P2); update generic lines. |
| C19 | **still open** (high) | `font/WindowsFontIndex.zig:118-126`, `:152-166`, `:351-363`; `font/SharedGridSet.zig:180`, `:195` | `src/font/` unchanged. | inferred (task quotes 60-75 ms) | T3149 (todo, P2) as written. |
| C20 | **still open** (high on mechanism; cost still unmeasured) | `renderer/generic.zig:1433` (`idle_release_ns` = 3 s), `:1505` (`releaseFrameResources`), `:1554-1621` (`releaseFramesNow`: atlas release `:1588`, `frame.resize(1, 1)` `:1597`), `:2269-2273` (redraw after release), `:2368` (target resized back) | The only new line in the path is GTK's `dropReleasedFrameRefs` (`:1606-1611`, comptime absent on win32). T2981 (no depth/stencil) makes the re-created target smaller; it is still re-created. The `OpenGL.zig` cites are area R's to re-pin. | unmeasured | T3141 (todo, P2, shared with PA-R20); update lines. |
| C21 | **still open** (high) | `termio/Exec.zig:1581` (64 KiB buffer), `:1621`, `:1641`, `:1676` (`processOutput` of the whole fill); `termio/Termio.zig:1106-1115`; `termio/Remote.zig:2390` (still the only caller of `yieldToPriorityWaiters` outside `State.zig`) | Files unchanged. | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 (todo, P3) as written. |
| C22 | **still open** (high) | `scripts/perf-baseline.ps1:116` (`-BusyPersistence` still an opt-in switch), `:1429-1434` (busy app start; shifted +33); `config/Config.zig:1222` | Script changed, but not here: `coalesce_waits_per_s` is still not parsed (no match in the script), and the default busy run is still persistence off. T3880 adds a second measurement fact: the busy `cpu_s` of one binary varies about 1.5x between runs (T3886, todo). | measurement gap | T3302 (todo, P2) as written; T3886 beside it. |
| C23 | **still open** (high) | `termio/Exec.zig:1629-1644`; `termio/read_coalesce.zig:38-49` | Files unchanged. | computed: up to 1 ms on a burst's tail | T3303 (todo, P3) as written. |
| C24 | **still open** (high on mechanism) | `renderer/Thread.zig:807` (`consume`), `:824-829` (pace check, timer armed, return), `:966-975` (`paceDelayMs`); `renderer/pace.zig:34`, `:37` | Folded into T3298 at audit-5; T3298 is `todo` with no commit. The code is the same apart from the +46 shift. | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 (todo, P2); update lines (its title still says `:744`). |
| C25 | **still open** (high on mechanism) | `src/Surface.zig:1252-1269`; `src/os/agent_exec_argv.zig:51-77`, `:79-104`, `:106-109` (`statFile`), `:179-186` (PATH and PATHEXT read before the WSL check) | Files unchanged. | inferred: 10-30 ms once per such pane open, unbounded on a dead network PATH entry | T3875 (todo, P3) as written. |

## Changed items

None. No mechanism or size moved under any open id: the files they live in
have an empty diff, apart from the two renderer files where only line
numbers moved.

## Fix-commit review

No commit since audit-5 claims a fix for a PA-C id. The commits below claim
a perf or measurement fix and touch files this area cites.

### T3880, 90bb6b969a (perf-baseline `-Exe`): correct

`perf-baseline.ps1:484-498`: the override is resolved before the default,
so `$exe` is no longer overwritten. The task's interleaved A/B (base 10.8 s,
head 11.7 s mean, inside base's own 8.9-13.4 s spread) retires audit-5's
"busy CPU doubled" reading: there is no regression in this area's parse
path behind it. Two follow-ups are open and are not this area's code: T3885
(re-check earlier `-Exe` A/B conclusions) and T3886 (the busy metric's 1.5x
run-to-run spread). No new cost: script only.

### T3881, bc8ba1b270 (viewer growth compare): correct, script only

`-Compare` scores like against like when one document predates the T3169
control tab. No app code.

### T2930, 0365df128f (asynchronous thumbnail readback): area R's; the wake path it shares is unharmed

Read because it edits `renderer/Thread.zig`. `armHeroSnapCollect`
(`Thread.zig:660-665`) arms one timer only while a capture is in flight;
`heroSnapCollectInMs` (`generic.zig:2621-2627`) returns null otherwise, so
an idle pane gains no timer. While a capture is in flight the renderer
thread polls every 1 ms for 16 ms, then every 8 ms until the 1 s stale
bound. `heroSnapCallback` notifies the wakeup directly (`:680`) with
`force_frame` set, so it is not held by the pace cap and does not go
through the coalescing flag. Nothing here changes C04 or C24. Sizing the
poll is area R's.

### T2978/T3010 (1915807420), T2977 (face99a07e), T2981 (69b5de77f6), T2980 (1e1a8d5051): area R's

Renderer and memory fixes for PA-R and PA-M ids in `renderer/cell.zig` and
`renderer/OpenGL.zig`. Not reviewed here; none touches a line a PA-C id
cites except as noted under C20.

### Old note still open

`wakeupCallback` returns `.rearm` on a wait error at `Thread.zig:798-801`,
before `consume` at `:807`. Owned by T3299 (todo, P3).

## New findings

### PA-C26: every launch lists the crash folder on the GUI thread with one file stat per entry, before it checks whether anything could be sent (P3)

- **Where:** `src/apprt/win32/App.zig:2593` (`announceCrashReopen`, in
  startup after the first window exists), `:13621` (`crash_auto_send.begin`);
  `src/apprt/win32/crash_auto_send.zig:58-75` (`resolveDsn` and
  `pendingAuto` both run before `auto_send.decide`), `:149-153`;
  `src/crash/send.zig:28-34` (`readNames`); `src/crash/dir.zig:22-33`
  (`openDirAbsolute` with `.iterate`), `:47-63` (`next`: `dir.statFile` at `:58`, per
  file entry, for an `mtime` this caller never reads);
  `src/crash/upload.zig:204-242` (`pendingImpl`);
  `src/crash/auto_send.zig:48-57` (`decide`).
- **Mechanism:** `begin` gathers all of `decide`'s inputs first, so the
  directory is opened and enumerated on every launch, including when
  `crash-reports = never`, and including when no collector DSN is
  configured (the state of any build without one, where `decide` returns
  `.nothing` whatever the folder holds). `ReportIterator.next` stats each
  file by name: on Windows that is an open, a query and a close per file.
  Each name is duplicated into an arena and put through a hash map. The
  config doc for `crash-reports` says a report is never deleted, and a
  crash now leaves up to four files (`.txt`, `.dmp`, `.log`, and a sent or
  declined marker), so the folder only grows. When the answer is `send`,
  the upload itself runs on its own thread after a 3 s delay and is not
  part of this cost.
- **Cost:** inferred, not measured: one directory open plus about 30-100
  microseconds per file (more with on-access scanning). A user with no
  crash history pays a failed or empty directory open, tens of
  microseconds. A box with 50 recorded crashes (about 200 files) pays
  roughly 6-20 ms, once per launch, on the GUI thread just after the first
  window appears.
- **Trigger frequency:** once per app launch. Never per frame or per byte.
- **Fix:** in `begin`, return before the folder read when the setting is
  `never` or no DSN resolves (both are known without I/O); list names
  without the per-file stat (a `readNames` that uses the directory
  iterator directly); or move the whole decision to the sender thread and
  post the ask back.
- **Introduced by:** 202287ebfa (T4103); the stat is `crash/dir.zig`'s
  older iterator, first given a launch-time caller by this commit.
- **Shared with Mac:** `crash/send.zig`, `upload.zig` and `dir.zig` are
  shared; the launch-time caller is Windows only at HEAD.
- **Cross-area:** the call site is in `src/apprt/win32/` (area A may report
  the same line).
- **Priority:** P3. Launch only, small for most users, grows with crash
  history.
- **Confidence:** high on the mechanism; cost inferred.

## Checked and found clean

- **`crash.windows.init`** (`crash/windows.zig:167-177`): one
  `GetTickCount64`, one environment lookup and two copies at startup.
  `tail_buf` (256 KiB, `:136`) is static and untouched until a crash.
- **`crash.windows.setContext`** (`:141-143`; `windows_report.zig:95-103`):
  two callers, both one-off (`App.zig:13577` on an update relaunch,
  `LocalAgent.zig:1490` when the agent version is learned). Two atomic
  stores and a bounded copy.
- **Crash-time work** (`writeLogTail`, `redactMapped`, `writeDump`,
  `crash/windows.zig:332-556`): runs only in the crash filter.
- **The send thread** (`crash_auto_send.zig:229-290`): its own thread, a
  page-backed arena, starts after 3 s; retries back off 15 s and 60 s and
  stop after three attempts per report.
- **`gl_report.peekForCrash`**: a pointer read, crash path only.
- **`config/Config.zig`**: one enum field; no per-frame reader.
- **`os/open.zig` `openerEnv`** (`:77-81`): returns null on Windows before
  `getEnvMap`; the Windows open path is unchanged.
- **`datastruct/split_tree.zig`** (`:1573-1576`): inside the debug
  `format` only.
- **`renderer/Thread.zig` wake path** (`:792-851`): same code as audit-5
  apart from the shift; the T2930 timer is separate from it.
- **Unchanged files**: audit-5's clean list stands for `Surface.paceCallback`,
  `termio/Thread.zig`, `Exec.execCommand`, `mailbox.zig`, `page_pool.zig`,
  `PageList.zig`, `wake_coalesce.zig`, `read_coalesce.zig`.

## Not covered

- No measurement. PA-C20's first-frame cost, PA-C24's wake rate and
  PA-C26's launch cost are unmeasured.
- `src/renderer/` beyond the lines this area's ids cite: `cell.zig`,
  `OpenGL.zig`, `comp_*.zig`, `gl_*.zig` and the T2930 readback path
  belong to area R.
- `src/apprt/win32/` was read only for `crash_auto_send.zig`, the
  `announceCrashReopen` call site and the `lockPriority` sites.
  `src/apprt/ipc/shell_folder.zig` (new) and `sbs_launcher_main.zig` (new)
  are area A's. `src/apprt/gtk/` and `src/remote/` were not read.
- `src/crash/send.zig` `sendOne`, `upload.post` and `minidump_redact` were
  read for the thread they run on, not for their own efficiency: they run
  on the send thread or in the CLI.
- `src/cli/crash_report.zig` is a CLI path and `src/viewer/` is web
  assets; neither was audited.

## Task hygiene

- **Line numbers:** T3298's title cites `renderer/Thread.zig:744`; `consume`
  is at `:807` now. T3299 cites `:735-738`; the error return is at
  `:798-801`. T3067, T3100 and T3141 carry pre-shift `generic.zig` lines;
  the table above has the HEAD ones. T3301's title cites `Exec.zig:1681`
  (HEAD `:1676`) and T3303's `:1635-1650` (HEAD `:1629-1644`); both predate
  audit-5's shift.
- **T3228:** still counts "render posts" that T3061 removed (carried from
  audit-4).
- **T3302:** can note that `-Exe` runs before 90bb6b969a did not measure
  the build they named (T3885).
- **Orphaned note (carried):** `sendOverflow`'s per-message notify at
  `termio/mailbox.zig:248`.

## Summary

- **Fixed (all rounds):** 10. C01-C10. None newly fixed this round: no PA-C
  task closed between 5eaac0760a and 20800f5d47, and no commit touched the
  code any open id cites.
- **Fixed (incomplete):** 1. C15 (2b92c79da, T3068); the 1 KiB slice is
  T3228.
- **Still open:** 14. C11 (T3065), C12 (T3066), C13, C14 (T3067), C16
  (T3069), C17 (T3099), C18 (T3100), C19 (T3149), C20 (T3141), C21
  (T3301), C22 (T3302), C23 (T3303), C24 (folded into T3298), C25 (T3875).
- **Changed:** 0. **Wrong:** 0.
- **New:** 1. PA-C26 (P3, from T4103).
- **Regressions from fixes:** none. Audit-5's suspected busy-CPU
  regression was a measurement artifact (T3880).
- **Open P0:** none. **Open P1:** none in this area; every open item is P2
  or P3.
