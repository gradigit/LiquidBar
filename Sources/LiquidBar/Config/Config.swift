import Foundation

// MARK: - Enums

enum Position: String, Codable, Sendable, CaseIterable {
    case top
    case bottom
    case left
    case right

    var isHorizontal: Bool {
        switch self {
        case .top, .bottom:
            return true
        case .left, .right:
            return false
        }
    }

    var isVertical: Bool { !isHorizontal }

    var isTop: Bool { self == .top }
    var isBottom: Bool { self == .bottom }
    var isLeft: Bool { self == .left }
    var isRight: Bool { self == .right }
}

enum ItemSizing: String, Codable, Sendable, CaseIterable {
    case uniform
    case auto
}

enum Theme: String, Codable, Sendable, CaseIterable {
    case light
    case dark
    case system
}

enum AppLanguage: String, Codable, Sendable, CaseIterable {
    case system
    case english = "en"
    case korean = "ko"

    var localeIdentifier: String? {
        switch self {
        case .system:
            return nil
        case .english:
            return "en"
        case .korean:
            return "ko"
        }
    }
}

enum MultiMonitorMode: String, Codable, Sendable, CaseIterable {
    case allDisplays = "all_displays"
    case mainOnly = "main_only"
}

enum WindowDisplayMode: String, Codable, Sendable, CaseIterable {
    case perDisplay = "per_display"
    case allWindows = "all_windows"
}

enum SidebarDefaultState: String, Codable, Sendable, CaseIterable {
    case expanded
    case compactIcons = "compact_icons"
    case hiddenPeek = "hidden_peek"
}

enum SidebarExpandTrigger: String, Codable, Sendable, CaseIterable {
    case click
    case hover
    case hybrid
}

enum AnimationProfile: String, Codable, Sendable, CaseIterable {
    case balancedSpring = "balanced_spring"
    case snappyMinimal = "snappy_minimal"
    case richExpressive = "rich_expressive"
}

enum HiddenWindowMode: String, Codable, Sendable, CaseIterable {
    case inPlace = "in_place"
    case collapsedRight = "collapsed_right"
}

enum BarStyle: String, Codable, Sendable, CaseIterable {
    case flush      // Full-width, no margin, no corner radius
    case floating   // 5pt margin, 14pt corner radius
}

enum HoverIntensity: String, Codable, Sendable, CaseIterable {
    case subtle
    case medium
    case pronounced

    var floatValue: Float {
        switch self {
        case .subtle: return 0.0
        case .medium: return 0.5
        case .pronounced: return 1.0
        }
    }
}

enum VisualDepth: String, Codable, Sendable, CaseIterable {
    case subtle
    case balanced
    case rich

    var floatValue: Float {
        switch self {
        case .subtle: return 0.0
        case .balanced: return 0.5
        case .rich: return 1.0
        }
    }
}

enum SecondClickAction: String, Codable, Sendable, CaseIterable {
    /// Hide the focused app (Cmd+H behavior, Windows-style "minimize" equivalent for macOS).
    case hide
    /// Minimize the focused window (requires Accessibility trust).
    case minimize
    /// Do nothing on second click; keep normal activation behavior.
    case none
}

enum MiddleClickAction: String, Codable, Sendable, CaseIterable {
    case closeWindow = "close_window"
    /// Windows-style.
    case newWindow = "new_window"
}

enum ScrollWheelMode: String, Codable, Sendable, CaseIterable {
    /// Scroll over the bar to cycle focus across windows (default).
    case cycleWindows = "cycle_windows"
    /// Scroll over the bar to hide/show LiquidBar.
    case hideShow = "hide_show"
    /// Scroll over the bar to adjust system output volume.
    case volume
    /// Disable scroll wheel interactions.
    case off
}

enum LauncherAction: String, Codable, Sendable, CaseIterable {
    case spotlight
    case raycast
    case alfred
    case customUrl = "custom_url"
}

enum PreviewMode: String, Codable, Sendable, CaseIterable {
    case staticImage = "static"
    case liveLowFps = "live_low_fps"
}

enum PreviewMemoryPreset: String, Codable, Sendable, CaseIterable {
    case low
    case balanced
    case highQuality = "high_quality"
}

enum SystemIndicatorVisualMode: String, Codable, Sendable, CaseIterable {
    /// Numeric label such as "CPU 42%".
    case percentage
    /// Numeric label plus a subtle inline progress track.
    case bar
    /// Numeric label plus a bounded recent-history graph.
    case graph
}

enum SystemIndicatorChipPreset: String, Codable, Sendable, CaseIterable {
    /// Legacy label-forward chip kept for config compatibility.
    case full
    /// Default labeled chip with enough width for names and values.
    case compact
    /// Numeric-only footprint for dense taskbars.
    case dense
    /// Smallest footprint; renders a tiny chart instead of text.
    case micro
}

enum SystemIndicatorAppearance: String, Codable, Sendable, CaseIterable {
    /// Current layered glass capsule treatment.
    case glass
    /// Low-depth capsule without layered glass highlights.
    case flat
    /// Text-forward treatment with only a small baseline indicator.
    case underline
    /// Bare text/letter with a tiny metric accent.
    case minimal
}

enum SystemIndicatorPlacement: String, Codable, Sendable, CaseIterable {
    /// Normal taskbar flow; drag reorder can place indicators among other items.
    case free
    /// Flow before custom/window items.
    case leading
    /// Flow after pinned/window items.
    case trailing
    /// Affixed to the physical left edge of the bar.
    case leftCorner = "left_corner"
    /// Affixed to the physical right edge of the bar.
    case rightCorner = "right_corner"
}

enum SystemIndicatorTemperatureUnit: String, Codable, Sendable, CaseIterable {
    case celsius
    case fahrenheit
}

enum SystemIndicatorDisplayScope: String, Codable, Sendable, CaseIterable {
    case allDisplays = "all_displays"
    case selectedDisplay = "selected_display"
}

enum FocusIndicatorStyle: String, Codable, Sendable, CaseIterable {
    /// Focused item is indicated by a full-tile liquid glass highlight.
    case tile
    /// Focused item is indicated by a small capsule/dot.
    case dot
}

enum SwitcherLayoutStyle: String, Codable, Sendable, CaseIterable {
    case overviewGrid = "overview_grid"
    case heroCarousel = "hero_carousel"
    case compactShelf = "compact_shelf"

