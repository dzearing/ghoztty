# Audit-14, area W: the win32 frontend (T4531)

- **Area:** W, the win32 frontend (`src/apprt/win32/`: message-loop wakeups,
  timers, overlay and layered windows, chrome and tab-strip paint, pane
  stacks, drags, animations, per-pane threads, GDI lifetimes)
- **Date:** 2027-01-01
- **Audit: audit-14, a re-audit of `../audit-13/W-findings.md`**
  (PA-W01..PA-W41)
- **Commit audited:** f31a40a18f (audit-13 was 4f4797eecd)
- **Input:** `../audit-13/W-findings.md`, `../audit-13.md`, the task files
  under `docs/design/windows-parity-tasks/`
- **Scope:** `src/apprt/win32/` without the viewer panes (area V), the
  renderer presenters (area R) and the IPC server (area I)

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-13. Every cost is marked quoted (from a commit or
a task), computed (from the code) or inferred.

## Method

1. `git log --oneline 4f4797eecd..f31a40a18f` (387 commits) and
   `git diff --shortstat` over `src/` (205 files, +27707 / -14520). 83 commits
   touch `src/apprt/win32/` (160 files, +13367 / -2387).
2. The area's diff without `Viewer*`, `viewer_*`, `Ipc*`, `ipc_*` is 19757
   lines. It was scanned for every added or removed `SetTimer`, `KillTimer`,
   `Thread.spawn`, `FrameClock.arm`, `spinLoopHint`, `waitCommit`, `Sleep`,
   `getEnvVarOwned`, GDI object creation, `page_allocator`, `RedrawWindow`,
   `PeekMessage` and clock read, and each hit was read in its file.
3. Read in full at HEAD (the non-test part): `handoff_profile.zig`,
   `pane_layer_fade.zig`, `handoff_veil.zig`, `tree_shadow_keep.zig`,
   `viewer_warm_park.zig`, `chrome_host_handoff.zig`, `adopt_redraw.zig`,
   `restore_handoff_gate.zig`, `pane_arrival_comp.zig`,
   `pane_overlay_sync.zig`, `desk_edge_backstop.zig`,
   `window_stack_sweep.zig`, `chrome_dc.zig`, `chrome_button_paint.zig`,
   `strip_close.zig`, `input_clock.zig`, `input_clock_sink.zig`.
4. Read as a diff against 4f4797eecd: `window_pane_handoff.zig`,
   `app_workspace.zig`, `resize_burst.zig`, `window_resize.zig`,
   `window_wndproc.zig`, `window_stack_slide.zig`, `window_pane_sidebar.zig`,
   `frame_clock.zig`, `window_layout.zig`, `Scrollbar.zig`,
   `window_desk_paint.zig`, `PaneDesk.zig`, `chrome_comp.zig`, `Surface.zig`,
   `window_lifecycle.zig`, `window_titles.zig`, `title_spinner.zig`,
   `window_gutters_strips.zig`, `window_stack_state.zig`, `app_run.zig`,
   `app_lifecycle.zig`, `window_overlays.zig`, `window_hero.zig`,
   `app_restore.zig`, `app_restore_deferred.zig`, `sidebar_refresh.zig`,
   `sidebar_paint_rows.zig`, `sidebar_paint_heads.zig`,
   `sidebar_lifecycle.zig`, `pane_sidebar_card_surface.zig`,
   `window_card_regions.zig`, `window_pane_header.zig`,
   `window_pane_header_cmds.zig`, `window_caption.zig`, `BannerOverlay.zig`.
5. Counted, base against HEAD, in the area's files without the viewer and IPC
   files: `SetTimer(` 81 -> 87, `Thread.spawn(` 40 -> 41 (the new one is in a
   test, `held_file.zig:302`), `thread_stack.spawn(` 0 -> 1
   (`input_clock_sink.zig:71`, PA-W42), `FrameClock.arm(` 22 -> 23,
   `spinLoopHint` 5 -> 5, `waitCommit()` 2 -> 3 (the new one is a trace-only
   probe, `window_resize.zig:878`), `CreateSolidBrush(` 56 -> 54, `CreatePen(`
   26 -> 26, `CreateRoundRectRgn(` 15 -> 14, `CreateRectRgn(` 27 -> 29.
6. The six new timers, each read: `Scrollbar.zig:542` (500 ms one-shot tree
   wait), `app_restore.zig:895` (the paced restore's re-arm),
   `handoff_veil.zig:113` (34 ms, ends itself within 15 ticks),
   `pane_arrival_comp.zig:270` (one-shot, re-armed only while a fade runs),
   `pane_layer_fade.zig:141` (one-shot, 84 ms), `window_pane_sidebar.zig:446`
   (one-shot settle). None is periodic at rest.
7. Every function cited by audit-13 was located again at HEAD by name. The
   table marks the lines that were re-read this round.
8. Task states and `commits:` lists from the task files' front matter.

## What moved since audit-13

**PA-W20 moved a long way** but no id closed outright. The single-window
workspace switch was the range's main work (T4606, T4607, T4622, T4624,
T4625, T4634 to T4660, T4664, T4665, T4675). The sidebar, the chrome
composition host, the pane desk (for a retained workspace) and each card's
shadow picture now survive a switch.

**Three ids changed size:** PA-W10 is larger (one or two more grid builds per
pointer move, 6575cf0ea5), PA-W33 is larger again (the go guard, 1cf7bf5d95),
PA-W14 is slightly smaller (the shared button takes its fills from the brush
cache).

**Defaults and shapes that changed in the range:**

