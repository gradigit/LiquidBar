import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import Testing
@testable import LiquidBar

@Suite struct FullscreenVideoSignalTests {
    @Test func onlyRequestsThatKeepTheDisplayOnCount() {
        func row(_ type: String, _ level: Int = 255) -> [String: Any] {
            [kIOPMAssertionTypeKey: type, kIOPMAssertionLevelKey: level]
        }
        #expect(DisplayAwake.keepsDisplayOn([row("NoDisplaySleepAssertion")]))
        #expect(DisplayAwake.keepsDisplayOn([row("PreventUserIdleSystemSleep"), row("PreventUserIdleDisplaySleep")]))
        #expect(!DisplayAwake.keepsDisplayOn([row("PreventUserIdleSystemSleep"), row("NoIdleSleepAssertion")]),
                "music and downloads only keep the Mac awake")
        #expect(!DisplayAwake.keepsDisplayOn([row("NoDisplaySleepAssertion", 0)]))
        #expect(!DisplayAwake.keepsDisplayOn([]))
        #expect(!DisplayAwake.isRequested(by: -1))
    }

    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Bool?]
        private var seen: [Bool] = []
        init(_ answers: [Bool?]) { self.answers = answers }
        func next(_ wasConfirmed: Bool) -> Bool? {
            lock.withLock { seen.append(wasConfirmed); return answers.isEmpty ? nil : answers.removeFirst() }
        }
        var confirmedFlags: [Bool] { lock.withLock { seen } }
    }

    @MainActor
    @Test func aSlowAnswerKeepsTheVideoConfirmed() async throws {
        let script = Script([true, nil, false])
        let cache = FullscreenProbeCache(video: true) { script.next($1) }
        let window = [CGDirectDisplayID(1): FullscreenProbe(pid: 9, window: 3, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))]
        func step() async throws {
            cache.invalidate(sources: [9])
            _ = cache.update(window)
            for _ in 0..<2000 where !cache.pending.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
            #expect(cache.pending.isEmpty)
        }
        // `update` within 0.65 s of a check reports the last answer without asking again.
        try await step()
        #expect(cache.update(window) == [1])
        try await step()
        #expect(cache.update(window) == [1], "no answer changes nothing")
        try await step()
        #expect(cache.update(window).isEmpty)
        #expect(script.confirmedFlags.prefix(3) == [false, true, true])
    }

    @MainActor
    @Test func aPausedVideoStaysHiddenAcrossADesktopSwitch() async throws {
        let script = Script([true, true, false, false])
        let cache = FullscreenProbeCache(video: true) { script.next($1) }
        let video = FullscreenProbe(pid: 9, window: 3, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        func settle() async throws {
            for _ in 0..<2000 where !cache.pending.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        _ = cache.update([1: video], now: 100)
        try await settle()
        cache.reset()
        #expect(cache.update([1: video], now: 101) == [1], "at once, before the app answers")
        try await settle()
        #expect(script.confirmedFlags == [false, true])
        // The player closed: a clear no is remembered too.
        _ = cache.update([1: video], now: 102)
        try await settle()
        cache.reset()
        #expect(cache.update([1: video], now: 103).isEmpty)
        try await settle()
    }

    /// Chrome's page window in full screen with its toolbar and bookmarks showing.
    private static let display = CGRect(x: 2560, y: -720, width: 3840, height: 2160)
    private static let page = CGRect(x: 2560, y: -639, width: 3840, height: 2079)

    @MainActor
    @Test func aPageBelowAToolbarIsAskedAgainAfterAnEarlyNo() async throws {
        let script = Script([false, true])
        let cache = FullscreenProbeCache(windowCheck: { _ in script.next(false) })
        let window = [CGDirectDisplayID(3): FullscreenProbe(pid: 9, window: 3, frame: Self.page)]
        func settle() async throws {
            for _ in 0..<2000 where !cache.pending.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        #expect(cache.update(window, now: 100).isEmpty)
        try await settle()
        #expect(cache.update(window, now: 100.5).isEmpty && cache.pending.isEmpty, "waits before asking again")
        #expect(cache.undecided == [3])
        _ = cache.update(window, now: 101.1)
        try await settle()
        #expect(cache.update(window, now: 101.2) == [3])
        #expect(cache.undecided.isEmpty)
    }

    @MainActor
    @Test func aMaximizedWindowIsNotAskedForever() async throws {
        let script = Script(Array(repeating: false, count: 50))
        let cache = FullscreenProbeCache(windowCheck: { _ in script.next(false) })
        let window = [CGDirectDisplayID(3): FullscreenProbe(pid: 9, window: 3, frame: Self.page)]
        for second in 0..<20 {
            #expect(cache.update(window, now: 100 + 2 * Double(second)).isEmpty)
            for _ in 0..<2000 where !cache.pending.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        #expect(script.confirmedFlags.count == 4)
        #expect(cache.undecided.isEmpty)
    }

    @MainActor
    @Test func aBusyAppIsNotTakenAsANo() async throws {
        let script = Script(Array(repeating: nil, count: 6) + [true])
        let cache = FullscreenProbeCache(windowCheck: { _ in script.next(false) })
        let window = [CGDirectDisplayID(3): FullscreenProbe(pid: 9, window: 3, frame: Self.page)]
        for second in 0..<7 {
            _ = cache.update(window, now: 100 + 2 * Double(second))
            for _ in 0..<2000 where !cache.pending.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        }
        #expect(cache.update(window, now: 120) == [3])
    }

    @Test func aPageBelowAToolbarIsFullscreenButNotAPlayer() {
        let chrome = PanelManager.FullscreenCoverCandidate(
            pid: 102, windowId: 10, ownerName: "Google Chrome", layer: 0,
            bounds: WindowBounds(x: 2560, y: -639, width: 3840, height: 2079))
        #expect(PanelManager.insetCandidates([chrome], displays: [3: Self.display], currentProcessId: 1).keys.sorted() == [3])
        func observe(_ confirmed: Set<CGDirectDisplayID>) -> PanelManager.FullscreenDisplayObservation {
            PanelManager.fullscreenDisplayObservation(windows: [], candidates: [chrome], displayBoundsById: [3: Self.display],
                                                      currentProcessId: 1, confirmedInsetDisplays: confirmed, mediaOnly: true)
        }
        #expect(observe([]).coveredDisplayIds.isEmpty)
        #expect(observe([3]).coveredDisplayIds == [3])
        #expect(observe([3]).mediaDisplayIds.isEmpty && observe([3]).videoCandidates.isEmpty)
    }

    @Test func aFadingMessageIsNotPartOfAVideo() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        func media(_ companion: WindowBounds) -> Set<CGDirectDisplayID> {
            PanelManager.fullscreenDisplayObservation(
                windows: [],
                candidates: [
                    .init(pid: 102, windowId: 10, ownerName: "Google Chrome", layer: 0,
                          bounds: WindowBounds(x: 0, y: 0, width: 1440, height: 900)),
                    .init(pid: 102, windowId: 11, ownerName: "Google Chrome", layer: 999, bounds: companion, alpha: 0),
                ],
                displayBoundsById: [1: bounds], currentProcessId: 1, mediaOnly: true).mediaDisplayIds
        }
        #expect(media(WindowBounds(x: 500, y: 40, width: 451, height: 50)).isEmpty)
        #expect(media(WindowBounds(x: 0, y: 0, width: 1440, height: 39)) == [1])
    }
}
