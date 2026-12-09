# Audit-10, area V: viewer panes (T4218)

- **Date:** 2026-12-09
- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, and the viewer workers `ViewerDocumentRead`,
  `ViewerResourceServe`, `ViewerImageDecode`)
- **Audit: audit-10, a re-audit of `../audit-9/V-findings.md`.**
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/V-findings.md` (PA-V01 to PA-V47), `../audit-9.md`
  and the task files under `docs/design/windows-parity-tasks/`.
- **Baseline:** nothing was built, run or measured. Every cost below is
  marked quoted (q, from a task file or commit message), computed (c) or
  inferred (i).

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git log f049aa58e2..2c97a82107` is 44 commits. `git diff --stat`
over `src/` is 64 files; 31 are under `src/apprt/win32/`, and of the area's
own files only `ViewerPane.zig` is among them (7 lines). The whole diff of
`ViewerPane.zig`, `Window.zig` (102 lines), `resize_burst.zig` and
`resize_prelayout.zig` was read, and the functions the `Window.zig` hunks sit
in were read whole at HEAD with their callers (`prelayoutForPos`
`:22849-22946`, `preSizeViewerPages` `:22976-23014`, `predictViewerPages`
`:23044-23059`, `growLatchGuard` `:23180-23224`, `noteGrowLatchSpan`
`:23229-23249`, `releaseFrameHold` `:23253-23284`, `composeClock`
`:23324-23352`, `finishPrelaidSize` `:23488-23516`, `placeLeaf`,
`deferFrameMove` and `applyFrameMoves` `:12312-12370`, the
`WM_WINDOWPOSCHANGING` / `WM_WINDOWPOSCHANGED` / `WM_SIZE` cases
`:26058-26126`; `ViewerPane.syncBounds`, `preSizePage`, `dropPageAhead`,
`settleMove` `:5277-5414`). The commit messages of cc77393d2e and 1ea63696ce
and the task files T4153, T4154, T3968 and T3075 were read. For every id
still open, the cited lines were carried by the offsets below and a sample
was read again at HEAD (`ViewerPane.zig:1504`, `:1530`, `:4206`, `:4270`,
`:5102-5107`, `:5115`, `:5120`, `:5142`, `:5147-5152`, `:5227-5230`, `:6686`,
`:6706`, `:7362`, `:7368`, `:8282`). "High" means the cited lines were read
at HEAD and the mechanism traced; "medium" means the code was read but the
size or the trigger depends on a runtime fact this audit did not measure.

## What moved since audit-9

Almost nothing inside the area. No PA-V task was closed in this range, and
none of the week's PA closes (T3069, T3090, T3091, T3092, T3096, T3098,
T3099, T3100, T3106, T3110) touches an area V file. Three commits matter to
a viewer:

| Commit | Task | What it did | Effect on a viewer |
|---|---|---|---|
| 140e512323 | T3075 | every `std.Thread.spawn(.{}, ...)` in `src/apprt/win32` now passes `thread_stack.config` (64 KB commit) | in `ViewerPane.zig` only the three loopback HTTP fixtures the unit tests use (`TestPage` `:12302`, `ReloadPage` `:12412`, `PopupPage` `:13165`) and one import (`:48`). No shipped viewer path: the viewer workers run on `worker_pool.zig`, which has no diff |
| cc77393d2e | T4154 | the grow latch is on by default; `growLatchGuard` now aims the release of a held step into a band ahead of a compose (`resize_burst.releaseWait`) | a GUI-thread spin before each held edge step's frame change. **New: PA-V48** |
| 1ea63696ce | T3968 | shrink latch and moved latch on by default: every edge step (shrink, left and top included) is laid out in `WM_WINDOWPOSCHANGING`, held, and released at `WM_WINDOWPOSCHANGED` | every edge step now takes the hold and the guard; a viewer host's move is deferred to the release on every step. Widens PA-V48; PA-V42's left-grow route changes |
| 27d592891f | T4153 | test scripts, stamps and the log only; the source fix was dd563c6ac6, inside audit-9's range | none (audit-9 reviewed dd563c6ac6) |

