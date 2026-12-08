# Audit-8, area I: IPC and the agent (T4194)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-08
- **Audit: audit-8, a re-audit of `../audit-7/I-findings.md`** (PA-I01..PA-I31)
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)
- **Input:** `../audit-7/I-findings.md`, `../audit-7.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-7; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git diff --stat 12df5318b0 5ff1a09fa7 -- src/` and
   `git log --oneline 12df5318b0..5ff1a09fa7` (25 commits, 8 of them code
   commits on this area's paths).
2. The whole source diff of every area file that changed was read:
   `agent/foreground.zig`, `agent/proc.zig`, `agent/session.zig`,
   `agent/server.zig`, `agent/pty_child.zig`, `agent/pty_holder_child.zig`,
   `agent/main.zig`, `connection.zig`, `pipe_stream.zig`,
   `apprt/win32/IpcServer.zig`, `ipc_session_await.zig`, `LocalAgent.zig`,
   the `App.zig` hunks for T3027, `termio/Remote.zig`,
   `termio/bringup_signal.zig` (new).
3. For each PA id: its task file (status, commits), then the cited code at
   HEAD. Cites in changed files were carried through the diff hunks to their
   HEAD line and re-read there. Files with no diff since 12df5318b0 keep
   audit-7's line numbers ("file unchanged").
4. New findings only from lines read at HEAD.

## What moved since audit-7

**Eight PA-I tasks closed**, seven with code and one by decision:

| Task | PA | Commit | What it changed |
|---|---|---|---|
| T3023 | PA-I09 | bea77bb091 | one process-table query per foreground refresh instead of one Toolhelp walk plus an `OpenProcess` per candidate per session (`foreground.zig`, `proc.zig`, `session.zig`) |
| T3024 | PA-I10 | ea2d5023b6 | the held `+new-window` / `+split` reply sleeps on a futex generation counter the remote backend bumps, instead of posting to the GUI thread every 15 ms (`IpcServer.zig`, `termio/bringup_signal.zig`, `termio/Remote.zig`) |
| T3026 | PA-I12 | 1be609e642 | one cached overlapped event per direction per pipe stream (`pipe_stream.zig`) |
| T3027 | PA-I13 | 3e883d1651 | spawn-wait quantum 100 ms -> 10 ms; the `--version` probe runs on a worker (`LocalAgent.zig`, `App.zig`) |
| T3028 | PA-I14 | a8108bd61b | attach and relaunch replay go through the room-checked catch-up path; the app's outbound queue is bounded at 16 MiB (`server.zig`, `connection.zig`) |
| T3029 | PA-I15 | 0b1e8146f7 | the agent hangs up on a holder whose shell's EXIT has arrived, so the holder and its conhost exit (`pty_holder_child.zig`) |
| T3030 | PA-I16 | 32957e5357 | `PtyChild.terminate` closes the shell's process handle (`pty_child.zig`) |
| T3031 | PA-I17 | none (309f836590 is docs only; the task cites 0f71734a42, T3003) | closed by decision: the preheat was already 1 page on Windows |

Still `todo` with no commits: T3148, T3158, T3165, T3166, T3167, T3244,
T3315, T3870, T3871, T3872, T3873, T4133, T4189 (PA-I31), T3075 (PA-I30),
T3876, T4121.

Unchanged since audit-7 (no diff, so audit-7's line numbers hold):
`agent/mux.zig`, `agent/pty_host.zig`, `agent/pty_host_proto.zig`,
`agent/agent_log.zig`, `agent/web_tunnel.zig`, `agent/heap_stats.zig`,
`agent/grid_snapshot.zig`, `agent/holder_adopt.zig`, `agent/holder_image.zig`,
`agent/single_instance.zig`, `protocol.zig`, `client_mux.zig`,
`relay_dial.zig`, `ssh_transport.zig`, `tcp_dial.zig`, `os/ipc_client.zig`,
`os/thread_stack.zig`, `os/reusable_thread.zig`, `ipc_pipe_io.zig`,
`ipc_remote_window.zig`, `ipc_list.zig`, `IpcRegistry.zig`, `IpcHandlers.zig`,
`agent_session_count.zig`, `SessionRoster.zig`, `terminal/PageList.zig`,
`src/agent_main.zig`, all of `src/cli`, all of `src/apprt/ipc`.

Line shifts in the files that did change (old -> HEAD, sampled):
`session.zig` +17 from 210, +22 from 1647, +27 from 2443, +51 from 3268;
`server.zig` +10 from 916, +31 from 1830, +32 from 2437, +33 from 2717;
`connection.zig` +20 from 1222, +33 from 2084, +51 from 4545;
`IpcServer.zig` +1 from 34, +4 from 292, +20 from 443;
`LocalAgent.zig` +96 from 610, +108 from 1240, +119 from 1670;
`pty_holder_child.zig` +37 from 846; `pty_child.zig` +1 from 448, +14 from
944, +21 from 1015; `proc.zig` +23 to +25 from 1347; `pipe_stream.zig` +59
from 227, +63 from 310.

## Verdicts

Confidence is high (cited lines read at HEAD or file unchanged, mechanism
traced) unless a row says otherwise. "Unchanged" means the mechanism and the
code are as audit-7 left them.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1882` (was `:1860`); `agent/main.zig:1888`, `:2302`, `:2362`; `agent/web_tunnel.zig:152`; `IpcServer.zig:272`, `:481`; `single_instance.zig:1041`; `connection.zig:1580` | Every agent and IPC-server spawn still passes `thread_stack.config`. One new `.{}` site was added on the app side: PA-I33 | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`, `:188-194`, `:276-278` (file unchanged); `connection.zig:4596` (was `:4545`), `:1347`, `:1580`; `tcp_dial.zig:461` | Still one parse per DATA frame | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:181-189`; `server.zig:889-911`, `:970-982` (was `:960-972`) | One allocation and one copy per chunk | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:484-512`, `:517-522`, `:567-577`, `:583-599` (all +17) | Block copies | n/a | closed |
| PA-I05 | fixed (incomplete), unchanged | `session.zig:1790-1832`; under the store lock: `server.zig:1655` + `:1791`, `:2791-2800`, `session.zig:3319` | Same residue | computed: one 16 KiB batch parse at most per waiter | T3165, T3166, T3148 still todo P2 |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1887`, `:1894`, `:1910`, `:1999-2004`, `:3319` | History still serialised under the store lock and written whole | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-374`, `:384-428` (file unchanged); `pty_holder_child.zig:883-889` (`waitProcessExit`, was `:846-852`) | n/a | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112`, `:124-158`, `:206-220` (file unchanged); `IpcServer.zig:479-501` (`runRemoteDial`, was `:459-481`), `:551-554`; `tcp_dial.zig:180` | Token renewal still HTTP on the GUI thread near expiry; TCP connect still has no timeout | inferred: one renewal round trip of GUI freeze near expiry; about 21 s of one worker and one of 16 listeners | T3167 still todo P2 |
| PA-I09 | **fixed (bea77bb091, T3023)** | `session.zig:2470-2538` (`refreshForegroundCommands`: shell pids collected `:2495-2500`, one snapshot `:2503`, answered per shell `:2511`); `foreground.zig:128-133`, `:139-178`, `:194-204`; `proc.zig:1369-1398` (`querySystemProcessInformation`); `pty_child.zig:945-954`, `pty_holder_child.zig:796-802` (`foregroundShellPid`) | One `NtQuerySystemInformation` per refresh however many sessions; creation time and image name come from the table, so no `OpenProcess` / `GetProcessTimes` per candidate. What still scales with sessions is one PEB read per shell that has a foreground child (`foreground.zig:198`), which is the answer itself. The refresh takes its own table query on a tick that already took one: PA-I34. The 1 s descendants walk still runs when a remote viewer asks for it (`session.zig:2207-2215`; a local app does not, `connection.zig:1487-1499`), by design | computed: N Toolhelp walks + one handle per candidate per 10 s -> one table query per 10 s | T3023 closed; correct |
| PA-I10 | **fixed (ea2d5023b6, T3024)** | `IpcServer.zig:434-463` (`awaitSessions`: generation read `:440`, post `:443`, sleep `:454`); `termio/bringup_signal.zig:27-54`; `termio/Remote.zig:870-873` (bump in `threadEnter`'s defer, after the flag); `IpcServer.zig:295` (bump on shutdown); readiness is the same flag the bump follows (`IpcHandlers.zig:1136-1148`, `Surface.zig:1782-1787`) | The generation is read before the GUI check, so a settle between the check and the sleep is not lost. A local or viewer pane is ready on the first check. One more `info` line per held reply (`:447`) | quoted (T3024): 1 GUI check when already bound, 2 when it binds during the wait (14x1 + 1x2 over 15 cold verbs); was up to 200 | T3024 closed; correct |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:109-111`, `:116-133` (file unchanged); `IpcServer.zig:59`, `:311-324` (bounded quit), `:330`, `:518`, `:530`, `:602-606`, `:678-683` | Reads, writes and quit's wait still bounded | n/a | closed |
| PA-I12 | **fixed (incomplete) (1be609e642, T3026)** | fixed: `pipe_stream.zig:249-282` (`EventSlot`), `:313-314` (read), `:340-341` (write), `:371-372` (drained on close). Left per call on purpose: `os/ipc_client.zig:189-195` (CLI client, per I/O), `ipc_pipe_io.zig:80-86` (IPC server accept; audit-3 counted about 6 events per request), `pipe_stream.zig:483-484` (one per agent-pipe accept) | The app-agent link and the agent-holder link, which carry every output frame, now create 2 events per stream for its life. Take/give is an atomic swap; a second concurrent writer gets a one-shot event as before | quoted (T3159, via T3026): about 0.85 s of the agent family's CPU over a 64 MB flood, removed. Residue computed: about 12 syscalls per IPC request, a handful per CLI process | T3026 closed; the residue was scoped out in the task and is not worth a task |
| PA-I13 | **fixed (3e883d1651, T3027)** | `LocalAgent.zig:93` (`poll_interval_ms = 10`), `:1431-1456` (spawn wait loop, logs polls and elapsed `:1442`), `:615-631` + `:638-642` (probe on a worker), `:653-664` (`bundledVersion` answers `.pending`), `:706` (`Child.run --version`, now off the GUI thread); `App.zig:1357` (probe started at init), `:7067-7074` (check parked), `:16097-16104` (re-run on the post). The second 100 ms loop (`:1485`) is the Debug-only test hold | The upgrade check no longer waits on a process create on the GUI thread. The worker is spawned with `.{}`: PA-I33 | computed: average cold-start rounding 50 ms -> 5 ms; up to 200 polls in the 2 s deadline instead of 20, each one file read + JSON parse + a pipe open that fails fast | T3027 closed; correct |
| PA-I14 | **fixed (incomplete), smaller (a8108bd61b, T3028)** | bounded now: attach replay `server.zig:1822-1826` (trimmed to room ahead of a snapshot), `:1853-1859` (no snapshot: `catchUpLocked`); relaunch replay `:2656-2657`; app queue `connection.zig:125`, `:2104-2116`, `:2123`, `:4010-4018`, `writeInput` `:3375-3379`. Not bounded: `sendRepaint` `server.zig:959-962` -> `sendDataFramed` `:970-982` (the grid snapshot `:1897`, the lost-bytes markers `:1850`, `:2761`), the control lane `:943-945` | The three paths audit-3 named are bounded. What is left is one snapshot-sized frame per attach and control JSON, neither of which a flood can multiply | inferred: at most one grid snapshot past the 4 MiB bound per attach | T3028 closed; the residue needs no task |
| PA-I15 | **fixed (0b1e8146f7, T3029)** | `pty_holder_child.zig:521`, `:539-548` (`releaseExitedHolder`: closes the link once `exited` and not `lost_exit`); holder side `pty_host.zig:301-314` (owner disconnect after `exit_delivered` -> `exit(0)`, file unchanged) | Agent-only change that works against old holders too, since every holder already exits on that disconnect. Not measured here | quoted (T3029 / audit-4, inferred there): 50-65 MB per exited session until its pane closed, removed | T3029 closed; correct |
| PA-I16 | **fixed (32957e5357, T3030)** | `pty_child.zig:1033` (`CloseHandle(self.pid)` after both threads are joined and the reap, before `destroy` at `:1035`); test `:2425-2465` | One handle and one retained process object per ended in-process session, removed | computed: one handle per session | T3030 closed; correct |
| PA-I17 | **wrong in part; closed by decision (T3031, no code)** | `terminal/PageList.zig:40` (`page_preheat = if (exact_page_pool) 1 else 4`), `:47` (`exact_page_pool = builtin.os.tag == .windows`); `grid_snapshot.zig:130` (4 MiB ceiling, kept by T2901), `session.zig:1030-1039` (emulator created on the first output byte) | Audit-6 and audit-7 said "the 4-page preheat" was what remained. It was already 1 page on Windows since 0f71734a42 (T3003, 2026-11-15), which is an ancestor of both audits' commits; the rows cited `PageList.zig:40` without reading what it said. What is left is deliberate: the ceiling (T2901), and creating the emulator on first output because the history checkpoint needs it for every session with output (`session.zig:3319`). Output is still VT-parsed twice, by design | quoted (T3031): about 0.4 MB per session at first byte, not 1.6-2 MB; baseline-7 `per_session_private_mb` 1.42 | T3031 closed; correct. Its `commits:` names T3003's commit, which is right |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` (file unchanged) | n/a | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `protocol.zig:2825`, `:2853`, `:2916`; `agent/mux.zig:123-146`, `:150-188` (files unchanged) | Agent mux still re-encodes inbound frames. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), **changed** | attach ahead of a snapshot: `server.zig:1860-1867` (one frame, under the lock from `:1655`), now at most the queue's room (`:1822-1826`); attach with no snapshot: `:1853-1859` -> `catchUpLocked`; relaunch: `:2635-2649` then `:2656-2657` | Smaller on attach: the single frame is capped by room, and the no-snapshot gap goes out in 64 KiB pieces. Larger on relaunch: see PA-I32 | computed: up to min(gap, room) in one frame under the lock; an empty queue still takes the whole 2 MiB ring | T3165 still todo P2; re-cite, and add PA-I32 |
| PA-I21 | fixed (incomplete), unchanged; two more callers | `server.zig:2750-2784` (`catchUpLocked`), `:2791-2800`, `:934-940` (`noteBacklog`); `session.zig:1822-1826`; new callers `server.zig:1858` (attach), `:2657` (relaunch) | One pass still moves up to 4 MiB under the store lock | computed: 64 allocations and block copies per pass | T3148 todo P2 |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (file changed only in its test block, `:3382-3383`) | Release agent and holders still on `smp_allocator` | quoted (audit-6.md): agent base 17.4 MB | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2648` (`feedEmulator` of the whole replay, under the lock released at `:2658`); `session.zig:996`, `:1088`, `:1062-1070` | Unchanged | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open; one more large allocation | `proc.zig:1333`, `:1375-1376`, `:1403-1428`; `server.zig:233`, `:2775`, `:1863`, `:2637`; new: `foreground.zig:130` takes the same 512 KiB-or-more table buffer once per 10 s | Unchanged mechanism | inferred | T3315 todo P3 |
| PA-I25 | still open; one more rare line | `agent/agent_log.zig:83-142` (file unchanged); `src/agent_main.zig:19-25`; `server.zig:1889` under `:1655`; `holder_adopt.zig:170-173`; `holder_image.zig:115`, `:224`; `pty_holder_child.zig:960`; new `pty_holder_child.zig:547` | T3029 added one `info` line per session exit, on the holder link's reader thread, outside the store lock | inferred: about ten syscalls per line | T3870 todo P3 |
| PA-I26 | still open | `server.zig:3149-3193`, `:3213-3216`, `:1142-1226`; `web_tunnel.zig:163-198`, `:435-484`, `:77-86`; `protocol.zig:1813` | Still no Zig client half | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `web_tunnel.zig:152`, `:490-492`, `:495` (file unchanged) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1143`, `:1181`, `:1207`, `:1142-1226` | Unchanged. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058`, `:1060-1074`, `:1102-1105`, `:699` (file unchanged); `agent/main.zig:506`; `session.zig:1933-1935` (reaper tick) | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | still open | `apprt/win32/agent_session_count.zig:116` (`std.Thread.spawn(.{}, worker, ...)`; file unchanged, line re-read) | Unchanged | computed: 16 MB of commit for the life of each worker, one at a time, only while Settings is open | T3075 todo P2; add PA-I33's site to its list |
| PA-I31 | still open | `agent/holder_image.zig:142-161`, `:175-226` (file unchanged); called from `pty_holder_child.zig:948-955` (was `:911-918`); reached from `server.zig:1436`, `:2498` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update, on the first OPEN | T4189 todo P3; T4121 (disk half) todo |

## Review of the commits that touched the area

### bea77bb091 (T3023): one process-table snapshot per foreground refresh

- **Claim:** the foreground-command refresh costs one table query however
  many sessions there are.
- **Verified.** See the PA-I09 row. `childrenFromProcessInformation`
  (`foreground.zig:139-178`) keeps only rows whose parent is an asked shell;
  the parent test is a linear scan of the shell list per process
  (`:155`), which for 20 shells and a few hundred processes is a few thousand
  compares per 10 s (computed). The image-name conversion runs only for rows
  that pass the parent test (`:155-156`, short-circuit).
- `SessionStore.fg_snapshots` (`session.zig:1653`) is one atomic add per
  refresh. Not a cost.
- **What it leaves:** PA-I34 (a second table query on the same reaper tick).

### ea2d5023b6 (T3024): the held reply sleeps on a bring-up signal

- **Verified.** See the PA-I10 row. `bump` is one atomic add and one
  `Futex.wake` per remote pane bring-up (`bringup_signal.zig:33-36`), a
  syscall with no waiter to wake in the common case. `waitPast` re-checks the
  generation around each timed wait, so a spurious wake cannot end the wait
  early (`:48-53`).
- Any pane settling wakes every held reply, and each does one GUI round trip
  to re-check (`IpcServer.zig:440-444`). A session restore that brings up N
  panes while M verbs are held costs up to N x M posts (computed); M is
  normally 0 or 1.
- A pane that never settles (IO thread never entered) holds the reply for
  the full 3 s budget, as it did before.

### 1be609e642 (T3026): cached overlapped events

- **Verified.** See the PA-I12 row. `give` re-checks `closed` after the
  put-back (`pipe_stream.zig:271`), so an event returned after `close`
  drained the slot is closed and not stranded. Two process-wide atomic
  counters are bumped per event created or closed, not per I/O.

### 3e883d1651 (T3027): cold-start wait and the version probe

- **Verified.** See the PA-I13 row. `bundledVersion` is published by the
  worker's `.release` store of `.done` (`LocalAgent.zig:668-670`) and read
  behind an `.acquire` load (`:654-655`, `:391`). The worker is joined in
  `deinit` (`:237`) after the notify window is cleared (`:236`).
- The scratch arena is on `page_allocator` (`:675`): a few page-granular
  allocations once per app run. Not a finding.
- **What it adds:** PA-I33.

### a8108bd61b (T3028): bounded replay and a bounded app queue

- **Verified.** See the PA-I14 and PA-I20 rows.
- App side: the writer now takes `write_mutex` once more per batch to give
  the room back (`connection.zig:4010-4018`) and sums the batch's payload
  lengths (`:3984-3985`). One uncontended lock per batch, not per frame.
  The full-queue warning is latched per episode (`:2107-2113`), so a wedged
  agent cannot flood the log at typing speed.
- `writeInput` advances the pane's offset only after the frame is queued
  (`:3376-3378`); a refused write leaves no hole.
- Agent side: `dataQueueRoom` (`server.zig:917-921`) is one `write_mutex`
  acquisition per attach, taken under the store lock in the same order the
  live path uses.
- **What it adds:** PA-I32 (the relaunch path).

### 0b1e8146f7 (T3029), 32957e5357 (T3030)

- See PA-I15 and PA-I16. `releaseExitedHolder` takes `write_mutex` so no
  frame write is mid-flight when the stream closes (`pty_holder_child.zig:544-546`);
  `close` is idempotent (`pipe_stream.zig:366`), so `terminate` closing again
  is a no-op and the cached events are drained once.

### 309f836590 (T3031)

- Docs only. See PA-I17.

## New findings

| Id | Pri | Finding | Introduced by | Suggested task |
|---|---|---|---|---|
| PA-I32 | P3 | A relaunch now copies the replayed ring twice and frames it under the store lock | a8108bd61b (T3028) | fold into T3165 |
| PA-I33 | P3 | The bundled-agent `--version` probe worker is spawned with the default 16 MB stack commit | 3e883d1651 (T3027) | add the site to T3075 |
| PA-I34 | P3 | The foreground refresh takes its own process-table query on a reaper tick that already took one | bea77bb091 (T3023) | new P3 task, or a note on T4133 |

### PA-I32: relaunch replay is copied twice, under the store lock (P3)

- **Where:** `agent/server.zig:2635-2641` (a DATA payload buffer the size of
  the whole replay is allocated and the ring sliced into it), `:2648` (fed
  to the emulator), `:2649` (freed), `:2656-2657` (`catchUpLocked` slices the
  same span out of the ring again, `:2766-2783`), unlock at `:2658` (the lock
  is taken at `:2511`).
- **What changed:** before a8108bd61b that buffer was the frame: it was
  queued after the unlock. Now it is scratch for the emulator only, and the
  bytes that go on the wire are a second copy made in 64 KiB pieces.
- **Thread and frequency:** the connection's reader thread, once per
  RELAUNCH (a tombstone or a restored session brought back; every restored
  pane after an agent restart or a reboot).
- **Cost (computed):** for a full 2 MiB ring, one extra allocation of
  2 MiB + 8 and one extra 2 MiB block copy; and 32 allocations, 32 block
  copies and 64 `write_mutex` acquisitions (`dataQueueHasRoom` `:2769`,
  `enqueueOwned` via `:2781`) that are now inside the agent-wide store lock
  where the single enqueue used to be outside it. Sub-millisecond per pane
  (inferred); it stacks on PA-I23's ring-sized VT parse under the same lock,
  and a launch restore of N panes pays it N times in a row.
- **Fix:** feed the emulator from the ring directly (its two segments) with
  no scratch frame, or keep the first `catch_up_chunk` pieces as they are
  sliced and feed each to the emulator before queueing it. Either removes the
  second copy; moving the feed out of the lock is T3165's subject.
- **Risk:** low.

### PA-I33: the `--version` probe worker commits a 16 MB stack (P3)

- **Where:** `apprt/win32/LocalAgent.zig:625`
  (`std.Thread.spawn(.{}, probeWorker, .{self})`), started from
  `App.zig:1357` at every app start with session persistence on.
- **Cost (computed, from `os/thread_stack.zig:1-8`):** `.{}` asks Windows to
  commit the full 16 MB stack. The thread lives for one
  `ghoztty-agent --version` process create and wait (`LocalAgent.zig:706`),
  tens to a few hundred milliseconds (inferred), during app startup. Its
  handle is then held until `deinit` (`:237`). The same module's other
  pre-existing `.{}` site is `:288` (`shutdownRetired`, from 40cecdb142,
  already T3075's class).
- **Fix:** `thread_stack.config`, or `worker_pool.spawn` + `join` as audit-7
  suggested for PA-I30.
- **Risk:** none.

### PA-I34: two process-table queries on every tenth reaper tick (P3)

- **Where:** `agent/session.zig:1966-1969` (the vanished-child sweep is due
  every 5 ticks and takes a table snapshot in `sampleProcessTable`, `:2211`),
  `:1975-1983` (the cwd and foreground refresh are due every 10 ticks), and
  `:2503` -> `foreground.zig:130` -> `proc.zig:1369-1398` (the foreground
  refresh's own `NtQuerySystemInformation`). Both counters start at 0 and
  step together, so every foreground refresh lands on a tick whose sweep has
  just queried the whole table.
- **Thread and frequency:** the agent's reaper thread, once per 10 s for the
  life of the agent while at least one Windows session is alive and the sweep
  is enabled (the default, `session.zig:1629`).
- **Cost:** one extra whole-table `NtQuerySystemInformation` and one extra
  buffer allocation of 512 KiB or more (above `smp_allocator`'s classes,
  PA-I24) per 10 s. Quoted (audit-4, from 342064c1c): about 10.7M cycles per
  table walk, so on the order of 1M cycles/s averaged (computed from the
  quote; the quote included building the parent map, so this is an upper
  bound). Independent of the session count. Not a regression: before
  bea77bb091 the same tick took N Toolhelp walks.
- **Fix:** hand the raw table `sampleProcessTable` already holds to the
  foreground refresh on ticks where both are due (keep
  `querySystemProcessInformation`'s buffer for the tick and build the parent
  map and the child table from it).
- **Risk:** low; `started_ms` ordering for the sweep is unaffected.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1521-1528`)
  still calls `self.liveCount()` (`:1305-1312`) with no lock held. The task
  is `todo` with no commits.
- No new correctness defect was looked for beyond what the performance
  review needed; none was noticed in the diffs read.

## Checked and found clean

- **`bringup_signal`:** lock-free; one atomic add and one wake per remote
  bring-up; no polling anywhere on the held-reply path.
- **`EventSlot`:** two events per stream for its life; no path closes an
  event twice or strands one.
- **`LocalAgent` spawn wait at 10 ms:** up to 200 polls in the 2 s deadline,
  each a small file read, a JSON parse and a pipe open that fails fast when
  nothing is listening. Only while an agent is being started.
- **`Connection` queue accounting:** one extra uncontended lock per writer
  batch; the warning is latched.
- **`foregroundShellPid`:** a field read under the child's own lock (holder)
  or one `GetProcessId` (in-process), outside the store lock.
- **`releaseExitedHolder`:** one stream close and one log line per session
  exit.
- **Agent output path, mux, web tunnel, the CLI client, the IPC server's
  pipe I/O, the single-instance guard, the agent log:** files unchanged.

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher and installer;
`Window.zig`, the dialog files and `ViewerPane.zig` / `viewer_*.zig` changes
in this range (T3012, T3047: areas W and V); `MachineChooser.zig` beyond the
8-line `dismiss` added by T3012; `src/apprt/gtk/` and the macOS code paths of
the shared agent; and anything that needs a measurement to decide (the real
cost of PA-I31, PA-I32 and PA-I34, the power cost of PA-I29, the typical size
of PA-I28, the holder memory T3029 says it freed).

## Summary

Counts over the 31 existing ids:

- **fixed since audit-7:** 5 (PA-I09, I10, I13, I15, I16)
- **fixed (all rounds):** 12 (PA-I01, I02, I03, I04, I07, I09, I10, I11, I13,
  I15, I16, I18)
- **fixed (incomplete):** 8 (PA-I05, I06, I08, I12, I14, I19, I20, I21).
  PA-I12 is new here (T3026; the residue is deliberate), PA-I14 is smaller
  (T3028)
- **still open:** 10 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I30, I31)
- **changed:** 1 (PA-I20: smaller on attach, larger on relaunch), plus notes
  on PA-I21 (two more callers), PA-I24 (one more large allocation) and
  PA-I25 (one more rare log line)
- **wrong:** 1 (PA-I17: the "4-page preheat" audit-6 and audit-7 kept open
  was already 1 page on Windows; closed by decision, T3031)
- **new:** 3 (PA-I32, PA-I33, PA-I34, all P3)

Regressions from a fix commit this round: PA-I32 (from T3028) and PA-I33
(from T3027), both small. PA-I29 (from T2916) and PA-I22 (from T3017) are
still open.

Tracker corrections this implies:

- T3165: re-cite the attach frame (`server.zig:1860-1867`, capped by room)
  and add PA-I32's relaunch double copy (`:2635-2657`).
- T3075: add `LocalAgent.zig:625` (PA-I33); `agent_session_count.zig:116`
  is unchanged.
- PA-I34: file a P3 task, or note it on T4133 (agent idle wake-ups).
- T3148: `catchUpLocked` has two more callers (`server.zig:1858`, `:2657`).
- T3023, T3024, T3026, T3027, T3028, T3029, T3030, T3031: closed correctly;
  nothing to reopen.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22
(T3244), the PA-I05 / I06 / I20 / I21 / I23 remainders (T3165, T3166,
T3148), the PA-I08 remainder (T3167), the PA-I19 remainder (T3158), and
PA-I30 through T3075.
