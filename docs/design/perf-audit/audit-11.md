# Audit-11: the tenth Windows performance re-audit (T4238)

- **Date:** 2026-12-10 (started 2026-12-09 23:25; a reboot at 23:31 stopped
  it with one area written, and it resumed at 04:55)
- **Umbrella:** T2957
- **Commit audited:** 8d6825ed75. The only commit after it, d7f785e597, is
  tracker-only, so `src/` at HEAD is the same. **Commit measured:**
  d7f785e597 (both builds rebuilt at HEAD).
- **Trigger:** the count. 10 of audit-10's 97 open PA tasks had closed by
  23:23 on 2026-12-09 (T3117, T3141-T3149). That was six days before the date
  (2026-12-16). The range 2c97a82107..8d6825ed75 is 65 commits and 30 source
  files.
- **Baseline:** [`baseline-11.json`](baseline-11.json), compared with
  [`baseline-10.json`](baseline-10.json). Method: [`README.md`](README.md).
- **Next re-audit:** T4259 (audit-12). It is due **2026-12-17**, or sooner
  once 10 of the open PA tasks listed at the end of this file have closed.

**Produced by Fable 5.2.** There was one Fable 5.2 auditor per area
(`model: fable`, passed explicitly). Each was read-only, ran in parallel and
was given its area's audit-10 file. Area I ran before the reboot. The other
five were relaunched after it, at the same commit. The owning turn checked
every new finding by reading the cited lines at HEAD before filing it.
Findings that two areas reported for the same lines were filed once. Each
area's detail is in `audit-11/<A>-findings.md`.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New | Detail |
|---|---|---|---|---|---|---|---|
| R: renderer and GPU | 19 | R09, R10 | 17 | R13, R20, R25, R30 | 0 | R41, R42 | [R-findings.md](audit-11/R-findings.md) |
| W: the win32 frontend | 19 | W08, W10, W14 | 15 | none | 0 | W35, W36 | [W-findings.md](audit-11/W-findings.md) |
| M: memory and leaks | 16 | M09, M13 | 15 | none | M14 (carried) | M33 (= V49) | [M-findings.md](audit-11/M-findings.md) |
| I: IPC and the agent | 22 | I05, I06, I08, I12, I14, I19, I20 | 12 | I05, I20, I32 (all smaller) | I17 (in part, carried) | I36, I37 | [I-findings.md](audit-11/I-findings.md) |
| V: viewer panes | 28 | V12, V15, V18, V21, V24 | 17 | V46 (smaller) | V02, V10 (carried) | V49, V50 | [V-findings.md](audit-11/V-findings.md) |
| C: shared Zig core | 19 | C11, C12, C14, C15, C18 | 12 | C20 (closed by decision) | 0 | C34 | [C-findings.md](audit-11/C-findings.md) |

**Fixed since audit-10: eleven items, all complete.** W03, I21 and V14 also
moved from fixed-incomplete to complete.

| PA | Task | Fixed by | What |
|---|---|---|---|
| R21 | T3142 | e2ced74c0c | an idle or hidden pane really gives back its render target, and logs how much |
| R22, W19 | T3144 | a32359b6ee | hero mode keeps each thumbnail's snapshot buffer instead of allocating it per capture |
| W18 | T3143 | cb15a776e1 | a hover in the merged title row repaints only its own half of the row |
| W03 (rest) | T3117 | 0453ad6de3 | a spinning tab title no longer re-measures every tab's text |
| M16, V27 | T3145 | 08a996b4ac | a viewer snapshot that lands after its pane gave its picture back is dropped |
| M02 (sibling) | T3124 | 108c4a51cc | a restored flat-style window gives back its maximized desk (~31 MB at 4K) |
| V28 | T3146 | 7a3f460c4f | a hidden viewer whose renderer was killed reloads on show, not at once |
| V29 | T3147 | a7226b4433 | a viewer page that is only busy is no longer reloaded and closed as a crash |
| I21 | T3148 | f32252a8e9 | the agent's writer no longer refills 4 MiB under the store lock |
| C19 | T3149 | f77bdb51a5 | no font query waits for the index build; a rebuild runs off the grid lock |