| Now | Commit, task | What it puts on the default path |
|---|---|---|
| A switch keeps the window's composition host and cross-fades the pane layer over 50 ms | 2fe164b551 (T4607), 0bdffe1f4d (T4622), d1faeac530 (T4634) | `pane_layer_fade.zig`; one DWM-run opacity animation and one 84 ms one-shot timer per switch |
| The 3 most recently shown parked workspaces stay warm | a9bfc50afc (T4636), 78ddad143c (T4640), 8f9e1f0a70 (T4658) | PA-W44 below |
| A new pane arrives in two beats (glide, then a 0.32 s fade) | 4adf78c2a5 (T4580), 40a013ecc4 (T4593) | `pane_arrival_comp.zig`; declared to DWM, one sweep timer |
| Every glide tick is a laid tick while a pane header shows | 7cb37ad8c5 (T4410) | PA-W43 below |
| A held grow never goes in the last 3 ms before a compose | 1cf7bf5d95 (T4511) | PA-W33 |
| The desk's edge column lies over the backstop | 9f6f23b922 (T4511) | `desk_edge_backstop.zig`; 128 pixels sampled per desk paint, uploaded only when they change |
| The high-aim knob and the stale-drop knob are gone | 5a5d04b9b3 (T4389), 31ed101c18 (T4511) | Nothing; `Surface.resize_wake` and `comp_stale_drop.zig` were deleted |

**Cites that moved** (functions whose line changed by more than a few lines):

| Function | audit-13 | HEAD |
|---|---|---|
| `dropDeskCanvas` | `window_resize.zig:1219` | `:1258` |
| `growLatchGuard`, its spin | `window_resize.zig:632-685`, `:673-679` | `:644-702`, `:688-696` |
| `releaseSplitMoves`, its `waitCommit` | `window_resize.zig:877-924`, `:914` | `:916-960`, `:953` |
| the `growLatchGuard` call | `window_wndproc.zig:766` | `:796` |
| the timer dispatch (hero, full-screen, idle trim) | `window_wndproc.zig:543`, `:595`, `:599` | `:560`, `:616`, `:620` |
| `chromeBandReach`, `clipBox`'s region | `window_caption.zig:998`, `:925-928` | `:1018`, `:929-932` |
| `onPaneTitleChanged` | `window_titles.zig:678` | `:684` |
| `pollVisibility`, `visibilityPollParks` | `app_lifecycle.zig:440`, `:471` | `:454`, `:485` |
| `abbreviateHome`, `paneHeaderText`, `notePaneHeaderStale`, `hitTestRearrangeHeader`, `paneHeaderTabs`, `measureHeaderTabTitle`, `headerRestTabsIn`, `updateRearrangeHover` | `window_pane_header_cmds.zig:485`, `:505`, `:561`, `:605`, `:655`, `:678`, `:732`, `:989` | `:506`, `:526`, `:582`, `:626`, `:680`, `:703`, `:757`, `:1014` |
| the pane-header brushes, region and pens | `window_pane_header.zig:352`, `:382`, `:613`, `:650`, `:718`, `:744-746` | `:364`, `:394`, `:621`, `:658`, `:723`, `:749-751` |
| `surrenderWindow`, `adoptWindow`, `giveBuffers`, `takeBuffers`, `paneHeaderOn`, `headerStyle` | `window_pane_handoff.zig:240`, `:309`, `:189`, `:212`, `:669`, `:678` | `:331`, `:446`, `:280`, `:303`, `:1028`, `:1037` |
| `showWorkspace` | `app_workspace.zig:329` | `:341` |
| `ensureMaterial` | `sidebar_paint_tiles.zig:310` | `:339` |
| `deskFadeTick` | `window_overlays.zig:860` | `:861` |
| `syncLightsApart` | `window_desk_paint.zig:715` | `:758` |
| `rearrangeHeadersBox` | `window_desk_paint.zig:998` | `:1041` |
| `deskUpload`, `IdleTrim`, `idleTrimTick`, `lightsUpload`, `gutterUpload`, `waitCommit` | `chrome_comp.zig:1947`, `:1362`, `:2033`, `:2374`, `:2739`, `:3138` | `:1951`, `:1364`, `:2037`, `:2379`, `:2744`, `:3143` |
| `placeDragGutter`, `renderDragGutter`, `renderDragBar`, `chromeIdleTrimTick` | `window_divider_drag.zig:956`, `:1005`, `:1054`, `:537` | `:959`, `:1008`, `:1057`, `:540` |
| `parkWindow`, `keyModeSnapshot`, the fill buffer's growth | `Surface.zig:1813`, `:7830`, `:6160-6165` | `:1814`, `:7839`, `:6171-6174` |
| `installedShells` | `SettingsWindow.zig:2270` | `:2273` |
| `max_items` | `pane_sidebar.zig:580` | `:598` |
| `sheenText` | `sidebar_paint_rows.zig:105` | `:106` |
| the hero heartbeat's arm | `window_hero.zig:847` | `:874` |

