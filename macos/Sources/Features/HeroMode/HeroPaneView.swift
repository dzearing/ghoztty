import SwiftUI
import GhosttyKit

struct HeroPaneView: View {
    @EnvironmentObject var ghostty: Ghostty.App
    let leaves: [PaneView]
    /// Each tabbed place's members in tab order, keyed by the one on show.
    let tabs: [UUID: [PaneView]]
    @ObservedObject var state: HeroModeState

    /// How much of the top of each pane its banner takes.
    @State private var insets: [UUID: CGFloat] = [:]

    private var isLight: Bool { OSColor(ghostty.config.backgroundColor).isLightColor }

    var body: some View {
        let showsHeader = ghostty.config.macosPaneHeader
        // With glass panes the hero is the one pane on show, so it is the
        // same glass card a focused pane is: the container paints nothing of
        // its own (the terminal draws no background on glass either), and the
        // card's sheet is the pane's background.
        VStack(spacing: 0) {
            if showsHeader, leaves.indices.contains(state.selectedIndex) {
                let hero = leaves[state.selectedIndex]
                HeroPaneHeader(pane: hero, tabs: tabs[hero.id] ?? [hero], isLight: isLight)
            }
            HeroPaneRepresentable(
                leaves: leaves,
                selectedIndex: state.selectedIndex,
                isGlass: ghostty.config.paneGlass,
                insets: showsHeader ? insets : [:]
            )
            .overlay {
                if showsHeader { banners }
            }
            .clipped()
        }
        .modifier(PaneCard(
            isElevated: ghostty.config.macosPaneStyle == .elevated && ghostty.config.paneGlass,
            isGlass: ghostty.config.paneGlass,
            background: ghostty.config.backgroundColor,
            isLight: isLight))
    }

    /// Every pane's banner over the top of its slot, moving with the strip —
    /// all of them, not just the hero's, so a pane's room is known before it
    /// is stepped to and it is resized once.
    private var banners: some View {
        GeometryReader { geo in
            let stride = geo.size.height + HeroPaneContainer.gap
            ZStack(alignment: .topLeading) {
                ForEach(Array(leaves.enumerated()), id: \.element.id) { index, pane in
                    if let surface = pane.surfaceView {
                        HeroPaneBanner(
                            surfaceView: surface,
                            isHero: index == state.selectedIndex,
                            width: geo.size.width
                        ) { inset in
                            if insets[pane.id] != inset { insets[pane.id] = inset }
                        }
                        .offset(y: CGFloat(index - state.selectedIndex) * stride)
                        .animation(.easeInOut(duration: HeroPaneContainer.stepDuration), value: state.selectedIndex)
                    }
                }
            }
        }
    }
}

/// The hero pane's header: the one its card wears in the grid.
private struct HeroPaneHeader: View {
    @ObservedObject var pane: PaneView
    let tabs: [PaneView]
    let isLight: Bool

    var body: some View {
        PaneHeaderBar(
            pane: pane,
            tabs: tabs,
            isFocused: tabs.contains { $0.isFocusedPane },
            isLight: isLight)
            .environment(\.paneHeaderInHero, true)
    }
}

/// A pane's banner in hero mode, as the grid's `SurfaceWrapper` shows it
/// under the header (ⓘ). Reports the room it takes, in whole rows.
private struct HeroPaneBanner: View {
    @EnvironmentObject var ghostty: Ghostty.App
    @ObservedObject var surfaceView: Ghostty.SurfaceView
    let isHero: Bool
    let width: CGFloat
    let onInset: (CGFloat) -> Void

    @State private var height: CGFloat = 0

