# Audit-9, area M: memory and leaks (T4202)

- **Area:** M, memory and leaks (whole app and agent, Windows build)
- **Date:** 2026-12-08
- **Audit:** audit-9, a re-audit of `../audit-8/M-findings.md`
- **Commit audited:** f049aa58e2 (audit-8 was 5ff1a09fa7)
- **Input:** `../audit-8/M-findings.md` (PA-M01..PA-M29) and the task files of
  every PA-M id plus T3048-T3050, T3053-T3056, T3065-T3067, T4153 and T4200
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, no test run, no app launch: every cost below is computed or
  inferred from the code, or quoted from a fix commit or a task file. None
  was measured this turn.

**Method.** `git log 5ff1a09fa7..f049aa58e2` (31 commits, 11 of them touching
`src/`) and `git diff --stat` were read. The whole `src/` diff (2,340 lines,
24 files) was read, every hunk outside the test bodies line by line. Each
PA-M id's task file was read for its status. For each id not closed, the
cited lines were re-read at HEAD where the file changed; where a cited file
is byte-identical to the one audit-8 read (`git diff --quiet` between the two
commits), the row says "file unchanged" and audit-8's reading of those lines
stands by identity - they were not read a second time. No verdict is taken
from a commit message or a task status.

Confidence markers: **V** = read and traced at HEAD (or the identical blob
was, in audit-8); **I** = inferred from documented platform behavior or from
a figure quoted from a task file, on top of code that was read.

## What moved since audit-8

No PA-M task closed. All eleven code commits are area V's, C's and W's
fixes; all were read for what they keep, free or bound.

| File | Change | Commit (task) |
|---|---|---|
| `src/apprt/win32/ViewerDiffProbe.zig`, `viewer_diff.zig`, `ViewerPane.zig`, `src/apprt/gtk/ViewerDiff.zig` | +/-75, +63, part, +/-7 | f430c25f6c (T3048, PA-V16): the per-refresh deep copy of the file list is gone; counts join through one index |
| `src/apprt/win32/hidden_poll.zig`, `ViewerPane.zig` | +/-72, part | 1df5854c1e (T3049, PA-V17): a hidden or failed `git-status:` pane has no poll timer |
| `src/apprt/win32/hero_snap_schedule.zig`, `webview2_iface.zig`, `ViewerPane.zig` | +74, +12, part | beccd4da37 (T3050, PA-V18): an unchanged hero capture is hashed, not decoded, and the tile settles to 10 s |
| `src/apprt/win32/ViewerTOCPanel.zig`, `viewer_toc_place.zig`, `viewer_toc_paint.zig`, `ViewerFindBar.zig` | +95, +/-51, +/-5, +20 | 4c62a0cea3 (T3053, PA-V21): width drag reuses label widths, hover repaints two rows |
| `src/apprt/win32/ViewerPane.zig` | part | c2beef6fe8 (T3054, PA-V22): the find card is built on the first Ctrl+F |
| `src/apprt/win32/webview2.zig`, `ViewerPane.zig` | +72, part | 24a791aeae (T3055, PA-V23): iframe references dropped on navigation; the assets directory is resolved once per process |
| `src/apprt/win32/whats_new_notes.zig` | +/-293 | 81aaf7dddc (T3056, PA-V24): wrapped note layouts are cached |
| `src/terminal/Screen.zig`, `src/Surface.zig` | +54, part | 2288f9c7c5 (T3065, PA-C11): an unchanged drag selection is a no-op |
| `src/Surface.zig`, `src/apprt/win32/Surface.zig` | +/-54, +/-40 | f92d7eb517 (T3066, PA-C12): one priority lock per key event |
| `src/font/shaper/harfbuzz.zig` | +/-140 | ff322a6524 (T3067, PA-C13/C14): shaping under a shared grid lock; the HarfBuzz buffer is filled only on a cache miss |
| `src/apprt/win32/Window.zig`, `comp_drag.zig` | +20, +/-39 | dd563c6ac6 (T4153): a still divider step does not hand the page to the drag thread |

**None of these maps to a PA-M id.** T3055 is the one that returns memory
(see the review table); T3048 removes a transient copy; T3056 adds the only
new retained state of the round (**PA-M30**).

