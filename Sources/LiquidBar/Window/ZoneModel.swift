import CoreGraphics
import Foundation

/// A zone in layout units: 0...10_000 on each axis, top-left origin, half-open.
/// Integer edges mean adjacent zones share exact pixel edges on every display.
struct ZoneRect: Codable, Equatable, Hashable, Sendable {
    static let full = 10_000

    var x0: Int, y0: Int, x1: Int, y1: Int

    init(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
        self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1
    }

    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
    var area: Int { width * height }
    var isValid: Bool { x0 >= 0 && y0 >= 0 && x1 <= Self.full && y1 <= Self.full && x1 > x0 && y1 > y0 }

    func intersects(_ other: ZoneRect) -> Bool {
        x0 < other.x1 && other.x0 < x1 && y0 < other.y1 && other.y0 < y1
    }

    func contains(_ other: ZoneRect) -> Bool {
        other.x0 >= x0 && other.x1 <= x1 && other.y0 >= y0 && other.y1 <= y1
    }

    func union(_ other: ZoneRect) -> ZoneRect {
        ZoneRect(min(x0, other.x0), min(y0, other.y0), max(x1, other.x1), max(y1, other.y1))
    }

    func overlapArea(_ other: ZoneRect) -> Int {
        max(0, min(x1, other.x1) - max(x0, other.x0)) * max(0, min(y1, other.y1) - max(y0, other.y0))
    }
}

enum ZoneGeometry {
    /// Pixel position of a layout coordinate. The same input always yields the same edge.
    static func position(_ value: Int, start: CGFloat, length: CGFloat) -> CGFloat {
        start + (CGFloat(value) * length / CGFloat(ZoneRect.full)).rounded()
    }

    /// Outer edges are inset by the full spacing, shared edges by half on each side,
    /// so every gutter equals the spacing (FancyZones `CalculateGridZones`).
    static func frames(_ zones: [ZoneRect], in area: CGRect, spacing: CGFloat) -> [CGRect] {
        let gap = min(spacing, min(area.width, area.height) / 24).rounded()
        let near = (gap / 2).rounded(.down), far = gap - near
        return zones.map { zone in
            let left = position(zone.x0, start: area.minX, length: area.width)
            let right = position(zone.x1, start: area.minX, length: area.width)
            let top = position(zone.y0, start: area.minY, length: area.height)
            let bottom = position(zone.y1, start: area.minY, length: area.height)
            let l = left + (zone.x0 == 0 ? gap : far), r = right - (zone.x1 == ZoneRect.full ? gap : near)
            let t = top + (zone.y0 == 0 ? gap : far), b = bottom - (zone.y1 == ZoneRect.full ? gap : near)
            return CGRect(x: l, y: t, width: max(1, r - l), height: max(1, b - t))
        }
    }

    /// FancyZones `ZonesFromPoint` with the default "smallest zone" overlap rule.
    /// Near a shared border both zones are returned, so the window spans them.
    static func zones(at point: CGPoint, frames: [CGRect], radius: CGFloat) -> [Int] {
        let captured = frames.indices.filter { frames[$0].insetBy(dx: -radius, dy: -radius).contains(point) }
        let strict = captured.filter { frames[$0].contains(point) }
        if captured.count == 1 && strict.isEmpty { return [] }
        guard captured.count > 1 else { return captured }
        var overlapping = false
        outer: for (n, a) in captured.enumerated() {
            for b in captured[(n + 1)...] {
                let fa = frames[a], fb = frames[b]
                if min(fa.maxY, fb.maxY) - max(fa.minY, fb.minY) > radius
                    && min(fa.maxX, fb.maxX) - max(fa.minX, fb.minX) > radius {
                    overlapping = true
                    break outer
                }
            }
        }
        guard overlapping else { return captured }
        let smallest = captured.min { frames[$0].width * frames[$0].height < frames[$1].width * frames[$1].height }
        return smallest.map { [$0] } ?? []
    }

