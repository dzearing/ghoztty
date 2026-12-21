import AppKit
import SwiftUI

/// The header every pane wears with `macos-pane-header` (the default): the
/// pane's title on the left and, on the right, the banner toggle (ⓘ, only
/// when the pane has a banner), a ⋯ menu of pane commands, maximize/restore
/// (hero mode) and ✕. With two or more tabs the title becomes a tab strip (`PaneHeaderTabStrip`).
///
/// It takes real layout space at the top of the pane, above the content, so
/// turning the setting on or off resizes every terminal once. It is the
/// pane's drag handle (the hover grab handle stands down while it shows) and
/// the double-click target that minimizes the pane into a blade.
///
/// Settled in the approved mock (`temp/mocks/pane-header`); see
/// docs/reference/pane-header.md.
enum PaneHeaderMetrics {
    /// The header's height. The hidden stashed-pane slots reserve the same,
    /// or a restored pane would reflow.
    static let height: CGFloat = 30
    /// A tab is as wide as its content up to this.
    static let tabMaxWidth: CGFloat = 200
    /// The icon buttons on the right.
    static let buttonSize = CGSize(width: 24, height: 22)
    /// A drop slot opening and moving, and the tabs sliding aside for it.
    static let slide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2)
}

/// The header's colors, for a dark or a light theme.
struct PaneHeaderPalette {
    let isLight: Bool

    private var ink: Color { isLight ? .black : .white }

    /// The band behind the header: a little brighter on the focused pane.
    func fill(focused: Bool) -> Color {
        isLight ? ink.opacity(focused ? 0.05 : 0.03) : ink.opacity(focused ? 0.075 : 0.045)
    }
    var hairline: Color { ink.opacity(isLight ? 0.07 : 0.08) }
    var label: Color { isLight ? Color(white: 0.11) : Color(white: 0.925) }
    var secondary: Color { isLight ? Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.66)
                                   : Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.6) }
    var tertiary: Color { isLight ? Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.38)
                                  : Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.34) }
    var hover: Color { ink.opacity(isLight ? 0.06 : 0.08) }
    var press: Color { ink.opacity(isLight ? 0.10 : 0.14) }
    /// The changed-since-seen dot.
    static let dot = Color(red: 230 / 255, green: 195 / 255, blue: 116 / 255)
    /// The drop slot's accent.
    static let accent = Color(red: 106 / 255, green: 140 / 255, blue: 1)
}

/// What a header says about one pane: its title and the dim part after it.
enum PaneHeaderText {
    /// The pane's title: the name the strip and sidebar give it
    /// (`PaneView.displayLabel` — the user's name, else the banner's title,
    /// else the terminal's or page's own title).
    static func title(_ pane: PaneView) -> String {
        if let viewer = pane.viewerView, viewer.isLivePage, let page = viewer.pageTitle {
            return page
        }
        return pane.displayLabel
    }

    /// The dim second part: a terminal's directory (`~` for home), a viewer's
    /// host or file name. Nil when there is none, or it only repeats the title.
    static func secondary(_ pane: PaneView, title: String) -> String? {
        let text: String?
        if let viewer = pane.viewerView {
            text = viewerSecondary(viewer)
        } else {
            text = pane.pwd.map(abbreviatingHome)
        }
        guard let text, !text.isEmpty, text != title else { return nil }
        return text
    }

    static func viewerSecondary(_ viewer: ViewerView) -> String? {
        switch viewer.mode {
        case .web(let url):
            guard let host = url.host, !host.isEmpty else { return url.absoluteString }
            return url.port.map { "\(host):\($0)" } ?? host
        case .diff:
            return nil
        case .html(let url):
            // A page names itself; its file is the dim part. Untitled, the
            // file is the title and its folder the dim part.
            return viewer.pageTitle != nil ? url.lastPathComponent
                : abbreviatingHome(url.deletingLastPathComponent().path)
        case .markdown(let url), .code(let url), .image(let url):
            return abbreviatingHome(url.deletingLastPathComponent().path)
        }
    }

