import AppKit

/// Draws the right-click menus for the README. The rows come from the app's own menus, with
/// demo data. macOS draws real menus only on screen, so this repeats their look offscreen.
@main @MainActor
enum ReadmeMenus {
    static let row: CGFloat = 24, gap: CGFloat = 11, inset: CGFloat = 6, text: CGFloat = 14, scale: CGFloat = 2
    static let font = NSFont.menuFont(ofSize: 13)

    static func size(_ menu: NSMenu) -> NSSize {
        let width = menu.items.map { ($0.title as NSString).size(withAttributes: [.font: font]).width + ($0.submenu == nil ? 0 : 26) }.max() ?? 0
        let height = menu.items.reduce(2 * inset) { $0 + ($1.isSeparatorItem ? gap : row) }
        return NSSize(width: ceil(width) + 2 * (inset + text) + 14, height: height)
    }

    /// Returns the top of the row named `open`, which is drawn selected.
    @discardableResult
    static func draw(_ menu: NSMenu, at origin: NSPoint, open: String? = nil) -> CGFloat {
        let frame = NSRect(origin: origin, size: size(menu))
        let shape = NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.set()
        NSColor(white: 0.17, alpha: 1).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.16).setStroke()
        shape.stroke()

        var y = frame.minY + inset, opened = frame.minY
        for item in menu.items {
            if item.isSeparatorItem {
                NSColor(white: 1, alpha: 0.14).setFill()
                NSRect(x: frame.minX + inset + text, y: y + gap / 2, width: frame.width - 2 * (inset + text), height: 1).fill()
                y += gap
                continue
            }
            if item.title == open {
                opened = y
                NSColor.systemBlue.setFill()
                NSBezierPath(roundedRect: NSRect(x: frame.minX + inset, y: y, width: frame.width - 2 * inset, height: row), xRadius: 7, yRadius: 7).fill()
            }
            let color = NSColor(white: 1, alpha: item.action == nil && item.submenu == nil ? 0.3 : 0.92)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let height = (item.title as NSString).size(withAttributes: attributes).height
            (item.title as NSString).draw(at: NSPoint(x: frame.minX + inset + text, y: y + (row - height) / 2), withAttributes: attributes)
            if item.submenu != nil {
                let chevron = NSBezierPath()
                let x = frame.maxX - inset - 14, middle = y + row / 2
                chevron.move(to: NSPoint(x: x, y: middle - 4))
                chevron.line(to: NSPoint(x: x + 4, y: middle))
                chevron.line(to: NSPoint(x: x, y: middle + 4))
                chevron.lineWidth = 1.5
                color.setStroke()
                chevron.stroke()
            }
            y += row
        }
        return opened
    }

    static func main() throws {
        guard CommandLine.arguments.count > 1 else {
            print("usage: readme-menus <output.png>")
            exit(64)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        func menu(_ item: TaskbarItem?) -> NSMenu {
            let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
            view.zonesAvailable = true
            view.newWindowSupport = { _, _ in .available }
            view.contextInfo = { _ in .init(quit: ("Safari", 1)) }
            if let item {
                view.items = [item]
                view.itemRects = [(bundleId: item.bundleId, index: 0, rect: NSRect(x: 0, y: 0, width: 100, height: 32))]
            }
            let click = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 20, y: 16), modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            return view.menu(for: click)!
        }
        let window = menu(.window(id: WindowId(1), bundleId: "com.apple.Safari", title: "Start Page", appName: "Safari",
                                  isHidden: false, isMinimized: false, screenId: 1))
        let options = window.items.first { $0.title == L10n.tr("Options") }!.submenu!
        let bar = menu(nil)

        let margin: CGFloat = 26, space: CGFloat = 40
        let a = size(window), b = size(options), c = size(bar)
        let canvas = NSSize(width: 2 * margin + a.width + b.width - 4 + space + c.width, height: 2 * margin + max(a.height, c.height))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: canvas.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.27, blue: 0.42, alpha: 1), ending: NSColor(srgbRed: 0.11, green: 0.13, blue: 0.22, alpha: 1))!
            .draw(in: NSBezierPath(roundedRect: NSRect(origin: .zero, size: canvas), xRadius: 18, yRadius: 18), angle: 60)
        let top = draw(window, at: NSPoint(x: margin, y: canvas.height - margin - a.height), open: L10n.tr("Options"))
        draw(options, at: NSPoint(x: margin + a.width - 4, y: top - inset))
        draw(bar, at: NSPoint(x: canvas.width - margin - c.width, y: canvas.height - margin - c.height))
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("wrote", bitmap.pixelsWide, "x", bitmap.pixelsHigh)
    }
}
