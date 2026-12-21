# Pane style (`macos-pane-style`) and glass panes

How a window's panes look: elevated cards on a gradient desk, glass panes,
focus glow and unfocused dimming. Read before touching `PaneElevation` /
`PaneDesk` / `PaneCard` / `PaneGlass` / `PaneFocusGlow`, window gradients, or
anything painted behind or over a pane. Settled in the pane-sidebar mock
(`docs/design/pane-sidebar.md` → Pane style). Stacking geometry is in
[stacked-panes.md](stacked-panes.md); resize pacing in
[terminal-resize.md](terminal-resize.md).

## Styles

- **`elevated`** (default): panes are slightly raised rounded cards (11pt
  radius, a soft two-layer shadow, a hairline rim) on a soft blue-to-teal
  **ocean** gradient. ONE spacing, 10pt, is every gutter: pane to pane (the
  gaps are still the dividers), pane to window edge, and around the rail
  (which takes no trailing margin of its own — the grid's is that gap).
- **`flat`**: the classic edge-to-edge look with a 1px `split-divider-color`
  line drawn down the middle of a 6pt gutter (`PaneLayout.Metrics.flatGap`) —
  a real gutter, because gutters are where the resize grips live. Its panes
  stack like any other.
- Geometry and palette live once in `PaneElevation`/`PaneDesk`/`PaneCard`
  (`Features/Splits/PaneElevation.swift`), used by the grid AND the hidden
  stashed-pane slots — the slots must lay out exactly like the grid or a
  restored pane would reflow.
- The expanded pane sidebar goes translucent so the gradient runs under it.
- A translucent terminal (`background-opacity` < 1) gets an equally
  translucent gradient.

## Window gradients and `--color`

**A window opened by hand (Cmd-N, the New Window menu item / palette command)
gets a random gradient by default**, exactly as **`+new-window --color=random`**
does. **`macos-window-gradient`** (`random` default | `ocean`) picks this:
`ocean` leaves a hand-opened window on the shared ocean desk instead
(`PaneDeskVariant.forNewWindow(_:style:gradient:)`; config read as
`Ghostty.Config.macosWindowGradient`). A window opened with `--color` keeps
its color either way, and a restored window keeps its persisted seed. Test:
`theOceanGradientLeavesANewWindowOnTheSharedDesk` (`PaneDeskTests`). In the elevated style that gives the window its OWN gradient
(`PaneDeskVariant`: a persisted seed; ONE random hue from the whole wheel, with
a soft spotlight from the top center, getting darker toward the
bottom-trailing corner on a dark theme and lighter on a light one, where a dim
pool of the **complementary** hue subtly lights that corner) and leaves the
terminals their theme color. An explicit `--color=#hex`, `random` on a split,
and `random` in the `flat` style still tint the terminal background; that
tint (and one picked with the background color picker) is saved with the pane
and comes back with a relaunch (`Leaf.tint`, see
[session-persistence.md](session-persistence.md#what-a-relaunch-restores)).
(See also `docs/design/window-color.md`.)

**Every pane in a window is the same glass.** A split inherits its parent's
`--color` tint unchanged, or none (`newSplit`); nothing shifts a new pane's
shade. (Splits used to be lightened 5% per generation "for depth", so each new
pane came out brighter than the last.)

## Glass panes (`macos-pane-glass`, default `true`, elevated only)

Each pane is a translucent sheet tinted with the terminal's own background
(Liquid Glass on macOS 26, a plain tint before — `PaneGlass`), so the
gradient's light and shade read through every pane.

**Tint levels**: every pane, focused or not, `PaneGlass.tint` 40%; under a
banner card `PaneGlass.bannerTint` 25%.

- The renderer stops drawing the terminal's background (`generic.zig`
  `pane_glass`, the same switch the `macos-glass-*` blur styles use).
- **Banner card**: the banner strip skips its base fill, and the card is a
  pane of glass of its own layered on top — the pane's sheet thins to
  `bannerTint` under it (the card publishes its frame up to `PaneCard` as
  `PaneBannerCardKey`), and the card itself is rim and drop shadow only, no
  white wash and no sheen (`SurfacePaneBanner.isGlass`). A white lift, or a
  second Liquid Glass sheet, greyed the gradient into a flat slab
  (`bannerOnGlassLetsTheGradientThrough`). `flat` and elevated-without-glass
  keep the wash.
- **Viewers**: template pages (markdown/code/diff/image) go see-through
  (`ViewerView.isOnGlass`, a `pane-glass` class in `viewer.css`); websites and
  HTML files keep their own background.
- **Titlebar**: the gradient runs up under it — the transparent-titlebar window
  turns on `.fullSizeContentView` and `titlebarAppearsTransparent` (macOS 26
  otherwise backs it with a material), and the desk sits behind the whole
  content stack. Any `.background(Color)` in that stack must pass
  `ignoresSafeAreaEdges: []` — SwiftUI's default extends it behind the
  titlebar.
- **Sidebar on glass**: the sidebar's card, in both modes, is an **unfocused
  pane's card** (`PaneSidebarCard` → `PaneCard`): the same corner radius,
  hairline rim, glass sheet and shadow as the panes beside it (not the viewer
  side panel's rounder, specular glass card). The header is no band of its own
  (the list starts below it); glyphs are
  the mock's icon set drawn natively (`PaneSidebarSymbol`), not SF Symbols.
  Folding a window or project group animates.
- **Hero mode holds its panes.** A hero slot holds a viewer
  (`ViewerView.holdForHero`) and a terminal (`SurfaceView.holdForHero`)
  until it lets go; while held, the grid cannot take the pane back. The grid
  can render once more as hero mode comes on, and a terminal wrapper built
  then (`SurfaceScrollView`) used to pull the terminal out of its slot and
  be thrown away with it: the hero showed nothing and no key stepped it.
  A wrapper now only takes a terminal that is not held, takes it back when
  hero lets go (`adoptSurface`, the newest wrapper — `scrollHost`), and
  leaves the frame and pty size of a terminal it no longer has alone.
  Test: `SingleWindowModeTests.heroModeCyclesTheWorkspacesPanes` (steps,
  draws, switch away and back, hero off).
- **Hero mode** shows its pane as the same glass card, under its pane header
  ([pane-header.md → In hero mode](pane-header.md#in-hero-mode)) — the hero container
  paints no fill of its own on glass (`HeroPaneContainer.isGlass`). It
  turns on over a single pane too, and the window's pane sidebar is out of
  the window while it is on (`PaneSidebarState.isSuppressed` — that window
  only; the shared hide/show flag is untouched). The carousel's preview
  tiles are small cards in the panes' look (`CarouselTile`): a soft drop
  shadow and a hairline rim (20% white, 40% hovered, 60% selected; black on
  a light theme), and the selected tile backlit like a focused pane, its
  light masked to outside the card. Their corner radius is their own, 5pt
  (a pane's 11pt is too round at that size). Unselected pictures fade to
  70%; the rim never fades. The carousel beside it
  starts **`macos-hero-carousel-width`** wide (points, default 130, clamped
  80–600, never more than 0.6 of the window — `HeroModeState.carouselWidth(in:)`),
  or at **`macos-hero-carousel-ratio`** of the window when that is set
  (unset by default; clamped 0.1–0.6), each time hero turns on, until its
  divider is dragged in that window: from then on the window keeps the
  dragged share (`HeroModeState.isCarouselResized`; a drag may go down to
  0.05, so a 130pt carousel is not snapped wider). Tests:
  `HeroCarouselRatioTests`, `SingleWindowModeTests.heroModeTurnsOnOverOnePaneWithoutTheSidebar`.
- **Cmd-Shift-Up/Down**: in hero mode, the previous/next pane
  (`HeroKeyNavigator`, which takes the chord first and swallows it — its
  monitor must return `handle`'s nil as nil; a `?? event` there let every
  step also reach the pane's `goto_window`, so each step switched windows
  too, v1.55.0–v1.55.2). **Hero mode never leaves its window**: the
  selection stops at the first and last pane (no wrap), and over a single
  pane the chord is swallowed and does nothing (it used to pass through to
  `goto_window`). Test: `SingleWindowModeTests.heroModeKeepsTheChordInItsWindow`.
  Outside hero mode the chord is `goto_window` previous/next — the default macOS binding
  here (upstream's is `jump_to_prompt`) — which walks the windows in the
  pane sidebar's all-windows order, wrapping
  (`BaseTerminalController.gotoWindow`; workspaces in single-window mode). A
  viewer pane handles the chord only when it has focus (`ViewerView.performKeyEquivalent`).
- **A stacked row has no solid cards**: a tucked card is a card of the
  strip's size, so nothing lies under a card on show and every card and strip
  is glass (see [stacked-panes.md](stacked-panes.md)).

## Focus: rim and glow only

- In the elevated style the **focused pane** (of several) is **backlit**: a
  soft white light behind the card spills past its edges onto the desk, masked
  to outside the card so it never lightens the pane's own glass
  (`PaneFocusGlow`, driven by `PaneView.isFocusedPane`; `PaneFocusGlowTests`).
- **On glass, focus changes only the rim and the glow.** The focused pane's
  hairline rim is lighter (34% white, against 10%); its sheet and content are
  exactly those of every other pane (`PaneGlass.tint`), nothing faded. (An
  unfocused pane used to get a thinner sheet and fade its terminal by
  `unfocused-split-opacity`, so focusing read as the pane lighting up; that is
  gone.)
- Upstream's unfocused dimming (a wash of `unfocused-split-fill` at
  `1 - unfocused-split-opacity` drawn OVER the pane) is not drawn on glass.
  `flat`, and `elevated` without glass, keep the wash and honor both keys.
- Any focus-driven fade animates opacity ONLY (`FocusFade`) — a strip click
  changes focus and a card's size in one update, and an
  `.animation(_:value:)` over the card would animate the frame too, resizing
  the terminal on every frame. `PaneCard.isDimmed` (one of several panes, not
  the focused one) is the switch for the non-glass wash.

## Tests

Measured on the composited window (how much of the desk in the gutter beside a
pane its glass hides): `glassPanesLetTheGradientThrough` (also writes a
ScreenCaptureKit capture of its own window),
`glassPanesLookTheSameFocusedOrNot`, `stackedRowCardsOnShowStayGlass`,
`heroModeIsGlassLikeAFocusedPane` (`PaneSidebarWindowTests`),
`bannerOnGlassLetsTheGradientThrough`; layout rule `noCardIsDrawnOverAnother`
(`PaneLayoutTests`).
