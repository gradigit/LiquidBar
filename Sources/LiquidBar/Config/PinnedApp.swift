import Foundation

/// The end of the bar that holds pinned apps (top or bottom on a vertical bar).
enum PinnedAppsSide: String, Codable, Sendable, CaseIterable {
    case left
    case right
}

/// One pin. An app can be pinned on several displays, once for each.
struct PinnedApp: Codable, Equatable, Sendable {
    var bundleId: String
    /// UUID of the display it was pinned on. Nil means the main display.
    var display: String?
    var allDisplays = false
    var showsLabel = false

    init(bundleId: String, display: String? = nil, allDisplays: Bool = false, showsLabel: Bool = false) {
        self.bundleId = bundleId
        self.display = display
        self.allDisplays = allDisplays
        self.showsLabel = showsLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        display = c.decodeIgnoringInvalid(String.self, forKey: .display)
        allDisplays = c.decodeIgnoringInvalid(Bool.self, forKey: .allDisplays) ?? false
        showsLabel = c.decodeIgnoringInvalid(Bool.self, forKey: .showsLabel) ?? false
    }
}

extension Config {
    /// `pinnedApps` is the plain list older versions and hand edits use. It decides which
    /// apps are pinned; `pins` adds where and how.
    mutating func reconcilePins() {
        let listed = Set(pinnedApps)
        var seen = Set<String>()
        pins = pins.filter { pin in
            listed.contains(pin.bundleId)
                && seen.insert(pin.bundleId + "|" + (pin.allDisplays ? "*" : pin.display ?? "")).inserted
        }
        let known = Set(pins.map(\.bundleId))
        pins += pinnedApps.filter { !known.contains($0) }.map { PinnedApp(bundleId: $0) }
    }

    private mutating func updatePinnedAppList() {
        var seen = Set<String>()
        pinnedApps = pins.map(\.bundleId).filter { seen.insert($0).inserted }
    }

    mutating func pin(_ bundleId: String, on display: String?) {
        guard !pins.contains(where: { $0.bundleId == bundleId && ($0.allDisplays || $0.display == display) }) else { return }
        pins.append(PinnedApp(bundleId: bundleId, display: display))
        updatePinnedAppList()
    }

    mutating func unpin(_ pin: PinnedApp) {
        pins.removeAll { $0 == pin }
        updatePinnedAppList()
    }

    mutating func toggleLabel(of pin: PinnedApp) {
        guard let index = pins.firstIndex(of: pin) else { return }
        pins[index].showsLabel.toggle()
    }

    /// Showing a pin everywhere replaces the app's pins on single displays. Turning it off
    /// leaves the pin on the display where that was chosen.
    mutating func toggleAllDisplays(of pin: PinnedApp, from display: String?) {
        guard let index = pins.firstIndex(of: pin) else { return }
        var changed = pin
        changed.allDisplays.toggle()
        changed.display = display
        pins[index] = changed
        if changed.allDisplays { pins.removeAll { $0.bundleId == pin.bundleId && $0 != changed } }
    }

    mutating func clearPins() {
        pins = []
        pinnedApps = []
        pinnedAppOrder = [:]
    }
}
