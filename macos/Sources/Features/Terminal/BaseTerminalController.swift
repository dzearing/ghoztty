import Cocoa
import SwiftUI
import Combine
import GhosttyKit

/// A base class for windows that can contain Ghostty windows. This base class implements
/// the bare minimum functionality that every terminal window in Ghostty should implement.
///
/// Usage: Specify this as the base class of your window controller for the window that contains
/// a terminal. The window controller must also be the window delegate OR the window delegate
/// functions on this base class must be called by your own custom delegate. For the terminal
/// view the TerminalView SwiftUI view must be used and this class is the view model and
/// delegate.
///
/// Special considerations to implement:
///
///   - Fullscreen: you must manually listen for the right notification and implement the
///   callback that calls toggleFullscreen on this base class.
///
/// Notably, things this class does NOT implement (not exhaustive):
///
///   - Tabbing, because there are many ways to get tabbed behavior in macOS and we
///   don't want to be opinionated about it.
///   - Window restoration or save state
///   - Window visual styles (such as titlebar colors)
///
/// The primary idea of all the behaviors we don't implement here are that subclasses may not
/// want these behaviors.
class BaseTerminalController: NSWindowController,
                              NSWindowDelegate,
                              TerminalViewDelegate,
                              TerminalViewModel,
                              ClipboardConfirmationViewDelegate,
                              FullscreenDelegate {
    /// The app instance that this terminal view will represent.
    let ghostty: Ghostty.App

    /// The currently focused surface.
    var focusedSurface: Ghostty.SurfaceView? {
        didSet {
            syncFocusToSurfaceTree()
            publishFocusedPane()
        }
    }

    /// `focusedPane`, published, for views that show which pane has focus
    /// (the pane sidebar's selection). `focusedPane` itself is derived — from
    /// `focusedSurface` for a terminal and from the window's first responder
    /// for a viewer — so neither change reached an observing view, and the
    /// highlight stayed on the old row. Kept current by `publishFocusedPane`.
    @Published private(set) var publishedFocusedPane: PaneView?

    /// Watches the window's first responder: a viewer pane taking or giving
    /// up focus changes nothing else the controller hears about.
    private var firstResponderObservation: NSKeyValueObservation?

    /// Re-derive `focusedPane` and publish it if it moved.
    func publishFocusedPane() {
        let pane = focusedPane
        // The caret MOVED to a tab behind another (the CLI, the sidebar, a
        // link): it comes on show, or the user would type into a pane they
        // cannot see. Not when the tree changed under the focused pane — a
        // tab dropped on it hides it, and its caret is on its way to the
        // new one; bringing it back fought the drop.
        if let pane, pane !== publishedFocusedPane, pane.holdsKeyboardFocus, surfaceTree.isInactiveTab(pane) {
            activateTab(pane)
            return
        }
        if pane !== publishedFocusedPane {
            publishedFocusedPane?.isFocusedPane = false
            pane?.isFocusedPane = true
            publishedFocusedPane = pane
        }
        // A stacked row shows the pane that has focus (see `PaneLayout`) —
        // the pane that really HAS the caret. `focusedPane` falls back to the
        // last focused terminal while the caret is elsewhere (a viewer that
        // gave it up, the window itself after a re-parent), and that
        // terminal may have been minimized since: reading it as focused
        // again brought its strip back out.
        // Not in hero mode, where no row is on show: stepping past a blade
        // there brought it out of the layout hero gives back. The pane hero
        // ends on is noted as it ends (`endHeroMode`).
        if let pane, pane.holdsKeyboardFocus, !heroModeState.isActive { noteStackFocus(pane) }
    }

    private func noteStackFocus(_ pane: PaneView) {
        guard pane !== stackFocusedPane else { return }
        stackFocusedPane = pane
        paneStackState.noteFocus(pane.id)
    }

    /// The pane last noted as focused to `paneStackState`.
    private weak var stackFocusedPane: PaneView?

    /// `pane`, or — when it is minimized in a collapsed row — the pane on
    /// show there nearest it: where to put the caret without bringing a
    /// strip back out. With `newTree`, as the rows will be once the tree is
    /// that (a close, a stash).
    func paneOnShow(_ pane: PaneView, in newTree: SplitTree<PaneView>? = nil) -> PaneView {
        let tree = newTree ?? surfaceTree
        let id = paneStackState.paneOnShow(
            instead: pane.id,
            from: PaneLayout.rows(surfaceTree.visibleTree.root),
            to: PaneLayout.rows(tree.visibleTree.root))
        return tree.first { $0.id == id } ?? pane
    }

    /// Where the caret goes when `node` leaves the tree, which becomes
    /// `newTree`: the neighbour a close picks, never a strip.
    func focusTargetAfterRemoving(_ node: SplitTree<PaneView>.Node, leaving newTree: SplitTree<PaneView>) -> PaneView? {
        findNextFocusTargetAfterClosing(node: node).map { paneOnShow($0, in: newTree) }
    }

    /// The tree of splits within this terminal window.
    @Published var surfaceTree: SplitTree<PaneView> = .init() {
        didSet { surfaceTreeDidChange(from: oldValue, to: surfaceTree) }
    }

    /// The layout a divider drag started from, while one is in progress.
    ///
    /// Every update within a single drag is applied to this snapshot rather than to
    /// the result of the previous one, so the gesture stays reversible even after it
    /// has squashed a pane against its minimum. See `splitDidResize(_:)`.
    private var dividerDragOrigin: (tree: SplitTree<PaneView>, node: SplitTree<PaneView>.Node)?

    /// The row a gutter drag (a divider, a grip between cards, a grip where
    /// the run meets its strips) is in, as the drag found it. Every step makes
    /// the row what `PaneLayout.dragged` says the gutter's position makes of
    /// it — from this, never from the step before — so dragging back undoes
    /// everything dragging forward did. See `splitDidResize(_:)` and
    /// `splitDidDragStack(_:)`.
    private var rowDrag: RowDrag?

    private struct RowDrag {
        let row: PaneLayout.Row<UUID>
        let direction: PaneLayout.Direction
        /// The row index of the first item after the gutter.
        let boundary: Int
        /// Added to the gesture's position to measure it from the row's start.
        let offset: CGFloat
        /// Each item's size when the drag began; nil for a strip.
        let sizes: [CGFloat?]
        /// The tree as the drag found it (its ratios as laid out on screen).
        let tree: SplitTree<PaneView>
        /// This drag tucked the pane sidebar into its rail, which widened the
        /// row by this much (`dragRow`).
        var tuckedSidebar: CGFloat? = nil
    }

    let heroModeState = HeroModeState()

    /// Which panes a stacked row shows: its focus history.
    let paneStackState = PaneStackState()

    /// Pane rearrange mode: every pane grows a drag header and the tab bar
    /// is forced visible because it is a drop target.
    let rearrangeModeState = RearrangeModeState()

    /// Names this window when resolving a pane drop.
    var rearrangeWindowRef: PaneDropWindowRef { PaneDropWindowRef(self) }

    /// The pane sidebar's per-window state. See docs/design/pane-sidebar.md.
    let paneSidebarState = PaneSidebarState()

    /// This window's panes' activity, rolled up for its sidebar row and rail
    /// tile (`PaneSidebarWindowActivity`).
    let paneSidebarActivity = PaneSidebarWindowActivity()

    /// This window's own gradient, when it was opened with `--color=random`
    /// in the elevated pane style; nil is the default ocean desk. Persisted
    /// (the seed) with the window's layout.
    @Published var deskVariant: PaneDeskVariant? {
        didSet {
            guard deskVariant != oldValue, sessionLayoutEntryID != nil else { return }
            SessionLayoutManifest.shared.scheduleSync(self)
        }
    }

    /// Single-window mode: the shade of the workspace that was on show
    /// before this one, fading out over this one's (`PaneDeskBackground`).
    /// Set as the workspace comes on show, cleared once the fade is done.
    @Published var deskEntrance: PaneDeskEntrance?

    /// The desk palette to draw, for the current terminal theme.
    func deskPalette(isLight: Bool) -> PaneDeskPalette {
        deskVariant?.palette(isLight: isLight) ?? .ocean(isLight: isLight)
    }

    /// The sidebar's AppKit host while it is showing, for drop geometry.
    /// Set and cleared by the host itself.
    weak var paneSidebarHost: PaneSidebarHostView?

    /// Whether this kind of window has a pane sidebar at all. The Quick
    /// Terminal has no chrome for one.
    var hasPaneSidebar: Bool { true }

    /// A titled terminal window carries the strip in its titlebar instead.
    var showsDebugBuildWarningInContent: Bool {
        guard DebugBuildWarningView.isShown else { return false }
        // A parked workspace: the window it will be shown in, so it is laid
        // out as it will be there.
        let window = isParked ? WorkspaceHost.shared.window : self.window
        return (window as? TerminalWindow)?.hostsDebugBuildWarning != true
    }

    /// Live only while rearrange mode is on. See `installRearrangeEscapeMonitor`.
    private var rearrangeEscapeMonitor: Any?

    /// Rearrange mode forced the tab bar on and ended while the window was in
    /// a tab group (a pane dropped on the tab bar made one), so the bar could
    /// not be collapsed then. It is, once the window is alone again.
    private var collapseForcedTabBarWhenAlone = false
    private var heroSelectionCancellable: AnyCancellable?
    private var heroActiveCancellable: AnyCancellable?

    /// This can be set to show/hide the command palette.
    @Published var commandPaletteIsShowing: Bool = false

    /// The pane the command palette was opened over — a terminal or a viewer —
    /// which its commands act on and focus returns to. Taken when it opens,
    /// because once its own field has the caret no pane has focus. Weak, so a
    /// pane closed since the palette last opened is not kept alive by it.
    var commandPaletteAnchor: PaneView? { commandPaletteAnchorRef }
    private weak var commandPaletteAnchorRef: PaneView? {
        willSet { objectWillChange.send() }
    }

    /// Set if the terminal view should show the update overlay.
    @Published var updateOverlayIsVisible: Bool = false

    /// True when any surface in this controller currently has an active bell.
    @Published private(set) var bell: Bool = false

    /// The most urgent activity of this window's panes (`needs_input` >
    /// `busy` > `idle`). Kept here as well as on the window: a parked
    /// workspace (single-window mode) has no window, and the one window
    /// reports every workspace's (`WorkspaceHost.refreshWindowActivity`).
    @Published private(set) var activityState: Ghostty.ActivityState = .idle

    /// A workspace that is not on show in single-window mode: it has no
    /// window (`window` is nil), its content is kept off screen, and its
    /// terminals do not draw. Never true in `separate` mode, nor for the
    /// Quick Terminal. See `WorkspaceHost`.
    var isParked: Bool { false }

    /// The title this window would show now, kept while it has no window to
    /// show it in (a parked workspace) so `+list` and AppleScript still read
    /// it (`currentWindowTitle`).
    private var titleWithoutWindow: String?

    /// Whether the terminal surface should focus when the mouse is over it.
    var focusFollowsMouse: Bool {
        self.derivedConfig.focusFollowsMouse
    }

    /// Non-nil when an alert is active so we don't overlap multiple.
    private var alert: NSAlert?

    /// The clipboard confirmation window, if shown.
    private var clipboardConfirmation: ClipboardConfirmationController?

    /// Fullscreen state management.
    private(set) var fullscreenStyle: FullscreenStyle?

    /// Event monitor (see individual events for why)
    private var eventMonitor: Any?

    /// The previous frame information from the window
    private var savedFrame: SavedFrame?

    /// Cache previously applied appearance to avoid unnecessary updates
    private var appliedColorScheme: ghostty_color_scheme_e?

    /// The configuration derived from the Ghostty config so we don't need to rely on references.
    private var derivedConfig: DerivedConfig

    /// Track whether background is forced opaque (true) or using config transparency (false)
    var isBackgroundOpaque: Bool = false

    /// The cancellables related to our focused surface.
    private var focusedSurfaceCancellables: Set<AnyCancellable> = []

    /// Cancellable for aggregating bell state across all surfaces in this controller.
    private var bellStateCancellable: AnyCancellable?

    /// Cancellable for aggregating activity state across all surfaces in this controller.
    private var activityStateCancellable: AnyCancellable?

    /// Cancellable for the pane-banner manifest sync (session persistence).
    private var paneBannerCancellable: AnyCancellable?
    private var paneBannerShownCancellable: AnyCancellable?

    /// Re-saves the window when a row is collapsed or widened
    /// (`paneStackDidChange`).
    private var paneStackCancellable: AnyCancellable?

    /// A row was collapsed, widened or its run resized: re-save the window.
    func paneStackDidChange() {
        guard sessionLayoutEntryID != nil else { return }
        SessionLayoutManifest.shared.scheduleSync(self)
    }

    /// An override title for the tab/window set by the user via prompt_tab_title.
    /// When set, this takes precedence over the computed title from the terminal.
    var titleOverride: String? {
        didSet {
            applyTitleToWindow()

            // Relay remote windows persist the user-set title in the restore
            // manifest so a restored window (relaunch, or sign-out → sign-in)
            // comes back under the same rename. Synced here — at the single
            // choke point every user rename path funnels through (Change
            // Title prompt, inline tab-title editor, IPC set-title, keybind
            // action) — so the persisted title stays correct even if the app
            // crashes before a clean quit. Shell OSC titles never touch this
            // property, so transient titles are never persisted.
            if let remoteManifestEntryID {
                RemoteSessionManifest.shared.updateWindowTitle(
                    remoteManifestEntryID, windowTitle: titleOverride)
            }

            // Session persistence (T05): same contract for local
            // agent-backed windows in the layout manifest.
            if let sessionLayoutEntryID {
                SessionLayoutManifest.shared.updateWindowTitle(
                    sessionLayoutEntryID, windowTitle: titleOverride)
            }
        }
    }

    /// A window-level title override set by the user (Change Window Title
    /// prompt, `+new-window --title=`, `+rename`). When set, it pins the
    /// window titlebar for the whole window — all tabs, regardless of pane
    /// focus or terminal-set titles — until cleared. Stored on ONE
    /// controller of a native tab group (see `effectiveWindowTitleOverride`);
    /// use `setWindowTitle(_:)` to change it so the single-holder invariant
    /// holds.
    var windowTitleOverride: String? {
        didSet {
            // Same persistence contract as `titleOverride`: this is the
            // choke point every window-rename path funnels through.
            if let remoteManifestEntryID {
                RemoteSessionManifest.shared.updateWindowTitleOverride(
                    remoteManifestEntryID, title: windowTitleOverride, byUser: windowTitleIsUsers)
            }
            if let sessionLayoutEntryID {
                SessionLayoutManifest.shared.updateWindowTitleOverride(
                    sessionLayoutEntryID, title: windowTitleOverride, byUser: windowTitleIsUsers)
            }

            // Every window's sidebar names this window by it.
            PaneRoster.shared.changed()

            // The override affects the titlebar of every tab in the group.
            applyTitleToWindow()
            guard let window else { return }
            for w in window.tabGroup?.windows ?? [] where w !== window {
                (w.windowController as? BaseTerminalController)?.applyTitleToWindow()
            }
        }
    }

    /// `windowTitleOverride` was typed by the user — the sidebar's field,
    /// Change Window Title, a sidebar drag into or out of a group — not set
    /// by a script (`+rename`, `+new-window --title`). A user's title
    /// outranks every script's: `+rename` leaves it alone until the user
    /// clears it. Set with the title (`setWindowTitle(_:byUser:)`, or before
    /// assigning `windowTitleOverride` on a restore), so it persists with it.
    var windowTitleIsUsers = false

    /// Whether the title pinning this window's titlebar (this controller's
    /// or its tab group's holder's) was typed by the user.
    var windowTitleSetByUser: Bool {
        if windowTitleOverride != nil { return windowTitleIsUsers }
        guard let window else { return false }
        for w in window.tabGroup?.windows ?? [] where w !== window {
            if let c = w.windowController as? BaseTerminalController, c.windowTitleOverride != nil {
                return c.windowTitleIsUsers
            }
        }
        return false
    }

    /// The window title pinning this controller's titlebar, if any: this
    /// controller's own override, or the override held by any other tab in
    /// the same native tab group.
    var effectiveWindowTitleOverride: String? {
        if let windowTitleOverride { return windowTitleOverride }
        guard let window else { return nil }
        for w in window.tabGroup?.windows ?? [] where w !== window {
            if let title = (w.windowController as? BaseTerminalController)?.windowTitleOverride {
                return title
            }
        }
        return nil
    }

    /// Set (or clear, with nil) the window title for this window and its tab
    /// group, keeping exactly one controller in the group as the holder.
    /// `byUser`: the user typed it (`windowTitleIsUsers`).
    func setWindowTitle(_ newTitle: String?, byUser: Bool = false) {
        if let window {
            for w in window.tabGroup?.windows ?? [] where w !== window {
                if let c = w.windowController as? BaseTerminalController,
                   c.windowTitleOverride != nil {
                    c.windowTitleIsUsers = false
                    c.windowTitleOverride = nil
                }
            }
        }
        windowTitleIsUsers = byUser && newTitle != nil
        windowTitleOverride = newTitle
    }

    var windowName: String = BaseTerminalController.mintWindowName() {
        didSet { Self.reserveWindowName(windowName) }
    }

    /// The remote machine this window's terminals run on, if any. When set, the
    /// window title is suffixed with the machine name and new splits/tabs inherit
    /// the same machine + connection.
    var remoteMachine: Machine? {
        didSet {
            // Publish the machine to the window so it can render the titlebar
            // hostname pill and expose the `AXGhosttyMachine` accessibility
            // attribute. Local windows leave this nil.
            (window as? TerminalWindow)?.remoteMachine = remoteMachine
            applyTitleToWindow()
        }
    }

    /// Strong owner of the shared remote connection handle for this window. Held
    /// here so the handle outlives every surface/split in the window; freed
    /// (exactly once) when this controller is deallocated. See `RemoteConnection`.
    /// A successful WP-D1 reconnect REPLACES this with a freshly-dialed
    /// connection (the old one is released once its last surface deallocates).
    var remoteConnection: RemoteConnection? {
        didSet {
            bindRemoteConnectionStateObserver()
            registerSessionLayoutIfNeeded()
        }
    }

    /// WP-D1: this window's connection status (reconnect state machine output).
    /// Drives the titlebar pill dot (green/yellow/red). Main-thread only.
    var remoteConnectionState: RemoteWindowConnectionState = .connected {
        didSet {
            guard remoteConnectionState != oldValue else { return }
            (window as? TerminalWindow)?.remoteConnectionState = remoteConnectionState
        }
    }

    /// Observer token for the current `remoteConnection`'s link-state
    /// notifications (rebound whenever `remoteConnection` changes).
    private var remoteLinkObserver: NSObjectProtocol?

    /// Monotonic generation for the reconnect retry loop. Bumped to cancel:
    /// any queued attempt/completion that observes a stale generation no-ops
    /// (and frees any connection it dialed).
    private var remoteReconnectGeneration: Int = 0

    /// WP-D1: whether the current `.disconnected` state may self-heal. True
    /// when we gave up because the AGENT was unreachable (retries exhausted /
    /// every dial failed) but the window's own connection object is still
    /// alive-and-retrying underneath — if its transport later recovers (e.g. a
    /// long-frozen agent thaws), the link transition back to `.connected` is
    /// authoritative and the window resumes. False for the terminal tiers
    /// (session gone, evicted, signed out): those never self-heal.
    private var remoteDisconnectMaySelfHeal: Bool = false

    /// Debug-only: true while a forced reconnect swap (the
    /// `/tmp/ghoztty-debug-force-reconnect-swap` hook) is in flight, so the
    /// abandoned original connection's self-recovery is ignored until the
    /// replacement dial resolves. Never set in release builds. See
    /// `debugShouldForceReconnectSwap`.
    private var debugForcingReconnectSwap: Bool = false

    /// Poisoned-session circuit breaker: when the most recent reconnect swap
    /// completed (`completeRemoteReconnect` succeeded). Nil when no swap is
    /// pending judgment. Used with `remoteQuickSwapDeaths` to detect a session
    /// that probes ALIVE but kills the link every time we ATTACH to it (seen
    /// live: a stale session created by an older client build; every swap
    /// "succeeded" and then the link died within ~300ms, looping forever).
    private var remoteSwapCompletedAt: Date?

    /// Consecutive swaps that completed and then had their link die within
    /// `remoteSwapPoisonWindow`. Reset by a swap that stays up longer than the
    /// window or by any genuine link recovery. At `remoteSwapPoisonLimit` the
    /// fast reconnect ladder STOPS (the session is treated as poisoned) instead
    /// of dial/probe/swap-looping every couple of seconds forever.
    private var remoteQuickSwapDeaths: Int = 0

    /// A post-swap link death within this many seconds counts as a
    /// quick-death cycle for the poisoned-session circuit breaker. Chosen well
    /// above the observed ~300ms death and above the 5s post-swap verify, but
    /// short enough that a genuinely working session (interactive use easily
    /// exceeds it) always resets the counter.
    private static let remoteSwapPoisonWindow: TimeInterval = 10

    /// Consecutive quick-death cycles before the session is declared poisoned.
    private static let remoteSwapPoisonLimit = 3

    /// WP-D2: this window's entry in the `RemoteSessionManifest`, when it is a
    /// relay-backed remote window tracked for restore-on-relaunch. A clean
    /// close removes the entry (see `windowWillClose`); app quit leaves it so
    /// the window is restored (re-`ATTACH`ed) on the next launch.
    var remoteManifestEntryID: UUID?

    /// Session persistence (T05): this window's entry in the
    /// `SessionLayoutManifest`, when it is a LOCAL-agent-backed persistent
    /// window tracked for restore-on-relaunch. Registered in
    /// `remoteConnection`'s didSet (the one choke point every persistent
    /// window/tab passes through); a clean close removes the entry (see
    /// `windowWillClose`); app quit leaves it so T06 can rebuild the window.
    var sessionLayoutEntryID: UUID?

    private static var _nextWindowId: Int = 0

    /// Where this window comes in the order windows were opened: how the
    /// all-windows list orders windows that share a name
    /// (`PaneSidebarWindowGrouping.sections`). A restore sets it from the
    /// saved layout's order, so a relaunch keeps it.
    var openedOrder: Int = BaseTerminalController.reserveOpenedOrders(1)

    private static var nextOpenedOrder = 0

    /// `count` consecutive places in the opened order; returns the first.
    static func reserveOpenedOrders(_ count: Int) -> Int {
        defer { nextOpenedOrder += count }
        return nextOpenedOrder
    }

    /// `openedOrder` by sidebar window id, for the all-windows list.
    static func openedOrders(_ controllers: [BaseTerminalController]) -> [UUID: Int] {
        Dictionary(controllers.map { ($0.paneSidebarState.windowID, $0.openedOrder) }, uniquingKeysWith: min)
    }

    /// Mint the next auto window name ("window-1", "window-2", …).
    static func mintWindowName() -> String {
        _nextWindowId += 1
        return "window-\(_nextWindowId)"
    }

    /// Reserve a window name a controller ADOPTED rather than minted — a
    /// persisted session-restore name, a `GHOZTTY_WINDOW_NAME` inherited at
    /// spawn, or an explicit `+new-window --target=`. If it matches the auto
    /// pattern "window-N", advance the allocator past N so a later mint can
    /// never repeat it: the allocator restarts at zero every app launch while
    /// session restore re-adopts names minted by a PREVIOUS run (e.g.
    /// "window-3"), and without the reservation the third fresh window of the
    /// new run would mint "window-3" again — two windows holding one target
    /// name, with +close/+split/+rename routed to whichever registered first.
    static func reserveWindowName(_ name: String) {
        guard name.hasPrefix("window-"),
              let n = Int(name.dropFirst("window-".count)),
              n > 0
        else { return }
        _nextWindowId = max(_nextWindowId, n)
    }

    /// The last computed title from the focused surface (without the override).
    private var lastComputedTitle: String = "👻"

    /// A title held back while no part of the window (or its tab group) can
    /// be seen: the titlebar and tab label it is meant for (`applyTitleToWindow`).
    private var pendingWindowTitle: (title: String, tab: String)?
    private var pendingWindowTitleTimer: Timer?

    /// How often a window no one can see takes its latest title. Setting a
    /// window title is a WindowServer transaction plus a titlebar layout:
    /// measured, a dozen covered windows each retitled ten times a second (a
    /// spinner in the title) cost the app ~35% of a core and WindowServer
    /// ~8%. Held back, the title is still current to the eye — it lands the
    /// moment the window shows — and readers that bypass the screen (`+list`,
    /// AppleScript) get it from `currentWindowTitle`; this bounds how stale
    /// the rest (Accessibility, the Window menu) can be.
    static let hiddenWindowTitleInterval: TimeInterval = 5

    /// The window's title as of now, including one held back while the
    /// window is hidden. What `+list` and AppleScript report.
    var currentWindowTitle: String {
        if isParked { return titleWithoutWindow ?? "" }
        return pendingWindowTitle?.title ?? window?.title ?? ""
    }

    /// The time that undo/redo operations that contain running ptys are valid for.
    var undoExpiration: Duration {
        ghostty.config.undoTimeout
    }

    /// The undo manager for this controller is the undo manager of the window,
    /// which we set via the delegate method.
    override var undoManager: ExpiringUndoManager? {
        // This should be set via the delegate method windowWillReturnUndoManager
        if let result = window?.undoManager as? ExpiringUndoManager {
            return result
        }

        // If the window one isn't set, we fallback to our global one.
        if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
            return appDelegate.undoManager
        }

        return nil
    }

    struct SavedFrame {
        let window: NSRect
        let screen: NSRect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    init(_ ghostty: Ghostty.App,
         baseConfig base: Ghostty.SurfaceConfiguration? = nil,
         surfaceTree tree: SplitTree<PaneView>? = nil
    ) {
        self.ghostty = ghostty
        self.derivedConfig = DerivedConfig(ghostty.config)

        super.init(window: nil)

        // Panes that gave way to make room are swept to their row's edge in
        // the tree, which only this controller changes (`sweepRow`). Weak:
        // the state is the window's, and must not keep it alive.
        paneStackState.sweep = { [weak self] items, order in
            // Never from inside a tree change (`rowsDidChange` runs in one).
            DispatchQueue.main.async { self?.sweepRow(items, order) }
        }

        // Initialize our initial surface, injecting the window name env var.
        guard let ghostty_app = ghostty.app else { preconditionFailure("app must be loaded") }
        var initialConfig = base ?? Ghostty.SurfaceConfiguration()
        if let existingName = initialConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] {
            self.windowName = existingName
            // didSet does not fire during init — reserve explicitly so the
            // allocator can never re-mint this adopted name.
            Self.reserveWindowName(existingName)
        } else {
            initialConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] = windowName
        }
        self.surfaceTree = tree ?? .init(view: Ghostty.SurfaceView(ghostty_app, baseConfig: initialConfig))

        // A passed-in tree re-adopts existing surfaces (undo of a window
        // close, moves between windows): they are alive again, so clear any
        // pending CLOSE-on-free intent. (didSet does not fire for this init
        // assignment, so the surfaceTreeDidChange clearing doesn't run here.)
        if tree != nil {
            for view in surfaceTree {
                view.clearSessionDetachPin()
                view.setSessionCloseIntent(false)
            }
        }

        // A window opened with `--color=random` (elevated style) brings its
        // own gradient in on its base config.
        self.deskVariant = base?.deskVariant

        // Setup our bell state for the window
        setupBellNotificationPublisher()

        // Setup activity state aggregation for the window
        setupActivityStatePublisher()

        // Keep the session-layout manifest current with pane banner changes
        setupPaneBannerSyncPublisher()
        setupPaneStackSyncPublisher()

        // Roll up the panes' busy state for the sidebar's window row/tile
        paneSidebarActivity.observe(
            activity: surfaceValuesPublisher(valueKeyPath: \.activityState, publisherKeyPath: \.$activityState),
            progress: surfaceValuesPublisher(valueKeyPath: \.isShowingProgress, publisherKeyPath: \.$isShowingProgress))

        // Setup our notifications for behaviors
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(onConfirmClipboardRequest),
            name: Ghostty.Notification.confirmClipboard,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(didChangeScreenParametersNotification),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        // Covered or uncovered by the windows in front (`WindowCoverage`),
        // which AppKit's occlusion state does not report. Any window's: a
        // tab group's selected window decides whether its other tabs' labels
        // are seen.
        center.addObserver(
            self,
            selector: #selector(windowInUseDidChange(_:)),
            name: WindowInUse.didChangeNotification,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyConfigDidChangeBase(_:)),
            name: .ghosttyConfigDidChange,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyCommandPaletteDidToggle(_:)),
            name: .ghosttyCommandPaletteDidToggle,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyMaximizeDidToggle(_:)),
            name: .ghosttyMaximizeDidToggle,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyMachineDidRename(_:)),
            name: .ghosttyMachineDidRename,
            object: nil)
        // WP-D1: a reconnect that ran (and failed) during a DARK wake —
        // display off, surface allocation can fail — must self-heal promptly
        // at REAL wake: reset the backoff and kick a fresh attempt.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil)
        // WP-D1: same idea for the network path — a reconnect that burned its
        // retry budget while Wi-Fi was down (lid closed, cable out) must kick
        // a fresh attempt the moment the network comes back instead of
        // waiting out backoff timers or the slow re-dial cadence.
        center.addObserver(
            self,
            selector: #selector(networkPathDidBecomeSatisfied(_:)),
            name: .ghosttyNetworkPathDidBecomeSatisfied,
            object: nil)

        // Splits
        center.addObserver(
            self,
            selector: #selector(ghosttyDidCloseSurface(_:)),
            name: Ghostty.Notification.ghosttyCloseSurface,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidNewSplit(_:)),
            name: Ghostty.Notification.ghosttyNewSplit,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidEqualizeSplits(_:)),
            name: Ghostty.Notification.didEqualizeSplits,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidFocusSplit(_:)),
            name: Ghostty.Notification.ghosttyFocusSplit,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidSwapSplit(_:)),
            name: Ghostty.Notification.ghosttySwapSplit,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidToggleSplitZoom(_:)),
            name: Ghostty.Notification.didToggleSplitZoom,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidToggleHeroMode(_:)),
            name: Ghostty.Notification.didToggleHeroMode,
            object: nil)

        heroSelectionCancellable = heroModeState.$selectedIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newIndex in
                self?.heroSelectionDidChange(to: newIndex)
            }
        // Hero mode has the window to itself: no pane sidebar beside it.
        heroActiveCancellable = heroModeState.$isActive
            .removeDuplicates()
            .sink { [weak self] active in
                self?.paneSidebarState.isSuppressed = active
            }

        center.addObserver(
            self,
            selector: #selector(ghosttyDidResizeSplit(_:)),
            name: Ghostty.Notification.didResizeSplit,
            object: nil)
        center.addObserver(
            self,
            selector: #selector(ghosttyDidPresentTerminal(_:)),
            name: Ghostty.Notification.ghosttyPresentTerminal,
            object: nil)

        // The pane sidebar redraws for another window's change only while
        // this one is in use (`PaneSidebarState.isLive`): key — or, with
        // the app in the background, frontmost. A parked workspace never is.
        paneSidebarState.isLive = { [weak self] in
            guard let self else { return true }
            if self.isParked { return false }
            guard self.isWindowLoaded, let window = self.window else { return true }
            return window.isKeyWindow || (!NSApp.isActive && NSApp.orderedWindows.first === window)
        }

        // Listen for local events that we need to know of outside of
        // single surface handlers.
        self.eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged]
        ) { [weak self] event in self?.localEventHandler(event) }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        undoManager?.removeAllActions(withTarget: self)
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }

    // MARK: Methods

    /// Create a new split.
    ///
    /// `focus` moves keyboard focus to the new pane, as every split the user
    /// asks for does. A script's split passes false (`IPCFocusPolicy`) so the
    /// pane that had the caret keeps it.
    ///
    /// `onCreate` is called with the new view once it exists; `onFinish` is
    /// called exactly once either way, with the view or nil when there is
    /// none — the only way to learn that an agent-backed split, which returns
    /// nil here and finishes later, failed.
    @discardableResult
    func newSplit(
        at oldView: Ghostty.SurfaceView,
        direction: SplitTree<PaneView>.NewDirection,
        baseConfig config: Ghostty.SurfaceConfiguration? = nil,
        ratio: Double = 0.5,
        focus: Bool = true,
        asTab: Bool = false,
        onCreate: ((Ghostty.SurfaceView) -> Void)? = nil,
        onFinish: ((Ghostty.SurfaceView?) -> Void)? = nil
    ) -> Ghostty.SurfaceView? {
        // We can only create new splits for surfaces in our tree.
        guard surfaceTree.root?.node(view: oldView) != nil else {
            onFinish?(nil)
            return nil
        }
        if let anchor = surfaceTree.pane(for: oldView) { restoreSplitAnchor(anchor) }

        // Every pane is the same glass: a split takes its parent's tint (a
        // `--color` pane's) unchanged, and an untinted parent's split stays
        // untinted. (Splits used to be shifted 5% lighter than their parent
        // "for depth" — compounding, so each new pane came out brighter.)
        var effectiveConfig = config ?? Ghostty.SurfaceConfiguration()
        let hasExplicitTint = effectiveConfig.backgroundTint != nil
        if !hasExplicitTint, let parentTint = oldView.backgroundTintNSColor {
            effectiveConfig.backgroundTint = Color(parentTint)
            effectiveConfig.backgroundTintNSColor = parentTint
        }

        // Inject the window name env var.
        if effectiveConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] == nil {
            effectiveConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] = windowName
        }

        // Remote inheritance: if this window is bound to a remote machine, new
        // splits open on the SAME machine over the SAME shared connection. The
        // incoming config (e.g. from a keybind notification) won't carry these,
        // so we inject them here. The handle is owned by `remoteConnection`
        // (this controller) and shared, never freed per-surface.
        //
        // The new split also inherits the parent pane's COMMAND (re-run it; nil ⇒
        // agent default shell) and its CWD. The cwd is a blocking agent RPC, so we
        // must NOT resolve it on the main thread (it would beachball on a slow or
        // wedged agent). We snapshot the command + session id cheaply, then resolve
        // the cwd OFF the main thread and finish the split in the completion. This
        // means the remote split is created asynchronously (a few ms on a healthy
        // agent); callers that need the new view should use the keybind/notification
        // path (which ignores the return) — the synchronous return is preserved for
        // LOCAL splits only.
        if let remoteConnection, effectiveConfig.remoteConnection == nil {
            effectiveConfig.remoteMachine = remoteConnection.machine
            effectiveConfig.remoteConnection = remoteConnection.handle
            // Keep the connection owner alive across the new surface's deferred free
            // (channel detach). See SurfaceConfiguration.connectionKeepAlive.
            effectiveConfig.connectionKeepAlive = remoteConnection
            // session_id stays nil: each split opens a fresh remote session on
            // the same machine/connection.
            //
            // Command inheritance is for GENUINE remote machines ONLY. There,
            // re-running the parent's command on a split is the intended §WP4
            // behavior (e.g. the `+split --from-focused` rapid-remote-split path).
            // It must NOT apply to the LOCAL session-persistence agent: every
            // local window/tab/split routes through that agent (default-on), so
            // inheriting the parent's explicit `-e`/`--command` would make a
            // Cmd-D split of, say, a `--command="… cl …"` window RE-RUN that
            // command instead of opening a plain shell — a regression from
            // upstream Ghostty, where `-e`/`--command` is one-shot for the
            // surface it was given to and splits always open the default shell.
            // Gate on the machine being a real remote (the local agent's
            // loopback machine is `isLocalMachine`), so local splits fall through
            // with a nil command ⇒ the agent's default shell.
            if !remoteConnection.machine.isLocalMachine,
               effectiveConfig.command == nil,
               let parentCommand = Self.remoteInheritance(of: oldView).command {
                effectiveConfig.command = parentCommand
                // `wait-after-command` makes libghostty forward this as an EXPLICIT
                // remote command in the OPEN (otherwise it's treated as a default
                // shell and dropped). Matches the explicit `-e`/`--command` path.
                effectiveConfig.waitAfterCommand = true
            }
            // The split OPENs a fresh session on the same machine, so the
            // per-host default SHELL applies (the working directory instead
            // inherits from the parent pane below — a per-host default cwd
            // must not yank a split away from where its parent is).
            if effectiveConfig.remoteShell == nil {
                effectiveConfig.remoteShell = remoteConnection.machine.settings.shell
            }

            let alreadyHasCwd = effectiveConfig.remoteWorkingDirectory != nil
            Self.resolveRemoteInheritance(
                from: oldView,
                on: remoteConnection.handle
            ) { [weak self] _, cwd in
                guard let self else {
                    onFinish?(nil)
                    return
                }
                var cfg = effectiveConfig
                if !alreadyHasCwd, let cwd { cfg.remoteWorkingDirectory = cwd }
                let newView = self.finishSplit(
                    config: cfg,
                    at: oldView,
                    direction: direction,
                    ratio: ratio,
                    hasExplicitTint: hasExplicitTint,
                    focus: focus,
                    asTab: asTab)
                if let newView { onCreate?(newView) }
                onFinish?(newView)
            }
            return nil
        }

        let newView = finishSplit(
            config: effectiveConfig,
            at: oldView,
            direction: direction,
            ratio: ratio,
            hasExplicitTint: hasExplicitTint,
            focus: focus,
            asTab: asTab)
        if let newView { onCreate?(newView) }
        onFinish?(newView)
        return newView
    }

    /// Create a new viewer split: a non-terminal pane rendering a file or URL.
    /// Unlike `newSplit` this never touches PTY/agent plumbing — the pane has
    /// no process. Focus stays where it was.
    @discardableResult
    func newViewerSplit(
        at oldView: Ghostty.SurfaceView,
        direction: SplitTree<PaneView>.NewDirection,
        viewer: ViewerView,
        ratio: Double = 0.5
    ) -> PaneView? {
        guard let oldPane = surfaceTree.pane(for: oldView) else {
            viewer.setDetached(true)
            return nil
        }
        return newViewerSplit(atPane: oldPane, direction: direction, viewer: viewer, ratio: ratio)
    }

    /// Viewer split anchored at any existing pane (terminal or viewer).
    ///
    /// A viewer that does not make it into the tree is detached before
    /// returning nil: `ViewerView.init` mounts its chrome, whose SwiftUI host
    /// holds the viewer back, and starts its page load, file watcher and
    /// app-wide event monitor. Only `setDetached(true)` breaks that cycle, and
    /// it is otherwise reached only through a tree change — so without it a
    /// failed insert kept the viewer, its web content process and its monitor
    /// alive for the rest of the app's life.
    @discardableResult
    func newViewerSplit(
        atPane oldPane: PaneView,
        direction: SplitTree<PaneView>.NewDirection,
        viewer: ViewerView,
        ratio: Double = 0.5,
        asTab: Bool = false
    ) -> PaneView? {
        guard surfaceTree.root?.node(view: oldPane) != nil else {
            viewer.setDetached(true)
            return nil
        }
        restoreSplitAnchor(oldPane)

        let pane = PaneView(viewer: viewer)
        let newTree: SplitTree<PaneView>
        do {
            // A side pane never takes the caret: as a tab it joins behind
            // the one on show.
            newTree = asTab
                ? try surfaceTree.tabbing(pane, onto: oldPane, activate: false)
                : try surfaceTree.inserting(
                    view: pane,
                    at: oldPane,
                    direction: direction,
                    ratio: ratio)
        } catch {
            Ghostty.logger.warning("failed to insert viewer split: \(error)")
            viewer.setDetached(true)
            return nil
        }

        // A side pane never takes the caret, so it is what has to come on
        // show (`PaneStackState.featured`).
        paneStackState.feature(pane.id)
        keepingFirstResponder {
            replaceSurfaceTree(
                newTree,
                moveFocusTo: nil,
                moveFocusFrom: oldPane.surfaceView,
                undoAction: "New Split")
        }

        return pane
    }

    /// Terminal split anchored at a VIEWER pane. The regular `newSplit`
    /// inherits tint/remote context from its anchor surface; a viewer has
    /// neither, so this creates a plain local surface from the given config.
    /// `focus` is as for `newSplit`.
    @discardableResult
    func newTerminalSplit(
        atPane oldPane: PaneView,
        direction: SplitTree<PaneView>.NewDirection,
        baseConfig config: Ghostty.SurfaceConfiguration? = nil,
        ratio: Double = 0.5,
        focus: Bool = true,
        asTab: Bool = false
    ) -> Ghostty.SurfaceView? {
        guard surfaceTree.root?.node(view: oldPane) != nil else { return nil }
        guard let ghostty_app = ghostty.app else { return nil }
        restoreSplitAnchor(oldPane)

        var effectiveConfig = config ?? Ghostty.SurfaceConfiguration()
        if effectiveConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] == nil {
            effectiveConfig.environmentVariables["GHOZTTY_WINDOW_NAME"] = windowName
        }

        let newView = Ghostty.SurfaceView(ghostty_app, baseConfig: effectiveConfig)
        let newTree: SplitTree<PaneView>
        do {
            newTree = try splitInsertion(
                PaneView(surface: newView), at: oldPane, direction: direction, ratio: ratio,
                focus: focus, asTab: asTab)
        } catch {
            Ghostty.logger.warning("failed to insert split: \(error)")
            return nil
        }

        // A split that leaves the caret where it was has to come on show
        // without it (`PaneStackState.featured`).
        if !focus { paneStackState.feature(newView.id) }
        keepingFirstResponder(unless: focus) {
            replaceSurfaceTree(
                newTree,
                moveFocusTo: focus ? newView : nil,
                moveFocusFrom: focusedSurface,
                undoAction: "New Split")
        }

        return newView
    }

    /// Build the new surface, insert it into the tree, and finalize focus/undo.
    /// Split out of `newSplit` so the remote path can call it AFTER an off-main
    /// cwd query, while the local path calls it synchronously.
    @discardableResult
    private func finishSplit(
        config effectiveConfig: Ghostty.SurfaceConfiguration,
        at oldView: Ghostty.SurfaceView,
        direction: SplitTree<PaneView>.NewDirection,
        ratio: Double,
        hasExplicitTint: Bool,
        focus: Bool,
        asTab: Bool = false
    ) -> Ghostty.SurfaceView? {
        // The parent may have been removed from the tree while we were resolving
        // the remote cwd off the main thread.
        guard let oldPane = surfaceTree.pane(for: oldView) else { return nil }

        // Create a new surface view
        guard let ghostty_app = ghostty.app else { return nil }
        let newView = Ghostty.SurfaceView(ghostty_app, baseConfig: effectiveConfig)

        // Do the split
        let newTree: SplitTree<PaneView>
        do {
            newTree = try splitInsertion(
                PaneView(surface: newView), at: oldPane, direction: direction, ratio: ratio,
                focus: focus, asTab: asTab)
        } catch {
            // If splitting fails for any reason (it should not), then we just log
            // and return. The new view we created will be deinitialized and its
            // no big deal.
            Ghostty.logger.warning("failed to insert split: \(error)")
            return nil
        }

        if !focus { paneStackState.feature(newView.id) }
        keepingFirstResponder(unless: focus) {
            replaceSurfaceTree(
                newTree,
                moveFocusTo: focus ? newView : nil,
                moveFocusFrom: oldView,
                undoAction: "New Split")
        }

        // Adjust the terminal palette for an explicit IPC --color flag. An
        // inherited tint is applied by the surface itself once its IO is up.
        if hasExplicitTint, let nsColor = newView.backgroundTintNSColor {
            DispatchQueue.main.async {
                newView.applyPaletteForColor(nsColor)
            }
        }

        return newView
    }

    /// Resolve the REMOTE working directory to seed a new split/tab with, by
    /// asking the agent for the parent remote pane's current child cwd (§WP4).
    /// Returns nil if `parent` is not a (resolved) remote surface or the query
    /// fails — the caller then opens the new pane in the agent's default cwd.
    ///
    /// This is an on-demand RPC: get the parent surface's live remote session id,
    /// then `GET_CWD` it over the shared connection. The agent reads the child
    /// process's actual cwd from the OS, so it works even for shells that emit no
    /// OSC 7 (e.g. cmd.exe).
    static func queryRemoteCwd(
        of parent: Ghostty.SurfaceView,
        on connection: ghostty_remote_connection_t
    ) -> String? {
        guard let surface = parent.surface else { return nil }

        let sid = Ghostty.AllocatedString(
            ghostty_surface_remote_session_id(surface)).string
        guard !sid.isEmpty else { return nil }

        let cwd = sid.withCString { cSid in
            Ghostty.AllocatedString(
                ghostty_remote_connection_query_cwd(connection, cSid)).string
        }
        return cwd.isEmpty ? nil : cwd
    }

    /// The remote inheritance to seed a new window/tab/split from a parent remote
    /// frame (§WP4): the parent pane's COMMAND (so the new frame re-runs it; nil
    /// ⇒ the agent default shell) and its live SESSION ID (so we can query its
    /// cwd off the main thread). These are cheap, non-blocking snapshots read
    /// directly from the surface — no network. The cwd itself is resolved
    /// separately/asynchronously by `queryRemoteCwd(sessionId:on:)` because it is
    /// a blocking agent RPC that must NEVER run on the main thread.
    struct RemoteInheritance {
        let command: String?
        let sessionId: String?
    }

    /// Snapshot the parent remote frame's command + session id without blocking.
    static func remoteInheritance(of parent: Ghostty.SurfaceView) -> RemoteInheritance {
        guard let surface = parent.surface else {
            return RemoteInheritance(command: nil, sessionId: nil)
        }
        let command = Ghostty.AllocatedString(
            ghostty_surface_remote_command(surface)).string
        let sid = Ghostty.AllocatedString(
            ghostty_surface_remote_session_id(surface)).string
        return RemoteInheritance(
            command: command.isEmpty ? nil : command,
            sessionId: sid.isEmpty ? nil : sid)
    }

    /// Resolve a remote pane's child cwd from an already-snapshotted `sessionId`.
    /// This is a bounded agent RPC (default `timeoutMs`) that takes a plain
    /// session id so it can be called from a BACKGROUND queue (the surface pointer
    /// is not touched here). Returns nil on any failure (the new frame then opens
    /// in the agent's default cwd). MUST be called off the main thread.
    static func queryRemoteCwd(
        sessionId: String,
        on connection: ghostty_remote_connection_t,
        timeoutMs: UInt32 = remoteCwdQueryTimeoutMs
    ) -> String? {
        guard !sessionId.isEmpty else { return nil }
        let cwd = sessionId.withCString { cSid in
            Ghostty.AllocatedString(
                ghostty_remote_connection_query_cwd_timeout(
                    connection, cSid, timeoutMs)).string
        }
        return cwd.isEmpty ? nil : cwd
    }

    /// Tight bound (ms) for an on-demand cwd query that seeds a new remote frame.
    /// A healthy agent replies in single-digit ms; this caps the wait on the
    /// BACKGROUND queue so a slow/wedged agent only delays the new frame briefly
    /// (it then opens in the agent's default cwd) instead of stalling for 10s.
    static let remoteCwdQueryTimeoutMs: UInt32 = 1500

    /// Resolve the remote inheritance for a new frame OFF the main thread, then
    /// invoke `build` on the main thread with the resolved `command` + `cwd`.
    ///
    /// This is the single non-blocking entry point used by the new
    /// window/tab/split paths (§WP4). The COMMAND is a cheap synchronous snapshot;
    /// the CWD is a blocking agent RPC, so we hop to a background queue for it and
    /// only return to the main thread to build the frame. The UI never blocks. If
    /// the parent surface has no live remote session, `build` runs immediately on
    /// the main thread with a nil cwd (the agent's default).
    @MainActor
    static func resolveRemoteInheritance(
        from parent: Ghostty.SurfaceView,
        on connection: ghostty_remote_connection_t,
        build: @escaping @MainActor (_ command: String?, _ cwd: String?) -> Void
    ) {
        let inherit = remoteInheritance(of: parent)
        guard let sessionId = inherit.sessionId else {
            // No resolved remote session: nothing to query, build immediately.
            build(inherit.command, nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let cwd = queryRemoteCwd(sessionId: sessionId, on: connection)
            DispatchQueue.main.async {
                build(inherit.command, cwd)
            }
        }
    }

    /// Run a tree mutation that must NOT move keyboard focus, and make sure it
    /// doesn't.
    ///
    /// "Don't move focus" is not the same as "do nothing": inserting a split
    /// re-parents the pane beside it, and a view leaving its superview resigns
    /// first responder — so after the mutation the WINDOW is first responder
    /// and typing goes nowhere (measured: a split that passed no focus target
    /// left `window.firstResponder === window` indefinitely). Splits that move
    /// focus never noticed, because they hand it to the new pane right after.
    /// This hands it back to whatever had it.
    ///
    /// No-op when `skip` is true (the caller is moving focus itself) or when
    /// nothing in this window's panes had focus to begin with.
    func keepingFirstResponder(unless skip: Bool = false, _ mutate: () -> Void) {
        guard !skip,
              let window,
              let responder = window.firstResponder as? NSView,
              let pane = surfaceTree.first(where: {
                  responder === $0.contentView || responder.isDescendant(of: $0.contentView)
              })
        else {
            mutate()
            return
        }
        mutate()
        Self.restoreFirstResponder(responder, pane: pane, in: window)
    }

    /// Put `responder` back as first responder once the re-parenting is over.
    ///
    /// SwiftUI applies the tree change on a later pass, so this looks on each
    /// of a few backoff ticks: while the responder still holds focus the
    /// re-parent may not have happened yet; once the window itself (or
    /// nothing) holds it, focus was lost and is restored as soon as the view
    /// is back in the window. Anything ELSE holding focus means someone moved
    /// it on purpose — a click, a `--focus` — and is left alone.
    private static func restoreFirstResponder(
        _ responder: NSView,
        pane: PaneView,
        in window: NSWindow,
        attempt: Int = 0
    ) {
        let delays: [TimeInterval] = [0, 0.05, 0.1, 0.2, 0.4]
        guard attempt < delays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) {
            let current = window.firstResponder
            guard current == nil || current === window || current === responder else { return }
            if current === responder || (responder.window !== window && pane.contentView.window !== window) {
                // Not disturbed yet, or not back in the window yet.
                restoreFirstResponder(responder, pane: pane, in: window, attempt: attempt + 1)
                return
            }
            if responder.window === window {
                window.makeFirstResponder(responder)
            } else {
                // The responder itself did not come back (a field editor is
                // torn down with its field); focus the pane that held it.
                Ghostty.moveFocus(to: pane)
            }
        }
    }

    /// Move focus to a surface view.
    func focusSurface(_ view: Ghostty.SurfaceView) {
        // Check if target surface is in our tree
        guard surfaceTree.contains(view) else { return }

        // Move focus to the target surface and activate the window/app. A
        // parked workspace is put on show first: its pane has no window to
        // take focus in until then.
        DispatchQueue.main.async {
            if self.isParked { self.bringForward() }
            Ghostty.moveFocus(to: view)
            view.window?.makeKeyAndOrderFront(nil)
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    /// Called when the surfaceTree variable changed.
    ///
    /// Subclasses should call super first.
    func surfaceTreeDidChange(from: SplitTree<PaneView>, to: SplitTree<PaneView>) {
        // If our surface tree becomes empty then we have no focused surface.
        if to.isEmpty {
            focusedSurface = nil
        }
        // A terminal new to the window starts out drawing; if no one can see
        // the window, tell it so.
        updateSeen()
        // A viewer pane leaving the tree (or stashed) changes `focusedPane`
        // without touching the first responder or `focusedSurface`.
        publishFocusedPane()

        // A place whose tab on show changed keeps its row's collapse.
        carryTabsInStacks(from: from, to: to)

        // A pane new to the window fades in where it lands once the others
        // have made room for it (`PaneStackState.arrivals`). Not the first
        // panes of a window: there is nothing to make room.
        if !from.isEmpty {
            // On show: a tab joining behind another has nowhere to fade in.
            let before = Set(from.map(\.id))
            paneStackState.noteArrivals(Set(to.visibleTree.map(\.id)).subtracting(before))
        }

        // A collapsed row a pane left (closed, stashed, moved away) stays
        // collapsed: the panes on show take its space.
        paneStackState.rowsDidChange(
            from: PaneLayout.rows(from.visibleTree.root), to: PaneLayout.rows(to.visibleTree.root))

        // Session close intent: a leaf that LEFT the tree was closed by the
        // user (removeSurfaceNode, or a redo of a close) — its agent session
        // must actually END when the view is eventually freed (after the undo
        // window expires), not linger detached in the agent forever. A leaf
        // PRESENT in the tree is alive — clear any pending intent, which is
        // what un-marks a view brought back by undo (the undo restore assigns
        // the old tree directly, landing here).
        //
        // The exception is a tree SWAP (in-place session recovery): a departing
        // leaf whose session the NEW tree re-attached is not a close at all, and
        // marking it would kill a session a live pane is using. See
        // `SessionCloseIntentPolicy`.
        let plan = SessionCloseIntentPolicy.plan(
            from: SessionCloseIntentPolicy.leaves(of: from),
            to: SessionCloseIntentPolicy.leaves(of: to),
            sessionID: { $0.surfaceView?.boundRemoteSessionID })
        // `keepAlive` is a re-adoption (an undone close, a pane moved between
        // windows): the pane is live again, so a Disconnect the user chose for
        // the close that is being undone no longer applies and a LATER close
        // must close normally. `spared` is NOT — it is a rebuild swap, where
        // the departing leaf was never re-adopted by anyone and its pin is
        // still the user's standing answer.
        for view in plan.keepAlive {
            view.clearSessionDetachPin()
            view.setSessionCloseIntent(false)
        }
        for view in plan.spared { view.setSessionCloseIntent(false) }
        for view in plan.close { view.setSessionCloseIntent(true) }

        // Hide the closed panes' sessions from the chooser NOW rather than when
        // the agent finally frees them. A closed pane's session stays alive for
        // the undo window (the view is retained so the close can be undone), so
        // LIST_SESSIONS keeps reporting it and it renders as a "Resume" row for a
        // window the user just closed. Offering to resume it is wrong, and it
        // makes a working close look like a leak.
        //
        // Symmetrically, a leaf that is BACK in the tree (an undone close, or a
        // pane moved between windows) is live again and must be un-hidden --
        // which is the same set `keepAlive`/`spared` clear the close intent for.
        for view in plan.close { ClosingSessions.shared.mark(view.surfaceView?.boundRemoteSessionID) }
        // ...and free a closed terminal (its process or session) once the close
        // can no longer be undone, however long its view stays referenced.
        for view in plan.close { ClosedPaneRelease.schedule(view, undoWindow: undoExpiration) }
        for view in plan.keepAlive { ClosingSessions.shared.unmark(view.surfaceView?.boundRemoteSessionID) }
        for view in plan.spared { ClosingSessions.shared.unmark(view.surfaceView?.boundRemoteSessionID) }

        // Another window's all-windows sidebar lists these panes.
        PaneRoster.shared.changed()

        // Session persistence (T05): the split topology is the heart of the
        // layout manifest — re-sync on every tree change (new split, close,
        // resize-equalize, stash, ...). Debounced; each sync also restarts the
        // per-leaf session-id capture for freshly-opened panes.
        if sessionLayoutEntryID != nil {
            SessionLayoutManifest.shared.scheduleSync(self)
        }

        if heroModeState.isActive {
            let oldLeaves = from.visibleLeaves
            let newLeaves = to.visibleLeaves
            if newLeaves.isEmpty {
                heroModeState.deactivate()
            } else {
                let oldSet = Set(oldLeaves.map { ObjectIdentifier($0) })
                let addedLeaves = newLeaves.filter { !oldSet.contains(ObjectIdentifier($0)) }
                if let addedLeaf = addedLeaves.first,
                   let newIndex = newLeaves.firstIndex(of: addedLeaf) {
                    heroModeState.select(newIndex, leafCount: newLeaves.count)
                } else if oldLeaves.indices.contains(heroModeState.selectedIndex),
                          let index = newLeaves.firstIndex(of: oldLeaves[heroModeState.selectedIndex]) {
                    // Another pane went or moved: the hero is the same pane.
                    heroModeState.select(index, leafCount: newLeaves.count)
                } else {
                    heroModeState.clampIndex(newLeaves.count)
                }
            }
        }
    }

    /// Update all surfaces with the focus state. This ensures that libghostty has an accurate view about
    /// what surface is focused. This must be called whenever a surface OR window changes focus.
    func syncFocusToSurfaceTree() {
        for pane in surfaceTree {
            // Our focus state requires that this window is key and our currently
            // focused surface is the surface in this view. Note the pane itself
            // is never in the responder chain; its content view is.
            let focused: Bool = (window?.isKeyWindow ?? false) &&
                pane.surfaceView === focusedSurface &&
                pane.contentIsFirstResponder
            pane.focusDidChange(focused)
        }
    }

    // Call this whenever the frame changes
    private func windowFrameDidChange() {
        // We need to update our saved frame information in case of monitor
        // changes (see didChangeScreenParameters notification).
        savedFrame = nil

        // Session persistence (T05): a persistent window's frame is part of
        // its restore manifest (debounced — drags fire this continuously).
        if sessionLayoutEntryID != nil {
            SessionLayoutManifest.shared.scheduleSync(self)
        }

        guard let window, let screen = window.screen else { return }
        savedFrame = .init(window: window.frame, screen: screen.visibleFrame)
    }

    /// Session persistence (T05): start tracking this window in the
    /// `SessionLayoutManifest` the moment it binds to the LOCAL agent's
    /// connection — the one choke point every persistent window passes
    /// through (fresh window in `TerminalController.init`, tab and
    /// new-window-from-parent inheritance). Gated on the config flag so
    /// flag-off behavior is untouched (a manual loopback remote window must
    /// not suddenly persist), and on the machine being local so relay/remote
    /// windows keep using `RemoteSessionManifest`. A reconnect replaces
    /// `remoteConnection` on an already-tracked window: entry stays.
    private func registerSessionLayoutIfNeeded() {
        guard sessionLayoutEntryID == nil,
              self is TerminalController,
              let remoteConnection,
              remoteConnection.machine.isLocalMachine,
              ghostty.config.sessionPersistence
        else { return }
        sessionLayoutEntryID = SessionLayoutManifest.shared.register()
        SessionLayoutManifest.shared.scheduleSync(self)
        disableAppKitRestorationForSessionLayout()
    }

    /// Session persistence: a manifest-tracked window must NOT also be saved
    /// by AppKit state restoration — after a crash/kill relaunch AppKit would
    /// recreate it as a fresh exec-backed DUPLICATE alongside the manifest
    /// restore's re-attached window. The window frequently loads DURING
    /// `TerminalController.init` (the surface-tree observer touches
    /// `self.window`), i.e. before the entry id binds, so the gate is applied
    /// from BOTH directions: here when the entry binds (window may already be
    /// loaded) and in `TerminalController.windowDidLoad` (entry may already
    /// be bound). Verified live: with only the windowDidLoad gate, restored
    /// windows were re-encoded by AppKit and duplicated on every relaunch.
    func disableAppKitRestorationForSessionLayout() {
        guard sessionLayoutEntryID != nil else { return }
        // isWindowLoaded first: the `window` getter would force-load the nib
        // (this can run inside init); the not-yet-loaded case is covered by
        // the windowDidLoad-side gate.
        guard isWindowLoaded, let window else { return }
        window.isRestorable = false
    }

    /// The panes of `views` whose agent session lives on a REMOTE machine and
    /// is still alive — exactly the ones a "Disconnect" would leave running.
    ///
    /// Empty for a plain local window, for a session-persistence window on the
    /// LOCAL agent (see `SessionDisconnectPolicy.machineIsDisconnectable`), for
    /// viewer panes, for panes whose child already exited, and for a user who
    /// turned `confirm-close-surface` off. An empty result is the signal that
    /// this close is an ordinary one: no third button, no widened prompt.
    func disconnectableViews(in views: [PaneView]) -> [PaneView] {
        guard SessionDisconnectPolicy.machineIsDisconnectable(remoteMachine) else { return [] }
        return views.filter { SessionDisconnectPolicy.isDisconnectable($0.disconnectFacts) }
    }

    /// This window's Disconnect offer: the panes a Disconnect would spare plus
    /// the machine to name in the alert. Empty when there is nothing to offer.
    /// A tab-group close merges the offers of every affected controller (see
    /// `SessionDisconnectPolicy.merge`).
    func disconnectOffer(in views: [PaneView]) -> SessionDisconnectPolicy.Offer<PaneView> {
        let panes = disconnectableViews(in: views)
        guard !panes.isEmpty, let name = remoteMachine?.name else { return .none }
        return .init(panes: panes, machineNames: [name])
    }

    /// This whole window's Disconnect offer.
    var disconnectOffer: SessionDisconnectPolicy.Offer<PaneView> {
        disconnectOffer(in: Array(surfaceTree))
    }

    func confirmClose(
        messageText: String,
        informativeText: String,
        disconnect: SessionDisconnectPolicy.Offer<PaneView> = .none,
        completion: @escaping () -> Void
    ) {
        // If we already have an alert, we need to wait for that one.
        guard alert == nil else { return }

        // If there is no window to attach the modal then we assume success
        // since we'll never be able to show the modal.
        guard let window else {
            completion()
            return
        }

        // If we need confirmation by any, show one confirmation for all windows
        // in the tab group.
        let alert = NSAlert()
        alert.messageText = messageText
        alert.alertStyle = .warning

        // A close that would end live sessions on another machine gets a third
        // button. The sessions are resumable from the Cmd-Shift-N chooser, so
        // ending them is the destructive answer and keeping them is the safe
        // one — Disconnect is therefore added FIRST, which makes it both the
        // rightmost button and the default (Return). A button literally titled
        // "Cancel" picks up Escape from AppKit automatically.
        //
        // The informative text is generated HERE rather than by each caller:
        // it has to name the machine and count the sessions, and the wording
        // is deliberately scope-neutral so one sentence serves a pane, a tab,
        // a window and a tab group alike.
        if disconnect.isEmpty {
            alert.informativeText = informativeText
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.informativeText = SessionDisconnectPolicy.informativeText(
                machineNames: disconnect.machineNames,
                count: disconnect.panes.count)
            alert.addButton(withTitle: "Disconnect")
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
        }

        alert.beginSheetModal(for: window) { response in
            let alertWindow = alert.window
            self.alert = nil

            // Proceeding with the close is the first button in the 2-button
            // alert and the SECOND in the 3-button one; the first there keeps
            // the sessions alive first and then proceeds identically.
            let proceed: Bool
            if !disconnect.isEmpty {
                if response == .alertFirstButtonReturn {
                    // Pin BEFORE the close runs: the close marks CLOSE-on-free
                    // from two independent places whose relative order varies
                    // by path, and the pin is what makes the user's answer win
                    // regardless. See `SurfaceView.pinSessionDetachOnFree()`.
                    for view in disconnect.panes { view.pinSessionDetachOnFree() }
                    proceed = true
                } else {
                    proceed = response == .alertSecondButtonReturn
                }
            } else {
                proceed = response == .alertFirstButtonReturn
            }

            if proceed {
                // This is important so that we avoid losing focus when Stage
                // Manager is used (#8336)
                alertWindow.orderOut(nil)
                completion()
            }
        }

        // Store our alert so we only ever show one.
        self.alert = alert
    }

    /// Prompt the user to change the tab/window title.
    func promptTabTitle() {
        guard let window else { return }

        let alert = NSAlert()
        alert.messageText = "Change Tab Title"
        alert.informativeText = "Leave blank to restore the default."
        alert.alertStyle = .informational

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.stringValue = titleOverride ?? window.title
        alert.accessoryView = textField

        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        alert.window.initialFirstResponder = textField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return }

            let newTitle = textField.stringValue
            if newTitle.isEmpty {
                self.titleOverride = nil
            } else {
                self.titleOverride = newTitle
            }
        }
    }

    /// Prompt the user to change the window title. The title set here pins
    /// the titlebar for the whole window (all tabs) until cleared.
    func promptWindowTitle() {
        guard let window else { return }

        let alert = NSAlert()
        alert.messageText = "Change Window Title"
        alert.informativeText = "Leave blank to follow the active tab or pane title."
        alert.alertStyle = .informational

        let textField = PromptTextField(frame: NSRect(x: 0, y: 0, width: 250, height: 24))
        textField.stringValue = effectiveWindowTitleOverride ?? ""
        alert.accessoryView = textField

        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        alert.window.initialFirstResponder = textField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return }

            let newTitle = textField.stringValue
            self.renameWindowKeepingPlace(newTitle.isEmpty ? nil : newTitle)
        }
    }

    /// Close a surface from a view.
    func closeSurface(
        _ view: Ghostty.SurfaceView,
        withConfirmation: Bool = true
    ) {
        guard let node = surfaceTree.root?.node(view: view) else { return }
        closeSurface(node, withConfirmation: withConfirmation)
    }

    /// Close a surface node (which may contain splits), requesting confirmation if necessary.
    ///
    /// This will also insert the proper undo stack information in.
    func closeSurface(
        _ node: SplitTree<PaneView>.Node,
        withConfirmation: Bool = true
    ) {
        // This node must be part of our tree
        guard surfaceTree.contains(node) else { return }

        // If the child process is not alive, then we exit immediately
        guard withConfirmation else {
            removeSurfaceNode(node)
            return
        }

        // Confirm close. We use an NSAlert instead of a SwiftUI confirmationDialog
        // due to SwiftUI bugs (see Ghostty #560). To repeat from #560, the bug is that
        // confirmationDialog allows the user to Cmd-W close the alert, but when doing
        // so SwiftUI does not update any of the bindings to note that window is no longer
        // being shown, and provides no callback to detect this.
        confirmClose(
            messageText: "Close Terminal?",
            informativeText: "The terminal still has a running process. If you close the terminal the process will be killed.",
            disconnect: disconnectOffer(in: node.leaves())
        ) { [weak self] in
            if let self {
                self.removeSurfaceNode(node)
            }
        }
    }

    /// `+close --force` on a pane: no confirmation and no undo. A confirmation
    /// already up on the window is dismissed (answered Cancel), the panes'
    /// agent sessions are marked to END, and their cores — process, session,
    /// threads — are freed at once rather than when the undo window expires.
    /// Closing the window's last pane closes the window.
    func forceCloseSurface(_ node: SplitTree<PaneView>.Node) {
        guard surfaceTree.contains(node) else { return }
        dismissCloseConfirmation()
        let panes = node.leaves()
        for pane in panes { pane.surfaceView?.setSessionCloseIntent(true) }
        if let undoManager {
            undoManager.disableUndoRegistration { removeSurfaceNode(node) }
        } else {
            removeSurfaceNode(node)
        }
        for pane in panes { pane.surfaceView?.releaseClosedSurface() }
    }

    /// Take down a close confirmation sheet left on the window (nothing on the
    /// IPC path can answer one). Its completion sees a non-proceed response.
    func dismissCloseConfirmation() {
        guard let window, let sheet = window.attachedSheet else { return }
        window.endSheet(sheet)
        alert = nil
    }

    // MARK: Split Tree Management

    /// Find the next surface to focus when a node is being closed.
    /// Goes to previous split unless we're the leftmost leaf, then goes to next.
    func findNextFocusTargetAfterClosing(node: SplitTree<PaneView>.Node) -> PaneView? {
        // The tab on show closing: the caret stays in its place, on the tab
        // that comes on show there.
        if case .leaf(let pane) = node, let group = surfaceTree.tabGroup(of: pane.id), group.active == pane.id {
            let after = surfaceTree.removing(node)
            if let next = after.visibleLeaves.first(where: { group.members.contains($0.id) }) { return next }
        }
        // Focus can only go to a pane on screen.
        let visible = surfaceTree.visibleTree
        guard let root = visible.root,
              let visibleNode = node.leaves().lazy.compactMap({ root.node(view: $0) }).first
        else {
            // The closing node isn't on screen (a stashed pane): nothing to move.
            return nil
        }

        // If we're the leftmost, then we move to the next pane after closing.
        // Otherwise, we move to the previous.
        if root.leftmostLeaf() == visibleNode.leftmostLeaf() {
            return visible.focusTarget(for: .next, from: visibleNode)
        } else {
            return visible.focusTarget(for: .previous, from: visibleNode)
        }
    }

    /// Remove a node from the surface tree and move focus appropriately.
    ///
    /// This also updates the undo manager to support restoring this node.
    ///
    /// This does no confirmation and assumes confirmation is already done.
    private func removeSurfaceNode(_ node: SplitTree<PaneView>.Node) {
        // Move focus if the closed node held focus (a focused terminal OR a
        // focused viewer pane) and we have a next target. The target may be
        // a viewer pane, which replaceSurfaceTree's surface-based focus move
        // can't express — hand it focus explicitly afterwards.
        // With the caret in a viewer, `focusedSurface` is only the terminal
        // focused last: closing that one takes the caret from nobody, and
        // neither does undoing it.
        let viewer = focusedViewerPane
        let closedHadFocus = viewer.map { pane in node.contains(where: { $0 === pane }) }
            ?? node.contains(where: { $0.surfaceView === focusedSurface })
        let caretStays = viewer != nil && !closedHadFocus
        let newTree = surfaceTree.removing(node)
        // Never into a pane minimized in a collapsed row: focusing it would
        // bring it back out (`PaneStackState.noteFocus`).
        let nextFocus: PaneView? = closedHadFocus ? focusTargetAfterRemoving(node, leaving: newTree) : nil

        replaceSurfaceTree(
            newTree,
            moveFocusTo: nextFocus?.surfaceView,
            moveFocusFrom: caretStays ? nil : focusedSurface,
            undoAction: "Close Terminal"
        )

        if let nextFocus, nextFocus.surfaceView == nil {
            DispatchQueue.main.async { Ghostty.moveFocus(to: nextFocus) }
        }
    }

    func replaceSurfaceTree(
        _ newTree: SplitTree<PaneView>,
        moveFocusTo newView: Ghostty.SurfaceView? = nil,
        moveFocusFrom oldView: Ghostty.SurfaceView? = nil,
        undoAction: String? = nil,
        stackBefore: PaneStackState.Saved? = nil
    ) {
        // Setup our new split tree
        let oldTree = surfaceTree
        // Which panes of a collapsed row were on show goes with the tree: an
        // undo puts back exactly the rows it had (a caller that changed them
        // already for this change hands over how they were before it).
        let oldStack = stackBefore ?? paneStackState.saved
        surfaceTree = newTree
        if let newView {
            DispatchQueue.main.async {
                Ghostty.moveFocus(to: newView, from: oldView)
            }
        }

        // Setup our undo
        guard let undoManager else { return }
        if let undoAction {
            undoManager.setActionName(undoAction)
        }

        undoManager.registerUndo(
            withTarget: self,
            expiresAfter: undoExpiration
        ) { target in
            target.surfaceTree = oldTree
            target.paneStackState.restore(oldStack)
            if let oldView {
                DispatchQueue.main.async {
                    Ghostty.moveFocus(to: oldView, from: target.focusedSurface)
                }
            }

            undoManager.registerUndo(
                withTarget: target,
                expiresAfter: target.undoExpiration
            ) { target in
                target.replaceSurfaceTree(
                    newTree,
                    moveFocusTo: newView,
                    moveFocusFrom: target.focusedSurface,
                    undoAction: undoAction)
            }
        }
    }

    // MARK: Notifications

    @objc private func didChangeScreenParametersNotification(_ notification: Notification) {
        // If we have a window that is visible and it is outside the bounds of the
        // screen then we clamp it back to within the screen.
        guard let window else { return }
        guard window.isVisible else { return }

        // We ignore fullscreen windows because macOS automatically resizes
        // those back to the fullscreen bounds.
        guard !window.styleMask.contains(.fullScreen) else { return }

        guard let screen = window.screen else { return }
        let visibleFrame = screen.visibleFrame
        var newFrame = window.frame

        // Clamp width/height
        if newFrame.size.width > visibleFrame.size.width {
            newFrame.size.width = visibleFrame.size.width
        }
        if newFrame.size.height > visibleFrame.size.height {
            newFrame.size.height = visibleFrame.size.height
        }

        // Ensure the window is on-screen. We only do this if the previous frame
        // was also on screen. If a user explicitly wanted their window off screen
        // then we let it stay that way.
        x: if newFrame.origin.x < visibleFrame.origin.x {
            if let savedFrame, savedFrame.window.origin.x < savedFrame.screen.origin.x {
                break x
            }

            newFrame.origin.x = visibleFrame.origin.x
        }
        y: if newFrame.origin.y < visibleFrame.origin.y {
            if let savedFrame, savedFrame.window.origin.y < savedFrame.screen.origin.y {
                break y
            }

            newFrame.origin.y = visibleFrame.origin.y
        }

        // Apply the new window frame
        window.setFrame(newFrame, display: true)
    }

    @objc private func ghosttyConfigDidChangeBase(_ notification: Notification) {
        // We only care if the configuration is a global configuration, not a
        // surface-specific one.
        guard notification.object == nil else { return }

        // Get our managed configuration object out
        guard let config = notification.userInfo?[
            Notification.Name.GhosttyConfigChangeKey
        ] as? Ghostty.Config else { return }

        // Update our derived config
        self.derivedConfig = DerivedConfig(config)
    }

    @objc private func ghosttyCommandPaletteDidToggle(_ notification: Notification) {
        guard let surfaceView = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.contains(surfaceView) else { return }
        toggleCommandPalette(nil)
    }

    @objc private func ghosttyMaximizeDidToggle(_ notification: Notification) {
        guard let window else { return }
        guard let surfaceView = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.contains(surfaceView) else { return }
        window.zoom(nil)
    }

    @objc private func ghosttyDidCloseSurface(_ notification: Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard let node = surfaceTree.root?.node(view: target) else { return }
        let processAlive = (notification.userInfo?["process_alive"] as? Bool) ?? false
        Ghostty.logger.warning("ghosttyDidCloseSurface processAlive=\(processAlive)")

        // A remote pane is confirmed even when it is IDLE: closing it ends a
        // session on another machine, which — unlike a local idle shell — is
        // not something the user can just start again where they left off.
        // Widened HERE, at the interactive `close_surface` caller, and never
        // inside `closeSurface` itself: that would put a modal on the IPC /
        // AppleScript / App Intents paths, which pass `withConfirmation: false`
        // precisely because a modal there wedges every later `ghoztty +…`
        // command until someone dismisses it.
        let confirm = processAlive || !disconnectableViews(in: node.leaves()).isEmpty
        closeSurface(node, withConfirmation: confirm)
    }

    @objc private func ghosttyDidNewSplit(_ notification: Notification) {
        // The target must be within our tree
        guard let oldView = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.root?.node(view: oldView) != nil else { return }

        // Notification must contain our base config
        let configAny = notification.userInfo?[Ghostty.Notification.NewSurfaceConfigKey]
        let config = configAny as? Ghostty.SurfaceConfiguration

        // Determine our desired direction
        guard let directionAny = notification.userInfo?["direction"] else { return }
        guard let direction = directionAny as? ghostty_action_split_direction_e else { return }
        let splitDirection: SplitTree<PaneView>.NewDirection
        switch direction {
        case GHOSTTY_SPLIT_DIRECTION_RIGHT: splitDirection = .right
        case GHOSTTY_SPLIT_DIRECTION_LEFT: splitDirection = .left
        case GHOSTTY_SPLIT_DIRECTION_DOWN: splitDirection = .down
        case GHOSTTY_SPLIT_DIRECTION_UP: splitDirection = .up
        default: return
        }

        // Only a split asked for by hand comes this way (keybind, menu,
        // palette): the sidebar's + repeats its direction.
        PaneSplitMemory.noteManualSplit(splitDirection)
        newSplit(at: oldView, direction: splitDirection, baseConfig: config)
    }

    @objc private func ghosttyDidEqualizeSplits(_ notification: Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }

        // Check if target surface is in current controller's tree
        guard surfaceTree.contains(target) else { return }

        // Equalize the splits ON SCREEN; stashed panes' slots keep their ratios.
        surfaceTree = surfaceTree.applyingToVisible { $0.equalized() }
    }

    @objc private func ghosttyDidFocusSplit(_ notification: Notification) {
        // The target must be within our tree
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.root?.node(view: target) != nil else { return }

        // Intercept navigation when hero mode is active
        if heroModeState.isActive {
            let leaves = surfaceTree.visibleLeaves
            guard let directionValue = notification.userInfo?[Ghostty.Notification.SplitDirectionKey] as? Ghostty.SplitFocusDirection else { return }
            switch directionValue {
            case .previous, .up, .left:
                heroModeState.selectPrevious(leafCount: leaves.count)
            case .next, .down, .right:
                heroModeState.selectNext(leafCount: leaves.count)
            }
            return
        }

        // Get the direction from the notification
        guard let directionAny = notification.userInfo?[Ghostty.Notification.SplitDirectionKey] else { return }
        guard let direction = directionAny as? Ghostty.SplitFocusDirection else { return }

        // Navigation moves between panes on screen — a stashed pane is in the
        // tree but not in the layout.
        let visible = surfaceTree.visibleTree

        // Find the node for the target surface
        guard let targetNode = visible.root?.node(view: target) else { return }

        // Find the next surface to focus
        guard let nextSurface = visible.focusTarget(for: direction.toSplitTreeFocusDirection(), from: targetNode) else {
            return
        }

        if surfaceTree.zoomed != nil {
            if derivedConfig.splitPreserveZoom.contains(.navigation) {
                surfaceTree = surfaceTree.settingZoomed(surfaceTree.root?.node(view: nextSurface))
            } else {
                surfaceTree = surfaceTree.settingZoomed(nil)
            }
        }

        // Move focus to the next surface
        DispatchQueue.main.async {
            Ghostty.moveFocus(to: nextSurface, from: target)
        }
    }

    @objc private func ghosttyDidSwapSplit(_ notification: Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.root?.node(view: target) != nil else { return }

        guard let directionAny = notification.userInfo?[Ghostty.Notification.SwapSplitDirectionKey] else { return }
        guard let direction = directionAny as? Ghostty.SplitFocusDirection else { return }

        guard let targetNode = surfaceTree.root?.node(view: target) else { return }

        let focusDirection: SplitTree<PaneView>.FocusDirection = direction.toSplitTreeFocusDirection()
        // The neighbor is the one on SCREEN; the swap itself happens in the
        // full tree, where both leaves also live.
        let visible = surfaceTree.visibleTree
        guard let visibleTarget = visible.root?.node(view: target),
              let neighborView = visible.focusTarget(for: focusDirection, from: visibleTarget) else {
            return
        }

        guard let neighborNode = surfaceTree.root?.node(view: neighborView) else { return }

        do {
            surfaceTree = try surfaceTree.swapping(targetNode, with: neighborNode)
        } catch {
            return
        }

        DispatchQueue.main.async {
            Ghostty.moveFocus(to: target)
        }
    }

    @objc private func ghosttyDidToggleSplitZoom(_ notification: Notification) {
        // Exit hero mode if active (mutually exclusive)
        endHeroMode()

        // The target must be within our tree
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard let targetNode = surfaceTree.root?.node(view: target) else { return }

        // Toggle the zoomed state
        if surfaceTree.zoomed == targetNode {
            // Already zoomed, unzoom it
            surfaceTree = surfaceTree.settingZoomed(nil)
        } else {
            // We require that the split tree have splits on screen
            guard surfaceTree.isVisiblySplit else { return }

            // Not zoomed or different node zoomed, zoom this node
            surfaceTree = surfaceTree.settingZoomed(targetNode)
        }

        // Move focus to our window. Importantly this ensures that if we click the
        // reset zoom button in a tab bar of an unfocused tab that we become focused.
        bringForward()

        // Ensure focus stays on the target surface. We lose focus when we do
        // this so we need to grab it again.
        DispatchQueue.main.async {
            Ghostty.moveFocus(to: target)
        }
    }

    @objc private func ghosttyDidToggleHeroMode(_ notification: Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard let pane = surfaceTree.first(where: { $0.surfaceView === target }) else { return }
        toggleHeroMode(target: pane)
    }

    /// Toggle hero mode with `pane` becoming the hero on activation. Reached
    /// two ways: the core keybind action for terminal panes (notification
    /// above), and the menu accelerator (`toggleHeroMode(_:)` IBAction) when
    /// a viewer pane has focus.
    func toggleHeroMode(target pane: PaneView) {
        // Hero mode replaces the split tree view wholesale, so the rearrange
        // headers would have nothing to sit on. The two modes are exclusive.
        exitRearrangeMode()

        if heroModeState.isActive {
            if let previousPane = endHeroMode() {
                DispatchQueue.main.async {
                    Ghostty.moveFocus(to: previousPane)
                }
            }
        } else {
            // Exit zoom if active
            if surfaceTree.zoomed != nil {
                surfaceTree = surfaceTree.settingZoomed(nil)
            }

            // Hero mode is over the panes on screen; stashed ones were put
            // away on purpose.
            let leaves = surfaceTree.visibleLeaves
            guard !leaves.isEmpty else { return }

            let focusedIndex = leaves.firstIndex(of: pane) ?? 0
            heroModeState.activate(
                focusedIndex: focusedIndex, leafCount: leaves.count,
                carouselRatio: ghostty.config.macosHeroCarouselRatio,
                carouselWidth: ghostty.config.macosHeroCarouselWidth)
        }

        bringForward()
    }

    // MARK: Rearrange Mode

    /// Toggle pane rearrange mode for this window.
    func toggleRearrangeMode() {
        if rearrangeModeState.isActive {
            exitRearrangeMode()
        } else {
            enterRearrangeModeIfNeeded()
        }
        bringForward()
    }

    /// Enter rearrange mode, if it is not already on.
    ///
    /// Also called by `PaneMoveCoordinator` after a drop into this window, so
    /// the mode follows the pane: you are still rearranging, and the window
    /// you are now looking at should still be rearrangeable.
    func enterRearrangeModeIfNeeded() {
        guard !rearrangeModeState.isActive else { return }

        // Hero mode and zoom both hide panes, and you cannot rearrange what
        // you cannot see.
        endHeroMode()
        if surfaceTree.zoomed != nil {
            surfaceTree = surfaceTree.settingZoomed(nil)
        }

        // The tab bar is a drop target in this mode, so it has to be on
        // screen even for a lone window. Remember whether WE turned it on:
        // a bar the user already had must survive the mode.
        var forcedTabBar = false
        if let window, window.tabGroup?.isTabBarVisible != true {
            TabBarVisibilityPreference.preservingPersistedVisibility {
                window.toggleTabBar(nil)
            }
            forcedTabBar = true
        }

        rearrangeModeState.activate(forcingTabBar: forcedTabBar)
        installRearrangeEscapeMonitor()
    }

    /// Leave rearrange mode, restoring the tab bar if entering forced it on.
    func exitRearrangeMode() {
        let restoreTabBar = rearrangeModeState.deactivate()
        removeRearrangeEscapeMonitor()
        guard restoreTabBar else { return }
        guard let window, window.tabGroup?.isTabBarVisible == true else { return }
        // Only ever collapses a bar that is showing a single tab; a real tab
        // group keeps its bar — until the group is down to this window.
        if (window.tabGroup?.windows.count ?? 1) <= 1 {
            TabBarVisibilityPreference.preservingPersistedVisibility {
                window.toggleTabBar(nil)
            }
        } else {
            collapseForcedTabBarWhenAlone = true
        }
    }

    /// See `collapseForcedTabBarWhenAlone`.
    private func collapseForcedTabBarIfAlone() {
        guard collapseForcedTabBarWhenAlone, !rearrangeModeState.isActive,
              let window, (window.tabGroup?.windows.count ?? 1) <= 1 else { return }
        collapseForcedTabBarWhenAlone = false
        guard window.tabGroup?.isTabBarVisible == true else { return }
        TabBarVisibilityPreference.preservingPersistedVisibility {
            window.toggleTabBar(nil)
        }
    }

    /// Escape leaves rearrange mode — but only when there is no drag in
    /// flight. Mid-drag, Escape belongs to the drag (`PaneDragSourceView`
    /// cancels it), and stealing it would drop you out of the mode while a
    /// pane was still in the air. Innermost gesture wins.
    private func installRearrangeEscapeMonitor() {
        guard rearrangeEscapeMonitor == nil else { return }
        rearrangeEscapeMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown
        ) { [weak self] event in
            guard let self, self.rearrangeModeState.isActive else { return event }
            guard event.keyCode == 53 else { return event }          // Escape
            guard self.window?.isKeyWindow == true else { return event }
            guard !PaneDragSession.shared.isDragging else { return event }
            self.exitRearrangeMode()
            return nil
        }
    }

    private func removeRearrangeEscapeMonitor() {
        guard let rearrangeEscapeMonitor else { return }
        NSEvent.removeMonitor(rearrangeEscapeMonitor)
        self.rearrangeEscapeMonitor = nil
    }

    /// Hero mode off, if it is on: the grid comes back. Returns the pane that
    /// was the hero. It is noted as focused first, so the grid is laid out
    /// once: a blade the user ends hero on comes on show with the caret.
    @discardableResult
    private func endHeroMode() -> PaneView? {
        guard heroModeState.isActive else { return nil }
        let hero = heroPaneForCurrentSelection()
        if let hero { noteStackFocus(hero) }
        heroModeState.deactivate()
        return hero
    }

    private func heroPaneForCurrentSelection() -> PaneView? {
        let leaves = surfaceTree.visibleLeaves
        guard heroModeState.selectedIndex < leaves.count else { return nil }
        return leaves[heroModeState.selectedIndex]
    }

    private func heroSelectionDidChange(to index: Int) {
        guard heroModeState.isActive else { return }
        if let pane = heroPaneForCurrentSelection() {
            Ghostty.moveFocus(to: pane)
        }
    }

    @objc private func ghosttyDidResizeSplit(_ notification: Notification) {
        // The target must be within our tree
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard let targetNode = surfaceTree.root?.node(view: target) else { return }

        // Extract direction and amount from notification
        guard let directionAny = notification.userInfo?[Ghostty.Notification.ResizeSplitDirectionKey] else { return }
        guard let direction = directionAny as? Ghostty.SplitResizeDirection else { return }

        guard let amountAny = notification.userInfo?[Ghostty.Notification.ResizeSplitAmountKey] else { return }
        guard let amount = amountAny as? UInt16 else { return }

        // Convert Ghostty.SplitResizeDirection to SplitTree.Spatial.Direction
        let spatialDirection: SplitTree<PaneView>.Spatial.Direction
        switch direction {
        case .up: spatialDirection = .up
        case .down: spatialDirection = .down
        case .left: spatialDirection = .left
        case .right: spatialDirection = .right
        }

        // Resize what is on screen, then lift the new ratios back onto the
        // full tree so stashed panes' slots are untouched.
        let visible = surfaceTree.visibleTree
        guard let visibleNode = visible.root?.node(view: target) else { return }
        _ = targetNode

        // Use viewBounds for the spatial calculation bounds
        let bounds = CGRect(origin: .zero, size: visible.viewBounds())

        // Perform the resize using the new SplitTree resize method
        let minimum = ghostty.config.paneMinimumSize
        do {
            surfaceTree = try surfaceTree.applyingToVisible {
                try $0.resizing(
                    node: visibleNode, by: amount, in: spatialDirection, with: bounds,
                    minimum: minimum)
            }
        } catch {
            Ghostty.logger.warning("failed to resize split: \(error)")
        }
    }

    @objc private func ghosttyDidPresentTerminal(_ notification: Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard surfaceTree.contains(target) else { return }

        // Bring the window to front and focus the surface.
        bringForward()

        // We use a small delay to ensure this runs after any UI cleanup
        // (e.g., command palette restoring focus to its original surface).
        Ghostty.moveFocus(to: target)
        Ghostty.moveFocus(to: target, delay: 0.1)

        // Show a brief highlight to help the user locate the presented terminal.
        target.highlight()
    }

    // MARK: Local Events

    private func localEventHandler(_ event: NSEvent) -> NSEvent? {
        return switch event.type {
        case .flagsChanged:
            localEventFlagsChanged(event)

        default:
            event
        }
    }

    private func localEventFlagsChanged(_ event: NSEvent) -> NSEvent? {
        var surfaces: [Ghostty.SurfaceView] = surfaceTree.compactMap { $0.surfaceView }

        // If we're the main window receiving key input, then we want to avoid
        // calling this on our focused surface because that'll trigger a double
        // flagsChanged call.
        if NSApp.mainWindow == window {
            surfaces = surfaces.filter { $0 !== focusedSurface }
        }

        for surface in surfaces {
            surface.flagsChanged(with: event)
        }

        return event
    }

    // MARK: TerminalViewDelegate

    /// The content came on screen (`TerminalView`): put the caret in the pane
    /// meant to have it — the one focused last, else the focused pane, else
    /// the first, and never a blade (`restoredFocusTarget`) — unless a pane
    /// of this window has it already (a restore, a workspace hand-off). It
    /// used to set the content's SwiftUI focus and let SwiftUI choose: it
    /// chose the last terminal, a blade more often than not, and focusing a
    /// blade brings it out.
    func contentDidAppear() {
        // Only a window on screen: the content appears as the window loads,
        // before a restore has given it its focus history, and a focus
        // queued then lands later, wherever it lands. A window coming on
        // screen puts the caret in its initial first responder
        // (`focusOnFirstShow`) itself.
        guard !isParked, let window, window.isVisible else { return }
        // The focus history first: the focused surface can still be the
        // first leaf the window was made with.
        let preferred = paneStackState.recency.isEmpty ? focusedPane : nil
        guard !surfaceTree.contains(where: { $0.holdsKeyboardFocus }),
              let target = restoredFocusTarget(preferring: preferred)
        else { return }
        Ghostty.moveFocus(to: target)
    }

    func focusedSurfaceDidChange(to: Ghostty.SurfaceView?) {
        let lastFocusedSurface = focusedSurface
        focusedSurface = to

        // Important to cancel any prior subscriptions
        focusedSurfaceCancellables = []

        // Setup our title listener. If we have a focused surface we always use that.
        // Otherwise, we try to use our last focused surface. In either case, we only
        // want to care if the surface is in the tree so we don't listen to titles of
        // closed surfaces.
        if let titleSurface = focusedSurface ?? lastFocusedSurface,
           surfaceTree.contains(titleSurface) {
            // If we have a surface, we want to listen for title changes.
            titleSurface.$title
                .combineLatest(titleSurface.$bell)
                .map { [weak self] in self?.computeTitle(title: $0, bell: $1) ?? "" }
                .sink { [weak self] in self?.titleDidChange(to: $0) }
                .store(in: &focusedSurfaceCancellables)
        } else {
            // There is no surface to listen to titles for.
            titleDidChange(to: "👻")
        }
    }

    private func computeTitle(title: String, bell: Bool) -> String {
        var result = title
        if bell && ghostty.config.bellFeatures.contains(.title) {
            result = "🔔 \(result)"
        }

        return result
    }

    private func titleDidChange(to: String) {
        lastComputedTitle = to
        applyTitleToWindow()
    }

    func applyTitleToWindow() {
        // The tab-level title: the user's tab rename if set, else the
        // focused pane's computed title.
        var tabTitle: String
        if let titleOverride {
            tabTitle = computeTitle(
                title: titleOverride,
                bell: focusedSurface?.bell ?? false)
        } else {
            tabTitle = lastComputedTitle
        }

        // Titlebar fallback order: window title if set, else the tab's
        // title (which itself falls back to the active pane's title).
        let windowOverride = effectiveWindowTitleOverride
        var title = windowOverride ?? tabTitle

        // This window's own panes' activity — not the window's, which in
        // single-window mode is every workspace's.
        if activityState != .idle {
            let suffix = " (\(activityState.displayLabel))"
            title += suffix
            tabTitle += suffix
        }

        // The remote machine name is shown as a titlebar pill (see
        // TerminalWindow.machinePillAccessory / MachinePillView) rather than a
        // plain title suffix, so it is intentionally not appended here.

        // When a window title pins the titlebar, keep the tab bar labels
        // showing each tab's own title. An empty tab title restores the
        // default behavior of following `window.title`.
        let tab = windowOverride != nil ? tabTitle : ""

        guard !isParked else {
            titleWithoutWindow = title
            return
        }
        titleWithoutWindow = nil
        guard let window else { return }

        // No one can see this window: hold the title back (see
        // `hiddenWindowTitleInterval`). A window's first title always lands.
        if !window.title.isEmpty, !Self.titleIsSeen(window) {
            pendingWindowTitle = (title, tab)
            if pendingWindowTitleTimer == nil {
                pendingWindowTitleTimer = Timer.scheduledTimer(
                    withTimeInterval: Self.hiddenWindowTitleInterval,
                    repeats: false
                ) { [weak self] _ in
                    self?.pendingWindowTitleTimer = nil
                    self?.applyPendingWindowTitle()
                }
            }
            return
        }

        pendingWindowTitle = nil
        pendingWindowTitleTimer?.invalidate()
        pendingWindowTitleTimer = nil
        window.title = title
        window.tab.title = tab
    }

    /// Whether some part of the window's title can be seen: the window, or
    /// another tab of its group showing this one's label in its tab bar.
    private static func titleIsSeen(_ window: NSWindow) -> Bool {
        (window.tabGroup?.windows ?? [window]).contains(where: WindowInUse.isOnScreen)
    }

    /// Land a title held back while the window was hidden.
    func applyPendingWindowTitle() {
        pendingWindowTitleTimer?.invalidate()
        pendingWindowTitleTimer = nil
        guard let pending = pendingWindowTitle, let window else { return }
        pendingWindowTitle = nil
        window.title = pending.title
        window.tab.title = pending.tab
    }

    func pwdDidChange(to: URL?) {
        guard let window else { return }

        if derivedConfig.macosTitlebarProxyIcon == .visible {
            // Use the 'to' URL directly
            window.representedURL = to
        } else {
            window.representedURL = nil
        }
    }

    func cellSizeDidChange(to: NSSize) {
        guard derivedConfig.windowStepResize else { return }
        // Stage manager can sometimes present windows in such a way that the
        // cell size is temporarily zero due to the window being tiny. We can't
        // set content resize increments to this value, so avoid an assertion failure.
        guard to.width > 0 && to.height > 0 else { return }
        self.window?.contentResizeIncrements = to
    }

    func performSplitAction(_ action: TerminalSplitOperation) {
        switch action {
        case .resize(let resize):
            splitDidResize(resize)
        case .restack(let row, let change):
            splitDidRestack(row, change)
        case .stackDrag(let drag):
            splitDidDragStack(drag)
        case .equalize(let direction):
            // On screen only, as `equalize_splits`; stashed panes' slots
            // keep their ratios.
            surfaceTree = surfaceTree.applyingToVisible { $0.equalized(only: direction) }
        case .evenRun(let row, let direction):
            let even = [CGFloat](repeating: 1, count: row.shown.count)
            if row.showsAll {
                // All on show: the tree's ratios size the row.
                surfaceTree = surfaceTree.applyingToVisible {
                    $0.settingRow(row.items, along: direction, shares: even.map { $0 / CGFloat(even.count) })
                }
            } else {
                paneStackState.show(row, run: row.run, tucked: row.tucked, sizes: even)
            }
        }
    }

    /// The row of `items` put in `order` (`PaneStackState.sweep`): panes that
    /// gave way to make room move to the row's edge. Not an undo step of its
    /// own — it is part of what made room — and nothing when the row has
    /// changed since.
    func sweepRow(_ items: [[UUID]], _ order: [Int]) {
        let hidden = surfaceTree.hiddenIDs
        let swept = surfaceTree.reorderingRow(items, order: order, visible: { !hidden.contains($0) })
        guard swept.root != surfaceTree.root else { return }
        // The panes glide to their new places from where they are drawn.
        paneStackState.noteGlide()
        surfaceTree = swept
    }

    /// A grip on a stacked row dragged (`TerminalSplitOperation.StackDrag`):
    /// between two cards on show, or where the run meets its strips, it is a
    /// gutter of the row like any divider (`dragRow`).
    private func splitDidDragStack(_ drag: TerminalSplitOperation.StackDrag) {
        switch drag.gesture {
        case .began:
            let boundary = switch drag.kind {
            case .between(let slot): drag.row.shown[slot + 1]
            case .expand(.leading): drag.row.run.lowerBound
            case .expand(.trailing): drag.row.run.upperBound + 1
            case .beside(let boundary): boundary
            }
            beginRowDrag(drag.row, direction: drag.direction, boundary: boundary, offset: drag.position,
                         tree: surfaceTree)
        case .ended:
            endRowDrag()
        case .moved(let delta, _):
            dragRow(to: delta)
        }
    }

    /// A row collapsed or widened (see `PaneLayout.Restack`), as many times
    /// over as `times`: what the strip-dropping and fuzzed tests drive.
    private func splitDidRestack(_ row: PaneLayout.Row<UUID>, _ change: PaneLayout.Restack, times: Int = 1) {
        paneStackState.restack(row, change, times: times)
        keepFocusOnShow(row)
    }

    /// The caret never stays in a pane that just tucked behind: it moves to
    /// the nearest pane still on show, the one the room was made for.
    private func keepFocusOnShow(_ row: PaneLayout.Row<UUID>) {
        guard let pin = paneStackState.pin(for: row.key),
              let focused = focusedPane,
              let index = row.items.firstIndex(where: { $0.contains(focused.id) })
        else { return }
        let target = pin.nearestShown(to: index)
        guard target != index else { return }
        // Within the item (a nested column, say), the pane last focused there.
        let candidates = row.items[target]
        let id = candidates.min { (paneStackState.rank(of: $0) ?? .max) < (paneStackState.rank(of: $1) ?? .max) }
        guard let id, let pane = surfaceTree.first(where: { $0.id == id }) else { return }
        Ghostty.moveFocus(to: pane)
    }

    /// Begin a gutter drag in `row`, on the gutter before item `boundary`;
    /// `offset` measures the gesture's positions from the row's start.
    private func beginRowDrag(
        _ row: PaneLayout.Row<UUID>, direction: PaneLayout.Direction, boundary: Int, offset: CGFloat,
        tree: SplitTree<PaneView>
    ) {
        var sizes = [CGFloat?](repeating: nil, count: row.items.count)
        for (k, i) in row.shown.enumerated() where row.sizes.indices.contains(k) { sizes[i] = row.sizes[k] }
        rowDrag = RowDrag(
            row: row, direction: direction, boundary: boundary, offset: offset, sizes: sizes, tree: tree)
        paneStackState.isGesturing = true
    }

    /// One step of a gutter drag, the pointer at `position` (the gesture's
    /// own measure): the row as the gutter's position makes it.
    private func dragRow(to position: CGFloat) {
        guard let drag = rowDrag else { return }
        // The tree changed shape under the drag (a pane closed, a split was
        // added): replaying onto the stale snapshot would resurrect it.
        guard drag.tree.structuralIdentity == surfaceTree.structuralIdentity else {
            rowDrag = nil
            return
        }
        // The pane sidebar is the row's first item too, when the row spans
        // the grid: pushed past the panes it has tucked away, it tucks into
        // its rail as a pane would, and the row has its room.
        let (row, at) = sidebarAwareRow(drag, at: drag.offset + position)
        let (run, tucked, sizes) = PaneLayout.dragged(
            row, boundary: drag.boundary, at: at, sizes: drag.sizes)
        paneStackState.show(drag.row, run: run, tucked: tucked, sizes: sizes)
        if run.count == drag.row.items.count, tucked.isEmpty {
            // All on show: the tree's ratios size the row.
            let total = sizes.reduce(0, +)
            surfaceTree = drag.tree.applyingToVisible {
                $0.settingRow(drag.row.items, along: drag.direction, shares: sizes.map { $0 / Swift.max(total, 1) })
            }
        } else {
            surfaceTree = drag.tree
        }
        keepFocusOnShow(drag.row)
    }

    /// The sidebar in a gutter drag of a row spanning the grid, left to
    /// right: once every pane left of the gutter is a strip, pushing past
    /// them by the sidebar's give (`PaneSidebarState.dividerTuckGive`)
    /// tucks the expanded sidebar into its rail, and dragging back out past
    /// that point brings it back — within the drag, both ways, as a pane
    /// tucks at its minimum. Tucked, the row really is that much wider, so the
    /// drag measures against it. `position` is in the row as the drag found
    /// it. Returns the row and position to lay out with.
    private func sidebarAwareRow(
        _ drag: RowDrag, at position: CGFloat
    ) -> (PaneLayout.Row<UUID>, CGFloat) {
        let spansGrid = drag.direction == .horizontal
            && Set(drag.row.items.joined()) == Set(surfaceTree.visibleLeaves.map(\.id))
        if spansGrid, !paneSidebarState.isHidden {
            let strips = PaneLayout.Metrics.blades(drag.boundary, peek: drag.row.peek)
            let tuckAt = strips - PaneSidebarState.dividerTuckGive(panelWidth: paneSidebarState.width)
            let windowWidth = window?.contentView?.bounds.width ?? 0
            if drag.tuckedSidebar == nil, position < tuckAt,
               paneSidebarState.mode(windowWidth: windowWidth) == .expanded {
                let before = paneSidebarColumn
                setPaneSidebarExpanded(false, cause: "divider drag")
                rowDrag?.tuckedSidebar = before - paneSidebarColumn
            } else if drag.tuckedSidebar != nil, position > tuckAt + PaneSidebarState.dividerTuckHysteresis {
                setPaneSidebarExpanded(true, cause: "divider drag back")
                rowDrag?.tuckedSidebar = nil
            }
        }
        guard let widened = rowDrag?.tuckedSidebar else { return (drag.row, position) }
        var row = drag.row
        row.extent += widened
        return (row, position + widened)
    }

    private func endRowDrag() {
        rowDrag = nil
        // A moment later, not now: the drag's last steps may not be drawn yet
        // (a fast hand outruns the grid), and drawn after the drag is over
        // they would slide like a click instead of gliding like the drag
        // (`PaneStageView.apply`) — the content held at its old size, then
        // snapped. A drag begun meanwhile keeps the flag.
        rowDragGeneration += 1
        let generation = rowDragGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.rowDragGeneration == generation, self.rowDrag == nil else { return }
            self.paneStackState.isGesturing = false
        }
    }

    /// Counts drag ends, so a late "the drag is over" never lands on the next.
    private var rowDragGeneration = 0

    private func splitDidResize(_ resize: TerminalSplitOperation.Resize) {
        switch resize.gesture {
        case .began:
            // The drag moves the layout on screen, whose ratios differ from the
            // stored ones wherever a pane minimum overrides them; `node` is a
            // node of that displayed tree.
            let origin = resize.displayed.map { surfaceTree.adoptingDisplayedLayout($0) } ?? surfaceTree
            dividerDragOrigin = (origin, resize.node)
            if let row = resize.row, case .split(let split) = resize.node {
                beginRowDrag(row, direction: split.direction.layoutDirection, boundary: resize.boundary,
                             offset: resize.rowOffset, tree: origin)
            }

        case .ended:
            dividerDragOrigin = nil
            endRowDrag()

        case .moved(let position, let dimension):
            // A divider is a gutter of its row: the row as its position
            // makes it (`dragRow`), panes tucking away past their minimums
            // and strips coming out where there is room.
            if rowDrag != nil {
                dragRow(to: position)
                return
            }

            // A divider in no row (none is, today): move it alone, replayed
            // against the layout the drag started on.
            if let origin = dividerDragOrigin,
               origin.tree.structuralIdentity != surfaceTree.structuralIdentity {
                dividerDragOrigin = nil
            }
            let origin = dividerDragOrigin ?? (tree: surfaceTree, node: resize.node)
            do {
                let laidOut = paneStackState.laidOutPin
                let minimum = ghostty.config.paneMinimumSize
                surfaceTree = try origin.tree.applyingToVisible {
                    try $0.movingDivider(
                        of: origin.node, to: position, in: dimension,
                        minimum: minimum, laidOut: laidOut)
                }
            } catch {
                Ghostty.logger.warning("failed to move split divider: \(error)")
            }
        }
    }

    func performAction(_ action: String, on pane: PaneView) {
        // From a viewer, as a key from it would go (`ViewerKeyFallback`).
        guard let surfaceView = pane.surfaceView else {
            ViewerKeyFallback.performPalette(action: action, in: self)
            return
        }
        guard let surface = surfaceView.surface else { return }
        let len = action.utf8CString.count
        if len == 0 { return }
        _ = action.withCString { cString in
            ghostty_surface_binding_action(surface, cString, UInt(len - 1))
        }
    }

    // MARK: Appearance

    /// Toggle the background opacity between transparent and opaque states.
    /// Do nothing if the configured background-opacity is >= 1 (already opaque).
    /// Subclasses should override this to add platform-specific checks and sync appearance.
    func toggleBackgroundOpacity() {
        // Do nothing if config is already fully opaque
        guard ghostty.config.backgroundOpacity < 1 else { return }

        // Do nothing if in fullscreen (transparency doesn't apply in fullscreen)
        guard let window, !window.styleMask.contains(.fullScreen) else { return }

        // Toggle between transparent and opaque
        isBackgroundOpaque.toggle()

        // Update our appearance
        syncAppearance()
    }

    /// Override this to resync any appearance related properties. This will be called automatically
    /// when certain window properties change that affect appearance. The list below should be updated
    /// as we add new things:
    ///
    ///  - ``toggleBackgroundOpacity``
    func syncAppearance() {
        // Purposely a no-op. This lets subclasses override this and we can call
        // it virtually from here.
    }

    // MARK: Fullscreen

    /// Toggle fullscreen for the given mode.
    func toggleFullscreen(mode: FullscreenMode) {
        // We need a window to fullscreen
        guard let window = self.window else { return }

        // If we have a previous fullscreen style initialized, we want to check if
        // our mode changed. If it changed and we're in fullscreen, we exit so we can
        // toggle it next time. If it changed and we're not in fullscreen we can just
        // switch the handler.
        var newStyle = mode.style(for: window)
        newStyle?.delegate = self
        old: if let oldStyle = self.fullscreenStyle {
            // If we're not fullscreen, we can nil it out so we get the new style
            if !oldStyle.isFullscreen {
                self.fullscreenStyle = newStyle
                break old
            }

            assert(oldStyle.isFullscreen)

            // We consider our mode changed if the types change (obvious) but
            // also if its nil (not obvious) because nil means that the style has
            // likely changed but we don't support it.
            if newStyle == nil || type(of: newStyle!) != type(of: oldStyle) {
                // Our mode changed. Exit fullscreen (since we're toggling anyways)
                // and then set the new style for future use
                oldStyle.exit()
                self.fullscreenStyle = newStyle

                // We're done
                return
            }

            // Style is the same.
        } else {
            // We have no previous style
            self.fullscreenStyle = newStyle
        }
        guard let fullscreenStyle else { return }

        if fullscreenStyle.isFullscreen {
            fullscreenStyle.exit()
        } else {
            fullscreenStyle.enter()
        }
    }

    /// Single-window mode: the fullscreen handler belongs to the window, so
    /// it goes with the window from workspace to workspace.
    func takeFullscreenStyle() -> FullscreenStyle? {
        let style = fullscreenStyle
        fullscreenStyle = nil
        return style
    }

    func giveFullscreenStyle(_ style: FullscreenStyle?) {
        var style: FullscreenStyle? = style ?? window.flatMap { NativeFullscreen($0) }
        style?.delegate = self
        fullscreenStyle = style
    }

    func fullscreenDidChange() {
        guard let fullscreenStyle else { return }

        // When we enter fullscreen, we want to show the update overlay so that it
        // is easily visible. For native fullscreen this is visible by showing the
        // menubar but we don't want to rely on that.
        if fullscreenStyle.isFullscreen {
            updateOverlayIsVisible = true
        } else {
            updateOverlayIsVisible = defaultUpdateOverlayVisibility()
        }

        // Always resync our appearance
        syncAppearance()
    }

    // MARK: Clipboard Confirmation

    @objc private func onConfirmClipboardRequest(notification: SwiftUI.Notification) {
        guard let target = notification.object as? Ghostty.SurfaceView else { return }
        guard target == self.focusedSurface else { return }
        guard let surface = target.surface else { return }

        // We need a window
        guard let window = self.window else { return }

        // Check whether we use non-native fullscreen
        guard let str = notification.userInfo?[Ghostty.Notification.ConfirmClipboardStrKey] as? String else { return }
        guard let state = notification.userInfo?[Ghostty.Notification.ConfirmClipboardStateKey] as? UnsafeMutableRawPointer? else { return }
        guard let request = notification.userInfo?[Ghostty.Notification.ConfirmClipboardRequestKey] as? Ghostty.ClipboardRequest else { return }

        // If we already have a clipboard confirmation view up, we ignore this request.
        // This shouldn't be possible...
        guard self.clipboardConfirmation == nil else {
            Ghostty.App.completeClipboardRequest(surface, data: "", state: state, confirmed: true)
            return
        }

        // Show our paste confirmation
        self.clipboardConfirmation = ClipboardConfirmationController(
            surface: surface,
            contents: str,
            request: request,
            state: state,
            delegate: self
        )
        window.beginSheet(self.clipboardConfirmation!.window!)
    }

    func clipboardConfirmationComplete(_ action: ClipboardConfirmationView.Action, _ request: Ghostty.ClipboardRequest) {
        // End our clipboard confirmation no matter what
        guard let cc = self.clipboardConfirmation else { return }
        self.clipboardConfirmation = nil

        // Close the sheet
        if let ccWindow = cc.window {
            window?.endSheet(ccWindow)
        }

        switch request {
        case let .osc_52_write(pasteboard):
            guard case .confirm = action else { break }
            let pb = pasteboard ?? NSPasteboard.general
            pb.declareTypes([.string], owner: nil)
            pb.setString(cc.contents, forType: .string)
        case .osc_52_read, .paste:
            let str: String
            switch action {
            case .cancel:
                str = ""

            case .confirm:
                str = cc.contents
            }

            Ghostty.App.completeClipboardRequest(cc.surface, data: str, state: cc.state, confirmed: true)
        }
    }

    // MARK: NSWindowController

    override func windowDidLoad() {
        super.windowDidLoad()

        // Everything beyond here is setting up the window
        guard let window else { return }

        observeFirstResponder(of: window)

        // We always initialize our fullscreen style to native if we can because
        // initialization sets up some state (i.e. observers). If its set already
        // somehow we don't do this.
        if fullscreenStyle == nil {
            fullscreenStyle = NativeFullscreen(window)
            fullscreenStyle?.delegate = self
        }

        // Set our update overlay state
        updateOverlayIsVisible = defaultUpdateOverlayVisibility()

        // Sync the remote machine to the window (pill + AXGhosttyMachine attr) in
        // case it was set on the controller before the window finished loading.
        if let remoteMachine, let termWindow = window as? TerminalWindow {
            termWindow.remoteMachine = remoteMachine
        }
    }

    /// Follow `window`'s first responder (nil: stop). A workspace hands the
    /// window on in single-window mode, and takes it back.
    func observeFirstResponder(of window: NSWindow?) {
        firstResponderObservation = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.publishFocusedPane() }
        }
    }

    func defaultUpdateOverlayVisibility() -> Bool {
        guard let window else { return true }

        // No titlebar we always show the update overlay because it can't support
        // updates in the titlebar
        guard window.styleMask.contains(.titled) else {
            return true
        }

        // If it's a non terminal window we can't trust it has an update accessory,
        // so we always want to show the overlay.
        guard let window = window as? TerminalWindow else {
            return true
        }

        // Show the overlay if the window isn't.
        return !window.supportsUpdateAccessory
    }

    // MARK: NSWindowDelegate

    // This is called when performClose is called on a window (NOT when close()
    // is called directly). performClose is called primarily when UI elements such
    // as the "red X" are pressed.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // We must have a window. Is it even possible not to?
        guard let window = self.window else { return true }

        // If we have no surfaces, close.
        if surfaceTree.isEmpty { return true }

        // If we already have an alert, continue with it
        guard alert == nil else { return false }

        // If our surfaces don't require confirmation, close. A live REMOTE
        // session requires it even when idle — closing it ends a process on
        // another machine (see `disconnectableViews`).
        let disconnect = disconnectOffer
        if !surfaceTree.contains(where: { $0.needsConfirmQuit }) && disconnect.isEmpty {
            return true
        }

        // We require confirmation, so show an alert as long as we aren't already.
        confirmClose(
            messageText: "Close Terminal?",
            informativeText: "The terminal still has a running process. If you close the terminal the process will be killed.",
            disconnect: disconnect
        ) {
            window.close()
        }

        return false
    }

    /// Whether `pane` is currently a leaf of some OTHER live window's tree.
    ///
    /// Such a pane was not closed by this window — it was MOVED OUT of it, by
    /// a rearrange drag that took the window's last pane and so emptied it.
    /// Marking it CLOSE-on-free would terminate the agent session of a pane
    /// the user is still looking at.
    ///
    /// This has to be a check rather than a flag, because the closing window's
    /// own `surfaceTree` still contains the departed pane:
    /// `TerminalController.replaceSurfaceTree` short-circuits an empty tree
    /// straight into `closeTabImmediately()` and returns WITHOUT assigning it,
    /// so what is iterated above is the tree as it was before the last pane
    /// left.
    private func isAliveInAnotherWindow(_ pane: PaneView) -> Bool {
        Self.everyController.contains { controller in
            controller !== self && controller.surfaceTree.contains(where: { $0 === pane })
        }
    }

    /// True once this controller's window has closed. A closed window is
    /// supposed to be freed, but whatever still references it (an undo
    /// registration for the length of the undo window; sometimes something
    /// the memory tools cannot name, see docs/reference/memory.md) keeps the
    /// controller, its tree and its panes alive and in `NSApp.windows`. So
    /// the close itself is what counts: a closed window is not listed or
    /// found by name, its tree does not keep a pane "in a window", and its
    /// terminals are released on the close's clock (`windowWillClose`).
    private(set) var windowHasClosed = false

    /// The window was closed by a path that knows it is gone whatever
    /// `windowWillClose` saw — a forced close, which takes a confirmation
    /// sheet down on its way and so closes while one is still attached.
    func noteWindowClosed() {
        windowHasClosed = true
    }

    /// How long past the undo's expiry a closed window is given to be freed
    /// before its terminals are released from under it.
    static let heldClosedWindowGrace: TimeInterval = 2

    /// See `windowWillClose`: this controller's window closed, the close can
    /// no longer be undone, and the controller is still here.
    private func releaseTerminalsOfHeldClosedWindow() {
        guard windowHasClosed else { return }
        for pane in surfaceTree where !isAliveInAnotherWindow(pane) {
            pane.surfaceView?.releaseClosedSurface()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        didClose(window: window)
    }

    /// Everything a window's close means for what it holds, whether it had
    /// a window of its own (`windowWillClose`) or was a parked workspace
    /// closed with none (`window` nil; single-window mode).
    func didClose(window: NSWindow?) {
        // Not while a confirmation sheet is up: AppKit announces the close
        // even then, but the sheet holds the window open, still waiting to
        // be answered (`+close` reports it, `+close --force` takes it down).
        // Calling that window closed hid it from the very commands that can
        // deal with it.
        windowHasClosed = window?.attachedSheet == nil

        // A closed window is freed once its close can no longer be undone,
        // and its terminals with it. If something still holds the window by
        // then, free the terminals anyway — their processes or agent
        // sessions — rather than leave every shell in it running for as long
        // as the object lives. Only then: a window freed on time must take
        // the ordinary path untouched, so this looks a little after the undo
        // has expired, and finds nothing to do unless the controller is
        // still alive. An undone close has put the panes in a new window's
        // tree, which is checked. Not at quit or sign-out, where the
        // sessions are kept for restore and the process is going away.
        do {
            let delegate = NSApp.delegate as? AppDelegate
            if delegate?.isQuitting != true && delegate?.isSigningOut != true {
                let delay = undoExpiration.timeInterval + Self.heldClosedWindowGrace
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.releaseTerminalsOfHeldClosedWindow()
                }
            }
        }

        // User-initiated window/tab close (NOT app quit, NOT sign-out): the
        // agent sessions of every pane in this window must actually END —
        // mark them CLOSE-on-free. Quit and sign-out keep sessions alive for
        // restore (same gate as the manifest-entry removal below). If the
        // close is undone, the restore path re-adopts the views into a tree
        // and clears the intent.
        do {
            let delegate = NSApp.delegate as? AppDelegate
            if delegate?.isQuitting != true && delegate?.isSigningOut != true {
                for view in surfaceTree where !isAliveInAnotherWindow(view) {
                    view.setSessionCloseIntent(true)
                }
            }
        }

        // WP-D1: cancel any in-flight reconnect retry loop and stop observing
        // link-state changes — the window is going away.
        remoteReconnectGeneration += 1
        if let remoteLinkObserver {
            NotificationCenter.default.removeObserver(remoteLinkObserver)
            self.remoteLinkObserver = nil
        }

        // WP-D2: a clean close (user closed the window, or the remote child
        // exited) removes this window from the remote-session restore
        // manifest. App QUIT must NOT — the agent keeps detached sessions
        // alive (detach ≠ terminate), so entries left behind at quit are
        // re-attached on the next launch. Sign-OUT likewise must not: it
        // closes account-backed windows with `isSigningOut` set
        // (`AppDelegate.relayAccountDidSignOut()`) so a later sign-in can
        // restore them through the same manifest replay.
        if let entryID = remoteManifestEntryID {
            let delegate = NSApp.delegate as? AppDelegate
            if delegate?.isQuitting != true && delegate?.isSigningOut != true {
                RemoteSessionManifest.shared.remove(entryID)
            } else {
                // Preserved for restore: make sure the entry carries the
                // window's final user-set title. The `titleOverride` didSet
                // already keeps this in sync on every rename, so this is a
                // last-moment belt-and-braces sync at the preservation point.
                RemoteSessionManifest.shared.updateWindowTitle(
                    entryID, windowTitle: titleOverride)
            }
        }

        // Session persistence (T05): same contract for local agent-backed
        // windows — a clean close removes the layout entry, an app quit
        // preserves it for the T06 launch restore. (Sign-out doesn't apply:
        // local-agent windows aren't account-backed.) No full re-sync here:
        // during a quit, sibling tabs are already closing, so live tab-group
        // state is unreliable — `flushPendingSyncs` at quit-begin captured
        // the faithful snapshot; only the title is belt-and-braces synced.
        if let entryID = sessionLayoutEntryID {
            if (NSApp.delegate as? AppDelegate)?.isQuitting != true {
                SessionLayoutManifest.shared.remove(entryID)

                // Surviving tabs of this window's group have a changed
                // membership (`tabGroupID`/`tabIndex`) but get no sync
                // trigger of their own — and by now AppKit has already
                // detached this window from the shared group (seen live:
                // `window.tabGroup` here is a solo group of just the closing
                // window), so the siblings can't be found through it.
                // Refresh every other persistent window instead; the sync
                // is a no-op for entries whose snapshot didn't change.
                for otherController in Self.everyController
                where otherController !== self && otherController.sessionLayoutEntryID != nil {
                    SessionLayoutManifest.shared.scheduleSync(otherController)
                }

                // Non-destructive agent upgrade (idle trigger): closing the last
                // persistent WINDOW is only a hint that the agent may now be idle,
                // never proof — pinned sessions outlive the viewer by design, so
                // the refresh asks the agent's own roster before it restarts
                // anything. Deferred so this close fully settles first.
                let otherPersistent = TerminalController.all.contains {
                    $0 !== self && $0.sessionLayoutEntryID != nil
                }
                if !otherPersistent {
                    DispatchQueue.main.async {
                        LocalAgentManager.shared.refreshLocalAgentIfStale(
                            reason: "last persistent window closed")
                    }
                }
            } else {
                SessionLayoutManifest.shared.updateWindowTitle(
                    entryID, windowTitle: titleOverride)
            }
        }

        // Emit a final bell-state transition so any observers can clear state
        // without separately tracking NSWindow lifecycle events.
        if bell {
            bell = false
            NotificationCenter.default.post(
                name: .terminalWindowBellDidChangeNotification,
                object: self,
                userInfo: [Notification.Name.terminalWindowHasBellKey: false]
            )
        }

        // I don't know if this is required anymore. We previously had a ref cycle between
        // the view and the window so we had to nil this out to break it but I think this
        // may now be resolved. We should verify that no memory leaks and we can remove this.
        window?.contentView = nil

        // Make sure we clean up all our undos
        (window?.undoManager ?? undoManager)?.removeAllActions(withTarget: self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The pane sidebar shows what changed in other windows meanwhile,
        // and this window's own selection in place of a clicked row's.
        paneSidebarState.catchUp()
        paneSidebarState.shared.clearClicked(
            windowID: paneSidebarState.windowID, panes: Set(surfaceTree.map(\.id)))

        // Closing the window's last other tab makes it key again.
        collapseForcedTabBarIfAlone()

        // If when we become key our first responder is the window itself, then we
        // want to move focus to our focused terminal surface. This works around
        // various weirdness with moving surfaces around.
        if let window, window.firstResponder == window, let focusedSurface {
            // Never into a strip: the remembered surface may have been
            // minimized while the caret was elsewhere.
            let pane = surfaceTree.first { $0.surfaceView === focusedSurface }.map { paneOnShow($0) }
            DispatchQueue.main.async {
                if let pane {
                    Ghostty.moveFocus(to: pane)
                } else {
                    Ghostty.moveFocus(to: focusedSurface)
                }
            }
        }

        // Becoming key can race with responder updates when activating a window.
        // Sync on the next runloop so split focus has settled first.
        DispatchQueue.main.async {
            self.syncFocusToSurfaceTree()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // When the color panel is open, the terminal should still appear focused
        // so the user sees accurate colors while picking.
        if NSColorPanel.sharedColorPanelExists && NSColorPanel.shared.isVisible {
            return
        }

        // Becoming/losing key means we have to notify our surface(s) that we have focus
        // so things like cursors blink, pty events are sent, etc.
        self.syncFocusToSurfaceTree()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateSeen()
    }

    @objc private func windowInUseDidChange(_ notification: Notification) {
        guard let changed = notification.object as? NSWindow, let window else { return }
        if changed === window || (window.tabGroup?.windows.contains(changed) ?? false) {
            updateSeen()
        }
    }

    /// Tell the window's terminals whether they can be seen — a hidden one
    /// neither builds nor draws frames (`renderer.Thread`) and gives back its
    /// render targets (docs/reference/memory.md) — and land a title held
    /// back while hidden: this window's, and its tab group's, whose labels
    /// are in its tab bar.
    ///
    /// Seen is the window being on screen AND the pane being on show in it:
    /// a stashed pane stays mounted at full size at zero opacity, and a pane
    /// behind a zoomed one is out of the view tree, so without the second
    /// half each drew every frame of its output into targets no one looks
    /// at. Runs on every tree change too (`surfaceTreeDidChange`), so a pane
    /// stashed, brought back or moved in starts out right.
    func updateSeen() {
        guard !isParked else {
            for view in surfaceTree { view.surfaceView?.setRendererVisible(false) }
            return
        }
        guard let window else { return }
        let visible = WindowInUse.isOnScreen(window)
        // Stashed panes and the tabs behind their group's active one.
        let stashed = surfaceTree.hiddenIDs
        let zoomed = surfaceTree.zoomed.map { Set($0.leaves().map(\.id)) }
        for view in surfaceTree {
            let shown = !stashed.contains(view.id) && (zoomed?.contains(view.id) ?? true)
            // Passes on changes only: this runs on every tree change.
            view.surfaceView?.setRendererVisible(visible && shown)
        }

        if Self.titleIsSeen(window) {
            for member in window.tabGroup?.windows ?? [window] {
                (member.windowController as? BaseTerminalController)?.applyPendingWindowTitle()
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        windowFrameDidChange()
    }

    func windowDidMove(_ notification: Notification) {
        windowFrameDidChange()
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        guard let appDelegate = NSApplication.shared.delegate as? AppDelegate else { return nil }
        return appDelegate.undoManager
    }

    // MARK: Remote Reconnect (WP-D1)

    /// Backoff delays (seconds) before each reconnect attempt: ~30s total
    /// across 5 attempts, per remote-machines spec §5.1 (jitter omitted — a
    /// single GUI client retrying one host doesn't need thundering-herd
    /// protection).
    private static let remoteReconnectDelays: [TimeInterval] = [1, 2, 4, 8, 15]

    /// (Re)bind the transport link-state observer to the CURRENT
    /// `remoteConnection`. Called from `remoteConnection`'s didSet, so a
    /// reconnect swap automatically stops listening to the dead connection and
    /// starts listening to its replacement.
    private func bindRemoteConnectionStateObserver() {
        if let remoteLinkObserver {
            NotificationCenter.default.removeObserver(remoteLinkObserver)
            self.remoteLinkObserver = nil
        }
        guard let connection = remoteConnection else { return }
        // This window is (now) remote: make sure the app-wide network path
        // monitor is running so `networkPathDidBecomeSatisfied` can fire.
        NetworkPathMonitor.shared.start()
        remoteLinkObserver = NotificationCenter.default.addObserver(
            forName: .ghosttyRemoteConnectionLinkDidChange,
            object: connection,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let connection = notification.object as? RemoteConnection else { return }
            self.remoteLinkStateDidChange(connection)
        }
        // Evaluate the CURRENT state too: a link that dropped before this
        // controller adopted the connection (its transition already fired, or
        // was seeded at RemoteConnection init) would otherwise never be seen.
        if connection.linkState != .connected {
            DispatchQueue.main.async { [weak self] in
                guard let self, connection === self.remoteConnection else { return }
                self.remoteLinkStateDidChange(connection)
            }
        }
    }

    /// The transport link state changed on this window's connection (main
    /// thread). Maps the Zig FSM (spec §5.1) onto the per-window reconnect
    /// state machine:
    ///
    ///   connected ──link drops──► reconnecting(1..N) ──dial+re-ATTACH ok──► connected
    ///                                    │
    ///                                    ├─ retries exhausted ─► disconnected (window kept)
    ///                                    └─ session gone/evicted ─► disconnected
    private func remoteLinkStateDidChange(_ connection: RemoteConnection) {
        guard connection === remoteConnection else { return }
        // Local-agent windows (session persistence, T12e) do NOT use the
        // per-window remote reconnect ladder: it re-dials the loopback
        // `Machine` over TCP (there is no port — the local transport is a
        // 0600 UDS) and, even if it dialed, `completeRemoteReconnect`
        // collapses the window to a single ROOT pane, losing the split
        // topology. Local link-drop recovery is instead centralized in
        // `LocalAgentManager` → `AppDelegate.recoverSessionLayoutInPlace`,
        // which re-dials the launchd-restarted agent ONCE for all windows and
        // rebuilds each window's FULL split tree in place (re-ATTACH +
        // auto-RELAUNCH). The machine pill is hidden for `isLocalMachine`, so
        // there is no per-window UI to drive here either.
        if connection.machine.isLocalMachine { return }
        // This is the FIRST line read when tracing a reconnect: it must persist
        // (.warning maps to OSLog error level) and be readable — os_log redacts
        // string interpolation by default, so every field is tagged .public
        // (link/window state, self-healable, machine name, session id are not
        // secrets and must be greppable in `log show`).
        Ghostty.logger.warning(
            "remote reconnect: link=\(String(describing: connection.linkState), privacy: .public) window-state=\(String(describing: self.remoteConnectionState), privacy: .public) selfHealable=\(self.remoteDisconnectMaySelfHeal, privacy: .public) machine=\(connection.machine.name, privacy: .public) session=\(self.currentRemoteSessionID() ?? "-", privacy: .public)")

        // Debug-only: force a real reconnect SWAP on the next transport wobble
        // (see debug hook docs on `debugShouldFailReconnectSwap`). A loopback
        // agent's ORIGINAL connection self-recovers before any replacement dial
        // completes, so a plain freeze/thaw never exercises the swap path; this
        // abandons the original and dials a replacement immediately.
        if Self.debugShouldForceReconnectSwap(),
           !debugForcingReconnectSwap,
           case .connected = remoteConnectionState,
           connection.linkState != .connected {
            debugForcingReconnectSwap = true
            Ghostty.logger.warning(
                "remote reconnect: debug force-swap hook armed; abandoning original connection machine=\(connection.machine.name, privacy: .public) session=\(self.currentRemoteSessionID() ?? "-", privacy: .public)")
            beginRemoteReconnect()
            return
        }

        switch connection.linkState {
        case .connected, .degraded:
            // A forced swap is in flight (debug hook): ignore the abandoned
            // original's self-recovery so it can't cancel the replacement dial.
            if debugForcingReconnectSwap { break }
            // The link recovered on its own (a heartbeat blip, or a frozen
            // agent thawing after we exhausted retries — possible only while
            // the transport is still alive). Cancel any retry loop. A
            // self-healable `.disconnected` (agent unreachable, window kept)
            // also recovers here: the surfaces still ride THIS connection, so
            // a genuine link-up transition means the window works again.
            switch remoteConnectionState {
            case .reconnecting:
                remoteReconnectGeneration += 1
                remoteConnectionState = .connected
                // A genuine link recovery (no swap involved): clear the
                // poisoned-session circuit breaker so unrelated future wobbles
                // start counting from a clean slate.
                remoteQuickSwapDeaths = 0
                remoteSwapCompletedAt = nil
            case .disconnected where remoteDisconnectMaySelfHeal:
                remoteReconnectGeneration += 1
                remoteConnectionState = .connected
                remoteQuickSwapDeaths = 0
                remoteSwapCompletedAt = nil
            default:
                break
            }
        case .reconnecting, .reattaching:
            beginRemoteReconnect()
        case .dead:
            // Evicted (another client stole the session, §5.3) or the session
            // is gone: terminal. Keep the window, mark it clearly, stop.
            remoteReconnectGeneration += 1
            remoteDisconnectMaySelfHeal = false
            remoteConnectionState = .disconnected
        }
    }

    /// A device was renamed on the relay account (WP-C2). If this window runs
    /// on that device, adopt the new display name: the stored `Machine` (and
    /// the shared connection's snapshot, which new tabs/splits inherit) get the
    /// fresh `name`/`hostname`, and the `remoteMachine` didSet chain refreshes
    /// the titlebar pill, the window-title suffix, and posts the accessibility
    /// value-changed notification for `AXGhosttyMachine` consumers (ztabby).
    @objc private func ghosttyMachineDidRename(_ notification: Notification) {
        guard let renamed = notification.userInfo?[
            MachineRegistry.renamedMachineKey] as? Machine,
              let deviceID = renamed.deviceID else { return }

        // Keep the shared connection's machine snapshot fresh so surfaces
        // opened AFTER the rename (tabs/splits inheriting the connection)
        // start with the new name.
        if let connection = remoteConnection,
           connection.machine.deviceID == deviceID {
            var updated = connection.machine
            if !updated.namePinned { updated.name = renamed.name }
            updated.hostname = renamed.hostname ?? updated.hostname
            connection.updateMachine(updated)
        }

        guard var machine = remoteMachine, machine.deviceID == deviceID else { return }
        // An explicit caller-supplied label (IPC `+new-remote-window
        // --name=mx`) is INTENTIONAL and wins over account renames: the
        // window keeps "mx" while only the agent-reported hostname refreshes
        // (it feeds local-machine pill suppression). Chooser-opened and
        // manifest-restored windows are not pinned and adopt the new name.
        if !machine.namePinned { machine.name = renamed.name }
        machine.hostname = renamed.hostname ?? machine.hostname
        // didSet publishes to the TerminalWindow (pill + AXGhosttyMachine +
        // AX valueChanged post) and re-applies the window title.
        remoteMachine = machine
    }

    /// Kick off the reconnect retry loop: capture the re-ATTACH target (the
    /// window's root pane's agent session UUID — the pane object outlives the
    /// dead transport), then dial + liveness-probe + re-`ATTACH` with backoff
    /// off the main thread. No-op if a loop is already running or the window
    /// is already disconnected/closing.
    private func beginRemoteReconnect() {
        guard case .connected = remoteConnectionState else { return }
        guard let connection = remoteConnection, window != nil else { return }
        // Don't fight app termination: quit closes the transport deliberately;
        // detached sessions are re-attached by WP-D2 restore on next launch.
        if (NSApp.delegate as? AppDelegate)?.isQuitting == true { return }

        // Prefer the live session id straight off the surface; fall back to
        // the WP-D2 restore manifest entry for this window.
        guard let sessionID = currentRemoteSessionID() ?? manifestSessionID() else {
            // Nothing to re-attach to (the session id never resolved).
            remoteDisconnectMaySelfHeal = false
            remoteConnectionState = .disconnected
            return
        }

        // Poisoned-session circuit breaker. If we get here shortly after a
        // reconnect swap completed, that swap's link just died: the dial and
        // the liveness probe keep "succeeding" but every ATTACH onto the
        // session kills the connection (seen live with a stale session from an
        // older client build). Without this, the ladder loops dial, probe,
        // swap, die every ~2.4s forever. Count consecutive quick deaths; at
        // the limit, stop the fast ladder and go terminal (red pill, user
        // action to recover). A swap whose link survived past the window is a
        // genuine recovery and resets the count.
        if let swapAt = remoteSwapCompletedAt {
            remoteSwapCompletedAt = nil // judge each swap at most once
            if Date().timeIntervalSince(swapAt) < Self.remoteSwapPoisonWindow {
                remoteQuickSwapDeaths += 1
            } else {
                remoteQuickSwapDeaths = 0
            }
            if remoteQuickSwapDeaths >= Self.remoteSwapPoisonLimit {
                Ghostty.logger.error(
                    "remote reconnect: session poisoned, \(self.remoteQuickSwapDeaths, privacy: .public) consecutive swaps died within \(Int(Self.remoteSwapPoisonWindow), privacy: .public)s of completing; stopping fast reconnect, disconnected (terminal) machine=\(connection.machine.name, privacy: .public) session=\(sessionID, privacy: .public)")
                remoteQuickSwapDeaths = 0
                remoteReconnectGeneration += 1
                remoteDisconnectMaySelfHeal = false
                remoteConnectionState = .disconnected
                return
            }
        }

        remoteReconnectGeneration += 1
        remoteConnectionState = .reconnecting(attempt: 1)
        scheduleRemoteReconnectAttempt(
            1,
            generation: remoteReconnectGeneration,
            machine: connection.machine,
            sessionID: sessionID)
    }

    /// The system finished a FULL wake (`NSWorkspace.didWakeNotification` —
    /// dark wakes don't post it). A reconnect that ran during sleep or a dark
    /// wake may have burned its retry budget (agent unreachable mid-sleep) or
    /// aborted its swap (surface alloc fails with the display off); with power
    /// back, don't wait out backoff timers or the slow re-dial cadence — reset
    /// and kick a fresh attempt immediately.
    @objc private func workspaceDidWake(_ notification: Notification) {
        kickRemoteReconnect(reason: "full wake")
    }

    /// The network path went unsatisfied → satisfied (`NetworkPathMonitor`):
    /// Wi-Fi re-associated after lid-open, cable plugged back in, VPN up.
    /// Same treatment as a full wake — conditions just changed for the
    /// better, so don't wait out timers.
    @objc private func networkPathDidBecomeSatisfied(_ notification: Notification) {
        kickRemoteReconnect(reason: "network path restored")
    }

    /// Reset the backoff and kick an immediate reconnect attempt, if this
    /// window is in a recoverable degraded tier (retrying, or disconnected
    /// but self-healable). Terminal disconnects (session gone, evicted,
    /// signed out) are NOT kicked — retrying can't fix those; the titlebar
    /// Reconnect button (`manualRemoteReconnect`) is the way back.
    private func kickRemoteReconnect(reason: String) {
        switch remoteConnectionState {
        case .reconnecting:
            break
        case .disconnected where remoteDisconnectMaySelfHeal:
            break
        default:
            return
        }
        guard let connection = remoteConnection, window != nil else { return }
        guard let sessionID = currentRemoteSessionID() ?? manifestSessionID() else { return }
        Ghostty.logger.warning(
            "remote reconnect: \(reason, privacy: .public); resetting backoff, kicking attempt machine=\(connection.machine.name, privacy: .public) session=\(sessionID, privacy: .public)")
        // Bump cancels any pending backoff attempt / background re-dial probe.
        remoteReconnectGeneration += 1
        remoteConnectionState = .reconnecting(attempt: 1)
        scheduleRemoteReconnectAttempt(
            1,
            generation: remoteReconnectGeneration,
            machine: connection.machine,
            sessionID: sessionID)
    }

    /// The user clicked the titlebar "Reconnect" pill on a disconnected
    /// window: reset every breaker and dial immediately. Unlike the automatic
    /// ladder this runs from ANY disconnected tier (terminal included), and —
    /// when the agent answers but the session is gone (idle-TTL reaped, agent
    /// restarted) — falls back to opening a FRESH shell on the same machine
    /// in this window. Replacing the dead grid with a new shell is only okay
    /// because the user explicitly asked; automatic reconnects never do this.
    func manualRemoteReconnect() {
        guard case .disconnected = remoteConnectionState else { return }
        guard let machine = remoteConnection?.machine ?? remoteMachine,
              window != nil else { return }
        if (NSApp.delegate as? AppDelegate)?.isQuitting == true { return }

        let sessionID = currentRemoteSessionID() ?? manifestSessionID()
        Ghostty.logger.warning(
            "remote reconnect: manual reconnect requested machine=\(machine.name, privacy: .public) session=\(sessionID ?? "-", privacy: .public)")
        // A manual retry starts from a clean slate: forget quick-death
        // (poisoned-session) history so the breaker judges fresh evidence.
        remoteQuickSwapDeaths = 0
        remoteSwapCompletedAt = nil
        remoteReconnectGeneration += 1
        remoteConnectionState = .reconnecting(attempt: 1)
        scheduleRemoteReconnectAttempt(
            1,
            generation: remoteReconnectGeneration,
            machine: machine,
            sessionID: sessionID,
            freshSessionOnGone: true,
            immediate: true)
    }

    /// The outcome of one dial+probe cycle (`dialAndProbeRemote`), delivered on
    /// the main thread with the generation already validated.
    private enum RemoteProbeOutcome {
        /// The agent answered and the session is alive (or no probe was
        /// requested): `handle` is a fresh, handshaked connection the
        /// receiver now owns (swap or free it).
        case sessionAlive(ghostty_remote_connection_t)
        /// The agent answered but the session is gone (restart / TTL).
        /// `handle` is the fresh, handshaked connection — the receiver now
        /// owns it (a manual reconnect reuses it for a fresh-shell swap;
        /// automatic paths free it and go terminal).
        case sessionGone(ghostty_remote_connection_t)
        /// The dial failed (unreachable, handshake timeout, 401, ...).
        case unreachable
        /// Relay machine with no bearer token (signed out): terminal until
        /// sign-in restores the window.
        case signedOut
    }

    /// One dial + liveness-probe cycle against `machine` for `sessionID`:
    /// resolve the relay bearer (WP-B2 seam), dial a REPLACEMENT connection
    /// off-main (bounded by the Zig-side handshake deadline), `GET_CWD`-probe
    /// the session (bounded), then deliver the outcome on the main thread.
    /// A nil `sessionID` skips the probe (a bare dial — the manual
    /// fresh-session path has nothing to re-attach to).
    /// A stale `generation` (cancelation: window closed, link recovered, newer
    /// loop) silently frees whatever was dialed and never calls `outcome`.
    private func dialAndProbeRemote(
        generation: Int,
        machine: Machine,
        sessionID: String?,
        outcome: @escaping (BaseTerminalController, RemoteProbeOutcome) -> Void
    ) {
        Task { @MainActor [weak self] in
            // Resolve the relay bearer BEFORE hopping to the dial thread
            // (resolution may await a token refresh; the dial thread stays
            // purely blocking C calls).
            let token: String?
            if machine.isRelay {
                token = await RelayAccount.resolveToken()
            } else {
                token = ""
            }
            guard let self, generation == self.remoteReconnectGeneration else { return }
            guard let token else {
                outcome(self, .signedOut)
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                // Dial + probe are blocking; never on the main thread.
                let handle = Self.dialRemoteMachine(machine, relayToken: token)
                var sessionAlive = false
                if let handle {
                    if let sessionID {
                        let cwd = sessionID.withCString { cSid in
                            Ghostty.AllocatedString(
                                ghostty_remote_connection_query_cwd_timeout(
                                    handle, cSid, 5000)).string
                        }
                        sessionAlive = !cwd.isEmpty
                    } else {
                        // No session to probe: the dial itself is the answer.
                        sessionAlive = true
                    }
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.remoteReconnectGeneration else {
                        // Canceled while dialing: don't leak the connection.
                        if let handle { ghostty_remote_connection_free(handle) }
                        return
                    }
                    if let handle, sessionAlive {
                        outcome(self, .sessionAlive(handle))
                    } else if let handle {
                        outcome(self, .sessionGone(handle))
                    } else {
                        outcome(self, .unreachable)
                    }
                }
            }
        }
    }

    /// Schedule reconnect attempt `attempt` (1-based) after its backoff delay.
    /// Each attempt dials a REPLACEMENT connection off-main, liveness-probes
    /// the session (`GET_CWD`, bounded), and either completes the reconnect,
    /// gives up (session gone / retries exhausted → slow background re-dial),
    /// or schedules the next attempt. A stale `generation` (cancelation:
    /// window closed, link recovered, newer loop) makes any stage no-op and
    /// free what it dialed.
    ///
    /// `sessionID` nil means there is nothing to re-attach to (manual
    /// reconnect on a window whose session id never resolved): the dial is
    /// bare and a success opens a fresh shell. `freshSessionOnGone` is the
    /// manual-reconnect fallback — when the agent answers but the session is
    /// gone, swap onto a FRESH shell instead of going terminal (automatic
    /// paths must never do this; see `manualRemoteReconnect`). `immediate`
    /// skips the first attempt's backoff delay (a click should dial NOW).
    private func scheduleRemoteReconnectAttempt(
        _ attempt: Int,
        generation: Int,
        machine: Machine,
        sessionID: String?,
        freshSessionOnGone: Bool = false,
        immediate: Bool = false
    ) {
        let delay = (immediate && attempt == 1) ? 0 : Self.remoteReconnectDelays[
            min(attempt, Self.remoteReconnectDelays.count) - 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.remoteReconnectGeneration else { return }

            // Display asleep (system sleep / dark wake): don't dial — the
            // swap can't build its surface anyway (see displayIsAsleep).
            // Re-park this same attempt; a real wake kicks a fresh ladder.
            if Self.displayIsAsleep {
                Ghostty.logger.info(
                    "remote reconnect: display asleep; deferring attempt \(attempt, privacy: .public) machine=\(machine.name, privacy: .public)")
                self.scheduleRemoteReconnectAttempt(
                    attempt,
                    generation: generation,
                    machine: machine,
                    sessionID: sessionID,
                    freshSessionOnGone: freshSessionOnGone)
                return
            }

            self.remoteConnectionState = .reconnecting(attempt: attempt)

            self.dialAndProbeRemote(
                generation: generation,
                machine: machine,
                sessionID: sessionID
            ) { controller, outcome in
                // A forced swap (debug hook) has reached its dial outcome; the
                // replacement is now committing or retrying, so drop the
                // original-recovery suppression regardless of branch.
                controller.debugForcingReconnectSwap = false
                switch outcome {
                case .sessionAlive(let handle):
                    if controller.completeRemoteReconnect(
                        handle: handle, machine: machine, sessionID: sessionID) { return }
                    // Swap-create failed (surface init — e.g. dark-wake OOM):
                    // the old grid is kept; treat exactly like `.unreachable`.
                    controller.remoteReconnectAttemptFailed(
                        attempt,
                        generation: generation,
                        machine: machine,
                        sessionID: sessionID,
                        freshSessionOnGone: freshSessionOnGone)
                case .sessionGone(let handle):
                    if freshSessionOnGone {
                        // Manual reconnect and the session is gone (idle-TTL
                        // reaped / agent restarted): the user explicitly asked
                        // for this window back, so reuse the dialed connection
                        // for a FRESH shell on the same machine.
                        Ghostty.logger.warning(
                            "remote reconnect: manual reconnect, session gone machine=\(machine.name, privacy: .public) session=\(sessionID ?? "-", privacy: .public); opening fresh session")
                        if controller.completeRemoteReconnect(
                            handle: handle, machine: machine, sessionID: nil) { return }
                        // Fresh-shell swap-create failed: retry like unreachable.
                        controller.remoteReconnectAttemptFailed(
                            attempt,
                            generation: generation,
                            machine: machine,
                            sessionID: sessionID,
                            freshSessionOnGone: freshSessionOnGone)
                        return
                    }
                    // Automatic reconnect: retrying won't bring the session
                    // back. Keep the window, mark it. Terminal (the titlebar
                    // Reconnect button is the way back).
                    ghostty_remote_connection_free(handle)
                    Ghostty.logger.error(
                        "remote reconnect: session gone machine=\(machine.name, privacy: .public) session=\(sessionID ?? "-", privacy: .public) attempt=\(attempt, privacy: .public); disconnected (terminal)")
                    controller.remoteDisconnectMaySelfHeal = false
                    controller.remoteConnectionState = .disconnected
                case .signedOut:
                    // Signed out: terminal until sign-in restores the window
                    // (reconnect never alerts; the manifest entry is kept).
                    Ghostty.logger.error(
                        "remote reconnect: signed out machine=\(machine.name, privacy: .public) session=\(sessionID ?? "-", privacy: .public) attempt=\(attempt, privacy: .public); disconnected (terminal until sign-in)")
                    controller.remoteDisconnectMaySelfHeal = false
                    controller.remoteConnectionState = .disconnected
                case .unreachable:
                    controller.remoteReconnectAttemptFailed(
                        attempt,
                        generation: generation,
                        machine: machine,
                        sessionID: sessionID,
                        freshSessionOnGone: freshSessionOnGone)
                }
            }
        }
    }

    /// Attempt `attempt` failed without a terminal verdict (agent unreachable,
    /// or the reconnect swap couldn't build its replacement surface): schedule
    /// the next backoff attempt, or — budget exhausted — drop to the truthful
    /// red pill and arm the slow background re-dial. The window's own
    /// connection keeps heartbeating underneath (its transport may self-heal,
    /// e.g. a frozen agent thaws — see remoteLinkStateDidChange).
    private func remoteReconnectAttemptFailed(
        _ attempt: Int,
        generation: Int,
        machine: Machine,
        sessionID: String?,
        freshSessionOnGone: Bool = false
    ) {
        guard attempt < Self.remoteReconnectDelays.count else {
            Ghostty.logger.error(
                "remote reconnect: retries exhausted machine=\(machine.name, privacy: .public) session=\(sessionID ?? "-", privacy: .public) attempt=\(attempt, privacy: .public); disconnected (self-healable\(sessionID != nil ? ", background re-dial armed" : "", privacy: .public))")
            remoteDisconnectMaySelfHeal = true
            remoteConnectionState = .disconnected
            // The slow background probe only ever RE-ATTACHes: a fresh-shell
            // fallback firing minutes after the click would be a surprise, so
            // the manual fresh-session intent dies with the fast ladder (the
            // Reconnect button stays available). No session, no probe.
            if let sessionID {
                scheduleRemoteRedialProbe(
                    generation: generation,
                    machine: machine,
                    sessionID: sessionID)
            }
            return
        }
        scheduleRemoteReconnectAttempt(
            attempt + 1,
            generation: generation,
            machine: machine,
            sessionID: sessionID,
            freshSessionOnGone: freshSessionOnGone)
    }

    /// Cadence for the slow background re-dial that keeps running after the
    /// fast retry budget is exhausted (window kept, red pill): base interval
    /// plus jitter, forever, until the window closes / the link self-heals /
    /// a probe succeeds / the session is confirmed gone.
    private static let remoteRedialInterval: TimeInterval = 45

    /// True while the display is asleep (system sleep or a dark wake).
    /// Reconnect dials are pointless then and actively harmful: the swap's
    /// `ghostty_surface_new` needs Metal/IOSurface allocations that fail with
    /// the display off (observed live: OutOfMemory → an all-night
    /// dial/probe/swap-fail loop, each cycle also tearing down a connection —
    /// thread joins — on the main thread). Attempts are deferred while this
    /// is true; the full-wake kick (`workspaceDidWake`) restarts them
    /// immediately on a real wake.
    private static var displayIsAsleep: Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// Schedule the next background re-dial probe. Unlike the fast attempts,
    /// this NEVER touches the pill on failure — the window stays truthfully
    /// red "disconnected" until a probe actually finds the agent AND the
    /// session, at which point the normal reconnect swap completes and turns
    /// it green. Canceled by any generation bump (window closed, link
    /// self-healed, sign-out, a fresh reconnect loop).
    private func scheduleRemoteRedialProbe(
        generation: Int,
        machine: Machine,
        sessionID: String
    ) {
        let delay = Self.remoteRedialInterval + TimeInterval.random(in: 0...15)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.remoteReconnectGeneration else { return }
            // Only while still in the self-healable disconnected tier.
            guard case .disconnected = self.remoteConnectionState,
                  self.remoteDisconnectMaySelfHeal else { return }

            // Display asleep (system sleep / dark wake): skip this probe —
            // the swap can't build its surface anyway (see displayIsAsleep).
            // Keep the cadence; a real wake kicks an immediate attempt.
            if Self.displayIsAsleep {
                Ghostty.logger.info(
                    "remote reconnect: display asleep; deferring background re-dial machine=\(machine.name, privacy: .public)")
                self.scheduleRemoteRedialProbe(
                    generation: generation,
                    machine: machine,
                    sessionID: sessionID)
                return
            }

            self.dialAndProbeRemote(
                generation: generation,
                machine: machine,
                sessionID: sessionID
            ) { controller, outcome in
                switch outcome {
                case .sessionAlive(let handle):
                    Ghostty.logger.warning(
                        "remote reconnect: background re-dial probe succeeded machine=\(machine.name, privacy: .public) session=\(sessionID, privacy: .public); swapping")
                    if controller.completeRemoteReconnect(
                        handle: handle, machine: machine, sessionID: sessionID) { return }
                    // Swap-create failed (surface init): the old grid and the
                    // red pill are kept; probe again later like `.unreachable`.
                    controller.scheduleRemoteRedialProbe(
                        generation: generation,
                        machine: machine,
                        sessionID: sessionID)
                case .sessionGone(let handle):
                    // Agent came back without the session: now it IS terminal.
                    ghostty_remote_connection_free(handle)
                    Ghostty.logger.error(
                        "remote reconnect: background re-dial found agent but session gone machine=\(machine.name, privacy: .public) session=\(sessionID, privacy: .public); disconnected (terminal)")
                    controller.remoteDisconnectMaySelfHeal = false
                    controller.remoteConnectionState = .disconnected
                case .signedOut:
                    Ghostty.logger.error(
                        "remote reconnect: background re-dial signed out machine=\(machine.name, privacy: .public) session=\(sessionID, privacy: .public); disconnected (terminal until sign-in)")
                    controller.remoteDisconnectMaySelfHeal = false
                    controller.remoteConnectionState = .disconnected
                case .unreachable:
                    // Still unreachable: keep the red pill, probe again later.
                    controller.scheduleRemoteRedialProbe(
                        generation: generation,
                        machine: machine,
                        sessionID: sessionID)
                }
            }
        }
    }

    /// A replacement connection is up and the session is alive: swap the
    /// window onto it by re-`ATTACH`ing in a fresh root surface (the same
    /// mechanism as WP-D2 window restore — the agent restores the terminal
    /// contents via its snapshot/scrollback replay). The old (dead-transport)
    /// surfaces are released with the old tree; the old `RemoteConnection` is
    /// freed once its last surface deallocates.
    ///
    /// Scope (matches WP-D2): the window is re-attached as a single root pane.
    /// Split panes' sessions stay detached-alive on the agent.
    /// A nil `sessionID` OPENs a fresh shell on the machine instead of
    /// re-attaching (manual reconnect after the old session was reaped).
    /// Returns false when the replacement surface could not be created (the
    /// swap is ABORTED and the old tree kept — see below); the caller must
    /// then treat the attempt like `.unreachable` (retry ladder / background
    /// re-dial). The dialed `handle` is consumed either way (owned by the new
    /// `RemoteConnection`, which frees it if the swap aborts).
    private func completeRemoteReconnect(
        handle: ghostty_remote_connection_t,
        machine: Machine,
        sessionID: String?
    ) -> Bool {
        guard let ghosttyApp = ghostty.app else {
            ghostty_remote_connection_free(handle)
            Ghostty.logger.error(
                "remote reconnect: swap aborted, ghostty app gone machine=\(machine.name, privacy: .public) session=\(sessionID ?? "fresh", privacy: .public)")
            return false
        }

        let newConnection = RemoteConnection(handle: handle, machine: machine)

        var cfg = Ghostty.SurfaceConfiguration()
        cfg.remoteMachine = machine
        cfg.remoteConnection = handle
        cfg.connectionKeepAlive = newConnection
        cfg.remoteSessionId = sessionID
        cfg.environmentVariables["GHOZTTY_WINDOW_NAME"] = windowName

        // Preserve the replaced pane's STABLE surface uuid (wp3 pane identity):
        // the swap is the same logical pane on a fresh transport, so the
        // `+list` id and the shell's baked GHOZTTY_PANE_ID must not change.
        let preservedID = focusedSurface?.id ?? surfaceTree.root?.leaves().first?.id

        // Debug-build-only deterministic failure hook: skips creating the
        // real view so the guard below takes the failure path (the orchestrator
        // can't force a real surface-alloc OOM). See debugShouldFailReconnectSwap.
        let newView: Ghostty.SurfaceView? = Self.debugShouldFailReconnectSwap()
            ? nil
            : Ghostty.SurfaceView(ghosttyApp, baseConfig: cfg, uuid: preservedID)

        guard let newView, newView.error == nil else {
            // `ghostty_surface_new` FAILED (seen in production: OutOfMemory
            // allocating Metal/IOSurface during a dark wake). Do NOT swap:
            // the old grid — dead transport but intact contents — beats a
            // SurfaceErrorView. Keep `surfaceTree`/`remoteConnection` as they
            // are; the caller retries like an unreachable attempt.
            //
            // Ownership: `newConnection` is the sole strong owner of `handle`
            // (a failed SurfaceView never constructed its `surfaceModel`, so
            // nothing retains the keep-alive); dropping it here frees the
            // dialed handle exactly once via RemoteConnection.deinit.
            Ghostty.logger.error(
                "remote reconnect: swap-create FAILED (surface init) machine=\(machine.name, privacy: .public) session=\(sessionID ?? "fresh", privacy: .public); keeping old grid, will retry")
            return false
        }

        // The replacement becomes this window's shared connection (new
        // splits/tabs ride it); rebinds the link observer via didSet.
        remoteConnection = newConnection
        surfaceTree = SplitTree(view: newView)
        remoteConnectionState = .connected
        // Stamp the swap for the poisoned-session circuit breaker: if this
        // link dies again within the poison window, `beginRemoteReconnect`
        // counts it as a quick-death cycle (see remoteSwapCompletedAt).
        remoteSwapCompletedAt = Date()
        // .warning maps to OSLog .error level, so this persists too — one
        // breadcrumb pairing every failure trail with its recovery.
        Ghostty.logger.warning(
            "remote reconnect: swap complete machine=\(machine.name, privacy: .public) session=\(sessionID ?? "fresh", privacy: .public)")
        DispatchQueue.main.async {
            Ghostty.moveFocus(to: newView)
        }

        // Post-swap liveness verification: `.connected` above is a CLAIM — the
        // new surface still has to re-`ATTACH` on its termio thread. If that
        // attach fails (session raced away, RPC timeout, ...), the surface
        // publishes no session id and the window would sit wedged behind a
        // healthy pill. Verify the attach actually landed; if not, stop lying.
        let verifyGeneration = remoteReconnectGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self,
                  verifyGeneration == self.remoteReconnectGeneration,
                  case .connected = self.remoteConnectionState,
                  self.remoteConnection === newConnection else { return }
            if self.currentRemoteSessionID() == nil {
                // The re-ATTACH never yielded a live pane. Terminal tier:
                // keep the window, mark it truthfully.
                Ghostty.logger.error(
                    "remote reconnect: post-swap verify FAILED, published no session id machine=\(machine.name, privacy: .public) session=\(sessionID ?? "fresh", privacy: .public); disconnected (terminal)")
                self.remoteDisconnectMaySelfHeal = false
                self.remoteConnectionState = .disconnected
            }
        }
        return true
    }

    // MARK: Debug reconnect-swap hooks
    //
    // Two debug-only (never release) hook files let the orchestrator drive the
    // reconnect swap path deterministically on a loopback agent:
    //
    //   /tmp/ghoztty-debug-force-reconnect-swap — when present, the next
    //     transport wobble (.degraded/.reconnecting) ABANDONS the original
    //     connection and dials a REPLACEMENT + re-ATTACH swap immediately, even
    //     though the original would self-recover. This is what a plain agent
    //     freeze/thaw otherwise fails to exercise (the original TCP link
    //     recovers before any replacement dial completes).
    //
    //   /tmp/ghoztty-debug-fail-reconnect-swap — when present, that swap's
    //     surface creation is treated as FAILED (the deterministic stand-in for
    //     the dark-wake `ghostty_surface_new` OOM), so the abort/guard path
    //     runs: the old grid is kept and the pill stays reconnecting/red.
    //
    // Both are gated on the libghostty build mode (the exact condition behind
    // the "debug build" warning banner in `TerminalView`), so they cannot
    // trigger in release (ReleaseFast) builds regardless of the files.
    private static let debugFailReconnectSwapHookPath =
        "/tmp/ghoztty-debug-fail-reconnect-swap"
    private static let debugForceReconnectSwapHookPath =
        "/tmp/ghoztty-debug-force-reconnect-swap"

    /// Whether debug reconnect-swap hooks are honored at all (debug /
    /// release-safe builds ONLY). Mirrors the `TerminalView` debug banner gate.
    private static var debugReconnectHooksEnabled: Bool {
        Ghostty.info.mode == GHOSTTY_BUILD_MODE_DEBUG
            || Ghostty.info.mode == GHOSTTY_BUILD_MODE_RELEASE_SAFE
    }

    /// Whether the reconnect swap should be forced to fail (debug hook).
    private static func debugShouldFailReconnectSwap() -> Bool {
        guard debugReconnectHooksEnabled else { return false }
        return FileManager.default.fileExists(
            atPath: debugFailReconnectSwapHookPath)
    }

    /// Whether a reconnect swap should be forced on the next transport wobble
    /// (debug hook).
    private static func debugShouldForceReconnectSwap() -> Bool {
        guard debugReconnectHooksEnabled else { return false }
        return FileManager.default.fileExists(
            atPath: debugForceReconnectSwapHookPath)
    }

    /// The agent session UUID of this window's first live remote pane, read
    /// directly off the surface (non-blocking; the termio thread publishes it
    /// after OPEN/ATTACH and the pane outlives a dead transport).
    private func currentRemoteSessionID() -> String? {
        for view in surfaceTree {
            guard let surface = view.surface else { continue }
            let sid = Ghostty.AllocatedString(
                ghostty_surface_remote_session_id(surface)).string
            if !sid.isEmpty { return sid }
        }
        return nil
    }

    /// The session UUID recorded in the WP-D2 restore manifest for this window.
    private func manifestSessionID() -> String? {
        guard let remoteManifestEntryID else { return nil }
        return RemoteSessionManifest.shared.sessionID(for: remoteManifestEntryID)
    }

    /// Dial a replacement connection to `machine` (blocking; call off-main).
    /// Relay machines re-dial through the relay with `relayToken`, which the
    /// caller resolved via the WP-B2 seam (`RelayAccount.resolveToken()` —
    /// the same sourcing as the interactive dial + WP-D2 restore paths); TCP
    /// machines re-dial directly and ignore the token.
    private static func dialRemoteMachine(
        _ machine: Machine,
        relayToken: String
    ) -> ghostty_remote_connection_t? {
        if machine.isRelay, let base = machine.relayBase, let device = machine.deviceID {
            return AppDelegate.dialRelay(base: base, device: device, token: relayToken)
        }
        return machine.host.withCString { hostPtr in
            ghostty_remote_connection_new_tcp(hostPtr, machine.port)
        }
    }

    // MARK: First Responder

    /// The viewer pane containing the window's current first responder, if
    /// any. Keybind/menu actions route through `focusedSurface` (a terminal),
    /// which goes stale when a viewer has keyboard focus — actions that
    /// should operate on "the focused pane" must check this first.
    var focusedViewerPane: PaneView? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        return surfaceTree.first(where: {
            $0.viewerView != nil && responder.isDescendant(of: $0.contentView)
        })
    }

    /// Config for a terminal split created FROM a viewer pane: inherit the
    /// viewed file's directory as the working directory.
    func splitConfigFromViewer(_ pane: PaneView) -> Ghostty.SurfaceConfiguration {
        var config = Ghostty.SurfaceConfiguration()
        if let dir = pane.viewerView?.fileURL?.deletingLastPathComponent().path {
            config.workingDirectory = dir
        }
        return config
    }

    @IBAction func close(_ sender: Any) {
        // When keyboard focus is inside a VIEWER pane, close that pane —
        // `focusedSurface` still points at the last terminal, and closing
        // that out from under the user is wrong. Viewers have no process,
        // so no confirmation.
        if let pane = focusedViewerPane,
           let node = surfaceTree.root?.node(view: pane) {
            let next = focusTargetAfterRemoving(node, leaving: surfaceTree.removing(node))
            closeSurface(node, withConfirmation: false)
            if let next {
                DispatchQueue.main.async { Ghostty.moveFocus(to: next) }
            }
            return
        }

        guard let surface = focusedSurface?.surface else { return }
        ghostty.requestClose(surface: surface)
    }

    @IBAction func closeWindow(_ sender: Any) {
        guard let window = window else { return }
        window.performClose(sender)
    }

    @IBAction func changeWindowTitle(_ sender: Any) {
        promptWindowTitle()
    }

    @IBAction func changeTabTitle(_ sender: Any) {
        if let targetWindow = window {
            let inlineHostWindow =
                targetWindow.tabbedWindows?
                    .first(where: { $0.tabBarView != nil }) as? TerminalWindow
                ?? (targetWindow as? TerminalWindow)

            if let inlineHostWindow, inlineHostWindow.beginInlineTabTitleEdit(for: targetWindow) {
                return
            }
        }

        promptTabTitle()
    }

    @IBAction func splitRight(_ sender: Any) {
        splitFocusedPane(.right)
    }

    @IBAction func splitLeft(_ sender: Any) {
        splitFocusedPane(.left)
    }

    @IBAction func splitDown(_ sender: Any) {
        splitFocusedPane(.down)
    }

    @IBAction func splitUp(_ sender: Any) {
        splitFocusedPane(.up)
    }

    @IBAction func splitZoom(_ sender: Any) {
        if let pane = focusedViewerPane,
           let node = surfaceTree.root?.node(view: pane) {
            if surfaceTree.zoomed == node {
                surfaceTree = surfaceTree.settingZoomed(nil)
            } else if surfaceTree.isVisiblySplit {
                surfaceTree = surfaceTree.settingZoomed(node)
            }
            return
        }
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitToggleZoom(surface: surface)
    }

    @IBAction func toggleRearrangeMode(_ sender: Any) {
        toggleRearrangeMode()
    }

    // The pane sidebar's menu items. Menu-routed (rather than only the core
    // keybind) so a focused VIEWER pane reaches them too.
    @IBAction func togglePaneSidebar(_ sender: Any) {
        guard hasPaneSidebar else { return }
        togglePaneSidebar()
    }

    @IBAction func stashPane(_ sender: Any) {
        guard hasPaneSidebar else { return }
        stashFocusedPane()
    }

    @IBAction func restoreStashedPane(_ sender: Any) {
        guard hasPaneSidebar else { return }
        restoreTopStashedPane()
    }

    @IBAction func toggleHeroMode(_ sender: Any) {
        // Menu path. The core keybind needs a focused terminal surface, so a
        // window whose focused pane is a viewer only reaches the toggle here,
        // via the menu accelerator (synced from the same keybind). Terminal
        // panes consume the key equivalent before the menu sees it, so this
        // and the notification path never double-fire.
        let pane = focusedViewerPane
            ?? surfaceTree.first(where: { $0.surfaceView === focusedSurface })
            ?? surfaceTree.visibleLeaves.first
        guard let pane else { return }
        toggleHeroMode(target: pane)
    }

    @IBAction func splitMoveFocusPrevious(_ sender: Any) {
        splitMoveFocus(direction: .previous)
    }

    @IBAction func splitMoveFocusNext(_ sender: Any) {
        splitMoveFocus(direction: .next)
    }

    @IBAction func splitMoveFocusAbove(_ sender: Any) {
        splitMoveFocus(direction: .up)
    }

    @IBAction func splitMoveFocusBelow(_ sender: Any) {
        splitMoveFocus(direction: .down)
    }

    @IBAction func splitMoveFocusLeft(_ sender: Any) {
        splitMoveFocus(direction: .left)
    }

    @IBAction func splitMoveFocusRight(_ sender: Any) {
        splitMoveFocus(direction: .right)
    }

    @IBAction func equalizeSplits(_ sender: Any) {
        if focusedViewerPane != nil {
            surfaceTree = surfaceTree.applyingToVisible { $0.equalized() }
            return
        }
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitEqualize(surface: surface)
    }

    @IBAction func moveSplitDividerUp(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitResize(surface: surface, direction: .up, amount: 10)
    }

    @IBAction func moveSplitDividerDown(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitResize(surface: surface, direction: .down, amount: 10)
    }

    @IBAction func moveSplitDividerLeft(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitResize(surface: surface, direction: .left, amount: 10)
    }

    @IBAction func moveSplitDividerRight(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitResize(surface: surface, direction: .right, amount: 10)
    }

    private func splitMoveFocus(direction: Ghostty.SplitFocusDirection) {
        // Navigate FROM a focused viewer pane directly on the tree —
        // libghostty can only navigate from a terminal surface.
        if let pane = focusedViewerPane,
           let node = surfaceTree.visibleTree.root?.node(view: pane) {
            if let next = surfaceTree.visibleTree.focusTarget(
                for: direction.toSplitTreeFocusDirection(),
                from: node
            ) {
                DispatchQueue.main.async { Ghostty.moveFocus(to: next) }
            }
            return
        }
        guard let surface = focusedSurface?.surface else { return }
        ghostty.splitMoveFocus(surface: surface, direction: direction)
    }

    @IBAction func increaseFontSize(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.changeFontSize(surface: surface, .increase(1))
    }

    @IBAction func decreaseFontSize(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.changeFontSize(surface: surface, .decrease(1))
    }

    @IBAction func resetFontSize(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.changeFontSize(surface: surface, .reset)
    }

    @IBAction func toggleCommandPalette(_ sender: Any?) {
        if !commandPaletteIsShowing {
            commandPaletteAnchorRef = focusedPane ?? surfaceTree.visibleLeaves.first
        }
        commandPaletteIsShowing.toggle()
        if commandPaletteIsShowing {
            // Fix the incorrect focus when toggling from InlineTitleEditor
            // When toggling the command palette from the inline title editor,
            // the first responder state of the surface is changed quickly from true to false.

            // `makeFirstResponder:` is called by the title editor when finishing,
            // but it happens **after** the command palette is shown,
            // so the `focused` is set to `true` while the command palette is shown.
            // (Could be an AppKit issue as well, since the resign is not called after but the command palette is receiving `keyDown`).

            // Since `performKeyEquivalent(with:)` is called on all of the subviews
            // until one of the return `true` so the paste action is consumed by the surface
            // instead of the first responder (command palette).
            _ = focusedSurface?.resignFirstResponder()
        }
    }

    @IBAction func find(_ sender: Any) {
        focusedSurface?.find(sender)
    }

    @IBAction func selectionForFind(_ sender: Any) {
        focusedSurface?.selectionForFind(sender)
    }

    @IBAction func scrollToSelection(_ sender: Any) {
        focusedSurface?.scrollToSelection(sender)
    }

    @IBAction func findNext(_ sender: Any) {
        focusedSurface?.findNext(sender)
    }

    @IBAction func findPrevious(_ sender: Any) {
        focusedSurface?.findNext(sender)
    }

    @IBAction func findHide(_ sender: Any) {
        focusedSurface?.findHide(sender)
    }

    @objc func resetTerminal(_ sender: Any) {
        guard let surface = focusedSurface?.surface else { return }
        ghostty.resetTerminal(surface: surface)
    }

    private struct DerivedConfig {
        let macosTitlebarProxyIcon: Ghostty.MacOSTitlebarProxyIcon
        let windowStepResize: Bool
        let focusFollowsMouse: Bool
        let splitPreserveZoom: Ghostty.Config.SplitPreserveZoom

        init() {
            self.macosTitlebarProxyIcon = .visible
            self.windowStepResize = false
            self.focusFollowsMouse = false
            self.splitPreserveZoom = .init()
        }

        init(_ config: Ghostty.Config) {
            self.macosTitlebarProxyIcon = config.macosTitlebarProxyIcon
            self.windowStepResize = config.windowStepResize
            self.focusFollowsMouse = config.focusFollowsMouse
            self.splitPreserveZoom = config.splitPreserveZoom
        }
    }
}

