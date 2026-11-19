import AppKit
@testable import LiquidBar
import Testing

@Suite("Switcher prewarm capture policy")
struct SwitcherPrewarmCapturePolicyTests {
    private let largeSize = CGSize(width: 340, height: 260)

    private func makeRequest(
        windowId: CGWindowID,
        size: CGSize = CGSize(width: 340, height: 260),
        producer: WindowThumbnailService.ThumbnailProducer,
        generation: Int
    ) -> WindowThumbnailService.CaptureRequest {
        WindowThumbnailService.CaptureRequest(
            key: WindowThumbnailService.requestKey(windowId: windowId, targetSizePoints: size),
            windowId: windowId,
            targetSizePoints: size,
            screenScale: 2.0,
            producer: producer,
            generation: generation
        )
    }

    // MARK: - Prewarm signature

    @Test func prewarmSignatureIgnoresWindowOrder() {
        let a = EventLoop.switcherPrewarmSignature(
            layoutStyle: .heroCarousel,
            glassStyle: .publicClear,
            windowIds: [3, 1, 2]
        )
        let b = EventLoop.switcherPrewarmSignature(
            layoutStyle: .heroCarousel,
            glassStyle: .publicClear,
            windowIds: [1, 2, 3]
        )
        #expect(a == b)
    }

    @Test func prewarmSignatureChangesWhenWindowSetChanges() {
        let base = EventLoop.switcherPrewarmSignature(
            layoutStyle: .heroCarousel,
            glassStyle: .publicClear,
            windowIds: [1, 2, 3]
        )
        let added = EventLoop.switcherPrewarmSignature(
            layoutStyle: .heroCarousel,
            glassStyle: .publicClear,
            windowIds: [1, 2, 3, 4]
        )
        let restyled = EventLoop.switcherPrewarmSignature(
            layoutStyle: .compactShelf,
            glassStyle: .publicClear,
            windowIds: [1, 2, 3]
        )
        #expect(base != added)
        #expect(base != restyled)
    }

    // MARK: - Prewarm trigger

