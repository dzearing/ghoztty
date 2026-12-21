import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// Single-window mode: switching workspaces leaves every scroll position in
/// the window alone — the terminals' (grid, scrollback offset, scrollbar) and
/// the sidebar's own list. See docs/reference/window-modes.md.
@MainActor
@Suite(.serialized)
final class SwitchKeepsScrollTests {
    private var opened: [TerminalController] = []
    private let defaultsKeys: (expanded: Bool, hidden: Bool, width: CGFloat, order: [String], all: Bool, unfolded: Set<UUID>)

    init() {
        let shared = PaneSidebarSharedState.shared
        defaultsKeys = (shared.isExpanded, shared.isHidden, shared.width, shared.windowOrder,
                        shared.showsAllWindows, shared.unfoldedWindows)
        WindowMode.overrideForTesting = .single
        WorkspaceHost.shared.resetForTesting()
        shared.isHidden = false
        shared.isExpanded = true
        shared.width = 260
        shared.windowOrder = []
        shared.showsAllWindows = true
    }

    deinit {
        MainActor.assumeIsolated {
            for controller in opened.reversed() where !controller.windowHasClosed {
                controller.forceCloseWindow()
            }
            for controller in opened {
                for pane in controller.surfaceTree { pane.surfaceView?.releaseClosedSurface() }
            }
            SessionLayoutManifest.shared.flushWrites()
            WorkspaceHost.shared.resetForTesting()
            WindowMode.overrideForTesting = nil
            let shared = PaneSidebarSharedState.shared
            shared.showsAllWindows = defaultsKeys.all
            shared.unfoldedWindows = defaultsKeys.unfolded
            shared.windowOrder = defaultsKeys.order
            shared.width = defaultsKeys.width
            shared.isExpanded = defaultsKeys.expanded
            shared.isHidden = defaultsKeys.hidden
        }
    }

    // MARK: Helpers

    private var host: WorkspaceHost { .shared }

    private func settle(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func poll(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await settle(0.05)
        }
        return condition()
    }

