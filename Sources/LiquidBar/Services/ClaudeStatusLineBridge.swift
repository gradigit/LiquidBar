import Darwin
import Foundation

enum ClaudeStatusLineBridgeStatus: Equatable {
    case disconnected
    case connected
    case manuallyConfigured
    case needsRepair
}

enum ClaudeStatusLineBridgeError: LocalizedError {
    case invalidSettings
    case invalidStatusLine
    case bridgeRecordMissing
    case settingsChanged
    case originalCommandFailed

    var errorDescription: String? {
        switch self {
        case .invalidSettings:
            "Claude Code settings are not valid JSON."
        case .invalidStatusLine:
            "Claude Code status-line settings are not valid."
        case .bridgeRecordMissing:
            "LiquidBar's Claude Code bridge record is missing."
        case .settingsChanged:
            "Claude Code status-line settings changed after LiquidBar connected."
        case .originalCommandFailed:
            "The original Claude Code status-line command could not be launched."
        }
    }
}

struct ClaudeStatusLineBridgeRecord: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var originalStatusLineJSON: Data?
    var forwardsOriginalCommand: Bool
    var managedCommand: String
}

struct ClaudeStatusLineBridgeManager {
    static let proxyFlag = "--proxy-claude-statusline"
    static let legacyIngestFlag = "--ingest-claude-usage"

    let settingsURL: URL
    let recordURL: URL
    let executableURL: URL

