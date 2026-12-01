import AppKit
@testable import LiquidBar
import Testing

@Suite("WindowThumbnailService policy")
struct WindowThumbnailServicePolicyTests {
    @MainActor
    @Test func requestKeySeparatesTinyAndLargeTiersForSameWindow() {
        let tiny = WindowThumbnailService.requestKey(
            windowId: 42,
            targetSizePoints: CGSize(width: 80, height: 80)
        )
        let large = WindowThumbnailService.requestKey(
            windowId: 42,
            targetSizePoints: CGSize(width: 260, height: 160)
        )

        #expect(tiny.windowId == large.windowId)
        #expect(tiny.tier == .tiny)
        #expect(large.tier == .large)
        #expect(tiny != large)
    }

    @MainActor
    @Test func largeRequestDoesNotReuseTinyOnlyCachedThumbnail() {
        let service = WindowThumbnailService()
        let tinyImage = NSImage(size: CGSize(width: 80, height: 80))

        service.debugStoreCachedThumbnail(
            windowId: 7,
            targetSizePoints: CGSize(width: 80, height: 80),
            image: tinyImage
        )

        let resolved = service.cachedThumbnail(
            windowId: 7,
            targetSizePoints: CGSize(width: 260, height: 160),
            includeLastGood: false
        )

        #expect(resolved == nil)
    }

    @MainActor
    @Test func smallerRequestCanReuseLargerCachedThumbnail() {
        let service = WindowThumbnailService()
        let largeImage = NSImage(size: CGSize(width: 260, height: 160))

        service.debugStoreCachedThumbnail(
            windowId: 9,
            targetSizePoints: CGSize(width: 260, height: 160),
            image: largeImage
        )

        let resolved = service.cachedThumbnail(
            windowId: 9,
            targetSizePoints: CGSize(width: 80, height: 80),
            includeLastGood: false
        )

        #expect(resolved === largeImage)
    }

    @MainActor
    @Test func storingTinyTierAfterLargeTierKeepsBothCacheEntries() {
        let service = WindowThumbnailService()
        let largeImage = NSImage(size: CGSize(width: 260, height: 160))
        let tinyImage = NSImage(size: CGSize(width: 80, height: 80))

        service.debugStoreCachedThumbnail(
            windowId: 11,
            targetSizePoints: CGSize(width: 260, height: 160),
            image: largeImage
        )
        service.debugStoreCachedThumbnail(
            windowId: 11,
            targetSizePoints: CGSize(width: 80, height: 80),
            image: tinyImage
        )

        let keys = service.debugCachedKeys(windowId: 11)
        let largeResolved = service.cachedThumbnail(
            windowId: 11,
            targetSizePoints: CGSize(width: 260, height: 160),
            includeLastGood: false
        )
        let tinyResolved = service.cachedThumbnail(
            windowId: 11,
            targetSizePoints: CGSize(width: 80, height: 80),
            includeLastGood: false
        )

        #expect(keys.count == 2)
        #expect(keys.contains(WindowThumbnailService.requestKey(windowId: 11, targetSizePoints: CGSize(width: 260, height: 160))))
        #expect(keys.contains(WindowThumbnailService.requestKey(windowId: 11, targetSizePoints: CGSize(width: 80, height: 80))))
        #expect(largeResolved === largeImage)
        #expect(tinyResolved === tinyImage)
    }

    @MainActor
    @Test func lastGoodThumbnailRequiresSufficientTierForLargeRequests() {
        let service = WindowThumbnailService()
        let tinyImage = NSImage(size: CGSize(width: 80, height: 80))

        service.debugStoreLastGoodThumbnail(
            windowId: 12,
            image: tinyImage,
            sizePoints: CGSize(width: 80, height: 80)
        )

        let resolved = service.cachedThumbnail(
            windowId: 12,
            targetSizePoints: CGSize(width: 480, height: 260),
            includeLastGood: true
        )

        #expect(resolved == nil)
    }

    @MainActor
    @Test func largeLastGoodThumbnailCanSatisfySmallerRequests() {
        let service = WindowThumbnailService()
        let largeImage = NSImage(size: CGSize(width: 480, height: 260))

        service.debugStoreLastGoodThumbnail(
            windowId: 14,
            image: largeImage,
            sizePoints: CGSize(width: 480, height: 260)
        )

        let resolved = service.cachedThumbnail(
            windowId: 14,
            targetSizePoints: CGSize(width: 140, height: 92),
            includeLastGood: true
        )

        #expect(resolved === largeImage)
    }

    @MainActor
    @Test func inFlightIdentityIsTierAwareForSameWindow() {
        let service = WindowThumbnailService()

        service.debugStartInFlight(windowId: 13, targetSizePoints: CGSize(width: 80, height: 80))
        service.debugStartInFlight(windowId: 13, targetSizePoints: CGSize(width: 260, height: 160))

        let keys = service.debugInFlightKeys(windowId: 13)
        #expect(keys.count == 2)
        #expect(keys.contains(WindowThumbnailService.requestKey(windowId: 13, targetSizePoints: CGSize(width: 80, height: 80))))
        #expect(keys.contains(WindowThumbnailService.requestKey(windowId: 13, targetSizePoints: CGSize(width: 260, height: 160))))
    }

    @Test func oneShotScreenshotFitsWideContentInsideRetinaCard() {
        let size = CGSize(width: 100, height: 100)
        let request = WindowThumbnailService.CaptureRequest(
            key: WindowThumbnailService.requestKey(windowId: 12, targetSizePoints: size),
            windowId: 12, targetSizePoints: size, screenScale: 2, producer: .prewarm, generation: 0
        )
        let config = WindowThumbnailService.screenshotConfiguration(for: request, contentSize: CGSize(width: 800, height: 400))
        #expect(config.width == 200 && config.height == 200)
        #expect(config.destinationRect == CGRect(x: 0, y: 50, width: 200, height: 100))
        #expect(config.dynamicRange == .sdr && !config.showsCursor && config.fileURL == nil)
    }

    @MainActor @Test func undersizedSameTierDoesNotMaskUsableLargerImage() {
        let service = WindowThumbnailService()
        let narrow = NSImage(size: CGSize(width: 160, height: 40))
        let large = NSImage(size: CGSize(width: 320, height: 200))
        for image in [narrow, large] {
            service.debugStoreCachedThumbnail(windowId: 15, targetSizePoints: image.size, image: image)
        }
        #expect(service.cachedThumbnail(windowId: 15, targetSizePoints: CGSize(width: 170, height: 100)) === large)
    }

    @Test func switcherAndPrewarmThumbnailsStayFreshLongerThanInteractivePreviews() {
        let interactive = WindowThumbnailService.freshCacheTTL(for: .interactive)
        let switcher = WindowThumbnailService.freshCacheTTL(for: .switcher)
        let prewarm = WindowThumbnailService.freshCacheTTL(for: .prewarm)

        #expect(interactive == 0.75)
        #expect(switcher == 8.0)
        #expect(prewarm == switcher)
    }

    @Test func permissionFlowContinuesOutsideUITestAndDisabledPromptModes() {
        #expect(WindowThumbnailService.shouldAttemptScreenCapturePermissionFlow(environment: [:]))
        #expect(!WindowThumbnailService.shouldAttemptScreenCapturePermissionFlow(
            environment: ["LIQUIDBAR_TEST_CONTROL": "1"]
        ))
        #expect(!WindowThumbnailService.shouldAttemptScreenCapturePermissionFlow(
            environment: ["LIQUIDBAR_DISABLE_SCREEN_RECORDING_PROMPT": "1"]
        ))
    }
}
