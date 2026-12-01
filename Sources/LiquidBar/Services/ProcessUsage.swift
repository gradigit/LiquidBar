import Darwin
import Foundation

/// A single local sample. Only executable names, resource counters and parent links enter the model.
enum ProcessUsage {
    struct Row {
        let pid: Int32
        let parent: Int32
        let cpu: Double
        let rssKiB: Int64
        let tty: String
        let name: String
        let agent: String?
    }

    static func parse(_ output: String) -> [Int32: Row] {
        var rows: [Int32: Row] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(maxSplits: 5, whereSeparator: { $0.isWhitespace })
            guard fields.count == 6, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
                  let cpu = Double(fields[2]), let rss = Int64(fields[3]), cpu.isFinite, rss >= 0 else { continue }
            let path = String(fields[5])
            let name = URL(fileURLWithPath: path).lastPathComponent
            let agent: String?
            switch name.lowercased() {
            case "claude", "oclaude": agent = "Claude"
            case "codex": agent = "Codex"
            default: agent = path.contains("/claude/versions/") ? "Claude" : nil
            }
            rows[pid] = Row(pid: pid, parent: parent, cpu: cpu, rssKiB: rss,
                            tty: String(fields[4]), name: name, agent: agent)
        }
        return rows
    }

    static func details(rows: [Int32: Row], metric: SystemIndicatorMetric,
                        sessions: [Int32: AgentProcessSession] = [:], project: (Int32) -> String?) -> String {
        enum Owner: Hashable {
            case process(Int32)
            case session(UUID)
        }
        struct Total {
            var cpu = 0.0
            var rss: Int64 = 0
            var count = 0

            mutating func add(_ row: Row) {
                cpu += row.cpu
                rss += row.rssKiB
                count += 1
            }
        }
        func amount(_ total: Total) -> String {
            metric == .cpu ? String(format: "%.1f%%", total.cpu)
                : ByteCountFormatter.string(fromByteCount: total.rss * 1024, countStyle: .memory)
        }
        func score(_ total: Total) -> Double { metric == .cpu ? total.cpu : Double(total.rss) }
        struct Group {
            let root: Row
            var total = Total()
            var programs: [String: Total] = [:]
        }
        var groups: [Owner: Group] = [:]
        var owners: [Int32: Int32] = [:]
        for row in rows.values {
            var pid = row.pid
            var visited: Set<Int32> = []
            var owner: Int32 = 0
            while let current = rows[pid], visited.insert(pid).inserted {
                if let known = owners[pid] { owner = known; break }
                if sessions[pid] != nil || current.agent != nil { owner = pid; break }
                pid = current.parent
            }
            for ancestor in visited { owners[ancestor] = owner }
            let root = owner == 0 ? row : (rows[owner] ?? row)
            let key = sessions[root.pid].map { Owner.session($0.id) } ?? .process(root.pid)
            var group = groups[key] ?? Group(root: root)
            group.total.add(row)
            if row.pid != root.pid || sessions[root.pid] != nil {
                group.programs[row.name, default: Total()].add(row)
            }
            groups[key] = group
        }
        let ranked = groups.values.sorted {
            if score($0.total) != score($1.total) { return score($0.total) > score($1.total) }
            return $0.root.pid < $1.root.pid
        }
        var lines: [String] = []
        for group in ranked.prefix(5) {
            let root = group.root
            let session = sessions[root.pid]
            if let agent = session?.service ?? root.agent {
                let identifier = session.map { String($0.id.uuidString.prefix(8)).lowercased() } ?? "#\(root.pid)"
                let location = session?.title ?? [project(root.pid), root.tty == "??" ? nil : root.tty]
                    .compactMap { $0 }.joined(separator: " · ")
                lines.append("\(amount(group.total))  \(agent) \(identifier)  \(location)")
                let rankedPrograms = group.programs.sorted {
                    let a = score($0.value), b = score($1.value)
                    return a == b ? $0.key < $1.key : a > b
                }
                for (name, usage) in rankedPrograms.prefix(2) {
                    lines.append("    ↳ \(name.prefix(30)) ×\(usage.count)  \(amount(usage))")
                }
            } else {
                lines.append("\(amount(group.total))  \(root.name.prefix(40)) #\(root.pid)")
            }
        }
        guard !lines.isEmpty else { return "" }
        let heading = metric == .cpu ? L10n.tr("Top processes · CPU per core") : L10n.tr("Top processes · resident memory")
        return ([heading] + lines).joined(separator: "\n")
    }

    static func sample(_ metric: SystemIndicatorMetric) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,ppid=,%cpu=,rss=,tty=,comm="]
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return "" }
        let rows = parse(String(decoding: data, as: UTF8.self))
        return details(rows: rows, metric: metric, sessions: AgentProcessSession.live(rows: rows)) { pid in
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
            return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
                let path = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                return path.isEmpty ? nil : String(URL(fileURLWithPath: path).lastPathComponent.prefix(32))
            }
        }
    }
}
