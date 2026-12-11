import AppKit
import Foundation
import Testing
@testable import Ghostty

/// The tab model: `SplitTree.tabs`, the visible projection, and the
/// invariants `SplitTree+Tabs.swift` promises.
struct SplitTreeTabsTests {
    /// a | b, then c tabbed onto a: (a + c) | b.
    private func tabbed() throws -> (SplitTree<MockView>, MockView, MockView, MockView) {
        let a = MockView(), b = MockView(), c = MockView()
        var tree = SplitTree<MockView>(view: a)
        tree = try tree.inserting(view: b, at: a, direction: .right, ratio: 0.3)
        tree = try tree.tabbing(c, onto: a)
        return (tree, a, b, c)
    }

    private func ids(_ views: [MockView]) -> [UUID] { views.map(\.id) }

    // MARK: Projection

    @Test func aTabJoinsItsAnchorsPlaceAndGoesOnShow() throws {
        let (tree, a, b, c) = try tabbed()
        #expect(ids(Array(tree)) .sorted() == ids([a, b, c]).sorted(), "every pane is still a leaf")
        #expect(ids(tree.tabs(of: a)) == ids([a, c]))
        #expect(tree.tabGroup(of: c.id)?.active == c.id, "the new tab is on show")
        #expect(ids(tree.visibleLeaves) == ids([c, b]))
        #expect(tree.isInactiveTab(a) && !tree.isInactiveTab(c) && !tree.isInactiveTab(b))
    }

    @Test func everyTabHasItsGroupsPlace() throws {
        let (tree, a, b, c) = try tabbed()
        // Pruned to either member, the layout is the same shape, same ratio.
        for shown in [a, c] {
            let visible = tree.activatingTab(shown).visibleTree
            guard case .split(let root) = visible.root else { Issue.record("expected a split"); return }
            #expect(root.ratio == 0.3)
            #expect(root.left == .leaf(view: shown))
            #expect(root.right == .leaf(view: b))
        }
    }

    @Test func aTabFromElsewhereLeavesItsPlace() throws {
        let a = MockView(), b = MockView(), c = MockView()
        var tree = SplitTree<MockView>(view: a)
        tree = try tree.inserting(view: b, at: a, direction: .right)
        tree = try tree.inserting(view: c, at: b, direction: .down)
        tree = try tree.tabbing(c, onto: a)
        // a's place holds both; b has the whole right side.
        #expect(ids(tree.visibleLeaves) == ids([c, b]))
        #expect(ids(tree.tabs(of: c)) == ids([a, c]))
    }

    @Test func tabsKeepTheirOrderAndIndex() throws {
        let (tree, a, _, c) = try tabbed()
        let d = MockView()
        let withD = try tree.tabbing(d, onto: c, at: 0)
        #expect(ids(withD.tabs(of: a)) == ids([d, a, c]))
        let moved = withD.movingTab(d, to: 2)
        #expect(ids(moved.tabs(of: a)) == ids([a, c, d]))
    }

    // MARK: Leaving a group

