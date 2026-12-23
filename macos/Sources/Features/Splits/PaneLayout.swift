import AppKit

/// Where every pane of a window's split tree goes, in points.
///
/// The ONE layout function: the grid renders from it, the hidden stashed-pane
/// slots render from it (so a stashed pane always has the size it will come
/// back at), and the tests check it. It is pure — a tree, a rectangle, and a
/// focus history in; frames out.
///
/// It owns two rules the old nested `SplitView`s could not express, because
/// both need to see a whole ROW of panes, not one binary split at a time:
///
/// - **A pane has a real minimum size** (`Metrics.minimumPaneSize`). A row
///   whose ratios would squeeze a pane below it is laid out as if the ratios
///   had been honored as far as they can be (`waterFill`), without touching
///   the stored ratios — so shrinking a window and growing it back returns the
///   layout the user made.
/// - **A row that cannot fit even at the minimum becomes a stack.** As many
///   panes as fit stay side by side (the visible RUN); the rest are cards
///   tucked behind them at the row's edges, each showing a `peek`-wide
///   sliver of its leading edge. The run's slots are equal until the user
///   resizes them, and a tucked card is the size of the slot it would come
///   forward into, so with equal slots changing which panes are in the run
///   moves cards but never resizes one.
/// - **The user can collapse a row by hand** (`Pin`): dragging a divider past
///   a pane's minimum tucks that side's outermost pane behind the rest, and
///   minimizing a pane makes it a blade where it stands — between two panes
///   on show, too. A blade the user made stays one until the user brings
///   that pane out.
///
/// Paint order is `Leaf.elevation`: the run is highest, and tucked cards sit
/// lower the farther they are from it, on both sides — so the run casts its
/// shadow on the cards beside it, and each card on the next one out. A tucked
/// card, on either side, is drawn as its sliver alone (`Leaf.isSliver`): the
/// rest of it, which would lie under its neighbours, is not drawn, so no card
/// on show — a translucent glass one included — ever has a card under it.
///
/// "Row" here means a same-direction chain of the binary tree: `a | (b | c)`
/// is one row of three, and `a | (b / c)` is a row of two whose second item
/// is a column.
enum PaneLayout {
    struct Metrics: Equatable {
        /// The space between two side-by-side panes.
        var gap: CGFloat
        /// How much of a tucked card's leading edge shows.
        var peek: CGFloat
        /// The smallest a pane may be before its row starts stacking.
        var minimumPaneSize: CGSize

        /// The default size floor (`macos-pane-min-width` /
        /// `macos-pane-min-height`, read as `Ghostty.Config.paneMinimumSize`):
        /// 225pt is about 26 columns of a typical font and 125pt about seven
        /// rows — narrow, but still a terminal you can read a prompt and its
        /// output in. (It was 300×200, which stacked a row sooner than people
        /// wanted.)
        static let minimumPaneSize = CGSize(width: 225, height: 125)

        /// A tucked card shows this much of itself: room for the vertical title
        /// strip and a few columns of what is in it.
        static let peek: CGFloat = 36

        /// Below this a tucked card can no longer be hit; past it a window too
        /// small for even one pane plus slivers lets the front panes shrink.
        static let minimumPeek: CGFloat = 8

        /// Between two strips: none. Strips lie side by side as blades — the
        /// one nearer the panes on show casting its shadow on the next one out
        /// — rather than as cards spaced like panes. The gutter stays only
        /// between the panes on show and their strips, where the grip that
        /// pulls one back out lives. (Strips used to be spaced by a full
        /// gutter each, which read as cards with gutters that had no reason
        /// to be there.)
        static let bladeGap: CGFloat = 0

        /// How far a strip reaches under the strip in front of it (the one
        /// nearer the run, drawn above it): enough to put its rounded edge
        /// out of sight, so a stack of strips reads as bars laid over one
        /// another rather than rounded pills touching at their corners. It
        /// adds nothing to a strip's footprint — each still shows `peek` —
        /// and the strip next to the run reaches under nothing, so the gutter
        /// there stays clear.
        static let bladeTuck: CGFloat = 12

        /// The extent `count` strips take side by side.
        static func blades(_ count: Int, peek: CGFloat) -> CGFloat {
            count <= 0 ? 0 : CGFloat(count) * peek + CGFloat(count - 1) * bladeGap
        }

        /// The flat style's gutter: its 1pt line runs down the middle. A real
        /// gutter, not the line alone, because the gutters are where every
        /// resize grip lives — a grip on a bare line would have to reach into
        /// the panes either side, and an edge click there would resize.
        static let flatGap: CGFloat = 6

        /// The metrics for a pane style (`paneGap` nil = flat) and the
        /// configured minimum. The grid and the stashed-pane slots both build
        /// theirs here from the same config, so they always agree.
        static func forStyle(paneGap: CGFloat?, minimumPaneSize: CGSize = Metrics.minimumPaneSize) -> Metrics {
            Metrics(gap: paneGap ?? flatGap, peek: peek, minimumPaneSize: minimumPaneSize)
        }
    }

    /// One pane's place.
    struct Leaf: Equatable {
        /// The pane's full frame. A tucked pane keeps its full size; most of it
        /// is behind the cards in front of it.
        var frame: CGRect

        /// Whether the pane is a card tucked behind the visible run of a stack
        /// (at any level), rather than on show.
        var isTucked: Bool

        /// The part of a tucked pane that shows: its leading sliver, where a
        /// click brings it forward. Nil for a pane on show.
        var tab: CGRect?

        /// The axis the tab's stack runs along (`.horizontal`: a tall sliver
        /// at the pane's left edge; `.vertical`: a short one at its top).
        var tabAxis: Direction?

        /// The card is tucked into its stack, so it is drawn as its tab alone:
        /// the rest of it would lie under its neighbours.
        var isSliver = false

        /// A strip: whether it lies before its stack's run (true) or after it
        /// — the side away from the panes on show, where its blade's shadow
        /// falls. Nil for a card on show.
        var stripLeads: Bool?

        /// Where the card is painted: leaves are painted in ascending
        /// lexicographic order of this, one entry per stack the pane is in,
        /// outermost first. Ties keep the tree's order.
        var elevation: [Int] = []

        /// Where the pane may draw, when a card hangs off its stack's far end
        /// (cards past the run are laid out end to end and would otherwise run
        /// into whatever is beyond the stack). Only the far edges are bounds;
        /// the rest lie `PaneLayout.unbounded` away, so a card's shadow still
        /// falls on the card behind it. Nil: nothing bounds it.
        var clip: CGRect?
    }

    enum Direction: Equatable { case horizontal, vertical }

    /// How far away a `Leaf.clip` puts the edges that bound nothing.
    static let unbounded: CGFloat = 100_000

    enum Side: Equatable { case leading, trailing }

