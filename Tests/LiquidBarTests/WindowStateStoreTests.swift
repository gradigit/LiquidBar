import Testing
@testable import LiquidBar

@Suite
struct WindowStateStoreTests {
    @Test @MainActor func duplicateRowsCannotMaskRemovedWindow() {
        let store = WindowStateStore()
        let first = makeTestWindow(id: 1, bundle: "app", title: "A")
        let second = makeTestWindow(id: 2, bundle: "app", title: "B")
        _ = store.update(windows: [first, second], config: Config())
        #expect(store.update(windows: [first, first], config: Config()))
        #expect(store.getWindows().map(\.id.raw) == [1])
    }

    @Test func groupedIdentityMatchesOrderedScanAcrossChromeWrappersAndDisplays() {
        let bundles = ["com.google.Chrome", "com.google.Chrome.app.a", "com.google.Chrome.app.b", "other"]
        // Explicit types: CI's compiler times out inferring this closure.
        let bounds = WindowBounds(x: 0, y: 0, width: 600, height: 400)
        let windows: [WindowInfo] = (0..<80).map { (i: Int) -> WindowInfo in
            let id = UInt32(i + 1)
            let monitor = UInt32(i % 3)
            let title: String = "Doc \(i % 5)"
            return makeTestWindow(id: id, bundle: bundles[i % 4], title: title,
                                  isHidden: i < 20, monitorId: monitor, bounds: bounds)
        }
        var expected: [WindowInfo] = []
        for window in windows {
            if let index = expected.firstIndex(where: { WindowLogicalIdentity.isLikelySameWindow($0, window) }) {
                if WindowLogicalIdentity.prefers(window, over: expected[index]) { expected[index] = window }
            } else { expected.append(window) }
        }
        #expect(WindowLogicalIdentity.deduped(windows).map(\.id) == expected.map(\.id))
    }

    @Test @MainActor func testChangeDetection() {
        let store = WindowStateStore()
        let config = Config()

        let windows1 = [makeTestWindow(id: 1, bundle: "com.test.app", title: "Window 1")]
        #expect(store.update(windows: windows1, config: config) == true)

        // Different windows = changed
        let windows2 = [makeTestWindow(id: 2, bundle: "com.test.app", title: "Window 2")]
        #expect(store.update(windows: windows2, config: config) == true)
    }

    @Test @MainActor func testSameWindows() {
        let store = WindowStateStore()
        let config = Config()

        let windows = [makeTestWindow(id: 1, bundle: "com.test.app", title: "Window 1")]
        _ = store.update(windows: windows, config: config)

        // Same windows again = no change
        let same = [makeTestWindow(id: 1, bundle: "com.test.app", title: "Window 1")]
        #expect(store.update(windows: same, config: config) == false)
    }

    @Test @MainActor func geometryChangeThatSeparatesChromeAppRequestsRender() {
        let store = WindowStateStore()
        let config = Config(groupByApp: false)
        let overlappingBounds = WindowBounds(x: 0, y: 30, width: 1280, height: 1378)

        let chromeWindow = WindowInfo(
            id: WindowId(10),
            bundleId: BundleId("com.google.Chrome"),
            appName: "Google Chrome",
            title: "v2 ops console",
            isHidden: false,
            isMinimized: false,
            monitorId: MonitorId(3),
            bounds: overlappingBounds
        )
        let chromeAppWindow = WindowInfo(
            id: WindowId(20),
            bundleId: BundleId("com.google.Chrome.app.example"),
            appName: "v2 ops console",
            title: "v2 ops console",
            isHidden: false,
            isMinimized: false,
            monitorId: MonitorId(3),
            bounds: overlappingBounds
        )

        #expect(store.update(windows: [chromeWindow, chromeAppWindow], config: config))
        #expect(UIRenderer.render(from: store, config: config).count == 1)

        let separatedChromeAppWindow = WindowInfo(
            id: chromeAppWindow.id,
            bundleId: chromeAppWindow.bundleId,
            appName: chromeAppWindow.appName,
            title: chromeAppWindow.title,
            isHidden: chromeAppWindow.isHidden,
            isMinimized: chromeAppWindow.isMinimized,
            monitorId: chromeAppWindow.monitorId,
            bounds: WindowBounds(x: 1280, y: 30, width: 1280, height: 1378)
        )

        #expect(store.update(windows: [chromeWindow, separatedChromeAppWindow], config: config))
        #expect(UIRenderer.render(from: store, config: config).count == 2)
        #expect(store.getWindows().first { $0.id == chromeAppWindow.id }?.bounds.x == 1280)

        #expect(store.update(windows: [chromeWindow, chromeAppWindow], config: config))
        #expect(UIRenderer.render(from: store, config: config).count == 1)
        #expect(store.getWindows().first { $0.id == chromeAppWindow.id }?.bounds.x == 0)
    }

