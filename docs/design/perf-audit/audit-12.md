# Audit-12: the eleventh Windows performance re-audit (T4259)

- **Date:** 2026-12-14
- **Umbrella:** T2957
- **Commit audited and measured:** b48f1993f2 (both builds rebuilt at HEAD).
- **Trigger:** the count. 10 of audit-11's 94 open PA tasks had closed by
  15:00 on 2026-12-14 (T3150, T3152, T3153, T3165-T3167, T3219, T3228,
  T3298, T3302). That was three days before the date (2026-12-17). The range
  8d6825ed75..b48f1993f2 is 259 commits and 75 source files.
- **Baseline:** [`baseline-12.json`](baseline-12.json), compared with
  [`baseline-11.json`](baseline-11.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4356 (audit-13). It is due **2026-12-21**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-11 file. The owning turn checked every new finding
by reading the cited lines at HEAD before filing it. Findings that two areas
reported for the same lines were filed once. Each area's detail is in
`audit-12/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 20 | R09, R10 | 18 | R13, R20, R25, R30 | 0 | R43, R44 | [R-findings.md](audit-12/R-findings.md) |
| W: the win32 frontend | 19 | W08, W10, W14 | 17 | W08, W10, W14 (all larger) | 0 | W37 (= R44), W38 | [W-findings.md](audit-12/W-findings.md) |
| M: memory and leaks | 17 | M09, M13 | 13 | none | M14 (carried) | M34 (= I38), M35 (= R43), M36 | [M-findings.md](audit-12/M-findings.md) |
| I: IPC and the agent | 22 | I05, I12, I14, I20 | 14 | I05, I12 (both smaller) | I17 (carried) | I38, I39 | [I-findings.md](audit-12/I-findings.md) |
| V: viewer panes | 28 | V12, V15, V18, V21, V24 | 16 | V39, V40, V41, V43 (now on by default) | V02, V10 (carried) | V51 | [V-findings.md](audit-12/V-findings.md) |
| C: shared Zig core | 21 | C11, C12, C14, C18 | 11 | C20 (closed by decision, carried) | 0 | C35 | [C-findings.md](audit-12/C-findings.md) |

**Fixed since audit-11: eight items.** Five closed outright and three moved
from fixed-incomplete to complete.

| PA | Task | Fixed by | What |
|---|---|---|---|
| R23, C24 | T3298 | 0c8c9ee8ec | a hidden or pace-held pane is no longer woken once per output batch (**but see PA-C35**) |
| C22 | T3302 | c7898d0324 | the baseline measures busy output on the default agent path too |
| C15 (rest) | T3228 | e7edde8cb2 | an agent-held pane drains a backed-up ring in up to 4 KiB bites |
| M17 | T3150 | 5ea62d900e | focus moves between panes no longer free and re-allocate the glow buffer |
| I06 (rest) | T3166 | c7f669de8d | saving one session's reboot history no longer stalls the others' output |
| I08 (rest) | T3167 | 8b98f0d037 | opening a relay window no longer waits on a sign-in renew |
| I19 (rest) | T3158 | 69b74ae581 | a big paste's memory is given back once delivered (the second parse is kept by decision) |

I05 is smaller but not closed: 0cde7481bb (T3165) moved the ATTACH snapshot
serialize off the store lock, and PA-I39 is what it left.

**Changed:** 94d7e0508e (T4081) made the composition-hosted viewer page the
default, so V39, V40, V41 and V43, which were knob-gated, are now on every
viewer's path. T4135 is still titled for the knob becoming the default and
should be retitled and raised. The pane header (T4273, on by default) makes
W08, W10 and W14 larger: the grab-handle poll runs for a suppressed handle,
the grid heap build runs on every mouse move, and the header painters create
GDI objects per paint.

## The regression: PA-C35 (T4349, P0)

Area C found, and the owning turn confirmed by reading every step, that
0c8c9ee8ec (T3298) broke an invariant the renderer mailbox relied on. Area R
traced the same commit for lost frames and found none. That is right, but it
did not look at the mailbox.

- `Termio.processOutputLocked` (`src/termio/Termio.zig:1230`) pushes
  `.reset_cursor_blink` to the 64-slot renderer mailbox every 500 ms of
  output, `.instant`, with no notify.
- Before T3298, every output batch's wakeup drained it. Since then, a
  hidden pane's output never wakes its renderer, and a hidden, unfocused
  pane has no cursor, pace or draw timer, so nothing drains it. It is full
  after about 32 s of output.
- Then the next `.forever` push blocks with nobody to wake the consumer.
  `Surface.occlusionCallback` and `paceCallback` (`src/Surface.zig:4882`,
  `:4895`) push before they `queueRender`, on the GUI thread. **Showing a
  pane that printed for half a minute while hidden can freeze the window.**
  The termio thread's resize pushes are `.forever` too.
  `stream_handler.rendererMessageWriter` already does the safe thing
  (instant, then notify, then forever).

It has not shipped: the last release predates 0c8c9ee8ec, and today's
publish has already run. T4349 is P0, so the next turn takes it first.
T3298's `hidden-wake.ps1` hides the pane for only a few seconds, which is
why it could not catch this. The Mac shares the renderer code.

## New findings

Every one was read at HEAD by the owning turn before it was filed.

| PA | Task | Priority | What |
|---|---|---|---|
| C35 | T4349 | P0 | above |
| I38 = M34 | T4350 | P2 | since T3152 every CLI request spawns and detaches a fresh thread (`IpcServer.zig:534`); by T2644's figure ~64 KB stranded per thread on NVIDIA (inferred) |
| R44 = W37 | T4353 | P2 | a spinning title or banner set repaints every pane header, up to 4/s per window, also while hidden or display-asleep (`Window.zig:23260-23266`) |
| I39 | T4351 | P3 | ATTACH still copies its whole snapshot into a second buffer under the store lock (left by T3165) |
| V51 | T4352 | P3 | every favicon change is fetched and GDI+-decoded on the GUI thread, hidden panes included, unthrottled (T4275) |
| W38 | T4354 | P3 | each header paint reads `USERPROFILE` from the environment and measures every pane tab with a fresh DC |
| M36 | T4355 | P3 | under the opt-in window presenter, each parked workspace keeps a live presenter (T3195) |
| R43 = M35 | T4221 (note) | P2 there | a pane tab behind another (T4303) is hidden without the hidden release and keeps two place-sized swap-chain buffers (~9.6 MB at 1400x900, ~66 MB at 4K, computed); folded into T4221, which owns that release |

All new tasks depend on T4259 and are in T2957's deps, with T4356, T4263
and T4264.

## Task hygiene the auditors reported

- T3274 is `done` with `commits: []`, but f039770139 carries it. T2990 still
  lists `"pending"`. T2516 is `todo`, but 21c247c00a carries a fix.
- T3244 (PA-I22/M21) and T3250 are `blocked` on C: free space (T4341),
  which is a box state.
- PA-I20's attach-replay half has no open owner after T3165. T4263 owns
  only the relaunch half.
- T3299 (PA-R24) and T4123 carry stale titles and cites. Line cites in most
  open PA tasks have moved (`Window.zig` by up to +2390 and `ViewerPane.zig`
  by up to +247). The area files list the current lines.
- T3298 left two stale comments in `wake_coalesce.zig`. T4349 is asked to
  correct them with its fix.

## The baseline

`perf-baseline.ps1 -Out baseline-12.json` finished at 16:14, both builds at
b48f1993f2, with the display on. It **exited 1**: in both builds the second
of three busy runs on the session-agent path never finished its output
within 600 s (below). A second run started at 16:10 by mistake, overlapping
this one's last four minutes (the Release viewer and agent phases). The
system then killed it for low memory in its Release cycle phase, so it
recorded nothing. `-Compare` against baseline-11: **73 of 784 metrics out
of tolerance**. Most of them come from changes to the measurement, not to
the app.

| Metric | baseline-11 | baseline-12 | Reading |
|---|---|---|---|
| release.busy.cpu_s (median) | 12.77 | 9.09 | back to baseline-10's level (runs 8.48, 9.42, 9.09; spread 10%). See T4260 |
| release.idle.mcycles_per_s | 23.4 | 14.5 | better. Idle CPU % is not judged across sessions (T3242) |
| idle / cycle / viewer threads | 90-102 | 75-86 | 15 fewer threads in both builds |
| cycle USER objects, stack MB | 104-107 / 59-63 | 87-94 / 44-48 | fewer in both builds |
| viewer.open.webview private / CPU | 236-245 MB / 0.5-0.8% | 1147-1157 MB / 47-59% | **measurement change**: 5fa48ba617 (T3174, 13:33 the day baseline-11 ran) added a heavy live page to the viewer phase |
| viewer.hidden.webview private / CPU | 211-216 MB / 0.4-0.7% | 482-491 MB / 2.1-2.7% | the same heavy page, hidden |
| release.viewer...viewer_leak.private_mb | 19.3 | 28.8 | worse by 9.5 MB. The viewer phase gained the writer, restore, large-patch and card-slide steps since baseline-11 (T3198, T3173, T3217, T3219). Not comparable until baseline-13 |
| agent.base.child_procs / child_private_mb | 3 / 14.3-19.7 | 6 / 26.7-40.8 | fits the stalled busy-agent run leaving its sessions behind (T4358) |
| anim.regions.warm_round.private_total_mb | 55-56 | 31-34 | **not a gain**: the grab-handle drag never ran (below) |

**Busy output on the agent path stalled.** `busy_agent` is new since T3302
(c7898d0324), so it has no earlier reading. Run 2 of 3 hung for the full
600 s in Debug and in Release. Runs 1 and 3 finished (Release run 1: 6.2 s
of CPU over 26.3 s). The resize half of the run sends renderer messages that
wait for space, which is the shape of PA-C35 (T4349, P0). **T4358 (P1)**
re-runs it after T4349 lands and finds the real cause if it still stalls.

**The animation phase's drag no longer runs.** Every round of both builds
reads `ghost=false` and `anim.not_run` lists all five rounds. In
baseline-11, every round read `ghost=true`. Hero mode and stack fold and
unfold still ran. The likely cause is the pane header band added by
842fe0eb92 (T4273), which now sits where the harness grabs. **T4357 (P2)**
fixes the harness, or files a product fix if the drag itself broke.

The two drops in viewer and anim memory are measurement artifacts, so none
of the "better" memory rows above is counted as a win this round. The
thread and USER-object drops are real: they are the same in both builds and
in every phase that counts them.

## Open PA tasks (audit-13's requeue list)

T2984, T3244, T3250, T3299-T3301, T3303-T3308, T3310-T3315, T3862-T3875,
T4064-T4066, T4123-T4136, T4186-T4193, T4199-T4201, T4203, T4207,
T4211-T4217, T4221, T4231-T4237, T4252-T4258, T4263, T4264, T4349-T4355,
T4357, T4358 (95 tasks). T4356 re-queues itself when 10 of them close, or on 2026-12-21.
