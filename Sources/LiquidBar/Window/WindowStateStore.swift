@MainActor
final class WindowStateStore {
    private(set) var windows: [WindowId: WindowInfo] = [:]
    private(set) var windowOrder: [WindowId] = []
    private(set) var seenApps: Set<String> = []
    private var newApps: [String] = []

    /// Update state with new window list. Returns true if anything changed.
    func update(
        windows newWindows: [WindowInfo],
        config: Config,
        hiddenBundleIds: Set<String> = [],
        excludedHiddenWindowIds: Set<UInt32> = []
    ) -> Bool {
        let nextWindows = windowsRetainingHiddenApps(
            observed: newWindows,
            config: config,
            hiddenBundleIds: hiddenBundleIds,
            excludedWindowIds: excludedHiddenWindowIds
        )
        let oldIds = Set(windows.keys)
        let newIds = Set(nextWindows.lazy.compactMap { window in
            config.isBlacklisted(window.bundleId.raw) ? nil : window.id
        })

        let itemStateChanged = oldIds != newIds || nextWindows.contains { w in
            guard !config.isBlacklisted(w.bundleId.raw) else { return false }
            return windows[w.id].map { old in
                old.bundleId != w.bundleId
                    || old.appName != w.appName
                    || old.title != w.title
                    || old.isHidden != w.isHidden
                    || old.isMinimized != w.isMinimized
                    || old.monitorId != w.monitorId
            } ?? true
        }
        let geometryChanged = !itemStateChanged && nextWindows.contains { window in
            guard !config.isBlacklisted(window.bundleId.raw) else { return false }
            guard let previous = windows[window.id] else { return false }
            return !Self.hasSameBounds(previous.bounds, window.bounds)
        }
        guard itemStateChanged || geometryChanged else { return false }

        let filteredNextWindows = nextWindows.filter { !config.isBlacklisted($0.bundleId.raw) }
        let nextOrder = Self.updatedWindowOrder(
            previous: windowOrder,
            windows: filteredNextWindows
        )
        var nextById: [WindowId: WindowInfo] = [:]
        nextById.reserveCapacity(filteredNextWindows.count)
        for window in filteredNextWindows {
            nextById[window.id] = window
        }
        let logicalPresentationChanged = geometryChanged &&
            Self.logicalPresentationWindowIds(windowOrder.compactMap { windows[$0] }) !=
            Self.logicalPresentationWindowIds(nextOrder.compactMap { nextById[$0] })
        let changed = itemStateChanged || logicalPresentationChanged

        // Track new apps
        for window in nextWindows {
            let bundleId = window.bundleId.raw
            if !seenApps.contains(bundleId) {
                seenApps.insert(bundleId)
                if !config.isBlacklisted(bundleId) {
                    newApps.append(bundleId)
                }
            }
        }

        // Update windows map, filtering blacklisted
        windows = nextById

        // Update order: retain existing, append new (preserving input order)
        windowOrder = nextOrder

        return changed
    }

    private static func updatedWindowOrder(
        previous: [WindowId],
        windows: [WindowInfo]
    ) -> [WindowId] {
        let currentIds = Set(windows.map(\.id))
        var order = previous.filter { currentIds.contains($0) }
        var orderedIds = Set(order)

        for window in windows where orderedIds.insert(window.id).inserted {
            order.append(window.id)
        }
        return order
    }

    private static func logicalPresentationWindowIds(_ windows: [WindowInfo]) -> [WindowId] {
        WindowLogicalIdentity.deduped(windows).map(\.id)
    }

    private static func hasSameBounds(_ lhs: WindowBounds, _ rhs: WindowBounds) -> Bool {
        lhs.x == rhs.x &&
            lhs.y == rhs.y &&
            lhs.width == rhs.width &&
            lhs.height == rhs.height
    }

    private func windowsRetainingHiddenApps(
        observed: [WindowInfo],
        config: Config,
        hiddenBundleIds: Set<String>,
        excludedWindowIds: Set<UInt32>
    ) -> [WindowInfo] {
        guard config.showHiddenApps, !hiddenBundleIds.isEmpty else {
            return observed
        }

        let observedIds = Set(observed.map(\.id))
        var merged = observed
        merged.reserveCapacity(observed.count + hiddenBundleIds.count)

        for id in windowOrder where !observedIds.contains(id) && !excludedWindowIds.contains(id.raw) {
            guard let previous = windows[id],
                  hiddenBundleIds.contains(previous.bundleId.raw),
                  !config.isBlacklisted(previous.bundleId.raw) else { continue }

            let retained = WindowInfo(
                id: previous.id,
                bundleId: previous.bundleId,
                appName: previous.appName,
                title: previous.title,
                isHidden: true,
                isMinimized: previous.isMinimized,
                monitorId: previous.monitorId,
                bounds: previous.bounds
            )

            if let matchIndex = merged.firstIndex(where: { WindowLogicalIdentity.isLikelySameWindow($0, retained) }) {
                merged[matchIndex] = WindowLogicalIdentity.carryingForwardTitle(
                    from: retained,
                    to: merged[matchIndex]
                )
                continue
            }

            merged.append(retained)
        }

        return merged
    }

