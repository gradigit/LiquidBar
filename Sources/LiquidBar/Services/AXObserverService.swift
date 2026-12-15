import AppKit
import ApplicationServices

/// Coalesce notifications at the earliest requested deadline. A later
/// title or geometry event must never push back an imminent window update.
@MainActor
final class WindowRefreshQueue {
    private var pending: DispatchWorkItem?
    private var deadline: DispatchTime?

    var isPending: Bool { pending != nil }

    func cancel() {
        pending?.cancel()
        pending = nil
        deadline = nil
    }

    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let next = DispatchTime.now() + delay
        if let deadline, deadline <= next { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = nil
                self.deadline = nil
                action()
            }
        }
        pending = work
        deadline = next
        if delay <= 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: next, execute: work)
        }
    }
}

/// AX-driven invalidation for window/app state changes.
///
/// One observer is installed per target app process. Notifications are coalesced
/// into a debounced callback so we don't flood the main run loop with refreshes.
@MainActor
final class AXObserverService {
    typealias EventHandler = @MainActor (EventBatch) -> Void

    enum EventReason: Hashable, Sendable {
        case windowCreated
        /// A window the app showed was destroyed.
        case windowDestroyed
        /// Any other element (tooltip, menu, popover, web content) was destroyed.
        case elementDestroyed
        /// An element of an app with no recorded windows was destroyed. It may have been
        /// a window, so it still counts as a close signal, without the urgent path.
        case unknownDestroyed
        case windowMoved
        case windowResized
        case windowMiniaturized
        case windowDeminiaturized
        case focusChanged
        case mainWindowChanged
        case titleChanged
        case applicationHidden
        case applicationShown
        case other
    }

    struct EventBatch: Equatable, Sendable {
        let reasons: Set<EventReason>
        let sourcePids: Set<pid_t>
        let notifications: [String]
        let observedGeometryChangeWhilePrimaryButtonDown: Bool

        init(
            reasons: Set<EventReason>,
            sourcePids: Set<pid_t>,
            notifications: [String],
            observedGeometryChangeWhilePrimaryButtonDown: Bool = false
        ) {
            self.reasons = reasons
            self.sourcePids = sourcePids
            self.notifications = notifications
            self.observedGeometryChangeWhilePrimaryButtonDown = observedGeometryChangeWhilePrimaryButtonDown
        }

        /// The reasons that invalidated video probes before window closes became urgent.
        var invalidatesVideoProbes: Bool {
            reasons.contains(.windowCreated) || reasons.contains(.focusChanged)
                || reasons.contains(.mainWindowChanged)
                || (!observedGeometryChangeWhilePrimaryButtonDown && reasons.contains(.windowResized))
        }

        var requiresImmediateRefresh: Bool {
            reasons.contains(.windowCreated) || reasons.contains(.windowDestroyed) || reasons.contains(.focusChanged)
                || reasons.contains(.mainWindowChanged)
                || (!observedGeometryChangeWhilePrimaryButtonDown && reasons.contains(.windowResized))
        }

        var creationSources: Set<pid_t>? {
            guard reasons.contains(.windowCreated), !sourcePids.isEmpty,
                  reasons.isSubset(of: [.windowCreated, .focusChanged, .mainWindowChanged,
                                        .titleChanged, .windowMoved, .windowResized]) else { return nil }
            return sourcePids
        }

        var invalidatesEnumerationCaches: Bool {
            !reasons.isDisjoint(with: [
                .windowCreated,
                .windowDestroyed,
                .elementDestroyed,
                .unknownDestroyed,
                .windowMiniaturized,
                .windowDeminiaturized,
                .applicationHidden,
                .applicationShown,
                .other,
            ])
        }

        var triggersWindowAdjustmentCheck: Bool {
            !reasons.isDisjoint(with: [
                .windowCreated,
                .windowMoved,
                .windowResized,
                .windowDeminiaturized,
                .applicationShown,
                .other,
            ])
        }
    }

    struct ObserverBackoffState {
        struct Failure: Equatable {
            let attempts: Int
            let nextRetryAt: CFAbsoluteTime
        }

        private(set) var failuresByPid: [pid_t: Failure] = [:]
        private let baseDelay: CFTimeInterval
        private let maxDelay: CFTimeInterval

        init(baseDelay: CFTimeInterval = 30.0, maxDelay: CFTimeInterval = 300.0) {
            self.baseDelay = baseDelay
            self.maxDelay = maxDelay
        }

