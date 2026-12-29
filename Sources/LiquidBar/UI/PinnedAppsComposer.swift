import CoreGraphics

/// Decides which display shows each pin, and in what order.
enum PinnedAppsComposer {
    struct Display: Equatable, Sendable {
        let id: CGDirectDisplayID
        let uuid: String?
    }

    /// A pin whose display is missing moves to the main display, after the pins already
    /// there, and goes back when its display returns: its saved display never changes.
    /// - Parameters:
    ///   - order: Bundle IDs per display UUID, as last dragged there.
    ///   - displays: Displays that have a bar.
    ///   - main: The main display, or any other when that one has no bar.
    static func placements(
        pins: [PinnedApp],
        order: [String: [String]],
        displays: [Display],
        main: CGDirectDisplayID
    ) -> [CGDirectDisplayID: [PinnedApp]] {
        guard !pins.isEmpty, let fallback = displays.first(where: { $0.id == main }) ?? displays.first else { return [:] }
        var result: [CGDirectDisplayID: [PinnedApp]] = [:]
        for display in displays {
            var shown = pins.filter { pin in
                pin.allDisplays
                    || (pin.display == nil ? display == fallback : pin.display == display.uuid)
            }
            if display == fallback {
                shown += pins.filter { pin in
                    !pin.allDisplays && pin.display != nil && !displays.contains { $0.uuid == pin.display }
                }
            }
            var seen = Set<String>()
            shown = shown.filter { seen.insert($0.bundleId).inserted }
            if let saved = display.uuid.flatMap({ order[$0] }), !saved.isEmpty {
                let rank = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
                shown = shown.enumerated().sorted {
                    (rank[$0.element.bundleId] ?? .max, $0.offset) < (rank[$1.element.bundleId] ?? .max, $1.offset)
                }.map(\.element)
            }
            if !shown.isEmpty { result[display.id] = shown }
        }
        return result
    }

    /// Which windows each pin has held, latest first, by `pinIdentity`. A pin keeps its
    /// window while others open, and finds it again after a visit to another desktop.
    typealias Held = [String: [UInt32]]

    /// Gives each pin one of its app's windows, or the app's group. The app's other windows
    /// stay ordinary items, so opening one never moves a pin.
    static func holdWindows(pins: [TaskbarItem], items: [TaskbarItem], anyDisplay: Bool, held: inout Held) -> [TaskbarItem] {
        pins.map { pin in
            guard let state = pin.pin, let key = pin.pinIdentity else { return pin }
            var windows: [(id: UInt32, item: TaskbarItem)] = []
            for item in items where item.bundleId == pin.bundleId && (anyDisplay || item.screenId == state.displayId) {
                switch item {
                case .window(let id, let bundle, let title, let app, let hidden, let minimized, let screen, _):
                    windows.append((id.raw, .window(id: id, bundleId: bundle, title: title, appName: app, isHidden: hidden,
                                                    isMinimized: minimized, screenId: screen, pin: state)))
                case .appGroup(let bundle, let app, let count, let ids, let hidden, let minimized, let screen, _):
                    return .appGroup(bundleId: bundle, appName: app, windowCount: count, windows: ids, isHidden: hidden,
                                     isMinimized: minimized, screenId: screen, pin: state)
                default: break
                }
            }
            guard let first = windows.first else { return pin }
            let known = held[key] ?? []
            let choice = known.lazy.compactMap { id in windows.first { $0.id == id } }.first ?? first
            if known.first != choice.id { held[key] = Array(([choice.id] + known.filter { $0 != choice.id }).prefix(8)) }
            return choice.item
        }
    }

    /// A tab that comes to the front takes over from the tab it covers.
    static func follow(shown: UInt32, hidden: UInt32, in held: inout Held) {
        for (key, ids) in held where ids.first == hidden {
            held[key] = Array(([shown] + ids.filter { $0 != shown }).prefix(8))
        }
    }

    /// Puts pins at their end of the bar. A launcher button stays outermost on the left and
    /// system readings outermost on the right.
    static func compose(
        launchers: [TaskbarItem],
        pins: [TaskbarItem],
        items: [TaskbarItem],
        trailing: [TaskbarItem],
        side: PinnedAppsSide
    ) -> [TaskbarItem] {
        guard !pins.isEmpty else { return launchers + items + trailing }
        return side == .left
            ? launchers + pins + items + trailing
            : launchers + items + pins + trailing
    }
}
