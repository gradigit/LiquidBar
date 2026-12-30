import ApplicationServices
import CoreGraphics
import Darwin
import Testing
@testable import LiquidBar

/// Walks one Chrome window through full screen as the window server reports it.
@Suite struct FullscreenPagesTests {
    private static let big = CGRect(x: 2560, y: -720, width: 3840, height: 2160)
    private static let displays: [CGDirectDisplayID: CGRect] = [1: CGRect(x: 0, y: 0, width: 2560, height: 1440), 3: big]
    private static let menuBar = CGRect(x: 2560, y: -720, width: 3840, height: 30)
    private static let page = CGRect(x: 2560, y: -639, width: 3840, height: 2079)
    private static let windowed = CGRect(x: 2560, y: -690, width: 1920, height: 2082)

    private static func surface(_ id: UInt32, _ frame: CGRect, pid: pid_t = 9, layer: Int = 0, owner: String = "Google Chrome") -> WindowServerSurface {
        WindowServerSurface(pid: pid, windowId: id, frame: frame, ownerName: owner, layer: layer)
    }
    private static func bar(_ frame: CGRect) -> WindowServerSurface { surface(1, frame, pid: 1, layer: 24, owner: "Window Server") }
    private static func confirmed(_ surfaces: [WindowServerSurface], trustsMenuBar: Bool = true) -> Set<CGDirectDisplayID> {
        FullscreenGeometry.confirmed(surfaces, displays: displays, trustsMenuBar: trustsMenuBar)
    }
    private static func info(_ id: UInt32, _ frame: CGRect, display: UInt32 = 3, minimized: Bool = false) -> WindowInfo {
        WindowInfo(id: WindowId(id), bundleId: BundleId("app"), appName: "App", title: "Title", isHidden: false, isMinimized: minimized,
                   monitorId: MonitorId(display), bounds: WindowBounds(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
    }

    @Test func fullscreenIsKnownWithoutAskingTheApp() {
        let strip = Self.surface(11, CGRect(x: 2560, y: -720, width: 3840, height: 81))
        #expect(Self.confirmed([Self.surface(10, Self.page), strip], trustsMenuBar: false) == [3])
        // The pointer is at the top: the menu bar shows and the strips slide down.
        let slid = Self.surface(11, CGRect(x: 2560, y: -690, width: 3840, height: 113))
        #expect(Self.confirmed([Self.bar(Self.menuBar), Self.surface(10, Self.page), slid]) == [3])
        // An app without strips on a display with a camera housing.
        let other = Self.surface(10, CGRect(x: 2560, y: -682, width: 3840, height: 2122))
        #expect(Self.confirmed([other]) == [3])
        #expect(Self.confirmed([Self.bar(Self.menuBar.offsetBy(dx: 0, dy: -30)), other]) == [3], "listed while hidden")
    }

    @Test func aMaximizedWindowIsNotFullscreen() {
        // Firefox had exactly this frame on a desktop, with the menu bar showing.
        let maximized = Self.surface(10, CGRect(x: 2560, y: -690, width: 3840, height: 2130))
        #expect(Self.confirmed([Self.bar(Self.menuBar), maximized]).isEmpty)
        #expect(Self.confirmed([maximized], trustsMenuBar: false).isEmpty)
        let otherApp = Self.surface(11, CGRect(x: 2560, y: -720, width: 3840, height: 81), pid: 8)
        #expect(Self.confirmed([Self.bar(Self.menuBar), maximized, otherApp]).isEmpty)
        #expect(Self.confirmed([Self.surface(10, Self.windowed)]).isEmpty)
    }

    private static let desktop = [info(20, CGRect(x: 4480, y: -690, width: 900, height: 900)),
                                  info(21, CGRect(x: 10, y: 40, width: 900, height: 900), display: 1)]

    @Test func onlyTheFullscreenWindowItselfIsProven() {
        func proven(_ surfaces: [WindowServerSurface], trustsMenuBar: Bool = true) -> Set<UInt32> {
            FullscreenGeometry.provenPages(surfaces, displays: Self.displays, trustsMenuBar: trustsMenuBar)
        }
        let page = Self.surface(10, Self.page), strip = Self.surface(11, CGRect(x: 2560, y: -720, width: 3840, height: 81))
        let maximized = Self.surface(20, CGRect(x: 2560, y: -690, width: 3840, height: 2130), pid: 8)
        #expect(proven([page, strip]) == [10])
        #expect(proven([page]) == [10])
        // Mid-swipe, both desktops are listed for a moment.
        #expect(proven([page, strip, maximized]) == [10])
        #expect(proven([page, maximized]).isEmpty)
        // Zoomed on a second display that never has a menu bar.
        #expect(proven([Self.surface(20, Self.big, pid: 8)], trustsMenuBar: false).isEmpty)
        #expect(proven([Self.bar(Self.menuBar), maximized]).isEmpty)
    }

    @Test func aStripStandsForItsPage() {
        let page = Self.surface(10, Self.page), strip = Self.surface(11, CGRect(x: 2560, y: -720, width: 3840, height: 81))
        func behind(_ surface: WindowServerSurface, _ all: [WindowServerSurface]) -> UInt32? {
            FullscreenGeometry.page(behind: surface, in: { all }, displays: { Array(Self.displays.values) })
        }
        #expect(behind(strip, [strip, page]) == 10)
        #expect(behind(page, [strip, page]) == nil)
        #expect(behind(strip, [strip, Self.surface(10, Self.windowed)]) == nil)
        #expect(behind(strip, [strip, Self.surface(10, Self.page, pid: 8)]) == nil)
    }

    @Test func aFullscreenWindowKeepsItsItemOnTheDesktop() {
        var pages = FullscreenPages()
        let desktop = Self.desktop
        func ids(_ windows: [WindowInfo]) -> [UInt32] { pages.adding(to: windows, showHidden: true).map(\.id.raw).sorted() }
        func note(_ windows: [WindowInfo], _ proven: Set<UInt32>, _ now: Double) {
            pages.note(windows, proven: proven, displays: Self.displays, now: now)
        }

        note(desktop + [Self.info(10, Self.windowed)], [], 1)
        #expect(pages.pages.isEmpty)
        // Full screen: shown once, from the live list.
        note([Self.info(10, Self.page), desktop[1]], [10], 2)
        #expect(ids([Self.info(10, Self.page), desktop[1]]) == [10, 21])
        // Mid-swipe the page is still listed beside a maximized window, and nothing proves it any more.
        note(desktop + [Self.info(10, Self.page), Self.info(22, CGRect(x: 2560, y: -690, width: 3840, height: 2130))], [], 3)
        #expect(pages.ids == [10])
        // On the desktop: still there, not dimmed, on its own display.
        note(desktop, [], 4)
        #expect(ids(desktop) == [10, 20, 21])
        let kept = pages.adding(to: desktop, showHidden: true).first { $0.id.raw == 10 }
        #expect(kept?.isMinimized == false && kept?.isHidden == false && kept?.monitorId.raw == 3)
        // Back to an ordinary window.
        note(desktop + [Self.info(10, Self.windowed)], [], 5)
        #expect(pages.pages.isEmpty)
    }

    @Test func aWindowWithTheSameTitleIsNotSwallowed() {
        var pages = FullscreenPages()
        pages.note([Self.info(10, Self.page)], proven: [10], displays: Self.displays, now: 1)
        // "Title" on the desktop too, and one without any title.
        let untitled = WindowInfo(id: WindowId(30), bundleId: BundleId("app"), appName: "App", title: "", isHidden: false,
                                  isMinimized: false, monitorId: MonitorId(3), bounds: WindowBounds(x: 2600, y: -600, width: 500, height: 500))
        let shown = WindowLogicalIdentity.deduped(pages.adding(to: [Self.desktop[0], untitled], showHidden: true))
        #expect(shown.map(\.id.raw).sorted() == [10, 20, 30])
        #expect(shown.contains { $0.id.raw == 20 } && shown.contains { $0.id.raw == 10 })
        // The same while the page is showing and the desktop's rows are kept.
        let behind = WindowLogicalIdentity.deduped(pages.adding(to: [Self.desktop[0], Self.info(10, Self.page)], showHidden: true))
        #expect(behind.map(\.id.raw).sorted() == [10, 20])
    }

    private static func fresh() -> FullscreenPages {
        var pages = FullscreenPages()
        pages.note([info(10, page)], proven: [10], displays: displays, now: 10)
        return pages
    }

    @Test func aPageThatIsGoneLeavesTheBar() {
        func refreshed(_ windows: [UInt32: CGRect], displays: [CGDirectDisplayID: CGRect] = Self.displays) -> FullscreenPages {
            var pages = Self.fresh()
            pages.refresh(windows: windows, hidden: { _ in false }, displays: displays, startedAt: 11)
            return pages
        }
        #expect(refreshed([10: Self.page]).ids == [10])
        #expect(refreshed([20: Self.windowed]).pages.isEmpty)
        #expect(refreshed([10: Self.windowed]).pages.isEmpty)
        // Its display was unplugged and macOS moved it to the other one.
        let moved = refreshed([10: CGRect(x: 0, y: 81, width: 2560, height: 1359)], displays: [1: Self.displays[1]!])
        #expect(moved.pages[10]?.info.monitorId.raw == 1)
        var minimized = Self.fresh()
        minimized.note([Self.info(10, Self.page, minimized: true)], proven: [], displays: Self.displays, now: 11)
        #expect(minimized.pages.isEmpty)
    }

    @Test func aLateOrFailedReadChangesNothing() {
        var pages = Self.fresh()
        // Began before the window went full screen.
        pages.refresh(windows: [10: Self.windowed], hidden: { _ in false }, displays: Self.displays, startedAt: 9)
        #expect(pages.ids == [10])
        pages.refresh(windows: [10: Self.page], hidden: { _ in false }, displays: [:], startedAt: 11)
        pages.refresh(windows: [:], hidden: { _ in false }, displays: Self.displays, startedAt: 11)
        #expect(pages.ids == [10])
    }

    @Test func hidingItsAppDimsOrDropsTheItemUntilItIsShownAgain() {
        var pages = Self.fresh()
        pages.refresh(windows: [10: Self.page], hidden: { _ in true }, displays: Self.displays, startedAt: 11)
        #expect(pages.adding(to: [], showHidden: true).first?.isHidden == true)
        #expect(pages.adding(to: [], showHidden: false).isEmpty)
        var hidden = Self.info(10, Self.page)
        hidden = WindowInfo(id: hidden.id, bundleId: hidden.bundleId, appName: hidden.appName, title: hidden.title, isHidden: true,
                            isMinimized: false, monitorId: hidden.monitorId, bounds: hidden.bounds)
        pages.note([hidden], proven: [], displays: Self.displays, now: 12)
        pages.refresh(windows: [10: Self.page], hidden: { _ in false }, displays: Self.displays, startedAt: 13)
        #expect(pages.adding(to: [], showHidden: false).first?.isHidden == false)
    }

    @Test func aWindowThatSaysItIsNoLongerFullscreenIsDropped() {
        // Left full screen without changing size, or closed by an app that keeps its windows.
        var pages = Self.fresh()
        let gone = [UInt32(10): false]
        pages.note([Self.info(10, Self.page)], proven: [], displays: Self.displays, now: 20)
        pages.refresh(windows: [10: Self.page], states: gone, hidden: { _ in false }, displays: Self.displays, startedAt: 15)
        #expect(pages.pages.isEmpty, "seen since, but not proven since")
        // Proven again after the question was asked: it was still on its way in.
        pages = Self.fresh()
        pages.refresh(windows: [10: Self.page], states: gone, hidden: { _ in false }, displays: Self.displays, startedAt: 9)
        #expect(pages.ids == [10])
        // No answer from a busy app changes nothing.
        pages.refresh(windows: [10: Self.page], states: [:], hidden: { _ in false }, displays: Self.displays, startedAt: 11)
        #expect(pages.ids == [10])
    }

    /// One look at a display showing `id` full screen, or its desktop when nil.
    private static func look(_ pages: inout FullscreenPages, _ id: UInt32?, _ now: Double, proven: Bool = true) -> Set<UInt32> {
        pages.note(id.map { [info($0, page)] } ?? desktop, proven: proven ? Set([id].compactMap { $0 }) : [],
                   displays: displays, now: now)
    }

    @Test func aFullscreenTabIsOneItemWhicheverTabIsInFront() {
        var pages = Self.fresh()
        #expect(Self.look(&pages, 10, 11).isEmpty)
        #expect(Self.look(&pages, 11, 12) == [10])
        #expect(pages.ids == [11])
        #expect(Self.look(&pages, 10, 13) == [11])
        #expect(pages.ids == [10])
        // Nothing proves the new tab at first: it still takes over.
        #expect(Self.look(&pages, 12, 14, proven: false) == [10])
        #expect(pages.ids == [12])
        _ = Self.look(&pages, 12, 15)
        #expect(pages.ids == [12])
    }

    @Test func tabsThatOverlapOrLeaveAGapAreStillOneItem() {
        func look(_ pages: inout FullscreenPages, _ ids: [UInt32], _ now: Double) {
            pages.note(ids.map { Self.info($0, Self.page) }, proven: ids.count == 1 ? Set(ids) : [], displays: Self.displays, now: now)
        }
        var both = Self.fresh()
        look(&both, [10], 11); look(&both, [11, 10], 12); look(&both, [11], 12.4)
        #expect(both.ids == [11])
        var neither = Self.fresh()
        look(&neither, [10], 11); look(&neither, [], 12); look(&neither, [11], 12.4)
        #expect(neither.ids == [11])
        // Another full-screen window, both listed while the swipe runs, however it is announced.
        var early = Self.fresh()
        look(&early, [10], 11)
        early.noteSpaceChange(now: 12)
        look(&early, [11, 10], 12.1); look(&early, [11], 12.5); look(&early, [11], 14)
        #expect(early.ids == [10, 11])
        var late = Self.fresh()
        look(&late, [10], 11); look(&late, [11, 10], 12); look(&late, [11], 12.4)
        late.noteSpaceChange(now: 12.6)
        look(&late, [11], 12.8); look(&late, [11], 14)
        #expect(late.ids == [10, 11])
    }

    @Test func switchingTabAndThenDesktopLeavesOneItem() {
        var pages = Self.fresh()
        #expect(Self.look(&pages, 11, 11) == [10])
        pages.noteSpaceChange(now: 12)
        for time in [12.1, 12.6, 13.3, 14] { _ = Self.look(&pages, nil, time) }
        #expect(pages.ids == [11])
        // The same with the desktop change announced after the windows changed.
        pages = Self.fresh()
        _ = Self.look(&pages, 11, 11)
        _ = Self.look(&pages, nil, 11.8)
        pages.noteSpaceChange(now: 12)
        _ = Self.look(&pages, nil, 13.4)
        #expect(pages.ids == [11])
    }

    @Test func switchingTabRightAfterArrivingLeavesOneItem() {
        var pages = Self.fresh()
        pages.noteSpaceChange(now: 20)
        _ = Self.look(&pages, 10, 20.2)
        #expect(Self.look(&pages, 11, 20.7) == [10])
        for time in [21.0, 21.6, 23] { _ = Self.look(&pages, 11, time) }
        #expect(pages.ids == [11])
    }

    @Test func swipingBetweenTwoFullscreenWindowsKeepsBoth() {
        // Announced before the windows change.
        var pages = Self.fresh()
        pages.noteSpaceChange(now: 11)
        #expect(Self.look(&pages, 11, 11.1).isEmpty)
        #expect(pages.ids == [10, 11])
        // Known windows are never mistaken for tabs, even unannounced.
        #expect(Self.look(&pages, 10, 20).isEmpty)
        #expect(pages.ids == [10, 11])
        // A first visit that is announced late.
        #expect(Self.look(&pages, 12, 21) == [10])
        pages.noteSpaceChange(now: 21.4)
        _ = Self.look(&pages, 12, 21.6)
        _ = Self.look(&pages, 12, 22.7)
        #expect(pages.ids == [10, 11, 12])
    }

    @Test func chromesDuplicateOfAFullscreenWebAppIsStillMerged() {
        func row(_ id: UInt32, _ bundle: String, _ title: String, _ frame: CGRect, full: Bool) -> WindowInfo {
            var info = WindowInfo(id: WindowId(id), bundleId: BundleId(bundle), appName: "Google Chrome", title: title, isHidden: false,
                                  isMinimized: false, monitorId: MonitorId(3),
                                  bounds: WindowBounds(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
            info.isFullscreen = full
            return info
        }
        let app = row(10, "com.google.Chrome.app.abc", "Chat", Self.page, full: true)
        #expect(WindowLogicalIdentity.deduped([app, row(11, "com.google.Chrome", "", Self.page, full: false)]).map(\.id.raw) == [10])
        #expect(WindowLogicalIdentity.deduped([app, row(12, "com.google.Chrome", "", Self.windowed, full: false)]).count == 2)
    }

    @Test func handlesAreFetchedInTheBackgroundAndProveWhatTheWindowListCannot() async throws {
        nonisolated(unsafe) let element = AXUIElementCreateApplication(getpid())
        let handles = FullscreenPageHandles(
            find: { _, id in id == 12 ? nil : (element, id == 10) }, ask: { _ in false })
        handles.track([10: 9, 11: 9, 12: 9], pages: [12], now: 100)
        for _ in 0..<500 where handles.handle(10) == nil || handles.handle(11) == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(handles.confirmed == [10], "11 is only maximized")
        #expect(handles.isPage(12) && handles.handle(12) == nil, "known, but no answer yet: never guess")
        #expect(!handles.isPage(11))
        // On to another desktop: only the known page is kept, and it can be asked there.
        handles.track([:], pages: [10], now: 101)
        #expect(handles.handle(10) != nil && handles.handle(11) == nil)
        #expect(handles.currentStates() == [10: false])
        #expect(handles.confirmed.isEmpty)
        handles.track([:], pages: [], now: 102)
        #expect(handles.isEmpty)
    }
}
