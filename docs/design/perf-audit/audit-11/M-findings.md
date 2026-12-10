# Audit-11, area M: memory and leaks (T4238)

- **Area:** M, memory and leaks (whole app and agent, Windows build)
- **Date:** 2026-12-10
- **Audit: audit-11, a re-audit of `../audit-10/M-findings.md`** (PA-M01..PA-M32)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107). `src/` at HEAD
  d7f785e597 is identical (`git diff --stat 8d6825ed75 HEAD -- src/` is empty)
- **Input:** `../audit-10/M-findings.md`, `../audit-10.md`, `../README.md`,
  the task file of every PA-M id, and the task files of this range's fixes
  (T3112, T3115, T3117, T3120, T3122, T3123, T3124, T3129, T3141, T3142,
  T3144, T3145, T3146, T3147, T3148, T3149, T4240)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 files, +2,528/-276).
2. The whole `src/` diff (4,066 lines) was read, every hunk outside the test
   bodies line by line, and the test bodies of the memory fixes as well.
   Memory is every commit's subject in part, so no file was skipped as
   another area's.
3. Around each fix the code was read at HEAD, not only the hunks:
   `ViewerPane.zig:5131-5215` (the capture completion), `:5292-5309`
   (`releaseSnapshot`), `:1150-1217` (`releaseWebView`), `:1500-1612`
   (`setVisible`, `applySleep`), `:5575-5650` (`startWhenShown`, `start`),
   `:7486-7640` (the process-failure paths); `webview2.zig:470-720` (the
   environment host); `Surface.zig:3060-3110`, `:3243-3315` (the terminal
   snapshot buffer); `Window.zig:9107-9155`, `:14485-14500` (the hero
   heartbeat and the snapshot release); `generic.zig:1565-1665` (the frame
   release); `WindowsFontIndex.zig:110-130`, `:190-340`, `:384-470`.
4. For each PA id: its task file's front matter. For every id that is not
   closed, at least one cited line was re-read at HEAD; the table says where.
5. New findings from code changed since 2c97a82107, plus what a fix left.

Confidence markers: **V** = read and traced at HEAD; **I** = inferred from
documented platform behavior or from a figure quoted from a task file, on top
of code that was read.

## What moved since audit-10

| File | Change | Commit (task) |
|---|---|---|
| `src/apprt/win32/ViewerPane.zig` | a capture in flight at `releaseSnapshot` is disowned and dropped when it lands | 08a996b4ac (T3145, PA-M16) |
| `src/apprt/win32/chrome_comp.zig`, `PaneDesk.zig` | `FlatDesk.shadow` goes through a shared `fitList`; comment only in `PaneDesk` | 108c4a51cc (T3124) |
| `src/renderer/opengl/Target.zig`, `generic.zig` | a released frame's 1x1 placeholder is no longer rounded up to 256x256; the release log reads real storage | e2ced74c0c (T3142) |
| `src/renderer/Thread.zig`, `generic.zig` | the unchanged-frame safety bound is 30 s while frames are released | b48554a625 (T3112) |
| `src/renderer/generic.zig` | the first two frames after a release are timed and logged | 258f9f9123 (T3141) |
| `src/apprt/win32/Surface.zig`, `hero_snap_schedule.zig` | hero mode keeps each terminal tile's landing buffer between captures | a32359b6ee (T3144) |
| `src/apprt/win32/App.zig`, `display_state.zig` (new), `Window.zig` | a display that is off hides every window, like a locked session | 3f7c806510 (T4240) |
| `src/apprt/win32/activity_pool.zig` (new), `activity_dial.zig`, `activity_machines.zig`, `activity_probe_conn.zig` | the Activity Monitor's network workers run on parked threads | 36e677db95 (T3122) |
| `src/remote/relay_signin.zig`, `relay_suspend.zig` | the relay account path is freed after use (five sites) | 11447bc536 (T3129) |
| `src/font/WindowsFontIndex.zig`, `discovery.zig`, `App.zig` | index builds run only on their own thread; snapshots are reference-counted; queries probe instead of waiting | f77bdb51a5 (T3149) |
| `src/apprt/win32/ViewerPane.zig`, `viewer_process.zig`, `webview2.zig`, `webview2_iface.zig` | a dead browser process is rebuilt in place (T3115); a hidden pane's dead renderer is reloaded on show (T3146); an unresponsive page is waited on, then its renderer ended (T3147) | 803b9d058e, 7a3f460c4f, a7226b4433 |
| `src/apprt/win32/ViewerDiffProbe.zig` | a second worker slot for one file's patch | 9fde6978c3 (T3114) |
| `src/apprt/win32/tab_title_width.zig` (new), `Window.zig` | a per-tab cache of measured title widths | 0453ad6de3 (T3117) |
| `src/remote/agent/server.zig` | a catch-up frames one 64 KiB piece per store-lock hold | f32252a8e9 (T3148) |
| `Window.zig`, `caption_layout.zig`, `resize_burst.zig` | narrower chrome invalidation (T3143); the first drag step's guard span (T4229) | cb15a776e1, c079004423 |