    /// Every zone fully inside the bounding box of `anchor` and `current`
    /// (FancyZones `GetCombinedZoneRange`). The drop is always a rectangle.
    static func combined(_ anchor: [Int], _ current: [Int], frames: [CGRect]) -> [Int] {
        let picked = Set(anchor + current)
        guard let box = union(Array(picked), frames: frames) else { return [] }
        return frames.indices.filter { box.insetBy(dx: -0.5, dy: -0.5).contains(frames[$0]) }
    }

    static func union(_ indices: [Int], frames: [CGRect]) -> CGRect? {
        indices.filter(frames.indices.contains).map { frames[$0] }.reduce(nil) { $0?.union($1) ?? $1 }
    }
}

/// Shift-drag selection. Ctrl latches an anchor and grows the selection to a rectangle.
struct ZoneSpan: Equatable {
    private(set) var anchor: [Int] = []
    private(set) var selected: [Int] = []

    /// Returns true when the highlighted set changed.
    mutating func update(at point: CGPoint, frames: [CGRect], radius: CGFloat, selectMany: Bool) -> Bool {
        var current = ZoneGeometry.zones(at: point, frames: frames, radius: radius)
        if selectMany {
            if anchor.isEmpty { anchor = current } else { current = ZoneGeometry.combined(anchor, current, frames: frames) }
        } else {
            anchor = []
        }
        let next = current.sorted()
        guard next != selected else { return false }
        selected = next
        return true
    }

    mutating func clear() { anchor = []; selected = [] }
}

/// Grid editing on zone rects, ported from the FancyZones editor (`GridData.cs`).
enum ZoneEditing {
    enum Axis: Equatable { case vertical, horizontal }

    /// A splitter: a maximal run of one grid line where the zones on each side differ.
    struct Resizer: Equatable {
        var axis: Axis         // .vertical moves along x
        var position: Int
        var start: Int, end: Int
        var before: [Int]      // zones ending at the line (left or above)
        var after: [Int]       // zones starting at the line (right or below)
    }

    static func ordered(_ zones: [ZoneRect]) -> [ZoneRect] {
        zones.sorted { ($0.y0, $0.x0) < ($1.y0, $1.x0) }
    }

    static func isValid(_ zones: [ZoneRect]) -> Bool {
        !zones.isEmpty && zones.count <= 128 && zones.allSatisfy(\.isValid)
            && zones.indices.allSatisfy { i in !zones[..<i].contains { $0.intersects(zones[i]) } }
    }

    /// Split zone `index` at `position`. Returns nil if either part would be smaller than `minimum`.
    static func split(_ zones: [ZoneRect], index: Int, at position: Int, axis: Axis, minimum: Int) -> [ZoneRect]? {
        guard zones.indices.contains(index) else { return nil }
        let zone = zones[index]
        var a = zone, b = zone
        switch axis {
        case .vertical:
            guard position - zone.x0 >= minimum, zone.x1 - position >= minimum else { return nil }
            a.x1 = position; b.x0 = position
        case .horizontal:
            guard position - zone.y0 >= minimum, zone.y1 - position >= minimum else { return nil }
            a.y1 = position; b.y0 = position
        }
        var next = zones
        next.replaceSubrange(index...index, with: [a, b])
        return ordered(next)
    }

