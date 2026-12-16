import SwiftUI

struct WorkspaceEditor: View {
    @State var library: WorkspaceLibrary
    let save: (WorkspaceLibrary) throws -> Void
    let restore: ([WorkspaceSlot]) -> String
    @State private var message = ""
    @State private var deleting = false
    @State private var openMissing = false
    @State private var restoreTask: Task<Void, Never>?
    let cancel: () -> Void
    let editOnDisplay: (WorkspaceLibrary, UUID, CGDirectDisplayID?) -> Void
    /// Connected displays: id, assignment key (display UUID) and title such as "Display 2 · Studio Display".
    @State private var displays: [(id: CGDirectDisplayID, key: String, title: String)] = WorkspaceEditor.connectedDisplays()

    @MainActor static func connectedDisplays() -> [(id: CGDirectDisplayID, key: String, title: String)] {
        let identity = ZoneDragController.displayIdentity()
        let uuids = Dictionary(DisplayNumbering.currentDisplays().map { ($0.displayId, $0.uuid) }, uniquingKeysWith: { a, _ in a })
        return identity.order.compactMap { id in
            guard let uuid = uuids[id] else { return nil }
            return (id, uuid, identity.titles[id] ?? uuid)
        }
    }

    private func assignment(_ key: String) -> Binding<UUID?> {
        Binding(get: { library.assignments?[key].flatMap { id in library.layouts.contains { $0.id == id } ? id : nil } },
                set: { library.assign($0, to: key) })
    }

