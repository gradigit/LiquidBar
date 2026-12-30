import Testing
@testable import LiquidBar

@Suite
@MainActor
struct WindowListStabilizerTests {
    private func makeWindow(
        id: UInt32,
        title: String = "T",
        displayId: UInt32 = 0,
        width: Double = 100
    ) -> WindowInfo {
        WindowInfo(
            id: WindowId(id),
            bundleId: BundleId("com.example.app"),
            appName: "App",
            title: title,
            isHidden: false,
            isMinimized: false,
            monitorId: MonitorId(displayId),
            bounds: WindowBounds(x: 0, y: 0, width: width, height: 100)
        )
    }

    @Test func testEmptyPassesThroughWithoutSpaceChange() {
        let stabilizer = WindowListStabilizer()
        let out = stabilizer.stabilize(observed: [], now: 1.0)
        #expect(out.isEmpty)
    }

    @Test func testHoldsLastNonEmptyBrieflyAfterSpaceChange() {
        let stabilizer = WindowListStabilizer(config: .init(holdLastNonEmptyAfterSpaceChange: 0.20))

        let initial = [makeWindow(id: 1)]
        #expect(stabilizer.stabilize(observed: initial, now: 1.0).map(\.id.raw) == [1])

        stabilizer.noteSpaceChange(now: 2.0)

        // Within hold window: keep last non-empty list.
        let held = stabilizer.stabilize(observed: [], now: 2.10)
        #expect(held.map(\.id.raw) == [1])

        // Past hold window: allow truly empty list through.
        let empty = stabilizer.stabilize(observed: [], now: 2.30)
        #expect(empty.isEmpty)
    }

    @Test func testNonEmptyAlwaysWins() {
        let stabilizer = WindowListStabilizer(config: .init(holdLastNonEmptyAfterSpaceChange: 10.0))

        stabilizer.noteSpaceChange(now: 1.0)
        let out = stabilizer.stabilize(observed: [makeWindow(id: 2)], now: 1.01)
        #expect(out.map(\.id.raw) == [2])
    }

    @Test func holdsStrictSubsetDuringSpaceTransition() {
        let stabilizer = WindowListStabilizer(config: .init(holdLastNonEmptyAfterSpaceChange: 0.20))
        _ = stabilizer.stabilize(
            observed: [
                makeWindow(id: 1, title: "Old", width: 100),
                makeWindow(id: 2)
            ],
            now: 1.0
        )
        stabilizer.noteSpaceChange(now: 2.0)

        let held = stabilizer.stabilize(
            observed: [makeWindow(id: 1, title: "Fullscreen", width: 1440)],
            now: 2.10
        )

        #expect(held.map(\.id.raw) == [1, 2])
        #expect(held[0].title == "Fullscreen")
        #expect(held[0].bounds.width == 1440)
    }

    @Test func differentNonEmptySpaceInventoryStillWinsImmediately() {
        let stabilizer = WindowListStabilizer(config: .init(holdLastNonEmptyAfterSpaceChange: 0.20))
        _ = stabilizer.stabilize(
            observed: [makeWindow(id: 1), makeWindow(id: 2)],
            now: 1.0
        )
        stabilizer.noteSpaceChange(now: 2.0)

        let changed = stabilizer.stabilize(
            observed: [makeWindow(id: 3)],
            now: 2.10
        )

        #expect(changed.map(\.id.raw) == [3])
    }

    @Test func retainsPriorDisplayInventoryDuringAppFullscreen() {
        let stabilizer = WindowListStabilizer()
        let desktop = [
            makeWindow(id: 1, title: "Editor", displayId: 10),
            makeWindow(id: 2, title: "Browser", displayId: 10),
            makeWindow(id: 3, title: "External", displayId: 20)
        ]
        _ = stabilizer.stabilize(observed: desktop, now: 1.0)

        let fullscreen = makeWindow(
            id: 1,
            title: "Editor Fullscreen",
            displayId: 10,
            width: 1440
        )
        let retained = stabilizer.stabilize(
            observed: [fullscreen],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: [1, 2, 3],
            now: 2.0
        )

        #expect(retained.map(\.id.raw) == [1, 2])
        #expect(retained[0].title == "Editor Fullscreen")
        #expect(retained[0].bounds.width == 1440)
    }

    @Test func dropsRetainedFullscreenWindowsThatNoLongerExist() {
        let stabilizer = WindowListStabilizer()
        _ = stabilizer.stabilize(
            observed: [
                makeWindow(id: 1, displayId: 10),
                makeWindow(id: 2, displayId: 10)
            ],
            now: 1.0
        )

        let retained = stabilizer.stabilize(
            observed: [makeWindow(id: 1, displayId: 10, width: 1440)],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: [1],
            now: 2.0
        )

        #expect(retained.map(\.id.raw) == [1])
    }