    @Test @MainActor func subpointGeometryChangeCanCrossLogicalIdentityBoundary() {
        let store = WindowStateStore()
        let config = Config(groupByApp: false)
        let first = makeTestWindow(
            id: 1,
            bundle: "com.example.editor",
            title: "Document",
            bounds: WindowBounds(x: 0, y: 30, width: 100, height: 600)
        )
        let overlappingSecond = makeTestWindow(
            id: 2,
            bundle: "com.example.editor",
            title: "Document",
            bounds: WindowBounds(x: 7.8, y: 30, width: 100, height: 600)
        )

        #expect(store.update(windows: [first, overlappingSecond], config: config))
        #expect(UIRenderer.render(from: store, config: config).count == 1)

        let separatedSecond = makeTestWindow(
            id: 2,
            bundle: "com.example.editor",
            title: "Document",
            bounds: WindowBounds(x: 8.2, y: 30, width: 100, height: 600)
        )
        #expect(store.update(windows: [first, separatedSecond], config: config))
        #expect(UIRenderer.render(from: store, config: config).count == 2)
        #expect(store.getWindows().first { $0.id.raw == 2 }?.bounds.x == 8.2)
    }

    @Test @MainActor func ordinaryGeometryChangeRefreshesBoundsWithoutRequestingRender() {
        let store = WindowStateStore()
        let config = Config(groupByApp: false)
        let original = makeTestWindow(
            id: 1,
            bundle: "com.example.editor",
            title: "Document",
            bounds: WindowBounds(x: 0, y: 30, width: 900, height: 700)
        )
        let moved = makeTestWindow(
            id: 1,
            bundle: "com.example.editor",
            title: "Document",
            bounds: WindowBounds(x: 320, y: 80, width: 1100, height: 760)
        )

        #expect(store.update(windows: [original], config: config))
        #expect(!store.update(windows: [moved], config: config))
        #expect(store.getWindows().first?.bounds.x == 320)
        #expect(store.getWindows().first?.bounds.width == 1100)
    }

