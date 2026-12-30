import AppKit
import CoreGraphics
import ApplicationServices

@MainActor
final class WindowManager {
    private(set) var lastFrontmostWindowId: UInt32?
    private var fullscreenWindowListSnapshot: [WindowServerRow]?

    struct AXWindowSnapshot: Sendable {
        var title: String
        var isMinimized: Bool?
        var position: CGPoint?
        var size: CGSize?
        var windowId: UInt32? = nil
        /// Titles of the window's native tabs, read only while it is minimized.
        var tabTitles: [String] = []
    }

    private struct AppInfoCacheEntry {
        let bundleId: String
        let isHidden: Bool
        let capturedAt: CFAbsoluteTime
    }

    // Window title fallback cache (used when Screen Recording permission is not granted).
    private var axTitleCache: [UInt32: String] = [:]
    private var lastAXTitleRefresh: CFAbsoluteTime = 0
    private let axTitleRefreshInterval: CFAbsoluteTime = 0.75
    private let axMessagingTimeout: Float = 0.08
    private struct AXSnapshotCacheEntry {
        let snapshots: [AXWindowSnapshot]
        let capturedAt: CFAbsoluteTime
    }
    private var axSnapshotCacheByPid: [pid_t: AXSnapshotCacheEntry] = [:]
    private let axSnapshotCacheTTL: CFAbsoluteTime = 10.00
    // Hidden and minimized windows. Finding them means asking apps, which can take
    // hundreds of milliseconds, so it happens in the background; see DimmedWindowReader.
    private var offscreenCacheEntries: [(info: WindowInfo, pid: pid_t)] = []
    private var visibleWindows: [UInt32: (info: WindowInfo, pid: pid_t)] = [:]
    /// Windows seen being minimized, and when: a read that began earlier missed them.
    private var minimizedAt: [UInt32: CFAbsoluteTime] = [:]
    /// Taken as minimized only because their app was too busy to say.
    private var guessedMinimized: Set<UInt32> = []
    private var spaceChangedAt: CFAbsoluteTime = -.infinity
    private var isReadingOffscreenWindows = false
    /// Full-screen windows, kept on the bar while another desktop shows.
    private(set) var fullscreenPages = FullscreenPages()
    private var isReadingDimmedWindows = false
    /// On-screen windows known to be real, by their size or their app's word.
    private var confirmedWindowIds: Set<UInt32> = []
    private var needsAnotherDimmedRead = false
    /// Called when a background read changed which hidden or minimized windows there are.
    var onDimmedWindowsChange: (() -> Void)?
    private var lastOffscreenRefresh: CFAbsoluteTime = 0
    private let offscreenRefreshInterval: CFAbsoluteTime = 30.00
    private var appInfoCacheByPid: [pid_t: AppInfoCacheEntry] = [:]
    private let appInfoCacheTTL: CFAbsoluteTime = 10.00
    private var existingWindowIdsCache: (owners: [UInt32: pid_t], capturedAt: CFAbsoluteTime)?
    private let existingWindowIdsCacheTTL: CFAbsoluteTime = 5.0
    private let allWindowListProvider: () -> [WindowServerRow]?
    private let isAXQueriesDisabledByEnv: Bool = ProcessInfo.processInfo.environment["LIQUIDBAR_DISABLE_AX_QUERIES"] == "1"

    init(
        allWindowListProvider: @escaping () -> [WindowServerRow]? = {
            let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
            return WindowServerSurface.rows(options)
        }
    ) {
        self.allWindowListProvider = allWindowListProvider
    }

