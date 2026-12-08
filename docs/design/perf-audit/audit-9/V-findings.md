# Audit-9, area V: viewer panes (T4202)

- **Date:** 2026-12-08
- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, and the viewer workers `ViewerDocumentRead`,
  `ViewerResourceServe`, `ViewerImageDecode`)
- **Audit: audit-9, a re-audit of `../audit-8/V-findings.md`.**
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)
- **Input:** `../audit-8/V-findings.md` (PA-V01 to PA-V45) and the task files
  under `docs/design/windows-parity-tasks/`.
- **Baseline:** nothing was built, run or measured. Every cost below is
  marked quoted (q, from a task file or commit message), computed (c) or
  inferred (i).

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git log 5ff1a09fa7..f049aa58e2` is 31 commits; nine touch the
area's source files (seven perf fixes, T4153, and the T3050 scheduler). The
diff of every area file was read whole: `ViewerPane.zig` (491 diff lines),
`ViewerDiffProbe.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`viewer_toc_place.zig`, `viewer_toc_paint.zig`, `viewer_diff.zig`,
`hidden_poll.zig`, `hero_snap_schedule.zig`, `webview2.zig`,
`webview2_iface.zig`, `whats_new_notes.zig`, `comp_drag.zig`, the two
`Window.zig` hunks and `src/apprt/gtk/ViewerDiff.zig`. For each id that this
range closed, the task file was read and the fix was read again at HEAD in
its whole function, with its callers. For each id still open, the cited lines
were carried across the diff by the offset table below and a sample was read
again at HEAD (`:1458-1497`, `:1529`, `:3382-3392`, `:3890-3907`,
`:3962-3967`, `:4205-4210`, `:4266-4270`, `:4342-4351`, `:4363`,
`:5073-5153`, `:5218-5235`, `:5355-5371`, `:6464-6483`, `:6668-6686`,
`:7354-7368`, `:8279-8291`, `:8433-8436`; `Window.zig:7077-7079`,
`:14487-14489`, `:19066-19100`, `:20566`, `:22886-22887`). "High" means the
cited lines were read at HEAD and the mechanism traced; "medium" means the
code was read but the size or the trigger depends on a runtime fact this
audit did not measure.

## What moved since audit-8

`git diff --stat 5ff1a09fa7 f049aa58e2` over the area: 15 files, +1062 / -162.
`src/viewer/` has no diff.

| File | Change | Shipped path? |
|---|---|---|
| `ViewerPane.zig` | +326: hero snap hash and settle (T3050), poll stop on hide (T3049), `listing_changed` (T3048), lazy find card (T3054), prune on navigate and cached assets dir (T3055), tests; 14101 lines (was 13855) | yes |
| `ViewerDiffProbe.zig` | `complete` compares the lists itself; `snapshot`, `listingDiffers`, `freeSnapshot` deleted; numstat join by `CountIndex` (T3048) | yes |
| `viewer_diff.zig` | new `CountIndex` (`:603-619`) and tests | yes |
| `hidden_poll.zig` | `Gate` gains a hide clock: `hide`, `reveal(now, interval)` (T3049) | yes |
| `hero_snap_schedule.zig` | `settledIntervalMs` (10 s for a viewer), `shouldCaptureTile`, `interactedSince` (T3050) | yes |
| `webview2_iface.zig` | `IStream.position` (T3050) | yes |
| `webview2.zig` | `Host.viewerAssetsDir`, walked once per process (T3055) | yes |
| `ViewerTOCPanel.zig` | binary-search hit test, per-row hover invalidation, drag timing lines (T3053) | yes |
| `viewer_toc_place.zig` | `measureRows` keeps side-label widths on a width-only pass; `place` skips its second invalidate after a sync paint (T3053) | yes |
| `viewer_toc_paint.zig` | paint loop starts at the first visible row (T3053) | yes |
| `ViewerFindBar.zig` | count-label width cached (T3053) | yes |
| `whats_new_notes.zig` | wrapped layouts cached per text, width, class and style; paint culls by clip box (T3056) | yes; shared by What's New, the update dialog, Settings and the shortcut guide |
| `comp_drag.zig`, `Window.zig` | `viewerGoesAhead` takes `origin_on_gutter` (T4153); `GHOZTTY_VIEWER_STILL_AHEAD` knob | yes, composition hosting only |
| `src/apprt/gtk/ViewerDiff.zig` | the GTK caller of the probe follows T3048 | Linux seat |

