# Audit-8, area V: viewer panes (T4194)

- **Date:** 2026-12-08
- **Area:** V, viewer panes (`src/apprt/win32/ViewerPane.zig`, WebView2
  hosting, the composition-hosted page, the nav bar, find card and contents
  card, What's New, diff/git-status viewers, the page assets under
  `src/viewer/`, screenshots, and the viewer workers `ViewerDocumentRead`,
  `ViewerResourceServe`, `ViewerImageDecode`)
- **Audit: audit-8, a re-audit of `../audit-7/V-findings.md`.**
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)
- **Input:** `../audit-7/V-findings.md` (PA-V01 to PA-V43), `../audit-7.md`
  for the PA-to-task map, and the task files under
  `docs/design/windows-parity-tasks/`.
- **Baseline:** nothing was built, run or measured. Every cost below is
  marked quoted (q, from a task file or commit message), computed (c) or
  inferred (i).

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git log 12df5318b0..5ff1a09fa7` is 25 commits; two touch the
area's files. `git diff 12df5318b0 5ff1a09fa7` was read whole for
`ViewerPane.zig`, `viewer_bridge.zig`, `viewer_content.zig` and `src/viewer/`
(505 diff lines), and the hunk list of `Window.zig` was read to carry its line
numbers. Because the first `ViewerPane.zig` hunk starts at `:9096` (tests),
every audit-7 cite in that file below `:9096` is byte-identical at HEAD; a
sample of the open ones was read again at HEAD all the same (`:1426-1434`,
`:1515`, `:2101-2104`, `:3344-3346`, `:5044-5050`, `:5110`, `:5237-5253`,
`:6339-6358`, `:6560`, `:7217-7225`, `:8134-8137`, `:8288-8291`,
`:4149-4154`, `:4209-4213`, `:4651-4658`). For PA-V15 the new page code
(`assets.js`, `viewer.js`, `diff.js`, `viewer.html`), the bridge blob and the
serve path (`ViewerResourceServe.zig:125-147`) were read in full. "High"
means the cited lines were read at HEAD and the mechanism traced; "medium"
means the code was read but the size of the cost depends on a runtime fact
this audit did not measure.

## What moved since audit-7

`git diff --stat 12df5318b0 5ff1a09fa7` over the area: 7 files, +367 / -26.

| File | Change | Shipped path? |
|---|---|---|
| `src/viewer/assets.js` | new, 88 lines: the vendor-library loader | yes |
| `src/viewer/viewer.html` | four vendor `<script>` tags become one `assets.js` tag (`:13`) | yes |
| `src/viewer/viewer.js` | markdown-it, highlight.js and DOMPurify are asked for on first use (`:11-29`, `:65-66`) | yes |
| `src/viewer/diff.js` | `canHighlight` asks for highlight.js (`:136`) | yes |
| `src/apprt/win32/viewer_bridge.zig` | `lazy_assets_js` (`:114-116`) joins the main-frame blob (`:197`) | yes, about 110 bytes per document |
| `src/apprt/win32/viewer_content.zig` | one test (`:2636-2638`) | no |
| `src/apprt/win32/ViewerPane.zig` | 159 lines, all tests and test helpers (`:9099-9152`, `:9412-9420`, `:10014-10074`, `:13513-13549`); 13855 lines (was 13696) | no |

**ViewerPane line numbers did not move** below `:9096`. `Window.zig` moved
(ec009ebdba, T3012, dialogs only; no viewer code): 0 up to `:2860`, +16 from
`:2915` to `:8099`, +14 from there to `:25315`.

Unchanged since audit-7 (no diff): `webview2.zig`, `chrome_comp.zig`,
`ViewerFindBar.zig`, `ViewerTOCPanel.zig`, `viewer_toc_place.zig`,
`viewer_cards_comp.zig`, `viewer_comp.zig`, `viewer_band_comp.zig`,
`viewer_pane_links.zig`, `ViewerDiffProbe.zig`, `ViewerDocumentRead.zig`,
`ViewerResourceServe.zig`, `ViewerImageDecode.zig`, `ViewerNavBar.zig`,
`viewer_glass.zig`, `viewer_scratch.zig`, `viewer_process.zig`,
`gdiplus_decode.zig`, `git_run.zig`, `WhatsNewNotesView.zig`,
`src/os/resourcesdir.zig`, `scripts/perf-baseline.ps1`, and every other file
in `src/viewer/` (`image.js`, the CSS, `vendor/`).

| Commit | Task | What it did in area V | Perf effect |
|---|---|---|---|
| 4d3c4b7b85 | T3047 | the template loads a vendor library the first time a render needs it; Windows only, by a flag the injected bridge sets for the template origin | **PA-V15 fixed (incomplete)**: an image pane's JS heap 765 KB against 1,466 KB (q, the task's host-floor heap probe). New: PA-V44, PA-V45 |
| 5ff1a09fa7 | T3047 | task record and acceptance stamps | none |
| ec009ebdba | T3012 | closing a window takes its dialogs with it (`Window.zig`) | none in area V; line shift only |

Task status: **T3047 is `done`** (4d3c4b7b85). T3048 to T3050, T3053 to
T3057, T3075, T3145 to T3147, T3250, T3310 to T3314, T3874, T4134 and T4135
are all `todo` with no commits. PA-V42 is recorded in T4134 and PA-V43 in
T4135 (folded by audit-7).

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| V01 | **fixed** by 809ffdede (T3033) (high) | `scripts/perf-baseline.ps1:139`, `:1337`, `:1755` (unchanged) | as audit-7 | none |
| V02 | **wrong** (medium) | `webview2.zig:510-519` (unchanged) | as audit-7 | none; T3034 stays skipped |
| V03 | **fixed** by 336d1ad41 (T3035) (high) | `ViewerPane.zig:1461`, `:1514-1536`, `:1538-1543`, `:1559-1562`, `:1604-1611`, `:8686-8691` | no hunk | none. The hole is still PA-V33 |
| V04 | **fixed** by f661522ef (T3036) (high) | `Window.zig:4595` (was `:4579`); `ViewerPane.zig:5350-5362`, `:5372-5379`, `:8597-8604`, `:1464` | no hunk in the mechanism | none |
| V05 | **fixed** by 923dbe45d (T3037) (high) | `ViewerPane.zig:1495-1508`, `:1474-1481`, `:8693-8703` | no hunk | none; the stat is PA-V34 |
| V06 | **fixed** by 1d7b2e7ba (T3038) (high) | `ViewerDiffProbe.zig:184`, `:559`, `:728`, `:897`; `ViewerPane.zig:2113-2119` | no hunk | none |
| V07 | **fixed** by 4e50b9d80 (T3039) (high) | `ViewerPane.zig:2040-2055`, `:2073-2091` | no hunk | none |
| V08 | **fixed** by e15858510 (T3040) (high) | `viewer_toc_comp.zig:135`; `viewer_toc_place.zig:454-473`, `:559-597` | files unchanged | none |
| V09 | **fixed** by 663e4a850 (T3041) (high) | `ViewerPane.zig:8091-8133`, `:8165-8250` | no hunk | none. What the fix keeps is PA-V32 |
| V10 | **wrong** as a leak; order corrected by b4655e962 (T3042) (medium) | `ViewerFindBar.zig:777-789` (unchanged) | as audit-7 | none |
| V11 | **fixed** by 128e8e861 (T3043), with V26 (high) | `ViewerPane.zig:4262-4281` | no hunk | none |
| V12 | **fixed (incomplete)** by b44c4609e (T3044) + e41f7b840 (T3224) + 9619578eb (T3245) (high) | left on the GUI thread: `ViewerPane.zig:4286-4295`, `:4307`, `:3842-3843`; `viewer_pane_links.zig:245-247`, `:395-396` through `takeIfFile` (`ViewerPane.zig:4518-4530`) | nothing in the remainder changed | T3250 (todo) unchanged |
| V13 | **fixed** by bde0a487f (T3045) (high) | `ViewerDiffProbe.zig:289-293`; `git_run.zig` `Cancel` | files unchanged | none |
| V14 | **fixed (incomplete)**, as audit-7 (high) | `ViewerPane.zig:5102-5116`; `Window.zig:14489` (was `:14475`), `:7079` (was `:7063`) | the in-flight early return is still `:5110` | T3046 closed; remainder is PA-V27 (T3145) |
| V15 | **fixed (incomplete)** by 4d3c4b7b85 (T3047) (high; saving q) - **new this round** | done: `src/viewer/assets.js:54-71`, `viewer.html:13`, `viewer.js:11-29`, `:65-66`, `diff.js:136`, `viewer_bridge.zig:114-116`, `:197`. Left: `ViewerPane.zig:4149-4154`, `:4213`, `:4651-4658`; `ViewerResourceServe.zig:137-147`; `viewer.html:8-19`; `assets.js:80-87` | see below | T3047 is `done`; the remainder has no Windows task. T3057 (todo, seat mac) carries the Mac opt-in |
| V16 | still open (high; cost c) | `ViewerPane.zig:2101-2104`, `:2113`; `ViewerDiffProbe.zig:643-659` | read again: `probe.snapshot(alloc)` (`:2101`) runs before `probe.complete()` (`:2104`) | T3048 unchanged |
| V17 | still open, smaller size (high; cost i) | `ViewerPane.zig:1906-1914`, `:8669-8685` | no hunk | T3049 unchanged |
| V18 | still open (high; cost i) | `ViewerPane.zig:4852-4882`, `:5044`; `gdiplus_decode.zig:120-152` | read again: `decodeScaled` on the GUI thread at `:5044` | T3050 unchanged |
| V19 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback` field in the tree | as audit-7 | T3051 is `done` |
| V20 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `feedback_images` field | as audit-7 | T3052 is `done` |
| V21 | still open (high) | `ViewerPane.zig:3337-3347` | read again: `updateTOC` per accepted move (`:3346`) | T3053 unchanged |
| V22 | still open, smaller size (high) | `ViewerPane.zig:1426-1434` | read again: the find card is built at pane create for every pane (`:1429-1430`) | T3054 unchanged |
| V23 | still open, at audit-7's size (high) | `ViewerPane.zig:2759-2760`, `:2794-2803`, `:5408-5416`; `src/os/resourcesdir.zig:131-145` (unchanged) | no hunk | T3055 unchanged |
| V24 | still open (file unchanged) | `WhatsNewNotesView.zig:239-270` | as audit-7 | T3056 unchanged |
| V25 | **fixed by removal**: acc2e9bdfa (T3962) (high) | no `std.Thread.spawn` in `Viewer*.zig`/`viewer*.zig` outside tests; the new test helpers spawn none (they pump and `Thread.sleep`) | diff read | none in area V |
| V26 | **fixed** by 128e8e861 (T3043) (high) | `ViewerPane.zig:4262-4270` | no hunk | none |
| V27 | still open (high) | `ViewerPane.zig:5110`, `:5064-5070`, `:5108`, `:5049`, `:4900`, `:7360` | read again: `:5110` returns while a capture is in flight | T3145 unchanged |
| V28 | still open (high) | `ViewerPane.zig:7212-7226` | read again: `wakeForWork` (`:7219`) then `web.reload()` (`:7225`), no look at `self.visible` | T3146 unchanged |
| V29 | still open (inferred, as before) | `viewer_process.zig:61-65` (unchanged) | as audit-7 | T3147 unchanged |
| V30 | still open (high) | `ViewerPane.zig:7235-7243`, `:7993-7998`, `:8669-8685` | no hunk | folded into T3049 |
| V31 | still open (high; cost i) | `ViewerPane.zig:1194-1215`; `ViewerDocumentRead.zig:162-166`, `ViewerResourceServe.zig:375-388`, `ViewerImageDecode.zig:373-376` | no hunk | T3311 unchanged |
| V32 | still open (high; cost c) | `ViewerPane.zig:8134-8146`, `:1444-1483`, `:5106`, `:1069` | read again: `n + n / 4` at `:8136` | T3310 unchanged |
| V33 | still open (high; cost i) | `ViewerPane.zig:1515`, `:6543-6560`, `:1461`, `:4953` | read again: `applySleep` returns with no controller (`:1515`); `adoptController` sets `setVisible(self.visible)` (`:6560`) and never sleeps | T3312 unchanged |
| V34 | still open (high; cost i) | `ViewerPane.zig:1487-1491`, `:1498`, `:1476`, `:1884`, `:3606`, `:1832`, `:1846-1849` | no hunk | T3250 names it |
| V35 | still open (high; cost c) | `ViewerPane.zig:6580`, `:3906-3911`, `:1218-1221` | no hunk | T3313 unchanged |
| V36 | still open (high; cost c) | `ViewerPane.zig:3834-3851`; `ViewerImageDecode.zig:144-149`; `viewer_content.zig:742`, `:748` | no hunk above `viewer_content.zig:2632` | T3314 unchanged |
| V37 | still open (high; cost i) | `ViewerPane.zig:5044-5063`, `:4910`, `:4919-4937` | read again: decode (`:5044`) before `exactFits` (`:5049`) | T3874 unchanged |
| V38 | still open (high; cost c) | `ViewerPane.zig:5205-5210`, `:8251-8293`; `viewer_glass.zig:79-90` | read again: whole-page `FillRect` at `:8288-8291` | T4134 unchanged |
| V39 | still open at audit-7's size (high; cost c), knob-gated | `ViewerPane.zig:6034-6117`, `:6135-6143`, `:6238-6260`; `chrome_comp.zig:2674-2693`, `:2747-2778`, `:2867-2895` (unchanged); `Window.zig:19059-19071` (was `:19048-19057`) | nothing in the mechanism changed since audit-7 marked it changed | T4135 unchanged |
| V40 | still open (high; cost i), knob-gated | `ViewerPane.zig:6085`, `:6308-6313`; `viewer_cards_comp.zig:67-74`; `chrome_comp.zig:2716-2738`, `:2756-2763`; `Window.zig:2117-2123` | files unchanged | T4135 unchanged |
| V41 | still open (high; cost i), knob-gated | `ViewerPane.zig:7266-7278`, `:7335-7365`, `:6543-6560`; `Window.zig:20548` (was `:20534`) | no hunk | T4135 unchanged |
| V42 | still open (high; cost i), default path | `Window.zig:22868-22869` (was `:22854-22855`), `:22952-22981`, `:23020-23035`, `:23076-23081`; `ViewerPane.zig:5237-5253`, `:5192-5193` | read again: `preSizePage` still makes one `setBounds` per predicted step (`:5251`); no step time recorded anywhere | recorded in T4134 (todo) |
| V43 | still open (high; cost i), knob-gated | `ViewerPane.zig:6339-6358`, `:6369-6379`; `chrome_comp.zig:2790-2822`, `:2848-2850`; `viewer_toc_place.zig:454-460`, `:479-485` | read again: the drag lock is taken at `:6345-6347` and released by `defer` after `h.waitCommit()` (`:6356`) | recorded in T4135 (todo) |

