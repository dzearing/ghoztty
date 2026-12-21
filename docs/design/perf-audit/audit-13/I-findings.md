# Audit-13, area I: IPC and the agent (T4356)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-21
- **Audit: audit-13, a re-audit of `../audit-12/I-findings.md`** (PA-I01..PA-I39)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2)
- **Input:** `../audit-12/I-findings.md`, `../audit-12.md`, `../README.md`, the
  task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured.**
Every verdict is from reading the code at HEAD and the source diff since
audit-12; every cost is quoted from a commit or task, computed from the code,
or inferred, and says which.

## Method

1. `git log --oneline b48f1993f2..4f4797eecd` over the area's paths, and
   `git diff --stat b48f1993f2 4f4797eecd` over the same paths.
2. Nineteen commits touch the area. Read in full:
   - 335b6b1c95 (T4373): `remote/inbound_ring.zig`, `remote/connection.zig`
     (now `connection_panes.zig`), `termio/Remote.zig`, `agent/server.zig`;
   - f596dbfc69 (T3360): `agent/pty_child.zig`, `agent/pty_host.zig`,
     `termio/conpty_exit_gate.zig`;
   - b9e1e716dd (T3356): `agent/pty_child.zig` (the spawn argv);
   - c5c7200751 (T3378): `os/stderr_sink.zig`, `agent/agent_log.zig`,
     `agent/main.zig`, `main_ghostty.zig` (the log function hunk);
   - 1d44b1b1ae, ac597a0ad9, 1ff03882bb, ecb89ddacf (T3304, T4368, T4377,
     T4379): `apprt/win32/ipc_workspaces.zig` (state-reply fields only).
   - 60a6ea910c .. 2e64bbd7a8 (T4461-T4471, eleven commits): the split of
     `remote/connection.zig` into ten `connection_*.zig` files. Not read
     function by function. Checked as a move instead: every line of the old
     file (leading space and a leading `pub ` removed) was compared, as a
     multiset, with the lines of the eleven files at HEAD. What is new is
     import and re-export lines, `pub` on declarations that crossed a file
     boundary, one renamed test constant (`default_rpc_open_timeout_ns`), and
     T4373's function and test. No statement of the send, receive, heartbeat,
     RPC or attach code changed.
3. The special brief: T4358's task file, 7382a2e908's diff of
   `scripts/perf-baseline.ps1`, the script's busy loop at HEAD (`:1972-2110`),
   `apprt/ipc/verbs.zig:807-822`, `apprt/ipc/split_name_collision.zig:60-90`,
   `apprt/win32/session_layout.zig:203`, `:969-983`, and
   `baseline-12.json`'s `busy_agent` records.
4. For each PA id: its task file's front matter (status, commits). For every
   id that is not closed, at least one cited line was re-read at HEAD; the
   verdict table marks which ("re-read").
5. New findings only from area code changed since b48f1993f2.

## What moved since audit-12

