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

    private func tab(_ id: UInt32, _ bundle: String = "term", x: Double = 0) -> WindowInfo {
        WindowInfo(id: WindowId(id), bundleId: BundleId(bundle), appName: "", title: "\(id)", isHidden: false,
                   isMinimized: false, monitorId: MonitorId(1), bounds: WindowBounds(x: x, y: 30, width: 1280, height: 1378))
    }

    @Test func switchingTabsKeepsTheItemInPlace() {
        var book = WindowOrderBook(order: [1, 50, 60, 2, 3])
        let other = [tab(50, "a", x: 9), tab(60, "b", x: 9)]
        func poll(_ front: UInt32, _ now: Double) -> [UInt32] {
            let live = [tab(front)] + other
            _ = book.followTabs(live: live, isDesktopSettled: true, now: now)
            book.reconcile(live: live, existence: nil, now: now)
            return book.order.filter { [front, 50, 60].contains($0) }
        }
        #expect(poll(1, 0) == [1, 50, 60])
        #expect(poll(3, 1) == [3, 50, 60])
        #expect(poll(2, 2) == [2, 50, 60])
        #expect(poll(99, 3) == [99, 50, 60], "a new tab")
        #expect(poll(1, 4) == [1, 50, 60])
        #expect(Set(book.order) == [1, 2, 3, 50, 60, 99] && book.order.count == 6)
    }

    @Test func aTabSwitchedWhileClosedTakesTheSlot() {
        let other = tab(50, "a", x: 9)
        // 1 was in front when LiquidBar quit. 3 is in front at launch.
        var book = WindowOrderBook(order: [1, 2, 50, 3])
        let switches = book.followTabsSwitchedWhileClosed(live: [tab(3), other], shownBefore: [1, 50], covered: [tab(1)])
        #expect(switches == [.init(shown: 3, hidden: 1, sharesSlot: true)])
        book.reconcile(live: [tab(3), other], existence: [1, 2], now: 0)
        #expect(book.order == [3, 1, 2, 50])
        // A tab opened while closed has no slot yet.
        book = WindowOrderBook(order: [1, 50, 60])
        _ = book.followTabsSwitchedWhileClosed(live: [tab(9), other], shownBefore: [1, 50], covered: [tab(1)])
        #expect(book.order == [9, 1, 50, 60])
    }

    @Test func twoStackedWindowsBothSwitchedKeepBothSlots() {
        let other = tab(50, "a", x: 9)
        var book = WindowOrderBook(order: [1, 50, 2, 60, 3, 4])
        _ = book.followTabsSwitchedWhileClosed(live: [tab(4), tab(3), other], shownBefore: [1, 2, 50], covered: [tab(2), tab(1)])
        #expect(book.order == [3, 1, 50, 4, 2, 60])
    }

    @Test func otherChangesWhileClosedKeepTheirSlots() {
        let other = tab(50, "a", x: 9), order: [UInt32] = [1, 50, 2, 3]
        func result(_ live: [WindowInfo], _ before: Set<UInt32>, _ covered: [WindowInfo]) -> [UInt32] {
            var book = WindowOrderBook(order: order)
            _ = book.followTabsSwitchedWhileClosed(live: live, shownBefore: before, covered: covered)
            return book.order
        }
        #expect(result([tab(3)], [1, 50], [tab(1), other]) == order, "another desktop")
        #expect(result([tab(3), other], [1, 50], []) == order, "the old window closed")
        #expect(result([tab(3), other], [1, 50], [tab(1, x: 700)]) == order, "another place")
        #expect(result([tab(3), other], [1, 50], [tab(1, "b")]) == order, "another app")
        #expect(result([tab(3), other], [1, 2, 50], [tab(1), tab(2)]) == order, "either could be the one covered")
        #expect(result([tab(2), tab(3), other], [1, 50], [tab(1)]) == order, "either could be the new tab")
        #expect(result([tab(3), other], [], []) == order, "nothing saved, as after an update")
    }

    @Test func tabsSeenInSeparatePollsStillShareTheSlot() {
        var book = WindowOrderBook(order: [1, 50, 2])
        let other = tab(50, "a", x: 9)
        _ = book.followTabs(live: [tab(1), other], isDesktopSettled: true, now: 0)
        _ = book.followTabs(live: [other], isDesktopSettled: true, now: 1)
        #expect(book.followTabs(live: [tab(2), other], isDesktopSettled: true, now: 1.3).map(\.sharesSlot) == [true])
        #expect(book.order == [2, 1, 50])
    }

    @Test func terminalTabsOfSlightlyDifferentSizesShareTheSlot() {
        func terminal(_ id: UInt32, _ x: Double, _ width: Double, _ height: Double) -> WindowInfo {
            WindowInfo(id: WindowId(id), bundleId: BundleId("com.apple.Terminal"), appName: "", title: "", isHidden: false,
                       isMinimized: false, monitorId: MonitorId(1), bounds: WindowBounds(x: x, y: 30, width: width, height: height))
        }
        var book = WindowOrderBook(order: [1, 50, 2])
        let other = tab(50, "a", x: 9)
        _ = book.followTabs(live: [terminal(1, 1277, 1283, 1380), other], isDesktopSettled: true, now: 0)
        _ = book.followTabs(live: [terminal(2, 1280, 1279, 1374), other], isDesktopSettled: true, now: 1)
        #expect(book.order == [2, 1, 50])
        // Closing the second tab hides the tab bar.
        _ = book.followTabs(live: [terminal(1, 1280, 1276, 1344), other], isDesktopSettled: true, now: 5)
        #expect(book.order == [1, 2, 50])
    }

    @Test func otherChangesAreNotTakenForTabs() {
        func after(_ live: [WindowInfo], settled: Bool = true, now: Double = 1) -> [UInt32] {
            var book = WindowOrderBook(order: [1, 50, 2, 70])
            _ = book.followTabs(live: [tab(1), tab(50, "a")], isDesktopSettled: true, now: 0)
            _ = book.followTabs(live: live, isDesktopSettled: settled, now: now)
            return book.order
        }
        #expect(after([tab(2, x: 700), tab(50, "a")]) == [1, 50, 2, 70], "another place")
        #expect(after([tab(2), tab(50, "a")], settled: false) == [1, 50, 2, 70], "desktop switch")
        #expect(after([tab(2), tab(70, "b")]) == [1, 50, 2, 70], "other apps changed too")
        #expect(after([tab(1), tab(2), tab(50, "a")]) == [1, 50, 2, 70], "a second window")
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