Unchanged since audit-8 (byte-identical): `src/renderer/*`, `src/os/*`,
`src/remote/*`, `src/apprt/ipc/*`, `src/terminal/PageList.zig`,
`src/font/WindowsFontIndex.zig`, `src/font/discovery.zig`,
`src/apprt/win32/PaneDesk.zig`, `chrome_comp.zig`, `viewer_toc_comp.zig`,
`sbs_launcher_main.zig`, `LocalAgent.zig`, `App.zig`,
`strip_uia_provider.zig`, `DirectoryProbe.zig`, `AgentIntegration.zig`,
`CloseUndo.zig`, `MachineChooser.zig`, `scripts/perf-baseline.ps1`.

Line carry for the files that did change:

- `Window.zig`: nothing above `:18760` moved; +15 from there, +18 from
  `:19084` on (so every cite in the 25,000s and 26,000s is +18).
- `src/apprt/win32/Surface.zig`: first hunk at `:6392`; every PA-M cite is
  below 3,300 and stands.
- `ViewerPane.zig`: +9 at `:730`, growing to +118 by `:5225` and +145 by
  `:8136`; every cite was re-found and re-read.
- `viewer_toc_place.zig`: +29 by the end of `place`.

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | **Fixed** (V), as audit-8 | `src/apprt/win32/Surface.zig:3259-3279`; `src/apprt/win32/Window.zig:14482-14491` (`releaseIdleSnapshots`), called at `:14521`, `:9100`, `:9888` | lines unchanged | - | T3001 stays done |
| PA-M02 | **Fixed**, as audit-8 | `src/apprt/win32/PaneDesk.zig:341-353`, `:3466-3526`, `:1305-1326` | file unchanged | - | T3002 stays done |
| PA-M03 | **Fixed**, as audit-8 | `src/terminal/PageList.zig:40`, `:84-87`; `page_pool.zig:140-154` | files unchanged | - | T3003 stays done |
| PA-M04 | **Fixed** on Windows, as audit-8 | `src/terminal/PageList.zig:53`, `:3509-3520` | file unchanged | - | T3004 stays done. Mac half T3013 still `todo` |
| PA-M05 | **Fixed**, as audit-8 | `scripts/perf-baseline.ps1:101-104`, `:784`, `:802` | file unchanged | - | T3005 stays done |
| PA-M06 | **Fixed** by 6f2b5b9d69, T3006, as audit-8 | `src/apprt/ipc/screen_tail.zig:43-62`; `core_terminal.zig:36-55`; `verbs.zig:182` | files unchanged | - | T3006 stays done |
| PA-M07 | **Fixed** by 073c924a7, T1590, as audit-8 | `src/apprt/win32/App.zig:10519-10531` | file unchanged | - | T3007 stays done |
| PA-M08 | **Fixed** by 1ca3165c11, T3008, as audit-8 | `src/apprt/win32/DirectoryProbe.zig:158-163`; `AgentIntegration.zig:159-163`, `:175-179`, `:386-391`, `:515-520`; `src/os/reusable_thread.zig:164-177`, `:215-220` | files unchanged. T3075's class (default-stack `.{}` spawns): the list audit-8 gave stands (`App.zig:13345`, `:13925`, `LocalAgent.zig:625` and the four others); this range's diff adds no `Thread.spawn` | - | T3008 stays done; T3075 (`todo`): nothing new |
| PA-M09 | **Fixed-incomplete** (V), as audit-8 | `src/renderer/Thread.zig:299-302`; `src/renderer/message.zig:131-143` | files unchanged. The two search-result messages still have no free arm (T4191, `todo`); the search thread's mailbox and `cf_release` still do not drain (T4185, `todo`) | i: one search-result arena per pane closed with one still queued; rare | T3009 stays done; T4185, T4191 open |
| PA-M12 | **Fixed** by ec009ebdba, T3012 (V), as audit-8 | `src/apprt/win32/Window.zig:2928-2932` (`dismissDialogs`), called at `:2864`, `:8118`, `:25353` (was `:25335`), `:25392` (was `:25374`), `:25474` (was `:25456`) | Window lines moved only (+18) | - | T3012 stays done |
| PA-M13 | **Still open** (V, high) | `src/renderer/Thread.zig:664-666`, `:681`; `src/renderer/OpenGL.zig:1926-1939`; `src/renderer/gl_comp_present.zig:1077-1082`, `:819`; `src/apprt/win32/Window.zig:8084-8092` (`parkPaneHidden`), `:8154` | renderer files unchanged; Window lines unchanged | c: 2 x w x h x 4 per hidden pane: ~10 MB at 1400x900, ~66 MB full-window at 4K | T3096 (`todo`) |
| PA-M14 | **Still open** (V for the code, I for the mechanism) | `src/renderer/gl_comp_present.zig:1250-1276`, `:1077-1099` | file unchanged | i: not measured in the idle case | T3097 (`todo`) |
| PA-M15 | **Still open** (V), as audit-8 | `src/renderer/opengl/buffer.zig:11`, `:41`, `:85-90`, `:116`, `:146`; `src/renderer/upload_diff.zig:46-55` | files unchanged | as audit-3 | T3098 (`todo`) |
| PA-M16 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:5218-5236` (`releaseSnapshot`: `exact_want` cleared at `:5224`, the in-flight return at `:5226`, before the DIB delete at `:5227`); `:5073-5149` (`onCapturePreviewCompleted`: the fit check at `:5118` is skipped once `exact_want` is null; the DIB is committed at `:5134-5140`) | lines moved (+116) and re-read. T3050 added a branch at `:5100-5107`: a landing capture whose PNG hashes the same as the held picture is not decoded. It changes nothing here - the early return at `:5226` had already kept the old DIB, and that one now simply stays instead of being replaced by an identical one. `releaseSnapshot` clears the hash only on the path that frees the DIB (`:5228-5229`), so hash and DIB stay paired | c: w x h x 4 per viewer this happens to: ~5 MB at 1400x900, ~33 MB at 4K | T3145 (`todo`): new lines |
| PA-M17 | **Still open**, as audit-8 (V) | `src/apprt/win32/PaneDesk.zig:3109`, `:2946-2972`, `:341-353` | file unchanged | i: one allocation and free of under 1.5 MB on some focus changes at 4K | T3150 (`todo`): fold into T4132 |
| PA-M18 | **Still open**, expected cost none (V for the code, I for the mechanism) | `src/apprt/win32/viewer_toc_comp.zig:170-185`; `viewer_toc_place.zig:621-626` (`releaseComp`, was `:592-597`) | `viewer_toc_comp.zig` unchanged; `releaseComp` moved only. T3053's edits to `place` (`:277-326`) reorder the filter field's move and drop one invalidate; they do not touch the host's life | i: probably none | T3308 (`todo`): new line |
| PA-M19 | **Fixed** by f936f22e0f, as audit-8 | `src/apprt/win32/chrome_comp.zig:3368-3405` | file unchanged | - | T3309 stays done |
| PA-M20 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:830` (the field, was `:821`), `:8279-8286` (`glassPixels`: grows to `n + n / 4`, never shrinks), `:8288-8291`, callers `:1085`, `:4790`, `:5222` | lines moved only | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310 (`todo`): new lines |
| PA-M21 | **Still open** (V) | `src/remote/agent/main.zig:172`, `:189` | file unchanged | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244 (`todo`) |
| PA-M22 | **Still open** (V for the code; I for reachability) | `src/apprt/win32/Window.zig:1273` (the field), `:25830-25832` (made on the first `WM_GETOBJECT`, was `:25812-25814`), `:26201-26204` (its only release, in the `WM_DESTROY` arm, was `:26183-26186`); `:8114-8169` (`surrenderWindow` clears `GWLP_USERDATA` at `:8160`, leaves `strip_uia_root`); `:25374` (`closeNow`, was `:25356`); `strip_uia_provider.zig:336`, `:358` | lines moved only; `strip_uia_root` still appears at the same four places and nowhere else | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869 (`todo`): new lines |
| PA-M23 | **Still open** (V) | `src/renderer/gl_comp_present.zig:430-438`, `:452`, `:471-502`, `:510-514` | file unchanged | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open | T3864 (`todo`) |
| PA-M24 | **Still open** (V, high) | `src/renderer/OpenGL.zig:119-129`, `:2149-2218`, `:2295-2304`, `:602`; `src/apprt/win32/Surface.zig:3259-3279` | renderer unchanged; Surface lines unchanged | c: 2 x w x h x 4 per terminal pane that has been in one glide: ~10 MB at 1400x900, ~66 MB at 4K | T4124 (`todo`) |
| PA-M25 | **Still open** (V, high) | `src/apprt/win32/PaneDesk.zig:526-531`, `:2768-2779`, `:2795-2812`, `:3018-3044`, `:1313-1315`, `:334`; `src/apprt/win32/Window.zig:10771` (the one caller of `glowLayer`), `:10827` (`glowAtRest`), `:10910` (`dropGlowLayers`) | `PaneDesk.zig` unchanged; Window lines unchanged. T4179 still `todo`, so the 6.16 + 4.11 MB hypothesis is still untested | i: about 10 MB per window once a lit card has been the whole desk | T4132 (`todo`, P2) |
| PA-M26 | **Still open** (V for the code; the on-screen half still needs a run) | `src/apprt/win32/Window.zig:8114-8169` (`surrenderWindow`: `parkPaneHidden` at `:8154`, `releaseWindowBound` at `:8157`), `:8084-8092`, `:2955-2971`, `:8175` (`adoptWindow`); `src/apprt/win32/Surface.zig:2391-2400`, `:2416`, `:2794-2812`, `:1105` | all cited lines unchanged | as audit-6 | T4126 (`todo`) |
| PA-M27 | **Still open** (V for the code; I for the effect) | `src/apprt/win32/chrome_comp.zig:1422`, `:1799-1803`, `:1808-1824`, `:1830-1834`; `src/apprt/win32/Window.zig:18910-18916` (`chromeIdleTrimTick`, was `:18895-18901`), `:25912` (its call, was `:25893`), `:8035-8042` | `chrome_comp.zig` unchanged; Window lines moved (+15, +18, and one more at the call) | i: churn, not retained memory; unmeasured | T4187 (`todo`, P3): new Window lines |
| PA-M28 | **Still open** (V that the processes stand; I for the size) | `src/apprt/win32/sbs_launcher_main.zig:59-67`, `:118-131`, `:140`; `src/remote/agent/holder_image.zig:110-121`, `:175-227`; `src/remote/agent/pty_holder_child.zig:955`; `src/apprt/win32/LocalAgent.zig:1143` | files unchanged | i: ~1 MB per launcher, two per installed app; the agent image's pages once more per machine | T4190 (`todo`, P3) |
| PA-M29 | **Still open** (V) | `src/remote/agent/server.zig:889-911` (`enqueueOwned`), `:925-929`, `:1897`, `:1850`, `:2864`, `:2704` | file unchanged. Filed by audit-8 as T4200 | i: with a wedged subscribed viewer, a few hundred bytes a second (tens of MB a day) plus one grid snapshot per ATTACH; nothing on the default path | T4200 (`todo`, P3; = PA-I14 rest) |