No diff in the range: `KeyStateIndicator.zig`, `system_colors.zig`,
`activity_sample.zig`, `sheet_workers.zig`, `HeroCarousel.zig`,
`config_watch.zig`, `hang_watchdog.zig`, `pane_pool.zig`,
`pane_grab_handle.zig`, `PaneGrabHandle.zig`, `session_layout.zig`,
`fullscreen_exit.zig`, `MoveUndo.zig`, `header_drop_slot.zig`,
`grip_frame_hold.zig`, `drag_bar_backing.zig`, `CompDragThread.zig`,
`src/os/thread_stack.zig`, `scripts/perf-baseline.ps1`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means no commit in
the range changed the mechanism. "Re-read" marks lines read at HEAD this round;
the rest were located by name.

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| PA-W01 | Fixed, unchanged | `src/os/thread_stack.zig` | File unchanged. The one thread added in the area is spawned through it (`input_clock_sink.zig:71`); see PA-W42 | T2985, T3075 closed |
| PA-W02 | Fixed, unchanged | `window_resize.zig:1258` | Moved, not edited | T2986 closed |
| PA-W03 | Fixed, unchanged | `window_caption.zig:1018`; `window_tab_bar_paint.zig:358` | Unchanged. Carried note still true: `tab_title_widths` (`Window.zig:1914`) is never cleared by `createTabFont` (`window_chrome_theme.zig:565`) | T2987 closed |
| PA-W04 | Fixed, unchanged | `window_gutters_strips.zig:1263`; `window_titles.zig:684-690` (re-read) | Unchanged | T2988 closed |
| PA-W05 | Fixed, unchanged | `scripts/perf-baseline.ps1` | No diff in the range | T2989 closed |
| PA-W06 | Fixed, unchanged | `activity_sample.zig` | File unchanged | T2990 closed |
| PA-W07 | Fixed, unchanged | `app_lifecycle.zig:454`, `:485` | The file's diff is the focus forward (T4657), not the poll | T2991 closed |
| PA-W08 | Fixed incomplete, unchanged | `pane_grab_handle.zig:214` (`poll_ms = 50`, file unchanged); `window_drop_targets.zig:316-327` (re-read: `self.headerStyle() != null` is still `suppressed`'s first argument) | As audit-13 left it | T4233 (todo P3). Its text still lacks "stop the poll while suppressed" |
| PA-W10 | Fixed incomplete, **Changed: larger** | `window_divider_drag.zig:64-84` (re-read: `strip_close.closeAt` `:83`); `strip_close.zig:135-145` (re-read); `window_gutters_strips.zig:889-894`, `:1280-1282` (re-read); the two scopes `window_gutters_strips.zig:96-97`, `window_caption.zig:952-953` (still the only two) | See the note below the table | T4192 (todo P3). Still not widened with the `WM_SETCURSOR` arm |
| PA-W09 | Fixed, unchanged | `system_colors.zig` | File unchanged | T2993 closed |
| PA-W11 | Fixed, unchanged | `sidebar_paint_tiles.zig:339` | T4610 gave it the layout's card rect; the cache key logic is as it was | T2995 closed |
| PA-W12 | Fixed, unchanged | `window_gutters_strips.zig:768` | One call added per strip (`strip_close.paintGdi` `:802`): no allocation | T2996 closed |
| PA-W13 | Fixed, unchanged | `KeyStateIndicator.zig` | File unchanged | T2997 closed |
| PA-W14 | Fixed incomplete, **Changed: slightly smaller** | old sites `window_tab_bar_paint.zig:506`, `:527`; `window_caption.zig:743`, `:752`, `:766`, `:775`, `:867`, `:929`; `window_pane_header.zig:364`, `:394` (`CreateSolidBrush`), `:621` (`CreateRoundRectRgn` per pane tab), `:723`, `:751` (`CreatePen`), `:749`; `window_gutters_strips.zig:168`, `:172`, `:465` (all located; `:929-932` re-read) | The shared button (T4549 to T4560) removed three inline sites: the caption button's region, the header's hover brush and the banner chevron's region. `chrome_button_paint.fillRound` (`chrome_button_paint.zig:25-32`, re-read) takes its brush from `brush_cache` and creates one region per lit button (one to three per paint, only for a button that is hovered, pressed or focused). Counts: `CreateSolidBrush` 56 -> 54, `CreateRoundRectRgn` 15 -> 14 | T4193 (todo P3) |
| PA-W15 | Fixed, unchanged | `Surface.zig:1086` (`errdefer closeSyncEvents`) | The T4511 event audit-13 noted is gone with its knob (31ed101c18) | T2999 closed |
| PA-W16 | Fixed, unchanged | `Surface.zig:1814-1832` (`.carries_format` `:1828`) | Unchanged | T3000 closed |
| PA-W17 | Fixed, unchanged | `sheet_workers.zig` | File unchanged | T3095 closed |
| PA-W18 | Fixed, unchanged | `window_titles.zig` (`chromeDirtySpans`, `invalidateTabBar`, `invalidateCaption`) | +6 lines above them | T3143 closed |
| PA-W19 | Fixed, unchanged | `Surface.zig:748`, `:3189`, `:3361`, `:3385` | Unchanged | T3144 closed |
| PA-W20 | **Fixed incomplete, Changed: much smaller** | `surrenderWindow` `window_pane_handoff.zig:331-441` (re-read), `adoptWindow` `:446-630`; still rebuilt or redone per switch: the grab handle and the resize overlay `:387-394`, the tab font `:497`, every pane and the presenter re-parented `:410`, `:425`, `:506-510`, a synchronous paint of the window and each own child (`adopt_redraw.zig:63-76`) | Kept across a switch now: the sidebar (0726bf826e, T4606, `:430-431`, `sidebar_lifecycle.handOver`), the chrome host (2fe164b551, T4607, `:421-422`, `chrome_host_handoff.zig:40-66`), the pane desk of a retained workspace (78ddad143c, T4640, `window_lifecycle.zig:817-824`), each card's shadow picture (8f9e1f0a70, T4658, `tree_shadow_keep.zig`). Quoted from 8f9e1f0a70: the shadow re-render was 44-65 ms of a switch into a single-terminal workspace on ReleaseSafe. Quoted from d873099754: the hand-off is p90 91 ms on a release build against a 30 ms bar | T3304 done. T4361 and T4362 are still `todo` with `commits: []` although 78ddad143c and 2fe164b551 landed their substance (hygiene). The remainder is tracked by T4641, T4642, T4643, T4644, T4650, T4660 |
| PA-W21 | Still open | `Surface.zig:1814` (`parkWindow`); `pane_pool.zig:34` (`capacity = 16`, file unchanged) | Unchanged | T3305 (todo P3) |
| PA-W22 | Still open | `HeroCarousel.zig:141` | File unchanged | T3306 (todo P3) |
| PA-W23 | Still open | `window_overlays.zig:861-885` (re-read: `repaintPaneDesk()` and `sb.repaint()` per frame `:883-884`) | Its first line is now `restoreHandoffTick` (`:863`), which returns false at once when no reveal is held. A glass card no longer reads the cached desk during the fade (`window_desk_paint.zig:357`): correctness, inferred neutral | T3307 (todo P3) |
| PA-W24 | Still open | `SettingsWindow.zig:2273` | The file's diff is its buttons (T4560) | T3866 (todo P3) |
| PA-W25 | Still open | `PaneDesk.zig:3395`, `:3403`; `chrome_comp.zig:2379`; `window_desk_paint.zig:758`, `:773` | Unchanged | T3867 (todo P2) |
| PA-W26 | Still open | `pane_sidebar.zig:598` (`max_items = 512`) | Unchanged | T3868 (todo P3) |
| PA-W27 | Still open | `config_watch.zig:44` (file unchanged); `app_update_check.zig:364` | Unchanged | T4130 (todo P3) |
| PA-W28 | Still open | `sidebar_paint_rows.zig:106` | Unchanged | T4131 (todo P3) |
| PA-W29 | Still open | `chrome_comp.zig:100` (`default_on = true`), `:1951` | Unchanged. T4607 keeps the host across a switch, so the surface is no longer re-created per switch; it is still one per window | T4125 (todo P2), T4181 (todo P3) |
| PA-W30 | Still open | `chrome_comp.zig:1364`, `:2037`; `window_divider_drag.zig:540`; `window_wndproc.zig:620-622` | Unchanged | T4187 (todo P3) |
| PA-W31 | Still open | `hang_watchdog.zig:37`, `:79`, `:98` (file unchanged); `app_run.zig:354` | Unchanged | T4188 (todo P3) |
| PA-W32 | Still open | `Surface.zig:7839-7841` (`keyModeSnapshot`, `lockPriority` / `unlockPriority`) | Unchanged | T4212 (todo P3) |
| PA-W33 | Still open, **Changed: larger again** | `window_resize.zig:644-702` (re-read; the spin `:688-696`), `goGuardOn` `:629-634`; `resize_burst.zig` (`go_guard_us = 3000`, `go_past_us = 300`, `goGuardWait`) ; the call `window_wndproc.zig:796` | 1cf7bf5d95 (T4511) adds a second wait to the same spin: a frame change that would go inside 3 ms before a compose is held until 0.3 ms after it. Computed from `goGuardWait`: up to 3.3 ms more spin on such a step, so a step's spin can now be the band wait plus 3.3 ms (the "bounded by one compose period" comment at `:688` no longer holds at 120 Hz). Quoted from the code's own note: all 23 black frames of six filmed drags had their go 0.8-1.7 ms before a compose. How many steps take the guard is not known (no trace was read). On by default; `GHOZTTY_RESIZE_GO_GUARD=0` turns it off. The high-aim candidate is deleted (5a5d04b9b3) | T4231 (todo P2) is the only owner now: T4389 is `skipped`. T4231 does not mention the go guard |
| PA-W34 | Still open | `app_layout_sync.zig:281` | Unchanged | T4232 (todo P3) |
| PA-W35 | Still open | `window_sizing.zig:244`, `:252`, `:296`; `window_wndproc.zig:616` | Unchanged | T4254 (todo P3) |
| PA-W36 | Still open | `window_hero.zig:593-607`, armed `:874`; `window_wndproc.zig:560`; `Window.zig:1533` | Unchanged | T4254 (todo P3) |
| PA-W37 | Still open | `window_titles.zig:690`; `notePaneHeaderStale` `window_pane_header_cmds.zig:582-592` (re-read: the gate is still the pane's `IsWindowVisible` `:584`, not `self.occluded`); `repaintRearrangeHeaders` `window_rearrange_drag.zig:608` | Unchanged. Each header has one more button to paint (the maximize, T4540). Its glide-time cousin is PA-W43 | T4353 (todo P2) |
| PA-W38 | Still open | `window_pane_header_cmds.zig:506-509` (re-read: `getEnvVarOwned(..., "USERPROFILE")` `:509`), `:680`, `:703-712` (`GetDC` `:712`), `:757`; `window_drop_targets.zig:671` | Unchanged | T4354 (todo P3) |
| PA-W39 | Still open | `grip_frame_hold.zig:72` (file unchanged); `window_resize.zig:916-960` (re-read: `host.releaseHold()` `:952`, `host.waitCommit()` `:953`) | Unchanged | T4524 (todo P3) |
| PA-W40 | Still open | `window_divider_drag.zig:959-990` (re-read: render, `defer free`, `gutterUpload` at `:975-977`), `:1008`, `:1057` | The file's diff is 3 lines (the strip close's hover). Unchanged | T4523 (todo P3) |
| PA-W41 | Still open | `Surface.zig:505`, `:6171-6176` (re-read), freed only at `:1629-1631` | Unchanged | T4522 (todo P2) |

No item is **wrong**.

### PA-W10: the pointer-move count at HEAD

6575cf0ea5 (T4533) added one line to `updateDividerHover`
(`window_divider_drag.zig:83`): `strip_close.setHover(self,
strip_close.closeAt(self, x, y))`. `closeAt` calls `stackStripAt` (one grid
build, `window_gutters_strips.zig:1281`) and, when a strip is under the
pointer, `tuckedStrips` (a second, `:893`). Neither is inside a grid scope.

- **Cost (computed, not measured):** audit-13's 6 to 8 grid builds per pointer
  move over the window's own pixels is now 7 to 9, and 10 over a tucked strip.
  Each build also does a little more than it did: the layout is built piece by
  piece and records each row's room (`pane_stack_layout.zig:896`, T4576,
  T4586), which is one more list append per row (inferred small).
