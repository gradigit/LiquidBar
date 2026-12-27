import Darwin
import Foundation

enum CLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments

        if args.contains("--print-config-path") {
            print(Config.configPath.path)
            return true
        }

        if args.contains("--print-default-config") {
            do {
                print(try defaultConfigJSON())
                return true
            } catch {
                fputs("error: failed to encode default config: \(error)\n", stderr)
                return true
            }
        }

        if args.contains("--write-default-config") {
            writeDefaultConfig()
            return true
        }

        if args.contains("--ingest-claude-usage") {
            ingestClaudeUsageFromStandardInput()
            return true
        }

        if args.contains(ClaudeStatusLineBridgeManager.proxyFlag) {
            proxyClaudeStatusLineFromStandardInput()
            return true
        }

        if args.contains("--connect-claude-statusline") {
            updateClaudeStatusLineBridge(connect: true)
            return true
        }

        if args.contains("--disconnect-claude-statusline") {
            updateClaudeStatusLineBridge(connect: false)
            return true
        }

        return false
    }

    private static func defaultConfigJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Config())
        return String(decoding: data, as: UTF8.self)
    }

    private static func writeDefaultConfig() {
        let path = Config.configPath

        // Always keep a backup if the file already exists and has any bytes.
        if let data = try? Data(contentsOf: path),
           !data.isEmpty {
            do {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyyMMdd-HHmmss"
                let stamp = df.string(from: Date())
                let backup = Config.configDirectory.appendingPathComponent("config.json.bak-\(stamp)")
                try? FileManager.default.copyItem(at: path, to: backup)
                print("Backed up existing config to: \(backup.path)")
            }
        }

        let config = Config()
        config.save()
        print("Wrote default config to: \(path.path)")
    }

    /// Claude Code refreshes its status line many times a minute per session. When the
    /// usage is unchanged, only rewrite the cache once this much time has passed, so its
    /// `fetchedAt` stays fresh without a disk write and LiquidBar re-render per refresh.
    static let claudeCacheRewriteInterval: TimeInterval = 60

    static func ingestClaudeUsage(_ data: Data, directory: URL = Config.configDirectory) throws -> AIUsageSnapshot? {
        try ingestClaudeUsageReportingChange(data, directory: directory).snapshot
    }

    static func ingestClaudeUsageReportingChange(
        _ data: Data,
        directory: URL = Config.configDirectory,
        now: Date = Date()
    ) throws -> (snapshot: AIUsageSnapshot?, changed: Bool) {
        guard data.count <= 128 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        guard let snapshot = try ClaudeStatusLineUsageParser.parse(data, now: now) else { return (nil, false) }
        return try storeClaudeUsage(snapshot, directory: directory, now: now)
    }

    private static func storeClaudeUsage(_ snapshot: AIUsageSnapshot, directory: URL,
                                         now: Date) throws -> (snapshot: AIUsageSnapshot?, changed: Bool) {
        if let cached = AIUsageCache.read(service: .claude, directory: directory, now: now) {
            let age = snapshot.fetchedAt.timeIntervalSince(cached.fetchedAt)
            // An idle session keeps repeating the usage from its own last reply.
            if age < 0 { return (cached, false) }
            if age < claudeCacheRewriteInterval, AIUsageSnapshot.sameUsage(cached, snapshot) { return (cached, false) }
        }
        try AIUsageCache.write(snapshot, directory: directory)
        return (snapshot, true)
    }

    static func claudeStatusLineText(_ snapshot: AIUsageSnapshot?) -> String {
        guard let snapshot else { return "Claude" }
        var parts = ["Claude"]
        if let fiveHour = snapshot.fiveHour {
            parts.append("5h \(Int(fiveHour.remainingPercent.rounded()).clamped(to: 0...100))% left")
        }
        if let weekly = snapshot.weekly {
            parts.append("7d \(Int(weekly.remainingPercent.rounded()).clamped(to: 0...100))% left")
        }
        return parts.joined(separator: " · ")
    }

    static func ingestLiveClaudeUsage(_ input: Data, base: URL = Config.configDirectory,
                                      settings: URL = ClaudeUsageProfile.settingsDirectory,
                                      label: String? = ProcessInfo.processInfo.environment["LIQUIDBAR_USAGE_PROFILE"],
                                      now: Date = Date()) throws
        -> (snapshot: AIUsageSnapshot?, changed: Bool) {
        guard input.count <= 128 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        guard var snapshot = try ClaudeStatusLineUsageParser.parse(input, now: now) else { return (nil, false) }
        let profile = ClaudeUsageProfile.profile(input: input, settings: settings, label: label, base: base)
        snapshot.profileLabel = profile.label
        snapshot.fetchedAt = ClaudeUsageProfile.replyDate(input: input, settings: settings,
                                                          directory: profile.directory, now: now)
        let result = try storeClaudeUsage(snapshot, directory: profile.directory, now: now)
        // Alternating heartbeats from two unchanged accounts must not continually rewrite the shared tile.
        if result.changed || AIUsageCache.read(service: .claude, directory: base, now: now) == nil {
            _ = try storeClaudeUsage(snapshot, directory: base, now: now)
            return (snapshot, true)
        }
        return result
    }

    private static func ingestClaudeUsageFromStandardInput() {
        do {
            let data = try readBoundedStandardInput()
            let result = try ingestLiveClaudeUsage(data)
            print(claudeStatusLineText(result.snapshot))
            postAIUsageChangeIfNeeded(changed: result.changed)
        } catch {
            fputs("LiquidBar Claude usage bridge: \(error.localizedDescription)\n", stderr)
            print("Claude")
        }
    }

    private static func proxyClaudeStatusLineFromStandardInput() {
        do {
            let input = try readBoundedStandardInput()
            let result = try? ingestLiveClaudeUsage(input)
            let snapshot = result?.snapshot
            postAIUsageChangeIfNeeded(changed: result?.changed == true)
            if let command = try ClaudeStatusLineBridgeManager.live().originalCommand() {
                let exitCode = try ClaudeStatusLineProxy.forwardToOriginalCommand(command, input: input)
                Darwin.exit(exitCode)
            }
            FileHandle.standardOutput.write(Data("\(claudeStatusLineText(snapshot))\n".utf8))
        } catch {
            fputs("LiquidBar Claude status-line proxy: \(error.localizedDescription)\n", stderr)
            print("Claude")
        }
    }

    private static func updateClaudeStatusLineBridge(connect: Bool) {
        do {
            let manager = ClaudeStatusLineBridgeManager.live()
            if connect {
                try manager.connect()
                var config = Config.load()
                config.systemIndicatorsEnabled = true
                config.systemIndicatorClaudeEnabled = true
                config.save()
                print("Claude Code status-line bridge connected.")
            } else {
                try manager.disconnect()
                print("Claude Code status-line bridge disconnected.")
            }
        } catch {
            fputs("LiquidBar Claude status-line setup: \(error.localizedDescription)\n", stderr)
            Darwin.exit(EXIT_FAILURE)
        }
    }

    private static func readBoundedStandardInput() throws -> Data {
        let maximumBytes = 128 * 1024
        let data = try FileHandle.standardInput.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return data
    }

    private static func postAIUsageChangeIfNeeded(changed: Bool) {
        guard changed else { return }
        DistributedNotificationCenter.default().postNotificationName(
            AIUsageCache.didChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
