// PanelManager.swift — Panel lifecycle per display + per-panel display links
//
// Creates one LiquidBarPanel per screen (based on multiMonitorMode config).
// Each panel gets its own CADisplayLink for short-lived native animations.
// Display links pause after each non-animated snapshot frame and stay active only
// while native drag springs are moving.

import AppKit
import QuartzCore

struct ViewSyncSnapshot: Equatable {
    let itemSignature: Int
    let itemBackgroundSignature: Int
    let systemIndicatorVisualSignature: Int
    let focus: FocusInfo
    let sidebarExpanded: Bool
    let config: Config
    let panelWidth: CGFloat
    let panelHeight: CGFloat
}

enum PanelReconcileResult: Equatable {
    case unchanged
    case updatedGeometry
    case rebuilt
}

@MainActor
final class PanelManager {
    private var panels: [CGDirectDisplayID: LiquidBarPanel] = [:]
    private var displayLinks: [CGDirectDisplayID: CADisplayLink] = [:]
    private var occlusionObservers: [CGDirectDisplayID: NSObjectProtocol] = [:]
    private weak var renderer: NativeBarRenderer?
    private var lastConfig: Config?
    private var lastSystemIndicatorVisuals: [String: SystemIndicatorVisual] = [:]
    private var spaceSuppressedDisplayIds: Set<CGDirectDisplayID> = []
    let fullscreenProbes = FullscreenProbeCache()
    let videoProbes = FullscreenProbeCache(video: true)
    private(set) var coveredFullscreenDisplayIds: Set<CGDirectDisplayID> = []
    private(set) var nativeFullscreenDisplays: Set<CGDirectDisplayID> = []
    private(set) var provenFullscreenWindows: Set<UInt32> = []
    private(set) var fullscreenSuppressedDisplayIds: Set<CGDirectDisplayID> = []
    private(set) var appFullscreenDisplayIds: Set<CGDirectDisplayID> = []
    private(set) var mediaFullscreenDisplayIds: Set<CGDirectDisplayID> = []
    private var lastViewSyncSnapshotByDisplay: [CGDirectDisplayID: ViewSyncSnapshot] = [:]

    private var suppressedDisplayIds: Set<CGDirectDisplayID> {
        spaceSuppressedDisplayIds.union(fullscreenSuppressedDisplayIds)
    }

    init() {}

    deinit {
        #if DEBUG
        print("[DEINIT] PanelManager")
        #endif
    }

    // MARK: - Create Panels

    func createPanels(config: Config, renderer: NativeBarRenderer) {
        self.renderer = renderer
        for entry in targetScreenEntries(config: config) {
            createPanel(for: entry.screen, displayId: entry.displayId, config: config)
        }
    }