    var body: some View {
        if let banner = surfaceView.paneBanner {
            Ghostty.SurfacePaneBanner(
                text: banner,
                background: surfaceView.backgroundColor ?? ghostty.config.backgroundColor,
                paneWidth: width,
                cornerRadius: ghostty.config.macosPaneStyle == .elevated
                    ? PaneElevation.nestedCardCornerRadius : GlassCard.cornerRadius,
                isGlass: ghostty.config.paneGlass,
                collapsed: $surfaceView.paneBannerCollapsed,
                linkSurface: surfaceView,
                hidden: !surfaceView.paneBannerShown)
                .frame(width: width)
                .onPreferenceChange(BannerTargetHeightKey.self) { target in
                    height = target
                    report(target)
                }
                .onChange(of: surfaceView.cellSize) { _ in report(height) }
                .onDisappear { onInset(0) }
                // Only the hero's thins the card's glass.
                .transformPreference(PaneBannerCardKey.self) { card in
                    if !isHero { card = nil }
                }
        }
    }

    private func report(_ height: CGFloat) {
        let row = surfaceView.cellSize.height
        onInset(row > 0 ? (height / row).rounded(.up) * row : height)
    }
}

struct HeroPaneRepresentable: NSViewRepresentable {
    let leaves: [PaneView]
    let selectedIndex: Int
    let isGlass: Bool
    /// The room at the top of each pane its banner takes.
    var insets: [UUID: CGFloat] = [:]

    func makeNSView(context: Context) -> HeroPaneContainer {
        HeroPaneContainer()
    }

    func updateNSView(_ container: HeroPaneContainer, context: Context) {
        container.isGlass = isGlass
        container.update(leaves: leaves, selectedIndex: selectedIndex, insets: insets)
    }

    /// Hero mode is over: hand every viewer back to the grid.
    static func dismantleNSView(_ container: HeroPaneContainer, coordinator: ()) {
        container.releaseAll()
    }
}

class HeroPaneContainer: NSView {
    override var isFlipped: Bool { true }

    /// Glass panes: paint nothing, so the card's sheet shows through.
    var isGlass = false

    private let strip = HeroPaneStrip()
    private var slots: [HeroPaneSlot] = []
    private var currentIndex: Int = -1
    /// Between two panes on the strip, and how long a step takes.
    static let gap: CGFloat = 40
    static let stepDuration: TimeInterval = 0.35
    private var gap: CGFloat { Self.gap }

