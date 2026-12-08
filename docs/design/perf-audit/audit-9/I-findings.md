# Audit-9, area I: IPC and the agent (T4202)

- **Area:** I, IPC and the agent (`src/remote/agent/`, the win32 IPC server,
  `src/os/ipc_client.zig`, `src/cli`, the app's agent link, the pty holder)
- **Date:** 2026-12-08
- **Audit: audit-9, a re-audit of `../audit-8/I-findings.md`** (PA-I01..PA-I34)
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)
- **Input:** `../audit-8/I-findings.md`, `../audit-8.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-8; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git diff --stat 5ff1a09fa7 f049aa58e2 -- src/` and
   `git log --oneline 5ff1a09fa7..f049aa58e2` (31 commits; 11 of them code
   commits, **none on this area's paths**).
2. There was no area diff to read. The 19 source files the range changed are
   `src/Surface.zig`, `src/apprt/win32/Surface.zig`, `Window.zig`,
   `ViewerPane.zig`, `ViewerDiffProbe.zig`, `ViewerFindBar.zig`,
   `ViewerTOCPanel.zig`, `comp_drag.zig`, `hero_snap_schedule.zig`,
   `hidden_poll.zig`, `viewer_diff.zig`, `viewer_toc_paint.zig`,
   `viewer_toc_place.zig`, `webview2.zig`, `webview2_iface.zig`,
   `whats_new_notes.zig`, `font/shaper/harfbuzz.zig`, `terminal/Screen.zig`
   and `apprt/gtk/ViewerDiff.zig`: areas W, V, R and C.
3. For each PA id: its task file (status, commits). For every id that is not
   closed, the cited lines were re-read at HEAD at audit-8's line numbers,
   which all hold because no cited file has a diff.
4. New findings would come only from area code changed since 5ff1a09fa7.
   There is none, so there are no new findings.

## What moved since audit-8

**Nothing in this area.** No PA-I task closed and no area file changed.

The ten tasks that closed in the range (T3048, T3049, T3050, T3053, T3054,
T3055, T3056, T3065, T3066, T3067) belong to areas V, W, R and C. They are
what met audit-9's trigger (10 of audit-8's open PA tasks done).

Audit-8's tracker corrections for this area were all applied by acfedc7a9a
(T4194):

| Audit-8 asked for | Done as |
|---|---|
| T3165: add PA-I32's relaunch double copy | progress-log note on T3165 (2026-12-08 01:21) |
| T3075: add `LocalAgent.zig:625` (PA-I33) | progress-log note on T3075 (2026-12-08 01:21) |
| PA-I34: file a P3 task | **T4201** (todo, P3, no commits) |
| PA-I14's unbounded rest | **T4200** (todo, filed as PA-M29 = PA-I14 rest) |

Still `todo` with no commits: T3148, T3158, T3165, T3166, T3167, T3244,
T3315, T3870, T3871, T3872, T3873, T4133, T4189 (PA-I31), T3075 (PA-I30,
PA-I33), T4201 (PA-I34), T4200 (PA-I14 rest), T3876, T4121.