**Totals for V01 to V43:** 14 fixed (V01, V03 to V09, V11, V13, V19, V20,
V25, V26), 3 fixed (incomplete) (V12, V14, V15), 24 still open (V16 to V18,
V21 to V24, V27 to V43), 0 changed, 2 wrong (V02, V10).

### PA-V15: what T3047 fixed and what is left

The finding had two halves: every pane loads every asset, and every asset is
read from disk per request with no cache header.

**Fixed (high).** `viewer.html` no longer names the four vendor scripts; it
loads `assets.js` (`:13`). On Windows the injected bridge sets
`window.__ghozttyLazyAssets` for `https://ghoztty-viewer` only
(`viewer_bridge.zig:114-116`, inside the main-frame blob at `:197`, so a
website or a subframe never gets it), and `assets.js:78` then returns before
the eager loop. A group loads on first use through `ghozttyNeed`
(`assets.js:54-71`): markdown-it and its task-list plugin from
`viewer.js:24-29`, DOMPurify from `:65-66`, highlight.js from `:17-21` and
`diff.js:136`, and only when a language is named. The language a code or
diff pane names comes from `content.highlightLanguage`
(`viewer_content.zig:660-687`; `ViewerPane.zig:2083`,
`viewer_document.zig:71`, `:118`), which names only languages the bundled
highlight.js has, so no pane loads the 129 KB library to colour nothing. An
image pane loads none of the four (279 KB of script by `ls`: 124,784 +
2,704 + 128,739 + 22,640). Saving, quoted from the task's heap probe: 765 KB
against 1,466 KB of JS heap for an image pane.

