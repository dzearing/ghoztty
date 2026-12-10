import AppKit
import OSLog

/// Applies a resolved `PaneDropTarget`: the one place a pane actually moves.
///
/// Every mutation rebuilds trees out of the EXISTING `PaneView` instances, so
/// leaf identity survives — and with it the terminal's process and scrollback,
/// and a viewer's rendered page and scroll position. This is the same rule
/// `RearrangeLayout` follows for `+rearrange`, for the same reason.
@MainActor
enum PaneMoveCoordinator {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier!,
        category: "PaneMoveCoordinator")

    /// The undo action name every rearrange registers under, so a run of
    /// drags reads as one kind of thing in the Edit menu.
    static let undoActionName = "Move Pane"

    // MARK: Entry points

    /// Perform `target` by moving `pane` out of `source`.
    static func apply(
        _ target: PaneDropTarget,
        pane: PaneView,
        from source: BaseTerminalController
    ) {
        guard let sourceNode = source.surfaceTree.root?.node(view: pane) else {
            logger.warning("dragged pane is not in its source window; ignoring drop")
            return
        }

        guard allows(
            target,
            sourcePaneCount: source.surfaceTree.count,
            targetIsSourceWindow: target.window == PaneDropWindowRef(source)
        ) else { return }

        switch target {
        case .split(let window, let destPaneID, let direction):
            guard let destination = controller(for: window),
                  let destPane = destination.surfaceTree.first(where: { $0.id == destPaneID })
            else { return }
            split(pane: pane, node: sourceNode, from: source,
                  onto: destPane, in: destination, direction: direction)

        case .swap(let window, let destPaneID):
            guard let destination = controller(for: window),
                  let destPane = destination.surfaceTree.first(where: { $0.id == destPaneID })
            else { return }
            swap(pane: pane, node: sourceNode, from: source,
                 with: destPane, in: destination)

        case .topLevel(let window, let side):
            guard let destination = controller(for: window) else { return }
            insertAtTopLevel(pane: pane, node: sourceNode, from: source,
                             in: destination, side: side)

        case .insert(let window, let before, let after, let direction, _):
            guard let destination = controller(for: window) else { return }
            insert(pane: pane, node: sourceNode, from: source, in: destination,
                   between: before, and: after, direction: direction)

        case .newTab(let window, let index):
            guard let destination = controller(for: window) else { return }
            moveToNewTab(pane: pane, node: sourceNode, from: source,
                         near: destination, index: index)

        case .newWindow(let point):
            moveToNewWindow(pane: pane, node: sourceNode, from: source, at: point)

        case .stash(let window, let index):
            guard let destination = controller(for: window) else { return }
            if destination === source {
                source.stashPane(pane, at: index)
            } else {
                stashInOtherWindow(pane: pane, node: sourceNode, from: source,
                                   in: destination, at: index)
            }

        case .sidebarOrder(let window, let index):
            guard let destination = controller(for: window) else { return }
            if destination === source {
                // Out of the tray: back to the slot it left, then its place in
                // the list. Already on the grid: the list only.
                if source.surfaceTree.isStashed(pane) { source.restorePane(pane) }
                source.placeInPaneSidebar(pane, at: index)
            } else {
                insertAtTopLevel(pane: pane, node: sourceNode, from: source,
                                 in: destination, side: .right)
                destination.placeInPaneSidebar(pane, at: index)
            }

        case .joinWindow(let window):
            guard let destination = controller(for: window), destination !== source else { return }
            insertAtTopLevel(pane: pane, node: sourceNode, from: source,
                             in: destination, side: .right)

        case .reorder(let window, let beside, let side, _, let collapsed):
            guard let destination = controller(for: window) else { return }
            reorder(pane: pane, node: sourceNode, from: source, in: destination,
                    beside: beside, side: side, collapsed: collapsed)

        case .tile(let frame):
            moveToNewWindow(pane: pane, node: sourceNode, from: source, at: nil, frame: frame)

        case .tab(let window, let placeID, let index):
            guard let destination = controller(for: window),
                  let place = destination.surfaceTree.first(where: { $0.id == placeID })
            else { return }
            tab(pane: pane, node: sourceNode, from: source, onto: place, in: destination, at: index)
        }
    }

    /// The pane becomes a tab of `place`, at `index` as the strip showed it
    /// (the dragged tab included when it is one of the place's), and goes on
    /// show with the caret. Out of its old place — whose neighbours take its
    /// room when it was the only pane there — or out of another window.
    private static func tab(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        onto place: PaneView,
        in destination: BaseTerminalController,
        at index: Int
    ) {
        let index = tabIndex(index, moving: pane, in: destination.surfaceTree.tabs(of: place))
        if source === destination {
            let before = source.surfaceTree
            if before.tabGroup(of: pane.id) != nil, before.tabGroup(of: pane.id) == before.tabGroup(of: place.id) {
                // Along its own strip: nothing but the strip changes.
                commit(in: source, tree: before.movingTab(pane, to: index).activatingTab(pane), focus: pane)
                return
            }
            guard let tree = try? before.tabbing(pane, onto: place, at: index) else {
                logger.warning("failed to tab the pane during a same-window drop")
                return
            }
            source.paneStackState.noteGlide(carrying: carriedPlaces(pane, onto: place, before: before, after: tree))
            commit(in: source, tree: tree, focus: pane)
            return
        }
        guard let tabbed = try? destination.surfaceTree.tabbing(pane, onto: place, at: index) else {
            logger.warning("failed to tab the pane during a cross-window drop")
            return
        }
        let sourceTree = source.surfaceTree.removing(node)
        source.paneStackState.noteGlide(
            carrying: carriedPlaces(pane, onto: nil, before: source.surfaceTree, after: sourceTree))
        destination.paneStackState.noteGlide(carrying: [pane.id: place.id])
        crossWindowCommit(
            pane: pane,
            source: source, sourceTree: sourceTree,
            destination: destination, destinationTree: tabbed)
    }

    /// For the glide after a tab drop: by the pane on show in a place, the
    /// pane that was — the dropped pane in `place`'s, and in the place it
    /// left, when it was the tab on show there, the tab that took over.
    /// So a place grows or stays as a place, and no card flies in from
    /// where its pane last showed.
    static func carriedPlaces(
        _ pane: PaneView, onto place: PaneView?,
        before: SplitTree<PaneView>, after: SplitTree<PaneView>
    ) -> [UUID: UUID] {
        var carried: [UUID: UUID] = [:]
        if let place { carried[pane.id] = place.id }
        if let group = before.tabGroup(of: pane.id), group.active == pane.id {
            let shown = Set(after.visibleLeaves.map(\.id))
            if let next = group.members.first(where: { $0 != pane.id && shown.contains($0) }) {
                carried[next] = pane.id
            }
        }
        return carried
    }

    /// A strip position (`tabs` as shown, `pane` possibly among them) as an
    /// index into the tabs WITHOUT `pane`, which is what inserting it takes.
    static func tabIndex(_ index: Int, moving pane: PaneView, in tabs: [PaneView]) -> Int {
        guard let from = tabs.firstIndex(where: { $0 === pane }) else { return index }
        return from < index ? index - 1 : index
    }

    /// Whether `target` would leave `pane` where it is: dropped there, nothing
    /// on screen would change, so the spot doesn't react. Answered by making
    /// the move on a copy of the tree, so that it can't disagree with the move.
    ///
    /// Only a place in the pane's own window can be where it already is. A
    /// stashed pane is not on the grid, so every place there is a new one.
    static func wouldLeaveInPlace(
        _ target: PaneDropTarget,
        pane: PaneView,
        from source: BaseTerminalController
    ) -> Bool {
        let tree = source.surfaceTree
        guard target.window == PaneDropWindowRef(source),
              !tree.isStashed(pane),
              let node = tree.root?.node(view: pane)
        else { return false }
        let without = tree.removing(node)

        let moved: SplitTree<PaneView>?
        switch target {
        case .split(_, let destPaneID, let direction):
            moved = tree.first { $0.id == destPaneID }
                .flatMap { try? without.inserting(view: pane, at: $0, direction: direction) }
        case .topLevel(_, let side):
            moved = without.root == nil ? nil : without.insertingAtTopLevel(view: pane, side: side)
        case .insert(_, let before, let after, let direction, _):
            moved = without.inserting(view: pane, between: before, and: after, direction: direction)
        case .tab(_, let placeID, let index):
            // Dropped back where it sits in its own strip.
            guard let place = tree.first(where: { $0.id == placeID }) else { return false }
            let tabs = tree.tabs(of: place)
            guard let from = tabs.firstIndex(where: { $0 === pane }) else { return false }
            return index == from || index == from + 1
        default:
            return false
        }
        return moved?.visibleTree.hasSameLayout(as: tree.visibleTree) ?? true
    }

    /// The header's pop-out button: the same move as dropping in empty space,
    /// without the drag.
    static func popOut(pane: PaneView, from source: BaseTerminalController) {
        guard let node = source.surfaceTree.root?.node(view: pane) else { return }
        guard canPopOut(pane: pane, from: source) else { return }
        moveToNewWindow(pane: pane, node: node, from: source, at: nil)
    }

    /// Whether `target` may be applied, given the source window's pane count
    /// and whether the target lands back in that same window.
    ///
    /// The ONLY thing refused is a move that would destroy and recreate a
    /// window for no change: a window's last pane detaching into a brand-new
    /// window (or into a new tab beside its own window) empties the source,
    /// closes it, and opens another to hold the same pane. Upstream's tear-off
    /// has always had that guard.
    ///
    /// **Joining an EXISTING window is always allowed, including for a
    /// window's last pane.** An earlier draft refused that too, under a "a drag
    /// never closes a window" rule — which broke the most natural gesture in
    /// the whole feature: pop a pane out, change your mind, drag it back. The
    /// rule was wrong about what is happening. Nothing is being closed: the
    /// pane lives on in the destination, and the emptied source window going
    /// away is the ordinary outcome of moving its contents elsewhere, not the
    /// termination of anything a close prompt exists to protect.
    static func allows(
        _ target: PaneDropTarget,
        sourcePaneCount: Int,
        targetIsSourceWindow: Bool
    ) -> Bool {
        switch target {
        case .newWindow, .tile:
            return sourcePaneCount > 1
        case .reorder:
            // Into any window's collapsed row.
            return true
        case .newTab:
            // A new tab beside SOME OTHER window is a real relocation; a new
            // tab beside your own lone-pane window is the churn case.
            return sourcePaneCount > 1 || !targetIsSourceWindow
        case .split, .swap, .topLevel, .insert, .stash, .sidebarOrder, .tab:
            return true
        case .joinWindow:
            // Joining your own window is not a move.
            return !targetIsSourceWindow
        }
    }

    /// Whether the header's pop-out button is enabled: the `.newWindow` case
    /// of `allows`, which is the only question that button asks.
    static func canPopOut(pane: PaneView, from source: BaseTerminalController) -> Bool {
        source.surfaceTree.isSplit
    }

    // MARK: Moves

    private static func split(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        onto destPane: PaneView,
        in destination: BaseTerminalController,
        direction: SplitTree<PaneView>.NewDirection
    ) {
        if source === destination {
            let without = source.surfaceTree.removing(node)
            guard let rebuilt = try? without.inserting(
                view: pane, at: destPane, direction: direction)
            else {
                logger.warning("failed to insert pane during same-window split drop")
                return
            }
            commit(in: source, tree: rebuilt, focus: pane)
            return
        }

        guard let inserted = try? destination.surfaceTree.inserting(
            view: pane, at: destPane, direction: direction)
        else {
            logger.warning("failed to insert pane during cross-window split drop")
            return
        }
        crossWindowCommit(
            pane: pane,
            source: source, sourceTree: source.surfaceTree.removing(node),
            destination: destination, destinationTree: inserted)
    }

    private static func swap(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        with destPane: PaneView,
        in destination: BaseTerminalController
    ) {
        guard pane !== destPane else { return }
        guard let destNode = destination.surfaceTree.root?.node(view: destPane) else { return }

        if source === destination {
            // A STASHED pane dropped on a visible one is an exchange: it takes
            // that slot, and the other pane takes its place in the stash —
            // the same thing Option-clicking its sidebar row does.
            let swapped: SplitTree<PaneView>? = source.surfaceTree.isStashed(pane)
                ? try? source.surfaceTree.exchanging(stashed: pane, with: destPane)
                : try? source.surfaceTree.swapping(node, with: destNode)
            guard let swapped else {
                logger.warning("failed to swap panes")
                return
            }
            // A collapsed row keeps its shape with the other pane in it: a
            // tucked card dropped on one on show swaps in for it.
            let before = source.paneStackState.saved
            source.paneStackState.swap(pane.id, destPane.id)
            // Dropped in a strip's place, the pane is minimized there, and
            // the caret goes to the pane that came out of it: focusing the
            // dragged pane would bring it straight back out.
            let minimized = source.paneStackState.isMinimized(
                pane.id, in: PaneLayout.rows(swapped.visibleTree.root))
            commit(in: source, tree: swapped, focus: minimized ? destPane : pane, stackBefore: before)
            return
        }

        // A cross-window swap is an EXCHANGE: each pane leaves one tree and
        // arrives in the other, so both controllers keep their pane count and
        // neither window can be emptied.
        guard var newSourceTree = try? source.surfaceTree.replacing(
                node: node, with: .leaf(view: destPane)),
              let newDestTree = try? destination.surfaceTree.replacing(
                node: destNode, with: .leaf(view: pane))
        else {
            logger.warning("failed to swap panes across windows")
            return
        }
        // Exchanged out of a stash: the arriving pane takes the departing
        // one's place in it, as a same-window exchange does.
        if source.surfaceTree.isStashed(pane) {
            newSourceTree = newSourceTree.withStash(
                source.surfaceTree.stashed.map { $0 == pane.id ? destPane.id : $0 })
        }
        let sourceBefore = source.paneStackState.saved
        let destinationBefore = destination.paneStackState.saved
        source.paneStackState.swap(pane.id, destPane.id)
        destination.paneStackState.swap(pane.id, destPane.id)
        // Dropped in a strip's place, the pane is minimized there: the
        // destination's caret stays where it is.
        let minimized = destination.paneStackState.isMinimized(
            pane.id, in: PaneLayout.rows(newDestTree.visibleTree.root))
        crossWindowCommit(
            pane: pane, alsoRelocated: [destPane],
            source: source, sourceTree: newSourceTree,
            destination: destination, destinationTree: newDestTree,
            stacksBefore: (sourceBefore, destinationBefore),
            focus: !minimized)
    }

    /// A strip dropped in a slot of its own row: the pane moves beside the
    /// row's item made of `beside`, as an item of the row (not into that item,
    /// which may be a column). Its row keeps its collapse — the pane is one
    /// of its items still (`PaneStackState.rowsDidChange`) — so a strip moved
    /// among strips stays one, and one dropped between cards on show comes
    /// on show there. Focus moves to it only if it is on show.
    /// Put `pane` on `side` of the row item made of the panes `beside` — a
    /// strip moved along its row, or any pane dropped in a collapsed row's
    /// slot. `collapsed`: it lands minimized (among strips, or the strip
    /// side of a strip and a card) and the caret stays where it is —
    /// focusing it would bring it out, and the row with it; or it lands on
    /// show with the caret. Nil: as the row's collapse makes it.
    private static func reorder(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        in destination: BaseTerminalController,
        beside: Set<UUID>,
        side: SplitTree<PaneView>.NewDirection,
        collapsed: Bool?
    ) {
        let sourceTree = source.surfaceTree.removing(node)
        let base = source === destination ? sourceTree : destination.surfaceTree
        guard let root = base.root, let item = root.node(exactly: beside) else {
            logger.warning("the slot's item is not in the tree; ignoring the drop")
            return
        }
        let direction: SplitTree<PaneView>.Direction = side == .left || side == .right ? .horizontal : .vertical
        let leaf = SplitTree<PaneView>.Node.leaf(view: pane)
        let split = SplitTree<PaneView>.Node.split(.init(
            direction: direction, ratio: 0.5,
            left: side == .left || side == .up ? leaf : item,
            right: side == .left || side == .up ? item : leaf))
        guard let moved = try? base.replacing(node: item, with: split) else {
            logger.warning("failed to put the pane in the row")
            return
        }
        let minimized = collapsed ?? destination.paneStackState.isMinimized(
            pane.id, in: PaneLayout.rows(moved.visibleTree.root))
        if minimized {
            // The row keeps its collapse with the pane put away in it.
            destination.paneStackState.arrivesMinimized(pane.id)
        }
        guard source !== destination else {
            if minimized {
                source.replaceSurfaceTree(moved, undoAction: undoActionName)
            } else {
                commit(in: source, tree: moved, focus: pane)
            }
            return
        }
        crossWindowCommit(
            pane: pane,
            source: source, sourceTree: sourceTree,
            destination: destination, destinationTree: moved,
            focus: !minimized)
    }

    private static func insertAtTopLevel(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        in destination: BaseTerminalController,
        side: SplitTree<PaneView>.NewDirection
    ) {
        let sourceTree = source.surfaceTree.removing(node)

        // The tree the pane is being wrapped around: the destination's, minus
        // the pane itself when it is already in there.
        let baseTree = source === destination ? sourceTree : destination.surfaceTree
        guard baseTree.root != nil else {
            // The destination had nothing but this pane. Its top level is
            // already the pane; there is nothing to insert beside.
            return
        }

        let wrapped = baseTree.insertingAtTopLevel(view: pane, side: side)

        if source === destination {
            commit(in: source, tree: wrapped, focus: pane)
            return
        }
        crossWindowCommit(
            pane: pane,
            source: source, sourceTree: sourceTree,
            destination: destination, destinationTree: wrapped)
    }

    /// A drop on a divider: the pane goes in its gap, spanning its length.
    private static func insert(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        in destination: BaseTerminalController,
        between before: Set<UUID>,
        and after: Set<UUID>,
        direction: SplitTree<PaneView>.Direction
    ) {
        let sourceTree = source.surfaceTree.removing(node)
        let baseTree = source === destination ? sourceTree : destination.surfaceTree
        guard let inserted = baseTree.inserting(view: pane, between: before, and: after, direction: direction) else {
            logger.warning("the divider is not in the tree; ignoring drop")
            return
        }
        if source === destination {
            commit(in: source, tree: inserted, focus: pane)
            return
        }
        crossWindowCommit(
            pane: pane,
            source: source, sourceTree: sourceTree,
            destination: destination, destinationTree: inserted)
    }

    /// Stash `pane` in ANOTHER window's sidebar: it joins that window's tree
    /// at the top level (where it is hidden anyway, and where a later restore
    /// puts it beside everything) and is stashed there, in one undo group.
    /// Focus stays put — the pane is going somewhere you aren't looking.
    private static func stashInOtherWindow(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        in destination: BaseTerminalController,
        at index: Int
    ) {
        let arrived = destination.surfaceTree.insertingAtTopLevel(view: pane, side: .right)
        guard let stashed = try? arrived.stashing(pane, at: index) else {
            logger.warning("failed to stash pane in another window")
            return
        }

        source.undoManager?.beginUndoGrouping()
        source.undoManager?.setActionName("Stash Pane")
        defer { source.undoManager?.endUndoGrouping() }

        source.replaceSurfaceTree(source.surfaceTree.removing(node), moveFocusFrom: source.focusedSurface)
        destination.replaceSurfaceTree(stashed, undoAction: "Stash Pane")
        finishRelocation(of: [pane], into: destination, from: source)
    }

    private static func moveToNewTab(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        near destination: BaseTerminalController,
        index: Int
    ) {
        guard let destWindow = destination.window else { return }
        let ghostty = source.ghostty

        source.undoManager?.beginUndoGrouping()
        source.undoManager?.setActionName(undoActionName)
        defer { source.undoManager?.endUndoGrouping() }

        source.replaceSurfaceTree(source.surfaceTree.removing(node))

        let controller = TerminalController(ghostty, withSurfaceTree: SplitTree(view: pane))
        guard let newWindow = controller.window else { return }

        if let tabGroup = destWindow.tabGroup {
            tabGroup.insertWindow(newWindow, at: min(max(index, 0), tabGroup.windows.count))
        } else {
            destWindow.addTabbedWindowSafely(newWindow, ordered: .above)
        }

        // Present on the next turn of the run loop: AppKit has to finish
        // settling the tab group before the new tab can be selected, the same
        // reason `TerminalController.newTab` defers its own presentation.
        DispatchQueue.main.async {
            controller.showWindow(nil)
            newWindow.makeKeyAndOrderFront(nil)
        }

        finishRelocation(of: [pane], into: controller, from: source)
    }

    private static func moveToNewWindow(
        pane: PaneView,
        node: SplitTree<PaneView>.Node,
        from source: BaseTerminalController,
        at point: CGPoint?,
        frame: CGRect? = nil
    ) {
        let ghostty = source.ghostty

        source.undoManager?.beginUndoGrouping()
        source.undoManager?.setActionName(undoActionName)
        defer { source.undoManager?.endUndoGrouping() }

        source.replaceSurfaceTree(source.surfaceTree.removing(node))

        let controller = TerminalController.newWindow(
            ghostty,
            tree: SplitTree(view: pane),
            position: point.map { NSPoint(x: $0.x, y: $0.y) },
            frame: frame,
            confirmUndo: false)

        finishRelocation(of: [pane], into: controller, from: source)
    }

    // MARK: Commit

    private static func commit(
        in controller: BaseTerminalController,
        tree: SplitTree<PaneView>,
        focus: PaneView,
        stackBefore: PaneStackState.Saved? = nil
    ) {
        controller.replaceSurfaceTree(
            tree,
            moveFocusTo: focus.surfaceView,
            moveFocusFrom: controller.focusedSurface,
            undoAction: undoActionName,
            stackBefore: stackBefore)
        if focus.surfaceView == nil {
            DispatchQueue.main.async { Ghostty.moveFocus(to: focus) }
        }
    }

    /// Move panes between two controllers as ONE undoable step.
    ///
    /// The source is updated FIRST so the destination's arrival is the last
    /// word, then `finishRelocation` states outright that the relocated panes
    /// are alive. See its comment for why the ordering alone is not enough.
    private static func crossWindowCommit(
        pane: PaneView,
        alsoRelocated: [PaneView] = [],
        source: BaseTerminalController,
        sourceTree: SplitTree<PaneView>,
        destination: BaseTerminalController,
        destinationTree: SplitTree<PaneView>,
        stacksBefore: (source: PaneStackState.Saved, destination: PaneStackState.Saved)? = nil,
        focus: Bool = true
    ) {
        source.undoManager?.beginUndoGrouping()
        source.undoManager?.setActionName(undoActionName)
        defer { source.undoManager?.endUndoGrouping() }

        source.replaceSurfaceTree(
            sourceTree, moveFocusFrom: source.focusedSurface, stackBefore: stacksBefore?.source)
        if focus {
            commit(in: destination, tree: destinationTree, focus: pane, stackBefore: stacksBefore?.destination)
        } else {
            destination.replaceSurfaceTree(
                destinationTree, undoAction: undoActionName, stackBefore: stacksBefore?.destination)
        }

        finishRelocation(of: [pane] + alsoRelocated, into: destination, from: source)
    }

    /// Declare that these panes MOVED rather than closed, and carry the mode
    /// to wherever the pane landed.
    ///
    /// `SessionCloseIntentPolicy` reads a leaf leaving a tree as "the user
    /// closed it" and marks its agent session CLOSE-on-free. That default is
    /// right for a close and wrong for a move, and no ordering of the two
    /// controllers' updates can fix every case: a cross-window SWAP has each
    /// pane departing one tree and arriving in the other, so whichever
    /// controller is updated last, the other one's departing pane is left
    /// marked. A pane that is alive on screen would then have its session
    /// terminated when the view is finally freed.
    ///
    /// So the coordinator — which is the one thing that knows this was a move
    /// — says so explicitly, and ordering stops being load-bearing.
    private static func finishRelocation(
        of panes: [PaneView],
        into destination: BaseTerminalController,
        from source: BaseTerminalController
    ) {
        for pane in panes {
            pane.setSessionCloseIntent(false)
            pane.clearSessionDetachPin()
            ClosingSessions.shared.unmark(pane.surfaceView?.boundRemoteSessionID)
        }

        // The mode follows the pane: if you were rearranging, the window you
        // are now looking at should still be rearrangeable. A move made
        // outside the mode — the hover grab handle, a pane-sidebar row —
        // doesn't switch the mode on anywhere.
        if source.rearrangeModeState.isActive {
            destination.enterRearrangeModeIfNeeded()
        }
    }

    // MARK: Lookup

    /// Map a resolved window reference back to its controller.
    static func controller(for ref: PaneDropWindowRef) -> BaseTerminalController? {
        BaseTerminalController.everyController.first { PaneDropWindowRef($0) == ref }
    }
}