    static func resizers(_ zones: [ZoneRect]) -> [Resizer] {
        var result: [Resizer] = []
        for axis in [Axis.vertical, .horizontal] {
            let lines = Set(zones.flatMap { axis == .vertical ? [$0.x0, $0.x1] : [$0.y0, $0.y1] })
                .filter { $0 > 0 && $0 < ZoneRect.full }
            for line in lines.sorted() {
                let before = zones.indices.filter { (axis == .vertical ? zones[$0].x1 : zones[$0].y1) == line }
                let after = zones.indices.filter { (axis == .vertical ? zones[$0].x0 : zones[$0].y0) == line }
                func span(_ i: Int) -> (Int, Int) {
                    axis == .vertical ? (zones[i].y0, zones[i].y1) : (zones[i].x0, zones[i].x1)
                }
                // Contiguous spans on either side form one splitter (a maximal run, as in FancyZones).
                var runs: [(start: Int, end: Int, before: Set<Int>, after: Set<Int>)] = []
                for (i, isBefore) in before.map({ ($0, true) }) + after.map({ ($0, false) }) {
                    let (s, e) = span(i)
                    var merged = (start: s, end: e, before: isBefore ? Set([i]) : [], after: isBefore ? [] : Set([i]))
                    runs.removeAll { run in
                        guard run.start <= merged.end && merged.start <= run.end else { return false }
                        merged = (min(run.start, merged.start), max(run.end, merged.end),
                                  run.before.union(merged.before), run.after.union(merged.after))
                        return true
                    }
                    runs.append(merged)
                }
                // Re-run once: merging can join runs that were separate earlier.
                var stable = false
                while !stable {
                    stable = true
                    outer: for a in runs.indices {
                        for b in runs.indices where b > a && runs[a].start <= runs[b].end && runs[b].start <= runs[a].end {
                            runs[a] = (min(runs[a].start, runs[b].start), max(runs[a].end, runs[b].end),
                                       runs[a].before.union(runs[b].before), runs[a].after.union(runs[b].after))
                            runs.remove(at: b)
                            stable = false
                            break outer
                        }
                    }
                }
                for run in runs where !run.before.isEmpty && !run.after.isEmpty {
                    result.append(Resizer(axis: axis, position: line, start: run.start, end: run.end,
                                          before: run.before.sorted(), after: run.after.sorted()))
                }
            }
        }
        return result
    }

    /// The largest delta in the requested direction that keeps every zone at least `minimum`.
    static func clampedDelta(_ resizer: Resizer, delta: Int, zones: [ZoneRect], minimum: Int) -> Int {
        func size(_ i: Int) -> Int { resizer.axis == .vertical ? zones[i].width : zones[i].height }
        let shrinkBefore = resizer.before.map { size($0) - minimum }.min() ?? 0
        let shrinkAfter = resizer.after.map { size($0) - minimum }.min() ?? 0
        return min(max(delta, -max(0, shrinkBefore)), max(0, shrinkAfter))
    }

    static func drag(_ zones: [ZoneRect], resizer: Resizer, delta: Int, minimum: Int) -> [ZoneRect] {
        let delta = clampedDelta(resizer, delta: delta, zones: zones, minimum: minimum)
        guard delta != 0 else { return zones }
        var next = zones
        for i in resizer.before {
            if resizer.axis == .vertical { next[i].x1 += delta } else { next[i].y1 += delta }
        }
        for i in resizer.after {
            if resizer.axis == .vertical { next[i].x0 += delta } else { next[i].y0 += delta }
        }
        return next
    }

    /// Grow the bounding box until no zone is cut in half (FancyZones `ComputeClosure`).
    static func closure(_ selection: [Int], zones: [ZoneRect]) -> (box: ZoneRect, members: [Int])? {
        guard var box = selection.filter(zones.indices.contains).map({ zones[$0] }).reduce(nil, { $0?.union($1) ?? $1 })
        else { return nil }
        var changed = true
        while changed {
            changed = false
            for zone in zones where zone.intersects(box) && !box.contains(zone) {
                box = box.union(zone)
                changed = true
            }
        }
        return (box, zones.indices.filter { box.contains(zones[$0]) })
    }

    static func merge(_ zones: [ZoneRect], selection: [Int]) -> [ZoneRect] {
        guard let (box, members) = closure(selection, zones: zones), members.count > 1 else { return zones }
        let kept = zones.indices.filter { !members.contains($0) }.map { zones[$0] }
        return ordered(kept + [box])
    }