**Changed:** PA-R20 = PA-C20 was closed by decision (T3141, 258f9f9123): the
first frame after an idle release costs about 1.0-1.9 ms in Debug at
630x404. A 4K pane was not measured. I05, I20 and I32 are smaller, all
because of T3148. V46 is smaller, because T3145 removed one of its two
preconditions.

**T4240 widens several open items.** The display-asleep hide (3f7c806510)
now puts every window in the hidden state for hours each night. R09, R23,
R38, R39 and M13 are reached more often. The new W35, W36 and R42 are timers
that keep running through that hide.

## New findings

Every one was read at HEAD by the owning turn before it was filed. All are
P3, with computed or inferred costs, and none is a regression a user would
feel.

| PA | Task | What |
|---|---|---|
| I36, I37 | T4252 | the agent catch-up frames one 64 KiB piece per behind session in one store-lock hold, and a lone session's pieces are no longer coalesced (64 writes where there was 1 for 4 MiB) |
| C34 | T4253 | before the font index lands, the first window's four style lookups each walk the font folders on the GUI thread |
| W35, W36 | T4254 | the full-screen pointer poll (100 ms) and the hero heartbeat (150 ms) keep ticking on a hidden or display-asleep window |
| V49 = M33 | T4255 | when the WebView2 browser process dies, every hidden viewer rebuilds and reloads at once instead of on show |
| V50 | T4256 | a diff patch the reader has clicked past still runs and is pushed to the page, and the wanted file waits behind it |
| R41 | T4257 | each idle release logs four info lines from the render thread under `draw_mutex`, and the Windows sink reopens the file per line |
| R42 | T4258 | a hidden pane keeps its cursor-blink timer and a custom shader's 8 ms draw timer running |

All seven depend on T4238 and are in T2957's deps, with T4259.

## The baseline

`perf-baseline.ps1 -Out baseline-11.json` exited 0 at 05:42, both builds at
d7f785e597, with the display lit. Since T3116 the script refuses to run with
the display asleep. `-Compare` against baseline-10: **8 of 688 metrics out
of tolerance.**

| Metric | baseline-10 | baseline-11 | Reading |
|---|---|---|---|
| release.busy.cpu_s | 8.94 | 12.77 | **worse, unconfirmed** (see below) |
| release.busy.cpu_cycle_s | 8.82 | 12.64 | the same thing in cycles |
| release.busy.wakeup_attribution.attributed_mcycles_per_s | 1150 | 1584 | the same thing per thread |
| release.viewer.after_close.viewer_leak.private_mb | 27.5 | 19.3 | better (T3145: late snapshots dropped) |
| release.viewer...viewer_leak.private_rw_mb / private_total_mb | 18.2 / 26.8 | 12.2 / 18.6 | better, the same change |
| debug.agent.idle_wakeup_attribution.attributed_mcycles_per_s | 6.50 | 3.65 | better |
| debug.cycle.regions.settled.private_total_mb | 24.8 | 31.2 | worse by 6.4 MB, Debug only; within the run-to-run range of earlier rounds and not seen in release |

**Release busy CPU.** The three runs read 13.64, 11.70 and 12.77 s (spread
15%), against baseline-10's 8.89, 8.94 and 9.09 s. Wall time (24.2 vs
23.4 s), frames per second (119.5), renderer wakeups (119/s) and the pty
rate did not change. The Debug build did not change either (14.48 vs
14.98 s). Baseline-10 ran at 04:38 before T3116's display check existed, at
an hour when the display was probably off, so the two are not like for like.
T3880 also measured 8.9 to 13.4 s for one release build in one morning.
Neither caveat proves the rise is noise. **T4260 (P2)** measures it
properly: both commits run interleaved with the display lit, then a bisect
if the rise holds.

## Open PA tasks (audit-12's requeue list)

The 87 tasks still open from audit-10's list, plus this round's seven:
T2984, T3150, T3152, T3153, T3165-T3167, T3219, T3228, T3244, T3250,
T3298-T3308, T3310-T3315, T3862-T3875, T4064-T4066, T4123-T4136,
T4186-T4193, T4199-T4201, T4203, T4207, T4211-T4217, T4221, T4231-T4237,
T4252-T4258 (94 tasks; T4260, the busy-CPU check, is tracked under T2957 but is not a PA id). T4259 re-queues itself when 10 of them close, or on
2026-12-17.