    @Test @MainActor func blacklistChangeAppliesWithoutAWindowServerChange() {
        let store = WindowStateStore()
        let window = makeTestWindow(id: 1, bundle: "com.example.blocked", title: "Blocked")

        #expect(store.update(windows: [window], config: Config()))
        #expect(store.update(
            windows: [window],
            config: Config(blacklistedApps: ["com.example.blocked"])
        ))
        #expect(store.getWindows().isEmpty)
    }

    @Test @MainActor func testBlacklist() {
        let store = WindowStateStore()
        let config = Config(blacklistedApps: ["com.blocked.app"])

        let windows = [
            makeTestWindow(id: 1, bundle: "com.test.app", title: "Allowed"),
            makeTestWindow(id: 2, bundle: "com.blocked.app", title: "Blocked"),
        ]
        _ = store.update(windows: windows, config: config)

        let result = store.getWindows()
        #expect(result.count == 1)
        #expect(result[0].bundleId.raw == "com.test.app")
    }

    @Test @MainActor func testReorder() {
        let store = WindowStateStore()
        let config = Config()

        let windows = [
            makeTestWindow(id: 1, bundle: "com.a", title: "A"),
            makeTestWindow(id: 2, bundle: "com.b", title: "B"),
            makeTestWindow(id: 3, bundle: "com.c", title: "C"),
        ]
        _ = store.update(windows: windows, config: config)

        store.reorder(from: 0, to: 2)
        let order = store.windowOrder
        #expect(order.count == 3)
        // `to` is an insertion marker in the original order, so moving 0 -> 2
        // places the first item before the original item at index 2.
        #expect(order.map(\.raw) == [2, 1, 3])
    }

    @Test @MainActor func testApplyPreferredWindowOrder() {
        let store = WindowStateStore()
        let config = Config()

        let windows = [
            makeTestWindow(id: 1, bundle: "com.a", title: "A"),
            makeTestWindow(id: 2, bundle: "com.b", title: "B"),
            makeTestWindow(id: 3, bundle: "com.c", title: "C"),
            makeTestWindow(id: 4, bundle: "com.d", title: "D"),
        ]
        _ = store.update(windows: windows, config: config)

        let changed = store.applyPreferredWindowOrder([3, 1, 999, 3])
        #expect(changed == true)
        #expect(store.windowOrder.map(\.raw) == [3, 1, 2, 4])
    }

    @Test @MainActor func hiddenAppWindowsAreRetainedWhenMissingFromPoll() {
        let store = WindowStateStore()
        var config = Config()
        config.showHiddenApps = true

        let visibleWindow = makeTestWindow(id: 1, bundle: "com.test.hidden", title: "Hidden soon")
        #expect(store.update(windows: [visibleWindow], config: config) == true)

        let changed = store.update(
            windows: [],
            config: config,
            hiddenBundleIds: ["com.test.hidden"]
        )

        let windows = store.getWindows()
        #expect(changed == true)
        #expect(windows.count == 1)
        #expect(windows[0].id.raw == 1)
        #expect(windows[0].isHidden == true)
    }

    @Test @MainActor func pendingCloseIsNotRetainedAsHidden() {
        let store = WindowStateStore()
        var config = Config()
        config.showHiddenApps = true

        let window = makeTestWindow(id: 1, bundle: "com.test.hidden", title: "Closing")
        #expect(store.update(windows: [window], config: config))

        let changed = store.update(
            windows: [],
            config: config,
            hiddenBundleIds: ["com.test.hidden"],
            excludedHiddenWindowIds: [1]
        )

        #expect(changed)
        #expect(store.getWindows().isEmpty)
    }

    @Test @MainActor func hiddenRetentionDropsStaleIdWhenReplacementSurfaceIsObserved() {
        let store = WindowStateStore()
        var config = Config()
        config.showHiddenApps = true
        config.groupByApp = false

        let bounds = WindowBounds(x: 100, y: 120, width: 900, height: 640)
        let original = makeTestWindow(id: 10, bundle: "com.test.hidden", title: "Project", bounds: bounds)
        #expect(store.update(windows: [original], config: config))

        let replacement = makeTestWindow(
            id: 20,
            bundle: "com.test.hidden",
            title: "Project",
            isHidden: true,
            bounds: WindowBounds(x: 108, y: 120, width: 900, height: 640)
        )
        #expect(store.update(
            windows: [replacement],
            config: config,
            hiddenBundleIds: ["com.test.hidden"]
        ))

        let windows = store.getWindows()
        #expect(windows.map(\.id.raw) == [20])
        #expect(windows[0].isHidden)
    }

    @Test @MainActor func hiddenRetentionKeepsDistinctSameTitleWindows() {
        let store = WindowStateStore()
        var config = Config()
        config.showHiddenApps = true

        let first = makeTestWindow(
            id: 10,
            bundle: "com.test.hidden",
            title: "Untitled",
            bounds: WindowBounds(x: 0, y: 0, width: 640, height: 480)
        )
        let second = makeTestWindow(
            id: 20,
            bundle: "com.test.hidden",
            title: "Untitled",
            bounds: WindowBounds(x: 760, y: 0, width: 640, height: 480)
        )
        #expect(store.update(windows: [first, second], config: config))

        let observedSecond = makeTestWindow(
            id: 30,
            bundle: "com.test.hidden",
            title: "Untitled",
            isHidden: true,
            bounds: WindowBounds(x: 760, y: 0, width: 640, height: 480)
        )
        #expect(store.update(
            windows: [observedSecond],
            config: config,
            hiddenBundleIds: ["com.test.hidden"]
        ))

        #expect(store.getWindows().map(\.id.raw) == [10, 30])
    }

    @Test @MainActor func missingHiddenAppWindowsAreDroppedWhenHiddenAppsDisabled() {
        let store = WindowStateStore()
        var config = Config()
        config.showHiddenApps = false

        let visibleWindow = makeTestWindow(id: 1, bundle: "com.test.hidden", title: "Hidden soon")
        #expect(store.update(windows: [visibleWindow], config: config) == true)

        let changed = store.update(
            windows: [],
            config: config,
            hiddenBundleIds: ["com.test.hidden"]
        )

        #expect(changed == true)
        #expect(store.getWindows().isEmpty)
    }

    @Test @MainActor func testReorderSubset() {
        let store = WindowStateStore()
        let config = Config()

        let windows = [
            makeTestWindow(id: 1, bundle: "com.a", title: "A"),
            makeTestWindow(id: 2, bundle: "com.a", title: "B"),
            makeTestWindow(id: 3, bundle: "com.a", title: "C"),
            makeTestWindow(id: 4, bundle: "com.b", title: "D"),
        ]
        _ = store.update(windows: windows, config: config)

        let changed = store.reorderSubset(orderedWindowIds: [3, 1, 2])
        #expect(changed == true)
        #expect(store.windowOrder.map(\.raw) == [3, 1, 2, 4])
    }
}
