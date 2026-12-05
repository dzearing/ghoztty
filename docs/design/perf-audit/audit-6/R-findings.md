# Audit-6, area R: renderer and GPU (T3877)

- **Date:** 2026-12-05
- **Commit audited:** 20800f5d47 (audit-5 was 5eaac0760a)
- **Input:** audit-6, a re-audit of `../audit-5/R-findings.md` (PA-R01..PA-R29),
  with `../audit-1/R-findings.md` .. `../audit-4/R-findings.md` for the
  original descriptions

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** Every verdict comes from reading the cited code at HEAD and the
source diff of every commit that touched the area since audit-5. Nothing was
built, run or measured. A cost is marked *quoted* (from a task or commit
message), *computed* (from the code) or *inferred* (mechanism read, size not
known). Confidence per row: **high** = cited lines read at HEAD and the
mechanism traced; **medium** = lines read, but a runtime fact (driver, DWM,
thread timing) decides the size. Old cites were carried to HEAD by mapping
each line through `git diff -U0 5eaac0760a HEAD` and reading the line it
landed on.

## What moved since audit-5

`git diff --stat 5eaac0760a 20800f5d47` over the area (23 files, +5608 -499):

| File | Change |
|---|---|
| `src/renderer/OpenGL.zig` | +422: asynchronous thumbnail readback (`captureThumbStart` / `Ready` / `Finish` / `Drop`, `:2149-2310`, T2930); the repeat-present skip (`presentLastTarget` `:1941-1961`, `comp_wrote_target` `:1614`, `:1652`, `drawFrameEnd` `:803-806`, `:844-849`, T2977); probation after a rebuild (`probationFault` `:1019-1060`, `faultBeforeDraw` `:1065`, process-wide `driver_faults` `:278`, T4040); `releaseCaptureObjects` at thread exit (`:2295-2303`, T2980); the tree knob's warning (`:1718-1728`, T2945); GTK `dropReleasedFrameRefs` (`:1903`, compile-time off on win32) |
| `src/renderer/cell.zig` | +232: `Contents.resize` keeps surviving rows and the background array, new rows start at 1x columns (`:91-191`, T2978, T3010) |
| `src/renderer/generic.zig` | +217: `heroSnapshot` starts a readback and `heroSnapCollect` / `heroSnapCollectLocked` land it (`:2570-2710`); the readback is registered before the swap (`:2216-2235`); `faultBeforeDraw` gate (`:2165-2167`); the "changed" test ignores a request already in flight (`:2035-2036`). Every line below `:2540` of audit-5 moved by about 170 |
| `src/renderer/Thread.zig` | +46: `snap_h` collect timer, `armHeroSnapCollect`, `heroSnapCallback` (`:113-117`, `:660-689`, T2930) |
| `src/renderer/gl_comp_present.zig` | +75: `tree_default_on = true` (`:607`, T4015); `Presenter.shows_last_target` (`:732`, T2977); debug-only seams |
| `src/renderer/gl_window_presenter.zig` | +56: `swap_interval = 0` and `composeHoldNs` (`:352`, `:364-367`, T3970) |
| `src/renderer/gl_robust.zig` | +117: `reset_settle_floor_ms`, `isDriverFault`, `rebuild_probation_ms`, `max_fault_discards` (T4040) |
| `src/renderer/comp_zstack.zig`, `comp_overlay.zig` | new +191, +69: overlay layers attach at a rank (T2771); runs on attach only |
| `src/renderer/opengl/Pipeline.zig` | +7: `deinit` deletes the framebuffer and vertex array (T2980) |
| `src/renderer/gl_loader.zig`, `gl_report.zig`, `comp_tree.zig` | `describePixelFormat` entry (T2981); GL version in the report (T4102); comment |
| `src/apprt/win32/gl_pixel_format.zig` | new: the pane pixel format without depth or stencil, and the twin search (T2981) |
| `src/apprt/win32/Surface.zig` | +362: `setupGlPixelFormat` through `gl_pixel_format` (`:1953-1967`); `heroSnapStarted`; exact-snapshot grid control (T4017); glass slices at the desk's scale (T2955); the rest is viewer and banner work (areas V, W) |
| `src/apprt/win32/Window.zig` | +1707: `WM_SIZE` re-asks occlusion only for a held-hidden window (`:25683-25688`), `heroSnapTick` holds while covered (`:9054-9067`) (T2982). `syncPace`, `showTabIndex`, `inUseChanged` unchanged in substance. The rest is chrome, viewer and resize-commit work (areas W, V) |
| `src/apprt/win32/WindowPresenter.zig` | +92: `Pacer` (`:1038-1077`), swap interval 0 (`:892`) (T3970), opt-in path |
| `src/apprt/win32/chrome_comp.zig` | +688: the chrome host is on by default (T3954); `holdCommits` / `releaseHold` (`:1535-1556`); `viewerAdopt`, band layers (T4077..T4086); glow and overlay cuts (T2843) |
| `src/apprt/win32/shadow_layer.zig`, `viewer_comp.zig` | +679, new +583: glass card bodies and blade shadows on the compositor (T2833, T2840); composition-hosted viewer pages. Areas W and V |
| `src/apprt/win32/App.zig`, `PaneView.zig`, `hero_snap_schedule.zig` | visibility poll stops while minimized or locked (T2991, area W); `faceCarried`; comments |