    /// Enumerate windows for the *current Space* (per display), including:
    /// - visible windows (CGWindowList on-screen)
    /// - optional hidden windows (app hidden via Cmd+H)
    /// - optional minimized windows (window minimized to Dock)
    ///
    /// `currentSpaceKeysByDisplay` should map displayId -> Space id64 string.
    /// When provided with a working `SpacesService`, off-screen windows can be
    /// filtered to the active Space so minimized windows don't leak across Spaces.
    func enumerate(
        config: Config
    ) -> [WindowInfo] {
        lastFrontmostWindowId = nil
        fullscreenWindowListSnapshot = nil

        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_WINDOWS_PATH"],
           !path.isEmpty {
            if let windows = TestWindowList.load(from: URL(fileURLWithPath: path)) {
                Log.window.debug("Using test window list: \(path, privacy: .public) (\(windows.count) windows)")
                if let raw = ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_FOCUSED_WINDOW_ID"],
                   let focusedId = UInt32(raw),
                   windows.contains(where: { $0.id.raw == focusedId && !$0.isHidden && !$0.isMinimized }) {
                    lastFrontmostWindowId = focusedId
                } else {
                    lastFrontmostWindowId = windows.first { !$0.isHidden && !$0.isMinimized }?.id.raw
                }
                return Array(windows.prefix(maxWindows))
            }
        }
        #endif

        let axEnabled = AXIsProcessTrusted() && !isAXQueriesDisabledByEnv
        let now = CFAbsoluteTimeGetCurrent()
        var axSnapshotsByPid: [pid_t: [AXWindowSnapshot]] = [:]
        var appInfoByPid: [pid_t: (bundleId: String, isHidden: Bool)] = [:]
        func snapshots(for pid: pid_t) -> [AXWindowSnapshot] {
            if let cached = axSnapshotsByPid[pid] { return cached }
            if let cached = axSnapshotCacheByPid[pid], (now - cached.capturedAt) < axSnapshotCacheTTL {
                axSnapshotsByPid[pid] = cached.snapshots
                return cached.snapshots
            }
            let snaps = Self.axWindowSnapshots(pid: pid, timeout: axMessagingTimeout)
            axSnapshotsByPid[pid] = snaps
            axSnapshotCacheByPid[pid] = AXSnapshotCacheEntry(snapshots: snaps, capturedAt: now)
            return snaps
        }
        func appInfo(for pid: pid_t) -> (bundleId: String, isHidden: Bool) {
            if let cached = appInfoByPid[pid] { return cached }
            if let cached = appInfoCacheByPid[pid], (now - cached.capturedAt) < appInfoCacheTTL {
                let info = (cached.bundleId, cached.isHidden)
                appInfoByPid[pid] = info
                return info
            }

            let info = getAppInfo(pid: pid)
            appInfoByPid[pid] = info
            appInfoCacheByPid[pid] = AppInfoCacheEntry(
                bundleId: info.bundleId,
                isHidden: info.isHidden,
                capturedAt: now
            )
            return info
        }

        let screens = getScreenFrames()
        var parsedWindows: [(info: WindowInfo, pid: pid_t)] = []
        var seenWindowIds: Set<UInt32> = []

        // Pass 1: On-screen windows (visible)
        //
        // During Spaces / Mission Control transitions, `.optionOnScreenOnly` can
        // transiently return an empty list. If that happens, fall back to `.optionAll`
        // and filter on-screen ourselves.
        let onScreenOptions: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let onScreenList = WindowServerSurface.rows(onScreenOptions) ?? []
        if !onScreenList.isEmpty {
            fullscreenWindowListSnapshot = onScreenList
            lastOnScreenWindowIds = Self.windowIds(in: onScreenList)
        }
        var windowList = onScreenList
        var usingAllFallback = false
        if windowList.isEmpty {
            windowList = allWindowListProvider() ?? []
            usingAllFallback = true
            if !windowList.isEmpty {
                cacheAllWindowIds(from: windowList, capturedAt: now)
                Log.window.debug("CGWindowList on-screen returned empty; falling back to .optionAll")
            }
        }
        lastFrontmostWindowId = frontmostWindowId(in: windowList, usingAllFallback: usingAllFallback)

        var onScreenOwners: [UInt32: (pid: pid_t, frame: CGRect)] = [:]
        for dict in windowList {
            if usingAllFallback && !isOnscreen(dict) { continue }
            guard let parsed = parseWindowDict(dict, screens: screens, appInfoProvider: appInfo) else { continue }
            let id = parsed.info.id.raw
            let owner = parsed.info.bundleId.raw
            guard !systemApps.contains(owner) else { continue }
            // A known window stays one while it shrinks into the Dock. Asking again
            // then would mean waiting for an app that is busy with the animation.
            if !(confirmedWindowIds.contains(id) && WindowSurfaceClassifier.hasUsableGeometry(parsed.info.bounds)) {
                guard shouldInclude(parsed.info, axSnapshotProvider: axEnabled ? { snapshots(for: parsed.pid) } : nil) else { continue }
                // macOS can briefly not say which app owns a window. Ask again next time
                // instead of keeping a system window for good.
                if !owner.isEmpty, !WindowSurfaceClassifier.needsAXSurfaceValidation(parsed.info)
                    || axEnabled && !snapshots(for: parsed.pid).isEmpty { confirmedWindowIds.insert(id) }
            }
            let b = parsed.info.bounds
            onScreenOwners[parsed.info.id.raw] = (parsed.pid, CGRect(x: b.x, y: b.y, width: b.width, height: b.height))
            parsedWindows.append(parsed)
            seenWindowIds.insert(parsed.info.id.raw)
            if parsedWindows.count >= maxWindows { break }
        }

        // Before titles are filled in: a strip would take its page's title.
        let strips = Self.fullscreenStrips(parsedWindows, displays: screens)
        if !strips.isEmpty {
            parsedWindows.removeAll { strips[$0.info.id.raw] != nil }
            for id in strips.keys { onScreenOwners[id] = nil }
            // The strip is in front of its page. The page is the window in use.
            if let front = lastFrontmostWindowId, let page = strips[front] { lastFrontmostWindowId = page }
        }

        lastOnScreenOwners = onScreenOwners
        if !onScreenList.isEmpty { confirmedWindowIds.formIntersection(seenWindowIds) }

        // Pass 2: hidden and minimized windows, as last read in the background.
        isReadingOffscreenWindows = axEnabled && (config.showHiddenApps || config.showMinimizedWindows)
        if isReadingOffscreenWindows {
            // A transient empty list says nothing new, so keep what is known.
            if !onScreenList.isEmpty {
                noteMinimizedWindows(visible: parsedWindows, screens: screens, now: now)
                if now - lastOffscreenRefresh >= offscreenRefreshInterval { refreshDimmedWindows() }
            }
            for entry in offscreenCacheEntries where parsedWindows.count < maxWindows {
                // Minimized counts as minimized even when its app is hidden too.
                guard entry.info.isMinimized && config.showMinimizedWindows
                        || config.showHiddenApps && appInfo(for: entry.pid).isHidden,
                      seenWindowIds.insert(entry.info.id.raw).inserted else { continue }
                parsedWindows.append(entry)
            }
        } else {
            offscreenCacheEntries.removeAll(keepingCapacity: true)
            visibleWindows.removeAll(keepingCapacity: true)
        }

        // Title fallback: some apps return empty `kCGWindowName` (and Screen Recording
        // permission can also blank titles). Prefer AX titles when available, but cache
        // aggressively to avoid per-poll stalls.
        if axEnabled, parsedWindows.contains(where: { $0.info.title.isEmpty }) {
            parsedWindows = populateMissingTitlesFromAX(parsedWindows) { pid in
                snapshots(for: pid)
            }
        }

        parsedWindows = dedupeGhostWindows(parsedWindows)
        pruneRuntimeCaches(liveEntries: parsedWindows)

        let windows = parsedWindows.map(\.info)
        Log.window.debug("Enumerated \(windows.count) windows")
        return windows
    }

