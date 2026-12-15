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
    }
    private(set) var roots: [Identity: Set<Tag>] = [:]
    private(set) var titles: [Tag: String] = [:]
    private(set) var directories: [Tag: String] = [:]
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

    mutating func refresh(_ processes: [Int32: (Identity, Metadata)]) {
        roots.removeAll(keepingCapacity: true)
        titles.removeAll(keepingCapacity: true)
        directories.removeAll(keepingCapacity: true)
        let fm = FileManager.default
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
        }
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

    /// Cheap change signal for the Claude launch records: one stat per sample.
    mutating func claudeRecordsChanged() -> Bool {
        var info = stat()
        let stamp = stat(claudeRecords, &info) == 0 ? info.st_mtimespec : timespec()
        defer { claudeStamp = stamp }
        return stamp.tv_sec != claudeStamp.tv_sec || stamp.tv_nsec != claudeStamp.tv_nsec
    }

    // Look up only the observed IDs. Missing tables, locked stores or a new
    // schema simply leave the identifier visible without a conversation name.
    mutating func resolve(_ tags: Set<Tag>) {
        let wanted = tags.filter { $0.service == "Codex" && (titles[$0] == nil || directories[$0] == nil) }
        guard !wanted.isEmpty else { return }
        for directory in homes {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            let path = directory.appendingPathComponent("state_5.sqlite").path
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else { continue }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let query = "SELECT substr(title,1,100), substr(cwd,1,4097) FROM threads WHERE id=?1"
            if sqlite3_prepare_v2(db, query, -1, &stmt, nil) != SQLITE_OK {
                guard sqlite3_prepare_v2(db, "SELECT substr(title,1,100), NULL FROM threads WHERE id=?1",
                                         -1, &stmt, nil) == SQLITE_OK else { continue }
            }
            for tag in wanted {
                tag.session.uuidString.lowercased().withCString { key in
                    defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
                    guard sqlite3_bind_text(stmt, 1, key, -1, nil) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_ROW else { return }
                    record(tag, title: sqlite3_column_text(stmt, 0).map { String(cString: $0) },
                           cwd: sqlite3_column_text(stmt, 1).map { String(cString: $0) })
                }
            }
        }
    }
}
