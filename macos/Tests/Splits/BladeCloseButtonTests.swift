import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// The ✕ on a minimized pane (a strip): at the top of a vertical blade, at
/// the right end of a horizontal strip. In REAL windows, clicked with real
/// NSEvents through `NSWindow.sendEvent`.
@MainActor
@Suite(.serialized)
struct BladeCloseButtonTests {
    private typealias H = PaneHeaderWindowTests

    init() {
        Ghostty.Config.paneHeaderOverride = true
        Ghostty.Config.paneStyleOverride = nil
    }

    // MARK: Harness

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func strips(_ window: NSWindow) -> Set<UUID> {
        Set(all(PaneStackTabView.self, in: window.contentView!).filter { $0.isStrip }.compactMap { $0.pane?.id })
    }

    /// The part of `pane`'s strip that shows, in window coordinates.
    private func strip(_ pane: PaneView, in window: NSWindow) throws -> CGRect {
        let tab = try #require(all(PaneStackTabView.self, in: window.contentView!).first { $0.isStrip && $0.pane === pane })
        return tab.convert(tab.bounds, to: nil)
    }

    /// Where the ✕ belongs: in the square at a vertical blade's top, or at a
    /// horizontal strip's right end.
    private func closePoint(_ rect: CGRect) -> NSPoint {
        let half = PaneLayout.Metrics.peek / 2
        return rect.height > rect.width
            ? NSPoint(x: rect.midX, y: rect.maxY - half)
            : NSPoint(x: rect.maxX - half, y: rect.midY)
    }

    /// A viewer: nothing runs in it, so closing it asks nothing.
    private func viewer(_ title: String) throws -> PaneView {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blade-close-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(title).md")
        try "# \(title)\n".write(to: file, atomically: true, encoding: .utf8)
        return PaneView(viewer: ViewerView(location: file.path))
    }

    /// `0 1 [2 3] 4 5` in a row (vertical blades) or a column (horizontal
    /// strips): two strips at each end, two terminals on show, the caret in
    /// pane 3. The strips are viewers but for `terminalStrip`. `tabOnLast`
    /// shares pane 5's place, on show in it.
    private func collapsed(
        column: Bool, terminalStrip: Int? = nil, titles: [String]? = nil, tabOnLast: PaneView? = nil
    ) async throws -> (TerminalController, NSWindow, [PaneView]) {
        let app = try H.app()
        let panes = try (0..<6).map { i in
            [2, 3].contains(i) || i == terminalStrip
                ? H.terminalPane(app) : try viewer(titles?[i] ?? "strip-\(i)")
        }
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<6 { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: column ? .down : .right) }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = try await H.open(tree, width: column ? 900 : 1600, height: column ? 1000 : 600)
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        if let tabOnLast { #expect(controller.tabPane(tabOnLast, onto: panes[5], focus: false)) }
        window.makeFirstResponder(panes[3].surfaceView)
        await H.settle(1.2)
        let last = tabOnLast ?? panes[5]
        let items = (panes.dropLast() + [last]).map { [$0.id] }
        controller.performSplitAction(.restack(.init(items: items, run: 1...4), .collapse(.leading)))
        controller.performSplitAction(.restack(.init(items: items, run: 2...4), .collapse(.trailing)))
        await H.settle(1)
        #expect(strips(window) == ids(panes, 0, 1, 4).union([last.id]))
        return (controller, window, panes)
    }

    private func ids(_ panes: [PaneView], _ indexes: Int...) -> Set<UUID> { Set(indexes.map { panes[$0].id }) }

    // MARK: Tests

