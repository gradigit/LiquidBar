import ApplicationServices
import Carbon
import Foundation
@testable import LiquidBar
import Testing

@Suite("Low-risk performance batch")
struct LowRiskPerformanceBatchTests {
    // MARK: - AI usage change detection

    private func claudeSnapshot(used: Double, fetchedAt: Date) -> AIUsageSnapshot {
        AIUsageSnapshot(
            service: .claude,
            weekly: AIUsageWindow(
                usedPercent: used,
                durationMinutes: 7 * 24 * 60,
                resetsAt: Date(timeIntervalSince1970: 4_102_444_800)
            ),
            fetchedAt: fetchedAt
        )
    }

    @Test func sameUsageIgnoresFetchTime() {
        let a = claudeSnapshot(used: 41.2, fetchedAt: Date(timeIntervalSince1970: 1_000))
        let b = claudeSnapshot(used: 41.2, fetchedAt: Date(timeIntervalSince1970: 2_000))
        let c = claudeSnapshot(used: 42.0, fetchedAt: Date(timeIntervalSince1970: 1_000))
        #expect(AIUsageSnapshot.sameUsage(a, b))
        #expect(!AIUsageSnapshot.sameUsage(a, c))
        #expect(AIUsageSnapshot.sameUsage(nil, nil))
        #expect(!AIUsageSnapshot.sameUsage(a, nil))
    }

    @Test func unchangedClaudeUsageIsNotRewrittenWithinInterval() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = Data(#"{"rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}}"#.utf8)

        let first = try CLI.ingestClaudeUsageReportingChange(input, directory: directory)
        #expect(first.changed)
        let written = try #require(first.snapshot)

        let soon = written.fetchedAt.addingTimeInterval(CLI.claudeCacheRewriteInterval / 2)
        let second = try CLI.ingestClaudeUsageReportingChange(input, directory: directory, now: soon)
        #expect(!second.changed)
        #expect(second.snapshot?.fetchedAt == written.fetchedAt)

        let later = written.fetchedAt.addingTimeInterval(CLI.claudeCacheRewriteInterval + 1)
        let third = try CLI.ingestClaudeUsageReportingChange(input, directory: directory, now: later)
        #expect(third.changed)
    }

    @Test func changedClaudeUsageIsWrittenImmediately() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = Data(#"{"rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}}"#.utf8)
        let after = Data(#"{"rate_limits":{"seven_day":{"used_percentage":43.0,"resets_at":4102444800}}}"#.utf8)

        let first = try CLI.ingestClaudeUsageReportingChange(before, directory: directory)
        let soon = try #require(first.snapshot).fetchedAt.addingTimeInterval(1)
        let second = try CLI.ingestClaudeUsageReportingChange(after, directory: directory, now: soon)
        #expect(second.changed)
    }

    // MARK: - System indicator display signature

    private func visual(
        valueText: String,
        percent: Float,
        history: [Float],
        mode: SystemIndicatorVisualMode = .percentage
    ) -> [String: SystemIndicatorVisual] {
        [
            "cpu": SystemIndicatorVisual(
                metric: .cpu,
                mode: mode,
                label: "CPU",
                valueText: valueText,
                valuePercent: percent,
                history: history,
                severity: 0
            ),
        ]
    }

    @Test func indicatorSignatureIgnoresHistoryAndSubPercentNoiseWhenHistoryIsNotDrawn() {
        let a = EventLoop.systemIndicatorDisplaySignature(
            visuals: visual(valueText: "12%", percent: 12.1, history: [10, 11, 12]),
            chipPreset: .dense
        )
        let b = EventLoop.systemIndicatorDisplaySignature(
            visuals: visual(valueText: "12%", percent: 11.9, history: [11, 12, 12]),
            chipPreset: .dense
        )
        #expect(a == b)
    }

    @Test func indicatorSignatureChangesWhenDisplayedValueChanges() {
        let a = EventLoop.systemIndicatorDisplaySignature(
            visuals: visual(valueText: "12%", percent: 12, history: []),
            chipPreset: .dense
        )
        let b = EventLoop.systemIndicatorDisplaySignature(
            visuals: visual(valueText: "13%", percent: 13, history: []),
            chipPreset: .dense
        )
        #expect(a != b)
    }

    @Test func indicatorSignatureTracksHistoryWhereItIsDrawn() {
        for (mode, preset) in [
            (SystemIndicatorVisualMode.graph, SystemIndicatorChipPreset.dense),
            (SystemIndicatorVisualMode.percentage, SystemIndicatorChipPreset.micro),
        ] {
            let a = EventLoop.systemIndicatorDisplaySignature(
                visuals: visual(valueText: "12%", percent: 12, history: [10, 11, 12], mode: mode),
                chipPreset: preset
            )
            let b = EventLoop.systemIndicatorDisplaySignature(
                visuals: visual(valueText: "12%", percent: 12, history: [11, 12, 12], mode: mode),
                chipPreset: preset
            )
            #expect(a != b)
        }
    }

    // MARK: - Diagnostics privacy

    @Test func diagnosticTitleTokenDoesNotContainTitleText() {
        let title = "secret-plan.md — Edited"
        let token = EventLoop.diagnosticTitleToken(title)
        #expect(!token.contains("secret"))
        #expect(!token.contains("plan"))
        #expect(token == EventLoop.diagnosticTitleToken(title))
        #expect(token != EventLoop.diagnosticTitleToken("another window"))
        #expect(EventLoop.diagnosticTitleToken("") == "title_len=0")
    }

    // MARK: - Hotkey tap

    @Test func shouldHandleCheckRunsOnlyForMatchingShortcut() throws {
        let shortcut = try #require(HotkeyShortcut.parse("cmd+tab"))
        var evaluations = 0
        func shouldHandle() -> Bool {
            evaluations += 1
            return true
        }

        let other = HotkeyMonitor.eventTapDecision(
            context: .init(
                type: .keyDown,
                keyCode: Int64(kVK_ANSI_A),
                flags: [],
                shortcut: shortcut,
                sessionActive: false
            ),
            shouldHandleMatchedPress: shouldHandle()
        )
        #expect(other == .passThrough)
        #expect(evaluations == 0)

        _ = HotkeyMonitor.eventTapDecision(
            context: .init(
                type: .keyDown,
                keyCode: Int64(kVK_Tab),
                flags: [.maskCommand],
                shortcut: shortcut,
                sessionActive: false
            ),
            shouldHandleMatchedPress: shouldHandle()
        )
        #expect(evaluations == 1)
    }
}
