import AppKit

struct MetricDrawerContent: Equatable {
    let focus: SystemIndicatorVisual
    let others: [SystemIndicatorVisual]
    let leaders: [ProcessUsage.Leader]
    let profiles: String

    init(_ focus: SystemIndicatorVisual, visuals: [String: SystemIndicatorVisual],
         leaders: [ProcessUsage.Leader] = [], profiles: String = "") {
        self.focus = focus
        self.leaders = leaders
        self.profiles = profiles
        let now = Date()
        accounts = focus.accounts.map { account in
            let reading = account.reading
            let windows = [reading?.weekly, reading?.fiveHour, reading?.other].compactMap { $0 }
                .filter { $0.resetsAt.map { $0 > now } ?? true }
            return AccountRow(name: account.name, windows: windows, fetchedAt: reading?.fetchedAt,
                              signedOut: account.signedOut)
        }
        let hardware: [SystemIndicatorMetric] = [.cpu, .ram, .gpu, .thermal]
        others = hardware.filter { $0 != focus.metric }.compactMap { visuals[$0.id] }
    }

    var agent: Bool { focus.metric == .codex || focus.metric == .claude }
    var lines: [String] {
        guard agent, accounts.isEmpty else { return [] }
        return [focus.toolTipText, profiles].flatMap { $0.split(separator: "\n").map(String.init) }
    }

    struct AccountRow: Equatable {
        let name: String
        let windows: [AIUsageWindow]
        let fetchedAt: Date?
        var signedOut = false
        var status: String? {
            windows.isEmpty ? L10n.tr(signedOut ? "Signed out" : "Usage unavailable") : nil
        }
        var height: CGFloat { windows.isEmpty ? 38 : 11 + 56 * CGFloat(windows.count) }

        func period(_ window: AIUsageWindow) -> String {
            switch window.durationMinutes {
            case 10080: L10n.tr("Weekly")
            case 300: L10n.tr("5 hours")
            default: L10n.tr("%d minutes", window.durationMinutes)
            }
        }

        func timing(_ window: AIUsageWindow) -> String {
            func formatted(_ date: Date) -> String {
                date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            }
            var parts: [String] = []
            if let reset = window.resetsAt { parts.append(L10n.tr("Resets %@", formatted(reset))) }
            if let fetchedAt, Date().timeIntervalSince(fetchedAt) >= 3600 {
                parts.append(L10n.tr("As of %@", formatted(fetchedAt)))
            }
            return parts.joined(separator: "   ·   ")
        }
    }
    let accounts: [AccountRow]

    var heading: String {
        focus.metric == .cpu ? L10n.tr("Top processes · Total CPU") : L10n.tr("Top processes · resident memory")
    }
    var destination: String {
        switch focus.metric {
        case .cpu, .ram, .gpu: "LiquidScope"
        case .thermal: L10n.tr("Activity Monitor")
        case .codex, .claude: focus.label
        }
    }
    var title: String {
        switch focus.metric {
        case .cpu: L10n.tr("Processor")
        case .ram: L10n.tr("Memory")
        case .gpu: L10n.tr("Graphics")
        case .thermal: L10n.tr("Temperature")
        default: focus.label
        }
    }
    var subtitle: String {
        if agent { return L10n.tr("Usage remaining") }
        guard focus.metric != .thermal, focus.valuePercent != nil, focus.history.count > 1,
              let peak = focus.history.max() else { return L10n.tr("This Mac") }
        return L10n.tr("Recent peak %@", "\(Int(peak.rounded()))%")
    }
    var breakdown: [(String, String, NSColor)] {
        guard focus.metric == .cpu, focus.valuePercent != nil, let share = focus.cpuShare else { return [] }
        func value(_ number: Double) -> String { String(format: "%.1f%%", number) }
        return [(L10n.tr("User"), value(share.user), .systemBlue),
                (L10n.tr("System"), value(share.system), .systemOrange),
                (L10n.tr("Idle"), value(share.idle), .secondaryLabelColor)]
    }
    var thermalStateOnly: Bool { focus.metric == .thermal && !focus.valueText.contains("°") }
    var heroHeight: CGFloat {
        if !accounts.isEmpty { return accounts.reduce(44) { $0 + $1.height } }
        if agent || focus.valuePercent == nil || thermalStateOnly { return 82 }
        return focus.cpuShare == nil ? 134 : 162
    }
    var summaryHeight: CGFloat { others.isEmpty ? 0 : 79 }
    var size: NSSize {
        let programs = leaders.reduce(0) { $0 + $1.programs.count }
        let extra = agent && accounts.isEmpty ? 22 + CGFloat(lines.count) * 23 : leaders.isEmpty ? 0 : 42 + CGFloat(leaders.count) * 36 + CGFloat(programs) * 15
        return NSSize(width: 360, height: 10 + heroHeight + summaryHeight + extra + 36)
    }
}

