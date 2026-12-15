import AppKit
import CoreGraphics

/// A connected display as window commands and Settings see it. `frame` is in global
/// top-left coordinates (`CGDisplayBounds`).
struct DisplayDescriptor: Equatable, Sendable {
    let displayId: CGDirectDisplayID
    let uuid: String
    let name: String
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    let frame: CGRect
    let isBuiltin: Bool
    let isMain: Bool
}

/// The number a user gave a display in Settings, with what is needed to find that display
/// again. Two identical monitors share vendor and model and may report serial 0, and macOS
/// can hand them new or swapped UUIDs on reconnect, so the position relative to the
/// built-in display decides between them and the UUID only breaks ties.
struct DisplayNumberAssignment: Codable, Equatable, Sendable {
    var number: Int
    var uuid: String
    var name: String
    var vendor: UInt32
    var model: UInt32
    var serial: UInt32
    var offsetX: Double
    var offsetY: Double
}

/// Where "send left" and "send right" go from the display with this number. A missing
/// target falls back to the next display by position.
struct DisplaySendRule: Codable, Equatable, Sendable {
    var number: Int
    var left: Int?
    var right: Int?
}

enum DisplayNumbering {
    /// Extra cost for a UUID mismatch, in points of position difference. Small enough that
    /// position wins for identical monitors, large enough to break exact position ties.
    static let uuidMismatchCost: Double = 50

    /// Offsets are measured from the built-in display's origin, which stays put when
    /// externals come and go; without a built-in display, from the global origin.
    static func referenceOrigin(_ displays: [DisplayDescriptor]) -> CGPoint {
        displays.first(where: \.isBuiltin)?.frame.origin ?? .zero
    }

    /// Numbers for the connected displays: saved assignments first, then the remaining
    /// displays in default order (main display, then left to right) on unused numbers.
    static func resolveNumbers(
        displays: [DisplayDescriptor],
        assignments: [DisplayNumberAssignment]
    ) -> [CGDirectDisplayID: Int] {
        var result = bestAlignment(displays: displays, assignments: assignments).result
        var usedNumbers = Set(result.values)

        // Numbers saved for displays that are not connected stay reserved for them.
        usedNumbers.formUnion(assignments.map(\.number))
        var nextNumber = 1
        for display in defaultOrder(displays) where result[display.displayId] == nil {
            while usedNumbers.contains(nextNumber) { nextNumber += 1 }
            result[display.displayId] = nextNumber
            usedNumbers.insert(nextNumber)
        }
        return result
    }

    /// Saved matches for the connected displays, and the coordinate shift that lines the
    /// current offsets up with the saved ones. macOS re-bases global coordinates when the
    /// built-in display goes away, so the shift is nonzero while the lid is closed.
    static func bestAlignment(
        displays: [DisplayDescriptor],
        assignments: [DisplayNumberAssignment]
    ) -> (result: [CGDirectDisplayID: Int], shift: CGPoint) {
        let origin = referenceOrigin(displays)
        func compatible(_ display: DisplayDescriptor, _ assignment: DisplayNumberAssignment) -> Bool {
            guard display.vendor == assignment.vendor, display.model == assignment.model else { return false }
            return display.serial == 0 || assignment.serial == 0 || display.serial == assignment.serial
        }
        func offset(_ display: DisplayDescriptor) -> CGPoint {
            CGPoint(x: Double(display.frame.minX - origin.x), y: Double(display.frame.minY - origin.y))
        }
        // Greedy lowest-cost matching with every current position moved by `shift`.
        func match(shift: CGPoint) -> (result: [CGDirectDisplayID: Int], cost: Double) {
            var pairs: [(cost: Double, displayId: CGDirectDisplayID, number: Int)] = []
            for display in displays {
                for assignment in assignments where compatible(display, assignment) {
                    let dx = Double(offset(display).x + shift.x) - assignment.offsetX
                    let dy = Double(offset(display).y + shift.y) - assignment.offsetY
                    var cost = (dx * dx + dy * dy).squareRoot()
                    if display.uuid != assignment.uuid { cost += uuidMismatchCost }
                    pairs.append((cost, display.displayId, assignment.number))
                }
            }
            pairs.sort {
                if $0.cost != $1.cost { return $0.cost < $1.cost }
                if $0.number != $1.number { return $0.number < $1.number }
                return $0.displayId < $1.displayId
            }
            var result: [CGDirectDisplayID: Int] = [:]
            var used = Set<Int>()
            var total = 0.0
            for pair in pairs where result[pair.displayId] == nil && !used.contains(pair.number) {
                result[pair.displayId] = pair.number
                used.insert(pair.number)
                total += pair.cost
            }
            return (result, total)
        }
        // macOS re-bases global coordinates when the built-in display goes away (lid
        // closed), so saved offsets can all be off by one shift. Try the shifts that line
        // up each compatible pair and keep the one that matches most displays most closely.
        var shifts = [CGPoint.zero]
        for display in displays {
            for assignment in assignments where compatible(display, assignment) {
                shifts.append(CGPoint(x: assignment.offsetX - offset(display).x,
                                      y: assignment.offsetY - offset(display).y))
            }
        }
        var best = match(shift: .zero)
        var bestShift = CGPoint.zero
        for shift in shifts.dropFirst() {
            let candidate = match(shift: shift)
            if candidate.result.count > best.result.count
                || (candidate.result.count == best.result.count && candidate.cost < best.cost - 0.5) {
                best = candidate
                bestShift = shift
            }
        }
        return (best.result, bestShift)

    }