No code change: T3120 (measurement: no per-cycle object growth), T3123 (a
baseline phase), T3119, T3116, T3118.

Unchanged since audit-10 (no diff in the range): `src/renderer/OpenGL.zig`,
`gl_comp_present.zig`, `gl_window_presenter.zig`, `cell.zig`, `message.zig`,
`storage_trim.zig`, `opengl/buffer.zig`, `src/font/Atlas.zig`,
`SharedGrid.zig`, `src/terminal/*`, `src/apprt/ipc/*`,
`src/remote/agent/main.zig`, `holder_image.zig`, `pty_holder_child.zig`,
`src/apprt/win32/LocalAgent.zig`, `layout_writer.zig`, `session_layout.zig`,
`viewer_toc_comp.zig`, `viewer_toc_place.zig`, `sbs_launcher_main.zig`,
`strip_uia_provider.zig`, `whats_new_notes.zig`, `WindowPresenter.zig`.

Line carry for the cited files that did change:

- `Window.zig`: +9 from `:961` (so `strip_uia_root` `:1273` is `:1282`,
  `surrenderWindow` `:8114` is `:8123`, `releaseIdleSnapshots` `:14482` is
  `:14491`, `chromeIdleTrimTick` `:18910` is `:18919`); +50 from about
  `:23230` (`closeNow` `:25430` is `:25480`, the `WM_GETOBJECT` arm `:25886`
  is `:25936`); +52 from `:26181` (the detach `:26259` is `:26311`).
- `src/apprt/win32/Surface.zig`: +5 from `:714`, growing to +12 by `:3300`
  (`releaseSnapshot` `:3276-3296` is `:3287-3308`).
- `ViewerPane.zig`: +39 by `:870` (`glass_buf`), +73 by `:5292`
  (`releaseSnapshot`), +259 by `:8539` (`glassPixels`).
- `PaneDesk.zig`: +1 from `:338`.
- `chrome_comp.zig`: -22 from `:536` to `:633`, +3 from `:655`, +6 from `:689`.
- `App.zig`: +38 by `:3468` (the persistence-off branch was `:3430`).
- `src/renderer/generic.zig`: +3 from `:256`, +23 from `:1464`, +47 from
  `:2385` (the early return `:1577-1583` is `:1600-1606`; `trimAtlases`
  `:2035` is `:2058`).