    /// A row of panes (see the type's doc) and which of its items are on show,
    /// for the gestures that change that.
    struct Row<ID: Hashable>: Equatable {
        /// The items' leaf ids, in order.
        let items: [[ID]]
        /// The stretch from the first item on show to the last (all of them
        /// for a row side by side): the run's hull.
        let run: ClosedRange<Int>
        /// The items inside `run` that are blades, between items on show.
        var tucked: Set<Int> = []
        /// The extent of each item on show, in order (`shown.count` of them).
        var sizes: [CGFloat] = []
        /// Where the row starts along its direction, in the grid's points,
        /// and how long it is: what a drag's pointer is measured against.
        var start: CGFloat = 0
        var extent: CGFloat = 0
        /// The smallest each item may be along the row, in order.
        var minimums: [CGFloat] = []
        /// The row's gutter, and how much of a strip shows.
        var gap: CGFloat = 0
        var peek: CGFloat = Metrics.peek

        /// What names the row in `PaneStackState`: its panes, in any order, so
        /// swapping two of them keeps the row what it was.
        var key: Set<ID> { Set(items.joined()) }

        /// The items on show, in order.
        var shown: [Int] { run.filter { !tucked.contains($0) } }

        /// Every item is on show: a row side by side.
        var showsAll: Bool { run.count == items.count && tucked.isEmpty }
    }

    /// How a gesture changes which items of a row are on show.
    enum Restack: Equatable {
        /// One fewer: the outermost item on show on that side tucks behind.
        case collapse(Side)
        /// One more: the nearest item tucked on that side comes back out.
        case expand(Side)
        /// Item `index`, on show, becomes a blade where it stands (a header
        /// double-click, ⋯ Minimize): at the row's edge when it is at an end
        /// of the run, in the middle of the row when it is not.
        case minimize(Int)
    }

    /// A row the user collapsed: which of its items are on show, whether or
    /// not the row would fit side by side. `start..<start + count` is the
    /// stretch from the first item on show to the last (the run's HULL); the
    /// items before and after it are strips at the row's edges, and `tucked`
    /// are the ones inside it the user collapsed too — blades in the middle of
    /// the row, between panes on show, in tree order. Normalized: the hull's
    /// ends are always on show, so `tucked` lies strictly inside it.
    ///
    /// Bringing a tucked card forward restores it (`restoring`) and nothing
    /// else: a strip the user made stays a strip until the user brings THAT
    /// pane out. (A run used to be contiguous, so bringing out the farthest of
    /// several blades brought out every blade between it and the run.)
    struct Pin: Equatable {
        var start: Int
        var count: Int
        /// Items inside the hull that are blades.
        var tucked: Set<Int> = []

        init(start: Int, count: Int, tucked: Set<Int> = []) {
            self.start = start
            self.count = count
            self.tucked = tucked.filter { $0 > start && $0 < start + count - 1 }
        }

        /// The pin that shows exactly `shown` (item indices) of a row; nil
        /// when that is nothing at all.
        init?(shown: some Sequence<Int>) {
            let set = Set(shown)
            guard let lower = set.min(), let upper = set.max() else { return nil }
            self.init(start: lower, count: upper - lower + 1,
                      tucked: Set(lower...upper).subtracting(set))
        }

        /// The hull, as a range.
        var hull: ClosedRange<Int> { start...(start + count - 1) }

        /// Whether item `index` is on show.
        func shows(_ index: Int) -> Bool {
            index >= start && index < start + count && !tucked.contains(index)
        }

        /// The items on show, in order.
        var shown: [Int] { hull.filter { !tucked.contains($0) } }

        /// Whether it shows every one of a row of `n` items: no collapse at all.
        func showsAll(of n: Int) -> Bool { start <= 0 && start + count >= n && tucked.isEmpty }

        /// The item on show nearest `index` — itself when it is — the earlier
        /// one on a tie.
        func nearestShown(to index: Int) -> Int {
            shown.min { abs($0 - index) < abs($1 - index) } ?? start
        }

        /// Bring item `index` on show, and no other: a strip beyond the hull
        /// takes the hull out to it, the strips between staying blades, now in
        /// the middle of the row; a blade inside it comes out where it is.
        /// When the row then has no room (`fits`), the item on show used
        /// least recently (`rank`: 0 the focused one, nil never) gives way,
        /// and the next, until it fits (`makingRoom`). Nil when that shows
        /// all `n` items. The items that gave way are blades where they stood:
        /// `PaneStackState` sweeps them to the row's edge (`sweeping`).
        func restoring(
            _ index: Int, of n: Int, fits: (Pin) -> Bool, rank: (Int) -> Int? = { _ in nil }
        ) -> Pin? {
            restoringGivingWay(index, of: n, fits: fits, rank: rank).pin
        }

        /// `restoring`, and the items that gave way to make room, in the
        /// order they did.
        func restoringGivingWay(
            _ index: Int, of n: Int, fits: (Pin) -> Bool, rank: (Int) -> Int? = { _ in nil }
        ) -> (pin: Pin?, gaveWay: [Int]) {
            guard !shows(index) else { return (self, []) }
            let made = Pin.makingRoom(on: Set(shown).union([index]), keep: [index], fits: fits, rank: rank)
            let pin = Pin(shown: made.on)
            return (pin.map { $0.showsAll(of: n) ? nil : $0 } ?? nil, made.gaveWay)
        }

        /// `restoring`, with room for `fits` items on show.
        func restoring(_ index: Int, fits: Int, of n: Int, rank: (Int) -> Int? = { _ in nil }) -> Pin? {
            let most = Swift.max(1, fits)
            return restoring(index, of: n, fits: { $0.shown.count <= most }, rank: rank)
        }

        /// Room for what the user asked for (`keep`: a pane brought out, a
        /// new pane): while the items `on` show do not fit, the one of them
        /// used least recently gives way — by `rank`, nil (never focused)
        /// first; on a tie the one nearest what is kept. Never one of `keep`,
        /// and never the last item on show.
        static func makingRoom(
            on: Set<Int>, keep: Set<Int>, fits: (Pin) -> Bool, rank: (Int) -> Int?
        ) -> (on: Set<Int>, gaveWay: [Int]) {
            var on = on, gaveWay: [Int] = []
            func distance(_ i: Int) -> Int { keep.map { abs($0 - i) }.min() ?? 0 }
            while on.count > 1, let pin = Pin(shown: on), !fits(pin) {
                let candidates = on.subtracting(keep)
                guard let lru = candidates.max(by: { a, b in
                    let ra = rank(a) ?? .max, rb = rank(b) ?? .max
                    return ra != rb ? ra < rb : (distance(a), b) > (distance(b), a)
                }) else { break }
                on.remove(lru)
                gaveWay.append(lru)
            }
            return (on, gaveWay)
        }

