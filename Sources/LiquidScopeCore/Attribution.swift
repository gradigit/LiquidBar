import Darwin
import Foundation
import SQLite3

struct Tag: Hashable {
    let service: String
    let session: UUID
}

enum EnvironmentTags {
    // KERN_PROCARGS2 contains arguments and secrets. Inspect only the two
    // allowlisted environment fields and never turn the buffer into a String.
    static func parse(_ bytes: UnsafeRawBufferPointer) -> Set<Tag> {
        guard bytes.count > 4 else { return [] }
        let argc = Int(bytes.loadUnaligned(as: Int32.self))
        guard argc > 0, argc <= bytes.count else { return [] }
        var i = 4
        func skip() {
            while i < bytes.count && bytes[i] != 0 { i += 1 }
            i += 1
        }
        skip()
        while i < bytes.count && bytes[i] == 0 { i += 1 }
        for _ in 0..<argc {
            guard i < bytes.count else { return [] }
            skip()
        }
        var tags = Set<Tag>()
        while i < bytes.count && bytes[i] != 0 {
            let start = i
            skip()
            guard i <= bytes.count else { break }
            let field = bytes[start..<(i - 1)]
            for (key, service) in [("CLAUDE_CODE_SESSION_ID=", "Claude"), ("CODEX_THREAD_ID=", "Codex")]
                where field.count == key.utf8.count + 36 && field.starts(with: key.utf8) {
                if let id = UUID(uuidString: String(decoding: field.suffix(36), as: UTF8.self)) {
                    tags.insert(Tag(service: service, session: id))
                }
            }
        }
        return tags
    }

    static func read(_ id: Identity, scratch: inout [UInt8]) -> Set<Tag> {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, id.pid]
        return scratch.withUnsafeMutableBytes { buffer in
            var count = buffer.count
            guard let ptr = buffer.baseAddress else { return [] }
            let status = sysctl(&mib, 3, ptr, &count, nil, 0)
            defer { memset_s(ptr, buffer.count, 0, min(count, buffer.count)) }
            guard status == 0, count <= buffer.count, Reading.read(id.pid)?.id == id else { return [] }
            return parse(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
    }
}

/// What an agent's own records say about a session, beyond its processes.
/// Every field is optional: records differ by agent and version.
package struct SessionInfo: Sendable, Equatable {
    /// Claude Code's own `busy` or `idle`.
    package var busy: Bool?
    package var statusSince: Date?
    package var started: Date?
    package var version: String?
    package var background = false
    package var model: String?
    package var effort: String?
    package var tokens: Int?
    package var branch: String?
    /// The session's transcript file, when its location is known.
    package var transcript: String?
}

struct SessionIndex {
    private struct Command: Decodable {
        let osPid: Int32?
        let startedAtMs: Double?
        let conversationId: UUID?
        let chatTitle: String?
        let cwd: String?
    }
    private struct Claude: Decodable {
        let sessionId: UUID
        let pid: Int32
        let procStart: String
        let name: String?
        let cwd: String?
        let status: String?
        let statusUpdatedAt: Double?
        let startedAt: Double?
        let version: String?
        let kind: String?
    }
    private(set) var roots: [Identity: Set<Tag>] = [:]
    private(set) var titles: [Tag: String] = [:]
    private(set) var directories: [Tag: String] = [:]
    private(set) var details: [Tag: SessionInfo] = [:]
    private var homes: [URL] = []
    private var claudeStamp = timespec()
    private let home: URL
    private let claudeRecords: String

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        claudeRecords = home.appendingPathComponent(".claude/sessions").path
    }

    private func read<T: Decodable>(_ file: URL, as: T.Type, limit: Int) -> T? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= limit, let data = try? handle.read(upToCount: limit + 1),
              data.count <= limit else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private mutating func record(_ tag: Tag, title: String?, cwd: String?) {
        if let cwd, cwd.hasPrefix("/"), cwd.utf8.count <= 4096,
           !cwd.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
           directories[tag] == nil {
            directories[tag] = cwd
        }
        guard let title, titles[tag] == nil else { return }
        let text = title.prefix(100).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !text.isEmpty { titles[tag] = text }
    }

