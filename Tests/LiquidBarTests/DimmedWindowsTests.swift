import CoreGraphics
import Testing
@testable import LiquidBar

@Suite("Hidden and minimized windows")
struct DimmedWindowsTests {
    private func window(_ id: UInt32, title: String = "Notes", hidden: Bool = false, minimized: Bool = false) -> WindowInfo {
        WindowInfo(id: WindowId(id), bundleId: BundleId("com.example.notes"), appName: "Notes", title: title,
                   isHidden: hidden, isMinimized: minimized, monitorId: MonitorId(1),
                   bounds: WindowBounds(x: 0, y: 0, width: 800, height: 600))
    }

    private func answer(_ id: UInt32, minimized: Bool, title: String = "Notes") -> WindowManager.AXWindowSnapshot {
        .init(title: title, isMinimized: minimized, position: nil, size: nil, windowId: id)
    }

    private func dimmed(_ candidates: [WindowInfo], _ answers: [WindowManager.AXWindowSnapshot],
                        previous: [WindowInfo] = [], config: Config = Config()) -> [WindowInfo] {
        WindowManager.dimmedWindows(candidates: candidates.map { ($0, 7) }, previous: previous.map { ($0, 7) },
                                    config: config, snapshots: { _ in answers }).map(\.info)
    }

    @Test func aMinimizedWindowIsKeptAndMarked() {
        let kept = dimmed([window(1, title: "")], [answer(1, minimized: true, title: "Groceries")])
        #expect(kept.map(\.id.raw) == [1])
        #expect(kept.first?.isMinimized == true)
        #expect(kept.first?.isHidden == false)
        #expect(kept.first?.title == "Groceries")
    }

    @Test func otherOffscreenSurfacesStayOffTheBar() {
        // On another desktop (1), and a background tab or helper the app does not list (2).
        #expect(dimmed([window(1), window(2)], [answer(1, minimized: false)]).isEmpty)
    }

    @Test func aHiddenAppKeepsItsWindowsButNotItsHelpers() {
        let kept = dimmed([window(1, hidden: true), window(2, hidden: true)], [answer(1, minimized: false)])
        #expect(kept.map(\.id.raw) == [1])
        #expect(kept.first?.isHidden == true)
    }

    @Test func eachSettingHidesOnlyItsOwnWindows() {
        var config = Config()
        config.showMinimizedWindows = false
        #expect(dimmed([window(1)], [answer(1, minimized: true)], config: config).isEmpty)
        #expect(dimmed([window(1, hidden: true)], [answer(1, minimized: false)], config: config).count == 1)
        config.showMinimizedWindows = true
        config.showHiddenApps = false
        #expect(dimmed([window(1)], [answer(1, minimized: true)], config: config).count == 1)
        #expect(dimmed([window(1, hidden: true)], [answer(1, minimized: false)], config: config).isEmpty)
    }

    @Test func aBusyAppDoesNotLoseItsMinimizedWindow() {
        let known = window(1, minimized: true)
        #expect(dimmed([window(1), window(2)], [], previous: [known]).map(\.id.raw) == [1])
        // Closed meanwhile: no longer a candidate.
        #expect(dimmed([], [], previous: [known]).isEmpty)
    }
}
