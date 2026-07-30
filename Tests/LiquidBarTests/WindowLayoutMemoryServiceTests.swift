import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Window Layout Memory")
struct WindowLayoutMemoryServiceTests {
    @Test func restoreAllowsSameDisplayUUIDsWithShiftedFrames() {
        let displayA = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-a",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 1440, height: 900))
        )
        let displayB = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-b",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1440, y: 0, width: 2560, height: 1440))
        )
        let displayAAfterReconnect = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-a",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: -1440, y: 120, width: 1440, height: 900))
        )
        let displayBAfterReconnect = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-b",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 2560, height: 1440))
        )
        let snapshotTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA, displayB])
        let shiftedTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayAAfterReconnect, displayBAfterReconnect])
        let singleDisplayTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA])

        #expect(WindowLayoutMemoryService.shouldAttemptRestore(
            snapshotTopology: snapshotTopology,
            currentTopology: shiftedTopology,
            capturedAt: 100,
            now: 120,
            maxAge: 60
        ))
        #expect(!WindowLayoutMemoryService.shouldAttemptRestore(
            snapshotTopology: snapshotTopology,
            currentTopology: singleDisplayTopology,
            capturedAt: 100,
            now: 120,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldAttemptRestore(
            snapshotTopology: snapshotTopology,
            currentTopology: snapshotTopology,
            capturedAt: 100,
            now: 200,
            maxAge: 60
        ))
    }

    @Test func restoreRejectsSameUUIDsWithStaleExternalDisplayFrame() {
        let builtIn = WindowLayoutMemoryService.DisplaySignature(
            uuid: "built-in",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 1512, height: 982))
        )
        let external = WindowLayoutMemoryService.DisplaySignature(
            uuid: "external",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1512, y: 0, width: 3008, height: 1692))
        )
        let staleExternal = WindowLayoutMemoryService.DisplaySignature(
            uuid: "external",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1512, y: 0, width: 1512, height: 982))
        )
        let scaledExternal = WindowLayoutMemoryService.DisplaySignature(
            uuid: "external",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1512, y: 0, width: 1920, height: 1080))
        )

        #expect(!WindowLayoutMemoryService.shouldAttemptRestore(
            snapshotTopology: WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, external]),
            currentTopology: WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, staleExternal]),
            capturedAt: 100,
            now: 110,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldAttemptRestore(
            snapshotTopology: WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, external]),
            currentTopology: WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, scaledExternal]),
            capturedAt: 100,
            now: 110,
            maxAge: 60
        ))
    }

    @Test func displayRelativeRestoreTargetTranslatesAcrossDisplayOriginChanges() {
        let snapshot = AccessibilityService.RestorableWindowSnapshot(
            pid: 100,
            bundleId: "com.example.app",
            windowId: 1,
            title: "Window",
            frame: CGRect(x: 1640, y: 100, width: 800, height: 600),
            displayUUID: "display-b",
            displayFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1440)
        )

        let target = AccessibilityService.windowLayoutRestoreTargetFrame(
            for: snapshot,
            activeDisplayBoundsByUUID: [
                "display-b": CGRect(x: -2560, y: 200, width: 2560, height: 1440),
            ]
        )

        #expect(target == CGRect(x: -2360, y: 300, width: 800, height: 600))
    }

    @Test func displayRelativeRestoreTargetScalesAndClampsWhenDisplaySizeChanges() {
        let snapshot = AccessibilityService.RestorableWindowSnapshot(
            pid: 100,
            bundleId: "com.example.app",
            windowId: 1,
            title: "Window",
            frame: CGRect(x: 2200, y: 900, width: 900, height: 700),
            displayUUID: "display-b",
            displayFrame: CGRect(x: 1000, y: 0, width: 2000, height: 1000)
        )

        let target = AccessibilityService.windowLayoutRestoreTargetFrame(
            for: snapshot,
            activeDisplayBoundsByUUID: [
                "display-b": CGRect(x: 0, y: 0, width: 1000, height: 500),
            ]
        )

        #expect(target == CGRect(x: 550, y: 150, width: 450, height: 350))
    }

    @Test func frameToleranceSkipsAlreadyRestoredWindows() {
        let target = CGRect(x: 100, y: 200, width: 900, height: 600)

        #expect(AccessibilityService.framesAreClose(
            target,
            CGRect(x: 102, y: 199, width: 901, height: 598),
            tolerance: 3
        ))
        #expect(!AccessibilityService.framesAreClose(
            target,
            CGRect(x: 108, y: 200, width: 900, height: 600),
            tolerance: 3
        ))
    }

    @Test func freshSnapshotIsProtectedFromIntermediateDisplayEvents() {
        let displayA = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-a",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 1440, height: 900))
        )
        let displayB = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-b",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1440, y: 0, width: 2560, height: 1440))
        )
        let displayC = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-c",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: -1920, y: 0, width: 1920, height: 1080))
        )
        let displayD = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-d",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 900, width: 1440, height: 900))
        )
        let twoDisplayTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA, displayB])
        let oneDisplayTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA])
        let differentTwoDisplayTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA, displayD])
        let threeDisplayTopology = WindowLayoutMemoryService.DisplayTopology(displays: [displayA, displayB, displayC])

        #expect(!WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: twoDisplayTopology,
            now: 120,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: twoDisplayTopology,
            now: 120,
            maxAge: 60,
            allowsSameDisplaySetReplacement: true
        ))
        #expect(!WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: differentTwoDisplayTopology,
            now: 120,
            maxAge: 60,
            allowsSameDisplaySetReplacement: true
        ))
        #expect(!WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            existingRecoveryPending: true,
            newTopology: twoDisplayTopology,
            now: 200,
            maxAge: 60,
            allowsSameDisplaySetReplacement: true
        ))
        #expect(!WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            existingRecoveryPending: true,
            newTopology: threeDisplayTopology,
            now: 120,
            maxAge: 60,
            allowsSameDisplaySetReplacement: true
        ))
        #expect(!WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: oneDisplayTopology,
            now: 120,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: oneDisplayTopology,
            existingCapturedAt: 100,
            newTopology: twoDisplayTopology,
            now: 120,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: twoDisplayTopology,
            now: 200,
            maxAge: 60
        ))
        #expect(WindowLayoutMemoryService.shouldReplaceSnapshot(
            existingTopology: twoDisplayTopology,
            existingCapturedAt: 100,
            newTopology: threeDisplayTopology,
            now: 120,
            maxAge: 60
        ))
    }

    @Test func restoreEligibilityDoesNotExpireMatchingDisplayTopology() {
        let displayA = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-a",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 1440, height: 900))
        )
        let displayB = WindowLayoutMemoryService.DisplaySignature(
            uuid: "display-b",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1440, y: 0, width: 2560, height: 1440))
        )
        let multiDisplay = WindowLayoutMemoryService.DisplayTopology(displays: [displayA, displayB])
        let builtInOnly = WindowLayoutMemoryService.DisplayTopology(displays: [displayA])

        #expect(WindowLayoutMemoryService.restoreEligibility(
            snapshotTopology: multiDisplay,
            currentTopology: builtInOnly,
            capturedAt: 100,
            now: 120,
            maxAge: 60
        ) == .missingDisplays)
        #expect(WindowLayoutMemoryService.restoreEligibility(
            snapshotTopology: multiDisplay,
            currentTopology: multiDisplay,
            capturedAt: 100,
            now: 200,
            maxAge: 60
        ) == .eligible)
        #expect(!WindowLayoutMemoryService.shouldDiscardSnapshotAfterFinalAttempt(
            reason: WindowLayoutMemoryService.RestoreEligibility.missingDisplays.rawValue
        ))
        #expect(WindowLayoutMemoryService.shouldDiscardSnapshotAfterFinalAttempt(
            reason: WindowLayoutMemoryService.RestoreEligibility.emptySnapshotTopology.rawValue
        ))
    }

    @Test func crossProcessWindowFallbackExpiresWithoutExpiringExactWindowRestore() {
        #expect(WindowLayoutMemoryService.shouldAllowCrossProcessFallback(
            capturedAt: 100,
            now: 160,
            maxAge: 60
        ))
        #expect(!WindowLayoutMemoryService.shouldAllowCrossProcessFallback(
            capturedAt: 100,
            now: 160.01,
            maxAge: 60
        ))
    }

    @Test func restoreOutcomeTelemetryIsDeterministicAndPrivacySafe() {
        let summary = WindowLayoutMemoryService.restoreOutcomeSummary([
            .verificationFailed: 2,
            .restored: 3,
            .alreadyAtTarget: 5,
        ])

        #expect(summary == "already_at_target:5,restored:3,verification_failed:2")
    }

    @Test func submittedRestoreMutationIsNotRetriedAfterVerificationFailure() {
        #expect(AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.restored))
        #expect(AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.verificationUnavailable))
        #expect(AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.verificationFailed))
        #expect(!AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.dragInProgress))
        #expect(!AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.liveWindowUnavailable))
        #expect(!AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(.mutationRejected))
    }

    @Test func partialRestoreKeepsUncompletedSnapshotsPending() {
        let first = makeSnapshot(windowId: 1)
        let second = makeSnapshot(windowId: 2)
        let third = makeSnapshot(windowId: 3)

        #expect(WindowLayoutMemoryService.remainingSnapshots(
            [first, second, third],
            afterCompleting: [second]
        ) == [first, third])
        #expect(WindowLayoutMemoryService.remainingSnapshots(
            [first, second],
            afterCompleting: []
        ) == [first, second])
    }

    @Test func partialRestoreDoesNotDiscardReusableBaseline() {
        let first = makeSnapshot(windowId: 1)
        let second = makeSnapshot(windowId: 2)
        let third = makeSnapshot(windowId: 3)
        var tracker = WindowLayoutMemoryService.RestoreTracker(
            baselineWindows: [first, second, third],
            recoveryPending: true
        )

        tracker.complete([first, second])
        #expect(tracker.pendingWindows == [third])
        #expect(tracker.baselineWindows == [first, second, third])
        #expect(tracker.recoveryPending)

        tracker.finishRecovery()
        #expect(tracker.pendingWindows == [first, second, third])
        #expect(!tracker.recoveryPending)

        tracker.beginRecovery()
        #expect(tracker.pendingWindows == [first, second, third])
        #expect(tracker.recoveryPending)
    }

    @Test func completeRestoreKeepsBaselineReadyForNextReconnect() {
        let first = makeSnapshot(windowId: 1)
        let second = makeSnapshot(windowId: 2)
        var tracker = WindowLayoutMemoryService.RestoreTracker(
            baselineWindows: [first, second],
            recoveryPending: true
        )

        tracker.complete([first, second])

        #expect(tracker.baselineWindows == [first, second])
        #expect(tracker.pendingWindows == [first, second])
        #expect(!tracker.recoveryPending)
    }

    @Test func restoreTopologyStabilityRequiresRepeatedMatchingTopology() {
        let builtIn = WindowLayoutMemoryService.DisplaySignature(
            uuid: "built-in",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 0, y: 0, width: 1512, height: 982))
        )
        let externalWrongInitialFrame = WindowLayoutMemoryService.DisplaySignature(
            uuid: "external",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1512, y: 0, width: 1512, height: 982))
        )
        let externalSettledFrame = WindowLayoutMemoryService.DisplaySignature(
            uuid: "external",
            frame: WindowLayoutMemoryService.RoundedRect(CGRect(x: 1512, y: 0, width: 3840, height: 2160))
        )
        let intermediate = WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, externalWrongInitialFrame])
        let settled = WindowLayoutMemoryService.DisplayTopology(displays: [builtIn, externalSettledFrame])

        var stability = WindowLayoutMemoryService.topologyStability(
            currentTopology: intermediate,
            previousTopology: nil,
            previousObservedAt: 0,
            now: 100,
            minStableDuration: 1.25
        )
        #expect(!stability.isStable)
        #expect(stability.observedAt == 100)

        stability = WindowLayoutMemoryService.topologyStability(
            currentTopology: settled,
            previousTopology: intermediate,
            previousObservedAt: stability.observedAt,
            now: 101,
            minStableDuration: 1.25
        )
        #expect(!stability.isStable)
        #expect(stability.observedAt == 101)

        stability = WindowLayoutMemoryService.topologyStability(
            currentTopology: settled,
            previousTopology: settled,
            previousObservedAt: stability.observedAt,
            now: 102.30,
            minStableDuration: 1.25
        )
        #expect(stability.isStable)
        #expect(stability.observedAt == 101)
    }

    private func makeSnapshot(windowId: UInt32) -> AccessibilityService.RestorableWindowSnapshot {
        AccessibilityService.RestorableWindowSnapshot(
            pid: 100,
            bundleId: "com.example.app",
            windowId: windowId,
            title: "Window \(windowId)",
            frame: CGRect(x: Int(windowId) * 10, y: 20, width: 800, height: 600),
            displayUUID: "display-a",
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
    }
}
