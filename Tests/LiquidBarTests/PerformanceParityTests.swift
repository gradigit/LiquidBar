import AppKit
import Testing
@testable import LiquidBar

@Suite("Performance output parity")
struct PerformanceParityTests {
    private func record(_ used: Int, type: String = "token_count", duration: Int = 300) -> String {
        #"{"timestamp":"2026-12-15T09:05:00.123Z","payload":{"type":"\#(type)","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":\#(duration),"resets_at":1800000000}}}}"#
    }

    @Test func newestValidRecordWinsEvenInASlice() throws {
        let tail = ["ignored", record(1), "", record(43), record(75, type: "other"),
                    record(82, duration: 0), #"{"bad":"rate_limits","other":"rate_limits"}"#,
                    String(record(99).dropLast(2))].joined(separator: "\r\n")
        let data = Data(tail.utf8).dropFirst(5)
        #expect(data.startIndex != 0)
        let result = try #require(CodexRolloutWatcher.latestSnapshot(inTail: data))
        #expect(result.fiveHour?.usedPercent == 43)
        #expect(result.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(abs(result.fetchedAt.timeIntervalSince1970 - 1_797_325_500.123) < 0.001)
    }

    @Test func firstAndLastLineAndMissingData() {
        for missing in ["", "\n\n", "nothing", #""rate_limits""#, record(2, duration: -1)] {
            #expect(CodexRolloutWatcher.latestSnapshot(inTail: Data(missing.utf8)) == nil)
        }
        for suffix in ["", "\n", "\n\n", "\n" + String(repeating: "X", count: 200_000)] {
            let data = Data((record(125) + suffix).utf8)
            #expect(CodexRolloutWatcher.latestSnapshot(inTail: data)?.fiveHour?.usedPercent == 100)
        }
        let bytes = Data([0xff, 0x00, 10]) + Data(record(9).utf8)
        #expect(CodexRolloutWatcher.latestSnapshot(inTail: bytes)?.fiveHour?.usedPercent == 9)
    }