    private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// A terminal with 500 rows of scrollback, then quiet.
    private func terminal(_ ghostty: Ghostty.App) throws -> PaneView {
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'i=0; while [ $i -lt 500 ]; do echo line $i of a terminal with scrollback; i=$((i+1)); done; cat'"
        return PaneView(surface: Ghostty.SurfaceView(try #require(ghostty.app), baseConfig: config))
    }

    private func workspace(_ ghostty: Ghostty.App, _ title: String, panes: Int = 1) async throws -> (TerminalController, [PaneView]) {
        let views = try (0..<panes).map { _ in try terminal(ghostty) }
        var tree = SplitTree<PaneView>(view: views[0])
        for (previous, view) in zip(views, views.dropFirst()) {
            tree = try tree.inserting(view: view, at: previous, direction: .right)
        }
        let controller = TerminalController.newWindow(ghostty, tree: tree, activate: opened.isEmpty)
        opened.append(controller)
        controller.windowTitleOverride = title
        if controller.isParked {
            _ = await poll(timeout: 5) { controller.contentContainer != nil }
        } else {
            _ = await poll(timeout: 10) { controller.window?.isVisible == true }
            let window = try #require(controller.window)
            window.setContentSize(NSSize(width: 1100, height: 600))
            WindowInUse.setInUseForTesting(window, true)
        }
        return (controller, views)
    }

    /// A click on `target`'s row in the sidebar: what the row's own click
    /// handler does.
    private func clickRow(_ target: TerminalController) {
        PaneSidebarSharedState.shared.clickedWindow = target.paneSidebarState.windowID
        target.bringForward()
    }

    /// Everything about one terminal's scroll state, as a string: equal
    /// strings are an unchanged scrollbar.
    private func scrollState(_ pane: PaneView) -> String {
        guard let view = pane.surfaceView, let surface = view.surface else { return "none" }
        let size = ghostty_surface_size(surface)
        let bar = view.scrollbar.map { "\($0.offset)+\($0.len)/\($0.total)" } ?? "-"
        var thumb = "-"
        if let scroll = view.enclosingScrollView {
            thumb = "y \(scroll.contentView.bounds.origin.y) doc \(scroll.documentView?.frame.height ?? -1)"
                + " view \(scroll.contentView.bounds.size)"
            if let scroller = scroll.verticalScroller {
                thumb += " knob \(scroller.doubleValue) \(scroller.knobProportion)"
            }
        }
        return "\(size.columns)x\(size.rows) \(size.width_px)x\(size.height_px) bar \(bar) \(thumb)"
    }

    /// Samples as each turn of the run loop ends, after Core Animation has
    /// committed: what the person sees, frame by frame.
    private final class TurnSampler {
        private var observer: CFRunLoopObserver?
        init(_ sample: @escaping () -> Void) {
            observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) { _, _ in sample() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        func stop() {
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
        }
    }

    // MARK: Terminals

    enum Style: String, CaseIterable { case elevated, flat }

    /// Kept for good: an app freed with its surfaces still closing crashes.
    private static var flatApp: Ghostty.App?

    private func app(_ style: Style) throws -> Ghostty.App {
        if style == .elevated { return try #require((NSApp.delegate as? AppDelegate)?.ghostty) }
        if let app = Self.flatApp { return app }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("switch-scroll-\(UUID()).conf")
        try "macos-pane-style = flat\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = Ghostty.App(configPath: file.path)
        Self.flatApp = app
        return app
    }

    @Test(arguments: Style.allCases)
    func aSwitchNeverResizesOrScrollsATerminal(_ style: Style) async throws {
        let ghostty = try app(style)
        try #require(ghostty.config.macosPaneStyle.rawValue == style.rawValue)

        // Wide enough a row that some of it is minimized into blades.
        let (a, panesA) = try await workspace(ghostty, "scroll a", panes: 5)
        let (b, panesB) = try await workspace(ghostty, "scroll b", panes: 2)
        await settle(1.2)
        let panes = panesA + panesB
        var sizes: [[String]] = panes.map { _ in [] }
        for (i, pane) in panes.enumerated() {
            pane.surfaceView?.onSetSizeForTesting = { sizes[i].append("\($0)x\($1)") }
        }
        // Each on show once, drawn (the core reports its scrollbar as it
        // draws), then one pane of each scrolled up.
        clickRow(b)
        await settle(0.6)
        clickRow(a)
        await settle(0.6)
        for panes in [panesA, panesB] {
            _ = panes[0].surfaceView?.surfaceModel?.perform(action: "scroll_to_row:100")
        }
        await settle(0.3)
        clickRow(b)
        await settle(0.6)
        clickRow(a)
        await settle(0.6)

        var history: [[String]] = panes.map { [scrollState($0)] }
        #expect(panesA[0].surfaceView?.scrollbar?.offset == 100, "the first pane is scrolled up into its history")
        let sampler = TurnSampler { [self] in
            for (i, pane) in panes.enumerated() {
                let now = scrollState(pane)
                if history[i].last != now { history[i].append(now) }
            }
        }
        for _ in 0..<2 {
            clickRow(b)
            await settle(0.6)
            clickRow(a)
            await settle(0.6)
        }
        sampler.stop()
        for i in panes.indices {
            let name = i < panesA.count ? "a\(i)" : "b\(i - panesA.count)"
            #expect(history[i].count == 1, "\(name)'s scroll state changed: \(history[i].joined(separator: "\n -> "))")
            #expect(Set(sizes[i]).count <= 1, "\(name) was sent sizes \(sizes[i])")
        }
    }

    /// The sidebar's column changed while a workspace was parked (collapsed,
    /// or dragged wider): it takes its new grid while parked, as for a window
    /// resize, and none on being shown.
    @Test func aSidebarChangeReachesParkedTerminalsBeforeTheyAreShown() async throws {
        let ghostty = try app(.elevated)
        let (a, _) = try await workspace(ghostty, "column a")
        let (b, panesB) = try await workspace(ghostty, "column b", panes: 2)
        await settle(1)
        clickRow(b)
        await settle(0.5)
        clickRow(a)
        await settle(0.5)
        let sidebar = PaneSidebarSharedState.shared
        for change in ["collapse", "expand", "widen"] {
            var parked: [String] = []
            for pane in panesB { pane.surfaceView?.onSetSizeForTesting = { parked.append("\($0)x\($1)") } }
            switch change {
            case "collapse": a.setPaneSidebarExpanded(false)
            case "expand": a.setPaneSidebarExpanded(true)
            default: sidebar.width = 330
            }
            await settle(1.2)
            #expect(!parked.isEmpty, "\(change): the parked terminals were not laid out")
            let before = panesB.map(scrollState).map { $0.prefix { $0 != " " } }
            var shown: [String] = []
            let last = Set(parked.suffix(2))
            for pane in panesB { pane.surfaceView?.onSetSizeForTesting = { shown.append("\($0)x\($1)") } }
            clickRow(b)
            await settle(0.8)
            #expect(Set(shown).isSubset(of: last), "\(change): shown, they were resized from \(parked) to \(shown)")
            #expect(panesB.map(scrollState).map { $0.prefix { $0 != " " } } == before)
            clickRow(a)
            await settle(0.4)
        }
    }

    // MARK: The sidebar

    /// Where the sidebar on show is scrolled to.
    private func sidebar() -> PaneSidebarScrollSyncView? {
        host.window?.contentView.flatMap { all(PaneSidebarScrollSyncView.self, in: $0).first }
    }

    enum Scroll: CaseIterable { case middle, bottom }

    /// The sidebar is one list to the person looking at the one window:
    /// clicking a row changes which is selected, and nothing scrolls.
    @Test(arguments: Scroll.allCases)
    func aSwitchNeverScrollsTheSidebar(_ position: Scroll) async throws {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        for i in 0..<14 {
            // Some with more rows than others, some grouped.
            let title = i < 4 ? "lone \(i)" : "group \(i % 2): wt \(i)"
            let (c, _) = try await workspace(ghostty, title, panes: i % 3 + 1)
            PaneSidebarSharedState.shared.unfoldedWindows.insert(c.paneSidebarState.windowID)
        }
        await settle(1.5)
        let first = try #require(sidebar())
        let clip = try #require(first.enclosingScrollView?.contentView)
        let document = try #require(clip.documentView)
        let maxY = document.frame.height - clip.bounds.height
        try #require(maxY > 200, "the list overflows")
        clip.scroll(to: NSPoint(x: 0, y: position == .middle ? 150 : maxY))
        first.enclosingScrollView?.reflectScrolledClipView(clip)
        await settle(0.5)

        func state() -> String {
            guard let view = sidebar(), let scroll = view.enclosingScrollView else { return "no list" }
            let y = view.scrollOffset ?? scroll.contentView.bounds.origin.y
            return "y \(y.rounded()) of \((scroll.documentView?.frame.height ?? -1).rounded())"
        }
        var history = [state()]
        let sampler = TurnSampler {
            let now = state()
            if history.last != now { history.append(now) }
        }
        // Twice round: each one's first time on show, then the next.
        for round in 0..<2 {
            for target in [opened[7], opened[2], opened[13], opened[0]] {
                history.append("[\(round) -> \(target.windowTitleOverride ?? "")]")
                clickRow(target)
                await settle(0.4)
            }
        }
        // One opened as Cmd-N opens it adds its row; the list stays put.
        history.append("[new]")
        let fresh = TerminalController.newWindow(
            ghostty, tree: SplitTree<PaneView>(view: try terminal(ghostty)), activate: true)
        opened.append(fresh)
        await settle(0.6)
        sampler.stop()
        let opening = history.suffix(from: history.lastIndex(of: "[new]")!).dropFirst()
        history.removeLast(opening.count + 1)
        #expect(host.active === fresh)
        if position == .middle {
            #expect(opening.allSatisfy { $0.hasPrefix("y 150.0 ") }, "opening a workspace scrolled the list: \(opening)")
        }
        let states = Set(history.filter { !$0.hasPrefix("[") })
        #expect(states.count == 1, "the sidebar's list moved: \(history.joined(separator: "\n -> "))")
    }

    /// The all-windows list's headers stick to its top, each pushed out by
    /// the next. (The list is a plain stack, for its exact height, so it
    /// pins them itself.)
    @Test(arguments: Style.allCases)
    func aGroupsHeaderSticksToTheTopOfTheList(_ style: Style) async throws {
        let ghostty = try app(style)
        for i in 0..<12 {
            let (c, _) = try await workspace(ghostty, "\(i < 6 ? "alpha" : "beta"): wt \(i)", panes: 2)
            PaneSidebarSharedState.shared.unfoldedWindows.insert(c.paneSidebarState.windowID)
        }
        await settle(1)
        let window = try #require(host.window)
        let sync = try #require(sidebar())
        let scroll = try #require(sync.enclosingScrollView)
        let clip = scroll.contentView
        // Where each header's own view is, down from the first header's place
        // before anything scrolled.
        func headerY(_ project: String) throws -> CGFloat {
            let view = try #require(all(PaneSidebarItemDragView.self, in: window.contentView!)
                .first { $0.toolTip?.hasPrefix("Hide \(project)’s windows") == true })
            return -view.convert(NSPoint(x: 0, y: view.isFlipped ? 0 : view.bounds.height), to: nil).y
        }
        let start = clip.bounds.origin.y
        let (alpha, beta) = (try headerY("alpha"), try headerY("beta"))
        // The first is a row's inset down the list; stuck, it is at its top.
        let top = alpha - SidePanelRow.fillInset
        func scrollBy(_ y: CGFloat, _ name: String) async throws {
            clip.scroll(to: NSPoint(x: 0, y: start + y))
            scroll.reflectScrolledClipView(clip)
            await settle(0.3)
            let recorder = WindowFrameRecorder()
            try await recorder.start(window, scale: 2)
            await settle(0.3)
            if let image = await recorder.stop().last?.1 {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "/tmp/sidebar-sticky-\(style)-\(name).png"))
            }
        }
        try await scrollBy(0, "start")
        try await scrollBy(100, "stuck")
        #expect(abs(try headerY("alpha") - top) < 1)
        #expect(abs(try headerY("beta") - (beta - 100)) < 1, "the next one scrolls with the list")
        // The next is 20 below the top: the first is pushed out over it.
        try await scrollBy(beta - top - 20, "pushed")
        #expect(abs(try headerY("beta") - top - 20) < 1)
        #expect(try headerY("alpha") < top - 10, "the first gives way")
        try await scrollBy(beta - top + 60, "next")
        #expect(abs(try headerY("beta") - top) < 1)
    }
}

struct PaneSidebarStickyTests {
    @Test func stickyOffsets() {
        func offset(_ y: CGFloat, next: CGFloat?) -> CGFloat {
            PaneSidebarSticky.offset(y: y - 10, height: 32, next: next)
        }
        #expect(offset(50, next: 100) == 0, "below the top: in its place")
        #expect(offset(0, next: 100) == 10)
        #expect(offset(-500, next: nil) == 510, "the last is never pushed")
        #expect(offset(-500, next: 100) == 100 - 32 - PaneSidebarOutline.headerGap, "pushed out by the next")
    }
}
