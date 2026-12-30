import Cocoa
import ApplicationServices
import Darwin

/// The WindowServer ID of an Accessibility window. Private, but long stable and
/// relied on by most macOS window managers; it is the only exact link between a
/// bar item and the app's window.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowId: UnsafeMutablePointer<CGWindowID>) -> AXError

@MainActor
final class AccessibilityService {
    private static var didPromptThisRun: Bool = false
    private struct AdjustmentKey: Hashable {
        let pid: pid_t
        let windowId: UInt32
    }
    private struct AdjustmentRecord {
        let targetX: CGFloat
        let targetY: CGFloat
        let targetWidth: CGFloat
        let targetHeight: CGFloat
        let appliedAt: CFAbsoluteTime
    }
    private static var recentAdjustments: [AdjustmentKey: AdjustmentRecord] = [:]
    /// Consecutive passes that found a window mid-animation. Bounded, so a window whose
    /// two frames never agree falls back to the slow periodic check.
    private static var unsettledPasses: [AdjustmentKey: Int] = [:]
    private static let maxUnsettledPasses = 5
    private static let adjustTolerance: CGFloat = 1.0
    private static let adjustCooldown: CFTimeInterval = 0.40
    /// The longest one app may take to answer while windows are adjusted. macOS's
    /// own default is about 6 s, and this runs on the main thread: an app busy
    /// entering full screen used to freeze the bar for seconds.
    static let adjustMessagingTimeout: Float = 0.25
    /// How long one adjustment pass may run before it stops and resumes on the next poll.
    static let adjustTimeBudget: CFTimeInterval = 0.15
    /// An app that was slow to answer is left alone this long.
    static let unresponsiveBackoff: CFTimeInterval = 3.0
    private static var unresponsiveUntil: [pid_t: CFAbsoluteTime] = [:]
    /// The cap on any Accessibility request that sets no timeout of its own.
    static let globalMessagingTimeout: Float = 1.0