    // The next on-screen pass always reads fresh WindowServer rows. Creating
    // a window does not invalidate other apps' AX snapshots or visibility.
    func invalidateCreationSources(_ pids: Set<pid_t>) {
        for pid in pids {
            axSnapshotCacheByPid.removeValue(forKey: pid)
            appInfoCacheByPid.removeValue(forKey: pid)
        }
        existingWindowIdsCache = nil
        fullscreenWindowListSnapshot = nil
    }

    func invalidateEnumerationCaches() {
        axSnapshotCacheByPid.removeAll(keepingCapacity: true)
        appInfoCacheByPid.removeAll(keepingCapacity: true)
        existingWindowIdsCache = nil
        fullscreenWindowListSnapshot = nil
        // The entries stay until the next pass replaces them: an app too busy to
        // answer then keeps its minimized windows on the bar.
        lastOffscreenRefresh = 0
    }

    /// Dims a window the moment it is minimized, ahead of the background read. If its
    /// app is too busy to say, a window that still exists is taken as minimized until
    /// it does. An app that is quitting does not answer either, but its windows are gone.
    private func noteMinimizedWindows(visible: [(info: WindowInfo, pid: pid_t)],
                                      screens: [(displayId: UInt32, bounds: WindowBounds)], now: CFAbsoluteTime) {
        let current = Dictionary(visible.map { ($0.info.id.raw, $0) }, uniquingKeysWith: { first, _ in first })
        defer { visibleWindows = current }
        let previous = visibleWindows
        guard previous.keys.contains(where: { current[$0] == nil }) else { return }
        lastOffscreenRefresh = 0
        // A swipe, not a minimize. Asking would also hold the bar up for a busy app.
        guard now - spaceChangedAt >= 1.25 else { return }
        guard let gone = DimmedWindowReader.vanished(previous: previous.mapValues(\.pid), current: Set(current.keys)) else { return }
        // A full-screen window cannot be minimized. It leaves by a swipe to another desktop.
        let ids = gone.ids.subtracting(fullscreenPages.ids)
        guard !ids.isEmpty else { return }
        let answer = DimmedWindowReader.minimized(among: ids, pid: gone.pid)
        let minimized = answer ?? existingWindowIds(in: ids, since: now) ?? []
        if answer == nil { guessedMinimized.formUnion(minimized) }
        for id in minimized {
            guard let window = previous[id] else { continue }
            offscreenCacheEntries.removeAll { $0.info.id.raw == id }
            offscreenCacheEntries.append((dimmed(window.info), window.pid))
            minimizedAt[id] = now
        }
    }

    /// Windows leave the screen by the desktop changing. The background read finds any
    /// that really were minimized.
    func noteSpaceChange(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        spaceChangedAt = now
        FullscreenPageHandles.shared.noteSpaceChange()
        fullscreenPages.noteSpaceChange(now: now)
        guard !guessedMinimized.isEmpty else { return }
        offscreenCacheEntries.removeAll { guessedMinimized.contains($0.info.id.raw) }
        for id in guessedMinimized { minimizedAt[id] = nil }
        guessedMinimized = []
        lastOffscreenRefresh = 0
    }

    /// A close that was asked for may have been slower than the read that followed it.
    func recheckFullscreenPages() {
        if !fullscreenPages.pages.isEmpty { lastOffscreenRefresh = 0 }
    }

