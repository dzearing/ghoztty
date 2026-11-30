import AppKit
import SwiftUI

/// SwiftUI leaf for a viewer pane inside the split tree. Every viewer pane
/// gets a chrome bar mounted by ViewerView itself as an NSHostingView, pinned
/// open in every mode. It reserves its space (the content view is inset below
/// it), so top-of-page content is never covered. Every pane — website,
/// rendered file, diff, or image — gets the same back/forward/reload/home
/// controls and an editable address field.
struct ViewerSplitLeaf: View {
    @ObservedObject var viewerView: ViewerView
    /// Whether the pane is a glass sheet (`macos-pane-glass`). Passed in, not
    /// read from the environment, so the leaf can be hosted on its own.
    var isOnGlass = false

    var body: some View {
        ViewerRepresentable(viewerView: viewerView)
            // A glass pane's sheet is the page's background too.
            .task(id: isOnGlass) { viewerView.isOnGlass = isOnGlass }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Viewer pane")
            // The same hover grab handle a terminal has: drag a viewer onto
            // the pane sidebar, into another split, or out to a new window
            // without entering rearrange mode.
            .overlay { ViewerGrabHandle(viewerView: viewerView) }
    }
}

/// Bridges the ViewerView (an NSView) into SwiftUI, through a
/// `ViewerLeafHost` rather than handing SwiftUI the pane itself — as a
/// terminal's `SurfaceScrollView` wraps its surface. SwiftUI re-adds the view
/// it was handed to its own host whenever it updates or rebuilds the leaf, so
/// a leaf in a grid hero mode had just replaced could take the pane out of
/// the hero.
private struct ViewerRepresentable: NSViewRepresentable {
    let viewerView: ViewerView

    func makeNSView(context: Context) -> ViewerLeafHost {
        ViewerLeafHost(viewerView: viewerView)
    }

    func updateNSView(_ host: ViewerLeafHost, context: Context) {
        host.adoptIfOrphaned()
    }

    /// Take the pane exactly as offered, however narrow.
    ///
    /// A viewer is a leaf in the split tree just like a terminal: the tree
    /// decides how wide the pane is and the leaf gets no vote. Left to itself
    /// SwiftUI sizes a hosted NSView from its Auto Layout minimum — which the
    /// nav bar, pinned leading-to-trailing inside the pane, floors at its own
    /// row of buttons — and then CENTERS the oversized view in the smaller
    /// frame it was given. Squeeze the pane below that floor and the viewer
    /// spills out both sides, painting over the pane next door and off the
    /// edge of the window.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ViewerLeafHost,
        context: Context
    ) -> CGSize? {
        // A concrete proposal is the pane's size and is taken verbatim. Nothing
        // else is: an unspecified or infinite dimension is SwiftUI asking what
        // we would LIKE to be, and the honest answer for a pane is "whatever
        // I'm given", so fall back to the size we already have.
        func resolve(_ proposed: CGFloat?, current: CGFloat) -> CGFloat {
            guard let proposed, proposed.isFinite else { return current }
            return proposed
        }
        return CGSize(
            width: resolve(proposal.width, current: nsView.frame.width),
            height: resolve(proposal.height, current: nsView.frame.height))
    }
}

/// A viewer pane's place in the split grid: the view SwiftUI hosts, holding
/// the `ViewerView` itself. The pane fills it, by frame.
///
/// A host takes the pane when it is made — a grid leaf being built is the
/// grid claiming the pane — and otherwise only takes back a pane that nothing
/// holds. Never while hero mode has it (`ViewerView.isInHero`): that is the
/// one owner a grid leaf must not take a pane from.
final class ViewerLeafHost: NSView {
    let viewerView: ViewerView

