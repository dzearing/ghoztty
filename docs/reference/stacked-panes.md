# Stacked panes, gutters and resizing

Read before touching pane layout, stacking/minimizing, strips, gutters or
divider/grip drags, glides, or focus handoff between panes. Pane looks (glass,
tints) are in [pane-style.md](pane-style.md); dragging a pane or strip to a new
place is in [pane-rearrange.md](pane-rearrange.md).

Code: `PaneLayout.swift` (pure; `Features/Splits/PaneLayout.swift`), `PaneStackState.swift`, `PaneStage.swift`,
`PaneStackTab.swift`. Tests: `PaneLayoutTests`, `PaneStackStateTests`,
`PaneStackFuzzTests`, `PaneStackWindowTests` (real windows, real mouse events
for divider drags; captures to `/tmp/pane-stack-snapshots`).

## The rule

**A pane is never narrower than 225pt, or shorter than 125pt** — by default:
`macos-pane-min-width` / `macos-pane-min-height` set the minimum (clamped to
120–800 and 80–600pt by the core's `finalize` and again by the accessor,
`Ghostty.Config.paneMinimumSize`). It reaches the layout through
`Metrics.forStyle(paneGap:minimumPaneSize:)`, built in ONE place
(`TerminalSplitTreeView`) for both the grid and the stashed-pane slots, and
the keyboard resize / lone-divider drag pass it to `SplitTree` as `minimum:`
(`Metrics.minimumPaneSize` is only the default). It is read on every layout
pass, so a config reload restacks on the next one. Tests:
`aConfiguredMinimumDecidesWhenARowStacks`, `ConfigTests.paneMinimumSize…`. A row of panes that
cannot fit side by side at that minimum becomes a **stack**: as many panes as
fit stay on show (the **run**), and the rest are **minimized** into strips
(**blades**) — the pane's own card at the strip's size (same glass, rim and
unfocused tint as any card on show), its content faded out and its name down
it. Panes minimized for want of room are strips at the row's edges; panes the
user minimized are strips where they stand, at an edge or between panes on
show (below). Nothing is ever squeezed below the minimum. Layout is one pure
function, `PaneLayout.compute`, used by the live grid AND the stashed-pane
slots, so a restored pane never reflows.

Rows nest (`a | (b / c)` is a row whose second item is a column), and each
keeps its own collapse. Zoom and hero show one pane, so nothing stacks.
**Flat style** stacks the same way, with square strips and a 1px line on its
grips.

**A blade stays a blade until the user brings it out** — through a page
reloading or navigating, a live reload, a sibling closing, splitting, being
stashed or moved away, the window resizing or losing key, and a relaunch.
Tests: `BladeStaysMinimizedTests` (one HTML viewer minimized, each of those
done to it).

## Blades in the middle of a row

**Bringing a blade out brings out that pane and no other.** The user's
report: three panes minimized at the left edge, the farthest clicked, and all
three came out — a row's run was contiguous, so the run grew out to the
clicked pane and took every strip between with it. Now `A |B|C| D` (A, B, C
blades, D on show) with A clicked is `A |B|C| D`: A on show, B and C still
blades, now between A and D, in tree order.

- **The model** (`PaneLayout.Pin`): a collapsed row's items on show, as the
  stretch from the first to the last (`start`/`count`, the run's **hull**;
  `Stack.run` and `Row.run` are the hull too) and the blades inside it
  (`tucked`). Normalized: the hull's ends are on show. `Pin.shows(i)`,
  `Pin.shown`, `Pin.nearestShown(to:)`; `Row.tucked`/`Row.shown` and
  `Stack.tucked`/`Stack.shows(_:)` carry it to the grips and drags.
