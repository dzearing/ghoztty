# Audit-7, area I: IPC and the agent (T4138)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-07
- **Audit: audit-7, a re-audit of `../audit-6/I-findings.md`** (PA-I01..PA-I30)
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)
- **Input:** `../audit-6/I-findings.md`, `../audit-6.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-6; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git diff --stat 20800f5d47 12df5318b0` and `git log` over `src/remote`,
   `src/os`, `src/termio`, `src/cli`, `src/apprt/ipc`, `src/apprt/ipc.zig`,
   `src/apprt/win32/Ipc*`, `ipc_*.zig`, `LocalAgent.zig`, `SessionRoster.zig`,
   `agent_*.zig`, `src/agent_main.zig` (audit-6's path list).
2. For each PA id: its task file (status, commits), then the cited code at
   HEAD. Where the file is byte-identical to audit-6's commit
   (`git diff --quiet` per file), audit-6's lines hold and the row says
   "file unchanged"; a sample of those cites was re-read at HEAD
   (`foreground.zig:110-117`, `pipe_stream.zig:205-208`,
   `os/ipc_client.zig:189-195`, `server.zig:1645`, `:1830-1836`,
   `session.zig:1504-1511`, `:1288-1295`, `:1911-1913`, `agent_log.zig:83-95`,
   `grid_snapshot.zig:130`, `tcp_dial.zig:180`, `agent/main.zig:172-189`,
   `:506`). Where the file changed, the cite was carried through the diff and
   re-read.
3. Every commit that touched the area's files was read as a diff (10 commits).
4. New findings only from lines read at HEAD.

## What moved since audit-6

**No PA-I task closed.** All 19 open area-I tasks (T3023, T3024, T3026-T3031,
T3148, T3158, T3165-T3167, T3244, T3315, T3870-T3873, T4133) are still `todo`
with no commits; T3075 (which carries PA-I30) and T3876 are also still `todo`.
Two area-M tasks whose code lives on this area's paths closed and are
verified below (T3006 = PA-M06, T3008 = PA-M08). The 128 commits since audit-6
put 1,153 added lines into 25 files of the path list; most of it is the
side-by-side install (T4117-T4175):

| File | Change | Commit / task |
|---|---|---|
| `src/apprt/ipc/screen_tail.zig` (new), `core_terminal.zig`, `read_tail.zig`, `verbs.zig` | `+read` formats only a suffix of the screen that tails like the whole dump | 6f2b5b9d69 (T3006) |
| `src/os/reusable_thread.zig` (+60) | `Handle.detach`; a job is freed by whichever of the handle and the worker lets go last | 1ca3165c11 (T3008) |
| `src/apprt/win32/DirectoryProbe.zig`, `AgentIntegration.zig` (outside the path list, same commit) | five `std.Thread.spawn(.{})` sites moved to `worker_pool.spawn` + `detach` | 1ca3165c11 (T3008) |
| `src/apprt/win32/IpcServer.zig` (+19) | `deinit`'s wait for the listeners is bounded at 20 s | 1d3a3c3153 (T4144) |
| `src/apprt/win32/ipc_stall_report.zig` (+30) | the pure budget for the above | 1d3a3c3153 (T4144) |
| `src/remote/agent/holder_image.zig` (new), `pty_holder_child.zig` (+42) | under the side-by-side install a holder runs from a frozen copy of the agent image in `<root>\holder\` | 3f1c8d0fae (T4120) |
| `src/apprt/win32/LocalAgent.zig`, `agent/adopt.zig`, `os/self_exe.zig`, `os/sbs_root.zig` (new), `os/path_env.zig` | the Run entry, link handler and PATH entry name the root launcher | 8335fad825 (T4119), bb669d36dd (T4157) |
| `src/apprt/win32/agent_upgrade.zig`, `agent/single_instance.zig` (+8), `LocalAgent.zig` | a forced takeover refuses to kill the root launcher | 56d0cd5cab (T4159) |
| `src/os/resourcesdir.zig` (+67) | an inherited `GHOSTTY_RESOURCES_DIR` is trusted only if its terminfo sentinel is still there | be3668ba0f (T4175) |
| `src/apprt/win32/ipc_report_problem.zig` (new), `IpcHandlers.zig` (+6) | a Debug-only `report-problem` seam | eda434c8a3 (T4113) |
| `src/termio/mailbox.zig`, `message.zig`, `Thread.zig` | undelivered messages free what they own | b7a35b8f71 (T3009, area M) |

Unchanged since audit-6 (byte-identical, so audit-6's line numbers hold):
`agent/session.zig`, `agent/server.zig`, `agent/mux.zig`,
`agent/foreground.zig`, `agent/proc.zig`, `agent/pty_host.zig`,
`agent/pty_child.zig`, `agent/pty_host_proto.zig`, `agent/agent_log.zig`,
`agent/web_tunnel.zig`, `agent/heap_stats.zig`, `agent/grid_snapshot.zig`,
`agent/holder_adopt.zig`, `connection.zig`, `protocol.zig`, `client_mux.zig`,
`pipe_stream.zig`, `relay_dial.zig`, `ssh_transport.zig`, `tcp_dial.zig`,
`os/ipc_client.zig`, `os/thread_stack.zig`, `ipc_pipe_io.zig`,
`ipc_remote_window.zig`, `ipc_session_await.zig`, `ipc_list.zig`,
`IpcRegistry.zig`, `agent_session_count.zig`, `SessionRoster.zig`,
`termio/Remote.zig`, `terminal/PageList.zig`, `src/agent_main.zig`, all of
`src/cli`.

Line shifts in the files that did change: `IpcServer.zig` +19 from line 298;
`LocalAgent.zig` +9 from 1026, +15 from 1599, +18 from 1670;
`single_instance.zig` +1 from 158, +9 from 1215; `pty_holder_child.zig` +1
from 53, about +24 from 933; `IpcHandlers.zig` +1 from 23, +6 from 179;
`agent/main.zig` +1 from 3362 (the test block only).

## Verdicts

Confidence is high (cited lines read at HEAD or file byte-identical to the
commit audit-6 read, mechanism traced) unless a row says otherwise.
"Unchanged" means the mechanism and the code are as audit-6 left them.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1860`, `agent/main.zig:1888`, `:2302`, `:2362`, `agent/web_tunnel.zig:152` (files unchanged or test-only change); `IpcServer.zig:271`, `:461` (was `:442`); `single_instance.zig:1041` (was `:1040`) | Every agent and IPC-server spawn still passes `thread_stack.config`. T3008 moved five app-side `.{}` sites onto the pool, whose threads use `thread_stack.config` (`reusable_thread.zig:61`). PA-I30's site is still `.{}` | n/a | T3015 stays closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`, `:188-194`, `:276-278`; `connection.zig:4545`, `:1327`, `:1560`; `tcp_dial.zig:461` (files unchanged) | Still one parse per DATA frame on the pump | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:181-189` (re-read at HEAD); `server.zig:889-911`, `:960-972` (file unchanged) | One allocation and one copy per chunk | n/a | closed; regression stays PA-I22 |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:467-495`, `:500-505`, `:550-560`, `:566-582` (file unchanged) | Block copies | n/a | closed |
| PA-I05 | fixed (incomplete), unchanged | `session.zig:1768-1810`; still under the store lock: `server.zig:1645` + `:1781`, `:2758-2767`, `session.zig:3268` (files unchanged) | Same residue as audit-6 | computed: one 16 KiB batch parse at most per waiter | T3165, T3166, T3148 all still todo P2 |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1865`, `:1872`, `:1888`, `:1977-1982`, `:3268` (file unchanged) | History still serialised under the store lock and written whole | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-374`, `:384-428` (file unchanged); `pty_holder_child.zig:846-852` (`waitProcessExit`, was `:845-851`; re-read) | n/a | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112`, `:124-158`, `:99` -> `:206-220` (file unchanged); `IpcServer.zig:459-481` (`runRemoteDial`, was `:440-462`), `:531-534` (was `:512-515`); `tcp_dial.zig:180` (`tcpConnectToHost`, no timeout; re-read) | Token renewal is still HTTP on the GUI thread near expiry; the TCP connect still has no timeout | inferred: one renewal round trip of GUI freeze near expiry; OS connect timeout (about 21 s) of one worker and one of 16 listeners | T3167 still todo P2 |
| PA-I09 | still open | `foreground.zig:111-117` (re-read); `session.zig:2443`, `:1901`, `:1954-1961`, `:2185`; `proc.zig:1346-1373`; `connection.zig:1467-1479`; `tcp_dial.zig:372-387` (files unchanged) | Nothing moved | quoted (audit-4): 10.7M cycles per shared walk | T3023 still todo P2; the title still names the separate 1 s / 5 s walks that 342064c1c merged |
| PA-I10 | still open | `IpcServer.zig:424-443` (`awaitSessions`: post `:430`, wait `:431`, sleep `:441`; was `:405-424`; re-read); `ipc_session_await.zig:34`, `:37` (file unchanged) | Code unchanged, only moved by T4144's 19 lines | computed: up to 200 GUI posts per `+new-window` / `+split` | T3024 unchanged |
| PA-I11 | fixed (e4bfd30f5, T3105), strengthened | `ipc_pipe_io.zig:33`, `:109-111`, `:116-133` (file unchanged); `IpcServer.zig:58` (`instance_count`), `:326` (cancel, was `:307`), `:498`, `:510` (bounded reads, were `:479`, `:491`), `:582-586` (`readFailed`), `:658-663` (`writeFramed`) | Reads and writes still bounded. T4144 also bounded quit's wait for the listeners at 20 s (`IpcServer.zig:307-320`, `ipc_stall_report.zig:79`): one `Timer` and one clock read per 1 ms pass of a loop that runs only at shutdown | n/a | closed |
| PA-I12 | still open | `pipe_stream.zig:205-208` (re-read), `:254-255`, `:281-282`, `:420-421`; `os/ipc_client.zig:189-195` (re-read); `ipc_pipe_io.zig:80-86` (files unchanged) | One event created and closed per pipe I/O | computed: 2 syscalls per I/O | T3026 unchanged |
| PA-I13 | still open | `LocalAgent.zig:90` (`poll_interval_ms = 100`), `:1321` (spawn wait loop, was `:1312`), `:1366` (a second 100 ms loop), `:610` (`Child.run --version`) | T4119/T4159 touched `agentBinary` and `terminateAgent` only | computed: up to 100 ms of avoidable wait per cold start; one process spawn per upgrade check | T3027 unchanged |
| PA-I14 | fixed (incomplete), unchanged | `server.zig:228`, `:910-916`, `:1025-1032`; not bounded: `connection.zig:2054-2084`, `server.zig:1830-1836`, `:2624-2627`, `:949-952`, `:933-935` (files unchanged) | Same state | inferred | T3028 stays todo P2 |
| PA-I15 | still open (inferred) | `pty_host.zig:424-427`; `session.zig:1106-1111` (files unchanged) | Still not measured. T4120 changes which image the lingering holder runs from, not how long it lives | inferred: 50-65 MB per exited session until its pane closes | T3029 unchanged |
| PA-I16 | still open | `pty_child.zig:944-1015`, `:803-823` (file unchanged; `CloseHandle` sites re-listed, none on `self.pid`) | Still no `CloseHandle` on `self.pid` | computed: one handle per session | T3030 unchanged |
| PA-I17 | still open | `grid_snapshot.zig:130` (re-read), `:161-186`; `session.zig:1013-1022`; `terminal/PageList.zig:40` (files unchanged) | Unchanged; the ceiling is decided (T2901), lazy creation and the 4-page preheat are what remain | quoted (`grid_snapshot.zig:119-129`): about 6 MiB per session with the ring | T3031 unchanged |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` (file unchanged) | n/a | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `protocol.zig:2825`, `:2853`, `:2916`; `agent/mux.zig:123-146`, `:150-188` (files unchanged) | Agent mux still re-encodes inbound frames. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), unchanged | `server.zig:1830-1836` (under `:1645`; re-read), `:2603-2608`, `:2624-2627` (file unchanged) | One frame the size of the gap, allocated and copied under the store lock | computed: up to 2 MiB under the lock | T3165 |
| PA-I21 | fixed (incomplete), unchanged | `server.zig:2717-2751`, `:2758-2767`, `:924-930`; `session.zig:1800-1804` (files unchanged) | One pass still moves up to 4 MiB under the store lock | computed: 64 allocations and block copies per pass | T3148 todo P2 |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (re-read at HEAD) | Release agent and holders still on `smp_allocator` | quoted (audit-6.md): agent base 17.4 MB, unchanged in baseline-6 | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2616`, `:2619`; `session.zig:979`, `:1071`, `:1045-1053` (files unchanged) | Unchanged | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open | `proc.zig:1333`, `:1352-1353`, `:1378-1403`; `server.zig:233`, `:2742`, `:1832`, `:2605` (files unchanged) | Unchanged | inferred | T3315 todo P3 |
| PA-I25 | still open; one more trigger | `agent/agent_log.zig:83-142` (re-read `:83-95`), `src/agent_main.zig:19-25`, `server.zig:1858` under `:1645`, `holder_adopt.zig:170-173` (files unchanged); new lines `holder_image.zig:115`, `:224` and `pty_holder_child.zig:923` | `agent_log.zig` unchanged: each line still reopens the directory and the file. T4120 added three lines, all rare (a stage failure, the once-per-build "froze the holder image", a frozen-image spawn failure) and all outside the store lock | inferred: about ten syscalls per line | T3870 todo P3; no new note needed |
| PA-I26 | still open | `server.zig:3116-3160`, `:3180-3183`, `:1132-1216`; `web_tunnel.zig:163-198`, `:435-484`, `:77-86`; `protocol.zig:1813` (files unchanged) | Still no Zig client half | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `web_tunnel.zig:152`, `:490-492`, `:495` (file unchanged) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1133`, `:1171`, `:1197`, `:1132-1216` (file unchanged) | Unchanged. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058` (`beat_slice_ms = 1000`, was `:1057`), `:1060-1074` (`run`), `:1102-1105` (`beatWaitMs`), `:699` (`heartbeat_interval_ms`); `agent/main.zig:506`; `session.zig:1911-1913` (reaper, file unchanged). All re-read | Code unchanged, moved one line by T4159's import. Baseline-6 measured the agent's idle wake-ups at 2.2 -> 3.1 per second, which is the +0.9/s this id computed | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | still open | `apprt/win32/agent_session_count.zig:116` (`std.Thread.spawn(.{}, worker, ...)`; file unchanged, re-read) | Unchanged. T3008 did not touch this site. The pool it extended (`worker_pool.spawn`, then `join` as this code already does at `:115`) is now a one-line fix here: small stack and no thread create per question | computed: 16 MB of commit for the life of each worker, at most one at a time, only while Settings is open | T3075 todo P2 (its note lists the site); add "use `worker_pool.spawn`" to the note |

## Review of the commits that touched the area

No commit closed a PA-I task. Two closed area-M tasks on this area's paths.

### 6f2b5b9d69 (T3006, PA-M06): `+read` formats only the end of the screen

- **Claim:** `+read --lines=N` no longer formats the whole scrollback on the
  UI thread under the renderer lock.
- **Verified, fixed.** `verbs.read` passes `line_count` (`verbs.zig:182`) to
  `CoreTerminal.dumpScreen` (`core_terminal.zig:36`, `:54`), which calls
  `screen_tail.dump` (`screen_tail.zig:43-62`). The first guess formats
  `lines + active rows + 64` rows up from the bottom (`:54`), starting at a
  row that begins a line and holds text (`lineStartAbove`, `:66-74`); it
  widens by 4x only when the dump holds too few lines (`:59-60`). For the
  default 50 lines on an 80-row pane that is about 200 rows instead of up to
  50k (computed): roughly 24 KB formatted instead of about 6 MB (quoted from
  the task title for the old size).
- `dumpScreen` has exactly one caller (`verbs.zig:182`); no other IPC verb
  dumps a whole screen (`dumpTextLocked` no longer appears under
  `src/apprt/win32` or `src/apprt/ipc` except in a comment).
- **What remains, by design, not a finding:** the work is still on the UI
  thread under the renderer lock, now bounded by N. Three inputs still format
  everything: `--lines` at or above the screen's line count; one logical line
  that soft-wraps across more rows than the widening reaches before the top
  (a `cat` of a minified file); and a failed guess costs its own formatting
  again, at most 1/3 more than the final pass (computed from the 4x step,
  `:60`). All attempts stay in the request's arena until the reply is built.
- The Mac shares `core_terminal.zig`, so both frontends got it.

### 1ca3165c11 (T3008, PA-M08): the chooser poll and agent-setup checks reuse a parked thread

- **Claim:** the machine chooser's directory fetch (every 5 s while the
  chooser is open, `chooser_refresh.zig:15`) and the agent-setup checks stop
  creating an OS thread each.
- **Verified, fixed.** `DirectoryProbe.zig:158` and
  `AgentIntegration.zig:159`, `:175`, `:386`, `:515` call
  `worker_pool.spawn` and then `detach` (`DirectoryProbe.zig:163`,
  `AgentIntegration.zig:163`, `:179`, `:391`, `:520`). `Handle.detach`
  (`reusable_thread.zig:218-220`) drops one of the job's two references and
  the worker drops the other after it parks (`:169-177`, `:198-199`), so a
  detached job is freed exactly once on either order. Pool threads are
  created with `thread_stack.config` (`:61`, `:116`), so these five sites
  also stop committing 16 MB each while they run (they were T3075 sites).
- **Costs it adds, all negligible:** one page-allocator create and destroy
  per job (`reusable_thread.zig:51`, `:93`; one `VirtualAlloc` /
  `VirtualFree` pair per 5 s tick), and one more `info` log line per fetch
  (`DirectoryProbe.zig:177`), so two lines per tick while the chooser is
  open. Not filed.
- **One thing to know:** these jobs share the "viewer-worker" pool
  (`worker_pool.zig:27`, `max_idle = 16`). `installThread` and
  `migrateThread` can hold a pool thread for a long install; the pool then
  creates another, so nothing waits. No cost found.

### 3f1c8d0fae (T4120): frozen holder images

- `pty_holder_child.win.open` (`pty_holder_child.zig:902-932`) now asks
  `holder_image.resolve` which image to spawn. Outside a side-by-side
  install `sbsRootFor` returns null on string work alone
  (`holder_image.zig:75-80`, `:176`) and the cost is one extra `dupe`.
  Inside one: **PA-I31** below.
- Both callers run the spawn outside the store lock (`server.zig:1426`
  before the lock at `:1452`; `:2466` between the unlock at `:2437` and the
  lock at `:2479`), so the new file work stalls only the connection that
  asked.

### 1d3a3c3153 (T4144): bounded IPC shutdown

- See PA-I11. Shutdown only. On give-up the listeners, their pipes and the
  server are deliberately not freed (`IpcServer.zig:311-319`); the process is
  exiting. No runtime cost.

### 8335fad825 (T4119), 56d0cd5cab (T4159), bb669d36dd (T4157)

- `agentBinary(arena, true)` (`LocalAgent.zig:1688-1697`) adds one
  `access()` per `writeAutostart` (`:1240`), once per agent start. The spawn
  path passes `false` and is unchanged.
- `checkPidImage` adds one `selfExePath` and a string compare
  (`single_instance.zig:1219-1225`), reached only when the single-instance
  guard is already held by someone else (`:850`). `terminateAgent` adds a
  string compare on the forced-restart path.
- `path_env.remove` is uninstall-only.

### be3668ba0f (T4175): the resources directory check

- `resourcesDir` now makes one `access()` of
  `<share>\terminfo\ghostty.terminfo` when `GHOSTTY_RESOURCES_DIR` is set
  (`resourcesdir.zig:131-145`). That is every process started inside a
  Ghoztty pane, including every CLI verb. One file-existence syscall per
  process start (computed); the alternative it replaces was a wrong folder.
  Area C owns `resourcesdir.zig`; not filed.

### eda434c8a3 (T4113), b7a35b8f71 (T3009)

- T4113: `ipc_report_problem.zig` is compiled out of release builds
  (`enabled = build_config.is_debug`, `:26`); the `IpcHandlers.handleSeam`
  branch is comptime-false there.
- T3009 (area M): `termio.Message.deinit` runs only for messages that will
  never be handled (teardown, a draining thread, a dropped send). The two
  `pop` loops in `Mailbox.deinit` run once per pane close. No cost on the
  send or drain paths.

## New findings

| Id | Pri | Finding | Introduced by | Suggested task |
|---|---|---|---|---|
| PA-I31 | P3 | Under the side-by-side install the agent hashes its whole image on the first session it opens, copies it to `<root>\holder\` once per build with a write-through rename, and keeps one agent-sized file per update that nothing deletes yet | 3f1c8d0fae (T4120) | new P3 task, or a note on T4121 for the disk half |

### PA-I31: staging the frozen holder image (P3)

- **Where:** `agent/holder_image.zig:142-161` (`ownDigest`: reads the whole
  agent image in 64 KiB pieces through XxHash64, once per agent process,
  under `digest_mutex`), `:175-226` (`frozen`: `access` of the launcher
  `:182`, `statFile` of the target `:188`, then `makePath` `:192`,
  `copyFile` `:204`, `MoveFileExW(MOVEFILE_WRITE_THROUGH)` `:215`);
  called from `agent/pty_holder_child.zig:911-918` on every holder spawn;
  reached from `server.zig:1426` (OPEN) and `:2466` (relaunch).
- **Thread and frequency:** the agent connection's reader thread, outside
  the store lock.
  - Every OPEN or relaunch under a side-by-side install: three path
    syscalls (`productExePathAlloc`, `access`, `statFile`) and three small
    allocations. Tens of microseconds (inferred).
  - The first OPEN of each agent process: one full read and hash of the
    agent image, even when the frozen file is already there (`:184` runs
    before `:188`).
  - The first OPEN of each build (so once after every update): a full copy
    of the agent image, a flushed rename, and then the first
    `CreateProcessW` of an executable file the machine has never run.
- **Cost:** the Debug agent image in `zig-out` is 11.4 MiB (read from the
  file listing); the release image is smaller and was not sized. Computed:
  one image-sized read per agent start; one image-sized read plus write per
  update. Inferred, not measured: a few to a few tens of milliseconds for
  the hash, and tens to low hundreds of milliseconds for the copy, the
  write-through rename and the antivirus scan of a new `.exe`, all added to
  the first new pane after an update. Other panes' output is not stalled
  (no store lock); other requests on the same connection wait behind it.
  Disk: one agent-sized file per update that ever opened a session, kept
  until T4121's collector exists (T4121 is `todo`; its note of 2026-12-06
  already names these files). Memory: holders no longer share image pages
  with the agent, because they map a different file; at most one image's
  worth of shared pages more, while any holder of that build lives
  (inferred).
- **Trigger:** only when the agent runs from `<root>\app-<v>\` with the
  launcher above it. That is the layout `Ghoztty-Setup.exe` installs since
  e21cfac34d (T4162) and the one MSI installs migrate to (T4165), so it is
  the release default going forward. Never in `zig-out`, a portable unpack
  or a test binary.
- **Why P3:** once per update and once per agent start, tens of
  milliseconds on one pane open; the disk half has an owner.
- **Fix:** stage the image off the OPEN path: at agent start on a worker
  thread (the agent knows its own image then), so the first pane never
  waits for the copy. Skip the hash when a file named for this build is
  already known: record the digest beside the image at install time or key
  the cache on the agent's file size and write time, so an agent restart
  does not re-read the image. Keep the no-overwrite rule.
- **Risk:** low; every failure already falls back to the agent's own image.
- **Overlap:** T4121 owns deleting old holder images. Area M may count the
  per-build disk and the unshared image pages.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1504-1511`)
  still calls `self.liveCount()` (`:1288-1295`) with no lock held.
  `session.zig` is byte-identical to audit-6's commit; the task is `todo`
  with no commits.
