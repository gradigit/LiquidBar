import Testing
@testable import LiquidBar

@Suite("Reordering a full bar")
struct OverflowReorderTests {
    private func window(_ id: UInt32) -> TaskbarItem {
        .window(id: WindowId(id), bundleId: "app\(id)", title: "W\(id)", appName: "App", isHidden: false, isMinimized: false, screenId: 1)
    }

    /// The bar as drawn, with these windows folded into the overflow item.
    private func drawn(_ all: [TaskbarItem], folded: [UInt32]) -> [TaskbarItem] {
        var items: [TaskbarItem] = []
        for item in all {
            guard case .window(let id, _, _, _, _, _, _, _) = item, folded.contains(id.raw) else { items.append(item); continue }
            if !items.contains(where: \.isWindowOverflow) {
                items.append(.windowOverflow(windows: folded.map { WindowId($0) }, screenId: 1))
            }
        }
        return items
    }

    private func order(_ all: [TaskbarItem], folded: [UInt32], from: Int, to: Int) -> [UInt32]? {
        guard let move = EventLoop.reorderInFullList(visible: drawn(all, folded: folded), all: all, from: from, to: to) else { return nil }
        return EventLoop.visibleReorderPlan(items: all, from: move.from, to: move.to, tabGroups: [])?.windowOrder
    }

    @Test func visibleWindowsMoveAndFoldedOnesKeepTheirPlaces() {
        let all = [1, 2, 3, 4, 5].map(window)
        // Drawn: 1 2 3 [4 5]
        #expect(order(all, folded: [4, 5], from: 2, to: 0) == [3, 1, 2, 4, 5])
        #expect(order(all, folded: [4, 5], from: 0, to: 3) == [2, 3, 1, 4, 5])
        #expect(order(all, folded: [4, 5], from: 0, to: 2) == [2, 1, 3, 4, 5])
    }

    @Test func theFocusedWindowPastTheOverflowItemCanMoveIn() {
        let all = [1, 2, 3, 4, 5].map(window)
        // Drawn: 1 2 [3 4] 5
        #expect(order(all, folded: [3, 4], from: 3, to: 1) == [1, 5, 2, 3, 4])
        #expect(order(all, folded: [3, 4], from: 0, to: 4) == [2, 3, 4, 5, 1])
        // Dropped just past the overflow item: before the next item.
        #expect(order(all, folded: [3, 4], from: 0, to: 3) == [2, 3, 4, 1, 5])
        #expect(order(all, folded: [3, 4], from: 3, to: 3) == nil)
    }

    @Test func theOverflowItemItselfAndBadPositionsDoNothing() {
        let all = [1, 2, 3].map(window)
        #expect(order(all, folded: [2, 3], from: 1, to: 0) == nil)
        #expect(order(all, folded: [2, 3], from: 9, to: 0) == nil)
        #expect(order(all, folded: [2, 3], from: 0, to: 9) == nil)
    }
}
