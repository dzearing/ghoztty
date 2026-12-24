import AppKit
import Testing
@testable import Ghostty

/// `PaneLayout`: pane minimums, and the stack a row becomes when its panes
/// can't fit side by side — which panes are on show, where every card sits,
/// and that bringing a card forward moves cards without resizing any.
struct PaneLayoutTests {
    /// Elevated-style numbers: a 10pt gap, 36pt peeks, 300×200 panes.
    private let metrics = PaneLayout.Metrics(
        gap: 10, peek: 36, minimumPaneSize: CGSize(width: 300, height: 200))

    /// `a | b | c | d`, equal columns.
    private func row(_ count: Int = 4) throws -> (SplitTree<MockView>.Node, [MockView]) {
        let views = (0..<count).map { _ in MockView() }
        var tree = SplitTree<MockView>(view: views[0])
        for i in 1..<count {
            tree = try tree.inserting(view: views[i], at: views[i - 1], direction: .right)
        }
        return (try #require(tree.root?.equalize()), views)
    }

    private func layout(
        _ node: SplitTree<MockView>.Node,
        width: CGFloat,
        height: CGFloat = 600,
        focus: [MockView] = [],
        pins: [Set<UUID>: PaneLayout.Pin] = [:]
    ) -> PaneLayout.Result<MockView> {
        let ranks = Dictionary(uniqueKeysWithValues: focus.enumerated().map { ($1.id, $0) })
        return PaneLayout.compute(
            node, in: CGRect(x: 0, y: 0, width: width, height: height),
            metrics: metrics, rank: { ranks[$0.id] }, pin: { pins[$0] })
    }

    private func key(_ views: [MockView]) -> Set<UUID> { Set(views.map(\.id)) }

    private func frames(_ result: PaneLayout.Result<MockView>, _ views: [MockView]) -> [CGRect] {
        views.map { result.leaves[$0.id]?.frame ?? .null }
    }

    // MARK: - Side by side

    @Test func roomyRowsFollowTheirRatios() throws {
        let (node, views) = try row()
        let result = layout(node, width: 1630)

        #expect(frames(result, views).map(\.width) == [400, 400, 400, 400])
        #expect(frames(result, views).map(\.minX) == [0, 410, 820, 1230])
        #expect(result.stacks.isEmpty)
        #expect(result.leaves.values.allSatisfy { !$0.isTucked && $0.tab == nil })
        #expect(result.dividers.count == 3)
    }

    @Test func aRatioThatWouldSqueezeAPaneIsOverriddenNotStored() throws {
        // a | b with b at 10% of 1000pt: b would be 99pt. It gets its 300.
        let a = MockView(), b = MockView()
        let node = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.9, left: .leaf(view: a), right: .leaf(view: b)))
        let result = layout(node, width: 1010)