Unchanged since audit-8 (no diff, so audit-8's line numbers hold): every file
under `src/remote/` (the agent, `connection.zig`, `pipe_stream.zig`,
`protocol.zig`, `client_mux.zig`, the dial files), `src/os/ipc_client.zig`,
`src/os/thread_stack.zig`, `src/apprt/win32/IpcServer.zig`,
`IpcHandlers.zig`, `IpcRegistry.zig`, `ipc_pipe_io.zig`,
`ipc_remote_window.zig`, `ipc_session_await.zig`, `ipc_list.zig`,
`LocalAgent.zig`, `agent_session_count.zig`, `SessionRoster.zig`, `App.zig`,
`src/termio/Remote.zig`, `src/termio/bringup_signal.zig`,
`src/terminal/PageList.zig`, `src/agent_main.zig`, all of `src/cli`, all of
`src/apprt/ipc`.

Line shifts: none in any cited file.

## Verdicts

Confidence is high (cited lines re-read at HEAD or file unchanged, mechanism
traced in audit-8) unless a row says otherwise. "Unchanged" means the
mechanism, the code and the line numbers are as audit-8 left them.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-I01 | fixed (fc7f7fdfb, T3015), unchanged | `agent/session.zig:1882`; `agent/main.zig:1888`, `:2302`, `:2362`; `agent/web_tunnel.zig:152` (re-read); `IpcServer.zig:272`, `:481` | Files unchanged. The app-side `.{}` sites are PA-I30 and PA-I33 | n/a | closed |
| PA-I02 | fixed (302824c05, T3016), unchanged | `client_mux.zig:159-176`; `connection.zig:4596` | Files unchanged | n/a | closed |
| PA-I03 | fixed (674561478, T3017), unchanged | `agent/main.zig:172`, `:181-189` (re-read); `server.zig:889-911`, `:970-982` | Files unchanged | n/a | closed |
| PA-I04 | fixed (d02c90a1e, T3018), unchanged | `session.zig:484-599` | File unchanged | n/a | closed |
| PA-I05 | fixed (incomplete), unchanged | `session.zig:1790-1832`; under the store lock: `server.zig:1655` + `:1791`, `:2791-2800`, `session.zig:3319` (re-read) | Same residue | computed: one 16 KiB batch parse at most per waiter | T3165, T3166, T3148 still todo P2 |
| PA-I06 | fixed (incomplete), unchanged | `session.zig:1894` (`history_every_ms`), `:3319` (`historyAlloc` under the lock; re-read) | History still serialised under the store lock and written whole | inferred | T3166 still todo P2 |
| PA-I07 | fixed (7040bd7e8, T3021), unchanged | `pty_host.zig:365-428`; `pty_holder_child.zig:883-889` | Files unchanged | quoted (audit-4): 0.03 context switches/s | closed |
| PA-I08 | fixed (incomplete), unchanged | `ipc_remote_window.zig:111-112` (re-read), `:124-158`, `:206-220`; `IpcServer.zig:479-501`; `tcp_dial.zig:180` (`tcpConnectToHost`, no timeout; re-read) | Token renewal still HTTP on the GUI thread near expiry; TCP connect still has no timeout | inferred: one renewal round trip of GUI freeze near expiry; about 21 s of one worker and one of 16 listeners | T3167 still todo P2 |
| PA-I09 | fixed (bea77bb091, T3023), unchanged | `session.zig:2470-2538` (`:2500-2505` re-read); `foreground.zig:128-133` (re-read); `proc.zig:1369-1398` | Files unchanged. Its remainder is PA-I34 | computed: one table query per 10 s | closed |
| PA-I10 | fixed (ea2d5023b6, T3024), unchanged | `IpcServer.zig:434-463`; `termio/bringup_signal.zig:27-54`; `termio/Remote.zig:870-873`; `IpcHandlers.zig:1136-1148` (`sessionsSettled`, re-read) | Files unchanged. `src/apprt/win32/Surface.zig` changed in this range (T3066, key path only: hunks at `:6392-6423`, `:7641-7746`); the readiness fields the check reads are untouched | quoted (T3024): 1 GUI check when already bound, 2 when it binds during the wait | closed |
| PA-I11 | fixed (e4bfd30f5, T3105), unchanged | `ipc_pipe_io.zig:33`, `:109-133`; `IpcServer.zig:311-324` | Files unchanged | n/a | closed |
| PA-I12 | fixed (incomplete) (1be609e642, T3026), unchanged | fixed: `pipe_stream.zig:249-282`. Left per call on purpose: `os/ipc_client.zig:189-195` (re-read), `ipc_pipe_io.zig:80-86`, `pipe_stream.zig:483-484` | Unchanged | computed: about 12 syscalls per IPC request, a handful per CLI process | closed; the residue was scoped out in the task and is not worth a task |
| PA-I13 | fixed (3e883d1651, T3027), unchanged | `LocalAgent.zig:93`, `:1431-1456`, `:615-631`, `:706` | File unchanged. Its remainder is PA-I33 | computed: average cold-start rounding 5 ms | closed |
| PA-I14 | fixed (incomplete) (a8108bd61b, T3028), unchanged | bounded: `server.zig:1822-1826`, `:1853-1859`, `:2656-2657`; `connection.zig:2104-2116`. Not bounded: `sendRepaint` `server.zig:959-962` (re-read) -> `sendDataFramed` `:970-982`, the control lane `:943-945` | Unchanged. The unbounded rest now has a task | inferred: at most one grid snapshot past the 4 MiB bound per attach; control frames without limit for a viewer that stopped reading (audit-8.md, M29) | T3028 closed; rest is **T4200** (todo P3, filed by audit-8 as PA-M29) |
| PA-I15 | fixed (0b1e8146f7, T3029), unchanged | `pty_holder_child.zig:521`, `:539-548` | File unchanged | quoted (T3029, inferred there): 50-65 MB per exited session, removed | closed |
| PA-I16 | fixed (32957e5357, T3030), unchanged | `pty_child.zig:1033` | File unchanged | computed: one handle per session | closed |
| PA-I17 | closed by decision (T3031, no code); audit-8's "wrong in part" stands | `terminal/PageList.zig:40`, `:47`; `grid_snapshot.zig:130`; `session.zig:1030-1039` | Files unchanged. Not re-opened: the preheat is 1 page on Windows and the 4 MiB ceiling is deliberate (T2901) | quoted (T3031): about 0.4 MB per session at first byte | closed |
| PA-I18 | fixed (d02c90a1e, T3018), unchanged | `pty_host_proto.zig:369-391` | File unchanged | n/a | closed |
| PA-I19 | fixed (incomplete), unchanged | `client_mux.zig:285`, `:364`; `agent/mux.zig:123-146` (`pumpInput`, re-read: a `protocol.Reader` plus a `wire` list per pump), `:150-188` | Agent mux still re-encodes inbound frames. Confidence medium on the cost | inferred | T3158 todo P2 |
| PA-I20 | fixed (incomplete), unchanged | attach ahead of a snapshot: `server.zig:1860-1867` (one frame under the lock, capped by room; re-read); no snapshot: `:1853-1859`; relaunch: `:2633-2657` (PA-I32) | As audit-8 left it | computed: up to min(gap, room) in one frame under the lock | T3165 still todo P2 (PA-I32 noted on it) |
| PA-I21 | fixed (incomplete), unchanged | `server.zig:2750-2784` (`catchUpLocked`, re-read), `:2791-2800`, `:934-940`; callers `:1858`, `:2657` | One pass still moves up to 4 MiB under the store lock | computed: 64 allocations and block copies per pass | T3148 todo P2 |
| PA-I22 | still open | `agent/main.zig:172`, `:189` (re-read: release builds take `std.heap.smp_allocator`) | Unchanged | quoted (audit-6.md): agent base 17.4 MB | T3244 todo P2 |
| PA-I23 | still open | `server.zig:2648` (`feedEmulator` of the whole replay, under the lock released at `:2658`; re-read) | Unchanged | computed (audit-4): up to about 100 ms per full ring | folded into T3165 |
| PA-I24 | still open | `proc.zig:1333`, `:1375-1376` (re-read), `:1403-1428`; `server.zig:233`, `:2775`, `:1863`, `:2637`; `foreground.zig:130` | Unchanged | inferred | T3315 todo P3 |
| PA-I25 | still open | `agent/agent_log.zig:83-142` (`:83-100` re-read); `src/agent_main.zig:19-25`; `server.zig:1889`; `pty_holder_child.zig:547`, `:960` | Unchanged | inferred: about ten syscalls per line | T3870 todo P3 |
| PA-I26 | still open | `server.zig:3149-3193`, `:3213-3216`, `:1142-1226`; `web_tunnel.zig:163-198`, `:435-484` | Unchanged | computed: about 5 MiB transient and four passes per 1 MiB piece | T3871 todo P3 |
| PA-I27 | still open | `web_tunnel.zig:152`, `:492-495` (re-read: a fresh `http.Client` per job) | Unchanged | inferred | T3872 todo P3 |
| PA-I28 | still open | `server.zig:1143` (`wire` list for the writer's life; re-read), `:1181`, `:1207` | Unchanged. Confidence medium on the typical size | computed, upper bound: 6 MiB or more per connection | T3873 todo P3 |
| PA-I29 | still open | `single_instance.zig:1058` (`beat_slice_ms = 1000`; re-read), `:1060-1074`; `session.zig:1933-1935` | Unchanged | quoted (audit-6.md): +0.9 wake-ups/s per agent daemon | T4133 todo P3 |
| PA-I30 | still open | `apprt/win32/agent_session_count.zig:116` (`std.Thread.spawn(.{}, worker, ...)`; re-read) | Unchanged | computed: 16 MB of commit for the life of each worker, only while Settings is open | T3075 todo P2 |
| PA-I31 | still open | `agent/holder_image.zig:142-161` (`:142-150` re-read), `:175-226`; called from `pty_holder_child.zig:948-955` | Unchanged | as audit-7: one image-sized read per agent start, one read plus write per update | T4189 todo P3; T4121 (disk half) todo |
| PA-I32 | still open | `agent/server.zig:2633-2641` (ring-sized scratch payload), `:2648` (fed to the emulator), `:2649` (freed), `:2656-2657` (`catchUpLocked` slices the same span again), unlock `:2658` (all re-read) | Unchanged. The comment at `:2636` ("Sliced straight into the DATA frame it goes out in") is stale since a8108bd61b: the buffer is freed at `:2649` and never queued | computed: one extra 2 MiB allocation and copy per relaunch of a full ring, plus up to 32 chunk allocations under the store lock | noted on T3165 (todo P2) |
| PA-I33 | still open | `apprt/win32/LocalAgent.zig:625` (`std.Thread.spawn(.{}, probeWorker, .{self})`; re-read); sibling `:288` | Unchanged | computed: a 16 MB stack commit for one `--version` process create, once per app start with persistence on | noted on T3075 (todo P2) |
| PA-I34 | still open | `agent/session.zig:1966-1969` (sweep snapshot via `sampleProcessTable`, `:2207-2216`), `:1975-1983`, `:2503` -> `foreground.zig:130` -> `proc.zig:1369` (all re-read) | Unchanged: the foreground refresh still takes its own table query on a tick whose sweep just took one | quoted and computed (audit-8): on the order of 1M cycles/s averaged, upper bound | **T4201** todo P3 |

## Review of the commits that touched the area

None did. `git diff --stat 5ff1a09fa7 f049aa58e2` lists no file under
`src/remote/`, `src/os/`, `src/cli/`, `src/apprt/ipc*`, `src/termio/`, and no
`Ipc*`, `ipc_*`, `LocalAgent`, `agent_session_count`, `SessionRoster` or
`App.zig` under `src/apprt/win32/`.

One commit outside the area sits next to an IPC path and was read for that
reason only:

### f92d7eb517 (T3066): one priority lock per key press

- `src/Surface.zig` gained `keyCallbackOpts` and takes the renderer lock with
  `lockPriority` in `keyCallback` and `encodeKey`; the win32 key path passes
  the Win32 Input Mode it already read.
- **Area-I relevance: none found.** `+send-keys` is dispatched from
  `IpcHandlers.zig:1247` (`verbs.sendKeys`), which is unchanged, and no IPC
  or agent file calls the changed functions differently. The change belongs
  to areas W and C.

## New findings

None. No area code changed since 5ff1a09fa7, so there is nothing a fix in
this range could have left behind or regressed here. The highest id stays
PA-I34.

## Outside the PA list

- **T3876 is not fixed.** `freeUnlinked` (`agent/session.zig:1521-1528`,
  re-read) still calls `self.liveCount()` (`:1305-1312`) with no lock held.
  The task is `todo` with no commits.
- No correctness defect was looked for; there was no diff to read.

## Checked and found clean

- **The area's file set against the range's diff:** no overlap, checked by
  path against the 19 changed source files.
- **Every re-read cite** matches audit-8's description at the same line
  number.
- **Audit-8's tracker corrections** are all on the tracker (T3165 note,
  T3075 note, T4201, T4200).

**Not covered:** `src/apprt/win32/sbs_*.zig`, the launcher and installer; the
`Window.zig`, `Surface.zig`, `ViewerPane.zig` / `viewer_*.zig`, `webview2*`,
`whats_new_notes.zig`, `harfbuzz.zig` and `Screen.zig` changes in this range
(areas W, V, R, C); `src/apprt/gtk/` and the macOS code paths of the shared
agent; and anything that needs a measurement to decide (the real cost of
PA-I31, PA-I32 and PA-I34, the power cost of PA-I29, the typical size of
PA-I28).

## Summary

Counts over the 34 existing ids (counted as `../audit-8.md` counts them:
"fixed" includes the incomplete ones, and PA-I17 is counted apart):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| I: IPC and the agent | 20 | 8 (I05, I06, I08, I12, I14, I19, I20, I21) | 13 | none | 0 new (I17 in part, carried from audit-8, closed by decision) | 0 |

- **fixed since audit-8:** 0
- **fixed (all rounds):** 20, of which 12 complete (PA-I01, I02, I03, I04,
  I07, I09, I10, I11, I13, I15, I16, I18) and 8 incomplete (PA-I05, I06,
  I08, I12, I14, I19, I20, I21)
- **still open:** 13 (PA-I22, I23, I24, I25, I26, I27, I28, I29, I30, I31,
  and audit-8's three: I32, I33, I34)
- **changed:** 0
- **wrong:** 0 new. PA-I17 stays as audit-8 left it (wrong in part, closed
  by decision, T3031)
- **new:** 0

Regressions from a fix commit this round: none (no area fix landed).
PA-I32 (from T3028), PA-I33 (from T3027), PA-I29 (from T2916) and PA-I22
(from T3017) are still open.

Tracker corrections this implies: none required. One optional tidy-up for
whoever takes T3165: the comment at `agent/server.zig:2636` describes the
pre-T3028 behaviour.

Open P0/P1 in the area: none. The highest open items are P2: PA-I22
(T3244), the PA-I05 / I06 / I20 / I21 / I23 / I32 remainders (T3165, T3166,
T3148), the PA-I08 remainder (T3167), the PA-I19 remainder (T3158), and
PA-I30 / PA-I33 through T3075.
