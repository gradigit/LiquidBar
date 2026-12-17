import AppKit

/// Plain-language help for the settings window: a tooltip on every setting and a
/// help popover for each tab. The texts live in `SettingsHelp.strings`; edit them
/// with `scripts/generate_settings_help.py`, which also writes `SettingsHelpText.swift`.
enum SettingsHelp {
    static let table = "SettingsHelp"

    static func text(_ key: String) -> String { L10n.tr(key, table: table) }

    /// Tooltips appear almost at once in this app, so a setting explains itself
    /// as soon as the pointer rests on it. The bar's own hover panels are custom
    /// views and are not affected.
    static func registerQuickToolTips() {
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 80])
    }

    /// Gives every setting in a tab its tooltip. A checkbox or button carries its
    /// own; a row's label shares its help with the controls beside it.
    @MainActor static func applyToolTips(to root: NSView) {
        var byTitle: [String: String] = [:]
        for (label, tip) in tips { byTitle[L10n.tr(label)] = tip }
        func visit(_ view: NSView) {
            var rowLabels: [(NSView, String)] = []
            for sub in view.subviews {
                if let button = sub as? NSButton, !button.title.isEmpty, let tip = byTitle[button.title] {
                    // A hand-written tooltip stays; a title repeated as its tooltip is replaced.
                    if let existing = button.toolTip, !existing.isEmpty, existing != button.title { continue }
                    button.toolTip = text(tip)
                } else if let label = sub as? NSTextField, !label.isEditable, let tip = byTitle[label.stringValue] {
                    label.toolTip = text(tip)
                    rowLabels.append((label, tip))
                }
            }
            for (label, tip) in rowLabels {
                for sub in view.subviews where sub !== label && sub.toolTip == nil {
                    guard sub.frame.minX >= label.frame.maxX - 4,
                          abs(sub.frame.midY - label.frame.midY) < 13 else { continue }
                    if let other = sub as? NSTextField, !other.isEditable, byTitle[other.stringValue] != nil { continue }
                    sub.toolTip = text(tip)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(root)
    }

    /// The help (?) button for a tab: hovering shows its help as a tooltip,
    /// clicking shows the same text in a popover.
    @MainActor static func helpButton(tab: Int, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(frame: NSRect(x: 14, y: 13, width: 25, height: 25))
        button.bezelStyle = .helpButton
        button.title = ""
        button.tag = tab
        button.toolTip = tabs.indices.contains(tab) ? text(tabs[tab]) : nil
        button.setAccessibilityLabel(text("Help for this tab"))
        button.target = target
        button.action = action
        return button
    }

    @MainActor static func showPopover(tab: Int, from button: NSButton) {
        guard tabs.indices.contains(tab) else { return }
        let lines = text(tabs[tab]).components(separatedBy: "\n")
        let body = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 3
        body.append(NSAttributedString(string: (lines.first ?? "") + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph]))
        body.append(NSAttributedString(string: lines.dropFirst().joined(separator: "\n"), attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]))
        let label = NSTextField(labelWithAttributedString: body)
        label.isSelectable = true
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = 380
        let size = label.sizeThatFits(NSSize(width: 380, height: CGFloat.greatestFiniteMagnitude))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 380 + 32, height: ceil(size.height) + 28))
        label.frame = NSRect(x: 16, y: 14, width: 380, height: ceil(size.height))
        content.addSubview(label)
        let controller = NSViewController()
        controller.view = content
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
}