    /// Caps every Accessibility request in this process, so one unresponsive app
    /// cannot stall LiquidBar for macOS's default of about 6 s. Calls that set their
    /// own, shorter timeout keep it.
    static func capAccessibilityTimeouts() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), globalMessagingTimeout)
    }
    private static let adjustmentMinHeight: CGFloat = 100.0
    private static let adjustmentCacheTTL: CFTimeInterval = 8.0
    private static let matchedFocusMaxAttempts = 4
    nonisolated private static let containedAuxiliaryOverlapThreshold: CGFloat = 0.85
    nonisolated private static let protrudingAuxiliaryOverlapThreshold: CGFloat = 0.55
    nonisolated private static let containedAuxiliaryMaxAreaRatio: CGFloat = 0.35
    nonisolated private static let protrudingAuxiliaryMaxAreaRatio: CGFloat = 0.12
    nonisolated private static let axSurfaceMatchMinAreaRatio: CGFloat = 0.55

    private enum FocusFailureReason: String {
        case windowMissing
        case verificationFailed
    }

    enum FocusPlanStrategy: String, Equatable {
        case axTarget
        case axAppHandoff
        case frontWindowOnly
        case stop
    }

    struct WindowScopedFocusPlan: Equatable {
        let matchedStrategies: [FocusPlanStrategy]
        let unmatchedStrategies: [FocusPlanStrategy]
    }

    struct WindowLookupResult: Equatable {
        let pid: pid_t
        let bounds: CGRect
        let title: String
    }

    private enum FrontmostWindowVerification {
        case exactMatch
        case wrongWindow
        case windowIdUnavailable
        case wrongApplication
    }

    struct FocusWindowRoutingHooks {
        var findOnScreenWindow: (UInt32) -> WindowLookupResult?
        var findOffScreenWindow: (UInt32) -> WindowLookupResult?
        var bundleIdForPid: (pid_t) -> String
        var createApplicationElement: (pid_t) -> AXUIElement
        var copyWindows: (AXUIElement) -> CFArray?
        var matchWindow: (CFArray, UInt32, CGRect, String) -> AXUIElement?
        var focusMatched: (AXUIElement, AXUIElement, pid_t, String, UInt32?) -> Void
        var focusUnmatched: (pid_t, String, UInt32) -> Void
    }

    #if DEBUG
    private static var debugFocusWindowRoutingHooks: FocusWindowRoutingHooks?
    #endif

    static func requestPermission() {
        // Avoid spamming the system prompt; once per launch is enough.
        guard !didPromptThisRun else { return }
        didPromptThisRun = true

        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Focus Window

    static func strictWindowScopedFocusPlan(bundleId: String) -> WindowScopedFocusPlan {
        WindowScopedFocusPlan(
            matchedStrategies: [
                .axTarget,
                .axAppHandoff,
                .frontWindowOnly,
                .stop,
            ],
            unmatchedStrategies: [
                .frontWindowOnly,
                .stop,
            ]
        )
    }

    static func focusWindow(windowId: UInt32) {
        if focusOwnAppSwitcherWindow(windowId: windowId) {
            return
        }

        let hooks = currentFocusWindowRoutingHooks()
        guard let window = hooks.findOnScreenWindow(windowId) ?? hooks.findOffScreenWindow(windowId) else { return }
        let bundleId = hooks.bundleIdForPid(window.pid)
        let appEl = hooks.createApplicationElement(window.pid)

        // A full-screen window on another desktop: this exact one, never a similar one here.
        if FullscreenPageHandles.shared.isPage(windowId), hooks.findOnScreenWindow(windowId) == nil {
            if let page = FullscreenPageHandles.shared.handle(windowId) {
                hooks.focusMatched(appEl, page, window.pid, bundleId, windowId)
            } else {
                hooks.focusUnmatched(window.pid, bundleId, windowId)
            }
            return
        }

        if let axWindows = hooks.copyWindows(appEl),
           let axWin = hooks.matchWindow(
               axWindows,
               windowId,
               window.bounds,
               window.title
           ) {
            hooks.focusMatched(
                appEl,
                axWin,
                window.pid,
                bundleId,
                windowId
            )
        } else {
            hooks.focusUnmatched(window.pid, bundleId, windowId)
        }
    }

    /// Returns the frontmost window's CGWindowID when available.
    /// Useful for scroll-wheel window cycling without maintaining our own focus state.
    static func focusedWindowId() -> UInt32? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_FOCUSED_WINDOW_ID"],
           let n = UInt32(raw),
           n != 0 {
            return n
        }
        #endif

        return frontmostWindowIdForFrontmostApp()
    }

    /// Best-effort fallback when AX focus can't be resolved: returns the frontmost
    /// on-screen layer-0 window id.
    ///
    /// This uses the documented front-to-back ordering of `CGWindowListCopyWindowInfo`.
    static func frontmostWindowIdForFrontmostApp() -> UInt32? {
        frontmostOnScreenWindowCandidate()?.windowId
    }

    private static func frontmostOnScreenWindowCandidate() -> (pid: pid_t, windowId: UInt32)? {
        guard let windowList = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else { return nil }

        guard let surface = WindowServerSurface.firstNormalWindow(
            in: windowList, ownPid: getpid(), ownWindows: { ownAppSwitcherWindowIds() }
        ) else { return nil }
        let page = FullscreenGeometry.page(behind: surface, in: { WindowServerSurface.surfaces(from: windowList) },
                                           displays: FullscreenGeometry.activeDisplays)
        return (pid: surface.pid, windowId: page ?? surface.windowId)
    }

    static func isOwnAppSwitcherWindow(_ window: NSWindow) -> Bool {
        isOwnAppSwitcherWindow(
            isPanel: window is NSPanel,
            styleMask: window.styleMask,
            collectionBehavior: window.collectionBehavior,
            canBecomeKey: window.canBecomeKey
        )
    }

    static func isOwnAppSwitcherWindow(
        isPanel: Bool,
        styleMask: NSWindow.StyleMask,
        collectionBehavior: NSWindow.CollectionBehavior,
        canBecomeKey: Bool
    ) -> Bool {
        if isPanel { return false }
        if collectionBehavior.contains(.ignoresCycle) { return false }
        if !styleMask.contains(.titled) { return false }
        return canBecomeKey
    }

    static func ownAppWindowId(windowNumber: Int) -> UInt32? {
        WindowNumber.appKitWindowNumber(windowNumber)
    }

    static func closeOwnAppWindow(windowId: UInt32) -> Bool {
        guard let app = NSApp,
              let window = app.windows.first(where: {
            ownAppWindowId(windowNumber: $0.windowNumber) == windowId
        }) else {
            return false
        }
        window.performClose(nil)
        return true
    }

    private static func ownAppSwitcherWindowIds() -> Set<UInt32> {
        guard let app = NSApp else { return [] }
        return Set(app.windows.compactMap { window in
            guard window.isVisible,
                  !window.isMiniaturized,
                  isOwnAppSwitcherWindow(window),
                  let windowId = ownAppWindowId(windowNumber: window.windowNumber) else {
                return nil
            }
            return windowId
        })
    }

    @discardableResult
    private static func focusOwnAppSwitcherWindow(windowId: UInt32) -> Bool {
        guard let app = NSApp,
              let window = app.windows.first(where: {
            isOwnAppSwitcherWindow($0)
                && ownAppWindowId(windowNumber: $0.windowNumber) == windowId
        }) else {
            return false
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    // MARK: - Close Window

    /// Close a window without focusing it. Uses Cmd+W via CGEvent to avoid the
    /// focus flash that AX close button press causes on background windows.
    /// Falls back to AX close button + re-focus if CGEvent approach fails.
    @discardableResult
    nonisolated static func closeWindow(windowId: UInt32) -> Bool {
        guard let (pid, bounds, title) = findCGWindow(windowId: windowId) else {
            // Full screen on another desktop. Cmd+W would close whatever window is here.
            guard FullscreenPageHandles.shared.isPage(windowId),
                  let page = FullscreenPageHandles.shared.handle(windowId) else { return false }
            var button: CFTypeRef?
            AXUIElementCopyAttributeValue(page, kAXCloseButtonAttribute as CFString, &button)
            return axElement(from: button).map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
        }

        // Use AX close button — this closes the window without focusing the app.
        // Cmd+W (sendCmdW) causes macOS to bring the app to the foreground.
        let appEl = AXUIElementCreateApplication(pid)
        guard let axWindows = copyAXWindows(appEl) else {
            // AX unavailable — fall back to Cmd+W
            return sendCmdW(to: pid)
        }

        if let axWin = matchAXWindow(
            in: axWindows,
            targetWindowId: windowId,
            targetBounds: bounds,
            targetTitle: title
        ) {
            var closeButton: CFTypeRef?
            AXUIElementCopyAttributeValue(axWin, kAXCloseButtonAttribute as CFString, &closeButton)
            if let btn = axElement(from: closeButton) {
                return AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success
            } else {
                // No close button (e.g. dialog) — fall back to Cmd+W
                return sendCmdW(to: pid)
            }
        }

        // Window not found via deterministic AX matching — fall back to Cmd+W
        return sendCmdW(to: pid)
    }

    /// Send Cmd+W keypress to a specific process. Returns true if the event was posted.
    nonisolated private static func sendCmdW(to pid: pid_t) -> Bool {
        // Key code 13 = W on US keyboard layout
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }

    // MARK: - Launcher helpers

    /// Open Apple's Spotlight app directly, independent of the user's Cmd+Space binding.
    static func openSpotlight() {
        launchApp(bundleId: "com.apple.Spotlight")
    }

    // MARK: - Adjust Windows for Taskbar

    struct PanelInfo: Sendable {
        let displayId: CGDirectDisplayID
        let frame: NSRect
        let position: Position
    }

    struct WindowAdjustmentPlan: Equatable, Sendable {
        let originalFrame: CGRect
        let targetFrame: CGRect
        let usableFrame: CGRect
        let needsMove: Bool
        let needsResize: Bool
    }

    struct RestorableWindowSnapshot: Codable, Equatable, Sendable {
        let pid: pid_t
        let bundleId: String
        let windowId: UInt32
        let title: String
        let frame: CGRect
        let displayUUID: String
        let displayFrame: CGRect
    }

    enum WindowFrameRestoreOutcome: String, CaseIterable, Equatable, Hashable, Sendable {
        case alreadyAtTarget = "already_at_target"
        case restored
        case dragInProgress = "drag_in_progress"
        case targetDisplayUnavailable = "target_display_unavailable"
        case liveWindowUnavailable = "live_window_unavailable"
        case accessibilityWindowsUnavailable = "accessibility_windows_unavailable"
        case accessibilityWindowUnmatched = "accessibility_window_unmatched"
        case mutationRejected = "mutation_rejected"
        case verificationUnavailable = "verification_unavailable"
        case verificationFailed = "verification_failed"
    }

    struct RestorableLiveWindow: Equatable, Sendable {
        let pid: pid_t
        let bundleId: String
        let windowId: UInt32
        let frame: CGRect
        let title: String
    }

    struct RestorableWindowRestoreBatchResult: Equatable, Sendable {
        let completedSnapshots: [RestorableWindowSnapshot]
        let restoredWindowCount: Int
        let outcomeCounts: [WindowFrameRestoreOutcome: Int]

        var completedWindowCount: Int {
            completedSnapshots.count
        }
    }

    typealias WindowMutationCandidate = WindowServerSurface

    struct WindowAdjustmentPlanner: Sendable {
        let tolerance: CGFloat
        let minimumSize: CGFloat

        init(tolerance: CGFloat = 1.0, minimumSize: CGFloat = 100.0) {
            self.tolerance = tolerance
            self.minimumSize = minimumSize
        }

        /// Where a window under the bar should go, or nil to leave it alone. Only the bar's
        /// own edge counts: a window hanging off another edge of the screen was put there.
        /// A window inside the display gives up the strip under the bar. One dragged past the
        /// display's edge moves back instead, so it keeps its size.
        func plan(
            forWindowFrame windowFrame: CGRect,
            panel: PanelInfo,
            screenCGBounds: CGRect,
            screenNSFrame: NSRect,
            menuBarInset: CGFloat = 0
        ) -> WindowAdjustmentPlan? {
            guard let usableFrame = usableFrame(
                panel: panel,
                screenCGBounds: screenCGBounds,
                screenNSFrame: screenNSFrame
            ) else {
                return nil
            }
            // Window managers park hidden windows with only a sliver on screen.
            let visible = windowFrame.intersection(screenCGBounds)
            guard !visible.isNull, visible.width >= 10, visible.height >= 10 else { return nil }

            var targetFrame = windowFrame
            switch panel.position {
            case .bottom:
                guard let y = farSpan(windowFrame.minY, windowFrame.height,
                                      near: usableFrame.minY + menuBarInset, limit: usableFrame.maxY,
                                      displayEnd: screenCGBounds.maxY) else { return nil }
                targetFrame.origin.y = y.start
                targetFrame.size.height = y.length
            case .right:
                guard let x = farSpan(windowFrame.minX, windowFrame.width,
                                      near: usableFrame.minX, limit: usableFrame.maxX,
                                      displayEnd: screenCGBounds.maxX) else { return nil }
                targetFrame.origin.x = x.start
                targetFrame.size.width = x.length
            case .top:
                guard windowFrame.minY < usableFrame.minY - tolerance else { return nil }
                targetFrame.origin.y = usableFrame.minY
                targetFrame.size.height = min(windowFrame.height, usableFrame.height)
            case .left:
                guard windowFrame.minX < usableFrame.minX - tolerance else { return nil }
                targetFrame.origin.x = usableFrame.minX
                targetFrame.size.width = min(windowFrame.width, usableFrame.width)
            }

            let needsMove = abs(targetFrame.origin.x - windowFrame.origin.x) > tolerance
                || abs(targetFrame.origin.y - windowFrame.origin.y) > tolerance
            let needsResize = abs(targetFrame.width - windowFrame.width) > tolerance
                || abs(targetFrame.height - windowFrame.height) > tolerance
            guard needsMove || needsResize else { return nil }

            return WindowAdjustmentPlan(
                originalFrame: windowFrame,
                targetFrame: targetFrame,
                usableFrame: usableFrame,
                needsMove: needsMove,
                needsResize: needsResize
            )
        }

        /// One axis of `plan` for a bar on the bottom or right edge.
        private func farSpan(
            _ start: CGFloat, _ length: CGFloat, near: CGFloat, limit: CGFloat, displayEnd: CGFloat
        ) -> (start: CGFloat, length: CGFloat)? {
            guard start + length > limit + tolerance else { return nil }
            if start + length <= displayEnd + tolerance, limit - start >= minimumSize {
                return (start, limit - start)
            }
            let kept = min(length, limit - near)
            return (max(near, limit - kept), kept)
        }

        func usableFrame(
            panel: PanelInfo,
            screenCGBounds: CGRect,
            screenNSFrame: NSRect
        ) -> CGRect? {
            let panelInsetFromTop = max(0, screenNSFrame.maxY - panel.frame.minY)
            let panelInsetFromBottom = max(0, panel.frame.maxY - screenNSFrame.minY)
            let panelInsetFromLeft = max(0, panel.frame.maxX - screenNSFrame.minX)
            let panelInsetFromRight = max(0, screenNSFrame.maxX - panel.frame.minX)

            let clampedTopInset = min(panelInsetFromTop, screenCGBounds.height)
            let clampedBottomInset = min(panelInsetFromBottom, screenCGBounds.height)
            let clampedLeftInset = min(panelInsetFromLeft, screenCGBounds.width)
            let clampedRightInset = min(panelInsetFromRight, screenCGBounds.width)

            let reservedLeft: CGFloat
            let reservedRight: CGFloat
            let reservedTop: CGFloat
            let reservedBottom: CGFloat
            switch panel.position {
            case .top:
                reservedLeft = screenCGBounds.minX
                reservedRight = screenCGBounds.maxX
                reservedTop = screenCGBounds.minY + clampedTopInset
                reservedBottom = screenCGBounds.maxY
            case .bottom:
                reservedLeft = screenCGBounds.minX
                reservedRight = screenCGBounds.maxX
                reservedTop = screenCGBounds.minY
                reservedBottom = screenCGBounds.maxY - clampedBottomInset
            case .left:
                reservedLeft = screenCGBounds.minX + clampedLeftInset
                reservedRight = screenCGBounds.maxX
                reservedTop = screenCGBounds.minY
                reservedBottom = screenCGBounds.maxY
            case .right:
                reservedLeft = screenCGBounds.minX
                reservedRight = screenCGBounds.maxX - clampedRightInset
                reservedTop = screenCGBounds.minY
                reservedBottom = screenCGBounds.maxY
            }

            let usableWidth = reservedRight - reservedLeft
            let usableHeight = reservedBottom - reservedTop
            guard usableWidth >= minimumSize, usableHeight >= minimumSize else { return nil }

            return CGRect(x: reservedLeft, y: reservedTop, width: usableWidth, height: usableHeight)
        }

        func windowSpansMultipleDisplays(
            _ window: WindowBounds,
            screens: [(displayId: UInt32, bounds: WindowBounds)]
        ) -> Bool {
            var count = 0
            for screen in screens {
                if window.intersectionArea(with: screen.bounds) > 4.0 {
                    count += 1
                    if count > 1 { return true }
                }
            }
            return false
        }
    }

    /// - Parameter windowList: an on-screen WindowServer list captured this poll, if
    ///   available; otherwise a fresh one is fetched.
    /// Moves and resizes windows that sit under a bar. Returns false when the pass
    /// stopped early to keep the main thread responsive, so the caller retries soon.
    @discardableResult
    static func adjustWindowsForTaskbar(panels: [PanelInfo], windowList providedWindowList: [WindowServerRow]? = nil) -> Bool {
        guard !MouseTracker.isUserDragActive else { return true }
        guard !DisplayReconfigurationGate.shared.isSuppressed() else { return true }
        guard !panels.isEmpty else { return true }
        let passStart = CFAbsoluteTimeGetCurrent()

        guard let windowList = providedWindowList
            ?? WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else { return true }

        let now = CFAbsoluteTimeGetCurrent()
        if !recentAdjustments.isEmpty {
            recentAdjustments = recentAdjustments.filter { now - $0.value.appliedAt <= adjustmentCacheTTL }
        }
        if !unresponsiveUntil.isEmpty {
            unresponsiveUntil = unresponsiveUntil.filter { $0.value > now }
        }

        let activeDisplayBounds = activeDisplayBoundsById()
        guard !activeDisplayBounds.isEmpty else { return true }
        let assignmentScreens: [(displayId: UInt32, bounds: WindowBounds)] = activeDisplayBounds.map { (did, rect) in
            (
                UInt32(did),
                WindowBounds(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
            )
        }
        let nsScreensByDisplayId: [CGDirectDisplayID: NSScreen] = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
                guard let did = screen.displayId else { return nil }
                return (did, screen)
            }
        )
        let panelsByDisplayId: [CGDirectDisplayID: PanelInfo] = Dictionary(
            uniqueKeysWithValues: panels.map { ($0.displayId, $0) }
        )
        let planner = WindowAdjustmentPlanner(tolerance: adjustTolerance, minimumSize: adjustmentMinHeight)
        let candidates = windowMutationCandidates(
            from: windowList,
            excludingPid: ProcessInfo.processInfo.processIdentifier
        )

        if !unsettledPasses.isEmpty {
            let listed = Set(candidates.map { AdjustmentKey(pid: $0.pid, windowId: $0.windowId) })
            unsettledPasses = unsettledPasses.filter { listed.contains($0.key) }
        }
        var retrySoon = false

        for candidate in candidates {
            guard !DisplayReconfigurationGate.shared.isSuppressed() else { return true }
            guard CFAbsoluteTimeGetCurrent() - passStart < adjustTimeBudget else { return false }
            guard isMutableWindowSurfaceCandidate(candidate, among: candidates) else { continue }
            // QuickHUD parks a pre-started agent window under the taskbar on purpose.
            if candidate.title.contains("QuickHUD spare") { continue }

            let pid = candidate.pid
            let windowId = candidate.windowId
            let wr = candidate.frame
            let windowBounds = WindowBounds(x: wr.origin.x, y: wr.origin.y, width: wr.width, height: wr.height)

            // Skip windows spanning multiple displays — these are often special utility/palette windows.
            if planner.windowSpansMultipleDisplays(windowBounds, screens: assignmentScreens) { continue }

            // Resolve monitor using the same geometry assignment logic as window enumeration.
            let monitorId = DisplayAssignment.monitorId(for: windowBounds, screens: assignmentScreens)
            let displayId = CGDirectDisplayID(monitorId.raw)

            guard let panel = panelsByDisplayId[displayId],
                  let screenCG = activeDisplayBounds[displayId],
                  let screenNS = nsScreensByDisplayId[displayId] else { continue }

            guard let plan = planner.plan(
                forWindowFrame: wr,
                panel: panel,
                screenCGBounds: screenCG,
                screenNSFrame: screenNS.frame,
                menuBarInset: max(0, screenNS.frame.maxY - screenNS.visibleFrame.maxY)
            ) else {
                continue
            }
            let targetFrame = plan.targetFrame
            let newX = targetFrame.origin.x
            let newY = targetFrame.origin.y
            let newW = targetFrame.width
            let newH = targetFrame.height
            let needsMove = plan.needsMove
            let needsResize = plan.needsResize

            let key = AdjustmentKey(pid: pid, windowId: windowId)
            if let last = recentAdjustments[key],
               now - last.appliedAt < adjustCooldown,
               abs(last.targetX - newX) <= adjustTolerance,
               abs(last.targetY - newY) <= adjustTolerance,
               abs(last.targetWidth - newW) <= adjustTolerance,
               abs(last.targetHeight - newH) <= adjustTolerance {
                continue
            }

            // Apply via AX API
            if unresponsiveUntil[pid] != nil { continue }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, adjustMessagingTimeout)
            let askedAt = CFAbsoluteTimeGetCurrent()
            let axWindows = copyAXWindows(appEl)
            if CFAbsoluteTimeGetCurrent() - askedAt >= Double(adjustMessagingTimeout) * 0.8 {
                unresponsiveUntil[pid] = CFAbsoluteTimeGetCurrent() + unresponsiveBackoff
                Log.ax.info("Window adjustment skips slow app pid=\(pid) for \(unresponsiveBackoff, format: .fixed(precision: 1))s")
                continue
            }
            guard let axWindows else { continue }

            if let axWin = matchAXWindow(
                in: axWindows,
                targetWindowId: windowId,
                targetBounds: wr,
                targetTitle: candidate.title
            ) {
                guard !DisplayReconfigurationGate.shared.isSuppressed() else { return true }
                AXUIElementSetMessagingTimeout(axWin, adjustMessagingTimeout)
                // The plan came from WindowServer's frame. While a window is being minimized
                // or restored that is the animated shape near the Dock, and writing it back
                // would leave the real window small and out of place.
                guard isSettledForAdjustment(
                    windowServerFrame: wr,
                    accessibilityPosition: getAXPosition(axWin),
                    accessibilitySize: getAXSize(axWin),
                    minimized: getAXBool(axWin, attribute: kAXMinimizedAttribute as CFString) ?? false
                ) else {
                    let passes = (unsettledPasses[key] ?? 0) + 1
                    unsettledPasses[key] = passes
                    if passes <= maxUnsettledPasses { retrySoon = true }
                    Log.ax.info("Window adjustment waits for id=\(windowId) pass=\(passes)")
                    continue
                }
                unsettledPasses[key] = nil
                // Apply size first, then position to keep the final rect deterministic.
                if needsResize {
                    setAXSize(axWin, size: CGSize(width: newW, height: newH))
                }
                if needsMove {
                    setAXPosition(axWin, point: CGPoint(x: newX, y: newY))
                }
                recentAdjustments[key] = AdjustmentRecord(targetX: newX, targetY: newY, targetWidth: newW, targetHeight: newH, appliedAt: now)
                Log.ax.info(
                    "Adjusted window id=\(windowId) pid=\(pid) display=\(displayId) x:\(wr.minX, format: .fixed(precision: 1))->\(newX, format: .fixed(precision: 1)) y:\(wr.minY, format: .fixed(precision: 1))->\(newY, format: .fixed(precision: 1)) w:\(wr.width, format: .fixed(precision: 1))->\(newW, format: .fixed(precision: 1)) h:\(wr.height, format: .fixed(precision: 1))->\(newH, format: .fixed(precision: 1))"
                )
                continue
            }

            // Fallback: match by geometry when the target window cannot be matched exactly.
            for j in 0..<CFArrayGetCount(axWindows) {
                guard CFAbsoluteTimeGetCurrent() - passStart < adjustTimeBudget * 2 else { return false }
                guard let axWin = axElement(at: j, in: axWindows) else { continue }
                AXUIElementSetMessagingTimeout(axWin, adjustMessagingTimeout)
                guard let axPos = getAXPosition(axWin) else { continue }
                guard let axSize = getAXSize(axWin) else { continue }
                let axRect = CGRect(origin: axPos, size: axSize)

                if abs(axPos.x - wr.origin.x) < 5,
                   abs(axPos.y - wr.origin.y) < 5,
                   isPlausibleAXSurfaceMatch(targetBounds: wr, axBounds: axRect),
                   isSettledForAdjustment(
                       windowServerFrame: wr,
                       accessibilityPosition: axPos,
                       accessibilitySize: axSize,
                       minimized: getAXBool(axWin, attribute: kAXMinimizedAttribute as CFString) ?? false
                   ) {
                    guard !DisplayReconfigurationGate.shared.isSuppressed() else { return true }
                    if needsResize {
                        setAXSize(axWin, size: CGSize(width: newW, height: newH))
                    }
                    if needsMove {
                        setAXPosition(axWin, point: CGPoint(x: newX, y: newY))
                    }
                    recentAdjustments[key] = AdjustmentRecord(targetX: newX, targetY: newY, targetWidth: newW, targetHeight: newH, appliedAt: now)
                    Log.ax.info(
                        "Adjusted window(fallback) id=\(windowId) pid=\(pid) display=\(displayId) x:\(wr.minX, format: .fixed(precision: 1))->\(newX, format: .fixed(precision: 1)) y:\(wr.minY, format: .fixed(precision: 1))->\(newY, format: .fixed(precision: 1)) w:\(wr.width, format: .fixed(precision: 1))->\(newW, format: .fixed(precision: 1)) h:\(wr.height, format: .fixed(precision: 1))->\(newH, format: .fixed(precision: 1))"
                    )
                    break
                }
            }
        }
        return !retrySoon
    }

    /// Whether WindowServer and the app agree on where the window is, so a plan made from
    /// WindowServer's frame can safely be written to the app's window.
    nonisolated static func isSettledForAdjustment(
        windowServerFrame: CGRect,
        accessibilityPosition: CGPoint?,
        accessibilitySize: CGSize?,
        minimized: Bool
    ) -> Bool {
        guard !minimized, let position = accessibilityPosition, let size = accessibilitySize else { return false }
        return !isTransientFrame(windowServerSize: windowServerFrame.size, accessibilitySize: size)
            && abs(position.x - windowServerFrame.minX) < 5
            && abs(position.y - windowServerFrame.minY) < 5
    }

    /// Where windows may be placed on each display: the display minus LiquidBar's panel and
    /// minus the menu bar, keyed by display ID, in the global top-left coordinates of
    /// `CGDisplayBounds`. Displays without a panel are omitted.
    static func windowPlacementBoundsByDisplayId(panels: [PanelInfo]) -> [CGDirectDisplayID: CGRect] {
        guard !panels.isEmpty else { return [:] }
        let activeDisplayBounds = activeDisplayBoundsById()
        let nsScreensByDisplayId: [CGDirectDisplayID: NSScreen] = Dictionary(
            NSScreen.screens.compactMap { screen in
                guard let did = screen.displayId else { return nil }
                return (did, screen)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let planner = WindowAdjustmentPlanner()
        var result: [CGDirectDisplayID: CGRect] = [:]
        for panel in panels {
            guard let screenCG = activeDisplayBounds[panel.displayId],
                  let screenNS = nsScreensByDisplayId[panel.displayId],
                  let usable = planner.usableFrame(
                      panel: panel,
                      screenCGBounds: screenCG,
                      screenNSFrame: screenNS.frame
                  ) else { continue }
            let bounds = placementBounds(
                usable: usable,
                screenCGBounds: screenCG,
                menuBarInset: max(0, screenNS.frame.maxY - screenNS.visibleFrame.maxY)
            )
            // visibleFrame also excludes a visible Dock. Keep windows out from under it,
            // as on displays without a panel.
            let primaryTop = NSScreen.screens.first?.frame.maxY ?? screenNS.frame.maxY
            let visible = screenNS.visibleFrame
            let visibleCG = CGRect(x: visible.minX, y: primaryTop - visible.maxY,
                                   width: visible.width, height: visible.height)
            result[panel.displayId] = excludingDock(bounds, visible: visibleCG)
        }
        return result
    }

    /// The placement area inside the display's visible frame. Falls back to the
    /// unclipped area when the two do not overlap sensibly.
    nonisolated static func excludingDock(_ bounds: CGRect, visible: CGRect) -> CGRect {
        let clipped = bounds.intersection(visible)
        guard !clipped.isNull, clipped.width >= bounds.width / 2, clipped.height >= bounds.height / 2 else {
            return bounds
        }
        return clipped
    }

    /// Trims the menu bar off a panel-aware usable frame. macOS keeps windows below the menu
    /// bar, so a frame that starts above it would be pushed down into the panel.
    nonisolated static func placementBounds(
        usable: CGRect,
        screenCGBounds: CGRect,
        menuBarInset: CGFloat
    ) -> CGRect {
        let top = max(usable.minY, screenCGBounds.minY + menuBarInset)
        guard top < usable.maxY else { return usable }
        return CGRect(x: usable.minX, y: top, width: usable.width, height: usable.maxY - top)
    }

    // MARK: - Experimental Window Layout Memory

    static func captureRestorableWindowSnapshots(
        displayUUIDByDisplayId: [CGDirectDisplayID: String],
        displayBoundsByUUID: [String: CGRect]
    ) -> [RestorableWindowSnapshot] {
        guard let windowList = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else { return [] }

        let activeDisplayBounds = activeDisplayBoundsById()
        guard !activeDisplayBounds.isEmpty else { return [] }
        let assignmentScreens: [(displayId: UInt32, bounds: WindowBounds)] = activeDisplayBounds.map { displayId, rect in
            (
                UInt32(displayId),
                WindowBounds(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
            )
        }
        let planner = WindowAdjustmentPlanner()
        let candidates = windowMutationCandidates(
            from: windowList,
            excludingPid: ProcessInfo.processInfo.processIdentifier
        )
        var snapshots: [RestorableWindowSnapshot] = []
        snapshots.reserveCapacity(candidates.count)

        for candidate in candidates {
            guard isMutableWindowSurfaceCandidate(candidate, among: candidates) else { continue }

            let pid = candidate.pid
            let windowId = candidate.windowId
            let rect = candidate.frame
            guard rect.width >= 80, rect.height >= 80 else { continue }

            let windowBounds = WindowBounds(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
            if planner.windowSpansMultipleDisplays(windowBounds, screens: assignmentScreens) { continue }

            let monitorId = DisplayAssignment.monitorId(for: windowBounds, screens: assignmentScreens)
            let displayId = CGDirectDisplayID(monitorId.raw)
            guard let displayUUID = displayUUIDByDisplayId[displayId],
                  let displayFrame = displayBoundsByUUID[displayUUID] else { continue }

            let bundleId = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            snapshots.append(
                RestorableWindowSnapshot(
                    pid: pid,
                    bundleId: bundleId,
                    windowId: windowId,
                    title: candidate.title,
                    frame: rect,
                    displayUUID: displayUUID,
                    displayFrame: displayFrame
                )
            )
        }

        return snapshots
    }

    @discardableResult
    static func restoreWindowFrame(
        _ snapshot: RestorableWindowSnapshot,
        activeDisplayBoundsByUUID: [String: CGRect],
        clampBoundsByUUID: [String: CGRect] = [:],
        allowCrossProcessFallback: Bool = true
    ) -> Bool {
        let catalog = makeRestorableWindowCatalog()
        var axWindowsByPID: [pid_t: CFArray] = [:]
        return restoreWindowFrameResult(
            snapshot,
            activeDisplayBoundsByUUID: activeDisplayBoundsByUUID,
            clampBoundsByUUID: clampBoundsByUUID,
            liveWindowCatalog: catalog,
            axWindowsByPID: &axWindowsByPID,
            allowCrossProcessFallback: allowCrossProcessFallback
        ).restored
    }

    static func restoreWindowFrames(
        _ snapshots: [RestorableWindowSnapshot],
        activeDisplayBoundsByUUID: [String: CGRect],
        clampBoundsByUUID: [String: CGRect] = [:],
        allowCrossProcessFallback: Bool = true
    ) -> RestorableWindowRestoreBatchResult {
        guard !snapshots.isEmpty else {
            return RestorableWindowRestoreBatchResult(
                completedSnapshots: [],
                restoredWindowCount: 0,
                outcomeCounts: [:]
            )
        }

        let catalog = makeRestorableWindowCatalog()
        var axWindowsByPID: [pid_t: CFArray] = [:]
        var completed: [RestorableWindowSnapshot] = []
        completed.reserveCapacity(snapshots.count)
        var restored = 0
        var outcomeCounts: [WindowFrameRestoreOutcome: Int] = [:]

        for snapshot in snapshots {
            let result = restoreWindowFrameResult(
                snapshot,
                activeDisplayBoundsByUUID: activeDisplayBoundsByUUID,
                clampBoundsByUUID: clampBoundsByUUID,
                liveWindowCatalog: catalog,
                axWindowsByPID: &axWindowsByPID,
                allowCrossProcessFallback: allowCrossProcessFallback
            )
            if result.completed {
                completed.append(snapshot)
            }
            if result.restored {
                restored += 1
            }
            outcomeCounts[result.outcome, default: 0] += 1
        }

        return RestorableWindowRestoreBatchResult(
            completedSnapshots: completed,
            restoredWindowCount: restored,
            outcomeCounts: outcomeCounts
        )
    }

    private struct WindowFrameRestoreResult {
        let outcome: WindowFrameRestoreOutcome

        var completed: Bool {
            AccessibilityService.shouldCompleteWindowLayoutRestoreAttempt(outcome)
        }

        var restored: Bool {
            outcome == .restored
        }
    }

    nonisolated static func shouldCompleteWindowLayoutRestoreAttempt(
        _ outcome: WindowFrameRestoreOutcome
    ) -> Bool {
        switch outcome {
        case .alreadyAtTarget, .restored, .verificationUnavailable, .verificationFailed:
            true
        default:
            false
        }
    }

    private static func restoreWindowFrameResult(
        _ snapshot: RestorableWindowSnapshot,
        activeDisplayBoundsByUUID: [String: CGRect],
        clampBoundsByUUID: [String: CGRect],
        liveWindowCatalog: RestorableWindowCatalog,
        axWindowsByPID: inout [pid_t: CFArray],
        allowCrossProcessFallback: Bool
    ) -> WindowFrameRestoreResult {
        guard !MouseTracker.isUserDragActive else {
            return WindowFrameRestoreResult(outcome: .dragInProgress)
        }
        guard let targetFrame = windowLayoutRestoreTargetFrame(
            for: snapshot,
            activeDisplayBoundsByUUID: activeDisplayBoundsByUUID,
            clampBoundsByUUID: clampBoundsByUUID
        ) else {
            return WindowFrameRestoreResult(outcome: .targetDisplayUnavailable)
        }
        guard let liveWindow = findRestorableLiveWindow(
            for: snapshot,
            in: liveWindowCatalog,
            allowCrossProcessFallback: allowCrossProcessFallback
        ) else {
            return WindowFrameRestoreResult(outcome: .liveWindowUnavailable)
        }
        guard !framesAreClose(liveWindow.frame, targetFrame, tolerance: 3.0) else {
            return WindowFrameRestoreResult(outcome: .alreadyAtTarget)
        }

        let appEl = AXUIElementCreateApplication(liveWindow.pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        guard let axWindows = copyAXWindows(for: liveWindow.pid, appElement: appEl, cache: &axWindowsByPID) else {
            return WindowFrameRestoreResult(outcome: .accessibilityWindowsUnavailable)
        }

        let targetTitle = liveWindow.title.isEmpty ? snapshot.title : liveWindow.title
        if let axWin = matchAXWindow(
            in: axWindows,
            targetWindowId: liveWindow.windowId,
            targetBounds: liveWindow.frame,
            targetTitle: targetTitle
        ) {
            let write = applyFrameSizePositionSize(
                targetFrame,
                setSize: { setAXSize(axWin, size: $0) },
                setPosition: { setAXPosition(axWin, point: $0) }
            )
            guard write.resized || write.moved else {
                return WindowFrameRestoreResult(outcome: .mutationRejected)
            }
            guard let finalPosition = getAXPosition(axWin),
                  let finalSize = getAXSize(axWin) else {
                return WindowFrameRestoreResult(outcome: .verificationUnavailable)
            }

            let finalFrame = CGRect(origin: finalPosition, size: finalSize)
            let outcome: WindowFrameRestoreOutcome = framesAreClose(finalFrame, targetFrame, tolerance: 4.0)
                ? .restored
                : .verificationFailed
            return WindowFrameRestoreResult(outcome: outcome)
        }

        return WindowFrameRestoreResult(outcome: .accessibilityWindowUnmatched)
    }

    /// Writes a frame as size → position → size, the order Rectangle, AeroSpace, yabai and
    /// Silica use. The first size write happens while the window is still on its old
    /// display, where macOS may clamp it (for example to the laptop's height); the second
    /// write applies the full size once the window sits on the target display.
    @discardableResult
    nonisolated static func applyFrameSizePositionSize(
        _ frame: CGRect,
        setSize: (CGSize) -> Bool,
        setPosition: (CGPoint) -> Bool
    ) -> (resized: Bool, moved: Bool) {
        let firstResize = setSize(frame.size)
        let moved = setPosition(frame.origin)
        let secondResize = setSize(frame.size)
        return (firstResize || secondResize, moved)
    }

    nonisolated static func framesAreClose(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance &&
            abs(lhs.origin.y - rhs.origin.y) <= tolerance &&
            abs(lhs.width - rhs.width) <= tolerance &&
            abs(lhs.height - rhs.height) <= tolerance
    }

    /// - Parameter clampBoundsByUUID: optional per-display area the restored window must fit
    ///   in, such as the area above LiquidBar's taskbar. Missing entries fall back to the
    ///   full display bounds; translation and scaling always use the full display bounds.
    nonisolated static func windowLayoutRestoreTargetFrame(
        for snapshot: RestorableWindowSnapshot,
        activeDisplayBoundsByUUID: [String: CGRect],
        clampBoundsByUUID: [String: CGRect] = [:]
    ) -> CGRect? {
        guard let activeDisplayFrame = activeDisplayBoundsByUUID[snapshot.displayUUID],
              activeDisplayFrame.width > 0,
              activeDisplayFrame.height > 0,
              snapshot.displayFrame.width > 0,
              snapshot.displayFrame.height > 0 else {
            return nil
        }

        let displaySizeTolerance: CGFloat = 2.0
        let scaleX = abs(activeDisplayFrame.width - snapshot.displayFrame.width) <= displaySizeTolerance
            ? 1.0
            : activeDisplayFrame.width / snapshot.displayFrame.width
        let scaleY = abs(activeDisplayFrame.height - snapshot.displayFrame.height) <= displaySizeTolerance
            ? 1.0
            : activeDisplayFrame.height / snapshot.displayFrame.height

        let relativeX = snapshot.frame.minX - snapshot.displayFrame.minX
        let relativeY = snapshot.frame.minY - snapshot.displayFrame.minY
        let translated = CGRect(
            x: activeDisplayFrame.minX + relativeX * scaleX,
            y: activeDisplayFrame.minY + relativeY * scaleY,
            width: snapshot.frame.width * scaleX,
            height: snapshot.frame.height * scaleY
        )
        let clampFrame: CGRect
        if let usable = clampBoundsByUUID[snapshot.displayUUID],
           usable.width >= 80, usable.height >= 80,
           activeDisplayFrame.contains(usable) {
            clampFrame = usable
        } else {
            clampFrame = activeDisplayFrame
        }
        return clampedWindowLayoutRestoreFrame(translated, inside: clampFrame)
    }

    private nonisolated static func clampedWindowLayoutRestoreFrame(
        _ frame: CGRect,
        inside displayFrame: CGRect
    ) -> CGRect? {
        let width = min(max(frame.width, 80.0), displayFrame.width)
        let height = min(max(frame.height, 80.0), displayFrame.height)
        guard width > 0, height > 0 else { return nil }

        let minX = displayFrame.minX
        let maxX = displayFrame.maxX - width
        let minY = displayFrame.minY
        let maxY = displayFrame.maxY - height
        let x = maxX >= minX ? min(max(frame.minX, minX), maxX) : displayFrame.minX
        let y = maxY >= minY ? min(max(frame.minY, minY), maxY) : displayFrame.minY

        return CGRect(
            x: x.rounded(),
            y: y.rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
    }

    // MARK: - Unhide / Unminimize

    /// Hide an app by bundle identifier (Cmd+H behavior).
    static func hideApp(bundleId: String) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleId
        }) else { return }
        app.hide()
    }

    /// Unhide an app by bundle identifier
    static func unhideApp(bundleId: String) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleId
        }) else { return }
        app.unhide()
        app.activate()
    }

    /// Unminimize a specific window by its CGWindow ID
    static func unminimizeWindow(windowId: UInt32) {
        guard let (pid, bounds, title) = findCGWindowOffScreen(windowId: windowId) ?? findCGWindow(windowId: windowId) else {
            return
        }

        let appEl = AXUIElementCreateApplication(pid)
        guard let axWindows = copyAXWindows(appEl) else { return }

        if let axWin = matchAXWindow(
            in: axWindows,
            targetWindowId: windowId,
            targetBounds: bounds,
            targetTitle: title,
            requireMinimized: true
        ) {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, false as CFTypeRef)
            focusAXWindow(
                appEl: appEl,
                axWindow: axWin,
                pid: pid,
                bundleId: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "",
                windowId: windowId
            )
            return
        }

        // Fallback: unminimize the first minimized AX window.
        for i in 0..<CFArrayGetCount(axWindows) {
            guard let axWin = axElement(at: i, in: axWindows) else { continue }
            if getAXBool(axWin, attribute: kAXMinimizedAttribute as CFString) == true {
                AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, false as CFTypeRef)
                focusAXWindow(
                    appEl: appEl,
                    axWindow: axWin,
                    pid: pid,
                    bundleId: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "",
                    windowId: nil
                )
                return
            }
        }
    }

    /// Minimize a specific window by its CGWindow ID (Windows-style "click focused item again").
    static func minimizeWindow(windowId: UInt32) {
        guard let (pid, bounds, title) = findCGWindow(windowId: windowId) else { return }

        let appEl = AXUIElementCreateApplication(pid)
        guard let axWindows = copyAXWindows(appEl) else { return }

        if let axWin = matchAXWindow(
            in: axWindows,
            targetWindowId: windowId,
            targetBounds: bounds,
            targetTitle: title
        ) {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, true as CFTypeRef)
            return
        }

        // Fallback: minimize the first AX window.
        if CFArrayGetCount(axWindows) > 0 {
            if let axWin = axElement(at: 0, in: axWindows) {
                AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, true as CFTypeRef)
            }
        }
    }

    // MARK: - Launch App

    static func launchApp(bundleId: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    // MARK: - Private Helpers

    private struct RestorableWindowKey: Hashable {
        let pid: pid_t
        let windowId: UInt32
    }

    private struct RestorableWindowTitleKey: Hashable {
        let pid: pid_t
        let title: String
    }

    private struct RestorableWindowBundleTitleKey: Hashable {
        let bundleId: String
        let title: String
    }

    private struct RestorableWindowCatalog {
        let byWindowKey: [RestorableWindowKey: RestorableLiveWindow]
        let uniqueByTitleKey: [RestorableWindowTitleKey: RestorableLiveWindow]
        let uniqueByBundleTitleKey: [RestorableWindowBundleTitleKey: RestorableLiveWindow]
    }

    private static func findRestorableLiveWindow(
        for snapshot: RestorableWindowSnapshot,
        in catalog: RestorableWindowCatalog,
        allowCrossProcessFallback: Bool
    ) -> RestorableLiveWindow? {
        if let exact = catalog.byWindowKey[RestorableWindowKey(pid: snapshot.pid, windowId: snapshot.windowId)],
           snapshot.bundleId.isEmpty || exact.bundleId == snapshot.bundleId {
            return exact
        }

        guard !snapshot.title.isEmpty else { return nil }
        if let sameProcessTitle = catalog.uniqueByTitleKey[RestorableWindowTitleKey(pid: snapshot.pid, title: snapshot.title)],
           snapshot.bundleId.isEmpty || sameProcessTitle.bundleId == snapshot.bundleId {
            return sameProcessTitle
        }
        if allowCrossProcessFallback, !snapshot.bundleId.isEmpty {
            return catalog.uniqueByBundleTitleKey[
                RestorableWindowBundleTitleKey(bundleId: snapshot.bundleId, title: snapshot.title)
            ]
        }
        return nil
    }

    private static func makeRestorableWindowCatalog() -> RestorableWindowCatalog {
        guard let windowList = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else {
            return RestorableWindowCatalog(
                byWindowKey: [:],
                uniqueByTitleKey: [:],
                uniqueByBundleTitleKey: [:]
            )
        }

        let candidates = windowMutationCandidates(from: windowList)
        var byWindowKey: [RestorableWindowKey: RestorableLiveWindow] = [:]
        var titleBuckets: [RestorableWindowTitleKey: [RestorableLiveWindow]] = [:]
        var bundleTitleBuckets: [RestorableWindowBundleTitleKey: [RestorableLiveWindow]] = [:]
        byWindowKey.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard isMutableWindowSurfaceCandidate(candidate, among: candidates) else { continue }

            let pid = candidate.pid
            let windowId = candidate.windowId
            let title = candidate.title
            let bundleId = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            let liveWindow = RestorableLiveWindow(
                pid: pid,
                bundleId: bundleId,
                windowId: windowId,
                frame: candidate.frame,
                title: title
            )
            byWindowKey[RestorableWindowKey(pid: pid, windowId: windowId)] = liveWindow

            if !title.isEmpty {
                titleBuckets[RestorableWindowTitleKey(pid: pid, title: title), default: []].append(liveWindow)
                if !bundleId.isEmpty {
                    bundleTitleBuckets[
                        RestorableWindowBundleTitleKey(bundleId: bundleId, title: title),
                        default: []
                    ].append(liveWindow)
                }
            }
        }

        let uniqueByTitleKey = titleBuckets.compactMapValues { matches in
            matches.count == 1 ? matches[0] : nil
        }
        let uniqueByBundleTitleKey = bundleTitleBuckets.compactMapValues { matches in
            matches.count == 1 ? matches[0] : nil
        }
        return RestorableWindowCatalog(
            byWindowKey: byWindowKey,
            uniqueByTitleKey: uniqueByTitleKey,
            uniqueByBundleTitleKey: uniqueByBundleTitleKey
        )
    }

    nonisolated private static func findCGWindow(windowId: UInt32) -> (pid_t, CGRect, String)? {
        guard let windowList = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else { return nil }

        guard let surface = WindowServerSurface.find(windowId, in: windowList) else { return nil }
        return (surface.pid, surface.frame, surface.title)
    }

    /// Find a window that may be off-screen (minimized/hidden)
    private static func findCGWindowOffScreen(windowId: UInt32) -> (pid_t, CGRect, String)? {
        guard let windowList = WindowServerSurface.rows([.optionAll, .excludeDesktopElements]) else { return nil }

        guard let surface = WindowServerSurface.find(windowId, in: windowList) else { return nil }
        return (surface.pid, surface.frame, surface.title)
    }

    private static func focusAXWindow(
        appEl: AXUIElement,
        axWindow: AXUIElement,
        pid: pid_t,
        bundleId: String,
        windowId: UInt32? = nil
    ) {
        let targetWindowId = windowId

        for strategy in strictWindowScopedFocusPlan(bundleId: bundleId).matchedStrategies.prefix(matchedFocusMaxAttempts) {
            guard performMatchedFocusStrategy(
                strategy,
                appEl: appEl,
                axWindow: axWindow,
                pid: pid
            ) else { continue }

            if isMatchedFocusVerified(
                appEl: appEl,
                axWindow: axWindow,
                pid: pid,
                targetWindowId: targetWindowId
            ) {
                return
            }
        }

        logFocusFailure(
            pid: pid,
            bundleId: bundleId,
            targetWindowId: targetWindowId,
            reason: .verificationFailed
        )
    }

    private static func focusWindowWithoutAX(
        pid: pid_t,
        bundleId: String,
        targetWindowId: UInt32
    ) {
        let plan = strictWindowScopedFocusPlan(bundleId: bundleId)

        for strategy in plan.unmatchedStrategies {
            switch strategy {
            case .frontWindowOnly:
                guard activateFrontWindowOnly(pid: pid) else { continue }
                if isFrontmostTargetWindowVerified(
                    pid: pid,
                    targetWindowId: targetWindowId,
                    allowPidOnlyFallbackWhenWindowIdUnavailable: false
                ) {
                    return
                }
            case .axTarget, .axAppHandoff, .stop:
                break
            }
        }

        logFocusFailure(
            pid: pid,
            bundleId: bundleId,
            targetWindowId: targetWindowId,
            reason: .verificationFailed
        )
    }

    private static func performMatchedFocusStrategy(
        _ strategy: FocusPlanStrategy,
        appEl: AXUIElement,
        axWindow: AXUIElement,
        pid: pid_t
    ) -> Bool {
        switch strategy {
        case .axTarget:
            applyAXFocus(appEl: appEl, axWindow: axWindow)
            return true
        case .axAppHandoff:
            focusApplicationAX(appEl)
            applyAXFocus(appEl: appEl, axWindow: axWindow)
            return true
        case .frontWindowOnly:
            guard activateFrontWindowOnly(pid: pid) else { return false }
            applyAXFocus(appEl: appEl, axWindow: axWindow)
            return true
        case .stop:
            return false
        }
    }

    private static func frontmostMatches(pid: pid_t, windowId: UInt32?) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        guard let windowId else { return true }
        return frontmostWindowIdForFrontmostApp() == windowId
    }

    private static func currentFocusWindowRoutingHooks() -> FocusWindowRoutingHooks {
        #if DEBUG
        debugFocusWindowRoutingHooks ?? makeLiveFocusWindowRoutingHooks()
        #else
        makeLiveFocusWindowRoutingHooks()
        #endif
    }

    private static func makeLiveFocusWindowRoutingHooks() -> FocusWindowRoutingHooks {
        FocusWindowRoutingHooks(
            findOnScreenWindow: { windowId in
                guard let (pid, bounds, title) = findCGWindow(windowId: windowId) else { return nil }
                return WindowLookupResult(pid: pid, bounds: bounds, title: title)
            },
            findOffScreenWindow: { windowId in
                guard let (pid, bounds, title) = findCGWindowOffScreen(windowId: windowId) else { return nil }
                return WindowLookupResult(pid: pid, bounds: bounds, title: title)
            },
            bundleIdForPid: { pid in
                NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            },
            createApplicationElement: { AXUIElementCreateApplication($0) },
            copyWindows: { copyAXWindows($0) },
            matchWindow: { axWindows, targetWindowId, targetBounds, targetTitle in
                matchAXWindow(
                    in: axWindows,
                    targetWindowId: targetWindowId,
                    targetBounds: targetBounds,
                    targetTitle: targetTitle
                )
            },
            focusMatched: { appEl, axWindow, pid, bundleId, windowId in
                focusAXWindow(
                    appEl: appEl,
                    axWindow: axWindow,
                    pid: pid,
                    bundleId: bundleId,
                    windowId: windowId
                )
            },
            focusUnmatched: { pid, bundleId, targetWindowId in
                focusWindowWithoutAX(
                    pid: pid,
                    bundleId: bundleId,
                    targetWindowId: targetWindowId
                )
            }
        )
    }

    private static func isMatchedFocusVerified(
        appEl: AXUIElement,
        axWindow: AXUIElement,
        pid: pid_t,
        targetWindowId: UInt32?
    ) -> Bool {
        if let targetWindowId {
            switch frontmostWindowVerification(pid: pid, targetWindowId: targetWindowId) {
            case .exactMatch:
                return true
            case .wrongWindow, .wrongApplication:
                return false
            case .windowIdUnavailable:
                break
            }
        }

        return isTargetWindowFocused(
            appEl: appEl,
            axWindow: axWindow,
            pid: pid,
            requireFrontmost: true,
            targetWindowId: targetWindowId
        )
    }

    private static func isFrontmostTargetWindowVerified(
        pid: pid_t,
        targetWindowId: UInt32,
        allowPidOnlyFallbackWhenWindowIdUnavailable: Bool
    ) -> Bool {
        switch frontmostWindowVerification(pid: pid, targetWindowId: targetWindowId) {
        case .exactMatch:
            return true
        case .windowIdUnavailable:
            return allowPidOnlyFallbackWhenWindowIdUnavailable
        case .wrongWindow, .wrongApplication:
            return false
        }
    }

    private static func frontmostWindowVerification(
        pid: pid_t,
        targetWindowId: UInt32
    ) -> FrontmostWindowVerification {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return .wrongApplication
        }
        guard let frontmostWindowId = frontmostWindowIdForFrontmostApp() else {
            return .windowIdUnavailable
        }
        return frontmostWindowId == targetWindowId ? .exactMatch : .wrongWindow
    }

    private static func logFocusFailure(
        pid: pid_t,
        bundleId: String,
        targetWindowId: UInt32?,
        reason: FocusFailureReason
    ) {
        let windowDescription = targetWindowId.map(String.init) ?? "nil"
        Log.ax.notice(
            "Focus policy exited without verification pid=\(pid, privacy: .public) bundle=\(bundleId, privacy: .public) window=\(windowDescription, privacy: .public) reason=\(reason.rawValue, privacy: .public)"
        )
    }

    private static func applyAXFocus(appEl: AXUIElement, axWindow: AXUIElement) {
        AXUIElementSetAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, axWindow)
        AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(axWindow, kAXFocusedAttribute as CFString, true as CFTypeRef)
        AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
    }

    private static func focusApplicationAX(_ appEl: AXUIElement) {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, appEl)
    }

    #if DEBUG
    static func debugInstallFocusWindowRoutingHooks(_ hooks: FocusWindowRoutingHooks) {
        debugFocusWindowRoutingHooks = hooks
    }

    static func debugResetFocusWindowRoutingHooks() {
        debugFocusWindowRoutingHooks = nil
    }
    #endif

    @discardableResult
    private static func activateFrontWindowOnly(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activate() ?? false
    }

    private static func isTargetWindowFocused(
        appEl: AXUIElement,
        axWindow: AXUIElement,
        pid: pid_t,
        requireFrontmost: Bool = true,
        targetWindowId: UInt32? = nil
    ) -> Bool {
        if requireFrontmost,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            return false
        }

        if let targetWindowId {
            switch frontmostWindowVerification(pid: pid, targetWindowId: targetWindowId) {
            case .exactMatch:
                return true
            case .wrongWindow, .wrongApplication:
                return false
            case .windowIdUnavailable:
                break
            }
        }

        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused,
              let focusedWindow = axElement(from: focused as CFTypeRef) else {
            return false
        }

        if CFEqual(focusedWindow, axWindow) {
            return true
        }

        if let targetPos = getAXPosition(axWindow),
           let targetSize = getAXSize(axWindow),
           let focusedPos = getAXPosition(focusedWindow),
           let focusedSize = getAXSize(focusedWindow) {
            let targetRect = CGRect(origin: targetPos, size: targetSize)
            let focusedRect = CGRect(origin: focusedPos, size: focusedSize)
            let centerDx = abs(targetRect.midX - focusedRect.midX)
            let centerDy = abs(targetRect.midY - focusedRect.midY)
            let widthDelta = abs(targetRect.width - focusedRect.width)
            let heightDelta = abs(targetRect.height - focusedRect.height)
            if centerDx <= 1.0, centerDy <= 1.0, widthDelta <= 1.0, heightDelta <= 1.0 {
                return true
            }
        }

        return false
    }

    static func parseWindowNumber(_ rawValue: Any?) -> UInt32? {
        WindowNumber.parse(rawValue)
    }

    private static func windowMutationCandidates(
        from windowList: [WindowServerRow],
        excludingPid excludedPid: pid_t? = nil
    ) -> [WindowMutationCandidate] {
        WindowServerSurface.surfaces(from: windowList).filter { surface in
            surface.layer == 0 && surface.pid != excludedPid
        }
    }

    nonisolated static func isMutableWindowSurfaceCandidate(
        _ candidate: WindowMutationCandidate,
        among candidates: [WindowMutationCandidate]
    ) -> Bool {
        !isContainedAuxiliarySurface(candidate, among: candidates)
    }

    nonisolated static func isContainedAuxiliarySurface(
        _ candidate: WindowMutationCandidate,
        among candidates: [WindowMutationCandidate]
    ) -> Bool {
        let candidateArea = candidate.frame.area
        guard candidateArea > 0 else { return true }

        for sibling in candidates {
            guard sibling.pid == candidate.pid,
                  sibling.windowId != candidate.windowId else { continue }

            let siblingArea = sibling.frame.area
            guard siblingArea > candidateArea else { continue }

            let overlapArea = candidate.frame.intersection(sibling.frame).area
            let containmentRatio = overlapArea / candidateArea
            let areaRatio = candidateArea / siblingArea
            if containmentRatio >= containedAuxiliaryOverlapThreshold,
               areaRatio <= containedAuxiliaryMaxAreaRatio {
                return true
            }
            if containmentRatio >= protrudingAuxiliaryOverlapThreshold,
               areaRatio <= protrudingAuxiliaryMaxAreaRatio {
                return true
            }
        }

        return false
    }

    nonisolated private static func getAXString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    nonisolated private static func getAXBool(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    /// The WindowServer ID behind an Accessibility window, when macOS reports it.
    nonisolated static func axWindowId(_ window: AXUIElement) -> UInt32? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// Finds the Accessibility window for a bar item. The exact window ID decides
    /// when macOS reports it: two windows with the same title, such as two screen
    /// shares or two tabs of one site, used to resolve to whichever had the closer
    /// geometry. Title and geometry remain the fallback.
    nonisolated static func matchAXWindow(
        in axWindows: CFArray,
        targetWindowId: UInt32,
        targetBounds: CGRect,
        targetTitle: String,
        requireMinimized: Bool? = nil,
        windowIdOf: (AXUIElement) -> UInt32? = { axWindowId($0) }
    ) -> AXUIElement? {
        if targetWindowId != 0 {
            for i in 0..<CFArrayGetCount(axWindows) {
                guard let axWin = axElement(at: i, in: axWindows), windowIdOf(axWin) == targetWindowId else { continue }
                if let requireMinimized,
                   (getAXBool(axWin, attribute: kAXMinimizedAttribute as CFString) ?? false) != requireMinimized {
                    break
                }
                return axWin
            }
        }

        struct Candidate {
            let window: AXUIElement
            let score: Double
        }

        var titleCandidates: [Candidate] = []
        var geometryCandidates: [Candidate] = []
        var relaxedGeometryCandidates: [Candidate] = []
        titleCandidates.reserveCapacity(4)
        geometryCandidates.reserveCapacity(4)
        relaxedGeometryCandidates.reserveCapacity(4)

        for i in 0..<CFArrayGetCount(axWindows) {
            guard let axWin = axElement(at: i, in: axWindows) else { continue }

            if let requireMinimized {
                let minimized = getAXBool(axWin, attribute: kAXMinimizedAttribute as CFString) ?? false
                if minimized != requireMinimized {
                    continue
                }
            }

            let axPos = getAXPosition(axWin)
            let axSize = getAXSize(axWin)
            let dx = axPos.map { abs($0.x - targetBounds.origin.x) } ?? 10_000
            let dy = axPos.map { abs($0.y - targetBounds.origin.y) } ?? 10_000
            let dw = axSize.map { abs($0.width - targetBounds.width) } ?? 10_000
            let dh = axSize.map { abs($0.height - targetBounds.height) } ?? 10_000
            let score = Double(dx + dy + (dw * 0.06) + (dh * 0.06))

            if !targetTitle.isEmpty,
               let axTitle = getAXString(axWin, attribute: kAXTitleAttribute as CFString),
               axTitle == targetTitle {
                if let axPos, let axSize {
                    let axRect = CGRect(origin: axPos, size: axSize)
                    guard isPlausibleAXSurfaceMatch(targetBounds: targetBounds, axBounds: axRect) || requireMinimized == true else {
                        continue
                    }
                }
                titleCandidates.append(Candidate(window: axWin, score: score))
                continue
            }

            if dx <= 8, dy <= 8 {
                geometryCandidates.append(Candidate(window: axWin, score: score))
            }

            if let axPos, let axSize {
                let axRect = CGRect(origin: axPos, size: axSize)
                let overlap = axRect.intersection(targetBounds)
                let overlapArea = max(0, overlap.width * overlap.height)
                let minArea = max(1.0, min(axRect.width * axRect.height, targetBounds.width * targetBounds.height))
                let overlapRatio = overlapArea / minArea

                let centerDx = abs(axRect.midX - targetBounds.midX)
                let centerDy = abs(axRect.midY - targetBounds.midY)
                let relaxedScore = Double((1.0 - overlapRatio) * 300.0 + centerDx + centerDy + (dw * 0.03) + (dh * 0.03))

                if overlapRatio >= 0.70,
                   isPlausibleAXSurfaceMatch(targetBounds: targetBounds, axBounds: axRect) {
                    relaxedGeometryCandidates.append(Candidate(window: axWin, score: relaxedScore))
                } else if centerDx <= 60, centerDy <= 90, dw <= 220, dh <= 220 {
                    relaxedGeometryCandidates.append(Candidate(window: axWin, score: relaxedScore + 120.0))
                }
            }
        }

        if let bestTitleMatch = titleCandidates.min(by: { $0.score < $1.score }) {
            return bestTitleMatch.window
        }
        if let bestGeometryMatch = geometryCandidates.min(by: { $0.score < $1.score }) {
            return bestGeometryMatch.window
        }
        if let relaxedGeometryMatch = relaxedGeometryCandidates.min(by: { $0.score < $1.score }) {
            return relaxedGeometryMatch.window
        }
        return nil
    }

    nonisolated static func isPlausibleAXSurfaceMatch(targetBounds: CGRect, axBounds: CGRect) -> Bool {
        let targetArea = targetBounds.area
        let axArea = axBounds.area
        guard targetArea > 0, axArea > 0 else { return false }

        let minArea = min(targetArea, axArea)
        let maxArea = max(targetArea, axArea)
        let areaRatio = minArea / maxArea
        let overlapRatio = targetBounds.intersection(axBounds).area / max(1.0, minArea)
        if areaRatio >= axSurfaceMatchMinAreaRatio, overlapRatio >= 0.55 {
            return true
        }

        let centerDx = abs(axBounds.midX - targetBounds.midX)
        let centerDy = abs(axBounds.midY - targetBounds.midY)
        let widthDelta = abs(axBounds.width - targetBounds.width)
        let heightDelta = abs(axBounds.height - targetBounds.height)
        return centerDx <= 60 && centerDy <= 90 && widthDelta <= 220 && heightDelta <= 220
    }

    nonisolated private static func copyAXWindows(_ app: AXUIElement) -> CFArray? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        return cfArray(from: value)
    }

    private static func copyAXWindows(
        for pid: pid_t,
        appElement: AXUIElement,
        cache: inout [pid_t: CFArray]
    ) -> CFArray? {
        if let cached = cache[pid] {
            return cached
        }
        guard let windows = copyAXWindows(appElement) else { return nil }
        cache[pid] = windows
        return windows
    }

    nonisolated private static func getAXPosition(_ element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value)
        guard let val = axValue(from: value) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(val, .cgPoint, &point) else { return nil }
        return point
    }

    nonisolated private static func getAXSize(_ element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value)
        guard let val = axValue(from: value) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(val, .cgSize, &size) else { return nil }
        return size
    }

    nonisolated private static func cfArray(from value: AnyObject?) -> CFArray? {
        guard let value,
              CFGetTypeID(value as CFTypeRef) == CFArrayGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: CFArray.self)
    }

    nonisolated private static func axElement(from value: CFTypeRef?) -> AXUIElement? {
        guard let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func axElement(at index: CFIndex, in array: CFArray) -> AXUIElement? {
        guard index >= 0, index < CFArrayGetCount(array),
              let raw = CFArrayGetValueAtIndex(array, index) else {
            return nil
        }
        let element = unsafeBitCast(raw, to: AXUIElement.self)
        guard CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        return element
    }

    nonisolated private static func axValue(from value: CFTypeRef?) -> AXValue? {
        guard let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXValue.self)
    }

    #if DEBUG
    static func debugIsAXElementValue(_ value: CFTypeRef) -> Bool {
        axElement(from: value) != nil
    }

    static func debugIsAXValue(_ value: CFTypeRef) -> Bool {
        axValue(from: value) != nil
    }
    #endif

    @discardableResult
    private static func setAXPosition(_ element: AXUIElement, point: CGPoint) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    private static func setAXSize(_ element: AXUIElement, size: CGSize) -> Bool {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    /// Areas that displays covered before a change and no display covers now.
    nonisolated static func vacatedDisplayAreas(before: [CGDirectDisplayID: CGRect],
                                                after: [CGDirectDisplayID: CGRect]) -> [CGRect] {
        let now = Set(after.values.map { [$0.minX, $0.minY, $0.width, $0.height] })
        return before.values.filter { !now.contains([$0.minX, $0.minY, $0.width, $0.height]) }
    }

    static func currentDisplayBoundsById() -> [CGDirectDisplayID: CGRect] { activeDisplayBoundsById() }

    private static func activeDisplayBoundsById() -> [CGDirectDisplayID: CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return [:]
        }

        var displayIds = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displayIds, &count) == .success else {
            return [:]
        }

        var result: [CGDirectDisplayID: CGRect] = [:]
        result.reserveCapacity(Int(count))
        for did in displayIds.prefix(Int(count)) {
            result[did] = CGDisplayBounds(did)
        }
        return result
    }

    #if DEBUG
    deinit {
        Log.ax.debug("AccessibilityService deinit")
    }
    #endif
}

