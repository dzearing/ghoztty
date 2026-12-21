# Audit-13, area C: shared Zig core (T4356)

- **Area:** C, shared Zig core as built for Windows (`src/` outside
  `src/apprt/`, `src/viewer/` and `src/remote/`: `src/Surface.zig`,
  `src/termio/`, `src/terminal/`, `src/font/`, `src/input/`, `src/config/`,
  `src/os/`, `src/crash/`, `src/pty.zig`, the shared renderer logic
  (`renderer/Thread.zig`'s mailbox and wakeup code, `wake_coalesce.zig`), plus
  the lines of `src/renderer/` and `src/apprt/win32/` that the area's ids
  cite)
- **Date:** 2026-12-21
- **Audit: audit-13, a re-audit of `../audit-12/C-findings.md`**
  (PA-C01..PA-C35; PA-C30 was never used)
- **Commit audited:** 4f4797eecd (audit-12 was b48f1993f2).
- **Input:** `../audit-12/C-findings.md`, `../audit-12.md`, `../README.md`,
  the task files under `docs/design/windows-parity-tasks/`

**Produced by Fable 5.2 (claude-fable-5-2), one read-only auditor. Nothing was
built, run or measured.** Every verdict is from reading the code at HEAD and
the source diff since audit-12; every cost is quoted from a commit or task,
computed from the code, or inferred, and says which.

## Method

1. `git log --oneline b48f1993f2..4f4797eecd` (393 commits) limited to the
   area's paths, and `git diff --stat b48f1993f2 4f4797eecd -- src/` with
   `src/apprt`, `src/viewer` and `src/remote` excluded: 12 files,
   +853 / -24.
2. **Seven commits touch the area.** One is the fix for this area's P0:
   - e48b45e551 (T4349, PA-C35): `src/renderer/wake_coalesce.zig`,
     `src/termio/Termio.zig`, `src/Surface.zig`.

   The other six are feature or crash work: f7c2217d3b (T4511,
   `renderer/comp_stale_drop.zig` new, `renderer/OpenGL.zig`), 3a40a42a69 and
   8742edb6f0 (T4506, `renderer/gl_comp_pool.zig` new,
   `renderer/gl_comp_present.zig`), c5c7200751 (T3378, `os/stderr_sink.zig`
   new, `main_ghostty.zig`), f596dbfc69 (T3360,
   `termio/conpty_exit_gate.zig`), 335b6b1c95 (T4373, `termio/Remote.zig`).
3. Read in full: the range's diff for `src/Surface.zig`, `src/termio/`,
   `src/renderer/wake_coalesce.zig`, `src/renderer/OpenGL.zig`,
   `src/renderer/gl_comp_present.zig`, `src/main_ghostty.zig`; all of
   `renderer/comp_stale_drop.zig`; `os/stderr_sink.zig:1-250`;
   `renderer/gl_comp_pool.zig:1-60`. Then at HEAD:
   `datastruct/blocking_queue.zig:100-235` (`push`, `close`, `pop`, the drain
   iterator), `renderer/Thread.zig:468-480`, `:585-604`, `:822-880`,
   `:935-975`, `termio/Termio.zig:640-740` and `:1205-1245`,
   `renderer/OpenGL.zig:796-870`, `:1460-1485`, `:1636-1660`, `:1740-1780`,
   `renderer/gl_comp_present.zig:1155-1175` and `:1213-1250` (`begin`, `end`).
4. **Every producer of the renderer mailbox was listed again** (grep for
   `mailbox.push`, `renderer_mailbox`, `.forever`, `.instant` across `src/`,
   GTK excluded) and every push site read with the lines after it, to see
   whether it notifies and whether it can block before it does. The table is
   in the T4349 review.
5. `src/termio/Thread.zig` has no diff in the range. Its resize path
   (`handleResize` `:541`, `flushResize` `:592-600`) was read for where
   `Termio.resize` is called from and what it holds.
6. Every PA-C task file's `status:` and `commits:` read. **One closed since
   audit-12: T4349 (e48b45e551).** T4358 (the `busy_agent` stall audit-12
   linked to PA-C35) also closed, 7382a2e908: a harness fault, no product
   change. Still `todo` with no commits: T3299, T3301, T3303, T3875, T4136,
   T4188, T4211, T4212, T4213, T4216, T4236, T4237, T4253, T4348.
7. For every id that is not closed, at least one cited line was re-read at
   HEAD; the verdict table marks which ("re-read"). Cites without it rest on
   the file having no diff in the range.
8. New findings only from code changed in the range and from what a fix left.
   The rest of the area has an empty diff and was not re-hunted (see Not
   covered).

## What moved since audit-12

| File | Change | Task / commit |
|---|---|---|
| `src/renderer/wake_coalesce.zig` (+107 / -3) | `pushBestEffort` (`:86-92`): an `.instant` push that notifies the renderer directly once the mailbox is at least half full, or the push failed. `pushNotified` (`:99-103`): `.instant`, and on a full mailbox notify, then `.forever`. Four tests. The two comments T3298 left stale are corrected (`:32-45`, `:72-74`). | T4349 (e48b45e551) |
| `src/termio/Termio.zig` (+13 / -6) | The cursor-blink reset goes through `pushBestEffort` (`:1235-1239`); the three `.resize` pushes go through `pushNotified` (`:685`, `:710`, `:735`). | T4349 |
| `src/Surface.zig` (+9 / -4) | `occlusionCallback` (`:4885-4887`) and `paceCallback` (`:4900-4902`) push through `pushNotified`. | T4349 |
| `src/renderer/comp_stale_drop.zig` (new, 123), `src/renderer/OpenGL.zig` (+32) | Behind `GHOZTTY_RESIZE_STALE_DROP=1` (off by default): the composition path's wait for the swap chain's slot is also woken by the pane's `WM_SIZE`, and a frame the resize outran is dropped at once, at most one per present (`OpenGL.zig:1765-1779`). | T4511 (f7c2217d3b) |
| `src/renderer/gl_comp_pool.zig` (new, 85), `src/renderer/gl_comp_present.zig` (+35 / -8) | Each pooled D3D11 device takes at most 5 GL interop opens (`GHOZTTY_COMP_POOL_OPENS`); the pool is 24 devices, was 8. One atomic counter per device, touched at presenter init and deinit. | T4506 (3a40a42a69, 8742edb6f0) |
| `src/os/stderr_sink.zig` (new, 374), `src/main_ghostty.zig` (+21 / -2) | The Windows log's stderr leg writes with `kernel32.WriteFile` through a 256-byte buffer and retires stderr to `NUL` at the first failed write. | T3378 (c5c7200751) |
| `src/termio/conpty_exit_gate.zig` (+26) | `shouldFireAt`, a pure predicate used by the agent's exit poll. | T3360 (f596dbfc69) |
| `src/termio/Remote.zig` (+26 / -1) | `threadEnter` asks `conn.hasLivePaneFor(sid)` before an ATTACH, and logs a fresh OPEN. Once per pane open. | T4373 (335b6b1c95) |
| **No change** | `src/terminal/`, `src/font/`, `src/input/`, `src/config/`, `src/crash/`, `src/pty.zig`, `src/datastruct/`, `src/termio/Exec.zig`, `Thread.zig`, `mailbox.zig`, `stream_handler.zig`, `read_coalesce.zig`, `src/renderer/Thread.zig`, `generic.zig`, `apprt/win32/hang_watchdog.zig`, `crash_auto_send.zig`. | |

Line shifts in cited files:

- `src/Surface.zig`: +1 from `:28` (the new import), +5 from `:4883` on.
  `modsChanged`'s plain lock `:2451`; the hover dirty flag `:2619`;
  `lockPriority` `:4157`, `:4310`, `:4694`; the plain lock in the modifier
  link refresh `:4202`; the drag's `queueRender` `:6491`; the `direct_argv`
  block `:1256-1272`; `Surface.queueRender` `:3830-3832`; `focusCallback`'s
  push `:4920-4922`; config change `:2769`; font grid `:3810-3817`. (All
  re-read except the closed ids' cites, which are computed from the offset:
  C01 `:2442`, `:4175`, `:6377` re-read; C07 `:3789`; C08-C10 `:6048-6057`,
  `:6120-6150`; C17 `:2449-2473`.)
- `src/termio/Remote.zig`: +25 from `:930`. `yieldToPriorityWaiters` `:2422`;
  `slice_bytes` `:2735`; `slice_bytes_max` `:2743`; `max_bytes_per_wake`
  `:2748`; `nextDrainSlice` `:2758-2762`; the drain buffer `:2797`; the loop
  condition `:2802`.
- `src/termio/Termio.zig`: +1 from `:27`, +7 after the reset push.
- `src/apprt/win32/Surface.zig`: `keyModeSnapshot` call `:6570`, its body
  `:7830-7832`; plain `keyCallback` `:6694`, `:6739`, `:7565`, `:7764`;
  `lockPriority` `:7087`, `:7815`, `:7831`; `.min_contrast` push `:7326`;
  `.pane_backdrop` push `:7417`.
- `src/apprt/win32/App.zig` was split (T3460, T3464). `font_discovery.prewarm()`
  is `App.zig:1538`; the `announceCrashReopen()` call is `app_run.zig:310`, its
  body `app_update_apply.zig:1111`, `crash_auto_send.begin` `:1116`;
  `hang_watchdog.start` is `app_run.zig:352`.
- No shift: `termio/Exec.zig`, `stream_handler.zig`, `mailbox.zig`,
  `renderer/Thread.zig`, `renderer/generic.zig`, `font/`.

## Verdicts

Confidence is high unless a row says otherwise. "Unchanged" means the file has
no diff in the range, so audit-12's mechanism holds. Cost column: quoted (a
task's or commit's own number), computed (from constants or a count in the
code), or inferred.

