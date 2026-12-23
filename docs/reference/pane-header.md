# Pane header (`macos-pane-header`)

Every pane wears a header (default `true`): its title on the left and, on the
right, ⓘ (the banner toggle, only on a pane with a banner), ⋯ (a menu of pane
commands), maximize/restore (hero mode) and ✕. Read before touching
`PaneHeaderBar` / `PaneHeaderCommands` (`Features/Splits/PaneHeader*.swift`)
or anything that sits at the top of a pane. Approved mock:
`temp/mocks/pane-header/index.html` (look AND motion).

## Layout

- **30pt** (`PaneHeaderMetrics.height`) at the top of the pane's card, above
  its content: real layout space, so turning the setting on or off resizes
  every terminal once. The band is a faint lift over the pane's glass, a
  little brighter on the focused pane, with a hairline under it
  (`PaneHeaderPalette`).
- The **hidden stashed-pane slots reserve the same 30pt** (`PaneGrid.slot`),
  or a stashed pane would come back a different size. Test:
  `aStashedPaneComesBackAtItsSize`.
- A minimized blade fades the header out with the content; the blade keeps
  its vertical title.
- **The header is the card's, not the content's** (`PaneLeafView`): it
  spans the card as drawn at every step of a glide, while the content is held
  at one size (`PaneStage`) under a clear 30pt slot. Held with the content, it
  kept its old width until a glide was over — short of its card while the
  pane sidebar collapsed, its buttons cut off while it expanded. Test:
  `theHeaderSpansItsCardThroughASidebarGlide`.
- `macos-pane-header = false` keeps the look without headers: the hover grab
  handle, and the rearrange-mode header (`PaneHeaderView`) in rearrange mode.
  With the header on, rearrange mode needs no header of its own.

## Title

`PaneHeaderText.title` is `PaneView.displayLabel` — the name the pane sidebar
and a stacked strip give the pane: the name the user gave it, else its
banner's title (banners.md → "names its pane"), else the terminal's or page's
own title. One rule, so the header, the strip and the sidebar never disagree.
The dim second part (`PaneHeaderText.secondary`) is a terminal's directory
(`~` for home), dropped when it only repeats the title. The kind glyph is the
sidebar's icon set (`PaneSidebarIcon`).

## Viewers

- **Title**: a live page (a website or a local HTML file) is named by its own
  `<title>` (`ViewerView.pageTitle`, cleared on a commit to a template page);
  a template page (markdown, code, image, diff) by its file. The sidebar keeps
  naming a local page by its file (`ViewerView.title`).
- **Dim part**: a website's host (with any port); an HTML page's file name
  (its folder when the page has no title); a document's folder; nothing for a
  diff.
- **Icon**: a live page wears its favicon (`ViewerView.favicon`): the first
  `<link rel~=icon>` the loaded page declares, else a website's
  `/favicon.ico`, fetched outside the web view once per page
  (`refreshPageIdentity`, on `didFinish`). Otherwise the kind glyph.
- The viewer's **nav bar is a second row under the header**; a live page
  keeps its own background, clipped by the card to its bottom corners;
  template pages stay glass. No ⓘ — viewers have no banner.
- The strip reads its strings inside an observer of the viewer
  (`PaneHeaderObserving`): handed only the pane, a row compares equal after
  the page retitles and SwiftUI skips it.

## Clicks

- The header band is the pane's **drag handle** (`PaneDragSource`, the same
  drag the grab handle started — see pane-rearrange.md); the hover grab handle
  stands down while headers show (`SurfaceGrabHandle`, `ViewerSplitLeaf`).
- A **click** focuses the pane, synchronously (`PaneHeaderCommands.focus`):
  `Ghostty.moveFocus` lands a turn later, after a double-click's minimize,
  and would bring the blade straight back out.