    var titleKey: String {
        switch self {
        case .overviewGrid: "Overview Grid"
        case .heroCarousel: "Classic Carousel"
        case .compactShelf: "Compact Shelf"
        }
    }
}

enum SwitcherWindowScope: String, Codable, Sendable, CaseIterable {
    case allDisplays = "all_displays"
    case focusedDisplay = "focused_display"
}

enum AppGroupStackStyle: String, Codable, Sendable, CaseIterable {
    /// Glass-filled panes (more "liquid", can read as focused if overused).
    case filled
    /// Mostly-outline panes (structural indicator, not selection).
    case outline
}

enum AppGroupStackGeometry: String, Codable, Sendable, CaseIterable {
    case subtle
    case strong
}

enum AppGroupCountBadgeStyle: String, Codable, Sendable, CaseIterable {
    /// Current balanced default.
    case minimal
    /// Larger rounded capsule with stronger glass layering.
    case pill
    /// Legacy style kept for backward-compatible decoding only.
    /// No longer exposed in preferences; normalized to `.minimal` in `validate()`.
    case compactDot = "compact_dot"
    /// Minimal count with a subtle separator toward the title.
    case separator
}

// MARK: - Config

struct Config: Codable, Sendable, Equatable {
    var taskbarHeight: Int
    var iconSize: Int
    var fontSize: Int
    /// Maximum width of a single window/app item in the bar (prevents "fill the whole bar" behavior).
    var maxItemWidth: Int
    /// Maximum width of the rendered title text (in points) used by auto sizing.
    var maxTitleWidth: Int
    var iconsOnly: Bool
    var taskbarPosition: Position
    var theme: Theme
    var appLanguage: AppLanguage
    var itemSizing: ItemSizing
    /// Windows-style "tabbed taskbar": focused item expands; others collapse to icons.
    var tabbedTaskbarEnabled: Bool
    var groupByApp: Bool
    /// Enables explicit sidebar behavior/state in addition to legacy top/bottom taskbar mode.
    var sidebarModeEnabled: Bool
    var sidebarStateDefault: SidebarDefaultState
    var sidebarExpandTrigger: SidebarExpandTrigger
    var tileZoneEnabled: Bool
    /// One popup control-card at a time.
    var tilePopupSingleton: Bool
    /// Generic hover opening delay used by sidebar cards/intents.
    var hoverDelayMs: Int
    var hoverIntentGuardEnabled: Bool
    var animationProfile: AnimationProfile
    var showHiddenApps: Bool
    /// Whether minimized windows should remain visible in the bar (dimmed).
    /// This is separate from `showHiddenApps` so users can hide hidden apps while still
    /// keeping minimized windows on the taskbar (Windows-style).
    var showMinimizedWindows: Bool
    /// When enabled, LiquidBar will try to move/resize windows via the AX API so they
    /// don't overlap the taskbar.
    var adjustWindowsForTaskbar: Bool
    var multiMonitorMode: MultiMonitorMode
    var windowDisplayMode: WindowDisplayMode
    /// Keep LiquidBar edge-accessible in app full-screen Spaces while suppressing media fullscreen.
    var showBarInFullscreen: Bool
    var hideOnlyFullscreenMedia = true
    var mediaOnlyFullscreen: Bool { showBarInFullscreen && hideOnlyFullscreenMedia && !revealBarOverFullscreenMedia }
    var revealBarOverFullscreenMedia: Bool = false
    /// Grow the bar on dense external displays (for example a 32" 4K at native
    /// resolution) so it keeps roughly the same physical size everywhere.
    var autoScaleBarForDisplay: Bool = true
    /// Explicit bar scale per display name. Overrides auto. A list, not a dictionary:
    /// the config's snake_case coding would rewrite display names used as keys.
    var displayBarScales: [DisplayBarScale] = []
    var blacklistedApps: [String]
    var pinnedApps: [String]
    /// Where and how each pinned app is shown. See `reconcilePins`.
    var pins: [PinnedApp] = []
    /// Pin order as last dragged, per display UUID.
    var pinnedAppOrder: [String: [String]] = [:]
    var pinnedAppsSide: PinnedAppsSide = .left
    /// Custom user-defined items (spacers, text, links, folders).
    var customItems: [CustomItem]
    /// Built-in CPU/GPU/RAM labels shown before window items.
    var systemIndicatorsEnabled: Bool
    /// Minimum interval for refreshing system indicator labels.
    var systemIndicatorRefreshIntervalMs: Int
    /// Where built-in system indicators are placed relative to app/window items.
    var systemIndicatorPlacement: SystemIndicatorPlacement
    /// Whether built-in system indicators appear on every LiquidBar display or one selected display.
    var systemIndicatorDisplayScope: SystemIndicatorDisplayScope
    /// Selected display for system indicators when `systemIndicatorDisplayScope == .selectedDisplay`.
    var systemIndicatorSelectedDisplayId: UInt32?
    var systemIndicatorCpuEnabled: Bool
    var systemIndicatorGpuEnabled: Bool
    var systemIndicatorRamEnabled: Bool
    var systemIndicatorThermalEnabled: Bool
    var systemIndicatorCodexEnabled: Bool
    var systemIndicatorClaudeEnabled: Bool
    var systemIndicatorCpuVisualMode: SystemIndicatorVisualMode
    var systemIndicatorGpuVisualMode: SystemIndicatorVisualMode
    var systemIndicatorRamVisualMode: SystemIndicatorVisualMode
    var systemIndicatorThermalVisualMode: SystemIndicatorVisualMode
    /// Optional per-metric accent colors. `nil` keeps the built-in metric palette.
    var systemIndicatorCpuColorHex: String?
    var systemIndicatorGpuColorHex: String?
    var systemIndicatorRamColorHex: String?
    var systemIndicatorThermalColorHex: String?
    var systemIndicatorTemperatureUnit: SystemIndicatorTemperatureUnit
    var systemIndicatorChipPreset: SystemIndicatorChipPreset
    var systemIndicatorAppearance: SystemIndicatorAppearance
    /// Number of bounded samples retained for graph mode.
    var systemIndicatorGraphSamples: Int
    var centerItems: Bool
    var hideDock: Bool
    var showMenuBarIcon: Bool
    var hiddenWindowMode: HiddenWindowMode
    /// How minimized windows should be presented in the bar.
    /// Default is in-place + dimmed, but can be collapsed separately from hidden apps.
    var minimizedWindowMode: HiddenWindowMode
    var barStyle: BarStyle
    /// Glass rendering style for the bar and overlays.
    var glassStyle: GlassStyle
    var hoverIntensity: HoverIntensity
    /// Retained decoration depth for hover, focus, badges, plugin states, and stacks.
    var visualDepth: VisualDepth
    /// Focus indicator style for the currently focused window/item.
    var focusIndicatorStyle: FocusIndicatorStyle
    /// Visual style for app-group window stacks (icons-only + group-by-app).
    var appGroupStackStyle: AppGroupStackStyle
    /// Geometry preset for the app-group stack fan/offsets.
    var appGroupStackGeometry: AppGroupStackGeometry
    /// When enabled, app-group stacks can spread outward on hover (spring animation).
    var appGroupStackHoverSpreadEnabled: Bool
    /// Show a numeric window-count badge for app groups.
    /// Legacy key name kept for config compatibility; this now controls visibility in all modes.
    var appGroupCountBadgeInIconsOnly: Bool
    /// Visual style preset for app-group count badges.
    var appGroupCountBadgeStyle: AppGroupCountBadgeStyle
    var secondClickAction: SecondClickAction
    var middleClickAction: MiddleClickAction
    var scrollWheelMode: ScrollWheelMode
    var launcherEnabled: Bool
    var launcherAction: LauncherAction
    /// Used when `launcherAction == .customUrl`.
    var launcherCustomUrl: String?
    var previewsEnabled: Bool
    var previewMode: PreviewMode
    var previewHoverDelayMs: Int
    var previewMemoryPreset: PreviewMemoryPreset
    /// Enable interval-based FPS/frame/poll performance logs (`Log.perf`).
    var performanceLoggingEnabled: Bool
    /// Enable extra local diagnostics for investigating hangs and lag.
    var performanceHangDiagnosticsEnabled: Bool
    /// Legacy compatibility flag for detailed renderer timing. The native retained
    /// renderer does not emit GPU commit feedback.
    var performanceGpuTimingEnabled: Bool
    /// Aggregation interval for perf log lines.
    var performanceLogIntervalMs: Int
    /// Enable user-defined window tab groups (group arbitrary windows into chips + tabs).
    var windowTabGroupsEnabled: Bool
    /// While dragging a window, hovering over a tab group chip for this duration expands the group.
    var tabGroupHoverExpandDelayMs: Int
    /// When a tab group is expanded, clicking a window item outside the group collapses it.
    var tabGroupCollapseOnOutsideClick: Bool
    /// Experimental: remember visible window frames before display reconfiguration and
    /// restore them after the same display topology returns.
    var experimentalWindowLayoutMemoryEnabled: Bool
    /// Global hotkeys that snap, maximize and move the focused window.
    var windowCommandsEnabled: Bool
    /// Show each desktop's number and zone layout as a badge at the start of the bar.
    var showDesktopBadge: Bool
    var windowCommandHotkeys: [WindowCommandHotkey]
    /// Numbers the user gave displays in Settings → Windows.
    var displayNumberAssignments: [DisplayNumberAssignment]
    /// Per-display targets for "send left" and "send right", by display number.
    var displaySendRules: [DisplaySendRule]
    /// Enable the plugin system (plugins are discovered from `configDirectory/Plugins`).
    var pluginsEnabled: Bool
    /// Explicitly disabled plugin IDs (even if present on disk).
    var disabledPluginIds: [String]
    var switcherEnabled: Bool
    var switcherThumbnailsEnabled: Bool
    /// Serialized shortcut (example: "command+tab").
    var switcherHotkey: String
    var switcherLayoutStyle: SwitcherLayoutStyle
    var switcherWindowScope: SwitcherWindowScope
    var providerRuntimeEnabled: Bool
    var providerTimeoutMs: Int
    var providerCircuitBreakerThreshold: Int

