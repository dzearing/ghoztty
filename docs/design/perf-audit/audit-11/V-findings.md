# Audit-11, area V: viewer panes (T4238)

- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, and the viewer workers)
- **Date:** 2026-12-10
- **Audit: audit-11, a re-audit of `../audit-10/V-findings.md`** (PA-V01..PA-V48)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107; `src/` at HEAD
  d7f785e597 is identical)
- **Input:** `../audit-10/V-findings.md`, `../audit-10.md`, the task files under
  `docs/design/windows-parity-tasks/`, `../audit-3/V-findings.md` and
  `../audit-9/V-findings.md` for the original text of PA-V27 to V29 and PA-V46

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is quoted from a commit or task (q),
computed from the code (c), or inferred (i), and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 files).
2. Five commits change area files. Each diff was read in full:
   - 9fde6978c3 (T3114): `ViewerDiffProbe.zig` (two worker slots), one log
     format in `ViewerPane.zig`;
   - 803b9d058e (T3115): `ViewerPane.zig`, `viewer_process.zig`,
     `webview2.zig`, `webview2_iface.zig` (a dead browser process is rebuilt);
   - 08a996b4ac (T3145): `ViewerPane.zig` (a disowned capture is dropped);
   - 7a3f460c4f (T3146): `ViewerPane.zig`, `viewer_process.zig` (`ReloadGate`);
   - a7226b4433 (T3147): `ViewerPane.zig`, `viewer_process.zig` (`HangWatch`).