- **Regression:** yes, small, from 6575cf0ea5.
- **Fix:** unchanged from audit-13, and now worth one more build: open one
  grid scope around the `WM_MOUSEMOVE` arm and one around the `WM_SETCURSOR`
  arm, or keep the last grid until the next layout or focus change.

## Fix-commit review

### 2fe164b551 (T4607), 0726bf826e (T4606): the host and the sidebar ride the switch

- **Complete for what they name.** `resetForAdopter` takes the leaving scene
  off the tree without a commit and moves the epoch on, so every visual the
  leaving workspace made reads as gone. `handOver` clears every pointer into
  the workspace that left.
- **Timers:** `surrenderWindow` kills `window_timer_ids`
  (`window_pane_handoff.zig:103-109`, `:367`). The three new window timers not
  in that list were checked: the pane-layer fade's timer is the host's and
  must outlive the surrender; the arrival sweep and the parked-sidebar settle
  are one-shots whose handlers kill them and touch only the window that now
  owns the HWND. None can tick forever.

### 0bdffe1f4d (T4622), d1faeac530 (T4634): the 50 ms pane cross-fade

- DWM runs the opacity animation; the window thread only declares it. One
  84 ms one-shot timer drops the leaving layer. A second switch ends the
  running fade first (`pane_layer_fade.zig:106`). Clean.

