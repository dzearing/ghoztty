# Audit-6, area I: IPC and the agent (T3877)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-05
- **This is audit-6, a re-audit of `../audit-5/I-findings.md`** (PA-I01..PA-I28;
  `../audit-1..4/I-findings.md` used only for the original descriptions)
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** `../audit-5/I-findings.md`, `../audit-5.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-5; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git diff --stat 5eaac0760a 20800f5d47` and `git log` over `src/remote`,
   `src/os`, `src/termio`, `src/cli`, `src/apprt/ipc`, `src/apprt/win32/Ipc*`,
   `ipc_*.zig`, `LocalAgent.zig`, `SessionRoster.zig`, `src/agent_main.zig`.
2. For each PA id: its task file (status, commits), then the cited code at
   HEAD. Where the file is byte-identical to audit-5's commit
   (`git diff --quiet` per file), audit-5's lines hold and the row says
   "file unchanged"; a sample of those cites was re-read at HEAD. Where the
   file changed, the cite was carried through the diff and re-read.
3. Every commit that touched the area's files was read as a diff.
4. New findings only from lines read at HEAD.

## What moved since audit-5

**No PA-I task closed.** All 17 open area-I tasks (T3023, T3024, T3026-T3031,
T3148, T3158, T3165-T3167, T3244, T3315, T3870-T3873) are still `todo` with no
commits. T3876 (the `freeUnlinked` unlocked walk) is also still `todo`. The
605 commits since audit-5 put 1,509 added lines into 15 files of the area;
most of it is Settings, hover-test and crash-report work:

| File | Change | Commit / task |
|---|---|---|
| `src/apprt/win32/IpcServer.zig` (+45) | The listener's wait for the GUI thread logs when a request is slow (first at 5 s, then every 10 s), and says whether it is queued or in its handler; a Debug-only handler-delay test seam | 834d4684a5 (T2934) |
| `src/apprt/win32/ipc_stall_report.zig` (new) | The pure policy for the above | 834d4684a5 (T2934) |
| `src/remote/agent/single_instance.zig` (+55) | The heartbeat ticker waits in 1 s slices and decides from a monotonic clock, instead of one 10 s wait | 68b61599c5 (T2916) |
| `src/remote/tcp_dial.zig` (+10), `src/apprt/win32/LocalAgent.zig` | `dialPipeTimeoutReport` takes a PIPE_BUSY budget; the local-agent dial passes 1 s instead of the 10 s default | 68b61599c5 (T2916) |
| `src/apprt/win32/LocalAgent.zig` (+25), `agent_session_count.zig` (new, outside the diff path list but owned by `LocalAgent`) | A `SessionCountProbe`: Settings asks the live shared connection for `LIST_SESSIONS` on a worker thread; `noteSharedAgent` records the agent version for crash reports | 8f1f7d9ff0 (T2687), 5e695f395f (T4102) |
| `src/remote/agent/grid_snapshot.zig` (+22), `grid_snapshot_budget.zig` (new) | `createWithLimit` (test use only; the agent still passes `max_scrollback_bytes`); tests that weigh the snapshot against the ring; the 4 MiB ceiling is kept on purpose | 49cfe19226 (T2901) |
| `src/remote/agent/holder_adopt.zig` (+8) | One `info` line per adopted session at agent start | f2a9641f01 (T4089) |
| `src/cli/crash_report.zig` (+111) | `+crash-report --send`; the list skips sent and declined reports | 6532f7b8b0 (T4090), 202287ebfa (T4103) |
| `src/apprt/win32/ipc_hover.zig`, `ipc_settings.zig`, `ipc_shortcut_guide.zig` | Test and automation verbs: hover capture, Settings state dumps | T2896, T4005, T3981, T2678, T2699, T2700, T3907, T3910, T2667 |
| `src/apprt/ipc/shell_folder.zig` (new) | Pure string logic for per-shell starting folders (no process spawn, no I/O) | T3905-T3910 |
| `src/os/open.zig` | Linux AppImage only | 9bc87ffb73 (T3797) |

