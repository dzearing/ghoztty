# Audit-6, area V: viewer panes (T3877)

- **Date:** 2026-12-05
- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page added since audit-5
  (`viewer_comp.zig`, `viewer_band_comp.zig`, `viewer_cards_comp.zig`,
  `viewer_uia_host.zig`), the nav bar, find card and contents card, What's
  New, diff/git-status viewers, page assets, screenshots, and the viewer
  workers `ViewerDocumentRead`, `ViewerResourceServe`, `ViewerImageDecode`)
- **This is audit-6, a re-audit of `../audit-5/V-findings.md`.**
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** `../audit-5/V-findings.md` (PA-V01 to PA-V37), `../audit-5.md`
  for the PA-to-task map, and the task files under
  `docs/design/windows-parity-tasks/`.
- **Baseline:** nothing was run. Every cost below is marked quoted (from a
  task file or commit message), computed or inferred.

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git diff -U0 5eaac0760a 20800f5d47 -- src/apprt/win32/ViewerPane.zig`
was read whole outside its test section, and every audit-5 line number was
carried through its hunks to HEAD, then the code at the HEAD line was read.
The four new viewer files, the diffs of `ViewerNavBar.zig`,
`ViewerFindBar.zig`, `ViewerTOCPanel.zig`, `viewer_toc_place.zig`,
`hero_snap_schedule.zig`, `scripts/perf-baseline.ps1`, and the `Window.zig`
hunks of T4093 and T4097 were read. The parts of `chrome_comp.zig` the viewer
calls (`viewerAdopt`, `bandUpload`, `bandPlace`, `mirrorEnsure`, `panePlace`,
`paneClip`, `writePose`, `commit`) were read at HEAD. Nothing was built, run
or launched. "High" means the cited lines were read at HEAD and the mechanism
traced; "medium" means the code was read but the size of the cost depends on
a runtime fact this audit did not measure.

## What moved since audit-5

`git diff --stat 5eaac0760a 20800f5d47` over `Viewer*`, `viewer*`,
`webview2*`, `gdiplus_decode.zig`, `git_run.zig`, `hero_snap_schedule.zig`,
`worker_pool.zig`, `src/viewer`, `src/renderer/gl_comp_present.zig`,
`scripts/perf-baseline.ps1`: 42 files, +3527 / -10067. Two things account
for nearly all of it:

1. **The feedback composer is gone from Windows** (T3960, T3961, T3962,
   following Mac's 51905d81f8). Deleted: `ViewerFeedbackBar.zig`,
   `ViewerFeedbackSend.zig`, `ViewerFeedbackWeb.zig`, `ViewerWorktreeProbe.zig`,
   `viewer_feedback_a11y/_acc/_carousel/_composer/_focus/_layout/_paint.zig`.
   `ViewerPane.zig` is 13488 lines (was 13953).
2. **A second way to host the page** (T4077 to T4099): with
   `GHOZTTY_VIEWER_COMP=1` the page is a DirectComposition visual in the
   window's pane layer, not a child window. **Off by default**
   (`viewer_comp.zig:31-36`: an unset variable returns false). About 830 new
   lines in `ViewerPane.zig` (`:5490-6350`, `:7054-7228`) plus four new files.

**Every ViewerPane line number from audit-5 has moved**; all are re-cited
below.

Unchanged since audit-5 (no diff): `webview2.zig`, `ViewerDiffProbe.zig`,
`ViewerDocumentRead.zig`, `ViewerResourceServe.zig`, `viewer_scratch.zig`,
`viewer_content.zig`, `viewer_process.zig`, `viewer_suspend.zig`,
`viewer_watcher.zig`, `viewer_image.zig`, `reload_gate.zig`,
`screen_capture.zig`, `WhatsNewNotesView.zig`, `src/viewer/viewer.html`.
`ViewerImageDecode.zig`, `git_run.zig`, `worker_pool.zig` and
`hero_snap_schedule.zig` changed in comments only.

| Commit | Task | What it did in area V | Perf effect |
|---|---|---|---|
| acc2e9bdfa, 933d53453a, 10e5dddea9 | T3962, T3961, T3960 | removed the feedback composer, its sender, the worktree probe and its 15 s loopback poll, the Quote/Copy bar and the page's selection tracker | improvement: closes PA-V19, V20, V25; shrinks V17, V22; one worker join fewer at pane close; no `selectionchange` post per selection (`viewer_bridge.zig:595` pins it) |
| 38c41dd5d4 | T2654 | `syncBounds` paints what a grow uncovered in the same pass (`paintGrownStrips`) | new GUI-thread fill of the whole page rect on every growing step: PA-V38 |
| bc4f55316e, e6bcd224f9 | T4019 | a left or top edge grow sizes the page one step ahead (`preSizePage`, `Window.predictViewerPages`); on by default | quoted: drag step ~4.0 ms with it against ~4.4 ms without; no finding |
| 974cfa6e5c | T2922 | in a live layout pass the nav bar window is hidden and the host paints its band | improvement, quoted ~0.5 ms of each pass that resized a viewer; reviewed below |
| 147ab7d87d | T4093 | the held viewer move's repaint passes `RDW_NOCHILDREN` | improvement, quoted ~1.3 ms of ~2.1 ms per step; only under `GHOZTTY_RESIZE_COMMIT_AT_FRAME` |
| d17a0ad640 | T4077 | composition-hosted page: container visual, mouse forwarding, cursor | knob-gated; per-step work is PA-V39 |
| 6a95d7e4b1 | T4078 | the address band as a visual in the page's commit; every band paint is uploaded | knob-gated; one band-sized upload per band paint; no finding |
| 6e9a04f426 | T4079 | touch, pen, drag and drop, `CursorChanged` for a composition page | knob-gated; noted under "clean" |
| 417642c608 | T4080 | UI Automation root for a composition page (`viewer_uia_host.zig`) | none; built on the first UIA ask only |
| c78e9c187f | T4084 | find and contents cards mirrored over a composition page | knob-gated; a layer and a mirror kept for the pane's life: PA-V40 |
| 43a148c188, 5fc3563261 | T4085, T4097 | divider drags and sidebar-edge drags move a composition page on the drag thread | knob-gated; adds one more pose write per step (PA-V39) |
| 9dc671a76b | T4086 | rounded clip on the page's container | knob-gated; in PA-V39's count |
| f951e44797, 5d2fed668e | T4092, T4099 | a screen reader running means child-window hosting; a pane already open is rebuilt when one starts or stops | knob-gated; rebuilds every pane at once: PA-V41 |
| 8ee651e29d | T2800 | the contents card's stepped slide takes the debug stall too | none (debug builds) |
| bc8ba1b270, 90bb6b969a | T3881, T3880 | `perf-baseline.ps1`: `-Exe` is honoured; `viewer.open.growth` scored like against like | measurement only; the viewer phase is intact |
| 696a6bb024, 0365df128f, face99a07e, b7d263be27 | T2834, T2930, T2977, T4015 | `gl_comp_present.zig` (renderer) | outside the area; only PA-V08's `processDevice` cite moved (`:533`) |

No task for a PA-V id changed status since audit-5: T3047 to T3056, T3075,
T3145 to T3147, T3250, T3310 to T3314 and T3874 are all `todo`. Three of them
now describe code that no longer exists (see Task actions).

## Verdicts

Cost kind is the audit that produced it: q = quoted from a task file,
c = computed, i = inferred.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | **fixed** by 809ffdede (T3033) (high) | `scripts/perf-baseline.ps1:139`, `:1337`, `:1755` | the `viewer` phase is still there; T3880/T3881 changed what `-Exe` measures and how `viewer.open.growth` is compared, not the phase | none |
| V02 | **wrong** (medium; measurement is T3034's, q) | `webview2.zig:510-519` (file unchanged), `App.zig:3135` | as audit-5 | none; T3034 stays skipped |
| V03 | **fixed** by 336d1ad41 (T3035) (high) | `ViewerPane.zig:1449`, `:1502-1524`, `:1526-1531`, `:1547-1550`, `:1592-1599`, `:8495-8500`; `viewer_suspend.zig` (unchanged) | hide trims and arms the one-shot; the timer suspends; show restores. `setVisible` gained one call (`placeCompPage`, `:1444`) that returns at once on the default path | none. The hole is still PA-V33 |
| V04 | **fixed** by f661522ef (T3036) (high) | `Window.zig:4549`; `ViewerPane.zig:5329-5341`, `:5351-5358`, `:8406-8413`, `:1452` | unchanged mechanism | none |
| V05 | **fixed** by 923dbe45d (T3037) (high) | `ViewerPane.zig:1483-1496`, `:1462-1469`, `:8502-8512`; `reload_gate.zig` (unchanged) | hidden returns `.owed` with no stat | none; the stat is PA-V34 |
| V06 | **fixed** by 1d7b2e7ba (T3038) (high) | `ViewerDiffProbe.zig:184`, `:559`, `:728`, `:897` (file unchanged); `ViewerPane.zig:2101-2107` | `.unchanged` still ends an idle poll after one `git status` | none |
| V07 | **fixed** by 4e50b9d80 (T3039) (high) | `ViewerPane.zig:2028-2043`, `:2061-2079`; `ViewerDiffProbe.zig:352` | one presized UTF-16 buffer; `defer probe.releasePatchBytes()` | none |
| V08 | **fixed** by e15858510 (T3040) (high) | `viewer_toc_comp.zig:135`; `viewer_toc_place.zig:453`, `:534-545`, `:553-560`, `:567`; `src/renderer/gl_comp_present.zig:533` | the host still takes `processDevice()` and both slide ends call `releaseComp` | none |
| V09 | **fixed** by 663e4a850 (T3041) (high) | `ViewerPane.zig:7900-7937`, `:7974-7986`, `:8016-8050` | kept buffer, dirty rect only, page rect skipped. T2654 now also fills under an opaque page on a grow (PA-V38), which is the place this fix stopped painting | none. What the fix keeps is PA-V32 |
| V10 | **wrong** as a leak; order corrected by b4655e962 (T3042) (medium) | `ViewerFindBar.zig:764-776` | the file's only change is the `WM_WINDOWPOSCHANGED` arm at `:803-809` | none |
| V11 | **fixed** by 128e8e861 (T3043), with V26 (high) | `ViewerPane.zig:4248-4267`; `ViewerImageDecode.zig` | the `.wic` route parks the request and decodes on the worker | none |
| V12 | **fixed (incomplete)** by b44c4609e (T3044) + e41f7b840 (T3224) + 9619578eb (T3245) (high) | done: `ViewerPane.zig:4135-4140`, `:4495-4502`. Left on the GUI thread: `serveImage` browser route open+stat+read `:4272-4281`, icns `readFileAlloc` `:4293`, `stageImage` stat `:3828-3829`, link-click resolution `viewer_pane_links.zig:245-247`, `:395-396` through `takeIfFile` (`ViewerPane.zig:4504-4516`) | nothing in the remainder changed but its line numbers | T3250 (todo) unchanged; re-point its cites |
| V13 | **fixed** by bde0a487f (T3045) (high) | `ViewerDiffProbe.zig:289-293`; `git_run.zig` `Cancel` | both files unchanged in code | none |
| V14 | **fixed (incomplete)**, as audit-5 (high) | `ViewerPane.zig:5086-5100`; `Window.zig:14421`, `:7033` | the in-flight early return is `:5094` | T3046 closed; remainder is PA-V27 (T3145) |
| V15 | still open (high; cost i) | `ViewerPane.zig:4135-4140`, `:4199`, `:4640`; `ViewerResourceServe.zig:137-147` (unchanged); `src/viewer/viewer.html:8-22` | each asset is read from disk per request and answered `.default` (no cache header) | T3047 unchanged |
| V16 | still open (high; cost c) | `ViewerPane.zig:2089-2092`, `:2101`; `ViewerDiffProbe.zig:643-659` | `probe.snapshot(alloc)` still runs before `probe.complete()`, so every `.unchanged` 2 s poll pays it | T3048 unchanged |
| V17 | **changed: smaller** (high; cost i) | `ViewerPane.zig:1896-1901`, `:8478-8494` | the 15 s loopback poll and its timer were deleted with the worktree probe (acc2e9bdfa, T3962; `:259-263` records the retired timer ids). What is left is the 2 s `git-status:` diff timer, still armed while hidden with only its work gated (`:8491`) | T3049 (todo): drop the loopback half from it |
| V18 | still open (high; cost i) | `ViewerPane.zig:4836-4866`, `:5028`; `gdiplus_decode.zig:120-152`; `hero_snap_schedule.zig` (comment change only) | full-page PNG capture, decoded with `gdiplus_decode.decodeScaled` on the GUI thread | T3050 unchanged |
| V19 | **fixed by removal**: acc2e9bdfa (T3962), complete (high) | `viewer_feedback_paint.zig` and `ViewerFeedbackBar.zig` no longer exist; `ViewerPane.zig` has no `feedback` field (`:910-915`) | the composer that repainted its band per hover is gone from the build | close T3051 as obsolete |
| V20 | **fixed by removal**: acc2e9bdfa (T3962), complete (high) | `ViewerPane.zig:910-925` (no `feedback_images` field); `viewer_feedback_images.zig` is still in the tree for `clipboard_image.zig` and `screen_capture.zig`, but no pane holds a `Store` (searched: no other user of the type in `src/apprt/win32`) | nothing accumulates pasted pictures any more | close T3052 as obsolete |
| V21 | still open (high) | `ViewerPane.zig:3323-3334` | `setTOCWidthLive` calls `updateTOC` per accepted move | T3053 unchanged |
| V22 | **changed: smaller** (high) | `ViewerPane.zig:1414-1422` | the composer window is no longer created (acc2e9bdfa); the find card is still built at pane create for every pane | T3054 (todo): the find card is what is left |
| V23 | still open (high) | `ViewerPane.zig:2747-2748`, `:2782-2791`, `:5387-5392` | `adoptFrame` is still the only caller of `pruneFrames`; `resources_dir` resolved per pane. A re-host (T4099) does release the frames (`releaseWebView`, `:1140`) | T3055 unchanged |
| V24 | still open (file unchanged) | `WhatsNewNotesView.zig:239-270` | full `renderer.render` per paint | T3056 unchanged |
| V25 | **fixed by removal**: acc2e9bdfa (T3962), complete for area V (high) | `ViewerFeedbackSend.zig` no longer exists; the only `std.Thread.spawn` left in `Viewer*.zig`/`viewer*.zig` is in tests (`ViewerPane.zig:11802`, `:11912`, `:12595`) | the last viewer worker that spawned its own thread is gone | T3075 (todo): strike the viewer feedback sender from its list; its other threads are other areas' |
| V26 | **fixed** by 128e8e861 (T3043) (high) | `ViewerPane.zig:4248-4256` | the `.wic` branch returns before any file read | none |
| V27 | still open (high) | `ViewerPane.zig:5094`, `:5048-5054`, `:5092`, `:5033` | `releaseSnapshot` still returns while a capture is in flight and the late answer is decoded and kept; the T2635 path (`exact_want` cleared at `:5092`) is unchanged. One more way to the same state, knob-gated: a re-host (`:7169`) kills the token an in-flight capture answers through, so `snap_in_flight_since_ms` stays set until the scheduler's stale timeout (`:4884`) and `releaseSnapshot` keeps the old picture until then | T3145 unchanged (todo) |
| V28 | still open (high) | `ViewerPane.zig:7021-7035` | `handleProcessFailed` reloads with no look at `self.visible`, after `wakeForWork` | T3146 unchanged (todo) |
| V29 | still open (inferred, as before) | `viewer_process.zig:61-65` (file unchanged) | `render_process_unresponsive` still spends a restart | T3147 unchanged (todo) |
| V30 | still open (high) | `ViewerPane.zig:7044-7052`, `:7802-7807`, `:8478-8494` | `dropController` and `fail` kill no timer; a failed `git-status:` pane still runs 1 git per 2 s while visible | folded into T3049, unchanged |
| V31 | still open (high; cost i) | `ViewerPane.zig:1182-1203`; `ViewerDocumentRead.zig:162-166`, `ViewerResourceServe.zig:375-388`, `ViewerImageDecode.zig:373-376` | pane close still joins the diff, image, document and resource workers on the GUI thread with no cancel. Two joins fewer than audit-5 (worktree probe, feedback sender, both deleted) | T3311 (todo, P2) |
| V32 | still open (high; cost c) | `ViewerPane.zig:7943-7955`, `:1432-1470`, `:5090`, `:1057` | `glassPixels` still only grows (`n + n/4`); `setVisible(false)` still does not call `releaseGlassBuf` | T3310 (todo, P2; = PA-M20) |
| V33 | still open (high; cost i); **one more way in, knob-gated** | `ViewerPane.zig:1503`, `:6352-6369`, `:1449`, `:4937` | `applySleep` returns when there is no controller; `adoptController` sets `c.setVisible(self.visible)` (`:6369`) and never calls `applySleep`. New: a re-host (T4099) of a hidden pane makes a fresh controller the same way, and `sleep_gate` is not reset, so the rebuilt page of a background tab is not trimmed (PA-V41) | T3312 (todo, P3) |
| V34 | still open (high; cost i) | `ViewerPane.zig:1475-1479`, `:1486`, `:1464`, `:1872`, `:3592`, `:1820` + `:1834-1837` | `fileStamp` and `isReadableFile` are synchronous `statFile` calls on the GUI thread | T3250 (todo) names it |
| V35 | still open (high; cost c) | `ViewerPane.zig:6389`, `:3892-3897`, `:1206-1209`; `viewer_scratch.zig` (unchanged) | every pane claims a scratch folder at adopt and deletes the tree at close, on the GUI thread. A re-host calls `mapImageScratch` again but `image_scratch` is already set, so no second claim | T3313 (todo, P3) |
| V36 | still open (high; cost c) | `ViewerPane.zig:3820-3836`; `ViewerImageDecode.zig:144-149`; `viewer_content.zig:742`, `:748` | a 2 MB to 512 MB browser-route picture is `copyFile`d into `%TEMP%` per revision | T3314 (todo, P3) |
| V37 | still open (high; cost i) | `ViewerPane.zig:5028-5047`, `:4894`, `:4903-4921`; `gdiplus_decode.zig:120-152`; `Window.zig:14228` | `decodeScaled` (`:5028`) still runs before `exactFits` (`:5033`); a misfit still re-asks from inside the completion (`:5038-5045`), up to `exact_max_tries` = 8. `decodeScaled` still knows the source size (`gdiplus_decode.zig:134-138`) before the pixel decode (`:141`) | T3874 (todo, P3) unchanged |

**Totals for V01 to V37:** 14 fixed (V01, V03 to V09, V11, V13, V19, V20,
V25, V26), 2 fixed (incomplete) (V12, V14), 17 still open (V15, V16, V18,
V21, V23, V24, V27 to V37), 2 changed (V17, V22), 2 wrong (V02, V10).
Changed from audit-5: V19, V20, V25 (open to fixed, by removal), V17 and V22
(open to changed: smaller). All five by acc2e9bdfa (T3962).

## Fix-commit review

No commit since audit-5 names a PA-V id. The commits that claim a perf or
latency gain in the area, or that closed a PA item as a side effect:

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| acc2e9bdfa (with 933d53453a, 10e5dddea9) | T3962 | removes the dead feedback composer | real and complete on Windows: no pane field, timer id, message or worker is left (`ViewerPane.zig:187-189`, `:259-263`, `:2864-2867`); `.quote` messages are parsed and dropped (`:2867`) | none. It was not filed as a perf fix; it closes V19, V20, V25 and shrinks V17, V22, V31 |
| 974cfa6e5c | T2922 | a live layout pass no longer moves and repaints the nav bar window (~0.5 ms per pass, q) | real: `ViewerNavBar.place` hides the bar when `pane.live_layout` is set (`ViewerNavBar.zig:613-615`, set at `ViewerPane.zig:5247-5249`) and paints the band once into the host's DC in the same pass, then validates it (`ViewerNavBar.zig:679-685`). Never while the field is being edited (`:550-552`) | none found. The band is still painted every resized pass; that is the paint the bar did before |
| 147ab7d87d | T4093 | `RDW_NOCHILDREN` on the held move's repaint saves ~1.3 ms per viewer step (q) | real: `Window.zig:22952` in `releaseFrameHold`; `RDW_NOCHILDREN` is `0x0040` (`win32.zig:1064`). Children paint from their queued `WM_PAINT`. Only on the `GHOZTTY_RESIZE_COMMIT_AT_FRAME` path | none |
| bc4f55316e, e6bcd224f9 | T4019 | the page is sized a step ahead on a left or top grow, at no step cost (q: 4.0 ms against 4.4 ms) | real: `preSizePage` only ever grows the page (`ViewerPane.zig:5222-5225`), skips a repeat ask (`:5229`), and `syncBounds` clears the guess (`:5177`); a guess the drag did not reach is dropped at `:5268` and `Window.zig:22898-22902` | a wrong guess makes the browser lay out one size it never shows; the cap is 64 px and one step. Not a finding: measured in the task at no step cost |
| 38c41dd5d4 | T2654 | a grow no longer shows unpainted host between the page and the card rim | a visual fix, and it works by painting more | PA-V38 |
| 5fc3563261 | T4097 | a sidebar-edge drag moves a composition page with the terminals | real: each viewer preplaced at `Window.zig:18949` goes into the drag thread's model with its band and card mirror (`:19099-19120`). The added work per drag move is one small array scan per viewer per probe (`:19079-19083`) | none beyond PA-V39's per-step writes |
| 43a148c188 | T4085 | a divider drag moves a composition page in the same commit as the terminal | real: `preplaceCompAt` (`ViewerPane.zig:6126-6147`) writes under the caller's held batch | one more full pose write per step: PA-V39 |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V38 | P3 | `ViewerPane.zig:5184-5189`, `:8060-8102`; `viewer_glass.zig:79-90` | every `syncBounds` in which the host grew fills the **whole page rect** with GDI on the GUI thread, besides the grown strip (c: page w x h x 4 bytes written per step; ~6 MB at 1600 x 1000) | fill only where the page is not yet, or skip when the host did not move |
| V39 | P3, knob-gated | `ViewerPane.zig:5987-6057`, `:6126-6147`, `:6154-6172`, `:8262`, `:8293`; `chrome_comp.zig:2270-2288`, `:2349-2395` | a composition page's placement is rewritten in full, with no "nothing moved" test, two to three times per drag step (c: about 60 DirectComposition property writes and a child-window walk each time) | remember the last pose and card set; return when equal |
| V40 | P3, knob-gated | `ViewerPane.zig:6032`, `:6178-6183`; `viewer_cards_comp.zig:42-64`; `chrome_comp.zig:2310-2333`; `Window.zig:2093-2099` | the first find or contents card opened over a composition page makes the host a layered window and hangs a live mirror of it; neither is undone when the card closes (i: one host-sized surface kept for the pane's life) | drop the mirror when no card is open |
| V41 | P3, knob-gated | `ViewerPane.zig:7075-7087`, `:7144-7174`, `:6352-6369`; `Window.zig:20426` | a screen reader starting or stopping closes and recreates the web view of every ready viewer pane in every tab in one message, hidden tabs included, and the rebuilt hidden pages are not trimmed | rebuild visible panes now and hidden ones when shown |

### PA-V38: a growing viewer fills its whole page rect on every step (P3)

Introduced by 38c41dd5d4 (T2654). On the default path.

`syncBounds` now ends its bounds work with
`self.paintGrownStrips(h, old_w, old_h, width, height)`
(`ViewerPane.zig:5184-5189`). When either dimension grew
(`viewer_glass.grownStrips`, `viewer_glass.zig:79-90`) and the host is
visible, it:

1. takes a DC with `GetDCEx` and walks the host's child windows to cut the
   pane's own chrome out of the clip (`:8065-8076`);
2. paints the one or two grown strips through `paintRect` (`:8083-8090`);
3. **then fills the entire page rect** with a solid brush made for the call
   (`:8077-8082`, `:8097-8100`), whenever the page is opaque;
4. paints the nav band again if the bar is drag-hidden (`:8101`).

Step 3 is deliberate: the comment at `:8091-8096` says the browser follows
its host's move a frame late, so on a step that both moves and grows the
host, host pixels under the page's old place show. But the fill runs on every
growing step, including a pure right-edge or bottom-edge grow where the host
did not move and only the strip is new. It also undoes, for these steps, the
saving PA-V09's fix made (T3041 stopped painting under an opaque page).

**Cost (computed, not run):** page width x page height x 4 bytes written by
GDI on the GUI thread per growing step: about 6.4 MB for a 1600 x 1000 page,
on top of a `CreateSolidBrush`/`DeleteObject` pair and the child walk. T2654's
task file films the visual result and records no time for the paint;
`sync_cost` (`:5123-5133`) does not time it apart from the sync total. T4019
later quotes ~4.0 ms for a whole left-grow drag step with this in place, so
the fill is some part of that, not more.

**Trigger:** every step of a window-edge grow, a divider drag for the pane
that grows, and a fold glide that grows a viewer.

**Fix:** fill the page rect only on a step where the host's origin moved
(the case the comment describes); on a pure grow fill only the strips. Time
the call in `sync_cost` so a film run can say what it costs. **Risk:** low;
the film oracle for T2654 (`resize-sync-onscreen.ps1 -Drags right-grow`)
covers it.

**Priority:** P3. Bounded by the pane's size, only while growing, and the
step it sits in was measured inside its budget.

### PA-V39: a composition page's placement is rewritten in full, several times a step (P3, knob-gated)

Introduced by d17a0ad640 (T4077), widened by T4078, T4084, T4085, T4086.
Only with `GHOZTTY_VIEWER_COMP=1`.

`placeCompPage` (`ViewerPane.zig:5987-6057`) has no test for "nothing
changed". Each call reads the host's style and client rect, maps it to the
top-level, walks the host's child windows for open cards (`openCards`,
`:6154-6172`), and then writes: the band's offset and four piece clips
(`chrome_comp.zig:2270-2288`), the mirror's the same when one exists, each
rider's rounded clip (eight radii, `SetClip`, four edges: `:2365-2395`) and
pose (`writePose`, `chrome_comp.zig:773-792`), and the page container's
offset and rounded clip, then a commit (`:2349-2357`).

It is called from `WM_SIZE` (`:8262`) and from `WM_MOVE` (`:8293`) of the
host, from `setVisible` (`:1444`), `setCompShape` (`:6093`),
`compCardsChanged` (`:6190`, on every `WM_WINDOWPOSCHANGED` of the find card
and the contents card: `ViewerFindBar.zig:806`, `ViewerTOCPanel.zig:902`),
`navEditChanged` (`:6237`) and `fail` (`:7807`). In a divider or sidebar-edge
drag `preplaceCompAt` (`:6126-6147`, from `Window.zig:18949`) writes the
riders and the page once more before the layout pass. So one drag step that
moves and resizes the viewer writes the same pose three times.

**Cost (computed):** about 60 DirectComposition property writes per
`placeCompPage` with a band, a mirror and a rounded card, plus roughly ten
user32 calls and the child walk; about 150 writes per drag step per viewer.
These are in-process calls and inside a layout pass the commits are held
into one (`chrome_comp.zig:1513-1517`), so the time is small (inferred: tens
of microseconds a step; not measured). Outside a pass each call commits on
its own: a stepped contents-card slide commits once per step through
`compCardsChanged`.

**Fix:** keep the last written pose, shape, shown flag, band hole and card
rects on the pane, and return from `placeCompPage` when they are all equal.
**Risk:** low, but a host rebuild (`comp_epoch`) and the drag thread's
`invalidate` (`:6023`) must still force a write.

**Priority:** P3. Listed so it is measured before the knob becomes the
default, not because it is known to cost a frame.

### PA-V40: the card mirror and its layered host are kept for the pane's life (P3, knob-gated)

Introduced by c78e9c187f (T4084). Only with `GHOZTTY_VIEWER_COMP=1`.

The first time a find or contents card is open over a composition page,
`placeCompPage` calls `ensureLayeredHost` (`ViewerPane.zig:6032`,
`:6178-6183`), which makes the viewer host `WS_EX_LAYERED` through
`Window.composeOpaqueLayer` (`Window.zig:2093-2099`) unless the window had
already done so. `Cards.place` then builds a mirror of the host's surface
with `CreateSurfaceFromHwnd` (`viewer_cards_comp.zig:59`,
`chrome_comp.zig:2310-2333`).

When the card closes, `Cards.place` is called with no pieces: because the
mirror already hangs in the tree it does not take the early return at
`viewer_cards_comp.zig:54-57`, and it places four empty clips (`:61`). The
mirror visual, its five visuals and the `CreateSurfaceFromHwnd` surface stay
until the page is dropped (`dropCompPage`, `ViewerPane.zig:6275-6276`), and
nothing removes the layered style.

**Cost (inferred, not run):** a layered child window has its own redirection
surface, the size of the host (width x height x 4 bytes, in the compositor's
memory, not the process's private bytes), and the mirror keeps a reference to
it. In a window whose GDI children are already layered (`Window.zig:4538`)
the surface exists anyway and only the mirror's objects are extra.

**Trigger:** once per viewer pane that ever opens find or the contents card.

**Fix:** when the placement shows no card, drop the mirror
(`self.cards.drop(h)`); it is rebuilt on the next open. Whether to undo the
layered style is a visual question (a style flip repaints). **Risk:** low.

**Priority:** P3.

### PA-V41: a screen reader starting or stopping rebuilds every viewer at once (P3, knob-gated)

Introduced by 5d2fed668e (T4099). Only with `GHOZTTY_VIEWER_COMP=1`: with
the knob off both the chosen and the current hosting are `window_knob_off`
and `needsRehost` is false (`viewer_comp.zig:80-84`, `:131-133`).

`Window.forwardToPanes` calls `recheckHosting` on every viewer pane of every
tab for each `WM_SETTINGCHANGE` (`Window.zig:20426`). When the screen-reader
flag has changed since the pane's web view was made, the pane reads its
scroll offset and then `rehost` (`ViewerPane.zig:7144-7174`) closes the
controller (`releaseWebView`, `:7169`) and calls `start` again (`:7173`).
The comment at `:7072-7074` says a hidden pane is rebuilt like any other.

So one settings broadcast makes N controller creations and N page loads in
the same burst, background tabs included. That is the cost T3036 (PA-V04)
removed from session restore by deferring a hidden pane's start. The rebuilt
hidden page is also not put back to sleep: `adoptController` does not call
`applySleep` (`:6352-6369`, PA-V33) and `sleep_gate` keeps the old page's
state, so its memory target is not set low again until the pane is shown and
hidden.

**Cost (inferred, not run):** per pane, one renderer start and one full page
load; for a window restored with many viewer tabs, all of them at once on the
GUI thread's completions. The check itself, when nothing changed, is one
`SystemParametersInfoW` and one environment read per pane per broadcast
(`:7059-7061`, `viewer_comp.zig:31-36`), which is negligible.

**Trigger:** Narrator, NVDA or JAWS starting or stopping. Rare.

**Fix:** re-host a visible pane now; for a hidden one record that its hosting
is stale and pay it in `setVisible(true)`, the way a deferred start is paid
(`:1452`). **Risk:** low; `hosting` already records the choice.

**Priority:** P3. Rare, and the user who triggers it has just started a
screen reader.

## Checked and found clean

- **The default path pays nothing for the composition code.** Every entry
  point returns on its first test when `comp_visual` or `comp_controller` is
  null: `placeCompPage` (`:5988`), `forwardCompMouse` (`:6289`), `compCursor`
  through `applyCompCursor` (`:6334`), `forwardCompPointer` (`:5842`),
  `compUiaRoot` (`:5674`), `navBandPainted` (`:6207`), `compCardsChanged`
  (`:6189`), `navEditChanged`. The host's `wndProc` now names the mouse,
  cursor, pointer and `WM_GETOBJECT` messages (`:8522-8546`) and passes each
  to `DefWindowProcW`, where they went before.
- **The knob is read per pane start, not per message.**
  `viewer_comp.enabled()` allocates and frees one environment string
  (`viewer_comp.zig:31-36`); its callers are `startCompController` (`:5502`)
  and the two re-host checks.
- **The debug lines in `placeCompPage`** (`:6043-6056`) are `log.debug`,
  compiled out of release builds (`src/main_ghostty.zig:523`).
- **T4078's band upload** runs once per band paint, not per frame:
  `ViewerNavBar.paintBuffered` is its only caller (`ViewerNavBar.zig:1428-1438`),
  the surface is reused while the buffer's size holds
  (`chrome_comp.zig:2246`), and `bandUpload` does not commit.
- **T4079's input forwarding.** A mouse move is one `SendMouseInput` and, on
  `WM_SETCURSOR`, one `get_Cursor`. A touch or pen message builds a new
  pointer-info object and sets about 25 properties on it
  (`:5874-5926`); that is per contact message and only for touch and pen.
  The drop target is one object per pane, revoked and cut loose in
  `dropCompPage` (`:6245-6250`).
- **T4080's UI Automation host** is created on the first UIA root ask, not at
  pane create (`:5675-5685`); a failure is remembered (`comp_uia_warned`) so
  it is not retried per query; the GIT cookie is revoked on detach
  (`viewer_uia_host.zig:207-209`).
- **A re-host leaks no environment reference.** `releaseWebView` leaves
  `self.env` alone and `onEnvironmentReady` only takes a reference when it is
  null (`:5428-5431`). Handlers, frames and the composition objects are all
  released (`:1082-1150`, `:6242-6283`).
- **T4019's prediction** asks the browser for a size only when it differs
  from the last ask (`:5229`) and never shrinks the page (`:5222-5225`).
- **T2922's band paint** validates the band after painting it
  (`ViewerNavBar.zig:683`), so the host does not paint it a second time from
  the queue.
- **T4097's model** adds no allocation: the viewers ride in a fixed array on
  the stack (`Window.zig:18931-18932`).
- **The selection tracker is gone.** No script the pane injects listens for
  `selectionchange` (`viewer_bridge.zig:595` is a test that says so);
  `composer.js` is still in `src/viewer` but `viewer.html:8-22` does not load
  it.
- Everything audit-5 listed as clean was re-read where its file changed
  (`renderHidden` `:4934-4940`, `exactSnapRequest` `:4903-4921`, the hidden
  gates `:1486`, `:8491`, `wakeForWork` `:1592-1599`) and still holds.

**Not covered:** the compositor-side cost of a web page drawn through a
rounded clip, or of the card mirror while a card animates (GPU and DWM time;
needs a run). `comp_drag.zig`, `comp_tree.zig` and the drag thread itself
(another area's). The body of `viewer_uia_host.zig` beyond create, detach and
the screen-reader read. `viewer_comp.zig`'s pure geometry helpers.
`webview2_iface.zig` (+478 lines of vtable declarations, not read line by
line). The page-side cost of `diff.js`, `image.js`, `viewer.js`.
`viewer_feedback_doc/_page/_report.zig` (still in the tree, no longer
reached from a Windows pane). `screen_capture.zig` and `banner_markdown.zig`
(unchanged). `src/apprt/gtk/`. `baseline-5.json` was not read.

## Summary

- **Fixed (all rounds):** 16 of 37. Fourteen complete: V01, V03 to V09, V11,
  V13, V26 (as audit-5, re-verified at HEAD) and **V19, V20, V25, new this
  round, all by removal in acc2e9bdfa (T3962)**.
- **Incomplete:** 2. V12 (remainder T3250, with PA-V34), V14 (remainder
  PA-V27, T3145).
- **Still open:** 17 (V15, V16, V18, V21, V23, V24, V27 to V37).
- **Changed:** 2. V17 (the loopback poll is gone; the hidden diff timer is
  left) and V22 (the composer window is gone; the find card is left), both by
  acc2e9bdfa.
- **Wrong:** 2 (V02, V10), as audit-5.
- **New:** 4. V38 (P3, default path, from 38c41dd5d4 T2654); V39, V40, V41
  (P3, only with `GHOZTTY_VIEWER_COMP=1`, from T4077/T4085, T4084, T4099).

**Task actions:**

- Close as obsolete (code deleted by T3962): T3051 (PA-V19), T3052 (PA-V20).
- T3075: remove the viewer feedback sender from its list (PA-V25).
- T3049 (PA-V17): the loopback poll half is gone; the diff timer and PA-V30
  remain.
- T3054 (PA-V22): only the find card is left.
- T3311 (PA-V31): four worker joins now, not six.
- T3312 (PA-V33): add the re-host path, or fix it with PA-V41.
- T3250 (PA-V12 remainder): link-click sites are now
  `viewer_pane_links.zig:245-247`, `:395-396`.
- New tasks: PA-V38 (P3). PA-V39, PA-V40, PA-V41 (P3) belong with the work
  that makes `GHOZTTY_VIEWER_COMP` the default (T4074's steps); they should
  be settled before that knob flips.
- No change: T3047, T3048, T3050, T3053, T3055, T3056, T3145 to T3147, T3310,
  T3313, T3314, T3874.

**Open P0/P1 in area V:** none. Open work is P2 (T3047 to T3050, T3053 to
T3056, T3145 to T3147, T3250, T3310, T3311) and P3 (T3312, T3313, T3314,
T3874, PA-V38 to PA-V41).
