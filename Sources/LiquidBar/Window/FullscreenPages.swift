import AppKit

/// Facts about full screen that the on-screen window list already holds, so nothing has
/// to wait for a busy app to answer.
enum FullscreenGeometry {
    /// Chrome keeps tabs, toolbar and bookmarks in strips above the page. They slide down
    /// by the height of the menu bar and a title bar while the menu bar shows.
    static let stripZone: CGFloat = 260
    static let maxStripHeight: CGFloat = 200

    /// Fills the display, or fills it below a camera strip or toolbar.
    static func isPage(_ frame: CGRect, on display: CGRect) -> Bool {
        abs(frame.minX - display.minX) <= 2 && abs(frame.maxX - display.maxX) <= 2
            && abs(frame.maxY - display.maxY) <= 2
            && frame.minY >= display.minY - 2 && frame.minY - display.minY <= FullscreenProbe.browserStrip
    }

    /// As wide as the display, short, and in the zone at its top, or sliding in above it.
    static func isStrip(_ frame: CGRect, on display: CGRect) -> Bool {
        abs(frame.minX - display.minX) <= 2 && abs(frame.maxX - display.maxX) <= 2
            && frame.height <= maxStripHeight
            && frame.maxY >= display.minY - 2 && frame.maxY <= display.minY + stripZone
    }

    static func showsMenuBar(_ surfaces: [WindowServerSurface], on display: CGRect) -> Bool {
        surfaces.contains {
            $0.layer == Int(CGWindowLevelForKey(.mainMenuWindow)) && $0.ownerName == "Window Server"
                && abs($0.frame.width - display.width) <= 2 && $0.frame.minX >= display.minX - 2
                && $0.frame.maxX <= display.maxX + 2
                // While hidden it can stay listed just above the display.
                && $0.frame.midY > display.minY && $0.frame.minY < display.minY + 2
        }
    }

    /// Displays where a window below a strip is certainly full screen. A maximized window
    /// can have the same frame, but then the menu bar shows and the app has no strips.
    /// `trustsMenuBar` is off where a wrong answer would hide the bar, or for people who
    /// always hide the menu bar.
    static func confirmed(_ surfaces: [WindowServerSurface], displays: [CGDirectDisplayID: CGRect],
                          trustsMenuBar: Bool) -> Set<CGDirectDisplayID> {
        Set(displays.compactMap { id, display in
            let pages = surfaces.filter { $0.layer == 0 && isPage($0.frame, on: display) }
            guard !pages.isEmpty else { return nil }
            let hasStrip = surfaces.contains { strip in
                strip.layer == 0 && isStrip(strip.frame, on: display) && pages.contains { $0.pid == strip.pid }
            }
            return hasStrip || trustsMenuBar && !showsMenuBar(surfaces, on: display) ? id : nil
        })
    }

    /// The windows proven full screen, as opposed to displays that merely look covered.
    /// A swipe can briefly list a maximized window beside the full-screen one, so the
    /// missing menu bar counts only for a window alone in its shape.
    static func provenPages(_ surfaces: [WindowServerSurface], displays: [CGDirectDisplayID: CGRect],
                            trustsMenuBar: Bool) -> Set<UInt32> {
        var result = Set<UInt32>()
        for display in displays.values {
            let pages = surfaces.filter { $0.layer == 0 && isPage($0.frame, on: display) }
            guard !pages.isEmpty else { continue }
            let strips = Set(surfaces.filter { $0.layer == 0 && isStrip($0.frame, on: display) }.map(\.pid))
            let owners = pages.filter { strips.contains($0.pid) }
            if owners.count == 1 { result.insert(owners[0].windowId) }
            if pages.count == 1, trustsMenuBar, !showsMenuBar(surfaces, on: display) { result.insert(pages[0].windowId) }
        }
        return result
    }