- `src/renderer/Thread.zig`: +1 from `:147` (`:954-957` is `:955-958`).
- `src/remote/agent/server.zig`: +16 after `:2797`; every PA-M cite but one
  is above it (`:2864` is `:2880`).

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred. "Re-read" marks
lines read at HEAD this round.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | fixed, as audit-10 | `Surface.zig:3287-3308` (re-read); `Window.zig:14491-14500` (re-read), called at `:14530`, `:9109`, `:9897` | T3144 added one line to the release (`snap_repeating = false`, `:3300`); see the commit review | - | T3001 stays done |
| PA-M02 | fixed, as audit-10; **its missed sibling closed this round** by 108c4a51cc, T3124 | `PaneDesk.zig:342-354` (re-read); `chrome_comp.zig:640-656` (`fitList`, re-read), `:692` | `FlatDesk.shadow` was grow-only for the window's life; it now reallocates down like the `Overlay` buffers. T3124's own audit found no other `page_allocator` buffer that shrinks in place | q (T3124): ~31 MB at 4K after a maximize and restore in the flat pane style | T3002 stays done; T3124 done |
| PA-M03 | fixed, as audit-10 | `terminal/PageList.zig:40`, `:84-87` | files unchanged | - | T3003 stays done |
| PA-M04 | fixed on Windows, as audit-10 | `terminal/PageList.zig:53`, `:3509-3520` | file unchanged | - | T3004 stays done. Mac half T3013 still `todo` |
| PA-M05 | fixed, as audit-10; **wider this round** | `scripts/perf-baseline.ps1:122` (`-SettledCycles`, re-read) | T3120 breaks the settled growth down by object type and found none per cycle; T3123 adds an `anim` phase (hero, fold, drag) with a GDI-object delta. Scripts were not re-read beyond the parameter | - | T3005 stays done; T3120, T3123 done |
| PA-M06 | fixed, as audit-10 | `apprt/ipc/screen_tail.zig:43-62` | files unchanged | - | T3006 stays done |
| PA-M07 | fixed, as audit-10 | `App.zig`, lines moved (+38 or more) | not re-read | - | T3007 stays done |
| PA-M08 | fixed, as audit-10 | `os/thread_stack.zig:34-37`; `WindowsFontIndex.zig:298` (re-read) | the one shipped `std.Thread.spawn` added in the range names `thread_stack.config`; the three Activity Monitor spawns became pool jobs whose threads take the same config | - | T3008, T3075 stay done |
| PA-M09 | fixed-incomplete, as audit-10 | `renderer/Thread.zig:300-303` (re-read); `renderer/message.zig:131-143` (re-read) | `Message.deinit` still has arms for `change_config` and `pane_backdrop` only | i: one search-result arena per pane closed with one still queued; rare | T4185, T4191 still `todo` (P3) |
| PA-M10 | fixed, as audit-7 | `renderer/cell.zig:91-191` | file unchanged | - | - |
| PA-M11 | fixed, as audit-7; re-read after T3149 | `font/WindowsFontIndex.zig:110-127`, `:274-294`, `:308-327` (all re-read) | still one snapshot. It is now reference-counted: a query holds it outside the mutex, the build thread swaps and drops the old one, and the last release frees it. See the commit review | c: one extra path set per snapshot, tens of KB | - |
| PA-M12 | fixed, as audit-10 | `Window.zig`, lines moved (+9, +50) | not re-read | - | T3012 stays done |
| PA-M13 | fixed-incomplete, as audit-10; **one more way into the remainder** | `renderer/generic.zig:1600-1606` (the early return, re-read), `:1650`; `App.zig:1668-1684`, `Window.zig:5386-5393` (re-read) | see below | c (remainder): 2 x w x h x 4 per pane that was idle 3 s before it was hidden: ~10 MB at 1400x900, ~66 MB full-window at 4K | T4221 still `todo` (P2): add the display-off case to its test |
| PA-M14 | wrong, as audit-10 (measured, T3097) | `renderer/gl_comp_present.zig` | file unchanged | q: nothing held | no action |
| PA-M15 | fixed, as audit-10 | `renderer/opengl/buffer.zig:88-95`; `storage_trim.zig:75-96` | files unchanged | - | T3098 stays done |
| PA-M16 | **fixed** by 08a996b4ac, T3145 (V) | `ViewerPane.zig:5300` (the disown), `:5152-5157` (the drop), `:5280-5284`, `:4976`, `:5006`, `:5044` (all re-read) | see below | q (the fix's own comment): 5 MB at 1400x900, 33 MB at 4K per viewer this happened to | T3145 done |
| PA-M17 | still open | `PaneDesk.zig:3110` (re-read), `:2978`, `:342-354` | code unchanged (+1) | i: one allocation and free of under 1.5 MB on some focus changes at 4K | T3150 `todo` |
| PA-M18 | still open, expected cost none | `viewer_toc_comp.zig:170-185` (re-read: `Commit` at `:176`, releases after) | file unchanged | i: probably none | T3308 `todo` |
| PA-M19 | fixed, as audit-10 | `chrome_comp.zig`, lines moved (+6) | not re-read | - | T3309 stays done |
| PA-M20 | still open, lines moved | `ViewerPane.zig:870` (the field), `:8539-8546` (`glassPixels`, re-read: grows to `n + n / 4`, never shrinks), `:8548-8551`, released at `:1125`, `:4840`, `:5296` | code unchanged | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310 `todo`: new lines |
| PA-M21 | still open | `remote/agent/main.zig:172`, `:189` (re-read) | file unchanged | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244 `todo` |
| PA-M22 | still open, lines moved | `Window.zig:1282` (the field), `:25936-25938` (made on the first `WM_GETOBJECT`), `:26311-26314` (its only release), `:8123-8180` (`surrenderWindow`: clears `GWLP_USERDATA` at `:8169`, never touches `strip_uia_root`) (all re-read) | `strip_uia_root` still appears at those four places and nowhere else | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869 `todo`: new lines |
| PA-M23 | still open | `renderer/gl_comp_present.zig:430-438` (re-read) | file unchanged | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open | T3864 `todo` |
| PA-M24 | still open | `renderer/OpenGL.zig:119-129`, `:2270-2281`, `:2406-2412` (re-read); `Surface.zig:3287-3308` | `OpenGL.zig` unchanged; the Surface release still touches neither GL object | c: 2 x w x h x 4 per terminal pane that has been in one glide: ~10 MB at 1400x900, ~66 MB at 4K | T4124 `todo`: new Surface lines |
| PA-M25 | still open | `PaneDesk.zig:527-532` (re-read), `:1314-1315` | code unchanged (+1). T4179 still `todo` | i: about 10 MB per window once a lit card has been the whole desk | T4132 `todo` |
| PA-M26 | still open, lines moved | `Window.zig:8123-8180` (`parkPaneHidden` at `:8163`, `releaseWindowBound` at `:8166`), `:8093-8101`, `:2964-2980` (re-read); `Surface.zig:2403-2412` | code unchanged | as audit-6 | T4126 `todo`: new lines |
| PA-M27 | still open, lines moved | `chrome_comp.zig:1794` (every commit re-arms), `:1805-1809`, `:1814-1830`, `:1836-1840` (re-read); `Window.zig:18919-18925` (re-read) | code unchanged (+6, +9) | i: churn, not retained memory; unmeasured | T4187 `todo` |
| PA-M28 | still open | `sbs_launcher_main.zig:140` (re-read); `remote/agent/holder_image.zig:110-121` (re-read) | files unchanged | i: ~1 MB per launcher, two per installed app | T4190 `todo` |
| PA-M29 | still open | `remote/agent/server.zig:889-911` (re-read: `enqueueOwned` appends with no room check) | unchanged before `:2797`. T3148 bounds a catch-up's lock hold, not the control lane | i: with a wedged subscribed viewer, a few hundred bytes a second plus one grid snapshot per ATTACH | T4200 `todo` |
| PA-M30 | still open | `whats_new_notes.zig:100-101`, `:168-171` (re-read) | file unchanged | c: roughly 10-20 MB after a live resize through about a dozen widths, until the window closes | T4214 `todo` |
| PA-M31 | still open, lines moved | `renderer/generic.zig:2058` (the only caller, re-read); `renderer/Thread.zig:955-958` (re-read) | `trimAtlases` still has one caller, inside `updateFrame`. T4240 adds a state in which no pane builds a frame for hours (display off) | c: grayscale 4-16 MB, color 16-64 MB per grid, until the next frame | **T4234** `todo` (P3, filed as PA-R38 = PA-M31): new lines |
| PA-M32 | still open, lines moved | `layout_writer.zig:94` (re-read: `.{ .stack_size = 256 * 1024 }`); `App.zig:3468-3473` (re-read) | code unchanged | c: 192 KB of extra commit; with persistence off, one allocation, one wake and one failed delete per layout sync | **T4232** `todo` (P3, filed as PA-W34 = PA-I35 = PA-M32) |

Fourteen fixed and complete over all rounds (one moved this round: M16), two
fixed-incomplete (M09, M13), fifteen still open, none changed in size, one
wrong (M14, carried).

### PA-M16: fixed

- **Was:** `releaseSnapshot` returned early while a capture was in flight, and
  the capture then installed its picture in `snap_dib`, where nothing freed it
  until the next release or the pane closing.
- **Now (V):** the release frees the held picture and marks the in-flight
  capture disowned:

  ```zig
  if (self.snap_in_flight_since_ms != null) self.snap_release_pending = true;
  if (self.snap_dib) |dib| _ = w32.DeleteObject(dib);
  ```

  (`ViewerPane.zig:5300-5301`). The completion drops a disowned landing before
  it decodes anything (`:5152-5157`), and the deferred `releaseSnapStream`
  (`:5143`) still frees the PNG stream on that path.
- **Every way back in clears the mark:** `heroSnapRequest` (`:4976`, before
  the schedule can decline), `glideSnapRequest` (`:5006`), `exactSnapRequest`
  (`:5044`). An opening card's retry starts from inside the completion, after
  the drop check, so it cannot race it.
- **A capture that never lands** leaves the mark set and holds nothing; the
  next ask clears it.
- **Complete.** A GDI-object count in the new `anim` baseline phase (T3123)
  is the standing check that a release still gives the DIB back.

### PA-M13: the remainder is unchanged, and a sleeping display now reaches it

- **The remainder (V), as audit-10:**

  ```zig
  if (self.frames_released) {
      // The frames went idle first and kept the picture.
      if (comptime outlives) {
          if (reason == .hidden) self.api.purgePresented();
      }
      return;
  }
  ```

  (`generic.zig:1600-1606`). A pane whose 3 s idle release already ran skips
  `hiddenTargetsReleased(true)` (`:1650`) when it is hidden later, so its swap
  chain keeps both buffers and its presenter both slots.
- **New this round (V):** T4240 hides every window when the display turns
  off (`App.onDisplayState` `:1668-1678` -> `pollVisibility` ->
  `Window.applyOcclusion` `:5386-5393` -> `setActiveTabVisible(false)`). A
  display goes to sleep after minutes without input, so nearly every pane it
  hides went idle first and takes the early return. The fix does what it was
  for (no presents into a dark display); the memory half of "hidden" simply
  does not happen for those panes. Not a regression: before T4240 they kept
  the same memory and drew as well.
- **Smaller by T3142 (V):** what a released frame keeps is a true 1x1 now
  (`Target.zig:40`), where the grow bucket made it 256x256. q (the fix's
  comment): 256 KB per released pane.
- **Task:** T4221 stays P2. Its fix (run the hidden half when a hide finds
  the frames already released) covers the display-off case with no extra
  code; its test should include it.

## Review of the commits that touched the area

| Commit | Task | Verdict |
|---|---|---|
| 08a996b4ac | T3145 | **Complete.** See PA-M16 |
| 108c4a51cc | T3124 | **Complete for what it found.** `FlatDesk.ensure` calls the shared `fitList` (`chrome_comp.zig:692`), which reallocates instead of shrinking in place once slack passes both 2x and 64K pixels (`:640-656`). The task's list of remaining `page_allocator` lists (`pane_elevation` scratch, `PaneDesk` scratch, `Scrollbar.pixels`, `BannerOverlay.card_thin`) are grow-only by design and were named in audit-1; `PaneDesk`'s are PA-M25 |
| e2ced74c0c | T3142 | **Clean.** `capacityFor` returns 1 for a need of 1 or 0; `storageBytes` reads the real storage so the release log and `frameMemory` stop under-reporting (`generic.zig:1433-1436`). The release still goes through `FrameState.resize`, which makes a new target, so the old storage is freed and not kept by `resizeInPlace` |
| b48554a625 | T3112 | **Clean for memory, and it helps:** a pane whose only output is title changes no longer redraws 500 ms after each idle release, so it stays released. `presentRedrawsReleased` takes the draw mutex once per unchanged, unforced frame decision (`generic.zig:1460-1464`); area R's to price. T4239 (the same pane never reaching the idle release at all) is still `todo` |
| 258f9f9123 | T3141 | Two clock reads and one log line on the two frames after a release. Nothing retained |
| a32359b6ee | T3144 | **Correct; a small buffer now stays where it used to be freed.** `snap_repeating` is set by `heroSnapTick` (`Surface.zig:3104`) and cleared only by `releaseSnapshot` (`:3300`). While it is set the landing buffer survives each publish (`:3276-3277`). c: thumbnail width x height x 4 per terminal pane (about 100 KB at 220x110, under 1 MB at 4K scale) for as long as the tab is in hero mode, including while the window is minimized or covered (`Window.zig:9116-9121` returns without releasing) and while the tab sits in the background. A glide that starts while the flag is set keeps its pane-sized buffer until the glide lands and `releaseIdleSnapshots` runs (`Window.zig:14530`); bounded by the glide. Not filed |
| 3f7c806510 | T4240 | **Clean.** One process-wide registration handle, unregistered in `terminate` (`App.zig:3152`). See PA-M13 and PA-M31 for what a hidden-for-hours state exposes |
| 36e677db95 | T3122 | **Correct.** Up to 8 parked threads for the life of the process (`activity_pool.zig:23`; 64 KB of stack commit each), replacing an unbounded ~64 KB per request stranded in the NVIDIA driver (q, T2644). Reviewed in full by area I |
| 11447bc536 | T3129 | **Complete.** All five `accountPath` callers free the path. The Debug leak checker's one report at quit is gone (q, T3129) |
| f77bdb51a5 | T3149 | **No leak found.** Ownership traced: `candidates` dupes each path and frees them on every error and on a superseded probe (`:198-201`, `:221-224`); the snapshot hold is released per loop pass (`:206`); `buildMain` drops the old snapshot under the mutex (`:319-320`); `deinit` waits out a running build. New retained memory: `Snapshot.files`, one path key per font file in the snapshot's arena (c: tens of KB). Transient: a query made before the first snapshot, or against a stale one, opens its own FreeType library and font files (`:384-436`); area C's to price. A rebuild is a fresh detached thread each time (`:298`), so by T2644's rule each font install strands ~64 KB in the driver; a font install is rare and this is not filed. If a build fails (out of memory), `building` clears with no snapshot installed and every later query starts another thread; not filed |
| 803b9d058e | T3115 | **Works as described; one memory cost, PA-M33.** `Host.begin` frees the old runtime probe before storing the new one (`webview2.zig:609`), `forgetDead` releases the dead environment once per generation (`:695-702`), and `restartBrowser` goes through `releaseWebView`, which closes the controller and releases every handler (`ViewerPane.zig:1150-1217`) |
| 7a3f460c4f | T3146 | **Complete for a dead renderer.** A hidden pane owes the reload (`ViewerPane.zig:7495`) and pays it once in `setVisible` (`:1522`); a load by any other road clears the debt (`:3626`). It does not cover a dead browser: PA-M33 |
| a7226b4433 | T3147 | **Clean.** One timer id, one `ExecuteScript` handler that holds a `Pending` reference and gives it back through `releasePendingToken`. The grace timer is not killed when the page answers, so it fires once more and does nothing (`HangWatch.due` reads false) |
| 9fde6978c3 | T3114 | **Clean.** `want_patch` is an owned path now; it is freed on replace (`requestPatch`), on re-issue (`drainDeferred`) and in `deinit`. Each slot's job is destroyed in `shutdown`. One more pooled worker per diff pane while a patch is out |
| 0453ad6de3 | T3117 | A fixed array in `Window` (`:726`): 64 entries of about 40 bytes. No allocation |
| f32252a8e9 | T3148 | One allocation of at most 64 KiB per lock hold, where a pass made up to 64. Area I reviewed it in full (PA-I36, PA-I37) |
| cb15a776e1, c079004423 | T3143, T4229 | No allocation, no handle |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M33 | P3 | When the WebView2 browser process exits, every viewer pane rebuilds its web view at once, hidden ones included, which undoes T3036 and T3146 for panes nobody can see |

### PA-M33: a dead browser process restarts hidden viewers straight away (P3)

- **Where (V):** `src/apprt/win32/ViewerPane.zig:7614-7636` (`restartBrowser`),
  `:7505` (its only caller), `:5624-5658` (`start`), `:5587-5597`
  (`startWhenShown`), `:7495-7498` (the dead-renderer path it should match).
- **Code relied on:**

  ```zig
  self.releaseWebView(alloc);
  self.forgetDeadEnvironment();
  self.state = .idle;
  self.page_loaded = false;
  self.failure = null;
  self.browser_restarts +|= 1;
  self.start(alloc, host);
  ```

  (`:7630-7636`), against the dead-renderer arm of the same switch:

  ```zig
  if (!self.process_reload_gate.failed(self.visible or self.render_hidden)) {
      log.info("viewer pane {s}: dead renderer reload deferred until shown (T3146)", .{self.paneId()});
      return;
  }
  ```

  (`:7495-7498`). `restartBrowser` reads neither `visible` nor
  `render_hidden`; its one guard is `if (self.state != .ready) return;`
  (`:7615`).
- **Mechanism:** the browser process is shared by every viewer pane
  (`webview2.zig:470-477`), and WebView2 reports its exit to each of them.
  Each pane in state `.ready` then calls `start`, which asks the host for a
  new environment and creates a controller, a renderer process and a page
  load. That includes panes on background tabs, in minimized windows and in
  parked workspaces. T3036 exists so that a pane nobody can see has no
  renderer (`startWhenShown`: "one that is never shown never starts at all"),
  and T3146, landed the same day, exists so that a hidden pane whose renderer
  was killed does not get a new one until shown. A browser exit is the larger
  version of the same event and takes the old shape. A pane still waiting on
  its deferred first start is not affected: its state is `.idle`.
- **Not traced:** whether the rebuilt page of a hidden pane is put back to
  sleep. `restartBrowser` does not touch `sleep_gate`, and `applySleep` runs
  from `setVisible` only (`:1515`); a later `wakeForWork` re-arms the suspend
  timer (`:1664-1669`). The new web view may therefore sit awake at the
  normal memory target until the next hide. Unverified.
- **Cost (inferred; unmeasured):** one renderer and one page load per hidden
  viewer pane, at the moment memory is most likely short (the common cause of
  a browser exit is the system killing it). q (T3036, an estimate): "one
  renderer (50-150 MB) and a full page load per never-shown viewer"; T3035
  measured far less for small pages. The loads all start in one GUI-thread
  message burst.
- **Trigger:** the WebView2 browser process exits (crash, memory pressure,
  Task Manager) while viewer panes exist on tabs that are not showing. Rare.
- **Fix in brief:** in `restartBrowser`, when `!(self.visible or
  self.render_hidden)`: release the web view and forget the environment as
  now, set `state = .idle`, and set `deferred_start = .{ .alloc = alloc,
  .host = host }` instead of calling `start`. `setVisible(true)` already pays
  a deferred start (`:1518`, `payDeferredStart`) and already treats it as the
  file catch-up (`:1534-1536`).
- **Risk:** low. The restart budget is spent when the death is reported, as
  now. `rehost_url` must survive until the deferred start, which it does (it
  is consumed by the first navigation, `:2280`). The live test (two visible
  panes) is unaffected; a third, hidden pane would be the new case.
- **Same shape, older:** `rehost` (`:7737-7766`, T4099) also restarts hidden
  panes at once when a screen reader starts or stops. Rarer still; fold it
  into the same task.
- **Introduced by:** 803b9d058e (T3115). Before it, a dead browser left an
  error card and no process at all.
- **Cross-area:** area V (viewers) may report the same lines.
- **Confidence:** high for the code path; low for how often it is hit.

## Measured this round and not attributed (no id)

T3123's new `anim` baseline phase (hero mode on and off, a fold and unfold, a
drag ghost) records, quoted from its task file, Debug build, display lit,
three runs: private bytes +56.9 / +56.9 / +57.5 MB after the warm-up round
and +9 GDI objects, then about 0.16 MB per further round. So nothing grows
per animation, but the first use of the three animations leaves about 57 MB
(Debug) that later rounds do not give back. This audit did not attribute it.
Candidates already on the list: PA-M24 (GPU, so not in private bytes), PA-M25
and T4179 (about 10 MB of glow layers and spare buffers per window), the
high-water `PaneDesk` scratch buffers, and the Debug allocator's own
bookkeeping. A release-build run of the phase with `regions` on would say how
much is real; suggested as a note on T4179, not a new task.

