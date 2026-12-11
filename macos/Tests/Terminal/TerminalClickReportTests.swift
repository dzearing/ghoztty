import AppKit
import GhosttyKit
import Testing
@testable import Ghostty

/// What a program tracking the mouse (Claude Code's fullscreen UI turns on
/// SGR mouse reporting) is told about a left click: a press and a release at
/// the cell actually clicked. A stale position reads as a drag or a click
/// elsewhere: the program selects a range and copies it over whatever was on
/// the clipboard, or double-click selects the wrong word.
@MainActor
@Suite(.serialized)
final class TerminalClickReportTests {
    private var opened: [TerminalController] = []
    private let log = NSTemporaryDirectory() + "click-report-\(UUID().uuidString).bin"

    deinit {
        MainActor.assumeIsolated {
            for c in opened where !c.windowHasClosed { c.forceCloseWindow() }
            for c in opened { for p in c.surfaceTree { p.surfaceView?.releaseClosedSurface() } }
            SessionLayoutManifest.shared.flushWrites()
        }
        try? FileManager.default.removeItem(atPath: log)
    }

    /// A window whose terminal turns on SGR mouse reporting and records
    /// every byte it is sent.
    private func open() async throws -> (NSWindow, Ghostty.SurfaceView) {
        let ghostty = try #require((NSApp.delegate as? AppDelegate)?.ghostty)
        let app = try #require(ghostty.app)
        var config = Ghostty.SurfaceConfiguration()
        config.command = "/bin/sh -c 'printf \"\\033[?1000h\\033[?1006h\"; stty raw -echo; cat > \(log)'"
        let pane = PaneView(surface: Ghostty.SurfaceView(app, baseConfig: config))
        let c = TerminalController.newWindow(ghostty, tree: SplitTree<PaneView>(view: pane), activate: true)
        opened.append(c)
        let window = try #require(c.window)
        window.setContentSize(NSSize(width: 800, height: 500))
        let surface = try #require(pane.surfaceView)
        window.makeFirstResponder(surface)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        return (window, surface)
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in surface: Ghostty.SurfaceView, window: NSWindow, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// The SGR reports the program got: (button, col, row, isPress).
    private func reports() async throws -> [(Int, Int, Int, Bool)] {
        try await Task.sleep(nanoseconds: 500_000_000)
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        let regex = try NSRegularExpression(pattern: "\u{1B}\\[<(\\d+);(\\d+);(\\d+)([Mm])")
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
            let g = { (i: Int) in String(text[Range(m.range(at: i), in: text)!]) }
            return (Int(g(1))!, Int(g(2))!, Int(g(3))!, g(4) == "M")
        }
    }

    /// A click and a quick second click on a window that is not key (the
    /// test host is never the active app), with no mouse move reaching the
    /// view first — coming back to the window and clicking twice. Every
    /// report lands on the clicked cell. Before the fix the press was dropped
    /// and the release reported at 1;1, the stale position.
    @Test func clicksOnAWindowComingBackAreReportedWhereTheyHappened() async throws {
        let (window, surface) = try await open()
        try #require(!window.isKeyWindow, "the test needs a window that is not key")
        let p = NSPoint(x: 200, y: surface.bounds.height - 100)
        for n in 1...2 {
            NSApp.sendEvent(event(.leftMouseDown, at: p, in: surface, window: window, clicks: n))
            NSApp.sendEvent(event(.leftMouseUp, at: p, in: surface, window: window, clicks: n))
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        let got = try await reports()
        try #require(!got.isEmpty, "the program was told nothing")
        let cells = Set(got.map { "\($0.1);\($0.2)" })
        #expect(cells.count == 1 && !cells.contains("1;1"), "reports at \(cells): \(got)")
        #expect(got.first?.3 == true, "the first report is a release with no press: \(got)")
    }

    /// A press and its release are reported at the cell clicked, even when
    /// the last mouse move the view saw was somewhere else.
    @Test func aClickIsReportedWhereItHappened() async throws {
        let (window, surface) = try await open()
        // The last move the view heard of: the top-left corner.
        surface.mouseMoved(with: event(.mouseMoved, at: NSPoint(x: 2, y: surface.bounds.height - 2), in: surface, window: window))
        // Then a click far from it, with no move in between.
        let p = NSPoint(x: 300, y: surface.bounds.height - 200)
        surface.mouseDown(with: event(.leftMouseDown, at: p, in: surface, window: window))
        surface.mouseUp(with: event(.leftMouseUp, at: p, in: surface, window: window))
        let got = try await reports()
        let press = try #require(got.first { $0.3 }, "no press reported: \(got)")
        let release = try #require(got.first { !$0.3 }, "no release reported: \(got)")
        #expect(press.1 > 10 && press.2 > 5, "the press was reported at \(press.1);\(press.2), where the mouse last moved, not where it was clicked")
        #expect(press.1 == release.1 && press.2 == release.2, "press at \(press.1);\(press.2) but release at \(release.1);\(release.2): a drag")
    }
}