// Single, non-interactive drawing surface. No timeline, observers or display link.
@MainActor
final class MetricDrawer: NSView {
    override var isFlipped: Bool { true }
    private(set) var content: MetricDrawerContent?

    func update(_ next: MetricDrawerContent?) {
        guard next != content else { return }
        content = next
        needsDisplay = true
        guard let next else { setAccessibilityLabel(nil); return }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        var descriptions = [next.accounts.isEmpty ? next.focus.toolTipText : next.title + " " + next.subtitle]
        descriptions += next.breakdown.map { $0.0 + " " + $0.1 }
        for row in next.accounts {
            descriptions.append([row.name, row.status].compactMap { $0 }.joined(separator: " "))
            for window in row.windows {
                descriptions.append("\(row.period(window)) \(Int(window.remainingPercent.rounded()))% \(row.timing(window))")
            }
        }
        descriptions += next.others.map(\.toolTipText)
        if !next.leaders.isEmpty { descriptions.append(next.heading) }
        descriptions += next.leaders.map { "\($0.name) \($0.context) \($0.amount) " + $0.programs.joined(separator: " ") }
        descriptions.append(next.profiles)
        setAccessibilityLabel(descriptions.joined(separator: "\n"))
    }

    private func tint(_ metric: SystemIndicatorMetric) -> NSColor {
        switch metric {
        case .cpu: .systemBlue
        case .ram: .systemPurple
        case .gpu: .systemPink
        case .thermal, .claude: .systemOrange
        case .codex: .systemTeal
        }
    }

