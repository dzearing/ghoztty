# Audit-7, area V: viewer panes (T4138)

- **Date:** 2026-12-07
- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page (`viewer_comp.zig`,
  `viewer_band_comp.zig`, `viewer_cards_comp.zig`, `viewer_uia_host.zig`),
  the nav bar, find card and contents card, What's New, diff/git-status
  viewers, page assets, screenshots, and the viewer workers
  `ViewerDocumentRead`, `ViewerResourceServe`, `ViewerImageDecode`)
- **Audit: audit-7, a re-audit of `../audit-6/V-findings.md`.**
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)
- **Input:** `../audit-6/V-findings.md` (PA-V01 to PA-V41), `../audit-6.md`
  for the PA-to-task map, T4140 and the tasks it handed on to (T4170, T4176,
  T4177, T4179), and the task files under `docs/design/windows-parity-tasks/`.
- **Baseline:** nothing was built, run or measured. Every cost below is
  marked quoted (from a task file or commit message), computed or inferred.

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git diff 20800f5d47 12df5318b0` was read whole for
`ViewerPane.zig` (446 diff lines), `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`viewer_band_comp.zig`, `viewer_cards_comp.zig`, `viewer_comp.zig`,
`viewer_toc_place.zig` and `worker_pool.zig`, plus the viewer hunks of
`Window.zig` (T4149, T4150, T4154) and `chrome_comp.zig` (T4094, T4095,
T4151, T4152), and `src/os/resourcesdir.zig` (T4175). Every audit-6 line
number in `ViewerPane.zig` was carried through the hunks to HEAD and the code
at the HEAD line was then read; where a region has no hunk the audit-6
reading stands and only the number moved. "High" means the cited lines were
read at HEAD and the mechanism traced; "medium" means the code was read but
the size of the cost depends on a runtime fact this audit did not measure.

## What moved since audit-6

`git diff --stat 20800f5d47 12df5318b0` over `Viewer*`, `viewer*`,
`webview2*`, `gdiplus_decode.zig`, `git_run.zig`, `hero_snap_schedule.zig`,
`worker_pool.zig`, `WhatsNewNotesView.zig`, `reload_gate.zig`,
`screen_capture.zig`, `src/viewer`, `src/renderer/gl_comp_present.zig`,
`scripts/perf-baseline.ps1`: 8 files, +528 / -53. `ViewerPane.zig` is 13696
lines (was 13488).

**Nearly all of it is the composition-hosted page**, which is still off by
default (`viewer_comp.zig:31-36`: an unset `GHOZTTY_VIEWER_COMP` returns
false). One change in the range reaches the default path: T4150, in
`Window.zig`.

**ViewerPane line numbers moved again.** The shift from audit-6's numbers is
0 up to `:478`, +8 to `:513`, +12 to `:2882`, +14 to `:4754`, +16 to `:5180`,
+21 to about `:5965`, uneven through the composition block
(`:5981-6480` at HEAD), +191 from there to the tests, +209 after.

Unchanged since audit-6 (no diff): `webview2.zig`, `ViewerDiffProbe.zig`,
`ViewerDocumentRead.zig`, `ViewerResourceServe.zig`, `ViewerImageDecode.zig`,
`ViewerNavBar.zig`, `viewer_glass.zig`, `viewer_scratch.zig`,
`viewer_content.zig`, `viewer_process.zig`, `viewer_suspend.zig`,
`viewer_toc_comp.zig`, `viewer_uia_host.zig`, `gdiplus_decode.zig`,
`git_run.zig`, `hero_snap_schedule.zig`, `WhatsNewNotesView.zig`,
`reload_gate.zig`, `src/viewer/*`, `src/renderer/gl_comp_present.zig`,
`scripts/perf-baseline.ps1`. `worker_pool.zig` changed in a comment only.

