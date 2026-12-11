import AppKit
import Combine
import GhosttyKit
import SwiftUI

/// A single leaf pane in a window's split tree: either a terminal surface or
/// a non-terminal viewer (markdown/text/website). This is the ViewType stored
/// in `SplitTree<PaneView>`.
///
/// IMPORTANT: PaneView is never installed in the NSView hierarchy. SwiftUI
/// mounts the *content* view directly (the SurfaceView via SurfaceWrapper, or
/// the ViewerView via its representable). PaneView subclasses NSView only to
/// satisfy SplitTree's ViewType constraint; geometry queries (`bounds`)
/// forward to the mounted content view so split resize math stays correct.
final class PaneView: NSView, Codable, Identifiable, ObservableObject {
    enum Content {
        case terminal(Ghostty.SurfaceView)
        case viewer(ViewerView)
    }

    let content: Content

    /// Stable identity. For terminal panes this mirrors the surface's UUID so
    /// lookups keyed by a surface id (focus restore, undo) keep working.
    let id: UUID

    // Published mirrors of content state. These exist so per-leaf keypath
    // subscriptions (SplitTree.valuesPublisher aggregation of bell/activity,
    // window title tracking) work uniformly across pane kinds.
    @Published private(set) var title: String = ""
    /// Whether this is its window's focused pane (`BaseTerminalController
    /// .publishedFocusedPane`), for the elevated style's focus glow.
    @Published var isFocusedPane: Bool = false
    @Published private(set) var bell: Bool = false
    @Published private(set) var activityState: Ghostty.ActivityState = .idle
    /// The terminal is showing a progress report (OSC 9;4) — what draws the
    /// light circling its border (`SurfaceBusyBorder`) or its progress bar.
    @Published private(set) var isShowingProgress: Bool = false
    @Published private(set) var paneBanner: String?
    /// The banner is shown under the header (`SurfaceView.paneBannerShown`).
    @Published private(set) var paneBannerShown: Bool = false
    /// The banner changed while hidden: the dot on ⓘ and on the pane's tab.
    @Published private(set) var paneBannerUnseen: Bool = false
    /// The terminal's working directory (nil for a viewer).
    @Published private(set) var pwd: String?

    /// Working, as far as anything that shows it is concerned: its activity
    /// state says busy (the agent hooks), or it is showing a progress report
    /// (the program itself — Claude Code reports progress while it works,
    /// and that is what animates the pane's border). The sidebar's busy
    /// shimmer and sheen follow this, so an icon animates whenever its pane's
    /// border does.
    var isWorking: Bool { activityState == .busy || isShowingProgress }

    var surfaceView: Ghostty.SurfaceView? {
        if case .terminal(let view) = content { return view }
        return nil
    }

    var viewerView: ViewerView? {
        if case .viewer(let view) = content { return view }
        return nil
    }

    /// This pane's latest close, while its release is pending
    /// (`ClosedPaneRelease`): an undone close that is closed again starts
    /// a new undo window, which a release scheduled by the first must not cut
    /// short.
    var pendingRelease: UUID?

    /// The NSView that is actually mounted in the window for this pane.
    var contentView: NSView {
        switch content {
        case .terminal(let view): return view
        case .viewer(let view): return view
        }
    }

    /// The libghostty surface backing this pane, if it is a terminal.
    var surface: ghostty_surface_t? { surfaceView?.surface }

    /// Viewers never require close confirmation (nothing is running).
    var needsConfirmQuit: Bool { surfaceView?.needsConfirmQuit ?? false }

    /// Viewers have no child process; treat them as never-exited.
    var processExited: Bool { surfaceView?.processExited ?? false }

    /// Viewers have no `confirm-close-surface` setting to honor.
    var confirmCloseEnabled: Bool { surfaceView?.confirmCloseEnabled ?? false }

    /// The facts `SessionDisconnectPolicy` needs about this pane.
    var disconnectFacts: SessionDisconnectPolicy.PaneFacts {
        .init(
            hasSurface: surfaceView != nil,
            processExited: processExited,
            confirmCloseEnabled: confirmCloseEnabled)
    }

    /// What the pane is called in one line — a sidebar row, a stacked
    /// strip: its banner's title, else its own (`PaneSidebarText.label`).
    var displayLabel: String {
        PaneSidebarText.label(
            title: title,
            pwd: pwd,
            kind: surfaceView != nil ? "Terminal" : "Viewer",
            banner: paneBanner,
            userTitle: surfaceView?.isTitleUserSet == true ? title : nil)
    }

    /// The view that fills the whole pane as drawn (`PaneFootprint`). The
    /// content view is smaller: a banner and the rearrange header sit above
    /// it, in the pane.
    fileprivate weak var footprint: NSView?

    /// What to measure for where the pane is on screen.
    var footprintView: NSView {
        if let footprint, footprint.window != nil { return footprint }
        return contentView
    }

    /// Forward geometry to the mounted content view (see class doc).
    override var bounds: NSRect {
        get { contentView.bounds }
        set {}
    }

    /// Forward to the mounted content view's window; PaneView itself is
    /// never installed in a window.
    override var window: NSWindow? { contentView.window }