    /// ✕ closes exactly its pane: every other strip stays one at every step
    /// on the way, the closed one is never brought out first, and the caret
    /// never leaves the pane it was in. Each strip in turn, at both ends.
    @Test(arguments: [false, true])
    func theCloseButtonClosesExactlyThatPane(column: Bool) async throws {
        let (controller, window, panes) = try await collapsed(column: column)
        defer { controller.close() }
        var left = panes
        for index in [1, 5, 0, 4] {
            let closing = panes[index]
            left.removeAll { $0 === closing }
            let others = ids(panes, 0, 1, 4, 5).intersection(left.map(\.id))
            await H.click(closePoint(try strip(closing, in: window)), in: window)
            var wrong: Set<String> = []
            for _ in 0..<40 {
                if !strips(window).isSuperset(of: others) { wrong.insert("another strip came out") }
                if closing.holdsKeyboardFocus { wrong.insert("the pane was focused on its way out") }
                // Held by nobody for an instant while the grid is rebuilt
                // (`SurfaceView.caretInTransit`), never by another pane.
                if left.contains(where: { $0 !== panes[3] && $0.holdsKeyboardFocus }) {
                    wrong.insert("another pane took the caret")
                }
                await H.settle(0.025)
            }
            #expect(wrong.isEmpty, "closing strip \(index)")
            try #require(controller.surfaceTree.map(\.id) == left.map(\.id), "closing strip \(index)")
            #expect(strips(window) == others, "closing strip \(index)")
            #expect(panes[3].holdsKeyboardFocus, "closing strip \(index)")
        }
    }

    /// Anywhere else on the strip is still the strip: a click beside or past
    /// the ✕ brings the pane out.
    @Test(arguments: [false, true])
    func aClickElsewhereOnTheStripStillBringsItOut(column: Bool) async throws {
        let (controller, window, panes) = try await collapsed(column: column)
        defer { controller.close() }
        let rect = try strip(panes[4], in: window)
        // Just past the ✕'s square, toward the title.
        let past = PaneLayout.Metrics.peek + 4
        await H.click(column ? NSPoint(x: rect.maxX - past, y: rect.midY) : NSPoint(x: rect.midX, y: rect.maxY - past),
                      in: window)
        await H.settle(1.2)
        #expect(controller.surfaceTree.map(\.id) == panes.map(\.id))
        #expect(!strips(window).contains(panes[4].id), "the strip came out")
        #expect(panes[4].isFocusedPane)
    }

    /// A strip with something running asks first, as the header's ✕ does —
    /// and stays a strip behind the question, and after Cancel.
    @Test func aRunningProcessIsConfirmedFirst() async throws {
        let (controller, window, panes) = try await collapsed(column: false, terminalStrip: 4)
        defer { controller.close() }
        #expect(await H.poll(timeout: 5) { panes[4].needsConfirmQuit })
        await H.click(closePoint(try strip(panes[4], in: window)), in: window)
        #expect(await H.poll(timeout: 3) { window.attachedSheet != nil }, "Close Terminal? is up")
        #expect(strips(window) == ids(panes, 0, 1, 4, 5))
        controller.dismissCloseConfirmation()
        await H.settle(0.8)
        #expect(controller.surfaceTree.contains { $0 === panes[4] })
        #expect(strips(window) == ids(panes, 0, 1, 4, 5))
    }

