# Audit-10: the ninth Windows performance re-audit (T4218)

- **Date:** 2026-12-09
- **Umbrella:** T2957
- **Commit measured and audited:** 2c97a82107 (both builds rebuilt at HEAD)
- **Trigger:** the count. 10 of audit-9's 100 open PA tasks had closed by
  00:37 on 2026-12-09 (T3069, T3075, T3090-T3092, T3096, T3098-T3100,
  T3110), six days before the date (2026-12-15). The range f049aa58e2..HEAD
  is 43 commits, 64 source files.
- **Baseline:** [`baseline-10.json`](baseline-10.json), compared with
  [`baseline-9.json`](baseline-9.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4238 (audit-11). It is due **2026-12-16**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-9 file. The owning turn checked every new finding
by reading the cited lines at HEAD before filing it. Findings that two or
more areas reported for the same lines were filed once. Each area's detail is
in `audit-10/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 17 | R09, R10 | 17 | R13, R25, R30 | 0 | R38 (= M31), R39, R40 (= W33) | [R-findings.md](audit-10/R-findings.md) |
| W: the win32 frontend | 17 | W03, W08, W10, W14 | 15 | none | 0 | W33, W34 (= I35 = M32) | [W-findings.md](audit-10/W-findings.md) |
| M: memory and leaks | 15 | M09, M13 | 14 | none | M14 | M31, M32 | [M-findings.md](audit-10/M-findings.md) |
| I: IPC and the agent | 22 | I05, I06, I08, I12, I14, I19, I20, I21 | 11 | none | I17 (in part, carried) | I35 | [I-findings.md](audit-10/I-findings.md) |
| V: viewer panes | 25 | V12, V14, V15, V18, V21, V24 | 20 | none | V02, V10 | V48 (= W33) | [V-findings.md](audit-10/V-findings.md) |
| C: shared Zig core | 18 | C11, C12, C14, C15, C18 | 11 | none | 0 | C31, C32, C33 | [C-findings.md](audit-10/C-findings.md) |

Id notes: R's highest id in audit-9 was R37 and C's was C29 (the R38/C30
quoted in the briefs did not exist). R's new ids start at R38. C's start at
C31 and leave C30 unused. W01 moved from fixed-incomplete to fixed. That is
why W's incomplete list is one shorter with no new close.

**Fixed since audit-9: fourteen items, three of them incomplete.** For the
first time in three rounds, the renderer, memory and IPC areas closed work.

| PA | Task | Fixed by | What |
|---|---|---|---|
| R18 | T3096 | f2ae0f7506 | a settled pane's storage trim is spent only on a frame that redraws, and is no longer lost while synchronized output holds the screen |
| R19, M15 | T3098 | 7c98db7b80 | oversized cell buffers and their CPU shadows shrink on the settle-trim frame (a buffer 2-4x its need is kept by design) |
| R10 (incomplete) | T3110 | 12194a466d | a pane that never draws an emoji no longer uploads a 1 MB blank colour atlas; the rest of the per-pane slice is the GL context (PA-R03: T4064, T4066) |
| R09, M13 (incomplete) | T3091, T3092 | 4d06925fe2, d3c88e5ae2 | a hidden pane shrinks its swap chain and frees its spare presenter slot; a pane that went idle *before* it was hidden skips both (T4221, P2) |
| W01, M08's sibling class, I30, I33 | T3075 | 140e512323 | every shipped worker thread spawns with the 64 KB-commit stack config; no default 16 MB spawn is left outside tests |
| C16 | T3069 | c7ff8eab01 | a repeated OSC 7 returns before the URI parse, hostname syscall, allocations and GUI message |
| C17 | T3099 | 15c308d6c5 | a bare modifier press no longer forces a rebuild or link re-match unless a link's highlight can change |
| C18 (incomplete) | T3100 | 0bc8405803 | link matches are cached on clean frames; the hover's own dirty bit still invalidates the cache (T4236) |
| (no PA id) | T3090 | c7beb047fe | a grown font atlas is given back after it goes quiet; two remainders filed (T4234, T4237) |

**Judged wrong:** M14 (newly: T3097 measured a closed window's GPU memory
freed within 2.5 s with every other pane idle; the task is already closed as
not reproduced), V02 and V10 (unchanged since audit-4), and I17 in part
(carried).

**Changed:** PA-R30 is smaller. After T3096 an idle pane's trim is parked
until its next redraw instead of being lost. T4123 is noted that the work
left is "make the trim frame redraw when the pane can". R13 and R25 are as
audit-9 described them. R25 also covers T3091's `ResizeBuffers` calls on the
shared device.

## Baseline-10 against baseline-9

`perf-baseline.ps1 -Compare baseline-9.json,baseline-10.json`: **18 of 686
metrics are out of tolerance. Twelve are better, and none of the other six is a
regression.** The run finished at 04:38. Busy CPU (release 37.98 %
against 37.29 %) and wakeups match baseline-9's lit-display run, so the busy
and resize rows compare directly with baseline-9 this time. Busy CPU is now
the median of three runs (T3080). The debug spread was 46 %, so only a move
larger than that counts.

| Metric (release unless noted) | Baseline-9 | Baseline-10 | Reading |
|---|---|---|---|
| busy: app CPU % | 37.29 | 37.98 | inside tolerance; the display was lit as in baseline-9 |
| busy: wall s | 26.53 | 23.43 | inside tolerance, and back down from audit-9's +22 % against baseline-6 |
| resize: app CPU % | 60.65 | 56.98 | inside tolerance |
| idle: app CPU % | 0.91 | 0.70 | inside tolerance |
| cycle2 open: GPU shared MB | 87.1 | 58.1 | **better, out of tolerance**: hidden panes shrink their chains and presenter slots (T3091, T3092) and skip the blank colour atlas (T3110). The cycle2-closed row moves the same way (83.0 -> 61.0) |
| cycle: settle-start write-combine MB | 183.8 | 138.3 | **better** (the same fixes), and the first-cycle row too (77.1 -> 61.6) |
| cycle: settled-region private / write-combine MB | 0.5 / -1.5 | 37.9 / 37.9 | **a relative reading, not a leak.** The row is settled minus settle-start, and settle-start dropped by 45.5 MB. The settled level itself is lower than baseline-9's (about 176 against 182 MB write-combine), and closed-idle total private is inside tolerance (644.1 -> 640.6). The debug rows read the same way |
| cycle: closed-idle GPU dedicated / shared MB | 122.7 / 126.8 | 121.7 / 122.7 | inside tolerance |
| viewer: app private MB after closing | 277.5 | 269.3 | inside tolerance |
| agent idle CPU % | 0.10 | 0.31 | out by 0.16. It read 0.21 in baseline-8 and 0.10 in baseline-9, and nothing in the range touched the agent beyond thread-stack sizes (T3075). This is the swing the row has always had, not a code change. Watch it at audit-11 |
| debug viewer open: app wakeups/s | 280.3 | 157.0 | better, out of tolerance (display state while the page paints) |
| debug viewer control-tab leak: private / write-combine MB | 40.0 / 11.6 | 32.6 / 4.4 | better |

**Nothing is filed from this baseline.** No row is worse than the last
comparable run by more than its tolerance in a way that the code explains. The
GPU-memory rows are the first baseline-visible gain from this week's
hidden-pane work.

## What changed in the tracker

**New tasks.** Each has a dep on T4218 and is added to T2957's deps,
together with T4221 (PA-R09/M13's remainder, filed by T3092's turn).

| PA | Task | Pri | Where (HEAD) | What |
|---|---|---|---|---|
| W33 = V48 = R40 | T4231 | P2 | `win32/Window.zig:23180-23224`; `resize_burst.zig:146-171` | since T4154/T3968 made the edge-drag latches default-on, `growLatchGuard` spins the window thread on QPC until the release lands 0.3-5.5 ms ahead of a compose. Computed: up to 5.1 ms per step at 120 Hz and 13.5 ms at 60 Hz, in every window whether or not it holds a page. The band was filmed only at 120 Hz with a viewer. Measure first. Three areas reported it |
| W34 = I35 = M32 | T4232 | P3 | `win32/App.zig:3430-3431`; `session_layout.zig:672-677`; `layout_writer.zig:94` | with `session-persistence` off, every layout sync wakes the T3106 writer to delete a file that is already gone, and the writer commits 256 KB of stack instead of 64 KB. Three areas reported it |
| W08 rest | T4233 | P3 | `win32/pane_grab_handle.zig:234` | the grab handle's 50 ms poll never stops while the pointer rests over a viewer pane. This is the third round the item went without a task |
| R38 = M31 | T4234 | P3 | `renderer/generic.zig:2035`; `renderer/Thread.zig:954-957` | the T3090 atlas trim runs only inside a frame build, so a grid whose panes are all hidden or idle keeps its grown atlas (computed 4-16 MB grayscale, 16-64 MB colour) |
| R39 | T4235 | P3 | `renderer/gl_comp_present.zig:1096`, `:1147-1148`; `OpenGL.zig:1993-1995` | T3091 resizes a recently drawn pane's chain at hide and again on its first frame back, so Ctrl+Tab cycling thrashes `ResizeBuffers`. The show cost was never timed |
| C31 | T4236 | P3 | `Surface.zig:2615`; `terminal/render.zig:285-291`; `renderer/generic.zig:1854-1857` | the link hover's `dirty.hyperlink_hover` invalidates T3100's match cache, so Ctrl-hovering along a link still re-runs every link regex per new cell |
| C32, C33 | T4237 | P3 | `font/SharedGrid.zig:108-116`, `:431-482` | a grid whose steady glyph set outgrows 512x512 is trimmed and re-rendered at 1, 2, 4, 8, 16 and then every 32 minutes forever, and each trim leaves hash-map tombstones |

**Notes on open tasks, not new tasks:** T4212 (PA-C28) now also owns PA-C12's
last remainder. That is `modsChanged`'s plain lock at `Surface.zig:2447`,
which had no owner once T3099 closed. Line references moved in T3145, T3310,
T3869, T4124 and T4126 (M) and in most open R and W tasks. Each area file's
"What moved" section lists them. T3876 (the unlocked `liveCount` in
`agent/session.zig:1521-1528`, not perf) and the stale comment at
`agent/server.zig:2636` are carried as in audit-9.

**Where the new findings come from.** As in audits 6 to 9, every new finding
is a remainder of the week's own work: T3090 (R38, C32, C33), T3091 (R39),
T3100 (C31), T3106 (W34) and the resize-sync work T4154/T3968 (W33). W08's
remainder is the exception, and it is old. None of these undoes its fix's
gain. W33 is the only one on a path the user feels directly (window-edge
drags). It is a deliberate wait that buys frame/page sync, so its task
measures before it changes anything.

## Umbrella close condition

**Not met.** T2984 (the Mac half of audit-1's renderer fixes, `seat: mac`)
is still open at P1. No area auditor found an open P0 or P1 PA item on the
Windows side. The new items are one P2 (T4231) and six P3s.

## Open PA tasks (the audit-11 count starts here)

T2984, T3117, T3141-T3150, T3152, T3153, T3165-T3167, T3219, T3228, T3244,
T3250, T3298-T3308, T3310-T3315, T3862-T3875, T4064-T4066, T4123-T4136,
T4186-T4193, T4199-T4201, T4203, T4207, T4211-T4217, T4221, T4231-T4237,
plus the baseline tasks T4195 and T4196. Audit-11 (T4238) is due once 10 of
these are done, or on 2026-12-16.
