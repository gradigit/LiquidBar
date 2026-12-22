import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Switcher display")
struct SwitcherDisplayTests {
    private func window(_ id: UInt32, display: UInt32) -> WindowInfo {
        WindowInfo(id: WindowId(id), bundleId: BundleId("com.example"), appName: "Example", title: "W\(id)",
                   isHidden: false, isMinimized: false, monitorId: MonitorId(display),
                   bounds: WindowBounds(x: 0, y: 0, width: 800, height: 600))
    }

    @Test func opensWhereTheFocusedWindowIsNotWhereTheNextWindowIs() {
        // Focused on display 2; the next window in the list is on display 1.
        let windows = [window(10, display: 2), window(20, display: 1)]
        #expect(EventLoop.switcherDisplayId(focusedWindowId: 10, windows: windows,
                                            cachedFocusDisplayId: 1, pointerDisplayId: 3) == 2)
    }

    @Test func fallsBackToTheLastFocusedDisplayThenThePointer() {
        let windows = [window(20, display: 1)]
        #expect(EventLoop.switcherDisplayId(focusedWindowId: 99, windows: windows,
                                            cachedFocusDisplayId: 2, pointerDisplayId: 3) == 2)
        #expect(EventLoop.switcherDisplayId(focusedWindowId: nil, windows: windows,
                                            cachedFocusDisplayId: nil, pointerDisplayId: 3) == 3)
    }
}