### 3ac2b5089a (T4675): the hand-off veil

- Each arriving pane gets an empty window region until its picture is up. The
  34 ms timer ends itself when no pane is left veiled, and a pane whose
  picture never comes is lifted after 15 ticks (`handoff_veil.zig:43`,
  `:57-69`). Bounded at about 0.5 s per switch. Clean.

### a3b58027bf (T4664), 81a88a8c8a (T4665): the held reveal

- `restoreHandoffTick` runs on the frame clock until the terminals and the
  viewers on show are ready, at most 2 s for a cold restore and 0.5 s for a
  viewer (`restore_handoff_gate.zig:7`, `:13`). The window thread is never
  blocked. Each tick walks the active tab. Clean.

### 328e631b0f, 78ddad143c, 28faa00367: the hand-off profiler

- `handoff_profile.showLap` is called about 20 times in every layout pass
  (`window_layout.zig`, `window_stack_state.zig`). Outside an adoption it is
  one null test (`handoff_profile.zig:115`). The `paintLap`, `flatLap` and
  `deskLap` calls in every chrome paint are the same. Negligible.
- Each switch now writes about ten `log.info` lines with formatted tables
  (`app_workspace.zig:381-400`, `window_pane_handoff.zig:579-587`,
  `:613-620`). Per switch only. Inferred small; worth removing once T4643
  closes.

### 7cb37ad8c5 (T4410): headers follow their cards through a glide

- Correct as read, and paid for on every glide: see PA-W43.

### 1cf7bf5d95, 9f6f23b922, bea53a9cc4, e672eb2c53, 31ed101c18 (T4511)

- The go guard is PA-W33. `probeGrowCommit` (`window_resize.zig:874-903`)
  blocks in `waitCommit`, but only with both the resize trace and
  `grow_commit_probe.on()` set. `desk_edge_backstop.sync` compares 128 sampled
  pixels per desk paint and uploads a 1 x 128 surface only when they differ
  (`desk_edge_backstop.zig:184-215`). `cutOwedCardRegions` defers a tree
  pane's region cut; no added work. Clean apart from PA-W33.

### 6e554f9596 (T4696): a glide's clock is asked, not assumed

- `runStackSlide` now reads the clock and `FrameClock.isArmed` on every call
  (`window_stack_slide.zig:627-635`). Two cheap calls per glide plan. A
  parked workspace plans no glide (`:345-348`). Clean.

### b782f8b0b1 .. cacda5334b (T4549 to T4560): the shared button

- See PA-W14. No font, DC or buffer is created per paint: `chrome_button.spec`
  is arithmetic, and the strip close's coverage is drawn once per size
  (`strip_close.zig:251-276`).

### 2b626b9a96 (T4535): parked workspaces take the sidebar column once

- A sidebar-edge drag re-arms one settle timer per tick
  (`window_pane_sidebar.zig:443-447`), and the parked workspaces are laid out
  once when it fires. Per drag, not per move. Clean.

## New findings

### PA-W42: once an update is staged, a raw-input listener thread wakes on every mouse and keyboard event in the session for the rest of the process's life

- **Priority:** P2. **Confidence:** high on the code; the rate is computed
  from how raw input is delivered, not measured. **Regression:** yes, from
  6fca46a8f3 (T4566).
- **Where:** `src/apprt/win32/input_clock_sink.zig:69-77` (`start`),
  `:111-115` (the registration), `:128-133` (the loop), `:136-152`
  (`onInput`), `:160-163` (`sessionIdleMs`);
  `src/apprt/win32/app_update_apply.zig:506` (the caller),
  `app_msg_wndproc.zig:805` (the one-minute tick).
- **Code relied on:**

  ```zig
  // input_clock_sink.zig:111-114
  const devs = [_]RAWINPUTDEVICE{
      .{ .usUsagePage = 1, .usUsage = 2, .dwFlags = RIDEV_INPUTSINK, .hwndTarget = hwnd }, // mouse
      .{ .usUsagePage = 1, .usUsage = 6, .dwFlags = RIDEV_INPUTSINK, .hwndTarget = hwnd }, // keyboard
  };
  // app_update_apply.zig:506
  const idle = sessionIdleMs(alloc, enabled and staged);
  ```

- **What happens:** the first auto-install tick that finds an update staged
  and auto-install allowed starts a detached thread with a message-only
  window registered for mouse and keyboard raw input with `RIDEV_INPUTSINK`.
  From then on Windows posts one `WM_INPUT` to that thread for every raw
  mouse report and every key transition in the session, whichever application
  has the focus. Each one is a thread wake, a `GetRawInputData`, two atomic
  stores and a `DispatchMessageW`. Nothing ever stops the thread or removes
  the registration. The file's comment says the process "is about to end
  anyway", but the listener starts before the verdict is known, and five
  verdicts keep the process alive with it running:
  `persistence_off` (with `session-persistence` off a tick never installs, so
  the listener lives until the user quits and is never read to any effect),
  `fullscreen`, `retry_backoff`, `busy`, and the ordinary `user_active`, which
  lasts until the person has been away for 5 minutes
  (`update_auto_apply.zig:42`).
