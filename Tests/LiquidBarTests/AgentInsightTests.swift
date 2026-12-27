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

    @Test func idleClaudeSessionsCannotReplaceNewerUsage() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("projects/sample")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(), reset = Int(now.timeIntervalSince1970) + 200_000
        func session(age: TimeInterval) throws -> (UUID, URL) {
            let id = UUID(), file = folder.appendingPathComponent(id.uuidString + ".jsonl")
            try Data("{}\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
            return (id, file)
        }
        func send(_ session: (UUID, URL), used: Int, api: Int, at offset: TimeInterval) throws -> Double? {
            let input = Data("""
            {"session_id":"\(session.0.uuidString)","transcript_path":"\(session.1.path)","cost":{"total_api_duration_ms":\(api)},
             "rate_limits":{"seven_day":{"used_percentage":\(used),"resets_at":\(reset)}}}
            """.utf8)
            _ = try CLI.ingestLiveClaudeUsage(input, base: base, settings: base, label: "Personal",
                                              now: now.addingTimeInterval(offset))
            return AIUsageCache.read(service: .claude, directory: base, now: now.addingTimeInterval(offset))?.weekly?.usedPercent
        }
        let idle = try session(age: 200_000), live = try session(age: 5)
        #expect(try send(idle, used: 58, api: 900, at: 0) == 58)
        #expect(try send(live, used: 90, api: 100, at: 1) == 90)
        #expect(try send(idle, used: 58, api: 900, at: 120) == 90)
        // Typing in the idle session touches its transcript before any reply arrives.
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(130)], ofItemAtPath: idle.1.path)
        #expect(try send(idle, used: 58, api: 900, at: 131) == 90)
        #expect(try send(idle, used: 91, api: 950, at: 140) == 91)
        #expect(try send(live, used: 90, api: 100, at: 150) == 91)
        // A real drop inside the same window is accepted.
        #expect(try send(live, used: 40, api: 120, at: 160) == 40)
    }

    @MainActor @Test func codexTurnsStayWithTheirAccount() {
        let now = Date()
        func reading(_ used: Double, _ reset: TimeInterval, age: TimeInterval = 0) -> AIUsageSnapshot {
            .init(service: .codex, fiveHour: nil,
                  weekly: .init(usedPercent: used, durationMinutes: 10_080, resetsAt: now.addingTimeInterval(reset)),
                  fetchedAt: now.addingTimeInterval(-age))
        }
        let main = reading(100, 100_000), work = reading(19, 300_000)
        let profiles: [UsageProfiles.Account] = [.init(name: "old", reading: nil, named: true, signedOut: true),
                                                 .init(name: "work", reading: work, named: true)]
        typealias Provider = AIUsageIndicatorProvider
        #expect(Provider.codexOwner(of: reading(20, 300_001), main: main, profiles: profiles) == .profile("work"))
        #expect(Provider.codexOwner(of: reading(99, 100_000), main: main, profiles: profiles) == .main)
        #expect(Provider.codexOwner(of: reading(1, 500_000), main: main, profiles: profiles) == nil)
        #expect(Provider.codexOwner(of: reading(1, 100_000), main: main,
                                    profiles: [.init(name: "same", reading: main, named: true)]) == nil)
        let shown = Provider.codexDisplay(main: main, profiles: profiles, active: .profile("work"), mainSignedOut: false)
        #expect(shown.tile?.weekly?.usedPercent == 19)
        #expect(shown.accounts.map(\.name) == ["Codex", "old", "work"])
        #expect(shown.accounts[1].signedOut)
        #expect(Provider.codexDisplay(main: main, profiles: profiles, active: .main, mainSignedOut: false).tile?.weekly?.usedPercent == 100)
        #expect(Provider.codexDisplay(main: main, profiles: [], active: .main, mainSignedOut: false).accounts.isEmpty)
        // A failed query keeps the last reading; a sign-out clears it.
        #expect(Provider.mergeCodexProfiles(profiles, [.init(name: "work", reading: nil, named: true)]).first?.reading == work)
        #expect(Provider.mergeCodexProfiles(profiles, [.init(name: "work", reading: nil, named: true, signedOut: true)]).first?.reading == nil)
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
        let accounts = await UsageProfiles.shared.codexAccounts()
        #expect(accounts.count == homes.count)
        let usable = accounts.filter { $0.reading != nil }.count
        let signedOut = accounts.filter(\.signedOut).count
        print("Codex: \(homes.count) named profiles, \(usable) usable rate-limit responses, \(signedOut) signed out")
    }
}
