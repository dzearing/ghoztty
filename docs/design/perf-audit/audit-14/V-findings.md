# Audit-14, area V: viewer panes (T4531)

- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, `viewer_*.zig`,
  WebView2 hosting, the composition-hosted page, the nav bar, find card and
  contents card, diff/git-status viewers, the page assets under `src/viewer/`,
  and what a workspace switch does to a viewer)
- **Date:** 2027-01-01
- **Audit: audit-14, a re-audit of `../audit-13/V-findings.md`** (PA-V01..PA-V53)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd; 387 commits, 83 of
  them touching `src/apprt/win32` or `src/viewer`)
- **Input:** `../audit-13/V-findings.md`, the task files under
  `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-13; every cost is quoted from a commit, task or
code comment (q), computed from the code (c), or inferred (i), and says which.

## Method

1. `git log --oneline 4f4797eecd..HEAD -- src/apprt/win32 src/viewer` and
   `git diff --stat` over the same paths.
2. Diffs read in full: `ViewerPane.zig` (852 diff lines),
   `window_pane_handoff.zig`, `viewer_comp.zig`, `webview2_iface.zig`,
   `window_titles.zig`, `viewer_pane_links.zig`, `ViewerNavBar.zig`,
   `ViewerFindBar.zig`, `viewer_toc_paint.zig`, `window_resize.zig`,
   `window_gutters_strips.zig`; `window_layout.zig`, `window_stack_slide.zig`,
   `window_stack_state.zig` and `PaneView.zig` skimmed for viewer lines.
3. New files read in full: `viewer_controller_hold.zig`,
   `viewer_fade_park.zig`, `viewer_warm_park.zig`, `viewer_reveal_wait.zig`,
   `viewer_html_history.zig`, `viewer_pane_html.zig`. `viewer_crash_probe.zig`:
   its function list and callers only (all three callers are tests).
4. `ViewerPane.zig` at HEAD, re-read: `:1570-1690`, `:3962-3980`,
   `:4032-4040`, `:5166-5212`, `:5586-5628`, `:6255-6398`, `:6628-6648`,
   `:6879-6956`, `:7713-7790`, `:8065-8106`, `:8744-8756`, `:8886-8900`,
   `:9100-9116`. Also `app_restore_build.zig:689-703`,
   `app_workspace.zig:337-365`, `workspace_host.zig:261-274`,
   `window_resize.zig:495-512`, `:644-702`, `resize_burst.zig:192-262`,
   `viewer_comp.zig:40-75`, `viewer_suspend.zig:1-60`.
5. For each PA id: its task's front matter, and at least one cited line found
   again at HEAD. "re-read" means read this round; "no diff" means the file has
   no diff in the range (checked with `git diff --stat`).
6. New findings only from code read in steps 2 to 4; the task folder was
   searched for each before it was called new.

## What moved since audit-13

**One PA-V id closed: PA-V33**, as a side effect of 35812041db (T4633). Its
task T3312 is still `todo`.

**Two got dearer:** PA-V48 (T4511's go guard adds a second wait to the grow
spin) and PA-V39 (one more caller: every show or hide now places the page
twice, PA-V56 below).

**T4135 has not moved, for a third round.** Still `todo`, P3, `commits: []`,
titled "settle ... before GHOZTTY_VIEWER_COMP becomes the default", last
logged 2026-12-07 (audit-7). The page has been the default since 94d7e0508e
(2026-12-13). None of audit-12's or audit-13's task actions was applied.

**T4389 is closed as `skipped`:** the high-aim candidate was rejected by the
2026-12-21 night film and its switch removed (5a5d04b9b3); the comment at
`resize_burst.zig:198-202` records why. The spin's cost is T4231's (todo, P2).

**The viewer work of the range is the single-window workspace switch**
(T4606-T4692), which is new ground for this area:

| Commit | Task | What it does to a viewer |
|---|---|---|
| 2cf904c8f0 | T4624 | a page in a cross-fade's leaving layer is held whole (`comp_fading`, `viewer_fade_park.zig`) until the fade ends |
| a9bfc50afc | T4636 | the 3 most recently shown parked workspaces stay warm: their viewers are paused but not trimmed or suspended (`warm_park`, `viewer_warm_park.zig`) |
| 2fd973e2c7 | T4647 | the host's `WM_WINDOWPOSCHANGED` places the page on a show or hide (`VP:9109-9114`) |
| 35812041db | T4633 | a restored parked workspace starts its active tab's viewers at restore; a controller born hidden is trimmed (`VP:6949-6950`); parked pages cannot focus, pop up or close |
| 81a88a8c8a | T4665 | a switch that beats a viewer's controller holds its reveal on the frame clock (`viewer_reveal_wait.zig`); a Debug-only seam can hold a completion |
| 3369785e5e | T4674 | Back onto a local page re-arms its read grant (`viewer_html_history.zig`, at most 64 records) |
| 5673a54855 | T4557 | nav bar, find card and filter clear are the shared button |
| 1cf7bf5d95, e672eb2c53, 31ed101c18 | T4511 | the go guard and a diagnostic commit probe in the grow latch |

No diff in the range: `src/viewer/`, `ViewerDiffProbe.zig`, `webview2.zig`,
`viewer_toc_place.zig`, `whats_new_notes.zig`, `viewer_scratch.zig`,
`ViewerImageDecode.zig`, `hero_snap_schedule.zig`, `window_hero.zig`,
`window_card_regions.zig`, `window_divider_drag.zig`, `ViewerTOCPanel.zig`,
`viewer_cards_comp.zig`, `viewer_band_comp.zig`.

**Line offsets in `ViewerPane.zig` (15139 -> 15051 lines), audit-13 to HEAD:**
+10 to +30 up to `:1900`; then about -40 to `:4250` (the html grant moved
out); about -70 to -80 from `:4400` to `:8600`; about -110 after. Cites below
are fresh.

## Verdicts

`VP` is `ViewerPane.zig`. Confidence is high unless a row says otherwise.

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| V01 | Fixed (T3033) | `scripts/perf-baseline.ps1` | not re-read | none |
| V02 | Wrong, as before | `webview2.zig` (no diff) | no diff | T3034 skipped |
| V03 | Fixed (T3035), with a new carve-out | `VP:1659-1683` (re-read) | T4636 skips the trim and suspend for a warm-parked pane (`VP:1601`): PA-V54 | none |
| V04 | Fixed (T3036), with a new carve-out | `VP:5592-5622` (re-read) | T4633 pays the deferred start at restore for a parked workspace's active tab (`app_restore_build.zig:698-703`): PA-V55 | none |
| V05 | Fixed (T3037) | `VP:1640-1652`, `:1619-1626` (re-read) | no hunk | none |
| V06 | Fixed (T3038) | `ViewerDiffProbe.zig` (no diff) | | none |
| V07 | Fixed (T3039) | `VP:2159` (`defer probe.releasePatchBytes()`) | no hunk | none |
| V08 | Fixed (T3040) | `viewer_toc_place.zig` (no diff) | | none |
| V09 | Fixed (T3041) | `VP:8725-8749` | no hunk | none |
| V10 | Wrong as a leak, as before | `ViewerFindBar.zig` | its diff is T4557's button paint only | none |
| V11 | Fixed (T3043) | `ViewerImageDecode.zig` (no diff) | | none |
| V12 | Fixed-incomplete | left on the GUI thread: `VP:4404` (`openFile`), `:4422` (`readFileAlloc`), `:3971` (`statFile`), `:4616` (`takeIfFile`'s `statFile`); and `viewer_pane_html.zig:89-92` (`isReadableFile`, moved out of `VP` by T4674, same code) | no hunk in the bodies | T3250 (P2) is still `blocked` on "C: is under 2 GB", which audit-13 measured as false (99 GB free). Not re-measured |
| V13 | Fixed (T3045) | `ViewerDiffProbe.zig` (no diff); `VP:1315` | | none |
| V14 | Fixed (T3001, T3145) | `VP:5297` | no hunk | none |
| V15 | Fixed-incomplete | `src/viewer` (no diff) | | T4199 (todo, P3) |
| V16 | Fixed (T3048) | `ViewerDiffProbe.zig` (no diff) | | none |
| V17 | Fixed (T3049) | `VP:1615`, `:2011` | no hunk | none |
| V18 | Fixed-incomplete (T3050) | done: `VP:5169-5176` (re-read). Left: the decode at `VP:5183`; `window_hero.zig:593` | no hunk | T4217 (todo, P3) |
| V19 | Fixed by removal (T3962) | | as audit-9 | none |
| V20 | Fixed by removal (T3962) | | as audit-9 | none |
| V21 | Fixed-incomplete (T3053) | `viewer_toc_place.zig` (no diff) | | T4207 (todo, P3) |
| V22 | Fixed (T3054) | by offset | no hunk | none |
| V23 | Fixed (T3055) | by offset | no hunk | none |
| V24 | Fixed-incomplete (T3056) | `whats_new_notes.zig` (no diff) | | T4214 (todo, P3) |
| V25 | Fixed by removal (T3962) | the range adds no production `std.Thread.spawn` to the area | `viewer_controller_hold` and `viewer_fade_park` are tables plus a timer; `viewer_crash_probe` is called from tests only | none |
| V26 | Fixed (T3043) | by offset | | none |
| V27 | Fixed (T3145) | by offset | | none |
| V28 | Fixed (T3146) | `VP:1608`, `:7678` | no hunk | T4247, T4248 todo |
| V29 | Fixed (T3147) | by offset; T4633 now also kills the hang timer when a web view is retired (`VP:1214-1220`) | | T4249, T4250 todo |
| V30 | Fixed (T3049) | by offset | | none |
| V31 | Fixed (T3311) | `VP:1284-1345` | no hunk in the hand-off | none |
| V32 | Fixed (T3310) | `VP:1582`, `:8744-8754` (re-read) | no hunk. Residue is PA-V52 | none |
| V33 | **Fixed (35812041db, T4633)** | `VP:6949-6950` (re-read): `if (!self.visible and !self.render_hidden and !self.warm_park) self.applySleep(false);` at the end of `adoptController`, after `self.controller = c` at `:6880` | a controller that arrives for a hidden pane now gets the trim and the 30 s suspend timer. A warm-parked pane is left awake on purpose and is slept by `sleepWarm` on eviction (`window_pane_handoff.zig:235-242`) | **T3312 is still `todo`: close it as done by 35812041db** |
| V34 | Still open (cost i) | `VP:1632-1635` (re-read: `fileStamp`'s `statFile`), called at `:1621`, `:1643` | no hunk | T3250 names it |
| V35 | Still open (cost c) | `VP:4038-4039` (re-read: `claim`, `sweep`) | no hunk | T3313 (todo, P3) |
| V36 | Still open (cost c) | `VP:3962-3980` (re-read) | no hunk | T3314 (todo, P3) |
| V37 | Still open (cost i) | `VP:5183` (`decodeScaled`) before `:5188` (`exactFits`) (re-read) | no hunk | T3874 (todo, P3) |
| V38 | Still open (cost c) | `VP:5452` (the call), `:8859`, the whole-page `FillRect` at `:8896-8899` (re-read) | no hunk | T4134 (todo, P3); its cites are two audits stale |
| V39 | **Changed (larger)** (cost c) | `VP:6310-6398` (re-read: still no "nothing changed" test; band, cards, riders, page visual, backdrop and `panePlace` on every call; the only new early return is `comp_fading` at `:6311`) | new caller: `WM_WINDOWPOSCHANGED` with a show or hide flag (`VP:9109-9114`, `viewer_comp.zig:695-698`, T4647). `setVisible` calls `ShowWindow` at `:1589` and then `placeCompPage` at `:1592`, so each show or hide of a hosted page now places twice: PA-V56 | T4135 (todo, P3), untouched |
| V40 | Still open (cost i) | `VP:6361-6364` (re-read: `cards.place`, `ensureLayeredHost`) | no hunk | T4135; T4337 |
| V41 | Still open (cost i) | `VP:7766-7778` (`recheckHosting`), `:7835-7877` (`rehost`, `rebuildController`: no look at `self.visible`; the comment at `:7764-7765` says hidden pages are rebuilt on purpose) | the check itself now also runs per viewer on every workspace adopt (`window_pane_handoff.zig:223`) and in `adoptController` (`VP:6952-6954`): PA-V57 | T4135 |
| V42 | Still open (cost i) | `window_resize.zig:495-510` (re-read) | no hunk in the function | T4134 |
| V43 | Still open, default path (cost i) | `VP:6645-6646` (re-read: `self.placeCompPage(); h.waitCommit();` inside the drag thread's lock, taken at `:6637`) | no hunk | T4135 |
| V44 | Still open (cost i) | `src/viewer/assets.js:61` (re-read: `xhr.open("GET", files[i], false);`) | no diff | T4199 (todo, P3) |
| V45 | Still open, failure path | `src/viewer/assets.js` (no diff) | | T4199 |
| V46 | Still open (medium) | `VP:5169-5176` (re-read: returns before `snap_dirty = true` at `:5210`); `window_stack_slide.zig:789-790` (re-read) | no hunk | T4215 (todo, P2) |
| V47 | Still open | `whats_new_notes.zig` (no diff) | | T4214 (todo, P3) |
| V48 | **Changed (larger again)** (cost c) | `window_resize.zig:644-702` (re-read: the spin at `:688-696`); `resize_burst.zig:192-196` (band unchanged: 800-4000 us, aim 2400), `:235-236` (`go_guard_us = 3000`, `go_past_us = 300`), `:242-250` (`goGuardWait`) | T4511 (1cf7bf5d95) adds `go_wait` to the same spin (`window_resize.zig:674-679`): a frame change that would go inside 3 ms before a compose waits until 0.3 ms after it, so a step it fires on spins up to 3.3 ms more (c). How often it fires was not measured; on by default, `GHOZTTY_RESIZE_GO_GUARD=0` turns it off. Quoted reason: 23 black frames of six drags all had their go 0.8-1.7 ms before a compose (`resize_burst.zig:225-234`). The high aim is gone (5a5d04b9b3). `probeGrowCommit`'s `waitCommit` is behind the trace and its own knob (`window_resize.zig:875`) | T4231 (todo, P2) owns the spin and does not mention the go guard; T4389 is `skipped` |
| V49 | Still open (cost i) | `VP:7713-7734` (re-read: `restartBrowser` has no look at `self.visible`) | no hunk | T4255 (todo, P3) |
| V50 | Still open (cost c) | `ViewerDiffProbe.zig` (no diff); `VP:2159` | | T4256 (todo, P3) |
| V51 | Still open (cost i) | `VP:8065-8096` (`onFaviconChanged`), `:8098` on (`onGetFaviconCompleted`) (re-read: no look at `self.visible`, no rate limit) | no hunk | T4352 (todo, P3) |
| V52 | Still open (cost c) | `VP:8744-8749` (re-read: `glassBufLen` unchanged) | no hunk | T4525 (todo, P3), filed |
| V53 | Still open (cost i) | `window_gutters_strips.zig:392-395` (re-read: `defer self.reseedPaintedHeaders();` still ahead of the elevated return), `:438`, `:445` | the file's diff is T4533's strip close button only | T4526 (todo, P3), filed |

**Totals for V01 to V53:** 26 fixed complete (audit-13's 25 plus V33), 5
fixed-incomplete (V12, V15, V18, V21, V24), 18 still open (V34 to V38, V40 to
V47, V49 to V53), 2 changed (V39 and V48, both larger), 2 wrong (V02, V10).

## Fix-commit review

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 35812041db | T4633 | a restored workspace's viewers are ready before its first show | does what it says: `payDeferredStart` for each viewer of the parked workspace's active tab (`app_restore_build.zig:698-703`); a controller born hidden is trimmed (`VP:6950`); a retired web view gives up its suspend and hang timers and its navigation claims (`VP:1214-1220`) | every parked workspace's viewers are created and loaded at launch: **PA-V55**. Closes PA-V33 |
| a9bfc50afc | T4636 | switching back to a recent workspace wakes and re-renders nothing | read: `markWarm` before the park (`window_pane_handoff.zig:404`), the skip at `VP:1601` and `viewer_fade_park.zig:83`, `endWarmPark` after the adopt (`:220-230`, `:573`), `evictIfCold` after each hand-off (`app_workspace.zig:364`), `retains` (`workspace_host.zig:265-274`) | a warm page is never suspended while its workspace stays in the set, with no time bound: **PA-V54** |
| 2cf904c8f0 | T4624 | a page stays whole through the cross-fade | read (`viewer_fade_park.zig`). A fixed table of 32, UI thread only; `releaseWebView` and `unparkCompPage` both release a held page, so a pane that dies mid-fade leaves no entry. The controller stays visible for the fade (350 ms, q from the file's header) | none |
| 2fd973e2c7 | T4647 | a show or hide at the same rect re-places the page | read (`VP:9109-9114`) | a second placement beside `setVisible`'s own: **PA-V56** |
| 81a88a8c8a | T4665 | a switch that beats a viewer's controller does not show a hole | read. The wait is on the frame clock, never a block on the UI thread (`window_pane_handoff.zig:644-655`, `:679-712`), bounded by `restore_handoff_gate`'s limit (not read). `viewer_controller_hold.take` returns at a comptime test in non-Debug builds (`:76`); in Debug it reads an environment variable per completion | none in release |
| 3369785e5e | T4674 | Back returns to the local page | read. At most 64 small records a pane; one linear scan per top-level navigation; the `Referer` read is only while a walk is armed (`viewer_pane_html.zig:119-122`) | none |
| 5673a54855 | T4557 | the shared button | `ViewerNavBar.meanRgb` samples at most about 1024 pixels of the glass band per bar paint (c) | none worth a finding; `chrome_button_paint.paint` itself is area W's and was not read |
| 1cf7bf5d95 | T4511 | no black strip at the window edge on a grow | read | PA-V48 is larger (above) |
| a9dd093508 | T3641 | crash tests explain a timeout | test-only | none |

## New findings

| PA | Pri | Where | Cost | Regression of |
|---|---|---|---|---|
| V54 | P2 | `VP:1601`; `window_pane_handoff.zig:214-216`, `:235-260`, `:404`; `viewer_warm_park.zig:28` | every viewer on show in up to 3 parked workspaces keeps its renderer at the Normal memory target and is never suspended, for as long as the workspace stays in the retained set (i) | a9bfc50afc (T4636), by design |
| V55 | P2 | `app_restore_build.zig:698-703`; `VP:5614-5622`, `:6950` | one WebView2 controller and one page load per viewer in the active tab of every parked restored workspace, all at launch (c for the count, i for the size) | 35812041db (T4633), by design |
| V56 | P3 | `VP:1589-1592`, `:9109-9114`; `viewer_comp.zig:695-698` | each show or hide of a composition-hosted page runs the full `placeCompPage` twice (i) | 2fd973e2c7 (T4647) |
| V57 | P3 | `window_pane_handoff.zig:220-223`; `VP:7751-7753`, `:7769`, `:6952-6954`; `viewer_comp.zig:45-50` | each ready viewer of the adopting workspace, every tab, pays one uncached environment read through `page_allocator` and one screen-reader query on every switch (c) | 35812041db (T4633) |

### PA-V54: a warm-parked workspace's viewers are never suspended, with no time bound (P2)

Introduced by a9bfc50afc (T4636). Deliberate: the user asked that switching
back never repaint. The finding is the missing bound, not the policy.

**The path.** `surrenderWindow` marks every pane of the leaving workspace warm
whenever the retain count is above zero (`window_pane_handoff.zig:404`,
`markWarm` at `:214-216`). The hide that follows then skips `applySleep`
(`VP:1601`: `if (!held and !(self.warm_park and !visible)) self.applySleep(visible);`),
so the page gets `IsVisible = false` and nothing else. The trim and the 30 s
suspend come only from `sleepWarm`, which `evictIfCold` runs when the
workspace is no longer one of the `keep` most recently shown parked ones
(`:248-260`; `retains` at `workspace_host.zig:265-274`). `keep` defaults to 3
(`viewer_warm_park.zig:28`). `evictIfCold` runs only after a hand-off
(`app_workspace.zig:364`).

So with four workspaces or fewer, no parked workspace is ever evicted, and a
workspace left at 09:00 still has every viewer of its active tab awake at
17:00.

**Cost (inferred; nothing was measured).** `viewer_suspend.zig:5-8` states
what "paused only" means: "the renderer behind it keeps its whole heap and its
timers keep firing: a background tab holding a live website costs the same
memory as the one being read". That is now the resting state of up to
3 workspaces' worth of viewers, where before T4636 each was trimmed at once
and suspended after 30 s. The module comment says the price is "at most `keep`
pages' worth of renderer heap" (`viewer_warm_park.zig:19-24`); the code marks
every pane of the workspace, so it is `keep` workspaces times the viewers on
show in each. A template page (markdown, diff) is idle once rendered; a
website with timers, polling or a socket keeps using CPU and network.

**Trigger:** single-window mode, a website or HTML viewer on show in a
workspace, switch away and stay away.

**Fix.** Keep the part that makes the return cheap for a short absence and
bound the rest: on a warm park arm a second, longer timer (minutes, not 30 s)
that runs the same `sleepWarm` for that pane; `endWarmPark` and the show path
already cancel through `sleep_gate.show`. Or suspend (which freezes script and
timers) without the trim (which is what drops the tiles). Correct the comment
at `viewer_warm_park.zig:19-24` either way.

**Risk:** a return after the longer timer pays the wake and re-raster T4636
removed; the single-window-mode B4j check counts wakes and trims across quick
round trips and would have to stay inside the window.

**Confidence:** high on the path; the size is inferred.

### PA-V55: every parked restored workspace creates and loads its viewers at launch (P2)

Introduced by 35812041db (T4633). A carve-out from PA-V04's fix (T3036:
"one that is never shown never starts at all", `VP:5586-5591`).

**The path.** At the end of each window's restore,
`if (window.isParked() and window.tab_count != 0)` walks the active tab and
calls `viewer.payDeferredStart()` on each viewer
(`app_restore_build.zig:698-703`). That runs `start` (`VP:5614-5622`):
a controller is created on the shared environment and `adoptController`
navigates it (`VP:6946`), then trims it because it is hidden (`:6950`), and
the 30 s timer suspends it.

**Cost.** Computed: one controller and one full page load per viewer in the
active tab of every parked workspace in the session, all issued during
restore, in restore order, with no cap and no pacing. Inferred: each is a
renderer's start and a page's load competing with the launch itself, and a
suspended page's memory held from then on for a workspace the user may not
visit that day. A website viewer also makes its network requests at launch.
Before T4633 all of it waited for the first show. Nothing was measured.

**Trigger:** single-window mode, a saved session with viewers in several
workspaces.

**Fix.** T4665 has since made the first switch safe against a controller that
is not ready (the reveal waits for it on the frame clock, `viewersPending`,
`window_pane_handoff.zig:629-655`), so preparing is an optimisation, not a
correctness need. Prepare only the workspaces the retain policy would keep
(the `keep` most recently used, by the restored focus stamps), and start them
one at a time after the restore has settled rather than inside it; leave the
rest deferred as T3036 had them.

**Risk:** the first visit to an unprepared workspace holds its reveal for the
controller again (10-200 ms, q from T4633's title), inside the gate's limit.

**Confidence:** high on the path; medium on how much it matters, which depends
on the session.

### PA-V56: each show or hide of a composition-hosted page places it twice (P3)

Introduced by 2fd973e2c7 (T4647).

**The path.** `setVisible` calls `ShowWindow` on the host (`VP:1589`) and then
`placeCompPage` (`:1592`). Since T4647 the host's `WM_WINDOWPOSCHANGED`
handler also calls `placeCompPage` when the message carries
`SWP_SHOWWINDOW` or `SWP_HIDEWINDOW` and the page is hosted (`VP:9109-9114`,
`viewer_comp.zig:695-698`). `ShowWindow` on a window whose visibility changes
sends that message with that flag (inferred from Win32; not run), so the
handler places inside the `ShowWindow` call and `setVisible` places again on
the next line, with nothing changed in between. `placeCompPage` has no
"nothing changed" test (PA-V39), so the second pass repeats the band, cards,
riders, page visual, backdrop and `panePlace` and asks for a second commit.

A workspace park is the worst case: `parkPaneHidden` hides the pane (two
placements) and then `parkCompPage` drops every visual just placed
(`window_pane_handoff.zig:183-205`). A held page (`comp_fading`) skips both.

**Cost (inferred).** One extra full placement per viewer per show or hide:
every tab switch, every hero step, every workspace switch for the adopter's
viewers. Under a hand-off the commits are held, so it is CPU on the UI thread
only.

**Fix.** The memo PA-V39 has asked for since audit-6 (skip when the host rect,
visibility, shape, epoch and open cards are what was last placed) removes
this and the resize-path repeats together. Short of that, drop the call at
`VP:1592` when the host window exists, since the message handler now covers
it.

**Risk:** low with the memo; the narrower fix must keep `setVisible`'s
placement for a pane whose visibility flag changes while its HWND style does
not.

**Confidence:** medium-high (the `ShowWindow` message flag is from the API's
documented behaviour, not from a trace).

### PA-V57: every workspace switch re-asks each viewer's hosting through an uncached environment read (P3)

Introduced by 35812041db (T4633), which added the `recheckHosting` call to
`endWarmPark`.

**The path.** `adoptWindow` runs `self.eachPane({}, endWarmPark)`
(`window_pane_handoff.zig:573`), and `endWarmPark` calls `vp.recheckHosting()`
before its own `warm_park` test (`:220-224`). For a ready pane that is
`currentHosting(viewer_comp.enabled())` (`VP:7769`): `enabled` reads
`GHOZTTY_VIEWER_COMP` with `getEnvVarOwned(std.heap.page_allocator, ...)` on
every call (`viewer_comp.zig:45-50`), and `currentHosting` asks the system for
the screen-reader flag (`VP:7751-7753`). `adoptController` now does the same
once per controller (`VP:6952-6954`). Audit-13 noted this read as "once per
pane start or hosting recheck ... not on a per-step path"; it is now on the
switch path, which T4634 budgets at 50 ms.

**Cost (computed).** Per ready viewer of the adopting workspace, all tabs, per
switch: one page-granular allocation and free, one environment lookup, one
`SystemParametersInfoW`. Small, and it buys nothing on a switch where no
setting changed.

**Fix.** Cache `enabled()` the way `pageGdiFlushOn` is cached (`VP:6291-6304`);
ask the screen-reader flag once per adopt and pass it down, or have the
workspace on show record a missed `WM_SETTINGCHANGE` for the parked ones.

**Risk:** none for the cache; the knob is read at process start everywhere
else.

**Confidence:** high.

## Checked and found clean

- **`viewer_fade_park`:** no allocation, a 32-slot table, entries keyed by the
  window handle and removed on every exit path (`drain`, `release` from
  `releaseWebView` and from `unparkCompPage`).
- **`viewer_controller_hold`:** compiled to `return false` outside Debug
  (`:76`); its 15 ms thread timer exists only while something is held and
  kills itself when the table empties (`:124-126`).
- **`viewer_reveal_wait` and the held reveal:** no block on the UI thread; it
  re-arms a frame-clock timer and gives up at the gate's limit.
- **`viewer_html_history`:** bounded at 64 records a pane, freed in
  `deinitRest` (`VP:1382`); `servePageResource`'s 4 KB buffer is on the stack.
- **`handoff_profile.count`:** two saturating adds (`handoff_profile.zig:298-301`).
- **`releaseWebView`** now kills the suspend and hang timers (`VP:1214-1217`),
  so a re-host no longer leaves the old controller's timers to fire.
- **`suppressParkedAction`:** one pointer test per popup, close, focus or link
  menu request.
- **No new OS thread** in the area's diff.
- **`evictIfCold`** runs over every window after each hand-off; for a workspace
  already cold it frees nothing twice (`sleepWarm` returns on `!warm_park`).

## Not covered

Anything that needs a run: the real size of PA-V54 and PA-V55 (process count
and memory after a multi-workspace restore, CPU of a parked live page), how
often T4511's go guard fires, PA-V39/V43 on the default path. Not read:
`adopt_redraw.zig`, `handoff_veil.zig`, `pane_layer_fade.zig`,
`chrome_host_handoff.zig`, `tree_shadow_keep.zig`, `restore_handoff_gate.zig`
and `handoff_profile.zig` beyond `count` (area W's hand-off, though viewers
ride it); `chrome_button_paint.zig`; `viewer_crash_probe.zig`'s bodies;
`grow_commit_probe.zig`; the pane-arrival fade (T4573-T4593) as it carries a
viewer; whether `viewer_reveal_wait.pending`'s synchronous nav-bar repaint
(`:57-59`) fires on every switch or only on a late controller; the viewer
phase of `scripts/perf-baseline.ps1`; the Mac and Linux viewers.

## Other areas

- **Area W:** PA-V53 is in its code (T4526). PA-V48 is PA-W33 (T4231). The
  workspace hand-off (`window_pane_handoff.zig`) is W's; PA-V54, V56 and V57
  are the viewer's share of it.
- **Area M:** PA-V54 and PA-V55 are memory and process-count findings; PA-V49
  is PA-M33 (T4255); PA-V52 is T4525.
- **Mac seat:** the retain policy (T4636) and the restore-time prepare (T4633)
  came from Mac behaviour; whether the Mac bounds either was not checked.

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 31 of 53 | 5 (V12, V15, V18, V21, V24) | 18 | 2 (V39, V48, both larger) | 2 (V02, V10) | 4 (V54 to V57) |

- **fixed since audit-13:** 1 (V33, by T4633's 35812041db).
- **changed:** V39 (one more caller; PA-V56), V48 (T4511's go guard adds up to
  3.3 ms to a step it fires on, c).
- **new:** V54 (P2), V55 (P2), V56 (P3), V57 (P3). All four are regressions
  from the single-window switch work; V54 and V55 are deliberate trades that
  were given no bound.

**Task hygiene:**

- **T3312 (PA-V33)** is `todo` but fixed in code by 35812041db.
- **T4636** is `done` with `commits: []`; its commit is a9bfc50afc.
- **T4345** is still `blocked` with `commits: []`; its fix 29d7eab5b1 is
  pushed (reported by audit-13 too).
- **T4389** is `skipped` with `commits: []`; 5a5d04b9b3 removed its switch
  under its id.
- **T4135** (PA-V39/V40/V41/V43): title, triage reason, cites and validation
  list are all from before the page became the default; three audits have
  asked for the retitle.
- **T4231** owns the grow spin and says nothing of T4511's go guard.
- **T3250** is still `blocked` on a C: free-space reason audit-13 measured as
  stale.
- **T4134, T4337:** audit-12's and audit-13's notes were not added.
- **T4525 and T4526** were filed for PA-V52 and PA-V53: good.

**Open P0/P1 in area V:** none (T4389 was the one P1 and is skipped). Open
work is P2 (T3250, T4215, T4231, PA-V54, PA-V55) and P3 (T3313, T3314, T3874,
T4134, T4135, T4199, T4207, T4214, T4217, T4255, T4256, T4352, T4525, T4526,
PA-V56, PA-V57).

The next free id is PA-V58.