- **T3006 (PA-M06) and T3008 (PA-M08) are verified fixed** by 6f2b5b9d69 and
  1ca3165c11; see the commit reviews. They are area M's ids; reported here
  because their code is on this area's paths.
- No new correctness defect was found in the commits read.

## Checked and found clean

- **`screen_tail.dump`:** bounded by `lines`; the widening loop ends at the
  top of the screen (`:58`), so it cannot spin.
- **`reusable_thread` detach:** two references, two releases, no path frees
  twice or leaks; a worker over `max_idle` exits after `finish`
  (`:198-200`).
- **`holder_image` outside a side-by-side install:** string checks and one
  `dupe` per spawn.
- **`IpcServer.deinit`:** the 20 s bound is shutdown-only.
- **`checkPidImage`, `terminateAgent`, `agentBinary`:** rare paths, one
  syscall or less each.
- **`ipc_report_problem.zig`:** Debug only.
- **`termio` mailbox drain:** teardown and drop paths only.
- **Agent output path, attach path, writer, mux, ConPTY relay, web tunnel,
  the client link, the CLI client:** every file byte-identical to audit-6's
  commit.

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher, `Ghoztty-Setup`
and the update applier (install path, not this area); `crash_auto_send.zig`
and `src/crash/`; `MachineChooser.zig` beyond the poll timer and the
`DirectoryProbe.start` call; `AgentIntegration.zig` beyond its spawn sites;
`src/apprt/gtk/` and the Linux-only paths; the macOS code paths of the shared
agent; the release size of the agent image; and anything that needs a
measurement to decide (the real cost of PA-I31's first open after an update,
the power cost of PA-I29, the typical size of PA-I28).