**Left:**

1. **Each asset is still read from disk per request and answered with no
   cache header** (`ViewerPane.zig:4149-4154` makes a `.template` job per
   request; `ViewerResourceServe.zig:137-147` opens, stats and reads the
   file; `:4213` answers `.default`, which adds no `Cache-Control`,
   `:4651-4658`). The read has been on the resource worker, not the GUI
   thread, since T3245. T3047 declined the header on purpose (its log: the
   template origin is the same across versions, so a cached asset would
   outlive an upgrade). So each pane open still costs nine worker reads for
   the files every pane loads: five stylesheets, `assets.js`, `diff.js`,
   `image.js`, `viewer.js`, 126 KB together (c, by `ls`), plus the groups it
   needs. An in-process cache keyed on path and mtime would remove the reads
   without the stale-asset risk.
2. **`diff.js` (37 KB), `image.js` (13 KB) and the three highlight and
   markdown stylesheets are still loaded by every pane kind**
   (`viewer.html:8-12`, `:17-19`). Small next to what was removed.
3. **Mac and GTK still load everything** (`assets.js:80-87`, the eager
   branch); that is T3057 (todo, seat mac) and a `seat: linux` follow-up.

## Fix-commit review

| Commit | Task | Claim | Verdict | New cost |
|---|---|---|---|---|
| 4d3c4b7b85 | T3047 | a viewer pane loads only the libraries its content needs; an image pane carries 700 KB less script heap (q) | real for the four vendor libraries on Windows, as read above. The figure is the task's own test measurement and was not re-run here. The disk-read half of PA-V15 is untouched | PA-V44 (the panes that do need the libraries now fetch them one after another inside the first render), PA-V45 (a failed fetch is retried on every call) |

