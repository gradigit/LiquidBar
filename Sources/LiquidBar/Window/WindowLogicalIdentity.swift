enum WindowLogicalIdentity {
    private static let boundsBucketSize = 16.0
    private static let overlapThreshold = 0.92
    private static let lowInformationTitleOverlapThreshold = 0.98
    private static let containedAuxiliaryOverlapThreshold = 0.70
    private static let containedAuxiliaryMaxAreaRatio = 0.35

    private static func framesMatch(_ lhs: WindowBounds, _ rhs: WindowBounds) -> Bool {
        abs(lhs.x - rhs.x) <= 4 && abs(lhs.y - rhs.y) <= 4
            && abs(lhs.width - rhs.width) <= 4 && abs(lhs.height - rhs.height) <= 4
    }

    static func normalizedTitle(_ window: WindowInfo) -> String {
        window.title.isEmpty ? window.appName : window.title
    }

    static func isLikelySameWindow(_ lhs: WindowInfo, _ rhs: WindowInfo) -> Bool {
        if lhs.id == rhs.id { return true }
        // A full-screen window covers every window of its app on that display, even one
        // with the same title. They are on different desktops, not one surface seen twice.
        // Chrome's duplicate of a web app window is the exception: same frame, other app.
        if lhs.isFullscreen || rhs.isFullscreen {
            guard lhs.bundleId != rhs.bundleId, framesMatch(lhs.bounds, rhs.bounds) else { return false }
        }
        let sameBundle = lhs.bundleId.raw == rhs.bundleId.raw
        guard lhs.monitorId == rhs.monitorId,
              sameBundle || isRelatedChromeWrapperBundle(lhs.bundleId.raw, rhs.bundleId.raw) else {
            return false
        }
        // Chrome can expose a duplicate surface for a web app window. That surface
        // carries no title of its own. A Chrome window showing its own page is a
        // separate window even when it sits inside a maximized web app window.
        if !sameBundle && !isChromeDuplicateOfWrapper(lhs, rhs) { return false }

        let titlesMatch = normalizedTitle(lhs) == normalizedTitle(rhs)
        if sameBundle && titlesMatch && coarseBoundsSignature(lhs) == coarseBoundsSignature(rhs) {
            return true
        }

        if !titlesMatch && !hasLowInformationTitle(lhs, pairedWith: rhs)
            && !hasLowInformationTitle(rhs, pairedWith: lhs) { return false }
        let lhsArea = area(lhs.bounds)
        let rhsArea = area(rhs.bounds)
        let minArea = max(1.0, min(lhsArea, rhsArea))
        let overlapRatio = lhs.bounds.intersectionArea(with: rhs.bounds) / minArea
        if titlesMatch {
            return overlapRatio >= overlapThreshold ||
                isContainedAuxiliarySurfaceDuplicate(lhs, rhs, overlapRatio: overlapRatio)
        }

        // Chrome web apps and some AppKit/SwiftUI apps can briefly expose a
        // duplicate compositor surface whose title is empty or only the app name
        // while the real surface has the document/page title. Treat only
        // near-identical geometry as the same window so genuinely stacked
        // same-app windows with different real titles remain distinct.
        return overlapRatio >= lowInformationTitleOverlapThreshold ||
            isContainedAuxiliarySurfaceDuplicate(lhs, rhs, overlapRatio: overlapRatio)
    }

    // Replacing a representative must preserve its group. Chrome and its
    // wrappers share candidates, but the pairwise check still distinguishes apps.
    private struct CandidateGroup: Hashable {
        let monitor: MonitorId
        let bundle: String

        init(_ window: WindowInfo) {
            monitor = window.monitorId
            let id = window.bundleId.raw
            bundle = id.hasPrefix(chromeAppPrefix) ? chromeBundle : id
        }
    }

    static func deduped(_ windows: [WindowInfo]) -> [WindowInfo] {
        guard windows.count > 1 else { return windows }
        var out: [WindowInfo] = []
        out.reserveCapacity(windows.count)

        var seenIds = Set<UInt32>()
        seenIds.reserveCapacity(windows.count)
        var groups: [CandidateGroup: [Int]] = [:]
        let useGroups = windows.count >= 12

        for window in windows {
            if !seenIds.insert(window.id.raw).inserted {
                continue
            }

            let group = useGroups ? CandidateGroup(window) : nil
            let match: Int?
            if let group {
                match = groups[group]?.first { isLikelySameWindow(out[$0], window) }
            } else {
                match = out.firstIndex { isLikelySameWindow($0, window) }
            }
            if let index = match {
                if prefers(window, over: out[index]) {
                    out[index] = window
                }
                continue
            }

            if let group { groups[group, default: []].append(out.count) }
            out.append(window)
        }

        return out
    }

    static func prefers(_ candidate: WindowInfo, over existing: WindowInfo) -> Bool {
        let candidateDimmed = candidate.isHidden || candidate.isMinimized
        let existingDimmed = existing.isHidden || existing.isMinimized
        if candidateDimmed != existingDimmed {
            return !candidateDimmed
        }

        let candidateTitleScore = titleInformationScore(candidate, pairedWith: existing)
        let existingTitleScore = titleInformationScore(existing, pairedWith: candidate)
        if candidateTitleScore != existingTitleScore {
            return candidateTitleScore > existingTitleScore
        }

        return area(candidate.bounds) > area(existing.bounds)
    }

    static func carryingForwardTitle(from previous: WindowInfo, to observed: WindowInfo) -> WindowInfo {
        guard observed.title.isEmpty, !previous.title.isEmpty else {
            return observed
        }

        return WindowInfo(
            id: observed.id,
            bundleId: observed.bundleId,
            appName: observed.appName.isEmpty ? previous.appName : observed.appName,
            title: previous.title,
            isHidden: observed.isHidden,
            isMinimized: observed.isMinimized,
            monitorId: observed.monitorId,
            bounds: observed.bounds
        )
    }

    private static func coarseBoundsSignature(_ window: WindowInfo) -> (Double, Double, Double, Double) {
        let bounds = window.bounds
        return ((bounds.x / boundsBucketSize).rounded(), (bounds.y / boundsBucketSize).rounded(),
                (bounds.width / boundsBucketSize).rounded(), (bounds.height / boundsBucketSize).rounded())
    }

    private static func area(_ bounds: WindowBounds) -> Double {
        max(0.0, bounds.width) * max(0.0, bounds.height)
    }

    private static func isContainedAuxiliarySurfaceDuplicate(
        _ lhs: WindowInfo,
        _ rhs: WindowInfo,
        overlapRatio: Double
    ) -> Bool {
        guard overlapRatio >= containedAuxiliaryOverlapThreshold else {
            return false
        }

        let lhsArea = area(lhs.bounds)
        let rhsArea = area(rhs.bounds)
        let maxArea = max(lhsArea, rhsArea)
        guard maxArea > 0 else { return false }

        let areaRatio = min(lhsArea, rhsArea) / maxArea
        return areaRatio <= containedAuxiliaryMaxAreaRatio
    }

    private static func hasLowInformationTitle(_ window: WindowInfo, pairedWith other: WindowInfo) -> Bool {
        window.title.isEmpty ||
            (!window.appName.isEmpty && window.title == window.appName) ||
            (!other.appName.isEmpty && window.title == other.appName)
    }

    private static func titleInformationScore(_ window: WindowInfo, pairedWith other: WindowInfo) -> Int {
        if window.title.isEmpty { return 0 }
        if (!window.appName.isEmpty && window.title == window.appName) ||
            (!other.appName.isEmpty && window.title == other.appName) {
            return 1
        }
        return 2
    }

    private static let chromeBundle = "com.google.Chrome"
    private static let chromeAppPrefix = "com.google.Chrome.app."

    private static func isChromeDuplicateOfWrapper(_ lhs: WindowInfo, _ rhs: WindowInfo) -> Bool {
        let (chrome, wrapper) = lhs.bundleId.raw == chromeBundle ? (lhs, rhs) : (rhs, lhs)
        let title = chrome.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title == chrome.appName || title == wrapper.appName || title == wrapper.title
    }

    private static func isRelatedChromeWrapperBundle(_ lhs: String, _ rhs: String) -> Bool {
        return (lhs == chromeBundle && rhs.hasPrefix(chromeAppPrefix)) ||
            (rhs == chromeBundle && lhs.hasPrefix(chromeAppPrefix))
    }
}
