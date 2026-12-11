import AppKit
import Foundation
import GhosttyKit

/// Session persistence (design doc §5, T05): a durable manifest of every
/// LOCAL-agent-backed window's layout so a later launch can rebuild the
/// window — frame, split topology with exact directions/ratios, titles, IPC
/// names — and re-`ATTACH` each leaf to its still-running agent session.
///
/// This is the local sibling of `RemoteSessionManifest` (which records relay
/// remote windows, one session per window). The layout manifest differs in
/// two ways:
///
/// - It records the whole SPLIT TREE per window, with a session id per LEAF,
///   because persistent local windows are expected to carry nontrivial split
///   layouts that must come back exactly (directions, ratios).
/// - It lives in a JSON FILE (`Application Support/<bundle id>/
///   session-layout.json`, atomic tmp+rename writes) rather than
///   UserDefaults, so the E2E harness can assert on it directly and the
///   debug/release lineages stay separate via their bundle ids.
///
/// Lifecycle mirrors `RemoteSessionManifest`:
/// - An entry is **registered** when a window binds to the local agent
///   (`BaseTerminalController.remoteConnection` didSet) and is then kept in
///   sync on every split-tree change, window move/resize (debounced), and
///   title change. Leaf session ids are published asynchronously by the
///   termio thread, so a capture loop re-syncs until every leaf has one.
/// - The entry is **removed on a clean close** (user closed the window; see
///   `BaseTerminalController.windowWillClose`).
/// - The entry is **kept on app quit** (`AppDelegate.isQuitting`) so the next
///   launch can restore it (T06).
///
/// One entry per `TerminalController` — an AppKit tab is its own window +
/// controller, so a "window with tabs" persists as N entries sharing a
/// `tabGroupID` with ascending `tabIndex`. Restore groups them back together.
final class SessionLayoutManifest {
    static let shared = SessionLayoutManifest(writesInBackground: true)

    // MARK: Model

    /// Split direction with stable string raw values so the on-disk JSON is
    /// self-describing (and greppable by the E2E harness).
    enum SplitDirection: String, Codable, Equatable {
        case horizontal
        case vertical
    }

    /// One pane: what T06 needs to re-attach (terminal) or re-open (viewer)
    /// and re-label it.
    struct Leaf: Codable, Equatable {
        /// The agent session UUID to re-`ATTACH` to. Nil until the termio
        /// thread has opened the session and the capture loop recorded the
        /// id; leaves that never resolve one cannot be re-attached (restore
        /// shows them exited). Always nil for viewer leaves.
        var sessionID: String?
        /// The pane's title at last sync (best-effort; live OSC titles take
        /// over after re-attach).
        var title: String?
        /// The IPC target-registry name (`+split --name=...`) so a restored
        /// pane stays addressable by `+send-keys`/`+read`/`+close`.
        var ipcName: String?
        /// Pane kind: "viewer" for viewer panes; nil/"terminal" for terminal
        /// panes (nil keeps pre-viewer manifests decoding unchanged).
        var kind: String?
        /// The viewed file path or URL (viewer leaves only). Restore re-opens
        /// this location — viewers have no process, so they are always
        /// restorable and never counted toward the all-dead drop policy.
        var viewerLocation: String?
        /// The location the viewer was ORIGINALLY opened with (viewer leaves
        /// only) — the home button's target, which survives the user
        /// navigating the pane elsewhere. Optional/additive: manifests written
        /// before the home button decode with nil, and restore then treats the
        /// restored location as home (that viewer had never navigated).
        var viewerHomeLocation: String?
        /// The directory the viewer pane was OPENED from (viewer leaves
        /// only) — `ViewerView.originDirectory`: what a diff pane asks git
        /// about and what panes opened from it inherit. Optional/additive:
        /// manifests written before it existed decode with nil, and such a
        /// pane simply has no origin.
        var viewerOriginDirectory: String?
        /// The pane's STABLE surface UUID (wp3 pane identity): restore
        /// recreates the SurfaceView with this exact uuid so the `+list`
        /// leaf `id` — and the GHOZTTY_PANE_ID env baked into the still-
        /// running shell at spawn — survive an app relaunch unchanged.
        /// Optional/additive: older manifests decode with nil (restore then
        /// mints a fresh uuid, today's behavior).
        var surfaceID: String?
        /// WP-D3 fast re-attach: the pane's structured VT screen snapshot at
        /// last sync, base64-encoded, and the absolute agent-stream byte offset
        /// it reflects. On restore the pane paints this snapshot for an instant,
        /// correctly-sized frame and ATTACHes at `screenSnapshotOffset` so the
        /// agent replays only the gap since — instead of re-parsing its whole
        /// retained ring (slow + smeary). Optional/additive: older manifests and
        /// panes that never produced output decode with nil → full-ring replay
        /// (the pre-WP-D3 behavior). Always nil for viewer leaves.
        var screenSnapshot: String?
        var screenSnapshotOffset: UInt64?
        /// The pane's sticky banner (raw markdown-subset source text, set via
        /// +set-banner / OSC 7778 / Cmd+R). App-side overlay state — not part
        /// of the PTY output the agent replays — so it must ride the layout
        /// manifest to survive a relaunch. Optional/additive: older manifests
        /// decode with nil. Always nil for viewer leaves (banners are
        /// terminal-only).
        var banner: String?
        /// The banner was shown under the pane header (`macos-pane-header`'s
        /// ⓘ; banners are hidden by default). True or absent:
        /// optional/additive, so older manifests — and a hidden banner —
        /// decode as nil, and an older app ignores it.
        var bannerShown: Bool?
        /// The pane's position in its window's pane-sidebar stash, or nil
        /// when it is in the layout. Per-leaf like `banner`, so it is keyed to
        /// the pane through the topology rather than to an id (a viewer's id
        /// is minted fresh on restore). A stash is the window's LAYOUT — like
        /// a ratio or a zoom — so it persists; losing it would hand back every
        /// pane the user put away. Optional/additive: older manifests decode
        /// with nil (nothing stashed) and an older app ignores it, showing
        /// every pane in the grid — no pane is lost either way.
        var stashIndex: Int?
        /// `title` was set by the user (`SurfaceView.setUserTitle`), so the
        /// terminal's own title changes never replace it — after a relaunch
        /// too. True or absent: older manifests, and a title the terminal
        /// set, decode as nil.
        var titleSetByUser: Bool?
        /// The pane's own background tint (`--color=#hex`, `random` in the
        /// flat style, the background color picker), as `#rrggbb`.
        /// Optional/additive: nil is the theme's background, and an older app
        /// restores the pane untinted.
        var tint: String?
        /// The pane is a TAB sharing a place in the layout with other panes
        /// (`SplitTree.tabs`; not the window's own macOS tab group, which is
        /// the entry's `tabGroupID`). Per-leaf like `stashIndex`, keyed to
        /// the pane through the topology. Optional/additive: older manifests
        /// decode with nil (no tabs) and an older app ignores it, laying
        /// every member out side by side — no pane is lost either way.
        var paneTab: PaneTab?