extension SplitTree {
    /// How much of a divider's split a pane dropped on it takes.
    static var insertShare: Double { 1.0 / 3 }

    /// Put `view` in the gap of the divider between the panes `before` and
    /// `after`, the two sides each giving up their share of its space. Either
    /// list can name `view` itself, which is not in the tree when it is being
    /// moved from beside that divider. Nil when there is no such divider, as
    /// when `view` was all there was on one side of it.
    func inserting(
        view: ViewType,
        between before: Set<ViewType.ID>,
        and after: Set<ViewType.ID>,
        direction: Direction
    ) -> Self? {
        let hidden = Set(stashed)
        func panes(_ node: Node) -> Set<ViewType.ID> { Set(node.leaves().map(\.id)).subtracting(hidden) }
        let before = before.subtracting([view.id]), after = after.subtracting([view.id])
        func divider(in node: Node?) -> Node? {
            guard let node, case .split(let split) = node else { return nil }
            if split.direction == direction, panes(split.left) == before, panes(split.right) == after {
                return node
            }
            return divider(in: split.left) ?? divider(in: split.right)
        }
        guard !before.isEmpty, !after.isEmpty,
              let target = divider(in: root),
              case .split(let split) = target
        else { return nil }

        // The new pane takes `share`; what is left stays divided as it was.
        let share = Self.insertShare
        let trailing = (1 - split.ratio) * (1 - share)
        let inner = Node.split(.init(
            direction: direction, ratio: share / (share + trailing),
            left: .leaf(view: view), right: split.right))
        return try? replacing(node: target, with: .split(.init(
            direction: direction, ratio: split.ratio * (1 - share),
            left: split.left, right: inner)))
    }

