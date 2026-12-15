# Audit-12, area V: viewer panes (T4259)

- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, and the viewer workers)
- **Date:** 2026-12-14
- **Audit: audit-12, a re-audit of `../audit-11/V-findings.md`** (PA-V01..PA-V50)
- **Commit audited:** b48f1993f2 (audit-11 was 8d6825ed75)
- **Input:** `../audit-11/V-findings.md`, `../audit-11.md`, `../README.md`, the
  task files under `docs/design/windows-parity-tasks/`,
  `../audit-6/V-findings.md` and `../audit-7/V-findings.md` for the original
  text of PA-V38 to V43

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-11; every cost is quoted from a commit or task (q),
computed from the code (c), or inferred (i), and says which.

## Method

1. `git log --oneline 8d6825ed75..b48f1993f2` (259 commits) and
   `git diff --stat 8d6825ed75 b48f1993f2 -- src/` (75 files).
2. Seven commits change area files. Each diff was read in full:
   - e9e264320b (T3218): `ViewerPane.zig` (`readScale`, `parked_scale`), 17
     lines of `Window.zig`;
   - 9250a42d7f (T4275): `ViewerPane.zig` (page title, favicon),
     `webview2_iface.zig` (`ICoreWebView2_15`), `gdiplus_decode.zig`
     (`decodeIcon`), the header half of `Window.zig`;
   - 94d7e0508e (T4081): `viewer_comp.zig` (`knobAllows`, the default flip),
     one log line in `ViewerPane.zig`, two comments;
   - d4305525b7 and 3e8433f933 (T4074, T4330): `commit_coherence.zig` (an
     oracle, off unless `GHOZTTY_COMMIT_COHERENCE=1`), `compPoseAt` split out
     of `preplaceCompAt`;
   - f19d7744c7 (T4074): `setDragFade`, `viewer_comp.dragFadeRefusal`;
   - 342a23a36d (T3222): `src/viewer/image.js`.
3. Six more commits reach a viewer from outside the area and their source
   diffs were read in full: 21c247c00a (T2516), f1ee114f6b (T4300),
   3dc8441516 (T4332), 29d7eab5b1 (T4345), all `Window.zig`; a24e05f850
   (T4331, `system_colors.zig`); f3bf167714 (T3171, release-notes paths,
   build-time only).
4. Around the changes the code was read at HEAD, not only the hunks:
   `ViewerPane.zig:1537-1640`, `:2154-2190`, `:3979-3998`, `:4048-4058`,
   `:4429-4453`, `:4663-4676`, `:5208-5262`, `:5347-5366`, `:5450-5560`,
   `:5822-5862`, `:6335-6480`, `:6606-6700`, `:6734-6771`, `:6900-6938`,
   `:7599-7618`, `:7727-7750`, `:7779-7882`, `:7963-8122`, `:8903-8950`;
   `Window.zig:3850-3870`, `:4822-4832`, `:10010-10085`, `:15279-15335`,
   `:19295-19394`, `:21090-21205` (hunks), `:22915-22930`, `:25440-25460`,
   `:25576-25725`; `commit_coherence.zig:232-345`; `viewer_comp.zig:1-120`;
   `gdiplus_decode.zig:219-288`; `PaneView.zig:310-320`, `:363-367`.
5. For each PA id: its task file's front matter (status, commits). For every
   id that is not closed, at least one cited line was re-read at HEAD; the
   table marks which ("re-read").
6. New findings only from code read in steps 2 to 4.

## What moved since audit-11

**No PA-V id closed.** No task that carries a PA-V id has a commit in the
range. Nothing in area V was fixed this round.

