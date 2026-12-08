# Audit-7, area R: renderer and GPU (T4138)

- **Date:** 2026-12-07
- **Area:** R: renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device)
- **Audit:** audit-7, a re-audit of `../audit-6/R-findings.md`
  (PA-R01..PA-R34)
- **Commit audited:** 12df5318b0 (audit-6 was 20800f5d47)

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** Every verdict comes from reading the cited code at HEAD and the
source diff of every commit that touched the area since audit-6. Nothing was
built, run or measured. A cost is marked *quoted* (from a task or commit
message), *computed* (from the code) or *inferred* (mechanism read, size not
known). Confidence per row: **high** = cited lines read at HEAD and the
mechanism traced; **medium** = lines read, but a runtime fact (driver, DWM,
thread timing) decides the size. Old cites were carried to HEAD by reading
`git diff 20800f5d47 12df5318b0` for each changed file and then reading the
line each cite landed on.

## What moved since audit-6

`git diff --stat 20800f5d47 12df5318b0`: 128 commits, almost all of them
installer, update, crash-report, viewer and chrome work outside this area.
Inside it:

| File | Change |
|---|---|
| `src/renderer/Thread.zig` | +29 at `:289-322`: `destroyMailbox` frees the payload of every message still queued before it destroys the queue, and its test (T3009). Every line below `:289` of audit-6 moved down by 29 |
| every other file under `src/renderer/` | **unchanged** (empty diff): `OpenGL.zig`, `generic.zig`, `cell.zig`, `gl_comp_present.zig`, `gl_window_presenter.zig`, `gl_robust.zig`, `storage_trim.zig`, `wake_coalesce.zig`, `opengl/*`. Their line numbers are audit-6's |
| `src/apprt/win32/Surface.zig` | +85 -15: `closeSyncEvents` and an `errdefer` in `initOnce` (`:978-987`, `:1050`, T2999); `parkWindow` parks only a window that carries a pixel format (`:1772-1795`, T3000); the key-state pill's in-use hook (T2997, area W); Report a Problem (T4113). Cites moved by +50 between `:1050` and `:2266`, by +55 to `:2304`, by +59 below |
| `src/apprt/win32/pane_pool.zig` | +22: `Closing.carries_format` (`:67-75`, `:80`, T3000) |
| `src/apprt/win32/chrome_comp.zig` | +573: the idle trim (`IdleTrim` `:1156-1194`, `armIdleTrim` `:1799-1803`, `idleTrimTick` `:1808-1824`, `trimDevice` `:1830-1834`, T4176); one draw per partial upload (`dirtyBounds` `:287-299`, callers `:1756`, `:2089`, `:2186`) and the draw ledger (T4177); the census (T4170); viewer page, backdrop, card-mirror clip and slide layers (T4094, T4095, T4151, T4152; area V) |
| `src/apprt/win32/Window.zig` | +318: `chromeIdleTrimTick` (`:18881-18887`) and its `WM_TIMER` case (`:25865-25868`); the rest is viewer placement, resize and chrome paint work (areas V, W). The area's cites moved by +30 near `:5300`, more further down |
| `src/termio/mailbox.zig`, `message.zig`, `Thread.zig` | a dropped or never-drained message frees its payload (T3009; area C owns it) |
| `WindowPresenter.zig`, `PaneView.zig`, `gl_pixel_format.zig`, `occlusion.zig`, `hero_snap_schedule.zig`, `src/Surface.zig`, `src/font/*`, `termio/Termio.zig` | unchanged |

Commits that touch the area:

| Commit | Task | What |
|---|---|---|
| b7a35b8f71 | T3009 (PA-M09) | a mailbox destroyed with messages still queued frees their payloads |
| b96d0604d1 | T3000 (PA-W16) | a closed pane window on the default path is destroyed, not parked |
| b8d2947706 | T2999 | a pane that fails to open closes its two sync events |
| faf63a7b37 | T4176 | an idle window's chrome host commits twice and trims the shared device |
| 75fab0af7e | T4177 | a partial chrome upload is one draw over the bounds of its rectangles |
| 04cb6f3a8b | T4170 | per-layer census of the chrome host's surfaces (a log line behind a knob) |
| 0b3983efa4 | T4139 | measurement only: the baseline-6 GPU regression is the compositor chrome |