    @Test func independentWatchersCanReadAtOnce() async {
        await withTaskGroup(of: Bool.self) { group in
            for value in 0..<32 {
                let data = Data(record(value).utf8)
                group.addTask { CodexRolloutWatcher.latestSnapshot(inTail: data)?.fiveHour?.usedPercent == Double(value) }
            }
            for await success in group { #expect(success) }
        }
    }

    @Test func processesPreserveWhitespaceUnicodeDuplicatesAndRejectInvalidNumbers() throws {
        let lines = [
            "  10  1   1.2  200  ??  /usr/bin/claude",
            "  11\t10\t0.25\t111\t16/1\t/bin/프로그램 이름",
            "  12 1 0 120 ?? /demo/claude/versions/3.0",
            "  13 10 nan 20 ?? invalid", " 14 10 1 -3 ?? invalid", "15 10 0 3 ??",
            " 16 10 1 4 ??  ", "2147483648 1 0 5 ?? invalid", "",
            "  10  1  2.2  220  ??   /bin/Codex", "17 17 0 0 ?? Trailing  ",
            "42 1 0 5 ??  codex", "43 1 0 5 ??\t\tclaude", "44 1 0 5 ?? ",
        ]
        let rows = ProcessUsage.parse(lines.joined(separator: "\n"))
        #expect(Set(rows.keys) == [10, 11, 12, 16, 17, 42, 43])
        #expect(rows[16]?.name == " ")
        #expect(rows[42]?.name == " codex" && rows[42]?.agent == nil)
        #expect(rows[43]?.name == "\tclaude" && rows[43]?.agent == nil)
        #expect(rows[10]?.agent == "Codex")
        #expect(rows[11]?.name == "프로그램 이름")
        #expect(rows[11]?.tty == "16/1")
        #expect(rows[11]?.cpu == 0.25)
        #expect(rows[12]?.agent == "Claude")
        #expect(try #require(rows[17]).name == "Trailing  ")
        #expect(ProcessUsage.parse("").isEmpty)
    }

    @Test func oneGroupingMatchesSeparateRankingsAcrossSessionsCyclesAndTies() {
        let rows = ProcessUsage.parse("""
            0 0 0.1 50 ?? kernel
            10 1 9.3 40 ?? Codex
            11 10 2.0 300 ?? worker
            12 11 5.0 300 ?? worker
            13 10 2.0 300 ?? worker
            14 13 0.3 500 ?? helper
            15 1 1.1 500 ?? Claude
            16 15 6.0 100 ?? child
            17 18 0 10 ?? loop
            18 17 0 10 ?? loop
            19 1 9.3 40 ?? other
            """)
        let session = AgentProcessSession(id: UUID(), service: "Codex", title: "Example")
        let sessions: [Int32: AgentProcessSession] = [11: session, 13: session]
        let together = ProcessUsage.rankings(rows: rows, sessions: sessions) { _ in "project" }
        for metric in [SystemIndicatorMetric.cpu, .ram] {
            let separate = ProcessUsage.leaders(rows: rows, metric: metric, sessions: sessions) { _ in "project" }
            #expect(together[metric] == separate)
        }
        #expect(together[.ram]?.first?.score == 1400)
        #expect(together[.ram]?.first?.context == "Example")
    }

    @Test func boxedWindowNumbersKeepTheOriginalOverflowAndRejectionRules() {
        #expect(WindowServerSurface.parsePid(Int64.max) == Int32.max)
        #expect(WindowServerSurface.parsePid(Int.min) == Int32.min)
        #expect(WindowServerSurface.parsePid(UInt32.max) == -1)
        #expect(WindowServerSurface.parsePid(NSNumber(value: UInt32.max)) == Int32.max)
        #expect(WindowServerSurface.parsePid(NSNumber(value: 42)) == 42)
        #expect(WindowServerSurface.parsePid("42") == nil)
        #expect(WindowServerSurface.parseInt(Int32.min) == Int(Int32.min))
        #expect(WindowServerSurface.parseInt(Int64.max) == Int.max)
        #expect(WindowServerSurface.parseInt(NSNumber(value: 4.6)) == 4)
        #expect(WindowServerSurface.parseInt("1") == nil)
        #expect(WindowServerSurface.parseInt(nil) == nil)
    }

    @Test func rejectedWindowDoesNotBlockAnEligibleOwner() {
        let rows: [WindowServerRow] = [
            [kCGWindowLayer: 2, kCGWindowOwnerPID: 42],
            [kCGWindowLayer: 0, kCGWindowOwnerPID: 42, kCGWindowOwnerName: "TextInputMenuAgent"],
            [kCGWindowLayer: 0, kCGWindowOwnerPID: 42],
            [kCGWindowOwnerPID: 55], [kCGWindowLayer: 1, kCGWindowOwnerPID: 56],
            [kCGWindowOwnerPID: 99], [kCGWindowOwnerPID: -1], [kCGWindowOwnerPID: "bad"],
        ]
        #expect(AXObserverService.observablePids(from: rows, ownPid: 99) == [42, 55])
    }

    @Test @MainActor func cachedIndicatorWidthsAlwaysMatchAFreshRenderer() throws {
        let renderer = NativeBarRenderer()
        renderer.registerPanel(displayId: 1, barWidth: 360, barHeight: 32, scale: 2)
        defer { renderer.shutdown() }
        let icons = IconCache()
        // Exercise repeated keys, then exceed the 256-entry limit.
        for i in 0..<400 {
            var config = Config()
            config.fontSize = [10, 13, 16][i % 3]
            config.systemIndicatorChipPreset = SystemIndicatorChipPreset.allCases[i % 4]
            config.maxTitleWidth = i % 2 == 0 ? 70 : 140
            let text = i < 36 ? ["11%", "100%", "9%"][i / 3 % 3] : "\(i)%"
            let item = TaskbarItem.customText(id: "system.cpu", text: text, screenId: 1)
            let visual = SystemIndicatorVisual(metric: .cpu, mode: .percentage, label: "CPU",
                valueText: text, valuePercent: 10, history: [], severity: 0,
                iconKey: i % 3 == 1 ? "sf:star" : nil, iconPresentation: i % 3 == 2 ? .watermark : .inline)
            let fresh = NativeBarRenderer()
            fresh.registerPanel(displayId: 1, barWidth: 360, barHeight: 32, scale: 2)
            defer { fresh.shutdown() }
            for bar in [renderer, fresh] {
                bar.updateItems([item], config: config, iconCache: icons, displayId: 1,
                                systemIndicatorVisuals: ["system.cpu": visual])
            }
            let expected = try #require(fresh.snapshot(displayId: 1)?.items.first)
            let actual = try #require(renderer.snapshot(displayId: 1)?.items.first)
            #expect(actual.rect == expected.rect)
            #expect(actual.titleRect == expected.titleRect)
        }
    }

    @Test @MainActor func changedLabelsMatchNewLabelsAfterStyleAndScaleChanges() throws {
        let frame = NSRect(x: 0, y: 0, width: 420, height: 32)
        let reused = NativeBarView(frame: frame)
        let titles = ["5%", "100%", "9%", "프로젝트", "Á", "Demo", "100%", "0%", "42%"]
        for (i, title) in titles.enumerated() {
            let fresh = NativeBarView(frame: frame)
            let item = NativeTextOverlayItem(itemIndex: i / 3, title: title, x: Float(i * 2), maxWidth: 64,
                isDimmed: (4...5).contains(i), usesTabularDigits: i < 3 || i >= 6,
                usesCompactHorizontalMetrics: i < 3 || i == 8)
            let size: CGFloat = i < 5 ? 11 : 14
            if i == 7 { reused.updateNativeTextItems([], fontSize: size, barHeight: 32) }
            for view in [reused, fresh] {
                view.configure(scale: i < 4 ? 2 : 1)
                view.updateNativeTextItems([item], fontSize: size, barHeight: 32)
            }
            func label(_ view: NativeBarView) throws -> NSTextField {
                try #require(view.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.first)
            }
            let actual = try label(reused)
            let expected = try label(fresh)
            #expect(!actual.isHidden && actual.stringValue == expected.stringValue)
            #expect(actual.frame == expected.frame)
            #expect(actual.font == expected.font)
            #expect(actual.textColor == expected.textColor)
            #expect(actual.alignment == expected.alignment)
            #expect(actual.lineBreakMode == expected.lineBreakMode)
            #expect(reused.debugNativeTextUsesCompactHorizontalMetrics == fresh.debugNativeTextUsesCompactHorizontalMetrics)
        }
    }

    @Test @MainActor func indicatorToolTipsMatchIndependentViewsAcrossDisplaysAndUpdates() throws {
        let renderer = NativeBarRenderer()
        defer { renderer.shutdown() }
        let icons = IconCache(), config = Config()
        let frame = NSRect(x: 0, y: 0, width: 900, height: 32)
        let views = (0..<3).map { _ in NativeBarView(frame: frame) }
        for i in views.indices {
            renderer.registerPanel(displayId: UInt32(i + 1), barWidth: 900, barHeight: 32, scale: 2)
        }
        for step in 0..<6 {
            var visuals: [String: SystemIndicatorVisual] = [:]
            for metric in [SystemIndicatorMetric.cpu, .ram, .codex] {
                let text = "\(step * 13)%"
                visuals[metric.id] = SystemIndicatorVisual(
                    metric: metric, mode: .percentage, label: metric.label, valueText: text,
                    valuePercent: Float(step * 13), history: [], severity: 0,
                    toolTipOverride: metric == .codex ? (step == 3 ? "" : "사용량 \(text)") : nil)
            }
            var shared: [String: String]?
            for i in views.indices {
                let display = UInt32(i + 1)
                // Some metrics are absent from the preceding display. A new
                // reading must also discard every tip from the preceding pass.
                let ids = visuals.keys.sorted().filter { id in
                    step != 4 && !(i == 0 && id == SystemIndicatorMetric.ram.id)
                        && !(i == 1 && id == SystemIndicatorMetric.cpu.id)
                }
                let items: [TaskbarItem] = ids.map {
                    .customText(id: $0, text: visuals[$0]!.valueText, screenId: display)
                }
                renderer.updateItems(items, config: config, iconCache: icons, displayId: display,
                                     systemIndicatorVisuals: visuals)
                let snapshot = try #require(renderer.snapshot(displayId: display))
                let standalone = NativeBarView(frame: frame)
                standalone.applySnapshot(snapshot, fontSize: 11, barHeight: 32, systemIndicatorVisuals: visuals)
                views[i].applySnapshot(snapshot, fontSize: 11, barHeight: 32,
                                       systemIndicatorVisuals: visuals, sharedIndicatorToolTips: shared)
                shared = views[i].systemIndicatorToolTipTextByMetricId
                #expect(shared == standalone.debugSystemIndicatorToolTipTexts)
                #expect(views[i].debugItemToolTipTexts == standalone.debugItemToolTipTexts)
                #expect(views[i].debugSystemIndicatorToolTipRegistrationCount == standalone.debugSystemIndicatorToolTipRegistrationCount)
                #expect(shared?.count == ids.count)
            }
        }
    }

    @Test @MainActor func automaticWidthsFollowTheCurrentTitlesAndDisplay() throws {
        let renderer = NativeBarRenderer()
        let icons = IconCache()
        defer { renderer.shutdown() }
        let titles = ["Wi", "Same", "Same", "", "e\u{301}", "é", "새 이름", "🙂",
                      "Long window title that needs truncation", "A"]
        for display: UInt32 in [1, 2] {
            renderer.registerPanel(displayId: display, barWidth: 900, barHeight: 32, scale: 2)
        }
        for i in 0..<24 {
            let display: UInt32 = i.isMultiple(of: 2) ? 1 : 2
            let width: Float = i % 4 < 2 ? 340 : 1700
            renderer.resizePanel(displayId: display, barWidth: width, barHeight: 32, scale: 2)
            let fresh = NativeBarRenderer()
            fresh.registerPanel(displayId: display, barWidth: width, barHeight: 32, scale: 2)
            defer { fresh.shutdown() }
            var config = Config(iconSize: 20, iconsOnly: false, itemSizing: .auto)
            config.maxTitleWidth = i % 3 == 0 ? 40 : 190
            config.fontSize = i % 5 < 2 ? 11 : 15
            var items: [TaskbarItem] = titles.enumerated().map { offset, title in
                .window(id: WindowId(UInt32(offset + 1)), bundleId: "sf:folder",
                        title: offset == 2 ? "Change \(i)" : title, appName: "Demo",
                        isHidden: false, isMinimized: false, screenId: display)
            }
            items.append(.customText(id: "workspace.demo", text: "\(i)/24", screenId: display))
            if i % 7 == 0 { items.reverse() }
            if i == 13 { items.removeAll() }
            func layout(_ bar: NativeBarRenderer) -> TaskbarOverflowPlan {
                let plan = bar.overflowPlan(for: items, config: config, primaryLength: width, displayId: display)
                bar.updateItems(plan.items, config: config, iconCache: icons, displayId: display)
                return plan
            }
            let expectedPlan = layout(fresh)
            let actualPlan = layout(renderer)
            #expect(actualPlan.sourceIndices == expectedPlan.sourceIndices)
            #expect(actualPlan.overflowWindowIds == expectedPlan.overflowWindowIds)
            let actual = try #require(renderer.snapshot(displayId: display))
            let expected = try #require(fresh.snapshot(displayId: display))
            #expect(actual.items.map(\.rect) == expected.items.map(\.rect))
            #expect(actual.items.map(\.titleRect) == expected.items.map(\.titleRect))
        }
    }
}