**The composition-hosted page is the default (94d7e0508e, T4081,
2026-12-13).** `viewer_comp.enabled()` now answers true unless
`GHOZTTY_VIEWER_COMP` is `0`, `false` or `off` (`viewer_comp.zig:38-50`). So
PA-V39, V40, V41 and V43, each "knob-gated" in every round since audit-6, are
on every viewer's path, and audit-6's clean item "the default path pays
nothing for the composition code" no longer holds. T4135, whose title is
"settle the composition-hosted viewer's costs before GHOZTTY_VIEWER_COMP
becomes the default", is still `todo` at P3 with no commits. See "Task
actions".

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `ViewerPane.zig` (14708 -> 15033 lines) | parked scale; page title and favicon (about 150 lines); `setDragFade`; `compPoseAt`; oracle hooks; one test | T3218, T4275, T4074, T4330, T4081 |
| `viewer_comp.zig` | `knobAllows`, default on; `dragFadeEnabled`, `dragFadeRefusal` | T4081, T4074 |
| `webview2_iface.zig` | `ICoreWebView2_15`, the two favicon handler IIDs | T4275 |
| `gdiplus_decode.zig` | `decodeIcon` | T4275 |
| `commit_coherence.zig` (new) | the page/rider/gutter commit oracle | T4074, T4330 |
| `src/viewer/image.js` | the pointer's last fractional position | T3222 |
| `viewer_band_comp.zig`, `viewer_cards_comp.zig` | one comment each | T4081 |