**Line offsets, `ViewerPane.zig`** (HEAD line = audit-8 line + n): up to
`:729` 0; `:730-918` +9; `:930-1422` +16; `:1438-1907` +14; `:1917-2094` +48;
`:2111-3513` +45; `:3514-3525` +50; `:3526-3592` +53; `:3593-5035` +56;
`:5036-5062` +70; `:5063-5089` +71; `:5090-5108` +116; `:5109-5400` +118;
`:5419-5423` +116; `:5424-6888` +125; `:6889-7993` +142; `:7994-8678` +145;
from `:8679` +147. **`Window.zig`:** 0 up to `:18759`; +15 to `:19065`; +18
from `:19070`. **`viewer_toc_place.zig`:** +18 from `:148` to `:255`, +23 to
`:291`, +29 from `:301`. **`ViewerDiffProbe.zig`:** +7 from `:278` to `:627`,
-18 from `:667` to `:771`, -20 from `:796`.

Unchanged since audit-8 (no diff): everything in `src/viewer/`,
`chrome_comp.zig`, `ViewerNavBar.zig`, `viewer_toc_comp.zig`,
`viewer_cards_comp.zig`, `viewer_comp.zig`, `viewer_band_comp.zig`,
`viewer_bridge.zig`, `viewer_content.zig`, `viewer_pane_links.zig`,
`ViewerDocumentRead.zig`, `ViewerResourceServe.zig`, `ViewerImageDecode.zig`,
`viewer_glass.zig`, `viewer_scratch.zig`, `viewer_process.zig`,
`gdiplus_decode.zig`, `git_run.zig`, `WhatsNewNotesView.zig`,
`WhatsNewWindow.zig`, `src/os/resourcesdir.zig`, `scripts/perf-baseline.ps1`.

| Commit | Task | What it did in area V | Perf effect |
|---|---|---|---|
| f430c25f6c | T3048 | the probe compares old and new file lists inside `complete`; numstat joined through a hash map | **PA-V16 fixed** |
| 1df5854c1e | T3049 | the 2 s `git-status:` timer is killed on hide and re-armed on show; a failed pane's timer is killed and never comes back | **PA-V17 and PA-V30 fixed** |
| beccd4da37 | T3050 | a capture whose PNG hashes the same as the picture held is not decoded; such a tile waits 10 s | **PA-V18 fixed (incomplete)**; 0 decodes and 1 capture in a 12 s idle span, was about 12 of each (q). New: PA-V46 |
| 4c62a0cea3 | T3053 | a width drag keeps the tree rows' side-label widths, paints once per move, hover repaints two rows | **PA-V21 fixed (incomplete)**; 0 text measures per move, was 6,120 at 2,040 rows (q) |
| c2beef6fe8 | T3054 | the find card is built on the first Ctrl+F | **PA-V22 fixed**; -7 USER and -3 GDI objects over 3 viewers (q) |
| 24a791aeae | T3055 | frames pruned on `NavigationCompleted`; assets directory resolved once per process | **PA-V23 fixed** |
| 81aaf7dddc | T3056 | wrapped note layouts cached; paint culls wrapped lines by the clip box | **PA-V24 fixed (incomplete)**. New: PA-V47 |
| dd563c6ac6 | T4153 | a still divider-drag step no longer hands a composition-hosted page whose origin is on the gutter to the drag thread | PA-V39 slightly smaller on still steps; knob-gated path |
| 39a92af66c | T4151 | acceptance script only | none |

