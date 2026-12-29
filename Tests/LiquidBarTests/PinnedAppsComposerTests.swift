import AppKit
import Testing
@testable import LiquidBar

@Suite("Pinned apps")
@MainActor
struct PinnedAppsComposerTests {
    private let main = PinnedAppsComposer.Display(id: 1, uuid: "MAIN")
    private let side = PinnedAppsComposer.Display(id: 2, uuid: "SIDE")

    private func shown(_ pins: [PinnedApp], order: [String: [String]] = [:],
                       displays: [PinnedAppsComposer.Display]? = nil) -> [CGDirectDisplayID: [String]] {
        PinnedAppsComposer.placements(pins: pins, order: order, displays: displays ?? [main, side], main: 1)
            .mapValues { $0.map(\.bundleId) }
    }

    @Test func pinsStayOnTheirDisplayAndWaitOnTheMainOne() {
        let pins = [PinnedApp(bundleId: "s", display: "SIDE"), PinnedApp(bundleId: "m", display: "MAIN"),
                    PinnedApp(bundleId: "old"), PinnedApp(bundleId: "all", display: "SIDE", allDisplays: true)]
        #expect(shown(pins) == [1: ["m", "old", "all"], 2: ["s", "all"]])
        #expect(shown(pins, displays: [main]) == [1: ["m", "old", "all", "s"]])
        #expect(shown(pins, displays: [side]) == [2: ["s", "old", "all", "m"]])
        #expect(shown([.init(bundleId: "x", display: "MAIN"), .init(bundleId: "x", display: "SIDE")], displays: [main]) == [1: ["x"]])
    }

    @Test func eachDisplayKeepsItsOwnOrder() {
        let pins = ["a", "b", "c"].map { PinnedApp(bundleId: $0, allDisplays: true) }
        #expect(shown(pins, order: ["SIDE": ["c", "a"]]) == [1: ["a", "b", "c"], 2: ["c", "a", "b"]])
    }

    @Test func menuActionsAndOlderConfigs() throws {
        var config = Config()
        config.pinnedApps = ["a", "b"]
        config.pins = [PinnedApp(bundleId: "b", display: "SIDE", showsLabel: true), PinnedApp(bundleId: "gone")]
        config.validate()
        #expect(config.pins == [PinnedApp(bundleId: "b", display: "SIDE", showsLabel: true), PinnedApp(bundleId: "a")])
        config.pin("a", on: "SIDE")
        config.pin("a", on: "SIDE")
        #expect(config.pins.count == 3 && config.pinnedApps == ["b", "a"])
        config.toggleAllDisplays(of: config.pins[2], from: "SIDE")
        #expect(config.pins.filter { $0.bundleId == "a" } == [PinnedApp(bundleId: "a", display: "SIDE", allDisplays: true)])
        config.toggleAllDisplays(of: config.pins[1], from: "MAIN")
        #expect(config.pins[1] == PinnedApp(bundleId: "a", display: "MAIN"))
        config.toggleLabel(of: config.pins[1])
        config.pinnedAppsSide = .right
        config.pinnedAppOrder = ["MAIN": ["a"]]
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        #expect(try decoder.decode(Config.self, from: encoder.encode(config)) == config)
        config.unpin(config.pins[1])
        #expect(config.pinnedApps == ["b"])
    }

    // MARK: Layout

    private func window(_ id: UInt32) -> TaskbarItem {
        .window(id: WindowId(id), bundleId: "app\(id)", title: "A long window title", appName: "", isHidden: false,
                isMinimized: false, screenId: 1)
    }

    private func pin(_ id: String, label: Bool = false, running: Bool = false) -> TaskbarItem {
        .pinnedApp(bundleId: id, screenId: 1, state: PinState(name: "Name", showsLabel: label, isRunning: running, displayId: 1))
    }