    /// Pending debounced reflow, used to coalesce the expensive grid reflow during
    /// a continuous divider drag (see scheduleReflow).
    private var pendingReflow: DispatchWorkItem?
    private let reflowDebounce: TimeInterval = 0.08

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        strip.wantsLayer = true
        addSubview(strip)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        relayout()
    }

    func update(leaves: [PaneView], selectedIndex: Int, insets: [UUID: CGFloat] = [:]) {
        let hero = slots.indices.contains(currentIndex) ? slots[currentIndex].pane : nil
        let changed = rebuildIfNeeded(leaves: leaves)
        // The same pane at a new place on the strip is not a step.
        if changed, let hero, leaves.indices.contains(selectedIndex), leaves[selectedIndex] === hero {
            currentIndex = selectedIndex
        }
        // A banner shown, hidden or resized: one reflow, at once.
        var insetChanged = false
        for (index, slot) in slots.enumerated() {
            let inset = insets[slot.pane.id] ?? 0
            guard slot.topInset != inset else { continue }
            slot.topInset = inset
            if index == currentIndex { insetChanged = true }
        }
        if changed { relayout() }
        if insetChanged, !changed { scheduleReflow(immediate: true) }
        updateBackgroundColor()
        animateToIndex(selectedIndex)

        // When hero mode first activates (or the pane set changes) our bounds are
        // often still zero during this SwiftUI update pass, so the reflows above
        // no-op. Defer one reflow to the next runloop tick, by which point AppKit
        // has laid us out with real bounds.
        //
        // Gated on `changed` on purpose: SwiftUI also calls update() on every
        // divider-drag tick (the parent re-renders). An ungated reflow here would
        // fire immediately (synchronously) every tick, bypassing the debounce
        // below and blocking the main thread. During a drag `changed` is false,
        // so the drag's reflows go solely through the debounced layout() path.
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.scheduleReflow(immediate: true)
            }
        }
    }

    private func rebuildIfNeeded(leaves: [PaneView]) -> Bool {
        let currentPanes = slots.map(\.pane)
        guard currentPanes != leaves else { return false }

        var slotsByPane: [ObjectIdentifier: HeroPaneSlot] = [:]
        for slot in slots {
            slotsByPane[ObjectIdentifier(slot.pane)] = slot
        }

        var newSlots: [HeroPaneSlot] = []
        for pane in leaves {
            let id = ObjectIdentifier(pane)
            if let existing = slotsByPane.removeValue(forKey: id) {
                newSlots.append(existing)
            } else {
                let slot = HeroPaneSlot(pane: pane)
                strip.addSubview(slot)
                newSlots.append(slot)
            }
        }

        for (_, slot) in slotsByPane {
            slot.removeFromSuperview()
            slot.release()
        }

        slots = newSlots
        return true
    }

    /// Let go of every pane, for the grid to take back.
    func releaseAll() {
        for slot in slots { slot.release() }
    }

    private func updateBackgroundColor() {
        // Viewers have no terminal config; tint off the first terminal pane,
        // falling back to the window background when the tree is all viewers.
        let bgColor: CGColor
        if isGlass {
            bgColor = .clear
        } else if let surface = slots.compactMap({ $0.pane.surfaceView }).first {
            bgColor = NSColor(surface.derivedConfig.backgroundColor).cgColor
        } else {
            bgColor = NSColor.windowBackgroundColor.cgColor
        }
        layer?.backgroundColor = bgColor
        strip.layer?.backgroundColor = bgColor
    }

    private func relayout() {
        let h = bounds.height
        let w = bounds.width
        guard h > 0, w > 0 else { return }

        let stride = h + gap

        for (i, slot) in slots.enumerated() {
            slot.frame = NSRect(x: 0, y: CGFloat(i) * stride, width: w, height: h)
            slot.contentView.frame = slot.contentFrame
        }

        let totalHeight = CGFloat(slots.count) * stride
        strip.frame = NSRect(x: 0, y: strip.frame.origin.y, width: w, height: totalHeight)

        if currentIndex >= 0 {
            strip.frame.origin.y = -CGFloat(currentIndex) * stride
        }

        // Reflow the terminal grid for the visible hero pane only. layout() runs
        // on every divider-drag tick, and a grid reflow (ghostty_surface_set_size)
        // is expensive — doing it synchronously here would block the main thread
        // and make the divider stutter instead of gliding with the cursor. So the
        // layout-driven reflow is debounced: the pane visually resizes immediately
        // (frames above) and the grid re-wraps once the drag settles. Off-screen
        // carousel slots are left stale and reflow lazily when selected.
        scheduleReflow(immediate: false)
    }

    /// Reflows the visible hero pane's terminal grid to match its slot bounds via
    /// the same path the normal split chain uses (sizeDidChange ->
    /// ghostty_surface_set_size). Only the selected slot is reflowed; off-screen
    /// slots reflow lazily the moment they are selected/scrolled into view.
    ///
    /// `immediate` reflows synchronously — used for discrete events (activation,
    /// selecting a different pane) that should re-wrap right away. Otherwise the
    /// reflow is debounced so a stream of layout passes during a divider drag
    /// collapses into a single reflow when the drag settles, keeping the drag
    /// smooth.
    private func scheduleReflow(immediate: Bool) {
        pendingReflow?.cancel()
        pendingReflow = nil

        guard !immediate else {
            reflowSelectedSlotNow()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.pendingReflow = nil
            self?.reflowSelectedSlotNow()
        }
        pendingReflow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + reflowDebounce, execute: work)
    }

    private func reflowSelectedSlotNow() {
        guard currentIndex >= 0, currentIndex < slots.count else { return }
        slots[currentIndex].notifyReflowIfNeeded()
    }

    private func animateToIndex(_ index: Int) {
        let indexChanged = currentIndex != index
        let shouldAnimate = currentIndex >= 0 && currentIndex != index
        currentIndex = index

        // Only reflow here on an actual selection change. update() calls this on
        // every SwiftUI re-render (including each divider-drag tick); an ungated
        // immediate reflow would block the main thread every tick. On a real
        // selection change we reflow the newly visible pane right away so its grid
        // matches the hero area before/as it scrolls in.
        if indexChanged {
            scheduleReflow(immediate: true)
        }

        let h = bounds.height
        guard h > 0 else { return }
        let stride = h + gap
        let target = -CGFloat(index) * stride

        if !shouldAnimate {
            strip.layer?.removeAllAnimations()
            strip.frame.origin.y = target
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.stepDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            strip.animator().frame.origin.y = target
        }
    }
}