Task status: T3048, T3049, T3050, T3053, T3054, T3055 and T3056 are `done`.
T3057, T3075, T3145 to T3147, T3250, T3310 to T3314, T3874, T4134, T4135 and
T4199 (PA-V44, PA-V45, V15 rest; filed by audit-8) are `todo` with no
commits. New from this range: T4206 (Mac half of T3050, todo) and T4207 (the
contents card backdrop, left by T3053, todo).

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | **fixed** by 809ffdede (T3033) (high) | `scripts/perf-baseline.ps1` (unchanged) | as audit-8 | none |
| V02 | **wrong** (medium) | `webview2.zig:523-532` (was `:510-519`) | as audit-8 | none; T3034 stays skipped |
| V03 | **fixed** by 336d1ad41 (T3035) (high) | `ViewerPane.zig:1528-1550` and the offsets above | `applySleep` read again | none. The hole is still PA-V33 |
| V04 | **fixed** by f661522ef (T3036) (high) | `Window.zig:4595`; `ViewerPane.zig:1478` | `payDeferredStart` call read again | none |
| V05 | **fixed** by 923dbe45d (T3037) (high) | `ViewerPane.zig:1488-1495`, `:1509-1522` | read again | none; the stat is PA-V34 |
| V06 | **fixed** by 1d7b2e7ba (T3038) (high) | `ViewerDiffProbe.zig:566-568`; `ViewerPane.zig:2158-2164` | the `.unchanged` branch read again | none |
| V07 | **fixed** by 4e50b9d80 (T3039) (high) | by offset (+48) | no hunk in the mechanism | none |
| V08 | **fixed** by e15858510 (T3040) (high) | `viewer_toc_place.zig`, by offset | T3053's hunks are elsewhere in the file | none |
| V09 | **fixed** by 663e4a850 (T3041) (high) | `ViewerPane.zig:8236-8291` | no hunk | none. What the fix keeps is PA-V32 |
| V10 | **wrong** as a leak (medium) | `ViewerFindBar.zig` (card paint, +20) | as audit-8 | none |
| V11 | **fixed** by 128e8e861 (T3043), with V26 (high) | by offset (+56) | no hunk | none |
| V12 | **fixed (incomplete)**, as audit-8 (high) | left on the GUI thread: `ViewerPane.zig:4342-4351`, `:4363`, `:3898-3899`; `takeIfFile` `:4574-4586` | read again: the image route still opens, stats and reads on the GUI thread | T3250 (todo) unchanged |
| V13 | **fixed** by bde0a487f (T3045) (high) | `ViewerDiffProbe.zig:296-300` | no hunk in the mechanism | none |
| V14 | **fixed (incomplete)**, as audit-8 (high) | `ViewerPane.zig:5218-5235`; `Window.zig:14489`, `:7079` | the in-flight early return is now `:5226` | remainder is PA-V27 (T3145) |
| V15 | **fixed (incomplete)**, as audit-8 (high) | left: `ViewerPane.zig:4205-4210`, `:4269`, `:4707-4714`; `ViewerResourceServe.zig:137-147`; `viewer.html:8-19` | read again: a `.template` job per request (`:4205`), answered `.default` (`:4269`) | T4199 (todo) holds the remainder |
| V16 | **fixed** by f430c25f6c (T3048) (high) - **new this round** | `ViewerDiffProbe.zig:570`, `:641-647`, `:759-774`; `viewer_diff.zig:599-619`; `ViewerPane.zig:2144-2167` | see below | T3048 is `done` |
| V17 | **fixed** by 1df5854c1e (T3049) (high) - **new this round** | `ViewerPane.zig:1920-1930`, `:1947-1962`, `:1484`, `:8824-8829`; `hidden_poll.zig:44-60` | see below | T3049 is `done` |
| V18 | **fixed (incomplete)** by beccd4da37 (T3050) (high; saving q) - **new this round** | done: `ViewerPane.zig:5095-5108`, `:5136`, `:5168-5186`, `:4923`; `hero_snap_schedule.zig:76-81`, `:126-152`. Left: `hero_snap_schedule.zig:141-145`, `:149-152`; `Window.zig:9149-9153`, `:9160-9177`; `ViewerPane.zig:5114` | see below | T3050 is `done`; the remainder has no task. T4206 (todo, seat mac) is the Mac half |
| V19 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback` field | as audit-8 | none |
| V20 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback_images` field | as audit-8 | none |
| V21 | **fixed (incomplete)** by 4c62a0cea3 (T3053) (high; saving q) - **new this round** | done: `viewer_toc_place.zig:112`, `:123-133`, `:167-169`, `:280-326`; `ViewerTOCPanel.zig:854-855`, `:863-871`, `:877-891`, `:1052-1063`; `viewer_toc_paint.zig:245-246`; `ViewerFindBar.zig:558-570`. Left: the backdrop render per width change (`viewer_toc_paint.zig`, `ensureCardSurface`) | see below | T3053 is `done`; T4207 (todo, P3) holds the remainder |
| V22 | **fixed** by c2beef6fe8 (T3054) (high) - **new this round** | `ViewerPane.zig:1442-1448`, `:6995`, `:7021-7032`, `:1197-1200` | `ensureNav` builds no card; `openFind` goes through `ensureFindBar`; teardown still destroys it | T3054 is `done` |
| V23 | **fixed** by 24a791aeae (T3055) (high) - **new this round** | `ViewerPane.zig:3566`, `:2839-2848`, `:5528-5532`, `:5545-5550`; `webview2.zig:543-556` | `pruneFrames` runs before the success check, so a failed load prunes too; a miss is cached as well as a hit | T3055 is `done` |
| V24 | **fixed (incomplete)** by 81aaf7dddc (T3056) (high) - **new this round** | done: `whats_new_notes.zig:356-414`, `:418-453`, `:456-545`. Left: `:683-685`, `:693-695`, `:722-724`, `:314-338`, `:644` | see below | T3056 is `done`; the remainder has no task |
| V25 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `std.Thread.spawn` added in the area by this range | diff read | none in area V |
| V26 | **fixed** by 128e8e861 (T3043) (high) | by offset (+56) | no hunk | none |
| V27 | still open (high); **PA-V46 now rides on it** | `ViewerPane.zig:5226`, `:5135-5141`, `:5224`, `:5119`, `:4956`, `:7502` | read again: `:5226` returns while a capture is in flight, before the two new resets at `:5228-5229` | T3145 unchanged; add PA-V46 to it |
| V28 | still open (high) | `ViewerPane.zig:7354-7368` | read again: `wakeForWork` (`:7361`) then `web.reload()` (`:7367`), no look at `self.visible` | T3146 unchanged |
| V29 | still open (inferred, as before) | `viewer_process.zig:61-65` (unchanged) | as audit-8 | T3147 unchanged |
| V30 | **fixed** by 1df5854c1e (T3049) (high) - **new this round** | `ViewerPane.zig:1937-1941`, `:8139-8141`, `:1925`, `:1949` | `fail` kills the timer; `diffPollsHere` answers false for `.failed`, so neither `syncDiffPoll` nor a later show arms it again; the unit test at `:12957-13025` holds both | folded into T3049, `done` |
| V31 | still open (high; cost i) | `ViewerPane.zig:1210-1231`; worker files unchanged | read again: four `deinit` joins in a row | T3311 unchanged |
| V32 | still open (high; cost c) | `ViewerPane.zig:8279-8291`, `:1458-1497`, `:5222`, `:1085` | read again: `n + n / 4` at `:8281` | T3310 unchanged |
| V33 | still open (high; cost i) | `ViewerPane.zig:1529`, `:6668-6685`, `:1475`, `:5009` | read again: `applySleep` returns with no controller (`:1529`); `adoptController` sets `setVisible(self.visible)` (`:6685`) and never sleeps | T3312 unchanged |
| V34 | still open (high; cost i) | `ViewerPane.zig:1501-1505`, `:1512`, `:1490`, `:1898`, `:3662`, `:1846`, `:1860-1863` | read again: `statFile` at `:1503` | T3250 names it |
| V35 | still open (high; cost c) | `ViewerPane.zig:6705`, `:3962-3967`, `:1234-1237` | read again | T3313 unchanged |
| V36 | still open (high; cost c) | `ViewerPane.zig:3890-3907`; `ViewerImageDecode.zig:144-149`; `viewer_content.zig:742`, `:748` | read again | T3314 unchanged |
| V37 | still open (high; cost i) | `ViewerPane.zig:5114-5133`, `:4966`, `:4975-4993` | read again: decode (`:5114`) before `exactFits` (`:5119`); T3050's skip leaves an opening card's capture out on purpose (`:5101`) | T3874 unchanged |
| V38 | still open (high; cost c) | `ViewerPane.zig:5323-5328`, `:8396-8438`; `viewer_glass.zig:79-90` | read again: whole-page `FillRect` at `:8433-8436` | T4134 unchanged |
| V39 | still open (high; cost c), knob-gated; a little smaller | `ViewerPane.zig:6159-6242`, `:6260-6268`, `:6363-6385`; `Window.zig:19074-19104`; `comp_drag.zig:371-375` | dd563c6ac6 (T4153): on a still step a page whose origin is on the dragged gutter now `continue`s before `preplaceCompAt` (`Window.zig:19086-19089`). Moving steps are as audit-8 | T4135 unchanged |
| V40 | still open (high; cost i), knob-gated | `ViewerPane.zig:6210`, `:6433-6438`; `viewer_cards_comp.zig:67-74`; `Window.zig:2117-2123` | no hunk | T4135 unchanged |
| V41 | still open (high; cost i), knob-gated | `ViewerPane.zig:7408-7420`, `:7477-7507`, `:6668-6685`; `Window.zig:20566` | read again | T4135 unchanged |
| V42 | still open (high; cost i), default path | `Window.zig:22886-22887`, `:22970-22999`, `:23038-23053`, `:23094-23099`; `ViewerPane.zig:5355-5371`, `:5310-5311` | read again: one `setBounds` per predicted step (`:5369`) | recorded in T4134 (todo) |
| V43 | still open (high; cost i), knob-gated | `ViewerPane.zig:6464-6483`, `:6494-6504`; `viewer_toc_place.zig:483-489`, `:508-514` | read again: the drag lock is taken at `:6470-6472` and released by `defer` after `h.waitCommit()` (`:6481`) | recorded in T4135 (todo) |
| V44 | still open (as audit-8; cost i) | `src/viewer/assets.js:58-68` (unchanged); `ViewerPane.zig:4205-4210` | no diff in `src/viewer/` | T4199 (todo) |
| V45 | still open, failure path (as audit-8; cost c) | `src/viewer/assets.js:55`, `:63-66` (unchanged); `ViewerPane.zig:4265` | no diff in `src/viewer/` | T4199 (todo) |