## Summary

Counts over the 30 existing ids:

- **fixed since audit-6:** 0
- **fixed (all rounds):** 7 (PA-I01, I02, I03, I04, I07, I11, I18)
- **fixed (incomplete):** 7 (PA-I05, I06, I08, I14, I19, I20, I21), all
  unchanged
- **still open:** 16 (PA-I09, I10, I12, I13, I15, I16, I17, I22, I23, I24,
  I25, I26, I27, I28, I29, I30)
- **changed:** 0 in mechanism. Two rows carry a note: PA-I11 (quit's wait
  for the listeners is now bounded too, T4144) and PA-I25 (three more rare
  log lines from T4120, none under the store lock)
- **wrong:** 0
- **new:** 1 (PA-I31, P3)

Nearby ids verified for area M: PA-M06 fixed by 6f2b5b9d69 (T3006), PA-M08
fixed by 1ca3165c11 (T3008).

Regressions from a fix commit: none this round. PA-I29 (from T2916) and
PA-I22 (from T3017) are still open.

Tracker corrections this implies:

- File PA-I31 as a P3 task (stage the frozen holder image off the OPEN path
  and stop re-hashing on every agent start); T4121 already owns the disk
  half.
- T3075 (PA-I30): note that `worker_pool.spawn` + `join` is now the fix for
  `agent_session_count.zig:116`, and that T3008 removed
  `DirectoryProbe.zig:155` and four `AgentIntegration.zig` sites from its
  list.
- T3023 (PA-I09): the title still names the separate 1 s / 5 s walks.
- T3024, T3027, T3167: line cites moved (`IpcServer.zig` +19,
  `LocalAgent.zig:1312` -> `:1321`); mechanism unchanged.
- T3876: still open; nothing to change.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22
(T3244), the PA-I05 / I06 / I20 / I21 / I23 remainders (T3165, T3166,
T3148), PA-I08 remainder (T3167), PA-I09 (T3023), PA-I10 (T3024), PA-I12
(T3026), PA-I13 (T3027), PA-I14 (T3028), PA-I15 (T3029), PA-I16 (T3030),
PA-I17 (T3031), PA-I19 remainder (T3158), and PA-I30 through T3075.
