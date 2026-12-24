import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// The drag payload for a pane. Its contents are only a type marker —
    /// the authoritative reference to the dragged pane is
    /// `PaneDragSession.shared.pane`, which is safe because pane drags are
    /// `withinApplication` only.
    static let ghosttyPaneId = UTType(exportedAs: "com.dzearing.ghoztty.paneId")
}

extension NSPasteboard.PasteboardType {
    static let ghosttyPaneId = NSPasteboard.PasteboardType(UTType.ghosttyPaneId.identifier)
}

/// Where the drop would land, for the views that draw it.
@MainActor
final class PaneDropFeedback: ObservableObject {
    @Published fileprivate(set) var target: PaneDropTarget?
}

/// The one in-flight pane drag, app-wide.
///
/// A drag crosses windows, so no window can own it. The drag SOURCE feeds it
/// screen points (`NSDraggingSource` reports those continuously and across
/// every window for free); it resolves them through `PaneDropResolver` and
/// publishes the result; every window's overlay observes it and draws the
/// feedback for its own frame.
///
/// Every pane and sidebar of every window hangs off this session, so what it
/// publishes is a redraw of all of them, and the pointer feed is hot: a publish
/// per move held a drag to a few frames a second. The session itself publishes
/// only `pane`, twice a drag. A target goes to the small views that draw it,
/// through `dropFeedback`, and to the one sidebar it is in, through that
/// window's `PaneSidebarState.dropTarget`.
///
/// Resolution deliberately happens on the MOVE feed rather than in a drop
/// destination: a destination sees only its own view, which can express
/// neither a window edge nor the tab bar (a private view in the titlebar,
/// outside the SwiftUI tree) nor which of two overlapping windows won.
@MainActor
final class PaneDragSession: ObservableObject {
    static let shared = PaneDragSession()

    /// The pane being dragged, or nil when no drag is in flight.
    @Published private(set) var pane: PaneView?

    /// What would happen if the pane were released right now.
    private(set) var target: PaneDropTarget? {
        didSet {
            if target != oldValue { dropFeedback.target = target }
        }
    }

    /// `target`, for the overlays on the panes and the window.
    let dropFeedback = PaneDropFeedback()

    /// The sidebar showing `target`, if it is in one.
    private weak var targetSidebar: PaneSidebarState?

    /// What the pointer last resolved to, and whether that would leave the
    /// pane where it is. The answer rebuilds the tree, so it is kept for the
    /// moves that stay in one zone.
    private var lastResolved: (target: PaneDropTarget?, inPlace: Bool)?

    /// The window whose tab is currently being dwelt on. Not published: it is
    /// set on every pointer move, and each publish re-renders every pane and
    /// sidebar of every window.
    private(set) var hoveredTab: (window: PaneDropWindowRef, index: Int)?

    private weak var source: BaseTerminalController?
    /// The sidebars this drag has reached (`arm`), to let go of at its end.
    private var armedSidebars: [PaneSidebarState] = []
    private var candidates: [PaneDropCandidate] = []
    /// The windows front to back, read once and not per move:
    /// `NSApp.orderedWindows` asks the window server, and stalls the pointer
    /// feed for tens of milliseconds every few calls.
    private var windowOrder: [NSWindow] = []
    /// How many windows the app had when `windowOrder` was read.
    private var windowCount = 0
    /// The drag is a strip's: it has the targets of a pane put away in its
    /// row (`PaneDropResolver.resolveBlade`), not a pane's.
    private(set) var isBlade = false
    /// The drag is a pane-sidebar row's, moved up and down its list: it only
    /// ever means a place in that list or its tray (`listPoint`), wherever it
    /// is let go — never the grid, another window, or a new one.
    private(set) var isListDrag = false
    private var dwellTimer: Timer?
    private var dwellKey: String?

    /// The header the pointer is over, with its tabs where they REST: read
    /// when the pointer came onto it, before the drop slot opened. The drop
    /// position is read against these and not against tabs sliding aside
    /// for the slot, which would move the position, which would move the
    /// slot, which would move the tabs — an oscillation.
    private var heldHeader: (window: PaneDropWindowRef, header: PaneDropCandidate.Header)?

    /// How long the pointer must rest on a tab before that tab is selected so
    /// the drag can continue into its layout.
    static let tabDwellInterval: TimeInterval = 0.5

    var isDragging: Bool { pane != nil }