    @Test func fullscreenRetentionFailsOpenWhenExistenceCheckIsUnavailable() {
        let stabilizer = WindowListStabilizer()
        _ = stabilizer.stabilize(
            observed: [
                makeWindow(id: 1, displayId: 10),
                makeWindow(id: 2, displayId: 10)
            ],
            now: 1.0
        )

        let retained = stabilizer.stabilize(
            observed: [makeWindow(id: 1, displayId: 10, width: 1440)],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: nil,
            now: 2.0
        )

        #expect(retained.map(\.id.raw) == [1, 2])
    }

    @Test func leavingFullscreenReturnsToObservedInventory() {
        let stabilizer = WindowListStabilizer()
        _ = stabilizer.stabilize(
            observed: [
                makeWindow(id: 1, displayId: 10),
                makeWindow(id: 2, displayId: 10)
            ],
            now: 1.0
        )
        _ = stabilizer.stabilize(
            observed: [makeWindow(id: 1, displayId: 10, width: 1440)],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: [1, 2],
            now: 2.0
        )

        let desktop = stabilizer.stabilize(
            observed: [makeWindow(id: 3, displayId: 10)],
            now: 3.0
        )

        #expect(desktop.map(\.id.raw) == [3])
    }

    @Test func learnsAboutWindowsOpenedDuringAppFullscreen() {
        let stabilizer = WindowListStabilizer()
        _ = stabilizer.stabilize(
            observed: [makeWindow(id: 1, displayId: 10)],
            now: 1.0
        )

        _ = stabilizer.stabilize(
            observed: [makeWindow(id: 2, displayId: 10, width: 1440)],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: [1, 2],
            now: 2.0
        )
        let switched = stabilizer.stabilize(
            observed: [makeWindow(id: 1, displayId: 10, width: 1440)],
            retainingInventoryOnDisplayIds: [10],
            existingWindowIds: [1, 2],
            now: 3.0
        )

        #expect(switched.map(\.id.raw) == [1, 2])
    }

    @Test func retainedRowsOnHiddenBarDisplayAreValidated() {
        // A fullscreen app hides the bar on display 2. A window that closed there
        // must not linger in the inventory the switcher reads.
        let stabilizer = WindowListStabilizer()
        let kept = makeWindow(id: 1, displayId: 2)
        let closed = makeWindow(id: 2, displayId: 2)
        stabilizer.rememberDesktop([kept, closed], displays: [2], excluding: [], now: 1)
        _ = stabilizer.stabilize(observed: [kept, closed], now: 1)
        #expect(stabilizer.retainedWindowIds(on: [2]) == [1, 2])
        let merged = stabilizer.stabilize(observed: [], retainingInventoryOnDisplayIds: [2],
                                          existingWindowIds: [1], now: 2)
        #expect(merged.map(\.id.raw) == [1])
    }

    @Test func aTabBehindAnotherIsNotRetained() {
        let stabilizer = WindowListStabilizer()
        let rows = [makeWindow(id: 1, displayId: 2), makeWindow(id: 2, displayId: 2)]
        stabilizer.rememberDesktop(rows, displays: [2], excluding: [], now: 1)
        _ = stabilizer.stabilize(observed: rows, now: 1)
        stabilizer.forget([2])
        let merged = stabilizer.stabilize(observed: [makeWindow(id: 3, displayId: 2)], retainingInventoryOnDisplayIds: [2],
                                          existingWindowIds: [1, 2, 3], now: 2)
        #expect(merged.map(\.id.raw).sorted() == [1, 3])
    }

    @Test func leavingFullscreenDoesNotForgetTheDesktop() {
        let stabilizer = WindowListStabilizer()
        let rows = (1...3).map { makeWindow(id: UInt32($0), displayId: 2) }
        func remember(_ windows: [WindowInfo], at now: Double) {
            stabilizer.rememberDesktop(windows, displays: [2], excluding: [], now: now)
        }
        remember(rows, at: 10)
        // The desktop slides back in with one window listed, for longer than the usual hold.
        remember([rows[0]], at: 20)
        stabilizer.noteSpaceChange(now: 21)
        remember([rows[0]], at: 21.9)
        #expect(stabilizer.retainedWindowIds(on: [2]) == [1, 2, 3])
        // Windows that really closed are forgotten once things settle.
        remember([rows[0]], at: 22.4)
        #expect(stabilizer.retainedWindowIds(on: [2]) == [1])
    }
}
