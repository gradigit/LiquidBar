import SwiftUI
#if !SCOPE_UI_CHECK
import LiquidScopeCore
#endif

/// Git state of a session's folder, read with optional locks off and the
/// repository's file-system monitor hook disabled.
struct GitState: Equatable, Sendable {
    var branch: String?
    var upstream: String?
    var ahead = 0
    var behind = 0
    var changed = 0
    var untracked = 0
    var conflicts = 0
    var subject: String?
    var committed: Date?

    static func parse(status: String) -> GitState {
        var state = GitState()
        for line in status.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("# branch.head ") {
                let head = line.dropFirst(14)
                state.branch = head == "(detached)" ? "Detached HEAD" : String(head)
            } else if line.hasPrefix("# branch.upstream ") {
                state.upstream = String(line.dropFirst(18))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst(12).split(separator: " ")
                if parts.count == 2 {
                    state.ahead = Int(parts[0].dropFirst()) ?? 0
                    state.behind = Int(parts[1].dropFirst()) ?? 0
                }
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
                state.changed += 1
            } else if line.hasPrefix("u ") {
                state.conflicts += 1
            } else if line.hasPrefix("? ") {
                state.untracked += 1
            }
        }
        return state
    }

    /// A Git that will not ask to install the developer tools.
    private static let executable: String? = {
        let fm = FileManager.default
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where fm.isExecutableFile(atPath: path) { return path }
        let tools = ["/Library/Developer/CommandLineTools/usr/bin/git",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
        return tools.contains(where: fm.isExecutableFile) ? "/usr/bin/git" : nil
    }()

    static func read(_ folder: String) async -> GitState? {
        guard let git = executable else { return nil }
        return await Task.detached(priority: .utility) {
            guard let status = run(git, folder, ["status", "--porcelain=v2", "--branch"]) else { return nil }
            var state = parse(status: status)
            if let log = run(git, folder, ["log", "-1", "--format=%ct%x09%s"]) {
                let parts = log.split(separator: "\t", maxSplits: 1)
                if let first = parts.first, let seconds = TimeInterval(first) {
                    state.committed = Date(timeIntervalSince1970: seconds)
                }
                if parts.count == 2 {
                    state.subject = String(parts[1].trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
                }
            }
            return state
        }.value
    }

    private static func run(_ git: String, _ folder: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", folder] + arguments
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.qualityOfService = .utility
        do { try process.run() } catch { return nil }
        // Very large working trees can take a while. Give up after 8 seconds.
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(decoding: data.prefix(4 << 20), as: UTF8.self)
    }
}

/// Live and on-demand details for the open session.
@MainActor
final class SessionDetailModel: ObservableObject {
    @Published private(set) var git: GitState?
    @Published private(set) var gitChecked = false
    @Published private(set) var ports: [ListeningPort] = []
    @Published private(set) var transcriptSize: UInt64?
    let disk = StorageModel()

    func refreshGit(_ folder: String?) async {
        guard let folder else { gitChecked = true; return }
        git = await GitState.read(folder)
        gitChecked = true
    }

    func refreshLive(pids: [Int32], transcript: String?) async {
        let result = await Task.detached(priority: .utility) { () -> ([ListeningPort], UInt64?) in
            let size = transcript.flatMap { path -> UInt64? in
                var info = stat()
                guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
                return UInt64(info.st_size)
            }
            return (ListeningPorts.read(pids), size)
        }.value
        if ports != result.0 { ports = result.0 }
        if transcriptSize != result.1 { transcriptSize = result.1 }
    }

    /// Folders worth measuring in a session's working directory.
    func scanDisk(folder: String?, transcript: String?) {
        var locations = [FolderUsage]()
        if let folder {
            let base = URL(fileURLWithPath: folder, isDirectory: true)
            locations.append(FolderUsage(title: "Whole folder", icon: "folder", url: base))
            for (name, icon) in [(".git", "arrow.triangle.branch"), ("node_modules", "shippingbox"), (".build", "hammer"),
                                 ("build", "hammer"), ("target", "gearshape.2"), ("dist", "archivebox"),
                                 (".venv", "shippingbox"), ("venv", "shippingbox"), (".next", "globe"),
                                 ("Pods", "shippingbox"), ("DerivedData", "hammer"), (".swiftpm", "hammer")] {
                locations.append(FolderUsage(title: name, icon: icon, url: base.appendingPathComponent(name)))
            }
        }
        if let transcript {
            let parent = URL(fileURLWithPath: transcript).deletingLastPathComponent()
            if parent.path.contains("/.claude/projects/") {
                locations.append(FolderUsage(title: "Claude transcripts for this folder", icon: "terminal", url: parent))
            }
        }
        disk.scan(locations)
    }
}

struct SessionOverview: View {
    @ObservedObject var model: InspectorModel
    let id: UUID
    @StateObject private var detail = SessionDetailModel()

    var body: some View {
        if let session = model.session(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary(session)
                    stats(session)
                    project(session)
                    if !detail.ports.isEmpty { ports }
                    processes(session)
                    disk(session)
                }
                .padding(18)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            .task(id: id) {
                await detail.refreshGit(session.origin?.directory)
            }
            .task(id: id) {
                while !Task.isCancelled {
                    if model.paused {
                        try? await Task.sleep(for: .seconds(1))
                        continue
                    }
                    let pids = model.snapshot?.rows.filter { $0.origin?.session == id }.map(\.id.pid) ?? []
                    await detail.refreshLive(pids: pids, transcript: model.session(id)?.info?.transcript)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            .onDisappear { detail.disk.cancel() }
        } else {
            ContentUnavailableView("Session ended", systemImage: "checkmark.circle")
        }
    }

    // MARK: Summary

    private func status(_ session: Session) -> (String, Color, Date?) {
        if let busy = session.info?.busy {
            return busy ? ("Working", .green, session.info?.statusSince) : ("Waiting for you", .orange, session.info?.statusSince)
        }
        return session.working ? ("Active", .green, nil) : ("Quiet", .secondary, session.lastBusy)
    }

    private func summary(_ session: Session) -> some View {
        let (state, tint, since) = status(session)
        let origin = session.origin
        let service = origin?.service == "Claude" ? "Claude Code" : origin?.service ?? "Agent"
        let subtitle = [service, session.info?.version, session.info?.model,
                        session.info?.effort.map { "\($0) effort" }, session.info?.background == true ? "Background" : nil,
                        "Session \(id.uuidString.prefix(8).lowercased())"].compactMap { $0 }.joined(separator: " · ")
        let terminal = model.terminal(for: id)
        return card {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(state).fontWeight(.medium).foregroundStyle(tint == .secondary ? .secondary : tint)
                        if let since {
                            Text("· since \(since.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                        }
                    }.font(.callout)
                    Text(origin?.title.isEmpty == false ? origin!.title : session.name)
                        .font(.title2.weight(.semibold)).lineLimit(2).textSelection(.enabled)
                    Text(subtitle).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if let terminal {
                    Button(terminal.title, systemImage: "apple.terminal") { model.revealTerminal(for: id) }
                        .buttonStyle(.glassProminent).help(terminal.help)
                }
                Menu {
                    if let folder = origin?.directory {
                        Button("Reveal Folder in Finder") { reveal(folder) }
                        Button("Copy Folder Path") { copy(folder) }
                    }
                    if let transcript = session.info?.transcript, detail.transcriptSize != nil {
                        Button("Reveal Transcript in Finder") { reveal(transcript) }
                    }
                    Button("Copy Session ID") { copy(id.uuidString.lowercased()) }
                    Divider()
                    Button("Show Processes") { model.sessionTab = .processes }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }.menuStyle(.button).buttonStyle(.glass).fixedSize()
            }
        }
    }

    // MARK: Stats

    private func stats(_ session: Session) -> some View {
        let history = model.sessionHistory[id] ?? []
        let ceiling = max(5, (history.max() ?? 0) * 1.25)
        let peak = model.sessionPeak[id] ?? session.memory
        let extra: (String, String, String)? = {
            if let tokens = session.info?.tokens {
                return ("Tokens used", tokens.formatted(.number.notation(.compactName)), "From Codex's thread record")
            }
            if let size = detail.transcriptSize { return ("Transcript", capacityText(size), "This session's conversation file") }
            return nil
        }()
        let active = session.lastBusy.map { "Active \(relative(since: $0)) ago" } ?? "No activity observed"
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            tile("CPU · whole Mac", percent(macCPU(session.cpu)), "cpu", .blue,
                 note: history.isEmpty ? "Sampling" : "Recent samples, scaled to \(percent(ceiling))") {
                Sparkline(samples: history, ceiling: ceiling).frame(height: 26).accessibilityHidden(true)
            }
            tile("Memory", bytes(session.memory), "memorychip", .purple,
                 note: "Peak \(bytes(peak)) · \(ramShare(session.memory)) of RAM")
            tile("Processes", "\(session.count)", "list.bullet.indent", .teal,
                 note: [session.browsers > 0 ? "\(session.browsers) browser\(session.browsers == 1 ? "" : "s")" : nil,
                        session.detached > 0 ? "\(session.detached) detached" : nil].compactMap { $0 }.joined(separator: " · ")
                    .nonEmpty ?? "All attached to the session")
            // The oldest live process, since a resumed Codex thread can be days old.
            if let started = session.started ?? session.info?.started {
                tile("Running", relative(since: started), "clock", .orange,
                     note: "Since \(started.formatted(date: .abbreviated, time: .shortened))\n\(active)")
                    .help("Activity means at least 1% of a core or disk traffic")
            }
            if let extra { tile(extra.0, extra.1, "text.bubble", .indigo, note: extra.2) }
        }
    }

    private func relative(since date: Date) -> String {
        let seconds = max(0, Date().timeIntervalSince(date))
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds < 60 ? [.second] : seconds < 86400 ? [.hour, .minute] : [.day, .hour]
        return formatter.string(from: seconds) ?? "—"
    }

    private func tile(_ title: String, _ value: String, _ symbol: String, _ tint: Color, note: String,
                      @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).foregroundStyle(.secondary).font(.callout)
                .symbolRenderingMode(.hierarchical).tint(tint)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1)
            accessory()
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Project

    private func project(_ session: Session) -> some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Project").font(.headline)
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await detail.refreshGit(session.origin?.directory) }
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Read the Git status again")
                }
                if let folder = session.origin?.directory {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text((folder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(folder)
                        Spacer()
                        Button("Reveal in Finder", systemImage: "magnifyingglass") { reveal(folder) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Reveal the session folder in Finder")
                    }
                } else {
                    Text("The agent did not record a working folder.").foregroundStyle(.secondary)
                }
                if let git = detail.git {
                    HStack(spacing: 14) {
                        Label(git.branch ?? "No branch", systemImage: "arrow.triangle.branch").fontWeight(.medium)
                        if git.upstream != nil {
                            if git.ahead == 0 && git.behind == 0 {
                                Text("Up to date with \(git.upstream!)").foregroundStyle(.secondary)
                            } else {
                                Label("\(git.ahead)", systemImage: "arrow.up").help("Commits not pushed")
                                Label("\(git.behind)", systemImage: "arrow.down").help("Commits not pulled")
                            }
                        } else {
                            Text("No upstream").foregroundStyle(.secondary)
                        }
                        Spacer()
                        if git.changed + git.untracked + git.conflicts == 0 {
                            Label("Clean", systemImage: "checkmark.circle").foregroundStyle(.green)
                        } else {
                            Text([git.conflicts > 0 ? "\(git.conflicts) conflicted" : nil,
                                  git.changed > 0 ? "\(git.changed) changed" : nil,
                                  git.untracked > 0 ? "\(git.untracked) untracked" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(git.conflicts > 0 ? .red : .orange)
                        }
                    }.monospacedDigit()
                    if let subject = git.subject {
                        HStack {
                            Image(systemName: "smallcircle.filled.circle").foregroundStyle(.secondary)
                            Text(subject).lineLimit(1).truncationMode(.tail)
                            Spacer()
                            if let date = git.committed {
                                Text(relative(since: date) + " ago").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }.font(.callout).help("Last commit")
                    }
                } else if detail.gitChecked, session.origin?.directory != nil {
                    Text(session.info?.branch.map { "Not readable now · Codex recorded branch \($0)" } ?? "Not a Git repository")
                        .foregroundStyle(.secondary)
                } else if session.origin?.directory != nil {
                    HStack { ProgressView().controlSize(.small); Text("Reading Git status…").foregroundStyle(.secondary) }
                }
            }
        }
    }

    // MARK: Ports

    private var ports: some View {
        // Agents and tools also listen on ephemeral loopback ports for their
        // own messaging. Lead with ports a person would open.
        let main = detail.ports.filter { $0.port < 49152 || !$0.local }
        let ephemeral = detail.ports.filter { $0.port >= 49152 && $0.local }
        return card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Listening Ports").font(.headline)
                ForEach(main, id: \.self, content: port)
                if !ephemeral.isEmpty {
                    DisclosureGroup("\(ephemeral.count) ephemeral loopback \(ephemeral.count == 1 ? "port" : "ports"), usually agent and tool messaging") {
                        ForEach(ephemeral, id: \.self, content: port)
                    }.foregroundStyle(.secondary)
                }
            }
        }
    }

    private func port(_ port: ListeningPort) -> some View {
                    HStack {
                        Image(systemName: port.local ? "lock" : "network").foregroundStyle(port.local ? Color.secondary : Color.orange)
                            .help(port.local ? "Loopback only" : "Reachable from other devices on your network")
                        Button("localhost:\(String(port.port))") {
                            if let url = URL(string: "http://localhost:\(port.port)") { NSWorkspace.shared.open(url) }
                        }.buttonStyle(.link).help("Open http://localhost:\(port.port) in your default browser")
                        Text(port.local ? "Loopback" : "All interfaces").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(processName(port.pid)) · \(String(port.pid))").foregroundStyle(.secondary).lineLimit(1)
                    }.monospacedDigit()
    }

    private func processName(_ pid: Int32) -> String {
        model.snapshot?.rows.first { $0.id.pid == pid }?.name ?? "PID"
    }

    // MARK: Processes

    private func processes(_ session: Session) -> some View {
        let members = model.snapshot?.rows.filter { $0.origin?.session == id } ?? []
        let heaviest = members.sorted {
            model.metric == .memory ? $0.memory > $1.memory : ($0.cpu ?? 0) == ($1.cpu ?? 0) ? $0.memory > $1.memory : ($0.cpu ?? 0) > ($1.cpu ?? 0)
        }.prefix(5)
        // Parents before children, one detached tree after another, so a
        // stop goes leaves first and no parent can respawn a stopped child.
        let detachedRoots = members.filter { model.detached.contains($0.id) && $0.parent == 1 }
            .sorted { $0.started < $1.started }
        var seen = Set<Identity>()
        let leftovers = detachedRoots.flatMap { model.tree.descendants(of: $0.id) }
            .filter { $0.origin?.session == id && seen.insert($0.id).inserted }
        return card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(model.metric == .memory ? "Largest Processes" : "Busiest Processes").font(.headline)
                    Spacer()
                    Button("All \(members.count) Processes") { model.sessionTab = .processes }.buttonStyle(.link)
                }
                ForEach(Array(heaviest)) { row in
                    Button {
                        model.sessionTab = .processes
                        model.selection = row.id
                    } label: {
                        HStack {
                            Text(row.name).lineLimit(1)
                            Text(String(row.id.pid)).foregroundStyle(.secondary)
                            Spacer()
                            Text(percent(macCPU(row.cpu))).frame(width: 64, alignment: .trailing)
                            Text(bytes(row.memory)).frame(width: 84, alignment: .trailing)
                        }.monospacedDigit().contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show \(row.name) in the process list")
                }
                if !leftovers.isEmpty {
                    Divider()
                    HStack {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        Text("\(leftovers.count) detached \(leftovers.count == 1 ? "process" : "processes") outlived the command that started \(leftovers.count == 1 ? "it" : "them") · \(bytes(leftovers.reduce(0) { $0 + $1.memory }))")
                        Spacer()
                        Button("Stop Detached…") {
                            model.request(leftovers, force: false, title: "\(leftovers.count) detached \(leftovers.count == 1 ? "process" : "processes") from this session")
                        }
                            .help("Review and stop the detached processes from this session")
                    }.font(.callout)
                }
            }
        }
    }

    // MARK: Disk

    private func disk(_ session: Session) -> some View {
        let folder = session.origin?.directory
        let measurable = folder.map { $0.hasPrefix(NSHomeDirectory() + "/") } ?? false
        return card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Disk Usage").font(.headline)
                        Text(detail.disk.scanning == nil && detail.disk.folders.isEmpty
                             ? "Measure the session folder, its Git data, dependency and build folders, and the agent's transcripts. Read-only."
                             : detail.disk.status)
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if detail.disk.scanning != nil {
                        Button("Stop") { detail.disk.cancel() }.buttonStyle(.glass)
                    } else {
                        Button(detail.disk.folders.isEmpty ? "Check Disk Usage" : "Rescan", systemImage: "internaldrive") {
                            detail.scanDisk(folder: measurable ? folder : nil, transcript: session.info?.transcript)
                        }.buttonStyle(.glassProminent)
                        .disabled(!measurable && session.info?.transcript == nil)
                        .help(measurable ? "Estimate allocated space with du" : "Only folders inside your home folder are measured")
                    }
                }
                if let current = detail.disk.scanning {
                    HStack { ProgressView().controlSize(.small); Text(current).foregroundStyle(.secondary) }
                }
                let largest = max(detail.disk.folders.first?.size ?? 0, 1)
                ForEach(detail.disk.folders) { usage in
                    HStack(spacing: 10) {
                        Image(systemName: usage.icon).foregroundStyle(.secondary).frame(width: 20)
                        Text(usage.title).fontWeight(usage.title == "Whole folder" ? .semibold : .regular)
                        Spacer()
                        Capsule().fill(.quaternary).frame(width: 140, height: 6)
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.teal).frame(width: 140 * Double(usage.size ?? 0) / Double(largest))
                            }
                        Text(capacityText(usage.size ?? 0)).monospacedDigit().frame(width: 84, alignment: .trailing)
                        Button("Reveal in Finder", systemImage: "magnifyingglass") { reveal(usage.url.path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                if detail.disk.folders.count > 1 {
                    Text("Subfolders are part of the whole folder. Shared APFS blocks can count more than once.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let size = detail.transcriptSize {
                    HStack(spacing: 10) {
                        Image(systemName: "text.bubble").foregroundStyle(.secondary).frame(width: 20)
                        Text("This session's transcript")
                        Spacer()
                        Text(capacityText(size)).monospacedDigit().frame(width: 84, alignment: .trailing)
                        if let path = session.info?.transcript {
                            Button("Reveal in Finder", systemImage: "magnifyingglass") { reveal(path) }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    // MARK: Helpers

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
