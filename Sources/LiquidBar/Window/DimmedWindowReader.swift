import ApplicationServices
import CoreGraphics
import Foundation

/// Finds hidden and minimized windows without holding up the bar.
///
/// WindowServer lists every off-screen surface, including other desktops,
/// background tabs and app helpers, and cannot say which is which. Only the app
/// can, and an app may take a long time to answer, so asking happens off the main
/// thread.
enum DimmedWindowReader {
    struct Reading: Sendable {
        /// Off-screen surfaces big enough to be windows.
        let surfaces: [WindowServerSurface]
        /// What each surface's app said about its windows; empty if it did not answer.
        let answers: [pid_t: [WindowManager.AXWindowSnapshot]]
        /// Every normal window that exists, on any desktop.
        var windows: [UInt32: WindowServerSurface] = [:]
        /// Whether each full-screen window known to the bar still is.
        var fullscreen: [UInt32: Bool] = [:]
    }

    /// Long enough for a busy app; nothing visible waits for it.
    private static let messagingTimeout: Float = 0.4
    /// For the one question asked on the main thread. See `minimized(among:pid:)`.
    private static let quickTimeout: Float = 0.03

    static func read(excluding pid: pid_t = getpid()) -> Reading? {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let rows = WindowServerSurface.rows(options),
              !rows.isEmpty else { return nil }
        let normal = rows.compactMap(WindowServerSurface.normalLayer)
        let surfaces = normal.filter {
            !$0.isOnscreen && $0.pid != pid && mayBeWindow($0)
        }
        var answers: [pid_t: [WindowManager.AXWindowSnapshot]] = [:]
        for surface in surfaces where answers[surface.pid] == nil {
            answers[surface.pid] = WindowManager.axWindowSnapshots(pid: surface.pid, timeout: messagingTimeout)
        }
        return Reading(surfaces: surfaces, answers: answers,
                       windows: Dictionary(normal.map { ($0.windowId, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Skips the slivers and blank strips apps keep off screen, so an app that has
    /// nothing else is never asked.
    static func mayBeWindow(_ surface: WindowServerSurface) -> Bool {
        surface.frame.width >= 60 && surface.frame.height >= 40
    }

    /// Which of these windows, just gone from the screen, their app has minimized.
    /// Nil when it does not say in time, which is usual: an app does not answer
    /// while it plays the minimize animation.
    ///
    /// Asked on the main thread so a minimized window dims in place instead of
    /// leaving the bar and coming back. It is one short question to one app.
    static func minimized(among ids: Set<UInt32>, pid: pid_t) -> Set<UInt32>? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, quickTimeout)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        if status == .cannotComplete { return nil }
        var found = Set<UInt32>()
        for window in value as? [AXUIElement] ?? [] {
            guard let id = AccessibilityService.axWindowId(window), ids.contains(id) else { continue }
            AXUIElementSetMessagingTimeout(window, quickTimeout)
            var minimized: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            if status == .cannotComplete { return nil }
            if minimized as? Bool == true { found.insert(id) }
        }
        return found
    }

    /// The windows to ask about at once: gone since the last look, all from one app,
    /// with nothing new on screen. Anything else is a desktop switch or a tab change.
    static func vanished(
        previous: [UInt32: pid_t], current: Set<UInt32>
    ) -> (ids: Set<UInt32>, pid: pid_t)? {
        let gone = previous.filter { !current.contains($0.key) }
        guard let pid = gone.first?.value, gone.allSatisfy({ $0.value == pid }),
              current.allSatisfy({ previous[$0] != nil }) else { return nil }
        return (Set(gone.keys), pid)
    }
}