    init(_ content: Content) {
        self.content = content
        switch content {
        case .terminal(let view): self.id = view.id
        case .viewer: self.id = UUID()
        }
        super.init(frame: .zero)

        switch content {
        case .terminal(let view):
            view.$title.assign(to: &$title)
            view.$bell.assign(to: &$bell)
            view.$activityState.assign(to: &$activityState)
            view.$progressReport
                .map { $0.map { $0.state != .remove } ?? false }
                .removeDuplicates()
                .assign(to: &$isShowingProgress)
            view.$paneBanner.assign(to: &$paneBanner)
            view.$paneBannerShown.assign(to: &$paneBannerShown)
            view.$paneBannerUnseen.assign(to: &$paneBannerUnseen)
            view.$pwd.assign(to: &$pwd)
        case .viewer(let view):
            view.$title.assign(to: &$title)
        }
    }

    convenience init(surface: Ghostty.SurfaceView) {
        self.init(.terminal(surface))
    }

    convenience init(viewer: ViewerView) {
        self.init(.viewer(viewer))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    /// Whether the mounted content view is the window's first responder.
    /// (The NSView extension `isFirstResponder` on PaneView itself is always
    /// false since PaneView is never in a window.)
    var contentIsFirstResponder: Bool { contentView.isFirstResponder }

    /// The window's first responder is this pane's content or inside it (a
    /// viewer's web view, its address field): the pane really has the caret,
    /// rather than being remembered as the window's focused terminal while
    /// the caret is somewhere else.
    var holdsKeyboardFocus: Bool {
        guard let responder = contentView.window?.firstResponder as? NSView else { return false }
        return responder === contentView || responder.isDescendant(of: contentView)
    }

    /// Forward focus change notifications to terminal content. No-op for
    /// viewers (WKWebView manages its own focus ring).
    func focusDidChange(_ focused: Bool) {
        surfaceView?.focusDidChange(focused)
    }

    override func flagsChanged(with event: NSEvent) {
        surfaceView?.flagsChanged(with: event)
    }

    /// Triggers a brief highlight animation on terminal content.
    func highlight() {
        surfaceView?.highlight()
    }

    /// Forward the session close-on-free intent to terminal content
    /// (session persistence: close kills the agent session). Viewer content
    /// uses it as its detach signal: going quiet (pause media, tear down
    /// chrome) when leaving the tree, reviving on undo re-adoption.
    func setSessionCloseIntent(_ intent: Bool) {
        surfaceView?.setSessionCloseIntent(intent)
        viewerView?.setDetached(intent)
    }

    /// Pin this pane's agent session to DETACH-on-free: the user answered
    /// **Disconnect** to a close, so the remote process must keep running.
    /// Terminal content only — a viewer has no session, and it still detaches
    /// through `setSessionCloseIntent` like any other close.
    func pinSessionDetachOnFree() {
        surfaceView?.pinSessionDetachOnFree()
    }

    /// Release the Disconnect pin — the pane is live again (undo of a close,
    /// or adoption into another window), so a later close closes normally.
    func clearSessionDetachPin() {
        surfaceView?.clearSessionDetachPin()
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case kind
        case terminal
        case viewer
        /// The pane's IPC target name (`+split --name`). Optional/additive.
        case name
    }

    /// The IPC target name this pane had when its window was saved (AppKit
    /// restoration): registered again once the restored window exists
    /// (`TerminalWindowRestoration`), so the pane stays addressable by it.
    private(set) var restoredName: String?

    private enum Kind: String, Codable {
        case terminal
        case viewer
    }

    convenience init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let kind = try container.decodeIfPresent(Kind.self, forKey: .kind) {
            switch kind {
            case .terminal:
                self.init(.terminal(try container.decode(Ghostty.SurfaceView.self, forKey: .terminal)))
            case .viewer:
                self.init(.viewer(try container.decode(ViewerView.self, forKey: .viewer)))
            }
        } else {
            // Legacy saved state: the leaf payload is a bare SurfaceView
            // (pwd/uuid/title keys at this level) from before viewer panes.
            self.init(.terminal(try Ghostty.SurfaceView(from: decoder)))
        }
        restoredName = try container.decodeIfPresent(String.self, forKey: .name)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Window state is only ever encoded on the main thread.
        let name: String? = MainActor.assumeIsolated {
            guard let ipc = (NSApp.delegate as? AppDelegate)?.ipcServer else { return nil }
            if let surface = surfaceView { return ipc.registeredPaneName(forSurface: surface) }
            return ipc.registeredPaneName(forViewerPane: self)
        }
        try container.encodeIfPresent(name, forKey: .name)
        switch content {
        case .terminal(let view):
            try container.encode(Kind.terminal, forKey: .kind)
            try container.encode(view, forKey: .terminal)
        case .viewer(let view):
            try container.encode(Kind.viewer, forKey: .kind)
            try container.encode(view, forKey: .viewer)
        }
    }
}

/// Behind a pane's leaf, the size of everything the pane draws, for what has
/// to measure it (`PaneView.footprintView`). Only a measure: it takes no hits.
struct PaneFootprint: NSViewRepresentable {
    let pane: PaneView

    private final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        Marker()
    }

    func updateNSView(_ view: NSView, context: Context) {
        pane.footprint = view
    }
}