        /// Where the items that gave way to make room go (`makingRoom`):
        /// SWEPT to the row's edge, each beside the items on show — the
        /// innermost of that edge's strips — grouped with the strips already
        /// there: to the edge that has strips, or, when both or neither do,
        /// the edge nearer the item. One already past the panes on show, at
        /// an edge, stays where it is. Only room-making sweeps; a blade the user
        /// made stays where they left it. The row's new order, as old
        /// indices (`order[new] == old`), and what shows in it.
        static func sweeping(_ gaveWay: [Int], on: Set<Int>, of n: Int) -> (order: [Int], on: Set<Int>) {
            var order = Array(0..<n)
            for item in gaveWay where !on.contains(item) {
                guard let at = order.firstIndex(of: item),
                      let first = order.firstIndex(where: on.contains),
                      let last = order.lastIndex(where: on.contains)
                else { continue }
                // Already out at an edge, past the panes on show: it stays.
                guard at > first, at < last else { continue }
                order.remove(at: at)
                let lower = order.firstIndex(where: on.contains)!
                let upper = order.lastIndex(where: on.contains)!
                let leadingStrips = lower > 0, trailingStrips = upper < order.count - 1
                let leading = leadingStrips != trailingStrips ? leadingStrips : at < n - 1 - at
                order.insert(item, at: leading ? lower : upper + 1)
            }
            return (order, Set(order.indices.filter { on.contains(order[$0]) }))
        }

        /// What is left of the pin when the items at `removed` leave a row of
        /// `n` (a pane closed, stashed, or moved away): the items still on
        /// show close up over the slots the others left, and the tucked ones
        /// stay tucked where they are. When nothing on show is left, the item
        /// before the hull comes on show — where the caret goes after a close
        /// — or, with nothing before it, the one after. Nil when what is left
        /// all shows, or is no row at all.
        func removing(_ removed: Set<Int>, of n: Int) -> Pin? {
            carrying((0..<n).filter { !removed.contains($0) })
        }

        /// The pin when items join a row, at `added` of the `n` it has now (a
        /// split, a pane dropped or restored into it): one beside the run or
        /// inside it — a split of a pane on show — is on show with it, and
        /// one among the tucked items is tucked with them. Adding never
        /// brings a tucked item out.
        func adding(_ added: Set<Int>, of n: Int) -> Pin? {
            var next = 0
            let origin: [Int?] = (0..<n).map { index in
                guard !added.contains(index) else { return nil }
                defer { next += 1 }
                return next
            }
            return carrying(origin)
        }

        /// The pin when the row's items become `origin`: each one's index in
        /// the row before, or nil for one that joined it. Every item keeps
        /// whether it was on show (`removing`, `adding`); an item that joined
        /// it beside or between items on show is on show, and one among
        /// strips is a strip. A reorder keeps the same items on show, and a
        /// strip moved between items on show is a blade there.
        func carrying(_ origin: [Int?]) -> Pin? {
            guard origin.count > 1 else { return nil }
            let shownNow = origin.indices.filter { origin[$0].map(shows) ?? false }
            var on = Set(shownNow)
            if let lower = shownNow.first, let upper = shownNow.last {
                // Joined beside the items on show (or between them), it is on
                // show; out among the strips, a strip.
                var i = lower - 1
                while i >= 0, origin[i] == nil { on.insert(i); i -= 1 }
                i = upper + 1
                while i < origin.count, origin[i] == nil { on.insert(i); i += 1 }
                for i in lower...upper where origin[i] == nil { on.insert(i) }
            } else {
                on = [origin.lastIndex { $0.map { $0 < start } ?? false } ?? 0]
            }
            guard let pin = Pin(shown: on) else { return nil }
            return pin.showsAll(of: origin.count) ? nil : pin
        }

        /// What `change` makes of a row of `n` items showing `run` (with
        /// `tucked` blades inside it); nil when it shows the whole row again.
        static func restacking(
            _ run: ClosedRange<Int>, tucked: Set<Int> = [], of n: Int, _ change: Restack
        ) -> Pin? {
            var on = Set(run).subtracting(tucked)
            switch change {
            case .collapse(let side):
                guard on.count > 1, let item = side == .leading ? on.min() : on.max() else {
                    return Pin(start: run.lowerBound, count: run.count, tucked: tucked)
                }
                on.remove(item)
            case .expand(let side):
                if side == .leading {
                    if run.lowerBound > 0 { on.insert(run.lowerBound - 1) }
                } else if run.upperBound < n - 1 {
                    on.insert(run.upperBound + 1)
                }
            case .minimize(let item):
                guard on.count > 1, on.contains(item) else {
                    return Pin(start: run.lowerBound, count: run.count, tucked: tucked)
                }
                on.remove(item)
            }
            guard let pin = Pin(shown: on) else { return nil }
            return pin.showsAll(of: n) ? nil : pin
        }
    }

    /// How much room a stacked row has, as last laid out: what decides
    /// whether one more of its items fits on show (`Pin.restoring`).
    struct Room: Equatable {
        var extent: CGFloat
        var card: CGFloat
        var gap: CGFloat
        var peek: CGFloat
        var items: Int

        /// The extent a row of `items` needs with the items of `pin` on show
        /// at `card` and the rest strips: each run of strips one group, a
        /// gutter between every two groups or cards.
        func needs(_ pin: Pin) -> CGFloat {
            let on = (0..<items).map(pin.shows)
            return PaneLayout.extent(on, card: card, gap: gap, peek: peek)
        }

        func fits(_ pin: Pin) -> Bool { needs(pin) <= extent + 0.5 }
    }

    /// The extent of a row whose items are on show (`on`) at `card`, the
    /// rest strips `peek` wide, with no gap between two strips and a gutter
    /// between every two of its pieces (a card, or a run of strips).
    static func extent(_ on: [Bool], card: CGFloat, gap: CGFloat, peek: CGFloat) -> CGFloat {
        let cards = on.filter { $0 }.count
        return CGFloat(cards) * card + Metrics.blades(on.count - cards, peek: peek)
            + gap * CGFloat(Swift.max(0, pieces(on) - 1))
    }

    /// How many pieces a row of these items is in: each item on show one,
    /// each run of strips one.
    static func pieces(_ on: [Bool]) -> Int {
        var count = 0
        for i in on.indices where on[i] || i == 0 || on[i - 1] { count += 1 }
        return count
    }

