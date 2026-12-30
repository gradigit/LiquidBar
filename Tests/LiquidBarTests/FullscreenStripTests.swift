import CoreGraphics
import Darwin
import Testing
@testable import LiquidBar

/// Chrome's windows in full screen, as the window server lists them.
@Suite struct FullscreenStripTests {
    private static let displays: [(CGDirectDisplayID, WindowBounds)] = [
        (1, WindowBounds(x: 0, y: 0, width: 2560, height: 1440)),
        (3, WindowBounds(x: 2560, y: -304, width: 3840, height: 2160)),
    ]

    private static func window(_ id: UInt32, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
                               title: String = "", pid: pid_t = 9) -> (info: WindowInfo, pid: pid_t) {
        (WindowInfo(id: WindowId(id), bundleId: BundleId("com.google.Chrome"), appName: "Google Chrome", title: title,
                    isHidden: false, isMinimized: false, monitorId: MonitorId(3),
                    bounds: WindowBounds(x: x, y: y, width: width, height: height)), pid)
    }

    private static func strips(_ entries: [(info: WindowInfo, pid: pid_t)]) -> [UInt32: UInt32] {
        WindowManager.fullscreenStrips(entries, displays: displays)
    }

    @Test func toolbarStripsBelongToTheirPage() {
        let covering = Self.window(10, 2560, -304, 3840, 2160, title: "Page")
        #expect(Self.strips([Self.window(11, 2560, -351, 3840, 47), Self.window(12, 2560, -304, 3840, 115), covering])
                == [11: 10, 12: 10])
        // With the toolbar always shown, the page starts below it.
        let below = Self.window(10, 2560, -223, 3840, 2079, title: "Page")
        #expect(Self.strips([Self.window(11, 2560, -304, 3840, 81), below]) == [11: 10])
        // The menu bar slid in and pushed a title bar and the toolbar down over the page.
        #expect(Self.strips([Self.window(11, 2560, -274, 3840, 32), Self.window(12, 2560, -242, 3840, 81, title: "Page"), below])
                == [11: 10, 12: 10])
    }

    @Test func otherWindowsStay() {
        let page = Self.window(10, 2560, -304, 3840, 2160, title: "Page")
        #expect(Self.strips([Self.window(11, 2560, -304, 3840, 81, title: "Ticker"), page]).isEmpty, "titled")
        #expect(Self.strips([Self.window(11, 2560, 500, 3840, 81), page]).isEmpty, "in the middle")
        #expect(Self.strips([Self.window(11, 3000, -304, 415, 84), page]).isEmpty, "narrow")
        #expect(Self.strips([Self.window(11, 2560, -304, 3840, 81, pid: 8), page]).isEmpty, "another app's page")
        #expect(Self.strips([Self.window(11, 2560, -304, 3840, 81), Self.window(10, 2560, -274, 1920, 2082, title: "Page")]).isEmpty,
                "no full-screen page")
        #expect(Self.strips([page]).isEmpty)
    }
}