| Commit | Task | What it did in area V | Perf effect |
|---|---|---|---|
| 08f463ed72 | T4150 | a right or bottom window-edge grow sizes each viewer page one step ahead after every `WM_SIZE` (`Window.predictViewerPages`); on by default | **default path**: one more grid layout and one more `put_Bounds` per viewer per grow step, no step time recorded: PA-V42 |
| 289679f55e | T4149 | a divider drag preplaces a composition page only on a step that moves its origin out (`comp_drag.viewerGoesAhead`) | knob-gated; fewer full pose writes per drag (PA-V39 smaller on that path) |
| 9bc6b0738f | T4078 | a band repaint no longer writes the band's offset (`viewer_comp.bandUploadMoves`) | knob-gated; two property writes fewer per bar repaint |
| d3a6145eea | T4151 | the web view hangs from its own visual inside the container, placed at the Bounds origin | knob-gated; one visual per pane; written only when the origin moved (`ViewerPane.zig:6162-6176`); `syncBounds` gains a `placeCompPage` when the page origin moves (`:5201`) |
| 4cef6ba02f | T4152 | a 1 x 1 surface of the page colour scaled behind the page | knob-gated; one visual and one 4-byte surface per pane; written on a change only (`chrome_comp.zig:2562-2603`) |
| 598a40d618 | T4094 | each mirror piece clips through its own rounded clip object | knob-gated; the mirror's placement went from 4 clip writes to 48 (PA-V39 larger), four clip objects kept with the mirror (PA-V40) |
| b0d4879a32 | T4095 | the contents card's slide hangs in the pane layer over a composition page | knob-gated; PA-V43 |
| 73465c1b12 | T4153 | `GHOZTTY_VIEWER_PAGE_GDIFLUSH=1`: `GdiFlush` before the page's commit | a second knob, off by default, read once (`ViewerPane.zig:6022-6028`); no finding |
| a30001b22d | T4084 | `GHOZTTY_TEST_NO_CARD_MIRROR` negative control | debug builds only (`viewer_comp.zig:92-99`), read once per pane; none |
| 4b0828b403 | T4154 | `GHOZTTY_RESIZE_GROW_LATCH`: a held grow spin-waits out a DWM latch | knob-gated, in `Window.zig`; area W's (see Other areas) |
| ca3f862db7, be3668ba0f | T4169, T4175 | the live viewer tests read the source tree's assets, never the installed app | tests only in area V; `resourcesDir` gained one file probe (see PA-V23) |
| 1ca3165c11 | T3008 | `worker_pool.zig` comment: the app's fire-and-forget workers now run on the viewer pool | none in area V (the code is area W's) |

No task for a PA-V id changed status since audit-6: T3047 to T3050, T3053
to T3056, T3075, T3145 to T3147, T3250, T3310 to T3314, T3874, T4134 and
T4135 are all `todo` with no commits; T3051 and T3052 stay `done`
(acc2e9bdfa).

## Verdicts