Task state against audit-6's "Task action" column: **no PA-R task closed.**
T4064, T4065, T4066 (PA-R03), T3090, T3091, T3092, T3096, T3098, T3110,
T3141, T3142, T3144, T3298, T3299, T3300, T3862..T3865 and the five filed by
audit-6 (T4123, T4124, T4127, T4128, T4129) are all `todo` with no commits.
T4137 (the translucency note) is `todo`. T2979 stays `skipped`, T4067 `todo`.
Around the area: T4139 is `done` (the +26 MB is the chrome host: areas W and
M), T4170 and T4176 are `skipped(split)`, T4177 is `done` (75fab0af7e), and
T4181 holds what is left of the chrome's GPU memory.

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| R01 | **fixed** (high) | `renderer/generic.zig:94-99`, call at `:1711` | 8d2be0f7b. File unchanged. | T2967 stays closed. |
| R02 | **fixed** (high) | `renderer/gl_comp_present.zig:448-515`, `:533-540`, `:864-895`; `apprt/win32/chrome_comp.zig:1422` (the host takes `processDevice`), `:2478-2502` (`paneAdopt`); `Surface.zig:2406-2423` | As audit-6: a tree pane makes no DirectComposition device, target or visual. Only the win32 cites moved. | T2968, T3074 stay closed. |
| R03 | **still open** (high) | `renderer/OpenGL.zig:542-557`, `:1430`; `generic.zig:498`, `:607-628`, `:2398-2416` | Unchanged files. | T4064, T4065 (P2), T4066 (P3), all `todo`. |
| R04 | **fixed** (high) | `renderer/cursor.zig:77-87`, `generic.zig:2004-2013`, `Thread.zig:964`, `:1172` | 2cdc77abe. `Thread.zig` cites +29. | T2970 stays closed. |
| R05 | **fixed** (high) | `renderer/link.zig:63-75`, `:96`; `generic.zig:1900` | 5672c7165. Unchanged. | T2971 stays closed. |
| R06 | **fixed** for uploads (high) | `renderer/opengl/buffer.zig:83-100`, `:124-128`, `:159-166` | 60ae989a0. Unchanged. Grow-only half is PA-R19. | T2972 stays closed. |
| R07 | **fixed** for steady state; the idle caveat is PA-R20 (high) | `generic.zig:2398-2416`, `:4421-4451`, `:607-628` | 396aac1db. Unchanged. | T2973 stays closed. |
| R08 | **fixed** (high), with the hole PA-R30 still open | `renderer/OpenGL.zig:1503-1506`, `:1550-1576`; `gl_comp_present.zig:1103-1107`; `Thread.zig:681` (`armStorageTrim` after a frame), `:724-744`; `generic.zig:2347-2374` | 6711c4e45. Unchanged code. | T2974 stays closed; see PA-R30. |
| R09 | **fixed (incomplete)**, remainder tracked (high) | `apprt/win32/Window.zig:5421-5431` (tab switch), `:5020` (`setTabSurfacesVisible`), `:8068-8070` (`parkPaneHidden`); `PaneView.zig:354`; `OpenGL.zig:1926-1938`; `generic.zig:1505-1616` | Unchanged. Still not freed for a pane behind a tab: the composition swap chain (T3091) and the window-presenter slot textures (T3092). | T3091, T3092 unchanged (todo, P2). |
| R10 | **changed** (audit-3's verdict stands): closed as not ours (medium) | no renderer source | Nothing new. | T3110 unchanged (todo, P2). |
| R11 | **fixed**, complete for the composition path (high) | `OpenGL.zig:1941-1961`, `:1966-1968`, `:1614`, `:1652`, `:803-806`, `:844-849`; `gl_comp_present.zig:732`, `:1169-1175` | face99a07e (T2977). Unchanged. Its two side effects are still open: PA-R30 (T4123) and T4137. | T2977 stays closed. |
| R12 | **fixed**, complete (high) | `renderer/cell.zig:91-191` | 1915807420. Unchanged. | T2978, T3010 stay closed. |
| R13 | **changed**: smaller; closed by measurement (high for the code) | `generic.zig:2851`, `:2813`, `:2861`; `image.zig:906` | Unchanged since audit-6. | T2979 stays skipped; T4067 (todo, P2) owns the coupling. |
| R14 | **fixed**, complete (high) | `renderer/opengl/Pipeline.zig:77-81`; `OpenGL.zig:596-603`, `:2295-2303` | 1e1a8d5051. Unchanged. | T2980 stays closed. |
| R15 | **fixed**, complete where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2003-2017`; `gl_pixel_format.zig` | 69b5de77f6. Moved by +50 only. Side effect PA-R32 still open. | T2981 stays closed. |
| R16 | **fixed**, complete (high) | `apprt/win32/Window.zig:25935-25936` (`WM_SIZE` re-asks only when `window.occluded`), `:9084-9098` (`heroSnapTick` returns while covered or iconic); other callers `:8215` (`adoptWindow`), `:26618` (`WM_ACTIVATE`) | d7f9df951c. Moved only. | T2982 stays closed. |
| R17 | **fixed** (high) | `apprt/win32/Surface.zig:1151-1154`, `:1169`; `pane_pool.zig:118-120` (`contextHome`) | d6732bc4da. b96d0604d1 (T3000) narrows the case it covers: a window is parked only when it carries a pixel format, so a reused window with no format (the case `contextHome` sends to a helper) no longer arises from a default-path close. The code still handles it. | T2983 stays closed. |
| R18 | **changed** (audit-6's verdict stands): larger on the composition path (high) | `OpenGL.zig:1506`; `generic.zig:2280-2286`, `:2351`; `OpenGL.zig:1952-1956`; `storage_trim.zig:114-119`, `:27` | Unchanged since audit-6. The trim frame of an idle pane is a skipped repeat. | T3096 (todo, P2) with PA-R30's case; one fix covers both. |
| R19 | **still open** (high) | `renderer/opengl/buffer.zig:114-121`, `:144-151`, `:83-90` | Unchanged. | T3098 unchanged (todo, P2). |
| R20 | **still open** (high for the mechanism, medium for the size) | `generic.zig:1433`, `:1585-1616`, `:2269`, `:2291-2297`, `:2355-2374`, `:2398-2416`, `:4427-4433`; `OpenGL.zig:1933`; `gl_comp_present.zig:1077-1082`, `:1021-1072` | Unchanged, still not timed. PA-R36's device trim may add to the first frame after it (*inferred*). | T3141 unchanged (todo, P2). |
| R21 | **still open** (high) | `OpenGL.zig:1537-1545`; `opengl/Target.zig:34-37`; `generic.zig:1597`, `:549` | Unchanged. | T3142 unchanged (todo, P2). |
| R22 | **still open** (high) | `apprt/win32/Surface.zig:3249` (`heroSnapPublish` frees the buffer), `:3055-3063` (`snapRequest` allocates), `:3138` (`heroSnapCommit` clears the flag first) | Moved by +59 only. | T3144 unchanged (todo, P2); re-cite lines. |
| R23 | **still open** (high for the mechanism, medium for the size) | `renderer/Thread.zig:836` (flag cleared on every wakeup), `:946-949` (hidden returns), `:853-858` (a capped pane arms a timer and returns); `wake_coalesce.zig:41-52`; `termio/Termio.zig:1114`, `:1124-1126`, `:1145`, `:1188` | Moved by +29 only. | T3298 unchanged (todo, P2); re-cite lines. |
| R24 | **still open** (high) | `renderer/Thread.zig:827-830` (error return) above `:836` (`consume`) | Moved by +29 only. | T3299 unchanged (todo, P3); re-cite lines. |
| R25 | **changed**: larger again (medium) | `gl_comp_present.zig:440-447`, `:1184-1205`; `chrome_comp.zig:1422` (process device), `:2284-2321` (`drawRect`: `BeginDraw`, `UpdateSubresource`, `EndDraw` on the GUI thread); `Surface.zig:2422` | Still untimed. Two changes put more GUI-thread work on the device each pane copies and presents on: a partial upload is now one `UpdateSubresource` over the bounds of its rectangles (PA-R35), and an idle window calls `IDXGIDevice3::Trim` on that device (PA-R36). | T3300 (todo, P3): add both; the measurement it asks for should run with a busy light lit. |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26583-26614` (`WM_ACTIVATE` -> `inUseChanged`), `:10997-11003`, `:5347-5360` (`syncPace`); `apprt/win32/Surface.zig:2114-2121` (`setPace`); `src/Surface.zig:4728-4736`; `renderer/Thread.zig:496` (every message forces a frame), `:588` (`.pace`), `:1012-1019`; `generic.zig:2265-2297` | Moved only. | T3862 unchanged (todo, P2); re-cite lines. |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5353-5359` (`syncPace` walks the active tab only), `:5408` (`showTabIndex` does not call it; the callers are `:5338` and `:11002`); `apprt/win32/App.zig:382` | Moved only. | T3863 unchanged (todo, P3). |
| R28 | **still open** (high for the mechanism, medium for the size) | `renderer/gl_comp_present.zig:452`, `:471-500`, `:510-514`, `:776-785` | Unchanged. | T3864 unchanged (todo, P3). |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2017-2024`, `:2120`; `apprt/win32/WindowPresenter.zig:319`, `:60` | Unchanged. | T3865 unchanged (todo, P3). |
| R30 | **still open** (high for the mechanism) | `renderer/Thread.zig:731-744` (`trimCallback` forces a frame); `OpenGL.zig:1506`, `:1952-1956`, `:1707`, `:1580`; `generic.zig:2280-2286`; `gl_comp_present.zig:1123-1131`, `:982-991`; `storage_trim.zig:27`, `:114-119` | Unchanged code; only the `Thread.zig` cite moved. PA-R36's `Trim` does not help: the swap chain's buffers are live resources, not driver leftovers. | T4123 unchanged (todo, P2). |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2158-2172` (`snap_rbo`), `:2201-2216` (`snap_pbo`), `:2295-2303`, `:1926-1938`; `apprt/win32/PaneView.zig:612-620`; `apprt/win32/Surface.zig:3259-3280` (`releaseSnapshot` frees the CPU buffer and the DIB only) | Unchanged. | T4124 unchanged (todo, P2). |
| R32 | **still open** (high for the mechanism) | `apprt/win32/gl_pixel_format.zig` `choose`; callers through `setupGlPixelFormat` (`Surface.zig:2003-2017`) at `Surface.zig:1837`, `:1882`, `:1905`, `:1997`, and `WindowPresenter.zig:970` | Unchanged. T3000 does not change how often it runs: on the default path the format goes on a new helper window per pane (`:1877-1882`), as before. | T4127 unchanged (todo, P3). |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:352`, `:364-367`; `apprt/win32/WindowPresenter.zig:892`, `:1014-1017`, `:1057-1072` | Unchanged; opt-in path. | T4128 unchanged (todo, P3). |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:278-279`, `:296-299`, `:1290`, `:1033-1056`, `:1182-1192`; `gl_robust.zig` | Unchanged. | T4129 unchanged (todo, P3). |

## Changed items

### PA-R25: more GUI-thread work on the shared device

The rule itself is unchanged: the chrome host draws on the GUI thread through
the immediate context of pool device 0, the device each pane's copy and
`Present` also uses, so each side waits on the other's device lock. Two
commits changed what the GUI thread does under it. 75fab0af7e makes a partial
upload one `UpdateSubresource` over the bounding box of its dirty rectangles
(PA-R35), which for a busy light is a whole pane card 30 times a second.
faf63a7b37 adds a `Trim` of the device one and two seconds after the chrome
goes quiet (PA-R36). Neither has been timed against busy panes.

### PA-R10, PA-R13, PA-R18

As audit-6; nothing in their code or tasks moved.

## Fix-commit review

- **b7a35b8f71 (T3009):** `destroyMailbox` pops and frees what is left
  (`Thread.zig:299-302`), called once from `Thread.deinit` (`:292`) after the
  loop is gone. No per-frame cost. Correct as read.
- **b96d0604d1 (T3000):** `parkWindow` asks `windowPixelFormat`
  (`Surface.zig:1786`: `GetDC`, `GetPixelFormat`, `ReleaseDC`) once per pane
  close. A default-path pane window never took a format, so it is now
  destroyed and the next pane makes a new one: one `CreateWindowExW` per pane
  open where a reuse was, in exchange for not holding a hidden window. No
  cost worth a finding.
- **b8d2947706 (T2999):** failure path only.
- **faf63a7b37 (T4176):** does what it says for memory (*quoted*: 83.6 ->
  72.5 MB idle, 162-167 -> 123 MB after ten panes). Checked: the timer is
  killed after the third tick (`Window.zig:18886`); a tick does nothing while
  a batch, a hold or the drag thread is open (`chrome_comp.zig:1809`), and
  the drag thread is stopped at the end of every drag (`Window.zig:18924`),
  so the 1 s timer cannot run forever; the knob is read once (`:1216-1227`).
  Side effects: PA-R36.
- **75fab0af7e (T4177):** *quoted*: GPU memory did not move and the ledger
  counted no repeat draws in the idle and cycle runs, so the copies it set
  out to remove were not there. What it changed is how much is uploaded per
  partial paint: PA-R35. `DrawLedger.draw` is a scan of at most 16 entries
  per `drawRect` (`:325-336`), cleared at each commit; free.
- **04cb6f3a8b (T4170):** `logCensus` returns at one cached flag unless
  `GHOZTTY_COMP_CENSUS` is set (`chrome_comp.zig:1534-1535`).

## New findings

### PA-R35: a partial chrome upload now sends the bounding box of its rectangles, so a busy light uploads its whole pane card 30 times a second (P2)

- **Where:** `apprt/win32/chrome_comp.zig:287-299` (`dirtyBounds`), `:1756`
  (desk), `:2089` (focus glow), `:2186` (busy lights), `:2284-2321`
  (`drawRect`: one `UpdateSubresource` of the rectangle);
  `apprt/win32/PaneDesk.zig:3367-3405` (`sendLights`: the changed rectangles
  are each lit card's four strips); `apprt/win32/busy_light.zig:232-260`
  (`strips`: a top band, a bottom band and the two sides of the card),
  `:51` (`FRAME_MS = 33`); `apprt/win32/Window.zig:17091-17101`
  (`lightsSinkUpload`), `:17111-17128` (`deskSinkSend`), `:10762-10770`
  (the glow's dirty bands).
- **Mechanism:** introduced by 75fab0af7e (T4177). Before it, each dirty
  rectangle was its own `drawRect`. Now the rectangles are merged into one
  box and that box is uploaded. A circling busy light changes the four strips
  along its card's edges on every frame, and the box that covers four edge
  strips is the whole card. With two lit panes the box spans both, up to the
  whole desk. The same merge applies to the desk's partial paints and to the
  glow layer's dirty bands, whose partial upload T2843 added to make glide
  ticks cheaper. The commit's reasoning is that each `BeginDraw` already
  copied the whole surface on the GPU; that does not cover the CPU side,
  where `UpdateSubresource` copies every pixel of the box on the GUI thread,
  under the device lock the panes share (PA-R25).
- **Cost:** *computed*: per light frame, card width x height x 4 bytes where
  the strips were roughly perimeter x strip depth x 4. A 1400x860 card is
  4.8 MB a frame, 144 MB/s at 30 frames a second; a maximized 4K pane is
  33 MB a frame, about 1 GB/s. *Inferred*: a few percent of a core at 1080p
  and a visible share of the GUI thread at 4K, plus the same bytes through
  the GPU upload path. Not measured: T4177's runs had no busy pane.
- **Thread and frequency:** GUI thread, 30 times a second for as long as any
  pane in the window in use shows an indeterminate busy light (an agent or a
  build running), which is this app's ordinary working state. Also once per
  glide tick that changes two separated bands of the glow or the desk.
- **Fix:** merge only when the box is not much larger than the rectangles it
  replaces (for example when the box's area is under twice their sum), and
  otherwise keep one draw per rectangle; or, since the ledger found no repeat
  draws to remove, restore per-rectangle draws for the lights layer.
- **Risk:** low; the per-rectangle path is the code that shipped before.
- **Confidence:** high for the mechanism and the byte counts, medium for the
  CPU share.

### PA-R36: every quiet spell of the chrome ends in three timer ticks, three bare commits and two trims of the device the panes present on (P3)

- **Where:** `apprt/win32/chrome_comp.zig:1780-1794` (`commit` re-arms on
  every device commit), `:1799-1803` (`armIdleTrim`: `SetTimer` each time),
  `:1808-1824` (`idleTrimTick`), `:1830-1834` (`trimDevice`:
  `IDXGIDevice3::Trim` on `self.device`), `:1422` (that device is
  `gl_comp_present.processDevice()`, pool device 0), `:1156-1194`
  (`IdleTrim`, 1000 ms a step); `apprt/win32/Window.zig:18881-18887`,
  `:25865-25868`.
- **Mechanism:** introduced by faf63a7b37 (T4176), on by default
  (`GHOZTTY_COMP_IDLE_TRIM=0` opts out). Any chrome commit (a title change at
  each shell prompt, a caption or desk repaint, a busy light frame) restarts
  a 1 s window timer. When the chrome stays quiet, the GUI thread makes a
  bare commit at 1 s, a commit and a `Trim` at 2 s, and the same again at
  3 s, then stops. The trim is of the whole device, not of the chrome's
  surfaces, and every tree pane on device 0 copies and presents through it.
  Each window runs its own sequence on the same device.
- **Cost:** *computed*: per quiet spell and per window, three timer wakeups,
  three DirectComposition commits and two `Trim` calls on the GUI thread, and
  one `SetTimer` call per chrome commit (30 a second while a light circles).
  *Inferred*, not measured: `Trim` takes the device lock (PA-R25), so a pane
  mid-copy waits for it; the driver drops its spare allocations for the
  whole device, so the next pane frame after a trim may pay for them again
  (adds to PA-R20's first frame after a pause).
- **Thread and frequency:** GUI thread; in ordinary shell use, once after
  nearly every command, since a prompt usually retitles the window.
- **Fix:** time one `Trim` on a box with busy panes first. If it is not
  free: trim once, not twice; skip the sequence when the commits since the
  last trim drew nothing (the ledger already counts draws); and let one
  window's trim stand for every window on the device.
- **Risk:** the two spaced commits are what made the trim return memory
  (*quoted* from T4176's probe), so the sequence should be shortened only
  with `perf-baseline`'s idle and cycle rows beside it.
- **Confidence:** high for the sequence, medium for what a trim costs.

## Checked and found clean

| Checked | Result |
|---|---|
| `destroyMailbox` | Runs at thread exit only; the renderer message's `deinit` existed already (`renderer/message.zig` is unchanged). |
| Idle-trim timer lifetime | Killed on the third quiet tick, or at once when the window has no host (`Window.zig:18882-18886`). A tick during a drag, a batch or a hold resets the count and waits. |
| Idle-trim bare commit and uncommitted work | Every "uncommitted" setter in the host is followed by its commit inside the same GUI-thread message, so a timer tick cannot put half a placement up. |
| Idle-trim knob | One environment read per process (`chrome_comp.zig:1216-1227`). |
| Draw ledger | Fixed 16-entry arrays in the host; no allocation. |
| Census | A cached flag; no log line and no walk unless the knob is set. |
| T3000 and PA-R17 | A parked window always carries a format now, so `contextHome` puts its context on the window itself; the helper branch is for a new window. |
| Tree panes and the new viewer layers | `viewerPageVisual`, `viewerBackdrop` (a 1x1 surface), `mirrorPlace` and `slideUpload` are viewer work on the host's device; a terminal pane's present path does not touch them (area V). |

## Not covered

- Nothing was measured. PA-R35's CPU share and PA-R36's trim time need a
  box; both are one `stackTraceOn` or `draw_stamps` run away.
- The chrome host's own memory (the desk surface, the fixed ~15 MB T4181
  tracks) and its paint paths belong to areas W and M. `chrome_comp.zig` was
  read for what it does on the shared device and for pane adoption.
- The viewer composition layers added this week (T4094, T4095, T4149..T4154)
  belong to area V.
- `KeyStateIndicator.zig`, `ReadonlyBadge.zig`, `brush_cache.zig`,
  `paint_memo.zig`, `resize_burst.zig` and `hang_watchdog.zig` belong to
  area W.
- The termio mailbox changes of T3009 belong to area C.

## Summary

Counts over the 34 existing ids:

- **fixed (all rounds):** 14 (R01, R02, R04, R05, R06, R07, R08, R09, R11,
  R12, R14, R15, R16, R17). **New this round: none.** No PA-R task closed
  between 20800f5d47 and 12df5318b0.
- **incomplete:** 1 of those 14 (R09; the remainder is T3091 and T3092)
- **still open:** 16 (R03, R19, R20, R21, R22, R23, R24, R26, R27, R28, R29,
  R30, R31, R32, R33, R34), all unchanged code; cites re-pinned where
  `Thread.zig`, `Surface.zig` and `Window.zig` moved
- **changed:** 4 (R10 and R13, as before; R18 larger, as audit-6; R25 larger
  again, see PA-R35 and PA-R36)
- **wrong:** 0
- **new:** 2 (PA-R35 P2, PA-R36 P3)

Both new findings come from this week's GPU-memory work on the compositor
chrome (T4176, T4177), not from renderer code: `src/renderer/` changed by one
teardown function. PA-R35 is the one to time first. It is on the default
path, it runs whenever a pane is busy, and the commit it came from measured
no memory gain to set against it. It sits in `chrome_comp.zig`, so area W may
report the same lines; it should be filed once, next to T3867 (PA-W25, the
busy-light buffers).

Open P0/P1 in this area: none. PA-R20 (T3141) remains the one that could
become P1 if the first frame after a pause measures over about 2 ms, and
PA-R35 would be P1 if a 4K busy window's GUI thread shows the upload.