    static func live() -> ClaudeStatusLineBridgeManager {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let executable = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "LiquidBar")
        let settings = ClaudeUsageProfile.settingsDirectory
        let isDefault = settings.standardizedFileURL.path == home.appendingPathComponent(".claude").standardizedFileURL.path
        let recordName = isDefault ? "claude-statusline-bridge.json"
            : "claude-statusline-bridge-" + ClaudeUsageProfile.key(settings.path) + ".json"
        return ClaudeStatusLineBridgeManager(
            settingsURL: settings.appendingPathComponent("settings.json"),
            recordURL: Config.configDirectory.appendingPathComponent(recordName),
            executableURL: executable
        )
    }

    var proxyCommand: String {
        "\(Self.shellQuote(executableURL.path)) \(Self.proxyFlag)"
    }

    func status() -> ClaudeStatusLineBridgeStatus {
        guard let root = try? loadSettings() else { return .needsRepair }
        guard let statusLine = root["statusLine"] else { return .disconnected }
        guard let dictionary = statusLine as? [String: Any],
              let command = dictionary["command"] as? String else {
            return .needsRepair
        }

        if Self.isProxyCommand(command) {
            guard let record = try? loadRecord(),
                  record.managedCommand == command,
                  command == proxyCommand else {
                return .needsRepair
            }
            return .connected
        }
        if Self.isLegacyIngestCommand(command) {
            return .manuallyConfigured
        }
        return .disconnected
    }

    func connect() throws {
        var root = try loadSettings()
        let originalStatusLine: [String: Any]?
        if let value = root["statusLine"] {
            guard let dictionary = value as? [String: Any],
                  dictionary["type"] as? String == "command",
                  dictionary["command"] is String else {
                throw ClaudeStatusLineBridgeError.invalidStatusLine
            }
            originalStatusLine = dictionary
        } else {
            originalStatusLine = nil
        }

        let existingCommand = originalStatusLine?["command"] as? String
        if let existingCommand, Self.isProxyCommand(existingCommand) {
            guard var record = try? loadRecord() else {
                throw ClaudeStatusLineBridgeError.bridgeRecordMissing
            }
            guard record.managedCommand == existingCommand else {
                throw ClaudeStatusLineBridgeError.settingsChanged
            }
            var replacement = originalStatusLine ?? [:]
            replacement["command"] = proxyCommand
            root["statusLine"] = replacement
            let previousRecord = record
            record.managedCommand = proxyCommand
            try writeRecord(record)
            do {
                try writeSettings(root)
            } catch {
                try? writeRecord(previousRecord)
                throw error
            }
            return
        }
        if FileManager.default.fileExists(atPath: recordURL.path) {
            throw ClaudeStatusLineBridgeError.settingsChanged
        }

        let originalJSON = try originalStatusLine.map {
            try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys])
        }
        let record = ClaudeStatusLineBridgeRecord(
            originalStatusLineJSON: originalJSON,
            forwardsOriginalCommand: existingCommand.map { !Self.isLegacyIngestCommand($0) } ?? false,
            managedCommand: proxyCommand
        )
        try writeRecord(record)

        do {
            var replacement = originalStatusLine ?? [:]
            replacement["type"] = "command"
            replacement["command"] = proxyCommand
            root["statusLine"] = replacement
            try writeSettings(root)
        } catch {
            try? FileManager.default.removeItem(at: recordURL)
            throw error
        }
    }

    func canRepair() -> Bool {
        guard let root = try? loadSettings(),
              let statusLine = root["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String,
              Self.isProxyCommand(command) else {
            return false
        }
        guard let record = try? loadRecord() else { return true }
        return record.managedCommand == command && command != proxyCommand
    }

    func repair() throws {
        var root = try loadSettings()
        guard var currentStatusLine = root["statusLine"] as? [String: Any],
              let currentCommand = currentStatusLine["command"] as? String,
              Self.isProxyCommand(currentCommand) else {
            throw ClaudeStatusLineBridgeError.settingsChanged
        }

        let previousRecord = try? loadRecord()
        if let previousRecord, previousRecord.managedCommand != currentCommand {
            throw ClaudeStatusLineBridgeError.settingsChanged
        }
        var record = previousRecord ?? ClaudeStatusLineBridgeRecord(
            originalStatusLineJSON: nil,
            forwardsOriginalCommand: false,
            managedCommand: currentCommand
        )
        record.managedCommand = proxyCommand
        try writeRecord(record)

        do {
            currentStatusLine["type"] = "command"
            currentStatusLine["command"] = proxyCommand
            root["statusLine"] = currentStatusLine
            try writeSettings(root)
        } catch {
            if let previousRecord {
                try? writeRecord(previousRecord)
            } else {
                try? FileManager.default.removeItem(at: recordURL)
            }
            throw error
        }
    }

    func disconnect() throws {
        var root = try loadSettings()
        guard let currentStatusLine = root["statusLine"] as? [String: Any],
              let currentCommand = currentStatusLine["command"] as? String,
              Self.isProxyCommand(currentCommand) else {
            throw ClaudeStatusLineBridgeError.settingsChanged
        }
        let record = try loadRecord()
        guard record.managedCommand == currentCommand else {
            throw ClaudeStatusLineBridgeError.settingsChanged
        }

        if let originalJSON = record.originalStatusLineJSON {
            let object = try JSONSerialization.jsonObject(with: originalJSON)
            guard let original = object as? [String: Any] else {
                throw ClaudeStatusLineBridgeError.invalidStatusLine
            }
            root["statusLine"] = original
        } else {
            root.removeValue(forKey: "statusLine")
        }

        try writeSettings(root)
        try? FileManager.default.removeItem(at: recordURL)
    }

    func loadRecord() throws -> ClaudeStatusLineBridgeRecord {
        let data = try Data(contentsOf: recordURL)
        let record = try JSONDecoder().decode(ClaudeStatusLineBridgeRecord.self, from: data)
        guard record.schemaVersion == ClaudeStatusLineBridgeRecord.currentSchemaVersion else {
            throw ClaudeStatusLineBridgeError.bridgeRecordMissing
        }
        return record
    }

    func originalCommand() throws -> String? {
        let record = try loadRecord()
        guard record.forwardsOriginalCommand,
              let originalJSON = record.originalStatusLineJSON else {
            return nil
        }
        let object = try JSONSerialization.jsonObject(with: originalJSON)
        guard let statusLine = object as? [String: Any],
              let command = statusLine["command"] as? String else {
            throw ClaudeStatusLineBridgeError.invalidStatusLine
        }
        return command
    }

    private func loadSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        do {
            let data = try Data(contentsOf: settingsURL)
            guard !data.isEmpty,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ClaudeStatusLineBridgeError.invalidSettings
            }
            return root
        } catch {
            throw ClaudeStatusLineBridgeError.invalidSettings
        }
    }

    private func writeSettings(_ root: [String: Any]) throws {
        guard JSONSerialization.isValidJSONObject(root) else {
            throw ClaudeStatusLineBridgeError.invalidSettings
        }
        let existingPermissions = (
            try? FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber
        )?.intValue
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: settingsURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: existingPermissions ?? 0o600],
            ofItemAtPath: settingsURL.path
        )
    }

    private func writeRecord(_ record: ClaudeStatusLineBridgeRecord) throws {
        try FileManager.default.createDirectory(
            at: recordURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: recordURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: recordURL.path
        )
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func isProxyCommand(_ command: String) -> Bool {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
            .hasSuffix(" \(proxyFlag)")
    }

    private static func isLegacyIngestCommand(_ command: String) -> Bool {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
            .hasSuffix(" \(legacyIngestFlag)")
    }
}

