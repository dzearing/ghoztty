# Audit-11, area W: the win32 frontend (T4238)

- **Area:** W, the win32 frontend (`src/apprt/win32/`: window, chrome, tab
  strip, sidebar, input, layout, message loop, timers, polls)
- **Date:** 2026-12-10
- **Audit: audit-11, a re-audit of `../audit-10/W-findings.md`**
  (PA-W01..PA-W34)
- **Commit audited:** 8d6825ed75 (audit-10 was 2c97a82107)
- **Input:** `../audit-10/W-findings.md`, `../audit-10.md`, the task files under
  `docs/design/windows-parity-tasks/`, `../audit-9/W-findings.md` for older
  cites
- **Scope:** `src/apprt/win32/` without the viewer panes (area V) and the
  renderer presenters (area R)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. Nothing
was built, run or measured. Every verdict is from reading the code at HEAD and
the source diff since audit-10; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline 2c97a82107..8d6825ed75` (65 commits) and
   `git diff --stat 2c97a82107 8d6825ed75 -- src/` (30 files, +2528 / -276).
2. Eight commits touch the area. Each diff was read in full:
   - cb15a776e1 (T3143): `Window.zig`, `caption_layout.zig`;
   - 0453ad6de3 (T3117): `Window.zig`, `tab_title_width.zig` (new, 200 lines);
   - a32359b6ee (T3144): `Surface.zig`, `hero_snap_schedule.zig`;
   - 3f7c806510 (T4240): `App.zig`, `Window.zig`, `display_state.zig` (new,
     131 lines), `win32.zig`;
   - 108c4a51cc (T3124): `chrome_comp.zig`, `PaneDesk.zig`;
   - c079004423 (T4229): `Window.zig`, `resize_burst.zig`;
   - 36e677db95 (T3122): `activity_pool.zig` (new), `activity_dial.zig`,
     `activity_machines.zig`, `activity_probe_conn.zig`, `ActivityMonitor.zig`;
   - f77bdb51a5 (T3149): only its 6 lines in `App.zig` (the rest is
     `src/font/`, area C).
3. Not read (other areas): the five viewer commits (T3114, T3115, T3145,
   T3146, T3147: `ViewerPane.zig`, `ViewerDiffProbe.zig`, `viewer_process.zig`,
   `webview2*.zig`, area V), the three renderer commits (T3112, T3141, T3142,
   area R), T3148 (agent) and T3129 (relay), both area I.
4. Task states from the task files' front matter (status, commits).
5. Every cited function was located again at HEAD by name. For every id that
   is not closed at least one cited line was re-read at HEAD; the table marks
   which ("re-read"). Cites of closed ids were moved by the line shift and not
   re-read unless a commit in the range touched them.
6. New findings: the area diff, then the code around what T4240 changed (what
   else still runs while nobody can see a window), read at HEAD.

## What moved since audit-10

**Two ids closed and one completed:**

- **PA-W18** closed by cb15a776e1 (T3143, `done`).
- **PA-W19** closed by a32359b6ee (T3144, `done`).
- **PA-W03** is now complete: its two remainders were PA-W18 and the
  per-paint title measurement, closed by 0453ad6de3 (T3117, `done`).

**Follow-up tasks closed in the range (no id changes verdict):**

| Task | Commit | What it settled |
|---|---|---|
| T3116 (PA-W02 measurement) | 8d0ff4540f, no `src/` change | Quoted from the task: resize CPU with the burst canvas is within 2% of without it (release 66.1% vs 64.7%, debug 101.5% vs 99.9%), inside the 9-20% run spread; wakeups drop (release 3694/s vs 4540/s). "T2986's CPU claim does not hold in this harness". The desk-render drop it proved by counter stands |
| T3118 (PA-W04 proof) | e864100db7, test only | Quoted: 36-37 window paints and 0 caption-painter runs over 4 s of a 10 Hz spinner in a tucked pane; both negative controls bite |
| T3119 (PA-W05 follow-up) | bd6645ebea, script only | Quoted: one unused D3D11 device wakes one driver thread 64 times a second in a bare process; "the D3D11 floor is the driver's". The present-driven part is T4243 (todo) |
| T3120 (PA-W05 follow-up) | 7818d48345, script only | Quoted: settled per-type slope -0.14 per cycle over 5 cycles. "No leak. Nothing to fix in the app" |
| T3122 (PA-W06 follow-up) | 36e677db95 | The Activity Monitor's three network workers run on one parked pool |
| T3124 (T3002 follow-up) | 108c4a51cc | The flat desk's shadow buffer gives its slack back |

**Tasks filed since audit-10 for this area's ids:** T4231 (PA-W33 = PA-V48,
todo P2), T4232 (PA-W34 = PA-I35, todo P3), T4233 (PA-W08's remainder, todo
P3). Audit-10 asked for all three.

Still `todo` with no commits: T3304, T3305, T3306, T3307, T3866, T3867, T3868,
T4125, T4130, T4131, T4181, T4187, T4188, T4192, T4193, T4212, T4231, T4232,
T4233. T4229 is `blocked` (night film) with `commits: []` although c079004423
carries its code.

Line shifts in cited files (HEAD against 2c97a82107):

- `Window.zig`: +9 from line 957 to 20884 (so `applyView` 5351 -> 5360,
  `heroSnapTick` 9098 -> 9107, `stackGrid` 13100 -> 13109,
  `chromeIdleTrimTick` 18910 -> 18919); +10 to 21058; `invalidateTabBar`
  21052 -> 21071, `invalidateCaption` 21075 -> 21099, `measureTitleText`
  21373 -> 21397, `chromeBandReach` 21847 -> 21871; +42 at the latch block
  (`growLatchGuard` 23180 -> 23222); +50 after it (`dropDeskCanvas`
  23554 -> 23604, the idle-trim dispatch 25968 -> 26018).
- `App.zig`: `pollVisibility` 1653 -> 1689, `visibilityPollParks`
  1683 -> 1720, `routeGrabLeave` 2998 -> 3035; +38 from there
  (`syncSessionLayout`'s persistence-off branch 3430 -> 3468, `showWorkspace`
  8657 -> 8695, `rearmConfigWatch` 12163 -> 12201).
- `Surface.zig`: +5 after 711, +8 after 3067, +9 after 3093, +12 after 3271
  (`keyModeSnapshot` 7675 -> 7687).
- `chrome_comp.zig`: +6 after 655 (`IdleTrim` 1156 -> 1162, `deskUpload`
  1726 -> 1732, `lightsUpload` 2149 -> 2155). `PaneDesk.zig`: +1 after 338.
- No diff: `pane_grab_handle.zig`, `PaneGrabHandle.zig`, `PaneSidebar.zig`,
  `pane_sidebar.zig`, `HeroCarousel.zig`, `hero_tile_card.zig`,
  `SettingsWindow.zig`, `config_watch.zig`, `hang_watchdog.zig`,
  `layout_writer.zig`, `session_layout.zig`, `pane_pool.zig`,
  `system_colors.zig`, `KeyStateIndicator.zig`, `sheet_workers.zig`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means no commit in
the range touched the mechanism. "Re-read" marks lines read at HEAD this round.

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| PA-W01 | fixed (90e57ab70, T2985; 140e512323, T3075), unchanged | `src/os/thread_stack.zig:30-36` | The three Activity Monitor spawn sites T3075 converted now go through `activity_pool.spawnDetached`, whose pool spawns with `thread_stack.config` (see I-findings, T3122). No new `std.Thread.spawn` in the area diff | closed |
| PA-W02 | fixed (2fe99e84f, T2986), unchanged | `Window.zig:23604` (`dropDeskCanvas`), `:23617`, `:23637` | Code unchanged. T3116 measured it: the render count drops, resize CPU does not (table above) | T2986, T3116 closed |
| PA-W03 | **fixed, now complete** (T2987; 0453ad6de3, T3117; cb15a776e1, T3143) | gate `Window.zig:21826` (re-read), `chromeBandReach` `:21871-21903` (re-read); the width cache `:22199-22225` (re-read), `tab_title_width.zig:42-97` | Both remainders audit-10 named are closed: the over-wide invalidations (PA-W18) and the per-paint `GetTextExtentPoint32W` per tab | T2987, T3117, T3143 closed |
| PA-W04 | fixed (f51045ceb, T2988), unchanged | `Window.zig:20908`, `:16197` | Code unchanged. T3118 proved it by paint count | T2988, T3118 closed |
| PA-W05 | fixed (ad3cfa61d, T2989), unchanged | `scripts/perf-baseline.ps1` | Tooling. T3120 added a per-type census slope; not re-read line by line | T2989, T3119, T3120 closed; T4243 (todo P3) |
| PA-W06 | fixed (c23205794, T2990), unchanged | `activity_sample.zig:157`, `:167` | File unchanged. Its follow-up (fresh thread per network request) is fixed by 36e677db95 (T3122) | T2990, T3122 closed |
| PA-W07 | fixed (f96c6723d6, T2991), **extended** | `App.zig:1689-1712` (`pollVisibility`, re-read), `:1720` (`visibilityPollParks`) | T4240 passes `nothingSeen()` (`:1682`: session hidden or display off) where it passed `session_hidden`, so the poll also parks while the monitor is asleep. The park log names the reason | closed |
| PA-W08 | fixed (incomplete), unchanged | `pane_grab_handle.zig:231-238` (re-read: `if (p.over_viewer) return true;` `:234`) | File unchanged. The 50 ms poll still never stops while the pointer rests over a viewer pane | T2992 closed. Remainder now has a task: **T4233** (todo P3) |
| PA-W09 | fixed (3a599e2ce9, T2993), unchanged | `system_colors.zig:84`; `Window.zig:1881` | Unchanged | closed |
| PA-W10 | fixed (incomplete), unchanged | `stackGrid` `Window.zig:13109-13114` (re-read: answers from `grid_memo`), `stackGridShifted` `:13154-13160` (re-read: always `stackGridOfTabIn`, a fresh build), its caller `:19219` | The sidebar-edge drag probe and callers outside a chrome paint still build per call | T2994 closed. Remainder T4192 (todo P3); its cite `:13131` is `:13154` |
| PA-W11 | fixed (c0141b7d82, T2995), unchanged | `PaneSidebar.zig:6083` | File unchanged | closed |
| PA-W12 | fixed (ce6ebe5701, T2996), unchanged | `Window.zig:15709` (`paintStripBandsAndNames`) | Unchanged, +9 | closed |
| PA-W13 | fixed (309269f75e, T2997), unchanged | `KeyStateIndicator.zig:356` | File unchanged | closed |
| PA-W14 | fixed (incomplete), unchanged | per-call sites `Window.zig:22371` (`CreateRoundRectRgn` per tab), `:22392`, `:21760`, `:15218` (`CreateSolidBrush`), all re-read by grep at HEAD | T3117 and T3143 edited `paintTabBar`'s measuring and the invalidations, not these | T2998 closed. Remainder T4193 (todo P3); its cites `:22297`, `:22318` are `:22371`, `:22392` |
| PA-W15 | fixed (b8d2947706, T2999), unchanged | `Window.zig:4494` | Unchanged | closed |
| PA-W16 | fixed (b96d0604d1, T3000), unchanged | `Surface.zig:1777-1795` (`.carries_format` `:1791`, re-read) | Unchanged, +5 | closed |
| PA-W17 | fixed (99efd0c58, T3095), unchanged | `sheet_workers.zig:36` | File unchanged | closed |
| PA-W18 | **fixed (cb15a776e1, T3143)** | `chromeDirtySpans` `Window.zig:21063-21067`, `invalidateTabBar` `:21071-21083`, `invalidateCaption` `:21099-21105` (all re-read); `caption_layout.zig:431-436` (`dirtySpans`) | Merged, the strip dirties `[0, band_left)` and the caption `[band_left, row end)`, the same seam `chromeBandReach` tests (`:21885`, `:21894`), so each hover reaches one painter. See "Fixed this round" | T3143 done |
| PA-W19 | **fixed (a32359b6ee, T3144)** | `Surface.zig:718` (`snap_repeating`), `:3104`, `:3276-3277`, `:3300` (all re-read); `hero_snap_schedule.zig:95-97` | A repeating capture keeps the landing buffer; `releaseSnapshot` gives it back. See "Fixed this round" | T3144 done |
| PA-W20 | still open | `Window.zig:8123` (`surrenderWindow`), `:8166` (re-read: `self.releaseWindowBound();`), `:2964`, `:8184` (`adoptWindow`), `WindowBound` `:8056`, `window_timer_ids` `:8044`; `App.zig:8695` (`showWorkspace`) | Unchanged | T3304 (todo P2) |
| PA-W21 | still open (smaller, as audit-7 left it) | `Surface.zig:1777-1800` (`parkWindow`, re-read), `takeParkedWindow` `:1804`; `pane_pool.zig:34`, `:161` | Unchanged | T3305 (todo P3) |
| PA-W22 | still open | `HeroCarousel.zig:140` (`paint`, re-read), `:326`; `hero_tile_card.zig:132` | Files unchanged | T3306 (todo P3) |
| PA-W23 | still open (smaller, as audit-7 left it) | `Window.zig:11101` (`deskFadeTick`); `PaneSidebar.zig:1148-1152` (`deskPainted`, re-read) | Unchanged | T3307 (todo P3) |
| PA-W24 | still open | `SettingsWindow.zig:2270` (`installedShells`, re-read) | File unchanged | T3866 (todo P3) |
| PA-W25 | still open | `PaneDesk.zig:3353` (`setLightsApart`), `:3368` (`sendLights`); `chrome_comp.zig:2155` (`lightsUpload`); `Window.zig:17099` (`syncLightsApart`), all located at HEAD | T3124 touched `chrome_comp.zig`'s desk and overlay buffers only; the lights surface path is the same | T3867 (todo P2) |
| PA-W26 | still open | `pane_sidebar.zig:580` (`max_items = 512`, re-read) | File unchanged | T3868 (todo P3) |
| PA-W27 | still open | `config_watch.zig:44` (`max_watched = 8`, re-read); `App.zig:12201` (`rearmConfigWatch`) | Unchanged | T4130 (todo P3) |
| PA-W28 | still open | `PaneSidebar.zig:4885-4922` (`sheenText`, start re-read) | File unchanged | T4131 (todo P3) |
| PA-W29 | still open | `chrome_comp.zig:96` (`default_on = true`), `:1732` (`deskUpload`), `:1742` (re-read: `if (self.desk_surface == null or w != self.desk_w or h != self.desk_h)`); `Window.zig:16825`, `:17084` | T3124's `fitList` trims the CPU-side `desk`/`px` lists and the flat shadow; the window-sized composition surface is untouched | T4125 (todo P2), T4181 (todo P3) |
| PA-W30 | still open | `chrome_comp.zig:1162` (`IdleTrim`), `:1188`, `:1786`, `:1814`, `:1836`; `Window.zig:18919` (`chromeIdleTrimTick`), dispatched `:26018` (re-read) | Unchanged, +6 / +9 / +50 | T4187 (todo P3) |
| PA-W31 | still open | `hang_watchdog.zig:37-38` (re-read: `poll_ms: u32 = 1_000`), `:79` (re-read: 256 KB stack); `App.zig:2709-2710` | Unchanged. T4240 does not reach it: the watchdog still wakes once a second with the display asleep | T4188 (todo P3) |
| PA-W32 | still open | `src/apprt/win32/Surface.zig:7687-7695` (`keyModeSnapshot`, re-read: `lockPriority` / `unlockPriority`) | Unchanged, +12 | T4212 (todo P3) |
| PA-W33 | still open | `Window.zig:23222-23269` (`growLatchGuard`, re-read; the spin `:23257-23263`), called `:26170`; `resize_burst.zig:173-177`, `:185-198` (`releaseWait`, re-read) | T4229 changed the span the guard predicts (first step 4.5 ms, default 3.0 ms, `resize_burst.zig:118`, `:126`), not the band or the spin. Under audit-10's uniform-phase assumption the wait's distribution does not depend on the span, so the computed cost stands | **T4231** (todo P2); its cite `:23180-23224` is `:23222-23269` |
| PA-W34 | still open, lines moved | `App.zig:3468-3469` (re-read: `session_layout.clear(gpa, self.layoutWriter());`); `session_layout.zig:672-680`; `layout_writer.zig:94` | Same code 38 lines lower | **T4232** (todo P3, = PA-I35) |

No item is **wrong**. None changed in mechanism or size.

## Fixed this round

### PA-W18 (cb15a776e1, T3143): complete

- **Was:** both invalidations dirtied `[0, 10000)` of the row, so merged
  chrome ran both band painters for any hover or label change.
- **Now:** `invalidateTabBar` stops at `chromeDirtySpans().strip_right` and
  `invalidateCaption` starts at `.caption_left`; merged both are `band_left`
  (`caption_layout.dirtySpans`, clamped to `[0, row_end]`). The two callers
  that change both halves use `invalidateChrome`: the pinned-title transition
  (`Window.zig:20889`) and `WM_SIZE` (`:26108`).
- **The seam matches the gate.** `chromeBandReach` tests the caption against
  `[band_left, client_w)` (`:21885-21888`) and the strip against
  `[0, min(band_left, client_w))` (`:21892-21900`), from the same
  `caption_layout.layout` call the invalidation uses.
- **New cost (computed):** each invalidation now runs `captionLayout()`
  (`:3490-3500`: one `layoutClientRect` and the pure layout arithmetic) where
  it built a constant rect. A spinner title invalidates ten times a second.
  Small next to the painter it skips.
- **Tests, quoted from the commit, not run here:** `chrome-paint-clip.ps1`
  sections E and F, "ALL PASS 21 on the fix, red on exactly E and F against
  the old full-row spans".

### PA-W19 (a32359b6ee, T3144): complete

- **Was:** `heroSnapPublish` freed the landing buffer after every capture and
  `snapRequest` allocated it again 150 ms later.
- **Now:** `heroSnapTick` sets `snap_repeating`; `heroSnapPublish` frees only
  when `keepLandingBuffer(request_pending, repeating)` is false;
  `releaseSnapshot` clears the flag and frees. One-shot captures (a glide, a
  drag ghost) never set the flag, so T3001's release is intact.
- **What it holds now (computed):** one tile-sized buffer per terminal tile
  for as long as its tab is in hero mode, including while the hero tab is in
  the background or the window is hidden (the heartbeat returns early at
  `Window.zig:9121` without releasing, and `releaseIdleSnapshots` skips a tab
  in hero mode, `:14492`). A tile is `thumb_w * thumb_h * 4` bytes: 220 x 110
  in `hero_math.zig`'s test case, about 97 KB. Before the fix that buffer was
  freed between captures. Not a finding at that size.
- **Tests, quoted, not run here:** `hero-mode.ps1` phase 1a counts the new
  `snap buffer alloc` debug line, "0 with the fix, 13 with the keep disabled".

### PA-W03's remainder (0453ad6de3, T3117): complete, one note

- `paintTabBar` builds a key per tab (`tab_title_width.keyFor`: a Wyhash of
  the bell prefix and the measured form of the title, plus font handle, em
  and scale) and calls `GetTextExtentPoint32W` only when the key moved
  (`Window.zig:22214-22225`). Spinner frames share a key because the hash
  skips the animated glyph.
- **Per paint now (computed):** one hash of each title and one 40-byte
  compare per tab, no GDI call for an unchanged tab. The cache is
  `64 * ~48` bytes inside `Window` (`MAX_TABS = 64`, `:461`).
- **Note, not a perf finding (inferred, confidence low):** nothing calls
  `Cache.clear`. `createTabFont` (`Window.zig:2343-2370`) deletes and
  recreates the font on a config reload; a new `window-title-font-family` at
  the same scale and em changes only the handle in the key. If GDI hands back
  the same handle value, every tab keeps the old face's width until its title
  changes. The file's own comment names handle reuse and covers it with
  `scale_bits`, which does not move in this case. A `clear()` in
  `createTabFont` removes the question.

## Review of the other commits that touched the area

### 3f7c806510 (T4240): the display asleep hides every window

- `display_state.register` subscribes the message window to
  `GUID_CONSOLE_DISPLAY_STATE`; `msgWndProc` turns `WM_POWERBROADCAST` into
  `App.onDisplayState` (`App.zig:1668-1678`), which sets `display_off` and
  runs `pollVisibility`. Every window then gets `applyView(hidden = true)`,
  the same path a locked session takes.
- **Cost removed, quoted from the commit:** "busy 46.6 -> 2.7 CPU s, resize
  289% -> 20.9%" with the display off, release build.
- **New cost:** none while lit. One registration per process, one message
  per display change.
- **Holds while parked, as read:** a layout pass or a `+split` cannot wake a
  pane while the poll is parked: `PaneView.setVisible` (`PaneView.zig:301-310`)
  holds any pane whose window is `occluded`. An activation or a restore asks
  `refreshOcclusion`, which reads `nothingSeen()` (`Window.zig:5415`).
- **Small gap, not filed (computed):** a window created while the display is
  asleep starts with `occluded = false`, so its panes present until the next
  poll tick. `App.zig:8960` re-arms the poll, which fires within 250 ms
  (`VISIBILITY_POLL_MS`), hides the window and parks again. At the ~300 ms a
  dark frame costs (quoted from the commit) that is about one frame per new
  window.
- **What it does not stop** is the window's own timers. Two of them are the
  new findings below; the third, the freeze watchdog, is PA-W31.
- **No acceptance harness** for the hide or the wake: T4241 (todo P2).

### 108c4a51cc (T3124): the flat desk's shadow fits the window

- `Overlay.fit` became the file-level `fitList` (`chrome_comp.zig:640-656`)
  and `FlatDesk.ensure` calls it for `shadow` (`:692`). Quoted from the
  commit: "~31 MB at 4K" given back on a restore from maximized.
- **Per call (computed):** `list.resize` and two compares; a no-op at an
  unchanged size. The reallocation runs only when capacity exceeds twice the
  size by 64K entries, and leaves capacity equal to the size, so a continuous
  shrink reallocates once per halving. The `GHOZTTY_DESK_KEEP_BUFFERS` read
  is inside that branch.
- No new cost on a steady window.

### c079004423 (T4229): the first drag step guards its own span

- One counter (`grow_latch_steps`, reset in `WM_ENTERSIZEMOVE`), two pure
  functions. No added syscall per step. Its effect on PA-W33 is in the table.
- The task is still `blocked` on a night film; the on-screen claim is
  unproven.

### 36e677db95 (T3122): the Activity Monitor's network threads are reused

- Reviewed in `I-findings.md` (the same commit, read from the agent-link
  side). Agreed as read: the pool parks up to 8 threads for the life of the
  app and never polls. Nothing to add from this area.

### f77bdb51a5 (T3149): `App.init` starts the font index build

- `font_discovery.prewarm()` at `App.zig:1044`, before the config loads. It
  spawns one thread with `thread_stack.config`
  (`src/font/WindowsFontIndex.zig:298`). The index itself is area C's
  (PA-C19); not reviewed here.

### a32359b6ee's `Surface.zig` diff and PA-I10

- `I-findings.md` could not confirm that `Surface.zig`'s 16-line diff left
  the bring-up readiness fields alone. It did: the whole diff is the
  `snap_repeating` field, one debug line in `snapRequest`, one assignment in
  `heroSnapTick`, the publish condition and one line in `releaseSnapshot`.

## New findings

### PA-W35: a full-screen window polls the pointer ten times a second for as long as it is full screen, seen or not

- **Priority:** P3. **Confidence:** high on the mechanism; the cost is
  computed. **From:** T2011, older than audit-1; never listed. T4240 makes it
  stand out: it is one of the timers the display-asleep hide leaves running.
- **Where:** `src/apprt/win32/Window.zig:22619` (armed), `:22627` (the only
  kill besides the tick's own `:22674`), `:22671-22731` (`fullscreenPollTick`),
  dispatched `:26013`; `src/apprt/win32/fullscreen_exit.zig:64`.
- **Code relied on:**

  ```zig
  // fullscreen_exit.zig:64
  pub const POLL_MS: u32 = 100;
  ```

  ```zig
  // Window.zig:22619
  _ = w32.SetTimer(hwnd, FULLSCREEN_POLL_TIMER_ID, fullscreen_exit.POLL_MS, null);
  ```

  ```zig
  // Window.zig:22690-22703, every tick
  if (w32.GetWindowRect(hwnd, &wr) == 0) return;
  ...
  if (w32.GetCursorPos_(&pt) != 0) {
      if (w32.WindowFromPoint(pt)) |under| {
          const root = w32.GetAncestor(under, w32.GA_ROOT) orelse under;
  ```

- **What happens:** the timer runs from `enterFullscreen` to
  `leaveFullscreen`. Nothing stops it while the window is covered, minimized,
  on a locked session or on a sleeping display, and nothing skips a tick when
  the pointer has not moved and the entry notice has expired. Each tick makes
  four window-manager calls, looks up and formats the `toggle_fullscreen`
  key (`:22720-22724`), and calls `btn.show`, which returns at once when the
  mode is hidden (`FullscreenExit.zig:103-106`).
- **Cost (computed from the code, not measured):** 10 GUI-thread wakeups a
  second per full-screen window, for as long as it is full screen. That is
  2.5 times the visibility poll T2991 parked for costing "four wakeups a
  second for the life of a minimized or locked process" (`App.zig:1705`).
- **Fix:** stop the timer when the window is hidden (in `applyOcclusion`'s
  hidden branch and on minimize) and re-arm it on the reveal. While shown,
  skip the body when `GetCursorPos` matches the last tick and the notice
  clock has passed. The poll exists because a pointer over a child pane or a
  WebView2 page sends the top-level window nothing; that reason stays.
- **Risk:** low. The re-arm must also cover a window that enters full screen
  while hidden.
- **Duplicate elsewhere:** none known.

### PA-W36: the hero carousel's 150 ms heartbeat keeps ticking while the window is hidden, where it does nothing

- **Priority:** P3. **Confidence:** high. **From:** T2982 chose to hold the
  captures and keep the timer; audit-9 noted the tick under PA-W19's driver
  ("no new finding"). PA-W19 is closed now, so the tick has no id, and T4240
  adds a state in which it runs all night.
- **Where:** `src/apprt/win32/Window.zig:9116-9121`, armed `:9358`,
  dispatched `:25965-25967`, `HERO_SNAP_INTERVAL_MS` `:358`.
- **Code relied on:**

  ```zig
  // Window.zig:9116-9121
  const hidden = self.occluded or if (self.hwnd) |h| w32.IsIconic(h) != 0 else false;
  if (hidden != self.hero_snap_held) {
      self.hero_snap_held = hidden;
      log.debug("hero snap {s} requests={}", ...);
  }
  if (hidden) return;
  ```

- **What happens:** a window whose active tab is in hero mode keeps the
  timer for as long as the tab stays that way. Hidden (covered, minimized,
  session locked, display asleep) each tick is one `IsIconic` and a return.
  Shown and quiet, each tick also calls `GetLastInputInfo` and `GetCursorPos`
  (`heroProbeForeignInput`, `:9169-9173`) and walks every tile to ask a
  schedule that mostly declines.
- **Cost (computed, not measured):** 6.7 GUI-thread wakeups a second per
  hero window while nobody can see it. The work per tick is negligible; the
  wakeups are the cost, the same class T2991 removed for the visibility poll.
- **Fix:** kill the timer when `hidden` turns true. The comment at
  `:9114-9115` already relies on the reveal's layout pass; the hero layout
  re-arms the timer at `:9358`.
- **Risk:** low to medium. Two call sites read `KillTimer`'s result as "hero
  mode just ended here" and release the snapshots only then (`:9109`,
  `:9897`). With the timer already killed while hidden, a hero mode that ends
  while hidden would skip that release, so the hidden kill needs its own flag
  rather than the timer's existence. Whether a restore from minimized always
  reaches `:9358` was inferred from the comment, not traced.
- **Duplicate elsewhere:** none known. The viewer tiles' side of the same
  heartbeat is area V's.

Candidates read and dropped: the window opened on a dark display (about one
frame, under T4240 above); `armVisibilityPoll` on every `WM_SIZE` while the
display is off (one timer arm and one poll tick per burst, then parked
again); `chromeDirtySpans` computing the caption layout per invalidation
(under PA-W18 above); the kept hero landing buffer (about 97 KB a tile);
`tabBellPrefix` evaluated twice per tab per strip paint on a cache miss;
`chromeBandReach` computing the caption layout twice per paint (`:21885`,
`:21893`; older than this range, arithmetic only); the Activity Monitor
pool's parked threads (I-findings).

## Checked and found clean

- **No `SetTimer` was added in the area diff.** `git diff` over
  `src/apprt/win32` adds none outside `ViewerPane.zig` (area V).
- **The only threads added** are the Activity Monitor pool's (bounded at 8
  parked) and the font index build (area C). Both use the 64 KB stack hint.
- **`display_state.fromMessage` reads no more than the payload it checked**
  (`data_length < 4` is refused, `display_state.zig:87`), and a failed
  registration leaves the app drawing as before.
- **A display that is only dimmed still draws** (`hides`, `:93-95`).
- **`heroSnapPublish` still frees a one-shot capture's buffer**: only
  `heroSnapTick` sets `snap_repeating`, and `exactSnapRequest` and the glide
  path do not go through it.
- **`fitList` cannot shrink below the live size**: it copies `items[0..n]`
  into an allocation of exactly `n` and falls back to keeping the old list
  when that allocation fails (`chrome_comp.zig:652-655`).
- **`growLatchGuard` still returns at once unless the step is held**
  (`Window.zig:23224`), so T4229 adds nothing outside the size loop.

**Not covered:** the viewer panes and their five commits (area V); the
renderer and its presenters (area R); `src/font/` (area C); the agent and IPC
(area I); `scripts/perf-baseline.ps1` beyond what T3116/T3119/T3120 quote;
`src/apprt/gtk/`. Cites of closed ids outside the files a commit touched were
moved by line shift and not re-read. Nothing here was measured: PA-W33's step
cost at 60 Hz, PA-W30's hitch, and the wakeup counts of PA-W35 and PA-W36
all still need a number. Beyond the diff, the hunt for older misses covered
only the window's timers that outlive visibility; the rest of the area was
not swept again.

## Summary

Counts over the 34 existing ids plus this round's two new ones (counted as
`../audit-10.md` counts them: "fixed" includes the incomplete ones):

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| W: the win32 frontend | 19 | 3 (W08, W10, W14) | 15 | 0 | 0 | 2 (W35, W36) |

- **fixed since audit-10:** 2 (PA-W18: cb15a776e1, T3143; PA-W19:
  a32359b6ee, T3144), and PA-W03 moves from incomplete to complete
  (0453ad6de3, T3117, plus T3143)
- **fixed (all rounds):** 19, of which 16 complete (PA-W01, W02, W03, W04,
  W05, W06, W07, W09, W11, W12, W13, W15, W16, W17, W18, W19) and 3
  incomplete (PA-W08: T4233; PA-W10: T4192; PA-W14: T4193)
- **still open:** 15 (PA-W20 to PA-W34)
- **changed:** 0. PA-W07's fix now also covers the display asleep (T4240);
  PA-W33's guard span moved (T4229) without moving its cost
- **wrong:** 0
- **new:** 2 (PA-W35, PA-W36; both P3, both older than this range, both
  exposed by T4240's display-asleep hide)

Regressions from a fix commit this round: none found.

Line references in open tasks that moved:

- T4231 (PA-W33): `Window.zig:23180-23224` is `:23222-23269`; the call
  `:26119` is `:26170`; `resize_burst.zig:146-171` is `:173-198`.
- T4232 (PA-W34): `App.zig:3430-3431` is `:3468-3469`.
- T4192 (PA-W10): `stackGridShifted` `Window.zig:13131` is `:13154`.
- T4193 (PA-W14): `Window.zig:22297`, `:22318` are `:22371`, `:22392`;
  `:21580-21612` moved by +24 or more (`chromeBandReach` is `:21871`).
- T4187 (PA-W30): `chrome_comp.zig` cites +6; `Window.zig:18910` is `:18919`,
  the dispatch `:25968` is `:26018`.
- T4125 / T3867 (PA-W29, PA-W25): `chrome_comp.zig` cites +6
  (`deskUpload` `:1732`, `lightsUpload` `:2155`); `Window.zig:17090` is
  `:17099`; `PaneDesk.zig` cites +1.
- T3304 (PA-W20): `Window.zig` cites +9; `App.zig:8657` is `:8695`.
- T4130 (PA-W27): `App.zig:12163` is `:12201`.
- T4212 (PA-W32): `Surface.zig:7675` is `:7687`.

Tracker corrections this implies: file PA-W35 and PA-W36 as P3 tasks (one
task would do: both are "a window timer that outlives visibility" and share
the `applyOcclusion` hook). Optional: a `tab_title_widths.clear()` in
`createTabFont` (the note under T3117). T4229's front matter has
`commits: []` while c079004423 carries its code.

Open P0/P1 in the area: none. Open P2: PA-W20 (T3304), PA-W25 (T3867),
PA-W29 (T4125), PA-W33 (T4231). Open P3: PA-W21 (T3305), PA-W22 (T3306),
PA-W23 (T3307), PA-W24 (T3866), PA-W26 (T3868), PA-W27 (T4130), PA-W28
(T4131), PA-W30 (T4187), PA-W31 (T4188), PA-W32 (T4212), PA-W34 (T4232), the
remainders of PA-W08 (T4233), PA-W10 (T4192) and PA-W14 (T4193), T4181, and
the new PA-W35 and PA-W36 (no task yet).

The next free id is PA-W37.
