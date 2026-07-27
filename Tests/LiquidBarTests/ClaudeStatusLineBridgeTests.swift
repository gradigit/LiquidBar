import Foundation
import Testing
@testable import LiquidBar

@Suite("Claude status-line bridge", .serialized)
struct ClaudeStatusLineBridgeTests {
    @Test func connectProxiesAndRestoresExistingStatusLine() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let originalStatusLine: [String: Any] = [
            "type": "command",
            "command": "cat >/dev/null; printf 'original status\\n'",
            "padding": 2,
            "refreshInterval": 15,
        ]
        try writeSettings(
            [
                "statusLine": originalStatusLine,
                "theme": "dark",
            ],
            to: fixture.manager.settingsURL
        )

        try fixture.manager.connect()

        #expect(fixture.manager.status() == .connected)
        let connected = try readSettings(fixture.manager.settingsURL)
        let connectedStatusLine = try #require(connected["statusLine"] as? [String: Any])
        #expect((connectedStatusLine["command"] as? String)?.contains("--proxy-claude-statusline") == true)
        #expect(connectedStatusLine["padding"] as? Int == 2)
        #expect(connectedStatusLine["refreshInterval"] as? Int == 15)
        #expect(connected["theme"] as? String == "dark")

        let reset = Int(Date().addingTimeInterval(7 * 24 * 60 * 60).timeIntervalSince1970)
        let payload = Data(#"""
        {
          "session_id": "discarded-session",
          "transcript_path": "/discarded/transcript.jsonl",
          "rate_limits": {
            "five_hour": {"used_percentage": 12.5, "resets_at": \#(reset)},
            "seven_day": {"used_percentage": 34.5, "resets_at": \#(reset)}
          }
        }
        """#.utf8)
        let result = try ClaudeStatusLineProxy.run(
            payload,
            manager: fixture.manager,
            cacheDirectory: fixture.cacheDirectory
        )

        #expect(String(decoding: result.output, as: UTF8.self) == "original status\n")
        #expect(result.snapshot?.weekly?.remainingPercent == 65.5)
        let cache = try Data(contentsOf: AIUsageCache.cacheURL(for: .claude, directory: fixture.cacheDirectory))
        let cacheText = String(decoding: cache, as: UTF8.self)
        #expect(!cacheText.contains("discarded-session"))
        #expect(!cacheText.contains("transcript"))

        try fixture.manager.disconnect()

        #expect(fixture.manager.status() == .disconnected)
        let restored = try readSettings(fixture.manager.settingsURL)
        let restoredStatusLine = try #require(restored["statusLine"] as? [String: Any])
        #expect(restoredStatusLine["command"] as? String == originalStatusLine["command"] as? String)
        #expect(restoredStatusLine["padding"] as? Int == 2)
        #expect(restoredStatusLine["refreshInterval"] as? Int == 15)
        #expect(!FileManager.default.fileExists(atPath: fixture.manager.recordURL.path))
    }

    @Test func connectWithoutExistingStatusLineIsReversible() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(["theme": "dark"], to: fixture.manager.settingsURL)

        try fixture.manager.connect()

        let connected = try readSettings(fixture.manager.settingsURL)
        let statusLine = try #require(connected["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == fixture.manager.proxyCommand)
        #expect(try fixture.manager.originalCommand() == nil)

        try fixture.manager.disconnect()

        let restored = try readSettings(fixture.manager.settingsURL)
        #expect(restored["statusLine"] == nil)
        #expect(restored["theme"] as? String == "dark")
    }

    @Test func legacyDirectIngestIsRecognizedAndNotForwardedRecursively() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(
            [
                "statusLine": [
                    "type": "command",
                    "command": "'/Applications/LiquidBar.app/Contents/MacOS/LiquidBar' --ingest-claude-usage",
                ],
            ],
            to: fixture.manager.settingsURL
        )

        #expect(fixture.manager.status() == .manuallyConfigured)
        try fixture.manager.connect()
        #expect(try fixture.manager.originalCommand() == nil)
    }

    @Test func disconnectRefusesToOverwriteSettingsChangedAfterConnect() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(
            ["statusLine": ["type": "command", "command": "cat"]],
            to: fixture.manager.settingsURL
        )
        try fixture.manager.connect()
        try writeSettings(
            ["statusLine": ["type": "command", "command": "printf changed"]],
            to: fixture.manager.settingsURL
        )

        #expect(throws: ClaudeStatusLineBridgeError.self) {
            try fixture.manager.disconnect()
        }
        let settings = try readSettings(fixture.manager.settingsURL)
        #expect((settings["statusLine"] as? [String: Any])?["command"] as? String == "printf changed")
    }

    @Test func disconnectRefusesDifferentProxyCommandAfterConnect() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(
            ["statusLine": ["type": "command", "command": "cat"]],
            to: fixture.manager.settingsURL
        )
        try fixture.manager.connect()
        let changedProxy = "'/different/LiquidBar' --proxy-claude-statusline"
        try writeSettings(
            ["statusLine": ["type": "command", "command": changedProxy]],
            to: fixture.manager.settingsURL
        )

        #expect(fixture.manager.status() == .needsRepair)
        #expect(!fixture.manager.canRepair())
        #expect(throws: ClaudeStatusLineBridgeError.self) {
            try fixture.manager.disconnect()
        }
        let settings = try readSettings(fixture.manager.settingsURL)
        #expect((settings["statusLine"] as? [String: Any])?["command"] as? String == changedProxy)
    }

    @Test func malformedSettingsAreNeverOverwritten() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("{not-json".utf8).write(to: fixture.manager.settingsURL)

        #expect(fixture.manager.status() == .needsRepair)
        #expect(throws: ClaudeStatusLineBridgeError.self) {
            try fixture.manager.connect()
        }
        #expect(String(decoding: try Data(contentsOf: fixture.manager.settingsURL), as: UTF8.self) == "{not-json")
    }

    @Test func repairOnlyRecoversManagedProxyWithMissingRecord() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(
            [
                "statusLine": [
                    "type": "command",
                    "command": fixture.manager.proxyCommand,
                    "padding": 1,
                ],
            ],
            to: fixture.manager.settingsURL
        )

        #expect(fixture.manager.status() == .needsRepair)
        #expect(fixture.manager.canRepair())
        try fixture.manager.repair()

        #expect(fixture.manager.status() == .connected)
        #expect(try fixture.manager.originalCommand() == nil)
        let repaired = try readSettings(fixture.manager.settingsURL)
        let repairedStatusLine = try #require(repaired["statusLine"] as? [String: Any])
        #expect(repairedStatusLine["padding"] as? Int == 1)

        try fixture.manager.disconnect()
        #expect((try readSettings(fixture.manager.settingsURL))["statusLine"] == nil)
    }

    @Test func malformedSettingsCannotBeRepaired() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Data("{not-json".utf8).write(to: fixture.manager.settingsURL)

        #expect(!fixture.manager.canRepair())
        #expect(throws: ClaudeStatusLineBridgeError.self) {
            try fixture.manager.repair()
        }
        #expect(String(decoding: try Data(contentsOf: fixture.manager.settingsURL), as: UTF8.self) == "{not-json")
    }

    @Test func repairUpdatesAnUnchangedProxyAfterAppMoves() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try writeSettings(
            ["statusLine": ["type": "command", "command": "cat"]],
            to: fixture.manager.settingsURL
        )
        try fixture.manager.connect()

        let movedManager = ClaudeStatusLineBridgeManager(
            settingsURL: fixture.manager.settingsURL,
            recordURL: fixture.manager.recordURL,
            executableURL: URL(fileURLWithPath: "/Applications/Moved LiquidBar.app/Contents/MacOS/LiquidBar")
        )
        #expect(movedManager.status() == .needsRepair)
        #expect(movedManager.canRepair())
        try movedManager.repair()

        #expect(movedManager.status() == .connected)
        let repaired = try readSettings(movedManager.settingsURL)
        #expect(
            (repaired["statusLine"] as? [String: Any])?["command"] as? String
                == movedManager.proxyCommand
        )
        #expect(try movedManager.originalCommand() == "cat")
    }

    @Test func liveForwarderStreamsInputAndReturnsOriginalExitCode() throws {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-claude-forward-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let command = "cat > \(shellQuote(outputURL.path))"
        let input = Data("status-line-input".utf8)

        let status = try ClaudeStatusLineProxy.forwardToOriginalCommand(command, input: input)

        #expect(status == 0)
        #expect(try Data(contentsOf: outputURL) == input)
    }

    @Test func liveForwarderPreservesEarlyExitWithoutReadingLargeInput() throws {
        let input = Data(repeating: 0x78, count: 120_000)

        let status = try ClaudeStatusLineProxy.forwardToOriginalCommand("exit 7", input: input)

        #expect(status == 7)
    }

    private func makeFixture() throws -> (
        root: URL,
        cacheDirectory: URL,
        manager: ClaudeStatusLineBridgeManager
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("liquidbar-claude-bridge-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = root
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json")
        let cacheDirectory = root.appendingPathComponent("LiquidBar", isDirectory: true)
        let manager = ClaudeStatusLineBridgeManager(
            settingsURL: settingsURL,
            recordURL: cacheDirectory.appendingPathComponent("claude-statusline-bridge.json"),
            executableURL: URL(fileURLWithPath: "/Applications/LiquidBar.app/Contents/MacOS/LiquidBar")
        )
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return (root, cacheDirectory, manager)
    }

    private func writeSettings(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    private func readSettings(_ url: URL) throws -> [String: Any] {
        try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
    }

    private func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
