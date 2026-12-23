import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// When what the user asked for has no room in a row — a blade brought out,
/// a new pane — the pane on show used LEAST RECENTLY gives way, and is SWEPT
/// to the row's edge, grouped with the strips already there. Only
/// room-making sweeps: a blade the user made stays where they left it.
struct MakingRoomTests {
    typealias Pin = PaneLayout.Pin

    /// Room for `fits` items on show.
    private func room(_ fits: Int) -> (Pin) -> Bool { { $0.shown.count <= fits } }

    /// The user's example: a, b, c open, a clicked — least recent to most:
    /// b, c, a. A new pane opens left of a, and with room for three, b gives
    /// way (not a, nearest the edge), swept to the nearer edge: N a c |b|.
    @Test func theLeastRecentlyUsedPaneGivesWayAndIsSweptToTheNearerEdge() {
        // Row N a b c; a focused (0), c before it (1), b before that (2).
        let rank: [Int: Int] = [1: 0, 3: 1, 2: 2]
        let made = Pin.makingRoom(on: [0, 1, 2, 3], keep: [0, 1], fits: room(3), rank: { rank[$0] })
        #expect(made.gaveWay == [2], "b, used least recently")
        let swept = Pin.sweeping(made.gaveWay, on: made.on, of: 4)
        #expect(swept.order == [0, 1, 3, 2], "N a c |b|")
        #expect(swept.on == [0, 1, 2])
    }

    /// Room for three: a a blade, b c d on show, b used least recently.
    /// Clicking a gives way with b, swept to the edge nearer it, where a
    /// was: |b| a c d.
    @Test func bringingOutABladeWithNoRoomSweepsTheLeastRecentlyUsedPaneAside() {
        let pin = Pin(shown: [1, 2, 3])!
        let rank: [Int: Int] = [2: 0, 3: 1, 1: 2]
        let made = pin.restoringGivingWay(0, of: 4, fits: room(3), rank: { rank[$0] })
        #expect(made.pin == Pin(shown: [0, 2, 3]))
        #expect(made.gaveWay == [1])
        #expect(Pin.sweeping(made.gaveWay, on: Set(made.pin!.shown), of: 4).order == [1, 0, 2, 3])
    }

    /// A pane swept aside goes to the edge that has strips already, beside
    /// the panes on show — even when the other edge is nearer it.
    @Test func aSweptPaneJoinsTheStripsAlreadyAtAnEdge() {
        // |s| a b c d, c gives way: |s| |c| a b d — not |s| a b d |c|.
        let swept = Pin.sweeping([3], on: [1, 2, 4], of: 5)
        #expect(swept.order == [0, 3, 1, 2, 4])
        #expect(swept.on == [2, 3, 4])
        // a b c d |s|, b gives way: a c d |b| |s|.
        #expect(Pin.sweeping([1], on: [0, 2, 3], of: 5).order == [0, 2, 3, 1, 4])
    }

    /// A pane that gave way at an edge stays put: there is nothing to sweep —
    /// it never crosses the row to join strips at the other edge.
    @Test func aPaneThatGaveWayAtTheEdgeStaysThere() {
        #expect(Pin.sweeping([0], on: [1, 2, 3], of: 4).order == [0, 1, 2, 3])
        #expect(Pin.sweeping([3], on: [0, 1, 2], of: 4).order == [0, 1, 2, 3])
        // |s| a b c, c gives way: |s| a b |c|.
        #expect(Pin.sweeping([3], on: [1, 2], of: 4).order == [0, 1, 2, 3])
    }

    /// Blades the user left between panes on show stay where they are; only
    /// the pane that gave way moves.
    @Test func theUsersMidRowBladesStayWhereTheyAre() {
        // a |b| c d e, room for three, a least recent of a c d e: it gives
        // way at its edge; b, the user's blade, stays between a and c.
        let rank: [Int: Int] = [4: 0, 3: 1, 2: 2, 0: 3]
        let made = Pin.makingRoom(on: [0, 2, 3, 4], keep: [4], fits: room(3), rank: { rank[$0] })
        #expect(made.gaveWay == [0])
        let swept = Pin.sweeping(made.gaveWay, on: made.on, of: 5)
        #expect(swept.order == [0, 1, 2, 3, 4], "a is at the edge already; b stays mid-row")
        #expect(Pin(shown: swept.on) == Pin(start: 2, count: 3))
    }

    /// Panes never focused give way first; between two that never were, the
    /// one nearest what was asked for.
    @Test func panesNeverFocusedGiveWayFirstNearestTheNewOne() {
        let made = Pin.makingRoom(on: [0, 1, 2, 3], keep: [3], fits: room(2), rank: { $0 == 0 ? 0 : nil })
        #expect(made.gaveWay == [2, 1])
        #expect(made.on == [0, 3])
    }

    /// The pane that was asked for, and the focused one, never give way; nor
    /// does the last pane on show.
    @Test func whatWasAskedForNeverGivesWay() {
        let made = Pin.makingRoom(on: [0, 1], keep: [0, 1], fits: room(1), rank: { _ in nil })
        #expect(made.gaveWay.isEmpty)
    }

