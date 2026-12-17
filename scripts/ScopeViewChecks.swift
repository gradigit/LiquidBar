import AppKit
import SwiftUI

/// Render synthetic data into a never-ordered window. No screen capture,
/// menu activation or input events. --live uses a separate process without PNGs.
@main
struct ScopeViewChecks {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard !app.isActive else { throw CocoaError(.userCancelled) }
        let model = InspectorModel()
        if CommandLine.arguments.contains("--live") {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1150, height: 730),
                                 styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.toolbarStyle = .unified
            panel.contentViewController = NSHostingController(rootView: Inspector(model: model))
            panel.setContentSize(NSSize(width: 1150, height: 730))
            if CommandLine.arguments.contains("--apps") { model.filter = .apps }
            model.showActivity = CommandLine.arguments.contains("--details")
            let collector = Collector()
            let started = ProcessInfo.processInfo.systemUptime
            let cpu = clock()
            var footprints = [UInt64]()
            var gpuRows = 0
            for i in 1...20 {
                autoreleasepool {
                var finished = false
                Task { @MainActor in
                    let next = await collector.snapshot(details: model.showActivity)
                    model.apply(next)
                    gpuRows = next.rows.filter { $0.gpuTimePercent != nil }.count
                    finished = true
                }
                while !finished {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                }
                RunLoop.current.run(until: Date().addingTimeInterval(max(0, started + Double(i) - ProcessInfo.processInfo.systemUptime)))
                if let own = Reading.read(getpid()) { footprints.append(own.memory) }
                }
            }
            let seconds = ProcessInfo.processInfo.systemUptime - started
            if let sample = model.snapshot {
                print("Core count", sample.cores.count, "network available", sample.traffic != nil,
                      "power readings", sample.rows.filter { $0.watts != nil }.count)
            }
            precondition(!app.isActive && !panel.isVisible)
            print("Live hidden scope seconds", seconds, "Mac CPU %", macCPU(100 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / seconds)!,
                  "peak footprint bytes", footprints.max() ?? 0, "rows", model.rows.count, "GPU readings", gpuRows)
            if model.filter == .apps, !model.rows.isEmpty {
                func processTable(in view: NSView) -> NSTableView? {
                    if let table = view as? NSTableView, table.numberOfColumns == ProcessColumn.allCases.count { return table }
                    for child in view.subviews {
                        if let table = processTable(in: child) { return table }
                    }
                    return nil
                }
                guard let table = processTable(in: panel.contentView!),
                      let column = table.tableColumns.first(where: { $0.title == "Processes" }),
                      let descriptor = column.sortDescriptorPrototype else { throw CocoaError(.fileReadUnknown) }
                table.sortDescriptors = [descriptor]
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                let counts = model.rows.compactMap(\.appProcessCount)
                precondition(counts.count == model.rows.count && counts == counts.sorted(by: >))
                precondition(counts.reduce(0, +) == model.appOwners.count)
                let first = model.rows[0]
                model.selection = first.id
                precondition(model.selected?.appProcessCount == counts[0])
                print("App icons", model.appIcons.count)
                model.showProcesses(for: first.id)
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                precondition(model.rows.count == counts[0] && column.title == "Session" && model.appIcons.isEmpty)
                precondition(model.rows.allSatisfy { model.appOwners[$0.id] == first.id })
                print("PASS app counts, sorting, drill-down and icon cache release")
            }
            return
        }
        let date = Date()
        let session = UUID()
        let tag = Origin(service: "Claude", session: session,
                         title: "Review dashboard and background browser workers", evidence: "Inherited session ID",
                         directory: "/Users/demo/Projects/ExampleApp")
        let names = ["node", "chrome-headless-shell", "chrome-headless-shell", "swift-frontend",
                     "Google Chrome Helper (Renderer)", "WindowManager", "Docker Desktop", "Slack", "Safari", "Code Helper"]
        let rows = (0..<600).map { i in
            Sample(id: Identity(pid: Int32(12300 + i), birth: UInt64(100 + i)),
                   parent: i == 1 || i == 2 ? 12300 : 1, name: i < names.count ? names[i] : "Example \(i)",
                   started: date.addingTimeInterval(-150000), cpu: i < 10 ? Double(1570 / (i + 1)) / 10 : 0.1,
                   memory: UInt64(4000000000 / (i + 1)), growth: 12032, diskRate: i == 2 ? nil : i < 5 ? Double(500000 / (i + 1)) : 0, lastBusy: date,
                   origin: i < 3 || i % 60 == 0 ? tag : nil, conflict: false, browser: [1, 2, 4, 8].contains(i),
                   gpuTimePercent: i < 5 ? Double(i * 4) : nil, watts: i == 0 ? 1.25 : nil)
        }
        let snapshot = Snapshot(rows: rows, total: 602, pressure: "Warning", swap: 12500000000,
                                swapChange: 1000, hostCPU: 92.8, date: date)
        var grouped = Array(rows.prefix(2))
        grouped[0].appProcessCount = 2
        grouped[1].appProcessCount = 10
        var order = [0, 1]
        ProcessColumn.session.sort(&order, source: grouped, direction: .reverse)
        precondition(order == [1, 0])
        ProcessColumn.session.sort(&order, source: grouped, direction: .forward)
        precondition(order == [0, 1])
        model.apply(snapshot)
        precondition(percent(macCPU(170.3, cores: 10)) == "17.0%" && macCPU(nil) == nil)
        precondition(model.sessions.first?.name.hasPrefix("ExampleApp · ") == true)
        model.query = "projects/exampleapp"
        precondition(model.rows.count == rows.filter { $0.origin != nil }.count)
        model.query = ""
        model.selection = rows[0].id
        let start = clock()
        for _ in 0..<50 { model.apply(snapshot) }
        print("Mean CPU ms per 600-row model update", 1000 * Double(clock() - start) / Double(CLOCKS_PER_SEC) / 50)
        precondition(model.selected?.id == rows[0].id && model.detached.count == 12)
        precondition(model.sessions.first?.count == 12 && model.tree.descendants(of: rows[0].id).count == 3)
        precondition(bytes(1024) == "1.0 KiB" && bytes(9) == "9 B" && percent(0.01) == "<0.1%")
        model.filter = .browsers
        precondition(model.rows.count == 4 && model.selection == nil)
        model.filter = .session(session)
        model.query = "   " + session.uuidString + "  "
        precondition(model.rows.count == 12)
        model.query = "chrome"
        precondition(model.rows.count == 2)
        model.query = ""
        model.filter = .all
        model.selection = rows[0].id
        for column in ProcessColumn.allCases {
            for direction in [SortOrder.forward, .reverse] {
                model.sort(column, direction)
                model.apply(snapshot)
                precondition(model.column == column && model.selection == rows[0].id)
                let ascending = direction == .forward
                let sorted = model.rows
                switch column {
                case .name: precondition(sorted.first?.name == (ascending ? "chrome-headless-shell" : "WindowManager"))
                case .pid: precondition(sorted.first?.id.pid == (ascending ? 12300 : 12899))
                case .cpu: precondition(sorted.first?.cpu == (ascending ? 0.1 : 157))
                case .gpu: precondition(sorted.first?.gpuTimePercent == (ascending ? 0 : 16) && sorted.last?.gpuTimePercent == nil)
                case .memory: precondition(sorted.first?.memory == (ascending ? rows.last?.memory : rows.first?.memory))
                case .disk: precondition(sorted.first?.diskRate == (ascending ? 0 : 500000) && sorted.last?.diskRate == nil)
                case .session: precondition(sorted.first?.origin != nil && sorted.last?.origin == nil)
                case .activity: precondition(sorted.first?.activity == (ascending ? "Active" : "Quiet"))
                }
            }
        }
        model.metric = .cpu
        for cpu in [12, 22, 18, 36, 70, 30, 49, 24, 15, 19, 35, 56, 46, 37, 64, 72, 92] {
            model.apply(Snapshot(rows: rows, total: 602, pressure: "Warning", swap: snapshot.swap, swapChange: 0,
                                 hostCPU: Double(cpu), date: date))
        }
        let preview = StorageModel(preview: VolumeSpace(name: "Macintosh HD", total: 1_000_000_000_000, free: 287_000_000_000),
            folders: ["Xcode Derived Data", "Simulators", "Playwright browsers", "Codex sessions"].enumerated().map { i, title in
                FolderUsage(title: title, icon: ["hammer", "iphone", "globe", "terminal"][i],
                            url: URL(fileURLWithPath: "/Example/\(title)"), size: UInt64(22000000000 / (1 << i)))
            })
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 680),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.toolbarStyle = .unified
        let host = NSHostingController(rootView: Inspector(model: model, storage: preview).background(Color(nsColor: .windowBackgroundColor)))
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 1100, height: 680))
        let view = panel.contentView?.superview ?? host.view
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        func render(_ name: String) throws {
            for _ in 0..<4 {
                view.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            }
            precondition(!panel.isVisible && !app.isActive)
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: output.appendingPathComponent(name + ".png"))
            print(name, view.bounds.size)
        }
        try render("processes")
        var extended = snapshot
        extended.cores = [10, 12, 14, 31, 18, 92, 95, 47, 8, 65]
        extended.traffic = (4212321, 123123)
        model.showActivity = true
        model.apply(extended)
        try render("activity")
        model.showActivity = false
        model.apply(snapshot)
        func tables(_ root: NSView) -> [NSTableView] {
            (root as? NSTableView).map { [$0] } ?? root.subviews.flatMap(tables)
        }
        guard panel.toolbar?.items.isEmpty == false, tables(view).contains(where: { $0.numberOfRows == 8 })
        else { throw CocoaError(.fileReadUnknown) }
        guard let table = tables(view).first(where: { $0.numberOfColumns == ProcessColumn.allCases.count }) else { throw CocoaError(.fileReadUnknown) }
        let sortStart = clock()
        for (column, key) in zip(table.tableColumns, ProcessColumn.allCases) {
            guard let proto = column.sortDescriptorPrototype,
                  let reverse = proto.reversedSortDescriptor as? NSSortDescriptor else { throw CocoaError(.fileReadUnknown) }
            for descriptor in [proto, reverse] {
                table.sortDescriptors = [descriptor]
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                print("Header", key, descriptor.ascending, model.column, model.direction)
                guard let pid = table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView,
                      pid.textField?.stringValue == String(model.rows[0].id.pid),
                      model.column == key, (model.direction == .forward) == descriptor.ascending,
                      model.selection == rows[0].id, model.rows.indices.contains(table.selectedRow),
                      model.rows[table.selectedRow].id == model.selection,
                      table.sortDescriptors.first?.key == key.rawValue else { exit(1) }
            }
        }
        print("Mean CPU ms per offscreen header change", 1000 * Double(clock() - sortStart) / Double(CLOCKS_PER_SEC) / Double(ProcessColumn.allCases.count * 2))
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        precondition(model.selection == model.rows[2].id)
        model.selection = rows[0].id
        model.metric = .cpu
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let sampleStart = clock()
        for _ in 0..<10 {
            model.apply(snapshot)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        print("Mean CPU ms per repeated offscreen sample", 1000 * Double(clock() - sampleStart) / Double(CLOCKS_PER_SEC) / 10)
        try checkTree(model, table: table, rows: rows, snapshot: snapshot, session: session)
        try render("tree")
        model.treeMode = false
        precondition(model.layout.isEmpty && model.rows.count == rows.count && model.selection == rows[0].id)
        panel.setContentSize(NSSize(width: 940, height: 510))
        model.filter = .detached
        model.metric = .memory
        try render("detached")
        panel.appearance = NSAppearance(named: .aqua)
        panel.setContentSize(NSSize(width: 1100, height: 680))
        var described = snapshot
        described.sessions = [session: SessionInfo(busy: true, statusSince: date.addingTimeInterval(-300),
                                                   started: date.addingTimeInterval(-7200), version: "2.1.332")]
        model.apply(described)
        model.filter = .session(session)
        model.sessionTab = .overview
        precondition(model.session(session)?.info?.busy == true && model.session(session)?.browsers == 2)
        try render("session")
        model.sessionTab = .processes
        precondition(model.rows.count == 12)
        model.filter = .storage
        try render("storage")
        model.filter = .all
        model.apply(Snapshot(rows: [], total: 0, pressure: "Unknown", swap: nil,
                             swapChange: nil, hostCPU: nil, date: date))
        precondition(model.selected == nil && model.sessions.isEmpty && model.rows.isEmpty && model.message.isEmpty)
        try render("unavailable")
        try checkStorage(output)
        checkSessions()
        print("PASS sorting, filters, session totals, tiny values, selection and hidden rendering")
    }

    /// Session order by name, smoothed CPU and memory; Git status parsing.
    @MainActor static func checkSessions() {
        let model = InspectorModel()
        let ids = (0..<3).map { _ in UUID() }
        let names = ["beta", "alpha", "gamma"]
        func snapshot(_ cpu: [Double]) -> Snapshot {
            let rows = (0..<3).map { i in
                Sample(id: Identity(pid: Int32(500 + i), birth: 1), parent: 1, name: "agent", started: Date(),
                       cpu: cpu[i], memory: UInt64(i + 1) << 30, growth: nil, diskRate: 0, lastBusy: nil,
                       origin: Origin(service: "Claude", session: ids[i], title: names[i], evidence: ""),
                       conflict: false, browser: false)
            }
            return Snapshot(rows: rows, total: 3, pressure: "Normal", swap: nil, swapChange: nil, hostCPU: 1, date: Date())
        }
        model.apply(snapshot([0, 400, 100]))
        model.sessionOrder = .name
        precondition(model.sessions.map(\.name) == ["alpha", "beta", "gamma"])
        model.sessionOrder = .memory
        precondition(model.sessions.map(\.name) == ["gamma", "alpha", "beta"])
        model.sessionOrder = .cpu
        precondition(model.sessions.map(\.name) == ["alpha", "gamma", "beta"])
        // One idle sample does not reorder: the smoothed value still leads.
        model.apply(snapshot([0, 0, 120]))
        precondition(model.sessions.map(\.name) == ["alpha", "gamma", "beta"])
        for _ in 0..<6 { model.apply(snapshot([0, 0, 120])) }
        precondition(model.sessions.map(\.name) == ["gamma", "beta", "alpha"]
                     || model.sessions.map(\.name) == ["gamma", "alpha", "beta"])
        precondition(model.sessionHistory[ids[2]]?.count == 8 && model.sessionPeak[ids[2]] == 3 << 30)
        model.apply(Snapshot(rows: [], total: 3, pressure: "Normal", swap: nil, swapChange: nil, hostCPU: 1, date: Date()))
        precondition(model.sessions.isEmpty && model.sessionHistory.isEmpty && model.sessionPeak.isEmpty)
        model.sessionOrder = .name

        let git = GitState.parse(status: """
        # branch.oid 0123
        # branch.head main
        # branch.upstream origin/main
        # branch.ab +2 -1
        1 .M N... 100644 100644 100644 a b Sources/A.swift
        2 R. N... 100644 100644 100644 a b R100 New.swift\tOld.swift
        u UU N... 100644 100644 100644 100644 a b c Conflict.swift
        ? notes.txt
        ? scratch/
        """)
        precondition(git.branch == "main" && git.upstream == "origin/main" && git.ahead == 2 && git.behind == 1)
        precondition(git.changed == 2 && git.conflicts == 1 && git.untracked == 2)
        precondition(GitState.parse(status: "# branch.head (detached)\n").branch == "Detached HEAD")
        print("PASS session order by name, smoothed CPU and memory, session history and Git status parsing")

        let now = Date()
        var origin = Origin(service: "Claude", session: ids[0], title: "polish tooltips", evidence: "")
        origin.directory = NSHomeDirectory() + "/Projects/demo"
        var info = SessionInfo()
        info.busy = false
        info.statusSince = now.addingTimeInterval(-300)
        info.model = "Opus"
        info.effort = "high"
        info.branch = "main"
        let session = Session(id: ids[0], name: "demo · polish tooltips", label: origin.label, hint: origin.hint,
                              count: 3, memory: 3 << 30, cpu: 50, origin: origin, info: info,
                              started: now.addingTimeInterval(-7_800), browsers: 1)
        let tip = sessionTip(session, terminal: TerminalTarget(pid: 1, bundle: "com.mitchellh.ghostty", name: "Ghostty", tty: "ttys001"),
                             now: now).components(separatedBy: "\n")
        precondition(tip[0] == "polish tooltips", tip.joined(separator: " | "))
        precondition(tip[1].hasPrefix("Waiting for you · since "), tip[1])
        precondition(tip[2] == "Claude Code · Opus · high effort · Session \(ids[0].uuidString.prefix(8).lowercased())", tip[2])
        precondition(tip[3] == "Branch main · ~/Projects/demo", tip[3])
        precondition(tip[4].hasPrefix("CPU ") && tip[4].contains("RAM ") && tip[4].contains("3 processes")
                     && tip[4].hasSuffix("running 2h 10m"), tip[4])
        precondition(tip[5] == "1 browser", tip[5])
        precondition(tip[6] == "Double-click or ⌘J to show its Ghostty tab", tip[6])
        let bare = Session(id: ids[1], name: "agent", label: "Agent", hint: "", count: 1, memory: 1 << 20, cpu: nil)
        precondition(sessionTip(bare, terminal: nil, now: now).components(separatedBy: "\n").count == 4)
        print("PASS session hover tip")
    }

    /// Tree mode on the real table: reveal, totals, sibling order, expansion and
    /// selection across refreshes, disclosure clicks, header sorting and filters.
    @MainActor static func checkTree(_ model: InspectorModel, table: NSTableView, rows: [Sample],
                                     snapshot: Snapshot, session: UUID) throws {
        model.filter = .all
        model.query = ""
        model.sort(.memory, .reverse)
        model.selection = rows[1].id
        model.treeMode = true
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        // Switching views keeps the selection visible by opening its tree.
        precondition(model.expanded == [rows[0].id] && model.layout.count == model.rows.count && model.rows.count == rows.count)
        let root = model.layout[0]
        precondition(root.sample.id == rows[0].id && root.size == 3 && root.expanded && root.sessionRoot)
        precondition(root.sample.memory == rows[0...2].reduce(0) { $0 + $1.memory } && root.sample.cpu == rows[0...2].compactMap(\.cpu).reduce(0, +))
        precondition(model.layout[1].sample.id == rows[1].id && model.layout[1].depth == 1 && !model.layout[1].sessionRoot)
        precondition(model.layout[2].sample.id == rows[2].id && model.layout.dropFirst(3).allSatisfy { $0.depth == 0 })
        precondition(model.selected?.memory == rows[1].memory) // details show the process itself
        precondition(model.targets(rows[0].id, tree: true).map(\.id) == rows[0...2].map(\.id))
        let start = clock()
        for _ in 0..<50 { model.apply(snapshot) }
        print("Mean CPU ms per 600-row tree update", 1000 * Double(clock() - start) / Double(CLOCKS_PER_SEC) / 50)
        precondition(model.expanded == [rows[0].id] && model.selection == rows[1].id && model.rows.count == rows.count)
        // Collapsing moves the selection to the collapsed row.
        model.setExpanded(rows[0].id, false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(model.selection == rows[0].id && model.rows.count == rows.count - 2 && table.numberOfRows == model.rows.count)
        precondition(table.selectedRow == 0)
        guard let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NameCell,
              !cell.disclosure.isHidden, cell.disclosure.state == .off,
              cell.textField?.font?.fontDescriptor.symbolicTraits.contains(.bold) == true,
              let leaf = table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NameCell, leaf.disclosure.isHidden
        else { throw CocoaError(.fileReadUnknown) }
        cell.disclosure.performClick(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        precondition(model.expanded == [rows[0].id] && table.numberOfRows == rows.count)
        guard let child = table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? NameCell,
              let childIcon = child.imageView, let rootIcon = cell.imageView, childIcon.frame.minX > rootIcon.frame.minX
        else { throw CocoaError(.fileReadUnknown) }
        // Header clicks sort roots and siblings by subtree totals.
        guard let memory = table.tableColumns.first(where: { $0.identifier.rawValue == ProcessColumn.memory.rawValue }),
              let ascending = memory.sortDescriptorPrototype?.reversedSortDescriptor as? NSSortDescriptor
        else { throw CocoaError(.fileReadUnknown) }
        table.sortDescriptors = [ascending]
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let roots = model.layout.filter { $0.depth == 0 }.map(\.sample.memory)
        precondition(model.column == .memory && model.direction == .forward && roots == roots.sorted() && roots.last == root.sample.memory)
        let children = model.layout.filter { $0.depth == 1 }.map(\.sample.id)
        precondition(children == [rows[2].id, rows[1].id])
        model.sort(.memory, .reverse)
        // Session filter: session processes only, nested under their session root.
        model.filter = .session(session)
        precondition(model.rows.count == 12 && model.layout.filter { $0.depth == 0 }.count == 10)
        model.query = "chrome"
        precondition(model.rows.map(\.id) == [rows[1].id, rows[2].id] && model.layout.allSatisfy { $0.depth == 0 })
        model.query = ""
        model.filter = .apps
        precondition(!model.showsTree && model.layout.isEmpty)
        model.filter = .all
        model.selection = rows[0].id
        print("PASS tree totals, sibling order, reveal, expansion and selection across refreshes, disclosure, header sort, filters")
    }

    @MainActor static func checkStorage(_ output: URL) throws {
        let fm = FileManager.default
        let home = output.appendingPathComponent(UUID().uuidString)
        let folders = ["Empty", "Large", "Missing", "Alias"].map {
            FolderUsage(title: $0, icon: "folder", url: home.appendingPathComponent($0))
        }
        for folder in folders.prefix(2) { try fm.createDirectory(at: folder.url, withIntermediateDirectories: true) }
        let file = folders[1].url.appendingPathComponent("test data")
        try Data(repeating: 7, count: 131072).write(to: file)
        try fm.createSymbolicLink(at: folders[3].url, withDestinationURL: folders[1].url)
        try fm.createSymbolicLink(at: folders[0].url.appendingPathComponent("child"), withDestinationURL: file)
        let storage = StorageModel(home: home)
        storage.scan(folders)
        storage.cancel()
        precondition(storage.scanning == nil)
        storage.scan(folders)
        let timeout = Date().addingTimeInterval(5)
        while storage.scanning != nil && Date() < timeout {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard storage.scanning == nil, storage.folders.map(\.title) == ["Large", "Empty"],
              let large = storage.folders[0].size, let empty = storage.folders[1].size,
              large >= 131072, empty < 131072, let volume = VolumeSpace.read(home),
              volume.free + volume.used == volume.total else {
            print("FAIL folder checks", storage.status, storage.folders.map { $0.title })
            exit(1)
        }
        print("PASS local capacity, cancel/restart, allocated sizes, missing folders and symlinks", large, empty)
    }
}