Unchanged since audit-5 (byte-identical, so audit-5's line numbers hold):
`agent/session.zig`, `agent/server.zig`, `agent/main.zig`, `agent/mux.zig`,
`agent/foreground.zig`, `agent/proc.zig`, `agent/pty_host.zig`,
`agent/pty_child.zig`, `agent/pty_holder_child.zig`,
`agent/pty_host_proto.zig`, `agent/agent_log.zig`, `agent/web_tunnel.zig`,
`agent/heap_stats.zig`, `connection.zig`, `protocol.zig`, `client_mux.zig`,
`pipe_stream.zig`, `relay_dial.zig`, `ssh_transport.zig`,
`os/ipc_client.zig`, `ipc_pipe_io.zig`, `ipc_remote_window.zig`,
`ipc_session_await.zig`, `ipc_list.zig`, `IpcHandlers.zig`,
`IpcRegistry.zig`, `termio/Remote.zig`, `terminal/PageList.zig`,
`src/agent_main.zig`.

Line shifts in the files that did change: `IpcServer.zig` +1 from line 34,
+5 from 133, +9 from 154, +10 from 250, +41 from 520; `LocalAgent.zig` +2
from 47, +13 from 70, +18 from 138, +19 from 1373; `tcp_dial.zig` +6 from
290; `grid_snapshot.zig` +8 from 122, +20 from 161.

## Verdicts

Confidence is high (cited lines read at HEAD or file byte-identical to the
commit audit-5 read, mechanism traced) unless a row says otherwise.
"Unchanged" means the mechanism and the code are as audit-5 left them.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1860`, `agent/main.zig:1888`, `agent/web_tunnel.zig:152` (files unchanged); `IpcServer.zig:271`, `:442`; `single_instance.zig:1040` | Every agent and IPC-server spawn still passes `thread_stack.config`. A new app-side spawn does not: PA-I30 | n/a | T3015 stays closed. T3075 (app `.{}` workers) still todo |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`, `:188-194`, `:276-278`; `connection.zig:4545`, `:1327`, `:1560` (files unchanged); `tcp_dial.zig:461` (was `:455`) | Still one parse per DATA frame on the pump | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:181-189`; `server.zig:889-911`, `:960-972` (files unchanged) | One allocation and one copy per chunk | n/a | closed; regression stays PA-I22 |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:467-495`, `:500-505`, `:550-560`, `:566-582` (file unchanged) | Block copies | n/a | closed |
| PA-I05 | fixed (incomplete), unchanged | `session.zig:1768-1810`; still under the store lock: `server.zig:1645` + `:1781`, `:2758-2767`, `session.zig:3268` (files unchanged) | Same residue as audit-5 | computed: one 16 KiB batch parse at most per waiter | T3165, T3166, T3148 all still todo P2 |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1865`, `:1872`, `:1888`, `:1977-1982`, `:3268` (file unchanged) | History still serialised under the store lock and written whole | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-374`, `:384-428`; `pty_holder_child.zig:845-851` (files unchanged) | n/a | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112`, `:124-158`, `:99` -> `:206-220` (file unchanged); `IpcServer.zig:440-462` (`runRemoteDial`, was `:430-452`), `:512-515` (was `:502-505`); `tcp_dial.zig:180` (`tcpConnectToHost`, no timeout) | Token renewal is still HTTP on the GUI thread near expiry; the TCP connect still has no timeout | inferred: one renewal round trip of GUI freeze near expiry; OS connect timeout (about 21 s) of one worker and one of 16 listeners | T3167 still todo P2 (its card now names the connect timeout) |
| PA-I09 | still open | `foreground.zig:111-117`; `session.zig:2443`, `:1901`, `:1954-1961`, `:2185`; `proc.zig:1346-1373`; `connection.zig:1467-1479` (files unchanged); `tcp_dial.zig:372-387` (was `:366-381`) | Nothing moved | quoted (audit-4): 10.7M cycles per shared walk | T3023 still todo P2; the title still names the separate 1 s / 5 s walks that 342064c1c merged |
| PA-I10 | still open | `IpcServer.zig:405-424` (`awaitSessions`: post `:411`, sleep `:422`; was `:395-414`); `ipc_session_await.zig:34`, `:37` (file unchanged) | Code unchanged, only moved. T2934's `waitReporting` is not used on this path (`poll.done.wait()` at `:412`) | computed: up to 200 GUI posts per `+new-window` / `+split` | T3024 unchanged |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:109-111`, `:116-133` (file unchanged); `IpcServer.zig:58` (`instance_count`), `:307` (cancel), `:479`, `:491` (bounded reads), `:563-567` (`readFailed`), `:639-644` (`writeFramed`) | Reads and writes still bounded by `pipe_io.io_timeout_ms`. T2934 changed only the wait for the GUI thread, which was and stays unbounded by design | n/a | closed |
| PA-I12 | still open | `pipe_stream.zig:205-208`, `:254-255`, `:281-282`, `:420-421`; `os/ipc_client.zig:189-195`; `ipc_pipe_io.zig:80-86` (files unchanged) | One event created and closed per pipe I/O | computed: 2 syscalls per I/O | T3026 unchanged |
| PA-I13 | still open | `LocalAgent.zig:90` (100 ms, was `:77`), `:1312` (spawn wait loop, was `:1292-1293`), `:610` (`Child.run --version`, was `:591`) | T2916 touched a neighbouring path (the PIPE_BUSY budget of `dialExisting`, `:1376`), not these | computed: up to 100 ms of avoidable wait per cold start; one process spawn per upgrade check | T3027 unchanged |
| PA-I14 | fixed (incomplete), unchanged | `server.zig:228`, `:910-916`, `:1025-1032`; not bounded: `connection.zig:2054-2084`, `server.zig:1830-1836`, `:2624-2627`, `:949-952`, `:933-935` (files unchanged) | Same state | inferred | T3028 stays todo P2 |
| PA-I15 | still open (inferred) | `pty_host.zig:424-427`; `session.zig:1106-1111` (files unchanged) | Still not measured | inferred: 50-65 MB per exited session until its pane closes | T3029 unchanged |
| PA-I16 | still open | `pty_child.zig:944-1015`, `:803-823` (file unchanged) | Still no `CloseHandle` on `self.pid` | computed: one handle per session | T3030 unchanged |
| PA-I17 | still open; size now measured in-tree | `grid_snapshot.zig:130` (`max_scrollback_bytes`, was `:122`), `:161-186` (`create` -> `createWithLimit`, was `:153-165`); `session.zig:1013-1022`; `terminal/PageList.zig:40` | T2901 measured the trade and kept the 4 MiB ceiling on purpose; the agent's behaviour is byte-for-byte the same (`create` passes `max_scrollback_bytes`, `:162`) | quoted (`grid_snapshot.zig:119-129`, T1442/T2901): about 6 MiB per session with the ring; page memory bounded by ceiling + 1 MiB (asserted, `grid_snapshot_budget.zig:333-334`) | T3031: cite T2901's decision; what is left to decide is lazy creation and the 4-page preheat, not the ceiling |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` (file unchanged) | n/a | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `protocol.zig:2825`, `:2853`, `:2916`; `agent/mux.zig:123-146`, `:150-188` (files unchanged) | Agent mux still re-encodes inbound frames. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), unchanged | `server.zig:1830-1836` (under `:1645`), `:2603-2608`, `:2624-2627` (file unchanged) | One frame the size of the gap, allocated and copied under the store lock | computed: up to 2 MiB under the lock | T3165 |
| PA-I21 | fixed (incomplete), unchanged | `server.zig:2717-2751`, `:2758-2767`, `:924-930`; `session.zig:1800-1804` (files unchanged) | One pass still moves up to 4 MiB under the store lock | computed: 64 allocations and block copies per pass | T3148 todo P2 |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (re-read at HEAD) | Release agent and holders still on `smp_allocator` | quoted (audit-5.md): agent base 17.4 MB | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2616`, `:2619`; `session.zig:979`, `:1071`, `:1045-1053` (files unchanged) | Unchanged | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open | `proc.zig:1333`, `:1352-1353`, `:1378-1403`; `server.zig:233`, `:2742`, `:1832`, `:2605` (files unchanged) | Unchanged | inferred | T3315 todo P3 |
| PA-I25 | still open; one more trigger | `agent/agent_log.zig:83-142`, `src/agent_main.zig:19-25`, `server.zig:1858` under `:1645` (files unchanged); new line `holder_adopt.zig:170-173` | `agent_log.zig` unchanged: each line still reopens the directory and the file. T4089 added one `info` line per adopted session at agent start; it runs outside the store lock (`holder_adopt.zig:164`), so the under-lock part is as before | inferred: about ten syscalls per line; now also N lines for N adopted sessions, once per agent start after an update | T3870 todo P3 |
| PA-I26 | still open | `server.zig:3116-3160`, `:3180-3183`, `:1132-1216`; `web_tunnel.zig:163-198`, `:435-484`, `:77-86`; `protocol.zig:1813` (files unchanged) | Still no Zig client half (`viewer_fetch` / `web_request` appear only in `agent/server.zig`, `agent/web_tunnel.zig`, `protocol.zig`) | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `web_tunnel.zig:152`, `:490-492`, `:495` (file unchanged) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1133`, `:1171`, `:1197`, `:1132-1216` (file unchanged) | Unchanged. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |

## Review of the commits that touched the area

No commit closed a PA task. Three commits change runtime behaviour in the
area and one of them is a latency fix outside the PA list.

### 68b61599c5 (T2916): wedged-agent dial and the heartbeat

- **Claim 1, the dial:** `dialExisting` now passes
  `probe_busy_budget_ms = 1000` (`LocalAgent.zig:81`, `:1376`) through
  `tcp_dial.dialPipeTimeoutReport` (`tcp_dial.zig:297`, `:307`) to
  `pipe_stream.dialHandleWithin` (`pipe_stream.zig:511-543`, which waits
  `WaitNamedPipeW` in slices up to the budget). **Real fix:** a suspended
  agent whose one pending instance is taken now costs the GUI thread 1 s of
  PIPE_BUSY wait instead of 10 s (quoted, commit and `LocalAgent.zig:72-80`).
  Every other caller keeps the 10 s default (`tcp_dial.zig:280`). No new cost
  on the healthy path: a free instance returns from the first `CreateFileW`.
- **Claim 2, the heartbeat:** the ticker now wakes every `beat_slice_ms`
  (1 s) and beats when a monotonic clock says 10 s have passed
  (`single_instance.zig:1057-1073`). It does what it says for the resume
  case. **Cost added: PA-I29**, nine extra idle wake-ups per 10 s in every
  agent daemon.
- `beatWaitMs` cannot return 0 unless a beat is due and never spins
  (`:1101-1104`, `@max(1, ...)`).

### 834d4684a5 (T2934): the slow-request report

- `serveOne` waits through `waitReporting` (`IpcServer.zig:511`,
  `:535-558`). Per request on the normal path: one `Timer.start`, one
  `timer.read`, one `timedWait` in place of `wait`, and one atomic store on
  the GUI thread (`:670`). Two clock reads per request (computed);
  negligible beside the pipe I/O. `actionOf(body)` runs only when a line is
  logged. A request that is slow leaves at most one line per 10 s.
- The test delay is compiled to 0 outside Debug
  (`ipc_stall_report.zig:32`); the `if` at `IpcServer.zig:671` is one load.
- No regression found. It does not fix a PA item (PA-I10's poll is a
  different wait).

### 8f1f7d9ff0 (T2687): the session count in Settings

- `SettingsWindow.snapLive` (`SettingsWindow.zig:924-940`) calls
  `session_count.maybeAsk` on every `refresh` (`:953-954`). The probe allows
  one question in flight and one per 2 s
  (`agent_session_count.zig:37`, `:57-61`), sends `LIST_SESSIONS` on a worker
  with a 1.5 s bound (`:33`, `:130`), and posts the window a message; the
  message's `refresh` (`SettingsWindow.zig:4596-4598`) cannot re-ask because
  the gap is restarted at the answer (`agent_session_count.zig:142`). No
  loop, nothing on the GUI thread, nothing while Settings is closed.
- **Cost added: PA-I30** (the worker is spawned with `.{}`).
- `LocalAgent.deinit` joins the worker first (`LocalAgent.zig:212`): at most
  1.5 s at app exit against a wedged agent, only when a question is out.

### 49cfe19226 (T2901): history depth

- Tests and a comment; `createWithLimit` is reached with a different limit
  only from `grid_snapshot_budget.zig`. Runtime unchanged. The decision it
  records (keep 4 MiB) settles the ceiling half of PA-I17.

### f2a9641f01 (T4089), 5e695f395f (T4102)

- T4089: one log line per adopted session; see PA-I25.
- T4102: `noteSharedAgent` copies the agent version into the crash context
  once per shared-connection install (`LocalAgent.zig:1489-1491`).
  Negligible.

### 6532f7b8b0 (T4090), 202287ebfa (T4103): crash reports

- `+crash-report --send` is a one-shot CLI verb that uploads over HTTP in
  the CLI process (`cli/crash_report.zig`, `runSend`). The list path reads
  the crash directory twice (`readNames`, then the iterator). Not on any
  IPC or agent path. The launch-time auto-send lives in
  `apprt/win32/crash_auto_send.zig`, outside this area.

## New findings

| Id | Pri | Finding | Introduced by | Suggested task |
|---|---|---|---|---|
| PA-I29 | P3 | The agent's heartbeat thread now wakes once a second instead of once every 10 s, doubling the idle agent's timer wake-ups | 68b61599c5 (T2916) | new P3 task |
| PA-I30 | P3 | The Settings session-count worker is spawned with `.{}`, so each question commits a 16 MB stack for the worker's life | 8f1f7d9ff0 (T2687) | add the site to T3075 |

### PA-I29: the heartbeat ticker wakes every second (P3)

- **Where:** `agent/single_instance.zig:1057` (`beat_slice_ms = 1000`),
  `:1059-1073` (`run`), `:1101-1104` (`beatWaitMs`), `:698`
  (`heartbeat_interval_ms = 10_000`); started for every daemon role at
  `agent/main.zig:506` (callers `:292`, `:311`, `:344`, `:353`). The other
  1 Hz wake: `session.zig:1911-1913` (`reaperLoop`).
- **Mechanism:** before T2916 the ticker slept in one 10 s timed wait and
  woke only to write the file. Now it wakes every second, reads the
  monotonic clock, and goes back to sleep nine times out of ten. Audit-5
  recorded the idle agent as "one wake a second" (the reaper); it is now two
  threads at 1 Hz, not aligned with each other.
- **Cost (computed):** +0.9 wake-ups/s per agent daemon (0.1 -> 1.0 on this
  thread; about 1.1 -> 2.0 for the idle local agent). Each wake is one clock
  read and one timed wait, a few microseconds of CPU; the cost is the wake
  itself (the package leaves its idle state twice a second instead of once),
  on a process that runs for the whole login session. Not measured.
  Confidence high on the count, medium on what it costs in power.
- **Trigger:** always, in every running agent daemon (local, `--listen`,
  relay). Holders do not run a heartbeat.
- **Fix:** beat from the reaper's existing 1 s tick (it already wakes; keep
  the monotonic "is a beat due" test there), and drop the heartbeat thread;
  or keep the thread and wait on a deadline that survives a suspend (a
  waitable timer with an absolute due time) so it wakes once per beat.
- **Risk:** low. The reaper holds the store lock for part of its tick; the
  beat must be written outside it so a stuck lock does not also stop the
  heartbeat (or that is the wanted signal - decide in the task).
- **Overlap:** area C/M idle-CPU baselines count agent wake-ups
  (`t3111-idle-cpu.md`).

### PA-I30: the session-count worker commits a 16 MB stack (P3)

- **Where:** `apprt/win32/agent_session_count.zig:116`
  (`std.Thread.spawn(.{}, worker, ...)`); called from
  `SettingsWindow.zig:932`; the rule it misses: `src/os/thread_stack.zig:1-16`.
- **Mechanism:** the PA-I01 mechanism, on a new site. Zig 0.15.2 passes the
  default 16 MB `stack_size` to `CreateThread` as the initial commit
  (quoted, `thread_stack.zig:3-8`). Every other spawn in the area passes
  `thread_stack.config`.
- **Cost (computed):** 16 MB of commit charge for the life of each worker:
  milliseconds against a healthy agent, up to 1.5 s against a wedged one. At
  most one worker at a time, at most one per 2 s, only while Settings is
  open and refreshing. Plus one thread create and join per question.
- **Fix:** pass `thread_stack.config`. Better: reuse `SessionRoster`'s
  worker, which already asks the same connection the same question.
- **Risk:** trivial.
- **Overlap:** T3075 owns the app's `.{}` spawn sites; add this one to its
  list rather than filing a new task.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1504-1511`)
  still calls `self.liveCount()` (`:1288-1295`, iterates `by_id` and
  dereferences every `*Session`) with no lock held. `session.zig` is
  byte-identical to audit-5's commit; the task is `todo` with no commits.
