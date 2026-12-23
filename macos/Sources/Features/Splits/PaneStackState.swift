import Foundation
import QuartzCore

/// What decides which panes of a stacked row are on show (`PaneLayout`):
/// the window's pane focus history, and the rows the user collapsed.
///
/// Bringing a tucked pane forward is not an operation of its own: it is
/// FOCUSING the pane, however that happens (a click on its tab, `goto_split`,
/// the pane sidebar, `ghoztty://focus/…`): that pane comes on show, and no
/// other — the blades between it and the panes on show stay blades, in the
/// middle of the row (`PaneLayout.Pin`). A row the user is not working in
/// keeps showing the panes they last looked at there.
///
/// Saved with the window (`Persisted`), so a relaunch puts every blade back.
final class PaneStackState: ObservableObject {
    /// Pane ids, most recently focused first.
    @Published private(set) var recency: [UUID] = []

    /// Rows the user collapsed, by the set of panes in each. A set, not the
    /// row's order, so swapping two of its panes keeps the row collapsed.
    @Published private(set) var pins: [Set<UUID>: PaneLayout.Pin] = [:]

    /// How the user sized the slots of a stacked row's run, as shares of it,
    /// by the row's panes. Ignored when the run has a different number of
    /// slots (the window grew or shrank past a card).
    @Published private(set) var shares: [Set<UUID>: [CGFloat]] = [:]

    /// Each pinned row's items in order, so a focus change knows which way to
    /// slide it. Kept by the layout, which is what knows the order.
    private var pinnedItems: [Set<UUID>: [[UUID]]] = [:]

    /// How many panes are remembered: far more than a window can hold.
    static let capacity = 64

    /// A pane opened BESIDE the one with the caret, without taking it — an
    /// agent's `+split --view`, a banner link's side pane. It was asked for, so
    /// it comes on show: it outranks even the focused pane in a row that has
    /// no room for all of it (`ranks`), other panes minimize to make room, and
    /// when even that is not enough the focused pane becomes the strip — and
    /// KEEPS the caret, which stays where it was rather than moving onto a
    /// strip. It used to be born a strip nobody noticed. Cleared by the next
    /// change of focus, after which the row is the focus history's again.
    @Published private(set) var featured: UUID?

    func feature(_ id: UUID) {
        featured = id
    }

    /// The layout's ranks (`PaneLayout.compute`): 0 for the focused pane,
    /// 1 for the one before it, …, and the featured pane ahead of all of them.
    var ranks: [UUID: Int] {
        var ranks = Dictionary(uniqueKeysWithValues: recency.enumerated().map { ($1, $0) })
        if let featured { ranks[featured] = -1 }
        return ranks
    }

    func noteFocus(_ id: UUID) {
        if featured != nil, recency.first != id { featured = nil }
        bringOnShow(id, in: Array(pinnedItems.keys))
        guard recency.first != id else { return }
        recency = Self.noting(id, in: recency)
    }

    /// A pane minimized in a collapsed row (one of `keys`) comes back, and
    /// no other: it comes on show where it is, the space shared out evenly,
    /// and the blades between it and the panes on show stay blades
    /// (`Pin.restoring`). Only when the row has no room for it does a pane
    /// on show give way: the one used least recently, swept to the row's
    /// edge (`sweepToEdge`). A pane already on show stays put, even when the
    /// window is too small to show all of the row: the layout shows the part
    /// around the focus.
    private func bringOnShow(_ id: UUID, in keys: [Set<UUID>]) {
        for key in keys where key.contains(id) {
            guard let pin = pins[key], let items = pinnedItems[key],
                  let index = items.firstIndex(where: { $0.contains(id) }),
                  !pin.shows(index)
            else { continue }
            let rank = itemRank(items)
            let made = if let room = room[key], room.items == items.count {
                pin.restoringGivingWay(index, of: items.count, fits: room.fits, rank: rank)
            } else {
                pin.restoringGivingWay(
                    index, of: items.count, fits: { [most = pin.shown.count + 1] in $0.shown.count <= most },
                    rank: rank)
            }
            if made.pin?.shown.count != pin.shown.count { shares[key] = nil }
            pins[key] = made.pin
            if made.pin == nil { pinnedItems[key] = nil }
            if let restored = made.pin { sweepToEdge(items, gaveWay: made.gaveWay, showing: restored) }
        }
    }

