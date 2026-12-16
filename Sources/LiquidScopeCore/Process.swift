import Darwin
import Foundation

package struct Identity: Hashable, Sendable {
    package let pid: Int32
    package let birth: UInt64
}

struct Reading {
    let id: Identity
    let cpu: UInt64
    let memory: UInt64
    let disk: UInt64
    var sampledAt: UInt64 = 0
    var energy: UInt64? = nil

    static func read(_ pid: Int32, power: Bool = false) -> Self? {
        if power {
            var full = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &full) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            if result == 0, full.ri_proc_start_abstime != 0 {
                return Self(id: Identity(pid: pid, birth: full.ri_proc_start_abstime),
                            cpu: full.ri_user_time &+ full.ri_system_time, memory: full.ri_phys_footprint,
                            disk: full.ri_diskio_bytesread &+ full.ri_diskio_byteswritten,
                            sampledAt: mach_absolute_time(), energy: full.ri_energy_nj)
            }
        }
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0, info.ri_proc_start_abstime != 0 else { return nil }
        return Self(id: Identity(pid: pid, birth: info.ri_proc_start_abstime),
                    cpu: info.ri_user_time &+ info.ri_system_time,
                    memory: info.ri_phys_footprint,
                    disk: info.ri_diskio_bytesread &+ info.ri_diskio_byteswritten,
                    sampledAt: mach_absolute_time())
    }

    func percent(previous: Self?, ticks: UInt64) -> Double? {
        guard let previous, id == previous.id, ticks > 0, cpu >= previous.cpu else { return nil }
        return 100 * Double(cpu - previous.cpu) / Double(ticks)
    }

    /// Average since birth, for a process born inside the sample interval.
    func percent(lifetime ticks: UInt64) -> Double? {
        ticks > 0 ? 100 * Double(cpu) / Double(ticks) : nil
    }

    /// Ticks since birth, only for a process born after the previous sample.
    func lifetime(since previousSample: UInt64) -> UInt64? {
        guard previousSample > 0, id.birth > previousSample, sampledAt > id.birth else { return nil }
        return sampledAt - id.birth
    }

    func watts(previous: Self?, seconds: Double) -> Double? {
        guard let previous, previous.id == id, let old = previous.energy, let energy,
              energy > 0, energy >= old, seconds > 0, seconds < 10 else { return nil }
        return Double(energy - old) / 1e9 / seconds
    }

    func interval(since previous: Self?, secondsPerTick: Double) -> UInt64? {
        guard let previous, id == previous.id, sampledAt > previous.sampledAt else { return nil }
        let ticks = sampledAt - previous.sampledAt
        return Double(ticks) * secondsPerTick < 10 ? ticks : nil
    }
}

struct Metadata {
    let parent: Int32
    let name: String
    let started: Double
    let uid: uid_t
    let zombie: Bool

    static func read(_ pid: Int32) -> Self? {
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: b))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size, b.pbi_pid == pid else { return nil }
        let name = withUnsafeBytes(of: b.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let short = withUnsafeBytes(of: b.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return Self(parent: Int32(b.pbi_ppid), name: name.isEmpty ? short : name,
                    started: Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1e6,
                    uid: b.pbi_uid, zombie: b.pbi_status == 5)
    }
}

