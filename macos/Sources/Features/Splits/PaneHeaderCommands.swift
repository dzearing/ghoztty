import AppKit
import GhosttyKit
import SwiftUI

/// What the pane header does: its clicks, its ✕ and its ⋯ menu. Every item
/// is an existing command run on the header's pane — the same handlers the
/// keybinds, the menu bar, the palette, the right-click menu and the pane
/// sidebar use. Nothing here is a behavior of its own.
@MainActor
enum PaneHeaderCommands {
    static func controller(of pane: PaneView) -> BaseTerminalController? {
        pane.contentView.window?.windowController as? BaseTerminalController
    }

    /// A click on the header (not on a tab or button): focus the pane. A
    /// double-click minimizes it into a blade.
    static func headerClicked(_ pane: PaneView, event: NSEvent) {
        if event.clickCount >= 2, let controller = controller(of: pane), controller.canMinimizePane(pane) {
            controller.minimizePane(pane)
            return
        }
        focus(pane)
    }

    /// Give `pane` the caret now — not on a later turn, as
    /// `Ghostty.moveFocus` does, which would land after a double-click's
    /// minimize and bring the blade straight back out.
    static func focus(_ pane: PaneView) {
        guard !pane.holdsKeyboardFocus else { return }
        switch pane.content {
        case .terminal(let surface):
            surface.window?.makeFirstResponder(surface)
        case .viewer(let viewer):
            viewer.focusContent()
        }
    }

    /// ⓘ: show or hide the pane's banner. The card fades and zooms
    /// (`SurfacePaneBanner.hidden`); the terminal is resized once, at the
    /// start, and glides (`SurfaceWrapper.bannerTargetChanged`).
    static func toggleBanner(_ surface: Ghostty.SurfaceView) {
        surface.paneBannerShown.toggle()
    }

    /// Maximize/restore: hero mode on `pane`, or back to the layout.
    static func toggleMaximized(_ pane: PaneView) {
        controller(of: pane)?.toggleHeroMode(target: pane)
    }

    /// ✕: close the tab on show, or the pane when it has one tab — as Cmd-W
    /// does (confirmed when something is running; a window's last pane
    /// closes the window).
    /// A click on a tab: put it on show with the caret. A double-click
    /// minimizes its place, as on the rest of the header.
    static func tabClicked(_ pane: PaneView, event: NSEvent) {
        guard let controller = controller(of: pane) else { return }
        if event.clickCount >= 2, !controller.surfaceTree.isInactiveTab(pane) {
            headerClicked(pane, event: event)
            return
        }
        if controller.surfaceTree.isInactiveTab(pane) {
            controller.activateTab(pane)
        } else {
            focus(pane)
        }
    }

    static func close(_ pane: PaneView) {
        guard let controller = controller(of: pane),
              let node = controller.surfaceTree.root?.node(view: pane) else { return }
        controller.closeSurface(node, withConfirmation: pane.needsConfirmQuit)
    }