    /// How recently each of a row's items had focus: its panes' best rank.
    private func itemRank(_ items: [[UUID]]) -> (Int) -> Int? {
        let ranks = Dictionary(uniqueKeysWithValues: recency.enumerated().map { ($1, $0) })
        return { index in items.indices.contains(index) ? items[index].compactMap { ranks[$0] }.min() : nil }
    }

    /// Moves a row's items into a new order — `order[new]` is the item's
    /// index in `items` — in the window's tree, which this state does not
    /// own: the controller sets it (`BaseTerminalController.sweepRow`).
    /// Held weakly by whoever sets it: it must not capture the controller.
    var sweep: ((_ items: [[UUID]], _ order: [Int]) -> Void)?

    /// The items of a row (`items`, showing `pin`) that gave way to make
    /// room are swept to its edge, beside the panes on show, with the
    /// strips already there (`Pin.sweeping`). The tree change that moves
    /// them comes back through `rowsDidChange`, which carries the pin by the
    /// panes, so they are strips at the edge from then on.
    private func sweepToEdge(_ items: [[UUID]], gaveWay: [Int], showing pin: PaneLayout.Pin) {
        guard !gaveWay.isEmpty else { return }
        let order = PaneLayout.Pin.sweeping(gaveWay, on: Set(pin.shown), of: items.count).order
        guard order != Array(items.indices) else { return }
        sweep?(items, order)
    }

    /// Every row's room as last laid out on screen, side by side or stacked,
    /// by its panes (`PaneLayout.Result.rooms`): whether a pane joining a row
    /// fits beside the others.
    private var rowRooms: [Set<UUID>: PaneLayout.Room] = [:]

    func noteRooms(_ rooms: [Set<UUID>: PaneLayout.Room]) {
        rowRooms = rooms
    }

    /// Panes that joined the window landed in a row that has no room for
    /// them beside the panes it showed (a split, an agent's side pane, a
    /// restore into it): what the user asked for is on show, so panes on show
    /// give way — the ones used least recently, never the new ones or the
    /// focused one — and are swept to the row's edge. A row that did not fit
    /// before either (a window too small for it) is left to the layout.
    private func makeRoom(forArrivalsFrom old: [[[UUID]]], to new: [[[UUID]]], pinsBefore: [Set<UUID>: PaneLayout.Pin]) {
        let before = Set(old.flatMap { $0.joined() })
        for row in new where row.count > 1 {
            let key = Set(row.joined())
            let arrived = key.subtracting(before)
            guard !arrived.isEmpty, let roomBefore = rowRooms[key.subtracting(arrived)] else { continue }
            let oldOn = pinsBefore[key.subtracting(arrived)]
                .map { Set($0.shown) } ?? Set(0..<roomBefore.items)
            guard let oldPin = PaneLayout.Pin(shown: oldOn), roomBefore.fits(oldPin) else { continue }
            var room = roomBefore
            room.items = row.count
            let on = pins[key].map { Set($0.shown) } ?? Set(row.indices)
            guard let pin = PaneLayout.Pin(shown: on), !room.fits(pin) else { continue }
            var keep = Set(row.indices.filter { !Set(row[$0]).isDisjoint(with: arrived) })
            for id in [recency.first, featured].compactMap({ $0 }) {
                if let i = row.firstIndex(where: { $0.contains(id) }) { keep.insert(i) }
            }
            let made = PaneLayout.Pin.makingRoom(on: on, keep: keep, fits: room.fits, rank: itemRank(row))
            guard !made.gaveWay.isEmpty, let pinned = PaneLayout.Pin(shown: made.on) else { continue }
            pins[key] = pinned
            pinnedItems[key] = row
            shares[key] = nil
            self.room[key] = room
            sweepToEdge(row, gaveWay: made.gaveWay, showing: pinned)
        }
    }

    /// 0 for the focused pane, 1 for the one before it, …; nil if never focused.
    func rank(of id: UUID) -> Int? {
        recency.firstIndex(of: id)
    }

