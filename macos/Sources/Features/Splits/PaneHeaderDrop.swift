import AppKit
import SwiftUI

/// Where a place's header and its tabs are, for a pane drag to find: a drop
/// on a header makes the dragged pane a tab there (`PaneDropTarget.tab`).
///
/// A marker sits behind the header band and behind each tab (or the title of
/// a place of one pane) and draws nothing. The markers register themselves,
/// so a drag reads every header in a window on each pointer move without
/// walking the view tree.
struct PaneHeaderMarker: NSViewRepresentable {
    enum Role: Equatable {
        /// The whole header of the place showing `place`.
        case band(place: UUID)
        /// One of `place`'s tabs: the pane `id`, or the place's title.
        case tab(place: UUID, id: UUID)
        /// The drop slot open in `place`'s header. Not a target: where it is
        /// drawn, for the tests that watch it.
        case slot(place: UUID)
    }

    let role: Role

    func makeNSView(context: Context) -> PaneHeaderMarkerView {
        let view = PaneHeaderMarkerView()
        view.role = role
        return view
    }

    func updateNSView(_ view: PaneHeaderMarkerView, context: Context) {
        view.role = role
    }
}

final class PaneHeaderMarkerView: NSView {
    var role: PaneHeaderMarker.Role?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate static let mounted = NSHashTable<PaneHeaderMarkerView>.weakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Self.mounted.remove(self)
        } else {
            Self.mounted.add(self)
        }
    }

    private var screenRect: CGRect? {
        guard let window, !isHiddenOrHasHiddenAncestor, !bounds.isEmpty else { return nil }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    /// The headers of the places in `window` showing one of `places`, with
    /// their tabs left to right, in screen coordinates. A place not on show
    /// (a tab behind another, a stashed pane, a minimized one) has a header
    /// that is mounted but is not where its pane is, and is left out.
    static func headers(in window: NSWindow, places: Set<UUID>) -> [PaneDropCandidate.Header] {
        var bands: [UUID: CGRect] = [:]
        var tabs: [UUID: [(id: UUID, rect: CGRect)]] = [:]
        for marker in mounted.allObjects where marker.window === window {
            guard let role = marker.role, let rect = marker.screenRect else { continue }
            switch role {
            case .band(let place) where places.contains(place):
                bands[place] = rect
            case .tab(let place, let id) where places.contains(place):
                tabs[place, default: []].append((id: id, rect: rect))
            default:
                break
            }
        }
        return bands.map { place, band in
            PaneDropCandidate.Header(
                place: place,
                rect: band,
                tabs: (tabs[place] ?? [])
                    .filter { band.intersects($0.rect) }
                    .sorted { $0.rect.minX < $1.rect.minX })
        }
    }
}

extension PaneHeaderMarkerView {
    /// The drop slot open in `window`, in window coordinates, and the place
    /// whose header it is in.
    static func slot(in window: NSWindow) -> (place: UUID, rect: CGRect)? {
        for marker in mounted.allObjects where marker.window === window {
            guard case .slot(let place) = marker.role, !marker.isHiddenOrHasHiddenAncestor else { continue }
            return (place, marker.convert(marker.bounds, to: nil))
        }
        return nil
    }
}

/// The dashed place a dragged pane would land in a header: the size of the
/// tab it would become — its glyph and title, and the room the dot and ✕
/// keep — so dropping it moves nothing else.
struct PaneHeaderTabSlot: View {
    @ObservedObject var pane: PaneView
    let palette: PaneHeaderPalette

    var body: some View {
        PaneHeaderObserving(pane: pane) {
            HStack(spacing: 6) {
                PaneHeaderKindIcon(pane: pane, color: palette.secondary)
                Text(PaneHeaderText.title(pane))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(-1)
                Color.clear.frame(width: 6, height: 6)
                Color.clear.frame(width: 16, height: 16)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .frame(maxHeight: .infinity)
            .foregroundStyle(palette.secondary)
            .opacity(0.75)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .padding(.vertical, 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The tab slot a header shows: where the drag in flight would land the
/// pane among this place's tabs, if it would land here.
@MainActor
struct PaneHeaderDropState {
    /// The index among the shown tabs, and the pane to show in it.
    let index: Int
    let dragged: PaneView

    static func current(place: UUID, feedback: PaneDropFeedback) -> PaneHeaderDropState? {
        guard case .tab(_, let target, let index) = feedback.target, target == place,
              let dragged = PaneDragSession.shared.pane
        else { return nil }
        return PaneHeaderDropState(index: index, dragged: dragged)
    }
}
