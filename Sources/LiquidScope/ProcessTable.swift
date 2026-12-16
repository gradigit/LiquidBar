import SwiftUI
#if !SCOPE_UI_CHECK
import LiquidScopeCore
#endif

struct ProcessTable: View {
    @ObservedObject var model: InspectorModel

    var body: some View {
        NativeProcesses(model: model)
        .overlay {
            if model.snapshot == nil { ProgressView("Reading processes…") }
            else if model.snapshot?.rows.isEmpty == true {
                Label("Waiting for a readable sample", systemImage: "clock").foregroundStyle(.secondary)
            } else if model.rows.isEmpty {
                ContentUnavailableView("No matching processes", systemImage: "magnifyingglass",
                                       description: Text("Try a different search or sidebar selection."))
            }
        }
    }
}

// Reuse visible AppKit cells. A live process table can reorder nearly every
// row in one sample, making animated per-cell SwiftUI diffs very expensive.
private struct NativeProcesses: NSViewRepresentable {
    @ObservedObject var model: InspectorModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = ProcessTableView()
        table.style = .inset
        table.rowHeight = 25
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for (key, width) in zip(ProcessColumn.allCases, [145, 55, 56, 77, 138, 94, 86, 74]) {
            let column = NSTableColumn(identifier: .init(key.rawValue))
            column.title = key.rawValue
            column.width = CGFloat(width)
            column.minWidth = key == .name ? 105 : key == .session ? 82 : CGFloat(width - 6)
            column.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: !key.numeric || key == .pid)
            if key.numeric { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.openApp(_:))
        table.keys = { [weak coordinator = context.coordinator] event in coordinator?.key(event) ?? false }
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.menu = menu
        context.coordinator.table = table
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let state = context.coordinator
        state.updating = true
        defer { state.updating = false }
        let apps = model.filter == .apps
        let modeChanged = state.apps != apps || state.tree != model.showsTree
        state.tree = model.showsTree
        if state.apps != apps {
            state.apps = apps
            table.tableColumns.first?.title = apps ? "App" : "Process"
            let key = ProcessColumn.session.rawValue
            if let column = table.tableColumns.first(where: { $0.identifier.rawValue == key }) {
                column.title = apps ? "Processes" : key
                column.headerCell.alignment = apps ? .right : .left
                column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: !apps)
            }
        }
        let descriptor = table.sortDescriptors.first
        let ascending = model.direction == .forward
        if descriptor?.key != model.column.rawValue || descriptor?.ascending != ascending {
            table.sortDescriptors = [NSSortDescriptor(key: model.column.rawValue, ascending: ascending)]
        }
        if state.revision != model.revision {
            state.revision = model.revision
            let resized = state.rows.count != model.rows.count
            state.rows = model.rows
            state.layout = model.layout
            if resized || modeChanged {
                table.reloadData()
            } else {
                // Include AppKit's prepared rows just outside the viewport.
                table.enumerateAvailableRowViews { rowView, index in
                    guard state.rows.indices.contains(index) else { return }
                    // Asking AppKit for an unprepared column during enumeration
                    // can reenter the table delegate. Only touch existing cells.
                    for case let cell as NSTableCellView in rowView.subviews {
                        guard let id = cell.identifier, let key = ProcessColumn(rawValue: id.rawValue) else { continue }
                        state.configure(cell, key, state.rows[index], at: index)
                    }
                }
            }
        }
        let index = model.selection.flatMap { id in state.rows.firstIndex { $0.id == id } } ?? -1
        if index != table.selectedRow {
            if index < 0 { table.deselectAll(nil) }
            else { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSMenuDelegate {
        let model: InspectorModel
        weak var table: NSTableView?
        var updating = false
        var apps = false
        var tree = false
        var revision: UInt64?
        var rows: [Sample] = []
        /// Tree mode only, parallel to rows.
        var layout: [ForestRow] = []
        private let browserIcon = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        private let processIcon = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        private let agentIcon = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)
        init(_ model: InspectorModel) { self.model = model }

        @objc func openApp(_ table: NSTableView) {
            let index = table.clickedRow
            guard apps, rows.indices.contains(index) else { return }
            model.showProcesses(for: rows[index].id)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        private func node(_ index: Int) -> ForestRow? {
            tree && layout.indices.contains(index) ? layout[index] : nil
        }

        @objc func disclose(_ sender: NSButton) {
            guard let table, case let index = table.row(for: sender), rows.indices.contains(index) else { return }
            model.setExpanded(rows[index].id, sender.state == .on,
                              recursive: NSApp.currentEvent?.modifierFlags.contains(.option) == true)
        }

        // Outline conventions: ← collapses or moves to the parent, → expands,
        // Option applies to the whole subtree. Delete asks to stop the selection.
        func key(_ event: NSEvent) -> Bool {
            guard let table, !apps, rows.indices.contains(table.selectedRow) else { return false }
            let index = table.selectedRow
            let id = rows[index].id
            let recursive = event.modifierFlags.contains(.option)
            switch event.keyCode {
            case 123 where tree:
                guard let node = node(index) else { return false }
                if node.expanded {
                    model.setExpanded(id, false, recursive: recursive)
                } else if node.depth > 0, let parent = (0..<index).last(where: { layout[$0].depth < node.depth }) {
                    model.selection = rows[parent].id
                }
                return true
            case 124 where tree:
                guard let node = node(index), node.visibleChildren > 0 else { return false }
                if !node.expanded || recursive { model.setExpanded(id, true, recursive: recursive) }
                return true
            case 51, 117:
                let whole = tree && (node(index)?.size ?? 1) > 1
                model.request(model.targets(id, tree: whole), force: false)
                return true
            default:
                return false
            }
        }

        // Built on open, from the clicked row, so it never holds stale samples.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let table, !apps, rows.indices.contains(table.clickedRow) else { return }
            let index = table.clickedRow
            let id = rows[index].id
            let size = model.tree.descendants(of: id).count
            func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
                let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
                let handler = MenuAction(action)
                item.target = handler
                item.representedObject = handler
                menu.addItem(item)
            }
            let model = self.model
            add("Stop Process…") { model.request(model.targets(id, tree: false), force: false) }
            if size > 1 {
                add("Stop Tree (\(size) Processes)…") { model.request(model.targets(id, tree: true), force: false) }
            }
            menu.addItem(.separator())
            add("Force Quit Process…") { model.request(model.targets(id, tree: false), force: true) }
            if size > 1 {
                add("Force Quit Tree (\(size) Processes)…") { model.request(model.targets(id, tree: true), force: true) }
            }
            if let node = node(index), node.visibleChildren > 0 {
                menu.addItem(.separator())
                add("Expand All") { model.setExpanded(id, true, recursive: true) }
                add("Collapse All") { model.setExpanded(id, false, recursive: true) }
            }
            if let origin = rows[index].origin {
                menu.addItem(.separator())
                add("Show Session") {
                    model.query = ""
                    model.filter = .session(origin.session)
                }
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let index = table.selectedRow
            model.selection = rows.indices.contains(index) ? rows[index].id : nil
        }

        func tableView(_ table: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !updating, let sort = table.sortDescriptors.first, let name = sort.key,
                  let key = ProcessColumn(rawValue: name) else { return }
            model.sort(key, sort.ascending ? .forward : .reverse)
            if !rows.isEmpty { table.scrollRowToVisible(0) }
        }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let id = column?.identifier, let key = ProcessColumn(rawValue: id.rawValue),
                  rows.indices.contains(row) else { return nil }
            let cell = table.makeView(withIdentifier: id, owner: self) as? NSTableCellView
                ?? (key == .name ? NameCell() : NSTableCellView())
            let label = cell.textField ?? NSTextField(labelWithString: "")
            if cell.textField == nil {
                cell.frame.size = NSSize(width: 100, height: table.rowHeight)
                cell.identifier = id
                cell.addSubview(label)
                cell.textField = label
                let inset: CGFloat = key == .name ? 21 : 0
                if key == .name {
                    let icon = NSImageView(frame: NSRect(x: 1, y: 5, width: 15, height: 15))
                    cell.addSubview(icon)
                    cell.imageView = icon
                    if let name = cell as? NameCell {
                        name.disclosure.target = self
                        name.disclosure.action = #selector(disclose(_:))
                    }
                }
                label.frame = NSRect(x: inset, y: 4, width: cell.bounds.width - inset, height: 17)
                label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
                label.lineBreakMode = .byTruncatingTail
                label.alignment = key.numeric ? .right : .left
                label.font = key.numeric ? .monospacedDigitSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13)
            }
            configure(cell, key, rows[row], at: row)
            return cell
        }

        func configure(_ cell: NSTableCellView, _ key: ProcessColumn, _ item: Sample, at index: Int) {
            guard let label = cell.textField else { return }
            let text: String
            var color = NSColor.labelColor
            var hint: String?
            let node = node(index)
            let total = (node?.size ?? 1) > 1 ? "Tree total of \(node?.size ?? 1) processes. " : ""
            switch key {
            case .name:
                let appIcon = apps || tree ? model.appIcons[item.id] : nil
                let icon = appIcon ?? (item.browser ? browserIcon : item.origin == nil ? processIcon : agentIcon)
                if cell.imageView?.image !== icon {
                    cell.imageView?.image = icon
                    cell.imageView?.contentTintColor = appIcon != nil ? nil : item.browser ? .systemBlue : item.origin == nil ? .tertiaryLabelColor : .systemPurple
                }
                (cell as? NameCell)?.place(depth: node?.depth, children: node?.visibleChildren ?? 0,
                                           expanded: node?.expanded == true)
                let font: NSFont = node?.sessionRoot == true ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 13)
                if label.font != font { label.font = font }
                text = item.name
                hint = node.map { node in
                    var lines = [item.name]
                    if node.size > 1 { lines.append("\(node.size) processes in this tree") }
                    if node.sessionRoot, let origin = item.origin { lines.append("Started \(origin.label)") }
                    return lines.joined(separator: "\n")
                } ?? item.name
            case .pid:
                text = String(item.id.pid)
                color = .secondaryLabelColor
            case .cpu:
                let share = macCPU(item.cpu)
                text = percent(share)
                hint = total + "Share of CPU time across all logical processors"
                if (share ?? 0) >= 25 { color = .systemOrange }
            case .gpu:
                text = percent(item.gpuTimePercent)
                hint = total + "Reported GPU time divided by elapsed time. Work can overlap. App totals include only readable GPU clients."
                if item.gpuTimePercent == nil { color = .tertiaryLabelColor }
            case .memory:
                text = "\(bytes(item.memory)) · \(ramShare(item.memory))"
                hint = total + "Physical footprint and share of installed RAM"
            case .disk:
                text = item.diskRate.map { bytes(UInt64($0)) + "/s" } ?? "—"
                hint = total + "Disk reads and writes per second"
            case .session:
                if let count = item.appProcessCount {
                    label.alignment = .right
                    text = String(count)
                    hint = "Double-click to see the processes in this app"
                } else {
                    label.alignment = .left
                    let session = item.sessionText
                    text = session.isEmpty ? "—" : session
                    hint = item.origin?.hint
                }
                color = .secondaryLabelColor
            case .activity:
                text = item.activity
                if text == "Quiet" { color = .secondaryLabelColor }
            }
            if label.stringValue != text { label.stringValue = text }
            if label.textColor != color { label.textColor = color }
            if label.toolTip != hint { label.toolTip = hint }
        }
    }
}