    static func abbreviatingHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

private struct PaneHeaderInHeroKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// This header is the hero pane's: its maximize button restores, and it
    /// is no drag handle (there is no layout on screen to drag in).
    var paneHeaderInHero: Bool {
        get { self[PaneHeaderInHeroKey.self] }
        set { self[PaneHeaderInHeroKey.self] = newValue }
    }
}

/// The header itself. `pane` is the tab on show; `tabs` is every tab of the
/// pane in order (just `pane` for an untabbed one).
struct PaneHeaderBar: View {
    @ObservedObject var pane: PaneView
    let tabs: [PaneView]
    let isFocused: Bool
    let isLight: Bool

    @State private var isDragging = false
    @State private var isHovering = false
    @Environment(\.paneHeaderInHero) private var inHero

    private var palette: PaneHeaderPalette { .init(isLight: isLight) }

    var body: some View {
        ZStack {
            // The whole band is the drag handle and the click/double-click
            // target; the tabs and buttons sit over it and take their own.
            PaneDragSource(
                pane: pane,
                isDragging: $isDragging,
                isHovering: $isHovering,
                onClick: { event in PaneHeaderCommands.headerClicked(pane, event: event) },
                menuProvider: { PaneHeaderCommands.menu(for: pane, tabs: tabs) },
                canDrag: !inHero)
                .contentShape(Rectangle())

            HStack(spacing: 2) {
                PaneHeaderTabStrip(active: pane, tabs: tabs, palette: palette)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PaneHeaderActions(pane: pane, tabs: tabs, palette: palette)
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)
        }
        .frame(height: PaneHeaderMetrics.height)
        .frame(maxWidth: .infinity)
        .background(PaneHeaderMarker(role: .band(place: pane.id)))
        .background(palette.fill(focused: isFocused))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pane header: \(PaneHeaderText.title(pane))")
    }
}

/// The right end of the header: ⓘ (when the pane has a banner), ⋯,
/// maximize/restore and ✕.
struct PaneHeaderActions: View {
    @ObservedObject var pane: PaneView
    let tabs: [PaneView]
    let palette: PaneHeaderPalette
    @Environment(\.paneHeaderInHero) private var inHero

    var body: some View {
        HStack(spacing: 1) {
            if let surface = pane.surfaceView, pane.paneBanner != nil {
                PaneHeaderBannerButton(surfaceView: surface, palette: palette)
            } else if tabs.count > 1 {
                // Tabbed: the button's place is kept, so switching to a tab
                // without a banner moves nothing.
                Color.clear.frame(width: PaneHeaderMetrics.buttonSize.width,
                                  height: PaneHeaderMetrics.buttonSize.height)
            }
            PaneHeaderMenuButton(pane: pane, tabs: tabs, palette: palette)
            // Hero mode, by the entry point the ⋯ menu and keybind use.
            PaneHeaderIconButton(
                symbol: inHero ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                size: 10.5, weight: .semibold,
                help: inHero ? "Restore" : "Maximize",
                palette: palette,
                isMirrored: true
            ) {
                PaneHeaderCommands.toggleMaximized(pane)
            }
            .accessibilityLabel(inHero ? "Restore Pane" : "Maximize Pane")
            PaneHeaderCloseButton(pane: pane, isTab: tabs.count > 1, palette: palette)
        }
    }
}

/// ✕: closes the pane (the tab on show, with tabs). The header's, and a
/// minimized pane's strip's (`PaneStackTabClose`).
struct PaneHeaderCloseButton: View {
    let pane: PaneView
    let isTab: Bool
    let palette: PaneHeaderPalette

    var body: some View {
        PaneHeaderIconButton(
            symbol: "xmark", size: 11, weight: .semibold,
            help: isTab ? "Close Tab" : "Close Pane",
            palette: palette
        ) {
            PaneHeaderCommands.close(pane)
        }
        .accessibilityLabel(isTab ? "Close Tab" : "Close Pane")
    }
}

