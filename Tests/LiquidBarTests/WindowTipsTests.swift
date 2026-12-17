import AppKit
import Testing
@testable import LiquidBar

@Suite("Instant tooltips")
@MainActor
struct WindowTipsTests {
    private func window(with views: NSView...) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        views.forEach { window.contentView?.addSubview($0) }
        return window
    }

    @Test func hoveringTakesOverTheToolTipSoAppKitDoesNotShowItsOwn() throws {
        let button = NSButton(frame: NSRect(x: 10, y: 10, width: 100, height: 30))
        button.toolTip = "Explains the button"
        let window = window(with: button)

        let (view, text) = try #require(WindowTips.target(in: window, at: NSPoint(x: 50, y: 25)))
        #expect(view === button)
        #expect(text == "Explains the button")
        #expect(button.toolTip == nil)
        #expect(button.accessibilityHelp() == "Explains the button")
        #expect(WindowTips.target(in: window, at: NSPoint(x: 50, y: 25))?.1 == "Explains the button")
        #expect(WindowTips.target(in: window, at: NSPoint(x: 250, y: 150)) == nil)
    }

    @Test func aViewWithoutATipUsesItsNearestAncestorsTip() throws {
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        row.toolTip = "Row help"
        let inner = NSView(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
        row.addSubview(inner)
        let window = window(with: row)
        let (view, text) = try #require(WindowTips.target(in: window, at: NSPoint(x: 20, y: 20)))
        #expect(view === row)
        #expect(text == "Row help")
    }

    @Test func aNewToolTipReplacesTheOldOneAndClearingRemovesIt() {
        let label = NSTextField(labelWithString: "Status")
        label.frame = NSRect(x: 10, y: 10, width: 100, height: 20)
        label.toolTip = "First"
        let window = window(with: label)
        let point = NSPoint(x: 20, y: 20)
        #expect(WindowTips.target(in: window, at: point)?.1 == "First")
        label.toolTip = "Second"
        #expect(WindowTips.target(in: window, at: point)?.1 == "Second")
        WindowTips.setTip(nil, for: label)
        #expect(WindowTips.target(in: window, at: point) == nil)
        #expect(label.accessibilityHelp() == nil)
    }
}