    /// Returns full-screen tabs that are now behind another tab of their window.
    func noteFullscreen(_ observed: [WindowInfo], proven: Set<UInt32>,
                        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Set<UInt32> {
        let handles = FullscreenPageHandles.shared
        // Without the background read nothing would notice one closing on another desktop.
        guard isReadingOffscreenWindows else {
            fullscreenPages.removeAll()
            if !handles.isEmpty { handles.track([:], pages: [], now: now) }
            return []
        }
        let displays = displayFrames()
        let shaped = Set(observed.filter { window in
            !window.isHidden && !window.isMinimized
                && displays[window.monitorId.raw].map { FullscreenGeometry.isPage(window.bounds.rect, on: $0) } == true
        }.map(\.id.raw))
        guard !shaped.isEmpty || !fullscreenPages.pages.isEmpty || !handles.isEmpty else { return [] }
        // What the window list cannot tell, for example with separate Spaces off, the app can.
        let tabs = fullscreenPages.note(observed, proven: proven.union(handles.confirmed), displays: displays, now: now)
        handles.track(lastOnScreenOwners.filter { shaped.contains($0.key) }.mapValues(\.pid),
                      pages: fullscreenPages.ids, now: now)
        return tabs
    }

    private func displayFrames() -> [CGDirectDisplayID: CGRect] {
        Dictionary(getScreenFrames().map { ($0.displayId, $0.bounds.rect) }, uniquingKeysWith: { first, _ in first })
    }

    private func dimmed(_ info: WindowInfo) -> WindowInfo {
        WindowInfo(id: info.id, bundleId: info.bundleId, appName: info.appName, title: info.title,
                   isHidden: info.isHidden, isMinimized: true, monitorId: info.monitorId, bounds: info.bounds)
    }

    /// Reads hidden and minimized windows in the background, one read at a time.
    private func refreshDimmedWindows() {
        lastOffscreenRefresh = CFAbsoluteTimeGetCurrent()
        guard !isReadingDimmedWindows else {
            needsAnotherDimmedRead = true
            return
        }
        isReadingDimmedWindows = true
        Task { [weak self] in
            var again = true
            while again {
                let startedAt = CFAbsoluteTimeGetCurrent()
                let reading = await Task.detached(priority: .userInitiated) {
                    var reading = DimmedWindowReader.read()
                    reading?.fullscreen = FullscreenPageHandles.shared.currentStates()
                    return reading
                }.value
                guard let self else { return }
                if let reading { self.apply(reading, startedAt: startedAt) }
                again = self.needsAnotherDimmedRead
                self.needsAnotherDimmedRead = false
                // A burst of events needs one more read, not one each.
                if again { try? await Task.sleep(for: .milliseconds(250)) }
            }
            self?.isReadingDimmedWindows = false
        }
    }

    private func apply(_ reading: DimmedWindowReader.Reading, startedAt: CFAbsoluteTime) {
        let screens = getScreenFrames()
        var apps: [pid_t: (bundleId: String, isHidden: Bool)] = [:]
        let candidates = reading.surfaces.compactMap { surface -> (info: WindowInfo, pid: pid_t)? in
            let app = apps[surface.pid] ?? getAppInfo(pid: surface.pid)
            apps[surface.pid] = app
            let info = windowInfo(surface, app: app, screens: screens)
            return shouldInclude(info) ? (info, surface.pid) : nil
        }
        guessedMinimized = guessedMinimized.filter { minimizedAt[$0].map { $0 >= startedAt } ?? false }
        func pageKey() -> [UInt32: Bool] { fullscreenPages.pages.mapValues(\.info.isHidden) }
        let pages = pageKey()
        if !pages.isEmpty {
            fullscreenPages.refresh(
                windows: reading.windows.mapValues(\.frame), states: reading.fullscreen,
                hidden: { id in reading.windows[id].map { (apps[$0.pid] ?? self.getAppInfo(pid: $0.pid)).isHidden } ?? false },
                displays: Dictionary(screens.map { ($0.displayId, $0.bounds.rect) }, uniquingKeysWith: { first, _ in first }),
                startedAt: startedAt)
        }
        let previous = offscreenCacheEntries
        var entries = Self.dimmedWindows(candidates: candidates, previous: previous,
                                         snapshots: { reading.answers[$0] ?? [] })
        // Minimized while this read was under way: it may have asked too early.
        minimizedAt = minimizedAt.filter { $0.value >= startedAt }
        let known = Set(entries.map(\.info.id.raw))
        entries += previous.filter { minimizedAt[$0.info.id.raw] != nil && !known.contains($0.info.id.raw) }
        offscreenCacheEntries = entries
        func key(_ list: [(info: WindowInfo, pid: pid_t)]) -> Set<String> {
            Set(list.map { "\($0.info.id.raw)|\($0.info.isHidden)|\($0.info.isMinimized)|\($0.info.title)" })
        }
        if key(entries) != key(previous) || pages != pageKey() { onDimmedWindowsChange?() }
    }

    /// Transfers the on-screen WindowServer snapshot captured by the latest
    /// enumeration so fullscreen classification does not issue the same query
    /// twice in one poll.
    /// Window IDs WindowServer listed as on screen at the last enumeration.
    private(set) var lastOnScreenWindowIds: Set<UInt32> = []
    /// Owner and frame of each listed window at the last enumeration.
    private(set) var lastOnScreenOwners: [UInt32: (pid: pid_t, frame: CGRect)] = [:]

    func takeFullscreenWindowListSnapshot() -> [WindowServerRow]? {
        defer { fullscreenWindowListSnapshot = nil }
        return fullscreenWindowListSnapshot
    }

    /// Invalidates only cached data that can retain a just-closed window.
    func invalidateWindow(windowId: UInt32) {
        visibleWindows.removeValue(forKey: windowId)
        axTitleCache.removeValue(forKey: windowId)
        // Close submission is not proof of destruction: an app can refuse it
        // for an unsaved-document prompt. Force an authoritative all-Spaces
        // refresh while the EventLoop's close tombstone suppresses UI flicker.
        existingWindowIdsCache = nil
        let affectedPids = Set(
            offscreenCacheEntries.compactMap { entry in
                entry.info.id.raw == windowId ? entry.pid : nil
            }
        )
        offscreenCacheEntries.removeAll { $0.info.id.raw == windowId }
        for pid in affectedPids {
            axSnapshotCacheByPid.removeValue(forKey: pid)
        }
        // AX action success confirms submission, not that an app accepted the
        // close. Force the next optional off-screen pass so a hidden/minimized
        // window can return promptly if its delegate refused the request.
        lastOffscreenRefresh = 0
    }

    /// Cold launch in a fullscreen Space. Recover only previously displayed
    /// IDs whose current owner and display still match. Reuse the validation scan.
    func restoreDesktop(display: UInt32, owners: [String: String]) -> [WindowInfo]? {
        guard let rows = allWindowListProvider(), !rows.isEmpty else { return nil }
        cacheAllWindowIds(from: rows, capturedAt: CFAbsoluteTimeGetCurrent())
        let screens = getScreenFrames()
        return rows.compactMap { row in
            guard let id = (row.object(forKey: kCGWindowNumber) as? NSNumber)?.stringValue,
                  let owner = owners[id], let parsed = parseWindowDict(row, screens: screens),
                  parsed.info.bundleId.raw == owner, parsed.info.monitorId.raw == display,
                  shouldInclude(parsed.info) else { return nil }
            return parsed.info
        }
    }

    /// Those of `ids` that still exist on any desktop, with their current frames.
    func windowsAnywhere(in ids: Set<UInt32>) -> [WindowInfo]? {
        guard let rows = allWindowListProvider(), !rows.isEmpty else { return nil }
        cacheAllWindowIds(from: rows, capturedAt: CFAbsoluteTimeGetCurrent())
        let screens = getScreenFrames()
        return rows.compactMap { row in
            guard let id = WindowNumber.parse(row.object(forKey: kCGWindowNumber)), ids.contains(id),
                  let parsed = parseWindowDict(row, screens: screens), shouldInclude(parsed.info) else { return nil }
            return parsed.info
        }
    }

    /// Checks whether retained window IDs still have WindowServer surfaces across all Spaces.
    /// `CGWindowListCreateDescriptionFromArray` omits off-screen Space windows, so fullscreen
    /// retention must intersect against a cached `.optionAll` inventory instead.
    /// A nil result means WindowServer could not answer, so callers should fail
    /// open and keep their last known inventory for this pass.
    func existingWindowIds(in candidateIds: Set<UInt32>, since: CFAbsoluteTime = -.infinity) -> Set<UInt32>? {
        existingWindowOwners(in: candidateIds, since: since).map { Set($0.keys) }
    }

    /// Candidates that WindowServer still lists, with their owning process.
    func existingWindowOwners(in candidateIds: Set<UInt32>, since: CFAbsoluteTime = -.infinity) -> [UInt32: pid_t]? {
        guard !candidateIds.isEmpty else { return [:] }

        let now = CFAbsoluteTimeGetCurrent()
        let owners: [UInt32: pid_t]
        if let cached = existingWindowIdsCache, cached.capturedAt >= since,
           now - cached.capturedAt < existingWindowIdsCacheTTL {
            owners = cached.owners
        } else {
            guard let allWindows = allWindowListProvider(), !allWindows.isEmpty else {
                return nil
            }
            owners = cacheAllWindowIds(from: allWindows, capturedAt: now)
        }
        return owners.filter { candidateIds.contains($0.key) }
    }

    // MARK: - Private

    @discardableResult
    private func cacheAllWindowIds(
        from windowList: [WindowServerRow],
        capturedAt: CFAbsoluteTime
    ) -> [UInt32: pid_t] {
        var owners: [UInt32: pid_t] = [:]
        owners.reserveCapacity(windowList.count)
        for dict in windowList {
            guard let id = (dict.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value else { continue }
            owners[id] = (dict.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value ?? 0
        }
        existingWindowIdsCache = (owners: owners, capturedAt: capturedAt)
        return owners
    }

    nonisolated static func windowIds(in windowList: [WindowServerRow]) -> Set<UInt32> {
        Set(windowList.compactMap { dict in
            (dict.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value
        })
    }

    private func getScreenFrames() -> [(displayId: UInt32, bounds: WindowBounds)] {
        var count: UInt32 = 0

        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }

        var displayIds = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIds, &count) == .success else {
            return []
        }

        return displayIds.prefix(Int(count)).map { did in
            let rect = CGDisplayBounds(did)
            return (did, WindowBounds(
                x: rect.origin.x,
                y: rect.origin.y,
                width: rect.size.width,
                height: rect.size.height
            ))
        }
    }

    private func isOnscreen(_ dict: WindowServerRow) -> Bool {
        WindowServerSurface.parseBool(dict.object(forKey: kCGWindowIsOnscreen)) ?? false
    }

    func frontmostWindowId(in windowList: [WindowServerRow], usingAllFallback: Bool) -> UInt32? {
        let ownPid = ProcessInfo.processInfo.processIdentifier
        // WindowServer returns front-to-back order. Don't decode the entire
        // inventory (including titles and bounds) just to find the first match.
        for dict in windowList {
            if usingAllFallback && !isOnscreen(dict) { continue }
            guard let surface = WindowServerSurface.normalLayer(dict), surface.pid != ownPid else { continue }
            return surface.windowId
        }
        return nil
    }

    private func monitorForWindow(_ bounds: WindowBounds, screens: [(displayId: UInt32, bounds: WindowBounds)]) -> MonitorId {
        DisplayAssignment.monitorId(for: bounds, screens: screens)
    }

    private func parseWindowDict(
        _ dict: WindowServerRow,
        screens: [(displayId: UInt32, bounds: WindowBounds)],
        appInfoProvider: ((pid_t) -> (bundleId: String, isHidden: Bool))? = nil
    ) -> (info: WindowInfo, pid: pid_t)? {
        guard let surface = WindowServerSurface.normalLayer(dict) else { return nil }

        let app = (appInfoProvider ?? getAppInfo)(surface.pid)
        return (info: windowInfo(surface, app: app, screens: screens), pid: surface.pid)
    }

    private func windowInfo(
        _ surface: WindowServerSurface,
        app: (bundleId: String, isHidden: Bool),
        screens: [(displayId: UInt32, bounds: WindowBounds)]
    ) -> WindowInfo {
        WindowInfo(
            id: WindowId(surface.windowId),
            bundleId: BundleId(app.bundleId),
            appName: surface.ownerName,
            title: surface.title,
            isHidden: app.isHidden,
            isMinimized: false,
            monitorId: monitorForWindow(surface.bounds, screens: screens),
            bounds: surface.bounds
        )
    }

    /// The background tabs of minimized windows. A visible window reports only its
    /// current tab, but once minimized every tab counts as a minimized window of
    /// its own. Only the current one still lists the tabs, so it stands for all.
    ///
    /// The list has titles, not IDs. Terminals change theirs all the time, so
    /// symbols around a title are ignored, and a window in the same place fills any
    /// gap that is left, never beyond the number of tabs.
    nonisolated static func minimizedBackgroundTabs(in windows: [AXWindowSnapshot]) -> Set<UInt32> {
        func words(_ title: String) -> String { title.trimmingCharacters(in: .alphanumerics.inverted) }
        let minimized = windows.filter { $0.isMinimized == true && $0.windowId != nil }
        var tabs = Set<UInt32>()
        for current in minimized where current.tabTitles.count > 1 {
            let titles = Set(current.tabTitles), wordings = Set(current.tabTitles.map(words)).subtracting([""])
            let ranked = minimized.compactMap { window -> (id: UInt32, rank: Int)? in
                guard let id = window.windowId, window.tabTitles.isEmpty, !tabs.contains(id) else { return nil }
                let samePlace = window.position != nil && window.position == current.position && window.size == current.size
                if !window.title.isEmpty, titles.contains(window.title) { return (id, samePlace ? 0 : 2) }
                if wordings.contains(words(window.title)) { return (id, samePlace ? 1 : 3) }
                return samePlace ? (id, 4) : nil
            }
            tabs.formUnion(ranked.sorted { $0.rank < $1.rank }.prefix(current.tabTitles.count - 1).map(\.id))
        }
        return tabs
    }

    private nonisolated static func axTabTitles(of window: AXUIElement) -> [String] {
        func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
            return value as? [AXUIElement] ?? []
        }
        func text(_ element: AXUIElement, _ attribute: String) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return "" }
            return value as? String ?? ""
        }
        guard let group = elements(window, kAXChildrenAttribute)
            .first(where: { text($0, kAXRoleAttribute) == kAXTabGroupRole }) else { return [] }
        return elements(group, kAXTabsAttribute).map { text($0, kAXTitleAttribute) }
    }

    /// The off-screen surfaces the bar shows dimmed: minimized windows, and the
    /// windows of hidden apps.
    nonisolated static func dimmedWindows(
        candidates: [(info: WindowInfo, pid: pid_t)],
        previous: [(info: WindowInfo, pid: pid_t)],
        snapshots: (pid_t) -> [AXWindowSnapshot]
    ) -> [(info: WindowInfo, pid: pid_t)] {
        candidates.compactMap { info, pid in
            let windows = snapshots(pid)
            // No answer: keep what was known while the window still exists.
            if windows.isEmpty { return previous.first { $0.info.id == info.id && $0.pid == pid } }
            guard let window = windows.first(where: { $0.windowId == info.id.raw }),
                  info.isHidden || window.isMinimized == true,
                  !minimizedBackgroundTabs(in: windows).contains(info.id.raw) else { return nil }
            return (WindowInfo(
                id: info.id, bundleId: info.bundleId, appName: info.appName,
                title: info.title.isEmpty ? window.title : info.title,
                isHidden: info.isHidden, isMinimized: window.isMinimized == true,
                monitorId: info.monitorId, bounds: info.bounds), pid)
        }
    }

    private func pruneRuntimeCaches(liveEntries: [(info: WindowInfo, pid: pid_t)]) {
        let liveWindowIds = Set(liveEntries.map(\.info.id.raw))
        let livePids = Set(liveEntries.map(\.pid))
        axTitleCache = axTitleCache.filter { liveWindowIds.contains($0.key) }
        axSnapshotCacheByPid = axSnapshotCacheByPid.filter { livePids.contains($0.key) }
        appInfoCacheByPid = appInfoCacheByPid.filter { livePids.contains($0.key) }
    }

    private func populateMissingTitlesFromAX(
        _ parsed: [(info: WindowInfo, pid: pid_t)],
        snapshotProvider: (pid_t) -> [AXWindowSnapshot]
    ) -> [(info: WindowInfo, pid: pid_t)] {
        let now = CFAbsoluteTimeGetCurrent()

        // 1) Apply cached titles (fast path).
        var result = parsed.map { entry -> (info: WindowInfo, pid: pid_t) in
            guard entry.info.title.isEmpty, let cached = axTitleCache[entry.info.id.raw], !cached.isEmpty else {
                return entry
            }
            return (replacingTitle(entry.info, title: cached), entry.pid)
        }

        // 2) If everything is filled from cache (or nothing is missing), done.
        let missing = result.filter { $0.info.title.isEmpty }
        guard !missing.isEmpty else { return result }

        // 3) Throttle AX scans aggressively (poll timer runs at ~100ms).
        guard now - lastAXTitleRefresh >= axTitleRefreshInterval else { return result }
        lastAXTitleRefresh = now

        // Group missing windows by pid so we only copy AX window arrays once per app.
        var missingByPid: [pid_t: [WindowInfo]] = [:]
        for entry in missing {
            missingByPid[entry.pid, default: []].append(entry.info)
        }

        var resolved: [UInt32: String] = [:]
        resolved.reserveCapacity(missing.count)

        for (pid, needed) in missingByPid {
            let snapshots = snapshotProvider(pid)
            guard !snapshots.isEmpty else { continue }

            for info in needed {
                guard let title = matchAXTitle(info: info, snapshots: snapshots),
                      !title.isEmpty else { continue }
                resolved[info.id.raw] = title
                axTitleCache[info.id.raw] = title
            }
        }

        if resolved.isEmpty { return result }

        result = result.map { entry -> (info: WindowInfo, pid: pid_t) in
            guard entry.info.title.isEmpty, let title = resolved[entry.info.id.raw], !title.isEmpty else { return entry }
            return (replacingTitle(entry.info, title: title), entry.pid)
        }
        return result
    }

    nonisolated static func axWindowSnapshots(pid: pid_t, timeout: Float) -> [AXWindowSnapshot] {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, timeout)

        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = Self.cfArray(from: value) else {
            return []
        }

        let count = CFArrayGetCount(axWindows)
        if count <= 0 { return [] }

        var snapshots: [AXWindowSnapshot] = []
        snapshots.reserveCapacity(count)

        for i in 0..<count {
            guard let axWin = Self.axElement(at: i, in: axWindows) else { continue }
            AXUIElementSetMessagingTimeout(axWin, timeout)

            var titleVal: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(axWin, kAXTitleAttribute as CFString, &titleVal)
            let title = titleVal as? String ?? ""

            var isMinimized: Bool? = nil
            var minimizedVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(axWin, kAXMinimizedAttribute as CFString, &minimizedVal) == .success {
                if let b = minimizedVal as? Bool {
                    isMinimized = b
                } else if let n = minimizedVal as? NSNumber {
                    isMinimized = n.boolValue
                }
            }

            snapshots.append(AXWindowSnapshot(
                title: title,
                isMinimized: isMinimized,
                position: Self.axPosition(from: axWin),
                size: Self.axSize(from: axWin),
                windowId: AccessibilityService.axWindowId(axWin),
                tabTitles: isMinimized == true ? Self.axTabTitles(of: axWin) : []
            ))
        }

        return snapshots
    }

    private nonisolated static func axBool(from value: CFTypeRef?) -> Bool? {
        guard let v = value else { return nil }
        if CFGetTypeID(v) == CFBooleanGetTypeID() {
            return CFBooleanGetValue((v as! CFBoolean))
        }
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return nil
    }

    private nonisolated static func cfArray(from value: AnyObject?) -> CFArray? {
        guard let value,
              CFGetTypeID(value as CFTypeRef) == CFArrayGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: CFArray.self)
    }

    private nonisolated static func axElement(at index: CFIndex, in array: CFArray) -> AXUIElement? {
        guard index >= 0, index < CFArrayGetCount(array),
              let raw = CFArrayGetValueAtIndex(array, index) else {
            return nil
        }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        guard CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        return element
    }

    private nonisolated static func axPosition(from element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgPoint, &point) else { return nil }
        return point
    }

    private nonisolated static func axSize(from element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgSize, &size) else { return nil }
        return size
    }

    private nonisolated static func bestAXSnapshotMatch(
        info: WindowInfo,
        snapshots: [AXWindowSnapshot]
    ) -> AXWindowSnapshot? {
        var best: (snapshot: AXWindowSnapshot, score: Double)?
        let target = info.bounds
        let targetArea = max(0.0, target.width) * max(0.0, target.height)

        for snapshot in snapshots {
            guard let position = snapshot.position, let size = snapshot.size else { continue }
            if !info.title.isEmpty, !snapshot.title.isEmpty, snapshot.title != info.title {
                continue
            }

            let bounds = WindowBounds(
                x: Double(position.x),
                y: Double(position.y),
                width: Double(size.width),
                height: Double(size.height)
            )
            let area = max(0.0, bounds.width) * max(0.0, bounds.height)
            let minArea = max(1.0, min(targetArea, area))
            let overlapRatio = bounds.intersectionArea(with: target) / minArea
            let centerDx = abs(bounds.center.x - target.center.x)
            let centerDy = abs(bounds.center.y - target.center.y)
            let widthDelta = abs(bounds.width - target.width)
            let heightDelta = abs(bounds.height - target.height)

            guard overlapRatio >= 0.70 ||
                  (centerDx <= 60 && centerDy <= 90 && widthDelta <= 220 && heightDelta <= 220) else {
                continue
            }

            let score = (1.0 - overlapRatio) * 300.0 + centerDx + centerDy + widthDelta * 0.03 + heightDelta * 0.03
            if best == nil || score < best!.score {
                best = (snapshot, score)
            }
        }

        return best?.snapshot
    }

    private func matchAXTitle(info: WindowInfo, snapshots: [AXWindowSnapshot]) -> String? {
        let titled = snapshots.filter { !$0.title.isEmpty }
        guard !titled.isEmpty else { return nil }

        if let bestGeometry = Self.bestAXSnapshotMatch(info: info, snapshots: titled) {
            return bestGeometry.title
        }

        return titled.count == 1 ? titled[0].title : nil
    }

    private func replacingTitle(_ info: WindowInfo, title: String) -> WindowInfo {
        WindowInfo(
            id: info.id,
            bundleId: info.bundleId,
            appName: info.appName,
            title: title,
            isHidden: info.isHidden,
            isMinimized: info.isMinimized,
            monitorId: info.monitorId,
            bounds: info.bounds
        )
    }

    private func getAppInfo(pid: Int32) -> (bundleId: String, isHidden: Bool) {
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            return ("", false)
        }
        return (app.bundleIdentifier ?? "", app.isHidden)
    }

    private func shouldInclude(
        _ info: WindowInfo,
        axSnapshotProvider: (() -> [AXWindowSnapshot])? = nil
    ) -> Bool {
        if systemApps.contains(info.bundleId.raw) {
            return false
        }
        if info.bundleId.raw.isEmpty && info.title.isEmpty && info.appName.isEmpty {
            return false
        }
        // QuickHUD keeps a pre-started Claude Code window parked off-screen under this title
        // until it is claimed; it is not a window the user is using yet.
        if info.title.contains("QuickHUD spare") {
            return false
        }
        if !WindowSurfaceClassifier.hasUsableGeometry(info.bounds) {
            return false
        }
        if WindowSurfaceClassifier.needsAXSurfaceValidation(info) {
            if let axSnapshotProvider {
                let snapshots = axSnapshotProvider()
                if Self.bestAXSnapshotMatch(info: info, snapshots: snapshots) != nil {
                    return true
                }
                if snapshots.isEmpty {
                    return !WindowSurfaceClassifier.shouldRejectWithoutAXValidation(info)
                }
                return false
            }
            return !WindowSurfaceClassifier.shouldRejectWithoutAXValidation(info)
        }
        return true
    }

    /// Defensive de-duplication for compositor edge cases where a single logical
    /// window can be reported multiple times with different CGWindow IDs.
    ///
    /// We keep the first entry per ID, then collapse "same surface" entries by
    /// app/pid/title/display and coarse bounds buckets.
    private func dedupeGhostWindows(_ entries: [(info: WindowInfo, pid: pid_t)]) -> [(info: WindowInfo, pid: pid_t)] {
        var out: [(info: WindowInfo, pid: pid_t)] = []
        out.reserveCapacity(entries.count)

        var seenIds = Set<UInt32>()
        seenIds.reserveCapacity(entries.count)

        for entry in entries {
            let w = entry.info

            if !seenIds.insert(w.id.raw).inserted {
                continue
            }

            var replaced = false
            for i in out.indices {
                let e = out[i]
                guard e.pid == entry.pid,
                      WindowLogicalIdentity.isLikelySameWindow(e.info, w) else { continue }

                if WindowLogicalIdentity.prefers(w, over: e.info) {
                    out[i] = entry
                }
                replaced = true
                break
            }
            if replaced { continue }

            out.append(entry)
        }

        if out.count < entries.count {
            Log.window.debug("Deduped ghost windows: \(entries.count) -> \(out.count)")
        }

        return out
    }

    /// Chrome draws its tabs, toolbar and bookmarks around a full-screen page as separate
    /// windows. Maps each to its page. One with a title of its own is left alone.
    nonisolated static func fullscreenStrips(
        _ entries: [(info: WindowInfo, pid: pid_t)], displays: [(CGDirectDisplayID, WindowBounds)]
    ) -> [UInt32: UInt32] {
        var result: [UInt32: UInt32] = [:]
        for (info, pid) in entries where info.bounds.height <= FullscreenGeometry.maxStripHeight {
            guard let display = displays.first(where: { FullscreenGeometry.isStrip(info.bounds.rect, on: $0.1.rect) })?.1.rect,
                  let page = entries.first(where: {
                      $0.pid == pid && $0.info.id != info.id && FullscreenGeometry.isPage($0.info.bounds.rect, on: display)
                  }), info.title.isEmpty || info.title == page.info.title else { continue }
            result[info.id.raw] = page.info.id.raw
        }
        return result
    }

    nonisolated static func ghostCollapseCandidatePids(
        _ entries: [(info: WindowInfo, pid: pid_t)]
    ) -> Set<pid_t> {
        guard entries.count > 1 else { return [] }

        var byPid: [pid_t: [(info: WindowInfo, pid: pid_t)]] = [:]
        byPid.reserveCapacity(16)
        for entry in entries {
            byPid[entry.pid, default: []].append(entry)
        }

        var result = Set<pid_t>()
        result.reserveCapacity(byPid.count)

        for (pid, group) in byPid {
            guard group.count > 1 else { continue }

            if group.contains(where: { isTinyGhostCandidate($0.info) }) {
                result.insert(pid)
                continue
            }

            var byVisualKey: [String: [WindowInfo]] = [:]
            byVisualKey.reserveCapacity(group.count)
            for entry in group {
                byVisualKey[ghostCollapseVisualKey(for: entry.info), default: []].append(entry.info)
            }

            for candidates in byVisualKey.values where candidates.count > 1 {
                if hasOverlappingGhostCandidate(candidates) {
                    result.insert(pid)
                    break
                }
            }
        }

        return result
    }

    private nonisolated static func ghostCollapseVisualKey(for info: WindowInfo) -> String {
        let title = info.title.isEmpty ? info.appName : info.title
        return "\(info.bundleId.raw)|\(info.monitorId.raw)|\(title)"
    }

    private nonisolated static func isTinyGhostCandidate(_ info: WindowInfo) -> Bool {
        let width = max(0.0, info.bounds.width)
        let height = max(0.0, info.bounds.height)
        return width <= 1.0 || height <= 1.0 || (width * height) <= 4.0
    }

    private nonisolated static func hasOverlappingGhostCandidate(_ windows: [WindowInfo]) -> Bool {
        guard windows.count > 1 else { return false }
        for i in 0..<(windows.count - 1) {
            for j in (i + 1)..<windows.count {
                let a = windows[i]
                let b = windows[j]
                let areaA = max(0.0, a.bounds.width) * max(0.0, a.bounds.height)
                let areaB = max(0.0, b.bounds.width) * max(0.0, b.bounds.height)
                let minArea = max(1.0, min(areaA, areaB))
                let overlapRatio = a.bounds.intersectionArea(with: b.bounds) / minArea
                if overlapRatio >= 0.25 {
                    return true
                }
            }
        }
        return false
    }

    #if DEBUG
    var lastOffscreenRefreshForTesting: CFAbsoluteTime {
        lastOffscreenRefresh
    }

    func setLastOffscreenRefreshForTesting(_ value: CFAbsoluteTime) {
        lastOffscreenRefresh = value
    }

    deinit {
        Log.window.debug("WindowManager deinit")
    }
    #endif
}
