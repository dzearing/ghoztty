# Audit-6: the fifth Windows performance re-audit (T3877)

- **Date:** 2026-12-05
- **Umbrella:** T2957
- **Commit measured and audited:** 20800f5d47 (both builds rebuilt at HEAD)
- **Trigger:** both at once. 10 of audit-5's 107 open PA tasks had closed by
  2026-12-04 (T2977, T2978, T2980, T2981, T2982, T2991, T2992, T2993, T3010,
  T3309), and the date (2026-12-05) arrived the next day.
- **Baseline:** [`baseline-6.json`](baseline-6.json), compared with
  [`baseline-5.json`](baseline-5.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4138 (audit-7). It is due **2026-12-12**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-5 file. The owning turn checked the new findings
by reading the cited lines at HEAD before filing them. Findings that two
areas reported for the same lines were filed once. Each area's detail is in
`audit-6/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 14 | R09 | 11 | R10, R13, R18, R25 | 0 | R30-R34 | [R-findings.md](audit-6/R-findings.md) |
| W: the win32 frontend | 10 | W01, W03, W08 | 13 | W10, W20, W25 (all larger) | 0 | W27-W29 | [W-findings.md](audit-6/W-findings.md) |
| M: memory and leaks | 10 | M12 | 11 | M17, M18 (both smaller) | 0 | M24 (= R31), M25, M26 | [M-findings.md](audit-6/M-findings.md) |
| I: IPC and the agent | 14 | I05, I06, I08, I14, I19, I20, I21 | 14 | none | 0 | I29, I30 (folded) | [I-findings.md](audit-6/I-findings.md) |
| V: viewer panes | 16 | V12, V14 | 17 | V17, V22 (both smaller) | V02, V10 | V38-V41 | [V-findings.md](audit-6/V-findings.md) |
| C: shared Zig core | 11 | C15 | 14 | none | 0 | C26 | [C-findings.md](audit-6/C-findings.md) |

**Fixed since audit-5: fourteen items** (three of them incomplete or by
removal), against one the week before.

| PA | Task | Fixed by | What |
|---|---|---|---|
| R11 | T2977 | face99a07e | an unchanged frame returns before `present` on the composition path |
| R12, M10 | T2978, T3010 | 1915807420 | a grid resize keeps surviving rows; new rows start at 1x columns |
| R14 | T2980 | 1e1a8d5051 | `Pipeline.deinit` deletes its framebuffer and vertex array |
| R15 | T2981 | 69b5de77f6 | the pane pixel format carries no depth or stencil where the driver offers one |
| R16 | T2982 | d7f9df951c | `WM_SIZE` re-asks occlusion only for a held-hidden window |
| W07 | T2991 | f96c6723d6 | the visibility poll stops while hidden or all-minimized |
| W08 (incomplete) | T2992 | 98c45a3027 | the grab-handle poll stops over a still terminal; it still runs over a viewer |
| W09 | T2993 | 3a599e2ce9 | no registry read left on a chrome paint path |
| M19 | T3309 | f936f22e0f | the chrome host releases, commits, then drops its device |
| M12 (incomplete) | T3012 stays open | 4c41cac4b8 (T2816) | the drag thread is stopped on every path; the dialogs are not |
| V19, V20, V25 | T3051, T3052 closed; T3075 trimmed | acc2e9bdfa (T3962) | fixed by removal: the Windows feedback composer is gone |

R13 (T2979) was closed after measurement: all three cuts slowed the glide UI
thread on this box, and T4067 looks for the coupling first. R03 (T2969) was
split into T4064-T4066.

**Judged wrong:** V02 and V10, unchanged since audit-4.

## Baseline-6 against baseline-5

`perf-baseline.ps1 -Compare baseline-5.json,baseline-6.json`: **55 of 686
metrics are out of tolerance.** The suspect Release phases (idle, busy,
cycle, viewer) were run a second time the same day
(`-Build Release -Phase idle,busy,cycle,viewer`). A row counts as a
regression only if both runs put it out of tolerance.

| Metric (release unless noted) | Baseline-5 | Baseline-6 (repeat) | Reading |
|---|---|---|---|
| **idle and cycle-start GPU dedicated MB** | 57.6 | **83.6** (83.6); debug the same | **worse, +26 MB from the first window: T4139** |
| **cycle: GPU dedicated MB after closing everything** | 107.4 | **161.2** (151.6); debug 152.2 | **worse, about +45-55 MB: T4139** |
| cycle: second-cycle GPU leak MB | 0.1 | 13.9 (1.3) | not repeated; noted |
| cycle: second-cycle private MB | 32.1 | 67.9 (28.4) | not repeated; noted |
| **viewer: app private MB left after closing** | 19.3 | **28.1** (30.0); debug 14.3 -> 28.9 | **worse, about +10 MB: T4140** |
| viewer open: growth vs warm base MB | 10.4 | 14.1 | within tolerance |
| viewer hidden: app CPU % | 1.43 | 0.78 | better (audit-5's "just past tolerance" did not return) |
| resize: app CPU % | 35.7 | 65.3 (52.9) | the second run was within tolerance; checked in T4139's A/B |
| idle `cpu_cycle_pct` | 0.79 | 0.73 (0.74) | unchanged (`cpu_pct` 0.60 -> 0.81/0.91 is a few clock ticks; README) |
| idle cycles and wakeups/s, **debug only** | 0.39 / 92 | 0.82 / 146 | worse in Debug only; release unchanged; noted, not filed |
| busy: app CPU s for 64 MB | 17.47 | 9.25 (8.06) | better; single-run busy CPU cannot carry the tolerance (T3886) |
| busy: wall s | 32.6 | 21.7 | better |
| busy: bytes per parse batch | 3,315 | 5,362 | larger batches, which is the direction PA-C03/C04 want |
| agent idle wakeups/s | 2.2 | 3.1 | within tolerance; the +0.9/s matches PA-I29's predicted cost (T4133) |
| agent idle cycles, base private MB | 0.17 / 17.4 | 0.17 / 17.4 | unchanged |

**Both regressions are filed as P1**, the same exception audit-4 and
audit-5 made to the audit's P0 rule: the controller put the single-window
port ahead of perf work. The GPU row moved by the same amount in both builds
and both runs. It appeared together with the two default flips since
baseline-5, 5b90c1d9e7 (T3954, compositor chrome) and b7d263be27 (T4015,
pane composition tree), so T4139's first step is a same-day A/B with each
flip's opt-out knob. PA-W29, PA-M25 and PA-R31 are the candidate parts. The
viewer leak has no single suspect, so T4140 starts with an `-Exe` bisect
(T3885 made `-Exe` work).

## What changed in the tracker

**Closed by this audit:** T3051 (PA-V19) and T3052 (PA-V20), against
acc2e9bdfa (T3962), which deleted the code both cited.

**Raised:** T3867 (PA-W25) P3 -> P2. Since 5b90c1d9e7 (T3954) the
compositor chrome host is the default, so its busy-light buffers are on
every window's default path. Audit-5 said that change would make it P2.

**New tasks.** Each has a dep on T3877, and the PA ones are added to
T2957's deps.

| PA | Task | Pri | Where (HEAD) | What |
|---|---|---|---|---|
| R30 | T4123 | P2 | `Thread.zig:702-715`; `OpenGL.zig:1952-1956`; `gl_comp_present.zig:1123-1131` | an idle pane's trim frame is now a skipped repeat, so its swap chain never shrinks after a resize (about 55 MB per pane after 4K -> 1280x800; from face99a07e, T2977) |
| R31 + M24 | T4124 | P2 | `OpenGL.zig:2149-2218`, `:2295-2304` | the thumbnail renderbuffer and pixel-pack buffer are freed only at pane close (2 x w x h x 4 per pane after any glide; the pack buffer from 0365df128f, T2930) |
| W29 | T4125 | P2 | `chrome_comp.zig:1454-1482` | each window holds a window-sized composition desk surface beside its CPU canvas, never released while hidden (8.3 MB at 1080p, 33 MB at 4K; default since T3954). Measure first |
| M26 | T4126 | P2 | `Surface.zig:2332-2341`; `Window.zig:8068-8122` | single-window mode: a surrendered workspace's tree visuals outlive its chrome host and keep its device. A switched-back workspace may not draw through the tree (code-read; needs a run). From b7d263be27 (T4015) |
| R32 | T4127 | P3 | `gl_pixel_format.zig:69-93` | the pixel-format search runs on every pane open (from T2981) |
| R33 | T4128 | P3 | `gl_window_presenter.zig:352`, `:364-367` | opt-in window presenter: a busy pane draws and composes twice per refresh (from T3970) |
| R34 | T4129 | P3 | `OpenGL.zig:278`, `:1033-1056`, `:1182-1192` | the driver-fault counter is process-wide (from T4040) |
| W27 | T4130 | P3 | `config_watch.zig`; `App.zig:12044-12073` | a parked thread, a directory handle and two events per config file, restarted on every reload (from T4071) |
| W28 | T4131 | P3 | `PaneSidebar.zig:4866-4904` | two fresh DIB sections per repaint of a busy row with a composed sheen (from T2844) |
| M25 | T4132 | P3 | `PaneDesk.zig:526-531`, `:2986-3044` | the focus glow's CPU layers are freed only at deinit (from T2843, default since T3954) |
| I29 | T4133 | P3 | `single_instance.zig:1057-1073` | the agent heartbeat wakes every 1 s instead of every 10 s (from T2916) |
| V38 | T4134 | P3 | `ViewerPane.zig:5184-5189`, `:8060-8102` | a growing viewer host fills its whole page with GDI per step (from T2654) |
| V39-V41 | T4135 | P3 | `ViewerPane.zig`; `viewer_cards_comp.zig` | the knob-gated composition viewer: placement rewritten per step, a card's layered mirror never undone, every viewer rebuilt on a screen-reader change. Settle before `GHOZTTY_VIEWER_COMP` becomes the default |
| C26 | T4136 | P3 | `crash_auto_send.zig:58-75`; `crash/dir.zig:47-63` | every launch lists and stats the crash folder on the GUI thread before deciding whether to send (from T4103) |
| baseline | T4139 | P1 | idle, cycle | GPU dedicated memory +26 MB from the first window, +45-55 MB after closing every pane |
| baseline | T4140 | P1 | viewer | closed viewers leave about 28-30 MB in the app instead of 19 MB |

**Outside the PA list:**

- **T4137** (P3 fix): area R noticed that since face99a07e a forced frame
  with nothing new to draw is a skipped repeat on the composition path, so
  `setWindowTranslucent`'s forced frame (`Surface.zig:1905-1910`) may not
  re-decide the swap chain's alpha mode on an idle pane. Untraced; the
  first step is a repro.
- **T3876** (the agent's lock-free `freeUnlinked` walk) is still open and
  unchanged.

**Folded into existing tasks (notes added):**

- I30 (a default 16 MB stack per Settings session-count question) and two
  more default-stack spawns on T3075; V25's site removed from it
- R25's default-path move on T3300 (time the shared device lock now)
- V17's and V22's smaller remainders on T3049 and T3054
- M12's dialog remainder on T3012, M18's lowered estimate on T3308
- I17's decided ceiling on T3031, I25's new trigger on T3870
- V31 and V33 on T3311 and T3312, moved cites on T3250, R13's follow-up on
  T2979
- Area W's note for T3968 (a refused `SetWindowPos` leaves pane swap holds
  armed) before `GHOZTTY_RESIZE_COMMIT_AT_FRAME` is turned on

**Where the new findings come from.** Audit-5 found its new costs in new
features. This round, five come from the week's perf fixes themselves
(R30, R31's pack buffer, R32, R34, I29) and four from opt-in paths that
became the default (W29, M25 and M26 from T3954/T4015, with W20, W25 and
R25 growing for the same reason). None undoes the gain of the fix it came
from. The pattern suggests a review step for any default flip: the costs
audit-5 sized as "opt-in only" now apply to every window.

## Umbrella close condition

**Not met.** Two baseline regressions are open at P1: T4139 (GPU memory)
and T4140 (the viewer leak). T2984 (the Mac half of audit-1's renderer
fixes, `seat: mac`) is still open at P1. No area auditor found an open P0 or
P1 PA item on the Windows side; every open area item is P2 or P3, and four
of the new P2s (T4123-T4126) are memory held on the default path. They are
the likely parts of T4139.

## Open PA tasks (the audit-7 count starts here)

T2984, T2994-T3000, T3006, T3008, T3009, T3012, T3023, T3024, T3026-T3031,
T3047-T3050, T3053-T3056, T3065-T3067, T3069, T3075, T3090-T3092,
T3096-T3100, T3110, T3117, T3141-T3150, T3152, T3153, T3165-T3167, T3219,
T3228, T3244, T3250, T3298-T3308, T3310-T3315, T3862-T3875, T4064-T4066,
T4123-T4136 (110 tasks). Audit-7 (T4138) is due once 10 of these are done,
or on 2026-12-12.