/// ⓘ: shows or hides the pane's banner. A dot on it means the banner
/// changed since it was last shown.
struct PaneHeaderBannerButton: View {
    @ObservedObject var surfaceView: Ghostty.SurfaceView
    let palette: PaneHeaderPalette

    var body: some View {
        PaneHeaderIconButton(
            symbol: "info.circle", size: 13, weight: .regular,
            help: surfaceView.paneBannerShown ? "Hide Banner" : "Show Banner",
            palette: palette,
            isOn: surfaceView.paneBannerShown
        ) {
            PaneHeaderCommands.toggleBanner(surfaceView)
        }
        .overlay(alignment: .topTrailing) {
            if surfaceView.paneBannerUnseen && !surfaceView.paneBannerShown {
                Circle().fill(PaneHeaderPalette.dot)
                    .frame(width: 5, height: 5)
                    .offset(x: -4, y: 3)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(surfaceView.paneBannerShown ? "Hide Banner" : "Show Banner")
    }
}

/// ⋯: the pane's commands, as a native menu under the button.
struct PaneHeaderMenuButton: View {
    let pane: PaneView
    let tabs: [PaneView]
    let palette: PaneHeaderPalette

    @State private var anchor = PaneHeaderMenuAnchor.Ref()

    var body: some View {
        PaneHeaderIconButton(symbol: "ellipsis", size: 13, weight: .semibold, help: "More", palette: palette) {
            let menu = PaneHeaderCommands.menu(for: pane, tabs: tabs)
            guard let view = anchor.view else { return }
            // Its top-left at the button's bottom-left, 4pt under it.
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
        }
        .background(PaneHeaderMenuAnchor(ref: anchor))
        .accessibilityLabel("More")
    }
}

/// The AppKit view under the ⋯ button, which the menu pops up from.
struct PaneHeaderMenuAnchor: NSViewRepresentable {
    final class Ref {
        weak var view: NSView?
    }
    let ref: Ref

    private final class Anchor: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Anchor()
        ref.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        ref.view = view
    }
}

/// A header button: a glyph in a 24×22 rounded square that lights on hover.
struct PaneHeaderIconButton: View {
    let symbol: String
    var size: CGFloat = 13
    var weight: Font.Weight = .regular
    let help: String
    let palette: PaneHeaderPalette
    var isOn: Bool = false
    /// Flip the glyph left to right.
    var isMirrored: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(isHovering || isOn ? palette.label : palette.secondary)
                .scaleEffect(x: isMirrored ? -1 : 1)
                .frame(width: PaneHeaderMetrics.buttonSize.width, height: PaneHeaderMetrics.buttonSize.height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isOn ? palette.press : isHovering ? palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

/// The pane's kind, as a 14pt glyph: the sidebar's icon set
/// (`PaneSidebarIcon`), or a website's own favicon once it has one.
struct PaneHeaderKindIcon: View {
    @ObservedObject var pane: PaneView
    let color: Color

    var body: some View {
        if let viewer = pane.viewerView {
            PaneHeaderViewerIcon(pane: pane, viewer: viewer, color: color)
        } else {
            PaneSidebarIcon(pane: pane, color: color, size: 14)
        }
    }
}

private struct PaneHeaderViewerIcon: View {
    let pane: PaneView
    @ObservedObject var viewer: ViewerView
    let color: Color

    var body: some View {
        if viewer.isLivePage, let favicon = viewer.favicon {
            Image(nsImage: favicon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 14, height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            PaneSidebarIcon(pane: pane, color: color, size: 14)
        }
    }
}

/// The left of the header. One tab reads as a title — the kind's glyph, the
/// title and the dim directory or host — not as a strip of one tab.
struct PaneHeaderTabStrip: View {
    @ObservedObject var active: PaneView
    let tabs: [PaneView]
    let palette: PaneHeaderPalette

    /// A pane drag over this header opens a slot among the tabs.
    @ObservedObject private var feedback = PaneDragSession.shared.dropFeedback

    private enum Item: Identifiable {
        case tab(PaneView)
        case slot(PaneView)

        var id: String {
            switch self {
            case .tab(let pane): pane.id.uuidString
            // ONE slot per header for the whole drag: it moves among the
            // tabs rather than a new one opening at each position.
            case .slot: "slot"
            }
        }
    }

    private func items(_ drop: PaneHeaderDropState?) -> [Item] {
        var items = tabs.map(Item.tab)
        if let drop { items.insert(.slot(drop.dragged), at: Swift.min(drop.index, items.count)) }
        return items
    }

    var body: some View {
        let drop = PaneHeaderDropState.current(place: active.id, feedback: feedback)
        if tabs.count > 1 || drop != nil {
            // A place of one pane with a slot open shows its pane as the tab
            // it will be, beside the slot.
            PaneHeaderTabLayout {
                ForEach(items(drop)) { item in
                    switch item {
                    case .tab(let tab):
                        PaneHeaderTab(pane: tab, isActive: tab === active, tabs: tabs, palette: palette)
                            .background(PaneHeaderMarker(role: .tab(place: active.id, id: tab.id)))
                    case .slot(let dragged):
                        PaneHeaderOpeningSlot(pane: dragged, palette: palette)
                            .background(PaneHeaderMarker(role: .slot(place: active.id)))
                    }
                }
            }
            // The other tabs slide aside as the slot moves.
            .animation(PaneHeaderMetrics.slide, value: drop?.index)
        } else {
            // The strings are read HERE, in the observing view's body: a row
            // handed only the pane compares equal after the page retitles,
            // and SwiftUI would skip redrawing it.
            PaneHeaderObserving(pane: active) {
                let title = PaneHeaderText.title(active)
                PaneHeaderTitleRow(
                    pane: active, title: title,
                    secondary: PaneHeaderText.secondary(active, title: title),
                    palette: palette)
            }
            .background(PaneHeaderMarker(role: .tab(place: active.id, id: active.id)))
            // Clicks fall through to the header's drag source.
            .allowsHitTesting(false)
        }
    }
}

/// The slot, opening from nothing to its width as it appears.
private struct PaneHeaderOpeningSlot: View {
    let pane: PaneView
    let palette: PaneHeaderPalette
    @State private var isOpen = false

    var body: some View {
        PaneHeaderTabSlot(pane: pane, palette: palette)
            .frame(width: isOpen ? nil : 0)
            .opacity(isOpen ? 1 : 0)
            .clipped()
            .onAppear {
                withAnimation(PaneHeaderMetrics.slide) { isOpen = true }
            }
    }
}

/// The tabs of a place, left to right: each as wide as its content up to
/// `PaneHeaderMetrics.tabMaxWidth`, all shrinking in proportion to their
/// width when the strip is too narrow (as CSS `flex-shrink` does). A tab's
/// width never depends on which tab is on show, so a switch moves nothing.
struct PaneHeaderTabLayout: Layout {
    static let spacing: CGFloat = 2

    /// Each tab's width for tabs that would like `ideal` in `available`.
    static func widths(ideal: [CGFloat], available: CGFloat?) -> [CGFloat] {
        let capped = ideal.map { Swift.min($0, PaneHeaderMetrics.tabMaxWidth) }
        guard let available, !capped.isEmpty else { return capped }
        let room = Swift.max(0, available - spacing * CGFloat(capped.count - 1))
        let total = capped.reduce(0, +)
        guard total > room, total > 0 else { return capped }
        return capped.map { $0 * room / total }
    }

    /// Each tab's frame, from the strip's leading edge.
    static func frames(ideal: [CGFloat], available: CGFloat?) -> [ClosedRange<CGFloat>] {
        var x: CGFloat = 0
        return widths(ideal: ideal, available: available).map { w in
            defer { x += w + spacing }
            return x...(x + w)
        }
    }

    private func ideal(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = Self.widths(ideal: ideal(subviews), available: proposal.width)
        let total = widths.reduce(0, +) + Self.spacing * CGFloat(Swift.max(0, widths.count - 1))
        return CGSize(width: total, height: proposal.height ?? PaneHeaderMetrics.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(ideal: ideal(subviews), available: bounds.width)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.lowerBound, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.upperBound - frame.lowerBound, height: bounds.height))
        }
    }
}

/// One tab: glyph, title, the banner-changed dot and ✕ — the dot and ✕
/// always holding their room, so nothing moves when either shows. The
/// active tab is drawn pressed, in the label color; same weight, same size.
struct PaneHeaderTab: View {
    @ObservedObject var pane: PaneView
    let isActive: Bool
    let tabs: [PaneView]
    let palette: PaneHeaderPalette

