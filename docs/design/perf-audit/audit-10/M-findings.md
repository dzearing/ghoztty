# Audit-10, area M: memory and leaks (T4218)

- **Area:** M, memory and leaks (whole app and agent, Windows build)
- **Date:** 2026-12-09
- **Audit:** audit-10, a re-audit of `../audit-9/M-findings.md`
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/M-findings.md` (PA-M01..PA-M30), `../audit-9.md`, and
  the task files of every PA-M id plus T3069, T3070, T3075, T3090-T3092,
  T3096-T3100, T3106, T3110, T4214, T4220, T4221 and T4223
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, no test run, no app launch: every cost below is computed or
  inferred from the code, or quoted from a fix commit or a task file. None
  was measured this turn.

**Method.** `git log f049aa58e2..2c97a82107` (44 commits, 14 of them touching
`src/`) and `git diff --stat` were read. The whole `src/` diff (64 files,
+2,350/-194) was read: every hunk outside the test bodies line by line, the
43-file thread-stack commit as its list of changed lines. Each PA-M id's task
file was read for its status. For each id not closed, the cited lines were
re-read at HEAD where the file changed; where a cited file is byte-identical
to the one audit-9 read, the row says "file unchanged" and the earlier
reading stands by identity. For each fix in the area, the code around the fix
was read at HEAD as well as the diff (the release path in `generic.zig`, the
presenter in `gl_comp_present.zig`, the render callback in `Thread.zig`, the
whole of `opengl/buffer.zig`). No verdict is taken from a commit message or a
task status; where a verdict rests on a measurement recorded in a task file,
the row says so.

Confidence markers: **V** = read and traced at HEAD (or the identical blob
was, in an earlier round); **I** = inferred from documented platform behavior
or from a figure quoted from a task file, on top of code that was read.

## What moved since audit-9

Seven commits are area M's own subject (renderer and font memory, thread
stacks). The other seven were read for what they keep, free or bound.

| File | Change | Commit (task) |
|---|---|---|
| 43 files (`src/apprt/win32/*`, `src/os/*`, `src/remote/*`, `src/font/WindowsFontIndex.zig`, `src/crash/sentry.zig`) | one line each | 140e512323 (T3075): every shipped `std.Thread.spawn(.{}` now names `thread_stack.config`; test doubles and harness exes carry a stated-reason marker |
| `src/font/Atlas.zig`, `SharedGrid.zig`, `src/renderer/generic.zig` | +96, +254, part | c7beb047fe (T3090): `Atlas.shrinkTo`, `SharedGrid.trimAtlases` and its `AtlasTrim` policy, a grid `generation` the renderer rebuilds on |
| `src/renderer/OpenGL.zig`, `gl_comp_present.zig`, `generic.zig`, `src/apprt/win32/Surface.zig` | part, +23, 1, +10 | 4d06925fe2 (T3091): a hidden pane's composition swap chain is resized to 1x1 (`shrinkSwap`) |
| `src/renderer/gl_window_presenter.zig`, `OpenGL.zig`, `Thread.zig`, `src/apprt/win32/WindowPresenter.zig`, `Surface.zig` | +100, part, +8, +47, +7 | d3c88e5ae2 (T3092): a hidden pane on the window-presenter path frees the slot texture its reveal would not show |
| `src/renderer/storage_trim.zig`, `OpenGL.zig`, `generic.zig` | +79, part, +5 | f2ae0f7506 (T3096): a settle trim is spent only on a frame that redraws |
| `src/renderer/opengl/buffer.zig`, `storage_trim.zig`, `OpenGL.zig`, `generic.zig` | +18, +51, part, +35 | 7c98db7b80 (T3098): cell buffers and their shadows are reallocated on the settle-trim frame |
| `src/font/Atlas.zig`, `src/renderer/generic.zig` | +38, +18 | 12194a466d (T3110): an empty color atlas keeps a 1x1 GPU texture |
| `src/termio/stream_handler.zig` | +130 | c7ff8eab01 (T3069, PA-C16): a repeated OSC 7 is a compare |
| `src/font/WindowsFontIndex.zig`, `discovery.zig` | +116, +40 | 7e98da895c (T3070): candidates sorted by bold/italic match |
| `src/Surface.zig` | +/-129 | 15c308d6c5 (T3099, PA-C17): a modifier that cannot change a link rebuilds nothing |
| `src/renderer/link.zig`, `generic.zig` | +/-277, part | 0bc8405803 (T3100, PA-C18): regex link matches are kept across frames |
| `src/apprt/win32/layout_writer.zig`, `session_layout.zig`, `App.zig`, `Window.zig` | +301, +77, +51, 6 | d3983b65d5 (T3106): the session layout's disk half runs on a writer thread |
| `src/apprt/win32/Window.zig`, `resize_burst.zig` | +/-50, +98 | cc77393d2e (T4154): grow latch on by default |
| `src/apprt/win32/Window.zig`, `resize_prelayout.zig` | +46, +37 | 1ea63696ce (T3968): shrink and moved latches |

T3097 (PA-M14) was closed by measurement with no code change (fe710affd9).

Unchanged since audit-9 (byte-identical): `src/renderer/cell.zig`,
`upload_diff.zig`, `message.zig`, `src/terminal/*`, `src/apprt/ipc/*`,
`src/remote/agent/main.zig`, `holder_image.zig`, `pty_holder_child.zig`,
`src/apprt/win32/PaneDesk.zig`, `chrome_comp.zig`, `viewer_toc_comp.zig`,
`viewer_toc_place.zig`, `sbs_launcher_main.zig`, `strip_uia_provider.zig`,
`DirectoryProbe.zig`, `AgentIntegration.zig`, `whats_new_notes.zig`,
`WhatsNewWindow.zig`, `WhatsNewNotesView.zig`.

Line carry for the files that did change:

- `Window.zig`: nothing above `:22870` moved; +56 from `:23190` to `:26160`,
  +58 after.
- `src/apprt/win32/Surface.zig`: +7 from `:1975`, +17 from `:3106`.
- `ViewerPane.zig`: +1 throughout (one import).
- `App.zig`: +1 at the top, +10 from `:565`, +44 from `:3525` to `:12285`.
- `LocalAgent.zig`: +1 throughout. `src/remote/agent/server.zig`: one line
  at `:5322`; every PA-M cite is above it.
- `src/renderer/OpenGL.zig`: +8 from `:188`, growing to +71 by `:2190` and
  +112 from `:2235`.
- `src/renderer/gl_comp_present.zig`: +23 from `:1084`.
- `src/renderer/Thread.zig`: +8 from `:848`.
- `scripts/perf-baseline.ps1`: 9d56ac261c (T3080) reworked the busy phase;
  the settle block was re-found.

## Verdicts

Cost column: **q** quoted, **c** computed, **i** inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| PA-M01 | **Fixed** (V), as audit-9 | `src/apprt/win32/Surface.zig:3276-3296` (was `:3259-3279`); `src/apprt/win32/Window.zig:14482-14491`, called at `:14521`, `:9100`, `:9888` | Surface lines moved only; Window lines unchanged | - | T3001 stays done |
| PA-M02 | **Fixed**, as audit-9 | `src/apprt/win32/PaneDesk.zig:341-353`, `:3466-3526`, `:1305-1326` | file unchanged | - | T3002 stays done |
| PA-M03 | **Fixed**, as audit-9 | `src/terminal/PageList.zig:40`, `:84-87`; `page_pool.zig:140-154` | files unchanged | - | T3003 stays done |
| PA-M04 | **Fixed** on Windows, as audit-9 | `src/terminal/PageList.zig:53`, `:3509-3520` | file unchanged | - | T3004 stays done. Mac half T3013 still `todo` |
| PA-M05 | **Fixed**, as audit-9 | `scripts/perf-baseline.ps1:106-109` (`-SettledCycles`), `:1733-1775` (the settle block and its slopes), `:1815-1817` | lines moved (T3080 changed the busy phase, not the cycle phase); re-read | - | T3005 stays done |
| PA-M06 | **Fixed** by 6f2b5b9d69, T3006, as audit-9 | `src/apprt/ipc/screen_tail.zig:43-62`; `core_terminal.zig:36-55`; `verbs.zig:182` | files unchanged | - | T3006 stays done |
| PA-M07 | **Fixed** by 073c924a7, T1590, as audit-9 | `src/apprt/win32/App.zig:10563-10575` (was `:10519-10531`) | lines moved only | - | T3007 stays done |
| PA-M08 | **Fixed** by 1ca3165c11, T3008, as audit-9; **its sibling class closed this round** by 140e512323, T3075 | `src/apprt/win32/DirectoryProbe.zig:158-163`; `AgentIntegration.zig:159-163`, `:175-179`, `:386-391`, `:515-520`; `src/os/reusable_thread.zig:164-177`, `:215-220`; `src/os/thread_stack.zig:34-37` | the default-stack spawns audit-8 listed (`App.zig:13345`, `:13925`, `LocalAgent.zig:625` and the others) all read `thread_stack.config` now (`App.zig:13389`, `:13969`, `LocalAgent.zig:626`). Every `spawn(.{}` left under `src/` is in a test block, a test double, a never-shipped harness exe, or a macOS/Linux-only path; each was looked at | q: 16 MB of private bytes per running helper thread before (T3075) | T3008 stays done; T3075 done |
| PA-M09 | **Fixed-incomplete** (V), as audit-9 | `src/renderer/Thread.zig:299-302`; `src/renderer/message.zig:131-143` | cited lines unchanged. T4185 and T4191 still `todo` | i: one search-result arena per pane closed with one still queued; rare | T3009 stays done; T4185, T4191 open |
| PA-M12 | **Fixed** by ec009ebdba, T3012 (V), as audit-9 | `src/apprt/win32/Window.zig:2928-2932`, called at `:2864`, `:8118`, `:25409` (was `:25353`), `:25448` (was `:25392`), `:25530` (was `:25474`) | lines moved only | - | T3012 stays done |
| PA-M13 | **Fixed this round, incomplete** (V, high) | `src/renderer/OpenGL.zig:1979-2009` (`hiddenTargetsReleased`), `:2200-2238`; `src/renderer/gl_comp_present.zig:1092-1105` (`shrinkSwap`); `src/renderer/generic.zig:1577-1583` (the early return that is the remainder), `:1627` | see below | c (remainder): 2 x w x h x 4 per pane that was idle for 3 s before it was hidden: ~10 MB at 1400x900, ~66 MB full-window at 4K | T3096, T3091, T3092 done; remainder on T4221 (`todo`, P2) |
| PA-M14 | **Wrong**: not reproduced by measurement (q) | `src/renderer/gl_comp_present.zig:1273-1299` (`releaseCom`, was `:1250-1276`), `:1077-1082` | the code is as audit-9 read it: still no `Flush` or `ClearState` in the file. T3097 measured it on the box (2026-12-08, Debug build of dae90525ac): a closed window's ~10.5 MB of dedicated GPU memory was gone at the first sample, 2.5 s after the close, in 4 of 4 rounds, while the surviving window provably did not present. See below for what the measurement did not cover | q: nothing held | T3097 `skipped(not reproduced)`. No action |
| PA-M15 | **Fixed** by 7c98db7b80, T3098 (V) | `src/renderer/opengl/buffer.zig:88-95` (`trimTo`); `src/renderer/storage_trim.zig:75-96`; `src/renderer/generic.zig:2458-2496`; `src/renderer/OpenGL.zig:1584-1587`, `:1605` | see below | q: `cell buffers trimmed bg=23716->1610` on a maximize/restore (T3098). c (residue): a buffer up to 4x its need is kept, a fresh pane's is 2x | T3098 done |
| PA-M16 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:5219-5236` (`releaseSnapshot`: `exact_want` cleared at `:5225`, the in-flight return at `:5227`, before the DIB delete at `:5228`); `:5074-5152` (`onCapturePreviewCompleted`: T3050's skip at `:5101-5108`, the fit check at `:5120`, the commit at `:5136-5142`) | lines moved (+1) and re-read | c: w x h x 4 per viewer this happens to: ~5 MB at 1400x900, ~33 MB at 4K | T3145 (`todo`): new lines |
| PA-M17 | **Still open**, as audit-9 (V) | `src/apprt/win32/PaneDesk.zig:3109`, `:2946-2972`, `:341-353` | file unchanged | i: one allocation and free of under 1.5 MB on some focus changes at 4K | T3150 (`todo`): fold into T4132 |
| PA-M18 | **Still open**, expected cost none (V for the code, I for the mechanism) | `src/apprt/win32/viewer_toc_comp.zig:170-185`; `viewer_toc_place.zig:621-626` | files unchanged | i: probably none | T3308 (`todo`) |
| PA-M19 | **Fixed** by f936f22e0f, as audit-9 | `src/apprt/win32/chrome_comp.zig:3368-3405` | file unchanged | - | T3309 stays done |
| PA-M20 | **Still open** (V, high) | `src/apprt/win32/ViewerPane.zig:831` (the field), `:8280-8287` (`glassPixels`: grows to `n + n / 4`, never shrinks), `:8289-8292`, callers `:1086`, `:4791`, `:5223` | lines moved (+1) and re-read | c: w x h x 4 x 1.25 per glass viewer: ~6.3 MB at 1400x900, ~41 MB after one 4K maximize | T3310 (`todo`): new lines |
| PA-M21 | **Still open** (V) | `src/remote/agent/main.zig:172`, `:189` | file unchanged. T3075 changed no agent spawn that ships (its agent hunks are comment markers on test doubles); the app-side `connection.zig` threads already used `thread_stack.config` | q: release agent 9.3 -> 17.7 MB, each holder 12.5 -> 17.8 MB (baseline-4) | T3244 (`todo`) |
| PA-M22 | **Still open** (V for the code; I for reachability) | `src/apprt/win32/Window.zig:1273` (the field), `:25886-25888` (made on the first `WM_GETOBJECT`, was `:25830-25832`), `:26259-26262` (its only release, was `:26201-26204`); `:8114-8169` (`surrenderWindow` clears `GWLP_USERDATA` at `:8160`, leaves `strip_uia_root`); `:25430` (`closeNow`, was `:25374`); `strip_uia_provider.zig:336`, `:358` | lines moved only; `strip_uia_root` still appears at the same four places and nowhere else | i: one `Root` per closed workspace, and a pointer to the freed `Window` a UI Automation client can call through | T3869 (`todo`): new lines |
| PA-M23 | **Still open** (V) | `src/renderer/gl_comp_present.zig:430-438`, `:452`, `:471-502`, `:510-514` | cited lines unchanged (the file's one hunk is at `:1084`) | q: about 54 driver threads and tens of MB per pooled device kept after any moment with more than 15 panes open | T3864 (`todo`) |
| PA-M24 | **Still open** (V, high) | `src/renderer/OpenGL.zig:119-129` (the fields), `:2270-2281` (the renderbuffer, sized per capture), `:2313-2327` (the pixel-pack buffer), `:2410-2412` (freed at renderer teardown only), `:1979-2009` (`hiddenTargetsReleased` touches neither); `src/apprt/win32/Surface.zig:3276-3296` | lines moved and re-read. T3091 and T3092 widened the hidden release and still leave these two | c: 2 x w x h x 4 per terminal pane that has been in one glide: ~10 MB at 1400x900, ~66 MB at 4K | T4124 (`todo`): new lines |
| PA-M25 | **Still open** (V, high) | `src/apprt/win32/PaneDesk.zig:526-531`, `:2768-2779`, `:2795-2812`, `:3018-3044`, `:1313-1315`, `:334`; `src/apprt/win32/Window.zig:10771`, `:10827`, `:10910` | `PaneDesk.zig` unchanged; Window lines unchanged. T4179 still `todo` | i: about 10 MB per window once a lit card has been the whole desk | T4132 (`todo`, P2) |
| PA-M26 | **Still open** (V for the code; the on-screen half still needs a run) | `src/apprt/win32/Window.zig:8114-8169` (`parkPaneHidden` at `:8154`, `releaseWindowBound` at `:8157`), `:8084-8092`, `:2955-2971`, `:8175`; `src/apprt/win32/Surface.zig:2398-2407` (was `:2391-2400`), `:2423`, `:2801-2819`, `:1105` | Window lines unchanged; Surface lines moved (+7) and re-read | as audit-6 | T4126 (`todo`): new Surface lines |
| PA-M27 | **Still open** (V for the code; I for the effect) | `src/apprt/win32/chrome_comp.zig:1422`, `:1799-1803`, `:1808-1824`, `:1830-1834`; `src/apprt/win32/Window.zig:18910-18916`, `:25968` (its call, was `:25912`), `:8035-8042` | `chrome_comp.zig` unchanged; one Window line moved | i: churn, not retained memory; unmeasured | T4187 (`todo`, P3) |
| PA-M28 | **Still open** (V that the processes stand; I for the size) | `src/apprt/win32/sbs_launcher_main.zig:59-67`, `:118-131`, `:140`; `src/remote/agent/holder_image.zig:110-121`, `:175-227`; `src/remote/agent/pty_holder_child.zig:955`; `src/apprt/win32/LocalAgent.zig:1144` (was `:1143`) | files unchanged but `LocalAgent.zig` (+1) | i: ~1 MB per launcher, two per installed app; the agent image's pages once more per machine | T4190 (`todo`, P3) |
| PA-M29 | **Still open** (V) | `src/remote/agent/server.zig:889-911` (`enqueueOwned`), `:925-929`, `:1897`, `:1850`, `:2864`, `:2704` | cited lines unchanged | i: with a wedged subscribed viewer, a few hundred bytes a second (tens of MB a day) plus one grid snapshot per ATTACH; nothing on the default path | T4200 (`todo`, P3) |
| PA-M30 | **Still open** (V) | `src/apprt/win32/whats_new_notes.zig:100-101`, `:130`, `:168-171`, `:418-452`, `:456-545` | file unchanged | c: roughly 10-20 MB after a live resize through about a dozen widths, until the window closes; under 1 MB otherwise | T4214 (`todo`, P3) |

Fifteen fixed over all rounds (three moved this round: M13, M15, and M08's
sibling class), two of them incomplete (M09, M13); fourteen still open; none
changed in size; one wrong (M14, by measurement).

### PA-M13: fixed for a pane hidden while it is drawing, not for one that went idle first

- **What the fix does (V).** `hiddenTargetsReleased` now takes whether the
  release is the hidden one. For a hidden pane it resizes the composition
  swap chain to 1x1 after freeing the staging texture
  (`OpenGL.zig:1984-1996`, `gl_comp_present.zig:1092-1105`), unless the
  top-level window is minimized (`win32/Surface.zig:3111-3114`: the taskbar
  preview still shows the picture). `begin` grows the chain back on the first
  frame after the reveal because `releaseShared` left `texture == null`
  (`gl_comp_present.zig:1146-1148`). On the window-presenter path the hidden
  release frees the slot texture the reveal would not show
  (`OpenGL.zig:1997-2004`, `:2212-2238`; `WindowPresenter.zig:443-466`;
  `gl_window_presenter.zig:192-206`). A parked workspace's panes qualify:
  `surrenderWindow` nulls `Window.hwnd` (`Window.zig:8161`), so
  `windowMinimized` answers false for them.
- **Measured (quoted from T3091 and T3092, not by this audit):** a tab sent
  behind, dedicated GPU +0.3 MB with the shrink against +13.3 MB with the
  knob off; presenter path +10.1 MB against +17.7 MB.
- **The remainder (V).** The release runs once per released state:

  ```zig
  if (self.frames_released) {
      // The frames went idle first and kept the picture.
      if (comptime outlives) {
          if (reason == .hidden) self.api.purgePresented();
      }
      return;
  }
  ```

  (`generic.zig:1577-1583`). OpenGL does not declare
  `presented_target_outlives_frame`, so a pane whose idle release already ran
  (3 s without a draw, `generic.zig:1448`) returns here when it is later
  hidden, and `hiddenTargetsReleased(true)` at `:1627` never runs for it. Its
  swap chain keeps both buffers and its presenter keeps both slots. With the
  idle release on by default this is every pane that was sitting quiet when
  its tab went behind or its workspace was parked: the unfocused panes of a
  tab, and the focused one too when its cursor does not blink. Filed by the
  fix's own author as **T4221** (`todo`, P2); this audit agrees it is the
  common case and that P2 is right.
- **Also left (V, small):** the hidden release does not touch the cell
  buffers or their CPU shadows; they trim only on a settle frame, and
  `Thread.drawFrame` still returns while hidden (`Thread.zig:664-666`). A
  pane hidden straight after a 4K maximize keeps them until it is shown (q,
  T3098: about 3.7 MB GPU plus 3.7 MB CPU). Not filed: T4221's hook is the
  place for it.
- **Not proved on screen:** that a reveal shows the old frame and not a blank
  one across the 1x1 resize. T4220 is blocked on a night-window film.

### PA-M14: the guessed mechanism was measured and is not there

- **What was claimed (audit-2, inferred):** with one shared D3D11 device and
  no `Flush` in `releaseCom`, a closed pane's swap chain and shared texture
  could wait for another pane's present before the driver freed them.
- **What T3097 measured (quoted):** window close 100.1 -> 89.6 MB dedicated at
  close + 2.5 s, unchanged at + 7.5 s, four rounds; split close 101.2 -> 92.6
  MB once the sibling settled. The control: the surviving window's trimmed
  storage stayed at 89.6 MB, and a present on it regrows it to 119.4 MB,
  which the close samples did not show.
- **Verdict:** wrong. The code is unchanged and the absence of a flush is
  real; it simply does not hold memory on this driver.
- **What the measurement did not cover (I):** one adapter (NVIDIA), a Debug
  build, and at most a few panes, so one pooled device. Deferred destruction
  on the second and later pooled devices (PA-M23, more than 15 panes) was not
  sampled. Nothing in the code suggests it differs; it is unmeasured, not
  suspected.

### PA-M15: fixed, with a bounded residue

- **What the fix does (V).** On a settle-trim frame, before the sync, a cell
  buffer holding more than four times its need is reallocated at twice its
  need, and its shadow is freed and re-sized by the next sync
  (`generic.zig:2470-2485`, `buffer.zig:88-95`, `:99-104`). Need is floored at
  the grid (`storage_trim.zig:81-83`), so clearing and refilling a screen
  never reallocates. `noteCellStorage` feeds `Settle.oversized`
  (`OpenGL.zig:1584-1587`, `:1605`), so the settle timer comes back for the
  buffers alone. OpenGL has one swap-chain frame (`OpenGL.zig:41`), so one
  trim frame covers the pane.
- **Residue (computed):** a buffer between 2x and 4x its need is kept. After
  a 4K maximize, a pane restored to more than a quarter of the 4K grid keeps
  the 4K buffers: at most twice a fresh pane's, GPU and CPU.
- **Rides the size settle only (V):** `Settle.attempts` is reset by a pixel
  size change (`storage_trim.zig:128-135`), so a grid that shrinks with no
  window resize (a font-size step) trims only while tries from the last
  settle remain (`max_attempts = 3`). Bounded and small; not filed.

## Fix-commit review

| Commit | Task | Verdict |
|---|---|---|
| 140e512323 | T3075 | **Complete.** Every shipped spawn reads `thread_stack.config` (64 KB initial commit, the 16 MB reserve from the PE header); no shipped `spawn(.{}` is left (searched at HEAD, each hit read). The guard `test\win32\thread-stack-audit.ps1` is new and was not run by this audit. Two spawns name their own `256 * 1024` instead of the shared config (`hang_watchdog.zig:79`, older, and `layout_writer.zig:94`, new: see PA-M32) |
| c7beb047fe | T3090 | **Fixes what it says; one hole (PA-M31).** `shrinkTo` allocates the small texture before it frees the big one, so a failure changes nothing (`Atlas.zig:456-479`). `trimAtlases` drops every cached render of the trimmed atlas under the exclusive lock and bumps `generation` (`SharedGrid.zig:431-471`, `:475-482`); a renderer that sees the bump rebuilds every cell (`generic.zig:2035-2038`), redoes a build the bump crossed (`:2122-2147`), and skips the atlas upload while its cells predate it (`:2515`, `:2525`). `syncAtlasTexture` now reallocates the GPU texture on any size change, so the texture follows the atlas down (`:4565-4572`). The allocator handed to `shrinkTo` is the renderer's, the same one `renderGlyph` already grows the atlas with. Retained after a trim: the `glyphs` map's capacity (tombstones are reused; i: well under 1 MB) and the `codepoints` map, which holds no atlas data. A working set that truly needs more than 512x512 is trimmed and re-rendered again each quiet period, which doubles from 1 to 32 minutes: by design. The hole: nothing but a frame runs the trim |
| 4d06925fe2 | T3091 | **Correct for the case it handles; incomplete (T4221).** `shrinkSwap` is a no-op while the shared texture is alive or locked, leaves the chain as it was on a refused resize, and the back-buffer reference `end` takes is released before it returns (`gl_comp_present.zig:1207-1211`), so `ResizeBuffers` has no outstanding reference to trip on. The knob is read once through the page allocator and freed. See PA-M13 |
| d3c88e5ae2 | T3092 | **Correct; incomplete the same way (T4221).** `dropSpare` keeps the pending frame, else the held one, and returns the fences of what it forgets (`gl_window_presenter.zig:192-206`); `dropSpareSlots` runs under the presenter lock with `composed` read false, and hands back the texture name and both fences (`WindowPresenter.zig:443-466`); the renderer detaches the slot FBO before the delete and zeroes `pres_cap` so the slot is recreated on use (`OpenGL.zig:2212-2238`). A drop refused because the layout pass has not yet synced is remembered (`drop_owed`) and retried from `Thread.wakeupCallback` (`Thread.zig:848-854`), which costs a hidden pane one atomic load per wake. No leak path found: a pane revealed before the retry has `drop_owed` cleared by `sync` (`WindowPresenter.zig:725-727`) |
| f2ae0f7506 | T3096 | **Complete for PA-R18; closes PA-M13's task.** `surfaceSize` only notes a due trim; `storageTrimResolve(needs_redraw)` spends the try (`OpenGL.zig:1570-1575`, `generic.zig:2348-2350`). Checked that the timer-forced trim frame does redraw: it goes through `updateFrame`, and `rebuildCells` sets `cells_rebuilt` unconditionally (`generic.zig:3795`), so the parked state is reached only by frames drawn without an update. A parked trim arms no timer (`storage_trim.zig:190-193`). No allocation |
| fe710affd9 | T3097 | Measurement only; see PA-M14 |
| 7c98db7b80 | T3098 | **Complete; bounded residue.** See PA-M15. `trimTo` discards the store and the shadow together, so the diff upload cannot compare against bytes the GPU no longer holds |
| 12194a466d | T3110 | **Clean.** An empty color atlas keeps the 1x1 placeholder a frame starts with (`generic.zig:545-550`, `:2534-2545`); `frame.color_modified` is advanced first, so the check is not repeated per frame. The first color glyph takes the size-mismatch path in `syncAtlasTexture` and uploads the whole atlas. After a T3090 trim of the color atlas it is empty again and the texture goes back to 1x1. q (T3110): 13-15 MB of dedicated GPU memory per 10 visible panes. The Mac (Metal) half is T4226 |
| c7ff8eab01 | T3069 | Clean. Two small strings per pane (`stream_handler.zig:119-120`), freed in `deinit` (`:140-141`); an allocation failure forgets both |
| 7e98da895c | T3070 | Clean for memory, and PA-M11 stands: the index is still one snapshot swapped under the mutex (`WindowsFontIndex.zig:196-210`); an `Entry` gains two bools. `candidates` builds a transient pointer list, sorts it and frees it (`:157-170`). i: a bold or italic query can now open its own font file where it used to reuse the first face listed; that is the feature |
| 15c308d6c5 | T3099 | No allocation, no handle |
| 0bc8405803 | T3100 | **One new retained buffer, small.** `link_matches` (two lists of cells and spans) lives with the renderer and is freed in `deinit` (`generic.zig:238`, `:1024`); `collect` clears with capacity kept (`link.zig:260-264`). c: 8 bytes or so per matched cell, at most a screenful per link; tens of KB. The viewport string and byte map are scratch in the frame arena. Not filed |
| d3983b65d5 | T3106 | **Correct; one thread and at most two bodies held (PA-M32 for the small print).** Job ownership was traced on every path: superseded (`layout_writer.zig:102-105`), performed (`:142`, `:159`), submitted after stop (`:84-89`), spawn failure (`:95-99`), and the early returns of `writeIfChanged` (`session_layout.zig:608-640`). `terminate` flushes, then joins (`App.zig:3052`, `:3179-3180`); `WM_ENDSESSION` flushes (`Window.zig:26224`). The `LayoutWriter` lives in an `App` field, so the pointer the thread holds is stable |
| cc77393d2e, 1ea63696ce | T4154, T3968 | Three process-wide `?bool`s and stack-buffer env reads. Nothing retained |

## New findings

| Id | Pri | Finding |
|---|---|---|
| PA-M31 | P3 | The atlas trim (T3090) runs only inside a visible pane's frame build, so a grid that goes idle or hidden within a minute of a burst keeps its grown atlas until some pane on it draws again |
| PA-M32 | P3 | The session-layout writer (T3106) commits 256 KB of stack where the shared config commits 64 KB, and with persistence off every sync still starts or wakes it to delete a file that is not there |

Neither is a default-path leak. The remainder of this week's biggest fix
(PA-M13's idle-first case) was already filed as T4221 by the fix itself and
is not given a new id.

### PA-M31: nothing but a frame runs the atlas trim (P3)

- **Where (V):** `src/renderer/generic.zig:2035` (the only caller),
  `src/font/SharedGrid.zig:431-433`, `:119-123`; `src/renderer/Thread.zig:954-957`.
- **Code relied on:**

  ```zig
  _ = self.font_grid.trimAtlases(self.alloc, std.time.milliTimestamp());
  ```

  (`generic.zig:2035`, inside `updateFrame`), and in the render callback:

  ```zig
  if (!t.flags.visible) {
      t.flags.frame_stale = true;
      return .disarm;
  }
  ```

  (`Thread.zig:954-957`, before `updateFrame` is called).
  `trimAtlases`, `AtlasTrim` and `generation` have no other reader or timer
  anywhere under `src/` (searched).
- **Mechanism:** the trim is due 60 s after the atlas last grew
  (`SharedGrid.zig:93`), but it is only looked at when a visible pane sharing
  the grid builds a frame. A burst's last frame is built well inside the
  minute. After that an idle pane builds no frame: output wakes it, a focused
  blinking cursor wakes it, nothing else does (T1935, T2970). So the trim
  waits for the next frame of any visible pane on that grid, however long
  that is. Cases: the burst ends and the user switches to another app (no
  blink while unfocused); the pane's cursor does not blink; every pane on
  that grid is on a background tab or a parked workspace.
- **Cost (computed from the atlas sizes; unmeasured):** the CPU atlas at its
  peak, per grid: grayscale 4 MB at 2048x2048 (16 MB at 4096), color 16 MB at
  2048x2048 BGRA (64 MB at 4096). The per-pane GPU copies are not part of it:
  the idle and hidden releases already drop those (`generic.zig:619-640`).
  Returned at the next frame, so this is a delay with no upper bound, not a
  leak.
- **Trigger:** a CJK or emoji burst followed by less than a minute of
  drawing.
- **Fix in brief:** arm one renderer-thread timer for the remaining quiet
  time when a frame finds `grown_at != 0` (the shape `armStorageTrim` already
  has), and let it call `trimAtlases` directly when the pane is hidden rather
  than force a frame; a hidden pane's cells are rebuilt in full on reveal
  through `generation` as they are today.
- **Risk:** low. The trim already tolerates running on any renderer thread
  at any time; a hidden pane running it adds no draw.
- **Introduced by:** c7beb047fe (T3090). T3090's task text says "a minute
  after that kind of output stops"; that holds only while something keeps
  drawing.
- **Cross-area:** area R (PA-R07's remainder).
- **Confidence:** high for the code path; medium for how often it is hit in
  practice.

### PA-M32: the layout writer's stack commit, and its work when persistence is off (P3)

- **Where (V):** `src/apprt/win32/layout_writer.zig:94`;
  `src/apprt/win32/App.zig:3430-3431`, `:3528-3540`;
  `src/apprt/win32/session_layout.zig:672-680`; `src/os/thread_stack.zig:1-16`,
  `:30`.
- **Code relied on:**

  ```zig
  self.thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, run, .{self}) catch null;
  ```

  (`layout_writer.zig:94`), and

  ```zig
  if (!self.config.@"session-persistence") {
      session_layout.clear(gpa, self.layoutWriter());
  ```

  (`App.zig:3430-3431`), where `clear` with a writer is
  `w.submit(.{ .path = path, .body = null })` (`session_layout.zig:674-677`).
- **Mechanism, part one:** `thread_stack.zig` records that on Windows std
  passes `stack_size` to `CreateThread` as the initial commit, which is why
  the shared config is 64 KB. The writer names 256 KB, so it commits four
  times the hint for the life of the process. The comment beside it cites the
  T3075 rule ("every spawn names its stack") and satisfies the audit script,
  but not the rule's purpose.
- **Mechanism, part two:** with `session-persistence` off, every
  `syncSessionLayout` (each banner, tab, split or frame change, and the
  refresh tick) allocates the path, submits a delete job, and wakes the
  writer to delete a file that is already gone. `layout_body_id` is set to
  null on the next line (`App.zig:3435`), so nothing remembers that the
  delete was done. Before T3106 this was one `DeleteFileW` inline; it is now
  an allocation, a thread wake and the same call, and it is what creates the
  thread in a session that never writes a layout.
- **Cost (computed; unmeasured):** 192 KB of private bytes over the shared
  config, once per process. With persistence off: one thread that would not
  otherwise exist, and a wake per layout change. Small.
- **Fix in brief:** spawn with `thread_stack.config`; in the persistence-off
  arm, skip the submit when the last thing submitted was already the delete
  (keep a flag, or `BodyId.deleted`, instead of nulling it there).
- **Risk:** low. The second half must still delete once after persistence is
  turned off and must still write when it comes back on with an identical
  body, which is why the id is cleared today; a separate "delete submitted"
  flag keeps both.
- **Introduced by:** d3983b65d5 (T3106).
- **Confidence:** high for the code; the 256 KB commit rests on
  `thread_stack.zig`'s documented and unit-tested reading of std, not on a
  measurement of this thread.

## Checked and found clean

- Every commit in the range: see the review table.
- The shipped `spawn(.{}` search after T3075: `clipboard_test_lock.zig`,
  `git_run.zig:536`, `gui_pump.zig:140`, `ipc_pipe_io.zig`,
  `blocking_queue.zig`, `atomic_write.zig:278`, `keepalive.zig`,
  `link_control.zig`, `server.zig:4530` and `connection.zig:5027-5562` are
  test code or marked test doubles; `comp_spike_main.zig`, `conpty_smoke.zig`,
  `pty_host_smoke.zig` are harness or diagnostic code; `flatpak.zig` and
  `coretext.zig` are not Windows.
- The atlas generation against the paths that keep atlas coordinates: the
  cells (rebuilt in full), the glyph cache (dropped), the shaper cache (glyph
  indices only, no coordinates).
- `Buffer.trimTo` against the shadow: `deinit` leaves an empty shadow, and
  `prepareShadow` re-sizes it because its length no longer matches
  (`buffer.zig:99-104`).
- The layout writer's body count: one pending and one in flight at most;
  `flush` waits for both.
- No new DIB, page-allocator buffer or window class in the range outside
  test code (the diff was searched for each).

**Not covered:** anything that needs a run - the on-screen reveal after a
swap-chain shrink (T4220), PA-M26's on-screen half, the sizes of PA-M27
through PA-M32, the pooled-device corner of PA-M14, and the test that would
tie PA-M25 to T4179; the new test bodies and the new `test\win32` scripts
beyond what the review table says; `src/apprt/gtk` and the Mac and Linux
paths of shared files (T3090 and T3110 change the shared renderer: T2984 and
T4226 carry the Mac half); the cited lines of byte-identical files were not
read a second time (see Method).

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 15 (M01, M02, M03, M04, M05, M06, M07, M08, M09, M10, M11, M12, M13, M15, M19) | 2 (M09, M13) | 14 (M16, M17, M18, M20, M21, M22, M23, M24, M25, M26, M27, M28, M29, M30) | 0 | 1 (M14) | 2 (M31, M32) |

PA-M10 (`src/renderer/cell.zig:91-191`, file unchanged) and PA-M11
(`src/font/WindowsFontIndex.zig:143-185`, `:196-210`;
`src/font/discovery.zig:917-935`, re-read after T3070 and T3075) are fixed as
audit-7 read them and are listed here rather than in the table above.

- **Open P0 in area M:** none.
- **Open P1 in area M:** none.
- **Open P2:** M13's remainder (T4221), M16 (T3145), M20 (T3310), M21
  (T3244), M22 (T3869), M24 (T4124), M25 (T4132), M26 (T4126).
- **Open P3:** M09's remainder (T4185, T4191), M17 (T3150), M18 (T3308), M23
  (T3864), M27 (T4187), M28 (T4190), M29 (T4200), M30 (T4214), and the new
  M31 and M32.
- **Fixed this round:** M13 by 4d06925fe2 (T3091), d3c88e5ae2 (T3092) and
  f2ae0f7506 (T3096), incomplete (T4221); M15 by 7c98db7b80 (T3098); M08's
  sibling class by 140e512323 (T3075).
- **Verdict changed since audit-9:** M13 and M15 open -> fixed; M14 open ->
  wrong (measured, T3097).
- **Fix commits that brought a regression:** none found. c7beb047fe and
  d3983b65d5 brought the two small remainders filed as PA-M31 and PA-M32.
- **Memory returned by other fixes this round (quoted from their tasks):**
  a grown font atlas after a quiet minute (T3090: 6.1 MB of GPU memory back
  for one 2048 -> 512 atlas); the blank color atlas copy per pane (T3110:
  13-15 MB dedicated per 10 visible panes); 16 MB of committed stack per
  running helper thread (T3075).

Suggested filing:

- **PA-M31** -> new task, P3, seat win, follow-up of T3090; shared with area
  R
- **PA-M32** -> new task, P3, seat win, follow-up of T3106 (or fold the
  stack line into a T3075 follow-up together with `hang_watchdog.zig:79`)
- **T4221** (PA-M13 remainder) -> keep P2; add the cell buffers and shadows
  of a hidden pane to its hook, and parked workspaces to its test
- **T3145** (PA-M16), **T3310** (PA-M20), **T3869** (PA-M22), **T4124**
  (PA-M24), **T4126** (PA-M26) -> new line numbers only
- **T3097** (PA-M14) -> nothing; if PA-M23 (T3864) is ever measured with
  more than 15 panes, sample a close on a second pooled device in the same
  run
