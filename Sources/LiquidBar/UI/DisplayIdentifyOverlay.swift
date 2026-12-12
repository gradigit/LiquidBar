import AppKit

/// Shows a large number in the middle of each display for a few seconds, like Windows'
/// "Identify" button, so the user can tell which display has which number.
@MainActor
final class DisplayIdentifyOverlay {
    static let shared = DisplayIdentifyOverlay()

    private var panels: [NSPanel] = []
    private var hideWorkItem: DispatchWorkItem?

    func show(numbers: [CGDirectDisplayID: Int], names: [CGDirectDisplayID: String], duration: TimeInterval = 3) {
        hide()
        for screen in NSScreen.screens {
            guard let displayId = screen.displayId, let number = numbers[displayId] else { continue }
            let panel = makePanel(number: number, name: names[displayId] ?? "", on: screen)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func makePanel(number: Int, name: String, on screen: NSScreen) -> NSPanel {
        let size = NSSize(width: 260, height: 230)
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 24
        background.layer?.masksToBounds = true

        let numberLabel = NSTextField(labelWithString: "\(number)")
        numberLabel.font = NSFont.systemFont(ofSize: 140, weight: .semibold)
        numberLabel.alignment = .center
        numberLabel.frame = NSRect(x: 0, y: 50, width: size.width, height: 170)

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.frame = NSRect(x: 12, y: 22, width: size.width - 24, height: 22)

        background.addSubview(numberLabel)
        background.addSubview(nameLabel)
        panel.contentView = background
        return panel
    }
}
