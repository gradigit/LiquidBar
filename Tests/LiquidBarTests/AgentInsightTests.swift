import AppKit
import Testing
@testable import LiquidBar

@Suite("Agent and terminal insights")
struct AgentInsightTests {
    @Test func descendantsAndMultipleCommandsBelongToOneVerifiedSession() {
        let rows = ProcessUsage.parse("""
            0 0 0.0 500 ?? kernel_task
            10 1 1.0 200 ttys01 /usr/local/bin/codex
            11 10 2.0 100 ?? /bin/sh
            12 11 110.0 2000 ?? /Applications/Chrome Helper
            13 10 4.0 100 ?? /bin/sh
            14 13 30.0 2000 ?? /Applications/Chrome Helper
            15 1 5.0 300 ?? /Applications/Chrome Helper
            """)
        let session = AgentProcessSession(id: UUID(), service: "Codex", title: "Browser tests")
        let text = ProcessUsage.details(rows: rows, metric: .cpu, sessions: [11: session, 13: session]) { _ in "project" }
        #expect(text.contains("\(ProcessUsage.cpuText(146))  Codex"))
        #expect(text.contains("Browser tests"))
        #expect(text.contains("Chrome Helper ×2  \(ProcessUsage.cpuText(140))"))
        #expect(text.contains("\(ProcessUsage.cpuText(5))  Chrome Helper #15"))
        #expect(text.contains("\(ProcessUsage.cpuText(1))  Codex #10"))
    }

    @Test func memoryRanksResidentBytesAndKeepsUnrelatedTreesSeparate() {
        let rows = ProcessUsage.parse("""
            20 1 90.0 20 ttys01 /usr/bin/claude
            21 20 1.0 50 ?? /bin/sh
            22 21 0.1 6000 ?? /opt/Headless Browser
            23 1 0.0 4000 ?? /opt/Headless Browser
            24 24 0.0 10 ?? /bin/cycle
            """)
        let lines = ProcessUsage.details(rows: rows, metric: .ram) { _ in "fixture" }.components(separatedBy: "\n")
        #expect(lines.count >= 5)
        #expect(lines[1].contains("Claude #20"))
        #expect(lines[1].contains("fixture"))
        #expect(lines.contains(where: { $0.contains("Headless Browser #23") }))
    }

    @Test func profilesStaySeparateAndUnchangedInputsDoNotRewriteSharedTile() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let first = Data(#"{"rate_limits":{"seven_day":{"used_percentage":12}}}"#.utf8)
        let second = Data(#"{"rate_limits":{"seven_day":{"used_percentage":42}}}"#.utf8)
        #expect(try CLI.ingestLiveClaudeUsage(first, base: base, settings: base, label: "Personal").changed)
        #expect(try CLI.ingestLiveClaudeUsage(second, base: base, settings: base, label: "Work").changed)
        #expect(try !CLI.ingestLiveClaudeUsage(first, base: base, settings: base, label: "Personal").changed)
        let summary = AIUsageCache.read(service: .claude, directory: base)
        #expect(summary?.weekly?.usedPercent == 42)
        let profile = ClaudeUsageProfile.profile(input: first, settings: base, label: "Personal", base: base)
        #expect(AIUsageCache.read(service: .claude, directory: profile.directory)?.weekly?.usedPercent == 12)
    }

    @Test func verifiedOwnerLinksAliasesOnlyInsideMatchingSession() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("projects/sample")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = UUID(), account = UUID()
        let file = folder.appendingPathComponent(session.uuidString + ".jsonl")
        let header = ["type": "session-owner", "sessionId": session.uuidString, "accountUuid": account.uuidString]
        var line = try JSONEncoder().encode(header)
        line.append(10)
        try line.write(to: file)
        let input = try JSONEncoder().encode(["session_id": session.uuidString, "transcript_path": file.path])
        #expect(ClaudeUsageProfile.owner(of: input, settings: base) == account)
        #expect(ClaudeUsageProfile.owner(of: input, settings: folder) == nil)
        let a = ClaudeUsageProfile.profile(input: input, settings: base, label: "A", base: base)
        let b = ClaudeUsageProfile.profile(input: input, settings: base, label: "B", base: base)
        #expect(a.directory == b.directory)
    }

