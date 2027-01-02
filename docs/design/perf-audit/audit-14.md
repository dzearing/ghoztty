# Audit-14: the thirteenth Windows performance re-audit (T4531)

- **Date:** 2027-01-01
- **Umbrella:** T2957
- **Commit audited:** f31a40a18f. Both builds were rebuilt green at that
  commit (Debug `zig-out` and ReleaseFast `zig-out-release`), and `+version`
  on each reads f31a40a18f.
- **Trigger:** the date. None of audit-13's 97 open PA tasks had closed. The
  range 4f4797eecd..f31a40a18f is 387 commits and touches 205 files under
  `src/`. It includes the `agent/server.zig` and `connection.zig` splits,
  which area I checked as pure moves.
- **Next re-audit:** T4720 (audit-15). It is due **2027-01-08**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one read-only Fable 5.2 auditor per area
(`model: fable`, passed explicitly), all in parallel, each given its area's
audit-13 file. The owning turn read the cited lines at HEAD before filing.
Findings that several areas reported for the same lines were filed once.

| Area | Fixed (all rounds) | of which incomplete | Changed this round | New | Detail |
|---|---|---|---|---|---|
| R: renderer and GPU | 21 | R09, R10 | R40 (larger) | R48 (= W43), R49, R50, R51 (= M39), R52 (= M41) | [R-findings.md](audit-14/R-findings.md) |
| W: the win32 frontend | 20 | W08, W10, W14, W20 | W10, W33 (larger); W14, W20 (smaller) | W42 (= M41), W43, W44 (= M39), W45 | [W-findings.md](audit-14/W-findings.md) |
| M: memory and leaks | 20 | M09, M13 | M25 (larger) | M39, M40 (= V55), M41, M42 (from the baseline) | [M-findings.md](audit-14/M-findings.md) |
| I: IPC and the agent | 22 | I05, I12, I14, I20 | none | I41, I42, I43 | [I-findings.md](audit-14/I-findings.md) |
| V: viewer panes | 31 | V12, V15, V18, V21, V24 | V39, V48 (larger) | V54, V55, V56, V57 | [V-findings.md](audit-14/V-findings.md) |
| C: shared Zig core | 22 | C11, C12, C14, C18 | C09, C31 (larger) | C37, C38, C39 | [C-findings.md](audit-14/C-findings.md) |

## Fixed since audit-13

| PA | Task | Fixed by | What |
|---|---|---|---|
| C36 | T4529 (closed as obsolete) | 31ed101c18 | the stale-drop knob and its unbounded wait were deleted |
| V33 | T3312 (still `todo`) | 35812041db | a viewer hidden before its controller arrives is now trimmed. Read in the code, not yet shown by a test |
| W20 (most of it) | T4361, T4362 (still `todo`) | 78ddad143c, 2fe164b551 | the pane desk and the chrome host now survive a workspace switch |

Only three items moved to fixed in eleven days, while 15 cards were filed.
The perf backlog is growing, not shrinking.

## New findings

| PA | Task | Priority | What | From |
|---|---|---|---|---|
| C37 | T4708 | P2 | each cell the mouse crosses re-reads and pattern-matches the line on the window thread | 31d7ea19fe |
| C38 | T4709 | P2 | a pointer resting on a link makes every new frame search the whole screen for links | 31d7ea19fe |
| M39 = W44 = R51, V54 | T4711 | P2 | three background workspaces keep pictures, shadows and live pages with no bound | a9bfc50afc, 78ddad143c, 8f9e1f0a70 (by design) |
| V55 = M40 | T4712 | P2 | every background workspace's web pages load at launch, unpaced | 35812041db |
| W43 = R48 | T4715 | P2 | with pane headers on, every glide step lays out and repaints the window | 7cb37ad8c5 (by design) |
| M41 = W42 = R52 | T4717 | P2 | with an update staged, the app wakes for all desktop input until it exits | 6fca46a8f3 |
| M42 | T4721 | P2 | shared GPU memory grows about 6 MB per open/close cycle; leak or slow fill not yet known | between f049aa58e2 and 2c97a82107 |
| I41, I42 | T4706 | P3 | a deferred agent handoff, or a failed version probe, is retried every 30 s forever | 123425b7e9 |
| I43 | T4707 | P3 | every session open, close and relaunch rewrites the whole roster | old code |
| C39 | T4710 | P3 | each mouse message inside a link compares the whole line | b85ed15637 |
| V56 | T4713 | P3 | showing or hiding a web page places it twice | 2fd973e2c7 |
| V57 | T4714 | P3 | every switch re-reads a knob and the screen-reader state per viewer | 35812041db |
| W45 | T4716 | P3 | hovering a folded strip repaints the whole window | 6575cf0ea5 for the close button |
| R49 | T4718 | P3 | a GPU reset skips releases and can restart its own 4 s quarantine | 22700d46dd |
| R50 | T4719 | P3 | nine or more log writes before a switched workspace appears | several |