## New findings

| PA | Pri | Where | Cost | Fix |
|---|---|---|---|---|
| V44 | P3 | `src/viewer/assets.js:58-68`, `:42-48`; `src/viewer/viewer.js:24-29`, `:65-66`, `:17-21`; `ViewerPane.zig:4149-4154` | a markdown pane's first render now blocks the page's main thread on three synchronous fetches in series (four with a fenced code block), each a round trip renderer -> host GUI thread -> resource worker -> back, where the parser used to fetch all four alongside the stylesheets; each library is then copied once more as an inline script (i; not timed) | start the pane's groups at document creation from the mode the host already knows, or time first render in the `viewer` perf phase before deciding |
| V45 | P3, failure path | `src/viewer/assets.js:55`, `:63-66`; `src/viewer/diff.js:136`, `:306-307`; `src/viewer/viewer.js:19`, `:66`; `ViewerPane.zig:4209` | when a vendor file cannot be fetched the group stays unloaded and every later call fetches again, synchronously: two per diff hunk, one per fenced block, one per markdown render, each a blocked renderer plus a worker job and a warning line on the host (c from the call sites) | remember a failed group for the life of the document |

### PA-V44: the panes that need the libraries now fetch them in series inside the first render (P3)

Introduced by 4d3c4b7b85 (T3047). Windows only (the lazy branch).