Cost kind is the audit that produced it: q = quoted from a task file,
c = computed, i = inferred.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | **fixed** by 809ffdede (T3033) (high) | `scripts/perf-baseline.ps1:139`, `:1337`, `:1755` (file unchanged) | the `viewer` phase is intact | none |
| V02 | **wrong** (medium; measurement is T3034's, q) | `webview2.zig:510-519` (unchanged), `App.zig:3182` | rechecked: `Host.deinit` releases the environment at app teardown and leaves the client DLL loaded on purpose; nothing new argues the other way | none; T3034 stays skipped |
| V03 | **fixed** by 336d1ad41 (T3035) (high) | `ViewerPane.zig:1461`, `:1514-1536`, `:1538-1543`, `:1559-1562`, `:1604-1611`, `:8686-8691` | hide trims and arms the one-shot; the timer suspends; show restores | none. The hole is still PA-V33 |
| V04 | **fixed** by f661522ef (T3036) (high) | `Window.zig:4579`; `ViewerPane.zig:5350-5362`, `:5372-5379`, `:8597-8604`, `:1464` | unchanged mechanism | none |
| V05 | **fixed** by 923dbe45d (T3037) (high) | `ViewerPane.zig:1495-1508`, `:1474-1481`, `:8693-8703` | hidden returns `.owed` with no stat | none; the stat is PA-V34 |
| V06 | **fixed** by 1d7b2e7ba (T3038) (high) | `ViewerDiffProbe.zig:184`, `:559`, `:728`, `:897` (unchanged); `ViewerPane.zig:2113-2119` | `.unchanged` still ends an idle poll after one `git status` | none |
| V07 | **fixed** by 4e50b9d80 (T3039) (high) | `ViewerPane.zig:2040-2055`, `:2073-2091`; `ViewerDiffProbe.zig:352` | `defer probe.releasePatchBytes()` at `:2047` | none |
| V08 | **fixed** by e15858510 (T3040) (high) | `viewer_toc_comp.zig:135` (unchanged); `viewer_toc_place.zig:454-473`, `:559-570`, `:578-585`, `:592-597` | both slide ends still call `releaseComp`, which now also takes down the pane-layer slide (`:595`). Over a composition page the host device is not made at all (`:458-460`) | none |
| V09 | **fixed** by 663e4a850 (T3041) (high) | `ViewerPane.zig:8091-8133`, `:8165-8206`, `:8207-8250` | no hunk in the region; kept buffer, dirty rect only, page rect skipped | none. What the fix keeps is PA-V32 |
| V10 | **wrong** as a leak; order corrected by b4655e962 (T3042) (medium) | `ViewerFindBar.zig:777-789` | rechecked: DC first, then the bitmap; the comment records that the old order did not leak when measured. This round's change to the file fixes a different, real one: a region `SetWindowRgn` refused is now deleted (`:364-367`) | none |
| V11 | **fixed** by 128e8e861 (T3043), with V26 (high) | `ViewerPane.zig:4262-4281` | the `.wic` route parks the request and decodes on the worker | none |
| V12 | **fixed (incomplete)** by b44c4609e (T3044) + e41f7b840 (T3224) + 9619578eb (T3245) (high) | done: `ViewerPane.zig:4149-4154`, `:4509-4516`. Left on the GUI thread: `serveImage` browser route open+stat+read `:4286-4295`, icns `readFileAlloc` `:4307`, `stageImage` stat `:3842-3843`, link-click resolution `viewer_pane_links.zig:245-247`, `:395-396` through `takeIfFile` (`ViewerPane.zig:4518-4530`) | nothing in the remainder changed but its line numbers | T3250 (todo) unchanged; re-point its cites |
| V13 | **fixed** by bde0a487f (T3045) (high) | `ViewerDiffProbe.zig:289-293`; `git_run.zig` `Cancel` | both files unchanged | none |
| V14 | **fixed (incomplete)**, as audit-6 (high) | `ViewerPane.zig:5102-5116`; `Window.zig:14475`, `:7063` | the in-flight early return is `:5110` | T3046 closed; remainder is PA-V27 (T3145) |
| V15 | still open (high; cost i) | `ViewerPane.zig:4149-4154`, `:4213`, `:4651-4658`; `ViewerResourceServe.zig:137-147` (unchanged); `src/viewer/viewer.html:8-22` | each asset is read from disk per request and answered `.default` (no cache header) | T3047 unchanged |
| V16 | still open (high; cost c) | `ViewerPane.zig:2101-2104`, `:2113`; `ViewerDiffProbe.zig:643-659` | `probe.snapshot(alloc)` (`:2101`) still runs before `probe.complete()` (`:2104`), so every `.unchanged` 2 s poll pays it | T3048 unchanged |
| V17 | still open, at audit-6's smaller size (high; cost i) | `ViewerPane.zig:1906-1914`, `:8669-8685` | the 2 s `git-status:` diff timer is armed whenever the pane tracks a working tree (`:1913`) and only its work is gated while hidden (`:8682`) | T3049 unchanged (todo) |
| V18 | still open (high; cost i) | `ViewerPane.zig:4852-4882`, `:5044`; `gdiplus_decode.zig:120-152` (unchanged) | full-page PNG capture, decoded with `gdiplus_decode.decodeScaled` on the GUI thread | T3050 unchanged |
| V19 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback` field or file in the tree | as audit-6 | T3051 is `done` |
| V20 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback_images` field | as audit-6 | T3052 is `done` |
| V21 | still open (high) | `ViewerPane.zig:3337-3347` | `setTOCWidthLive` calls `updateTOC` per accepted move (`:3346`) | T3053 unchanged |
| V22 | still open, at audit-6's smaller size (high) | `ViewerPane.zig:1426-1434` | the find card is still built at pane create for every pane | T3054 unchanged (todo) |
| V23 | still open; **one probe larger** (high) | `ViewerPane.zig:2759-2760`, `:2794-2803`, `:5408-5416`; `src/os/resourcesdir.zig:131-145` | `adoptFrame` is still the only caller of `pruneFrames`; `resources_dir` is resolved per pane. Since be3668ba0f (T4175) an inherited `GHOSTTY_RESOURCES_DIR` is also checked with one file `access` per resolve (`envDirHasSentinel`), on the GUI thread at each pane start | T3055 unchanged; resolving once per app would drop the new probe too |
| V24 | still open (file unchanged) | `WhatsNewNotesView.zig:239-270` | full `renderer.render` per paint | T3056 unchanged |
| V25 | **fixed by removal**: acc2e9bdfa (T3962), complete for area V (high) | no `std.Thread.spawn` in `Viewer*.zig`/`viewer*.zig` outside tests | as audit-6 | none in area V; T3075 covers other areas' threads |
| V26 | **fixed** by 128e8e861 (T3043) (high) | `ViewerPane.zig:4262-4270` | the `.wic` branch returns before any file read | none |
| V27 | still open (high) | `ViewerPane.zig:5110`, `:5064-5070`, `:5108`, `:5049`, `:4900`, `:7360` | `releaseSnapshot` still returns while a capture is in flight (`:5110`) and the late answer is decoded and kept (`:5064-5070`). The knob-gated re-host way in (`releaseWebView` at `:7360`) is unchanged | T3145 unchanged (todo) |
| V28 | still open (high) | `ViewerPane.zig:7212-7226` | `handleProcessFailed` reloads (`:7225`) with no look at `self.visible`, after `wakeForWork` (`:7219`) | T3146 unchanged (todo) |
| V29 | still open (inferred, as before) | `viewer_process.zig:61-65` (unchanged) | `render_process_unresponsive` still spends a restart | T3147 unchanged (todo) |
| V30 | still open (high) | `ViewerPane.zig:7235-7243`, `:7993-7998`, `:8669-8685` | `dropController` and `fail` kill no timer; a failed `git-status:` pane still runs 1 git per 2 s while visible | folded into T3049, unchanged |
| V31 | still open (high; cost i) | `ViewerPane.zig:1194-1215`; `ViewerDocumentRead.zig:162-166`, `ViewerResourceServe.zig:375-388`, `ViewerImageDecode.zig:373-376` (all unchanged) | pane close still joins the diff, image, document and resource workers on the GUI thread with no cancel | T3311 (todo, P2) |
| V32 | still open (high; cost c) | `ViewerPane.zig:8134-8146`, `:1444-1483`, `:5106`, `:1069` | `glassPixels` still only grows (`n + n/4`, `:8136`); `setVisible(false)` still does not call `releaseGlassBuf` | T3310 (todo, P2; = PA-M20) |
| V33 | still open (high; cost i) | `ViewerPane.zig:1515`, `:6543-6560`, `:1461`, `:4953` | `applySleep` returns when there is no controller (`:1515`); `adoptController` sets `c.setVisible(self.visible)` (`:6560`) and never calls `applySleep`. The re-host way in (PA-V41) is unchanged | T3312 (todo, P3) |
| V34 | still open (high; cost i) | `ViewerPane.zig:1487-1491`, `:1498`, `:1476`, `:1884`, `:3606`, `:1832` + `:1846-1849` | `fileStamp` and `isReadableFile` are synchronous `statFile` calls on the GUI thread | T3250 (todo) names it |
| V35 | still open (high; cost c) | `ViewerPane.zig:6580`, `:3906-3911`, `:1218-1221`; `viewer_scratch.zig` (unchanged) | every pane claims a scratch folder at adopt and deletes the tree at close, on the GUI thread | T3313 (todo, P3) |
| V36 | still open (high; cost c) | `ViewerPane.zig:3834-3851`; `ViewerImageDecode.zig:144-149`; `viewer_content.zig:742`, `:748` | a 2 MB to 512 MB browser-route picture is `copyFile`d into `%TEMP%` per revision | T3314 (todo, P3) |
| V37 | still open (high; cost i) | `ViewerPane.zig:5044-5063`, `:4910`, `:4919-4937`; `gdiplus_decode.zig:120-152` | `decodeScaled` (`:5044`) still runs before `exactFits` (`:5049`); a misfit still re-asks from inside the completion (`:5054-5061`), up to `exact_max_tries` = 8 (`:4910`) | T3874 (todo, P3) unchanged |
| V38 | still open (high; cost c) | `ViewerPane.zig:5205-5210`, `:8251-8293`; `viewer_glass.zig:79-90` (unchanged) | every growing `syncBounds` still fills the whole page rect (`:8288-8291`) with a brush made for the call (`:8270`). T2998's `brush_cache.zig` (new this round) is not used here | T4134 (todo, P3) unchanged; see PA-V42 for the step it shares |
| V39 | **changed** (high; cost c), knob-gated: more writes per call, more callers, fewer calls in a divider drag | `ViewerPane.zig:6034-6117`, `:6135-6143`, `:6238-6260`; `chrome_comp.zig:2674-2693`, `:2747-2778`, `:2867-2895`; `Window.zig:19048-19057` | still no "nothing moved" test in `placeCompPage`. Larger: the mirror's placement is 2 offset writes + 4 x (4 edges + 8 radii) = 50 writes where it was 6 (598a40d618, T4094); a third rider (`:6122-6128`); new callers `:2896`, `:4770`, `:5201`, `:6355`, `ViewerFindBar.zig:372`, `viewer_toc_place.zig:276` (the last two re-place the mirror a second time on a card move that changed its region). Smaller: a divider drag preplaces only when the origin moves out (289679f55e, T4149), and the page visual and backdrop are written on a change only (`:6162-6176`, `chrome_comp.zig:2590-2603`) | T4135 (todo, P3): note the new count; the fix is unchanged |
| V40 | still open (high; cost i), knob-gated; four objects larger | `ViewerPane.zig:6085`, `:6308-6313`; `viewer_cards_comp.zig:67-74`; `chrome_comp.zig:2716-2738`, `:2756-2763`; `Window.zig:2117-2123` | the early return at `viewer_cards_comp.zig:67-70` is still taken only before the first mirror; once made it stays, the host stays layered, and since T4094 so do four rectangle clip objects (`BandVis.clips`) | T4135 unchanged |
| V41 | still open (high; cost i), knob-gated | `ViewerPane.zig:7266-7278`, `:7335-7365`, `:6543-6560`; `Window.zig:20534` | `recheckHosting` still rebuilds every ready pane, hidden ones included, on one broadcast | T4135 unchanged |

**Totals for V01 to V41:** 14 fixed (V01, V03 to V09, V11, V13, V19, V20,
V25, V26), 2 fixed (incomplete) (V12, V14), 22 still open (V15 to V18, V21
to V24, V27 to V38, V40, V41), 1 changed (V39), 2 wrong (V02, V10).
**No PA-V item was fixed between audit-6 and audit-7**, and no commit in the
range names one.

## Fix-commit review

No commit since audit-6 names a PA-V id. The commits in the range that claim
a perf or latency gain in the area:

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 08f463ed72 | T4150 | a right or bottom grow's page gets a step's head start (q: 11 bad frames of 63 against 13 without) | real: `prelayoutForPos` records the step (`Window.zig:22854-22855`) and `predictViewerPages` (`:23006-23021`), called after every `WM_SIZE` (`:25967`), sizes each page to the next step | PA-V42: the task films frames but records no step time |
| 289679f55e | T4149 | a composition page no longer leads its frame by a step on a closing divider (q: 1/0/2 and 0/1/0 mismatch frames against 8/5/3 and 2/5/5) | real: `Window.zig:19053-19056` skips the preplace unless `viewerGoesAhead` | none; one `childClientRect` per viewer per drag move |
| 9bc6b0738f | T4078 | a bar repaint no longer snaps the band a step back | real: `viewer_band_comp.zig:68-70` passes a null offset on every upload but the first; `chrome_comp.zig:2679-2682` | none |
| 4cef6ba02f | T4152 | no black strip past a grown composition page | real, and cheap: a 1 x 1 surface scaled by a transform, sized by the container's clip, so no drag step touches it (`chrome_comp.zig:2553-2603`) | none |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V42 | P3 | `Window.zig:22854-22855`, `:23006-23021`, `:22938-22967`, `:25967`; `ViewerPane.zig:5237-5253`, `:5192-5193` | every step of a right or bottom window-edge grow with a viewer in the tab now builds the pane grid once more and makes one more `put_Bounds` per visible viewer, after the step's own layout; when the next step differs from the guess the browser lays out two sizes for that step (i; not timed) | time it in the drag perf line; skip the predict when the step is under a few pixels or the page is hidden behind a hold |
| V43 | P3, knob-gated | `ViewerPane.zig:6339-6358`, `:6369-6379`; `chrome_comp.zig:2790-2822`, `:2848-2850`; `viewer_toc_place.zig:454-460`, `:479-485` | each contents-card slide over a composition page makes and drops a card-sized surface on the window's chrome device and blocks the GUI thread in `WaitForCommitCompletion` while it holds the drag thread's device lock (i: up to one compose, 7 to 16 ms, per toggle) | keep the surface between slides while the size holds; release the lock before the wait |

### PA-V42: a right or bottom edge grow sizes every viewer page twice a step (P3)

Introduced by 08f463ed72 (T4150). **On the default path**
(`edgeGrowPredictOn`, `Window.zig:23062-23067`: on unless
`GHOZTTY_RESIZE_NOEDGEPREDICT` is set).

Before T4150 only a left or top edge grow recorded `page_grow_step`
(T4019, `Window.zig:22845-22848`). Now a right or bottom grow records one
too (`:22854-22855`), so after that step's `WM_SIZE` layout
`predictViewerPages` (`:23006-23021`, called at `:25967`) runs
`preSizeViewerPages` (`:22938-22967`), which on the GUI thread:

1. walks the tab's tree to see whether it holds a viewer (`:22944-22950`);
2. builds the stacked grid again with `stackGrid()` (`:22955`). T2994's
   paint memo lends a grid only inside a chrome paint
   (`Window.zig:13086-13091`); this call is outside one, so it is a full
   layout of the tab's panes;
3. for each visible viewer, calls `preSizePage` (`ViewerPane.zig:5237-5253`),
   which is one more cross-process `put_Bounds` (`:5251`) at the predicted
   size, unless it equals the last ask.

The next step's `syncBounds` then sets the real bounds (`:5192`) and clears
the guess (`:5193`). When the drag keeps its speed the two sizes match and
the browser lays the page out once, a step early, which is the point. When
the step changes (a drag speeding up, slowing or reversing: `preSizePage`
only grows, `:5245-5247`) the browser is asked for two different sizes in
one step and lays out both.

**Cost (inferred, not run):** per grow step, one grid layout (the same work
`handleResize` just did) plus one COM call into the browser per viewer; and
for a step the guess missed, one extra page layout in the renderer process,
which for a long markdown or diff page is the expensive part of a resize.
T4019 measured the left-grow form at no step cost (q: ~4.0 ms against
~4.4 ms); T4150's task file scores bad frames only and has no step time for
the right or bottom form, which is the edge most drags use. `sync_cost`
(`ViewerPane.zig:5139-5150`) does not see `preSizePage` at all.

**Trigger:** every `WM_SIZE` of a right or bottom window-edge grow inside the
size loop, in a tab with at least one visible viewer. A terminal-only tab
pays step 1 only.

**Fix:** first measure: count `preSizePage` asks and their time into the
`window drag` perf line (`Window.zig:23532-23545`) beside the sidebar card
counters T2995 added. If it shows, skip the prediction for a step smaller
than the browser can use (a few pixels), and reuse the grid the `WM_SIZE`
pass built instead of laying it out again. **Risk:** low; the film oracle is
`resize-sync-onscreen.ps1 -Drags right-grow`.

**Priority:** P3. Bounded, only while growing, and the same mechanism was
measured free on the left edge. It shares its step with PA-V38's whole-page
fill, so the two should be timed together.

### PA-V43: the contents slide over a composition page waits for the compositor under the drag lock (P3, knob-gated)

Introduced by b0d4879a32 (T4095). Only with `GHOZTTY_VIEWER_COMP=1`.

`declareCompSlide` now sends the compact contents card's slide to the pane
layer when the page is composed (`viewer_toc_place.zig:454-460`,
`:479-485`). `ViewerPane.compSlidePlay` (`ViewerPane.zig:6339-6358`) takes
the divider drag thread's device lock (`:6345-6348`), creates a card-sized
premultiplied surface and uploads the snapshot (`chrome_comp.zig:2790-2822`),
declares the animation, runs a full `placeCompPage` (`:6355`, PA-V39) and
then calls `h.waitCommit()` (`:6356`, `chrome_comp.zig:2848-2850`), which
blocks until the commit reaches DWM. The lock's `defer` release runs after
that wait. `compSlideDrop` (`:6369-6379`) drops the visual and its surface
when the slide ends, so the next slide creates them again.

The host-target slide waited too (`viewer_toc_comp.zig:254`), so the wait
itself is not new. What is new is that it is the window's shared chrome
device, taken under the lock the drag thread commits through.

**Cost (inferred, not run):** per contents-card toggle, one surface
create/release of width x height x 4 bytes (about 0.5 MB for a 280 x 480 DIP
card at 150%), and a GUI-thread block of up to one compose interval during
which a running drag thread cannot commit.

**Trigger:** each open or close of the compact contents card over a
composition-hosted page. A toggle during a divider drag is the only case
where the lock matters, and it is unlikely.

**Fix:** keep `toc_slide`'s surface between slides while its size holds (the
`sw`/`sh` test at `chrome_comp.zig:2807` already allows it; only the drop
defeats it), and release the drag lock before `waitCommit`. **Risk:** low.

