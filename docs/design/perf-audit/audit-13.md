# Audit-13: the twelfth Windows performance re-audit (T4356)

- **Date:** 2026-12-21
- **Umbrella:** T2957
- **Commit audited:** 4f4797eecd. Both builds were rebuilt green at that
  commit (Debug `zig-out` and ReleaseFast `zig-out-release`).
- **Trigger:** the date, 2026-12-21. By then 6 of audit-12's 95 open PA
  tasks had closed (T3304, T3308, T3310, T3311, T4349, T4358). The range
  b48f1993f2..4f4797eecd is 393 commits and touches 132 source files. It
  includes the `Window.zig` and `App.zig` file splits.
- **Baseline:** measured a day late, by **T4530** on 2026-12-22 at
  06259abeac (see "The baseline" below). At 04:45 on 2026-12-21
  `perf-baseline.ps1` refused to run (exit 3) because the display was asleep.
  With the monitor asleep every present is occluded and the GL driver
  spin-waits, so CPU reads several times high (T3116).
- **Next re-audit:** T4531 (audit-14). It is due **2026-12-28**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-12 file. The owning turn checked the new findings
by reading the cited lines at HEAD before filing them. Findings that two or
three areas reported for the same lines were filed once. Each area's detail
is in `audit-13/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 21 | R09, R10 | 17 | R13, R20, R24 (smaller), R25, R28, R30 | 0 | R45, R46 (= M37), R47 | [R-findings.md](audit-13/R-findings.md) |
| W: the win32 frontend | 20 | W08, W10, W14, W20 | 18 | W33 (larger), W37 (smaller), W14, W10 (count corrected) | 0 | W39, W40 (= R47), W41 (= M37) | [W-findings.md](audit-13/W-findings.md) |
| M: memory and leaks | 18 | M09, M13 | 14 | M23 (larger) | M14 (carried) | M37, M38 | [M-findings.md](audit-13/M-findings.md) |
| I: IPC and the agent | 22 | I05, I12, I14, I20 | 16 | none | I17 (closed by decision, carried) | I40 | [I-findings.md](audit-13/I-findings.md) |
| V: viewer panes | 30 | V12, V15, V18, V21, V24 | 18 | V48 (larger) | V02, V10 (carried) | V52, V53 | [V-findings.md](audit-13/V-findings.md) |
| C: shared Zig core | 22 | C11, C12, C14, C18 | 11 | C20 (closed by decision, carried) | 0 | C36 | [C-findings.md](audit-13/C-findings.md) |

## Fixed since audit-12

| PA | Task | Fixed by | What |
|---|---|---|---|
| C35 | T4349 | e48b45e551 | audit-12's P0. A hidden pane can no longer fill the renderer mailbox and freeze the window. The C auditor checked every `.forever` producer and found the fix holds |
| R32 | T4506 | 98a7284c34 | the pooled-device open that used to be refused now works. T4127 is still `todo` |
| M18 | T3308 | 52fc543c51 | |
| M20, V32 | T3310 | 9bd82b5dfa | a viewer's glass buffer shrinks when the pane does |
| M26 | T4425, T4368 | 2a6024b038, ac597a0ad9 | T4126 is still `todo` |
| V31 | T3311 | 425e1efb46 | |
| W20 (in part) | T3304 | 1d44b1b1ae | the rest of W20 is T4361 and T4362 |

## Regressions

- **None at P0, and nothing that freezes.**
- **PA-M37 (T4522, P2).** This is a retained-memory regression from
  54914474b6 (T4366). Every glass terminal pane, which is the default look,
  keeps a grow-only buffer the size of the pane plus a quarter. It is
  allocated on the pane's first erase and freed only when the pane closes:
  6.3 MB at 1400x900 and about 41 MB at 4K (computed). It is the same shape
  that T3310 removed from viewers during this range. Three areas reported it
  (M37 = R46 = W41). The owning turn read `Surface.zig:503`, `:6160-6165`
  and `:1628`.
- **PA-M23 grew (T3864, raised to P2).** T4506 caps each pooled D3D11 device
  at 5 panes, down from 15, and devices are still never released. The same
  peak pane count therefore keeps three times as many devices.
- **PA-V48 / PA-W33 grew (T4389, P1, already filed).** a1c8d94ef0 (T4229)
  narrowed the grow-latch release band, so more grow steps spin the GUI
  thread: 22.3 ms rose to 24.4-25.3 ms per viewer grow step (quoted). This
  was a deliberate trade for zero bad frames mid-drag.
- **PA-I40 (T4528, P3).** A small one, from T3360. See below.

## New findings

The owning turn read the cited lines at HEAD before filing each one.

| PA | Task | Priority | What |
|---|---|---|---|
| M37 = R46 = W41 | T4522 | P2 | above |
| R47 = W40 | T4523 | P3 | Every divider-drag move renders the gutter into a fresh buffer, then uploads and commits it, and also builds an extra grid (`window_divider_drag.zig:956-989`). On by default since 2026-12-18 |
| W39 | T4524 | P3 | Every blade fold or unfold step blocks the GUI thread in `waitCommit()` (`window_resize.zig:914`), now that the split grip hold is the default |
| V52 | T4525 | P3 | `glassBufLen` sizes a viewer's buffer to the whole pane even when an opaque page needs only the address band: 6.3 MB instead of about 0.3 MB (computed). Left over from T3310 |
| V53 | T4526 | P3 | With pane headers on, each band paint rebuilds the pane grid to re-seed the vacated-header record, which the elevated style never reads (`window_gutters_strips.zig:392`, `:437-459`) |
| M38 | T4527 | P3 | The sidebar symbol mask cache is `threadlocal`, so every thread carries about 33 KB of it: about 2.6 MB over 80 threads (computed) |
| I40 | T4528 | P3 | A dialed or relayed Windows machine reports a session exit about 0.5 s late, because only the 1 s reaper re-checks the ConPTY exit gate (`pty_child.zig:838-857`) |
| C36 | T4529 | P3 | With `GHOZTTY_RESIZE_STALE_DROP=1` (off by default), every resize restarts the renderer's 100 ms slot wait, so the total wait has no bound (`OpenGL.zig:1770-1778`) |
| R45 | T4353 (note) | P2 there | While a drag is in progress, the header drop slot's 16 ms clock repaints and uploads every pane header on each tick. T4353 already covers the per-header repaint, so the finding was folded into it |

All new tasks depend on T4356 and are in T2957's deps, along with T4530 and T4531.

## The special briefs

- **R, the pane header and drag undo audit-12 left unread.** The header
  drop slot is R45. `MoveUndo.zig` is clean. T4511's stale drop, which is
  off by default, costs one cached-bool test per frame (and C36 when on).
  T4520 has no code yet.
- **I, T4358's stall.** The restored-pane-reuse diagnosis holds in the
  code. One correction: busy_agent run 3 never ran. The harness throws on
  run 2 (`perf-baseline.ps1:2099`), and baseline-12.json holds only the
  error. A note was added to T4358.
- **V, T4135.** The task is untouched. It still has its old title, audit-6
  cites and no validation list, and V39, V40, V41 and V43 have sat on the
  default path for a second round. T4300, T4332 and T4345 add no per-step
  cost. T4295's only cost is V53.

## Task hygiene the auditors reported

- These tasks are done but list no commits: T3274 (carried), T3973, T4453,
  T4454 and T4455.
- These tasks are still open, have commits on the branch, and list no
  commits: T4389, T4511, T4420, T2516 and T4345.
- T4126 and T4127 read as fixed in the code but are still `todo`. Each has
  a note naming its fix, so the next turn can verify it and close it.
- T3244 and T3250 are blocked on C: free space, but C: had 99 GB free on
  2026-12-21.
- The `Window.zig`, `App.zig` and `PaneSidebar.zig` file splits killed every
  line cite to those files in open tasks. The R and W area files carry a
  relocation map.
- `src/apprt/win32/zig-out-perf/` is a git-ignored 225 MB build tree inside
  `src/`.

## The baseline

Measured by T4530 on 2026-12-22 at **06259abeac**, with the display lit at the
start and the end. Both builds were rebuilt green at that commit. The
measurement is `baseline-13.json`, compared against `baseline-12.json`
(b48f1993f2, 2026-12-14):

```
powershell -NoProfile -File scripts\perf-baseline.ps1 -Compare docs\design\perf-audit\baseline-12.json,docs\design\perf-audit\baseline-13.json
```

**60 of 889 metrics are OUT of tolerance.** Twelve idle-CPU rows were not
scored, because the two documents are 188 hours apart and neither has a
reference arm (T3242). The rows that matter:

- **busy_agent finishes now (T4358).** Baseline-12 holds only an error
  (run 2 never finished within 600 s). Here all three runs of both builds
  complete. Release median is 10.75 s CPU and 26.05 s wall, with an 8.3%
  spread. That is level with the persistence-off path (10.73 s). There is no
  earlier number to score it against, so the compare names it `BUSY PATH`
  rather than OUT.
- **Closing panes leaves more behind (PA-M23, T3864).** This is the
  cycle phase's whole OUT block, and it is the same in both builds. After 10
  panes over 3 tabs close, the app keeps +23 threads (112 -> 135),
  +127 handles (1,212 -> 1,339) and +10 MB heap (24.1 -> 34.1 MB) more than
  baseline-12. Release also keeps +24 MB of dedicated GPU memory
  (116.8 -> 141.0 MB). The residue census names the threads: +23
  `nvwgf2umx.dll` threads, the NVIDIA D3D11 driver, which baseline-12 did
  not have. That is one more pooled D3D11 device that is never released.
  T4506's 5-pane cap means 10 panes need two devices where they used to need
  one. It is measured here for the first time and noted on T3864.
- **viewer_leak (comparable this round).** Both documents carry the new
  steps. What a viewer leaves after it closes fell: Debug 30.4 -> 24.0 MB
  private, with the attributed private read/write regions 22.0 -> 16.8 MB.
  Release is within tolerance. The hidden-writer app CPU rose in Debug
  (0.36% -> 0.99%) and is level in Release (0.99%, +0.16 over a quiet hidden
  viewer).
- **The anim drag (T4357) still never runs.** Every round of both builds
  reads `ghost=false`, the same as baseline-12. The hero and fold steps ran
  and are within tolerance, at 3.1 MB per round in Release. The drag ghost has
  no measurement in either document, so T4357 stays open as it was.
- **The agent got lighter.** At its base, the agent tree is 3 child
  processes instead of 6, and Release child private bytes went from 40.8 to
  20.3 MB. The idle wakeup cycles it is charged rose (4.58 -> 6.35 Mcycles/s
  Release), which is still small.
- **Resize wakeups are a Debug-only OUT** (2,695 -> 4,771 per second).
  Release is within tolerance (3,695 -> 3,866), so this is not filed.
- **Private bytes per glass pane (PA-M37, T4522)** has no row of its own in
  the harness. The cycle phase's settled private total fell
  (38.6 -> 24.7 MB Release), so the regression the code review found does
  not show up at the pane counts and sizes this harness uses.

Nothing here is a new defect. The cycle residue is T3864 being measured
for the first time, and the drag gap is T4357.

## Open PA tasks (audit-14's requeue list)

T2984, T3244, T3250, T3299-T3301, T3303, T3305-T3307, T3312-T3315,
T3862-T3875, T4064-T4066, T4123-T4136, T4186-T4193, T4199-T4201, T4203,
T4207, T4211-T4217, T4221, T4231-T4237, T4252-T4258, T4263, T4264,
T4350-T4355, T4357, T4522-T4529 (97 tasks). T4531 re-queues itself when 10
of them close, or on 2026-12-28.
