import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// The pane header in hero mode, and its maximize/restore button, in REAL
/// windows driven by real NSEvents, in both window modes.
@MainActor
@Suite(.serialized)
final class HeroHeaderWindowTests {
    typealias H = PaneHeaderWindowTests

    enum Mode: String, CaseIterable, CustomTestStringConvertible {
        case multi, single
        var testDescription: String { rawValue }
    }

    private var opened: [TerminalController] = []
    private var logs: [URL] = []

    init() {
        Ghostty.Config.paneHeaderOverride = true
    }

    deinit {
        MainActor.assumeIsolated {
            for controller in opened where !controller.windowHasClosed { controller.forceCloseWindow() }
            for controller in opened {
                for pane in controller.surfaceTree { pane.surfaceView?.releaseClosedSurface() }
            }
            SessionLayoutManifest.shared.flushWrites()
            if WindowMode.overrideForTesting != nil { WorkspaceHost.shared.resetForTesting() }
            WindowMode.overrideForTesting = nil
            Ghostty.Config.paneHeaderOverride = true
            for log in logs { try? FileManager.default.removeItem(at: log) }
        }
    }

    // MARK: Helpers

    private func open(_ tree: SplitTree<PaneView>, _ mode: Mode, sidebar: Bool = false) async throws -> (TerminalController, NSWindow) {
        if mode == .single {
            WindowMode.overrideForTesting = .single
            WorkspaceHost.shared.resetForTesting()
        }
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let controller = TerminalController.newWindow(ghostty, tree: tree, activate: true)
        opened.append(controller)
        controller.paneSidebarState.isHidden = !sidebar
        _ = await H.poll(timeout: 10) { controller.window?.isVisible == true }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.setContentSize(NSSize(width: 1200, height: 700))
        await H.settle(1)
        return (controller, window)
    }

    /// A terminal whose program logs every resize it is told about.
    private func logging() throws -> (PaneView, URL) {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("hero-winch-\(UUID().uuidString)")
        logs.append(log)
        try Data().write(to: log)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'trap \"stty size >> \(log.path)\" WINCH; while :; do sleep 0.02; done'"
        return (PaneView(surface: Ghostty.SurfaceView(try H.app(), baseConfig: config)), log)
    }

