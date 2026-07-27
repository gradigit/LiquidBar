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

    static func ingestClaudeUsage(_ data: Data, directory: URL = Config.configDirectory) throws -> AIUsageSnapshot? {
        guard data.count <= 128 * 1024 else {
            throw CocoaError(.fileReadTooLarge)
        }
        guard let snapshot = try ClaudeStatusLineUsageParser.parse(data) else { return nil }
        try AIUsageCache.write(snapshot, directory: directory)
        return snapshot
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

    private static func ingestClaudeUsageFromStandardInput() {
        do {
            let maximumBytes = 128 * 1024
            let data = try FileHandle.standardInput.read(upToCount: maximumBytes + 1) ?? Data()
            guard data.count <= maximumBytes else {
                throw CocoaError(.fileReadTooLarge)
            }
            let snapshot = try ingestClaudeUsage(data)
            print(claudeStatusLineText(snapshot))
            if snapshot != nil {
                DistributedNotificationCenter.default().postNotificationName(
                    AIUsageCache.didChangeNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
        } catch {
            fputs("LiquidBar Claude usage bridge: \(error.localizedDescription)\n", stderr)
            print("Claude")
        }
    }
}