**Priority:** P3. Belongs with PA-V39 to PA-V41 in T4135.

## Bearing on T4140

The request named T4140 as an open P1. **Its task file is `done`**
(3f8be41539): a same-build A/B put the ~10 MB on the compositor chrome
(`GHOZTTY_COMP_CHROME=0` restores baseline-5's private RW, 9.4 MB against
19.5 MB), showed it to be one-time residue (repeat rounds add ~0), and ruled
out the desk overlay's buffers. The remainder went T4170 -> T4176 -> T4177
and is now **T4179 (`todo`)**: name the 6.16 MB and 4.11 MB exact
allocations.

**Nothing in area V explains it**, and the code agrees with T4140's own
attribution:

- No change to the viewer between audit-5 and HEAD adds memory that
  outlives a pane on the default path. Everything added since audit-6 hangs
  off `comp_visual`, which is null unless `GHOZTTY_VIEWER_COMP=1`.
- The pane's only `page_allocator` buffer that could show as an exact
  private region is the glass sheet (`ViewerPane.zig:8134-8141`, PA-V32). It
  is freed first thing in `deinit` (`:1069`), so it cannot be what three
  *closed* viewers leave. It does over-allocate by a quarter, so while a
  glass viewer is open it is a pane-sized exact region; that is PA-V32's
  cost, not T4140's.