        #expect(frames(result, [a, b]).map(\.width) == [700, 300])
        // The displayed tree carries the ratio on screen; the input is untouched.
        guard case .split(let shown) = result.displayed else { Issue.record("expected a split"); return }
        #expect(abs(shown.ratio - 705.0 / 1010.0) < 0.0001)
        #expect(result.dividers.first?.position == 705)
    }

    @Test func waterFillPinsOnlyWhatFallsShort() {
        let sizes = PaneLayout.waterFill([100, 450, 450], minimums: [300, 300, 300], available: 1000)
        #expect(sizes == [300, 350, 350])
    }

    @Test func waterFillKeepsProportionsAmongTheRest() {
        let sizes = PaneLayout.waterFill([50, 300, 650], minimums: [300, 0, 0], available: 1000)
        #expect(sizes.map { $0.rounded() } == [300, 221, 479])
    }

    // MARK: - Stacking

    @Test func aRowThatCantFitStacksAndShowsWhatFits() throws {
        // 4 × 300 + gaps = 1230 > 760: a stack. Two cards fit side by side
        // with two slivers as blades — no gap between them, one gutter to the
        // run (2×36 + 10 + 2×300 + 10 ≤ 760); three don't.
        let (node, views) = try row()
        let result = layout(node, width: 760)

        let stack = try #require(result.stacks.first)
        #expect(result.stacks.count == 1)
        #expect(stack.run == 0...1, "nothing focused yet: the first cards show")
        #expect(result.dividers.isEmpty, "a stack has no dividers")
        // Every card is its slot's width (a tucked one too).
        #expect(Set(frames(result, views).map(\.width)).count == 1)
        let card: CGFloat = (760 - 2 * 36 - 10 - 10) / 2
        #expect(frames(result, views)[0].width == card)
    }

    @Test func theFocusedPaneIsOnShow() throws {
        let (node, views) = try row()
        let result = layout(node, width: 760, focus: [views[3]])

        #expect(result.stacks.first?.run == 2...3)
        #expect(result.leaves[views[3].id]?.isTucked == false)
        #expect(result.leaves[views[0].id]?.isTucked == true)
    }

    @Test func theRunGrowsTowardThePaneFocusedMoreRecently() throws {
        let (node, views) = try row()

        // c focused, b before it: b|c, not c|d.
        #expect(layout(node, width: 760, focus: [views[2], views[1]]).stacks.first?.run == 1...2)
        // c focused, d before it: c|d.
        #expect(layout(node, width: 760, focus: [views[2], views[3]]).stacks.first?.run == 2...3)
    }

    @Test func clickingTheLeftmostCardSlidesTheOthersRight() throws {
        // The user's example: d is on show; the leftmost card is clicked.
        let (node, views) = try row()
        let before = layout(node, width: 600, focus: [views[3]])
        let after = layout(node, width: 600, focus: [views[0], views[3]])

        // 600pt fits one 300pt card plus three slivers: a single-card run.
        #expect(before.stacks.first?.run == 3...3)
        #expect(after.stacks.first?.run == 0...0)

        // Each strip is 36pt, side by side as blades, and one 10pt gutter
        // parts them from the card.
        let w: CGFloat = 600 - 3 * 36 - 10
        // Before: a, b, c tucked on the left; d in front.
        #expect(frames(before, views).map(\.minX) == [0, 36, 72, 118])
        // After: a pops into place at the left; b, c, d slide right to be
        // tucked at the far end, each showing its leading edge.
        #expect(frames(after, views).map(\.minX) == [0, w + 10, w + 46, w + 82])
        // Nothing changed size.
        #expect(frames(before, views).map(\.size) == frames(after, views).map(\.size))
    }

    @Test func cardsKeepTheirOrderWhereverTheRunIs() throws {
        let (node, views) = try row(5)
        for focused in views {
            let result = layout(node, width: 900, focus: [focused])
            let xs = frames(result, views).map(\.minX)
            #expect(xs == xs.sorted(), "left stays left (focus \(views.firstIndex(of: focused)!))")
        }
    }

    @Test func thePaintOrderShowsTheRunAndEveryTab() throws {
        // Panes are painted by elevation. Wherever a higher pane overlaps a
        // lower one, the lower one must be tucked — the run is never
        // covered — and of every tab no more than its tuck is covered (the
        // part a strip reaches under the strip in front, `bladeTuck`).
        let (node, views) = try row(5)
        for width in [420.0, 600, 900, 1200] {
            for focused in views {
                let result = layout(node, width: width, focus: [focused])
                let order = PaneLayout.paintOrder(views, result.leaves)
                let drawn = order.map { v in
                    let leaf = result.leaves[v.id]!
                    if leaf.isSliver { return leaf.tab! }
                    return leaf.clip.map { leaf.frame.intersection($0) } ?? leaf.frame
                }
                for i in order.indices {
                    for j in order.indices where j > i {
                        let overlap = drawn[i].intersection(drawn[j])
                        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
                        let lower = result.leaves[order[i].id]!
                        #expect(lower.isTucked, "a pane on show is under another at \(width)")
                        if let tab = lower.tab {
                            let covered = tab.intersection(drawn[j])
                            #expect(covered.isNull || covered.width <= PaneLayout.Metrics.bladeTuck + 0.5,
                                    "more than a tab's tuck is covered at \(width)")
                        }
                    }
                }
            }
        }
    }

    @Test func onlyStripsOverlapAndOnlyByTheirTuck() throws {
        // A tucked card, on either side of the run, is drawn as its sliver
        // alone — so no card ON SHOW ever has another card under it to show
        // through its glass. Strips are blades laid over one another: two of
        // them overlap by the tuck (`bladeTuck`) and no more, and never a
        // card on show.
        let (node, views) = try row(5)
        for width in [420.0, 600, 900, 1200, 1400] {
            for focused in views {
                let result = layout(node, width: width, focus: [focused])
                let drawn = views.map { v -> CGRect in
                    let leaf = result.leaves[v.id]!
                    if leaf.isTucked { #expect(leaf.isSliver, "a tucked card is its sliver at \(width)") }
                    if leaf.isSliver { return leaf.tab! }
                    return leaf.clip.map { leaf.frame.intersection($0) } ?? leaf.frame
                }
                for i in drawn.indices {
                    for j in drawn.indices where j > i {
                        let o = drawn[i].intersection(drawn[j])
                        guard !o.isNull, o.width > 0, o.height > 0 else { continue }
                        let blades = result.leaves[views[i].id]!.isTucked && result.leaves[views[j].id]!.isTucked
                        #expect(blades && o.width <= PaneLayout.Metrics.bladeTuck + 0.5,
                                "cards \(i) and \(j) overlap at \(width), focus \(views.firstIndex(of: focused)!)")
                    }
                }
            }
        }
    }

    @Test func cardsSitLowerTheFartherTheyAreFromTheRun() throws {
        // a b [c] d e: the run on top, falling away to either side.
        let (node, views) = try row(5)
        let result = layout(node, width: 600, focus: [views[2]])
        #expect(result.stacks.first?.run == 2...2)
        let order = PaneLayout.paintOrder(views, result.leaves).map { views.firstIndex(of: $0)! }
        #expect(order == [0, 1, 4, 3, 2])
        #expect(result.leaves[views[3].id]?.isSliver == true, "past the run a card is its sliver")
        #expect(result.leaves[views[1].id]?.isSliver == true, "and before it")
        #expect(result.leaves[views[2].id]?.isSliver == false)
    }

    @Test func tabsAreTheVisibleSlivers() throws {
        let (node, views) = try row()
        let result = layout(node, width: 600, focus: [views[1]])

        #expect(result.leaves[views[1].id]?.tab == nil, "the card on show has no tab")
        #expect(result.leaves[views[0].id]?.tab == CGRect(x: 0, y: 0, width: 36, height: 600))
        // Strips on both sides: a gutter between the run and each group.
        let w: CGFloat = 600 - 3 * 36 - 2 * 10
        #expect(result.leaves[views[2].id]?.tab == CGRect(x: 46 + w + 10, y: 0, width: 36, height: 600))
        // d has c between it and the run: it reaches under c by the tuck.
        let tuck = PaneLayout.Metrics.bladeTuck
        #expect(result.leaves[views[3].id]?.tab == CGRect(x: 46 + w + 46 - tuck, y: 0, width: 36 + tuck, height: 600))
        #expect(result.leaves[views[3].id]?.tabAxis == .horizontal)
    }

    @Test func cardsPastTheRunAreClippedToTheStack() throws {
        let (node, views) = try row()
        let result = layout(node, width: 600, focus: [views[0]])
        let w: CGFloat = 600 - 3 * 36 - 10

        let d = try #require(result.leaves[views[3].id])
        #expect(d.frame.maxX > 600, "d hangs past the stack")
        let clip = try #require(d.clip)
        #expect(clip.maxX == 600, "cut at the stack's far end")
        #expect(clip.minX < d.frame.minX && clip.minY < 0 && clip.maxY > 600,
                "and nowhere else, so its shadow falls on the card behind")
        #expect(d.frame.intersection(clip) == CGRect(x: w + 82, y: 0, width: 600 - (w + 82), height: 600))
        #expect(result.leaves[views[0].id]?.clip == nil)
    }

    @Test func aTooNarrowStackShrinksItsSliversBeforeItsCards() throws {
        let (node, views) = try row()
        // 300 + 3 × 36 + 10 = 418 > 380: slivers shrink to whole points of
        // (380 - 300 - the gutters it could need) / 3, and the card keeps the
        // rest.
        let result = layout(node, width: 380, focus: [views[0]])

        #expect(result.leaves[views[1].id]?.tab?.width == 20)
        #expect(frames(result, views)[0].width == CGFloat(380 - 3 * 20 - 10))
    }

    @Test func columnsStackToo() throws {
        let a = MockView(), b = MockView(), c = MockView()
        var tree = SplitTree<MockView>(view: a)
        tree = try tree.inserting(view: b, at: a, direction: .down)
        tree = try tree.inserting(view: c, at: b, direction: .down)
        let node = try #require(tree.root?.equalize())
        let result = layout(node, width: 800, height: 400, focus: [c])

        let stack = try #require(result.stacks.first)
        #expect(stack.direction == .vertical)
        #expect(stack.run == 2...2)
        #expect(result.leaves[a.id]?.tabAxis == .vertical)
        // a has b between it and the run: it reaches under b by the tuck.
        #expect(result.leaves[a.id]?.tab?.height == 36 + PaneLayout.Metrics.bladeTuck)
        #expect(result.leaves[c.id]?.frame.height == CGFloat(400 - 2 * 36 - 10))
    }

    // MARK: - Nesting

    @Test func anInnerRowStacksBeforeTheOuterOne() throws {
        // a | (b / (c | d)): at 800pt the outer row can't hold a, c and d side
        // by side, but it can hold a beside a STACKED c|d. That shows more
        // than stacking the whole row would.
        let a = MockView(), b = MockView(), c = MockView(), d = MockView()
        let inner = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.5, left: .leaf(view: c), right: .leaf(view: d)))
        let column = SplitTree<MockView>.Node.split(.init(
            direction: .vertical, ratio: 0.5, left: .leaf(view: b), right: inner))
        let node = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.5, left: .leaf(view: a), right: column))
        let result = layout(node, width: 800, height: 800, focus: [d])

        #expect(result.stacks.count == 1)
        #expect(result.stacks.first?.items == [[c.id], [d.id]])
        #expect(result.leaves[a.id]?.isTucked == false)
        #expect(result.leaves[b.id]?.isTucked == false)
        #expect(result.leaves[c.id]?.isTucked == true)
        #expect(result.leaves[d.id]?.isTucked == false)
    }

    @Test func aStackedCardCanHoldAWholeColumn() throws {
        // (a / b) | c | d in 700pt: a stack of three, whose first card is a column.
        let a = MockView(), b = MockView(), c = MockView(), d = MockView()
        let column = SplitTree<MockView>.Node.split(.init(
            direction: .vertical, ratio: 0.5, left: .leaf(view: a), right: .leaf(view: b)))
        let node = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 1.0 / 3.0, left: column,
            right: .split(.init(direction: .horizontal, ratio: 0.5, left: .leaf(view: c), right: .leaf(view: d)))))
        let result = layout(node, width: 700, height: 600, focus: [d])

        // Both panes of the tucked column are behind, and each shows its
        // share of the column's sliver.
        #expect(result.leaves[a.id]?.isTucked == true)
        #expect(result.leaves[b.id]?.isTucked == true)
        #expect(result.leaves[a.id]?.tab?.height == result.leaves[a.id]?.frame.height)
        #expect(result.leaves[b.id]?.tab?.minY == result.leaves[b.id]?.frame.minY)
        // The column's own divider is under the card in front of it.
        #expect(result.dividers.isEmpty)
    }

    // MARK: - Visible run

    @Test func visibleRunPrefersTheTrailingSideOnATie() {
        #expect(PaneLayout.visibleRun(ranks: [nil, nil, nil, nil], count: 2) == 0...1)
        #expect(PaneLayout.visibleRun(ranks: [nil, 0, nil, nil], count: 2) == 1...2)
    }

    /// A row keeps its run unless the focused (or a featured) pane is in it
    /// and not on show: its own most recently focused pane being a strip
    /// (a side pane made it one) moves nothing when the caret is elsewhere.
    @Test func stickyRunSlidesOnlyForTheFocusedPane() {
        // The caret in another row: the row's last focused item is a strip.
        #expect(PaneLayout.stickyRun(1...2, ranks: [1, nil, nil], count: 2) == 1...2)
        #expect(PaneLayout.stickyRun(0...1, ranks: [nil, 3, nil, 2], count: 2) == 0...1)
        // The focused pane is a strip here: slide just far enough.
        #expect(PaneLayout.stickyRun(1...2, ranks: [0, nil, nil], count: 2) == 0...1)
        #expect(PaneLayout.stickyRun(0...1, ranks: [nil, 1, nil, 0], count: 2) == 2...3)
        // A featured side pane (below 0) comes on show too.
        #expect(PaneLayout.stickyRun(0...0, ranks: [0, -1], count: 1) == 1...1)
        // On show already: nothing moves.
        #expect(PaneLayout.stickyRun(1...2, ranks: [nil, 0, 1], count: 2) == 1...2)
    }

    @Test func visibleRunStopsAtTheEnds() {
        #expect(PaneLayout.visibleRun(ranks: [nil, nil, nil, 0], count: 3) == 1...3)
        #expect(PaneLayout.visibleRun(ranks: [0, nil, nil], count: 5) == 0...2)
    }

    // MARK: - Focus history

    @Test func focusHistoryPutsTheNewestFirstOnce() {
        let a = UUID(), b = UUID()
        #expect(PaneStackState.noting(a, in: [b, a]) == [a, b])
        #expect(PaneStackState.noting(a, in: []) == [a])
    }

    // MARK: - Configured minimum (macos-pane-min-width / -height)

    @Test func forStyleDefaultsToTheBuiltInMinimum() {
        #expect(PaneLayout.Metrics.forStyle(paneGap: 10).minimumPaneSize == CGSize(width: 225, height: 125))
    }

    /// Four columns in 1000pt sit side by side at the default 225pt minimum
    /// and stack once the configured minimum is wider than a quarter.
    @Test func aConfiguredMinimumDecidesWhenARowStacks() throws {
        let (node, _) = try row()
        let rect = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let roomy = PaneLayout.compute(
            node, in: rect, metrics: .forStyle(paneGap: 10), rank: { _ in nil }, pin: { _ in nil })
        #expect(roomy.stacks.isEmpty)
        let wide = PaneLayout.compute(
            node, in: rect, metrics: .forStyle(paneGap: 10, minimumPaneSize: CGSize(width: 300, height: 125)),
            rank: { _ in nil }, pin: { _ in nil })
        #expect(!wide.stacks.isEmpty)
        #expect(wide.leaves.values.filter { !$0.isTucked }.allSatisfy { $0.frame.width >= 300 })
    }

    // MARK: - Minimums the divider clamps against

    @Test func theDividerClampFallsBackToStackedMinimumsWhenNeeded() throws {
        // a | (b | c) in a width too narrow for three minimums side by side;
        // with b|c allowed to stack it needs a minimum and a strip beside it
        // (the clamp counts no gaps).
        let m = PaneLayout.Metrics.minimumPaneSize.width
        let width = 3 * m - 75
        let stacked = m + PaneLayout.Metrics.peek
        let a = MockView(), b = MockView(), c = MockView()
        let node = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.5, left: .leaf(view: a),
            right: .split(.init(direction: .horizontal, ratio: 0.5, left: .leaf(view: b), right: .leaf(view: c)))))
        let moved = node.movingDivider(to: width - 50, in: width)

        guard case .split(let split) = moved else { Issue.record("expected a split"); return }
        // The divider moved, stopping where b|c can still stack.
        #expect(abs(split.ratio - Double((width - stacked) / width)) < 0.0001)
    }

    // MARK: - Adopting the displayed layout

    @Test func aDragStartsFromTheLayoutOnScreen() throws {
        let a = MockView(), b = MockView()
        let tree = SplitTree<MockView>(
            root: .split(.init(direction: .horizontal, ratio: 0.9, left: .leaf(view: a), right: .leaf(view: b))),
            zoomed: nil, stashed: [])
        let result = layout(try #require(tree.root), width: 1010)
        let adopted = tree.adoptingDisplayedLayout(try #require(result.displayed))

        guard case .split(let split) = adopted.root else { Issue.record("expected a split"); return }
        #expect(abs(split.ratio - 705.0 / 1010.0) < 0.0001)
        #expect(adopted.root?.leaves() == [a, b])
    }

    // MARK: - Collapsing a row by hand

    @Test func aCollapsedRowTucksAPaneEvenWithRoomToSpare() throws {
        // a | b | c fits side by side at 1200; the user tucked c away.
        let (node, views) = try row(3)
        let result = layout(node, width: 1200, pins: [key(views): .init(start: 0, count: 2)])

        let stack = try #require(result.stacks.first)
        #expect(stack.run == 0...1)
        #expect(result.leaves[views[2].id]?.isTucked == true)
        #expect(result.leaves[views[2].id]?.tab?.maxX == 1200, "c is a sliver at the far edge")
        // The two on show share the rest, equally.
        let w = (1200 - 46 - 10) / 2
        #expect(frames(result, views).prefix(2).map(\.width) == [CGFloat(w), CGFloat(w)])
    }

    @Test func dividersKnowTheirRow() throws {
        let (node, views) = try row(3)
        let result = layout(node, width: 1200)
        #expect(result.dividers.map(\.index).sorted() == [1, 2])
        #expect(result.dividers.allSatisfy { $0.row.run == 0...2 && $0.row.key == key(views) })
    }

    @Test func squeezingAPaneTucksTheOutermostOnThatSide() {
        // a divider dragged past c's minimum (trailing), or past a's (leading)
        #expect(PaneLayout.Pin.restacking(0...2, of: 3, .collapse(.trailing)) == .init(start: 0, count: 2))
        #expect(PaneLayout.Pin.restacking(0...2, of: 3, .collapse(.leading)) == .init(start: 1, count: 2))
        // down to one card on show, never none
        #expect(PaneLayout.Pin.restacking(1...1, of: 3, .collapse(.leading)) == .init(start: 1, count: 1))
    }

    @Test func widenedAllTheWayARowIsSideBySideAgain() {
        #expect(PaneLayout.Pin.restacking(0...1, of: 3, .expand(.trailing)) == nil)
        #expect(PaneLayout.Pin.restacking(1...1, of: 4, .expand(.leading)) == .init(start: 0, count: 2))
    }

    @Test func clickingAMinimizedPaneRestoresJustThatOne() {
        // a b on show, c d minimized, room for three: c comes back and d
        // stays minimized.
        let pin = PaneLayout.Pin(start: 0, count: 2)
        #expect(pin.restoring(2, fits: 3, of: 4) == .init(start: 0, count: 3))
        #expect(pin.restoring(1, fits: 3, of: 4) == pin, "a pane on show changes nothing")
        // Room for everything: the row is side by side again.
        #expect(PaneLayout.Pin(start: 0, count: 1).restoring(1, fits: 2, of: 2) == nil)
    }

    @Test func withoutRoomThePaneOnShowNearestItMinimizesWhereItStands() {
        // a b on show, no room for a third: c in, b (nearest it) a blade
        // between a and c.
        #expect(PaneLayout.Pin(start: 0, count: 2).restoring(2, fits: 2, of: 4) == .init(start: 0, count: 3, tucked: [1]))
        // From the other side: a in, b a blade between a and c.
        #expect(PaneLayout.Pin(start: 1, count: 2).restoring(0, fits: 2, of: 4) == .init(start: 0, count: 3, tucked: [1]))
        // The far one of two minimized, with room for one more: it comes out
        // alone, and the one between stays a blade.
        #expect(PaneLayout.Pin(start: 0, count: 2).restoring(3, fits: 3, of: 4) == .init(start: 0, count: 4, tucked: [2]))
    }

    @Test func bringingOutTheFarthestBladeBringsOutOnlyIt() {
        // The user's report: a b c minimized, d on show; a clicked.
        #expect(PaneLayout.Pin(start: 3, count: 1).restoring(0, fits: 4, of: 4) == .init(start: 0, count: 4, tucked: [1, 2]))
        // The other way round: b c d minimized, a on show; d clicked.
        #expect(PaneLayout.Pin(start: 0, count: 1).restoring(3, fits: 4, of: 4) == .init(start: 0, count: 4, tucked: [1, 2]))
        // A blade in the middle comes out where it is.
        #expect(PaneLayout.Pin(start: 0, count: 4, tucked: [1, 2]).restoring(2, fits: 4, of: 4) == .init(start: 0, count: 4, tucked: [1]))
        // The last blade out: the row is side by side again.
        #expect(PaneLayout.Pin(start: 0, count: 4, tucked: [1]).restoring(1, fits: 4, of: 4) == nil)
    }

    @Test func aPinIsNormalizedToItsPanesOnShow() {
        // The hull's ends are on show; tucked lies inside it.
        #expect(PaneLayout.Pin(start: 0, count: 4, tucked: [0, 1, 3]) == .init(start: 0, count: 4, tucked: [1]))
        #expect(PaneLayout.Pin(shown: [1, 4]) == .init(start: 1, count: 4, tucked: [2, 3]))
        #expect(PaneLayout.Pin(shown: [Int]()) == nil)
        #expect(PaneLayout.Pin(start: 0, count: 4, tucked: [2]).nearestShown(to: 2) == 1)
        #expect(PaneLayout.Pin(start: 0, count: 4, tucked: [1, 2]).shown == [0, 3])
    }

    @Test func aPaneLeavingTheRunClosesUpOverItsSlot() {
        // a b [c d] e f: c closes. d takes the run alone, between the same strips.
        let pin = PaneLayout.Pin(start: 2, count: 2)
        #expect(pin.removing([2], of: 6) == .init(start: 2, count: 1))
        #expect(pin.removing([3], of: 6) == .init(start: 2, count: 1))
        // A strip closes: the run keeps its panes, shifted when it was before them.
        #expect(pin.removing([0], of: 6) == .init(start: 1, count: 2))
        #expect(pin.removing([5], of: 6) == .init(start: 2, count: 2))
        // Everything left fits in the run: side by side again.
        #expect(PaneLayout.Pin(start: 0, count: 2).removing([2], of: 3) == nil)
        // A row of one is no row.
        #expect(PaneLayout.Pin(start: 0, count: 1).removing([1], of: 2) == nil)
    }

    @Test func theOnlyPaneOnShowClosingBringsOutItsNeighbourBefore() {
        // a b [c] d e: the pane before it comes on show — where the caret
        // goes after a close — and the rest stay strips.
        #expect(PaneLayout.Pin(start: 2, count: 1).removing([2], of: 5) == .init(start: 1, count: 1))
        // Nothing before it: the one after.
        #expect(PaneLayout.Pin(start: 0, count: 1).removing([0], of: 4) == .init(start: 0, count: 1))
    }

    @Test func aPaneJoiningBesideTheRunComesOnShow() {
        // a b [c] d e: a pane lands beside c, on either side, and the run
        // takes it in; the strips stay strips.
        let pin = PaneLayout.Pin(start: 2, count: 1)
        #expect(pin.adding([3], of: 6) == .init(start: 2, count: 2))
        #expect(pin.adding([2], of: 6) == .init(start: 2, count: 2))
        // Among the strips, it is one of them.
        #expect(pin.adding([0], of: 6) == .init(start: 3, count: 1))
        #expect(pin.adding([5], of: 6) == .init(start: 2, count: 1))
        // Inside a run of two: between them.
        #expect(PaneLayout.Pin(start: 1, count: 2).adding([2], of: 5) == .init(start: 1, count: 3))
    }

    @Test func rowsListEveryChainOutermostFirst() throws {
        // a | (b / (c | d))
        let a = MockView(), b = MockView(), c = MockView(), d = MockView()
        let inner = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.5, left: .leaf(view: c), right: .leaf(view: d)))
        let column = SplitTree<MockView>.Node.split(.init(
            direction: .vertical, ratio: 0.5, left: .leaf(view: b), right: inner))
        let node = SplitTree<MockView>.Node.split(.init(
            direction: .horizontal, ratio: 0.5, left: .leaf(view: a), right: column))
        let expected: [[[UUID]]] = [
            [[a.id], [b.id, c.id, d.id]],
            [[b.id], [c.id, d.id]],
            [[c.id], [d.id]],
        ]
        #expect(PaneLayout.rows(node) == expected)
        #expect(PaneLayout.rows(SplitTree<MockView>.Node.leaf(view: a)).isEmpty)
    }

    @Test func aStackKnowsHowManyCardsFit() throws {
        let (node, views) = try row(4)
        let collapsed = layout(node, width: 1400, pins: [key(views): .init(start: 0, count: 2)])
        #expect(collapsed.stacks.first?.fits == 4, "fits side by side")
        let narrow = layout(node, width: 760)
        #expect(narrow.stacks.first?.fits == 2)
    }

    @Test func gripsSitBetweenCardsAndAtAWidenableEdge() throws {
        let (node, views) = try row(3)
        let result = layout(node, width: 1200, pins: [key(views): .init(start: 0, count: 2)])
        let kinds = result.stackHandles.map(\.kind)
        #expect(kinds.contains(.between(slot: 0)), "between a and b")
        #expect(kinds.contains(.expand(.trailing)), "where the run meets c")
        #expect(!kinds.contains(.expand(.leading)), "nothing is tucked before the run")

        // Too narrow for a third card: the edge is a grip all the same
        // (pulling it slides the run along), and so it is on a row that
        // stacked for want of room, collapsed by nobody.
        let narrow = layout(node, width: 700, pins: [key(views): .init(start: 0, count: 2)])
        #expect(narrow.stackHandles.map(\.kind).contains(.expand(.trailing)))
        let unpinned = layout(node, width: 700)
        #expect(unpinned.stackHandles.contains { if case .expand = $0.kind { true } else { false } })
    }

    @Test func theRunsSlotsAreTheUsersToSize() throws {
        // a b on show at 30/70, c tucked: c is the size of the slot it would
        // come forward into (the last), and nothing is under its minimum.
        let (node, views) = try row(3)
        let pins = [key(views): PaneLayout.Pin(start: 0, count: 2)]
        let result = PaneLayout.compute(
            node, in: CGRect(x: 0, y: 0, width: 1200, height: 600), metrics: metrics,
            rank: { _ in nil }, pin: { pins[$0] }, shares: { $0 == key(views) ? [0.3, 0.7] : nil })
        let widths = frames(result, views).map(\.width)
        let run: CGFloat = 1200 - 46 - 10
        #expect(widths[0] == (run * 0.3).rounded(.down))
        #expect(widths[0] + widths[1] == run)
        #expect(widths[2] == widths[1])
        #expect(result.stackHandles.first { $0.kind == .between(slot: 0) }?.row.sizes == Array(widths.prefix(2)))
    }

    // MARK: - Blades in the middle of a row

    @Test func bladesTheUserLeftBetweenPanesOnShowSitBetweenThem() throws {
        // a |b|c| d: b and c blades between a and d, in tree order.
        let (node, views) = try row()
        let result = layout(node, width: 1630, pins: [key(views): .init(start: 0, count: 4, tucked: [1, 2])])
        let f = frames(result, views)
        let card: CGFloat = (1630 - 2 * 36 - 2 * 10) / 2
        #expect(f[0].minX == 0 && f[0].width == card)
        #expect(f[1].minX == card + 10, "a gutter, then the blades")
        #expect(f[2].minX == card + 10 + 36, "no gap between two blades")
        #expect(f[3].minX == card + 10 + 72 + 10 && f[3].width == card, "a gutter, then d")
        let b = try #require(result.leaves[views[1].id]), c = try #require(result.leaves[views[2].id])
        #expect(b.isTucked && c.isTucked && b.isSliver && c.isSliver)
        #expect(b.stripLeads == true && c.stripLeads == true, "a mid-row group leans toward the card after it")
        #expect(b.tab?.width == 36 + PaneLayout.Metrics.bladeTuck, "b reaches under c")
        #expect(c.tab?.width == 36, "c, beside d, reaches under nothing")
        #expect(b.elevation.lexicographicallyPrecedes(c.elevation), "c over b, d over both")
        #expect(c.elevation.lexicographicallyPrecedes(try #require(result.leaves[views[3].id]).elevation))
        let stack = try #require(result.stacks.first)
        #expect(stack.run == 0...3 && stack.tucked == [1, 2])
        #expect(result.stackHandles.map(\.kind) == [.beside(boundary: 1), .beside(boundary: 3)],
                "a grip in the gutter either side of the blades")
        #expect(result.stackHandles.first?.row.sizes == [card, card])
    }

    @Test func aWindowTooSmallForPanesEitherSideOfBladesShowsTheFocusedOnes() throws {
        // a |b|c| d with room for one card: the focused one, the rest strips
        // at the edges (minimized for want of room: edge-only).
        let (node, views) = try row()
        let pins = [key(views): PaneLayout.Pin(start: 0, count: 4, tucked: [1, 2])]
        let narrow = layout(node, width: 600, focus: [views[3]], pins: pins)
        #expect(narrow.stacks.first?.run == 3...3)
        #expect(narrow.stacks.first?.tucked == [])
        // Room again: both, the blades between.
        let wide = layout(node, width: 1630, focus: [views[3]], pins: pins)
        #expect(wide.stacks.first?.run == 0...3 && wide.stacks.first?.tucked == [1, 2])
    }

    /// a |b|c| d in 1630pt, the cards 769pt each.
    private func bladesBetween() -> (PaneLayout.Row<UUID>, [CGFloat?]) {
        (PaneLayout.Row(
            items: (0..<4).map { _ in [UUID()] }, run: 0...3, tucked: [1, 2], sizes: [769, 769],
            start: 0, extent: 1630, minimums: [300, 300, 300, 300], gap: 10, peek: 36),
         [769, nil, nil, 769])
    }

    @Test func aGutterBeforeMidRowBladesResizesThePanesAcrossThem() {
        let (row, sizes) = bladesBetween()
        // Where it is: nothing changes.
        let still = PaneLayout.dragged(row, boundary: 1, at: 774, sizes: sizes)
        #expect(still.run == 0...3 && still.tucked == [1, 2] && still.sizes == [769, 769])
        // Right: a grows, the blades ride along, d narrows.
        let right = PaneLayout.dragged(row, boundary: 1, at: 1000, sizes: sizes)
        #expect(right.run == 0...3 && right.tucked == [1, 2], "the blades stay blades")
        #expect(right.sizes == [995, 1630 - 1005 - 72 - 10])
        // Past d's minimum: d tucks into a blade at the edge; b and c never come out.
        let far = PaneLayout.dragged(row, boundary: 1, at: 1300, sizes: sizes)
        #expect(far.run == 0...0 && far.sizes == [1630 - 3 * 36 - 10])
        // Left, past a's minimum: a tucks, d has the rest.
        let left = PaneLayout.dragged(row, boundary: 1, at: 200, sizes: sizes)
        #expect(left.run == 3...3 && left.sizes == [1630 - 3 * 36 - 10])
        // Back where it began: as it was.
        #expect(PaneLayout.dragged(row, boundary: 1, at: 774, sizes: sizes).sizes == [769, 769])
    }

    @Test func aGutterAfterMidRowBladesResizesThePanesAcrossThem() {
        let (row, sizes) = bladesBetween()
        let gutter: CGFloat = 769 + 10 + 72 + 5
        let still = PaneLayout.dragged(row, boundary: 3, at: gutter, sizes: sizes)
        #expect(still.run == 0...3 && still.tucked == [1, 2] && still.sizes == [769, 769])
        // Left: d grows, a narrows, the blades ride along.
        let left = PaneLayout.dragged(row, boundary: 3, at: gutter - 200, sizes: sizes)
        #expect(left.run == 0...3 && left.tucked == [1, 2] && left.sizes == [569, 969])
        // Past a's minimum: a tucks into a blade at the edge.
        let far = PaneLayout.dragged(row, boundary: 3, at: 300, sizes: sizes)
        #expect(far.run == 3...3 && far.sizes == [1630 - 3 * 36 - 10])
        #expect(PaneLayout.dragged(row, boundary: 3, at: gutter, sizes: sizes).sizes == [769, 769])
    }

    // MARK: - A gutter dragged

    /// a | b | c side by side in 1220pt (three 400pt panes, 10pt gutters).
    private func threeAcross() -> PaneLayout.Row<UUID> {
        PaneLayout.Row(
            items: (0..<3).map { _ in [UUID()] }, run: 0...2, sizes: [400, 400, 400],
            start: 0, extent: 1220, minimums: [300, 300, 300], gap: 10, peek: 36)
    }

    @Test func aGutterDraggedResizesTheTwoBesideItFirst() {
        let row = threeAcross()
        // The gutter between a and b (at 405) to 455: a grows by 50, b gives
        // it up, c keeps its size.
        let r = PaneLayout.dragged(row, boundary: 1, at: 455, sizes: [400, 400, 400])
        #expect(r.run == 0...2)
        #expect(r.sizes == [450, 350, 400])
    }

    @Test func aGutterDraggedOnTucksPanesAwayOneAfterAnother() {
        let row = threeAcross()
        // b gives way first; past its minimum c gives way to its own, then — there being
        // no room for both at their minimums — c tucks away (a strip of 36 and
        // its gutter at the end), then b.
        #expect(PaneLayout.dragged(row, boundary: 1, at: 500, sizes: [400, 400, 400]).sizes == [495, 305, 400])
        let one = PaneLayout.dragged(row, boundary: 1, at: 700, sizes: [400, 400, 400])
        #expect(one.run == 0...1, "c tucked")
        #expect(one.sizes == [695, 1220 - 700 - 5 - 46])
        let two = PaneLayout.dragged(row, boundary: 1, at: 800, sizes: [400, 400, 400])
        #expect(two.run == 0...1, "b still fits, at 415 with c's strip")
        // And at the edge, b too: its side is all strips, a has the rest.
        let edge = PaneLayout.dragged(row, boundary: 1, at: 1210, sizes: [400, 400, 400])
        #expect(edge.run == 0...0, "b tucked too")
        let rest: CGFloat = 1220 - 2 * 36 - 10
        #expect(edge.sizes == [rest])
        // The row never empties: a can't tuck from this gutter too.
        #expect(PaneLayout.dragged(row, boundary: 1, at: 0, sizes: [400, 400, 400]).run.count >= 1)
    }

    @Test func aGutterDraggedNeverBringsStripsOutOnItsOtherSide() {
        // a b on show, c d strips: the gutter between a and b dragged left
        // tucks a away and grows b; c and d stay strips however far it goes.
        let row = PaneLayout.Row(
            items: (0..<4).map { _ in [UUID()] }, run: 0...1, sizes: [554, 554],
            start: 0, extent: 1210, minimums: [300, 300, 300, 300], gap: 10, peek: 36)
        let sizes: [CGFloat?] = [554, 554, nil, nil]
        #expect(PaneLayout.dragged(row, boundary: 1, at: 559, sizes: sizes).run == 0...1)
        let left = PaneLayout.dragged(row, boundary: 1, at: 305, sizes: sizes)
        #expect(left.run == 0...1, "c stays a strip: \(left.run)")
        #expect(left.sizes[1] > 554, "b grew")
        let edge = PaneLayout.dragged(row, boundary: 1, at: 0, sizes: sizes)
        #expect(edge.run == 1...1, "a tucked, b the only one on show")
    }

    @Test func aStripPulledOutBringsOutItsPaneAlone() {
        // s0 s1 strips, a b on show: the grip between s1 and a pulled far
        // right brings out s1 alone — s0 behind it stays a strip — and the
        // panes on the other side tuck away to make room.
        let row = PaneLayout.Row(
            items: (0..<4).map { _ in [UUID()] }, run: 2...3, sizes: [554, 554],
            start: 0, extent: 1210, minimums: [300, 300, 300, 300], gap: 10, peek: 36)
        let sizes: [CGFloat?] = [nil, nil, 554, 554]
        let pulled = PaneLayout.dragged(row, boundary: 2, at: 700, sizes: sizes)
        #expect(pulled.run == 1...2, "s1 out, s0 still a strip, b tucked")
        #expect(abs(pulled.sizes[0] - (700 - 5 - 46)) < 0.001, "s1 takes all of its side")
        let far = PaneLayout.dragged(row, boundary: 2, at: 1200, sizes: sizes)
        #expect(far.run == 1...1, "a tucked too; s0 never came out")
    }

    @Test func aGutterDraggedBackPutsTheRowBackExactly() {
        let row = threeAcross()
        let sizes: [CGFloat?] = [400, 400, 400]
        let there = PaneLayout.dragged(row, boundary: 1, at: 1000, sizes: sizes)
        #expect(there.run != 0...2)
        let back = PaneLayout.dragged(row, boundary: 1, at: 405, sizes: sizes)
        #expect(back.run == 0...2 && back.sizes == [400, 400, 400])
    }

    @Test func aCollapseKeepsTheSizesOfThePanesStillOnShow() {
        let third: CGFloat = 1.0 / 3
        let ids = (0..<4).map { _ in [UUID()] }
        let state = PaneStackState()
        state.restack(.init(items: ids, run: 0...2, sizes: [300, 600, 300]), .collapse(.trailing))
        #expect(state.shares[Set(ids.joined())] == [third, 2 * third])
        state.restack(.init(items: ids, run: 1...2, sizes: [400, 400]), .expand(.leading))
        #expect(state.shares[Set(ids.joined())] == [third, third, third])
        // A pane in the middle minimized: the panes either side keep theirs.
        state.restack(.init(items: ids, run: 0...2, sizes: [300, 600, 300]), .minimize(1))
        #expect(state.shares[Set(ids.joined())] == [0.5, 0.5])
        #expect(state.pin(for: Set(ids.joined())) == .init(start: 0, count: 3, tucked: [1]))
    }

    @Test func aWindowTooSmallForTheCollapsedRunShowsItsFocusedPart() throws {
        let (node, views) = try row(4)
        let result = layout(node, width: 500, focus: [views[2]], pins: [key(views): .init(start: 1, count: 2)])
        #expect(result.stacks.first?.run == 2...2)
    }
}