| PA | Verdict | HEAD where | Evidence | Cost | Task action |
|---|---|---|---|---|---|
| C01 | fixed (dacab7bec, T3058), unchanged | `src/Surface.zig:2442`, `:4175`, `:6377` (re-read) | The range's `Surface.zig` diff is T4349 only | n/a | closed |
| C02 | fixed (74539ebe0, T3059), unchanged | `scripts/lib/PerfCounters.ps1:30` | Not re-read; no area change | n/a | closed |
| C03 | fixed (09c94632b, T3060), unchanged | `termio/Exec.zig:1621`, `:1629-1644` (start re-read) | File unchanged | quoted (T3060): batches 29.2k -> 647/s | closed |
| C04 | fixed (5059acb10, T3061), unchanged | `termio/stream_handler.zig:198-201` (re-read); `renderer/Thread.zig:969` (re-read) | Both files unchanged. The contract T3298 changed is now documented correctly (`wake_coalesce.zig:32-45`) | quoted (T3061): 31.5k/s -> 119 notifies/s | closed |
| C05 | fixed (09c94632b, T3062), unchanged | `src/pty.zig:422` | File unchanged | n/a | closed |
| C06 | fixed (fb7b961ec, T3011), unchanged | `font/WindowsFontIndex.zig:208-214`, `:384-437` | File unchanged | n/a | closed |
| C07 | fixed (fb7b961ec, T3011), line moved | `src/Surface.zig:3789`; `font/SharedGridSet.zig:195` | No diff near it | n/a | closed |
| C08 | fixed (ccc103ce7, T3064), lines moved | `src/Surface.zig:6120-6150` | No diff near it | n/a | closed |
| C09 | fixed (ccc103ce7, T3064), lines moved | `src/Surface.zig:6120-6135` | No diff near it | n/a | closed |
| C10 | fixed (ccc103ce7, T3064), lines moved | `src/Surface.zig:6048-6057` | No diff near it | n/a | closed |
| C11 | fixed (incomplete), line moved | `src/Surface.zig:6490-6491` (re-read: `try self.queueRender();` under "All roads lead to requiring a re-render") | No diff near it | inferred: one renderer wake and one re-present per unchanged drag event | T3065 closed; remainder is T4216 (todo, P3); its `:6355` is `:6491` |
| C12 | fixed (incomplete), line moved | `src/Surface.zig:2451` (re-read: plain `self.renderer_state.mutex.lock()` in `modsChanged`), `:4202` (re-read) | No diff near it | computed: 1 plain lock cycle per modifier press or release | T3066, T3099 closed; `:2451` is owned by T4212 |
| C13 | fixed (ff322a6524, T3067), unchanged | `font/shaper/harfbuzz.zig:292-327` | File unchanged | quoted (T3067) | closed |
| C14 | fixed (incomplete), unchanged | `font/shaper/run.zig:221` (re-read: `indexForCell` per cell); `font/SharedGrid.zig:238` | Files unchanged | quoted (T3067): about 400 us per cached 120x40 rebuild remains | T4211 todo P2 |
| C15 | fixed (e7edde8cb2, T3228), lines moved | `termio/Remote.zig:2735-2762`, `:2797-2802` (re-read) | The range's `Remote.zig` diff is in `threadEnter` only | quoted (T3228): 1,775 B per lock cycle | closed |
| C16 | fixed (c7ff8eab01, T3069), unchanged | `termio/stream_handler.zig:1343-1350` | File unchanged | n/a | closed |
| C17 | fixed (15c308d6c5, T3099), lines moved | `src/Surface.zig:2449-2473` | No diff near it | n/a | closed |
| C18 | fixed (incomplete), unchanged | `renderer/generic.zig:1879` (re-read: `link_matches.invalidate()`) | Remainder is C31 | see C31 | T3100 closed; T4236 |
| C19 | fixed (f77bdb51a5, T3149), line moved | `font/WindowsFontIndex.zig:190-240`; `apprt/win32/App.zig:1538` (re-read) | Font files unchanged | quoted (T3149) | closed |
| C20 | closed by decision (258f9f9123, T3141), unchanged | `renderer/generic.zig:1471`, `:1543`, `:2359-2365` | File unchanged | quoted (T3141): 1.0-1.9 ms extra on the first frame after a release, Debug | closed, not re-opened |
| C21 | still open | `termio/Exec.zig:1676` (re-read: one `processOutput` over `buf[0..filled]`); `termio/Remote.zig:2422` (re-read, still the only `yieldToPriorityWaiters` caller outside `State.zig`) | `Exec.zig` unchanged | computed: 3.9-4.6 ms hold for a 64 KiB parse | T3301 todo P3 |
| C22 | fixed (c7898d0324, T3302), unchanged in the area | `scripts/perf-baseline.ps1`, `scripts/lib/PerfCounters.ps1:30` | Not re-read. 7382a2e908 (T4358) fixed the `busy_agent` run reusing a restored pane; script only | quoted (T4358): both builds finish 3 of 3 runs in about 26 s | closed |
| C23 | still open | `termio/Exec.zig:1629-1632` (re-read); `termio/read_coalesce.zig:38-49` | Files unchanged | computed: up to 1 ms on a burst's tail | T3303 todo P3 |
| C24 | fixed (0c8c9ee8ec, T3298), unchanged | `renderer/Thread.zig:834-839`, `:864-869`, `:957-969` (re-read) | File unchanged. The hazard it left (C35) is fixed | quoted (T3298): 669 wakeups/s -> 3/s paced, 0/s minimized | closed |
| C25 | still open, lines moved | `src/Surface.zig:1256-1272` (re-read: `direct_argv`, `agentExecArgv` at `:1269`) | No diff near it | inferred: 10-30 ms once per such pane open | T3875 todo P3 |
| C26 | still open, lines moved | `apprt/win32/app_run.zig:310`, `app_update_apply.zig:1111-1116`; `crash_auto_send.zig:65-78` (re-read: `pendingAuto(a)` runs before the setting is consulted) | `crash_auto_send.zig` unchanged | inferred: 6-20 ms once per launch at about 200 files | T4136 todo P3 |
| C27 | still open, line moved | `apprt/win32/hang_watchdog.zig:37` (re-read: `poll_ms: u32 = 1_000`), `:98`; `app_run.zig:352` | `hang_watchdog.zig` unchanged | computed: +2 wakeups/s per app process | T4188 todo P3 (= PA-W31) |
| C28 | still open, lines moved | `apprt/win32/Surface.zig:6570`, `:6694`, `:7830-7832` (re-read by grep); `src/Surface.zig:4694-4695`, `:4310-4311` (re-read) | No change to the key path's locking | computed: 3 priority lock cycles per encoded key press outside Win32 Input Mode, where 1 would do | T4212 todo P3 (= PA-W32 = PA-R37) |
| C29 | still open | `font/shaper/harfbuzz.zig:321` (re-read: `face.ft_mutex.lock()`) | File unchanged. Confidence low on the cost mattering | inferred: one shape call per wait | T4213 todo P3 |
| C31 | still open, line moved | `src/Surface.zig:2619` (re-read: `dirty.hyperlink_hover = true`); `renderer/generic.zig:1879` (re-read) | No diff at either site | inferred: one viewport string and every link regex per cell crossed on a link | T4236 todo P3 |
| C32 | still open | `font/SharedGrid.zig:108-116`, `:119-123`, `:446-462` | File unchanged | inferred, as audit-10 | T4237 todo P3 |
| C33 | still open | `font/SharedGrid.zig:475-482` | File unchanged | inferred: bounded and small | T4237 todo P3 |
| C34 | still open | `font/SharedGridSet.zig:191-195`; `font/WindowsFontIndex.zig:403-432` | Files unchanged | quoted / computed as audit-11; the head start is still unmeasured | T4253 todo P3 |
| C35 | **fixed (e48b45e551, T4349)** | `renderer/wake_coalesce.zig:86-103`; `termio/Termio.zig:685`, `:710`, `:735`, `:1235-1239`; `src/Surface.zig:4885-4887`, `:4900-4902` (all read) | The un-notified producer now wakes the renderer at half full, so the mailbox cannot fill from it; the reveal, pace and resize pushes wake the renderer before they wait. See the review | computed: one renderer wakeup per 16 s of hidden output (32 messages at 2/s). quoted (T4349, `hidden-wake.ps1` B2/C2): minimized 43+ s while flooding, `+list` answers in 35 ms on restore; the reversed build times out at 15 s | T4349 done |

