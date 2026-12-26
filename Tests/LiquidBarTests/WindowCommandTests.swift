import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import Testing
@testable import LiquidBar

@Suite("Window Commands")
struct WindowCommandTests {
    // Main QHD with the menu bar (25 pt) and a 32 pt bottom bar reserved.
    private let bounds = CGRect(x: 0, y: 25, width: 2560, height: 1383)

    // MARK: Snapping

    @Test func leftAndRightHalfCycleHalfTwoThirdsThird() {
        let widths = (0..<4).map {
            WindowCommandGeometry.targetFrame(for: .leftHalf, in: bounds, repeatIndex: $0)?.width
        }
        #expect(widths == [1280, 1707, 853, 1280])

        let right = WindowCommandGeometry.targetFrame(for: .rightHalf, in: bounds, repeatIndex: 1)
        #expect(right == CGRect(x: 853, y: 25, width: 1707, height: 1383))
    }

    @Test func halvesStayAboveTheBar() {
        let left = WindowCommandGeometry.targetFrame(for: .leftHalf, in: bounds, repeatIndex: 0)
        #expect(left?.maxY == bounds.maxY)
        #expect(left?.minY == bounds.minY)
    }

    @Test func topHalfCyclesHalfThenRightQuarterThenLeftQuarter() {
        let frames = (0..<4).map {
            WindowCommandGeometry.targetFrame(for: .topHalf, in: bounds, repeatIndex: $0)
        }
        #expect(frames[0] == CGRect(x: 0, y: 25, width: 2560, height: 692))
        #expect(frames[1] == CGRect(x: 1280, y: 25, width: 1280, height: 692))
        #expect(frames[2] == CGRect(x: 0, y: 25, width: 1280, height: 692))
        #expect(frames[3] == frames[0])
    }

    @Test func bottomHalfCyclesBottomQuarters() {
        let half = WindowCommandGeometry.targetFrame(for: .bottomHalf, in: bounds, repeatIndex: 0)
        let rightQuarter = WindowCommandGeometry.targetFrame(for: .bottomHalf, in: bounds, repeatIndex: 1)
        let leftQuarter = WindowCommandGeometry.targetFrame(for: .bottomHalf, in: bounds, repeatIndex: 2)
        #expect(half == CGRect(x: 0, y: 716, width: 2560, height: 692))
        #expect(rightQuarter == CGRect(x: 1280, y: 716, width: 1280, height: 692))
        #expect(leftQuarter == CGRect(x: 0, y: 716, width: 1280, height: 692))
    }

    @Test func maximizeFillsPlacementBoundsAndReasonableSizeIsCentered() {
        #expect(WindowCommandGeometry.targetFrame(for: .maximize, in: bounds, repeatIndex: 0) == bounds)
        let reasonable = WindowCommandGeometry.targetFrame(for: .reasonableSize, in: bounds, repeatIndex: 0)
        #expect(reasonable == CGRect(x: 512, y: 233, width: 1536, height: 968))
    }

