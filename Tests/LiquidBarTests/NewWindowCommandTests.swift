import ApplicationServices
import Foundation
import Synchronization
import Testing
@testable import LiquidBar

@Suite("New window command")
@MainActor
struct NewWindowCommandTests {
    typealias App = NewWindowCommand.App
    private let app = App(pid: 1, bundleId: "com.test", name: "Test")
    private nonisolated static let item = NewWindowCommand.Item(element: AXUIElementCreateApplication(1), title: "New Window")

    @Test func onlyThePlainCommandMatches() {
        func matches(_ title: String, _ app: String = "Test") -> Bool { NewWindowMenu.isNewWindow(title, appName: app) }
        for title in ["New Window", "New window", "New Window…", " New  Window ", "새로운 윈도우", "새 창", "New Viewer Window"] {
            #expect(matches(title), "\(title)")
        }
        #expect(matches("New Finder Window", "Finder"))
        #expect(matches("새로운 Finder 윈도우", "Finder"))
        #expect(matches("New Visual Studio Code Window", "Visual Studio Code"))
        for title in ["", "New", "New Tab", "New Message", "Window", "Open in New Window", "New Private Window", "New Incognito Window",
                      "Move Tab to New Window", "New Finder Window", "새로운 개인정보 보호 윈도우", "새로운 윈도우에서 열기", "New Window with Profile"] {
            #expect(!matches(title), "\(title)")
        }
        // An app whose name is part of the command must not turn another command into it.
        #expect(!matches("New Private Window", "Safari"))
        #expect(!matches("New Window", "") == false)
        #expect(matches("New Window", "Window"))
    }

    private func command(find: @escaping @Sendable (App) -> NewWindowCommand.Lookup = { _ in .missing },
                         press: @escaping @Sendable (App, NewWindowCommand.Item?) -> (NewWindowCommand.Outcome, NewWindowCommand.Item?) = { _, _ in (.opened, nil) })
        -> NewWindowCommand {
        NewWindowCommand(find: find, press: press, isRunning: { _ in true })
    }

    private func answer(_ command: NewWindowCommand, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) async -> (first: NewWindowCommand.Support, later: Bool?) {
        var first = NewWindowCommand.Support.checking
        let later: Bool? = await withCheckedContinuation { continuation in
            first = command.support(for: app, now: now) { continuation.resume(returning: $0) }
            if first != .checking { continuation.resume(returning: nil) }
        }
        return (first, later)
    }

    @Test func aFoundCommandIsRemembered() async {
        let searches = Mutex(0)
        let command = command(find: { _ in searches.withLock { $0 += 1 }; return .found(Self.item) })
        #expect(await answer(command) == (.checking, true))
        #expect(await answer(command) == (.available, nil))
        #expect(searches.withLock { $0 } == 1)
    }

    @Test func aMissingCommandIsCheckedAgainLaterButABusyAppIsNotRemembered() async {
        let searches = Mutex(0)
        let missing = command(find: { _ in searches.withLock { $0 += 1 }; return .missing })
        #expect(await answer(missing) == (.checking, false))
        #expect(await answer(missing) == (.unavailable, nil))
        #expect(searches.withLock { $0 } == 1)
        #expect(await answer(missing, now: CFAbsoluteTimeGetCurrent() + 31) == (.unavailable, nil))
        while searches.withLock({ $0 }) < 2 { await Task.yield() }

        let busy = command(find: { _ in .noAnswer })
        #expect(await answer(busy) == (.checking, false))
        #expect(await answer(busy) == (.checking, false))
    }

    @Test func impatientClicksOpenOneWindow() async {
        let presses = Mutex(0), release = DispatchSemaphore(value: 0)
        let command = command(press: { _, _ in
            presses.withLock { $0 += 1 }
            release.wait()
            return (.opened, Self.item)
        })
        var outcomes: [NewWindowCommand.Outcome] = []
        await withCheckedContinuation { continuation in
            command.open(app) { outcomes.append($0); continuation.resume() }
            command.open(app) { outcomes.append($0) }
            release.signal()
        }
        #expect(outcomes == [.opened] && presses.withLock { $0 } == 1)
        // A later click is a new request, and uses the remembered item.
        release.signal()
        await withCheckedContinuation { continuation in command.open(app) { outcomes.append($0); continuation.resume() } }
        #expect(outcomes == [.opened, .opened] && presses.withLock { $0 } == 2)
        #expect(await answer(command) == (.available, nil))
    }

    @Test func clicksFollowTheSetting() {
        let window = TaskbarItem.window(id: WindowId(1), bundleId: "a", title: "", appName: "", isHidden: false, isMinimized: false, screenId: 1)
        let pin = TaskbarItem.pinnedApp(bundleId: "a", screenId: 1)
        let text = TaskbarItem.customText(id: "x", text: "", screenId: nil)
        #expect(!EventLoop.middleClickOpensNewWindow(window, action: .closeWindow))
        #expect(EventLoop.middleClickOpensNewWindow(window, action: .newWindow))
        for action in MiddleClickAction.allCases {
            #expect(EventLoop.middleClickOpensNewWindow(pin, action: action))
            #expect(!EventLoop.middleClickOpensNewWindow(text, action: action))
        }
        #expect(EventLoop.canOpenNewWindow(window) && !EventLoop.canOpenNewWindow(text) && !EventLoop.canOpenNewWindow(.launcher(screenId: 1)))
    }

    @Test func middleClickSettingSurvivesAndDefaultsToClose() throws {
        #expect(Config().middleClickAction == .closeWindow)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read(_ value: String?) throws -> MiddleClickAction {
            var json = try #require(JSONSerialization.jsonObject(with: encoder.encode(Config())) as? [String: Any])
            #expect(json["middle_click_action"] as? String == "close_window")
            json["middle_click_action"] = value
            return try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: json)).middleClickAction
        }
        #expect(try read(nil) == .closeWindow, "a config from an older version")
        #expect(try read("new_window") == .newWindow)
        #expect(try read("other") == .closeWindow)
    }
}