    /// Removes a divider. Zones facing each other across it with the same span merge pairwise,
    /// so crossing dividers survive. Otherwise the smallest rectangle containing both sides merges.
    static func removeDivider(_ zones: [ZoneRect], resizer: Resizer) -> [ZoneRect] {
        func span(_ z: ZoneRect) -> (Int, Int) { resizer.axis == .vertical ? (z.y0, z.y1) : (z.x0, z.x1) }
        let before = resizer.before.filter(zones.indices.contains)
        let after = resizer.after.filter(zones.indices.contains)
        guard !before.isEmpty, !after.isEmpty else { return zones }
        var pairs: [(Int, Int)] = []
        var unmatched = Set(after)
        for b in before {
            guard let a = unmatched.first(where: { span(zones[$0]) == span(zones[b]) }) else { pairs = []; break }
            pairs.append((b, a))
            unmatched.remove(a)
        }
        if pairs.count == before.count && unmatched.isEmpty {
            let merged = Set(pairs.flatMap { [$0.0, $0.1] })
            let kept = zones.indices.filter { !merged.contains($0) }.map { zones[$0] }
            return ordered(kept + pairs.map { zones[$0.0].union(zones[$0.1]) })
        }
        return merge(zones, selection: before + after)
    }

    /// Snap toward existing lines inside the zone (FancyZones `MagneticSnap`).
    static func magnet(_ value: Int, lines: [Int], low: Int, high: Int) -> Int {
        let keys = lines.filter { $0 > low && $0 < high }.sorted()
        guard !keys.isEmpty else { return value }
        let bounds = [low] + keys + [high]
        for (n, key) in keys.enumerated() {
            let gap = min(key - bounds[n], bounds[n + 2] - key)
            let field = min(gap, ZoneRect.full / 12) / 2
            let distance = abs(value - key)
            guard distance <= field else { continue }
            if distance <= field / 2 { return key }
            // Compress the outer half of the field toward the line.
            let outer = Double(distance - field / 2) / Double(max(1, field - field / 2))
            let mapped = Int((outer * Double(field)).rounded())
            return value < key ? key - mapped : key + mapped
        }
        return value
    }

    static func columns(_ count: Int) -> [ZoneRect] {
        (0..<count).map { ZoneRect($0 * ZoneRect.full / count, 0, ($0 + 1) * ZoneRect.full / count, ZoneRect.full) }
    }

    static func rows(_ count: Int) -> [ZoneRect] {
        (0..<count).map { ZoneRect(0, $0 * ZoneRect.full / count, ZoneRect.full, ($0 + 1) * ZoneRect.full / count) }
    }

    static func grid(columns: Int, rows: Int) -> [ZoneRect] {
        ordered((0..<rows).flatMap { r in
            (0..<columns).map { c in
                ZoneRect(c * ZoneRect.full / columns, r * ZoneRect.full / rows,
                         (c + 1) * ZoneRect.full / columns, (r + 1) * ZoneRect.full / rows)
            }
        })
    }

    /// Wide center column with two side columns, the FancyZones "priority grid" for three zones.
    static let priority = [ZoneRect(0, 0, 2_500, 10_000), ZoneRect(2_500, 0, 7_500, 10_000), ZoneRect(7_500, 0, 10_000, 10_000)]
    static let sidecar = [ZoneRect(0, 0, 8_000, 10_000), ZoneRect(8_000, 0, 10_000, 5_000), ZoneRect(8_000, 5_000, 10_000, 10_000)]

    static let templates: [(name: String, zones: [ZoneRect])] = [
        ("Halves", columns(2)), ("Thirds", columns(3)), ("Priority", priority), ("Sidecar", sidecar),
        ("Grid", grid(columns: 2, rows: 2)), ("Rows", rows(2)),
    ]
}
