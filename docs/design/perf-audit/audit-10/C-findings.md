# Audit-10, area C: shared Zig core (T4218)

- **Date:** 2026-12-09
- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/`, `src/renderer/`, `src/viewer/` and `src/remote/`:
  `src/Surface.zig`, `src/termio/`, `src/terminal/`, `src/font/`,
  `src/input/`, `src/config/`, `src/os/`, `src/crash/`, `src/pty.zig`, plus
  the lines of `src/renderer/` and `src/apprt/win32/` that the area's ids
  cite)
- **Audit:** audit-10, a re-audit of `../audit-9/C-findings.md`
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/C-findings.md` (PA-C01..PA-C29), `../audit-9.md`,
  the task files under `../../windows-parity-tasks/`
- **Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor. No
  build, test or app run; every verdict below comes from reading the code at
  HEAD and the source diff since audit-9. Costs are quoted from a commit or
  task where one exists and are otherwise computed or inferred from the code,
  and say which.

**Id note.** The brief for this round gave audit-9's highest C id as PA-C30.
Audit-9's file ends at PA-C29 ("the next free id is PA-C30") and no PA-C30
exists in any audit file or task. To be safe against either reading, this
round's new ids start at **PA-C31**; PA-C30 is unused.

## Method

1. `git log --oneline f049aa58e2..2c97a82107` (44 commits) and
   `git diff --stat f049aa58e2 2c97a82107 -- src ':!src/apprt' ':!src/renderer' ':!src/viewer' ':!src/remote'`
   (12 files, +772 / -45).
2. Every PA-C task file's `status:` and `commits:` read. **Three PA-C tasks
   closed since audit-9**: T3069 (PA-C16, c7ff8eab01), T3099 (PA-C17,
   15c308d6c5) and T3100 (PA-C18, 0bc8405803). Four more closes touch the
   area without owning a PA-C id: T3070 (7e98da895c), T3075 (140e512323),
   T3090 (c7beb047fe) and T3110 (12194a466d). Still `todo` with no commits:
   T3141, T3149, T3228, T3298, T3299, T3301, T3302, T3303, T3875, T4136,
   T4188, T4211, T4212 (PA-C28) and T4213 (PA-C29). T3886 is
   `skipped(duplicate of T3080)`.
3. All six area commits' diffs were read whole, then their code at HEAD:
   `reportPwd` / `isRepeatPwd` / `rememberPwd` / `windowTitle`;
   `modsChanged`, `linkHighlightFlips`, `linkHoverEnabled`, the key-path
   block in `keyCallbackOpts`, `mouseRefreshLinks`, `linkHoverRefresh`,
   `linkAtPos`, `linkAtPin`, the mouse-move path; `Atlas.shrinkTo` / `clear`
   / `isEmpty`; all of `SharedGrid.zig` up to the tests (`AtlasTrim`,
   `getIndex`, `renderGlyph`, `trimAtlases`, `dropGlyphs`);
   `WindowsFontIndex.candidates`, `currentLocked`, `prewarm`;
   `discovery.Windows`; `CodepointResolver.getIndex`.
4. Out-of-area code read because an id or a fix depends on it:
   `renderer/link.zig` (whole diff, T3100), the T3100, T3090 and T3110 hunks
   of `renderer/generic.zig` and their surroundings (`:1846-1857`,
   `:1895-1982`, `:2030-2038`, `:2066-2096`, `:2114-2147`, `:2506-2545`),
   `terminal/render.zig:264-304` and `:632-649` (`RenderState.update`'s
   redraw decision), and Zig 0.15.2's `std/hash_map.zig` (`removeByIndex`,
   `rehash`) for PA-C33.
5. For every other id the cited lines were looked up again at HEAD.
6. Nothing was measured this turn.

## What moved since audit-9

