# Audit-10, area R: renderer and GPU (T4218)

- **Date:** 2026-12-09
- **Area:** R: renderer and GPU (`src/renderer/`, the win32 GL and
  composition presenter files, and the parts of `src/apprt/win32/` that
  drive them: `Surface.zig`, `Window.zig`, `WindowPresenter.zig`,
  `chrome_comp.zig` for its use of the shared device)
- **Audit:** audit-10 re-audit of `../audit-9/R-findings.md`
  (PA-R01..PA-R37)
- **Commit audited:** 2c97a82107 (audit-9 was f049aa58e2)
- **Input:** `../audit-9/R-findings.md`, `../audit-9.md`, the task files
  under `docs/design/windows-parity-tasks/`, and
  `git diff f049aa58e2 2c97a82107`

**Produced by Fable 5.2** (`claude-fable-5-2`), one read-only auditor.

**Method.** `git log f049aa58e2..2c97a82107` (44 commits) and
`git diff --stat` over `src/`, then the full diff of every area file that
changed, then the task file of every PA-R id (`status:`, `commits:`). Every
id that is not closed had its cited lines read again at HEAD; this round
most of them moved, because `OpenGL.zig`, `generic.zig`, `Thread.zig`,
`gl_comp_present.zig`, `gl_window_presenter.zig`, `storage_trim.zig`,
`opengl/buffer.zig`, `Surface.zig` and `Window.zig` all changed. Nothing was
built, run or measured. A cost is marked *quoted* (from a commit or task),
*computed* (from the code) or *inferred*. Confidence per row: **high** =
cited lines read at HEAD and the mechanism traced; **medium** = lines read,
but a runtime fact (driver, DWM, thread timing) decides the size. Ids
audit-8 already had as fixed were not traced again line by line.

**A note on ids.** The brief for this round says audit-9's highest R id is
PA-R38. It is PA-R37: audit-9's file ends "The next free id is PA-R38", and
no task or audit file names a PA-R38. New findings here therefore start at
PA-R38.

## What moved since audit-9

44 commits. Unlike audit-9, the renderer itself changed: seven fix commits
land in `src/renderer/`, and two resize commits change how `Window.zig`
holds and releases the panes' frames.

| File | Change |
|---|---|
| `src/renderer/OpenGL.zig` | +132: T3096 (`storage_trim_due`, `storageTrimResolve` `:1570-1575`), T3098 (`cells_oversized`, `noteCellStorage` `:1585-1588`, `noteStorage` `:1605`), T3091 (`hiddenTargetsReleased(hidden)` `:1979-2009`, `hiddenSwapShrinkEnabled` `:1890-1902`), T3092 (`hiddenWake` `:2200-2207`, `presDropSpare` `:2212-2235`). Cites below `:188` moved +8, below `:1511` +11, below `:1562` +36, below `:1883` +53, below `:1976` +71, below `:2193` +112 |
| `src/renderer/generic.zig` | +197 -40: T3090 (grid generation, `trimAtlases` call `:2035`, rebuild retry `:2116-2147`, upload guard `:2515`, `:2525`, `syncAtlasTexture` `:4565`), T3100 (`link_matches`, collect/apply `:1960-1982`), T3110 (1x1 color placeholder `:2534-2545`), T3096 (`:2348-2350`), T3098 (`:2462-2495`), T3091 (`:1627`) |
| `src/renderer/Thread.zig` | +8: T3092's `hiddenWake` call for a hidden pane's wakeup (`:848-854`). Cites below `:845` moved +8 |
| `src/renderer/gl_comp_present.zig` | +23: `Presenter.shrinkSwap` (`:1092-1105`, T3091). Cites below `:1081` moved +23 |
| `src/renderer/gl_window_presenter.zig` | +100: `SlotPair.dropSpare` (`:192-206`) and four tests (T3092). Cites below `:165` moved +40 |
| `src/renderer/storage_trim.zig` | +130: `Settle.due`/`resolve`/`awaiting_redraw` (T3096), `bufferNeed`/`bufferOversized`/`bufferTrimLen` (T3098) |
| `src/renderer/opengl/buffer.zig` | +18: `Buffer.trimTo` (`:88-95`, T3098) |
| `src/renderer/link.zig` | +277 -34: `Set.collect`, `Set.apply`, `Matches` (T3100) |
| `src/font/Atlas.zig`, `src/font/SharedGrid.zig` | area C's files, read here because the renderer thread runs them: `Atlas.shrinkTo`, `Atlas.isEmpty`, `SharedGrid.trimAtlases`, `AtlasTrim`, `generation` (T3090, T3110) |
| `src/apprt/win32/Surface.zig` | +17: `wakeRenderer` (`:1975-1980`, T3092), `windowMinimized` (`:3106-3114`, T3091). Cites between `:1972` and `:3096` moved +7, below that +17 |
| `src/apprt/win32/WindowPresenter.zig` | +47: `PaneLink.drop_owed` (`:325`), `dropSpareSlots` (`:443-466`), the wake in `sync` (`:722-729`) (T3092) |
| `src/apprt/win32/Window.zig` | +102 -20: T4154 and T3968 (`prelayoutForPos` `:22873-22875`, `:22909-22913`; `movedLatchOn`, `shrinkLatchOn`, `growLatchOn`; `growLatchGuard` `:23180-23223`) and T3106's flush at `WM_ENDSESSION`. Cites above `:22870` did not move; cites below `:23200` moved +56 |
| `src/apprt/win32/resize_burst.zig`, `resize_prelayout.zig` | `releaseWait` and its band constants (T4154); `Input.moved` (T3968). Pure, unit-tested |
| `src/apprt/win32/chrome_comp.zig`, `busy_light.zig`, `PaneView.zig`, `gl_pixel_format.zig`, `hero_snap_schedule.zig` | **unchanged** |
| `src/Surface.zig` | 129 lines changed (T3099, PA-C17): area C. Read for its effect on the renderer only |

