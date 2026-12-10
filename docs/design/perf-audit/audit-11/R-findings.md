# Audit-11, area R: renderer and GPU (T4238)

- **Area:** R, renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device, and this round
  `App.zig` and `display_state.zig` for the display-asleep hide)
- **Date:** 2026-12-10
- **Audit: audit-11, a re-audit of `../audit-10/R-findings.md`**
  (PA-R01..PA-R40)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107; `src/` at HEAD
  d7f785e597 is identical)
- **Input:** `../audit-10/R-findings.md`, `../audit-10.md`, the task files
  under `docs/design/windows-parity-tasks/`, `../audit-9/R-findings.md` and
  `../audit-1/R-findings.md` for older cites

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is *quoted* (from a commit or
task), *computed* (from the code) or *inferred*, and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 files).
2. The full diff of every area file that changed was read:
   `renderer/Thread.zig`, `renderer/generic.zig`, `renderer/opengl/Target.zig`,
   `apprt/win32/Surface.zig`, `hero_snap_schedule.zig`, `display_state.zig`
   (new), `App.zig`, `Window.zig`, `chrome_comp.zig`, `resize_burst.zig`,
   `PaneDesk.zig` (a comment only).
3. For each PA-R id: its task file's front matter (`status:`, `commits:`).
   The bodies of T3112, T3141, T3142, T3144 and T4240 were read in full for
   their measurements.
4. Every id that is not closed had at least one cited line re-read at HEAD.
   `OpenGL.zig`, `gl_comp_present.zig`, `gl_window_presenter.zig`,
   `WindowPresenter.zig`, `storage_trim.zig`, `wake_coalesce.zig`,
   `busy_light.zig` and `gl_pixel_format.zig` have no diff in the range, so
   audit-10's line numbers hold there; they were still read at the cited
   lines.
5. New findings from area code changed since 2c97a82107, from what a fix
   commit left behind, and from one path the new display-asleep state makes
   long-lived (PA-R42).

Confidence per row: **high** = cited lines read at HEAD and the mechanism
traced; **medium** = lines read, but a runtime fact (driver, DWM, thread
timing) decides the size. Ids audit-8 already had as fixed were not traced
again line by line.

## What moved since audit-10

65 commits. Six change renderer or presenter behaviour; four of them close or
measure a PA-R id.

| Commit | Task | PA id | What |
|---|---|---|---|
| e2ced74c0c | T3142 | R21 | a released (or new) frame's 1x1 placeholder is really 1x1; the release log and `frameMemory` count the storage a target holds |
| a32359b6ee | T3144 | R22 (= W19) | hero mode keeps each tile's snapshot landing buffer between its 150 ms captures |
| 258f9f9123 | T3141 | R20 (= C20) | the first frame after a release is timed against the frame after it; decision: no change to the release |
| b48554a625 | T3112 | none (T3103 follow-up) | the unchanged-frame safety bound is 30 s, not 500 ms, while the frames are released |
| 3f7c806510 | T4240 | none (P1, found by T3116) | with the monitor asleep every window is held hidden, as in a locked session |
| 108c4a51cc | T3124 | (area M) | `FlatDesk`'s shadow gives its slack back after a maximize; `fit` became the file-level `fitList` in `chrome_comp.zig` |
| c079004423 | T4229 | touches R40 | a held edge step's span guess is 3.0 ms (was 1.5), the drag's first step guards 4.5 ms and is left out of the estimate |
| cb15a776e1, 0453ad6de3 | T3143, T3117 | (area W) | merged-chrome invalidation split at the seam; tab title widths cached. `Window.zig` only; not this area's ids |
| f77bdb51a5 | T3149 | (area C/M) | the font index builds on its own thread; `App.init` calls `font_discovery.prewarm()`. Not read here beyond that call |

Measurement-only commits with no `src/` change in the area: 8d0ff4540f and
37a7645b96 (T3116), bd6645ebea (T3119), 0b17e38bdf, 08d5d5c7dd, 6938e5a515
(T3123), 7818d48345 (T3120).

Line shifts in cited files:

- `renderer/generic.zig`: +3 below `:256`, +10 below `:1431`, +23 below
  `:1452`, +24 below `:2359`, +44 below `:2382`, +47 below `:2597`.
  `FrameState.init` is `:513-576`, `releaseAtlases` `:622-643`, `setVisible`
  `:1395`, `idle_release_ns` `:1471`, `releaseFramesNow` `:1592-1661` (the
  released-first return `:1600-1606`), the `trimAtlases` call `:2058`,
  `needs_redraw` `:2355-2360`, `storageTrimResolve` `:2373`, the empty color
  atlas branch `:2578-2588`.
- `renderer/Thread.zig`: +1 below `:146`; below `:1014` the present decision
  was rewritten. `trimCallback` is `:732-745`, the wait-error return
  `:828-831`, `consume` `:837`, `hiddenWake` `:849-855`, the capped-pane
  timer `:862-867`, the hidden return `:955-958`.
