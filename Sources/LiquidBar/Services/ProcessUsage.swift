import Darwin
import Foundation

/// A single local sample. Only executable names, resource counters and parent links enter the model.
enum ProcessUsage {
    static let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    static func cpuText(_ corePercent: Double, cores: Int = cores) -> String {
        let share = min(100, max(0, corePercent / Double(max(1, cores))))
        return share > 0 && share < 0.05 ? "<0.1%" : String(format: "%.1f%%", share)
    }
    struct Row {
        let pid: Int32
        let parent: Int32
        let cpu: Double
        let rssKiB: Int64
        let tty: String // Numeric tdev on live samples. Resolve only for displayed agents.
        let name: String
        let agent: String?
    }

    static func parse(_ output: String, compact: Bool = false) -> [Int32: Row] {
        var output = output
        return output.withUTF8 { bytes in
            parse(bytes, compact: compact)
        }
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>, compact: Bool) -> [Int32: Row] {
        var rows: [Int32: Row] = [:]
        rows.reserveCapacity(1024)
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        // LC_ALL=C gives us ASCII field separators. Never split inside a
        // multibyte executable name, or build Characters for the numeric columns.
        var cursor = 0
        while cursor < bytes.count {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 10 { cursor += 1 }
            let end = cursor
            cursor += 1
            var pos = start
            func field() -> String {
                while pos < end && (bytes[pos] == 32 || bytes[pos] == 9) { pos += 1 }
                let lower = pos
                while pos < end && bytes[pos] != 32 && bytes[pos] != 9 { pos += 1 }
                return String(decoding: bytes[lower..<pos], as: UTF8.self)
            }
            guard let pid = Int32(field()), let parent = Int32(field()),
                  let cpu = Double(field()), let rss = Int64(field()), cpu.isFinite, rss >= 0 else { continue }
            let tty = field()
            // Like split(maxSplits: 5), consume only the last field separator.
            // Further spaces or tabs belong to the executable name.
            guard pos + 1 < end else { continue }
            pos += 1
            var path = String(decoding: bytes[pos..<end], as: UTF8.self)
            if compact {
                while path.last == " " { path.removeLast() }
                // ucomm is short. Resolve potential truncation and versioned
                // Claude executables, without reading argv or environment.
                if path.utf8.count >= 15 || path.first?.isNumber == true || path.hasPrefix("v") {
                    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
                    if length > 0 { path = String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self) }
                }
            }
            let name: String
            // Most ucomm values have no path. The byte check avoids a
            // backwards grapheme traversal for those names.
            if path.utf8.contains(UInt8(ascii: "/")), let slash = path.lastIndex(of: "/") {
                name = path.contains("/claude/versions/") ? "claude" : String(path[path.index(after: slash)...])
            } else {
                name = path
            }
            let agent: String?
            switch name.lowercased() {
            case "claude", "oclaude": agent = "Claude"
            case "codex": agent = "Codex"
            default: agent = nil
            }
            rows[pid] = Row(pid: pid, parent: parent, cpu: cpu, rssKiB: rss,
                            tty: tty, name: name, agent: agent)
        }
        return rows
    }

    static func terminalName(_ device: String) -> String? {
        guard device != "??", !device.isEmpty else { return nil }
        guard let slash = device.firstIndex(of: "/") else { return device }
        guard let major = UInt8(device[..<slash]),
              let minor = UInt32(device[device.index(after: slash)...]), minor <= 0xffffff else { return nil }
        // Darwin sys/types.h makedev is a function-like macro unavailable to Swift.
        let number = dev_t(bitPattern: UInt32(major) << 24 | minor)
        var buffer = [CChar](repeating: 0, count: 128)
        let length = Int32(buffer.count)
        return buffer.withUnsafeMutableBufferPointer { buf in
            guard let name = devname_r(number, mode_t(S_IFCHR), buf.baseAddress, length) else { return nil }
            return String(cString: name)
        }
    }

    struct Leader: Equatable, Sendable {
        let name: String
        let context: String
        let amount: String
        let score: Double
        let programs: [String]
    }

    static func details(rows: [Int32: Row], metric: SystemIndicatorMetric,
                        sessions: [Int32: AgentProcessSession] = [:], project: (Int32) -> String?) -> String {
        let result = leaders(rows: rows, metric: metric, sessions: sessions, project: project)
        guard !result.isEmpty else { return "" }
        let heading = metric == .cpu ? L10n.tr("Top processes · Total CPU") : L10n.tr("Top processes · resident memory")
        return ([heading] + result.flatMap { ["\($0.amount)  \($0.name) \($0.context)"] + $0.programs }).joined(separator: "\n")
    }

    private enum Owner: Hashable {
        case process(Int32)
        case session(UUID)
    }
    private struct Total {
        var cpu = 0.0
        var rss: Int64 = 0
        var count = 0

        mutating func add(_ row: Row) {
            cpu += row.cpu
            rss += row.rssKiB
            count += 1
        }
    }
    private struct Group {
        let root: Row
        var total = Total()
        var programs: [String: Total] = [:]

        mutating func add(_ row: Row, includeProgram: Bool) {
            total.add(row)
            if includeProgram { programs[row.name, default: Total()].add(row) }
        }
    }

    private static func grouped(_ rows: [Int32: Row], sessions: [Int32: AgentProcessSession]) -> [Owner: Group] {
        var groups: [Owner: Group] = [:]
        var owners: [Int32: Int32] = [:]
        groups.reserveCapacity(rows.count)
        owners.reserveCapacity(rows.count)
        var visited: [Int32] = []
        for row in rows.values {
            var pid = row.pid
            visited.removeAll(keepingCapacity: true)
            var owner: Int32 = 0
            while let current = rows[pid] {
                if let known = owners[pid] { owner = known; break }
                // A repeated PID on this walk is a cycle with no agent.
                // Mark it now so long chains need no linear visited search.
                owners[pid] = 0
                visited.append(pid)
                if sessions[pid] != nil || current.agent != nil { owner = pid; break }
                pid = current.parent
            }
            if owner != 0 {
                for ancestor in visited { owners[ancestor] = owner }
            }
            let root = owner == 0 ? row : (rows[owner] ?? row)
            let key = sessions[root.pid].map { Owner.session($0.id) } ?? .process(root.pid)
            groups[key, default: Group(root: root)].add(
                row, includeProgram: row.pid != root.pid || sessions[root.pid] != nil)
        }
        return groups
    }

    // Both metrics have identical ownership, session attribution and totals.
    // Walk each process tree once, then select the two different top fives.
    static func rankings(rows: [Int32: Row], sessions: [Int32: AgentProcessSession],
                         project: (Int32) -> String?) -> [SystemIndicatorMetric: [Leader]] {
        let groups = grouped(rows, sessions: sessions)
        return [.cpu: leaders(groups: groups, metric: .cpu, sessions: sessions, project: project),
                .ram: leaders(groups: groups, metric: .ram, sessions: sessions, project: project)]
    }

    static func leaders(rows: [Int32: Row], metric: SystemIndicatorMetric,
                        sessions: [Int32: AgentProcessSession] = [:], project: (Int32) -> String?) -> [Leader] {
        leaders(groups: grouped(rows, sessions: sessions), metric: metric, sessions: sessions, project: project)
    }

    private static func leaders(groups: [Owner: Group], metric: SystemIndicatorMetric,
                                sessions: [Int32: AgentProcessSession], project: (Int32) -> String?) -> [Leader] {
        func amount(_ total: Total) -> String {
            metric == .cpu ? cpuText(total.cpu)
                : ByteCountFormatter.string(fromByteCount: total.rss * 1024, countStyle: .memory)
        }
        func score(_ total: Total) -> Double { metric == .cpu ? total.cpu : Double(total.rss) }
        func higher(_ lhs: Group, _ rhs: Group) -> Bool {
            if score(lhs.total) != score(rhs.total) { return score(lhs.total) > score(rhs.total) }
            return lhs.root.pid < rhs.root.pid
        }
        var ranked: [Group] = []
        for group in groups.values {
            if ranked.count == 5 && !higher(group, ranked[4]) { continue }
            let index = ranked.firstIndex { higher(group, $0) } ?? ranked.count
            ranked.insert(group, at: index)
            if ranked.count > 5 { ranked.removeLast() }
        }
        var result: [Leader] = []
        for group in ranked.prefix(5) {
            let root = group.root
            let session = sessions[root.pid]
            if let agent = session?.service ?? root.agent {
                let identifier = session.map { String($0.id.uuidString.prefix(8)).lowercased() } ?? "#\(root.pid)"
                let location = session?.title ?? [project(root.pid), terminalName(root.tty)]
                    .compactMap { $0 }.joined(separator: " · ")
                let rankedPrograms = group.programs.sorted {
                    let a = score($0.value), b = score($1.value)
                    return a == b ? $0.key < $1.key : a > b
                }
                let programs = rankedPrograms.prefix(2).map { name, usage in
                    "    ↳ \(name.prefix(30)) ×\(usage.count)  \(amount(usage))"
                }
                result.append(Leader(name: "\(agent) \(identifier)", context: location, amount: amount(group.total),
                                     score: score(group.total), programs: programs))
            } else {
                result.append(Leader(name: String(root.name.prefix(40)), context: "#\(root.pid)",
                                     amount: amount(group.total), score: score(group.total), programs: []))
            }
        }
        return result
    }

    static func sample() -> [SystemIndicatorMetric: [Leader]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,ppid=,%cpu=,rss=,tdev=,ucomm="]
        process.environment = ["LC_ALL": "C"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        finished.wait()
        guard process.terminationStatus == 0 else { return [:] }
        let rows = parse(String(decoding: data, as: UTF8.self), compact: true)
        let sessions = AgentProcessSession.live(rows: rows)
        func project(_ pid: Int32) -> String? {
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
            return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
                let path = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                return path.isEmpty ? nil : String(URL(fileURLWithPath: path).lastPathComponent.prefix(32))
            }
        }
        return rankings(rows: rows, sessions: sessions, project: project)
    }
}

/// One in-flight inventory for all displays and both resource pucks.
/// No timer. The last ten rows are reused on rapid exits and re-entry.
@MainActor
final class PuckLeaders {
    typealias Rankings = [SystemIndicatorMetric: [ProcessUsage.Leader]]
    static let shared = PuckLeaders()
    private var sample: Rankings = [:]
    private var sampledAt = ContinuousClock.now.advanced(by: .seconds(-60))
    private var pending: Task<Void, Never>?
    private let collect: @Sendable () -> Rankings

    init(collect: @escaping @Sendable () -> Rankings = ProcessUsage.sample) {
        self.collect = collect
    }

    func cached(_ metric: SystemIndicatorMetric) -> [ProcessUsage.Leader] {
        sampledAt.duration(to: .now) < .seconds(6) ? sample[metric] ?? [] : []
    }

    @discardableResult func refresh() -> Task<Void, Never>? {
        if let pending { return pending }
        guard sampledAt.duration(to: .now) >= .seconds(3) else { return nil }
        let job = Task.detached(priority: .userInitiated, operation: collect)
        let task = Task {
            sample = await job.value
            sampledAt = .now
            pending = nil
        }
        pending = task
        return task
    }
}
