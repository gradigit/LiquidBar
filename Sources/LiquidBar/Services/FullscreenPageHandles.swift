import ApplicationServices
import Foundation

/// Accessibility handles of full-screen windows, taken while they are on screen. An app
/// usually leaves windows on other desktops out of its list, and picking the closest
/// match there could raise or close a different window. The same handle answers whether
/// the window is still full screen. All questions are asked off the main thread.
final class FullscreenPageHandles: @unchecked Sendable {
    static let shared = FullscreenPageHandles()

    private struct Entry {
        let pid: pid_t
        var element: AXUIElement?
        /// What the app last said. Nil until it answers.
        var isFullscreen: Bool?
        var attempts = 0
        var triedAt: CFAbsoluteTime = -.infinity
        var isAsking = false
    }
    typealias Answer = (element: AXUIElement, isFullscreen: Bool?)
    private let lock = NSLock()
    private var entries: [UInt32: Entry] = [:]
    private var pages: Set<UInt32> = []
    private let find: @Sendable (pid_t, UInt32) -> Answer?
    private let ask: @Sendable (AXUIElement) -> Bool?

    init(find: @escaping @Sendable (pid_t, UInt32) -> Answer? = FullscreenPageHandles.liveFind,
         ask: @escaping @Sendable (AXUIElement) -> Bool? = FullscreenPageHandles.liveAsk) {
        self.find = find
        self.ask = ask
    }

    /// `visible` are on-screen windows that are, or by their shape could be, full screen.
    /// `pages` are those known to be. Asks a few times at most until the app says yes.
    func track(_ visible: [UInt32: pid_t], pages: Set<UInt32>, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        let wanted: [(UInt32, pid_t)] = lock.withLock {
            self.pages = pages
            entries = entries.filter { pages.contains($0.key) || visible[$0.key] == $0.value.pid }
            return visible.compactMap { id, pid in
                var entry = entries[id] ?? Entry(pid: pid)
                guard entry.element == nil || entry.isFullscreen != true,
                      !entry.isAsking, entry.attempts < 10, now - entry.triedAt >= 1 else { return nil }
                entry.isAsking = true
                entry.attempts += 1
                entry.triedAt = now
                entries[id] = entry
                return (id, pid)
            }
        }
        guard !wanted.isEmpty else { return }
        Task.detached(priority: .utility) { [self] in
            for (id, pid) in wanted {
                let answer = find(pid, id)
                lock.withLock {
                    guard entries[id]?.pid == pid else { return }
                    entries[id]?.isAsking = false
                    guard let answer else { return }
                    entries[id]?.element = answer.element
                    entries[id]?.isFullscreen = answer.isFullscreen
                }
            }
        }
    }

    /// A window can go full screen without changing size, so ask again after a switch.
    func noteSpaceChange() {
        lock.withLock { for id in entries.keys { entries[id]?.attempts = 0 } }
    }

    var isEmpty: Bool { lock.withLock { entries.isEmpty } }
    var confirmed: Set<UInt32> { lock.withLock { Set(entries.filter { $0.value.isFullscreen == true }.keys) } }
    func isPage(_ id: UInt32) -> Bool { lock.withLock { pages.contains(id) } }
    func handle(_ id: UInt32) -> AXUIElement? { lock.withLock { entries[id]?.element } }

    /// Whether each known page still is full screen, on whatever desktop. Those whose app
    /// does not answer are left out. Blocks, so only for the background read.
    func currentStates() -> [UInt32: Bool] {
        let known = lock.withLock { entries.filter { pages.contains($0.key) }.compactMapValues(\.element) }
        var result: [UInt32: Bool] = [:]
        for (id, element) in known {
            guard let state = ask(element) else { continue }
            result[id] = state
            lock.withLock { entries[id]?.isFullscreen = state }
        }
        return result
    }

    private static let liveFind: @Sendable (pid_t, UInt32) -> Answer? = { pid, id in
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let window = (list as? [AXUIElement])?.first(where: { AccessibilityService.axWindowId($0) == id }) else { return nil }
        return (window, liveAsk(window))
    }

    private static let liveAsk: @Sendable (AXUIElement) -> Bool? = { window in
        AXUIElementSetMessagingTimeout(window, 0.4)
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) {
        case .success: return value as? Bool
        // Closed, even if the app keeps the window around.
        case .invalidUIElement: return false
        default: return nil
        }
    }
}
