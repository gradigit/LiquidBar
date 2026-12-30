// EventLoop.swift — Polling + per-panel display link coordination
//
// Two loops, separated concerns:
//   - Polling timer (adaptive): data — enumerate windows, detect changes, update retained state
//   - CADisplayLink (per panel): tick transient native animations only while active
//
// Both run on the main thread (RunLoop-based), inherently serialized.

import AppKit
import CWindowList
import QuartzCore

struct BarViewDataSnapshot: Equatable {
    let pinnedBundleSignature: Int
    let sharedSignature: Int
}

struct PendingWindowCloseState: Equatable {
    private(set) var deadlinesByWindowId: [UInt32: CFTimeInterval] = [:]

    var windowIds: Set<UInt32> {
        Set(deadlinesByWindowId.keys)
    }

    mutating func begin(
        windowId: UInt32,
        timeout: CFTimeInterval,
        now: CFTimeInterval = CACurrentMediaTime()
    ) {
        deadlinesByWindowId[windowId] = now + timeout
    }

    @discardableResult
    mutating func cancel(windowId: UInt32) -> Bool {
        deadlinesByWindowId.removeValue(forKey: windowId) != nil
    }

    @discardableResult
    mutating func expire(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        let previous = deadlinesByWindowId
        deadlinesByWindowId = deadlinesByWindowId.filter { _, deadline in
            deadline > now
        }
        return previous != deadlinesByWindowId
    }
}

private actor WindowCloseWorker {
    static let shared = WindowCloseWorker()

    func close(windowId: UInt32) -> Bool {
        AccessibilityService.closeWindow(windowId: windowId)
    }
}

@MainActor
final class EventLoop {
    struct VisibleReorderPlan: Equatable {
        let windowOrder: [UInt32]
        let appOrder: [String]
        let pinnedOrder: [String]
        let itemOrder: [String]
    }

    enum ThumbnailCaptureContext {
        case hoveredPreview
        case switcher
        case groupPreview
        case overflowShelf
        case prewarm

        var producer: WindowThumbnailService.ThumbnailProducer {
            switch self {
            case .hoveredPreview:
                return .interactive
            case .switcher:
                return .switcher
            case .groupPreview:
                return .groupPreview
            case .overflowShelf:
                return .overflowShelf
            case .prewarm:
                return .prewarm
            }
        }
    }

    private var pollTimer: Timer?
    private let windowManager: WindowManager
    private let windowListStabilizer = WindowListStabilizer(defaults: .standard)
    private let windowStateStore: WindowStateStore
    let panelManager: PanelManager
    private let renderer: NativeBarRenderer
    private let mouseTracker: MouseTracker
    private let iconCache: IconCache
    private let spacesService: SpacesService
    private let axObserverService: AXObserverService
    private let pluginManager: PluginManager
    private let providerRuntime: ProviderRuntime
    private let systemMetricsProvider: SystemMetricsProvider
    private let aiUsageIndicatorProvider: AIUsageIndicatorProvider
    private let thumbnailService: WindowThumbnailService
    private let windowLayoutMemoryService = WindowLayoutMemoryService()
    // AccessibilityService is all-static, no instance needed
    private var config: Config
    private var userState: UserState
    var onOpenPreferences: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?

    // Current-Space cache (full-screen handling). Keep Space reads off hot paths.
    private var cachedCurrentSpaceInfoByDisplay: [CGDirectDisplayID: SpacesService.CurrentSpaceInfo] = [:]

    // Render state
    private var currentItems: [TaskbarItem] = []
    private var renderedItemsByDisplay: [CGDirectDisplayID: [TaskbarItem]] = [:]
    private var lastWindowIdentityDiagnosticSignature = ""
    private var lastTaskbarItemIdentityDiagnosticSignature = ""
    private var lastTaskbarItemSnapshotDiagnosticSignatureByDisplay: [CGDirectDisplayID: String] = [:]
    private var pinnedBundleIdsByDisplay: [CGDirectDisplayID: Set<String>] = [:]
    /// The pins each bar shows, as last rendered.
    private var pinsByDisplay: [CGDirectDisplayID: [PinnedApp]] = [:]
    private var windowsHeldByPins = PinnedAppsComposer.Held()
    private var displayUUIDs: [CGDirectDisplayID: String] = [:]
    private var appNames: [String: String] = [:]
    /// Apps running now. Read only while there are pins, and again after a launch or quit.
    private var runningBundleIds: Set<String>?
    private let dockBadgeReader = DockBadgeReader()
    private let newWindowCommand = NewWindowCommand()
    private var newWindowCheck: DispatchWorkItem?
    private var pinBadges: [String: String] = [:]
    private var pinBadgesReadAt: CFAbsoluteTime = 0
    private var isReadingPinBadges = false
    nonisolated static let pinBadgeInterval: CFAbsoluteTime = 2
    private var lastBarViewDataSnapshotByDisplay: [CGDirectDisplayID: BarViewDataSnapshot] = [:]
    private var lastBarViewIdentityByDisplay: [CGDirectDisplayID: ObjectIdentifier] = [:]
    private var pendingWindowCloses = PendingWindowCloseState()
    private var loadedPlugins: [PluginManager.LoadedPlugin] = []
    private var pluginCustomItems: [CustomItem] = []
    private var pluginTiles: [PluginManager.LoadedPluginTile] = []
    private var windowPresentationKeyByWindowId: [UInt32: String] = [:]
    private var pluginCardPanel: PluginControlCardPanel?
    private var pluginCardTileId: String?
    private var pluginCardProviderId: String?
    private var pluginCardDisplayId: CGDirectDisplayID?
    /// Per-display expanded tab group id (if any).
    private var expandedTabGroupIdByDisplay: [CGDirectDisplayID: String] = [:]
    /// Per-display overlay panel for expanded tab groups.
    private var tabGroupOverlayByDisplay: [CGDirectDisplayID: TabGroupOverlayPanel] = [:]
    private var tabGroupHoverWorkItemByDisplay: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var tabGroupHoverCandidateGroupIdByDisplay: [CGDirectDisplayID: String] = [:]
    private var previewPanelByDisplay: [CGDirectDisplayID: WindowPreviewPanel] = [:]
    private var previewWorkItemByDisplay: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var previewHoveredWindowIdByDisplay: [CGDirectDisplayID: UInt32] = [:]
    private var groupPreviewPanelByDisplay: [CGDirectDisplayID: WindowGroupPreviewPanel] = [:]
    private var groupPreviewShowWorkItemByDisplay: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var groupPreviewHideWorkItemByDisplay: [CGDirectDisplayID: DispatchWorkItem] = [:]
    /// Bar-hover key (cleared when the cursor leaves the taskbar).
    private var groupPreviewHoveredKeyByDisplay: [CGDirectDisplayID: String] = [:]
    /// Active key for the currently visible preview panel content.
    private var groupPreviewActiveKeyByDisplay: [CGDirectDisplayID: String] = [:]
    /// Runtime ordering overrides for group-preview windows (mainly app groups).
    /// Tab-group order is persisted in `UserState`; this map is used for non-persistent groups.
    private var groupPreviewOrderByKey: [String: [UInt32]] = [:]
    private var groupPreviewPointerInsideByDisplay: [CGDirectDisplayID: Bool] = [:]
    private var groupPreviewAnchorRectByDisplay: [CGDirectDisplayID: CGRect] = [:]
    private var overflowShelfCaptureWorkItemByDisplay: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var overflowShelfWindowIdsByDisplay: [CGDirectDisplayID: [UInt32]] = [:]
    private var overflowShelfRequestedWindowIdsByDisplay: [CGDirectDisplayID: Set<UInt32>] = [:]
    private var overflowShelfRetriedWindowIdsByDisplay: [CGDirectDisplayID: Set<UInt32>] = [:]
    private var isBarHidden: Bool = false
    private var sidebarRevealUntilByDisplay: [CGDirectDisplayID: CFAbsoluteTime] = [:]
    private var sidebarPresentationByDisplay: [CGDirectDisplayID: SidebarPresentation] = [:]
    private var fullscreenRevealUntilByDisplay: [CGDirectDisplayID: CFAbsoluteTime] = [:]
    private var fullscreenManagedDisplayIds: Set<CGDirectDisplayID> = []
    private var fullscreenRevealedDisplayIds: Set<CGDirectDisplayID> = []
    private var fullscreenPriorSidebarPresentationByDisplay: [CGDirectDisplayID: SidebarPresentation] = [:]
    private var lastAXObserverStateCheck: CFAbsoluteTime = 0
    private var isAXObserverActive: Bool = false
    private let isAXQueriesDisabledByEnv: Bool = ProcessInfo.processInfo.environment["LIQUIDBAR_DISABLE_AX_QUERIES"] == "1"
    private let isSwitcherThumbnailPrewarmDisabledByEnv: Bool = EventLoop.envBool("LIQUIDBAR_DISABLE_SWITCHER_THUMBNAIL_PREWARM")
    private var axObserverRefreshWorkItem: DispatchWorkItem?

    // Focus cache (tabbed taskbar)
    private var cachedFocusInfo: FocusInfo = .none
    private var cachedFocusDisplayId: CGDirectDisplayID?
    /// The display the open switcher stays on: where the user was working when it opened.
    private var switcherDisplayId: CGDirectDisplayID?

    // Window tracking for adjustment
    private var knownWindowIds: Set<UInt32> = []
    private var lastWindowPositions: [UInt32: (x: Double, y: Double, w: Double, h: Double)] = [:]
    private var lastAdjustCheck: CFAbsoluteTime = 0
    private var pendingAXWindowAdjustmentCheck: Bool = false
    private var lastScreenParametersChangeAt: CFAbsoluteTime = 0

    // Memory monitoring
    private var memoryBaseline: Int = 0
    private var lastMemoryCheck: CFAbsoluteTime = 0
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    // Adaptive polling
    private var currentPollInterval: TimeInterval = 0.2
    // Lower base polling frequency; event notifications trigger immediate refreshes.
    private let idlePollInterval: TimeInterval = 0.2
    // Drag visuals are driven by the display link + mouse events; polling window state at
    // 60Hz while dragging can starve the main thread when AX/Spaces queries are enabled.
    // Event-first model with slow fallback polling for missed notifications.
    private var lastWindowActivity: CFTimeInterval = 0

    nonisolated static func pollCadence(
        quietSeconds: TimeInterval, observing: Bool, dragging: Bool, needsFastTick: Bool
    ) -> (tick: TimeInterval, fallback: TimeInterval) {
        if dragging { return (0.1, 0.8) }
        guard observing, quietSeconds >= 10, !needsFastTick else { return (0.2, 0.8) }
        return (0.5, 2)
    }
    private let axObserverFallbackRefreshInterval: CFAbsoluteTime = 8.0
    private var needsWindowRefresh: Bool = true
    private var lastWindowEnumerationAt: CFAbsoluteTime = 0

    // Space change
    private var spaceChangeObserver: NSObjectProtocol?
    private var workspaceAppObservers: [NSObjectProtocol] = []
    private let workspaceRefresh = WindowRefreshQueue()
    private let firstWindowRetry = WindowRefreshQueue()
    /// Separate from `firstWindowRetry` so app activation never cancels a pending Finder check.
    private let finderCreationRetry = WindowRefreshQueue()
    private var displayReconfigurationObserver: DisplayReconfigurationObserver?
    private var windowLayoutMemoryRestoreWorkItems: [DispatchWorkItem] = []
    private var lastWindowLayoutMemoryStableCaptureAt: CFAbsoluteTime = 0
    private var isWindowLayoutMemoryRestoreActive: Bool = false
    private var localEventMonitor: Any?
    private var hotkeyMonitor: HotkeyMonitor?
    private(set) var windowCommandService: WindowCommandService?
    private var windowOrderBook = WindowOrderBook()
    private var isWindowOrderBookLoaded = false
    private var lastWindowOrderExistenceCheckAt: CFAbsoluteTime = 0
    private var lastSpaceChangeAt: CFAbsoluteTime = 0
    private var spaceChangeToken: UInt64 = 0
    private var screenChangeToken: UInt64 = 0
    private var switcherPanel: WindowSwitcherPanel?
    private var switcherEntries: [WindowInfo] = []
    private var switcherMRUWindowIds: [UInt32] = []
    private var switcherSelectedIndex: Int = 0
    private var switcherCommitWorkItem: DispatchWorkItem?
    private var switcherThumbnailWorkItem: DispatchWorkItem?
    private var switcherPrewarmWorkItem: DispatchWorkItem?
    private var switcherFillWorkItem: DispatchWorkItem?
    private var switcherFillQueue: [(id: UInt32, size: CGSize)] = []
    /// Windows already tried, so an image dropped to save memory is not captured again.
    private var switcherFillTried: Set<UInt32> = []
    private struct PrewarmInputs: Equatable {
        let revision: UInt64
        let mru: [UInt32]
        let focused: UInt32?
        let display: UInt32?
        let layout: SwitcherLayoutStyle
        let glass: GlassStyle
    }
    private var completedPrewarmInputs: PrewarmInputs?
    private var deferredPrewarmInputs: PrewarmInputs?
    private var lastVisitedSwitcherWindow: UInt32?
    private var switcherPrewarmSignature: String = ""
    private var switcherPrewarmActivitySignature: String = ""
    private var lastSystemIndicatorDisplaySignature: Int?
    private var inactiveReasons: Set<Notification.Name> = []
    private var isPollingPausedWhileInactive: Bool { !inactiveReasons.isEmpty }
    nonisolated static let pollTimerToleranceFraction: Double = 0.2
    private var lastSwitcherPrewarmAt: CFAbsoluteTime = 0
    /// Focus/order/size churn re-runs prewarm at most this often. New or closed windows
    /// re-run it immediately.
    nonisolated static let switcherPrewarmActivityInterval: CFAbsoluteTime = 15.0
    private var switcherSelectionVisualUpdateScheduled = false
    private var pendingSwitcherSelectionVisualUpdate: (index: Int, token: UInt64)?
    private var switcherSession = SwitcherHotkeySession()
    private var lastSwitcherEndedAt: CFAbsoluteTime = 0
    // Keep ScreenCaptureKit refreshes out of quick Cmd-Tab traversal; cached/prewarmed
    // thumbnails are used immediately, and held sessions refresh after the overlay settles.
    private let switcherThumbnailStableDelay: TimeInterval = 0.45
    private let switcherPrewarmAfterCloseDelay: TimeInterval = 1.25

    #if DEBUG
    private var testControlObservers: [NSObjectProtocol] = []
    #endif

    nonisolated static func sharedBarViewDataSignature(
        userCustomItemIds: Set<String>,
        windowTabGroupsEnabled: Bool,
        tabGroups: [TabGroup],
        windowIdToGroupId: [UInt32: String]
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(windowTabGroupsEnabled)
        for id in userCustomItemIds.sorted() {
            hasher.combine(id)
        }
        hasher.combine(tabGroups.count)
        for group in tabGroups {
            hasher.combine(group.id)
            hasher.combine(group.name)
            hasher.combine(group.emoji)
            hasher.combine(group.colorHex)
            hasher.combine(group.windowIds.count)
            for windowId in group.windowIds {
                hasher.combine(windowId)
            }
        }
        hasher.combine(windowIdToGroupId.count)
        for (windowId, groupId) in windowIdToGroupId.sorted(by: { $0.key < $1.key }) {
            hasher.combine(windowId)
            hasher.combine(groupId)
        }
        return hasher.finalize()
    }

    nonisolated static func makeBarViewDataSnapshot(
        pinnedBundleIds: Set<String>,
        sharedSignature: Int
    ) -> BarViewDataSnapshot {
        var hasher = Hasher()
        hasher.combine(pinnedBundleIds.count)
        for bundleId in pinnedBundleIds.sorted() {
            hasher.combine(bundleId)
        }
        return BarViewDataSnapshot(
            pinnedBundleSignature: hasher.finalize(),
            sharedSignature: sharedSignature
        )
    }

    private nonisolated static func envBool(_ key: String) -> Bool {
        guard let raw = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        switch raw.lowercased() {
        case "1", "true", "yes", "y", "on":
            return true
        default:
            return false
        }
    }

    nonisolated static func shouldSynchronizeBarViewData(
        previous: BarViewDataSnapshot?,
        current: BarViewDataSnapshot,
        isNewBarView: Bool
    ) -> Bool {
        isNewBarView || previous != current
    }

    nonisolated static func makeFocusInfo(
        frontmostWindowId: UInt32?,
        windows: [WindowId: WindowInfo],
        tabGroupId: String?
    ) -> (info: FocusInfo, displayId: CGDirectDisplayID?) {
        guard let frontmostWindowId else {
            return (.none, nil)
        }

        guard let win = windows[WindowId(frontmostWindowId)] else {
            return (
                FocusInfo(windowId: frontmostWindowId, bundleId: nil, tabGroupId: tabGroupId),
                nil
            )
        }

        return (
            FocusInfo(windowId: frontmostWindowId, bundleId: win.bundleId.raw, tabGroupId: tabGroupId),
            CGDirectDisplayID(win.monitorId.raw)
        )
    }

    nonisolated static func updatedSwitcherMRUOrder(
        previous: [UInt32],
        focusedWindowId: UInt32?,
        liveWindowIds: Set<UInt32>,
        maxCount: Int = maxWindows
    ) -> [UInt32] {
        guard !liveWindowIds.isEmpty, maxCount > 0 else { return [] }

        var result: [UInt32] = []
        result.reserveCapacity(min(maxCount, liveWindowIds.count))
        var seen = Set<UInt32>()
        seen.reserveCapacity(min(maxCount, liveWindowIds.count))

        func append(_ raw: UInt32) {
            guard result.count < maxCount,
                  liveWindowIds.contains(raw),
                  seen.insert(raw).inserted else {
                return
            }
            result.append(raw)
        }

        if let focusedWindowId {
            append(focusedWindowId)
        }
        for raw in previous {
            append(raw)
        }
        return result
    }

    nonisolated static func orderedSwitcherWindows(
        windows: [WindowInfo],
        mruWindowIds: [UInt32]
    ) -> [WindowInfo] {
        guard !windows.isEmpty else { return [] }
        let windows = WindowLogicalIdentity.deduped(windows)

        var byId: [UInt32: WindowInfo] = [:]
        byId.reserveCapacity(windows.count)
        for window in windows where byId[window.id.raw] == nil {
            byId[window.id.raw] = window
        }

        var ordered: [WindowInfo] = []
        ordered.reserveCapacity(windows.count)
        for raw in mruWindowIds {
            guard let window = byId.removeValue(forKey: raw) else { continue }
            ordered.append(window)
        }

        for window in windows where byId[window.id.raw] != nil {
            ordered.append(window)
        }

        return ordered
    }

    nonisolated static func switcherCandidateWindows(
        windows: [WindowInfo],
        scope: SwitcherWindowScope,
        focusDisplayId: CGDirectDisplayID?
    ) -> [WindowInfo] {
        let scoped: [WindowInfo]
        switch scope {
        case .allDisplays:
            scoped = windows
        case .focusedDisplay:
            if let focusDisplayId {
                let filtered = windows.filter { $0.monitorId.raw == focusDisplayId }
                scoped = filtered.isEmpty ? windows : filtered
            } else {
                scoped = windows
            }
        }

        return WindowLogicalIdentity.deduped(scoped)
    }

    nonisolated static func initialSwitcherSelectedIndex(
        entries: [WindowInfo],
        focusedWindowId: UInt32?,
        initialDirection: Int
    ) -> Int {
        guard !entries.isEmpty else { return 0 }
        let direction = initialDirection < 0 ? -1 : 1
        if let focusedWindowId,
           let idx = entries.firstIndex(where: { $0.id.raw == focusedWindowId }) {
            return (idx + direction + entries.count) % entries.count
        }
        return direction < 0 ? entries.count - 1 : 0
    }

    nonisolated static let screenChangeRecoveryDelays: [TimeInterval] = [0.05, 0.18, 0.40, 0.85, 1.60, 3.20, 6.40, 10.0, 16.0, 24.0]
    nonisolated static let screenChangeAdjustmentSuppression = DisplayReconfigurationGate.defaultSuppressionDuration
    nonisolated static let windowLayoutMemoryRestoreDelays: [TimeInterval] = [6.0, 10.0, 16.0, 24.0, 36.0]
    nonisolated static let windowLayoutMemoryTopologyStableDuration: CFTimeInterval = 2.0
    nonisolated static let windowLayoutMemoryStableCaptureInterval: CFTimeInterval = 20.0
    nonisolated static let windowLayoutMemoryStableAfterScreenChangeDelay: CFTimeInterval = 12.0
    nonisolated static let displayBeginLiveCaptureMaxDelay: CFTimeInterval = 0.25
    nonisolated static let spaceChangeRecoveryDelays: [TimeInterval] = [0.15, 0.45, 1.00]

    nonisolated static func shouldSuppressWindowAdjustmentForScreenChange(
        now: CFAbsoluteTime,
        lastScreenChangeAt: CFAbsoluteTime,
        displayReconfigurationPending: Bool = false
    ) -> Bool {
        displayReconfigurationPending
            || (lastScreenChangeAt > 0
                && now - lastScreenChangeAt < screenChangeAdjustmentSuppression)
    }

    nonisolated static func shouldCaptureLayoutAtDisplayBegin(callbackDelay: CFTimeInterval) -> Bool {
        callbackDelay >= 0 && callbackDelay <= displayBeginLiveCaptureMaxDelay
    }

    nonisolated static func shouldCancelWindowLayoutMemoryRestoreForUserDrag(
        isRestoreActive: Bool,
        observedGeometryChangeWhilePrimaryButtonDown: Bool
    ) -> Bool {
        isRestoreActive && observedGeometryChangeWhilePrimaryButtonDown
    }

    nonisolated static func shouldRefreshWindowLayoutMemoryStableSnapshot(
        now: CFAbsoluteTime,
        lastCaptureAt: CFAbsoluteTime,
        lastScreenChangeAt: CFAbsoluteTime,
        isRestoreActive: Bool,
        isDragging: Bool
    ) -> Bool {
        guard !isRestoreActive, !isDragging else { return false }
        if lastCaptureAt > 0, now - lastCaptureAt < windowLayoutMemoryStableCaptureInterval {
            return false
        }
        if lastScreenChangeAt > 0, now - lastScreenChangeAt < windowLayoutMemoryStableAfterScreenChangeDelay {
            return false
        }
        return true
    }

    init(
        config: Config,
        renderer: NativeBarRenderer,
        panelManager: PanelManager
    ) {
        self.config = config
        self.renderer = renderer
        self.panelManager = panelManager
        self.windowManager = WindowManager()
        self.windowStateStore = WindowStateStore()
        self.mouseTracker = MouseTracker()
        self.iconCache = IconCache()
        self.spacesService = SpacesService()
        self.axObserverService = AXObserverService()
        self.pluginManager = PluginManager()
        self.providerRuntime = ProviderRuntime()
        self.systemMetricsProvider = SystemMetricsProvider()
        self.aiUsageIndicatorProvider = AIUsageIndicatorProvider()
        self.thumbnailService = WindowThumbnailService()
        self.userState = UserState.load()
        self.groupPreviewOrderByKey = self.userState.groupPreviewOrderByKey
        self.memoryBaseline = MemoryMonitor.getRSSBytes()
    }

    deinit {
        #if DEBUG
        print("[DEINIT] EventLoop")
        #endif
    }

    // MARK: - Start / Stop