extension AccessibilityService {
    struct TerminalTab: @unchecked Sendable {
        // AX references are immutable handles. Fetch and press happen serially for each menu.
        let pid: pid_t
        let window: AXUIElement
        let button: AXUIElement
        let title: String
        let selected: Bool
    }

    nonisolated static func terminalTabs(windowId: UInt32, bundle: String) -> [TerminalTab] {
        guard AXIsProcessTrusted(),
              let (pid, bounds, windowTitle) = findCGWindow(windowId: windowId),
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundle else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        guard let windows = copyAXWindows(app) else { return [] }
        var matches: [AXUIElement] = []
        for index in 0..<CFArrayGetCount(windows) {
            guard let window = axElement(at: index, in: windows),
                  let point = getAXPosition(window), let size = getAXSize(window),
                  abs(point.x - bounds.minX) <= 2, abs(point.y - bounds.minY) <= 2,
                  abs(size.width - bounds.width) <= 2, abs(size.height - bounds.height) <= 2 else { continue }
            matches.append(window)
        }
        if matches.count > 1 && !windowTitle.isEmpty {
            matches = matches.filter { getAXString($0, attribute: kAXTitleAttribute as CFString) == windowTitle }
        }
        guard matches.count == 1, let window = matches.first else { return [] }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success,
                  let array = cfArray(from: raw) else { return [] }
            return (0..<CFArrayGetCount(array)).compactMap { axElement(at: $0, in: array) }
        }
        guard let group = children(window).first(where: {
            getAXString($0, attribute: kAXRoleAttribute as CFString) == kAXTabGroupRole
        }) else { return [] }
        return children(group).compactMap { element in
            guard getAXString(element, attribute: kAXRoleAttribute as CFString) == kAXRadioButtonRole else { return nil }
            let title = getAXString(element, attribute: kAXTitleAttribute as CFString)
                ?? getAXString(element, attribute: kAXDescriptionAttribute as CFString) ?? ""
            return TerminalTab(pid: pid, window: window, button: element, title: title,
                               selected: getAXBool(element, attribute: kAXValueAttribute as CFString) == true)
        }
    }

    nonisolated static func selectTerminalTab(_ tab: TerminalTab) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: tab.pid),
              AXUIElementPerformAction(tab.window, kAXRaiseAction as CFString) == .success,
              AXUIElementPerformAction(tab.button, kAXPressAction as CFString) == .success else { return false }
        return app.activate()
    }
}