    /// The full-screen window a toolbar strip belongs to. A strip is in front of its page,
    /// so anything asking for the window in use would otherwise get a strip.
    static func page(behind surface: WindowServerSurface, in surfaces: () -> [WindowServerSurface],
                     displays: () -> [CGRect]) -> UInt32? {
        guard surface.layer == 0, surface.frame.height <= maxStripHeight,
              let display = displays().first(where: { isStrip(surface.frame, on: $0) }) else { return nil }
        return surfaces().first {
            $0.layer == 0 && $0.pid == surface.pid && $0.windowId != surface.windowId && isPage($0.frame, on: display)
                && (surface.title.isEmpty || surface.title == $0.title)
        }?.windowId
    }

    static func activeDisplays() -> [CGRect] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    /// Whether a display without a menu bar must be showing a full-screen window. Not when
    /// the menu bar always hides, nor when only the main display has one.
    @MainActor static var menuBarIsTelling: Bool {
        !UserDefaults.standard.bool(forKey: "_HIHideMenuBar") && NSScreen.screensHaveSeparateSpaces
    }
}

/// Full-screen windows stay on their display's bar while you are on another of its
/// desktops, so one click goes back to them.
struct FullscreenPages {
    struct Page {
        var info: WindowInfo
        /// A background read that began earlier may have seen it before it went full screen.
        var seenAt: CFAbsoluteTime
        var provenAt: CFAbsoluteTime
    }
    private(set) var pages: [UInt32: Page] = [:]
    var ids: Set<UInt32> { Set(pages.keys) }
    /// Pages on screen, and everything on screen, at the last look.
    private var visible: Set<UInt32> = []
    private var lastListed: Set<UInt32> = []
    /// A tab put behind another. Undone if the desktop turns out to have changed instead.
    private struct Swap {
        let old: Page
        let new: UInt32
        let at: CFAbsoluteTime
        var decideAt: CFAbsoluteTime?
    }
    private var swaps: [UInt32: Swap] = [:]
    private var spaceChangedAt: CFAbsoluteTime = -.infinity
    private var firstLookAfterChange: CFAbsoluteTime?
    /// Pages that just left the screen, and windows that just came, for tabs that swap over
    /// two looks: both can be listed for a moment, or neither.
    private var departures: [UInt32: CFAbsoluteTime] = [:]
    private var arrivals: [UInt32: CFAbsoluteTime] = [:]
    private static let tabSwitchDuration: CFAbsoluteTime = 1
    /// How long after the windows changed the desktop change can still be announced.
    private static let lateNotice: CFAbsoluteTime = 1.5
    private static let settling: CFAbsoluteTime = 1.25

