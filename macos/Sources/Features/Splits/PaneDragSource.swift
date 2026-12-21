import AppKit
import OSLog
import SwiftUI

/// The grabbable region that starts a pane drag.
///
/// One drag source serves both entry points — the persistent header in
/// rearrange mode and the hover-revealed grab handle outside it — because the
/// mode changes affordances, never behavior. Whatever starts the drag, the
/// same `PaneDragSession` resolves it and the same `PaneMoveCoordinator`
/// applies it.
struct PaneDragSource: NSViewRepresentable {
    let pane: PaneView

    /// Reflects whether a drag session is currently active.
    @Binding var isDragging: Bool

    /// Reflects whether the mouse is hovering this region.
    @Binding var isHovering: Bool

    /// A click that never became a drag (the pane header: focus, or a
    /// double-click minimizing the pane).
    var onClick: ((NSEvent) -> Void)? = nil

    /// The right-click menu (the pane header's ⋯ menu).
    var menuProvider: (() -> NSMenu?)? = nil

    /// False: clicks and the menu only (`PaneDragSourceView.canDrag`).
    var canDrag: Bool = true

    func makeNSView(context: Context) -> PaneDragSourceView {
        let view = PaneDragSourceView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: PaneDragSourceView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: PaneDragSourceView) {
        view.pane = pane
        view.canDrag = canDrag
        view.showsGrabCursor = canDrag
        if let onClick { view.onClick = onClick }
        if let menuProvider { view.menuProvider = menuProvider }
        view.onDragStateChanged = { dragging in
            isDragging = dragging
        }
        view.onHoverChanged = { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
    }
}

/// The `NSView` that owns the drag lifecycle.
///
/// `NSDraggingSession` is kept as the transport rather than a hand-rolled
/// mouse loop because it already provides the snapshot preview, Escape
/// cancellation, spring-back, and — the part that matters most here —
/// a continuous screen-point feed that spans every window on the desktop.
/// That feed is what makes cross-window dragging work without any window
/// needing to know about the drag.
final class PaneDragSourceView: HoverTrackingView, NSDraggingSource {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.dzearing.ghoztty",
        category: "pane-drag")

    var pane: PaneView?
    var onDragStateChanged: ((Bool) -> Void)?

    /// The window the pane belongs to, when it can't be found through the
    /// pane's own view: a STASHED pane is unmounted and has no window, so a
    /// pane-sidebar row names its controller explicitly. Nil means "the
    /// window the pane's content is mounted in", the grab-handle case.
    weak var controller: BaseTerminalController?

    /// A click that never became a drag (mouse-up with no drag session). The
    /// pane-sidebar row is both a drag source and a button, and the drag
    /// source has to own mouseDown to keep the window's own drag handler out
    /// of it — so the click is reported from here.
    var onClick: ((NSEvent) -> Void)?

    /// The context menu for a right-click, if this source has one.
    var menuProvider: (() -> NSMenu?)?

    /// The open-hand cursor says "grab me". A grip or header wants it; a
    /// pane-sidebar row is a list row first and keeps the arrow.
    var showsGrabCursor: Bool = true

    /// Whether a drag may start here. The hero pane's header takes clicks but
    /// does not drag: hero mode has no layout on screen to drop into.
    var canDrag: Bool = true

    /// Draw no drag image: the source moves something real with the pointer
    /// instead (`onDragMoved`) — a stack's strip moves its card.
    var showsPreview: Bool = true

    /// A stack's strip: the drag has a strip's targets
    /// (`PaneDropResolver.resolveBlade`).
    var isBlade: Bool = false

    /// A pane-sidebar row moved up and down its list: its targets are only
    /// places in that list (`PaneDragSession.isListDrag`).
    var isListDrag: Bool = false

    /// The pointer moved, in screen points, during a drag; and the drag ended.
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragFinished: (() -> Void)?

    /// How far the pointer must move with the button down before it is a drag
    /// rather than a click. A wobble during a click is not a drag.
    static let dragThreshold: CGFloat = 5

    /// Whether we are inside a drag (between `willBegin` and `endedAt`).
    private var isTracking: Bool = false

    /// Where the button went down, in window coordinates.
    private(set) var downLocation: NSPoint?

    private var escapeMonitor: Any?
    private var dragCancelledByEscape: Bool = false

    /// The card following the pointer, where it sits from the pointer, and
    /// how much of it shows: over a pane header it fades out, and the drop
    /// slot opening there shows where the pane goes instead.
    private var ghostImage: NSImage?
    private var ghostOffset: CGPoint = .zero
    private(set) var ghostAlpha: CGFloat = 1
    private var ghostFade: Timer?
    /// The pointer's last place, in screen points.
    private var lastScreenPoint: NSPoint = .zero