    private func resizes(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func row(_ panes: [PaneView]) throws -> SplitTree<PaneView> {
        var tree = SplitTree<PaneView>(view: panes[0])
        for i in 1..<panes.count { tree = try tree.inserting(view: panes[i], at: panes[i - 1], direction: .right) }
        return SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
    }

    /// The header bands on show: their pane and frame, in window coordinates.
    private func bands(_ window: NSWindow) -> [(pane: PaneView?, frame: NSRect)] {
        guard let root = window.contentView?.superview else { return [] }
        return H.sources(in: root)
            .filter { !$0.isHiddenOrHasHiddenAncestor && abs($0.bounds.height - PaneHeaderMetrics.height) < 1 }
            .map { ($0.pane, $0.convert($0.bounds, to: nil)) }
    }

    private func band(of pane: PaneView, _ window: NSWindow) -> NSRect? {
        bands(window).first { $0.pane === pane }?.frame
    }

    /// The nth header button from the right (0 is ✕).
    private func button(_ n: Int, of pane: PaneView, _ window: NSWindow) throws -> NSPoint {
        let band = try #require(self.band(of: pane, window), "no header for the pane")
        let w = PaneHeaderMetrics.buttonSize.width
        return NSPoint(x: band.maxX - 4 - CGFloat(n) * (w + 1) - w / 2, y: band.midY)
    }

    private func frame(_ pane: PaneView) -> NSRect {
        pane.contentView.convert(pane.contentView.bounds, to: nil)
    }

    // MARK: The header in hero

    /// Hero mode shows ONE header, the hero pane's, above its content; it
    /// follows the hero pane.
    @Test(arguments: Mode.allCases) func theHeroPaneWearsItsHeader(_ mode: Mode) async throws {
        let app = try H.app()
        let panes = (0..<3).map { _ in H.terminalPane(app) }
        let (controller, window) = try await open(try row(panes), mode)
        controller.toggleHeroMode(target: panes[1])
        await H.settle(0.8)
        for index in [1, 2, 0] {
            controller.heroModeState.select(index, leafCount: 3)
            await H.settle(0.8)
            let shown = bands(window)
            #expect(shown.count == 1 && shown.first?.pane === panes[index], "hero \(index): \(shown)")
            let band = try #require(shown.first?.frame)
            let content = frame(panes[index])
            #expect(abs(band.minY - content.maxY) < 1, "content starts under the header: \(band) \(content)")
            #expect(abs(band.width - content.width) < 1)
        }
        try await H.capture(window, to: "/tmp/hero-header-\(mode).png")
    }

    /// `macos-pane-header = false`: hero has no header and no banner.
    @Test func theSettingOffKeepsHeroAsItWas() async throws {
        Ghostty.Config.paneHeaderOverride = false
        let pane = H.terminalPane(try H.app())
        let (controller, window) = try await open(SplitTree(view: pane), .multi)
        pane.surfaceView?.paneBanner = "## Title\nbody"
        controller.toggleHeroMode(target: pane)
        await H.settle(0.8)
        #expect(controller.heroModeState.isActive)
        #expect(bands(window).isEmpty)
        let container = try #require(H.first(HeroPaneContainer.self, in: window.contentView!))
        #expect(frame(pane) == container.convert(container.bounds, to: nil))
    }

    // MARK: Maximize / restore

    /// Left of ✕: maximizes its own pane (not the focused one), then
    /// restores the same layout with the hero pane keeping the caret.
    @Test(arguments: Mode.allCases) func theButtonMaximizesItsPaneAndRestores(_ mode: Mode) async throws {
        let app = try H.app()
        let panes = (0..<3).map { _ in H.terminalPane(app) }
        let (controller, window) = try await open(try row(panes), mode)
        window.makeFirstResponder(panes[0].surfaceView)
        await H.settle(0.3)
        // The last pane is a blade.
        controller.performSplitAction(.restack(
            .init(items: panes.map { [$0.id] }, run: 0...2), .collapse(.trailing)))
        await H.settle(0.8)
        let rows = PaneLayout.rows(controller.surfaceTree.visibleTree.root)
        #expect(controller.paneStackState.isMinimized(panes[2].id, in: rows))
        let before = panes.prefix(2).map(frame)

        await H.click(try button(1, of: panes[1], window), in: window)
        #expect(await H.poll(timeout: 2) { controller.heroModeState.isActive })
        #expect(controller.heroModeState.selectedIndex == 1)
        await H.settle(0.8)
        #expect(panes[1].holdsKeyboardFocus)
        // Looking at the blade in hero does not bring it out of the grid.
        controller.heroModeState.select(2, leafCount: 3)
        await H.settle(0.8)
        #expect(panes[2].holdsKeyboardFocus)
        controller.heroModeState.select(1, leafCount: 3)
        await H.settle(0.8)

        await H.click(try button(1, of: panes[1], window), in: window)
        #expect(await H.poll(timeout: 2) { !controller.heroModeState.isActive })
        await H.settle(1)
        #expect(controller.paneStackState.isMinimized(panes[2].id, in: rows), "the blade is still a blade")
        #expect(panes.prefix(2).map(frame) == before, "the same layout")
        #expect(panes[1].holdsKeyboardFocus, "the caret stays in the hero pane")
    }

    // MARK: Resizes

    /// Each way in and out tells the program its size ONCE — with the pane
    /// sidebar on show too, which leaves the window for hero.
    @Test(arguments: Mode.allCases, [false, true])
    func eachTransitionResizesTheTerminalOnce(_ mode: Mode, sidebar: Bool) async throws {
        let (a, log) = try logging()
        let b = H.terminalPane(try H.app())
        a.surfaceView?.paneBanner = "## Title\n\nbody"
        a.surfaceView?.paneBannerShown = true
        let (controller, _) = try await open(try row([a, b]), mode, sidebar: sidebar)
        await H.settle(1.5)
        for phase in ["enter", "exit", "enter again", "exit again"] {
            let before = resizes(log).count
            controller.toggleHeroMode(target: a)
            await H.settle(2)
            let new = resizes(log).dropFirst(before)
            #expect(new.count == 1, "\(phase): \(Array(new))")
        }
    }

    /// A pane stepped to with its banner on show is resized once: its room
    /// is known before it is the hero.
    @Test func aStepResizesTheNewHeroOnce() async throws {
        let (b, log) = try logging()
        let a = H.terminalPane(try H.app())
        b.surfaceView?.paneBanner = "## Title\n\nbody"
        b.surfaceView?.paneBannerShown = true
        let (controller, _) = try await open(try row([a, b]), .multi)
        controller.toggleHeroMode(target: a)
        await H.settle(1.5)
        let before = resizes(log).count
        controller.heroModeState.select(1, leafCount: 2)
        await H.settle(1.5)
        #expect(resizes(log).count == before + 1, "\(resizes(log).dropFirst(before))")
    }

    // MARK: The header's parts, live

    /// ⓘ shows the banner over the hero pane, with one resize per toggle.
    @Test func theBannerTogglesInHero() async throws {
        let (a, log) = try logging()
        let b = H.terminalPane(try H.app())
        let (controller, window) = try await open(try row([a, b]), .multi)
        let view = try #require(a.surfaceView)
        view.paneBanner = "## Hero banner\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        controller.toggleHeroMode(target: a)
        await H.settle(1.5)
        let hidden = frame(a)
        #expect(abs(try #require(self.band(of: a, window)).minY - hidden.maxY) < 1)
        for shown in [true, false] {
            let before = resizes(log).count
            await H.click(try button(3, of: a, window), in: window)
            await H.settle(1.2)
            #expect(view.paneBannerShown == shown)
            #expect(resizes(log).count == before + 1, "\(resizes(log).dropFirst(before))")
            if shown {
                #expect(frame(a).height < hidden.height - 30, "the terminal is under the banner")
                try await H.capture(window, to: "/tmp/hero-header-banner.png")
            } else {
                #expect(frame(a) == hidden)
            }
        }
        // Another hero pane, without a banner, has its whole room.
        view.paneBannerShown = true
        await H.settle(0.8)
        controller.heroModeState.select(1, leafCount: 2)
        await H.settle(0.8)
        #expect(frame(b) == hidden)
    }

    /// A tabbed hero shows its tabs; a click on one puts it in the hero, and
    /// hero stays on that place.
    @Test func tabsSwitchInHero() async throws {
        let app = try H.app()
        let a = H.terminalPane(app), b = H.terminalPane(app), c = H.terminalPane(app)
        let (controller, window) = try await open(try row([a, b]), .multi)
        #expect(controller.tabPane(c, onto: b))
        await H.settle(0.8)
        controller.toggleHeroMode(target: c)
        await H.settle(0.8)
        let tab = try #require(PaneTabsWindowTests.tabFrame(of: b, in: window), "the hero header has no tab for b")
        await H.click(NSPoint(x: tab.minX + 40, y: tab.midY), in: window)
        #expect(await H.poll(timeout: 2) { b.holdsKeyboardFocus })
        await H.settle(0.5)
        #expect(controller.heroModeState.isActive)
        #expect(controller.surfaceTree.visibleLeaves.map(\.id) == [a.id, b.id])
        #expect(bands(window).first?.pane === b)
        #expect(H.first(HeroPaneContainer.self, in: window.contentView!).map { b.contentView.isDescendant(of: $0) } == true)
    }

    /// ✕ closes the hero pane as Cmd-W does: hero stays on, over the next
    /// pane, which has the header.
    @Test func theCloseButtonClosesTheHeroPane() async throws {
        let app = try H.app()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hero-header-\(UUID().uuidString).md")
        try "# Hello".write(to: file, atomically: true, encoding: .utf8)
        let a = H.terminalPane(app), b = H.terminalPane(app)
        let viewer = PaneView(viewer: ViewerView(location: file.path))
        let (controller, window) = try await open(try row([a, viewer, b]), .multi)
        controller.toggleHeroMode(target: viewer)
        await H.settle(0.8)
        await H.click(try button(0, of: viewer, window), in: window)
        #expect(await H.poll(timeout: 3) { !controller.surfaceTree.contains { $0 === viewer } })
        await H.settle(0.8)
        #expect(controller.heroModeState.isActive)
        #expect(controller.heroModeState.selectedIndex == 1)
        #expect(bands(window).map { $0.pane?.id } == [b.id])
    }

    /// Another pane closing (the CLI, its program ending) leaves the hero
    /// the same pane, though its place in the order changes.
    @Test func anotherPaneClosingKeepsTheHero() async throws {
        let app = try H.app()
        let panes = (0..<3).map { _ in H.terminalPane(app) }
        let (controller, window) = try await open(try row(panes), .multi)
        controller.toggleHeroMode(target: panes[1])
        await H.settle(0.8)
        let before = frame(panes[1])
        let node = try #require(controller.surfaceTree.root?.node(view: panes[0]))
        controller.closeSurface(node, withConfirmation: false)
        await H.settle(0.8)
        #expect(controller.heroModeState.selectedIndex == 0)
        #expect(bands(window).map { $0.pane?.id } == [panes[1].id])
        #expect(frame(panes[1]) == before)
    }

    /// There is no grid on screen to rearrange: the hero's header neither
    /// drags its pane nor minimizes it behind the user's back.
    @Test func theHeroHeaderChangesNoLayout() async throws {
        let app = try H.app()
        let a = H.terminalPane(app), b = H.terminalPane(app)
        let (controller, window) = try await open(try row([a, b]), .multi)
        controller.toggleHeroMode(target: a)
        await H.settle(0.8)
        #expect(!controller.canMinimizePane(a))
        let band = try #require(self.band(of: a, window))
        let point = NSPoint(x: band.midX, y: band.midY)
        await H.click(point, in: window, clicks: 2)
        await H.settle(0.5)
        #expect(controller.paneStackState.pins.isEmpty)
        let source = try #require(H.hit(window, point) as? PaneDragSourceView)
        source.mouseDown(with: try #require(H.mouse(.leftMouseDown, point, in: window)))
        let moved = NSPoint(x: point.x + 60, y: point.y - 60)
        #expect(source.prepareDrag(with: try #require(H.mouse(.leftMouseDragged, moved, in: window))) == nil)
    }
}
