#if DEBUG
import AppKit
import Testing
@testable import LiquidBar

/// Opt-in component measurements. No real window contents or system captures.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIQUIDBAR_BENCH_HOT_PATHS"] == "1"))
func benchmarkHotPaths() {
    func measure(_ label: String, iterations: Int, _ work: () -> Void) {
        work()
        var samples: [Double] = []
        for _ in 0..<11 {
            let start = CACurrentMediaTime()
            for _ in 0..<iterations { work() }
            samples.append((CACurrentMediaTime() - start) * 1e6 / Double(iterations))
        }
        print("median_us \(label) \(samples.sorted()[5])")
    }
    let manager = WindowManager()
    let rows: [[CFString: Any]] = (1...100).map { id in
        [kCGWindowNumber: id, kCGWindowOwnerPID: 1234, kCGWindowLayer: id <= 8 ? 5 : 0,
         kCGWindowBounds: ["X": 0.0, "Y": 0.0, "Width": 800.0, "Height": 600.0]]
    }
    measure("frontmost", iterations: 100) {
        precondition(manager.frontmostWindowId(in: rows, usingAllFallback: false) == 9)
    }
    let ids = Set<UInt32>(1...24)
    let windows = ids.sorted().map { makeTestWindow(id: $0, bundle: "test", title: "Window \($0)") }
    var book = WindowOrderBook()
    let mixed = (1...48).map { makeTestWindow(id: UInt32($0), bundle: "test.\($0 % 12)", title: "Window \($0)") }
    measure("dedup_48", iterations: 100) {
        precondition(WindowLogicalIdentity.deduped(mixed).count == mixed.count)
    }
    let state = WindowStateStore()
    let config = Config()
    _ = state.update(windows: mixed, config: config)
    let order = mixed.map(\.id.raw)
    measure("stable_state_48", iterations: 500) {
        precondition(!state.update(windows: mixed, config: config))
        precondition(!state.applyPreferredWindowOrder(order))
    }
    measure("order", iterations: 1000) {
        book.reconcile(live: windows, existence: nil, now: 1)
    }
    let service = WindowThumbnailService()
    let size = CGSize(width: 320, height: 180)
    let image = NSImage(size: size)
    measure("cache_fill_24", iterations: 20) {
        for id in ids {
            service.debugStoreCachedThumbnail(windowId: id, targetSizePoints: size, image: image)
            service.debugStoreLastGoodThumbnail(windowId: id, image: image, sizePoints: size)
        }
    }
    measure("stable_prune", iterations: 1000) { service.pruneToLiveWindowIds(ids) }
    measure("warm_read_24", iterations: 500) {
        for id in ids {
            precondition(service.cachedThumbnail(windowId: id, targetSizePoints: size) === image)
        }
    }
}
#endif