    func pin(for row: Set<UUID>) -> PaneLayout.Pin? {
        pins[row]
    }

    /// Collapse or widen a row (a divider or stack grip dragged), as many
    /// times over as `times` (a drag that goes on squeezing).
    func restack(_ row: PaneLayout.Row<UUID>, _ change: PaneLayout.Restack, times: Int = 1) {
        let key = row.key
        // Rows nest (a column is one item of the row beside it), and each
        // keeps its own collapse. A row that only partly overlaps this one
        // is one its panes have left: that pin is stale.
        for other in pins.keys where !other.isDisjoint(with: key)
            && !other.isSubset(of: key) && !other.isSuperset(of: key) {
            pins[other] = nil
            pinnedItems[other] = nil
        }
        var run = row.run, tucked = row.tucked
        // The panes still on show keep the sizes they had; a pane coming
        // back gets an average slot.
        var sizes: [Int: CGFloat] = row.sizes.count == row.shown.count
            ? Dictionary(uniqueKeysWithValues: zip(row.shown, row.sizes)) : [:]
        var pin: PaneLayout.Pin?
        for _ in 0..<Swift.max(1, times) {
            pin = PaneLayout.Pin.restacking(run, tucked: tucked, of: row.items.count, change)
            guard let next = pin else { break }
            run = next.hull
            tucked = next.tucked
        }
        pins[key] = pin
        pinnedItems[key] = pin == nil ? nil : row.items
        shares[key] = pin.flatMap { pin in
            guard !sizes.isEmpty else { return nil }
            let average = sizes.values.reduce(0, +) / CGFloat(sizes.count)
            for i in pin.shown where sizes[i] == nil { sizes[i] = average }
            let kept = pin.shown.map { sizes[$0]! }
            let total = kept.reduce(0, +)
            return total > 0 ? kept.map { $0 / total } : nil
        }
    }

    /// The row as a gutter drag leaves it (`PaneLayout.dragged`): `run`
    /// on show at `sizes` but for its `tucked` blades, the rest strips. All
    /// of it on show is no collapse at all (the tree's ratios size it).
    func show(_ row: PaneLayout.Row<UUID>, run: ClosedRange<Int>, tucked: Set<Int> = [], sizes: [CGFloat]) {
        let key = row.key
        for other in pins.keys where !other.isDisjoint(with: key)
            && !other.isSubset(of: key) && !other.isSuperset(of: key) {
            pins[other] = nil
            pinnedItems[other] = nil
        }
        let pin = PaneLayout.Pin(start: run.lowerBound, count: run.count, tucked: tucked)
        guard !pin.showsAll(of: row.items.count) else {
            if pins[key] != nil { pins[key] = nil }
            if shares[key] != nil { shares[key] = nil }
            pinnedItems[key] = nil
            return
        }
        let total = sizes.reduce(0, +)
        let new = total > 0 ? sizes.map { $0 / total } : nil
        if pins[key] != pin { pins[key] = pin }
        if shares[key] != new { shares[key] = new }
        pinnedItems[key] = row.items
    }

    /// One row's collapse and slot sizes, as a drag found them: every step
    /// of the drag is replayed from this, so dragging back undoes what
    /// dragging forward did.
    struct Snapshot {
        fileprivate let pin: PaneLayout.Pin?
        fileprivate let shares: [CGFloat]?
        fileprivate let items: [[UUID]]?
    }

    func snapshot(_ row: Set<UUID>) -> Snapshot {
        Snapshot(pin: pins[row], shares: shares[row], items: pinnedItems[row])
    }

    func restore(_ row: Set<UUID>, _ snapshot: Snapshot) {
        if pins[row] != snapshot.pin { pins[row] = snapshot.pin }
        if shares[row] != snapshot.shares { shares[row] = snapshot.shares }
        pinnedItems[row] = snapshot.items
    }

    /// Every row's collapse, slot sizes and order: what an undo puts back
    /// along with the tree it was taken with.
    struct Saved {
        fileprivate let pins: [Set<UUID>: PaneLayout.Pin]
        fileprivate let shares: [Set<UUID>: [CGFloat]]
        fileprivate let items: [Set<UUID>: [[UUID]]]
        fileprivate let room: [Set<UUID>: PaneLayout.Room]
    }

