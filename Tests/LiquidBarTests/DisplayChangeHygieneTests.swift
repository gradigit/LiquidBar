import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Display change hygiene")
struct DisplayChangeHygieneTests {
    // Laptop only, after unplugging a main QHD that sat above it.
    private let laptop = CGRect(x: 0, y: 0, width: 1710, height: 1112)
    private let laptopPlacement = CGRect(x: 0, y: 38, width: 1710, height: 1042)

    @Test func windowLeftOnAnUnpluggedDisplayMovesToTheNearestOne() {
        let target = AccessibilityService.strandedRescueFrame(
            for: CGRect(x: 200, y: -1200, width: 1280, height: 900),
            displayBounds: [1: laptop],
            placementBounds: [1: laptopPlacement]
        )
        #expect(target == CGRect(x: 200, y: 38, width: 1280, height: 900))
    }

    @Test func oversizedStrandedWindowIsShrunkToFitAboveTheBar() {
        let target = AccessibilityService.strandedRescueFrame(
            for: CGRect(x: -2560, y: 0, width: 2560, height: 1440),
            displayBounds: [1: laptop],
            placementBounds: [1: laptopPlacement]
        )
        #expect(target == laptopPlacement)
    }

    @Test func windowWithItsCentreOnADisplayIsLeftAlone() {
        // Hanging off the edge but mostly visible: not stranded.
        let target = AccessibilityService.strandedRescueFrame(
            for: CGRect(x: 1200, y: 100, width: 800, height: 600),
            displayBounds: [1: laptop],
            placementBounds: [1: laptopPlacement]
        )
        #expect(target == nil)
    }

    @Test func rescueUsesFullDisplayWhenThereIsNoPlacementArea() {
        let target = AccessibilityService.strandedRescueFrame(
            for: CGRect(x: 3000, y: 100, width: 400, height: 300),
            displayBounds: [1: laptop, 2: CGRect(x: -2560, y: -1440, width: 2560, height: 1440)],
            placementBounds: [:]
        )
        #expect(target == CGRect(x: 1310, y: 100, width: 400, height: 300))
    }