    /// True when `pane` is the one being dragged — the source pane dims and
    /// stops being its own drop target for the duration.
    func isDragging(_ candidate: PaneView) -> Bool {
        pane === candidate
    }

    // MARK: Lifecycle

    func begin(pane: PaneView, from controller: BaseTerminalController, isBlade: Bool = false,
               isListDrag: Bool = false) {
        self.pane = pane
        self.source = controller
        self.isBlade = isBlade
        self.isListDrag = isListDrag
        self.target = nil
        self.lastResolved = nil
        self.heldHeader = nil
        self.hoveredTab = nil
        // As for a sidebar item drag: the rows and tiles it passes don't
        // light up under the pointer.
        HoverTrackingView.isHeld = true
        readWindowOrder()
        arm(controller.paneSidebarState)
        refreshCandidates()
    }

    func update(screenPoint: CGPoint) {
        guard let pane else { return }

        // Windows move, resize, and get created mid-drag (a dwell switches
        // tabs), so the geometry is re-read rather than snapshotted at begin.
        if !isListDrag { armSidebar(at: screenPoint) }
        refreshCandidates()

        if isListDrag {
            target = listTarget(screenPoint: screenPoint, dragged: pane.id)
            updateTargetSidebar(screenPoint: screenPoint)
            return
        }

        holdHeaderTabs()
        let target = PaneDropResolver.resolve(
            screenPoint: screenPoint,
            candidates: candidates,
            dragged: pane.id,
            blade: isBlade ? bladeGeometry(of: pane) : nil)
        if case .tab(let window, let place, _) = target {
            if heldHeader?.header.place != place,
               let header = candidates.first(where: { $0.window == window })?
                   .headers.first(where: { $0.place == place }) {
                heldHeader = (window, header)
            }
        } else {
            heldHeader = nil
        }
        let swapsWithItsOwnPlace = if case .swap(_, let other) = target,
            let source, other == Self.heir(of: pane, in: source.surfaceTree) { true } else { false }
        self.target = isInPlace(target, pane: pane) || swapsWithItsOwnPlace ? nil : target
        updateTargetSidebar(screenPoint: screenPoint)

        if case .tile(let frame) = target {
            TileDropPreview.shared.show(frame)
        } else {
            TileDropPreview.shared.hide()
        }
        updateTabCaret()
        // A strip has no tab-bar targets, so nothing to dwell on either.
        if !isBlade { updateDwell(screenPoint: screenPoint) }
    }

    /// Put the held header's resting tabs in place of where they are now.
    private func holdHeaderTabs() {
        guard let heldHeader else { return }
        candidates = candidates.map { candidate in
            guard candidate.window == heldHeader.window else { return candidate }
            return candidate.holding(heldHeader.header)
        }
    }

    /// Finish the drag. `commit` is false when the user cancelled (Escape).
    func end(commit: Bool) {
        defer { reset() }
        guard commit, let pane, let source, let target else { return }
        PaneMoveCoordinator.apply(target, pane: pane, from: source)
    }

    /// A list drag's target: the pointer held to its own window's sidebar —
    /// at the bar's middle, and inside its top and bottom — and resolved
    /// against that sidebar alone. So letting go beside the bar, over the
    /// grid or past the window, is the place in the list (or tray) level
    /// with the pointer, as the row the pointer is dragging shows it.
    private func listTarget(screenPoint: CGPoint, dragged: UUID) -> PaneDropTarget? {
        guard let source,
              let own = candidates.first(where: { $0.window == PaneDropWindowRef(source) }),
              let sidebar = own.sidebar
        else { return nil }
        let rect = sidebar.rect
        let point = CGPoint(
            x: rect.midX,
            y: Swift.min(Swift.max(screenPoint.y, rect.minY + 1), rect.maxY - 1))
        return PaneDropResolver.sidebarHit(
            screenPoint: point,
            candidates: [PaneDropCandidate(
                window: own.window, zOrder: 0, contentRect: own.contentRect,
                paneRects: own.paneRects,
                sidebar: .init(rect: rect, paneRows: sidebar.paneRows, stashRows: sidebar.stashRows,
                               trayTop: sidebar.trayTop))],
            dragged: dragged)
    }

