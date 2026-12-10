import AppKit

/// Tabs: several panes sharing ONE place in the layout, one on show.
///
/// A tab group is a set of leaves that are exactly the leaves of one subtree
/// of `root` (its SPAN) — siblings, with nothing else among them. The active
/// member is laid out; the others are hidden the way a stashed pane is: still
/// in `root` (so IPC targeting, close intent, close confirmation and the
/// manifest all keep seeing them), pruned from `visibleTree`. Pruning a span
/// down to its active member leaves that member exactly where the span was,
/// so every member has the same frame, and switching tabs moves nothing.
///
/// Invariants (unit-tested in `SplitTreeTabsTests`), restored by every
/// structural mutation (`rebuilt`, `normalizingTabs`):
/// 1. A group has at least two members, all leaves of `root`, none stashed,
///    no pane in two groups, and its active pane is a member.
/// 2. A group's members are exactly the leaves of its span. A mutation that
///    breaks this (a pane moved into the middle of a group by a path that did
///    not go through `tabbing`) dissolves the group: every member comes back
///    on show, none is lost.
/// 3. A zoom on a member zooms the span, so it follows the active tab.
extension SplitTree {
    struct TabGroup: Equatable {
        /// Tab order, left to right.
        let members: [ViewType.ID]
        /// The member on show.
        let active: ViewType.ID
    }

    // MARK: Queries

    /// The group `id` is a member of.
    func tabGroup(of id: ViewType.ID) -> TabGroup? {
        tabs.first { $0.members.contains(id) }
    }

    /// The panes sharing `view`'s place, in tab order: its group's members,
    /// or just `view`.
    func tabs(of view: ViewType) -> [ViewType] {
        guard let group = tabGroup(of: view.id), let root else { return [view] }
        return group.members.compactMap { id in
            if case .leaf(let member) = root.find(id: id) { return member }
            return nil
        }
    }

    /// The pane on show in `view`'s place: the active member of its group,
    /// or `view` itself.
    func activeTab(of view: ViewType) -> ViewType {
        guard let group = tabGroup(of: view.id), group.active != view.id,
              case .leaf(let active)? = root?.find(id: group.active) else { return view }
        return active
    }

    /// Each group's members in tab order, keyed by the one on show.
    var tabsByActive: [ViewType.ID: [ViewType]] {
        guard let root else { return [:] }
        var out: [ViewType.ID: [ViewType]] = [:]
        for group in tabs {
            out[group.active] = group.members.compactMap { id in
                if case .leaf(let view) = root.find(id: id) { return view }
                return nil
            }
        }
        return out
    }

    /// Members not on show.
    var inactiveTabIDs: Set<ViewType.ID> {
        Set(tabs.flatMap { group in group.members.filter { $0 != group.active } })
    }

    /// Whether `view` is a tab behind another one.
    func isInactiveTab(_ view: ViewType) -> Bool {
        tabGroup(of: view.id).map { $0.active != view.id } ?? false
    }

    /// Every leaf left out of the layout: stashed panes and the tabs behind
    /// their group's active one.
    var hiddenIDs: Set<ViewType.ID> {
        guard !tabs.isEmpty else { return Set(stashed) }
        return Set(stashed).union(inactiveTabIDs)
    }

    /// The subtree whose leaves are exactly `group`'s members.
    func span(of group: TabGroup) -> Node? {
        root.flatMap { Self.span(of: group.members, in: $0) }
    }

    // MARK: Mutations

    /// Put `view` on show in its group.
    func activatingTab(_ view: ViewType) -> Self {
        guard let group = tabGroup(of: view.id), group.active != view.id else { return self }
        return replacingGroup(group, with: TabGroup(members: group.members, active: view.id))
    }

    /// Make `view` a tab of `anchor`'s place, at `index` in the tab order
    /// (default: after the active tab), and — with `activate` — put it on
    /// show; otherwise the tab on show stays.
    ///
    /// `view` may be anywhere in the tree — beside the group, in another
    /// group, stashed — or new to it: it leaves its old place (whose
    /// neighbours take the space) and joins the group as a sibling leaf of
    /// the span, so the span stays a subtree of members only.
    func tabbing(_ view: ViewType, onto anchor: ViewType, at index: Int? = nil, activate: Bool = true) throws -> Self {
        guard view !== anchor else { return self }
        guard root?.node(view: anchor) != nil else { throw SplitError.viewNotFound }

        // Out of wherever it is.
        var tree = self
        if let node = tree.root?.node(view: view) {
            if let group = tree.tabGroup(of: view.id) {
                tree = tree.replacingGroup(group, with: nil, removing: view.id)
            }
            tree = tree.restoring(view).removing(node)
        }
        guard let root = tree.root, root.node(view: anchor) != nil else { throw SplitError.viewNotFound }

        // Into the group's span: beside the anchor's leaf, which IS in it.
        let group = tree.tabGroup(of: anchor.id)
            ?? TabGroup(members: [anchor.id], active: anchor.id)
        let newRoot = try root.inserting(view: view, at: anchor, direction: .right)
        var members = group.members
        let at = index.map { Swift.min(Swift.max($0, 0), members.count) }
            ?? ((members.firstIndex(of: group.active) ?? members.count - 1) + 1)
        members.insert(view.id, at: at)

        let others = tree.tabs.filter { $0 != group }
        return Self(
            root: newRoot,
            // An insert reshapes the span; as `inserting` does, the zoom goes.
            zoomed: nil,
            stashed: tree.stashed,
            tabs: others + [TabGroup(members: members, active: activate ? view.id : group.active)]
        ).normalizingTabs(previous: tree.tabs)
    }