**Totals for V01 to V45:** 19 fixed (V01, V03 to V09, V11, V13, V16, V17,
V19, V20, V22, V23, V25, V26, V30), 6 fixed (incomplete) (V12, V14, V15, V18,
V21, V24), 18 still open (V27 to V29, V31 to V45), 0 changed, 2 wrong (V02,
V10).

### PA-V16: fixed (T3048)

Both halves are gone. `completeDiff` (`ViewerPane.zig:2144-2167`) no longer
allocates: the deep copy of the file list before every completion is deleted,
and `complete` sets `listing_changed` by comparing the list on screen with
the one replacing it before the swap (`ViewerDiffProbe.zig:570`,
`sameListing` at `:641-647`, no allocation, and only on a completion whose
fingerprint moved). The numstat join is one `CountIndex` per origin
(`ViewerDiffProbe.zig:759-760`, `viewer_diff.zig:599-619`) and one lookup per
file (`:770`), on the worker. `listing_changed` is only read on a `.listing`
completion, and every `.listing` completion writes it first, so it cannot be
read stale. The GTK caller follows (`src/apprt/gtk/ViewerDiff.zig:366-367`).

### PA-V17 and PA-V30: fixed (T3049)

A hidden `git-status:` pane has no timer: `setVisible` (`ViewerPane.zig:1484`)
calls `syncDiffPollVisibility`, which kills it on hide and re-arms it on show
(`:1947-1962`); `syncDiffPoll` arms only a visible pane (`:1928`). The
catch-up is now owed by time hidden (`hidden_poll.zig:53-60`), since no tick
lands to record a miss. `setVisible` returns early when the visibility did
not change (`:1463`), so a repeated show cannot keep pushing the timer out.
The 15 s loopback half of V17 was already gone (acc2e9bdfa). V30: see the
table.