    init(
        taskbarHeight: Int = 32,
        iconSize: Int = 24,
        fontSize: Int = 11,
        maxItemWidth: Int = 150,
        maxTitleWidth: Int = 120,
        iconsOnly: Bool = false,
        taskbarPosition: Position = .bottom,
        theme: Theme = .system,
        appLanguage: AppLanguage = .system,
        itemSizing: ItemSizing = .uniform,
        tabbedTaskbarEnabled: Bool = false,
        groupByApp: Bool = false,
        sidebarModeEnabled: Bool = false,
        sidebarStateDefault: SidebarDefaultState = .expanded,
        sidebarExpandTrigger: SidebarExpandTrigger = .click,
        tileZoneEnabled: Bool = false,
        tilePopupSingleton: Bool = true,
        hoverDelayMs: Int = 0,
        hoverIntentGuardEnabled: Bool = true,
        animationProfile: AnimationProfile = .snappyMinimal,
        showHiddenApps: Bool = true,
        showMinimizedWindows: Bool = true,
        adjustWindowsForTaskbar: Bool = true,
        multiMonitorMode: MultiMonitorMode = .allDisplays,
        windowDisplayMode: WindowDisplayMode = .perDisplay,
        showBarInFullscreen: Bool = true,
        blacklistedApps: [String] = [],
        pinnedApps: [String] = [],
        customItems: [CustomItem] = [],
        systemIndicatorsEnabled: Bool = true,
        systemIndicatorRefreshIntervalMs: Int = 1000,
        systemIndicatorPlacement: SystemIndicatorPlacement = .rightCorner,
        systemIndicatorDisplayScope: SystemIndicatorDisplayScope = .allDisplays,
        systemIndicatorSelectedDisplayId: UInt32? = nil,
        systemIndicatorCpuEnabled: Bool = true,
        systemIndicatorGpuEnabled: Bool = false,
        systemIndicatorRamEnabled: Bool = true,
        systemIndicatorThermalEnabled: Bool = false,
        systemIndicatorCodexEnabled: Bool = true,
        systemIndicatorClaudeEnabled: Bool = true,
        systemIndicatorCpuVisualMode: SystemIndicatorVisualMode = .percentage,
        systemIndicatorGpuVisualMode: SystemIndicatorVisualMode = .percentage,
        systemIndicatorRamVisualMode: SystemIndicatorVisualMode = .percentage,
        systemIndicatorThermalVisualMode: SystemIndicatorVisualMode = .percentage,
        systemIndicatorCpuColorHex: String? = nil,
        systemIndicatorGpuColorHex: String? = nil,
        systemIndicatorRamColorHex: String? = nil,
        systemIndicatorThermalColorHex: String? = nil,
        systemIndicatorTemperatureUnit: SystemIndicatorTemperatureUnit = .celsius,
        systemIndicatorChipPreset: SystemIndicatorChipPreset = .dense,
        systemIndicatorAppearance: SystemIndicatorAppearance = .underline,
        systemIndicatorGraphSamples: Int = 16,
        centerItems: Bool = false,
        hideDock: Bool = false,
        showMenuBarIcon: Bool = true,
        hiddenWindowMode: HiddenWindowMode = .inPlace,
        minimizedWindowMode: HiddenWindowMode = .inPlace,
        barStyle: BarStyle = .flush,
        glassStyle: GlassStyle = .publicClear,
        hoverIntensity: HoverIntensity = .subtle,
        visualDepth: VisualDepth = .subtle,
        focusIndicatorStyle: FocusIndicatorStyle = .tile,
        appGroupStackStyle: AppGroupStackStyle = .outline,
        appGroupStackGeometry: AppGroupStackGeometry = .strong,
        appGroupStackHoverSpreadEnabled: Bool = true,
        appGroupCountBadgeInIconsOnly: Bool = true,
        appGroupCountBadgeStyle: AppGroupCountBadgeStyle = .minimal,
        secondClickAction: SecondClickAction = .none,
        middleClickAction: MiddleClickAction = .closeWindow,
        scrollWheelMode: ScrollWheelMode = .off,
        launcherEnabled: Bool = false,
        launcherAction: LauncherAction = .spotlight,
        launcherCustomUrl: String? = nil,
        previewsEnabled: Bool = true,
        previewMode: PreviewMode = .staticImage,
        previewHoverDelayMs: Int = 0,
        previewMemoryPreset: PreviewMemoryPreset = .balanced,
        performanceLoggingEnabled: Bool = false,
        performanceHangDiagnosticsEnabled: Bool = false,
        performanceGpuTimingEnabled: Bool = false,
        performanceLogIntervalMs: Int = 1000,
        windowTabGroupsEnabled: Bool = false,
        tabGroupHoverExpandDelayMs: Int = 1000,
        tabGroupCollapseOnOutsideClick: Bool = true,
        experimentalWindowLayoutMemoryEnabled: Bool = false,
        windowCommandsEnabled: Bool = true,
        showDesktopBadge: Bool = false,
        windowCommandHotkeys: [WindowCommandHotkey] = WindowCommandHotkey.defaults,
        displayNumberAssignments: [DisplayNumberAssignment] = [],
        displaySendRules: [DisplaySendRule] = [],
        pluginsEnabled: Bool = false,
        disabledPluginIds: [String] = [],
        switcherEnabled: Bool = true,
        switcherThumbnailsEnabled: Bool = true,
        switcherHotkey: String = "command+tab",
        switcherLayoutStyle: SwitcherLayoutStyle = .overviewGrid,
        switcherWindowScope: SwitcherWindowScope = .allDisplays,
        providerRuntimeEnabled: Bool = true,
        providerTimeoutMs: Int = 900,
        providerCircuitBreakerThreshold: Int = 3
    ) {
        self.taskbarHeight = taskbarHeight
        self.iconSize = iconSize
        self.fontSize = fontSize
        self.maxItemWidth = maxItemWidth
        self.maxTitleWidth = maxTitleWidth
        self.iconsOnly = iconsOnly
        self.taskbarPosition = taskbarPosition
        self.theme = theme
        self.appLanguage = appLanguage
        self.itemSizing = itemSizing
        self.tabbedTaskbarEnabled = tabbedTaskbarEnabled
        self.groupByApp = groupByApp
        self.sidebarModeEnabled = sidebarModeEnabled
        self.sidebarStateDefault = sidebarStateDefault
        self.sidebarExpandTrigger = sidebarExpandTrigger
        self.tileZoneEnabled = tileZoneEnabled
        self.tilePopupSingleton = tilePopupSingleton
        self.hoverDelayMs = hoverDelayMs
        self.hoverIntentGuardEnabled = hoverIntentGuardEnabled
        self.animationProfile = animationProfile
        self.showHiddenApps = showHiddenApps
        self.showMinimizedWindows = showMinimizedWindows
        self.adjustWindowsForTaskbar = adjustWindowsForTaskbar
        self.multiMonitorMode = multiMonitorMode
        self.windowDisplayMode = windowDisplayMode
        self.showBarInFullscreen = showBarInFullscreen
        self.blacklistedApps = blacklistedApps
        self.pinnedApps = pinnedApps
        self.customItems = customItems
        self.systemIndicatorsEnabled = systemIndicatorsEnabled
        self.systemIndicatorRefreshIntervalMs = systemIndicatorRefreshIntervalMs
        self.systemIndicatorPlacement = systemIndicatorPlacement
        self.systemIndicatorDisplayScope = systemIndicatorDisplayScope
        self.systemIndicatorSelectedDisplayId = systemIndicatorSelectedDisplayId
        self.systemIndicatorCpuEnabled = systemIndicatorCpuEnabled
        self.systemIndicatorGpuEnabled = systemIndicatorGpuEnabled
        self.systemIndicatorRamEnabled = systemIndicatorRamEnabled
        self.systemIndicatorThermalEnabled = systemIndicatorThermalEnabled
        self.systemIndicatorCodexEnabled = systemIndicatorCodexEnabled
        self.systemIndicatorClaudeEnabled = systemIndicatorClaudeEnabled
        self.systemIndicatorCpuVisualMode = systemIndicatorCpuVisualMode
        self.systemIndicatorGpuVisualMode = systemIndicatorGpuVisualMode
        self.systemIndicatorRamVisualMode = systemIndicatorRamVisualMode
        self.systemIndicatorThermalVisualMode = systemIndicatorThermalVisualMode
        self.systemIndicatorCpuColorHex = systemIndicatorCpuColorHex
        self.systemIndicatorGpuColorHex = systemIndicatorGpuColorHex
        self.systemIndicatorRamColorHex = systemIndicatorRamColorHex
        self.systemIndicatorThermalColorHex = systemIndicatorThermalColorHex
        self.systemIndicatorTemperatureUnit = systemIndicatorTemperatureUnit
        self.systemIndicatorChipPreset = systemIndicatorChipPreset
        self.systemIndicatorAppearance = systemIndicatorAppearance
        self.systemIndicatorGraphSamples = systemIndicatorGraphSamples
        self.centerItems = centerItems
        self.hideDock = hideDock
        self.showMenuBarIcon = showMenuBarIcon
        self.hiddenWindowMode = hiddenWindowMode
        self.minimizedWindowMode = minimizedWindowMode
        self.barStyle = barStyle
        self.glassStyle = glassStyle
        self.hoverIntensity = hoverIntensity
        self.visualDepth = visualDepth
        self.focusIndicatorStyle = focusIndicatorStyle
        self.appGroupStackStyle = appGroupStackStyle
        self.appGroupStackGeometry = appGroupStackGeometry
        self.appGroupStackHoverSpreadEnabled = appGroupStackHoverSpreadEnabled
        self.appGroupCountBadgeInIconsOnly = appGroupCountBadgeInIconsOnly
        self.appGroupCountBadgeStyle = appGroupCountBadgeStyle
        self.secondClickAction = secondClickAction
        self.middleClickAction = middleClickAction
        self.scrollWheelMode = scrollWheelMode
        self.launcherEnabled = launcherEnabled
        self.launcherAction = launcherAction
        self.launcherCustomUrl = launcherCustomUrl
        self.previewsEnabled = previewsEnabled
        self.previewMode = previewMode
        self.previewHoverDelayMs = previewHoverDelayMs
        self.previewMemoryPreset = previewMemoryPreset
        self.performanceLoggingEnabled = performanceLoggingEnabled
        self.performanceHangDiagnosticsEnabled = performanceHangDiagnosticsEnabled
        self.performanceGpuTimingEnabled = performanceGpuTimingEnabled
        self.performanceLogIntervalMs = performanceLogIntervalMs
        self.windowTabGroupsEnabled = windowTabGroupsEnabled
        self.tabGroupHoverExpandDelayMs = tabGroupHoverExpandDelayMs
        self.tabGroupCollapseOnOutsideClick = tabGroupCollapseOnOutsideClick
        self.experimentalWindowLayoutMemoryEnabled = experimentalWindowLayoutMemoryEnabled
        self.windowCommandsEnabled = windowCommandsEnabled
        self.showDesktopBadge = showDesktopBadge
        self.windowCommandHotkeys = windowCommandHotkeys
        self.displayNumberAssignments = displayNumberAssignments
        self.displaySendRules = displaySendRules
        self.pluginsEnabled = pluginsEnabled
        self.disabledPluginIds = disabledPluginIds
        self.switcherEnabled = switcherEnabled
        self.switcherThumbnailsEnabled = switcherThumbnailsEnabled
        self.switcherHotkey = switcherHotkey
        self.switcherLayoutStyle = switcherLayoutStyle
        self.switcherWindowScope = switcherWindowScope
        self.providerRuntimeEnabled = providerRuntimeEnabled
        self.providerTimeoutMs = providerTimeoutMs
        self.providerCircuitBreakerThreshold = providerCircuitBreakerThreshold
    }

