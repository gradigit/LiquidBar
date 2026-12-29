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

    /// How long a tab may take to replace the one before it on screen.
    static let tabSwitchDuration: CFAbsoluteTime = 1

    private struct Sighting {
        let window: WindowInfo
        let at: CFAbsoluteTime
    }

    struct TabSwitch: Equatable {
        let shown: UInt32
        let hidden: UInt32
        /// False when the two look like different windows, so each kept its own slot.
        let sharesSlot: Bool
    }

    private var lastLive: [WindowInfo] = []
    private var appeared: [Sighting] = []
    private var vanished: [Sighting] = []

    private(set) var order: [UInt32]
    private var identities: [UInt32: Identity] = [:]
    private var closedAt: [UInt32: CFAbsoluteTime] = [:]

    init(order: [UInt32] = []) {
        var seen = Set<UInt32>()
        self.order = order.filter { seen.insert($0).inserted }
    }

    /// macOS gives every native tab its own window and lists only the front one. A tab that
    /// comes to the front takes the slot of the tab it covers, so the item stays put.
    ///
    /// The two are the same window when one of an app's windows is replaced by another in
    /// the same place and nothing else on the desktop changes. Call before
    /// `reconcile`. Switching desktops looks similar, so it only resets what is remembered.
    mutating func followTabs(live: [WindowInfo], isDesktopSettled: Bool, now: CFAbsoluteTime) -> [TabSwitch] {
        let before = lastLive
        lastLive = live
        guard isDesktopSettled, !before.isEmpty else {
            appeared.removeAll(keepingCapacity: true)
            vanished.removeAll(keepingCapacity: true)
            return []
        }
        if before.count == live.count, before.elementsEqual(live, by: { $0.id == $1.id }) { return [] }
        let beforeIds = Set(before.map(\.id)), liveIds = Set(live.map(\.id))
        guard beforeIds != liveIds else { return [] }
        func isFresh(_ sighting: Sighting) -> Bool { now - sighting.at <= Self.tabSwitchDuration }
        func isShown(_ window: WindowInfo) -> Bool { !window.isHidden && !window.isMinimized }
        vanished = vanished.filter { isFresh($0) && !liveIds.contains($0.window.id) }
            + before.filter { !liveIds.contains($0.id) && isShown($0) }.map { Sighting(window: $0, at: now) }
        appeared = appeared.filter { isFresh($0) && liveIds.contains($0.window.id) }
            + live.filter { !beforeIds.contains($0.id) && isShown($0) }.map { Sighting(window: $0, at: now) }
        guard !appeared.isEmpty, !vanished.isEmpty,
              Set((appeared + vanished).map(\.window.bundleId.raw)).count == 1 else { return [] }

        var switches: [TabSwitch] = []
        for candidate in appeared {
            let window = candidate.window
            let covered = vanished.filter { Self.isSamePlace($0.window, window) }
            guard covered.count == 1, order.contains(covered[0].window.id.raw) else {
                // Report a change once, not again on every poll while it is remembered.
                if let other = vanished.first, candidate.at == now || vanished.contains(where: { $0.at == now }) {
                    switches.append(TabSwitch(shown: window.id.raw, hidden: other.window.id.raw, sharesSlot: false))
                }
                continue
            }
            let hidden = covered[0].window.id.raw, shown = window.id.raw
            take(slotOf: hidden, for: shown)
            vanished.removeAll { $0.window.id.raw == hidden }
            switches.append(TabSwitch(shown: shown, hidden: hidden, sharesSlot: true))
        }
        appeared.removeAll { seen in switches.contains { $0.shown == seen.window.id.raw && $0.sharesSlot } }
        return switches
    }

    /// Follows tabs switched while LiquidBar was closed. Call once, before the first `reconcile`.
    /// - Parameters:
    ///   - shownBefore: the windows in view when the order was saved.
    ///   - covered: those of them that still exist out of view, where they are now.
    ///
    /// Another desktop looks the same, so a display counts only when one more of its windows
    /// was in view then and still is. Anything ambiguous keeps its own slot.
    mutating func followTabsSwitchedWhileClosed(
        live: [WindowInfo], shownBefore: Set<UInt32>, covered: [WindowInfo]
    ) -> [TabSwitch] {
        let steady = Set(live.filter { shownBefore.contains($0.id.raw) && !$0.isHidden && !$0.isMinimized }.map(\.monitorId))
        let appeared = live.filter {
            !shownBefore.contains($0.id.raw) && !$0.isHidden && !$0.isMinimized && steady.contains($0.monitorId)
        }
        func slot(_ window: WindowInfo) -> Int { order.firstIndex(of: window.id.raw) ?? .max }
        func isSame(_ a: WindowInfo, _ b: WindowInfo) -> Bool { a.bundleId == b.bundleId && Self.isSamePlace(a, b) }
        // Pair first: following one tab moves the slots of the others.
        var pairs: [(shown: UInt32, hidden: UInt32)] = []
        for window in appeared {
            let before = covered.filter { order.contains($0.id.raw) && isSame($0, window) }.sorted { slot($0) < slot($1) }
            let now = appeared.filter { isSame($0, window) }.sorted { (slot($0), $0.id.raw) < (slot($1), $1.id.raw) }
            guard before.count == now.count, let index = now.firstIndex(where: { $0.id == window.id }) else { continue }
            pairs.append((window.id.raw, before[index].id.raw))
        }
        guard Set(pairs.map(\.hidden)).count == pairs.count else { return [] }
        for pair in pairs { take(slotOf: pair.hidden, for: pair.shown) }
        return pairs.map { TabSwitch(shown: $0.shown, hidden: $0.hidden, sharesSlot: true) }
    }

    /// Puts `shown` in the slot of `hidden`, which moves to just behind it.
    private mutating func take(slotOf hidden: UInt32, for shown: UInt32) {
        guard let slot = order.firstIndex(of: hidden) else { return }
        order[slot] = shown
        order = order.enumerated().filter { $0.offset == slot || $0.element != shown }.map(\.element)
        order.insert(hidden, at: (order.firstIndex(of: shown) ?? slot) + 1)
    }

    /// Terminal fits each tab to whole characters, so tabs of one window can differ by a
    /// few points. The height also changes by a tab bar when the second tab opens or closes.
    private static func isSamePlace(_ a: WindowInfo, _ b: WindowInfo) -> Bool {
        a.monitorId == b.monitorId
            && abs(a.bounds.x - b.bounds.x) <= 8 && abs(a.bounds.y - b.bounds.y) <= 8
            && abs(a.bounds.width - b.bounds.width) <= 24 && abs(a.bounds.height - b.bounds.height) <= 48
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