    @Test func prewarmRunsImmediatelyWhenWindowSetChanges() {
        #expect(EventLoop.shouldRunSwitcherPrewarm(
            windowSetChanged: true,
            activityChanged: false,
            now: 100,
            lastPrewarmAt: 99.9
        ))
    }

    @Test func prewarmActivityIsRateLimited() {
        let interval = EventLoop.switcherPrewarmActivityInterval
        #expect(!EventLoop.shouldRunSwitcherPrewarm(
            windowSetChanged: false,
            activityChanged: true,
            now: 100 + interval / 2,
            lastPrewarmAt: 100
        ))
        #expect(EventLoop.shouldRunSwitcherPrewarm(
            windowSetChanged: false,
            activityChanged: true,
            now: 100 + interval,
            lastPrewarmAt: 100
        ))
    }

    @Test func prewarmDoesNothingWhileIdle() {
        #expect(!EventLoop.shouldRunSwitcherPrewarm(
            windowSetChanged: false,
            activityChanged: false,
            now: 10_000,
            lastPrewarmAt: 0
        ))
    }

    // MARK: - Prewarm reuse age

    @MainActor
    @Test func prewarmReuseAgeRefreshesBeforeLastGoodExpiresForEveryPreset() {
        for preset in PreviewMemoryPreset.allCases {
            let service = WindowThumbnailService()
            service.applyMemoryPreset(preset)
            let retention = WindowThumbnailService.RetentionPolicy.forMemoryPreset(preset)
            #expect(service.prewarmReuseAge < retention.staleLastGoodAge)
            #expect(service.prewarmReuseAge >= WindowThumbnailService.freshCacheTTL(for: .prewarm))
        }
    }

    @MainActor
    @Test func prewarmPrefetchReusesRecentImagesAndRefreshesOldOnes() {
        let service = WindowThumbnailService()
        var dispatched: [CGWindowID] = []
        service.debugCaptureHandler = { dispatched.append($0.windowId) }
        let now = CFAbsoluteTimeGetCurrent()

        // Past the 8 s fresh TTL but inside the reuse age: reused.
        service.debugStoreLastGoodThumbnail(
            windowId: 1,
            image: NSImage(size: largeSize),
            sizePoints: largeSize,
            capturedAt: now - 20
        )
        // Older than the reuse age but still retained: refreshed.
        service.debugStoreLastGoodThumbnail(
            windowId: 2,
            image: NSImage(size: largeSize),
            sizePoints: largeSize,
            capturedAt: now - 60
        )

        for windowId: CGWindowID in [1, 2, 3] {
            service.prefetchWindowThumbnail(
                windowId: windowId,
                targetSizePoints: largeSize,
                screenScale: 2.0,
                producer: .prewarm,
                reuseImagesYoungerThan: 45
            )
        }

        #expect(Set(dispatched) == [2, 3])
    }

    @MainActor
    @Test func lastGoodImagesOfOpenWindowsOutliveAgeLimitButClosedOnesDoNot() {
        let service = WindowThumbnailService()
        let now = CFAbsoluteTimeGetCurrent()
        let old = now - 10 * WindowThumbnailService.RetentionPolicy.balanced.staleLastGoodAge
        for windowId: CGWindowID in [1, 2] {
            service.debugStoreLastGoodThumbnail(
                windowId: windowId,
                image: NSImage(size: largeSize),
                sizePoints: largeSize,
                capturedAt: old
            )
        }

        service.debugPruneToLiveWindowIds([1, 2])
        service.debugSweepRetainedThumbnails(now: now)
        #expect(service.debugLastGoodWindowIds() == [1, 2])

        service.debugPruneToLiveWindowIds([1])  // window 2 closed
        service.debugSweepRetainedThumbnails(now: now)
        #expect(service.debugLastGoodWindowIds() == [1])
    }

    // MARK: - SCShareableContent lookups

    @Test func shareableContentLookupUsesFreshCache() {
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: true,
            contentAge: 3,
            timeSinceFetchFailure: nil
        ) == .useCached)
    }

    @Test func shareableContentLookupBacksOffAfterFailure() {
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: false,
            contentAge: 60,
            timeSinceFetchFailure: 2
        ) == .failFast)
        // A window known from the last good list keeps working during the backoff.
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: true,
            contentAge: 60,
            timeSinceFetchFailure: 2
        ) == .useCached)
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: false,
            contentAge: 60,
            timeSinceFetchFailure: 30
        ) == .fetch)
    }

    @Test func shareableContentLookupDefersRefetchForWindowMissingFromJustFetchedList() {
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: false,
            contentAge: 0.25,
            timeSinceFetchFailure: nil
        ) == .fetchAfter(0.75))
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: false,
            contentAge: 5,
            timeSinceFetchFailure: nil
        ) == .fetch)
        #expect(WindowThumbnailService.shareableContentLookup(
            windowInCache: true,
            contentAge: 30,
            timeSinceFetchFailure: nil
        ) == .fetch)
    }

    // MARK: - Permission preflight caching

    @Test func screenCaptureAccessIsRecheckedOnlyAfterInterval() {
        let interval = WindowThumbnailService.screenCaptureAccessRecheckInterval
        #expect(WindowThumbnailService.shouldRecheckScreenCaptureAccess(now: 100, lastCheckedAt: nil))
        #expect(!WindowThumbnailService.shouldRecheckScreenCaptureAccess(now: 100 + interval / 2, lastCheckedAt: 100))
        #expect(WindowThumbnailService.shouldRecheckScreenCaptureAccess(now: 100 + interval, lastCheckedAt: 100))
        #expect(WindowThumbnailService.shouldRecheckScreenCaptureAccess(now: 90, lastCheckedAt: 100))
    }

    // MARK: - Cross-producer coalescing

    @Test func queuedRequestIsNotReplacedByLowerPriorityProducerWithLargerGeneration() {
        var scheduler = WindowThumbnailService.ThumbnailRequestScheduler(maxConcurrentCaptures: 1)
        // Push the switcher generation well past the interactive one.
        for _ in 0..<5 { _ = scheduler.invalidate(producer: .switcher) }

        let blocker = makeRequest(windowId: 99, producer: .interactive, generation: 0)
        _ = scheduler.enqueue(blocker)

        let hover = makeRequest(windowId: 1, producer: .interactive, generation: 0)
        _ = scheduler.enqueue(hover)
        let switcher = makeRequest(
            windowId: 1,
            producer: .switcher,
            generation: scheduler.currentGeneration(for: .switcher)
        )
        let result = scheduler.enqueue(switcher)

        #expect(result.trackedRequest == hover)
        #expect(result.replacedQueued == nil)
    }

    @Test func queuedRequestIsReplacedByHigherPriorityProducerWithSmallerGeneration() {
        var scheduler = WindowThumbnailService.ThumbnailRequestScheduler(maxConcurrentCaptures: 1)
        for _ in 0..<5 { _ = scheduler.invalidate(producer: .prewarm) }

        _ = scheduler.enqueue(makeRequest(windowId: 99, producer: .interactive, generation: 0))
        let prewarm = makeRequest(
            windowId: 1,
            producer: .prewarm,
            generation: scheduler.currentGeneration(for: .prewarm)
        )
        _ = scheduler.enqueue(prewarm)
        let switcher = makeRequest(windowId: 1, producer: .switcher, generation: 0)
        let result = scheduler.enqueue(switcher)

        #expect(result.trackedRequest == switcher)
        #expect(result.replacedQueued == prewarm)
        #expect(result.droppedQueued.isEmpty)
    }

    @MainActor
    @Test func callbackSharingInFlightCaptureSurvivesOtherProducersInvalidation() {
        let service = WindowThumbnailService()
        var dispatched: [WindowThumbnailService.CaptureRequest] = []
        service.debugCaptureHandler = { dispatched.append($0) }

        service.prefetchWindowThumbnail(
            windowId: 1,
            targetSizePoints: largeSize,
            screenScale: 2.0,
            producer: .prewarm
        )
        var delivered: [NSImage?] = []
        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .switcher) {
            delivered.append($0)
        }
        #expect(dispatched.count == 1)
        #expect(dispatched.first?.producer == .prewarm)

        _ = service.trimForMemoryPressure()  // invalidates .prewarm
        let image = NSImage(size: largeSize)
        service.debugCompleteCapture(dispatched[0], image: image)

        #expect(delivered.count == 1)
        #expect(delivered.first.flatMap { $0 } === image)
    }

    @MainActor
    @Test func freshRequestJoiningStaleInFlightCaptureIsDeliveredWithoutSecondCapture() {
        let service = WindowThumbnailService()
        var dispatched: [WindowThumbnailService.CaptureRequest] = []
        service.debugCaptureHandler = { dispatched.append($0) }

        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .switcher) { _ in }
        service.debugInvalidateRequests(for: .switcher)
        var delivered: [NSImage?] = []
        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .switcher) {
            delivered.append($0)
        }

        let image = NSImage(size: largeSize)
        service.debugCompleteCapture(dispatched[0], image: image)

        #expect(dispatched.count == 1)
        #expect(delivered.count == 1)
        #expect(delivered.first.flatMap { $0 } === image)
    }

    @MainActor
    @Test func callbackFromInvalidatedProducerIsNotDelivered() {
        let service = WindowThumbnailService()
        var dispatched: [WindowThumbnailService.CaptureRequest] = []
        service.debugCaptureHandler = { dispatched.append($0) }

        var delivered = 0
        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .switcher) { _ in
            delivered += 1
        }
        service.debugInvalidateRequests(for: .switcher)
        service.debugCompleteCapture(dispatched[0], image: NSImage(size: largeSize))

        #expect(delivered == 0)
    }

    @MainActor
    @Test func waiterOnQueuedRequestIsRequeuedWhenOwningProducerIsInvalidated() {
        let service = WindowThumbnailService(
            scheduler: .init(maxConcurrentCaptures: 1, maxQueuedRequests: 8)
        )
        var dispatched: [WindowThumbnailService.CaptureRequest] = []
        service.debugCaptureHandler = { dispatched.append($0) }

        // Occupy the only capture slot so the next requests queue.
        service.debugScheduleCapture(windowId: 99, targetSizePoints: largeSize, producer: .interactive) { _ in }
        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .switcher) { _ in }
        var groupDelivered: [NSImage?] = []
        // Same priority as the switcher, so it attaches to the queued switcher request.
        service.debugScheduleCapture(windowId: 1, targetSizePoints: largeSize, producer: .groupPreview) {
            groupDelivered.append($0)
        }

        service.debugInvalidateRequests(for: .switcher)  // e.g. Cmd-Tab released
        #expect(service.debugQueuedRequests().map(\.producer) == [.groupPreview])

        service.debugCompleteCapture(dispatched[0], image: nil)  // frees the slot
        #expect(dispatched.count == 2)
        #expect(dispatched[1].producer == .groupPreview)

        let image = NSImage(size: largeSize)
        service.debugCompleteCapture(dispatched[1], image: image)
        #expect(groupDelivered.count == 1)
        #expect(groupDelivered.first.flatMap { $0 } === image)
    }
}