- `apprt/win32/Surface.zig`: +5 below `:711`, +8 below `:3072`, +9 below
  `:3101`, +11 below `:3271`, +12 below `:3297`. `setupGlPixelFormat` is
  `:2015-2029`, `setPace` `:2126-2133`, `snapRequest` `:3061-3090`,
  `heroSnapTick` `:3096-3109`, `windowMinimized` `:3120`, `heroSnapPublish`
  `:3243-3279`, `releaseSnapshot` `:3287-3309`, `keyCallback(event)` `:6551`,
  `keyModeSnapshot` `:7687-7695`.
- `apprt/win32/Window.zig`: +1 below `:271`, +6 below `:720`, +9 below
  `:957`, then the T3143/T3117 hunks. `applyView` is `:5360-5364`, `syncPace`
  `:5372-5384`, `applyOcclusion` `:5386-5403`, `refreshOcclusion`
  `:5412-5418`, `showTabIndex` `:5433`, `heroSnapTick` `:9107`, `inUse`
  `:11013`, `inUseChanged` `:11020-11026`, the busy light pass `:11042-11054`,
  `lightsSinkUpload` `:17114-17132`, `chromeIdleTrimTick` `:18916-18925`, the
  held-step latches `:22951-22955`, `growLatchGuard` `:23222-23269`, the
  idle-trim `WM_TIMER` case `:26017-26019`, `WM_ACTIVATE` `:26739-26775`.
- `apprt/win32/App.zig`: `VISIBILITY_POLL_MS` is `:385` (was `:383`).
- `apprt/win32/chrome_comp.zig`: `Overlay.fit` is gone; `fitList` is
  `:640-656`; `FlatDesk.ensure` `:686`. `IdleTrim`, `commit`, `armIdleTrim`
  and `idleTrimTick` are the same code at `:1794-1830`.

