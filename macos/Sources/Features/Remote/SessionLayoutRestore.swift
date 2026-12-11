import AppKit
import SwiftUI
import GhosttyKit

/// Session persistence (design doc §5, T06): the launch-time restore of
/// local-agent-backed windows recorded in the `SessionLayoutManifest`.
///
/// For every manifest entry this rebuilds the window at its persisted frame,
/// reconstructs the split tree with EXACT directions/ratios (native
/// `SplitTree` nodes — never the +split/+rearrange CLI, which cannot hit
/// exact ratios), and creates each leaf as a `.remote` surface that
/// re-`ATTACH`es its recorded agent session — the agent replays its retained
/// ring, so scrollback comes back and the pane's process was never touched.
///
/// Failure handling, per entry (mirrors the relay `restoreRemoteWindows`):
/// - never synced a tree → dropped (nothing to rebuild)
/// - agent unreachable → ALL entries kept untouched for the next launch
/// - every leaf session gone/uncaptured → dropped silently
/// - SOME leaves gone → the window is still restored; dead leaves ATTACH,
///   fail bring-up, and show their exited overlay (tree shape survives)
///
/// Crash safety: entries are never drained up front. A restored window
/// ADOPTS its existing manifest entry id (set before `remoteConnection`, so
/// the didSet registration hook sees it and does not register a duplicate)
/// and future syncs update the same entry in place — a crash mid-restore
/// leaves every not-yet-restored entry intact for the next launch.
extension AppDelegate {
    /// Kick off the launch-time layout restore. Synchronously marks the
    /// restore pending (suppressing the initial launch window), then dials
    /// the local agent and probes sessions off the main thread.
    func restoreSessionLayoutWindows() {
        guard ghostty.config.sessionPersistence else { return }

        let entries = SessionLayoutManifest.shared.allEntries()
        // Entries that never synced a tree have nothing to restore — drop
        // them now so they don't accumulate.
        for entry in entries where entry.tree == nil {
            SessionLayoutManifest.shared.remove(entry.id)
        }
        let localRestorable = entries.filter { $0.tree != nil }

        // We ALWAYS consult the agent, even when the local manifest is empty.
        // The agent is the crash-durable authority: after an app crash it keeps
        // running with every layout blob (design: sessions "survive app
        // crashes"), while THIS app-local manifest can regress — a crash
        // relaunch that rebuilt nothing then overwrote the file, dropping the
        // windows it never brought back. Reconciling the two here is what makes
        // agent-only windows — exactly the ones an app crash orphans — come
        // back automatically on the next launch instead of only via a manual
        // "Resume all". The agent is already warmed at launch (config load →
        // LocalAgentManager.warmUp), so this dial adds no new spawn.
        hasPendingSessionRestore = true

        LocalAgentManager.shared.sharedConnectionAsync { [weak self] connection in
            guard let self else { return }
            guard let connection else {
                // Agent unreachable: without a connection there is nothing to
                // ATTACH to, so keep every local entry untouched for the next
                // launch (the agent — and its live sessions — outlive this app,
                // so a retry recovers them). Never alert from the restore path.
                if !localRestorable.isEmpty {
                    Self.logger.warning("session restore: local agent unreachable; keeping \(localRestorable.count) manifest entries for next launch")
                }
                self.sessionLayoutRestoreFinished()
                return
            }
            // Pull the agent's authoritative layout roster and reconcile it with
            // the local entries, then liveness-probe every leaf off the main
            // thread (GET_CWD by session id answers ok=false for a dead/unknown
            // session, bounded timeout — same probe as the relay restore).
            DispatchQueue.global(qos: .userInitiated).async {
                let agentEntries = (RemoteLayoutRoster.get(handle: connection.handle) ?? [])
                    .compactMap(\.entry)
                let merged = Self.reconcileLayoutEntries(
                    local: localRestorable, agent: agentEntries)
                let probe = Self.probeSessions(entries: merged, handle: connection.handle)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // Adopt agent-only entries into the local manifest so
                    // restore's in-place sync tracks them and they persist here
                    // for the next launch (an id already local is left alone).
                    let localIDs = Set(localRestorable.map(\.id))
                    for entry in merged where !localIDs.contains(entry.id) {
                        SessionLayoutManifest.shared.adopt(entry)
                    }
                    self.presentRestoredSessionWindows(
                        entries: merged,
                        probe: probe,
                        connection: connection)
                    self.sessionLayoutRestoreFinished()
                }
            }
        }
    }

    /// Union the app-local layout entries with the agent's authoritative
    /// roster, keyed by manifest entry id. Local entries come first (preserving
    /// manifest order) and WIN on an id collision — the local copy is written
    /// before the agent push, so a crash can only make it fresher, never
    /// staler. Agent-only entries (the windows an app crash orphaned, kept alive
    /// by the ever-running agent) are appended in agent order. Entries without a
    /// tree are skipped on both sides. Pure/static so it is unit-testable
    /// without a live agent.
    static func reconcileLayoutEntries(
        local: [SessionLayoutManifest.Entry],
        agent: [SessionLayoutManifest.Entry]
    ) -> [SessionLayoutManifest.Entry] {
        var byID: [UUID: SessionLayoutManifest.Entry] = [:]
        var order: [UUID] = []
        for entry in local where entry.tree != nil {
            if byID[entry.id] == nil { order.append(entry.id) }
            byID[entry.id] = entry
        }
        for entry in agent where entry.tree != nil {
            guard byID[entry.id] == nil else { continue }
            byID[entry.id] = entry
            order.append(entry.id)
        }
        return order.compactMap { byID[$0] }
    }

    /// Restore is over (windows built, or nothing restorable). If it ended
    /// with zero windows on screen (agent dead, every session gone), give
    /// the user the initial window a plain launch would have opened — its
    /// creation was suppressed by `hasPendingSessionRestore` meanwhile.
    @MainActor
    private func sessionLayoutRestoreFinished() {
        hasPendingSessionRestore = false
        if TerminalController.all.isEmpty && ghostty.config.initialWindow {
            undoManager.disableUndoRegistration()
            _ = TerminalController.newWindow(ghostty)
            undoManager.enableUndoRegistration()
        }
        // Non-destructive agent upgrade: restore has settled, so this is a safe
        // moment to adopt a newer bundled agent build. Liveness is decided by the
        // AGENT's own session roster, never by counting the windows this restore
        // happened to build — a restore that built none (empty/stale manifest,
        // an unreachable agent, windows still under construction) is not evidence
        // that the agent is empty, and the refresh boots out its children.
        LocalAgentManager.shared.refreshLocalAgentIfStale(reason: "launch restore finished")
    }

    /// The tri-state liveness of every recorded session id (T06b). Blocking
    /// (bounded per-session RPC timeout) — background queue only.
    ///
    /// The distinction is what makes the drop policy safe: an empty
    /// `query_cwd` reply is NOT proof a session is gone (seen live: a fast
    /// relaunch races the agent's dead-peer detection, so every probe comes
    /// back empty while every shell is still alive). Only a POSITIVE
    /// not-found from the agent may forget a persisted entry; a
    /// timeout/transport failure / older-agent reply stays `.unknown` and the
    /// entry is kept.
    enum SessionLiveness { case alive, dead, unknown }

    /// Every session id recorded across `entries`, in manifest order, deduped.
    static func recordedSessionIDs(
        _ entries: [SessionLayoutManifest.Entry]
    ) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for entry in entries {
            guard let tree = entry.tree else { continue }
            for leaf in SessionLayoutManifest.leaves(of: tree) {
                guard let sid = leaf.sessionID, !sid.isEmpty,
                      seen.insert(sid).inserted else { continue }
                ids.append(sid)
            }
        }
        return ids
    }

    /// Map a `LIST_SESSIONS` roster onto the same tri-state the per-session probe
    /// produces: an id the agent listed is `.alive` in the probe's sense of
    /// "the agent still knows this session" (a retained tombstone included — it
    /// is RELAUNCH-able, and dropping its window is exactly the reboot-floor
    /// regression the drop policy exists to prevent), an id absent from a roster
    /// the agent DID return is a positive not-found, and no roster at all
    /// (`nil`) is not an answer, so every id stays `.unknown`. Pure/static so
    /// the mapping is testable without an agent.
    static func liveness(
        forRecorded ids: [String],
        roster: [BrowsedSession]?
    ) -> [String: SessionLiveness] {
        guard let roster else {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, .unknown) })
        }
        let known = Set(roster.map(\.id))
        return Dictionary(uniqueKeysWithValues: ids.map {
            ($0, known.contains($0) ? SessionLiveness.alive : .dead)
        })
    }

    /// The tri-state liveness of every recorded session id, in ONE round trip.
    /// Blocking — background queue only.
    ///
    /// This used to be a sequential `GET_CWD` probe PER SESSION, each with a 5s
    /// timeout, and restore presents no window until the whole loop finishes: a
    /// 95-session layout paid 95 serial round trips (and up to 95×5s if the agent
    /// was slow) before the first window appeared. `LIST_SESSIONS` returns the
    /// agent's entire table at once and answers exactly the same question.
    ///
    /// The per-session probe stays as the fallback for a roster we could not get
    /// (transport failure, or an agent that answers `LIST_SESSIONS` with nothing
    /// we can decode): the slow path is better than treating every session as
    /// unknown, and it keeps this identical to today's behavior across a skew.
    private static func probeSessions(
        entries: [SessionLayoutManifest.Entry],
        handle: ghostty_remote_connection_t
    ) -> [String: SessionLiveness] {
        let ids = recordedSessionIDs(entries)
        if ids.isEmpty { return [:] }
        if let roster = RemoteSessionRoster.list(handle: handle, timeoutMs: 5000) {
            return liveness(forRecorded: ids, roster: roster)
        }
        Self.logger.warning("session restore: LIST_SESSIONS unavailable; falling back to \(ids.count) per-session probes")
        var result = [String: SessionLiveness]()
        for sid in ids {
            let code = sid.withCString {
                ghostty_remote_connection_probe_session(handle, $0, 5000)
            }
            result[sid] = switch code {
            case 1: .alive
            case 0: .dead
            default: .unknown
            }
        }
        return result
    }

    /// Build every restorable window on the main thread. Entries sharing a
    /// `tabGroupID` come back as native tabs of one window, in `tabIndex`
    /// order; the rest are standalone windows in manifest order.
    @MainActor
    private func presentRestoredSessionWindows(
        entries: [SessionLayoutManifest.Entry],
        probe: [String: SessionLiveness],
        connection: RemoteConnection
    ) {
        // Double-restore guard: an entry already bound to an open window
        // (its controller carries the entry id) must not be rebuilt — the
        // second ATTACH would evict the live pane.
        let openEntryIDs = Set(TerminalController.all.compactMap(\.sessionLayoutEntryID))

        // Group tab siblings, preserving manifest order between groups.
        var groups: [[SessionLayoutManifest.Entry]] = []
        var groupIndex: [UUID: Int] = [:]
        for entry in entries {
            if let gid = entry.tabGroupID {
                if let idx = groupIndex[gid] {
                    groups[idx].append(entry)
                } else {
                    groupIndex[gid] = groups.count
                    groups.append([entry])
                }
            } else {
                groups.append([entry])
            }
        }

        // The window that was in front comes back last, so it is in front
        // again — or, in single-window mode, on show (`Entry.frontmost`).
        // Their place in the opened order is the saved layout's, whatever
        // order they are restored in (`openedOrder`).
        let savedPlace = Dictionary(
            groups.joined().enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let firstPlace = BaseTerminalController.reserveOpenedOrders(savedPlace.count)
        groups = SessionLayoutManifest.frontmostLast(groups)

        var restoredCount = 0
        var lastRestored: (controller: TerminalController, entry: SessionLayoutManifest.Entry)?
        for group in groups {
            var tabParent: NSWindow?
            for entry in group.sorted(by: { $0.tabIndex < $1.tabIndex }) {
                guard !openEntryIDs.contains(entry.id), let tree = entry.tree else { continue }

                // Drop policy (T06b): forget an entry ONLY when every leaf is
                // POSITIVELY dead. A leaf whose probe was inconclusive
                // (`.unknown` — fast-relaunch race, timeout, older agent) or a
                // leaf with no recorded id is NOT proof the session is gone, so
                // the entry is kept and rebuilt; `.unknown` leaves attach and
                // (if the agent truly lost them) show their exited overlay,
                // while a live session re-attaches normally. Losing a persisted
                // layout to a transient probe failure is worse than a stale
                // entry that recovers on the next launch.
                let leaves = SessionLayoutManifest.leaves(of: tree)
                let liveness: (SessionLayoutManifest.Leaf) -> SessionLiveness = { leaf in
                    guard let sid = leaf.sessionID, !sid.isEmpty else { return .unknown }
                    return probe[sid] ?? .unknown
                }
                let allDead = leaves.allSatisfy { liveness($0) == .dead }
                guard !allDead else {
                    Self.logger.info("session restore: all \(leaves.count) leaf sessions POSITIVELY dead; dropping entry \(entry.id.uuidString, privacy: .public)")
                    SessionLayoutManifest.shared.remove(entry.id)
                    continue
                }

                if let controller = presentRestoredSessionWindow(
                    entry: entry,
                    connection: connection,
                    tabParent: tabParent
                ) {
                    restoredCount += 1
                    controller.openedOrder = firstPlace + (savedPlace[entry.id] ?? 0)
                    lastRestored = (controller, entry)
                    // One window, no tabs, in single-window mode: tab
                    // siblings come back as workspaces of their own.
                    if !WindowMode.isSingle {
                        tabParent = controller.window ?? tabParent
                    }
                }
            }
        }
        if let (front, entry) = lastRestored {
            Self.showRestoredFront(front, entry: entry)
        }
        if restoredCount > 0 {
            Self.logger.info("session restore: restored \(restoredCount) window(s)")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Rebuild ONE window from its manifest entry: split tree with per-leaf
    /// ATTACH surfaces, frame, title override, IPC names. Returns nil only
    /// if libghostty is not initialized (cannot create surfaces).
    @MainActor
    private func presentRestoredSessionWindow(
        entry: SessionLayoutManifest.Entry,
        connection: RemoteConnection,
        tabParent: NSWindow?,
        bindLocal: Bool = true,
        reanchorFrame: Bool = false
    ) -> TerminalController? {
        guard let app = ghostty.app, let tree = entry.tree else { return nil }

        // Settle the window's name FIRST: every pane is baked with it as
        // `GHOZTTY_WINDOW_NAME`, and the surfaces are built before the
        // controller exists. The persisted target when it is still free (a
        // LOCAL restore only — see the registration below), else a fresh one.
        let persistedName = Self.restoredWindowName(
            persisted: entry.ipcName,
            bindLocal: bindLocal,
            isTaken: { ipcServer.isWindowNameTaken($0) })
        let windowName = persistedName ?? BaseTerminalController.mintWindowName()

        // Each leaf ATTACHes its recorded session over the connection. Dead
        // sessions attach anyway and show their exited overlay — the tree shape
        // must survive partial death.
        let root = Self.makeSessionLayoutRoot(
            tree: tree, connection: connection, app: app, windowName: windowName)

        return presentRestoredWindow(
            entry: entry, tree: tree, root: root,
            windowName: windowName, persistedName: persistedName,
            connection: connection, tabParent: tabParent,
            bindLocal: bindLocal, reanchorFrame: reanchorFrame)
    }

    /// Single-window mode: every restored window is a workspace, parked but
    /// the first; the last restored (the one that was in front) goes on
    /// show, at its own frame. Nothing to do in `separate` mode, where it
    /// came up last and so is in front.
    @MainActor
    static func showRestoredFront(_ front: TerminalController, entry: SessionLayoutManifest.Entry) {
        guard let host = front.workspaceHost else { return }
        host.show(front, makeKey: true)
        if let frame = entry.frame, let window = host.window {
            window.setFrame(frame.rect, display: true)
        }
    }

    /// Everything a restored window gets once its panes exist (`root`, built
    /// from `tree`): the controller, its saved layout state, frame, titles,
    /// names, focus and the manifest binding. Split from
    /// `presentRestoredSessionWindow` so a test can restore a window through
    /// the same code without an agent (`connection` nil: local panes).
    @MainActor
    func presentRestoredWindow(
        entry: SessionLayoutManifest.Entry,
        tree: SessionLayoutManifest.Node,
        root: SplitTree<PaneView>.Node,
        windowName: String,
        persistedName: String?,
        connection: RemoteConnection?,
        tabParent: NSWindow?,
        bindLocal: Bool,
        reanchorFrame: Bool
    ) -> TerminalController {
        let restoredTree = SplitTree<PaneView>(root: root, zoomed: nil, stashed: [])
            .withStash(SessionLayoutManifest.stashedIDs(tree: tree, panes: root.leaves()))
            .withTabs(SessionLayoutManifest.tabGroups(tree: tree, panes: root.leaves()))
        let controller = TerminalController(ghostty, withSurfaceTree: restoredTree)
        controller.windowName = windowName

        // The pane sidebar's own layout BEFORE the window first lays out.
        // Its column already is what it will be: the expanded/hidden flags
        // are shared by every window (`PaneSidebarSharedState`, from the
        // defaults), so the entry's own copy of them is not applied — each
        // window restoring its own would fight over them.
        if let order = entry.paneSidebarOrder { controller.paneSidebarState.order = order }
        if let id = entry.paneSidebarWindowID { controller.paneSidebarState.windowID = id }
        controller.deskVariant = entry.deskVariant
        // Every blade stays a blade (`PaneStackState.Persisted`).
        controller.adoptPersistedPaneStack(entry.paneStack)

        // For a LOCAL resume/restore, adopt the manifest entry so the window is
        // itself restorable and detaches-on-close. Ordering matters: the entry id
        // must be set before `remoteConnection` (whose didSet would otherwise
        // register a DUPLICATE entry for a local-machine connection) and before
        // the window loads (windowDidLoad gates AppKit restorability off for
        // tracked windows). For a cross-machine resume (`bindLocal == false`) the
        // entry id belongs to the OTHER machine — leave it unbound; the remote
        // connection is not `isLocalMachine`, so the didSet registers nothing.
        if bindLocal { controller.sessionLayoutEntryID = entry.id }
        if let connection {
            controller.remoteConnection = connection
            controller.remoteMachine = connection.machine
        }

        // The pane focused last (else the first, as a fresh window does) —
        // never a blade: focusing one would bring it back out. Decided
        // before the window is shown, which notes a focus of its own.
        let focusTarget = controller.restoredFocusTarget()

        // A parked workspace (single-window mode) has no window: the window's
        // frame and showing it belong to the workspace on show. Everything
        // else below — titles, names, focus, the manifest — is its own.
        if let window = controller.window {
        if bindLocal {
            // The window usually loaded during init, BEFORE the entry id above
            // bound — re-apply the AppKit-restoration gate now that it has.
            controller.disableAppKitRestorationForSessionLayout()
        }

        if let tabParent {
            if tabParent.isMiniaturized { tabParent.deminiaturize(nil) }
            tabParent.addTabbedWindowSafely(window, ordered: .above)
        }
        // Standalone windows (and the first tab of a group) get their persisted
        // frame BEFORE showWindow as well: the surfaces' first real layout (and
        // therefore the grid size their termio threads carry into ATTACH) then
        // happens at the final size instead of the config default, so the
        // agent-side PTY winsize starts correct instead of relying on a
        // corrective RESIZE after the window grows ("big window, small
        // content"). showWindow can re-apply default sizing on the way to
        // screen, so the frame is asserted again right after (that second set
        // is a no-op when showWindow left it alone).
        let persistedRect: NSRect? = if tabParent == nil, let frame = entry.frame {
            reanchorFrame ? Self.reanchoredFrame(frame.rect) : frame.rect
        } else { nil }
        if let rect = persistedRect {
            window.setFrame(rect, display: true)
        }
        if let focusTarget { controller.focusOnFirstShow(focusTarget) }
        controller.showWindow(self)
        // Tab siblings inherit the group's frame. A cross-machine resume
        // re-anchors the frame to a visible local screen (the owning machine's
        // coordinates may be off every display here).
        if let rect = persistedRect {
            window.setFrame(rect, display: true)
        }
        } else {
            // Sized to the window, so its panes ATTACH at the grid they
            // will have on show.
            WorkspaceHost.shared.present(controller, activate: false)
        }

        if let tabColor = entry.tabColor { controller.restoreTabColor(tabColor) }

        // The user-set window title, through the same property a manual
        // rename sets, so it survives later shell OSC title updates.
        if let title = entry.titleOverride, !title.isEmpty {
            controller.titleOverride = title
        }

        // The user-set WINDOW-level title (pins the titlebar over any
        // tab/pane title). Per-controller storage, so restore order within
        // a tab group doesn't matter — the group scan finds the holder.
        if let title = entry.windowTitleOverride, !title.isEmpty {
            controller.windowTitleIsUsers = entry.windowTitleSetByUser == true
            controller.windowTitleOverride = title
        }

        // Put restored windows/panes back in the IPC target registry under
        // their persisted names (existing live registrations win — same
        // idempotent semantics as the CLI). Only for a LOCAL resume/restore: a
        // cross-machine resumed window is not addressable by the OTHER machine's
        // names (they belong to that machine's IPC namespace).
        let leafInfos = SessionLayoutManifest.leaves(of: tree)
        let views = root.leaves()
        if bindLocal {
            if let persistedName {
                ipcServer.registerRestoredRemoteWindow(name: persistedName, controller: controller)
            }
            for (leaf, pane) in zip(leafInfos, views) {
                guard let name = leaf.ipcName, !name.isEmpty else { continue }
                if let surface = pane.surfaceView {
                    ipcServer.registerRestoredPane(name: name, controller: controller, surface: surface)
                } else if pane.viewerView != nil {
                    ipcServer.registerRestoredViewerPane(name: name, controller: controller, pane: pane)
                }
            }
        }

        if let target = focusTarget {
            controller.focusedSurface = target.surfaceView
            DispatchQueue.main.async {
                Ghostty.moveFocus(to: target, from: nil)
            }
        }

        // Re-sync the adopted entry against the live window (frame after
        // showWindow, confirmed session ids once the termio threads publish
        // them — dropped leaves may have changed the recorded topology). Only
        // when the entry is bound to the LOCAL manifest.
        if bindLocal {
            SessionLayoutManifest.syncAndCaptureSessionIDs(of: controller, entryID: entry.id)
        }

        return controller
    }

    /// Clamp a window frame that came from ANOTHER machine's manifest onto a
    /// visible local screen (T18 cross-machine "Resume all"): if the frame does
    /// not intersect any screen (the owning machine had a different display
    /// arrangement), re-center a same-sized window on the main screen's visible
    /// area, also shrinking it to fit if necessary.
    @MainActor
    private static func reanchoredFrame(_ rect: NSRect) -> NSRect {
        let intersectsAny = NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
        if intersectsAny { return rect }
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 100, y: 100, width: 800, height: 600)
        let w = min(rect.width, visible.width)
        let h = min(rect.height, visible.height)
        let x = visible.origin.x + (visible.width - w) / 2
        let y = visible.origin.y + (visible.height - h) / 2
        return NSRect(x: x, y: y, width: w, height: h)
    }

    /// Build a live split-tree root from a manifest tree, each leaf a `.remote`
    /// surface that re-`ATTACH`es its recorded session over `connection`. Shared
    /// by launch restore (`presentRestoredSessionWindow`) and in-place recovery
    /// (`rebuildSessionLayoutController`). Dead sessions attach anyway and show
    /// their exited overlay (or, when the agent restarted, auto-RELAUNCH) — the
    /// tree shape must survive partial death.
    @MainActor
    static func makeSessionLayoutRoot(
        tree: SessionLayoutManifest.Node,
        connection: RemoteConnection,
        app: ghostty_app_t,
        windowName: String
    ) -> SplitTree<PaneView>.Node {
        makeRestoredRoot(tree: tree, app: app, windowName: windowName) { cfg in
            cfg.remoteMachine = connection.machine
            cfg.remoteConnection = connection.handle
            cfg.connectionKeepAlive = connection
        }
    }

    /// Build a restored window's panes from a manifest tree: viewers re-open
    /// what they showed, terminals come up through `configure` (the agent
    /// connection their session re-`ATTACH`es over; a test's local command)
    /// and get back everything of theirs that is not the session's — the
    /// pane's id, title, banner and tint.
    @MainActor
    static func makeRestoredRoot(
        tree: SessionLayoutManifest.Node,
        app: ghostty_app_t,
        windowName: String,
        configure: (inout Ghostty.SurfaceConfiguration) -> Void
    ) -> SplitTree<PaneView>.Node {
        SessionLayoutManifest.makeTreeNode(tree) { leaf -> PaneView in
            // Viewer leaves have no agent session: restore by re-opening the
            // viewed file/URL. Missing files render an in-page error rather
            // than failing the tree.
            if leaf.isViewer {
                let location = leaf.viewerLocation ?? ""
                return PaneView(viewer: ViewerView(
                    location: location,
                    homeLocation: leaf.viewerHomeLocation ?? location,
                    originDirectory: leaf.viewerOriginDirectory))
            }

            var cfg = sessionLayoutLeafConfig(leaf: leaf, windowName: windowName)
            configure(&cfg)
            // Recreate the pane under its PERSISTED surface uuid (wp3 pane
            // identity) so `+list` ids and the shell's baked GHOZTTY_PANE_ID
            // stay valid across the relaunch. Nil (older manifest) mints fresh.
            let view = Ghostty.SurfaceView(
                app,
                baseConfig: cfg,
                uuid: leaf.surfaceID.flatMap { UUID(uuidString: $0) })
            // Seed the last-synced pane title; live OSC titles (if the
            // session emits them) take over after re-attach — unless the
            // user set it, which pins it as it did before the relaunch.
            if let title = leaf.title, !title.isEmpty {
                if leaf.titleSetByUser == true {
                    view.setUserTitle(title)
                } else {
                    view.setTitle(title)
                }
            }
            // Re-apply the persisted sticky banner: app-side overlay state,
            // not part of the agent's PTY replay, so this is its only way
            // back after a relaunch.
            if let banner = leaf.banner, !banner.isEmpty {
                view.paneBannerShown = leaf.bannerShown == true
                view.paneBanner = banner
                // As it was left: a restored banner is no news.
                view.paneBannerUnseen = false
            }
            return PaneView(surface: view)
        }
    }

    /// The connection-independent part of a restored terminal leaf's surface
    /// config: the session to re-`ATTACH`, its WP-D3 snapshot, and the
    /// window name. Split out of `makeSessionLayoutRoot` so it is testable
    /// without a live agent connection.
    ///
    /// The window name matters on an agent RESTART (a cold start / reboot):
    /// the session comes back as a tombstone and the agent RELAUNCHes it
    /// with the env this config carries (`Remote.zig` sends its live copy —
    /// the agent's on-disk record has none). Without the name here the
    /// respawned shell got `GHOZTTY_PANE_ID` (from the persisted surface
    /// uuid) but no `GHOZTTY_WINDOW_NAME`, unlike every freshly spawned
    /// pane. On an ALIVE re-attach the child keeps the env it was spawned
    /// with and this has no effect.
    static func sessionLayoutLeafConfig(
        leaf: SessionLayoutManifest.Leaf,
        windowName: String
    ) -> Ghostty.SurfaceConfiguration {
        var cfg = Ghostty.SurfaceConfiguration()
        cfg.remoteSessionId = leaf.sessionID
        cfg.environmentVariables["GHOZTTY_WINDOW_NAME"] = windowName
        // The pane's own tint: the surface applies it once its IO is up, as
        // it does for a split that inherits one.
        if let hex = leaf.tint, let color = NSColor(hex: hex) {
            cfg.backgroundTint = Color(color)
            cfg.backgroundTintNSColor = color
        }
        // WP-D3: seed the persisted structured screen snapshot + byte offset
        // so the pane paints instantly at the correct size and the agent
        // replays only the gap since detach. Both required together — an
        // undecodable/absent snapshot leaves offset 0 → full-ring replay.
        if let b64 = leaf.screenSnapshot,
           let offset = leaf.screenSnapshotOffset,
           let data = Data(base64Encoded: b64), !data.isEmpty {
            cfg.remoteRestoreSnapshot = data
            cfg.remoteRestoreByteOffset = offset
        }
        return cfg
    }

    /// The persisted window target a restored window may re-adopt, or nil
    /// when it must take a fresh name: there is none, the restore is a
    /// cross-machine resume (`bindLocal == false` — the name belongs to the
    /// other machine's IPC namespace), or a live window already holds it.
    /// Nil is what keeps a pane from being baked with ANOTHER window's name,
    /// which `+close --target=$GHOZTTY_WINDOW_NAME` would then close.
    static func restoredWindowName(
        persisted: String?,
        bindLocal: Bool,
        isTaken: (String) -> Bool
    ) -> String? {
        guard bindLocal, let persisted, !persisted.isEmpty, !isTaken(persisted) else { return nil }
        return persisted
    }

    // MARK: In-place recovery (T12e)

    /// The shared local-agent connection's transport is CONFIRMED down while
    /// the app stayed up (`LocalAgentManager` has already ruled out a
    /// self-healing heartbeat blip — see `evaluateSharedLinkDrop`). Re-dial the
    /// agent ONCE and rebuild every open local-agent window in place: each leaf
    /// re-`ATTACH`es its recorded session. If the agent itself restarted
    /// (a crash + launchd KeepAlive respawn, T12d) the attach finds a
    /// relaunchable tombstone that the new agent materialized from disk
    /// metadata (T12b) and auto-RELAUNCHes with the "--- session restarted ---"
    /// banner (T12c); if only the transport failed, the same sessions are still
    /// live and simply re-attach. No app relaunch; the local machine pill is
    /// never shown (isLocalMachine). Wired to
    /// `LocalAgentManager.onSharedConnectionDrop`. Main-thread only.
    @MainActor
    func recoverSessionLayoutInPlace() {
        guard ghostty.config.sessionPersistence else { return }
        // Quit deliberately closes the transport; don't fight it.
        guard !isQuitting else { return }
        // A `reconnecting → dead` double-edge (or a second drop mid-recovery)
        // must not kick two concurrent re-dials.
        guard !isRecoveringSessionLayout else { return }

        // Only windows actually backed by the local agent (a bound layout entry).
        let hasLocalWindows = TerminalController.all.contains {
            $0.sessionLayoutEntryID != nil
        }
        guard hasLocalWindows else {
            // Nothing to rebuild: drop the dead shared connection so the next
            // new window re-dials it lazily.
            LocalAgentManager.shared.invalidateShared()
            return
        }

        isRecoveringSessionLayout = true
        Self.logger.warning(
            "session recovery: shared local-agent link confirmed down; re-dialing the agent to rebuild local windows in place")

        LocalAgentManager.shared.reconnectSharedForRecovery { [weak self] connection in
            guard let self else { return }
            defer { self.isRecoveringSessionLayout = false }
            guard let connection else {
                Self.logger.error(
                    "session recovery: local agent did not come back; local windows stay disconnected until the next app relaunch")
                return
            }
            self.rebuildOpenSessionLayoutWindows(connection: connection)
        }
    }

    /// Rebuild every currently-open local-agent window onto the freshly-dialed
    /// `connection`. Controllers that closed during the re-dial are skipped.
    /// Main-thread only.
    @MainActor
    private func rebuildOpenSessionLayoutWindows(connection: RemoteConnection) {
        guard let app = ghostty.app else { return }
        let entries = Dictionary(
            SessionLayoutManifest.shared.allEntries().map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var rebuilt = 0
        for controller in TerminalController.all {
            guard let entryID = controller.sessionLayoutEntryID,
                  let entry = entries[entryID],
                  let tree = entry.tree else { continue }
            rebuildSessionLayoutController(
                controller, entry: entry, tree: tree, connection: connection, app: app)
            rebuilt += 1
        }
        if rebuilt > 0 {
            Self.logger.warning(
                "session recovery: rebuilt \(rebuilt) local window(s) on the restarted agent")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Rebuild ONE already-open controller's split tree in place on `connection`
    /// (the WP-D1 reconnect-swap mechanism — replace `surfaceTree` on the live
    /// controller — but with the FULL manifest topology, not a single root
    /// pane). The window/frame/title stay; the old dead-transport surfaces are
    /// released with the old tree, and the old shared connection frees once its
    /// last surface deallocates. Main-thread only.
    ///
    /// The replacement leaves re-ATTACH the SAME agent sessions the old leaves
    /// were on, so the old leaves leaving the tree must NOT be read as "the user
    /// closed these panes" — `SessionCloseIntentPolicy` spares any departing
    /// leaf whose session the new tree still references, which is what keeps a
    /// rebuild from CLOSEing the sessions it just recovered when those orphaned
    /// surfaces eventually deallocate.
    @MainActor
    private func rebuildSessionLayoutController(
        _ controller: TerminalController,
        entry: SessionLayoutManifest.Entry,
        tree: SessionLayoutManifest.Node,
        connection: RemoteConnection,
        app: ghostty_app_t
    ) {
        // The controller survives the rebuild, so its CURRENT name is the
        // one to bake into the rebuilt panes.
        let root = Self.makeSessionLayoutRoot(
            tree: tree, connection: connection, app: app,
            windowName: controller.windowName)

        // Adopt the fresh connection (didSet rebinds the link observer to it;
        // the entry id is already bound so no duplicate registration) and swap
        // the rebuilt tree in.
        // The window's blades and focus history, by leaf position: a viewer
        // comes back with a new id, so its row would otherwise be a new row,
        // laid out side by side.
        let stack = controller.persistedPaneStack ?? entry.paneStack
        controller.remoteConnection = connection
        controller.remoteMachine = connection.machine
        controller.surfaceTree = SplitTree(root: root, zoomed: nil, stashed: [])
            .withStash(SessionLayoutManifest.stashedIDs(tree: tree, panes: root.leaves()))
            .withTabs(SessionLayoutManifest.tabGroups(tree: tree, panes: root.leaves()))
        controller.adoptPersistedPaneStack(stack)

        // Re-register pane IPC names against the NEW surfaces (the window name,
        // being controller-keyed, is unaffected — the controller is the same).
        let leafInfos = SessionLayoutManifest.leaves(of: tree)
        let views = root.leaves()
        for (leaf, pane) in zip(leafInfos, views) {
            guard let name = leaf.ipcName, !name.isEmpty else { continue }
            if let surface = pane.surfaceView {
                ipcServer.registerRestoredPane(
                    name: name, controller: controller, surface: surface)
            } else if pane.viewerView != nil {
                ipcServer.registerRestoredViewerPane(
                    name: name, controller: controller, pane: pane)
            }
        }

        // The pane focused last — never a blade: focusing one would bring
        // it back out.
        if let target = controller.restoredFocusTarget() {
            controller.focusedSurface = target.surfaceView
            DispatchQueue.main.async {
                Ghostty.moveFocus(to: target, from: nil)
            }
        }

        // The relaunched shells publish fresh session ids; re-sync so the
        // manifest tracks them for the NEXT restore.
        SessionLayoutManifest.syncAndCaptureSessionIDs(of: controller, entryID: entry.id)
    }

    // MARK: Resume all (T18)

    /// Resume ALL of `machine`'s windows on the local machine: pull the
    /// agent-owned layout blobs (`GET_LAYOUTS`) + probe each leaf's liveness over
    /// the machine's transport, then rebuild the full window/tab/split topology
    /// locally, ATTACHing each leaf to its still-running session. The processes
    /// keep running on their host agent; only the viewer windows are local.
    /// `machine == nil` ⇒ the LOCAL agent, and the rebuild is sourced from the
    /// AGENT's copy of the layout (not the local file), so it works even with an
    /// empty local manifest — the property another machine relies on.
    /// User-initiated, so failures surface an alert.
    @MainActor
    func resumeAllSessions(machine: Machine?) {
        if let machine {
            resumeAllRemoteSessions(machine: machine)
        } else {
            resumeAllLocalSessions()
        }
    }

    @MainActor
    private func resumeAllLocalSessions() {
        LocalAgentManager.shared.sharedConnectionAsync { [weak self] connection in
            guard let self else { return }
            guard let connection else {
                self.presentResumeAllUnreachable(name: "the local session agent")
                return
            }
            self.pullAndResumeAll(connection: connection, bindLocal: true, reanchor: false)
        }
    }

    @MainActor
    private func resumeAllRemoteSessions(machine: Machine) {
        if let base = machine.relayBase, let device = machine.deviceID {
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let token = await RelayAccount.resolveToken() else {
                    Self.presentSignInRequiredAlert()
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let handle = AppDelegate.dialRelay(base: base, device: device, token: token)
                    DispatchQueue.main.async {
                        guard let self else {
                            if let handle { ghostty_remote_connection_free(handle) }
                            return
                        }
                        guard let handle else {
                            self.presentResumeAllUnreachable(name: machine.name)
                            return
                        }
                        let connection = RemoteConnection(handle: handle, machine: machine)
                        self.pullAndResumeAll(connection: connection, bindLocal: false, reanchor: true)
                    }
                }
            }
        } else {
            let host = machine.host
            let port = machine.port
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let handle = host.withCString { ghostty_remote_connection_new_tcp($0, port) }
                DispatchQueue.main.async {
                    guard let self else {
                        if let handle { ghostty_remote_connection_free(handle) }
                        return
                    }
                    guard let handle else {
                        self.presentResumeAllUnreachable(name: machine.name)
                        return
                    }
                    let connection = RemoteConnection(handle: handle, machine: machine)
                    self.pullAndResumeAll(connection: connection, bindLocal: false, reanchor: true)
                }
            }
        }
    }

    /// GET_LAYOUTS + liveness-probe off the main thread, then rebuild on main.
    @MainActor
    private func pullAndResumeAll(connection: RemoteConnection, bindLocal: Bool, reanchor: Bool) {
        let handle = connection.handle
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let layouts = RemoteLayoutRoster.get(handle: handle) ?? []
            let entries = layouts.compactMap { $0.entry }
            let probe = Self.probeSessions(entries: entries, handle: handle)
            DispatchQueue.main.async {
                guard let self else { return }
                self.presentResumedTopology(
                    entries: entries,
                    probe: probe,
                    connection: connection,
                    bindLocal: bindLocal,
                    reanchor: reanchor)
            }
        }
    }

    /// Rebuild every window in `entries` on `connection` (mirrors
    /// `presentRestoredSessionWindows`: group tab siblings, drop all-dead
    /// windows, build each). `bindLocal` adopts the local manifest (local resume,
    /// so the windows are restorable again); `reanchor` re-clamps frames onto a
    /// visible local screen (cross-machine).
    @MainActor
    private func presentResumedTopology(
        entries: [SessionLayoutManifest.Entry],
        probe: [String: SessionLiveness],
        connection: RemoteConnection,
        bindLocal: Bool,
        reanchor: Bool
    ) {
        guard !entries.isEmpty else {
            presentResumeAllEmpty()
            return
        }

        // For a LOCAL resume, skip an entry already bound to an open window (the
        // double-attach guard). For a cross-machine resume the entry ids belong
        // to the other machine, so the guard doesn't apply.
        let openEntryIDs = bindLocal
            ? Set(TerminalController.all.compactMap(\.sessionLayoutEntryID))
            : Set<UUID>()

        // Group tab siblings, preserving order between groups.
        var groups: [[SessionLayoutManifest.Entry]] = []
        var groupIndex: [UUID: Int] = [:]
        for entry in entries {
            if let gid = entry.tabGroupID {
                if let idx = groupIndex[gid] {
                    groups[idx].append(entry)
                } else {
                    groupIndex[gid] = groups.count
                    groups.append([entry])
                }
            } else {
                groups.append([entry])
            }
        }

        var resumedCount = 0
        for group in groups {
            var tabParent: NSWindow?
            for entry in group.sorted(by: { $0.tabIndex < $1.tabIndex }) {
                if openEntryIDs.contains(entry.id) { continue }
                guard let tree = entry.tree else { continue }

                // Skip a window whose leaves are ALL positively dead — nothing
                // live to attach. `.unknown` leaves are rebuilt (attach anyway).
                let leaves = SessionLayoutManifest.leaves(of: tree)
                let liveness: (SessionLayoutManifest.Leaf) -> SessionLiveness = { leaf in
                    guard let sid = leaf.sessionID, !sid.isEmpty else { return .unknown }
                    return probe[sid] ?? .unknown
                }
                if leaves.allSatisfy({ liveness($0) == .dead }) { continue }

                if let controller = presentRestoredSessionWindow(
                    entry: entry,
                    connection: connection,
                    tabParent: tabParent,
                    bindLocal: bindLocal,
                    reanchorFrame: reanchor
                ) {
                    resumedCount += 1
                    tabParent = controller.window ?? tabParent
                }
            }
        }

        if resumedCount > 0 {
            Self.logger.info("resume all: rebuilt \(resumedCount) window(s)")
            NSApp.activate(ignoringOtherApps: true)
        } else {
            presentResumeAllEmpty()
        }
    }

    @MainActor
    private func presentResumeAllUnreachable(name: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn't resume sessions"
        alert.informativeText = "\(name) is not reachable."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @MainActor
    private func presentResumeAllEmpty() {
        let alert = NSAlert()
        alert.messageText = "Nothing to resume"
        alert.informativeText = "No saved window layout was found for this machine, or its sessions are no longer running. You can still resume individual sessions from the list."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
