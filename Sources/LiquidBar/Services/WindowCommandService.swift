import AppKit
import ApplicationServices

/// Runs window commands (snap, maximize, send to display) on the focused window. It owns
/// the hotkey bindings but takes commands from any caller, so a later command palette or AI
/// layer can call `perform(_:)` directly.
@MainActor
final class WindowCommandService {
    enum Outcome: Equatable {
        case moved(CGRect)
        case nothingToUndo, restoredWorkspace, failed
        case accessibilityNotTrusted
        case noFocusedWindow
        case noDisplay
        case noTargetDisplay
        case frameUnreadable
    }

    /// What the last command did, for repeat-press cycling. A press counts as a repeat when
    /// it is the same command on the same window and the window still has the exact frame
    /// read back after the last command (Rectangle's rule), or the frame that was asked for:
    /// some apps resize after answering, so the read-back can be stale.
    struct LastAction {
        let command: WindowCommand
        let element: AXUIElement
        let frame: CGRect
        let target: CGRect
        let repeatIndex: Int
    }

    /// Called with the window ID after a command places a window, so a layout restore
    /// still in progress does not move it again.
    var onPlaced: ((UInt32) -> Void)?

    private func notePlaced(_ element: AXUIElement) {
        guard let onPlaced, let id = AccessibilityService.axWindowId(element) else { return }
        onPlaced(id)
    }

    private let placementBoundsProvider: () -> [CGDirectDisplayID: CGRect]
    private let configProvider: () -> Config
    private var registry: HotkeyRegistry?
    private var lastAction: LastAction?
    private var cycleOrigin: CGRect?
    private enum Change {
        case window(AXUIElement, pid_t, CGRect)
        case workspace([WorkspaceSlot])
    }
    private var history: [Change] = []
    private(set) lazy var zones = ZoneDragController(bounds: placementBoundsProvider) { [weak self] element, pid, before, target in
        guard let self else { return }
        self.lastAction = nil
        if let actual = AccessibilityService.setAXFrameForCommand(
            element, pid: pid, frame: target, within: self.placementArea(containing: target)),
           !WindowCommandGeometry.framesMatch(before, actual) {
            self.remember(.window(element, pid, before))
        }
    }

    private func remember(_ change: Change) {
        if history.count >= 32 { history.removeFirst() }
        history.append(change)
    }

    func showWorkspaces() {
        zones.showEditor { [weak self] slots in
            guard let self else { return "Window commands unavailable" }
            let result = WorkspaceSlot.restore(slots, placement: self.placementBoundsProvider())
            self.lastAction = nil
            if !result.previous.isEmpty { self.remember(.workspace(result.previous)) }
            return result.message
        }
    }

    nonisolated static func isRestorable(_ frame: CGRect, on displays: [CGRect]) -> Bool {
        displays.contains { $0.intersects(frame) }
    }

    private func undo() -> Outcome {
        lastAction = nil
        while let change = history.popLast() {
            switch change {
            case let .window(element, pid, frame):
                // A closed window, or a frame on a display that is no longer connected,
                // can never be restored. Skip it so older entries stay reachable.
                guard AccessibilityService.axFrame(of: element) != nil,
                      Self.isRestorable(frame, on: DisplayNumbering.currentDisplays().map(\.frame)) else { continue }
                guard let actual = AccessibilityService.setAXFrameForCommand(element, pid: pid, frame: frame)
                else { remember(change); return .failed }
                notePlaced(element)
                return .moved(actual)
            case let .workspace(slots):
                let result = WorkspaceSlot.restore(slots, placement: placementBoundsProvider(), exactOnly: true)
                if !result.remaining.isEmpty { remember(.workspace(result.remaining)) }
                return result.success && result.remaining.isEmpty ? .restoredWorkspace : .failed
            }
        }
        return .nothingToUndo
    }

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
        zones.recordMove = { [weak self] element, pid, before in self?.remember(.window(element, pid, before)) }
        guard config.windowCommandsEnabled else {
            zones.stop()
            history.removeAll()
            registry?.unregisterAll()
            hotkeyFailures = [:]
            lastAction = nil
            return
        }
        zones.start()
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
        if command == .undo { return undo() }
        guard let focused = AccessibilityService.focusedWindowForCommand() else { return .noFocusedWindow }
        guard let current = AccessibilityService.axFrame(of: focused.element) else { return .frameUnreadable }

        let displays = DisplayNumbering.currentDisplays()
        guard let source = DisplayNumbering.displayContaining(current, displays: displays) else { return .noDisplay }
        let placement = placementBoundsProvider()
        guard let sourceBounds = bounds(for: source.displayId, placement: placement) else { return .noDisplay }

        let target: CGRect
        var area = sourceBounds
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
            area = targetBounds
            target = WindowCommandGeometry.transferredFrame(current, from: sourceBounds, to: targetBounds)
        } else {
            repeatIndex = Self.repeatIndex(
                for: command,
                element: focused.element,
                currentFrame: current,
                lastAction: lastAction
            )
            if repeatIndex == 0 { cycleOrigin = current }
            guard let frame = WindowCommandGeometry.targetFrame(
                for: command,
                in: sourceBounds,
                repeatIndex: repeatIndex,
                original: cycleOrigin
            ) else {
                return .noDisplay
            }
            target = frame
        }

        guard let achieved = AccessibilityService.setAXFrameForCommand(
            focused.element,
            pid: focused.pid,
            frame: target,
            within: area
        ) else { return .failed }
        notePlaced(focused.element)
        if !WindowCommandGeometry.framesMatch(achieved, current) {
            remember(.window(focused.element, focused.pid, current))
        }
        lastAction = LastAction(
            command: command,
            element: focused.element,
            frame: achieved,
            target: target,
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
              WindowCommandGeometry.framesMatch(lastAction.frame, currentFrame)
                || WindowCommandGeometry.framesMatch(lastAction.target, currentFrame) else {
            return 0
        }
        return lastAction.repeatIndex + 1
    }

    private func placementArea(containing frame: CGRect) -> CGRect? {
        DisplayNumbering.displayContaining(frame, displays: DisplayNumbering.currentDisplays())
            .flatMap { bounds(for: $0.displayId, placement: placementBoundsProvider()) }
    }

    private func bounds(
        for displayId: CGDirectDisplayID,
        placement: [CGDirectDisplayID: CGRect]
    ) -> CGRect? {
        placement[displayId] ?? AccessibilityService.visibleBoundsForCommand(displayId: displayId)
    }
}