    init(viewerView: ViewerView) {
        self.viewerView = viewerView
        super.init(frame: .zero)
        viewerView.leafHost = self
        adopt()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Mount the pane here, unless hero mode holds it.
    func adopt() {
        guard !viewerView.isInHero, viewerView.superview !== self else { return }
        viewerView.leafHost = self
        viewerView.removeFromSuperview()
        // Frame-based, as in a hero slot: SwiftUI turned this off for a view
        // it hosted directly, and nothing here lays the pane out by constraint.
        viewerView.translatesAutoresizingMaskIntoConstraints = true
        viewerView.autoresizingMask = [.width, .height]
        viewerView.frame = bounds
        addSubview(viewerView)
    }

    /// Take back a pane that was left mounted nowhere.
    func adoptIfOrphaned() {
        if viewerView.superview == nil { adopt() }
    }

    override func layout() {
        super.layout()
        if viewerView.superview === self { viewerView.frame = bounds }
    }
}

/// Chrome bar for viewer panes: anchored flush to the pane top, stretched
/// full width. Uses Liquid Glass on macOS 26+ (translucent material fallback)
/// so it feels native. Hosted by ViewerView in an NSHostingView and pinned
/// open in every mode; the content view is inset below it, so the bar never
/// covers content. Every viewer mode gets the same interactive toolbar
/// (back/forward/reload/home + an editable address field): a markdown pane is
/// a page you can navigate away from and come home to, not a dead end.
struct WebChromeBar: View {
    @ObservedObject var viewerView: ViewerView

    /// How far the address field's rounded fill extends past its text on each
    /// side (horizontal, vertical).
    static let addressFieldPadding = NSSize(width: 10, height: 5)

    /// The part of the address field's `NSTextField` that is on screen, in
    /// `view`'s coordinates (the window's for nil). SwiftUI sizes the text
    /// field a little wider than the slot that clips it, so the field's own
    /// bounds overhang what is visible.
    static func addressTextFrame(_ field: NSView, in view: NSView?) -> NSRect {
        let frame = field.convert(field.bounds, to: view)
        guard let slot = field.superview else { return frame }
        return frame.intersection(slot.convert(slot.bounds, to: view))
    }

    /// The address field's visible shape — its text plus the padding the
    /// rounded fill is drawn around — in `view`'s coordinates (the window's
    /// for nil). A click anywhere in here is a click in the field
    /// (`ViewerView.retargetedAddressEvent`).
    static func addressFieldShape(_ field: NSView, in view: NSView?) -> NSRect {
        addressTextFrame(field, in: view).insetBy(
            dx: -addressFieldPadding.width, dy: -addressFieldPadding.height)
    }

    @State private var urlText: String = ""
    @FocusState private var urlFocused: Bool

    var body: some View {
        chrome
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .modifier(ChromeBarBackground())
    }