Before, `viewer.html` listed four `<script src>` tags in `<head>`; they are
parser-blocking, but the browser fetches them in parallel with the five
stylesheets while it parses. Now `need(group)` (`assets.js:54-71`) runs a
`for` loop of `XMLHttpRequest`s opened with `async = false` (`:61-62`), one
file at a time, from inside the render call:

- a markdown document: `markdown()` (`viewer.js:24-29`) fetches
  `markdown-it.min.js` (125 KB) then `markdown-it-task-lists.min.js`;
  `sanitize()` (`:65-66`) fetches `dompurify.min.js`; the first fenced block
  that names a language fetches `highlight.min.js` (129 KB) from inside
  `md.render` (`:17-21`). Three or four fetches, strictly one after another;
- a code file in a known language, or a diff: one fetch.

Each fetch is a `WebResourceRequested` on the host's GUI thread
(`ViewerPane.zig:4149-4154`), parked on the resource worker, read from disk
and answered; the renderer's main thread is blocked for the whole round trip
and cannot paint. `runScript` (`assets.js:42-48`) then builds a second string
(`text + "\n//# sourceURL=" + src`) and runs it as an inline script, so each
library exists twice as a string for a moment, and an inline script is
compiled on the main thread at once, with no streaming compile.

The file's own comment (`:19-25`) says this "costs the same parser stall the
`<script src>` tags always cost". That holds for the total bytes; it does not
hold for the shape: the fetches were parallel and are now serial, and they
moved from the document's load to the first render.