Task state at HEAD: T3141, T3142, T3144, T3112, T3124 and T4240 are `done`
with the commits above. Still `todo` with `commits: []`: T4064, T4065, T4066,
T3298, T3299, T3300, T3862, T3863, T3864, T3865, T4123, T4124, T4127, T4128,
T4129, T4137, T4186, T4187, T4212, T4067, T4181, T4221, T4223, T4226, T4227,
and the three audit-10 filed: T4234 (PA-R38), T4235 (PA-R39), T4231
(PA-W33 = PA-V48, which is PA-R40). T2979 stays `skipped`; T4220 and T4229 are
`blocked` on the night window. Follow-ups filed by this week's fixes: T4239
(a title-only pane never idles; P2), T4241 (no harness for the display-asleep
hide; P2), T4243, T4245 (all `todo`).

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-8 | 8d2be0f7b. | T2967 closed |
| R02 | **fixed** (high) | as audit-8 | 29302f08c, 1cde0416f. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:550-557` (per-pane `makeCurrent`, re-read), `:1438`; `generic.zig:513-576`, `:622-643` | Each pane still has its own context, programs and atlas copies. No diff touches it. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** (high) | as audit-8 | 2cdc77abe. Its hidden-pane case was never part of the fix: PA-R42 below. | T2970 closed |
| R05 | **fixed** (high) | as audit-8 | 5672c7165. | T2971 closed |
| R06 | **fixed** (high) | as audit-8 | 60ae989a0. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-8 | 396aac1db. Its idle caveat (R20) is now measured. | T2973 closed |
| R08 | **fixed** (high) | `OpenGL.zig:1511-1517`, `:1570-1575` (re-read) | 6711c4e45, f2ae0f7506. File unchanged. | T2974 closed |
| R09 | **fixed (incomplete)** (high) | `generic.zig:1600-1606` (re-read); `OpenGL.zig:1979-2009` (re-read); `gl_comp_present.zig:1092-1105` (re-read) | Unchanged: a pane that idled before it was hidden still returns before `hiddenTargetsReleased(true)`. T4240 makes this the usual case for a display going to sleep: by then nearly every pane has idled, so the swap chains stay whole through the night. | T3091, T3092 done; T4221 todo, P2 |
| R10 | **fixed (incomplete)** (high for the code) | `generic.zig:2578-2588` (re-read); `font/Atlas.zig` unchanged | 12194a466d. The remainder is R03's. | T3110 done; rest on T4064, T4066 |
| R11 | **fixed** for the composition path (high) | `OpenGL.zig:2020-2030` (re-read) | face99a07e. T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-8 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement, as audit-9 (high for the code) | `generic.zig` glide backdrop code, +44/+47 | No hunk in it. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-8 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2015-2029` (re-read) | 69b5de77f6. Side effect R32 open. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/Window.zig:9107-9121` (re-read: the heartbeat returns for an occluded or minimized window) | d7f9df951c. | T2982 closed |
| R17 | **fixed** (high) | as audit-8 | d6732bc4da. | T2983 closed |
| R18 | **fixed** (high) | `storage_trim.zig:156-166`, `:188-194`; `generic.zig:2373` (all re-read) | f2ae0f7506. | T3096 done; T4223 todo |
| R19 | **fixed** (high) | `generic.zig:2502-2527` (re-read) | 7c98db7b80. | T3098 done |
| R20 | **changed**: measured and closed by decision; no code fix (high for the code, the size is *quoted*) | `generic.zig:2386-2402`, `:2600-2602` (the timer), `:2355-2368`, `:2406-2413` | 258f9f9123 (T3141). *Quoted*: first frame after an idle release 2.4-3.5 ms, the frame after it 1.1-1.7 ms, so the release costs about 1.0-1.9 ms, Debug build, four 630x404 panes. Under the task's 2 ms bar, so the release stays. Two limits on the number, and what the timer itself costs, are below. | T3141 done. PA-R41 new |
| R21 | **fixed** (high) | `renderer/opengl/Target.zig:34-42` (`capacityFor`), `:97-103` (`storageBytes`); `generic.zig:1433-1436`, `:1446`, `:1612`; `generic.zig:589-601` (`FrameState.resize` makes a new target, so the release does not shrink in place) | e2ced74c0c (T3142). `capacityFor(1, true)` is 1. *Quoted*: the release log now reads `targets=1536KB` for a 630x404 pane, the 768x512 bucket really held. Real sizes still round up to 256: that is T2577's design, and R08's trim covers what it keeps. | T3142 done |
| R22 | **fixed** (high) | `apprt/win32/Surface.zig:3104` (`snap_repeating = true`), `:3276-3277` (`keepLandingBuffer`), `:3300` (cleared); `hero_snap_schedule.zig:95-97` | a32359b6ee (T3144). *Quoted*: 0 allocations in a quiet 2 s carousel window, 13 with the keep disabled. One by-design remainder below. | T3144 done |
| R23 | **still open**, one more state reaches it (high mechanism, medium size) | `renderer/Thread.zig:837` (`consume`), `:849-855`, `:862-867`, `:955-958` (all re-read) | Unchanged code. Since T4240 a display asleep puts every pane of every window in the hidden state, so each output batch of a pane streaming through the night wakes its renderer for nothing. | T3298 todo, P2; re-cite (+1) |
| R24 | **still open** (high) | `renderer/Thread.zig:828-831` above `:837` (re-read) | Unchanged. | T3299 todo, P3 |
| R25 | **changed**: larger, as audit-10 (medium) | `gl_comp_present.zig:438-447` (re-read), `:1096`, `:1147-1148` | File unchanged. Still untimed. | T3300 todo, P3 |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26766-26769` (`WM_ACTIVATE` -> `inUseChanged`), `:11020-11026`, `:5372-5384`; `apprt/win32/Surface.zig:2126-2133`; `src/Surface.zig:4839-4847`; `renderer/Thread.zig:497-499` (every message but the blink reset forces a frame) (all re-read) | Unchanged code at moved lines. T3112 does not help here: a pace message is a forced frame, and a force presents over released frames at once. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5380-5384` (active tab only), `:5433` (`showTabIndex`), callers of `syncPace` `:5363` and `:11025` only (re-read); `apprt/win32/App.zig:385` | Unchanged. | T3863 todo, P3; re-cite |
| R28 | **still open** (high mechanism, medium size) | `renderer/gl_comp_present.zig:448-452`, `:494-500` (re-read) | File unchanged. | T3864 todo, P3 |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2088-2095` (re-read); `WindowPresenter.zig` unchanged | Unchanged. | T3865 todo, P3 |
| R30 | **changed**: smaller, as audit-10 (high mechanism) | `renderer/Thread.zig:732-745`; `generic.zig:2355-2382`; `OpenGL.zig:1570-1575`; `storage_trim.zig:156-166`, `:193` (all re-read) | Nothing moved but the lines. T3112's longer bound applies only to an unchanged, unforced frame, and the trim frame is forced, so the sequence audit-10 gave still holds. | T4123 todo, P2; still needs the retitle audit-10 asked for |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2268-2286` (`snap_rbo`), `:2313-2320` (`snap_pbo`), `:1979-2009`, the only frees at `:1096-1101` (re-read) | Unchanged. T3144 changes only the CPU landing buffer. | T4124 todo, P2 |
| R32 | **still open** (high mechanism) | `apprt/win32/Surface.zig:2018-2025`; `gl_pixel_format.zig:69` (re-read) | Unchanged. | T4127 todo, P3; re-cite (+5) |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:392`, `:404-407` (re-read) | File unchanged; opt-in path. | T4128 todo, P3 |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:286-287`, `:304-307` (re-read) | Unchanged. | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | `apprt/win32/Window.zig:11042-11054` (the pass clips to `lightBounds()`, one box), `:17114-17132` (`lightsSinkUpload`) (re-read); `busy_light.zig` unchanged | The `chrome_comp.zig` hunks (T3124) do not touch the lights' upload. | T4186 todo, P2; re-cite |
| R36 | **still open** (high sequence, medium trim cost) | `apprt/win32/chrome_comp.zig:1794-1830` (`armIdleTrim` after every commit, `idleTrimTick`), `apprt/win32/Window.zig:18916-18925`, `:26017-26019` (re-read) | Same code, moved. | T4187 todo, P3; re-cite |
| R37 | **still open** (high for the cycle count) | `apprt/win32/Surface.zig:6427` (`keyModeSnapshot` before the mode check), `:6551` (`keyCallback(event)`), `:7687-7695` (re-read) | Unchanged at moved lines. | T4212 todo, P3; re-cite |
| R38 | **still open** (high mechanism) | `renderer/generic.zig:2058` (the only caller, re-read); `renderer/Thread.zig:955-958` | Unchanged. T4240 widens it the same way it widens R23: with the display asleep no pane builds a frame, so an atlas grown just before the display slept stays grown until it wakes. | T4234 todo, P3; re-cite (`:2035` is `:2058`) |
| R39 | **still open**, one more trigger (high that the calls happen, low for their size) | `renderer/generic.zig:1395-1414` (`setVisible(false)` releases at once), `:1650`; `OpenGL.zig:1993-1995`; `gl_comp_present.zig:1096`, `:1147-1148` (re-read) | Unchanged. A display going to sleep and waking is now a hide and a show of every active-tab pane in every window: for each pane that had drawn in the 3 s before, one `ResizeBuffers` down and one back up, all at once on wake. Still unmeasured; T3141's timer (`release-redraw frame drew`) now gives the number for free on any tab switch. | T4235 todo, P3 |
| R40 | **still open** (high for the spin and its bounds) | `apprt/win32/Window.zig:23222-23269` (the spin `:23257-23264`), `:22951-22955`; `apprt/win32/resize_burst.zig:173-177`, `:185-198` (re-read) | The spin and the band are unchanged. c079004423 (T4229) changes only the span the guard predicts with (`guardSpan`, `:131-134`; 3.0 ms default, 4.5 ms on a drag's first step), which moves where in the period a release is predicted to land, not the bound on the wait (*computed*: still at most one compose period minus the aim plus the lower bound). | T4231 todo, P2 (filed as PA-W33 = PA-V48) |

## Notes on individual items

### PA-R20: measured, closed by decision; what the number does not cover

T3141 added two `info` lines around every release (`generic.zig:2386-2402`):

```zig
const timed_start: ?std.time.Instant = if (after_release or self.time_next_draw)
    std.time.Instant.now() catch null
else
    null;
self.time_next_draw = after_release;
```

and stamps `rebuilt_ns` after the atlas sync (`:2600-2602`), before
`beginFrame`. Read against the code, the two numbers mean:

- "target+atlases ready" covers the render target re-create and both atlas
  uploads. It does **not** cover the shared D3D texture, its interop
  register or the swap chain's `ResizeBuffers` after a hidden release: those
  happen inside `beginFrame` (`gl_comp_present.zig:1144-1150`), after the
  stamp. They are inside the total.
- The total starts **after** `log.info("redrawing after ...")`
  (`generic.zig:2365`), so the one thing on the first keystroke's path that
  is not GPU work, a log line, is outside both numbers. See PA-R41.

Limits on the *quoted* 1.0-1.9 ms: it is a Debug build at 630x404. The target
and the shared texture are pane-sized, so a 4K maximized pane re-creates about
33 MB of each (*computed*: 3840x2160x4); whether that still lands under 2 ms
was not measured. The decision (keep the release) is sound for the measured
size; the log line is there to read the 4K number from any app log, and
nobody has. Not worth a task on its own; one line in T4235's measurement
would cover it.

### PA-R21: fixed

`capacityFor` (`opengl/Target.zig:34-42`):

```zig
if (!grow_only) return need;
if (need <= 1) return 1;
return (std.math.divCeil(usize, @max(need, 1), grow_bucket) catch unreachable) * grow_bucket;
```

Traced: an OpenGL release goes through `frame.resize(self.api, 1, 1)`
(`generic.zig:1635`), which is `api.initTarget(1, 1)` and a `deinit` of the
old target (`:598-600`), not `resizeInPlace`; so the placeholder is a fresh
1x1 renderbuffer and the old storage is deleted. The first frame back cannot
grow a 1x1 in place (`resizeInPlace` refuses anything wider than
`alloc_width`), so it allocates at the bucket as before. `targetBytes`
(`generic.zig:1433-1436`) is a comptime switch; no runtime cost.

### PA-R22: fixed; one small remainder by design

`heroSnapPublish` now keeps the landing buffer while `snap_repeating` is set
(`Surface.zig:3276-3277`); `releaseSnapshot` clears it (`:3300`). The flag is
written and read on the GUI thread only.

Remainder (*computed*, not a defect): `Window.releaseIdleSnapshots`
(`Window.zig:14491-14500`) skips a tab that is in hero mode, and the
heartbeat returns early for a hidden window (`:9116-9121`). So a hero tab
sent behind another tab, or a hero window that is covered or minimized, now
keeps one tile-sized landing buffer per tile on top of the tile's DIB, where
before the buffer was freed after each publish. A tile is thumbnail-sized, so
this is tens to a few hundred KB per tile, bounded by the tile count. If it
is ever wanted back: clear `snap_repeating` and free the buffers where the
heartbeat sets `hero_snap_held` (`Window.zig:9117-9120`).

### PA-R09, PA-R23, PA-R38, PA-R39: T4240 makes "hidden" the state of every pane for hours

Nothing in these four changed. What changed is how long and how widely their
precondition holds: `App.onDisplayState` (`App.zig:1668-1678`) sets
`display_off`, `nothingSeen()` (`:1682-1684`) feeds `pollVisibility`
(`:1701`), and every window's active-tab panes are told they are hidden.
A box left overnight with panes streaming is the case T4240 was written for,
and in that state:

- R23: each output batch still wakes its pane's renderer (now for all
  panes, not only background tabs);
