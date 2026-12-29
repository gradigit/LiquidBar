// Compiled against both trees by compare_replay.py. No app run loop, UI events,
// capture, settings writes, AX requests, or export of live window/process data.
import AppKit
import CryptoKit
import Darwin

#if REFERENCE_BUILD
// Only adapt the types and entry point. Run both ranking calls as in the
// original sample(), leaving ownership, sorting and formatting to that tree.
typealias WindowServerRow = [CFString: Any]
extension ProcessUsage {
    static func rankings(rows: [Int32: Row], sessions: [Int32: AgentProcessSession],
                         project: (Int32) -> String?) -> [SystemIndicatorMetric: [Leader]] {
        [.cpu: leaders(rows: rows, metric: .cpu, sessions: sessions, project: project),
         .ram: leaders(rows: rows, metric: .ram, sessions: sessions, project: project)]
    }
}
#endif

@main @MainActor
enum PerformanceReplay {
    static func cpu() -> Double {
        var r = rusage()
        precondition(getrusage(RUSAGE_SELF, &r) == 0)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1e6
            + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec)
    }

    static func childCPU() -> Double {
        var r = rusage()
        precondition(getrusage(RUSAGE_CHILDREN, &r) == 0)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1e6
            + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec)
    }

    static func measure(_ label: String, _ iterations: Int, warm: Bool = true, _ body: (Int) -> Int) {
        // Start the timed changing-input cases on a different value.
        if warm { _ = autoreleasepool { body(1) } }
        var count = 0
        let children = childCPU(), start = cpu(), wall = CACurrentMediaTime()
        for i in 0..<iterations { count &+= autoreleasepool { body(i) } }
        let us = (CACurrentMediaTime() - wall) * 1e6
        let used = cpu() - start, child = childCPU() - children
        let n = Double(iterations)
        print("time", label, used/n, us/n, child/n, count)
    }

    // All reference rows printed below are artificial.
    static func window(_ i: Int, display: UInt32 = 1) -> WindowInfo {
        WindowInfo(id: WindowId(UInt32(i)), bundleId: BundleId("sf:folder"),
                   appName: "Folder", title: "Project \(i) - 긴 이름",
                   isHidden: false, isMinimized: i % 11 == 0, monitorId: MonitorId(display),
                   bounds: WindowBounds(x: Double(i*100), y: 30, width: 800, height: 600))
    }

    @MainActor final class Bars {
        let renderer = NativeBarRenderer()
        let icons = IconCache()
        var config = Config()
        var parts: [[TaskbarItem]]
        let widths: [Float]
        let views: [NativeBarView]
        let payloads: [SystemIndicatorPayload]

        init(_ counts: [Int], _ widths: [Float], preset: SystemIndicatorChipPreset = .dense,
             placement: SystemIndicatorPlacement = .rightCorner, watermark: Bool = false,
             varying: Bool = false) {
            config.fontSize = 11
            config.iconSize = 24
            config.maxItemWidth = 150
            config.maxTitleWidth = 120
            config.itemSizing = .uniform
            config.systemIndicatorChipPreset = preset
            config.systemIndicatorPlacement = placement
            self.widths = widths
            var next = 1
            parts = counts.enumerated().map { d, count in
                let display = UInt32(d+1)
                var items: [TaskbarItem] = []
                if d == 0 { items.append(.pinnedApp(bundleId: "sf:star", screenId: display)) }
                for _ in 0..<count {
                    let w = window(next, display: display)
                    items.append(.window(id: w.id, bundleId: w.bundleId.raw, title: w.title, appName: w.appName,
                                         isHidden: w.isHidden, isMinimized: w.isMinimized, screenId: display))
                    next += 1
                }
                return items
            }
            views = widths.map { w in
                let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: CGFloat(w), height: 32))
                view.configure(scale: 2)
                return view
            }
            let readings = varying ? Array(0...100) : [1, 9, 45, 100, 88, 19, 52, 0]
            payloads = readings.map { reading in
                var items = [TaskbarItem](), visuals = [String: SystemIndicatorVisual]()
                for metric in [SystemIndicatorMetric.cpu, .ram, .claude, .codex] {
                    let branded = metric == .claude || metric == .codex
                    let value: Int
                    switch metric {
                    case .cpu: value = reading
                    case .ram: value = varying ? 57 + reading / 7 : reading
                    case .claude: value = varying ? 15 : reading
                    case .codex: value = varying ? 42 : reading
                    default: preconditionFailure()
                    }
                    let text = "\(value)%"
                    items.append(.customText(id: metric.id, text: text, screenId: nil))
                    visuals[metric.id] = SystemIndicatorVisual(
                        metric: metric, mode: .percentage, label: metric.label, valueText: text,
                        valuePercent: Float(value), history: [8, 100, Float(value)],
                        severity: Float(value)/100, iconKey: branded ? "sf:star" : nil,
                        iconPresentation: branded && watermark ? .watermark : .inline,
                        toolTipOverride: branded ? "Provider usage \(text)" : nil)
                }
                return SystemIndicatorPayload(items: items, visuals: visuals)
            }
            for d in widths.indices {
                renderer.registerPanel(displayId: UInt32(d+1), barWidth: widths[d], barHeight: 32, scale: 2)
            }
        }

        func rename(_ step: Int, all: Bool) {
            for d in parts.indices {
                for index in parts[d].indices {
                    guard case let .window(id, bundle, _, app, hidden, mini, screen, pin) = parts[d][index],
                          all || id.raw == 2 else { continue }
                    let title = step.isMultiple(of: 2) ? "문서 \(id.raw) (\(step))" : "Project \(id.raw) - revision \(step)"
                    parts[d][index] = .window(id: id, bundleId: bundle, title: title, appName: app,
                                              isHidden: hidden, isMinimized: mini, screenId: screen, pin: pin)
                }
            }
        }

        func tick(_ step: Int, compare: Bool = false, showMetrics: Bool = true) -> Int {
            let metrics = showMetrics ? payloads[step % payloads.count] : SystemIndicatorPayload(items: [], visuals: [:])
            var total = 0
            #if !REFERENCE_BUILD
            var indicatorToolTips: [String: String]?
            #endif
            for d in widths.indices {
                let display = UInt32(d+1)
                let focused: UInt32 = showMetrics ? 2 : UInt32(1 + step % 3)
                let focus = FocusInfo(windowId: d == 0 ? focused : nil, bundleId: nil, tabGroupId: nil)
                let source = parts[d] + metrics.items
                let plan = renderer.overflowPlan(for: source, config: config, primaryLength: widths[d],
                    displayId: display, focus: focus, systemIndicatorVisuals: metrics.visuals)
                let result = renderer.updateItems(plan.items, config: config, iconCache: icons,
                    displayId: display, focus: focus, systemIndicatorVisuals: metrics.visuals)
                guard let snapshot = renderer.snapshot(displayId: display) else { preconditionFailure() }
                if result == .rebuiltStaticState {
                    #if REFERENCE_BUILD
                    views[d].applySnapshot(snapshot, fontSize: CGFloat(config.fontSize), barHeight: 32,
                                           systemIndicatorVisuals: metrics.visuals)
                    #else
                    views[d].applySnapshot(snapshot, fontSize: CGFloat(config.fontSize), barHeight: 32,
                                           systemIndicatorVisuals: metrics.visuals, sharedIndicatorToolTips: indicatorToolTips)
                    if widths.count > 1, !metrics.visuals.isEmpty {
                        indicatorToolTips = views[d].systemIndicatorToolTipTextByMetricId
                    }
                    #endif
                    renderer.markLayerSynced(displayId: display)
                }
                total += snapshot.items.count
                if compare {
                    for item in snapshot.items {
                        guard case .customText(let id, _, _) = item.item, let visual = metrics.visuals[id] else { continue }
                        #if REFERENCE_BUILD
                        print("ref tip", id, visual.toolTipText)
                        #else
                        print("ref tip", id, views[d].systemIndicatorToolTipTextByMetricId[id]!)
                        #endif
                    }
                    print("ref bar", plan.sourceIndices.map { $0 ?? -1 }, plan.overflowWindowIds.map(\.raw))
                    for item in snapshot.items {
                        print("ref item", item.identity, item.title, item.rect, item.iconRect,
                              item.titleRect, item.iconOpacity, item.alpha, item.isDimmed)
                    }
                    for element in snapshot.decorations {
                        print("ref decoration", element.kind, element.rect, element.cornerRadius, element.alpha,
                              element.itemIndex ?? -1, element.usesLayeredGlass, element.visualDepth)
                    }
                    for text in snapshot.nativeTextItems {
                        print("ref label", text.itemIndex, text.title, text.x, text.maxWidth, text.isDimmed,
                              text.usesTabularDigits, text.usesCompactHorizontalMetrics,
                              text.nativeY ?? -1, text.slotHeight ?? -1, text.badgeFontSize ?? -1)
                    }
                }
            }
            return total
        }
    }

    static func turn(_ used: Int, type: String = "token_count") -> String {
        #"{"timestamp":"2026-12-10T12:34:56.123Z","payload":{"type":"\#(type)","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":1860048000},"secondary":{"used_percent":32,"window_minutes":10080}}}}"#
    }

    static func tails() -> [(String, Data)] {
        let capacity = CodexRolloutWatcher.tailBytes
        let filler = String(repeating: #"{"type":"event","text":"demo line with no usage information"}"# + "\n", count: 5000)
        let partial = "\n" + turn(41, type: "other") + "\n" + String(turn(88).dropLast(2))
        func fit(_ value: String) -> Data { Data(value.utf8.suffix(capacity)) }
        return [("small", fit(turn(3))), ("recent", fit(filler + turn(4) + partial)),
                ("old", fit(turn(5) + "\n" + String(filler.prefix(capacity-256)))),
                ("absent", fit(filler))]
    }

    static func processes(_ count: Int) -> String {
        var text = "invalid\n 1 0 0.1 33 ?? init\n"
        for i in 2...count {
            let parent = i % 7 == 0 ? 1 : i-1
            let name = i % 65 == 0 ? "claude" : (i % 67 == 0 ? "codex" : "worker \(i%17)")
            text += "  \(i) \(parent) \(i%50).2 \(i*500) ?? \(name)\n"
        }
        return text
    }

    static func chain() -> String {
        (2...4100).map { "\($0) \($0-1) 1.1 200 ?? example" }.joined(separator: "\n")
    }

    static func rank(_ input: String, compare: Bool = false, compact: Bool = false,
                     sessions: [Int32: AgentProcessSession] = [:]) -> Int {
        let rows = ProcessUsage.parse(input, compact: compact)
        let results = ProcessUsage.rankings(rows: rows, sessions: sessions) { _ in "demo" }
        if compare {
            for key in rows.keys.sorted() {
                let row = rows[key]!
                print("ref process", row.pid, row.parent, row.cpu, row.rssKiB, row.tty, row.name, row.agent ?? "-")
            }
        }
        var count = 0
        for metric in [SystemIndicatorMetric.cpu, .ram] {
            let leaders = results[metric]!
            count += leaders.count
            if compare {
                for l in leaders { print("ref rank", l.name, l.context, l.amount, l.score, l.programs) }
            }
        }
        return count
    }

    static func compare() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var inputs = tails().map(\.1)
        for ending in ["", "\n", "\n\n", "\r\n", "\n" + turn(12), "\n" + turn(72, type: "other"),
                       "\n{", "\n{\"rate_limits\":}", "\n" + String(turn(14).dropLast())] {
            for header in ["", "bad\n", "\n" + turn(40) + "\n"] {
                inputs.append(Data((header + turn(102) + ending).utf8))
            }
        }
        inputs += [Data(), Data([10,10,10]), Data([0xff,10,0x20]), Data("{}".utf8)]
        for data in inputs {
            let parsed = CodexRolloutWatcher.latestSnapshot(inTail: data)
            print("ref quota", String(decoding: try encoder.encode(parsed), as: UTF8.self))
        }
        for n in [8, 80, 800, 3200] { _ = rank(processes(n), compare: true) }
        _ = rank(chain(), compare: true)
        _ = rank("""
            2 1 3.1 4 ?? /path with space/꾸러미
            3 3 2 50 ?? codex
            4 3 1.9 88 ?? helper
              5 1 0 0 ?? path with trailing spaces
            6 5 0.001 10 16/1 /opt/claude/versions/1.0
            7 1 nan 0 ?? bad
            8 1 0 -5 ?? bad
            9 1 3.4 28 ??
            3 1 2.2 200 ?? Claude
            16 10 1 4 ?? \u{20}
            42 1 0 5 ??  codex
            43 1 0 5 ??\t\tclaude
            44 45 5 6 ?? cycle
            45 44 6 7 ?? cycle
            46 46 7 8 ?? self
            13	1	0.0	0	??	unicode
            """, compare: true)
        let session = AgentProcessSession(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                                          service: "Codex", title: "Demo")
        // Outside the Darwin PID range, so resolving a possibly truncated
        // command cannot introduce actual process data into synthetic records.
        _ = rank("""
            1000001 1 0.1 320 12/1 codex
            1000002 1000001 0.3 1024 ?? worker
            1000003 1 1.1 320 12/1 codex
            1000004 1000003 0.5 1034 ?? abcdefghijklmno
            1000005 1 2.0 500 ??  claude
            1000006 1 0.2 500 ?? abcdefghijklmn\u{20}\u{20}
            """, compare: true, compact: true, sessions: [1000001: session, 1000003: session])
        var rawRows = [[CFString: Any]]()
        for i in 0..<400 {
            var row: [CFString: Any] = [
                kCGWindowNumber: i, kCGWindowOwnerPID: i % 19,
                kCGWindowLayer: i % 7 == 0 ? 2 : 0, kCGWindowIsOnscreen: i % 11 == 0,
                kCGWindowOwnerName: i % 13 == 0 ? "CursorUIViewService" : "Demo",
                kCGWindowName: "문서 \(i)",
                kCGWindowBounds: ["X": -10.5, "Y": 0.0, "Width": 100.0, "Height": 500.0]
            ]
            if i % 23 == 0 { row[kCGWindowBounds] = nil }
            if i % 53 == 0 { row[kCGWindowLayer] = nil }
            if i % 29 == 0 { row[kCGWindowNumber] = "invalid" }
            rawRows.append(row)
        }
        let rows = (rawRows as NSArray) as! [WindowServerRow]
        print("ref observe", AXObserverService.observablePids(from: rows, ownPid: 4).sorted())
        for row in WindowServerSurface.surfaces(from: rows) {
            print("ref row", row.pid, row.windowId, row.frame, row.layer, row.isOnscreen, row.title, row.ownerName)
        }
        let dynamic = Bars([9,6,4], [1710,1920,1920], varying: true)
        for i in 0..<8 {
            dynamic.config.itemSizing = i.isMultiple(of: 2) ? .auto : .uniform
            dynamic.config.iconsOnly = i & 2 != 0
            dynamic.config.tabbedTaskbarEnabled = i & 4 != 0
            _ = dynamic.tick(i * 12, compare: true)
            _ = dynamic.tick(1, compare: true, showMetrics: false)
        }
        for bar in [dynamic, Bars([48], [1024])] {
            bar.config.iconsOnly = false
            bar.config.tabbedTaskbarEnabled = false
            bar.config.itemSizing = .auto
            for step in 1...8 {
                bar.rename(step, all: step > 4)
                bar.config.maxTitleWidth = step == 3 ? 50 : 150
                bar.config.fontSize = step == 5 ? 13 : 11
                _ = bar.tick(step, compare: true)
            }
        }
        // Pins with counts, dots and labels, and the line beside them, on both sides and
        // through overflow. A changed badge must reach the snapshot with nothing else new.
        for (count, width) in [(5, Float(1710)), (48, 1024)] {
            let bar = Bars([count], [width])
            let windows = Array(bar.parts[0].dropFirst())
            for step in 0..<16 {
                let badges: [String?] = [nil, "", "3", "99+"]
                let badge = badges[step % 4]
                let pins: [TaskbarItem] = [
                    .pinnedApp(bundleId: "sf:star", screenId: 1, state: .init(name: "Star", isRunning: true, badge: badge)),
                    .window(id: WindowId(900), bundleId: "sf:folder", title: "Pinned 문서", appName: "Folder", isHidden: false,
                            isMinimized: false, screenId: 1, pin: .init(name: "Folder", showsLabel: step & 4 != 0, isRunning: true, badge: "12")),
                    .pinnedApp(bundleId: "sf:gear", screenId: 1, state: .init(name: "Gear", showsLabel: true, badge: badge)),
                ]
                let atEnd = step & 8 != 0
                bar.config.pinnedAppsSide = atEnd ? .right : .left
                bar.config.itemSizing = step & 4 != 0 ? .auto : .uniform
                bar.parts[0] = atEnd ? windows + pins : pins + windows
                _ = bar.tick(1, compare: true)
                _ = bar.tick(1, compare: true, showMetrics: false)
            }
        }
        for preset in SystemIndicatorChipPreset.allCases {
            for placement in SystemIndicatorPlacement.allCases {
                for width: Float in [380, 1360] {
                    let bars = Bars([19], [width], preset: preset, placement: placement,
                                    watermark: placement == .leftCorner)
                    for index in [0,3,4,0] {
                        bars.config.fontSize = index == 4 ? 14 : 11
                        _ = bars.tick(index, compare: true)
                    }
                    bars.renderer.shutdown()
                }
            }
        }
    }

    // Hash the complete parsed inventory and both leaderboards in memory,
    // with deterministic ordering. Keep the process names out of all logs.
    static func checkProcesses() throws {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        // Resolve no paths against potentially reused PIDs between launches.
        let rows = ProcessUsage.parse(String(decoding: data, as: UTF8.self))
        precondition(!rows.isEmpty)
        var records = [[String]]()
        for pid in rows.keys.sorted() {
            let r = rows[pid]!
            records.append([String(r.pid), String(r.parent), String(r.cpu.bitPattern), String(r.rssKiB),
                            r.tty, r.name, r.agent ?? ""])
        }
        let rankings = ProcessUsage.rankings(rows: rows, sessions: [:]) { _ in nil }
        for metric in [SystemIndicatorMetric.cpu, .ram] {
            for r in rankings[metric]! {
                records.append([metric.rawValue, r.name, r.context, r.amount, String(r.score.bitPattern)] + r.programs)
            }
        }
        let digest = SHA256.hash(data: try JSONEncoder().encode(records))
        print("process-check", rows.count, Data(digest).base64EncodedString())
    }

    static func live() {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        func original() -> Set<UInt32>? {
            guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]]
            else { return nil }
            return Set(rows.compactMap { ($0[kCGWindowNumber] as? NSNumber)?.uint32Value })
        }
        var stable = 0, changed = 0
        for _ in 0..<6 {
            let before = original(), actual = EventLoop.onScreenWindowIds(), after = original()
            guard before == after, let before, !before.isEmpty else { changed += 1; continue }
            precondition(before == actual, "Visibility mismatch on stable desktop")
            stable += 1
        }
        precondition(stable > 0, "No stable window samples")
        print("matches", stable, changed)
        let manager = WindowManager()
        let config = Config()
        let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)!
        let swiftRows = all as! [[CFString: Any]]
        let rows = all as! [WindowServerRow]
        func originalPid(_ value: Any?) -> pid_t? {
            if let pid = value as? pid_t { return pid }
            if let pid = value as? Int { return pid_t(clamping: pid) }
            if let pid = value as? Int64 { return pid_t(clamping: pid) }
            return (value as? NSNumber)?.int32Value
        }
        func originalLayer(_ value: Any?) -> Int {
            if let n = value as? Int { return n }
            if let n = value as? Int32 { return Int(n) }
            if let n = value as? Int64 { return Int(clamping: n) }
            return (value as? NSNumber)?.intValue ?? 0
        }
        let expected = Set(swiftRows.compactMap { row -> Int32? in
            guard originalLayer(row[kCGWindowLayer]) == 0,
                  let pid = originalPid(row[kCGWindowOwnerPID]),
                  AXObserverService.shouldObserve(pid: pid, ownPid: getpid(),
                                                 ownerName: row[kCGWindowOwnerName] as? String) else { return nil }
            return pid
        })
        precondition(!rows.isEmpty && AXObserverService.observablePids(from: rows, ownPid: getpid()) == expected)
        // Reconstruct every field from the same capture through the original
        // Swift dictionary representation. Never print live titles or IDs.
        let surfaces = swiftRows.compactMap { row -> WindowServerSurface? in
            guard let pid = originalPid(row[kCGWindowOwnerPID]),
                  let id = WindowNumber.parse(row[kCGWindowNumber]),
                  let frame = WindowServerSurface.parseFrame(row[kCGWindowBounds]) else { return nil }
            return WindowServerSurface(pid: pid, windowId: id, frame: frame,
                title: row[kCGWindowName] as? String ?? "", ownerName: row[kCGWindowOwnerName] as? String ?? "",
                layer: originalLayer(row[kCGWindowLayer]),
                isOnscreen: WindowServerSurface.parseBool(row[kCGWindowIsOnscreen]) ?? false)
        }
        precondition(!surfaces.isEmpty && WindowServerSurface.surfaces(from: rows) == surfaces)
        print("inventory", rows.count, expected.count, surfaces.count)
        measure("decode-owners", 16) { _ in
            AXObserverService.observablePids(from: all as! [WindowServerRow], ownPid: getpid()).count
        }
        measure("decode-surfaces", 12) { _ in
            WindowServerSurface.surfaces(from: all as! [WindowServerRow]).count
        }
        measure("close-watch", 20) { _ in EventLoop.onScreenWindowIds()?.count ?? 0 }
        measure("on-screen", 12) { _ in manager.enumerate(config: config).count }
        let ids = original()!
        measure("all-spaces", 6) { _ in
            manager.existingWindowOwners(in: ids, since: CFAbsoluteTimeGetCurrent())?.count ?? 0
        }
        measure("hover", 3) { _ in
            let rows = ProcessUsage.sample()
            precondition(rows[.cpu]?.isEmpty == false && rows[.ram]?.isEmpty == false)
            return rows.count
        }
    }

    // A fixed amount of work at a fixed cadence. This is a reproducible
    // stress mix, not a claim about which events users generate per second.
    static func paced() {
        let bars = Bars([9,6,4], [1710,1920,1920], varying: true)
        let manager = WindowManager()
        let config = Config()
        func step(_ i: Int) -> Int {
            guard let ids = EventLoop.onScreenWindowIds(), !ids.isEmpty else { preconditionFailure() }
            var count = ids.count
            if i.isMultiple(of: 5) {
                count += manager.enumerate(config: config).count
            }
            if i.isMultiple(of: 10) {
                guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                            kCGNullWindowID) as? [WindowServerRow],
                      !rows.isEmpty else { preconditionFailure() }
                count += AXObserverService.observablePids(from: rows, ownPid: getpid()).count
                count += bars.tick(i / 10 + 1)
            }
            return count
        }
        _ = autoreleasepool { step(0) }
        var count = 0
        var active = 0.0
        let start = CACurrentMediaTime(), own = cpu()
        for i in 1...40 {
            let before = CACurrentMediaTime()
            count += autoreleasepool { step(i) }
            let after = CACurrentMediaTime()
            active += after - before
            let wait = start + Double(i) * 0.1 - after
            if wait > 0 { usleep(useconds_t(wait * 1e6)) }
        }
        let elapsed = CACurrentMediaTime() - start
        print("time", "paced-batch", cpu() - own, active * 1e6, 0.0, count)
        print("span", elapsed)
    }

    static func main() throws {
        precondition(ProcessInfo.processInfo.environment["LIQUIDBAR_DISABLE_AX_QUERIES"] == "1")
        precondition(ProcessInfo.processInfo.environment["LIQUIDBAR_CONFIG_DIR"] != nil)
        NSApplication.shared.setActivationPolicy(.prohibited)
        if CommandLine.arguments.contains("--compare") { try compare(); return }
        if CommandLine.arguments.contains("--process-check") { try checkProcesses(); return }
        defer {
            var usage = rusage()
            precondition(getrusage(RUSAGE_SELF, &usage) == 0)
            print("peak_bytes", usage.ru_maxrss)
        }
        if CommandLine.arguments.contains("--live") { live(); return }
        if CommandLine.arguments.contains("--paced") { paced(); return }
        if CommandLine.arguments.contains("--profile-render") {
            let bars = Bars([9,6,4], [1710,1920,1920], varying: true)
            let automatic = Bars([9,6,4], [1710,1920,1920], varying: true)
            automatic.config.itemSizing = .auto
            let crowded = Bars([48], [1024])
            let end = CACurrentMediaTime() + 8
            var i = 0, count = 0
            while CACurrentMediaTime() < end {
                count += autoreleasepool { bars.tick(i) + automatic.tick(i) + crowded.tick(i) }
                i += 1
            }
            print("rendered", i, count)
            return
        }
        let normal = Bars([9,6,4], [1710,1920,1920])
        measure("first-render", 1, warm: false) { normal.tick($0) }
        measure("bar-19-3", 60) { normal.tick($0) }
        measure("bar-unchanged", 90) { _ in normal.tick(1) }
        let varying = Bars([9,6,4], [1710,1920,1920], varying: true)
        measure("bar-varying", 100) { varying.tick($0 + 1) }
        measure("bar-plain", 60) { varying.tick($0, showMetrics: false) }
        varying.config.itemSizing = .auto
        measure("bar-auto", 40) { varying.tick($0 + 1) }
        measure("auto-one-renamed", 40) { step in
            varying.rename(step + 1, all: false)
            return varying.tick(step + 1)
        }
        measure("auto-all-renamed", 40) { step in
            varying.rename(step + 1, all: true)
            return varying.tick(step + 1)
        }
        let crowded = Bars([48], [1024])
        measure("crowded-48", 30) { crowded.tick($0) }
        crowded.config.itemSizing = .auto
        measure("auto-crowded", 20) { crowded.tick($0 + 1) }
        let few = Bars([3], [1710])
        measure("bar-3", 60) { few.tick($0) }
        for (name, data) in tails() {
            measure("quota-" + name, name == "small" ? 24 : 8) { _ in
                Int(CodexRolloutWatcher.latestSnapshot(inTail: data)?.fiveHour?.usedPercent ?? -1)
            }
        }
        for size in [80,800,3200] {
            let text = processes(size)
            measure("process-\(size)", size > 1000 ? 5 : 15) { _ in rank(text) }
        }
        let deep = chain()
        measure("process-chain", 4) { _ in rank(deep) }
    }
}