private extension CGRect {
    var area: CGFloat {
        max(0, width) * max(0, height)
    }
}

// MARK: - Window commands

extension AccessibilityService {
    /// The focused window of the frontmost app, unless that app is LiquidBar itself.
    static func focusedWindowForCommand() -> (element: AXUIElement, pid: pid_t)? {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        let pid = app.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        // A hung app must not stall the main thread for the 6 s default.
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let window = axElement(from: value) else {
            return nil
        }
        // A returned element keeps the 6 s default timeout. Bound it like the app.
        AXUIElementSetMessagingTimeout(window, 0.5)
        return (window, pid)
    }

    /// Frames of an app's windows, or nil when they cannot be read. Safe off the main
    /// thread. Bounded: a short timeout per call and at most 16 windows.
    struct AXWindowFrames: Sendable {
        var visible: [CGRect] = []
        var minimized: [CGRect] = []
    }

    nonisolated static func windowFrames(pid: pid_t) -> AXWindowFrames? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], windows.count <= 16 else { return nil }
        var frames = AXWindowFrames()
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.05)
            // Minimized windows may be off screen, or still on screen during the genie.
            var minimizedValue: CFTypeRef?
            let minimized = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedValue) == .success
                && (minimizedValue as? Bool) == true
            var position: CFTypeRef?, size: CFTypeRef?
            var point = CGPoint.zero, extent = CGSize.zero
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
                  AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
            if minimized {
                frames.minimized.append(CGRect(origin: point, size: extent))
            } else {
                frames.visible.append(CGRect(origin: point, size: extent))
            }
        }
        return frames
    }

    /// The app's window with this WindowServer ID. Tries the focused window first, which is
    /// the dragged window in nearly every title-bar move. Falls back to the frame only for
    /// windows that do not report an ID, so a lookalike in the same place is never picked.
    static func windowElement(pid: pid_t, windowId: UInt32, matching frame: CGRect) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        func matches(_ element: AXUIElement) -> Bool {
            AXUIElementSetMessagingTimeout(element, 0.25)
            if let id = axWindowId(element) { return id == windowId }
            return axFrame(of: element).map { framesAreClose($0, frame, tolerance: 6) } ?? false
        }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
           let focused = axElement(from: value), matches(focused) {
            return focused
        }
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first(where: matches)
    }

    static func axFrame(of element: AXUIElement) -> CGRect? {
        guard let position = getAXPosition(element), let size = getAXSize(element) else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Writes `frame` as size → position → size with the app's `AXEnhancedUserInterface`
    /// turned off, as Rectangle, AeroSpace and yabai do: with it on, some apps animate or
    /// drop frame writes. Returns the frame read back afterwards. An app that refuses to
    /// get as small as asked is moved so it stays inside `area`.
    @discardableResult
    static func setAXFrameForCommand(_ element: AXUIElement, pid: pid_t, frame: CGRect,
                                     within area: CGRect? = nil) -> CGRect? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        // Undo history and the zone editor keep elements; never let one block for 6 s.
        AXUIElementSetMessagingTimeout(element, 0.5)
        let enhancedKey = "AXEnhancedUserInterface" as CFString
        var enhancedValue: CFTypeRef?
        let enhancedWasOn = AXUIElementCopyAttributeValue(appElement, enhancedKey, &enhancedValue) == .success
            && (enhancedValue as? Bool) == true
        if enhancedWasOn {
            AXUIElementSetAttributeValue(appElement, enhancedKey, kCFBooleanFalse)
        }
        applyFrameSizePositionSize(
            frame,
            setSize: { setAXSize(element, size: $0) },
            setPosition: { setAXPosition(element, point: $0) }
        )
        var achieved = axFrame(of: element)
        if let area, let result = achieved,
           let origin = WindowCommandGeometry.originKeepingOversized(result, target: frame, inside: area),
           setAXPosition(element, point: origin) {
            achieved = axFrame(of: element)
        }
        if enhancedWasOn {
            AXUIElementSetAttributeValue(appElement, enhancedKey, kCFBooleanTrue)
        }
        return achieved
    }

    /// A display's visible frame (menu bar and Dock excluded) in global top-left
    /// coordinates, for displays where LiquidBar has no panel.
    static func visibleBoundsForCommand(displayId: CGDirectDisplayID) -> CGRect? {
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: { $0.displayId == displayId }) else {
            return nil
        }
        let visible = screen.visibleFrame
        return CGRect(
            x: visible.minX,
            y: primary.frame.maxY - visible.maxY,
            width: visible.width,
            height: visible.height
        )
    }
}

