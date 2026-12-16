import Foundation
import Testing
@testable import LiquidBar

@Suite("Window order book")
struct WindowOrderBookTests {
    @Test func stablePollRefreshesTitlesForLaterHandoff() {
        var book = WindowOrderBook(order: [1, 2])
        book.reconcile(live: [w(1), w(2)], existence: nil, now: 0)
        book.reconcile(live: [w(1, "com.test.app", "Renamed"), w(2)], existence: nil, now: 1)
        book.reconcile(live: [], existence: [], now: 2)
        book.reconcile(live: [w(3, "com.test.app", "Renamed")], existence: nil, now: 100)
        #expect(book.order == [3, 2])
    }

    private func w(_ id: UInt32, _ bundle: String = "com.test.app", _ title: String? = nil) -> WindowInfo {
        makeTestWindow(id: id, bundle: bundle, title: title ?? "Window \(id)")
    }

    @Test func spaceSwitchDoesNotReshuffleTheOrder() {
        var book = WindowOrderBook(order: [10, 20, 30])
        book.reconcile(live: [w(10), w(20), w(30)], existence: nil, now: 0)
        // Switch to another Space: 10 and 20 are no longer listed but still exist.
        book.reconcile(live: [w(30)], existence: [10, 20], now: 1)
        // Back again; the window list now reports them in focus order (20 before 10).
        book.reconcile(live: [w(20), w(30), w(10)], existence: nil, now: 2)
        #expect(book.order == [10, 20, 30])
    }

    @Test func backgroundTabKeepsItsSlotWhenExistenceIsUnknown() {
        var book = WindowOrderBook(order: [1, 2, 3])
        book.reconcile(live: [w(1), w(3)], existence: nil, now: 0)
        book.reconcile(live: [w(3), w(2), w(1)], existence: nil, now: 1)
        #expect(book.order == [1, 2, 3])
    }

    @Test func displayReconnectKeepsOrderOfWindowsThatBrieflyVanish() {
        var book = WindowOrderBook(order: [5, 6, 7, 8])
        book.reconcile(live: [w(5)], existence: [6, 7, 8], now: 0)
        book.reconcile(live: [w(8), w(7), w(6), w(5)], existence: nil, now: 30)
        #expect(book.order == [5, 6, 7, 8])
    }

    @Test func newWindowsAppendInCreationOrderNotFocusOrder() {
        var book = WindowOrderBook(order: [1])
        book.reconcile(live: [w(42), w(1), w(17)], existence: nil, now: 0)
        #expect(book.order == [1, 17, 42])
    }

    @Test func recreatedWindowWithSameTitleTakesTheOldSlot() {
        var book = WindowOrderBook(order: [1, 2, 3])
        book.reconcile(live: [w(1), w(2, "com.app.b", "Inbox"), w(3)], existence: nil, now: 0)
        // The app quits: window 2 is gone everywhere.
        book.reconcile(live: [w(1), w(3)], existence: [], now: 1)
        // It relaunches several minutes later with the same window title.
        book.reconcile(live: [w(1), w(3), w(99, "com.app.b", "Inbox")], existence: [], now: 300)
        #expect(book.order == [1, 99, 3])
    }

    @Test func singleRecreatedWindowWithNewTitleTakesTheSlotOnlySoonAfterClose() {
        var soon = WindowOrderBook(order: [1, 2, 3])
        soon.reconcile(live: [w(1), w(2, "com.app.b", "Old"), w(3)], existence: nil, now: 0)
        soon.reconcile(live: [w(1), w(3)], existence: [], now: 10)
        soon.reconcile(live: [w(1), w(3), w(50, "com.app.b", "New")], existence: [], now: 40)
        #expect(soon.order == [1, 50, 3])

        var late = WindowOrderBook(order: [1, 2, 3])
        late.reconcile(live: [w(1), w(2, "com.app.b", "Old"), w(3)], existence: nil, now: 0)
        late.reconcile(live: [w(1), w(3)], existence: [], now: 10)
        late.reconcile(live: [w(1), w(3), w(50, "com.app.b", "New")], existence: [], now: 200)
        #expect(late.order == [1, 2, 3, 50])
    }

    @Test func otherAppsNeverTakeAClosedSlot() {
        var book = WindowOrderBook(order: [1, 2])
        book.reconcile(live: [w(1, "com.a"), w(2, "com.b")], existence: nil, now: 0)
        book.reconcile(live: [w(1, "com.a")], existence: [], now: 1)
        book.reconcile(live: [w(1, "com.a"), w(3, "com.c")], existence: [], now: 2)
        #expect(book.order == [1, 2, 3])
    }