    /// `target` would put the pane back where it is, so it means nothing. Not
    /// for a strip, whose targets all take it somewhere in its row or out.
    private func isInPlace(_ target: PaneDropTarget?, pane: PaneView) -> Bool {
        if let lastResolved, lastResolved.target == target { return lastResolved.inPlace }
        let inPlace = if !isBlade, let target, let source {
            PaneMoveCoordinator.wouldLeaveInPlace(target, pane: pane, from: source)
        } else {
            false
        }
        lastResolved = (target, inPlace)
        return inPlace
    }

    /// Hand `target` to the sidebar it is in, and take it from the last one.
    private func updateTargetSidebar(screenPoint: CGPoint) {
        let window: PaneDropWindowRef? = switch target {
        case .stash(let window, _), .sidebarOrder(let window, _): window
        // Named for a group in the list, which is not the list's own window.
        case .joinWindow: candidates.first { $0.sidebar?.rect.contains(screenPoint) == true }?.window
        default: nil
        }
        let sidebar = window.flatMap(PaneMoveCoordinator.controller(for:))?.paneSidebarState
        if sidebar !== targetSidebar {
            targetSidebar?.dropTarget = nil
            targetSidebar = sidebar
        }
        if sidebar?.dropTarget != target { sidebar?.dropTarget = target }
    }

    private func reset() {
        cancelDwell()
        removeTabCaret()
        TileDropPreview.shared.hide()
        pane = nil
        source = nil
        isBlade = false
        isListDrag = false
        target = nil
        hoveredTab = nil
        candidates = []
        windowOrder = []
        lastResolved = nil
        heldHeader = nil
        targetSidebar?.dropTarget = nil
        targetSidebar = nil
        for sidebar in armedSidebars { sidebar.draggedPane = nil }
        armedSidebars = []
        HoverTrackingView.isHeld = false
    }

    // MARK: Sidebars

    /// Bring a sidebar into the drag: it dims the dragged row, opens its
    /// empty tray, and reports the row and window frames its targets are
    /// read from. Only the source's sidebar starts in it, and others join as
    /// the pointer reaches their window (`armSidebar(at:)`) — a frame before
    /// it could be over one of their rows. Every sidebar lists every
    /// window's panes, so arming all of them at the start redrew windows ×
    /// panes rows in one go: the stall before the ghost appeared.
    private func arm(_ sidebar: PaneSidebarState) {
        guard let pane, sidebar.draggedPane !== pane else { return }
        sidebar.draggedPane = pane
        armedSidebars.append(sidebar)
    }

    /// Arm the sidebar of the frontmost terminal window under the pointer.
    private func armSidebar(at screenPoint: CGPoint) {
        guard let window = windowOrder.first(where: { $0.isVisible && $0.frame.contains(screenPoint) }),
              let controller = window.windowController as? BaseTerminalController
        else { return }
        arm(controller.paneSidebarState)
    }

    // MARK: Feedback queries

    /// The target as it applies to one window, for that window's overlay.
    func target(for controller: BaseTerminalController) -> PaneDropTarget? {
        guard let target, target.window == PaneDropWindowRef(controller) else { return nil }
        return target
    }

    // MARK: Tab bar caret

    /// The insertion caret drawn between tab buttons while a `.newTab` drop
    /// is pending.
    ///
    /// It is a plain `NSView` added to the private `NSTabBar` rather than a
    /// SwiftUI overlay because the tab bar lives in the titlebar, outside the
    /// window's content view and therefore outside every SwiftUI hierarchy
    /// this app owns. Adding a subview is the only way to paint there, and it
    /// is removed the moment the target changes, so nothing survives the drag.
    private var tabCaret: NSView?

    private func updateTabCaret() {
        guard case .newTab(let windowRef, let index) = target,
              let controller = PaneMoveCoordinator.controller(for: windowRef),
              let window = controller.window,
              let tabBarView = window.tabBarView
        else {
            removeTabCaret()
            return
        }

        let buttons = window.tabButtonsInVisualOrder()
        // Before the button at `index`, or after the last one when the drop
        // would append.
        let x: CGFloat = if index < buttons.count {
            buttons[index].frame.minX
        } else {
            buttons.last?.frame.maxX ?? tabBarView.bounds.minX
        }

        let caret = tabCaret ?? {
            let view = NSView(frame: .zero)
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            view.layer?.cornerRadius = 1.5
            tabCaret = view
            return view
        }()

        if caret.superview !== tabBarView {
            caret.removeFromSuperview()
            tabBarView.addSubview(caret)
        }
        caret.frame = NSRect(
            x: max(tabBarView.bounds.minX, x - 1.5),
            y: tabBarView.bounds.minY + 2,
            width: 3,
            height: max(0, tabBarView.bounds.height - 4))
    }

