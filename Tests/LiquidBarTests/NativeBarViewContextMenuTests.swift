import AppKit
import Testing
@testable import LiquidBar

@Suite("NativeBarView Context Menu")
@MainActor
struct NativeBarViewContextMenuTests {
    @Test func emptyTaskbarShowsAppControls() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 12, y: 15))))
        let titles = Self.titles(in: menu)

        #expect(titles.contains(L10n.tr("Preferences…")))
        #expect(titles.contains(L10n.tr("Reload config.json")))
        #expect(titles.contains(L10n.tr("Quit LiquidBar")))
    }

    @Test func launcherItemShowsAppControls() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        view.items = [.launcher(screenId: 0)]
        view.itemRects = [
            (bundleId: "sf:magnifyingglass", index: 0, rect: NSRect(x: 0, y: 0, width: 44, height: 30)),
        ]

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15))))
        let titles = Self.titles(in: menu)

        #expect(titles == [L10n.tr("Preferences…"), L10n.tr("Reload config.json"), L10n.tr("Quit LiquidBar")])
    }

    @Test func windowItemKeepsWindowControlsAndAddsAppControls() throws {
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

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15))))
        let titles = Self.titles(in: menu)

        #expect(titles.contains(L10n.tr("Close Window")))
        #expect(titles.contains(L10n.tr("Rename Window…")))
        #expect(titles.contains(L10n.tr("Color Window")))
        #expect(titles.contains(L10n.tr("Reset Window Title")))
        #expect(titles.contains(L10n.tr("Pin to Taskbar")))
        #expect(titles.contains(L10n.tr("Hide from Taskbar")))
        #expect(titles.contains(L10n.tr("Preferences…")))
        #expect(titles.contains(L10n.tr("Reload config.json")))
        #expect(titles.contains(L10n.tr("Quit LiquidBar")))
    }

    @Test func windowPresentationItemsDispatchActions() throws {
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

        var actions: [(Int, ContextAction, String?)] = []
        view.onContextAction = { actions.append(($0, $1, $2)) }

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15))))
        try Self.perform(menu, title: L10n.tr("Rename Window…"))
        try Self.performSubmenu(menu, title: L10n.tr("Color Window"), itemTitle: L10n.tr("Blue"))
        try Self.perform(menu, title: L10n.tr("Reset Window Title"))
        try Self.performSubmenu(menu, title: L10n.tr("Color Window"), itemTitle: L10n.tr("Clear Window Color"))

        #expect(actions.map { $0.1 } == [.renameWindow, .setWindowColor, .resetWindowTitle, .resetWindowColor])
        #expect(actions[1].2 == "#4A90E2")
    }

    @Test func tabGroupMenuIncludesColorControls() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        view.items = [
            .tabGroup(
                id: "work",
                representativeBundleId: "com.fixture.window",
                name: "Work",
                emoji: nil,
                windowCount: 2,
                isHidden: false,
                isMinimized: false,
                screenId: 0
            ),
        ]
        view.itemRects = [
            (bundleId: "com.fixture.window", index: 0, rect: NSRect(x: 0, y: 0, width: 100, height: 30)),
        ]

        var actions: [(Int, ContextAction, String?)] = []
        view.onContextAction = { actions.append(($0, $1, $2)) }

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 20, y: 15))))
        let titles = Self.titles(in: menu)

        #expect(titles.contains(L10n.tr("Rename Tab Group…")))
        #expect(titles.contains(L10n.tr("Color Tab Group")))
        #expect(titles.contains(L10n.tr("Delete Tab Group")))

        try Self.performSubmenu(menu, title: L10n.tr("Color Tab Group"), itemTitle: L10n.tr("Purple"))
        try Self.performSubmenu(menu, title: L10n.tr("Color Tab Group"), itemTitle: L10n.tr("Clear Tab Group Color"))

        #expect(actions.map { $0.1 } == [.setTabGroupColor, .setTabGroupColor])
        #expect(actions[0].2 == "#AF52DE")
        #expect(actions[1].2 == nil)
    }

    @Test func appContextItemsDispatchActions() throws {
        let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        var actions: [AppContextAction] = []
        view.onAppContextAction = { actions.append($0) }

        let menu = try #require(view.menu(for: Self.rightClick(at: NSPoint(x: 12, y: 15))))
        try Self.perform(menu, title: L10n.tr("Preferences…"))
        try Self.perform(menu, title: L10n.tr("Reload config.json"))
        try Self.perform(menu, title: L10n.tr("Quit LiquidBar"))

        #expect(actions == [.openPreferences, .reloadConfig, .quit])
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

    private static func middleClick(type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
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