    /// What a gutter of `row` dragged to `position` (the gutter's centre, in
    /// points from the row's start) makes of the row — any gutter: a divider,
    /// a grip between cards on show, a grip where the run meets its strips.
    ///
    /// The items before the gutter get the space from the row's start to it,
    /// the items after it the rest. Each side shows as many of its items as
    /// fit at their minimums — nearest the gutter first, and never more than
    /// it had on show when the drag began (`sizes`: each item's size then,
    /// nil for a strip), or one if it had none — and the others are strips
    /// at the row's edge on that side; a side with no room for even one is
    /// all strips, the gutter at their edge, the other side taking the rest.
    /// The item beside the gutter takes up the slack; the others keep their
    /// sizes until the space runs out, and then give way nearest first.
    ///
    /// So a drag only collapses panes and brings out at most one: dragging a
    /// gutter one way tucks the panes on that side away one after another
    /// while the panes on the other side grow — its strips stay strips — and
    /// a strip pulled out by its gutter comes out alone, the other side
    /// giving way. Dragging back undoes exactly that: the row is a function
    /// of where the gutter is, never of how it got there.
    static func dragged<ID>(
        _ row: Row<ID>, boundary: Int, at position: CGFloat, sizes: [CGFloat?]
    ) -> (run: ClosedRange<Int>, tucked: Set<Int>, sizes: [CGFloat]) {
        let n = row.items.count
        func minimum(_ i: Int) -> CGFloat { row.minimums.indices.contains(i) ? row.minimums[i] : 0 }
        func start(_ i: Int) -> CGFloat? { sizes.indices.contains(i) ? sizes[i] : nil }
        let before = Array((0..<boundary).reversed()), after = Array(boundary..<n)
        guard !before.isEmpty, !after.isEmpty else { return (row.run, row.tucked, row.sizes) }
        /// The items of a side that may be on show, nearest the gutter first.
        /// A drag only collapses panes, and brings out at most one: the
        /// side's items on show when the drag began — or, all strips then,
        /// the one beside the gutter, pulled out. Its strips stay strips
        /// where they are: one between the gutter and a pane on show stays a
        /// blade between them.
        func candidates(_ side: [Int]) -> [Int] {
            let on = side.filter { start($0) != nil }
            return on.isEmpty ? [side[0]] : on
        }
        /// The extent `side` needs with `shown` of it on show at their
        /// minimums, the rest strips: from the gutter out, a gutter between
        /// every two of its pieces (a card, or a run of strips).
        func need(_ side: [Int], _ shown: ArraySlice<Int>) -> CGFloat {
            let on = side.map(shown.contains)
            return shown.reduce(0) { $0 + minimum($1) } + Metrics.blades(side.count - shown.count, peek: row.peek)
                + row.gap * CGFloat(Swift.max(0, PaneLayout.pieces(on) - 1))
        }
        /// How many of `side`'s candidates fit on show in `space`.
        func fits(_ side: [Int], _ space: CGFloat) -> Int {
            let shown = candidates(side)
            var count = 0
            while count < shown.count, need(side, shown.prefix(count + 1)) <= space { count += 1 }
            return count
        }

        /// One side, in `space`: what is on show, at what size.
        func fill(_ side: [Int], _ space: CGFloat) -> [Int: CGFloat] {
            let count = fits(side, space)
            guard count > 0 else { return [:] }
            let shown = Array(candidates(side).prefix(count))
            let on = side.map(shown.contains)
            let cards = space - Metrics.blades(side.count - count, peek: row.peek)
                - row.gap * CGFloat(Swift.max(0, PaneLayout.pieces(on) - 1))
            var result: [Int: CGFloat] = [:]
            for i in shown.dropFirst() { result[i] = Swift.max(start(i) ?? minimum(i), minimum(i)) }
            var deficit = minimum(shown[0]) - (cards - result.values.reduce(0, +))
            for i in shown.dropFirst() where deficit > 0 {
                let give = Swift.min(deficit, result[i]! - minimum(i))
                result[i]! -= give
                deficit -= give
            }
            result[shown[0]] = cards - result.values.reduce(0, +)
            return result
        }

        // Each side's extent: up to the gutter — or, a side that is all
        // strips, just its strips, the other side taking the rest. Strips on
        // both sides of the gutter then lie together, with no gutter between.
        var left = position - row.gap / 2, right = row.extent - position - row.gap / 2
        if fits(before, left) == 0 {
            left = Metrics.blades(before.count, peek: row.peek)
            right = row.extent - left - row.gap
            if fill(after, right)[after[0]] == nil { right += row.gap }
        } else if fits(after, right) == 0 {
            right = Metrics.blades(after.count, peek: row.peek)
            left = row.extent - right - row.gap
            if fill(before, left)[before[0]] == nil { left += row.gap }
        }
        let sized = fill(before, left).merging(fill(after, right)) { a, _ in a }
        guard let pin = Pin(shown: sized.keys) else { return (row.run, row.tucked, row.sizes) }
        return (pin.hull, pin.tucked, pin.shown.map { sized[$0] ?? minimum($0) })
    }

    /// A divider between two side-by-side panes (or groups of panes).
    struct Divider<Node, ID: Hashable> {
        /// The binary split this divider belongs to — what a drag on it moves.
        let node: Node
        let direction: Direction
        /// The split node's whole frame.
        let nodeFrame: CGRect
        /// The divider's centre, in points from the leading edge of `nodeFrame`
        /// along `direction`.
        let position: CGFloat
        /// The row the divider is in. A drag that would squeeze a pane past its
        /// minimum collapses the row instead (`Restack.collapse`).
        let row: Row<ID>
        /// How many of the row's items lie before the divider.
        let index: Int
        /// The gutter between the panes either side: where the divider takes
        /// the mouse, and nowhere else.
        var gutter: CGRect = .null

        /// The divider's place in its row, which outlives a change of ratio.
        var id: String { "\(row.items)#\(index)" }

        /// The divider's current position as a fraction of the node.
        var fraction: CGFloat {
            let extent = direction == .horizontal ? nodeFrame.width : nodeFrame.height
            return extent > 0 ? position / extent : 0.5
        }
    }

    /// A grip on a stacked row: between two cards on show, where a drag
    /// resizes the two — and past a card's minimum tucks the outermost card on
    /// that side behind — or at the edge where the run meets the tucked cards
    /// of a row the user collapsed, where a drag out over them brings one back.
    struct StackHandle<ID: Hashable>: Equatable {
        enum Kind: Equatable {
            /// Between run slots `slot` and `slot + 1` (indices into `row.sizes`).
            case between(slot: Int)
            /// At the run's edge on that side.
            case expand(Side)
            /// Beside a run of blades in the middle of the row: the gutter
            /// before item `boundary`.
            case beside(boundary: Int)
        }

        let row: Row<ID>
        let direction: Direction
        /// The stack's frame.
        let frame: CGRect
        /// The grip's centre, in points from the stack's leading edge.
        let position: CGFloat
        let kind: Kind
        /// The gutter the grip sits in — between two cards on show, or
        /// between the run and the strip beside it — where it takes the
        /// mouse, and nowhere else.
        var gutter: CGRect = .null

        /// The grip's place, which outlives a resize of the slots around it.
        var id: String { "\(row.items)#\(row.run)#\(kind)" }
    }

    /// A row that is stacked, for callers that want to know (tests, a11y).
    struct Stack<ID: Hashable>: Equatable {
        let frame: CGRect
        let direction: Direction
        /// The items' leaf ids, in order.
        let items: [[ID]]
        /// The visible run's hull: from the first item on show to the last.
        let run: ClosedRange<Int>
        /// How many items could be on show at once in this space: all of them
        /// for a row the user collapsed that would fit side by side.
        var fits: Int = 0
        /// The items inside `run` that are blades, between items on show.
        var tucked: Set<Int> = []
        /// The room the row was laid out in: what decides whether one more of
        /// its items fits on show.
        var room: Room?

        /// Whether item `index` is on show.
        func shows(_ index: Int) -> Bool { run.contains(index) && !tucked.contains(index) }

        /// The row's collapse as laid out.
        var pin: Pin { Pin(start: run.lowerBound, count: run.count, tucked: tucked) }
    }