    @Test func repeatCountsOnlyForSameCommandWindowAndFrame() {
        let window = AXUIElementCreateApplication(1)
        let other = AXUIElementCreateApplication(2)
        let frame = CGRect(x: 0, y: 25, width: 1280, height: 1383)
        let last = WindowCommandService.LastAction(command: .leftHalf, element: window, frame: frame, target: frame, repeatIndex: 0)

        #expect(WindowCommandService.repeatIndex(for: .leftHalf, element: window, currentFrame: frame, lastAction: last) == 1)
        // The window was moved or resized since: start over.
        #expect(WindowCommandService.repeatIndex(
            for: .leftHalf, element: window,
            currentFrame: frame.offsetBy(dx: 0, dy: 10), lastAction: last
        ) == 0)
        #expect(WindowCommandService.repeatIndex(for: .rightHalf, element: window, currentFrame: frame, lastAction: last) == 0)
        #expect(WindowCommandService.repeatIndex(for: .leftHalf, element: other, currentFrame: frame, lastAction: last) == 0)
        #expect(WindowCommandService.repeatIndex(for: .leftHalf, element: window, currentFrame: frame, lastAction: nil) == 0)
    }

    @Test func repeatCountsWhenAnAppResizesAfterAnswering() {
        let window = AXUIElementCreateApplication(1)
        let before = CGRect(x: 300, y: 100, width: 900, height: 700)
        let target = CGRect(x: 0, y: 25, width: 1280, height: 1383)
        // The app still reported its old frame right after the first press.
        let last = WindowCommandService.LastAction(command: .leftHalf, element: window, frame: before, target: target, repeatIndex: 0)
        #expect(WindowCommandService.repeatIndex(for: .leftHalf, element: window, currentFrame: target, lastAction: last) == 1)
    }

    @Test func oversizedWindowStaysOnItsDisplay() {
        let area = CGRect(x: 0, y: 25, width: 1000, height: 735)
        let right = CGRect(x: 667, y: 25, width: 333, height: 735)
        // The app refuses to be narrower than 500 pt.
        #expect(WindowCommandGeometry.originKeepingOversized(
            CGRect(x: 667, y: 25, width: 500, height: 735), target: right, inside: area) == CGPoint(x: 500, y: 25))
        #expect(WindowCommandGeometry.originKeepingOversized(right, target: right, inside: area) == nil)
        // Oversized but still inside, or wider than the whole area.
        #expect(WindowCommandGeometry.originKeepingOversized(
            CGRect(x: 0, y: 25, width: 500, height: 735), target: CGRect(x: 0, y: 25, width: 333, height: 735), inside: area) == nil)
        #expect(WindowCommandGeometry.originKeepingOversized(
            CGRect(x: 667, y: 25, width: 1200, height: 735), target: right, inside: area) == CGPoint(x: 0, y: 25))
    }

    // MARK: Moving between displays

    @Test func leftHalfStaysLeftHalfOnASmallerDisplay() {
        let laptop = CGRect(x: 425, y: 1478, width: 1710, height: 1042)
        let moved = WindowCommandGeometry.transferredFrame(
            CGRect(x: 0, y: 25, width: 1280, height: 1383),
            from: bounds,
            to: laptop
        )
        #expect(moved == CGRect(x: 425, y: 1478, width: 855, height: 1042))
    }

    @Test func floatingWindowKeepsRelativePositionAndSize() {
        let target = CGRect(x: -2560, y: 25, width: 1280, height: 700)
        let source = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        let moved = WindowCommandGeometry.transferredFrame(
            CGRect(x: 640, y: 350, width: 1280, height: 700),
            from: source,
            to: target
        )
        #expect(moved == CGRect(x: -2240, y: 200, width: 640, height: 350))
    }

    // MARK: Display numbering

    private func display(
        _ id: CGDirectDisplayID,
        uuid: String,
        frame: CGRect,
        builtin: Bool = false,
        main: Bool = false,
        model: UInt32 = 0x5B9A
    ) -> DisplayDescriptor {
        DisplayDescriptor(
            displayId: id,
            uuid: uuid,
            name: builtin ? "Built-in" : "LG QHD",
            vendor: builtin ? 0x610 : 0x1E6D,
            model: builtin ? 0xA041 : model,
            serial: 0,
            frame: frame,
            isBuiltin: builtin,
            isMain: main
        )
    }

    // Example desk: main LG above the MacBook, a second LG to its left.
    private var desk: [DisplayDescriptor] {
        [
            display(1, uuid: "main-uuid", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), main: true),
            display(2, uuid: "left-uuid", frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440)),
            display(3, uuid: "laptop-uuid", frame: CGRect(x: 425, y: 1440, width: 1710, height: 1112), builtin: true),
        ]
    }

    @Test func defaultNumbersPutMainFirstThenLeftToRight() {
        let numbers = DisplayNumbering.resolveNumbers(displays: desk, assignments: [])
        #expect(numbers == [1: 1, 2: 2, 3: 3])
    }

    @Test func identicalMonitorsKeepTheirNumbersWhenMacOSSwapsTheirUUIDs() {
        let saved = DisplayNumbering.assignments(displays: desk, numbers: [1: 1, 2: 2, 3: 3])
        let swapped = [
            display(11, uuid: "left-uuid", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), main: true),
            display(12, uuid: "main-uuid", frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440)),
            display(13, uuid: "laptop-uuid", frame: CGRect(x: 425, y: 1440, width: 1710, height: 1112), builtin: true),
        ]
        let numbers = DisplayNumbering.resolveNumbers(displays: swapped, assignments: saved)
        #expect(numbers == [11: 1, 12: 2, 13: 3])
    }

    @Test func identicalMonitorsKeepTheirNumbersWithNewUUIDs() {
        let saved = DisplayNumbering.assignments(displays: desk, numbers: [1: 1, 2: 2, 3: 3])
        let reminted = [
            display(21, uuid: "new-a", frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440)),
            display(22, uuid: "new-b", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), main: true),
            display(23, uuid: "laptop-uuid", frame: CGRect(x: 425, y: 1440, width: 1710, height: 1112), builtin: true),
        ]
        let numbers = DisplayNumbering.resolveNumbers(displays: reminted, assignments: saved)
        #expect(numbers == [21: 2, 22: 1, 23: 3])
    }

    @Test func unknownDisplayDoesNotTakeANumberSavedForAnotherDisplay() {
        let saved = DisplayNumbering.assignments(displays: desk, numbers: [1: 1, 2: 2, 3: 3])
        let office = [
            display(3, uuid: "laptop-uuid", frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), builtin: true, main: true),
            display(40, uuid: "office", frame: CGRect(x: 1710, y: 0, width: 3840, height: 2160), model: 0x7777),
        ]
        let numbers = DisplayNumbering.resolveNumbers(displays: office, assignments: saved)
        #expect(numbers[3] == 3)
        #expect(numbers[40] == 4)
    }

    @Test func sendRulesFollowExampleLoop() {
        let numbers: [CGDirectDisplayID: Int] = [1: 1, 2: 2, 3: 3]
        let rules = [
            DisplaySendRule(number: 1, left: 2, right: 3),
            DisplaySendRule(number: 2, left: 3, right: 1),
            DisplaySendRule(number: 3, left: 2, right: 1),
        ]
        func send(_ id: CGDirectDisplayID, _ direction: DisplaySendDirection) -> CGDirectDisplayID? {
            DisplayNumbering.sendTarget(from: id, direction: direction, displays: desk, numbers: numbers, rules: rules)
        }
        #expect(send(1, .left) == 2)
        #expect(send(1, .right) == 3)
        #expect(send(3, .left) == 2)
        #expect(send(3, .right) == 1)
        #expect(send(2, .left) == 3)
        #expect(send(2, .right) == 1)
    }

    @Test func missingRuleFallsBackToPositionOrderWithWrapAround() {
        let numbers: [CGDirectDisplayID: Int] = [1: 1, 2: 2, 3: 3]
        // Centres from left to right: left LG (2), main (1), laptop (3).
        #expect(DisplayNumbering.sendTarget(from: 2, direction: .left, displays: desk, numbers: numbers, rules: []) == 3)
        #expect(DisplayNumbering.sendTarget(from: 2, direction: .right, displays: desk, numbers: numbers, rules: []) == 1)
        #expect(DisplayNumbering.sendTarget(from: 1, direction: .right, displays: desk, numbers: numbers, rules: []) == 3)
        // A rule pointing at a disconnected display falls back too.
        let rules = [DisplaySendRule(number: 1, left: 9, right: nil)]
        #expect(DisplayNumbering.sendTarget(from: 1, direction: .left, displays: desk, numbers: numbers, rules: rules) == 2)
    }

    @Test func singleDisplayHasNoSendTarget() {
        let laptopOnly = [desk[2]]
        #expect(DisplayNumbering.sendTarget(from: 3, direction: .left, displays: laptopOnly, numbers: [3: 3], rules: []) == nil)
    }

    @Test func windowIsAssignedToTheDisplayHoldingMostOfIt() {
        let frame = CGRect(x: -200, y: 100, width: 1000, height: 600)
        #expect(DisplayNumbering.displayContaining(frame, displays: desk)?.displayId == 1)
    }

    // MARK: Config and hotkeys

    @Test func defaultHotkeysAllParseAndAvoidRaycastsBindings() {
        let bindings = WindowCommandService.bindings(from: WindowCommandHotkey.defaults)
        // Every default parses and none is dropped as a duplicate.
        #expect(bindings.count == WindowCommandHotkey.defaults.count)
        // Halves, undo, maximize, reasonable size and sends have keys. Thirds,
        // quarters, fourths and center are driven by name and have none.
        let bound = Set(WindowCommandHotkey.defaults.map(\.command))
        let core: Set<WindowCommand> = [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .undo,
                                        .maximize, .reasonableSize, .sendLeft, .sendRight]
        #expect(bound == core)
        let raycast = ["alt+cmd+left", "ctrl+alt+cmd+left"].compactMap(HotkeyShortcut.parse)
        for binding in bindings {
            #expect(!raycast.contains(binding.shortcut))
            #expect(binding.shortcut.modifiers & UInt32(controlKey) != 0)
        }
    }

    @Test func duplicateAndInvalidHotkeysAreSkipped() {
        let bindings = WindowCommandService.bindings(from: [
            WindowCommandHotkey(command: .leftHalf, shortcut: "ctrl+alt+left"),
            WindowCommandHotkey(command: .leftHalf, shortcut: "ctrl+alt+h"),
            WindowCommandHotkey(command: .maximize, shortcut: "not-a-key"),
        ])
        #expect(bindings.map(\.name) == ["left_half"])
    }

    @Test func configRoundTripsWindowCommandSettings() throws {
        var config = Config()
        config.windowCommandsEnabled = true
        config.displaySendRules = [DisplaySendRule(number: 1, left: 2, right: 3)]
        config.displayNumberAssignments = DisplayNumbering.assignments(displays: desk, numbers: [1: 1, 2: 2, 3: 3])

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(config)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"window_command_hotkeys\""))
        #expect(text.contains("\"left_half\""))

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(Config.self, from: data)
        #expect(decoded.windowCommandsEnabled)
        #expect(decoded.windowCommandHotkeys == WindowCommandHotkey.defaults)
        #expect(decoded.displaySendRules == config.displaySendRules)
        #expect(decoded.displayNumberAssignments == config.displayNumberAssignments)
    }

    @Test func olderConfigWithoutWindowCommandsDecodesWithDefaults() throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var object = try JSONSerialization.jsonObject(with: encoder.encode(Config())) as! [String: Any]
        for key in ["window_commands_enabled", "window_command_hotkeys", "display_number_assignments", "display_send_rules"] {
            object.removeValue(forKey: key)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!decoded.windowCommandsEnabled)
        #expect(decoded.windowCommandHotkeys == WindowCommandHotkey.defaults)
        #expect(decoded.displaySendRules.isEmpty)
    }

    @Test func shortcutsDisplayAsMacSymbols() {
        #expect(SettingsWindowController.displayShortcut("ctrl+alt+shift+left") == "⌃⌥⇧←")
        #expect(SettingsWindowController.displayShortcut("ctrl+alt+up") == "⌃⌥↑")
    }
}

@Suite("Display numbering settings")
struct DisplayNumberingSettingsTests {
    @Test func numberingIsSavedOnlyAfterTheUserEditsItAndNumbersAreUnique() {
        #expect(!SettingsWindowController.shouldSaveDisplayNumbering(edited: false, numbers: [1, 2, 3]))
        #expect(SettingsWindowController.shouldSaveDisplayNumbering(edited: true, numbers: [1, 2, 3]))
        #expect(!SettingsWindowController.shouldSaveDisplayNumbering(edited: true, numbers: [1, 1, 3]))
        #expect(!SettingsWindowController.shouldSaveDisplayNumbering(edited: true, numbers: []))
    }
}