    /// How long the card takes to fade out over a header, or back in.
    static let ghostFadeDuration: TimeInterval = 0.16

    deinit {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
        ghostFade?.invalidate()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // Get the mouse event before the window's own drag handler, or
        // grabbing a header would move the WINDOW.
        true
    }

    override func mouseDown(with event: NSEvent) {
        // Deliberately not calling super: consuming mouseDown keeps the
        // window drag handler out of it. The drag starts in mouseDragged.
        downLocation = event.locationInWindow
        Self.logger.notice("mouse down on drag source, pane=\(self.pane?.id.uuidString ?? "none", privacy: .public)")
    }

    override func mouseUp(with event: NSEvent) {
        // A drag reports its end through `endedAt`; a mouse-up that arrives
        // here never started one, so it is a click.
        guard !isTracking else { return }
        onClick?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else {
            super.rightMouseDown(with: event)
            return
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func resetCursorRects() {
        guard showsGrabCursor || isTracking else { return }
        addCursorRect(bounds, cursor: isTracking ? .closedHand : .openHand)
    }

    // A cursor rect alone can't hold the grip. The terminal's scroll view keeps
    // its own document cursor rect over the whole pane, the two overlap as
    // siblings, and AppKit promises nothing about which one wins. So a grip
    // also takes the cursor itself, on arrival and on every move over it, and
    // hands it back when the pointer leaves — when no rect is entered and
    // nothing else would. A blade takes its hand the same way, against the
    // terminals' rects under it and the grip's beside it, but hands nothing
    // back: it has no pane on show to return to, and it may be leaving onto
    // that grip.
    private var hoverCursor: NSCursor? {
        isBlade ? .pointingHand : showsGrabCursor ? .openHand : nil
    }

    override var hoverTrackingOptions: NSTrackingArea.Options {
        hoverCursor != nil
            ? super.hoverTrackingOptions.union([.cursorUpdate, .mouseMoved])
            : super.hoverTrackingOptions
    }

    override func cursorUpdate(with event: NSEvent) { takeCursor() }
    override func mouseMoved(with event: NSEvent) { takeCursor() }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard showsGrabCursor, !isTracking else { return }
        (pane?.surfaceView?.pointerStyle.cursor ?? .arrow).set()
    }

    private func takeCursor() {
        guard !isTracking else { return }
        hoverCursor?.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isTracking, let item = prepareDrag(with: event) else { return }
        let session = beginDraggingSession(with: [item], event: event, source: self)

        // Required so `endedAt` fires immediately for a drag released outside
        // any registered destination — which is every drop over the tab bar,
        // and every drop into empty space.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    /// Everything a drag does before AppKit's session takes over: the
    /// threshold, the refusals, the ghost, and `PaneDragSession.begin`. Nil
    /// when this move does not start a drag. Separate from `mouseDragged`
    /// because a real `NSDraggingSession` waits on the physical button, so
    /// tests time this half on its own.
    func prepareDrag(with event: NSEvent) -> NSDraggingItem? {
        guard canDrag, !isTracking, let pane else { return nil }
        if let downLocation {
            let moved = hypot(event.locationInWindow.x - downLocation.x, event.locationInWindow.y - downLocation.y)
            guard moved >= Self.dragThreshold else { return nil }
        }
        let started = ContinuousClock.now
        Self.logger.notice("drag threshold passed, pane=\(pane.id.uuidString, privacy: .public)")

        // A lone pane in the only terminal window has nowhere to go: every
        // target would either be itself or a new window holding the same pane.
        // Refusing to start that drag is clearer than starting one that can
        // only be cancelled. A lone pane with ANOTHER window open is very much
        // draggable — that is how you undo a pop-out.
        guard let controller = self.controller
                ?? pane.contentView.window?.windowController as? BaseTerminalController
        else {
            Self.logger.notice("drag refused: the pane has no terminal window")
            return nil
        }
        let otherTerminalWindows = NSApp.windows.contains { window in
            window.isVisible
                && window.windowController !== controller
                && window.windowController is BaseTerminalController
        }
        guard controller.surfaceTree.isSplit || otherTerminalWindows else {
            Self.logger.notice("drag refused: a lone pane in the only terminal window")
            return nil
        }

        // The payload is a type marker only. The authoritative reference to
        // the dragged pane lives in `PaneDragSession`, which is safe because
        // pane drags never leave the application.
        let item = NSPasteboardItem()
        item.setString(pane.id.uuidString, forType: .ghosttyPaneId)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)

        let pointer = convert(event.locationInWindow, from: nil)
        if showsPreview, let ghost = MainActor.assumeIsolated({ PaneDragGhost.image(for: pane) }) {
            // Held where it was grabbed, as the pane is drawn now.
            let footprint = pane.footprintView
            let grab: CGPoint? = if let paneWindow = footprint.window, let window {
                PaneDragGhost.grab(
                    point: window.convertPoint(toScreen: downLocation ?? event.locationInWindow),
                    paneRect: paneWindow.convertToScreen(footprint.convert(footprint.bounds, to: nil)))
            } else {
                nil
            }
            let frame = PaneDragGhost.frame(imageSize: ghost.size, pointer: pointer, grab: grab)
            draggingItem.setDraggingFrame(frame, contents: ghost)
            ghostImage = ghost
            ghostOffset = CGPoint(x: frame.minX - pointer.x, y: frame.minY - pointer.y)
            ghostAlpha = 1
        } else if showsPreview, let row = ownSnapshot {
            // A stashed pane is unmounted and has nothing to show; the row it
            // is being dragged from stands in for it.
            draggingItem.setDraggingFrame(
                NSRect(
                    x: pointer.x - row.size.width / 2,
                    y: pointer.y - row.size.height / 2,
                    width: row.size.width,
                    height: row.size.height),
                contents: row)
        } else {
            // AppKit wants a frame for the item; an empty image draws nothing.
            draggingItem.setDraggingFrame(NSRect(x: pointer.x, y: pointer.y, width: 1, height: 1),
                                          contents: NSImage(size: NSSize(width: 1, height: 1)))
        }

        let ghostBuilt = ContinuousClock.now
        MainActor.assumeIsolated {
            PaneDragSession.shared.begin(pane: pane, from: controller, isBlade: isBlade, isListDrag: isListDrag)
        }
        onDragStateChanged?(true)
        Self.logger.notice("""
            drag prepared: ghost \(Self.ms(ghostBuilt - started), privacy: .public)ms, \
            session \(Self.ms(ContinuousClock.now - ghostBuilt), privacy: .public)ms
            """)
        return draggingItem
    }

    private static func ms(_ duration: Duration) -> String {
        String(format: "%.1f", Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000)
    }

    // MARK: NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        isTracking = true
        dragCancelledByEscape = false
        window?.invalidateCursorRects(for: self)
        Self.logger.notice("drag began")
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.dragCancelledByEscape = true
            }
            return event
        }
        MainActor.assumeIsolated {
            PaneDragSession.shared.update(screenPoint: screenPoint)
        }
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        NSCursor.closedHand.set()
        onDragMoved?(screenPoint)
        lastScreenPoint = screenPoint
        let overHeader = MainActor.assumeIsolated {
            PaneDragSession.shared.update(screenPoint: screenPoint)
            if case .tab = PaneDragSession.shared.target { return true }
            return false
        }
        fadeGhost(to: overHeader ? 0 : 1, in: session)
    }

    /// Ease the card toward `alpha`, a step a frame. The drag image is an
    /// image, not a layer, so each step is the card redrawn at that alpha.
    private func fadeGhost(to alpha: CGFloat, in session: NSDraggingSession) {
        guard let ghostImage, ghostAlpha != alpha || ghostFade != nil else { return }
        ghostFade?.invalidate()
        let step = 1 / (Self.ghostFadeDuration * 60)
        ghostFade = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self, weak session] timer in
            guard let self, let session else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                let next = alpha < self.ghostAlpha
                    ? Swift.max(alpha, self.ghostAlpha - step)
                    : Swift.min(alpha, self.ghostAlpha + step)
                self.ghostAlpha = next
                let contents = next >= 1 ? ghostImage : PaneDragGhost.faded(ghostImage, alpha: next)
                let frame = CGRect(
                    x: self.lastScreenPoint.x + self.ghostOffset.x,
                    y: self.lastScreenPoint.y + self.ghostOffset.y,
                    width: ghostImage.size.width, height: ghostImage.size.height)
                session.enumerateDraggingItems(
                    options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]
                ) { item, _, _ in
                    item.setDraggingFrame(frame, contents: contents)
                }
                if next == alpha {
                    timer.invalidate()
                    self.ghostFade = nil
                }
            }
        }
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }

        // `endedAt` is the SINGLE commit site, whatever `operation` says. A
        // drop over the tab bar lands outside every registered destination
        // and reports `[]`, and a drop over a pane reports `.move`; both mean
        // the same thing here, because the target was resolved from the move
        // feed and not from whoever happened to accept the drag.
        let cancelled = dragCancelledByEscape
        MainActor.assumeIsolated {
            PaneDragSession.shared.end(commit: !cancelled)
        }

        Self.logger.notice("drag ended, cancelled=\(cancelled, privacy: .public)")
        ghostFade?.invalidate()
        ghostFade = nil
        ghostImage = nil
        isTracking = false
        downLocation = nil
        window?.invalidateCursorRects(for: self)
        onDragStateChanged?(false)
        onDragFinished?()
    }
}