// MARK: - Display change hygiene

extension AccessibilityService {
    /// A WindowServer frame whose size differs from the app's own Accessibility size by
    /// more than this is mid-animation (minimize, Exposé, Show Desktop, a resize still
    /// settling). Spaceman uses the same 2 pt rule.
    nonisolated static let transientFrameSizeTolerance: CGFloat = 2

    nonisolated static func isTransientFrame(windowServerSize: CGSize, accessibilitySize: CGSize) -> Bool {
        abs(windowServerSize.width - accessibilitySize.width) > transientFrameSizeTolerance
            || abs(windowServerSize.height - accessibilitySize.height) > transientFrameSizeTolerance
    }

    /// Windows in `snapshots` whose captured frame is mid-animation. Windows that cannot be
    /// matched over Accessibility are not reported.
    ///
    /// Asks every app, so it belongs on a background thread.
    nonisolated static func transientWindowIds(in snapshots: [RestorableWindowSnapshot]) -> Set<UInt32> {
        var axWindowsByPID: [pid_t: CFArray?] = [:]
        var result = Set<UInt32>()
        for snapshot in snapshots {
            if axWindowsByPID[snapshot.pid] == nil {
                let appElement = AXUIElementCreateApplication(snapshot.pid)
                AXUIElementSetMessagingTimeout(appElement, 0.4)
                axWindowsByPID[snapshot.pid] = .some(copyAXWindows(appElement))
            }
            guard let axWindows = axWindowsByPID[snapshot.pid] ?? nil,
                  let axWindow = matchAXWindow(
                      in: axWindows,
                      targetWindowId: snapshot.windowId,
                      targetBounds: snapshot.frame,
                      targetTitle: snapshot.title
                  ),
                  let axSize = getAXSize(axWindow) else {
                continue
            }
            if isTransientFrame(windowServerSize: snapshot.frame.size, accessibilitySize: axSize) {
                result.insert(snapshot.windowId)
            }
        }
        return result
    }