    private func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
                       _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                       _ color: NSColor = .labelColor, right: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = right ? .right : .left
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        (text as NSString).draw(in: NSRect(x: x, y: y, width: width, height: ceil(size * 1.45)),
                                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    private func fill(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func meter(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ ratio: Double, _ color: NSColor) {
        fill(NSRect(x: x, y: y, width: width, height: 5), 2.5, .quaternaryLabelColor)
        if ratio > 0 {
            fill(NSRect(x: x, y: y, width: width * min(1, ratio), height: 5), 2.5, color)
        }
    }

    private func chart(_ visual: SystemIndicatorVisual, _ color: NSColor) {
        let plot = NSRect(x: 24, y: 76, width: 312, height: 53)
        for y in [plot.minY, plot.midY, plot.maxY] {
            fill(NSRect(x: 24, y: y, width: 312, height: 0.5), 0, .separatorColor)
        }
        guard let current = visual.valuePercent else { return }
        let history = visual.history.isEmpty ? [current] : visual.history
        let step = plot.width / CGFloat(max(history.count - 1, 15))
        let path = NSBezierPath()
        for (index, value) in history.enumerated() {
            let point = NSPoint(x: plot.maxX - CGFloat(history.count - 1 - index) * step,
                                y: plot.maxY - plot.height * CGFloat(min(100, max(0, value))) / 100)
            if index == 0 { path.move(to: point) } else { path.line(to: point) }
        }
        let tip = path.currentPoint
        color.setStroke()
        path.lineWidth = 2
        path.lineJoinStyle = .round
        path.stroke()
        path.line(to: NSPoint(x: plot.maxX, y: plot.maxY))
        path.line(to: NSPoint(x: plot.maxX - step * CGFloat(history.count - 1), y: plot.maxY))
        path.close()
        NSGradient(starting: color.withAlphaComponent(0.36), ending: color.withAlphaComponent(0.02))?.draw(in: path, angle: 90)
        fill(NSRect(x: tip.x - 3, y: tip.y - 3, width: 6, height: 6), 3, color)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let data = content else { return }
        let focus = data.focus
        let accent = tint(focus.metric)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let surface = dark ? NSColor.white.withAlphaComponent(0.075) : NSColor.white.withAlphaComponent(0.86)
        fill(bounds, 20, (dark ? NSColor.black : NSColor(white: 0.88, alpha: 1)).withAlphaComponent(dark ? 0.34 : 0.64))
        let hero = NSRect(x: 10, y: 10, width: 340, height: data.heroHeight)
        fill(hero, 14, surface)
        fill(hero, 14, accent.withAlphaComponent(0.08))
        fill(NSRect(x: 24, y: 29, width: 9, height: 9), 4.5, accent)
        label(data.title, 39, 24, 117, 14, .semibold)
        if !data.accounts.isEmpty {
            label(data.subtitle, 150, 26, 186, 11, .medium, .secondaryLabelColor, right: true)
            var top: CGFloat = 56
            for row in data.accounts {
                if top > 56 { fill(NSRect(x: 24, y: top - 7, width: 312, height: 0.5), 0, .separatorColor) }
                label(row.name, 24, top, 180, 14, .semibold)
                if let status = row.status {
                    label(status, 204, top, 132, 12, .medium, .secondaryLabelColor, right: true)
                }
                for (index, window) in row.windows.enumerated() {
                    let y = top + CGFloat(index) * 56
                    label(row.period(window), 204, y + 2, 75, 11, .medium, .secondaryLabelColor, right: true)
                    label("\(Int(window.remainingPercent.rounded()))%", 280, y - 3, 56, 18, .semibold, .labelColor, right: true)
                    meter(24, y + 23, 312, window.remainingPercent / 100, accent)
                    label(row.timing(window), 24, y + 33, 312, 10.5, .regular, .secondaryLabelColor)
                }
                top += row.height
            }
        } else {
            label(data.subtitle, 24, 46, 140, 11, .medium, .secondaryLabelColor)
            label(focus.valueText, 155, 19, 182, 32, .semibold, .labelColor, right: true)
            if data.heroHeight == 82 {
                if let value = focus.valuePercent, !data.thermalStateOnly { meter(24, 72, 312, Double(value) / 100, accent) }
            } else {
                chart(focus, accent)
                for (index, part) in data.breakdown.enumerated() {
                    let x = 24 + CGFloat(index) * 108
                    fill(NSRect(x: x, y: 150, width: 7, height: 7), 3.5, part.2)
                    label(part.0, x + 11, 146, 43, 11, .medium, .secondaryLabelColor)
                    label(part.1, x + 53, 146, 43, 11, .semibold, .labelColor, right: true)
                }
            }
        }
        var y = hero.maxY
        if !data.others.isEmpty {
            let width = 312 / CGFloat(data.others.count)
            fill(NSRect(x: 10, y: y + 8, width: 340, height: 71), 14, surface)
            for (i, item) in data.others.enumerated() {
                let x = 24 + width * CGFloat(i)
                label(item.label, x, y + 17, width - 8, 10, .semibold, .secondaryLabelColor)
                label(item.valueText, x, y + 32, width - 5, 16, .semibold)
                meter(x, y + 60, width - 13, Double(item.valuePercent ?? 0) / 100, tint(item.metric))
            }
            y += data.summaryHeight
        }
        if data.agent && data.accounts.isEmpty {
            fill(NSRect(x: 10, y: y + 8, width: 340, height: bounds.height - y - 44), 14, surface)
            for (index, line) in data.lines.enumerated() {
                label(line, 24, y + 16 + CGFloat(index) * 23, 312, 12, index == 0 ? .semibold : .regular)
            }
        } else if !data.leaders.isEmpty {
            fill(NSRect(x: 10, y: y + 8, width: 340, height: bounds.height - y - 44), 14, surface)
            label(data.heading, 24, y + 19, 312, 12, .semibold, .secondaryLabelColor)
            y += 41
            for row in data.leaders {
                label(row.name, 24, y, 222, 13, .medium)
                label(row.amount, 246, y, 90, 13, .semibold, .labelColor, right: true)
                label(row.context, 24, y + 16, 200, 10.5, .regular, .secondaryLabelColor)
                let capacity = focus.metric == .cpu ? Double(ProcessUsage.cores * 100) : Double(ProcessInfo.processInfo.physicalMemory) / 1024
                meter(232, y + 21, 104, row.score / capacity, accent)
                for program in row.programs {
                    label(program, 24, y + 30, 312, 10.5, .medium, .secondaryLabelColor)
                    y += 15
                }
                y += 36
            }
        }
        label(L10n.tr("Click puck to open %@  ↗", data.destination), 20, bounds.height - 26, 320, 11, .medium, .secondaryLabelColor, right: true)
    }
}