private class HeroPaneStrip: NSView {
    override var isFlipped: Bool { true }
}

private class HeroPaneSlot: NSView {
    let pane: PaneView

    /// The NSView actually mounted in this slot (the surface for terminals,
    /// the ViewerView for viewers). PaneView itself is never in the hierarchy.
    var contentView: NSView { pane.contentView }

    /// The room above the content that the pane's banner takes.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { contentView.frame = contentFrame } }
    }

    var contentFrame: NSRect {
        let inset = min(topInset, max(0, bounds.height - 1))
        return NSRect(x: 0, y: inset, width: bounds.width, height: bounds.height - inset)
    }

    /// The last size we notified the terminal core about. Used to skip
    /// redundant (expensive) reflows when the size hasn't actually changed.
    private var lastNotifiedSize: CGSize = .zero

    init(pane: PaneView) {
        self.pane = pane
        super.init(frame: .zero)
        wantsLayer = true
        let content = pane.contentView
        content.removeFromSuperview()
        // Pane content may arrive with translatesAutoresizingMaskIntoConstraints
        // off, positioned by constraints. Hero mode lays out by
        // assigning frames, so re-enable the autoresizing translation to make
        // the assigned frame authoritative in the constraint engine. Without
        // this a viewer's WKWebView — edge-pinned to the ViewerView with Auto
        // Layout — solves against an ambiguous 0×0 parent and renders nothing.
        content.translatesAutoresizingMaskIntoConstraints = true
        addSubview(content)
        // Held until released, so the grid hero mode replaced cannot take a
        // pane back while its last update runs (`ViewerView.isInHero`,
        // `SurfaceView.isInHero`).
        pane.viewerView?.holdForHero()
        pane.surfaceView?.holdForHero()
        isHolding = true
    }

    /// Whether this slot still holds its viewer (`release` lets go once).
    private var isHolding = false

    deinit { release() }

    /// The pane leaves hero mode: it goes back to its grid leaf.
    func release() {
        guard isHolding else { return }
        isHolding = false
        pane.viewerView?.releaseFromHero()
        pane.surfaceView?.releaseFromHero()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        contentView.frame = contentFrame
    }

    /// Notify the terminal core that this slot's surface has resized so its
    /// grid re-wraps to the new dimensions. This is the same entry point the
    /// normal split-resize chain uses (SurfaceScrollView -> sizeDidChange ->
    /// ghostty_surface_set_size). Hero mode bypasses that chain by assigning
    /// frames directly, so the visible slot must call it explicitly.
    ///
    /// Viewer panes have no terminal grid — their WKWebView is pinned to the
    /// ViewerView's edges with constraints, so the frame assignment alone is
    /// a complete resize and the grid notification is skipped.
    ///
    /// No-ops if the size is zero or unchanged since the last notification,
    /// which lets the container call this freely on every layout pass.
    func notifyReflowIfNeeded() {
        let size = contentFrame.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard size != lastNotifiedSize else { return }
        lastNotifiedSize = size
        // Disable implicit CALayer animations so the surface jumps straight to
        // the new size instead of interpolating its bounds.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.frame = contentFrame
        pane.surfaceView?.sizeDidChange(size)
        CATransaction.commit()
    }
}