## Notes

- **C35's fix is complete for the freeze it described.** It closes the hazard
  at the source (the mailbox can no longer fill silently) and at five of the
  blocking push sites. The other blocking sites were left as bare `.forever`
  pushes; the review shows why they can no longer be reached with a full,
  un-notified mailbox. That argument rests on one rule, now written down in
  `wake_coalesce.zig:38-45`: no producer may push to the renderer mailbox
  without a notify.
- **C22:** audit-12.md linked baseline-12's `busy_agent` stall to PA-C35 as a
  possibility. T4358 found it was the harness (the run reused a restored
  pane), and it stalled again after T4349 landed. The link was wrong.
- **C26, C27:** the cited `App.zig` lines now live in `app_run.zig` and
  `app_update_apply.zig` (T3460, T3464). The mechanism did not move.

## Fix-commit review

### e48b45e551 (T4349): the renderer mailbox and a hidden pane

**The two helpers, line by line.**

- `pushBestEffort` (`wake_coalesce.zig:86-92`): `.instant` push; returns
  without a notify only when `len != 0 and len < max_len / 2`, that is 1..31
  of 64 (`blocking_queue.zig:182`: `max_len = bounds`). At 32 and above, and
  on a failed push (full or closed, `len == 0`), it calls `notify()` on the
  Async directly, not through the coalescing flag. A hidden pane's
  `wakeupCallback` drains the mailbox before its hidden return
  (`Thread.zig:848-849` runs before `:957`), so the 32 resets are popped and
  the count restarts.