- **Cost (computed, not measured):** one wake per raw report. A mouse reports
  at its polling rate while it moves: 125 to 1000 a second for ordinary
  devices, up to 8000 for a gaming mouse. So through a working day with an
  update staged, the process takes hundreds to thousands of wakeups a second
  whenever the pointer moves anywhere, on a thread that exists to answer one
  question once a minute. The full-screen case is the worst: a game in front
  holds the install off (`fullscreen`) while its mouse runs the listener at
  the device's full rate. The thread also keeps the process from idling.
- **Fix:** start the listener only when its answer can release an install:
  when the verdict would otherwise be `user_active` and the plain
  `GetLastInputInfo` idle is short in the 50-second pattern the task names,
  never under `persistence_off`, `fullscreen`, `retry_backoff` or `busy`.
  Stop it (`RIDEV_REMOVE`, post `WM_QUIT`) when nothing is staged any more or
  the verdict leaves `user_active`. Better still, do not take every event:
  let the thread sleep and drain with `GetRawInputBuffer` a few times a
  second, which turns thousands of wakes into a handful and keeps the same
  two ticks.
- **Risk:** low. Every failure mode of the listener already falls back to
  `GetLastInputInfo`, which only makes an install wait.
- **Measure with:** context switches per second of `ghoztty.exe` with an
  update staged (debug: `GHOZTTY_UPDATE_AUTO_APPLY=1` and a staged package)
  while the mouse moves over another application, against the same build
  with nothing staged.
- **Duplicate elsewhere:** none found. T4566 is `done`; T4568 is the Mac
  check. Area C or the update owner may claim it.

### PA-W43: with pane headers on (the default), every tick of every glide runs the whole layout pass and repaints the desk, so the compositor-declared glide's quiet ticks are gone

- **Priority:** P2. **Confidence:** high on the code; the cost is quoted from
  the task. **Regression:** yes, deliberate, from 7cb37ad8c5 (T4410).
- **Where:** `src/apprt/win32/window_stack_slide.zig:1182-1188`
  (`glideAllDeclared`), `:1164-1173` (`headerQuietControl`);
  `window_desk_paint.zig:1041-1061` (`rearrangeHeadersBox`);
  `src/config/Config.zig:3433` (`macos-pane-header` defaults to `true`).
- **Code relied on:**

  ```zig
  // window_stack_slide.zig:1188
  if (!headerQuietControl() and self.rearrangeHeadersBox() != null) return false;
  ```

- **What happens:** T2828 made a glide whose every card, pane and strip face
  is declared to the compositor "quiet": DWM moves the pictures and the window
  thread lays out only at the start and at the landing. The pane headers are
  GDI painters laid by the layout pass, so on a quiet tick they stood still
  while their cards slid. T4410 fixed that by answering "not all declared"
  whenever any header shows. The pane header is on by default, so on the
  default configuration no glide is quiet any more: each tick builds a grid in
  `rearrangeHeadersBox` (through `collectPaneSlots`), then runs
  `layoutSplits`, the desk paint and every header's paint.
- **Cost (quoted from T4410, a debug build):** one sidebar glide went from
  `laid=2 quiet=129` to 121 laid ticks and `quiet=0`, with 482 header paints.
  The task's own words: "a glide under headers now repaints the desk each
  tick, as every glide did before T2828". No release number exists. Every
  fold, unfold, sidebar toggle, split arrival (T4593) and stacked-row sweep
  pays it.
- **Fix:** give the headers what the cards have. Either put each header band
  on a visual that rides its card's declared path (the strip faces already do
  this, `window_strip_faces.zig`), or keep the tick quiet and run a
  header-only pass on it: `repaintRearrangeHeaders` clipped to the headers'
  box, with no `layoutSplits` and no desk compose.
- **Risk:** medium. A header on its own visual has to agree with the GDI
  header at the landing frame, the seam T4410 closed.
- **Measure with:** `stack trace` under `GHOZTTY_STACK_TRACE` for a sidebar
  toggle on a release build: laid and quiet tick counts and the per-tick
  cost, against `GHOZTTY_TEST_HEADER_QUIET=1` on a debug build for the shape.
- **Duplicate elsewhere:** none open. T4410 is `done` and records the cost
  but files no follow-up. T4353 (PA-W37) is the title-change path, not this.

### PA-W44: up to three parked workspaces each keep their whole pane desk and every card's shadow surface

- **Priority:** P3. **Confidence:** high on the code; the bytes are computed.
  **Regression:** a deliberate memory-for-latency trade, from 78ddad143c
  (T4640) and 8f9e1f0a70 (T4658). Area M may hold the same item.
- **Where:** `src/apprt/win32/window_lifecycle.zig:815-822` (the desk is no
  longer freed on surrender), `window_pane_handoff.zig:248-261`
  (`evictIfCold`), `:208-212` (`leaveTree` -> `tree_shadow_keep.park`);
  `viewer_warm_park.zig:28` (`default_keep = 3`);
  `workspace_host.zig:265-274` (`retains`); `PaneDesk.zig:1339-1360` (what a
  desk holds), `:425` (`desk_buf`, "kept at its largest size"), `:446`
  (`comp`); `tree_shadow_keep.zig:68-77`.
- **What happens:** before T4640 a surrender freed the workspace's
  `PaneDesk`. Now a parked workspace keeps it until it falls out of the three
  most recently shown parked ones. A `PaneDesk` holds the gradient desk and
  the composed canvas at desk size (`desk_buf`, `comp`), plus the scratch
  buffers a paint or a shade fade last grew (`scratch`, `scratch_desk`,
  `scratch_grad`, `scratch_fade`, `glass_copy_buf`, the glow and light
  buffers), none of which a memo hit on return needs. Each elevated terminal
  card also keeps its shadow picture as a GPU surface while parked.
