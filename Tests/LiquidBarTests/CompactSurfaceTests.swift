import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Compact window surfaces")
struct CompactSurfaceTests {
    private func surface(_ x: Double, _ y: Double, _ width: Double, _ height: Double, title: String = "") -> WindowInfo {
        WindowInfo(id: WindowId(1), bundleId: BundleId("com.google.Chrome"), appName: "Google Chrome", title: title,
                   isHidden: false, isMinimized: false, monitorId: MonitorId(1),
                   bounds: WindowBounds(x: x, y: y, width: width, height: height))
    }

    private let fullScreenMeet = WindowManager.AXWindowSnapshot(
        title: "Meet - Scrum", isMinimized: false,
        position: CGPoint(x: 2560, y: -304), size: CGSize(width: 3840, height: 2160))

    @Test func chromesFullScreenToolbarStripsAreNotWindows() {
        // Chrome draws these untitled strips over a full-screen tab; each used to
        // appear as another "Meet - Scrum" item.
        #expect(!WindowManager.axConfirmsCompactSurface(surface(2560, -304, 3840, 115), snapshots: [fullScreenMeet]))
        #expect(!WindowManager.axConfirmsCompactSurface(surface(2560, -351, 3840, 47), snapshots: [fullScreenMeet]))
    }

    @Test func aSmallWindowMatchingItsOwnAccessibilityWindowStillCounts() {
        let palette = WindowManager.AXWindowSnapshot(
            title: "Find", isMinimized: false, position: CGPoint(x: 100, y: 100), size: CGSize(width: 400, height: 80))
        #expect(WindowManager.axConfirmsCompactSurface(surface(100, 100, 400, 80, title: "Find"),
                                                       snapshots: [fullScreenMeet, palette]))
    }
}