**Cost (inferred, not run):** for a markdown pane, the sum of three or four
host round trips where there was about the slowest one, on the path the
`viewer` perf phase measures (time to first render). If the host GUI thread
is busy when a fetch arrives (a resize, another pane opening) the page waits
for it per fetch. T3047 measured heap for an image pane only; it has no
before-and-after first-render time for a markdown pane, which is the common
pane.

**Trigger:** the first render of each markdown, highlighted-code or diff
pane, and the first after each template reload.

**Fix:** the host knows the pane's mode before the template loads; have the
bridge name the groups (`window.__ghozttyLazyAssets = ["markdown",
"sanitize"]`) and let `assets.js` write those as ordinary `<script src>` tags
at document creation, keeping the synchronous `need` as the fallback for a
mode change or a fenced block. That keeps the image-pane saving and restores
parallel fetch. First add a first-render time for a markdown pane to the
`viewer` phase of `scripts/perf-baseline.ps1`. **Risk:** low; the host-floor
test's group assertions change for the markdown pane only if highlight is
preloaded.

**Priority:** P3. Bounded, once per document, and local-disk fast in the
normal case.

### PA-V45: a vendor file that cannot be fetched is fetched again on every call (P3, failure path)

Introduced by 4d3c4b7b85 (T3047). Windows only.

`need` sets `loaded[group]` only after every file ran (`assets.js:69`); on a
thrown `send` or a non-200 it returns false (`:63-66`) and, by its own
comment (`:51-53`), "a later render tries again". The callers do not
remember the failure either:

- `diff.js:136` calls `ghozttyNeed("highlight")` in `canHighlight`, which
  `highlightLines` calls for the old side and the new side of every hunk
  (`:306-307`): two synchronous fetches per hunk;
- `viewer.js:19` calls it per fenced block that names a language, and per
  `setCode`;
- `viewer.js:66` calls it per markdown render.

Each retry blocks the renderer for a host round trip, costs a worker job and
a disk probe, and logs `viewer resource not found` at `ViewerPane.zig:4209`.

**Cost (computed from the call sites, not run):** a `git-status:` pane on a
200-hunk diff with `highlight.min.js` missing or unreadable makes 400
synchronous fetches and 400 warning lines per render, and re-renders on every
change the 2 s poll finds.

**Trigger:** only when a bundled vendor file is missing or unreadable (a
broken install, a resources directory that resolved wrong: PA-V23). Not on a
healthy install.

**Fix:** record a failed group (`loaded[group] = false` plus a `failed` set)
and return false at once for the rest of the document's life; a reload
retries. **Risk:** none.