### PA-V18: what T3050 fixed and what is left

**Fixed (high).** `onCapturePreviewCompleted` hashes the PNG the capture
wrote together with the decode size (`ViewerPane.zig:5100`, `:5168-5186`) and
returns before the rewind and the GDI+ decode when it matches the picture
held (`:5101-5107`). A tile whose last capture was unchanged waits
`settledIntervalMs` (10 s) instead of 1 s (`hero_snap_schedule.zig:141-145`).
A reload, a navigation and a release reset the flag (`ViewerPane.zig:3581`,
`:3651`, `:5228-5229`). Quoted from the task: 0 decodes and 1 capture in a
12 s idle span, against about 12 of each.

**Left:**

1. **The settle holds only while the user touches nothing** (high on the
   code; size i). `shouldCaptureTile` uses the 10 s interval only when
   `!self.interactedSince(last)` (`hero_snap_schedule.zig:141`), and an
   interaction is any key, wheel, click or drag in the hero window
   (`Window.zig:9149-9153`) plus keys and wheel that went to a browser
   process while the window was foreground (`:9160-9177`). So while the user
   types in the hero pane, every pause of 300 ms puts every viewer tile back
   on the 1 s cadence for one capture: a full page paint and PNG encode in
   the browser process, then a hash of the PNG on the GUI thread, for a page
   that the typing did not touch. The decode is still skipped. T3050's
   acceptance measured a quiet span only. A cheaper rule: only input that
   went to that pane (or a reload or navigation, which already reset the
   flag) ends its settle.
2. **A page that does change is still decoded on the GUI thread once a
   second** (`ViewerPane.zig:5114`), which is the original mechanism for
   that case; a clock or a spinner in a tile pays it for the life of hero
   mode.
3. **Mac:** T4206 (todo).

### PA-V21: what T3053 fixed and what is left

**Fixed (high).** On a pass that only the width asked for, `measureRows`
keeps each tree row's badge and count widths (`viewer_toc_place.zig:112`,
`:123-133`); `dirty` is set where the rows are rebuilt
(`ViewerTOCPanel.zig:594`, `:733`). `place` moves the filter field first and
skips its own `InvalidateRect` when the resize already painted the card in
this frame (`viewer_toc_place.zig:280-326`). Hover invalidates the row left
and the row entered (`ViewerTOCPanel.zig:1056-1062`); the hit test and the
paint loop find their row by binary search. The find card caches its count
width by label (`ViewerFindBar.zig:558-570`), reset when the font changes
(`:530`). Quoted: 0 text measures per drag move (was 6,120 at 2,040 rows),
one paint per move, worst move 15 to 18 ms in a Debug build.

**Left:** the card's glass backdrop is rendered again for every width
(T4207, todo, P3; 5 to 7 ms of the Debug move, quoted there). A contents
card of markdown headings still runs one wrapping `DrawTextW` per heading
per move (`viewer_toc_place.zig:142-151`); that one depends on the width and
is the work the move asks for.

### PA-V24: what T3056 fixed and what is left

