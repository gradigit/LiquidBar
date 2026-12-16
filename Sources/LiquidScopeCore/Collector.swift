import Darwin
import Foundation

struct Attribution {
    var direct: [Identity: Set<Tag>]
    var registry: [Identity: Set<Tag>]
    var processes: [Int32: (Identity, Metadata)]
    var titles: [Tag: String]
    var directories: [Tag: String] = [:]

    // Nearest session wins, so every process belongs to at most one session
    // and session totals never double count. A process's own launch record
    // outranks the session ID it inherited from the agent that started it.
    // Two inherited IDs (an agent started inside another agent's session)
    // resolve to the inner agent's session, judged by the nearest tagged ancestor.
    func resolve(_ id: Identity) -> (Origin?, Bool) {
        var cursor = id
        var ambiguous: (tags: Set<Tag>, at: Identity, record: Bool)?
        // Bound malformed cycles without allocating a Set for every process.
        for _ in 0..<min(processes.count, 128) {
            guard let (identity, info) = processes[cursor.pid], identity == cursor else { break }
            let records = registry[cursor]
            let record = records?.isEmpty == false
            if let here = record ? records : direct[cursor], !here.isEmpty {
                if let pending = ambiguous {
                    // An agent's own launch record names the inner session.
                    // Otherwise the inner ID is the one this ancestor did not inherit.
                    let inner = record && here.count == 1 && pending.tags.isSuperset(of: here)
                        ? here : pending.tags.subtracting(direct[cursor] ?? [])
                    guard inner.count == 1, let tag = inner.first else { return (nil, true) }
                    return (origin(tag, at: pending.at, of: id, record: pending.record), false)
                }
                if here.count == 1, let tag = here.first { return (origin(tag, at: cursor, of: id, record: record), false) }
                ambiguous = (here, cursor, record)
            }
            guard info.parent > 1, info.parent != cursor.pid, let (parent, _) = processes[info.parent],
                  parent.birth <= cursor.birth else { break }
            cursor = parent
        }
        return (nil, ambiguous != nil)
    }

    private func origin(_ tag: Tag, at cursor: Identity, of id: Identity, record: Bool) -> Origin {
        let evidence = record ? "Launch record + start time" : "Inherited session ID"
        return Origin(service: tag.service, session: tag.session, title: titles[tag] ?? "",
                      evidence: cursor == id ? evidence : "\(evidence) via PID \(cursor.pid)",
                      directory: directories[tag])
    }
}

