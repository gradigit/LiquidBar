import AppKit
import ApplicationServices

/// Opens a new window with the app's own New Window menu command.
///
/// macOS has no request that works for every app, and Command-N often makes something else
/// (a message, a document), so the menu is read and the command found by name. Menus are read
/// only when someone asks, off the main thread. An app without the command offers nothing.
@MainActor
final class NewWindowCommand {
    /// One running copy of an app. Two copies can share a bundle ID, each with its own windows.
    struct App: Hashable, Sendable {
        let pid: pid_t
        let bundleId: String
        let name: String
    }

    enum Support: Equatable, Sendable {
        case available, unavailable, checking
    }

    enum Outcome: Equatable, Sendable {
        case opened
        /// The app has no such command.
        case unsupported
        /// The app did not answer, or its command is off for now.
        case failed
    }

    /// The menu item, kept so a second use does not search again.
    struct Item: @unchecked Sendable {
        let element: AXUIElement
        let title: String
        /// Terminal moves Command-N to another profile when its default changes.
        var commandKey = ""
    }

    enum Lookup: Sendable {
        case found(Item)
        case missing
        /// Too busy to say. Never remembered.
        case noAnswer
    }

    /// How long an app without the command is believed before its menu is read again.
    static let missingLifetime: CFAbsoluteTime = 30

    private var items: [App: Item] = [:]
    private var missing: [App: CFAbsoluteTime] = [:]
    private var checks: [App: [(Bool) -> Void]] = [:]
    private var opening: Set<App> = []
    private let find: @Sendable (App) -> Lookup
    private let press: @Sendable (App, Item?) -> (Outcome, Item?)
    private let isRunning: (App) -> Bool

    init(
        find: @escaping @Sendable (App) -> Lookup = NewWindowMenu.find,
        press: @escaping @Sendable (App, Item?) -> (Outcome, Item?) = NewWindowMenu.press,
        isRunning: @escaping (App) -> Bool = { NSRunningApplication(processIdentifier: $0.pid).map { $0.bundleIdentifier ?? "" } == $0.bundleId }
    ) {
        self.find = find
        self.press = press
        self.isRunning = isRunning
    }

    /// Whether the app has the command. `completion` runs only after `.checking`.
    func support(for app: App, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
                 completion: @escaping (Bool) -> Void) -> Support {
        if items[app] != nil { return .available }
        if let since = missing[app] {
            // Answer from memory, and look again for next time.
            if !(0..<Self.missingLifetime).contains(now - since) { check(app) { _ in } }
            return .unavailable
        }
        check(app, completion)
        return .checking
    }

    private func check(_ app: App, _ completion: @escaping (Bool) -> Void) {
        if checks[app] != nil {
            checks[app]?.append(completion)
            return
        }
        checks[app] = [completion]
        Task { [weak self, find] in
            let result = await Task.detached(priority: .userInitiated) { find(app) }.value
            guard let self else { return }
            switch result {
            case .found(let item): self.remember(item, for: app)
            case .missing: self.remember(nil, for: app)
            case .noAnswer: break
            }
            let isFound = self.items[app] != nil
            for callback in self.checks.removeValue(forKey: app) ?? [] { callback(isFound) }
        }
    }

    /// Opens one window. A request made while the same app is still opening one is dropped,
    /// so an impatient second click cannot open two. `completion` then does not run.
    func open(_ app: App, completion: @escaping (Outcome) -> Void) {
        guard opening.insert(app).inserted else { return }
        let known = items[app]
        Task { [weak self, press] in
            let (outcome, item) = await Task.detached(priority: .userInitiated) { press(app, known) }.value
            if let self {
                self.opening.remove(app)
                if let item { self.remember(item, for: app) } else if outcome == .unsupported { self.remember(nil, for: app) }
            }
            completion(outcome)
        }
    }

    private func remember(_ item: Item?, for app: App) {
        items = items.filter { isRunning($0.key) }
        missing = missing.filter { isRunning($0.key) }
        items[app] = item
        missing[app] = item == nil ? CFAbsoluteTimeGetCurrent() : nil
    }
}

/// Reads and presses menu items of other apps. Blocks while the app answers.
enum NewWindowMenu {
    /// For one request. An app that takes longer is treated as busy.
    static let messagingTimeout: Float = 0.5
    /// For a whole search, however many menus answer slowly.
    static let searchBudget: CFTimeInterval = 1.5
    /// The menus after the Apple menu that can hold the command: usually File, sometimes the
    /// next one, rarely the app's own.
    private static let menuOrder = [2, 3, 1]
    private static let titles: Set<String> = [
        "new window", "new viewer window", "new os window",
        "새로운 윈도우", "새 윈도우", "새로운 창", "새 창", "새로운 뷰어 윈도우",
    ]