    private func layout(_ windows: Int, side: PinnedAppsSide, pins: [TaskbarItem], width: Float = 1600,
                        position: Position = .bottom) throws -> NativeBarSnapshot {
        let renderer = NativeBarRenderer()
        defer { renderer.shutdown() }
        let vertical = position.isVertical
        renderer.registerPanel(displayId: 1, barWidth: vertical ? 48 : width, barHeight: vertical ? width : 32, scale: 2)
        var config = Config()
        config.taskbarPosition = position
        config.pinnedAppsSide = side
        config.iconsOnly = false
        config.itemSizing = .uniform
        let cpu = TaskbarItem.customText(id: "system.cpu", text: "5%", screenId: 1)
        let items = PinnedAppsComposer.compose(launchers: [], pins: pins, items: (0..<windows).map { window(UInt32($0 + 1)) },
                                               trailing: [cpu], side: side)
        renderer.updateItems(items, config: config, iconCache: IconCache(), displayId: 1)
        return try #require(renderer.snapshot(displayId: 1))
    }

    private func pinRects(_ snapshot: NativeBarSnapshot) -> [NSRect] { snapshot.items.filter(\.item.isPin).map(\.rect) }

    @Test func pinsNeverMoveWhenWindowsChange() throws {
        for side in PinnedAppsSide.allCases {
            let pins = [pin("a"), pin("b", label: true), pin("c", running: true)]
            let first = pinRects(try layout(0, side: side, pins: pins))
            for count in [1, 4, 7] { #expect(pinRects(try layout(count, side: side, pins: pins)) == first) }
        }
    }

    @Test func pinsSitAtTheChosenEnd() throws {
        let left = try layout(3, side: .left, pins: [pin("a"), pin("b")])
        #expect(left.items.first?.item.isPin == true && left.items[0].rect.minX < 20)
        #expect(left.items[2].rect.minX >= left.items[1].rect.maxX)
        let right = try layout(3, side: .right, pins: [pin("a"), pin("b")])
        let cpu = try #require(right.items.last?.rect), last = pinRects(right)[1]
        #expect(last.maxX <= cpu.minX && cpu.minX - last.maxX < 12)
        #expect(right.items[0].rect.minX < 20)
        let bottom = try layout(3, side: .right, pins: [pin("a")], position: .left)
        #expect(bottom.items.last!.rect.maxY > 1580 && bottom.items[0].rect.minY < 20)
    }

    @Test func labelsAndRunningMark() throws {
        let bar = try layout(2, side: .left, pins: [pin("a"), pin("b", label: true), pin("c", running: true)])
        #expect(bar.items.prefix(3).map(\.title) == ["", "Name", ""])
        #expect(bar.items[1].rect.width > bar.items[0].rect.width)
        let marks = bar.decorations.filter { if case .pin = $0.kind { return true } else { return false } }
        #expect(marks.map(\.itemIndex) == [2])
        #expect(pin("a").displayTitle(iconsOnly: false) == "Name", "the hover label")
        // Full bar: every pin stays, and the label gives way to its icon.
        let full = try layout(14, side: .left, pins: [pin("a"), pin("b", label: true)], width: 500)
        #expect(pinRects(full).count == 2 && full.items[1].title.isEmpty)
    }

    @Test func labelsFitTheirTextField() throws {
        for name in ["Slack", "Calendar", "Visual Studio"] {
            let item = TaskbarItem.pinnedApp(bundleId: "a", screenId: 1, state: PinState(name: name, showsLabel: true, displayId: 1))
            let bar = try layout(5, side: .left, pins: [item])
            let field = NSTextField(labelWithString: name)
            field.font = .systemFont(ofSize: CGFloat(Config().fontSize), weight: .medium)
            #expect(bar.items[0].titleRect.width >= field.intrinsicContentSize.width, "\(name) is cut off")
        }
    }

    @Test func badgesAreShortAndStayOnTheirPin() throws {
        #expect(["7", "99", "100", "1,204", "•", "New"].map(DockBadgeReader.shortText) == ["7", "99", "99+", "99+", "", ""])
        let badged = TaskbarItem.pinnedApp(bundleId: "a", screenId: 1, state: PinState(name: "A", isRunning: true, displayId: 1, badge: "99+"))
        let bar = try layout(3, side: .left, pins: [badged, pin("b")])
        let badge = try #require(bar.nativeTextItems.first { $0.badgeFontSize != nil })
        #expect(bar.nativeTextItems.filter { $0.badgeFontSize != nil }.count == 1 && badge.title == "99+")
        #expect(CGFloat(badge.x) >= bar.items[0].rect.minX && CGFloat(badge.x + badge.maxWidth) <= bar.items[0].rect.maxX)
        #expect(pinRects(bar) == pinRects(try layout(3, side: .left, pins: [pin("a"), pin("b")])), "a badge moves nothing")
        let dotted = TaskbarItem.pinnedApp(bundleId: "a", screenId: 1, state: PinState(name: "A", isRunning: true, displayId: 1, badge: ""))
        let dotBar = try layout(3, side: .left, pins: [dotted])
        let dot = try #require(dotBar.nativeTextItems.first { $0.badgeFontSize != nil })
        #expect(CGFloat(dot.x) < dotBar.items[0].iconRect.maxX, "a dot touches its icon")
    }

    @Test func badgeDigitsAreCentered() throws {
        let scale = 8
        for text in ["1", "3", "13", "88", "99+"] {
            let cell = TaskbarTextFieldCell(textCell: text)
            cell.font = .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
            cell.badgeColor = .red
            let size = NSSize(width: 26, height: 13)
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
            context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            cell.draw(withFrame: NSRect(origin: .zero, size: size), in: NSView())
            NSGraphicsContext.restoreGraphicsState()
            var xs: [Int] = [], ys: [Int] = []
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.9, color.blueComponent > 0.5 { xs.append(x); ys.append(y) }
                }
            }
            let left = try #require(xs.min()), right = try #require(xs.max()), top = try #require(ys.min()), bottom = try #require(ys.max())
            #expect(abs(Double(left + right + 1) / 2 / Double(scale) - 13) < 0.2, "\(text) is off sideways")
            #expect(abs(Double(top + bottom + 1) / 2 / Double(scale) - 6.5) < 0.2, "\(text) is off vertically")
        }
    }

    @Test func aLineSetsPinsApartFromWindows() throws {
        func lines(_ bar: NativeBarSnapshot) -> [NSRect] { bar.decorations.filter { $0.kind == .separator }.map(\.rect) }
        let left = try layout(2, side: .left, pins: [pin("a"), pin("b")])
        #expect(lines(left).count == 1)
        #expect(lines(left)[0].minX > left.items[1].rect.maxX && lines(left)[0].maxX < left.items[2].rect.minX)
        let right = try layout(2, side: .right, pins: [pin("a"), pin("b")])
        #expect(lines(right).count == 1 && lines(right)[0].maxX < pinRects(right)[0].minX)
        #expect(lines(try layout(0, side: .left, pins: [pin("a")])).isEmpty, "nothing to set apart")
        #expect(lines(try layout(3, side: .left, pins: [])).isEmpty)
    }

    // MARK: Windows

    private func safari(_ id: UInt32, screen: UInt32 = 1) -> TaskbarItem {
        .window(id: WindowId(id), bundleId: "safari", title: "Page \(id)", appName: "Safari", isHidden: false,
                isMinimized: false, screenId: screen)
    }

    /// What one bar shows: the held window (or nil for the plain pin), then the others.
    private func bar(_ windows: [TaskbarItem], held: inout PinnedAppsComposer.Held, display: UInt32 = 1,
                     mode: WindowDisplayMode = .perDisplay) -> (pin: UInt32?, others: [UInt32]) {
        func ids(_ items: [TaskbarItem]) -> [UInt32] {
            items.compactMap { if case .window(let id, _, _, _, _, _, _, _) = $0 { return id.raw } else { return nil } }
        }
        let pins = PinnedAppsComposer.holdWindows(pins: [pin("safari", running: true)], items: windows,
                                                  anyDisplay: mode == .allWindows, held: &held)
        let all = PinnedAppsComposer.compose(launchers: [], pins: pins, items: windows, trailing: [], side: .left)
        let shown = PanelManager.items(all, for: display, mode: mode)
        return (ids(shown.filter(\.isPin)).first, ids(shown.filter { !$0.isPin }))
    }

    @Test func aPinHoldsOneWindowAndLeavesTheOthersInTheBar() {
        var held = PinnedAppsComposer.Held()
        #expect(bar([window(9)], held: &held) == (nil, [9]))
        #expect(bar([window(9), safari(1)], held: &held) == (1, [9]))
        #expect(bar([safari(2), window(9), safari(1), safari(3)], held: &held) == (1, [2, 9, 3]), "keeps its window")
        #expect(bar([safari(2), window(9), safari(3)], held: &held) == (2, [9, 3]), "takes the next when it closes")
        #expect(bar([window(9)], held: &held) == (nil, [9]))
        #expect(bar([safari(5, screen: 2)], held: &held) == (nil, []), "a window on another display")
    }

    @Test func aPinFindsItsWindowAfterTabsAndDesktops() {
        var held = PinnedAppsComposer.Held()
        #expect(bar([safari(1), safari(2)], held: &held).pin == 1)
        PinnedAppsComposer.follow(shown: 7, hidden: 1, in: &held)
        #expect(bar([safari(2), safari(7)], held: &held) == (7, [2]), "a new front tab")
        #expect(bar([safari(4)], held: &held).pin == 4, "another desktop")
        #expect(bar([safari(2), safari(7)], held: &held) == (7, [2]), "and back")
    }

    @Test func onEveryDisplayTheWindowIsListedOnce() {
        var held = PinnedAppsComposer.Held()
        #expect(bar([safari(1, screen: 2), safari(2)], held: &held, mode: .allWindows) == (1, [2]))
        #expect(bar([safari(1, screen: 2), safari(2)], held: &held, display: 2, mode: .allWindows) == (nil, [1, 2]))
    }

    @Test func aGroupedAppIsHeldWhole() {
        var held = PinnedAppsComposer.Held()
        let group = TaskbarItem.appGroup(bundleId: "safari", appName: "Safari", windowCount: 2, windows: [WindowId(1), WindowId(2)],
                                         isHidden: false, isMinimized: false, screenId: 1)
        let pins = PinnedAppsComposer.holdWindows(pins: [pin("safari")], items: [group], anyDisplay: false, held: &held)
        let shown = PanelManager.items(pins + [group], for: 1, mode: .perDisplay)
        #expect(shown.count == 1 && shown[0].isPin)
    }

    @Test func openingWindowsNeverMovesOrResizesPins() throws {
        for label in [false, true] {
            let closed = [pin("safari", label: label), pin("b")]
            var held = PinnedAppsComposer.Held()
            let open = PinnedAppsComposer.holdWindows(pins: closed, items: [safari(1)], anyDisplay: false, held: &held)
            let before = try layout(3, side: .left, pins: closed), after = try layout(3, side: .left, pins: open)
            #expect(pinRects(before) == pinRects(after))
            #expect(after.items[0].title == (label ? "Page 1" : ""))
            #expect(before.items.map(\.identity) == after.items.map(\.identity), "the tile is reused")
        }
    }

    @Test func dragsStayOnTheirSide() {
        let items = [window(1), window(2), pin("a"), pin("b"), .customText(id: "system.cpu", text: "", screenId: 1)]
        #expect(NativeBarRenderer.dragLane(of: 0, items: items) == 0..<2)
        #expect(NativeBarRenderer.dragLane(of: 3, items: items) == 2..<4)
        #expect(NativeBarRenderer.dragLane(of: 4, items: items) == 4..<5)
        #expect(NativeBarRenderer.dragLane(of: 0, items: [window(1)]) == nil)
    }
}