**No PA-I id was fixed in this range.** No commit in the range names a PA-I
task. `apprt/win32/IpcServer.zig`, `ipc_pipe_io.zig`, `IpcHandlers.zig`,
`agent/session.zig`, `agent/mux.zig`, `os/ipc_client.zig`, `src/cli`,
`apprt/ipc/`, `LocalAgent.zig`, `layout_writer.zig`, `session_layout.zig`,
`agent/proc.zig`, `foreground.zig`, `single_instance.zig`, `web_tunnel.zig`,
`holder_image.zig`, `pty_holder_child.zig`, `client_mux.zig` have no diff.

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `remote/connection.zig` -> `connection.zig` + `connection_attach.zig`, `_io`, `_link`, `_panes`, `_push`, `_requests`, `_rpc`, `_types`, `_test_harness`, `_test_transport` | a move (see Method 2) | T4461-T4471 |
| `remote/connection_panes.zig` | `hasLivePaneFor` `:296-305`: one take of `panes_mutex` and a walk of the pane map, once per ATTACH | 335b6b1c95 |
| `remote/inbound_ring.zig` | `ChannelTable.register` `:663-668` refuses a channel id that is already registered (`getOrPut` instead of `put`) | 335b6b1c95 |
| `termio/Remote.zig` | the attach guard `:937-948`; one `open: fresh session=` log line per OPEN `:1288` | 335b6b1c95 |
| `agent/server.zig` | one `OPEN session=` log line per OPEN, `:1579-1583`, after the store lock is released (`:1554`) and after OPENED is queued | 335b6b1c95 |
| `agent/pty_child.zig` | the Windows exit gate: the reader counts bytes and the first paint (`:560-564`), `tryWait` holds an exit until conhost has painted and been quiet 50 ms, at most 1 s (`:838-857`) | f596dbfc69 |
| `agent/pty_host.zig` | the holder's exit poller sleeps 10 ms per turn while the gate holds (`:409`) | f596dbfc69 |
| `agent/pty_child.zig` | a `--command` that is a bare shell is run as that shell (`:1614-1627`, `bareWindowsShell` `:1773`) | b9e1e716dd |
| `agent/agent_log.zig`, `agent/main.zig`, `os/stderr_sink.zig` | the stderr leg of a log line goes through `stderr_sink.logLine`; a startup probe in Debug | c5c7200751 |
| `apprt/win32/ipc_workspaces.zig` | nine more fields in the workspaces state reply | T3304, T4368, T4377, T4379 |

Line shifts in cited files:

- `agent/server.zig`: nothing moves before `:1573`. **+8 after it**: the
  snapshot window `:1825-1841` is `:1833-1849`, `bindLocked`'s
  `sent_offset = out_offset` `:1634` is `:1642`, the ATTACH replay
  `:1900-1914` is `:1908-1922`, the ATTACH log line `:1936` is `:1944`, the
  repaint call `:1944` is `:1952`, the RELAUNCH replay `:2680-2705` is
  `:2688-2713`, `catchUpLocked` `:2809-2844` is `:2817-2852`, `catchUpBacklog`
  `:2854-2863` is `:2862-2871`, `handleViewerFetch` `:3212` is `:3220`,
  `deliverWeb` `:3276-3279` is `:3284-3287`, the session CPU pump spawn
  `:2998` is `:3006`.
- `agent/pty_child.zig`: +41 by `:1033`. The T3030 `CloseHandle` is `:1074`.
- `agent/pty_host.zig`: +5 after `:401`. `exitPoller` is `:384-433`.
- `agent/main.zig`: +1 from `:116`, +5 from `:199`. The allocator choice
  `:189` is `:190`.
- `agent/agent_log.zig`: +1 from `:29`. `logFn` is `:85-102`, `writeFile`
  `:104`.
- `remote/connection.zig:4596` (`deliverDataFrame`, PA-I02) is
  `remote/connection_io.zig:656`.
- `termio/Remote.zig`: +25 after `:927`. `max_parse_slice` `:2314` is `:2339`.
- `apprt/win32/App.zig:3471-3472` (PA-I35) is
  `apprt/win32/app_layout_sync.zig:279-281` (c88e5bbd2e, T3450, a move).

