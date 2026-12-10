# Pane header (`macos-pane-header`)

Every pane wears a header (default `true`): its title on the left and, on the
right, ⓘ (the banner toggle, only on a pane with a banner), ⋯ (a menu of pane
commands) and ✕. Read before touching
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
- A **double-click** minimizes the pane into a blade
  (`BaseTerminalController.minimizePane`): its row collapses by one on the
  pane's side, the same restack a gutter drag makes, and the caret moves to
  the nearest pane on show. Only a pane at an end of its row's run can be a
  strip (a run is contiguous); elsewhere the double-click focuses and the
  menu item is disabled.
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
Right / Split Down; Minimize to Blade; Hero Mode; Move to New Window
(disabled on a window's last pane, `PaneMoveCoordinator.canPopOut`); Stash
Pane; Copy Pane ID / Clear Scrollback (terminals) or Open in Browser (a
website or HTML file, `ViewerView.browserURL`), Reveal in Finder, Copy
Address (viewers); Close Pane. A tabbed place adds Move Tab to Own Pane, and
its last item reads Close Tab; Stash Pane is always enabled on a tab (its
place keeps the others).

## ✕

Closes the tab on show (the pane, untabbed) as Cmd-W does: confirmed when
something is running, a window's last pane closes the window
(`closeSurface`).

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
  (`SurfaceView.scrollHosts`, `caretInTransit`): SwiftUI can build a
  wrapper it never shows after the one it does, which took the terminal and
  orphaned it when freed.
- **Strip.** One tab reads as a title. Several: each tab as wide as its
  content up to 200pt, shrinking in proportion when the strip is narrow
  (`PaneHeaderTabLayout`); glyph, title, the banner-changed dot (inactive
  tabs) and a 16pt ✕ (hover or active), the dot and ✕ always holding their
  room; the active tab pressed, same weight. ⓘ keeps its room in a tabbed
  header with no banner. A tab is its own drag source and click target
  (`PaneHeaderCommands.tabClicked`); its right-click menu is its pane's.
- **Elsewhere.** Hero mode shows one tile per place (the tab on show);
  a blade's vertical title is the tab on show's; hidden tabs don't render
  (`updateSeen`). Persistence: `Leaf.paneTab` (manifest) and the
  `SplitTree` coding's `tabs` (AppKit restoration), both additive.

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
`/tmp/pane-tabs-switch`), closing, untabbing, focusing a hidden tab.
`SplitTreeTabsTests` covers the model; `aRelaunchRestoresTabs` persistence.