    var saved: Saved { Saved(pins: pins, shares: shares, items: pinnedItems, room: room) }

    func restore(_ saved: Saved) {
        if pins != saved.pins { pins = saved.pins }
        if shares != saved.shares { shares = saved.shares }
        pinnedItems = saved.items
        room = saved.room
    }

    /// A drag on a divider or stack grip is under way. Nothing slides or fades
    /// while one is (`PaneStageView.apply`): the hand is moving the layout,
    /// and every card follows it, step by step.
    /// Published: the grid settles a drag's glide when it ends.
    @Published var isGesturing = false

    /// The pane sidebar's column is about to change by `dx` (collapse/expand,
    /// hide/show) — the grid moves by that much. The stage glides its cards
    /// from where they are on screen to where the new size puts them, as it
    /// does when a strip comes out, rather than snapping
    /// (`PaneStageView.apply`). Taken by the first size change; ignored if no
    /// size change follows within `columnShiftLifetime`.
    func noteColumnShift(_ dx: CGFloat) {
        guard dx != 0 else { return }
        columnShift = (dx, CACurrentMediaTime())
    }

    /// A column shift is noted and not yet taken.
    var hasColumnShift: Bool {
        columnShift.map { CACurrentMediaTime() - $0.at < Self.columnShiftLifetime } ?? false
    }

    /// The pending column shift, taken.
    func takeColumnShift() -> CGFloat? {
        guard let shift = columnShift else { return nil }
        columnShift = nil
        return CACurrentMediaTime() - shift.at < Self.columnShiftLifetime ? shift.dx : nil
    }

    static let columnShiftLifetime: CFTimeInterval = 0.5
    private var columnShift: (dx: CGFloat, at: CFTimeInterval)?

    /// The next layout change glides (`PaneStageView.apply`) though no
    /// strip comes or goes: a pane leaving its place for another's tabs,
    /// whose neighbours grow into the room. `carried` names, by the pane
    /// now on show in a place, the pane that was: its card starts where
    /// that one was drawn, so the place itself grows rather than the newly
    /// shown tab flying in from where it used to be. Taken by the next
    /// layout; ignored after `columnShiftLifetime`.
    func noteGlide(carrying carried: [UUID: UUID] = [:]) {
        glideRequest = (carried, CACurrentMediaTime())
    }

    /// The pending glide request, taken.
    func takeGlideRequest() -> [UUID: UUID]? {
        guard let request = glideRequest else { return nil }
        glideRequest = nil
        return CACurrentMediaTime() - request.at < Self.columnShiftLifetime ? request.carried : nil
    }

    private var glideRequest: (carried: [UUID: UUID], at: CFTimeInterval)?

    /// Panes new to the window (a split, an agent's side pane, a pane moved
    /// in from another window, an undone close), by when each began to fade
    /// in — 0 while it waits. A new pane arrives in two beats, so it is
    /// plain where it lands: first the room is made, only the panes that
    /// give way moving, while it is not drawn; then, the others all but
    /// landed, it fades in where it is, never sliding (`PaneStageView`).
    /// Here, not in a stage: the grid builds a new stage for every tree
    /// change, and a sweep (`sweep`) is one more mid-arrival. Not published.
    var arrivals: [UUID: CFTimeInterval] = [:]

    /// `ids` joined the window: they fade in once the room is made, and the
    /// change glides (`noteGlide`) unless a glide was asked for already.
    func noteArrivals(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids { arrivals[id] = 0 }
        if glideRequest == nil { noteGlide() }
    }

    /// Where each pane's card was last drawn as a card, in the grid's
    /// coordinates: a stage built for a new tree glides from here
    /// (`noteGlide`). Not published.
    var drawnCards: [UUID: CGRect] = [:]

    /// Set how a stacked row's run is divided (a grip between cards dragged).
    func resize(_ row: PaneLayout.Row<UUID>, shares new: [CGFloat]) {
        shares[row.key] = new
    }

    /// How much room each pinned row has, as last laid out: what decides
    /// whether one more of its items fits on show.
    private var room: [Set<UUID>: PaneLayout.Room] = [:]