Still `todo` with no commits: T3315, T3870, T3871, T3872, T3873, T4133,
T4189, T4200, T4201, T4232, T4252, T4263, T4264, T4350 (PA-I38), T4351
(PA-I39), T3876, T4121, T4219. T3244 is still
`blocked(needs C: free space ...; T4341)` and T4341 is `todo`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-12's mechanism and line numbers hold.
"Re-read" marks lines read at HEAD this round; cites without it rest on the
file having no diff, or on the shift computed above.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `IpcServer.zig:324`, `:534`, `:622` (`:534`, `:622` re-read); `server.zig:736`, `:742`, `:748`, `:2243`, `:2895`, `:3006` | `IpcServer.zig` has no diff; the `server.zig` spawns after `:1573` are +8 | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`, `:192` (the call, grep); `connection_io.zig:656` (`deliverDataFrame`, was `connection.zig:4596`) | Moved by T4469, body not changed (Method 2) | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:173`, `:190` (re-read); `server.zig:900`, `:981-993` (re-read) | +1 in `main.zig` | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig` (no diff) | File unchanged | n/a | closed |
| PA-I05 | fixed-incomplete, unchanged | snapshot window `server.zig:1833-1849` (re-read); left under the lock: `:1952` -> `:981-993` (re-read; PA-I39) and T4263's overlap | +8, same code | computed (audit-12): one allocation and one copy of the snapshot's size stay under the store lock | rest is **T4263** (todo P2) and PA-I39 (T4351) |
| PA-I06 | fixed (c7f669de8d, T3166), unchanged | `session.zig:1995`, `:1128` | File unchanged | quoted (T3166): tens of ms on a 4 MB scrollback, off the lock | closed |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged in effect | `pty_host.zig:384-433` (re-read); `pty_holder_child.zig:883-889` | T3360 changed the poller: it still blocks on the shell handle for the shell's life (`:391`, `INFINITE`). Only after the shell has exited does it poll, every 10 ms while the exit gate holds (`:409`), for 50-60 ms typically and 1 s at most | computed: about 6 extra wakes per session exit, 100 at most; none while the shell runs | closed |
| PA-I08 | fixed (8b98f0d037, T3167), unchanged | `ipc_remote_window.zig:108-121`, `:160-165`; `IpcServer.zig:620-642` (`:622` re-read) | Files unchanged | quoted (T3167): `+list` answers in 57 ms during an 8 s stalled renew | closed; other callers are T4264 (todo P2) |
| PA-I09 | fixed (bea77bb091, T3023), unchanged | `session.zig:2571-2612`; `foreground.zig:128-133`; `proc.zig:1369-1398` | Files unchanged | computed: one table query per 10 s | closed |
| PA-I10 | fixed (ea2d5023b6, T3024), unchanged | `IpcServer.zig:575-604`; `termio/bringup_signal.zig:27-54` | `termio/Remote.zig`'s diff (T4373) is in `threadEnter` before the ATTACH and adds an early path to a fresh OPEN; the bump was not re-read (confidence medium, as audit-12) | quoted (T3024): 1 GUI check when already bound | closed |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:145-176`; `IpcServer.zig:653-654`, `:557` | Files unchanged | n/a | closed |
| PA-I12 | fixed-incomplete (1be609e642, T3026), unchanged | left per call on purpose: `os/ipc_client.zig:189-195`, `pipe_stream.zig:483-484` | Files unchanged | n/a | closed; residue scoped out in the task |
| PA-I13 | fixed (3e883d1651, T3027), unchanged | `LocalAgent.zig:94`, `:1432-1457`, `:616-632`, `:707` | File unchanged | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed-incomplete (a8108bd61b, T3028), unchanged | not bounded: `sendRepaint` `server.zig:970-973` -> `sendDataFramed` `:981-993`, the control lane `:954-956` (all re-read); the marker in `catchUpLocked` `:2821-2830` (re-read) | +8 on the marker | inferred: at most one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading | rest is T4200 (todo P3) |
| PA-I15 | fixed (0b1e8146f7, T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | File unchanged | quoted (T3029, inferred there): 50-65 MB per exited session, removed | closed |
| PA-I16 | fixed (32957e5357, T3030), unchanged, line moved | `pty_child.zig:1074` (grep; was `:1033`) | T3360 and T3356 add code above it; the close is the same line | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031, 0f71734a42); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47`; `grid_snapshot.zig:130` | Not re-opened, not re-read | quoted (T3031): about 0.4 MB per session at first byte | closed |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` | File unchanged | n/a | closed |
| PA-I19 | fixed (69b74ae581, T3158), unchanged | `agent/mux.zig:154`, `:206` | File unchanged | computed: a 2 MiB paste no longer pins about 2 x 2 MiB per connection | closed |
| PA-I20 | fixed-incomplete, unchanged | attach ahead of a snapshot, one frame of the whole gap under the lock: `server.zig:1915-1922` (re-read). No snapshot: `:1908-1914` (re-read) | +8, same code | computed: up to min(gap, room) copied in one frame under the lock, snapshot branch only | **still no open owner** (see hygiene) |
| PA-I21 | fixed (f32252a8e9, T3148), unchanged | `server.zig:2817-2852`, `:2862-2871`, callers `:1913`, `:2712`, `:2776` (re-read) | +8, same code | n/a | closed. What it left is PA-I36, PA-I37 |
| PA-I22 | still open | `agent/main.zig:172-190` (`:190` re-read: release builds take `std.heap.smp_allocator`) | +1 | quoted (audit-6.md): agent base 17.4 MB | T3244, P2, `blocked(...)` on disk space (T4341, todo) |
| PA-I23 | still open | `server.zig:2703` (`feedEmulator` of the whole replay; re-read), unlock `:2713` | +8, same code | computed (audit-4): up to about 100 ms per full ring | T4263 (todo P2), item 1 |
| PA-I24 | still open | `proc.zig:246`, `:1478`; `server.zig:233` (re-read), the catch-up piece `:2842` (re-read), `:1918`, `:2692` | Same allocation class | inferred | T3315 todo P3; its title cites `server.zig:231/2712`, now `:233/:2842` |
| PA-I25 | still open | `agent/agent_log.zig:104-` (`writeFile`); the ATTACH line is `server.zig:1944` (re-read), still inside the re-taken store-lock hold | T3378 changed only the stderr leg of `logFn` (`:91-99`, re-read); the file leg is the same. T4373's new OPEN line (`server.zig:1579`, re-read) is written after the unlock at `:1554`, so it adds no hold | inferred: about ten syscalls per line, one line per attach under the store lock | T3870 todo P3 |
| PA-I26 | still open, lines moved | `server.zig:3220-3265` (`handleViewerFetch`, start re-read), `:3284-3287` (`deliverWeb`, re-read); `web_tunnel.zig:163-198`, `:435-484` | +8 | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3; its cite `server.zig:3116-3160` is `:3220-3265` |
| PA-I27 | still open | `agent/web_tunnel.zig:493` (re-read: a fresh `http.Client` per job) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1154` (re-read), `:1262` (re-read) | Unchanged (before `:1573`) | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `agent/single_instance.zig:1058` (re-read), `:1064` | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | fixed (140e512323, T3075), unchanged | `apprt/win32/agent_session_count.zig:117` | File unchanged | computed: 16 MB of commit per live worker became 64 KB | closed |
| PA-I31 | still open | `agent/holder_image.zig:142-146` (re-read), `:175-226` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update | T4189 todo P3; T4121 (disk half) todo |
| PA-I32 | still open, lines moved | `agent/server.zig:2688-2696` (ring-sized scratch payload), `:2703` (fed to the emulator), `:2704` (freed), `:2711-2712` (`catchUpLocked` slices the start of the same span again), unlock `:2713` (all re-read) | +8, same code | computed: one extra ring-sized (2 MiB) allocation and copy per relaunch of a full ring, plus one chunk allocation under the store lock | T4263 (todo P2), item 2 |
| PA-I33 | fixed (140e512323, T3075), unchanged | `apprt/win32/LocalAgent.zig:626`, `:289` | File unchanged | computed: a 16 MB stack commit per app start became 64 KB | closed |
| PA-I34 | still open | `agent/session.zig:2070`, `:2084`, `:2612` (all re-read) -> `foreground.zig:130` -> `proc.zig:1369` | Unchanged | quoted and computed (audit-8): on the order of 1M cycles/s averaged, upper bound | T4201 todo P3 |
| PA-I35 | still open, file moved | `apprt/win32/app_layout_sync.zig:279-281` (re-read: `session_layout.clear(gpa, self.layoutWriter())`), `layout_writer.zig:94` (re-read: `.{ .stack_size = 256 * 1024 }`) | T3450 moved `syncSessionLayout` out of `App.zig`; the branch is the same | computed (audit-10): per sync with persistence off, one allocation, one wake and one failed delete; 192 KB of extra commit in every configuration | T4232 todo P3; its cite `App.zig:3430-3431` names a file the code is no longer in |
| PA-I36 | still open, lines moved | `server.zig:2862-2871` (re-read), `:2842-2843` (re-read) | +8, same code | computed (audit-11): N allocations and copies of 64 KiB per hold for N sessions behind | T4252 todo P3; its cites `:2807-2816`, `:2786-2796` are `:2862-2871`, `:2841-2851` |
| PA-I37 | still open, lines moved | `server.zig:2851` (the re-mark, re-read), `:1168` and `:1242` (re-read), `:1262`, `:246` and `:279` (re-read) | +8 on the re-mark | computed (audit-11): 64 writes and 64 store-lock takes per 4 MiB of one session's backlog, was 1 write and 16 frames | T4252 todo P3 |
| PA-I38 | **still open** (the fix has not landed) | `apprt/win32/IpcServer.zig:534-535` (re-read: `std.Thread.spawn(thread_stack.config, serveWorker, ...)` then `thread.detach()`), `:545-549`; the dial worker `:622` (re-read) | `IpcServer.zig` has no diff in the range. T4350 is `todo`, `commits: []`, P2 | quoted (T2644) and computed (audit-12): about 64 KB stranded per request on the NVIDIA driver; one thread create and exit per request on every driver | T4350 todo P2 |
| PA-I39 | still open, line moved | `agent/server.zig:1952` (re-read: `if (b.len > 0) self.sendRepaint(s.channel, snapshot_at, b) catch {};`), `:981-993` (re-read) | +8, same code | computed (audit-12): one allocation and one copy of the snapshot's size under the store lock per attach with a snapshot | T4351 todo P3 |

## Notes

### The special brief: did busy_agent stall, or was it the harness? (T4358, 7382a2e908)

**The conclusion holds in the code.** The stall is what the product does when
it is driven the way the old script drove it; no output path is involved.

- **The script stopped only the app between runs.** `Stop-App` is
  `Stop-RepoGhoztty ... -AppOnly` (`scripts/perf-baseline.ps1:1586`), and the
  sandbox agent is started once, before the run loop (`:1972`).
- **A fresh app restores the previous run's panes with their names.** A leaf's
  name is persisted (`session_layout.zig:203`, `ipc_name`) and a local restore
  re-adopts it (`adoptableName`, `:978-982`).
- **A named split of an existing terminal pane is a reuse, by design.**
  `verbs.zig:807-822`: `nameHolderIn` finds the pane,
  `split_name_collision.decide` returns `.reuse`
  (`split_name_collision.zig:84-90`, "reused it, no split created"), and the
  handler returns a success message before any pane or command is created. The
  script's `--command=type ... & echo done> marker` therefore never ran, and
  the marker it waits for (deleted at the top of each run, `:1975`) could not
  appear.
- **The fix is in the right place.** Each agent-path run now closes its busy
  pane before the app stops (`:2100-2107`), and a run refuses if the app starts
  with more than one pane (`:2009-2010`) or the split says "reused it"
  (`:2013`). No product change was needed.

Three things the task file gets wrong or leaves out:

- **Run 3 did not finish in baseline-12; it never ran.** T4358's summary says
  "runs 1 and 3 finished". The run loop's `catch` rethrows (`:2099`), which
  leaves the `for` loop, and `baseline-12.json` holds only an `error` field
  under `busy_agent` for both builds, no run list. By the mechanism above run 3
  would have stalled the same way. This removes the one fact that did not fit
  the explanation; it does not weaken it.
- **Runs 2 and 3 still do not start from the same state as run 1.** Only the
  busy pane's session is closed. The first pane's session stays in the agent,
  so run 1's app OPENs a session and later runs' apps ATTACH to it and restore
  a layout. The measured span starts at the split, so this should not move the
  figures much (inferred), but the run-to-run spread on `busy_agent` is not a
  spread over identical starts.
- **The close is followed by a fixed 800 ms sleep** (`:2105`), not a wait for
  the session to end. If the close is slow the next run's pane-count refusal
  catches it, so this can fail a run but cannot again look like a stall.

**The 600 s wait is not evidence about PA-C35 / T4349 either way.** Audit-12
named the full renderer mailbox as the candidate. The code path above never
reaches output, so the baseline-12 error says nothing for or against it.

### PA-I38 / T4350

Not landed. `dispatch` is byte for byte what audit-12 read. Nothing else in
the range adds or removes a thread spawn in the win32 IPC server.

### PA-I05, PA-I20, PA-I23, PA-I32, PA-I39 (the store-lock family)

`agent/server.zig`'s only diff is the eight-line OPEN log. Every hold audit-12
described is the same code eight lines lower.

## Fix-commit review

### 335b6b1c95 (T4373): a second ATTACH no longer takes a live pane's channel

- **App side.** `Remote.threadEnter` asks `conn.hasLivePaneFor(sid)` before an
  ATTACH (`termio/Remote.zig:937-948`). That is one lock and a string compare
  per pane on the pane's IO thread, once per pane start. A pane refused this
  way OPENs a fresh shell.
- **Table side.** `ChannelTable.register` (`inbound_ring.zig:663-668`) uses
  `getOrPut` and returns `error.ChannelInUse`. The three callers
  (`connection_attach.zig:182`, `:384`, `connection_requests.zig:114`) install
  their `errdefer deregister` after the `try`, so a refused register does not
  remove the live pane's channel.
- **Agent side.** One `std.log.info` per OPEN, outside the store lock. On a
  release agent that is one `writeFile` (PA-I25's ten or so syscalls) per new
  session, on the connection's reader thread, after OPENED is queued.
- **Cost:** nothing on the output path. Not a finding.

### f596dbfc69 (T3360): the Windows exit gate in the agent

- **What it does.** `PtyChild.tryWait` (`pty_child.zig:825-866`) no longer
  reports an exit the moment the process handle signals. It waits until the
  pty reader has seen a paint and no new bytes for 50 ms, or 1 s from the
  first time the exit was seen (`conpty_exit_gate.shouldFireAt`,
  `termio/conpty_exit_gate.zig:42-45`).
- **Reader cost (computed):** per read batch, one atomic load and one atomic
  add (`:560-564`); `isPaint` runs only until the first paint. Nothing
  measurable on a flood.
- **Holder path (the app's own agent):** the exit poller turns every 10 ms
  while the gate holds (`pty_host.zig:409`). A session exit reaches the app
  50-60 ms later than before (computed: 50 ms of quiet plus one poll), 1 s
  later when conhost never paints. That is the stated trade.
- **In-process path:** the gate has no poller of its own there. This is
  PA-I40 below.

### b9e1e716dd (T3356)

One string scan of the command at spawn. Off every hot path.

### c5c7200751 (T3378): the stderr leg of both log functions

- **Agent:** `logFn` already wrote every line to stderr through
  `std.log.defaultLog`; it now writes through `stderr_sink.logLine`
  (`os/stderr_sink.zig:137-160`). Same lock (`std.debug.lockStdErr`), a
  256-byte stack buffer, one `WriteFile` per flush.
- **A process with no usable stderr gets cheaper (computed).** The first
  failed write retires stderr (`:105-108`); every later line returns after
  the lock and one compare (`:148-151`), with no formatting and no syscall.
  Before, a detached release agent formatted each line and made a failing
  write. `retire` opens `NUL` once.
- **The probe** (`:171-184`) is compiled out except in Debug.
- Not a finding.

### T4461-T4471: the `connection.zig` split

A move (Method 2). The files call each other through re-exported names
(`connection.zig:164`, `pub const hasLivePaneFor = panes_plane.hasLivePaneFor;`
and its like), which costs nothing at run time.

### T3304, T4368, T4377, T4379: `ipc_workspaces.zig`

The state reply walks each pane once more to count tree and viewer-band
states (`:152-167`). It answers a diagnostic verb that tests call; it is on
no path a user's session runs. Not a finding.

## New findings

### PA-I40: on the in-process ConPTY path the exit gate is only re-checked by the 1 s reaper, so a session's exit is reported about half a second late

- **Priority:** P3. **Confidence:** high on the mechanism (read); the before
  figure is inferred from the commit's own timing. **From:** f596dbfc69
  (T3360).
- **Where:** `src/remote/agent/pty_child.zig:838-857` (the gate in
  `tryWaitFn`); the only callers on this path are
  `src/remote/agent/session.zig:1941` (`reapCheckLocked`, run after each
  output batch, `:1868-1875`) and `:2153` (`reapExited`, run by
  `reaperLoop` once per `tick_ns = 1 s`, `:2036`, `:2046`).
- **Code relied on:**
  - `pty_child.zig:843-846`: the first call that sees the handle signalled
    sets `exit_seen_ms = now` and `exit_quiet_since_ms = now` and returns
    null.
  - `conpty_exit_gate.zig:44`: `return painted and now_ms - quiet_since_ms >= poll_ms;`
    (`poll_ms = 50`).
  - `pty_host.zig:409`: the holder's poller is the only caller that comes
    back on the gate's own scale (10 ms). It exists only in a holder process.
- **What happens:** the gate can only fire on a `tryWait` call made at least
  50 ms after the last output. In a holder the poller makes that call. In an
  agent that runs the ConPTY child in-process, output batches stop once
  conhost has painted the last screen, so the next call is the reaper's next
  1 s tick. If that tick lands inside the 50 ms quiet window the exit waits
  one more tick.
- **Trigger:** a Windows agent whose sessions are not holder-backed:
  `--listen`, `--relay` or `--stdio` without `--sessions-file`
  (`pty_holder_child.zig:133-147`, `wantedFor`; `main.zig:1445`, `:2586` set
  `recorded = false`), which is a dialed or relayed Windows machine, and any
  session whose holder failed to start (`pty_child.zig:1342-1350`, the
  fallback). The app's own local agent passes `--sessions-file` and is not
  affected.
- **Cost (computed from the code, not measured):** the exit is reported at
  the first reaper tick 50 ms or more after conhost's last byte: about 0.5 s
  after the exit on average, about 1.05 s at worst. Before the gate the late
  paint itself (quoted from the commit: 50-100 ms after the exit) ran the
  reap check and the exit followed it at once (inferred). The user sees the
  pane of a remote Windows shell close, or show "Process exited", about half
  a second after `exit`. No CPU cost.
- **Fix:** give the store a short re-check while a gate is pending. For
  example: `reapCheckLocked` notes when a child is exited but held (an
  optional vtable query, or `tryWait` returning through a small "pending"
  flag), signals `reaper_cond`, and `reaperLoop` waits 50 ms instead of 1 s
  while any session is in that state.
- **Risk:** low. The reaper already tolerates early wakes; the short wait
  lasts at most 1 s per exit.
- **Test:** an agent test with a fake child that reports "exited, held" then
  "exited" 50 ms later: EXIT must be framed within about 100 ms, not at the
  next 1 s tick.
- **Duplicate elsewhere:** none found. T3360's task does not mention the
  in-process path.

Nothing else new was found in the area's changed code.

## Checked and found clean

- **T4373 cannot drop a live pane's channel on the refusal path** (the
  `errdefer` order, above).
- **The new OPEN log line holds no lock** (`server.zig:1554` unlock, `:1579`
  log).
- **The exit gate adds no work while a shell is running:** `tryWaitFn` returns
  at `:837` when the handle is not signalled, as before.
- **The holder's poller does not poll during a shell's life** (`pty_host.zig:391`).
- **`stderr_sink.logLine` adds no syscall per line** against the old leg, and
  removes them all once stderr is retired.
- **`hasLivePaneFor` is not on a per-frame or per-byte path**: its one caller
  is `Remote.threadEnter` (`:938`).
- **The connection split left `deliverDataFrame`, the reader loops and the
  heartbeat loop as they were** (line multiset; `connection_io.zig`).
- **No new production thread spawn** in the area's diff.

**Not covered:** the bodies of the ten `connection_*.zig` files beyond the
multiset compare and the lines cited; `main_ghostty.zig` beyond the log hunk;
`apprt/win32/sbs_*.zig`, the launcher and installer; the renderer, viewer,
window and workspace changes in this range (areas R, M, V, W, C), including
what `ipc_workspaces.zig`'s new fields read from; `src/apprt/gtk/` and the
macOS paths of the shared agent; the Mac seat's `docs/reference/`; baseline-13
(not available when this was written); and anything that needs a measurement
to decide (the per-thread driver cost for PA-I38, the hold times for PA-I36
and PA-I39, the real exit delay for PA-I40, the real cost of PA-I31, PA-I32,
PA-I34 and PA-I35, the power cost of PA-I29, the typical size of PA-I28).

## Summary

Counts over the 39 existing ids plus this round's one new one (counted as
`../audit-12.md` counts them: "fixed" includes the incomplete ones, and PA-I17
is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 22 | 4 (I05, I12, I14, I20) | 16 | 0 | 0 new (I17 in part, carried, closed by decision) | 1 (I40) |

- **fixed since audit-12:** 0.
- **fixed (all rounds):** 22, of which 18 complete (PA-I01, I02, I03, I04,
  I06, I07, I08, I09, I10, I11, I13, I15, I16, I18, I19, I21, I30, I33) and 4
  incomplete (PA-I05, I12, I14, I20)
- **still open:** 16 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I31, I32,
  I34, I35, I36, I37, I38, I39)
- **changed:** 0
- **wrong:** 0 new. PA-I17 stays as audit-8 left it (wrong in part, closed
  by decision, T3031)
- **new:** 1: PA-I40 (P3, from T3360)

Regressions from a fix commit this round: **one, small: PA-I40.** T3360's
exit gate delays a session's exit report by about half a second on agents
that run their ConPTY children in-process (dialed and relayed Windows
machines). The app's own agent pays 50-60 ms per exit, by design. No freeze
and no hot-path cost was found. PA-I38, audit-12's regression, is still open.

Line references in open tasks that moved:

- T4252 (PA-I36, PA-I37): `server.zig:2807-2816` is `:2862-2871`;
  `:2786-2796` is `:2841-2851`; the writer's call is `:1242`.
- T3871 (PA-I26): `server.zig:3116-3160` is `:3220-3265`; `deliverWeb` is
  `:3284-3287`.
- T3315 (PA-I24): `server.zig:231/2712` is `:233` and `:2842`.
- T4200 (PA-I14): the marker in `catchUpLocked` is `:2821-2830`; the other
  cites are before `:1573` and did not move.
- T4263 (PA-I23, PA-I32): the relaunch replay is `:2688-2713` (`feedEmulator`
  `:2703`, `catchUpLocked` `:2712`).
- T4351 (PA-I39): the repaint call is `server.zig:1952`.
- T4232 (PA-I35): `App.zig:3430-3431` is `app_layout_sync.zig:279-281`.
- T3870 (PA-I25): `agent_log.zig:97-142` starts at `:104`; the ATTACH log
  line is `server.zig:1944`.

Task hygiene:

- **T4358's summary says "runs 1 and 3 finished".** Run 3 never ran: the
  script throws out of the run loop on run 2, and `baseline-12.json` records
  only the error. The outcome section is right; the summary line should be
  corrected so nobody later reads run 3 as a counter-example.
- **PA-I20's remaining half still has no open owner** (carried from
  audit-12). The attach's single-frame gap replay under the store lock is
  `server.zig:1915-1922`. Name it on T4263 or close it by decision.
- **T4350 (PA-I38) is `todo` with no commits a week after it was filed at
  P2.** It is the area's only open regression from a fix; it and T4263 are
  the two P2 items worth taking first.
- **T3244 (PA-I22) is still blocked on T4341**, which is `todo`.
- **T3876's code comment still contradicts the task** (carried):
  `session.zig:1549-1556` calls `liveCount()` (`:1333`) with no lock held.
- No task in the area is `done` with `commits: []`. T4373, T3360, T3356,
  T3378 and T4461-T4471 each name their commit.
- File PA-I40 as P3, `seat: win`, with a note that the shared agent's POSIX
  path is not affected (`tryWaitFn`'s gate is inside `if (is_windows)`).
- Optional, carried: the stale comments at `agent/server.zig:2691` and
  `:2705-2710` (were `:2683`, `:2697-2702`).

Open P0/P1 in the area: none. The highest open items are P2: PA-I38 (T4350),
PA-I22 (T3244, blocked), the PA-I05 / I23 / I32 remainders (T4263).

The next free id is PA-I41.