    func start() {
        PerformanceMonitor.shared.apply(config: config)
        thumbnailService.applyMemoryPreset(config.previewMemoryPreset)
        if ProcessInfo.processInfo.environment["LIQUIDBAR_DISABLE_MOUSE_TRACKER"] != "1" {
            mouseTracker.start()
        }
        installMemoryPressureMonitor()
        startPollTimer(interval: idlePollInterval)
        aiUsageIndicatorProvider.onChange = { [weak self] in
            guard let self else { return }
            self.renderUI()
            self.panelManager.resumeAllDisplayLinks()
        }
        aiUsageIndicatorProvider.start(config: config)
        lastAXObserverStateCheck = CFAbsoluteTimeGetCurrent()
        scheduleAXObserverRefresh(delay: 1.50)

        reloadPlugins()
        panelManager.videoProbes.onConfirmation = { [weak self] in self?.scheduleWorkspaceRefresh(immediate: true) }
        windowManager.onDimmedWindowsChange = { [weak self] in self?.scheduleWorkspaceRefresh(immediate: true) }
        panelManager.fullscreenProbes.onConfirmation = { [weak self] in self?.scheduleWorkspaceRefresh(immediate: true) }
        configureWindowCommands()

        // Prime per-display Space state before the first render.
        refreshSpaceKeyCache(displayIds: panelManager.allDisplayIds)

        // Initial poll
        pollAndUpdate(forceRender: false)

        // Fade in panels after a brief delay so glass can attach to the compositor.
        showPanelsAfterDelay()

        // Observe space changes — three-finger swipe between desktops can leave
        // retained taskbar layers and the window list out of date.
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSpaceChange()
            }
        }
        installWorkspaceAppObservers()

        #if DEBUG
        installTestControl()
        #endif

        installLocalEventMonitor()
        configureSwitcherHotkey()
        configureDisplayReconfigurationObserver()

        Log.event.info("EventLoop started")
    }

    func stop() {
        panelManager.videoProbes.onConfirmation = nil
        windowManager.onDimmedWindowsChange = nil
        panelManager.fullscreenProbes.onConfirmation = nil
        panelManager.videoProbes.reset()
        panelManager.fullscreenProbes.reset()
        pollTimer?.invalidate()
        pollTimer = nil
        inactiveReasons.removeAll()
        if let obs = spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            spaceChangeObserver = nil
        }
        let workspaceNC = NSWorkspace.shared.notificationCenter
        for obs in workspaceAppObservers {
            workspaceNC.removeObserver(obs)
        }
        workspaceAppObservers.removeAll()
        workspaceRefresh.cancel()
        firstWindowRetry.cancel()
        finderCreationRetry.cancel()
        closeFollowUp.cancel()
        displayReconfigurationObserver?.stop()
        displayReconfigurationObserver = nil
        cancelWindowLayoutMemoryRestoreWorkItems()
        windowLayoutMemoryService.clear()

        #if DEBUG
        if !testControlObservers.isEmpty {
            let center = DistributedNotificationCenter.default()
            for obs in testControlObservers {
                center.removeObserver(obs)
            }
            testControlObservers.removeAll()
        }
        #endif

        mouseTracker.stop()
        axObserverService.stop()
        isAXObserverActive = false
        axObserverRefreshWorkItem?.cancel()
        axObserverRefreshWorkItem = nil
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        hotkeyMonitor?.unregister()
        hotkeyMonitor = nil
        windowCommandService?.configure(with: Config(windowCommandsEnabled: false))
        windowCommandService = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        aiUsageIndicatorProvider.stop()
        switcherPrewarmWorkItem?.cancel()
        switcherPrewarmWorkItem = nil
        switcherFillWorkItem?.cancel()
        switcherFillWorkItem = nil
        switcherFillQueue = []
        hideSwitcher(commitSelection: false)
        hidePluginCard()
        hideAllTabGroupOverlays()
        hideAllPreviews()
        lastBarViewDataSnapshotByDisplay.removeAll()
        lastBarViewIdentityByDisplay.removeAll()
        fullscreenRevealUntilByDisplay.removeAll()
        fullscreenManagedDisplayIds.removeAll()
        fullscreenRevealedDisplayIds.removeAll()
        fullscreenPriorSidebarPresentationByDisplay.removeAll()
        panelManager.destroyAllPanels()
        renderer.shutdown()
        Log.event.info("EventLoop stopped")
    }

    private func installMemoryPressureMonitor() {
        guard memoryPressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleMemoryPressure()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    private func handleMemoryPressure() {
        switcherFillQueue = []
        let summary = thumbnailService.trimForMemoryPressure()
        iconCache.clearCache()
        releaseHiddenOverlayImages()

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "memory_pressure",
            minIntervalSeconds: 0
        ) {
            "cache_entries=\(summary.cacheEntries) cache_bytes=\(summary.cacheBytes) last_good_entries=\(summary.lastGoodEntries) last_good_bytes=\(summary.lastGoodBytes) queued_thumbnails=\(summary.queuedRequests) inflight_thumbnails=\(summary.inFlightRequests) rss=\(MemoryMonitor.getRSSBytes())"
        }
    }

    private func installLocalEventMonitor() {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }

            if self.handleSwitcherLocalEvent(event) {
                return nil
            }

            switch event.type {
            case .keyDown:
                if event.keyCode == 53 { // Escape
                    self.hidePluginCard()
                    self.hideAllPreviews()
                    self.hideAllTabGroupOverlays()
                }

            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                handleSidebarPeekMouseDown(event)
                if self.pluginCardPanel?.isVisible == true {
                    let screenPoint = self.screenPointForEvent(event)
                    if self.pluginCardPanel?.frame.contains(screenPoint) != true {
                        self.hidePluginCard()
                    }
                }

            default:
                break
            }
            return event
        }
    }

    private func installWorkspaceAppObservers() {
        let workspaceNC = NSWorkspace.shared.notificationCenter
        let lifecycleNames: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ]
        let activityNames: [NSNotification.Name] = [
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification
        ]

        for name in lifecycleNames {
            let obs = workspaceNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let quitPid = name == NSWorkspace.didTerminateApplicationNotification
                    ? (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                    : nil
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let quitPid {
                        self.noteWindowDestroySources([quitPid])
                        self.startCloseWatch()
                    }
                    self.markWindowRefreshNeeded(invalidateCaches: true)
                    if self.isAXObserverActive && !self.isPollingPausedWhileInactive {
                        self.scheduleAXObserverRefresh(delay: 0.15)
                    }
                    self.scheduleWorkspaceRefresh(immediate: name == NSWorkspace.didLaunchApplicationNotification)
                    self.refreshRunningPins(quitPid: quitPid)
                }
            }
            workspaceAppObservers.append(obs)
        }

        for name in activityNames {
            // Activation only moves focus; it does not change per-app info, AX window
            // snapshots, or off-screen windows, so keep those caches (a single Cmd-Tab
            // posts both deactivate and activate). Hide/unhide still clears them.
            let invalidatesCaches = Self.workspaceActivityInvalidatesCaches(name)
            let obs = workspaceNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.markWindowRefreshNeeded(invalidateCaches: invalidatesCaches)
                    let activated = name == NSWorkspace.didActivateApplicationNotification
                    self?.scheduleWorkspaceRefresh(immediate: activated)
                    if activated { self?.retryFirstWindowIfNeeded() }
                }
            }
            workspaceAppObservers.append(obs)
        }

        // Nothing on the bar is visible while displays sleep or another user session
        // is active; stop the 5 Hz poll instead of waking the CPU for it.
        let pauseNames: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        let resumeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in pauseNames {
            let obs = workspaceNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pausePollingWhileInactive(reason: name)
                }
            }
            workspaceAppObservers.append(obs)
        }
        for (reason, name) in zip(pauseNames, resumeNames) {
            let obs = workspaceNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.resumePollingAfterInactive(reason: reason)
                }
            }
            workspaceAppObservers.append(obs)
        }
    }

    /// How long window adjustment may go without a trigger. With AX observers active,
    /// moves, resizes, and new windows already trigger it; the fallback only catches
    /// changes no event reported, so it can run much less often.
    nonisolated static func windowAdjustmentFallbackInterval(axObserverActive: Bool) -> CFAbsoluteTime {
        axObserverActive ? 10.0 : 2.0
    }

    nonisolated static func workspaceActivityInvalidatesCaches(_ name: NSNotification.Name) -> Bool {
        name != NSWorkspace.didActivateApplicationNotification
            && name != NSWorkspace.didDeactivateApplicationNotification
    }

    private func pausePollingWhileInactive(reason: Notification.Name) {
        guard inactiveReasons.insert(reason).inserted, inactiveReasons.count == 1 else { return }
        workspaceRefresh.cancel()
        firstWindowRetry.cancel()
        finderCreationRetry.cancel()
        closeFollowUp.cancel()
        axObserverRefreshWorkItem?.cancel()
        axObserverService.stop()
        isAXObserverActive = false
        switcherPrewarmWorkItem?.cancel()
        switcherPrewarmWorkItem = nil
        switcherFillWorkItem?.cancel()
        switcherFillWorkItem = nil
        switcherFillQueue = []
        invalidateThumbnailRequests(for: .prewarm)
        completedPrewarmInputs = nil
        deferredPrewarmInputs = nil
        switcherPrewarmSignature = ""
        panelManager.pauseAllDisplayLinks()
        pollTimer?.invalidate()
        pollTimer = nil
        Log.event.info("Paused polling while displays sleep or the session is inactive")
    }

    private func resumePollingAfterInactive(reason: Notification.Name) {
        guard inactiveReasons.remove(reason) != nil else { return }
        resumeIfNoLongerInactive()
    }

    /// A matching wake can be skipped (lid close, fast user switching). Never let a
    /// stale reason keep the bar frozen: drop reasons the live state contradicts.
    private func resumeIfNoLongerInactive() {
        inactiveReasons = Self.stillInactive(inactiveReasons, displaysAsleep: Self.allDisplaysAsleep(),
                                             sessionOnConsole: Self.sessionOnConsole())
        guard inactiveReasons.isEmpty, pollTimer == nil else { return }
        startPollTimer(interval: idlePollInterval)
        scheduleAXObserverRefresh(delay: 0.20)
        markWindowRefreshNeeded(invalidateCaches: true)
        pollAndUpdate(forceRender: true)
        panelManager.resumeAllDisplayLinks()
    }

    /// Reasons that still hold given the live state.
    nonisolated static func stillInactive(_ reasons: Set<Notification.Name>, displaysAsleep: Bool,
                                          sessionOnConsole: Bool) -> Set<Notification.Name> {
        reasons.filter { reason in
            switch reason {
            case NSWorkspace.screensDidSleepNotification: displaysAsleep
            case NSWorkspace.sessionDidResignActiveNotification: !sessionOnConsole
            default: true
            }
        }
    }

    nonisolated static func allDisplaysAsleep() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }

    nonisolated static func sessionOnConsole() -> Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return (info[kCGSessionOnConsoleKey as String] as? Bool) ?? true
    }

    /// Called on display changes, which also follow a wake whose notification was missed.
    private func resumeIfStillPausedWithoutCause() {
        guard !inactiveReasons.isEmpty else { return }
        resumeIfNoLongerInactive()
    }

    // Activation can precede the first surface, before the app has an AX
    // observer. Retry once only while that foreground app still has no window.
    private func retryFirstWindowIfNeeded() {
        firstWindowRetry.cancel()
        guard !isPollingPausedWhileInactive,
              let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
              let bundle = app.bundleIdentifier, !config.isBlacklisted(bundle),
              !windowStateStore.windows.values.contains(where: { $0.bundleId.raw == bundle }) else { return }
        let pid = app.processIdentifier
        firstWindowRetry.schedule(after: 0.08) { [weak self] in
            guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !self.windowStateStore.windows.values.contains(where: { $0.bundleId.raw == bundle }) else { return }
            self.scheduleWorkspaceRefresh(immediate: true)
        }
    }

    // Finder often remains frontmost while opening another folder. An AX
    // creation can arrive before WindowServer publishes the new surface.
    // One delayed check covers that race without a recurring inventory scan.
    private func retryFinderCreationIfNeeded(_ batch: AXObserverService.EventBatch) {
        guard batch.reasons.contains(.windowCreated), !isPollingPausedWhileInactive,
              let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.finder",
              batch.sourcePids.contains(app.processIdentifier), !config.isBlacklisted("com.apple.finder") else { return }
        let previous = knownWindowIds
        let pid = app.processIdentifier
        finderCreationRetry.schedule(after: 0.035) { [weak self] in
            guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  Self.needsFinderRetry(previous: previous, current: self.windowStateStore.windows.values) else { return }
            self.scheduleWorkspaceRefresh(immediate: true)
        }
    }

    nonisolated static func needsFinderRetry(previous: Set<UInt32>, current: some Sequence<WindowInfo>) -> Bool {
        !current.contains { $0.bundleId.raw == "com.apple.finder" && !previous.contains($0.id.raw) }
    }

    private func scheduleWorkspaceRefresh(immediate: Bool = false) {
        guard !isPollingPausedWhileInactive else { return }
        markWindowRefreshNeeded(invalidateCaches: false)
        workspaceRefresh.schedule(after: immediate ? 0 : 0.03) { [weak self] in
            guard let self, self.needsWindowRefresh else { return }
            self.pollAndUpdate(forceRender: false)
        }
    }

    private func markWindowRefreshNeeded(invalidateCaches: Bool) {
        needsWindowRefresh = true
        if invalidateCaches {
            windowManager.invalidateEnumerationCaches()
        }
    }

    private func hiddenRunningBundleIdsForMissingWindows(observedWindowIds: Set<UInt32>) -> Set<String> {
        guard config.showHiddenApps else { return [] }

        let missingBundles = Set(windowStateStore.getWindows().compactMap { window -> String? in
            observedWindowIds.contains(window.id.raw) ? nil : window.bundleId.raw
        })
        guard !missingBundles.isEmpty else { return [] }

        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.isHidden,
                  let bundleId = app.bundleIdentifier,
                  missingBundles.contains(bundleId) else {
                return nil
            }
            return bundleId
        })
    }

    // MARK: - Polling Timer

    private func startPollTimer(interval: TimeInterval) {
        pollTimer?.invalidate()
        currentPollInterval = interval
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollAndUpdate(forceRender: false)
            }
        }
        // Lets macOS coalesce this wakeup with others instead of firing on the exact edge.
        timer.tolerance = interval * Self.pollTimerToleranceFraction
        pollTimer = timer
    }

    private var lastResourcePointer: NSPoint?
    private var lastApproachCapture: CFTimeInterval = -.infinity

    nonisolated static func approachingBar(_ frame: NSRect, from previous: NSPoint, to point: NSPoint) -> Bool {
        guard !frame.contains(point), frame.insetBy(dx: -60, dy: -60).contains(point) else { return false }
        if frame.width >= frame.height {
            return point.x >= frame.minX && point.x < frame.maxX &&
                abs(point.y - frame.midY) + 12 < abs(previous.y - frame.midY)
        }
        return point.y >= frame.minY && point.y < frame.maxY &&
            abs(point.x - frame.midX) + 12 < abs(previous.x - frame.midX)
    }

    private func preparePreview(at point: NSPoint, from previous: NSPoint, now: CFTimeInterval) {
        guard now - lastApproachCapture >= 2, switcherPanel?.isVisible != true,
              !isSwitcherThumbnailPrewarmDisabledByEnv, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        for panel in panelManager.allPanels where Self.approachingBar(panel.frame, from: previous, to: point) {
            guard let id = panel.barView.approachingWindow(at: point),
                  let window = windowStateStore.windows[id], !window.isHidden, !window.isMinimized,
                  let screen = panel.screen else { continue }
            let aspect = WindowSwitcherPanel.aspectRatio(for: window.bounds)
            let size = CGSize(width: min(520, max(100, 180 * aspect)), height: 180)
            if thumbnailService.prepareIfMissing(windowId: id.raw, size: size, scale: screen.backingScaleFactor) {
                lastApproachCapture = now
            }
            return
        }
    }
    private func pollAndUpdate(forceRender: Bool) {
        guard !isPollingPausedWhileInactive else { return }
        autoreleasepool {
            let pollStart = CACurrentMediaTime()

            // Adaptive polling: switch interval based on drag state
            let isDragging = MouseTracker.isDragging
            if !isDragging { windowCommandService?.zones.recoverMissedStart() }
            let resources = config.systemIndicatorsEnabled && (config.systemIndicatorCpuEnabled || config.systemIndicatorRamEnabled)
            if !isDragging, resources || config.previewsEnabled {
                let pointer = NSEvent.mouseLocation
                if pointer != lastResourcePointer {
                    if config.previewsEnabled, let previous = lastResourcePointer {
                        preparePreview(at: pointer, from: previous, now: pollStart)
                    }
                    lastResourcePointer = pointer
                    if resources {
                        for panel in panelManager.allPanels { panel.barView.prepareResourceHover(at: pointer) }
                    }
                }
            }
            if forceRender || needsWindowRefresh || isDragging { lastWindowActivity = pollStart }
            let cadence = Self.pollCadence(
                quietSeconds: pollStart - lastWindowActivity,
                observing: axObserverService.hasInstalledObservers,
                dragging: isDragging,
                needsFastTick: config.taskbarPosition.isVertical
                    || (config.showBarInFullscreen && !panelManager.appFullscreenDisplayIds.isEmpty)
                    || (config.systemIndicatorsEnabled && config.systemIndicatorRefreshIntervalMs < 1000)
            )
            let targetInterval = cadence.tick
            if abs(currentPollInterval - targetInterval) > 0.001 {
                startPollTimer(interval: targetInterval)
            }

            // CGWindowList calls can stall briefly during Spaces transitions. Avoid
            // invoking them in the immediate post-switch window; handleSpaceChange()
            // already schedules a burst of delayed polls for recovery.
            let now = CFAbsoluteTimeGetCurrent()
            let sidebarGeometryChanged = updateSidebarPeekVisibility(now: now)
            if sidebarGeometryChanged {
                // Renderer panel metrics were resized; repopulate current items immediately
                // so sidebars do not appear blank between polling cycles.
                renderUI()
                panelManager.resumeAllDisplayLinks()
            }
            updateFullscreenBarVisibility(now: now)
            refreshPinBadges(now: now)
            if now - lastAXObserverStateCheck > axObserverFallbackRefreshInterval {
                scheduleAXObserverRefresh(delay: 0.20)
                lastAXObserverStateCheck = now
            }
            if now - lastSpaceChangeAt < 0.12 {
                maybeCheckMemory(now: now)
                recordPollResult(
                    pollStart: pollStart,
                    now: now,
                    enumerated: false,
                    reason: "space_guard",
                    windowCount: currentItems.count,
                    forceRender: forceRender,
                    isDragging: isDragging
                )
                return
            }

            let fallbackDue = (now - lastWindowEnumerationAt) >= cadence.fallback || now < lastWindowEnumerationAt
            let eventDrivenDue = needsWindowRefresh
            let shouldEnumerate = forceRender || isDragging || eventDrivenDue || fallbackDue
            if !shouldEnumerate {
                let metricsRefreshed = refreshSystemMetricsIfNeeded(now: now)
                if metricsRefreshed {
                    renderUI()
                    panelManager.resumeAllDisplayLinks()
                }
                maybeCheckMemory(now: now)
                recordPollResult(
                    pollStart: pollStart,
                    now: now,
                    enumerated: false,
                    reason: metricsRefreshed ? "metrics" : "idle_skip",
                    windowCount: currentItems.count,
                    forceRender: forceRender,
                    isDragging: isDragging
                )
                return
            }

            needsWindowRefresh = false
            lastWindowEnumerationAt = now

            // Enumerate windows
            let observedWindows = PerformanceMonitor.shared.measureSegment(
                "window_enumeration",
                thresholdMs: 80.0
            ) {
                windowManager.enumerate(config: config)
            }
            // One on-screen WindowServer list per enumeration, shared by fullscreen
            // suppression and window adjustment below.
            let onScreenWindowList = windowManager.takeFullscreenWindowListSnapshot()
            let previouslyHidden = panelManager.fullscreenSuppressedDisplayIds
            let fullscreenObservation = PerformanceMonitor.shared.measureSegment(
                "fullscreen_suppression",
                thresholdMs: 40.0
            ) {
                panelManager.reconcileFullscreenWindowSuppression(
                    windows: observedWindows,
                    windowServerSnapshot: onScreenWindowList,
                    config: config,
                    renderer: renderer
                )
            }
            windowListStabilizer.forget(windowManager.noteFullscreen(
                observedWindows, proven: panelManager.provenFullscreenWindows))
            updateFullscreenBarVisibility(now: now)

            for id in panelManager.fullscreenSuppressedDisplayIds.subtracting(previouslyHidden) {
                if pluginCardDisplayId == id { hidePluginCard() }
                hideTabGroupOverlay(displayId: id)
                if groupPreviewActiveKeyByDisplay[id] != nil { hideGroupPreview(displayId: id, immediate: true) }
            }

            // Fullscreen is a presentation of this desktop, even when its bar is hidden.
            var retainedDisplayIds = fullscreenObservation.coveredDisplayIds
                .union(panelManager.nativeFullscreenDisplays)
            // A notched display may need an asynchronous AX confirmation.
            // Keep rows during that gap without suppressing the bar itself.
            if now - lastSpaceChangeAt < 1.25 {
                retainedDisplayIds.formUnion(panelManager.fullscreenProbes.pending)
            }
            windowListStabilizer.rememberDesktop(observedWindows, displays: panelManager.allDisplayIds,
                excluding: retainedDisplayIds.union(panelManager.fullscreenProbes.undecided), now: now)
            // Restore saved desktops only where they can appear on an accessible bar, but
            // validate every retained row: the switcher lists them even when a bar is hidden.
            let visibleInventory = config.windowDisplayMode == .allWindows
                ? retainedDisplayIds : retainedDisplayIds.subtracting(panelManager.fullscreenSuppressedDisplayIds)
            var existingRetainedWindowIds: Set<UInt32>?
            if !retainedDisplayIds.isEmpty {
                var ids = visibleInventory.isEmpty ? [] : windowListStabilizer.desktopWindowIds(on: visibleInventory) { display, owners in
                    windowManager.restoreDesktop(display: display, owners: owners)
                }
                ids.formUnion(windowListStabilizer.retainedWindowIds(on: retainedDisplayIds))
                for window in windowStateStore.getWindows() where retainedDisplayIds.contains(window.monitorId.raw) {
                    ids.insert(window.id.raw)
                }
                existingRetainedWindowIds = PerformanceMonitor.shared.measureSegment(
                    "fullscreen_inventory_validation", thresholdMs: 20.0
                ) {
                    windowManager.existingWindowIds(in: ids)
                }
            }
            let windows = windowManager.fullscreenPages.adding(to: windowListStabilizer.stabilize(
                observed: observedWindows,
                retainingInventoryOnDisplayIds: retainedDisplayIds,
                existingWindowIds: existingRetainedWindowIds
            ), showHidden: config.showHiddenApps)
            let observedWindowsForDiagnostics = windows

            // Detect new and moved windows
            let observedWindowIds = Set(windows.map { $0.id.raw })
            let added = observedWindowIds.subtracting(knownWindowIds)
            let hasNewWindows = !added.isEmpty
            // Reconciliation below records new slots. Check the previous order
            // first so a returning Space, tab or minimized item keeps its slot.
            let canAnimate = !isDragging && now - lastSpaceChangeAt > 0.6
                && now - lastScreenParametersChangeAt > 0.6
            let opening = canAnimate && isWindowOrderBookLoaded && hasNewWindows
                ? Self.openingWindows(added: added, order: windowOrderBook.order, windows: windows) : []
            let hasMovedWindows = checkForMovedWindows(windows)
            let hiddenBundleIds = hiddenRunningBundleIdsForMissingWindows(observedWindowIds: observedWindowIds)

            // Update state
            let (changed, restoredOrderChanged) = PerformanceMonitor.shared.measureSegment(
                "window_state_update"
            ) {
                let changed = windowStateStore.update(
                    windows: windows,
                    config: config,
                    hiddenBundleIds: hiddenBundleIds,
                    excludedHiddenWindowIds: pendingWindowCloses.windowIds
                )
                // Keep each window's slot while it is out of view (other Space, background
                // tab, reconnecting display) and apply the user's order to the live set.
                reconcileWindowOrderBook(liveWindows: windowStateStore.getWindows(), now: now)
                let restoredOrderChanged = windowStateStore.applyPreferredWindowOrder(windowOrderBook.order)
                // An empty list is a failed read or a locked screen, not a closed desktop.
                let shown = windowStateStore.getWindows().filter { !$0.isHidden && !$0.isMinimized }.map(\.id.raw)
                userState.updateWindowOrder(windowOrderBook.order, shown: shown.isEmpty ? nil : shown)
                return (changed, restoredOrderChanged)
            }
            let liveWindowIds = Set(windowStateStore.windows.keys.map(\.raw))
            // WindowServer can report a closing surface as absent and then briefly
            // return it on a later poll. Keep the close tombstone through the settle
            // window so that stale surface cannot animate back into the bar.
            let pendingWindowClosesChanged = pendingWindowCloses.expire()
            if pendingWindowClosesChanged { windowManager.recheckFullscreenPages() }
            recordWindowIdentityDiagnostics(
                observed: observedWindowsForDiagnostics,
                state: windowStateStore.getWindows()
            )
            syncThumbnailLifecycleToLiveWindowIds(liveWindowIds)

            let focusChanged = updateCachedFocusIfNeeded(frontmostWindowId: windowManager.lastFrontmostWindowId)
            let metricsRefreshed = refreshSystemMetricsIfNeeded(now: now)
            let inventoryChanged = changed
                || restoredOrderChanged
                || pendingWindowClosesChanged
                || forceRender
                || focusChanged
            if inventoryChanged || hasMovedWindows { lastWindowActivity = pollStart }
            let shouldRender = inventoryChanged || metricsRefreshed

            if shouldRender {
                if changed, canAnimate, !knownWindowIds.isSubset(of: liveWindowIds) {
                    let missing = knownWindowIds.subtracting(liveWindowIds).subtracting(pendingWindowCloses.windowIds)
                    // A missing bar item can still exist on another Space or in
                    // the Dock. Only animate a verified removal, once per bar.
                    renderClosingWindows(missing, verifySince: now)
                } else if changed, !opening.isEmpty, NativeBarView.itemMotionEnabled {
                    let transitions = panelManager.allPanels.filter { $0.isVisible }.map {
                        $0.barView.prepareOpen(in: opening)
                    }
                    renderUI()
                    for transition in transitions { transition(config.animationProfile) }
                } else {
                    renderUI()
                }
            }
            scheduleSwitcherPrewarm()

            // Update known state
            knownWindowIds = liveWindowIds
            // Only windows WindowServer really listed on screen. The store also retains
            // windows behind fullscreen apps and during Space transitions.
            onScreenBarWindowIds = liveWindowIds.intersection(windowManager.lastOnScreenWindowIds)
            updateWindowPositions(windows)
            maybeRefreshWindowLayoutMemoryStableSnapshot(now: now, observedWindowCount: windows.count)

            // Window adjustment
            if config.adjustWindowsForTaskbar, AXIsProcessTrusted() {
                let isUserDragActive = MouseTracker.isUserDragActive
                let suppressForScreenChange = Self.shouldSuppressWindowAdjustmentForScreenChange(
                    now: now,
                    lastScreenChangeAt: lastScreenParametersChangeAt,
                    displayReconfigurationPending: DisplayReconfigurationGate.shared.isSuppressed()
                )
                if suppressForScreenChange {
                    pendingAXWindowAdjustmentCheck = false
                }
                if isWindowLayoutMemoryRestoreActive {
                    pendingAXWindowAdjustmentCheck = false
                }
                let movedTrigger = hasMovedWindows && (now - lastAdjustCheck > 0.80)
                let axEventTrigger = pendingAXWindowAdjustmentCheck && (now - lastAdjustCheck > 0.20)
                let shouldAdjust = !suppressForScreenChange
                    && !isWindowLayoutMemoryRestoreActive
                    && !isDragging
                    && !isUserDragActive
                    && (hasNewWindows || movedTrigger || axEventTrigger
                        || (now - lastAdjustCheck > Self.windowAdjustmentFallbackInterval(axObserverActive: isAXObserverActive)))
                    // Avoid running heavy AX mutations while Spaces are transitioning.
                    && (now - lastSpaceChangeAt > 0.6)
                    && !windows.isEmpty
                if shouldAdjust {
                    PerformanceMonitor.shared.measureSegment(
                        "adjust_windows",
                        thresholdMs: 120.0
                    ) {
                        pendingAXWindowAdjustmentCheck = false
                        adjustWindows(onScreenWindowList: onScreenWindowList)
                    }
                    lastAdjustCheck = now
                }
            }

            maybeCheckMemory(now: now)
            recordPollResult(
                pollStart: pollStart,
                now: now,
                enumerated: true,
                reason: forceRender ? "force" : (isDragging ? "drag" : (eventDrivenDue ? "event" : "fallback")),
                windowCount: windows.count,
                forceRender: forceRender,
                isDragging: isDragging
            )
        }
    }

    private func recordPollResult(
        pollStart: CFTimeInterval,
        now: CFAbsoluteTime,
        enumerated: Bool,
        reason: String,
        windowCount: Int,
        forceRender: Bool,
        isDragging: Bool
    ) {
        let durationMs = (CACurrentMediaTime() - pollStart) * 1000.0
        recordPollDiagnostic(
            now: now,
            durationMs: durationMs,
            enumerated: enumerated,
            reason: reason,
            windowCount: windowCount,
            forceRender: forceRender,
            isDragging: isDragging
        )
        PerformanceMonitor.shared.recordPoll(
            durationMs: durationMs,
            enumerated: enumerated,
            reason: reason,
            windowCount: windowCount
        )
    }

    private func recordPollDiagnostic(
        now: CFAbsoluteTime,
        durationMs: Double,
        enumerated: Bool,
        reason: String,
        windowCount: Int,
        forceRender: Bool,
        isDragging: Bool
    ) {
        guard PerformanceMonitor.shared.isDevDiagnosticsEnabled else { return }

        let spaceAgeMs: Double = lastSpaceChangeAt > 0
            ? max(0, (now - lastSpaceChangeAt) * 1000.0)
            : -1
        let screenAgeMs: Double = lastScreenParametersChangeAt > 0
            ? max(0, (now - lastScreenParametersChangeAt) * 1000.0)
            : -1
        let adjustmentSuppressed = Self.shouldSuppressWindowAdjustmentForScreenChange(
            now: now,
            lastScreenChangeAt: lastScreenParametersChangeAt
        )
        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "poll_state"
        ) {
            let rss = MemoryMonitor.getRSSBytes()
            let thumbnails = thumbnailService.memorySummary()
            let axTrusted = AXIsProcessTrusted()
            return "reason=\(reason) duration_ms=\(Self.fmt2(durationMs)) enumerated=\(enumerated ? 1 : 0) force=\(forceRender ? 1 : 0) dragging=\(isDragging ? 1 : 0) windows=\(max(0, windowCount)) items=\(currentItems.count) displays=\(panelManager.allPanels.count) poll_interval_ms=\(Self.fmt2(currentPollInterval * 1000.0)) space_age_ms=\(Self.fmt2(spaceAgeMs)) screen_age_ms=\(Self.fmt2(screenAgeMs)) adjust_suppressed=\(adjustmentSuppressed ? 1 : 0) ax_active=\(isAXObserverActive ? 1 : 0) ax_trusted=\(axTrusted ? 1 : 0) metrics=\(config.systemIndicatorsEnabled ? 1 : 0) adjust=\(config.adjustWindowsForTaskbar ? 1 : 0) bar_hidden=\(isBarHidden ? 1 : 0) \(panelManager.visibilityDiagnosticSummary()) rss=\(rss) thumbnail_cache_entries=\(thumbnails.cacheEntries) thumbnail_cache_bytes=\(thumbnails.cacheBytes) thumbnail_last_good_entries=\(thumbnails.lastGoodEntries) thumbnail_last_good_bytes=\(thumbnails.lastGoodBytes) thumbnail_queued=\(thumbnails.queuedRequests) thumbnail_inflight=\(thumbnails.inFlightRequests)"
        }
    }

    private func recordWindowIdentityDiagnostics(observed: [WindowInfo], state: [WindowInfo]) {
        guard PerformanceMonitor.shared.isDevDiagnosticsEnabled else { return }

        let observedDetails = Self.windowDuplicateDiagnostics(windows: observed)
        let stateDetails = Self.windowDuplicateDiagnostics(windows: state)

        guard !observedDetails.isEmpty || !stateDetails.isEmpty else {
            lastWindowIdentityDiagnosticSignature = ""
            return
        }

        let signature = "observed=\(observedDetails)|state=\(stateDetails)"
        guard signature != lastWindowIdentityDiagnosticSignature else { return }
        lastWindowIdentityDiagnosticSignature = signature

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "window_identity_duplicates",
            minIntervalSeconds: 1.0
        ) {
            "observed=[\(observedDetails)] state=[\(stateDetails)]"
        }
    }

    private func recordTaskbarItemIdentityDiagnostics(displayIds: [CGDirectDisplayID]) {
        guard PerformanceMonitor.shared.isDevDiagnosticsEnabled else { return }

        let details = Self.taskbarItemDuplicateDiagnostics(
            items: currentItems,
            displayIds: displayIds,
            windowDisplayMode: config.windowDisplayMode
        )

        guard !details.isEmpty else {
            lastTaskbarItemIdentityDiagnosticSignature = ""
            return
        }

        guard details != lastTaskbarItemIdentityDiagnosticSignature else { return }
        lastTaskbarItemIdentityDiagnosticSignature = details

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "taskbar_item_identity_duplicates",
            minIntervalSeconds: 1.0
        ) {
            details
        }
    }

    private func recordTaskbarItemSnapshotDiagnostics(displayIds: [CGDirectDisplayID]) {
        guard PerformanceMonitor.shared.isDevDiagnosticsEnabled else { return }

        let activeDisplayIds = Set(displayIds)
        lastTaskbarItemSnapshotDiagnosticSignatureByDisplay = lastTaskbarItemSnapshotDiagnosticSignatureByDisplay
            .filter { activeDisplayIds.contains($0.key) }

        for displayId in displayIds {
            let details = Self.taskbarItemSnapshotDiagnostics(
                displayId: displayId,
                items: currentItems,
                windowDisplayMode: config.windowDisplayMode
            )

            guard !details.isEmpty else {
                lastTaskbarItemSnapshotDiagnosticSignatureByDisplay.removeValue(forKey: displayId)
                continue
            }

            guard details != lastTaskbarItemSnapshotDiagnosticSignatureByDisplay[displayId] else { continue }
            lastTaskbarItemSnapshotDiagnosticSignatureByDisplay[displayId] = details

            // Per-item lines share the snapshot's throttle; otherwise every title
            // change (e.g. a terminal spinner) logs one line per window.
            let items = currentItems
            let windowDisplayMode = config.windowDisplayMode
            PerformanceMonitor.shared.recordDiagnosticSnapshot(
                "taskbar_item_snapshot.\(displayId)",
                minIntervalSeconds: 2.0
            ) {
                Self.logTaskbarItemSnapshotItems(
                    displayId: displayId,
                    items: items,
                    windowDisplayMode: windowDisplayMode
                )
                return details
            }
        }
    }

    private static func windowDuplicateDiagnostics(windows: [WindowInfo]) -> String {
        guard windows.count > 1 else { return "" }

        var pairs: [String] = []
        for lhsIndex in windows.indices {
            for rhsIndex in windows.index(after: lhsIndex)..<windows.endIndex {
                let lhs = windows[lhsIndex]
                let rhs = windows[rhsIndex]
                guard areSuspiciousWindowDuplicates(lhs, rhs) else { continue }

                pairs.append("\(formatWindowDiagnostic(lhs)) <-> \(formatWindowDiagnostic(rhs))")
                if pairs.count >= 8 { return pairs.joined(separator: " | ") + " | truncated=1" }
            }
        }

        return pairs.joined(separator: " | ")
    }

    private static func taskbarItemDuplicateDiagnostics(
        items: [TaskbarItem],
        displayIds: [CGDirectDisplayID],
        windowDisplayMode: WindowDisplayMode
    ) -> String {
        guard items.count > 1 else { return "" }

        var perDisplayPairs: [String] = []
        for displayId in displayIds {
            let panelItems = itemsForDiagnosticDisplay(
                displayId,
                items: items,
                windowDisplayMode: windowDisplayMode
            )
            let windows = panelItems.compactMap(TaskbarWindowDiagnostic.init(item:))
            guard windows.count > 1 else { continue }

            var pairs: [String] = []
            for lhsIndex in windows.indices {
                for rhsIndex in windows.index(after: lhsIndex)..<windows.endIndex {
                    let lhs = windows[lhsIndex]
                    let rhs = windows[rhsIndex]
                    guard areSuspiciousTaskbarDuplicates(lhs, rhs, displayId: UInt32(displayId)) else {
                        continue
                    }

                    pairs.append("\(formatTaskbarWindowDiagnostic(lhs)) <-> \(formatTaskbarWindowDiagnostic(rhs))")
                    if pairs.count >= 6 { break }
                }
                if pairs.count >= 6 { break }
            }

            if !pairs.isEmpty {
                perDisplayPairs.append("display=\(displayId) pairs=[\(pairs.joined(separator: " | "))]")
            }
            if perDisplayPairs.count >= 4 { break }
        }

        return perDisplayPairs.joined(separator: " ")
    }

    private static func taskbarItemSnapshotDiagnostics(
        displayId: CGDirectDisplayID,
        items: [TaskbarItem],
        windowDisplayMode: WindowDisplayMode
    ) -> String {
        guard !items.isEmpty else { return "" }

        let panelItems = itemsForDiagnosticDisplay(
            displayId,
            items: items,
            windowDisplayMode: windowDisplayMode
        )
        let windows = panelItems.compactMap(TaskbarWindowDiagnostic.init(item:))
        guard !windows.isEmpty else { return "" }

        let formatted = windows
            .prefix(48)
            .map(formatTaskbarWindowDiagnostic)
            .joined(separator: ";")
        let truncated = windows.count > 48 ? ";truncated=1" : ""
        return "display=\(displayId) windows=[\(formatted)\(truncated)]"
    }

    private static func logTaskbarItemSnapshotItems(
        displayId: CGDirectDisplayID,
        items: [TaskbarItem],
        windowDisplayMode: WindowDisplayMode
    ) {
        let panelItems = itemsForDiagnosticDisplay(
            displayId,
            items: items,
            windowDisplayMode: windowDisplayMode
        )
        for (index, item) in panelItems.enumerated() {
            guard let window = TaskbarWindowDiagnostic(item: item) else { continue }
            Log.perf.info(
                "diag name=taskbar_item_snapshot_item display=\(displayId) index=\(index) \(formatTaskbarWindowDiagnostic(window), privacy: .public)"
            )
        }
    }

    private static func itemsForDiagnosticDisplay(
        _ displayId: CGDirectDisplayID,
        items: [TaskbarItem],
        windowDisplayMode: WindowDisplayMode
    ) -> [TaskbarItem] {
        switch windowDisplayMode {
        case .perDisplay:
            return items.filter { item in
                if let sid = item.screenId { return sid == displayId }
                return true
            }
        case .allWindows:
            return items.filter { item in
                if case .pinnedApp(_, let sid, _) = item {
                    return sid == displayId
                }
                if case .pluginTile(_, _, _, _, _, let sid) = item {
                    return sid == displayId
                }
                if case .launcher(let sid) = item {
                    return sid == displayId
                }
                if case .tabGroup(_, _, _, _, _, _, _, let sid) = item {
                    return sid == displayId
                }
                return true
            }
        }
    }

    private static func areSuspiciousWindowDuplicates(_ lhs: WindowInfo, _ rhs: WindowInfo) -> Bool {
        guard lhs.id != rhs.id,
              sameBundleFamily(lhs.bundleId.raw, rhs.bundleId.raw),
              lhs.monitorId == rhs.monitorId else {
            return false
        }

        let lhsTitle = normalizedDiagnosticTitle(title: lhs.title, appName: lhs.appName)
        let rhsTitle = normalizedDiagnosticTitle(title: rhs.title, appName: rhs.appName)
        if !lhsTitle.isEmpty, lhsTitle == rhsTitle {
            return true
        }

        let lhsLowInfo = isLowInformationDiagnosticTitle(title: lhs.title, appName: lhs.appName, otherAppName: rhs.appName)
        let rhsLowInfo = isLowInformationDiagnosticTitle(title: rhs.title, appName: rhs.appName, otherAppName: lhs.appName)
        guard lhsLowInfo || rhsLowInfo else { return false }

        return overlapRatio(lhs.bounds, rhs.bounds) >= 0.70
    }

    private static func areSuspiciousTaskbarDuplicates(
        _ lhs: TaskbarWindowDiagnostic,
        _ rhs: TaskbarWindowDiagnostic,
        displayId: UInt32
    ) -> Bool {
        guard lhs.id != rhs.id,
              lhs.screenId == displayId,
              rhs.screenId == displayId,
              sameBundleFamily(lhs.bundleId, rhs.bundleId) else {
            return false
        }

        let lhsTitle = normalizedDiagnosticTitle(title: lhs.title, appName: lhs.appName)
        let rhsTitle = normalizedDiagnosticTitle(title: rhs.title, appName: rhs.appName)
        if !lhsTitle.isEmpty, lhsTitle == rhsTitle {
            return true
        }

        let lhsLowInfo = isLowInformationDiagnosticTitle(title: lhs.title, appName: lhs.appName, otherAppName: rhs.appName)
        let rhsLowInfo = isLowInformationDiagnosticTitle(title: rhs.title, appName: rhs.appName, otherAppName: lhs.appName)
        return lhsLowInfo || rhsLowInfo
    }

    private static func formatWindowDiagnostic(_ window: WindowInfo) -> String {
        "id=\(window.id.raw),bundle=\(safeDiagnosticText(window.bundleId.raw)),app=\(safeDiagnosticText(window.appName)),\(diagnosticTitleToken(window.title)),d=\(window.monitorId.raw),hidden=\(window.isHidden ? 1 : 0),min=\(window.isMinimized ? 1 : 0),bounds=\(formatBounds(window.bounds))"
    }

    private static func formatTaskbarWindowDiagnostic(_ window: TaskbarWindowDiagnostic) -> String {
        "id=\(window.id),bundle=\(safeDiagnosticText(window.bundleId)),app=\(safeDiagnosticText(window.appName)),\(diagnosticTitleToken(window.title)),hidden=\(window.isHidden ? 1 : 0),min=\(window.isMinimized ? 1 : 0)"
    }

    /// Window titles can contain private content (documents, terminal commands), and
    /// diagnostics are logged as public. Record only the length and a hash that is
    /// stable within this process (Hasher is randomly seeded per launch), which is
    /// enough to tell duplicate windows apart without revealing the text.
    nonisolated static func diagnosticTitleToken(_ title: String) -> String {
        guard !title.isEmpty else { return "title_len=0" }
        let hash = UInt32(truncatingIfNeeded: title.hashValue)
        return "title_len=\(title.count),title_h=\(String(hash, radix: 16))"
    }

    private static func formatBounds(_ bounds: WindowBounds) -> String {
        "\(Int(bounds.x.rounded())),\(Int(bounds.y.rounded())),\(Int(bounds.width.rounded())),\(Int(bounds.height.rounded()))"
    }

    private static func overlapRatio(_ lhs: WindowBounds, _ rhs: WindowBounds) -> Double {
        let minArea = max(1.0, min(
            max(0.0, lhs.width) * max(0.0, lhs.height),
            max(0.0, rhs.width) * max(0.0, rhs.height)
        ))
        return lhs.intersectionArea(with: rhs) / minArea
    }

    private static func normalizedDiagnosticTitle(title: String, appName: String) -> String {
        let text = title.isEmpty ? appName : title
        return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isLowInformationDiagnosticTitle(title: String, appName: String, otherAppName: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty { return true }

        let normalizedTitle = trimmedTitle.lowercased()
        return (!appName.isEmpty && normalizedTitle == appName.lowercased()) ||
            (!otherAppName.isEmpty && normalizedTitle == otherAppName.lowercased())
    }

    private static func sameBundleFamily(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let chromeBundle = "com.google.Chrome"
        let chromeAppPrefix = "com.google.Chrome.app."
        return (lhs == chromeBundle && rhs.hasPrefix(chromeAppPrefix)) ||
            (rhs == chromeBundle && lhs.hasPrefix(chromeAppPrefix))
    }

    private static func safeDiagnosticText(_ text: String) -> String {
        let trimmed = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: "_")
        let sanitized = collapsed.map { character -> Character in
            if character.isLetter || character.isNumber || character == "." || character == "-" || character == "_" || character == ":" {
                return character
            }
            return "_"
        }
        let value = String(sanitized)
        if value.isEmpty { return "_" }
        if value.count <= 80 { return value }
        return String(value.prefix(77)) + "..."
    }

    private struct TaskbarWindowDiagnostic {
        let id: UInt32
        let bundleId: String
        let title: String
        let appName: String
        let isHidden: Bool
        let isMinimized: Bool
        let screenId: UInt32

        init?(item: TaskbarItem) {
            guard case .window(let id, let bundleId, let title, let appName, let isHidden, let isMinimized, let screenId, _) = item else {
                return nil
            }
            self.id = id.raw
            self.bundleId = bundleId
            self.title = title
            self.appName = appName
            self.isHidden = isHidden
            self.isMinimized = isMinimized
            self.screenId = screenId
        }
    }

    private func maybeCheckMemory(now: CFAbsoluteTime) {
        guard now - lastMemoryCheck > 30 else { return }
        PerformanceMonitor.shared.measureSegment("memory_check", thresholdMs: 25.0) {
            thumbnailService.releaseIdleResources(now: now)
            MemoryMonitor.checkMemoryHealth(baseline: memoryBaseline)
        }
        lastMemoryCheck = now
    }

    @discardableResult
    /// Samples system metrics when due. Returns true only when what the bar displays
    /// changed, so an unchanged sample does not re-render every display.
    private func refreshSystemMetricsIfNeeded(now: CFAbsoluteTime) -> Bool {
        guard systemMetricsProvider.needsRefresh(now: now, config: config) else { return false }
        PerformanceMonitor.shared.measureSegment("system_metrics_sample", thresholdMs: 25.0) {
            systemMetricsProvider.refreshIfNeeded(config: config, now: now)
        }
        let visuals = systemMetricsProvider.payload(config: config, now: now, refresh: false).visuals
        let signature = Self.systemIndicatorDisplaySignature(
            visuals: visuals,
            chipPreset: config.systemIndicatorChipPreset
        )
        guard signature != lastSystemIndicatorDisplaySignature else { return false }
        lastSystemIndicatorDisplaySignature = signature
        return true
    }

    /// What a metrics sample can visibly change: text, the fill (1% steps), severity
    /// tint, and the history only where it is drawn (graph mode or the micro preset).
    nonisolated static func systemIndicatorDisplaySignature(
        visuals: [String: SystemIndicatorVisual],
        chipPreset: SystemIndicatorChipPreset
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(visuals.count)
        for (id, visual) in visuals.sorted(by: { $0.key < $1.key }) {
            hasher.combine(id)
            hasher.combine(visual.mode.rawValue)
            hasher.combine(visual.label)
            hasher.combine(visual.valueText)
            hasher.combine(visual.valuePercent.map { Int($0.rounded()) })
            hasher.combine(Int((visual.severity * 100).rounded()))
            hasher.combine(visual.iconKey)
            hasher.combine(visual.toolTipOverride)
            if visual.mode == .graph || chipPreset == .micro {
                hasher.combine(visual.history.map { Int($0.rounded()) })
            }
        }
        return hasher.finalize()
    }

    private static func fmt2(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// Checking whether out-of-view windows still exist scans every window on the system,
    /// so it runs at most this often; between checks their slots are simply kept.
    nonisolated static let windowOrderExistenceCheckInterval: CFAbsoluteTime = 10

    private func reconcileWindowOrderBook(liveWindows: [WindowInfo], now: CFAbsoluteTime) {
        if !isWindowOrderBookLoaded {
            windowOrderBook = WindowOrderBook(order: preferredWindowOrderForCurrentWindows())
            isWindowOrderBookLoaded = true
            let shownBefore = Set(userState.shownWindowIds)
            let outOfView = shownBefore.subtracting(liveWindows.map(\.id.raw))
            if !outOfView.isEmpty, let covered = windowManager.windowsAnywhere(in: outOfView) {
                for change in windowOrderBook.followTabsSwitchedWhileClosed(live: liveWindows, shownBefore: shownBefore, covered: covered) {
                    Log.ui.notice("Bar item window=\(change.shown) replaced=\(change.hidden) while closed")
                }
            }
        }
        var existence: Set<UInt32>?
        // A relaunched app's new window can reclaim its old slot only after that slot is
        // known closed. Check at once in that case rather than on the 10 s cadence.
        let due = now - lastWindowOrderExistenceCheckAt >= Self.windowOrderExistenceCheckInterval
            || windowOrderBook.mayHandOff(to: liveWindows)
        if due,
           !windowOrderBook.order.elementsEqual(liveWindows, by: { $0 == $1.id.raw }) {
            let liveIds = Set(liveWindows.map(\.id.raw))
            let outOfView = windowOrderBook.outOfViewIds(liveIds: liveIds)
            if !outOfView.isEmpty {
                existence = windowManager.existingWindowIds(in: outOfView)
                lastWindowOrderExistenceCheckAt = now
            }
        }
        let settled = now - lastSpaceChangeAt > 1.25 && now - lastScreenParametersChangeAt > 1.25
        // Window numbers only. Enough to trace an item that seems to jump.
        for change in windowOrderBook.followTabs(live: liveWindows, isDesktopSettled: settled, now: now) {
            Log.ui.notice("Bar item window=\(change.shown) replaced=\(change.hidden) kept_place=\(change.sharesSlot)")
            if change.sharesSlot {
                PinnedAppsComposer.follow(shown: change.shown, hidden: change.hidden, in: &windowsHeldByPins)
            }
        }
        let previousOrder = windowOrderBook.order
        guard windowOrderBook.reconcile(live: liveWindows, existence: existence, now: now) else { return }
        let listed = Set(liveWindows.map(\.id.raw)).intersection(previousOrder)
        let before = previousOrder.filter(listed.contains), after = windowOrderBook.order.filter(listed.contains)
        if before != after {
            Log.ui.notice("Bar items moved without a drag before=\(before, privacy: .public) after=\(after, privacy: .public)")
        }
    }

    /// Preferred persisted window order for the current live set.
    ///
    /// Primary source is `userState.windowOrder`. If it's empty (older state),
    /// derive a one-time bridge order from legacy `appOrder`, then migrate by
    /// saving `windowOrder` in the poll loop.
    private func preferredWindowOrderForCurrentWindows() -> [UInt32] {
        if !userState.windowOrder.isEmpty {
            return userState.windowOrder
        }
        guard !userState.appOrder.isEmpty else { return [] }

        let current = windowStateStore.getWindows()
        guard !current.isEmpty else { return [] }

        var seen = Set<UInt32>()
        var ordered: [UInt32] = []
        ordered.reserveCapacity(current.count)

        for bundleId in userState.appOrder {
            for w in current where w.bundleId.raw == bundleId {
                if seen.insert(w.id.raw).inserted {
                    ordered.append(w.id.raw)
                }
            }
        }
        for w in current where seen.insert(w.id.raw).inserted {
            ordered.append(w.id.raw)
        }
        return ordered
    }

    // MARK: - Render UI

    private func renderUI() {
        PerformanceMonitor.shared.measureSegment(
            "render_ui",
            thresholdMs: 80.0,
            details: "items=\(currentItems.count) displays=\(panelManager.allPanels.count)"
        ) {
            renderUIBody()
        }
    }

    private func renderUIBody() {
        let displayIds = panelManager.allDisplayIds

        let focusByDisplay: [CGDirectDisplayID: FocusInfo] = {
            // Prefer the cached tab group id derived from the current render pass,
            // so tab group chips expand correctly when focused windows are grouped.
            var focus = cachedFocusInfo
            if let wid = focus.windowId {
                focus.tabGroupId = userState.tabGroupId(containing: wid)
            }
            if focus == .none { return [:] }

            switch config.windowDisplayMode {
            case .allWindows:
                var map: [CGDirectDisplayID: FocusInfo] = [:]
                map.reserveCapacity(displayIds.count)
                for did in displayIds {
                    map[did] = focus
                }
                return map
            case .perDisplay:
                guard let did = cachedFocusDisplayId else { return [:] }
                return [did: focus]
            }
        }()

        var renderConfig = config
        if config.windowTabGroupsEnabled {
            // Tab groups operate on individual windows, so disable app grouping for the render pass.
            renderConfig.groupByApp = false
        }
        rebuildWindowPresentationKeyIndex()
        let pendingWindowCloseIds = pendingWindowCloses.windowIds
        let baseWindowItems = applyWindowPresentationOverrides(
            to: UIRenderer.render(from: windowStateStore, config: renderConfig)
        ).filter { item in
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return true }
            return !pendingWindowCloseIds.contains(id.raw)
        }
        let (windowItems, windowIdToGroupId) = config.windowTabGroupsEnabled
            ? applyTabGroups(windowItems: baseWindowItems, displayIds: displayIds)
            : (baseWindowItems, [:])
        var windowItemsWithExtras = windowItems

        // Track which custom items are user-defined (config.json) so plugin-provided items
        // can be treated as read-only in the UI (no edit/delete).
        let userCustomItemIds = Set(config.customItems.map(\.id))

        // Custom items (spacers/labels/links/folders). These are global by default and
        // appear on every display unless a future per-display option is added.
        var systemIndicatorPayload = systemMetricsProvider.payload(
            config: config,
            screenId: systemIndicatorScreenId(displayIds: displayIds),
            refresh: false
        )
        let aiUsagePayload = aiUsageIndicatorProvider.payload(
            config: config,
            screenId: systemIndicatorScreenId(displayIds: displayIds)
        )
        systemIndicatorPayload.items.append(contentsOf: aiUsagePayload.items)
        systemIndicatorPayload.visuals.merge(aiUsagePayload.visuals) { _, latest in latest }
        let systemIndicatorItems = Self.applyPreferredSystemIndicatorOrder(
            systemIndicatorPayload.items,
            preferred: userState.systemIndicatorOrder
        )
        let systemIndicatorsInFreeFlow = config.systemIndicatorPlacement == .free
        let allCustomItems = config.customItems + pluginCustomItems
        let placeSystemIndicatorsAfterPinnedApps =
            config.systemIndicatorPlacement == .trailing ||
            config.systemIndicatorPlacement == .rightCorner
        if (!systemIndicatorItems.isEmpty && (!placeSystemIndicatorsAfterPinnedApps || systemIndicatorsInFreeFlow)) || !allCustomItems.isEmpty {
            let custom: [TaskbarItem] = allCustomItems.map { item in
                switch item {
                case .spacer(let id, let width):
                    return .customSpacer(id: id, width: width, screenId: nil)
                case .text(let id, let text):
                    return .customText(id: id, text: text, screenId: nil)
                case .link(let id, let title, let url, let icon):
                    return .customLink(id: id, title: title, url: url, icon: icon, screenId: nil)
                case .folder(let id, let title, let path, let icon):
                    return .customFolder(id: id, title: title, path: path, icon: icon, screenId: nil)
                }
            }
            if systemIndicatorsInFreeFlow {
                windowItemsWithExtras = custom + systemIndicatorItems + windowItemsWithExtras
            } else if placeSystemIndicatorsAfterPinnedApps {
                windowItemsWithExtras = custom + windowItemsWithExtras
            } else {
                windowItemsWithExtras = systemIndicatorItems + custom + windowItemsWithExtras
            }
        }

        if config.windowCommandsEnabled, config.showDesktopBadge,
           let badges = windowCommandService?.zones.badges, !badges.isEmpty {
            windowItemsWithExtras.insert(contentsOf: badges, at: 0)
        }

        // Sidebar plugin tile zone (Dia-style).
        if config.tileZoneEnabled,
           config.sidebarModeEnabled,
           config.taskbarPosition.isVertical,
           !pluginTiles.isEmpty {
            let tiles: [TaskbarItem] = displayIds.flatMap { did in
                pluginTiles.map { tile in
                    .pluginTile(
                        id: tile.id,
                        providerId: tile.providerId,
                        title: tile.title,
                        icon: tile.icon,
                        visualState: tile.visualState,
                        screenId: UInt32(did)
                    )
                }
            }
            windowItemsWithExtras = tiles + windowItemsWithExtras
        }

        // One launcher button per display, before all other items.
        let launcherItems = config.launcherEnabled
            ? displayIds.map { TaskbarItem.launcher(screenId: UInt32($0)) } : []
        let trailingIndicators = placeSystemIndicatorsAfterPinnedApps && !systemIndicatorsInFreeFlow
            ? systemIndicatorItems : []
        currentItems = PinnedAppsComposer.compose(
            launchers: launcherItems,
            pins: PinnedAppsComposer.holdWindows(
                pins: pinItems(displayIds: displayIds), items: windowItems,
                anyDisplay: config.windowDisplayMode == .allWindows, held: &windowsHeldByPins
            ),
            items: systemIndicatorsInFreeFlow
                ? Self.applyPreferredItemOrder(windowItemsWithExtras, preferred: userState.taskbarItemOrder)
                : windowItemsWithExtras,
            trailing: trailingIndicators,
            side: config.pinnedAppsSide
        )
        pinnedBundleIdsByDisplay = pinsByDisplay.mapValues { Set($0.map(\.bundleId)) }
        let itemBackgroundColorsByDisplay = presentationBackgroundColorsByDisplay(displayIds: displayIds)

        let expandedSidebarDisplays: Set<CGDirectDisplayID> = {
            guard config.sidebarModeEnabled, config.taskbarPosition.isVertical else { return [] }
            let explicit = Set(
                sidebarPresentationByDisplay.compactMap { displayId, presentation in
                    presentation == .expanded ? displayId : nil
                }
            )
            if config.sidebarStateDefault == .expanded {
                return Set(displayIds).union(explicit)
            }
            return explicit
        }()

        renderedItemsByDisplay = panelManager.updateItems(
            currentItems,
            config: config,
            iconCache: iconCache,
            renderer: renderer,
            focusByDisplay: focusByDisplay,
            expandedSidebarDisplays: expandedSidebarDisplays,
            systemIndicatorVisuals: systemIndicatorPayload.visuals,
            itemBackgroundColorsByDisplay: itemBackgroundColorsByDisplay
        )
        let staleOverflowDisplays = groupPreviewActiveKeyByDisplay.compactMap { displayId, key -> CGDirectDisplayID? in
            guard key.hasPrefix("overflow:") else { return nil }
            let renderedWindowIds = renderedItemsByDisplay[displayId]?.compactMap { item -> [UInt32]? in
                guard case .windowOverflow(let windows, _) = item else { return nil }
                return windows.map(\.raw)
            }.first
            return renderedWindowIds == overflowShelfWindowIdsByDisplay[displayId] ? nil : displayId
        }
        for displayId in staleOverflowDisplays {
            hideGroupPreview(displayId: displayId)
        }
        recordTaskbarItemIdentityDiagnostics(displayIds: displayIds)
        recordTaskbarItemSnapshotDiagnostics(displayIds: displayIds)

        let sharedBarViewSignature = Self.sharedBarViewDataSignature(
            userCustomItemIds: userCustomItemIds,
            windowTabGroupsEnabled: config.windowTabGroupsEnabled,
            tabGroups: userState.tabGroups,
            windowIdToGroupId: windowIdToGroupId
        )
        let activeDisplayIds = Set(panelManager.allPanels.map(\.displayId))
        lastBarViewDataSnapshotByDisplay = lastBarViewDataSnapshotByDisplay.filter { activeDisplayIds.contains($0.key) }
        lastBarViewIdentityByDisplay = lastBarViewIdentityByDisplay.filter { activeDisplayIds.contains($0.key) }
        renderedItemsByDisplay = renderedItemsByDisplay.filter { activeDisplayIds.contains($0.key) }

        // Wire up callbacks for each panel
        for panel in panelManager.allPanels {
            let displayId = panel.displayId
            let barViewID = ObjectIdentifier(panel.barView)
            let barViewSnapshot = Self.makeBarViewDataSnapshot(
                pinnedBundleIds: pinnedBundleIdsByDisplay[displayId] ?? [],
                sharedSignature: sharedBarViewSignature
            )
            let shouldSyncBarViewData = Self.shouldSynchronizeBarViewData(
                previous: lastBarViewDataSnapshotByDisplay[displayId],
                current: barViewSnapshot,
                isNewBarView: lastBarViewIdentityByDisplay[displayId] != barViewID
            )
            if shouldSyncBarViewData {
                panel.barView.pinnedBundleIds = pinnedBundleIdsByDisplay[displayId] ?? []
                panel.barView.userCustomItemIds = userCustomItemIds
                panel.barView.windowTabGroupsEnabled = config.windowTabGroupsEnabled
                panel.barView.tabGroups = userState.tabGroups
                panel.barView.windowIdToTabGroupId = windowIdToGroupId
                lastBarViewDataSnapshotByDisplay[displayId] = barViewSnapshot
            }
            lastBarViewIdentityByDisplay[displayId] = barViewID
            panel.barView.pinLabelsAvailable = config.taskbarPosition.isHorizontal && !config.iconsOnly
            panel.barView.hasSeveralBars = displayIds.count > 1
            panel.barView.onItemClicked = { [weak self] index, button in
                self?.handleClick(displayId: displayId, index: index, button: button)
            }
            panel.barView.onItemReordered = { [weak self] from, to in
                self?.handleReorder(displayId: displayId, from: from, to: to)
            }
            panel.barView.onContextAction = { [weak self] item, action, payload in
                self?.handleContextAction(displayId: displayId, item: item, action: action, payload: payload)
            }
            panel.barView.contextInfo = { [weak self] item in
                self?.contextInfo(for: item) ?? .init()
            }
            panel.barView.middleClickCloses = config.middleClickAction == .closeWindow
            panel.barView.zonesAvailable = config.windowCommandsEnabled && windowCommandService != nil
            panel.barView.newWindowSupport = { [weak self] item, completion in
                self?.newWindowSupport(for: item, completion: completion) ?? .unavailable
            }
            panel.barView.onNewWindow = { [weak self] item in
                self?.openNewWindow(for: item)
            }
            panel.barView.onAppContextAction = { [weak self] action in
                self?.handleAppContextAction(action)
            }
            panel.barView.previewsEnabled = { [weak self] in self?.config.previewsEnabled ?? false }
            panel.barView.onHoverChanged = { [weak self] index in
                guard let self else { return }
                self.renderer.setHoveredItemIndex(index, for: displayId)
                let hoverRectChanged: Bool
                if let index = index,
                   index >= 0,
                   index < panel.barView.visualItemRects.count {
                    // Hover highlight should match what we draw.
                    let rect = panel.barView.visualItemRects[index]
                    hoverRectChanged = self.renderer.setHoverRect(rect, for: displayId)
                } else {
                    hoverRectChanged = self.renderer.setHoverRect(nil, for: displayId)
                }
                let hovered = self.itemsForDisplay(displayId)
                self.checkNewWindowSoon(for: index.flatMap { hovered.indices.contains($0) ? hovered[$0] : nil })
                self.handlePreviewHover(displayId: displayId, hoverIndex: index, panel: panel)
                if hoverRectChanged {
                    self.panelManager.resumeDisplayLink(for: displayId)
                }
            }
            panel.barView.onCursorMoved = { [weak self] metalPoint in
                guard let self else { return }
                if let metalPoint {
                    self.renderer.setCursorPosition(
                        SIMD2<Float>(Float(metalPoint.x), Float(metalPoint.y)),
                        for: displayId
                    )
                } else {
                    self.renderer.setCursorPosition(nil, for: displayId)
                }
            }
            panel.barView.onDragStateChanged = { [weak self] state in
                guard let self else { return }
                MouseTracker.setDragging(state != nil)
                if let state = state {
                    if !self.renderer.hasDragAnimation(for: displayId) {
                        // First drag frame — start animation
                        self.renderer.startDrag(
                            sourceIndex: state.sourceIndex,
                            cursorX: state.cursorX,
                            cursorOffsetInItem: state.cursorOffsetInItem,
                            config: self.config,
                            displayId: displayId
                        )
                    } else {
                        // Subsequent frames — update cursor position
                        self.renderer.updateDragCursor(
                            cursorX: state.cursorX,
                            insertionIndex: state.insertionIndex,
                            displayId: displayId
                        )
                    }
                } else {
                    // Drop
                    self.renderer.endDrag(displayId: displayId)
                }
                self.panelManager.resumeDisplayLink(for: displayId)
            }

            panel.barView.onDragHoverChanged = { [weak self] hoverIndex in
                self?.handleDragHoverChanged(displayId: displayId, hoverIndex: hoverIndex)
            }

            panel.barView.onDragDropped = { [weak self] sourceIndex, dropIndex in
                self?.handleDragDropped(displayId: displayId, sourceIndex: sourceIndex, dropIndex: dropIndex) ?? false
            }

            panel.barView.onScrollStep = { [weak self] direction in
                self?.handleScroll(displayId: displayId, direction: direction)
            }
        }

        // Re-evaluate hover after callbacks are wired (fixes stale hover after
        // item removal, window close, drag reorder, etc.)
        for panel in panelManager.allPanels {
            panel.barView.invalidateHover()
        }

        // Update tab group overlays after layout + rects have been updated.
        if config.windowTabGroupsEnabled {
            for panel in panelManager.allPanels {
                let did = panel.displayId
                if let gid = expandedTabGroupIdByDisplay[did] {
                    let panelItems = itemsForDisplay(did)
                    if let idx = panelItems.firstIndex(where: { it in
                        if case .tabGroup(let id, _, _, _, _, _, _, _) = it { return id == gid }
                        return false
                    }) {
                        showTabGroupOverlay(displayId: did, groupId: gid, itemIndex: idx)
                    } else {
                        expandedTabGroupIdByDisplay.removeValue(forKey: did)
                        hideTabGroupOverlay(displayId: did)
                    }
                } else {
                    hideTabGroupOverlay(displayId: did)
                }
            }
        } else {
            hideAllTabGroupOverlays()
        }

        if !config.previewsEnabled {
            hideAllPreviews()
        }
        if !config.tileZoneEnabled || !config.sidebarModeEnabled || !config.taskbarPosition.isVertical {
            hidePluginCard()
        }
    }

    private func systemIndicatorScreenId(displayIds: [CGDirectDisplayID]) -> UInt32? {
        guard config.systemIndicatorDisplayScope == .selectedDisplay else { return nil }
        if let selected = config.systemIndicatorSelectedDisplayId,
           displayIds.contains(CGDirectDisplayID(selected)) {
            return selected
        }
        if let mainDisplayId = NSScreen.main?.displayId,
           displayIds.contains(mainDisplayId) {
            return UInt32(mainDisplayId)
        }
        return displayIds.first
    }

    /// Updates cached focus info. Returns true when focus changes in a way that should
    /// cause a redraw (tabbed taskbar widths and focused-item indicator depend on focus).
    private func updateCachedFocusIfNeeded(frontmostWindowId enumeratedFrontmostWindowId: UInt32?) -> Bool {
        let previousInfo = cachedFocusInfo
        let previousDisplay = cachedFocusDisplayId

        let windowId = enumeratedFrontmostWindowId ?? AccessibilityService.focusedWindowId()
        let tabGroupId = windowId.flatMap { userState.tabGroupId(containing: $0) }
        let focus = Self.makeFocusInfo(
            frontmostWindowId: windowId,
            windows: windowStateStore.windows,
            tabGroupId: tabGroupId
        )

        cachedFocusInfo = focus.info
        cachedFocusDisplayId = focus.displayId
        switcherMRUWindowIds = Self.updatedSwitcherMRUOrder(
            previous: switcherMRUWindowIds,
            focusedWindowId: focus.info.windowId,
            liveWindowIds: Set(windowStateStore.windows.keys.map(\.raw))
        )

        let changed = cachedFocusInfo != previousInfo || cachedFocusDisplayId != previousDisplay
        return changed
    }

    // MARK: - Click Handling

    private func ensureAccessibilityTrusted() -> Bool {
        guard AXIsProcessTrusted() else {
            AccessibilityService.requestPermission()
            return false
        }
        return true
    }

    private func handleClick(displayId: CGDirectDisplayID, index: Int, button: MouseButton) {
        let items = itemsForDisplay(displayId)
        guard index >= 0 && index < items.count else {
            Log.ui.notice("Bar click ignored display=\(displayId) index=\(index) items=\(items.count)")
            return
        }
        let item = items[index]
        // Shift means nothing to a launcher, a reading or a link.
        let button = button == .shiftLeft && !Self.canOpenNewWindow(item) ? .left : button
        Log.ui.notice("Bar click display=\(displayId) index=\(index) button=\(String(describing: button), privacy: .public) item=\(item.bundleId, privacy: .public)")

        // The overflow item toggles its own shelf. Other taskbar actions dismiss
        // hover previews so stale overlays cannot survive a focus change.
        if case .windowOverflow = item {
            // Keep the active shelf long enough for toggle semantics below.
        } else {
            hideAllPreviews()
        }
        if case .pluginTile = item {
            // keep card toggled by the tile click itself
        } else {
            hidePluginCard()
        }

        // If a tab group is expanded on this display, collapse it when the user
        // clicks outside the group chip (configurable).
        if button == .left || button == .shiftLeft,
           config.windowTabGroupsEnabled,
           config.tabGroupCollapseOnOutsideClick,
           let expanded = expandedTabGroupIdByDisplay[displayId] {
            if case .tabGroup(let id, _, _, _, _, _, _, _) = item {
                if id != expanded {
                    expandedTabGroupIdByDisplay.removeValue(forKey: displayId)
                    hideTabGroupOverlay(displayId: displayId)
                }
            } else {
                expandedTabGroupIdByDisplay.removeValue(forKey: displayId)
                hideTabGroupOverlay(displayId: displayId)
            }
        }

        switch button {
        case .left:
            switch item {
            case .window(let id, let bundleId, _, _, let isHidden, let isMinimized, _, _):
                if isHidden {
                    AccessibilityService.unhideApp(bundleId: bundleId)
                } else if isMinimized {
                    guard ensureAccessibilityTrusted() else { return }
                    AccessibilityService.unminimizeWindow(windowId: id.raw)
                } else {
                    // Only treat this as a "second click" (hide/minimize) when we're confident
                    // the *window* item is actually the focused window. Otherwise, always focus
                    // the clicked window (prevents accidental hide when multiple windows exist).
                    let isFocused: Bool = {
                        let focusedId: UInt32? = {
                            if AXIsProcessTrusted(), let focused = AccessibilityService.focusedWindowId() {
                                return focused
                            }
                            return AccessibilityService.frontmostWindowIdForFrontmostApp()
                        }()

                        if let focusedId { return focusedId == id.raw }

                        // Last-resort fallback: only allow second-click behavior for single-window apps.
                        let isFrontmost = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId)
                        guard isFrontmost else { return false }

                        let sameBundleWindowCount = windowStateStore.getWindows().reduce(into: 0) { acc, window in
                            if window.bundleId.raw == bundleId { acc += 1 }
                        }
                        return sameBundleWindowCount <= 1
                    }()

                    if isFocused {
                        switch config.secondClickAction {
                        case .hide:
                            AccessibilityService.hideApp(bundleId: bundleId)
                        case .minimize:
                            guard ensureAccessibilityTrusted() else { return }
                            AccessibilityService.minimizeWindow(windowId: id.raw)
                        case .none:
                            return
                        }
                    } else {
                        guard ensureAccessibilityTrusted() else { return }
                        AccessibilityService.focusWindow(windowId: id.raw)
                    }
                }
            case .appGroup(let bundleId, _, _, let windows, let isHidden, let isMinimized, _, _):
                if isHidden {
                    AccessibilityService.unhideApp(bundleId: bundleId)
                } else if isMinimized {
                    guard ensureAccessibilityTrusted() else { return }
                    if let first = windows.first {
                        AccessibilityService.unminimizeWindow(windowId: first.raw)
                        AccessibilityService.focusWindow(windowId: first.raw)
                    }
                } else if let first = windows.first {
                    let focusedWindowId: UInt32? = AccessibilityService.focusedWindowId()
                    let isFocused: Bool = {
                        if let focusedWindowId {
                            return windows.contains(where: { $0.raw == focusedWindowId })
                        }
                        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId
                    }()

                    if isFocused {
                        switch config.secondClickAction {
                        case .hide:
                            AccessibilityService.hideApp(bundleId: bundleId)
                        case .minimize:
                            guard ensureAccessibilityTrusted() else { return }
                            let target = focusedWindowId.flatMap { wid in
                                windows.first(where: { $0.raw == wid })?.raw
                            } ?? first.raw
                            AccessibilityService.minimizeWindow(windowId: target)
                        case .none:
                            return
                        }
                    } else {
                        guard ensureAccessibilityTrusted() else { return }
                        AccessibilityService.focusWindow(windowId: first.raw)
                    }
                }
            case .windowOverflow(let windows, _):
                toggleWindowOverflowShelf(
                    displayId: displayId,
                    itemIndex: index,
                    windowIds: windows.map(\.raw)
                )
            case .pinnedApp(let bundleId, _, _):
                // Like the Dock: launches, or brings the running app forward.
                AccessibilityService.launchApp(bundleId: bundleId)
            case .launcher:
                handleLauncherClick()
            case .pluginTile(let id, let providerId, let title, _, _, _):
                togglePluginCard(displayId: displayId, itemIndex: index, tileId: id, providerId: providerId, title: title)
            case .tabGroup(let id, _, _, _, _, _, _, _):
                toggleTabGroupExpanded(displayId: displayId, groupId: id, itemIndex: index)
            case .customSpacer:
                break
            case .customText(let id, _, _):
                if id == "workspace.\(displayId)" {
                    windowCommandService?.zones.showMenu(display: displayId) { [weak self] in
                        self?.windowCommandService?.showWorkspaces()
                    }
                } else if id == SystemIndicatorMetric.cpu.id || id == SystemIndicatorMetric.ram.id || id == SystemIndicatorMetric.gpu.id {
                    openInspector(id == SystemIndicatorMetric.gpu.id ? .gpu : id == SystemIndicatorMetric.ram.id ? .ram : .cpu)
                } else if id == SystemIndicatorMetric.thermal.id {
                    AccessibilityService.launchApp(bundleId: "com.apple.ActivityMonitor")
                } else if id == SystemIndicatorMetric.codex.id {
                    AccessibilityService.launchApp(bundleId: AIUsageService.codex.appBundleIdentifier)
                } else if id == SystemIndicatorMetric.claude.id {
                    AccessibilityService.launchApp(bundleId: AIUsageService.claude.appBundleIdentifier)
                }
            case .customLink(_, _, let url, _, _):
                guard let u = URL(string: url) else { return }
                NSWorkspace.shared.open(u)
            case .customFolder(_, _, let path, _, _):
                let u = URL(fileURLWithPath: path, isDirectory: true)
                NSWorkspace.shared.open(u)
            }

        case .shiftLeft:
            openNewWindow(for: item)

        case .middle:
            if Self.middleClickOpensNewWindow(item, action: config.middleClickAction) {
                openNewWindow(for: item)
            } else if case .window(let id, _, _, _, _, _, _, _) = item {
                guard ensureAccessibilityTrusted() else { return }
                closeWindowOptimistically(windowId: id.raw)
                return
            }

        case .right:
            break // Handled by context menu
        }

        if button != .right {
            markWindowRefreshNeeded(invalidateCaches: true)
            scheduleWorkspaceRefresh()
        }
    }

    // MARK: - New Window

    nonisolated static func canOpenNewWindow(_ item: TaskbarItem) -> Bool {
        switch item {
        case .window, .appGroup, .pinnedApp: true
        default: false
        }
    }

    /// A pin without a window has nothing to close, so it opens one under either setting.
    nonisolated static func middleClickOpensNewWindow(_ item: TaskbarItem, action: MiddleClickAction) -> Bool {
        if case .pinnedApp = item { return true }
        return action == .newWindow && canOpenNewWindow(item)
    }

    /// The running copy of the app that owns the item's window, or any copy for an item without one.
    /// - Parameter searching: false avoids listing every window on the Mac, and gives up when
    ///   it is unclear which copy owns the window.
    private func runningApp(for item: TaskbarItem, searching: Bool = true) -> NSRunningApplication? {
        let windowId: UInt32? = switch item {
        case .window(let id, _, _, _, _, _, _, _): id.raw
        case .appGroup(_, _, _, let windows, _, _, _, _): windows.first?.raw
        default: nil
        }
        if let windowId,
           let pid = windowManager.lastOnScreenOwners[windowId]?.pid
               ?? (searching ? windowManager.existingWindowOwners(in: [windowId])?[windowId] : nil),
           let app = NSRunningApplication(processIdentifier: pid), (app.bundleIdentifier ?? "") == item.bundleId {
            return app
        }
        // A program outside an app bundle has no ID to look for.
        guard !item.bundleId.isEmpty else { return nil }
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleId).filter { !$0.isTerminated }
        return searching || copies.count == 1 ? copies.first : nil
    }

    private func newWindowTarget(_ app: NSRunningApplication) -> NewWindowCommand.App? {
        // Asking ourselves would wait for our own main thread.
        guard app.processIdentifier != getpid() else { return nil }
        return .init(pid: app.processIdentifier, bundleId: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
    }

    private func newWindowSupport(for item: TaskbarItem, completion: @escaping (Bool) -> Void) -> NewWindowCommand.Support {
        guard Self.canOpenNewWindow(item), AXIsProcessTrusted(),
              let app = runningApp(for: item).flatMap(newWindowTarget) else { return .unavailable }
        return newWindowCommand.support(for: app, completion: completion)
    }

    /// Resting on an item reads its app's menu once, so a right-click already knows whether to
    /// offer a new window. Passing over the bar does not.
    private func checkNewWindowSoon(for item: TaskbarItem?) {
        newWindowCheck?.cancel()
        newWindowCheck = nil
        guard let item, Self.canOpenNewWindow(item) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.newWindowCheck = nil
            guard AXIsProcessTrusted(), let app = self.runningApp(for: item, searching: false).flatMap(self.newWindowTarget) else { return }
            _ = self.newWindowCommand.support(for: app) { _ in }
        }
        newWindowCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func openNewWindow(for item: TaskbarItem) {
        guard let app = runningApp(for: item) else {
            // Launches a pinned app. A window whose app cannot be found is brought forward.
            bringForward(item)
            return
        }
        guard let target = newWindowTarget(app) else {
            bringForward(item)
            return
        }
        guard ensureAccessibilityTrusted() else { return }
        newWindowCommand.open(target) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .opened:
                // After the command, so the app has a window on this desktop to come forward with.
                app.activate()
            case .unsupported:
                self.bringForward(item)
            case .failed:
                NSSound.beep()
                self.bringForward(item)
            }
            self.markWindowRefreshNeeded(invalidateCaches: true)
            self.scheduleWorkspaceRefresh()
        }
    }

    private func bringForward(_ item: TaskbarItem) {
        if case .appGroup(_, _, _, let windows, false, false, _, _) = item, let first = windows.first {
            AccessibilityService.focusWindow(windowId: first.raw)
            return
        }
        guard case .window(let id, let bundleId, _, _, let isHidden, let isMinimized, _, _) = item else {
            AccessibilityService.launchApp(bundleId: item.bundleId)
            return
        }
        if isHidden {
            AccessibilityService.unhideApp(bundleId: bundleId)
        } else if isMinimized {
            AccessibilityService.unminimizeWindow(windowId: id.raw)
        } else {
            AccessibilityService.focusWindow(windowId: id.raw)
        }
    }

    nonisolated static func openingWindows(added: Set<UInt32>, order: [UInt32],
                                           windows: [WindowInfo]) -> Set<UInt32> {
        var ids = added.subtracting(order)
        for window in windows where window.isHidden || window.isMinimized {
            ids.remove(window.id.raw)
        }
        return ids
    }

    /// macOS keeps a closing window on screen for its own close animation (about 300 ms),
    /// so waiting for WindowServer delays ours. When an app reports a destroyed element,
    /// ask it which windows remain and start the animation for the bar window that is
    /// gone, as a middle-click close does. Anything uncertain falls back to the watch.
    private var lastCloseProbeAt: [pid_t: CFAbsoluteTime] = [:]
    nonisolated static let closeProbeInterval: CFAbsoluteTime = 0.5

    /// Apps whose window list has matched the screen exactly at an earlier probe. Only
    /// these are trusted to name a closed window; others fall back to the close watch.
    private var axReliablePids: Set<pid_t> = []
    /// Apps that named a live window as closed are not trusted again until this time.
    private var axDistrustedUntil: [pid_t: CFAbsoluteTime] = [:]
    nonisolated static let wrongGuessPenalty: CFAbsoluteTime = 60

    private func closeReportedWindows(pids: Set<pid_t>) {
        let now = CFAbsoluteTimeGetCurrent()
        // Space switches, display changes and drags change both lists independently.
        guard NativeBarView.itemMotionEnabled, !isPollingPausedWhileInactive, !MouseTracker.isDragging,
              now - lastSpaceChangeAt > 0.6, now - lastScreenParametersChangeAt > 0.6 else { return }
        lastCloseProbeAt = lastCloseProbeAt.filter { now - $0.value < 5 }
        axReliablePids = axReliablePids.filter { NSRunningApplication(processIdentifier: $0) != nil }
        axDistrustedUntil = axDistrustedUntil.filter { $0.value > now }
        let owners = windowManager.lastOnScreenOwners
        let pending = pendingWindowCloses.windowIds
        var probes: [(pid: pid_t, ids: Set<UInt32>)] = []
        for pid in pids {
            // Tooltips and menus also report destroyed elements: one probe per app per interval.
            if let last = lastCloseProbeAt[pid], now - last < Self.closeProbeInterval { continue }
            let ids = Set(owners.filter { $0.value.pid == pid && knownWindowIds.contains($0.key) && !pending.contains($0.key) }.keys)
            guard !ids.isEmpty, ids.count <= 16 else { continue }
            lastCloseProbeAt[pid] = now
            probes.append((pid, ids))
        }
        guard !probes.isEmpty else { return }
        // AX and WindowServer reads run off the main thread. Frames are read fresh, together.
        Task.detached(priority: .userInitiated) { [weak self] in
            let onScreen = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) ?? []
            var frames: [UInt32: CGRect] = [:]
            for dict in onScreen {
                guard let id = (dict.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value,
                      let bounds = dict.object(forKey: kCGWindowBounds) as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
                frames[id] = rect
            }
            let results = probes.map { probe -> (pid: pid_t, bar: [UInt32: CGRect], remaining: AccessibilityService.AXWindowFrames?) in
                (probe.pid, frames.filter { probe.ids.contains($0.key) }, AccessibilityService.windowFrames(pid: probe.pid))
            }
            await MainActor.run { self?.applyCloseProbes(results) }
        }
    }

    private func applyCloseProbes(_ results: [(pid: pid_t, bar: [UInt32: CGRect], remaining: AccessibilityService.AXWindowFrames?)]) {
        let now = CFAbsoluteTimeGetCurrent()
        guard !MouseTracker.isDragging, now - lastSpaceChangeAt > 0.6, now - lastScreenParametersChangeAt > 0.6 else { return }
        var closing = Set<UInt32>()
        for result in results {
            guard let remaining = result.remaining, !result.bar.isEmpty else { continue }
            let visiblyUnpaired = Self.unpairedBarWindows(bar: result.bar, remaining: remaining.visible)
            let gone = Self.closedWindows(bar: result.bar, visiblyUnpaired: visiblyUnpaired,
                                          minimized: remaining.minimized, reported: remaining.visible)
            if visiblyUnpaired?.isEmpty == true {
                // Trust is earned only by visible windows: a minimized frame can be stale.
                if axDistrustedUntil[result.pid] == nil { axReliablePids.insert(result.pid) }
            } else if (visiblyUnpaired?.count ?? 0) > 2 {
                // Several on-screen windows missing: this app's list cannot be trusted to
                // name a close. A reported window the bar lacks (a new window, one held by a
                // pending close) decides nothing.
                axReliablePids.remove(result.pid)
            } else if axReliablePids.contains(result.pid) {
                closing.formUnion(gone)
            }
        }
        // Only windows still on the bar.
        closing.formIntersection(knownWindowIds.subtracting(pendingWindowCloses.windowIds))
        guard !closing.isEmpty else { return }
        let started = CACurrentMediaTime()
        var guessedOwners: [UInt32: pid_t] = [:]
        for id in closing {
            pendingWindowCloses.begin(windowId: id, timeout: Self.reportedCloseHold, now: started)
            guessedOwners[id] = results.first(where: { $0.bar[id] != nil })?.pid
        }
        Log.ui.notice("Close motion reported count=\(closing.count)")
        renderClosingWindows(closing)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reportedCloseHold + 0.05) { [weak self] in
            guard let self else { return }
            let listed = closing.intersection(self.knownWindowIds)
            guard !listed.isEmpty else { return }
            // If the guess was wrong, bring the window back as soon as the hold ends rather
            // than at the next full enumeration, which can be seconds away when idle.
            self.markWindowRefreshNeeded(invalidateCaches: true)
            self.pollAndUpdate(forceRender: false)
            self.judgeReportedCloses(listed, owners: guessedOwners)
        }
    }

    /// A wrongly guessed window stays on screen after its hold. A closed surface can be
    /// listed again for a moment, so the window must be on screen now and again shortly
    /// after before its app is distrusted.
    private func judgeReportedCloses(_ ids: Set<UInt32>, owners: [UInt32: pid_t]) {
        guard let first = Self.onScreenWindowIds()?.intersection(ids), !first.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reportedCloseConfirmDelay) { [weak self] in
            guard let self, let alive = Self.onScreenWindowIds()?.intersection(first),
                  !alive.isEmpty, alive.isSubset(of: self.knownWindowIds) else { return }
            let now = CFAbsoluteTimeGetCurrent()
            for pid in Set(alive.compactMap { owners[$0] }) {
                self.axReliablePids.remove(pid)
                self.axDistrustedUntil[pid] = now + Self.wrongGuessPenalty
            }
            Log.ui.notice("Close motion reported wrongly count=\(alive.count)")
        }
    }

    nonisolated static let reportedCloseConfirmDelay: TimeInterval = 0.5

    nonisolated static let reportedCloseHold: CFTimeInterval = 1.0

    nonisolated static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4
            && abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }

    /// Pairs each visible window the app still reports with its own bar window (by
    /// WindowServer frame). Nil when one pairs with none: it may have moved, resized,
    /// zoomed or taken another's frame.
    nonisolated static func unpairedBarWindows(bar: [UInt32: CGRect], remaining: [CGRect]) -> [UInt32: CGRect]? {
        var unpaired = bar
        for frame in remaining {
            let match = unpaired.filter { sameFrame($0.value, frame) }.min { a, b in
                let da = abs(a.value.minX - frame.minX) + abs(a.value.minY - frame.minY)
                let db = abs(b.value.minX - frame.minX) + abs(b.value.minY - frame.minY)
                return da != db ? da < db : a.key < b.key
            }
            guard let match else { return nil }
            unpaired.removeValue(forKey: match.key)
        }
        return unpaired
    }

    /// Removes bar windows still in their genie animation: a minimized frame pairs with
    /// one bar window at the same frame. A real close can hide behind a window minimized
    /// long ago at the same spot; that close then waits for the WindowServer watch.
    nonisolated static func pairingMinimized(_ unpaired: [UInt32: CGRect], minimized: [CGRect]) -> [UInt32: CGRect] {
        var unpaired = unpaired
        for frame in minimized {
            if let match = unpaired.filter({ sameFrame($0.value, frame) }).min(by: { $0.key < $1.key }) {
                unpaired.removeValue(forKey: match.key)
            }
        }
        return unpaired
    }

    /// Bar windows the app no longer reports. More than two missing from the visible list
    /// is not a close, counted before minimized frames pair, so a stale minimized frame
    /// cannot bring a short read under the limit. An unpaired window close to any
    /// reported frame (visible, or minimized: one minimized long ago at the same spot) or
    /// to a remaining bar window is ambiguous. These cases are left to the WindowServer watch.
    nonisolated static func closedWindows(bar: [UInt32: CGRect], visiblyUnpaired: [UInt32: CGRect]?,
                                          minimized: [CGRect], reported: [CGRect]) -> Set<UInt32> {
        guard let visiblyUnpaired, !visiblyUnpaired.isEmpty, visiblyUnpaired.count <= 2 else { return [] }
        let unpaired = pairingMinimized(visiblyUnpaired, minimized: minimized)
        guard !unpaired.isEmpty else { return [] }
        let paired = bar.filter { unpaired[$0.key] == nil }.values
        let nearby = Array(paired) + reported + minimized
        guard !unpaired.values.contains(where: { frame in nearby.contains { sameFrame($0, frame) } }) else { return [] }
        return Set(unpaired.keys)
    }

    nonisolated static func closedWindows(bar: [UInt32: CGRect], remaining: [CGRect],
                                          minimized: [CGRect] = []) -> Set<UInt32> {
        closedWindows(bar: bar, visiblyUnpaired: unpairedBarWindows(bar: bar, remaining: remaining),
                      minimized: minimized, reported: remaining)
    }

    /// After an app reports a destroyed element, WindowServer can keep listing a closed
    /// window for a moment, so the poll that follows may still see it and the next one is
    /// up to 2 s away. Watch the on-screen list cheaply (one WindowServer read, no AX) and
    /// refresh as soon as a window that was on screen at the last poll is gone. Destroyed
    /// tooltips and menus cost at most these reads, never a full refresh.
    private let closeFollowUp = WindowRefreshQueue()
    /// First checks come quickly, later ones every 100 ms.
    nonisolated static let closeFollowUpDelays: [TimeInterval] = [0.03, 0.07, 0.1]
    /// Each destroy keeps the watch alive this long, within a cap per watch.
    nonisolated static let closeWatchExtension: CFAbsoluteTime = 0.5
    nonisolated static let closeWatchLimit: CFAbsoluteTime = 2.0
    /// Bar windows that were on screen at the last poll.
    private var onScreenBarWindowIds: Set<UInt32> = []
    private var closeWatchStartedAt: CFAbsoluteTime = 0
    private var closeWatchUntil: CFAbsoluteTime = 0
    /// A close arrived after the running watch hit its cap. Watch again when it ends.
    private var closeWatchRestartPending = false

    private func startCloseWatch() {
        let now = CFAbsoluteTimeGetCurrent()
        if closeFollowUp.isPending {
            // Extend a running watch for this close, without postponing its next check.
            closeWatchUntil = Self.extendedCloseWatch(until: closeWatchUntil, startedAt: closeWatchStartedAt, now: now)
            if now + Self.closeWatchExtension > closeWatchUntil { closeWatchRestartPending = true }
            return
        }
        closeWatchRestartPending = false
        closeWatchStartedAt = now
        closeWatchUntil = now + Self.closeWatchExtension
        scheduleCloseWatch(step: 0)
    }

    nonisolated static func extendedCloseWatch(until: CFAbsoluteTime, startedAt: CFAbsoluteTime,
                                               now: CFAbsoluteTime) -> CFAbsoluteTime {
        min(max(until, now + closeWatchExtension), startedAt + closeWatchLimit)
    }

    private func scheduleCloseWatch(step: Int) {
        guard !isPollingPausedWhileInactive, !onScreenBarWindowIds.isEmpty else { return }
        guard CFAbsoluteTimeGetCurrent() < closeWatchUntil else {
            if closeWatchRestartPending {
                closeWatchRestartPending = false
                startCloseWatch()
            }
            return
        }
        let delay = Self.closeFollowUpDelays[min(step, Self.closeFollowUpDelays.count - 1)]
        closeFollowUp.schedule(after: delay) { [weak self] in
            guard let self else { return }
            // A Space switch replaces the whole on-screen list, and WindowServer reads can
            // stall during it. The Space change refreshes the bar itself.
            if CFAbsoluteTimeGetCurrent() - self.lastSpaceChangeAt < 0.6 {
                self.closeWatchRestartPending = false
                return
            }
            let onScreen = Self.onScreenWindowIds()
            if Self.barWindowVanished(baseline: self.onScreenBarWindowIds, onScreen: onScreen) {
                // Refreshing updates the baseline. Keep watching for a second close.
                // Fresh caches let a window minimized through a menu show as minimized.
                self.markWindowRefreshNeeded(invalidateCaches: true)
                self.pollAndUpdate(forceRender: false)
            }
            self.scheduleCloseWatch(step: step + 1)
        }
    }

    /// True when a window that was on screen at the last poll no longer is. Nil means
    /// the list could not be read, which never triggers a refresh.
    nonisolated static func barWindowVanished(baseline: Set<UInt32>, onScreen: Set<UInt32>?) -> Bool {
        guard let onScreen, !onScreen.isEmpty else { return false }
        return !baseline.isSubset(of: onScreen)
    }

    nonisolated static func onScreenWindowIds() -> Set<UInt32>? {
        // The close watch needs membership only. Keep the same visibility
        // filters as enumeration, without asking for every window's metadata.
        guard let ids = LBCopyOnScreenWindowIDs() else { return nil }
        let count = CFArrayGetCount(ids)
        var result = Set<UInt32>(minimumCapacity: count)
        for index in 0..<count { result.insert(LBWindowIDAtIndex(ids, index)) }
        return result
    }

    /// Processes that just reported window destruction over AX, or quit.
    private var recentWindowDestroyPids: [pid_t: CFAbsoluteTime] = [:]
    nonisolated static let windowDestroySignalTTL: CFAbsoluteTime = 1.5

    nonisolated static func isLiveWindowOwner(_ pid: pid_t, destroying: [pid_t: CFAbsoluteTime]) -> Bool {
        guard pid > 0, destroying[pid] == nil else { return false }
        return NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    }

    private func noteWindowDestroySources(_ pids: some Sequence<pid_t>) {
        let now = CFAbsoluteTimeGetCurrent()
        for pid in pids where pid > 0 { recentWindowDestroyPids[pid] = now }
    }

    private func renderClosingWindows(_ candidates: Set<UInt32>, verifySince: CFAbsoluteTime? = nil) {
        guard !candidates.isEmpty, NativeBarView.itemMotionEnabled else { renderUI(); return }
        let bars = panelManager.allPanels.map(\.barView).filter {
            $0.window?.isVisible == true && $0.closingWindow(in: candidates) != nil
        }
        guard !bars.isEmpty else { renderUI(); return }
        var closing = candidates
        var listedIds = Set<UInt32>()
        if let verifySince {
            guard let existing = windowManager.existingWindowOwners(in: candidates, since: verifySince) else {
                renderUI()
                return
            }
            // A missing window that WindowServer still lists may only have moved to
            // another Space. While an app quits, its windows linger in that list for
            // a moment, so trust a fresh AX destroy event or a finished process.
            let now = CFAbsoluteTimeGetCurrent()
            recentWindowDestroyPids = recentWindowDestroyPids.filter { now - $0.value < Self.windowDestroySignalTTL }
            let stillOpen = existing.filter { _, pid in
                Self.isLiveWindowOwner(pid, destroying: recentWindowDestroyPids)
            }
            closing.subtract(stillOpen.keys)
            listedIds = Set(existing.keys)
            let sinceDestroy = recentWindowDestroyPids.values.max().map { Int((now - $0) * 1000) } ?? -1
            for (id, pid) in stillOpen {
                let app = NSRunningApplication(processIdentifier: pid)
                Log.ui.notice("Close motion still listed window=\(id) bundle=\(app?.bundleIdentifier ?? "?", privacy: .public) hidden=\(app?.isHidden == true) active=\(app?.isActive == true)")
            }
            Log.ui.notice("Close motion candidates=\(candidates.count) listed=\(existing.count) still_open=\(stillOpen.count) bars=\(bars.count) since_destroy_ms=\(sinceDestroy)")
        }
        // WindowServer can list a closing surface again for a moment. Keep a verified
        // close off the bar through that settle window so it cannot flicker back.
        if verifySince != nil {
            let now = CACurrentMediaTime()
            // Hold only windows WindowServer no longer lists at all. A listed one may
            // just have left the current Space and must come back as soon as it returns.
            for id in closing where !listedIds.contains(id) && bars.contains(where: { $0.closingWindow(in: [id]) != nil }) {
                pendingWindowCloses.begin(windowId: id, timeout: 0.6, now: now)
            }
        }
        let transitions = bars.compactMap { $0.prepareClose(in: closing) }
        renderUI()
        for transition in transitions { transition(config.animationProfile) }
    }

    private func closeWindowOptimistically(windowId: UInt32) {
        let startedAt = CACurrentMediaTime()
        pendingWindowCloses.begin(windowId: windowId, timeout: 2.0, now: startedAt)
        // NativeBarView clears hover before this callback, which already cancels
        // the active preview. Render first so thumbnail teardown and AX work can
        // never delay the visible removal.
        PerformanceMonitor.shared.measureSegment(
            "middle_close_optimistic_render",
            thresholdMs: 16
        ) {
            renderClosingWindows([windowId])
        }
        let optimisticRenderMs = (CACurrentMediaTime() - startedAt) * 1000

        Task { @MainActor [weak self] in
            let submitted: Bool
            if AccessibilityService.closeOwnAppWindow(windowId: windowId) {
                submitted = true
            } else {
                submitted = await WindowCloseWorker.shared.close(windowId: windowId)
            }
            guard let self else { return }
            if !submitted {
                self.pendingWindowCloses.cancel(windowId: windowId)
                self.renderUI()
            } else {
                self.windowManager.invalidateWindow(windowId: windowId)
            }
            self.scheduleWorkspaceRefresh()
            PerformanceMonitor.shared.recordDiagnosticSnapshot(
                "middle_close",
                minIntervalSeconds: 0
            ) {
                let elapsedMs = (CACurrentMediaTime() - startedAt) * 1000
                let pending = self.pendingWindowCloses.windowIds.contains(windowId) ? 1 : 0
                return "submitted=\(submitted ? 1 : 0) pending=\(pending) optimistic_render_ms=\(String(format: "%.2f", optimisticRenderMs)) elapsed_ms=\(String(format: "%.2f", elapsedMs))"
            }
        }
    }

    // MARK: - Reorder Handling

    private func handleReorder(displayId: CGDirectDisplayID, from: Int, to: Int) {
        // Cancel any in-flight drag animation before rebuilding state
        renderer.cancelDrag(displayId: displayId)
        var (panelItems, from, to) = (itemsForDisplay(displayId), from, to)
        if panelItems.contains(where: \.isWindowOverflow) {
            // The overflow item stands for windows that keep their own places, so the
            // move is made in the full list it was drawn from.
            let all = PanelManager.items(currentItems, for: displayId, mode: config.windowDisplayMode)
            guard let move = Self.reorderInFullList(visible: panelItems, all: all, from: from, to: to) else {
                renderUI()
                return
            }
            (panelItems, from, to) = (all, move.from, move.to)
        }
        let systemIndicatorOrder = Self.systemIndicatorMetricOrderAfterReorder(
            items: panelItems,
            from: from,
            to: to
        )
        if config.systemIndicatorPlacement != .free, let systemIndicatorOrder {
            userState.updateSystemIndicatorOrder(systemIndicatorOrder)
            renderUI()
            return
        }

        guard let plan = Self.visibleReorderPlan(
            items: panelItems,
            from: from,
            to: to,
            tabGroups: userState.tabGroups
        ) else {
            renderUI()
            return
        }

        if panelItems[from].isPin {
            if let uuid = displayUUID(displayId), config.pinnedAppOrder[uuid] != plan.pinnedOrder {
                config.pinnedAppOrder[uuid] = plan.pinnedOrder
                config.save()
            }
            renderUI()
            return
        }

        if let systemIndicatorOrder {
            userState.updateSystemIndicatorOrder(systemIndicatorOrder)
        }
        if !plan.windowOrder.isEmpty {
            _ = windowStateStore.applyPreferredWindowOrder(plan.windowOrder)
            windowOrderBook.applyVisibleOrder(windowStateStore.getWindows().map(\.id.raw))
            userState.updateWindowOrder(windowOrderBook.order)
        }
        if !plan.appOrder.isEmpty {
            userState.updateOrder(plan.appOrder)
        }
        if config.systemIndicatorPlacement == .free, !plan.itemOrder.isEmpty {
            userState.updateTaskbarItemOrder(plan.itemOrder)
        }
        renderUI()
    }

    /// Translates a move made on a bar with an overflow item to the full list. The
    /// item lands next to the neighbour it was dropped beside.
    nonisolated static func reorderInFullList(
        visible: [TaskbarItem], all: [TaskbarItem], from: Int, to: Int
    ) -> (from: Int, to: Int)? {
        func place(_ item: TaskbarItem) -> Int? {
            guard let identity = reorderItemIdentity(for: item) else { return nil }
            return all.firstIndex { reorderItemIdentity(for: $0) == identity }
        }
        guard visible.indices.contains(from), (0...visible.count).contains(to),
              let source = place(visible[from]) else { return nil }
        if to > 0, !visible[to - 1].isWindowOverflow {
            return place(visible[to - 1]).map { (source, $0 + 1) }
        }
        // At the start, or just past the overflow item: before the next item.
        guard to < visible.count else { return (source, all.count) }
        return place(visible[to]).map { (source, $0) }
    }

    nonisolated static func visibleReorderPlan(
        items: [TaskbarItem],
        from: Int,
        to: Int,
        tabGroups: [TabGroup]
    ) -> VisibleReorderPlan? {
        guard from >= 0, from < items.count, to >= 0, to <= items.count else { return nil }
        guard to != from, to != from + 1 else { return nil }

        var reordered = items
        let moved = reordered.remove(at: from)
        let adjustedInsertionIndex = to > from ? to - 1 : to
        reordered.insert(moved, at: min(adjustedInsertionIndex, reordered.count))

        let groupsById = Dictionary(uniqueKeysWithValues: tabGroups.map { ($0.id, $0.windowIds) })
        return VisibleReorderPlan(
            // Pinned windows first, so a pin finds the same window after a relaunch.
            windowOrder: (reordered.filter(\.isPin) + reordered.filter { !$0.isPin }).flatMap { representedWindowIds(for: $0, tabGroupsById: groupsById) },
            appOrder: deduped(reordered.compactMap(reorderBundleId(for:))),
            pinnedOrder: deduped(reordered.compactMap { item in
                item.isPin ? item.bundleId : nil
            }),
            itemOrder: deduped(reordered.compactMap(reorderItemIdentity(for:)))
        )
    }

    private nonisolated static func representedWindowIds(
        for item: TaskbarItem,
        tabGroupsById: [String: [UInt32]]
    ) -> [UInt32] {
        switch item {
        case .window(let id, _, _, _, _, _, _, _):
            return [id.raw]
        case .appGroup(_, _, _, let windows, _, _, _, _):
            return windows.map(\.raw)
        case .tabGroup(let id, _, _, _, _, _, _, _):
            return tabGroupsById[id] ?? []
        case .windowOverflow(let windows, _):
            return windows.map(\.raw)
        case .pinnedApp, .launcher, .pluginTile, .customSpacer, .customText, .customLink, .customFolder:
            return []
        }
    }

    private nonisolated static func reorderBundleId(for item: TaskbarItem) -> String? {
        switch item {
        case .window(_, let bundleId, _, _, _, _, _, _),
             .appGroup(let bundleId, _, _, _, _, _, _, _),
             .pinnedApp(let bundleId, _, _),
             .tabGroup(_, let bundleId, _, _, _, _, _, _):
            return bundleId
        case .windowOverflow, .launcher, .pluginTile, .customSpacer, .customText, .customLink, .customFolder:
            return nil
        }
    }

    private nonisolated static func reorderItemIdentity(for item: TaskbarItem) -> String? {
        switch item {
        case .window(let id, _, _, _, _, _, _, _):
            return "window:\(id.raw)"
        case .appGroup(let bundleId, _, _, _, _, _, let screenId, _):
            return "app-group:\(screenId):\(bundleId)"
        case .pinnedApp(let bundleId, let screenId, _):
            return "pinned:\(screenId):\(bundleId)"
        case .launcher(let screenId):
            return "launcher:\(screenId)"
        case .pluginTile(let id, _, _, _, _, let screenId):
            return "plugin:\(screenId):\(id)"
        case .tabGroup(let id, _, _, _, _, _, _, let screenId):
            return "tab-group:\(screenId):\(id)"
        case .windowOverflow:
            return nil
        case .customSpacer(let id, _, let screenId):
            return "custom-spacer:\(screenId.map(String.init) ?? "all"):\(id)"
        case .customText(let id, _, let screenId):
            if id.hasPrefix("system.") {
                return "system:\(screenId.map(String.init) ?? "all"):\(id)"
            }
            return "custom-text:\(screenId.map(String.init) ?? "all"):\(id)"
        case .customLink(let id, _, _, _, let screenId):
            return "custom-link:\(screenId.map(String.init) ?? "all"):\(id)"
        case .customFolder(let id, _, _, _, let screenId):
            return "custom-folder:\(screenId.map(String.init) ?? "all"):\(id)"
        }
    }

    nonisolated static func applyPreferredSystemIndicatorOrder(
        _ current: [TaskbarItem],
        preferred: [String]
    ) -> [TaskbarItem] {
        guard !current.isEmpty, !preferred.isEmpty else { return current }

        var rankByMetric: [String: Int] = [:]
        rankByMetric.reserveCapacity(preferred.count)
        for (rank, metricId) in preferred.enumerated() where rankByMetric[metricId] == nil {
            rankByMetric[metricId] = rank
        }

        return current.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = systemIndicatorMetricId(for: lhs.element).flatMap { rankByMetric[$0] } ?? Int.max
                let rhsRank = systemIndicatorMetricId(for: rhs.element).flatMap { rankByMetric[$0] } ?? Int.max
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    nonisolated static func systemIndicatorMetricOrderAfterReorder(
        items: [TaskbarItem],
        from: Int,
        to: Int
    ) -> [String]? {
        guard from >= 0, from < items.count, to >= 0, to <= items.count else { return nil }
        guard to != from, to != from + 1 else { return nil }
        guard systemIndicatorMetricId(for: items[from]) != nil else { return nil }

        let indicatorIndexes = items.indices.filter { systemIndicatorMetricId(for: items[$0]) != nil }
        guard let first = indicatorIndexes.first, let last = indicatorIndexes.last else { return nil }
        guard from >= first, from <= last, to >= first, to <= last + 1 else { return nil }
        guard (first...last).allSatisfy({ systemIndicatorMetricId(for: items[$0]) != nil }) else { return nil }

        var reordered = items
        let moved = reordered.remove(at: from)
        let adjustedInsertionIndex = to > from ? to - 1 : to
        reordered.insert(moved, at: min(adjustedInsertionIndex, reordered.count))

        let order = deduped(reordered.compactMap(systemIndicatorMetricId(for:)))
        return order.isEmpty ? nil : order
    }

    nonisolated static func systemIndicatorMetricId(for item: TaskbarItem) -> String? {
        if case .customText(let id, _, _) = item, id.hasPrefix("system.") {
            return id
        }
        return nil
    }

    private nonisolated static func deduped<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }

    private nonisolated static func preferredStringOrder(current: [String], preferred: [String]) -> [String] {
        guard !current.isEmpty, !preferred.isEmpty else { return current }
        let currentSet = Set(current)
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(current.count)

        for value in preferred where currentSet.contains(value) && seen.insert(value).inserted {
            result.append(value)
        }
        for value in current where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    private nonisolated static func applyPreferredItemOrder(
        _ current: [TaskbarItem],
        preferred: [String]
    ) -> [TaskbarItem] {
        guard !current.isEmpty, !preferred.isEmpty else { return current }

        var rankByIdentity: [String: Int] = [:]
        rankByIdentity.reserveCapacity(preferred.count)
        for (rank, identity) in preferred.enumerated() where rankByIdentity[identity] == nil {
            rankByIdentity[identity] = rank
        }

        return current.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = reorderItemIdentity(for: lhs.element).flatMap { rankByIdentity[$0] } ?? Int.max
                let rhsRank = reorderItemIdentity(for: rhs.element).flatMap { rankByIdentity[$0] } ?? Int.max
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - Pinned apps

    private func displayUUID(_ id: CGDirectDisplayID) -> String? {
        if let known = displayUUIDs[id] { return known }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) as String? else { return nil }
        displayUUIDs[id] = text
        return text
    }

    private func pinItems(displayIds: [CGDirectDisplayID]) -> [TaskbarItem] {
        guard !config.pins.isEmpty else {
            pinsByDisplay = [:]
            return []
        }
        pinsByDisplay = PinnedAppsComposer.placements(
            pins: config.pins,
            order: config.pinnedAppOrder,
            displays: displayIds.map { .init(id: $0, uuid: displayUUID($0)) },
            main: CGMainDisplayID()
        )
        let running = runningBundleIds ?? Self.runningApps(except: nil)
        runningBundleIds = running
        return displayIds.flatMap { id in
            (pinsByDisplay[id] ?? []).map { pin in
                .pinnedApp(bundleId: pin.bundleId, screenId: UInt32(id), state: PinState(
                    name: appName(pin.bundleId), showsLabel: pin.showsLabel,
                    isRunning: running.contains(pin.bundleId), isOnAllDisplays: pin.allDisplays,
                    displayId: UInt32(id),
                    badge: running.contains(pin.bundleId) ? pinBadges[pin.bundleId] : nil
                ))
            }
        }
    }

    /// About 0.2 ms of Dock work per running pin, away from the main thread.
    private func refreshPinBadges(now: CFAbsoluteTime) {
        guard !config.pins.isEmpty, !isReadingPinBadges, now - pinBadgesReadAt >= Self.pinBadgeInterval,
              let running = runningBundleIds else { return }
        pinBadgesReadAt = now
        let apps = running.intersection(config.pins.map(\.bundleId))
        guard !apps.isEmpty, AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            if !pinBadges.isEmpty { pinBadges = [:]; renderUI() }
            return
        }
        isReadingPinBadges = true
        dockBadgeReader.read(apps, dockPid: dock.processIdentifier) { [weak self] badges in
            guard let self else { return }
            self.isReadingPinBadges = false
            guard let badges else { return }
            let short = badges.mapValues(DockBadgeReader.shortText)
            guard short != self.pinBadges else { return }
            self.pinBadges = short
            self.renderUI()
        }
    }

    private func appName(_ bundleId: String) -> String {
        if let known = appNames[bundleId] { return known }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return "" }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        appNames[bundleId] = name
        return name
    }

    private static func runningApps(except quitPid: pid_t?) -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { app in
            app.isTerminated || app.processIdentifier == quitPid ? nil : app.bundleIdentifier
        })
    }

    /// Updates the running mark when an app without windows opens or quits.
    private func refreshRunningPins(quitPid: pid_t?) {
        guard !config.pins.isEmpty else {
            runningBundleIds = nil
            return
        }
        let running = Self.runningApps(except: quitPid)
        let pinned = Set(config.pins.map(\.bundleId))
        let changed = runningBundleIds.map { pinned.intersection($0) != pinned.intersection(running) } ?? true
        runningBundleIds = running
        if changed { renderUI() }
    }

    // MARK: - Context Action Handling

    private func handleAppContextAction(_ action: AppContextAction) {
        switch action {
        case .openPreferences:
            onOpenPreferences?()
        case .openInspector:
            openInspector(.cpu)
        case .editZones:
            windowCommandService?.zones.editCurrentDisplay()
        case .openWorkspaces:
            windowCommandService?.showWorkspaces()
        case .checkForUpdates:
            onCheckForUpdates?()
        case .quit:
            NSApp.terminate(nil)
        }
    }

    private func rebuildWindowPresentationKeyIndex() {
        let windows = windowStateStore.getWindows()
        var map: [UInt32: String] = [:]
        map.reserveCapacity(windows.count)
        for window in windows {
            map[window.id.raw] = WindowPresentationKey.make(
                bundleId: window.bundleId.raw,
                title: window.title,
                appName: window.appName
            )
        }
        windowPresentationKeyByWindowId = map
    }

    private func applyWindowPresentationOverrides(to items: [TaskbarItem]) -> [TaskbarItem] {
        items.map { item in
            guard case .window(let id, let bundleId, _, let appName, let isHidden, let isMinimized, let screenId, _) = item,
                  let key = windowPresentationKeyByWindowId[id.raw],
                  let override = userState.presentationOverride(for: key),
                  let displayTitle = override.title,
                  !displayTitle.isEmpty else {
                return item
            }
            return .window(
                id: id,
                bundleId: bundleId,
                title: displayTitle,
                appName: appName,
                isHidden: isHidden,
                isMinimized: isMinimized,
                screenId: screenId
            )
        }
    }

    private func presentationBackgroundColorsByDisplay(
        displayIds: [CGDirectDisplayID]
    ) -> [CGDirectDisplayID: [Int: String]] {
        var result: [CGDirectDisplayID: [Int: String]] = [:]
        result.reserveCapacity(displayIds.count)

        for displayId in displayIds {
            let items = itemsForDisplay(displayId)
            var colors: [Int: String] = [:]
            colors.reserveCapacity(items.count)

            for (index, item) in items.enumerated() {
                let hex: String?
                switch item {
                case .window(let id, _, _, _, _, _, _, _):
                    if let key = windowPresentationKeyByWindowId[id.raw] {
                        hex = userState.presentationOverride(for: key)?.colorHex
                    } else {
                        hex = nil
                    }
                case .tabGroup(let groupId, _, _, _, _, _, _, _):
                    hex = userState.tabGroup(withId: groupId)?.colorHex
                default:
                    hex = nil
                }

                if let normalized = PresentationColorPalette.normalizedHex(hex) {
                    colors[index] = normalized
                }
            }

            if !colors.isEmpty {
                result[displayId] = colors
            }
        }

        return result
    }

    private func contextInfo(for item: TaskbarItem) -> NativeBarView.ContextInfo {
        var info = NativeBarView.ContextInfo()
        info.needsPreferences = !config.showMenuBarIcon
        switch item {
        case .window, .appGroup, .pinnedApp:
            // The Dock offers no Quit for Finder either. LiquidBar's own windows just close.
            if let app = runningApp(for: item), app.processIdentifier != getpid(), item.bundleId != "com.apple.finder" {
                info.quit = app.localizedName.map { ($0, app.processIdentifier) }
            }
        default: break
        }
        if case .window(let id, _, _, _, _, _, _, _) = item, let key = windowPresentationKeyByWindowId[id.raw] {
            let override = userState.presentationOverride(for: key)
            info.isRenamed = override?.title?.isEmpty == false
            info.colorHex = override?.colorHex
        }
        return info
    }

    /// Asks the app to quit, as the Dock does. It can still ask about unsaved work.
    /// Only the copy the menu named: if it is gone by now, another one must not take its place.
    private func quitApp(pid: pid_t, bundleId: String) {
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
              (app.bundleIdentifier ?? "") == bundleId else { return }
        guard app.terminate() else {
            NSSound.beep()
            return
        }
        // Still showing a window after a moment: it probably has a question, perhaps behind
        // other windows. An app that is only slow to finish has closed its windows by then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !app.isTerminated, self.windowManager.lastOnScreenOwners.values.contains(where: { $0.pid == pid }) else { return }
            app.activate()
        }
    }

    private func handleContextAction(displayId: CGDirectDisplayID, item: TaskbarItem, action: ContextAction, payload: String?) {
        let bundleId = item.bundleId

        switch action {
        case .openApp:
            AccessibilityService.launchApp(bundleId: bundleId)
        case .quitApp:
            guard let pid = payload.flatMap(pid_t.init) else { return }
            quitApp(pid: pid, bundleId: bundleId)
        case .chooseDesktopLayout:
            windowCommandService?.zones.showMenu(display: displayId) { [weak self] in
                self?.windowCommandService?.showWorkspaces()
            }
        case .close:
            if case .window(let id, _, _, _, _, _, _, _) = item {
                guard ensureAccessibilityTrusted() else { return }
                // The regular removal path animates after the window is gone.
                AccessibilityService.closeWindow(windowId: id.raw)
            }
        case .pin:
            config.pin(bundleId, on: displayUUID(displayId))
            config.save()
            renderUI()
        case .unpin, .togglePinLabel, .togglePinOnAllDisplays:
            guard let pin = pinsByDisplay[displayId]?.first(where: { $0.bundleId == bundleId }) else { return }
            switch action {
            case .togglePinLabel: config.toggleLabel(of: pin)
            case .togglePinOnAllDisplays: config.toggleAllDisplays(of: pin, from: displayUUID(displayId))
            default: config.unpin(pin)
            }
            config.save()
            renderUI()
        case .blacklist:
            if !config.blacklistedApps.contains(bundleId) {
                config.blacklistedApps.append(bundleId)
                config.save()
            }
            renderUI()

        case .renameWindow:
            guard case .window(let id, _, let title, let appName, _, _, _, _) = item else { return }
            renameWindowFlow(windowId: id.raw, fallbackTitle: title, fallbackAppName: appName)

        case .setWindowColor:
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            guard let key = windowPresentationKeyByWindowId[id.raw],
                  let colorHex = PresentationColorPalette.normalizedHex(payload) else { return }
            userState.setWindowColorOverride(key: key, colorHex: colorHex)
            renderUI()

        case .resetWindowTitle:
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            guard let key = windowPresentationKeyByWindowId[id.raw] else { return }
            userState.setWindowTitleOverride(key: key, title: nil)
            renderUI()

        case .resetWindowColor:
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            guard let key = windowPresentationKeyByWindowId[id.raw] else { return }
            userState.setWindowColorOverride(key: key, colorHex: nil)
            renderUI()

        case .createTabGroup:
            guard config.windowTabGroupsEnabled else { return }
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            createTabGroupFlow(displayId: displayId, windowId: id.raw)

        case .addToTabGroup:
            guard config.windowTabGroupsEnabled else { return }
            guard let groupId = payload, !groupId.isEmpty else { return }
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            userState.addWindowToTabGroup(windowId: id.raw, groupId: groupId)
            renderUI()

        case .removeFromTabGroup:
            guard config.windowTabGroupsEnabled else { return }
            guard let groupId = payload, !groupId.isEmpty else { return }
            guard case .window(let id, _, _, _, _, _, _, _) = item else { return }
            userState.removeWindowFromTabGroup(windowId: id.raw, groupId: groupId)
            renderUI()

        case .renameTabGroup:
            guard config.windowTabGroupsEnabled else { return }
            guard let groupId = payload, !groupId.isEmpty else { return }
            renameTabGroupFlow(groupId: groupId)

        case .deleteTabGroup:
            guard config.windowTabGroupsEnabled else { return }
            guard let groupId = payload, !groupId.isEmpty else { return }
            userState.deleteTabGroup(id: groupId)
            expandedTabGroupIdByDisplay.removeValue(forKey: displayId)
            renderUI()

        case .setTabGroupColor:
            guard config.windowTabGroupsEnabled else { return }
            guard case .tabGroup(let groupId, _, _, _, _, _, _, _) = item else { return }
            userState.setTabGroupColor(id: groupId, colorHex: PresentationColorPalette.normalizedHex(payload))
            renderUI()

        case .openCustomItem:
            // Prefer opening from the item itself so plugin-provided custom items work too.
            switch item {
            case .customLink(_, _, let url, _, _):
                guard let u = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
                NSWorkspace.shared.open(u)
            case .customFolder(_, _, let path, _, _):
                let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                NSWorkspace.shared.open(URL(fileURLWithPath: trimmed, isDirectory: true))
            default:
                guard let id = payload, !id.isEmpty else { return }
                openCustomItem(id: id)
            }

        case .editCustomItem:
            guard let id = payload, !id.isEmpty else { return }
            editCustomItemFlow(id: id)

        case .deleteCustomItem:
            guard let id = payload, !id.isEmpty else { return }
            config.customItems.removeAll { $0.id == id }
            config.save()
            renderUI()
        }

        markWindowRefreshNeeded(invalidateCaches: true)
        scheduleWorkspaceRefresh()
    }

    // MARK: - Window Tab Groups

    /// Collapse window items into tab group chips (per display), hiding member windows.
    private func applyTabGroups(
        windowItems: [TaskbarItem],
        displayIds: [CGDirectDisplayID]
    ) -> (items: [TaskbarItem], windowIdToGroupId: [UInt32: String]) {
        guard !userState.tabGroups.isEmpty else {
            return (windowItems, [:])
        }

        // Build membership map: windowId -> groupId. A window can only belong to one group.
        var groupIdByWindowId: [UInt32: String] = [:]
        groupIdByWindowId.reserveCapacity(userState.tabGroups.reduce(0) { $0 + $1.windowIds.count })
        for group in userState.tabGroups {
            for wid in group.windowIds {
                groupIdByWindowId[wid] = group.id
            }
        }

        struct GroupStats {
            var count: Int
            var repBundleId: String
            var allHidden: Bool
            var allDimmed: Bool
        }

        // Compute per-display stats from the *currently visible* window items (after hidden filtering).
        var statsByDisplay: [CGDirectDisplayID: [String: GroupStats]] = [:]
        statsByDisplay.reserveCapacity(displayIds.count)

        for item in windowItems {
            guard case .window(let id, let bundleId, _, _, let isHidden, let isMinimized, let screenId, _) = item else { continue }
            guard let groupId = groupIdByWindowId[id.raw] else { continue }

            let did = CGDirectDisplayID(screenId)
            var byGroup = statsByDisplay[did] ?? [:]
            var stats = byGroup[groupId] ?? GroupStats(count: 0, repBundleId: bundleId, allHidden: true, allDimmed: true)

            stats.count += 1
            if stats.count == 1 {
                stats.repBundleId = bundleId
            }
            stats.allHidden = stats.allHidden && isHidden
            stats.allDimmed = stats.allDimmed && (isHidden || isMinimized)

            byGroup[groupId] = stats
            statsByDisplay[did] = byGroup
        }

        var insertedByDisplay: [CGDirectDisplayID: Set<String>] = [:]
        insertedByDisplay.reserveCapacity(displayIds.count)
        for did in displayIds {
            insertedByDisplay[did] = Set<String>()
        }

        var out: [TaskbarItem] = []
        out.reserveCapacity(windowItems.count)

        for item in windowItems {
            switch item {
            case .window(let id, _, _, _, _, _, let screenId, _):
                if let groupId = groupIdByWindowId[id.raw] {
                    let did = CGDirectDisplayID(screenId)
                    guard let stats = statsByDisplay[did]?[groupId], stats.count > 0 else {
                        // Group has no visible members on this display; don't show chip here.
                        break
                    }
                    if insertedByDisplay[did]?.contains(groupId) != true {
                        insertedByDisplay[did, default: []].insert(groupId)
                        if let group = userState.tabGroup(withId: groupId) {
                            let allMinimized = stats.allDimmed && !stats.allHidden
                            out.append(.tabGroup(
                                id: group.id,
                                representativeBundleId: stats.repBundleId,
                                name: group.name,
                                emoji: group.emoji,
                                windowCount: stats.count,
                                isHidden: stats.allHidden,
                                isMinimized: allMinimized,
                                screenId: UInt32(did)
                            ))
                        }
                    }
                    // Hide member windows from the bar.
                    break
                } else {
                    out.append(item)
                }

            default:
                out.append(item)
            }
        }

        // If a group is expanded but has no visible chip on this display, collapse it.
        var collapse: [CGDirectDisplayID] = []
        collapse.reserveCapacity(expandedTabGroupIdByDisplay.count)
        for (did, expandedId) in expandedTabGroupIdByDisplay {
            if insertedByDisplay[did]?.contains(expandedId) != true {
                collapse.append(did)
            }
        }
        for did in collapse {
            expandedTabGroupIdByDisplay.removeValue(forKey: did)
            hideTabGroupOverlay(displayId: did)
        }

        return (out, groupIdByWindowId)
    }

    private func toggleTabGroupExpanded(displayId: CGDirectDisplayID, groupId: String, itemIndex: Int) {
        if expandedTabGroupIdByDisplay[displayId] == groupId {
            expandedTabGroupIdByDisplay.removeValue(forKey: displayId)
            hideTabGroupOverlay(displayId: displayId)
        } else {
            expandedTabGroupIdByDisplay[displayId] = groupId
            showTabGroupOverlay(displayId: displayId, groupId: groupId, itemIndex: itemIndex)
        }
    }

    private func handleDragHoverChanged(displayId: CGDirectDisplayID, hoverIndex: Int?) {
        guard config.windowTabGroupsEnabled else { return }

        // Resolve hovered tab group id, if any.
        let hoveredGroupId: String?
        if let hoverIndex {
            let items = itemsForDisplay(displayId)
            if hoverIndex >= 0, hoverIndex < items.count,
               case .tabGroup(let groupId, _, _, _, _, _, _, _) = items[hoverIndex] {
                hoveredGroupId = groupId
            } else {
                hoveredGroupId = nil
            }
        } else {
            hoveredGroupId = nil
        }

        if let previous = tabGroupHoverCandidateGroupIdByDisplay[displayId], previous == hoveredGroupId {
            return
        }

        // Cancel any pending expand.
        tabGroupHoverWorkItemByDisplay[displayId]?.cancel()
        tabGroupHoverWorkItemByDisplay.removeValue(forKey: displayId)

        if let hoveredGroupId {
            tabGroupHoverCandidateGroupIdByDisplay[displayId] = hoveredGroupId

            let delay = TimeInterval(config.tabGroupHoverExpandDelayMs) / 1000.0
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.tabGroupHoverCandidateGroupIdByDisplay[displayId] == hoveredGroupId else { return }

                self.expandedTabGroupIdByDisplay[displayId] = hoveredGroupId
                let panelItems = self.itemsForDisplay(displayId)
                if let idx = panelItems.firstIndex(where: { it in
                    if case .tabGroup(let id, _, _, _, _, _, _, _) = it { return id == hoveredGroupId }
                    return false
                }) {
                    self.showTabGroupOverlay(displayId: displayId, groupId: hoveredGroupId, itemIndex: idx)
                }
            }

            tabGroupHoverWorkItemByDisplay[displayId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            tabGroupHoverCandidateGroupIdByDisplay.removeValue(forKey: displayId)
        }
    }

    private func handleDragDropped(displayId: CGDirectDisplayID, sourceIndex: Int, dropIndex: Int?) -> Bool {
        guard config.windowTabGroupsEnabled else { return false }
        guard let dropIndex else { return false }

        let items = itemsForDisplay(displayId)
        guard sourceIndex >= 0, sourceIndex < items.count else { return false }
        guard dropIndex >= 0, dropIndex < items.count else { return false }

        guard case .window(let windowId, _, _, _, _, _, _, _) = items[sourceIndex] else { return false }
        guard case .tabGroup(let groupId, _, _, _, _, _, _, _) = items[dropIndex] else { return false }

        // Stop any pending hover expand for this display.
        tabGroupHoverWorkItemByDisplay[displayId]?.cancel()
        tabGroupHoverWorkItemByDisplay.removeValue(forKey: displayId)
        tabGroupHoverCandidateGroupIdByDisplay.removeValue(forKey: displayId)

        userState.addWindowToTabGroup(windowId: windowId.raw, groupId: groupId)
        expandedTabGroupIdByDisplay[displayId] = groupId
        renderUI()
        return true
    }

    private func showTabGroupOverlay(displayId: CGDirectDisplayID, groupId: String, itemIndex: Int) {
        guard let panel = panelManager.panel(for: displayId) else { return }
        guard let anchor = panel.barView.screenRectForVisualItem(at: itemIndex) else { return }
        guard let group = userState.tabGroup(withId: groupId) else { return }

        // Visible windows for this display + group.
        var windows = windowStateStore.getWindows().filter { group.windowIds.contains($0.id.raw) }
        if config.windowDisplayMode == .perDisplay {
            windows = windows.filter { $0.monitorId.raw == displayId }
        }
        if !config.showHiddenApps {
            windows = windows.filter { !$0.isHidden }
        }
        if !config.showMinimizedWindows {
            windows = windows.filter { !$0.isMinimized }
        }

        guard !windows.isEmpty else {
            expandedTabGroupIdByDisplay.removeValue(forKey: displayId)
            hideTabGroupOverlay(displayId: displayId)
            return
        }

        let overlay: TabGroupOverlayPanel
        if let existing = tabGroupOverlayByDisplay[displayId], existing.tabGroupId == groupId {
            overlay = existing
        } else {
            tabGroupOverlayByDisplay[displayId]?.hide()

            overlay = TabGroupOverlayPanel(groupId: groupId, theme: panel.theme, glassStyle: config.glassStyle)
            overlay.onWindowClicked = { [weak self] wid in
                guard let self else { return }

                if let info = self.windowStateStore.getWindows().first(where: { $0.id.raw == wid }) {
                    if info.isHidden {
                        AccessibilityService.unhideApp(bundleId: info.bundleId.raw)
                        return
                    }
                    if info.isMinimized {
                        guard self.ensureAccessibilityTrusted() else { return }
                        AccessibilityService.unminimizeWindow(windowId: wid)
                        return
                    }
                }

                guard self.ensureAccessibilityTrusted() else { return }
                AccessibilityService.focusWindow(windowId: wid)
            }
            tabGroupOverlayByDisplay[displayId] = overlay
        }

        overlay.updateWindows(windows, iconCache: iconCache)
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        overlay.show(anchorRect: anchor, on: screen, position: panel.position)
    }

    private func hideTabGroupOverlay(displayId: CGDirectDisplayID) {
        tabGroupOverlayByDisplay[displayId]?.hide()
    }

    private func hideAllTabGroupOverlays() {
        for (_, overlay) in tabGroupOverlayByDisplay {
            overlay.hide()
        }
        tabGroupOverlayByDisplay.removeAll()
        expandedTabGroupIdByDisplay.removeAll()

        for (_, work) in tabGroupHoverWorkItemByDisplay {
            work.cancel()
        }
        tabGroupHoverWorkItemByDisplay.removeAll()
        tabGroupHoverCandidateGroupIdByDisplay.removeAll()
    }

    private func renameWindowFlow(windowId: UInt32, fallbackTitle: String, fallbackAppName: String) {
        guard let key = windowPresentationKeyByWindowId[windowId] else { return }

        let originalTitle: String = {
            if let window = windowStateStore.getWindows().first(where: { $0.id.raw == windowId }) {
                return window.title.isEmpty ? window.appName : window.title
            }
            return fallbackTitle.isEmpty ? fallbackAppName : fallbackTitle
        }()
        let currentTitle = userState.presentationOverride(for: key)?.title ?? originalTitle

        let alert = NSAlert()
        alert.messageText = L10n.tr("Rename Window")
        alert.informativeText = L10n.tr("This changes the label shown in LiquidBar only.")
        alert.addButton(withTitle: L10n.tr("Save"))
        alert.addButton(withTitle: L10n.tr("Cancel"))

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        nameField.stringValue = currentTitle
        nameField.placeholderString = originalTitle
        alert.accessoryView = nameField

        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == originalTitle {
            userState.setWindowTitleOverride(key: key, title: nil)
        } else {
            userState.setWindowTitleOverride(key: key, title: name)
        }
        renderUI()
    }

    private func createTabGroupFlow(displayId: CGDirectDisplayID, windowId: UInt32) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Create Tab Group")
        alert.informativeText = L10n.tr("Shows several windows as one item on the bar.")
        alert.addButton(withTitle: L10n.tr("Create"))
        alert.addButton(withTitle: L10n.tr("Cancel"))

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        nameField.placeholderString = L10n.tr("Name (e.g. Work)")

        let emojiField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        emojiField.placeholderString = L10n.tr("Emoji (optional)")

        let stack = NSStackView(views: [nameField, emojiField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        alert.accessoryView = stack

        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let emoji = emojiField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let emojiValue = emoji.isEmpty ? nil : emoji

        let group = userState.createTabGroup(name: name, emoji: emojiValue, colorHex: nil, withWindowId: windowId)
        expandedTabGroupIdByDisplay[displayId] = group.id
        renderUI()
    }

    private func renameTabGroupFlow(groupId: String) {
        guard let group = userState.tabGroup(withId: groupId) else { return }

        let alert = NSAlert()
        alert.messageText = L10n.tr("Rename Tab Group")
        alert.addButton(withTitle: L10n.tr("Save"))
        alert.addButton(withTitle: L10n.tr("Cancel"))

        let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        nameField.stringValue = group.name

        let emojiField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        emojiField.placeholderString = L10n.tr("Emoji (optional)")
        emojiField.stringValue = group.emoji ?? ""

        let stack = NSStackView(views: [nameField, emojiField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        alert.accessoryView = stack

        let resp = alert.runModal()
        guard resp == .alertFirstButtonReturn else { return }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let emoji = emojiField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let emojiValue = emoji.isEmpty ? nil : emoji

        userState.renameTabGroup(id: groupId, name: name, emoji: emojiValue, colorHex: group.colorHex)
        renderUI()
    }

    // MARK: - Launcher

    private func handleLauncherClick() {
        switch LauncherActionResolver.target(for: config) {
        case .application(let bundleId):
            AccessibilityService.launchApp(bundleId: bundleId)
        case .url(let raw):
            guard let url = URL(string: raw) else { return }
            NSWorkspace.shared.open(url)
        case .none:
            return
        }
    }

    // MARK: - Window Commands

    /// QuickHUD (and any local caller) runs window commands by name with a
    /// distributed notification: object = WindowCommand raw value, e.g. "left_third".
    /// Same-user, no permission prompt, delivered immediately even while inactive.
    private var externalWindowCommands: ExternalWindowCommandReceiver?

    private func listenForExternalWindowCommands() {
        guard externalWindowCommands == nil else { return }
        externalWindowCommands = ExternalWindowCommandReceiver { [weak self] command in
            guard let self, self.config.windowCommandsEnabled else { return }
            _ = self.windowCommandService?.perform(command)
        }
    }

    private func configureWindowCommands() {
        listenForExternalWindowCommands()
        if windowCommandService == nil {
            guard config.windowCommandsEnabled else { return }
            windowCommandService = WindowCommandService(
                placementBoundsProvider: { [weak self] in
                    guard let self else { return [:] }
                    return AccessibilityService.windowPlacementBoundsByDisplayId(
                        panels: self.taskbarPanelInfosForWindowPlacement()
                    )
                },
                configProvider: { [weak self] in self?.config ?? Config() }
            )
        }
        windowCommandService?.onPlaced = { [weak self] id in
            guard let self, self.isWindowLayoutMemoryRestoreActive else { return }
            if self.windowLayoutMemoryService.noteUserPlacement(windowId: id) {
                self.cancelWindowLayoutMemoryRestoreWorkItems()
            }
        }
        windowCommandService?.zones.onChange = { [weak self] in self?.renderUI() }
        windowCommandService?.configure(with: config)
        if config.windowCommandsEnabled, !AXIsProcessTrusted() {
            Log.ui.error("Window commands need Accessibility permission")
        }
    }

    // MARK: - Native Switcher

    private func configureSwitcherHotkey() {
        guard config.switcherEnabled else {
            hotkeyMonitor?.unregister()
            switcherSession.unregister()
            hideSwitcher(commitSelection: false)
            return
        }

        let hotkeyRaw = self.config.switcherHotkey
        guard let shortcut = HotkeyShortcut.parse(hotkeyRaw) else {
            Log.ui.error("Invalid switcher hotkey format: \(hotkeyRaw, privacy: .public)")
            hotkeyMonitor?.unregister()
            switcherSession.unregister()
            return
        }

        switcherSession.configure(usesReleaseCommit: shortcut.requiresCGEventTap)

        if hotkeyMonitor == nil {
            hotkeyMonitor = HotkeyMonitor(shouldHandleEventTapPress: { [weak self] isArrow in
                guard let self else { return false }
                return MainActor.assumeIsolated {
                    if isArrow {
                        return self.switcherSession.canCommitOnRelease() && self.switcherPanel?.isVisible == true
                            && self.switcherPanel?.layoutStyle == .overviewGrid && !self.switcherEntries.isEmpty
                    }
                    return self.shouldHandleSwitcherHotkeyPressFastPath()
                }
            }, onPress: { [weak self] context in
                guard let self else { return false }
                return MainActor.assumeIsolated {
                    if let arrow = context.arrowKey {
                        guard self.switcherSession.canCommitOnRelease() else { return false }
                        self.moveSwitcherSelection(arrow: arrow)
                        return true
                    }
                    return self.handleSwitcherHotkeyPressed(direction: context.isReverse ? -1 : 1)
                }
            }, onRelease: { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.handleSwitcherHotkeyReleased()
                }
            })
        }
        hotkeyMonitor?.register(shortcut: shortcut)
        _ = ensureSwitcherPanel()
    }

    private func shouldHandleSwitcherHotkeyPressFastPath() -> Bool {
        guard config.switcherEnabled else { return false }
        // A fading panel remains visible after its session has ended. A
        // second quick press should open a new session instead of escaping.
        return !switcherEntries.isEmpty || !windowStateStore.windows.isEmpty
    }

    private func handleSwitcherHotkeyPressed(direction: Int = 1) -> Bool {
        guard config.switcherEnabled else { return false }
        let start = CACurrentMediaTime()
        if switcherPanel?.isVisible == true, !switcherEntries.isEmpty {
            _ = switcherSession.noteVisiblePress(hasEntries: !switcherEntries.isEmpty)
            cycleSwitcherSelection(direction: direction)
            scheduleSwitcherCommit(primary: switcherSession.shouldSchedulePrimaryCommit)
            recordLiveSwitcherAction(
                action: "cycle",
                startedAt: start,
                count: 1,
                direction: direction,
                success: true
            )
            return true
        }
        let success = beginSwitcherSession(initialDirection: direction)
        recordLiveSwitcherAction(
            action: "open",
            startedAt: start,
            count: 1,
            direction: direction,
            success: success
        )
        return success
    }

    private func handleSwitcherHotkeyReleased() {
        guard switcherSession.canCommitOnRelease() else { return }
        let start = CACurrentMediaTime()
        let entries = switcherEntries.count
        let selectedIndex = switcherSelectedIndex
        hideSwitcher(commitSelection: true)
        recordLiveSwitcherAction(
            action: "commit",
            startedAt: start,
            count: 1,
            direction: 0,
            entries: entries,
            selectedIndex: selectedIndex,
            success: true
        )
    }

    private func recordLiveSwitcherAction(
        action: String,
        startedAt: CFTimeInterval,
        count: Int,
        direction: Int,
        entries: Int? = nil,
        selectedIndex: Int? = nil,
        success: Bool
    ) {
        PerformanceMonitor.shared.recordSwitcherAction(
            action: action,
            durationMs: (CACurrentMediaTime() - startedAt) * 1000.0,
            count: count,
            direction: direction,
            entries: entries ?? switcherEntries.count,
            selectedIndex: selectedIndex ?? switcherSelectedIndex,
            success: success
        )
    }

    private func currentSwitcherCandidateWindows() -> [WindowInfo] {
        if config.switcherWindowScope == .allDisplays || cachedFocusDisplayId == nil {
            return windowStateStore.logicalWindows()
        }
        return Self.switcherCandidateWindows(
            windows: windowStateStore.getWindows(),
            scope: config.switcherWindowScope,
            focusDisplayId: cachedFocusDisplayId
        )
    }

    private func makeSwitcherPanelEntries(
        windows: [WindowInfo],
        selectedIndex: Int
    ) -> [WindowSwitcherPanel.Entry] {
        windows.enumerated().map { index, info in
            let aspectRatio = WindowSwitcherPanel.aspectRatio(for: info.bounds)
            let targetSize = WindowSwitcherPanel.thumbnailTargetSize(
                layoutStyle: config.switcherLayoutStyle,
                selected: index == selectedIndex,
                aspectRatio: aspectRatio
            )
            let icon = iconCache.getIcon(bundleId: info.bundleId.raw)
            let thumbnail = config.switcherThumbnailsEnabled ? thumbnailService.firstFrame(
                windowId: CGWindowID(info.id.raw), targetSizePoints: targetSize
            ) : icon
            return WindowSwitcherPanel.Entry(
                windowId: info.id.raw,
                title: info.title.isEmpty ? info.appName : info.title,
                appName: info.appName,
                icon: icon,
                thumbnail: thumbnail,
                aspectRatio: aspectRatio,
                isDimmed: info.isHidden || info.isMinimized
            )
        }
    }

    /// Prewarm only needs to re-run when the set of switchable windows (or the panel
    /// style) changes. MRU order, selection, and window sizes change on nearly every
    /// focus change or resize; including them made prewarm re-run constantly, and
    /// each run could start ScreenCaptureKit work in replayd and WindowServer.
    nonisolated static func switcherPrewarmSignature(
        layoutStyle: SwitcherLayoutStyle,
        glassStyle: GlassStyle,
        windowIds: [UInt32]
    ) -> String {
        let ids = windowIds.sorted().map(String.init).joined(separator: ",")
        return "\(layoutStyle.rawValue)|\(glassStyle.rawValue)|\(ids)"
    }

    private var prewarmInputs: PrewarmInputs {
        PrewarmInputs(
            revision: windowStateStore.revision, mru: switcherMRUWindowIds,
            focused: cachedFocusInfo.windowId ?? windowManager.lastFrontmostWindowId,
            display: config.switcherWindowScope == .focusedDisplay ? cachedFocusDisplayId : nil,
            layout: config.switcherLayoutStyle, glass: config.glassStyle
        )
    }

    private func scheduleSwitcherPrewarm() {
        guard !isPollingPausedWhileInactive, config.switcherEnabled, config.switcherThumbnailsEnabled,
              !isSwitcherThumbnailPrewarmDisabledByEnv,
              switcherPanel?.isVisible != true else { return }
        // Pending work reads the latest state. Repeated AX notifications
        // must not keep pushing the first capture further into the future.
        guard switcherPrewarmWorkItem == nil,
              lastVisitedSwitcherWindow != nil || completedPrewarmInputs != prewarmInputs else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if lastVisitedSwitcherWindow == nil, deferredPrewarmInputs == prewarmInputs,
           now >= lastSwitcherPrewarmAt, now - lastSwitcherPrewarmAt < Self.switcherPrewarmActivityInterval {
            return
        }
        let delay = Self.switcherPrewarmDelay(
            now: now,
            lastSwitcherEndedAt: lastSwitcherEndedAt,
            afterCloseDelay: switcherPrewarmAfterCloseDelay
        )
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.switcherPrewarmWorkItem = nil
            self.prewarmSwitcherPanelIfNeeded()
        }
        switcherPrewarmWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func prewarmSwitcherPanelIfNeeded() {
        guard config.switcherEnabled, config.switcherThumbnailsEnabled,
              !isSwitcherThumbnailPrewarmDisabledByEnv,
              switcherPanel?.isVisible != true else { return }
        guard CFAbsoluteTimeGetCurrent() - lastSwitcherEndedAt >= switcherPrewarmAfterCloseDelay else {
            scheduleSwitcherPrewarm()
            return
        }
        let inputs = prewarmInputs
        deferredPrewarmInputs = nil
        let windows = Self.orderedSwitcherWindows(
            windows: currentSwitcherCandidateWindows(),
            mruWindowIds: switcherMRUWindowIds
        )
        let visited = lastVisitedSwitcherWindow
        lastVisitedSwitcherWindow = nil
        guard !windows.isEmpty else {
            switcherPrewarmSignature = ""
            completedPrewarmInputs = inputs
            return
        }

        let focusedId = inputs.focused
        let selected = Self.initialSwitcherSelectedIndex(
            entries: windows,
            focusedWindowId: focusedId,
            initialDirection: 1
        )
        let signature = Self.switcherPrewarmSignature(
            layoutStyle: config.switcherLayoutStyle,
            glassStyle: config.glassStyle,
            windowIds: windows.map(\.id.raw)
        )
        let activitySignature = Self.switcherPrewarmActivitySignature(
            windows: windows,
            selectedIndex: selected
        )
        let now = CFAbsoluteTimeGetCurrent()
        // A held session is cache-only. A card beyond the first eight may
        // never have been captured. Repair one actual miss after closing.
        if let visited, let info = windows.first(where: { $0.id.raw == visited }) {
            let size = WindowSwitcherPanel.thumbnailTargetSize(
                layoutStyle: config.switcherLayoutStyle, selected: true,
                aspectRatio: WindowSwitcherPanel.aspectRatio(for: info.bounds)
            )
            if thumbnailService.cachedThumbnail(windowId: visited, targetSizePoints: size) == nil {
                let scale = NSScreen.screens.first { $0.displayId == info.monitorId.raw }?.backingScaleFactor ?? 2
                thumbnailService.prefetchWindowThumbnail(
                    windowId: visited, targetSizePoints: size, screenScale: scale,
                    reuseImagesYoungerThan: thumbnailService.prewarmReuseAge
                )
            }
        }
        let activityChanged = activitySignature != switcherPrewarmActivitySignature
        guard Self.shouldRunSwitcherPrewarm(
            windowSetChanged: signature != switcherPrewarmSignature,
            activityChanged: activityChanged,
            now: now,
            lastPrewarmAt: lastSwitcherPrewarmAt
        ) else {
            // Rate-limited changes still need a pass once the interval elapses.
            if activityChanged { deferredPrewarmInputs = inputs }
            else { completedPrewarmInputs = inputs }
            return
        }

        let targetScreen = targetScreenForSwitcherSelection(entries: windows, selectedIndex: selected)
        // Only build views for a changed inventory. Selection and MRU changes
        // need fresh captures, but show() will position the cards on demand.
        if signature != switcherPrewarmSignature || switcherPanel == nil {
            let panel = ensureSwitcherPanel()
            panel.setAnimationProfile(config.animationProfile)
            panel.prewarm(
                entries: windows.map { info in
                    WindowSwitcherPanel.Entry(
                        windowId: info.id.raw, title: info.title.isEmpty ? info.appName : info.title,
                        appName: info.appName, icon: nil, thumbnail: nil,
                        aspectRatio: WindowSwitcherPanel.aspectRatio(for: info.bounds),
                        isDimmed: info.isHidden || info.isMinimized
                    )
                },
                selectedIndex: selected, on: targetScreen
            )
        }
        prefetchSwitcherThumbnails(windows: windows, selectedIndex: selected, targetScreen: targetScreen)
        queueSwitcherFill(windows: windows, selectedIndex: selected)
        switcherPrewarmSignature = signature
        switcherPrewarmActivitySignature = activitySignature
        completedPrewarmInputs = inputs
        lastSwitcherPrewarmAt = now
    }

    private static let switcherFillInterval: TimeInterval = 0.5
    private static let switcherFillScale: CGFloat = 2

    /// The first grid page past the windows prewarm keeps fresh, most recent first.
    nonisolated static func switcherFillIndices(count: Int, selectedIndex: Int) -> [Int] {
        let fresh = Set(switcherPrewarmThumbnailIndices(count: count, selectedIndex: selectedIndex))
        return (0..<min(count, SwitcherGrid.maxVisible)).filter { !fresh.contains($0) }
    }

    /// Gives the other cards on the first grid page one image each, at the size they are shown.
    private func queueSwitcherFill(windows: [WindowInfo], selectedIndex: Int) {
        switcherFillQueue = []
        switcherFillTried.formIntersection(windows.map(\.id.raw))
        guard config.switcherLayoutStyle == .overviewGrid else { return }
        let indices = Self.switcherFillIndices(count: windows.count, selectedIndex: selectedIndex).filter {
            !switcherFillTried.contains(windows[$0].id.raw)
                && thumbnailService.cachedThumbnail(windowId: windows[$0].id.raw) == nil
        }
        guard !indices.isEmpty else { return }
        let aspects = windows.map { WindowSwitcherPanel.aspectRatio(for: $0.bounds) }
        let heights = SwitcherGrid.previewPixelHeights(
            aspects: aspects, screens: NSScreen.screens.map { ($0.visibleFrame, $0.backingScaleFactor) }
        )
        switcherFillQueue = indices.compactMap { index in
            let limit = WindowSwitcherPanel.thumbnailTargetSize(
                layoutStyle: .overviewGrid, selected: false, aspectRatio: aspects[index]
            )
            let height = min(limit.height, heights[index] / Self.switcherFillScale)
            guard height > 0 else { return nil }
            return (windows[index].id.raw, CGSize(width: limit.width * height / limit.height, height: height))
        }
        scheduleSwitcherFill()
    }

    private func scheduleSwitcherFill() {
        guard switcherFillWorkItem == nil, !switcherFillQueue.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.switcherFillWorkItem = nil
            self.fillNextSwitcherThumbnail()
        }
        switcherFillWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.switcherFillInterval, execute: work)
    }

    private func fillNextSwitcherThumbnail() {
        // The next prewarm pass queues whatever is still missing.
        guard !isPollingPausedWhileInactive, config.switcherEnabled, config.switcherThumbnailsEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            switcherFillQueue = []
            return
        }
        guard switcherPanel?.isVisible != true else { return scheduleSwitcherFill() }
        while let next = switcherFillQueue.first {
            switch thumbnailService.fillIfEmpty(windowId: next.id, size: next.size, scale: Self.switcherFillScale) {
            case .busy:
                return scheduleSwitcherFill()
            case .full:
                switcherFillQueue = []
                return
            case .started:
                switcherFillTried.insert(next.id)
                switcherFillQueue.removeFirst()
                return scheduleSwitcherFill()
            case .notNeeded:
                switcherFillQueue.removeFirst()
            }
        }
    }

    /// Order, selection, and sizes: changes that may leave switcher thumbnails stale
    /// or mis-sized, but don't need an immediate pass.
    private nonisolated static func switcherPrewarmActivitySignature(
        windows: [WindowInfo],
        selectedIndex: Int
    ) -> String {
        let entries = windows.map { info in
            "\(info.id.raw):\(Int(info.bounds.width.rounded()))x\(Int(info.bounds.height.rounded()))"
        }
        return "\(selectedIndex)|\(entries.joined(separator: ","))"
    }

    nonisolated static func shouldRunSwitcherPrewarm(
        windowSetChanged: Bool,
        activityChanged: Bool,
        now: CFAbsoluteTime,
        lastPrewarmAt: CFAbsoluteTime,
        activityInterval: CFAbsoluteTime = switcherPrewarmActivityInterval
    ) -> Bool {
        if windowSetChanged { return true }
        guard activityChanged else { return false }
        let elapsed = now - lastPrewarmAt
        return elapsed < 0 || elapsed >= activityInterval
    }

    nonisolated static func switcherPrewarmDelay(
        now: CFAbsoluteTime,
        lastSwitcherEndedAt: CFAbsoluteTime,
        afterCloseDelay: TimeInterval
    ) -> TimeInterval {
        max(0.05, afterCloseDelay - (now - lastSwitcherEndedAt))
    }

    private func beginSwitcherSession(initialDirection: Int = 1, scheduleCommit: Bool = true) -> Bool {
        hideAllPreviews()
        hideAllTabGroupOverlays()
        hidePluginCard()

        let windows = currentSwitcherCandidateWindows()
        if windows.isEmpty { return false }

        let focusedId = AccessibilityService.focusedWindowId()
        switcherDisplayId = Self.switcherDisplayId(
            focusedWindowId: focusedId,
            windows: windows,
            cachedFocusDisplayId: cachedFocusDisplayId,
            pointerDisplayId: NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }?.displayId
        )
        switcherMRUWindowIds = Self.updatedSwitcherMRUOrder(
            previous: switcherMRUWindowIds,
            focusedWindowId: focusedId,
            liveWindowIds: Set(windows.map(\.id.raw))
        )
        switcherEntries = Self.orderedSwitcherWindows(
            windows: windows,
            mruWindowIds: switcherMRUWindowIds
        )
        switcherSelectedIndex = Self.initialSwitcherSelectedIndex(
            entries: switcherEntries,
            focusedWindowId: focusedId,
            initialDirection: initialDirection
        )

        let sessionToken = switcherSession.beginSession()
        if config.switcherThumbnailsEnabled {
            thumbnailService.onPrewarmImage = { [weak self] id, image in
                guard let self, self.switcherSession.isCurrentToken(sessionToken),
                      self.switcherPanel?.isVisible == true else { return }
                self.switcherPanel?.updateThumbnail(windowId: id, image: image)
            }
        }
        refreshSwitcherPanel(sessionToken: sessionToken)
        if scheduleCommit {
            scheduleSwitcherCommit(primary: switcherSession.shouldSchedulePrimaryCommit)
        }
        return true
    }

    private func cycleSwitcherSelection(direction: Int) {
        guard !switcherEntries.isEmpty else { return }
        let count = switcherEntries.count
        switcherSelectedIndex = (switcherSelectedIndex + direction + count) % count
        scheduleSwitcherSelectionVisualUpdate(sessionToken: switcherSession.token)
    }

    private func scheduleSwitcherSelectionVisualUpdate(sessionToken: UInt64) {
        pendingSwitcherSelectionVisualUpdate = (switcherSelectedIndex, sessionToken)
        guard !switcherSelectionVisualUpdateScheduled else { return }
        switcherSelectionVisualUpdateScheduled = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.switcherSelectionVisualUpdateScheduled = false

            guard let pending = self.pendingSwitcherSelectionVisualUpdate else { return }
            self.pendingSwitcherSelectionVisualUpdate = nil
            guard self.switcherSession.isCurrentToken(pending.token),
                  self.switcherPanel?.isVisible == true,
                  self.switcherEntries.indices.contains(pending.index) else {
                return
            }

            self.switcherPanel?.setSelectedIndex(pending.index)
            self.scheduleSwitcherThumbnailCapture(sessionToken: pending.token)
        }
    }

    private func scheduleSwitcherCommit(primary: Bool = true) {
        switcherCommitWorkItem?.cancel()
        switcherCommitWorkItem = nil
        guard primary else { return }

        let hoverDerived = TimeInterval(config.hoverDelayMs) / 1000.0
        // Keep keyboard switcher commit snappy by default; still allow extra time
        // when users configure a non-zero hover delay.
        let delay = min(0.32, max(0.16, hoverDerived + 0.18))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.switcherCommitWorkItem = nil
            self.hideSwitcher(commitSelection: true)
        }
        switcherCommitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshSwitcherPanel(sessionToken: UInt64) {
        guard !switcherEntries.isEmpty else { return }
        guard switcherSelectedIndex >= 0 && switcherSelectedIndex < switcherEntries.count else { return }

        let panel = ensureSwitcherPanel()
        panel.setAnimationProfile(config.animationProfile)

        let targetScreen = targetScreenForSwitcherSelection()
        panel.update(
            entries: makeSwitcherPanelEntries(windows: switcherEntries, selectedIndex: switcherSelectedIndex),
            selectedIndex: switcherSelectedIndex,
            ensureSelectedVisible: false,
            visibleFrame: targetScreen?.visibleFrame
        )
        panel.onGridScroll = { [weak self] in
            guard let self, self.switcherSession.isCurrentToken(sessionToken) else { return }
            self.scheduleSwitcherThumbnailCapture(sessionToken: sessionToken)
        }

        panel.show(on: targetScreen)

        switcherThumbnailWorkItem?.cancel()
        switcherThumbnailWorkItem = nil
        scheduleSwitcherThumbnailCapture(sessionToken: sessionToken)
    }

    private func ensureSwitcherPanel() -> WindowSwitcherPanel {
        if let panel = switcherPanel, panel.layoutStyle != config.switcherLayoutStyle {
            panel.close()
            switcherPanel = nil
        }
        if switcherPanel == nil {
            let preferredTheme = panelManager.allPanels.first?.theme ?? config.theme
            switcherPanel = WindowSwitcherPanel(
                theme: preferredTheme,
                glassStyle: config.glassStyle,
                layoutStyle: config.switcherLayoutStyle
            )
        }
        let panel = switcherPanel!
        panel.onEntryClick = { [weak self] windowId in
            MainActor.assumeIsolated {
                self?.handleSwitcherEntryClick(windowId: windowId)
            }
        }
        panel.setAnimationProfile(config.animationProfile)
        return panel
    }

    /// The open switcher stays on the display the user was working on, however
    /// far the selection moves. It used to follow the selected window, so it
    /// opened on another display whenever the next window was there.
    private func targetScreenForSwitcherSelection() -> NSScreen? {
        if let switcherDisplayId, let screen = NSScreen.screens.first(where: { $0.displayId == switcherDisplayId }) {
            return screen
        }
        return targetScreenForSwitcherSelection(entries: switcherEntries, selectedIndex: switcherSelectedIndex)
    }

    /// Where a prewarmed switcher will most likely open: the focused display.
    private func targetScreenForSwitcherSelection(entries: [WindowInfo], selectedIndex: Int) -> NSScreen? {
        if let cachedFocusDisplayId, let screen = NSScreen.screens.first(where: { $0.displayId == cachedFocusDisplayId }) {
            return screen
        }
        guard entries.indices.contains(selectedIndex) else { return nil }
        let selected = entries[selectedIndex]
        return NSScreen.screens.first { $0.displayId == selected.monitorId.raw }
    }

    /// The display of the focused window; else the last known focused display;
    /// else the display under the pointer. Nil leaves the choice to the panel.
    nonisolated static func switcherDisplayId(
        focusedWindowId: UInt32?,
        windows: [WindowInfo],
        cachedFocusDisplayId: CGDirectDisplayID?,
        pointerDisplayId: CGDirectDisplayID?
    ) -> CGDirectDisplayID? {
        if let focusedWindowId, let focused = windows.first(where: { $0.id.raw == focusedWindowId }) {
            return focused.monitorId.raw
        }
        return cachedFocusDisplayId ?? pointerDisplayId
    }

    private func captureSwitcherThumbnails(sessionToken: UInt64, targetScreen: NSScreen?) {
        let fallbackScale = targetScreen?.backingScaleFactor ?? 2.0
        let indices = switcherPanel?.missingGridThumbnails() ?? Self.switcherThumbnailIndices(
            count: switcherEntries.count,
            selectedIndex: switcherSelectedIndex
        )
        for index in indices {
            guard switcherEntries.indices.contains(index) else { continue }
            let info = switcherEntries[index]
            let targetSize = WindowSwitcherPanel.thumbnailTargetSize(
                layoutStyle: config.switcherLayoutStyle,
                selected: index == switcherSelectedIndex,
                aspectRatio: WindowSwitcherPanel.aspectRatio(for: info.bounds)
            )
            thumbnailService.captureWindowThumbnail(
                windowId: CGWindowID(info.id.raw),
                targetSizePoints: targetSize,
                screenScale: fallbackScale,
                producer: ThumbnailCaptureContext.switcher.producer,
                preferCachedImage: info.isHidden || info.isMinimized
            ) { [weak self] image in
                guard let self else { return }
                guard self.switcherSession.isCurrentToken(sessionToken) else { return }
                self.switcherPanel?.updateThumbnail(windowId: info.id.raw, image: image)
            }
        }
    }

    private func prefetchSwitcherThumbnails(
        windows: [WindowInfo],
        selectedIndex: Int,
        targetScreen: NSScreen?
    ) {
        let fallbackScale = targetScreen?.backingScaleFactor ?? 2.0
        let indices = Self.switcherPrewarmThumbnailIndices(
            count: windows.count,
            selectedIndex: selectedIndex
        )
        for index in indices {
            guard windows.indices.contains(index) else { continue }
            let info = windows[index]
            let targetSize = WindowSwitcherPanel.thumbnailTargetSize(
                layoutStyle: config.switcherLayoutStyle,
                selected: index == selectedIndex,
                aspectRatio: WindowSwitcherPanel.aspectRatio(for: info.bounds)
            )
            // Live Cmd-Tab sessions do not capture (docs/PERFORMANCE.md), so prewarm is
            // what keeps switcher thumbnails present. Reuse anything younger than the
            // service's prewarm reuse age (well inside last-good retention) instead of
            // re-capturing on every pass.
            thumbnailService.prefetchWindowThumbnail(
                windowId: CGWindowID(info.id.raw),
                targetSizePoints: targetSize,
                screenScale: fallbackScale,
                producer: ThumbnailCaptureContext.prewarm.producer,
                preferCachedImage: info.isHidden || info.isMinimized,
                reuseImagesYoungerThan: thumbnailService.prewarmReuseAge
            )
        }
    }

    private func scheduleSwitcherThumbnailCapture(sessionToken: UInt64) {
        switcherThumbnailWorkItem?.cancel()
        guard config.switcherThumbnailsEnabled else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.switcherThumbnailWorkItem = nil
            guard Self.shouldRunSwitcherThumbnailCapture(
                sessionIsCurrent: self.switcherSession.isCurrentToken(sessionToken),
                panelVisible: self.switcherPanel?.isVisible == true,
                releaseCommitActive: self.switcherSession.canCommitOnRelease(),
                layout: self.config.switcherLayoutStyle
            ) else {
                return
            }
            self.captureSwitcherThumbnails(
                sessionToken: sessionToken,
                targetScreen: self.targetScreenForSwitcherSelection()
            )
        }
        switcherThumbnailWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + switcherThumbnailStableDelay, execute: work)
    }

    nonisolated static func shouldRunSwitcherThumbnailCapture(
        sessionIsCurrent: Bool,
        panelVisible: Bool,
        releaseCommitActive: Bool,
        layout: SwitcherLayoutStyle
    ) -> Bool {
        sessionIsCurrent && panelVisible && (!releaseCommitActive || layout == .overviewGrid)
    }

    nonisolated static func switcherThumbnailIndices(
        count: Int,
        selectedIndex: Int,
        leadingCount: Int = 6,
        neighborRadius: Int = 2,
        maxCount: Int = 8
    ) -> [Int] {
        guard count > 0, maxCount > 0 else { return [] }

        let selected = min(max(selectedIndex, 0), count - 1)
        var result: [Int] = []
        result.reserveCapacity(min(maxCount, count))
        var seen = Set<Int>()
        seen.reserveCapacity(min(maxCount, count))

        func append(_ index: Int) {
            guard result.count < maxCount,
                  index >= 0,
                  index < count,
                  seen.insert(index).inserted else {
                return
            }
            result.append(index)
        }

        append(selected)
        if neighborRadius > 0 {
            for offset in 1...neighborRadius {
                append(selected - offset)
                append(selected + offset)
            }
        }

        for index in 0..<min(max(leadingCount, 0), count) {
            append(index)
        }

        var index = 0
        while result.count < min(maxCount, count), index < count {
            append(index)
            index += 1
        }

        return result
    }

    nonisolated static func switcherPrewarmThumbnailIndices(
        count: Int,
        selectedIndex: Int
    ) -> [Int] {
        switcherThumbnailIndices(
            count: count,
            selectedIndex: selectedIndex,
            leadingCount: 6,
            neighborRadius: 2,
            maxCount: 8
        )
    }

    private func hideSwitcher(commitSelection: Bool) {
        thumbnailService.onPrewarmImage = nil
        switcherCommitWorkItem?.cancel()
        switcherCommitWorkItem = nil
        switcherThumbnailWorkItem?.cancel()
        switcherThumbnailWorkItem = nil
        pendingSwitcherSelectionVisualUpdate = nil
        switcherSelectionVisualUpdateScheduled = false
        invalidateThumbnailRequests(for: ThumbnailCaptureContext.switcher.producer)
        lastSwitcherEndedAt = CFAbsoluteTimeGetCurrent()

        if config.switcherThumbnailsEnabled, switcherEntries.indices.contains(switcherSelectedIndex) {
            lastVisitedSwitcherWindow = switcherEntries[switcherSelectedIndex].id.raw
        }
        if commitSelection,
           switcherSelectedIndex >= 0,
           switcherSelectedIndex < switcherEntries.count {
            activateSwitcherWindow(switcherEntries[switcherSelectedIndex])
        }

        switcherPanel?.hide()
        switcherEntries.removeAll(keepingCapacity: false)
        switcherSelectedIndex = 0
        switcherDisplayId = nil
        _ = switcherSession.finish(commitSelection: commitSelection)
    }

    private func activateSwitcherWindow(_ info: WindowInfo) {
        if info.isHidden {
            AccessibilityService.unhideApp(bundleId: info.bundleId.raw)
        }
        if info.isMinimized {
            guard ensureAccessibilityTrusted() else { return }
            AccessibilityService.unminimizeWindow(windowId: info.id.raw)
        }
        guard ensureAccessibilityTrusted() else { return }
        AccessibilityService.focusWindow(windowId: info.id.raw)
        switcherMRUWindowIds = Self.updatedSwitcherMRUOrder(
            previous: switcherMRUWindowIds,
            focusedWindowId: info.id.raw,
            liveWindowIds: Set(windowStateStore.windows.keys.map(\.raw))
        )
    }

    private func handleSwitcherEntryClick(windowId: UInt32) {
        guard switcherPanel?.isVisible == true,
              let idx = switcherEntries.firstIndex(where: { $0.id.raw == windowId }) else {
            return
        }
        switcherSelectedIndex = idx
        switcherPanel?.setSelectedIndex(idx)
        hideSwitcher(commitSelection: true)
    }

    private func moveSwitcherSelection(arrow: UInt16) {
        let direction = arrow == 123 || arrow == 126 ? -1 : 1
        if arrow == 125 || arrow == 126,
           let next = switcherPanel?.verticalNeighbor(of: switcherSelectedIndex, direction: direction) {
            switcherSelectedIndex = next
            scheduleSwitcherSelectionVisualUpdate(sessionToken: switcherSession.token)
        } else {
            cycleSwitcherSelection(direction: direction)
        }
        scheduleSwitcherCommit(primary: switcherSession.shouldSchedulePrimaryCommit)
    }

    private func handleSwitcherLocalEvent(_ event: NSEvent) -> Bool {
        guard !switcherEntries.isEmpty, switcherPanel?.isVisible == true else { return false }

        switch event.type {
        case .keyDown:
            switch event.keyCode {
            case 48: // tab
                let backwards = event.modifierFlags.contains(.shift)
                cycleSwitcherSelection(direction: backwards ? -1 : 1)
                scheduleSwitcherCommit(primary: switcherSession.shouldSchedulePrimaryCommit)
                return true

            case 123...126:
                moveSwitcherSelection(arrow: event.keyCode)
                return true

            case 36, 76, 49: // return/enter/space
                hideSwitcher(commitSelection: true)
                return true

            case 53: // escape
                hideSwitcher(commitSelection: false)
                return true

            default:
                // Any other key closes the switcher without consuming the keypress.
                hideSwitcher(commitSelection: false)
                return false
            }

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let point = screenPointForEvent(event)
            if switcherPanel?.frame.contains(point) == true {
                return false
            }
            hideSwitcher(commitSelection: false)
            return false

        default:
            return false
        }
    }

    private func screenPointForEvent(_ event: NSEvent) -> NSPoint {
        if let window = event.window {
            let rect = NSRect(origin: event.locationInWindow, size: .zero)
            return window.convertToScreen(rect).origin
        }
        return NSEvent.mouseLocation
    }

    // MARK: - Process Inspector

    private func openInspector(_ metric: SystemIndicatorMetric) {
        let companion = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LiquidScope.app")
        guard FileManager.default.isExecutableFile(atPath: companion.appendingPathComponent("Contents/MacOS/LiquidScope").path),
              let route = URL(string: "liquidscope://" + (metric == .ram ? "memory" : metric.rawValue)) else {
            AccessibilityService.launchApp(bundleId: "com.apple.ActivityMonitor")
            return
        }
        NSWorkspace.shared.open([route], withApplicationAt: companion, configuration: .init()) { _, error in
            if error != nil {
                Task { @MainActor in AccessibilityService.launchApp(bundleId: "com.apple.ActivityMonitor") }
            }
        }
    }

    // MARK: - Plugin Tile Cards

    private func togglePluginCard(
        displayId: CGDirectDisplayID,
        itemIndex: Int,
        tileId: String,
        providerId: String?,
        title: String
    ) {
        guard let panel = panelManager.panel(for: displayId) else { return }
        guard let anchorRect = panel.barView.screenRectForVisualItem(at: itemIndex) else { return }
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }

        if config.tilePopupSingleton,
           pluginCardTileId == tileId,
           pluginCardPanel?.isVisible == true {
            hidePluginCard()
            return
        }

        let card: PluginControlCardPanel
        if let existing = pluginCardPanel {
            card = existing
        } else {
            let created = PluginControlCardPanel(theme: panel.theme, glassStyle: config.glassStyle)
            created.onAction = { [weak self] actionId in
                guard let self,
                      let providerId = self.pluginCardProviderId else { return }
                Task {
                    await self.providerRuntime.performAction(
                        providerId: providerId,
                        actionId: actionId,
                        payload: nil,
                        timeoutMs: self.config.providerTimeoutMs,
                        circuitBreakerThreshold: self.config.providerCircuitBreakerThreshold
                    )
                    await self.refreshPluginCardState(titleFallback: title)
                }
            }
            pluginCardPanel = created
            card = created
        }
        card.setAnimationProfile(config.animationProfile)

        pluginCardTileId = tileId
        pluginCardProviderId = providerId
        pluginCardDisplayId = displayId

        let loadingState: ProviderPanelState = providerId == nil
            ? .disconnected(title: title, subtitle: "No provider configured")
            : ProviderPanelState(
                title: title,
                subtitle: "Loading…",
                progressCurrent: nil,
                progressTotal: nil,
                health: .degraded,
                actions: []
            )
        card.update(tileTitle: title, state: loadingState)
        card.show(anchorRect: anchorRect, on: screen, position: panel.position)

        guard config.providerRuntimeEnabled, let providerId else { return }
        Task {
            await refreshPluginCardState(titleFallback: title)
            guard pluginCardProviderId == providerId else { return }
        }
    }

    private func refreshPluginCardState(titleFallback: String) async {
        guard config.providerRuntimeEnabled,
              let providerId = pluginCardProviderId,
              let card = pluginCardPanel else { return }

        let state = await providerRuntime.fetchPanelState(
            providerId: providerId,
            timeoutMs: config.providerTimeoutMs,
            circuitBreakerThreshold: config.providerCircuitBreakerThreshold,
            fallbackTitle: titleFallback
        )
        await MainActor.run {
            guard self.pluginCardProviderId == providerId else { return }
            card.update(tileTitle: titleFallback, state: state)
        }
    }

    private func hidePluginCard() {
        pluginCardPanel?.hide()
        pluginCardTileId = nil
        pluginCardProviderId = nil
        pluginCardDisplayId = nil
    }

    // MARK: - Custom Items

    private func openCustomItem(id: String) {
        guard let item = config.customItems.first(where: { $0.id == id }) else { return }
        switch item {
        case .spacer, .text:
            return
        case .link(_, _, let url, _):
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let u = URL(string: trimmed) else { return }
            NSWorkspace.shared.open(u)
        case .folder(_, _, let path, _):
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: trimmed, isDirectory: true))
        }
    }

    private func editCustomItemFlow(id: String) {
        guard let idx = config.customItems.firstIndex(where: { $0.id == id }) else { return }
        let item = config.customItems[idx]

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.tr("Save"))
        alert.addButton(withTitle: L10n.tr("Cancel"))

        switch item {
        case .spacer(let id, let width):
            alert.messageText = L10n.tr("Edit Spacer")
            let widthField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
            widthField.stringValue = "\(width)"
            widthField.placeholderString = L10n.tr("Width (px)")
            alert.accessoryView = widthField
            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return }
            let newWidth = Int(widthField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? width
            config.customItems[idx] = .spacer(id: id, width: newWidth)

        case .text(let id, let text):
            alert.messageText = L10n.tr("Edit Label")
            let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            textField.stringValue = text
            alert.accessoryView = textField
            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return }
            let newText = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newText.isEmpty else { return }
            config.customItems[idx] = .text(id: id, text: newText)

        case .link(let id, let title, let url, let icon):
            alert.messageText = L10n.tr("Edit Link")
            let titleField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            titleField.stringValue = title
            titleField.placeholderString = L10n.tr("Title")

            let urlField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            urlField.stringValue = url
            urlField.placeholderString = L10n.tr("URL (https://… or app://…)")

            let iconField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            iconField.stringValue = icon ?? ""
            iconField.placeholderString = L10n.tr("Icon (optional, e.g. sf:link)")

            let stack = NSStackView(views: [titleField, urlField, iconField])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            alert.accessoryView = stack

            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return }
            let newTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newUrl = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newIcon = iconField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newTitle.isEmpty, !newUrl.isEmpty else { return }
            config.customItems[idx] = .link(id: id, title: newTitle, url: newUrl, icon: newIcon.isEmpty ? nil : newIcon)

        case .folder(let id, let title, let path, let icon):
            alert.messageText = L10n.tr("Edit Folder")
            let titleField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            titleField.stringValue = title
            titleField.placeholderString = L10n.tr("Title")

            let pathField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            pathField.stringValue = path
            pathField.placeholderString = L10n.tr("Path (/Users/…)")

            let iconField = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
            iconField.stringValue = icon ?? ""
            iconField.placeholderString = L10n.tr("Icon (optional, e.g. file:/Users/…)")

            let stack = NSStackView(views: [titleField, pathField, iconField])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            alert.accessoryView = stack

            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return }
            let newTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let newIcon = iconField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newTitle.isEmpty, !newPath.isEmpty else { return }
            config.customItems[idx] = .folder(id: id, title: newTitle, path: newPath, icon: newIcon.isEmpty ? nil : newIcon)
        }

        config.validate()
        config.save()
        renderUI()
    }

    // MARK: - Hover Previews

    private func handlePreviewHover(displayId: CGDirectDisplayID, hoverIndex: Int?, panel: LiquidBarPanel) {
        // Cancel any pending show for this display.
        previewWorkItemByDisplay[displayId]?.cancel()
        previewWorkItemByDisplay.removeValue(forKey: displayId)
        groupPreviewShowWorkItemByDisplay[displayId]?.cancel()
        groupPreviewShowWorkItemByDisplay.removeValue(forKey: displayId)
        // Cancel any pending hide; we'll reschedule below if needed.
        groupPreviewHideWorkItemByDisplay[displayId]?.cancel()
        groupPreviewHideWorkItemByDisplay.removeValue(forKey: displayId)

        // Hide immediately; we'll re-show after the hover delay if still hovered.
        hidePreview(displayId: displayId)

        guard config.previewsEnabled else {
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
            hideGroupPreview(displayId: displayId)
            return
        }

        guard let hoverIndex else {
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            hidePreview(displayId: displayId)
            groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
            scheduleHideGroupPreview(displayId: displayId)
            return
        }

        let items = itemsForDisplay(displayId)
        guard hoverIndex >= 0, hoverIndex < items.count else {
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            hidePreview(displayId: displayId)
            groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
            scheduleHideGroupPreview(displayId: displayId)
            return
        }

        // Group previews: show a chooser with thumbnails (Windows-style) so the user
        // can pick a specific window within an app group or a custom tab group.
        //
        // Important UX rule: never show *both* the single-window preview panel and the
        // group chooser at the same time. When the chooser is already visible, hovering
        // other items should update the same chooser (Windows behavior) to avoid
        // "stacked" popups.
        switch items[hoverIndex] {
        case .appGroup(let bundleId, _, _, let windows, _, _, _, _):
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            let key = "app:\(bundleId)"
            groupPreviewHoveredKeyByDisplay[displayId] = key

            let baseDelay = TimeInterval(config.previewHoverDelayMs) / 1000.0
            let delay = (groupPreviewPanelByDisplay[displayId]?.isVisible == true) ? 0 : baseDelay
            let anchorRect = panel.barView.screenRectForVisualItem(at: hoverIndex)
            guard let anchorRect else {
                groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
                scheduleHideGroupPreview(displayId: displayId)
                return
            }

            let panelPosition = panel.position
            let theme = panel.theme
            let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
            let windowIds = windows.map(\.raw)

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.groupPreviewHoveredKeyByDisplay[displayId] == key else { return }
                guard let screen else { return }
                self.showGroupPreview(
                    displayId: displayId,
                    key: key,
                    windowIds: windowIds,
                    theme: theme,
                    anchorRect: anchorRect,
                    screen: screen,
                    position: panelPosition
                )
            }

            groupPreviewShowWorkItemByDisplay[displayId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return

        case .tabGroup(let groupId, _, _, _, _, _, _, _):
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            let key = "tab:\(groupId)"
            groupPreviewHoveredKeyByDisplay[displayId] = key

            let baseDelay = TimeInterval(config.previewHoverDelayMs) / 1000.0
            let delay = (groupPreviewPanelByDisplay[displayId]?.isVisible == true) ? 0 : baseDelay
            let anchorRect = panel.barView.screenRectForVisualItem(at: hoverIndex)
            guard let anchorRect else {
                groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
                scheduleHideGroupPreview(displayId: displayId)
                return
            }

            let panelPosition = panel.position
            let theme = panel.theme
            let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
            let windowIds = userState.tabGroup(withId: groupId)?.windowIds ?? []

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.groupPreviewHoveredKeyByDisplay[displayId] == key else { return }
                guard let screen else { return }
                self.showGroupPreview(
                    displayId: displayId,
                    key: key,
                    windowIds: windowIds,
                    theme: theme,
                    anchorRect: anchorRect,
                    screen: screen,
                    position: panelPosition
                )
            }

            groupPreviewShowWorkItemByDisplay[displayId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return

        case .windowOverflow(let windows, _):
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            let key = "overflow:\(displayId)"
            groupPreviewHoveredKeyByDisplay[displayId] = key

            let baseDelay = TimeInterval(config.previewHoverDelayMs) / 1000.0
            let delay = groupPreviewPanelByDisplay[displayId]?.isVisible == true ? 0 : baseDelay
            guard let anchorRect = panel.barView.screenRectForVisualItem(at: hoverIndex) else {
                groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
                scheduleHideGroupPreview(displayId: displayId)
                return
            }
            let panelPosition = panel.position
            let theme = panel.theme
            let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
            let windowIds = windows.map(\.raw)

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.groupPreviewHoveredKeyByDisplay[displayId] == key else { return }
                guard let screen else { return }
                self.showGroupPreview(
                    displayId: displayId,
                    key: key,
                    windowIds: windowIds,
                    theme: theme,
                    anchorRect: anchorRect,
                    screen: screen,
                    position: panelPosition
                )
            }

            groupPreviewShowWorkItemByDisplay[displayId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return

        default:
            break
        }

        // If we're hovering a non-group item, enforce strict overlay exclusivity:
        // hide any group preview immediately before showing single-window preview.
        groupPreviewHoveredKeyByDisplay.removeValue(forKey: displayId)
        hideGroupPreview(displayId: displayId, immediate: true)

        let hoveredWindow: (id: UInt32, isHidden: Bool, isMinimized: Bool)?
        switch items[hoverIndex] {
        case .window(let id, _, _, _, let isHidden, let isMinimized, _, _):
            hoveredWindow = (id: id.raw, isHidden: isHidden, isMinimized: isMinimized)
        default:
            hoveredWindow = nil
        }

        guard let hoveredWindow else {
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            return
        }
        let windowId = hoveredWindow.id

        let delay = TimeInterval(config.previewHoverDelayMs) / 1000.0
        let anchorRect = panel.barView.screenRectForVisualItem(at: hoverIndex)
        guard let anchorRect else {
            previewHoveredWindowIdByDisplay.removeValue(forKey: displayId)
            return
        }

        previewHoveredWindowIdByDisplay[displayId] = windowId

        let panelPosition = panel.position
        let theme = panel.theme
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.previewHoveredWindowIdByDisplay[displayId] == windowId else { return }
            guard let screen else { return }

            guard let info = self.windowStateStore.windows[WindowId(windowId)] else { return }
            let title = info.title.isEmpty ? info.appName : info.title

            let aspectFromBounds: CGFloat? = {
                guard info.bounds.width > 20, info.bounds.height > 20 else { return nil }
                let a = info.bounds.width / info.bounds.height
                if !a.isFinite || a <= 0 { return nil }
                return CGFloat(a)
            }()

            // Capture at an aspect ratio matching the window, otherwise SCK letterboxes
            // portrait windows into a wide thumbnail (which looks like "empty" preview).
            let targetSizePoints: CGSize = {
                let imageH: CGFloat = 180
                let minW: CGFloat = 100
                let maxW: CGFloat = 520
                let aspect = (aspectFromBounds ?? (16.0 / 9.0))
                let w = Swift.min(Swift.max(imageH * aspect, minW), maxW)
                return CGSize(width: w, height: imageH)
            }()
            let scale = screen.backingScaleFactor
            let cachedImage = self.thumbnailService.firstFrame(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints
            )

            // First paint should use the best retained image we have; SCK refreshes can
            // still replace it asynchronously below.
            self.showPreview(
                displayId: displayId,
                theme: theme,
                anchorRect: anchorRect,
                screen: screen,
                position: panelPosition,
                image: cachedImage,
                title: title,
                aspectRatio: cachedImage == nil ? aspectFromBounds : nil
            )

            self.thumbnailService.captureWindowThumbnail(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints,
                screenScale: scale,
                producer: ThumbnailCaptureContext.hoveredPreview.producer,
                preferCachedImage: hoveredWindow.isHidden || hoveredWindow.isMinimized
            ) { [weak self] image in
                guard let self else { return }
                guard self.previewHoveredWindowIdByDisplay[displayId] == windowId else { return }
                guard let image, image !== cachedImage else { return }
                // A new image supplies its own aspect ratio. On failure the
                // initial paint already has the retained image or bounds.
                self.showPreview(
                    displayId: displayId,
                    theme: theme,
                    anchorRect: anchorRect,
                    screen: screen,
                    position: panelPosition,
                    image: image,
                    title: title,
                    aspectRatio: nil
                )
            }
        }

        previewWorkItemByDisplay[displayId] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func showPreview(
        displayId: CGDirectDisplayID,
        theme: Theme,
        anchorRect: NSRect,
        screen: NSScreen,
        position: Position,
        image: NSImage?,
        title: String,
        aspectRatio: CGFloat?
    ) {
        let panel: WindowPreviewPanel
        if let existing = previewPanelByDisplay[displayId] {
            panel = existing
        } else {
            panel = WindowPreviewPanel(theme: theme, glassStyle: config.glassStyle)
            previewPanelByDisplay[displayId] = panel
        }
        panel.setAnimationProfile(config.animationProfile)

        panel.update(image: image, title: title, aspectRatio: aspectRatio)
        panel.show(anchorRect: anchorRect, on: screen, position: position)
    }

    private func hidePreview(displayId: CGDirectDisplayID) {
        previewPanelByDisplay[displayId]?.hide()
    }

    private func toggleWindowOverflowShelf(
        displayId: CGDirectDisplayID,
        itemIndex: Int,
        windowIds: [UInt32]
    ) {
        let key = "overflow:\(displayId)"
        if groupPreviewActiveKeyByDisplay[displayId] == key,
           groupPreviewPanelByDisplay[displayId]?.isVisible == true {
            hideGroupPreview(displayId: displayId)
            return
        }

        // A click-opened shelf is the exclusive window chooser. Cancel delayed
        // hover previews first so another display cannot reopen a competing
        // overlay while this shelf is active.
        for work in previewWorkItemByDisplay.values {
            work.cancel()
        }
        previewWorkItemByDisplay.removeAll()
        previewHoveredWindowIdByDisplay.removeAll()
        invalidateThumbnailRequests(for: ThumbnailCaptureContext.hoveredPreview.producer)
        for panel in previewPanelByDisplay.values {
            panel.hide()
        }

        for (otherDisplayId, work) in Array(groupPreviewShowWorkItemByDisplay)
        where otherDisplayId != displayId {
            work.cancel()
            groupPreviewShowWorkItemByDisplay.removeValue(forKey: otherDisplayId)
        }
        for (otherDisplayId, work) in Array(groupPreviewHideWorkItemByDisplay)
        where otherDisplayId != displayId {
            work.cancel()
            groupPreviewHideWorkItemByDisplay.removeValue(forKey: otherDisplayId)
        }
        for otherDisplayId in Array(groupPreviewPanelByDisplay.keys)
        where otherDisplayId != displayId {
            groupPreviewHoveredKeyByDisplay.removeValue(forKey: otherDisplayId)
            hideGroupPreview(displayId: otherDisplayId, immediate: true)
        }

        guard let barPanel = panelManager.panel(for: displayId),
              let anchorRect = barPanel.barView.screenRectForVisualItem(at: itemIndex),
              let screen = barPanel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }

        showGroupPreview(
            displayId: displayId,
            key: key,
            windowIds: windowIds,
            theme: barPanel.theme,
            anchorRect: anchorRect,
            screen: screen,
            position: barPanel.position
        )
    }

    private func showGroupPreview(
        displayId: CGDirectDisplayID,
        key: String,
        windowIds: [UInt32],
        theme: Theme,
        anchorRect: NSRect,
        screen: NSScreen,
        position: Position
    ) {
        groupPreviewHideWorkItemByDisplay[displayId]?.cancel()
        groupPreviewHideWorkItemByDisplay.removeValue(forKey: displayId)

        let isOverflowShelf = key.hasPrefix("overflow:")
        let requestedWindowIds = isOverflowShelf
            ? windowIds
            : reorderedWindowIdsForGroupPreview(key: key, baseWindowIds: windowIds)

        guard !requestedWindowIds.isEmpty else {
            groupPreviewActiveKeyByDisplay.removeValue(forKey: displayId)
            hideGroupPreview(displayId: displayId)
            return
        }

        // Resolve visible WindowInfo in the requested order.
        let all = windowStateStore.getWindows()
        let idSet = Set(requestedWindowIds)
        let byId = Dictionary(uniqueKeysWithValues: all.compactMap { w -> (UInt32, WindowInfo)? in
            guard idSet.contains(w.id.raw) else { return nil }
            return (w.id.raw, w)
        })

        var ordered: [WindowInfo] = []
        ordered.reserveCapacity(requestedWindowIds.count)
        var seenIds = Set<UInt32>()
        var seenSignatures = Set<String>()
        for wid in requestedWindowIds {
            if !seenIds.insert(wid).inserted { continue }
            guard let w = byId[wid] else { continue }
            if config.windowDisplayMode == .perDisplay, w.monitorId.raw != displayId { continue }
            if w.isHidden, !config.showHiddenApps { continue }
            if w.isMinimized, !config.showMinimizedWindows { continue }

            // Defensive dedupe for ghost duplicates that may have distinct IDs but represent
            // the same window surface (identical title + near-identical bounds).
            let title = w.title.isEmpty ? w.appName : w.title
            let bx = Int((w.bounds.x / 16.0).rounded())
            let by = Int((w.bounds.y / 16.0).rounded())
            let bw = Int((w.bounds.width / 16.0).rounded())
            let bh = Int((w.bounds.height / 16.0).rounded())
            let signature = "\(w.bundleId.raw)|\(w.monitorId.raw)|\(title)|\(bx),\(by),\(bw),\(bh)"
            if !seenSignatures.insert(signature).inserted { continue }

            // Collapse ghost compositor duplicates (distinct IDs, same visual surface).
            let area = max(0.0, w.bounds.width) * max(0.0, w.bounds.height)
            var collapsed = false
            for i in ordered.indices {
                let existing = ordered[i]
                let existingTitle = existing.title.isEmpty ? existing.appName : existing.title
                guard existing.bundleId.raw == w.bundleId.raw,
                      existing.monitorId == w.monitorId,
                      existingTitle == title else { continue }

                let existingArea = max(0.0, existing.bounds.width) * max(0.0, existing.bounds.height)
                let minArea = max(1.0, min(area, existingArea))
                let overlapRatio = w.bounds.intersectionArea(with: existing.bounds) / minArea
                guard overlapRatio >= 0.92 else { continue }

                let currentHasRealTitle = !w.title.isEmpty
                let existingHasRealTitle = !existing.title.isEmpty
                if (currentHasRealTitle && !existingHasRealTitle)
                    || (currentHasRealTitle == existingHasRealTitle && area > existingArea) {
                    ordered[i] = w
                }
                collapsed = true
                break
            }
            if collapsed { continue }

            ordered.append(w)
        }

        guard !ordered.isEmpty else {
            groupPreviewActiveKeyByDisplay.removeValue(forKey: displayId)
            hideGroupPreview(displayId: displayId)
            return
        }

        let shown = isOverflowShelf ? ordered : Array(ordered.prefix(12))

        let panel: WindowGroupPreviewPanel
        if let existing = groupPreviewPanelByDisplay[displayId] {
            panel = existing
        } else {
            panel = WindowGroupPreviewPanel(theme: theme, glassStyle: config.glassStyle)
            panel.onHoverChanged = { [weak self] inside in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.groupPreviewPointerInsideByDisplay[displayId] = inside
                    if inside {
                        self.groupPreviewHideWorkItemByDisplay[displayId]?.cancel()
                        self.groupPreviewHideWorkItemByDisplay.removeValue(forKey: displayId)
                    } else {
                        self.scheduleHideGroupPreview(displayId: displayId)
                    }
                }
            }
            panel.onWindowClicked = { [weak self] wid in
                guard let self else { return }

                // Apply the same semantics as clicking a window item.
                if let info = self.windowStateStore.getWindows().first(where: { $0.id.raw == wid }) {
                    if info.isHidden {
                        AccessibilityService.unhideApp(bundleId: info.bundleId.raw)
                        self.hideGroupPreview(displayId: displayId)
                        return
                    }
                    if info.isMinimized {
                        guard self.ensureAccessibilityTrusted() else { return }
                        AccessibilityService.unminimizeWindow(windowId: wid)
                        self.hideGroupPreview(displayId: displayId)
                        return
                    }
                }

                guard self.ensureAccessibilityTrusted() else { return }
                AccessibilityService.focusWindow(windowId: wid)
                self.hideGroupPreview(displayId: displayId)
            }
            panel.onWindowsReordered = { [weak self] orderedIds in
                guard let self else { return }
                guard let activeKey = self.groupPreviewActiveKeyByDisplay[displayId] else { return }
                self.applyGroupPreviewReorder(key: activeKey, orderedWindowIds: orderedIds)
            }
            panel.onVisibleWindowIdsChanged = { [weak self] visibleWindowIds in
                guard let self else { return }
                self.scheduleOverflowShelfCaptures(
                    displayId: displayId,
                    windowIds: visibleWindowIds
                )
            }
            groupPreviewPanelByDisplay[displayId] = panel
        }
        panel.setAnimationProfile(config.animationProfile)

        groupPreviewActiveKeyByDisplay[displayId] = key
        groupPreviewAnchorRectByDisplay[displayId] = anchorRect
        if isOverflowShelf {
            overflowShelfWindowIdsByDisplay[displayId] = shown.map(\.id.raw)
            overflowShelfRequestedWindowIdsByDisplay[displayId] = []
            overflowShelfRetriedWindowIdsByDisplay[displayId] = []
        }
        panel.updateWindows(
            shown,
            mode: isOverflowShelf ? .overflowShelf : .groupPreview,
            selectedWindowId: cachedFocusInfo.windowId,
            iconProvider: { [iconCache] bundleId in
                iconCache.getIcon(bundleId: bundleId)
            }
        )
        panel.show(anchorRect: anchorRect, on: screen, position: position)

        // Group previews are capped at 12 and capture as a single batch. Overflow
        // shelves use the panel's viewport callback to avoid work proportional
        // to the total number of hidden windows.
        guard !isOverflowShelf else { return }

        // Kick thumbnail captures (async). Keep running while the panel is visible.
        let scale = screen.backingScaleFactor
        for w in shown {
            let windowId = w.id.raw
            let title = w.title.isEmpty ? w.appName : w.title
            let isDimmed = w.isHidden || w.isMinimized
            guard let targetSizePoints = panel.thumbnailTargetSize(windowId: windowId) else { continue }
            let cachedImage = thumbnailService.firstFrame(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints
            )
            if let cachedImage {
                panel.updateThumbnail(windowId: windowId, image: cachedImage, title: title, isDimmed: isDimmed)
            }
            thumbnailService.captureWindowThumbnail(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints,
                screenScale: scale,
                producer: ThumbnailCaptureContext.groupPreview.producer,
                preferCachedImage: isDimmed
            ) { [weak self] image in
                guard let self else { return }
                guard self.groupPreviewActiveKeyByDisplay[displayId] == key else { return }
                guard let image, image !== cachedImage else { return }
                self.groupPreviewPanelByDisplay[displayId]?.updateThumbnail(
                    windowId: windowId,
                    image: image,
                    title: title,
                    isDimmed: isDimmed
                )
            }
        }
    }

    private func scheduleOverflowShelfCaptures(
        displayId: CGDirectDisplayID,
        windowIds: [UInt32]
    ) {
        guard groupPreviewActiveKeyByDisplay[displayId]?.hasPrefix("overflow:") == true else { return }

        overflowShelfCaptureWorkItemByDisplay[displayId]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.captureOverflowShelfThumbnails(displayId: displayId, windowIds: windowIds)
        }
        overflowShelfCaptureWorkItemByDisplay[displayId] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    private func captureOverflowShelfThumbnails(
        displayId: CGDirectDisplayID,
        windowIds: [UInt32]
    ) {
        guard let key = groupPreviewActiveKeyByDisplay[displayId],
              key.hasPrefix("overflow:"),
              let panel = groupPreviewPanelByDisplay[displayId],
              panel.isVisible else { return }

        let alreadyRequested = overflowShelfRequestedWindowIdsByDisplay[displayId] ?? []
        let newWindowIds = windowIds.filter { !alreadyRequested.contains($0) }
        guard !newWindowIds.isEmpty else { return }
        overflowShelfRequestedWindowIdsByDisplay[displayId, default: []].formUnion(newWindowIds)

        let idSet = Set(newWindowIds)
        let windowsById = Dictionary(uniqueKeysWithValues: windowStateStore.getWindows().compactMap { window in
            idSet.contains(window.id.raw) ? (window.id.raw, window) : nil
        })
        let scale = panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        for windowId in newWindowIds {
            guard let window = windowsById[windowId],
                  let targetSizePoints = panel.thumbnailTargetSize(windowId: windowId) else { continue }
            let title = window.title.isEmpty ? window.appName : window.title
            let isDimmed = window.isHidden || window.isMinimized
            let cachedImage = thumbnailService.firstFrame(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints
            )
            if let cachedImage {
                panel.updateThumbnail(
                    windowId: windowId,
                    image: cachedImage,
                    title: title,
                    isDimmed: isDimmed
                )
            }

            thumbnailService.captureWindowThumbnail(
                windowId: CGWindowID(windowId),
                targetSizePoints: targetSizePoints,
                screenScale: scale,
                producer: ThumbnailCaptureContext.overflowShelf.producer,
                preferCachedImage: isDimmed
            ) { [weak self] image in
                guard let self else { return }
                guard self.groupPreviewActiveKeyByDisplay[displayId] == key else { return }
                if cachedImage != nil && (image == nil || image === cachedImage) { return }
                self.groupPreviewPanelByDisplay[displayId]?.updateThumbnail(
                    windowId: windowId,
                    image: image ?? cachedImage,
                    title: title,
                    isDimmed: isDimmed
                )
                guard image == nil, cachedImage == nil else { return }
                let didScheduleRetry = self.overflowShelfRetriedWindowIdsByDisplay[displayId, default: []]
                    .insert(windowId).inserted
                guard didScheduleRetry else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
                    guard let self else { return }
                    guard self.groupPreviewActiveKeyByDisplay[displayId] == key else { return }
                    self.overflowShelfRequestedWindowIdsByDisplay[displayId]?.remove(windowId)
                    self.captureOverflowShelfThumbnails(displayId: displayId, windowIds: [windowId])
                }
            }
        }
    }

    private func reorderedWindowIdsForGroupPreview(key: String, baseWindowIds: [UInt32]) -> [UInt32] {
        guard !baseWindowIds.isEmpty else { return [] }
        let preferred = groupPreviewOrderByKey[key] ?? userState.preferredGroupPreviewOrder(for: key)
        guard let preferred, !preferred.isEmpty else { return baseWindowIds }

        let baseSet = Set(baseWindowIds)
        var seen = Set<UInt32>()
        var ordered: [UInt32] = []
        ordered.reserveCapacity(baseWindowIds.count)

        for wid in preferred where baseSet.contains(wid) {
            if seen.insert(wid).inserted {
                ordered.append(wid)
            }
        }
        for wid in baseWindowIds where seen.insert(wid).inserted {
            ordered.append(wid)
        }

        // Prune stale ids so the cache stays aligned with live windows.
        groupPreviewOrderByKey[key] = ordered
        if key.hasPrefix("app:") {
            userState.updateGroupPreviewOrder(key: key, orderedWindowIds: ordered)
        }
        return ordered
    }

    private func applyGroupPreviewReorder(key: String, orderedWindowIds: [UInt32]) {
        guard !orderedWindowIds.isEmpty else { return }

        if key.hasPrefix("tab:") {
            let groupId = String(key.dropFirst(4))
            userState.reorderTabGroupWindows(groupId: groupId, orderedWindowIds: orderedWindowIds)
        } else if key.hasPrefix("app:") {
            userState.updateGroupPreviewOrder(key: key, orderedWindowIds: orderedWindowIds)
            if windowStateStore.reorderSubset(orderedWindowIds: orderedWindowIds) {
                windowOrderBook.applyVisibleOrder(windowStateStore.getWindows().map(\.id.raw))
                userState.updateWindowOrder(windowOrderBook.order)
                renderUI()
            }
        }

        // Keep runtime cache in sync for immediate/next hover presentation.
        groupPreviewOrderByKey[key] = orderedWindowIds
    }

    private func hideGroupPreview(displayId: CGDirectDisplayID, immediate: Bool = false) {
        let activeKey = groupPreviewActiveKeyByDisplay[displayId]
        overflowShelfCaptureWorkItemByDisplay.removeValue(forKey: displayId)?.cancel()
        overflowShelfWindowIdsByDisplay.removeValue(forKey: displayId)
        overflowShelfRequestedWindowIdsByDisplay.removeValue(forKey: displayId)
        overflowShelfRetriedWindowIdsByDisplay.removeValue(forKey: displayId)
        groupPreviewPanelByDisplay[displayId]?.hide(immediate: immediate)
        groupPreviewActiveKeyByDisplay.removeValue(forKey: displayId)
        groupPreviewPointerInsideByDisplay.removeValue(forKey: displayId)
        groupPreviewAnchorRectByDisplay.removeValue(forKey: displayId)
        invalidateThumbnailRequests(
            for: activeKey?.hasPrefix("overflow:") == true
                ? ThumbnailCaptureContext.overflowShelf.producer
                : ThumbnailCaptureContext.groupPreview.producer
        )
    }

    private func scheduleHideGroupPreview(displayId: CGDirectDisplayID, delay: TimeInterval? = nil) {
        // If the cursor is currently inside the preview panel, keep it alive.
        if groupPreviewPointerInsideByDisplay[displayId] == true {
            return
        }

        let baseDelay = max(0.05, TimeInterval(config.hoverDelayMs) / 1000.0)
        let effectiveDelay: TimeInterval = {
            if let delay { return max(0.01, delay) }
            if config.hoverIntentGuardEnabled {
                // Intent guard: keep panel alive slightly longer to allow edge traversal.
                return max(0.35, baseDelay)
            }
            return max(0.08, baseDelay)
        }()

        groupPreviewHideWorkItemByDisplay[displayId]?.cancel()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Only hide when the cursor is no longer over a group item and the popup isn't hovered.
            guard self.groupPreviewHoveredKeyByDisplay[displayId] == nil else { return }
            guard self.groupPreviewPointerInsideByDisplay[displayId] != true else { return }
            if self.shouldKeepGroupPreviewAliveForIntent(displayId: displayId) {
                self.scheduleHideGroupPreview(displayId: displayId, delay: 0.06)
                return
            }
            self.hideGroupPreview(displayId: displayId)
        }

        groupPreviewHideWorkItemByDisplay[displayId] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDelay, execute: work)
    }

    private func hideAllPreviews() {
        for (_, work) in previewWorkItemByDisplay {
            work.cancel()
        }
        previewWorkItemByDisplay.removeAll()
        previewHoveredWindowIdByDisplay.removeAll()
        invalidateThumbnailRequests(for: ThumbnailCaptureContext.hoveredPreview.producer)

        for (_, panel) in previewPanelByDisplay {
            panel.hide()
        }
        previewPanelByDisplay.removeAll()

        for (_, work) in groupPreviewShowWorkItemByDisplay {
            work.cancel()
        }
        for (_, work) in groupPreviewHideWorkItemByDisplay {
            work.cancel()
        }
        groupPreviewShowWorkItemByDisplay.removeAll()
        groupPreviewHideWorkItemByDisplay.removeAll()
        groupPreviewHoveredKeyByDisplay.removeAll()
        groupPreviewActiveKeyByDisplay.removeAll()
        groupPreviewPointerInsideByDisplay.removeAll()
        groupPreviewAnchorRectByDisplay.removeAll()
        for work in overflowShelfCaptureWorkItemByDisplay.values {
            work.cancel()
        }
        overflowShelfCaptureWorkItemByDisplay.removeAll()
        overflowShelfWindowIdsByDisplay.removeAll()
        overflowShelfRequestedWindowIdsByDisplay.removeAll()
        overflowShelfRetriedWindowIdsByDisplay.removeAll()
        invalidateThumbnailRequests(for: ThumbnailCaptureContext.groupPreview.producer)
        invalidateThumbnailRequests(for: ThumbnailCaptureContext.overflowShelf.producer)

        for (_, panel) in groupPreviewPanelByDisplay {
            panel.hide()
        }
        groupPreviewPanelByDisplay.removeAll()
    }

    private func releaseHiddenOverlayImages() {
        if switcherPanel?.isVisible != true {
            switcherPanel?.releaseRetainedImages()
        }
        for panel in previewPanelByDisplay.values where !panel.isVisible {
            panel.releaseRetainedImage()
        }
        for panel in groupPreviewPanelByDisplay.values where !panel.isVisible {
            panel.releaseRetainedImages()
        }
    }

    private func syncThumbnailLifecycleToLiveWindowIds(_ liveWindowIds: Set<UInt32>) {
        thumbnailService.pruneToLiveWindowIds(liveWindowIds)
    }

    private func invalidateThumbnailRequests(for producer: WindowThumbnailService.ThumbnailProducer) {
        thumbnailService.invalidateRequests(for: producer)
    }

    private func shouldKeepGroupPreviewAliveForIntent(displayId: CGDirectDisplayID) -> Bool {
        guard config.hoverIntentGuardEnabled else { return false }
        guard let anchorRect = groupPreviewAnchorRectByDisplay[displayId] else { return false }
        guard let panel = groupPreviewPanelByDisplay[displayId], panel.isVisible else { return false }
        return HoverIntentBridge.contains(
            cursor: NSEvent.mouseLocation,
            anchorRect: anchorRect,
            panelRect: panel.frame,
            padding: 8
        )
    }

    // MARK: - Scroll Wheel

    private func handleScroll(displayId: CGDirectDisplayID, direction: Int) {
        guard direction != 0 else { return }

        switch config.scrollWheelMode {
        case .off:
            return

        case .cycleWindows:
            cycleWindowFocus(displayId: displayId, direction: direction)

        case .hideShow:
            setBarHidden(!isBarHidden)

        case .volume:
            // Scroll up increases volume; our direction maps scroll up to -1.
            let delta: Float = direction < 0 ? 0.05 : -0.05
            SystemAudioService.changeOutputVolume(delta: delta)
        }
    }

    private func cycleWindowFocus(displayId: CGDirectDisplayID, direction: Int) {
        guard ensureAccessibilityTrusted() else { return }

        var candidates = windowStateStore.getWindows()

        if config.windowDisplayMode == .perDisplay {
            candidates = candidates.filter { $0.monitorId.raw == displayId }
        }

        if !config.showHiddenApps {
            candidates = candidates.filter { !$0.isHidden }
        }
        if !config.showMinimizedWindows {
            candidates = candidates.filter { !$0.isMinimized }
        }

        guard !candidates.isEmpty else { return }

        let focused = AccessibilityService.focusedWindowId()

        let next: WindowInfo
        if let focused, let idx = candidates.firstIndex(where: { $0.id.raw == focused }) {
            let nextIdx = (idx + direction + candidates.count) % candidates.count
            next = candidates[nextIdx]
        } else {
            next = direction > 0 ? candidates[0] : candidates[candidates.count - 1]
        }

        if next.isHidden {
            AccessibilityService.unhideApp(bundleId: next.bundleId.raw)
        }
        if next.isMinimized {
            AccessibilityService.unminimizeWindow(windowId: next.id.raw)
            return
        }

        AccessibilityService.focusWindow(windowId: next.id.raw)
    }

    private func setBarHidden(_ hidden: Bool) {
        let previousHidden = isBarHidden
        isBarHidden = hidden

        if hidden {
            hideAllPreviews()
            hidePluginCard()
            hideSwitcher(commitSelection: false)
            panelManager.pauseAllDisplayLinks()
            for panel in panelManager.allPanels {
                panel.ignoresMouseEvents = true
                panel.animator().alphaValue = 0
            }
        } else {
            for panel in panelManager.allPanels {
                panel.ignoresMouseEvents = false
                panel.refreshRetainedLayers()
                renderer.forceRedraw(displayId: panel.displayId)
                panelManager.resumeDisplayLink(for: panel.displayId)
                panel.animator().alphaValue = 1
            }
            updateFullscreenBarVisibility(now: CFAbsoluteTimeGetCurrent())
        }

        guard previousHidden != hidden else { return }
        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "panel_visibility_transition",
            minIntervalSeconds: 0
        ) {
            "source=manual_hidden previous=\(previousHidden ? 1 : 0) current=\(hidden ? 1 : 0) \(self.panelManager.visibilityDiagnosticSummary())"
        }
    }

    private func updateFullscreenBarVisibility(now: CFAbsoluteTime, animated: Bool = true) {
        guard !isBarHidden else { return }

        let targetDisplayIds = config.showBarInFullscreen
            ? panelManager.appFullscreenDisplayIds
            : []
        let restoredDisplayIds = fullscreenManagedDisplayIds.subtracting(targetDisplayIds)
        var sidebarGeometryChanged = false

        for displayId in restoredDisplayIds {
            fullscreenRevealUntilByDisplay.removeValue(forKey: displayId)
            fullscreenRevealedDisplayIds.remove(displayId)
            guard let panel = panelManager.panel(for: displayId) else { continue }
            if panel.position.isVertical,
               let priorPresentation = fullscreenPriorSidebarPresentationByDisplay.removeValue(forKey: displayId) {
                sidebarPresentationByDisplay[displayId] = priorPresentation
                if panelManager.applySidebarPresentation(
                    for: displayId,
                    presentation: priorPresentation,
                    config: config
                ) {
                    sidebarGeometryChanged = true
                }
                let isHiddenPeek = priorPresentation == .hidden
                panel.ignoresMouseEvents = isHiddenPeek
                setPanelAlpha(panel, target: isHiddenPeek ? 0.04 : 1.0, duration: animated ? 0.12 : 0)
            } else {
                panel.ignoresMouseEvents = false
                setPanelAlpha(panel, target: 1.0, duration: animated ? 0.12 : 0)
            }
        }

        let mouse = NSEvent.mouseLocation
        for displayId in targetDisplayIds {
            guard let panel = panelManager.panel(for: displayId),
                  let screen = panel.screen else { continue }

            if config.sidebarModeEnabled,
               !fullscreenManagedDisplayIds.contains(displayId),
               panel.position.isVertical {
                let priorPresentation = sidebarPresentationByDisplay[displayId]
                    ?? SidebarRuntimeEvaluator.presentation(
                        defaultState: config.sidebarStateDefault,
                        now: now,
                        revealUntil: sidebarRevealUntilByDisplay[displayId] ?? 0
                    )
                fullscreenPriorSidebarPresentationByDisplay[displayId] = priorPresentation
                sidebarPresentationByDisplay[displayId] = .expanded
                if panelManager.applySidebarPresentation(
                    for: displayId,
                    presentation: .expanded,
                    config: config
                ) {
                    sidebarGeometryChanged = true
                }
            }

            let wasRevealed = fullscreenRevealedDisplayIds.contains(displayId)
            let edgeHover = FullscreenBarRuntimeEvaluator.isPointAtEdge(
                mouse,
                screenFrame: screen.frame,
                position: panel.position
            )
            let hoveringRevealedBar = wasRevealed && panel.frame.contains(mouse)
            let hasAnchoredOverlay = fullscreenBarHasAnchoredOverlay(displayId: displayId)
            let revealUntil = FullscreenBarRuntimeEvaluator.updatedRevealUntil(
                currentRevealUntil: fullscreenRevealUntilByDisplay[displayId] ?? 0,
                now: now,
                edgeHover: edgeHover,
                hoveringRevealedBar: hoveringRevealedBar,
                hasAnchoredOverlay: hasAnchoredOverlay
            )
            fullscreenRevealUntilByDisplay[displayId] = revealUntil

            let shouldReveal = FullscreenBarRuntimeEvaluator.isRevealed(
                now: now,
                revealUntil: revealUntil
            )
            guard shouldReveal != wasRevealed || !fullscreenManagedDisplayIds.contains(displayId) else {
                continue
            }

            if shouldReveal {
                fullscreenRevealedDisplayIds.insert(displayId)
                panel.ignoresMouseEvents = false
                panel.refreshRetainedLayers()
                renderer.forceRedraw(displayId: displayId)
                panelManager.resumeDisplayLink(for: displayId)
                setPanelAlpha(panel, target: 1.0, duration: 0.12)
            } else {
                fullscreenRevealedDisplayIds.remove(displayId)
                panel.ignoresMouseEvents = true
                setPanelAlpha(panel, target: 0, duration: animated ? 0.10 : 0)
            }

            PerformanceMonitor.shared.recordDiagnosticSnapshot(
                "panel_visibility_transition",
                minIntervalSeconds: 0
            ) {
                "source=fullscreen_edge_reveal display=\(displayId) revealed=\(shouldReveal ? 1 : 0) edge=\(edgeHover ? 1 : 0) overlay=\(hasAnchoredOverlay ? 1 : 0) \(self.panelManager.visibilityDiagnosticSummary())"
            }
        }

        fullscreenManagedDisplayIds = targetDisplayIds
        fullscreenRevealUntilByDisplay = fullscreenRevealUntilByDisplay.filter {
            targetDisplayIds.contains($0.key)
        }
        fullscreenRevealedDisplayIds.formIntersection(targetDisplayIds)
        fullscreenPriorSidebarPresentationByDisplay = fullscreenPriorSidebarPresentationByDisplay.filter {
            targetDisplayIds.contains($0.key)
        }

        if sidebarGeometryChanged {
            renderUI()
            panelManager.resumeAllDisplayLinks()
        }
    }

    private func fullscreenBarHasAnchoredOverlay(displayId: CGDirectDisplayID) -> Bool {
        if pluginCardDisplayId == displayId, pluginCardPanel?.isVisible == true {
            return true
        }
        if previewPanelByDisplay[displayId]?.isVisible == true ||
            groupPreviewPanelByDisplay[displayId]?.isVisible == true ||
            tabGroupOverlayByDisplay[displayId]?.isVisible == true {
            return true
        }
        return false
    }

    private func setPanelAlpha(
        _ panel: LiquidBarPanel,
        target: CGFloat,
        duration: TimeInterval
    ) {
        guard abs(panel.alphaValue - target) > 0.01 else {
            panel.alphaValue = target
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = target
        }
    }

    @discardableResult
    private func updateSidebarPeekVisibility(now: CFAbsoluteTime) -> Bool {
        guard !isBarHidden else { return false }

        let fullscreenVerticalDisplayIds = Set(panelManager.allPanels.compactMap { panel in
            panel.position.isVertical && panelManager.appFullscreenDisplayIds.contains(panel.displayId)
                ? panel.displayId
                : nil
        })
        let verticalPanels = panelManager.allPanels.filter {
            $0.position.isVertical && !panelManager.appFullscreenDisplayIds.contains($0.displayId)
        }
        guard !verticalPanels.isEmpty else {
            sidebarRevealUntilByDisplay = sidebarRevealUntilByDisplay.filter {
                fullscreenVerticalDisplayIds.contains($0.key)
            }
            sidebarPresentationByDisplay = sidebarPresentationByDisplay.filter {
                fullscreenVerticalDisplayIds.contains($0.key)
            }
            return false
        }

        guard config.sidebarModeEnabled, config.taskbarPosition.isVertical else {
            var geometryChanged = false
            for panel in verticalPanels {
                panel.ignoresMouseEvents = false
                if panel.alphaValue < 0.99 {
                    panel.alphaValue = 1.0
                }
                if panelManager.applySidebarPresentation(for: panel.displayId, presentation: .compact, config: config) {
                    geometryChanged = true
                }
            }
            sidebarRevealUntilByDisplay.removeAll()
            sidebarPresentationByDisplay.removeAll()
            return geometryChanged
        }

        let mouse = NSEvent.mouseLocation
        let hasAnyOverlay = (pluginCardPanel?.isVisible == true)
            || previewPanelByDisplay.values.contains(where: { $0.isVisible })
            || groupPreviewPanelByDisplay.values.contains(where: { $0.isVisible })
            || (switcherPanel?.isVisible == true)

        var geometryChanged = false
        var activeDisplays = Set<CGDirectDisplayID>()

        for panel in verticalPanels {
            let did = panel.displayId
            activeDisplays.insert(did)

            let hoveringPanel = panel.frame.contains(mouse)
            let edgeHover: Bool = {
                guard let screen = panel.screen else { return false }
                return isPointAtSidebarEdge(mouse, on: screen, position: panel.position)
            }()

            let currentRevealUntil = sidebarRevealUntilByDisplay[did] ?? 0
            let revealUntil = SidebarRuntimeEvaluator.updatedRevealUntil(
                currentRevealUntil: currentRevealUntil,
                now: now,
                defaultState: config.sidebarStateDefault,
                trigger: config.sidebarExpandTrigger,
                edgeHover: edgeHover,
                hoveringPanel: hoveringPanel,
                hasOverlay: hasAnyOverlay
            )
            sidebarRevealUntilByDisplay[did] = revealUntil

            let presentation = SidebarRuntimeEvaluator.presentation(
                defaultState: config.sidebarStateDefault,
                now: now,
                revealUntil: revealUntil
            )
            sidebarPresentationByDisplay[did] = presentation

            if panelManager.applySidebarPresentation(for: did, presentation: presentation, config: config) {
                geometryChanged = true
            }

            let targetAlpha: CGFloat = (presentation == .hidden) ? 0.04 : 1.0
            panel.ignoresMouseEvents = (presentation == .hidden)
            if abs(panel.alphaValue - targetAlpha) > 0.03 {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.10
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = targetAlpha
                }
            } else {
                panel.alphaValue = targetAlpha
            }
        }

        activeDisplays.formUnion(fullscreenVerticalDisplayIds)
        sidebarRevealUntilByDisplay = sidebarRevealUntilByDisplay.filter { activeDisplays.contains($0.key) }
        sidebarPresentationByDisplay = sidebarPresentationByDisplay.filter { activeDisplays.contains($0.key) }
        return geometryChanged
    }

    private func handleSidebarPeekMouseDown(_ event: NSEvent) {
        guard config.sidebarModeEnabled,
              config.taskbarPosition.isVertical,
              config.sidebarStateDefault != .expanded else { return }
        guard config.sidebarExpandTrigger == .click || config.sidebarExpandTrigger == .hybrid else { return }

        let point = screenPointForEvent(event)
        let now = CFAbsoluteTimeGetCurrent()
        for panel in panelManager.allPanels where panel.position.isVertical {
            guard let screen = panel.screen else { continue }
            let did = panel.displayId
            let edgeHit = isPointAtSidebarEdge(point, on: screen, position: panel.position)
            let insidePanel = panel.frame.contains(point)
            let presentation = sidebarPresentationByDisplay[did]
                ?? SidebarRuntimeEvaluator.presentation(
                    defaultState: config.sidebarStateDefault,
                    now: now,
                    revealUntil: sidebarRevealUntilByDisplay[did] ?? 0
                )

            let shouldReveal: Bool = {
                switch config.sidebarStateDefault {
                case .hiddenPeek:
                    return edgeHit
                case .compactIcons:
                    // Click-to-expand should work from the compact bar surface, not only the edge strip.
                    return edgeHit || (presentation == .compact && insidePanel)
                case .expanded:
                    return false
                }
            }()

            if shouldReveal {
                let current = sidebarRevealUntilByDisplay[did] ?? 0
                sidebarRevealUntilByDisplay[did] = max(current, now + SidebarRuntimeEvaluator.revealDuration)
                let geometryChanged = updateSidebarPeekVisibility(now: now)
                if geometryChanged {
                    renderUI()
                    panelManager.resumeAllDisplayLinks()
                }
                break
            }
        }
    }

    private func isPointAtSidebarEdge(_ point: NSPoint, on screen: NSScreen, position: Position) -> Bool {
        let frame = screen.frame
        guard frame.insetBy(dx: -1, dy: -1).contains(point) else { return false }
        let edgeInset: CGFloat = 2.0
        switch position {
        case .left:
            return point.x <= frame.minX + edgeInset
        case .right:
            return point.x >= frame.maxX - edgeInset
        default:
            return false
        }
    }

    // MARK: - Plugins

    private func reloadPlugins() {
        loadedPlugins = pluginManager.loadPlugins(config: config)
        pluginCustomItems = pluginManager.customItems(from: loadedPlugins)
        pluginTiles = pluginManager.tiles(from: loadedPlugins)
        Task {
            await providerRuntime.resetProviders()
            await providerRuntime.registerProviders(from: loadedPlugins)
        }
        if !loadedPlugins.isEmpty {
            Log.plugins.info("Loaded \(self.loadedPlugins.count) plugins (\(self.pluginCustomItems.count) custom items, \(self.pluginTiles.count) tiles)")
        } else if config.pluginsEnabled {
            Log.plugins.info("Plugins enabled; none loaded")
        }
    }

    // MARK: - Config Reload

    func reloadConfig() {
        hideAllTabGroupOverlays()
        hideAllPreviews()
        hidePluginCard()
        hideSwitcher(commitSelection: false)
        let previousConfig = config
        config = Config.load(fallback: previousConfig)
        if config.switcherThumbnailsEnabled != previousConfig.switcherThumbnailsEnabled ||
            config.switcherLayoutStyle != previousConfig.switcherLayoutStyle {
            switcherPrewarmWorkItem?.cancel()
            switcherPrewarmWorkItem = nil
            switcherFillWorkItem?.cancel()
            switcherFillWorkItem = nil
            switcherFillQueue = []
            switcherPrewarmSignature = ""
            completedPrewarmInputs = nil
            deferredPrewarmInputs = nil
            lastVisitedSwitcherWindow = nil
            invalidateThumbnailRequests(for: .prewarm)
            switcherPanel?.close()
            switcherPanel = nil
        }
        let requiresPanelRebuild = config.requiresPanelRebuild(comparedTo: previousConfig)
        PerformanceMonitor.shared.apply(config: config)
        thumbnailService.applyMemoryPreset(config.previewMemoryPreset)
        aiUsageIndicatorProvider.apply(config: config)
        sidebarRevealUntilByDisplay.removeAll()
        sidebarPresentationByDisplay.removeAll()
        fullscreenRevealUntilByDisplay.removeAll()
        fullscreenManagedDisplayIds.removeAll()
        fullscreenRevealedDisplayIds.removeAll()
        fullscreenPriorSidebarPresentationByDisplay.removeAll()
        configureSwitcherHotkey()
        configureWindowCommands()
        configureDisplayReconfigurationObserver()
        scheduleAXObserverRefresh(delay: 0.25)
        markWindowRefreshNeeded(invalidateCaches: true)
        userState = UserState.load()
        groupPreviewOrderByKey = userState.groupPreviewOrderByKey
        reloadPlugins()
        if requiresPanelRebuild {
            panelManager.rebuildPanels(config: config, renderer: renderer, preserveSuppression: true)
        }
        refreshSpaceKeyCache(displayIds: panelManager.allDisplayIds)
        renderUI()
        updateFullscreenBarVisibility(now: CFAbsoluteTimeGetCurrent())
        if requiresPanelRebuild {
            showPanelsAfterDelay()
        } else {
            panelManager.resumeAllDisplayLinks()
        }
        Log.config.info("Config reloaded")
    }

    private func configureDisplayReconfigurationObserver() {
        if !config.experimentalWindowLayoutMemoryEnabled {
            cancelWindowLayoutMemoryRestoreWorkItems()
            windowLayoutMemoryService.clear()
        }

        if displayReconfigurationObserver == nil {
            displayReconfigurationObserver = DisplayReconfigurationObserver { [weak self] event in
                MainActor.assumeIsolated {
                    self?.handleDisplayReconfiguration(event)
                }
            }
        }
        displayReconfigurationObserver?.start()
    }

    private func handleDisplayReconfiguration(_ event: DisplayReconfigurationObserver.Event) {
        guard event.isBeginConfiguration else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lastScreenParametersChangeAt = max(lastScreenParametersChangeAt, event.observedAt)
        pendingAXWindowAdjustmentCheck = false
        guard config.experimentalWindowLayoutMemoryEnabled else { return }
        let callbackDelay = max(0, now - event.observedAt)
        let allowsLiveCapture = Self.shouldCaptureLayoutAtDisplayBegin(callbackDelay: callbackDelay)
        let summary = windowLayoutMemoryService.captureBeforeDisplayChange(
            allowLiveCapture: allowsLiveCapture
        )
        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "window_layout_memory_display_change_capture",
            minIntervalSeconds: 0.25
        ) {
            "reason=\(summary.reason) id=\(summary.snapshotID ?? 0) recovery_pending=\(summary.recoveryPending) windows=\(summary.capturedWindowCount) replaced=\(summary.replacedExistingSnapshot) callback_delay_ms=\(Self.fmt2(callbackDelay * 1000)) live_capture=\(allowsLiveCapture ? 1 : 0)"
        }
    }

    private func scheduleAXObserverRefresh(delay: TimeInterval) {
        axObserverRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshAXObserverState()
        }
        axObserverRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshAXObserverState() {
        guard !isPollingPausedWhileInactive else { return }
        let axEnabled = AXIsProcessTrusted() && !isAXQueriesDisabledByEnv
        if axEnabled {
            if isAXObserverActive {
                refreshAXObserversMeasured()
            } else {
                PerformanceMonitor.shared.measureSegment("ax_observer_start", thresholdMs: 120.0) {
                    axObserverService.start { [weak self] batch in
                        guard let self else { return }
                        self.handleAXEventBatch(batch)
                    }
                }
                isAXObserverActive = true
            }
        } else if isAXObserverActive {
            axObserverService.stop()
            isAXObserverActive = false
        }
    }

    private func refreshAXObserversMeasured() {
        PerformanceMonitor.shared.measureSegment("ax_observer_refresh", thresholdMs: 120.0) {
            axObserverService.refreshObservedApps()
        }
    }

    private func handleAXEventBatch(_ batch: AXObserverService.EventBatch) {
        if batch.reasons.contains(.windowDestroyed) {
            noteWindowDestroySources(batch.sourcePids)
            closeReportedWindows(pids: batch.destroySourcePids)
            startCloseWatch()
        }
        if Self.shouldCancelWindowLayoutMemoryRestoreForUserDrag(
            isRestoreActive: isWindowLayoutMemoryRestoreActive,
            observedGeometryChangeWhilePrimaryButtonDown:
                batch.observedGeometryChangeWhilePrimaryButtonDown
        ) {
            cancelWindowLayoutMemoryRestoreForUserDrag()
        }
        if let sources = batch.creationSources {
            windowManager.invalidateCreationSources(sources)
        } else if batch.invalidatesEnumerationCaches {
            windowManager.invalidateEnumerationCaches()
        }
        if batch.triggersWindowAdjustmentCheck {
            pendingAXWindowAdjustmentCheck = true
        }
        if batch.requiresImmediateRefresh {
            panelManager.videoProbes.invalidate(sources: batch.sourcePids)
        }
        retryFinderCreationIfNeeded(batch)
        scheduleWorkspaceRefresh(immediate: batch.requiresImmediateRefresh)
    }

    // MARK: - Space Key Cache

    private func refreshSpaceKeyCache(displayIds: [CGDirectDisplayID], previewFullscreen: Bool = false,
                                      completion: (() -> Void)? = nil) {
        guard !displayIds.isEmpty else {
            completion?()
            return
        }

        let oldDesktops = windowCommandService?.zones.desktops
        let desktopSnapshot = DesktopLayout.read()
        if panelManager.updateNativeFullscreen(
            desktopSnapshot, preview: previewFullscreen && !config.showBarInFullscreen,
            revealAtEdge: config.showBarInFullscreen && !config.mediaOnlyFullscreen
        ) {
            markWindowRefreshNeeded(invalidateCaches: false)
            // Apply at once, without the fade, so the bar never shows on a
            // full-screen Space while the switch animates.
            updateFullscreenBarVisibility(now: CFAbsoluteTimeGetCurrent(), animated: false)
        }
        windowCommandService?.zones.refreshDesktops(desktopSnapshot)
        let desktopsChanged = oldDesktops != windowCommandService?.zones.desktops
        let previousSuppressedDisplays = Set(
            cachedCurrentSpaceInfoByDisplay.compactMap { displayId, info in
                PanelManager.shouldSuppressTaskbar(
                    currentSpace: info,
                    showInFullscreen: config.showBarInFullscreen
                ) ? displayId : nil
            }
        )

        spacesService.fetchCurrentSpaceInfo(for: displayIds) { [weak self] infoByDisplay in
            guard let self else { return }

            for displayId in displayIds {
                if let info = infoByDisplay[displayId] {
                    self.cachedCurrentSpaceInfoByDisplay[displayId] = info
                } else {
                    self.cachedCurrentSpaceInfoByDisplay.removeValue(forKey: displayId)
                }
            }

            self.panelManager.reconcileTaskbarSpaceState(
                currentSpaceInfoByDisplay: self.cachedCurrentSpaceInfoByDisplay,
                config: self.config,
                renderer: self.renderer
            )

            let currentSuppressedDisplays = Set(
                self.cachedCurrentSpaceInfoByDisplay.compactMap { displayId, info in
                    PanelManager.shouldSuppressTaskbar(
                        currentSpace: info,
                        showInFullscreen: self.config.showBarInFullscreen
                    ) ? displayId : nil
                }
            )

            // Fullscreen suppression depends on the current space type. A change
            // needs an immediate UI pass.
            if desktopsChanged || currentSuppressedDisplays != previousSuppressedDisplays {
                self.renderUI()
            }
            completion?()
        }
    }

    // MARK: - Panel Visibility

    /// Fade in panels after a brief delay, giving the compositor time to
    /// register the window. Glass is created here (not in init) so
    /// CABackdropLayer has a live compositor to sample from.
    private func showPanelsAfterDelay() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
            guard let self else { return }
            self.panelManager.pauseAllDisplayLinks()
            for panel in self.panelManager.allPanels {
                // Set theme before creating glass so CABackdropLayer
                // initializes with the correct appearance
                switch panel.theme {
                case .system: panel.appearance = nil
                case .light: panel.appearance = NSAppearance(named: .aqua)
                case .dark: panel.appearance = NSAppearance(named: .darkAqua)
                }
                panel.refreshGlass()
                // After glass is installed, clear the initialization background.
                // (We keep a nearly-clear color during init to help CABackdropLayer bootstrap.)
                panel.backgroundColor = .clear

                // Fade the bootstrap surface immediately so the first visible frame reads as glass,
                // not as an opaque window background. (Reduce Motion is handled inside the panel.)
                // Give CABackdropLayer a beat to warm up; fading too early can reveal a dark/opaque
                // frame on cold start on some machines.
                panel.fadeOutBootstrap(after: 0.20, duration: 0.18)
            }

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for panel in self.panelManager.allPanels {
                    let hiddenForFullscreen = self.config.showBarInFullscreen
                        && self.panelManager.appFullscreenDisplayIds.contains(panel.displayId)
                        && !self.fullscreenRevealedDisplayIds.contains(panel.displayId)
                    panel.ignoresMouseEvents = hiddenForFullscreen
                    panel.animator().alphaValue = hiddenForFullscreen ? 0 : 1
                }
            }

            self.panelManager.resumeAllDisplayLinks()
        }
    }

    // MARK: - Space Change

    /// Handle desktop space change (three-finger swipe, Mission Control, etc.).
    /// Forces an immediate re-poll to get the correct window set for the current
    /// space, and resumes all display links in case they paused during transition.
    private func handleSpaceChange() {
        panelManager.videoProbes.reset()
        panelManager.fullscreenProbes.reset()
        // Expanded tab group overlays should not persist across Space transitions.
        hideAllTabGroupOverlays()
        hideAllPreviews()
        hidePluginCard()

        windowListStabilizer.noteSpaceChange()
        windowManager.noteSpaceChange()
        lastSpaceChangeAt = CFAbsoluteTimeGetCurrent()
        markWindowRefreshNeeded(invalidateCaches: true)

        // Coalesce burst re-polls across rapid space switches.
        spaceChangeToken &+= 1
        let token = spaceChangeToken

        // The full inventory is deliberately deferred during a swipe. Reuse the
        // first Space read now so a native fullscreen transition needn't wait.
        refreshSpaceKeyCache(displayIds: panelManager.allDisplayIds, previewFullscreen: true)
        for panel in panelManager.allPanels where !panel.isSpaceSuppressed {
            panel.refreshRetainedLayers()
            renderer.forceRedraw(displayId: panel.displayId)
        }
        panelManager.resumeAllDisplayLinks()

        // Burst re-polling: CGWindowList can transiently return 0 windows during
        // three-finger swipes. Keep the recovery burst sparse enough that slow
        // WindowServer replies do not stack on the main queue during the swipe.
        for delay in Self.spaceChangeRecoveryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.spaceChangeToken == token else { return }
                self.pollAndUpdate(forceRender: true)
            }
        }

        // Refresh per-display Space state after the transition settles, without
        // doing extra work during the swipe.
        let keyRefreshDelays: [TimeInterval] = [0.25, 0.75]
        for delay in keyRefreshDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.spaceChangeToken == token else { return }
                self.refreshSpaceKeyCache(displayIds: self.panelManager.allDisplayIds)
            }
        }

        Log.event.info("Space changed — re-polled and resumed display links")
    }

    // MARK: - Screen Change

    func handleScreenParametersChanged() {
        resumeIfStillPausedWithoutCause()
        panelManager.videoProbes.reset()
        panelManager.fullscreenProbes.reset()
        hideAllTabGroupOverlays()
        hideAllPreviews()
        hidePluginCard()
        hideSwitcher(commitSelection: false)

        windowListStabilizer.noteSpaceChange()
        let now = CFAbsoluteTimeGetCurrent()
        lastSpaceChangeAt = now
        lastScreenParametersChangeAt = now
        windowLayoutMemoryService.noteDisplayChangeStarted()
        screenChangeToken &+= 1
        let token = screenChangeToken
        let displayCountBeforeReconcile = panelManager.allPanels.count

        knownWindowIds.removeAll(keepingCapacity: true)
        lastWindowPositions.removeAll(keepingCapacity: true)
        lastAdjustCheck = now
        pendingAXWindowAdjustmentCheck = false
        pruneDisplayScopedStateToActivePanels()
        markWindowRefreshNeeded(invalidateCaches: true)

        runScreenChangeRecoveryPass(token: token)

        for delay in Self.screenChangeRecoveryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.screenChangeToken == token else { return }
                self.runScreenChangeRecoveryPass(token: token)
            }
        }

        scheduleWindowLayoutMemoryRestorePasses(token: token)
        scheduleStrandedWindowRescue(token: token)

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "screen_change",
            minIntervalSeconds: 0.25
        ) {
            "token=\(token) displays_before=\(displayCountBeforeReconcile) suppress_adjust_ms=\(Self.fmt2(Self.screenChangeAdjustmentSuppression * 1000.0))"
        }
        Log.event.info("Screen parameters changed — scheduled panel recovery and suppressed window adjustment")
    }

    /// After a display change has settled and layout memory has had its turn (its last
    /// pass is at 36 s), move windows left with their centre on no display back onto one.
    nonisolated static let strandedWindowRescueDelay: TimeInterval = 40

    /// Display areas seen before the latest changes. Only areas a display left are rescued.
    private var knownDisplayBounds = AccessibilityService.currentDisplayBoundsById()
    private var vacatedDisplayAreas: [CGRect] = []

    private func scheduleStrandedWindowRescue(token: UInt64) {
        let current = AccessibilityService.currentDisplayBoundsById()
        // Several changes can arrive in one burst. Keep every area vacated since the last rescue.
        vacatedDisplayAreas += AccessibilityService.vacatedDisplayAreas(before: knownDisplayBounds, after: current)
        knownDisplayBounds = current
        guard config.adjustWindowsForTaskbar || config.experimentalWindowLayoutMemoryEnabled else {
            vacatedDisplayAreas = []
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.strandedWindowRescueDelay) { [weak self] in
            guard let self, self.screenChangeToken == token else { return }
            // This rescue consumes the areas whether or not it runs. A later change
            // records its own.
            let vacated = self.vacatedDisplayAreas
            self.vacatedDisplayAreas = []
            guard self.config.adjustWindowsForTaskbar || self.config.experimentalWindowLayoutMemoryEnabled,
                  !self.isPollingPausedWhileInactive else { return }
            let moved = PerformanceMonitor.shared.measureSegment("stranded_window_rescue", thresholdMs: 50.0) {
                AccessibilityService.rescueStrandedWindows(
                    placementBoundsByDisplayId: AccessibilityService.windowPlacementBoundsByDisplayId(
                        panels: self.taskbarPanelInfosForWindowPlacement()
                    ),
                    vacated: vacated
                )
            }
            Log.event.info("Stranded window rescue after display change moved=\(moved)")
            if moved > 0 {
                self.markWindowRefreshNeeded(invalidateCaches: true)
                self.pollAndUpdate(forceRender: true)
            }
        }
    }

    private func scheduleWindowLayoutMemoryRestorePasses(token: UInt64) {
        guard config.experimentalWindowLayoutMemoryEnabled else { return }
        cancelWindowLayoutMemoryRestoreWorkItems()
        isWindowLayoutMemoryRestoreActive = true

        let delays = Self.windowLayoutMemoryRestoreDelays
        for (index, delay) in delays.enumerated() {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard self.screenChangeToken == token else { return }
                guard self.config.experimentalWindowLayoutMemoryEnabled else { return }

                let summary = self.windowLayoutMemoryService.restoreAfterDisplayChangeIfPossible(
                    minStableDuration: Self.windowLayoutMemoryTopologyStableDuration,
                    placementBoundsByDisplayId: self.config.adjustWindowsForTaskbar
                        ? AccessibilityService.windowPlacementBoundsByDisplayId(
                            panels: self.taskbarPanelInfosForWindowPlacement()
                        )
                        : [:]
                )
                PerformanceMonitor.shared.recordDiagnosticSnapshot(
                    "window_layout_memory_restore_pass",
                    minIntervalSeconds: 0.5
                ) {
                    "index=\(index) id=\(summary.snapshotID ?? 0) age_ms=\(summary.snapshotAgeMilliseconds) cross_process_fallback=\(summary.allowsCrossProcessFallback) reason=\(summary.reason) restored=\(summary.restoredWindowCount) completed=\(summary.completedWindowCount) remaining=\(summary.remainingWindowCount) captured=\(summary.capturedWindowCount) outcomes=\(WindowLayoutMemoryService.restoreOutcomeSummary(summary.outcomeCounts))"
                }

                let isFinalPass = index == delays.count - 1
                if summary.remainingWindowCount == 0 {
                    // Do not let already-queued passes consume the next stable baseline.
                    self.cancelWindowLayoutMemoryRestoreWorkItems()
                } else if isFinalPass {
                    if WindowLayoutMemoryService.shouldDiscardSnapshotAfterFinalAttempt(reason: summary.reason) {
                        self.windowLayoutMemoryService.clear()
                    } else if summary.reason == "partial" || summary.reason == "attempted" {
                        self.windowLayoutMemoryService.finishRestoreSequence()
                    } else if self.windowLayoutMemoryService.discardSnapshotIfUnreachable(reason: summary.reason) {
                        Log.event.info("Window layout memory discarded unreachable snapshot id=\(summary.snapshotID ?? 0) reason=\(summary.reason)")
                    }
                    self.isWindowLayoutMemoryRestoreActive = false
                    self.windowLayoutMemoryRestoreWorkItems.removeAll()
                    PerformanceMonitor.shared.recordDiagnosticSnapshot(
                        "window_layout_memory_restore_sequence",
                        minIntervalSeconds: 0.25
                    ) {
                        "id=\(summary.snapshotID ?? 0) result=exhausted reason=\(summary.reason) remaining=\(summary.remainingWindowCount) snapshot_retained=\(!WindowLayoutMemoryService.shouldDiscardSnapshotAfterFinalAttempt(reason: summary.reason))"
                    }
                }

                guard summary.restoredWindowCount > 0 else { return }
                self.markWindowRefreshNeeded(invalidateCaches: true)
                self.pollAndUpdate(forceRender: true)
                self.panelManager.resumeAllDisplayLinks()
            }
            windowLayoutMemoryRestoreWorkItems.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func cancelWindowLayoutMemoryRestoreWorkItems() {
        for work in windowLayoutMemoryRestoreWorkItems {
            work.cancel()
        }
        windowLayoutMemoryRestoreWorkItems.removeAll()
        isWindowLayoutMemoryRestoreActive = false
    }

    private func cancelWindowLayoutMemoryRestoreForUserDrag() {
        cancelWindowLayoutMemoryRestoreWorkItems()
        let cleared = windowLayoutMemoryService.clearAfterUserDrag()
        lastWindowLayoutMemoryStableCaptureAt = CFAbsoluteTimeGetCurrent()
        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "window_layout_memory_restore_sequence",
            minIntervalSeconds: 0
        ) {
            "result=cancelled reason=user_drag snapshot_retained=\(!cleared)"
        }
        Log.event.info("Window layout memory recovery cancelled because the user moved a window snapshot_retained=\(!cleared)")
    }

    private func maybeRefreshWindowLayoutMemoryStableSnapshot(
        now: CFAbsoluteTime,
        observedWindowCount: Int
    ) {
        guard config.experimentalWindowLayoutMemoryEnabled,
              observedWindowCount > 0,
              panelManager.allPanels.count > 1 else {
            return
        }
        guard Self.shouldRefreshWindowLayoutMemoryStableSnapshot(
            now: now,
            lastCaptureAt: lastWindowLayoutMemoryStableCaptureAt,
            lastScreenChangeAt: lastScreenParametersChangeAt,
            isRestoreActive: isWindowLayoutMemoryRestoreActive,
            isDragging: MouseTracker.isUserDragActive
        ) else {
            return
        }

        lastWindowLayoutMemoryStableCaptureAt = now
        Task { [windowLayoutMemoryService] in
            let summary = await windowLayoutMemoryService.refreshStableSnapshot()
            guard summary.reason == "captured" else { return }
            PerformanceMonitor.shared.recordDiagnosticSnapshot(
                "window_layout_memory_stable_capture",
                minIntervalSeconds: 5.0
            ) {
                "id=\(summary.snapshotID ?? 0) recovery_pending=\(summary.recoveryPending) windows=\(summary.capturedWindowCount) replaced=\(summary.replacedExistingSnapshot)"
            }
        }
    }

    private func runScreenChangeRecoveryPass(token: UInt64) {
        guard screenChangeToken == token else { return }

        let reconcileResult = panelManager.reconcilePanelsForCurrentScreens(config: config, renderer: renderer)
        if reconcileResult == .rebuilt {
            lastBarViewDataSnapshotByDisplay.removeAll(keepingCapacity: true)
            lastBarViewIdentityByDisplay.removeAll(keepingCapacity: true)
            if isBarHidden {
                setBarHidden(true)
            } else {
                showPanelsAfterDelay()
            }
        }

        if reconcileResult != .unchanged {
            PerformanceMonitor.shared.recordDiagnosticSnapshot(
                "panel_visibility_transition",
                minIntervalSeconds: 0
            ) {
                "source=screen_reconcile token=\(token) result=\(String(describing: reconcileResult)) bar_hidden=\(self.isBarHidden ? 1 : 0) \(self.panelManager.visibilityDiagnosticSummary())"
            }
        }

        pruneDisplayScopedStateToActivePanels()
        markWindowRefreshNeeded(invalidateCaches: true)

        refreshSpaceKeyCache(displayIds: panelManager.allDisplayIds) { [weak self] in
            guard let self else { return }
            guard self.screenChangeToken == token else { return }
            self.pollAndUpdate(forceRender: true)
            self.panelManager.resumeAllDisplayLinks()
        }
    }

    private func pruneDisplayScopedStateToActivePanels() {
        let activeDisplayIds = Set(panelManager.allDisplayIds)
        cachedCurrentSpaceInfoByDisplay = cachedCurrentSpaceInfoByDisplay.filter { activeDisplayIds.contains($0.key) }
        pinnedBundleIdsByDisplay = pinnedBundleIdsByDisplay.filter { activeDisplayIds.contains($0.key) }
        displayUUIDs.removeAll()
        sidebarRevealUntilByDisplay = sidebarRevealUntilByDisplay.filter { activeDisplayIds.contains($0.key) }
        sidebarPresentationByDisplay = sidebarPresentationByDisplay.filter { activeDisplayIds.contains($0.key) }
        fullscreenRevealUntilByDisplay = fullscreenRevealUntilByDisplay.filter { activeDisplayIds.contains($0.key) }
        fullscreenManagedDisplayIds.formIntersection(activeDisplayIds)
        fullscreenRevealedDisplayIds.formIntersection(activeDisplayIds)
        fullscreenPriorSidebarPresentationByDisplay = fullscreenPriorSidebarPresentationByDisplay.filter {
            activeDisplayIds.contains($0.key)
        }
        lastBarViewDataSnapshotByDisplay = lastBarViewDataSnapshotByDisplay.filter { activeDisplayIds.contains($0.key) }
        lastBarViewIdentityByDisplay = lastBarViewIdentityByDisplay.filter { activeDisplayIds.contains($0.key) }
    }

    #if DEBUG
    func debugHideAllPreviews() {
        hideAllPreviews()
    }

    func debugHideGroupPreview(displayId: CGDirectDisplayID, immediate: Bool = false) {
        hideGroupPreview(displayId: displayId, immediate: immediate)
    }

    func debugHideSwitcher(commitSelection: Bool = false) {
        hideSwitcher(commitSelection: commitSelection)
    }

    @discardableResult
    func debugEnqueueThumbnailRequest(
        windowId: UInt32,
        targetSizePoints: CGSize,
        producer: WindowThumbnailService.ThumbnailProducer
    ) -> WindowThumbnailService.CaptureRequest? {
        thumbnailService.debugEnqueueRequest(
            windowId: CGWindowID(windowId),
            targetSizePoints: targetSizePoints,
            producer: producer
        )
    }

    func debugQueuedThumbnailRequests() -> [WindowThumbnailService.CaptureRequest] {
        thumbnailService.debugQueuedRequests()
    }

    func debugStoreCachedThumbnail(
        windowId: UInt32,
        sizePoints: CGSize,
        screenScale: CGFloat = 2.0,
        capturedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        thumbnailService.debugStoreCachedThumbnail(
            windowId: CGWindowID(windowId),
            targetSizePoints: sizePoints,
            image: NSImage(size: sizePoints),
            capturedAt: capturedAt,
            screenScale: screenScale
        )
    }

    func debugStoreLastGoodThumbnail(
        windowId: UInt32,
        sizePoints: CGSize,
        screenScale: CGFloat = 2.0,
        capturedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) {
        thumbnailService.debugStoreLastGoodThumbnail(
            windowId: CGWindowID(windowId),
            image: NSImage(size: sizePoints),
            sizePoints: sizePoints,
            capturedAt: capturedAt,
            screenScale: screenScale
        )
    }

    func debugCachedThumbnailWindowIds(for tier: WindowThumbnailService.ThumbnailTier) -> [UInt32] {
        thumbnailService.debugCachedWindowIds(for: tier).map { UInt32($0) }
    }

    func debugLastGoodThumbnailWindowIds() -> [UInt32] {
        thumbnailService.debugLastGoodWindowIds().map { UInt32($0) }
    }

    func debugSyncThumbnailLifecycleToLiveWindowIds(_ liveWindowIds: Set<UInt32>) {
        syncThumbnailLifecycleToLiveWindowIds(liveWindowIds)
    }

    private func installTestControl() {
        guard ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_CONTROL"] == "1" else { return }

        let center = DistributedNotificationCenter.default()
        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.spaceChange"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSpaceChange()
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.reloadConfig"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadConfig()
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.setHoverIndex"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let idx = (note.object as? String).flatMap(Int.init)
            MainActor.assumeIsolated {
                guard let self else { return }
                for panel in self.panelManager.allPanels {
                    let displayId = panel.displayId
                    panel.barView.setTestHoverIndex(idx)
                    self.renderer.setHoveredItemIndex(idx, for: displayId)
                    if let idx,
                       idx >= 0,
                       idx < panel.barView.visualItemRects.count {
                        _ = self.renderer.setHoverRect(panel.barView.visualItemRects[idx], for: displayId)
                    } else {
                        _ = self.renderer.setHoverRect(nil, for: displayId)
                    }
                    self.handlePreviewHover(displayId: displayId, hoverIndex: idx, panel: panel)
                    self.panelManager.resumeDisplayLink(for: displayId)
                }
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.setCursorPoint"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = note.object as? String
            let point: SIMD2<Float>? = {
                guard let raw, !raw.isEmpty else { return nil }
                let parts = raw.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count == 2,
                      let x = Float(parts[0]),
                      let y = Float(parts[1]) else { return nil }
                return SIMD2<Float>(x, y)
            }()
            MainActor.assumeIsolated {
                guard let self else { return }
                for panel in self.panelManager.allPanels {
                    self.renderer.setCursorPosition(point, for: panel.displayId)
                }
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.dragState"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = (note.object as? String)?
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            MainActor.assumeIsolated {
                guard let self, let raw, let command = raw.first else { return }
                switch command {
                case "start":
                    guard raw.count >= 4,
                          let sourceIndex = Int(raw[1]),
                          let cursorPrimary = Float(raw[2]),
                          let cursorOffset = Float(raw[3]) else { return }
                    MouseTracker.setDragging(true)
                    for panel in self.panelManager.allPanels {
                        self.renderer.startDrag(
                            sourceIndex: sourceIndex,
                            cursorX: cursorPrimary,
                            cursorOffsetInItem: cursorOffset,
                            config: self.config,
                            displayId: panel.displayId
                        )
                        if raw.count >= 5, let insertionIndex = Int(raw[4]) {
                            self.renderer.updateDragCursor(
                                cursorX: cursorPrimary,
                                insertionIndex: insertionIndex,
                                displayId: panel.displayId
                            )
                        }
                        self.panelManager.resumeDisplayLink(for: panel.displayId)
                    }
                case "update":
                    guard raw.count >= 3,
                          let cursorPrimary = Float(raw[1]),
                          let insertionIndex = Int(raw[2]) else { return }
                    MouseTracker.setDragging(true)
                    for panel in self.panelManager.allPanels {
                        self.renderer.updateDragCursor(
                            cursorX: cursorPrimary,
                            insertionIndex: insertionIndex,
                            displayId: panel.displayId
                        )
                        self.panelManager.resumeDisplayLink(for: panel.displayId)
                    }
                case "end":
                    MouseTracker.setDragging(false)
                    for panel in self.panelManager.allPanels {
                        self.renderer.endDrag(displayId: panel.displayId)
                        self.panelManager.resumeDisplayLink(for: panel.displayId)
                    }
                case "cancel":
                    MouseTracker.setDragging(false)
                    for panel in self.panelManager.allPanels {
                        self.renderer.cancelDrag(displayId: panel.displayId)
                        self.panelManager.resumeDisplayLink(for: panel.displayId)
                    }
                default:
                    return
                }
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.setSpaceId"),
            object: nil,
            queue: .main
        ) { note in
            let key = note.object as? String
            MainActor.assumeIsolated {
                if let key, !key.isEmpty {
                    SpacesService.testSpaceIdOverride = key
                } else {
                    SpacesService.testSpaceIdOverride = nil
                }
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.switcher"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = note.object as? String
            MainActor.assumeIsolated {
                self?.handleSwitcherTestControl(raw)
            }
        })

        testControlObservers.append(center.addObserver(
            forName: Notification.Name("com.liquidbar.testcontrol.dumpSnapshot"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let path = note.object as? String
            MainActor.assumeIsolated {
                guard let self, let path, !path.isEmpty else { return }
                self.dumpDebugSnapshot(to: path)
            }
        })
    }

    private func handleSwitcherTestControl(_ raw: String?) {
        let parts = (raw ?? "open")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let command = parts.first?.lowercased() ?? "open"
        let start = CACurrentMediaTime()
        let previousEntries = switcherEntries.count
        var count = 1
        var direction = 0
        var success = false

        switch command {
        case "open", "begin":
            direction = Self.testControlDirection(parts.dropFirst().first)
            success = beginSwitcherSession(initialDirection: direction == 0 ? 1 : direction, scheduleCommit: false)

        case "cycle":
            guard switcherPanel?.isVisible == true, !switcherEntries.isEmpty else {
                break
            }
            count = max(1, parts.dropFirst().first.flatMap(Int.init) ?? 1)
            direction = Self.testControlDirection(parts.dropFirst(2).first)
            if direction == 0 { direction = 1 }
            for _ in 0..<count {
                cycleSwitcherSelection(direction: direction)
            }
            success = true

        case "close", "cancel":
            hideSwitcher(commitSelection: false)
            success = true

        case "commit":
            hideSwitcher(commitSelection: true)
            success = true

        default:
            success = false
        }

        let durationMs = (CACurrentMediaTime() - start) * 1000.0
        let entries = switcherEntries.isEmpty ? previousEntries : switcherEntries.count
        PerformanceMonitor.shared.recordSwitcherAction(
            action: command,
            durationMs: durationMs,
            count: count,
            direction: direction,
            entries: entries,
            selectedIndex: switcherSelectedIndex,
            success: success
        )
    }

    private nonisolated static func testControlDirection(_ raw: String?) -> Int {
        guard let raw else { return 0 }
        switch raw.lowercased() {
        case "-1", "reverse", "backward", "backwards":
            return -1
        case "1", "+1", "forward", "forwards":
            return 1
        default:
            return Int(raw) ?? 0
        }
    }

    private func dumpDebugSnapshot(to path: String) {
        let cfg = LiquidBarDebugSnapshot.DebugConfig(
            itemSizing: config.itemSizing.rawValue,
            iconSize: config.iconSize,
            fontSize: config.fontSize,
            iconsOnly: config.iconsOnly,
            windowDisplayMode: config.windowDisplayMode.rawValue,
            showHiddenApps: config.showHiddenApps,
            adjustWindowsForTaskbar: config.adjustWindowsForTaskbar,
            tabbedTaskbarEnabled: config.tabbedTaskbarEnabled,
            windowTabGroupsEnabled: config.windowTabGroupsEnabled,
            previewsEnabled: config.previewsEnabled
        )

        var panels: [LiquidBarDebugSnapshot.Panel] = []
        panels.reserveCapacity(panelManager.allPanels.count)

        for panel in panelManager.allPanels {
            let displayId = panel.displayId

            let hoverRectNS = renderer.debugHoverRect(displayId: displayId)
            let hoverRect = hoverRectNS.map(LiquidBarDebugSnapshot.Rect.init)
            let cursorPointNS = renderer.debugCursorPoint(displayId: displayId)
            let cursorPoint = cursorPointNS.map(LiquidBarDebugSnapshot.Point.init)
            let previewPanel = previewPanelByDisplay[displayId]
            let groupPreviewPanel = groupPreviewPanelByDisplay[displayId]
            let tabGroupOverlay = tabGroupOverlayByDisplay[displayId]
            let sidebarPresentation = sidebarPresentationByDisplay[displayId]?.rawValue
            let pluginCardVisible = (pluginCardDisplayId == displayId) && (pluginCardPanel?.isVisible == true)
            let pluginCardTileId = pluginCardVisible ? self.pluginCardTileId : nil
            let hoverCursorNormalized: LiquidBarDebugSnapshot.Point? = {
                guard let hoverRectNS, let cursorPointNS else { return nil }
                guard hoverRectNS.width > 1, hoverRectNS.height > 1 else { return nil }
                let nx = (cursorPointNS.x - hoverRectNS.minX) / hoverRectNS.width
                let ny = (cursorPointNS.y - hoverRectNS.minY) / hoverRectNS.height
                guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return nil }
                return LiquidBarDebugSnapshot.Point(x: nx, y: ny)
            }()

            var items: [LiquidBarDebugSnapshot.Item] = []
            let panelItems = itemsForDisplay(displayId)
            items.reserveCapacity(panelItems.count)

            for (idx, item) in panelItems.enumerated() {
                let kind: String
                var windowId: UInt32? = nil
                var title: String? = nil
                switch item {
                case .window(let id, _, let t, _, _, _, _, _):
                    kind = "window"
                    windowId = id.raw
                    title = t
                case .appGroup:
                    kind = "app_group"
                case .windowOverflow(let windows, _):
                    kind = "window_overflow"
                    title = "\(windows.count)"
                case .pinnedApp:
                    kind = "pinned_app"
                case .launcher:
                    kind = "launcher"
                    title = item.displayTitle(iconsOnly: false)
                case .pluginTile:
                    kind = "plugin_tile"
                    title = item.displayTitle(iconsOnly: false)
                case .tabGroup:
                    kind = "tab_group"
                    title = item.displayTitle(iconsOnly: false)
                case .customSpacer:
                    kind = "custom_spacer"
                    title = item.displayTitle(iconsOnly: false)
                case .customText:
                    kind = "custom_text"
                    title = item.displayTitle(iconsOnly: false)
                case .customLink:
                    kind = "custom_link"
                    title = item.displayTitle(iconsOnly: false)
                case .customFolder:
                    kind = "custom_folder"
                    title = item.displayTitle(iconsOnly: false)
                }

                let accessibilityId: String
                switch item {
                case .window(let id, _, _, _, _, _, _, _):
                    accessibilityId = "liquidbar.item.window.\(id.raw)"
                case .appGroup(let bundleId, _, _, _, _, _, _, _):
                    accessibilityId = "liquidbar.item.group.\(bundleId)"
                case .windowOverflow:
                    accessibilityId = "liquidbar.item.window-overflow"
                case .pinnedApp(let bundleId, _, _):
                    accessibilityId = "liquidbar.item.pinned.\(bundleId)"
                case .launcher:
                    accessibilityId = "liquidbar.item.launcher"
                case .pluginTile(let id, _, _, _, _, _):
                    accessibilityId = "liquidbar.item.plugin.\(id)"
                case .tabGroup(let groupId, _, _, _, _, _, _, _):
                    accessibilityId = "liquidbar.item.tabgroup.\(groupId)"
                case .customSpacer(let id, _, _):
                    accessibilityId = "liquidbar.item.custom.spacer.\(id)"
                case .customText(let id, _, _):
                    accessibilityId = "liquidbar.item.custom.text.\(id)"
                case .customLink(let id, _, _, _, _):
                    accessibilityId = "liquidbar.item.custom.link.\(id)"
                case .customFolder(let id, _, _, _, _):
                    accessibilityId = "liquidbar.item.custom.folder.\(id)"
                }

                let visualRect: LiquidBarDebugSnapshot.Rect?
                if idx < panel.barView.visualItemRects.count {
                    visualRect = LiquidBarDebugSnapshot.Rect(panel.barView.visualItemRects[idx])
                } else {
                    visualRect = nil
                }

                let hitRect: LiquidBarDebugSnapshot.Rect?
                if idx < panel.barView.itemRects.count {
                    hitRect = LiquidBarDebugSnapshot.Rect(panel.barView.itemRects[idx].rect)
                } else {
                    hitRect = nil
                }

                items.append(LiquidBarDebugSnapshot.Item(
                    index: idx,
                    accessibilityId: accessibilityId,
                    kind: kind,
                    bundleId: item.bundleId,
                    windowId: windowId,
                    title: title,
                    displayTitle: item.displayTitle(iconsOnly: false),
                    visualRect: visualRect,
                    hitRect: hitRect
                ))
            }

            let bgAlpha = panel.backgroundColor.map { Double($0.alphaComponent) }

            panels.append(LiquidBarDebugSnapshot.Panel(
                displayId: UInt32(displayId),
                frame: LiquidBarDebugSnapshot.Rect(panel.frame),
                barBounds: LiquidBarDebugSnapshot.Rect(panel.barView.bounds),
                sidebarPresentation: sidebarPresentation,
                windowIsOpaque: panel.isOpaque,
                windowAlphaValue: panel.alphaValue,
                windowBackgroundAlpha: bgAlpha,
                hoverRect: hoverRect,
                cursorPoint: cursorPoint,
                hoverCursorNormalized: hoverCursorNormalized,
                previewVisible: previewPanel?.isVisible == true,
                previewWindowId: previewHoveredWindowIdByDisplay[displayId],
                groupPreviewVisible: groupPreviewPanel?.isVisible == true,
                groupPreviewKey: groupPreviewActiveKeyByDisplay[displayId],
                tabGroupOverlayVisible: tabGroupOverlay?.isVisible == true,
                tabGroupOverlayId: tabGroupOverlay?.tabGroupId,
                pluginCardVisible: pluginCardVisible,
                pluginCardTileId: pluginCardTileId,
                items: items
            ))
        }

        let snapshot = LiquidBarDebugSnapshot(
            timestamp: Date().timeIntervalSince1970,
            config: cfg,
            panels: panels
        )

        do {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            Log.event.error("Failed to dump debug snapshot to \(path): \(error)")
        }
    }
    #endif

    // MARK: - Window Adjustment

    private func adjustWindows(onScreenWindowList: [WindowServerRow]? = nil) {
        let finished = AccessibilityService.adjustWindowsForTaskbar(
            panels: taskbarPanelInfosForWindowPlacement(),
            windowList: onScreenWindowList
        )
        // A pass cut short to keep the bar responsive, or that met a window still
        // animating, picks up on the next poll.
        if !finished { pendingAXWindowAdjustmentCheck = true }
    }

    /// Panels that reserve screen space, skipping displays where an app is fullscreen.
    private func taskbarPanelInfosForWindowPlacement() -> [AccessibilityService.PanelInfo] {
        let fullscreenDisplayIds = panelManager.coveredFullscreenDisplayIds
            .union(panelManager.fullscreenProbes.pending)
        return panelManager.allPanels.compactMap { panel -> AccessibilityService.PanelInfo? in
            guard !fullscreenDisplayIds.contains(panel.displayId) else { return nil }
            return AccessibilityService.PanelInfo(
                displayId: panel.displayId,
                frame: panel.frame,
                position: panel.position
            )
        }
    }

    // MARK: - Helpers

    private func itemsForDisplay(_ displayId: CGDirectDisplayID) -> [TaskbarItem] {
        if let rendered = renderedItemsByDisplay[displayId] {
            return rendered
        }
        return PanelManager.items(currentItems, for: displayId, mode: config.windowDisplayMode)
    }

    private func checkForMovedWindows(_ windows: [WindowInfo]) -> Bool {
        for w in windows {
            if let old = lastWindowPositions[w.id.raw] {
                let dx = abs(w.bounds.x - old.x)
                let dy = abs(w.bounds.y - old.y)
                if dx > 5 || dy > 5 { return true }
            }
        }
        return false
    }

    private func updateWindowPositions(_ windows: [WindowInfo]) {
        lastWindowPositions.removeAll(keepingCapacity: true)
        for w in windows {
            lastWindowPositions[w.id.raw] = (w.bounds.x, w.bounds.y, w.bounds.width, w.bounds.height)
        }
    }
}


/// Selector-based so delivery can be `.deliverImmediately`: AppKit otherwise holds
/// distributed notifications while the app is inactive, which LiquidBar always is.
@MainActor
final class ExternalWindowCommandReceiver: NSObject {
    static let name = Notification.Name("com.gradigit.LiquidBar.windowCommand")
    private let handler: @MainActor (WindowCommand) -> Void

    init(handler: @escaping @MainActor (WindowCommand) -> Void) {
        self.handler = handler
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receive(_:)), name: Self.name, object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func receive(_ note: Notification) {
        guard let raw = note.object as? String, let command = WindowCommand(rawValue: raw) else { return }
        handler(command)
    }
}