    private func removeTabCaret() {
        tabCaret?.removeFromSuperview()
        tabCaret = nil
    }

    // MARK: Dwell

    private func updateDwell(screenPoint: CGPoint) {
        let hit = PaneDropResolver.hoveredTab(screenPoint: screenPoint, candidates: candidates)
        hoveredTab = hit

        guard let hit else {
            cancelDwell()
            return
        }

        // Restart only when the pointer moves to a DIFFERENT tab, so resting
        // on one tab is one continuous dwell rather than a timer reset per
        // mouse-moved event.
        let key = "\(hit.window)#\(hit.index)"
        guard key != dwellKey else { return }
        cancelDwell()
        dwellKey = key

        dwellTimer = Timer.scheduledTimer(
            withTimeInterval: Self.tabDwellInterval,
            repeats: false
        ) { _ in
            Task { @MainActor in
                PaneDragSession.shared.selectDwelledTab(hit)
            }
        }
    }

    private func selectDwelledTab(_ hit: (window: PaneDropWindowRef, index: Int)) {
        guard isDragging else { return }
        guard let controller = PaneMoveCoordinator.controller(for: hit.window),
              let window = controller.window,
              let tabGroup = window.tabGroup,
              hit.index < tabGroup.windows.count
        else { return }
        tabGroup.selectedWindow = tabGroup.windows[hit.index]
        // The revealed tab is a different controller with a different
        // layout, so the next move resolves against fresh geometry.
        readWindowOrder()
        refreshCandidates()
    }

    private func cancelDwell() {
        dwellTimer?.invalidate()
        dwellTimer = nil
        dwellKey = nil
    }

    // MARK: Geometry

    /// Where a strip being dragged can go: the slots of the row it is
    /// minimized in, read off the cards and strips on screen; and the screens.
    private func bladeGeometry(of pane: PaneView) -> PaneBladeDrag? {
        guard let source, let window = source.window,
              let stack = source.paneStackState.stackMinimizing(pane.id),
              let slots = Self.slots(of: stack, in: source, window: window, dragged: pane.id)
        else { return nil }
        return PaneBladeDrag(
            window: PaneDropWindowRef(source),
            slots: slots,
            screens: NSScreen.screens.map(\.visibleFrame))
    }

    /// A stacked row's slots for `dragged` (`PaneBladeDrag.slots`), each
    /// saying whether a pane dropped there lands minimized: read off the
    /// strips and cards on screen.
    private static func slots(
        of stack: PaneLayout.Stack<UUID>, in controller: BaseTerminalController, window: NSWindow, dragged: UUID
    ) -> [PaneBladeDrag.Slot]? {
        let tabs = PaneStackTabView.all(in: window)
        let panes = Dictionary(uniqueKeysWithValues: controller.surfaceTree.visibleLeaves.map { ($0.id, $0) })
        var items: [(rect: CGRect, panes: Set<UUID>)] = []
        for item in stack.items {
            let rects = item.compactMap { id -> CGRect? in
                let view: NSView? = tabs[id] ?? panes[id]?.footprintView
                guard let view, view.window === window else { return nil }
                return window.convertToScreen(view.convert(view.bounds, to: nil))
            }
            guard let first = rects.first else { return nil }
            items.append((rects.dropFirst().reduce(first) { $0.union($1) }, Set(item)))
        }
        return PaneBladeDrag.slots(
            items: items, direction: stack.direction, dragged: dragged,
            minimized: stack.items.indices.map { !stack.shows($0) })
    }

    /// The slots beside strips of `controller`'s collapsed rows, for a drag
    /// of `dragged` (`PaneDropCandidate.rowSlots`).
    private static func rowSlots(in controller: BaseTerminalController, dragged: UUID) -> [PaneBladeDrag.Slot] {
        guard let window = controller.window else { return [] }
        return controller.paneStackState.stacks
            .filter { $0.run.count < $0.items.count || !$0.tucked.isEmpty }
            .flatMap { slots(of: $0, in: controller, window: window, dragged: dragged) ?? [] }
            .filter(\.nearStrip)
    }

    private func readWindowOrder() {
        windowOrder = NSApp.orderedWindows
        windowCount = NSApp.windows.count
    }