    /// The stacked rows as last laid out on screen: where a strip being
    /// dragged lives (`PaneDragSession`).
    private(set) var stacks: [PaneLayout.Stack<UUID>] = []

    /// Lays the on-screen grid out again, with the pins and shares as they
    /// are when it is called: how a drag that changes a row finds the divider
    /// or slots that change makes, in the same event.
    private(set) var layoutGrid: (() -> PaneLayout.Result<PaneView>)?

    func noteGrid(_ layout: @escaping () -> PaneLayout.Result<PaneView>) {
        layoutGrid = layout
    }

    /// Each row's collapse as it is laid out: the user's pin, else the run of
    /// a row that stacked for want of room. What a divider drag measures a
    /// side's minimum with — a nested row is as wide as its run and strips.
    var laidOutPin: (Set<UUID>) -> PaneLayout.Pin? {
        let pins = pins, stacks = stacks
        return { key in
            pins[key] ?? stacks.first { Set($0.items.joined()) == key }.map(\.pin)
        }
    }

    /// The grid's stacked rows, as it lays them out.
    func noteStacks(_ stacks: [PaneLayout.Stack<UUID>]) {
        self.stacks = stacks
        for stack in stacks { noteItems(stack.items, fits: stack.fits, room: stack.room) }
    }

    /// The run a stacked row of exactly these items showed when last laid
    /// out: it sticks (`PaneLayout.stickyRun`).
    func shownRun(_ items: [[UUID]]) -> ClosedRange<Int>? {
        stacks.first { $0.items == items }?.run
    }

    /// The stacked row `id` is minimized in — the innermost, when its card is
    /// in more than one — as last laid out.
    func stackMinimizing(_ id: UUID) -> PaneLayout.Stack<UUID>? {
        stacks.filter { stack in
            guard let index = stack.items.firstIndex(where: { $0.contains(id) }) else { return false }
            return !stack.shows(index)
        }.min { $0.items.joined().count < $1.items.joined().count }
    }

    /// The layout's current order of a pinned row's items, and the room
    /// it has: `room` as laid out, or — without one — room for `fits`
    /// cards in a run.
    func noteItems(_ items: [[UUID]], fits: Int, room: PaneLayout.Room? = nil) {
        let key = Set(items.joined())
        guard pins[key] != nil else { return }
        if pinnedItems[key] != items { pinnedItems[key] = items }
        self.room[key] = room ?? PaneLayout.Room(
            extent: CGFloat(fits), card: 1, gap: 0, peek: 0, items: items.count)
    }

    /// The window's rows changed, from `old` to `new` (`PaneLayout.rows`).
    /// Adding or removing a pane never brings a collapsed row's minimized
    /// panes back out. A row that panes left — closed, stashed, moved out of
    /// it — stays collapsed without them (`Pin.removing`): the panes still on
    /// show take the space. A row that panes joined — a split, a drop, a
    /// restore — stays collapsed with them (`Pin.adding`): one that lands
    /// beside the panes on show is on show too (the layout shows as many of
    /// the run as fit, the focused one first), and one among the minimized
    /// ones is minimized with them until it is focused. A column that
    /// emptied down to a row of its own merges into the row around it, each
    /// of its pieces keeping the column's place (`origin`); a row nested in
    /// it that was collapsed too keeps what it minimized (`intersecting`).
    /// `id` is joining a collapsed row minimized (dropped among its
    /// strips): the next `rowsDidChange` keeps it out of the run, where the
    /// carried collapse would have taken a pane joining beside the run in.
    func arrivesMinimized(_ id: UUID) {
        arrivingMinimized = id
    }

    private var arrivingMinimized: UUID?