- R38: a grown atlas is not trimmed until the display wakes;
- R09: panes that idled before the display slept (nearly all) keep their
  swap chains whole;
- R39: on wake every pane that did get the shrink grows its chain back at
  once.

None is new, and none comes near what T4240 removed (*quoted*: busy CPU with
the display off 46.6 cpu-s down to 2.7, resize 289% down to 20.9%). They are
listed so the four tasks say "display asleep" next to "background tab" when
they are picked up.

## Fix-commit review

- **e2ced74c0c (T3142).** Fixes PA-R21 as written (above). No new cost.
- **a32359b6ee (T3144).** Fixes PA-R22 (above). The added `log.debug` in
  `snapRequest` (`Surface.zig:3077`) is compiled out of a release build.
- **258f9f9123 (T3141).** Measurement only; the renderer's behaviour is
  unchanged except for two `info` lines per release and up to three
  `Instant.now()` calls on the two timed frames. The log lines are PA-R41.
- **b48554a625 (T3112).** `shouldPresent` (`Thread.zig:1030-1045`) now asks
  the renderer whether the next present is a full draw over released frames
  and, if so, uses a 30 s bound (`released_max_skip_ns`, `:1025`).
  - Does it do what it says? Yes for the case it names: an unchanged,
    unforced frame over released frames is skipped for 30 s, and a change or
    a force presents at once (`presentDecision`, `:1056-1068`). A pane in
    that state now cycles release/redraw every 33 s or so, not every 3.5 s.
  - New cost: `releasedOf` (`:1049-1052`) takes `draw_mutex` once per
    unchanged, unforced frame build (`generic.zig:1460-1464`). The render
    thread is the mutex's main holder; uncontended. Negligible.
  - What it could not show: *quoted* from the task, a pane running a title
    loop never reaches the idle release at all, on the old build or the new,
    so the cycle the fix guards against was not reproduced. That is T4239
    (todo, P2): something in each title-only chunk counts as a draw, so a
    pane with an animated title holds its three targets and atlas copies for
    as long as the title moves. Not a PA id; it is the larger half of what
    T3112 set out to save and should carry a `perf` PA cross-reference when
    it is picked up.
