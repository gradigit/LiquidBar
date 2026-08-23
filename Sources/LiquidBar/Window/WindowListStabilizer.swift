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

    init(config: Config = Config()) {
        self.config = config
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
        if !retainingInventoryOnDisplayIds.isEmpty, !lastNonEmpty.isEmpty {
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

        for previous in lastNonEmpty where displayIds.contains(previous.monitorId.raw) {
            let id = previous.id.raw
            guard existingWindowIds?.contains(id) != false else { continue }
            merged.append(observedById[id] ?? previous)
            includedIds.insert(id)
        }

        for window in observed where includedIds.insert(window.id.raw).inserted {
            merged.append(window)
        }

        return merged
    }
}