    // MARK: The state

    /// A blade brought out of a full row: the least recently used pane on
    /// show gives way, and the window is asked to sweep it to the edge.
    @Test func focusingABladeAsksTheWindowToSweepThePaneThatGaveWay() {
        let state = PaneStackState()
        let ids = (0..<4).map { _ in UUID() }
        let items = ids.map { [$0] }
        // a |b c d|: a a blade; focus d, then b, then c — d least recent.
        state.restack(.init(items: items, run: 0...3), .minimize(0))
        state.noteItems(items, fits: 3)
        for i in [3, 1, 2] { state.noteFocus(ids[i]) }
        var swept: [([[UUID]], [Int])] = []
        state.sweep = { swept.append(($0, $1)) }
        state.noteFocus(ids[0])
        #expect(state.pin(for: Set(ids)) == Pin(shown: [0, 1, 2]), "d gave way")
        #expect(swept.isEmpty, "d is at the edge already")

        // a b c |d|, least recent to most: b, c, a. Focusing d, b gives way,
        // swept to the edge nearer it.
        state.noteFocus(ids[3])
        #expect(state.pin(for: Set(ids)) == Pin(shown: [0, 2, 3]), "b, used least recently, gave way")
        #expect(swept.count == 1)
        #expect(swept.first?.0 == items)
        #expect(swept.first?.1 == [1, 0, 2, 3], "b swept to the edge nearer it: |b| a c d")
    }

    /// A pane joining a row that has no room for it beside the others: the
    /// least recently used gives way — never the new one, nor the focused
    /// one — and the row is collapsed with it a strip.
    @Test func aPaneJoiningAFullRowMakesTheLeastRecentlyUsedPaneGiveWay() {
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), s = UUID()
        let before: [[UUID]] = [[a], [b], [c]]
        // Room for three; focus a, c, then b (a least recent).
        state.noteRooms([Set([a, b, c]): .init(extent: 3, card: 1, gap: 0, peek: 0, items: 3)])
        for id in [a, c, b] { state.noteFocus(id) }
        var swept: [[Int]] = []
        state.sweep = { swept.append($1) }
        // An agent's side pane, right of b, the caret staying in b.
        let after: [[UUID]] = [[a], [b], [s], [c]]
        state.rowsDidChange(from: [before], to: [after])
        #expect(state.pin(for: [a, b, c, s]) == Pin(shown: [1, 2, 3]), "a gave way: |a| b s c")
        #expect(swept.isEmpty, "a is at the edge already")
    }

    /// A pane joining a row with room for it changes nothing.
    @Test func aPaneJoiningARowWithRoomCollapsesNothing() {
        let state = PaneStackState()
        let a = UUID(), b = UUID(), n = UUID()
        state.noteRooms([Set([a, b]): .init(extent: 3, card: 1, gap: 0, peek: 0, items: 2)])
        state.noteFocus(a)
        state.rowsDidChange(from: [[[a], [b]]], to: [[[n], [a], [b]]])
        #expect(state.pin(for: [a, b, n]) == nil)
    }

    /// A row that did not fit before a pane joined it (a window too small for
    /// it) is the layout's to show: no one is collapsed for the new pane.
    @Test func aRowThatDidNotFitBeforeIsLeftToTheLayout() {
        let state = PaneStackState()
        let a = UUID(), b = UUID(), c = UUID(), n = UUID()
        state.noteRooms([Set([a, b, c]): .init(extent: 2, card: 1, gap: 0, peek: 0, items: 3)])
        state.noteFocus(a)
        state.rowsDidChange(from: [[[a], [b], [c]]], to: [[[n], [a], [b], [c]]])
        #expect(state.pin(for: [a, b, c, n]) == nil)
    }

    // MARK: The tree

    /// A sweep reorders the row's items in the tree, each keeping its share.
    @MainActor @Test func sweepingARowReordersItsItemsKeepingTheirShares() throws {
        let app = try PaneHeaderWindowTests.app()
        let panes = (0..<4).map { _ in PaneHeaderWindowTests.terminalPane(app) }
        defer { for pane in panes { pane.surfaceView?.releaseClosedSurface() } }
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<4 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let items = panes.map { [$0.id] }
        let swept = tree.reorderingRow(items, order: [0, 1, 3, 2], visible: { _ in true })
        #expect(PaneLayout.rows(swept.root).first == [[panes[0].id], [panes[1].id], [panes[3].id], [panes[2].id]])
        let rect = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let widths = try #require(swept.root).calculateViewBounds(in: rect).map(\.bounds.width)
        #expect(widths.allSatisfy { abs($0 - 250) < 0.5 }, "each keeps its quarter: \(widths)")
        #expect(tree.reorderingRow([[UUID()]], order: [0], visible: { _ in true }).root == tree.root,
                "no such row: unchanged")
    }
}

/// The same, in real windows: ⌘D in a full row, the new pane before the
/// focused one, and its arrival in two beats — the room is made, then it
/// fades in where it lands.
@MainActor
@Suite(.serialized)
final class MakingRoomWindowTests {
    private typealias H = PaneHeaderWindowTests
    private var opened: [TerminalController] = []