Twelve fixed (none new this round), one fixed but incomplete (M09), sixteen
still open (the fifteen of audit-8 plus its new id, M29), none changed in
size, none wrong.

## Fix-commit review

| Commit | Task | Verdict |
|---|---|---|
| 24a791aeae | T3055 (PA-V23) | **Returns memory, complete; one small standing string.** `onNavigationCompleted` calls `pruneFrames` (`ViewerPane.zig:3566`) before the success check, so a failed load prunes too. `pruneFrames` (`:2839-2848`) releases every frame whose `IsDestroyed` answers true; a call that fails counts as destroyed (`webview2_frame_iface.zig:156-160`), so a dead frame cannot be kept by an error. Frames the new document created before the event are alive and are kept. Was: one COM reference per iframe of every page left, held until the next iframe was adopted or the pane closed. A page that drops iframes by script with no navigation still waits for the next adopt; unchanged, and a reference each. The assets directory is now one heap string on the `Host` for the process (`webview2.zig:500`), freed in `Host.deinit` (`:531-535`); each pane still dupes its own copy and frees it at `ViewerPane.zig:1265` |
| f430c25f6c | T3048 (PA-V16) | **Removes a transient, clean.** The deep copy of the file list on every two-second refresh (one `Entry` array plus one or two path strings per file, made and freed on the GUI thread) is gone; `complete` compares the two lists while it holds both (`ViewerDiffProbe.zig:570`). The new `CountIndex` is a hash map built and freed inside one worker run (`:759-760`); its keys borrow from `counts_bytes`, which outlives it in the same scope. A `getOrPut` failure stops the build and the rows past it get no counts; nothing leaks |
| beccd4da37 | T3050 (PA-V18) | Clean. Two fields (a 64-bit hash, a flag). `snapStreamHash` (`ViewerPane.zig:5168-5177`) reads the stream's own HGLOBAL in place: `GetHGlobalFromStream` hands back the stream's handle, not a copy, and the lock is paired by `defer`. The skip path returns through the existing `defer` that releases the stream (`:5085`). Saves a decoded DIB allocate-and-free per unchanged capture. Its meeting with PA-M16 is in that row |
| c2beef6fe8 | T3054 (PA-V22) | Clean, and smaller. A viewer that is never searched no longer owns the find card's two windows, two fonts and brush. Once built (`ViewerPane.zig:7021-7032`) the card lives to pane teardown (`:1197-1199`), as it always did. `chrome_alloc` is a copy of the allocator handle, not an allocation |
| 1df5854c1e | T3049 (PA-V17) | Clean. One `?i64` on the gate. No timer for a hidden or failed pane; `fail` kills it (`ViewerPane.zig:8141`) |
| 4c62a0cea3 | T3053 (PA-V21) | Clean. A 64-byte label key and a width on the find card, one counter on the contents card. No new buffer |
| 81aaf7dddc | T3056 (PA-V24) | **Correct, bounded, and the one new retained buffer of the round: PA-M30.** The renderer and both its arenas are freed with the window that owns it (`whats_new_notes.zig:148-154`; `WhatsNewWindow.zig:311`; `WhatsNewNotesView.zig:111`, `:125`). A recorded link copies its URL out of the cache, so a clear mid-paint cannot leave a dangling one |
| 2288f9c7c5 | T3065 (PA-C11) | Clean, and less churn: an unchanged drag selection no longer tracks two pins and untracks two per mouse event (`Screen.zig:2428-2432`). A tracked selection still takes the ownership path, so no pin is stranded |
| f92d7eb517 | T3066 (PA-C12) | No allocation, no handle. Locks only |
| ff322a6524 | T3067 (PA-C13/C14) | No new retained state. The shaper's `codepoints` list and `hb_buf` are the ones it had; the buffer is now filled in `shape` instead of per cell. Lock changes only |
| dd563c6ac6 | T4153 | One process-wide `?bool`. Nothing retained |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M30 | P3 | The What's New layout cache (T3056) keeps every width's layouts through a live resize, up to 4,096, and keeps the arena's peak until the window closes |

