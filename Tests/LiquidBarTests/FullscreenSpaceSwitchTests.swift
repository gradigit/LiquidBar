import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Full-screen Space switches")
@MainActor
struct FullscreenSpaceSwitchTests {
    private func layout(fullscreen: Bool, current: String? = "space-1") -> DesktopLayout {
        DesktopLayout(display: "display-1", displayName: "Display", spaces: ["space-1"], current: current,
                      isNativeFullscreen: fullscreen)
    }

    @Test func edgeRevealHidesTheBarAsSoonAsAFullScreenSpaceIsEntered() {
        let manager = PanelManager()
        #expect(manager.updateNativeFullscreen([1: layout(fullscreen: true)], preview: false, revealAtEdge: true))
        #expect(manager.appFullscreenDisplayIds == [1])
        #expect(manager.fullscreenSuppressedDisplayIds.isEmpty)

        // Back on a desktop, the bar returns without waiting for the inventory.
        #expect(manager.updateNativeFullscreen([1: layout(fullscreen: false)], preview: false, revealAtEdge: true))
        #expect(manager.appFullscreenDisplayIds.isEmpty)
    }

    @Test func otherPoliciesLeaveEdgeRevealStateAlone() {
        let manager = PanelManager()
        #expect(manager.updateNativeFullscreen([1: layout(fullscreen: true)], preview: false, revealAtEdge: false))
        #expect(manager.appFullscreenDisplayIds.isEmpty)
    }

    @Test func anUnknownDesktopKeepsTheBarHidden() {
        let manager = PanelManager()
        _ = manager.updateNativeFullscreen([1: layout(fullscreen: true)], preview: false, revealAtEdge: true)
        _ = manager.updateNativeFullscreen([1: layout(fullscreen: false, current: nil)], preview: false, revealAtEdge: true)
        #expect(manager.appFullscreenDisplayIds == [1])
    }

    @Test func windowAdjustmentNeverWaitsLongOnOneApp() {
        #expect(AccessibilityService.adjustMessagingTimeout <= 0.25)
        #expect(AccessibilityService.adjustTimeBudget <= 0.2)
        #expect(AccessibilityService.globalMessagingTimeout <= 1.0)
    }
}