    init() {
        Ghostty.Config.paneHeaderOverride = true
        Ghostty.Config.paneStyleOverride = nil
    }

    deinit {
        MainActor.assumeIsolated {
            for controller in opened.reversed() where !controller.windowHasClosed {
                controller.forceCloseWindow()
            }
            for controller in opened {
                for pane in controller.surfaceTree { pane.surfaceView?.releaseClosedSurface() }
            }
        }
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func strips(_ window: NSWindow) -> Set<UUID> {
        Set(all(PaneStackTabView.self, in: window.contentView!).filter { $0.isStrip }.compactMap { $0.pane?.id })
    }

    private func card(_ id: UUID, in window: NSWindow) -> PaneCardView? {
        all(PaneCardView.self, in: window.contentView!).first { $0.paneID == id }
    }

    /// The user's example, in a window with room for three: a, b, c open, a
    /// clicked. A new pane by hand opens LEFT of a; b, used least recently,
    /// gives way and is swept to the far edge: N a c |b|. The new card waits
    /// unseen while the room is made, then fades in where it is, never
    /// moving, the others still.
    @Test func aNewPaneOpensBeforeTheFocusedOneAndTheLeastRecentlyUsedGivesWay() async throws {
        let app = try H.app()
        let panes = (0..<3).map { _ in H.terminalPane(app) }
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<3 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = try await H.open(tree, width: 860, height: 600)
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        for pane in [panes[1], panes[2], panes[0]] {
            window.makeFirstResponder(pane.surfaceView)
            await H.settle(0.4)
        }
        try #require(strips(window).isEmpty, "room for three")

        controller.splitPane(panes[0], .left)
        // Watch the new card arrive.
        var samples: [(alpha: CGFloat, frame: CGRect, others: [CGRect])] = []
        var newID: UUID?
        let start = Date()
        while Date().timeIntervalSince(start) < 1.5 {
            if newID == nil { newID = controller.surfaceTree.first { !panes.contains($0) }?.id }
            if let id = newID, let view = card(id, in: window) {
                let others = panes.compactMap { card($0.id, in: window)?.frame }
                samples.append((view.alphaValue, view.frame, others))
            }
            await H.settle(0.008)
        }
        let new = try #require(controller.surfaceTree.first { !panes.contains($0) })

        // The row: N a c |b|.
        #expect(PaneLayout.rows(controller.surfaceTree.visibleTree.root).first
                == [[new.id], [panes[0].id], [panes[2].id], [panes[1].id]], "N a c b in the tree")
        #expect(strips(window) == [panes[1].id], "b gave way")
        #expect(new.isFocusedPane, "the new pane has the caret")
        let n = H.card(of: new), a = H.card(of: panes[0])
        #expect(n.maxX <= a.minX + 0.5, "the new pane opened left of a: \(n) \(a)")

        // The arrival: unseen while the others move, then a fade in place.
        try #require(samples.count > 10, "sampled the arrival")
        #expect(samples.first?.alpha == 0, "not drawn as it lands")
        let fading = samples.filter { $0.alpha > 0 && $0.alpha < 1 }
        #expect(!fading.isEmpty, "it faded in")
        #expect(Set(fading.map { $0.frame }).count <= 1, "it never moved while it faded in")
        for (sample, next) in zip(fading, fading.dropFirst()) {
            #expect(next.alpha >= sample.alpha, "the fade only rises")
            for (x, y) in zip(sample.others, next.others) {
                #expect(abs(x.minX - y.minX) <= PaneStageView.arrivalLanded,
                        "nothing moves while it fades in: \(x) → \(y)")
            }
        }
        #expect(samples.last?.alpha == 1, "fully in")
    }

    /// A pane added where there is room glides the others aside and fades
    /// in the same way; no pane gives way.
    @Test func aNewPaneWithRoomFadesInAndCollapsesNothing() async throws {
        let app = try H.app()
        let panes = (0..<2).map { _ in H.terminalPane(app) }
        let tree = try SplitTree<PaneView>(view: panes[0]).inserting(view: panes[1], at: panes[0], direction: .right)
        let controller = try await H.open(tree, width: 1400, height: 600)
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.makeFirstResponder(panes[1].surfaceView)
        await H.settle(0.8)
        controller.splitPane(panes[1], .left)
        var alphas: [CGFloat] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1.2 {
            if let new = controller.surfaceTree.first(where: { !panes.contains($0) }),
               let view = card(new.id, in: window) { alphas.append(view.alphaValue) }
            await H.settle(0.008)
        }
        #expect(strips(window).isEmpty)
        #expect(alphas.first == 0 && alphas.last == 1, "faded in: \(alphas.prefix(3)) … \(alphas.suffix(3))")
        let new = try #require(controller.surfaceTree.first { !panes.contains($0) })
        #expect(H.card(of: new).maxX <= H.card(of: panes[1]).minX + 0.5, "left of the focused pane")
    }
}