- `pushNotified` (`:99-103`): `.instant`; if that returned 0, `notify()`,
  then `.forever`. If the renderer drains between the notify and the second
  push, the push finds room; if not, it waits on `cond_not_full`, which every
  `pop` signals while a waiter is counted (`blocking_queue.zig:200`, `:231`).
  The same shape as `StreamHandler.rendererMessageWriter`
  (`stream_handler.zig:299-325`, which still has no caller).

**Every producer of the renderer mailbox at HEAD.**

| Site | Message | Thread | Push | Notify |
|---|---|---|---|---|
| `termio/Termio.zig:1235-1239` | `.reset_cursor_blink` | IO, under the terminal lock | `pushBestEffort` (never waits) | direct, at half full or on failure |
| `termio/Termio.zig:685`, `:710`, `:735` | `.resize` | IO, terminal lock released (`:682`, `:708`, `:733` close the locked block first) | `pushNotified` | before a wait, and again after |
| `src/Surface.zig:4885-4888` | `.visible` | GUI | `pushNotified` | before a wait, then `queueRender` |
| `src/Surface.zig:4900-4903` | `.pace` | GUI | `pushNotified` | before a wait, then `queueRender` |
| `src/Surface.zig:4920-4922` | `.focus` | GUI | bare `.forever` | after the push (later in `focusCallback`) |
| `src/Surface.zig:2769`, then `:2778` | config change | GUI | bare `.forever` | after: `queueRender` |
| `src/Surface.zig:3810-3817`, then `:3824` | `.font_grid` | GUI | bare `.forever` | after: `queueRender` |
| `src/Surface.zig:7723-7724` | `.crash` | GUI | bare `.forever` | after: `queueRender` |
| `src/Surface.zig:1693`, `:1710` | `.inspector` | GUI | bare `.forever` | **none** (only `queueIo`) |
| `src/Surface.zig:2344-2350`, `:2362-2389`, `:2401-2413` | search matches | search thread | bare `.forever` | after each group; the `.selected_match` arm pushes to the surface mailbox, `.forever`, between its push and its notify (`:2371-2389`) |
| `apprt/win32/Surface.zig:7326-7331` | `.min_contrast` | GUI | bare `.forever` | after |
| `apprt/win32/Surface.zig:7417-7418` | `.pane_backdrop` | GUI | bare `.forever` | after |
| `apprt/embedded.zig:3958`, `:4397` (Mac) | `.min_contrast`, `.macos_display_id` | Mac main | bare `.forever` | after |