**Fixed (high).** `drawWrapped` takes its layout from a cache keyed by a hash
of the text, the wrap width, the size class and the inherited style, and
checks all four on a hit (`whats_new_notes.zig:418-442`). A hit parses
nothing and measures nothing; a paint draws only the runs whose line is
inside the clip box (`:381-390`). The hosts are unchanged and still walk the
whole document twice per size change and once per scroll step
(`WhatsNewNotesView.zig:231`, `:264`).

**Left (high on the code; size i):** the walk's one-line texts are not
wrapped and so are neither cached nor culled. Each bullet (`:722-724`), each
version heading (`:683-685`) and each section title (`:693-695`) calls
`drawText`, which converts to UTF-16, selects a font, calls
`GetTextExtentPoint32W` and then `TextOutW` (`:314-338`), wherever it is in
the document. The bundled history has 832 notes in 159 releases (c, by
`grep -c` over `release-notes/client/*.json`), so a scroll step of the
What's New window still makes about a thousand measure-and-draw pairs that
GDI clips away, plus one hash of each note's text and one `GetClipBox` per
note. A clip test on `y` before `drawText`, as `drawWrapped` now does,
removes them.

## Fix-commit review

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| f430c25f6c | T3048 | no list copy on the window thread; line counts join in one pass | real, as read above | none found |
| 1df5854c1e | T3049 | a hidden working-tree pane stops waking the app; a crashed one stops running git | real. The unit test's oracle is the timer itself | none found |
| beccd4da37 | T3050 | an unchanged page is not re-captured and re-decoded every second | the decode half is real everywhere; the capture half is real only while the window is untouched (V18 left, item 1). The 12 s figure is the task's own run | PA-V46 |
| 4c62a0cea3 | T3053 | no re-measure of every row and one paint per mouse move | real, as read above | none found. T4207 holds what the task itself left |
| c2beef6fe8 | T3054 | the find card is built on the first Ctrl+F | real. The first Ctrl+F now pays the two `CreateWindowEx` calls, the fonts and the brush once | none worth an id |
| 24a791aeae | T3055 | old iframes released on navigate; assets found once per run | real, as read above | none found |
| 81aaf7dddc | T3056 | scrolling the notes no longer re-reads and re-measures every note | real for wrapped text; one-line texts are untouched (V24 left) | PA-V47 |
| dd563c6ac6 | T4153 | a still drag step does not hand the page to the drag thread | read; one comparison more per viewer per step, one env read per process | none |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V46 | P3 | `ViewerPane.zig:5101-5107`, `:5146-5151`, `:5226`; `Window.zig:8418`, `:9186-9194`, `:9204-9225`, `:14288`, `:14832`, `:7078-7079` | the unchanged-capture return posts no `WM_APP_HERO_SNAP`, which is the only thing that ends a fold's or a drag ghost's wait for its picture; when the picture held is already that capture, the fold stays `.waiting` and is stepped on the GUI thread for its whole glide, and the ghost card stays empty (i; not run) | post the message on the unchanged path too, or skip the decode only for a hero-tile request |
| V47 | P3 | `whats_new_notes.zig:130`, `:168-171`, `:445`, `:513-545`, `:559-576` | the wrap cache keeps one 64-byte run for every word and every space of every note, grown through an arena that cannot free the outgrown arrays: about 4 to 11 MB for the full history at one width, up to three widths' worth after a window resize, held until the window closes (c from field sizes and note counts; not measured) | size `runs` once, merge same-style neighbours on a line, keep one width |

### PA-V46: the unchanged-capture skip swallows the signal a fold or drag ghost waits on (P3)

Introduced by beccd4da37 (T3050).

`onCapturePreviewCompleted` now returns at `ViewerPane.zig:5106` when the
capture's hash matches `snap_png_hash` and a picture is held. That return is
before `snap_dirty = true` (`:5141`) and before the `WM_APP_HERO_SNAP` post
(`:5146-5151`). For a hero tile that is right: nothing changed, nothing to
repaint.

But the hero tile is not the only caller. `glideSnapRequest` (`:4948-4961`)
uses the same capture for a fold's card (`Window.zig:14288`, which sets
`glide_snap = .waiting`) and for a drag ghost (`Window.zig:8418`, which sets
`ghost_waiting`). Both are only ever answered by `heroOnSnapReady`
(`Window.zig:9186-9194` for the ghost, `:9204-9225` for the fold), which
runs only on that message. Neither path needs `snap_dirty`; both read the
picture held.

So when a fold or ghost asks at a size and the picture already held is that
page at that size, the answer is dropped:

- the fold stays `.waiting`, `glideAllDeclared` answers false
  (`Window.zig:14832`) and the glide is stepped from frames by the layout
  pass on the GUI thread instead of being declared to the compositor, with
  the card's face blended over the live pane;
- the ghost card is drawn without the page for the whole drag.