`git diff --stat f049aa58e2 2c97a82107` over the area: `ViewerPane.zig` +4 /
-3 (14102 lines, was 14101). `src/viewer/` and `src/apprt/gtk/` have no
diff. `scripts/perf-baseline.ps1` changed (T3080, the busy-CPU median); its
viewer phases are untouched apart from one new `busy_repeats` parameter in
the recorded parameter list.

**Line offsets.** `ViewerPane.zig`: HEAD line = audit-9 line + 1 from `:48`
on (0 before it). `Window.zig`: 0 up to `:22872`; +2 to `:22902`; +6 to
`:23115`; +46 to +56 across `:23116-23215`; +56 to `:26217`; +58 after. Every
`Window.zig` line audit-9 cited below `:22872` is unchanged. Every other area
file (`ViewerDiffProbe.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`ViewerNavBar.zig`, `viewer_*.zig`, `hidden_poll.zig`,
`hero_snap_schedule.zig`, `webview2.zig`, `webview2_iface.zig`,
`whats_new_notes.zig`, `WhatsNew*.zig`, `comp_drag.zig`, `chrome_comp.zig`,
`worker_pool.zig`, the three worker files, `gdiplus_decode.zig`,
`git_run.zig`) has no diff, so audit-9's lines stand as written.

Task status at HEAD: T3145, T3146, T3147, T3250, T3310 to T3314, T3874,
T4134, T4135, T4199, T4206, T4207, T3057 are `todo` with no commits. The
three tasks audit-9 asked for exist and are `todo`: T4215 (PA-V46, P2), T4214
(PA-V47 and the V24 remainder, P3), T4217 (the V18 remainder, P3). T3075 is
`done` (140e512323). T4153, T4154 and T3968 are `done`. New from this range:
T4228 (drop the `GHOZTTY_VIEWER_STILL_AHEAD` and
`GHOZTTY_VIEWER_PAGE_GDIFLUSH` knobs, todo) and T4230 (film a top or bottom
edge, todo).

## Verdicts

`VP` is `ViewerPane.zig`. Where the evidence column says "by offset", the
lines are audit-9's plus the offset above and the file's diff in this range
was read whole (three test lines and one import).

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | **fixed** by 809ffdede (T3033) (high) | `scripts/perf-baseline.ps1` | the T3080 hunks add repeats to the busy phase; the viewer phases are as before | none |
| V02 | **wrong** (medium) | `webview2.zig:523-532` (no diff) | as audit-9 | none; T3034 stays skipped |
| V03 | **fixed** by 336d1ad41 (T3035) (high) | `VP:1529-1551` | by offset; `:1530` read | none. The hole is still PA-V33 |
| V04 | **fixed** by f661522ef (T3036) (high) | `Window.zig:4595`; `VP:1479` | by offset | none |
| V05 | **fixed** by 923dbe45d (T3037) (high) | `VP:1489-1496`, `:1510-1523` | by offset | none; the stat is PA-V34 |
| V06 | **fixed** by 1d7b2e7ba (T3038) (high) | `ViewerDiffProbe.zig:566-568`; `VP:2159-2165` | by offset | none |
| V07 | **fixed** by 4e50b9d80 (T3039) (high) | by offset | no hunk | none |
| V08 | **fixed** by e15858510 (T3040) (high) | `viewer_toc_place.zig` (no diff) | no diff | none |
| V09 | **fixed** by 663e4a850 (T3041) (high) | `VP:8237-8292` | by offset | none. What the fix keeps is PA-V32 |
| V10 | **wrong** as a leak (medium) | `ViewerFindBar.zig` (no diff) | as audit-9 | none |
| V11 | **fixed** by 128e8e861 (T3043), with V26 (high) | by offset | no hunk | none |
| V12 | **fixed (incomplete)**, as audit-9 (high) | left on the GUI thread: `VP:4343-4352`, `:4364`, `:3899-3900`; `takeIfFile` `:4575-4587` | by offset | T3250 (todo) unchanged |
| V13 | **fixed** by bde0a487f (T3045) (high) | `ViewerDiffProbe.zig:296-300` | no diff | none |
| V14 | **fixed (incomplete)**, as audit-9 (high) | `VP:5219-5236`; `Window.zig:14489`, `:7079` | the in-flight early return is `:5227`, read | remainder is PA-V27 (T3145) |
| V15 | **fixed (incomplete)**, as audit-9 (high) | left: `VP:4206-4211`, `:4270`, `:4708-4715`; `ViewerResourceServe.zig:137-147`; `viewer.html:8-19` | `:4206` and `:4270` read | T4199 (todo) |
| V16 | **fixed** by f430c25f6c (T3048) (high) | `ViewerDiffProbe.zig:570`, `:641-647`, `:759-774`; `viewer_diff.zig:599-619`; `VP:2145-2168` | no diff in the probe; by offset | none |
| V17 | **fixed** by 1df5854c1e (T3049) (high) | `VP:1921-1931`, `:1948-1963`, `:1485`, `:8825-8830`; `hidden_poll.zig:44-60` | by offset | none |
| V18 | **fixed (incomplete)** by beccd4da37 (T3050) (high; saving q) | done: `VP:5096-5109`, `:5137`, `:5169-5187`, `:4924`. Left: `hero_snap_schedule.zig:141-145`, `:149-152`; `Window.zig:9149-9153`, `:9160-9177`; `VP:5115` | `:5102-5107` and `:5115` read; the schedule file has no diff | the remainder now has a task: T4217 (todo, P3). T4206 (todo) is the Mac half |
| V19 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback` field | as audit-9 | none |
| V20 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback_images` field | as audit-9 | none |
| V21 | **fixed (incomplete)** by 4c62a0cea3 (T3053) (high; saving q) | as audit-9; none of the files has a diff | no diff | T4207 (todo, P3) holds the remainder |
| V22 | **fixed** by c2beef6fe8 (T3054) (high) | `VP:1443-1449`, `:6996`, `:7022-7033`, `:1198-1201` | by offset | none |
| V23 | **fixed** by 24a791aeae (T3055) (high) | `VP:3567`, `:2840-2849`, `:5529-5533`, `:5546-5551`; `webview2.zig:543-556` | by offset | none |
| V24 | **fixed (incomplete)** by 81aaf7dddc (T3056) (high) | `whats_new_notes.zig` (no diff): left `:683-685`, `:693-695`, `:722-724`, `:314-338`, `:644` | no diff | the remainder now has a task: T4214 (todo, P3) |
| V25 | **fixed by removal**: acc2e9bdfa (T3962) (high) | the only `std.Thread.spawn` calls in `VP` are the three test fixtures (`:12302`, `:12412`, `:13165`), now on `thread_stack.config` (140e512323, T3075) | grep of the area's files: no other spawn outside a test (`git_run.zig:536` is inside a test) | none |
| V26 | **fixed** by 128e8e861 (T3043) (high) | by offset | no hunk | none |
| V27 | still open (high); PA-V46 rides on it | `VP:5227`, `:5136-5142`, `:5225`, `:5120`, `:4957`, `:7503` | `:5227` read: `if (self.snap_in_flight_since_ms != null) return;`, before the resets at `:5229-5230` | T3145 unchanged |
| V28 | still open (high) | `VP:7355-7369` | read: `wakeForWork` (`:7362`) then `web.reload()` (`:7368`) | T3146 unchanged |
| V29 | still open (inferred, as before) | `viewer_process.zig:61-65` (no diff) | as audit-9 | T3147 unchanged |
| V30 | **fixed** by 1df5854c1e (T3049) (high) | `VP:1938-1942`, `:8140-8142`, `:1926`, `:1950` | by offset | none |
| V31 | still open (high; cost i) | `VP:1211-1232` | by offset; the worker files and `worker_pool.zig` have no diff | T3311 unchanged |
| V32 | still open (high; cost c) | `VP:8280-8292`, `:1459-1498`, `:5223`, `:1086` | `:8282` read: `alloc(u32, n + n / 4)` | T3310 unchanged |
| V33 | still open (high; cost i) | `VP:1530`, `:6669-6686`, `:1476`, `:5010` | `:1530` and `:6686` read | T3312 unchanged |
| V34 | still open (high; cost i) | `VP:1502-1506`, `:1513`, `:1491`, `:1899`, `:3663`, `:1847`, `:1861-1864` | `:1504` read: `statFile` | T3250 names it |
| V35 | still open (high; cost c) | `VP:6706`, `:3963-3968`, `:1235-1238` | `:6706` read | T3313 unchanged |
| V36 | still open (high; cost c) | `VP:3891-3908`; `ViewerImageDecode.zig:144-149`; `viewer_content.zig:742`, `:748` | by offset | T3314 unchanged |
| V37 | still open (high; cost i) | `VP:5115-5134`, `:4967`, `:4976-4994` | read: decode (`:5115`) before `exactFits` (`:5120`) | T3874 unchanged |
| V38 | still open (high; cost c) | `VP:5324-5329`, `:8397-8439`; `viewer_glass.zig:79-90` | `:5329` read: `paintGrownStrips` in every `syncBounds` | T4134 unchanged |
| V39 | still open (high; cost c), knob-gated | `VP:6160-6243`, `:6261-6269`, `:6364-6386`; `Window.zig:19074-19104`; `comp_drag.zig:371-375` | by offset; `Window.zig` unchanged there | T4135 unchanged |
| V40 | still open (high; cost i), knob-gated | `VP:6211`, `:6434-6439`; `viewer_cards_comp.zig:67-74`; `Window.zig:2117-2123` | by offset | T4135 unchanged |
| V41 | still open (high; cost i), knob-gated | `VP:7409-7421`, `:7478-7508`, `:6669-6686`; `Window.zig:20566` | by offset | T4135 unchanged |
| V42 | still open (high; cost i), default path; **route changed** | `Window.zig:22888-22889`, `:22976-23005`, `:23044-23059`, `:23100-23105`; `VP:5356-5372`, `:5311-5312` | read whole, see below | recorded in T4134 (todo); re-point its cites |
| V43 | still open (high; cost i), knob-gated | `VP:6465-6484`, `:6495-6505`; `viewer_toc_place.zig:483-489`, `:508-514` | by offset | recorded in T4135 (todo) |
| V44 | still open (as audit-9; cost i) | `src/viewer/assets.js:58-68` (no diff); `VP:4206-4211` | no diff in `src/viewer/` | T4199 (todo) |
| V45 | still open, failure path (as audit-9; cost c) | `src/viewer/assets.js:55`, `:63-66` (no diff); `VP:4266` | no diff | T4199 (todo) |
| V46 | still open (medium, as audit-9) | `VP:5102-5108`, `:5147-5152`, `:5227`; `Window.zig:8418`, `:9186-9194`, `:9204-9225`, `:14288`, `:14832`, `:7078-7079` | read: the unchanged return at `:5107` is before `snap_dirty = true` (`:5142`) and the `PostMessageW` at `:5147` | T4215 (todo, P2) |
| V47 | still open (high on the mechanism, medium on the sizes) | `whats_new_notes.zig:130`, `:168-171`, `:445`, `:513-545`, `:559-576` (no diff) | no diff | T4214 (todo, P3) |

**Totals for V01 to V47:** 19 fixed (V01, V03 to V09, V11, V13, V16, V17,
V19, V20, V22, V23, V25, V26, V30), 6 fixed (incomplete) (V12, V14, V15, V18,
V21, V24), 20 still open (V27 to V29, V31 to V47), 0 changed, 2 wrong (V02,
V10). No verdict differs from audit-9.

### PA-V42: same cost, different route for a left or top grow

The cost is one extra `put_Bounds` per viewer per predicted grow step
(`ViewerPane.preSizePage`, `:5370`), on the GUI thread, which makes the
browser lay the page out at a size one step ahead. That is unchanged.

What changed (1ea63696ce): with the moved latch on, `pendingClient` no longer
refuses a left or top edge step (`resize_prelayout.zig:71`,
`if (!in.moved and ...) return null`), so such a grow does not take the
`movedGrowClient` branch (`Window.zig:22879-22882`) any more. It takes the
full pre-layout, records its step at `:22888-22889`, and the prediction after
`WM_SIZE` (`:26069`, `predictViewerPages`) sizes the page ahead as before.
The `WM_WINDOWPOSCHANGING` pre-size (`preSizeViewerPages(hwnd, mc, ...)` at
`:22881`) is now reached only when the moved latch is off or the burst knob
is on (`.moved = movedLatchOn() and !burstOn()`, `:22875`). So a left or top
grow asks the browser for at most one size ahead per step, where it could
ask for two before. Counted as still open, not changed: the per-step
`put_Bounds` is the finding and it is still there.

## Fix-commit review

No commit in the range fixes a PA-V item. The three that reach a viewer:

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 140e512323 | T3075 | a background job's thread no longer commits 16 MB | in area V it reaches test fixtures only; the shipped viewer never spawned a bare thread (PA-V25 was already fixed by removal) | none |
| cc77393d2e | T4154 | a right-edge grow keeps the page in step with the frame: 2 to 4 bad frames of about 62, was 15 to 17 (q) | read; the mechanism is a timed wait on the GUI thread before the frame change | PA-V48 |
| 1ea63696ce | T3968 | every edge step is laid out ahead, held and released in step: 0/1/1/3 bad frames of about 62 (q) | read; it puts every edge step of every window through the same hold and the same wait, and moves the pre-layout pass into `WM_WINDOWPOSCHANGING` for shrinks and left or top steps | widens PA-V48. No new work inside `ViewerPane`: one host move and one `syncBounds` per viewer per step, as before, now at the release (`Window.zig:12330-12332`, `:23259-23261`) instead of inside the pass |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V48 | P3 | `Window.zig:23180-23224`, `:22909-22913`, `:22931-22934`, `:26117-26119`; `resize_burst.zig:146-170` | on every held edge-drag step the GUI thread spins on `QueryPerformanceCounter` until the release will land 0.3 to 5.5 ms ahead of a compose: up to 5.1 ms per step at 120 Hz and up to 13.5 ms at 60 Hz (c), a full core for that time, in every window whether or not it holds a viewer. Default-on since this range | take the guard only when the active tab shows a viewer (after a film of a terminal-only scene with the hold on and the guard off); wait on a high-resolution timer for all but the last millisecond; film 60 Hz before keeping the band there |

### PA-V48: every edge-drag step busy-waits on the GUI thread for up to a compose period (P3)

Introduced as the default by cc77393d2e (T4154, right or bottom grow) and
widened to every edge step by 1ea63696ce (T3968). Before this range the guard
existed behind `GHOZTTY_RESIZE_GROW_LATCH` and was off.

**The path.** `WM_WINDOWPOSCHANGING` runs the pre-layout and then the guard
(`Window.zig:26117-26119`):

```zig
window.prelayoutForPos(wp);
// T4154: a held grow keeps a latch out of the frame change.
window.growLatchGuard(hwnd);
```

`prelayoutForPos` now holds every step with no env set (`:22909-22913`):

```zig
const grow_latch = !burst and edge_grow != null and growLatchOn();
const shrink_latch = !burst and edge_grow == null and shrinkLatchOn();
const at_frame = grow_latch or shrink_latch or
    (!burst and commitAtFrame() and (edge_grow == null or growHoldOn()));
self.frame_hold_grow = grow_latch or shrink_latch;
```

All three switches are on unless their variable is exactly `"0"`
(`:23128-23170`), and `.moved = movedLatchOn() and !burstOn()` (`:22875`)
lets a left or top step in. `frame_hold` is set at `:22933` with no test for
a viewer in the tab. The guard then waits (`:23204-23219`):

```zig
if (wait > 0) {
    ...
    // Spin: bounded by one compose period, far finer than the timer
    // tick.
    const until = now + wait;
    while (true) {
        var t: i64 = 0;
        _ = w32.QueryPerformanceCounter(&t);
        if (t >= until) break;
        std.atomic.spinLoopHint();
    }
}
```

and `releaseWait` sets the length (`resize_burst.zig:166-169`):

```zig
if (ahead >= lo and ahead <= hi) return 0;
// Too early (`ahead > hi`): wait until `aim` ahead of this compose. Too
// late (`ahead < lo`): aim at the next one instead.
const wait = if (ahead > hi) ahead - aim else ahead + c.period - aim;
```

with `lo` 0.3 ms, `hi` 5.5 ms, `aim` 3.5 ms (`:146-150`).

**Cost (computed from those lines, not measured).** `ahead` is in
`[0, period)`. The longest wait is `lo + period - aim`: 5.1 ms at 120 Hz
(period 8.33 ms), 13.5 ms at 60 Hz (period 16.67 ms). A step whose release
would land in the band waits nothing; the band is 5.2 ms wide, which is 62%
of a 120 Hz period and 31% of a 60 Hz one. If the phase of a step against
the compose were uniform, the mean wait would be about 1.3 ms per step at
120 Hz and about 5.3 ms at 60 Hz; real steps are not uniform, since each
wait lines the next step up, so those means are an upper guide only. The
wait is a spin, so the window thread holds a core at 100% for its length and
handles no other message. The compose clock is read once per step
(`composeClock`, `:23324-23352`: two `dcomp.dll` calls), which is small.

Quoted, for the older guard only (T4154, 2026-12-06, bound 6.3 ms): "viewer
grow step 7.4 ms (134 fps) against 5.6 ms shipped", 26 of 40 viewer-scene
steps waited, 6 of 40 in a terminal-only scene. The task budgets the new
guard at "the latch-off step plus one 120 Hz compose" and records no measured
step time for it, and none for a shrink or a left or top step.

**What the audit cannot say.** Whether the wait is needed in a window with no
viewer. The band comes from a 120 Hz film of a viewer scene: "every bad
frame (the page a step BEHIND the frame) had its release 6.1 to 8.3 ms ahead
of that compose - early enough for the frame, too late for the page, which
needs about 8.7 ms" (`resize_burst.zig:138-141`). T3968's films score the
terminal and the chrome too, and do not separate the hold from the guard, so
the guard may or may not be doing work for a terminal-only window. And
nothing was filmed at 60 Hz: the one test on the constants is "fit a 120 Hz
period" (`resize_burst.zig:335-339`), and a 60 Hz display, a common laptop
setting, gets the same band with a wait bound 2.6 times longer.

**Trigger:** dragging any edge of any window, on every mouse step of the
drag, with default settings.

**Fix, in order of size.**

1. Film a terminal-only scene with the hold on and the guard off. If it is
   clean, run the guard only when the active tab has a visible viewer; the
   probe `preSizeViewerPages` already has (`:22982-22988`) is that test.
2. For a wait over about 1.5 ms, block on a high-resolution waitable timer
   for all but the last millisecond and spin the rest, so the core is free
   and the pane renderers the step just asked to draw are not competing with
   a spinning window thread.
3. Film 60 Hz. If the page's lead time there is not the 120 Hz one, scale
   the band with the period or cap the wait.

**Risk:** the frame counts T4154 and T3968 closed on are the user-visible
result and outrank the wait; any change needs the same night film. A timer
that wakes late misses the band, which is why the fix keeps a final spin.

**Confidence:** high on the code path and the bounds; medium on the size per
drag (the phase distribution was not measured, and the step times quoted are
for the older guard).

**Priority:** P3. Bounded, only inside an edge drag, and the price of a
visual result the task chose on purpose. The 60 Hz case is the part most
worth a run.

## Checked and found clean

- **The hold adds no viewer work per step.** With `frame_defer_moves` set,
  `placeLeaf` records a shown viewer host's rect instead of moving it
  (`Window.zig:12330-12332`, `deferFrameMove` `:12338-12353`: one linear
  search of at most 64 entries), and `releaseFrameHold` moves them in one
  `BeginDeferWindowPos` batch (`:12357-12370`). The host's `WM_SIZE` then
  runs `syncBounds` once, as it did when the pass moved the host itself.
- **No second layout pass for the newly pre-laid steps** in the grid:
  `prelayoutForPos` records `prelayout_laid` (`:22942-22945`) and
  `finishPrelaidSize` (`:23488-23516`) answers the `WM_SIZE` with a desk
  paint or a validate only. A hero or zoomed tab is left out on purpose
  (`:22942`) and lays out twice per step; that was already true of a right or
  bottom grow and now holds for every edge step. Area W's to size.
- **The redraw in `releaseFrameHold`** (`:23270-23272`,
  `RDW_UPDATENOW | RDW_NOCHILDREN`) runs only when a deferred move was made
  without `SWP_NOREDRAW`, that is when the window has a redirection surface
  (`place_extra_flags`, `:9961`). It paints what the move uncovered, which
  the queued `WM_PAINT` would have painted anyway; it is moved, not added.
  This audit did not establish which hosting is the default.
- **The latch switches** are read once each into a file-level optional
  (`:23118-23170`), through an 8-byte stack buffer; no heap, no per-step
  environment read.
- **`dropViewerPagesAhead` on every non-grow step** (`:23046-23048`,
  `:23061-23065`) is one loop over the tab's panes; `dropPageAhead` returns
  at once when no page is ahead (`ViewerPane.zig:5380`).
- **`resize_trace.line` in the guard** is behind `resizeTraceOn()`
  (`:23206`, `:23245`).
- **T3075 in the viewer:** only test fixtures changed; the `worker_pool`
  the three viewer workers share has no diff.

**Not covered:** every size and time above that is not marked quoted (needs
a run). The guard's real wait per step under the release band, at 120 Hz and
at 60 Hz, and whether a terminal-only window needs it (PA-V48). The step
cost of a shrink or a left or top step now that it is pre-laid and held.
What audit-9 listed as not covered (how often a capture is still in flight
at release, PA-V27 and PA-V46; the heap the wrap cache holds, PA-V47; the
compositor-side costs). `src/viewer/` was not re-read; it has no diff.

## Other areas

- **Area W:** PA-V48 lives in `Window.zig` and `resize_burst.zig` and costs
  a terminal-only window the same; it is filed here because the band it aims
  at is the web page's. The double layout pass per edge step in a hero or
  zoomed tab, now for every edge and direction, is W's as well.
- **Mac seat:** T4206 and T3057 are unchanged (todo).
- **Linux seat:** nothing in this range touches the GTK viewer.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 25 of 47 | 6 | 20 | 0 | 2 | 1 |

- **Fixed (all rounds):** 25 of 47. Nineteen complete: V01, V03 to V09, V11,
  V13, V16, V17, V19, V20, V22, V23, V25, V26, V30. **None new this round:**
  no PA-V task was closed between f049aa58e2 and 2c97a82107.
- **Incomplete:** 6. V12 (T3250), V14 (PA-V27, T3145), V15 (T4199), V18
  (T4217), V21 (T4207), V24 (T4214). Every remainder now has a task.
- **Still open:** 20 (V27 to V29, V31 to V47). V42's left-grow route changed
  (1ea63696ce) with the cost as it was; V46 (T4215) and V47 (T4214) are
  audit-9's new items, untouched.
- **Changed:** 0.
- **Wrong:** 2 (V02, V10), as audit-9.
- **New:** 1. V48 (P3, from cc77393d2e T4154 and 1ea63696ce T3968: a
  GUI-thread spin of up to 5.1 ms at 120 Hz and 13.5 ms at 60 Hz before
  every held edge-drag step, in every window).

Counts: 19 fixed, 6 incomplete, 20 still open, 0 changed, 2 wrong, 1 new.

**Verdicts that differ from audit-9:** none.

**Task actions:**

- New task (P3): PA-V48, "an edge drag spins the window thread for up to a
  compose period on every step, in windows with no web page too, and the
  release band was only filmed at 120 Hz". It should carry the three checks
  above and name T4154 and T3968 as the films to hold.
- Re-point cites by the offset table (`ViewerPane.zig` +1; `Window.zig` +2
  to +6 in the pre-size functions): T3145, T3146, T3250, T3310 to T3314,
  T3874, T4134, T4135, T4199, T4215, T4217.
- T4134: note that a left or top grow now reaches the prediction through the
  full pre-layout (PA-V42).

**Open P0/P1 in area V:** none. Open work is P2 (T3145 to T3147, T3250,
T3310, T3311, T4215) and P3 (T3312, T3313, T3314, T3874, T4134, T4135,
T4199, T4207, T4214, T4217, PA-V48).