Nothing found this round is a default-path leak or a P0/P1/P2 cost. The
other standing objects this round's commits add (the host's cached assets
path, the find card's label key) are sized in the review table and not
filed.

### PA-M30: the What's New wrap cache holds dead widths and its peak (P3)

- **Where (V):** `src/apprt/win32/whats_new_notes.zig:100-101` (`wraps`,
  `wrap_arena`), `:130` (`wrap_cap = 4096`), `:418-452` (`wrapped`: the key
  includes the wrap width; the only eviction is the whole-cache clear at
  `:445`), `:168-171` (`clearWraps`: `clearRetainingCapacity` and an arena
  reset with `.retain_capacity`), `:456-545` (`layoutWrapped`: per layout, a
  copy of the source, one `WrapRun` per word and per space, each with its own
  UTF-16 text and, for a link, its own copy of the URL, all in `wrap_arena`;
  the run list is grown inside the same arena, so each growth strands the
  smaller copy). Hosts: `WhatsNewWindow.zig:258` (a resizable
  `WS_OVERLAPPEDWINDOW`), `:452`, `:476`; `WhatsNewNotesView.zig:231`, `:264`.
- **Mechanism:** every paint lays out the whole document, and the cache key
  includes the width. A live resize therefore mints a full set of layouts per
  distinct width, and the sets for the widths already passed are dead but
  kept until the count reaches 4,096, when everything is dropped and the
  current width is laid out again. The reset keeps the arena's capacity, so
  the peak is held for as long as the window is open. A width-keyed cache
  only ever needs the current width's set.