extension PaneDragSourceView {
    /// What is drawn under this view — for a pane-sidebar row, the row
    /// itself — as a stand-in drag preview, at its on-screen size.
    fileprivate var ownSnapshot: NSImage? {
        guard let host = superview, !bounds.isEmpty else { return nil }
        let rect = convert(bounds, to: host)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        host.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }
}

extension PaneView {
    /// A snapshot of the pane's mounted content, for the drag preview.
    var dragSnapshot: NSImage? {
        let view = contentView
        guard !view.bounds.isEmpty,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

/// A view that reports whether the pointer is over it — from WHERE THE
/// POINTER IS, not from the enter/exit events alone.
///
/// A layout change (a sidebar group folding open, rows sliding) makes AppKit
/// rebuild every tracking area, and a rebuilt area fires an exit and a fresh
/// enter for a pointer that never moved: the hover fill blinked off for a
/// frame. Every event is checked against the real pointer location, and a
/// rebuilt area re-syncs from it, so hover only changes when the answer does
/// — including a row that slides out from under a still pointer.
class HoverTrackingView: NSView {
    var onHoverChanged: ((Bool) -> Void)?

    /// What the tracking area asks AppKit for.
    var hoverTrackingOptions: NSTrackingArea.Options { [.mouseEnteredAndExited, .activeInActiveApp] }

    private var isHovered = false
    private var holdObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []

    /// While an item is dragged up and down the sidebar, every hover stays
    /// as it is: the rows it passes do not light up under the pointer, and
    /// the dragged one keeps its own look — but no pane keeps the tint its
    /// tile gave it (`PaneSidebarHover`). Let go, each re-syncs from where
    /// the pointer is.
    static var isHeld = false {
        didSet {
            guard isHeld != oldValue else { return }
            if isHeld {
                PaneSidebarHover.shared.clear()
            } else {
                NotificationCenter.default.post(name: heldDidEnd, object: nil)
            }
        }
    }

    private static let heldDidEnd = Notification.Name("HoverTrackingView.heldDidEnd")

    deinit {
        if let holdObserver { NotificationCenter.default.removeObserver(holdObserver) }
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: hoverTrackingOptions,
            owner: self,
            userInfo: nil))
        // Called mid-layout: report after it, not during a view update.
        DispatchQueue.main.async { [weak self] in self?.syncHover() }
    }

