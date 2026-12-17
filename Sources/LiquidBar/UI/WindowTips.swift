import AppKit

/// Shows a window's tooltips with `TipPanel`: at once, and gone without a fade.
///
/// Views keep using `toolTip` as usual. When the pointer reaches a view, its
/// `toolTip` moves into this class (and into the view's accessibility help, so
/// VoiceOver still reads it) and is cleared, so AppKit never shows its own slow
/// tooltip as well. To remove a tip that was already shown, call `setTip(nil, for:)`.
@MainActor
final class WindowTips {
    private static let adopted = NSMapTable<NSView, NSString>.weakToStrongObjects()

    private weak var window: NSWindow?
    private var monitor: Any?
    private weak var hovered: NSView?
    /// After a click, a key press or a scroll, the tip stays hidden until the
    /// pointer moves to another view, as with system tooltips.
    private var dismissedOnHovered = false

    init(window: NSWindow) {
        self.window = window
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        ) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    /// Stops watching the window and hides its tip.
    func invalidate() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hide()
    }

    /// Sets or clears a view's tip, including one already moved out of `toolTip`.
    static func setTip(_ text: String?, for view: NSView) {
        view.toolTip = nil
        if let text, !text.isEmpty {
            adopted.setObject(text as NSString, forKey: view)
        } else {
            adopted.removeObject(forKey: view)
        }
        view.setAccessibilityHelp(text)
    }

    /// The tip for a view, moving a new `toolTip` into place first.
    static func tip(for view: NSView) -> String? {
        if let text = view.toolTip, !text.isEmpty {
            setTip(text, for: view)
            return text
        }
        return adopted.object(forKey: view) as String?
    }

    /// The innermost view under a window point that has a tip, and the tip.
    static func target(in window: NSWindow, at point: NSPoint) -> (NSView, String)? {
        guard let content = window.contentView,
              var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return nil }
        while true {
            if let text = tip(for: view) { return (view, text) }
            guard view !== content, let parent = view.superview else { return nil }
            view = parent
        }
    }

    private func handle(_ event: NSEvent) {
        guard let window else { return }
        switch event.type {
        case .mouseMoved:
            guard event.window === window, window.isKeyWindow || window.isMainWindow,
                  let (view, text) = Self.target(in: window, at: event.locationInWindow) else {
                hide()
                return
            }
            if view !== hovered {
                hovered = view
                dismissedOnHovered = false
                TipPanel.shared.show(text)
            } else if !dismissedOnHovered, TipPanel.shared.text != text {
                TipPanel.shared.show(text)
            }
        default:
            if hovered != nil {
                dismissedOnHovered = true
                TipPanel.shared.hide()
            }
        }
    }

    private func hide() {
        hovered = nil
        dismissedOnHovered = false
        TipPanel.shared.hide()
    }
}
