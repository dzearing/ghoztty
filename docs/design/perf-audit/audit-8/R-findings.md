# Audit-8, area R: renderer and GPU (T4194)

- **Date:** 2026-12-08
- **Area:** R: renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device)
- **Audit:** audit-8 re-audit of `../audit-7/R-findings.md`
  (PA-R01..PA-R36)
- **Commit audited:** 5ff1a09fa7 (audit-7 was 12df5318b0)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git diff --stat 12df5318b0 5ff1a09fa7` over the area's files and
the subjects of the 25 commits in between, then the task file of every PA-R
id (`status:`, `commits:`). For every id that is not closed, the cited lines
were read again at HEAD; the `Window.zig` cites were carried across its diff
and read at the line they landed on. Nothing was built, run or measured. A
cost is marked *quoted*, *computed* or *inferred* as in audit-7. Confidence
per row: **high** = cited lines read at HEAD and the mechanism traced;
**medium** = lines read, but a runtime fact (driver, DWM, thread timing)
decides the size. Ids audit-7 already had as fixed were not traced again
line by line: their files have an empty diff, which is the evidence given.

## What moved since audit-7

25 commits, one day. They are session-service, cold-start, IPC, dialog
teardown and viewer-library work (T3012, T3023, T3024, T3026..T3031, T3047,
T4197) plus audit-7's own write-up. Inside this area:

| File | Change |
|---|---|
| everything under `src/renderer/` | **unchanged** (empty diff), `Thread.zig` included |
| `src/apprt/win32/Surface.zig`, `chrome_comp.zig`, `PaneDesk.zig`, `busy_light.zig`, `WindowPresenter.zig`, `PaneView.zig`, `pane_pool.zig`, `gl_pixel_format.zig`, `occlusion.zig`, `hero_snap_schedule.zig` | **unchanged** |
| `src/Surface.zig`, `src/font/*`, `src/termio/Termio.zig`, `termio/Thread.zig`, `termio/mailbox.zig`, `termio/message.zig`, `pkg/*` | **unchanged** |
| `src/apprt/win32/Window.zig` | +36 -8, all of it `dismissDialogs` (T3012, ec009ebdba): one helper at `:2915-2932` called from `deinit`, `surrenderWindow`, `close`, `closeNow` and `onDestroy`. No renderer or chrome-host line changed. The area's cites moved by +16 from `:2932` to `:8115`, +14 to `:25331`, +18 to `:25370`, +22 to `:25451`, +28 below |
| `src/apprt/win32/App.zig` | +32 -1: the bundled agent's version probe moved to a worker (T3027; area S). `VISIBILITY_POLL_MS` is still `:382` |
| `src/termio/Remote.zig`, `termio/bringup_signal.zig` | a bring-up bumps a signal the IPC listener waits on (T3024; area C/I). Not on a render path |

Commits that touch the area's files:

| Commit | Task | What |
|---|---|---|
| ec009ebdba | T3012 | every close path dismisses the window's dialogs through one helper |
| 3e883d1651 | T3027 | (App.zig) the version probe runs on a worker |

Task state: **no PA-R task closed.** T4064, T4065, T4066, T3090, T3091,
T3092, T3096, T3098, T3110, T3141, T3142, T3144, T3298, T3299, T3300,
T3862..T3865, T4123, T4124, T4127, T4128, T4129 and T4137 are all `todo`
with `commits: []`. T2979 stays `skipped`, T4067 `todo`, T4181 `todo`.
Audit-7 filed T4186 (PA-R35, P2) and T4187 (PA-R36 = W30 = M27, P3); both
are `todo` with no commits.

## Verdicts

Every verdict is audit-7's, unchanged. "As audit-7" in the Where column
means the cited files have an empty diff, so the line numbers stand.

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-7 | 8d2be0f7b. Unchanged file. | T2967 closed |
| R02 | **fixed** (high) | as audit-7 | Unchanged files. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:542-557`, `:1430`; `generic.zig:498`, `:607-628`, `:2398-2416` | Re-read: each pane's renderer thread still makes its own context current and builds its own shaders; `releaseAtlases` still swaps in a 1x1 texture only. | T4064, T4065 (P2), T4066 (P3), todo |
| R04 | **fixed** (high) | as audit-7 | 2cdc77abe. | T2970 closed |
| R05 | **fixed** (high) | as audit-7 | 5672c7165. | T2971 closed |
| R06 | **fixed** for uploads (high) | as audit-7 | 60ae989a0. Grow-only half is R19. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-7 | 396aac1db. Idle caveat is R20. | T2973 closed |
| R08 | **fixed** (high), hole R30 still open | as audit-7 | 6711c4e45. | T2974 closed |
| R09 | **fixed (incomplete)** (high) | `apprt/win32/Window.zig:5437-5447` (tab switch hides the old tab's panes), `:5036` (`setTabSurfacesVisible`), `:8084-8086` (`parkPaneHidden`); `PaneView.zig:354`; `OpenGL.zig:1926-1938` | Re-read `hiddenTargetsReleased`: the staging texture goes, "the swap chain stays". Still held for a pane behind a tab: the composition swap chain (T3091) and the window-presenter slot textures (T3092). | T3091, T3092 todo, P2 |
| R10 | **changed** (audit-3's verdict stands): closed as not ours (medium) | no renderer source | Nothing new. | T3110 todo, P2 |
| R11 | **fixed** for the composition path (high) | as audit-7 | face99a07e. Side effects R30 and T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-7 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement (high for the code) | as audit-7 | Unchanged. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-7 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2003-2017` | 69b5de77f6. Side effect R32 open. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/Window.zig:25963-25964` (`WM_SIZE` re-asks only when `window.occluded`), `:9098-9112` (`heroSnapTick` returns while covered or iconic); other callers `:8229`, `:26646` | d7f9df951c. Moved only; read at the new lines. | T2982 closed |
| R17 | **fixed** (high) | as audit-7 | d6732bc4da. | T2983 closed |
| R18 | **changed** (audit-6's verdict stands): larger on the composition path (high) | `OpenGL.zig:1503-1506`, `:1952-1956`; `generic.zig:2280-2286`; `storage_trim.zig:114-119`, `:27` | Re-read: an idle pane's trim frame takes the `!needs_redraw` branch into `presentLastTarget`, which returns at the skipped repeat; up to `max_attempts = 3` such frames per settle. | T3096 todo, P2 |
| R19 | **still open** (high) | `renderer/opengl/buffer.zig:114-121`, `:144-151`, `:83-90` | Re-read: both `sync` paths only ever grow `self.len` (to twice the need), and the shadow copy is sized to it. | T3098 todo, P2 |
| R20 | **still open** (high mechanism, medium size) | as audit-7 | Unchanged, still not timed. | T3141 todo, P2 |
| R21 | **still open** (high) | `OpenGL.zig:1537-1545`; `opengl/Target.zig:34-37` | Re-read: `grow_only` is on for every win32 target and `capacityFor` rounds up to a bucket. | T3142 todo, P2 |
| R22 | **still open** (high) | `apprt/win32/Surface.zig:3055-3063` (allocates when the length differs), `:3138` (flag cleared first), `:3249` (publish frees the buffer when no request is pending) | Re-read; alloc and free of a pane-sized buffer per snapshot. | T3144 todo, P2 |
| R23 | **still open** (high mechanism, medium size) | `renderer/Thread.zig:836` (`consume` on every wakeup), `:853-858` (a capped pane arms a timer and returns), `:946-949` (hidden returns); `wake_coalesce.zig:41-52` | Re-read. A hidden or capped pane still takes one loop wakeup per burst of output. | T3298 todo, P2 |
| R24 | **still open** (high) | `renderer/Thread.zig:827-830` (error return) above `:836` | Re-read: the error path returns before the flag is cleared. | T3299 todo, P3 |
| R25 | **changed**: larger (audit-7's verdict stands; nothing added this round) (medium) | `gl_comp_present.zig:440-447`, `:1184-1205`; `chrome_comp.zig:1422`, `:2284-2321` | Re-read: the pane's copy and `Present` and the chrome's `BeginDraw`/`UpdateSubresource`/`EndDraw` are on one multithread-protected device. Still untimed. | T3300 todo, P3 |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26611-26642` (`WM_ACTIVATE` -> `inUseChanged`), `:11011-11017`, `:5363-5376` (`syncPace`); `apprt/win32/Surface.zig:2114-2121`; `renderer/Thread.zig:496`, `:588`; `generic.zig:2265-2297` | Moved +14/+16/+28 in `Window.zig`; read at the new lines. A pace message still forces a frame on every pane of the active tab at each activation change. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5369-5375` (active tab only), `:5424` (`showTabIndex` does not call `syncPace`; the callers are `:5354` and `:11016`); `apprt/win32/App.zig:382` (250 ms poll) | Read at the new lines. | T3863 todo, P3; re-cite |
| R28 | **still open** (high mechanism, medium size) | `renderer/gl_comp_present.zig:452` (`pool_max = 8`), `:471-500`, `:510-514`, `:776-785` | Re-read: pooled devices are only dropped when removed. | T3864 todo, P3 |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2017-2024`, `:2120`; `apprt/win32/WindowPresenter.zig:319`, `:60` | Re-read. | T3865 todo, P3 |
| R30 | **still open** (high mechanism) | `renderer/Thread.zig:731-744` (`trimCallback` forces a frame); `OpenGL.zig:1506`, `:1952-1956`; `generic.zig:2280-2286`; `storage_trim.zig:27`, `:114-119` | Re-read; same path as R18. | T4123 todo, P2 |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2158-2172` (`snap_rbo`), `:2201-2216` (`snap_pbo`), `:1926-1938`; `apprt/win32/Surface.zig:3259-3280` | Re-read: `releaseSnapshot` frees the CPU buffer and the DIB; `hiddenTargetsReleased` does not touch the snapshot renderbuffer or pack buffer. | T4124 todo, P2 |
| R32 | **still open** (high mechanism) | `apprt/win32/Surface.zig:2003-2017`; `gl_pixel_format.zig` `choose` | Re-read: `choose` runs on every `setupGlPixelFormat`, no cache. | T4127 todo, P3 |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:352`, `:364-367`; `WindowPresenter.zig` as audit-7 | Re-read; opt-in path. | T4128 todo, P3 |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:278-279`, `:296-299`; rest as audit-7 | Re-read. | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | `apprt/win32/chrome_comp.zig:287-299` (`dirtyBounds`), `:2186-2189` (lights: one `drawRect` over the bounds), `:2284-2321`; `busy_light.zig:232-260`, `:51`; `apprt/win32/Window.zig:17105-17115` (`lightsSinkUpload`), `:17125-17142` (`deskSinkSend`), `:10776-10784` (glow bands) | Re-read. One narrowing, see below: a progress or paused light (`.bar`) has one strip, so only the default `.ring` light uploads the whole card. | T4186 todo, P2 |
| R36 | **still open** (high sequence, medium trim cost) | `apprt/win32/chrome_comp.zig:1780-1794`, `:1799-1803`, `:1808-1824`, `:1830-1834`, `:1422`; `apprt/win32/Window.zig:18895-18901`, `:25893-25896` | Re-read; `Window.zig` cites moved +14 and +28. | T4187 todo, P3 |

## Notes on individual items

### PA-R35: which lights pay it

`busy_light.strips` returns the top band alone for `shape == .bar`
(`busy_light.zig:254`) and four edge strips for `.ring`. `shapeOf`
(`:75-77`) picks `.bar` for a pane reporting progress or a pause and `.ring`
otherwise, and `PaneDesk.zig:320` defaults to `.ring`. So the whole-card
upload of audit-7 holds for the indeterminate light (an agent or a build
with no progress report, the common case); a progress bar's box is its one
top band, unless a second lit pane stretches the box. Audit-7's byte counts
are right for `.ring`. Not a change of verdict or priority.

### PA-R10, PA-R13, PA-R18, PA-R25

As audit-7; nothing in their code or tasks moved.

## Fix-commit review

No commit in the range fixes a PA-R item. The two that touch the area's
files were read for side effects:

- **ec009ebdba (T3012):** `dismissDialogs` (`Window.zig:2928-2932`) is three
  null checks on close and teardown paths. `close` now calls it once more
  before a park. No timer, no paint, no per-frame cost.
- **3e883d1651 (T3027):** the `App.zig` part adds one field, one worker
  start at init and one message case. Not on a render or present path
  (area S owns the rest).

## New findings

**None.** No line of renderer, presenter, pane-surface or chrome-host code
changed between 12df5318b0 and 5ff1a09fa7, and the `Window.zig`, `App.zig`
and `termio/Remote.zig` hunks in range add nothing that runs per frame, per
paint or on a timer. The next free id is still PA-R37.

## Checked and found clean

| Checked | Result |
|---|---|
| `Window.dismissDialogs` and its five callers | Teardown only; idempotent; each dismissal clears its own field. |
| `App.zig` version probe hunk | One worker at startup, one posted message; no GUI-thread wait added. |
| `termio/Remote.zig:867-873` | `bringup_signal.bump()` once per pane bring-up, after the flag; not a renderer wakeup. |
| Idle-trim timer (R36) after the `Window.zig` shift | `chromeIdleTrimTick` and its `WM_TIMER` case are byte-identical at `:18895-18901` and `:25893-25896`. |

## Not covered

- Nothing was measured. PA-R35's CPU share, PA-R36's trim time, PA-R20's
  first frame and PA-R25's lock wait all still need a box.
- Ids audit-7 held as fixed (R01, R02, R04..R08, R11, R12, R14, R15, R17)
  were confirmed by empty diff, not by a fresh trace of the fix.
- `bringup_signal.zig` (new, T3024) belongs to areas C and I; the dialog
  files (`RenameDialog.zig`, `BannerDialog.zig`, `MachineChooser.zig`) to
  area W; `ViewerPane.zig`, `viewer_bridge.zig`, `viewer_content.zig`
  (T3047) to area V; `LocalAgent.zig` to area S.

## Summary

Counts over the 36 existing ids:

- **fixed (all rounds):** 14 (R01, R02, R04, R05, R06, R07, R08, R09, R11,
  R12, R14, R15, R16, R17). **New this round: none.**
- **incomplete:** 1 of those 14 (R09; the remainder is T3091 and T3092)
- **still open:** 18 (R03, R19, R20, R21, R22, R23, R24, R26, R27, R28, R29,
  R30, R31, R32, R33, R34, R35, R36), all unchanged code; `Window.zig` cites
  re-pinned
- **changed:** 4 (R10, R13, R18, R25), each as audit-7 had it
- **wrong:** 0
- **new:** 0

No verdict differs from audit-7. The area had no source change in the day
between the two audits, so the open list is audit-7's list with its two new
items (R35 on T4186, R36 on T4187) now counted as open. PA-R35 is still the
one to time first; the only refinement is that it applies to the ring light,
not the progress bar.

Open P0/P1 in this area: none. PA-R20 (T3141) and PA-R35 (T4186) remain the
two that a measurement could raise to P1.