    func rowsDidChange(from old: [[[UUID]]], to new: [[[UUID]]]) {
        let pinsBefore = pins
        var carried = Self.carried(pins, shares, pinnedItems, from: old, to: new)
        if let id = arrivingMinimized {
            arrivingMinimized = nil
            for (key, row) in carried {
                guard let pin = row.pin, let index = row.items.firstIndex(where: { $0.contains(id) }),
                      pin.shows(index), pin.shown.count > 1 else { continue }
                // It joined among the panes on show: it is a blade where it
                // landed — at the run's edge, or between two of them.
                carried[key]?.pin = PaneLayout.Pin(shown: pin.shown.filter { $0 != index })
                carried[key]?.shares = nil
            }
        }
        for (key, row) in carried {
            if pins[key] != row.pin { pins[key] = row.pin }
            if shares[key] != row.shares { shares[key] = row.shares }
            pinnedItems[key] = row.pin == nil ? nil : row.items
            room[key] = row.pin == nil ? nil : room[row.from].map { room in
                var room = room
                room.items = row.items.count
                return room
            }
        }
        // A row that is not on screen any more has no collapse: what it
        // became carries it. (Undo brings the old one back exactly, from a
        // `Saved` taken with the tree — not from a collapse kept under the
        // old row's panes, which a later change could make stale and bring
        // back over panes the user has had on show since.)
        let keys = Set(new.map { Set($0.joined()) })
        for key in pins.keys where !keys.contains(key) {
            pins[key] = nil
            shares[key] = nil
            room[key] = nil
        }
        for key in shares.keys where !keys.contains(key) { shares[key] = nil }
        // A focus change slides only rows on screen (the layout notes them
        // again as it lays them out).
        for key in pinnedItems.keys where !keys.contains(key) { pinnedItems[key] = nil }
        // The focus can land before the tree change is seen (a pane focused
        // as it joins a row): it comes on show as it would have after. So
        // does a featured pane joining a collapsed row, after the focus, so it
        // is the one that wins where both cannot be on show.
        if let focused = recency.first { bringOnShow(focused, in: Array(carried.keys)) }
        if let featured { bringOnShow(featured, in: Array(carried.keys)) }
        makeRoom(forArrivalsFrom: old, to: new, pinsBefore: pinsBefore)
    }

    /// Where the caret goes when the rows change from `old` to `new` (a
    /// close): `candidate`, unless that is minimized in a row left collapsed,
    /// in which case the pane on show there nearest it, last focused first.
    /// Focusing a minimized pane would bring it back out.
    func paneOnShow(instead candidate: UUID, from old: [[[UUID]]], to new: [[[UUID]]]) -> UUID {
        let carried = Self.carried(pins, shares, pinnedItems, from: old, to: new)
        var id = candidate
        for row in new {
            let key = Set(row.joined())
            guard let pin = carried[key].map({ $0.pin }) ?? pins[key],
                  let index = row.firstIndex(where: { $0.contains(id) })
            else { continue }
            let target = pin.nearestShown(to: index)
            guard target != index else { continue }
            id = row[target].min { (rank(of: $0) ?? .max) < (rank(of: $1) ?? .max) } ?? id
        }
        return id
    }

    /// Whether `id` is minimized in a collapsed row of `rows` (what the
    /// window's rows are, or are about to be with these collapses).
    func isMinimized(_ id: UUID, in rows: [[[UUID]]]) -> Bool {
        rows.contains { row in
            guard let pin = pins[Set(row.joined())], let index = row.firstIndex(where: { $0.contains(id) }) else {
                return false
            }
            return !pin.shows(index)
        }
    }

    /// A collapse `rowsDidChange` carries over: the new pin, slot sizes and
    /// items, and the row it came from.
    private typealias Carried = (pin: PaneLayout.Pin?, shares: [CGFloat]?, items: [[UUID]], from: Set<UUID>)

