import AppKit
import CWindowList
@preconcurrency import ScreenCaptureKit

@MainActor
final class WindowThumbnailService {
    enum ThumbnailProducer: String, CaseIterable, Sendable {
        case interactive
        case switcher
        case groupPreview
        case overflowShelf
        case prewarm
    }

    enum ThumbnailTier: Int, CaseIterable, Comparable, Sendable {
        case tiny
        case standard
        case large

        static func < (lhs: ThumbnailTier, rhs: ThumbnailTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        static func forTargetSize(_ targetSizePoints: CGSize) -> ThumbnailTier {
            let maxDimension = max(targetSizePoints.width, targetSizePoints.height)
            switch maxDimension {
            case ..<120:
                return .tiny
            case ..<220:
                return .standard
            default:
                return .large
            }
        }
    }

    struct ThumbnailRequestKey: Hashable, Sendable {
        let windowId: CGWindowID
        let tier: ThumbnailTier
    }

    private struct CacheEntry {
        let image: NSImage
        let capturedAt: CFAbsoluteTime
        let sizePoints: CGSize
        let byteCost: Int
    }

    struct RetentionPolicy: Equatable, Sendable {
        let maxEntriesPerTier: [ThumbnailTier: Int]
        let maxBytesPerTier: [ThumbnailTier: Int]
        let maxLastGoodEntries: Int
        let maxLastGoodBytes: Int
        let staleCacheAge: CFAbsoluteTime
        let staleLastGoodAge: CFAbsoluteTime

        static let balanced = RetentionPolicy(
            maxEntriesPerTier: [
                .tiny: 48,
                .standard: 40,
                .large: 24,
            ],
            maxBytesPerTier: [
                .tiny: 18 * 1_024 * 1_024,
                .standard: 28 * 1_024 * 1_024,
                .large: 48 * 1_024 * 1_024,
            ],
            maxLastGoodEntries: 32,
            maxLastGoodBytes: 64 * 1_024 * 1_024,
            staleCacheAge: 20.0,
            staleLastGoodAge: 90.0
        )

        static let `default` = balanced

        static func forMemoryPreset(_ preset: PreviewMemoryPreset) -> RetentionPolicy {
            switch preset {
            case .low:
                return RetentionPolicy(
                    maxEntriesPerTier: [
                        .tiny: 24,
                        .standard: 16,
                        .large: 8,
                    ],
                    maxBytesPerTier: [
                        .tiny: 8 * 1_024 * 1_024,
                        .standard: 12 * 1_024 * 1_024,
                        .large: 18 * 1_024 * 1_024,
                    ],
                    maxLastGoodEntries: 12,
                    maxLastGoodBytes: 18 * 1_024 * 1_024,
                    staleCacheAge: 12.0,
                    staleLastGoodAge: 30.0
                )
            case .balanced:
                return .balanced
            case .highQuality:
                return RetentionPolicy(
                    maxEntriesPerTier: [
                        .tiny: 64,
                        .standard: 56,
                        .large: 36,
                    ],
                    maxBytesPerTier: [
                        .tiny: 24 * 1_024 * 1_024,
                        .standard: 40 * 1_024 * 1_024,
                        .large: 72 * 1_024 * 1_024,
                    ],
                    maxLastGoodEntries: 48,
                    maxLastGoodBytes: 96 * 1_024 * 1_024,
                    staleCacheAge: 30.0,
                    staleLastGoodAge: 120.0
                )
            }
        }
    }

    struct MemorySummary: Equatable, Sendable {
        let cacheEntries: Int
        let cacheBytes: Int
        let lastGoodEntries: Int
        let lastGoodBytes: Int
        let queuedRequests: Int
        let inFlightRequests: Int
    }

    struct CaptureRequestIdentity: Hashable, Sendable {
        let key: ThumbnailRequestKey
        let producer: ThumbnailProducer
        let generation: Int
    }

    struct CaptureRequest: Equatable, Sendable {
        let key: ThumbnailRequestKey
        let windowId: CGWindowID
        let targetSizePoints: CGSize
        let screenScale: CGFloat
        let producer: ThumbnailProducer
        let generation: Int

        var identity: CaptureRequestIdentity {
            CaptureRequestIdentity(key: key, producer: producer, generation: generation)
        }
    }

    struct ThumbnailRequestScheduler {
        struct EnqueueResult {
            let trackedRequest: CaptureRequest?
            let dispatch: [CaptureRequest]
            let droppedQueued: [CaptureRequest]
            /// A queued request that `trackedRequest` superseded for the same key.
            /// Its waiters still want this image, so callers move them rather than drop them.
            var replacedQueued: CaptureRequest? = nil
        }

        struct InvalidationResult {
            let droppedQueued: [CaptureRequest]
        }

        private struct RankedRequest {
            let request: CaptureRequest
            let order: UInt64
        }

        private(set) var maxConcurrentCaptures: Int
        private(set) var maxQueuedRequests: Int
        private var nextOrder: UInt64 = 0
        private var activeGenerationByProducer: [ThumbnailProducer: Int]
        private var inFlightByKey: [ThumbnailRequestKey: RankedRequest] = [:]
        private var queuedByKey: [ThumbnailRequestKey: RankedRequest] = [:]

        init(maxConcurrentCaptures: Int = 2, maxQueuedRequests: Int = 24) {
            self.maxConcurrentCaptures = max(1, maxConcurrentCaptures)
            self.maxQueuedRequests = max(0, maxQueuedRequests)
            self.activeGenerationByProducer = Dictionary(
                uniqueKeysWithValues: ThumbnailProducer.allCases.map { ($0, 0) }
            )
        }

        func currentGeneration(for producer: ThumbnailProducer) -> Int {
            activeGenerationByProducer[producer, default: 0]
        }

        func isCurrent(_ request: CaptureRequest) -> Bool {
            request.generation == currentGeneration(for: request.producer)
        }

        var queuedRequestCount: Int {
            queuedByKey.count
        }

        var inFlightRequestCount: Int {
            inFlightByKey.count
        }

        mutating func invalidate(producer: ThumbnailProducer) -> InvalidationResult {
            activeGenerationByProducer[producer, default: 0] += 1

            let droppedQueued = queuedByKey.values
                .map(\.request)
                .filter { $0.producer == producer }

            for request in droppedQueued {
                queuedByKey.removeValue(forKey: request.key)
            }

            return InvalidationResult(droppedQueued: droppedQueued)
        }

        mutating func pruneToLiveWindowIds(_ liveWindowIds: Set<CGWindowID>) -> InvalidationResult {
            let droppedQueued = queuedByKey.values
                .map(\.request)
                .filter { !liveWindowIds.contains($0.windowId) }

            for request in droppedQueued {
                queuedByKey.removeValue(forKey: request.key)
            }

            return InvalidationResult(droppedQueued: droppedQueued)
        }

        mutating func enqueue(_ request: CaptureRequest) -> EnqueueResult {
            guard isCurrent(request) else {
                return EnqueueResult(trackedRequest: nil, dispatch: [], droppedQueued: [])
            }

            // Always join an in-flight capture for the same key, even one whose own
            // producer has since been invalidated: waiters are delivered by their own
            // generation, and its fresh image serves them. Queuing behind it would
            // capture the same window twice.
            if let existingInFlight = inFlightByKey[request.key]?.request {
                return EnqueueResult(trackedRequest: existingInFlight, dispatch: [], droppedQueued: [])
            }

            if let existingQueued = queuedByKey[request.key]?.request {
                if existingQueued.identity == request.identity {
                    return EnqueueResult(trackedRequest: existingQueued, dispatch: [], droppedQueued: [])
                }
                if shouldReplace(existingQueued, with: request) {
                    queuedByKey[request.key] = ranked(request)
                    return EnqueueResult(
                        trackedRequest: request,
                        dispatch: [],
                        droppedQueued: [],
                        replacedQueued: existingQueued
                    )
                }
                return EnqueueResult(trackedRequest: existingQueued, dispatch: [], droppedQueued: [])
            }

            if inFlightByKey.count < maxConcurrentCaptures {
                inFlightByKey[request.key] = ranked(request)
                return EnqueueResult(trackedRequest: request, dispatch: [request], droppedQueued: [])
            }

            return enqueueQueued(request)
        }