extension BaseTerminalController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(findHide):
            return focusedSurface?.searchState != nil

        case #selector(togglePaneSidebar(_:)):
            item.title = paneSidebarState.isHidden ? "Show Pane Sidebar" : "Hide Pane Sidebar"
            return hasPaneSidebar

        case #selector(stashPane(_:)):
            return hasPaneSidebar && surfaceTree.visibleLeaves.count > 1

        case #selector(restoreStashedPane(_:)):
            return hasPaneSidebar && !surfaceTree.stashed.isEmpty

        default:
            return true
        }
    }

    // MARK: - Surface Color Scheme

    /// Update the surface tree's color scheme only when it actually changes.
    ///
    /// Calling ``ghostty_surface_set_color_scheme`` triggers
    /// ``syncAppearance(_:)`` via notification,
    /// so we avoid redundant calls.
    func updateColorSchemeForSurfaceTree() {
        /// Derive the target scheme from `window-theme` or system appearance.
        /// We set the scheme on surfaces so they pick the correct theme
        /// and let ``syncAppearance(_:)`` update the window accordingly.
        ///
        /// Using App's effectiveAppearance here to prevent incorrect updates.
        let themeAppearance = NSApplication.shared.effectiveAppearance
        let scheme: ghostty_color_scheme_e
        if themeAppearance.isDark {
            scheme = GHOSTTY_COLOR_SCHEME_DARK
        } else {
            scheme = GHOSTTY_COLOR_SCHEME_LIGHT
        }
        guard scheme != appliedColorScheme else {
            return
        }
        for surfaceView in surfaceTree {
            if let surface = surfaceView.surface {
                ghostty_surface_set_color_scheme(surface, scheme)
            }
        }
        appliedColorScheme = scheme
    }
}