    struct Result<V: NSView & Codable & Identifiable> where V.ID: Hashable {
        var leaves: [V.ID: Leaf] = [:]
        var dividers: [Divider<SplitTree<V>.Node, V.ID>] = []
        var stacks: [Stack<V.ID>] = []
        /// The room every row was laid out in — side by side or stacked — by
        /// its panes: what decides whether a pane joining it fits, or others
        /// must give way (`PaneStackState.rowsDidChange`).
        var rooms: [Set<V.ID>: Room] = [:]
        var stackHandles: [StackHandle<V.ID>] = []
        /// The tree as laid out: every side-by-side row's ratios are the ones
        /// on screen, after minimums. A divider drag starts from this (see
        /// `SplitTree.adoptingDisplayedLayout`), so it moves what the user
        /// sees rather than ratios the minimums are overriding. Dividers
        /// name their nodes in THIS tree.
        var displayed: SplitTree<V>.Node?
    }
}

extension PaneLayout {
    /// Lay `root` out in `rect`.
    ///
    /// - Parameter rank: how recently a pane had focus, 0 being the focused one
    ///   (nil: never, or not known). A stack's visible run is built around the
    ///   most recently focused of its items, so focusing a tucked pane — by
    ///   clicking its tab, by `goto_split`, from the sidebar — is what brings
    ///   it forward, and a stack the user is not working in keeps showing what
    ///   they last looked at there.
    /// - Parameter shown: the run a row of these items had when last laid
    ///   out, if it was a stack. The run sticks (`stickyRun`): focusing a
    ///   pane already on show changes nothing, and focusing a strip slides
    ///   the run only as far as it takes to show it.
    static func compute<V>(
        _ root: SplitTree<V>.Node,
        in rect: CGRect,
        metrics: Metrics,
        rank: @escaping (V) -> Int?,
        pin: @escaping (Set<V.ID>) -> Pin? = { _ in nil },
        shares: @escaping (Set<V.ID>) -> [CGFloat]? = { _ in nil },
        shown: @escaping ([[V.ID]]) -> ClosedRange<Int>? = { _ in nil }
    ) -> Result<V> where V.ID: Hashable {
        var engine = Engine<V>(metrics: metrics, rank: rank, pin: pin, shares: shares, shown: shown)
        engine.result.displayed = engine.layout(root, in: rect, tucked: false, clip: nil)
        return engine.result
    }

    /// Every row in `node` (see the type's doc), outermost first, as its
    /// items' leaf ids: what `PaneStackState` keys a row's collapse by.
    static func rows<V>(_ node: SplitTree<V>.Node?) -> [[[V.ID]]] where V.ID: Hashable {
        guard case .split(let split) = node else { return [] }
        func chain(_ node: SplitTree<V>.Node) -> [SplitTree<V>.Node] {
            guard case .split(let inner) = node, inner.direction == split.direction else { return [node] }
            return chain(inner.left) + chain(inner.right)
        }
        let items = chain(.split(split))
        return [items.map { $0.leaves().map(\.id) }] + items.flatMap { rows($0) }
    }

    /// The smallest extent of `node` along `d` with every pane at `minimum`:
    /// side by side, or — with `stacking` — with rows that don't fit stacked.
    /// No gaps: this is what a divider move clamps against, and the gaps are
    /// the layout's to make room for.
    static func minimumExtent<V>(
        _ node: SplitTree<V>.Node, along d: Direction, minimum: CGSize, stacking: Bool,
        pin: @escaping (Set<V.ID>) -> Pin? = { _ in nil }
    ) -> CGFloat {
        let engine = Engine<V>(
            metrics: Metrics(gap: 0, peek: Metrics.peek, minimumPaneSize: minimum),
            rank: { _ in nil },
            pin: pin,
            shares: { _ in nil },
            shown: { _ in nil })
        return stacking ? engine.compact(node, along: d) : engine.comfortable(node, along: d)
    }

    /// Distribute `available` in proportion to `wanted`, giving no item less than
    /// its entry in `minimums`: an item that would fall below its minimum is
    /// pinned there and the rest share what is left, again in proportion.
    ///
    /// The caller guarantees `minimums` fit in `available`.
    static func waterFill(_ wanted: [CGFloat], minimums: [CGFloat], available: CGFloat) -> [CGFloat] {
        var sizes = Array(repeating: CGFloat(0), count: wanted.count)
        var pinned = Array(repeating: false, count: wanted.count)
        while true {
            let pinnedTotal = zip(sizes, pinned).reduce(0) { $0 + ($1.1 ? $1.0 : 0) }
            let free = wanted.indices.filter { !pinned[$0] }
            guard !free.isEmpty else { return sizes }
            let wantedTotal = free.reduce(0) { $0 + Swift.max(wanted[$1], 0) }
            for i in free {
                let share = wantedTotal > 0 ? Swift.max(wanted[i], 0) / wantedTotal : 1 / CGFloat(free.count)
                sizes[i] = (available - pinnedTotal) * share
            }
            let under = free.filter { sizes[$0] < minimums[$0] }
            if under.isEmpty { return sizes }
            for i in under {
                sizes[i] = minimums[i]
                pinned[i] = true
            }
        }
    }