    /// Rebuild from the launch records. With `codex` false only Claude's small
    /// per-process records are read again, which keeps frequent status
    /// changes from re-reading Codex's larger stores between full refreshes.
    mutating func refresh(_ processes: [Int32: (Identity, Metadata)], codex: Bool = true) {
        let fm = FileManager.default
        if !codex {
            for (id, tags) in roots {
                let kept = tags.filter { $0.service != "Claude" }
                roots[id] = kept.isEmpty ? nil : kept
            }
            titles = titles.filter { $0.key.service != "Claude" }
            directories = directories.filter { $0.key.service != "Claude" }
            details = details.filter { $0.key.service != "Claude" }
            refreshClaude(processes)
            return
        }
        roots.removeAll(keepingCapacity: true)
        titles.removeAll(keepingCapacity: true)
        directories.removeAll(keepingCapacity: true)
        details.removeAll(keepingCapacity: true)
        homes = [home.appendingPathComponent(".codex")]
        for name in (try? fm.contentsOfDirectory(atPath: home.path)) ?? [] where name.hasPrefix(".codex-") {
            let directory = home.appendingPathComponent(name)
            if fm.fileExists(atPath: directory.appendingPathComponent("state_5.sqlite").path)
                || fm.fileExists(atPath: directory.appendingPathComponent("process_manager/chat_processes.json").path) {
                homes.append(directory)
            }
        }
        for directory in homes {
            let file = directory.appendingPathComponent("process_manager/chat_processes.json")
            guard let commands = read(file, as: [Command].self, limit: 4 << 20) else { continue }
            for command in commands {
                guard let pid = command.osPid, let (id, meta) = processes[pid],
                      let start = command.startedAtMs, abs(meta.started - start / 1000) < 2,
                      let session = command.conversationId else { continue }
                let tag = Tag(service: "Codex", session: session)
                roots[id, default: []].insert(tag)
                record(tag, title: command.chatTitle, cwd: command.cwd)
            }
        }
        refreshClaude(processes)
    }

    private mutating func refreshClaude(_ processes: [Int32: (Identity, Metadata)]) {
        let fm = FileManager.default
        // Native Claude Code runs as a version-named binary (kernel name
        // "2.1.347"), so match launch records by PID rather than process name.
        // Each record must also match the process start time, which Claude
        // writes in UTC, so a recycled PID never inherits a session.
        let sessions = URL(fileURLWithPath: claudeRecords, isDirectory: true)
        for file in (try? fm.contentsOfDirectory(atPath: claudeRecords)) ?? [] where file.hasSuffix(".json") {
            guard let pid = Int32(file.dropLast(5)), let (id, meta) = processes[pid],
                  let record = read(sessions.appendingPathComponent(file), as: Claude.self, limit: 32768),
                  record.pid == pid, Self.started(meta.started, matches: record.procStart) else { continue }
            let tag = Tag(service: "Claude", session: record.sessionId)
            roots[id, default: []].insert(tag)
            self.record(tag, title: record.name, cwd: record.cwd)
            var info = SessionInfo()
            if record.status == "busy" || record.status == "idle" { info.busy = record.status == "busy" }
            info.statusSince = Self.date(milliseconds: record.statusUpdatedAt)
            info.started = Self.date(milliseconds: record.startedAt)
            info.version = record.version.flatMap(Self.short)
            info.background = record.kind == "bg"
            if let cwd = directories[tag] {
                info.transcript = Self.claudeTranscript(home: home, cwd: cwd, session: record.sessionId)
            }
            details[tag] = info
        }
    }