**When a matching picture is held.** Normally it is not: the picture is
released when a drag ends (`Window.zig:7079`) and when a slide ends
(`:14489`), and `releaseSnapshot` clears the hash (`ViewerPane.zig:5228`).
Two ways it survives:

1. **PA-V27.** `releaseSnapshot` returns at `:5226` while a capture is in
   flight, before the reset. The capture then lands, is decoded, and its
   picture and hash stay until the next release. A drag dropped, or a slide
   ended, before its capture answered leaves exactly the picture the next
   fold or drag of that pane will ask for.
2. **Hero mode.** A drag that ends while the tab is in hero mode does not
   release (`Window.zig:7078`). A second drag of the same viewer before the
   next hero tick re-captures it at tile size (the tick waits 300 ms of
   quiet) asks at the ghost's size again and gets the same bytes.

**Cost (inferred, not run):** one glide stepped on the GUI thread, or one
drag with an empty ghost card, per occurrence. Both preconditions are
narrow, and the page must not have changed in between.

**Trigger:** fold or drag the same unchanged viewer pane twice, the first
one short enough that its capture was still out when it ended; or two quick
drags in hero mode.

**Fix:** on the unchanged path, still post `WM_APP_HERO_SNAP` (leaving
`snap_dirty` false, so a hero tile repaints nothing and a waiting fold or
ghost is answered from the picture held). Fixing PA-V27 (T3145) removes
precondition 1 but not 2. **Risk:** none; the message is the one the changed
path already posts.

**Confidence:** medium. The code path is traced end to end; how often a
capture is still out at release was not measured.

**Priority:** P3.

### PA-V47: the wrap cache stores a run per word and per space and never gives the memory back (P3)

Introduced by 81aaf7dddc (T3056). Every host of `whats_new_notes.Renderer`:
What's New, the update dialog's notes, Settings captions, the shortcut guide.

`layoutWrapped` turns each token into a `WrapRun` in the cache arena
(`whats_new_notes.zig:513-535`). `tokenize` makes one token per word and one
per run of whitespace (`:559-576`), so a 190-byte note is about 60 runs. A
`WrapRun` is a UTF-16 slice, a style, an optional link slice, three `i32`
and a flag, 64 bytes on x64 (c, from the fields at `:108-116`), and each run
with a link carries its own copy of the URL (`:527`).

The run array is an `ArrayList` grown in the arena while the UTF-16 text of
each run is allocated in the same arena between appends (`:519-535`), so a
grown array can never be extended in place and each outgrown one stays in
the arena as dead space, roughly doubling the run storage.

Sizes for the What's New window on the full history (c, not measured): 832
note texts and up to 524 titles in 161 KB of JSON is about 54,000 runs, so
3.4 MB of live runs, about as much again or more in outgrown arrays, plus
0.3 MB of UTF-16 text: about 4 to 11 MB for one width. The cache holds every
width it has seen until it reaches `wrap_cap` = 4096 layouts (`:130`,
`:445`), which is about three widths of the full history, and `clearWraps`
resets the arena with `.retain_capacity` (`:170`), so after a resize drag
the peak stays allocated until the window closes.

Two smaller things in the same code:

- The cap's comment (`:127-129`) sizes the history at "a few hundred
  notes"; it is about 1,350 layouts per width today. At three times today's
  history one width no longer fits, the cache clears in the middle of every
  paint, and every scroll step lays everything out again, which is PA-V24
  back with allocation on top.
- A live resize never hits the cache (each step is a new width) but still
  stores a full set per step, so it pays the allocation and the UTF-16
  conversion for layouts it throws away three steps later. It is still
  cheaper than before T3056, which laid out twice per step.

**Cost (computed from field sizes and note counts, not measured):** 4 to
11 MB of heap while What's New is open, up to about 30 MB after a resize
drag, freed when the window closes. Small hosts (a Settings page, the
shortcut guide) hold a few dozen layouts and are not affected.

**Trigger:** opening What's New with the full history; resizing it.

**Fix:** size `runs` once (`tokens.items.len` is known before the loop);
merge neighbouring tokens of one style and link on a line into one run,
which also cuts the `TextOutW` calls per visible line; store a link's URL
once per layout; drop the cache when the wrap width changes rather than
keeping three widths; reset with `.free_all` after a width change.
**Risk:** low; the unit test at `:810-862` pins the hit and miss behaviour.

**Confidence:** high on the mechanism, medium on the sizes.

**Priority:** P3. A transient window.

## Checked and found clean

- **The PNG hash on the GUI thread** (`ViewerPane.zig:5168-5186`): one
  `GlobalLock` and one Wyhash pass over the encoded bytes, in place, no copy.
  It replaces a GDI+ decode of the same bytes.
- **`sameListing`** runs only on a completion whose fingerprint moved, and
  allocates nothing.