package actor Collector {
    private var gpu = GPUTime()
    private var activity = Activity()
    private var previous: [Identity: Reading] = [:]
    private var busy: [Identity: Date] = [:]
    private var tags: [Identity: Set<Tag>] = [:]
    private var sessions = SessionIndex()
    private var refreshed: TimeInterval = -.infinity
    private var lastTicks: UInt64 = 0
    private var lastSwap: UInt64?
    private var lastCPU: [UInt32]?
    private var scratch = [UInt8](repeating: 0, count: 1 << 20)
    private var inventory = [kinfo_proc](repeating: kinfo_proc(), count: 1024)
    private struct CachedProcess {
        let short: String
        let info: Metadata
        let browser: Bool
        var probed: Bool
    }
    private var names: [Identity: CachedProcess] = [:]
    private let secondsPerTick: Double

    package init() {
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        secondsPerTick = Double(scale.numer) / Double(scale.denom) / 1e9
    }

    // Refresh parent links in one syscall. Only new identities or changed
    // executable names need a separate full BSD metadata lookup.
    private func inventoryCount() -> Int {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        let stride = MemoryLayout<kinfo_proc>.stride
        while inventory.count <= 65536 {
            var size = stride * inventory.count
            let result = inventory.withUnsafeMutableBytes {
                sysctl(&query, 4, $0.baseAddress, &size, nil, 0)
            }
            if result == 0 { return min(size / stride, inventory.count) }
            guard errno == ENOMEM else { return 0 }
            inventory = Array(repeating: kinfo_proc(), count: inventory.count * 2)
        }
        return 0
    }

    private func hostPercent() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let current = withUnsafeBytes(of: info.cpu_ticks) { Array($0.bindMemory(to: UInt32.self)) }
        defer { lastCPU = current }
        guard let lastCPU else { return nil }
        let delta = zip(current, lastCPU).map { UInt64($0 &- $1) }
        let total = delta.reduce(0, +)
        return total > 0 ? 100 * (1 - Double(delta[Int(CPU_STATE_IDLE)]) / Double(total)) : nil
    }

    private func pressure() -> String {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return "Unknown" }
        switch level {
        case 1: return "Normal"
        case 2: return "Warning"
        case 4: return "Critical"
        default: return "Unknown"
        }
    }

    private func swapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout.size(ofValue: usage)
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    package func snapshot(details: Bool = false) -> Snapshot {
        let now = Date()
        let ticks = mach_absolute_time()
        let elapsed = ticks &- lastTicks
        let seconds = Double(elapsed) * secondsPerTick
        let baseline = lastTicks != 0 && seconds > 0 && seconds < 10
        let host = hostPercent()
        if !details || !baseline { activity = Activity() }
        let cores = details ? activity.cores() : []
        let traffic = details ? activity.rates(seconds: seconds) : nil
        let gpuTime = gpu.sample()
        let swap = swapUsed()
        let total = inventoryCount()
        var readings = [Identity: Reading]()
        var meta = [Int32: (Identity, Metadata)]()
        var nextNames = [Identity: CachedProcess]()
        nextNames.reserveCapacity(total)
        meta.reserveCapacity(total)
        readings.reserveCapacity(total)
        for index in 0..<total {
            var entry = inventory[index]
            let pid = entry.kp_proc.p_pid
            guard pid > 1, entry.kp_proc.p_stat != 5, let reading = Reading.read(pid, power: details) else { continue }
            let id = reading.id
            let short = withUnsafeBytes(of: &entry.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let info: Metadata
            if var cached = names[id], cached.short == short {
                info = Metadata(parent: entry.kp_eproc.e_ppid, name: cached.info.name, started: cached.info.started,
                                uid: cached.info.uid, zombie: false)
                // A helper whose launcher exited is reparented to launchd and
                // loses its tree link. Read its inherited session ID once.
                if info.parent == 1, !cached.probed {
                    cached.probed = true
                    let found = cached.browser || !appBundle(pid) ? EnvironmentTags.read(id, scratch: &scratch) : []
                    if !found.isEmpty { tags[id] = found }
                }
                nextNames[id] = cached
            } else {
                guard let current = Metadata.read(pid), !current.zombie, current.uid == getuid() else { continue }
                info = current
                tags[id] = nil
                let name = info.name.lowercased()
                let browser = name.contains("chrome") || name.contains("chromium") || name.contains("headless")
                    || name == "plugin-container" || name.contains("playwright") || name.contains("firefox") || name.contains("webkit")
                // Orphans may be leftovers of an ended agent command. Apps a
                // session merely opened are the user's apps, not agent work.
                let probe = browser || Self.workers.contains(name) || name.hasPrefix("python")
                    || (info.parent == 1 && !appBundle(pid))
                nextNames[id] = CachedProcess(short: short, info: info, browser: browser, probed: probe)
                if probe {
                    let found = EnvironmentTags.read(id, scratch: &scratch)
                    if !found.isEmpty { tags[id] = found }
                }
            }
            readings[id] = reading
            meta[pid] = (id, info)
        }
        names = nextNames
        tags = tags.filter { readings[$0.key] != nil }
        busy = busy.filter { readings[$0.key] != nil }
        let uptime = ProcessInfo.processInfo.systemUptime
        // New tagged workers already have an ID. New Claude launch records
        // apply on the next sample; Codex records and titles follow the
        // regular cadence, even when a build spawns hundreds of workers.
        // Claude status changes rewrite records often, so they reread only
        // Claude's records; everything is reread every 15 seconds.
        let claudeChanged = sessions.claudeRecordsChanged()
        if uptime - refreshed >= 15 {
            sessions.refresh(meta)
            sessions.resolve(Set(tags.values.joined()).union(sessions.roots.values.joined()))
            refreshed = uptime
        } else if claudeChanged {
            sessions.refresh(meta, codex: false)
        }
        let resolver = Attribution(direct: tags, registry: sessions.roots, processes: meta, titles: sessions.titles,
                                   directories: sessions.directories)
        var rows = [Sample]()
        rows.reserveCapacity(readings.count)
        for (id, reading) in readings {
            guard let (_, info) = meta[id.pid] else { continue }
            let interval = reading.interval(since: previous[id], secondsPerTick: secondsPerTick)
            let old = interval == nil ? nil : previous[id]
            var cpu = interval.flatMap { reading.percent(previous: old, ticks: $0) }
            var rate: Double? = interval.flatMap { ticks in
                guard let old, reading.disk >= old.disk else { return nil }
                return Double(reading.disk - old.disk) / (Double(ticks) * secondsPerTick)
            }
            // Short-lived build and tool workers would otherwise be invisible
            // to tree and session totals until their second sample.
            if interval == nil, baseline, let life = reading.lifetime(since: lastTicks) {
                cpu = reading.percent(lifetime: life)
                rate = Double(reading.disk) / (Double(life) * secondsPerTick)
            }
            if (cpu ?? 0) >= 1 || (rate ?? 0) > 0 { busy[id] = now }
            let (origin, conflict) = resolver.resolve(id)
            rows.append(Sample(id: id, parent: info.parent, name: info.name, started: Date(timeIntervalSince1970: info.started),
                               cpu: cpu, memory: reading.memory,
                               growth: old.map { Int64(clamping: reading.memory) - Int64(clamping: $0.memory) },
                               diskRate: rate, lastBusy: busy[id], origin: origin, conflict: conflict,
                               browser: names[id]?.browser == true, gpuTimePercent: interval == nil ? nil : gpuTime[id.pid],
                               watts: interval.flatMap { reading.watts(previous: old, seconds: Double($0) * secondsPerTick) }))
        }
        let change = baseline ? swap.flatMap { value in lastSwap.map { Int64(clamping: value) - Int64(clamping: $0) } } : nil
        previous = readings
        lastTicks = ticks
        lastSwap = swap
        var details = [UUID: SessionInfo]()
        for (tag, info) in sessions.details { details[tag.session] = info }
        return Snapshot(rows: rows, total: total, pressure: pressure(), swap: swap,
                        swapChange: change, hostCPU: baseline ? host : nil, date: now, cores: cores, traffic: traffic,
                        sessions: details)
    }

    private func appBundle(_ pid: Int32) -> Bool {
        scratch.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return false }
            let length = Int(proc_pidpath(pid, base, UInt32(min(buffer.count, 4096))))
            defer { memset_s(base, buffer.count, 0, max(0, length)) }
            guard length > 0 else { return false }
            let marker = Array(".app/Contents/MacOS/".utf8)
            let path = UnsafeRawBufferPointer(rebasing: buffer[..<length])
            guard path.count >= marker.count else { return false }
            for offset in 0...(path.count - marker.count) where path[offset] == marker[0] {
                if path[offset..<(offset + marker.count)].elementsEqual(marker) { return true }
            }
            return false
        }
    }

    private static let workers: Set<String> = [
        "node", "bun", "deno", "npm", "npx", "pnpm", "yarn", "tsx", "uv", "ruby", "java",
        "zsh", "bash", "fish", "sh", "swift", "swift-frontend", "swift-driver", "xcodebuild",
        "cargo", "rustc", "go", "git", "make", "claude", "oclaude", "codex", "agent-browser"
    ]
}
