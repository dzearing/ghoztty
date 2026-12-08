# Audit-7: the sixth Windows performance re-audit (T4138)

- **Date:** 2026-12-07
- **Umbrella:** T2957
- **Commit measured and audited:** 12df5318b0 (both builds rebuilt at HEAD)
- **Trigger:** the count. 10 of audit-6's 110 open PA tasks had closed by
  2026-12-07 (T2994-T3000, T3006, T3008, T3009), five days before the date
  (2026-12-12).
- **Baseline:** [`baseline-7.json`](baseline-7.json), compared with
  [`baseline-6.json`](baseline-6.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4194 (audit-8). It is due **2026-12-14**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-6 file. The owning turn checked every new finding
by reading the cited lines at HEAD before filing it. Findings that two or
three areas reported for the same lines were filed once. Each area's detail
is in `audit-7/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 14 | R09 | 16 | R10, R13, R18, R25 (larger) | 0 | R35, R36 | [R-findings.md](audit-7/R-findings.md) |
| W: the win32 frontend | 17 | W01, W03, W08, W10, W14 | 10 | W21, W23 (both smaller) | 0 | W30 (= R36), W31 (= C27) | [W-findings.md](audit-7/W-findings.md) |
| M: memory and leaks | 13 | M09, M12 | 13 | none | 0 | M27 (= R36), M28 | [M-findings.md](audit-7/M-findings.md) |
| I: IPC and the agent | 14 | I05, I06, I08, I14, I19, I20, I21 | 16 | none | 0 | I31 | [I-findings.md](audit-7/I-findings.md) |
| V: viewer panes | 16 | V12, V14 | 22 | V39 (larger) | V02, V10 | V42, V43 (folded) | [V-findings.md](audit-7/V-findings.md) |
| C: shared Zig core | 11 | C15 | 15 | none | 0 | C27 | [C-findings.md](audit-7/C-findings.md) |

**Fixed since audit-6: ten items** (three of them incomplete), against
fourteen the week before. All ten are area W and M items; no PA-R, PA-I,
PA-V or PA-C task closed.

| PA | Task | Fixed by | What |
|---|---|---|---|
| W10 (incomplete) | T2994 | fe2c0e6131 | the pane stack grid is built once per chrome paint; the sidebar-edge drag probes still build it each time (T4192) |
| W11 | T2995 | c0141b7d82 | the sidebar card material survives height steps and desk generations |
| W12 | T2996 | ce6ebe5701 | strip-label fonts and brushes come from the cached pair |
| W13 | T2997 | 309269f75e | the key-state pill and read-only badge stop re-rendering per tick and move |
| W14 (incomplete) | T2998 | f2f1070beb | the helper painters use `brush_cache`; a per-tab clip region and five inline brush sites remain (T4193) |
| W15 | T2999 | b8d2947706 | a failed pane init frees its events, and the new-tab path frees the Surface |
| W16 | T3000 | b96d0604d1 | closed pane windows are no longer parked on the default composition path |
| M06 | T3006 | 6f2b5b9d69 | `+read` formats about `lines + rows + 64` rows instead of the whole scrollback |
| M08 | T3008 | 1ca3165c11 | the chooser probe and agent-setup checks reuse one parked thread |
| M09 (incomplete) | T3009 | b7a35b8f71 | mailboxes drain at pane close; the renderer's two search-result messages still have no free arm (T4191) |

**Judged wrong:** V02 and V10, unchanged since audit-4.

## Baseline-7 against baseline-6

`perf-baseline.ps1 -Compare baseline-6.json,baseline-7.json`: **38 of 686
metrics are out of tolerance**, but the run is split in two by one fact.
**The display was off** for this run (read at its end, 18:02). The busy and
resize phases depend on the display being lit, so they cannot be compared
with baseline-6. The idle, cycle, viewer and agent phases do not depend on
the display, and their rows stand.

| Metric (release unless noted) | Baseline-6 | Baseline-7 | Reading |
|---|---|---|---|
| **cycle: GPU dedicated MB after closing everything** | 161.2 | **122.6** (cycles 118.4, 123.2); debug 158 -> 118-119 | **better, -39 MB**: T4176's idle trim and T4177's one draw per surface (T4139's chain) |
| cycle-start GPU dedicated MB | 83.6 | 72.5 | better, within tolerance; about 15 MB above baseline-5's 57.6 remains, which is T4181 |
| cycle: second-cycle GPU / private leak MB | 13.9 / 67.9 | 4.8 / 30.6 | better (the baseline-6 values were not repeated then either) |
| **viewer: app private MB left after closing** | 28.1 | **22.3** | **better, -6 MB**; about 3 MB above baseline-5's 19.3, which is T4179 (likely PA-M25, T4132) |
| viewer open: app CPU % | 1.02 | 0.44 | better |
| idle `cpu_cycle_pct`, wakeups/s | 0.73 / 162 | 0.79 / 149 | unchanged. C27's 1 s watchdog (T4188) is too small to see at this scale |
| debug idle CPU % | 1.20 | 0.52 | better |
| agent idle `cpu_pct` | 0.10 | 0.16 | out, but `cpu_cycle_pct` (0.17 -> 0.22) and wakeups (3.1 -> 3.4) are within tolerance; a few clock ticks (README) |
| **busy: fps, render notifies/s** | 119.5 / 119.1 | **3.1 / 3.0** (both builds) | **not comparable: the display was off.** T4062's 4 Hz present shape |
| **busy: app CPU s for 64 MB; resize CPU %** | 9.25; 65.3 | **45.25; 351.4** (both builds) | **not comparable**, but this is suspicious on its own: at 3 fps the app spends 5x the CPU. T4196 repeats the phase with the display lit and decides whether this is a defect |
| busy: wall s, pty KB/s, batches/s | 21.7 / 3,464 / 662 | 21.6 / 3,494 / 779 | unchanged. The parse side does not depend on the display |

**No regression is filed from this baseline.** Every row that stands moved
the right way, and the two P1 regressions audit-6 filed are resolved. T4139
and T4140 closed as attributed, and the fixes landed through T4170, T4176
and T4177. What remains of both is T4181 (P3, the fixed chrome GPU memory)
and T4179 (P2, the viewer residue).

Two tasks came out of the display-off run:

- **T4195** (P2): `perf-baseline.ps1` records the display state and
  `-Compare` marks render-paced rows as not comparable when the states
  differ. Nothing in the JSON said so. 18 of the 38 out-of-tolerance rows
  here are busy or resize rows; most of the other 20 are improvements.
- **T4196** (P2, parked until the display is lit): the Release busy phase
  repeated with the display lit, then a decision on whether the display-off
  CPU x5 is a defect a user would hit, such as a laptop that blanks its
  screen during a long build.

## What changed in the tracker

**Raised:** T4132 (PA-M25, the focus glow's CPU layers) P3 -> P2. Area M
matched T4179's two unnamed regions (6.16 MB and 4.11 MB) to successive
x1.5 growth steps of these page-allocator lists. That is inferred from sizes
and code; the test is one build that frees them at glow rest.

**Lowered:** T3305 (PA-W21) P2 -> P3. After T3000 nothing is parked on the
default composition path.

**New tasks.** Each has a dep on T4138 and is added to T2957's deps.

| PA | Task | Pri | Where (HEAD) | What |
|---|---|---|---|---|
| R35 | T4186 | P2 | `chrome_comp.zig:287-299`, `:2186`, `:2284-2321`; `busy_light.zig:232-260` | a busy light's partial upload is the bounding box of its four edge strips, so the whole pane card goes up about 30 times a second on the GUI thread under the shared device lock (computed 4.8 MB a frame at 1400x860, 33 MB at 4K). From 75fab0af7e (T4177) |
| R36 = W30 = M27 | T4187 | P3 | `chrome_comp.zig:1799-1834`; `Window.zig:18881-18887` | every quiet spell of a window's chrome ends in 3 timer wakes, 3 empty commits and 2 `IDXGIDevice3::Trim` calls on the device the panes present on. From faf63a7b37 (T4176) |
| C27 = W31 | T4188 | P3 | `hang_watchdog.zig:37`, `:95-123`; `App.zig:2653` | the freeze watchdog probes the GUI thread once a second for the life of the app, hidden or not (about +2 wakes/s). From a12a8268f0 (T4104) |
| I31 | T4189 | P3 | `holder_image.zig:142-161`, `:175-226` | side-by-side install: the first OPEN per agent reads and hashes the whole agent image on the reader thread, and the first after an update copies it. From 3f1c8d0fae (T4120), default since T4162 |
| M28 | T4190 | P3 | `sbs_launcher_main.zig:140`; `holder_image.zig:175-227` | side-by-side install: one parked launcher process per app and per agent, and holders no longer share the agent's image pages. No baseline phase sees either |
| M09 rest | T4191 | P3 | `renderer/message.zig:131-143` | `Message.deinit` has no arm for `search_viewport_matches` / `search_selected_match` |
| W10 rest | T4192 | P3 | `Window.zig:13131` | `stackGridShifted` and the non-paint callers still build the grid per call |
| W14 rest | T4193 | P3 | `Window.zig:22297`, `:22318`, `:21580-21612`, `:21704`, `:15195-15199` | a per-tab clip region and inline brushes per chrome paint |

**Folded into existing tasks (notes added):**

- V42 (each right or bottom edge grow step with a viewer builds the grid once
  more and sets the viewer bounds once more, from 08f463ed72, T4150) on T4134
  (V38): both are the default-path cost of one viewer grow step
- V43 and the growth of V39 and V40 on T4135 (the knob-gated composition
  viewer)
- I31's disk half on T4121; the new default-stack spawns (`App.zig:13324`,
  `:13904`, `msi_migrate.zig:567`) and T3008's five removed sites on T3075
- the crash folder's two new writers on T4136 (C26); R35 and R36 as new
  users of the shared device lock on T3300 (R25)
- W29's overlap with T4181 (the census measured the desk surface at
  4,810 KB) on T4125; area M's attribution on T4179; W23's smaller remainder
  on T3307

**Where the new findings come from.** As in audit-6, most of the week's new
costs come from the week's own fixes: R35 from the GPU-memory fix that
coalesced chrome draws (T4177), R36 from the idle trim that gave back
42 MB (T4176). Neither undoes its fix's gain, and both are about time on the
shared device rather than memory. The other three come from features made
the default (the side-by-side install, T4162/T4165) or added for crash
diagnosis (the freeze watchdog, T4104).

## Umbrella close condition

**Not met.** T2984 (the Mac half of audit-1's renderer fixes,
`seat: mac`) is still open at P1, and the busy and resize phases have no
valid measurement this round (T4196). No area auditor found an open P0 or P1
PA item on the Windows side. The highest new item is R35 at P2 (T4186), and
it would become P1 if a busy window at 4K shows it. Audit-6's two P1
baseline regressions are closed, and every row this baseline could measure
improved.

## Open PA tasks (the audit-8 count starts here)

T2984, T3012, T3023, T3024, T3026-T3031, T3047-T3050, T3053-T3056,
T3065-T3067, T3069, T3075, T3090-T3092, T3096-T3100, T3110, T3117,
T3141-T3150, T3152, T3153, T3165-T3167, T3219, T3228, T3244, T3250,
T3298-T3308, T3310-T3315, T3862-T3875, T4064-T4066, T4123-T4136,
T4186-T4193, plus the baseline tasks T4195 and T4196 (110 tasks). Audit-8 (T4194) is due once 10 of these are done,
or on 2026-12-14.
