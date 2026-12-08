# Audit-9: the eighth Windows performance re-audit (T4202)

- **Date:** 2026-12-08
- **Umbrella:** T2957
- **Commit measured and audited:** f049aa58e2 (both builds rebuilt at HEAD)
- **Trigger:** the count. 10 of audit-8's 104 open PA tasks had closed by
  09:48 on 2026-12-08 (T3048-T3050, T3053-T3056, T3065-T3067), seven days
  before the date (2026-12-15). The range is 31 commits, eleven of them code.
- **Baseline:** [`baseline-9.json`](baseline-9.json), compared with
  [`baseline-8.json`](baseline-8.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4218 (audit-10). It is due **2026-12-15**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-8 file. The owning turn checked every new finding
by reading the cited lines at HEAD before filing it. Findings that two or
more areas reported for the same lines were filed once. Each area's detail is
in `audit-9/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 14 | R09 | 18 | R10, R13, R18, R25 (as audit-8) | 0 | R37 (= C28) | [R-findings.md](audit-9/R-findings.md) |
| W: the win32 frontend | 17 | W01, W03, W08, W10, W14 | 14 | none | 0 | W32 (= C28) | [W-findings.md](audit-9/W-findings.md) |
| M: memory and leaks | 12 | M09 | 16 | none | 0 | M30 | [M-findings.md](audit-9/M-findings.md) |
| I: IPC and the agent | 20 | I05, I06, I08, I12, I14, I19, I20, I21 | 13 | none | I17 (in part, carried) | 0 | [I-findings.md](audit-9/I-findings.md) |
| V: viewer panes | 25 | V12, V14, V15, V18, V21, V24 | 18 | none | V02, V10 | V46, V47 | [V-findings.md](audit-9/V-findings.md) |
| C: shared Zig core | 15 | C11, C12, C14, C15 | 12 | none | 0 | C28, C29 | [C-findings.md](audit-9/C-findings.md) |

(M's fixed count reads 12 where audit-8 printed 13: the M auditor recounted
the ids and found no M id closed or reopened in the range; the difference is
audit-8's arithmetic, not a change.)

**Fixed since audit-8: twelve items** (six of them incomplete). The whole
week's closes were areas V and C; R, W, M and I closed nothing.

| PA | Task | Fixed by | What |
|---|---|---|---|
| V16 | T3048 | f430c25f6c | a live diff pane's refresh no longer copies its whole file list on the window thread |
| V17, V30 | T3049 | 1df5854c1e | a hidden working-tree diff pane stops waking the app every 2 s; a crashed one stops running git |
| V18 (incomplete) | T3050 | beccd4da37 | hero mode no longer re-decodes an unchanged viewer capture (about 12 decodes per idle 12 s -> 0); the settle reset and the GUI-thread decode of a changing page remain (T4217) |
| V21 (incomplete) | T3053 | 4c62a0cea3 | a file-list width drag no longer re-measures every row (6,120 measures per move at 2,040 rows -> 0); the contents backdrop re-render remains (T4207) |
| V22 | T3054 | c2beef6fe8 | the find card is built on first Ctrl+F (-7 USER, -3 GDI objects over 3 viewers) |
| V23 | T3055 | 24a791aeae | a viewer drops the old page's iframes on navigation and finds its bundled assets once |
| V24 (incomplete) | T3056 | 81aaf7dddc | What's New scrolling no longer re-reads and re-measures every note; off-screen bullets are still measured per step (on T4214) |
| C11 (incomplete) | T3065 | 2288f9c7c5 | an unchanged selection no longer rebuilds the screen per mouse move; the render is still queued (T4216) |
| C12 (incomplete) | T3066 | f92d7eb517 | a key press takes the renderer lock once in Win32 input mode; outside it, twice (T4212); one plain lock left in PA-C17's block (T3099) |
| C13 | T3067 | ff322a6524 | a shaping miss no longer takes the grid's exclusive lock |
| C14 (incomplete) | T3067 | ff322a6524 | a cached run skips HarfBuzz buffer setup; the per-cell font lookup remains (T4211) |

**Judged wrong:** V02 and V10, unchanged since audit-4; I17 in part (carried).

## Baseline-9 against baseline-8

`perf-baseline.ps1 -Compare baseline-8.json,baseline-9.json`: **26 of 686
metrics are out of tolerance, and almost all of them are the display.** This
baseline ran at 09:5x with the display **lit**, for the first time since
baseline-6: busy fps reads 119.4 in both builds, where baselines 7 and 8 read
3.1. So the busy and resize rows compare with **baseline-6**, not with 7 or
8, and against baseline-6 they are inside tolerance
(`-Compare baseline-6.json,baseline-9.json`, release rows below). This is
the lit-display busy run T4196 asked for (noted there; T4196 stays open for
its other question, whether the display-off CPU is its own defect); T4195 (the method records the
display state) is still open, since the state is read here from fps alone.

| Metric (release unless noted) | Baseline-6 (lit) | Baseline-8 (off) | Baseline-9 (lit) | Reading |
|---|---|---|---|---|
| busy: fps | 119.5 | 3.1 | 119.4 | display state, not code |
| busy: app CPU % | 42.6 | 210.6 | 37.3 | inside tolerance vs baseline-6; the display-off rows burn CPU, not the lit ones |
| busy: CPU s | 9.25 | 47.17 | 9.89 | as above |
| busy: wall s | 21.74 | 22.40 | 26.53 | inside tolerance both ways (+22% vs baseline-6, tolerance 30%); worth watching at audit-10 |
| busy: wakeups/s | 4,168 | 2,182 | 3,731 | display state |
| resize: app CPU % | 65.3 | 319.1 | 60.7 | inside tolerance vs baseline-6 |
| cycle: settled region private MB | | 24.5 | 0.5 | audit-8's draw, gone again (closed-idle total 582.3 -> 582.8) |
| cycle: committed stack after closing 10 panes | | 59.4 | 59.4 | unchanged since audit-8; T4203 still owns the 51.4 -> 59.4 step |
| viewer: app private MB left after closing | | 29.2 | 30.1 | within tolerance; still the swinging number noted on T4179 |
| agent idle CPU % | | 0.21 | 0.10 | better, inside noise of earlier rounds |
| idle kernel CPU % | | 0.31 | 0.49 | out by 0.02 over its band; `cpu_cycle_pct` 0.77 -> 0.81 is inside tolerance |
| debug cycle: idle-region private MB | | -39.9 | 0.0 | the debug settle draw, as in audit-8's release row |
| debug viewer open: app wakeups/s | | 166 | 280 | display lit (the page paints) |

**Nothing is filed from this baseline.** No row moves out of tolerance
against the last comparable (lit) run, and the range's fixes are in paths the
baseline does not isolate (selection drag, key lock, shaping misses, viewer
chrome).

## What changed in the tracker

**New tasks.** Each has a dep on T4202 and is added to T2957's deps
(together with T4207 and T4211, filed this week by T3053 and T3067).

| PA | Task | Pri | Where (HEAD) | What |
|---|---|---|---|---|
| V46 | T4215 | P2 | `ViewerPane.zig:5100-5107`; `Window.zig:9183-9225` | a hero-mode capture that hashes the same as the held picture returns without posting `WM_APP_HERO_SNAP`, so a drag ghost or fold waiting on that capture is not answered from it. A regression of beccd4da37 (T3050); medium confidence, so the task first checks for a fallback that ends the wait |
| C28 = W32 = R37 | T4212 | P3 | `win32/Surface.zig:6398`, `:6522`; `Surface.zig:4561-4566` | outside Win32 input mode the key-mode snapshot is discarded and `encodeKey` takes the priority lock again: 3 lock cycles per key where 2 suffice (4 before T3066). Three areas reported the same lines |
| C29 | T4213 | P3 | `font/shaper/harfbuzz.zig:320-323`; `font/face/freetype.zig:321-323` | concurrent shaping misses on one face serialize on its FreeType mutex (much smaller than the old exclusive grid lock). The task also confirms that `glyphIndex` without the mutex is safe beside a shape |
| M30, V47, V24 rest | T4214 | P3 | `win32/whats_new_notes.zig:130`, `:168-171`, `:418-452`, `:513-535`, `:683-724` | the What's New wrap cache keeps one layout set per width during a live resize (cap 4,096) and its arena keeps the peak until the window closes (computed 10-30 MB, unmeasured); off-screen bullets and headings are still measured per scroll step. From 81aaf7dddc (T3056) |
| C11 rest | T4216 | P3 | `Surface.zig:6355` | a drag move that leaves the selection unchanged still queues a render |
| V18 rest | T4217 | P3 | `hero_snap_schedule.zig:141-145`; `ViewerPane.zig` decode after `:5112` | any input in the hero window ends a tile's 10 s settle, and a changing page is still PNG-decoded on the window thread |

**Not filed:** PA-W08's remainder (the 50 ms timer over a viewer pane) is
still the one item without a task, as in audit-8. The I auditor's note that
the comment at `server.zig:2636` describes pre-T3028 behaviour is a comment
fix for whoever takes T3165 (PA-I32's site).

**Where the new findings come from.** As in audits 6 to 8, every new finding
is a remainder of the week's own fixes: T3050 (V46, V18 rest), T3056 (M30,
V47, V24 rest), T3066 (C28), T3067 (C29) and T3065 (C11 rest). Only V46 is a
regression rather than a remainder, and it is a missed notification on a
narrow path, not a cost. None undoes its fix's gain. I's code had an empty
diff; R and W found nothing new outside the shared key path.

## Umbrella close condition

**Not met.** T2984 (the Mac half of audit-1's renderer fixes,
`seat: mac`) is still open at P1, and the busy and resize phases still have
no lit-display measurement for a second round (T4196). No area auditor found
an open P0 or P1 PA item on the Windows side; the new items are one P2
(T4215) and five P3s.

## Open PA tasks (the audit-10 count starts here)

T2984, T3069, T3075, T3090-T3092, T3096-T3100, T3110, T3117, T3141-T3150,
T3152, T3153, T3165-T3167, T3219, T3228, T3244, T3250, T3298-T3308,
T3310-T3315, T3862-T3875, T4064-T4066, T4123-T4136, T4186-T4193,
T4199-T4201, T4203, T4207, T4211-T4217, plus the baseline tasks T4195 and
T4196 (100 tasks). Audit-10 (T4218) is due once 10 of these are done, or on
2026-12-15.