    /// True for "New Window" and "New Finder Window", not for "Open in New Window",
    /// "New Private Window" or "Move Tab to New Window".
    static func isNewWindow(_ title: String, appName: String) -> Bool {
        func words(_ text: String) -> [Substring] {
            text.lowercased().split { $0.isWhitespace || $0 == "…" || $0 == "." }
        }
        let name = words(appName)
        var title = words(title)
        if titles.contains(title.joined(separator: " ")) { return true }
        guard !name.isEmpty, title.count > name.count,
              let start = title.indices.first(where: { title[$0...].starts(with: name) }) else { return false }
        title.removeSubrange(start..<(start + name.count))
        return titles.contains(title.joined(separator: " "))
    }

    static func find(_ app: NewWindowCommand.App) -> NewWindowCommand.Lookup {
        let deadline = CFAbsoluteTimeGetCurrent() + searchBudget
        let application = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)
        var value: AnyObject?
        let status = AXUIElementCopyAttributeValue(application, kAXMenuBarAttribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            // An app without a menu bar says so. Anything else may be a busy moment.
            return status == .noValue || status == .attributeUnsupported ? .missing : .noAnswer
        }
        guard let menus = children(value as! AXUIElement), !menus.isEmpty else { return .noAnswer }
        for index in menuOrder where menus.indices.contains(index) {
            guard let lists = children(menus[index]) else { return .noAnswer }
            for list in lists {
                guard let items = children(list) else { return .noAnswer }
                for item in items {
                    guard CFAbsoluteTimeGetCurrent() < deadline else { return .noAnswer }
                    guard let title = string(item, kAXTitleAttribute) else { return .noAnswer }
                    guard isNewWindow(title, appName: app.name) else { continue }
                    guard let submenu = children(item) else { return .noAnswer }
                    guard let choices = submenu.first else { return .found(.init(element: item, title: title, commandKey: string(item, kAXMenuItemCmdCharAttribute) ?? "")) }
                    // Terminal lists its profiles in a submenu. Take the one with the shortcut,
                    // which is the default profile, else the first.
                    guard let profiles = children(choices) else { return .noAnswer }
                    let usable = profiles.filter { string($0, kAXTitleAttribute)?.isEmpty == false }
                    if let choice = usable.first(where: { string($0, kAXMenuItemCmdCharAttribute) == "N" }) ?? usable.first {
                        return .found(.init(element: choice, title: string(choice, kAXTitleAttribute) ?? "",
                                            commandKey: string(choice, kAXMenuItemCmdCharAttribute) ?? ""))
                    }
                }
            }
        }
        return .missing
    }

    static func press(_ app: NewWindowCommand.App, known: NewWindowCommand.Item?) -> (NewWindowCommand.Outcome, NewWindowCommand.Item?) {
        var item = known
        // An app can rebuild its menus. Press a remembered item only if it is still the same one.
        if let known, string(known.element, kAXTitleAttribute) != known.title
            || string(known.element, kAXMenuItemCmdCharAttribute) != known.commandKey { item = nil }
        if item == nil {
            switch find(app) {
            case .found(let found): item = found
            case .missing: return (.unsupported, nil)
            case .noAnswer: return (.failed, nil)
            }
        }
        guard let item, isEnabled(item.element) == true else { return (.failed, item) }
        AXUIElementSetMessagingTimeout(item.element, messagingTimeout)
        switch AXUIElementPerformAction(item.element, kAXPressAction as CFString) {
        case .success, .cannotComplete:
            // No answer in time usually means the app is still busy opening the window.
            // Trying again could open a second one.
            return (.opened, item)
        default:
            return (.failed, nil)
        }
    }

    private static func isEnabled(_ element: AXUIElement) -> Bool? {
        var value: AnyObject?
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    /// Nil when the app did not answer. An item without a submenu has an empty list.
    private static func children(_ element: AXUIElement) -> [AXUIElement]? {
        var value: AnyObject?
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        switch AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) {
        case .success: return value as? [AXUIElement] ?? []
        case .cannotComplete, .invalidUIElement: return nil
        default: return []
        }
    }

    /// Nil when the app did not answer. A separator has an empty title.
    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: AnyObject?
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value as? String ?? ""
        case .cannotComplete, .invalidUIElement: return nil
        default: return ""
        }
    }
}