## Checked and found clean

- Every commit in the range: see the review table.
- No shipped `std.Thread.spawn(.{}` was added (the diff's `+` lines were
  searched; the one new spawn is `WindowsFontIndex.zig:298`).
- No new DIB, window class or `page_allocator` buffer outside test code; the
  one new `page_allocator` use is `chrome_comp.fitList` (`:640`), which
  replaces `Overlay.fit`.
- `ViewerPane.releaseSnapshot` against the three requesters and the
  completion: see PA-M16.
- The font index's reference count: every `acquire` (`:274-281`) is paired
  with a `release` by the `defer` at `:206`; `dropLocked` is the only free.
- `webview2.Host` across a second environment: the old runtime answer, the
  dead environment and the completed handler are each released once.
- `ViewerDiffProbe` with two slots: no path leaves a `Job` or the owned
  `want_patch` behind (`deinit` `:344-355`).

**Not covered:** anything that needs a run - PA-M33's size, the anim phase's
warm-up residue, PA-M26's on-screen half, the on-screen reveal after a
swap-chain shrink (T4220), the sizes of PA-M27 through PA-M32; the bodies of
`scripts/perf-baseline.ps1` and the `test\win32` scripts; `src/apprt/gtk` and
the Mac and Linux paths of shared files; the cited lines of fixed ids whose
files only moved (marked "not re-read").

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 16 (M01, M02, M03, M04, M05, M06, M07, M08, M09, M10, M11, M12, M13, M15, M16, M19) | 2 (M09, M13) | 15 (M17, M18, M20, M21, M22, M23, M24, M25, M26, M27, M28, M29, M30, M31, M32) | 0 | 1 (M14) | 1 (M33) |