    /// One bar for every viewer mode: back/forward/reload/home + an
    /// editable, submittable address field. A file viewer is not a dead end —
    /// typing a URL into it navigates the pane to the web, and Home brings it
    /// back to the file it was opened with.
    private var chrome: some View {
        HStack(spacing: 4) {
            // Contents toggle, leading. Only in the compact TOC layout: a
            // wide pane shows the card in its gutter permanently, so there
            // is nothing to toggle.
            if viewerView.sidePanelLayout == .compact {
                Button(action: { viewerView.toggleSidePanel() }) {
                    Image(systemName: viewerView.isDiffMode
                        ? "sidebar.leading" : "list.bullet")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(viewerView.sidePanelOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .help(viewerView.sidePanelOpen
                    ? (viewerView.isDiffMode ? "Hide files" : "Hide contents")
                    : (viewerView.isDiffMode ? "Show files" : "Show contents"))
                .accessibilityLabel(viewerView.isDiffMode
                    ? "Changed files" : "Table of contents")
            }

            Button(action: { viewerView.goBack() }) {
                Image(systemName: "chevron.left")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .disabled(!viewerView.canGoBack)
            .help("Back")

            Button(action: { viewerView.goForward() }) {
                Image(systemName: "chevron.right")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .disabled(!viewerView.canGoForward)
            .help("Forward")

            Button(action: { viewerView.reloadPage() }) {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .help("Reload")

            Button(action: { viewerView.goHome() }) {
                Image(systemName: "house")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .help("Home — back to \(viewerView.homeLocation)")

            // Reveal in Finder, beside Home: both answer "where does this
            // pane's content live", and the pair stays a fixed group that the
            // address field's slack never separates. Trailing would have put
            // it next to feedback, whose presence is decided by something else
            // entirely (a worktree), so the end of the row would reshuffle as
            // the two came and went independently.
            //
            // Present only while the pane shows a local file. A website or a
            // diff has no single file to reveal, and a button that could do
            // nothing would be a lie — the rule the feedback button follows.
            // `fileURL` is derived from the pane's CURRENT mode, so this
            // follows the address bar, link clicks, and Back/Forward rather
            // than where the pane was opened.
            //
            // Same symbol and wording as the "Reveal in Finder" item on a file
            // link's right-click menu, and the same code path
            // (`BannerLinkOpener.revealInFinder`), so the two cannot drift.
            if let file = viewerView.fileURL {
                Button(action: { viewerView.revealFileInFinder() }) {
                    Image(systemName: "folder")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("Reveal in Finder — \(file.path)")
                .accessibilityLabel("Reveal in Finder")
            }

            // Diff controls, in the same 24pt squares as the rest of the bar.
            // They live HERE rather than in a second toolbar because this bar
            // is always open anyway, so a separate strip would be a second
            // permanent row of chrome buying nothing. The bar is a single
            // flexible row, so a narrow pane just gives the address field less
            // width.
            if viewerView.isDiffMode {
                Divider().frame(height: 16).padding(.horizontal, 2)

                Button(action: { viewerView.goToPreviousChange() }) {
                    Image(systemName: "chevron.up")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("Previous change")
                .accessibilityLabel("Previous change")

                Button(action: { viewerView.goToNextChange() }) {
                    Image(systemName: "chevron.down")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("Next change")
                .accessibilityLabel("Next change")

                Button(action: { viewerView.toggleDiffViewStyle() }) {
                    Image(systemName: viewerView.diffViewStyle == .split
                        ? "rectangle.split.2x1" : "list.bullet.rectangle")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(viewerView.diffViewStyle == .split
                    ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .help(viewerView.diffViewStyle == .split
                    ? "Side-by-side — switch to unified"
                    : "Unified — switch to side-by-side")
                .accessibilityLabel("Diff layout")

                Divider().frame(height: 16).padding(.horizontal, 2)
            }

            TextField("Enter URL", text: $urlText)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($urlFocused)
                .onSubmit {
                    viewerView.navigate(to: urlText)
                    urlFocused = false
                }
                .padding(.horizontal, Self.addressFieldPadding.width)
                .padding(.vertical, Self.addressFieldPadding.height)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                .padding(.leading, 4)

            // Feedback, trailing. Present only when the pane's content
            // resolves to a git worktree — with nowhere to file a report, the
            // button would be a lie.
            //
            // Icon only, in the same 24pt square as every other control in
            // this bar: a text label here read as a heading rather than a
            // button and broke the row's rhythm. The destination is not lost —
            // it is on the tooltip, and spelled out in the composer's footer
            // once the toolbar is open, which is when it actually matters.
            if let worktree = viewerView.worktree {
                Button(action: { viewerView.toggleFeedback() }) {
                    Image(systemName: "exclamationmark.bubble")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(
                    viewerView.feedbackOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .help("Send feedback to \(worktree.path)")
                .accessibilityLabel("Send feedback to \(worktree.name)")
                .padding(.leading, 4)
            }
        }
        .onAppear {
            urlText = viewerView.currentURL
            // A pane opened blank by "Open Browser Pane" asks for the caret
            // before this bar exists, so the request is also honored here.
            if viewerView.addressFocusRequest > 0 { urlFocused = true }
        }
        .onChange(of: viewerView.currentURL) { newValue in
            // Never overwrite an address the user is part-way through typing.
            if !urlFocused { urlText = newValue }
        }
        .onChange(of: viewerView.addressFocusRequest) { _ in urlFocused = true }
        .onChange(of: viewerView.addressRevertRequest) { _ in
            // Escape: the abandoned edit goes away and the field shows where
            // the pane actually is again (ViewerView.cancelAddressEditing has
            // already moved focus to the page).
            urlFocused = false
            urlText = viewerView.currentURL
        }
        .onChange(of: urlFocused) { focused in
            // Select-all-on-focus is handled AppKit-side, where the click
            // that granted focus can be followed to its mouse-up.
            viewerView.addressFieldFocusChanged(focused)
        }
    }

}

/// Liquid Glass on macOS 26+, translucent material bar otherwise, with a
/// hairline bottom edge in both cases. Shared by the nav bar and the feedback
/// composer that slides in beneath it, so the two read as one stack of chrome.
struct ChromeBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: .rect)
            } else {
                content.background(.ultraThinMaterial)
            }
        }
        .overlay(alignment: .bottom) {
            Divider().opacity(0.6)
        }
    }
}
