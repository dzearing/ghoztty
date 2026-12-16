import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// Putting the caret in a pane never changes whether any OTHER pane is
/// minimized. The user's report: a pane minimized at the top, the caret put
/// in the pane at the bottom, and one of the top panes came back out.
///
/// Each case builds a window whose top part has a blade, puts the caret in a
/// pane on show at the top, then moves it to the pane at the bottom by one
/// focus path, and checks every pane is as minimized (or not) as it was.
@MainActor
@Suite(.serialized)
final class FocusKeepsCollapsedTests {
    private var opened: [TerminalController] = []
    private var mode: Ghostty.Config.MacOSWindowMode?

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

    private func settle(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The panes drawn as strips.
    private func strips(_ window: NSWindow) -> Set<UUID> {
        Set(all(PaneStackTabView.self, in: window.contentView!).filter { $0.isStrip }.compactMap { $0.pane?.id })
    }

    private func terminal() throws -> PaneView {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let app = try #require(ghostty.app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'cat'"
        return PaneView(surface: Ghostty.SurfaceView(app, baseConfig: config))
    }

    enum Layout: String, CaseIterable, CustomTestStringConvertible {
        /// A row of three across the top, the first minimized into a blade
        /// on its leading edge; one pane across the bottom.
        case rowAboveAPane
        /// The same, the LAST of the top row minimized (a trailing blade).
        case rowWithATrailingBladeAboveAPane
        /// Three panes stacked top to bottom, the top one minimized.
        case columnWithTheTopMinimized
        var testDescription: String { rawValue }
    }

    enum Path: String, CaseIterable, CustomTestStringConvertible {
        /// A real click (in-process events) in the bottom pane.
        case click
        /// `goto_split:down` from the pane with the caret.
        case gotoSplitDown
        /// What `+…--focus` does to a terminal pane (`bringForward`).
        case focusSurface
        /// The caret moved to the bottom pane, then the window resigns key
        /// and becomes key again.
        case windowResignsAndBecomesKey
        /// The caret moved to the bottom pane, then (single-window mode) a
        /// switch to another workspace and back.
        case workspaceSwitch
        var testDescription: String { rawValue }
    }

    /// How the pane was minimized.
    enum Minimize: String, CaseIterable {
        /// A gutter drag's restack, the caret in another pane on show.
        case restack
        /// A double-click on its header, the caret in it: the first click
        /// focuses it, the second minimizes it and the caret moves to the
        /// nearest pane on show (`keepFocusOnShow`).
        case headerDoubleClick
    }

    struct Case: CustomTestStringConvertible {
        let layout: Layout
        let minimize: Minimize
        let path: Path
        let mode: Ghostty.Config.MacOSWindowMode
        var testDescription: String { "\(layout) \(minimize) \(path) \(mode)" }
    }

    static let cases: [Case] = Layout.allCases.flatMap { layout in
        Minimize.allCases.flatMap { minimize in
            Path.allCases.flatMap { path in
                [Ghostty.Config.MacOSWindowMode.separate, .single]
                    .filter { path != .workspaceSwitch || $0 == .single }
                    .map { Case(layout: layout, minimize: minimize, path: path, mode: $0) }
            }
        }
    }

    /// Builds the layout; returns the controller, its window, the panes (the
    /// minimized one first, the bottom one last) and the pane with the caret.
    private func build(_ layout: Layout, _ minimize: Minimize) async throws -> (TerminalController, NSWindow, [PaneView], PaneView) {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let panes = try (0..<4).map { _ in try terminal() }
        var tree = SplitTree<PaneView>(view: panes[0])
        let top: [PaneView], bottom = panes[3], minimized: PaneView, side: PaneLayout.Side
        switch layout {
        case .rowAboveAPane, .rowWithATrailingBladeAboveAPane:
            tree = try tree.inserting(view: panes[3], at: panes[0], direction: .down)
            tree = try tree.inserting(view: panes[1], at: panes[0], direction: .right)
            tree = try tree.inserting(view: panes[2], at: panes[1], direction: .right)
            top = Array(panes[0...2])
            if layout == .rowAboveAPane {
                minimized = panes[0]; side = .leading
            } else {
                minimized = panes[2]; side = .trailing
            }
        case .columnWithTheTopMinimized:
            tree = try tree.inserting(view: panes[1], at: panes[0], direction: .down)
            tree = try tree.inserting(view: panes[3], at: panes[1], direction: .down)
            top = [panes[0], panes[1]]
            minimized = panes[0]; side = .leading
        }
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = TerminalController.newWindow(ghostty, tree: tree)
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        for _ in 0..<100 where controller.window?.isVisible != true { await settle(0.1) }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.setContentSize(NSSize(width: 1400, height: 900))
        window.makeKeyAndOrderFront(nil)
        let caret = top.first { $0 !== minimized }!
        window.makeFirstResponder(caret.surfaceView)
        await settle(1.5)

        switch minimize {
        case .restack:
            // Collapse the row the minimized pane is in, from its side.
            let row = try #require(
                PaneLayout.rows(controller.surfaceTree.visibleTree.root)
                    .first { $0.count > 1 && $0.contains([minimized.id]) },
                "a row with the minimized pane as an item of its own")
            controller.performSplitAction(
                .restack(.init(items: row, run: 0...(row.count - 1)), .collapse(side)))
        case .headerDoubleClick:
            for clicks in 1...2 {
                let event = try #require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
                PaneHeaderCommands.headerClicked(minimized, event: event)
                await settle(0.05)
            }
        }
        await settle(0.8)
        #expect(strips(window) == [minimized.id], "\(layout): the pane is minimized")
        #expect(window.firstResponder === caret.surfaceView || minimize == .headerDoubleClick)
        #expect((window.firstResponder as? NSView).map { r in panes.contains { $0.surfaceView === r } } == true)
        _ = bottom
        return (controller, window, panes, caret)
    }

