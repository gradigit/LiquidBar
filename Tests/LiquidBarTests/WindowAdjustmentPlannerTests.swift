import AppKit
import Testing
@testable import LiquidBar

@Suite("Window Adjustment Planner")
@MainActor
struct WindowAdjustmentPlannerTests {
    private let planner = AccessibilityService.WindowAdjustmentPlanner()
    private let screenCG = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let screenNS = NSRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func bottomBarShrinksFullscreenWindowAboveBar() {
        let panel = makePanel(frame: NSRect(x: 0, y: 0, width: 1000, height: 40), position: .bottom)

        let plan = planner.plan(
            forWindowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan?.usableFrame == CGRect(x: 0, y: 0, width: 1000, height: 760))
        #expect(plan?.targetFrame == CGRect(x: 0, y: 0, width: 1000, height: 760))
        #expect(plan?.needsMove == false)
        #expect(plan?.needsResize == true)
    }

    @Test func topBarMovesAndShrinksWindowBelowBar() {
        let panel = makePanel(frame: NSRect(x: 0, y: 760, width: 1000, height: 40), position: .top)

        let plan = planner.plan(
            forWindowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan?.usableFrame == CGRect(x: 0, y: 40, width: 1000, height: 760))
        #expect(plan?.targetFrame == CGRect(x: 0, y: 40, width: 1000, height: 760))
        #expect(plan?.needsMove == true)
        #expect(plan?.needsResize == true)
    }

    @Test func leftBarMovesAndShrinksWindowRightward() {
        let panel = makePanel(frame: NSRect(x: 0, y: 0, width: 60, height: 800), position: .left)

        let plan = planner.plan(
            forWindowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan?.usableFrame == CGRect(x: 60, y: 0, width: 940, height: 800))
        #expect(plan?.targetFrame == CGRect(x: 60, y: 0, width: 940, height: 800))
        #expect(plan?.needsMove == true)
        #expect(plan?.needsResize == true)
    }

    @Test func rightBarMovesASmallWindowWithoutGrowingIt() {
        let panel = makePanel(frame: NSRect(x: 900, y: 0, width: 100, height: 800), position: .right)

        let plan = planner.plan(
            forWindowFrame: CGRect(x: 850, y: 100, width: 80, height: 300),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan?.usableFrame == CGRect(x: 0, y: 0, width: 900, height: 800))
        #expect(plan?.targetFrame == CGRect(x: 820, y: 100, width: 80, height: 300))
        #expect(plan?.needsMove == true)
        #expect(plan?.needsResize == false)
    }

    private func bottomPlan(_ frame: CGRect, menuBar: CGFloat = 25) -> CGRect? {
        planner.plan(
            forWindowFrame: frame,
            panel: makePanel(frame: NSRect(x: 0, y: 0, width: 1000, height: 40), position: .bottom),
            screenCGBounds: screenCG, screenNSFrame: screenNS, menuBarInset: menuBar
        )?.targetFrame
    }

