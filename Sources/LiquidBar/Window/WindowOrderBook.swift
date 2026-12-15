import Foundation

/// Keeps the user's taskbar order stable.
///
/// The bar lists only windows on the current Space, and a window can drop out of that list
/// for many reasons that are not "closed": another Space, a background native tab
/// (Ghostty, Finder), a display that is reconnecting. The order used to be pruned to the
/// listed windows on every poll, so such a window lost its slot and came back at the end, in
/// focus order. The order book keeps a slot for every window that still exists anywhere,
/// holds a closed window's slot for a while so a window the app recreates (same app and
/// title, for example after an app restart) can take it over, and appends genuinely new
/// windows in the order they were created.
struct WindowOrderBook: Sendable {
    struct Identity: Equatable, Sendable {
        let bundleId: String
        let title: String
    }

    /// How long a closed window's slot is kept for a recreated window to take over.
    static let closedSlotLifetime: CFAbsoluteTime = 10 * 60
    /// A recreated window with a different title takes over a slot only this soon after
    /// the old window closed, and only when it is the app's single candidate.
    static let sameAppHandoffWindow: CFAbsoluteTime = 60

    private(set) var order: [UInt32]
    private var identities: [UInt32: Identity] = [:]
    private var closedAt: [UInt32: CFAbsoluteTime] = [:]

    init(order: [UInt32] = []) {
        var seen = Set<UInt32>()
        self.order = order.filter { seen.insert($0).inserted }
    }

    /// Updates the order for one poll.
    /// - Parameters:
    ///   - live: windows the bar lists now.
    ///   - existence: for windows in the order that are not listed, which of them still
    ///     exist anywhere. `nil` means unknown (not checked this poll); such windows keep
    ///     their slot and their state.
    /// - Returns: true when the order changed.
    @discardableResult
    mutating func reconcile(
        live: [WindowInfo],
        existence: Set<UInt32>?,
        now: CFAbsoluteTime
    ) -> Bool {
        // Keep titles current for future handoffs even on a stable poll.
        if order.count == live.count && order.elementsEqual(live, by: { $0 == $1.id.raw }) {
            for window in live {
                let id = window.id.raw
                let identity = Identity(bundleId: window.bundleId.raw, title: window.title)
                if identities[id] != identity { identities[id] = identity }
            }
            closedAt.removeAll(keepingCapacity: true)
            return false
        }
        let previous = order
        let liveIds = Set(live.map(\.id.raw))
        for window in live {
            identities[window.id.raw] = Identity(bundleId: window.bundleId.raw, title: window.title)
            closedAt.removeValue(forKey: window.id.raw)
        }

        // 1. Mark vanished windows that no longer exist as closed; forget expired slots.
        var kept: [UInt32] = []
        kept.reserveCapacity(order.count + live.count)
        for id in order {
            if liveIds.contains(id) {
                kept.append(id)
                continue
            }
            if let existence {
                if existence.contains(id) {
                    closedAt.removeValue(forKey: id)
                } else if closedAt[id] == nil {
                    closedAt[id] = now
                }
            }
            if let closed = closedAt[id], now - closed >= Self.closedSlotLifetime {
                closedAt.removeValue(forKey: id)
                identities.removeValue(forKey: id)
                continue
            }
            kept.append(id)
        }

        // 2. Place new windows: take over a closed slot of the same window, else append.
        let keptSet = Set(kept)
        let newWindows = live
            .filter { !keptSet.contains($0.id.raw) }
            .sorted { $0.id.raw < $1.id.raw }
        var newCountByBundle: [String: Int] = [:]
        for window in newWindows {
            newCountByBundle[window.bundleId.raw, default: 0] += 1
        }
        for window in newWindows {
            let id = window.id.raw
            if let index = handoffSlot(
                for: window,
                in: kept,
                isSingleNewWindowOfApp: newCountByBundle[window.bundleId.raw] == 1,
                now: now
            ) {
                let oldId = kept[index]
                kept[index] = id
                closedAt.removeValue(forKey: oldId)
                identities.removeValue(forKey: oldId)
            } else {
                kept.append(id)
            }
        }

        order = kept
        return order != previous
    }

    /// True when a newly listed window could take over an out-of-view slot of its app.
    /// That slot can be handed over only once its window is known closed, so the caller
    /// checks existence now instead of waiting for the periodic check.
    func mayHandOff(to live: [WindowInfo]) -> Bool {
        let listed = Set(order)
        let liveIds = Set(live.map(\.id.raw))
        let waiting = Set(order.filter { !liveIds.contains($0) }.compactMap { identities[$0]?.bundleId })
        guard !waiting.isEmpty else { return false }
        return live.contains { !listed.contains($0.id.raw) && waiting.contains($0.bundleId.raw) }
    }

    private func handoffSlot(
        for window: WindowInfo,
        in order: [UInt32],
        isSingleNewWindowOfApp: Bool,
        now: CFAbsoluteTime
    ) -> Int? {
        guard !closedAt.isEmpty else { return nil }
        let bundleId = window.bundleId.raw
        let closedSlots = order.indices.filter { index in
            let id = order[index]
            return closedAt[id] != nil && identities[id]?.bundleId == bundleId
        }
        guard !closedSlots.isEmpty else { return nil }
        if !window.title.isEmpty,
           let sameTitle = closedSlots.first(where: { identities[order[$0]]?.title == window.title }) {
            return sameTitle
        }
        guard isSingleNewWindowOfApp, closedSlots.count == 1,
              let closed = closedAt[order[closedSlots[0]]],
              now - closed <= Self.sameAppHandoffWindow else {
            return nil
        }
        return closedSlots[0]
    }

    /// Applies a reorder the user made among visible windows (`liveOrder`, the full
    /// current order of listed windows) without disturbing the slots of windows that are
    /// out of view: listed windows fill the listed slots in their new order.
    @discardableResult
    mutating func applyVisibleOrder(_ liveOrder: [UInt32]) -> Bool {
        let previous = order
        let liveSet = Set(liveOrder)
        var remaining = liveOrder[...]
        var merged: [UInt32] = []
        merged.reserveCapacity(order.count + liveOrder.count)
        var placed = Set<UInt32>()
        for id in order {
            if liveSet.contains(id) {
                guard let next = remaining.popFirst() else { continue }
                merged.append(next)
                placed.insert(next)
            } else {
                merged.append(id)
            }
        }
        for id in remaining where placed.insert(id).inserted {
            merged.append(id)
        }
        order = merged
        return order != previous
    }

    /// Windows in the order that are not listed now and are not known to be closed; the
    /// candidates to check for existence.
    func outOfViewIds(liveIds: Set<UInt32>) -> Set<UInt32> {
        Set(order.filter { !liveIds.contains($0) })
    }
}