        mutating func recordFailure(pid: pid_t, now: CFAbsoluteTime) {
            let attempts = (failuresByPid[pid]?.attempts ?? 0) + 1
            let shift = min(max(attempts - 1, 0), 8)
            let delay = min(maxDelay, baseDelay * CFTimeInterval(1 << shift))
            failuresByPid[pid] = Failure(
                attempts: attempts,
                nextRetryAt: now + delay
            )
        }

        mutating func recordSuccess(pid: pid_t) {
            failuresByPid.removeValue(forKey: pid)
        }

        mutating func prune(keeping wantedPids: Set<pid_t>) {
            failuresByPid = failuresByPid.filter { wantedPids.contains($0.key) }
        }

        func isBackedOff(pid: pid_t, now: CFAbsoluteTime) -> Bool {
            guard let failure = failuresByPid[pid] else { return false }
            return failure.nextRetryAt > now
        }

        func nextRetryDelay(now: CFAbsoluteTime) -> TimeInterval? {
            let next = failuresByPid.values.map(\.nextRetryAt).min()
            guard let next else { return nil }
            return max(0.0, next - now)
        }
    }

    // Constructed on one worker. Its run loop source is not attached until
    // ownership passes to the main actor. The worker never uses it again.
    private struct Entry: @unchecked Sendable {
        let observer: AXObserver
        let appElement: AXUIElement
        let notifications: [String]
    }

    private var entriesByPid: [pid_t: Entry] = [:]

    /// Window elements each observed app has shown. The destroyed notification fires for
    /// every element, so only a match here counts as a window close. Read from the AX
    /// callback, so guarded by a lock.
    private let knownWindowsLock = NSLock()
    nonisolated(unsafe) private var knownWindowsByPid: [pid_t: [AXUIElement]] = [:]
    nonisolated static let maxKnownWindowsPerApp = 64

    nonisolated private func rememberWindow(_ element: AXUIElement, pid: pid_t) {
        knownWindowsLock.lock()
        defer { knownWindowsLock.unlock() }
        var windows = knownWindowsByPid[pid] ?? []
        guard !windows.contains(where: { CFEqual($0, element) }) else { return }
        windows.append(element)
        if windows.count > Self.maxKnownWindowsPerApp { windows.removeFirst(windows.count - Self.maxKnownWindowsPerApp) }
        knownWindowsByPid[pid] = windows
    }

    /// Classifies a destroyed element of `pid`, removing it when it was a recorded window.
    nonisolated private func classifyDestroyed(_ element: AXUIElement, pid: pid_t) -> EventReason {
        knownWindowsLock.lock()
        defer { knownWindowsLock.unlock() }
        guard var windows = knownWindowsByPid[pid], !windows.isEmpty else { return .unknownDestroyed }
        guard let index = windows.firstIndex(where: { CFEqual($0, element) }) else { return .elementDestroyed }
        windows.remove(at: index)
        knownWindowsByPid[pid] = windows
        return .windowDestroyed
    }

    nonisolated private func forgetApp(_ pid: pid_t) {
        knownWindowsLock.lock()
        knownWindowsByPid.removeValue(forKey: pid)
        knownWindowsLock.unlock()
    }
    var hasInstalledObservers: Bool { !entriesByPid.isEmpty }
    private var observerBackoff = ObserverBackoffState()
    private var onEvent: EventHandler?
    private let events = WindowRefreshQueue()
    private var lastResizeAt: CFAbsoluteTime?
    private var lastCreationAt: CFAbsoluteTime?
    private var lastFinderFocusAt: CFAbsoluteTime?
    private let debounceDelay: TimeInterval = 0.02
    private let minimumFlushInterval: TimeInterval = 0.25
    private var lastFlushAt: CFAbsoluteTime?
    private var pendingReasons: Set<EventReason> = []
    private var pendingSourcePids: Set<pid_t> = []
    private var pendingNotifications: [String] = []
    private var pendingGeometryChangeWhilePrimaryButtonDown = false
    private let ownPid = ProcessInfo.processInfo.processIdentifier
    private var isStarted = false
    private var reconcileWorkItem: DispatchWorkItem?
    private var registration: Task<Void, Never>?
    private var finderPID: pid_t?
    private var pendingFinderFocus = false
    private let batchReconcileDelay: TimeInterval = 0.25
    private let minimumReconcileDelay: TimeInterval = 0.25
    private let axMessagingTimeout: Float = 0.05