- **Who collapsed it decides where it sits.** A pane the user collapsed — a
  header double-click or ⋯ Minimize to Blade (any pane on show with another
  on show beside it: from the middle of the run it becomes a blade between its
  neighbours, `Restack.minimize`), a gutter drag that tucked it away, a pane
  on show that made room for one brought out — is in the pin, and stays a
  blade where it is until the user brings THAT pane out: a click on its strip,
  focusing it explicitly (`goto_split`, the sidebar, `ghoztty://focus`), or a
  drag. A pane minimized **for want of room** (a row with no pin, or a pinned
  row in a window too small for all of its panes on show) is **edge-only**: the
  layout shows the longest stretch of the panes on show around the focus
  (`stickyRun` over the pin's panes on show), the others are strips at the
  row's edges, and they come back as the window grows. Only the user puts a
  blade in the middle of a row.
- **No room for the pane brought out**: see Making room, below — the pane on
  show used least recently gives way, swept to the row's edge. No other blade
  comes out.
- **Look**: a run of blades between two cards sits in the gutter run between
  them — gutter, blades (no gap between two), gutter — with the same card,
  title, ✕ and shadow rules as an edge blade. A mid-row group leans like a
  leading group (`Leaf.stripLeads` true): each blade reaches under the next one
  toward the card after it (`bladeTuck`), and casts its shadow back onto the
  one before. So blades that were at the leading edge look the same once a
  pane comes out beside them; blades from the trailing edge turn to lean the
  other way.
- **Gutters beside it**: one grip either side of the run of blades
  (`StackHandle.Kind.beside(boundary:)`). See the drag rule below: the panes
  across the blades resize, the blades ride along, and a gutter never pulls a
  mid-row blade out.

Tests: `BladesStayPutTests` (rows and columns, blades at either edge: the
farthest brought out alone; the middle blades through resizes, focus changes
and the window losing key, both window modes; a middle pane minimized by its
header), `SessionLayoutRelaunchTests.aRestoredRowKeepsItsMidRowBlades` (both
modes); `PaneLayoutTests` `bringingOutTheFarthestBladeBringsOutOnlyIt`,
`withoutRoomThePaneOnShowNearestItMinimizesWhereItStands` (no focus history: nearest gives way),
`bladesTheUserLeftBetweenPanesOnShowSitBetweenThem`,
`aWindowTooSmallForPanesEitherSideOfBladesShowsTheFocusedOnes`,
`aGutterBeforeMidRowBladesResizesThePanesAcrossThem`,
`aGutterAfterMidRowBladesResizesThePanesAcrossThem`. Mock:
`temp/mocks/blades-stay-put/index.html`.

**A click belongs to the pane it lands on.** A minimized viewer stays mounted
at full size under the pane on show, and every viewer's mouse monitor
(`ViewerView.handleMouseDown`) used to claim a click by its bounds alone: a
click in the pane on show (a link, any text) focused the blade beside it,
which brought it out. It now claims only a click that hit-tests to itself.
Test: `aLeadingBladeStaysMinimized` (two HTML viewers, the left one a blade,
real clicks in the right one).

**Saved with the window**: the rows the user collapsed (pin — its run and,
as `tucked`, its blades between panes on show — and slot shares)
and the focus history ride the window's saved state
(`PaneStackState.Persisted`) — the session layout manifest's `paneStack`, and
AppKit restoration's `paneStack` — naming panes by their position among the
tree's leaves (stash included), since a restored viewer's id is new. A change
to a collapse re-saves the window (`paneStackDidChange`), so a crash keeps it
too; the focus history rides along with every save. A restored window puts
the caret in the pane focused last, never in a blade
(`restoredFocusTarget`, through `paneOnShow`) — it used to focus the first
leaf, which brought a blade there out. Additive: an older app ignores it, and
state from one lays every row out side by side; an older app reading a row
with `tucked` shows the run with those panes on show (test:
`midRowBladesRoundTripAdditively`). A row stacked only for want
of room is not a pin: restored with its focus history, it shows the same
panes where the window still has the same room, and unfolds when it has more
(the window growing is the user making room).

**Nothing focuses a blade behind the restore's back.** Two things used to,
and a focused blade comes out, so a relaunch laid the row out side by side
again (in either window mode, most relaunches): `TerminalView` set its SwiftUI
focus as its content appeared, and SwiftUI picked a terminal of its own — the
LAST one, a trailing blade — after the restore had focused the right pane; and
in `separate` mode AppKit made the first key view — the FIRST pane, a leading
blade — first responder as the window came on screen, which was noted as the
pane focused last before the restore chose its target. Now the content asks
the controller (`contentDidAppear`: only for a window on screen, only when no
pane of it has the caret, the pane from `restoredFocusTarget`), and a restore
decides its target before showing the window and makes it the window's
`initialFirstResponder` (`focusOnFirstShow`, both restore paths). A viewer
blade never showed this: SwiftUI never picks a viewer. Tests:
`aRestoredRowOfTerminalsKeepsItsBlades` (both modes, blades at either edge),
`aRestoredWindowKeepsItsBlades`, `theStackStateRoundTripsByLeafPosition`,
`aManifestWithoutBladesStillLoads`.

## Strip labels

A strip is named by its pane's **banner title** when the banner has one, else
by the pane's own title (else its directory's name, else its kind) —
`PaneSidebarText.label`, the same name its pane sidebar row shows
(`PaneView.displayLabel`). The banner title wins because somebody chose it
(the banner hook sets it to the task), while Claude Code retitles the pane
(OSC 0/2) with whatever it is doing. It is live — `+set-banner`, OSC 7778 and
Cmd+R relabel the strip at once; clearing the banner (or a banner with no
title) brings the pane title back.