        mutating func finish(_ key: ThumbnailRequestKey) -> [CaptureRequest] {
            _ = inFlightByKey.removeValue(forKey: key)
            return promoteQueuedRequests()
        }

        #if DEBUG
        mutating func debugInsertInFlight(_ request: CaptureRequest) {
            inFlightByKey[request.key] = ranked(request)
        }

        func debugQueuedRequests() -> [CaptureRequest] {
            queuedByKey.values
                .sorted { lhs, rhs in
                    compare(lhs, rhs)
                }
                .map(\.request)
        }

        func debugInFlightRequests() -> [CaptureRequest] {
            inFlightByKey.values
                .sorted { lhs, rhs in
                    compare(lhs, rhs)
                }
                .map(\.request)
        }
        #endif

        private mutating func enqueueQueued(_ request: CaptureRequest) -> EnqueueResult {
            queuedByKey[request.key] = ranked(request)
            let droppedQueued = compactQueuedRequestsIfNeeded()
            let trackedRequest = queuedByKey[request.key]?.request
            return EnqueueResult(
                trackedRequest: trackedRequest,
                dispatch: [],
                droppedQueued: droppedQueued
            )
        }

        private mutating func promoteQueuedRequests() -> [CaptureRequest] {
            var dispatch: [CaptureRequest] = []

            while inFlightByKey.count < maxConcurrentCaptures {
                guard let nextKey = nextQueuedKeyForDispatch(),
                      let rankedRequest = queuedByKey.removeValue(forKey: nextKey) else {
                    break
                }

                if !isCurrent(rankedRequest.request) {
                    continue
                }

                inFlightByKey[nextKey] = rankedRequest
                dispatch.append(rankedRequest.request)
            }

            return dispatch
        }

        private mutating func compactQueuedRequestsIfNeeded() -> [CaptureRequest] {
            guard maxQueuedRequests >= 0 else { return [] }

            var dropped: [CaptureRequest] = []
            while queuedByKey.count > maxQueuedRequests {
                guard let key = worstDroppableQueuedKey(),
                      let removed = queuedByKey.removeValue(forKey: key) else {
                    break
                }
                dropped.append(removed.request)
            }
            return dropped
        }

        private func nextQueuedKeyForDispatch() -> ThumbnailRequestKey? {
            queuedByKey.values.min(by: compare)?.request.key
        }

        private func worstDroppableQueuedKey() -> ThumbnailRequestKey? {
            queuedByKey.values.min { lhs, rhs in
                let lhsPriority = Self.priority(for: lhs.request.producer)
                let rhsPriority = Self.priority(for: rhs.request.producer)
                if lhsPriority != rhsPriority { return lhsPriority > rhsPriority }
                if lhs.order != rhs.order { return lhs.order < rhs.order }
                return lhs.request.windowId < rhs.request.windowId
            }?.request.key
        }

        private func compare(_ lhs: RankedRequest, _ rhs: RankedRequest) -> Bool {
            let lhsPriority = Self.priority(for: lhs.request.producer)
            let rhsPriority = Self.priority(for: rhs.request.producer)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            if lhs.order != rhs.order {
                return lhs.order < rhs.order
            }
            return lhs.request.windowId < rhs.request.windowId
        }

        func shouldReplace(_ existing: CaptureRequest, with incoming: CaptureRequest) -> Bool {
            // Generations are counted per producer, so they are only comparable
            // within one producer.
            if incoming.producer == existing.producer {
                return incoming.generation > existing.generation
            }
            if !isCurrent(existing) {
                return true
            }
            return Self.priority(for: incoming.producer) < Self.priority(for: existing.producer)
        }

        static func priority(for producer: ThumbnailProducer) -> Int {
            switch producer {
            case .interactive:
                return 0
            case .switcher, .groupPreview, .overflowShelf:
                return 1
            case .prewarm:
                return 2
            }
        }

        private mutating func ranked(_ request: CaptureRequest) -> RankedRequest {
            defer { nextOrder += 1 }
            return RankedRequest(request: request, order: nextOrder)
        }
    }

    // Capture results are noisy if the user hasn't granted Screen Recording. Avoid log spam.
    private var didLogScreenRecordingMissing: Bool = false
    private var didRequestScreenRecordingAccess: Bool = false
    // Each preflight is a TCC query. Captures arrive in bursts, so reuse a recent answer.
    private var screenCaptureAccessCheckedAt: CFAbsoluteTime?
    private var cachedScreenCaptureAccess: Bool = false
    nonisolated static let screenCaptureAccessRecheckInterval: CFAbsoluteTime = 5.0

    // Cache window IDs -> SCWindow. Refresh periodically.
    private var cachedContentAt: CFAbsoluteTime = 0
    private var cachedFetchStartedAt: CFTimeInterval?
    private var cachedWindowsById: [CGWindowID: SCWindow] = [:]
    private var isRefreshingContent: Bool = false
    // Listing every window can take over a second on a busy Mac. Most previews are of
    // windows on screen, and a list of only those takes a fraction of the time.
    private var onScreenWindowsById: [CGWindowID: SCWindow] = [:]
    private var onScreenContentAt: CFAbsoluteTime = 0
    private var isRefreshingOnScreenContent = false
    private var pendingOnScreenCallbacks: [(windowId: CGWindowID, queuedAt: CFTimeInterval, callback: (SCWindow?) -> Void)] = []
    private var contentFetchFailedAt: CFAbsoluteTime?
    private var isContentFetchScheduled: Bool = false
    /// Window IDs from the most recent live-window prune.
    private var knownLiveWindowIds: Set<CGWindowID> = []
    private var needsLivePrune = false
    /// A switcher opened mid-prewarm can show the result without initiating
    /// or promoting capture work while the shortcut is held.
    var onPrewarmImage: ((CGWindowID, NSImage) -> Void)?
    private var pendingContentCallbacks: [(windowId: CGWindowID, callback: (SCWindow?) -> Void)] = []

    /// A waiter on a capture. Requests from different producers can share one capture,
    /// so each waiter keeps its own producer/generation and is delivered only while
    /// that producer has not been invalidated.
    struct PendingCallback {
        let producer: ThumbnailProducer
        let generation: Int
        let deliver: (NSImage?) -> Void
    }

    private var imageCacheByKey: [ThumbnailRequestKey: CacheEntry] = [:]
    private var callbacksByIdentity: [CaptureRequestIdentity: [PendingCallback]] = [:]
    private var scheduler = ThumbnailRequestScheduler()
    /// Last known-good image for a window, kept longer than the short TTL cache.
    /// Used to show previews for hidden/minimized windows when live capture fails.
    private var lastGoodImageByKey: [ThumbnailRequestKey: CacheEntry] = [:]
    private var requestQueuedAtByIdentity: [CaptureRequestIdentity: CFTimeInterval] = [:]
    private var retentionPolicy: RetentionPolicy
    private var lastMaintenanceAt: CFAbsoluteTime = 0