- **`CountIndex`** is built and freed on the worker; its keys borrow from
  `counts_bytes`, which outlives it (`ViewerDiffProbe.zig:751-760`).
- **`setVisible` cannot starve the poll**: it returns before
  `syncDiffPollVisibility` when the visibility did not change.
- **`pruneFrames` per navigation** is one `isDestroyed` call per live frame.
- **`viewerAssetsDir`** caches a miss as well as a hit, so an install with no
  resources is not walked per pane; the pane keeps its own copy.
- **The lazy find card**: every other reader of `find_bar` already handled
  null (`:5336`, `:6421`, `:7048`, `:7090`, `:7112`, `:7142`, `:7150`,
  `:7172`), so no path builds it early.
- **The drag timing lines** (`ViewerTOCPanel.zig:971-977`, `:1037-1047`):
  two `nanoTimestamp` calls per card paint and per drag move stay in a
  release build; the log lines do not. Not worth an id.
- **The find card's count cache** is keyed by the label text and dropped
  with the font; a failed measure is not cached.
- **`viewerStillAheadOn`** reads its environment variable once.
- **The wrap cache's hit path** checks the text, width, class and style, so
  a hash collision lays out again rather than drawing the wrong note; a
  recorded link copies its URL, so clearing the cache in mid-paint is safe.

**Not covered:** every size and time above that is not marked quoted (needs
a run). How often a capture is still in flight when its picture is released
(PA-V27, PA-V46). The heap the wrap cache really holds (PA-V47). The
compositor-side costs earlier rounds listed as not covered. `src/viewer/`
was not re-read; it has no diff.

## Other areas

- **Mac seat:** T4206 (todo) is T3050's Mac half. T3057 is unchanged.
- **Linux seat:** `src/apprt/gtk/ViewerDiff.zig` took T3048's probe change
  in the same commit; the GTK viewer has no hero tiles, lazy find card or
  poll-stop-on-hide counterpart that this audit looked for.
- **Area W:** T4153's `viewerGoesAhead` change lives in `comp_drag.zig` and
  `Window.zig`; only its viewer effect is judged here (PA-V39).
- **Shared renderer:** PA-V47 is in `whats_new_notes.zig`, which Settings and
  the shortcut guide also use.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 25 of 45 | 6 | 18 | 0 | 2 | 2 |

- **Fixed (all rounds):** 25 of 45. Nineteen complete: V01, V03 to V09, V11,
  V13, V16, V17, V19, V20, V22, V23, V25, V26, V30. **New this round,
  complete: V16 (f430c25f6c), V17 and V30 (1df5854c1e), V22 (c2beef6fe8),
  V23 (24a791aeae).**
- **Incomplete:** 6. V12 (T3250), V14 (PA-V27, T3145), V15 (T4199), and
  **new this round: V18** (beccd4da37; the 10 s settle ends on any input in
  the window, and a changing page is still decoded on the GUI thread; no
  task), **V21** (4c62a0cea3; backdrop render per width, T4207), **V24**
  (81aaf7dddc; about a thousand one-line texts are still measured and drawn
  off screen per scroll step; no task).
- **Still open:** 18 (V27 to V29, V31 to V45). V39 is a little smaller on
  still drag steps (dd563c6ac6, T4153) and is counted here.
- **Changed:** 0.
- **Wrong:** 2 (V02, V10), as audit-8.
- **New:** 2. V46 (P3, from beccd4da37 T3050: a fold or drag ghost waiting
  on an unchanged capture is never answered); V47 (P3, from 81aaf7dddc
  T3056: the wrap cache's size and retention).

Counts: 19 fixed, 6 incomplete, 18 still open, 0 changed, 2 wrong, 2 new.

**Verdicts that differ from audit-8:** V16, V17, V22, V23, V30 (still open
-> fixed); V18, V21, V24 (still open -> fixed (incomplete)).

**Task actions:**

- T3145 (PA-V27): add PA-V46; the one-line fix (post `WM_APP_HERO_SNAP` on
  the unchanged path) does not wait for the rest of that task.
- New task (P3): the V18 remainder, "a settled hero viewer tile is captured
  again after every pause in typing anywhere in the window".
- New task (P3): PA-V47 with the V24 remainder, "the notes renderer still
  measures and draws every bullet and heading per scroll step, and its wrap
  cache keeps a run per word".
- Re-point cites by the offset table: T3145, T3146, T3250, T3310 to T3314,
  T3874, T4134, T4135, T4199.

**Open P0/P1 in area V:** none. Open work is P2 (T3145 to T3147, T3250,
T3310, T3311) and P3 (T3312, T3313, T3314, T3874, T4134, T4135, T4199,
T4207, PA-V46, PA-V47, and the V18 and V24 remainders).