    /// A press on the ✕ is the button's: a drag from it picks nothing up,
    /// and let go off the button it does nothing.
    @Test(arguments: [false, true])
    func aDragFromTheCloseButtonStartsNothing(column: Bool) async throws {
        let (controller, window, panes) = try await collapsed(column: column)
        defer { controller.close() }
        let at = closePoint(try strip(panes[4], in: window))
        // Required, not expected: a real drag session waits on the physical
        // button, so sending it these events would hang the test host.
        try #require(!(H.hit(window, at) is PaneDragSourceView), "the drag source has the ✕'s press")
        let away = NSPoint(x: at.x - 80, y: at.y - 80)
        for (type, point) in [(NSEvent.EventType.leftMouseDown, at), (.leftMouseDragged, away), (.leftMouseUp, away)] {
            window.sendEvent(try #require(H.mouse(type, point, in: window)))
            #expect(!PaneDragSession.shared.isDragging)
        }
        await H.settle(0.8)
        #expect(controller.surfaceTree.map(\.id) == panes.map(\.id))
        #expect(strips(window) == ids(panes, 0, 1, 4, 5))
    }

    /// A minimized place with tabs: ✕ closes the tab on show, as the
    /// header's does. The tab before it takes the strip, which stays one.
    @Test func withTabsItClosesTheTabOnShow() async throws {
        let tab = try viewer("tab")
        let (controller, window, panes) = try await collapsed(column: false, tabOnLast: tab)
        defer { controller.close() }
        #expect(controller.surfaceTree.tabGroup(of: tab.id)?.active == tab.id)

        await H.click(closePoint(try strip(tab, in: window)), in: window)
        await H.settle(1)
        #expect(controller.surfaceTree.map(\.id) == panes.map(\.id), "only the tab on show closed")
        #expect(strips(window) == ids(panes, 0, 1, 4, 5))
        #expect(panes[3].holdsKeyboardFocus, "the caret moved")
    }

    /// The caret in a viewer: the window still remembers the terminal it was
    /// last in. Closing that terminal, minimized since, takes the caret from
    /// nobody.
    @Test func closingTheTerminalLastFocusedLeavesTheCaretInTheViewer() async throws {
        let app = try H.app()
        let first = try viewer("first"), second = try viewer("second")
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/usr/bin/true"
        config.waitAfterCommand = true
        let terminal = PaneView(surface: Ghostty.SurfaceView(app, baseConfig: config))
        var tree = try SplitTree(view: first).inserting(view: second, at: first, direction: .right)
        tree = try tree.inserting(view: terminal, at: second, direction: .right)
        let controller = try await H.open(SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: []), width: 1500)
        defer { controller.close() }
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        window.makeFirstResponder(terminal.surfaceView)
        await H.settle(0.6)
        first.viewerView?.focusContent()
        await H.settle(0.6)
        #expect(first.holdsKeyboardFocus)
        #expect(controller.focusedSurface === terminal.surfaceView)
        controller.performSplitAction(.restack(
            .init(items: [first, second, terminal].map { [$0.id] }, run: 0...2), .collapse(.trailing)))
        await H.settle(1)
        #expect(strips(window) == [terminal.id])
        #expect(await H.poll(timeout: 5) { !terminal.needsConfirmQuit })
        // With no events ending in a test, opening the window shares the
        // close's undo group: let it expire first (`undo-timeout`, 5s).
        await H.settle(5)

        await H.click(closePoint(try strip(terminal, in: window)), in: window)
        #expect(await H.poll(timeout: 3) { !controller.surfaceTree.contains { $0 === terminal } })
        await H.settle(0.8)
        #expect(first.holdsKeyboardFocus, "the caret was taken from the viewer")

        // Undone, the terminal is back in its strip and the caret stays.
        try #require(window.undoManager?.canUndo == true)
        window.undoManager?.undo()
        await H.settle(1)
        try #require(window.contentView != nil)
        #expect(controller.surfaceTree.contains { $0 === terminal })
        #expect(strips(window) == [terminal.id])
        #expect(first.holdsKeyboardFocus, "the undo took the caret")
    }

    /// The title is cut before the ✕: nothing of a title too long for its
    /// strip is drawn between the ✕ and the strip's end, in either style.
    /// Captures: `/tmp/pane-stack-snapshots/blade-close-*.png`.
    @Test(arguments: [false, true], [false, true])
    func aLongTitleStopsBeforeTheCloseButton(column: Bool, flat: Bool) async throws {
        Ghostty.Config.paneStyleOverride = flat ? .flat : .elevated
        defer { Ghostty.Config.paneStyleOverride = nil }
        let long = String(repeating: "a-very-long-title-", count: 11)
        let (controller, window, panes) = try await collapsed(
            column: column, titles: [long, "short", "", "", "short", long])
        defer { controller.close() }
        try FileManager.default.createDirectory(
            atPath: "/tmp/pane-stack-snapshots", withIntermediateDirectories: true)
        try await H.capture(
            window, to: "/tmp/pane-stack-snapshots/blade-close-\(column ? "column" : "row")-\(flat ? "flat" : "elevated").png")

        for pane in [panes[0], panes[5]] {
            let size = try strip(pane, in: window).size
            let axis: PaneLayout.Direction = column ? .vertical : .horizontal
            let title = PaneStackTabFace.titleFrame(in: size, axis: axis)
            let close = PaneStackTabFace.closeFrame(in: size, axis: axis)
            #expect(!title.intersects(close))
            #expect(CGRect(origin: .zero, size: size).contains(close))
            #expect(CGRect(origin: .zero, size: size).contains(title))
        }
    }
}
