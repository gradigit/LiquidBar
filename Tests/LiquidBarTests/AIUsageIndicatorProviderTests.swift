import Foundation
import Testing
@testable import LiquidBar

@Suite("AI usage indicators")
struct AIUsageIndicatorProviderTests {
    @Test func claudeStatusLineParserExtractsOnlyRateLimits() throws {
        let data = Data(#"""
        {
          "session_id": "private-session",
          "transcript_path": "/private/transcript.jsonl",
          "workspace": { "current_dir": "/private/project" },
          "rate_limits": {
            "five_hour": { "used_percentage": 23.5, "resets_at": 1785000000 },
            "seven_day": { "used_percentage": 41.2, "resets_at": 1785500000 }
          }
        }
        """#.utf8)

        let parsed = try ClaudeStatusLineUsageParser.parse(data, now: Date(timeIntervalSince1970: 100))
        let snapshot = try #require(parsed)

        #expect(snapshot.service == .claude)
        #expect(snapshot.fiveHour?.usedPercent == 23.5)
        #expect(snapshot.weekly?.remainingPercent == 58.8)
        #expect(snapshot.fetchedAt == Date(timeIntervalSince1970: 100))
    }

    @Test func claudeStatusLineParserHandlesMissingAndOutOfRangeWindows() throws {
        let missing = try ClaudeStatusLineUsageParser.parse(Data(#"{"model":{"display_name":"Claude"}}"#.utf8))
        let parsedClamped = try ClaudeStatusLineUsageParser.parse(Data(#"""
        {"rate_limits":{"seven_day":{"used_percentage":120,"resets_at":1785500000}}}
        """#.utf8))
        let clamped = try #require(parsedClamped)

        #expect(missing == nil)
        #expect(clamped.weekly?.usedPercent == 100)
        #expect(clamped.weekly?.remainingPercent == 0)
    }

    @Test func codexParserIdentifiesWindowsByDurationNotFieldName() throws {
        let data = Data(#"""
        {
          "id": 2,
          "result": {
            "rateLimits": {
              "primary": { "usedPercent": 75, "windowDurationMins": 10080, "resetsAt": 1785315474 },
              "secondary": { "usedPercent": 20, "windowDurationMins": 300, "resetsAt": 1785000000 }
            }
          }
        }
        """#.utf8)

        let parsed = try CodexRateLimitUsageParser.parseResponseLine(data)
        let snapshot = try #require(parsed)

        #expect(snapshot.service == .codex)
        #expect(snapshot.weekly?.remainingPercent == 25)
        #expect(snapshot.fiveHour?.remainingPercent == 80)
    }

    @Test func codexParserIgnoresNotificationsAndOtherResponses() throws {
        let notification = Data(#"{"method":"account/rateLimits/updated","params":{}}"#.utf8)
        let initialize = Data(#"{"id":1,"result":{"userAgent":"Codex"}}"#.utf8)

        #expect(try CodexRateLimitUsageParser.parseResponseLine(notification) == nil)
        #expect(try CodexRateLimitUsageParser.parseResponseLine(initialize) == nil)
    }

    @Test func codexAccountParserDistinguishesSignedInSignedOutAndUnknown() throws {
        let signedIn = Data(#"{"id":3,"result":{"account":{"type":"chatgpt","email":"private@example.com","planType":"pro"},"requiresOpenaiAuth":true}}"#.utf8)
        let signedOut = Data(#"{"id":3,"result":{"account":null,"requiresOpenaiAuth":true}}"#.utf8)
        let unavailable = Data(#"{"id":3,"error":{"code":-32601,"message":"unsupported"}}"#.utf8)
        let otherResponse = Data(#"{"id":2,"result":{"rateLimits":{}}}"#.utf8)

        #expect(try CodexAccountStateParser.parseResponseLine(signedIn) == .signedIn)
        #expect(try CodexAccountStateParser.parseResponseLine(signedOut) == .signedOut)
        #expect(try CodexAccountStateParser.parseResponseLine(unavailable) == .unknown)
        #expect(try CodexAccountStateParser.parseResponseLine(otherResponse) == nil)
    }

    @Test func codexParserDoesNotMislabelUnknownPlanWindow() throws {
        let data = Data(#"""
        {
          "id": 2,
          "result": {
            "rateLimits": {
              "primary": { "usedPercent": 30, "windowDurationMins": 1440, "resetsAt": 1785315474 }
            }
          }
        }
        """#.utf8)

        let parsed = try CodexRateLimitUsageParser.parseResponseLine(data)
        let snapshot = try #require(parsed)

        #expect(snapshot.weekly == nil)
        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.other?.durationMinutes == 1_440)
        #expect(snapshot.displayWindow?.remainingPercent == 70)
    }

    @Test func cacheRoundTripContainsNoStatusLinePrivateContext() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = Data(#"""
        {
          "session_id": "private-session",
          "transcript_path": "/private/transcript.jsonl",
          "rate_limits": {"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}
        }
        """#.utf8)

        let ingested = try CLI.ingestClaudeUsage(input, directory: directory)
        let snapshot = try #require(ingested)
        let cacheData = try Data(contentsOf: AIUsageCache.cacheURL(for: .claude, directory: directory))
        let cacheText = String(decoding: cacheData, as: UTF8.self)
        let loaded = try #require(AIUsageCache.read(service: .claude, directory: directory, now: snapshot.fetchedAt))

        #expect(loaded == snapshot)
        #expect(!cacheText.contains("private-session"))
        #expect(!cacheText.contains("transcript"))
        #expect(!cacheText.contains("/private"))
        #expect(CLI.claudeStatusLineText(snapshot).contains("7d 59% left"))
    }

    @Test func staleCacheIsNotPresentedAndResetCacheShowsFullQuota() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fetchedAt = Date(timeIntervalSince1970: 1_000)
        let snapshot = AIUsageSnapshot(
            service: .codex,
            fiveHour: nil,
            weekly: AIUsageWindow(usedPercent: 50, durationMinutes: 10_080, resetsAt: Date(timeIntervalSince1970: 2_000)),
            fetchedAt: fetchedAt
        )
        try AIUsageCache.write(snapshot, directory: directory)

        #expect(AIUsageCache.read(service: .codex, directory: directory, maxAge: 500, now: Date(timeIntervalSince1970: 1_400)) != nil)
        #expect(AIUsageCache.read(service: .codex, directory: directory, maxAge: 500, now: Date(timeIntervalSince1970: 1_600)) == nil)
        // After its reset the window is known to be back at full quota.
        let reset = try #require(AIUsageCache.read(service: .codex, directory: directory, now: Date(timeIntervalSince1970: 2_001)))
        #expect(reset.weekly?.remainingPercent == 100)
        #expect(reset.weekly?.resetsAt == Date(timeIntervalSince1970: 2_000 + 604_800))
        #expect(AIUsageCache.read(service: .codex, directory: directory,
                                  now: fetchedAt.addingTimeInterval(AIUsageSnapshot.maximumAge + 1)) == nil)
    }

    @Test func codexCacheCanBeClearedAfterLogout() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-logout-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = AIUsageSnapshot(
            service: .codex,
            fiveHour: nil,
            weekly: AIUsageWindow(
                usedPercent: 50,
                durationMinutes: 10_080,
                resetsAt: Date(timeIntervalSinceNow: 3_600)
            ),
            fetchedAt: Date()
        )
        try AIUsageCache.write(snapshot, directory: directory)

        AIUsageCache.remove(service: .codex, directory: directory)

        #expect(AIUsageCache.read(service: .codex, directory: directory) == nil)
    }

    @MainActor
    @Test func codexAuthWatcherDetectsAtomicAccountReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-codex-auth-watch-\(UUID().uuidString)", isDirectory: true)
        let authFile = directory.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("first-account".utf8).write(to: authFile, options: .atomic)
        defer { try? FileManager.default.removeItem(at: directory) }

        var changeCount = 0
        let watcher = CodexAuthFileWatcher(authFileURL: authFile) {
            changeCount += 1
        }
        watcher.start()
        try Data("second-account-with-different-size".utf8).write(to: authFile, options: .atomic)

        for _ in 0..<40 where changeCount == 0 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        watcher.stop()

        #expect(changeCount == 1)
    }

    @MainActor
    @Test func claudeCacheUsesResetTimeInsteadOfCodexPollingFreshness() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-claude-freshness-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 100_000)
        let fetchedAt = now.addingTimeInterval(-31 * 60)
        let futureReset = now.addingTimeInterval(24 * 60 * 60)

        try AIUsageCache.write(
            AIUsageSnapshot(
                service: .claude,
                fiveHour: nil,
                weekly: AIUsageWindow(
                    usedPercent: 50,
                    durationMinutes: 10_080,
                    resetsAt: futureReset
                ),
                fetchedAt: fetchedAt
            ),
            directory: directory
        )

        #expect(
            AIUsageIndicatorProvider.readCachedSnapshot(
                for: .claude,
                directory: directory,
                now: now
            ) != nil
        )
        #expect(
            AIUsageCache.read(
                service: .claude,
                directory: directory,
                maxAge: 30 * 60,
                now: now
            ) == nil
        )
    }

    @MainActor
    @Test func claudeCacheWithoutResetUsesBoundedFallbackFreshness() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-ai-claude-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 100_000)

        try AIUsageCache.write(
            AIUsageSnapshot(
                service: .claude,
                fiveHour: nil,
                weekly: AIUsageWindow(
                    usedPercent: 50,
                    durationMinutes: 10_080,
                    resetsAt: nil
                ),
                fetchedAt: now.addingTimeInterval(-7 * 60 * 60)
            ),
            directory: directory
        )

        #expect(
            AIUsageIndicatorProvider.readCachedSnapshot(
                for: .claude,
                directory: directory,
                now: now
            ) == nil
        )
    }

    @MainActor
    @Test func codexAndClaudeAreIndependentBrandedIndicators() throws {
        let future = Date(timeIntervalSinceNow: 86_400)
        let snapshots: [AIUsageService: AIUsageSnapshot] = [
            .codex: AIUsageSnapshot(
                service: .codex,
                fiveHour: nil,
                weekly: AIUsageWindow(usedPercent: 75, durationMinutes: 10_080, resetsAt: future),
                fetchedAt: Date()
            ),
            .claude: AIUsageSnapshot(
                service: .claude,
                fiveHour: AIUsageWindow(usedPercent: 20, durationMinutes: 300, resetsAt: future),
                weekly: AIUsageWindow(usedPercent: 40, durationMinutes: 10_080, resetsAt: future),
                fetchedAt: Date()
            ),
        ]

        let codexOnly = AIUsageIndicatorProvider.makePayload(
            config: Config(systemIndicatorCodexEnabled: true, systemIndicatorClaudeEnabled: false),
            snapshots: snapshots,
            screenId: 42
        )
        let both = AIUsageIndicatorProvider.makePayload(
            config: Config(systemIndicatorCodexEnabled: true, systemIndicatorClaudeEnabled: true),
            snapshots: snapshots,
            screenId: 42
        )

        #expect(codexOnly.items.map(\.bundleId) == ["custom:text:system.codex"])
        #expect(codexOnly.visuals["system.codex"]?.iconKey == "com.openai.codex")
        #expect(codexOnly.visuals["system.codex"]?.iconPresentation == .inline)
        #expect(codexOnly.visuals["system.codex"]?.valueText == "25%")
        #expect(both.items.map(\.bundleId) == ["custom:text:system.codex", "custom:text:system.claude"])
        #expect(both.visuals["system.claude"]?.valueText == "60%")
        #expect(both.visuals["system.claude"]?.toolTipText.contains("5 hours") == true)

        var denseConfig = Config(
            systemIndicatorCodexEnabled: true,
            systemIndicatorClaudeEnabled: true
        )
        denseConfig.systemIndicatorChipPreset = .dense
        let dense = AIUsageIndicatorProvider.makePayload(
            config: denseConfig,
            snapshots: snapshots,
            screenId: 42
        )
        #expect(dense.items.map { $0.displayTitle(iconsOnly: false) } == ["25%", "60%"])
        #expect(dense.visuals["system.codex"]?.valueText == "25%")
        #expect(dense.visuals["system.claude"]?.valueText == "60%")
    }

    @MainActor @Test func servicesWithoutAnyUsageDataShowNoTile() {
        let snapshots: [AIUsageService: AIUsageSnapshot] = [
            .codex: AIUsageSnapshot(service: .codex, fiveHour: nil,
                                    weekly: AIUsageWindow(usedPercent: 10, durationMinutes: 10_080, resetsAt: Date().addingTimeInterval(3600)),
                                    fetchedAt: Date()),
        ]
        let payload = AIUsageIndicatorProvider.makePayload(
            config: Config(systemIndicatorCodexEnabled: true, systemIndicatorClaudeEnabled: true),
            snapshots: snapshots, screenId: 1)
        #expect(payload.items.map(\.bundleId) == ["custom:text:system.codex"])
        let none = AIUsageIndicatorProvider.makePayload(
            config: Config(systemIndicatorCodexEnabled: true, systemIndicatorClaudeEnabled: true),
            snapshots: [:], screenId: 1)
        #expect(none.items.isEmpty)
    }

    @Test func liveCodexProbeWhenExplicitlyEnabled() async throws {
        guard ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_LIVE_CODEX_USAGE"] == "1" else { return }

        let snapshot = try await CodexAppServerClient().readUsage()

        #expect(snapshot.service == .codex)
        #expect(snapshot.displayWindow != nil)
        #expect(snapshot.displayWindow?.usedPercent ?? -1 >= 0)
        #expect(snapshot.displayWindow?.usedPercent ?? 101 <= 100)
    }
}