    // MARK: - Codable (backward-compatible decoding for new fields)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        taskbarHeight = try c.decode(Int.self, forKey: .taskbarHeight)
        iconSize = try c.decode(Int.self, forKey: .iconSize)
        fontSize = try c.decode(Int.self, forKey: .fontSize)
        maxItemWidth = c.decodeIgnoringInvalid(Int.self, forKey: .maxItemWidth) ?? 150
        maxTitleWidth = c.decodeIgnoringInvalid(Int.self, forKey: .maxTitleWidth) ?? 120
        iconsOnly = try c.decode(Bool.self, forKey: .iconsOnly)
        taskbarPosition = try c.decode(Position.self, forKey: .taskbarPosition)
        theme = try c.decode(Theme.self, forKey: .theme)
        appLanguage = c.decodeIgnoringInvalid(AppLanguage.self, forKey: .appLanguage) ?? .system
        itemSizing = try c.decode(ItemSizing.self, forKey: .itemSizing)
        tabbedTaskbarEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .tabbedTaskbarEnabled) ?? false
        groupByApp = try c.decode(Bool.self, forKey: .groupByApp)
        sidebarModeEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .sidebarModeEnabled) ?? false
        sidebarStateDefault = c.decodeIgnoringInvalid(SidebarDefaultState.self, forKey: .sidebarStateDefault) ?? .expanded
        sidebarExpandTrigger = c.decodeIgnoringInvalid(SidebarExpandTrigger.self, forKey: .sidebarExpandTrigger) ?? .click
        tileZoneEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .tileZoneEnabled) ?? false
        tilePopupSingleton = c.decodeIgnoringInvalid(Bool.self, forKey: .tilePopupSingleton) ?? true
        hoverDelayMs = c.decodeIgnoringInvalid(Int.self, forKey: .hoverDelayMs) ?? 0
        hoverIntentGuardEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .hoverIntentGuardEnabled) ?? true
        animationProfile = c.decodeIgnoringInvalid(AnimationProfile.self, forKey: .animationProfile) ?? .balancedSpring
        showHiddenApps = try c.decode(Bool.self, forKey: .showHiddenApps)
        showMinimizedWindows = c.decodeIgnoringInvalid(Bool.self, forKey: .showMinimizedWindows) ?? true
        adjustWindowsForTaskbar = c.decodeIgnoringInvalid(Bool.self, forKey: .adjustWindowsForTaskbar) ?? false
        multiMonitorMode = try c.decode(MultiMonitorMode.self, forKey: .multiMonitorMode)
        windowDisplayMode = try c.decode(WindowDisplayMode.self, forKey: .windowDisplayMode)
        hideOnlyFullscreenMedia = c.decodeIgnoringInvalid(Bool.self, forKey: .hideOnlyFullscreenMedia) ?? false
        revealBarOverFullscreenMedia = c.decodeIgnoringInvalid(Bool.self, forKey: .revealBarOverFullscreenMedia) ?? false
        autoScaleBarForDisplay = c.decodeIgnoringInvalid(Bool.self, forKey: .autoScaleBarForDisplay) ?? true
        displayBarScales = c.decodeIgnoringInvalid([DisplayBarScale].self, forKey: .displayBarScales) ?? []
        showBarInFullscreen = c.decodeIgnoringInvalid(Bool.self, forKey: .showBarInFullscreen) ?? false
        blacklistedApps = try c.decode([String].self, forKey: .blacklistedApps)
        pinnedApps = try c.decode([String].self, forKey: .pinnedApps)
        pins = c.decodeIgnoringInvalid([PinnedApp].self, forKey: .pins) ?? []
        pinnedAppOrder = c.decodeIgnoringInvalid([String: [String]].self, forKey: .pinnedAppOrder) ?? [:]
        pinnedAppsSide = c.decodeIgnoringInvalid(PinnedAppsSide.self, forKey: .pinnedAppsSide) ?? .left
        customItems = c.decodeIgnoringInvalid([CustomItem].self, forKey: .customItems) ?? []
        systemIndicatorsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorsEnabled) ?? true
        systemIndicatorRefreshIntervalMs = c.decodeIgnoringInvalid(Int.self, forKey: .systemIndicatorRefreshIntervalMs) ?? 1000
        systemIndicatorPlacement = c.decodeIgnoringInvalid(SystemIndicatorPlacement.self, forKey: .systemIndicatorPlacement) ?? .rightCorner
        systemIndicatorDisplayScope = c.decodeIgnoringInvalid(SystemIndicatorDisplayScope.self, forKey: .systemIndicatorDisplayScope) ?? .allDisplays
        systemIndicatorSelectedDisplayId = c.decodeIgnoringInvalid(UInt32.self, forKey: .systemIndicatorSelectedDisplayId)
        systemIndicatorCpuEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorCpuEnabled) ?? true
        systemIndicatorGpuEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorGpuEnabled) ?? true
        systemIndicatorRamEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorRamEnabled) ?? true
        systemIndicatorThermalEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorThermalEnabled) ?? false
        systemIndicatorCodexEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorCodexEnabled) ?? false
        systemIndicatorClaudeEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .systemIndicatorClaudeEnabled) ?? false
        systemIndicatorCpuVisualMode = c.decodeIgnoringInvalid(SystemIndicatorVisualMode.self, forKey: .systemIndicatorCpuVisualMode) ?? .percentage
        systemIndicatorGpuVisualMode = c.decodeIgnoringInvalid(SystemIndicatorVisualMode.self, forKey: .systemIndicatorGpuVisualMode) ?? .percentage
        systemIndicatorRamVisualMode = c.decodeIgnoringInvalid(SystemIndicatorVisualMode.self, forKey: .systemIndicatorRamVisualMode) ?? .percentage
        systemIndicatorThermalVisualMode = c.decodeIgnoringInvalid(SystemIndicatorVisualMode.self, forKey: .systemIndicatorThermalVisualMode) ?? .percentage
        systemIndicatorCpuColorHex = c.decodeIgnoringInvalid(String.self, forKey: .systemIndicatorCpuColorHex)
        systemIndicatorGpuColorHex = c.decodeIgnoringInvalid(String.self, forKey: .systemIndicatorGpuColorHex)
        systemIndicatorRamColorHex = c.decodeIgnoringInvalid(String.self, forKey: .systemIndicatorRamColorHex)
        systemIndicatorThermalColorHex = c.decodeIgnoringInvalid(String.self, forKey: .systemIndicatorThermalColorHex)
        systemIndicatorTemperatureUnit = c.decodeIgnoringInvalid(SystemIndicatorTemperatureUnit.self, forKey: .systemIndicatorTemperatureUnit) ?? .celsius
        systemIndicatorChipPreset = c.decodeIgnoringInvalid(SystemIndicatorChipPreset.self, forKey: .systemIndicatorChipPreset) ?? .compact
        systemIndicatorAppearance = c.decodeIgnoringInvalid(SystemIndicatorAppearance.self, forKey: .systemIndicatorAppearance) ?? .glass
        systemIndicatorGraphSamples = c.decodeIgnoringInvalid(Int.self, forKey: .systemIndicatorGraphSamples) ?? 16
        centerItems = try c.decode(Bool.self, forKey: .centerItems)
        hideDock = try c.decode(Bool.self, forKey: .hideDock)
        showMenuBarIcon = c.decodeIgnoringInvalid(Bool.self, forKey: .showMenuBarIcon) ?? true
        hiddenWindowMode = c.decodeIgnoringInvalid(HiddenWindowMode.self, forKey: .hiddenWindowMode) ?? .inPlace
        minimizedWindowMode = c.decodeIgnoringInvalid(HiddenWindowMode.self, forKey: .minimizedWindowMode) ?? hiddenWindowMode
        barStyle = c.decodeIgnoringInvalid(BarStyle.self, forKey: .barStyle) ?? .flush
        glassStyle = c.decodeIgnoringInvalid(GlassStyle.self, forKey: .glassStyle) ?? .publicRegular
        hoverIntensity = c.decodeIgnoringInvalid(HoverIntensity.self, forKey: .hoverIntensity) ?? .subtle
        visualDepth = c.decodeIgnoringInvalid(VisualDepth.self, forKey: .visualDepth) ?? .balanced
        focusIndicatorStyle = c.decodeIgnoringInvalid(FocusIndicatorStyle.self, forKey: .focusIndicatorStyle) ?? .tile
        appGroupStackStyle = c.decodeIgnoringInvalid(AppGroupStackStyle.self, forKey: .appGroupStackStyle) ?? .filled
        appGroupStackGeometry = c.decodeIgnoringInvalid(AppGroupStackGeometry.self, forKey: .appGroupStackGeometry) ?? .subtle
        appGroupStackHoverSpreadEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .appGroupStackHoverSpreadEnabled) ?? false
        appGroupCountBadgeInIconsOnly = c.decodeIgnoringInvalid(Bool.self, forKey: .appGroupCountBadgeInIconsOnly) ?? true
        appGroupCountBadgeStyle = c.decodeIgnoringInvalid(AppGroupCountBadgeStyle.self, forKey: .appGroupCountBadgeStyle) ?? .minimal
        secondClickAction = c.decodeIgnoringInvalid(SecondClickAction.self, forKey: .secondClickAction) ?? .hide
        middleClickAction = c.decodeIgnoringInvalid(MiddleClickAction.self, forKey: .middleClickAction) ?? .closeWindow
        scrollWheelMode = c.decodeIgnoringInvalid(ScrollWheelMode.self, forKey: .scrollWheelMode) ?? .cycleWindows
        launcherEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .launcherEnabled) ?? false
        launcherAction = c.decodeIgnoringInvalid(LauncherAction.self, forKey: .launcherAction) ?? .spotlight
        launcherCustomUrl = c.decodeIgnoringInvalid(String.self, forKey: .launcherCustomUrl)
        previewsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .previewsEnabled) ?? true
        previewMode = c.decodeIgnoringInvalid(PreviewMode.self, forKey: .previewMode) ?? .staticImage
        previewHoverDelayMs = c.decodeIgnoringInvalid(Int.self, forKey: .previewHoverDelayMs) ?? 0
        previewMemoryPreset = c.decodeIgnoringInvalid(PreviewMemoryPreset.self, forKey: .previewMemoryPreset) ?? .balanced
        performanceLoggingEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .performanceLoggingEnabled) ?? false
        performanceHangDiagnosticsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .performanceHangDiagnosticsEnabled) ?? false
        performanceGpuTimingEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .performanceGpuTimingEnabled) ?? false
        performanceLogIntervalMs = c.decodeIgnoringInvalid(Int.self, forKey: .performanceLogIntervalMs) ?? 1000
        windowTabGroupsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .windowTabGroupsEnabled) ?? false
        tabGroupHoverExpandDelayMs = c.decodeIgnoringInvalid(Int.self, forKey: .tabGroupHoverExpandDelayMs) ?? 1000
        tabGroupCollapseOnOutsideClick = c.decodeIgnoringInvalid(Bool.self, forKey: .tabGroupCollapseOnOutsideClick) ?? true
        experimentalWindowLayoutMemoryEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .experimentalWindowLayoutMemoryEnabled) ?? false
        windowCommandsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .windowCommandsEnabled) ?? false
        showDesktopBadge = c.decodeIgnoringInvalid(Bool.self, forKey: .showDesktopBadge) ?? false
        // One unknown or misspelled command must not make the whole config unreadable.
        windowCommandHotkeys = c.decodeIgnoringInvalid([LossyHotkey].self, forKey: .windowCommandHotkeys)?
            .compactMap(\.value) ?? WindowCommandHotkey.defaults
        displayNumberAssignments = c.decodeIgnoringInvalid([DisplayNumberAssignment].self, forKey: .displayNumberAssignments) ?? []
        displaySendRules = c.decodeIgnoringInvalid([DisplaySendRule].self, forKey: .displaySendRules) ?? []
        pluginsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .pluginsEnabled) ?? false
        disabledPluginIds = c.decodeIgnoringInvalid([String].self, forKey: .disabledPluginIds) ?? []
        switcherEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .switcherEnabled) ?? false
        switcherThumbnailsEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .switcherThumbnailsEnabled) ?? true
        switcherHotkey = c.decodeIgnoringInvalid(String.self, forKey: .switcherHotkey) ?? "option+tab"
        switcherLayoutStyle = c.decodeIgnoringInvalid(SwitcherLayoutStyle.self, forKey: .switcherLayoutStyle) ?? .overviewGrid
        switcherWindowScope = c.decodeIgnoringInvalid(SwitcherWindowScope.self, forKey: .switcherWindowScope) ?? .allDisplays
        providerRuntimeEnabled = c.decodeIgnoringInvalid(Bool.self, forKey: .providerRuntimeEnabled) ?? true
        providerTimeoutMs = c.decodeIgnoringInvalid(Int.self, forKey: .providerTimeoutMs) ?? 900
        providerCircuitBreakerThreshold = c.decodeIgnoringInvalid(Int.self, forKey: .providerCircuitBreakerThreshold) ?? 3
    }

    // MARK: - Paths

    static var configDirectory: URL {
        // Prefer `getenv()` so tests (and tools) can `setenv()` at runtime.
        if let raw = getenv("LIQUIDBAR_CONFIG_DIR").flatMap({ String(cString: $0) }),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        #if DEBUG
        if let testDirectory { return testDirectory }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiquidBar", isDirectory: true)
    }

    #if DEBUG
    /// Tests that forget to choose a folder must not reach the user's own settings and
    /// saved bar order.
    private static let testDirectory: URL? = {
        let process = ProcessInfo.processInfo
        guard process.processName.contains("xctest") || process.processName.contains("swiftpm-testing")
                || process.arguments.contains(where: { $0.contains(".xctest") }) else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-tests-\(process.processIdentifier)", isDirectory: true)
    }()
    #endif

    static var configPath: URL {
        configDirectory.appendingPathComponent("config.json")
    }

    static var statePath: URL {
        configDirectory.appendingPathComponent("state.json")
    }

    // MARK: - Persistence

    static func load() -> Config {
        load(fallback: Config())
    }

    static func load(fallback: Config) -> Config {
        let path = configPath
        do {
            guard FileManager.default.fileExists(atPath: path.path) else {
                Log.config.notice("Config file missing; writing defaults to: \(path.path)")
                let config = Config()
                config.save()
                return config
            }

            let data = try Data(contentsOf: path)
            if let text = String(data: data, encoding: .utf8),
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Log.config.notice("Config file is empty; writing defaults to: \(path.path)")
                backupConfigFile(reason: "empty")
                let config = Config()
                config.save()
                return config
            }

            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            var config = try decoder.decode(Config.self, from: data)
            config.validate()
            return config
        } catch {
            Log.config.error("Failed to load config: \(error)")
            // Don't overwrite on decode errors: users often edit `config.json` manually and
            // transient syntax errors during save would otherwise wipe their work.
            return fallback
        }
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.configDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: Self.configPath, options: .atomic)
        } catch {
            Log.config.error("Failed to save config: \(error)")
        }
    }

    // MARK: - Validation

    mutating func validate() {
        taskbarHeight = taskbarHeight.clamped(to: 32...64)
        iconSize = iconSize.clamped(to: 16...48)
        fontSize = fontSize.clamped(to: 10...16)
        // Keep item sizing sane. Max item width must at least fit icon + padding.
        maxItemWidth = maxItemWidth.clamped(to: 60...360)
        maxTitleWidth = maxTitleWidth.clamped(to: 20...240)
        previewHoverDelayMs = previewHoverDelayMs.clamped(to: 0...2000)
        hoverDelayMs = hoverDelayMs.clamped(to: 0...2000)
        systemIndicatorRefreshIntervalMs = systemIndicatorRefreshIntervalMs.clamped(to: 250...10000)
        systemIndicatorGraphSamples = systemIndicatorGraphSamples.clamped(to: 4...32)
        systemIndicatorCpuColorHex = PresentationColorPalette.normalizedHex(systemIndicatorCpuColorHex)
        systemIndicatorGpuColorHex = PresentationColorPalette.normalizedHex(systemIndicatorGpuColorHex)
        systemIndicatorRamColorHex = PresentationColorPalette.normalizedHex(systemIndicatorRamColorHex)
        systemIndicatorThermalColorHex = PresentationColorPalette.normalizedHex(systemIndicatorThermalColorHex)
        performanceLogIntervalMs = performanceLogIntervalMs.clamped(to: 250...10000)
        performanceGpuTimingEnabled = false
        if previewMode == .liveLowFps {
            previewMode = .staticImage
        }
        tabGroupHoverExpandDelayMs = tabGroupHoverExpandDelayMs.clamped(to: 100...5000)
        providerTimeoutMs = providerTimeoutMs.clamped(to: 150...5000)
        providerCircuitBreakerThreshold = providerCircuitBreakerThreshold.clamped(to: 1...20)
        switcherHotkey = switcherHotkey.trimmingCharacters(in: .whitespacesAndNewlines)
        if switcherHotkey.isEmpty {
            switcherHotkey = "command+tab"
        }

        // Compact-dot badge style was removed from the UI; normalize legacy configs.
        if appGroupCountBadgeStyle == .compactDot {
            appGroupCountBadgeStyle = .minimal
        }

        // Clamp custom spacer widths.
        customItems = customItems.map { item in
            switch item {
            case .spacer(let id, let width):
                return .spacer(id: id, width: width.clamped(to: 4...240))
            default:
                return item
            }
        }

        // Keep disabled plugins deterministic.
        var seenBlacklistedApps = Set<String>()
        blacklistedApps = blacklistedApps.filter { seenBlacklistedApps.insert($0).inserted }
        var seenPinnedApps = Set<String>()
        pinnedApps = pinnedApps.filter { seenPinnedApps.insert($0).inserted }
        reconcilePins()
        disabledPluginIds = Array(Set(disabledPluginIds)).sorted()
    }

    // MARK: - Helpers

    func isBlacklisted(_ bundleId: String) -> Bool {
        blacklistedApps.contains(bundleId)
    }

    func isPinned(_ bundleId: String) -> Bool {
        pinnedApps.contains(bundleId)
    }

    /// Runtime bar thickness for horizontal taskbars.
    ///
    /// `taskbarHeight` remains the user's preferred minimum. Icons can grow
    /// independently until they fill that space; only then does the runtime
    /// panel grow to keep the requested icon size visible.
    var effectiveTaskbarHeight: Int {
        max(taskbarHeight, iconSize)
    }

    func barScale(forDisplayNamed name: String) -> Double? {
        displayBarScales.last { $0.name == name }?.scale
    }

    /// The same settings with every bar dimension multiplied for one display.
    func scaledForDisplay(_ scale: CGFloat) -> Config {
        guard abs(scale - 1) > 0.01 else { return self }
        func scaled(_ value: Int) -> Int { Int((CGFloat(value) * scale).rounded()) }
        var copy = self
        copy.taskbarHeight = scaled(taskbarHeight)
        copy.iconSize = scaled(iconSize)
        copy.fontSize = scaled(fontSize)
        copy.maxItemWidth = scaled(maxItemWidth)
        copy.maxTitleWidth = scaled(maxTitleWidth)
        return copy
    }

    /// Returns true when a config transition requires destroying/recreating panel windows
    /// instead of an in-place data/render refresh.
    ///
    /// This is intentionally conservative and only tracks window-host-affecting fields.
    /// Non-visual runtime settings (e.g. `secondClickAction`) should not trigger panel churn.
    func requiresPanelRebuild(comparedTo previous: Config) -> Bool {
        effectiveTaskbarHeight != previous.effectiveTaskbarHeight ||
        autoScaleBarForDisplay != previous.autoScaleBarForDisplay ||
        displayBarScales != previous.displayBarScales ||
        taskbarPosition != previous.taskbarPosition ||
        barStyle != previous.barStyle ||
        theme != previous.theme ||
        glassStyle != previous.glassStyle ||
        multiMonitorMode != previous.multiMonitorMode ||
        showBarInFullscreen != previous.showBarInFullscreen ||
        mediaOnlyFullscreen != previous.mediaOnlyFullscreen ||
        sidebarModeEnabled != previous.sidebarModeEnabled ||
        sidebarStateDefault != previous.sidebarStateDefault
    }

    private static func backupConfigFile(reason: String) {
        let fm = FileManager.default
        let src = configPath
        guard fm.fileExists(atPath: src.path) else { return }

        do {
            // Match the existing backup convention, e.g. `config.json.bak-20260214-170855`.
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = df.string(from: Date())
            let dst = configDirectory.appendingPathComponent("config.json.bak-\(stamp)")

            // If copy fails (e.g. already exists), keep going; the goal is not to block startup.
            try? fm.copyItem(at: src, to: dst)
            Log.config.notice("Backed up \(reason) config to: \(dst.path)")
        }
    }
}

// MARK: - Comparable clamping helper

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// One explicit bar scale, matched against the display's name as macOS reports it.
struct DisplayBarScale: Codable, Equatable, Sendable {
    var name: String
    var scale: Double
}

/// Decodes one hotkey entry, or nil when its command or shape is not understood.
private struct LossyHotkey: Decodable {
    let value: WindowCommandHotkey?

    init(from decoder: Decoder) throws {
        value = try? WindowCommandHotkey(from: decoder)
        if value == nil { Log.app.notice("Skipping an unknown window_command_hotkeys entry") }
    }
}

extension KeyedDecodingContainer {
    /// An optional setting whose stored value this version cannot read, such as an
    /// option added by a newer build or a typo, falls back to its default instead
    /// of failing the whole file. A failed file meant running on every default:
    /// hotkeys, layout and appearance all lost for one unknown value.
    func decodeIgnoringInvalid<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        do {
            return try decodeIfPresent(type, forKey: key)
        } catch {
            Log.config.error("Ignoring an unreadable config value for \(key.stringValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
