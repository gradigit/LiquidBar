import AppKit

/// A tooltip that appears the moment the pointer arrives and vanishes the moment
/// it leaves, with no fade. AppKit's own tooltips wait about 1.5 s and then fade
/// out slowly, and neither can be changed through public API.
///
/// LiquidBar and LiquidScope share this file; LiquidScope links to it.
@MainActor
final class TipPanel {
    static let shared = TipPanel()

    private let panel: NSPanel
    private let label: NSTextField
    private let maxTextWidth: CGFloat = 340
    private let inset = NSSize(width: 7, height: 4)
    private(set) var text: String?

    private init() {
        label = NSTextField(wrappingLabelWithString: "")
        label.font = .toolTipsFont(ofSize: 0)
        label.textColor = .labelColor
        label.isSelectable = false
        label.drawsBackground = false
        label.isBordered = false
        label.lineBreakMode = .byWordWrapping

        let background = NSVisualEffectView()
        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 5
        background.layer?.masksToBounds = true
        background.addSubview(label)

        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = background
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { TipPanel.shared.hide() } }
    }

    var isVisible: Bool { panel.isVisible }

    /// Shows `text` just below the pointer, kept on the pointer's screen.
    func show(_ text: String, at pointer: NSPoint = NSEvent.mouseLocation) {
        guard !text.isEmpty else { hide(); return }
        if self.text != text {
            self.text = text
            label.stringValue = text
        }
        let fitted = label.sizeThatFits(NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude))
        let textSize = NSSize(width: ceil(min(fitted.width, maxTextWidth)), height: ceil(fitted.height))
        label.frame = NSRect(x: inset.width, y: inset.height, width: textSize.width, height: textSize.height)
        let size = NSSize(width: textSize.width + inset.width * 2, height: textSize.height + inset.height * 2)

        var origin = NSPoint(x: pointer.x + 2, y: pointer.y - 22 - size.height)
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            if origin.y < visible.minY + 4 { origin.y = pointer.y + 16 }
            origin.y = min(origin.y, visible.maxY - size.height - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    /// Changes the text of a tip on screen without moving it, so a reading that
    /// updates every second does not make the tip jump. Does nothing when hidden.
    func update(_ text: String) {
        guard panel.isVisible, self.text != text, !text.isEmpty else { return }
        let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        self.text = text
        label.stringValue = text
        let fitted = label.sizeThatFits(NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude))
        let textSize = NSSize(width: ceil(min(fitted.width, maxTextWidth)), height: ceil(fitted.height))
        label.frame = NSRect(x: inset.width, y: inset.height, width: textSize.width, height: textSize.height)
        let size = NSSize(width: textSize.width + inset.width * 2, height: textSize.height + inset.height * 2)
        panel.setFrame(NSRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height), display: true)
    }

    func hide() {
        text = nil
        if panel.isVisible { panel.orderOut(nil) }
    }
}
