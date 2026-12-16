import SwiftUI
#if !SCOPE_UI_CHECK
import LiquidScopeCore
#endif

struct Inspector: View {
    @ObservedObject var model: InspectorModel
    @StateObject private var storage: StorageModel

    init(model: InspectorModel, storage: StorageModel? = nil) {
        self.model = model
        _storage = StateObject(wrappedValue: storage ?? StorageModel())
    }

    var body: some View {
        NavigationSplitView {
            navigation
                .navigationSplitViewColumnWidth(min: 185, ideal: 212, max: 300)
        } detail: {
            if model.filter == .storage {
                StorageView(model: storage)
            } else {
                processes
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 940, minHeight: 510)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            storage.cancel()
        }
    }

    private var processes: some View {
        VStack(spacing: 0) {
            header
            if model.showActivity { activityStrip }
            if model.snapshot?.rows.isEmpty == true {
                Label("Process inventory unavailable. Try Activity Monitor.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(.bottom, 8)
            } else if model.filter == .detached {
                Label("No visible parent beyond launchd. These workers may still be in use.", systemImage: "info.circle")
                    .foregroundStyle(.secondary).font(.callout).padding(.bottom, 8)
            }
            Divider()
            if case .session(let id) = model.filter {
                Picker("Session view", selection: $model.sessionTab) {
                    Text("Overview").tag(SessionTab.overview)
                    Text("Processes · \(model.session(id)?.count ?? 0)").tag(SessionTab.processes)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                Divider()
            }
            if case .session(let id) = model.filter, model.sessionTab == .overview {
                SessionOverview(model: model, id: id).id(id)
            } else {
                processList
            }
            Divider()
            footer
        }
        .navigationTitle(title)
        .toolbar { toolbar }
        .searchable(text: $model.query, placement: .toolbar, prompt: "Process, PID, project or session")
    }

    @ViewBuilder private var processList: some View {
            ProcessTable(model: model)
            if let selected = model.selected {
                Divider()
                if model.filter == .apps {
                    HStack {
                        Text("\(selected.name) · Includes helpers with a known parent").lineLimit(1)
                        Spacer()
                        Button("Show Processes") {
                            model.showProcesses(for: selected.id)
                        }
                    }.padding(12)
                } else {
                    details(selected)
                }
            }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("View", selection: $model.treeMode) {
                    Label("List", systemImage: "list.bullet").tag(false)
                    Label("Tree", systemImage: "list.bullet.indent").tag(true)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .disabled(model.filter == .apps)
                .help(model.filter == .apps ? "Apps already group their helper processes"
                      : "Show processes as a list or as trees with totals (⌘1, ⌘2)")
                Toggle(isOn: $model.showActivity) {
                    Label("Resource details", systemImage: "chart.bar.xaxis")
                }.toggleStyle(.button)
                 .help("Show core usage, network traffic and estimated process power")
                Button(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play.fill" : "pause.fill") {
                    model.paused.toggle()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .help(model.paused ? "Resume live samples" : "Pause live samples")
                if let session = model.focusedSession, let target = model.terminal(for: session) {
                    Button(target.title, systemImage: "apple.terminal") {
                        model.revealTerminal(for: session)
                    }
                    .keyboardShortcut("j", modifiers: .command)
                    .help(target.help)
                }
                Button("Activity Monitor", systemImage: "waveform.path.ecg") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                }.help("Open Activity Monitor for all users and system processes")
            }
    }

    private var title: String {
        switch model.filter {
        case .all: "My Processes"
        case .apps: "Apps"
        case .app(let id): model.tree.sample(id)?.name ?? "App exited"
        case .browsers: "Browsers"
        case .detached: "Detached"
        case .storage: "Storage"
        case .session(let id): model.sessions.first { $0.id == id }?.name ?? "Agent Session"
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            stat("Mac CPU", percent(model.snapshot?.hostCPU), "cpu", .blue)
            if model.cpuHistory.count > 1 {
                Sparkline(samples: model.cpuHistory)
                    .frame(minWidth: 36, idealWidth: 90, maxWidth: 130, minHeight: 32, maxHeight: 32)
                    .accessibilityHidden(true)
            }
            Divider().frame(height: 36)
            let pressure = model.snapshot?.pressure ?? "Unknown"
            stat("Memory pressure", pressure, "memorychip",
                 pressure == "Normal" ? .green : pressure == "Critical" ? .red : pressure == "Warning" ? .orange : .secondary)
            Spacer(minLength: 0)
            stat("Swap used", model.snapshot?.swap.map(bytes) ?? "—", "arrow.left.arrow.right", .purple)
                .help("Change since previous reading: \(delta(model.snapshot?.swapChange))")
            Spacer(minLength: 0)
            Button { model.filter = .storage } label: {
                HStack {
                    stat("Storage free", storage.volume.map { capacityText($0.free) } ?? "—", "internaldrive", .teal)
                    Image(systemName: "chevron.right").font(.caption.bold()).frame(width: 26, height: 26)
                        .glassEffect(.regular.interactive())
                }.padding(.horizontal, 12).padding(.vertical, 7)
            }.buttonStyle(.plain).help("View disk space and developer folders")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .task { await storage.refresh() }
        .onChange(of: model.snapshot?.date) { _, sample in
            guard let sample, let updated = storage.updated, sample.timeIntervalSince(updated) >= 60 else { return }
            Task { await storage.refresh(periodic: true) }
        }
    }

    private var activityStrip: some View {
        let cores = model.snapshot?.cores ?? []
        let rates = model.snapshot?.traffic
        let selected = model.selected
        let peak = model.rows.lazy.filter { $0.watts != nil }.max { ($0.watts ?? 0) < ($1.watts ?? 0) }
        let power = selected ?? peak
        return HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("CPU cores").foregroundStyle(.secondary)
                if cores.isEmpty {
                    Text("—")
                } else {
                    HStack(spacing: 2) {
                        ForEach(cores.indices, id: \.self) { i in
                            let value = cores[i]
                            let tint: Color = (value ?? 0) > 85 ? .orange : .blue
                            RoundedRectangle(cornerRadius: 3)
                                .fill(value == nil ? Color.secondary.opacity(0.2) : tint.opacity(0.15 + (value ?? 0) * 0.0085))
                                .frame(height: 16)
                                .help("Core \(i + 1) · \(percent(value))")
                                .accessibilityLabel("Core \(i + 1), \(percent(value))")
                        }
                    }
                }
            }.frame(minWidth: 100, maxWidth: 230, alignment: .leading)
            Divider().frame(height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text("Network · This Mac").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Label(rate(rates?.down), systemImage: "arrow.down").foregroundStyle(.teal)
                    Label(rate(rates?.up), systemImage: "arrow.up").foregroundStyle(.indigo)
                }.fixedSize()
            }.help("Bytes per second on en interfaces, excluding loopback and VPN tunnels")
            Divider().frame(height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(selected == nil ? "Highest estimated power" : "Selected · estimated power")
                    .foregroundStyle(.secondary)
                HStack {
                    Text(power?.name ?? "—").lineLimit(1)
                    Text(power?.watts.map { $0 < 0.005 && $0 > 0 ? "<0.01 W" : String(format: "%.2f W", $0) } ?? "—")
                        .fixedSize().foregroundStyle(.primary).bold()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
             .help("Energy reported for readable processes over the sample interval. App totals can be partial. This excludes unreported device power.")
        }.font(.callout).monospacedDigit()
         .padding(.horizontal, 18).padding(.bottom, 12)
    }

    private func rate(_ value: Double?) -> String {
        guard let value else { return "—" }
        return bytes(UInt64(min(value, 1e16))) + "/s"
    }

    private func delta(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return (value < 0 ? "−" : value == 0 ? "" : "+") + bytes(value.magnitude)
    }

    private func stat(_ title: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).foregroundStyle(.secondary)
            }.font(.callout)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
        }.fixedSize()
    }

    private var navigation: some View {
        List(selection: $model.filter) {
            Section("On This Mac") {
                Label("Apps", systemImage: "square.grid.2x2").tag(Filter.apps)
                if case .app(let id) = model.filter {
                    Label(title, systemImage: "arrow.turn.down.right").tag(Filter.app(id))
                }
                Label("My Processes", systemImage: "list.bullet.rectangle").tag(Filter.all)
                Label("Browsers", systemImage: "globe").tag(Filter.browsers)
                Label("Detached", systemImage: "link.badge.plus").tag(Filter.detached)
                    .badge(model.detached.count)
                Label("Storage", systemImage: "internaldrive").tag(Filter.storage)
            }
            Section {
                if model.sessions.isEmpty { Text("No sessions identified").foregroundStyle(.secondary) }
                ForEach(model.sessions) { session in
                    let terminal = model.terminal(for: session.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Circle().fill(session.working ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 6, height: 6)
                                .help(session.working ? "Working" : "Idle")
                                .accessibilityLabel(session.working ? "Working" : "Idle")
                            Text(session.name == session.label ? "\(session.count) processes" : session.name).lineLimit(1)
                            Spacer(minLength: 0)
                            if let terminal {
                                Button {
                                    model.revealTerminal(for: session.id)
                                } label: {
                                    Image(systemName: "apple.terminal").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(terminal.help)
                                .accessibilityLabel(terminal.title)
                            }
                        }
                        HStack {
                            Text(session.label).lineLimit(1)
                            Spacer()
                            Text(sessionMetric(session)).monospacedDigit()
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .help("\(session.hint)\n\(session.count) processes"
                          + (terminal.map { "\nDouble-click to show its \($0.name) tab" } ?? ""))
                    .tag(Filter.session(session.id))
                }
            } header: {
                HStack {
                    Text("Agent Sessions")
                    Spacer()
                    Menu {
                        Picker("Sort Sessions By", selection: $model.sessionOrder) {
                            ForEach(SessionOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.inline)
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
                    .help("Sort sessions by \(model.sessionOrder == .name ? "name" : model.sessionOrder.rawValue). Click to change.")
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: Filter.self) { items in
            if items.count == 1, case .session(let id) = items.first {
                if let target = model.terminal(for: id) {
                    Button(target.title) { model.revealTerminal(for: id) }
                }
                if let folder = model.session(id)?.origin?.directory {
                    Button("Reveal Folder in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)])
                    }
                }
                Button("Copy Session ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(id.uuidString.lowercased(), forType: .string)
                }
                Divider()
                Picker("Sort Sessions By", selection: $model.sessionOrder) {
                    ForEach(SessionOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
        } primaryAction: { items in
            if items.count == 1, case .session(let id) = items.first { model.revealTerminal(for: id) }
        }
    }

    /// The sorted metric, or the process table's metric in name order.
    private func sessionMetric(_ session: Session) -> String {
        switch model.sessionOrder {
        case .cpu: return percent(session.smoothedCPU)
        case .memory: return bytes(session.memory)
        case .name: return model.metric == .cpu ? percent(macCPU(session.cpu)) : bytes(session.memory)
        }
    }

    private func details(_ row: Sample) -> some View {
        let tree = model.tree.descendants(of: row.id)
        let parent = model.tree.parent(of: row)
        let values = tree.compactMap(\.cpu)
        let totalCPU = values.count == tree.count ? percent(macCPU(values.reduce(0, +))) : "Sampling"
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(row.name).font(.headline).lineLimit(1).help(row.name)
                Text("PID \(String(row.id.pid))").foregroundStyle(.secondary)
                Spacer()
                if tree.count > 1 {
                    Button("Stop tree…") { model.request(tree, force: false) }
                }
                Button("Stop process…") { model.request([row], force: false) }
                Menu("More") {
                    if let origin = row.origin {
                        Button("Show session") {
                            model.query = ""
                            model.filter = .session(origin.session)
                        }
                        Button("Copy session ID") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(origin.session.uuidString.lowercased(), forType: .string)
                        }
                    }
                    Button("Force quit process…", role: .destructive) { model.request([row], force: true) }
                    if tree.count > 1 {
                        Button("Force quit tree…", role: .destructive) { model.request(tree, force: true) }
                    }
                }.fixedSize()
            }
            if tree.count > 1 {
                HStack(spacing: 12) {
                    Label("Tree · \(tree.count) processes", systemImage: "point.3.connected.trianglepath.dotted")
                    Text("CPU \(totalCPU)")
                    Text("Footprint \(bytes(tree.reduce(0) { $0 + $1.memory }))")
                }.font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(Color.accentColor)
                    .help("Includes all readable descendants, even outside the current filter. Shared resources may remain in use.")
            }
            HStack {
                Text("Parent")
                Button("\(parent?.name ?? (row.parent == 1 ? "launchd" : "Unavailable")) · \(String(row.parent))") {
                    model.filter = .all
                    model.query = ""
                    model.selection = parent?.id
                }.buttonStyle(.link).disabled(parent == nil)
                Spacer()
                Text("Started \(row.started.formatted(date: .abbreviated, time: .standard))")
            }
            if let origin = row.origin {
                HStack {
                    Button(origin.label) {
                        model.query = ""
                        model.filter = .session(origin.session)
                    }.buttonStyle(.link)
                    if origin.displayName != origin.label {
                        Text(origin.displayName).lineLimit(1).help(origin.hint)
                    }
                    Spacer()
                    Text(origin.evidence).foregroundStyle(.secondary)
                    if let target = model.terminal(for: origin.session) {
                        Button(target.title, systemImage: "apple.terminal") {
                            model.revealTerminal(for: origin.session)
                        }.help(target.help)
                    }
                }
                if let directory = origin.directory {
                    HStack {
                        Label("Session folder", systemImage: "folder").foregroundStyle(.secondary)
                        Text(directory).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(directory)
                    }
                }
            } else {
                Text(row.conflict ? "Session IDs disagree. Ownership is unresolved." : "No verified session link.")
            }
            HStack {
                Text("Footprint change \(delta(row.growth))")
                Spacer()
                Text("Disk \(row.diskRate.map { bytes(UInt64($0)) + "/s" } ?? "—")")
                Spacer()
                Text("Last activity \(row.lastBusy?.formatted(date: .omitted, time: .standard) ?? "not observed")")
            }.foregroundStyle(.secondary).monospacedDigit()
                .help("Activity means at least 1% of one CPU core or disk traffic between samples. Quiet processes may still be needed.")
        }.padding(15)
    }

    private var footer: some View {
        HStack {
            if !model.message.isEmpty {
                Text(model.message)
                Button("Dismiss") { model.message = "" }.buttonStyle(.link)
            } else {
                Text("\(model.rows.count) shown · \(model.snapshot?.rows.count ?? 0) of \(model.snapshot?.total ?? 0) user processes readable")
                Spacer()
                Text("CPU = whole Mac · GPU time is estimated · — unavailable")
            }
            Spacer()
            Text(model.paused ? "Paused" : model.snapshot?.date.formatted(date: .omitted, time: .standard) ?? "")
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
    }
}
