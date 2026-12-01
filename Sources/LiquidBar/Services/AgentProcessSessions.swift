import Darwin
import Foundation

/// Optional local CLI metadata. A PID alone is insufficient because the kernel reuses it.
struct AgentProcessSession: Hashable {
    let id: UUID
    let service: String
    let title: String

    private struct ManagedCommand: Decodable {
        let conversationId: UUID?
        let osPid: Int32?
        let startedAtMs: Int64?
        let chatTitle: String?
        let cwd: String?
    }

    private struct ClaudeSession: Decodable {
        let sessionId: UUID
        let pid: Int32
        let procStart: String
        let name: String?
        let cwd: String?
    }

    static func live(rows: [Int32: ProcessUsage.Row]) -> [Int32: Self] {
        var sessions: [Int32: Self] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let homes = UsageProfiles.codexHomes(in: home) + [home.appendingPathComponent(".codex")]
        for directory in homes {
            let url = directory.appendingPathComponent("process_manager/chat_processes.json")
            guard let records = read([ManagedCommand].self, from: url, limit: 4 * 1024 * 1024) else { continue }
            for record in records {
                guard let pid = record.osPid, rows[pid] != nil, let id = record.conversationId,
                      let ms = record.startedAtMs, let birth = birthTime(pid),
                      abs(birth - Double(ms) / 1000) < 2 else { continue }
                sessions[pid] = Self(id: id, service: "Codex", title: title(record.chatTitle, cwd: record.cwd))
            }
        }
        for row in rows.values where row.agent == "Claude" {
            let url = ClaudeUsageProfile.settingsDirectory.appendingPathComponent("sessions/\(row.pid).json")
            guard let record = read(ClaudeSession.self, from: url, limit: 32 * 1024), record.pid == row.pid,
                  let birth = birthTime(row.pid) else { continue }
            var seconds = time_t(birth)
            var buffer = [CChar](repeating: 0, count: 32)
            guard ctime_r(&seconds, &buffer) != nil,
                  String(decoding: buffer.prefix(while: { $0 != 0 && $0 != 10 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) == record.procStart else { continue }
            sessions[row.pid] = Self(id: record.sessionId, service: "Claude", title: title(record.name, cwd: record.cwd))
        }
        return sessions
    }

    private static func birthTime(_ pid: Int32) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    private static func title(_ name: String?, cwd: String?) -> String {
        let text = name ?? cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        return String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(45))
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL, limit: Int) -> T? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
