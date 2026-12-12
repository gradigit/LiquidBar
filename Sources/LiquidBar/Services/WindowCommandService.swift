import AppKit
import ApplicationServices

/// Runs window commands (snap, maximize, send to display) on the focused window. It owns
/// the hotkey bindings but takes commands from any caller, so a later command palette or AI
/// layer can call `perform(_:)` directly.
@MainActor
final class WindowCommandService {
    enum Outcome: Equatable {
        case moved(CGRect)
        case accessibilityNotTrusted
        case noFocusedWindow
        case noDisplay
        case noTargetDisplay
        case frameUnreadable
    }

    /// What the last command did, for repeat-press cycling. A press counts as a repeat when
    /// it is the same command on the same window and the window still has the exact frame
    /// read back after the last command (Rectangle's rule).
    struct LastAction {
        let command: WindowCommand
        let element: AXUIElement
        let frame: CGRect
        let repeatIndex: Int
    }

    private let placementBoundsProvider: () -> [CGDirectDisplayID: CGRect]
    private let configProvider: () -> Config
    private var registry: HotkeyRegistry?
    private var lastAction: LastAction?

    /// Bindings that failed to register on the last `configure`, by command name.
    private(set) var hotkeyFailures: [String: OSStatus] = [:]

    init(
        placementBoundsProvider: @escaping () -> [CGDirectDisplayID: CGRect],
        configProvider: @escaping () -> Config
    ) {
        self.placementBoundsProvider = placementBoundsProvider
        self.configProvider = configProvider
    }

    func configure(with config: Config) {
        guard config.windowCommandsEnabled else {
            registry?.unregisterAll()
            hotkeyFailures = [:]
            lastAction = nil
            return
        }
        if registry == nil {
            registry = HotkeyRegistry { [weak self] name in
                MainActor.assumeIsolated {
                    guard let command = WindowCommand(rawValue: name) else { return }
                    self?.perform(command)
                }
            }
        }
        let bindings = Self.bindings(from: config.windowCommandHotkeys)
        hotkeyFailures = registry?.setBindings(bindings) ?? [:]
    }

    /// Valid bindings, first one per command; unparsable shortcuts are skipped and logged.
    nonisolated static func bindings(from hotkeys: [WindowCommandHotkey]) -> [HotkeyRegistry.Binding] {
        var seen = Set<WindowCommand>()
        return hotkeys.compactMap { hotkey in
            guard seen.insert(hotkey.command).inserted else { return nil }
            guard let shortcut = HotkeyShortcut.parse(hotkey.shortcut) else {
                Log.ui.error("Invalid window command hotkey \(hotkey.shortcut, privacy: .public) for \(hotkey.command.rawValue, privacy: .public)")
                return nil
            }
            return HotkeyRegistry.Binding(name: hotkey.command.rawValue, shortcut: shortcut)
        }
    }

    @discardableResult
    func perform(_ command: WindowCommand) -> Outcome {
        let start = CACurrentMediaTime()
        let outcome = run(command)
        let elapsedMs = (CACurrentMediaTime() - start) * 1000
        Log.event.info("Window command \(command.rawValue, privacy: .public) outcome=\(String(describing: outcome), privacy: .public) ms=\(elapsedMs, format: .fixed(precision: 1))")
        PerformanceMonitor.shared.recordDiagnosticSnapshot("window_command", minIntervalSeconds: 0) {
            "command=\(command.rawValue) ms=\(String(format: "%.1f", elapsedMs)) outcome=\(outcome)"
        }
        return outcome
    }

    private func run(_ command: WindowCommand) -> Outcome {
        guard AXIsProcessTrusted() else { return .accessibilityNotTrusted }
        guard let focused = AccessibilityService.focusedWindowForCommand() else { return .noFocusedWindow }
        guard let current = AccessibilityService.axFrame(of: focused.element) else { return .frameUnreadable }

        let displays = DisplayNumbering.currentDisplays()
        guard let source = DisplayNumbering.displayContaining(current, displays: displays) else { return .noDisplay }
        let placement = placementBoundsProvider()
        guard let sourceBounds = bounds(for: source.displayId, placement: placement) else { return .noDisplay }

        let target: CGRect
        var repeatIndex = 0
        if let direction = command.sendDirection {
            let config = configProvider()
            let numbers = DisplayNumbering.resolveNumbers(
                displays: displays,
                assignments: config.displayNumberAssignments
            )
            guard let targetId = DisplayNumbering.sendTarget(
                from: source.displayId,
                direction: direction,
                displays: displays,
                numbers: numbers,
                rules: config.displaySendRules
            ), let targetBounds = bounds(for: targetId, placement: placement) else {
                return .noTargetDisplay
            }
            target = WindowCommandGeometry.transferredFrame(current, from: sourceBounds, to: targetBounds)
        } else {
            repeatIndex = Self.repeatIndex(
                for: command,
                element: focused.element,
                currentFrame: current,
                lastAction: lastAction
            )
            guard let frame = WindowCommandGeometry.targetFrame(
                for: command,
                in: sourceBounds,
                repeatIndex: repeatIndex
            ) else {
                return .noDisplay
            }
            target = frame
        }

        let achieved = AccessibilityService.setAXFrameForCommand(
            focused.element,
            pid: focused.pid,
            frame: target
        ) ?? target
        lastAction = LastAction(
            command: command,
            element: focused.element,
            frame: achieved,
            repeatIndex: repeatIndex
        )
        return .moved(achieved)
    }

    nonisolated static func repeatIndex(
        for command: WindowCommand,
        element: AXUIElement,
        currentFrame: CGRect,
        lastAction: LastAction?
    ) -> Int {
        guard command.cycles,
              let lastAction,
              lastAction.command == command,
              CFEqual(lastAction.element, element),
              WindowCommandGeometry.framesMatch(lastAction.frame, currentFrame) else {
            return 0
        }
        return lastAction.repeatIndex + 1
    }

    private func bounds(
        for displayId: CGDirectDisplayID,
        placement: [CGDirectDisplayID: CGRect]
    ) -> CGRect? {
        placement[displayId] ?? AccessibilityService.visibleBoundsForCommand(displayId: displayId)
    }
}