    private func refreshCandidates() {
        if NSApp.windows.count != windowCount { readWindowOrder() }
        var result: [PaneDropCandidate] = []
        for (index, window) in windowOrder.enumerated() {
            guard let controller = window.windowController as? BaseTerminalController else { continue }
            guard var candidate = Self.candidate(for: controller, zOrder: index) else { continue }
            if let pane, !isListDrag {
                candidate = candidate.with(rowSlots: Self.rowSlots(in: controller, dragged: pane.id))
            }
            // The tab on show being dragged out of its place leaves the
            // place there, shown by the tab that takes over: every target on
            // the place (its edges, its dividers, its header) is the place's,
            // not the dragged pane's own — which would mean "where it is".
            if controller === source, let pane, let heir = Self.heir(of: pane, in: controller.surfaceTree) {
                candidate = candidate.renaming(pane.id, to: heir)
            }
            result.append(candidate)
        }
        candidates = result
    }

    /// The tab that comes on show in `pane`'s place when `pane` leaves it,
    /// when `pane` is the tab on show in a place of several.
    static func heir(of pane: PaneView, in tree: SplitTree<PaneView>) -> UUID? {
        guard let group = tree.tabGroup(of: pane.id), group.active == pane.id,
              let node = tree.root?.node(view: pane) else { return nil }
        let rest = group.members.filter { $0 != pane.id }
        let without = tree.removing(node)
        return rest.first.flatMap { without.tabGroup(of: $0)?.active } ?? rest.first
    }

    /// Read one window's live geometry in screen coordinates.
    ///
    /// Returns nil for a window with nothing droppable on screen: hidden, or
    /// a background tab (whose panes are not mounted, so a drop onto them
    /// would target something invisible).
    private static func candidate(
        for controller: BaseTerminalController,
        zOrder: Int
    ) -> PaneDropCandidate? {
        guard let window = controller.window, window.isVisible else { return nil }
        if let tabGroup = window.tabGroup,
           let selected = tabGroup.selectedWindow,
           selected !== window {
            return nil
        }

        var paneRects: [(id: UUID, rect: CGRect)] = []
        // A pane tucked into a stack shows only its tab, and that is what a
        // drop can land on: the rest of it is under the cards in front.
        let tabs = PaneStackTabView.all(in: window)
        // Only panes ON SCREEN are drop targets: a stashed pane is mounted
        // (hidden, in its slot) but nothing can land on it.
        for pane in controller.surfaceTree.visibleLeaves {
            let view = tabs[pane.id] ?? pane.footprintView
            // A pane that is not mounted (zoomed out, hero mode) has no
            // window and no meaningful frame.
            guard view.window === window else { continue }
            let inWindow = view.convert(view.bounds, to: nil)
            paneRects.append((id: pane.id, rect: window.convertToScreen(inWindow)))
        }
        guard let first = paneRects.first else { return nil }

        // The content rect is the union of the panes rather than the window's
        // own content view: that IS the split-tree area by definition, so the
        // edge band lands on the splits and not on a titlebar accessory.
        let contentRect = paneRects.dropFirst().reduce(first.rect) { $0.union($1.rect) }

        var tabBarRect: CGRect?
        var tabButtonRects: [CGRect] = []
        if let tabBarView = window.tabBarView, let tabBarWindow = tabBarView.window {
            tabBarRect = tabBarWindow.convertToScreen(tabBarView.convert(tabBarView.bounds, to: nil))
            tabButtonRects = window.tabButtonsInVisualOrder().map { button in
                tabBarWindow.convertToScreen(button.convert(button.bounds, to: nil))
            }
        }

        return PaneDropCandidate(
            window: PaneDropWindowRef(controller),
            zOrder: zOrder,
            contentRect: contentRect,
            paneRects: paneRects,
            dividers: PaneDropCandidate.Divider.all(
                in: controller.surfaceTree.visibleTree.root,
                rects: Dictionary(paneRects, uniquingKeysWith: { first, _ in first })),
            tabBarRect: tabBarRect,
            tabButtonRects: tabButtonRects,
            sidebar: controller.paneSidebarHost?.dropGeometry(),
            // A header on a minimized pane's strip is not where it shows.
            headers: PaneHeaderMarkerView.headers(
                in: window,
                places: Set(paneRects.map(\.id)).subtracting(tabs.keys)))
    }
}