**Can a bare `.forever` push still wait with no wakeup coming?** No, by this
argument (inferred from the lines above, not run):

- A push that leaves the mailbox at 32 or more is followed by a notify from
  its own producer: `pushBestEffort` by construction, every other producer
  because it notifies after its push. The only pushes with no notify after
  them are `pushBestEffort` below 32 and the two `.inspector` pushes.
- So for the mailbox to be full, the push that took it from 31 to 32 has
  been followed by a notify, or is about to be (its producer is between its
  push and its notify, and none of them waits there except the search
  thread's `.selected_match`, which waits on the surface mailbox). A notify
  on the Async is not lost, and every wakeup drains the whole mailbox.
- The exceptions are the ones that already existed: a renderer thread that
  is itself stuck, and the wait-error return (`Thread.zig:828-831`, PA-R24,
  T3299), which returns before `drainMailbox`.

**What the fix costs (computed).** A hidden pane that prints is woken once per
16 s (32 resets at one per 500 ms of output). The wakeup drains 32 messages,
calls `hiddenWake`, and returns at the hidden check without building a frame.
T3298's gain (0 wakeups/s minimized) becomes 0.06/s.

**Left as it was, not filed:**

- The bare `.forever` sites above. They are safe while the rule holds. A new
  producer that pushes `.instant` without a notify would re-open PA-C35 for
  all of them at once; `pushNotified` at the GUI-thread sites (`.focus`,
  config, `.font_grid`, `.min_contrast`, `.pane_backdrop`) would make each
  safe on its own.
- Both helpers ignore `push`'s result. `BlockingQueue.push` waits on the
  condition once and returns 0 if the queue is still full after the wakeup
  (`blocking_queue.zig:117-143`), so a spurious condition wakeup drops the
  message silently. For `.visible = true` that would leave a pane hidden
  until its next visibility change. It was the same before the fix, for
  every `.forever` push in the codebase. inferred; no report of it.
- `Surface.activateInspector` / `deactivateInspector` never notify the
  renderer. Not a Windows path today.

**Tests, read not run.** The four unit tests match the helpers' branches (the
10,000-push test asserts the queue stays under 32 and that a must-arrive push
still fits). `test/win32/hidden-wake.ps1` B2/C2 holds the window minimized for
36 s after the first hold (`:189-195`) and requires a bounded `+list`
(`:199-209`). T4349 records the negative control: the reversed build fails C2.
The covered-window reveal (`applyOcclusion`) and the background-tab reveal use
the same `occlusionCallback`, so the one fix covers them; only the minimized
case is exercised.