- Pane close still releases the snapshot DIB, the frames, the scratch
  folder and the four workers (`:1064-1224`); none of that changed.
- One pointer for T4179, from a search only and not read: the chrome code's
  own `page_allocator` users are `chrome_comp.zig:482`, `:672` and
  `PaneDesk.zig:334` (`light_alloc`). They are area W/M's to read.

## Checked and found clean

- **The default path still pays nothing for the composition code.** Each new
  call site tests `comp_visual` or `comp_page_vis` first:
  `setPageBackground` (`:2896`), `applyGlass` (`:4770`), `syncBounds`
  (`:5201`), `compCardsChanged` (`:6319`), `compSlideInPane` (`:6328`),
  `compSlideDrop` (`:6370`), `placeCompPageVis` (`:6163`),
  `placeCompBackdrop` (`:6179`). `syncBounds` gained one comparison
  (`:5196`).
- **The two new knobs are read once** into a file-level optional:
  `pageGdiFlushOn` (`:6014-6028`), `viewerPreplaceOn`
  (`Window.zig:18734-18747`). `cardMirrorWithheld` is compiled to `false`
  outside Debug (`viewer_comp.zig:94`) and read once per pane
  (`viewer_cards_comp.zig:49-56`).
- **Nothing new leaks across a host rebuild, a re-host or a close.** The page
  visual, the backdrop's visual and surface, the slide and the mirror's clip
  objects are released on all three paths (`ViewerPane.zig:6040-6048`,
  `:6201-6206`, `:6457-6474`; `chrome_comp.zig:2607-2611`, `:2853-2859`). On a
  failed `put_RootVisualTarget` the page visual is released before the
  container (`:5998-6003`).
