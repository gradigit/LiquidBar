import AppKit

/// Renders the bar's hover drawers (CPU, memory, Codex and Claude usage) with
/// fixed demo data for the README. The views are the app's own MetricDrawer,
/// drawn offscreen in a window that is never shown.
@main
enum ReadmeDrawers {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count > 1 else {
            print("usage: readme-drawers <output.png>")
            exit(64)
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let history: [Float] = [22, 26, 24, 31, 29, 35, 33, 41, 38, 52, 61, 58, 66, 72, 69, 74, 71, 68, 64, 66]
        var visuals: [String: SystemIndicatorVisual] = [:]
        for (metric, value, text) in [(SystemIndicatorMetric.cpu, 64, "64%"), (.gpu, 18, "18%"), (.ram, 71, "71%"),
                                     (.thermal, 58, "58°C"), (.codex, 62, "62%"), (.claude, 48, "48%")] {
            let curve = metric == .ram ? history.map { 55 + $0 * 0.22 } : history
            visuals[metric.id] = SystemIndicatorVisual(metric: metric, mode: .graph, label: metric.label, valueText: text,
                                                       valuePercent: Float(value), history: curve + [Float(value)], severity: 0.2)
        }
        var cpu = visuals["system.cpu"]!
        let zero = [UInt32](repeating: 0, count: Int(CPU_STATE_MAX))
        var ticks = zero
        ticks[Int(CPU_STATE_USER)] = 49
        ticks[Int(CPU_STATE_SYSTEM)] = 15
        ticks[Int(CPU_STATE_IDLE)] = 36
        cpu.cpuShare = CPUShare(previous: zero, current: ticks)

        // pid ppid %cpu rss(KiB) tty command, as ps prints them.
        let rows = ProcessUsage.parse("""
            601 1 2.4 412000 ?? /usr/local/bin/claude
            611 601 168.2 598000 ?? /usr/bin/swift-frontend
            612 601 151.7 556000 ?? /usr/bin/swift-frontend
            613 601 139.9 523000 ?? /usr/bin/swift-frontend
            614 601 9.6 889000 ?? /usr/bin/swift-build
            701 1 1.1 98000 ?? /usr/local/bin/codex
            702 701 11.8 618000 ?? /usr/local/bin/node
            1180 1 38.4 4930000 ?? /Applications/Safari.app/Contents/MacOS/Safari
            412 1 21.6 970000 ?? /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
            1302 1 4.2 524000 ?? /System/Applications/Mail.app/Contents/MacOS/Mail
            """)
        let sessions: [Int32: AgentProcessSession] = [
            601: AgentProcessSession(id: UUID(uuidString: "8F2C19A0-6B1D-4E7A-9C3B-2D5E8A1F0C47")!, service: "Claude",
                                     title: "LiquidBar · Release build"),
            701: AgentProcessSession(id: UUID(uuidString: "3B7E01D4-92AF-4C18-B5E6-7A0D3F9C2E51")!, service: "Codex",
                                     title: "docs · Zones guide")
        ]
        let cpuLeaders = ProcessUsage.leaders(rows: rows, metric: .cpu, sessions: sessions) { _ in nil }
        let ramLeaders = ProcessUsage.leaders(rows: rows, metric: .ram, sessions: sessions) { _ in nil }

        let now = Date()
        func usage(_ service: AIUsageService, fiveHour: Double, weekly: Double, hours: Double, days: Double) -> AIUsageSnapshot {
            AIUsageSnapshot(service: service,
                            fiveHour: AIUsageWindow(usedPercent: fiveHour, durationMinutes: 300,
                                                    resetsAt: now.addingTimeInterval(hours * 3600)),
                            weekly: AIUsageWindow(usedPercent: weekly, durationMinutes: 10080,
                                                  resetsAt: now.addingTimeInterval(days * 86400)),
                            fetchedAt: now)
        }
        var codex = visuals["system.codex"]!
        codex.accounts = [.init(name: "Personal", reading: usage(.codex, fiveHour: 19, weekly: 38, hours: 2.6, days: 4.4), named: true),
                          .init(name: "Team", reading: usage(.codex, fiveHour: 7, weekly: 26, hours: 4.1, days: 2.2), named: true)]
        var claude = visuals["system.claude"]!
        claude.accounts = [.init(name: "Personal", reading: usage(.claude, fiveHour: 31, weekly: 52, hours: 1.4, days: 3.3), named: true),
                           .init(name: "Team", reading: usage(.claude, fiveHour: 12, weekly: 44, hours: 3.2, days: 5.1), named: true)]

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let panel = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        let view = MetricDrawer()
        panel.contentView = view
        func image(_ data: MetricDrawerContent) throws -> NSBitmapImageRep {
            panel.setContentSize(data.size)
            view.update(data)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        let tiles: [NSBitmapImageRep] = try [
            image(MetricDrawerContent(cpu, visuals: visuals, leaders: cpuLeaders)),
            image(MetricDrawerContent(visuals["system.ram"]!, visuals: visuals, leaders: ramLeaders)),
            image(MetricDrawerContent(codex, visuals: visuals)),
            image(MetricDrawerContent(claude, visuals: visuals))
        ]
        precondition(!panel.isVisible && !app.isActive)

        // Two columns, top aligned. The drawers are translucent like the real
        // panel, so they sit on a dark surface the way they do over a desktop.
        let gap = 56, margin = 64
        let column = tiles.map(\.pixelsWide).max()!
        let rowHeights = [max(tiles[0].pixelsHigh, tiles[1].pixelsHigh), max(tiles[2].pixelsHigh, tiles[3].pixelsHigh)]
        let width = column * 2 + gap + margin * 2
        let height = rowHeights[0] + rowHeights[1] + gap + margin * 2
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: canvas) else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0.075, green: 0.082, blue: 0.098, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: 40, yRadius: 40).fill()
        for (index, tile) in tiles.enumerated() {
            let x = margin + (index % 2) * (column + gap)
            let rowTop = margin + (index < 2 ? 0 : rowHeights[0] + gap)
            let y = height - rowTop - tile.pixelsHigh
            tile.draw(in: NSRect(x: x, y: y, width: tile.pixelsWide, height: tile.pixelsHigh), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = canvas.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: output)
        print("Wrote \(output.path) \(width)x\(height)")
    }
}