    private nonisolated static let notifications: [String] = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXTitleChangedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification,
    ]

    func start(onEvent: @escaping EventHandler) {
        self.onEvent = onEvent
        if isStarted { return }
        isStarted = true
        refreshObservedApps()
    }

    func stop() {
        events.cancel()
        registration?.cancel()
        registration = nil
        finderPID = nil
        pendingFinderFocus = false
        lastCreationAt = nil
        lastResizeAt = nil
        lastFinderFocusAt = nil
        lastFlushAt = nil
        pendingReasons.removeAll(keepingCapacity: true)
        pendingSourcePids.removeAll(keepingCapacity: true)
        pendingNotifications.removeAll(keepingCapacity: true)
        pendingGeometryChangeWhilePrimaryButtonDown = false
        reconcileWorkItem?.cancel()
        reconcileWorkItem = nil

        for pid in Array(entriesByPid.keys) {
            removeObserver(for: pid)
        }
        entriesByPid.removeAll()
        observerBackoff = ObserverBackoffState()
        onEvent = nil
        isStarted = false
    }

    /// Reconcile installed observers with currently running applications.
    func refreshObservedApps() {
        guard isStarted else { return }
        guard AXIsProcessTrusted() else {
            registration?.cancel()
            registration = nil
            for pid in Array(entriesByPid.keys) {
                removeObserver(for: pid)
            }
            entriesByPid.removeAll()
            observerBackoff = ObserverBackoffState()
            return
        }

        guard registration == nil else {
            scheduleReconcile(after: batchReconcileDelay)
            return
        }
        var wantedPids = PerformanceMonitor.shared.measureSegment(
            "ax_observer_window_list",
            thresholdMs: 60.0
        ) {
            observablePids()
        }
        // Finder can own the desktop without any layer-zero folder windows.
        // Keep listening for the first folder even in that state.
        finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
            .first?.processIdentifier
        if let finderPID, finderPID > 0 { wantedPids.insert(finderPID) }
        observerBackoff.prune(keeping: wantedPids)

        for pid in Array(entriesByPid.keys) where !wantedPids.contains(pid) {
            removeObserver(for: pid)
        }

        let missing = wantedPids.subtracting(entriesByPid.keys).sorted()
        guard !missing.isEmpty else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let retryableMissing = missing.filter { !observerBackoff.isBackedOff(pid: $0, now: now) }
        guard !retryableMissing.isEmpty else {
            if let delay = observerBackoff.nextRetryDelay(now: now) {
                scheduleReconcile(after: delay)
            }
            return
        }

        // A slow app can take hundreds of milliseconds to answer the AX
        // registration calls. Keep one in flight and never wait on the UI.
        let pid = finderPID.flatMap { retryableMissing.contains($0) ? $0 : nil } ?? retryableMissing[0]
        let more = retryableMissing.count > 1
        registration = Task.detached(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let entry = self.makeObserver(for: pid)
            await MainActor.run {
                guard !Task.isCancelled, self.isStarted else { return }
                self.registration = nil
                if let entry {
                    self.entriesByPid[pid] = entry
                    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
                    self.observerBackoff.recordSuccess(pid: pid)
                } else {
                    self.observerBackoff.recordFailure(pid: pid, now: CFAbsoluteTimeGetCurrent())
                }
                if more {
                    self.scheduleReconcile(after: self.batchReconcileDelay)
                } else if let delay = self.observerBackoff.nextRetryDelay(now: CFAbsoluteTimeGetCurrent()) {
                    self.scheduleReconcile(after: delay)
                }
            }
        }
    }

    private func scheduleReconcile(after delay: TimeInterval) {
        reconcileWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshObservedApps()
        }
        reconcileWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(minimumReconcileDelay, delay), execute: work)
    }

    private func observablePids() -> Set<pid_t> {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[CFString: Any]] else {
            return []
        }

        return Self.observablePids(from: windowList, ownPid: ownPid)
    }

    nonisolated static func observablePids(from windowList: [[CFString: Any]], ownPid: pid_t) -> Set<pid_t> {
        var pids: Set<pid_t> = []
        pids.reserveCapacity(windowList.count)

        for dict in windowList {
            if let layer = WindowServerSurface.parseInt(dict[kCGWindowLayer as CFString]), layer != 0 {
                continue
            }
            let ownerName = dict[kCGWindowOwnerName as CFString] as? String
            guard let pid = WindowServerSurface.parsePid(dict[kCGWindowOwnerPID as CFString]),
                  shouldObserve(pid: pid, ownPid: ownPid, ownerName: ownerName) else {
                continue
            }
            pids.insert(pid)
        }

        return pids
    }

    nonisolated static func shouldObserve(pid: pid_t, ownPid: pid_t) -> Bool {
        shouldObserve(pid: pid, ownPid: ownPid, ownerName: nil)
    }

    nonisolated static func shouldObserve(pid: pid_t, ownPid: pid_t, ownerName: String?) -> Bool {
        guard pid > 0, pid != ownPid else { return false }
        guard let ownerName else { return true }
        return !isIgnoredSystemUIOwner(ownerName)
    }

    private nonisolated static func isIgnoredSystemUIOwner(_ ownerName: String) -> Bool {
        switch ownerName {
        case "CursorUIViewService",
             "TextInputMenuAgent",
             "TextInputSwitcher",
             "TextInputUIMacHelper":
            return true
        default:
            return false
        }
    }

    nonisolated static func parsePid(_ value: Any?) -> pid_t? {
        WindowServerSurface.parsePid(value)
    }

    private nonisolated func makeObserver(for pid: pid_t) -> Entry? {
        var rawObserver: AXObserver?
        let createErr = AXObserverCreate(pid, liquidBarAXObserverCallback, &rawObserver)
        guard createErr == .success, let observer = rawObserver else { return nil }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axMessagingTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        var registered: [String] = []
        registered.reserveCapacity(Self.notifications.count)

        for note in Self.notifications {
            guard !Task.isCancelled else { return nil }
            let err = AXObserverAddNotification(observer, appElement, note as CFString, refcon)
            switch err {
            case .success, .notificationAlreadyRegistered:
                registered.append(note)
            case .notificationUnsupported, .cannotComplete, .apiDisabled:
                continue
            default:
                continue
            }
        }

        guard !registered.isEmpty else { return nil }

        // Seed the app's current windows. Later ones arrive through created and focus events.
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement] {
            for window in windows.prefix(Self.maxKnownWindowsPerApp) { rememberWindow(window, pid: pid) }
        }

        return Entry(observer: observer, appElement: appElement, notifications: registered)
    }

    private func removeObserver(for pid: pid_t) {
        guard let entry = entriesByPid.removeValue(forKey: pid) else { return }
        forgetApp(pid)

        for note in entry.notifications {
            _ = AXObserverRemoveNotification(entry.observer, entry.appElement, note as CFString)
        }

        let source = AXObserverGetRunLoopSource(entry.observer)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
    }

    nonisolated static func reason(for notification: String) -> EventReason {
        switch notification {
        case kAXWindowCreatedNotification:
            return .windowCreated
        case kAXUIElementDestroyedNotification:
            return .windowDestroyed
        case kAXWindowMovedNotification:
            return .windowMoved
        case kAXWindowResizedNotification:
            return .windowResized
        case kAXWindowMiniaturizedNotification:
            return .windowMiniaturized
        case kAXWindowDeminiaturizedNotification:
            return .windowDeminiaturized
        case kAXFocusedWindowChangedNotification:
            return .focusChanged
        case kAXMainWindowChangedNotification:
            return .mainWindowChanged
        case kAXTitleChangedNotification:
            return .titleChanged
        case kAXApplicationHiddenNotification:
            return .applicationHidden
        case kAXApplicationShownNotification:
            return .applicationShown
        default:
            return .other
        }
    }

    nonisolated func handleNotification(_ notification: String, element: AXUIElement) {
        // The callback may come from AX run loop plumbing outside actor isolation.
        // Coalesce updates on the main actor.
        var pid: pid_t = 0
        let sourcePid: pid_t? = AXUIElementGetPid(element, &pid) == .success && pid > 0 ? pid : nil
        var reason = Self.reason(for: notification)
        if let sourcePid {
            switch notification {
            case kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                 kAXWindowMovedNotification, kAXWindowResizedNotification,
                 kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
                // For these the element is the window itself.
                rememberWindow(element, pid: sourcePid)
            case kAXUIElementDestroyedNotification:
                reason = classifyDestroyed(element, pid: sourcePid)
            default:
                break
            }
        } else if reason == .windowDestroyed {
            reason = .elementDestroyed
        }
        let observedGeometryChangeWhilePrimaryButtonDown =
            (reason == .windowMoved || reason == .windowResized)
            && MouseTracker.isPrimaryButtonDown
        Task { @MainActor [weak self] in
            self?.scheduleDebouncedEvent(
                reason: reason,
                sourcePid: sourcePid,
                notification: notification,
                observedGeometryChangeWhilePrimaryButtonDown: observedGeometryChangeWhilePrimaryButtonDown
            )
        }
    }

    private func scheduleDebouncedEvent(
        reason: EventReason,
        sourcePid: pid_t?,
        notification: String,
        observedGeometryChangeWhilePrimaryButtonDown: Bool
    ) {
        let firstReason = pendingReasons.isEmpty
        let inserted = pendingReasons.insert(reason).inserted
        if let sourcePid {
            pendingSourcePids.insert(sourcePid)
        }
        pendingNotifications.append(notification)
        pendingGeometryChangeWhilePrimaryButtonDown =
            pendingGeometryChangeWhilePrimaryButtonDown
            || observedGeometryChangeWhilePrimaryButtonDown

        // The first non-drag resize may be a fullscreen transition. Give it a
        // leading edge independent of title churn, keeping resize streams at 4 Hz.
        let finderFocus = sourcePid != nil && sourcePid == finderPID &&
            (reason == .mainWindowChanged || reason == .focusChanged)
        let resize = reason == .windowResized && !observedGeometryChangeWhilePrimaryButtonDown
        // A closed window should leave the bar at once; the close animation waits on this.
        let urgent = reason == .windowCreated || reason == .windowDestroyed || finderFocus || resize
        let promote = finderFocus && !pendingFinderFocus
        pendingFinderFocus = pendingFinderFocus || finderFocus
        guard firstReason || (urgent && inserted) || promote else { return }
        let delay = Self.flushDelay(
            now: CFAbsoluteTimeGetCurrent(),
            lastFlushAt: resize ? lastResizeAt : (finderFocus ? lastFinderFocusAt : (urgent ? lastCreationAt : lastFlushAt)),
            minimumDelay: urgent ? 0 : debounceDelay,
            minimumFlushInterval: urgent && !resize ? 0.08 : minimumFlushInterval
        )
        events.schedule(after: delay) { [weak self] in
            guard let self else { return }
            self.lastFlushAt = CFAbsoluteTimeGetCurrent()
            // Creations and closes share the urgent spacing, so a burst of closes
            // (an app quitting with many windows) cannot flood the main thread.
            if self.pendingReasons.contains(.windowCreated) || self.pendingReasons.contains(.windowDestroyed) {
                self.lastCreationAt = self.lastFlushAt
            }
            if self.pendingReasons.contains(.windowResized) { self.lastResizeAt = self.lastFlushAt }
            if self.pendingFinderFocus { self.lastFinderFocusAt = self.lastFlushAt }
            self.pendingFinderFocus = false
            let batch = EventBatch(
                reasons: self.pendingReasons,
                sourcePids: self.pendingSourcePids,
                notifications: self.pendingNotifications,
                observedGeometryChangeWhilePrimaryButtonDown:
                    self.pendingGeometryChangeWhilePrimaryButtonDown
            )
            self.pendingReasons.removeAll(keepingCapacity: true)
            self.pendingSourcePids.removeAll(keepingCapacity: true)
            self.pendingNotifications.removeAll(keepingCapacity: true)
            self.pendingGeometryChangeWhilePrimaryButtonDown = false
            self.onEvent?(batch)
        }
    }

    #if DEBUG
    var debugFinderNotifications: [String] {
        finderPID.flatMap { entriesByPid[$0]?.notifications } ?? []
    }

    // Exercise the real batching path without registering any desktop observers.
    func debugEnqueue(_ reason: EventReason, finder: Bool = false, deliver: @escaping EventHandler) {
        onEvent = deliver
        if finder { finderPID = 42 }
        scheduleDebouncedEvent(reason: reason, sourcePid: finder ? 42 : nil, notification: "fixture",
                               observedGeometryChangeWhilePrimaryButtonDown: false)
    }
    #endif

    /// The first event after a quiet period flushes after `minimumDelay`; events in a
    /// busy stream are batched so flushes are at least `minimumFlushInterval` apart.
    nonisolated static func flushDelay(
        now: CFAbsoluteTime,
        lastFlushAt: CFAbsoluteTime?,
        minimumDelay: TimeInterval,
        minimumFlushInterval: TimeInterval
    ) -> TimeInterval {
        guard let lastFlushAt else { return minimumDelay }
        let elapsed = now - lastFlushAt
        guard elapsed >= 0 else { return minimumDelay }
        return max(minimumDelay, minimumFlushInterval - elapsed)
    }
}

private func liquidBarAXObserverCallback(
    observer: AXObserver,
    element: AXUIElement,
    notification: CFString,
    refcon: UnsafeMutableRawPointer?
) {
    _ = observer
    guard let refcon else { return }
    let service = Unmanaged<AXObserverService>.fromOpaque(refcon).takeUnretainedValue()
    service.handleNotification(notification as String, element: element)
}