3. Three more commits reach a viewer from outside the area and were read in
   full: c079004423 (T4229, `Window.zig` and `resize_burst.zig`, the guard
   PA-V48 is about), 3f7c806510 (T4240, `App.zig` and `Window.zig`, a display
   asleep hides every window), a32359b6ee (T3144, `Surface.zig` and
   `hero_snap_schedule.zig`, the terminal's snapshot buffer).
4. Around the fixes the code was read at HEAD, not only the hunks:
   `ViewerPane.zig:1498-1595` (`setVisible`, `fileStamp`, `fileSaved`,
   `applySleep`), `:1965-2212` (the diff poll, listing, patch and completion
   path), `:4958-5309` (every snapshot request, `startSnapCapture`,
   `onCapturePreviewCompleted`, `releaseSnapshot`), `:5576-5709` (deferred
   start, `start`, `onEnvironmentReady`), `:7455-7783` (`onProcessFailed` to
   `currentSource`), `:9002-9022`; `ViewerDiffProbe.zig:455-760`;
   `webview2.zig:560-709`; `Window.zig:5340-5415`, `:7080-7090`,
   `:9192-9240`, `:22910-22980`, `:23222-23272`, `:26161-26172`;
   `resize_burst.zig:100-200`.
5. For each PA id: its task file's front matter (status, commits). For every
   id that is not closed, at least one cited line was re-read at HEAD; the
   table marks which ("re-read").
6. New findings only from code read in steps 2 to 4.

## What moved since audit-10

**Three ids closed, one completed.** T3145, T3146 and T3147 are `done` with
their commits in the front matter: PA-V27 (08a996b4ac), PA-V28 (7a3f460c4f),
PA-V29 (a7226b4433). PA-V14's only remainder was PA-V27, so it is complete.

Area files with a diff in the range:

| File | Change | Commit |
|---|---|---|
| `ViewerPane.zig` (14102 -> 14708 lines) | snapshot disowning; the owed reload; the hang check; the browser rebuild; about 400 lines are three live tests | T3115, T3145, T3146, T3147 (T3114: one log format) |
| `ViewerDiffProbe.zig` | `Slot`, `listing_slot` and `patch_slot`, `want_patch` by path, `Job.done` | T3114 |
| `viewer_process.zig` | `.restart_browser`, `.wait`, `ReloadGate`, `HangWatch`, `hang_reload_ms` | T3115, T3146, T3147 |
| `webview2.zig` | `Host.generation`, `forgetDead`, the earlier runtime probe freed on a second `begin` | T3115 |
| `webview2_iface.zig` | slot 37 typed as `get_BrowserProcessId` | T3115 |

No diff in the range: `src/viewer/`, `ViewerFindBar.zig`, `ViewerTOCPanel.zig`,
`ViewerNavBar.zig`, `viewer_toc_place.zig`, `viewer_glass.zig`,
`viewer_content.zig`, `viewer_cards_comp.zig`, `whats_new_notes.zig`,
`WhatsNew*.zig`, `comp_drag.zig`, `worker_pool.zig`, `ViewerImageDecode.zig`,
`ViewerResourceServe.zig`, `git_run.zig` (checked with `git diff --stat` over
those paths). `chrome_comp.zig` has a diff (108c4a51cc, T3124, the desk
surface; area W) and was not read. `hero_snap_schedule.zig` gained 16 lines at
`:83-98` (T3144, a terminal-only rule).

**Line offsets, audit-10 line to HEAD line.**

- `ViewerPane.zig`: 0 below `:269`; +3 to `:615`; +31 to `:712`; +39 to
  `:1476`; +44 to `:3576`; +49 to `:4920`; +53 to `:4947`; +56 to `:4984`;
  +57 to `:5091`; +63 to `:5211`; +73 to `:5234`; +118 to `:5574`; +119 to
  `:7342`; +131 to `:7354`; `:7355-7378` (the old `handleProcessFailed`) is
  now `:7486-7513`; +259 from `:7379` to `:8830`; +264 from `:8831` on, up to
  the tests.
- `Window.zig`: 0 below `:268`; +1 to `:718`; +6 to `:953`; +9 to `:20874`;
  +10 to `:21047`; +19 to `:21071`; +24 to `:22170`; +42 to `:23184`; +45 to
  `:23235`; +50 to `:26052`; +51 to `:26126`; +52 after.
- `resize_burst.zig`: +27 from `:116` on. `hero_snap_schedule.zig`: +16 from
  `:83` on. `webview2.zig`: +4 from `:483` to `:599`, more after (T3115).
  `ViewerDiffProbe.zig`: rewritten around the slots; cites are given fresh
  below.

Task status at HEAD: T3250, T3310 to T3314, T3874, T4134, T4135, T4199,
T4206, T4207, T4214, T4215, T4217, T3057, T4228 are `todo` with no commits.
T4231 (PA-W33 = PA-V48, P2) is `todo`. T4229 and T4230 are blocked on the
night film. New from this range: T4247 and T4248 (the Mac and Linux halves of
T3146), T4249 and T4250 (of T3147), all `todo`.

## Verdicts

`VP` is `ViewerPane.zig`. Confidence is high unless a row says otherwise.
"By offset" means the lines are audit-10's plus the offset above and every
hunk of the file's diff was read. "Re-read" marks lines read at HEAD this
round.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | fixed (809ffdede, T3033), unchanged | `scripts/perf-baseline.ps1` | the range adds 313 lines to the script (T3116, T3120, T3123: display state, object counts, an animation phase); not read line by line, so "the viewer phases are untouched" is not re-verified. Medium for that clause | none |
| V02 | wrong, as before (medium) | `webview2.zig:527-536` | by offset. T3115 adds a second way an environment is dropped (`forgetDead`, `:695-702`), on a dead browser only | none; T3034 stays skipped |
| V03 | fixed (336d1ad41, T3035), unchanged | `VP:1573-1595` (re-read) | `applySleep` unchanged | none. The hole is still PA-V33 |
| V04 | fixed (f661522ef, T3036), unchanged | `VP:5587-5616` (re-read), `Window.zig:4604` | `startWhenShown` and `payDeferredStart` unchanged. PA-V49 is a new path that goes around it | none |
| V05 | fixed (923dbe45d, T3037), unchanged | `VP:1533-1540`, `:1554-1566` (re-read) | T3146 adds `or reloaded` at `:1534`, so a pane reloaded on show does not render twice | none; the stat is PA-V34 |
| V06 | fixed (1d7b2e7ba, T3038), unchanged | `ViewerDiffProbe.zig:798-801` (re-read); `VP:2203-2209` | the fingerprint skip is intact; a poll is dropped only while the listing slot is busy (`:500-505`) | none |
| V07 | fixed (4e50b9d80, T3039), unchanged | `VP:2133-2148`, `:2166-2184` (re-read) | no hunk | none. See PA-V50 for a push that should not happen at all |
| V08 | fixed (e15858510, T3040), unchanged | `viewer_toc_place.zig` (no diff) | no diff | none |
| V09 | fixed (663e4a850, T3041), unchanged | `VP:8496-8551` | by offset; `:8539-8551` re-read | none. What it keeps is PA-V32 |
| V10 | wrong as a leak, as before (medium) | `ViewerFindBar.zig` (no diff) | no diff | none |
| V11 | fixed (128e8e861, T3043), unchanged | by offset | no hunk | none |
| V12 | fixed (incomplete), unchanged | left on the GUI thread: `VP:4392-4401` (re-read: `openFile`, `stat`, `respondFile`), `:4413` (re-read: `readFileAlloc`), `:3948-3949` (re-read), `takeIfFile` `:4624-4636` (re-read) | by offset | T3250 (todo, P2) unchanged |
| V13 | fixed (bde0a487f, T3045), unchanged in effect | `ViewerDiffProbe.zig:344-355` (`deinit`), `:241-254` (`Slot.shutdown`) (re-read) | T3114 moved the cancel into the slots; `deinit` asks both workers to stop before joining either | none |
| V14 | **fixed, complete** (40297c800 T3001, then 08a996b4ac T3145) | `VP:5292-5309` (re-read); `Window.zig:14498`, `:7087-7088` (re-read) | its remainder was PA-V27 | none |
| V15 | fixed (incomplete), unchanged | left: `VP:4255-4260` (re-read), `:4319`, `:4757-4764` (re-read); `ViewerResourceServe.zig:137-147`; `viewer.html:8-19` | by offset | T4199 (todo, P3) |
| V16 | fixed (f430c25f6c, T3048), unchanged | `ViewerDiffProbe.zig:645` (`listing_changed`, re-read), `:728-734` (`sameListing`, re-read); `VP:2197-2200` | the compare moved with `complete` and is the same code | none |
| V17 | fixed (1df5854c1e, T3049), unchanged | `VP:1965-1975`, `:1992-2007` (re-read) | by offset | none |
| V18 | fixed (incomplete) (beccd4da37, T3050), unchanged | done: `VP:5159-5171` (re-read). Left: `hero_snap_schedule.zig:157-161` (re-read), `:165-168`; `Window.zig:9158-9162` (re-read), `:9169-9186`; the decode at `VP:5178` (re-read) | by offset | T4217 (todo, P3); T4206 (todo) is the Mac half |
| V19 | fixed by removal (acc2e9bdfa, T3962) | no `feedback` field | as audit-9 | none |
| V20 | fixed by removal (acc2e9bdfa, T3962) | no `feedback_images` field | as audit-9 | none |
| V21 | fixed (incomplete) (4c62a0cea3, T3053), unchanged | `viewer_toc_place.zig:142-151` (re-read) | no diff | T4207 (todo, P3) |
| V22 | fixed (c2beef6fe8, T3054), unchanged | by offset (+39, +119) | no hunk | none |
| V23 | fixed (24a791aeae, T3055), unchanged | `VP:5647-5655` (re-read); `webview2.zig:547-560` | by offset. A rebuilt pane keeps its `resources_dir`, so `restartBrowser` does not walk again | none |
| V24 | fixed (incomplete) (81aaf7dddc, T3056), unchanged | `whats_new_notes.zig:722-724` (re-read), `:683-685`, `:693-695`, `:314-338` | no diff | T4214 (todo, P3) |
| V25 | fixed by removal (acc2e9bdfa, T3962) | the only `std.Thread.spawn` in `VP` are the three test fixtures, now `:12566`, `:12676`, `:13429` (grep, re-read); none in `ViewerDiffProbe.zig`, `viewer_process.zig`, `webview2.zig` | T3114's second worker goes through `worker_pool.spawn` (`ViewerDiffProbe.zig:610`) | none |
| V26 | fixed (128e8e861, T3043), unchanged | by offset | no hunk | none |
| V27 | **fixed (08a996b4ac, T3145)** | `VP:5300` (re-read: `if (self.snap_in_flight_since_ms != null) self.snap_release_pending = true;`, no early return), `:5154-5157` (the drop, before the hash and the decode), `:4976`, `:5006`, `:5044` (the three re-owning asks) | see "Fixed this round" | T3145 done |
| V28 | **fixed (7a3f460c4f, T3146)** | `VP:7490-7500` (re-read), `:1522-1523`, `:3626`; `viewer_process.zig:152-175` | see "Fixed this round". The browser-death path beside it is not gated: PA-V49 | T3146 done; T4247 (mac), T4248 (linux) todo |
| V29 | **fixed (a7226b4433, T3147)** | `viewer_process.zig:92` (re-read: `.render_process_unresponsive => return .wait,`), `:122-143`; `VP:7470-7475`, `:7518-7575` | see "Fixed this round" | T3147 done; T4249 (mac), T4250 (linux) todo |
| V30 | fixed (1df5854c1e, T3049), unchanged | `VP:1982-1986` (re-read) | by offset | none |
| V31 | still open (cost i) | `VP:1250-1271` (re-read: `probe.deinit()`, `decoder.deinit()`, `reader.deinit()`, `serve.deinit()` in a row) | the three worker files and `worker_pool.zig` have no diff | T3311 (todo, P2) |
| V32 | still open (cost c) | `VP:8539-8551` (re-read: `alloc(u32, n + n / 4)`), `:5296`, `:1125` | by offset | T3310 (todo, P2) |
| V33 | still open (cost i); one more way in | `VP:1574` (re-read: `const c = self.controller orelse return;`), `:6789-6805` (re-read: `adoptController` sets `c.setVisible(self.visible)` and never calls `applySleep`) | by offset. PA-V49 puts every hidden pane of a dead browser through this hole | T3312 (todo, P3) |
| V34 | still open (cost i); one more trigger | `VP:1546-1550` (re-read: `statFile`), `:1535`, `:1557` | T4240 hides every window while the display is asleep (`App.zig` `onDisplayState` -> `pollVisibility` -> `Window.applyOcclusion`, `Window.zig:5386-5403`), so each display wake runs `setVisible(true)` on every viewer of every active tab: one GUI-thread stat per file viewer, as an un-occlude already did | T3250 names it |
| V35 | still open (cost c) | `VP:6825` (re-read), `:4012-4017` (re-read), `:1274-1277` | by offset. A browser rebuild keeps the claimed folder (`releaseWebView`, `:1150` on, does not release `image_scratch`), so it is not claimed twice | T3313 (todo, P3) |
| V36 | still open (cost c) | `VP:3940-3957` (re-read) | by offset | T3314 (todo, P3) |
| V37 | still open (cost i) | `VP:5178` (re-read: `decodeScaled`) before `:5183` (re-read: `exactFits`) | by offset. T3145 removes one case: a capture landing after the release is no longer decoded at all | T3874 (todo, P3) |
| V38 | still open (cost c) | `VP:5447` (re-read: `self.paintGrownStrips(h, old_w, old_h, width, height);`), `:8656-8698` | by offset | T4134 (todo, P3) |
| V39 | still open (cost c), knob-gated | `VP:6279-6362` (`:6326-6332` re-read), `:6380-6388`, `:6483-6505`; `Window.zig:19083-19113` | by offset | T4135 (todo, P3) |
| V40 | still open (cost i), knob-gated | `VP:6330` (re-read: `self.ensureLayeredHost(hwnd)`), `:6553-6558` (re-read) | by offset | T4135 |
| V41 | still open (cost i), knob-gated | `VP:7668-7680` (re-read), `:7737-7767` (re-read); `Window.zig:20575` (re-read) | by offset. T3115 gives the same release-and-`start` rebuild a second caller (`restartBrowser`, `:7614-7635`) | T4135 |
| V42 | still open (cost i), default path | `Window.zig:22920-22931` (re-read), `:23018-23047`, `:23086-23101` (`:23100` re-read); `VP:5474-5490` (re-read: the `setBounds` at `:5488`), `:5429-5430` | by offset; no hunk in these functions | T4134 |
| V43 | still open (cost i), knob-gated | `VP:6584-6603` (`:6584-6590` re-read), `:6614-6624` | by offset | T4135 |
| V44 | still open (cost i) | `src/viewer/assets.js:58-68` (re-read: `xhr.open("GET", files[i], false);`) | no diff in `src/viewer/` | T4199 (todo, P3) |
| V45 | still open, failure path (cost c) | `src/viewer/assets.js:55`, `:63-66` (re-read); `VP:4315` | no diff | T4199 |
| V46 | **changed: smaller** (medium, as before) | `VP:5165-5171` (re-read: the return is still before `snap_dirty = true` at `:5205` and the post at `:5210`); `Window.zig:7087-7088` (re-read) | precondition 1 (PA-V27) is gone: a release now always clears `snap_png_hash` (`VP:5302`) and a capture landing after it is dropped, so no matching picture survives a release. Precondition 2 is as it was: a drag that ends in hero mode does not release (`Window.zig:7087`) | T4215 (todo, P2): only the hero-mode route is left; its fix is unchanged |
| V47 | still open (high on the mechanism, medium on the sizes) | `whats_new_notes.zig:168-171` (re-read: `clearRetainingCapacity`, `.retain_capacity`) | no diff | T4214 (todo, P3) |
| V48 | still open (cost c) | `Window.zig:23222-23269` (re-read: the spin at `:23258-23263`), `:22951-22955`, `:22973-22976`, `:26168-26170` (re-read); `resize_burst.zig:173-177`, `:185-198` (re-read) | T4229 (c079004423) changes only the span the guard assumes (`guardSpan`: 3.0 ms default, was 1.5; 4.5 ms on a drag's first step) and keeps the first step out of the estimate. `releaseWait`, the band and so the bounds (5.1 ms at 120 Hz, 13.5 ms at 60 Hz) are as audit-10 computed them; still every window, still a spin | T4231 (todo, P2; PA-W33 = PA-V48) |

**Totals for V01 to V48:** 23 fixed complete (V01, V03 to V09, V11, V13, V14,
V16, V17, V19, V20, V22, V23, V25 to V30), 5 fixed (incomplete) (V12, V15,
V18, V21, V24), 17 still open (V31 to V45, V47, V48), 1 changed (V46,
smaller), 2 wrong (V02, V10).

## Fixed this round

### PA-V27: a snapshot that lands after the release (08a996b4ac, T3145)

- **Was** (`VP:5227` at 2c97a82107): `if (self.snap_in_flight_since_ms != null) return;`
  before the frees, so the late capture was decoded and installed with
  nothing to free it.
- **Now:** `releaseSnapshot` (`:5292-5309`) always frees the DIB and clears
  the hash, and sets `snap_release_pending` when a capture is out. The
  completion drops a disowned capture at `:5154-5157`, after the generation
  check and the `hr` check and before the hash, the rewind and the decode.
  `heroSnapRequest` (`:4976`), `glideSnapRequest` (`:5006`) and
  `exactSnapRequest` (`:5044`) clear the flag, the first of them before the
  schedule can decline.
- **Both shapes audit-3 named are closed.** The second one (a capture that
  never answers pinned an older DIB for good) is closed because the free no
  longer depends on the in-flight stamp.
- **Saved (q, from the commit):** 5 MB per viewer at 1400x900, 33 MB at 4K,
  plus one GUI-thread PNG decode per dropped capture (c).
- **What it cannot save:** the browser still paints and encodes the page for
  the disowned capture (a `CapturePreview` cannot be called back), and its
  stream stays on the pane until it lands (`:5143`).
- **No new cost.** One bool. Small thing noticed, not a perf item: a capture
  that fails (`:5145-5151`) returns before `takeReleasedLanding`, so the flag
  outlives it; every way a later capture starts clears it first, so nothing
  wanted is dropped.

### PA-V28: a hidden pane's dead renderer was respawned at once (7a3f460c4f, T3146)

- **Now:** `handleProcessFailed` (`:7490-7500`) asks
  `process_reload_gate.failed(self.visible or self.render_hidden)`; hidden,
  the reload is owed and `setVisible(true)` pays it once (`:1522`).
  `onNavigationCompleted` clears the debt (`:3626`), so a page that loads by
  another road is not reloaded again. A reload on show also stands in for the
  owed file catch-up (`:1534`), so the document is not rendered twice.
- **Differs from audit-3's suggestion on purpose:** the restart budget is
  spent at the death (`:7463`), not when the reload runs, so a crash loop
  while hidden still ends at its card.
- **Saved (i):** one renderer process and one full page load per hidden
  viewer whose renderer the system killed, at the moment the box is short of
  memory.
- **Left:** the same event for the browser process is not gated (PA-V49).
  Not established: what a hero tile's or a fold's `CapturePreview` does
  against a page whose renderer is dead and owed (`startSnapCapture`,
  `:5084-5129`, does not look at `page_loaded`); see "Not covered".

### PA-V29: a slow page was reloaded as a crash (a7226b4433, T3147)

- **Now:** `Budget.decide` returns `.wait` for `render_process_unresponsive`
  and spends nothing (`viewer_process.zig:92`). `onProcessFailed` leaves
  `page_loaded` alone for it (`VP:7470-7475`). `startHangCheck`
  (`:7518-7531`) sends a no-op `ExecuteScript("0")` and arms a one-shot
  30 s timer; an answer or a load disarms the watch; `hangGraceOver`
  (`:7559-7575`) ends the renderer of a page that never answered with
  `Page.crash`, and the ordinary dead-renderer path reloads it.
- **Audit-3's "confirm first" was done by the task (q, from the commit):**
  WebView2 reports a hang once, about 15 s after the page last failed to take
  input, not every few seconds; and a `Reload` alone queues behind the stuck
  thread and never lands. So the finding's premise ("raised again every few
  seconds") was wrong in detail and right in effect: one report spent a
  restart and reloaded a page that was only busy.
- **New cost (c):** per hang report, one handler allocation, one script call
  and one timer. The timer is not killed when the page answers, so it fires
  once, up to 30 s later, and returns at `hang_watch.due()`: one wake-up per
  hang. Not a finding.
- **Left by design:** a page that is truly stuck holds one renderer core for
  about 15 s plus `hang_reload_ms` (30 s, `viewer_process.zig:60`) before it
  is ended.

## Review of the other commits that touch the area

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 9fde6978c3 | T3114 | a click on a file no longer waits behind a refreshing file list | does what it says. `listing_slot` and `patch_slot` each have one worker (`ViewerDiffProbe.zig:301-303`); `complete` (`:624-683`) takes one finished job per post and joins only a slot whose job has `done` set (`:235-238`, `:751`), so the GUI thread never joins a git still running; a waiting ask is kept by path (`:515-521`, `:693-701`) | up to seven gits at once per diff pane instead of six in a row (c), for less waiting. It makes an older gap easier to reach: **PA-V50** |
| 803b9d058e | T3115 | a pane whose browser process dies comes back | does what it says for a visible pane. `Host.generation` makes only the first report drop the environment (`webview2.zig:695-702`); the rest queue on the one being created (`:577-582`). Renderer and browser deaths share one budget of three a minute. `begin` now frees the earlier runtime probe (`:609`), a leak the commit found | failure path only: one environment, and per pane one controller and one page load. It does this for hidden panes too: **PA-V49** |
| c079004423 | T4229 | a drag's first step guards its own, longer span | read; arithmetic only (`resize_burst.zig:126-143`), one `u32` on the window | none; PA-V48's bounds are unchanged |
| 3f7c806510 | T4240 | with the display asleep every window stops drawing | read. For a viewer it is the occlusion path: `setVisible(false)`, so the page is paused, trimmed and, after the delay, suspended (PA-V03's fix), and the `git-status:` poll stops (PA-V17's) | on wake, each viewer pays its show-time catch-ups (PA-V34's stat, one owed diff poll). Not a finding |
| a32359b6ee | T3144 | hero mode keeps each terminal thumbnail's landing buffer | `Surface.zig` only; a viewer has no landing buffer (its capture is decoded straight into the DIB) | none in this area |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V49 | P3 | `VP:7614-7635`, `:7505`; beside `:7490-7500` and `:5587-5616` | when the shared browser process dies, every hidden viewer (background tabs, minimized or covered windows) rebuilds its controller and reloads its page at once (i: one renderer process and one full load per hidden pane), and those panes are never trimmed or suspended afterwards (PA-V33) | when the pane is hidden, park the rebuild in `deferred_start` and let `setVisible(true)` pay it |
| V50 | P3 | `ViewerDiffProbe.zig:513-524`, `:671-678`; `VP:2133-2148`, `:2115-2130` | a patch the reader has clicked past still runs to the end, is transcoded (up to 8 MB, c) and pushed to the page on the GUI thread, and the file actually wanted does not start until then | stop the superseded git and drop its answer; at the least, do not push a patch for a file that is not the one selected |

### PA-V49: a dead browser process rebuilds every hidden viewer at once (P3)

Introduced by 803b9d058e (T3115). T3146 landed the same day for the renderer
half of the same event and did not reach this path.

**The path.** Every pane on the dead browser gets
`ProcessFailed(browser_process_exited)`; `decide` answers `.restart_browser`
and `handleProcessFailed` calls `restartBrowser` (`VP:7505`), which has no
look at `self.visible`:

```zig
fn restartBrowser(self: *ViewerPane) void {
    if (self.state != .ready) return;
    const host = self.webview_host orelse return self.dropController(.browser_process_exited);
    const p = self.pending orelse return self.dropController(.browser_process_exited);
    ...
    self.releaseWebView(alloc);
    self.forgetDeadEnvironment();
    self.state = .idle;
    self.page_loaded = false;
    self.failure = null;
    self.browser_restarts +|= 1;
    self.start(alloc, host);
}
```

`start` (`:5624-5660`) asks the host for an environment straight away; the
first pane's ask launches a new browser process (`webview2.zig:586-590`,
`begin`), and each pane then creates a controller and loads its page. The
`.reload` case twelve lines above does the opposite for a hidden pane
(`:7495-7498`: "a new renderer now would re-commit the memory the kill just
reclaimed for a page nobody can see"), and a pane born hidden never starts
at all until shown (`startWhenShown`, `:5587-5599`).

**Second half.** A controller that arrives while the pane is hidden is given
`IsVisible = false` and nothing else: `adoptController` (`:6789-6805`) does
not call `applySleep`, and `setVisible(false)` does not run again for a pane
that is already hidden. That is PA-V33's hole. Before the death these hidden
pages were trimmed and, after the delay, suspended (PA-V03's fix); after the
rebuild they are neither, until each is shown and hidden again.

**Cost (inferred, not run).** Per hidden viewer: one controller, one renderer
process, one full document load (the file read, the template, the libraries),
and from then on an awake, untrimmed renderer. With N viewers in background
tabs, all N at once, on the message that reported the death. If every viewer
is hidden, the browser process tree itself is relaunched for no page anybody
can see. Bounded by how rare the event is: a crash of the browser process, or
something ending it from outside.

**Trigger:** the WebView2 browser process exits while at least one viewer
pane is in a background tab or in a minimized, covered or display-off window.

**Fix.** In `restartBrowser`, after the release and the reset to `.idle`:
when `!(self.visible or self.render_hidden)`, set
`self.deferred_start = .{ .alloc = alloc, .host = host }` and return.
`setVisible(true)` already pays it (`:1518`; `payDeferredStart` checks
`state == .idle`, `:5609-5616`), and `forgetDeadEnvironment` has already told
the host, so the first pane shown creates the one new environment. The
`rehost_url` set at `:7619-7622` is kept for that start as it is now.

**Risk:** low. A born-hidden pane already lives in exactly this state. A
hidden pane's hero tile or fold card would have no page to capture until
shown, which is already true of a born-hidden pane. The live test
(`VP:14582` on) covers visible panes only and needs a hidden leg, as T3146's
has.

**Confidence:** high on the code path; the size is inferred.

**Other seats:** none. Mac has no browser process (`viewer_process.zig:30`
says so).

### PA-V50: a patch the reader has moved past is still fetched to the end and pushed to the page (P3)

Older than this range, and missed by every round before; T3114 makes it
easier to reach, and its module comment now claims the opposite
(`ViewerDiffProbe.zig:29-32`: "a fast click-through of a file list never
renders a file the reader has already moved past").

**The path.** A click calls `openDiffFile` (`VP:2115-2130`), which records
the new selection and asks the probe. With a patch already out, the ask is
only remembered (`ViewerDiffProbe.zig:513-524`):

```zig
if (self.patch_slot.busy()) {
    const path = self.alloc.dupe(u8, self.files.items[index].path) catch return;
    self.clearWantPatch();
    self.want_patch = path;
    ...
    return;
}
```

Nothing asks the git in flight to stop; the job's `cancel` is used only by
`deinit` (`:347-348`). When it lands, `complete` publishes it (`:671-678`)
and `applyDiffPatch` pushes it with no check against the selection
(`VP:2141-2147`):

```zig
for (probe.files.items) |entry| {
    if (!std.mem.eql(u8, entry.path, path)) continue;
    self.pushDiffFile(alloc, entry, probe.patch, probe.patch_scroll);
    return;
}
```

`path` is `probe.patch_path`; `self.diff_file`, set to the newer file at
`:2121`, is not read. Only then does `drainDeferred` start the file that was
asked for (`ViewerDiffProbe.zig:693-701`). The page does no check of its own
(`src/viewer/viewer.js:485-489`).

**Cost (computed from the code, not measured).** Per superseded click: the
rest of a `git diff` nobody will read (its deadline is 15 s,
`git_run.zig:44`); one transcode of the patch into a UTF-16 script on the GUI
thread and one `ExecuteScript` (the patch is capped at 8 MB,
`ViewerDiffProbe.zig:55`, so up to about 16 MB of script; this is the copy
T3039 cut to one); one render and highlight of that file in the page; and
the wanted file's fetch starting only after all of it. On small files it is
a flash of the wrong file.

**Why T3114 widens it.** Before, a click made while a listing was out was
queued behind the listing and collapsed to the newest, so no patch started
until the clicks had stopped. Now the first click starts at once on its own
worker, and the listing a large repository takes seconds to produce is
exactly when a reader clicks through files.

**Also a wrong picture, not only a cost:** a binary file's notice is pushed
at once with no patch request (`VP:2125-2128`), so a text file's patch still
in flight lands after it and replaces it while the binary file is the one
selected.

**Trigger:** click a second file in a diff pane before the first one's patch
has arrived.

**Fix, in order of size.**

1. In `applyDiffPatch`, do not push when the patch is not for
   `self.diff_file` (or when `probe.want_patch` is set); still release the
   bytes. That removes the transcode, the script and the wrong render.
2. When a newer ask arrives for a busy patch slot, stop the git in flight.
   The job's `cancel` cannot be reused as it stands, because a cancelled
   worker does not post (`ViewerDiffProbe.zig:753`) and the slot would never
   be taken; give the job a "superseded" flag that ends the git the same way
   but still posts, and have `complete` drop that job's answer.

**Risk:** low for 1. For 2 the post must still happen exactly once per
worker, which is what `complete`'s one-job-per-post rule rests on.

**Confidence:** high on the code path; the size depends on the repository.

**Other seats:** not checked on Mac. Mac 6c854957d gave patches their own
queue (quoted in T3114's commit); whether it cancels a superseded load was
not read.

## Checked and found clean

- **`complete` never blocks the GUI thread on a running git** (T3114): it
  joins only a slot whose job has `done` set, and the worker's last write is
  that store (`ViewerDiffProbe.zig:202`, `:235-238`, `:625-635`, `:751`). When both
  workers have landed, the first post takes the listing and the second takes
  the patch; a post with nothing finished takes nothing.
- **A poll is still dropped, not queued, behind a listing** (`:500-505`), and
  a patch in flight does not make a poll wait or stack.
- **A click during a listing does not fetch its file twice for nothing.** A
  listing that comes back changed re-fetches the open file
  (`VP:2091`, `openDiffFile(self.reselectDiffFile(), null)`); that was so
  before T3114 and is the refresh the change asks for. An unchanged listing
  pushes nothing (`:2197`).
- **One environment per browser death**, however many panes report it
  (`webview2.zig:695-702`; the live test asserts `host.generation`).
- **The owed reload cannot run twice:** `shown()` clears the debt as it
  answers (`viewer_process.zig:166-169`) and a load clears it too (`:172-174`).
- **No new timer runs on a hidden or idle pane.** The hang timer is one-shot
  and armed only by a hang report; `ReloadGate` and the release flag have no
  timer.
- **No production thread spawn was added.** The second diff worker comes from
  `worker_pool`; the only `std.Thread.spawn` in the area's files are the
  three test fixtures.
- **`releaseSnapshot` still frees the glass buffer first** (`VP:5296`), so
  T3145 did not change what PA-V32 and PA-V09 say.

**Not covered:** everything that needs a run. In particular: what
`CapturePreview` answers for a page whose renderer is dead and whose reload
is owed (a hero tile asks about once a second, a fold once; if the answer is
a failure each attempt is cheap, if it is a painted crash page the tile shows
it); whether WebView2 ever reports a hang for a page nobody is sending input
to (T3147 measured that the report is driven by input, so a busy page in a
pane nobody touches is never reported and is left to PA-V03's suspend); the
real cost of PA-V49 and PA-V50; the new viewer and animation phases of
`scripts/perf-baseline.ps1`; `chrome_comp.zig`'s diff; the three live tests'
bodies beyond what their asserts show; `src/viewer/` (no diff, not re-read
beyond `assets.js:53-68`).

## Other areas

- **Area W:** PA-V48 is PA-W33 (T4231); T4229's change to it is W's to
  judge on film. T4240's wake runs every window's show path at once.
- **Area R:** a32359b6ee (T3144) is the terminal's snapshot buffer.
- **Mac seat:** T4247 (T3146's half), T4249 (T3147's half), T4206 and T3057
  are `todo`. PA-V49 has no Mac half.
- **Linux seat:** T4248 and T4250 are `todo`. Nothing in this range touches
  the GTK viewer.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 28 of 48 | 5 (V12, V15, V18, V21, V24) | 17 | 1 smaller (V46) | 2 (V02, V10) | 2 (V49, V50) |

- **fixed since audit-10:** 3 (PA-V27 by 08a996b4ac T3145; PA-V28 by
  7a3f460c4f T3146; PA-V29 by a7226b4433 T3147). PA-V14 moves from
  incomplete to complete with PA-V27.
- **fixed (all rounds):** 28, of which 23 complete (V01, V03 to V09, V11,
  V13, V14, V16, V17, V19, V20, V22, V23, V25 to V30) and 5 incomplete
  (V12 T3250, V15 T4199, V18 T4217, V21 T4207, V24 T4214).
- **still open:** 17 (V31 to V45, V47, V48). V33 and V34 each gain a way in
  (PA-V49; a display wake) with the mechanism as it was.
- **changed:** 1. V46 is smaller: T3145 removed the first of its two
  preconditions; the hero-mode one is left.
- **wrong:** 2 (V02, V10), as before.
- **new:** 2, both P3. V49 (from T3115) and V50 (older, missed before,
  widened by T3114).

Counts: 23 fixed, 5 fixed (incomplete), 17 still open, 1 changed, 2 wrong,
2 new.

Regressions from a fix commit this round: none in the three PA fixes. T3115
left PA-V49; T3114 widened PA-V50.

**Task actions:**

- New task (P3): PA-V49, "a dead browser process rebuilds every hidden viewer
  at once instead of on show". Fits beside T3312 (PA-V33), which it makes
  worse.
- New task (P3): PA-V50, "a diff patch the reader clicked past is still
  fetched to the end and pushed to the page, and the file wanted waits behind
  it". Fix the comment at `ViewerDiffProbe.zig:29-32` with it.
- T4215 (PA-V46): note that only the hero-mode route is left after T3145.
- T4231 (PA-V48): note T4229's span change and that the bounds did not move.
- Re-point cites by the offset table (`ViewerPane.zig` +39 to +264;
  `Window.zig` +9 to +52): T3250, T3310 to T3314, T3874, T4134, T4135,
  T4199, T4215, T4217, T4231.

**Open P0/P1 in area V:** none. Open work is P2 (T3250, T3310, T3311, T4215,
T4231) and P3 (T3312, T3313, T3314, T3874, T4134, T4135, T4199, T4207, T4214,
T4217, PA-V49, PA-V50).

The next free id is PA-V51.