`link.zig`, `cursor.zig`, `image.zig`, `storage_trim.zig`, `wake_coalesce.zig`,
`pace.zig`, `low_power.zig`, `State.zig`, `message.zig`, `opengl/buffer.zig`,
`opengl/Target.zig`, `opengl/shaders.zig`, `font/*`, `termio/*`,
`src/Surface.zig`, `pane_pool.zig` and `child_comp.zig` did not change (empty
diff), so their line numbers are audit-5's.

Commits and tasks:

| Commit | Task | What |
|---|---|---|
| face99a07e | T2977 (PA-R11) | an unchanged frame is no longer presented again through the composition chain |
| 1915807420 | T2978, T3010 (PA-R12) | a grid resize keeps the rows it has; new rows start at 1x columns |
| 1e1a8d5051 | T2980 (PA-R14) | `Pipeline.deinit` and a closing pane delete every GL object they made |
| 69b5de77f6 | T2981 (PA-R15) | the pane pixel format carries no depth or stencil buffer |
| d7f9df951c | T2982 (PA-R16) | a size step no longer re-asks occlusion; a covered hero window takes no thumbnails |
| 0365df128f | T2930 | the thumbnail readback is asynchronous (pixel buffer and fence) |
| b7d263be27, 31e33ac7a6 | T4015, T2945 | panes present into the window's composition tree by default |
| 5b90c1d9e7 | T3954 | the window's chrome host is on by default |
| 3eb2c3435c | T3970 | window presenter: swap interval 0, at most two composes per refresh |
| 339231bc80 | T4040 | a GPU reset waits out a 4 s floor; a rebuilt context the driver faults on is discarded |
| d243111215 | T2955 | glass backdrop slices at the desk's own 1/8 scale at 4K |
| e509666be6 | T4017 | an exact snapshot waits for the frame drawn with the reflowed grid |
| 8c93c85271 | T2771 | overlay layers stack by rank |
| 5e695f395f | T4102 | GL version string in the crash report |
| d6ba6e0513.. cd89a0f1bd | T3775 | GTK release path (compile-time off on win32) |