- A **double-click** minimizes the pane into a blade where it stands
  (`BaseTerminalController.minimizePane`, `Restack.minimize`): at its row's
  edge from an end of the run, between its neighbours from the middle
  ([stacked-panes.md → Blades in the middle of a row](stacked-panes.md#blades-in-the-middle-of-a-row)),
  and the caret moves to the nearest pane on show. A pane that is the only
  one on show in its row can't be minimized; there the double-click focuses
  and the menu item is disabled.
- **Right-click** opens the ⋯ menu.

## ⓘ and the banner

Banners are hidden by default under the header; ⓘ shows and hides one with a
single terminal resize, and a dot marks a banner changed since last seen. Full
rules: [banners.md → Shown under the pane header](banners.md#shown-under-the-pane-header-ⓘ).

## ⋯ menu

Every item runs an existing command on the header's pane
(`PaneHeaderCommands.menu`), with the keybind the config gives that action
shown beside it: Rename Pane…, Show/Hide Banner and Edit Banner… (or Set
Banner… on a pane without one), Pane Color… (terminals); Split
Left / Split Up (a new pane opens before this one, pushing the row over —
stacked-panes.md → New panes); Minimize to Blade; Hero Mode; Move to New Window
(disabled on a window's last pane, `PaneMoveCoordinator.canPopOut`); Stash
Pane; Copy Pane ID / Clear Scrollback (terminals) or Open in Browser (a
website or HTML file, `ViewerView.browserURL`), Reveal in Finder, Copy
Address (viewers); Close Pane. A tabbed place adds Move Tab to Own Pane, and
its last item reads Close Tab; Stash Pane is always enabled on a tab (its
place keeps the others).

## Maximize / restore

The button left of ✕ is hero mode: in the grid it maximizes (hero on that
pane, whichever pane is focused), in hero it restores. It runs
`BaseTerminalController.toggleHeroMode(target:)`, as the ⋯ menu, the keybind
and the menu bar do. The glyph (`arrow.up.left.and.arrow.down.right` / its
inward pair, mirrored so the arrows run ↗↙) and tooltip follow `EnvironmentValues.paneHeaderInHero`, which
only the hero pane's header has set. Zoom (`toggle_split_zoom`) is separate.

## In hero mode

- The hero pane wears the same `PaneHeaderBar` as in the grid
  (`HeroPaneHeader`), tabs included, and it follows the hero pane. It is laid
  out with the pane from the first pass, so entering, leaving and stepping
  each resize the terminal **once**. Tests: `eachTransitionResizesTheTerminalOnce`
  (counted by the program's own SIGWINCHes, both window modes, sidebar shown
  and hidden), `aStepResizesTheNewHeroOnce`.
- **ⓘ** shows the banner over the hero (`HeroPaneBanner`). Every pane's
  banner is mounted over its slot, so a pane's room (`HeroPaneSlot.topInset`,
  whole rows) is known before it is stepped to. A toggle is one resize; the
  card fades, but the content moves at once (no frozen-frame glide here).
- **Switching tabs** keeps hero on that place; **✕** closes the pane and the
  next one becomes the hero, as Cmd-W does. Another pane closing leaves the
  hero the same pane.
- **It changes no layout**: no drag from the band or the tabs
  (`PaneDragSource.canDrag`), and a double-click only focuses
  (`canMinimizePane` is false) — there is no grid on screen to see it in.
- **Blades stay blades.** Focus in hero is not noted to the stacked rows
  (`publishFocusedPane`), so stepping past a blade doesn't bring it out. Only
  the pane hero ends on is (`endHeroMode`): ending on a blade brings it on
  show, since it keeps the caret.
- `macos-pane-header = false`: no header and no banner in hero.

Tests: `HeroHeaderWindowTests`.

## ✕

Closes the tab on show (the pane, untabbed) as Cmd-W does: confirmed when
something is running, a window's last pane closes the window
(`closeSurface`). A minimized pane's strip has the same button on the same
close path (`PaneHeaderCloseButton`;
[stacked-panes.md → A strip's ✕](stacked-panes.md#a-strips-)).

## Tabs

Several panes can share ONE place in the layout as tabs, one on show
(`SplitTree.tabs`, `SplitTree+Tabs.swift`; controller verbs in
`BaseTerminalController+Tabs.swift`).

- **Model.** A group's members are exactly the leaves of one subtree of
  `root` (its span) and stay in `root` — like a stashed pane, so IPC
  targeting, close intent and the manifest see every tab. `visibleTree`
  prunes the inactive members (`hiddenIDs` = stash ∪ inactive tabs), which
  leaves the active one exactly where the span was: every tab has the same
  frame. Invariants (normalized by every mutation, `normalizingTabs`): ≥2
  members, none stashed, active is a member, members are exactly a span's
  leaves (else the group dissolves — every member comes on show, none is
  lost); a zoom on a member zooms the span.
- **Mutations.** `tabbing(_:onto:at:)` moves a pane (from anywhere, or new)
  in beside the anchor and puts it on show; `untabbing` ("Move Tab to Own
  Pane") lays it out beside its group; a split of a tab splits the whole
  place (`inserting` targets the span); a swap trades places in the group
  too; stashing a tab untabs it first, so it comes back beside the group.
  Closing the tab on show shows the one before it (else after), with the
  caret (`findNextFocusTargetAfterClosing`); one tab left is no group.
- **Switching** is a focus change, not an edit (no undo): a click on a tab,
  ⌘⇧[ / ⌘⇧] (`stepTab`, from the pane the key came from — not
  `focusedPane`, whose `focusedSurface` lags a switch for a moment), or anything that focuses a hidden tab — the CLI,
  the sidebar, a link: `publishFocusedPane` brings a pane the caret MOVED to
  on show (not one a tree change hid). `carryTabsInStacks` re-keys a
  collapsed row's state from the old tab to the new, so a switch never
  reflows a row.
- **Moves nothing.** Inactive tabs stay mounted in the hidden layer behind
  the grid at their place's frame under the header's height (`PaneGrid.slots`
  with `tabs`), so each is always the size it will be on show — no resize
  on a switch. The header's focused fill and the card's glow follow the
  place (any tab focused), so the hand-over draws no unfocused frame. A
  surface moved between views keeps its wrapper and its caret
  (`SurfaceView.scrollHosts`, `caretInTransit` — taken back unless another
  pane's terminal or viewer took it meanwhile: a tab clicked on show keeps
  it, or the tab moving into hiding took it back): SwiftUI can build a
  wrapper it never shows after the one it does, which took the terminal and
  orphaned it when freed.
- **Strip.** One tab reads as a title. Several: each tab as wide as its
  content up to 200pt, shrinking in proportion when the strip is narrow
  (`PaneHeaderTabLayout`); glyph, title, the banner-changed dot (inactive
  tabs) and a 16pt ✕ (hover or active), the dot and ✕ always holding their
  room; the active tab pressed, same weight. ⓘ keeps its room in a tabbed
  header with no banner. A tab is its own drag source and click target
  (`PaneHeaderCommands.tabClicked`); its right-click menu is its pane's.
- **Drag to a tab.** See below.
- **Elsewhere.** Hero mode shows one tile per place (the tab on show);
  a blade's vertical title is the tab on show's; hidden tabs don't render
  (`updateSeen`). Persistence: `Leaf.paneTab` (manifest) and the
  `SplitTree` coding's `tabs` (AppKit restoration), both additive.

## Drag to a tab

A pane dragged by its header (or a tab by itself) onto another place's header
becomes a tab there (`PaneDropTarget.tab`, resolved before the window's edge
band, which runs across the top row's headers; drops on a pane's body keep the
split, swap and insert targets of pane-rearrange.md).

- **Where.** Headers and their tabs are found by markers that register
  themselves (`PaneHeaderMarker`: the band, each tab, a lone place's title),
  read per move like the rest of the drop geometry; only places on show
  count (no hidden tab's, stashed or minimized pane's header).
- **The index never oscillates.** It is the first tab whose middle is right
  of the pointer, read against the tabs where they REST: the drag session
  holds the header's tabs as read when the pointer came onto it
  (`PaneDragSession.heldHeader`), before the slot opened, so tabs sliding
  aside for the slot never move the index. One slot per header for the
  drag: it moves among the tabs (stable identity in `PaneHeaderTabStrip`),
  opening from nothing to its width, the other tabs sliding (0.2s,
  `PaneHeaderMetrics.slide`); off the header it closes.
- **The slot** (`PaneHeaderTabSlot`) is the size of the tab it will be —
  glyph, title, and the room the dot and ✕ keep — dashed, in the accent
  color. A place of one pane shows its title as a tab beside it. The
  dragged tab stays in its strip, dimmed, until the drop; dropped back
  where it is (either side of itself), nothing happens and no slot shows.
- **The drop** (`PaneMoveCoordinator.tab`): the pane joins at the slot's
  index, goes on show with the caret, one undo ("Move Pane"); across
  windows it is one undo step too. A pane that was alone in its place
  leaves it, and its neighbours **glide** into the room: the coordinator
  asks for one (`PaneStackState.noteGlide`), naming the pane now on show in
  each place by the one that was (`carriedPlaces`), so the place grows from
  where it was drawn rather than the dropped tab flying in from its old
  spot. A tab leaving a strip of two leaves its place with one pane, a
  title. Along its own strip a tab reorders (`movingTab`).
- **A tab drags out like any pane**: onto another pane's edge, into a
  divider, into a collapsed row, out to a new window. For the tab on show,
  every target on its own place is the place's, named by the tab that takes
  over when it leaves (`PaneDragSession.heir`, `PaneDropCandidate.renaming`)
  — otherwise its own edges and the divider beside it named the dragged
  pane and read as "where it is". Dropped on its own place's center it is
  nothing. The place's drop preview answers for any tab of it
  (`PaneDropFeedbackView.placeIDs`), so a split naming the hidden heir
  lights the place on show. Tests: `aTabDragsOutLikeAnyPane`,
  `aTabDraggedOutShowsWhereItLands` (captured frames).
- **The glide starts where the cards are.** `PaneGrid` is rebuilt for the
  new tree, and its stage has no frame until SwiftUI places it; an origin
  taken then read its arrival as a move and swept every card in from the
  corner. A glide seeded from the recorded frames takes no origin until the
  stage is laid out (`aTabDropMovesOnlyWhatItChanges`: three panes, the
  sidebar on show, no card ever outside its start-to-end span).
- **No text selection while dragging**: the drag source owns the press, so
  no terminal or page under the pointer sees a mouse-down to select from.

## Tests

`PaneHeaderWindowTests` (real windows, real NSEvents through
`NSWindow.sendEvent`; set `Ghostty.Config.paneHeaderOverride` to pin the
setting in a suite — the grab-handle suites pin it off).
`aPageIsNamedByItsTitleAndWearsItsIcon` and `aDocumentIsNamedByItsFile`
cover viewers (capture in `/tmp/pane-header-viewer.png`);
`aBannerToggleResizesTheTerminalOnce` the one-resize ⓘ toggle.
`PaneTabsWindowTests` covers tabs: `switchingTabsMovesNoPixel` (recorded
frames: the neighbour and the header outside the tabs never change, tabs
keep their frames, no terminal resizes, the place never blanks; frames in
`/tmp/pane-tabs-switch`), closing, untabbing, focusing a hidden tab, and drag-to-tab:
`aPaneDroppedOnAHeaderBecomesATab` (the slot opens after or before the
title, closes off the header; the neighbour glides into the room),
`theDropSlotNeverOscillates` (a sweep steps 0, 1, 2 and never back, the slot
only moving right; held still either side of a tab's middle the index never
changes), `aTabMovesBetweenHeadersAndAlongItsStrip`. The ghost's size and grab
point: `PaneGrabHandleWindowTests`.
`SplitTreeTabsTests` covers the model; `aRelaunchRestoresTabs` persistence.
