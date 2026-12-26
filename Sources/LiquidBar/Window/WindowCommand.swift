import CoreGraphics

/// A window command that moves or resizes the focused window. Raw values are the keys used
/// in `Config.windowCommandHotkeys` and by any caller that drives commands by name.
enum WindowCommand: String, CaseIterable, Codable, Sendable {
    case leftHalf = "left_half"
    case rightHalf = "right_half"
    case topHalf = "top_half"
    case bottomHalf = "bottom_half"
    case undo
    case maximize
    case reasonableSize = "reasonable_size"
    case sendLeft = "send_left"
    case sendRight = "send_right"
    // Fixed placements, also driven by name from QuickHUD.
    case leftThird = "left_third"
    case centerThird = "center_third"
    case rightThird = "right_third"
    case leftTwoThirds = "left_two_thirds"
    case rightTwoThirds = "right_two_thirds"
    case topLeftQuarter = "top_left_quarter"
    case topRightQuarter = "top_right_quarter"
    case bottomLeftQuarter = "bottom_left_quarter"
    case bottomRightQuarter = "bottom_right_quarter"
    case firstFourth = "first_fourth"
    case secondFourth = "second_fourth"
    case thirdFourth = "third_fourth"
    case lastFourth = "last_fourth"
    case center

    /// Commands whose repeated presses step through a sequence of frames.
    var cycles: Bool {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .reasonableSize: true
        default: false
        }
    }

    var sendDirection: DisplaySendDirection? {
        switch self {
        case .sendLeft: .left
        case .sendRight: .right
        default: nil
        }
    }
}

/// One hotkey binding. Stored as a list, not a dictionary: the config's snake_case key
/// strategy would also rewrite dictionary keys.
struct WindowCommandHotkey: Codable, Equatable, Sendable {
    var command: WindowCommand
    var shortcut: String

    /// Temporary bindings that do not collide with Raycast's window hotkeys, so both can
    /// run side by side while LiquidBar's commands are tested. Raycast's ⌥⌘ becomes ⌃⌥ and
    /// its ⌃⌥⌘ becomes ⌃⌥⇧.
    static let defaults: [WindowCommandHotkey] = [
        WindowCommandHotkey(command: .undo, shortcut: "ctrl+alt+cmd+z"),
        WindowCommandHotkey(command: .leftHalf, shortcut: "ctrl+alt+left"),
        WindowCommandHotkey(command: .rightHalf, shortcut: "ctrl+alt+right"),
        WindowCommandHotkey(command: .maximize, shortcut: "ctrl+alt+up"),
        WindowCommandHotkey(command: .reasonableSize, shortcut: "ctrl+alt+down"),
        WindowCommandHotkey(command: .topHalf, shortcut: "ctrl+alt+shift+up"),
        WindowCommandHotkey(command: .bottomHalf, shortcut: "ctrl+alt+shift+down"),
        WindowCommandHotkey(command: .sendLeft, shortcut: "ctrl+alt+shift+left"),
        WindowCommandHotkey(command: .sendRight, shortcut: "ctrl+alt+shift+right"),
    ]
}

enum DisplaySendDirection: String, Codable, Sendable {
    case left
    case right
}

/// Pure frame math for window commands. All rects use global top-left coordinates, the
/// same space as `CGDisplayBounds` and the Accessibility position attribute.
enum WindowCommandGeometry {
    /// Width fractions for repeated Left/Right Half presses: ½ → ⅔ → ⅓.
    static let horizontalCycle: [CGFloat] = [1.0 / 2.0, 2.0 / 3.0, 1.0 / 3.0]
    static let reasonableWidthFraction: CGFloat = 0.6
    static let reasonableHeightFraction: CGFloat = 0.7
    /// Edges closer than this to the source area's edge stay on the target's edge.
    static let edgeSnapDistance: CGFloat = 4

