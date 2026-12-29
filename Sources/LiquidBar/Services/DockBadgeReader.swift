import AppKit
import ApplicationServices

/// Reads the unread badge the Dock shows for an app. The Dock does not announce changes,
/// so this is asked now and then, for pinned apps only, off the main thread. It works with
/// the Dock hidden, and an app whose badge is off in System Settings has none here either.
final class DockBadgeReader: @unchecked Sendable {
    private static let timeout: Float = 0.25
    /// A running app can be missing from the Dock. Do not search for it on every read.
    private static let searchInterval: CFAbsoluteTime = 30

    private let queue = DispatchQueue(label: "com.gradigit.LiquidBar.dock-badges", qos: .utility)
    // Used on `queue` only.
    private var dockPid: pid_t = 0
    private var tiles: [String: AXUIElement] = [:]
    private var searched: Set<String> = []
    private var searchedAt: CFAbsoluteTime = 0

    /// Calls back with badges by bundle ID, or nil when the Dock is too busy to say.
    func read(_ bundleIds: Set<String>, dockPid pid: pid_t, completion: @escaping @MainActor ([String: String]?) -> Void) {
        queue.async { [self] in
            let badges = badges(for: bundleIds, pid: pid)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(badges) } }
        }
    }

    private func badges(for bundleIds: Set<String>, pid: pid_t) -> [String: String]? {
        if pid != dockPid {
            dockPid = pid
            tiles = [:]
            searchedAt = 0
        }
        var badges: [String: String] = [:]
        var missing = Set<String>()
        for id in bundleIds {
            guard let tile = tiles[id] else { missing.insert(id); continue }
            var value: AnyObject?
            switch AXUIElementCopyAttributeValue(tile, "AXStatusLabel" as CFString, &value) {
            case .invalidUIElement:
                tiles[id] = nil
                missing.insert(id)
                searchedAt = 0
            case .cannotComplete:
                return nil
            default:
                if let text = value as? String, !text.isEmpty { badges[id] = text }
            }
        }
        let now = CFAbsoluteTimeGetCurrent()
        guard !missing.isEmpty, !missing.isSubset(of: searched) || now - searchedAt >= Self.searchInterval else { return badges }
        searched = missing
        searchedAt = now
        findTiles(for: missing)
        for id in missing {
            if let tile = tiles[id], let text = Self.value(tile, "AXStatusLabel") as? String, !text.isEmpty { badges[id] = text }
        }
        return badges
    }

    private func findTiles(for bundleIds: Set<String>) {
        let dock = AXUIElementCreateApplication(dockPid)
        AXUIElementSetMessagingTimeout(dock, Self.timeout)
        for list in Self.value(dock, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            AXUIElementSetMessagingTimeout(list, Self.timeout)
            for tile in Self.value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                AXUIElementSetMessagingTimeout(tile, Self.timeout)
                guard Self.value(tile, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
                      let url = Self.value(tile, kAXURLAttribute) as? URL,
                      let id = Bundle(url: url)?.bundleIdentifier, bundleIds.contains(id) else { continue }
                tiles[id] = tile
            }
        }
    }

    private static func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// What a small badge has room for: a count up to 99, or an empty string for a dot.
    static func shortText(_ badge: String) -> String {
        let digits = badge.filter(\.isNumber)
        guard digits.count == badge.filter({ !",. ".contains($0) }).count, let count = Int(digits) else { return "" }
        return count > 99 ? "99+" : String(count)
    }
}
