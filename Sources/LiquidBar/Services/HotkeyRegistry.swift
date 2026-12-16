import Carbon
import Foundation

/// Registers many global hotkeys through Carbon `RegisterEventHotKey`, the mechanism
/// Rectangle, AeroSpace and Amethyst use. It needs no Input Monitoring permission and
/// fires on key-down. A press arrives on the main thread.
final class HotkeyRegistry {
    struct Binding: Equatable, Sendable {
        let name: String
        let shortcut: HotkeyShortcut
    }

    private static let signature: OSType = 0x4C42_5743 // "LBWC"

    private let onPress: (String) -> Void
    private var handlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var namesById: [UInt32: String] = [:]
    private var currentBindings: [Binding] = []
    /// Bindings that failed to register, with the Carbon status (for example when another
    /// app already holds the same combination).
    private(set) var failures: [String: OSStatus] = [:]

    init(onPress: @escaping (String) -> Void) {
        self.onPress = onPress
        installHandler()
    }

    deinit {
        unregisterAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    /// Replaces all registered hotkeys. Returns the bindings that failed.
    @discardableResult
    func setBindings(_ bindings: [Binding]) -> [String: OSStatus] {
        // Same list: nothing to do unless a binding failed. Another app may have freed it.
        guard bindings != currentBindings || !failures.isEmpty else { return failures }
        unregisterAll()
        currentBindings = bindings
        for (index, binding) in bindings.enumerated() {
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.shortcut.keyCode,
                binding.shortcut.modifiers,
                EventHotKeyID(signature: Self.signature, id: id),
                GetEventDispatcherTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
                namesById[id] = binding.name
            } else {
                failures[binding.name] = status
                Log.ui.error("Failed to register window command hotkey \(binding.name, privacy: .public) status=\(status)")
            }
        }
        return failures
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        namesById.removeAll()
        failures.removeAll()
        currentBindings = []
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let userData = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                let registry = Unmanaged<HotkeyRegistry>.fromOpaque(userData).takeUnretainedValue()
                return registry.handle(event) ? noErr : OSStatus(eventNotHandledErr)
            },
            1,
            &spec,
            userData,
            &handlerRef
        )
        if status != noErr {
            Log.ui.error("Failed to install window command hotkey handler status=\(status)")
        }
    }

    /// Returns false for hotkeys registered by someone else so they reach their handler.
    private func handle(_ event: EventRef) -> Bool {
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == Self.signature,
              let name = namesById[hotKeyID.id] else {
            return false
        }
        onPress(name)
        return true
    }
}
