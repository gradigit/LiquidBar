import Foundation
import IOKit.pwr_mgt

/// Whether a process is asking macOS to keep the display on, as browsers and players do
/// while a video plays. Public, needs no permission, and says nothing about the content.
enum DisplayAwake {
    static func isRequested(by pid: pid_t) -> Bool {
        var result: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&result) == kIOReturnSuccess,
              let byProcess = result?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return keepsDisplayOn(byProcess[NSNumber(value: pid)] ?? [])
    }

    static func keepsDisplayOn(_ assertions: [[String: Any]]) -> Bool {
        assertions.contains {
            guard let type = $0[kIOPMAssertionTypeKey] as? String,
                  ($0[kIOPMAssertionLevelKey] as? Int ?? Int(kIOPMAssertionLevelOn)) != Int(kIOPMAssertionLevelOff) else { return false }
            return type == kIOPMAssertionTypeNoDisplaySleep || type == kIOPMAssertionTypePreventUserIdleDisplaySleep
        }
    }
}
