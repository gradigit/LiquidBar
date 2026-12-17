import AppKit

typealias WorkspaceSlot = AccessibilityService.RestorableWindowSnapshot

extension WorkspaceSlot {
    // Never persist titles, paths or document contents.
    @MainActor static func capture() -> [Self] {
        let displays = DisplayNumbering.currentDisplays()
        return AccessibilityService.captureRestorableWindowSnapshots(
            displayUUIDByDisplayId: Dictionary(uniqueKeysWithValues: displays.map { ($0.displayId, $0.uuid) }),
            displayBoundsByUUID: Dictionary(displays.map { ($0.uuid, $0.frame) }, uniquingKeysWith: { a, _ in a })
        ).compactMap { window in
            guard !window.bundleId.isEmpty else { return nil }
            return window.identified(by: window)
        }
    }

    func identified(by live: Self) -> Self {
        Self(pid: live.pid, bundleId: bundleId, windowId: live.windowId, title: "",
             frame: frame, displayUUID: displayUUID, displayFrame: displayFrame)
    }

    static func matches(_ saved: [Self], live: [Self], exactOnly: Bool) -> [(target: Self, previous: Self)] {
        let apps = Dictionary(grouping: live, by: \.bundleId)
        let counts = Dictionary(grouping: saved, by: \.bundleId)
        return saved.compactMap { slot in
            guard let candidates = apps[slot.bundleId] else { return nil }
            let exact = candidates.first { $0.pid == slot.pid && $0.windowId == slot.windowId }
            let unique = !exactOnly && candidates.count == 1 && counts[slot.bundleId]?.count == 1
            guard let match = exact ?? (unique ? candidates.first : nil) else { return nil }
            return (slot.identified(by: match), match)
        }
    }

    @MainActor static func restore(_ slots: [Self], placement: [CGDirectDisplayID: CGRect], exactOnly: Bool = false)
        -> (previous: [Self], success: Bool, message: String, remaining: [Self]) {
        var bounds: [String: CGRect] = [:], clamps: [String: CGRect] = [:]
        for display in DisplayNumbering.currentDisplays() {
            bounds[display.uuid] = display.frame
            clamps[display.uuid] = placement[display.displayId] ?? AccessibilityService.visibleBoundsForCommand(displayId: display.displayId)
        }
        let pairs = matches(slots, live: capture(), exactOnly: exactOnly).filter { bounds[$0.target.displayUUID] != nil }
        let result = AccessibilityService.restoreWindowFrames(pairs.map(\.target), activeDisplayBoundsByUUID: bounds,
            clampBoundsByUUID: clamps, allowCrossProcessFallback: false)
        let count = result.restoredWindowCount + (result.outcomeCounts[.alreadyAtTarget] ?? 0)
        let previous = pairs.compactMap { pair -> Self? in
            guard result.completedSnapshots.contains(pair.target),
                  let goal = AccessibilityService.windowLayoutRestoreTargetFrame(for: pair.target,
                    activeDisplayBoundsByUUID: bounds, clampBoundsByUUID: clamps),
                  !AccessibilityService.framesAreClose(pair.previous.frame, goal, tolerance: 3) else { return nil }
            return pair.previous
        }
        // Matched windows that did not reach their frame can be retried. Unmatched ones are gone.
        let remaining = pairs.map(\.target).filter { !result.completedSnapshots.contains($0) }
        return (previous, count > 0, L10n.tr("%d of %d windows in place", count, slots.count), remaining)
    }
}