    @Test func windowParkedPastAnEdgeOnPurposeIsLeftAlone() {
        // A window manager hid it bottom-right. No display was removed there.
        let unplugged = CGRect(x: 0, y: -1440, width: 2560, height: 1440)
        let parked = CGRect(x: 1709, y: 1111, width: 800, height: 600)
        #expect(AccessibilityService.strandedRescueFrame(
            for: parked, displayBounds: [1: laptop], placementBounds: [1: laptopPlacement], vacated: [unplugged]) == nil)
        #expect(AccessibilityService.strandedRescueFrame(
            for: CGRect(x: 200, y: -1200, width: 1280, height: 900), displayBounds: [1: laptop],
            placementBounds: [1: laptopPlacement], vacated: [unplugged]) != nil)
        #expect(AccessibilityService.vacatedDisplayAreas(before: [1: laptop, 2: unplugged], after: [1: laptop]) == [unplugged])
        #expect(AccessibilityService.vacatedDisplayAreas(before: [1: laptop], after: [1: laptop]).isEmpty)
    }

    @Test func placementStaysOutOfAVisibleDock() {
        // Dock on the left, 70 pt wide; bar at the bottom.
        let placement = CGRect(x: 0, y: 38, width: 1710, height: 1042)
        let visible = CGRect(x: 70, y: 38, width: 1640, height: 1074)
        #expect(AccessibilityService.excludingDock(placement, visible: visible)
                == CGRect(x: 70, y: 38, width: 1640, height: 1042))
        // Nonsense visible frame (for example during a display change): keep the placement.
        #expect(AccessibilityService.excludingDock(placement, visible: CGRect(x: 5_000, y: 0, width: 10, height: 10))
                == placement)
    }

    @Test func windowShowingASliverOnALiveDisplayIsNotRescued() {
        let removed = CGRect(x: 1710, y: 0, width: 2560, height: 1440)
        // Parked by a window manager at the right edge, centre where the external display was.
        let parked = CGRect(x: 1709, y: 400, width: 900, height: 600)
        #expect(AccessibilityService.strandedRescueFrame(
            for: parked, displayBounds: [1: laptop], placementBounds: [1: laptopPlacement], vacated: [removed]) == nil)
        let stranded = CGRect(x: 2200, y: 400, width: 900, height: 600)
        #expect(AccessibilityService.strandedRescueFrame(
            for: stranded, displayBounds: [1: laptop], placementBounds: [1: laptopPlacement], vacated: [removed]) != nil)
    }

    @Test func frameIsTransientWhenWindowServerAndAppSizesDisagree() {
        #expect(!AccessibilityService.isTransientFrame(
            windowServerSize: CGSize(width: 1280, height: 900),
            accessibilitySize: CGSize(width: 1281, height: 899)
        ))
        #expect(AccessibilityService.isTransientFrame(
            windowServerSize: CGSize(width: 320, height: 225),
            accessibilitySize: CGSize(width: 1280, height: 900)
        ))
    }

    /// Regression: minimizing a window slid its animated shape under the bar, and the
    /// taskbar adjustment wrote that shape to the real window, which came back misplaced.
    @Test func taskbarAdjustmentIgnoresAWindowThatIsMinimizingOrMoving() {
        let real = CGRect(x: 200, y: 80, width: 1280, height: 900)
        func settled(_ shown: CGRect, minimized: Bool = false, position: CGPoint? = real.origin) -> Bool {
            AccessibilityService.isSettledForAdjustment(windowServerFrame: shown, accessibilityPosition: position,
                                                        accessibilitySize: real.size, minimized: minimized)
        }
        let animating = CGRect(x: 900, y: 1010, width: 420, height: 180)
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let panel = AccessibilityService.PanelInfo(displayId: 1, frame: CGRect(x: 0, y: 0, width: 1710, height: 32),
                                                   position: .bottom)
        // The animated shape does overlap the bar, so only the guard stops the write.
        #expect(AccessibilityService.WindowAdjustmentPlanner().plan(
            forWindowFrame: animating, panel: panel, screenCGBounds: screen, screenNSFrame: screen) != nil)
        #expect(!settled(animating))
        #expect(!settled(real, minimized: true))
        #expect(!settled(real.offsetBy(dx: 0, dy: 60)))
        #expect(!settled(real, position: nil))
        #expect(settled(real))
        #expect(settled(real.offsetBy(dx: 1, dy: -1)))
    }

    @Test func zoneEditorNoticesThatItsDisplayIsGone() {
        let laptop = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let external = CGRect(x: 0, y: -1692, width: 3008, height: 1692)
        let region = CGRect(x: 0, y: -1662, width: 3008, height: 1622)
        #expect(ZoneEditorSession.isOnDisplay(region, displays: [laptop, external]))
        #expect(!ZoneEditorSession.isOnDisplay(region, displays: [laptop]))
    }

    @Test func midAnimationFrameIsReplacedByThePreviousSnapshotOrDropped() {
        func snapshot(_ id: UInt32, _ frame: CGRect, pid: pid_t = 1) -> AccessibilityService.RestorableWindowSnapshot {
            AccessibilityService.RestorableWindowSnapshot(
                pid: pid,
                bundleId: "com.example",
                windowId: id,
                title: "W\(id)",
                frame: frame,
                displayUUID: "d",
                displayFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440)
            )
        }
        let settled = snapshot(1, CGRect(x: 0, y: 0, width: 1280, height: 1400))
        let animating = snapshot(1, CGRect(x: 600, y: 1300, width: 120, height: 80))
        let fresh = snapshot(2, CGRect(x: 10, y: 10, width: 500, height: 500))
        let newOne = snapshot(3, CGRect(x: 20, y: 20, width: 90, height: 90))

        let result = WindowLayoutMemoryService.replacingTransientSnapshots(
            [animating, fresh, newOne],
            transientWindowIds: [1, 3],
            previous: [settled]
        )
        #expect(result == [settled, fresh])
    }
}