    @Test(arguments: cases)
    func focusingTheBottomPaneLeavesTheBladesAlone(_ c: Case) async throws {
        mode = c.mode
        WindowMode.overrideForTesting = c.mode
        if c.mode == .single { WorkspaceHost.shared.resetForTesting() }
        let (controller, window, panes, _) = try await build(c.layout, c.minimize)
        let bottom = panes[3]
        let before = strips(window)
        let stack = controller.paneStackState
        let pinsBefore = String(describing: stack.pins)

        try await focus(bottom, by: c.path, in: controller, window)
        await settle(1.5)
        let shown = controller.window ?? window
        let responder = shown.firstResponder
        let where_ = panes.firstIndex { $0.surfaceView === responder }.map { "pane \($0)" }
            ?? responder.map { String(describing: type(of: $0)) } ?? "nil"
        #expect(responder === bottom.surfaceView,
                "the caret moved to the bottom pane (it is in \(where_))")
        #expect(strips(shown) == before,
                "\(c): strips were \(before.map { id in panes.firstIndex { $0.id == id }! }), now \(strips(shown).map { id in panes.firstIndex { $0.id == id }! }); pins before \(pinsBefore) after \(stack.pins)")
    }

    /// Put the caret in `bottom` by `path`.
    private func focus(_ bottom: PaneView, by path: Path, in controller: TerminalController, _ window: NSWindow) async throws {
        switch path {
        case .click:
            let view = try #require(bottom.surfaceView)
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                NSApp.sendEvent(event)
                await settle(0.05)
            }
        case .gotoSplitDown:
            let from = try #require(window.firstResponder as? Ghostty.SurfaceView)
            NotificationCenter.default.post(
                name: Ghostty.Notification.ghosttyFocusSplit, object: from,
                userInfo: [Ghostty.Notification.SplitDirectionKey: Ghostty.SplitFocusDirection.down])
        case .focusSurface:
            controller.focusSurface(try #require(bottom.surfaceView))
        case .windowResignsAndBecomesKey:
            window.makeFirstResponder(bottom.surfaceView)
            await settle(0.5)
            let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.makeKeyAndOrderFront(nil)
            await settle(0.5)
            window.makeKeyAndOrderFront(nil)
            other.close()
        case .workspaceSwitch:
            window.makeFirstResponder(bottom.surfaceView)
            await settle(0.5)
            let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
            let other = TerminalController.newWindow(
                ghostty, tree: SplitTree<PaneView>(view: try terminal()), activate: false)
            opened.append(other)
            await settle(0.5)
            #expect(WorkspaceHost.shared.show(other))
            await settle(0.8)
            #expect(WorkspaceHost.shared.show(controller))
        }
    }

    // MARK: - A side pane made room

    /// The user's flow: an agent opens a side pane beside the pane it runs
    /// in (`+split --view`, no focus) in a row with no room for all of it.
    /// The side pane comes on show and the caller makes room as a strip.
    /// Putting the caret in the pane below must leave the row as it is:
    /// the row's most recently focused pane is a strip there, and a row's
    /// run used to slide to show it whenever the layout was redone — the
    /// side pane went into a strip and the caller came out.
    @Test(arguments: SidePaneCase.cases)
    func aSidePaneRowKeepsItsStripsWhenThePaneBelowIsFocused(_ c: SidePaneCase) async throws {
        mode = c.mode
        WindowMode.overrideForTesting = c.mode
        if c.mode == .single { WorkspaceHost.shared.resetForTesting() }
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let panes = try (0..<3).map { _ in try terminal() }
        var tree = SplitTree<PaneView>(view: panes[0])
        tree = try tree.inserting(view: panes[2], at: panes[0], direction: .down)
        tree = try tree.inserting(view: panes[1], at: panes[0], direction: .right)
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = TerminalController.newWindow(ghostty, tree: tree)
        opened.append(controller)
        controller.paneSidebarState.isHidden = true
        for _ in 0..<100 where controller.window?.isVisible != true { await settle(0.1) }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        let m = PaneLayout.Metrics.minimumPaneSize
        window.setContentSize(NSSize(width: 2 * m.width + 3 * PaneElevation.gap + 40, height: 900))
        window.makeKeyAndOrderFront(nil)
        let caller = panes[c.caller]
        window.makeFirstResponder(caller.surfaceView)
        await settle(1.5)
        #expect(strips(window).isEmpty, "two fit side by side")

        let added = try #require(controller.newViewerSplit(
            atPane: caller, direction: .right, viewer: ViewerView(location: "about:blank")))
        for _ in 0..<50 where strips(window).isEmpty { await settle(0.1) }
        await settle(0.8)
        let before = strips(window)
        #expect(!before.contains(added.id), "the side pane is on show")
        #expect(before.contains(caller.id), "the caller made room")
        #expect(window.firstResponder === caller.surfaceView, "the caller keeps the caret")

        try await focus(panes[2], by: c.path, in: controller, window)
        await settle(1.5)
        let shown = controller.window ?? window
        #expect(shown.firstResponder === panes[2].surfaceView, "the caret moved to the bottom pane")
        func name(_ id: UUID) -> String { id == added.id ? "side pane" : panes.firstIndex { $0.id == id }.map { "pane \($0)" } ?? "?" }
        #expect(strips(shown) == before,
                "\(c): strips were \(before.map(name)), now \(strips(shown).map(name))")
    }

    struct SidePaneCase: CustomTestStringConvertible {
        /// Which of the top row's two panes opens the side pane.
        let caller: Int
        let path: Path
        let mode: Ghostty.Config.MacOSWindowMode
        var testDescription: String { "caller \(caller) \(path) \(mode)" }

        static let cases: [SidePaneCase] = [0, 1].flatMap { caller in
            Path.allCases.flatMap { path in
                [Ghostty.Config.MacOSWindowMode.separate, .single]
                    .filter { path != .workspaceSwitch || $0 == .single }
                    .map { SidePaneCase(caller: caller, path: path, mode: $0) }
            }
        }
    }
}