    private let staleServeTTL: CFAbsoluteTime = 8.0
    private let contentCacheTTL: CFAbsoluteTime = 12.0

    init(
        retentionPolicy: RetentionPolicy = .default,
        scheduler: ThumbnailRequestScheduler = ThumbnailRequestScheduler()
    ) {
        self.retentionPolicy = retentionPolicy
        self.scheduler = scheduler
    }

    @inline(__always)
    private func isEntry(
        _ entry: CacheEntry,
        sufficientFor targetSizePoints: CGSize
    ) -> Bool {
        entry.sizePoints.width >= targetSizePoints.width * 0.85
            && entry.sizePoints.height >= targetSizePoints.height * 0.85
    }

    /// Capture a static thumbnail of a given window. Returns `nil` if capture isn't permitted or the window can't be found.
    ///
    /// - Important: Requires Screen Recording permission for most third-party apps. Keep this behind a user setting.
    func captureWindowThumbnail(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        screenScale: CGFloat,
        producer: ThumbnailProducer = .interactive,
        preferCachedImage: Bool = false,
        completion: @escaping (NSImage?) -> Void
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        performMaintenance(now: now)
        let requestKey = Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints)
        let request = CaptureRequest(
            key: requestKey,
            windowId: windowId,
            targetSizePoints: targetSizePoints,
            screenScale: screenScale,
            producer: producer,
            generation: scheduler.currentGeneration(for: producer)
        )

        if preferCachedImage {
            if let entry = lookup(imageCacheByKey, windowId: windowId, targetSizePoints: targetSizePoints) {
                recordThumbnailCacheEvent(request: request, outcome: "cache_preferred", entry: entry)
                completion(entry.image)
                return
            }
            if let entry = lookup(lastGoodImageByKey, windowId: windowId, targetSizePoints: targetSizePoints) {
                recordThumbnailLastGoodEvent(request: request, outcome: "last_good_preferred", entry: entry)
                completion(entry.image)
                return
            }
        }

        if let entry = lookup(imageCacheByKey, windowId: windowId, targetSizePoints: targetSizePoints) {
            let age = now - entry.capturedAt
            if age < Self.freshCacheTTL(for: producer) {
                recordThumbnailCacheEvent(request: request, outcome: "cache_fresh", entry: entry)
                completion(entry.image)
                return
            }
            let outcome = age < staleServeTTL ? "cache_stale_served" : "cache_retained_fallback"
            recordThumbnailCacheEvent(request: request, outcome: outcome, entry: entry)
            completion(entry.image)
            scheduleCapture(request, completion: completion)
            return
        }

        if let entry = lookup(lastGoodImageByKey, windowId: windowId, targetSizePoints: targetSizePoints) {
            recordThumbnailLastGoodEvent(request: request, outcome: "last_good_stale_served", entry: entry)
            completion(entry.image)
            scheduleCapture(request, completion: completion)
            return
        }

        scheduleCapture(request, completion: completion)
    }

    /// Returns best currently cached thumbnail without triggering capture.
    /// Presentation only. A soft first frame must never suppress a full-size
    /// capture or count as a hit when scheduling prewarm.
    func firstFrame(windowId: CGWindowID, targetSizePoints: CGSize) -> NSImage? {
        if let ready = cachedThumbnail(windowId: windowId, targetSizePoints: targetSizePoints) {
            return ready
        }
        return lookup(imageCacheByKey, windowId: windowId)?.image
            ?? lookup(lastGoodImageByKey, windowId: windowId)?.image
    }

    /// Prefers short-term cache, then (optionally) last-known-good image.
    func cachedThumbnail(
        windowId: CGWindowID,
        maxAge: CFAbsoluteTime? = nil,
        includeLastGood: Bool = true
    ) -> NSImage? {
        let now = CFAbsoluteTimeGetCurrent()
        performMaintenance(now: now)
        if let entry = lookup(imageCacheByKey, windowId: windowId) {
            if let maxAge {
                if (now - entry.capturedAt) <= maxAge {
                    return entry.image
                }
            } else {
                return entry.image
            }
        }
        if includeLastGood {
            return lookup(lastGoodImageByKey, windowId: windowId)?.image
        }
        return nil
    }

    /// Returns the best cached thumbnail that is sufficient for the requested target size.
    /// Larger cached tiers may satisfy smaller requests, but undersized tiers do not satisfy larger requests.
    func cachedThumbnail(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        maxAge: CFAbsoluteTime? = nil,
        includeLastGood: Bool = true
    ) -> NSImage? {
        let now = CFAbsoluteTimeGetCurrent()
        performMaintenance(now: now)
        if let entry = lookup(imageCacheByKey, windowId: windowId, targetSizePoints: targetSizePoints) {
            if let maxAge {
                if (now - entry.capturedAt) <= maxAge {
                    return entry.image
                }
            } else {
                return entry.image
            }
        }
        if includeLastGood {
            return lookup(lastGoodImageByKey, windowId: windowId, targetSizePoints: targetSizePoints)?.image
        }
        return nil
    }

    /// Speculation must never queue behind actual requests or initiate a prompt.
    func prepareIfMissing(windowId: CGWindowID, size: CGSize, scale: CGFloat) -> Bool {
        guard scheduler.inFlightRequestCount == 0, scheduler.queuedRequestCount == 0,
              knownLiveWindowIds.contains(windowId), cachedThumbnail(windowId: windowId) == nil,
              hasScreenCaptureAccess(now: CFAbsoluteTimeGetCurrent()) else { return false }
        prefetchWindowThumbnail(windowId: windowId, targetSizePoints: size, screenScale: scale)
        return true
    }

    enum FillResult { case started, notNeeded, busy, full }

    /// Captures a window that has no image at all. Never displaces a retained image,
    /// waits behind other captures, or asks for permission.
    func fillIfEmpty(windowId: CGWindowID, size: CGSize, scale: CGFloat) -> FillResult {
        guard scheduler.inFlightRequestCount == 0, scheduler.queuedRequestCount == 0 else { return .busy }
        guard hasScreenCaptureAccess(now: CFAbsoluteTimeGetCurrent()) else { return .full }
        guard knownLiveWindowIds.contains(windowId), cachedThumbnail(windowId: windowId) == nil else { return .notNeeded }
        let bytes = lastGoodImageByKey.values.reduce(0) { $0 + $1.byteCost }
        guard lastGoodImageByKey.count < retentionPolicy.maxLastGoodEntries,
              bytes + Self.approximateByteCost(sizePoints: size, screenScale: scale) <= retentionPolicy.maxLastGoodBytes
        else { return .full }
        prefetchWindowThumbnail(windowId: windowId, targetSizePoints: size, screenScale: scale)
        return .started
    }

    /// Starts capture warmup for a window without requiring a consumer callback yet.
    /// If another request arrives while capture is in-flight, it is coalesced.
    func prefetchWindowThumbnail(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        screenScale: CGFloat,
        producer: ThumbnailProducer = .prewarm,
        preferCachedImage: Bool = false,
        reuseImagesYoungerThan reuseAge: CFAbsoluteTime? = nil
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        performMaintenance(now: now)
        let requestKey = Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints)
        let request = CaptureRequest(
            key: requestKey,
            windowId: windowId,
            targetSizePoints: targetSizePoints,
            screenScale: screenScale,
            producer: producer,
            generation: scheduler.currentGeneration(for: producer)
        )

        if preferCachedImage,
           lookup(imageCacheByKey, windowId: windowId, targetSizePoints: targetSizePoints) != nil ||
           lookup(lastGoodImageByKey, windowId: windowId, targetSizePoints: targetSizePoints) != nil {
            return
        }