    private var displaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("Displays")).font(.headline)
                Spacer()
                Button(L10n.tr("Identify Displays"), systemImage: "number.square") {
                    let identity = ZoneDragController.displayIdentity()
                    DisplayIdentifyOverlay.shared.show(numbers: identity.numbers, names: identity.names)
                }
            }
            ForEach(displays, id: \.id) { display in
                HStack {
                    Text(display.title).lineLimit(1).frame(width: 260, alignment: .leading)
                    Picker("", selection: assignment(display.key)) {
                        Text(L10n.tr("Use global layout")).tag(UUID?.none)
                        ForEach(library.layouts) { layout in Text(layout.name).tag(UUID?.some(layout.id)) }
                    }.labelsHidden().frame(width: 200)
                    Button(L10n.tr("Edit…")) {
                        let id = assignment(display.key).wrappedValue ?? layout.id
                        editOnDisplay(library, id, display.id)
                    }.disabled(!library.layouts.allSatisfy(\.valid))
                }
            }
            Text(L10n.tr("Each display can use its own layout. Desktop-specific layouts are set from the desktop badge on the bar."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func restoreLayout() {
        let slots = layout.windows
        guard openMissing else { message = restore(slots); return }
        message = L10n.tr("Opening missing apps…")
        restoreTask = Task { @MainActor in
            defer { restoreTask = nil }
            do {
                let before = DesktopLayout.read()
                let unavailable = try await WorkspaceLaunch.openMissing(slots)
                try Task.checkCancellation()
                guard before == DesktopLayout.read() else {
                    message = L10n.tr("Displays or desktops changed. Restore again to move windows.")
                    return
                }
                message = restore(slots)
                if unavailable > 0 { message += " · " + L10n.tr("%d apps unavailable or still opening", unavailable) }
            } catch { message = L10n.tr("Restore stopped.") }
        }
    }

    private var layout: ZoneLayout { library.layouts[library.selected] }
    private var binding: Binding<ZoneLayout> { $library.layouts[library.selected] }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Picker(L10n.tr("Layout"), selection: $library.selected) {
                    ForEach(library.layouts.indices, id: \.self) { index in
                        Text(library.layouts[index].name).tag(index)
                    }
                }.frame(width: 230).onChange(of: library.selected) { message = "" }
                Button(L10n.tr("New"), systemImage: "plus") {
                    library.layouts.append(ZoneLayout(name: "Layout \(library.layouts.count + 1)", zones: ZoneLayout.halves))
                    library.selected = library.layouts.count - 1
                }
                Button(L10n.tr("Delete"), systemImage: "trash") { deleting = true }
                    .disabled(library.layouts.count == 1)
                    .confirmationDialog(L10n.tr("Delete this layout and its saved window positions?"), isPresented: $deleting) {
                        Button(L10n.tr("Delete"), role: .destructive) {
                            let i = library.selected
                            library.selected = 0
                            library.layouts.remove(at: i)
                        }
                    }
                Spacer()
                Toggle(L10n.tr("Shift-drag"), isOn: $library.enabled).toggleStyle(.switch)
            }
            HStack {
                TextField(L10n.tr("Layout name"), text: binding.name)
                Stepper(L10n.tr("Gap %d pt", layout.gap), value: binding.gap, in: 0...32)
                    .monospacedDigit().fixedSize()
            }
            Toggle(L10n.tr("Show desktop and layout on the bar"), isOn: Binding(
                get: { library.showBadge != false }, set: { library.showBadge = $0 }
            ))
            HStack(alignment: .top, spacing: 16) {
                preview
                VStack(alignment: .leading, spacing: 8) {
                    Button(L10n.tr("Edit on Display…"), systemImage: "rectangle.dashed") {
                        editOnDisplay(library, layout.id, nil)
                    }.buttonStyle(.borderedProminent).disabled(!library.layouts.allSatisfy(\.valid))
                    Text(L10n.tr("Split, resize and merge zones full screen. Windows on that display snap as you edit."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Menu(L10n.tr("Templates")) {
                        ForEach(ZoneEditing.templates, id: \.name) { template in
                            Button(L10n.tr(template.name)) { binding.zones.wrappedValue = template.zones }
                        }
                    }.fixedSize()
                    Stepper(L10n.tr("Span distance %d pt", layout.sensitivity), value: binding.sensitivity, in: 0...60, step: 5)
                        .monospacedDigit().fixedSize()
                        .help(L10n.tr("Near a shared border the window covers both zones. Hold Shift and Control while dragging to span more."))
                }
            }
            Divider()
            displaySection
            Divider()
            HStack {
                Button(layout.windows.isEmpty ? L10n.tr("Save window positions") : L10n.tr("Update positions")) {
                    let windows = WorkspaceSlot.capture()
                    guard !windows.isEmpty else { message = L10n.tr("No eligible windows on this desktop."); return }
                    binding.windows.wrappedValue = windows
                    message = L10n.tr("Captured %d windows. Choose Save & Use to keep them.", windows.count)
                }
                Button(L10n.tr("Restore %d windows", layout.windows.count)) { restoreLayout() }
                    .disabled(layout.windows.isEmpty)
                Spacer()
                Button(L10n.tr("Forget positions")) { binding.windows.wrappedValue = []; message = "" }
                    .disabled(layout.windows.isEmpty)
            }
            Toggle(L10n.tr("Open missing apps when restoring"), isOn: $openMissing)
                .help(L10n.tr("Open each missing app once in the background. Apps decide which documents to reopen."))
            Text(message.isEmpty ? L10n.tr("Restore repositions open windows on connected displays. Hold Shift while moving a window to snap. Add Control to span zones.") : message)
                .font(.callout).foregroundStyle(.secondary).frame(height: 32, alignment: .topLeading)
            HStack {
                if !library.layouts.allSatisfy(\.valid) { Text(L10n.tr("Give each layout a name and at least one zone.")) }
                Spacer()
                Button(L10n.tr("Cancel")) { cancel() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save & Use")) {
                    do { try save(library) } catch { message = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!library.layouts.allSatisfy(\.valid))
            }
        }.padding(22).frame(width: 660)
         .disabled(restoreTask != nil)
         .onDisappear { restoreTask?.cancel() }
    }

    private var preview: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: bounds, cornerRadius: 10), with: .color(.secondary.opacity(0.10)))
            for (i, frame) in layout.frames(in: bounds.insetBy(dx: 4, dy: 4), padded: true).enumerated() {
                let path = Path(roundedRect: frame, cornerRadius: 7)
                context.fill(path, with: .color(.accentColor.opacity(0.22)))
                context.stroke(path, with: .color(.accentColor), lineWidth: 1.2)
                context.draw(Text("\(i + 1)").bold(), at: CGPoint(x: frame.midX, y: frame.midY))
            }
        }.frame(width: 320, height: 180)
    }
}