    /// The collapses `rowsDidChange` carries over, by the new row's panes:
    /// for each collapsed row, the row it became — the same items with some
    /// gone, some joined, or in a new order.
    private static func carried(
        _ pins: [Set<UUID>: PaneLayout.Pin],
        _ shares: [Set<UUID>: [CGFloat]],
        _ orders: [Set<UUID>: [[UUID]]],
        from old: [[[UUID]]],
        to new: [[[UUID]]]
    ) -> [Set<UUID>: Carried] {
        let newKeys = Set(new.map { Set($0.joined()) })
        var result: [Set<UUID>: Carried] = [:]
        for items in old {
            let key = Set(items.joined())
            guard let pin = pins[key] else { continue }
            for row in new {
                guard let origin = Self.origin(of: row, in: items, order: orders[key], newKeys: newKeys, pinned: pins)
                else { continue }
                let carried = pin.carrying(origin)
                // The slots on show keep their sizes when they are the same
                // slots; a slot that joined the run shares it out evenly.
                let sizes: [CGFloat]? = carried.flatMap { carried in
                    let before = pin.shown
                    guard let old = shares[key], old.count == before.count else { return nil }
                    let slots = carried.shown
                        .compactMap { origin[$0].flatMap { before.firstIndex(of: $0) } }
                        .filter(old.indices.contains)
                    guard slots.count == carried.shown.count else { return nil }
                    // A slot that became several (a column merged into the
                    // row) shares its size out among them.
                    let sizes = slots.map { slot in old[slot] / CGFloat(slots.filter { $0 == slot }.count) }
                    let total = sizes.reduce(0, +)
                    return sizes.count > 1 && total > 0 ? sizes.map { $0 / total } : nil
                }
                let rowKey = Set(row.joined())
                if let earlier = result[rowKey] {
                    // A row carried into twice: a collapsed row, and a
                    // collapsed row nested in one of its items whose column
                    // emptied into it. What either minimized stays minimized:
                    // the run is what both show.
                    let both = Self.intersecting(earlier.pin, carried, of: row.count)
                    result[rowKey] = (both, both == earlier.pin ? earlier.shares : nil, row, earlier.from)
                } else {
                    result[rowKey] = (carried, sizes, row, key)
                }
                break
            }
        }
        return result
    }

    /// The run two pins of a row of `n` both show; nil is the whole row. When
    /// they share nothing, the first.
    private static func intersecting(_ a: PaneLayout.Pin?, _ b: PaneLayout.Pin?, of n: Int) -> PaneLayout.Pin? {
        let x = Set(a?.shown ?? Array(0..<n)), y = Set(b?.shown ?? Array(0..<n))
        guard let both = PaneLayout.Pin(shown: x.intersection(y)) else { return a }
        return both.showsAll(of: n) ? nil : both
    }

    /// Each of `row`'s items' index in `items`, a collapsed row before the
    /// change, or nil for an item that joined it — when `row` is what became
    /// of `items`: its panes a strict subset or superset of theirs, every new
    /// item made of the panes of ONE old item, in order, from at least two of
    /// them (all of it from one is a row across that item), or the same items
    /// reordered. Nil when it is some other row. A row that already has a
    /// collapse of its own (`pinned`) keeps that one.
    ///
    /// An old item may become several new ones: a column that a close
    /// emptied down to a row of its own merges into the row around it, and
    /// each of its pieces keeps the item's place — on show if it was, a strip
    /// if it was minimized. (It used to lay the row out afresh, and every
    /// strip in it came back out.)
    ///
    /// A reorder is measured from `order`, the order the collapse was last
    /// laid out in, not from `items`: a swap (`swap(_:_:)`) trades the two
    /// panes there before the tree changes, because the panes on show are
    /// the slots, not the panes. A pane moved within the row is followed.
    private static func origin(
        of row: [[UUID]], in items: [[UUID]], order: [[UUID]]?,
        newKeys: Set<Set<UUID>>, pinned: [Set<UUID>: PaneLayout.Pin]
    ) -> [Int?]? {
        let key = Set(items.joined()), rowKey = Set(row.joined())
        if rowKey == key {
            // Reordered: the same items, in another order.
            guard let order else { return nil }
            let before = order.map(Set.init), after = row.map(Set.init)
            guard before != after, Set(before) == Set(after), before.count == after.count else { return nil }
            return after.map { before.firstIndex(of: $0) }
        }
        // The row itself is still there: it is not what this one became.
        guard !newKeys.contains(key) else { return nil }
        // A row that already has a collapse of its own — kept from before it
        // left the screen (an undone close, a restored stash) — keeps it.
        guard pinned[rowKey] == nil,
              rowKey.isStrictSubset(of: key) || rowKey.isStrictSuperset(of: key)
        else { return nil }
        let common = key.intersection(rowKey)
        var origin: [Int?] = []
        for item in row {
            let homes = Set(item.filter(common.contains).compactMap { id in items.firstIndex { $0.contains(id) } })
            // Panes of two old items in one new item: not what the row became.
            guard homes.count <= 1 else { return nil }
            origin.append(homes.first)
        }
        let kept = origin.compactMap { $0 }
        // All of it from one old item is a row across that item (a column
        // in it), not this row: the row itself is gone, down to one item.
        guard Set(kept).count > 1, kept == kept.sorted() else { return nil }
        return origin
    }