**Priority:** P3.

## Checked and found clean

- **Once a group is loaded, `need` is one property read** (`assets.js:55`),
  so the per-hunk and per-block calls cost nothing on a healthy page.
- **The injected blob grew by about 110 bytes** (`viewer_bridge.zig:114-116`)
  for every main-frame document, websites included; the test runs once at
  document creation and sets nothing off the template origin. The subframe
  blob is unchanged.
- **Nothing leaks in the loader**: the temporary `<script>` element is
  removed after it runs (`assets.js:48`).
- **`md` is still built once per document** (`viewer.js:23-29`).
- **The `ViewerPane.zig` and `viewer_content.zig` changes are tests only**;
  the `AssetsProbe` and `testHeapUsed` helpers are not referenced from a
  shipped path.
- **No language is named that highlight.js cannot colour** on the host's
  code and diff paths (`viewer_content.zig:660-687`), so the lazy load is
  never wasted there. A markdown fence with an unknown language does load
  highlight.js, which the old page had loaded anyway.

**Not covered:** the first-render time and heap of a markdown or diff pane
before and after T3047 (needs a run). V8's code-cache behaviour for an
inline script against a served one (not verified, so not claimed). The
eager branch's `document.write` on WKWebView and WebKitGTK (the Mac and
Linux seats'). The compositor-side costs audit-7 listed as not covered.

## Other areas

- **Mac seat (T3057):** the shared template changed for the Mac too:
  `viewer.html` now reaches the vendor scripts through `document.write` in
  `assets.js:80-87`. The task says behaviour is unchanged; nobody has run it
  on macOS yet.
- **Linux seat:** the GTK viewer shares `src/viewer/` and gets the eager
  branch; a `seat: linux` task for the opt-in does not exist that this audit
  found by name (T3057 names the Mac only).
- **Area W:** unchanged from audit-7 (the grow-latch spin, the extra
  `stackGrid()` in PA-V42).

## Summary

- **Fixed (all rounds):** 17 of 43. Fourteen complete: V01, V03 to V09, V11,
  V13, V19, V20, V25, V26. **New this round: V15, incomplete.**
- **Incomplete:** 3. V12 (remainder T3250, with PA-V34), V14 (remainder
  PA-V27, T3145), **V15** (4d3c4b7b85, T3047: per-request disk reads with no
  cache remain, `ViewerPane.zig:4149-4154`, `ViewerResourceServe.zig:137-147`;
  no Windows task holds the remainder).
- **Still open:** 24 (V16 to V18, V21 to V24, V27 to V43). V39 is counted
  here at the size audit-7 gave it; V42 and V43 are audit-7's new findings,
  untouched.
- **Changed:** 0.
- **Wrong:** 2 (V02, V10), as audit-7.
- **New:** 2. V44 (P3, default path on Windows, from 4d3c4b7b85 T3047); V45
  (P3, failure path, from 4d3c4b7b85 T3047).

Counts: 14 fixed, 3 incomplete, 24 still open, 0 changed, 2 wrong, 2 new.

**Verdicts that differ from audit-7:** V15 only (still open -> fixed
(incomplete)). V39 moves from "changed" to "still open" because nothing
changed it this round.

**Task actions:**

- New task (P3): PA-V44 and PA-V45 together, "the lazy vendor loads are
  serial and retry without limit"; it can also hold V15's remainder (an
  in-process asset cache keyed on path and mtime).
- T3057 (seat mac): note that the Mac now runs the eager `document.write`
  branch and needs a run before its opt-in.
- Re-point cites (`Window.zig` only, +14 or +16): T3145 (V14/V27), T4134
  (V38, V42), T4135 (V39, V41).

**Open P0/P1 in area V:** none. Open work is P2 (T3048 to T3050, T3053 to
T3056, T3145 to T3147, T3250, T3310, T3311) and P3 (T3312, T3313, T3314,
T3874, T4134, T4135, PA-V44, PA-V45).