    @Test func expiredClaudeProfilesLeaveTheHoverList() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (label, age) in [("Work", 0.0), ("Old session", 86_400.0)] {
            let snapshot = AIUsageSnapshot(service: .claude, fiveHour: nil,
                                           weekly: .init(usedPercent: 10, durationMinutes: 10_080, resetsAt: nil),
                                           fetchedAt: Date().addingTimeInterval(-age), profileLabel: label)
            try AIUsageCache.write(snapshot, directory: folder.appendingPathComponent(label))
        }
        #expect(UsageProfiles.claudeDetails(in: folder) == "Work  7d 90%")
    }

    @Test func earlyCodexExitReturnsBeforeTheUsageTimeout() {
        let start = ContinuousClock.now
        #expect(throws: (any Error).self) {
            _ = try CodexAppServerClient.readUsageBlocking(executable: URL(fileURLWithPath: "/usr/bin/false"),
                                                           timeout: 20, home: nil)
        }
        #expect(start.duration(to: .now) < .seconds(10))
    }

    @Test func discoverOnlyNamedCodexHomesWithAuthMetadata() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in [".codex", ".codex-work", ".codex-empty", "other"] {
            let folder = home.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if name != ".codex-empty" { try Data().write(to: folder.appendingPathComponent("auth.json")) }
        }
        #expect(UsageProfiles.codexHomes(in: home).map(\.lastPathComponent) == [".codex-work"])
    }

    @Test func switcherImagePreferenceSurvivesRoundTripAndOldConfigs() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let original = try encoder.encode(Config())
        var legacy = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        legacy.removeValue(forKey: "switcher_thumbnails_enabled")
        #expect(try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: legacy)).switcherThumbnailsEnabled)
        legacy["switcher_thumbnails_enabled"] = false
        let config = try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: legacy))
        let encoded = try JSONEncoder().encode(config)
        #expect(try !JSONDecoder().decode(Config.self, from: encoded).switcherThumbnailsEnabled)
    }

    @MainActor @Test func groupedTerminalPickerTargetsOnlyMemberWindows() {
        let ids = [WindowId(9), WindowId(14)]
        func group(_ bundle: String) -> TaskbarItem {
            .appGroup(bundleId: bundle, appName: "", windowCount: 2, windows: ids, isHidden: false, isMinimized: false, screenId: 0)
        }
        #expect(NativeBarView.terminalWindowIds(group("com.mitchellh.ghostty")) == ids)
        #expect(NativeBarView.terminalWindowIds(group("com.apple.Terminal")) == ids)
        #expect(NativeBarView.terminalWindowIds(group("com.apple.Safari")).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_LIVE_INSIGHTS"] == "1"))
    func readOnlyHostProbe() async throws {
        let cpuAvailable = ProcessUsage.sample()[.cpu]?.isEmpty == false
        #expect(cpuAvailable)
        // This probe reads the tab list. It performs no Accessibility actions.
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty").map(\.processIdentifier))
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let windows = WindowServerSurface.surfaces(from: info).filter { pids.contains($0.pid) && $0.layer == 0 }
        let tabs = windows.flatMap { AccessibilityService.terminalTabs(windowId: $0.windowId, bundle: "com.mitchellh.ghostty") }
        let namedTabs = tabs.filter { !$0.title.isEmpty }.count
        print("Ghostty: \(windows.count) visible windows, \(tabs.count) tabs, \(namedTabs) named")
        let homes = UsageProfiles.codexHomes(in: FileManager.default.homeDirectoryForCurrentUser)
        let details = await UsageProfiles.shared.details(for: .codex)
        let lines = details.split(separator: "\n")
        #expect(lines.count == homes.count)
        let usable = lines.filter { $0.contains("%") }.count
        let signedOut = lines.filter { $0.hasSuffix(L10n.tr("Signed out")) }.count
        print("Codex: \(homes.count) named profiles, \(usable) usable rate-limit responses, \(signedOut) signed out")
    }
}