    /// Two panes traded places (a rearrange swap): a collapsed row keeps its
    /// shape with the other pane in it, wherever that came from.
    func swap(_ a: UUID, _ b: UUID) {
        func traded(_ id: UUID) -> UUID { id == a ? b : id == b ? a : id }
        var newPins: [Set<UUID>: PaneLayout.Pin] = [:]
        var newItems: [Set<UUID>: [[UUID]]] = [:]
        for (key, pin) in pins {
            let rekeyed = Set(key.map(traded))
            newPins[rekeyed] = pin
            newItems[rekeyed] = pinnedItems[key]?.map { $0.map(traded) }
        }
        pins = newPins
        pinnedItems = newItems
        shares = Dictionary(uniqueKeysWithValues: shares.map { (Set($0.key.map(traded)), $0.value) })
    }

    static func noting(_ id: UUID, in recency: [UUID]) -> [UUID] {
        Array(([id] + recency.filter { $0 != id }).prefix(capacity))
    }

    // MARK: - Persisted with the window

    /// The rows the user collapsed and the window's focus history, as they
    /// ride a window's saved state (the session layout manifest, AppKit
    /// restoration) — so a relaunch puts every blade back. Panes are named by
    /// their position among the tree's leaves (`SplitTree.Node.leaves()`, the
    /// stash included), not by id: a viewer pane's id is minted afresh on
    /// restore.
    ///
    /// Additive: an older app ignores it and lays every row out side by side;
    /// state saved by an older app has none, and restores the same way.
    struct Persisted: Codable, Equatable {
        /// Each collapsed row: its panes, and its run on show.
        var rows: [Row]
        /// Leaf positions, most recently focused first.
        var recency: [Int]

        struct Row: Codable, Equatable {
            var leaves: [Int]
            var start: Int
            var count: Int
            /// The run's slot shares, when the user sized them.
            var shares: [Double]?
            /// The items inside the run that are blades, between items on
            /// show. Additive: an older app ignores it and shows them, and a
            /// row saved by one has none.
            var tucked: [Int]?
        }
    }

    /// This window's collapses and focus history, for `leaves` (the tree's
    /// leaves, in order). Nil when there is nothing to keep.
    func persisted(leaves: [UUID]) -> Persisted? {
        let position = Dictionary(leaves.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let rows: [Persisted.Row] = pins.compactMap { key, pin in
            let indices = key.compactMap { position[$0] }
            guard indices.count == key.count else { return nil }
            return Persisted.Row(
                leaves: indices.sorted(), start: pin.start, count: pin.count,
                shares: shares[key].map { $0.map(Double.init) },
                tucked: pin.tucked.isEmpty ? nil : pin.tucked.sorted())
        }
        .sorted { $0.leaves.lexicographicallyPrecedes($1.leaves) }
        let recency = recency.compactMap { position[$0] }
        guard !rows.isEmpty || !recency.isEmpty else { return nil }
        return Persisted(rows: rows, recency: recency)
    }

    /// Take back what `persisted(leaves:)` saved, for a restored tree whose
    /// leaves are `leaves`. A row naming a leaf the tree does not have is
    /// dropped (the layout lays it out side by side).
    func adopt(_ persisted: Persisted, leaves: [UUID]) {
        func id(_ index: Int) -> UUID? { leaves.indices.contains(index) ? leaves[index] : nil }
        for row in persisted.rows {
            let ids = row.leaves.compactMap(id)
            guard ids.count == row.leaves.count, row.count >= 1, row.start >= 0 else { continue }
            let key = Set(ids)
            pins[key] = PaneLayout.Pin(start: row.start, count: row.count, tucked: Set(row.tucked ?? []))
            shares[key] = row.shares.map { $0.map { CGFloat($0) } }
        }
        let restored = persisted.recency.compactMap(id)
        if !restored.isEmpty {
            recency = Array((restored + recency.filter { !restored.contains($0) }).prefix(Self.capacity))
        }
    }
}