        let reuseWindow = max(Self.freshCacheTTL(for: producer), reuseAge ?? 0)
        if let entry = lookup(imageCacheByKey, windowId: windowId, targetSizePoints: targetSizePoints),
           (now - entry.capturedAt) < reuseWindow {
            return
        }
        if reuseAge != nil,
           let entry = lookup(lastGoodImageByKey, windowId: windowId, targetSizePoints: targetSizePoints),
           (now - entry.capturedAt) < reuseWindow {
            return
        }

        scheduleCapture(request)
    }

    /// How old a retained image may be before switcher prewarm re-captures it. Half the
    /// last-good retention, capped at 45 s, so images are refreshed before they expire.
    var prewarmReuseAge: CFAbsoluteTime {
        min(45.0, retentionPolicy.staleLastGoodAge * 0.5)
    }

    func invalidateRequests(for producer: ThumbnailProducer) {
        let result = scheduler.invalidate(producer: producer)
        requeueLiveWaiters(of: result.droppedQueued)
    }

    /// Invalidating one producer drops its queued requests, but waiters from other,
    /// still-current producers may have attached to them. Re-queue those under a
    /// request owned by the most important remaining producer instead of dropping them.
    private func requeueLiveWaiters(of droppedRequests: [CaptureRequest]) {
        for dropped in droppedRequests {
            let waiters = callbacksByIdentity.removeValue(forKey: dropped.identity) ?? []
            let queuedAt = requestQueuedAtByIdentity.removeValue(forKey: dropped.identity)
            let live = waiters.filter {
                $0.generation == scheduler.currentGeneration(for: $0.producer)
            }
            guard let lead = live.min(by: {
                ThumbnailRequestScheduler.priority(for: $0.producer) <
                    ThumbnailRequestScheduler.priority(for: $1.producer)
            }) else { continue }

            let replacement = CaptureRequest(
                key: dropped.key,
                windowId: dropped.windowId,
                targetSizePoints: dropped.targetSizePoints,
                screenScale: dropped.screenScale,
                producer: lead.producer,
                generation: lead.generation
            )
            let result = scheduler.enqueue(replacement)
            guard let tracked = result.trackedRequest else { continue }
            if let replaced = result.replacedQueued {
                transferWaiters(from: replaced.identity, to: tracked.identity)
            }
            callbacksByIdentity[tracked.identity, default: []].append(contentsOf: live)
            if requestQueuedAtByIdentity[tracked.identity] == nil {
                requestQueuedAtByIdentity[tracked.identity] = queuedAt ?? CACurrentMediaTime()
            }
            dropCallbacks(for: result.droppedQueued)
            dispatchCaptures(result.dispatch)
        }
    }

    func pruneToLiveWindowIds(_ liveWindowIds: Set<CGWindowID>) {
        guard needsLivePrune || liveWindowIds != knownLiveWindowIds else { return }
        needsLivePrune = false
        knownLiveWindowIds = liveWindowIds
        imageCacheByKey = imageCacheByKey.filter { liveWindowIds.contains($0.key.windowId) }
        lastGoodImageByKey = lastGoodImageByKey.filter { liveWindowIds.contains($0.key.windowId) }
        cachedWindowsById = cachedWindowsById.filter { liveWindowIds.contains($0.key) }
        onScreenWindowsById = onScreenWindowsById.filter { liveWindowIds.contains($0.key) }
        let result = scheduler.pruneToLiveWindowIds(liveWindowIds)
        dropCallbacks(for: result.droppedQueued)
        callbacksByIdentity = callbacksByIdentity.filter { liveWindowIds.contains($0.key.key.windowId) }
        requestQueuedAtByIdentity = requestQueuedAtByIdentity.filter { liveWindowIds.contains($0.key.key.windowId) }
    }

    func sweepRetainedThumbnails(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        sweepStaleEntries(now: now)
        enforceRetentionBudgets()
    }

    /// Piggyback on the existing memory check, even when no one requests previews.
    func releaseIdleResources(now: CFAbsoluteTime) {
        if now - cachedContentAt >= contentCacheTTL {
            cachedWindowsById.removeAll(keepingCapacity: false)
        }
        if now - onScreenContentAt >= contentCacheTTL {
            onScreenWindowsById.removeAll(keepingCapacity: false)
        }
        sweepStaleEntries(now: now)
        // Retain a live fallback, but not an expired smaller version when a
        // newer image can serve every request the older one could satisfy.
        for (key, old) in lastGoodImageByKey where key.tier != .large
            && now - old.capturedAt > retentionPolicy.staleCacheAge {
            for tier in ThumbnailTier.allCases where tier > key.tier {
                let larger = ThumbnailRequestKey(windowId: key.windowId, tier: tier)
                guard let replacement = lastGoodImageByKey[larger],
                      replacement.capturedAt >= old.capturedAt,
                      replacement.sizePoints.width >= old.sizePoints.width,
                      replacement.sizePoints.height >= old.sizePoints.height else { continue }
                lastGoodImageByKey.removeValue(forKey: key)
                break
            }
        }
    }

    func applyMemoryPreset(_ preset: PreviewMemoryPreset) {
        let next = RetentionPolicy.forMemoryPreset(preset)
        guard retentionPolicy != next else { return }
        retentionPolicy = next
        sweepRetainedThumbnails()
    }

    func trimForMemoryPressure() -> MemorySummary {
        cachedWindowsById.removeAll(keepingCapacity: false)
        onScreenWindowsById.removeAll(keepingCapacity: false)
        let result = scheduler.invalidate(producer: .prewarm)
        requeueLiveWaiters(of: result.droppedQueued)
        imageCacheByKey = imageCacheByKey.filter { $0.key.tier != .large }
        lastGoodImageByKey.removeAll(keepingCapacity: false)
        enforceRetentionBudgets()
        return memorySummary()
    }

    func memorySummary() -> MemorySummary {
        MemorySummary(
            cacheEntries: imageCacheByKey.count,
            cacheBytes: imageCacheByKey.values.reduce(0) { $0 + $1.byteCost },
            lastGoodEntries: lastGoodImageByKey.count,
            lastGoodBytes: lastGoodImageByKey.values.reduce(0) { $0 + $1.byteCost },
            queuedRequests: scheduler.queuedRequestCount,
            inFlightRequests: scheduler.inFlightRequestCount
        )
    }

    private func scheduleCapture(
        _ request: CaptureRequest,
        completion: ((NSImage?) -> Void)? = nil
    ) {
        // A request can arrive between inventory polls, even for an ID absent
        // from both snapshots. The next prune must still retire that work.
        if !knownLiveWindowIds.contains(request.windowId) { needsLivePrune = true }
        let result = scheduler.enqueue(request)
        let now = CACurrentMediaTime()
        if let trackedRequest = result.trackedRequest {
            if let replaced = result.replacedQueued {
                transferWaiters(from: replaced.identity, to: trackedRequest.identity)
            }
            if let completion {
                callbacksByIdentity[trackedRequest.identity, default: []].append(
                    PendingCallback(
                        producer: request.producer,
                        generation: request.generation,
                        deliver: completion
                    )
                )
            }
            if requestQueuedAtByIdentity[trackedRequest.identity] == nil {
                requestQueuedAtByIdentity[trackedRequest.identity] = now
            }
        }
        dropCallbacks(for: result.droppedQueued)
        dispatchCaptures(result.dispatch)
    }

    private func transferWaiters(from old: CaptureRequestIdentity, to new: CaptureRequestIdentity) {
        guard old != new else { return }
        if let moved = callbacksByIdentity.removeValue(forKey: old) {
            callbacksByIdentity[new, default: []].append(contentsOf: moved)
        }
        if let queuedAt = requestQueuedAtByIdentity.removeValue(forKey: old) {
            requestQueuedAtByIdentity[new] = min(queuedAt, requestQueuedAtByIdentity[new] ?? queuedAt)
        }
    }

    private func dispatchCaptures(_ requests: [CaptureRequest]) {
        for request in requests {
            #if DEBUG
            if let debugCaptureHandler {
                debugCaptureHandler(request)
                continue
            }
            #endif
            performCapture(request)
        }
    }

    private func dropCallbacks(for requests: [CaptureRequest]) {
        for request in requests {
            callbacksByIdentity.removeValue(forKey: request.identity)
            requestQueuedAtByIdentity.removeValue(forKey: request.identity)
        }
    }

    private func performCapture(_ request: CaptureRequest) {
        let captureStart = CACurrentMediaTime()
        let queuedAt = requestQueuedAtByIdentity[request.identity] ?? captureStart
        // Note: macOS typically does not list an app in Screen Recording privacy settings
        // until it has attempted to request access. We only reach here when a thumbnail
        // consumer (hover previews or the switcher) asked for an image.
        let screenRecordingMissingAtStart = !hasScreenCaptureAccess(now: CFAbsoluteTimeGetCurrent())
        if screenRecordingMissingAtStart {
            if !didLogScreenRecordingMissing {
                Log.event.warning("Screen Recording permission missing; window previews will be blank until enabled in System Settings -> Privacy & Security -> Screen Recording.")
                didLogScreenRecordingMissing = true
            }

            let env = ProcessInfo.processInfo.environment
            // After the one-time prompt, further attempts cannot succeed until access is
            // granted; skip them instead of paying for ScreenCaptureKit work each time.
            guard Self.shouldAttemptScreenCapturePermissionFlow(environment: env),
                  !didRequestScreenRecordingAccess else {
                recordThumbnailCaptureEvent(
                    request: request,
                    outcome: "screen_recording_missing",
                    queuedAt: queuedAt,
                    captureStart: captureStart,
                    image: nil,
                    success: false
                )
                completeCapture(request: request, image: nil)
                return
            }

            // Trigger the system prompt once per launch and continue into ScreenCaptureKit.
            // SCShareableContent can also cause macOS to list the app for approval.
            if !didRequestScreenRecordingAccess {
                didRequestScreenRecordingAccess = true
                Task { @MainActor in
                    _ = CGRequestScreenCaptureAccess()
                }
            }
        }

        resolveSCWindow(windowId: request.windowId, queuedAt: queuedAt) { [weak self] scWindow in
            guard let self else { return }
            guard self.requestQueuedAtByIdentity[request.identity] == queuedAt else {
                self.finishRetiredCapture(request)
                return
            }
            guard let scWindow else {
                self.recordThumbnailCaptureEvent(
                    request: request,
                    outcome: screenRecordingMissingAtStart ? "screen_recording_missing" : "window_missing",
                    queuedAt: queuedAt,
                    captureStart: captureStart,
                    image: nil,
                    success: false
                )
                self.completeCapture(request: request, image: nil)
                return
            }

            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let cfg = Self.screenshotConfiguration(for: self.refreshRequest(request), contentSize: filter.contentRect.size)
            SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: cfg) { [weak self] output, error in
                let cgImage = output?.sdrImage
                Task { @MainActor in
                    guard let self else { return }
                    // Pruning removes the submission timestamp. An old pixel buffer must
                    // not repopulate a closed window's cache, even if its ID reappears.
                    guard self.requestQueuedAtByIdentity[request.identity] == queuedAt else {
                        self.finishRetiredCapture(request)
                        return
                    }
                    if let error {
                        Log.event.debug("Preview capture failed for window \(request.windowId): \(String(describing: error))")
                    }

                    guard let cgImage else {
                        let fallback = self.lookup(self.lastGoodImageByKey,
                            windowId: request.windowId,
                            targetSizePoints: request.targetSizePoints
                        )?.image
                        self.recordThumbnailCaptureEvent(
                            request: request,
                            outcome: fallback == nil ? "capture_failed" : "last_good_fallback",
                            queuedAt: queuedAt,
                            captureStart: captureStart,
                            image: fallback,
                            success: fallback != nil
                        )
                        self.completeCapture(
                            request: request,
                            image: fallback
                        )
                        return
                    }

                    let capturedAt = CFAbsoluteTimeGetCurrent()
                    let sizePoints = CGSize(
                        width: CGFloat(cgImage.width) / request.screenScale,
                        height: CGFloat(cgImage.height) / request.screenScale
                    )
                    let nsImage = NSImage(cgImage: cgImage, size: sizePoints)
                    let entry = CacheEntry(
                        image: nsImage,
                        capturedAt: capturedAt,
                        sizePoints: sizePoints,
                        byteCost: cgImage.bytesPerRow * cgImage.height
                    )
                    self.imageCacheByKey[request.key] = entry
                    if Self.shouldStoreLastGood(for: request.producer) {
                        self.lastGoodImageByKey[request.key] = entry
                    }
                    self.enforceTierBudget(for: request.key.tier)
                    self.enforceLastGoodBudget()
                    self.recordThumbnailCaptureEvent(
                        request: request,
                        outcome: "captured",
                        queuedAt: queuedAt,
                        captureStart: captureStart,
                        image: nsImage,
                        success: true
                    )
                    self.completeCapture(request: request, image: nsImage)
                }
            }
        }
    }

    // Hover and carousel can collide in the same tier. Refresh a recent
    // larger frame in place rather than retaining a second pixel buffer.
    func refreshRequest(_ request: CaptureRequest) -> CaptureRequest {
        guard request.producer != .prewarm && request.producer != .switcher,
              let prior = imageCacheByKey[request.key] ?? lastGoodImageByKey[request.key],
              CFAbsoluteTimeGetCurrent() - prior.capturedAt < prewarmReuseAge else { return request }
        let a = prior.sizePoints
        let b = request.targetSizePoints
        guard a.width >= b.width, a.height >= b.height, a != b,
              b.width > 0, b.height > 0,
              abs(a.width * b.height / (b.width * a.height) - 1) < 0.04,
              a.width * a.height <= 2.5 * b.width * b.height,
              Self.approximateByteCost(sizePoints: a, screenScale: request.screenScale) <= prior.byteCost else { return request }
        return CaptureRequest(key: request.key, windowId: request.windowId, targetSizePoints: a,
                              screenScale: request.screenScale, producer: request.producer, generation: request.generation)
    }

    private func hasScreenCaptureAccess(now: CFAbsoluteTime) -> Bool {
        if Self.shouldRecheckScreenCaptureAccess(now: now, lastCheckedAt: screenCaptureAccessCheckedAt) {
            cachedScreenCaptureAccess = CGPreflightScreenCaptureAccess()
            screenCaptureAccessCheckedAt = now
        }
        return cachedScreenCaptureAccess
    }

    nonisolated static func shouldRecheckScreenCaptureAccess(
        now: CFAbsoluteTime,
        lastCheckedAt: CFAbsoluteTime?
    ) -> Bool {
        guard let lastCheckedAt else { return true }
        // A clock step backwards also forces a fresh check.
        let elapsed = now - lastCheckedAt
        return elapsed < 0 || elapsed >= screenCaptureAccessRecheckInterval
    }

    nonisolated static func shouldAttemptScreenCapturePermissionFlow(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        environment["LIQUIDBAR_TEST_CONTROL"] != "1" &&
        environment["LIQUIDBAR_DISABLE_SCREEN_RECORDING_PROMPT"] != "1"
    }

    /// If the ID came back during an old capture, its new consumers joined
    /// the occupied slot. Give them a new capture, never the old pixels.
    private func finishRetiredCapture(_ request: CaptureRequest) {
        if requestQueuedAtByIdentity[request.identity] != nil {
            // A shareable-content response predating the prune might just
            // have installed an obsolete SCWindow for this numeric ID.
            cachedWindowsById.removeValue(forKey: request.windowId)
            onScreenWindowsById.removeValue(forKey: request.windowId)
            dispatchCaptures([request])
        } else {
            completeCapture(request: request, image: nil)
        }
    }

    private func completeCapture(request: CaptureRequest, image: NSImage?) {
        let wasTracked = requestQueuedAtByIdentity.removeValue(forKey: request.identity) != nil
        let callbacks = callbacksByIdentity.removeValue(forKey: request.identity) ?? []
        let nextDispatch = scheduler.finish(request.key)
        if wasTracked, request.producer == .prewarm, scheduler.isCurrent(request), let image {
            onPrewarmImage?(request.windowId, image)
        }
        for callback in callbacks where
            callback.generation == scheduler.currentGeneration(for: callback.producer) {
            callback.deliver(image)
        }
        dispatchCaptures(nextDispatch)
    }

    private func lookup(
        _ cache: [ThumbnailRequestKey: CacheEntry],
        windowId: CGWindowID,
        targetSizePoints: CGSize? = nil
    ) -> CacheEntry? {
        guard let targetSizePoints else {
            return cache[.init(windowId: windowId, tier: .large)]
                ?? cache[.init(windowId: windowId, tier: .standard)]
                ?? cache[.init(windowId: windowId, tier: .tiny)]
        }
        // Switcher cards usually land in the largest tier. Probe the exact
        // key first, then only larger tiers that could satisfy the request.
        let key = Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints)
        if let entry = cache[key], isEntry(entry, sufficientFor: targetSizePoints) { return entry }
        guard key.tier != .large else { return nil }
        if key.tier == .tiny, let entry = cache[.init(windowId: windowId, tier: .standard)],
           isEntry(entry, sufficientFor: targetSizePoints) { return entry }
        if let entry = cache[.init(windowId: windowId, tier: .large)],
           isEntry(entry, sufficientFor: targetSizePoints) { return entry }
        return nil
    }

    nonisolated static func requestKey(windowId: CGWindowID, targetSizePoints: CGSize) -> ThumbnailRequestKey {
        ThumbnailRequestKey(windowId: windowId, tier: ThumbnailTier.forTargetSize(targetSizePoints))
    }

    nonisolated static func screenshotConfiguration(for request: CaptureRequest, contentSize: CGSize) -> SCScreenshotConfiguration {
        let cfg = SCScreenshotConfiguration()
        cfg.width = max(1, Int(ceil(request.targetSizePoints.width * request.screenScale)))
        cfg.height = max(1, Int(ceil(request.targetSizePoints.height * request.screenScale)))
        cfg.dynamicRange = .sdr
        cfg.showsCursor = false
        cfg.includeChildWindows = true
        cfg.ignoreShadows = true
        cfg.ignoreClipping = true
        if contentSize.width > 0, contentSize.height > 0 {
            let scale = min(CGFloat(cfg.width) / contentSize.width, CGFloat(cfg.height) / contentSize.height)
            let size = CGSize(width: max(1, floor(contentSize.width * scale)), height: max(1, floor(contentSize.height * scale)))
            cfg.destinationRect = CGRect(x: floor((CGFloat(cfg.width) - size.width) / 2),
                                         y: floor((CGFloat(cfg.height) - size.height) / 2),
                                         width: size.width, height: size.height)
        }
        return cfg
    }

    nonisolated static func freshCacheTTL(for producer: ThumbnailProducer) -> CFAbsoluteTime {
        switch producer {
        case .switcher, .prewarm:
            return 8.0
        case .interactive, .groupPreview, .overflowShelf:
            return 0.75
        }
    }

    nonisolated static func shouldStoreLastGood(for _: ThumbnailProducer) -> Bool {
        true
    }

    nonisolated static func approximateByteCost(sizePoints: CGSize, screenScale: CGFloat) -> Int {
        let pixelWidth = max(1, Int((sizePoints.width * screenScale).rounded(.up)))
        let pixelHeight = max(1, Int((sizePoints.height * screenScale).rounded(.up)))
        return pixelWidth * pixelHeight * 4
    }

    private func performMaintenance(now: CFAbsoluteTime) {
        guard (now - lastMaintenanceAt) >= 0.5 else { return }
        lastMaintenanceAt = now
        sweepStaleEntries(now: now)
    }

    private func sweepStaleEntries(now: CFAbsoluteTime) {
        imageCacheByKey = imageCacheByKey.filter { (now - $0.value.capturedAt) <= retentionPolicy.staleCacheAge }
        // Last-good images of windows that are still open are kept past the age limit:
        // live Cmd-Tab sessions do not capture, so dropping them would leave the switcher
        // showing icons after the user sits in one window for a while. Closed windows are
        // pruned in pruneToLiveWindowIds, and the entry/byte budgets still cap memory.
        lastGoodImageByKey = lastGoodImageByKey.filter {
            (now - $0.value.capturedAt) <= retentionPolicy.staleLastGoodAge
                || knownLiveWindowIds.contains($0.key.windowId)
        }
    }

    private func enforceRetentionBudgets() {
        for tier in ThumbnailTier.allCases {
            enforceTierBudget(for: tier)
        }
        enforceLastGoodBudget()
    }

    private func enforceTierBudget(for tier: ThumbnailTier) {
        let maxEntries = retentionPolicy.maxEntriesPerTier[tier, default: Int.max]
        let maxBytes = retentionPolicy.maxBytesPerTier[tier, default: Int.max]

        var count = 0
        var totalBytes = 0
        for (key, entry) in imageCacheByKey where key.tier == tier {
            count += 1
            totalBytes += entry.byteCost
        }
        guard count > maxEntries || totalBytes > maxBytes else { return }
        let tierEntries = imageCacheByKey
            .filter { $0.key.tier == tier }
            .sorted {
                if $0.value.capturedAt != $1.value.capturedAt {
                    return $0.value.capturedAt < $1.value.capturedAt
                }
                return $0.key.windowId < $1.key.windowId
            }

        for evicted in tierEntries {
            guard count > maxEntries || totalBytes > maxBytes else { break }
            count -= 1
            totalBytes -= evicted.value.byteCost
            imageCacheByKey.removeValue(forKey: evicted.key)
        }
    }

    private func enforceLastGoodBudget() {
        let maxEntries = retentionPolicy.maxLastGoodEntries
        let maxBytes = retentionPolicy.maxLastGoodBytes

        var totalBytes = lastGoodImageByKey.values.reduce(0) { $0 + $1.byteCost }
        guard lastGoodImageByKey.count > maxEntries || totalBytes > maxBytes else { return }
        let entries = lastGoodImageByKey
            .sorted {
                if $0.value.capturedAt != $1.value.capturedAt {
                    return $0.value.capturedAt < $1.value.capturedAt
                }
                if $0.key.windowId != $1.key.windowId {
                    return $0.key.windowId < $1.key.windowId
                }
                return $0.key.tier < $1.key.tier
            }

        for evicted in entries {
            guard lastGoodImageByKey.count > maxEntries || totalBytes > maxBytes else { break }
            totalBytes -= evicted.value.byteCost
            lastGoodImageByKey.removeValue(forKey: evicted.key)
        }
    }

    private func recordThumbnailCacheEvent(
        request: CaptureRequest,
        outcome: String,
        entry: CacheEntry
    ) {
        PerformanceMonitor.shared.recordThumbnailEvent(
            producer: request.producer.rawValue,
            tier: Self.tierName(request.key.tier),
            outcome: outcome,
            queueWaitMs: 0,
            captureMs: 0,
            totalMs: 0,
            byteCost: entry.byteCost,
            success: true
        )
    }

    private func recordThumbnailLastGoodEvent(
        request: CaptureRequest,
        outcome: String,
        entry: CacheEntry
    ) {
        PerformanceMonitor.shared.recordThumbnailEvent(
            producer: request.producer.rawValue,
            tier: Self.tierName(request.key.tier),
            outcome: outcome,
            queueWaitMs: 0,
            captureMs: 0,
            totalMs: 0,
            byteCost: entry.byteCost,
            success: true
        )
    }

    private func recordThumbnailCaptureEvent(
        request: CaptureRequest,
        outcome: String,
        queuedAt: CFTimeInterval,
        captureStart: CFTimeInterval,
        image: NSImage?,
        success: Bool
    ) {
        let now = CACurrentMediaTime()
        let queueWaitMs = max(0, (captureStart - queuedAt) * 1000.0)
        let captureMs = max(0, (now - captureStart) * 1000.0)
        let totalMs = max(0, (now - queuedAt) * 1000.0)
        let byteCost: Int
        if let image {
            byteCost = Self.approximateByteCost(sizePoints: image.size, screenScale: request.screenScale)
        } else {
            byteCost = 0
        }
        PerformanceMonitor.shared.recordThumbnailEvent(
            producer: request.producer.rawValue,
            tier: Self.tierName(request.key.tier),
            outcome: outcome,
            queueWaitMs: queueWaitMs,
            captureMs: captureMs,
            totalMs: totalMs,
            byteCost: byteCost,
            success: success
        )
    }

    nonisolated static func tierName(_ tier: ThumbnailTier) -> String {
        switch tier {
        case .tiny:
            return "tiny"
        case .standard:
            return "standard"
        case .large:
            return "large"
        }
    }

    #if DEBUG
    /// Tests set this to intercept dispatched captures instead of calling ScreenCaptureKit.
    var debugCaptureHandler: ((CaptureRequest) -> Void)?

    func debugScheduleCapture(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        producer: ThumbnailProducer,
        completion: @escaping (NSImage?) -> Void
    ) {
        let request = CaptureRequest(
            key: Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints),
            windowId: windowId,
            targetSizePoints: targetSizePoints,
            screenScale: 2.0,
            producer: producer,
            generation: scheduler.currentGeneration(for: producer)
        )
        scheduleCapture(request, completion: completion)
    }

    func debugCompleteCapture(_ request: CaptureRequest, image: NSImage?) {
        completeCapture(request: request, image: image)
    }

    func debugFinishRetiredCapture(_ request: CaptureRequest) {
        finishRetiredCapture(request)
    }

    func debugStoreCachedThumbnail(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        image: NSImage,
        capturedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
        screenScale: CGFloat = 2.0
    ) {
        if !knownLiveWindowIds.contains(windowId) { needsLivePrune = true }
        let key = Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints)
        imageCacheByKey[key] = CacheEntry(
            image: image,
            capturedAt: capturedAt,
            sizePoints: targetSizePoints,
            byteCost: Self.approximateByteCost(sizePoints: targetSizePoints, screenScale: screenScale)
        )
        enforceTierBudget(for: key.tier)
    }

    func debugCachedKeys(windowId: CGWindowID) -> Set<ThumbnailRequestKey> {
        Set(imageCacheByKey.keys.filter { $0.windowId == windowId })
    }

    func debugCachedWindowIds(for tier: ThumbnailTier) -> [CGWindowID] {
        imageCacheByKey.keys
            .filter { $0.tier == tier }
            .map(\.windowId)
            .sorted()
    }

    func debugStoreLastGoodThumbnail(
        windowId: CGWindowID,
        image: NSImage,
        sizePoints: CGSize,
        capturedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
        screenScale: CGFloat = 2.0
    ) {
        if !knownLiveWindowIds.contains(windowId) { needsLivePrune = true }
        lastGoodImageByKey[Self.requestKey(windowId: windowId, targetSizePoints: sizePoints)] = CacheEntry(
            image: image,
            capturedAt: capturedAt,
            sizePoints: sizePoints,
            byteCost: Self.approximateByteCost(sizePoints: sizePoints, screenScale: screenScale)
        )
        enforceLastGoodBudget()
    }

    func debugLastGoodWindowIds() -> [CGWindowID] {
        Array(Set(lastGoodImageByKey.keys.map(\.windowId))).sorted()
    }

    func debugStartInFlight(windowId: CGWindowID, targetSizePoints: CGSize) {
        let request = CaptureRequest(
            key: Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints),
            windowId: windowId,
            targetSizePoints: targetSizePoints,
            screenScale: 2.0,
            producer: .interactive,
            generation: scheduler.currentGeneration(for: .interactive)
        )
        scheduler.debugInsertInFlight(request)
    }

    func debugInFlightKeys(windowId: CGWindowID) -> Set<ThumbnailRequestKey> {
        Set(
            scheduler.debugInFlightRequests()
                .map(\.key)
                .filter { $0.windowId == windowId }
        )
    }

    func debugInvalidateRequests(for producer: ThumbnailProducer) {
        invalidateRequests(for: producer)
    }

    func debugQueuedRequests() -> [CaptureRequest] {
        scheduler.debugQueuedRequests()
    }

    func debugPruneToLiveWindowIds(_ liveWindowIds: Set<CGWindowID>) {
        pruneToLiveWindowIds(liveWindowIds)
    }

    func debugSweepRetainedThumbnails(now: CFAbsoluteTime) {
        sweepRetainedThumbnails(now: now)
    }

    @discardableResult
    func debugEnqueueRequest(
        windowId: CGWindowID,
        targetSizePoints: CGSize,
        producer: ThumbnailProducer
    ) -> CaptureRequest? {
        let request = CaptureRequest(
            key: Self.requestKey(windowId: windowId, targetSizePoints: targetSizePoints),
            windowId: windowId,
            targetSizePoints: targetSizePoints,
            screenScale: 2.0,
            producer: producer,
            generation: scheduler.currentGeneration(for: producer)
        )
        if !knownLiveWindowIds.contains(windowId) { needsLivePrune = true }
        let result = scheduler.enqueue(request)
        dropCallbacks(for: result.droppedQueued)
        return result.trackedRequest
    }
    #endif

    enum ShareableContentLookup: Equatable {
        case useCached
        case failFast
        case fetch
        /// Join the next fetch, which may start no sooner than this many seconds from now.
        case fetchAfter(CFAbsoluteTime)
    }

    /// Decides whether resolving a window needs a full SCShareableContent fetch, which
    /// enumerates every window in replayd/WindowServer.
    nonisolated static func shareableContentLookup(
        windowInCache: Bool,
        contentAge: CFAbsoluteTime,
        timeSinceFetchFailure: CFAbsoluteTime?,
        contentTTL: CFAbsoluteTime = 12.0,
        failureBackoff: CFAbsoluteTime = 10.0,
        minFetchInterval: CFAbsoluteTime = 1.0,
        queuedBeforeFetch: Bool = false
    ) -> ShareableContentLookup {
        if windowInCache, contentAge >= 0, contentAge < contentTTL {
            return .useCached
        }
        if let timeSinceFetchFailure, timeSinceFetchFailure >= 0, timeSinceFetchFailure < failureBackoff {
            // A known window's SCWindow from the last good list is still a usable filter.
            return windowInCache ? .useCached : .failFast
        }
        // A fresh list fetched after this request was queued already answered
        // it. Avoid holding both capture slots through another fetch interval.
        if queuedBeforeFetch, !windowInCache, contentAge >= 0, contentAge < minFetchInterval {
            return .failFast
        }
        // A window missing from a list fetched moments ago (e.g. several windows opening
        // at once): wait for one more fetch instead of starting back-to-back enumerations.
        if contentAge >= 0, contentAge < minFetchInterval {
            return .fetchAfter(minFetchInterval - contentAge)
        }
        return .fetch
    }

    enum OnScreenLookup: Equatable {
        case useCached
        case fetch
        /// The list was read moments ago without this window. Use the full list.
        case useFullList
    }

    nonisolated static func onScreenLookup(
        windowInList: Bool,
        listAge: CFAbsoluteTime,
        contentTTL: CFAbsoluteTime = 12.0,
        minFetchInterval: CFAbsoluteTime = 1.0
    ) -> OnScreenLookup {
        if windowInList, listAge >= 0, listAge < contentTTL { return .useCached }
        if listAge >= 0, listAge < minFetchInterval { return .useFullList }
        return .fetch
    }

    private func fullListLookup(windowId: CGWindowID, queuedAt: CFTimeInterval, now: CFAbsoluteTime) -> ShareableContentLookup {
        Self.shareableContentLookup(
            windowInCache: cachedWindowsById[windowId] != nil,
            contentAge: now - cachedContentAt,
            timeSinceFetchFailure: contentFetchFailedAt.map { now - $0 },
            contentTTL: contentCacheTTL,
            queuedBeforeFetch: cachedFetchStartedAt.map { queuedAt <= $0 } ?? false
        )
    }

    private func resolveSCWindow(windowId: CGWindowID, queuedAt: CFTimeInterval,
                                 completion: @escaping (SCWindow?) -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        switch fullListLookup(windowId: windowId, queuedAt: queuedAt, now: now) {
        case .useCached, .failFast:
            resolveFromFullList(windowId: windowId, queuedAt: queuedAt, completion: completion)
        case .fetch, .fetchAfter:
            switch Self.onScreenLookup(
                windowInList: onScreenWindowsById[windowId] != nil,
                listAge: now - onScreenContentAt,
                contentTTL: contentCacheTTL
            ) {
            case .useCached:
                completion(onScreenWindowsById[windowId])
            case .useFullList:
                resolveFromFullList(windowId: windowId, queuedAt: queuedAt, completion: completion)
            case .fetch:
                pendingOnScreenCallbacks.append((windowId: windowId, queuedAt: queuedAt, callback: completion))
                startOnScreenContentFetch()
            }
        }
    }

    private func startOnScreenContentFetch() {
        guard !isRefreshingOnScreenContent, !pendingOnScreenCallbacks.isEmpty else { return }
        isRefreshingOnScreenContent = true
        Task.detached(priority: .userInitiated) { [weak self] in
            // Hidden windows and those on other desktops go straight to the full list.
            var visible: Set<CGWindowID> = []
            if let ids = LBCopyOnScreenWindowIDs() {
                for index in 0..<CFArrayGetCount(ids) { visible.insert(LBWindowIDAtIndex(ids, index)) }
            }
            await self?.fetchOnScreenContent(visible: visible)
        }
    }

    private func fetchOnScreenContent(visible: Set<CGWindowID>) {
        let elsewhere = pendingOnScreenCallbacks.filter { !visible.contains($0.windowId) }
        pendingOnScreenCallbacks.removeAll { !visible.contains($0.windowId) }
        for entry in elsewhere {
            resolveFromFullList(windowId: entry.windowId, queuedAt: entry.queuedAt, completion: entry.callback)
        }
        guard !pendingOnScreenCallbacks.isEmpty else {
            isRefreshingOnScreenContent = false
            return
        }
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isRefreshingOnScreenContent = false
                if let content {
                    self.onScreenWindowsById = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { $1 })
                    self.onScreenContentAt = CFAbsoluteTimeGetCurrent()
                    self.needsLivePrune = true
                }
                let callbacks = self.pendingOnScreenCallbacks
                self.pendingOnScreenCallbacks.removeAll(keepingCapacity: false)
                for entry in callbacks {
                    if content != nil, let window = self.onScreenWindowsById[entry.windowId] {
                        entry.callback(window)
                    } else {
                        // Missing here, or the short list failed. The full list decides.
                        self.resolveFromFullList(windowId: entry.windowId, queuedAt: entry.queuedAt, completion: entry.callback)
                    }
                }
            }
        }
    }

    private func resolveFromFullList(windowId: CGWindowID, queuedAt: CFTimeInterval,
                                     completion: @escaping (SCWindow?) -> Void) {
        switch fullListLookup(windowId: windowId, queuedAt: queuedAt, now: CFAbsoluteTimeGetCurrent()) {
        case .useCached:
            completion(cachedWindowsById[windowId])
        case .failFast:
            completion(nil)
        case .fetch:
            pendingContentCallbacks.append((windowId: windowId, callback: completion))
            startShareableContentFetch()
        case .fetchAfter(let delay):
            pendingContentCallbacks.append((windowId: windowId, callback: completion))
            guard !isRefreshingContent, !isContentFetchScheduled else { return }
            isContentFetchScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isContentFetchScheduled = false
                    self.startShareableContentFetch()
                }
            }
        }
    }

    private func startShareableContentFetch() {
        guard !isRefreshingContent, !pendingContentCallbacks.isEmpty else { return }
        isRefreshingContent = true
        let startedAt = CACurrentMediaTime()

        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [weak self] content, error in
            Task { @MainActor in
                guard let self else { return }
                self.isRefreshingContent = false

                guard let content else {
                    // Keep caches intact: an empty list here means "unknown", not
                    // "every window closed". Back off before trying again.
                    Log.event.debug("SCShareableContent fetch failed: \(String(describing: error))")
                    self.contentFetchFailedAt = CFAbsoluteTimeGetCurrent()
                    let callbacks = self.pendingContentCallbacks
                    self.pendingContentCallbacks.removeAll(keepingCapacity: false)
                    for entry in callbacks {
                        entry.callback(nil)
                    }
                    return
                }
                self.contentFetchFailedAt = nil

                let windows = content.windows
                var map: [CGWindowID: SCWindow] = [:]
                map.reserveCapacity(windows.count)
                for w in windows {
                    map[w.windowID] = w
                }
                self.cachedWindowsById = map
                self.cachedContentAt = CFAbsoluteTimeGetCurrent()
                self.cachedFetchStartedAt = startedAt
                // A list of capturable windows is not a live inventory. A
                // missing window must still receive its failure callback and
                // retain its fallback until the inventory actually removes it.
                self.needsLivePrune = true

                let callbacks = self.pendingContentCallbacks
                self.pendingContentCallbacks.removeAll(keepingCapacity: false)
                for entry in callbacks {
                    entry.callback(map[entry.windowId])
                }
            }
        }
    }
}

// ScreenCaptureKit types are effectively immutable value-objects for our usage
// (read-only properties, used as identifiers/filters). Marking unchecked Sendable
// avoids Swift 6 strict-concurrency errors when hopping to the main actor.
extension SCShareableContent: @retroactive @unchecked Sendable {}
extension SCWindow: @retroactive @unchecked Sendable {}