**What counts as a banner title** (`PaneSidebarText.bannerTitle`, pure) is the
banner's first line, so typing `foo` at Cmd+R names the pane foo, and in
`foo\nbar` the pane is foo. That covers a plain line, a heading
(`## Fix strip labels`), and a ONE-line banner opening with a bold run standing
alone or before ` · ` (`**Fix strip labels** · **Goal:** …`, the hook's OSC
fallback). A first line doing another job is no title, and nothing below it
stands in: a bold label (`**Goal:** …`), a bold run followed by prose
(`**PR #12** — 3 files`), a bold line heading a multi-line banner
(`**Last result**`), a table or rule line (layout), a list item (`- [x] done`,
`1. one`). Only bold marks a label: a plain `Status: ok` is a title. Markdown is
stripped (bold, code, links → their label). Tests: `PaneSidebarTextTests`,
`aStripIsLabeledByItsBannerTitleLive` (reads the composited window).

## A strip's ✕

Every strip has a ✕: at the **top** of a vertical blade, at the **right end**
of a horizontal strip, centered in the square there (`Metrics.peek` a side;
`PaneStackTabFace.closeFrame`), in both pane styles. It is the pane header's
own button (`PaneHeaderCloseButton`: glyph, size, hover fill), always showing,
as the header's is, and there with `macos-pane-header` off too.

- **It closes the pane where it is**, on the header's close path
  (`PaneHeaderCommands.close` → `closeSurface`): the same "Close Terminal?"
  for a running process, undo and session teardown. The strip is never brought
  out first, no other pane's collapse changes, and the caret stays where it is.
  A minimized place with tabs closes the tab on show, and the strip stays, named
  by the tab that takes over.
- **A press on it is the button's**: its view sits above the strip's drag
  source (`PaneStackTabView.hitTest`), so it neither brings the pane out nor
  starts a drag. Everywhere else the strip is one target, as before.
- **The title stops before it** (`PaneStackTabFace.titleFrame`), cut in the
  middle; a blade's title is centered in the length under the ✕.