- No new correctness defect was found in the commits read.

## Checked and found clean

- **`waitReporting`:** see the T2934 review. Two clock reads per request.
- **`dialHandleWithin` on a healthy agent:** no wait; the budget is spent
  only on PIPE_BUSY.
- **`shell_folder.zig`:** string parsing only; it builds a `wsl.exe --cd`
  command line and never runs one.
- **`ipc_hover.zig`, `ipc_settings.zig`, `ipc_shortcut_guide.zig`:**
  test and automation verbs. `capture-hover` sleeps on the GUI thread by
  design while it waits for a composed frame; no user path calls it.
- **`grid_snapshot.zig`:** `create` is one extra call frame.
- **`+crash-report`:** CLI process only.
- **Settings session count:** no polling, no dial, no agent start
  (`sharedConnectionIfLive` only).
- **Agent output path, attach path, writer, mux, holder, ConPTY relay, web
  tunnel:** all files byte-identical to audit-5's commit.
- **`termio/Remote.zig`, `connection.zig`, `client_mux.zig`:** unchanged.

**Not covered:** `apprt/win32/crash_auto_send.zig` and `src/crash/` (launch
path, not this area), `SettingsWindow.zig` beyond `snapLive` and the
session-count message, `agent_recovery.zig` / `agent_upgrade.zig`,
`src/apprt/gtk/` and the Linux-only paths, `os/open.zig`'s AppImage change,
the hover-capture internals, the macOS code paths of the shared agent, the
agent-side cost of `LIST_SESSIONS` itself (unchanged code, not re-traced),
and anything that needs a measurement to decide (the power cost of PA-I29,
the typical size of PA-I28).

