import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// The pane header (`macos-pane-header`), in REAL windows driven by real
/// NSEvents through `NSWindow.sendEvent`.
@MainActor
@Suite(.serialized)
struct PaneHeaderWindowTests {
    init() {
        Ghostty.Config.paneHeaderOverride = true
    }

    // MARK: Harness

    static func settle(_ seconds: TimeInterval = 0.4) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func poll(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            await settle(0.05)
        }
        return condition()
    }

    static func terminalPane(_ app: ghostty_app_t) -> PaneView {
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/cat"
        return PaneView(surface: Ghostty.SurfaceView(app, baseConfig: config))
    }

    static func open(_ tree: SplitTree<PaneView>, width: CGFloat = 1100, height: CGFloat = 700) async throws -> TerminalController {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let controller = TerminalController.newWindow(ghostty, tree: tree)
        _ = await poll(timeout: 10) { controller.window?.isVisible == true }
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: width, height: height))
        await settle(0.8)
        return controller
    }

    /// The window as the window server composites it, as a PNG.
    static func capture(_ window: NSWindow, to path: String) async throws {
        WindowInUse.setInUseForTesting(window, true)
        let recorder = WindowFrameRecorder()
        try await recorder.start(window, scale: 2)
        await settle(0.4)
        let frames = await recorder.stop()
        guard let last = frames.last else { return }
        try NSBitmapImageRep(cgImage: last.1).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: path))
    }

    static func app() throws -> ghostty_app_t {
        try #require((NSApp.delegate as? AppDelegate)?.ghostty.app)
    }

    static func sources(in view: NSView) -> [PaneDragSourceView] {
        ((view as? PaneDragSourceView).map { [$0] } ?? []) + view.subviews.flatMap { sources(in: $0) }
    }

    static func first<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { first(type, in: $0) }.first
    }

    /// The pane's whole card (header included), in window coordinates.
    static func card(of pane: PaneView) -> NSRect {
        pane.footprintView.convert(pane.footprintView.bounds, to: nil)
    }

    /// A point in the header's empty middle (between the title and buttons).
    static func headerPoint(of pane: PaneView) -> NSPoint {
        let card = card(of: pane)
        return NSPoint(x: card.midX + 20, y: card.maxY - PaneHeaderMetrics.height / 2)
    }

    static func hit(_ window: NSWindow, _ point: NSPoint) -> NSView? {
        guard let root = window.contentView?.superview else { return nil }
        return root.hitTest(root.convert(point, from: nil))
    }

    static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, clicks: Int = 1) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
    }

    /// A real click: mouse down and up through the window. The clicks of a
    /// double-click are paced as a hand paces them, so what the first one
    /// set off has landed by the second.
    static func click(_ point: NSPoint, in window: NSWindow, clicks: Int = 1) async {
        for n in 1...clicks {
            if n > 1 { await settle(0.15) }
            if let down = mouse(.leftMouseDown, point, in: window, clicks: n) { window.sendEvent(down) }
            if let up = mouse(.leftMouseUp, point, in: window, clicks: n) { window.sendEvent(up) }
        }
    }

    // MARK: Tests

    /// Every pane wears a 30pt header at the top of its card, and its content
    /// starts under it. The header is the pane's drag source.
    @Test func everyPaneWearsAHeaderAboveItsContent() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        let window = try #require(controller.window)
        for pane in [a, b] {
            let card = Self.card(of: pane)
            let content = pane.contentView.convert(pane.contentView.bounds, to: nil)
            #expect(abs(card.maxY - PaneHeaderMetrics.height - content.maxY) < 1, "content starts under the header: card \(card) content \(content)")
            let hit = Self.hit(window, Self.headerPoint(of: pane))
            #expect((hit as? PaneDragSourceView)?.pane === pane, "the header drags its pane: \(String(describing: hit))")
        }
        controller.close()
        await Self.settle(0.3)
    }

    /// The hover grab handle stands down: the header is the drag handle.
    @Test func noGrabHandleWhileTheHeaderShows() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        let window = try #require(controller.window)
        let root = try #require(window.contentView?.superview)
        // One drag source per pane, and it is the header's.
        for pane in [a, b] {
            let mine = Self.sources(in: root).filter { $0.pane === pane && !$0.isHiddenOrHasHiddenAncestor }
            #expect(mine.count == 1)
            let frame = try #require(mine.first).convert(try #require(mine.first).bounds, to: nil)
            #expect(abs(frame.height - PaneHeaderMetrics.height) < 1)
        }
        controller.close()
        await Self.settle(0.3)
    }

    /// `macos-pane-header = false`: no header, the content fills the card and
    /// the grab handle is back.
    @Test func theSettingOffKeepsTodaysLook() async throws {
        Ghostty.Config.paneHeaderOverride = false
        defer { Ghostty.Config.paneHeaderOverride = true }
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        for pane in [a, b] {
            let card = Self.card(of: pane)
            let content = pane.contentView.convert(pane.contentView.bounds, to: nil)
            #expect(abs(card.maxY - content.maxY) < 1, "no header: card \(card) content \(content)")
        }
        controller.close()
        await Self.settle(0.3)
    }

    /// A click on another pane's header focuses that pane.
    @Test func aClickOnAHeaderFocusesItsPane() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        Ghostty.moveFocus(to: a)
        #expect(await Self.poll(timeout: 2) { a.holdsKeyboardFocus })
        await Self.click(Self.headerPoint(of: b), in: window)
        #expect(await Self.poll(timeout: 2) { b.holdsKeyboardFocus }, "the header's pane takes the caret")
        controller.close()
        await Self.settle(0.3)
    }

    /// A double-click on a header minimizes its pane into a blade at the
    /// row's edge, and the caret moves to a pane still on show.
    @Test func aDoubleClickOnAHeaderMinimizesThePane() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app), c = Self.terminalPane(app)
        var tree = try SplitTree(view: a).inserting(view: b, at: a, direction: .right)
        tree = try tree.inserting(view: c, at: b, direction: .right)
        let controller = try await Self.open(tree, width: 1200)
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        #expect(controller.canMinimizePane(c))
        // A pane in the middle of a run may be minimized too: it becomes a
        // blade where it stands (BladesStayPutTests).
        #expect(controller.canMinimizePane(b))
        await Self.click(Self.headerPoint(of: c), in: window, clicks: 2)
        await Self.settle(0.8)
        let rows = PaneLayout.rows(controller.surfaceTree.visibleTree.root)
        #expect(controller.paneStackState.isMinimized(c.id, in: rows), "c is a blade")
        #expect(!controller.paneStackState.isMinimized(a.id, in: rows))
        #expect(!controller.paneStackState.isMinimized(b.id, in: rows))
        #expect(await Self.poll(timeout: 2) { !c.holdsKeyboardFocus }, "the caret left the blade")
        controller.close()
        await Self.settle(0.3)
    }

    /// ✕ on a viewer (nothing running, so no confirmation) closes the pane.
    @Test func theCloseButtonClosesThePane() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pane-header-\(UUID().uuidString).md")
        try "# Hello\n\ntext".write(to: file, atomically: true, encoding: .utf8)
        let viewer = PaneView(viewer: ViewerView(location: file.path))
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: viewer, at: a, direction: .right))
        let window = try #require(controller.window)
        let card = Self.card(of: viewer)
        // The ✕ is the header's last button, 4pt in from the card's edge.
        let close = NSPoint(x: card.maxX - 4 - PaneHeaderMetrics.buttonSize.width / 2,
                            y: card.maxY - PaneHeaderMetrics.height / 2)
        await Self.click(close, in: window)
        #expect(await Self.poll(timeout: 3) { controller.surfaceTree.first { $0 === viewer } == nil })
        #expect(controller.surfaceTree.first { $0 === a } != nil)
        controller.close()
        await Self.settle(0.3)
    }

    /// A stashed pane keeps the header's room in its hidden slot, so it
    /// comes back at exactly the size it had: no resize either way.
    @Test func aStashedPaneComesBackAtItsSize() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app), b = Self.terminalPane(app)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        let surface = try #require(b.surfaceView)
        let before = surface.bounds.size
        #expect(controller.stashPane(b))
        await Self.settle(0.8)
        #expect(surface.bounds.size == before, "stashed: \(surface.bounds.size) vs \(before)")
        controller.surfaceTree = controller.surfaceTree.restoring(b)
        await Self.settle(0.8)
        #expect(surface.bounds.size == before)
        controller.close()
        await Self.settle(0.3)
    }

    // MARK: Banner

    /// The ⓘ button's center: the first of ⓘ ⋯ ⤢ ✕ at the header's right end.
    static func infoPoint(of pane: PaneView) -> NSPoint {
        let card = card(of: pane)
        let w = PaneHeaderMetrics.buttonSize.width
        return NSPoint(x: card.maxX - 4 - 3 * (w + 1) - w / 2, y: card.maxY - PaneHeaderMetrics.height / 2)
    }

    /// A banner is hidden by default; a change while hidden lights the dot,
    /// and showing it clears the dot.
    @Test func aBannerIsHiddenUntilShownAndDotsWhenItChanges() async throws {
        let app = try Self.app()
        let pane = Self.terminalPane(app)
        let controller = try await Self.open(SplitTree(view: pane))
        let view = try #require(pane.surfaceView)
        let before = view.bounds.size
        view.paneBanner = "## Hidden\nbody"
        await Self.settle(0.8)
        #expect(!view.paneBannerShown)
        #expect(view.paneBannerUnseen, "a change while hidden lights the dot")
        #expect(view.bounds.size == before, "a hidden banner takes no room")
        let window = try #require(controller.window)
        let hit = Self.hit(window, Self.infoPoint(of: pane))
        #expect(hit != nil && !(hit is PaneDragSourceView), "ⓘ is a button: \(String(describing: hit))")
        await Self.click(Self.infoPoint(of: pane), in: window)
        #expect(await Self.poll(timeout: 2) { view.paneBannerShown })
        #expect(!view.paneBannerUnseen)
        #expect(await Self.poll(timeout: 2) { view.bounds.height < before.height }, "the shown banner holds the terminal below it")
        view.paneBanner = "## Hidden\nchanged"
        #expect(!view.paneBannerUnseen, "a change on show is seen")
        controller.close()
        await Self.settle(0.3)
    }

    /// Showing or hiding the banner resizes the terminal EXACTLY ONCE per
    /// toggle, at the start: what moves after that is paint (the content
    /// glides, the card fades and zooms). Claude Code redraws its whole
    /// screen on every resize. Driven by real clicks on ⓘ and recorded at
    /// the display's frame rate (frames in /tmp/pane-header-banner); the
    /// bottom rows — content laid out to the bottom — hold still throughout.
    @Test func aBannerToggleResizesTheTerminalOnce() async throws {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let app = try #require(ghostty.app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'i=1; while [ $i -le 60 ]; do echo line $i; i=$((i+1)); done; cat'"
        let pane = PaneView(surface: Ghostty.SurfaceView(app, baseConfig: config))
        let controller = TerminalController.newWindow(ghostty, tree: SplitTree<PaneView>(view: pane))
        defer { controller.close() }
        controller.paneSidebarState.isHidden = true
        _ = await Self.poll(timeout: 10) { controller.window?.isVisible == true }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        window.setContentSize(NSSize(width: 900, height: 600))
        await Self.settle(1.5)
        let view = try #require(pane.surfaceView)
        view.paneBanner = "## Show me\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
        window.makeFirstResponder(view)
        await Self.settle(1.5)
        let surface = try #require(pane.surface)
        func rows() -> Int { Int(ghostty_surface_size(surface).rows) }
        let bottom = view.convert(view.bounds, to: nil)
        let probe = CGRect(x: bottom.minX, y: bottom.minY, width: 160, height: 70)
        func pixels(_ image: CGImage) -> [Double] {
            let scale = CGFloat(image.width) / window.frame.width
            let rep = NSBitmapImageRep(cgImage: image)
            var out: [Double] = []
            for y in stride(from: probe.minY + 1, to: probe.maxY, by: 2) {
                for x in stride(from: probe.minX + 1, to: probe.maxX, by: 2) {
                    let c = rep.colorAt(x: Int(x * scale), y: Int((window.frame.height - y) * scale))?
                        .usingColorSpace(.sRGB)
                    out.append(Double((c?.redComponent ?? 0) + (c?.greenComponent ?? 0) + (c?.blueComponent ?? 0)) / 3 * 255)
                }
            }
            return out
        }
        let dir = "/tmp/pane-header-banner"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for phase in ["show", "hide"] {
            let recorder = WindowFrameRecorder()
            try await recorder.start(window, scale: 2)
            await Self.settle(0.2)
            let start = CACurrentMediaTime()
            var changes: [(CFTimeInterval, Int)] = [(0, rows())]
            await Self.click(Self.infoPoint(of: pane), in: window)
            while CACurrentMediaTime() - start < 1.0 {
                if rows() != changes.last?.1 { changes.append((CACurrentMediaTime() - start, rows())) }
                try? await Task.sleep(nanoseconds: 4_000_000)
            }
            let frames = await recorder.stop()
            let report = "\(phase): " + changes.map { String(format: "t=%.3f rows=%d", $0.0, $0.1) }.joined(separator: ", ")
            #expect(view.paneBannerShown == (phase == "show"))
            #expect(changes.count == 2, "resized other than once: \(report)")
            if changes.count == 2 {
                #expect(phase == "show" ? changes[1].1 < changes[0].1 : changes[1].1 > changes[0].1, "\(report)")
                #expect(changes[1].0 < Ghostty.SurfacePaneBanner.toggleDuration, "resized late: \(report)")
            }
            let before = try #require(frames.last { $0.0 < start } ?? frames.first)
            let reference = pixels(before.1)
            for (n, f) in frames.enumerated() where f.0 >= before.0 {
                let ms = Int((f.0 - start) * 1000)
                let moved = zip(pixels(f.1), reference).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(reference.count)
                #expect(moved < 3, "\(phase) frame \(n) at \(ms)ms: the bottom rows moved (\(moved))")
                try NSBitmapImageRep(cgImage: f.1).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: String(format: "%@/%@-f%03d-%+05dms.png", dir, phase, n, ms)))
            }
            #expect(frames.count > 20, "\(phase) recorded only \(frames.count) frames")
            await Self.settle(0.5)
        }
    }

    // MARK: Viewers

    /// A folder holding an HTML page with a title and an icon.
    static func page(title: String, background: String = "#ffffff") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pane-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.systemPurple.setFill()
            rect.fill()
            return true
        }
        let rep = try #require(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("icon.png"))
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><link rel="icon" href="icon.png"></head>
            <body style="margin:0;background:\(background)"><h1>Page</h1></body></html>
            """
        let file = dir.appendingPathComponent("index.html")
        try html.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// An HTML page's header reads its `<title>`, with the file as the dim
    /// part, and wears the page's icon; the viewer's nav bar sits under the
    /// header as a second row. Viewers have no banner, so no ⓘ.
    @Test func aPageIsNamedByItsTitleAndWearsItsIcon() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app)
        let file = try Self.page(title: "Orbit — Dashboard")
        let viewer = ViewerView(location: file.path)
        let pane = PaneView(viewer: viewer)
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: pane, at: a, direction: .right))
        #expect(await Self.poll(timeout: 5) { viewer.pageTitle == "Orbit — Dashboard" })
        #expect(PaneHeaderText.title(pane) == "Orbit — Dashboard")
        #expect(PaneHeaderText.secondary(pane, title: PaneHeaderText.title(pane)) == "index.html")
        #expect(await Self.poll(timeout: 5) { viewer.favicon != nil }, "the page's icon")
        // The nav bar is the first thing under the header.
        let card = Self.card(of: pane)
        let content = pane.contentView.convert(pane.contentView.bounds, to: nil)
        #expect(abs(card.maxY - PaneHeaderMetrics.height - content.maxY) < 1)
        let window = try #require(controller.window)
        // Nothing left of ⋯, where a terminal with a banner has its ⓘ.
        let w = PaneHeaderMetrics.buttonSize.width
        let info = NSPoint(x: card.maxX - 4 - 3 * (w + 1) - w / 2, y: card.maxY - PaneHeaderMetrics.height / 2)
        #expect(Self.hit(window, info) is PaneDragSourceView, "no ⓘ on a viewer")
        try await Self.capture(window, to: "/tmp/pane-header-viewer.png")
        controller.close()
        await Self.settle(0.3)
    }

    /// A markdown file is named by its file, its folder the dim part.
    @Test func aDocumentIsNamedByItsFile() async throws {
        let app = try Self.app()
        let a = Self.terminalPane(app)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pane-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("notes.md")
        try "# Heading\n\ntext".write(to: file, atomically: true, encoding: .utf8)
        let pane = PaneView(viewer: ViewerView(location: file.path))
        let controller = try await Self.open(try SplitTree(view: a).inserting(view: pane, at: a, direction: .right))
        await Self.settle(1)
        #expect(PaneHeaderText.title(pane) == "notes.md")
        #expect(PaneHeaderText.secondary(pane, title: "notes.md") == PaneHeaderText.abbreviatingHome(dir.path))
        #expect(pane.viewerView?.favicon == nil)
        controller.close()
        await Self.settle(0.3)
    }

    // MARK: Pure

    @Test func theSecondaryTextIsTheDirectoryOrHost() {
        #expect(PaneHeaderText.abbreviatingHome(NSHomeDirectory()) == "~")
        #expect(PaneHeaderText.abbreviatingHome(NSHomeDirectory() + "/git/x") == "~/git/x")
        #expect(PaneHeaderText.abbreviatingHome("/tmp") == "/tmp")
    }

    // MARK: Glides

    static func bands(in view: NSView) -> [PaneHeaderMarkerView] {
        ((view as? PaneHeaderMarkerView).map { v -> [PaneHeaderMarkerView] in
            if case .band = v.role { return [v] } else { return [] }
        } ?? []) + view.subviews.flatMap { bands(in: $0) }
    }

    /// The header is the card's: it spans the card at every step of a glide.
    /// It was held at the content's size, so the pane sidebar collapsing
    /// (the grid widening) left every header short of its growing card until
    /// the glide was over, and expanding it cut the header's buttons off.
    @Test(arguments: [false, true])
    func theHeaderSpansItsCardThroughASidebarGlide(_ expanding: Bool) async throws {
        let app = try Self.app()
        let panes = [Self.terminalPane(app), Self.terminalPane(app)]
        var tree = SplitTree<PaneView>(view: panes[0])
        tree = try tree.inserting(view: panes[1], at: panes[0], direction: .right)
        tree = SplitTree(root: tree.root?.equalize(), zoomed: nil, stashed: [])
        let controller = try await Self.open(tree)
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        let state = controller.paneSidebarState
        let (wasHidden, wasExpanded) = (state.isHidden, state.isExpanded)
        defer {
            state.isHidden = wasHidden
            state.isExpanded = wasExpanded
            controller.close()
        }
        state.isHidden = false
        controller.setPaneSidebarExpanded(!expanding)
        await Self.settle(1.0)

        controller.setPaneSidebarExpanded(expanding)
        var worst: CGFloat = 0, samples = 0, moved = false
        let start = panes.map { Self.card(of: $0).width }
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            await Self.settle(0.008)
            for (i, pane) in panes.enumerated() {
                let card = Self.card(of: pane)
                if abs(card.width - start[i]) >= 1 { moved = true }
                guard let band = Self.bands(in: window.contentView!).first(where: {
                    if case .band(let place) = $0.role { return place == pane.id } else { return false }
                }) else { continue }
                let header = band.convert(band.bounds, to: nil)
                worst = max(worst, abs(header.width - card.width), abs(header.minX - card.minX))
                samples += 1
            }
        }
        #expect(moved, "the cards glided")
        #expect(samples > 10)
        #expect(worst < 1.5, "the header was \(worst)pt off its card mid-glide")
    }
}