    /// Which items of a stack are on show: the most recently focused one, grown
    /// to `count` items toward whichever neighbor had focus more recently (to the
    /// trailing side on a tie, so a stack nobody has focused shows its first
    /// items).
    /// `panes` (in tree order) in the order to paint them, bottom first:
    /// by `Leaf.elevation`, ties in tree order.
    static func paintOrder<V: Identifiable>(_ panes: [V], _ leaves: [V.ID: Leaf]) -> [V] {
        panes.enumerated().sorted { a, b in
            let x = leaves[a.element.id]?.elevation ?? [], y = leaves[b.element.id]?.elevation ?? []
            if x.lexicographicallyPrecedes(y) { return true }
            if y.lexicographicallyPrecedes(x) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Which items of a stack are on show, given the run it showed when last
    /// laid out (`before`): that run again while it is the same size, unless
    /// the FOCUSED pane (rank 0) or a featured one (below 0) is in the row
    /// and not on show — then slid just far enough to show it. So focusing a
    /// pane on show never moves a card (it used to re-centre the run on it,
    /// bringing a strip out), focusing a strip moves the fewest, and focusing
    /// a pane in ANOTHER row moves nothing here. (A row slid to show its own
    /// most recently focused item: where a side pane had made that one a
    /// strip, putting the caret anywhere else brought it back out and sent
    /// the side pane into a strip.) With no run before, or one of another
    /// size (the window grew or shrank past a card), `visibleRun`.
    static func stickyRun(_ before: ClosedRange<Int>?, ranks: [Int?], count: Int) -> ClosedRange<Int> {
        let n = ranks.count
        let count = Swift.min(Swift.max(count, 1), n)
        guard let before, before.count == count, before.lowerBound >= 0, before.upperBound < n else {
            return visibleRun(ranks: ranks, count: count)
        }
        let key = ranks.map { $0 ?? Int.max }
        guard let front = key.indices.min(by: { key[$0] < key[$1] }), key[front] <= 0,
              !before.contains(front)
        else { return before }
        return front < before.lowerBound ? front...(front + count - 1) : (front - count + 1)...front
    }

    static func visibleRun(ranks: [Int?], count: Int) -> ClosedRange<Int> {
        let n = ranks.count
        guard n > 0 else { return 0...0 }
        let count = Swift.min(Swift.max(count, 1), n)
        let key = ranks.map { $0 ?? Int.max }
        var front = 0
        for i in key.indices where key[i] < key[front] { front = i }
        var start = front, end = front
        while end - start + 1 < count {
            let before = start > 0 ? key[start - 1] : nil
            let after = end < n - 1 ? key[end + 1] : nil
            switch (before, after) {
            case let (b?, a?): if a <= b { end += 1 } else { start -= 1 }
            case (_?, nil): start -= 1
            default: end += 1
            }
        }
        return start...end
    }
}

private extension PaneLayout {
    struct Engine<V: NSView & Codable & Identifiable> where V.ID: Hashable {
        typealias Node = SplitTree<V>.Node

        let metrics: Metrics
        let rank: (V) -> Int?
        let pin: (Set<V.ID>) -> Pin?
        let shares: (Set<V.ID>) -> [CGFloat]?
        let shown: ([[V.ID]]) -> ClosedRange<Int>?
        var result = Result<V>()
        /// The elevation of the card being laid out, in each stack it is in.
        var elevation: [Int] = []

        init(
            metrics: Metrics,
            rank: @escaping (V) -> Int?,
            pin: @escaping (Set<V.ID>) -> Pin?,
            shares: @escaping (Set<V.ID>) -> [CGFloat]?,
            shown: @escaping ([[V.ID]]) -> ClosedRange<Int>?
        ) {
            self.metrics = metrics
            self.rank = rank
            self.pin = pin
            self.shares = shares
            self.shown = shown
        }

        // MARK: Sizes

        func minimum(along d: Direction) -> CGFloat {
            d == .horizontal ? metrics.minimumPaneSize.width : metrics.minimumPaneSize.height
        }

        /// The items of the same-direction chain rooted at `node`, with each
        /// one's share of the chain.
        func items(_ node: Node, along d: Direction, share: CGFloat = 1) -> [(node: Node, share: CGFloat)] {
            if case .split(let split) = node, split.direction.layoutDirection == d {
                let ratio = CGFloat(split.ratio)
                return items(split.left, along: d, share: share * ratio)
                    + items(split.right, along: d, share: share * (1 - ratio))
            }
            return [(node, share)]
        }

        /// The smallest extent along `d` that shows every pane of `node` side by
        /// side at its minimum.
        func comfortable(_ node: Node, along d: Direction) -> CGFloat {
            guard case .split(let split) = node else { return minimum(along: d) }
            if split.direction.layoutDirection == d {
                let row = items(node, along: d)
                if let pin = pinned(row.map(\.node)) {
                    // Collapsed by the user: its cards on show, and blades.
                    let card = row.map { compact($0.node, along: d) }.max() ?? 0
                    return PaneLayout.extent(
                        row.indices.map(pin.shows), card: card, gap: metrics.gap, peek: metrics.peek)
                }
                return row.reduce(0) { $0 + comfortable($1.node, along: d) }
                    + metrics.gap * CGFloat(row.count - 1)
            }
            return Swift.max(comfortable(split.left, along: d), comfortable(split.right, along: d))
        }

        /// The smallest extent along `d` that `node` fits in when its rows may stack.
        func compact(_ node: Node, along d: Direction) -> CGFloat {
            guard case .split(let split) = node else { return minimum(along: d) }
            if split.direction.layoutDirection == d {
                let row = items(node, along: d)
                let widest = row.map { compact($0.node, along: d) }.max() ?? 0
                return widest + Metrics.blades(row.count - 1, peek: metrics.peek)
                    + (row.count > 1 ? metrics.gap : 0)
            }
            return Swift.max(compact(split.left, along: d), compact(split.right, along: d))
        }

        /// The row's ids, item by item.
        func ids(_ row: [Node]) -> [[V.ID]] {
            row.map { $0.leaves().map(\.id) }
        }

        /// The pin of a row the user collapsed, if it still collapses it.
        func pinned(_ row: [Node]) -> Pin? {
            guard row.count > 1, let pin = pin(Set(ids(row).joined())), !pin.showsAll(of: row.count) else { return nil }
            let count = Swift.min(Swift.max(1, pin.count), row.count)
            let start = Swift.min(Swift.max(pin.start, 0), row.count - count)
            return Pin(start: start, count: count, tucked: Set(pin.tucked.map { $0 - pin.start + start }))
        }

        // MARK: Layout

        @discardableResult
        mutating func layout(_ node: Node, in rect: CGRect, tucked: Bool, clip: CGRect?) -> Node {
            switch node {
            case .leaf(let view):
                result.leaves[view.id] = Leaf(
                    frame: rect.integral(),
                    isTucked: tucked,
                    tab: nil,
                    tabAxis: nil,
                    elevation: elevation,
                    clip: clip)
                return node

            case .split(let split):
                let d = split.direction.layoutDirection
                let row = items(node, along: d)
                let extent = d == .horizontal ? rect.width : rect.height
                let gaps = metrics.gap * CGFloat(row.count - 1)
                let comfortableTotal = row.reduce(0) { $0 + comfortable($1.node, along: d) } + gaps
                let compactTotal = row.reduce(0) { $0 + compact($1.node, along: d) } + gaps
                result.rooms[Set(row.flatMap { $0.node.leaves().map(\.id) })] = room(
                    row.map(\.node), extent: extent, along: d)

                if pinned(row.map(\.node)) == nil, comfortableTotal <= extent || compactTotal <= extent {
                    // Side by side. Prefer every pane at full size; only when
                    // that can't fit may a nested row give way and stack.
                    let minimums = row.map {
                        comfortableTotal <= extent ? comfortable($0.node, along: d) : compact($0.node, along: d)
                    }
                    let available = extent - gaps
                    let sizes = PaneLayout.waterFill(
                        row.map { $0.share * available }, minimums: minimums, available: available)
                    var spans: [CGRect] = []
                    var offset: CGFloat = 0
                    for size in sizes {
                        spans.append(rect.span(along: d, from: offset, length: size))
                        offset += size + metrics.gap
                    }
                    var index = 0
                    let shown = Row(
                        items: ids(row.map(\.node)), run: 0...(row.count - 1), sizes: sizes,
                        start: d == .horizontal ? rect.minX : rect.minY, extent: extent,
                        minimums: minimums, gap: metrics.gap, peek: metrics.peek)
                    return layoutChain(node, along: d, spans: spans, index: &index, row: shown,
                                       tucked: tucked, clip: clip).node
                } else {
                    let fitsSideBySide = comfortableTotal <= extent || compactTotal <= extent
                    var laidOut = layoutStack(row.map(\.node), in: rect, along: d, tucked: tucked, clip: clip,
                                              fitsSideBySide: fitsSideBySide)
                    return rebuilding(node, along: d, items: &laidOut)
                }
            }
        }

        /// Walk the binary chain of a side-by-side row, laying each item out in
        /// its span and recording a divider for every split in the chain.
        /// Returns the frame the chain node covers, and the node with the ratios
        /// it was laid out at.
        mutating func layoutChain(
            _ node: Node, along d: Direction, spans: [CGRect], index: inout Int,
            row: Row<V.ID>, tucked: Bool, clip: CGRect?
        ) -> (frame: CGRect, node: Node) {
            guard case .split(let split) = node, split.direction.layoutDirection == d else {
                let span = spans[index]
                index += 1
                return (span, layout(node, in: span, tucked: tucked, clip: clip))
            }
            let left = layoutChain(split.left, along: d, spans: spans, index: &index, row: row, tucked: tucked, clip: clip)
            let before = index
            let right = layoutChain(split.right, along: d, spans: spans, index: &index, row: row, tucked: tucked, clip: clip)
            let frame = left.frame.union(right.frame)
            let centre = d == .horizontal
                ? (left.frame.maxX + right.frame.minX) / 2
                : (left.frame.maxY + right.frame.minY) / 2
            let start = d == .horizontal ? frame.minX : frame.minY
            let extent = d == .horizontal ? frame.width : frame.height
            let displayed = Node.split(.init(
                direction: split.direction,
                ratio: extent > 0 ? Double((centre - start) / extent) : split.ratio,
                left: left.node,
                right: right.node))
            // A tucked row's dividers are under the cards in front of it.
            if !tucked {
                // The gutter, in whole points as the panes are (`integral`).
                let gutter = d == .horizontal
                    ? CGRect(x: left.frame.maxX.rounded(), y: frame.minY.rounded(),
                             width: Swift.max(0, right.frame.minX.rounded() - left.frame.maxX.rounded()),
                             height: frame.maxY.rounded() - frame.minY.rounded())
                    : CGRect(x: frame.minX.rounded(), y: left.frame.maxY.rounded(),
                             width: frame.maxX.rounded() - frame.minX.rounded(),
                             height: Swift.max(0, right.frame.minY.rounded() - left.frame.maxY.rounded()))
                result.dividers.append(.init(
                    node: displayed, direction: d, nodeFrame: frame, position: centre - start,
                    row: row, index: before, gutter: gutter))
            }
            return (frame, displayed)
        }

        /// `node`'s same-direction chain with its items replaced, in order, by
        /// `items` (consumed from the front); the chain's own ratios are kept.
        func rebuilding(_ node: Node, along d: Direction, items: inout [Node]) -> Node {
            guard case .split(let split) = node, split.direction.layoutDirection == d else {
                return items.removeFirst()
            }
            let left = rebuilding(split.left, along: d, items: &items)
            let right = rebuilding(split.right, along: d, items: &items)
            return .split(.init(direction: split.direction, ratio: split.ratio, left: left, right: right))
        }

        /// The room a row of `row` has in `extent`, as a stack would lay it
        /// out: cards no smaller than its largest item's minimum, strips as
        /// wide as `layoutStack` makes them.
        func room(_ row: [Node], extent: CGFloat, along d: Direction) -> Room {
            let n = row.count
            let card = row.map { compact($0, along: d) }.max() ?? minimum(along: d)
            let peek = Swift.max(
                Metrics.minimumPeek,
                Swift.min(metrics.peek, ((extent - card - CGFloat(Swift.min(n - 1, 2)) * metrics.gap)
                    / CGFloat(Swift.max(1, n - 1))).rounded(.down)))
            return Room(extent: extent, card: card, gap: metrics.gap, peek: peek, items: n)
        }

        /// A row that doesn't fit, or that the user collapsed: as many items
        /// side by side as fit, the rest blades (`Metrics.bladeGap`: none
        /// between two strips) — at the row's edges, and, in a row the user
        /// collapsed, between the cards on show where the user left them.
        /// Every piece of the row (a card, or a run of blades) is separated
        /// from the next by the same gutter as panes side by side
        /// (`Metrics.gap`); that is where the grips live.
        ///
        /// What shows: the items the user has on show (the pin's, or every
        /// item of a row that stacked for want of room), and when not all of
        /// them fit, the longest stretch of them around the focus that does
        /// (`stickyRun`). The ones left out for want of room are strips at
        /// the row's edges — only the user puts a blade in its middle.
        mutating func layoutStack(
            _ row: [Node], in rect: CGRect, along d: Direction, tucked: Bool, clip: CGRect?,
            fitsSideBySide: Bool
        ) -> [Node] {
            var laidOut: [Node] = []
            let n = row.count
            let gap = metrics.gap
            let extent = d == .horizontal ? rect.width : rect.height
            // No card smaller than the largest item's minimum.
            let card = row.map { compact($0, along: d) }.max() ?? minimum(along: d)
            /// Gutters between the run and its edge strips, for `strips` of
            /// them: at most one on each side. Before the run is placed, the
            /// most it could need.
            func stripGutters(_ strips: Int) -> CGFloat { CGFloat(Swift.min(strips, 2)) * gap }
            let peek = Swift.max(
                Metrics.minimumPeek,
                Swift.min(metrics.peek, ((extent - card - stripGutters(n - 1)) / CGFloat(n - 1)).rounded(.down)))
            /// The extent `onShow` cards in one run need with the rest as strips.
            func needed(_ onShow: Int) -> CGFloat {
                Metrics.blades(n - onShow, peek: peek) + stripGutters(n - onShow)
                    + CGFloat(onShow) * card + CGFloat(onShow - 1) * gap
            }
            let pin = pinned(row)
            var fits = 1
            while fits + 1 < n, needed(fits + 1) <= extent {
                fits += 1
            }
            // The items the user has on show: the pin's, or all of them.
            let candidates = pin?.shown ?? Array(0..<n)
            let ranks = row.map { node in node.leaves().compactMap(rank).min() }
            let before = shown(ids(row))
            // The run as last laid out, among the candidates: it sticks.
            let previous: ClosedRange<Int>? = before.flatMap { hull in
                guard let lo = candidates.firstIndex(of: hull.lowerBound),
                      let hi = candidates.lastIndex(of: hull.upperBound), lo <= hi
                else { return nil }
                return lo...hi
            }
            /// The items on show when `k` of the candidates are.
            func window(_ k: Int) -> [Int] {
                let part = PaneLayout.stickyRun(previous, ranks: candidates.map { ranks[$0] }, count: k)
                return part.map { candidates[$0] }
            }
            var count: Int
            if pin != nil {
                // The user's row, or — in a window too small for all of it —
                // the part of it around the pane last focused there.
                count = candidates.count
                while count > 1,
                      PaneLayout.extent((0..<n).map(Set(window(count)).contains), card: card, gap: gap, peek: peek)
                        > extent + 0.5 {
                    count -= 1
                }
            } else {
                count = Swift.min(fits, n - 1)
            }
            if fitsSideBySide { fits = n }
            let onShow = window(count)
            let on = (0..<n).map(Set(onShow).contains)
            let run = onShow.first!...onShow.last!
            let blades = Set(run).subtracting(onShow)

            // The run's slots: equal, or as the user sized them (`shares`), never
            // under a card's minimum. In whole points, so a card that moves to a
            // slot of the same size is not resized by rounding.
            let runSpace = (extent - Metrics.blades(n - count, peek: peek)
                - CGFloat(PaneLayout.pieces(on) - 1) * gap).rounded(.down)
            let wanted = shares(Set(ids(row).joined())).flatMap { $0.count == count ? $0 : nil }
                ?? Array(repeating: 1 / CGFloat(count), count: count)
            var slots = PaneLayout.waterFill(
                wanted.map { $0 * runSpace },
                minimums: Array(repeating: Swift.min(card, runSpace / CGFloat(count)), count: count),
                available: runSpace
            ).map { Swift.max(1, $0.rounded(.down)) }
            slots[count - 1] = Swift.max(1, runSpace - slots.dropLast().reduce(0, +))

            // Where each item starts, piece by piece: a gutter between every
            // two pieces, none between two blades.
            let blade = peek + Metrics.bladeGap
            var offsets = [CGFloat](repeating: 0, count: n)
            var slotOf = [Int](repeating: 0, count: n)
            do {
                var x: CGFloat = 0, slot = 0
                for i in 0..<n {
                    if i > 0, on[i] || on[i - 1] { x += gap }
                    offsets[i] = x
                    if on[i] {
                        slotOf[i] = slot
                        x += slots[slot]
                        slot += 1
                    } else {
                        // A blade is the size of the slot it leans toward:
                        // the card after it, or (past the run) the last.
                        slotOf[i] = i > run.upperBound ? count - 1 : onShow.firstIndex { $0 > i }!
                        x += blade
                    }
                }
            }
            let end = d == .horizontal ? rect.maxX : rect.maxY
            for (i, item) in row.enumerated() {
                let size = slots[slotOf[i]]
                let offset = offsets[i]
                let frame = rect.span(along: d, from: offset, length: size)
                let isTucked = !on[i]
                // A blade past the run leans back toward it; every other
                // blade — at the leading edge, or between cards — leans
                // toward the card after it.
                let leads = i < run.upperBound
                // Past the run, cards run off the stack's far end; draw only
                // the part inside it.
                var childClip = clip
                if i > run.upperBound {
                    let u = PaneLayout.unbounded
                    let inside = d == .horizontal
                        ? CGRect(x: -u, y: -u, width: end + u, height: 2 * u)
                        : CGRect(x: -u, y: -u, width: 2 * u, height: end + u)
                    childClip = childClip.map { $0.intersection(inside) } ?? inside
                }
                // The run on top; blades lower the farther they are from the
                // card they lean toward.
                elevation.append(on[i] ? 2 * n + i : leads ? i : 2 * n - 1 - i)
                laidOut.append(layout(item, in: frame, tucked: tucked || isTucked, clip: childClip))
                elevation.removeLast()
                guard isTucked else { continue }
                // The sliver that shows, across every pane in the card. It
                // replaces a tab from a stack nested inside the card: that one
                // is under this card's neighbours now.
                // A blade with another between it and the card it leans
                // toward reaches under that one by `bladeTuck`.
                let tuck = (leads ? i + 1 < n && !on[i + 1] : i > 0 && !on[i - 1]) ? Metrics.bladeTuck : 0
                let shown = Swift.min(peek, size)
                let tabSpan = leads
                    ? rect.span(along: d, from: offset, length: shown + tuck)
                    : rect.span(along: d, from: offset - tuck, length: shown + tuck)
                for leaf in item.leaves() {
                    guard var placed = result.leaves[leaf.id] else { continue }
                    // The card, widened along the stack by the tuck, so the
                    // reach back toward the run is not cut off by it.
                    let reach = d == .horizontal
                        ? placed.frame.insetBy(dx: -tuck, dy: 0)
                        : placed.frame.insetBy(dx: 0, dy: -tuck)
                    let tab = reach.intersection(tabSpan)
                    let shows = !tab.isNull && !tab.isEmpty
                    placed.tab = shows ? tab.integral() : nil
                    placed.tabAxis = shows ? d : nil
                    // A blade is drawn as its sliver alone: nothing of it
                    // lies under a card on show, so a glass card never shows
                    // one through itself.
                    placed.isSliver = shows
                    placed.stripLeads = shows ? leads : nil
                    result.leaves[leaf.id] = placed
                }
            }
            let items = ids(row)
            result.stacks.append(.init(
                frame: rect, direction: d, items: items, run: run, fits: fits, tucked: blades,
                room: Room(extent: extent, card: card, gap: gap, peek: peek, items: n)))

            // Grips, on a stack that shows, in every gutter: between two cards
            // on show, where the run meets its edge strips — whether the user
            // collapsed the row or it stacked for want of room, and with room
            // to widen it or not: without, pulling it slides the run along
            // (`BaseTerminalController.splitDidDragStack`) — and either side
            // of a run of blades in the middle of the row.
            guard !tucked else { return laidOut }
            let shown = Row(
                items: items, run: run, tucked: blades, sizes: slots,
                start: d == .horizontal ? rect.minX : rect.minY, extent: extent,
                minimums: Array(repeating: card, count: n), gap: gap, peek: peek)
            /// The gutter from `from` to `from + gap`, across the stack.
            func gutter(at from: CGFloat) -> CGRect {
                rect.span(along: d, from: from.rounded(), length: (from + gap).rounded() - from.rounded())
                    .integral()
            }
            for i in 1..<n where on[i] || on[i - 1] {
                let kind: StackHandle<V.ID>.Kind = if on[i] && on[i - 1] {
                    .between(slot: slotOf[i - 1])
                } else if i == run.lowerBound {
                    .expand(.leading)
                } else if i - 1 == run.upperBound {
                    .expand(.trailing)
                } else {
                    .beside(boundary: i)
                }
                result.stackHandles.append(.init(
                    row: shown, direction: d, frame: rect, position: offsets[i] - gap / 2, kind: kind,
                    gutter: gutter(at: offsets[i] - gap)))
            }
            return laidOut
        }
    }
}

extension SplitTree.Direction {
    var layoutDirection: PaneLayout.Direction {
        switch self {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }
}

private extension CGRect {
    /// The slice of this rect from `offset` to `offset + length` along `d`
    /// (offsets from the rect's own leading edge), spanning it across.
    func span(along d: PaneLayout.Direction, from offset: CGFloat, length: CGFloat) -> CGRect {
        switch d {
        case .horizontal: CGRect(x: minX + offset, y: minY, width: length, height: height)
        case .vertical: CGRect(x: minX, y: minY + offset, width: width, height: length)
        }
    }

    /// Whole points, without growing past where the next pane starts the way
    /// `CGRect.integral` would.
    func integral() -> CGRect {
        CGRect(x: minX.rounded(), y: minY.rounded(),
               width: (maxX.rounded() - minX.rounded()), height: (maxY.rounded() - minY.rounded()))
    }
}