struct ZoneLayout: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    /// Zones in 1/10_000 of the placement area, top-left origin on each display.
    var zones: [ZoneRect]
    var gap: Int = 8
    /// Within this distance of a shared border the window spans both zones (FancyZones default 20).
    var sensitivity: Int = 20
    var windows: [WorkspaceSlot] = []

    init(id: UUID = UUID(), name: String, zones: [ZoneRect], gap: Int = 8, sensitivity: Int = 20,
         windows: [WorkspaceSlot] = []) {
        self.id = id; self.name = name; self.zones = zones; self.gap = gap
        self.sensitivity = sensitivity; self.windows = windows
    }

    /// Layouts saved before percentages used a 10×10 cell grid.
    init(name: String, cells: [CGRect]) {
        self.init(name: name, zones: Self.zones(fromCells: cells))
    }

    static let halves = ZoneEditing.columns(2)
    static let sidebar = ZoneEditing.sidecar

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (0...32).contains(gap)
            && (0...60).contains(sensitivity) && ZoneEditing.isValid(zones)
    }

    func frames(in area: CGRect, padded: Bool) -> [CGRect] {
        ZoneGeometry.frames(zones, in: area, spacing: padded ? CGFloat(gap) : 0)
    }

    private enum CodingKeys: String, CodingKey { case id, name, zones, cells, gap, sensitivity, windows }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        if let zones = try c.decodeIfPresent([ZoneRect].self, forKey: .zones) {
            self.zones = zones
        } else {
            zones = Self.zones(fromCells: try c.decode([CGRect].self, forKey: .cells))
        }
        gap = try c.decodeIfPresent(Int.self, forKey: .gap) ?? 8
        sensitivity = try c.decodeIfPresent(Int.self, forKey: .sensitivity) ?? 20
        windows = try c.decodeIfPresent([WorkspaceSlot].self, forKey: .windows) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(zones, forKey: .zones)
        // Older builds read only `cells`. Keep a 10×10 approximation for rollback.
        try c.encode(Self.cells(fromZones: zones), forKey: .cells)
        try c.encode(gap, forKey: .gap)
        try c.encode(sensitivity, forKey: .sensitivity)
        try c.encode(windows, forKey: .windows)
    }

    static func zones(fromCells cells: [CGRect]) -> [ZoneRect] {
        ZoneEditing.ordered(cells.map {
            ZoneRect(Int($0.minX * 1_000), Int($0.minY * 1_000), Int($0.maxX * 1_000), Int($0.maxY * 1_000))
        })
    }

    static func cells(fromZones zones: [ZoneRect]) -> [CGRect] {
        func cell(_ v: Int) -> CGFloat { CGFloat((Double(v) / 1_000).rounded()) }
        var used: [CGRect] = []
        for zone in zones {
            let rect = CGRect(x: cell(zone.x0), y: cell(zone.y0),
                              width: cell(zone.x1) - cell(zone.x0), height: cell(zone.y1) - cell(zone.y0))
            if rect.width >= 1, rect.height >= 1, !used.contains(where: { $0.intersects(rect) }) { used.append(rect) }
        }
        return used
    }
}

struct WorkspaceLibrary: Codable {
    var layouts = [ZoneLayout(name: "Halves", zones: ZoneLayout.halves),
                   ZoneLayout(name: "Sidecar", zones: ZoneLayout.sidebar)]
    var selected = 0
    var enabled = true
    var assignments: [String: UUID]?
    var names: [String: String]?
    /// Superseded by the config's show_desktop_badge. Kept so older files still decode.
    var showBadge: Bool?

    static var file: URL { Config.configDirectory.appendingPathComponent("workspaces.json") }
    static func load() throws -> Self {
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard value.layouts.indices.contains(value.selected), value.layouts.allSatisfy(\.valid)
        else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
    func save() throws {
        guard layouts.indices.contains(selected), layouts.allSatisfy(\.valid) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: Config.configDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}

enum WorkspaceLaunch {
    static func missing(_ slots: [WorkspaceSlot], running: Set<String>, displays: Set<String>) -> [String] {
        var seen = running
        return slots.compactMap { slot in
            guard displays.contains(slot.displayUUID), !slot.bundleId.isEmpty,
                  seen.insert(slot.bundleId).inserted else { return nil }
            return slot.bundleId
        }
    }

    /// Only called for an explicit restore. Never reopen documents or request a second instance.
    @MainActor static func openMissing(_ slots: [WorkspaceSlot]) async throws -> Int {
        let workspace = NSWorkspace.shared
        let ids = missing(slots, running: Set(workspace.runningApplications.compactMap(\.bundleIdentifier)),
                          displays: Set(DisplayNumbering.currentDisplays().map(\.uuid)))
        var pending = Set<String>()
        var failed = 0
        for id in ids {
            try Task.checkCancellation()
            guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { continue }
            guard let url = workspace.urlForApplication(withBundleIdentifier: id),
                  Bundle(url: url)?.bundleIdentifier == id else { failed += 1; continue }
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.createsNewApplicationInstance = false
            do {
                _ = try await workspace.openApplication(at: url, configuration: options)
                pending.insert(id)
            } catch { failed += 1 }
        }
        // Launch completion often precedes the first on-screen window.
        for delay in [150, 300, 600, 1000, 1500] where !pending.isEmpty {
            try await Task.sleep(for: .milliseconds(delay))
            pending.subtract(WorkspaceSlot.capture().map(\.bundleId))
        }
        return failed + pending.count
    }
}
