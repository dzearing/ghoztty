import AppKit
import SwiftUI

/// The title of a pane tucked into a stack (see `PaneLayout`): the pane's
/// name running along its strip, which is the pane's own card at the strip's
/// size (`PaneCardView`). It fades in as the card goes into its strip.
/// Clicking it focuses the pane, which is what brings it forward — the
/// stack's run follows focus (`PaneStackState`). Its ✕ — at the top of a
/// vertical blade, the right end of a horizontal strip — closes the pane
/// where it is, as the pane header's does.
///
/// The tab is an AppKit view hosting its SwiftUI face: the pane under it is an
/// AppKit view (a Metal terminal, a web view), and SwiftUI content drawn as a
/// sibling above one neither shows reliably nor wins the click.
final class PaneStackTabView: NSView {
    weak var pane: PaneView? {
        didSet { dragSource.pane = pane }
    }
    /// The card is a strip, not a card on its way into or out of one: only
    /// a strip takes clicks and is a drop target.
    var isStrip = false
    private var host: NSHostingView<PaneStackTabFace>?
    private let hover = PaneStackTabFace.Hover()
    /// The ✕, above the drag source: a press on it is the button's alone,
    /// neither a click on the strip nor the start of a drag.
    private var closeHost: NSHostingView<PaneStackTabClose>?
    private var axis: PaneLayout.Direction = .horizontal

    /// A click brings the pane forward; a drag picks it up, with a strip's
    /// targets: a slot between the cards and strips of its row, a window's
    /// edge, or a screen's (`PaneDropResolver.resolveBlade`).
    private let dragSource = PaneDragSourceView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        dragSource.showsGrabCursor = false
        dragSource.isBlade = true
        dragSource.onClick = { [weak self] _ in self?.activate() }
        // No drag image: the card itself comes out of the stack and follows
        // the pointer, and settles back when it is dropped.
        dragSource.showsPreview = false
        dragSource.onDragMoved = { [weak self] point in self?.dragged(to: point) }
        dragSource.onDragFinished = { [weak self] in
            self?.dragStart = nil
            self?.card?.settle()
        }
        dragSource.autoresizingMask = [.width, .height]
        addSubview(dragSource)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Brings the pane forward")
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(face: PaneStackTabFace) {
        var face = face
        face.hover = hover
        if let host {
            host.rootView = face
        } else {
            let host = NSHostingView(rootView: face)
            host.sizingOptions = []
            if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
            host.autoresizingMask = [.width, .height]
            host.frame = bounds
            addSubview(host, positioned: .below, relativeTo: dragSource)
            self.host = host
        }
        axis = face.axis
        let close = PaneStackTabClose(pane: face.pane, palette: .init(isLight: face.isLight))
        if let closeHost {
            closeHost.rootView = close
        } else {
            let closeHost = PaneStackTabCloseHost(rootView: close)
            closeHost.sizingOptions = []
            if #available(macOS 13.3, *) { closeHost.safeAreaRegions = [] }
            addSubview(closeHost, positioned: .above, relativeTo: dragSource)
            self.closeHost = closeHost
        }
        placeClose()
    }

    private func placeClose() {
        var frame = PaneStackTabFace.closeFrame(in: bounds.size, axis: axis)
        // The face is laid out from the top; this view's origin is its bottom.
        frame.origin.y = bounds.height - frame.maxY
        guard let closeHost, closeHost.frame != frame else { return }
        closeHost.frame = frame
    }

    // Read when asked, so it follows a banner or title change between layouts.
    override func accessibilityLabel() -> String? {
        pane.map { "Tucked pane: \($0.displayLabel)" }
    }

    // The whole tab but its ✕ is one target; the face inside it is only
    // drawing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isStrip, !isHidden, frame.contains(point) else { return nil }
        if let closeHost, let superview {
            let local = convert(point, from: superview)
            if closeHost.frame.contains(local) { return closeHost.hitTest(local) ?? closeHost }
        }
        return dragSource
    }

    override func layout() {
        super.layout()
        dragSource.frame = bounds
        placeClose()
    }

    // A click on a tab in a background window brings the pane forward in
    // that same click, as clicking a pane focuses it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }


    private func setHovered(_ hovered: Bool) {
        guard hover.isHovered != hovered else { return }
        hover.isHovered = hovered
    }

    override func accessibilityPerformPress() -> Bool {
        activate()
        return true
    }

    /// Where the drag started, in screen points.
    private var dragStart: NSPoint?

    private var card: PaneCardView? {
        sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? PaneCardView }.first
    }

    private func dragged(to point: NSPoint) {
        let start = dragStart ?? point
        dragStart = start
        // Screen points run up; the stage runs down.
        card?.lift(by: CGSize(width: point.x - start.x, height: start.y - point.y))
    }

    private func activate() {
        setHovered(false)
        guard let pane else { return }
        Ghostty.moveFocus(to: pane)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// Every tab mounted in a window, so a pane drag can find them on each
    /// mouse move without walking the view tree.
    private static let mounted = NSHashTable<PaneStackTabView>.weakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Self.mounted.remove(self)
        } else {
            Self.mounted.add(self)
        }
    }

    /// The tabs showing in `window`, by the pane each fronts. Only showing:
    /// every card keeps its tab view, hidden while it is on show, and a
    /// hidden tab — wherever it was last — is not where its pane is.
    static func all(in window: NSWindow) -> [UUID: PaneStackTabView] {
        var found: [UUID: PaneStackTabView] = [:]
        for tab in mounted.allObjects where tab.window === window && tab.isStrip && !tab.isHidden {
            guard let pane = tab.pane else { continue }
            found[pane.id] = tab
        }
        return found
    }
}