package struct Origin: Hashable, Sendable {
    package let service: String
    package let session: UUID
    package let title: String
    package let evidence: String
    package var directory: String? = nil
    package var displayName: String {
        let project = directory?.split(separator: "/").last.map(String.init)
        let generic = title.isEmpty || ["$pickup", "/pickup"].contains(title.lowercased())
        guard let project else { return generic ? label : title }
        return generic || title == project ? project : "\(project) · \(title)"
    }
    package var hint: String {
        [label, title, directory].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    package var label: String { "\(service) · \(session.uuidString.prefix(8).lowercased())" }
}

package struct Sample: Identifiable, Sendable {
    package let id: Identity
    package let parent: Int32
    package let name: String
    package let started: Date
    package let cpu: Double?
    package let memory: UInt64
    package let growth: Int64?
    package let diskRate: Double?
    package let lastBusy: Date?
    package let origin: Origin?
    package let conflict: Bool
    package let browser: Bool
    package var gpuTimePercent: Double? = nil
    package var appProcessCount: Int? = nil
    package var watts: Double? = nil
    package var detached: Bool {
        parent == 1 && (origin != nil || name.lowercased().contains("headless"))
    }

    package var activity: String {
        if (cpu ?? 0) >= 1 || (diskRate ?? 0) > 0 { return "Active" }
        if cpu == nil { return "Sampling" }
        return "Quiet"
    }
}

package struct Snapshot: Sendable {
    package let rows: [Sample]
    package let total: Int
    package let pressure: String
    package let swap: UInt64?
    package let swapChange: Int64?
    package let hostCPU: Double?
    package let date: Date
    package var cores: [Double?] = []
    package var traffic: (down: Double, up: Double)? = nil
    /// Agent record details for sessions with running processes.
    package var sessions: [UUID: SessionInfo] = [:]

    package func descendants(of root: Identity) -> [Sample] {
        ProcessTree(rows).descendants(of: root)
    }
}

// One index per snapshot for parent navigation, detached roots and action previews.
package struct ProcessTree: Sendable {
    private let nodes: [Int32: Sample]
    private let children: [Int32: [Sample]]
    package let detached: Set<Identity>

    package init(_ rows: [Sample]) {
        var nodes: [Int32: Sample] = [:]
        nodes.reserveCapacity(rows.count)
        var children: [Int32: [Sample]] = [:]
        var roots = [Sample]()
        for row in rows {
            nodes[row.id.pid] = row
            if row.parent > 1 { children[row.parent, default: []].append(row) }
            if row.detached { roots.append(row) }
        }
        self.nodes = nodes
        self.children = children
        detached = Set(Self.walk(roots, children).map(\.id))
    }

    package func sample(_ id: Identity) -> Sample? {
        guard let row = nodes[id.pid], row.id == id else { return nil }
        return row
    }

    // Assign each process to its nearest running app, so nested apps never
    // count twice. Detached helpers without a provable parent stay separate.
    package func applications(_ names: [Int32: String]) -> (rows: [Sample], owners: [Identity: Identity]) {
        var owners: [Identity: Identity] = [:]
        var groups: [Identity: [Sample]] = [:]
        for row in nodes.values {
            var cursor = row
            for _ in 0..<min(nodes.count, 128) {
                if names[cursor.id.pid] != nil {
                    groups[cursor.id, default: []].append(row)
                    owners[row.id] = cursor.id
                    break
                }
                guard let next = parent(of: cursor) else { break }
                cursor = next
            }
        }
        let rows = groups.compactMap { id, members -> Sample? in
            guard let root = sample(id), let name = names[id.pid] else { return nil }
            let cpu = members.compactMap(\.cpu)
            let disk = members.compactMap(\.diskRate)
            let gpu = members.compactMap(\.gpuTimePercent)
            let gpuTotal = gpu.reduce(0, +)
            let power = members.compactMap(\.watts)
            return Sample(id: id, parent: root.parent, name: name, started: root.started,
                          cpu: cpu.count == members.count ? cpu.reduce(0, +) : nil,
                          memory: members.reduce(0) { $0 + $1.memory }, growth: nil,
                          diskRate: disk.count == members.count ? disk.reduce(0, +) : nil,
                          lastBusy: members.compactMap(\.lastBusy).max(), origin: nil, conflict: false,
                          browser: root.browser, gpuTimePercent: !gpu.isEmpty && gpuTotal <= 100 ? gpuTotal : nil,
                          appProcessCount: members.count, watts: power.isEmpty ? nil : power.reduce(0, +))
        }
        return (rows, owners)
    }

    package func parent(of row: Sample) -> Sample? {
        guard let parent = nodes[row.parent], parent.id.birth <= row.id.birth,
              parent.id != row.id else { return nil }
        return parent
    }

    package func descendants(of root: Identity) -> [Sample] {
        guard let row = sample(root) else { return [] }
        return Self.walk([row], children)
    }

    private static func walk(_ roots: [Sample], _ children: [Int32: [Sample]]) -> [Sample] {
        var seen = Set(roots.map(\.id))
        var result = roots
        var index = 0
        while index < result.count {
            let parent = result[index]
            for child in children[parent.id.pid] ?? [] where child.id.birth >= parent.id.birth {
                if seen.insert(child.id).inserted { result.append(child) }
            }
            index += 1
        }
        return result
    }
}

package enum Control {
    package enum Result: String, Sendable {
        case requested = "Signal sent"
        case protected = "Protected process"
        case changed = "Process exited or changed"
        case denied = "Permission denied"
    }

    // No privilege escalation. Never signal a process group or a recycled PID
    // deliberately. macOS still has a small check-to-signal race.
    private static func blocked(_ row: Sample) -> Result? {
        let pid = row.id.pid
        guard pid > 1, pid != getpid(), getuid() != 0 else { return .protected }
        guard let live = Metadata.read(pid), !live.zombie, live.name == row.name,
              live.parent == row.parent else { return .changed }
        guard live.uid == getuid(), !["LiquidBar", "LiquidScope", "Finder", "Dock", "SystemUIServer",
              "loginwindow", "WindowServer", "launchd", "kernel_task"].contains(live.name) else { return .protected }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return .denied }
        let executable = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !executable.hasPrefix("/System/Library/"), !executable.hasPrefix("/usr/libexec/"),
              !executable.hasPrefix("/sbin/") else { return .protected }
        guard Reading.read(pid)?.id == row.id else { return .changed }
        return nil
    }

    package static func request(_ row: Sample, force: Bool) -> Result {
        if let result = blocked(row) { return result }
        return kill(row.id.pid, force ? SIGKILL : SIGTERM) == 0 ? .requested : (errno == ESRCH ? .changed : .denied)
    }

    // Preflight the entire frozen preview before sending the first signal.
    // A new descendant is never silently added after confirmation.
    package static func stopTree(_ targets: [Sample], force: Bool = false) -> [Result] {
        for row in targets {
            if let result = blocked(row) { return [result] }
        }
        // Leaves first, so parents cannot respawn helpers that were just stopped.
        return targets.reversed().map { request($0, force: force) }
    }
}
