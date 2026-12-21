# Audit-13, area V: viewer panes (T4356)

- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, favicons, and the viewer workers)
- **Date:** 2026-12-21
- **Audit: audit-13, a re-audit of `../audit-12/V-findings.md`** (PA-V01..PA-V51)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2; 393 commits)
- **Input:** `../audit-12/V-findings.md`, `../README.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured** (one `df` of C: aside, for T3250's block reason).
Every verdict is from reading the code at HEAD and the source diff since
audit-12; every cost is quoted from a commit, task or code comment (q),
computed from the code (c), or inferred (i), and says which.

## Method

1. `git log --oneline b48f1993f2..4f4797eecd` over the area's paths and
   `git diff --stat b48f1993f2 4f4797eecd -- src/viewer src/apprt/win32`.
2. Area files with a diff, each read in full: `ViewerPane.zig` (160 lines),
   `ViewerDocumentRead.zig`, `ViewerImageDecode.zig`,
   `ViewerResourceServe.zig`, `worker_handoff.zig` (new),
   `viewer_toc_comp.zig`, `commit_coherence.zig`, `resize_burst.zig` (the
   constants and `releaseWait`; the tests skimmed).
3. Commits that reach a viewer from outside the area, source diff read:
   28f22f7ed4 (T4295), 8685c96232 (T4419), 2a6024b038 (T4425, the viewer
   half), 1643c2329e (T4419's trace). f1ee114f6b (T4300), 3dc8441516 (T4332)
   and 29d7eab5b1 (T4345) were read by audit-12; this round their code was
   re-read at its new home after the `Window.zig` split.
4. `Window.zig` was split into about 40 files in the range (28977 -> 3487
   lines), so every `Window.zig` cite of audit-12 is dead. Each was found
   again by function name and re-read: `window_layout.zig:69-143`, `:700-724`,
   `:852-890`, `:1075-1096`; `window_gutters_strips.zig:283-300`, `:391-470`;
   `window_divider_drag.zig:645-760`; `window_stack_slide.zig:765-812`,
   `:836-844`; `window_resize.zig:486-515`, `:600-720`;
   `window_pane_handoff.zig:155-169`; `window_titles.zig:326-340`;
   `window_stack_state.zig:160-183`, `:746-754`;
   `window_drop_targets.zig:93-125`.
5. `ViewerPane.zig` at HEAD: `:1295-1331`, `:1552-1660`, `:2190-2205`,
   `:3997-4012`, `:4066-4078`, `:4312-4318`, `:4448-4474`, `:4681-4693`,
   `:4812-4824`, `:5236-5282`, `:5365-5372`, `:6340-6361`, `:6382-6469`,
   `:6664-6719`, `:6949-6970`, `:7648-7662`, `:7776-7797`, `:7830-7842`,
   `:7899-7929`, `:8764-8862`, `:8866-9010`, `:9463-9496`.
6. For each PA id: its task's front matter. Every id that is not closed has at
   least one cited line re-read at HEAD ("re-read"); "by offset" means
   audit-12's line plus the offset below, with every hunk of the file's diff
   read.
7. New findings only from code read in steps 2 to 5.

## What moved since audit-12

**Two PA-V ids closed:** PA-V31 (425e1efb46, T3311) and PA-V32 (9bd82b5dfa,
T3310). Both reviewed below.

**One got dearer:** PA-V48. T4229 narrowed the grow latch's release band from
0.3-5.5 ms to 0.8-4.0 ms (`resize_burst.zig:192-196`), so more held steps
spin. Quoted from T4389: the viewer scene's grow step went from 22.3 ms to
24.4 ms (Debug, `edge-drag-rate.ps1` J), 44 to 40 fps, in exchange for 3 -> 0
bad frames mid-drag.

**T4135 has not moved.** It is still `todo`, P3, `commits: []`, titled
"settle the composition-hosted viewer's costs **before** GHOZTTY_VIEWER_COMP
becomes the default", with the triage reason "must be settled before it
becomes the default", an unwritten validation list, and cites from audit-6
(`ViewerPane.zig:5987-6057`, `:6126-6147`, `:6339-6358`). The page has been
the default since 94d7e0508e (T4081, 2026-12-13). None of audit-12's task
actions was applied: T4135, T4134, T4337 and T3250 do not mention audit-12.
PA-V39, V40, V41 and V43 are therefore on every viewer's path, unsettled, for
a second round.

**Area files with a diff in the range:**

| File | Change | Commit |
|---|---|---|
| `ViewerPane.zig` (15033 -> 15139) | glass buffer shrink and hide-release; close does not join workers; `parkCompPage`/`unparkCompPage`; `Host.epoch` in place of `rebuilds`; `traceViewerComp` | T3310, T3311, T4425, T4368, T4419 |
| `ViewerDocumentRead.zig`, `ViewerImageDecode.zig`, `ViewerResourceServe.zig` | a closing pane hands an in-flight job to its worker | T3311 |
| `worker_handoff.zig` (new) | the atomic hand-off | T3311 |
| `viewer_toc_comp.zig` | commit after the releases; logs the device's leftover count | T3308 |
| `commit_coherence.zig` | `gutterEdgePair` (oracle, off by default) | T4420 |
| `resize_burst.zig` | band 0.8-4.0 ms, first-step span 6 ms, `openingWait` (off by default), high aim (off by default) | T4229, T4389 |

No diff in the range: `src/viewer/`, `ViewerDiffProbe.zig`, `webview2.zig`,
`webview2_iface.zig`, `gdiplus_decode.zig`, `viewer_comp.zig`,
`viewer_process.zig`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`ViewerNavBar.zig`, `viewer_toc_place.zig`, `viewer_glass.zig`,
`whats_new_notes.zig`, `worker_pool.zig`, `hero_snap_schedule.zig`.

**Line offsets in `ViewerPane.zig`, audit-12 line to HEAD line:** +1 to
`:482`; +4 to `:900`; +6 to `:1289`; +15 to `:1541`; +18 to `:6305`; +47 to
`:6402`; +49 from `:6402` to `:8753`; +48 at the glass functions; about +106
in the tests. `Window.zig` cites are given fresh.

**Task status at HEAD.** `done`: T3310, T3311, T3308, T4229, T4295, T4300,
T4332, T4419. `todo` with no commits: T3312, T3313, T3314, T3874, T4134,
T4135, T4199, T4207, T4214, T4215, T4217, T4231, T4255, T4256, T4337, T4352
(PA-V51), T4389, T4228, and the Mac/Linux halves T3057, T4206, T4247 to
T4250. `blocked`: T3250 (C: free space), T4230 and T4345 (night film).

## Verdicts

`VP` is `ViewerPane.zig`. Confidence is high unless a row says otherwise.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | Fixed (809ffdede, T3033) | `scripts/perf-baseline.ps1` | not re-read | none |
| V02 | Wrong, as before (medium) | `webview2.zig` (no diff) | no diff | none; T3034 stays skipped |
| V03 | Fixed (336d1ad41, T3035) | `VP:1630-1652` (re-read) | no hunk | none. The hole is PA-V33 |
| V04 | Fixed (f661522ef, T3036) | `VP:1575`, `:5668`, `:5682` (re-read) | no hunk | none |
| V05 | Fixed (923dbe45d, T3037) | `VP:1590-1597`, `:1611-1623` (re-read) | no hunk | none |
| V06 | Fixed (1d7b2e7ba, T3038) | `ViewerDiffProbe.zig` (no diff) | no diff | none |
| V07 | Fixed (4e50b9d80, T3039) | `VP:2190-2204` (re-read: `defer probe.releasePatchBytes()`) | no hunk | none |
| V08 | Fixed (e15858510, T3040) | `viewer_toc_place.zig` (no diff) | T3308 (52fc543c51) since reordered the card host's teardown to commit after its releases and logs `dcomp_refs_left` (`viewer_toc_comp.zig:183-194`); its commit says the old order was measured not to leak | none |
| V09 | Fixed (663e4a850, T3041) | `VP:8834-8840` (re-read) | rewritten by T3310; the reuse is kept | none |
| V10 | Wrong as a leak, as before (medium) | `ViewerFindBar.zig` (no diff) | no diff | none |
| V11 | Fixed (128e8e861, T3043) | by offset | `ViewerImageDecode.zig`'s diff is T3311's close path only | none |
| V12 | Fixed-incomplete | left on the GUI thread: `VP:4452-4456` (re-read: `openFile`, `stat`, `respondFile`), `:4470` (`readFileAlloc`), `:4005-4006` (`statFile`), `takeIfFile` `:4681-4692` (re-read) | no hunk | T3250 (P2) is `blocked` on "C: is under 2 GB". C: has 99 GB free today (`df`, measured). The block is stale: set it back to `todo` |
| V13 | Fixed (bde0a487f, T3045) | `ViewerDiffProbe.zig:241-254` (re-read: cancel, then join) | no diff | none |
| V14 | Fixed (40297c800 T3001, 08a996b4ac T3145) | `VP:5365-5372` (re-read) | no hunk | none |
| V15 | Fixed-incomplete | left: `VP:4312-4318` (re-read), `:4814-4822` (re-read); `viewer.html` (no diff) | by offset | T4199 (todo, P3) |
| V16 | Fixed (f430c25f6c, T3048) | `ViewerDiffProbe.zig` (no diff) | no diff | none |
| V17 | Fixed (1df5854c1e, T3049) | `VP:1586` (re-read) | no hunk | none |
| V18 | Fixed-incomplete (beccd4da37, T3050) | done: `VP:5237-5244` (re-read). Left: `hero_snap_schedule.zig:157-161` (re-read), the decode at `VP:5251`; `window_hero.zig:593` (`heroSnapTick`) | no hunk | T4217 (todo, P3); T4206 is the Mac half |
| V19 | Fixed by removal (acc2e9bdfa, T3962) | no `feedback` field | as audit-9 | none |
| V20 | Fixed by removal (acc2e9bdfa, T3962) | no `feedback_images` field | as audit-9 | none |
| V21 | Fixed-incomplete (4c62a0cea3, T3053) | `viewer_toc_place.zig:142-152` (re-read) | no diff | T4207 (todo, P3) |
| V22 | Fixed (c2beef6fe8, T3054) | by offset | no hunk | none |
| V23 | Fixed (24a791aeae, T3055) | by offset | no hunk | none |
| V24 | Fixed-incomplete (81aaf7dddc, T3056) | `whats_new_notes.zig:169-170` (re-read) | no diff | T4214 (todo, P3) |
| V25 | Fixed by removal (acc2e9bdfa, T3962) | the range adds no production `std.Thread.spawn` to the area (diffs read in full); T3311's workers are the same pooled ones | | none |
| V26 | Fixed (128e8e861, T3043) | by offset | no hunk | none |
| V27 | Fixed (08a996b4ac, T3145) | `VP:5373` on, by offset | no hunk | none |
| V28 | Fixed (7a3f460c4f, T3146) | `VP:7652-7661` (re-read), `:1579` (re-read) | no hunk | T4247 (mac), T4248 (linux) todo |
| V29 | Fixed (a7226b4433, T3147) | `VP:7651` (re-read), `:7680` | no hunk | T4249 (mac), T4250 (linux) todo |
| V30 | Fixed (1df5854c1e, T3049) | by offset | no hunk | none |
| V31 | **Fixed (425e1efb46, T3311)** | `VP:1298-1326`; `worker_handoff.zig:32-51`; `ViewerDocumentRead.zig` `deinit`; `ViewerImageDecode.zig` `deinit`, `discard`; `ViewerResourceServe.zig` `Core`, `deinit` (all re-read) | see "Fix-commit review" | none. The diff probe still joins at `VP:1295`, after cancelling its git (`ViewerDiffProbe.zig:241-254`): bounded by the kill, as PA-V13 left it |
| V32 | **Fixed (9bd82b5dfa, T3310)** | `VP:1561` (hide releases), `:8834-8858` (`glassPixels`, `glassBufLen`), `:8860` (re-read) | see "Fix-commit review". Residue is PA-V52 | none |
| V33 | Still open (cost i) | `VP:1631` (re-read: `const c = self.controller orelse return;`), `:6949-6966` (re-read: `adoptController` sets `c.setVisible(self.visible)`, never `applySleep`) | no hunk | T3312 (todo, P3) |
| V34 | Still open (cost i) | `VP:1603-1606` (re-read: `statFile`), `:1614` | no hunk | T3250 names it |
| V35 | Still open (cost c) | `VP:4069-4074` (re-read: `claim`, `sweep`), called at `:6987` | no hunk | T3313 (todo, P3) |
| V36 | Still open (cost c) | `VP:3997-4012` (re-read) | no hunk. T3311 adds: a stage copy abandoned by a close still runs to the end on its worker and then deletes its own file (`ViewerImageDecode.zig` `discard`) | T3314 (todo, P3) |
| V37 | Still open (cost i) | `VP:5251` (re-read: `decodeScaled`) before `:5256` (`exactFits`) | no hunk | T3874 (todo, P3) |
| V38 | Still open (cost c); the fill has no reader on the default path (i, medium), as audit-12 | `VP:5520` (the call), `:8968-9010` (re-read: the whole-page `FillRect` at `:9005-9008`) | no hunk | T4134 (todo, P3): audit-12's note ("skip the fill when `comp_visual != null`") was not added |
| V39 | Still open, default path (cost c) | `VP:6382-6469` (re-read: still no "nothing changed" test; band, cards, riders, page visual, backdrop and `panePlace` on every call) | no hunk in the body beyond `epoch` and the trace call. New callers: `resyncPaneTree` (`window_layout.zig:1089-1092`, once per viewer per host rebuild) and `setVisible(false)` on a park, which places in full and is followed at once by `parkCompPage` dropping everything (`window_pane_handoff.zig:157`, `:168`): one wasted placement per viewer per workspace park | T4135 (todo, P3): see "Task actions" |
| V40 | Still open, default path (cost i) | `VP:6434` (re-read), `:6669-6674` (re-read) | the mirror now also drops at a park (`VP:6349`, T4425). Not attributed against T3219's +5.4 MB | T4135; T4337 was not told |
| V41 | Still open, default path (cost i) | `VP:7830-7842`, `:7899-7929` (re-read: `releaseWebView`, `start`, no look at `self.visible`); `window_titles.zig:326-340` (re-read: every tab's viewers) | no hunk | T4135 |
| V42 | Still open (cost i) | `window_resize.zig:494-509` (re-read: `predictViewerPages`); `VP:5502`, `:5561` (the `setBounds`) | no hunk in the function. T4419 (8685c96232) now holds a page's card shape to its held move when the shape cuts an edge in (`window_card_regions.zig`, `compShapeWaits`): one `std.meta.eql` and a scan of the held moves per viewer per region plan | T4134 |
| V43 | Still open, default path (cost i) | `VP:6700-6718` (re-read: `self.placeCompPage(); h.waitCommit();` at `:6716-6717`, inside the drag thread's lock) | no hunk | T4135 |
| V44 | Still open (cost i) | `src/viewer/assets.js:61` (re-read: `xhr.open("GET", files[i], false);`) | no diff | T4199 (todo, P3) |
| V45 | Still open, failure path (cost c) | `src/viewer/assets.js:55-66` | no diff | T4199 |
| V46 | Still open (medium) | `VP:5237-5244` (re-read: returns before `snap_dirty = true` at `:5278`); `window_stack_slide.zig:770-771` (re-read: `releaseIdleSnapshots` returns for a hero tab) | no hunk | T4215 (todo, P2) |
| V47 | Still open | `whats_new_notes.zig:169-170`, `:183-184` (re-read) | no diff | T4214 (todo, P3) |
| V48 | **Changed (larger)** (cost q) | `window_resize.zig:632-685` (re-read: the spin at `:671-679`); `resize_burst.zig:192-196` (re-read: band 800-4000 us, aim 2400 us; was 300-5500, aim 3500); `:134` (first-step span 6000 us, was 4500) | T4229 (bec0f1ed30, e8592e67d9). The narrower band waits on the releases that used to land 4-5.5 ms ahead. Quoted: 26 of 41 viewer grow steps wait, 5.4 ms on average (`resize_burst.zig:200-203`); the step costs 24.4 ms against 22.3 ms before and J's 23.4 ms budget (T4389). Still a busy spin on the window thread. T4300's divider hold still releases without it (`window_layout.zig:89-91`) | T4231 (todo, P2) and T4389 (todo): both are the same spin; T4389's high aim (`GHOZTTY_RESIZE_HIGH_AIM=1`, off) shortens it by 0.7 ms a waited step (c) and waits on a night film |
| V49 | Still open (cost i) | `VP:7776-7796` (re-read: `restartBrowser` has no look at `self.visible`) | no hunk | T4255 (todo, P3; = PA-M33) |
| V50 | Still open (cost c) | `ViewerDiffProbe.zig:515-518` (re-read: a busy slot parks the wanted path), `:693`; `VP:2190-2204` (re-read: no check against `self.diff_file`) | no diff | T4256 (todo, P3) |
| V51 | Still open (cost i) | `VP:8117-8148` (`onFaviconChanged`), `:8150-8171` (`onGetFaviconCompleted`), by offset; `gdiplus_decode.zig` (no diff) | no hunk | T4352 (todo, P3) |

**Totals for V01 to V51:** 25 fixed complete (audit-12's 23 plus V31 and
V32), 5 fixed-incomplete (V12, V15, V18, V21, V24), 18 still open (V33 to
V47, V49, V50, V51; V39, V40, V41 and V43 were "changed" in
audit-12 and did not move this round), 1 changed (V48, larger), 2 wrong
(V02, V10).

## Fix-commit review

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 425e1efb46 | T3311 (PA-V31) | closing a viewer does not wait for a slow read; exactly one side frees each job; WebView2 objects are answered on the GUI thread first | does what it says. `Handoff` is one atomic swap each side (`worker_handoff.zig:41-50`); the pane completes the deferral and releases the args before it abandons, on fields no worker reads (`run`, `copy` and `read` touch neither; checked). `ViewerResourceServe`'s queue is a heap `Core` the worker can outlive; every interleaving of `deinit` against the worker's last lock was walked and frees each job once | an abandoned read is not cancelled: it runs to the end on its pooled thread, which is busy until the disk answers, so the pool grows by one thread per close-during-a-stuck-read (i; about 64 KB each on the NVIDIA driver, q from `worker_pool.zig:3-5`). A staged picture copy of up to 512 MB is finished and then deleted. Both are the price of not blocking and neither is a finding |
| 9bd82b5dfa | T3310 (PA-V32) | the glass buffer goes when the pane is hidden and shrinks once it is more than 1.5x the client | does what it says (`VP:1561`, `:8853-8858`); the 1.25x grow and 1.5x shrink leave a band, so a drag around one size does not reallocate | the buffer is now sized to the whole client on any paint, however small: **PA-V52**. A hidden pane painted through `WM_PRINTCLIENT` (`VP:9489-9493`) grows it back and nothing but `releaseSnapshot` frees it again (i; the callers that print a hidden pane were not traced) |
| 52fc543c51 | T3308 (PA-M18) | the contents card's host commits after its releases | read (`viewer_toc_comp.zig:183-194`). One `log.info` per slide | none |
| bec0f1ed30, e8592e67d9, a1c8d94ef0 | T4229 | a grow's first steps line up with the frame | the band and first-step span changed; the opening hold is off by default (`window_resize.zig:711-719`) | PA-V48 is larger (above) |
| 2a6024b038 | T4425 | a parked workspace's viewer gives its visuals back before the host is torn down (about 12 MB a switch, q) | read (`VP:6340-6361`). Once per viewer per park and per adopt | one full `placeCompPage` just before the park drops it (noted at PA-V39) |
| ac597a0ad9 | T4368 | visuals are keyed on a process-wide `Host.epoch`, not the per-window rebuild count | read (`chrome_comp.zig:3706-3722`; eight compares in `VP`) | none |
| 8685c96232 | T4419 | a shrink no longer clips the page a step ahead of its host | read (`compShapeWaits`) | noted at PA-V42; none |
| 1643c2329e | T4419 | a trace line per placement | `traceViewerComp` returns on one cached bool when `GHOZTTY_RESIZE_TRACE` is off (`window_stack_state.zig:746-747`) | none |

### The vacated-header and divider-drag work (T4295, T4300, T4332, T4345)

- **T4295 (28f22f7ed4), `done`.** In the flat pane style the window records
  each header band it paints and, on the next layout, fills the ones that are
  no longer bands with the background, keeping off shown headers and visible
  viewer hosts (`window_gutters_strips.zig:391-424`). The fill itself is a few
  `FillRect`s and only runs when a band moved. What it adds to every layout
  pass is **PA-V53**.
- **T4300 (f1ee114f6b), `done`.** `holdDividerFrame`
  (`window_layout.zig:117-143`) walks the active tab for a visible viewer once
  per step, holds the host's commits and takes the drag thread's lock for the
  pass. Unchanged since audit-12 except that a grip drag now goes to
  `holdGripFrame` first (T3973, area W). The release is not aimed
  (`window_layout.zig:89-91`), so PA-V48's spin does not reach divider drags.
- **T4332 (3dc8441516), `done`.** A page whose edge the dragged gutter drives
  is left to the window pass (`window_divider_drag.zig:743-749`). T4294
  (c76c1787bb) since made the gutter a visual of its own by default; with a
  viewer on show the desk still draws it (the comment at `:737-738`), so the
  rule stands. `pairGutterOracle` is behind `commit_coherence.enabled()`
  (`:735`).
- **T4345 (29d7eab5b1), `blocked` on the night film, `commits: []`.** The
  fade is asked per motion begin and end through `syncViewerDragFade`
  (`window_stack_slide.zig:806-812`); `fadeViewerHosts` walks every tab and
  each `setDragFade` returns early on a repeat. No per-step cost. The task's
  front matter does not list its commit (see "Task hygiene").

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V52 | P3 | `VP:8853-8858`, `:8805`, `:8934-8953` | a glass viewer commits a whole-pane buffer (x1.25) to lay a sheet that, under an opaque page, is only the address band: 6.3 MB of commit at 1400x900 against about 0.3 MB (c) | size the buffer on the largest sheet the pane can be asked for (the client less the opaque page), not on the client |
| V53 | P3 | `window_gutters_strips.zig:392`, `:437-459`, `:427-431`; `window_layout.zig:720`, `:886` | with pane headers on, every layout pass that reaches the band paint builds the pane grid once more (twice in the flat style) to re-seed a record the elevated style never reads (i) | re-seed only in the flat style, and from the grid the pass already has |

### PA-V52: a glass viewer sizes its sheet buffer to the whole pane even when it only ever lays the band (P3)

Introduced by 9bd82b5dfa (T3310), as a residue of the fix to PA-V32.

**The path.** `paintGlass` asks `glassPixels(n, client)` for the `n` pixels of
the rect it is about to lay (`VP:8803-8805`). `glassBufLen` answers
(`VP:8853-8858`):

```zig
const whole = @max(n, client);
if (have < n) return whole + whole / 4;
```

So an empty buffer grows to the whole client plus a quarter for any paint,
however small; the unit test says so ("grows to the whole client plus a
quarter, even for a partial paint"). Before T3310 it grew to `n + n / 4`.

For a ready page that does not draw on glass, `paintUnderPage` and
`paintGrownStrips` lay the sheet only outside the page
(`glassSheetRect(area, opaque_page)`, `VP:8934`, `:8953`, `:8985`, `:8997`):
the address band and a grown strip. That pane never needs more than a
band-sized buffer once its page is ready, and T3310 now empties the buffer on
every hide (`VP:1561`) and every `releaseSnapshot` (`VP:5369`). The first
paint after each show grows it straight back to pane size.

**Cost (computed).** 1400x900: 1,260,000 px x 1.25 x 4 bytes = 6.3 MB
allocated from `page_allocator`, where a 1400x40 band needs 0.28 MB. 4K: 41 MB
against about 0.8 MB. It is commit charge more than working set: only the
`n` pixels a paint writes are touched (inferred from `page_allocator` being
`VirtualAlloc`). One allocation and free per hide/show cycle.

**Trigger:** a window on glass with a website or HTML viewer (an opaque
page), shown, hidden and shown again; or any such pane after its tab's
snapshots are released.

**Fix.** Pass the largest sheet the pane can be asked to lay as `client`:
the client area less `opaque_page` when there is one, the whole client
otherwise (before the page is ready, or a page that draws on glass). The
shrink rule then also returns the pane-sized buffer once the page turns
opaque.

**Risk:** low; the page turning ready or transparent already forces a whole
paint (`glass_full_due`, `VP:8935`), which regrows the buffer through the
same function.

**Confidence:** high on the sizing; medium on how often the opaque case
arises (whether the window is on glass by default was not checked).

### PA-V53: every layout pass with pane headers on rebuilds the pane grid to re-seed the vacated-header record, which the elevated style never reads (P3)

Introduced by 28f22f7ed4 (T4295). The code is area W's; found while reading
the viewer brief.

**The path.** `clearVacatedGutters` calls `clearVacatedHeaders` first
(`window_gutters_strips.zig:285`), from `layoutSplits` on the zoom path
(`window_layout.zig:720`) and before the band paint (`:886`).
`clearVacatedHeaders` opens with

```zig
defer self.reseedPaintedHeaders();
if (self.keep_vacated_gutters) return;
if (self.paneStyle() == .elevated) return;
```

(`:392-394`), so the re-seed runs on every call, in either style.
`reseedPaintedHeaders` calls `shownHeaderFootprints` (`:437-459`), which,
when a header style is on, calls `collectPaneSlots` and so `stackGrid()`
(`window_drop_targets.zig:122`). `layoutSplits` is not inside a
`beginPaintGrid` scope (the only two are in `window_caption.zig:940` and
`window_gutters_strips.zig:95`), so `stackGrid` builds a fresh grid and frees
it (`window_stack_state.zig:160-169`), then lays out one header per slot.

In the flat style with a recorded band, `excludeShownHeaders` (`:427-431`)
does the same walk again before the re-seed: two grid builds a pass.

In the elevated style nothing ever reads the record: the only reader is the
clear, which returns at `:394`.

**Cost (inferred, not run).** One extra `stackGridOf(.visible)` build, its
allocation and free, and one header layout per pane, on each layout pass
that reaches the band paint: every divider-drag step and every window resize
step. Two in the flat style. A pass that takes the early return at
`window_layout.zig:870-881` (no redirection surface, the vacated paint was
final) skips it. Small beside a step's 15 ms or so, but it is on the path
T2994 built the grid memo to thin.

**Trigger:** pane headers on (`headerStyle() != null`); any live relayout.

**Fix.** Return before the `defer` when the style is elevated or
`keep_vacated_gutters` is set (clear the record instead); in the flat style
compute the footprints once and use them for both the exclusion and the
re-seed, inside the pass's grid scope.

**Risk:** low. A switch from elevated to flat must start from an empty
record, which the elevated return can guarantee by clearing it.

**Confidence:** high on the path; the size is inferred.

## Checked and found clean

- **T3311's hand-off frees each job exactly once** in every order of `abandon`
  against `workerDone`, and `ViewerResourceServe.deinit` against the worker's
  last lock (walked by hand). The worker posts nothing after the pane let go.
- **`Decode.init` and `Serve.init` read the slow-path environment only in
  Debug** (`viewer_slow_path.zig:37`); release builds pay one small heap
  `Core` per viewer.
- **`waitIdle` in `deinitRest` is test-only** (`VP:1322`, `comptime
  builtin.is_test`).
- **`traceViewerComp` and the T4420 oracle helper cost one cached bool** when
  their knobs are off.
- **`parkCompPage` / `unparkCompPage`** run once per viewer per workspace
  switch and return at once for a pane that never parked.
- **The glass shrink does not thrash:** grow at 1.25x, shrink past 1.5x, and
  the shrink is keyed on the client, so a partial repaint never reallocates.
- **The drag fade and the divider frame hold** are per motion and per step
  walks of one tab's panes with no allocation, as audit-12 found.
- **`dragFadeEnabled()` and `viewer_comp.enabled()` still read the
  environment through `page_allocator` uncached** (`viewer_comp.zig:45-49`,
  `:70-74`): once per motion and once per pane start or hosting recheck. Not
  on a per-step path.
- **No new timer or OS thread** in the area's diff.

**Not covered:** anything that needs a run. The real cost of PA-V39 and
PA-V43 on the default path (still unmeasured); whether T3219's +5.4 MB is
PA-V40's mirror; whether a hidden pane is ever printed after T3310 released
its buffer; the viewer phase of `scripts/perf-baseline.ps1`; `chrome_comp.zig`
(295 lines of diff, area W) beyond `epoch`; `holdGripFrame` and the blade
fold commits (T3973, T4383, T4442, T4510, T4520), which carry viewer cards
through a glide; T4294's dragged-gutter visual; the Mac and Linux viewers.

## Other areas

- **Area W:** PA-V53 is in its code. PA-V48 is PA-W33 (T4231) and now also
  T4389; one task should own the spin. T4300 and T4332 hold the drag thread
  out of every divider pass that has a viewer on show, as before.
- **Area M:** PA-V49 is PA-M33 (T4255). PA-V40 and T4337 may be one item.
  PA-V52 is a memory finding.
- **Mac seat:** T3057, T4206, T4247, T4249 are `todo`.
- **Linux seat:** T4248, T4250 are `todo`.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 30 of 51 | 5 (V12, V15, V18, V21, V24) | 18 | 1 (V48, larger) | 2 (V02, V10) | 2 (V52, V53) |

- **fixed since audit-12:** 2 (V31 by T3311, V32 by T3310).
- **still open:** 18 (V33 to V47, V49, V50, V51). V39, V40, V41 and V43 are on
  the default path with T4135 untouched.
- **changed:** V48, larger: T4229's narrower release band makes more held
  grow steps spin (22.3 -> 24.4 ms a step, q).
- **new:** V52 (P3, from T3310), V53 (P3, from T4295).

**Regressions from a fix commit this round:** T4229 raised PA-V48's cost on
purpose (0 bad frames mid-drag for about 2 ms a grow step); T4389 is filed to
win it back. T3310 left PA-V52. Neither is a freeze.

**Task actions:**

- **T4135 (PA-V39/V40/V41/V43): retitle and re-triage,** as audit-12 asked.
  Drop "before ... becomes the default" from the title and the triage reason,
  write its validation list, add PA-V43 to the title, and re-point its cites
  (`VP:6382-6469`, `:6434`, `:6669-6674`, `:6700-6718`, `:7830-7842`,
  `:7899-7929`; `window_titles.zig:326-340`). Consider P2 for V39 and V43.
- **T4134 (PA-V38):** add "skip the whole-page fill when `comp_visual !=
  null`"; cites are now `VP:5520`, `:8968-9010`.
- **T4337:** note PA-V40's card mirror as the first candidate.
- **T3250 (PA-V12 rest):** blocked on a C: that now has 99 GB free; back to
  `todo`.
- **T4231 and T4389:** both are `growLatchGuard`'s spin; link them or merge.
- **New tasks (P3):** PA-V52 and PA-V53.

**Task hygiene:**

- T4345 is `blocked` with `commits: []`, but its fix 29d7eab5b1 is pushed and
  its own progress log says so (line 46).
- T4135, T4134, T4337, T3250: audit-12's actions were never applied.
- Every task that cites `Window.zig:NNNN` for viewer work is stale after the
  split (T4215, T4231, T4134, T4135 among them); the fresh cites are in the
  table above. `ViewerPane.zig` cites in T3312, T3313, T3314, T3874, T4199,
  T4255, T4256 and T4352 move by the offsets above (+15 to +49).
- T3310 and T3311 are `done` with titles that still cite their audit-4 lines;
  harmless.

**Open P0/P1 in area V:** no P0; one P1, T4389 (the grow latch spin, PA-V48). Open work is P2 (T3250, T4215, T4231) and P3
(T3312, T3313, T3314, T3874, T4134, T4135, T4199, T4207, T4214, T4217, T4255,
T4256, T4352, PA-V52, PA-V53).

The next free id is PA-V54.