## Summary

Counts over the 28 existing ids:

- **fixed since audit-5:** 0
- **fixed (all rounds):** 7 (PA-I01, I02, I03, I04, I07, I11, I18)
- **fixed (incomplete):** 7 (PA-I05, I06, I08, I14, I19, I20, I21), all
  unchanged
- **still open:** 14 (PA-I09, I10, I12, I13, I15, I16, I17, I22, I23, I24,
  I25, I26, I27, I28)
- **changed:** 0 in mechanism. Two rows carry a note: PA-I17 (the ceiling
  was measured and kept by T2901) and PA-I25 (one more log line per adopted
  session, outside the lock)
- **wrong:** 0
- **new:** 2 (PA-I29, PA-I30, both P3)

Regressions from a fix commit: PA-I29 is a cost added by T2916's heartbeat
change. PA-I22 (from T3017) is still open.

Tracker corrections this implies:

- File PA-I29 as a P3 task (heartbeat wake-ups).
- T3075: add `agent_session_count.zig:116` (PA-I30).
- T3031 (PA-I17): cite T2901; the ceiling is decided, the preheat and lazy
  creation are what remain.
- T3870 (PA-I25): add the `holder_adopt.zig:170` line to the list of
  per-line opens.
- T3023 (PA-I09): the title still names the separate 1 s / 5 s walks.
- T3876: still open; nothing to change.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22
(T3244), the PA-I05 / I06 / I20 / I21 / I23 remainders (T3165, T3166,
T3148), PA-I08 remainder (T3167), PA-I09 (T3023), PA-I10 (T3024), PA-I12
(T3026), PA-I13 (T3027), PA-I14 (T3028), PA-I15 (T3029), PA-I16 (T3030),
PA-I17 (T3031), PA-I19 remainder (T3158).
