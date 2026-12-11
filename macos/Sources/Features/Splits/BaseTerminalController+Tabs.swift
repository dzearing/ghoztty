import AppKit

/// Tabs in a pane's place (`SplitTree+Tabs.swift`): the controller's verbs.
/// Docs: `docs/reference/pane-header.md` → Tabs.
extension BaseTerminalController {
    /// Put `pane` on show in its group. Like a focus change, not an edit: no
    /// undo. With `focus`, the pane takes the caret once it is mounted.
    func activateTab(_ pane: PaneView, focus: Bool = true) {
        if surfaceTree.isInactiveTab(pane) {
            surfaceTree = surfaceTree.activatingTab(pane)
        }
        if focus {
            DispatchQueue.main.async { Ghostty.moveFocus(to: pane) }
        }
    }

    /// Step `pane`'s tabs by `offset`, wrapping (⌘⇧] / ⌘⇧[): the pane the
    /// key came from, or else the one holding the caret. Not
    /// `focusedPane`: the controller's `focusedSurface` lags the first
    /// responder for a moment after a switch, and a key pressed then
    /// stepped from the tab before. False — nothing done — when the pane
    /// has no tabs.
    @discardableResult
    func stepTab(by offset: Int, from pane: PaneView? = nil) -> Bool {
        guard let focused = pane
                ?? surfaceTree.visibleLeaves.first(where: { $0.holdsKeyboardFocus })
                ?? focusedPane
        else { return false }
        let tabs = surfaceTree.tabs(of: focused)
        guard tabs.count > 1, let at = tabs.firstIndex(where: { $0 === focused }) else { return false }
        let next = tabs[((at + offset) % tabs.count + tabs.count) % tabs.count]
        activateTab(next)
        return true
    }

    /// Make `pane` a tab of `anchor`'s place, at `index` in its tab order,
    /// and put it on show. `pane` leaves wherever it was in this window
    /// (its neighbours take the space).
    @discardableResult
    func tabPane(_ pane: PaneView, onto anchor: PaneView, at index: Int? = nil, focus: Bool = true) -> Bool {
        guard let tree = try? surfaceTree.tabbing(pane, onto: anchor, at: index) else { return false }
        replaceSurfaceTree(
            tree,
            moveFocusTo: focus ? pane.surfaceView : nil,
            moveFocusFrom: focusedSurface,
            undoAction: "Move to Tab")
        if focus, pane.surfaceView == nil {
            DispatchQueue.main.async { Ghostty.moveFocus(to: pane) }
        }
        return true
    }

    /// Where a new pane goes: beside `anchor` (or, leaving the caret where
    /// it is, beside the pane on show nearest a minimized anchor), or — as a
    /// tab (`+split --tab`) — into `anchor`'s place: on show with the caret,
    /// else behind the tab on show, so a background split never hides the
    /// pane the user is in.
    func splitInsertion(
        _ pane: PaneView, at anchor: PaneView,
        direction: SplitTree<PaneView>.NewDirection, ratio: Double,
        focus: Bool, asTab: Bool
    ) throws -> SplitTree<PaneView> {
        if asTab {
            return try surfaceTree.tabbing(pane, onto: anchor, activate: focus)
        }
        return try surfaceTree.inserting(
            view: pane, at: focus ? anchor : backgroundSplitAnchor(anchor),
            direction: direction, ratio: ratio)
    }

    /// "Move Tab to Own Pane": `pane` leaves its group and is laid out
    /// beside it.
    func untabPane(_ pane: PaneView) {
        guard surfaceTree.tabGroup(of: pane.id) != nil else { return }
        replaceSurfaceTree(
            surfaceTree.untabbing(pane),
            moveFocusTo: pane.surfaceView,
            moveFocusFrom: focusedSurface,
            undoAction: "Move Tab to Own Pane")
        if pane.surfaceView == nil {
            DispatchQueue.main.async { Ghostty.moveFocus(to: pane) }
        }
    }

    /// Re-key the stacked rows' state for every place whose pane on show
    /// changed (a switch, the active tab closed, a group down to one): the
    /// new pane takes the old one's place in a collapsed row, so a switch
    /// never un-collapses or reflows it.
    func carryTabsInStacks(from old: SplitTree<PaneView>, to new: SplitTree<PaneView>) {
        guard !old.tabs.isEmpty else { return }
        let shown = Set(new.visibleLeaves.map(\.id))
        for group in old.tabs where !shown.contains(group.active) {
            // The member now on show in the group's place, if any.
            guard let successor = group.members.first(where: { $0 != group.active && shown.contains($0) }),
                  new.tabGroup(of: successor).map({ $0.active == successor }) ?? true,
                  old.tabGroup(of: successor) == group
            else { continue }
            paneStackState.swap(group.active, successor)
        }
    }
}