    /// Main display first, then left to right, then top to bottom.
    static func defaultOrder(_ displays: [DisplayDescriptor]) -> [DisplayDescriptor] {
        displays.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
            return $0.displayId < $1.displayId
        }
    }

    /// Assignments to save for the connected displays with the given numbers.
    /// `shift` moves the offsets into the frame of earlier saved assignments (see
    /// `bestAlignment`), so new and kept entries share one frame.
    static func assignments(
        displays: [DisplayDescriptor],
        numbers: [CGDirectDisplayID: Int],
        shift: CGPoint = .zero
    ) -> [DisplayNumberAssignment] {
        let origin = CGPoint(x: referenceOrigin(displays).x - shift.x, y: referenceOrigin(displays).y - shift.y)
        return displays.compactMap { display -> DisplayNumberAssignment? in
            guard let number = numbers[display.displayId] else { return nil }
            return DisplayNumberAssignment(
                number: number,
                uuid: display.uuid,
                name: display.name,
                vendor: display.vendor,
                model: display.model,
                serial: display.serial,
                offsetX: Double(display.frame.minX - origin.x),
                offsetY: Double(display.frame.minY - origin.y)
            )
        }
        .sorted { $0.number < $1.number }
    }

    /// The display a window on `sourceId` goes to. A rule for the source's number wins when
    /// its target is connected; otherwise displays are ordered by centre, left to right, and
    /// the move wraps around at the ends.
    static func sendTarget(
        from sourceId: CGDirectDisplayID,
        direction: DisplaySendDirection,
        displays: [DisplayDescriptor],
        numbers: [CGDirectDisplayID: Int],
        rules: [DisplaySendRule]
    ) -> CGDirectDisplayID? {
        guard displays.count > 1, displays.contains(where: { $0.displayId == sourceId }) else { return nil }
        if let sourceNumber = numbers[sourceId],
           let rule = rules.first(where: { $0.number == sourceNumber }),
           let targetNumber = direction == .left ? rule.left : rule.right,
           let target = numbers.first(where: { $0.value == targetNumber })?.key,
           target != sourceId,
           displays.contains(where: { $0.displayId == target }) {
            return target
        }
        return geometricNeighbor(of: sourceId, direction: direction, displays: displays)
    }

    static func geometricNeighbor(
        of sourceId: CGDirectDisplayID,
        direction: DisplaySendDirection,
        displays: [DisplayDescriptor]
    ) -> CGDirectDisplayID? {
        let ordered = displays.sorted {
            if $0.frame.midX != $1.frame.midX { return $0.frame.midX < $1.frame.midX }
            if $0.frame.midY != $1.frame.midY { return $0.frame.midY < $1.frame.midY }
            return $0.displayId < $1.displayId
        }
        guard ordered.count > 1, let index = ordered.firstIndex(where: { $0.displayId == sourceId }) else {
            return nil
        }
        let step = direction == .left ? -1 : 1
        let next = (index + step + ordered.count) % ordered.count
        return ordered[next].displayId
    }

    /// The display that holds most of `frame`.
    static func displayContaining(_ frame: CGRect, displays: [DisplayDescriptor]) -> DisplayDescriptor? {
        var best: (display: DisplayDescriptor, area: CGFloat)?
        for display in displays {
            let overlap = display.frame.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.area ?? 0) {
                best = (display, area)
            }
        }
        if let best { return best.display }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return displays.min {
            distance(center, $0.frame) < distance(center, $1.frame)
        }
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    // MARK: - Live displays

    @MainActor
    static func currentDisplays() -> [DisplayDescriptor] {
        let namesById: [CGDirectDisplayID: String] = Dictionary(
            NSScreen.screens.compactMap { screen in
                guard let id = screen.displayId else { return nil }
                return (id, screen.localizedName)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let mainId = CGMainDisplayID()
        return ids.prefix(Int(count)).map { id in
            let uuid: String
            if let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
               let text = CFUUIDCreateString(nil, cfUUID) {
                uuid = text as String
            } else {
                uuid = "display-\(id)"
            }
            return DisplayDescriptor(
                displayId: id,
                uuid: uuid,
                name: namesById[id] ?? "Display \(id)",
                vendor: CGDisplayVendorNumber(id),
                model: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id),
                frame: CGDisplayBounds(id),
                isBuiltin: CGDisplayIsBuiltin(id) != 0,
                isMain: id == mainId
            )
        }
    }
}