- **Fixed since audit-10:** 1 (PA-M16; 08a996b4ac, T3145). PA-M02's missed
  sibling (`FlatDesk.shadow`) closed by 108c4a51cc (T3124).
- **Fixed-incomplete:** PA-M09 (T4185, T4191) and PA-M13 (T4221), both as
  audit-10. PA-M13's remainder gained a trigger: a display that turns off
  (T4240).
- **Still open:** 15. No code under any of them changed; six have new line
  numbers (M20, M22, M26, M27, M31, M32).
- **Changed in size:** none.
- **Wrong:** PA-M14, carried (measured by T3097).
- **New:** PA-M33 (P3).
- **Open P0 or P1 in area M:** none.
- **Open P2:** M13's remainder (T4221), M17 (T3150), M18 (T3308), M20
  (T3310), M21 (T3244), M22 (T3869), M24 (T4124), M25 (T4132), M26 (T4126).
  (P2 is each task's own priority; audit-10 rated M17 and M18 P3.)
- **Open P3:** M09's remainder (T4185, T4191), M23 (T3864), M27 (T4187), M28
  (T4190), M29 (T4200), M30 (T4214), M31 (T4234), M32 (T4232), and the new
  M33.
- **Fix commits that brought a regression:** none. 803b9d058e (T3115) brought
  the cost filed as PA-M33; a32359b6ee (T3144) keeps a thumbnail-sized buffer
  per terminal pane while a tab is in hero mode, by design.
- **Memory returned by this round's fixes (quoted from their tasks or
  comments):** ~31 MB at 4K after a maximize and restore in the flat pane
  style (T3124); 256 KB per released pane (T3142); a viewer snapshot of 5 MB
  at 1400x900 or 33 MB at 4K (T3145); ~64 KB per Activity Monitor network
  request (T3122); the renderer of a hidden viewer whose renderer was killed
  (T3146).

Suggested filing:

- **PA-M33** -> new task, P3, seat win, follow-up of T3115 and T3146; include
  `rehost` (T4099); check with area V for a duplicate before filing
- **T4221** (PA-M13 remainder) -> keep P2; add "the display turns off with
  idle panes" to its test
- **T4234** (PA-M31) -> note that a display that is off is now a state with
  no frame build for hours
- **T3310** (PA-M20), **T3869** (PA-M22), **T4124** (PA-M24), **T4126**
  (PA-M26), **T4187** (PA-M27) -> new line numbers only
- **T4179** -> note T3123's anim-phase warm-up figure as a second sighting

The next free id is PA-M34.