    /// Where to move a window whose centre is on no display, or nil when it is reachable.
    /// It goes to the nearest display, inside that display's placement area (above the bar)
    /// when one is given, keeping its size where it fits and its position clamped.
    /// With `vacated`, only a window whose centre lies where a removed display used to
    /// be counts as stranded. Window managers park hidden windows past a screen edge on
    /// purpose, and those must stay where they are.
    nonisolated static func strandedRescueFrame(
        for frame: CGRect,
        displayBounds: [CGDirectDisplayID: CGRect],
        placementBounds: [CGDirectDisplayID: CGRect],
        vacated: [CGRect]? = nil
    ) -> CGRect? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        // A window that still shows on a live display, even by a sliver, is reachable.
        // Window managers park hidden windows that way, just past an edge.
        guard !displayBounds.isEmpty,
              !displayBounds.values.contains(where: { $0.contains(center) }),
              vacated == nil || !displayBounds.values.contains(where: { $0.intersects(frame) }),
              vacated.map({ $0.contains { $0.contains(center) } }) ?? true else {
            return nil
        }
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - center.x, 0, center.x - rect.maxX)
            let dy = max(rect.minY - center.y, 0, center.y - rect.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        guard let nearest = displayBounds.min(by: {
            let lhs = distance($0.value), rhs = distance($1.value)
            return lhs != rhs ? lhs < rhs : $0.key < $1.key
        }) else { return nil }
        let area = placementBounds[nearest.key].flatMap { nearest.value.contains($0) ? $0 : nil } ?? nearest.value
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        let x = min(max(frame.minX, area.minX), area.maxX - width)
        let y = min(max(frame.minY, area.minY), area.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height).integral
    }

    /// Moves windows left with their centre on no display (for example on a display that
    /// was unplugged or rearranged) back onto the nearest display. Returns how many moved.
    @discardableResult
    static func rescueStrandedWindows(placementBoundsByDisplayId: [CGDirectDisplayID: CGRect],
                                      vacated: [CGRect]) -> Int {
        guard AXIsProcessTrusted(), !MouseTracker.isUserDragActive, !vacated.isEmpty else { return 0 }
        guard let windowList = WindowServerSurface.rows([.optionOnScreenOnly, .excludeDesktopElements]) else { return 0 }
        let displayBounds = activeDisplayBoundsById()
        let candidates = windowMutationCandidates(
            from: windowList,
            excludingPid: ProcessInfo.processInfo.processIdentifier
        )
        var axWindowsByPID: [pid_t: CFArray] = [:]
        var moved = 0
        for candidate in candidates {
            guard isMutableWindowSurfaceCandidate(candidate, among: candidates),
                  candidate.frame.width >= 80, candidate.frame.height >= 80,
                  let target = strandedRescueFrame(
                      for: candidate.frame,
                      displayBounds: displayBounds,
                      placementBounds: placementBoundsByDisplayId,
                      vacated: vacated
                  ) else { continue }
            let appElement = AXUIElementCreateApplication(candidate.pid)
            AXUIElementSetMessagingTimeout(appElement, 0.3)
            guard let axWindows = copyAXWindows(for: candidate.pid, appElement: appElement, cache: &axWindowsByPID),
                  let axWindow = matchAXWindow(
                      in: axWindows,
                      targetWindowId: candidate.windowId,
                      targetBounds: candidate.frame,
                      targetTitle: candidate.title
                  ) else { continue }
            let write = applyFrameSizePositionSize(
                target,
                setSize: { setAXSize(axWindow, size: $0) },
                setPosition: { setAXPosition(axWindow, point: $0) }
            )
            if write.moved || write.resized {
                moved += 1
                Log.ax.info("Rescued stranded window id=\(candidate.windowId) pid=\(candidate.pid) to x=\(target.minX) y=\(target.minY)")
            }
        }
        return moved
    }
}

