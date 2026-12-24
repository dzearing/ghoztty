import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// A pane the user collapsed into a blade stays a blade until the user brings
/// THAT pane out. The user's report: "I minimize a few panes into blades.
/// Then when I click the farthest pane to expand, the blades inwards of it
/// also expand."
///
/// Each case lays four panes out in a row (vertical blades) or a column
/// (horizontal strips), the user minimizes three of them into blades at one
/// edge, and brings the farthest one out. Only it comes out: the two between
/// stay blades, in the middle of the row now, in tree order. In REAL
/// windows, clicked with real NSEvents through `NSWindow.sendEvent`.
@MainActor
@Suite(.serialized)
final class BladesStayPutTests {
    private typealias H = PaneHeaderWindowTests
    private var opened: [TerminalController] = []
    private var mode: Ghostty.Config.MacOSWindowMode?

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
            if mode == .single {
                SessionLayoutManifest.shared.flushWrites()
                WorkspaceHost.shared.resetForTesting()
            }
            WindowMode.overrideForTesting = nil
        }
    }

    // MARK: Harness

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The panes drawn as strips.
    private func strips(_ window: NSWindow) -> Set<UUID> {
        Set(all(PaneStackTabView.self, in: window.contentView!).filter { $0.isStrip }.compactMap { $0.pane?.id })
    }

    /// The part of `pane`'s strip that shows, in window coordinates.
    private func strip(_ pane: PaneView, in window: NSWindow) throws -> CGRect {
        let tab = try #require(all(PaneStackTabView.self, in: window.contentView!).first { $0.isStrip && $0.pane === pane })
        return tab.convert(tab.bounds, to: nil)
    }

    /// Where a click on a strip lands: past its ✕, toward its title.
    private func clickPoint(_ rect: CGRect) -> NSPoint {
        let past = PaneLayout.Metrics.peek + 6
        return rect.height > rect.width
            ? NSPoint(x: rect.midX, y: rect.maxY - past)
            : NSPoint(x: rect.maxX - past, y: rect.midY)
    }

    private func ids(_ panes: [PaneView], _ indexes: Int...) -> Set<UUID> { Set(indexes.map { panes[$0].id }) }

    private func names(_ set: Set<UUID>, _ panes: [PaneView]) -> [Int] {
        set.compactMap { id in panes.firstIndex { $0.id == id } }.sorted()
    }

    enum Edge: String, CaseIterable, CustomTestStringConvertible {
        /// A, B and C minimized at the leading edge, D on show; A brought out.
        case leading
        /// B, C and D minimized at the trailing edge, A on show; D brought out.
        case trailing
        var testDescription: String { rawValue }
    }

    struct Case: CustomTestStringConvertible {
        let column: Bool
        let edge: Edge
        var testDescription: String { "\(column ? "column" : "row") \(edge)" }
    }

    static let cases: [Case] = [false, true].flatMap { column in Edge.allCases.map { Case(column: column, edge: $0) } }

    /// Four terminals `A B C D` in a row (or column), every one on show; the
    /// user minimizes three into blades at `edge`, the caret in the fourth.
    /// Returns the controller, its window, and the panes in tree order.
    private func collapsed(
        column: Bool, edge: Edge, width: CGFloat? = nil, height: CGFloat? = nil
    ) async throws -> (TerminalController, NSWindow, [PaneView]) {
        let app = try H.app()
        let panes = (0..<4).map { _ in H.terminalPane(app) }
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<4 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: column ? .down : .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = try await H.open(
            tree, width: width ?? (column ? 900 : 1600), height: height ?? (column ? 1000 : 600))
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        let caret = edge == .leading ? panes[3] : panes[0]
        window.makeFirstResponder(caret.surfaceView)
        await H.settle(1.2)
        let items = panes.map { [$0.id] }
        for k in 0..<3 {
            let run = edge == .leading ? k...3 : 0...(3 - k)
            controller.performSplitAction(.restack(.init(items: items, run: run), .collapse(edge == .leading ? .leading : .trailing)))
        }
        await H.settle(1)
        let minimized = edge == .leading ? ids(panes, 0, 1, 2) : ids(panes, 1, 2, 3)
        try #require(strips(window) == minimized, "three blades at the \(edge) edge")
        return (controller, window, panes)
    }

    /// The farthest blade of `edge`: A for leading blades, D for trailing.
    private func farthest(_ panes: [PaneView], _ edge: Edge) -> PaneView {
        edge == .leading ? panes[0] : panes[3]
    }

    // MARK: Tests

    /// The user's report: a click on the farthest blade brings out that pane
    /// alone. The two between stay blades, between it and the pane on show.
    @Test(arguments: cases)
    func expandingTheFarthestBladeBringsOutOnlyIt(_ c: Case) async throws {
        let (_, window, panes) = try await collapsed(column: c.column, edge: c.edge)
        let far = farthest(panes, c.edge)
        await H.click(clickPoint(try strip(far, in: window)), in: window)
        await H.settle(1.2)
        #expect(names(strips(window), panes) == [1, 2],
                "\(c): only the clicked blade came out (strips are \(names(strips(window), panes)))")
        #expect(far.isFocusedPane, "the caret went to the pane brought out")
    }

    /// The middle blades stay blades through what happens around them: the
    /// window shrinking past a card and growing back, the caret moving
    /// between the panes either side of them, the window losing key — in
    /// either window mode. Only the user brings one out, and then just it.
    @Test(arguments: [Ghostty.Config.MacOSWindowMode.separate, .single])
    func theMiddleBladesStayThroughResizesAndFocusChanges(mode: Ghostty.Config.MacOSWindowMode) async throws {
        self.mode = mode
        WindowMode.overrideForTesting = mode
        if mode == .single { WorkspaceHost.shared.resetForTesting() }
        let (controller, window, panes) = try await collapsed(column: false, edge: .leading)
        await H.click(clickPoint(try strip(panes[0], in: window)), in: window)
        await H.settle(1.2)
        try #require(names(strips(window), panes) == [1, 2], "a |b|c| d")
        let shown = { self.names(self.strips(controller.window ?? window), panes) }

        // Shrunk past a card, the pane without the caret goes to the edge
        // for want of room; grown back, the row is the user's again.
        window.setContentSize(NSSize(width: 520, height: 600))
        await H.settle(1.2)
        #expect(!strips(window).contains(panes[0].id), "the pane with the caret stays on show")
        window.setContentSize(NSSize(width: 1600, height: 600))
        await H.settle(1.2)
        #expect(shown() == [1, 2], "after a resize: \(shown())")

        // The caret between the panes on show either side.
        Ghostty.moveFocus(to: panes[3])
        await H.settle(0.8)
        #expect(shown() == [1, 2], "focus in d: \(shown())")
        Ghostty.moveFocus(to: panes[0])
        await H.settle(0.8)
        #expect(shown() == [1, 2], "focus in a: \(shown())")
        controller.focusSurface(try #require(panes[3].surfaceView))
        await H.settle(0.8)
        #expect(shown() == [1, 2], "+… --focus on d: \(shown())")

        // The window resigns key and becomes key again.
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        await H.settle(0.5)
        window.makeKeyAndOrderFront(nil)
        other.close()
        await H.settle(1)
        #expect(shown() == [1, 2], "after the window became key again: \(shown())")

        // Brought out by the user, a middle blade comes out alone.
        await H.click(clickPoint(try strip(panes[2], in: window)), in: window)
        await H.settle(1.2)
        #expect(shown() == [1], "c came out, b stays: \(shown())")
        #expect(panes[2].isFocusedPane)
    }

    /// A pane in the middle of the row minimized by a double-click on its
    /// header becomes a blade where it stands, between its neighbours; a
    /// click on the blade brings it back.
    @Test(arguments: [false, true])
    func aMiddlePaneMinimizedByItsHeaderStaysWhereItStands(column: Bool) async throws {
        let app = try H.app()
        let panes = (0..<4).map { _ in H.terminalPane(app) }
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<4 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: column ? .down : .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = try await H.open(tree, width: column ? 900 : 1600, height: column ? 1000 : 600)
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.makeFirstResponder(panes[0].surfaceView)
        await H.settle(1.2)
        #expect(controller.canMinimizePane(panes[1]), "a pane in the middle may be minimized")
        for clicks in 1...2 {
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
            PaneHeaderCommands.headerClicked(panes[1], event: event)
            await H.settle(0.05)
        }
        await H.settle(1)
        #expect(names(strips(window), panes) == [1], "b is a blade")
        let blade = try strip(panes[1], in: window)
        let a = try #require(panes[0].surfaceView).convert(panes[0].surfaceView!.bounds, to: nil)
        let c = try #require(panes[2].surfaceView).convert(panes[2].surfaceView!.bounds, to: nil)
        if column {
            #expect(blade.maxY < a.minY && blade.minY > c.maxY, "between a and c: \(blade) a \(a) c \(c)")
        } else {
            #expect(blade.minX > a.maxX && blade.maxX < c.minX, "between a and c: \(blade) a \(a) c \(c)")
        }
        #expect(!panes[1].isFocusedPane, "the caret left the blade")

        await H.click(clickPoint(blade), in: window)
        await H.settle(1.2)
        #expect(strips(window).isEmpty, "b came back out")
    }
}