    /// The ⋯ menu (also the header's right-click menu).
    static func menu(for pane: PaneView, tabs: [PaneView]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let controller = controller(of: pane)
        let config = (NSApp.delegate as? AppDelegate)?.ghostty.config
        let surface = pane.surfaceView
        let viewer = pane.viewerView

        func add(
            _ title: String, symbol: String? = nil, action: String? = nil,
            enabled: Bool = true, handler: @escaping () -> Void
        ) {
            let item = PaneHeaderMenuItem(title: title, handler: handler)
            if let symbol { item.setImageIfDesired(systemSymbolName: symbol) }
            if let action, let config, let shortcut = config.keyboardShortcut(for: action),
               let key = Ghostty.MenuShortcutManager.MenuShortcutKey(shortcut) {
                item.keyEquivalent = key.keyEquivalent
                item.keyEquivalentModifierMask = key.modifierFlags
            }
            item.isEnabled = enabled
            menu.addItem(item)
        }

        if let surface {
            add("Rename Pane…", symbol: "pencil", action: "prompt_surface_title") {
                surface.changeTitle(self)
            }
            if surface.paneBanner != nil {
                add(surface.paneBannerShown ? "Hide Banner" : "Show Banner", symbol: "info.circle") {
                    toggleBanner(surface)
                }
                add("Edit Banner…", symbol: "text.below.photo", action: "prompt_surface_banner") {
                    surface.promptBanner()
                }
            } else {
                add("Set Banner…", symbol: "text.below.photo", action: "prompt_surface_banner") {
                    surface.promptBanner()
                }
            }
            add("Pane Color…", symbol: "paintpalette") {
                surface.pickBackgroundColor(self)
            }
            menu.addItem(.separator())
        }

        add("Split Right", symbol: "rectangle.righthalf.inset.filled", action: "new_split:right") {
            controller?.splitPane(pane, .right)
        }
        add("Split Down", symbol: "rectangle.bottomhalf.inset.filled", action: "new_split:down") {
            controller?.splitPane(pane, .down)
        }
        if tabs.count > 1 {
            add("Move Tab to Own Pane", symbol: "rectangle.split.2x1") {
                controller?.untabPane(pane)
            }
        }
        add("Minimize to Blade", symbol: "sidebar.squares.left",
            enabled: controller?.canMinimizePane(pane) ?? false) {
            controller?.minimizePane(pane)
        }
        add("Hero Mode", symbol: "rectangle.inset.filled.and.person.filled", action: "toggle_hero_mode") {
            controller?.toggleHeroMode(target: pane)
        }
        add("Move to New Window", symbol: "macwindow.badge.plus",
            enabled: controller.map { PaneMoveCoordinator.canPopOut(pane: pane, from: $0) } ?? false) {
            guard let controller else { return }
            PaneMoveCoordinator.popOut(pane: pane, from: controller)
        }
        if controller?.hasPaneSidebar == true {
            add("Stash Pane", symbol: "tray.and.arrow.down", action: "stash_pane",
                // A tab can always go: its place keeps the others.
                enabled: tabs.count > 1 || (controller?.surfaceTree.visibleLeaves.count ?? 0) > 1) {
                _ = controller?.stashPane(pane)
            }
        }

        menu.addItem(.separator())
        if let surface {
            add("Copy Pane ID", symbol: "number") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pane.id.uuidString, forType: .string)
            }
            add("Clear Scrollback", symbol: "eraser", action: "clear_screen") {
                guard let handle = surface.surface else { return }
                let action = "clear_screen"
                _ = ghostty_surface_binding_action(handle, action, UInt(action.lengthOfBytes(using: .utf8)))
            }
        } else if let viewer {
            let page = viewer.browserURL
            add("Open in Browser", symbol: "safari", enabled: page != nil) {
                guard let page else { return }
                NSWorkspace.shared.open(page)
            }
            add("Reveal in Finder", symbol: "folder", enabled: viewer.fileURL != nil) {
                viewer.revealFileInFinder()
            }
            add("Copy Address", symbol: "link", enabled: !viewer.currentURL.isEmpty) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(viewer.currentURL, forType: .string)
            }
        }

        menu.addItem(.separator())
        add(tabs.count > 1 ? "Close Tab" : "Close Pane", symbol: "xmark", action: "close_surface") {
            close(pane)
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class PaneHeaderMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

extension BaseTerminalController {
    /// Split `pane` the way the Split menu does for the focused pane.
    func splitPane(_ pane: PaneView, _ direction: SplitTree<PaneView>.NewDirection) {
        PaneSplitMemory.noteManualSplit(direction)
        if pane.viewerView != nil {
            newTerminalSplit(atPane: pane, direction: direction, baseConfig: splitConfigFromViewer(pane))
        } else if let surface = pane.surface {
            ghostty.split(surface: surface, direction: direction.ghosttyDirection)
        }
    }

    /// The row `pane` would minimize in, and how: the innermost row in which
    /// the pane is an item of its own, with the pane at one end of the run
    /// on show and something else on show beside it. A run is contiguous, so
    /// a pane in its middle can't be a strip without moving.
    private func minimizing(_ pane: PaneView) -> (row: PaneLayout.Row<UUID>, change: PaneLayout.Restack)? {
        guard let layout = paneStackState.layoutGrid?() else { return nil }
        let rows = layout.dividers.map(\.row) + layout.stackHandles.map(\.row)
        let candidates = rows.filter { $0.items.contains([pane.id]) }
        guard let row = candidates.min(by: { $0.key.count < $1.key.count }),
              let index = row.items.firstIndex(of: [pane.id]),
              row.run.contains(index), row.run.count > 1
        else { return nil }
        if index == row.run.lowerBound { return (row, .collapse(.leading)) }
        if index == row.run.upperBound { return (row, .collapse(.trailing)) }
        return nil
    }

    /// Whether `pane` can be minimized into a blade (`minimizePane`).
    /// Not in hero mode: the row is not on screen to see it happen in.
    func canMinimizePane(_ pane: PaneView) -> Bool {
        !heroModeState.isActive && minimizing(pane) != nil
    }

    /// Minimize `pane` into a blade at its row's edge: the row collapses by
    /// one on the pane's side (the same restack a gutter drag makes), and the
    /// caret, if it was there, moves to the nearest pane still on show.
    func minimizePane(_ pane: PaneView) {
        guard let (row, change) = minimizing(pane) else { return }
        performSplitAction(.restack(row, change))
    }
}
