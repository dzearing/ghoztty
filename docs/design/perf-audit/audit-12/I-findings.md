# Audit-12, area I: IPC and the agent (T4259)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-14
- **Audit: audit-12, a re-audit of `../audit-11/I-findings.md`** (PA-I01..PA-I37)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75)
- **Input:** `../audit-11/I-findings.md`, `../audit-11.md`, `../README.md`, the
  task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured.**
Every verdict is from reading the code at HEAD and the source diff since
audit-11; every cost is quoted from a commit or task, computed from the code,
or inferred, and says which.

## Method

1. `git log --oneline 8d6825ed75..b48f1993f2` (259 commits) and
   `git diff --stat 8d6825ed75 b48f1993f2 -- src/` (75 files).
2. Twelve commits touch the area. Each source diff was read in full:
   - 76ab4c24e2 (T3152): `apprt/win32/IpcServer.zig`, `ipc_pipe_io.zig`;
   - 69b74ae581 (T3158): `remote/agent/mux.zig`;
   - 0cde7481bb and 47de9ce1f3 (T3165): `remote/agent/server.zig`,
     `session.zig`;
   - c7f669de8d (T3166): `remote/agent/session.zig`;
   - 8b98f0d037 (T3167): `apprt/win32/ipc_remote_dial.zig`,
     `ipc_remote_window.zig`, `remote/relay_account.zig`;
   - e7edde8cb2 (T3228): `termio/Remote.zig`, `termio/mailbox.zig`;
   - 3da3457b81 (T4305), bcac188316 (T4303): `apprt/ipc/args.zig`, `list.zig`,
     `verbs.zig`, `IpcHandlers.zig`, `ipc_list.zig`, `cli/verb_flags.zig`;
   - ae4a8c7b31 (T3195): `ipc_workspaces.zig`;
   - 9433824e12 (T4306), f93251dd23 (T4274): `session_layout.zig`;
   - 2089ce385e (T3265): `remote/test_client.zig` (a test helper only);
   - 1a796976b1 (Mac, merged by d63b6771eb): `cli/split.zig` (help text).
   0c8c9ee8ec (T3298) touches `termio/stream_handler.zig` by a comment only;
   its change is in `renderer/` (area R) and was not reviewed here.
   c7898d0324 (T3302) changes `scripts/perf-baseline.ps1` and the README, no
   source.
3. Around the fixes the code was read at HEAD, not only the hunks:
   `IpcServer.zig:46-90`, `:277-345`, `:352-560`, `:575-640`;
   `ipc_pipe_io.zig:76-176`; `server.zig:925-1000`, `:1153-1266`,
   `:1588-1640` (`bindLocked`), `:1690-1951` (`attachLocked`),
   `:2672-2712` (RELAUNCH replay), `:2754-2863` (`handleFlow`,
   `catchUpLocked`, `catchUpBacklog`); `session.zig:1333-1345`,
   `:1549-1556`, `:1810-1845`, `:1879-1935` (`ingestOutput`),
   `:3378-3412`; `apprt/win32/activity_pool.zig:1-40`, `worker_pool.zig:1-40`
   and T2644's task file for PA-I38.
4. For each PA id: its task file's front matter (status, commits). For every
   id that is not closed, at least one cited line was re-read at HEAD; the
   verdict table marks which ("re-read").
5. New findings only from area code changed since 8d6825ed75, plus what a fix
   commit left behind.

## What moved since audit-11

**Three ids move from fixed (incomplete) to fixed: PA-I06 (c7f669de8d,
T3166), PA-I08 (8b98f0d037, T3167), PA-I19 (69b74ae581, T3158).** PA-I05 is
smaller (0cde7481bb, T3165, with T3166). All four tasks are `done` with those
commits in their front matter. T3152 (76ab4c24e2, not a PA-I id) is `done`.

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `apprt/win32/IpcServer.zig` | 16 blocked listener threads become one acceptor (`acceptLoop` `:424-466`) that waits on every instance's overlapped accept; each connected client is served on a fresh detached thread (`dispatch` `:523-541`, `serveWorker` `:545-549`) | 76ab4c24e2 |
| `apprt/win32/ipc_pipe_io.zig` | `beginAccept` `:96`, `endAccept` `:110`; the event is the caller's, one per instance for the server's life | 76ab4c24e2 |
| `remote/agent/mux.zig` | the pump's re-encode buffer (`:154`) and a drained lane fifo (`:206`) free anything over 256 KiB; a header says why the data lane keeps its fifo and thread; two tests | 69b74ae581 |
| `remote/agent/server.zig` | `handleAttach` splits into `attachLocked` (`:1690`); the grid snapshot is serialized with the store lock released (`:1825-1841`); frees go through `SessionStore.freeUnlinked`; one test seam and one test | 0cde7481bb |
| `remote/agent/session.zig` | `Session.emu_busy` (`:695`), `SessionStore.emu_idle`, `freeUnlinked` `:1810`, `beginEmuBorrowLocked` / `endEmuBorrowLocked` / `waitEmuIdleLocked` `:1821-1845`; `ingestOutput` parks while borrowed (`:1890-1896`) | 0cde7481bb |
| `remote/agent/session.zig` | the history pass borrows the emulator the same way; `historyAlloc` returns the geometry it read under `emu_mutex` (`:1128`); one test seam and one test | c7f669de8d |
| `apprt/win32/ipc_remote_window.zig`, `ipc_remote_dial.zig` | the handler only picks the token tier; the dial worker resolves (and renews) the account token; a `not_signed_in` outcome | 8b98f0d037 |
| `remote/relay_account.zig` | a process mutex around `resolveSessionToken` (`:363`, `:380`) | 8b98f0d037 |
| `termio/Remote.zig`, `termio/mailbox.zig` | `drainRing` grows its slice 1 -> 2 -> 4 KiB while the mailbox stays quiet (`nextDrainSlice`); `Mailbox.queued()` | e7edde8cb2 |
| `apprt/ipc/*`, `IpcHandlers.zig`, `ipc_list.zig`, `cli/*` | `+split --tab`, `tab_group` / `tab_index` / `tab_active` in `+list --json` | 3da3457b81, bcac188316 |
| `ipc_workspaces.zig` | four presenter fields in the workspaces state reply | ae4a8c7b31 |
| `session_layout.zig` | `banner_shown`, `pane_tab` leaf fields (additive) | f93251dd23, 9433824e12 |