Except for M42, no cost in this table was measured: each is computed, inferred or quoted from
a task, as its area file says. All new tasks depend on T4531 and are in
T2957's deps.

**Nothing at P0, and nothing that freezes.** Most of the new findings come
from two features of this range: plain link hover (T4677) and the
single-window workspace switch (T4633-T4658). Both traded cost for a visible
improvement the user asked for. Their fixes must keep that improvement.

## Task hygiene the auditors reported

- Read as fixed but still `todo`: T3312, T4126, T4127, T4361, T4362. Each has
  a note naming its fix.
- Done with no commits listed: T4622, T4636, and the carried T3274, T3973,
  T4453-T4455.
- T4231 now owns the whole grow-step spin, since T4389 is `skipped`.
- The `server.zig` split killed the line cites in T3315, T3870, T3871, T3873,
  T4200, T4252, T4263 and T4351. `I-findings.md` has the relocation map.

## Not covered

- The `pane_stack_*.zig` rewrite was scanned for allocations, not read line by
  line. Audit-15's card briefs area W to read it.
- The update, migration and restore-link files, and `src/terminal`,
  `src/termio` and `src/font`, which did not change in the range.

## The baseline

Measured on 2027-01-01 at **f31a40a18f** with the display lit at the start and
the end: `baseline-14.json`, compared against `baseline-13.json` (06259abeac,
2026-12-22).

```
powershell -NoProfile -File scripts\perf-baseline.ps1 -Compare docs\design\perf-audit\baseline-13.json,docs\design\perf-audit\baseline-14.json
```

**31 of 955 metrics are OUT of tolerance**, down from 60 of 889 last round, and
many of the 31 moved the right way. Twelve idle-CPU rows were not scored (the
documents are ten days apart with no reference arm, T3242).

- **Release busy CPU is not a regression.** It read 15.6 s against 10.7 s, and
  18.8 s through the agent, but other programs (an Unreal build among them)
  were using 25-65% of the box. Re-run alone at 17-19% outside load
  (`audit-14/release-busy-rerun.json`): 11.9 s and 12.2 s, inside tolerance.
  Resize wakeups fell back inside tolerance in the same re-run
  (5,878 -> 4,954 per second against 3,866 +-1,570).
- **Release GPU memory after the second cycle is noise.** +17.6 MB in the
  baseline, 0 MB in `audit-14/release-cycle-rerun.json`.
- **Shared GPU memory grows about 6 MB per open/close cycle (PA-M42, T4721,
  P2).** Not an OUT row: the +-8 MB tolerance is wider than the slope. It was
  about 0 in baseline-9 and has been 5.3-8.1 MB in every baseline since 10.
  The total still ends below baseline-9's, so this may be a pool filling more
  slowly and not a leak. T4721 has the long run that decides it.
- **The closed-pane residue (PA-M23, T3864) is unchanged.** Last round's
  step up is now the level both documents share.
- **Better:** what a closed viewer leaves fell in Release (26.0 -> 20.3 MB);
  a 5 MB patch peaks 14 MB lower; a hidden viewer whose file keeps changing
  costs 0.10% CPU in Debug, from 0.99%.
- **Worse, watch it:** the web page processes' working set while hidden rose
  in Release (23.3 -> 34.2 MB). Their private bytes did not (499.2 -> 499.9
  MB), so this is one sample of what Windows had paged in. Not filed.
- **The drag ghost (T4357) still never runs,** third document in a row.
- **This baseline cannot see the workspace findings** (T4711, T4712): it has no
  single-window phase. T4711 asks for one.

## Open PA tasks (audit-15's requeue list)

T2984, T3244, T3250, T3299-T3301, T3303, T3305-T3307, T3312-T3315,
T3862-T3875, T4064-T4066, T4123-T4136, T4186-T4193, T4199-T4201, T4203,
T4207, T4211-T4217, T4221, T4231-T4237, T4252-T4258, T4263, T4264,
T4350-T4355, T4357, T4522-T4528, T4706-T4719, T4721 (111 tasks). T4720 re-queues itself when 10
of them close, or on 2027-01-08.