Commits that touch the area's files:

| Commit | Task | PA id | What |
|---|---|---|---|
| 4d06925fe2 | T3091 | R09 remainder | a hidden pane's composition swap chain shrinks to 1x1 |
| d3c88e5ae2 | T3092 | R09 remainder | a hidden pane frees one of its two presenter slot textures (opt-in path) |
| f2ae0f7506 | T3096 | R18 (= M13) | a trim try is spent only on a frame that redraws |
| 7c98db7b80 | T3098 | R19 (= M15) | oversized cell buffers and their shadows are reallocated on the trim frame |
| 12194a466d | T3110 | R10 | an empty color atlas keeps a 1x1 GPU placeholder |
| c7beb047fe | T3090 | (area C/M id) | a grown font atlas is emptied back to 512 after a quiet minute |
| 0bc8405803 | T3100 | C18 | link regex matches are kept across frames |
| 15c308d6c5 | T3099 | C17 | a modifier press rebuilds the screen only when it can flip a link |
| cc77393d2e | T4154 | none | a right-edge grow is held and its release timed against the compose clock |
| 1ea63696ce | T3968 | none | shrink and left/top edge steps are held the same way |
| d3983b65d5 | T3106 | (area W) | session layout written off the UI thread; `Window.zig` gets a flush call only |
| 140e512323 | T3075 | (area M) | thread stack sizes; no renderer source |

Task state at HEAD: T3091, T3092, T3096, T3098 and T3110 are `done` with the
commits above. T3097 (PA-M14) is `skipped(not reproduced ...)`, measured.
T4064, T4065, T4066, T3141, T3142, T3144, T3298, T3299, T3300,
T3862..T3865, T4123, T4124, T4127, T4128, T4129, T4137, T4186, T4187 and
T4212 (PA-R37) are `todo` with `commits: []`. T2979 stays `skipped`, T4067
and T4181 `todo`. Follow-ups filed by this week's fixes: T4220 (blocked on
the night window), T4221, T4223, T4226, T4227 (all `todo`); T4225 was
closed as a duplicate of T4066.

## Verdicts