| File | Change | Task / commit |
|---|---|---|
| `src/termio/stream_handler.zig` (+130) | `pwd_url` / `pwd_path` (`:119-120`); `reportPwd` returns early on a repeat (`:1342-1349`), remembers after `setPwd` (`:1454`), forgets on the empty URL (`:1330-1331`); pure `isRepeatPwd` (`:1877-1885`) and two tests. | T3069 (c7ff8eab01) |
| `src/Surface.zig` (+129 / -11) | `modsChanged` sets `dirty.clear` and queues a render only when `linkHighlightFlips` (`:2445-2469`); new `linkHighlightFlips` (`:2477-2484`), `linkHoverEnabled` (`:2489-2492`), one test; the key path skips the link re-match unless hovering or the predicate changed (`:4122-4140`). | T3099 (15c308d6c5) |
| `src/renderer/link.zig`, `src/renderer/generic.zig` (area R's files) | `Set.collect` / `Set.apply` / `Matches`; the renderer keeps `link_matches` across frames, invalidated on any dirty frame (`generic.zig:1854-1857`) and on config reload (`:3071`). | T3100 (0bc8405803) |
| `src/font/WindowsFontIndex.zig` (+119 / -…), `src/font/discovery.zig` (+40) | `Entry.style` read from FreeType's style flags at build (`:290-293`); `candidates` takes a `Style`, collects the matches and stable-sorts them best style first (`:155-169`); `discover` passes the descriptor's bold/italic (`discovery.zig:926`). | T3070 (7e98da895c) |
| `src/font/Atlas.zig` (+134) | `shrinkTo` (`:456-479`); `isEmpty` (`:500-504`). | T3090 (c7beb047fe), T3110 (12194a466d) |
| `src/font/SharedGrid.zig` (+254) | `AtlasTrim` policy (`:92-136`), `generation` (`:59`), `noteGrow` on the `AtlasFull` path (`:394`), `trimAtlases` (`:431-471`), `dropGlyphs` (`:475-482`). | T3090 (c7beb047fe) |
| `src/os/open.zig`, `src/os/reusable_thread.zig`, `src/crash/sentry.zig`, `WindowsFontIndex.zig:398` | `std.Thread.spawn(.{}, …)` became `thread_stack.config` (64 KiB commit, same 16 MB reserve). `os/flatpak.zig`, `font/shaper/coretext.zig`, `comp_spike_main.zig`: a waiver comment only. | T3075 (140e512323) |
| **No change** | `src/terminal/`, `src/input/`, `src/config/`, `src/pty.zig`, `src/termio/` (all but `stream_handler.zig`), `src/font/shaper/`, `src/crash/` (all but the one spawn), `hang_watchdog.zig`. | |

Line shifts since audit-9:

- `src/Surface.zig`: none before `:2438`; +65 from old `:2464`; +79 from old
  `:4071`. So C01's compares are `:2438`, `:4122`, `:6320`; `setFontSize`
  `:3736`; the KAM lock `:4104-4105`; the scroll-to-bottom lock
  `:4257-4258`; `encodeKey`'s lock `:4641-4642`; `linkAtPos` `:5935`;
  `linkHoverRefresh` `:5991`; `linkAtPin` `:6063`; the drag's `queueRender`
  `:6434`; the two `select` calls `:6577` / `:6586`.
- `src/termio/stream_handler.zig`: +8 from old `:114` (`queueRender` is
  `:197-200`); `reportPwd` is `:1311-1469`.
- `src/font/SharedGrid.zig`: +73 from old `:65`, so `getIndex`'s shared lock
  is `:238`, its exclusive lock `:244`, `hasCodepoint` `:277`,
  `renderGlyph`'s locks `:342` / `:348`.
- `src/font/WindowsFontIndex.zig`: `candidates` `:145-183` (lock `:152`),
  `refresh` `:186-191`, `currentLocked` `:193-207`, `build` `:220`,
  `shared` / `prewarm` `:388-403`.
- `src/renderer/generic.zig` (area R; +197 / -…): `idle_release_ns` `:1448`,
  `releaseFrameResources` `:1520`, `releaseFramesNow` `:1569`, the
  renderer's priority lock `:1774`, `redraw_after_release` `:2336-2340`,
  the no-redraw present `:2352-2357`, `frame.resize` `:2440`, the shaping
  cache lookups `:3905` and `:4174`.
- `src/renderer/Thread.zig`: +8 from old `:845`; `consume` is still `:836`,
  the pace block is `:861-866`, `paceDelayMs` `:1003`.
- `src/apprt/win32/Surface.zig`: +17 through the key path. `keyModeSnapshot`
  call `:6415`, the opts call `:6426`, the plain `keyCallback` `:6539`,
  `:6584`, `:7410`, `:7609`; `lockPriority` sites `:6932`, `:7660`
  (`isWin32InputMode`), `:7676` (`keyModeSnapshot`).
- `src/apprt/win32/App.zig`: `announceCrashReopen()` call `:2630`, its body
  `:14115`, `crash_auto_send.begin` `:14120`; `hang_watchdog.start` `:2672`.
- `scripts/perf-baseline.ps1` (+141 / -20, T3080): `-BusyPersistence`
  `:121`, the pty counter regex `:1237`.

## Verdicts

Confidence is "high" where the cited lines were read at HEAD and the
mechanism traced end to end. Cost column: quoted (a task's or commit's own
number), computed (from constants or a count in the code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | **fixed** (high) | `src/Surface.zig:2438`, `:4122`, `:6320`; `src/input/key_mods.zig:99-101` | dacab7bec (T3058). All three `bindingEqual` compares intact; T3099 turned the first into an early return. | n/a | T3058 stays closed. |
| C02 | **fixed** (high) | `scripts/perf-baseline.ps1` | 74539ebe0 (T3059). T3080 reworked the busy phase (three runs, median) and kept the counters. Gap stands as PA-C22. | n/a | T3059 stays closed. |
| C03 | **fixed** (high) | `termio/Exec.zig:1591`, `:1621`, `:1629-1644`, `:1674`, `:1684`; `termio/read_coalesce.zig:22-49` | 09c94632b (T3060). Empty diff. | quoted (T3060: batches 29.2k -> 647/s) | T3060 stays closed. |
| C04 | **fixed** (high) | `termio/stream_handler.zig:197-200`; `termio/Termio.zig:1106-1115`; `renderer/Thread.zig:836`; `renderer/wake_coalesce.zig:41-58` | 5059acb10 (T3061). `queueRender` moved +8, unchanged. | quoted (T3061: 31.5k/s -> 119 notifies/s) | T3061 stays closed. |
| C05 | **fixed** (high) | `src/pty.zig:422` | 09c94632b (T3062). Empty diff. | n/a | T3062 stays closed. |
| C06 | **fixed** (high) | `font/discovery.zig:917-934`; `font/WindowsFontIndex.zig:145-183`; `font/CodepointResolver.zig:170-181` | fb7b961ec (T3011). T3070 changed `candidates` (a sort, see the review); a codepoint no font covers still matches nothing and opens nothing. | n/a | T3011 stays closed. |
| C07 | **fixed** (high) | `src/Surface.zig:3736`; `font/SharedGridSet.zig:180`, `:195` | fb7b961ec (T3011). Each per-style family query now also sorts its handful of matches by style. | n/a | T3011 stays closed. |
| C08 | **fixed** (high) | `src/Surface.zig:6055`, `:6063-6093`; `terminal/hard_wrap.zig:268` | ccc103ce7 (T3064). Moved +79, code unchanged. | n/a | T3064 stays closed. |
| C09 | **fixed** (high) | `src/Surface.zig:6063-6078`; `src/input/Link.zig:58-63` | ccc103ce7 (T3064). As C08. | n/a | T3064 stays closed. |
| C10 | **fixed** (high) | `src/Surface.zig:5991-6000`, `:6370-6393` | ccc103ce7 (T3064). As C08. | n/a | T3064 stays closed. |
| C11 | **fixed (incomplete)** (high) | `terminal/Screen.zig:2428-2432`; still `src/Surface.zig:6434` (unconditional `queueRender`); `renderer/generic.zig:2352-2357` | 2288f9c7c5 (T3065). Nothing in the range touched it. The drag still queues a render on every event. | remainder, inferred: one renderer wake and one re-present per unchanged drag event | T3065 stays closed. Remainder is P3, unowned. |
| C12 | **fixed (incomplete)** (high) | `src/Surface.zig:4104-4105`, `:4257-4258`, `:4641-4642` (priority); still plain: `:2447` (`modsChanged`) and `:4149` (the link refresh) | f92d7eb517 (T3066). T3099 moved the remaining plain lock audit-9 cited (old `:4070`, now `:4149`) behind its predicate, so it runs only when a modifier change can alter a link. What is left on the key path is `modsChanged`'s own plain `mutex.lock()` at `:2447`, once per real modifier press and release. | computed: 1 plain lock cycle per modifier press or release (was 2, plus a rebuild) | T3066 and T3099 stay closed. The `:2447` lock has no owner; P3. |
| C13 | **fixed** (high) | `font/shaper/harfbuzz.zig:292-327` | ff322a6524 (T3067). File unchanged. The FreeType note is on T4213. | quoted (T3067): miss rebuild 908 -> 887 us per 120x40 | T3067 stays closed. |
| C14 | **fixed (incomplete)** (high) | `font/shaper/harfbuzz.zig:138`, `:256-278`, `:336-350`; `renderer/generic.zig:3905`, `:4174`; `font/shaper/run.zig:221-239`; `font/SharedGrid.zig:238` | ff322a6524 (T3067). Unchanged. The per-cell `getIndex` and the run hash before the cache answers remain. | quoted (T3067): about 400 us per cached 120x40 rebuild remains | T4211 (todo, P2) owns the rest. |
| C15 | **fixed (incomplete)** (high) | `termio/Remote.zig:2338`, `:2369-2398`; still `:2710`, `:2742`. `lockPriority` sites now: `apprt/ipc/core_terminal.zig:42`, `apprt/win32/Surface.zig:6932`, `:7660`, `:7676`, `renderer/generic.zig:1774`, `src/Surface.zig:4104`, `:4257`, `:4641` | 2b92c79da (T3068). `Remote.zig` unchanged. | computed: 512 lock cycles per 512 KiB wake | T3228 (todo, P2) owns the slice size. |
| C16 | **fixed** (high) | `termio/stream_handler.zig:1342-1349` (the repeat check), `:1454` (`rememberPwd`), `:1877-1885` (`isRepeatPwd`) | **c7ff8eab01 (T3069).** See its section. | inferred: a repeat is now two short compares; no syscall, no allocation, no message | T3069 closed. |
| C17 | **fixed** (high) | `src/Surface.zig:2445-2469`, `:2477-2484`, `:4122-4140` | **15c308d6c5 (T3099).** See its section. | computed: 0 rebuilds per Shift / Alt / Win press or release with the default links (was 1 each) | T3099 closed. |
| C18 | **fixed (incomplete)** (high on mechanism) | `renderer/link.zig:88-107` (`renderCellMap`), `:117-176` (`collect`), `:181-214` (`apply`); `renderer/generic.zig:1854-1857`, `:1957-1982`; the invalidating write `src/Surface.zig:2615` | **0bc8405803 (T3100).** Frames with no dirty bit reuse the matches. A mouse move to a new cell of a link still re-collects. See its section and PA-C31. | remainder, inferred: one viewport string and every link regex per cell the mouse crosses on a link | T3100 closed. Remainder is PA-C31. |
| C19 | **still open** (high) | `font/WindowsFontIndex.zig:152`, `:193-207`, `:388-403`; `font/discovery.zig:909`; `font/SharedGridSet.zig:180`, `:195` | T3070 changed `candidates`' body, not who builds the index or where the caller waits: the first query still blocks on `mutex` (`:152`) until the prewarm thread's `build` returns, and a rebuild after a font install still runs inside `currentLocked` under the caller's grid lock. | inferred (task quotes 60-75 ms) | T3149 (todo, P2); its lines move as above. |
| C20 | **still open** (high on mechanism; cost unmeasured) | `renderer/generic.zig:1448`, `:1520`, `:1569`, `:2336-2340`, `:2440`, `:2506-2545` | Mechanism unchanged. One part is smaller since T3110: a pane whose color atlas is empty keeps a 1x1 placeholder (`:2534-2545`), so the first frame after a release no longer re-uploads the 1 MB color atlas unless the grid has drawn a color glyph. | unmeasured | T3141 (todo, P2, shared with PA-R20). Note the smaller upload there. |
| C21 | **still open** (high) | `termio/Exec.zig:1581`, `:1621`, `:1641`, `:1676`; `termio/Termio.zig:1106-1115`; `termio/Remote.zig:2397` (still the only caller of `yieldToPriorityWaiters` outside `State.zig`) | Empty diff. | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 (todo, P3) as written. |
| C22 | **still open** (high) | `scripts/perf-baseline.ps1:121` (`-BusyPersistence`, an opt-in switch), `:1237` (the pty regex stops at `kb_per_s`); `termio/Exec.zig:1656` (the line also prints `coalesce_waits_per_s`) | T3080 rewrote the busy phase's repeat-and-median logic but left the default at persistence off and still does not read `coalesce_waits_per_s`. | measurement gap | T3302 (todo, P2); line is `:121` now. T3886 closed as a duplicate of T3080. |
| C23 | **still open** (high) | `termio/Exec.zig:1629-1644`; `termio/read_coalesce.zig:38-49` | Empty diff. | computed: up to 1 ms on a burst's tail | T3303 (todo, P3) as written. |
| C24 | **still open** (high on mechanism) | `renderer/Thread.zig:836`, `:861-866`, `:1003-1012`; `renderer/pace.zig:34`, `:37` | The wake path gained one call for hidden panes (`:848-854`, `hiddenWake`, T3092; area R's to judge); the coalescing and pacing lines are unchanged. | computed: up to about 2,900 empty wakes/s on a flooding capped agent pane | T3298 (todo, P2); its title still says `:744`. |
| C25 | **still open** (high on mechanism) | `src/Surface.zig:1252-1269`; `src/os/agent_exec_argv.zig:51-109`, `:179-186` | Both unchanged (`Surface.zig:1252` is above the first shift). | inferred: 10-30 ms once per such pane open | T3875 (todo, P3) as written. |
| C26 | **still open** (high on mechanism) | `src/apprt/win32/App.zig:2630`, `:14115-14120`; `crash_auto_send.zig:65-78`, `:228-232`; `src/crash/send.zig:29-35`; `src/crash/dir.zig:22-33`, `:47-63` | `crash_auto_send.zig` moved +1 (T3075's import) and its send thread now uses `thread_stack.config`; the launch-time folder listing is unchanged. | inferred: 6-20 ms once per launch at about 200 files | T4136 (todo, P3); lines as given here. |
| C27 | **still open** (high on mechanism) | `src/apprt/win32/hang_watchdog.zig:37-38`, `:79`, `:95-123`; `App.zig:2672-2673`; `src/crash/hang_detect.zig:27`, `:48-66` | `hang_watchdog.zig` unchanged; the start call moved +10. | computed: +2 wakeups/s per app process | T4188 (todo, P3; = PA-W31); its `App.zig` line is `:2672`. |
| C28 | **still open** (high) | `src/apprt/win32/Surface.zig:6415`, `:6539` (also `:6584`, `:7410`, `:7609`); `src/Surface.zig:4640-4645`, `:4257-4258` | Key path moved only. `KeyCallbackOpts` still carries no encoder options. | computed: 3 priority lock cycles per encoded key press outside Win32 Input Mode, where 1 would do | T4212 (todo, P3; = PA-W32 = PA-R37); its lines move as above. |
| C29 | **still open** (high on mechanism, low on the cost mattering) | `src/font/shaper/harfbuzz.zig:320-323`; `font/face/freetype.zig:333`, `:432` | Both files unchanged. | inferred: one shape call per wait | T4213 (todo, P3) as written. |

## Fixed this round

### PA-C16: fixed by c7ff8eab01 (T3069)

`reportPwd` (`termio/stream_handler.zig:1311`) now asks `isRepeatPwd` before
it parses anything:

```zig
if (isRepeatPwd(.{
    .seen_pwd = self.seen_pwd,
    .seen_title = self.seen_title,
    .last_url = self.pwd_url.items,
    .last_path = self.pwd_path.items,
    .current_pwd = self.terminal.getPwd(),
    .current_title = self.terminal.getTitle(),
}, url)) return;
```

A repeat needs the same URL bytes, the terminal still holding the path that
URL produced, and the title needing no work. On a repeat nothing below runs:
no `uri.parse`, no `GetComputerNameA` (`os/hostname.zig:108`), no arena, no
`WriteReq`, no `.pwd_change` message to the GUI thread. That is every cost
C16 listed. Complete.

### PA-C17: fixed by 15c308d6c5 (T3099)

`modsChanged` (`src/Surface.zig:2433-2469`) still stores the new mods for
the renderer but only forces the rebuild when a link can change:

```zig
if (!linkHighlightFlips(self.config.links, old, new)) break :flipped false;
self.renderer_state.terminal.flags.dirty.clear = true;
```

and returns without `queueRender` when nothing flipped. The key path
(`:4122-4140`) skips `mouseRefreshLinks` unless hovering turned on or off or
the same predicate flips. With the default links (hover + Ctrl/Cmd) a Shift,
Alt or Win press costs no rebuild and no link match; Ctrl still costs one
rebuild per press and one per release, which is the case where a link can
light up. Complete for what C17 described.

### PA-C18: fixed by 0bc8405803 (T3100), incomplete

The renderer keeps `link_matches` (`renderer/generic.zig:238`) and, on a
frame where a link can highlight, runs the regexes only when the cache is
not valid (`:1961-1972`), then filters per frame with `Set.apply`
(`:1973-1981`). On a frame with no dirty bit this is the whole of C18's cost
removed. What is left is that the most common hover frame *is* dirty; see
the review below and PA-C31.

## Fix-commit review

### T3069, c7ff8eab01 (PA-C16): correct and complete

- **The compare is against live state, not only the remembered URL.**
  `current_pwd` must equal `last_path`, so a terminal reset or an
  agent-pushed cwd since the last OSC 7 fails the compare and takes the full
  path (`isRepeatPwd`, `:1877-1885`). The empty URL clears both remembered
  strings (`:1330-1331`).
- **The title-follows-pwd case works.** With no program-owned title the
  repeat needs `current_title == last_path`. `windowTitle(path)` stores the
  path as the terminal title (`:1205`), so the second identical OSC 7 is a
  repeat. A path of 256 bytes or more is refused by `windowTitle` (`:1193`),
  so such a pane never takes the fast path; harmless.
- **Out of memory** in `rememberPwd` (`:1474-1485`) forgets both strings,
  which only costs the next repeat the full path.
- **New cost:** two small heap strings per pane and, per OSC 7, one
  `mem.eql` of the URL. No new work on any other escape sequence.
- **Not cached, by design:** a URL that is rejected (bad scheme, a host that
  is not local) is never remembered, so a shell on a remote host that sends
  its own hostname in OSC 7 still pays the parse, the `GetComputerNameA`
  call and a `log.warn` at every prompt (`:1384-1395`). That is once per
  prompt, a human rate; not filed.

### T3099, 15c308d6c5 (PA-C17): correct; one plain lock per modifier change remains

- **The predicate matches what the renderer reads.** The renderer uses the
  mouse mods in exactly three places: the OSC 8 test
  `state.mouse.mods.equal(inputpkg.ctrlOrSuper(.{}))`
  (`renderer/generic.zig:1902`), `canHighlight` and `apply` (both through
  `mods.equal(v)` on a link's `always_mods` / `hover_mods`), and the frame
  key hash (`:2069`). `linkHighlightFlips` (`src/Surface.zig:2477-2484`)
  tests the first two; the third only matters once a frame is being built.
  `linkAtPos` (`:5954`) and `linkAtPin` (`:6076`) use the same two tests.
- **Mouse capture:** `linkHoverEnabled` (`:2489-2492`) is compared before
  and after the change, so Shift still turns link hovering on inside a
  mouse-capturing program.
- **The mouse-move path is unchanged** (`:6320-6321`): a modifier change
  seen there still forces a link refresh whether or not it can alter a
  link. The task says so and it is rare.
- **New cost:** `linkHighlightFlips` walks `config.links` (a handful of
  entries) once under the lock in `modsChanged` and once more on the key
  path. Negligible.
- **Remains:** `modsChanged` takes a plain `mutex.lock()` (`:2447`) on every
  real modifier press and release, flip or not, to store the new mods. It
  is the last plain lock on the key path that runs without a link in play
  (see C12's row). The link-refresh lock at `:4149` is also plain but now
  runs only when a link can change.

### T3100, 0bc8405803 (PA-C18): correct, but the hover it was written for still invalidates the cache

- **Correctness of the cache.** `collect` stores every match regardless of
  mouse and mods; `apply` applies the same highlight switch the old code
  ran inside the loop. The unit test compares the two paths over seven
  mouse/mods frames. The cache is invalidated on every dirty frame, even
  one that cannot highlight (`generic.zig:1854-1857`), so text that changed
  with Ctrl up is not matched against old results, and on config reload
  (`:3071`). A failed `collect` leaves the cache invalid (`errdefer
  matches.clear()`), so the next frame retries.
- **Memory:** `link_matches` keeps its capacity for the life of the
  renderer: at most one coordinate per viewport cell per link. Small.
- **Seams** are skipped when the cache is valid (`:1927`), which removes
  the `hard_wrap.seams` walk from the critical section on those frames.
- **What it does not cover.** The invalidation test is
  `self.terminal_state.dirty != .false`, and `RenderState.update` sets
  `.full` for any screen dirty bit, not only for text
  (`terminal/render.zig:285-291`):

  ```zig
  const Int = @typeInfo(Screen.Dirty).@"struct".backing_integer.?;
  const v: Int = @bitCast(t.screens.active.dirty);
  if (v > 0) break :redraw true;
  ```

  `Screen.Dirty` has two bits, `selection` and `hyperlink_hover`
  (`terminal/Screen.zig:87-93`), and the link hover sets the second on
  every refresh that finds a link (`src/Surface.zig:2612-2615`):

  ```zig
  if (link_) |link| {
      self.renderer_state.mouse.point = pos_vp;
      self.mouse.over_link = true;
      self.renderer_state.terminal.screens.active.dirty.hyperlink_hover = true;
  ```

  A move to a new cell is always a refresh (`linkHoverRefresh`,
  `:5991-6000`: `if (!last_point.eql(s.point)) return .refresh;`). So with
  the default links, every cell the mouse crosses *on a link* with Ctrl
  held builds a frame that is fully dirty, invalidates the cache and runs
  `collect` again. Off a link, `mouse.point` stays null, `canHighlight` is
  false and nothing ran before the fix either (T2971). T3100's note that
  "Ctrl-hovering across a pane ... costs no regex work at all" therefore
  holds only for frames that arrive while the mouse rests on a link (cursor
  blink, focus, a re-present) and for `always` links on clean frames. The
  same applies to a selection drag (`dirty.selection`) while a link can
  highlight. This is PA-C31. It is a remainder, not a regression: the old
  code collected on these frames too.

### T3070, 7e98da895c (no PA id): correct; a small sort added to a cold path

- `candidates` (`font/WindowsFontIndex.zig:145-183`) now gathers the
  matching entries, stable-sorts them by `Style.score` and then duplicates
  every path as before, all under the index mutex (`:152`). For a family
  query that is a handful of entries. For a codepoint-only fallback query
  it can be hundreds ("A codepoint-only query can match hundreds of faces,
  so not insertion", `:163`): one growing pointer list and one block sort,
  next to the hundreds of `dupeZ` calls that were already there.
- This is reached only on a cache miss: `SharedGrid.getIndex`'s slow path
  (`font/SharedGrid.zig:244-252`) under the grid's exclusive lock, once per
  new (codepoint, style, presentation), and `SharedGridSet`'s per-style
  family lookups on a font change. Not a hot path; cost inferred at tens of
  microseconds beside a `Face.initFile`. Not filed.
- Fallback discovery only runs for the regular style
  (`font/CodepointResolver.zig:170`), so the sort there puts upright,
  non-bold faces first. That changes which fallback face wins for some
  codepoints (a visual change, intended), not how many faces are opened:
  the index is exact, so the first candidate still matches.
- The index build reads two style bits per face it already opened
  (`:290-293`). No added I/O.

### T3090, c7beb047fe (no PA id; area M's item): sound, with a repeating cost for large steady working sets

- **Hot paths are clean.** `getIndex`'s and `renderGlyph`'s shared-lock
  fast paths are unchanged. `trimAtlases` (`font/SharedGrid.zig:431-433`)
  is called once per frame update (`renderer/generic.zig:2035`) and returns
  after two to four atomic loads when nothing is due; the caller adds one
  `std.time.milliTimestamp()` and one more atomic load for the generation
  compare (`:2036`). The grow path adds one timestamp and one `noteGrow`.
- **The trim itself** runs on a renderer thread under the grid's exclusive
  lock: one allocation of the 512x512 texture, one free, one `@memset`,
  and a walk of the glyph map. Computed at well under a millisecond.
- **Generation handling** (area R's code, read for this review): a build
  that a trim crossed is redone (`:2122-2147`), and a draw whose cells
  predate the trim skips the atlas upload under the same shared lock the
  trim cannot cross (`:2509-2526`).
- **Cost after a trim, by design:** every renderer on that grid rebuilds
  all rows on its next frame update (`:2036-2038`), and each distinct glyph
  on screen is rasterized again, one exclusive lock cycle per glyph
  (`SharedGrid.zig:348`). Each swap-chain frame of each pane reallocates
  and re-uploads its grayscale texture. A trim is only evaluated inside a
  frame update, so on a pane that has been idle it lands on the first frame
  after the pause, which is usually the first keystroke.
- **It repeats for a working set that does not fit 512x512.** See PA-C32.
- **`dropGlyphs` leaves tombstones.** See PA-C33.

### T3110, 12194a466d (no PA id; area R/M's item): the area's half is trivially cheap

- `Atlas.isEmpty` (`font/Atlas.zig:500-504`) is three compares on the node
  list, read under the grid's shared lock (`generic.zig:2523`, `:2534`);
  nodes change only under the exclusive lock (`renderGlyph`, `trimAtlases`).
- The renderer reaches it only when the color atlas's `modified` counter
  moved since that frame last looked (`:2521-2522`), so it is not a
  per-frame lock.
- It also makes PA-C20's first frame cheaper (see C20's row).

### T3075, 140e512323 (PA-W01's remainder): no cost

Four spawn sites in the area (`os/open.zig:73`, `os/reusable_thread.zig:46`,
`crash/sentry.zig:74`, `font/WindowsFontIndex.zig:398`) pass
`thread_stack.config`, which asks Windows for a 64 KiB initial commit and
keeps the 16 MB reserve (`os/thread_stack.zig`). Nothing else changed in
those functions.

### Old note still open

`wakeupCallback` returns `.rearm` on a wait error at
`renderer/Thread.zig:827-830`, before `consume` at `:836`. Owned by T3299
(todo, P3). Lines unchanged.

## New findings

Three, all P3, all in code written by this range's fixes. PA-C30 is unused
(see the id note at the top).

### PA-C31 (P3): moving the mouse along a link with Ctrl held still re-runs every link regex per cell, because the hover marks the screen dirty and any dirty frame drops T3100's cache

- **Where:** `src/Surface.zig:2615` (`dirty.hyperlink_hover = true` on every
  refresh that finds a link; also `:6312` when the mouse leaves the
  window); `src/terminal/render.zig:285-291` (any `Screen.Dirty` bit forces
  a full redraw); `src/renderer/generic.zig:1854-1857`
  (`if (self.terminal_state.dirty != .false) { ...
  self.link_matches.invalidate(); }`).
- **Mechanism:** quoted in the T3100 review above. The cache is keyed on
  "no dirty frame since", and the hover's own bookkeeping makes the frame
  dirty although the text did not change. `dirty.selection`
  (`terminal/Screen.zig:2441`, `:2448`) does the same during a drag when an
  `always` link is configured.
- **Cost (inferred, not measured):** per cell crossed on a link, one
  viewport string with its per-byte coordinate map and one pass of every
  configured regex over it (`renderer/link.zig:127-173`), on the renderer
  thread, on top of the full row rebuild that frame already does. This is
  the same work C18 described; T3100 removed it only from clean frames.
- **Reach:** the default configuration, whenever the user Ctrl-hovers along
  a URL or path. Brief by nature (a hover lasts a second or two).
- **Fix shape:** invalidate on text change only. `RenderState.update`
  already knows why it redraws; let it report whether the reason was
  limited to the `Screen.Dirty` bits (no terminal dirty flag, no dirty row
  or page, same viewport pin, same size, same screen), and skip
  `link_matches.invalidate()` in that case. Alternatively read
  `state.terminal.screens.active.dirty` and `state.terminal.flags.dirty`
  before `update` and combine with `any_dirty`.
- **Risk:** medium-low. The danger is a missed invalidation showing a link
  underline on text that changed; the "collect once, apply per frame" test
  can be extended with a hover-only dirty frame and a text change.
- **Confidence:** high on the mechanism (all three sites read at HEAD),
  none on the size (unmeasured).

### PA-C32 (P3): an atlas whose steady working set needs more than 512x512 is emptied and re-rendered again and again, at 60 s, 2, 4, 8, 16 and then every 32 minutes for the life of the grid

- **Where:** `src/font/SharedGrid.zig:108-116` (`noteGrow`), `:119-123`
  (`due`), `:446-462` (`trimAtlases`: any atlas larger than
  `atlas_initial_size` that is due is shrunk to 512).
- **Mechanism (computed from the code):** `due` is true once `grown_at` is
  non-zero and `quiet_ms` old. A trim clears `grown_at`; the regrow that
  follows on the next frame sets it again:

  ```zig
  if (self.trimmed_from != 0 and size_new >= self.trimmed_from) {
      // Back to where it was: that trim freed nothing for long.
      const q = self.quiet_ms.load(.monotonic);
      self.quiet_ms.store(@min(q * 2, quiet_ms_max), .monotonic);
      self.trimmed_from = 0;
  }
  self.grown_at.store(@max(now_ms, 1), .monotonic);
  ```

  So a wasted trim doubles the wait but never stops the cycle: the atlas is
  again "grown and quiet" and is trimmed again when the longer period ends.
  `quiet_ms` never comes back down and is capped at 32 minutes, so the
  steady state is one trim-and-regrow every 32 minutes, after six in the
  first 63 minutes (60 + 120 + 240 + 480 + 960 + 1920 s). The task's design
  note describes the doubling; it does not say the cycle never ends.
- **Who is in that state:** any grid whose glyphs in use do not fit a
  512x512 atlas. That is not only heavy CJK use: glyph area grows with the
  square of the pixel size, so a large font or a 200% display reaches it
  with a few hundred distinct glyphs (regular, bold, italic, box drawing,
  icon fonts). The threshold was not measured.
- **Cost per wasted cycle (inferred):** for every pane on the grid, one
  full row rebuild; every distinct glyph on screen rasterized again, each
  under its own exclusive grid-lock cycle; one `Atlas.grow` (allocate the
  doubled texture and copy); and each swap-chain frame's grayscale texture
  reallocated and fully uploaded twice (once at 512 after the trim, once
  after the regrow). It lands in one frame, and on an idle pane that frame
  is the first one after the pause. The memory it frees is taken back in
  that same frame.
- **Fix shape:** remember the size the atlas regrew to after its last trim
  (a floor) and do not trim while `atlas.size` is still that size; only
  growth beyond the floor re-arms the trim. The first trim after a burst is
  kept, the periodic ones for a steady working set disappear. `AtlasTrim`
  is a pure struct with its own unit test, so the change is testable in
  the `none` lane.
- **Risk:** low. Worst case is the old behaviour (an atlas that stays
  grown) for a working set that later shrinks below the floor without ever
  growing past it.
- **Confidence:** high on the schedule (read from the code and consistent
  with the "AtlasTrim backs off" test), medium on how many users have a
  working set over 512x512, none on the per-cycle time (unmeasured).

### PA-C33 (P3): each atlas trim turns that atlas's whole glyph cache into hash-map tombstones and nothing ever cleans them

- **Where:** `src/font/SharedGrid.zig:475-482`:

  ```zig
  fn dropGlyphs(self: *SharedGrid, p: Presentation) void {
      var it = self.glyphs.iterator();
      while (it.next()) |entry| {
          // Removing marks a tombstone and never rehashes, so the iterator
          // stays valid.
          if (entry.value_ptr.presentation == p) self.glyphs.removeByPtr(entry.key_ptr);
      }
  }
  ```

- **Mechanism:** in Zig 0.15.2's `std.HashMapUnmanaged`, `removeByIndex`
  marks the slot a tombstone and does `self.available += 1`
  (`std/hash_map.zig:1226-1232`), so removed slots never push the map
  toward a grow, which is the only thing that clears tombstones other than
  an explicit `rehash` (`:1350`, whose doc comment names exactly this
  pattern: "a long-lived HashMap with repeated inserts and deletes"). A
  lookup of a key that is absent probes until it meets a never-used slot.
  Glyphs that come back after a trim reuse a tombstone on their own probe
  path; glyphs from a burst that do not come back leave theirs behind.
  After enough bursts of different text every slot is used or a tombstone
  and each cache miss scans the whole table, twice (`renderGlyph`'s shared
  lookup at `:342-345`, then `getOrPut` at `:350`).
- **Cost (inferred):** bounded and small: one pass over the map's metadata
  bytes (the capacity, a few thousand at most) per glyph-cache miss, and a
  miss is already followed by a rasterization that costs far more. Hits on
  keys in their home slot are unaffected. It only builds up across many
  trims, which are at least a minute apart.
- **Fix shape:** call `self.glyphs.rehash(ctx)` at the end of `dropGlyphs`
  when anything was removed; it runs under the exclusive lock already held
  and no pointer into the map outlives the call.
- **Risk:** very low.
- **Confidence:** high on the mechanism, low on it ever being felt.
  Recorded because the fix is one line; fold it into PA-C32's change.

## Checked and found clean

- **`isRepeatPwd`** (T3069): compares live terminal state; no stale answer
  after a reset, an agent cwd push or a title reset. See the review.
- **`linkHighlightFlips` and the renderer's three uses of the mouse mods**
  (T3099): the predicate covers every use that decides a highlight.
- **`Set.collect` / `Set.apply`** (T3100): same answers as the uncached
  path; invalidated on every dirty frame and on config reload.
- **`SharedGrid.getIndex` / `renderGlyph` fast paths** (T3090): no added
  work under the shared lock.
- **`trimAtlases` when nothing is due** (T3090): lock-free.
- **`Atlas.shrinkTo`**: allocation before any state change, so a failure
  leaves the atlas intact; `clear` zeroes the new buffer and marks it all
  modified; `resized` moves so consumers reallocate.
- **`Atlas.isEmpty`** (T3110): read under the shared lock, written under
  the exclusive one.
- **`WindowsFontIndex.candidates`' sort** (T3070): cold path only.
- **`thread_stack.config` spawns** (T3075): same function bodies.
- **Unchanged files**: audit-9's clean list stands (`Screen.select`'s early
  return, the `keyCallbackOpts` hint, `fillBuffer`, `shapeLocked`,
  `bringup_signal`, the mailbox drop paths, `crash.windows.*`,
  `send.sendOne`, `resourcesdir`, `self_exe`, `sbs_root`, `path_env`,
  `config/Config.zig`, `Exec.execCommand`, `page_pool.zig`, `PageList.zig`,
  `wake_coalesce.zig`, `read_coalesce.zig`).

## Not covered

- No measurement. PA-C31's per-cell cost, PA-C32's threshold and per-cycle
  time, PA-C20's first-frame cost, PA-C24's wake rate and PA-C26's launch
  cost are all unmeasured.
- `src/renderer/` beyond the lines listed in Method step 4 is area R's:
  `OpenGL.zig`, `gl_window_presenter.zig`, `gl_comp_present.zig`,
  `storage_trim.zig`, `opengl/buffer.zig` and `Thread.zig`'s `hiddenWake`
  were not reviewed here. The renderer half of T3090 (what a pane draws
  between another pane's trim and its own next rebuild) was read only far
  enough to see that the locking is consistent; whether a frame can show a
  missing glyph in that window is area R's question.
- `src/apprt/win32/` was read only for the shifted lines C12, C15, C26,
  C27 and C28 cite.
- The Mac and GTK builds of the shared changes were not considered.
- FreeType, HarfBuzz and Oniguruma sources were not read.
- `src/build/` and `src/cli/` were not audited.

## Task hygiene

- **T3100:** its summary says Ctrl-hovering across a pane "costs no regex
  work at all". That holds on clean frames only; the hover's own
  `hyperlink_hover` bit invalidates the cache per cell (PA-C31).
- **T3090:** its design note says a wasted trim "doubles the quiet period
  (cap 32 min)"; it should also say the trim then repeats at that period
  for as long as the working set stays above 512x512 (PA-C32).
- **T3066 / T3099:** both closed; `modsChanged`'s plain lock at
  `src/Surface.zig:2447` is the last unowned plain lock on the key path.
  Small enough to ride on T4212.
- **T3065:** the drag's unconditional `queueRender` is `src/Surface.zig:6434`
  now and still has no owner.
- **Line numbers (carried and new):** T3149 cites pre-T3070
  `WindowsFontIndex.zig` lines (now `:152`, `:193-207`, `:388-403`); T3141
  cites pre-audit-6 `generic.zig` lines (now `:1448`, `:1520`, `:1569`,
  `:2336-2340`, `:2440`); T3298's title cites `renderer/Thread.zig:744`
  (`consume` is `:836`) and T3299's `:735-738` (HEAD `:827-830`); T3301's
  title cites `Exec.zig:1681` (HEAD `:1676`) and T3303's `:1635-1650` (HEAD
  `:1629-1644`); T3302's `perf-baseline.ps1:116` is `:121`; T4136's
  `App.zig` lines are `:2630` and `:14115-14120`; T4188's is `:2672`;
  T4212's are `win32/Surface.zig:6415`, `:6539` and `Surface.zig:4640-4645`.
- **T3228:** still counts "render posts" that T3061 removed (carried from
  audit-4).
- **Orphaned note (carried):** `sendOverflow`'s per-message notify at
  `termio/mailbox.zig:261` (file unchanged).

## Summary

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 18 | 5 | 11 | 0 | 0 | 3 |

- **Fixed (all rounds):** 18. C01-C18. Newly fixed this round: C16
  (c7ff8eab01, T3069), C17 (15c308d6c5, T3099), C18 (0bc8405803, T3100).
- **Of which incomplete:** 5. C11 (the drag's `queueRender` is still
  unconditional), C12 (one plain lock per modifier change at
  `Surface.zig:2447`), C14 (per-cell `getIndex` and hashing, T4211), C15
  (the 1 KiB slice, T3228), C18 (the hover invalidates its own cache,
  PA-C31).
- **Still open:** 11. C19 (T3149), C20 (T3141), C21 (T3301), C22 (T3302),
  C23 (T3303), C24 (folded into T3298), C25 (T3875), C26 (T4136), C27
  (T4188), C28 (T4212), C29 (T4213).
- **Changed:** 0. C20's first frame uploads less since T3110 (noted in its
  row); the mechanism is the same. **Wrong:** 0.
- **New:** 3. PA-C31 (P3, a Ctrl-hover along a link still re-runs the link
  regexes per cell), PA-C32 (P3, an atlas with a steady working set over
  512x512 is re-trimmed on a doubling schedule, then every 32 minutes),
  PA-C33 (P3, `dropGlyphs` leaves tombstones in the glyph map). 32 ids in
  use (C01-C29, C31-C33; C30 unused); the next free id is PA-C34.
- **Regressions from fixes:** one new recurring cost, PA-C32, introduced by
  T3090; it trades a bounded memory saving for a periodic re-render on
  grids with a large working set. No other fix in the range adds work to a
  hot path.
- **Open P0:** none. **Open P1:** none in this area; every open item is P2
  or P3.
