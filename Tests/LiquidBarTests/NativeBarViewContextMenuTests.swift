import AppKit
import Testing
@testable import LiquidBar

@Suite("NativeBarView Context Menu")
@MainActor
struct NativeBarViewContextMenuTests {
    /// Titles in order, "-" for a separator and a list for a submenu.
    private static func layout(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return ["-"] }
            return [item.title] + (item.submenu.map { ["["] + layout($0) + ["]"] } ?? [])
        }
    }

    private static func menu(_ view: NativeBarView, x: CGFloat = 20) throws -> NSMenu {
        try #require(view.menu(for: rightClick(at: NSPoint(x: x, y: 15))))
    }

    private static let colors = ["Color", "["] + PresentationColorPalette.entries.map(\.name) + ["-", "No Color", "]"]
    private static let bar = ["Open LiquidScope", "-", "Check for Updates…", "Preferences…", "-", "Quit LiquidBar"]
    private static func tr(_ titles: [String]) -> [String] { titles.map { ["-", "[", "]"].contains($0) ? $0 : L10n.tr($0) } }

    @Test func theBarHasItsOwnMenu() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        #expect(try Self.layout(Self.menu(view)) == Self.tr(Self.bar))
        for item: TaskbarItem in [.launcher(screenId: 0), .windowOverflow(windows: [WindowId(1)], screenId: 0),
                                  .customText(id: "system.cpu", text: "3%"), .customSpacer(id: "plugin", width: 10)] {
            #expect(try Self.layout(Self.menu(Self.view(item))) == Self.tr(Self.bar), "\(item)")
        }
        view.zonesAvailable = true
        #expect(try Self.layout(Self.menu(view)) == Self.tr(
            ["Open LiquidScope", "Edit Zones on This Display…", "Workspaces & Zones…"] + Self.bar.dropFirst()))
    }

    @Test func barCommandsDispatch() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        view.zonesAvailable = true
        var actions: [AppContextAction] = []
        view.onAppContextAction = { actions.append($0) }
        let menu = try Self.menu(view)
        for item in menu.items where !item.isSeparatorItem { try Self.perform(menu, title: item.title) }
        #expect(actions == [.openInspector, .editZones, .openWorkspaces, .checkForUpdates, .openPreferences, .quit])
    }

    @Test func aWindowMenuIsAboutItsApp() throws {
        let view = Self.view(Self.windowItem())
        view.newWindowSupport = { _, _ in .available }
        view.contextInfo = { _ in .init(quit: ("Fixture", 77)) }
        var expected = Self.tr(["New Window", "-", "Rename…"] + Self.colors
            + ["Options", "[", "Pin to Taskbar", "Hide App from Taskbar", "]", "-"]) + [L10n.tr("Quit %@", "Fixture"), L10n.tr("Close Window")]
        #expect(try Self.layout(Self.menu(view)) == expected)

        // An app that cannot open a window or be quit leaves no gaps or stray separators.
        view.newWindowSupport = nil
        view.contextInfo = nil
        expected.removeFirst(2)
        expected.remove(at: expected.count - 2)
        #expect(try Self.layout(Self.menu(view)) == expected)
        #expect(try Self.menu(view).items.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    @Test func rarerCommandsAppearOnlyWhenTheyApply() throws {
        let view = Self.view(Self.windowItem())
        #expect(try Self.menu(view).item(withTitle: L10n.tr("Restore Original Title")) == nil)
        #expect(try Self.menu(view).item(withTitle: L10n.tr("LiquidBar Preferences…")) == nil)
        view.contextInfo = { _ in .init(isRenamed: true, colorHex: "#34C759", needsPreferences: true) }
        let menu = try Self.menu(view)
        #expect(menu.item(withTitle: L10n.tr("Restore Original Title")) != nil)
        #expect(menu.items.last?.title == L10n.tr("LiquidBar Preferences…"))
        let colors = try #require(menu.item(withTitle: L10n.tr("Color"))?.submenu)
        #expect(colors.items.filter { $0.state == .on }.map(\.title) == [L10n.tr("Green")])
    }

    @Test func pinMenusFitTheirState() throws {
        func options(_ pin: PinState) -> [String] {
            ["Options", "[", "Show Label"] + (pin.isOnAllDisplays ? ["Show on All Displays"] : []) + ["Unpin from Taskbar", "]"]
        }
        for (support, first) in [(NewWindowCommand.Support.available, "New Window"), (.unavailable, "Open"), (.checking, "Open")] {
            let pin = PinState(isOnAllDisplays: support == .available)
            let view = Self.view(.pinnedApp(bundleId: "com.fixture.window", screenId: 0, state: pin))
            view.pinLabelsAvailable = true
            view.newWindowSupport = { _, _ in support }
            #expect(try Self.layout(Self.menu(view)) == Self.tr([first, "-"] + options(pin)))
            view.contextInfo = { _ in .init(quit: ("Fixture", 77)) }
            #expect(try Self.layout(Self.menu(view)).suffix(2) == ["-", L10n.tr("Quit %@", "Fixture")])
        }
    }

    @Test func windowCommandsDispatch() throws {
        let view = Self.view(Self.windowItem())
        view.windowTabGroupsEnabled = true
        view.tabGroups = [TabGroup(id: "work", name: "Work", emoji: nil, windowIds: [42])]
        view.windowIdToTabGroupId = [42: "work"]
        view.contextInfo = { _ in .init(quit: ("Fixture", 77), isRenamed: true) }
        var actions: [ContextAction] = [], payloads: [String?] = []
        view.onContextAction = { _, action, payload in actions.append(action); payloads.append(payload) }
        let menu = try Self.menu(view)
        try Self.perform(menu, title: L10n.tr("Rename…"))
        try Self.perform(menu, title: L10n.tr("Restore Original Title"))
        try Self.performSubmenu(menu, title: L10n.tr("Color"), itemTitle: L10n.tr("Blue"))
        try Self.performSubmenu(menu, title: L10n.tr("Color"), itemTitle: L10n.tr("No Color"))
        for title in ["Work", L10n.tr("Create Tab Group…"), L10n.tr("Remove from Tab Group")] {
            try Self.performSubmenu(menu, title: L10n.tr("Tab Group"), itemTitle: title)
        }
        try Self.performSubmenu(menu, title: L10n.tr("Options"), itemTitle: L10n.tr("Pin to Taskbar"))
        try Self.performSubmenu(menu, title: L10n.tr("Options"), itemTitle: L10n.tr("Hide App from Taskbar"))
        try Self.perform(menu, title: L10n.tr("Quit %@", "Fixture"))
        try Self.perform(menu, title: L10n.tr("Close Window"))
        #expect(actions == [.renameWindow, .resetWindowTitle, .setWindowColor, .resetWindowColor, .addToTabGroup, .createTabGroup,
                            .removeFromTabGroup, .pin, .blacklist, .quitApp, .close])
        #expect(payloads[2] == "#4A90E2" && payloads[3] == nil && payloads[4] == "work" && payloads[6] == "work")
        #expect(payloads[9] == "77", "quits the copy the menu was opened for")
    }

    @Test func commandsGoToTheClickedItemEvenIfTheBarChanges() throws {
        let view = Self.view(Self.windowItem())
        view.contextInfo = { _ in .init(quit: ("Fixture", 77)) }
        var targets: [String] = []
        view.onContextAction = { item, _, _ in targets.append(item.bundleId) }
        let menu = try Self.menu(view)
        view.items = [.pinnedApp(bundleId: "com.other", screenId: 0)]
        try Self.perform(menu, title: L10n.tr("Close Window"))
        try Self.perform(menu, title: L10n.tr("Quit %@", "Fixture"))
        #expect(targets == ["com.fixture.window", "com.fixture.window"])
    }

    @Test func tabGroupMenuIncludesColorControls() throws {
        let view = Self.view(.tabGroup(id: "work", representativeBundleId: "com.fixture.window", name: "Work", emoji: nil,
                                       windowCount: 2, isHidden: false, isMinimized: false, screenId: 0))
        var actions: [(ContextAction, String?)] = []
        view.onContextAction = { actions.append(($1, $2)) }
        let menu = try Self.menu(view)
        #expect(Self.layout(menu) == Self.tr(["Rename…"] + Self.colors + ["-", "Delete Tab Group"]))
        try Self.performSubmenu(menu, title: L10n.tr("Color"), itemTitle: L10n.tr("Purple"))
        try Self.performSubmenu(menu, title: L10n.tr("Color"), itemTitle: L10n.tr("No Color"))
        try Self.perform(menu, title: L10n.tr("Delete Tab Group"))
        #expect(actions.map(\.0) == [.setTabGroupColor, .setTabGroupColor, .deleteTabGroup])
        #expect(actions.map(\.1) == ["#AF52DE", nil, "work"])
    }

    @Test func desktopLayoutsGoToTheClickedBadge() throws {
        let view = Self.view(.customText(id: "workspace.1", text: "1"))
        var actions: [ContextAction] = [], clicks = 0
        view.onContextAction = { _, action, _ in actions.append(action) }
        view.onItemClicked = { _, _ in clicks += 1 }
        let menu = try Self.menu(view)
        view.items = [Self.windowItem()]
        try Self.perform(menu, title: L10n.tr("Choose Desktop Layout…"))
        #expect(actions == [.chooseDesktopLayout] && clicks == 0)
    }

    @Test func customItemsKeepTheirOwnMenus() throws {
        let view = Self.view(.customLink(id: "mine", title: "Site", url: "https://example.com"))
        #expect(try Self.layout(Self.menu(view)) == Self.tr(["Open Link", "-", "Provided by plugin"]))
        view.userCustomItemIds = ["mine"]
        #expect(try Self.layout(Self.menu(view)) == Self.tr(["Open Link", "-", "Edit Link…", "Delete Link"]))
        let label = Self.view(.customText(id: "note", text: "Hi"))
        label.userCustomItemIds = ["note"]
        #expect(try Self.layout(Self.menu(label)) == Self.tr(["Edit Label…", "Delete Label"]))
    }

    @Test func middleClickDispatchesOnceOnButtonDown() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        view.items = [
            .window(
                id: WindowId(42),
                bundleId: "com.fixture.window",
                title: "Fixture Window",
                appName: "Fixture",
                isHidden: false,
                isMinimized: false,
                screenId: 0
            ),
        ]
        view.itemRects = [
            (bundleId: "com.fixture.window", index: 0, rect: NSRect(x: 0, y: 0, width: 100, height: 30)),
        ]

        var events: [String] = []
        view.onHoverChanged = { events.append("hover:\($0.map(String.init) ?? "nil")") }
        view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: 20, y: 15)))
        events.removeAll()
        view.onItemClicked = { index, button in
            events.append("click:\(index):\(button)")
        }
        view.otherMouseDown(with: Self.middleClick(type: .otherMouseDown, at: NSPoint(x: 20, y: 15)))
        view.otherMouseUp(with: Self.middleClick(type: .otherMouseUp, at: NSPoint(x: 20, y: 15)))

        #expect(events == ["hover:nil", "click:0:middle"])

        view.invalidateHover()
        view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: 20, y: 15)))
        #expect(events == ["hover:nil", "click:0:middle"])

        view.otherMouseDown(with: Self.middleClick(type: .otherMouseDown, at: NSPoint(x: 20, y: 15)))
        #expect(events == ["hover:nil", "click:0:middle", "click:0:middle"])

        view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: 22, y: 15)))
        #expect(events == ["hover:nil", "click:0:middle", "click:0:middle", "hover:0"])
    }

    private static func windowItem() -> TaskbarItem {
        .window(id: WindowId(42), bundleId: "com.fixture.window", title: "Fixture", appName: "Fixture",
                isHidden: false, isMinimized: false, screenId: 0)
    }

    private static func view(_ item: TaskbarItem) -> NativeBarView {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        view.items = [item]
        view.itemRects = [(bundleId: item.bundleId, index: 0, rect: NSRect(x: 0, y: 0, width: 100, height: 30))]
        return view
    }

    @Test func newWindowComesFirstAndNeverMovesTheMenu() throws {
        let title = L10n.tr("New Window")
        for item in [Self.windowItem()] {
            let view = Self.view(item)
            func menu() throws -> NSMenu { try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15)))) }
            #expect(try !Self.titles(in: menu()).contains(title), "no answer available")
            view.newWindowSupport = { _, _ in .unavailable }
            let without = try Self.titles(in: menu())
            #expect(!without.contains(title))

            view.newWindowSupport = { _, _ in .available }
            #expect(try menu().items.first?.title == title)
            #expect(try menu().items.first?.action != nil)
            #expect(try menu().items[1].isSeparatorItem)

            var answer: ((Bool) -> Void)?
            view.newWindowSupport = { _, completion in answer = completion; return .checking }
            let open = try menu()
            let before = Self.titles(in: open)
            #expect(open.items[0].title == title && open.items[0].action == nil)
            answer?(false)
            #expect(open.items[0].action == nil)
            answer?(true)
            #expect(open.items[0].action != nil && Self.titles(in: open) == before)
        }
    }

    @Test func newWindowUsesTheItemItWasOpenedOn() throws {
        let view = Self.view(Self.windowItem())
        var opened: [String] = []
        view.newWindowSupport = { _, _ in .available }
        view.onNewWindow = { opened.append($0.bundleId) }
        let entry = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15)))?.items.first)
        view.items = [.pinnedApp(bundleId: "com.other", screenId: 0)]
        _ = view.perform(try #require(entry.action), with: entry)
        #expect(opened == ["com.fixture.window"])
    }

    @Test func closingAPinsLastWindowDoesNotReopenItWithTheNextClick() {
        let view = Self.view(Self.windowItem())
        var clicks = 0
        view.onItemClicked = { _, _ in clicks += 1 }
        func middle(_ time: TimeInterval) {
            view.otherMouseDown(with: Self.middleClick(type: .otherMouseDown, at: NSPoint(x: 20, y: 15), time: time))
        }
        middle(10)
        view.items = [.pinnedApp(bundleId: "com.fixture.window", screenId: 0)]
        middle(10.2)
        middle(15)
        #expect(clicks == 1, "the pointer has not moved")
        view.items = [Self.windowItem()]
        middle(20)
        view.items = [.pinnedApp(bundleId: "com.fixture.window", screenId: 0)]
        view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: 24, y: 15)))
        middle(20.5)
        #expect(clicks == 2, "a tap can move the pointer")
        view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: 20, y: 15)))
        middle(21.2)
        #expect(clicks == 2, "each ignored click extends the pause")
        middle(22.5)
        #expect(clicks == 3)

        // Nothing is being closed when middle-click opens windows.
        view.middleClickCloses = false
        view.items = [Self.windowItem()]
        middle(30)
        view.items = [.pinnedApp(bundleId: "com.fixture.window", screenId: 0)]
        middle(30.2)
        #expect(clicks == 5)
    }

    @Test func shiftClickAsksForANewWindow() {
        let view = Self.view(Self.windowItem())
        var clicks: [MouseButton] = []
        view.onItemClicked = { _, button in clicks.append(button) }
        for flags: NSEvent.ModifierFlags in [[], .shift, [.shift, .capsLock]] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 20, y: 15), modifierFlags: flags, timestamp: 0,
                                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                type == .leftMouseDown ? view.mouseDown(with: event) : view.mouseUp(with: event)
            }
        }
        #expect(clicks == [.left, .shiftLeft, .shiftLeft])
    }

    private static func rightClick(at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    private static func middleClick(type: NSEvent.EventType, at point: NSPoint, time: TimeInterval = 0) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: time,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    @Test func itemsUnderAnotherAppsMenuDoNotReactToThePointer() {
        let view = Self.view(Self.windowItem())
        var hovers: [Int?] = []
        var lookups = 0
        var covered = false
        view.coveredForTesting = { _ in lookups += 1; return covered }
        view.onHoverChanged = { hovers.append($0) }
        func move(_ x: CGFloat) { view.mouseMoved(with: Self.mouseMoved(at: NSPoint(x: x, y: 15))) }

        move(20)
        move(22)
        #expect(hovers == [0])
        #expect(lookups == 1, "moving within one item asks only once")

        view.clearBarHover()
        covered = true
        move(20)
        view.invalidateHover()
        #expect(hovers == [0, nil])

        covered = false
        move(21)
        #expect(hovers == [0, nil, 0])
    }

    private static func mouseMoved(at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: .mouseMoved,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        )!
    }

    private static func titles(in menu: NSMenu) -> [String] {
        menu.items
            .filter { !$0.isSeparatorItem }
            .map(\.title)
    }

    private static func perform(_ menu: NSMenu, title: String) throws {
        let item = try #require(menu.item(withTitle: title))
        let target = try #require(item.target)
        let action = try #require(item.action)
        _ = target.perform(action, with: item)
    }

    private static func performSubmenu(_ menu: NSMenu, title: String, itemTitle: String) throws {
        let item = try #require(menu.item(withTitle: title))
        let submenu = try #require(item.submenu)
        try perform(submenu, title: itemTitle)
    }
}
