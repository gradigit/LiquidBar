import AppKit

extension ZoneDragController {
    private enum Choice {
        case assign(String, UUID?)
        case rename(String)
        case edit
        case editZones(UUID)
    }

    static func miniature(_ layout: ZoneLayout) -> NSImage {
        let size = NSSize(width: 44, height: 28)
        let frames = layout.frames(in: CGRect(origin: .zero, size: size), padded: false)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for rect in frames {
                NSBezierPath(roundedRect: rect.insetBy(dx: 0.8, dy: 0.8), xRadius: 1.5, yRadius: 1.5).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    func showMenu(display: CGDirectDisplayID, edit: @escaping () -> Void) {
        if focusExistingEditor() { return }
        refreshDesktops()
        guard let library, let desktop = desktops[display] else { return }
        let menu = NSMenu()
        let previews = library.layouts.map(Self.miniature)
        func action(_ parent: NSMenu, _ title: String, _ choice: Choice) -> NSMenuItem {
            let item = parent.addItem(withTitle: title, action: #selector(handleChoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice
            return item
        }
        func options(_ parent: NSMenu, key: String, fallback: String) {
            let assigned = library.assignments?[key]
            for (index, layout) in library.layouts.enumerated() {
                let row = action(parent, layout.name, .assign(key, layout.id))
                row.image = previews[index]
                row.state = assigned == layout.id ? .on : .off
            }
            parent.addItem(.separator())
            action(parent, fallback, .assign(key, nil)).state = assigned == nil ? .on : .off
        }
        menu.addItem(.sectionHeader(title: desktop.displayName))
        if let number = desktop.number {
            let title = library.names?[desktop.key] ?? L10n.tr("Desktop %d", number)
            menu.addItem(.sectionHeader(title: "\(title)   ·   \(number) of \(desktop.spaces.count)"))
            options(menu, key: desktop.key, fallback: L10n.tr("Use display default"))
            _ = action(menu, L10n.tr("Rename Desktop…"), .rename(desktop.key))
            menu.addItem(.separator())
            let defaults = NSMenu()
            options(defaults, key: desktop.display, fallback: L10n.tr("Use global layout"))
            menu.addItem(withTitle: L10n.tr("Display Default"), action: nil, keyEquivalent: "").submenu = defaults
            if desktop.spaces.count > 1 {
                let others = NSMenu()
                for (i, space) in desktop.spaces.enumerated() {
                    let key = desktop.display + "/" + space
                    let row = others.addItem(withTitle: library.names?[key] ?? L10n.tr("Desktop %d", i + 1), action: nil, keyEquivalent: "")
                    row.state = key == desktop.key ? .on : .off
                    let sub = NSMenu()
                    options(sub, key: key, fallback: L10n.tr("Use display default"))
                    _ = action(sub, L10n.tr("Rename Desktop…"), .rename(key))
                    row.submenu = sub
                }
                menu.addItem(withTitle: L10n.tr("Layouts by Desktop"), action: nil, keyEquivalent: "").submenu = others
            }
        } else {
            options(menu, key: desktop.display, fallback: L10n.tr("Use global layout"))
        }
        menu.addItem(.separator())
        let current = library.layout(for: desktop)
        _ = action(menu, L10n.tr("Edit “%@” on This Display…", current.name), .editZones(current.id))
        _ = action(menu, L10n.tr("Workspaces & Zones…"), .edit)
        editAction = edit
        defer { editAction = nil }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func handleChoice(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice, var library else { return }
        switch choice {
        case .edit:
            editAction?()
            return
        case let .editZones(id):
            editOnDisplay(id)
            return
        case let .assign(key, id):
            library.assign(id, to: key)
        case let .rename(key):
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L10n.tr("Name this desktop in LiquidBar")
            alert.informativeText = L10n.tr("Leave blank to use the desktop number.")
            let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
            field.stringValue = library.names?[key] ?? ""
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: L10n.tr("Save"))
            alert.addButton(withTitle: L10n.tr("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if library.names == nil { library.names = [:] }
            library.names?[key] = name.isEmpty ? nil : String(name.prefix(32))
        }
        do { try apply(library) } catch { NSAlert(error: error).runModal() }
    }
}