    override func mouseEntered(with event: NSEvent) { syncHover() }
    override func mouseExited(with event: NSEvent) { syncHover() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHovered(false) }
        // Another window brought forward over this one (a row clicked in
        // its sidebar) sends no exit: re-sync as the windows change places.
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncHover() }
                })
            }
        }
        if holdObserver == nil {
            holdObserver = NotificationCenter.default.addObserver(
                forName: Self.heldDidEnd, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncHover() }
            }
        }
    }

    /// The pointer in this view's coordinates, or nil when it can't be over
    /// it (no window, or the app inactive — the tracking area's own scope).
    var pointerLocation: NSPoint? {
        guard let window, NSApp.isActive else { return nil }
        return convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }

    /// Whether no other of the app's windows is in front of this one at the
    /// pointer. A window brought forward over this one sends no exit.
    ///
    /// `NSApp.orderedWindows` is a WindowServer round trip that builds every
    /// window, and every row's `updateTrackingAreas` lands here on each frame
    /// of a sidebar scroll — with 25 windows that query was most of the main
    /// thread. So it is asked only for a view the pointer is inside (see
    /// `syncHover`), and never for the key window, which is already the
    /// app's frontmost.
    var isFrontmostAtPointer: Bool {
        guard let window else { return false }
        if window.isKeyWindow { return true }
        let screenPoint = NSEvent.mouseLocation
        let front = NSApp.orderedWindows.first {
            $0.isVisible && $0.level == window.level && $0.frame.contains(screenPoint)
        }
        return front == nil || front === window
    }

    func syncHover() {
        guard !Self.isHeld else { return }
        guard let point = pointerLocation, !isHiddenOrHasHiddenAncestor, bounds.contains(point) else {
            return setHovered(false)
        }
        setHovered(isFrontmostAtPointer)
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        onHoverChanged?(hovered)
    }
}

/// `HoverTrackingView` for SwiftUI, behind content that handles its own
/// clicks: it never takes a hit test.
struct HoverTrackingArea: NSViewRepresentable {
    @Binding var isHovered: Bool

    final class View: HoverTrackingView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> View {
        let view = View()
        view.onHoverChanged = { isHovered = $0 }
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        view.onHoverChanged = { isHovered = $0 }
    }
}