### termio/Thread.zig and the resize path

- No diff in the range. `flushResize` (`:592-600`) calls `Termio.resize` on
  the IO thread with no lock held. Inside, the terminal lock is released
  before the `.resize` push, so an IO thread waiting in `pushNotified` holds
  nothing the renderer's drain needs.
- The IO thread debounces resizes (`handleResize`, `:541-570`), so a drag
  posts far fewer `.resize` messages than it has `WM_SIZE`s.

### f7c2217d3b (T4511): the stale-frame drop, behind `GHOZTTY_RESIZE_STALE_DROP=1`

Area R owns the files; read here for the mailbox invariant.

- **Off by default.** `comp_stale_drop.on()` is one cached optional load per
  composition frame (`OpenGL.zig:1767`); `resize_wake` is created only when
  the knob is set (`apprt/win32/Surface.zig:1084`). With the knob off the
  frame path is unchanged.
- **With it on,** the renderer thread waits in `WaitForMultipleObjects` on
  the chain's latency handle and the pane's auto-reset resize event
  (`CreateEventW(null, 0, 0, null)`). `Presenter.begin` waited on the latency
  handle alone, for at most 100 ms (`gl_comp_present.zig:1166-1168`), so the
  renderer not draining its mailbox during this wait is not new.
- **A dropped frame holds nothing.** `compBegin` returns before
  `Presenter.begin`, so the interop is not locked; `present` returns at
  `:1654`; `drawFrameEnd` drops the frame at `:812-823` and `end(false)`
  returns at once on `!self.locked`. The latency token is left unset, so the
  next frame waits for the slot again.
- **One edge, not filed:** if the pane is resized away and back to the drawn
  size between the early drop and `drawFrameEnd`'s size check, the pass
  reaches `p.end(true)` with nothing locked. `end` returns at once, so
  nothing is presented, but `comp_stale_dropped` is cleared (`:862`) and
  `tracePresent(..., true)` records a present that did not happen (`:868`).
  A trace inaccuracy and one extra permitted drop; the resize back posts its
  own frame.
- **The loop has no total deadline:** PA-C36 below.

### 3a40a42a69, 8742edb6f0 (T4506): the per-device interop cap

- `gl_comp_pool.opensCap()` reads one environment variable per presenter
  init (`gl_comp_present.zig:794`); `tryReserve` is a compare-exchange loop on
  one counter. Per pane open and close only.
- `pool_max` 8 -> 24: `pool_opens` is 24 atomics; the device cache holds up
  to 24 entries. Memory per extra live D3D11 device is area M's.

### c5c7200751 (T3378): the stderr leg

- Every Windows log line to stderr now takes `std.debug.lockStdErr`, formats
  into a 256-byte stack buffer and writes with `kernel32.WriteFile`
  (`stderr_sink.zig:144-167`). The old leg used std's writer with a 64-byte
  buffer (`main_ghostty.zig`, the removed lines), so a line of up to 256
  bytes is now one write where it was up to four (computed).
- A retired stderr costs one lock, one atomic load and one PEB compare per
  line, and no syscall (`:153-156`, `:124-126`).