    /// The frame for a placement command within `bounds` (the area between the menu bar
    /// and LiquidBar's panel). `repeatIndex` is 0 for a first press, 1 for the second, …
    static func targetFrame(
        for command: WindowCommand,
        in bounds: CGRect,
        repeatIndex: Int,
        original: CGRect? = nil
    ) -> CGRect? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let index = max(0, repeatIndex)
        let rect: CGRect
        switch command {
        case .leftHalf, .rightHalf:
            let fraction = horizontalCycle[index % horizontalCycle.count]
            let width = (bounds.width * fraction).rounded()
            let x = command == .leftHalf ? bounds.minX : bounds.maxX - width
            rect = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        case .topHalf, .bottomHalf:
            // half → right quarter → left quarter → half …
            let height = (bounds.height / 2).rounded()
            let y = command == .topHalf ? bounds.minY : bounds.maxY - height
            let halfWidth = (bounds.width / 2).rounded()
            switch index % 3 {
            case 1:
                rect = CGRect(x: bounds.maxX - halfWidth, y: y, width: halfWidth, height: height)
            case 2:
                rect = CGRect(x: bounds.minX, y: y, width: halfWidth, height: height)
            default:
                rect = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
            }
        case .undo: return nil
        case .maximize:
            rect = index % 2 == 1 ? original ?? bounds : bounds
        case .reasonableSize:
            if index % 3 == 2, let original { return original }
            let center = index % 3 == 1 ? original : nil
            let width = min(bounds.width, center?.width ?? (bounds.width * reasonableWidthFraction).rounded())
            let height = min(bounds.height, center?.height ?? (bounds.height * reasonableHeightFraction).rounded())
            rect = CGRect(
                x: (bounds.midX - width / 2).rounded(),
                y: (bounds.midY - height / 2).rounded(),
                width: width,
                height: height
            )
        case .sendLeft, .sendRight:
            return nil
        case .leftThird, .centerThird, .rightThird:
            let width = (bounds.width / 3).rounded()
            let slot: CGFloat = command == .leftThird ? 0 : command == .centerThird ? 1 : 2
            let x = command == .rightThird ? bounds.maxX - width : bounds.minX + width * slot
            rect = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        case .leftTwoThirds, .rightTwoThirds:
            let width = (bounds.width * 2 / 3).rounded()
            let x = command == .leftTwoThirds ? bounds.minX : bounds.maxX - width
            rect = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        case .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter:
            let width = (bounds.width / 2).rounded()
            let height = (bounds.height / 2).rounded()
            let left = command == .topLeftQuarter || command == .bottomLeftQuarter
            let top = command == .topLeftQuarter || command == .topRightQuarter
            rect = CGRect(
                x: left ? bounds.minX : bounds.maxX - width,
                y: top ? bounds.minY : bounds.maxY - height,
                width: width, height: height)
        case .firstFourth, .secondFourth, .thirdFourth, .lastFourth:
            let width = (bounds.width / 4).rounded()
            let slot: CGFloat =
                command == .firstFourth ? 0 : command == .secondFourth ? 1 : command == .thirdFourth ? 2 : 3
            let x = command == .lastFourth ? bounds.maxX - width : bounds.minX + width * slot
            rect = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
        case .center:
            let frame = original ?? bounds
            let width = min(bounds.width, frame.width)
            let height = min(bounds.height, frame.height)
            rect = CGRect(
                x: (bounds.midX - width / 2).rounded(), y: (bounds.midY - height / 2).rounded(),
                width: width, height: height)
        }
        return rect.integral
    }

    /// Moves `frame` from the `source` area to the `target` area, keeping its position and
    /// size relative to the area. Edges within `edgeSnapDistance` of a source edge land
    /// exactly on the matching target edge, so halves stay halves.
    static func transferredFrame(_ frame: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else {
            return frame
        }
        let x = transferAxis(
            min: frame.minX, length: frame.width,
            sourceMin: source.minX, sourceLength: source.width,
            targetMin: target.minX, targetLength: target.width
        )
        let y = transferAxis(
            min: frame.minY, length: frame.height,
            sourceMin: source.minY, sourceLength: source.height,
            targetMin: target.minY, targetLength: target.height
        )
        return CGRect(x: x.min, y: y.min, width: x.length, height: y.length).integral
    }

    private static func transferAxis(
        min: CGFloat, length: CGFloat,
        sourceMin: CGFloat, sourceLength: CGFloat,
        targetMin: CGFloat, targetLength: CGFloat
    ) -> (min: CGFloat, length: CGFloat) {
        let sourceMax = sourceMin + sourceLength
        let touchesStart = abs(min - sourceMin) <= edgeSnapDistance
        let touchesEnd = abs(min + length - sourceMax) <= edgeSnapDistance
        if touchesStart && touchesEnd {
            return (targetMin, targetLength)
        }
        let scale = targetLength / sourceLength
        let newLength = Swift.min(targetLength, (length * scale).rounded())
        var newMin: CGFloat
        if touchesStart {
            newMin = targetMin
        } else if touchesEnd {
            newMin = targetMin + targetLength - newLength
        } else {
            newMin = (targetMin + (min - sourceMin) * scale).rounded()
        }
        newMin = Swift.max(targetMin, Swift.min(newMin, targetMin + targetLength - newLength))
        return (newMin, newLength)
    }

    /// A new origin for a window that ended up larger than `target` (apps have minimum
    /// sizes) and now sticks out of `area`, or nil when it is fine where it is.
    static func originKeepingOversized(_ achieved: CGRect, target: CGRect, inside area: CGRect) -> CGPoint? {
        var origin = achieved.origin
        if achieved.width > target.width + 1, achieved.maxX > area.maxX + 1 {
            origin.x = max(area.minX, area.maxX - achieved.width)
        }
        if achieved.height > target.height + 1, achieved.maxY > area.maxY + 1 {
            origin.y = max(area.minY, area.maxY - achieved.height)
        }
        return origin == achieved.origin ? nil : origin
    }

    /// Whether two frames are the same for repeat detection. AX reports whole points, but
    /// allow one point of slack for apps that round differently.
    static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1
            && abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }
}