No diff in the range: `src/os` (all of it), `src/agent_main.zig`,
`IpcRegistry.zig`, `ipc_session_await.zig`, `LocalAgent.zig`,
`agent_session_count.zig`, `layout_writer.zig`, the `activity_*.zig` files,
and every file under `src/remote/` except `agent/mux.zig`, `agent/server.zig`,
`agent/session.zig`, `relay_account.zig` and `test_client.zig` (so
`agent/main.zig`, `proc.zig`, `foreground.zig`, `agent_log.zig`,
`web_tunnel.zig`, `single_instance.zig`, `holder_image.zig`, `pty_*.zig`,
`pipe_stream.zig`, `client_mux.zig`, `connection.zig`, `tcp_dial.zig` are as
audit-11 read them).

Line shifts in cited files:

- `agent/server.zig`: nothing moves before `:315`. **+11 from `:367` to the
  ATTACH** (`sendRepaint` `:959` is `:970`, `sendDataFramed` `:970` is `:981`,
  the control lane `sendJson` `:943` is `:954`, the writer's `wire` list
  `:1143` is `:1154`, `flushWire`'s write `:1251` is `:1262`,
  `catchUpBacklog`'s call in the writer `:1231` is `:1242`). **+47 after the
  ATTACH**: `catchUpLocked` `:2762-2797` is `:2809-2844`, `catchUpBacklog`
  `:2807-2816` is `:2854-2863`, the RELAUNCH replay `:2633-2658` is
  `:2680-2705`, `handleViewerFetch` `:3165` is `:3212`, `deliverWeb`
  `:3229-3232` is `:3276-3279`, the session CPU pump spawn is `:2998`.
- `agent/session.zig`: `history_every_ms` `:1894` is `:1995`; `historyAlloc`
  is `:1128`; the reaper's two table walks are `:2070` and `:2084`; the
  foreground query `:2503` is `:2612`; `SessionTable.freeUnlinked`
  `:1521-1528` is `:1549-1556`.
- `apprt/win32/IpcServer.zig`: rewritten around the accept path. The
  acceptor spawn is `:324`; `awaitSessions` `:434-463` is `:575-604`;
  `runRemoteDial` `:479-501` is `:620-642` (its worker spawn `:622`).
- `apprt/win32/ipc_pipe_io.zig`: `conn` / `finish` / `awaitHangup` / `cancel`
  `:109-133` are `:145-176`.
- `apprt/win32/App.zig` (not an area file; cited by PA-I35): the
  persistence-off branch of `syncSessionLayout` is `:3471-3486` (the function
  starts at `:3469`).

Still `todo` with no commits: T3315, T3870, T3871, T3872, T3873, T4133,
T4189, T4200, T4201, T4232, T4252 (PA-I36, PA-I37), T3876, T4121, T4219, and
the two follow-ups the fixes filed: T4263 (PA-I05 part 3) and T4264 (the
other GUI-thread token callers). T3244 is `blocked(needs C: free space ...;
T4341)`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-11's mechanism and line numbers hold.
"Re-read" marks lines read at HEAD this round; cites without it rest on the
file having no diff, or on the shift computed above.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `IpcServer.zig:324`, `:534`, `:622` (re-read: all three pass `thread_stack.config`); `server.zig:736`, `:742`, `:748`, `:2235`, `:2887`, `:2998` (grep, the spawn lines read) | The new IPC spawns keep the 64 KB commit. The per-request spawn itself is PA-I38 | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`; `connection.zig:4596` | Files unchanged | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:189` (re-read); `server.zig:900` (`enqueueOwned`), `:981-993` (re-read) | +11 | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig` (the T3018 lines are before `:674`, unmoved) | Not re-read; no hunk touches them | n/a | closed |
| PA-I05 | fixed (incomplete), **smaller** | the snapshot is serialized outside the store lock: `server.zig:1825-1841` (re-read). The history is too: `session.zig:3435-3441` (re-read). Left under the lock: the snapshot's copy into its frame, `:1944` -> `:981-993` (re-read; PA-I39), and the overlap T4263 names | T3165 and T3166 did what their titles say. `bindLocked` (`:1741`, before the window) sets `sent_offset = out_offset` (`:1634`, re-read) and the session's reader is parked, so the writer's `catchUpBacklog` has nothing to frame for the borrowed session during the window | computed: megabytes of serialize moved off the lock; one allocation and one copy of the snapshot's size stay under it | T3165, T3166 done; rest is **T4263** (todo P2) and PA-I39 |
| PA-I06 | **fixed (c7f669de8d, T3166)** | `session.zig:1995` (`history_every_ms`, re-read), `:1128` (`historyAlloc`, re-read), `:3378-3412` (re-read: the ring copy, still under the lock) | The history walk runs with the store lock released and `emu_busy` set; only that session's reader waits, once per 5 minutes. The ring copy before it was never part of this id | quoted (T3166 commit): tens of ms on a 4 MB scrollback, off the lock | T3166 done |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-428`; `pty_holder_child.zig:883-889` | Files unchanged | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | **fixed (8b98f0d037, T3167)** | `ipc_remote_window.zig:108-121` (re-read: the handler calls `isAccountSignedIn`, a file check, and sets `resolve_account`), `:160-165` (the worker resolves); `IpcServer.zig:620-642`; `tcp_dial.zig:180` (re-read: `tcpConnectToHost`, no timeout) | The renewal is off the GUI thread for this verb. The connect still has no timeout of its own, so a black-holed host holds one worker thread and one of 16 pipe instances for the OS connect timeout: T3022's design, not a GUI cost | quoted (T3167 commit): `+list` answers in 57 ms during an 8 s stalled renew, was 7951 ms | T3167 done; other callers are T4264 (todo P2) |
| PA-I09 | fixed (bea77bb091, T3023), unchanged | `session.zig:2571-2612` (was `:2470-2538`); `foreground.zig:128-133`; `proc.zig:1369-1398` | Its remainder is PA-I34 | computed: one table query per 10 s | closed |
| PA-I10 | fixed (ea2d5023b6, T3024), unchanged | `IpcServer.zig:575-604` (re-read: generation read, post, `waitPast`); `termio/bringup_signal.zig:27-54` | Same code, now run by a per-request worker instead of a listener. `termio/Remote.zig` has a diff (T3228) that does not touch the bump; `Surface.zig`'s readiness fields were not re-read (confidence medium for that clause, as audit-11) | quoted (T3024): 1 GUI check when already bound, 2 when it binds during the wait | closed |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged in effect | `ipc_pipe_io.zig:33` (`io_timeout_ms = 5000`, re-read), `:145-176`; `IpcServer.zig:653-654`, `:557` | T3152 kept every bounded read, write and hang-up wait; `deinit` still cancels each instance every pass (`:392-394`, `:393` re-read) | n/a | closed |
| PA-I12 | fixed (incomplete) (1be609e642, T3026), **smaller** | left per call on purpose: `os/ipc_client.zig:189-195`, `pipe_stream.zig:483-484` (files unchanged). The third site, the server's per-accept event (`ipc_pipe_io.zig:124-130`, re-read), is no longer on the production path: `acceptLoop` uses one event per instance for the server's life (`IpcServer.zig:308-313`, `:475`) | A side effect of T3152 | computed: two syscalls fewer per IPC request (the accept's `CreateEventExW` / `CloseHandle`) | closed; residue scoped out in the task |
| PA-I13 | fixed (3e883d1651, T3027), unchanged | `LocalAgent.zig:94`, `:1432-1457`, `:616-632`, `:707` | File unchanged | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed (incomplete) (a8108bd61b, T3028), unchanged | not bounded: `sendRepaint` `server.zig:970-973` -> `sendDataFramed` `:981-993`, the control lane `:954-956` (all re-read); the "bytes lost" marker in `catchUpLocked` `:2813-2822` (re-read) | +11 / +47, same code | inferred: at most one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading | rest is T4200 (todo P3); its cites moved |
| PA-I15 | fixed (0b1e8146f7, T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | File unchanged | quoted (T3029, inferred there): 50-65 MB per exited session, removed | closed |
| PA-I16 | fixed (32957e5357, T3030), unchanged | `pty_child.zig:1033` | File unchanged | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031, 0f71734a42); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47`; `grid_snapshot.zig:130` | Not re-opened, not re-read | quoted (T3031): about 0.4 MB per session at first byte | closed |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` | File unchanged | n/a | closed |
| PA-I19 | **fixed (69b74ae581, T3158)**; the second parse is kept by decision | `agent/mux.zig:154` (re-read), `:206` (re-read), header `:24-35` (diff read) | The memory half is fixed: a buffer over `protocol.Reader.retain_capacity` (256 KiB, `protocol.zig:2825`) is freed once drained. The re-encode and the second reader thread stay, and the header gives the reason: the data handler is a blocking PTY write, so running it from the pump would stall every control frame behind a child that is not reading. A test pins it (`:320`) | computed: a 2 MiB paste no longer pins about 2 x 2 MiB per connection; the re-encode stays on the keystroke direction | T3158 done |
| PA-I20 | fixed (incomplete), unchanged | attach ahead of a snapshot, one frame of the whole gap under the lock: `server.zig:1907-1914` (re-read). No snapshot: `:1900-1906` (re-read), one piece per hold. Relaunch: PA-I32 | The snapshot branch is as audit-11 left it | computed: up to min(gap, room) copied in one frame under the lock, snapshot branch only | **no open owner**: T3165 closed and T4263's text names only the relaunch half (see hygiene) |
| PA-I21 | fixed (f32252a8e9, T3148), unchanged | `server.zig:2809-2844`, `:2854-2863`, callers `:1905`, `:2704`, `:2768` (re-read) | +47, same code | n/a | closed. What it left is PA-I36, PA-I37 |
| PA-I22 | still open | `agent/main.zig:171-189` (`:189` re-read: release builds take `std.heap.smp_allocator`) | Unchanged | quoted (audit-6.md): agent base 17.4 MB | T3244, P2, now `blocked(...)` on disk space (T4341) |
| PA-I23 | still open | `server.zig:2695` (`feedEmulator` of the whole replay; re-read), unlock `:2705` | +47, same code | computed (audit-4): up to about 100 ms per full ring | owner moved: **T4263** (todo P2), item 1 |
| PA-I24 | still open | `proc.zig:246`, `:1478` (the table buffers, grep); `server.zig:233` (re-read), the catch-up piece `:2834` (re-read), `:1910`, `:2684` | Same allocation class | inferred | T3315 todo P3; its title cites `server.zig:231/2712`, now `:233/:2834` |
| PA-I25 | still open | `agent/agent_log.zig:83-90` (re-read); the ATTACH line is `server.zig:1936` (re-read) and is still written after the store lock is taken back | Unchanged in effect. T3165 did not move the log line out of the hold | inferred: about ten syscalls per line, one of them per attach under the store lock | T3870 todo P3 |
| PA-I26 | still open, lines moved | `server.zig:3212-3257` (`handleViewerFetch`, start re-read), `:3276-3279` (`deliverWeb`, re-read); `web_tunnel.zig:163-198`, `:435-484` | +47 | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3; its cite `server.zig:3116-3160` is `:3212-3257` |
| PA-I27 | still open | `web_tunnel.zig:493` (re-read: a fresh `http.Client` per job) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1154` (`wire` list for the writer's life; re-read), `:1262` | +11. T3165 does not change the size of the snapshot frame, so the upper bound stands | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058` (`beat_slice_ms = 1000`; re-read), `:1064` | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | fixed (140e512323, T3075), unchanged | `apprt/win32/agent_session_count.zig:117` | File unchanged | computed: 16 MB of commit per live worker became 64 KB | closed |
| PA-I31 | still open | `agent/holder_image.zig:142-146` (re-read), `:175-226` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update | T4189 todo P3; T4121 (disk half) todo |
| PA-I32 | still open, lines moved | `agent/server.zig:2680-2688` (ring-sized scratch payload), `:2695` (fed to the emulator), `:2696` (freed), `:2703-2704` (`catchUpLocked` slices the start of the same span again), unlock `:2705` (all re-read) | +47, same code. The stale comments are now `:2683` and `:2697-2702` | computed: one extra ring-sized (2 MiB) allocation and copy per relaunch of a full ring, plus one chunk allocation under the store lock | owner moved: **T4263** (todo P2), item 2 |
| PA-I33 | fixed (140e512323, T3075), unchanged | `apprt/win32/LocalAgent.zig:626`, `:289` | File unchanged | computed: a 16 MB stack commit per app start became 64 KB | closed |
| PA-I34 | still open, lines moved | `agent/session.zig:2070` (`sampleProcessTable`, re-read), `:2084` (`refreshForegroundCommands`, re-read), `:2612` (`queryWindowsIn`, re-read) -> `foreground.zig:130` -> `proc.zig:1369` | Same code about 100 lines lower | quoted and computed (audit-8): on the order of 1M cycles/s averaged, upper bound | T4201 todo P3 |
| PA-I35 | still open, lines moved | `apprt/win32/App.zig:3471-3472` (re-read: `session_layout.clear(gpa, self.layoutWriter())`), `layout_writer.zig:94` (re-read: `.{ .stack_size = 256 * 1024 }`) | `layout_writer.zig` unchanged; `session_layout.zig`'s diff adds two leaf fields and does not touch `clear` | computed (audit-10): per sync with persistence off, one allocation, one wake and one failed delete; 192 KB of extra commit in every configuration | T4232 todo P3; its `App.zig` cite moved |
| PA-I36 | still open, lines moved | `server.zig:2854-2863` (`catchUpBacklog`, re-read), `:2834-2835` (re-read) | +47, same code | computed (audit-11): N allocations and copies of 64 KiB per hold for N sessions behind | T4252 todo P3; its cites `:2807-2816`, `:2786-2796` are `:2854-2863`, `:2833-2843` |
| PA-I37 | still open, lines moved | `server.zig:2843` (the re-mark, re-read), `:1168` and `:1242` (the writer's loop, re-read), `:1262`, `:246` and `:279` (`coalesceRun`) | +11 / +47, same code | computed (audit-11): 64 writes and 64 store-lock takes per 4 MiB of one session's backlog, was 1 write and 16 frames | T4252 todo P3 |

## Fixed this round

### PA-I06: the history pass under the store lock (T3166, c7f669de8d)

- **Was:** `snapshotRingsWith` called `s.historyAlloc(alloc)` inside the store
  lock hold that also copied the ring.
- **Now** (`session.zig`, the hunk at old `:3390`): `beginEmuBorrowLocked(s)`,
  unlock, `historyAlloc`, lock, `endEmuBorrowLocked(s)`. `historyAlloc` takes
  `emu_mutex` and now returns the rows and columns it read under that hold,
  because a resize can land between the caller's store-lock read and the
  serialize.
- **What keeps the pairing:** `ingestOutput` (`:1890-1896`) waits on
  `emu_idle` with the store lock given up while `emu_busy` is set, so the ring
  and `out_offset` do not move; the code asserts it
  (`std.debug.assert(s.out_offset.value == at)`).
- **Complete for what the id said.** The session's own output waits for the
  serialize once per `history_every_ms` (5 minutes); that is the stated trade.
- **Tests, quoted from the commit, not run here:** a new agent test checks
  the store lock is free inside the serialize and another session's output
  passes.

### PA-I08: the relay token renewal on the GUI thread (T3167, 8b98f0d037)

- **Was:** `handleNewRemoteWindow` called `resolveAccountToken(arena)` on the
  GUI thread, which renews over HTTP when the stored token has under 60 s.
- **Now:** the handler asks only `isAccountSignedIn` (`relay_account.isSignedIn`:
  "file presence, no decrypt") and sets `resolve_account`; `runRemoteDial`
  (`ipc_remote_window.zig:160-165`) resolves on the dial worker and falls back
  to the env token, or answers the same "not signed in" text.
- **Complete for this verb.** The other `resolveToken` callers are T4264.

### PA-I19: the agent mux's retained buffers (T3158, 69b74ae581)

- **Fixed:** the two buffers that kept the size of the largest inbound frame
  for the connection's life are freed above 256 KiB.
- **Kept by decision, with the reason in the file header and a test:** the
  data lane's fifo, re-encode and second reader thread.

### PA-I05 (smaller): the ATTACH snapshot (T3165, 0cde7481bb)

- **Was:** `gridSnapshotAlloc` ran inside `handleAttach`'s store-lock hold.
- **Now** (`server.zig:1825-1841`): the borrow described above; after
  re-taking the lock the code checks the session is still in the table and
  still bound to this connection before it sends anything.
- **Checked:** `handleAttach` waits out an earlier borrow before it binds
  (`waitEmuIdleLocked`); every free of a tabled session goes through
  `SessionStore.freeUnlinked`, which waits for the borrow, so the borrowed
  pointer stays valid; `bindLocked` moved `sent_offset` to the tail before the
  window opens, so the writer thread cannot frame ring bytes ahead of the
  repaint.
- **Left:** PA-I39 below, and T4263.

## Review of the commits that touched the area

### 76ab4c24e2 (T3152): one acceptor for the 16 pipe instances

- **Did it do what it says?** Yes, as read. An idle server holds one thread
  in `WaitForMultipleObjects` over the wake event and one event per accepting
  instance (`:436-443`); no poll, no timed wake. The commit's own figure,
  quoted: an idle Debug app goes from 95 threads to 80 with the wakeup rate
  unchanged.
- **Shutdown** no longer needs throwaway client connects; the acceptor aborts
  each outstanding accept and waits for its completion before `deinit` closes
  the handles (`:458-465`).
- **New cost: a thread is created and destroyed for every request.** This is
  PA-I38.
- **Smaller notes, not findings:** each accept completion makes the acceptor
  poll every accepting instance's event with a zero wait (`:451-454`, up to 15
  syscalls) and each request wakes the acceptor twice (the accept, then the
  worker's `SetEvent`). `acceptFailed` sleeps 10 ms on the one acceptor
  (`:516`), so a failing instance now delays accepts on the other 15 for that
  long, up to 8 times; before, only its own listener slept.

### 0cde7481bb, 47de9ce1f3 (T3165) and c7f669de8d (T3166)

Covered above. Three more notes:

- **The borrow is honoured by three parties only** (the session's reader, a
  second ATTACH or history pass, a free). `handleResize` -> `setGeometry`
  (`server.zig:1981`), the ring copy of a snapshot pass and `handleRelaunch`
  take `emu_mutex` while holding the store lock, so one that meets a borrowed
  session waits for the serialize with every session stalled behind it. This
  is already filed as T4263 item 3, with T3166's second borrower noted in its
  log. Not given a new id.
- **`emu_idle` is one store-wide condition and is broadcast** at the end of
  every borrow. Waiters are at most the borrowed session's reader, one
  ATTACH and the reaper; no cost worth a finding.
- **No allocation, copy or lock was added to the live output path** other
  than the `while (s.emu_busy)` test in `ingestOutput`, one load under a lock
  already held.

### 8b98f0d037 (T3167)

- **New cost, already tracked:** `relay_account.resolveSessionToken` is now
  serialized by a process mutex (`:363`, `:380`). A GUI-thread caller (machine
  chooser, reconnect ladder, activity panel) that arrives while the dial
  worker is inside a stalled renewal now waits on the mutex for that
  renewal, then finds the fresh token and makes no request. Without the mutex
  it would have started its own renewal and stalled on that instead, so the
  GUI's worst case is unchanged. T4264 removes those callers from the GUI
  thread; the mutex wait goes with them.

### 69b74ae581 (T3158)

Covered above. The trim is a capacity compare on the drained path; a steady
stream of keystrokes never reaches 256 KiB, so it adds no churn (the test at
`mux.zig:299` checks a small steady state keeps its buffer).

### e7edde8cb2 (T3228): the app's agent drain

- **What it does:** `drainRing` pops up to 4 KiB (`max_parse_slice`,
  `Remote.zig:2314`) instead of a fixed 1 KiB once consecutive slices post
  almost nothing to the IO mailbox. Quoted from the commit: 1,775 bytes per
  lock cycle against the old 1,024 ceiling on a forced backlog.
- **New cost (computed):** two `Mailbox.queued()` calls per slice, each a
  take of the queue's mutex (`datastruct/blocking_queue.zig:175-178`), on top
  of `underPressure`'s one. Live output arrives at about 430 B per wake
  (quoted), so that is two uncontended lock pairs per wake. The stack buffer
  grows from 1 KiB to 4 KiB. Not a finding.
- **The per-wake budget is unchanged** (512 KiB, now explicit).

### 3da3457b81, bcac188316, ae4a8c7b31, f93251dd23, 9433824e12

- `+list --json` calls `paneTab` per leaf (`ipc_list.zig:421-425`), which
  walks the tab's tree twice, but both walks return at once for an untabbed
  pane (`pane_tabs.zig:135`, `:148`: `tab_group == 0`). Quadratic only in the
  number of tabbed panes, capped by `max_tabs`. Not a finding.
- The workspaces state reply and the two layout fields are additive and off
  any hot path.

## New findings

### PA-I38: every IPC request creates and destroys a thread, and on the NVIDIA driver each one strands about 64 KB

- **Priority:** P2. **Confidence:** high on the mechanism (read); the 64 KB
  is quoted from T2644, not measured for this path. **From:** 76ab4c24e2
  (T3152).
- **Where:** `src/apprt/win32/IpcServer.zig:534-535` (in `dispatch`, `:523-541`),
  `:545-549` (`serveWorker`).
- **Code relied on:**
  - `:534`: `if (std.Thread.spawn(thread_stack.config, serveWorker, .{ self, idx })) |thread| {`
  - `:535`: `thread.detach();`
  - `activity_pool.zig:7-9`: "Every thread the process creates while a GL
    context is alive strands ~64 KB in the NVIDIA driver (T2644), so each of
    those requests leaked a little, forever."
  - T2644's log: "`nvoglv64!DllMain` DLL_THREAD_ATTACH VirtualAllocs 64 KB per
    NEW thread (GL or not) and never frees it".
- **What happens:** before T3152 the 16 listeners were created once, at
  server start. Now each connected client gets a new OS thread that exits when
  the request is answered. Every CLI verb is one request: `+set-state` and
  `+set-banner` from an agent's hooks, `+list`, `+send-keys`, `+read`. This is
  the pattern T2644, T2671, T2990, T3008 and T3122 each removed from other
  parts of the app by moving the work onto a `reusable_thread.Pool`; T3122
  did it for the Activity Monitor one audit ago. The IPC server is now the
  most frequent thread creator in the process.
- **Cost:**
  - quoted (T2644) and computed: about 64 KB of private memory that is never
    returned, per request, on a box whose GL driver is NVIDIA's and while any
    pane's GL context is alive. 1,000 requests is about 64 MB. An agent
    session whose hooks post state and banner changes makes a few requests
    per tool call, so a day of use can be thousands of requests.
  - inferred, on every driver: one thread creation and exit on the latency
    path of each request (a kernel object, a 64 KB stack commit, a
    DLL_THREAD_ATTACH and DETACH call into every loaded module), where the
    old listener was already running.
- **Not measured by T3152:** its A/B was idle thread count and idle wakeups
  only. The floor's memory meters do not drive IPC requests in volume.
- **Fix:** serve connections from a parked-thread pool, as
  `activity_pool.zig` does: one file-level `reusable_thread.Pool` (a small
  `max_idle`, 2 to 4: requests execute one at a time on the GUI thread, so
  more than a few workers are only ever waiting on slow clients) and
  `pool.spawn(serveWorker, ...)` + `detach` in `dispatch`. The fallback to
  serving on the acceptor stays. The remote-dial worker at `:622` can use the
  same pool.
- **Risk:** low. The pool's parked threads wait on a `ResetEvent` and do not
  poll (audit-11 read `os/reusable_thread.zig:179-181`). `listeners_live`
  already counts jobs, not threads, so shutdown is unchanged; the pool must
  not be shut down while a worker is still parked in a request (the Activity
  Monitor's pool is never shut down for the same reason).
- **Test:** the acceptance census `activity_pool` has (`threadsCreated`
  against jobs) applied to N `+list` calls: threads created must stay flat.
- **Duplicate elsewhere:** none found in the task files (searched for the
  worker and for T3152 follow-ups). Area M may report the same lines as a
  leak.

### PA-I39: an ATTACH still copies its whole grid snapshot into a second buffer under the store lock

- **Priority:** P3. **Confidence:** high on the mechanism, low on it being
  felt. **From:** 0cde7481bb (T3165); it is what PA-I05 part 2's fix left.
- **Where:** `src/remote/agent/server.zig:1944` (the call, after the lock is
  re-taken at `:1832`), `:981-993` (`sendDataFramed`).
- **Code relied on:**
  - `:1944`: `if (b.len > 0) self.sendRepaint(s.channel, snapshot_at, b) catch {};`
  - `:988-990`: `const payload = try self.alloc.alloc(u8, protocol.DataPayload.encodedLen(bytes.len));` /
    `_ = dp.encodeInto(payload);`
- **What happens:** T3165 moved the serialize out of the hold. The result is
  then framed under the store lock by allocating a second buffer of the same
  size and copying the snapshot into it, and the first buffer is freed when
  `attachLocked` returns. The ring replay paths stopped doing this in T3017
  (`allocDataPayload`: the bytes are written straight into the frame they go
  out in).
- **Cost (computed from the code, not measured):** per attach with a
  snapshot, one allocation and one block copy of the snapshot's size under
  the lock every session's output append waits on, and two copies of the
  snapshot alive at once. T3165's own words for the size: "a
  scrollback-bearing snapshot is megabytes". A copy of a few megabytes is
  well under the serialize it follows, so this is the small end of what
  PA-I05 was. The allocation is above the 32 KiB class PA-I24 describes.
- **Fix:** have the snapshot serialize into a buffer that already has the
  DATA payload header reserved (the `allocDataPayload` / `dataPayloadBody` /
  `enqueueDataPayload` shape, `:999-1009`), outside the lock; under the lock
  only write the header and enqueue. `gridSnapshotAlloc` would take a prefix
  length or a writer.
- **Risk:** low. The offset in the header (`snapshot_at`) is known before
  the window opens and asserted unchanged after it (`:1840`). The frame type
  depends on `repaintDataNegotiated`, which does not change after the
  handshake.
- **Duplicate elsewhere:** none known. T4263 does not name it. It is a
  natural rider on T4263 or T4200 (which owns the unbounded repaint, PA-I14).

Nothing else new was found in the area's changed code.

## Outside the PA list

- **T3876 is not fixed.** `SessionTable.freeUnlinked`
  (`agent/session.zig:1549-1556`, re-read) still calls `self.liveCount()` with
  no lock held. The comment beside it calls that "a racy read of two map
  sizes", but `liveCount` (`:1333-1340`, re-read) iterates the map and reads
  each session's `alive`, which is what the task is about. `todo`, no
  commits. T3165 added a store-lock take just above it
  (`SessionStore.freeUnlinked` `:1810-1815`) and releases it before the call.
- **T4219** (todo, P2) still owns the agent-backed harnesses that were red in
  the main checkout.
- **T3302** (c7898d0324) gives the baseline a busy measurement on the default
  agent path (`busy_agent`, `busy_agent.agent`, `busy_agent.perf.agent_feed`).
  That is the first number this area's hot path has in the baseline; the
  catch-up path (PA-I36, PA-I37) is still not exercised by it, since a flood
  to a viewer that keeps reading never falls behind.
- No correctness defect was looked for beyond the commits read. One
  behaviour was noted and not judged: when an ATTACH finds its session closed
  or taken during the snapshot window it returns after the `ATTACHED alive`
  reply has already gone out, with no repaint (`server.zig:1839`).

## Checked and found clean

- **The T3165 window cannot reorder output.** The writer's
  `catchUpBacklog` ignores `emu_busy`, but `bindLocked` (`:1634`) sets
  `sent_offset` to the tail before the window and the session's reader is
  parked, so `catchUpLocked` returns at `:2811` (re-read) for the borrowed session.
- **The acceptor does not poll** (`IpcServer.zig:443`,
  `WaitForMultipleObjects(..., INFINITE)`), and a worker hands its instance
  back with one `SetEvent` (`:548`).
- **Every new production thread spawn in the area passes
  `thread_stack.config`** (`IpcServer.zig:324`, `:534`). The two `.{}` spawns
  added to `server.zig` and `mux.zig` are in tests.
- **`isAccountSignedIn` on the GUI thread is a file check**
  (`relay_account.zig:356-360`, diff context read; Windows has no keyring lookup in
  that path per its doc comment, which was not traced further).
- **T3158 adds nothing per keystroke** beyond two capacity compares.
- **`+list --json` stays linear for untabbed panes.**

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher and installer; the
renderer, viewer, pane-tab, header and resize changes in this range (areas R,
M, V, W), including `Window.zig`'s 2,609-line diff, `Surface.zig` and T3298;
`src/apprt/gtk/` and the macOS code paths of the shared agent; the new unit
tests' bodies beyond the ones named; `App.zig`'s 44-line diff except the
PA-I35 branch; and anything that needs a measurement to decide (the per-thread
driver cost on the IPC path for PA-I38, request latency before and after
T3152, catch-up throughput for PA-I37, the hold time for PA-I36 and PA-I39,
the real cost of PA-I31, PA-I32, PA-I34 and PA-I35, the power cost of PA-I29,
the typical size of PA-I28).

## Summary

Counts over the 37 existing ids plus this round's two new ones (counted as
`../audit-11.md` counts them: "fixed" includes the incomplete ones, and PA-I17
is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 22 | 4 (I05, I12, I14, I20) | 14 | 2 smaller (I05, I12) | 0 new (I17 in part, carried, closed by decision) | 2 (I38, I39) |

- **fixed since audit-11:** 3, all moving from "fixed (incomplete)" to
  complete, so the all-rounds total stays 22: PA-I06 (c7f669de8d, T3166),
  PA-I08 (8b98f0d037, T3167), PA-I19 (69b74ae581, T3158; its second parse is
  kept by decision).
- **fixed (all rounds):** 22, of which 18 complete (PA-I01, I02, I03, I04,
  I06, I07, I08, I09, I10, I11, I13, I15, I16, I18, I19, I21, I30, I33) and 4
  incomplete (PA-I05, I12, I14, I20)
- **still open:** 14 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I31, I32,
  I34, I35, I36, I37)
- **changed:** 2, both smaller: PA-I05 (0cde7481bb, T3165: the snapshot
  serialize is off the store lock) and PA-I12 (76ab4c24e2, T3152: the server
  no longer creates an event per accept)
- **wrong:** 0 new. PA-I17 stays as audit-8 left it (wrong in part, closed
  by decision, T3031)
- **new:** 2: PA-I38 (P2, from T3152) and PA-I39 (P3, left by T3165)

Regressions from a fix commit this round: **one, PA-I38.** T3152 removed 15
idle threads and put a thread creation on every IPC request; on the NVIDIA
driver that is the per-thread leak T2644 measured, at the rate of the CLI's
use. It was not measured here.

Line references in open tasks that moved:

- T4252 (PA-I36, PA-I37): `server.zig:2807-2816` is `:2854-2863`;
  `:2786-2796` is `:2833-2843`; the writer's call `:1231` is `:1242`.
- T3871 (PA-I26): `server.zig:3116-3160` is `:3212-3257`; `deliverWeb` is
  `:3276-3279`.
- T3315 (PA-I24): `server.zig:231/2712` is `:233` (`catch_up_chunk`) and
  `:2834` (the piece allocation).
- T4200 (PA-I14): `sendRepaint` is `:970-973`, `sendDataFramed` `:981-993`,
  the control lane `:954-956`, the marker in `catchUpLocked` `:2813-2822`.
- T4263 (PA-I23, PA-I32): the relaunch replay is `:2680-2705`
  (`feedEmulator` `:2695`, `catchUpLocked` `:2704`).
- T4232 (PA-I35): `App.zig:3468-3473` is `:3471-3472`.
- T4201 (PA-I34): `session.zig` `:2070`, `:2084`, `:2612`.
- T3870 (PA-I25): the ATTACH log line is `server.zig:1936`.

Task hygiene:

- **PA-I20's remaining half has no open owner.** T3165 carried PA-I20 and is
  `done`; T4263's summary lists "PA-I20/PA-I32" but describes only the
  RELAUNCH copy. The attach's single-frame gap replay under the store lock
  (`server.zig:1907-1914`) should be named on T4263, or closed by decision
  (it is a copy of at most the ring, about 2 MiB, per delta re-attach).
- **PA-I23 and PA-I32 changed owner** from T3165 (done) to T4263 (todo P2).
  T4263 is not in audit-11's requeue list; add it, and T4264.
- **T3244 (PA-I22) is `blocked(needs C: free space ...; T4341)`**, not
  `todo`. It is still open and should stay in the requeue list.
- **T3876's code comment now contradicts the task** (see above); the task
  stands.
- File PA-I38 as a P2 task and PA-I39 as P3 (or as a rider on T4263).
- Optional, carried: the stale comments at `agent/server.zig:2683` and
  `:2697-2702` (were `:2636`, `:2650-2655`).

Open P0/P1 in the area: none. The highest open items are P2: PA-I38 (new),
PA-I22 (T3244), the PA-I05 / I23 / I32 remainders (T4263).

The next free id is PA-I40.