| PA | Verdict | HEAD where | Evidence | Task |
|---|---|---|---|---|
| R01 | **fixed** (high) | as audit-8 | 8d2be0f7b. | T2967 closed |
| R02 | **fixed** (high) | as audit-8 | 29302f08c, 1cde0416f. | T2968, T3074 closed |
| R03 | **still open** (high) | `renderer/OpenGL.zig:550-557` (per-pane `makeCurrent`), `:1438` (`initShaders`); `generic.zig:510-573` (`FrameState.init`), `:619-640` (`releaseAtlases`), `:2510-2547` | Re-read: each pane still has its own context, its own five programs and its own atlas copies. T3110 took the color copy away while the atlas is empty, so the atlas half (T4065) is now worth 0.25 MB per pane (*quoted*: T3110's accounting) until an emoji is drawn. T3110 puts the rest at about 1.9 MB per bare context plus about 4 MB of driver state made by rendering (*quoted*). | T4064, T4065 (P2), T4066 (P3), todo. T4065: note the smaller prize |
| R04 | **fixed** (high) | as audit-8 | 2cdc77abe. | T2970 closed |
| R05 | **fixed** (high) | as audit-8 | 5672c7165. | T2971 closed |
| R06 | **fixed** (high) | as audit-8 | 60ae989a0. Its grow-only half (R19) is now fixed too. | T2972 closed |
| R07 | **fixed** for steady state (high) | as audit-8 | 396aac1db. Idle caveat is R20. | T2973 closed |
| R08 | **fixed** (high); hole R30 smaller, see below | `OpenGL.zig:1511-1517`, `:1561-1575` | 6711c4e45, then f2ae0f7506. | T2974 closed |
| R09 | **fixed (incomplete)** (high) | `generic.zig:1411`, `:1577-1583`, `:1627`; `OpenGL.zig:1979-2009`; `gl_comp_present.zig:1092-1105`; `WindowPresenter.zig:443-466` | 4d06925fe2 (T3091) and d3c88e5ae2 (T3092) free what audit-9 listed. What remains is the pane that idled first: see the section below. | T3091, T3092 done; T4221 todo, P2 |
| R10 | **fixed (incomplete)** (high for the code, the size is *quoted*) | `generic.zig:2520-2547`; `font/Atlas.zig:500-504` | 12194a466d (T3110): the per-pane cost was accounted and its one shrinkable piece removed. The plateau itself is still the driver's; the remainder is R03's tasks. See below. | T3110 done; rest on T4064, T4066 |
| R11 | **fixed** for the composition path (high) | `OpenGL.zig:2012-2039` | face99a07e. Side effect R30 is smaller now; T4137 open. | T2977 closed |
| R12 | **fixed** (high) | as audit-8 | 1915807420. | T2978, T3010 closed |
| R13 | **changed**: smaller; closed by measurement (high for the code) | `generic.zig:2944`, `:2982`, `:2992` | Unchanged code, moved lines. | T2979 skipped; T4067 todo, P2 |
| R14 | **fixed** (high) | as audit-8 | 1e1a8d5051. | T2980 closed |
| R15 | **fixed** where the driver has a matching format (high for the code) | `apprt/win32/Surface.zig:2010-2024` | 69b5de77f6. Side effect R32 open. | T2981 closed |
| R16 | **fixed** (high) | `apprt/win32/Window.zig:26037-26041`, `:9098-9112`; other callers `:8229`, `:26722` | d7f9df951c. Moved +56; read at the new lines. | T2982 closed |
| R17 | **fixed** (high) | as audit-8 | d6732bc4da. | T2983 closed |
| R18 | **fixed** (high) | `storage_trim.zig:140-166` (`due`, `resolve`), `:189-194`; `OpenGL.zig:1517`, `:1570-1575`; `generic.zig:2348-2350` | f2ae0f7506 (T3096). A re-present spends no try. The idle pane's case is R30. See below. | T3096 done; T4223 todo (harness) |
| R19 | **fixed** (high) | `renderer/opengl/buffer.zig:88-95`; `generic.zig:2462-2495`; `storage_trim.zig:75-96`; `OpenGL.zig:1605` | 7c98db7b80 (T3098). See below. | T3098 done |
| R20 | **still open**, a little smaller (high mechanism, medium size) | `generic.zig:1461-1478`, `:1569-1638`, `:2332-2337`, `:2363-2369`, `:2427-2446`, `:2510-2547`, `:4555-4575`; `OpenGL.zig:1979-2009`; `gl_comp_present.zig:1021-1082` | Re-read. The first frame after an idle release still re-creates the target and the shared texture and re-uploads the grayscale atlas. It no longer re-uploads an empty color atlas: `releaseAtlases` leaves a 1x1 color copy alone (`:630`), and the empty-atlas branch keeps it 1x1 (`:2534-2545`). Still not timed. | T3141 todo, P2; note the color half |
| R21 | **still open** (high) | `OpenGL.zig:1548-1556`; `opengl/Target.zig:31-37` | Re-read: `grow_only` on for every win32 target, `capacityFor` rounds to 256. | T3142 todo, P2 |
| R22 | **still open** (high) | `apprt/win32/Surface.zig:3062-3070` (allocates when the length differs), `:3094` (`shouldCapture(.., .terminal, ..)`), `:3155` (flag cleared), `:3266` (publish frees the buffer when no request is pending) | Re-read at the moved lines. | T3144 todo, P2; re-cite |
| R23 | **still open** (high mechanism, medium size) | `renderer/Thread.zig:836` (`consume`), `:861-866` (capped pane arms a timer), `:954-957` (hidden returns); `wake_coalesce.zig:41-52` | Re-read. A hidden pane's wakeup now also runs `hiddenWake` (`:848-854`): one null check on the default path, one atomic load on the presenter path. | T3298 todo, P2; re-cite |
| R24 | **still open** (high) | `renderer/Thread.zig:827-830` above `:836` | Re-read: unchanged. | T3299 todo, P3 |
| R25 | **changed**: larger (audit-7's verdict stands) (medium) | `gl_comp_present.zig:440-447`, `:1207-1228`; `chrome_comp.zig:1422`, `:2284-2321` | Re-read. One more call now runs on the shared device from each pane's thread: T3091's `ResizeBuffers` at hide (`:1096`) and again on the first frame back (`:1148`, via `resizeSwapInner` `:988`). Still untimed. | T3300 todo, P3 |
| R26 | **still open** (high) | `apprt/win32/Window.zig:26687-26718` (`WM_ACTIVATE` -> `inUseChanged`), `:11011-11017`, `:5363-5376`; `apprt/win32/Surface.zig:2121-2128`; `renderer/Thread.zig:496`, `:588`; `generic.zig:2332-2358` | Re-read at the moved lines. | T3862 todo, P2; re-cite |
| R27 | **still open** (high) | `apprt/win32/Window.zig:5369-5375`, `:5424`, callers `:5354` and `:11016`; `apprt/win32/App.zig:383` | Re-read; `App.zig` moved +1. | T3863 todo, P3 |
| R28 | **still open** (high mechanism, medium size) | `renderer/gl_comp_present.zig:452`, `:471-500`, `:510-522`, `:776-785` | Unchanged lines (the file's only hunk is below them). | T3864 todo, P3 |
| R29 | **still open** (high) | `renderer/OpenGL.zig:2088-2095`, `:2191`; `apprt/win32/WindowPresenter.zig:319`, `:60` | Re-read. T3092's `dropSpare` keeps the pending slot, which is the one `reclaim` redraws over, so the path is as it was. | T3865 todo, P3; re-cite |
| R30 | **changed**: smaller (high mechanism) | `renderer/Thread.zig:731-744` (`trimCallback`); `generic.zig:2332-2358`; `OpenGL.zig:1570-1575`, `:2023-2027`; `storage_trim.zig:156-166`, `:193` | The trim is no longer lost, only postponed. See below. | T4123 todo, P2; retitle and narrow |
| R31 | **still open** (high for the lifetime) | `renderer/OpenGL.zig:2270-2284` (`snap_rbo`), `:2313-2328` (`snap_pbo`), `:1979-2009`; `apprt/win32/Surface.zig:3276-3297` | Re-read: the new hidden-only work in `hiddenTargetsReleased` shrinks the swap chain and drops a presenter slot, and still does not touch the snapshot renderbuffer or pack buffer. | T4124 todo, P2; re-cite. The `hidden` branch at `OpenGL.zig:1993-2004` is now the natural place for it |
| R32 | **still open** (high mechanism) | `apprt/win32/Surface.zig:2010-2024`; `gl_pixel_format.zig:69` | Re-read. | T4127 todo, P3 |
| R33 | **still open** (high for the cap) | `renderer/gl_window_presenter.zig:392`, `:404-407`; `WindowPresenter.zig:939`, `:1104-1112` | Re-read; opt-in path. | T4128 todo, P3; re-cite |
| R34 | **still open** (medium) | `renderer/OpenGL.zig:286-287`, `:304-307`, `:1037-1041`, `:1190` | Re-read. | T4129 todo, P3 |
| R35 | **still open** (high mechanism, medium CPU share) | as audit-9 (`chrome_comp.zig`, `busy_light.zig` unchanged; `Window.zig:17105-17142`, `:10776-10784` above the changed hunks) | Unchanged. | T4186 todo, P2 |
| R36 | **still open** (high sequence, medium trim cost) | `apprt/win32/chrome_comp.zig` as audit-9; `apprt/win32/Window.zig:18910-18916`, `:25967-25969` | The `WM_TIMER` case moved +56; read there. | T4187 todo, P3; re-cite |
| R37 | **still open** (high for the cycle count) | `apprt/win32/Surface.zig:6415` (`keyModeSnapshot` before the mode check), `:6539` (`keyCallback(event)`, no hint); `src/Surface.zig:4638-4643` | Re-read at the moved lines; filed since audit-9. | T4212 todo, P3 |

## Notes on individual items

### PA-R09: both listed remainders are fixed; the common case is not reached

- **T3091 (4d06925fe2).** `hiddenTargetsReleased(hidden)` now calls
  `Presenter.shrinkSwap` after `releaseShared`
  (`OpenGL.zig:1984-1996`), which resizes the chain's buffers to 1x1
  (`gl_comp_present.zig:1096`). `begin` sees `texture == null` on the first
  frame back and grows the chain again (`:1147-1148`). Skipped for an idle
  release, for a minimized window (`Surface.windowMinimized`,
  `Surface.zig:3111-3114`) and with `GHOZTTY_HIDDEN_SWAP_SHRINK=0`.
  *Quoted*: a 4-pane tab sent behind a new tab costs +0.3 MB of dedicated
  GPU memory against +13.3 MB without it.
- **T3092 (d3c88e5ae2).** On the opt-in window-presenter path the release
  frees the slot texture a reveal would not show
  (`OpenGL.zig:2212-2235`, `WindowPresenter.zig:443-466`,
  `gl_window_presenter.zig:192-206`). *Quoted*: +10.1 MB against +17.7 MB
  for the same 4-pane case. One pane-sized slot per hidden pane stays, by
  design: it is the frame the reveal shows.
- **What remains (T4221, todo, P2).** `releaseFramesNow` returns at
  `generic.zig:1577-1583` when the frames were already released:

  ```zig
  if (self.frames_released) {
      // The frames went idle first and kept the picture.
      if (comptime outlives) {
          if (reason == .hidden) self.api.purgePresented();
      }
      return;
  }
  ```

  OpenGL has no `presented_target_outlives_frame`, so for a pane that went
  idle (3 s without a draw, `:1448`) before its tab went behind,
  `hiddenTargetsReleased(true)` never runs: the swap chain stays full size
  and both presenter slots stay. On a tab of panes at a prompt, every pane
  except the focused one with a blinking cursor has idled, so this is the
  usual state at a tab switch (*inferred* from the idle timer; T4221 says
  the same). T3091's +0.3 MB figure is for panes that had drawn within 3 s.
  T4221 is already filed with the right fix; nothing to add but that it
  carries most of T3091's benefit.
- Also kept by design: a minimized window's visible-tab panes keep their
  chains for the taskbar preview.

### PA-R10: accounted, one megabyte per pane removed, the rest is PA-R03

T3110 (12194a466d) measured what a pane costs (*quoted* from the task):
about 1.9 MB for a bare GL context, about 0.9 MB for composition
presentation, 0.25 MB for the grayscale atlas copy, 1 MB for the color atlas
copy, and about 4 MB of driver state made by rendering. The color copy was
1 MB of zeros, uploaded because `Atlas.clear` marks the whole atlas
modified. The fix (`generic.zig:2534-2545`):

```zig
if (self.font_grid.atlas_color.isEmpty()) {
    if (frame.color.width > 1) {
        const tex = try self.api.initAtlasTexture(&.{ .data = undefined, .size = 1, .format = .bgra });
        frame.color.deinit();
        frame.color = tex;
    }
    break :texture;
}
```

Traced: a frame starts with a 1x1 color texture (`:545-549`);
`color_modified` is advanced before the check (`:2527`), so an empty atlas
is looked at once per `modified` bump and never uploaded; the first color
glyph bumps `modified`, `isEmpty` is false, and `syncAtlasTexture` sees
`atlas.size != texture.width` (`:4565`) and allocates and uploads the whole
atlas. `isEmpty` is read under the grid's shared lock (`:2523`), and `nodes`
only changes under the exclusive one. *Quoted*: ten visible splits peak at
+74 to +75 MB of dedicated GPU memory instead of +88 MB.

Incomplete in the sense audit-3 gave the id: the driver still keeps each
pane's slice at the peak pane count; the slice is smaller, not gone. The
remaining 6 MB or so per pane is the context and its programs, which is
PA-R03 (T4064, T4066). No new task needed.

### PA-R18: fixed

`surfaceSize` now only records that a trim is due (`OpenGL.zig:1516-1517`),
and `drawFrame` resolves it once it knows whether the frame redraws
(`generic.zig:2348-2350`, `OpenGL.zig:1570-1575`). `Settle.resolve`
(`storage_trim.zig:156-166`):

```zig
if (!redraws) {
    if (due_now) self.awaiting_redraw = true;
    return false;
}
self.awaiting_redraw = false;
if (!due_now) return false;
self.attempts += 1;
return true;
```

A re-present spends no try, and `dueInMsAfter` returns null while
`awaiting_redraw` is set (`:193`), so the pane is not woken again: before
the fix three forced frames went by in a few milliseconds; now there is one
forced wakeup per settle and then nothing until a real redraw. The other
half of the task's title (a tab-hidden pane never trims) is covered by the
hidden release, as the commit says, with T4221's gap. The unit test
`Settle.resolve` covers the logic; the on-box synchronized-output case is
T4223.

### PA-R19: fixed

On a trim frame, a cell buffer holding more than 4x its need is reallocated
at 2x (`generic.zig:2469-2484`), and `Buffer.trimTo` frees the shadow with
it (`opengl/buffer.zig:88-95`); the next `sync` finds
`shadow.bytes.len != capacity` and resets it (`:99-103`), so the whole
buffer is uploaded once. The need is floored at the grid
(`storage_trim.zig:81-83`), so a cleared screen does not trim. The frame's
verdict feeds `storage.oversized` (`OpenGL.zig:1605`), so the settle timer
comes back for the cell buffers alone. OpenGL has one swap-chain frame
(`OpenGL.zig:41`), so one trim frame covers all of a pane's cell buffers.
*Quoted*: `bg 23716 -> 1610` on the box.

Two bounds that are by design, not defects: a buffer between 2x and 4x its
need is kept (the slack that stops a trim/grow cycle), and a settle gets at
most three trims (`max_attempts`). The per-frame cost added is one pass over
the row lists to count queued cells (`generic.zig:2464-2468`), which
`syncFromArrayLists` already does once more; negligible.

Like every storage trim, it runs only on a frame that redraws: see PA-R30.

### PA-R30: changed. The trim is postponed to the next redraw, not lost

Audit-6 found that an idle pane's three trim tries were spent on forced
frames that turned out to be skipped repeats, after which nothing trimmed
until the next size change. With f2ae0f7506 the sequence for a pane that is
resized and then left alone is:

1. `trimCallback` forces a frame one second after the size settles
   (`Thread.zig:731-744`).
2. `updateFrame` finds nothing dirty, so `needs_redraw` is false
   (`generic.zig:2332-2337`); `storageTrimResolve(false)` parks the trim
   and spends no try; `presentLastTarget` returns at the skipped repeat
   (`OpenGL.zig:2023-2027`).
3. `armStorageTrim` gets null (`storage_trim.zig:193`). No more wakeups.
4. The next frame that redraws, for any reason, takes the trim. That
   includes the first frame after the 3 s idle release, which always
   redraws (`redraw_after_release`, `generic.zig:2336`).

So the oversized swap chain, shared texture and (since T3098) cell buffers
of a resized pane are now held until that pane next draws, instead of until
its next resize. For a focused pane with a blinking cursor that is under a
second; for an unfocused pane with no output it is unbounded. The idle
release at 3 s already frees the render target and the shared texture, so
what such a pane keeps is the swap chain at its high-water buckets and the
cell buffers.

**How T4123 should change.** Its title ("an idle pane never shrinks its
composition swap chain after a resize") is no longer true. Narrow it to:
"the settle trim waits for the pane's next redraw; make the trim frame of a
pane that CAN redraw (not in synchronized output, no held prompt redraw)
redraw". The cheap way is the one `redraw_after_release` already uses: when
`trimCallback` fires, set a renderer flag that makes `needs_redraw` true for
that one frame, unless the terminal is in synchronized output. Keep
`awaiting_redraw` for the cases T3096 was written for. Priority stays P2
until the held size is measured; *inferred*, the swap chain alone is tens of
MB per pane after a 4K maximize (T4123's own estimate, *quoted*).

### PA-R13, PA-R25, PA-R35, PA-R36

As audit-9; nothing in their code or tasks moved except the line numbers
given in the table.

## Fix-commit review

- **4d06925fe2 (T3091).** Fixes what it names; the gap is T4221 (above).
  `shrinkSwap` returns early while the shared texture exists or the interop
  lock is held (`gl_comp_present.zig:1093`), so it cannot run mid-frame, and
  a refused resize leaves the chain as it was. `windowMinimized` is one
  `IsIconic` call from the renderer thread per hidden release. New cost: one
  `ResizeBuffers` when the pane hides and one on its first frame back; see
  PA-R39. Whether the reveal shows a clean frame is T4220 (blocked on the
  night window), not judged here.
- **d3c88e5ae2 (T3092).** Lock order in `dropSpareSlots` is link mutex,
  presenter mutex, release mutex (`WindowPresenter.zig:444-457`), the same
  order `rejoin` (`:408-413`) and `unlink` (`:473-475`) use; `sync` holds
  only the presenter mutex when it wakes the renderer (`:722-729`). No
  inversion found. Two small leftovers, both on the opt-in path, neither
  worth a task on its own:
  (1) `hiddenWake` returns before `presDropSpare` when the device is lost
  (`OpenGL.zig:2204`), and `presDropSpare` returns before `dropSpareSlots`
  when a slot is drawn but not yet published (`:2213`); in both cases
  `drop_owed` stays set, so every later `sync` that finds the pane
  uncomposed wakes its renderer again (`WindowPresenter.zig:727-728`) until
  one wake gets through. Bounded by the number of layout passes.
  (2) A successful `hiddenWake` ends in `gl.finish()` (`OpenGL.zig:2206`), a
  blocking flush on a hidden pane's thread; once per hide.
  The default composition path pays one null check per hidden wakeup
  (`OpenGL.zig:2202`).
- **f2ae0f7506 (T3096).** Fixes PA-R18 as written. It changes PA-R30 from
  "lost" to "postponed" and leaves the idle pane's case open (above). No new
  cost: `Settle.due` is a compare per frame.
- **7c98db7b80 (T3098).** Fixes PA-R19. `trimTo` discards the buffer's
  contents and the frame's `sync` re-uploads everything, once per trim.
  `try frame.cells_bg.trimTo(..)` (`generic.zig:2474`) propagates a GL
  error out of `drawFrame` like the syncs beside it. No regression found.
- **12194a466d (T3110).** Fixes the piece of PA-R10 it names (above). The
  Mac half is T4226; the regression assertion is T4227.
- **c7beb047fe (T3090; area C/M's id, this area's threads).** Read in full
  because the renderer thread runs it.
  - Steady state: `trimAtlases` is called on every `updateFrame`
    (`generic.zig:2035`) and returns after two atomic loads per atlas when
    nothing is due (`SharedGrid.zig:432-433`), plus one
    `std.time.milliTimestamp()` per frame build. Negligible.
  - A trim: exclusive grid lock, a 512x512 allocation, a pass over the
    glyph map (`:475-482`), then every pane on the grid rebuilds all its
    cells and re-rasterizes the glyphs on screen on its next frame build
    (`generic.zig:2036-2038`). At most once per quiet period, which doubles
    up to 32 minutes when a trim buys nothing (`SharedGrid.zig:108-114`).
  - A pane that did not do the trim keeps cells built under the old
    generation until its next `updateFrame`. `drawFrame` refuses to upload
    the new atlas for it meanwhile (`generic.zig:2515`, `:2525`), so its
    old texture and old cells stay consistent. One path would not be:
    a pane whose atlas copies were released (idle or hidden, so 1x1) and
    which then draws WITHOUT a frame build would draw glyphs against the
    1x1 texture. On win32 every draw that can follow a release comes
    through `renderCallback`, which builds first (`Thread.zig:963-996`);
    the only draw without a build is the 8 ms draw timer for animations
    (`:923`), and an animating pane never idles. `draw_now` is driven only
    by the Mac display link (`generic.zig:1146-1148`). So no defect found
    on win32; recorded because the guard depends on that ordering.
  - Remainder: nothing runs the trim when no pane on the grid builds a
    frame. PA-R38 below.
- **0bc8405803 (T3100, PA-C18).** The renderer half is sound: the matches
  are invalidated on every dirty frame (`generic.zig:1853-1857`) and on a
  config change (`:3070-3071`), collected only when invalid and a link can
  highlight (`:1960-1972`), and filtered per frame by `apply`
  (`link.zig:179-215`), which is a linear walk of the spans. `seams` are
  skipped when the matches are still valid (`generic.zig:1927`). The
  retained storage is one coordinate per matched cell. No added cost found.
- **15c308d6c5 (T3099, PA-C17; area C's file).** Effect on this area: a
  modifier press that cannot flip a link no longer sets `dirty.clear` or
  queues a render, so the renderer builds two fewer full frames per capital
  letter. A press that does flip one still sets `dirty.clear`, which also
  invalidates T3100's matches (`generic.zig:1853-1857`); with the default
  link (hover plus Ctrl) nothing was collected while Ctrl was up, so that
  costs nothing extra. The mods update still takes the plain
  `renderer_state.mutex`, not the priority lock; area C's to judge.
- **cc77393d2e (T4154) and 1ea63696ce (T3968).** These change when the
  panes' frames and the chrome are released during a window-edge drag.
  Every edge step that is not under the burst is now held to the frame
  change (`Window.zig:22909-22913`, `:22931-22934`), and
  `growLatchGuard` waits on the GUI thread until the release will land in a
  fixed band ahead of the next compose. The wait is a busy spin. PA-R40
  below. The pure halves (`resize_burst.releaseWait`,
  `resize_prelayout.Input.moved`) have unit tests.
- **d3983b65d5 (T3106), 140e512323 (T3075), c7ff8eab01 (T3069).** No
  renderer or presenter source. `Window.zig` gained one call
  (`flushSessionLayout` at `WM_ENDSESSION`). Areas W, M and C.
- **fe710affd9 (T3097, PA-M14, measured).** *Quoted*: a closed window's GPU
  memory is freed within 2.5 s with every other pane idle and not
  presenting. That closes the one open question audit-2 left on T2968's
  shared device (PA-R02); no change to its verdict.

## New findings

### PA-R38: a grown font atlas is only trimmed when some pane on its grid builds a frame (remainder of T3090)

- **Where:** `src/renderer/generic.zig:2035` (the only caller of
  `SharedGrid.trimAtlases`, inside `updateFrame`);
  `src/renderer/Thread.zig:954-957` (a hidden pane returns before
  `updateFrame`); `src/font/SharedGrid.zig:431-433`.

  ```zig
  _ = self.font_grid.trimAtlases(self.alloc, std.time.milliTimestamp());
  ```

- **Mechanism:** the trim is polled from frame builds; nothing arms a timer
  for it. A burst of CJK or emoji grows the atlas; if every pane on that
  grid then stops building frames before the 60 s quiet period ends, the
  atlas keeps its grown size until one of them next builds a frame. A pane
  builds no frame while it is hidden, or while it is visible with no output
  and no blinking cursor (an unfocused window). So "run a CJK-heavy command,
  switch to another app" leaves the grown atlas in place for as long as the
  terminal sits untouched, which is exactly when the memory matters.
- **Cost:** *computed* from the atlas sizes: the CPU copy of a grayscale
  atlas grown to 2048 is 4 MB, a color atlas grown to 2048 is 16 MB, per
  font grid (usually one). The per-pane GPU copies are not part of this:
  the idle and hidden releases already drop them (`generic.zig:619-640`).
  Not measured.
- **Fix:** when `updateFrame` sees `grown_at != 0` for either atlas, arm a
  one-shot timer on the renderer thread for the remaining quiet time (the
  shape `armStorageTrim` has, `Thread.zig:724-729`) whose callback forces
  one frame build. One timer per pane is more than needed; the first to
  fire does the trim and the rest find nothing due.
- **Risk:** low. A forced build on a hidden pane must still be allowed to
  call `trimAtlases` (today `renderCallback` returns first), or the timer
  should call it directly; the trim takes the grid's exclusive lock, which
  the renderer thread may already take in `renderGlyph`.
- **Priority:** P3. **Confidence:** high for the mechanism (single caller,
  read at HEAD), medium for how often the state occurs.

### PA-R39: a tab switch now resizes each recently drawn pane's swap chain twice, at once, with no delay (cost of T3091, unmeasured)

- **Where:** `src/renderer/generic.zig:1411` (`setVisible(false)` releases
  at once), `:1627`; `src/renderer/OpenGL.zig:1993-1995`;
  `src/renderer/gl_comp_present.zig:1096` (shrink), `:1147-1148` and `:988`
  (grow on the first frame back).

  ```zig
  if (hidden and hiddenSwapShrinkEnabled() and !self.rt_surface.windowMinimized()) p.shrinkSwap();
  ```

- **Mechanism:** hiding a pane now calls `IDXGISwapChain::ResizeBuffers` to
  1x1, and its first frame after it is shown calls it again to the pane's
  buckets, on top of the target, shared-texture and atlas work T2975
  already put on that frame (PA-R20). Both calls run on the D3D11 device
  the other panes and the chrome present on (PA-R25). The release is
  immediate, so stepping through tabs with Ctrl+Tab shrinks and regrows the
  chain of every pane on every tab passed over.
- **Cost:** *inferred*. The commit measured memory only (+0.3 MB against
  +13.3 MB); nothing times the first frame back with the shrink on and off,
  and T4220 checks pixels, not latency.
- **Fix:** measure first: `hidden-window-memory.ps1` already has the A/B
  knob (`GHOZTTY_HIDDEN_SWAP_SHRINK=0`); time the tab-switch first frame in
  both arms with the resize trace. If it shows, delay the shrink (not the
  target release) by a second or so after the hide, so a pass-through tab
  never shrinks. T4221's fix adds the same call for idle-first panes, so
  measure before it lands.
- **Risk:** a delay needs a timer on a hidden pane's thread and must not
  fire after the pane is shown again.
- **Priority:** P3. **Confidence:** high that the two calls happen (read at
  HEAD), low for their size.

### PA-R40: every held window-edge drag step busy-spins the GUI thread until its release lands in a band tuned at 120 Hz for a web page (T4154, T3968; overlaps area W)

- **Where:** `src/apprt/win32/Window.zig:23180-23223` (`growLatchGuard`),
  `:22909-22913` (which steps are held), `:23128-23133`, `:23148-23153` and `:23162-23170`
  (the moved, shrink and grow latches, all default on); `src/apprt/win32/resize_burst.zig:146-171`
  (`releaseWait` and its constants).

  ```zig
  const until = now + wait;
  while (true) {
      var t: i64 = 0;
      _ = w32.QueryPerformanceCounter(&t);
      if (t >= until) break;
      std.atomic.spinLoopHint();
  }
  ```

  ```zig
  const grow_latch = !burst and edge_grow != null and growLatchOn();
  const shrink_latch = !burst and edge_grow == null and shrinkLatchOn();
  ...
  self.frame_hold_grow = grow_latch or shrink_latch;
  ```

- **Mechanism:** before audit-9 the latch was opt-in
  (`GHOZTTY_RESIZE_GROW_LATCH`). It is now on by default for a grow, and
  T3968 added the same hold for a shrink and for left/top steps, so every
  edge step outside the burst goes through the guard. The guard computes
  how far ahead of the next compose the release would land and, if that is
  outside 0.3 to 5.5 ms, spins until it is 3.5 ms ahead
  (`release_ahead_min_us`, `_max_us`, `_aim_us`). It applies to every
  window, with or without a viewer pane; the band's reason is a WebView
  page's timing (*quoted* from `resize_burst.zig`: "too late for the page,
  which needs about 8.7 ms"), filmed on a 120 Hz display.
- **Cost:** *computed* from `releaseWait`. The wait is at most one compose
  period minus the aim plus the lower bound: about 5.1 ms at 120 Hz and
  about 13.5 ms at 60 Hz, per step, with a core spinning. If the release
  phase were uniform over the period, the mean would be about 1.3 ms per
  step at 120 Hz and about 5.3 ms at 60 Hz, where two thirds of the period
  is "too early". The phase is not uniform (each step follows the last
  release), so these are bounds and an illustration, not a measurement. The
  films score frames, not the GUI thread's time or the step rate.
- **Fix:** three separable parts. (1) Time it: the resize trace already
  logs `grow-latch-wait-us`; add its sum and count to `edge-drag-rate.ps1`
  and run it at 60 Hz as well as 120 Hz. (2) For waits above a millisecond
  or so, wait on a high-resolution waitable timer for all but the last
  part and spin only the tail (the presenter's pacer already has one,
  `WindowPresenter.zig:1081-1112`). (3) Decide from a film whether a window
  with no composition-hosted viewer needs the band at all, or only the hold.
- **Risk:** the night films are the oracle for T4154 and T3968; any change
  to the wait must be re-filmed, and a sleep that overshoots puts the
  release on the wrong compose.
- **Priority:** P3 (a drag is short and the spin is deliberate); a 60 Hz
  measurement could raise it. **Confidence:** high for the spin and its
  bounds (read at HEAD), low for the mean and for whether a terminal-only
  window needs it. Area W should own it if it reports the same lines.

The next free id is PA-R41.

## Checked and found clean

| Checked | Result |
|---|---|
| `Settle.resolve` / `dueInMsAfter` (T3096) | A re-present parks the trim with no timer; a size change clears the park (`storage_trim.zig:134`). |
| `Buffer.trimTo` then `sync` (T3098) | The shadow is freed and reset on the next sync; one full upload per trim. |
| Empty color atlas (T3110) after an idle release | `releaseAtlases` leaves a 1x1 copy alone, so no re-upload on the first frame back. |
| Grid generation guard (T3090) on win32 | Every draw that can follow a release is preceded by a frame build; see the review. |
| `dropSpareSlots` lock order (T3092) | Same order as `rejoin` and `unlink`. |
| `hiddenWake` on the default composition path | One null check per hidden wakeup. |
| `link.Set.apply` per frame (T3100) | A linear walk of stored spans; no string, no regex. |
| `shrinkSwap` mid-frame | Refused while the shared texture exists or is locked. |
| Idle-trim timer (R36) after the `Window.zig` shift | Unchanged code at `:18910-18916` and `:25967-25969`. |

## Not covered

- Nothing was measured. PA-R39's and PA-R40's sizes, PA-R38's frequency,
  PA-R30's held size, PA-R20's first frame, PA-R25's lock wait and PA-R35's
  CPU share all still need a box.
- Ids audit-8 held as fixed (R01, R02, R04..R08, R11, R12, R14..R17) were
  not traced again; R08, R11, R15 and R16 were read at their moved lines.
- `src/Surface.zig`, `src/font/Atlas.zig`, `src/font/SharedGrid.zig` and
  `src/termio/stream_handler.zig` belong to area C; the font files were read
  in full for T3090 and T3110, the others only where they reach the
  renderer.
- `layout_writer.zig`, `session_layout.zig`, `App.zig`'s T3106 and T3075
  hunks, and the 30 files T3075 touched for thread stack sizes belong to
  areas W and M. Whether a reveal after T3091 shows a clean frame is T4220.
- T4154's and T3968's frame scores are the night film's; this audit read the
  code that produces the wait, not the films.

## Summary

Counts over the 37 existing ids:

| Fixed (all rounds) | of which incomplete | Still open | Changed | Wrong | New |
|---|---|---|---|---|---|
| 17 | 2 (R09, R10) | 17 | 3 (R13, R25, R30) | 0 | 3 (R38, R39, R40) |

- **fixed (all rounds):** 17 (R01, R02, R04, R05, R06, R07, R08, R09, R10,
  R11, R12, R14, R15, R16, R17, R18, R19). **New this round:** R18
  (f2ae0f7506, T3096), R19 (7c98db7b80, T3098), R10 (12194a466d, T3110,
  incomplete). R09 gained two more fixes (4d06925fe2, T3091; d3c88e5ae2,
  T3092) and is still incomplete.
- **incomplete:** 2 of those 17 (R09: the idle-first pane, T4221; R10: the
  per-context remainder, on PA-R03's T4064 and T4066)
- **still open:** 17 (R03, R20, R21, R22, R23, R24, R26, R27, R28, R29, R31,
  R32, R33, R34, R35, R36, R37); most cites re-pinned
- **changed:** 3 (R13 and R25 as audit-9; R30 smaller: its trim is
  postponed to the next redraw, not lost, and T4123 should be narrowed)
- **wrong:** 0
- **new:** 3 (R38 P3: atlas trim needs a frame build; R39 P3: two
  `ResizeBuffers` per pane per tab switch, unmeasured; R40 P3: GUI-thread
  spin on every held edge-drag step)

Fixed (all rounds) 17 / of which incomplete 2 / Still open 17 / Changed 3 /
Wrong 0 / New 3.

Open P0/P1 in this area: none. PA-R20 (T3141) and PA-R35 (T4186) remain the
two that a measurement could raise to P1; T4221 is the one follow-up whose
size is known to be large (it gates most of T3091's saving).
