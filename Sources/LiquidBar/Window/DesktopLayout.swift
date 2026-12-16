import AppKit

/// Display UUID stays separate from the Space identity even when displays share Spaces.
struct DesktopLayout: Equatable, Sendable {
    let display: String
    let displayName: String
    let spaces: [String]
    let current: String?
    var isNativeFullscreen = false

    func inheritingDesktop(from previous: Self?) -> Self {
        guard isNativeFullscreen, let previous, display == previous.display,
              let prior = previous.current, spaces.contains(prior) else { return self }
        return Self(display: display, displayName: displayName, spaces: spaces,
                    current: prior, isNativeFullscreen: true)
    }

    var key: String { current.map { display + "/" + $0 } ?? display }
    var number: Int? { current.flatMap { spaces.firstIndex(of: $0) }.map { $0 + 1 } }

    @MainActor static func read() -> [CGDirectDisplayID: Self] {
        // Undocumented preference schema. Do not infer a desktop from a stale or unknown ID.
        let config = UserDefaults.standard.persistentDomain(forName: "com.apple.spaces")?["SpacesDisplayConfiguration"] as? [String: Any]
        let data = config?["Management Data"] as? [String: Any]
        let monitors = data?["Monitors"] as? [[String: Any]] ?? []
        return resolve(displays: DisplayNumbering.currentDisplays(), monitors: monitors,
                       separate: NSScreen.screensHaveSeparateSpaces)
    }

    static func resolve(displays: [DisplayDescriptor], monitors: [[String: Any]], separate: Bool) -> [CGDirectDisplayID: Self] {
        func identity(_ entry: [String: Any]) -> String? {
            guard (entry["type"] as? NSNumber)?.intValue == 0 else { return nil }
            if let uuid = entry["uuid"] as? String, !uuid.isEmpty { return uuid.uppercased() }
            return ((entry["ManagedSpaceID"] ?? entry["id64"]) as? NSNumber)?.stringValue
        }
        var result: [CGDirectDisplayID: Self] = [:]
        let rows = monitors.filter { $0["Current Space"] != nil }
        let main = rows.first { ($0["Display Identifier"] as? String) == "Main" }
        for display in displays {
            let match = rows.first { ($0["Display Identifier"] as? String)?.uppercased() == display.uuid.uppercased() }
            let row = match ?? (display.isMain || !separate ? main : nil)
            let entries = row?["Spaces"] as? [[String: Any]] ?? []
            let spaces = entries.compactMap(identity)
            let info = row?["Current Space"] as? [String: Any]
            let active = info.flatMap(identity)
            result[display.displayId] = Self(display: display.uuid, displayName: display.name, spaces: spaces,
                current: active.flatMap { spaces.contains($0) ? $0 : nil },
                isNativeFullscreen: (info?["type"] as? NSNumber)?.intValue == 4)
        }
        return result
    }
}

extension WorkspaceLibrary {
    func layout(for desktop: DesktopLayout?) -> ZoneLayout {
        if let desktop {
            for key in [desktop.key, desktop.display] {
                if let id = assignments?[key], let layout = layouts.first(where: { $0.id == id }) { return layout }
            }
        }
        return layouts[selected]
    }

    func badge(for desktop: DesktopLayout) -> String {
        let title = String(layout(for: desktop).name.prefix(9))
        guard let number = desktop.number else { return "▦ " + title }
        let name = names?[desktop.key].map { String($0.prefix(6)) } ?? "\(number)/\(desktop.spaces.count)"
        return name + " · " + title
    }

    mutating func assign(_ id: UUID?, to key: String) {
        if assignments == nil { assignments = [:] }
        assignments?[key] = id
    }
}