extension AccessibilityService {
    // Hit-test geometry and roles only. A custom play button can be a sibling
    // of the video instead of its descendant. Bound work independently of page size.
    //
    // Chromium never says "video" on macOS, only a plain group, often under many
    // full-size overlays. There, a group that fills the screen counts while the browser
    // keeps the display awake, which browsers do for a playing video on any site.
    // A confirmed video stays confirmed while paused. Nil means the app did not answer in time.
    nonisolated static func confirmsVideo(_ probe: FullscreenProbe, wasConfirmed: Bool) -> Bool? {
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(probe.pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.08
        let frame = probe.frame
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute,
                    kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var remaining = 14
        func ready(_ element: AXUIElement) -> Bool {
            let time = deadline - ProcessInfo.processInfo.systemUptime
            guard time > 0.001, remaining > 0 else { return false }
            AXUIElementSetMessagingTimeout(element, Float(min(time, 0.04)))
            return true
        }
        func read(_ element: AXUIElement) -> (role: String, parent: AXUIElement?, rect: CGRect?)? {
            guard ready(element) else { return nil }
            remaining -= 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
                  let values, let fields = values as? [Any], fields.count == 5,
                  let role = fields[0] as? String else { return nil }
            var origin = CGPoint.zero, size = CGSize.zero
            var rect: CGRect?
            if let pos = axValue(from: fields[3] as AnyObject), let dim = axValue(from: fields[4] as AnyObject),
               AXValueGetValue(pos, .cgPoint, &origin), AXValueGetValue(dim, .cgSize, &size) {
                rect = CGRect(origin: origin, size: size)
            }
            return (fields[1] as? String == "AXVideo" ? "AXVideo" : role, axElement(at: 2, in: values), rect)
        }
        var checkedGroup = false
        var answered = false
        var fillsScreen = false
        for point in [CGPoint(x: frame.midX, y: frame.midY),
                      CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.32)] {
            var hit: AXUIElement?
            guard ready(app), AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
                  var element = hit else { break }
            var top: CGRect?
            for step in 0..<7 {
                guard let node = read(element) else { break }
                answered = true
                if step == 0, node.role == "AXGroup" { top = node.rect }
                if step <= 1, let top, FullscreenProbe.isPresentedVideo(top, container: step == 0 ? nil : node.rect, in: frame) {
                    fillsScreen = true
                }
                if node.role == "AXVideo", let video = node.rect {
                    if FullscreenProbe.fillsPlayer(video, in: frame) { return true }
                    guard let parent = node.parent, let group = read(parent), group.role == "AXGroup" else { return false }
                    return FullscreenProbe.isPresentedVideo(video, container: group.rect, in: frame)
                }
                if node.role == "AXWindow" || node.role == "AXWebArea" { break }
                if !checkedGroup, node.role == "AXGroup", let rect = node.rect,
                   FullscreenProbe.fillsPlayer(rect, in: frame), ready(element) {
                    checkedGroup = true
                    var children: CFArray?
                    if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 5, &children) == .success,
                       let children {
                        for index in 0..<CFArrayGetCount(children) {
                            guard let child = axElement(at: index, in: children), let item = read(child),
                                  item.role == "AXVideo", let video = item.rect else { continue }
                            if FullscreenProbe.isPresentedVideo(video, container: rect, in: frame) { return true }
                        }
                    }
                }
                guard let parent = node.parent else { break }
                element = parent
            }
        }
        guard answered else { return nil }
        guard fillsScreen else { return false }
        let playing = wasConfirmed || DisplayAwake.isRequested(by: probe.pid)
        Log.ax.info("Full-screen group in display-size window, playing=\(playing)")
        return playing
    }

    /// Asks about this exact window: another full-screen window of the same app can be on a
    /// different display. Nil means the app did not answer. Run off the event loop.
    nonisolated static func confirmsFullscreen(_ probe: FullscreenProbe) -> Bool? {
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(probe.pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        func flag(_ window: AXUIElement) -> Bool? {
            AXUIElementSetMessagingTimeout(window, 0.12)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value)
            return status == .cannotComplete ? nil : value as? Bool ?? false
        }
        var list: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list)
        if status == .cannotComplete { return nil }
        if let window = (list as? [AXUIElement])?.first(where: { axWindowId($0) == probe.window }) { return flag(window) }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let window = axElement(from: focused), let origin = getAXPosition(window), let size = getAXSize(window),
              framesAreClose(CGRect(origin: origin, size: size), probe.frame, tolerance: 3) else { return nil }
        return flag(window)
    }
}