No diff in the range (checked with `git diff --stat` over the paths):
`src/viewer/` other than `image.js`, `ViewerDiffProbe.zig`, `webview2.zig`,
`viewer_process.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`ViewerNavBar.zig`, `viewer_toc_place.zig`, `viewer_glass.zig`,
`whats_new_notes.zig`, `comp_drag.zig`, `worker_pool.zig`,
`ViewerImageDecode.zig`, `ViewerResourceServe.zig`, `git_run.zig`,
`resize_burst.zig`, `hero_snap_schedule.zig`. `chrome_comp.zig` has a diff
(86 lines, oracle hooks among them; area W) and was not read beyond the
`commit_coherence` calls.

**Measured by the baseline this round (q, from the commits; none measured
here).** `scripts/perf-baseline.ps1` grew a viewer phase with numbers for
earlier fixes:

- PA-V04 (T3036): three restored viewer tabs make 1 renderer with the fix, 3
  without (da28def81a, T3173).
- PA-V05 (T3037): 300 saves of a hidden markdown file, 0 renders, 120 owed,
  +0.13 points of app CPU, on a dark-display run (37aa1a8dc1, T3198).
- PA-V07 (T3039): a 5.1 MB patch peaks app private bytes at +44.9 MB and
  settles within 0.1 MB (9d360767e8, T3217).
- PA-V08 (T3040): after 6 and 18 contents-card slides, threads 0 and -1,
  dedicated GPU memory +5.4 MB and +4.8 MB, so a one-time residue, not per
  slide (12e3102d15, T3219; T4337 is filed to attribute it). See PA-V40.
- PA-V03 (T3035): the span exists (5fa48ba617, T3174); its A/B is parked on
  the night window.

**Line offsets in `ViewerPane.zig`, audit-11 line to HEAD line.** 0 below
`:66`; +2 to `:518`; +5 to `:595`; +23 to `:687`; +34 to `:1166`; +38 to
`:1270`; +39 to `:4812`; +46 to `:4847`; +55 to `:5730`; +56 to `:6245`; +57
to `:6341`; +60 to `:6443`; +51 to `:6456`; +67 to `:6611`; +111 to `:6654`;
+112 to `:6763`; +113 to `:7742`; +247 from `:7750` up to the tests; +325
after the T3218 test. `Window.zig` grew by about 2600 lines (pane tabs,
header menu, move undo); its cites are given fresh below, not by offset.

Task status at HEAD: T3310 to T3314, T3874, T4134, T4135, T4199, T4207,
T4214, T4215, T4217, T4231, T4255, T4256, T4228, T3057, T4206, T4247 to
T4250 are `todo` with no commits. T3250 is
`blocked(needs C: free space ... T4341)`. T4229 and T4230 are blocked on the
night film. T4337 (the slide's GPU residue) is new and `todo`.

## Verdicts

`VP` is `ViewerPane.zig`. Confidence is high unless a row says otherwise.
"By offset" means the lines are audit-11's plus the offset above and every
hunk of the file's diff was read. "Re-read" marks lines read at HEAD this
round.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | fixed (809ffdede, T3033), extended | `scripts/perf-baseline.ps1` | the range adds about 1100 lines (T3173, T3174, T3198, T3217, T3219 among them); the script was not read line by line, the commits' claims are quoted above | none |
| V02 | wrong, as before (medium) | `webview2.zig:527-536` (re-read) | no diff | none; T3034 stays skipped |
| V03 | fixed (336d1ad41, T3035), unchanged | `VP:1612-1634` (re-read) | `applySleep` has no hunk. An inactive pane tab (T4276, new this range) reaches it: `Window.zig:9932` calls `setVisible(false)` on a tab behind another | none. The hole is still PA-V33 |
| V04 | fixed (f661522ef, T3036), unchanged | `VP:5642`, `:5664`; `:1556` (re-read) | no hunk; 1 renderer against 3 (q, T3173) | none |
| V05 | fixed (923dbe45d, T3037), unchanged | `VP:1572-1580`, `:1593-1606` (re-read) | no hunk; 0 renders for 300 hidden saves (q, T3198) | none |
| V06 | fixed (1d7b2e7ba, T3038), unchanged | `ViewerDiffProbe.zig` (no diff) | no diff | none |
| V07 | fixed (4e50b9d80, T3039), unchanged | `VP:2172-2187` (re-read) | no hunk; +44.9 MB peak, 0.1 MB kept (q, T3217) | none |
| V08 | fixed (e15858510, T3040), unchanged | `viewer_toc_place.zig` (no diff) | threads return after 18 slides (q, T3219). The +5 MB GPU residue is T4337's | none |
| V09 | fixed (663e4a850, T3041), unchanged | `VP:8786-8790` (re-read) | by offset | none. What it keeps is PA-V32 |
| V10 | wrong as a leak, as before (medium) | `ViewerFindBar.zig` (no diff) | no diff | none |
| V11 | fixed (128e8e861, T3043), unchanged | by offset | no hunk | none |
| V12 | fixed (incomplete), unchanged | left on the GUI thread: `VP:4431-4440` (re-read: `openFile`, `stat`, `respondFile`), `:4452` (re-read: `readFileAlloc`), `:3987-3988` (re-read: `statFile`), `takeIfFile` `:4663-4675` (re-read) | by offset | T3250 (P2) is now `blocked` on C: free space (T4341), not on anything in the code |
| V13 | fixed (bde0a487f, T3045), unchanged | `ViewerDiffProbe.zig:344` (no diff) | no diff | none |
| V14 | fixed, complete (40297c800 T3001, 08a996b4ac T3145) | `VP:5347-5364` (re-read) | no hunk | none |
| V15 | fixed (incomplete), unchanged | left: `VP:4294-4300` (re-read), `:4796-4804` (re-read); `viewer.html` (no diff) | by offset | T4199 (todo, P3) |
| V16 | fixed (f430c25f6c, T3048), unchanged | `ViewerDiffProbe.zig` (no diff) | no diff | none |
| V17 | fixed (1df5854c1e, T3049), unchanged | `VP:1568` (re-read: `syncDiffPollVisibility(visible)`) | by offset | none |
| V18 | fixed (incomplete) (beccd4da37, T3050), unchanged | done: `VP:5219-5226` (re-read). Left: `hero_snap_schedule.zig:157-161` (re-read), the decode at `VP:5233` (re-read); `Window.zig:9716` (`heroSnapTick`) | by offset | T4217 (todo, P3); T4206 (todo) is the Mac half |
| V19 | fixed by removal (acc2e9bdfa, T3962) | no `feedback` field | as audit-9 | none |
| V20 | fixed by removal (acc2e9bdfa, T3962) | no `feedback_images` field | as audit-9 | none |
| V21 | fixed (incomplete) (4c62a0cea3, T3053), unchanged | `viewer_toc_place.zig:142-152` (re-read) | no diff | T4207 (todo, P3) |
| V22 | fixed (c2beef6fe8, T3054), unchanged | by offset | no hunk | none |
| V23 | fixed (24a791aeae, T3055), unchanged | by offset (+55) | no hunk | none |
| V24 | fixed (incomplete) (81aaf7dddc, T3056), unchanged | `whats_new_notes.zig` (no diff; `:168-171` re-read) | no diff | T4214 (todo, P3) |
| V25 | fixed by removal (acc2e9bdfa, T3962) | no production `std.Thread.spawn` added: the range's `ViewerPane.zig` diff has none (diff read in full) | T4275's two handlers are COM callbacks on the GUI thread | none |
| V26 | fixed (128e8e861, T3043), unchanged | by offset | no hunk | none |
| V27 | fixed (08a996b4ac, T3145), unchanged | `VP:5355` (re-read), `:5209-5212` (re-read: the drop) | no hunk | none |
| V28 | fixed (7a3f460c4f, T3146), unchanged | `VP:7603-7612` (re-read), `:1560-1561` (re-read) | no hunk | T4247 (mac), T4248 (linux) todo |
| V29 | fixed (a7226b4433, T3147), unchanged | `VP:7602` (re-read: `.wait => self.startHangCheck()`), `:7631`, `:7672` | no hunk | T4249 (mac), T4250 (linux) todo |
| V30 | fixed (1df5854c1e, T3049), unchanged | by offset | no hunk | none |
| V31 | still open (cost i) | `VP:1288-1309` (re-read: `probe.deinit()`, `decoder.deinit()`, `reader.deinit()`, `serve.deinit()` in a row) | the worker files have no diff | T3311 (todo, P2) |
| V32 | still open (cost c) | `VP:8786-8790` (re-read: `alloc(u32, n + n / 4)`), `:5351`, `:1159` (re-read) | by offset | T3310 (todo, P2) |
| V33 | still open (cost i) | `VP:1613` (re-read: `const c = self.controller orelse return;`), `:6900-6917` (re-read: `adoptController` sets `c.setVisible(self.visible)` and never calls `applySleep`) | by offset. The composition controller, now the default, arrives through the same `adoptController` | T3312 (todo, P3) |
| V34 | still open (cost i) | `VP:1585-1589` (re-read: `statFile`), `:1572-1579` | by offset | T3250 names it |
| V35 | still open (cost c) | `VP:6938` (re-read), `:4051-4056` (re-read) | by offset | T3313 (todo, P3) |
| V36 | still open (cost c) | `VP:3979-3996` (re-read) | by offset | T3314 (todo, P3) |
| V37 | still open (cost i) | `VP:5233` (re-read: `decodeScaled`) before `:5238` (re-read: `exactFits`) | by offset | T3874 (todo, P3) |
| V38 | still open (cost c); **the fill now has no reader on the default path** (i, medium) | `VP:5502` (re-read), `:8903-8944` (re-read: the whole-page `FillRect` at `:8940-8943`) | no hunk. With the page a visual in the pane layer (default since T4081) and its colour laid behind it by a backdrop visual (`placeCompBackdrop`, `:6396`), the host's GDI pixels under an opaque page are covered: the fill's stated reason ("the browser follows its host's MOVE a frame late", `:8933-8938`) is the child-window page's. And across a divider drag, a sidebar-edge drag and every fold glide the host is at alpha 1 (`setDragFade`, T4074/T4345), so the strips, the fill and the deferred nav paint all go to a window that shows nothing. Not run | T4134 (todo, P3): add "skip the fill when `comp_visual != null`" to its fix |
| V39 | **changed: on the default path** (cost c) | `VP:6335-6419` (re-read: no "nothing changed" test; band, cards, riders, page visual, backdrop and `panePlace` on every call), `:6630-6633`, `:1547` | T4081. One write fewer in a divider drag: a page on the dragged gutter is no longer preplaced by `preplaceDragVisuals` (T4332, `Window.zig:21182-21187` skips the `preplaceCompAt` at `:21200`), so its pose is written by the pass only | T4135 (todo, P3): its precondition has passed; see "Task actions" |
| V40 | **changed: on the default path** (cost i) | `VP:6387` (re-read: `if (cards.len > 0) self.ensureLayeredHost(hwnd);`), `:6620-6625` (re-read); the mirror is dropped only at `:6349`, `:6822`, `:6828` (a host rebuild or `dropCompPage`) | T4081. T3219's residue (+5.4 MB dedicated GPU after the first contents slide, not growing with more; q) is what this finding predicts for the first card opened, but nobody has attributed it: a candidate for T4337, not a verdict | T4135; tell T4337 |
| V41 | **changed: on the default path** (cost i) | `VP:7781-7793` (re-read), `:7850-7880` (re-read: `releaseWebView`, `start`, no look at `self.visible`); `Window.zig:22927` (re-read) | T4081. With the knob unset the chosen hosting is `composition`, so a screen reader starting or stopping now rebuilds every ready viewer in every tab on any install | T4135 |
| V42 | still open (cost i), default path | `Window.zig:25440-25455` (re-read: `predictViewerPages`), `:25372`, `:25400`; `VP:5529-5545` (re-read: the `setBounds` at `:5543`), `:5484` | no hunk in these functions | T4134 |
| V43 | **changed: on the default path** (cost i) | `VP:6651-6670` (re-read: `self.placeCompPage(); h.waitCommit();` at `:6667-6668`, inside the drag thread's lock) | T4081: every contents-card slide over a page now takes this road | T4135 |
| V44 | still open (cost i) | `src/viewer/assets.js:58-68` (re-read: `xhr.open("GET", files[i], false);`) | no diff | T4199 (todo, P3) |
| V45 | still open, failure path (cost c) | `src/viewer/assets.js:55`, `:63-66` (re-read) | no diff | T4199 |
| V46 | still open, as audit-11 left it (medium) | `VP:5219-5226` (re-read: the return is before `snap_dirty = true` at `:5260`); `Window.zig:15280` (re-read: `releaseIdleSnapshots` returns for a hero tab), `:7432` (re-read: a drag that ends in hero mode does not release) | no hunk | T4215 (todo, P2) |
| V47 | still open | `whats_new_notes.zig:168-171` (re-read: `clearRetainingCapacity`, `.retain_capacity`) | no diff | T4214 (todo, P3) |
| V48 | still open (cost c) | `Window.zig:25576-25621` (re-read: the spin at `:25609-25617`); `resize_burst.zig:185-198` (re-read) | no hunk in `growLatchGuard`; `resize_burst.zig` has no diff. T4300's divider hold releases without the aimed wait (`Window.zig:10022-10028`: "Not aimed like an edge step's release"), so the spin did not spread to divider drags | T4231 (todo, P2; PA-W33 = PA-V48) |
| V49 | still open (cost i) | `VP:7727-7748` (re-read: `restartBrowser` has no look at `self.visible`), `:7618` | no hunk | T4255 (todo, P3; = PA-M33) |
| V50 | still open (cost c) | `ViewerDiffProbe.zig:513-524` (re-read), `:671-678` (re-read), `:29-32` (re-read: the comment still claims the opposite); `VP:2172-2187` (re-read: no check against `self.diff_file`) | no diff | T4256 (todo, P3) |

**Totals for V01 to V50:** 23 fixed complete (V01, V03 to V09, V11, V13, V14,
V16, V17, V19, V20, V22, V23, V25 to V30), 5 fixed (incomplete) (V12, V15,
V18, V21, V24), 16 still open (V31 to V38, V42, V44 to V50), 4 changed (V39,
V40, V41, V43: now on the default path), 2 wrong (V02, V10). V46, counted
"changed (smaller)" in audit-11, did not move this round and is counted open.

## Fixed this round

None. No PA-V id has a fix commit in `8d6825ed75..b48f1993f2`.

## Review of the other commits that touch the area

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 94d7e0508e | T4081 | the composition-hosted page is the default; `=0` opts out; fallbacks log | does what it says (`viewer_comp.zig:38-50`; `VP:5823-5827`). The knob is still read per pane start and per hosting recheck, not per message | every viewer now pays PA-V39, V40, V41 and V43, and PA-V38's fill becomes waste. No new id: the costs were found in audit-6 and audit-7 and were waiting on this flip |
| 9250a42d7f | T4275 | a live page's `<title>`, host and favicon in its pane header; headers repaint on change, coalesced on the sidebar's 250 ms beat | read. `setPageTitle` (`VP:8001-8010`) compares before it notifies; `notePaneHeaderStale` (`Window.zig:19364-19374`) compares the header's key and skips a hidden pane and a background tab; the repaint is one `repaintRearrangeHeaders` per beat (`Window.zig:3859-3862`). The favicon DIB is 14 DIP square (about 3 KB at 200%) and freed in `deinitRest` (`VP:1335`) | the fetch and decode of the icon are not coalesced or gated: **PA-V51**. `onDocumentTitleChanged` now transcodes the title for template pages too and drops it (`VP:7976-7982`): one small allocation per title event, not a finding |
| e9e264320b | T3218 | a viewer in a parked workspace takes the workspace's scale | read. `readScale` (`VP:4941-4954`) asks one function pointer per call (`Window.zig:4828-4832`: two field reads) and still returns when the scale did not change | none; it removes one re-rasterization on first show (i, from the commit) |
| f19d7744c7, 29d7eab5b1 | T4074, T4345 | the host is faded to alpha 1 across a divider drag, a sidebar-edge drag and a stack glide | read. Asked at each motion's begin and end, not per step (`Window.zig:15315-15321` and its seven callers); `setDragFade` returns at once for a pane already faded (`VP:6746`) | per motion, per viewer in the active tab: on a host already layered, two `SetLayeredWindowAttributes`. On a host that was not (a window where `gdiChildrenLayered()` is false and no card was ever opened), a style flip in, a style flip out and one `RedrawWindow(INVALIDATE or ALLCHILDREN or FRAME)` of the host (`VP:6739-6741`). Small; listed under "Checked", with what it does to PA-V38 |
| d4305525b7, 3e8433f933 | T4074, T4330 | an oracle scores each commit for a page, its riders and the gutter | read. Every entry returns on a cached bool when the knob is off (`commit_coherence.zig:238-252`, `:254-255`, `:285-286`, `:325-326`); the one caller that does work first is guarded (`Window.zig:21174`) | none with the knob off. `S.v` is read from the window thread and the drag thread with no lock: a benign race on a value written once, not a cost |
| f1ee114f6b, 3dc8441516 | T4300, T4332 | a divider step with a viewer on show holds the hosts' moves and the chrome commit to the end of the pass; the drag thread is locked out for the pass; a page on the dragged gutter waits for the pass | read. `holdDividerFrame` (`Window.zig:10053-10085`) walks the active tab for a visible viewer once per step. `releaseFrameHold` (`:25657-25725`) has no wait on this route (`frame_hold_desk_first` and the grow latch are edge-drag and fold only) | by design: while the pass runs, the drag thread cannot tick, so terminals beside a viewer move at the pass's rate for that span, and a gutter-side page moves at the pass's rate for the whole drag. A redrawing move pays one desk paint per step (`RDW_UPDATENOW or RDW_NOCHILDREN`, `:25707`; the comment there quotes about 0.8 ms left of a measured 2.1). Area W's to judge on film |
| 21c247c00a | T2516 | a held viewer's card region is cut after its move lands | read. `heldMoveRect` is a linear scan of at most `MAX_FRAME_WAITS` moves per region plan; `cutCardRegions` runs once more per held step that owed one | one extra region pass per held step with a viewer; area W |
| a24e05f850 | T4331 | an accent change repaints a layered viewer host | `EnumChildWindows` and one `RedrawWindow` per layered descendant, per colour-setting broadcast | rare; none |
| 342a23a36d | T3222 | a zoom anchors on the pointer's fractional position | read (`image.js:69-70`, `:224-241`). Two passive listeners on the image stage; each pointer move stores one two-field object | negligible; the page is already awake for the move |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V51 | P3 | `VP:8068-8098`, `:8101-8122`; `gdiplus_decode.zig:229-288` | every favicon change on a live page, hidden panes included, is fetched as a PNG and decoded and scaled with GDI+ on the GUI thread, with no in-flight collapse and no rate limit (i) | owe the fetch while hidden and pay it on show; keep at most one `GetFavicon` out and take the newest when it lands |

### PA-V51: every favicon change is fetched and decoded on the GUI thread, hidden or not, one fetch per event (P3)

Introduced by 9250a42d7f (T4275).

**The path.** `subscribeFavicon` registers for every pane (`VP:8046-8066`).
On each `FaviconChanged`, `onFaviconChanged` (`:8068-8098`) reads the URI
and, for a live page with an icon, creates a handler and calls
`GetFavicon(.png, ...)`:

```zig
const handler = GetFaviconCompletedHandler.create(p.alloc, p) catch return com.S_OK;
p.refs += 1;
if (!v15.getFavicon(.png, @ptrCast(handler))) {
```

Nothing looks at `self.visible`, and nothing records that a fetch is already
out. Each completion (`onGetFaviconCompleted`, `:8101-8122`) runs
`gdiplus_decode.decodeIcon` on the GUI thread: `GdipCreateBitmapFromStream`,
a `CreateDIBSection`, a high-quality bicubic draw of the whole source into
14 DIP, and the corner mask (`gdiplus_decode.zig:229-288`). The new DIB
replaces the old one and `notifyHeader` runs.

**What is already bounded.** The header repaint is: a hidden pane and a
background tab return early (`Window.zig:19366`, `:19379`), and a visible
one is repainted at most once per 250 ms beat. The DIB is tiny. A page whose
icon never changes costs one fetch and one decode per navigation.

**What is not.** A page that swaps its icon on a timer (an unread counter, a
progress or "recording" dot, an animated icon: each swap is one
`FaviconChanged`) costs, per swap: one PNG encode in the browser process,
one stream across, one handler allocation, one GDI+ decode of the source at
its own size and one bicubic scale, on the GUI thread; and for a pane on
show, because each DIB is a new handle and the header key includes the
handle (`Window.zig:19341`), a repaint of every pane header in the window on
the next beat (`repaintRearrangeHeaders`, one `GetDC` pass). For a pane in a
background tab the decode still runs and nothing shows it. If a page's
swaps outrun the answers, the fetches stack: each is decoded in turn and
only the last one is kept.

**Cost (inferred, not run).** Per change: the decode of one icon. For the
usual 16 to 64 px icon that is small (tens of microseconds to a fraction of
a millisecond); the source's size is the page's choice, and a 512 px or
larger PNG icon is decoded whole before it is scaled. It lands on the GUI
thread between whatever else the window is doing. The suspended state
(PA-V03's fix) ends it for a hidden page after the suspend delay; before
that, and for any page that stays awake, a hidden pane pays it.

**Trigger:** a website or local HTML page that changes its favicon more
than once, most visibly one that does so on a timer.

**Fix.**

1. In `onFaviconChanged`, when `!self.visible`, set a `favicon_owed` flag
   and return; `setVisible(true)` asks once. A hidden pane's header is not
   painted, so nothing is lost.
2. Keep one fetch out: a `favicon_in_flight` flag set at `getFavicon` and
   cleared in the completion; a change that arrives meanwhile sets
   `favicon_again`, and the completion asks once more instead of each event
   asking.

**Risk:** low. The completion must clear the flag on every path (a failed
`hr`, a template page, a failed decode all return early today).

**Confidence:** high on the code path; the size is inferred and depends on
the page.

**Other seats:** Mac's `refreshPageIdentity` (7c9274449f) was not read.

## Checked and found clean

- **The oracle costs nothing when off.** `commit_coherence.pair`, `forget`,
  `wroteClipped`, `committed` and `landDesk` each return on one cached bool
  before the mutex (`commit_coherence.zig:238-252` and each entry's first
  line). `clipRiders` calls `pair` per rider per placement (`VP:6441`):
  three bool tests a call.
- **The drag fade is asked per motion, not per step**, and is a no-op for a
  pane already faded or already shown (`VP:6737`, `:6746`).
  `dragFadeEnabled()` reads the environment once per motion begin through
  `page_allocator` (`viewer_comp.zig:70-75`); its neighbours in `Window.zig`
  cache theirs, this one does not, and at one read per drag it does not
  matter.
- **`fadeViewerHosts(false)` walks every tab's tree** at each motion end
  (`Window.zig:15297-15307`): pointer chasing only, and each `setDragFade`
  returns on `drag_fade == null`.
- **A header change repaints only when the header would read differently**
  (`Window.zig:19370-19371`), and never for a background tab or a hidden
  pane.
- **An inactive pane tab's viewer sleeps** like any hidden pane:
  `Window.zig:9932` calls `PaneView.setVisible(false)`, which reaches
  `ViewerPane.setVisible` and so `applySleep`, the diff poll stop and the
  owed-reload gates.
- **`readScale` on every `syncBounds`** (`VP:5457`) was there before T3218;
  the added work is one indirect call.
- **`compPoseAt`** is `preplaceCompAt`'s old body moved, not a second
  computation of the pose (`VP:6543-6575`).
- **`image.js`:** the two new listeners are passive and do no layout read;
  `anchorFrom` reads `getBoundingClientRect` once per gesture as before.
- **No new timer, thread or worker** in the area's diff. T4275's handlers
  are released in `releaseWebView` (`VP:1226-1229`), so a rebuilt pane does
  not hold two.

**Not covered:** everything that needs a run. In particular: the real cost
of PA-V39 and PA-V43 now that every viewer pays them (audit-6 asked for a
measurement before the flip; none is recorded in T4081 or T4135); whether
T3219's +5.4 MB is PA-V40's mirror; whether the host's pixels under a
composition page are truly never shown (PA-V38's note is from reading the
tree's order, not from a film); what `GetFavicon` returns for a multi-size
`.ico` and how large; the bodies of the viewer phase in
`scripts/perf-baseline.ps1`; `chrome_comp.zig`'s 86-line diff;
`rearrange_header.zig`'s header text rules (pure functions, read only where
`Window.zig` calls them); the Mac and Linux viewers.

## Other areas

- **Area W:** T4300 and T4332 lock the divider drag's thread out of every
  pass that has a viewer on show and hold the gutter-side page to the pass;
  T2516 adds a region pass per held step. PA-V48 is PA-W33 (T4231),
  unchanged. `repaintRearrangeHeaders` repaints every header for one
  changed.
- **Area M:** PA-V49 is PA-M33 (T4255). PA-V40 and T4337 may be one item.
- **Mac seat:** T4247, T4249, T4206 and T3057 are `todo`. PA-V51's Mac half
  was not read.
- **Linux seat:** T4248 and T4250 are `todo`. Nothing in this range touches
  the GTK viewer.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 28 of 50 | 5 (V12, V15, V18, V21, V24) | 16 | 4 (V39, V40, V41, V43: now default) | 2 (V02, V10) | 1 (V51) |

- **fixed since audit-11:** 0.
- **fixed (all rounds):** 28, of which 23 complete and 5 incomplete (V12
  T3250, V15 T4199, V18 T4217, V21 T4207, V24 T4214).
- **still open:** 16 (V31 to V38, V42, V44 to V50). V38's whole-page fill
  has lost its reader on the default path (inferred).
- **changed:** 4. V39, V40, V41 and V43 left the knob with T4081 and are on
  every viewer's path. V39 loses one of its three writes per divider step
  for a gutter-side page (T4332).
- **wrong:** 2 (V02, V10), as before.
- **new:** 1, P3. V51 (from T4275).

Counts: 23 fixed, 5 fixed (incomplete), 16 still open, 4 changed, 2 wrong,
1 new.

Regressions from a fix commit this round: none, because there was no PA fix.
T4081 moved four open findings onto the default path without the settling
T4135 asked for; T4275 left PA-V51.

**Task actions:**

- **T4135 (PA-V39/V40/V41/V43): re-triage.** Its title and triage reason
  ("must be settled before it becomes the default") are out of date: T4081
  is `done` (94d7e0508e) and T4135 is `todo` at P3 with an empty validation
  list. Retitle it without "before", and consider P2 for the two halves a
  user can feel: V39 (about 60 composition writes per placement, several
  placements per drag step, on every viewer; c) and V43 (the GUI thread
  waits on the compositor under the drag thread's lock for each contents
  slide; i). V40 and V41 can stay P3.
- **T4134 (PA-V38):** add that on a composition-hosted page the whole-page
  fill can be skipped outright, and that a faded host (T4074, T4345) is
  painted for nobody.
- **T4337:** note PA-V40's card mirror as the first candidate for the
  one-time +5.4 MB.
- **T3250 (PA-V12 rest):** its status is `blocked(needs C: free space ...
  T4341)`, a box state and not a dependency of the work; it should go back
  to `todo` once T4341 clears, and nothing tracks that.
- **New task (P3): PA-V51**, "a page's favicon is fetched and decoded on the
  GUI thread for every change, hidden panes included".
- Re-point `ViewerPane.zig` cites by the offset table (+39 to +247) in
  T3310 to T3314, T3874, T4134, T4135, T4199, T4215, T4217, T4255, T4256;
  `Window.zig` cites in T4215, T4231, T4134 and T4135 are given fresh in the
  table above.

**Open P0/P1 in area V:** none. Open work is P2 (T3250, T3310, T3311, T4215,
T4231) and P3 (T3312, T3313, T3314, T3874, T4134, T4135, T4199, T4207, T4214,
T4217, T4255, T4256, PA-V51).

The next free id is PA-V52.