struct PaneStackStateTests {
    @Test func collapsingARowLeavesTheRowsNestedInItAlone() {
        // A | (B over C): the column is one item of the row.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID()
        state.restack(.init(items: [[b], [c]], run: 0...1), .collapse(.trailing))
        state.restack(.init(items: [[a], [b, c]], run: 0...1), .collapse(.trailing))
        #expect(state.pin(for: [b, c]) == .init(start: 0, count: 1))
        #expect(state.pin(for: [a, b, c]) == .init(start: 0, count: 1))
    }

    @Test func aSwapKeepsTheRowCollapsed() {
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), elsewhere = UUID()
        state.restack(.init(items: [[a], [b], [c]], run: 0...2), .collapse(.trailing))
        #expect(state.pin(for: [a, b, c]) == .init(start: 0, count: 2))

        // c (tucked) swapped with a pane from another row: that pane is now
        // in this row's place, and the row is still collapsed.
        state.swap(c, elsewhere)
        #expect(state.pin(for: [a, b, elsewhere]) == .init(start: 0, count: 2))
        #expect(state.pin(for: [a, b, c]) == nil)
    }

    @Test func closingAPaneOnShowKeepsTheRowCollapsed() {
        // a b [c d] e f: c closes, and d alone is on show between the strips.
        let state = PaneStackState()
        let ids = (0..<6).map { _ in UUID() }
        let before = ids.map { [$0] }
        state.restack(.init(items: before, run: 1...4, sizes: [1, 1, 1, 1]), .collapse(.leading))
        state.restack(.init(items: before, run: 2...4, sizes: [1, 1, 1]), .collapse(.trailing))
        #expect(state.pin(for: Set(ids)) == .init(start: 2, count: 2))

        let after = before.filter { $0 != [ids[2]] }
        let saved = state.saved
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: Set(ids).subtracting([ids[2]])) == .init(start: 2, count: 1))
        #expect(state.shares[Set(ids).subtracting([ids[2]])] == nil, "one slot needs no shares")
        #expect(state.pin(for: Set(ids)) == nil, "a row not on screen has no collapse")
        // Undoing the close brings back the row as it was (the controller
        // restores what it saved with the tree).
        state.rowsDidChange(from: [after], to: [before])
        state.restore(saved)
        #expect(state.pin(for: Set(ids)) == .init(start: 2, count: 2))
    }

    @Test func closingAMinimizedPaneKeepsTheRunAndTheSizesOfItsPanes() {
        let state = PaneStackState()
        let ids = (0..<5).map { _ in UUID() }
        let before = ids.map { [$0] }
        state.restack(.init(items: before, run: 1...4, sizes: [1, 1, 2, 2]), .collapse(.trailing))
        #expect(state.pin(for: Set(ids)) == .init(start: 1, count: 3))
        let key = Set(ids).subtracting([ids[0]])
        let sizes = state.shares[Set(ids)]
        state.rowsDidChange(from: [before], to: [Array(before.dropFirst())])
        #expect(state.pin(for: key) == .init(start: 0, count: 3))
        #expect(state.shares[key] == sizes)
    }

    @Test func closingAPaneOnShowKeepsTheOthersSizes() throws {
        let state = PaneStackState()
        let ids = (0..<5).map { _ in UUID() }
        let before = ids.map { [$0] }
        // a [b c d] e, sized 1:1:2.
        state.restack(.init(items: before, run: 0...3, sizes: [1, 1, 1, 2]), .collapse(.leading))
        state.rowsDidChange(from: [before], to: [before.filter { $0 != [ids[2]] }])
        let key = Set(ids).subtracting([ids[2]])
        #expect(state.pin(for: key) == .init(start: 1, count: 2))
        let shares = try #require(state.shares[key])
        let expected: [CGFloat] = [1.0 / 3, 2.0 / 3]
        #expect(shares.count == 2)
        #expect(zip(shares, expected).allSatisfy { abs($0 - $1) < 1e-9 })
    }

    @Test func aPaneLeavingAColumnInsideARowKeepsBothCollapsed() {
        // a | (b / c / d), the row and the column each collapsed; c closes.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        state.restack(.init(items: [[b], [c], [d]], run: 0...2), .collapse(.trailing))
        state.restack(.init(items: [[a], [b, c, d], [e]], run: 0...2), .collapse(.trailing))
        state.rowsDidChange(
            from: [[[a], [b, c, d], [e]], [[b], [c], [d]]],
            to: [[[a], [b, d], [e]], [[b], [d]]])
        #expect(state.pin(for: [a, b, d, e]) == .init(start: 0, count: 2), "the row keeps its run")
        #expect(state.pin(for: [b, d]) == .init(start: 0, count: 1), "the column keeps its strip")
    }

    @Test func aColumnEmptiedIntoItsRowKeepsItsPlace() {
        // a | (b / (c | d)), the column minimized: b closes, and c | d joins
        // the outer row. Both pieces were minimized, and stay strips.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        state.restack(.init(items: [[a], [b, c, d]], run: 0...1), .collapse(.trailing))
        state.rowsDidChange(from: [[[a], [b, c, d]], [[b], [c, d]], [[c], [d]]], to: [[[a], [c], [d]]])
        #expect(state.pin(for: [a, c, d]) == .init(start: 0, count: 1))
    }

    @Test func aColumnOnShowEmptiedIntoItsRowIsOnShowWithItsStripsKept() {
        // x | (e / (g | h)) | c | d with x, the column on show and c, d
        // strips: e closes. g and h join the row on show; c, d stay strips
        // (seed 100 of the fuzz test brought them out).
        let state = PaneStackState()
        let x = UUID(), e = UUID(), g = UUID(), h = UUID(), c = UUID(), d = UUID()
        let before: [[UUID]] = [[x], [e, g, h], [c], [d]]
        state.restack(.init(items: before, run: 0...3, sizes: [1, 1, 1, 1]), .collapse(.trailing))
        state.restack(.init(items: before, run: 0...2, sizes: [1, 1, 1]), .collapse(.trailing))
        #expect(state.pin(for: Set(before.joined())) == .init(start: 0, count: 2))
        state.rowsDidChange(
            from: [before, [[e], [g, h]], [[g], [h]]],
            to: [[[x], [g], [h], [c], [d]]])
        let key: Set<UUID> = [x, g, h, c, d]
        #expect(state.pin(for: key) == .init(start: 0, count: 3))
        let shares = state.shares[key] ?? []
        // x keeps its half; the column's half is shared out between its pieces.
        let expected: [CGFloat] = [0.5, 0.25, 0.25]
        #expect(shares.count == 3 && zip(shares, expected).allSatisfy { abs($0 - $1) < 1e-9 }, "\(shares)")
    }

    @Test func aCollapsedRowMergingIntoACollapsedRowKeepsBothStrips() {
        // a | b | ((h | f) / e) | d: a, b and the column on show, d a strip;
        // inside the column, h | f with f a strip. e closes, and h | f joins
        // the outer row: a b h on show, f and d strips. Undone, both rows
        // come back as they were.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), h = UUID(), f = UUID(), e = UUID(), d = UUID()
        let outer: [[UUID]] = [[a], [b], [h, f, e], [d]]
        let column: [[UUID]] = [[h, f], [e]]
        let inner: [[UUID]] = [[h], [f]]
        state.restack(.init(items: inner, run: 0...1, sizes: [1, 1]), .collapse(.trailing))
        state.restack(.init(items: outer, run: 0...3, sizes: [1, 1, 1, 1]), .collapse(.trailing))
        let before = [outer, column, inner]
        let after: [[[UUID]]] = [[[a], [b], [h], [f], [d]]]
        let saved = state.saved
        state.rowsDidChange(from: before, to: after)
        #expect(state.pin(for: [a, b, h, f, d]) == .init(start: 0, count: 3))
        state.rowsDidChange(from: after, to: before)
        state.restore(saved)
        #expect(state.pin(for: Set(outer.joined())) == .init(start: 0, count: 3))
        #expect(state.pin(for: [h, f]) == .init(start: 0, count: 1))
    }

    @Test func piecesOfTwoItemsInOneAreNotGuessedAt() {
        // A row whose new item holds panes of two old ones is some other row.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        state.restack(.init(items: [[a], [b], [c], [d]], run: 0...3), .collapse(.trailing))
        state.rowsDidChange(from: [[[a], [b], [c], [d]]], to: [[[a], [b, c]], [[b], [c]]])
        #expect(state.pin(for: [a, b, c]) == nil)
    }

    @Test func aCollapseUndoneByFocusDoesNotComeBackWithTheRow() {
        // a [b] [c] collapsed; b splits down (the row is now a | (b/d) | c,
        // its collapse carried over). Focusing a brings the row back side by
        // side. Closing d gives back the row's old panes — whose collapse,
        // kept for an undo, is stale: it must not minimize a, the focused
        // pane (seed 117 of the fuzz test).
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let row: [[UUID]] = [[a], [b], [c]]
        state.restack(.init(items: row, run: 0...2, sizes: [1, 1, 1]), .collapse(.leading))
        let split: [[UUID]] = [[a], [b, d], [c]]
        state.rowsDidChange(from: [row], to: [split, [[b], [d]]])
        state.noteItems(split, fits: 3)
        #expect(state.pin(for: [a, b, c, d]) == .init(start: 1, count: 2))
        state.noteFocus(a)
        #expect(state.pin(for: [a, b, c, d]) == nil)
        state.rowsDidChange(from: [split, [[b], [d]]], to: [row])
        #expect(state.pin(for: [a, b, c]) == nil, "a stale collapse came back")
        #expect(state.pin(for: [a, b, c, d]) == nil)
    }

    /// a b [c] d e, collapsed by hand to c alone on show.
    private func collapsedToOne() -> (PaneStackState, [UUID], [[UUID]]) {
        let state = PaneStackState()
        let ids = (0..<5).map { _ in UUID() }
        let items = ids.map { [$0] }
        state.restack(.init(items: items, run: 1...3, sizes: [1, 1, 1]), .collapse(.leading))
        state.restack(.init(items: items, run: 2...3, sizes: [1, 1]), .collapse(.trailing))
        #expect(state.pin(for: Set(ids)) == .init(start: 2, count: 1))
        return (state, ids, items)
    }

    @Test func splittingAPaneOnShowAlongTheRowKeepsTheStrips() {
        // c splits right: a b [c x] d e.
        let (state, ids, before) = collapsedToOne()
        let x = UUID()
        var after = before
        after.insert([x], at: 3)
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: Set(ids + [x])) == .init(start: 2, count: 2))
        #expect(state.shares[Set(ids + [x])] == nil, "the run gained a slot")
    }

    @Test func splittingAPaneOnShowAcrossTheRowKeepsTheRow() throws {
        // c splits down: a b [c/x] d e — same items, one of them a column now.
        let state = PaneStackState()
        let ids = (0..<5).map { _ in UUID() }
        let before = ids.map { [$0] }
        state.restack(.init(items: before, run: 1...4, sizes: [1, 1, 1, 2]), .collapse(.leading))
        let x = UUID()
        var after = before
        after[2] = [ids[2], x]
        let sizes = state.shares[Set(ids)]
        state.rowsDidChange(from: [before], to: [after, [[ids[2]], [x]]])
        #expect(state.pin(for: Set(ids + [x])) == .init(start: 2, count: 3))
        #expect(state.shares[Set(ids + [x])] == sizes, "the same slots keep their sizes")
        #expect(state.pin(for: [ids[2], x]) == nil, "the new column is side by side")
    }

    @Test func addingAPaneAtTheFarEndOfTheRunPutsItOnShow() {
        // Before the run, too: x lands between b and c.
        let (state, ids, before) = collapsedToOne()
        let x = UUID()
        var after = before
        after.insert([x], at: 2)
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: Set(ids + [x])) == .init(start: 2, count: 2))
    }

    @Test func aPaneAddedAmongTheStripsIsAStripUntilItIsFocused() {
        // x lands between a and b: a x b [c] d e.
        for focusFirst in [false, true] {
            let (state, ids, before) = collapsedToOne()
            // Room for three on show.
            state.noteItems(before, fits: 3)
            state.noteFocus(ids[2])
            let x = UUID()
            var after = before
            after.insert([x], at: 1)
            let key = Set(ids + [x])
            if focusFirst {
                // The focus lands before the tree change is seen.
                state.noteFocus(x)
                state.rowsDidChange(from: [before], to: [after])
            } else {
                state.rowsDidChange(from: [before], to: [after])
                #expect(state.pin(for: key) == .init(start: 3, count: 1), "a strip, unfocused")
                state.noteFocus(x)
            }
            // Focused, it comes out like any strip, and alone: b, between
            // it and c, stays a blade.
            #expect(state.pin(for: key) == .init(start: 1, count: 3, tucked: [2]), "focusFirst: \(focusFirst)")
        }
    }

    @Test func aFocusLandingBeforeOrAfterTheSplitGivesTheSameRow() {
        var pins: [PaneLayout.Pin?] = []
        for focusFirst in [false, true] {
            let (state, ids, before) = collapsedToOne()
            state.noteFocus(ids[2])
            let x = UUID()
            var after = before
            after.insert([x], at: 3)
            if focusFirst { state.noteFocus(x) }
            state.rowsDidChange(from: [before], to: [after])
            // The window has room for one card on show.
            state.noteItems(after, fits: 1)
            if !focusFirst { state.noteFocus(x) }
            pins.append(state.pin(for: Set(ids + [x])))
        }
        #expect(pins[0] == pins[1])
        #expect(pins[0] == .init(start: 2, count: 2))
    }

    @Test func undoingACloseBringsBackTheRowAsItWas() {
        // a b [c] d e: a closes and the row carries on as b [c] d e. Undone,
        // the row it was comes back from what was saved with the tree.
        let (state, ids, before) = collapsedToOne()
        let after = before.filter { $0 != [ids[0]] }
        let saved = state.saved
        state.rowsDidChange(from: [before], to: after.isEmpty ? [] : [after])
        #expect(state.pin(for: Set(ids.dropFirst())) == .init(start: 1, count: 1))
        state.rowsDidChange(from: [after], to: [before])
        state.restore(saved)
        #expect(state.pin(for: Set(ids)) == .init(start: 2, count: 1))
    }

    @Test func aPaneMovedWithinTheRowKeepsTheSamePanesOnShow() {
        // a b [c] d e: a dropped beside e — b [c] d e a, still c on show.
        let (state, ids, before) = collapsedToOne()
        let after = Array(before.dropFirst()) + [before[0]]
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: Set(ids)) == .init(start: 1, count: 1))
    }

    @Test func aSwapWithinTheRowSwapsWhatIsOnShow() {
        // a b [c] d e: e dropped on c trades places with it, and is on show.
        let (state, ids, before) = collapsedToOne()
        state.swap(ids[2], ids[4])
        var after = before
        after.swapAt(2, 4)
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: Set(ids)) == .init(start: 2, count: 1))
    }

    @Test func aRowGainingANewColumnIsNotGuessedAt() {
        // a | (b / c) collapsed; a splits down. The new column a / x is not a
        // row anyone collapsed.
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), x = UUID()
        state.restack(.init(items: [[a], [b, c]], run: 0...1), .collapse(.trailing))
        state.rowsDidChange(
            from: [[[a], [b, c]], [[b], [c]]],
            to: [[[a, x], [b, c]], [[a], [x]], [[b], [c]]])
        #expect(state.pin(for: [a, x, b, c]) == .init(start: 0, count: 1))
        #expect(state.pin(for: [a, x]) == nil)
    }

    @Test func focusingAMinimizedPaneWithNoRoomCollapsesTheNearestPaneOnShow() {
        let state = PaneStackState()
        let ids = (0..<4).map { _ in UUID() }
        state.restack(.init(items: ids.map { [$0] }, run: 0...2), .collapse(.trailing))
        state.noteItems(ids.map { [$0] }, fits: 2)
        state.noteFocus(ids[3])
        #expect(state.pin(for: Set(ids)) == .init(start: 0, count: 4, tucked: [1, 2]),
                "b, on show nearest d, minimizes where it stands; c stays a blade")
    }

    @Test func focusingAMinimizedPaneWithRoomRestoresTheSplit() {
        // Two panes, one minimized: clicking it brings the split back.
        let state = PaneStackState()
        let ids = (0..<2).map { _ in UUID() }
        state.restack(.init(items: ids.map { [$0] }, run: 0...1, sizes: [600, 600]), .collapse(.trailing))
        #expect(state.pin(for: Set(ids)) == .init(start: 0, count: 1))
        state.noteItems(ids.map { [$0] }, fits: 2)
        state.noteFocus(ids[1])
        #expect(state.pin(for: Set(ids)) == nil)
        #expect(state.shares[Set(ids)] == nil)
    }
}
