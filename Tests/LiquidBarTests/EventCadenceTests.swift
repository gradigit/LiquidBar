import AppKit
@testable import LiquidBar
import Testing

@Suite("Event cadence")
struct EventCadenceTests {
    @Test func firstEventAfterQuietPeriodFlushesQuickly() {
        #expect(AXObserverService.flushDelay(
            now: 100, lastFlushAt: nil, minimumDelay: 0.02, minimumFlushInterval: 0.25
        ) == 0.02)
        #expect(AXObserverService.flushDelay(
            now: 100, lastFlushAt: 90, minimumDelay: 0.02, minimumFlushInterval: 0.25
        ) == 0.02)
    }

    @Test func busyEventStreamIsSpacedByMinimumInterval() {
        let delay = AXObserverService.flushDelay(
            now: 100.05, lastFlushAt: 100, minimumDelay: 0.02, minimumFlushInterval: 0.25
        )
        #expect(abs(delay - 0.20) < 0.0001)
    }

    @Test func clockStepBackwardsDoesNotStallFlush() {
        #expect(AXObserverService.flushDelay(
            now: 90, lastFlushAt: 100, minimumDelay: 0.02, minimumFlushInterval: 0.25
        ) == 0.02)
    }

    @Test func activationKeepsEnumerationCachesButHideClearsThem() {
        #expect(!EventLoop.workspaceActivityInvalidatesCaches(NSWorkspace.didActivateApplicationNotification))
        #expect(!EventLoop.workspaceActivityInvalidatesCaches(NSWorkspace.didDeactivateApplicationNotification))
        #expect(EventLoop.workspaceActivityInvalidatesCaches(NSWorkspace.didHideApplicationNotification))
        #expect(EventLoop.workspaceActivityInvalidatesCaches(NSWorkspace.didUnhideApplicationNotification))
    }

    @Test func windowAdjustmentFallbackIsLongerWithObservers() {
        #expect(EventLoop.windowAdjustmentFallbackInterval(axObserverActive: false) == 2.0)
        #expect(EventLoop.windowAdjustmentFallbackInterval(axObserverActive: true) > 2.0)
    }
}