/// A strip in a background window closes on the first click, as it comes
/// forward on the first click.
private final class PaneStackTabCloseHost: NSHostingView<PaneStackTabClose> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A strip's ✕: the pane header's own button and its close, always showing,
/// as the header's does. With tabs it closes the tab on show, the one the
/// strip is named by.
struct PaneStackTabClose: View {
    let pane: PaneView
    let palette: PaneHeaderPalette

    var body: some View {
        PaneHeaderCloseButton(
            pane: pane,
            isTab: (PaneHeaderCommands.controller(of: pane)?.surfaceTree.tabs(of: pane).count ?? 1) > 1,
            palette: palette)
    }
}

/// What a tab looks like.
struct PaneStackTabFace: View {
    final class Hover: ObservableObject {
        @Published var isHovered = false
    }

    @ObservedObject var pane: PaneView
    let axis: PaneLayout.Direction
    let cornerRadius: CGFloat
    let background: Color
    let isLight: Bool
    /// Filled: a bar of its own (the flat style, whose panes are no cards).
    /// Otherwise the card under it is the strip.
    var isFilled = false
    var hover = Hover()

    var body: some View {
        HoverReader(hover: hover) { isHovered in
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    if isFilled { shape.fill(strip) }
                    label(in: geo.size, isHovered: isHovered)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isHovered)
        }
    }

    /// The banner's title when it has one, else the pane's — the same name
    /// the pane sidebar gives it. Observing the pane keeps it live.
    var title: String { pane.displayLabel }

    private var strip: Color {
        let base = OSColor(background).blended(withFraction: isLight ? 0.06 : 0.35, of: .black) ?? OSColor(background)
        return Color(nsColor: base).opacity(isLight ? 0.85 : 0.82)
    }

    private var shape: UnevenRoundedRectangle {
        switch axis {
        case .horizontal:
            UnevenRoundedRectangle(
                cornerRadii: .init(topLeading: cornerRadius, bottomLeading: cornerRadius),
                style: .continuous)
        case .vertical:
            UnevenRoundedRectangle(
                cornerRadii: .init(topLeading: cornerRadius, topTrailing: cornerRadius),
                style: .continuous)
        }
    }

    @ViewBuilder
    private func label(in size: CGSize, isHovered: Bool) -> some View {
        let text = Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.2)
            .foregroundStyle(isLight
                             ? Color.black.opacity(isHovered ? 0.85 : 0.65)
                             : Color.white.opacity(isHovered ? 0.95 : 0.75))
            .lineLimit(1)
            .truncationMode(.middle)
        let frame = Self.titleFrame(in: size, axis: axis)
        switch axis {
        case .horizontal:
            // Reads top to bottom, as a book spine on a shelf does, centered
            // down the strip under its ✕; a title longer than that is cut in
            // the middle, keeping both ends of a path.
            text
                .frame(width: frame.height)
                .rotationEffect(.degrees(90))
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        case .vertical:
            text
                .frame(width: frame.width, height: frame.height, alignment: .leading)
                .offset(x: frame.minX, y: frame.minY)
        }
    }

    /// Clear space at a title's ends.
    private static let titleInset: CGFloat = 12

    /// Where the ✕ goes, from the strip's top left: centered in the square
    /// (a strip's thickness) at the top of a vertical blade or the right end
    /// of a horizontal strip.
    static func closeFrame(in size: CGSize, axis: PaneLayout.Direction) -> CGRect {
        let button = PaneHeaderMetrics.buttonSize
        let half = PaneLayout.Metrics.peek / 2
        let center = axis == .horizontal
            ? CGPoint(x: size.width / 2, y: half)
            : CGPoint(x: size.width - half, y: size.height / 2)
        return CGRect(x: center.x - button.width / 2, y: center.y - button.height / 2,
                      width: button.width, height: button.height)
    }

    /// The room a title has: the strip less its ✕'s square.
    static func titleFrame(in size: CGSize, axis: PaneLayout.Direction) -> CGRect {
        let close = PaneLayout.Metrics.peek
        switch axis {
        case .horizontal:
            return CGRect(x: 0, y: close, width: size.width, height: max(0, size.height - close - titleInset))
        case .vertical:
            return CGRect(x: titleInset, y: 0, width: max(0, size.width - close - titleInset), height: size.height)
        }
    }
}

/// Observes the tab's hover state (set by its AppKit view).
private struct HoverReader<Content: View>: View {
    @ObservedObject var hover: PaneStackTabFace.Hover
    @ViewBuilder let content: (Bool) -> Content

    var body: some View { content(hover.isHovered) }
}
