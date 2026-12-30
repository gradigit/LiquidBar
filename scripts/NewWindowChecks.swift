// Runs the real menu search and press against small helper apps that have menus but no
// windows. Nothing appears on screen and no other app is touched.
import AppKit
import ApplicationServices

@MainActor final class Fixture: NSObject {
    let kind: String
    private var profiles: [NSMenuItem] = []
    init(_ kind: String) { self.kind = kind }

    @objc func newWindow(_ sender: NSMenuItem) {
        print("pressed", sender.title)
        fflush(stdout)
        if kind == "profiles" { DispatchQueue.main.async { self.moveDefault() } }
        if kind == "rebuilt" { DispatchQueue.main.async { self.buildMenu() } }
        if kind == "slow" { Thread.sleep(forTimeInterval: 2) }
    }

    /// Terminal keeps its items and moves the shortcut when the default profile changes.
    private func moveDefault() {
        profiles[0].keyEquivalent = "n"
        profiles[1].keyEquivalent = ""
    }

    func buildMenu() {
        let main = NSMenu()
        for title in ["Apple", "Fixture", "File", "Edit"] {
            let top = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            top.submenu = menu
            func add(_ title: String, _ key: String = "", to menu: NSMenu? = nil, enabled: Bool = true) {
                let item = (menu ?? top.submenu!).addItem(withTitle: title, action: #selector(newWindow(_:)), keyEquivalent: key)
                item.target = self
                item.isEnabled = enabled
            }
            guard title == "File" else { add("Other"); continue }
            add("Open in New Window", "o")
            menu.addItem(.separator())
            switch kind {
            case "decoy": add("New Message", "n")
            case "korean": add("새로운 윈도우", "n")
            case "disabled": add("New Window", "n", enabled: false)
            case "profiles":
                let parent = menu.addItem(withTitle: "New Window", action: nil, keyEquivalent: "")
                let profiles = NSMenu()
                profiles.autoenablesItems = false
                parent.submenu = profiles
                add("Homebrew", to: profiles)
                add("New Window with Profile - Basic", "n", to: profiles)
                self.profiles = profiles.items
            default: add("New Fixture Window", "n")
            }
            add("New Private Window", "N")
        }
        NSApp.mainMenu = main
    }
}

@main enum NewWindowChecks {
    @MainActor static func runFixture(_ kind: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let fixture = Fixture(kind)
        fixture.buildMenu()
        DispatchQueue.main.async {
            print("ready")
            fflush(stdout)
            if kind == "frozen" { Thread.sleep(forTimeInterval: 30) }
        }
        // Never outlive a failed check.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(0) }
        withExtendedLifetime(fixture) { app.run() }
    }

    static func check(_ kind: String) throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--fixture", kind]
        process.standardOutput = pipe
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        var output = ""
        func wait(for text: String) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !output.contains(text), Date() < deadline {
                var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                if poll(&descriptor, 1, 100) > 0 { output += String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self) }
            }
            return output.contains(text)
        }
        func require(_ condition: Bool, _ what: String) {
            guard !condition else { return }
            print("FAIL", kind, what, output)
            process.terminate()
            exit(1)
        }
        require(wait(for: "ready"), "did not start")
        Thread.sleep(forTimeInterval: 0.2)
        let app = NewWindowCommand.App(pid: process.processIdentifier, bundleId: "fixture", name: "Fixture")
        let start = CFAbsoluteTimeGetCurrent()
        let first = NewWindowMenu.press(app, known: nil)
        let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        func presses() -> Int { output.components(separatedBy: "pressed").count - 1 }
        switch kind {
        case "decoy": require(first.0 == .unsupported && first.1 == nil, "\(first)")
        case "disabled": require(first.0 == .failed, "\(first)")
        case "frozen": require(first.0 == .failed && ms < 2500, "\(first) \(ms) ms")
        default:
            let title = ["korean": "새로운 윈도우", "profiles": "New Window with Profile - Basic"][kind] ?? "New Fixture Window"
            require(first.0 == .opened && first.1?.title == title, "\(first)")
            require(wait(for: "pressed \(title)"), "command did not run")
            if kind == "slow" { Thread.sleep(forTimeInterval: 2) }
            Thread.sleep(forTimeInterval: 0.2)
            output = ""
            let second = NewWindowMenu.press(app, known: first.1)
            let next = kind == "profiles" ? "Homebrew" : title
            require(second.0 == .opened && wait(for: "pressed \(next)"), "second use \(second)")
        }
        // Collect anything that arrives late, such as a second press.
        let quiet = Date().addingTimeInterval(0.4)
        while Date() < quiet {
            var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            if poll(&descriptor, 1, 50) > 0 { output += String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self) }
        }
        let expected = ["decoy", "disabled", "frozen"].contains(kind) ? 0 : 1
        require(presses() == expected, "ran \(presses()) times")
        print("PASS", kind, ms, "ms")
    }

    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--fixture" {
            MainActor.assumeIsolated { runFixture(CommandLine.arguments[2]) }
            return
        }
        guard AXIsProcessTrusted() else {
            print("SKIP: this terminal has no Accessibility permission")
            return
        }
        for kind in ["plain", "korean", "profiles", "rebuilt", "slow", "decoy", "disabled", "frozen"] { try check(kind) }
    }
}