- **Cost (computed from the struct sizes, per-note figures inferred;
  unmeasured):** a `WrapRun` is about 64 bytes; a 100-character note is
  about 35 runs, so about 2.5 KB a layout with its text, before the stranded
  list growths (up to about twice that). At the cap: roughly 10-20 MB,
  reached only by dragging the window through enough widths (4,096 divided by
  the few hundred notes of the bundled history is about a dozen widths), and
  kept until the window closes. Opened once and never resized: one set, well
  under 1 MB. Nothing when the window is closed.
- **Trigger:** resizing the What's New window (or the update dialog's notes
  view) by its edge.
- **Fix in brief:** clear the cache when the width changes (keep one
  width's set), or key the map by text and store the width in the entry so a
  new width replaces in place; reset the arena with `.free_all` when a clear
  drops more than a set's worth.
- **Risk:** low; the cache is rebuilt in one paint.
- **Introduced by:** 81aaf7dddc (T3056).
- **Cross-area:** area V owns PA-V24; this is its remainder.
- **Confidence:** high for the code path; medium for the size (the per-note
  token count is an estimate).

## Checked and found clean

- Every commit in the range: see the review table.
- The hero-snapshot hash against every path that frees or replaces the DIB
  (`ViewerPane.zig:5134-5136`, `:5227-5229`, `deinitHeroSnap`): the skip at
  `:5101` also requires `snap_dib != null`, so a stale hash can never stand
  in for a picture that is gone.
- The diff probe's `listing_changed` is a flag, set only on the path that
  swaps the lists.
- No new thread spawn, DIB, page-allocator buffer or window class in the
  range outside test code (the diff was searched for each).

**Not covered:** anything that needs a run - PA-M26's on-screen half, the
sizes of PA-M27, PA-M28, PA-M29 and PA-M30, and the test that would tie
PA-M25 to T4179; the new test bodies beyond their leak-relevant assertions;
`src/apprt/gtk` beyond the one hunk in `ViewerDiff.zig`, and the Mac and
Linux paths of shared files; the cited lines of byte-identical files were
not read a second time (see Method).

## Summary

| Fixed (all rounds) | Incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 12 (M01, M02, M03, M04, M05, M06, M07, M08, M10, M11, M12, M19) | 1 (M09) | 16 (M13, M14, M15, M16, M17, M18, M20, M21, M22, M23, M24, M25, M26, M27, M28, M29) | 0 | 0 | 1 (M30) |

PA-M10 and PA-M11 (`src/renderer/cell.zig:91-191`;
`src/font/WindowsFontIndex.zig:118-141`, `:179`, `src/font/discovery.zig:917-934`)
are fixed as audit-7 read them; their files are unchanged and are listed
here rather than in the table above.

- **Open P0 in area M:** none.
- **Open P1 in area M:** none.
- **Open P2:** M13 (T3096), M14 (T3097), M15 (T3098), M16 (T3145), M20
  (T3310), M21 (T3244), M22 (T3869), M24 (T4124), M25 (T4132), M26 (T4126).
- **Open P3:** M09's remainder (T4185, T4191), M17 (T3150), M18 (T3308), M23
  (T3864), M27 (T4187), M28 (T4190), M29 (T4200), and the new M30.
- **Verdict changed since audit-8:** none.
- **Fix commits that brought a regression:** none. 81aaf7dddc brought the
  bounded cache filed as PA-M30.
- **Memory returned by other areas' fixes this round:** the COM references
  on a left page's iframes (T3055); the per-refresh copy of a live diff's
  file list (T3048); the find card's windows, fonts and brush for every
  viewer never searched (T3054); a decoded thumbnail's allocate-and-free per
  unchanged hero capture (T3050).

Suggested filing:

- **PA-M30** -> new task, P3, seat win, follow-up of T3056; shared with area
  V as PA-V24's remainder
- **T3145** (PA-M16) -> new lines (`ViewerPane.zig:5218-5236`, `:5073-5149`),
  and note T3050's skip branch
- **T3310** (PA-M20), **T3308** (PA-M18), **T3869** (PA-M22), **T4187**
  (PA-M27) -> new line numbers only
- **T4132** (PA-M25) -> still the first test for T4179; neither moved
