import AppKit
import SwiftUI
#if !SCOPE_UI_CHECK
import LiquidScopeCore

@main
@MainActor
final class LiquidScope: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private let model = InspectorModel()

    static func main() {
        let app = NSApplication.shared
        let delegate = LiquidScope()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let app = NSMenu()
        menu.addItem(withTitle: "LiquidScope", action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: "Quit LiquidScope", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        for (title, action, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let view = NSMenu(title: "View")
        menu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = view
        view.addItem(withTitle: "as List", action: #selector(showList), keyEquivalent: "1").target = self
        view.addItem(withTitle: "as Tree", action: #selector(showTree), keyEquivalent: "2").target = self
        let windows = NSMenu(title: "Window")
        menu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = menu
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1150, height: 730),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        panel.title = "LiquidScope"
        panel.isReleasedWhenClosed = false
        panel.toolbarStyle = .unified
        panel.contentViewController = NSHostingController(rootView: Inspector(model: model))
        panel.setContentSize(NSSize(width: 1150, height: 730))
        panel.contentMinSize = NSSize(width: 940, height: 510)
        panel.center()
        window = panel
        panel.delegate = self
        present()
        model.start(window: panel)
    }

    @objc private func showList() { model.treeMode = false }
    @objc private func showTree() { model.treeMode = true }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        if let window { model.start(window: window) }
    }

    private func present() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last, url.scheme == "liquidscope",
              let host = url.host, ["cpu", "memory", "gpu"].contains(host) else { return }
        model.sort(host == "gpu" ? .gpu : host == "memory" ? .memory : .cpu, .reverse)
        model.filter = .all
        model.query = ""
        model.paused = false
        present()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif

enum Metric: String, CaseIterable {
    case cpu = "CPU", memory = "Memory"
}

enum Filter: Hashable {
    case all, apps, app(Identity), browsers, detached, storage, session(UUID)
}

enum SessionOrder: String, CaseIterable {
    case name = "Name", cpu = "CPU", memory = "Memory"
}

enum SessionTab: String, CaseIterable {
    case overview = "Overview", processes = "Processes"
}

struct Session: Identifiable {
    let id: UUID
    let name: String
    let label: String
    let hint: String
    var count: Int
    var memory: UInt64
    var cpu: Double?
    var origin: Origin? = nil
    var info: SessionInfo? = nil
    /// Start of the session's oldest process still running.
    var started: Date? = nil
    var lastBusy: Date? = nil
    var browsers = 0
    var detached = 0
    /// CPU averaged over recent samples, so a CPU ordering stays readable.
    var smoothedCPU: Double = 0

    /// Claude Code's own status when known, else recent CPU activity.
    var working: Bool { info?.busy ?? ((cpu ?? 0) >= 5) }
}

/// The session's state for people: Claude Code's own status when known, else
/// recent CPU activity. The date is when that state began, when known.
func sessionStatus(_ session: Session) -> (String, Color, Date?) {
    if let busy = session.info?.busy {
        return busy ? ("Working", .green, session.info?.statusSince) : ("Waiting for you", .orange, session.info?.statusSince)
    }
    return session.working ? ("Active", .green, nil) : ("Quiet", .secondary, session.lastBusy)
}

/// A short elapsed time, such as "45s", "2h 10m" or "3d 4h".
func elapsed(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.maximumUnitCount = 2
    formatter.allowedUnits = seconds < 60 ? [.second] : seconds < 86400 ? [.hour, .minute] : [.day, .hour]
    return formatter.string(from: seconds) ?? "—"
}

/// The sidebar tip for an agent session: what the Overview's summary says, from
/// data already in memory, so hovering never reads files or runs Git.
func sessionTip(_ session: Session, terminal: TerminalTarget?, now: Date = Date()) -> String {
    let origin = session.origin
    let title = origin?.title.isEmpty == false ? origin!.title : session.name
    let (state, _, since) = sessionStatus(session)
    var lines = [title]
    lines.append(state + (since.map { " · since \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
    let service = origin?.service == "Claude" ? "Claude Code" : origin?.service ?? "Agent"
    lines.append([service, session.info?.version, session.info?.model,
                  session.info?.effort.map { "\($0) effort" }, session.info?.background == true ? "Background" : nil,
                  "Session \(session.id.uuidString.prefix(8).lowercased())"]
        .compactMap { $0 }.joined(separator: " · "))
    let place = [session.info?.branch.map { "Branch \($0)" },
                 origin?.directory.map { ($0 as NSString).abbreviatingWithTildeInPath }].compactMap { $0 }
    if !place.isEmpty { lines.append(place.joined(separator: " · ")) }
    var usage = ["CPU \(percent(macCPU(session.cpu)))", "RAM \(bytes(session.memory))",
                 "\(session.count) \(session.count == 1 ? "process" : "processes")"]
    if let started = session.started ?? session.info?.started { usage.append("running \(elapsed(since: started, now: now))") }
    lines.append(usage.joined(separator: " · "))
    var extra: [String] = []
    if let tokens = session.info?.tokens { extra.append("\(tokens.formatted(.number.notation(.compactName))) tokens") }
    if session.browsers > 0 { extra.append("\(session.browsers) \(session.browsers == 1 ? "browser" : "browsers")") }
    if session.detached > 0 { extra.append("\(session.detached) detached \(session.detached == 1 ? "process" : "processes")") }
    if !extra.isEmpty { lines.append(extra.joined(separator: " · ")) }
    if let terminal {
        lines.append(terminal.canSelectTab ? "Double-click or ⌘J to show its \(terminal.name) tab"
                                           : "Double-click or ⌘J to bring \(terminal.name) to the front")
    }
    return lines.joined(separator: "\n")
}

func bytes(_ value: UInt64) -> String {
    if value < 1024 { return "\(value) B" }
    if value < 1_048_576 { return String(format: "%.1f KiB", Double(value) / 1024) }
    let mb = Double(value) / 1_048_576
    return mb >= 1024 ? String(format: "%.2f GiB", mb / 1024) : String(format: "%.1f MiB", mb)
}

func percent(_ value: Double?) -> String {
    if let value, value > 0, value < 0.05 { return "<0.1%" }
    return value.map { String(format: "%.1f%%", $0) } ?? "—"
}

private let logicalCPUs = max(1, ProcessInfo.processInfo.activeProcessorCount)
private let physicalRAM = Double(ProcessInfo.processInfo.physicalMemory)

func macCPU(_ corePercent: Double?, cores: Int = logicalCPUs) -> Double? {
    corePercent.map { min(100, max(0, $0 / Double(max(1, cores)))) }
}

func ramShare(_ footprint: UInt64) -> String {
    percent(physicalRAM > 0 ? 100 * Double(footprint) / physicalRAM : nil)
}

@MainActor
final class InspectorModel: ObservableObject {
    private(set) var revision: UInt64 = 0
    private(set) var direction = SortOrder.reverse
    private(set) var column = ProcessColumn.cpu
    private var sessionMetric: Metric = .cpu
    var metric: Metric {
        get { sessionMetric }
        set { sort(newValue == .cpu ? .cpu : .memory, .reverse) }
    }

    func sort(_ key: ProcessColumn, _ order: SortOrder) {
        guard key != column || direction != order else { return }
        column = key
        direction = order
        if key == .cpu { sessionMetric = .cpu }
        if key == .memory { sessionMetric = .memory }
        project()
    }

    @Published var filter: Filter = .all {
        didSet {
            guard filter != oldValue else { return }
            if (filter == .storage || oldValue == .storage), let window { start(window: window) }
            if filter != .storage { project() }
        }
    }
    @Published var query = "" { didSet { if query != oldValue { project() } } }
    @Published var paused = false {
        didSet { if paused != oldValue, let window { start(window: window) } }
    }
    @Published var selection: Identity?
    /// Show parent → child trees with subtree totals instead of a flat list.
    @Published var treeMode = false {
        didSet {
            guard treeMode != oldValue else { return }
            #if !SCOPE_UI_CHECK
            UserDefaults.standard.set(treeMode, forKey: "ProcessTree")
            #endif
            project()
        }
    }
    /// Expanded trees, keyed by process identity so they survive refreshes and PID reuse.
    private(set) var expanded: Set<Identity> = []
    /// Tree mode only: depth and disclosure state, parallel to `rows`.
    private(set) var layout: [ForestRow] = []
    var showsTree: Bool { treeMode && filter != .apps && filter != .storage }
    @Published var showActivity = false
    @Published var message = ""
    @Published private(set) var rows: [Sample] = []
    private(set) var snapshot: Snapshot?
    private(set) var sessions: [Session] = []
    private(set) var tree = ProcessTree([])
    private(set) var appOwners: [Identity: Identity] = [:]
    private(set) var appIcons: [Identity: NSImage] = [:]
    var detached: Set<Identity> { tree.detached }
    private(set) var cpuHistory: [Double] = []
    /// Terminal app per session, keyed to the session's oldest root process.
    var terminalCache: [UUID: (root: Identity, target: TerminalTarget?)] = [:]
    /// Each session's outermost processes, oldest first, from the last sample.
    private(set) var sessionRoots: [UUID: [Identity]] = [:]
    /// Whole-Mac CPU per session over its last 60 samples.
    private(set) var sessionHistory: [UUID: [Double]] = [:]
    private var sessionSmoothed: [UUID: Double] = [:]
    /// Largest combined footprint seen while LiquidScope was sampling.
    private(set) var sessionPeak: [UUID: UInt64] = [:]
    @Published var sessionOrder = SessionOrder.name {
        didSet {
            guard sessionOrder != oldValue else { return }
            #if !SCOPE_UI_CHECK
            UserDefaults.standard.set(sessionOrder.rawValue, forKey: "SessionOrder")
            #endif
            sortSessions()
        }
    }
    @Published var sessionTab = SessionTab.overview

    /// Name order keeps rows still. CPU order uses the smoothed value, so
    /// rows move only when a session stays busier than its neighbor.
    func sortSessions() {
        func byName(_ a: Session, _ b: Session) -> Bool {
            a.name == b.name ? a.id.uuidString < b.id.uuidString : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        switch sessionOrder {
        case .name: sessions.sort(by: byName)
        case .cpu:
            // Whole tenths of a percent, so near-equal sessions keep name order.
            func bucket(_ s: Session) -> Int { Int((s.smoothedCPU * 10).rounded()) }
            sessions.sort { bucket($0) == bucket($1) ? byName($0, $1) : bucket($0) > bucket($1) }
        case .memory:
            // Whole 8 MiB steps, so small footprint changes do not swap rows.
            sessions.sort { $0.memory >> 23 == $1.memory >> 23 ? byName($0, $1) : $0.memory > $1.memory }
        }
    }

    func session(_ id: UUID) -> Session? { sessions.first { $0.id == id } }
    private let collector = Collector()

    init() {
        #if !SCOPE_UI_CHECK
        treeMode = UserDefaults.standard.bool(forKey: "ProcessTree")
        sessionOrder = UserDefaults.standard.string(forKey: "SessionOrder").flatMap(SessionOrder.init) ?? .name
        #endif
    }
    private var sampling: Task<Void, Never>?
    private weak var window: NSWindow?

    func start(window: NSWindow) {
        self.window = window
        sampling?.cancel()
        guard !paused, filter != .storage, window.isVisible, window.occlusionState.contains(.visible) else { return }
        sampling = Task { [weak self, weak window] in
            while !Task.isCancelled, let self, let window {
                let next = await collector.snapshot(details: showActivity)
                guard !Task.isCancelled, !paused, window.isVisible, window.occlusionState.contains(.visible) else { return }
                apply(next)
                try? await Task.sleep(for: .seconds(window.isKeyWindow ? 1 : 3))
            }
        }
    }

    func apply(_ next: Snapshot) {
        if let cpu = next.hostCPU {
            if cpuHistory.count >= 45 { cpuHistory.removeFirst() }
            cpuHistory.append(cpu)
        } else { cpuHistory.removeAll(keepingCapacity: true) }
        snapshot = next
        tree = ProcessTree(next.rows)
        // Each process resolves to at most one session, so these are exact
        // sums over distinct processes. A process without a CPU reading yet
        // (first sample) adds nothing rather than blanking the whole session.
        var totals: [UUID: Session] = [:]
        var roots: [UUID: [Sample]] = [:]
        let detached = tree.detached
        for row in next.rows {
            guard let origin = row.origin else { continue }
            if tree.parent(of: row)?.origin?.session != origin.session { roots[origin.session, default: []].append(row) }
            var total = totals[origin.session] ?? Session(
                id: origin.session, name: origin.displayName, label: origin.label, hint: origin.hint,
                count: 0, memory: 0, cpu: nil, origin: origin, info: next.sessions[origin.session])
            total.count += 1
            total.memory &+= row.memory
            if let cpu = row.cpu { total.cpu = (total.cpu ?? 0) + cpu }
            total.started = min(total.started ?? row.started, row.started)
            if let busy = row.lastBusy, busy > total.lastBusy ?? .distantPast { total.lastBusy = busy }
            if row.browser { total.browsers += 1 }
            if detached.contains(row.id) { total.detached += 1 }
            totals[origin.session] = total
        }
        for (id, var total) in totals {
            let now = macCPU(total.cpu) ?? 0
            total.smoothedCPU = sessionSmoothed[id].map { $0 * 0.6 + now * 0.4 } ?? now
            sessionSmoothed[id] = total.smoothedCPU
            var history = sessionHistory[id] ?? []
            if history.count >= 60 { history.removeFirst() }
            if total.cpu != nil { history.append(now) }
            sessionHistory[id] = history
            sessionPeak[id] = max(sessionPeak[id] ?? 0, total.memory)
            totals[id] = total
        }
        sessionHistory = sessionHistory.filter { totals[$0.key] != nil }
        sessionSmoothed = sessionSmoothed.filter { totals[$0.key] != nil }
        sessionPeak = sessionPeak.filter { totals[$0.key] != nil }
        sessions = Array(totals.values)
        sortSessions()
        sessionRoots = roots.mapValues { $0.sorted { $0.started < $1.started }.map(\.id) }
        if !terminalCache.isEmpty { terminalCache = terminalCache.filter { totals[$0.key] != nil } }
        if !expanded.isEmpty { expanded = expanded.filter { tree.sample($0) != nil } }
        if next.total > 0, case .session(let id) = filter, totals[id] == nil { filter = .all; return }
        project()
    }

    private func project() {
        guard let snapshot else { return }
        let filter = self.filter
        let query = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let showsTree = self.showsTree
        // Sort lightweight indices rather than moving large process records
        // for every comparison. Resolve the display order once per update.
        let source: [Sample]
        var names: [Int32: String] = [:]
        var running: [Int32: NSRunningApplication] = [:]
        let appScoped: Bool
        switch filter {
        case .apps, .app: appScoped = true
        default: appScoped = showsTree
        }
        if appScoped {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
                names[app.processIdentifier] = app.localizedName
                if filter == .apps || showsTree { running[app.processIdentifier] = app }
            }
        }
        switch filter {
        case .apps, .app:
            let groups = tree.applications(names)
            appOwners = groups.owners
            source = filter == .apps ? groups.rows : snapshot.rows
        default:
            appOwners = [:]
            source = snapshot.rows
        }
        func matches(_ row: Sample) -> Bool {
            switch filter {
            case .all, .apps, .storage: break
            case .app(let id): guard appOwners[row.id] == id else { return false }
            case .browsers: guard row.browser else { return false }
            case .detached: guard detached.contains(row.id) else { return false }
            case .session(let id): guard row.origin?.session == id else { return false }
            }
            return query.isEmpty || row.name.localizedCaseInsensitiveContains(query)
                || String(row.id.pid).contains(query)
                || names[row.id.pid]?.localizedCaseInsensitiveContains(query) == true
                || row.origin?.label.localizedCaseInsensitiveContains(query) == true
                || row.origin?.session.uuidString.localizedCaseInsensitiveContains(query) == true
                || row.origin?.title.localizedCaseInsensitiveContains(query) == true
                || row.origin?.directory?.localizedCaseInsensitiveContains(query) == true
        }
        if showsTree {
            let column = self.column, direction = self.direction
            func build() -> [ForestRow] {
                ProcessForest.flatten(source, visible: matches, expanded: expanded, expandAll: !query.isEmpty,
                                      names: names) { order, rows in column.sort(&order, source: rows, direction: direction) }
            }
            var forest = build()
            // Keep a live selection visible, for example after switching from
            // the list or clearing a search, by opening its ancestors.
            if let selection, let row = tree.sample(selection), matches(row),
               !forest.contains(where: { $0.sample.id == selection }) {
                var cursor = row
                while let parent = tree.parent(of: cursor) {
                    expanded.insert(parent.id)
                    cursor = parent
                }
                forest = build()
            }
            layout = forest
            revision &+= 1
            rows = forest.map(\.sample)
        } else {
            layout = []
            var order = source.indices.filter { matches(source[$0]) }
            column.sort(&order, source: source, direction: direction)
            revision &+= 1
            rows = order.map { source[$0] }
        }
        // Keep icons only for app identities that are on screen.
        var icons: [Identity: NSImage] = [:]
        if filter == .apps || showsTree {
            for row in rows {
                guard let app = running[row.id.pid] else { continue }
                icons[row.id] = appIcons[row.id] ?? app.icon
            }
        }
        appIcons = icons
        if let selection, !rows.contains(where: { $0.id == selection }) {
            if snapshot.total > 0, tree.sample(selection) == nil {
                message = "Selected process exited or is no longer readable"
            }
            self.selection = nil
        }
    }

    /// Option-click and Expand All open or close every descendant, as in Finder.
    func setExpanded(_ id: Identity, _ open: Bool, recursive: Bool = false) {
        let ids = recursive ? tree.descendants(of: id).map(\.id) : [id]
        if open {
            expanded.formUnion(ids)
        } else {
            expanded.subtract(ids)
            // Selection moves to the collapsed row instead of disappearing.
            if let selection, selection != id, tree.descendants(of: id).contains(where: { $0.id == selection }) {
                self.selection = id
            }
        }
        project()
    }

    /// Real process records for actions. Tree rows carry totals and display names.
    func targets(_ id: Identity, tree whole: Bool) -> [Sample] {
        whole ? tree.descendants(of: id) : tree.sample(id).map { [$0] } ?? []
    }

    var selected: Sample? {
        guard let selection else { return nil }
        if filter == .apps { return rows.first { $0.id == selection } }
        return tree.sample(selection)
    }

    func showProcesses(for app: Identity) {
        guard filter == .apps, appOwners[app] == app else { return }
        query = ""
        filter = .app(app)
    }

    /// Targets must list parents before their children. `title` replaces the
    /// default "process and its descendants" question for other groupings.
    func request(_ targets: [Sample], force: Bool, title: String? = nil) {
        guard let first = targets.first else { return }
        let verb = force ? "Force quit" : "Stop"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title.map { "\(verb) \($0)?" }
            ?? "\(verb) \(first.name) (PID \(first.id.pid))\(targets.count > 1 ? " and \(targets.count - 1) descendants" : "")?"
        let risk = force ? "Immediate termination can lose unsaved data." : "This requests termination. No automatic force quit."
        alert.informativeText = risk + "\nOther sessions may rely on these processes."
        let list = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 100))
        list.string = targets.map { "\($0.name)  ·  \($0.id.pid)  \($0.origin?.label ?? "")" }.joined(separator: "\n")
        list.isEditable = false
        list.isVerticallyResizable = true
        let scroll = NSScrollView(frame: list.frame)
        scroll.hasVerticalScroller = true
        scroll.documentView = list
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: verb).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task {
            let results = await Task.detached {
                targets.count == 1 ? [Control.request(first, force: force)] : Control.stopTree(targets, force: force)
            }.value
            if results.count < targets.count {
                message = "Tree unchanged · " + (results.first?.rawValue ?? "Unavailable")
            } else {
                message = Dictionary(grouping: results, by: \.rawValue)
                    .map { "\($0.key) × \($0.value.count)" }.sorted().joined(separator: " · ")
            }
            paused = false
        }
    }
}