- **3f7c806510 (T4240).** Traced end to end: the message window registers
  for `GUID_CONSOLE_DISPLAY_STATE` (`display_state.zig:57-68`), `msgWndProc`
  parses `WM_POWERBROADCAST` (`App.zig:15916-15922`), `onDisplayState` sets
  the flag and polls, `pollVisibility` hides every window and parks the poll
  (`App.zig:1701-1711`), `Window.applyOcclusion` (`Window.zig:5386-5403`)
  tells each pane, and `renderCallback` returns before building anything
  (`Thread.zig:955-958`).
  - Does it do what it says? Yes. A pane added while the display is off is
    held (`PaneView.setVisible` checks `win.occluded`, `PaneView.zig:301-309`).
  - Bounded leftover: a **window** created while the display is off starts
    with `occluded = false` (`Window.zig:801`) and is hidden by the poll that
    `App.zig:8960` re-arms, up to 250 ms later. *Quoted* from T4240, a frame
    into a dark display took about 300 ms of two spinning cores; so an agent
    opening a window overnight can pay one such frame per window. Small; a
    new window could take `app.nothingSeen()` as its initial `occluded`.
    Recorded here, no id.
  - What it leaves running: PA-R42 below (the focused pane's blink timer,
    and a custom shader's draw timer).
  - No harness: T4241 (todo, P2).
- **108c4a51cc (T3124).** `fitList` (`chrome_comp.zig:640-656`) is the old
  `Overlay.fit` moved to file level and now also sizes `FlatDesk.shadow`
  (`:686-693`). The early return (`capacity <= 2 * n` or under 64K pixels of
  slack) comes before the environment lookup and the reallocation, so a drag
  step pays one `resize` as before. A shrink past half pays one allocation
  and one copy of the new size; the copy is of a shadow that `ensure` has
  just marked invalid (`:687`), so it copies pixels nobody reads. Once per
  maximize/restore; not worth an id.
- **c079004423 (T4229).** Pure arithmetic in `resize_burst.zig`
  (`guardSpan`, `foldStep`), unit-tested. See PA-R40's row. The films are the
  oracle and the task is blocked on the night window.
- **cb15a776e1 (T3143), 0453ad6de3 (T3117).** Area W. Read only to confirm
  they do not reach a pane's renderer: they change which GDI rectangle is
  invalidated and how tab titles are measured.

## New findings

### PA-R41: every idle release and the redraw after it write four `info` lines from the render thread, each a directory open, a file open, a write and a size query; one sits on the first frame's path and outside T3141's timer

- **Priority:** P3. **Confidence:** high for the lines and the sink's steps
  (both read at HEAD), low for the time they take. **From:** 258f9f9123
  (T3141) added two of the four; the other two are T3103's.
- **Where:** `src/renderer/generic.zig:1653` (`released {s} render targets`),
  `:2365` (`redrawing after a{s} {s} release`), `:2397`
  (`{s} frame drew in {d}us`, logged for the release-redraw frame and again
  for the frame after it); `src/main_ghostty.zig:438-491` (the Windows file
  sink), `:523-526` (`info` is compiled in for every build mode);
  `src/os/log_gate.zig:37-41` (the app's `info` lines go to the file).

  ```zig
  log.info("{s} frame drew in {d}us (target+atlases ready in {d}us)", .{
      if (after_release) "release-redraw" else "following",
  ```

  ```zig
  var dir = std.fs.cwd().makeOpenPath(dir_path, .{}) catch break :windows_file;
  defer dir.close();
  const file = openAppendW(dir, ...) catch break :windows_file;
  defer file.close();
  ...
  _ = file.write(msg_buf[0 .. stamp.len + body.len]) catch {};
  if (log_rotate.oversize(file)) log_rotate.rotate(dir);
  ```

- **Mechanism:** the sink has no handle kept open: each line looks up
  `LOCALAPPDATA`, opens (or creates) the log directory, opens the log file,
  writes, asks the file's size and closes both. All four lines are written
  with `draw_mutex` held (`generic.zig:1596`, `:2244`), on the pane's render
  thread. A pane goes through the cycle whenever it draws again after 3 s
  without drawing: an unfocused pane whose program prints every few seconds,
  a focused pane with a steady cursor after any pause in typing. The
  `redrawing after` line is written **before** the first frame back is drawn,
  so it is on the path of the first keystroke after a pause, and T3141's
  timer starts after it (`:2389`); the two `frame drew` lines are written
  after their frames.
- **Cost:**
  - *Computed*: per cycle, 4 lines, each about six system calls of which two
    are opens through the file system filter stack; one of them ahead of the
    frame the user is waiting for.
  - *Inferred*: an open plus append plus close on Windows is tens to a few
    hundred microseconds with a real-time scanner attached, so the line
    ahead of the frame is plausibly a visible fraction of the 1.0-1.9 ms
    T3141 measured without it. Not measured.
  - *Computed*: about 110 bytes a line with its stamp. Twenty panes each
    cycling every 5 s write about 1.8 KB/s, which fills the 4 MB sink
    (`log_rotate.max_bytes`, `os/log_rotate.zig:51`) in under 40 minutes, so
    with one rotated generation the log holds little more than an hour of
    history and everything else in it is pushed out by release lines.
- **Fix:** either (a) make the four lines `log.debug` and keep one `info`
  line only when the release-redraw frame is slow (say over 4 ms), which
  keeps T3141's "a regression is readable" goal; or (b) fix the sink for
  everyone: keep the log file handle open for the process (append mode,
  re-opened after a rotation), which removes two opens and two closes from
  every `info` line in the app. (b) is the same change PA-I25 (T3870) asks
  for in the agent's sink and could share its helper. In either case move
  the `redrawing after` line behind the frame.
- **Risk:** (a) the acceptance scripts that grep these lines
  (`idle-frame-release.ps1`, `hidden-window-memory.ps1`) run Debug builds,
  where `debug` lines are still written to stderr but not to the file sink
  (`log_gate.zig:38`); they would need the stderr capture or a seam. (b) a
  held handle must survive the rotation's rename, and the one-write-per-line
  rule (T270) must stay.
- **Duplicate elsewhere:** none known for the app's sink. PA-I25 is the same
  pattern in `agent_log.zig`.

### PA-R42: a hidden pane's own timers keep firing: the focused pane's cursor blink (about 1.7 timer wakeups and 1.7 renderer wakeups a second) and a custom shader's 8 ms draw timer (125 a second), for as long as the display is asleep

- **Priority:** P3. **Confidence:** high for the mechanism (read at HEAD),
  medium for reach: which pane still counts as focused while a display
  sleeps was read from the code, not observed. **From:** older than this
  round (audit-1 noted "only the blink timer keeps firing" under PA-R04,
  and T2970 fixed the steady-cursor half only); T4240 turns it from a
  moments-long state into an hours-long one.
- **Where:** `src/renderer/Thread.zig:1113-1117`, `:1225-1238` (blink),
  `:426-455` (`syncDrawTimer`), `:910-932` (`drawCallback`), `:667`, and the
  upstream comment at `:528-533`.

  ```zig
  fn cursorBlinkWanted(matters: bool, focused: bool) bool {
      return matters and focused;
  }
  ```

  ```zig
  t.flags.cursor_blink_visible = !t.flags.cursor_blink_visible;
  t.wakeup.notify() catch {};
  ```

  ```zig
  // Note that we're explicitly today not stopping any
  // cursor timers, draw timers, etc. These things have very
  // little resource cost ...
  ```

- **Mechanism:** neither timer looks at `flags.visible`. The blink timer
  runs for a focused pane whose cursor blinks; every tick flips the phase
  and notifies the wakeup, whose callback drains the mailbox and calls
  `renderCallback`, which returns at the hidden check (`:955-958`). The
  draw timer (custom shaders with animation; focused pane only by default,
  every pane with `custom-shader-animation = always`) re-arms itself every
  `DRAW_INTERVAL` = 8 ms and calls `drawFrame`, which returns at `:667`.
  A display going to sleep changes no focus: the foreground window keeps its
  focused pane, so that pane's blink timer (and its draw timer, with a
  shader) runs all night. A locked session or a minimized window takes focus
  away, which is why this was a short-lived state before T4240.
- **Cost:** *computed* from the intervals: blink, about 1.67 timer fires a
  second (600 ms period) and as many wakeup callbacks, on one thread per
  focused window; draw timer, 125 fires a second per animating pane, each a
  return at the first line. For scale, *quoted* from T3119: the driver's own
  idle floor on this box is about 84 wakeups a second, and T2991 parked the
  visibility poll to remove 4 a second in the same nothing-visible state.
  The blink half is small; the shader half is the larger one and affects
  only users with a custom shader.
- **Fix:** add visibility to both conditions. `cursorBlinkWanted(matters,
  focused, visible)`: the timer's own callback then disarms on its next
  tick, and `renderCallback` already restarts it after the first frame
  built once the pane is shown (`:973`). `syncDrawTimer`: skip when
  `!self.flags.visible`, and call it from the `.visible` message handler
  (`:501-534`) the way `.focus` does (`:554`).
- **Risk:** low. The first frame after a show must find the cursor in its
  "on" phase; the disarm path already sets `cursor_blink_visible = true`
  (`:1226`). Shared code: the Mac's display link already stops for an
  occluded view, so the change is behaviour-neutral there, but it is in
  `Thread.zig` and needs a Mac build.
- **Duplicate elsewhere:** none known. T4243 (todo) measures blink against
  driver wakeups with the display lit; this is the dark half.

The next free id is PA-R43.

## Checked and found clean

| Checked | Result |
|---|---|
| `releasedOf` / `presentRedrawsReleased` (T3112) | One uncontended `draw_mutex` take per unchanged, unforced frame build. |
| `presentDecision` with a forced frame over released frames | Presents at once; the 30 s bound applies only to unchanged and unforced. |
| `Target.capacityFor(1)` and the first frame back (T3142) | A release makes a fresh 1x1 target; the next draw allocates at the bucket, never grows the 1x1 in place. |
| `targetBytes` (T3142) | Comptime `@hasDecl`; GTK and Metal keep width x height x 4. |
| `snap_repeating` (T3144) | GUI thread only; cleared on every `releaseSnapshot`; a one-shot capture still frees after publish. |
| T3141's timer | `Instant.now()` only on the release-redraw frame and the one after it; nothing on an ordinary frame but one bool test. |
| A pane or tab added while the display is off (T4240) | Held by `PaneView.setVisible` through `win.occluded`. |
| `display_state.register` | One registration per process; `GHOZTTY_IGNORE_DISPLAY_STATE` read once. |
| Visibility poll while the display is off | Parked (`App.zig:1709-1710`); `WM_POWERBROADCAST` re-runs it. A `WM_SIZE` re-arms it for one tick, which hides and parks again. |
| `fitList` on a drag step (T3124) | Returns before the env lookup and the reallocation unless the list holds more than twice its need. |
| `guardSpan` / `foldStep` (T4229) | Integer arithmetic per held step; no new wait. |
| Renderer files with no diff | `OpenGL.zig`, `gl_comp_present.zig`, `gl_window_presenter.zig`, `WindowPresenter.zig`, `storage_trim.zig`, `wake_coalesce.zig`, `opengl/buffer.zig`, `link.zig`: cited lines read, as audit-10. |

## Not covered

- Nothing was measured. PA-R41's per-line time, PA-R42's wakeups, PA-R20 at
  4K, PA-R39's and PA-R40's sizes, PA-R38's frequency, PA-R30's held size,
  PA-R25's lock wait and PA-R35's CPU share all still need a box.
- Ids audit-8 held as fixed (R01, R02, R04..R08, R11, R12, R14..R17) were
  not traced again; R08, R11, R15 and R16 were read at their lines.
- `ViewerPane.zig`, `ViewerDiffProbe.zig`, `viewer_process.zig`,
  `webview2*.zig` (area V); `WindowsFontIndex.zig`, `font/discovery.zig`
  (areas C and M); `tab_title_width.zig`, `caption_layout.zig` and the
  T3143/T3117 hunks of `Window.zig` (area W); `agent/server.zig`,
  `activity_*.zig`, `relay_*.zig` (area I).
- Whether a viewer pane, the chrome compositor or the tab spinner stop with
  the display asleep (T4240 was read for terminal panes only).
- T4229's and T4230's films; T4220's pixel proof.
- macOS and GTK behaviour of the shared `Thread.zig` and `generic.zig`
  changes, beyond reading that Metal has no `presentRedrawsReleased`
  consumer difference (`releasedOf` is a comptime `@hasDecl`) and that GTK
  sets no `grow_only`.

## Summary

Counts over the 40 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 19 | 2 (R09, R10) | 17 | 4 (R13, R20, R25, R30) | 0 | 2 (R41, R42) |

- **fixed (all rounds):** 19 (R01, R02, R04, R05, R06, R07, R08, R09, R10,
  R11, R12, R14, R15, R16, R17, R18, R19, R21, R22). **New this round:** R21
  (e2ced74c0c, T3142) and R22 (a32359b6ee, T3144).
- **incomplete:** 2 of those 19 (R09: the idle-first pane, T4221; R10: the
  per-context remainder, on PA-R03's T4064 and T4066)
- **still open:** 17 (R03, R23, R24, R26, R27, R28, R29, R31, R32, R33, R34,
  R35, R36, R37, R38, R39, R40). R23, R38 and R39 are reached by one more
  state (the display asleep, T4240); R40's guard span changed (T4229), its
  spin did not.
- **changed:** 4 (R13 and R25 as audit-10; R30 as audit-10, T4123 still
  needs its retitle; R20 new: measured at about 1.0-1.9 ms and closed by
  decision, T3141, 258f9f9123)
- **wrong:** 0
- **new:** 2 (R41 P3: four `info` lines per release cycle through a sink
  that opens the file per line, one ahead of the first frame; R42 P3: a
  hidden pane's blink and draw timers keep firing while the display sleeps)

Fixed (all rounds) 19 / of which incomplete 2 / Still open 17 / Changed 4 /
Wrong 0 / New 2.

Line references in open tasks that moved:

- T4234 (PA-R38): `generic.zig:2035` is `:2058`; `Thread.zig:954-957` is
  `:955-958`.
- T4235 (PA-R39): `generic.zig:1411` is `:1414` (inside `setVisible`,
  `:1395`); the `OpenGL.zig` and `gl_comp_present.zig` cites hold.
- T4231 (PA-R40 = PA-W33 = PA-V48): `Window.zig:23180-23223` is
  `:23222-23269`; `:22909-22913` is `:22951-22955`;
  `resize_burst.zig:146-171` is `:173-198`.
- T3298 (PA-R23), T3299 (PA-R24), T4123 (PA-R30): `Thread.zig` cites below
  `:146` are +1.
- T3862, T3863 (PA-R26, PA-R27): `Window.zig` cites are `:26739-26775`,
  `:11020-11026`, `:5372-5384`; `App.zig:383` is `:385`.
- T4186, T4187 (PA-R35, PA-R36): `Window.zig:11042-11054`, `:17114-17132`,
  `:18916-18925`, `:26017-26019`; `chrome_comp.zig:1794-1830`.
- T4212 (PA-R37): `Surface.zig:6427`, `:6551`, `:7687-7695`.
- T4124 (PA-R31), T4127 (PA-R32): `Surface.zig` snapshot cites are
  `:3287-3309`; the pixel format call is `:2018-2025`.

Tracker corrections this implies: file PA-R41 and PA-R42 as P3 tasks;
retitle T4123 as audit-10 asked (its title is still the pre-T3096 one); add
"or the display is asleep (T4240)" to T3298, T4221, T4234 and T4235; give
T4239 a `perf` cross-reference to PA-R20/T3112.

Open P0/P1 in this area: none. PA-R35 (T4186) is the one a measurement could
still raise; T4221 remains the follow-up whose size is known to be large, and
T4239 (not a PA id) holds the memory T3112 could not reach.
