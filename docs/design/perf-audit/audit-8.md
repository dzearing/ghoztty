# Audit-8: the seventh Windows performance re-audit (T4194)

- **Date:** 2026-12-08
- **Umbrella:** T2957
- **Commit measured and audited:** 5ff1a09fa7 (both builds rebuilt at HEAD)
- **Trigger:** the count. 10 of audit-7's 110 open PA tasks had closed by
  2026-12-08 (T3012, T3023, T3024, T3026-T3031, T3047), six days before the
  date (2026-12-14).
- **Baseline:** [`baseline-8.json`](baseline-8.json), compared with
  [`baseline-7.json`](baseline-7.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4202 (audit-9). It is due **2026-12-15**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-7 file. The owning turn checked every new finding
by reading the cited lines at HEAD before filing it. Findings that two areas
reported for the same lines were filed once. Each area's detail is in
`audit-8/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 14 | R09 | 18 | R10, R13, R18, R25 (as audit-7) | 0 | 0 | [R-findings.md](audit-8/R-findings.md) |
| W: the win32 frontend | 17 | W01, W03, W08, W10, W14 | 14 | none | 0 | 0 | [W-findings.md](audit-8/W-findings.md) |
| M: memory and leaks | 13 | M09 | 15 | none | 0 | M29 (= I14 rest) | [M-findings.md](audit-8/M-findings.md) |
| I: IPC and the agent | 20 | I05, I06, I08, I12, I14, I19, I20, I21 | 10 | I14 (smaller), I20 | I17 (in part) | I32, I33, I34 | [I-findings.md](audit-8/I-findings.md) |
| V: viewer panes | 17 | V12, V14, V15 | 24 | none | V02, V10 | V44, V45 | [V-findings.md](audit-8/V-findings.md) |
| C: shared Zig core | 11 | C15 | 16 | none | 0 | 0 | [C-findings.md](audit-8/C-findings.md) |

**Fixed since audit-7: nine items** (two of them incomplete), plus one
closed by decision. For the first time since audit-4 most of the week's
closes are area I.

| PA | Task | Fixed by | What |
|---|---|---|---|
| M12 | T3012 | ec009ebdba | `Window.dismissDialogs` runs on every teardown path, including `closeNow` and `onDestroy` |
| I09 | T3023 | bea77bb091 | one process-table query per foreground refresh instead of one walk per session |
| I10 | T3024 | ea2d5023b6 | a held `+new-window` / `+split` reply sleeps on a futex signal instead of a 15 ms GUI poll (up to 200 checks -> 1-2) |
| I12 (incomplete) | T3026 | 1be609e642 | the agent and holder links reuse their overlapped events; three per-call sites stay on purpose |
| I13 | T3027 | 3e883d1651 | the agent `--version` probe moved off the GUI thread (its worker is a default-stack spawn: I33) |
| I14 (incomplete) | T3028 | a8108bd61b | ring output to the agent's outbound queue is bounded; repaint and control frames are not (M29 = T4200) |
| I15 | T3029 | 0b1e8146f7 | an exited session shell no longer leaves its holder and console host running until the pane closes (50-65 MB per exited session) |
| I16 | T3030 | 32957e5357 | a closed session no longer leaves its shell's process handle open (`pty_child.zig:1033`) |
| I17 (wrong in part) | T3031 | none | closed by decision: the "4-page preheat" was already 1 page on Windows since T3003 |
| V15 (incomplete) | T3047 | 4d3c4b7b85 | a viewer pane loads only the vendor libraries its content needs (279 KB); the per-request disk read, the always-loaded `diff.js`/`image.js` and the Mac half remain (T4199, T3057) |

**Judged wrong:** V02 and V10, unchanged since audit-4; I17 in part (above).

## Baseline-8 against baseline-7

`perf-baseline.ps1 -Compare baseline-7.json,baseline-8.json`: **12 of 686
metrics are out of tolerance.** **The display was off again** (busy fps 3.1
in both builds, as in baseline-7), so the busy and resize rows are comparable
with baseline-7 (both off) but still not with baseline-6. T4195 (the method
records the display state) and T4196 (a lit-display busy run) remain open.

| Metric (release unless noted) | Baseline-7 | Baseline-8 | Reading |
|---|---|---|---|
| **cycle: committed stack after closing 10 panes** | debug 46.0, release 51.4 MB | **debug 64.2, release 59.4 MB** | **worse, same thread counts** (debug 126 = 126). Some thread now commits a deeper stack. Not attributed: T4203 (P3) reruns it against 12df5318b0 and bisects |
| cycle: settled region private MB | 3.7 | 24.5 | **a draw, not a leak**: the closed-idle level is 318.0 vs 308.6 MB (inside tolerance); the settle-start reading was lower (293.5 vs 304.9) |
| **viewer: app private MB left after closing** | 22.3 | **29.2** | out, but the number swings: 19.3, 28.1, 22.3, 29.2 over baselines 5-8. T3047 is the only viewer change in the range. Noted on T4179 |
| viewer open: app CPU % | 0.44 | 0.99 | noise (baseline-6 read 1.02) |
| debug idle user CPU % | 0.13 | 0.39 | clock ticks; debug `cpu_cycle_pct` 0.73 -> 0.68 is within tolerance |
| debug resize GPU peak % | 6.69 | 0.54 | display off |
| idle `cpu_cycle_pct`, agent idle CPU | 0.79; 0.16 | 0.77; 0.21 (debug) | unchanged |
| busy: wall s, fps | 21.56 / 3.1 | 22.40 / 3.1 | unchanged, display off in both |
| cycle: second-cycle private leak MB | 30.6 | 27.4 | unchanged |

**One task is filed from this baseline** (T4203, the stack growth). No row
points at a fix in the range as a regression with a user-visible size.

## What changed in the tracker

**New tasks.** Each has a dep on T4194 and is added to T2957's deps.

| PA | Task | Pri | Where (HEAD) | What |
|---|---|---|---|---|
| V44, V45, V15 rest | T4199 | P3 | `src/viewer/assets.js:54-70`; `viewer.js:17-29`, `:65-66`; `diff.js:136`, `:306-307`; `ViewerPane.zig:4149-4154`, `:4209-4213` | a markdown pane's first render blocks on its libraries one synchronous fetch at a time (three, four with a code block), where they used to load in parallel; a group that fails to fetch is fetched again on every call (failure path only). From 4d3c4b7b85 (T3047) |
| M29 = I14 rest | T4200 | P3 | `src/remote/agent/server.zig:889-911`, `:943-945`, `:959-962`, `:1897`, `:2864` | the outbound bound counts DATA bytes only, so grid snapshots and control frames (the metrics sample) queue without limit for a viewer that stopped reading. Left by a8108bd61b (T3028) |
| I34 | T4201 | P3 | `src/remote/agent/session.zig:2207-2215`, `:2503`; `foreground.zig:128-133` | a reaper tick that sweeps vanished children and refreshes foreground processes walks the whole process table twice (one extra `NtQuerySystemInformation` and 512 KiB+ allocation per 10 s). Left by bea77bb091 (T3023) |

**Folded into existing tasks (notes added):**

- I32 on T3165: a relaunch copies the replayed ring twice (a ring-sized
  scratch payload for the emulator, then `catchUpLocked` re-slices it), and
  the up-to-32 chunk copies now run under the store lock
  (`server.zig:2633-2656`, from a8108bd61b)
- I33 = W01's remainder on T3075: the version-probe worker at
  `LocalAgent.zig:625` (3e883d1651) is one more default-stack spawn, 41 sites
  in 28 files

**Not filed:** W's note that `LocalAgent.zig:93` drops the spawn poll from
100 ms to 10 ms is bounded to one 2 s deadline per spawn. PA-W08's remainder
(the 50 ms timer over a viewer pane) is still the one item without a task.

**Where the new findings come from.** As in audits 6 and 7, every new
finding is a remainder of the week's own fixes: T3047's lazy loading (V44,
V45), T3028's bounded queue (M29, I32), T3023's single query (I34) and
T3027's probe worker (I33). None undoes its fix's gain. No area found a new
cost in the renderer, the frontend's paint paths or the shared core: R, W
and C report nothing new, and the R and C hot paths have an empty diff.

## Umbrella close condition

**Not met.** T2984 (the Mac half of audit-1's renderer fixes,
`seat: mac`) is still open at P1, and the busy and resize phases have no
valid measurement for a second round (T4196). No area auditor found an open
P0 or P1 PA item on the Windows side; every new item is P3.

## Open PA tasks (the audit-9 count starts here)

T2984, T3048-T3050, T3053-T3056, T3065-T3067, T3069, T3075, T3090-T3092,
T3096-T3100, T3110, T3117, T3141-T3150, T3152, T3153, T3165-T3167, T3219,
T3228, T3244, T3250, T3298-T3308, T3310-T3315, T3862-T3875, T4064-T4066,
T4123-T4136, T4186-T4193, T4199-T4201, T4203, plus the baseline tasks T4195 and
T4196 (104 tasks). Audit-9 (T4202) is due once 10 of these are done, or on
2026-12-15.
