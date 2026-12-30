import Foundation

/// Stabilizes transient empty or partial window lists during Space transitions.
///
/// Problem: During a three-finger swipe / Mission Control transition, macOS may
/// briefly report an empty on-screen window list. If we immediately commit that
/// empty list, the bar can flash blank and, in some failure modes, appear to
/// "lose" windows until a later recovery.
///
/// Design goals:
/// - Keep the bar visually stable during the transition window.
/// - Still allow a truly blank Space to become blank after a short settling period.
@MainActor
final class WindowListStabilizer {
    struct Config: Sendable {
        /// During this window after a space change, an empty list or a strict
        /// subset of the previous list will retain the last non-empty inventory.
        var holdLastNonEmptyAfterSpaceChange: TimeInterval = 0.20
    }

    private let config: Config
    private var spaceChangeAt: CFAbsoluteTime? = nil
    private var lastNonEmpty: [WindowInfo] = []

    // Keep the last desktop independent of the visible Space. A transition can
    // publish just the browser (or a new player ID) before fullscreen is known.
    private var desktop: [UInt32: [WindowInfo]] = [:]
    private var reducedAt: [UInt32: CFAbsoluteTime] = [:]
    private let defaults: UserDefaults?
    private var saved: [String: [String: String]]
    private static let snapshotKey = "fullscreenDesktopWindows.v1"

    init(config: Config = Config(), defaults: UserDefaults? = nil) {
        self.defaults = defaults
        saved = defaults?.dictionary(forKey: Self.snapshotKey) as? [String: [String: String]] ?? [:]
        self.config = config
    }

    func rememberDesktop(_ windows: [WindowInfo], displays: [UInt32], excluding: Set<UInt32>,
                         now: CFAbsoluteTime) {
        for display in displays where !excluding.contains(display) {
            let rows = windows.filter { $0.monitorId.raw == display }
            let key = String(display)
            let oldCount = desktop[display]?.count ?? saved[key]?.count ?? 0
            if rows.count < oldCount {
                if reducedAt[display] == nil { reducedAt[display] = now }
                // Leaving full screen slides the desktop back in, one window list at a time.
                if now - max(reducedAt[display] ?? now, spaceChangeAt ?? 0) < 1.25 { continue }
            }
            reducedAt.removeValue(forKey: display)
            let previous = desktop[display]
            desktop[display] = rows
            guard let defaults else { continue }
            if let previous, previous.elementsEqual(rows, by: {
                $0.id == $1.id && $0.bundleId == $1.bundleId
            }) { continue }
            // Never persist document names or page titles.
            var owners: [String: String] = [:]
            for row in rows where !row.bundleId.raw.isEmpty {
                owners[String(row.id.raw)] = row.bundleId.raw
            }
            if saved[key] != owners {
                saved[key] = owners
                defaults.set(saved, forKey: Self.snapshotKey)
            }
        }
    }

    func desktopWindowIds(on displays: Set<UInt32>,
                          restore: (UInt32, [String: String]) -> [WindowInfo]?) -> Set<UInt32> {
        var ids = Set<UInt32>()
        for display in displays {
            reducedAt.removeValue(forKey: display)
            if desktop[display] == nil, let owners = saved[String(display)], !owners.isEmpty {
                desktop[display] = restore(display, owners)
            }
            if let rows = desktop[display] { ids.formUnion(rows.map { $0.id.raw }) }
        }
        return ids
    }

    /// Every row the stabilizer could merge back for these displays. Read only.
    func retainedWindowIds(on displays: Set<UInt32>) -> Set<UInt32> {
        var ids = Set<UInt32>()
        for display in displays {
            if let rows = desktop[display] { ids.formUnion(rows.map { $0.id.raw }) }
        }
        for window in lastNonEmpty where displays.contains(window.monitorId.raw) {
            ids.insert(window.id.raw)
        }
        return ids
    }

    /// Tabs now behind another tab. Their window is still listed, under the new tab's number.
    func forget(_ ids: Set<UInt32>) {
        guard !ids.isEmpty else { return }
        lastNonEmpty.removeAll { ids.contains($0.id.raw) }
        for display in desktop.keys { desktop[display]?.removeAll { ids.contains($0.id.raw) } }
    }

    func noteSpaceChange(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        spaceChangeAt = now
    }

    func stabilize(
        observed: [WindowInfo],
        retainingInventoryOnDisplayIds: Set<UInt32> = [],
        existingWindowIds: Set<UInt32>? = nil,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> [WindowInfo] {
        if !retainingInventoryOnDisplayIds.isEmpty {
            let merged = mergingRetainedInventory(
                observed: observed,
                displayIds: retainingInventoryOnDisplayIds,
                existingWindowIds: existingWindowIds
            )
            if !merged.isEmpty {
                // Keep learning about windows opened or closed while the app is
                // fullscreen instead of freezing the pre-fullscreen snapshot.
                lastNonEmpty = merged
            }
            return merged
        }

        if shouldHoldPartialSpaceTransition(observed: observed, now: now) {
            let observedById = Dictionary(uniqueKeysWithValues: observed.map { ($0.id.raw, $0) })
            return lastNonEmpty.map { observedById[$0.id.raw] ?? $0 }
        }

        if !observed.isEmpty {
            lastNonEmpty = observed
            return observed
        }

        guard let spaceChangeAt else {
            return observed
        }

        if now - spaceChangeAt <= config.holdLastNonEmptyAfterSpaceChange, !lastNonEmpty.isEmpty {
            return lastNonEmpty
        }

        return observed
    }

    private func shouldHoldPartialSpaceTransition(
        observed: [WindowInfo],
        now: CFAbsoluteTime
    ) -> Bool {
        guard !observed.isEmpty,
              !lastNonEmpty.isEmpty,
              observed.count < lastNonEmpty.count,
              let spaceChangeAt,
              now - spaceChangeAt <= config.holdLastNonEmptyAfterSpaceChange else {
            return false
        }

        let previousIds = Set(lastNonEmpty.map(\.id.raw))
        return observed.allSatisfy { previousIds.contains($0.id.raw) }
    }

    private func mergingRetainedInventory(
        observed: [WindowInfo],
        displayIds: Set<UInt32>,
        existingWindowIds: Set<UInt32>?
    ) -> [WindowInfo] {
        let observedById = Dictionary(uniqueKeysWithValues: observed.map { ($0.id.raw, $0) })
        var merged: [WindowInfo] = []
        merged.reserveCapacity(lastNonEmpty.count + observed.count)
        var includedIds = Set<UInt32>()

        let lastById = Dictionary(lastNonEmpty.map { ($0.id.raw, $0) }, uniquingKeysWith: { a, _ in a })
        let baseline = displayIds.sorted().flatMap { desktop[$0] ?? [] }
        for previous in baseline + lastNonEmpty where displayIds.contains(previous.monitorId.raw) {
            let id = previous.id.raw
            guard !includedIds.contains(id), existingWindowIds?.contains(id) != false else { continue }
            merged.append(observedById[id] ?? lastById[id] ?? previous)
            includedIds.insert(id)
        }

        for window in observed where includedIds.insert(window.id.raw).inserted {
            merged.append(window)
        }

        return merged
    }
}
