import Foundation
import Darwin

@main
enum ScopeChecks {
    static func main() async throws {
        if CommandLine.arguments.contains("--fixture") {
            sleep(15)
            return
        }
        let parent = Identity(pid: 123, birth: 20)
        let oldTraffic: [UInt16: Activity.Traffic] = [1: .init(received: 10, sent: 100)]
        let newTraffic: [UInt16: Activity.Traffic] = [1: .init(received: 14, sent: 122)]
        let rates = Activity.delta(oldTraffic, newTraffic, seconds: 2)
        precondition(rates?.0 == 2 && rates?.1 == 11)
        precondition(Activity.delta(newTraffic, oldTraffic, seconds: 2) == nil)
        precondition(Activity.delta([:], newTraffic, seconds: 2) == nil)
        let baseline = Reading(id: parent, cpu: 0, memory: 1, disk: 0, energy: 500)
        let powered = Reading(id: parent, cpu: 0, memory: 1, disk: 0, energy: 3000000500)
        precondition(powered.watts(previous: baseline, seconds: 2) == 1.5)
        precondition(baseline.watts(previous: powered, seconds: 2) == nil)
        let counters = [UInt64(1): GPUTime.Reading(pid: 123, counters: [100, 100])]
        let updated = [UInt64(1): GPUTime.Reading(pid: 123, counters: [130, 120])]
        precondition(GPUTime.rates(counters, updated, elapsed: 200)[123] == 25)
        precondition(GPUTime.rates(updated, counters, elapsed: 200).isEmpty)
        precondition(GPUTime.rates(counters, updated, elapsed: 10).isEmpty)
        precondition(GPUTime.rates([:], updated, elapsed: 200).isEmpty)
        precondition(GPUTime.rates(counters, updated, elapsed: 0).isEmpty)
        let child = Identity(pid: 124, birth: 21)
        let tag = Tag(service: "Codex", session: UUID())
        let conflicting = Tag(service: "Claude", session: UUID())
        let meta = Metadata(parent: parent.pid, name: "worker", started: 0, uid: getuid(), zombie: false)
        var graph = Attribution(direct: [:], registry: [parent: [tag]],
                                processes: [parent.pid: (parent, meta), child.pid: (child, meta)], titles: [:])
        precondition(graph.resolve(child).0?.session == tag.session)
        graph.titles[tag] = "$pickup"
        graph.directories[tag] = "/tmp/Workspace/Example"
        precondition(graph.resolve(child).0?.displayName == "Example")
        graph.titles[tag] = "Render frames"
        precondition(graph.resolve(child).0?.displayName == "Example · Render frames")
        graph.registry = [:]
        precondition(graph.resolve(child).0 == nil) // cycle
        graph.direct = [child: [tag]]
        graph.processes.removeValue(forKey: parent.pid)
        precondition(graph.resolve(child).0?.session == tag.session)
        // A process's own launch record outranks the ID it inherited.
        graph.registry = [child: [conflicting]]
        precondition(graph.resolve(child).0?.session == conflicting.session && !graph.resolve(child).1)
        graph.registry = [:]
        graph.direct = [child: [tag, conflicting]]
        precondition(graph.resolve(child).1 && graph.resolve(child).0 == nil)
        let read = Reading(id: parent, cpu: 300, memory: 0, disk: 0)
        precondition(read.percent(previous: Reading(id: parent, cpu: 150, memory: 0, disk: 0), ticks: 100) == 150)
        let reused = Identity(pid: 123, birth: 30)
        let first = Reading(id: parent, cpu: 0, memory: 0, disk: 0, sampledAt: 100)
        let next = Reading(id: parent, cpu: 3, memory: 0, disk: 0, sampledAt: 125)
        precondition(next.interval(since: first, secondsPerTick: 0.1) == 25)
        precondition(next.interval(since: first, secondsPerTick: 1) == nil)
        precondition(first.interval(since: next, secondsPerTick: 0.1) == nil)
        func sample(_ id: Identity, parent: Int32) -> Sample {
            Sample(id: id, parent: parent, name: "headless", started: Date(), cpu: 0,
                   memory: 1, growth: nil, diskRate: nil, lastBusy: nil,
                   origin: nil, conflict: false, browser: true)
        }
        let worker = sample(child, parent: parent.pid)
        let originalTree = ProcessTree([worker, sample(parent, parent: 1)])
        let apps = originalTree.applications([parent.pid: "Parent"])
        precondition(apps.rows.first?.appProcessCount == 2)
        precondition(apps.rows.count == 1 && apps.rows.first?.memory == 2 && apps.owners[child] == parent)
        let nested = originalTree.applications([parent.pid: "Parent", child.pid: "Child"])
        precondition(nested.rows.allSatisfy { $0.appProcessCount == 1 })
        precondition(nested.rows.count == 2 && nested.rows.allSatisfy { $0.memory == 1 })
        precondition(originalTree.detached == [parent, child])
        precondition(originalTree.parent(of: worker)?.id == parent)
        let recycled = ProcessTree([worker, sample(reused, parent: 1)])
        precondition(recycled.parent(of: worker) == nil && recycled.detached == [reused])
        precondition(recycled.descendants(of: parent).isEmpty)
        precondition(recycled.descendants(of: reused).map(\.id) == [reused])
        precondition(read.percent(previous: Reading(id: reused, cpu: 10, memory: 0, disk: 0), ticks: 100) == nil)
        var raw: [UInt8] = [2, 0, 0, 0]
        raw += "/bin/foo\0\0foo\0CLAUDE_CODE_SESSION_ID=\(conflicting.session)\0".utf8
        raw += "UNRELATED=value\0CODEX_THREAD_ID=\(tag.session)\0\0".utf8
        precondition(raw.withUnsafeBytes(EnvironmentTags.parse) == [tag])
        for n in 0..<raw.count - 2 {
            precondition(raw.prefix(n).withUnsafeBytes(EnvironmentTags.parse).isEmpty)
        }
        print("PASS identity, counter deltas, tag boundaries, cycles, conflicts and attribution")
        checkAttribution()
        try checkLaunchRecords()
        checkForest()
        checkTerminal()
        checkPorts()
        try checkCounters()

        let collector = Collector()
        for force in [false, true] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = ["--fixture"]
            process.environment = ["CODEX_THREAD_ID": tag.session.uuidString]
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            let pid = process.processIdentifier
            let snapshot = await collector.snapshot()
            guard let row = snapshot.rows.first(where: { $0.id.pid == pid }),
                  let own = snapshot.rows.first(where: { $0.id.pid == getpid() }) else { fatalError("Missing fixture") }
            var scratch = [UInt8](repeating: 0, count: 262144)
            guard EnvironmentTags.read(row.id, scratch: &scratch) == [tag] else {
                print("FAIL fixture tag unreadable")
                process.terminate()
                process.waitUntilExit()
                exit(1)
            }
            precondition(scratch.allSatisfy { $0 == 0 })
            // Second fixture is born between samples: CPU comes from its lifetime.
            precondition(!force || row.cpu != nil)
            precondition(snapshot.descendants(of: own.id).contains { $0.id == row.id })
            precondition(Control.request(own, force: force) == .protected)
            let fake = Sample(id: Identity(pid: pid, birth: row.id.birth + 1), parent: row.parent, name: row.name,
                              started: row.started, cpu: nil, memory: 0, growth: nil, diskRate: nil,
                              lastBusy: nil, origin: nil, conflict: false, browser: false)
            precondition(Control.request(fake, force: force) == .changed && process.isRunning)
            precondition(Control.stopTree([row, fake]) == [.changed] && process.isRunning)
            precondition(Control.stopTree([own, row]) == [.protected] && process.isRunning)
            precondition(Control.request(row, force: force) == .requested)
            process.waitUntilExit()
            precondition(process.terminationReason == .uncaughtSignal)
            precondition(process.terminationStatus == (force ? SIGKILL : SIGTERM))
            precondition(Control.request(row, force: force) == .changed)
        }
        print("PASS disposable child, protected self, stale identity, stop, force quit, exited process, new-process CPU")
        try await checkOrphan(tag)
        let probe = Collector()
        var wall = [Double]()
        var cpu = [Double]()
        let extended = CommandLine.arguments.contains("--extended")
        var footprint = [UInt64]()
        for index in 0..<(extended ? 33 : 13) {
            let start = ProcessInfo.processInfo.systemUptime
            let cost = clock()
            let snapshot = await probe.snapshot()
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let cpuMS = 1000 * Double(clock() - cost) / Double(CLOCKS_PER_SEC)
            precondition(!snapshot.rows.isEmpty)
            if index == 0 {
                precondition(snapshot.rows.allSatisfy { $0.cpu == nil })
                print("Cold ms \(ms), readable \(snapshot.rows.count), browser rows \(snapshot.rows.filter(\.browser).count), tagged browser rows \(snapshot.rows.filter { $0.browser && $0.origin != nil }.count)")
            } else {
                precondition(snapshot.rows.contains { $0.cpu != nil })
                wall.append(ms)
                cpu.append(cpuMS)
                if let own = snapshot.rows.first(where: { $0.id.pid == getpid() }) {
                    footprint.append(own.memory)
                }
            }
            try await Task.sleep(for: .milliseconds(extended ? 1000 : 250))
        }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        print("Warm samples \(wall.count), median wall ms \(median(wall)), median CPU ms \(median(cpu)), max wall ms \(wall.max()!)")
        print("Harness footprint first / last / peak bytes \(footprint.first ?? 0) / \(footprint.last ?? 0) / \(footprint.max() ?? 0)")
    }

    static func meta(_ parent: Int32, _ name: String = "worker") -> Metadata {
        Metadata(parent: parent, name: name, started: 0, uid: getuid(), zombie: false)
    }

    /// Controlling TTY and the ancestor chain, which continues past
    /// processes of other users such as the root-owned `login`.
    static func checkTerminal() {
        precondition(TerminalLookup.path(-1) == nil)
        // An agent's own pseudo terminal resolves to the tab the app opened.
        let nested = TerminalLocation(chain: [.init(pid: 40, tty: "/dev/ttys017"), .init(pid: 30, tty: nil),
                                              .init(pid: 20, tty: "/dev/ttys022"), .init(pid: 10, tty: nil)])
        precondition(nested.tty(below: 10) == "/dev/ttys022" && nested.tty(below: 40) == nil && nested.tty(below: 99) == nil)
        guard let own = Reading.read(getpid()), let location = TerminalLookup.locate(own.id) else {
            preconditionFailure("Own process location unavailable")
        }
        precondition(location.ancestors.first == getppid() && !location.ancestors.contains(1))
        if let name = ttyname(STDIN_FILENO) ?? ttyname(STDOUT_FILENO) {
            precondition(location.tty == String(cString: name))
        }
        precondition(TerminalLookup.locate(Identity(pid: own.id.pid, birth: own.id.birth + 1)) == nil)
        print("Terminal lookup tty \(location.tty ?? "none"), ancestors \(location.ancestors.count)")
    }

    /// A real loopback listener on an ephemeral port is reported once,
    /// as loopback only, and disappears when closed.
    static func checkPorts() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        precondition(bound)
        let port = UInt16(bigEndian: address.sin_port)
        let found = ListeningPorts.read([getpid()]).filter { $0.port == port }
        precondition(found == [ListeningPort(port: port, pid: getpid(), local: true)])
        close(fd)
        precondition(!ListeningPorts.read([getpid()]).contains { $0.port == port })
        precondition(ListeningPorts.read([-1, 0, 1]).isEmpty)
        print("PASS listening ports: loopback listener found, closed listener gone")
    }

    /// Synthetic agent trees: inheritance, nesting, orphans, exact totals, session end.
    static func checkAttribution() {
        let claude = Tag(service: "Claude", session: UUID())
        let codex = Tag(service: "Codex", session: UUID())
        let ids = (0..<9).map { Identity(pid: Int32(500 + $0), birth: UInt64(10 + $0)) }
        // 0 claude root → 1 shell → 2 caffeinate → 3 node; 4 orphan (launchd) with inherited ID;
        // 5 codex started inside the claude session → 6 its tool; 7 unrelated; 8 orphan without ID.
        let parents: [Int32] = [77, 500, 501, 502, 1, 501, 505, 1, 1]
        var processes: [Int32: (Identity, Metadata)] = [:]
        for (i, id) in ids.enumerated() { processes[id.pid] = (id, meta(parents[i])) }
        let memory: [UInt64] = [100, 10, 1, 40, 7, 30, 5, 1000, 3]
        let graph = Attribution(direct: [ids[3]: [claude], ids[4]: [claude], ids[6]: [claude, codex]],
                                registry: [ids[0]: [claude], ids[5]: [codex]], processes: processes, titles: [:])
        let origins = ids.map { graph.resolve($0).0?.session }
        precondition(origins[0...4].allSatisfy { $0 == claude.session })
        precondition(origins[5] == codex.session && origins[6] == codex.session)
        precondition(origins[7] == nil && origins[8] == nil && ids.allSatisfy { !graph.resolve($0).1 })
        // Same nesting when the inner agent has no launch record, only the outer ID inherited.
        let unregistered = Attribution(direct: [ids[5]: [claude], ids[6]: [claude, codex]], registry: [ids[0]: [claude]],
                                       processes: processes, titles: [:])
        precondition(unregistered.resolve(ids[6]).0?.session == codex.session)
        precondition(unregistered.resolve(ids[5]).0?.session == claude.session)
        // Exact per-session sums over distinct processes: every process is counted at most once.
        var totals: [UUID: (count: Int, memory: UInt64)] = [:]
        for (i, session) in origins.enumerated() {
            guard let session else { continue }
            totals[session, default: (0, 0)].count += 1
            totals[session, default: (0, 0)].memory += memory[i]
        }
        precondition(totals[claude.session]! == (5, 158) && totals[codex.session]! == (2, 35))
        precondition(totals.values.reduce(0) { $0 + $1.count } == origins.compactMap { $0 }.count)
        // Session end: the root exits and its shell is reparented without an ID of its own.
        var ended = processes
        ended[ids[0].pid] = nil
        ended[ids[1].pid] = (ids[1], meta(1))
        let after = Attribution(direct: graph.direct, registry: graph.registry, processes: ended, titles: [:])
        precondition(after.resolve(ids[1]).0 == nil && after.resolve(ids[2]).0 == nil)
        precondition(after.resolve(ids[3]).0?.session == claude.session) // its own inherited ID survives
        // A recycled PID never inherits the old root's session.
        ended[ids[0].pid] = (Identity(pid: ids[0].pid, birth: 99), meta(1))
        precondition(Attribution(direct: [:], registry: graph.registry, processes: ended, titles: [:])
            .resolve(Identity(pid: ids[0].pid, birth: 99)).0 == nil)
        print("PASS session inheritance, nested agents, orphans, exact totals, session end")
    }

    /// Launch records are matched by PID and UTC start time, not by process name.
    static func checkLaunchRecords() throws {
        guard let own = Reading.read(getpid()), let info = Metadata.read(getpid()) else { throw CocoaError(.fileReadUnknown) }
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("scope-\(UUID().uuidString)")
        let folder = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        var start = time_t(info.started)
        var parts = tm()
        var text = [CChar](repeating: 0, count: 32)
        gmtime_r(&start, &parts)
        asctime_r(&parts, &text)
        let utc = String(decoding: text.prefix { $0 > 0 && $0 != 10 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        precondition(SessionIndex.started(info.started, matches: utc))
        precondition(!SessionIndex.started(info.started + 3600, matches: utc))
        let session = UUID()
        func write(_ pid: Int32, _ procStart: String) throws {
            let json = #"{"pid":\#(pid),"sessionId":"\#(session.uuidString)","procStart":"\#(procStart)","name":"Fix tree","cwd":"/tmp/Example","status":"busy","statusUpdatedAt":1796806238634,"startedAt":1796804615443,"version":"2.1.332","kind":"bg"}"#
            try Data(json.utf8).write(to: folder.appendingPathComponent("\(pid).json"))
        }
        var index = SessionIndex(home: home)
        precondition(index.claudeRecordsChanged())
        precondition(!index.claudeRecordsChanged())
        try write(getpid(), utc)
        try write(getppid(), "Thu Jan  1 00:00:00 1970") // live PID, wrong start: recycled
        try write(99999, utc)                             // not running
        let processes: [Int32: (Identity, Metadata)] = [getpid(): (own.id, info),
                                                        getppid(): (Identity(pid: getppid(), birth: 1),
                                                                    Metadata(parent: 1, name: "2.1.347", started: 86400,
                                                                             uid: getuid(), zombie: false))]
        index.refresh(processes)
        precondition(index.roots == [own.id: [Tag(service: "Claude", session: session)]])
        precondition(index.titles.first?.value == "Fix tree" && index.directories.first?.value == "/tmp/Example")
        // A Claude-only refresh rebuilds the same Claude state.
        let (roots, titles, records) = (index.roots, index.titles, index.details)
        index.refresh(processes, codex: false)
        precondition(index.roots == roots && index.titles == titles && index.details == records)
        let details = index.details.first?.value
        precondition(details?.busy == true && details?.background == true && details?.version == "2.1.332")
        precondition(details?.started == Date(timeIntervalSince1970: 1796804615.443))
        precondition(details?.transcript == home.path + "/.claude/projects/-tmp-Example/\(session.uuidString.lowercased()).jsonl")
        precondition(SessionIndex.claudeTranscript(home: home, cwd: "/Users/a.b/My Repo_x", session: session)
            .hasSuffix("/.claude/projects/-Users-a-b-My-Repo-x/\(session.uuidString.lowercased()).jsonl"))
        precondition(SessionIndex.date(milliseconds: 12) == nil && SessionIndex.short("a\nb") == "ab")
        // An in-place status rewrite leaves the folder time alone but still counts.
        _ = index.claudeRecordsChanged()
        precondition(!index.claudeRecordsChanged())
        let record = folder.appendingPathComponent("\(getpid()).json").path
        var times = [timeval(tv_sec: time(nil) + 30, tv_usec: 0), timeval(tv_sec: time(nil) + 30, tv_usec: 0)]
        precondition(utimes(record, &times) == 0 && index.claudeRecordsChanged() && !index.claudeRecordsChanged())
        print("PASS launch records by PID + UTC start, recycled and missing PIDs, change signal")
    }

    /// Tree view model: roots, nesting, orphans, cycles, totals, filters and sibling order.
    static func checkForest() {
        let claude = Origin(service: "Claude", session: UUID(), title: "", evidence: "")
        let nested = Origin(service: "Codex", session: UUID(), title: "", evidence: "")
        func row(_ pid: Int32, _ parent: Int32, _ memory: UInt64, cpu: Double? = 1, birth: UInt64? = nil,
                 origin: Origin? = nil, name: String? = nil) -> Sample {
            Sample(id: Identity(pid: pid, birth: birth ?? UInt64(pid)), parent: parent, name: name ?? "p\(pid)",
                   started: Date(), cpu: cpu, memory: memory, growth: nil, diskRate: nil, lastBusy: nil,
                   origin: origin, conflict: false, browser: false)
        }
        var rows = [
            row(10, 1, 10, origin: claude),           // root A
            row(11, 10, 20, origin: claude),          // B: subtree 50
            row(12, 11, 30, cpu: nil, origin: nested), // C: nested session, no CPU yet
            row(13, 10, 40, origin: claude),          // B2: bigger alone, smaller subtree
            row(20, 1, 200),                          // D: launchd child
            row(30, 999, 5),                          // E: parent not visible
            row(40, 10, 1, birth: 5),                 // F: PID 10 recycled after F started
            row(50, 51, 2, birth: 50), row(51, 50, 2, birth: 50), // malformed cycle
        ]
        let byMemory: (inout [Int], [Sample]) -> Void = { order, source in
            order.sort { source[$0].memory == source[$1].memory ? source[$0].id.pid < source[$1].id.pid
                                                                 : source[$0].memory > source[$1].memory }
        }
        func flatten(_ expanded: Set<Identity> = [], all: Bool = false, names: [Int32: String] = [:],
                     visible: @escaping (Sample) -> Bool = { _ in true }) -> [ForestRow] {
            ProcessForest.flatten(rows, visible: visible, expanded: expanded, expandAll: all, names: names, sort: byMemory)
        }
        let collapsed = flatten()
        precondition(collapsed.map(\.sample.id.pid) == [20, 10, 30, 50, 40] || collapsed.map(\.sample.id.pid) == [20, 10, 30, 51, 40])
        let a = collapsed[1]
        precondition(a.sample.memory == 100 && a.sample.cpu == 3 && a.size == 4 && a.visibleChildren == 2 && !a.expanded)
        precondition(a.sessionRoot && a.depth == 0)
        let open = flatten([rows[0].id])
        precondition(open.map(\.sample.id.pid) == [20, 10, 11, 13, 30, open[5].sample.id.pid, 40])
        precondition(open[2].depth == 1 && open[2].sample.memory == 50 && !open[2].sessionRoot && open[3].sample.memory == 40)
        let deep = flatten([rows[0].id, rows[1].id])
        precondition(deep[3].sample.id.pid == 12 && deep[3].depth == 2 && deep[3].sessionRoot && deep[3].sample.cpu == nil)
        let everything = flatten(all: true)
        precondition(everything.count == rows.count && Set(everything.map(\.sample.id)).count == rows.count)
        precondition(everything.reduce(0) { $0 + ($1.depth == 0 ? $1.sample.memory : 0) } == rows.reduce(0) { $0 + $1.memory })
        // Filters hide rows but never totals; a match skips hidden ancestors.
        let filtered = flatten(all: true) { $0.id.pid == 10 || $0.id.pid == 12 }
        precondition(filtered.map(\.sample.id.pid) == [10, 12] && filtered[0].sample.memory == 100 && filtered[1].depth == 1)
        precondition(flatten { $0.id.pid == 12 }.map(\.depth) == [0])
        precondition(flatten(names: [10: "Example App"])[1].sample.name == "Example App")
        // Expansion survives refreshes by identity, not PID.
        rows[1] = row(11, 10, 25, origin: claude)
        precondition(flatten([rows[0].id, rows[1].id]).count == deep.count)
        rows[1] = row(11, 10, 25, birth: 12, origin: claude)
        rows[2] = row(12, 11, 30, birth: 13)
        precondition(flatten([rows[0].id, Identity(pid: 11, birth: 11)]).count == open.count)
        // Cost at scale: 6000 processes in nested trees.
        rows = (0..<6000).map { (i: Int) -> Sample in
            let parent: Int32 = i % 50 == 0 ? 1 : Int32(1000 + i / 3)
            return row(Int32(1000 + i), parent, UInt64(i))
        }
        var ids = Set(rows.prefix(600).map(\.id))
        var start = clock()
        for _ in 0..<20 { _ = flatten() }
        let collapsedMS = 1000 * Double(clock() - start) / Double(CLOCKS_PER_SEC) / 20
        start = clock()
        for _ in 0..<20 { _ = flatten(ids) }
        let expandedMS = 1000 * Double(clock() - start) / Double(CLOCKS_PER_SEC) / 20
        ids.removeAll()
        print("Tree CPU ms per 6000-process refresh: collapsed \(collapsedMS), 600 expanded \(expandedMS)")
        precondition(collapsedMS < 50 && expandedMS < 50)
        print("PASS tree roots, nesting, orphans, cycles, subtree totals, sibling order, filters, expansion identity")
    }

    /// A helper whose launcher exited is reparented to launchd and keeps its session.
    static func checkOrphan(_ tag: Tag) async throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "\"$0\" --fixture >/dev/null 2>&1 & echo $!", CommandLine.arguments[0]]
        shell.environment = ["CODEX_THREAD_ID": tag.session.uuidString]
        let pipe = Pipe()
        shell.standardOutput = pipe
        try shell.run()
        shell.waitUntilExit()
        guard let pid = Int32(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) else { throw CocoaError(.fileReadUnknown) }
        defer { kill(pid, SIGTERM) }
        let collector = Collector()
        for _ in 0..<20 {
            let snapshot = await collector.snapshot()
            if let row = snapshot.rows.first(where: { $0.id.pid == pid }), row.parent == 1 {
                precondition(row.origin?.session == tag.session && row.detached)
                print("PASS orphan reparented to launchd keeps its session")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("FAIL orphan fixture not observed")
        exit(1)
    }

    static func checkCounters() throws {
        guard let a = Reading.read(getpid()) else { throw CocoaError(.fileReadUnknown) }
        let t0 = mach_absolute_time()
        let start = clock()
        let count = 8 * 1024 * 1024
        let storage = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16384)
        defer { storage.deallocate() }
        var rounds = 0
        repeat {
            memset(storage, Int32(rounds & 255), count)
            rounds += 1
            // Keep the CPU probe short and avoid sustained memory traffic.
            while clock() - start < CLOCKS_PER_SEC / 20 { _ = mach_absolute_time() }
        } while rounds < 2
        guard let b = Reading.read(getpid()) else { throw CocoaError(.fileReadUnknown) }
        let end = clock()
        let ticks = mach_absolute_time() - t0
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        let seconds = Double(ticks) * Double(scale.numer) / Double(scale.denom) / 1e9
        let reference = 100 * Double(end - start) / Double(CLOCKS_PER_SEC) / seconds
        let measured = b.percent(previous: a, ticks: ticks) ?? -1
        let increase = Int64(b.memory) - Int64(a.memory)
        print("CPU vs clock() \(measured) vs \(reference), footprint growth for 8 MiB \(increase)")
        precondition(abs(measured - reference) < 5 && increase >= 6 * 1024 * 1024)
    }
}