- The file leg above it (`main_ghostty.zig:470-492`) is unchanged.

### f596dbfc69 (T3360), 335b6b1c95 (T4373)

- `shouldFireAt` is two comparisons, called by the agent's poll (area I).
- `hasLivePaneFor` (`remote/connection_panes.zig:296-305`) takes
  `panes_mutex` and compares the session id against every live pane, once per
  ATTACH at pane open. computed: one short lock and N string compares.

## New findings

One, in what T4511 added. The next free id after it is PA-C37.

### PA-C36 (P3): with the stale-frame drop on, each resize restarts the renderer's 100 ms slot wait, so the wait has no total bound

- **From:** f7c2217d3b (T4511). Knob-gated: `GHOZTTY_RESIZE_STALE_DROP=1`.
- **Where:** `src/renderer/OpenGL.zig:1770-1778`:
  ```zig
  while (true) {
      const w = comp_stale_drop.awaitToken(p.latency_wait, &p.latency_token, wake, 100);
      if (w != .resized) return false;
      if (comp_stale_drop.shouldDrop(w, self.frameOutlivedItsWindow(hdc), self.comp_stale_dropped)) {
  ```
  and `src/renderer/comp_stale_drop.zig:71-79` (`awaitToken`: a fresh
  `WaitForMultipleObjects` with the full timeout on every call);
  `apprt/win32/Surface.zig:6230` (`SetEvent` on every `WM_SIZE` of the pane).
- **Mechanism:** the loop leaves on the slot (`.token`), on a 100 ms timeout,
  or by dropping the frame. A resize wake that does not drop (the one drop
  per present is already spent, `comp_stale_dropped`; or the frame still fits
  the window) goes round again with a new 100 ms. The timeout that bounded
  `Presenter.begin`'s wait at 100 ms now counts from the last `WM_SIZE`, not
  from the start of the wait.
- **Trigger:** the knob on, a pane on the composition path, a held drag that
  sends that pane `WM_SIZE` more often than every 100 ms, and a swap chain
  whose latency handle is not being signalled (the chain is not being
  composed). In an ordinary drag the slot arrives within a compose, so the
  loop runs once or twice.
- **Cost:**
  - computed: each extra round is one `WaitForMultipleObjects`, one
    `GetClientRect` and one `WindowFromDC` on the renderer thread.
  - inferred: in the trigger above the renderer thread stays in the loop for
    as long as the drag keeps resizing: no frame, no mailbox drain, no
    cursor or pace timer for that pane. The IO thread's `.resize` push
    (`pushNotified`) then waits behind it once 64 messages are queued, which
    the IO thread's own debounce makes unlikely.
  - not established: whether a visible pane's chain can go without its slot
    for 100 ms during a drag. If it cannot, this is unreachable.
- **Fix shape:** take the deadline once before the loop and pass the
  remaining time to `awaitToken`; on expiry set the token and return false,
  as the timeout arm already does.
- **Priority:** P3 while the knob is off. It should be settled before T4511
  makes the drop the default.
- **Mac:** not affected (`comptime apprt.runtime != apprt.win32` returns at
  `:1766`).
- **Confidence:** high on the loop's shape; low on the trigger being
  reachable.
- **Duplicate elsewhere:** area R audits `OpenGL.zig` and may report the same
  lines.

## Checked and found clean

- **`pushBestEffort` under the terminal lock:** it never waits, and `notify`
  on the Async does not take the lock the caller holds.
- **`pushNotified` on the IO thread:** called with the terminal lock
  released at all three sites.
- **`pushNotified` on the GUI thread:** `Surface.setVisible` and `setPace`
  (`apprt/win32/Surface.zig:2154-2169`) forward changes only, so a reveal is
  one push.
- **The hidden wakeup drains before it returns:** `drainMailbox` at
  `Thread.zig:848`, the hidden return in `renderCallback` at `:957`.
- **`.reset_cursor_blink` drained 32 at a time:** each sets one flag and
  resets the cursor timer only if it is running (`Thread.zig:591-603`).
- **No other `.instant` producer of the renderer mailbox:** the grep finds
  `wake_coalesce.zig` and the caller-less `rendererMessageWriter` only.
  `renderer/generic.zig:2266` and `termio/Thread.zig:778` push to the surface
  mailbox.
- **`comp_stale_drop.on()`:** first called on the GUI thread at surface init
  (`win32/Surface.zig:1084`), before that pane's renderer thread reads it.
- **`stderr_sink.logLine`:** no allocation; the retired path makes no
  syscall.
- **`conpty_exit_gate.shouldFireAt`, the T4373 attach guard:** per poll and
  per pane open; no hot path.
- **Unchanged files:** audit-12's clean list stands.

## Not covered