Task state against audit-5's "Task action" column: T2977, T2978, T2980,
T2981, T2982 and T2983 are `done`. T2979 is `skipped` (measured; T4067 is the
follow-up). T2969 is `skipped` (split into T4064, T4065, T4066, all `todo`).
T3090, T3091, T3092, T3096, T3098, T3110, T3141, T3142, T3144, T3298, T3299,
T3300 and T3862..T3865 (PA-R26..PA-R29) are `todo` with no commits.

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task action |
|---|---|---|---|---|
| R01 | **fixed** (high) | `renderer/generic.zig:94-99`, call at `:1711` | 8d2be0f7b. Unchanged apart from line numbers. | T2967 stays closed. |
| R02 | **fixed** (high); the per-pane remainder is gone on the default path | `renderer/gl_comp_present.zig:448-515` (`DeviceCache`), `:533-540` (`processDevice`), `:864-895` (tree mode: `dcomp`, `target`, `visual` all null); `apprt/win32/chrome_comp.zig:1187`; `Surface.zig:2363` | As audit-5. Since b7d263be27 a pane in the window's tree makes no DirectComposition device, target or visual of its own: it makes a swap chain for a surface handle and the window's host wraps it (`chrome_comp.zig:2166-2190`). The per-pane DComp device audit-5 listed (`:897-917`) is built only on the opt-out path. | T2968, T3074 stay closed. |
| R03 | **still open** (high) | `renderer/OpenGL.zig:542-557` (one context and one `prepareContext` per pane thread), `:1430` (`initShaders`); `generic.zig:498`, `:607-628`, `:2398-2416` (per-frame-state atlas textures and their sync) | Unchanged. No share group on the composition path; per-pane programs and atlas copies. | T2969 was split: T4064 (share group), T4065 (one atlas copy), T4066 (programs once). All `todo`. |
| R04 | **fixed** (high) | `renderer/cursor.zig:77-87`, `generic.zig:2004-2013`, `Thread.zig:935`, `:1143` | 2cdc77abe. Unchanged. | T2970 stays closed. |
| R05 | **fixed** (high) | `renderer/link.zig:63-75`, `:96`; `generic.zig:1900` | 5672c7165. Unchanged. | T2971 stays closed. |
| R06 | **fixed** for uploads (high) | `renderer/opengl/buffer.zig:83-100`, `:124-128`, `:159-166` | 60ae989a0. Unchanged file. Grow-only half is PA-R19. | T2972 stays closed. |
| R07 | **fixed** for steady state; the idle caveat is PA-R20 (high) | `generic.zig:2398-2416`, `:4421-4451`, `:607-628` | 396aac1db. Unchanged. | T2973 stays closed. |
| R08 | **fixed** (high), with a new hole: PA-R30 | `renderer/OpenGL.zig:1503-1506`, `:1550-1576`; `gl_comp_present.zig:1103-1107`; `Thread.zig:652`, `:695-715`; `generic.zig:2347-2374` | 6711c4e45. The code is unchanged; face99a07e took away the frame on which an idle pane's swap chain was trimmed (PA-R30). | T2974 stays closed; see PA-R30. |
| R09 | **fixed (incomplete)**, remainder tracked (high) | `apprt/win32/Window.zig:5391-5401` (tab switch), `:4990` (`setTabSurfacesVisible`), `:8038` (`parkPaneHidden`); `PaneView.zig:354`; `OpenGL.zig:1815-1820`, `:1926-1938`; `generic.zig:1505-1616` | Unchanged. Not freed, as before: the composition swap chain and the window-presenter slot textures. In tree mode the swap chain is the pane's only D3D object, so T3091's saving is the same size. | T2975 stays closed. T3091, T3092 unchanged (todo, P2). |
| R10 | **changed** (audit-3's verdict stands): closed as not ours (medium) | no renderer source | Nothing new. | T3110 unchanged (todo, P2). |
| R11 | **fixed**, complete for the composition path (high) | `OpenGL.zig:1941-1961` (`presentLastTarget`), `:1966-1968` (`repeatIsNoop`), `:1614`, `:1652` (`comp_wrote_target`), `:803-806`, `:844-849` (`drawFrameEnd`); `gl_comp_present.zig:732`, `:1169-1175` | face99a07e (T2977). The chain records whether its last `Present` showed the caller's last whole target. A repeat then returns before `present`, so `begin` is never called, the interop lock is not taken, and `end` returns at its first line (`:1170`): no blit, no copy, no `Present`. The flag is cleared for a frame written and then dropped (`:803-806`) and a new chain starts without it. The SwapBuffers fallback still repeats, which it must (its back buffer is undefined after a swap). Two side effects: PA-R30 and the note in the fix-commit review. | T2977 stays closed. |
| R12 | **fixed**, complete (high) | `renderer/cell.zig:91-191` | 1915807420 (T2978, T3010). The background array is reallocated only when the cell count changes (`:122-126`); a row that survives keeps its list (`:158-171`); only new rows allocate, at 1x columns (`:147-150`); a kept row holding more than 4x the new width is freed and regrows on demand (`:179-187`). A column-only step is one allocation where it was rows+3 (*quoted* from the commit's test: 1, was 48 at 45 rows). All allocations happen before the swap, so a failure leaves the old contents. | T2978, T3010 stay closed. |
| R13 | **changed**: smaller; closed by measurement (high for the code) | `generic.zig:2851` (first copy), `:2813` (second copy), `:2861` (`markDirty`); `image.zig:906` | The mechanism is unchanged: two copies, a new texture, a full rebuild per slice. d243111215 (T2955) made each slice a quarter of the bytes at 4K (*quoted*: the glass step 154 -> 56 us, one terminal's send 92 -> 29 us). T2979 was closed `skipped`: *quoted* from its card, all three cuts made the glide's UI thread slower on this box. | T2979 stays skipped; T4067 (todo, P2) owns the coupling. Not re-opened here. |
| R14 | **fixed**, complete (high) | `renderer/opengl/Pipeline.zig:77-81`; `OpenGL.zig:596-603`, `:2295-2303` | 1e1a8d5051 (T2980). `deinit` deletes the vertex array and framebuffer with the program. The commit also deletes the thumbnail and corner-probe objects at thread exit, which a pane in the window presenter's share group used to leave behind until the window closed. | T2980 stays closed. |
| R15 | **fixed**, complete where the driver has a matching format (high for the code, medium for other drivers) | `apprt/win32/Surface.zig:1953-1967`; `apprt/win32/gl_pixel_format.zig` (`descriptor`, `choose`, `isLeanTwin`) | 69b5de77f6 (T2981). The request asks for 0 depth and 0 stencil bits, and because `ChoosePixelFormat` treats that as a preference, `choose` looks for the driver's pick without the two buffers and takes it. *Quoted*: on this box NVIDIA picks format 10 (depth 24) and its twin is 14. A driver with no twin keeps its pick, which is audit-5's state. One small new cost: PA-R32. | T2981 stays closed. |
| R16 | **fixed**, complete (high) | `apprt/win32/Window.zig:25683-25688` (`WM_SIZE` re-asks only when `window.occluded`), `:9054-9067` (`heroSnapTick` returns while `occluded` or iconic); `occlusion.zig:203-213` | d7f9df951c (T2982). The remaining callers of `refreshOcclusion` are `adoptWindow` (`:8185`) and `WM_ACTIVATE` for an occluded window (`:26364`). A covered hero window still takes its 150 ms `WM_TIMER`, which now returns after two reads. | T2982 stays closed. |
| R17 | **fixed** (high) | `apprt/win32/Surface.zig:1101-1119`; `pane_pool.zig:105-107` | d6732bc4da, as audit-5. T2983 is now `done`. | T2983 stays closed. |
| R18 | **changed**: larger on the composition path (high) | `OpenGL.zig:1506` (`takeTrim` spends an attempt on every frame once settled); `generic.zig:2280-2286` (a repeat returns before `storageTrimDue` at `:2351`); `OpenGL.zig:1952-1956` (the repeat no longer reaches `begin`); `storage_trim.zig:114-119`, `:27` | Before face99a07e a trim frame that turned out to be a repeat still called `Presenter.begin(.., trim = true)`, which shrank the shared texture and the swap chain. It now returns before `begin`, so all three attempts are spent and nothing is trimmed. Reported in full as PA-R30. | T3096 (todo, P2): add PA-R30's case; one fix covers both. |
| R19 | **still open** (high) | `renderer/opengl/buffer.zig:114-121`, `:144-151`, `:83-90` | Unchanged file. | T3098 unchanged (todo, P2). |
| R20 | **still open** (high for the mechanism, medium for the size) | `generic.zig:1433`, `:1585-1616`, `:2269`, `:2291-2297`, `:2355-2374`, `:2398-2416`, `:4427-4433`; `OpenGL.zig:1933`; `gl_comp_present.zig:1077-1082`, `:1021-1072` | Unchanged code, still not timed. PA-R26 still makes every activation flip a first frame after a pause. | T3141 unchanged (todo, P2). |
| R21 | **still open** (high) | `OpenGL.zig:1537-1545`; `opengl/Target.zig:34-37`; `generic.zig:1597`, `:549` | Unchanged: `capacityFor(1, true)` is 256. | T3142 unchanged (todo, P2). |
| R22 | **still open** (high) | `apprt/win32/Surface.zig:3190` (free in `heroSnapPublish`), `:2996-3004` (`snapRequest` allocates), `:3079` (`heroSnapCommit` clears the flag first) | Unchanged apart from line numbers. T2930 changed when the buffer is written (at collect, not at the frame), not how often it is freed and allocated. | T3144 unchanged (todo, P2); re-cite lines. |
| R23 | **still open** (high for the mechanism, medium for the size) | `renderer/Thread.zig:807` (flag cleared on every wakeup), `:917-920` (hidden returns), `:824-829` (a capped pane arms a timer and returns); `wake_coalesce.zig:41-52`; `termio/Termio.zig:1114`, `:1124-1126`, `:1145`, `:1188` | Unchanged. | T3298 unchanged (todo, P2); re-cite lines. |
| R24 | **still open** (high) | `renderer/Thread.zig:798-801` (error return) above `:807` (`consume`) | Unchanged. | T3299 unchanged (todo, P3); re-cite lines. |
| R25 | **changed**: the same mechanism is now the default path (medium) | `gl_comp_present.zig:440-447` (the rule), `:1184-1205` (pane copy and present); `chrome_comp.zig:1187` (the host takes the process device), `:1973-2009` (`drawRect`: `BeginDraw`, `UpdateSubresource`, `EndDraw` on the GUI thread); `Surface.zig:2363` (a tree pane's overlays upload through the host's context) | 5b90c1d9e7 (T3954) turned the chrome host on for every window and b7d263be27 put every pane's overlays on the host's device. So every desk, caption, glow and overlay upload on the GUI thread now takes the device lock that each pane's copy and `Present` on pool device 0 takes. Audit-5 rated this P3 because the host was opt-in. Still not timed apart from the glide totals T2843 quotes (a fold-glide tick of 3.65 ms with the host on), which include it. | T3300 (todo, P3): the opt-in premise is gone. Time a GUI-thread desk upload against busy panes, and raise to P2 if the wait is visible. |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26329-26360` (`WM_ACTIVATE` -> `inUseChanged`), `:10964-10970`, `:5317-5329` (`syncPace`); `apprt/win32/Surface.zig:2064-2071`; `src/Surface.zig:4728-4736`; `renderer/Thread.zig:467`, `:559`, `:983-990`; `generic.zig:2265-2297` | Unchanged. Since face99a07e the forced frame of a pane that still holds its target is cheaper on the composition path (no copy and no `Present` when nothing changed), so what is left is the pane idle for more than 3 s, which still re-creates its storage (PA-R20). | T3862 unchanged (todo, P2). |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5323-5328` (`syncPace` walks the active tab only), `:5378` (`showTabIndex` does not call it; the callers are `:5308` and `:10969`); `apprt/win32/App.zig:378` | Unchanged. | T3863 unchanged (todo, P3). |
| R28 | **still open** (high for the mechanism, medium for the size) | `renderer/gl_comp_present.zig:452`, `:471-500`, `:510-514`, `:776-785` | Unchanged. | T3864 unchanged (todo, P3). |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2017-2024` (`presAcquire` reclaims and returns), `:2120` (`presPublish` skips the notify); `apprt/win32/WindowPresenter.zig:319`, `:60` | Unchanged. 3eb2c3435c paces the presenter's composes, which throttles composed panes only; a pane it does not compose still has no throttle. | T3865 unchanged (todo, P3). |

## Changed items

### PA-R02: a tree pane makes no DirectComposition objects of its own

- `Presenter.init` with `tree = true` makes the swap chain for a composition
  surface handle (`gl_comp_present.zig:830-846`) and returns with `dcomp`,
  `target` and `visual` null (`:864-895`). The window thread wraps the handle
  in a visual of the host's tree (`Surface.zig:2347-2364`,
  `chrome_comp.zig:2166-2190`).
- `treeEnabled()` is true unless `GHOZTTY_COMP_PANE_TREE=0`
  (`gl_comp_present.zig:607-620`), and the pane takes the tree only when its
  window has a chrome host (`OpenGL.zig:1718-1720`), which every window now
  has by default (T3954).
- The comment at `gl_comp_present.zig:1214-1215` ("overlays stay popups" in
  tree mode) is out of date: `Surface.zig:2358-2363` publishes the host's
  device as the overlay tree.

### PA-R13: smaller, and closed by measurement

See the table row. The two copies and the full rebuild per slice are still in
the code. The task that would have cut them measured the cuts as a loss and
filed T4067 to find out why; this audit does not re-open it.

### PA-R18: the composition half of the trim no longer runs on a repeat frame

See PA-R30.

### PA-R25: the opt-in became the default

See the table row. Nothing in the mechanism changed; who pays did.

## Fix-commit review

- **face99a07e (T2977, PA-R11):** fixes what it claims (table row). Checked:
  a skipped repeat leaves `presents` and `shows_last_target` as they were
  (`OpenGL.zig:844-849`: the flag is rewritten only when `presents` moved);
  `hiddenTargetsReleased` clears `last_target` (`:1927`), so the frame after a
  release is never taken for a repeat; the two log lines are `log.debug`,
  compiled out of a release build (`main_ghostty.zig:523-526`). Two side
  effects. (1) PA-R30. (2) Not a perf matter, recorded because the code says
  otherwise: `Surface.setWindowTranslucent` forces a frame "so the composition
  path re-decides the frame's alpha (or its swap chain) now"
  (`Surface.zig:1905-1910`), and both of those decisions live in `compBegin`
  and `present` (`OpenGL.zig:1686-1693`, `:1657-1665`), which a skipped repeat
  no longer reaches. A pane with nothing new to draw now re-decides at its
  next real frame. Medium confidence that it shows: a config change that
  toggles translucency may redraw the cells by another route, which was not
  traced.
- **1915807420 (T2978, T3010, PA-R12):** correct as read. No new cost. A row
  with decorations grows once and keeps the capacity; a row freed by the 4x
  rule regrows through the list's ordinary growth on its next frame.
- **1e1a8d5051 (T2980, PA-R14):** correct as read. No new cost.
- **69b5de77f6 (T2981, PA-R15):** correct as read. One side effect: PA-R32.
- **d7f9df951c (T2982, PA-R16):** correct as read. The coverage walk now asks
  DWM about cloaking only for windows that overlap (`occlusion.zig:209-212`),
  which is a saving in area W's poll.
- **0365df128f (T2930):** the readback no longer waits for the GPU on the
  renderer thread (*quoted*: held p90 254 ms where the GPU ran behind, 1 ms
  after). Checked: one collect timer at a time (`Thread.zig:662`); it looks
  every 1 ms for the first 16 ms and every 8 ms after (`generic.zig:2626`),
  and gives up at 1 s (`:62`, `:2663-2669`); `captureThumbReady` asks the
  fence with a zero timeout (`OpenGL.zig:2260`); a collect takes the draw
  mutex, so it never interleaves with a frame (`generic.zig:2640-2647`); the
  pack buffer is never left bound (`OpenGL.zig:2208-2212`). A request already
  in flight no longer marks every frame changed (`generic.zig:2035-2036`).
  One side effect: PA-R31.
- **b7d263be27, 31e33ac7a6 (T4015, T2945):** the default flips; the code
  paths are the ones audit-5 read as opt-in. Per pane it removes a
  DirectComposition device, target and visual (PA-R02). `treeEnabled` and
  `treeExplicitlyOn` read the environment once per chain build, not per
  frame. Side effect on an existing finding: PA-R25.
- **5b90c1d9e7 (T3954):** area W and M own the host's own cost (PA-M19, the
  desk surface and its mirrors). For this area it changes PA-R25 only.
- **3eb2c3435c (T3970):** correct as read for the stall it targets. The hold
  uses a high-resolution waitable timer (`WindowPresenter.zig:1044-1050`) and
  never exceeds half a refresh (`gl_window_presenter.zig:364-367`). One side
  effect, opt-in path only: PA-R33.
- **339231bc80 (T4040):** per frame it adds one optional load
  (`OpenGL.zig:1022`: `probation_until_ms orelse return false`); during the
  3 s probation, one atomic load and one clock read per frame. The 4 s floor
  is a deliberate latency cost after a driver reset. One side effect:
  PA-R34.
- **d243111215 (T2955):** a quarter of the slice bytes at 4K; the renderer
  side is unchanged code (PA-R13).
- **e509666be6 (T4017):** `heroSnapshot` returns without starting a capture
  until the cells were built at the requested grid (`generic.zig:2590-2597`).
  The request stays pending, so each frame until then is marked changed, as
  any pending request was before.
- **8c93c85271 (T2771):** `ZStack.insert` runs when an overlay attaches, over
  at most 16 entries. Not per frame.
- **T3775 (GTK) in shared code:** `dropReleasedFrameRefs` is called behind a
  `comptime @hasDecl` and returns at `comptime apprt.runtime != apprt.gtk`
  (`OpenGL.zig:1905`); the win32 release path is the same code as before.

## New findings

### PA-R30: an idle pane's oversized swap chain is no longer trimmed after its size settles; the three trim attempts are spent on frames that now do nothing (P2)

- **Where:** `renderer/Thread.zig:702-715` (`trimCallback` forces a frame);
  `renderer/OpenGL.zig:1506` (`surfaceSize` spends an attempt:
  `storage.takeTrim`); `renderer/generic.zig:2280-2286` (nothing changed, so
  the frame goes to `presentLastTarget`); `OpenGL.zig:1952-1956` (the repeat
  returns before `present`); `:1707` (`compBegin` is the only caller of
  `Presenter.begin(.., storage_trim_now)`); `gl_comp_present.zig:1123-1131`,
  `:982-991` (the shrink of the swap chain and shared texture);
  `storage_trim.zig:27`, `:114-119` (three attempts per settle, reset only
  when the size moves).
- **Mechanism:** introduced by face99a07e (T2977). One second after a pane's
  size stops moving, the renderer thread forces a frame to give back storage
  a larger size left behind. For a pane with nothing new to draw that frame
  is a repeat. Before T2977 the repeat still went through `present`, and
  `begin(trim = true)` shrank the swap chain's two buffers and the shared
  texture. Now the repeat returns first. `noteStorage` runs only inside
  `present` (`OpenGL.zig:1580`), so `storage.oversized` stays true, the timer
  re-arms at 1 ms (`storage_trim.zig:79-81`), and the second and third
  attempts go the same way. After the third the pane stops trying, and
  `takeTrim` answers false on every later frame, drawn or not, until the size
  changes again. The idle release frees the render target and the shared
  texture 3 s later, so what stays is the swap chain: two buffers at the
  high-water bucket.
- **Cost:** *computed*: a pane that was 3840x2160 and is now 1280x800 keeps
  2 x 33 MB of swap-chain buffers where 2 x 5.2 MB would do, about 55 MB of
  GPU memory per pane, until its size next changes. Plus three forced
  wakeups, each a full `updateFrame`, 1 ms apart, per settle.
- **Trigger:** every size change that ends smaller by at least one 256 px
  bucket on a pane that then draws nothing for a second: restore from
  maximized, un-zoom, a divider drag, closing a neighbour's split. Every
  unfocused pane at a shell prompt qualifies. A pane whose cursor blinks, or
  that is printing, takes the trim on a real frame and is not affected.
- **Fix:** make the trim frame a real draw. Either let `presentLastTarget`
  fall through when `self.storage_trim_now` and the presenter is oversized,
  or have `trimCallback` set a flag that `drawFrame` adds to `needs_redraw`.
  The second also closes PA-R18 (the render target is trimmed only on a
  drawn frame) and stops the attempts being spent for nothing.
- **Risk:** low; one extra full frame per settle, which is what T2974
  intended.
- **Confidence:** high for the mechanism; the size is computed, not
  measured. `test\win32\storage-trim-memory.ps1` should show it if its pane
  is idle when the trim is due.

### PA-R31: a pane keeps its thumbnail renderbuffer and pixel buffer at their last size for life; after a fold or an unfold that is two pane-sized buffers (P2)

- **Where:** `renderer/OpenGL.zig:2158-2172` (`snap_rbo`, storage at the
  capture's size), `:2201-2216` (`snap_pbo`, `BufferData` at `w*h*4`),
  `:2295-2303` (deleted only at thread exit), `:1926-1938`
  (`hiddenTargetsReleased` frees neither); `apprt/win32/PaneView.zig:612-620`
  (`glideSnapRequestExact`: a capture at the pane's own size);
  `apprt/win32/Surface.zig:3200-3221` (`releaseSnapshot` frees the CPU
  buffer and the DIB only).
- **Mechanism:** the pixel buffer is new in 0365df128f (T2930); the
  renderbuffer is older and was not reported. The GUI side gives back its
  two copies when a glide lands or hero mode ends (T3001), but the renderer
  side keeps the renderbuffer and the pack buffer the last capture sized.
  The idle and hidden releases free the render target and the atlases and
  leave these two.
- **Cost:** *computed*: `w*h*4` twice. An exact capture is pane-sized: about
  10 MB at 1400x900, 66 MB at 4K, per pane that ever opened from or folded
  into a strip, until the pane closes. A hero carousel tile is small (a few
  hundred KB for both). Where the driver keeps the pack buffer (system or
  video memory) was not measured.
- **Trigger:** once per pane, at its first exact snapshot; it then persists.
- **Fix:** free both in `hiddenTargetsReleased` when no capture is in flight,
  so the idle release 3 s after the glide takes them with the target; or
  free them when the collect finds no request pending.
- **Risk:** low. The next capture pays one renderbuffer and one buffer
  allocation, on a path that already tolerates a first capture.
- **Confidence:** high for the lifetime; medium for the size in practice.

### PA-R32: the pixel-format search is repeated for every window that takes a pane context (P3)

- **Where:** `apprt/win32/gl_pixel_format.zig` `choose` (the
  `while (i <= count)` loop over `describePixelFormat`); callers
  `apprt/win32/Surface.zig:1787`, `:1832`, `:1855`, `:1947`,
  `WindowPresenter.zig:970`.
- **Mechanism:** introduced by 69b5de77f6 (T2981). Each call asks the driver
  for its pick, describes it, and when it carries depth or stencil describes
  formats from 1 upward until one matches. The module's comment says the
  pick is deterministic per driver, but the result is not remembered, so
  every pane open on the GUI thread repeats the search.
- **Cost:** *computed* from the quoted numbers: on this box 15 driver calls
  per pane open (the twin is format 14 of 308). A driver with no twin makes
  all of them, 308 here, and logs nothing after the first time. The time per
  call was not measured (*inferred*: microseconds).
- **Trigger:** once per new pane window and per helper window; not for a
  reused window that already carries a format.
- **Fix:** remember the chosen format index per process after the first
  search, keyed on the driver's own pick.
- **Risk:** none.
- **Confidence:** high for the mechanism, medium for the size.

### PA-R33: window presenter path: a busy pane can now be drawn and composed twice per refresh (P3)

- **Where:** `renderer/gl_window_presenter.zig:352` (`swap_interval = 0`),
  `:364-367` (`composeHoldNs`: at most two composes per refresh);
  `apprt/win32/WindowPresenter.zig:892`, `:1014-1017`, `:1057-1072`.
- **Mechanism:** introduced by 3eb2c3435c (T3970). The blocking swap used to
  cap composes, and so each composed pane's frames, at one per refresh. The
  cap is now half a refresh, with no phase relation to the vblank, so under
  continuous output the presenter composes the whole window and each busy
  pane draws up to twice per refresh, and DWM shows one of the two.
- **Cost:** up to double the GPU work of the presenter and of each busy pane
  (*inferred*); 240 composes a second at 120 Hz (*computed*). Only with
  `GHOZTTY_WINDOW_PRESENTER=1`.
- **Fix:** none needed while the path is opt-in. If it is proposed as the
  default: hold to the next vblank once a compose has already gone out in
  this refresh.
- **Risk:** the half-period hold is what ended the 18-42 ms stalls, so any
  change needs the T3970 film.
- **Confidence:** high for the cap, medium for how often the second compose
  is reached.

### PA-R34: after a GPU reset, one driver fault discards the rebuilt context of every pane still on probation (P3)

- **Where:** `renderer/OpenGL.zig:278-279` (`driver_faults`, one counter for
  the process), `:296-299` (the debug callback bumps it for any context),
  `:1290` (`fault_mark` taken at this pane's rebuild), `:1033-1056`
  (`probationFault` compares the two and marks the pane lost), `:1182-1192`
  (`rebuildFault` does the same during the rebuild); `gl_robust.zig`
  (`rebuild_probation_ms = 3000`, `max_fault_discards = 8`,
  `reset_settle_floor_ms = 4000`).
- **Mechanism:** introduced by 339231bc80 (T4040). A reset loses every
  pane's context at once, so they rebuild together and are on probation
  together. A fault message for one context raises the shared counter, and
  each other pane on probation then discards its own healthy context at its
  next frame and waits out the floor again.
- **Cost:** *computed*: each discard is a full rebuild (context, five
  programs, targets, atlases) after a 4 s wait, for every pane in the
  process, and a pane can be discarded up to 8 times in a row, so one pane
  that keeps faulting can hold all the others blank for up to about 32 s
  after a reset.
- **Trigger:** only after a driver reset, and only if a fault message
  follows within 3 s. Rare.
- **Fix:** key the latch by context: pass the pane as the callback's user
  parameter and count per pane, or compare the current context in the
  callback.
- **Risk:** the callback may run on a driver thread, so the per-pane counter
  must stay atomic.
- **Confidence:** medium: the mechanism is read; how often a driver emits
  one of the listed messages for a healthy context after a reset is not
  known.

## Checked and found clean

| Checked | Result |
|---|---|
| T2977 skip and the interop lock | A skipped repeat never calls `begin`, so `locked` is false and `end` returns at `gl_comp_present.zig:1170`. No lock is left held. |
| T2977 after an idle or hidden release | `last_target` is null (`OpenGL.zig:1927`), so the next frame is a full draw, not a repeat. |
| T2977 debug seam | `debugRepeatPresent` is `comptime builtin.mode != .Debug` false in release and read once per process otherwise (`gl_comp_present.zig:140-153`). |
| T2930 collect timer on an idle pane | Armed only while a capture is in flight (`generic.zig:2621-2627` returns null otherwise); `armHeroSnapCollect` after a frame is one optional load. |
| T2930 and a hidden pane | `drawFrame` returns at the visibility check before `heroSnapshot` is registered (`generic.zig:2183`, `:2235`), as before. |
| T2930 and a lost context | `markLost` drops the fence and buffer names without deleting them (`OpenGL.zig:1093-1095`); `heroSnapCollect` returns for a defunct swap chain. |
| T2978 failure path | Every allocation precedes the swap (`cell.zig:120-150`, `errdefer comptime unreachable` at `:153`). |
| T2981 on the default path | The format sits on a 1x1 helper window there; the change costs and saves nothing but PA-R32's search. |
| T4040 on a healthy pane | `probation_until_ms` is null, so `faultBeforeDraw` and `probationFault` return after one load. |
| T4015 knob reads | `treeEnabled` / `treeExplicitlyOn` allocate and free one environment string per chain build (`gl_comp_present.zig:615-630`), not per frame. |
| T2771 overlay ranks | Work on attach and detach only; the record holds 16 entries. |
| GTK `dropReleasedFrameRefs` | Compiles out on win32 (`OpenGL.zig:1905`). |
| `Thread.zig` new timer handle | One more `xev.Timer` per renderer thread; idle unless a capture is in flight. |

## Not covered

- Nothing was measured. PA-R30's and PA-R31's sizes are computed from buffer
  dimensions; PA-R25's wait, PA-R32's per-call time and PA-R33's second
  compose rate need a box.
- The chrome host's own cost now that it is the default (the desk surface,
  `Overlay` and `FlatDesk` mirrors, shadow and glow layers, commits per
  layout pass, `panePlace` writing the clip radii on every pane move) belongs
  to areas W and M (PA-M19, PA-W findings). It was read only for its use of
  the shared device and for pane adoption.
- `viewer_comp.zig`, `shadow_layer.zig` and the viewer band layers
  (T4077..T4097) belong to areas V and W.
- The resize commit-hold and commit-at-frame work in `Window.zig`
  (T3968, T4083, T4093) belongs to area W.
- `src/apprt/gtk/` and the GTK-only branches of the shared renderer were
  read only far enough to confirm they compile out on win32.
- The translucency note under face99a07e is a correctness question; it was
  not traced past `setWindowTranslucent`.

## Summary

Counts over the 29 existing ids:

- **fixed (all rounds):** 14 (R01, R02, R04, R05, R06, R07, R08, R09, R11,
  R12, R14, R15, R16, R17). New this round: R11 by face99a07e (T2977), R12 by
  1915807420 (T2978), R14 by 1e1a8d5051 (T2980), R15 by 69b5de77f6 (T2981),
  R16 by d7f9df951c (T2982).
- **incomplete:** 1 of those 14 (R09; the remainder is T3091 and T3092)
- **still open:** 11 (R03, R19, R20, R21, R22, R23, R24, R26, R27, R28, R29),
  all unchanged code
- **changed:** 4 (R10, as before; R13 smaller and closed by measurement;
  R18 larger, see PA-R30; R25 now on the default path)
- **wrong:** 0
- **new:** 5 (PA-R30 P2, PA-R31 P2, PA-R32 P3, PA-R33 P3, PA-R34 P3)

Regressions from fix commits: PA-R30 (face99a07e, T2977), PA-R31's pixel
buffer (0365df128f, T2930), PA-R32 (69b5de77f6, T2981), PA-R33 (3eb2c3435c,
T3970), PA-R34 (339231bc80, T4040). None undoes the gain of the commit it
came from. No task exists yet for any of the five.

Open P0/P1 in this area: none. PA-R20 (T3141) remains the one that could
become P1 if the first frame after a pause measures over about 2 ms. PA-R25
(T3300) should be timed now that the chrome host and the pane tree are the
default.
