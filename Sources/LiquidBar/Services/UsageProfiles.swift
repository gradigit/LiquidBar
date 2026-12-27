import CryptoKit
import Darwin
import Foundation

enum ClaudeUsageProfile {
    static var settingsDirectory: URL {
        let path = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    static func key(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private struct Session: Decodable {
        let session_id: UUID?
        let transcript_path: String?
    }

    private struct Owner: Decodable {
        let type: String
        let sessionId: UUID
        let accountUuid: UUID
    }

    static func aliases(in folder: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("names.json")),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return names.filter { key, name in
            key.count == 24 && key.allSatisfy(\.isHexDigit) && !name.isEmpty && name.count <= 32 && !name.contains("\n")
        }
    }

    // Claude can prepend several metadata records. Only inspect complete lines
    // in a bounded prefix, and require the owner to match this transcript.
    static func owner(of input: Data, settings: URL) -> UUID? {
        guard let session = try? JSONDecoder().decode(Session.self, from: input),
              let id = session.session_id, let path = session.transcript_path else { return nil }
        let projects = settings.appendingPathComponent("projects").resolvingSymlinksInPath().standardizedFileURL
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(projects.path + "/"), file.pathExtension == "jsonl",
              UUID(uuidString: file.deletingPathExtension().lastPathComponent) == id else { return nil }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? handle.read(upToCount: 8192), let end = data.lastIndex(of: 10) else { return nil }
        let marker = Data("\"session-owner\"".utf8)
        let decoder = JSONDecoder()
        for line in data[..<end].split(separator: 10).prefix(16) where line.range(of: marker) != nil {
            if let header = try? decoder.decode(Owner.self, from: line),
               header.type == "session-owner", header.sessionId == id { return header.accountUuid }
        }
        return nil
    }

    private struct Activity: Decodable {
        struct Cost: Decodable { let total_api_duration_ms: Double? }
        let cost: Cost?
    }

    private struct Reply: Codable {
        let apiDuration: Double
        let date: Date
    }

    /// When this session last heard from Claude. The status line also runs while a session
    /// is idle and then repeats the usage from that reply, so the current time says nothing
    /// about how old the numbers are. API time only grows when a reply arrives. The first
    /// time a session is seen, its transcript's modification date stands in.
    static func replyDate(input: Data, settings: URL, directory: URL, now: Date) -> Date {
        guard let session = try? JSONDecoder().decode(Session.self, from: input), let id = session.session_id else { return now }
        var lastWrite = now
        if let path = session.transcript_path {
            let projects = settings.appendingPathComponent("projects").resolvingSymlinksInPath().standardizedFileURL
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            if file.path.hasPrefix(projects.path + "/"),
               let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date {
                lastWrite = min(now, date)
            }
        }
        guard let duration = (try? JSONDecoder().decode(Activity.self, from: input))?.cost?.total_api_duration_ms else {
            return lastWrite
        }
        let folder = directory.appendingPathComponent("sessions", isDirectory: true)
        let record = folder.appendingPathComponent(key(id.uuidString) + ".json")
        let previous = (try? Data(contentsOf: record)).flatMap { try? JSONDecoder().decode(Reply.self, from: $0) }
        if let previous, previous.apiDuration == duration { return min(now, previous.date) }
        let date = previous.map { duration > $0.apiDuration } == true ? now : lastWrite
        if previous == nil { removeOldReplies(in: folder, now: now) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Reply(apiDuration: duration, date: date)) {
            try? data.write(to: record, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
        }
        return date
    }

    private static func removeOldReplies(in folder: URL, now: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "json" {
            guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(date) > AIUsageSnapshot.maximumAge else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    struct Profile {
        let directory: URL
        let label: String
    }

    static func profile(input: Data, settings: URL, label: String?, base: URL,
                        injectedCredential: Bool = getenv("CLAUDE_CODE_OAUTH_TOKEN") != nil) -> Profile {
        let owner = owner(of: input, settings: settings)
        let explicit = (label ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        var identity = owner?.uuidString ?? (settings.standardizedFileURL.path + "|" + explicit)
        var fallback = owner == nil ? settings.lastPathComponent : "Claude"
        if owner == nil, explicit.isEmpty, injectedCredential,
           let session = try? JSONDecoder().decode(Session.self, from: input).session_id {
            // A token-leasing wrapper may start several accounts in the same config directory.
            identity = "session|" + session.uuidString
            fallback = L10n.tr("Claude session")
        }
        let digest = key(identity)
        let name = String((explicit.isEmpty ? fallback : explicit).prefix(32))
        let directory = base.appendingPathComponent("usage-profiles/claude", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
        let alias = aliases(in: directory.deletingLastPathComponent())[digest]
        return Profile(directory: directory, label: alias ?? (name + " · " + digest.suffix(6)))
    }
}

actor UsageProfiles {
    static let shared = UsageProfiles()
    private var codexResult: (date: Date, accounts: [Account])?
    private var codexRefresh: Task<[Account], Never>?

    /// Codex homes besides ~/.codex, each with its own sign-in. Results are reused for five
    /// minutes, or for `maxAge` when a turn could not be matched to an account.
    func codexAccounts(maxAge: TimeInterval = 300) async -> [Account] {
        if let cached = codexResult, Date().timeIntervalSince(cached.date) < maxAge { return cached.accounts }
        if let codexRefresh { return await codexRefresh.value }
        let dirs = Self.codexHomes(in: FileManager.default.homeDirectoryForCurrentUser)
        let task = Task {
            var accounts: [Account] = []
            let client = CodexAppServerClient(timeout: 4)
            for directory in dirs {
                let name = String(directory.lastPathComponent.dropFirst(7))
                do {
                    var reading = try await client.readUsage(home: directory)
                    reading.profileLabel = name
                    accounts.append(Account(name: name, reading: reading, named: true))
                } catch CodexAppServerError.notAuthenticated {
                    accounts.append(Account(name: name, reading: nil, named: true, signedOut: true))
                } catch {
                    accounts.append(Account(name: name, reading: nil, named: true))
                }
            }
            return accounts
        }
        codexRefresh = task
        let result = await task.value
        codexResult = (Date(), result)
        codexRefresh = nil
        return result
    }

    nonisolated static func codexHomes(in home: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.filter { $0.hasPrefix(".codex-") && $0.count > 7 }.sorted().compactMap { name in
            let directory = home.appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("auth.json").path) else { return nil }
            return directory
        }
    }

    struct Account: Equatable, Sendable {
        let name: String
        let reading: AIUsageSnapshot?
        let named: Bool
        var signedOut = false
    }

    nonisolated static func accounts(in folder: URL) -> [Account] {
        let aliases = ClaudeUsageProfile.aliases(in: folder)
        let legacy = ClaudeUsageProfile.key(ClaudeUsageProfile.settingsDirectory.standardizedFileURL.path + "|")
        let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var rows = aliases.map { digest, label in
            var reading = AIUsageIndicatorProvider.readCachedSnapshot(for: .claude, directory: folder.appendingPathComponent(digest))
            reading?.profileLabel = label
            return Account(name: label, reading: reading, named: true)
        }
        rows += children.compactMap { directory -> Account? in
            guard directory.hasDirectoryPath, aliases[directory.lastPathComponent] == nil,
                  aliases.isEmpty || directory.lastPathComponent != legacy,
                  let reading = AIUsageIndicatorProvider.readCachedSnapshot(for: .claude, directory: directory) else { return nil }
            let label = reading.profileLabel ?? "Claude · " + directory.lastPathComponent.suffix(6)
            return Account(name: label, reading: reading, named: false)
        }
        return rows.sorted { $0.name < $1.name }
    }

    nonisolated static func claudeDetails(in folder: URL) -> String {
        accounts(in: folder).map { summary(label: $0.name, snapshot: $0.reading) }.joined(separator: "\n")
    }

    static func summary(label: String, snapshot: AIUsageSnapshot?) -> String {
        let now = Date()
        guard let snapshot = snapshot.flatMap({ $0.isUsable(at: now) ? $0.current(at: now) : nil }) else {
            return label + "  —"
        }
        let values = [snapshot.fiveHour, snapshot.weekly, snapshot.other].compactMap { $0 }.filter { $0.resetsAt.map { $0 > now } ?? true }
        let amounts = values.map { window in
            let minutes = window.durationMinutes
            let duration: String
            if minutes.isMultiple(of: 1440) { duration = "\(minutes / 1440)d" }
            else if minutes.isMultiple(of: 60) { duration = "\(minutes / 60)h" }
            else { duration = "\(minutes)m" }
            return "\(duration) \(Int(window.remainingPercent.rounded()))%"
        }
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        let suffix = age < 3600 ? "" : "  ·  " + snapshot.fetchedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return label + "  " + amounts.joined(separator: " · ") + suffix
    }
}