- No measurement. PA-C36's trigger, PA-C34's head start, PA-C31's per-cell
  cost and PA-C32's threshold are unmeasured.
- The unchanged part of the area was not hunted again for findings missed in
  earlier rounds.
- `src/renderer/` beyond `wake_coalesce.zig`, `comp_stale_drop.zig`,
  `Thread.zig`'s wakeup, render and mailbox code and the `OpenGL.zig` and
  `gl_comp_present.zig` lines named above is area R's. T4506's device pool
  was read for per-frame cost only, not for memory.
- `src/apprt/win32/` was read only for the shifted lines C19, C26, C27 and
  C28 cite, the two mailbox pushes, `setVisible` / `setPace`, and the
  `resize_wake` lines. Whether the GUI thread holds a lock the renderer's
  drain needs when it calls `occlusionCallback` was not traced beyond
  `setVisible`.
- `src/remote/` (`hasLivePaneFor` aside), `src/cli/`, `src/build/`, the
  scripts, the Mac and GTK builds of the shared changes.

## Task hygiene

- **T4511** is `blocked` with `commits: []`, but two commits carry it
  (db7afff0e5, f7c2217d3b), the second adding product code behind a knob.
- **T4348** (Mac check for T3298, todo, P3) still has no validation criteria
  and does not mention T4349. The Mac runs the same `wake_coalesce` code and
  needs the same long-hide case (hide a flooding window past 40 s, show it).
- **T3299:** its title still cites `renderer/Thread.zig:735-738`; the return
  is `:828-831`. Since T4349 that return has a second effect: it skips
  `drainMailbox`, the one drain the new notifies rely on.
- **T4349:** complete. It left `StreamHandler.rendererMessageWriter`
  (`stream_handler.zig:299-325`) without a caller, as it was; the new doc
  comment on `pushNotified` names it as the model.
- **Line numbers in open tasks (carried and new):** T3301's `Exec.zig:1681`
  is `:1676`; T3303's `:1635-1650` is `:1629-1644`; T4136's and T4188's
  `App.zig` lines are now in `app_run.zig:310`, `:352` and
  `app_update_apply.zig:1111-1116`; T4212's are `win32/Surface.zig:6570`,
  `:6694` and `src/Surface.zig:4694-4695`; T4216's `src/Surface.zig:6355` is
  `:6491`; T4236's hover line is `src/Surface.zig:2619`.
- **Carried, unowned:** `sendOverflow`'s per-message notify
  (`termio/mailbox.zig:261-262`, re-read; file unchanged).
- **`src/apprt/win32/zig-out-perf/`** is an untracked build output directory
  inside `src/` (a `.pdb` in it matched a source grep). Not in git; it slows
  and pollutes searches of `src/`.

## Summary

Counts over the 34 existing ids (C01-C29, C31-C35) plus this round's new one,
counted as `../audit-12.md` counts them ("fixed" includes the incomplete
ones); PA-C20 is counted apart as closed by decision.

| Area | Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|---|
| C: shared Zig core | 22 | 4 (C11, C12, C14, C18) | 11 | 1 (C20: closed by decision, carried) | 0 | 1 (C36) |

- **Fixed since audit-12:** 1. PA-C35 (e48b45e551, T4349), the round's P0.
- **Fixed (all rounds):** 22. C01-C19, C22, C24, C35, of which 18 complete
  and 4 incomplete: C11 (T4216), C12 (T4212), C14 (T4211), C18 (PA-C31 /
  T4236).
- **Still open:** 11. C21 (T3301), C23 (T3303), C25 (T3875), C26 (T4136), C27
  (T4188), C28 (T4212), C29 (T4213), C31 (T4236), C32 and C33 (T4237), C34
  (T4253). No mechanism changed; seven have moved lines, two of them to new
  files.
- **Changed:** 1. C20, carried (closed by decision, T3141).
- **Wrong:** 0. (audit-12.md's guess that the `busy_agent` stall was PA-C35
  was wrong; T4358 found a harness fault. The finding itself was right, and
  T4349's negative control reproduced the freeze.)
- **New:** 1. PA-C36 (P3): with `GHOZTTY_RESIZE_STALE_DROP=1`, the renderer's
  wait for the swap chain's slot restarts its 100 ms timeout on every resize
  (`renderer/OpenGL.zig:1770-1778`).
- **Regressions from fixes:** none. T4349 trades T3298's zero wakeups for a
  hidden printing pane for one per 16 s (computed).
- **Open P0:** none. **Open P1:** none in the area. The highest open item is
  P2: C14's remainder (T4211).

Tracker corrections this implies: file PA-C36 against T4511 (or as its own
P3); add the long-hide case to T4348; record T4511's two commits.

The next free id is PA-C37.