    /// Take `view` out of its group and lay it out beside the group, on
    /// `side`: "Move Tab to Own Pane". The tab that was next to it goes on
    /// show if it was.
    func untabbing(_ view: ViewType, side: NewDirection = .right) -> Self {
        guard let group = tabGroup(of: view.id), let root,
              let node = root.node(view: view) else { return self }
        let without = replacingGroup(group, with: nil, removing: view.id)
        let removed = without.removing(node)
        guard let removedRoot = removed.root else { return self }
        // The rest of the group is where the group was; one member left is
        // just a leaf.
        let rest = group.members.filter { $0 != view.id }
        guard let span = Self.span(of: rest, in: removedRoot),
              let path = removedRoot.path(to: span) else { return self }
        let direction: Direction = side == .left || side == .right ? .horizontal : .vertical
        let leaf = Node.leaf(view: view)
        let first = side == .left || side == .up
        let split = Node.split(.init(
            direction: direction, ratio: 0.5,
            left: first ? leaf : span, right: first ? span : leaf))
        guard let newRoot = try? removedRoot.replacingNode(at: path, with: split) else { return self }
        return Self(root: newRoot, zoomed: nil, stashed: removed.stashed, tabs: removed.tabs)
            .normalizingTabs(previous: removed.tabs)
    }

    /// Move `view` to `index` in its group's tab order.
    func movingTab(_ view: ViewType, to index: Int) -> Self {
        guard let group = tabGroup(of: view.id) else { return self }
        var members = group.members.filter { $0 != view.id }
        members.insert(view.id, at: Swift.min(Swift.max(index, 0), members.count))
        return replacingGroup(group, with: TabGroup(members: members, active: group.active))
    }

    /// Replace the groups wholesale (session restore), keeping only what the
    /// invariants allow.
    func withTabs(_ groups: [TabGroup]) -> Self {
        Self(root: root, zoomed: zoomed, stashed: stashed, tabs: groups).normalizingTabs(previous: groups)
    }

    // MARK: Normalizing

    /// This tree with its groups brought back to the invariants after a
    /// structural change. `previous` is the groups before it, which say what
    /// a vanished active member's neighbour was.
    func normalizingTabs(previous: [TabGroup]) -> Self {
        guard !tabs.isEmpty, let root else {
            return tabs.isEmpty ? self : Self(root: root, zoomed: zoomed, stashed: stashed, tabs: [])
        }
        let present = Set(root.leaves().map(\.id))
        let stash = Set(stashed)
        var claimed: Set<ViewType.ID> = []
        var groups: [TabGroup] = []
        for group in tabs {
            let members = group.members.filter {
                present.contains($0) && !stash.contains($0) && !claimed.contains($0)
            }
            guard members.count > 1, Self.span(of: members, in: root) != nil else { continue }
            let active = members.contains(group.active)
                ? group.active
                : Self.neighbour(of: group.active, in: previous.first { $0.members.contains(group.active) }?.members
                    ?? group.members, among: members)
            claimed.formUnion(members)
            groups.append(TabGroup(members: members, active: active))
        }
        // A zoom on (part of) a group zooms the whole span: it follows the
        // active tab rather than vanishing with it.
        var newZoomed = zoomed
        if let zoomed {
            let ids = Set(zoomed.leaves().map(\.id))
            if let group = groups.first(where: { ids.isSubset(of: Set($0.members)) }),
               let span = Self.span(of: group.members, in: root) {
                newZoomed = span
            }
        }
        return Self(root: root, zoomed: newZoomed, stashed: stashed, tabs: groups)
    }

    /// `group` replaced by `replacement` (nil: by its members minus
    /// `removing`, if two are left), normalized.
    private func replacingGroup(_ group: TabGroup, with replacement: TabGroup?, removing: ViewType.ID? = nil) -> Self {
        var groups = tabs.filter { $0 != group }
        if let replacement {
            groups.append(replacement)
        } else if let removing {
            let members = group.members.filter { $0 != removing }
            let active = group.active == removing
                ? Self.neighbour(of: removing, in: group.members, among: members)
                : group.active
            groups.append(TabGroup(members: members, active: active))
        }
        return Self(root: root, zoomed: zoomed, stashed: stashed, tabs: groups).normalizingTabs(previous: tabs)
    }

    /// The member that takes over from `gone`: the one before it in
    /// `order`, else the one after (as a browser's tabs do).
    private static func neighbour(of gone: ViewType.ID, in order: [ViewType.ID], among members: [ViewType.ID]) -> ViewType.ID {
        let kept = Set(members)
        if let at = order.firstIndex(of: gone) {
            if let previous = order[..<at].last(where: kept.contains) { return previous }
            if let next = order[(at + 1)...].first(where: kept.contains) { return next }
        }
        return members[0]
    }

    /// The lowest node of `root` holding every one of `ids` — if its leaves
    /// are exactly them.
    static func span(of ids: [ViewType.ID], in root: Node) -> Node? {
        guard !ids.isEmpty else { return nil }
        let wanted = Set(ids)
        let paths = ids.compactMap { id in root.find(id: id).flatMap { root.path(to: $0) } }
        guard paths.count == ids.count else { return nil }
        var common = paths[0].path
        for path in paths.dropFirst() {
            var n = 0
            while n < common.count, n < path.path.count, common[n] == path.path[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        guard let node = root.node(at: Path(path: common)) else { return nil }
        let leaves = node.leaves().map(\.id)
        guard leaves.count == wanted.count, Set(leaves) == wanted else { return nil }
        return node
    }
}