    private func createPanel(for screen: NSScreen, displayId: CGDirectDisplayID, config: Config) {
        guard screen.frame.width > 1, screen.frame.height > 1 else {
            Log.ui.error("Screen frame invalid at panel create: \(screen.frame.debugDescription, privacy: .public)")
            return
        }

        let initialPresentation: SidebarPresentation = {
            guard config.sidebarModeEnabled, config.taskbarPosition.isVertical else { return .compact }
            switch config.sidebarStateDefault {
            case .expanded:
                return .expanded
            case .compactIcons:
                return .compact
            case .hiddenPeek:
                return .hidden
            }
        }()

        barScaleByDisplay[displayId] = Self.barScale(for: screen, displayId: displayId, config: config)
        let config = displayConfig(config, displayId: displayId)
        let panelThickness = Self.panelThickness(for: config, sidebarPresentation: initialPresentation)

        let panel = LiquidBarPanel(
            screen: screen,
            displayId: displayId,
            barHeight: panelThickness,
            position: config.taskbarPosition,
            barStyle: config.barStyle,
            theme: config.theme,
            glassStyle: config.glassStyle,
            showInFullscreen: config.showBarInFullscreen
        )

        panels[displayId] = panel
        if suppressedDisplayIds.contains(displayId) {
            panel.setSpaceSuppressed(true)
        }

        renderer?.registerPanel(
            displayId: displayId,
            barWidth: Float(panel.barView.bounds.width),
            barHeight: Float(panel.barView.bounds.height),
            scale: Float(screen.backingScaleFactor)
        )

        // Create display link for this panel
        let displayLink = panel.barView.displayLink(
            target: DisplayLinkTarget(panelManager: self, displayId: displayId),
            selector: #selector(DisplayLinkTarget.renderFrame(_:))
        )
        displayLink.isPaused = true
        displayLink.add(to: .main, forMode: .common)
        displayLinks[displayId] = displayLink

        // Observe occlusion state changes to recover after space transitions.
        // Three-finger swipe composites the window as a snapshot; relayout the
        // retained taskbar layers when the panel becomes visible again.
        let occObs = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                if panel.occlusionState.contains(.visible) {
                    self.handleOcclusionRecovery(panel: panel, displayId: displayId)
                } else {
                    // Space transitions can snapshot the panel while retained layers are
                    // being relaid out. Pause until visibility is restored.
                    self.pauseDisplayLink(for: displayId)
                }
            }
        }
        occlusionObservers[displayId] = occObs
    }

    private func targetScreenEntries(config: Config) -> [(screen: NSScreen, displayId: CGDirectDisplayID)] {
        let screens = NSScreen.screens
        let targetScreens: [NSScreen]
        switch config.multiMonitorMode {
        case .allDisplays:
            targetScreens = screens
        case .mainOnly:
            if let main = NSScreen.main ?? screens.first {
                targetScreens = [main]
            } else {
                targetScreens = []
            }
        }

        var seen: Set<CGDirectDisplayID> = []
        var entries: [(screen: NSScreen, displayId: CGDirectDisplayID)] = []
        entries.reserveCapacity(targetScreens.count)

        for screen in targetScreens {
            let displayId: CGDirectDisplayID
            if let did = screen.displayId {
                displayId = did
            } else {
                // Defensive fallback: on some launch races NSScreenNumber can be temporarily nil.
                // Use main display id so we still create a visible bar instead of none.
                displayId = CGMainDisplayID()
                Log.ui.error("Screen had no display ID; falling back to CGMainDisplayID=\(displayId)")
            }
            guard seen.insert(displayId).inserted else { continue }
            entries.append((screen: screen, displayId: displayId))
        }

        return entries
    }

    nonisolated static func panelThickness(
        for config: Config,
        sidebarPresentation: SidebarPresentation = .compact
    ) -> CGFloat {
        if config.sidebarModeEnabled, config.taskbarPosition.isVertical {
            return SidebarRuntimeEvaluator.barThickness(for: sidebarPresentation, config: config)
        }
        return CGFloat(config.effectiveTaskbarHeight)
    }

    /// Bar scale per display, computed when its panel is created.
    private var barScaleByDisplay: [CGDirectDisplayID: CGFloat] = [:]

    func displayConfig(_ config: Config, displayId: CGDirectDisplayID) -> Config {
        config.scaledForDisplay(barScaleByDisplay[displayId] ?? 1)
    }

    /// Classic desktop density, about 93 points per inch (27" QHD, 24" 1080p).
    nonisolated static let referencePointsPerMillimeter: CGFloat = 3.66

    @MainActor static func barScale(for screen: NSScreen, displayId: CGDirectDisplayID, config: Config) -> CGFloat {
        barScale(name: screen.localizedName, pointsWide: screen.frame.width,
                 millimetersWide: CGDisplayScreenSize(displayId).width,
                 builtIn: CGDisplayIsBuiltin(displayId) != 0, config: config)
    }

    nonisolated static func barScale(name: String, pointsWide: CGFloat, millimetersWide: CGFloat,
                                     builtIn: Bool, config: Config) -> CGFloat {
        if let explicit = config.barScale(forDisplayNamed: name) {
            return min(2, max(0.75, CGFloat(explicit)))
        }
        // Laptops are viewed closer, so their denser panel already reads at the right size.
        // EDID sizes can be missing or nonsense (projectors, some TVs).
        guard config.autoScaleBarForDisplay, !builtIn, millimetersWide >= 200, pointsWide > 0 else { return 1 }
        let ratio = pointsWide / millimetersWide / referencePointsPerMillimeter
        return min(2, max(1, (ratio * 8).rounded() / 8))
    }

    // MARK: - Display Geometry Reconciliation

    @discardableResult
    func reconcilePanelsForCurrentScreens(config: Config, renderer: NativeBarRenderer) -> PanelReconcileResult {
        self.renderer = renderer
        let entries = targetScreenEntries(config: config)
        guard !entries.isEmpty else {
            guard !panels.isEmpty else { return .unchanged }
            destroyAllPanels()
            return .rebuilt
        }

        let targetDisplayIds = Set(entries.map(\.displayId))
        if targetDisplayIds != Set(panels.keys) {
            rebuildPanels(config: config, renderer: renderer, preserveSuppression: true)
            return .rebuilt
        }

        for entry in entries where barScaleByDisplay[entry.displayId]
            != Self.barScale(for: entry.screen, displayId: entry.displayId, config: config) {
            rebuildPanels(config: config, renderer: renderer, preserveSuppression: true)
            return .rebuilt
        }

        var didUpdateGeometry = false
        for entry in entries {
            guard let panel = panels[entry.displayId] else {
                rebuildPanels(config: config, renderer: renderer, preserveSuppression: true)
                return .rebuilt
            }

            let previousFrame = panel.frame
            let previousBackingScale = panel.backingScaleFactor
            panel.updatePosition(
                screen: entry.screen,
                barHeight: panel.barHeight,
                position: config.taskbarPosition,
                barStyle: config.barStyle,
                theme: config.theme
            )
            panel.refreshRetainedLayers()
            renderer.resizePanel(
                displayId: entry.displayId,
                barWidth: Float(panel.barView.bounds.width),
                barHeight: Float(panel.barView.bounds.height),
                scale: Float(entry.screen.backingScaleFactor)
            )
            renderer.forceRedraw(displayId: entry.displayId)
            resumeDisplayLink(for: entry.displayId)

            if panel.frame != previousFrame || panel.backingScaleFactor != previousBackingScale {
                didUpdateGeometry = true
            }
        }

        return didUpdateGeometry ? .updatedGeometry : .unchanged
    }

    // MARK: - Update Items

    /// The items one display shows. Click handling uses the same filter, so
    /// item indices always agree with the rendered bar.
    nonisolated static func items(_ allItems: [TaskbarItem], for displayId: CGDirectDisplayID,
                                  mode: WindowDisplayMode) -> [TaskbarItem] {
        // A window held by a pin is not listed a second time on the same bar.
        var held = Set<UInt32>(), heldGroups = Set<String>()
        for item in allItems where item.pin?.displayId == displayId {
            if case .window(let id, _, _, _, _, _, _, _) = item { held.insert(id.raw) }
            if case .appGroup(let bundle, _, _, _, _, _, _, _) = item { heldGroups.insert(bundle) }
        }
        let allItems = allItems.filter { item in
            if let pin = item.pin { return pin.displayId == displayId }
            switch item {
            case .window(let id, _, _, _, _, _, _, _): return !held.contains(id.raw)
            case .appGroup(let bundle, _, _, _, _, _, _, _): return !heldGroups.contains(bundle)
            default: return true
            }
        }
        switch mode {
        case .perDisplay:
            return allItems.filter { item in
                if let sid = item.screenId { return sid == displayId }
                return true
            }
        case .allWindows:
            // Always keep windows/groups. Filter display-owned items to the panel's display
            // so workspace badges differ per display without duplicating.
            return allItems.filter { item in
                if case .customText(let id, _, let sid) = item, id.hasPrefix("workspace.") { return sid == displayId }
                if case .pluginTile(_, _, _, _, _, let sid) = item { return sid == displayId }
                if case .launcher(let sid) = item { return sid == displayId }
                if case .tabGroup(_, _, _, _, _, _, _, let sid) = item { return sid == displayId }
                return true
            }
        }
    }

    nonisolated static func makeViewSyncSnapshot(
        items: [TaskbarItem],
        itemBackgroundColors: [Int: String] = [:],
        systemIndicatorVisuals: [String: SystemIndicatorVisual] = [:],
        config: Config,
        focus: FocusInfo,
        sidebarExpanded: Bool,
        panelWidth: CGFloat,
        panelHeight: CGFloat
    ) -> ViewSyncSnapshot {
        ViewSyncSnapshot(
            itemSignature: taskbarItemSignature(for: items),
            itemBackgroundSignature: itemBackgroundColorSignature(for: itemBackgroundColors),
            systemIndicatorVisualSignature: systemIndicatorVisualSignature(for: systemIndicatorVisuals),
            focus: focus,
            sidebarExpanded: sidebarExpanded,
            config: config.taskbarSurfaceRenderKey,
            panelWidth: panelWidth,
            panelHeight: panelHeight
        )
    }

    private nonisolated static func taskbarItemSignature(for items: [TaskbarItem]) -> Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        for item in items {
            switch item {
            case .window(let id, let bundleId, let title, let appName, let isHidden, let isMinimized, let screenId, let pin):
                hasher.combine(pin)
                hasher.combine(0)
                hasher.combine(id.raw)
                hasher.combine(bundleId)
                hasher.combine(title)
                hasher.combine(appName)
                hasher.combine(isHidden)
                hasher.combine(isMinimized)
                hasher.combine(screenId)
            case .appGroup(let bundleId, let appName, let windowCount, let windows, let isHidden, let isMinimized, let screenId, let pin):
                hasher.combine(pin)
                hasher.combine(1)
                hasher.combine(bundleId)
                hasher.combine(appName)
                hasher.combine(windowCount)
                hasher.combine(isHidden)
                hasher.combine(isMinimized)
                hasher.combine(screenId)
                for wid in windows {
                    hasher.combine(wid.raw)
                }
            case .windowOverflow(let windows, let screenId):
                hasher.combine(10)
                for wid in windows {
                    hasher.combine(wid.raw)
                }
                hasher.combine(screenId)
            case .pinnedApp(let bundleId, let screenId, let state):
                hasher.combine(state)
                hasher.combine(2)
                hasher.combine(bundleId)
                hasher.combine(screenId)
            case .launcher(let screenId):
                hasher.combine(3)
                hasher.combine(screenId)
            case .pluginTile(let id, let providerId, let title, let icon, let visualState, let screenId):
                hasher.combine(4)
                hasher.combine(id)
                hasher.combine(providerId)
                hasher.combine(title)
                hasher.combine(icon)
                hasher.combine(visualState.rawValue)
                hasher.combine(screenId)
            case .tabGroup(let id, let representativeBundleId, let name, let emoji, let windowCount, let isHidden, let isMinimized, let screenId):
                hasher.combine(5)
                hasher.combine(id)
                hasher.combine(representativeBundleId)
                hasher.combine(name)
                hasher.combine(emoji)
                hasher.combine(windowCount)
                hasher.combine(isHidden)
                hasher.combine(isMinimized)
                hasher.combine(screenId)
            case .customSpacer(let id, let width, let screenId):
                hasher.combine(6)
                hasher.combine(id)
                hasher.combine(width)
                hasher.combine(screenId)
            case .customText(let id, let text, let screenId):
                hasher.combine(7)
                hasher.combine(id)
                hasher.combine(text)
                hasher.combine(screenId)
            case .customLink(let id, let title, let url, let icon, let screenId):
                hasher.combine(8)
                hasher.combine(id)
                hasher.combine(title)
                hasher.combine(url)
                hasher.combine(icon)
                hasher.combine(screenId)
            case .customFolder(let id, let title, let path, let icon, let screenId):
                hasher.combine(9)
                hasher.combine(id)
                hasher.combine(title)
                hasher.combine(path)
                hasher.combine(icon)
                hasher.combine(screenId)
            }
        }
        return hasher.finalize()
    }

    private nonisolated static func itemBackgroundColorSignature(for colors: [Int: String]) -> Int {
        var hasher = Hasher()
        hasher.combine(colors.count)
        for (index, color) in colors.sorted(by: { $0.key < $1.key }) {
            hasher.combine(index)
            hasher.combine(color)
        }
        return hasher.finalize()
    }

    nonisolated static func systemIndicatorVisualSignature(for visuals: [String: SystemIndicatorVisual]) -> Int {
        var hasher = Hasher()
        hasher.combine(visuals.count)
        for (id, visual) in visuals.sorted(by: { $0.key < $1.key }) {
            hasher.combine(id)
            hasher.combine(visual.metric.rawValue)
            hasher.combine(visual.mode.rawValue)
            hasher.combine(visual.label)
            hasher.combine(visual.valueText)
            hasher.combine(visual.valuePercent)
            hasher.combine(visual.history.count)
            for value in visual.history {
                hasher.combine(value)
            }
            hasher.combine(visual.severity)
        }
        return hasher.finalize()
    }

    nonisolated static func shouldSynchronizeBarView(
        previous: ViewSyncSnapshot?,
        current: ViewSyncSnapshot,
        rendererResult: StaticUpdateResult
    ) -> Bool {
        switch rendererResult {
        case .rebuiltStaticState:
            return true
        case .reusedStaticState:
            return previous != current
        }
    }

    nonisolated static func shouldSuppressTaskbar(
        currentSpace: SpacesService.CurrentSpaceInfo?,
        showInFullscreen: Bool = false
    ) -> Bool {
        guard !showInFullscreen else { return false }
        guard let currentSpace else { return false }
        return currentSpace.type != SpacesService.CurrentSpaceInfo.desktopType
    }

    nonisolated static func taskbarSpaceTransition(
        currentSpaceInfoByDisplay: [CGDirectDisplayID: SpacesService.CurrentSpaceInfo],
        previousSuppressed: Set<CGDirectDisplayID>,
        showInFullscreen: Bool = false
    ) -> (suppressed: Set<CGDirectDisplayID>, restored: Set<CGDirectDisplayID>) {
        let suppressed = Set(
            currentSpaceInfoByDisplay.compactMap { displayId, info in
                shouldSuppressTaskbar(
                    currentSpace: info,
                    showInFullscreen: showInFullscreen
                ) ? displayId : nil
            }
        )
        return (suppressed, previousSuppressed.subtracting(suppressed))
    }

    nonisolated static func fullscreenCoveredDisplayIds(
        windows: [WindowInfo],
        displayBoundsById: [CGDirectDisplayID: CGRect]
    ) -> Set<CGDirectDisplayID> {
        var covered = Set<CGDirectDisplayID>()
        guard !windows.isEmpty, !displayBoundsById.isEmpty else { return covered }

        for window in windows where !window.isHidden && !window.isMinimized {
            guard !systemApps.contains(window.bundleId.raw) else { continue }
            for (displayId, displayBounds) in displayBoundsById {
                if shouldTreatAsFullscreenCover(window: window, displayBounds: displayBounds) {
                    covered.insert(displayId)
                }
            }
        }

        return covered
    }

    struct FullscreenCoverCandidate {
        let pid: pid_t
        let windowId: UInt32
        let ownerName: String
        let title: String
        let layer: Int
        let bounds: WindowBounds
        let alpha: Double
        let activationPolicyRawValue: Int
        var frame: CGRect { CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height) }

        init(
            pid: pid_t,
            windowId: UInt32 = 0,
            ownerName: String,
            title: String = "",
            layer: Int,
            bounds: WindowBounds,
            alpha: Double = 1.0,
            activationPolicyRawValue: Int = NSApplication.ActivationPolicy.regular.rawValue
        ) {
            self.pid = pid
            self.windowId = windowId
            self.ownerName = ownerName
            self.title = title
            self.layer = layer
            self.bounds = bounds
            self.alpha = alpha
            self.activationPolicyRawValue = activationPolicyRawValue
        }
    }

    struct FullscreenDisplayObservation: Equatable {
        let coveredDisplayIds: Set<CGDirectDisplayID>
        var mediaDisplayIds: Set<CGDirectDisplayID>
        var videoCandidates: [CGDirectDisplayID: FullscreenProbe] = [:]

        var appDisplayIds: Set<CGDirectDisplayID> {
            coveredDisplayIds.subtracting(mediaDisplayIds)
        }

        static let empty = FullscreenDisplayObservation(
            coveredDisplayIds: [],
            mediaDisplayIds: []
        )
    }

    nonisolated static let unresolvedActivationPolicyRawValue = -1

    nonisolated static func fullscreenCoveredDisplayIds(
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t
    ) -> Set<CGDirectDisplayID> {
        var covered = Set<CGDirectDisplayID>()
        guard !candidates.isEmpty, !displayBoundsById.isEmpty else { return covered }
        let candidatesByPid = Dictionary(grouping: candidates, by: \.pid)
        // Browser video fullscreen surfaces may use an elevated WindowServer
        // layer. Treat every opaque app surface with true display-sized geometry
        // consistently. Safari can instead expose fullscreen as a layer-0 content
        // window plus a transparent elevated strip for hidden menu-bar chrome.
        for candidate in candidates {
            guard isEligibleFullscreenCoverCandidate(
                candidate,
                currentProcessId: currentProcessId
            ) else { continue }

            for (displayId, displayBounds) in displayBoundsById {
                if shouldTreatAsFullscreenCover(
                    bounds: candidate.bounds,
                    displayBounds: displayBounds
                ) || shouldTreatAsFullscreenComposite(
                    primary: candidate,
                    companions: candidatesByPid[candidate.pid] ?? [],
                    displayBounds: displayBounds
                ) {
                    covered.insert(displayId)
                }
            }
        }

        return covered
    }

    // On a Space switch we can hide before WindowServer's inventory settles.
    // Unknown desktops wait for normal classification.
    //
    // `revealAtEdge` is for the edge-reveal policies, which hide the bar with its
    // alpha rather than suppressing it. Without it, a full-screen Space showed the
    // bar until the next window inventory (deferred during a swipe) and then faded
    // it out, and a quick switch back to a desktop left it hidden for as long.
    func updateNativeFullscreen(_ snapshot: [CGDirectDisplayID: DesktopLayout],
                                preview: Bool, revealAtEdge: Bool = false) -> Bool {
        let native = Set(snapshot.compactMap { $0.value.isNativeFullscreen ? $0.key : nil })
        guard native != nativeFullscreenDisplays else { return false }
        let entered = native.subtracting(nativeFullscreenDisplays)
        let left = nativeFullscreenDisplays.subtracting(native).filter { snapshot[$0]?.current != nil }
        if preview {
            fullscreenSuppressedDisplayIds.formUnion(entered)
            fullscreenSuppressedDisplayIds.subtract(left)
        }
        if revealAtEdge {
            appFullscreenDisplayIds.formUnion(entered)
            appFullscreenDisplayIds.subtract(left)
        }
        nativeFullscreenDisplays = native
        return true
    }

    nonisolated static func fullscreenDisplayObservation(
        windows: [WindowInfo],
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t,
        confirmedInsetDisplays: Set<CGDirectDisplayID> = [],
        protectBrowsers: Bool = false,
        mediaOnly: Bool = false
    ) -> FullscreenDisplayObservation {
        // Collect coverage and classification in the same traversal. A raw
        // candidate can be a video surface absent from the window inventory.
        var videoCandidates: [CGDirectDisplayID: FullscreenProbe] = [:]
        var covered = confirmedInsetDisplays
        var media = Set<CGDirectDisplayID>()
        var trackedFullscreenWindowsById: [UInt32: WindowInfo] = [:]
        for window in windows where
            !window.isHidden &&
            !window.isMinimized && !systemApps.contains(window.bundleId.raw) {
            for (displayId, displayBounds) in displayBoundsById where
                shouldTreatAsFullscreenCover(window: window, displayBounds: displayBounds) {
                covered.insert(displayId)
                trackedFullscreenWindowsById[window.id.raw] = window
                if isKnownMediaPlayerBundleId(window.bundleId.raw)
                    || (protectBrowsers && isKnownBrowserBundleId(window.bundleId.raw)) {
                    media.insert(displayId)
                }
            }
        }

        guard !candidates.isEmpty else {
            return FullscreenDisplayObservation(coveredDisplayIds: covered, mediaDisplayIds: media)
        }
        let candidatesByPid = Dictionary(grouping: candidates, by: \.pid)
        for candidate in candidates {
            guard isEligibleFullscreenCoverCandidate(
                candidate,
                currentProcessId: currentProcessId
            ) else { continue }

            for (displayId, displayBounds) in displayBoundsById {
                let isDirect = shouldTreatAsFullscreenCover(
                    bounds: candidate.bounds,
                    displayBounds: displayBounds
                )
                let isComposite = shouldTreatAsFullscreenComposite(
                    primary: candidate,
                    companions: candidatesByPid[candidate.pid] ?? [],
                    displayBounds: displayBounds
                )
                let isInset = confirmedInsetDisplays.contains(displayId) && FullscreenProbe.matches(candidate.frame, display: displayBounds)
                guard isDirect || isComposite || isInset else { continue }

                covered.insert(displayId)
                if media.contains(displayId) { continue }
                let trackedWindow = trackedFullscreenWindowsById[candidate.windowId]
                let isBrowserSurface = isKnownBrowserOwner(candidate.ownerName)
                    || trackedWindow.map { isKnownBrowserBundleId($0.bundleId.raw) } == true
                if mediaOnly {
                    // A browser can reuse its window for a video. Missing titles,
                    // tracking gaps and multiple browser windows prove nothing.
                    if isKnownMediaPlayerOwner(candidate.ownerName) ||
                        (isBrowserSurface && (candidate.layer > 0 || isComposite)) {
                        media.insert(displayId)
                    } else if videoCandidates[displayId] == nil,
                              // Below a browser's toolbar is a page, not a full-screen player.
                              !isInset || FullscreenProbe.matches(candidate.frame, display: displayBounds,
                                                                  strip: FullscreenProbe.cameraStrip) {
                        videoCandidates[displayId] = FullscreenProbe(
                            pid: candidate.pid, window: candidate.windowId, frame: candidate.frame)
                    }
                    continue
                }
                let ambiguousBrowserMedia = isDirect
                    && isBrowserSurface
                    && (
                        candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || hasSubstantialLayerZeroCompanion(
                                candidate,
                                companions: candidatesByPid[candidate.pid] ?? [],
                                displayBounds: displayBounds
                            )
                    )

                if isComposite || (protectBrowsers && isBrowserSurface) ||
                    candidate.layer != 0 ||
                    isKnownMediaPlayerOwner(candidate.ownerName) ||
                    (isDirect && trackedWindow == nil) ||
                    ambiguousBrowserMedia {
                    media.insert(displayId)
                }
            }
        }

        return FullscreenDisplayObservation(
            coveredDisplayIds: covered,
            mediaDisplayIds: media.intersection(covered),
            videoCandidates: videoCandidates.filter { !media.contains($0.key) }
        )
    }

    nonisolated static func fullscreenSuppressedDisplayIds(
        observation: FullscreenDisplayObservation,
        showBarInFullscreen: Bool,
        revealMedia: Bool = false
    ) -> Set<CGDirectDisplayID> {
        guard showBarInFullscreen else { return observation.coveredDisplayIds }
        return revealMedia ? [] : observation.mediaDisplayIds
    }

    nonisolated static func fullscreenSuppressionDiagnosticEvidence(
        windows: [WindowInfo],
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t
    ) -> [String] {
        var evidence: [String] = []
        for window in windows where !window.isHidden && !window.isMinimized {
            guard !systemApps.contains(window.bundleId.raw) else { continue }
            for (displayId, displayBounds) in displayBoundsById where
                shouldTreatAsFullscreenCover(window: window, displayBounds: displayBounds) {
                evidence.append(
                    "tracked:d=\(displayId),wid=\(window.id.raw),bundle=\(diagnosticToken(window.bundleId.raw)),bounds=\(diagnosticBounds(window.bounds))"
                )
            }
        }

        let candidatesByPid = Dictionary(grouping: candidates, by: \.pid)
        for candidate in candidates {
            guard isEligibleFullscreenCoverCandidate(
                candidate,
                currentProcessId: currentProcessId
            ) else { continue }

            for (displayId, displayBounds) in displayBoundsById {
                if shouldTreatAsFullscreenCover(bounds: candidate.bounds, displayBounds: displayBounds) {
                    evidence.append(
                        "raw_direct:d=\(displayId),pid=\(candidate.pid),wid=\(candidate.windowId),owner=\(diagnosticToken(candidate.ownerName)),layer=\(candidate.layer),policy=\(candidate.activationPolicyRawValue),alpha=\(diagnosticAlpha(candidate.alpha)),bounds=\(diagnosticBounds(candidate.bounds))"
                    )
                } else if shouldTreatAsFullscreenComposite(
                    primary: candidate,
                    companions: candidatesByPid[candidate.pid] ?? [],
                    displayBounds: displayBounds
                ) {
                    let companions = (candidatesByPid[candidate.pid] ?? [])
                        .filter { $0.layer != 0 && $0.alpha <= 0.01 }
                        .map {
                            "wid=\($0.windowId),layer=\($0.layer),alpha=\(diagnosticAlpha($0.alpha)),bounds=\(diagnosticBounds($0.bounds))"
                        }
                        .joined(separator: "+")
                    evidence.append(
                        "raw_composite:d=\(displayId),pid=\(candidate.pid),wid=\(candidate.windowId),owner=\(diagnosticToken(candidate.ownerName)),layer=\(candidate.layer),policy=\(candidate.activationPolicyRawValue),alpha=\(diagnosticAlpha(candidate.alpha)),bounds=\(diagnosticBounds(candidate.bounds)),companions={\(companions)}"
                    )
                }
            }
        }

        return evidence.sorted()
    }

    nonisolated static func ignoredElevatedOverlayDiagnosticEvidence(
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t
    ) -> [String] {
        let matches = ignoredElevatedOverlayMatches(
            candidates: candidates,
            displayBoundsById: displayBoundsById,
            currentProcessId: currentProcessId
        )

        return matches.keys.sorted().map { pid in
            let owners = Set(candidates.lazy.filter { $0.pid == pid }.map { diagnosticToken($0.ownerName) })
                .sorted()
                .joined(separator: "+")
            let displayIds = matches[pid]?.displayIds.sorted().map(String.init).joined(separator: ",") ?? ""
            let windowIds = matches[pid]?.windowIds.sorted().map(String.init).joined(separator: ",") ?? ""
            let policies = Set(candidates.lazy.filter { $0.pid == pid }.map(\.activationPolicyRawValue))
                .sorted()
                .map(String.init)
                .joined(separator: ",")
            return "pid=\(pid),owner=\(owners),policies=[\(policies)],displays=[\(displayIds)],windows=[\(windowIds)]"
        }
    }

    private typealias ElevatedOverlayMatch = (
        displayIds: Set<CGDirectDisplayID>,
        windowIds: Set<UInt32>
    )

    private nonisolated static func ignoredElevatedOverlayMatches(
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t
    ) -> [pid_t: ElevatedOverlayMatch] {
        var matchesByPid: [pid_t: ElevatedOverlayMatch] = [:]
        for candidate in candidates where
            candidate.pid != currentProcessId &&
            candidate.alpha > 0.01 &&
            isUnsupportedElevatedOverlayCandidate(candidate) &&
            !isSystemFullscreenCoverCandidate(candidate.ownerName) {
            // Diagnostics only: report inset overlays too. Hiding keeps the strict edge check.
            for (displayId, displayBounds) in displayBoundsById where
                shouldTreatAsFullscreenCover(bounds: candidate.bounds, displayBounds: displayBounds, edgeTolerance: 8) {
                var match = matchesByPid[candidate.pid] ?? (displayIds: [], windowIds: [])
                match.displayIds.insert(displayId)
                match.windowIds.insert(candidate.windowId)
                matchesByPid[candidate.pid] = match
            }
        }
        return matchesByPid
    }

    private nonisolated static func diagnosticToken(_ value: String) -> String {
        let sanitized = value.map { character -> Character in
            character.isLetter || character.isNumber || ".-_".contains(character) ? character : "_"
        }
        return String(sanitized.prefix(80))
    }

    private nonisolated static func diagnosticBounds(_ bounds: WindowBounds) -> String {
        "\(Int(bounds.x.rounded())),\(Int(bounds.y.rounded())),\(Int(bounds.width.rounded())),\(Int(bounds.height.rounded()))"
    }

    private nonisolated static func diagnosticAlpha(_ alpha: Double) -> String {
        String(format: "%.3f", alpha)
    }

    private nonisolated static func isEligibleFullscreenCoverCandidate(
        _ candidate: FullscreenCoverCandidate,
        currentProcessId: pid_t
    ) -> Bool {
        candidate.pid != currentProcessId &&
            candidate.alpha > 0.01 &&
            candidate.activationPolicyRawValue != NSApplication.ActivationPolicy.prohibited.rawValue &&
            !isUnsupportedElevatedOverlayCandidate(candidate) &&
            !isSystemFullscreenCoverCandidate(candidate.ownerName)
    }

    private nonisolated static func isUnsupportedElevatedOverlayCandidate(
        _ candidate: FullscreenCoverCandidate
    ) -> Bool {
        // Ordinary app fullscreen surfaces resolve as regular applications.
        // Accessory and unresolved processes can still own transient elevated
        // display overlays; their layer-0 windows remain eligible below.
        candidate.layer != 0 &&
            candidate.activationPolicyRawValue != NSApplication.ActivationPolicy.regular.rawValue
    }

    private nonisolated static func isSystemFullscreenCoverCandidate(_ ownerName: String) -> Bool {
        switch ownerName.lowercased() {
        case "dock",
             "loginwindow",
             "window server",
             "windowserver",
             "systemuiserver",
             "system ui server",
             "control center",
             "notification center":
            return true
        default:
            return false
        }
    }

    private nonisolated static func isKnownMediaPlayerBundleId(_ bundleId: String) -> Bool {
        switch bundleId.lowercased() {
        case "com.apple.quicktimeplayerx",
             "com.apple.tv",
             "com.colliderli.iina",
             "org.videolan.vlc":
            return true
        default:
            return false
        }
    }

    private nonisolated static func isKnownMediaPlayerOwner(_ ownerName: String) -> Bool {
        switch ownerName.lowercased() {
        case "quicktime player", "tv", "iina", "vlc":
            return true
        default:
            return false
        }
    }

    private nonisolated static func isKnownBrowserBundleId(_ bundleId: String) -> Bool {
        let value = bundleId.lowercased()
        return value == "com.apple.safari"
            || value.hasPrefix("com.google.chrome")
            || value == "org.mozilla.firefox"
            || value == "com.microsoft.edgemac"
            || value == "com.brave.browser"
            || value == "company.thebrowser.browser"
            || value == "com.operasoftware.opera"
            || value == "com.vivaldi.vivaldi"
            || value == "com.kagi.kagimac"
    }

    private nonisolated static func isKnownBrowserOwner(_ ownerName: String) -> Bool {
        let value = ownerName.lowercased()
        return value == "safari"
            || value.contains("chrome")
            || value.contains("firefox")
            || value.contains("microsoft edge")
            || value.contains("brave")
            || value == "arc"
            || value.contains("opera")
            || value.contains("vivaldi")
            || value.contains("orion")
    }

    private nonisolated static func hasSubstantialLayerZeroCompanion(
        _ candidate: FullscreenCoverCandidate,
        companions: [FullscreenCoverCandidate],
        displayBounds: CGRect
    ) -> Bool {
        let display = WindowBounds(
            x: displayBounds.origin.x,
            y: displayBounds.origin.y,
            width: displayBounds.width,
            height: displayBounds.height
        )
        let displayArea = max(1.0, display.width * display.height)

        return companions.contains { companion in
            companion.windowId != candidate.windowId
                && companion.layer == 0
                && companion.alpha > 0.01
                && companion.bounds.intersectionArea(with: display) / displayArea >= 0.25
        }
    }

    private nonisolated static func shouldTreatAsFullscreenComposite(
        primary: FullscreenCoverCandidate,
        companions: [FullscreenCoverCandidate],
        displayBounds: CGRect,
        coverageThreshold: Double = 0.985,
        dimensionTolerance: Double = 32.0
    ) -> Bool {
        guard primary.layer == 0,
              displayBounds.width > 1,
              displayBounds.height > 1 else {
            return false
        }

        let displayRect = displayBounds.standardized
        let displayArea = Double(displayRect.width * displayRect.height)
        let primaryRect = CGRect(
            x: primary.bounds.x,
            y: primary.bounds.y,
            width: primary.bounds.width,
            height: primary.bounds.height
        ).standardized
        let primaryIntersection = primaryRect.intersection(displayRect)
        guard !primaryIntersection.isNull,
              !primaryIntersection.isEmpty,
              Double(primaryIntersection.width * primaryIntersection.height) / displayArea >= 0.80,
              abs(primaryRect.minX - displayRect.minX) <= dimensionTolerance,
              abs(primaryRect.maxX - displayRect.maxX) <= dimensionTolerance,
              abs(primaryRect.maxY - displayRect.maxY) <= dimensionTolerance else {
            return false
        }

        for companion in companions where companion.layer != 0 && companion.alpha <= 0.01 {
            let companionRect = CGRect(
                x: companion.bounds.x,
                y: companion.bounds.y,
                width: companion.bounds.width,
                height: companion.bounds.height
            ).standardized
            // Safari's strip spans the display. A small fading message, such as Chrome's
            // "press esc" note, is not part of the video.
            guard abs(companionRect.width - displayRect.width) <= dimensionTolerance else { continue }
            let companionIntersection = companionRect.intersection(displayRect)
            guard !companionIntersection.isNull, !companionIntersection.isEmpty else { continue }

            let overlap = primaryIntersection.intersection(companionIntersection)
            let overlapArea = overlap.isNull || overlap.isEmpty
                ? 0.0
                : Double(overlap.width * overlap.height)
            let unionArea = Double(primaryIntersection.width * primaryIntersection.height) +
                Double(companionIntersection.width * companionIntersection.height) -
                overlapArea
            guard unionArea / displayArea >= coverageThreshold else { continue }

            let unionRect = primaryRect.union(companionRect)
            let unionBounds = WindowBounds(
                x: unionRect.origin.x,
                y: unionRect.origin.y,
                width: unionRect.width,
                height: unionRect.height
            )
            if shouldTreatAsFullscreenCover(
                bounds: unionBounds,
                displayBounds: displayBounds,
                coverageThreshold: coverageThreshold,
                dimensionTolerance: dimensionTolerance
            ) {
                return true
            }
        }

        return false
    }

    nonisolated static func shouldTreatAsFullscreenCover(
        window: WindowInfo,
        displayBounds: CGRect,
        coverageThreshold: Double = 0.985,
        dimensionTolerance: Double = 32.0
    ) -> Bool {
        shouldTreatAsFullscreenCover(
            bounds: window.bounds,
            displayBounds: displayBounds,
            coverageThreshold: coverageThreshold,
            dimensionTolerance: dimensionTolerance
        )
    }

    private nonisolated static func shouldTreatAsFullscreenCover(
        bounds: WindowBounds,
        displayBounds: CGRect,
        coverageThreshold: Double = 0.985,
        dimensionTolerance: Double = 32.0,
        edgeTolerance: Double = 3
    ) -> Bool {
        guard displayBounds.width > 1, displayBounds.height > 1 else { return false }
        let display = WindowBounds(
            x: displayBounds.origin.x,
            y: displayBounds.origin.y,
            width: displayBounds.width,
            height: displayBounds.height
        )
        let displayArea = max(1.0, display.width * display.height)
        let coverage = bounds.intersectionArea(with: display) / displayArea
        // Percentage alone would count a 25 pt menu bar as fullscreen on a 4K display.
        guard coverage >= coverageThreshold, bounds.y <= display.y + edgeTolerance,
              bounds.y + bounds.height >= display.y + display.height - edgeTolerance else { return false }

        return bounds.width >= display.width - dimensionTolerance &&
            bounds.height >= display.height - dimensionTolerance &&
            bounds.width <= display.width + dimensionTolerance &&
            bounds.height <= display.height + dimensionTolerance
    }

    @discardableResult
    func updateItems(
        _ allItems: [TaskbarItem],
        config: Config,
        iconCache: IconCache,
        renderer: NativeBarRenderer,
        focusByDisplay: [CGDirectDisplayID: FocusInfo] = [:],
        expandedSidebarDisplays: Set<CGDirectDisplayID> = [],
        systemIndicatorVisuals: [String: SystemIndicatorVisual] = [:],
        itemBackgroundColorsByDisplay: [CGDirectDisplayID: [Int: String]] = [:]
    ) -> [CGDirectDisplayID: [TaskbarItem]] {
        lastConfig = config
        lastSystemIndicatorVisuals = systemIndicatorVisuals
        var renderedItemsByDisplay: [CGDirectDisplayID: [TaskbarItem]] = [:]
        renderedItemsByDisplay.reserveCapacity(panels.count)
        // Each panel receives the same visuals during this synchronous update.
        // Share only text formatted in this pass, never a prior reading or language.
        var indicatorToolTips: [String: String]?
        for (displayId, panel) in panels {
            let sourceItems = Self.items(allItems, for: displayId, mode: config.windowDisplayMode)

            let config = displayConfig(config, displayId: displayId)
            let focus = focusByDisplay[displayId] ?? .none
            let sidebarExpanded = expandedSidebarDisplays.contains(displayId)
            let primaryLength = config.taskbarPosition.isVertical
                ? Float(panel.barView.bounds.height)
                : Float(panel.barView.bounds.width)
            let overflowPlan = renderer.overflowPlan(
                for: sourceItems,
                config: config,
                primaryLength: primaryLength,
                displayId: displayId,
                focus: focus,
                systemIndicatorVisuals: systemIndicatorVisuals
            )
            let items = overflowPlan.items
            renderedItemsByDisplay[displayId] = items

            let sourceBackgroundColors = itemBackgroundColorsByDisplay[displayId] ?? [:]
            var itemBackgroundColors: [Int: String] = [:]
            itemBackgroundColors.reserveCapacity(sourceBackgroundColors.count)
            for (plannedIndex, sourceIndex) in overflowPlan.sourceIndices.enumerated() {
                guard let sourceIndex, let color = sourceBackgroundColors[sourceIndex] else { continue }
                itemBackgroundColors[plannedIndex] = color
            }
            let rendererResult = renderer.updateItems(
                items,
                config: config,
                iconCache: iconCache,
                displayId: displayId,
                focus: focus,
                sidebarExpanded: sidebarExpanded,
                systemIndicatorVisuals: systemIndicatorVisuals,
                itemBackgroundColors: itemBackgroundColors
            )

            let snapshot = Self.makeViewSyncSnapshot(
                items: items,
                itemBackgroundColors: itemBackgroundColors,
                systemIndicatorVisuals: systemIndicatorVisuals,
                config: config,
                focus: focus,
                sidebarExpanded: sidebarExpanded,
                panelWidth: panel.barView.bounds.width,
                panelHeight: panel.barView.bounds.height
            )

            guard Self.shouldSynchronizeBarView(
                previous: lastViewSyncSnapshotByDisplay[displayId],
                current: snapshot,
                rendererResult: rendererResult
            ) else {
                resumeDisplayLink(for: displayId)
                continue
            }

            if let nativeSnapshot = renderer.snapshot(displayId: displayId) {
                panel.barView.applySnapshot(
                    nativeSnapshot,
                    fontSize: CGFloat(config.fontSize),
                    barHeight: min(panel.barView.bounds.width, panel.barView.bounds.height),
                    systemIndicatorVisuals: systemIndicatorVisuals,
                    sharedIndicatorToolTips: indicatorToolTips
                )
                if panels.count > 1, !systemIndicatorVisuals.isEmpty {
                    indicatorToolTips = panel.barView.systemIndicatorToolTipTextByMetricId
                }
                renderer.markLayerSynced(displayId: displayId)
            }
            lastViewSyncSnapshotByDisplay[displayId] = snapshot

            // Resume only long enough to tick transient native animations.
            resumeDisplayLink(for: displayId)
        }
        return renderedItemsByDisplay
    }

    // MARK: - Occlusion Recovery

    /// Recover a panel after it becomes visible again (e.g., space switch back).
    /// Refreshes retained layers. CABackdropLayer reconnects automatically when
    /// the window becomes visible — no glass rebuild needed.
    private func handleOcclusionRecovery(panel: LiquidBarPanel, displayId: CGDirectDisplayID) {
        if let config = lastConfig,
           let screen = currentScreen(for: displayId) ?? panel.screen {
            panel.updatePosition(
                screen: screen,
                barHeight: panel.barHeight,
                position: config.taskbarPosition,
                barStyle: config.barStyle,
                theme: config.theme
            )
            renderer?.resizePanel(
                displayId: displayId,
                barWidth: Float(panel.barView.bounds.width),
                barHeight: Float(panel.barView.bounds.height),
                scale: Float(screen.backingScaleFactor)
            )
        }
        panel.refreshRetainedLayers()
        renderer?.forceRedraw(displayId: displayId)
        resumeDisplayLink(for: displayId)
    }

    func reconcileTaskbarSpaceState(
        currentSpaceInfoByDisplay: [CGDirectDisplayID: SpacesService.CurrentSpaceInfo],
        config: Config,
        renderer: NativeBarRenderer
    ) {
        let previousSuppressed = spaceSuppressedDisplayIds
        let transition = Self.taskbarSpaceTransition(
            currentSpaceInfoByDisplay: currentSpaceInfoByDisplay,
            previousSuppressed: spaceSuppressedDisplayIds,
            showInFullscreen: config.showBarInFullscreen
        )
        spaceSuppressedDisplayIds = transition.suppressed
        applyTaskbarSuppression(config: config, renderer: renderer)
        guard previousSuppressed != spaceSuppressedDisplayIds else { return }

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "panel_visibility_transition",
            minIntervalSeconds: 0
        ) {
            let types = currentSpaceInfoByDisplay
                .map { "\($0.key):\($0.value.type)" }
                .sorted()
                .joined(separator: ",")
            return "source=space previous=\(Self.diagnosticDisplayIds(previousSuppressed)) current=\(Self.diagnosticDisplayIds(self.spaceSuppressedDisplayIds)) types=[\(types)] \(self.visibilityDiagnosticSummary())"
        }
    }

    nonisolated static func insetCandidates(
        _ candidates: [FullscreenCoverCandidate], displays: [CGDirectDisplayID: CGRect], currentProcessId: pid_t
    ) -> [CGDirectDisplayID: FullscreenProbe] {
        var result: [CGDirectDisplayID: FullscreenProbe] = [:]
        for candidate in candidates where isEligibleFullscreenCoverCandidate(candidate, currentProcessId: currentProcessId) {
            for (id, display) in displays where result[id] == nil && FullscreenProbe.matches(candidate.frame, display: display) {
                result[id] = FullscreenProbe(pid: candidate.pid, window: candidate.windowId, frame: candidate.frame)
            }
        }
        return result
    }

    @discardableResult
    func reconcileFullscreenWindowSuppression(
        windows: [WindowInfo],
        windowServerSnapshot: [WindowServerRow]? = nil,
        config: Config,
        renderer: NativeBarRenderer
    ) -> FullscreenDisplayObservation {
        let displayBoundsById = Self.activeDisplayBoundsById()
        let rawCandidates = Self.rawFullscreenCoverCandidates(
            displayBoundsById: displayBoundsById,
            windowListSnapshot: windowServerSnapshot
        )
        if PerformanceMonitor.shared.isDevDiagnosticsEnabled {
            let ignoredOverlayEvidence = Self.ignoredElevatedOverlayDiagnosticEvidence(
                candidates: rawCandidates,
                displayBoundsById: displayBoundsById,
                currentProcessId: getpid()
            )
            if !ignoredOverlayEvidence.isEmpty {
                PerformanceMonitor.shared.recordDiagnosticSnapshot(
                    "fullscreen_overlay_ignored",
                    minIntervalSeconds: 2.0
                ) {
                    "evidence=[\(ignoredOverlayEvidence.joined(separator: ";"))]"
                }
            }
        }
        let inset = Self.insetCandidates(rawCandidates, displays: displayBoundsById, currentProcessId: getpid())
        // A stale Spaces preference must never hide a normal desktop on its own.
        let native = nativeFullscreenDisplays.intersection(inset.keys)
        var confirmed = fullscreenProbes.update(inset.filter { !native.contains($0.key) })
        provenFullscreenWindows = Set(confirmed.compactMap { inset[$0]?.window })
        if !rawCandidates.isEmpty, let windowServerSnapshot {
            let surfaces = WindowServerSurface.surfaces(from: windowServerSnapshot)
            let menuBarIsTelling = FullscreenGeometry.menuBarIsTelling
            confirmed.formUnion(FullscreenGeometry.confirmed(
                surfaces, displays: displayBoundsById.filter { inset[$0.key] != nil },
                // The menu bar can be missing for a moment. That must never hide the bar.
                trustsMenuBar: config.mediaOnlyFullscreen && menuBarIsTelling))
            provenFullscreenWindows.formUnion(FullscreenGeometry.provenPages(
                surfaces, displays: displayBoundsById, trustsMenuBar: menuBarIsTelling))
        }
        var observation = Self.fullscreenDisplayObservation(
            windows: windows,
            candidates: rawCandidates,
            displayBoundsById: displayBoundsById,
            currentProcessId: getpid(),
            confirmedInsetDisplays: native.union(confirmed),
            protectBrowsers: config.showBarInFullscreen && !config.revealBarOverFullscreenMedia && !config.mediaOnlyFullscreen,
            mediaOnly: config.mediaOnlyFullscreen
        )
        observation.mediaDisplayIds.formUnion(videoProbes.update(observation.videoCandidates))
        coveredFullscreenDisplayIds = observation.coveredDisplayIds
        // Only edge-reveal displays need pointer tracking and alpha changes.
        // A native full-screen Space counts even before its window is listed, so
        // an inventory taken mid-transition does not bring the bar back.
        appFullscreenDisplayIds = config.mediaOnlyFullscreen ? [] :
            (config.revealBarOverFullscreenMedia && config.showBarInFullscreen
                ? observation.coveredDisplayIds : observation.appDisplayIds)
                .union(config.showBarInFullscreen
                    ? nativeFullscreenDisplays.subtracting(observation.mediaDisplayIds) : [])
        mediaFullscreenDisplayIds = observation.mediaDisplayIds

        let targetSuppressedDisplays = Self.fullscreenSuppressedDisplayIds(
            observation: observation,
            showBarInFullscreen: config.showBarInFullscreen,
            revealMedia: config.revealBarOverFullscreenMedia
        )
        guard targetSuppressedDisplays != fullscreenSuppressedDisplayIds else {
            for id in targetSuppressedDisplays where panels[id]?.isVisible == true {
                panels[id]?.setSpaceSuppressed(true)
                pauseDisplayLink(for: id)
            }
            return observation
        }
        let previousSuppressed = fullscreenSuppressedDisplayIds
        fullscreenSuppressedDisplayIds = targetSuppressedDisplays
        Log.ui.notice("Fullscreen hidden displays=\(Self.diagnosticDisplayIds(targetSuppressedDisplays), privacy: .public) native=\(Self.diagnosticDisplayIds(native), privacy: .public) AX=\(Self.diagnosticDisplayIds(confirmed), privacy: .public)")
        applyTaskbarSuppression(config: config, renderer: renderer)

        PerformanceMonitor.shared.recordDiagnosticSnapshot(
            "panel_visibility_transition",
            minIntervalSeconds: 0
        ) {
            let trackedCoveredDisplays = Self.fullscreenCoveredDisplayIds(
                windows: windows,
                displayBoundsById: displayBoundsById
            )
            let rawCoveredDisplays = observation.coveredDisplayIds.subtracting(trackedCoveredDisplays)
            let evidence = Self.fullscreenSuppressionDiagnosticEvidence(
                windows: windows,
                candidates: rawCandidates,
                displayBoundsById: displayBoundsById,
                currentProcessId: getpid()
            ).joined(separator: ";")
            return "source=fullscreen previous=\(Self.diagnosticDisplayIds(previousSuppressed)) current=\(Self.diagnosticDisplayIds(self.fullscreenSuppressedDisplayIds)) tracked=\(Self.diagnosticDisplayIds(trackedCoveredDisplays)) raw=\(Self.diagnosticDisplayIds(rawCoveredDisplays)) app=\(Self.diagnosticDisplayIds(observation.appDisplayIds)) media=\(Self.diagnosticDisplayIds(observation.mediaDisplayIds)) show_in_fullscreen=\(config.showBarInFullscreen ? 1 : 0) evidence=[\(evidence)] \(self.visibilityDiagnosticSummary())"
        }

        return observation
    }

    private func applyTaskbarSuppression(config: Config, renderer: NativeBarRenderer) {
        for (displayId, panel) in panels {
            if suppressedDisplayIds.contains(displayId) {
                panel.setSpaceSuppressed(true)
                pauseDisplayLink(for: displayId)
                continue
            }

            guard panel.isSpaceSuppressed else { continue }
            guard let screen = currentScreen(for: displayId) ?? panel.screen else {
                panel.setSpaceSuppressed(false)
                resumeDisplayLink(for: displayId)
                continue
            }

            panel.updatePosition(
                screen: screen,
                barHeight: panel.barHeight,
                position: config.taskbarPosition,
                barStyle: config.barStyle,
                theme: config.theme
            )
            panel.refreshRetainedLayers()
            renderer.resizePanel(
                displayId: displayId,
                barWidth: Float(panel.barView.bounds.width),
                barHeight: Float(panel.barView.bounds.height),
                scale: Float(screen.backingScaleFactor)
            )
            panel.setSpaceSuppressed(false)
            panel.refreshGlass()
            renderer.forceRedraw(displayId: displayId)
            resumeDisplayLink(for: displayId)
        }
    }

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
        for displayId in displayIds.prefix(Int(count)) {
            result[displayId] = CGDisplayBounds(displayId)
        }
        return result
    }

    private func currentScreen(for displayId: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first(where: { $0.displayId == displayId })
    }

    private static func rawFullscreenCoverCandidates(
        displayBoundsById: [CGDirectDisplayID: CGRect],
        windowListSnapshot: [WindowServerRow]?
    ) -> [FullscreenCoverCandidate] {
        let windowList: [WindowServerRow]
        if let windowListSnapshot {
            windowList = windowListSnapshot
        } else {
            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            windowList = WindowServerSurface.rows(options) ?? []
        }
        var candidates: [FullscreenCoverCandidate] = []
        candidates.reserveCapacity(windowList.count)

        for dict in windowList {
            guard let surface = WindowServerSurface(dict) else { continue }
            candidates.append(Self.fullscreenCoverCandidate(
                from: dict,
                surface: surface,
                activationPolicyRawValue: unresolvedActivationPolicyRawValue
            ))
        }

        let policyRelevantPids = fullscreenGeometryCandidatePids(
            candidates: candidates,
            displayBoundsById: displayBoundsById,
            currentProcessId: getpid()
        )
        // Only a process passing the geometry check can contribute coverage.
        // Keep all of its surfaces, including transparent browser companions.
        guard !policyRelevantPids.isEmpty else { return [] }

        let activationPolicyByPid = Dictionary(uniqueKeysWithValues: policyRelevantPids.compactMap { pid in
            NSRunningApplication(processIdentifier: pid).map { (pid, $0.activationPolicy.rawValue) }
        })
        return candidates.compactMap { candidate in
            guard policyRelevantPids.contains(candidate.pid) else { return nil }
            guard let activationPolicyRawValue = activationPolicyByPid[candidate.pid] else {
                return candidate
            }
            return FullscreenCoverCandidate(
                pid: candidate.pid,
                windowId: candidate.windowId,
                ownerName: candidate.ownerName,
                title: candidate.title,
                layer: candidate.layer,
                bounds: candidate.bounds,
                alpha: candidate.alpha,
                activationPolicyRawValue: activationPolicyRawValue
            )
        }
    }

    nonisolated static func fullscreenGeometryCandidatePids(
        candidates: [FullscreenCoverCandidate],
        displayBoundsById: [CGDirectDisplayID: CGRect],
        currentProcessId: pid_t
    ) -> Set<pid_t> {
        guard !candidates.isEmpty, !displayBoundsById.isEmpty else { return [] }
        let candidatesByPid = Dictionary(grouping: candidates, by: \.pid)
        var pids = Set<pid_t>()

        for candidate in candidates where
            candidate.pid != currentProcessId &&
            candidate.alpha > 0.01 &&
            !pids.contains(candidate.pid) &&
            !isSystemFullscreenCoverCandidate(candidate.ownerName) {
            for displayBounds in displayBoundsById.values where
                FullscreenProbe.matches(candidate.frame, display: displayBounds) ||
                shouldTreatAsFullscreenCover(bounds: candidate.bounds, displayBounds: displayBounds) ||
                shouldTreatAsFullscreenComposite(
                    primary: candidate,
                    companions: candidatesByPid[candidate.pid] ?? [],
                    displayBounds: displayBounds
                ) {
                pids.insert(candidate.pid)
                break
            }
        }

        return pids
    }

    private static func fullscreenCoverCandidate(
        from dict: WindowServerRow,
        surface: WindowServerSurface,
        activationPolicyRawValue: Int
    ) -> FullscreenCoverCandidate {
        return FullscreenCoverCandidate(
            pid: surface.pid,
            windowId: surface.windowId,
            ownerName: surface.ownerName,
            title: surface.title,
            layer: surface.layer,
            bounds: surface.bounds,
            alpha: (dict.object(forKey: kCGWindowAlpha) as? NSNumber)?.doubleValue ?? 1.0,
            activationPolicyRawValue: activationPolicyRawValue
        )
    }

    func visibilityDiagnosticSummary() -> String {
        let panelStates = panels.keys.sorted().compactMap { displayId -> String? in
            guard let panel = panels[displayId] else { return nil }
            let frame = panel.frame
            let frameText = "\(Int(frame.origin.x.rounded())),\(Int(frame.origin.y.rounded())),\(Int(frame.width.rounded())),\(Int(frame.height.rounded()))"
            let alpha = String(format: "%.3f", Double(panel.alphaValue))
            return "d=\(displayId),visible=\(panel.isVisible ? 1 : 0),suppressed=\(panel.isSpaceSuppressed ? 1 : 0),occluded=\(panel.occlusionState.contains(.visible) ? 0 : 1),alpha=\(alpha),frame=\(frameText)"
        }
        return "space=\(Self.diagnosticDisplayIds(spaceSuppressedDisplayIds)) fullscreen=\(Self.diagnosticDisplayIds(fullscreenSuppressedDisplayIds)) app_fullscreen=\(Self.diagnosticDisplayIds(appFullscreenDisplayIds)) media_fullscreen=\(Self.diagnosticDisplayIds(mediaFullscreenDisplayIds)) panels=[\(panelStates.joined(separator: ";"))]"
    }

    private nonisolated static func diagnosticDisplayIds(_ displayIds: Set<CGDirectDisplayID>) -> String {
        "[\(displayIds.sorted().map(String.init).joined(separator: ","))]"
    }

    // MARK: - Display Link Management

    func resumeDisplayLink(for displayId: CGDirectDisplayID) {
        guard panels[displayId]?.isSpaceSuppressed != true else { return }
        displayLinks[displayId]?.isPaused = false
    }

    func resumeAllDisplayLinks() {
        for displayId in displayLinks.keys {
            resumeDisplayLink(for: displayId)
        }
    }

    func pauseDisplayLink(for displayId: CGDirectDisplayID) {
        displayLinks[displayId]?.isPaused = true
    }

    func pauseAllDisplayLinks() {
        for (_, link) in displayLinks {
            link.isPaused = true
        }
    }

    // MARK: - Display Link Callback

    func renderFrame(displayId: CGDirectDisplayID) {
        guard let panel = panels[displayId],
              let renderer = renderer else {
            pauseDisplayLink(for: displayId)
            return
        }
        let callbackStart = CACurrentMediaTime()

        // Do not tick native animations while the panel is occluded.
        guard panel.occlusionState.contains(.visible) else {
            pauseDisplayLink(for: displayId)
            return
        }

        // Tick drag springs before applying the retained snapshot.
        let dragAnimating = renderer.tickAndRebuildDragBuffers(displayId: displayId)

        let renderStart = CACurrentMediaTime()
        // Apply only when the snapshot changed since the last apply. updateItems has
        // usually applied it already; re-applying an identical snapshot still rebuilds
        // decoration layers and rewrites labels, which WindowServer has to recomposite.
        let rendererChanged = renderer.takeNeedsLayerSync(displayId: displayId)
        let needsApply = rendererChanged || dragAnimating || panel.barView.needsSnapshotReapply
        if needsApply,
           let snapshot = renderer.snapshot(displayId: displayId),
           let cfg = lastConfig {
            panel.barView.applySnapshot(
                snapshot,
                fontSize: CGFloat(displayConfig(cfg, displayId: displayId).fontSize),
                barHeight: min(panel.barView.bounds.width, panel.barView.bounds.height),
                systemIndicatorVisuals: lastSystemIndicatorVisuals
            )
        }
        let callbackEnd = CACurrentMediaTime()
        PerformanceMonitor.shared.recordFrame(
            displayId: displayId,
            callbackDurationMs: (callbackEnd - callbackStart) * 1000.0,
            renderDurationMs: (callbackEnd - renderStart) * 1000.0
        )

        if !dragAnimating {
            pauseDisplayLink(for: displayId)
        }
    }

    // MARK: - Panel Access

    func panel(for displayId: CGDirectDisplayID) -> LiquidBarPanel? {
        panels[displayId]
    }

    @discardableResult
    func applySidebarPresentation(
        for displayId: CGDirectDisplayID,
        presentation: SidebarPresentation,
        config: Config
    ) -> Bool {
        guard config.taskbarPosition.isVertical,
              config.sidebarModeEnabled,
              let panel = panels[displayId],
              let renderer else {
            return false
        }
        guard let screen = currentScreen(for: displayId) ?? panel.screen else {
            return false
        }

        let targetThickness = SidebarRuntimeEvaluator.barThickness(
            for: presentation, config: displayConfig(config, displayId: displayId))
        let needsGeometryUpdate = abs(panel.barHeight - targetThickness) > 0.5
            || panel.position != config.taskbarPosition
            || panel.barStyle != config.barStyle
            || panel.theme != config.theme

        guard needsGeometryUpdate else { return false }

        panel.updatePosition(
            screen: screen,
            barHeight: targetThickness,
            position: config.taskbarPosition,
            barStyle: config.barStyle,
            theme: config.theme
        )
        panel.refreshRetainedLayers()
        renderer.resizePanel(
            displayId: displayId,
            barWidth: Float(panel.barView.bounds.width),
            barHeight: Float(panel.barView.bounds.height),
            scale: Float(screen.backingScaleFactor)
        )
        resumeDisplayLink(for: displayId)
        return true
    }

    var allPanels: [LiquidBarPanel] {
        Array(panels.values)
    }

    var allDisplayIds: [CGDirectDisplayID] {
        Array(panels.keys)
    }

    // MARK: - Rebuild

    func rebuildPanels(config: Config, renderer: NativeBarRenderer, preserveSuppression: Bool = false) {
        destroyAllPanels(preserveSuppression: preserveSuppression)
        createPanels(config: config, renderer: renderer)
    }

    // MARK: - Cleanup

    func destroyAllPanels(preserveSuppression: Bool = false) {
        // Invalidate all display links
        for (_, link) in displayLinks {
            link.invalidate()
        }
        displayLinks.removeAll()
        lastViewSyncSnapshotByDisplay.removeAll()
        if !preserveSuppression {
            spaceSuppressedDisplayIds.removeAll(keepingCapacity: true)
            coveredFullscreenDisplayIds.removeAll(keepingCapacity: true)
            fullscreenSuppressedDisplayIds.removeAll(keepingCapacity: true)
            appFullscreenDisplayIds.removeAll(keepingCapacity: true)
            mediaFullscreenDisplayIds.removeAll(keepingCapacity: true)
        }

        // Remove occlusion observers
        for (_, obs) in occlusionObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        occlusionObservers.removeAll()

        // Cleanup and unregister panels
        for (displayId, panel) in panels {
            renderer?.unregisterPanel(displayId: displayId)
            panel.cleanup()
        }
        panels.removeAll()
    }
}

// MARK: - Display Link Target

/// Helper class to receive display link callbacks without retain cycles.
/// The display link retains its target, so we use a weak reference back to PanelManager.
@MainActor
private class DisplayLinkTarget: NSObject {
    weak var panelManager: PanelManager?
    let displayId: CGDirectDisplayID

    init(panelManager: PanelManager, displayId: CGDirectDisplayID) {
        self.panelManager = panelManager
        self.displayId = displayId
    }

    @objc func renderFrame(_ displayLink: CADisplayLink) {
        autoreleasepool {
            panelManager?.renderFrame(displayId: displayId)
        }
    }
}

// MARK: - NSScreen Extension

extension NSScreen {
    var displayId: CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let screenNumber = deviceDescription[key] as? NSNumber {
            return CGDirectDisplayID(screenNumber.uint32Value)
        }
        if let v = deviceDescription[key] as? Int {
            return CGDirectDisplayID(UInt32(clamping: v))
        }
        if let v = deviceDescription[key] as? Int32 {
            return CGDirectDisplayID(UInt32(bitPattern: v))
        }
        if let v = deviceDescription[key] as? UInt32 {
            return CGDirectDisplayID(v)
        }
        return nil
    }
}
