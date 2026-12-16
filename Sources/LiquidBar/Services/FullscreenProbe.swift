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

    static func matches(_ frame: CGRect, display: CGRect) -> Bool {
        let inset = frame.minY - display.minY
        return display.width > 0 && display.height > 0 && inset > 1 && inset <= 64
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

    private let videoCheck: @Sendable (FullscreenProbe) -> Bool

    init(video: Bool = false, videoCheck: @escaping @Sendable (FullscreenProbe) -> Bool = AccessibilityService.confirmsVideo) {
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
    var onConfirmation: (() -> Void)?

    func reset() {
        generation &+= 1
        sampledAt.removeAll()
        entries.removeAll()
        confirmed.removeAll()
        requests.removeAll()
    }

    func update(_ candidates: [CGDirectDisplayID: FullscreenProbe]) -> Set<CGDirectDisplayID> {
        if candidates == entries && (!video || candidates.isEmpty) { return confirmed }
        let now = ProcessInfo.processInfo.systemUptime
        if candidates != entries {
            confirmed = confirmed.filter { entries[$0] == candidates[$0] }
            requests = requests.filter { entries[$0.key] == candidates[$0.key] }
            sampledAt = sampledAt.filter { entries[$0.key] == candidates[$0.key] }
            entries = candidates
        }
        for (display, candidate) in candidates where requests[display] == nil {
            if let last = sampledAt[display], !video || now - last < 0.65 { continue }
            sampledAt[display] = now
            generation &+= 1
            let token = generation
            requests[display] = token
            Task.detached(priority: .userInitiated) { [weak self, video, videoCheck] in
                let result = video
                    ? videoCheck(candidate)
                    : AccessibilityService.confirmsFullscreen(pid: candidate.pid, frame: candidate.frame)
                await self?.accept(candidate, display: display, token: token, result: result)
            }
        }
        return confirmed
    }

    private func accept(_ candidate: FullscreenProbe, display: CGDirectDisplayID, token: Int, result: Bool) {
        guard requests[display] == token, entries[display] == candidate else { return }
        requests.removeValue(forKey: display)
        if video && confirmed.contains(display) == result { return }
        if result { confirmed.insert(display) } else { confirmed.remove(display) }
        onConfirmation?()
    }
}