    @Test func closedSlotsExpire() {
        var book = WindowOrderBook(order: [1, 2, 3])
        book.reconcile(live: [w(1), w(2), w(3)], existence: nil, now: 0)
        book.reconcile(live: [w(1), w(3)], existence: [], now: 1)
        #expect(book.order == [1, 2, 3])
        book.reconcile(live: [w(1), w(3)], existence: nil, now: 1 + WindowOrderBook.closedSlotLifetime)
        #expect(book.order == [1, 3])
    }

    @Test func windowSeenAgainIsNoLongerTreatedAsClosed() {
        var book = WindowOrderBook(order: [1, 2])
        book.reconcile(live: [w(1), w(2)], existence: nil, now: 0)
        book.reconcile(live: [w(1)], existence: [], now: 1)
        book.reconcile(live: [w(1), w(2)], existence: nil, now: 2)
        book.reconcile(live: [w(1)], existence: nil, now: 2 + WindowOrderBook.closedSlotLifetime)
        #expect(book.order == [1, 2])
    }

    @Test func userReorderKeepsSlotsOfWindowsOutOfView() {
        var book = WindowOrderBook(order: [1, 99, 2, 3])
        // The user drags on the current Space, where 99 is not listed: 3 to the front.
        book.applyVisibleOrder([3, 1, 2])
        #expect(book.order == [3, 99, 1, 2])
    }

    @Test func emptyWindowListDoesNotWipeTheOrder() {
        // Lock screen, display sleep or a transition can report no windows at all. The old
        // code saved an empty order here, and every window then came back in focus order.
        var book = WindowOrderBook(order: [1, 2, 3])
        book.reconcile(live: [], existence: nil, now: 0)
        #expect(book.order == [1, 2, 3])
        book.reconcile(live: [w(3), w(1), w(2)], existence: nil, now: 1)
        #expect(book.order == [1, 2, 3])
    }

    @Test func duplicateSavedIdsAreDropped() {
        let book = WindowOrderBook(order: [1, 2, 1, 3, 2])
        #expect(book.order == [1, 2, 3])
    }

    /// The poll loop end to end: the store applies the book's order, so the bar keeps the
    /// user's order across a Space switch even though WindowServer lists windows in focus
    /// order.
    @Test @MainActor func storeFollowsTheBookAcrossASpaceSwitch() {
        let store = WindowStateStore()
        let config = Config(groupByApp: false)
        var book = WindowOrderBook(order: [10, 20, 30])

        func poll(_ windows: [WindowInfo], existence: Set<UInt32>?, now: CFAbsoluteTime) {
            _ = store.update(windows: windows, config: config)
            book.reconcile(live: store.getWindows(), existence: existence, now: now)
            _ = store.applyPreferredWindowOrder(book.order)
        }

        poll([w(30), w(20), w(10)], existence: nil, now: 0)
        #expect(store.getWindows().map(\.id.raw) == [10, 20, 30])
        poll([w(30)], existence: [10, 20], now: 1)
        poll([w(20), w(30), w(10)], existence: nil, now: 2)
        #expect(store.getWindows().map(\.id.raw) == [10, 20, 30])
    }

    @Test func relaunchedWindowIsOfferedItsOldSlotImmediately() {
        func window(_ id: UInt32, _ bundle: String) -> WindowInfo {
            WindowInfo(id: WindowId(id), bundleId: BundleId(bundle), appName: bundle, title: "",
                       isHidden: false, isMinimized: false, monitorId: MonitorId(1),
                       bounds: WindowBounds(x: 0, y: 0, width: 800, height: 600))
        }
        var book = WindowOrderBook(order: [1, 2, 3])
        book.reconcile(live: [window(1, "a"), window(2, "term"), window(3, "c")], existence: nil, now: 0)
        // Relaunch: the old window vanishes and a new one from the same app appears.
        let relaunched = [window(1, "a"), window(3, "c"), window(9, "term")]
        #expect(book.mayHandOff(to: relaunched))
        #expect(!book.mayHandOff(to: [window(1, "a"), window(3, "c"), window(9, "other")]))
        // An immediate existence check marks slot 2 closed, so 9 takes it over.
        book.reconcile(live: relaunched, existence: [], now: 1)
        #expect(book.order == [1, 9, 3])
    }
}
