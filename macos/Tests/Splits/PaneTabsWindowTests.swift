import AppKit
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

/// Tabs in a pane's header (`SplitTree+Tabs.swift`), in REAL windows driven
/// by real NSEvents, with the window server's frames where pixels matter.
@MainActor
@Suite(.serialized)
struct PaneTabsWindowTests {
    typealias H = PaneHeaderWindowTests

    init() {
        Ghostty.Config.paneHeaderOverride = true
    }

    /// A terminal that prints `text` and waits.
    static func printing(_ text: String) throws -> PaneView {
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'echo \(text); cat'"
        return PaneView(surface: Ghostty.SurfaceView(try H.app(), baseConfig: config))
    }

    /// The tabs' own drag sources (22pt; the header's is 30pt), by pane.
    static func tabSources(_ window: NSWindow) -> [PaneDragSourceView] {
        guard let root = window.contentView?.superview else { return [] }
        return H.sources(in: root).filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height < PaneHeaderMetrics.height - 1
        }
    }

    static func tabFrame(of pane: PaneView, in window: NSWindow) -> NSRect? {
        tabSources(window).first { $0.pane === pane }.map { $0.convert($0.bounds, to: nil) }
    }

    /// Mean channel values sampled every 2pt over `rect` (window points).
    static func pixels(_ image: CGImage, _ rect: NSRect, in window: NSWindow) -> [Double] {
        let scale = CGFloat(image.width) / window.frame.width
        let rep = NSBitmapImageRep(cgImage: image)
        var out: [Double] = []
        for y in stride(from: rect.minY + 1, to: rect.maxY, by: 2) {
            for x in stride(from: rect.minX + 1, to: rect.maxX, by: 2) {
                let c = rep.colorAt(x: Int(x * scale), y: Int((window.frame.height - y) * scale))?
                    .usingColorSpace(.sRGB)
                out.append(Double((c?.redComponent ?? 0) + (c?.greenComponent ?? 0) + (c?.blueComponent ?? 0)) / 3 * 255)
            }
        }
        return out
    }

    /// A terminal's grid and pixel size, as its program sees it.
    static func cells(_ pane: PaneView) -> String {
        guard let surface = pane.surface else { return "none" }
        let size = ghostty_surface_size(surface)
        return "\(size.columns)x\(size.rows) \(size.width_px)x\(size.height_px)"
    }

    static func difference(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(Swift.max(1, a.count))
    }

    /// a | b, then c tabbed onto a: c on show.
    static func tabbedWindow() async throws -> (TerminalController, PaneView, PaneView, PaneView) {
        let a = try printing("AAAA"), b = try printing("BBBB"), c = try printing("CCCC")
        let controller = try await H.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        controller.paneSidebarState.isHidden = true
        await H.settle(0.5)
        #expect(controller.tabPane(c, onto: a))
        await H.settle(1)
        return (controller, a, b, c)
    }

    // MARK: Tests

    /// A tab dropped on a place shares it: one header, two tabs, the new one
    /// on show at exactly the place's frame; the other mounted behind at the
    /// same size.
    @Test func aTabbedPlaceShowsOneTabAtATime() async throws {
        let a = try Self.printing("AAAA"), b = try Self.printing("BBBB"), c = try Self.printing("CCCC")
        let controller = try await H.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        defer { controller.close() }
        let window = try #require(controller.window)
        await H.settle(0.5)
        let place = H.card(of: a)
        let size = try #require(a.surfaceView).bounds.size
        #expect(controller.tabPane(c, onto: a))
        await H.settle(1)
        #expect(controller.surfaceTree.visibleLeaves.map { $0.id } == [c.id, b.id])
        #expect(H.card(of: c) == place, "the new tab has the place's frame: \(H.card(of: c)) vs \(place)")
        #expect(try #require(c.surfaceView).bounds.size == size)
        #expect(try #require(a.surfaceView).bounds.size == size, "the tab behind keeps the size it will be on show at")
        var chain: [String] = []
        var v: NSView? = a.surfaceView
        while let cur = v { chain.append(String(describing: type(of: cur))); v = cur.superview }
        #expect(a.surfaceView?.window === window, "the tab behind stays mounted: hidden \(controller.surfaceTree.hiddenIDs.count) byActive \(controller.surfaceTree.tabsByActive.mapValues(\.count)) chain \(chain)")
        let tabA = try #require(Self.tabFrame(of: a, in: window))
        let tabC = try #require(Self.tabFrame(of: c, in: window))
        #expect(tabA.maxX < tabC.minX, "tabs in order a, c")
        #expect(tabA.width <= PaneHeaderMetrics.tabMaxWidth + 0.5 && tabC.width <= PaneHeaderMetrics.tabMaxWidth + 0.5)
        #expect(Self.tabSources(window).first { $0.pane === b } == nil, "an untabbed place reads as a title")
    }

    /// Switching tabs moves no pixel: the tabs keep their frames, the
    /// neighbouring pane never changes, nothing is resized, and the place
    /// shows one tab or the other on every frame — never the desk.
    @Test func switchingTabsMovesNoPixel() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        // The place has the caret throughout: a focused header is a little
        // brighter, which is not a move.
        let first = try #require(Self.tabFrame(of: c, in: window))
        await H.click(NSPoint(x: first.minX + 12, y: first.midY), in: window)
        #expect(await H.poll(timeout: 2) { c.holdsKeyboardFocus })
        await H.settle(0.4)
        let tabsBefore = try [a, c].map { try #require(Self.tabFrame(of: $0, in: window)) }
        let sizes = [a, b, c].map(Self.cells)
        let header = H.card(of: c).divided(atDistance: PaneHeaderMetrics.height, from: .maxYEdge).slice
        let neighbour = H.card(of: b)
        let content = H.card(of: c).divided(atDistance: PaneHeaderMetrics.height, from: .maxYEdge).remainder
            .insetBy(dx: 8, dy: 8)

        let dir = "/tmp/pane-tabs-switch"
        try? FileManager.default.removeItem(atPath: dir)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for (n, target) in [a, c, a].enumerated() {
            let recorder = WindowFrameRecorder()
            try await recorder.start(window, scale: 2)
            await H.settle(0.25)
            let start = CACurrentMediaTime()
            let point = try #require(Self.tabFrame(of: target, in: window))
            await H.click(NSPoint(x: point.minX + 12, y: point.midY), in: window)
            await H.settle(0.6)
            let frames = await recorder.stop()
            #expect(controller.surfaceTree.visibleLeaves.first === target, "switch \(n) put \(target.id) on show")
            #expect(await H.poll(timeout: 1) { target.holdsKeyboardFocus }, "switch \(n): the tab clicked has the caret")
            let tabsAfter = try [a, c].map { try #require(Self.tabFrame(of: $0, in: window)) }
            #expect(tabsAfter == tabsBefore, "the tabs moved: \(tabsBefore) → \(tabsAfter)")
            let sizesAfter = [a, b, c].map(Self.cells)
            #expect(sizesAfter == sizes, "a terminal was resized: \(sizes) → \(sizesAfter)")

            let before = try #require(frames.last { $0.0 < start } ?? frames.first)
            let reference = Self.pixels(before.1, neighbour, in: window)
            // The header outside the tabs (ⓘ's room, ⋯, ✕, the empty middle).
            let tabSpan = tabsBefore.reduce(tabsBefore[0]) { $0.union($1) }
            let restX: CGFloat = tabSpan.maxX + 4
            let rest = NSRect(x: restX, y: header.minY + 2, width: header.maxX - restX - 4, height: header.height - 4)
            let restBefore = Self.pixels(before.1, rest, in: window)
            let deskBefore = Self.pixels(before.1, content, in: window)
            for (i, f) in frames.enumerated() where f.0 >= before.0 {
                let ms = Int((f.0 - start) * 1000)
                #expect(Self.difference(Self.pixels(f.1, neighbour, in: window), reference) < 1,
                        "switch \(n) frame \(i) at \(ms)ms: the neighbour changed")
                #expect(Self.difference(Self.pixels(f.1, rest, in: window), restBefore) < 3,
                        "switch \(n) frame \(i) at \(ms)ms: the header moved outside the tabs")
                // The place's content never blanks: the terminal background
                // over the same area, within a hair (only text differs).
                let shown: [Double] = Self.pixels(f.1, content, in: window)
                let mean: Double = shown.reduce(0, +) / Double(shown.count)
                let meanBefore: Double = deskBefore.reduce(0, +) / Double(deskBefore.count)
                #expect(abs(mean - meanBefore) < 6, "switch \(n) frame \(i) at \(ms)ms: the place flashed (\(mean) vs \(meanBefore))")
                try NSBitmapImageRep(cgImage: f.1).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: String(format: "%@/s%d-f%03d-%+05dms.png", dir, n, i, ms)))
            }
            #expect(frames.count > 10, "recorded only \(frames.count) frames")
        }
    }

    /// The tab's ✕ closes that tab; closing the one on show shows the one
    /// before it, with the caret, in the same place.
    @Test func closingTheTabOnShowShowsTheOneBefore() async throws {
        // A viewer on show: closing it asks nothing (a terminal running a
        // program would ask first).
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pane-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("notes.md")
        try "# Notes".write(to: file, atomically: true, encoding: .utf8)
        let a = try Self.printing("AAAA"), b = try Self.printing("BBBB")
        let c = PaneView(viewer: ViewerView(location: file.path))
        let controller = try await H.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        defer { controller.close() }
        let window = try #require(controller.window)
        let place = H.card(of: a)
        #expect(controller.tabPane(c, onto: a))
        await H.settle(1)
        let tab = try #require(Self.tabFrame(of: c, in: window))
        // The active tab's ✕: 16pt at its trailing edge, 4pt in.
        await H.click(NSPoint(x: tab.maxX - 4 - 8, y: tab.midY), in: window)
        #expect(await H.poll(timeout: 3) { !controller.surfaceTree.contains { $0 === c } })
        await H.settle(0.6)
        #expect(controller.surfaceTree.tabs.isEmpty, "one tab left is no group")
        #expect(controller.surfaceTree.visibleLeaves.map { $0.id } == [a.id, b.id])
        #expect(H.card(of: a) == place)
        #expect(await H.poll(timeout: 2) { a.holdsKeyboardFocus }, "the caret stays in the place")
        #expect(Self.tabSources(window).isEmpty, "a single pane reads as a title again")
    }

    /// "Move Tab to Own Pane" lays the tab out beside its group.
    @Test func aTabMovesToItsOwnPane() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        controller.untabPane(c)
        await H.settle(0.8)
        #expect(controller.surfaceTree.tabs.isEmpty)
        #expect(controller.surfaceTree.visibleLeaves.map { $0.id } == [a.id, c.id, b.id])
        #expect(H.card(of: a).maxX < H.card(of: c).minX)
    }

    /// Focusing a tab behind another (the CLI, the sidebar, a link) brings it
    /// on show — never typing into a pane the user can't see.
    @Test func focusingAHiddenTabShowsIt() async throws {
        let (controller, a, _, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        #expect(controller.surfaceTree.isInactiveTab(a))
        Ghostty.moveFocus(to: a)
        #expect(await H.poll(timeout: 3) { !controller.surfaceTree.isInactiveTab(a) })
        #expect(controller.surfaceTree.isInactiveTab(c))
        #expect(await H.poll(timeout: 2) { a.holdsKeyboardFocus })
    }

    /// ⌘⇧] / ⌘⇧[ step the focused place's tabs, wrapping — from a terminal
    /// and from a viewer — through the app's whole key path.
    @Test func theKeyboardStepsTabs() async throws {
        let (controller, a, _, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pane-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("notes.md")
        try "# Notes".write(to: file, atomically: true, encoding: .utf8)
        let d = PaneView(viewer: ViewerView(location: file.path))
        #expect(controller.tabPane(d, onto: c))   // a, c, d — d on show
        #expect(await H.poll(timeout: 3) { d.holdsKeyboardFocus })
        await H.settle(0.6)
        func key(_ chars: String, keyCode: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.command, .shift],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: chars, charactersIgnoringModifiers: chars,
                    isARepeat: false, keyCode: keyCode)!
                NSApp.sendEvent(event)
            }
        }
        func active() -> PaneView? { controller.surfaceTree.visibleLeaves.first }
        func state() -> String {
            let names = [a.id: "a", c.id: "c", d.id: "d"]
            let shown = active().map { names[$0.id] ?? "?" } ?? "none"
            let caret = [a, c, d].first { $0.holdsKeyboardFocus }.map { names[$0.id] ?? "?" } ?? "none"
            return "on show \(shown), caret \(caret), first responder \(String(describing: window.firstResponder))"
        }
        // From the viewer: next wraps to a.
        key("}", keyCode: 30)
        #expect(await H.poll(timeout: 2) { active() === a && a.holdsKeyboardFocus }, "⌘⇧] from a viewer wrapped to the first tab")
        // From a terminal: previous wraps back to d, previous again to c.
        key("{", keyCode: 33)
        #expect(await H.poll(timeout: 2) { active() === d && d.holdsKeyboardFocus }, "⌘⇧[ from a terminal wrapped to the last tab: \(state())")
        key("{", keyCode: 33)
        #expect(await H.poll(timeout: 2) { active() === c && c.holdsKeyboardFocus }, "\(state())")
    }

    /// `+split --tab` adds a tab to the anchor's place: behind the tab on
    /// show, or on show with `--focus`; `+list --json` reports the group.
    @Test func splitTabAddsATabAndListReportsIt() async throws {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let a = try Self.printing("AAAA"), b = try Self.printing("BBBB")
        let controller = try await H.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        defer { controller.close() }
        let window = try #require(controller.window)
        window.makeFirstResponder(a.surfaceView)
        await H.settle(0.3)
        let path = IPCTestClient.socketPath()
        let server = IPCServer(ghostty: ghostty, socketPath: path)
        server.start()
        defer { server.stop() }
        try #require(await IPCTestClient.waitUntilListening(path))

        let behind = await IPCTestClient.command(path, "split", ["--pane=\(a.id.uuidString)", "--tab", "--command=/bin/cat"])
        #expect(behind?["success"] as? Bool == true, "\(String(describing: behind))")
        let message = behind?["message"] as? String ?? ""
        #expect(message.hasPrefix("created tab ") && message.contains("behind the one on show"), "\(message)")
        let group = try #require(controller.surfaceTree.tabGroup(of: a.id))
        #expect(group.members.count == 2 && group.members[0] == a.id)
        #expect(group.active == a.id, "a background tab leaves the place's pane on show")
        #expect(a.holdsKeyboardFocus, "and its caret")
        #expect(controller.surfaceTree.visibleLeaves.map { $0.id } == [a.id, b.id], "the layout is unchanged")

        let shown = await IPCTestClient.command(path, "split", ["--pane=\(a.id.uuidString)", "--tab", "--focus", "--command=/bin/cat"])
        #expect(shown?["success"] as? Bool == true)
        let shownMessage = shown?["message"] as? String ?? ""
        #expect(shownMessage.contains("behind") == false, "\(shownMessage)")
        let three = try #require(controller.surfaceTree.tabGroup(of: a.id))
        #expect(three.members.count == 3 && three.active == three.members[1], "after the tab on show, and on show")

        let list = await IPCTestClient.command(path, "list", ["--json"])
        let json = try #require(list?["data"] as? [String: Any] ?? list)
        let text = String(data: try JSONSerialization.data(withJSONObject: json), encoding: .utf8) ?? ""
        #expect(text.contains("\"tab_group\":0") && text.contains("\"tab_index\":2") && text.contains("\"tab_active\":true"),
                "list carries tab fields: \(text.prefix(800))")
    }

    /// The tab strip's widths: content-wide up to 200pt, shrinking in
    /// proportion when the strip is too narrow.
    @Test func tabWidthsAreContentWideUpToTheCap() {
        let w = PaneHeaderTabLayout.widths(ideal: [80, 300, 120], available: 1000)
        #expect(w == [80, PaneHeaderMetrics.tabMaxWidth, 120])
        let tight = PaneHeaderTabLayout.widths(ideal: [100, 100], available: 102)
        #expect(tight == [50, 50])
    }
}