    @Test func windowHangingOffTheSideIsLeftAlone() {
        #expect(bottomPlan(CGRect(x: 700, y: 100, width: 600, height: 400)) == nil)
        #expect(bottomPlan(CGRect(x: -300, y: 100, width: 600, height: 400)) == nil)
        #expect(bottomPlan(CGRect(x: 100, y: -20, width: 600, height: 400)) == nil)
        // Under the bar as well: only the bar's edge changes.
        #expect(bottomPlan(CGRect(x: 700, y: 400, width: 600, height: 400))
            == CGRect(x: 700, y: 400, width: 600, height: 360))
    }

    @Test func windowDraggedPastTheBottomKeepsItsSize() {
        #expect(bottomPlan(CGRect(x: 100, y: 500, width: 600, height: 400))
            == CGRect(x: 100, y: 360, width: 600, height: 400))
        // Too tall to fit: fill the space between the menu bar and the bar.
        #expect(bottomPlan(CGRect(x: 100, y: 25, width: 600, height: 900))
            == CGRect(x: 100, y: 25, width: 600, height: 735))
    }

    @Test func parkedWindowIsLeftAlone() {
        #expect(bottomPlan(CGRect(x: 999, y: 799, width: 600, height: 400)) == nil)
    }

    @Test func adjustedWindowNeedsNoSecondAdjustment() {
        for frame in [CGRect(x: 0, y: 25, width: 1000, height: 775), CGRect(x: 100, y: 500, width: 600, height: 400),
                      CGRect(x: 100, y: 25, width: 600, height: 900), CGRect(x: 50, y: 730, width: 300, height: 60)] {
            let once = bottomPlan(frame)
            #expect(once != nil)
            #expect(once.flatMap { bottomPlan($0) } == nil)
        }
    }

    @Test func windowInsideUsableFrameHasNoPlan() {
        let panel = makePanel(frame: NSRect(x: 0, y: 0, width: 60, height: 800), position: .left)

        let plan = planner.plan(
            forWindowFrame: CGRect(x: 80, y: 100, width: 400, height: 300),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan == nil)
    }

    @Test func unusableDisplayReservationHasNoPlan() {
        let narrowPlanner = AccessibilityService.WindowAdjustmentPlanner(minimumSize: 100)
        let panel = makePanel(frame: NSRect(x: 0, y: 0, width: 950, height: 800), position: .left)

        let plan = narrowPlanner.plan(
            forWindowFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
            panel: panel,
            screenCGBounds: screenCG,
            screenNSFrame: screenNS
        )

        #expect(plan == nil)
    }

    @Test func spanningWindowDetectionUsesIntersectionArea() {
        let screens: [(displayId: UInt32, bounds: WindowBounds)] = [
            (1, WindowBounds(x: 0, y: 0, width: 1000, height: 800)),
            (2, WindowBounds(x: 1000, y: 0, width: 1000, height: 800)),
        ]

        let spanning = WindowBounds(x: 900, y: 100, width: 200, height: 300)
        let singleDisplay = WindowBounds(x: 100, y: 100, width: 200, height: 300)

        #expect(planner.windowSpansMultipleDisplays(spanning, screens: screens))
        #expect(!planner.windowSpansMultipleDisplays(singleDisplay, screens: screens))
    }

    @Test func containedSameProcessPreviewSurfaceIsNotMutable() {
        let parent = AccessibilityService.WindowMutationCandidate(
            pid: 42,
            windowId: 100,
            frame: CGRect(x: 0, y: 32, width: 1240, height: 1080),
            title: "Bybit API"
        )
        let firefoxTabPreview = AccessibilityService.WindowMutationCandidate(
            pid: 42,
            windowId: 101,
            frame: CGRect(x: 190, y: 1010, width: 270, height: 170),
            title: "What is the Binance VIP Program?"
        )
        let otherAppPopup = AccessibilityService.WindowMutationCandidate(
            pid: 43,
            windowId: 200,
            frame: firefoxTabPreview.frame,
            title: firefoxTabPreview.title
        )

        #expect(AccessibilityService.isMutableWindowSurfaceCandidate(parent, among: [parent, firefoxTabPreview]))
        #expect(!AccessibilityService.isMutableWindowSurfaceCandidate(firefoxTabPreview, among: [parent, firefoxTabPreview]))
        #expect(AccessibilityService.isMutableWindowSurfaceCandidate(otherAppPopup, among: [parent, otherAppPopup]))
    }

    @Test func containedPreviewSurfaceDoesNotPlausiblyMatchParentAXWindow() {
        let parent = CGRect(x: 0, y: 32, width: 1240, height: 1080)
        let firefoxTabPreview = CGRect(x: 190, y: 1010, width: 270, height: 170)
        let sameOriginPreview = CGRect(x: 0, y: 32, width: 270, height: 170)
        let sameWindowCGAndAX = CGRect(x: 4, y: 36, width: 1232, height: 1068)

        #expect(!AccessibilityService.isPlausibleAXSurfaceMatch(
            targetBounds: firefoxTabPreview,
            axBounds: parent
        ))
        #expect(!AccessibilityService.isPlausibleAXSurfaceMatch(
            targetBounds: sameOriginPreview,
            axBounds: parent
        ))
        #expect(AccessibilityService.isPlausibleAXSurfaceMatch(
            targetBounds: sameWindowCGAndAX,
            axBounds: parent
        ))
    }

    private func makePanel(frame: NSRect, position: Position) -> AccessibilityService.PanelInfo {
        AccessibilityService.PanelInfo(displayId: 1, frame: frame, position: position)
    }
}
