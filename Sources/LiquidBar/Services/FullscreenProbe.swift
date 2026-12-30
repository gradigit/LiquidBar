import AppKit

/// Stable identity for an inset-window or browser-video accessibility check.
struct FullscreenProbe: Equatable, Sendable {
    let pid: pid_t
    let window: UInt32
    let frame: CGRect

    static func fillsPlayer(_ video: CGRect, in window: CGRect) -> Bool {
        guard window.width > 0, window.height > 0 else { return false }
        return abs(video.minX - window.minX) <= 4 && abs(video.maxX - window.maxX) <= 4
            && abs(video.minY - window.minY) <= 4 && abs(video.maxY - window.maxY) <= 4
    }

    // A portrait clip or a widescreen film may occupy only one axis.
    // Require a full-size immediate player group for these smaller video frames.
    static func isPresentedVideo(_ video: CGRect, container: CGRect?, in window: CGRect) -> Bool {
        if fillsPlayer(video, in: window) { return true }
        guard let container, fillsPlayer(container, in: window),
              video.width > 0, video.height > 0,
              abs(video.midX - window.midX) <= 4, abs(video.midY - window.midY) <= 4,
              video.width <= window.width + 4, video.height <= window.height + 4 else { return false }
        return abs(video.width - window.width) <= 4 || abs(video.height - window.height) <= 4
    }

    /// A camera strip leaves at most this much above a full-screen window.
    static let cameraStrip: CGFloat = 64
    /// Chrome keeps its tabs, toolbar and bookmarks in a separate strip above the page.
    static let browserStrip: CGFloat = 200

    /// Geometry of a full-screen window below such a strip. A maximized window can look
    /// the same, so accessibility has to confirm it.
    static func matches(_ frame: CGRect, display: CGRect, strip: CGFloat = browserStrip) -> Bool {
        let inset = frame.minY - display.minY
        return display.width > 0 && display.height > 0 && inset > 1 && inset <= strip
            && abs(frame.minX - display.minX) <= 2 && abs(frame.maxX - display.maxX) <= 2
            && abs(frame.maxY - display.maxY) <= 2
    }
}

/// Reuse geometry confirmations. Browser video can change without resizing,
/// so recheck on existing inventory passes. Ignore results that arrive after
/// a new window, display or Space replaces the candidate.
@MainActor
final class FullscreenProbeCache {
    private var entries: [CGDirectDisplayID: FullscreenProbe] = [:]
    private var confirmed: Set<CGDirectDisplayID> = []
    private let video: Bool
    private var sampledAt: [CGDirectDisplayID: TimeInterval] = [:]
    private var generation = 0
    /// Confirmed videos, kept across desktop switches. A paused one cannot be confirmed again.
    private var remembered: [FullscreenProbe] = []
    /// A window can be asked while it is still animating into full screen.
    private var refusals: [CGDirectDisplayID: Int] = [:]
    private static let retryDelay: TimeInterval = 1
    private static let maxRefusals = 4
    /// Of any kind, for an app that never answers.
    private var attempts: [CGDirectDisplayID: Int] = [:]
    private static let maxAttempts = 10
    private func hasGivenUp(_ id: CGDirectDisplayID) -> Bool {
        refusals[id, default: 0] >= Self.maxRefusals || attempts[id, default: 0] >= Self.maxAttempts
    }

    /// The second value says whether this video was already confirmed. Nil keeps the last answer.
    typealias VideoCheck = @Sendable (FullscreenProbe, Bool) -> Bool?
    private let videoCheck: VideoCheck
    private let windowCheck: @Sendable (FullscreenProbe) -> Bool?

    init(video: Bool = false, videoCheck: @escaping VideoCheck = { AccessibilityService.confirmsVideo($0, wasConfirmed: $1) },
         windowCheck: @escaping @Sendable (FullscreenProbe) -> Bool? = { AccessibilityService.confirmsFullscreen($0) }) {
        self.windowCheck = windowCheck
        self.video = video
        self.videoCheck = videoCheck
    }

    func invalidate(sources: Set<pid_t>) {
        for (id, entry) in entries where sources.contains(entry.pid) {
            sampledAt.removeValue(forKey: id)
        }
    }

    private var requests: [CGDirectDisplayID: Int] = [:]
    var pending: Set<CGDirectDisplayID> { Set(requests.keys) }
    /// Candidates that may still turn out to be full screen.
    var undecided: Set<CGDirectDisplayID> {
        Set(entries.keys.filter { !confirmed.contains($0) && !hasGivenUp($0) })
    }
    var onConfirmation: (() -> Void)?

    func reset() {
        generation &+= 1
        sampledAt.removeAll()
        entries.removeAll()
        refusals.removeAll()
        attempts.removeAll()
        confirmed.removeAll()
        requests.removeAll()
    }

    func update(_ candidates: [CGDirectDisplayID: FullscreenProbe],
                now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Set<CGDirectDisplayID> {
        if candidates == entries && (candidates.isEmpty || !video && confirmed.count == entries.count) { return confirmed }
        if candidates != entries {
            confirmed = confirmed.filter { entries[$0] == candidates[$0] }
            requests = requests.filter { entries[$0.key] == candidates[$0.key] }
            sampledAt = sampledAt.filter { entries[$0.key] == candidates[$0.key] }
            refusals = refusals.filter { entries[$0.key] == candidates[$0.key] }
            attempts = attempts.filter { entries[$0.key] == candidates[$0.key] }
            entries = candidates
            for (display, candidate) in candidates {
                remembered.removeAll { $0.window == candidate.window && $0 != candidate }
                if remembered.contains(candidate) { confirmed.insert(display) }
            }
        }
        for (display, candidate) in candidates where requests[display] == nil {
            if let last = sampledAt[display] {
                if video {
                    if now - last < 0.65 { continue }
                } else if confirmed.contains(display) || now - last < Self.retryDelay
                            || hasGivenUp(display) { continue }
            }
            sampledAt[display] = now
            if !video { attempts[display, default: 0] += 1 }
            generation &+= 1
            let token = generation
            requests[display] = token
            let wasConfirmed = confirmed.contains(display)
            Task.detached(priority: .userInitiated) { [weak self, video, videoCheck, windowCheck] in
                let result = video
                    ? videoCheck(candidate, wasConfirmed)
                    : windowCheck(candidate)
                await self?.accept(candidate, display: display, token: token, result: result)
            }
        }
        return confirmed
    }

    private func accept(_ candidate: FullscreenProbe, display: CGDirectDisplayID, token: Int, result: Bool?) {
        guard requests[display] == token, entries[display] == candidate else { return }
        requests.removeValue(forKey: display)
        guard let result else { return }
        if video {
            remembered.removeAll { $0 == candidate }
            if result { remembered = Array((remembered + [candidate]).suffix(8)) }
        }
        if !video && !result { refusals[display, default: 0] += 1 }
        if (video || refusals[display, default: 0] > 1) && confirmed.contains(display) == result { return }
        if result { confirmed.insert(display) } else { confirmed.remove(display) }
        onConfirmation?()
    }
}