- **Cost (computed, not measured):** two desk-sized 32-bit buffers per
  retained workspace at least. At a 1700 x 1300 desk that is 2 x 8.8 MB =
  17.7 MB per workspace and about 53 MB for three, before the scratch
  buffers, plus one card-sized GPU surface per parked terminal. With four or
  more workspaces this is held for as long as the app runs.
- **What it buys (quoted):** the adoption paints from the memo instead of
  composing, "~7 ms of `a_show_tab`" (`window_lifecycle.zig:820-821`), and
  the shadow reuse saved 44-65 ms (`tree_shadow_keep.zig:8-10`).
- **Fix:** keep the win, drop the rest. On park, free the scratch buffers
  and shrink `desk_buf` to the desk in use (the gradient is rebuilt from a
  quarter-size buffer, `PaneDesk.zig:493-496`); keep only `comp` and its memo
  key. Evict on a memory-pressure or idle timer as well as on the count.
- **Risk:** low.
- **Measure with:** private bytes and dedicated GPU memory with five
  workspaces after visiting each once, against `GHOZTTY_WORKSPACE_RETAIN=0`.
- **Duplicate elsewhere:** none open. T4644 is the viewer page's container,
  not this.

### PA-W45: moving the pointer onto or off a minimized strip, or its close button, invalidates the whole window

- **Priority:** P3. **Confidence:** high on the code; the cost is inferred.
  **Regression:** the close button's half is new (6575cf0ea5, T4533); the
  strip's half is older and was never listed.
- **Where:** `src/apprt/win32/strip_close.zig:156-160` (`setHover`),
  `window_gutters_strips.zig:1426-1430` (`setStripHover`), both called per
  pointer move from `window_divider_drag.zig:81-83`.
- **Code relied on:**

  ```zig
  // strip_close.zig:156-160
  pub fn setHover(win: *Window, view: ?*PaneView) void {
      if (win.strip_close.hover == view) return;
      win.strip_close.hover = view;
      if (win.hwnd) |h| _ = w32.InvalidateRect(h, null, 0);
  }
  ```

- **What happens:** both setters are change-driven, but a change invalidates
  the whole client area to relight a strip a few dozen pixels wide or a
  button about 20 pixels square. Crossing a strip with its close button is
  up to four whole-window chrome paints (strip in, button in, button out,
  strip out): the caption, the tab bar, the desk pass, every header and every
  strip.
- **Cost (inferred, not measured):** one full `paintChromeRaw` per edge
  crossed. The desk memo and the band-reach test bound what is composed and
  uploaded, so it is paint-path CPU, not a GPU re-upload.
- **Fix:** invalidate the strip's rect (the old and the new hover), as
  `invalidateTuckedStripName` already does for a name
  (`window_gutters_strips.zig:1263`).
- **Risk:** low.
- **Duplicate elsewhere:** none found.

Candidates read and dropped: the hand-off veil's timer (bounded, above); the
pane-layer fade's timer (one-shot); the arrival fade's sweep timer (re-armed
only while a fade runs, and it exists to take a spent effect off the visual);
the scrollbar's tree-wait timer (one-shot, 500 ms); the held reveal on the
frame clock (bounded by the gate); `window_stack_sweep.postIfPending` on
every grid build (one flag test; a pending sweep is taken once);
`desk_edge_backstop.sync` on every desk paint (128 pixels compared, uploaded
on change); `adopt_redraw` (per switch, and it removed a synchronous paint of
WebView2's windows); the hand-off profiler's laps (a null test when unarmed);
`probeGrowCommit`'s `waitCommit` (trace and knob only);
`headerQuietControl` and `holdSkipped` (compiled out of a release build);
`restoreYieldStall` (debug only); the paced restore's new re-arm (launch
only); `materialUnder` per sidebar hover button (one array read);
`chrome_dc.clientClipped` (one `GetClientRect` and one `IntersectClipRect`
per off-cycle paint; it replaced an inline copy); `pane_arrival.arrivals`
per layout pass (a nested loop over at most the tab's panes).

## Checked and found clean

- **The six timers added in the area** are all one-shot or self-ending
  (Method 6). No periodic timer was added, and no timer can run on a hidden
  or display-asleep window without a user action first.
- **No thread was added on the window's hot paths.** The one new long-lived
  thread is PA-W42's.
- **No new spin or GUI-thread sleep** outside PA-W33's guard: `spinLoopHint`
  is 5 -> 5, and the one new `waitCommit` is diagnostic.
- **`tree_shadow_keep`** releases the kept surface on reuse, on eviction and
  in `Surface.deinit` (`Surface.zig:1658`); it holds a device reference only
  while a picture is kept.
- **`pane_arrival_comp`** releases every held visual and effect on landing,
  on the sweep and in `releaseWindowBoundKeepHost`
  (`window_lifecycle.zig:807`).
- **`strip_close`'s coverage buffers** are two `side x side` arrays per
  window, drawn once per size and freed with the window
  (`window_lifecycle.zig:830`).
- **The sidebar's geometry log lines** are now gated in a release build
  (`sidebar_refresh.zig:449-455`): the all-windows order string is no longer
  formatted there unless the knob is set.

**Not covered:** the viewer panes and their commits (area V), including the
warm-park policy's cost in WebView2 memory; the IPC server and
`ipc_workspaces.zig` (area I); the renderer, `gl_robust` and the
`WindowPresenter.zig` device-reset poll (area R); `src/apprt/gtk/`. Inside
the area, read only by grep for allocations and not line by line: the pane
stack rewrite (`pane_stack_pin.zig`, `pane_stack_dragged.zig`,
`pane_stack_sweep.zig`, `pane_stack_room.zig`, `pane_stack_pieces.zig`,
`pane_stack_shares.zig`, `pane_stack_state.zig`, `pane_stack_layout.zig`),
so the per-build cost of a grid after T4576 is inferred. Not read: the
update and migration files (`update_sbs.zig`, `sbs_apply_job.zig`,
`held_file.zig` beyond its thread, `portable_migrate.zig`, `msi_migrate.zig`,
`app_update_apply.zig` beyond the tick), the restore link files
(`app_restore_link.zig`, `app_restore_build.zig`, `session_link.zig`,
`app_agent_recovery.zig`, `LocalAgent.zig`), `terminal_link.zig` and
`terminal_link_target.zig`, `chrome_button.zig`, `text_button.zig`,
`settings_button.zig` (their painters were read), the UI Automation files,
`ShortcutGuideWindow.zig`, `SettingsWindow.zig`'s diff,
`app_layout_capture.zig`, `window_active.zig`, `stack_drag.zig`,
`pane_minimize.zig`. Nothing was measured: PA-W42's wake rate, PA-W43's
release cost, PA-W44's bytes and PA-W33's go-guard share all need a number,
as do the open items carried from earlier rounds. The hunt for older misses
was not repeated beyond the pointer-move arm.

## Summary

Counts over the 41 existing ids plus this round's four new ones ("fixed"
includes the incomplete ones; a "changed" id is also counted in its fixed or
open column):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| W: the win32 frontend | 20 | 4 (W08, W10, W14, W20) | 21 | 4 (W10 larger, W14 slightly smaller, W20 much smaller, W33 larger) | 0 | 4 (W42, W43, W44, W45) |