/// Routes key presses that NSTableView would otherwise beep at.
final class ProcessTableView: NSTableView {
    var keys: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if keys?(event) != true { super.keyDown(with: event) }
    }
}

/// Process name with outline indentation and a disclosure triangle in tree mode.
final class NameCell: NSTableCellView {
    let disclosure: NSButton = {
        let button = NSButton(frame: NSRect(x: 0, y: 4, width: 13, height: 17))
        button.bezelStyle = .disclosure
        button.setButtonType(.pushOnPushOff)
        button.title = ""
        button.isHidden = true
        button.setAccessibilityLabel("Show child processes")
        return button
    }()
    private var depth: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(disclosure)
    }

    required init?(coder: NSCoder) { nil }

    /// nil depth = list mode, laid out exactly as before.
    func place(depth: Int?, children: Int, expanded: Bool) {
        disclosure.isHidden = depth == nil || children == 0
        let state: NSControl.StateValue = expanded ? .on : .off
        if disclosure.state != state { disclosure.state = state }
        guard depth != self.depth else { return }
        self.depth = depth
        let indent = depth.map { CGFloat(min($0, 24)) * 14 + 16 } ?? 0
        disclosure.frame.origin.x = indent - 16
        imageView?.frame.origin.x = 1 + indent
        if let label = textField {
            label.frame = NSRect(x: 21 + indent, y: label.frame.minY, width: max(20, bounds.width - 21 - indent),
                                 height: label.frame.height)
        }
    }
}