// MARK: Combine Methods

extension BaseTerminalController {
    /// Publishes an app-wide notification whenever this terminal window's aggregate
    /// bell state changes.
    private func setupBellNotificationPublisher() {
        bellStateCancellable = surfaceValuesPublisher(valueKeyPath: \.bell, publisherKeyPath: \.$bell)
            .map { $0.values.contains(true) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hasBell in
                guard let self else { return }
                bell = hasBell
                NotificationCenter.default.post(
                    name: .terminalWindowBellDidChangeNotification,
                    object: self,
                    userInfo: [Notification.Name.terminalWindowHasBellKey: hasBell]
                )
            }
    }

    /// Aggregates activity state across all surfaces and sets the AX attribute on the window.
    /// Triggers requestUserAttention when the window transitions to needs_input.
    private func setupActivityStatePublisher() {
        activityStateCancellable = surfaceValuesPublisher(
            valueKeyPath: \.activityState,
            publisherKeyPath: \.$activityState
        )
        .map { values -> Ghostty.ActivityState in
            if values.values.contains(.needsInput) { return .needsInput }
            if values.values.contains(.busy) { return .busy }
            return .idle
        }
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] newState in
            guard let self else { return }

            let previousState = self.activityState
            self.activityState = newState

            if let host = self.workspaceHost {
                host.refreshWindowActivity()
            } else if let termWindow = self.window as? TerminalWindow {
                termWindow.activityState = newState
            }