        var isViewer: Bool { kind == "viewer" }
    }

    /// A leaf's place in a tab group: which group of the window (an index
    /// among the window's groups), its position in the group's tab order,
    /// and whether it is the tab on show (true or absent).
    struct PaneTab: Codable, Equatable {
        var group: Int
        var index: Int
        var active: Bool?
    }

    /// A parallel codable of `SplitTree.Node` capturing per-leaf session
    /// info instead of live views.
    indirect enum Node: Codable, Equatable {
        case leaf(Leaf)
        case split(Split)

        struct Split: Codable, Equatable {
            let direction: SplitDirection
            let ratio: Double
            let left: Node
            let right: Node
        }
    }

    /// A window frame in screen coordinates. Explicit fields (not NSRect)
    /// so the JSON stays flat and stable.
    struct Frame: Codable, Equatable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        init(_ rect: NSRect) {
            self.x = rect.origin.x
            self.y = rect.origin.y
            self.width = rect.size.width
            self.height = rect.size.height
        }

        var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
    }

    /// One persistent window (one `TerminalController`; a tab is its own
    /// entry sharing a `tabGroupID`).
    struct Entry: Codable, Equatable, Identifiable {
        /// Stable identity for this manifest entry (NOT an agent session id).
        let id: UUID
        /// Window frame at last sync. Nil until the window has appeared.
        var frame: Frame?
        /// The USER-set window title (`titleOverride`), nil when never
        /// renamed (shell-computed titles are transient, not persisted).
        var titleOverride: String?
        /// The USER-set WINDOW-level title (`windowTitleOverride`) that pins
        /// the titlebar over any tab/pane title. Held by exactly one entry of
        /// a tab group. Optional so manifests persisted before this field
        /// decode fine (missing key ⇒ nil).
        var windowTitleOverride: String? = nil
        /// `windowTitleOverride` was typed by the user, so no script renames
        /// over it (`BaseTerminalController.windowTitleIsUsers`). True or
        /// absent: older manifests, and a script's title, decode as nil.
        var windowTitleSetByUser: Bool? = nil
        /// The IPC target-registry name (`+new-window --target=...`).
        var ipcName: String?
        /// Shared by every entry in one native tab group; nil for a
        /// standalone window. Transient runtime value — only meaningful for
        /// grouping entries of ONE app run back together at restore.
        var tabGroupID: UUID?
        /// Position within the tab group (0 for standalone windows).
        var tabIndex: Int = 0
        /// The split topology. Nil until the first tree sync.
        var tree: Node?
        /// The pane sidebar's layout flags (expanded panel vs collapsed rail;
        /// hidden). Layout, so persisted; the sidebar's transient states
        /// (trash mode, all-windows scope) never are. Optional/additive:
        /// older manifests decode with nil and the window takes the defaults
        /// new windows get. `paneSidebarPinned` keeps its pre-rename name —
        /// pinned was the expanded panel, so true still means expanded.
        var paneSidebarPinned: Bool? = nil
        var paneSidebarHidden: Bool? = nil
        /// The sidebar's own order of the window's panes, by stable pane id
        /// (`PaneSidebarState.order`). Optional/additive.
        var paneSidebarOrder: [UUID]? = nil
        /// The window's identity in the all-windows list
        /// (`PaneSidebarState.windowID`): its fold and its place in the
        /// list's shared order. Optional/additive.
        var paneSidebarWindowID: UUID? = nil
        /// The window's own gradient (`--color=random` in the elevated pane
        /// style), as its seed. Optional/additive: nil is the default desk.
        var deskVariant: PaneDeskVariant? = nil
        /// The window in front when this was written: the main window in
        /// `separate` mode, the workspace on show in single-window mode.
        /// Restore brings it back last, so it is in front again (on show)
        /// in either mode. True or absent (an older manifest: restored in
        /// manifest order, as before).
        var frontmost: Bool? = nil
        /// The rows the user collapsed into blades and the focus history
        /// (`PaneStackState.Persisted`, panes by leaf position), so a relaunch
        /// keeps every blade a blade. Optional/additive: older manifests
        /// decode with nil (every row side by side where it fits) and an
        /// older app ignores it.
        var paneStack: PaneStackState.Persisted? = nil
        /// The window's tab color (the tab's context menu), or in
        /// single-window mode the workspace's. Optional/additive: nil is no
        /// color, and an older app ignores it.
        var tabColor: TerminalTabColor? = nil
    }

    // MARK: Storage

    private let fileURL: URL
    private let lock = NSLock()
    private var entries: [Entry]

    /// Installed by `AppDelegate` (T18): mirror every layout change to the local
    /// `ghoztty-agent` so a viewer on ANOTHER machine can pull the topology and
    /// "Resume all". `onEntryChanged` fires (on the main queue) after an entry is
    /// upserted; `onEntryRemoved` after a clean-close removal. Kept out of the
    /// manifest's own concerns (it stays transport-agnostic) — the app owns the
    /// push. Fired AFTER the lock is released (via `DispatchQueue.main.async`) so
    /// the callback never re-enters the manifest under the lock.
    var onEntryChanged: ((Entry) -> Void)?
    var onEntryRemoved: ((UUID) -> Void)?

    /// Schedule the upsert callback for `entry` on the main queue (post-unlock).
    private func notifyChanged(_ entry: Entry) {
        guard let cb = onEntryChanged else { return }
        DispatchQueue.main.async { cb(entry) }
    }

    /// Schedule the removal callback for `id` on the main queue (post-unlock).
    private func notifyRemoved(_ id: UUID) {
        guard let cb = onEntryRemoved else { return }
        DispatchQueue.main.async { cb(id) }
    }

    /// `Application Support/<bundle id>/session-layout.json`. The debug and
    /// release apps have different bundle ids, so their manifests are
    /// naturally separate files.
    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support")
        let bundleID = Bundle.main.bundleIdentifier ?? "com.dzearing.ghoztty"
        return appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("session-layout.json")
    }

    /// With `writesInBackground` (the app's shared manifest) a change is
    /// encoded and written on a background queue, latest state wins, and
    /// `flushWrites()` waits for it; without, it is written before the
    /// mutating call returns.
    init(fileURL: URL = SessionLayoutManifest.defaultFileURL, writesInBackground: Bool = false) {
        self.fileURL = fileURL
        self.writesInBackground = writesInBackground
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            self.entries = decoded
        } else {
            self.entries = []
        }
    }

    /// Whether saves leave the calling thread. Every mutation comes from the
    /// main thread, and a save encodes EVERY window's entry — each pane's
    /// screen snapshot included, a few hundred KB — and rewrites the file;
    /// a pane banner changing is enough to trigger one, and agents change
    /// their banners all the time.
    private let writesInBackground: Bool
    private let writeQueue = DispatchQueue(
        label: "com.dzearing.ghoztty.session-layout.write", qos: .utility)

    /// The state waiting to be written, if a write is queued. Guarded by
    /// `lock`. A newer state replaces it, so a burst of changes is one write.
    private var pendingWrite: [Entry]?

    private func saveLocked() {
        guard writesInBackground else {
            write(entries)
            return
        }
        let queued = pendingWrite != nil
        pendingWrite = entries
        guard !queued else { return }
        writeQueue.async { [self] in
            lock.lock()
            let latest = pendingWrite
            pendingWrite = nil
            lock.unlock()
            if let latest { write(latest) }
        }
    }

    /// Wait until every change made so far is on disk. Called as the app
    /// quits; a no-op for a manifest that writes in place.
    func flushWrites() {
        writeQueue.sync {}
    }

    private func write(_ entries: [Entry]) {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            // .atomic = tmp+rename: a crash mid-write never truncates the
            // manifest (same rationale as the agent's --port-file writer).
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort persistence; the next sync retries.
        }
    }

    // MARK: Mutation

    /// Register a newly-bound persistent window. Fields fill in via `sync`
    /// as the window appears (an entry that never syncs a tree has nothing
    /// to restore and is skipped at launch).
    @discardableResult
    func register() -> UUID {
        let entry = Entry(id: UUID())
        lock.lock()
        defer { lock.unlock() }
        entries.append(entry)
        saveLocked()
        return entry.id
    }

    /// Overwrite an entry's synced fields from a live snapshot. Nil `frame`,
    /// `ipcName`, and `tree` mean "not available right now" and keep the
    /// previous value (window not yet on screen / name registered later /
    /// tree unchanged); `titleOverride`, `windowTitleOverride`, `tabGroupID`,
    /// and `tabIndex` are authoritative each sync. No-op (and no disk write)
    /// when nothing changed. Unknown ids are a no-op.
    func update(
        _ id: UUID,
        frame: Frame?,
        titleOverride: String?,
        windowTitleOverride: String? = nil,
        windowTitleSetByUser: Bool? = nil,
        ipcName: String?,
        tabGroupID: UUID?,
        tabIndex: Int,
        tree: Node?,
        paneSidebarPinned: Bool? = nil,
        paneSidebarHidden: Bool? = nil,
        paneSidebarOrder: [UUID]? = nil,
        paneSidebarWindowID: UUID? = nil,
        deskVariant: PaneDeskVariant?? = nil,
        frontmost: Bool? = nil,
        paneStack: PaneStackState.Persisted?? = nil,
        tabColor: TerminalTabColor?? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[idx]
        if let paneSidebarPinned { entry.paneSidebarPinned = paneSidebarPinned }
        if let paneSidebarHidden { entry.paneSidebarHidden = paneSidebarHidden }
        if let paneSidebarOrder { entry.paneSidebarOrder = paneSidebarOrder }
        if let paneSidebarWindowID { entry.paneSidebarWindowID = paneSidebarWindowID }
        if let deskVariant { entry.deskVariant = deskVariant }
        if let frontmost { entry.frontmost = frontmost ? true : nil }
        if let paneStack { entry.paneStack = paneStack }
        if let tabColor { entry.tabColor = tabColor == TerminalTabColor.none ? nil : tabColor }
        if let frame { entry.frame = frame }
        entry.titleOverride = titleOverride
        entry.windowTitleOverride = windowTitleOverride
        entry.windowTitleSetByUser = windowTitleOverride == nil ? nil : windowTitleSetByUser
        if let ipcName { entry.ipcName = ipcName }
        entry.tabGroupID = tabGroupID
        entry.tabIndex = tabIndex
        if let tree { entry.tree = tree }
        guard entry != entries[idx] else { return }
        entries[idx] = entry
        saveLocked()
        notifyChanged(entry)
    }

    /// Record the user-set window title (nil ⇒ rename cleared). Called from
    /// the `titleOverride` didSet choke point so the persisted title is
    /// correct even without a clean quit. Unknown ids are a no-op.
    func updateWindowTitle(_ id: UUID, windowTitle: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        guard entries[idx].titleOverride != windowTitle else { return }
        entries[idx].titleOverride = windowTitle
        saveLocked()
        notifyChanged(entries[idx])
    }

    /// Record the user-set WINDOW-level title (nil ⇒ cleared). Called from
    /// the `windowTitleOverride` didSet choke point, same contract as
    /// `updateWindowTitle`. Unknown ids are a no-op.
    func updateWindowTitleOverride(_ id: UUID, title: String?, byUser: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let setByUser: Bool? = title != nil && byUser ? true : nil
        guard entries[idx].windowTitleOverride != title
            || entries[idx].windowTitleSetByUser != setByUser else { return }
        entries[idx].windowTitleOverride = title
        entries[idx].windowTitleSetByUser = setByUser
        saveLocked()
        notifyChanged(entries[idx])
    }

    /// Adopt an entry pulled from the agent's authoritative layout roster into
    /// the local manifest (crash-recovery reconciliation, T06). The agent is
    /// the crash-durable authority — it keeps every layout blob across an app
    /// crash while this local file can regress — so launch restore unions the
    /// agent's entries with the local ones and adopts any the local file lost.
    ///
    /// Adopting makes the entry a first-class local entry so restore's in-place
    /// `update`/`syncEntry` (which no-op on unknown ids) can track it and it
    /// persists here for the next launch. An id already present locally is left
    /// untouched — the local copy is authoritative on collision (it is written
    /// before the agent push, so a crash can only make it fresher, never
    /// staler). No change callback fires: the agent is the SOURCE of this
    /// entry, so mirroring it straight back would be redundant.
    func adopt(_ entry: Entry) {
        lock.lock()
        defer { lock.unlock() }
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.append(entry)
        saveLocked()
    }

    /// Remove an entry (clean close). Removing an unknown id is a no-op.
    func remove(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard entries.contains(where: { $0.id == id }) else { return }
        entries.removeAll { $0.id == id }
        saveLocked()
        notifyRemoved(id)
    }

    /// Read-only snapshot of every entry (tests/diagnostics/restore).
    func allEntries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// Whether the entry still has leaves without a captured session id
    /// (or no tree at all) — drives the capture loop's retry decision.
    func entryHasMissingSessionIDs(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries.first(where: { $0.id == id }) else { return false }
        return Self.hasMissingSessionIDs(entry.tree)
    }

    /// Nil tree counts as missing (nothing synced yet ⇒ keep polling).
    static func hasMissingSessionIDs(_ node: Node?) -> Bool {
        guard let node else { return true }
        switch node {
        case .leaf(let leaf):
            // Viewer leaves never get a session id; don't poll for one.
            if leaf.isViewer { return false }
            return leaf.sessionID == nil
        case .split(let split):
            return hasMissingSessionIDs(split.left)
                || hasMissingSessionIDs(split.right)
        }
    }

    // MARK: Agent-owned blob (T18)

    /// Encode `entry` to the opaque JSON blob pushed to the agent for
    /// cross-machine "Resume all", plus the leaf session ids it references (for
    /// the agent's reaping). Returns nil when the entry has no tree, or no leaf
    /// has a captured session id yet (nothing another machine could attach to).
    static func layoutBlob(for entry: Entry) -> (blob: Data, sessionIDs: [String])? {
        guard let tree = entry.tree else { return nil }
        let ids = leaves(of: tree).compactMap { leaf in
            leaf.sessionID.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard !ids.isEmpty else { return nil }
        guard let blob = try? JSONEncoder().encode(entry) else { return nil }
        return (blob, ids)
    }

    /// Decode an agent-stored blob back into an `Entry` (the resumer side of
    /// "Resume all"). Returns nil on malformed JSON.
    static func decodeBlob(_ data: Data) -> Entry? {
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    // MARK: Tree encoding

    /// Map a live `SplitTree` node to its codable parallel, preserving
    /// directions and ratios exactly. Generic over the view type (pure) so
    /// the mapping is unit-testable without real terminal surfaces.
    static func encodeNode<V: NSView & Codable & Identifiable>(
        _ node: SplitTree<V>.Node,
        leaf leafInfo: (V) -> Leaf
    ) -> Node {
        switch node {
        case .leaf(let view):
            return .leaf(leafInfo(view))
        case .split(let split):
            return .split(Node.Split(
                direction: split.direction == .horizontal ? .horizontal : .vertical,
                ratio: split.ratio,
                left: encodeNode(split.left, leaf: leafInfo),
                right: encodeNode(split.right, leaf: leafInfo)))
        }
    }

    // MARK: Tree decoding (restore)

    /// Inverse of `encodeNode` (T06): build a live `SplitTree` node from the
    /// codable parallel, preserving directions and ratios exactly, calling
    /// `leafView` to construct each pane's view. Generic and pure like
    /// `encodeNode` so the restore-path tree rebuild is unit-testable
    /// without real terminal surfaces.
    static func makeTreeNode<V: NSView & Codable & Identifiable>(
        _ node: Node,
        leaf leafView: (Leaf) -> V
    ) -> SplitTree<V>.Node {
        switch node {
        case .leaf(let leaf):
            return .leaf(view: leafView(leaf))
        case .split(let split):
            return .split(.init(
                direction: split.direction == .horizontal ? .horizontal : .vertical,
                ratio: split.ratio,
                left: makeTreeNode(split.left, leaf: leafView),
                right: makeTreeNode(split.right, leaf: leafView)))
        }
    }

    /// The leaves of a codable tree in tree order (depth-first,
    /// left-before-right) — the same order `makeTreeNode` invokes its leaf
    /// factory and `SplitTree.Node.leaves()` returns views, so restored
    /// views pair with their manifest leaves by position.
    /// The stash a restored tree should carry: the panes whose leaves were
    /// stashed, in stash order. `panes` are the restored tree's leaves, in
    /// the same order as `leaves(of: tree)`.
    static func stashedIDs<Pane: Identifiable>(tree: Node, panes: [Pane]) -> [Pane.ID] {
        zip(leaves(of: tree), panes)
            .compactMap { leaf, pane in leaf.stashIndex.map { ($0, pane.id) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    /// The tab groups a restored tree should carry (see `stashedIDs`).
    static func tabGroups(tree: Node, panes: [PaneView]) -> [SplitTree<PaneView>.TabGroup] {
        let tabbed = zip(leaves(of: tree), panes).compactMap { leaf, pane in leaf.paneTab.map { ($0, pane.id) } }
        return Dictionary(grouping: tabbed, by: { $0.0.group })
            .sorted { $0.key < $1.key }
            .compactMap { _, members in
                let ordered = members.sorted { $0.0.index < $1.0.index }
                guard ordered.count > 1 else { return nil }
                let active = ordered.first { $0.0.active == true }?.1 ?? ordered[0].1
                return SplitTree<PaneView>.TabGroup(members: ordered.map(\.1), active: active)
            }
    }

    /// Each tabbed pane's `PaneTab`, for a sync.
    static func paneTabs(_ tree: SplitTree<PaneView>) -> [UUID: PaneTab] {
        var out: [UUID: PaneTab] = [:]
        for (g, group) in tree.tabs.enumerated() {
            for (i, id) in group.members.enumerated() {
                out[id] = PaneTab(group: g, index: i, active: id == group.active ? true : nil)
            }
        }
        return out
    }

    static func leaves(of node: Node) -> [Leaf] {
        switch node {
        case .leaf(let leaf):
            return [leaf]
        case .split(let split):
            return leaves(of: split.left) + leaves(of: split.right)
        }
    }

    // MARK: Live sync

    /// Debounced sync work, keyed by entry id. Main-thread only.
    private var pendingSyncs: [UUID: DispatchWorkItem] = [:]

    /// Stable-for-this-run ids for native tab groups, keyed by group
    /// identity. Transient by design: `tabGroupID` only needs to group
    /// entries of one run back together at the next restore. Main-thread only.
    private var tabGroupIDs: [ObjectIdentifier: UUID] = [:]

    /// Debounce a full snapshot sync for this controller's entry (~250ms):
    /// window drags and rapid split churn fire many triggers, one write
    /// suffices. Each sync then kicks the session-id capture loop.
    @MainActor
    func scheduleSync(_ controller: BaseTerminalController) {
        guard let entryID = controller.sessionLayoutEntryID else { return }
        pendingSyncs[entryID]?.cancel()
        let item = DispatchWorkItem { [weak controller] in
            guard let controller else { return }
            Self.syncAndCaptureSessionIDs(of: controller, entryID: entryID)
        }
        pendingSyncs[entryID] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    /// Run every pending debounced sync NOW. Called when a quit begins
    /// (`applicationShouldTerminate`), while every window is still fully
    /// alive, so a change made just before Cmd-Q isn't lost to the debounce
    /// window. (Individual `windowWillClose` during quit must NOT re-sync:
    /// sibling tabs are already closing, so live tab-group state is wrong
    /// there — only the final title is belt-and-braces synced.)
    @MainActor
    func flushPendingSyncs() {
        let items = pendingSyncs
        pendingSyncs.removeAll()
        for (_, item) in items where !item.isCancelled {
            item.perform()
            item.cancel() // the asyncAfter timer still fires; make it a no-op
        }
    }

    /// Force a FRESH sync of every currently-tracked controller (not just the
    /// pending debounced ones), capturing each pane's LATEST screen snapshot +
    /// byte offset (WP-D3). Called at quit: a session that changed only via
    /// output (the common case) never triggers the debounced sync, so without
    /// this the persisted snapshot would be stale and the agent's delta replay
    /// large — defeating the fast-restore. Cheap (≤600-row VT dump per pane,
    /// main-thread, while every window is still alive).
    @MainActor
    func syncAllTrackedNow() {
        var synced = Set<UUID>()
        for controller in BaseTerminalController.everyController {
            guard let entryID = controller.sessionLayoutEntryID,
                  synced.insert(entryID).inserted
            else { continue }
            syncEntry(controller)
        }
    }

    /// Sync now, then retry every 0.5s (up to ~30s) while any leaf still
    /// lacks its agent session id — the termio thread publishes ids only
    /// after OPEN completes (async). Same shape as
    /// `RemoteSessionManifest.captureSessionID`, but per-leaf.
    @MainActor
    static func syncAndCaptureSessionIDs(
        of controller: BaseTerminalController,
        entryID: UUID,
        attempt: Int = 0
    ) {
        // The window was closed (entry removed) or re-tracked; stop.
        guard controller.sessionLayoutEntryID == entryID else {
            if attempt > 0 { shared.capturingSessionIDs.remove(entryID) }
            return
        }

        shared.sync(controller)

        // One retry loop per entry: a sync triggered while one is running
        // has synced above, and the running loop keeps looking for the ids.
        // Each trigger used to start its own 30 s loop of full syncs.
        if attempt == 0 {
            guard !shared.capturingSessionIDs.contains(entryID) else { return }
        }
        guard attempt < 60, shared.entryHasMissingSessionIDs(entryID) else {
            shared.capturingSessionIDs.remove(entryID)
            return
        }
        shared.capturingSessionIDs.insert(entryID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak controller] in
            guard let controller else {
                shared.capturingSessionIDs.remove(entryID)
                return
            }
            syncAndCaptureSessionIDs(of: controller, entryID: entryID, attempt: attempt + 1)
        }
    }

    /// Entries with a session-id retry loop running. Main-thread only.
    private var capturingSessionIDs: Set<UUID> = []

    /// Snapshot the controller's live state into its entry, then refresh
    /// every sibling entry in the same native tab group. The sibling pass is
    /// what keeps group membership consistent: when a new tab joins (or a
    /// tab is torn off / reordered), only the changed controller gets a sync
    /// trigger, but `tabGroupID`/`tabIndex` changed for ALL members — without
    /// the refresh, restore would see the old members as ungrouped.
    @MainActor
    func sync(_ controller: BaseTerminalController) {
        syncEntry(controller)
        guard let group = controller.window?.tabGroup else { return }
        for sibling in group.windows {
            guard let siblingController = sibling.windowController as? BaseTerminalController,
                  siblingController !== controller,
                  siblingController.sessionLayoutEntryID != nil
            else { continue }
            syncEntry(siblingController)
        }
    }

    /// Snapshot ONE controller's live state into its entry: frame, tab-group
    /// membership, IPC names, title override, and the full split tree with
    /// per-leaf session ids read straight from libghostty. No sibling
    /// refresh — `sync(_:)` layers that on top (depth 1, no recursion).
    @MainActor
    private func syncEntry(_ controller: BaseTerminalController) {
        guard let entryID = controller.sessionLayoutEntryID else { return }
        let ipc = (NSApp.delegate as? AppDelegate)?.ipcServer

        let paneTabs = Self.paneTabs(controller.surfaceTree)
        let tree: Node? = controller.surfaceTree.root.map { root in
            Self.encodeNode(root) { pane in
                if let viewer = pane.viewerView {
                    var leaf = Leaf(
                        sessionID: nil,
                        title: pane.title,
                        ipcName: ipc?.registeredPaneName(forViewerPane: pane),
                        kind: "viewer",
                        viewerLocation: viewer.location,
                        viewerHomeLocation: viewer.homeLocation,
                        viewerOriginDirectory: viewer.originDirectory,
                        surfaceID: nil,
                        stashIndex: controller.surfaceTree.stashed.firstIndex(of: pane.id))
                    leaf.paneTab = paneTabs[pane.id]
                    return leaf
                }
                let view = pane.surfaceView
                // WP-D3: capture a fresh structured screen snapshot + byte
                // offset so restore paints instantly and the agent replays only
                // the gap. Nil for a fresh/exec pane → full-ring replay.
                let snap = view.flatMap { Self.liveScreenSnapshot(of: $0) }
                var leaf = Leaf(
                    // `boundRemoteSessionID` falls back to the id the surface
                    // was CREATED to attach when the live id is unavailable —
                    // surface creation can fail entirely (dark-wake
                    // OutOfMemory, T06b) and a sync in that state must not
                    // wipe the recorded session id (next launch would then
                    // drop the whole entry).
                    sessionID: view?.boundRemoteSessionID,
                    title: pane.title,
                    ipcName: view.flatMap { ipc?.registeredPaneName(forSurface: $0) },
                    surfaceID: view?.id.uuidString,
                    screenSnapshot: snap?.snapshot,
                    screenSnapshotOffset: snap?.offset,
                    banner: view?.paneBanner,
                    bannerShown: view?.paneBanner != nil && view?.paneBannerShown == true ? true : nil,
                    stashIndex: controller.surfaceTree.stashed.firstIndex(of: pane.id),
                    titleSetByUser: view?.isTitleUserSet == true ? true : nil,
                    tint: view?.backgroundTintNSColor.map(Self.tintHex))
                leaf.paneTab = paneTabs[pane.id]
                return leaf
            }
        }

        var frame: Frame?
        var tabGroupID: UUID?
        var tabIndex = 0
        // A parked workspace (single-window mode) is the size of the one
        // window, which it will have when shown.
        if controller.isParked, let window = WorkspaceHost.shared.window {
            frame = Frame(window.frame)
        }
        if let window = controller.window {
            frame = Frame(window.frame)
            // A closed tab can linger in `tabGroup.windows` until AppKit
            // releases it (seen live: the close-path sibling refresh ran
            // 250ms after `windowWillClose` and still counted the closed
            // window, leaving a stale group id). Count only windows that
            // are actually on screen (or minimized).
            if let group = window.tabGroup {
                let members = group.windows.filter { $0.isVisible || $0.isMiniaturized }
                if members.count > 1 {
                    tabGroupID = self.tabGroupID(for: group)
                    tabIndex = members.firstIndex(of: window) ?? 0
                }
            }
        }

        let ipcName: String? = (controller as? TerminalController)
            .flatMap { ipc?.registeredWindowName(forController: $0) }

        update(
            entryID,
            frame: frame,
            titleOverride: controller.titleOverride,
            windowTitleOverride: controller.windowTitleOverride,
            windowTitleSetByUser: controller.windowTitleIsUsers ? true : nil,
            ipcName: ipcName,
            tabGroupID: tabGroupID,
            tabIndex: tabIndex,
            tree: tree,
            paneSidebarPinned: controller.paneSidebarState.isExpanded,
            paneSidebarHidden: controller.paneSidebarState.isHidden,
            paneSidebarOrder: controller.paneSidebarPersistedOrder,
            paneSidebarWindowID: controller.paneSidebarState.windowID,
            deskVariant: .some(controller.deskVariant),
            frontmost: Self.isFrontmost(controller),
            paneStack: .some(controller.persistedPaneStack),
            tabColor: .some((controller as? TerminalController)?.persistedTabColor))
    }

    /// A pane tint as `Leaf.tint` stores it: sRGB `#RRGGBB`, rounded, so
    /// `NSColor(hex:)` (sRGB) gives the same color back.
    static func tintHex(_ color: NSColor) -> String {
        let c = color.resolvedSRGB
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }

    /// The restore order of the manifest's windows (each a tab group's
    /// entries, or one): as written, but the one that was in front last, so
    /// it ends in front — on show in single-window mode. Pure.
    static func frontmostLast(_ groups: [[Entry]]) -> [[Entry]] {
        let isFront: ([Entry]) -> Bool = { $0.contains { $0.frontmost == true } }
        return groups.filter { !isFront($0) } + groups.filter(isFront)
    }

    /// Whether `controller` is the window in front (`Entry.frontmost`).
    @MainActor
    static func isFrontmost(_ controller: BaseTerminalController) -> Bool {
        if controller.workspaceHost != nil {
            return WorkspaceHost.shared.active === controller
        }
        guard let window = controller.window else { return false }
        return window.isMainWindow || TerminalController.lastMain === controller
    }

    /// WP-D3: capture the surface's structured VT screen snapshot (base64) and
    /// the absolute agent-stream byte offset it reflects, for a fast,
    /// visually-correct re-attach. Nil for a local exec pane, a fresh pane with
    /// nothing applied, or on error — the pane then restores via the pre-WP-D3
    /// full-ring replay.
    @MainActor
    static func liveScreenSnapshot(
        of view: Ghostty.SurfaceView
    ) -> (snapshot: String, offset: UInt64)? {
        guard let surface = view.surface else { return nil }
        var out = ghostty_session_snapshot_s()
        guard ghostty_surface_session_snapshot(surface, &out) else { return nil }
        defer { ghostty_surface_free_session_snapshot(surface, &out) }
        guard let ptr = out.data, out.data_len > 0 else { return nil }
        let data = Data(bytes: ptr, count: Int(out.data_len))
        return (data.base64EncodedString(), out.byte_offset)
    }

    @MainActor
    private func tabGroupID(for group: NSWindowTabGroup) -> UUID {
        let key = ObjectIdentifier(group)
        if let existing = tabGroupIDs[key] { return existing }
        let id = UUID()
        tabGroupIDs[key] = id
        return id
    }
}