/// Owns a menu item's closure for the lifetime of the menu.
@MainActor private final class MenuAction: NSObject {
    let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func run() { action() }
}

struct Sparkline: NSViewRepresentable {
    let samples: [Double]
    /// The value drawn at full height.
    var ceiling: Double = 100

    func makeNSView(context: Context) -> Plot { Plot() }
    func updateNSView(_ plot: Plot, context: Context) {
        guard plot.samples != samples || plot.ceiling != ceiling else { return }
        plot.samples = samples
        plot.ceiling = ceiling
        plot.needsDisplay = true
    }

    final class Plot: NSView {
        var samples: [Double] = []
        var ceiling: Double = 100
        override func draw(_ dirtyRect: NSRect) {
            guard samples.count > 1, ceiling > 0 else { return }
            let size = bounds.size
            let path = NSBezierPath()
            for (index, sample) in samples.enumerated() {
                let point = CGPoint(x: size.width * CGFloat(index) / CGFloat(samples.count - 1),
                                    y: 1 + (size.height - 2) * min(ceiling, max(0, sample)) / ceiling)
                if index == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            NSColor.systemBlue.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            path.line(to: NSPoint(x: size.width, y: 0))
            path.line(to: .zero)
            path.close()
            NSColor.systemBlue.withAlphaComponent(0.12).setFill()
            path.fill()
        }
    }
}
