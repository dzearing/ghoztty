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
            let caret = await H.poll(timeout: 1) { target.holdsKeyboardFocus }
            #expect(caret, """
                switch \(n): the tab clicked has the caret — first responder \(String(describing: window.firstResponder)), \
                a \(a.holdsKeyboardFocus) c \(c.holdsKeyboardFocus) b \(b.holdsKeyboardFocus), \
                target's window \(String(describing: target.surfaceView?.window)), key \(window.isKeyWindow)
                """)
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
            // The app sends a key to its KEY window, whatever the event's
            // window number: another test's window left key took them.
            window.makeKeyAndOrderFront(nil)
            #expect(NSApp.keyWindow === window || !NSApp.isActive, "the window is key")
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

    // MARK: Drag to tab

    /// The header's own drag source (the 30pt band) of `pane`'s place.
    static func band(of pane: PaneView, in window: NSWindow) -> PaneDragSourceView? {
        guard let root = window.contentView?.superview else { return nil }
        return H.sources(in: root).first {
            $0.pane === pane && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height >= PaneHeaderMetrics.height - 1
        }
    }

    /// A real drag start from `source` at `point` (window coordinates): the
    /// press, then a move past the threshold — everything the drag source
    /// does before AppKit's session takes over, which waits on a physical
    /// button. The moves after are fed to the session as that session would.
    static func beginDrag(_ source: PaneDragSourceView, at point: NSPoint, in window: NSWindow) throws {
        source.mouseDown(with: try #require(H.mouse(.leftMouseDown, point, in: window)))
        let moved = NSPoint(x: point.x + 8, y: point.y - 8)
        #expect(source.prepareDrag(with: try #require(H.mouse(.leftMouseDragged, moved, in: window))) != nil)
    }

    static func drag(to point: NSPoint, in window: NSWindow) {
        PaneDragSession.shared.update(screenPoint: window.convertPoint(toScreen: point))
    }

    static func tabIndex() -> Int? {
        if case .tab(_, _, let index) = PaneDragSession.shared.target { return index }
        return nil
    }

    /// A pane dragged by its header onto another's header becomes a tab
    /// there, where the slot showed it: before the title, or after. Its old
    /// place goes, and its neighbour grows into the room — gliding, not
    /// jumping.
    @Test func aPaneDroppedOnAHeaderBecomesATab() async throws {
        let a = try Self.printing("AAAA"), b = try Self.printing("BBBB")
        let controller = try await H.open(try SplitTree(view: a).inserting(view: b, at: a, direction: .right))
        defer { controller.close() }
        controller.paneSidebarState.isHidden = true
        let window = try #require(controller.window)
        await H.settle(0.8)
        let cardA = H.card(of: a), cardB = H.card(of: b)
        let headerY = cardA.maxY - PaneHeaderMetrics.height / 2

        try Self.beginDrag(try #require(Self.band(of: b, in: window)), at: H.headerPoint(of: b), in: window)
        Self.drag(to: NSPoint(x: cardA.midX, y: headerY), in: window)
        #expect(PaneDragSession.shared.target == .tab(window: PaneDropWindowRef(controller), place: a.id, index: 1))
        await H.settle(0.4)
        let slot = try #require(PaneHeaderMarkerView.slot(in: window), "a slot opens in the header")
        #expect(slot.place == a.id)
        #expect(slot.rect.width > 60, "the slot is the size of the tab it will be: \(slot.rect)")
        #expect(slot.rect.minX > cardA.minX + 40, "after the title")

        Self.drag(to: NSPoint(x: cardA.minX + 10, y: headerY), in: window)
        #expect(Self.tabIndex() == 0, "before the title")
        Self.drag(to: NSPoint(x: cardA.midX, y: headerY), in: window)
        #expect(Self.tabIndex() == 1)
        // Off the header, onto the body: today's split targets, no slot.
        Self.drag(to: NSPoint(x: cardA.midX, y: cardA.midY), in: window)
        #expect(Self.tabIndex() == nil)
        await H.settle(0.4)
        #expect(PaneHeaderMarkerView.slot(in: window) == nil, "the slot closes off the header")
        Self.drag(to: NSPoint(x: cardA.midX, y: headerY), in: window)

        // The glide moves the cards (`PaneCardView`), as drawn.
        func cards(_ view: NSView) -> [PaneCardView] {
            ((view as? PaneCardView).map { [$0] } ?? []) + view.subviews.flatMap(cards)
        }
        let root = try #require(window.contentView)
        PaneDragSession.shared.end(commit: true)
        var widths: [CGFloat] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(8))
            let shown = cards(root).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && !$0.isContentHidden }
            widths.append(shown.map { $0.bounds.width - PaneCardView.outset * 2 }.max() ?? 0)
        }
        await H.settle(0.6)
        #expect(controller.surfaceTree.visibleLeaves.map(\.id) == [b.id], "one place, the dropped tab on show")
        #expect(controller.surfaceTree.tabs(of: a).map(\.id) == [a.id, b.id])
        let whole = cardA.union(cardB)
        #expect(abs(H.card(of: b).width - whole.width) < 2, "the place takes the room: \(H.card(of: b)) vs \(whole)")
        #expect(widths.contains { $0 > cardA.width + 4 && $0 < whole.width - 4 }, "it glides into the room: \(widths)")
        #expect(await H.poll(timeout: 1) { b.holdsKeyboardFocus }, "the dropped tab has the caret")
    }

    /// Every card glides from where it was drawn: none starts away from
    /// where it was (a fresh stage has no frame yet, and its first steps
    /// must not place cards from its origin), and the panes the drop did
    /// not touch never move. With the sidebar on show, three panes.
    @Test func aTabDropMovesOnlyWhatItChanges() async throws {
        let a = try Self.printing("AAAA"), b = try Self.printing("BBBB"), c = try Self.printing("CCCC")
        let tree = try SplitTree(view: a).inserting(view: b, at: a, direction: .right)
            .inserting(view: c, at: b, direction: .down)
        let controller = try await H.open(tree)
        defer { controller.close() }
        let window = try #require(controller.window)
        await H.settle(1)
        func cards(_ view: NSView) -> [PaneCardView] {
            ((view as? PaneCardView).map { [$0] } ?? []) + view.subviews.flatMap(cards)
        }
        let root = try #require(window.contentView)
        func drawn() -> [UUID: CGRect] {
            var out: [UUID: CGRect] = [:]
            for card in cards(root) where card.window != nil && !card.isHiddenOrHasHiddenAncestor {
                guard let id = card.paneID else { continue }
                out[id] = card.convert(card.bounds, to: nil)
            }
            return out
        }
        let before = drawn()
        let cardA = H.card(of: a)
        try Self.beginDrag(try #require(Self.band(of: c, in: window)), at: H.headerPoint(of: c), in: window)
        Self.drag(to: NSPoint(x: cardA.midX, y: cardA.maxY - PaneHeaderMetrics.height / 2), in: window)
        #expect(Self.tabIndex() == 1)
        PaneDragSession.shared.end(commit: true)
        var frames: [[UUID: CGRect]] = []
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(8))
            frames.append(drawn())
        }
        await H.settle(0.5)
        let after = drawn()
        let names = [a.id: "a", b.id: "b", c.id: "c"]
        // Until SwiftUI takes the new tree, the window is as it was.
        let changed = Array(frames.drop { $0 == before })
        #expect(!changed.isEmpty)
        for (n, frame) in changed.enumerated() {
            for (id, rect) in frame {
                let name = names[id] ?? "?"
                // c, on show in a's place, starts there; b grows down from
                // where it was; neither ever leaves the span between.
                let start = id == c.id ? before[a.id] : before[id]
                guard let start, let end = after[id] else { continue }
                let span = start.union(end).insetBy(dx: -2, dy: -2)
                #expect(span.contains(rect), "frame \(n): \(name) at \(rect), outside \(start) → \(end)")
            }
        }
        #expect(changed.allSatisfy { $0[c.id].map { abs($0.minX - before[a.id]!.minX) < 2 } ?? true },
                "the place on the left never moves")
    }

    /// A tab drags out like any pane: onto another pane's edge it splits
    /// it, into a divider's gap it is inserted — the tab on show or one
    /// behind it — and the place it left keeps its other tabs.
    @Test func aTabDragsOutLikeAnyPane() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        let ref = PaneDropWindowRef(controller)

        // The tab behind (a) onto b's right edge.
        let tabA = try #require(Self.tabFrame(of: a, in: window))
        let sourceA = try #require(Self.tabSources(window).first { $0.pane === a })
        try Self.beginDrag(sourceA, at: NSPoint(x: tabA.midX, y: tabA.midY), in: window)
        let cardB = H.card(of: b)
        Self.drag(to: NSPoint(x: cardB.maxX - 40, y: cardB.midY), in: window)
        #expect(PaneDragSession.shared.target == .split(window: ref, pane: b.id, direction: .right),
                "\(String(describing: PaneDragSession.shared.target))")
        PaneDragSession.shared.end(commit: true)
        await H.settle(0.8)
        #expect(controller.surfaceTree.visibleLeaves.map(\.id) == [c.id, b.id, a.id],
                "\(controller.surfaceTree.visibleLeaves.map(\.id)) vs c b a")
        #expect(controller.surfaceTree.tabGroup(of: c.id) == nil)

        // Tab c onto b again, and drag the tab on show (b) into a divider.
        #expect(controller.tabPane(b, onto: c))
        await H.settle(0.8)
        let tabB = try #require(Self.tabFrame(of: b, in: window))
        let sourceB = try #require(Self.tabSources(window).first { $0.pane === b })
        try Self.beginDrag(sourceB, at: NSPoint(x: tabB.midX, y: tabB.midY), in: window)
        let left = H.card(of: b), right = H.card(of: a)
        Self.drag(to: NSPoint(x: (left.maxX + right.minX) / 2, y: left.midY), in: window)
        guard case .insert = PaneDragSession.shared.target else {
            Issue.record("not an insert: \(String(describing: PaneDragSession.shared.target))")
            PaneDragSession.shared.end(commit: false)
            return
        }
        PaneDragSession.shared.end(commit: true)
        await H.settle(0.8)
        #expect(controller.surfaceTree.visibleLeaves.map(\.id) == [c.id, b.id, a.id],
                "\(controller.surfaceTree.visibleLeaves.map(\.id))")
    }

    /// A tab dragged over a split shows where it will land, as any pane
    /// does: the half it would fill lights up — a pane beside its place,
    /// or its own place (which stays, its next tab on show).
    @Test func aTabDraggedOutShowsWhereItLands() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        WindowInUse.setInUseForTesting(window, true)
        let recorder = WindowFrameRecorder()
        try await recorder.start(window)

        func frame() async throws -> CGImage {
            await H.settle(0.35)
            let frames = await recorder.peek()
            return try #require(frames.last?.1, "no frame")
        }
        let cardB = H.card(of: b), place = H.card(of: c)
        let bRight = NSRect(x: cardB.midX + 20, y: cardB.minY + 20, width: cardB.width / 2 - 40, height: cardB.height - 80)
        let placeLeft = NSRect(x: place.minX + 20, y: place.minY + 20, width: place.width / 2 - 40, height: place.height - 80)
        // The stream sends a frame when the window changes: wait for the
        // first before reading the resting one.
        for _ in 0..<40 where await recorder.peek().isEmpty { await H.settle(0.05) }
        let resting = try await frame()

        let cases: [(String, PaneView, NSPoint, NSRect)] = [
            ("the tab behind onto b's right edge", a, NSPoint(x: cardB.maxX - 30, y: cardB.midY), bRight),
            ("the tab on show onto b's right edge", c, NSPoint(x: cardB.maxX - 30, y: cardB.midY), bRight),
            ("the tab on show onto its own place's left edge", c, NSPoint(x: place.minX + 30, y: place.midY), placeLeft),
        ]
        for (name, tab, point, lit) in cases {
            let frameOfTab = try #require(Self.tabFrame(of: tab, in: window))
            let source = try #require(Self.tabSources(window).first { $0.pane === tab })
            try Self.beginDrag(source, at: NSPoint(x: frameOfTab.midX, y: frameOfTab.midY), in: window)
            Self.drag(to: point, in: window)
            #expect(PaneDragSession.shared.target != nil, "\(name): a target")
            let shown = try await frame()
            let change = Self.difference(Self.pixels(resting, lit, in: window), Self.pixels(shown, lit, in: window))
            #expect(change > 8, "\(name): the landing half lights up (\(change)) — \(String(describing: PaneDragSession.shared.target))")
            PaneDragSession.shared.end(commit: false)
            await H.settle(0.3)
        }
        _ = await recorder.stop()
    }

    /// The drop position is read against where the header's tabs rest when
    /// the pointer comes onto it, so it only ever moves with the pointer:
    /// swept left to right it steps 0, 1, 2 and never back, the ONE slot
    /// moving right with it while the tabs slide; and held still at any
    /// point — even where the slot slid a tab out from under the pointer —
    /// it stays put.
    @Test func theDropSlotNeverOscillates() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        let tabA = try #require(Self.tabFrame(of: a, in: window))
        let tabC = try #require(Self.tabFrame(of: c, in: window))
        let y = tabA.midY

        try Self.beginDrag(try #require(Self.band(of: b, in: window)), at: H.headerPoint(of: b), in: window)
        var indices: [Int] = []
        var slots: [CGFloat] = []
        var x = tabA.minX + 2
        while x < tabC.maxX + 40 {
            Self.drag(to: NSPoint(x: x, y: y), in: window)
            indices.append(try #require(Self.tabIndex(), "over the header at x \(x)"))
            try await Task.sleep(for: .milliseconds(16))
            if let slot = PaneHeaderMarkerView.slot(in: window) { slots.append(slot.rect.midX) }
            x += 3
        }
        #expect(indices.first == 0 && indices.last == 2)
        #expect(zip(indices, indices.dropFirst()).allSatisfy { $0 <= $1 }, "the index went back: \(indices)")
        #expect(Set(indices) == [0, 1, 2])
        #expect(zip(slots, slots.dropFirst()).allSatisfy { $0 <= $1 + 0.5 }, "the slot moved back: \(slots)")

        // Held still either side of a tab's middle: the slot opens there and
        // slides the tabs after it right, under the pointer. The index stays.
        for point in [NSPoint(x: tabA.midX + 3, y: y), NSPoint(x: tabC.midX - 3, y: y), NSPoint(x: tabC.midX + 3, y: y)] {
            Self.drag(to: NSPoint(x: tabA.minX - 200, y: tabA.minY - 200), in: window)
            await H.settle(0.3)
            var seen: Set<Int> = []
            for _ in 0..<25 {
                Self.drag(to: point, in: window)
                seen.insert(try #require(Self.tabIndex()))
                try await Task.sleep(for: .milliseconds(16))
            }
            #expect(seen.count == 1, "held at \(point.x) the index changed: \(seen)")
        }
        PaneDragSession.shared.end(commit: false)
        await H.settle(0.4)
        #expect(controller.surfaceTree.tabs(of: c).map(\.id) == [a.id, c.id], "a cancelled drag changes nothing")
        #expect(PaneHeaderMarkerView.slot(in: window) == nil)
    }

    /// A tab dragged out of its strip onto another header joins that place,
    /// and the place it left keeps its last tab, as a title. Dragged along
    /// its own strip it changes places with its neighbour.
    @Test func aTabMovesBetweenHeadersAndAlongItsStrip() async throws {
        let (controller, a, b, c) = try await Self.tabbedWindow()
        defer { controller.close() }
        let window = try #require(controller.window)
        let tabA = try #require(Self.tabFrame(of: a, in: window))
        let tabC = try #require(Self.tabFrame(of: c, in: window))
        let sourceA = try #require(Self.tabSources(window).first { $0.pane === a })

        // Along its own strip: a after c.
        try Self.beginDrag(sourceA, at: NSPoint(x: tabA.midX, y: tabA.midY), in: window)
        Self.drag(to: NSPoint(x: tabA.midX + 2, y: tabA.midY), in: window)
        #expect(PaneDragSession.shared.target == nil, "dropped where it is, it means nothing")
        Self.drag(to: NSPoint(x: tabC.maxX - 4, y: tabC.midY), in: window)
        #expect(Self.tabIndex() == 2)
        PaneDragSession.shared.end(commit: true)
        await H.settle(0.8)
        #expect(controller.surfaceTree.tabs(of: a).map(\.id) == [c.id, a.id])
        #expect(controller.surfaceTree.visibleLeaves.first === a, "the dragged tab goes on show")

        // Out onto b's header.
        let tabNowA = try #require(Self.tabFrame(of: a, in: window))
        let source = try #require(Self.tabSources(window).first { $0.pane === a })
        try Self.beginDrag(source, at: NSPoint(x: tabNowA.midX, y: tabNowA.midY), in: window)
        let cardB = H.card(of: b)
        Self.drag(to: NSPoint(x: cardB.midX, y: cardB.maxY - PaneHeaderMetrics.height / 2), in: window)
        #expect(PaneDragSession.shared.target == .tab(window: PaneDropWindowRef(controller), place: b.id, index: 1))
        PaneDragSession.shared.end(commit: true)
        await H.settle(0.8)
        #expect(controller.surfaceTree.tabs(of: b).map(\.id) == [b.id, a.id])
        #expect(controller.surfaceTree.tabGroup(of: c.id) == nil, "c's place has one pane left: no group")
        #expect(controller.surfaceTree.visibleLeaves.map(\.id) == [c.id, a.id])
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
