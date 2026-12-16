import AppKit
#if !SCOPE_UI_CHECK
import LiquidScopeCore
#endif

/// The terminal app hosting an agent session, and the session's own TTY.
struct TerminalTarget: Equatable {
    let pid: Int32
    let bundle: String?
    let name: String
    let tty: String?

    var canSelectTab: Bool { tty != nil && TerminalScript.source(for: bundle) != nil }
    var title: String { "Show in \(name)" }
    var help: String {
        canSelectTab ? "Switch to the \(name) tab running this session (⌘J)"
            : "Bring \(name) to the front. LiquidScope can select the exact tab in Ghostty, Terminal and iTerm2 (⌘J)"
    }
}

/// AppleScript that selects the tab whose TTY matches the first argument.
/// The TTY travels as an argument, never as script text.
enum TerminalScript {
    static func source(for bundle: String?) -> String? {
        switch bundle {
        case "com.mitchellh.ghostty":
            return """
            on run argv
              tell application id "com.mitchellh.ghostty"
                focus (first terminal whose tty is (item 1 of argv))
                activate
              end tell
            end run
            """
        case "com.apple.Terminal":
            return """
            on run argv
              tell application id "com.apple.Terminal"
                repeat with w in windows
                  repeat with t in tabs of w
                    if tty of t is (item 1 of argv) then
                      set selected of t to true
                      set index of w to 1
                      activate
                      return
                    end if
                  end repeat
                end repeat
              end tell
              error "No tab uses this terminal" number -1728
            end run
            """
        case "com.googlecode.iterm2":
            return """
            on run argv
              tell application id "com.googlecode.iterm2"
                repeat with w in windows
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is (item 1 of argv) then
                        select w
                        select t
                        select s
                        activate
                        return
                      end if
                    end repeat
                  end repeat
                end repeat
              end tell
              error "No tab uses this terminal" number -1728
            end run
            """
        default:
            return nil
        }
    }

    /// Runs off the main thread, since the first use waits for the
    /// Automation permission prompt. Returns the AppleScript error number.
    static func run(_ source: String, tty: String) async -> Int? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source, tty]
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = FileHandle.nullDevice
            do { try process.run() } catch { return -1 }
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            // osascript reports "… (-1743)" at the end of its message.
            guard let open = text.lastIndex(of: "("), let close = text.lastIndex(of: ")"), open < close,
                  let code = Int(text[text.index(after: open)..<close]) else { return -1 }
            return code
        }.value
    }
}

extension InspectorModel {
    /// The terminal app above a session's outermost process with a terminal.
    /// Cached per session root, so live samples do not repeat the lookup.
    func terminal(for session: UUID) -> TerminalTarget? {
        guard let roots = sessionRoots[session], let first = roots.first else { return nil }
        if let cached = terminalCache[session], cached.root == first { return cached.target }
        var found: TerminalTarget?
        for root in roots.prefix(8) {
            guard let location = TerminalLookup.locate(root) else { continue }
            for pid in location.ancestors {
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                      app.activationPolicy == .regular else { continue }
                let target = TerminalTarget(pid: pid, bundle: app.bundleIdentifier,
                                            name: app.localizedName ?? "Terminal", tty: location.tty(below: pid))
                if found == nil || (found?.tty == nil && target.tty != nil) { found = target }
                break
            }
            if found?.tty != nil { break }
        }
        terminalCache[session] = (first, found)
        return found
    }

    /// Session for ⌘J: the open session view, else the selected process's session.
    var focusedSession: UUID? {
        if case .session(let id) = filter { return id }
        return selected?.origin?.session
    }

    func revealTerminal(for session: UUID) {
        terminalCache[session] = nil
        guard let target = terminal(for: session),
              let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else {
            message = "No terminal app found for this session"
            return
        }
        guard let tty = target.tty, let source = TerminalScript.source(for: target.bundle) else {
            app.activate()
            return
        }
        Task {
            guard let code = await TerminalScript.run(source, tty: tty) else { return }
            app.activate()
            switch code {
            case -1743:
                message = "To select the tab, allow LiquidScope to control \(target.name) in System Settings › Privacy & Security › Automation"
            case -128:
                break
            default:
                message = "Opened \(target.name), but the session's tab was not found"
            }
        }
    }
}