    @State private var isHovering = false
    @State private var isDragging = false
    @Environment(\.paneHeaderInHero) private var inHero

    var body: some View {
        PaneHeaderObserving(pane: pane) {
            let title = PaneHeaderText.title(pane)
            HStack(spacing: 6) {
                PaneHeaderKindIcon(pane: pane, color: isActive ? palette.label : palette.secondary)
                    .allowsHitTesting(false)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(-1)
                    .allowsHitTesting(false)
                Circle()
                    .fill(PaneHeaderPalette.dot)
                    .frame(width: 6, height: 6)
                    .opacity(pane.paneBannerUnseen && !isActive ? 1 : 0)
                    .help("Banner changed")
                    .allowsHitTesting(false)
                PaneHeaderTabClose(palette: palette) { PaneHeaderCommands.close(pane) }
                    .opacity(isActive || isHovering ? 1 : 0)
                    .allowsHitTesting(isActive || isHovering)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(maxHeight: .infinity)
            .foregroundStyle(isActive ? palette.label : palette.secondary)
            .background {
                // The tab is a drag handle of its own (it drags THIS pane)
                // and its click target: it goes on show, with the caret.
                PaneDragSource(
                    pane: pane,
                    isDragging: $isDragging,
                    isHovering: $isHovering,
                    onClick: { event in PaneHeaderCommands.tabClicked(pane, event: event) },
                    menuProvider: { PaneHeaderCommands.menu(for: pane, tabs: tabs) },
                    canDrag: !inHero)
            }
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? palette.press : isHovering ? palette.hover : .clear)
                    .allowsHitTesting(false)
            }
            .padding(.vertical, 4)
            // Dragged, it stays behind dimmed until the drop.
            .opacity(isDragging ? 0.35 : 1)
            .help(title)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        }
    }
}

/// A tab's ✕ (16pt, at its trailing edge).
private struct PaneHeaderTabClose: View {
    let palette: PaneHeaderPalette
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(isHovering ? palette.label : palette.tertiary)
                .frame(width: 16, height: 16)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isHovering ? palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Close Tab")
    }
}

/// Redraws `content` when the pane — or, for a viewer, its page (title,
/// icon, mode) — changes.
struct PaneHeaderObserving<Content: View>: View {
    @ObservedObject var pane: PaneView
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let viewer = pane.viewerView {
            ViewerObserving(viewer: viewer, content: content)
        } else {
            content()
        }
    }

    private struct ViewerObserving: View {
        @ObservedObject var viewer: ViewerView
        let content: () -> Content
        var body: some View { content() }
    }
}

/// A single pane's title: glyph, title, dim directory or host.
struct PaneHeaderTitleRow: View {
    let pane: PaneView
    let title: String
    let secondary: String?
    let palette: PaneHeaderPalette

    var body: some View {
        HStack(spacing: 6) {
            PaneHeaderKindIcon(pane: pane, color: palette.secondary)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.label)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let secondary {
                Text(secondary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.leading, 4)
        .help(title)
    }
}