    /// `observed` is what is on screen now. `proven` are the windows known to be full screen.
    /// Returns tabs that another tab of their window took the place of.
    @discardableResult
    mutating func note(_ observed: [WindowInfo], proven: Set<UInt32>, displays: [CGDirectDisplayID: CGRect],
                       now: CFAbsoluteTime) -> Set<UInt32> {
        let known = ids
        for window in observed {
            let id = window.id.raw
            // Its app was hidden. It is still full screen, and comes back with the app.
            if window.isHidden { continue }
            guard !window.isMinimized, let display = displays[window.monitorId.raw],
                  FullscreenGeometry.isPage(window.bounds.rect, on: display) else {
                pages[id] = nil
                continue
            }
            // Keep a known one while a swipe is under way and the proof is half gone.
            guard proven.contains(id) || pages[id] != nil else { continue }
            var info = window
            info.isFullscreen = true
            pages[id] = Page(info: info, seenAt: now, provenAt: proven.contains(id) ? now : pages[id]?.provenAt ?? now)
        }
        let onScreen = observed.filter { !$0.isHidden && !$0.isMinimized }
        let listed = Set(onScreen.map(\.id.raw))
        let firstLook = firstLookAfterChange ?? now
        firstLookAfterChange = firstLook
        for id in visible.subtracting(listed) { departures[id] = now }
        for id in listed.subtracting(lastListed) where !known.contains(id) { arrivals[id] = now }
        // A known full-screen window came: that was a swipe, not a tab.
        let swipedTo = Set(listed.subtracting(lastListed).intersection(known).compactMap { pages[$0]?.info.monitorId })
        departures = departures.filter { id, _ in pages[id].map { !swipedTo.contains($0.info.monitorId) } ?? false }
        departures = departures.filter { now - $0.value <= Self.tabSwitchDuration && !listed.contains($0.key) }
        arrivals = arrivals.filter { now - $0.value <= Self.tabSwitchDuration && listed.contains($0.key) }
        var tabs = Set<UInt32>()
        // Each native tab is a window of its own, and only the front one is listed. A window
        // already known as full screen is a different one, reached by a swipe. So is one that
        // is there at the first look after the desktop changed.
        for id in departures.sorted(by: { $0.value > $1.value }).map(\.key) {
            guard let old = pages[id], spaceChangedAt <= old.seenAt, let new = onScreen.first(where: {
                arrivals[$0.id.raw].map { $0 > firstLook } == true
                    && $0.bundleId == old.info.bundleId && $0.monitorId == old.info.monitorId
                    && $0.bounds.rect == old.info.bounds.rect
            }) else { continue }
            departures[id] = nil
            arrivals[new.id.raw] = nil
            if pages[new.id.raw] == nil {
                // In the place of a full-screen window, whether or not anything proves it yet.
                var info = new
                info.isFullscreen = true
                pages[new.id.raw] = Page(info: info, seenAt: now, provenAt: now)
            }
            swaps[id] = Swap(old: old, new: new.id.raw, at: now)
            pages[id] = nil
            tabs.insert(id)
        }
        for (id, swap) in swaps where !tabs.contains(id) {
            if pages[id] != nil {
                swaps[id] = nil
            } else if let decideAt = swap.decideAt {
                guard now >= decideAt else { continue }
                // Still showing: the change was the way from one full-screen window to the other.
                // Gone as well: the tab changed first, and then the desktop.
                if listed.contains(swap.new) { pages[id] = swap.old }
                swaps[id] = nil
            } else if now - swap.at >= Self.lateNotice {
                swaps[id] = nil
            }
        }
        visible = ids.intersection(listed)
        lastListed = listed
        return tabs
    }

    mutating func noteSpaceChange(now: CFAbsoluteTime) {
        spaceChangedAt = now
        firstLookAfterChange = nil
        for (id, swap) in swaps where swap.decideAt == nil {
            if now - swap.at < Self.lateNotice { swaps[id]?.decideAt = now + Self.settling } else { swaps[id] = nil }
        }
    }

    /// `windows` has every window that exists, on any desktop, as read from `startedAt`.
    /// `states` is what their apps say. One that left full screen can keep the same frame,
    /// and an app can keep a window it has closed.
    mutating func refresh(windows: [UInt32: CGRect], states: [UInt32: Bool] = [:], hidden: (UInt32) -> Bool,
                          displays: [CGDirectDisplayID: CGRect], startedAt: CFAbsoluteTime) {
        // No displays or no windows is a failed read, for example while a monitor reconnects.
        guard !displays.isEmpty, !windows.isEmpty else { return }
        for (id, page) in pages where states[id] == false && page.provenAt < startedAt { pages[id] = nil }
        for (id, page) in pages where page.seenAt < startedAt {
            guard let frame = windows[id],
                  let display = displays.first(where: { FullscreenGeometry.isPage(frame, on: $0.value) })?.key else {
                pages[id] = nil
                continue
            }
            let old = page.info
            var info = WindowInfo(id: old.id, bundleId: old.bundleId, appName: old.appName, title: old.title,
                                  isHidden: hidden(id), isMinimized: false, monitorId: MonitorId(display),
                                  bounds: WindowBounds(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
            info.isFullscreen = true
            pages[id]?.info = info
        }
    }

    mutating func removeAll() { pages.removeAll() }

    /// Marks the full-screen windows in `windows` and adds those on other desktops.
    func adding(to windows: [WindowInfo], showHidden: Bool) -> [WindowInfo] {
        guard !pages.isEmpty else { return windows }
        var listed = Set<UInt32>()
        var result = windows
        for index in result.indices {
            let id = result[index].id.raw
            listed.insert(id)
            if pages[id] != nil { result[index].isFullscreen = true }
        }
        result += pages.filter { !listed.contains($0.key) && (showHidden || !$0.value.info.isHidden) }
            .sorted { $0.key < $1.key }.map(\.value.info)
        return result
    }
}
