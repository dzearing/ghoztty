import AppKit
import Testing
import WebKit
@testable import Ghostty

/// The address field's visible shape — the rounded fill in the nav bar — is
/// larger than the text it holds: the fill is drawn around padding. A click
/// anywhere in that shape is a click in the field. The regression: a click in
/// the padding above or below the text landed on nothing, so it neither
/// focused the field nor placed the caret.
///
/// Driven with real mouse events through `NSApp.sendEvent` in a real window,
/// so the whole path is exercised — the pane's event monitor, the window's hit
/// test, and the field editor.
@MainActor
@Suite(.serialized)
struct ViewerAddressBarClickTargetTests {
    private let address = "https://example.com/a/fairly/long/path/so/the/caret/has/room"

    /// Records the mouse events the window is handed, i.e. what the click
    /// became after the app's event monitors had their say.
    private final class RecordingWindow: NSWindow {
        var mouseEvents: [NSEvent] = []
        override func sendEvent(_ event: NSEvent) {
            if [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
                mouseEvents.append(event)
            }
            super.sendEvent(event)
        }
    }

    /// A blank browser viewer in a window, its address field mounted with a
    /// real frame and showing `address`, keyboard focus on the page.
    private func makeViewer() async -> (RecordingWindow, ViewerView, NSTextField)? {
        let window = RecordingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        let viewer = ViewerView(location: ViewerView.blankPage)
        viewer.frame = window.contentView!.bounds
        window.contentView!.addSubview(viewer)
        window.makeKeyAndOrderFront(nil)
        var field: NSTextField?
        await poll {
            viewer.layoutSubtreeIfNeeded()
            guard let mounted = ViewerView.firstTextField(in: viewer),
                  !WebChromeBar.addressTextFrame(mounted, in: nil).isEmpty
            else { return false }
            field = mounted
            return true
        }
        guard let field else { return nil }
        field.stringValue = address
        window.makeFirstResponder(viewer.webView)
        return (window, viewer, field)
    }

    private func tearDown(_ window: NSWindow) {
        window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        window.orderOut(nil)
    }

