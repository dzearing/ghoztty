import SwiftUI

/// Sticky headers for the all-windows list, which is a plain stack: only a
/// lazy one pins headers itself, and its height is an estimate — see
/// docs/reference/pane-sidebar.md (Scroll position).
///
/// The scroll view is the `viewport` space, `PaneSidebarStickyHeaders` goes
/// around its content and `PaneSidebarStickyHeader` on each header.
enum PaneSidebarSticky {
    /// The scroll view's own space, from below whatever covers its top (the
    /// flat style's list scrolls under the sidebar's header): 0 is where a
    /// header sticks.
    static let viewport = "paneSidebarViewport"
    /// The list's space: where a header is laid out, however it is scrolled.
    static let list = "paneSidebarList"

    /// How far down a header is moved from its place. `y`: where it is seen
    /// unmoved; `next`: how far below it the next header is, which pushes it
    /// out (nil for the last).
    static func offset(y: CGFloat, height: CGFloat, next: CGFloat?) -> CGFloat {
        let stuck = Swift.max(0, -y)
        guard let next else { return stuck }
        return Swift.min(stuck, Swift.max(0, next - PaneSidebarOutline.headerGap - height))
    }
}

/// Where the headers are in the list. Changes as the list does, never as it
/// scrolls; only the headers observe it, so it never redraws the rows.
@MainActor
final class PaneSidebarStickyLayout: ObservableObject {
    @Published var tops: [String: CGFloat] = [:]

    /// How far below `key`'s header the next one is.
    func next(after key: String) -> CGFloat? {
        guard let own = tops[key] else { return nil }
        return tops.values.filter { $0 > own }.min().map { $0 - own }
    }
}

private struct PaneSidebarHeaderTops: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

struct PaneSidebarStickyHeaders<Content: View>: View {
    @ViewBuilder let content: Content
    @StateObject private var layout = PaneSidebarStickyLayout()

    var body: some View {
        content
            .coordinateSpace(name: PaneSidebarSticky.list)
            .onPreferenceChange(PaneSidebarHeaderTops.self) { tops in
                if layout.tops != tops { layout.tops = tops }
            }
            .environmentObject(layout)
    }
}

struct PaneSidebarStickyHeader: ViewModifier {
    let key: String
    let height: CGFloat
    /// A held group is drawn over the headers it passes.
    @ObservedObject var motion: PaneSidebarItemDragMotion
    let isLifted: () -> Bool
    @EnvironmentObject private var layout: PaneSidebarStickyLayout

    func body(content: Content) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay {
                GeometryReader { proxy in
                    content
                        .frame(width: proxy.size.width, height: height)
                        .offset(y: PaneSidebarSticky.offset(
                            y: proxy.frame(in: .named(PaneSidebarSticky.viewport)).minY,
                            height: height, next: layout.next(after: key)))
                        .preference(
                            key: PaneSidebarHeaderTops.self,
                            value: [key: proxy.frame(in: .named(PaneSidebarSticky.list)).minY])
                }
            }
            // Over the rows that scroll under it.
            .zIndex(isLifted() ? 3 : 2)
    }
}
