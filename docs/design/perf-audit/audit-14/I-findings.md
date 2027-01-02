# Audit-14, area I: IPC and the agent (T4531)

- **Area:** I, IPC and the agent (`src/remote/agent/`, `src/remote/connection*.zig`,
  the win32 IPC server, `src/os/ipc_client.zig`, the app's agent link and the
  restore passes that talk to it)
- **Date:** 2027-01-01
- **Audit: audit-14, a re-audit of `../audit-13/I-findings.md`** (PA-I01..PA-I40)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd)
- **Input:** `../audit-13/I-findings.md`, `../audit-13.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was built, run or measured.**
Every verdict is from reading the code at HEAD and the source diff since
audit-13. Every cost is quoted from a commit or task, computed from the code,
or estimated, and says which.

## Method

1. `git log --oneline 4f4797eecd..HEAD` and `git diff --stat` over `src/remote`,
   `src/apprt/ipc*`, `src/os`, `src/cli`, `src/termio/Remote*.zig` and the win32
   files that carry agent or IPC traffic (`Ipc*.zig`, `ipc_*.zig`,
   `LocalAgent.zig`, `layout_writer.zig`, `session_layout.zig`,
   `app_layout_sync.zig`, `app_restore*.zig`, `window_pane_handoff.zig`).
2. **The `server.zig` split (T4478-T4493, sixteen commits) checked as a move.**
   Every line of the old file (leading space and a leading `pub ` removed) was
   compared, as a multiset, with the lines of `server.zig` plus the fifteen
   `server_*.zig` files at HEAD. Ten old lines are gone and 621 are new. The
   ten are the `const Server = struct {` wrapper, two imports renamed to
   `*_mod`, and the two capability lines T4646 extended. The new lines are
   imports, re-exports, and T4646's code and tests (the `.handoff` control
   frame, `handoff_request`, the `agent_handoff_request` capability). No
   statement of the send, receive, attach, relaunch, catch-up, pump or viewer
   code changed.
3. **The `connection.zig` test split (T4472-T4476) checked the same way**
   against all `connection*.zig` files of both commits. Five old lines are
   gone (three comments and the old one-line `peerHandsOffItself`); what is
   new is imports, test aliases and T4646's `handoffForImage` /
   `requestHandoff` in `connection_panes.zig`.
4. Read in full at HEAD: the diffs of `agent/handoff.zig`, `agent/session.zig`,
   `agent/single_instance.zig`, `agent/main.zig`, `remote/protocol.zig`,
   `remote/connection_panes.zig`, `apprt/win32/LocalAgent.zig`,
   `app_restore.zig`, `app_restore_deferred.zig`, `app_restore_link.zig`
   (new), `app_layout_sync.zig`, `IpcHandlers.zig`, `ipc_workspaces.zig`;
   `handoff.zig:572-861`; `server_open_attach.zig:28-60`, `:262-286`,
   `:455-653`; `server_relaunch.zig:262-460`; `server_io.zig:20-180`,
   `:290-470`; `server.zig:340-424`; `server_viewer_proc.zig:88-170`;
   `agent/atomic_write.zig:66-100`; `LocalAgent.zig:325-349`, `:465-524`;
   `app_agent_upgrade.zig:195-434`.
5. For each PA id: the task file's status and commits, and for every id that
   is not closed at least one cited line re-read at HEAD ("re-read").
6. New findings from code changed since 4f4797eecd, checked against the task
   directory (`candidateStamp`, `persistMetaForHandoff`, `meta_mutex`,
   `incomplete checkpoint`, `build-mode`, `takeover_retry`: no task names any
   of them).

## What moved since audit-13

**No PA-I id was fixed in this range.** No commit in the 387-commit range
names a PA-I task. Files with **no diff**: `apprt/win32/IpcServer.zig`,
`ipc_pipe_io.zig`, `ipc_remote_window.zig`, `layout_writer.zig`,
`session_layout.zig`, `agent_session_count.zig`, `os/ipc_client.zig`,
`src/cli`, `apprt/ipc/`, `termio/Remote.zig`, `remote/inbound_ring.zig`,
`client_mux.zig`, `pipe_stream.zig`, every non-test `connection_*.zig` except
`connection_panes.zig`, and in the agent `mux.zig`, `pty_child.zig`,
`pty_host.zig`, `pty_holder_child.zig`, `pty_host_proto.zig`, `proc.zig`,
`foreground.zig`, `agent_log.zig`, `web_tunnel.zig`, `holder_image.zig`,
`atomic_write.zig`, `session_meta.zig`.

Area files with a diff:

| File | Change | Commit |
|---|---|---|
| `agent/server.zig` -> `server.zig` (1,025 lines) + `server_io`, `_open_attach`, `_session_verbs`, `_roster`, `_relaunch`, `_pumps`, `_viewer_proc`, eight `server_test_*` files | a move (Method 2) | T4478-T4493 |
| `remote/connection.zig` -> five `connection_test_*.zig` files | a move of tests (Method 3) | T4472-T4476 |
| `agent/handoff.zig` | the supervisor follows `current.json` in a versioned install, wakes on a HANDOFF frame, ticks every 30 s (was 60 s), caches only successful `--version` probes, runs a `--build-mode` probe before each attempt, and can return `.deferred` | 123425b7e9 (T4646), d36324a632 (T4666) |
| `agent/session.zig` | `persistMeta` is `persistMetaForHandoff` under a new `meta_mutex`; any record that cannot be copied now abandons the write | 123425b7e9 |
| `agent/single_instance.zig` | a takeover waits 25 x 200 ms (was 5 x 200 ms) and waits even when the kill was refused | d36324a632 |
| `agent/main.zig`, `agent/server.zig`, `server_open_attach.zig:43-49`, `protocol.zig`, `connection_panes.zig` | the `HANDOFF` 0x2e control frame and `agent_handoff_request` capability, offered on the local pipe only | 123425b7e9 |
| `apprt/win32/LocalAgent.zig` | `adoptIfUp` judges the cached link with `newSurfaceVerdict` and one `OpenProcess` | f1ac081826 (T4670) |
| `app_restore.zig`, `app_restore_link.zig` (new), `app_restore_deferred.zig`, `app_layout_sync.zig` | a restore pass re-checks its link after each IPC yield and re-reads the roster when the agent was replaced | f1ac081826, 3f4027efac (T4667), 368ae3515f (T4671) |
| `IpcHandlers.zig`, `ipc_workspaces.zig` | one error string; one more field in the state reply | T4676, T4607 |

`apprt/win32/window_pane_handoff.zig` (+428) is the workspace-switch window
hand-off, not the agent handoff. It holds no agent or IPC call (grep for
`local_agent`, `Connection`, `conn`: only `ipc_name` in log lines). It belongs
to areas W and V.

### Relocation map for `agent/server.zig` (every old cite)

| Old `server.zig` | HEAD |
|---|---|
| `:233` `catch_up_chunk` | `server.zig:350` |
| `:246` `max_coalesced_payload`, `:279` | `server.zig:363`, `:396` |
| `:736`, `:742`, `:748` (writer, control, data thread spawns) | `server.zig:859`, `:865`, `:871` |
| `:900` `enqueueOwned` | `server_io.zig:45-67` |
| `:954-956` `sendJson` (the control lane) | `server_io.zig:99-101` |
| `:970-973` `sendRepaint` | `server_io.zig:115-118` |
| `:981-993` `sendDataFramed` | `server_io.zig:126-138` |
| `:1154` `wire` list, `:1168` the wait, `:1242` the backlog call, `:1262` `writeAll` | `server_io.zig:299`, `:313`, `:387`, `:407` |
| `:1554` unlock, `:1579` OPEN log | `server_open_attach.zig:273` (the log; the persist follows at `:282`) |
| `:1642` `bindLocked`'s `sent_offset` | `server_open_attach.zig:336` |
| `:1833-1849` the snapshot window | `server_open_attach.zig:524-543` |
| `:1908-1914` replay with no snapshot | `server_open_attach.zig:602-608` |
| `:1915-1922` one-frame replay ahead of a snapshot | `server_open_attach.zig:609-617` |
| `:1944` ATTACH log | `server_open_attach.zig:638` |
| `:1952` the repaint call | `server_open_attach.zig:646` |
| `:2243` roster pump spawn | `server_roster.zig:46` |
| `:2688-2713` relaunch replay (`:2703` feed, `:2704` free, `:2711-2712`, `:2713` unlock) | `server_relaunch.zig:277-302` (`:292`, `:293`, `:300-301`, `:302`) |
| `:2691`, `:2705-2710` stale comments | `server_relaunch.zig:280`, `:294-299` |
| `:2776` FLOW resume caller | `server_relaunch.zig:365` |
| `:2817-2852` `catchUpLocked` (`:2821-2830` marker, `:2842-2843`, `:2851` re-mark) | `server_relaunch.zig:406-441` (`:410-420`, `:431-432`, `:440`) |
| `:2862-2871` `catchUpBacklog` | `server_relaunch.zig:451-460` |
| `:2895`, `:3006` metrics and session-CPU pump spawns | `server_pumps.zig:46`, `:157` |
| `:3220-3265` `handleViewerFetch` | `server_viewer_proc.zig:92-137` |
| `:3284-3287` `deliverWeb` | `server_viewer_proc.zig:156-159` |

Other shifts: `agent/session.zig` is +2 after `:1628`
(`:1941` -> `:1943`, `:2036` -> `:2038`, `:2046` -> `:2048`, `:2070` ->
`:2072`, `:2084` -> `:2086`, `:2153` -> `:2155`, `:2612` -> `:2614`);
`agent/single_instance.zig:1058` is `:1063`; `agent/main.zig` is unchanged
before `:1454`; `LocalAgent.zig` is unchanged before `:827`;
`app_layout_sync.zig` is unchanged before `:642`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range or the code moved without change (Method 2).

| PA | Verdict | HEAD where | Evidence | Cost | Task |
|---|---|---|---|---|---|
| PA-I01 | fixed (T3015), unchanged | `IpcServer.zig:534`, `:622` (re-read); `server.zig:859`, `:865`, `:871`; `server_roster.zig:46`; `server_pumps.zig:46`, `:157` | every spawn still takes `thread_stack.config` (grep over the split files) | n/a | closed |
| PA-I02 | fixed (T3016), unchanged | `client_mux.zig:159-176`; `connection_io.zig:656` | no diff | n/a | closed |
| PA-I03 | fixed (T3017), unchanged | `agent/main.zig:190` (re-read); `server_io.zig:45-67`, `:126-138`, `:144-172` (re-read) | moved | n/a | closed |
| PA-I04 | fixed (T3018), unchanged | `session.zig` | not re-read; the diff does not touch it | n/a | closed |
| PA-I05 | fixed-incomplete, unchanged | snapshot window `server_open_attach.zig:524-543` (re-read); left under the lock: `:646` -> `server_io.zig:126-138` (PA-I39) and T4263's overlap | moved | computed (audit-12): one allocation and one copy of the snapshot's size under the store lock | **T4263** (todo P2), T4351 |
| PA-I06 | fixed (T3166), unchanged | `session.zig` (+2 after `:1628`) | not re-read | quoted (T3166) | closed |
| PA-I07 | fixed (T3021), unchanged | `pty_host.zig:384-433` (`:409` re-read) | no diff | computed (audit-13): about 6 wakes per session exit | closed |
| PA-I08 | fixed (T3167), unchanged | `ipc_remote_window.zig:108-121`; `IpcServer.zig:620-642` (`:622` re-read) | no diff | quoted (T3167) | closed; other callers T4264 (todo P2) |
| PA-I09 | fixed (T3023), unchanged | `session.zig:2573-2614`; `foreground.zig:128-133`; `proc.zig:1369-1398` | +2 | computed: one table query per 10 s | closed |
| PA-I10 | fixed (T3024), unchanged | `IpcServer.zig:575-604`; `termio/bringup_signal.zig:27-54` | no diff; not re-read (confidence medium, as before) | quoted (T3024) | closed |
| PA-I11 | fixed (T3105), unchanged | `ipc_pipe_io.zig:33`, `:145-176` | no diff | n/a | closed |
| PA-I12 | fixed-incomplete (T3026), unchanged | `os/ipc_client.zig:189-195`, `pipe_stream.zig:483-484` | no diff | n/a | closed; residue scoped out |
| PA-I13 | fixed (T3027), unchanged | `LocalAgent.zig:94`, `:616-632` (`:626` re-read), `:707`; the probe tail is now about `:1447-1472` | +14 after `:827` only | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed-incomplete (T3028), unchanged | not bounded: `sendRepaint` `server_io.zig:115-118` -> `sendDataFramed` `:126-138`, the control lane `:99-101`; the marker in `catchUpLocked` `server_relaunch.zig:410-420` (all re-read) | moved | inferred: one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading | T4200 (todo P3) |
| PA-I15 | fixed (T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | no diff | quoted (T3029) | closed |
| PA-I16 | fixed (T3030), unchanged | `pty_child.zig:1074` (re-read) | no diff | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47` | not re-read | quoted (T3031) | closed |
| PA-I18 | fixed (T3018), unchanged | `pty_host_proto.zig:369-391` | no diff | n/a | closed |
| PA-I19 | fixed (T3158), unchanged | `agent/mux.zig:154`, `:206` | no diff | computed | closed |
| PA-I20 | fixed-incomplete, unchanged | one frame of the whole gap under the lock, snapshot branch: `server_open_attach.zig:609-617`; no snapshot: `:602-608` (re-read) | moved | computed: up to min(gap, room) copied in one frame under the lock | **still no open owner** (third round) |
| PA-I21 | fixed (T3148), unchanged | `server_relaunch.zig:406-441`, `:451-460`; callers `server_open_attach.zig:607`, `server_relaunch.zig:301`, `:365` (re-read) | moved | n/a | closed; left PA-I36, PA-I37 |
| PA-I22 | still open | `agent/main.zig:186-190` (re-read: release takes `std.heap.smp_allocator`) | unchanged | quoted (audit-6.md): agent base 17.4 MB | T3244 P2, still `blocked(...)` on T4341 (todo) |
| PA-I23 | still open | `server_relaunch.zig:292` (`feedEmulator` of the whole replay), unlock `:302` (re-read) | moved | computed (audit-4): up to about 100 ms per full ring | T4263 (todo P2), item 1 |
| PA-I24 | still open | `proc.zig:246`, `:1478`; `server.zig:350` (`catch_up_chunk`, re-read); the piece `server_relaunch.zig:431`; `server_open_attach.zig:612`; `server_relaunch.zig:281` | moved | inferred | T3315 todo P3 |
| PA-I25 | still open | `agent/agent_log.zig:104-`; the ATTACH line `server_open_attach.zig:638` (re-read), still inside the re-taken store-lock hold | moved. T4646 adds two log lines per handoff attempt, off every lock | inferred: about ten syscalls per line, one line per attach under the store lock | T3870 todo P3 |
| PA-I26 | still open | `server_viewer_proc.zig:92-137` (re-read), `:156-159` (re-read); `web_tunnel.zig:163-198`, `:435-484` | moved | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `agent/web_tunnel.zig:493` (re-read) | no diff | inferred | T3872 todo P3 |
| PA-I28 | still open | `server_io.zig:299` (`wire`), `:336`, `:344` (`clearRetainingCapacity`), `:407` (re-read); `merged` `:303` and `server.zig:417-418` keep capacity the same way | moved | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `agent/single_instance.zig:1063` (`beat_slice_ms = 1000`, re-read) | +5 | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | fixed (T3075), unchanged | `apprt/win32/agent_session_count.zig:117` | no diff | computed | closed |
| PA-I31 | still open | `agent/holder_image.zig:142-146` (re-read), `:175-226` | no diff | as audit-7 | T4189 todo P3; T4121 todo |
| PA-I32 | still open | `server_relaunch.zig:277-285` (ring-sized scratch payload), `:292` (fed), `:293` (freed), `:300-301` (`catchUpLocked` slices the same span again), `:302` unlock (all re-read) | moved | computed: one extra ring-sized (2 MiB) allocation and copy per relaunch of a full ring under the store lock | T4263 (todo P2), item 2 |
| PA-I33 | fixed (T3075), unchanged | `LocalAgent.zig:626`, `:289` (re-read) | unchanged before `:827` | computed | closed |
| PA-I34 | still open | `agent/session.zig:2072`, `:2086`, `:2614` (re-read) -> `foreground.zig:130` -> `proc.zig:1369` | +2 | quoted and computed (audit-8) | T4201 todo P3 |
| PA-I35 | still open | `app_layout_sync.zig:279-281` (re-read), `layout_writer.zig:94` (re-read) | unchanged | computed (audit-10) | T4232 todo P3 |
| PA-I36 | still open | `server_relaunch.zig:451-460`, `:431-432` (re-read) | moved | computed (audit-11): N allocations and copies of 64 KiB per hold | T4252 todo P3 |
| PA-I37 | still open | `server_relaunch.zig:440` (the re-mark), `server_io.zig:313`, `:387`, `:407`, `server.zig:363`, `:396` (re-read) | moved | computed (audit-11): 64 writes and 64 store-lock takes per 4 MiB of one session's backlog | T4252 todo P3 |
| PA-I38 | **still open** | `apprt/win32/IpcServer.zig:534-535` (re-read: spawn then `detach`), `:622` | no diff; T4350 `todo`, `commits: []` | quoted (T2644) and computed (audit-12): about 64 KB stranded per request on the NVIDIA driver; one thread create and exit per request | T4350 todo P2 |
| PA-I39 | still open | `server_open_attach.zig:646` (re-read) -> `server_io.zig:126-138` (re-read) | moved | computed (audit-12) | T4351 todo P3 |
| PA-I40 | still open | `agent/pty_child.zig:838-857` (re-read); callers `session.zig:1943`, `:2155`; the 1 s tick `:2038`, `:2048` (re-read) | `pty_child.zig` has no diff | computed (audit-13): exit reported about 0.5 s late on an in-process ConPTY agent | T4528 todo P3 |

## Fix-commit review

### 123425b7e9 (T4646): the agent follows a versioned install

- **Wire.** One new control frame, `HANDOFF` 0x2e, gated on a new capability
  that is only advertised on the local pipe (`main.zig:1964`,
  `server.zig:837`). The handler (`server_open_attach.zig:43-49`) sets a
  `ResetEvent` and does nothing else. Requests coalesce
  (`handoff.zig:122-126`). Additive; an old peer never sees the opcode
  (`connection_panes.zig:166-170`).
- **App side.** `peerHandsOffItself` (`connection_panes.zig:147-155`) reads
  the product exe path for a rename-only peer. Its one caller is
  `agentSessionMix` (`app_agent_upgrade.zig:224`), once per upgrade check. Not
  a hot path.
- **Supervisor tick (computed).** Every 30 s instead of 60 s
  (`handoff.zig:118`). A tick with no update pending is: the exe path, open
  the install root, read and parse `current.json` (`:210-216`), return. About
  six syscalls twice a minute. Not a finding.
- **What it got wrong** is PA-I41 and PA-I42 below.
- **`meta_mutex`** is part of PA-I43.

### d36324a632 (T4666): takeover waits for a guard it could not kill

`takeoverAt` now retries the guard 25 times at 200 ms
(`single_instance.zig:706`) and no longer yields at once when the kill is
refused (`:899-905`). This runs in the successor process of a handoff or a
forced replace, not in the serving agent and not in the app. The old agent
keeps serving the pipe meanwhile. Worst case is a second agent process alive
for 5 s that then exits. Not a finding.

### f1ac081826 (T4670), 3f4027efac (T4667), 368ae3515f (T4671): restore keeps its link true

- `RestoreLink.ensure` (`app_restore_link.zig:93-120`) runs once per restored
  window on the GUI thread. With a healthy link it is `sharedConnection()`
  (one state read and one `OpenProcess`, `LocalAgent.zig:480-487`) plus one
  more `OpenProcess` (`:106`). The file's header says "a pointer compare";
  it is two process opens per window. Still nothing (computed: two syscalls
  per window, once per launch).
- A replaced agent costs one more roster round trip, once
  (`unanswered` stops a second try, `:108-113`).
- `tickPacedRestore` re-arms its timer while a roster does not land, bounded
  by `restore_pacing.link_wait_ms` (`app_restore.zig:887-897`).
- `deadLinkHasWindows` (`app_restore_deferred.zig:455-462`) is one
  `OpenProcess` and a walk of the window list per deferred-restore tick.
- Not a finding.

## New findings

### PA-I41: a handoff that is "deferred" is retried every 30 s without limit, and each retry starts and kills a whole successor agent

- **Priority:** P3. **Confidence:** high on the mechanism (read); the cost is
  computed from the code. **Regression:** yes, from 123425b7e9 (T4646).
- **Where:** `src/remote/agent/handoff.zig:672`
  (`if (self.perform(exe, candidate, stamp) == .deferred) return;`), the
  deferred exits at `:733`, `:738`, `:744`, `:812`, `:817-820`, `:826-829`,
  and the budget it bypasses at `:596-605`, `:665-680`.
- **Code relied on:**
  - `:605`: `max_attempts_per_build: usize = 3`, with the comment "it spawns a
    process every interval, forever, against a build that has already proven
    it will not come up" as the thing the budget exists to stop.
  - `:672-674`: only a `.failed` result reaches `p.failures += 1`.
  - `:816-820`: `snapshotRings()`, then
    `if (!self.store.persistMetaForHandoff()) { ... return .deferred; }`.
    This exit is reached after the `--build-mode` probe (`:740-744`), the
    successor spawn (`:764-772`), the dial and the READY read (`:780-796`).
    The `defer` at `:775-778` then terminates the successor.
  - `session.zig:3548-3589`: `persistMetaForHandoff` answers false when a
    record cannot be copied, the body is over `session_meta.max_file_bytes`
    (4 MiB), or `writeAtomic` fails.
- **What happens:** before T4646 a failed checkpoint was ignored and the
  handoff went ahead. Now it defers, which is right, but a deferral is never
  counted. If the cause does not clear, every tick repeats the whole attempt.
- **Trigger:** an update is waiting and the agent's state directory cannot be
  written: a full disk (this box has been there, T4341), an ACL or antivirus
  hold on `sessions.json` that outlasts the 5 s rename budget
  (`atomic_write.zig:109`), or a roster over 4 MiB. The other deferred exits
  clear on their own (a shell that fell back to a direct ConPTY turns the
  next `decide` into `wait_drain`; a changed candidate changes the path).
- **Cost (computed, not measured):** per tick, so 120 times an hour at the
  default interval and again on every app HANDOFF request: one
  `ghoztty-agent --build-mode` process, one full successor agent process
  started, greeted and terminated, one `snapshotRings` pass over every dirty
  ring, one roster serialize, and two agent log lines (`:760`, `:818`). The
  READY wait can hold the supervisor thread for `ready_timeout_ms` each time.
  No user-visible stall; it is steady background process churn on a machine
  that is already in trouble, and it never stops until the disk clears.
- **Fix:** count consecutive deferrals for the same reason against the same
  probed file and back off (for example double the wait up to an hour), or
  move the checkpoint test ahead of the successor spawn: call
  `persistMetaForHandoff` once before `:740`, and again after READY as now. A
  checkpoint that fails before any process is started costs one file write.
- **Risk:** low. The order after READY must stay (snapshot, then persist, then
  re-resolve, then GO).
- **Test:** an agent test with `store.meta_path` pointed at an unwritable
  path and a forced handoff: the second tick must not spawn a successor.
- **Duplicate elsewhere:** none found (task grep, Method 6).

### PA-I42: a candidate whose `--version` probe fails is probed again on every 30 s tick

- **Priority:** P3. **Confidence:** high on the mechanism (read).
  **Regression:** yes, from 123425b7e9 (T4646).
- **Where:** `src/remote/agent/handoff.zig:689-716` (`candidateStamp`).
- **Code relied on:**
  - `:700-704`: `std.process.Child.run(... "--version" ...) catch return null;`
  - `:708`: `agent_build.parseVersionOutput(result.stdout) orelse return null;`
  - `:714`: `self.probed = ...` is reached only on success.
  - Before (4f4797eecd, same function): a failed spawn and an unparsable
    answer both stored `.stamp = null` against the file's size and mtime, so
    "a steady box pays a `stat` per tick and nothing more" (the removed
    comment).
- **What happens:** the cache was narrowed on purpose ("a sharing violation
  during an update may clear without changing any of the file's metadata").
  The side effect is that a candidate that can never answer is spawned
  forever.
- **Trigger:** an update is waiting and the new `ghoztty-agent.exe` cannot
  run or does not print a stamp: blocked by policy or antivirus, a damaged
  file, or a build whose `--version` text the running agent cannot parse.
- **Cost (computed, not measured):** one process create, its exit and two
  pipe reads per 30 s, for as long as the file stays. Small, and only on a
  broken update.
- **Fix:** keep the negative entry with a short life: remember
  (path, size, mtime, failed-at) and re-probe only after, say, 10 minutes or
  when the file changes. That keeps the sharing-violation case and bounds the
  broken one. PA-I41's fix can share the same back-off field.
- **Risk:** low.
- **Test:** a fake candidate that exits non-zero: two ticks inside the
  negative life must run one probe.
- **Duplicate elsewhere:** none found.

### PA-I43: every OPEN, CLOSE and RELAUNCH rewrites and flushes the whole session roster on the connection's control reader thread, and those writes now queue behind one another

- **Priority:** P3. **Confidence:** high on the mechanism (read); the time
  per write is estimated, not measured. **Regression:** no. The write on the
  reader thread is old code that earlier audits did not list (audit-1 noted
  only that the file is change-driven). 123425b7e9 (T4646) added the
  serialization.
- **Where:** `src/remote/agent/server_open_attach.zig:282`
  (`self.store.persistMeta();` at the end of `handleOpen`),
  `server_relaunch.zig:340`, `server_session_verbs.zig:164`, `:230`;
  `session.zig:3543-3589`; `atomic_write.zig:74-99`; the dispatch loop
  `server_io.zig:441-447`.
- **Code relied on:**
  - `server_io.zig:442-444`: the control reader handles one frame at a time:
    `while (reader.next() catch return) |frame| { self.handleControlFrame(frame); }`.
  - `atomic_write.zig:75-93`: `makePath`, create a uniquely named temp file,
    `writeAll`, `file.sync()`, close, `renameWithRetry` (budget 5 s, `:109`),
    then `:97-99` format and delete a legacy `<path>.tmp` name on every call.
  - `session.zig:3550-3551`: `self.meta_mutex.lock(); defer self.meta_mutex.unlock();`
    held across the serialize and the whole file write.
- **What happens:** the roster file holds every live session and tombstone.
  Each session that opens, closes or relaunches rewrites all of it and waits
  for the disk flush before the reader thread takes the next control frame.
  RESIZE, ATTACH, PING and the next OPEN of every pane on that connection
  wait behind it. Keyboard input does not: it rides the data lane
  (`server_io.zig:450-468`). With `meta_mutex` a write from another
  connection, from the store's periodic sweeps (`sweepVanishedIn` `session.zig:2465`, `refreshCwds` `:2555`, `refreshForegroundCommands` `:2640`) or from
  a handoff attempt is now in the same queue, so a rename stuck in its 5 s
  retry holds every later writer.
- **Trigger:** opening or closing panes; worst on a burst (a layout restore
  that OPENs or RELAUNCHes N panes, closing a window of N panes).
- **Cost (estimated, not measured):** per change about eight syscalls and one
  `FlushFileBuffers`, typically a few milliseconds on an SSD and far more
  under antivirus or on a slow disk; N of them in a row for an N-pane burst,
  each writing the full roster (quadratic bytes in N). The visible effect is
  a later OPENED or ATTACHED for the panes behind it and a stretched PING
  round trip.
- **Fix:** make the write asynchronous and coalescing: mark the roster dirty
  and signal one writer thread (the reaper already wakes every second, or a
  dedicated one with a condition), which snapshots under the store lock and
  writes once for any number of changes. `persistMetaForHandoff` stays
  synchronous. Drop the legacy `.tmp` delete after the first successful
  write of a process.
- **Risk:** medium-low. A crash between the change and the write loses one
  roster update; the holders still exist and the next write heals it. The
  handoff path must still force a synchronous, checked write.
- **Test:** an agent test that OPENs 20 sessions back to back with a
  `meta_path` set and counts roster writes: far fewer than 20, and the last
  file lists all 20.
- **Duplicate elsewhere:** none found. T4120 and T425 mention
  `sessions.json` for other reasons.

## Checked and found clean

- **The `server.zig` and `connection.zig` splits changed no statement of any
  hot path** (Methods 2 and 3). Calls across files go through re-exported
  declarations (`server.zig:115-173`), which cost nothing at run time.
- **The HANDOFF frame cannot be used to make the agent do work per frame:**
  the handler only sets an event; the supervisor resets it and runs one tick
  (`handoff.zig:632-634`).
- **The steady supervisor tick spawns nothing** (`handoff.zig:648` returns
  when no newer version is activated; `:694` returns the cached stamp).
- **`liveMix` holds the store lock for a table walk only**
  (`handoff.zig:638-642`), twice per attempt.
- **`persistMetaForHandoff` still releases the store lock before any file
  work** (`session.zig:3560-3574`, the new block scope).
- **`adoptIfUp`, `RestoreLink.ensure` and `deadLinkHasWindows` add
  `OpenProcess` calls only**, per restored window or per retry tick.
- **No new production thread spawn** in the area's diff.
- **`window_pane_handoff.zig` carries no agent or IPC traffic.**

**Not covered:** the bodies of the `connection_*.zig` and `server_*.zig` files
beyond the multiset compare and the lines cited above (the client writer and
reader loops in `connection_io.zig` were not re-read); the eight
`server_test_*` and five `connection_test_*` files beyond the compare;
`handoff.zig` outside `:100-330` and `:572-861` (the successor side, the dial
and READY helpers); `agent/main.zig` beyond its diff; the `.gt` version
ordering and `update_sbs.zig` / `sbs_layout.zig` that the supervisor calls;
`app_restore_build.zig` beyond a grep of its diff; `app_agent_recovery.zig`;
`window_pane_handoff.zig` and every workspace-switch commit in the range
(areas W, V, R); `src/apprt/gtk/` and the POSIX paths of the shared agent;
baseline-14 (not available when this was written); and anything that needs a
measurement to decide (the flush time in PA-I43, the real churn in PA-I41,
the driver cost for PA-I38, the hold times for PA-I36 and PA-I39, the exit
delay for PA-I40).

## Summary

Counts over the 40 existing ids plus this round's three new ones (counted as
`../audit-13.md` counts them: "fixed" includes the incomplete ones, and PA-I17
is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 22 | 4 (I05, I12, I14, I20) | 17 | 0 | 0 new (I17 in part, carried, closed by decision) | 3 (I41, I42, I43) |

- **fixed since audit-13:** 0.
- **fixed (all rounds):** 22, of which 18 complete (PA-I01, I02, I03, I04,
  I06, I07, I08, I09, I10, I11, I13, I15, I16, I18, I19, I21, I30, I33) and 4
  incomplete (PA-I05, I12, I14, I20)
- **still open:** 17 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I31, I32,
  I34, I35, I36, I37, I38, I39, I40)
- **changed:** 0 in mechanism or cost. Fifteen ids changed file (I01, I03, I05, I14, I20, I21, I23, I24, I25, I26, I28, I32, I36, I37, I39) (every one
  that cites `agent/server.zig`; see the relocation map)
- **wrong:** 0 new
- **new:** 3: PA-I41 (P3, regression from T4646), PA-I42 (P3, regression from
  T4646), PA-I43 (P3, old code, made stricter by T4646)

Regressions from a commit this round: **two, both small and both only on a
broken update: PA-I41 and PA-I42.** Nothing freezes and nothing is on an
output or input path. PA-I38 (audit-12's regression) and PA-I40 (audit-13's)
are still open.

Task hygiene:

- **Every `server.zig:<line>` cite in an open task now names a file the code
  has left.** T3315 (`server.zig:231/2712`), T3870 (the ATTACH line), T3871
  (`:3116-3160`), T3873 (`:1133`, `:1170`), T4200, T4252 (`:2807-2816`,
  `:2786-2796`), T4263, T4351. The relocation map above gives each new home.
- **PA-I20's remaining half still has no open owner** (third round). It is
  `server_open_attach.zig:609-617`. Name it on T4263 or close it by decision.
- **T4350 (PA-I38) is `todo` with no commits three weeks after it was filed
  at P2.** It and T4263 are the two P2 items worth taking first.
- **T3244 (PA-I22) is still `blocked(...)` on C: free space (T4341, todo).**
  Audit-13 noted C: had 99 GB free on 2026-12-21; the block reason was not
  re-checked here.
- **T4358's summary line still says "runs 1 and 3 finished"** (`T4358.md:17`).
  The audit-13 correction was added as a note (`:58`) but the summary was not
  edited.
- **T3876's code comment still contradicts the task** (carried):
  `session.zig:1549-1556` calls `liveCount()` with no lock held.
- **`app_restore_link.zig:12-13` says an unchanged link "costs a pointer
  compare".** It costs `sharedConnection()` and two `OpenProcess` calls.
  Harmless; the comment is wrong.
- **`handoff.zig:596-604` still says the retry budget stops "a process every
  interval, forever".** After T4646 the deferred path does exactly that
  (PA-I41).
- **T4622 is `done` with `commits: []`** although 0bdffe1f4d names it (area
  W; seen while listing the range).
- No area task is `done` without a commit: T4472-T4493, T4646, T4666, T4667,
  T4670, T4671 each name theirs. No task is fixed in code but still `todo`.
- File PA-I41, PA-I42 (one task can carry both) and PA-I43 as P3, `seat: win`.
  PA-I43's write path is shared with the POSIX agent, so the Mac seat gets
  the fix with it.
- Optional, carried: the stale comments at `server_relaunch.zig:280` and
  `:294-299` (were `server.zig:2691`, `:2705-2710`).

Open P0/P1 in the area: none. The highest open items are P2: PA-I38 (T4350),
PA-I22 (T3244, blocked), the PA-I05 / I23 / I32 remainders (T4263).

The next free id is PA-I44.
