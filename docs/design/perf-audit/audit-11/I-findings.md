# Audit-11, area I: IPC and the agent (T4238)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-09
- **Audit: audit-11, a re-audit of `../audit-10/I-findings.md`** (PA-I01..PA-I35)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107)
- **Input:** `../audit-10/I-findings.md`, `../audit-10.md`, the task files under
  `docs/design/windows-parity-tasks/`, `../audit-9/I-findings.md` for older
  cites

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 files).
2. Three commits touch the area. Each diff was read in full:
   - f32252a8e9 (T3148): `src/remote/agent/server.zig`, the catch-up path and
     one new test;
   - 36e677db95 (T3122): `src/apprt/win32/activity_pool.zig` (new),
     `activity_dial.zig`, `activity_machines.zig`, `activity_probe_conn.zig`,
     `ActivityMonitor.zig` (the Activity Monitor's network workers, part of
     the app's agent link);
   - 11447bc536 (T3129): `src/remote/relay_signin.zig`,
     `relay_suspend.zig` (a `defer alloc.free(path)` at five sites).
3. Around T3148 the code it changes behaviour for was read at HEAD, not only
   the hunks: `server.zig:225-310` (queue bound, `catch_up_chunk`,
   `coalesceRun`), `:900-1050` (queue room, `noteBacklog`, `bridgeData`),
   `:1142-1253` (`writerLoop`, `flushWire`), `:1845-1905` (ATTACH replay),
   `:2625-2660` (RELAUNCH replay), `:2700-2816` (`handleFlow`,
   `catchUpLocked`, `catchUpBacklog`), and `session.zig:1779-1832`
   (`onChildOutput`, `ingestOutput`). `os/reusable_thread.zig:1-200` was read
   for T3122.
4. For each PA id: its task file's front matter (status, commits). For every
   id that is not closed, at least one cited line was re-read at HEAD; the
   verdict table marks which ("re-read").
5. New findings only from area code changed since 2c97a82107, plus what a fix
   commit left behind.

## What moved since audit-10

**One id closed: PA-I21, by f32252a8e9 (T3148).** T3148 is `done` with that
commit in its front matter.

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `remote/agent/server.zig` | `catchUpLocked` frames one `catch_up_chunk` piece per call and marks the connection backlogged when more is owed; comments; one new test at `:7515` | f32252a8e9 |
| `apprt/win32/activity_pool.zig` (new) | one `reusable_thread.Pool` (`max_idle = 8`) for the Activity Monitor's three network workers | 36e677db95 |
| `apprt/win32/activity_dial.zig:192`, `activity_machines.zig:222`, `activity_probe_conn.zig:418` | `std.Thread.spawn(thread_stack.config, ...)` + `detach` becomes `activity_pool.spawnDetached(...)` | 36e677db95 |
| `apprt/win32/ActivityMonitor.zig:1010-1016` | the close log line also prints the pool's job and thread counts | 36e677db95 |
| `remote/relay_signin.zig`, `remote/relay_suspend.zig` | the relay account path is freed after use | 11447bc536 |

No diff in the range: `src/cli`, `src/os` (all of it), `src/termio`,
`src/apprt/ipc*`, `src/agent_main.zig`, `IpcServer.zig`, `IpcHandlers.zig`,
`IpcRegistry.zig`, `ipc_pipe_io.zig`, `ipc_remote_window.zig`,
`ipc_session_await.zig`, `ipc_list.zig`, `LocalAgent.zig`,
`agent_session_count.zig`, `layout_writer.zig`, `session_layout.zig`, and
every file under `src/remote/` except the three named above
(`git diff --stat` over those paths lists only `server.zig`,
`relay_signin.zig`, `relay_suspend.zig`).

Line shifts in cited files:

- `agent/server.zig`: nothing moves before `:2747`. `catchUpLocked` was
  `:2750-2784` and is `:2762-2797`; `catchUpBacklog` was `:2791-2800` and is
  `:2807-2816`. **Everything after is +16**: PA-I26's `:3149-3193` is
  `:3165-3209` (`handleViewerFetch`) and `:3213-3216` is `:3229-3232`
  (`deliverWeb`); the session CPU pump spawn `:2935-2939` is `:2951-2955`; the
  waived test double `:5323` is `:5339`.
- `apprt/win32/App.zig` (not an area file; cited by PA-I35): the
  persistence-off branch of `syncSessionLayout` was `:3430-3435` and is
  `:3468-3473` (T4240 and T3149 added lines above it).
- `activity_probe_conn.zig`: audit-10's spawn cite `:416` is `:418` and is no
  longer a `std.Thread.spawn`.

Still `todo` with no commits: T3158, T3165, T3166, T3167, T3244, T3315, T3870,
T3871, T3872, T3873, T4133, T4189, T4200, T4201, T4232 (filed for PA-I35),
T3876, T4121, T4219.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-10's mechanism and line numbers hold.
"Re-read" marks lines read at HEAD this round; cites without it rest on the
file having no diff.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1882`; `agent/main.zig:1888`, `:2302`, `:2362`; `agent/web_tunnel.zig:152`; `IpcServer.zig:272`, `:481` | Files unchanged | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`; `connection.zig:4596` | Files unchanged | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:189` (re-read); `server.zig:889-911`, `:970-982` (re-read) | `server.zig` unchanged before `:2747` | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:484-599` | File unchanged | n/a | closed |
| PA-I05 | fixed (incomplete), **smaller** | under the store lock: `server.zig:1655` + `:1791` (re-read: the grid snapshot), `session.zig:3319` (re-read: `historyAlloc`). The third residue, the writer's refill at old `:2791-2800`, is one piece per session per hold now (`:2807-2816`, re-read) | T3148's share is done; the ATTACH snapshot and the history pass are as they were | computed: one 16 KiB batch parse at most per waiter | T3165, T3166 still todo P2; T3148 done |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1894` (`history_every_ms`, re-read), `:3319` (re-read) | File unchanged | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-428`; `pty_holder_child.zig:883-889` | Files unchanged | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112` (re-read), `:124-158`, `:206-220`; `IpcServer.zig:479-501`; `tcp_dial.zig:180` (`tcpConnectToHost`, no timeout; re-read) | Files unchanged | inferred: one renewal round trip of GUI freeze near expiry; about 21 s of one worker and one of 16 listeners | T3167 still todo P2 |
| PA-I09 | fixed (bea77bb091, T3023), unchanged | `session.zig:2470-2538`; `foreground.zig:128-133`; `proc.zig:1369-1398` (`:1375-1376` re-read) | Files unchanged. Its remainder is PA-I34 | computed: one table query per 10 s | closed |
| PA-I10 | fixed (ea2d5023b6, T3024), unchanged | `IpcServer.zig:434-463`; `termio/bringup_signal.zig:27-54`; `termio/Remote.zig:870-873`; `IpcHandlers.zig:1136-1148` | Files unchanged. `src/apprt/win32/Surface.zig` has a 16-line diff in the range (renderer and visibility work, areas R and W); it was not read here, so "the readiness fields are untouched" is not re-verified this round. Confidence medium for that one clause | quoted (T3024): 1 GUI check when already bound, 2 when it binds during the wait | closed |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:109-133`; `IpcServer.zig:311-324` | Files unchanged | n/a | closed |
| PA-I12 | fixed (incomplete) (1be609e642, T3026), unchanged | fixed: `pipe_stream.zig:249-282`. Left per call on purpose: `os/ipc_client.zig:189-195`, `ipc_pipe_io.zig:80-86`, `pipe_stream.zig:483-484` | Files unchanged | computed: about 12 syscalls per IPC request | closed; residue scoped out in the task |
| PA-I13 | fixed (3e883d1651, T3027), unchanged | `LocalAgent.zig:94`, `:1432-1457`, `:616-632`, `:707` | File unchanged | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed (incomplete) (a8108bd61b, T3028), unchanged | not bounded: `sendRepaint` `server.zig:959-962` -> `sendDataFramed` `:970-982`, the control lane `:943-945` (all re-read). Also not checked against room: the "bytes lost" marker in `catchUpLocked` (`:2766-2773`, re-read), under 96 bytes, once per gap | Unchanged before `:2747` | inferred: at most one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading | T3028 closed; rest is T4200 (todo P3) |
| PA-I15 | fixed (0b1e8146f7, T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | File unchanged | quoted (T3029, inferred there): 50-65 MB per exited session, removed | closed |
| PA-I16 | fixed (32957e5357, T3030), unchanged | `pty_child.zig:1033` | File unchanged | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031, 0f71734a42); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47`; `grid_snapshot.zig:130`; `session.zig:1030-1039` | Files unchanged. Not re-opened | quoted (T3031): about 0.4 MB per session at first byte | closed |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` | File unchanged | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `agent/mux.zig:123-146` (`:123-130` re-read), `:150-188` | Files unchanged. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), **smaller** | attach ahead of a snapshot, one frame of the whole gap under the lock: `server.zig:1860-1867` (re-read), unchanged. No snapshot: `:1853-1859` (re-read) now frames one 64 KiB piece under the ATTACH's hold and the writer delivers the rest. Relaunch: `:2633-2657` (PA-I32) | The snapshot branch is what is left | computed: up to min(gap, room) in one frame under the lock, snapshot branch only | T3165 still todo P2 |
| PA-I21 | **fixed (f32252a8e9, T3148)** | `server.zig:2762-2797` (`catchUpLocked`), `:2807-2816` (`catchUpBacklog`), callers `:1858`, `:2657`, `:2721` (all re-read) | The loop is gone: one call frames at most `catch_up_chunk` (64 KiB, `:233`) and calls `noteBacklog` when more is owed (`:2796`). Two small things it left are PA-I36 and PA-I37 | computed: one allocation and one block copy of at most 64 KiB per call, where a pass did up to 64 | T3148 done |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (re-read: release builds take `std.heap.smp_allocator`) | Unchanged | quoted (audit-6.md): agent base 17.4 MB | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2648` (`feedEmulator` of the whole replay, under the lock released at `:2658`; re-read) | Unchanged (before `:2747`) | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open | `proc.zig:1333`, `:1375-1376` (re-read), `:1403-1428`; `server.zig:233` (re-read); the catch-up piece allocation was `:2775` and is `:2787` (re-read); `:1863`, `:2637`; `foreground.zig:130` | Same allocation class. T3148 kept the per-piece allocation on purpose (its task says so) | inferred | T3315 todo P3; its title cites `server.zig:231/2712`, now `:233/:2787` |
| PA-I25 | still open | `agent/agent_log.zig:83-142` (`:83-90` re-read); `src/agent_main.zig:19-25`; `server.zig:1889`; `pty_holder_child.zig:547`, `:960` | Unchanged | inferred: about ten syscalls per line | T3870 todo P3 |
| PA-I26 | still open, lines moved | `server.zig:3165-3209` (`handleViewerFetch`, start re-read), `:3229-3232` (`deliverWeb`, re-read), `:1142-1226`; `web_tunnel.zig:163-198`, `:435-484` | Code unchanged, +16 | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3; its cite `server.zig:3116-3160` is `:3165-3209` |
| PA-I27 | still open | `web_tunnel.zig:152`, `:492-495` (re-read: a fresh `http.Client` per job) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1143` (`wire` list for the writer's life; re-read), `:1181`, `:1207` | Unchanged. T3148 makes a catch-up batch small (one piece per behind session), but a blocked writer still wakes to a queue of up to 4 MiB of live output, and an ATTACH snapshot is still one large frame, so the upper bound stands. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058` (`beat_slice_ms = 1000`; re-read), `:1060-1074`; `session.zig:1933-1935` | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | fixed (140e512323, T3075), unchanged | `apprt/win32/agent_session_count.zig:117` | File unchanged | computed: 16 MB of commit per live worker became 64 KB | closed |
| PA-I31 | still open | `agent/holder_image.zig:142-161` (`:142-146` re-read), `:175-226`; called from `pty_holder_child.zig:948-955` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update | T4189 todo P3; T4121 (disk half) todo |
| PA-I32 | still open, **smaller** | `agent/server.zig:2633-2641` (ring-sized scratch payload), `:2648` (fed to the emulator), `:2649` (freed), `:2656-2657` (`catchUpLocked` slices the start of the same span again), unlock `:2658` (all re-read) | The scratch allocation, copy and emulator feed under the lock are unchanged. The second half shrank: the relaunch's hold now frames one piece, not up to 32. The comment at `:2636` is still stale, and `:2650-2655` ("Done under the store lock, before the child's reader exists") now describes only the first piece | computed: one extra ring-sized (2 MiB) allocation and copy per relaunch of a full ring, plus one chunk allocation under the store lock (was up to 32) | noted on T3165 (todo P2) |
| PA-I33 | fixed (140e512323, T3075), unchanged | `apprt/win32/LocalAgent.zig:626`, `:289` | File unchanged | computed: a 16 MB stack commit per app start became 64 KB | closed |
| PA-I34 | still open | `agent/session.zig:1966-1969` (re-read), `:1975-1983`, `:2503` (re-read) -> `foreground.zig:130` -> `proc.zig:1369` | Unchanged | quoted and computed (audit-8): on the order of 1M cycles/s averaged, upper bound | T4201 todo P3 |
| PA-I35 | still open, lines moved | `apprt/win32/App.zig:3468-3473` (re-read), `session_layout.zig:672-680`, `layout_writer.zig:94` (re-read: `.{ .stack_size = 256 * 1024 }`) | `layout_writer.zig` and `session_layout.zig` unchanged; the `App.zig` branch is the same code 38 lines lower | computed (audit-10): per sync with persistence off, one allocation, one wake and one failed delete; 192 KB of extra commit in every configuration | **T4232** todo P3 (filed as PA-W34 = PA-I35); its `App.zig` cite moved |

## Fixed this round

### PA-I21: the writer's 4 MiB refill under the store lock

- **Was** (`server.zig:2766-2783` at 2c97a82107): `while (s.sent_offset < end)`
  around the room check, the allocation, the ring slice and the enqueue, so
  one call under the store lock framed pieces until the 4 MiB DATA queue was
  full.
- **Now** (`:2778-2796`): the same body once, then
  `if (s.sent_offset < end) self.noteBacklog();`
- **How the rest gets out:** `noteBacklog` (`:934-940`) sets `backlogged` and
  signals the writer. The writer writes what is queued, then calls
  `catchUpBacklog` (`:1231`), which takes the store lock, frames one more
  piece per behind session, and returns. Each further piece is a new lock
  hold.
- **Order still holds, as read:** `ingestOutput` (`session.zig:1818-1825`)
  sends a live chunk only when `s.sent_offset == at`; otherwise it makes the
  zero-length bridge call, which is `noteBacklog` again. So live output cannot
  pass the backlog in the gaps between holds.
- **All three callers bind first, as the new comment claims:** FLOW resume
  (`:2713-2721`, guarded by `bridge_ctx`), ATTACH (`:1857-1858`), RELAUNCH
  (`bindLocked` at `:2568`, catch-up at `:2657`). `catchUpBacklog` serves
  exactly bound, streaming sessions owned by this connection (`:2812-2813`).
- **Cost (computed):** a hold was up to 64 allocations and 64 block copies of
  64 KiB; it is one of each per behind session. T3148's own figure for the old
  hold, quoted from its front matter: "roughly 10 ms or more per pass", itself
  computed in audit-3, never measured.
- **Complete for what the id said.** What it left is small and is below as
  PA-I36 (the hold scales with the number of behind sessions) and PA-I37 (a
  catch-up is one write per piece now).
- **Tests, quoted from T3148, not run here:** a new unit test asserts one
  piece per hold and in-order delivery; floor lanes and 9 of 9 due acceptance
  scripts passed.

## Review of the commits that touched the area

### f32252a8e9 (T3148)

Covered above. Two more notes:

- **No spin was found.** Every path that sets `backlogged` either queued a
  frame (so the writer has a write to do, which blocks when the viewer is not
  reading) or found the queue without room (so the queue is not empty). The
  two silent returns (allocation failure `:2787`, empty slice `:2789-2792`)
  do not re-mark the backlog.
- **Stale comments:** `:2650-2655` and `:2636` (see PA-I32). Cosmetic.

### 36e677db95 (T3122): the Activity Monitor's network workers reuse threads

- **What it does:** the per-card metrics probe, the source dial and the relay
  machine-list fetch run on one process-wide `reusable_thread.Pool`
  (`activity_pool.zig:23`, `max_idle = 8`) instead of a fresh detached thread
  each. The reason, quoted from the file: every thread created while a GL
  context is alive strands about 64 KB in the NVIDIA driver (T2644).
- **Did it do what it says?** Yes, as read. `spawnDetached`
  (`activity_pool.zig:31-35`) takes a parked worker or creates one
  (`os/reusable_thread.zig:95-124`), then drops the handle. A parked worker
  waits on a `ResetEvent` (`reusable_thread.zig:179-181`): no poll, no timed
  wake. New threads get `thread_stack.config` through the pool's default
  `spawn_config` (`reusable_thread.zig:61`), so the 64 KB commit T3075 set
  for these three sites is kept.
- **New cost (computed, and by design):** the pool is never shut down
  (`activity_pool.zig:23` is a file-level `var`; `shutdown` is "for tests").
  After the panel has had N requests in flight at once, min(N, 8) threads stay
  parked for the life of the app: at most 8 x 64 KB of stack commit plus each
  thread's kernel objects. Before, those threads exited and left the driver's
  64 KB each behind instead, without limit. Not a finding: the bound replaces
  an unbounded leak.
- **Per request:** one `page_allocator` closure (`reusable_thread.zig:91`,
  a whole page mapped and unmapped per job) and one mutex take. Requests are
  network dials, seconds apart at the fastest. Not a finding.

### 11447bc536 (T3129): the relay account path is freed

Five `defer alloc.free(path)` lines. No hot path, no behaviour change. It
removes one small allocation held for the life of the process.

## New findings

### PA-I36: the writer's catch-up still frames a piece for every behind session inside one store-lock hold

- **Priority:** P3. **Confidence:** high on the mechanism, low on it being
  felt. **From:** f32252a8e9 (T3148); it is what PA-I21's fix left.
- **Where:** `src/remote/agent/server.zig:2807-2816`, `:2787-2793`.
- **Code relied on:**
  - `catchUpBacklog`: `self.store.mutex.lock();` /
    `defer self.store.mutex.unlock();` /
    `for (self.bound_channels.items) |ch| {` ... `self.catchUpLocked(s);`
  - `catchUpLocked`: `const buf = self.allocDataPayload(want) catch return;` /
    `const n = s.ring.slice(from, from + want, dataPayloadBody(buf)) orelse 0;`
- **What happens:** T3148's comment says a call "frames at most
  `catch_up_chunk` bytes", which is true per session. The writer's pass walks
  every session bound to the connection and frames one piece for each one that
  is behind, without releasing the store lock between them. A window whose N
  panes are all flooding a slow viewer is exactly the case with N sessions
  behind at once.
- **Cost (computed from the code, not measured):** per hold, N allocations of
  64 KiB plus header (each above the 32 KiB class PA-I24 describes, so a page
  map each), N two-span ring copies, and about 3N `write_mutex` takes
  (`dataQueueHasRoom`, `enqueueOwned`, `noteBacklog`). With 16 panes behind
  that is 1 MiB copied under the lock every other session's output append
  waits on; a quarter of the old worst case. With one pane behind it is the
  64 KiB the task promised. The 4 MiB queue bound still caps it.
- **Fix:** serve one session per hold: remember the index of the last
  channel served, take the lock, frame one piece for the next behind session,
  release. Or allocate the frame buffer before taking the lock, so only the
  copy is under it.
- **Risk:** low. `bound_channels` and the session table are guarded by the
  store lock, so the walk position must be an index re-checked under the lock,
  not a held pointer. Order within a session is already protected by
  `sent_offset`.
- **Duplicate elsewhere:** none known. The allocation half overlaps PA-I24
  (T3315).

### PA-I37: a catch-up is now one pipe write, one frame and one store-lock take per 64 KiB, and it no longer coalesces

- **Priority:** P3. **Confidence:** high on the mechanism, low on it
  mattering. **From:** f32252a8e9 (T3148).
- **Where:** `src/remote/agent/server.zig:2796` (the re-mark), `:1155-1166`
  and `:1231` (the writer's loop), `:1245-1253` (`flushWire`), `:246` and
  `:276-309` (`coalesceRun`, `max_coalesced_payload = 256 * 1024`).
- **Code relied on:**
  - `:2796`: `if (s.sent_offset < end) self.noteBacklog();`
  - `:1231`: `if (backlogged) self.catchUpBacklog();`
  - `:1251`: `stream.writeAll(bytes) catch {};`
  - `coalesceRun`: `if (run.len < 2) return single;`
- **What happens:** before T3148 one pass queued up to 64 contiguous pieces;
  the writer's next batch merged them four at a time into 256 KiB frames and
  wrote the whole batch with one `writeAll` (the T1464 path). Now each writer
  round finds one piece per behind session in the queue, so a single-session
  catch-up never has a run to merge: every 64 KiB piece is its own frame, its
  own `writeAll`, and its own `catchUpBacklog` call (a store-lock take and a
  walk of every bound channel).
- **Cost (computed from the code, not measured):** for 4 MiB of backlog on
  one session, 64 writes and 64 frames where there were 1 write and 16 frames,
  plus 64 store-lock takes on the writer thread, each contending with the
  pane reader threads that are filling the ring. For a reattach replay with no
  snapshot or a relaunch of a full 2 MiB ring: 32 rounds. When the viewer is
  the slow side (the case T3148 is for) the writer is blocked in the pipe
  write anyway and this costs nothing a user could see; it matters only as
  extra syscalls and far-end wakes on a fast viewer, and on an ssh or relay
  transport as more, smaller writes.
- **Not a regression in latency for live output:** a session that is not
  behind takes the same path as before.
- **Fix, if one is wanted:** let a hold frame up to `max_coalesced_payload`
  (256 KiB) for a session when it is the only one behind, as one frame sliced
  straight from the ring; that is the size the writer would have merged to,
  with a quarter of the rounds. Needs the viewer's inbound ring to take a
  256 KiB frame, which it already does for coalesced live output.
- **Risk:** low to medium: the hold grows from 64 KiB to 256 KiB of copy,
  which trades against PA-I36. Worth doing only with a measurement of catch-up
  throughput, which this audit does not have.
- **Duplicate elsewhere:** none known.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1521-1528`,
  re-read) still calls `self.liveCount()` with no lock held. `todo`, no
  commits.
- **T4219** (todo, P2) still owns the agent-backed harnesses that were red in
  the main checkout at T3075's close. T3148's task records 9 of 9 due
  acceptance scripts green, including `agent-relay-session-e2e`; whether
  `ipc-startup-latency` is among them is not stated there.
- No correctness defect was looked for beyond the three commits read.

## Checked and found clean

- **No production `std.Thread.spawn` was added in the area.** The three
  Activity Monitor sites went to the pool; the only `std.Thread.spawn` text
  left in `activity_*.zig` is in `activity_pool.zig`'s comments (grep, then
  read).
- **The pool's parked threads do not poll** (`reusable_thread.zig:179-181`).
- **`writerLoop` cannot wait with work pending:** its wait condition
  (`:1157`) includes `!self.backlogged`, and `backlogged` is read and cleared
  under `write_mutex` (`:1165-1166`), the same lock `noteBacklog` sets it
  under.
- **T3148 adds no allocation, copy or lock to the live output path**
  (`bridgeData` `:1035-1042` and `ingestOutput` are unchanged).

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher and installer; the
renderer, font, viewer, caption and resize changes in this range (areas R, M,
V, W), including `Surface.zig`'s diff; `src/apprt/gtk/` and the macOS code
paths of the shared agent; the new unit tests' bodies beyond T3148's; and
anything that needs a measurement to decide (catch-up throughput for PA-I37,
the hold time for PA-I36, the real cost of PA-I31, PA-I32, PA-I34 and PA-I35,
the power cost of PA-I29, the typical size of PA-I28).

## Summary

Counts over the 35 existing ids plus this round's two new ones (counted as
`../audit-10.md` counts them: "fixed" includes the incomplete ones, and PA-I17
is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 22 | 7 (I05, I06, I08, I12, I14, I19, I20) | 12 | 3 smaller (I05, I20, I32) | 0 new (I17 in part, carried, closed by decision) | 2 (I36, I37) |

- **fixed since audit-10:** 1 (PA-I21; f32252a8e9, T3148). It moves from
  "fixed (incomplete)" to complete, so the all-rounds total stays 22.
- **fixed (all rounds):** 22, of which 15 complete (PA-I01, I02, I03, I04,
  I07, I09, I10, I11, I13, I15, I16, I18, I21, I30, I33) and 7 incomplete
  (PA-I05, I06, I08, I12, I14, I19, I20)
- **still open:** 12 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I31, I32,
  I34, I35)
- **changed:** 3, all smaller, all from T3148: PA-I05 (one of its three
  residues is gone), PA-I20 (the no-snapshot replay is one piece per hold),
  PA-I32 (one chunk allocation under the relaunch's hold, was up to 32)
- **wrong:** 0 new. PA-I17 stays as audit-8 left it (wrong in part, closed
  by decision, T3031)
- **new:** 2 (PA-I36, PA-I37; both P3, both left by T3148)

Regressions from a fix commit this round: none that a user would feel. T3148
left PA-I36 and PA-I37, both small next to the hold it removed.

Line references in open tasks that moved:

- T3871 (PA-I26): `server.zig:3116-3160` is `:3165-3209`; `deliverWeb` is
  `:3229-3232`.
- T3315 (PA-I24): `server.zig:231/2712` is `:233` (`catch_up_chunk`) and
  `:2787` (the piece allocation, now one per call).
- T3165 (PA-I05 part 2, PA-I20, PA-I23, PA-I32): its relaunch cites
  (`:2633-2658`) hold; its note that `catchUpLocked` re-slices the span with
  up to 32 allocations under the lock is now one allocation per hold;
  `catchUpLocked` is `:2762-2797`.
- T4232 (PA-I35): `App.zig:3430-3435` is `:3468-3473`.
- T4200 (PA-I14): cites hold (all before `:2747`).

Tracker corrections this implies: file PA-I36 and PA-I37 as P3 tasks (or as
one task, since a fix for either touches the same twenty lines and they trade
against each other). Optional, carried: the stale comments at
`agent/server.zig:2636` and `:2650-2655`.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22 (T3244),
the PA-I05 / I06 / I20 / I23 / I32 remainders (T3165, T3166), the PA-I08
remainder (T3167) and the PA-I19 remainder (T3158).

The next free id is PA-I38.
