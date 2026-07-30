import CoreGraphics
import Foundation
import QuartzCore
import Synchronization

final class DisplayReconfigurationGate: Sendable {
    static let shared = DisplayReconfigurationGate()
    static let defaultSuppressionDuration: CFTimeInterval = 30

    private let suppressUntil = Mutex<CFTimeInterval>(0)

    func noteDisplayChange(
        now: CFTimeInterval = CACurrentMediaTime(),
        duration: CFTimeInterval = defaultSuppressionDuration
    ) {
        suppressUntil.withLock { deadline in
            deadline = max(deadline, now + max(0, duration))
        }
    }

    func isSuppressed(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        suppressUntil.withLock { now < $0 }
    }
}

private let liquidBarDisplayReconfigurationCallback: CGDisplayReconfigurationCallBack = { displayId, flags, userInfo in
    guard let userInfo else { return }
    let observer = Unmanaged<DisplayReconfigurationObserver>.fromOpaque(userInfo).takeUnretainedValue()
    let observedAt = CFAbsoluteTimeGetCurrent()
    if flags.contains(.beginConfigurationFlag) {
        DisplayReconfigurationGate.shared.noteDisplayChange()
    }
    Task { @MainActor [weak observer] in
        observer?.handle(displayId: displayId, flags: flags, observedAt: observedAt)
    }
}

@MainActor
final class DisplayReconfigurationObserver {
    struct Event: Equatable {
        let displayId: CGDirectDisplayID
        let flags: CGDisplayChangeSummaryFlags
        let observedAt: CFAbsoluteTime

        var isBeginConfiguration: Bool {
            flags.contains(.beginConfigurationFlag)
        }
    }

    private let onEvent: (Event) -> Void
    private var isStarted = false

    init(onEvent: @escaping (Event) -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        guard !isStarted else { return }
        let result = CGDisplayRegisterReconfigurationCallback(
            liquidBarDisplayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
        if result == .success {
            isStarted = true
        } else {
            Log.event.error("Failed to register display reconfiguration callback result=\(result.rawValue)")
        }
    }

    func stop() {
        guard isStarted else { return }
        CGDisplayRemoveReconfigurationCallback(
            liquidBarDisplayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
        isStarted = false
    }

    fileprivate func handle(
        displayId: CGDirectDisplayID,
        flags: CGDisplayChangeSummaryFlags,
        observedAt: CFAbsoluteTime
    ) {
        guard isStarted else { return }
        onEvent(Event(displayId: displayId, flags: flags, observedAt: observedAt))
    }

}