- **fixed since audit-13:** none outright. PA-W20 moved most of the way
  (T4606, T4607, T4640, T4658).
- **fixed (all rounds):** 20, of which 16 complete (PA-W01, W02, W03, W04,
  W05, W06, W07, W09, W11, W12, W13, W15, W16, W17, W18, W19) and 4
  incomplete (PA-W08: T4233; PA-W10: T4192; PA-W14: T4193; PA-W20: T4641,
  T4642, T4643, T4650, T4660).
- **still open:** 21 (PA-W21 to PA-W41).
- **changed:** 4. PA-W10 (7 to 9 grid builds per pointer move, 10 over a
  strip), PA-W14 (three inline sites gone), PA-W20 (sidebar, host, desk and
  shadows kept), PA-W33 (the go guard adds up to 3.3 ms of spin to a step).
- **wrong:** 0.
- **new:** 4. PA-W42 (P2), PA-W43 (P2), PA-W44 (P3), PA-W45 (P3).

**Regressions in the range:**

- PA-W42, from 6fca46a8f3 (T4566): the raw-input listener. Not filed.
- PA-W43, from 7cb37ad8c5 (T4410): every glide tick laid. Deliberate, cost
  recorded in T4410, no follow-up task.
- PA-W33 grown, from 1cf7bf5d95 (T4511): the go guard. Deliberate (it removed
  filmed black frames). T4231 owns the spin and does not name the guard.
- PA-W10 grown, from 6575cf0ea5 (T4533): one or two more grid builds per
  pointer move.
- PA-W44, from 78ddad143c and 8f9e1f0a70: retained memory, a deliberate
  trade.

Tracker corrections this implies:

- File PA-W42 (P2), PA-W43 (P2), PA-W44 (P3, check area M first) and PA-W45
  (P3).
- Add the go guard (`resize_burst.goGuardWait`, `window_resize.zig:674-681`)
  to T4231 (PA-W33).
- Widen T4192 (PA-W10) with the `WM_SETCURSOR` arm, as audit-13 asked, and
  with `strip_close.closeAt`. Still not in the task.
- Widen T4233 (PA-W08) with "stop the poll while suppressed". Still not in
  the task, for the third round.
- Task hygiene, front matter against the log:
  - T4362 (PA-W20c, keep the chrome host) is `todo` with `commits: []`; its
    fix landed as 2fe164b551 under T4607. Close it or point it at T4607.
  - T4361 (PA-W20b, hand the pane desk over) is `todo` with `commits: []`;
    78ddad143c (T4640) keeps the desk for a retained workspace. Close it or
    narrow it to the non-retained case.
  - T4636 and T4622 are `done` with `commits: []`; a9bfc50afc and 0bdffe1f4d
    carry them.
  - T4657 is `blocked` with `commits: []`; 435f98da1a carries it.
  - T4529 (PA-C36) is `todo` for `GHOZTTY_RESIZE_STALE_DROP`, a knob that
    31ed101c18 deleted with `comp_stale_drop.zig`. It can close as moot.
  - T4389 is `skipped` and still carries priority P1.
  - Carried, unchanged: T3973, T4453, T4454, T4455 and T3274 are `done` with
    `commits: []`; T2516, T4345 and T4420 are `blocked` with `commits: []`
    although commits have landed; T4126 and T4127 are still `todo`.
  - Fixed since audit-13: T4511 now lists a commit.
  - Carried from audit-11, still open: a `tab_title_widths.clear()` in
    `createTabFont` (`window_chrome_theme.zig:565`).

Open P0/P1 in the area: none against a PA-W id. Open P2: PA-W25 (T3867),
PA-W29 (T4125), PA-W33 (T4231), PA-W37 (T4353), PA-W41 (T4522), PA-W20's
remainder (T4361, T4362 and the T4641 family), and the new PA-W42 and PA-W43
(no task yet). Open P3: PA-W21 (T3305), PA-W22 (T3306), PA-W23 (T3307),
PA-W24 (T3866), PA-W26 (T3868), PA-W27 (T4130), PA-W28 (T4131), PA-W30
(T4187), PA-W31 (T4188), PA-W32 (T4212), PA-W34 (T4232), PA-W35 and PA-W36
(T4254), PA-W38 (T4354), PA-W39 (T4524), PA-W40 (T4523), the remainders of
PA-W08 (T4233), PA-W10 (T4192) and PA-W14 (T4193), T4181, and the new PA-W44
and PA-W45 (no task yet).

The next free id is PA-W46.