- With the caret in a viewer, the window's `focusedSurface` is only the
  terminal focused last. Closing that one (by any ✕) used to hand the caret on
  as if it had been there; `removeSurfaceNode` now asks where the caret is.
  And a viewer keeps its caret through the grid's rebuild for the new tree
  (`ViewerView.restoreCarriedCaret`, as a terminal's `caretInTransit`): any
  pane closing used to drop it.

Tests: `BladeCloseButtonTests` — `theCloseButtonClosesExactlyThatPane` (rows and
columns, strips at both ends), `aClickElsewhereOnTheStripStillBringsItOut`,
`aRunningProcessIsConfirmedFirst`, `aDragFromTheCloseButtonStartsNothing`,
`withTabsItClosesTheTabOnShow`,
`closingTheTerminalLastFocusedLeavesTheCaretInTheViewer`,
`aLongTitleStopsBeforeTheCloseButton` (both styles; captures
`/tmp/pane-stack-snapshots/blade-close-*.png`).

## Focus brings a pane forward

There is no separate "bring forward" state. A strip click, `goto_split`, the
pane sidebar, `ghoztty://focus/…` all just focus the pane, and the row follows
(`PaneStackState.noteFocus`).

- It is a carousel, not a z-flip: the clicked card slides into the slot it
  takes and the cards it displaces slide to the slots it left, every card
  staying in tree order left to right. A strip click restores just that pane,
  sharing the space evenly, and no other: the strips between it and the panes
  on show stay blades, in the middle of the row now (above). When there is no
  room for one more, the pane on show used least recently gives way, swept to
  the row's edge (Making room, below).
  (A row stacked only for want of room has no blades of the user's: there the
  run slides along to show the pane, as a carousel.)
- **Focus never changes another pane's collapse.** Putting the caret in a
  pane may bring THAT pane out of its strip, and nothing else: no other pane
  of any row is minimized or brought out by it. A row slides only for the
  focused pane (rank 0) or a featured one (below 0) that it holds off show
  (`PaneLayout.stickyRun`); a row the caret is not in keeps its run. It used
  to slide to show its own most recently focused pane, so after a side pane
  had made its caller a strip (below), focusing any pane in another row —
  a click, `goto_split`, `+… --focus`, the window becoming key, a workspace
  switch — brought the caller back out and sent the side pane into a strip.
  Tests: `FocusKeepsCollapsedTests` (a blade above a pane, by restack and by
  header double-click, and a side pane's row; every focus path, both window
  modes), `stickyRunSlidesOnlyForTheFocusedPane`.
- **Focusing a pane already on show never moves anything.** The run sticks
  (`PaneLayout.stickyRun`, from the run last laid out,
  `PaneStackState.shownRun`), and a strip brought forward slides it only as
  far as it takes. Focus history decides a run only when there is none to keep
  (a new row, the window grown or shrunk past a card).
- **Focus never MOVES onto a strip** unless the user asked for that pane:
  focusing one brings it out. (The caret can only sit in a strip by having
  stayed there — the caller of a side pane, below.) Every handoff picks the
  pane on show nearest the candidate (`paneOnShow`,
  `focusTargetAfterRemoving`): a close, Cmd-W in a viewer, a stash, the
  close from the sidebar, the window becoming key with nothing focused.
- **A page never pulls the caret into a blade.** WebKit makes its web view
  first responder whenever the page focuses an element — an `autofocus` field
  after a live reload or a navigation, a script's `focus()` — and that focus
  brought the blade out. The window refuses it (`TerminalWindow` /
  `QuickTerminalWindow.makeFirstResponder` → `ViewerWebView.mayTakeFocus`):
  the caret stays where it was. Gated at the window, not in the web view's
  `becomeFirstResponder`: AppKit publishes the new first responder before it
  asks the view, so the window's observer had already brought the blade out,
  and the refusal left the window holding the caret. Every focus the app
  gives a viewer goes through `ViewerView.focusContent`, which may — a strip
  click, the sidebar, `goto_split`. A page on show is not held back. Tests:
  `aPageFocusingAnElementInABladeLeavesTheCaretWhereItWas`,
  `theUserStillBringsABladeOut`.
- Only a pane that **really has the caret** counts as focused to a stack
  (`PaneView.holdsKeyboardFocus`): `focusedPane` falls back to the last focused
  terminal while the caret is elsewhere, and that terminal may have been
  minimized since — reading it as focused would bring it back out.

## A side pane opened without focus comes on show

A pane split off the pane with the caret that does not take it — every agent
`+split` (focus is opt-in), a banner link's Cmd-click side pane — was asked for,
so it must be seen. It is the **featured** pane (`PaneStackState.featured`),
ranked ahead even of the focused pane (`PaneStackState.ranks`, -1) wherever its
row has no room for every pane. Other panes give way to make room — the least
recently used first, swept to the row's edge (Making room) —; when even
that is not enough the CALLER becomes the strip — and **keeps the caret**.
(Previously, in a window with room for two cards but not three, ~640–950pt, the
new pane was born a strip nobody saw.) The feature ends with the next focus
change, and the row stays as the feature left it: the caller is still a
strip after the caret goes elsewhere, until the user brings it out (focus
never changes another pane's collapse, above). Set by `newViewerSplit`, and by
`newTerminalSplit` / `newSplit` when `focus` is false. Tests: `aSidePaneOpenedWithoutFocusComesOnShow`,
`aSidePaneInARowWithRoomForOneTakesItAndTheCallerKeepsTheCaret`,
`aSidePaneOpenedWhileTheWindowIsCoveredIsThereWhenUncovered`.

**Only the user brings a minimized pane back out.** A side pane split off a
pane the user minimized in a collapsed row (an agent running in a strip opens
one beside itself) goes in beside its caller, in tree order, and comes on show
there alone: the strips between it and the run stay blades, in the middle of
the row. (A run was contiguous, so it used to pull every strip between back
out; a workaround, `backgroundSplitAnchor`, moved the side pane beside the run
instead.) Test: `aSidePaneFromAMinimizedPaneLeavesTheStripsMinimized`.

## Making room

When what the user asked for has no room in a row — a blade brought out
(above), a new pane in a row that was full (a split, an agent's side pane, a
pane dropped or restored into it) — panes on show **give way**, and only as
many as it takes, measured exactly, blades and gutters included
(`PaneLayout.Room`; every row's is noted by the layout,
`PaneLayout.Result.rooms`, so a row side by side knows it too).

- **Which**: the pane on show used **least recently** (`PaneStackState.recency`;
  never focused counts as least), never the one asked for, never the focused
  one, never the last one on show; on a tie, the one nearest what was asked for
  (`Pin.makingRoom`). Not the one nearest an edge: a, b, c open and a clicked
  (b least recent), a new pane opening left of a pushes out b, not c.
- **Where it goes**: it is **swept to the row's edge**, beside the panes on
  show, grouped with the strips already there — to the edge that has strips,
  or, when both or neither do, the edge nearer it (`Pin.sweeping`). That is a
  tree change (`PaneStackState.sweep` → `BaseTerminalController.sweepRow` →
  `SplitTree.reorderingRow`, each item keeping its share; not an undo step of
  its own), so from then on it is an edge strip like any other, and it stays a
  strip until the user brings it out. One that gave way at an edge already
  stays there — it never crosses the row.
- **Only room-making sweeps.** A blade the user made stays where they left it,
  mid-row included. A row that did not fit before the pane joined (a window
  too small for it) is left to the layout (`stickyRun`), as a resize is.

Tests: `MakingRoomTests` (which gives way, where it is swept, the state asking
the window to sweep, a pane joining a full row, the tree reorder),
`MakingRoomWindowTests.aNewPaneOpensBeforeTheFocusedOneAndTheLeastRecentlyUsedGivesWay`.
Mock: `temp/mocks/blades-stay-put/index.html` scenes 4–6 (untracked).

## New panes open before the focused one

A new pane the user asks for opens **left of the focused pane, or above it**,
pushing the row over: ⌘D is `new_split:left` and ⌘⇧D `new_split:up` on macOS
(`Config.zig` defaults); the pane header's ⋯ menu offers Split Left / Split
Up; the sidebar's + repeats the last split made by hand, left until there is
one (`PaneSplitMemory`). A direction typed in a keybind still does what it
says. A pane opened on its own as context — an agent's `+split --view`, a
banner link's side pane — is a **side pane**: `+split` still defaults to
`right`, beside its caller (A side pane opened without focus, above).

## A new pane arrives in two beats

So it is plain where a new pane lands, it arrives in two steps, never at once
(`PaneStackState.arrivals`, `PaneStageView.arrivalOpacity`):

1. **The room is made.** Every other card glides to its new place — only the
   panes that make room move, a swept one sliding to its edge — while the new
   card is not drawn (alpha 0), already at its own place.
2. **It fades in where it is**, once every other card is within
   `arrivalLanded` (4pt) of its place: 0.32s (`arrivalFade`), eased out, never
   sliding, nothing moving under or over it. No glow.

A split used to snap: every card jumped to its place and the new one appeared
at once. A pane new to the window (in its visible tree, not the window's
first) asks for the glide (`noteArrivals` → `noteGlide`); a sweep that comes
mid-arrival is one more stage rebuild, so the arrival state lives in
`PaneStackState`, not in a stage. Without a glide (the stage places cards
directly) the pane is simply there. Tests: `MakingRoomWindowTests`
(`…TheLeastRecentlyUsedGivesWay` samples the arrival: unseen as it lands,
never moving while it fades, nothing else moving then;
`aNewPaneWithRoomFadesInAndCollapsesNothing`).

## Elevation and paint order

The run is highest, and strips sit lower the farther they are from it, on both
sides — the run casts its shadow on the strip beside it, each strip on the
next one out. A run of blades between two cards sits lower the farther it is
from the card after it (it leans that way, above). On either side of the run a tucked card is drawn at its strip's
size (`Leaf.isSliver`), so glides never move a card through another and no card
on show ever has one under its glass. Paint order is `Leaf.elevation`, not
tree order.

## Gutters: where resizers live

Every card on show is separated from the next by the same gutter
(`Metrics.gap`: 10pt elevated, 6pt flat), and so is every group of strips from
the cards beside it — at an edge, or between two cards — and a grip lives in
each. A row is pieces (a card, or a run of strips) with a gutter between every
two (`PaneLayout.extent`, `pieces`), so a run with strips on both sides, or
blades between its cards, has that many more gutters and its cards are that
much narrower (they take it after the glide, one resize each).

**Strips are blades**: no gap between two strips (`Metrics.bladeGap` = 0), and
a strip that has another between it and the run reaches 12pt under that one
(`Metrics.bladeTuck`), its rounded edge out of sight — overlaid bars, not pills
touching at their corners. Each still shows 36pt, its title centered on what
shows (`PaneCardView.titleRect`). Each casts a tight, light shadow (30% on
dark, 14% on light) that leans AWAY from the run onto the blade behind it.
Along the strip it is cast from a shape pulled in by the corner radius from
each end, so it fades out inside the strip's rounded corners — never masked
off flat at the ends (it was: a hard cut by each corner), nor haloing past
them; the mask removes only the card's own shape. The shadow follows
`collapse`, so it comes on as a card narrows into its strip rather than
snapping in when the glide lands. Test: `stripShadowsFadeAtTheirEnds` (and
its capture, `/tmp/pane-stack-snapshots/strip-shadows.png`).

**A strip that stays a strip never moves** when another pane collapses between
it and the run: in a glide it moves by its outer edge (the one that shows), and
takes its new reach under the newcomer (`bladeTuck`) only when the glide is
over, once the newcomer has landed over it — reaching out sooner put its edge
in the gutter ahead of the newcomer and jiggled a trailing strip's outer edge
(`PaneStageView.stepGlide`, `aStripStaysPutWhenAnotherCollapsesOntoIt`).

**Double-clicking a grip between two cards evens out the run on show**, as
double-clicking a split divider evens out its splits
(`TerminalSplitOperation.evenRun`): the row's ratios when all of it is on
show, else the run's shares (`PaneStackState.show`). It had no double-click,
so the second click began a drag instead
(`doubleClickingAGripBetweenCardsEvensTheRun`). A grip where the run meets
its strips has none.

Every resizer takes the mouse **in its gutter and nowhere else** (`Divider.gutter`, `StackHandle.gutter`): split
dividers, grips between cards, the grip where the run meets its strips, and the
pane sidebar's edge — expanded, ALL of the gutter between panel and panes and
none of the panel (`PaneSidebarState.pinnedEdgeGrip`;
`theExpandedSidebarResizesFromTheGutterBesideIt`); flat, or on the rail card,
just inside its edge. A click just inside a card's edge is the
card's — its grab handle sits at its top edge, and a strip is its own drag
source. Pinned by `everyResizerSitsInAGutter` /
`everyResizerOfAStackSitsInAGutter` (real windows: every resizer frame against
every card frame, plus hit-tests just inside each card's edges) and by
`PaneStackFuzzTests` in both styles.

A strip's cursor is the pointing hand. A cursor rect alone can't hold it: each
strip's terminal stays mounted under it with its own I-beam rect, and the grip's
resize rect sits beside it, so the strip's drag source also takes the cursor on
arrival and on every move (`PaneDragSourceView.hoverCursor`, as a pane's grab
handle does; `aBladeTakesTheCursorBackFromTheGrip`).

## Dragging a gutter (`PaneLayout.dragged`)

**Every gutter of a row is one thing, and the row is a function of where the
gutter is.** A divider, a grip between cards on show, and a grip where the run
meets its strips (on any stacked row with strips on that side, collapsed by
the user or for want of room) all go through `PaneLayout.dragged`, computed
afresh every step from the row **as the drag found it**, never from the
previous step:

1. Items before the gutter get the space from the row's start to it; items
   after it get the rest.
2. Each side shows as many of its items as fit at their minimums, nearest the
   gutter first; the others become strips at that side's edge. A side's strips
   stay where they are: a blade between the gutter and a pane on show on that
   side stays a blade between them (a gutter beside mid-row blades resizes the
   panes across them, the blades riding along). A side with no room for even
   one is all strips, the gutter at their edge, the other side taking the rest
   (with strips beside the gutter there too, the two groups lie together).
3. The item beside the gutter takes up the slack; the others keep their sizes
   from when the drag began until the space runs out, then give way nearest
   first.
4. **A drag only collapses panes, and brings out at most one.** A side never
   shows more than it had on show when the drag began — or, if it was all
   strips, the one pane beside the gutter, pulled out. So a gutter dragged one
   way tucks that side's panes away one after another while the other side's
   panes grow and its strips stay strips; a strip pulled out by its gutter
   comes out alone, as far as the hand takes it, the strips behind it staying
   strips and panes on the other side tucking away to make room.
5. Dragged back, a gutter undoes exactly that: let go where it began, the row
   is as it was. A pane tucks away the moment it would go under its minimum;
   there is no resistance band (which would make the row depend on the path).

The row's state goes to `PaneStackState.show` (a `Pin` and slot shares), or,
all of it on show, to the tree's ratios (`SplitTree.settingRow`). It measures
in row coordinates, so `(a | b) | c` and `a | (b | c)` behave the same. (This
replaced three disagreeing, path-dependent mechanisms: a squeeze chain for
dividers, a one-strip-at-a-time pull for edge grips, a two-slot resize for
grips between cards.)

**Double-clicking a divider evens out the panes across it — in its direction
only** (`TerminalSplitOperation.equalize`, `SplitTree.equalized(only:)`): a
horizontal divider evens the heights and leaves every width as set, and the
other way round. `equalize_splits` itself still evens out both. Test:
`equalizedInOneDirectionKeepsTheOther`.

**The pane sidebar is a row's first item** in a divider drag
([pane-sidebar.md](pane-sidebar.md)): a gutter pushed past every pane it has
tucked away tucks the expanded sidebar into its rail.

**A row nested across the divider counts as it is laid out**: a column holding
a collapsed row (or one stacked for want of room) is only as wide as that row's
run and strips (`PaneStackState.laidOutPin`, through
`SplitTree.movingDivider(laidOut:)`). A collapsed row stays collapsed with room
to spare (a `Pin`).

Tests: `aGutterDraggedAcrossTheWholeRowAndBackIsCoherentThroughout` (a middle
gutter dragged to the left edge, the right edge, and back, every sampled frame
checked — no overlap, every gutter the row's, every card inside the row, one
bar — and the row as it was at the end),
`aStripPulledOutBringsOutItsPaneAlone`,
`aGutterDraggedNeverBringsStripsOutOnItsOtherSide`,
`aStripPulledFarBringsOutItsPaneAlone`,
`pullingTheLastStripOutOfAFullRowTucksTheFarPane`,
`aRunEdgeWithNoRoomForOneMoreIsStillAGrip`,
`aStripIsPulledBackOutByItsGutterLikeADivider`,
`aDividerBesideAColumnWithACollapsedRowResizesIt`; the rule's own cases in
`PaneLayoutTests` (`aGutterDragged…`).

## The gutter bar (`GutterBar`)

Every divider and grip (`DividerHandle`) and the edge of a side panel (the
pane sidebar's, a viewer's contents — `SidePanelResizeHandle`) shows a 4pt
accent bar with a soft glow down the middle of its gutter: half strength while
the pointer is over it, full while dragged.

- **The bar stays in the gutter**, never out at the pointer: it is drawn at the
  gutter being dragged as the layout leaves it, so it stops where the edge
  stops (a pane's minimum, a panel's widest/narrowest, a strip whose pane has
  not come out yet). When the gutter snaps (a pane tucks away, a strip comes
  out or goes back) it moves to the gutter that took its place, lit until
  mouse-up.
- While a drag is under way the bar is drawn on the window, not the handle,
  and above everything (`zPosition`): a grip can be replaced mid-drag, and
  panes' layers slide over it.
- One bar at a time: no gutter shows its hover bar while any drag is under way.
- When the dragged gutter is replaced, the bar goes to the gutter that moved
  the way the drag is going, nearest to where the bar was — not nearest the
  pointer (`theBarStaysWithTheGutterThatSnappedToTheEdge`).
- A gutter re-checks whether the pointer is over it whenever it moves in its
  window (`updateTrackingAreas`, which AppKit calls even when an ancestor
  moved), and every gutter in the window re-checks when a drag ends (a gutter
  that moved out from under a still pointer gets no mouse-exited). Tracking
  areas run during drags (`.enabledDuringMouseDrag`). Tests set their synthetic
  pointer with `GutterBar.pointerOverride`.

Tests: `aDividerShowsABarOnHoverThatFollowsTheDrag`,
`theBarStaysInTheGutterAsAStripComesOutAndGoesBack`,
`theBarStaysInTheGutterAsADividerCollapsesAPaneAndBack` (paced drags recorded
as the window server composites them: one bar in every frame while held, in
the gutter), `theExpandedSidebarResizesFromTheGutterBesideIt` (stops at the panel's
widest).

## Tree changes keep collapses

- **Adding or removing a pane never brings minimized panes back out** — in a
  row or a column — unless only one pane is left in that direction. Every tree
  change carries each collapse over to the row it became
  (`PaneStackState.rowsDidChange`, `Pin.carrying`): the same items with some
  gone, some joined, or moved within it — or with a column that emptied down to
  a row merged into it, each piece keeping the column's place (a strip if it
  was one). A collapsed row nested in that column keeps what it minimized: the
  merged run is what both show (`intersecting`). Exception: a merge never
  leaves the focused pane a strip — it comes out alone, the strips between it
  and the run staying blades.
- **A pane joining a collapsed row keeps it collapsed** (a split — Cmd-D,
  `+split` —, a drop, a restored stash). One landing beside or between the
  panes on show is on show with them: a split of a pane on show shows both
  where they fit, else the focused one, and the pane it pushed out becomes a
  strip. One landing among the strips is a strip until focused; a pane
  dropped between panes on show as a blade (`arrivesMinimized`) is a blade
  there. A split
  *across* the row (`d` becomes `d / e`) changes no slot. A pane moved within
  the row keeps the same panes on show; a swap swaps what is on show
  (`PaneStackState.swap`); a strip moved between panes on show is a blade
  there; and a pane dropped on a strip takes its place there,
  minimized — the caret goes to the pane that came out of the strip. Focus
  landing before or after the tree change gives the same row.
- **A pane joining a row with no room for it** (one that fit before) makes
  room: the least recently used panes on show give way, swept to the edge
  (Making room). The new pane and the focused one stay on show.
- **A pane leaving a collapsed row keeps it collapsed** (closed, stashed,
  moved away): the panes still on show take its space and the strips stay
  strips; closing the only pane on show brings out the strip before it (else
  after). Pins are keyed by the row's pane set; a row no longer on screen has
  no pin.
- **Undo puts back the stack state saved with the tree**
  (`PaneStackState.Saved`, taken by `replaceSurfaceTree`), so an undone close
  brings the row back exactly. (Keeping old rows' pins instead came back stale.)
- `PaneStackFuzzTests` drives random sequences of collapse, widen, focus,
  split, close, close-and-undo, swap and resize, in rows, columns and nested
  rows, both styles, checking these rules after every step.

## Glides: a change in what is on show

(A pane dropped into another's tabs glides too, though no strip comes or
goes: `PaneStackState.noteGlide` asks the next stage whose cards changed to
glide, and a stage built for the new tree — `PaneGrid` is rebuilt on every
structural change — starts each card where the stage before drew it,
`PaneStackState.drawnCards`. See pane-header.md → Drag to a tab.)

**Nothing slides on its own clock.** A strip's pane coming out or going back, a
pane tucking away — by a drag, a strip click, a split or a close — is a
**glide** (`PaneStageView.glide`): every card and strip eases from where it is
drawn toward where the layout puts it (about 90% in 0.15s), all re-placed
together every frame, so a card, its sheet and its content move as one and the
gutters hold their width. Under a drag the layout keeps changing and each frame
eases toward its latest — the target is retargeted mid-motion, never a tween
corrected at its end. (A Core Animation slide used to run against the hand.)

- **A pane going into its strip narrows into it** as a card, rim and glass all
  round, its content pinned to its far edge and cut by the card; **content
  fades out and title fades in** as it narrows (`PaneCardView.collapse`: by how
  much wider than a strip it is drawn, over its last 120pt). Coming out is the
  reverse. At the strip there is nothing left to change
  (`aPaneCollapsesIntoAGlassStripWithNothingSnapping`, which also checks the
  strip reads as glass against the desk). The flat style fills its strips.
- **What a card's content is held at.** Under a drag: where the layout puts it
  now (the larger of that and its size when the glide began, for a card on show
  at both ends) — holding the first target left content short of a growing card
  (`aFastPullKeepsTheGlideOnTheHand`). In a glide no drag began: the size it had
  (a strip's pane at its last size on show) until the glide is over, when every
  card takes its size in one transaction — **one resize per terminal, after the
  motion** (`aResizingSlideResizesEachTerminalOnceAfterIt`, recorded at the
  display's frame rate, frames in `/tmp/pane-stack-snapshots/frames`; fails on a
  frame where the still card flashes).
- **A minimized pane is never resized**: it keeps its last on-show size, and
  takes its slot's size once, when the glide bringing it forward ends.
- **A glide lasts the drag and settles after it**: a card that has caught up
  rests until the next step; on release the cards glide on to where they were
  headed. "The drag is over" (`PaneStackState.isGesturing`) lands 50ms after
  mouse-up, since a fast hand outruns the grid
  (`aFastPullLetGoOfSettlesWithoutASnap`). The stage observes `isGesturing`
  itself — the end of a drag does not always bring a grid redraw.
- **Every item glides**, strips included, by the rect it is drawn in
  (`pullingTheLastStripOutOfAFullRowSettlesWhole`). The drag's bar is drawn
  over the gutter as the cards draw it (`PaneStageView.shownGutter`).
  A gliding strip's clip moves with its frame: left at the target's, a
  stage moved but not yet resized (a sidebar edge drag) cut the strip
  short at its far end for a frame (`theSidebarsEdgeDraggedByTheMouse`).
- Tests: `aStripPulledOutFollowsTheHandWithNothingSliding` (every card sampled
  through a hand-paced drag: nothing on its own clock, the gutter its width,
  the pane seen on its way in, the bar over the drawn gutter).
- **A glide's clock dies with its stage.** The 120Hz step timer
  (`PaneStageView.startGlideTimer`) is run-loop-retained, so a stage freed
  mid-glide (its window or tab closed while a split change eased) stops it
  itself — weak `self` gone — and `deinit` invalidates it; left alone it fired a
  no-op 120 times a second for the rest of the app's life.
- **The layout closure holds its stack state weakly.** The grid hands
  `PaneStackState.noteGrid` a closure that lays the grid out again for a drag
  (`layoutGrid`); the state stores it, so the closure must not capture the
  state strongly. It did (v1.44.0–v1.50.0): every closed window's state kept
  itself and, through the captured tree, every pane — terminals, renderer
  threads, three window-sized GPU render targets each (~85 MB a window).
  Test: `PaneTeardownTests.closingAWindowFreesItsPanes`.

## Dragging a strip

Drag a strip to pick its pane up: the card itself follows the pointer (no drag
image, past a 5pt threshold, so a wobbly click is a click). A strip has
**targets of its own** (`PaneDropResolver.resolveBlade`, table in
[pane-rearrange.md](pane-rearrange.md)): a slot in its row, a window edge, a
screen edge (tile into a new window), the pane sidebar (stash). Over a pane
there is nothing: no split quadrants, no swap. Strips are still drop targets
for a NORMAL pane drag (`PaneDragSession` uses the strip's rect for a minimized
pane — only a strip that is showing). The pane sidebar lists minimized panes
like any other; clicking one focuses (restores) it.