    /// One left click at `point` (window coordinates). The mouse-up is queued
    /// first so a tracking loop that pulls it off the queue itself ends
    /// instead of waiting for a button that never comes up; otherwise it is
    /// dispatched after the mouse-down, as the app would.
    private func click(at point: NSPoint, in window: NSWindow) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        NSApp.sendEvent(event(.leftMouseDown))
        while let pending = NSApp.nextEvent(
            matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            NSApp.sendEvent(pending)
        }
    }

    /// The text's visible frame in window coordinates.
    private func textFrame(_ field: NSTextField) -> NSRect {
        WebChromeBar.addressTextFrame(field, in: nil)
    }

    private func isEditing(_ field: NSTextField, in window: NSWindow) -> Bool {
        guard let editor = field.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    /// The shape's padding, on each side, as the bar lays it out.
    private var padding: NSSize { WebChromeBar.addressFieldPadding }

    @Test func clickInThePaddingBelowTheTextFocusesTheField() async {
        guard let (window, _, field) = await makeViewer() else {
            #expect(Bool(false), "address field never mounted"); return
        }
        defer { tearDown(window) }
        let frame = textFrame(field)
        // Window coordinates are unflipped: below the text is a SMALLER y.
        let below = NSPoint(x: frame.midX, y: frame.minY - padding.height / 2)
        #expect(!frame.contains(below), "precondition: the point is outside the text")

        click(at: below, in: window)
        #expect(isEditing(field, in: window),
                "a click in the padding below the text did not focus the field; first responder is \(String(describing: window.firstResponder))")
    }

    @Test func clickInThePaddingAboveTheTextFocusesTheField() async {
        guard let (window, _, field) = await makeViewer() else {
            #expect(Bool(false), "address field never mounted"); return
        }
        defer { tearDown(window) }
        let frame = textFrame(field)
        let above = NSPoint(x: frame.midX, y: frame.maxY + padding.height / 2)
        #expect(!frame.contains(above), "precondition: the point is outside the text")

        click(at: above, in: window)
        #expect(isEditing(field, in: window),
                "a click in the padding above the text did not focus the field; first responder is \(String(describing: window.firstResponder))")
    }

    /// The padding beside the text belongs to the shape as well.
    @Test func clickInTheLeadingPaddingFocusesTheField() async {
        guard let (window, _, field) = await makeViewer() else {
            #expect(Bool(false), "address field never mounted"); return
        }
        defer { tearDown(window) }
        let frame = textFrame(field)
        let leading = NSPoint(x: frame.minX - padding.width / 2, y: frame.midY)
        #expect(!frame.contains(leading), "precondition: the point is outside the text")

        click(at: leading, in: window)
        #expect(isEditing(field, in: window),
                "a click in the padding beside the text did not focus the field; first responder is \(String(describing: window.firstResponder))")
    }

    /// A click in the padding of a focused field lands where a click on the
    /// text at the same horizontal position would: it reaches the field
    /// editor at a point that maps to the same character. Left where it was,
    /// the field editor maps a point below its frame to the END of the text —
    /// which is why the click is moved rather than just handed to the field.
    /// The click's mouse-up moves with it, so it cannot drag a selection out
    /// to that end-of-text index on release.
    @Test func clickInThePaddingOfAFocusedFieldLandsWhereAClickOnTheTextWould() async throws {
        guard let (window, _, field) = await makeViewer() else {
            #expect(Bool(false), "address field never mounted"); return
        }
        defer { tearDown(window) }
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let frame = textFrame(field)
        let x = frame.minX + frame.width * 0.2
        let onText = NSPoint(x: x, y: frame.midY)
        let below = NSPoint(x: x, y: frame.minY - padding.height / 2)
        func index(at point: NSPoint) -> Int {
            editor.characterIndexForInsertion(at: editor.convert(point, from: nil))
        }
        let expected = index(at: onText)
        #expect(expected > 0 && expected < (address as NSString).length,
                "precondition: a point on the text maps mid-address (got \(expected))")
        #expect(index(at: below) != expected,
                "precondition: the field editor maps the raw padding point elsewhere")

        window.mouseEvents.removeAll()
        click(at: below, in: window)
        let down = try #require(window.mouseEvents.first { $0.type == .leftMouseDown })
        let up = try #require(window.mouseEvents.first { $0.type == .leftMouseUp })
        #expect(index(at: down.locationInWindow) == expected,
                "the click reached the field at \(down.locationInWindow), index \(index(at: down.locationInWindow)); a click on the text maps to \(expected)")
        let content = try #require(window.contentView)
        let hit = content.hitTest(content.superview!.convert(down.locationInWindow, from: nil))
        #expect(hit === editor || hit?.isDescendant(of: editor) == true,
                "the moved click does not land on the field editor: \(String(describing: hit))")
        #expect(up.locationInWindow == down.locationInWindow,
                "the mouse-up stayed in the padding (\(up.locationInWindow)) while its mouse-down moved to \(down.locationInWindow)")

        // The next click, on the text itself, is not moved by the last one.
        window.mouseEvents.removeAll()
        click(at: onText, in: window)
        #expect(window.mouseEvents.map(\.locationInWindow) == [onText, onText],
                "a click on the text was moved: \(window.mouseEvents.map(\.locationInWindow))")
    }

    /// A click outside the shape is NOT a click in the field.
    @Test func clickOutsideTheShapeDoesNotFocusTheField() async {
        guard let (window, viewer, field) = await makeViewer() else {
            #expect(Bool(false), "address field never mounted"); return
        }
        defer { tearDown(window) }
        let frame = textFrame(field)
        let page = viewer.convert(NSPoint(x: viewer.bounds.midX, y: viewer.bounds.height * 0.6), to: nil)
        #expect(!frame.contains(page))

        click(at: page, in: window)
        #expect(!isEditing(field, in: window), "a click in the page focused the address field")
    }
}
