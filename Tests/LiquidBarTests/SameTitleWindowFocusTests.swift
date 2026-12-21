import ApplicationServices
import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Same-title window focus")
@MainActor
struct SameTitleWindowFocusTests {
    // Stand-ins for two Accessibility windows that share a title; their IDs are
    // supplied through `windowIdOf`.
    private let first = AXUIElementCreateApplication(900_001)
    private let second = AXUIElementCreateApplication(900_002)

    private func ids(_ element: AXUIElement) -> UInt32? {
        if CFEqual(element, first) { return 101 }
        if CFEqual(element, second) { return 202 }
        return nil
    }

    @Test func theClickedWindowIsChosenByItsIDNotItsTitle() throws {
        let windows = [first, second] as CFArray
        for (target, expected) in [(UInt32(101), first), (UInt32(202), second)] {
            let match = try #require(AccessibilityService.matchAXWindow(
                in: windows, targetWindowId: target,
                targetBounds: CGRect(x: 0, y: 0, width: 800, height: 600),
                targetTitle: "Meet - Scrum is presenting", windowIdOf: ids))
            #expect(CFEqual(match, expected))
        }
    }

    @Test func anUnknownIDFallsBackToTitleAndGeometry() {
        // Stand-ins report no title or geometry, so the fallback finds nothing.
        #expect(AccessibilityService.matchAXWindow(
            in: [first, second] as CFArray, targetWindowId: 303,
            targetBounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            targetTitle: "Meet", windowIdOf: ids) == nil)
    }
}