    @Test func closingTheActiveTabShowsTheOneBefore() throws {
        let (tree, a, b, c) = try tabbed()
        let d = MockView()
        let three = try tree.tabbing(d, onto: c)
        // a, c, d — d on show. Closing it shows the one before it, c.
        let closed = three.removing(try #require(three.root?.node(view: d)))
        #expect(closed.tabGroup(of: a.id)?.active == c.id)
        // Closing a — not on show — leaves c on show and the group a pair.
        let shownA = three.activatingTab(a)
        let closedA = shownA.removing(try #require(shownA.root?.node(view: a)))
        #expect(closedA.tabGroup(of: c.id)?.active == c.id, "none before a: the one after it")
        #expect(ids(closedA.tabs(of: c)) == ids([c, d]))
        _ = b
    }

    @Test func aGroupOfOneIsNoGroup() throws {
        let (tree, a, b, c) = try tabbed()
        let closed = tree.removing(try #require(tree.root?.node(view: c)))
        #expect(closed.tabs.isEmpty)
        #expect(ids(closed.visibleLeaves) == ids([a, b]))
    }

    @Test func untabbingLaysTheTabOutBesideItsGroup() throws {
        let (tree, a, b, c) = try tabbed()
        let out = tree.untabbing(c)
        #expect(out.tabs.isEmpty)
        #expect(ids(out.visibleLeaves) == ids([a, c, b]))
    }

    @Test func aSplitOfATabSplitsTheWholePlace() throws {
        let (tree, a, b, c) = try tabbed()
        let d = MockView()
        let split = try tree.inserting(view: d, at: c, direction: .down)
        #expect(ids(split.tabs(of: a)) == ids([a, c]), "the group is whole")
        #expect(ids(split.visibleLeaves) == ids([c, d, b]))
        // Switching tabs keeps d below whichever tab is on show.
        #expect(ids(split.activatingTab(a).visibleLeaves) == ids([a, d, b]))
    }

    @Test func stashingATabStashesItFromBesideTheGroup() throws {
        let (tree, a, b, c) = try tabbed()
        let stashed = try tree.stashing(c)
        #expect(stashed.tabs.isEmpty, "a and the stashed c are no longer a group")
        #expect(ids(stashed.visibleLeaves) == ids([a, b]))
        let back = stashed.restoring(c)
        #expect(ids(back.visibleLeaves) == ids([a, c, b]), "c comes back beside a, not into it")
    }

    @Test func aSwapCarriesTheTabsPlace() throws {
        let (tree, a, b, c) = try tabbed()
        let swapped = try tree.swapping(
            try #require(tree.root?.node(view: c)), with: try #require(tree.root?.node(view: b)))
        #expect(ids(swapped.tabs(of: a)) == ids([a, b]), "b takes c's place in the group")
        #expect(swapped.tabGroup(of: a.id)?.active == b.id)
        #expect(ids(swapped.visibleLeaves) == ids([b, c]))
    }

    @Test func aZoomedTabFollowsTheActiveOne() throws {
        let (tree, a, _, c) = try tabbed()
        let zoomed = tree.settingZoomed(try #require(tree.root?.node(view: c)))
        #expect(zoomed.visibleTree.zoomed == .leaf(view: c))
        #expect(zoomed.activatingTab(a).visibleTree.zoomed == .leaf(view: a))
    }

    @Test func aRatioChangeOnTheVisibleTreeIsLifted() throws {
        let (tree, a, b, _) = try tabbed()
        let resized = tree.applyingToVisible { visible in
            SplitTree(root: visible.root?.resizing(to: 0.6), zoomed: nil, stashed: [])
        }
        #expect(resized.tabs == tree.tabs, "the groups survive a layout change")
        guard case .split(let root) = resized.activatingTab(a).visibleTree.root else {
            Issue.record("expected a split"); return
        }
        #expect(abs(root.ratio - 0.6) < 0.0001)
        #expect(root.right == .leaf(view: b))
    }

    // MARK: Codable

    @Test func tabsRoundTripAndAnOldEncodingHasNone() throws {
        let (tree, a, _, c) = try tabbed()
        let data = try JSONEncoder().encode(tree)
        let back = try JSONDecoder().decode(SplitTree<MockView>.self, from: data)
        let group = try #require(back.tabs.first)
        #expect(group.members.count == 2)
        // Mock views decode as new instances: compare by position.
        let leaves = try #require(back.root?.leaves())
        let original = try #require(tree.root?.leaves())
        let index = { (id: UUID) in original.firstIndex { $0.id == id } }
        #expect(group.members.compactMap { id in leaves.firstIndex { $0.id == id } }
                == [a.id, c.id].compactMap(index))
        #expect(leaves.firstIndex { $0.id == group.active } == index(c.id))

        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "tabs")
        let old = try JSONDecoder().decode(
            SplitTree<MockView>.self, from: try JSONSerialization.data(withJSONObject: json))
        #expect(old.tabs.isEmpty)
        #expect(old.visibleLeaves.count == 3, "an old encoding shows every pane")
    }
}
