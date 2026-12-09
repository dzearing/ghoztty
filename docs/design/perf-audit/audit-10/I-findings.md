# Audit-10, area I: IPC and the agent (T4218)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-09
- **Audit: audit-10, a re-audit of `../audit-9/I-findings.md`** (PA-I01..PA-I34)
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/I-findings.md`, `../audit-9.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-9; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline f049aa58e2..2c97a82107` (44 commits; 14 of them touch
   `src/`) and `git diff --stat f049aa58e2 2c97a82107 -- src/` (64 files).
2. The area diff was read in full: every hunk under `src/remote/`, `src/os/`,
   and the app's agent-link files (`LocalAgent.zig`, `agent_session_count.zig`,
   `SessionRoster.zig`, `MachineConnectionPool.zig`, `RemoteReconnect.zig`,
   `activity_probe_conn.zig`, `chooser_load_conn.zig`). All of it is one
   commit, 140e512323 (T3075).
3. d3983b65d5 (T3106, session layout save off the window thread) was read in
   full as well (`layout_writer.zig` whole, the `App.zig`, `session_layout.zig`
   and `Window.zig` hunks). It is not an IPC or agent file, but the save it
   moves is what every `+set-banner` triggers, and no other area's list owns
   it (T3106 came from main intake, not from a PA id).
4. For each PA id: its task file (status, commits). For every id that is not
   closed, the cited lines were re-read at HEAD; the list of lines actually
   re-read this round is in the verdict table ("re-read").
5. Every `std.Thread.spawn(.{}` left under `src/remote`, `src/os`,
   `src/apprt/win32` and `src/termio` at HEAD was listed and classified by its
   enclosing scope and by the waiver comment T3075 added.
6. New findings only from area code changed since f049aa58e2, plus what a fix
   commit left behind.

## What moved since audit-9

**Two ids closed: PA-I30 and PA-I33, both by 140e512323 (T3075).** T3075 is
`done` with that commit in its frontmatter.

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `apprt/win32/LocalAgent.zig` | `:289` and `:626` spawn with `thread_stack.config`; one import line added at `:38` | 140e512323 |
| `apprt/win32/agent_session_count.zig` | `:117` spawns with `thread_stack.config`; one import line at `:25` | 140e512323 |
| `apprt/win32/SessionRoster.zig`, `MachineConnectionPool.zig`, `RemoteReconnect.zig` (two sites), `activity_probe_conn.zig`, `chooser_load_conn.zig` | same one-line change each | 140e512323 |
| `os/open.zig`, `os/reusable_thread.zig` (non-pooled branch) | same | 140e512323 |
| `remote/agent/server.zig`, `keepalive.zig`, `link_control.zig`, `remote/connection.zig`, `client_mux.zig`, `pipe_stream.zig`, `ssh_transport.zig`, `os/flatpak.zig` | a `// thread-stack-audit: ...` waiver comment above a test-double spawn; no code change | 140e512323 |
| `remote/agent/conpty_smoke.zig`, `pty_host_smoke.zig`, `remote/remote_backend_e2e.zig`, `test_client.zig`, `wp4_e2e.zig` | a `// thread-stack-audit-file: ...` waiver comment; no code change | 140e512323 |

Next to the area, read for step 3: `apprt/win32/layout_writer.zig` (new),
`session_layout.zig`, `App.zig` (`layoutWriter`, `flushSessionLayout`,
`terminate`), `Window.zig` (`WM_ENDSESSION`), all d3983b65d5 (T3106).

No diff in the range: `src/cli`, `src/apprt/ipc*`, `src/os/ipc_client.zig`,
`src/agent_main.zig`, `IpcServer.zig`, `IpcHandlers.zig`, `IpcRegistry.zig`,
`ipc_pipe_io.zig`, `ipc_remote_window.zig`, `ipc_session_await.zig`,
`ipc_list.zig`, `src/terminal/PageList.zig`, and every file under
`src/remote/` not named above. `src/termio/stream_handler.zig` changed
(c7ff8eab01, T3069, the OSC 7 path): area C, not read here.

Line shifts in cited files:

- `LocalAgent.zig`: +1 from `:38` on (audit-9's `:93` is `:94`, `:288` is
  `:289`, `:625` is `:626`, `:706` is `:707`, `:1431-1456` is `:1432-1457`,
  `:615-631` is `:616-632`).
- `agent_session_count.zig`: +1 from `:25` on (`:116` is `:117`).
- `agent/server.zig`, `connection.zig`, `client_mux.zig`, `pipe_stream.zig`:
  the added comment lines sit after every cited line (`server.zig:5322`,
  `connection.zig:6890` and `:8881`, `client_mux.zig:663`,
  `pipe_stream.zig:1093`), so no cite moves.

Still `todo` with no commits: T3148, T3158, T3165, T3166, T3167, T3244,
T3315, T3870, T3871, T3872, T3873, T4133, T4189, T4201, T4200, T3876, T4121.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range (or only the comment lines listed above), so audit-9's
mechanism and line numbers hold. "Re-read" marks lines read at HEAD this
round; cites without it rest on the file having no diff.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1882`; `agent/main.zig:1888`, `:2302`, `:2362`; `agent/web_tunnel.zig:152`; `IpcServer.zig:272`, `:481` | Files unchanged. The app-side `.{}` sites that were PA-I30 and PA-I33 are now fixed too | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`; `connection.zig:4596` | Comment-only diffs, after the cited lines | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:181-189` (re-read); `server.zig:889-911`, `:970-982` | Unchanged | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:484-599` | File unchanged | n/a | closed |
| PA-I05 | fixed (incomplete), unchanged | `session.zig:1790-1832`; under the store lock: `server.zig:1655` + `:1791`, `:2791-2800`, `session.zig:3319` (re-read) | Same residue | computed: one 16 KiB batch parse at most per waiter | T3165, T3166, T3148 still todo P2 |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1894` (`history_every_ms`, re-read), `:3319` (`historyAlloc` under the lock; re-read) | History still serialised under the store lock and written whole | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-428`; `pty_holder_child.zig:883-889` | Files unchanged | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112` (re-read), `:124-158`, `:206-220`; `IpcServer.zig:479-501`; `tcp_dial.zig:180` (`tcpConnectToHost`, no timeout; re-read) | Token renewal still HTTP on the GUI thread near expiry; TCP connect still has no timeout | inferred: one renewal round trip of GUI freeze near expiry; about 21 s of one worker and one of 16 listeners | T3167 still todo P2 |
| PA-I09 | fixed (bea77bb091, T3023), unchanged | `session.zig:2470-2538` (`:2500-2505` re-read); `foreground.zig:128-133`; `proc.zig:1369-1398` (`:1369-1378` re-read) | Files unchanged. Its remainder is PA-I34 | computed: one table query per 10 s | closed |
| PA-I10 | fixed (ea2d5023b6, T3024), unchanged | `IpcServer.zig:434-463`; `termio/bringup_signal.zig:27-54`; `termio/Remote.zig:870-873`; `IpcHandlers.zig:1136-1148` | Files unchanged. `src/apprt/win32/Surface.zig` changed in this range (T3091, T3092: `wakeRenderer` at `:1975-1980`, `windowMinimized` at `:3106-3114`, both read); neither touches the readiness fields the check reads | quoted (T3024): 1 GUI check when already bound, 2 when it binds during the wait | closed |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:109-133`; `IpcServer.zig:311-324` | Files unchanged | n/a | closed |
| PA-I12 | fixed (incomplete) (1be609e642, T3026), unchanged | fixed: `pipe_stream.zig:249-282`. Left per call on purpose: `os/ipc_client.zig:189-195` (re-read), `ipc_pipe_io.zig:80-86`, `pipe_stream.zig:483-484` | Unchanged | computed: about 12 syscalls per IPC request, a handful per CLI process | closed; the residue was scoped out in the task and is not worth a task |
| PA-I13 | fixed (3e883d1651, T3027), unchanged apart from the +1 shift | `LocalAgent.zig:94` (`poll_interval_ms = 10`, re-read), `:1432-1457` (`:1432-1434` re-read), `:616-632`, `:707` (re-read) | Only T3075's two spawn lines and the import changed. Its remainder PA-I33 is fixed this round | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed (incomplete) (a8108bd61b, T3028), unchanged | bounded: `server.zig:1822-1826`, `:1853-1859`, `:2656-2657`; `connection.zig:2104-2116`. Not bounded: `sendRepaint` `server.zig:959-962` (re-read) -> `sendDataFramed` `:970-982`, the control lane `:943-945` (re-read) | Unchanged | inferred: at most one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading | T3028 closed; rest is T4200 (todo P3) |
| PA-I15 | fixed (0b1e8146f7, T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | File unchanged | quoted (T3029, inferred there): 50-65 MB per exited session, removed | closed |
| PA-I16 | fixed (32957e5357, T3030), unchanged | `pty_child.zig:1033` | File unchanged | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031, 0f71734a42 records the decision); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47`; `grid_snapshot.zig:130`; `session.zig:1030-1039` | Files unchanged. Not re-opened | quoted (T3031): about 0.4 MB per session at first byte | closed |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` | File unchanged | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `agent/mux.zig:123-146` (`pumpInput`, re-read: a `protocol.Reader` plus a `wire` list per pump, each frame re-encoded with `writeFrame`), `:150-188` | Agent mux still re-encodes inbound frames. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), unchanged | attach ahead of a snapshot: `server.zig:1860-1867` (re-read); no snapshot: `:1853-1859`; relaunch: `:2633-2657` (PA-I32) | As audit-9 left it | computed: up to min(gap, room) in one frame under the lock | T3165 still todo P2 |
| PA-I21 | fixed (incomplete), unchanged | `server.zig:2750-2784` (`catchUpLocked`, `:2750-2756` re-read), `:2791-2800`, `:934-940`; callers `:1858`, `:2657` | One pass still moves up to 4 MiB under the store lock | computed: 64 allocations and block copies per pass | T3148 todo P2 |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (re-read: release builds take `std.heap.smp_allocator`) | Unchanged | quoted (audit-6.md): agent base 17.4 MB | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2648` (`feedEmulator` of the whole replay, under the lock released at `:2658`; re-read) | Unchanged | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open | `proc.zig:1333`, `:1375-1376` (re-read), `:1403-1428`; `server.zig:233`, `:2775`, `:1863`, `:2637`; `foreground.zig:130` | Unchanged | inferred | T3315 todo P3 |
| PA-I25 | still open | `agent/agent_log.zig:83-142` (`:83-100` re-read); `src/agent_main.zig:19-25`; `server.zig:1889`; `pty_holder_child.zig:547`, `:960` | Unchanged | inferred: about ten syscalls per line | T3870 todo P3 |
| PA-I26 | still open | `server.zig:3149-3193` (`:3149-3152` re-read), `:3213-3216`, `:1142-1226`; `web_tunnel.zig:163-198`, `:435-484` | Unchanged | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `web_tunnel.zig:152`, `:492-495` (re-read: a fresh `http.Client` per job) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1143` (`wire` list for the writer's life; re-read), `:1181`, `:1207` | Unchanged. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058` (`beat_slice_ms = 1000`; re-read), `:1060-1074`; `session.zig:1933-1935` | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | **fixed (140e512323, T3075)** | `apprt/win32/agent_session_count.zig:117` (re-read) | `std.Thread.spawn(thread_stack.config, worker, .{ self, conn })`. Complete | computed: 16 MB of commit per live worker becomes 64 KB (`os/thread_stack.zig:30`) | T3075 done |
| PA-I31 | still open | `agent/holder_image.zig:142-161` (`:142-150` re-read), `:175-226`; called from `pty_holder_child.zig:948-955` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update | T4189 todo P3; T4121 (disk half) todo |
| PA-I32 | still open | `agent/server.zig:2633-2641` (ring-sized scratch payload), `:2648` (fed to the emulator), `:2649` (freed), `:2656-2657` (`catchUpLocked` slices the same span again), unlock `:2658` (all re-read) | Unchanged. The comment at `:2636` is still stale | computed: one extra 2 MiB allocation and copy per relaunch of a full ring, plus up to 32 chunk allocations under the store lock | noted on T3165 (todo P2) |
| PA-I33 | **fixed (140e512323, T3075)** | `apprt/win32/LocalAgent.zig:626` (re-read); sibling `:289` (re-read) | Both spawn with `thread_stack.config`. Complete | computed: a 16 MB stack commit per app start becomes 64 KB | T3075 done |
| PA-I34 | still open | `agent/session.zig:1966-1969` (re-read), `:1975-1983`, `:2503` (re-read) -> `foreground.zig:130` -> `proc.zig:1369` (re-read) | Unchanged: the foreground refresh still takes its own table query on a tick whose sweep just took one | quoted and computed (audit-8): on the order of 1M cycles/s averaged, upper bound | T4201 todo P3 |

## Fixed this round

### PA-I30: the Settings session-count worker's 16 MB stack

- **Was:** `agent_session_count.zig:116`, `std.Thread.spawn(.{}, worker, ...)`.
- **Now** (`:117`):
  `const t = std.Thread.spawn(thread_stack.config, worker, .{ self, conn }) catch |err| {`
- `thread_stack.config` is `.{ .stack_size = windows_commit_hint }` on Windows,
  with `windows_commit_hint: usize = 64 * 1024` (`os/thread_stack.zig:30-36`).
  The reserve stays the PE header's 16 MB, so the worker's stack depth is the
  same.
- Complete. The worker is still one fresh thread per question; that was never
  the finding.

### PA-I33: the agent `--version` probe worker's 16 MB stack

- **Was:** `LocalAgent.zig:625`, `std.Thread.spawn(.{}, probeWorker, .{self})`,
  and the sibling retire worker at `:288`.
- **Now** (`:626`):
  `self.version_probe_thread = std.Thread.spawn(thread_stack.config, probeWorker, .{self}) catch |err| {`
  and (`:289`)
  `const t = std.Thread.spawn(thread_stack.config, shutdownRetired, .{d.conn}) catch |err| {`
- Complete.

## Review of the commits that touched the area

### 140e512323 (T3075): background threads stop committing 16 MB each

- **Did it fix its items?** Yes, PA-I30 and PA-I33 in full. It also moved the
  other app-link workers audit-2 had put on T3075's list:
  `MachineConnectionPool.zig:578`, `SessionRoster.zig:495`,
  `RemoteReconnect.zig:512` and `:910`, `activity_probe_conn.zig:416`,
  `chooser_load_conn.zig:323` (all read in the diff).
- **What is left in the area with a default stack.** A scan of every
  `std.Thread.spawn(.{}` under `src/remote`, `src/os`, `src/apprt/win32` and
  `src/termio` at HEAD found only three kinds of site:
  - inside a `test "..."` block (most of them);
  - a test double or test helper outside a test block, each with the new
    waiver comment on the line above: `keepalive.zig:359`, `:431`,
    `link_control.zig:669`, `server.zig:5323`, `client_mux.zig:664`,
    `connection.zig:6891`, `:8882`, `pipe_stream.zig:1094`,
    `ssh_transport.zig:1089`; and `os/flatpak.zig:123` (Linux only);
  - files with a file-level waiver: `conpty_smoke.zig`,
    `remote_backend_e2e.zig`, `test_client.zig`, `wp4_e2e.zig` (harness or
    probe executables), and `pty_host_smoke.zig`.
  No production site was found. The scan classified sites by the nearest
  enclosing declaration, not by a parser, so treat "inside a test block" as
  checked by pattern, not line by line.
- **One waiver to know about:** `pty_host_smoke.zig` is compiled into the
  shipped agent (`agent/main.zig:125`, dispatched at `:442` for
  `--pty-host-smoke`). Its two default-stack spawns (`:275`, `:562`) cost
  16 MB each only while that diagnostic runs. The waiver says so. Not a
  finding.
- **New cost:** none found. The change is a spawn argument; no hot path
  changed. Stack depth is unchanged because the reserve is.
- **Not verified here:** the new source audit
  (`test\win32\thread-stack-audit.ps1`) was not read or run. T3075's own
  record says it passes with 0 findings.
- **Acceptance gap recorded by the task, not by this audit:** T3075 closed
  with three agent-backed harnesses red in the main checkout and green from a
  fresh worktree on the same build (`ipc-startup-latency`, `relaunch-attach`,
  `chooser-sessions`); the reds are owned by T4219 (todo, P2). T4219's log
  says the same harnesses passed in the main checkout earlier that day and
  points at accumulated box state. Nothing in the diff explains a behaviour
  change, but the area's startup-latency harness is not a clean signal until
  T4219 is resolved.

### d3983b65d5 (T3106): the session layout save leaves the window thread

Adjacent to the area (see Method 3). No PA-I id.

- **What it does:** `session_layout.writeIfChanged` still serialises and
  hashes on the window thread, then hands the body to one writer thread
  (`layout_writer.zig`), which does the atomic write. One pending slot, newest
  body wins. `App.flushSessionLayout` waits for the writer at quit and at
  `WM_ENDSESSION`.
- **Cost, quoted from the commit:** 8 panes per banner change, 6.34 ms of
  window thread before and 0.70 ms after; the write part 5.8 ms to 0.41 ms.
- **Did it do what it says?** Yes, as read:
  - no extra copy: the serialised body's ownership moves to the job
    (`session_layout.zig`, `w.submit(.{ .path = path, .body = body })`);
  - a burst behind a slow write costs one more write
    (`layout_writer.zig:102-106`);
  - a failed write clears the remembered hash on the next capture
    (`takeFailure`), which matches the old rule;
  - the quit and session-end waits are the same disk wait the window thread
    paid before, so nothing got slower there.
- **Left behind:** PA-I35 below (small).
- **Unchanged by it, and not new:** `writeIfChanged` still resolves the path
  (`layoutPath`: an environment read plus a join) before it compares hashes,
  so an unchanged capture still pays that. It did before the commit too.

### Commits outside the area that were looked at

- T3091 (4d06925fe2) and T3092 (d3c88e5ae2) add `windowMinimized` and
  `wakeRenderer` to `src/apprt/win32/Surface.zig`. Read only to confirm PA-I10's
  readiness fields are untouched. They are.
- T3069 (c7ff8eab01) changes `src/termio/stream_handler.zig` (OSC 7). Area C.

## New findings

### PA-I35: the layout writer runs a delete on its thread for every sync when persistence is off, and commits 256 KB where the house config commits 64 KB

- **Priority:** P3. **Confidence:** high on the mechanism, low on it
  mattering. **From:** d3983b65d5 (T3106).
- **Scope note:** session-layout code, not IPC proper; reported here because
  no other area's list owns T3106. Move it if the owning turn prefers W or M.
- **Where:** `src/apprt/win32/App.zig:3430-3435`,
  `src/apprt/win32/session_layout.zig:672-680` (`clear`),
  `src/apprt/win32/layout_writer.zig:90-108`.
- **Code relied on:**
  - `App.zig`, in `syncSessionLayout`:
    `if (!self.config.@"session-persistence") {` /
    `session_layout.clear(gpa, self.layoutWriter());` /
    `self.layout_body_id = null;`
  - `session_layout.clear`:
    `const path = layoutPath(alloc) orelse return;` /
    `if (writer) |w| {` / `w.submit(.{ .path = path, .body = null });` /
    `return;`
  - `layout_writer.zig:94`:
    `self.thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, run, .{self}) catch null;`
  - `os/thread_stack.zig:28-30`: "Initial commit asked of Windows" /
    `pub const windows_commit_hint: usize = 64 * 1024;`
- **What happens:**
  1. With `session-persistence = false` (not the default;
     `config/Config.zig:1222` defaults it to `true`), every
     `syncSessionLayout` (each banner, tab, split, rename or frame change)
     builds the path, queues a delete, wakes the writer thread, and that
     thread calls `deleteFile` on a file that is already gone. Nothing
     remembers that the delete was done: the capture path has
     `prev.* = .deleted` for this, the persistence-off path sets
     `layout_body_id = null`.
  2. The first such sync also starts the writer thread, so an app with
     persistence off now keeps one more thread for its life.
  3. The thread asks for a 256 KB stack. By the rule `thread_stack.zig`
     documents (Windows reads `stack_size` as the initial commit), that is
     256 KB committed against the 64 KB every other worker now gets.
- **Cost (computed from the code, not measured):** per sync with persistence
  off, one allocation, one lock and signal, one thread wake and one failed
  `DeleteFile`. Before T3106 the same delete ran inline on the window thread,
  so window-thread time did not get worse; the wake and the thread are new.
  Plus 192 KB of commit for the life of the app, in every configuration.
- **Fix:** in the persistence-off branch, skip `clear` when
  `layout_body_id` already says deleted (keep `.deleted` there and reset it
  only when persistence comes back on, which is what the existing comment
  wants: "the next capture must write"). Spawn the writer with
  `thread_stack.config`.
- **Risk:** low. The reset-on-re-enable must still force a write after
  persistence is turned back on; that is the one behaviour the current
  `= null` protects. A 64 KB commit keeps the 16 MB reserve, so stack depth
  for the atomic write is unchanged.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1521-1528`,
  re-read) still calls `self.liveCount()` with no lock held. The task is
  `todo` with no commits.
- **T4219** (todo, P2) owns the red agent harnesses described under T3075
  above.
- No correctness defect was looked for beyond the two commits read.

## Checked and found clean

- **Every production thread spawn in the area names a small stack.**
  `agent/server.zig:2935-2939` (session CPU pump) uses `thread_stack.config`;
  `os/reusable_thread.zig:61` defaults `spawn_config` to it and `:46` (the
  non-pooled branch) now passes it.
- **No `std.Thread.Pool` is created** under `src/remote`, `src/cli` or
  `src/os` outside `thread_stack.zig`'s own tests.
- **The T3075 comment lines** in `src/remote/` change no code.
- **`layout_writer.zig`'s locking:** `submit` never does disk work under the
  mutex; the sink runs with the mutex released (`:156-161`); `flush` waits on
  `pending != null or busy`.

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher and installer; the
renderer, font, viewer and resize changes in this range (areas R, M, V, W);
`src/termio/stream_handler.zig` (area C); `src/apprt/gtk/` and the macOS code
paths of the shared agent; `test\win32\lib\ThreadStackAudit.ps1`; and anything
that needs a measurement to decide (the real cost of PA-I31, PA-I32, PA-I34
and PA-I35, the power cost of PA-I29, the typical size of PA-I28).

## Summary

Counts over the 34 existing ids plus this round's new one (counted as
`../audit-9.md` counts them: "fixed" includes the incomplete ones, and PA-I17
is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 22 | 8 (I05, I06, I08, I12, I14, I19, I20, I21) | 11 | none | 0 new (I17 in part, carried, closed by decision) | 1 (I35) |

- **fixed since audit-9:** 2 (PA-I30, PA-I33; 140e512323, T3075), both
  complete
- **fixed (all rounds):** 22, of which 14 complete (PA-I01, I02, I03, I04,
  I07, I09, I10, I11, I13, I15, I16, I18, I30, I33) and 8 incomplete (PA-I05,
  I06, I08, I12, I14, I19, I20, I21)
- **still open:** 11 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I31, I32,
  I34)
- **changed:** 0
- **wrong:** 0 new. PA-I17 stays as audit-8 left it (wrong in part, closed
  by decision, T3031)
- **new:** 1 (PA-I35, P3)

Regressions from a fix commit this round: none in the area proper. T3106 left
PA-I35 behind (small, and only the 192 KB part applies to the default
configuration). PA-I32 (from T3028), PA-I29 (from T2916) and PA-I22 (from
T3017) are still open.

Tracker corrections this implies: file PA-I35 as a P3 task (or fold it into
whichever task next touches `layout_writer.zig`). Optional, carried from
audit-9: the comment at `agent/server.zig:2636` describes the pre-T3028
behaviour.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22 (T3244),
the PA-I05 / I06 / I20 / I21 / I23 / I32 remainders (T3165, T3166, T3148),
the PA-I08 remainder (T3167) and the PA-I19 remainder (T3158).