enum ClaudeStatusLineProxy {
    static func run(
        _ input: Data,
        manager: ClaudeStatusLineBridgeManager = .live(),
        cacheDirectory: URL = Config.configDirectory
    ) throws -> (output: Data, snapshot: AIUsageSnapshot?) {
        let snapshot = try? CLI.ingestClaudeUsage(input, directory: cacheDirectory)

        if let command = try manager.originalCommand() {
            return (try run(command: command, input: input), snapshot)
        }

        let text = CLI.claudeStatusLineText(snapshot)
        return (Data("\(text)\n".utf8), snapshot)
    }

    private static func run(command: String, input: Data) throws -> Data {
        let process = Process()
        let standardInput = Pipe()
        let standardOutput = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = FileHandle.standardError

        do {
            try process.run()
        } catch {
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }

        standardInput.fileHandleForWriting.write(input)
        standardInput.fileHandleForWriting.closeFile()
        let output = standardOutput.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return output
    }

    static func forwardToOriginalCommand(_ command: String, input: Data) throws -> Int32 {
        var inputPipe = [Int32](repeating: 0, count: 2)
        guard Darwin.pipe(&inputPipe) == 0 else {
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            Darwin.close(inputPipe[0])
            Darwin.close(inputPipe[1])
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawn_file_actions_adddup2(&fileActions, inputPipe[0], STDIN_FILENO) == 0,
              posix_spawn_file_actions_addclose(&fileActions, inputPipe[0]) == 0,
              posix_spawn_file_actions_addclose(&fileActions, inputPipe[1]) == 0 else {
            Darwin.close(inputPipe[0])
            Darwin.close(inputPipe[1])
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }

        let shell = "/bin/sh"
        // Plain `-c`, as Claude Code runs status-line commands; a login shell adds
        // profile and path_helper work on every status-line refresh.
        let argumentStrings: [String] = [shell, "-c", command]
        var arguments: [UnsafeMutablePointer<CChar>?] = argumentStrings.map { strdup($0) }
        arguments.append(nil)
        defer {
            for argument in arguments where argument != nil {
                free(argument)
            }
        }

        var processID: pid_t = 0
        let spawnResult = shell.withCString { shellPath in
            posix_spawn(
                &processID,
                shellPath,
                &fileActions,
                nil,
                &arguments,
                environ
            )
        }
        Darwin.close(inputPipe[0])
        guard spawnResult == 0 else {
            Darwin.close(inputPipe[1])
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }

        let previousSIGPIPEHandler = Darwin.signal(SIGPIPE, SIG_IGN)
        defer { Darwin.signal(SIGPIPE, previousSIGPIPEHandler) }
        do {
            try writeAll(input, to: inputPipe[1])
        } catch {
            Darwin.close(inputPipe[1])
            _ = try? waitForProcess(processID)
            throw error
        }
        Darwin.close(inputPipe[1])

        let status = try waitForProcess(processID)
        if status & 0x7f == 0 {
            return (status >> 8) & 0xff
        }
        return 128 + (status & 0x7f)
    }

    private static func writeAll(_ data: Data, to fileDescriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    fileDescriptor,
                    baseAddress.advanced(by: offset),
                    bytes.count - offset
                )
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EPIPE { return }
                    throw ClaudeStatusLineBridgeError.originalCommandFailed
                }
                offset += written
            }
        }
    }

    private static func waitForProcess(_ processID: pid_t) throws -> Int32 {
        var status: Int32 = 0
        while true {
            let result = Darwin.waitpid(processID, &status, 0)
            if result == processID { return status }
            if result < 0, errno == EINTR { continue }
            throw ClaudeStatusLineBridgeError.originalCommandFailed
        }
    }
}