    /// The same panes in the same places, whatever the sizes and however the
    /// tree nests them: A beside (B beside C) is laid out as (A beside B)
    /// beside C.
    func hasSameLayout(as other: Self) -> Bool {
        root.map(PaneArrangement.init) == other.root.map(PaneArrangement.init)
    }

    /// A tree's layout, with a run of splits on one axis read as one row.
    private enum PaneArrangement: Equatable {
        case pane(ViewType.ID)
        case row(Direction, [PaneArrangement])

        init(_ node: Node) {
            switch node {
            case .leaf(let view):
                self = .pane(view.id)
            case .split(let split):
                let items = [split.left, split.right].flatMap { child -> [PaneArrangement] in
                    let arranged = PaneArrangement(child)
                    if case .row(split.direction, let items) = arranged { return items }
                    return [arranged]
                }
                self = .row(split.direction, items)
            }
        }
    }
}

extension SplitTree.Node {
    /// The node whose leaves are exactly the views with `ids`: an item of a
    /// row, named by its panes.
    func node(exactly ids: Set<ViewType.ID>) -> Self? {
        guard Set(leaves().map(\.id)) != ids else { return self }
        guard case .split(let split) = self else { return nil }
        return split.left.node(exactly: ids) ?? split.right.node(exactly: ids)
    }
}
