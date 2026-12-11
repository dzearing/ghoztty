import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// Dropping panes in and out of collapsed rows: a pane put among strips
/// stays a strip and leaves the row as it is; a strip put where a pane on
/// show goes — a split, a header, a gap between cards — comes out.
@MainActor
@Suite(.serialized)
struct PaneBladeDropWindowTests {
    typealias H = PaneHeaderWindowTests

    init() {
        Ghostty.Config.paneHeaderOverride = true
    }

    /// (p0 | p1 | p2 | p3 | p4) over x, the top row collapsed from the
    /// leading side twice: p0 and p1 strips, p2…p4 on show.
    static func window() async throws -> (TerminalController, NSWindow, [PaneView], PaneView) {
        let panes = try (0..<5).map { try PaneTabsWindowTests.printing("P\($0)") }
        let x = try PaneTabsWindowTests.printing("XXXX")
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<5 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        tree = try tree.insertingAtTopLevel(view: x, side: .down)
        let controller = try await H.open(tree, width: 1400, height: 800)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.makeFirstResponder(panes[4].surfaceView)
        await H.settle(1)
        let items = panes.map { [$0.id] }
        controller.performSplitAction(.restack(.init(items: items, run: 0...4), .collapse(.leading)))
        controller.performSplitAction(.restack(.init(items: items, run: 1...4), .collapse(.leading)))
        await H.settle(1)
        #expect(Self.minimized(controller, panes) == [true, true, false, false, false], "the setup")
        return (controller, window, panes, x)
    }

    static func minimized(_ controller: TerminalController, _ panes: [PaneView]) -> [Bool] {
        let rows = PaneLayout.rows(controller.surfaceTree.visibleTree.root)
        return panes.map { controller.paneStackState.isMinimized($0.id, in: rows) }
    }

    /// A strip's rect, in window coordinates.
    static func strip(_ pane: PaneView, in window: NSWindow) throws -> NSRect {
        let tab = try #require(PaneStackTabView.all(in: window)[pane.id], "no strip for the pane")
        return tab.convert(tab.bounds, to: nil)
    }

    static func drag(to point: NSPoint, in window: NSWindow) {
        PaneDragSession.shared.update(screenPoint: window.convertPoint(toScreen: point))
    }

    static var collapsed: Bool?? {
        if case .reorder(_, _, _, _, let collapsed) = PaneDragSession.shared.target { return .some(collapsed) }
        return .none
    }

    /// A pane dragged between two strips, or beside the outer one, lands as
    /// a strip there: the row keeps its cards on show and the caret stays.
    @Test func aPaneDroppedAmongStripsStaysAStrip() async throws {
        let (controller, window, panes, x) = try await Self.window()
        defer { controller.close() }
        let s0 = try Self.strip(panes[0], in: window), s1 = try Self.strip(panes[1], in: window)

        PaneDragSession.shared.begin(pane: x, from: controller)
        Self.drag(to: NSPoint(x: (s0.maxX + s1.minX) / 2, y: s0.midY), in: window)
        #expect(Self.collapsed == .some(true), "\(String(describing: PaneDragSession.shared.target))")
        PaneDragSession.shared.end(commit: true)
        await H.settle(1)
        let row = [panes[0], x, panes[1], panes[2], panes[3], panes[4]]
        #expect(Self.minimized(controller, row) == [true, true, true, false, false, false],
                "x went in among the strips: \(Self.minimized(controller, row))")
        #expect(!x.holdsKeyboardFocus, "focusing it would bring it out")
    }

    /// The gap between a strip and a card: its strip side lands the pane a
    /// strip; its card side lands it on show, with the caret.
    @Test func theGapBetweenAStripAndACardHasTwoSides() async throws {
        let (controller, window, panes, x) = try await Self.window()
        defer { controller.close() }
        let s1 = try Self.strip(panes[1], in: window)
        let c2 = H.card(of: panes[2])
        let mid = (s1.maxX + c2.minX) / 2

        PaneDragSession.shared.begin(pane: x, from: controller)
        Self.drag(to: NSPoint(x: mid - 6, y: c2.midY), in: window)
        #expect(Self.collapsed == .some(true), "strip side: \(String(describing: PaneDragSession.shared.target))")
        Self.drag(to: NSPoint(x: mid + 6, y: c2.midY), in: window)
        #expect(Self.collapsed == .some(false), "card side: \(String(describing: PaneDragSession.shared.target))")
        PaneDragSession.shared.end(commit: true)
        await H.settle(1)
        let shown = controller.surfaceTree.visibleLeaves.filter {
            !controller.paneStackState.isMinimized($0.id, in: PaneLayout.rows(controller.surfaceTree.visibleTree.root))
        }
        #expect(shown.contains { $0 === x }, "on show")
        #expect(await H.poll(timeout: 1) { x.holdsKeyboardFocus })
        #expect(Self.minimized(controller, [panes[0], panes[1]]) == [true, true], "the strips stay strips")
    }

    /// A strip goes where any pane goes: onto a header it becomes a tab
    /// there, onto a pane's edge it splits it — on show either way.
    @Test func aStripGoesWhereAnyPaneGoes() async throws {
        let (controller, window, panes, x) = try await Self.window()
        defer { controller.close() }
        let cardX = H.card(of: x)
        let ref = PaneDropWindowRef(controller)

        PaneDragSession.shared.begin(pane: panes[0], from: controller, isBlade: true)
        Self.drag(to: NSPoint(x: cardX.midX, y: cardX.maxY - PaneHeaderMetrics.height / 2), in: window)
        #expect(PaneDragSession.shared.target == .tab(window: ref, place: x.id, index: 1),
                "\(String(describing: PaneDragSession.shared.target))")
        Self.drag(to: NSPoint(x: cardX.maxX - 60, y: cardX.midY), in: window)
        #expect(PaneDragSession.shared.target == .split(window: ref, pane: x.id, direction: .right),
                "\(String(describing: PaneDragSession.shared.target))")
        Self.drag(to: NSPoint(x: cardX.midX, y: cardX.midY), in: window)
        #expect(PaneDragSession.shared.target == nil, "never a swap")
        Self.drag(to: NSPoint(x: cardX.maxX - 60, y: cardX.midY), in: window)
        PaneDragSession.shared.end(commit: true)
        await H.settle(1)
        let rows = PaneLayout.rows(controller.surfaceTree.visibleTree.root)
        #expect(!controller.paneStackState.isMinimized(panes[0].id, in: rows), "it came out")
        #expect(Self.minimized(controller, [panes[1]]) == [true], "the other strip stays")
    }

    /// Moved between two cards of its own row, a strip comes on show;
    /// moved among strips it stays one.
    @Test func aStripMovedInItsRow() async throws {
        let (controller, window, panes, _) = try await Self.window()
        defer { controller.close() }
        let c3 = H.card(of: panes[3]), c4 = H.card(of: panes[4])

        PaneDragSession.shared.begin(pane: panes[0], from: controller, isBlade: true)
        Self.drag(to: NSPoint(x: (c3.maxX + c4.minX) / 2, y: c3.midY), in: window)
        #expect(Self.collapsed == .some(false), "\(String(describing: PaneDragSession.shared.target))")
        PaneDragSession.shared.end(commit: true)
        await H.settle(1)
        let row = [panes[1], panes[2], panes[3], panes[0], panes[4]]
        #expect(Self.minimized(controller, [panes[0]]) == [false], "\(Self.minimized(controller, row))")
    }
}