- **T4152's backdrop costs no drag step**: its size comes from the
  container's clip and its writes are guarded by `rgb`, `top` and `shown`
  (`chrome_comp.zig:2590-2603`).
- **T4094's piece log** fires on a change of count or radii, not per move
  (`viewer_cards_comp.zig:75-80`).
- **`ViewerFindBar.applyCornerRegion`** now deletes a region the window
  refused (`:364-367`); before, that handle was dropped.
- **The test-only changes** (`useSourceViewerAssets`, `ViewerPane.zig:9093-9097`)
  touch no shipped path.

**Not covered:** the compositor-side cost of the rounded mirror pieces and
the backdrop's scaled 1 x 1 surface (GPU and DWM time; needs a run).
`comp_drag.zig`, `comp_tree.zig` and the drag thread (another area's).
`resize_burst.zig` and the grow-latch spin (area W). The page-side cost of
`diff.js`, `image.js`, `viewer.js`. `webview2_iface.zig`. `src/apprt/gtk/`.
`baseline-6.json` and T4140's raw JSONs were not read.

## Other areas

- **Area W:** T4154's `growLatchGuard` (`Window.zig:23101-23136`) spins the
  GUI thread for up to 6.3 ms (its own comment) on each held right or bottom
  grow step. Off by default (`GHOZTTY_RESIZE_GROW_LATCH`); T4154 is blocked
  on a night film. It should be sized before that knob is turned on.
- **Area W:** PA-V42's extra `stackGrid()` is the same layout T2994 just
  memoized inside a chrome paint; widening the memo's scope to the `WM_SIZE`
  step would cover it.
- **Area C:** `resourcesDir` (`src/os/resourcesdir.zig:131-145`) gained a
  file probe per call (T4175); the viewer is its per-pane caller (PA-V23).
- **Area W/M:** T4179 (the T4140 remainder) is chrome-owned; see above.
- **Duplicates:** none of the new findings repeats an existing task. PA-V43
  and the V39/V40 growth belong in T4135; PA-V42 sits beside T4134 (PA-V38)
  and could be one task with it, since both are the default-path cost of one
  viewer grow step.

## Summary

- **Fixed (all rounds):** 16 of 41, unchanged from audit-6. Fourteen
  complete: V01, V03 to V09, V11, V13, V19, V20, V25, V26. **None new this
  round.**
- **Incomplete:** 2. V12 (remainder T3250, with PA-V34), V14 (remainder
  PA-V27, T3145).
- **Still open:** 22 (V15 to V18, V21 to V24, V27 to V38, V40, V41). V17 and
  V22 are counted here at the smaller size audit-6 gave them; V23 and V40 are
  each marginally larger.
- **Changed:** 1. V39 (knob-gated): the mirror's placement is about 50
  writes where it was 6 (T4094) and `placeCompPage` has six more callers,
  while a divider drag preplaces less often (T4149).
- **Wrong:** 2 (V02, V10), rechecked, as audit-6.
- **New:** 2. V42 (P3, default path, from 08f463ed72 T4150); V43 (P3, only
  with `GHOZTTY_VIEWER_COMP=1`, from b0d4879a32 T4095).

**Task actions:**

- New task: PA-V42 (P3), or widen T4134 (PA-V38) to "the default-path cost
  of a viewer grow step" and time both.
- T4135 (PA-V39 to V41): add PA-V43; note V39's new write count and callers
  and V40's four clip objects. Still to settle before `GHOZTTY_VIEWER_COMP`
  becomes the default.
- T3055 (PA-V23): note the extra `access` per resolve since T4175.
- T4134 (PA-V38): the per-step brush could come from `brush_cache.zig`.
- Re-point cites (line numbers only): T3047 to T3050, T3053, T3054, T3145 to
  T3147, T3250, T3310 to T3314, T3874.
- T4140: nothing to add from area V; its remainder is T4179.

**Open P0/P1 in area V:** none. Open work is P2 (T3047 to T3050, T3053 to
T3056, T3145 to T3147, T3250, T3310, T3311) and P3 (T3312, T3313, T3314,
T3874, T4134, T4135, PA-V42, PA-V43).