    static func date(milliseconds: Double?) -> Date? {
        guard let milliseconds, milliseconds > 1e12, milliseconds < 1e13 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    /// Short single-line text from a record, or nil.
    static func short(_ text: String) -> String? {
        let value = text.prefix(64).filter { !$0.isNewline && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
        return value.isEmpty ? nil : String(value)
    }

    /// Claude Code keeps transcripts in a folder named after the working
    /// directory, with every character other than a letter or digit as `-`.
    static func claudeTranscript(home: URL, cwd: String, session: UUID) -> String {
        let folder = String(cwd.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
        return home.appendingPathComponent(".claude/projects").appendingPathComponent(folder)
            .appendingPathComponent(session.uuidString.lowercased() + ".jsonl").path
    }

    /// Claude's `procStart` is asctime() text. Accept UTC and local time.
    static func started(_ seconds: Double, matches text: String) -> Bool {
        var start = time_t(seconds)
        var parts = tm()
        var buffer = [CChar](repeating: 0, count: 32)
        for utc in [true, false] {
            guard (utc ? gmtime_r(&start, &parts) : localtime_r(&start, &parts)) != nil,
                  asctime_r(&parts, &buffer) != nil else { continue }
            let value = String(decoding: buffer.prefix { $0 > 0 && $0 != 10 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if value == text { return true }
        }
        return false
    }

    /// Cheap change signal for the Claude launch records. Claude Code
    /// rewrites a record in place when its status changes, which leaves the
    /// folder's own time unchanged, so the newest record time counts too.
    mutating func claudeRecordsChanged() -> Bool {
        var info = stat()
        var stamp = stat(claudeRecords, &info) == 0 ? info.st_mtimespec : timespec()
        if let names = try? FileManager.default.contentsOfDirectory(atPath: claudeRecords) {
            for name in names.prefix(4096) where name.hasSuffix(".json")
                && lstat(claudeRecords + "/" + name, &info) == 0 {
                let time = info.st_mtimespec
                if time.tv_sec > stamp.tv_sec || (time.tv_sec == stamp.tv_sec && time.tv_nsec > stamp.tv_nsec) { stamp = time }
            }
        }
        defer { claudeStamp = stamp }
        return stamp.tv_sec != claudeStamp.tv_sec || stamp.tv_nsec != claudeStamp.tv_nsec
    }

    // Look up only the observed IDs. Missing tables, locked stores or a new
    // schema simply leave the identifier visible without a conversation name.
    mutating func resolve(_ tags: Set<Tag>) {
        let wanted = tags.filter { $0.service == "Codex" && (titles[$0] == nil || directories[$0] == nil || details[$0] == nil) }
        guard !wanted.isEmpty else { return }
        // Newest schema first. Older stores fall back to fewer columns.
        let queries = [
            """
            SELECT substr(title,1,100), substr(cwd,1,4097), substr(model,1,64), substr(reasoning_effort,1,32),
                   tokens_used, substr(git_branch,1,256), substr(rollout_path,1,4097), created_at, substr(cli_version,1,64)
            FROM threads WHERE id=?1
            """,
            "SELECT substr(title,1,100), substr(cwd,1,4097) FROM threads WHERE id=?1",
            "SELECT substr(title,1,100), NULL FROM threads WHERE id=?1"
        ]
        for directory in homes {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            let path = directory.appendingPathComponent("state_5.sqlite").path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { continue }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard queries.contains(where: { sqlite3_prepare_v2(db, $0, -1, &stmt, nil) == SQLITE_OK }) else { continue }
            let columns = sqlite3_column_count(stmt)
            for tag in wanted {
                tag.session.uuidString.lowercased().withCString { key in
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_text(stmt, 1, key, -1, nil) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_ROW else { return }
                    func text(_ column: Int32) -> String? {
                        guard column < columns else { return nil }
                        return sqlite3_column_text(stmt, column).map { String(cString: $0) }
                    }
                    record(tag, title: text(0), cwd: text(1))
                    guard columns >= 9 else { return }
                    var info = details[tag] ?? SessionInfo()
                    info.model = text(2).flatMap(Self.short)
                    info.effort = text(3).flatMap(Self.short)
                    let tokens = sqlite3_column_int64(stmt, 4)
                    info.tokens = tokens > 0 ? Int(clamping: tokens) : nil
                    info.branch = text(5).flatMap(Self.short)
                    if let rollout = text(6), rollout.hasPrefix(home.path + "/"), !rollout.contains("/../") {
                        info.transcript = rollout
                    }
                    let created = sqlite3_column_int64(stmt, 7)
                    if created > 1_000_000_000, created < 10_000_000_000 {
                        info.started = Date(timeIntervalSince1970: TimeInterval(created))
                    }
                    info.version = text(8).flatMap(Self.short)
                    details[tag] = info
                }
            }
        }
    }
}