            self.applyTitleToWindow()

            if newState == .needsInput && previousState != .needsInput {
                if !(self.window?.isKeyWindow ?? false) {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
        }
    }

    /// Session persistence: a pane's sticky banner is part of the layout
    /// manifest (it is app-side overlay state the agent's PTY replay cannot
    /// bring back), so re-sync the manifest whenever any pane's banner
    /// changes — a crash after +set-banner must not lose the banner to the
    /// quit-time-only sync.
    private func setupPaneBannerSyncPublisher() {
        paneBannerCancellable = surfaceValuesPublisher(
            valueKeyPath: \.paneBanner,
            publisherKeyPath: \.$paneBanner
        )
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self, self.sessionLayoutEntryID != nil else { return }
            SessionLayoutManifest.shared.scheduleSync(self)
        }
        // Showing or hiding a banner (the header's ⓘ) is saved the same way.
        paneBannerShownCancellable = surfaceValuesPublisher(
            valueKeyPath: \.paneBannerShown,
            publisherKeyPath: \.$paneBannerShown
        )
        .removeDuplicates()
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self, self.sessionLayoutEntryID != nil else { return }
            SessionLayoutManifest.shared.scheduleSync(self)
        }
    }

    /// A collapsed row is the window's layout, like a ratio: re-save the
    /// window when one is collapsed, widened or resized, so a relaunch —
    /// after a crash too — puts every blade back (`PaneStackState.Persisted`).
    private func setupPaneStackSyncPublisher() {
        paneStackCancellable = paneStackState.$pins.map { _ in () }
            .merge(with: paneStackState.$shares.map { _ in () })
            .dropFirst(2)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.paneStackDidChange() }
    }

    /// The window's collapses and focus history as they are saved with it
    /// (`PaneStackState.Persisted`).
    var persistedPaneStack: PaneStackState.Persisted? {
        paneStackState.persisted(leaves: surfaceTree.root?.leaves().map(\.id) ?? [])
    }

    /// Take back a saved window's collapses and focus history, before it
    /// first lays out. The caret then goes to a pane on show
    /// (`restoredFocusTarget`).
    func adoptPersistedPaneStack(_ persisted: PaneStackState.Persisted?) {
        guard let persisted else { return }
        paneStackState.adopt(persisted, leaves: surfaceTree.root?.leaves().map(\.id) ?? [])
    }

    /// Where the caret goes in a restored window: `preferred` (what the saved
    /// state focused), else the pane focused last, else the first — and
    /// never into a blade: focusing one would bring it back out
    /// (`paneOnShow`).
    func restoredFocusTarget(preferring preferred: PaneView? = nil) -> PaneView? {
        let lastFocused = paneStackState.recency.lazy.compactMap { id in
            self.surfaceTree.visibleLeaves.first { $0.id == id }
        }.first
        guard let pane = preferred ?? lastFocused ?? surfaceTree.visibleLeaves.first else { return nil }
        return paneOnShow(pane)
    }

    /// Make `pane` the one a restored window puts the caret in when it is
    /// first shown: its focused surface, and its window's initial first
    /// responder. AppKit otherwise makes the first key view — the first
    /// pane — first responder as the window comes on screen, and that is
    /// noted as the pane focused last before the restore can focus the right
    /// one: the caret landed in the first pane, and a blade at a row's
    /// leading edge came back out.
    func focusOnFirstShow(_ pane: PaneView) {
        if let surface = pane.surfaceView { focusedSurface = surface }
        window?.initialFirstResponder = pane.surfaceView ?? pane.viewerView
    }

    /// Creates a publisher for values on all surfaces in this controller's tree.
    ///
    /// The publisher emits a dictionary of surface IDs to values whenever the tree changes
    /// or any surface publishes a new value for the key path.
    func surfaceValuesPublisher<Value>(
        valueKeyPath: KeyPath<PaneView, Value>,
        publisherKeyPath: KeyPath<PaneView, Published<Value>.Publisher>
    ) -> AnyPublisher<[PaneView.ID: Value], Never> {
        // `surfaceTree` can be replaced entirely when splits are added/removed/closed.
        // For each tree snapshot we build a fresh publisher that watches all surfaces
        // in that snapshot.
        $surfaceTree
            .map { tree in
                tree.valuesPublisher(
                    valueKeyPath: valueKeyPath,
                    publisherKeyPath: publisherKeyPath
                )
            }
            // Keep only the latest tree publisher active. This automatically cancels
            // subscriptions for old/removed surfaces when the tree changes.
            .switchToLatest()
            .eraseToAnyPublisher()
    }
}

// MARK: Notifications

extension Notification.Name {
    /// Terminal window aggregate bell state changed.
    static let terminalWindowBellDidChangeNotification = Notification.Name("com.dzearing.ghoztty.terminalWindowBellDidChange")
    static let terminalWindowHasBellKey = terminalWindowBellDidChangeNotification.rawValue + ".hasBell"
}