    /// Get all windows ordered by windowOrder.
    func getWindows() -> [WindowInfo] {
        windowOrder.compactMap { windows[$0] }
    }

    /// Get windows grouped by bundle ID.
    func getWindowsGrouped() -> [(bundleId: String, windows: [WindowInfo])] {
        var grouped: [(String, [WindowInfo])] = []
        var seen: Set<String> = []

        for window in getWindows() {
            let bid = window.bundleId.raw
            if !seen.contains(bid) {
                seen.insert(bid)
                let group = getWindows().filter { $0.bundleId.raw == bid }
                grouped.append((bid, group))
            }
        }
        return grouped
    }

    /// Take and clear newly seen apps.
    func takeNewApps() -> [String] {
        let apps = newApps
        newApps.removeAll()
        return apps
    }

    /// Move a window in the order.
    func reorder(from fromIndex: Int, to toIndex: Int) {
        guard fromIndex >= 0, fromIndex < windowOrder.count,
              toIndex >= 0, toIndex <= windowOrder.count else { return }
        let id = windowOrder.remove(at: fromIndex)
        // `toIndex` is an insertion marker in the original visible order. When
        // moving forward, the target slot shifts left after removing the source.
        let adjustedToIndex = toIndex > fromIndex ? toIndex - 1 : toIndex
        let insertAt = min(adjustedToIndex, windowOrder.count)
        windowOrder.insert(id, at: insertAt)
    }

    /// Apply a persisted preferred order (window IDs) to current live windows.
    ///
    /// Unknown/stale IDs are ignored. Any live windows not listed are appended
    /// in their existing relative order.
    @discardableResult
    func applyPreferredWindowOrder(_ preferred: [UInt32]) -> Bool {
        guard !windowOrder.isEmpty else { return false }
        guard !preferred.isEmpty else { return false }

        let currentSet = Set(windowOrder)
        var seen = Set<WindowId>()
        var reordered: [WindowId] = []
        reordered.reserveCapacity(windowOrder.count)

        for raw in preferred {
            let wid = WindowId(raw)
            guard currentSet.contains(wid) else { continue }
            if seen.insert(wid).inserted {
                reordered.append(wid)
            }
        }

        for wid in windowOrder where seen.insert(wid).inserted {
            reordered.append(wid)
        }

        guard reordered != windowOrder else { return false }
        windowOrder = reordered
        return true
    }

    /// Reorder a subset of windows in-place according to `orderedWindowIds`.
    ///
    /// This preserves every non-target window and preserves the exact "slots" of
    /// target windows in the global order. Useful for app-group thumbnail reorders.
    @discardableResult
    func reorderSubset(orderedWindowIds: [UInt32]) -> Bool {
        guard !windowOrder.isEmpty else { return false }
        guard !orderedWindowIds.isEmpty else { return false }

        let currentSet = Set(windowOrder)
        var targetOrder: [WindowId] = []
        targetOrder.reserveCapacity(orderedWindowIds.count)
        var seenTargets = Set<WindowId>()
        for raw in orderedWindowIds {
            let wid = WindowId(raw)
            guard currentSet.contains(wid) else { continue }
            if seenTargets.insert(wid).inserted {
                targetOrder.append(wid)
            }
        }
        guard !targetOrder.isEmpty else { return false }

        let targetSet = Set(targetOrder)
        var nextTargetIndex = 0
        var rebuilt: [WindowId] = []
        rebuilt.reserveCapacity(windowOrder.count)

        for wid in windowOrder {
            if targetSet.contains(wid), nextTargetIndex < targetOrder.count {
                rebuilt.append(targetOrder[nextTargetIndex])
                nextTargetIndex += 1
            } else if !targetSet.contains(wid) {
                rebuilt.append(wid)
            }
        }

        // If some targets were filtered out during slot replacement, append them.
        while nextTargetIndex < targetOrder.count {
            rebuilt.append(targetOrder[nextTargetIndex])
            nextTargetIndex += 1
        }

        guard rebuilt != windowOrder else { return false }
        windowOrder = rebuilt
        return true
    }

    #if DEBUG
    deinit {
        Log.window.debug("WindowStateStore deinit")
    }
    #endif
}
