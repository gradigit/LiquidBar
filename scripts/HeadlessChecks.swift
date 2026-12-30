import AppKit

/// Standalone checks using synthetic inventory and intercepted thumbnail requests.
@main
enum HeadlessChecks {
    typealias Service = WindowThumbnailService

    @MainActor static func checkWorkspaces() throws {
        let area = CGRect(x: -1920, y: 25, width: 1920, height: 1000)
        let original = CGRect(x: -1600, y: 75, width: 800, height: 500)
        func target(_ command: WindowCommand, _ index: Int) -> CGRect? {
            WindowCommandGeometry.targetFrame(for: command, in: area, repeatIndex: index, original: original)
        }
        precondition(target(.maximize, 0) == area && target(.maximize, 1) == original && target(.maximize, 2) == area)
        precondition(target(.reasonableSize, 0)?.size == CGSize(width: 1152, height: 700))
        precondition(target(.reasonableSize, 1) == CGRect(x: -1360, y: 275, width: 800, height: 500))
        precondition(target(.reasonableSize, 2) == original && target(.reasonableSize, 3) == target(.reasonableSize, 0))
        // Placements added for QuickHUD have no default hotkey; every default binds.
        precondition(WindowCommandService.bindings(from: WindowCommandHotkey.defaults).count == WindowCommandHotkey.defaults.count)
        let third = (area.width / 3).rounded(), quarter = (area.width / 4).rounded()
        precondition(target(.leftThird, 0)?.width == third && target(.leftThird, 0)?.minX == area.minX)
        precondition(target(.centerThird, 0)?.minX == area.minX + third)
        precondition(target(.rightThird, 0)?.maxX == area.maxX)
        precondition(target(.leftTwoThirds, 0)?.width == (area.width * 2 / 3).rounded())
        precondition(target(.bottomRightQuarter, 0)?.maxX == area.maxX && target(.bottomRightQuarter, 0)?.maxY == area.maxY)
        precondition(target(.lastFourth, 0)?.width == quarter && target(.lastFourth, 0)?.maxX == area.maxX)
        precondition(target(.center, 0)?.size == original.size && target(.center, 0)?.midX == area.midX.rounded())
        print("PASS thirds, quarters, fourths and center placements")
        precondition(!ZoneDragController.moved(original, original))
        precondition(!ZoneDragController.moved(original, original.insetBy(dx: 15, dy: 0)))
        precondition(ZoneDragController.moved(original, original.offsetBy(dx: 5, dy: 0)))
        var library = WorkspaceLibrary()
        library.selected = 1
        let layout = library.layouts[1]
        precondition(layout.valid)
        let frames = layout.frames(in: area, padded: true)
        precondition(frames[1].minX - frames[0].maxX == 8 && frames[2].minY - frames[1].maxY == 8)
        precondition(area.maxX - frames[2].maxX == 8 && area.maxY - frames[2].maxY == 8)
        precondition(layout.frames(in: area, padded: false)[1].size == CGSize(width: 384, height: 500))
        library.showBadge = false
        try checkZoneModel(area: area)

        // Replay the real event handler: no monitors, panels or application windows.
        var drops = [(CGRect, CGRect)]()
        let controller = ZoneDragController(bounds: { [:] }) { _, _, origin, target in drops.append((origin, target)) }
        controller.presentsOverlay = false
        controller.testRegion = area
        controller.useLibrary(library)
        controller.resolveElement = { _, _, _ in AXUIElementCreateApplication(getpid()) }
        func replay(window: CGRect, moves: [(CGPoint, NSEvent.ModifierFlags)], movesWindow: Bool = true,
                    resizes: Bool = false) {
            var current = window
            let press = CGPoint(x: window.midX, y: window.minY + 10)
            controller.windowAt = { _ in (42, 7, current) }
            controller.boundsOf = { _ in current }
            controller.handle(.down, at: press, flags: moves.first?.1 ?? [])
            for (point, flags) in moves {
                if movesWindow { current = window.offsetBy(dx: point.x - press.x, dy: point.y - press.y) }
                if resizes { current = window.insetBy(dx: -20, dy: 0) }
                controller.handle(.dragged, at: point, flags: flags)
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            controller.handle(.up, at: moves.last!.0, flags: moves.last!.1)
        }
        let zone2 = CGPoint(x: frames[2].midX, y: frames[2].midY)
        let zone0 = CGPoint(x: frames[0].midX, y: frames[0].midY)
        let start = CGPoint(x: original.midX, y: original.minY + 10)
        func path(_ to: CGPoint, _ flags: NSEvent.ModifierFlags) -> [(CGPoint, NSEvent.ModifierFlags)] {
            [(CGPoint(x: start.x + 6, y: start.y + 4), flags), (CGPoint(x: start.x + 40, y: start.y + 30), flags),
             ((start + to) / 2, flags), (to, flags)]
        }
        replay(window: original, moves: path(zone2, .shift))
        precondition(drops.count == 1 && drops[0].1 == frames[2], "shift drop \(drops)")
        precondition(drops[0].0 == original, "undo keeps the frame from before the press")
        replay(window: original, moves: path(zone2, []))                      // no Shift: no snap
        replay(window: original, moves: path(zone2, .shift), movesWindow: false) // text selection
        replay(window: original, moves: path(zone2, .shift), resizes: true)      // edge resize
        precondition(drops.count == 1)
        // A tiled window returns to its own size as the drag starts, then moves as usual.
        var tiled = original.insetBy(dx: -120, dy: -60)
        let grab = CGPoint(x: original.midX, y: original.minY + 10)
        controller.windowAt = { _ in (42, 7, tiled) }
        controller.boundsOf = { _ in tiled }
        controller.handle(.down, at: grab, flags: .shift)
        for (point, flags) in path(zone2, .shift) {
            controller.handle(.dragged, at: point, flags: flags)
            tiled = original.offsetBy(dx: point.x - grab.x, dy: point.y - grab.y)
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        controller.handle(.dragged, at: zone2, flags: .shift)
        controller.handle(.up, at: zone2, flags: .shift)
        precondition(drops.count == 2 && drops[1].1 == frames[2], "untiled drop \(drops)")
        drops.removeLast()
        // Shift pressed only after the drag began still snaps.
        replay(window: original, moves: [(CGPoint(x: start.x + 30, y: start.y), []),
                                         (CGPoint(x: start.x + 60, y: start.y + 20), .shift),
                                         (CGPoint(x: start.x + 70, y: start.y + 25), .shift), (zone2, .shift)])
        precondition(drops.count == 2 && drops[1].1 == frames[2])
        // Shift+Control spans from the anchor zone to the current zone.
        var spanMoves = path(zone0, .shift)
        let both: NSEvent.ModifierFlags = [.shift, .control]
        let middle: CGPoint = (zone0 + zone2) / 2
        spanMoves.append((zone0, both))
        spanMoves.append((middle, both))
        spanMoves.append((zone2, both))
        replay(window: original, moves: spanMoves)
        let everything = frames.reduce(frames[0]) { $0.union($1) }
        precondition(drops.count == 3 && drops[2].1 == everything, "span \(drops[2].1) vs \(everything)")
        // Near the shared border both zones are returned without Control.
        let border = CGPoint(x: (frames[0].maxX + frames[1].minX) / 2, y: frames[1].midY)
        replay(window: original, moves: path(border, .shift))
        precondition(drops.count == 4 && drops[3].1 == frames[0].union(frames[1]), "border span \(drops[3].1)")
        print("PASS Shift-drag events: late Shift, cancel, text selection, resize, Ctrl span and border span")
        // Saving a layout never turns zones on, and undo skips frames on missing displays.
        try controller.apply(library)
        precondition(!controller.isActive, "apply restarted a stopped zone controller")
        precondition(WindowCommandService.isRestorable(original, on: [area]))
        precondition(!WindowCommandService.isRestorable(CGRect(x: 5_000, y: 0, width: 400, height: 300), on: [area]))
        // Click indices: every display sees only its own workspace badge.
        let mixed: [TaskbarItem] = [
            .customText(id: "workspace.1", text: "1/2", screenId: 1),
            .customText(id: "workspace.2", text: "1/1", screenId: 2),
            .window(id: WindowId(9), bundleId: "com.example", title: "T", appName: "A",
                    isHidden: false, isMinimized: false, screenId: 2),
        ]
        let onOne = PanelManager.items(mixed, for: 1, mode: .allWindows)
        precondition(onOne.count == 2 && onOne.first?.screenId == 1, "badge filter \(onOne)")
        print("PASS zone apply stays stopped, undo skips missing displays, per-display badge filter")
        func slot(_ id: UInt32) -> WorkspaceSlot {
            WorkspaceSlot(pid: 100, bundleId: "sample", windowId: id, title: "sensitive", frame: original,
                          displayUUID: "screen", displayFrame: area)
        }
        let saved = slot(1).identified(by: slot(1))
        precondition(saved.title.isEmpty)
        precondition(WorkspaceSlot.matches([saved], live: [slot(2), slot(3)], exactOnly: false).isEmpty)
        precondition(WorkspaceSlot.matches([saved], live: [slot(2)], exactOnly: true).isEmpty)
        precondition(WorkspaceSlot.matches([saved], live: [slot(2)], exactOnly: false).first?.target.windowId == 2)
        library.layouts[1].windows = [saved]
        precondition(getenv("LIQUIDBAR_CONFIG_DIR") != nil)
        try library.save()
        let loaded = try WorkspaceLibrary.load()
        precondition(loaded.layouts == library.layouts && loaded.selected == 1)
        print("PASS: window cycles, Shift-drag movement, zones, workspace identity and persistence")
    }

    static func checkZoneModel(area: CGRect) throws {
        typealias E = ZoneEditing
        // Migration from the 10×10 cell grid, and a cell copy for older builds.
        let legacy = Data(#"{"name":"Old","cells":[[[0,0],[8,10]],[[8,0],[2,5]],[[8,5],[2,5]]],"gap":8}"#.utf8)
        let migrated = try JSONDecoder().decode(ZoneLayout.self, from: legacy)
        precondition(migrated.zones == ZoneLayout.sidebar && migrated.sensitivity == 20, "\(migrated.zones)")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated)) as! [String: Any]
        precondition((encoded["cells"] as? [Any])?.count == 3 && encoded["zones"] != nil)
        let roundTrip = try JSONDecoder().decode(ZoneLayout.self, from: JSONEncoder().encode(migrated))
        precondition(roundTrip == migrated)

        // Exact shared edges at every split, including odd percentages.
        let thirds = E.columns(3)
        let thirdFrames = ZoneGeometry.frames(thirds, in: area, spacing: 0)
        precondition(thirdFrames[0].maxX == thirdFrames[1].minX && thirdFrames[1].maxX == thirdFrames[2].minX)
        precondition(abs(thirdFrames[2].maxX - area.maxX) < 0.5)
        let gapped = ZoneGeometry.frames(thirds, in: area, spacing: 9)
        precondition(gapped[1].minX - gapped[0].maxX == 9 && gapped[0].minX - area.minX == 9)

        // Hit test: inside, outer margin, border band and overlap.
        let halves = ZoneGeometry.frames(E.columns(2), in: area, spacing: 16)
        precondition(ZoneGeometry.zones(at: CGPoint(x: halves[0].midX, y: halves[0].midY), frames: halves, radius: 20) == [0])
        precondition(ZoneGeometry.zones(at: CGPoint(x: halves[0].minX - 4, y: halves[0].midY), frames: halves, radius: 20).isEmpty)
        let seam = CGPoint(x: (halves[0].maxX + halves[1].minX) / 2, y: halves[0].midY)
        precondition(ZoneGeometry.zones(at: seam, frames: halves, radius: 20) == [0, 1])
        precondition(ZoneGeometry.zones(at: seam, frames: halves, radius: 0).isEmpty)
        let nested = [CGRect(x: 0, y: 0, width: 400, height: 400), CGRect(x: 100, y: 100, width: 100, height: 100)]
        precondition(ZoneGeometry.zones(at: CGPoint(x: 150, y: 150), frames: nested, radius: 20) == [1], "smallest wins")

        // Span: anchor latches on Control and grows to a rectangle.
        let grid = ZoneGeometry.frames(E.grid(columns: 3, rows: 2), in: area, spacing: 8)
        var span = ZoneSpan()
        let center = { (i: Int) in CGPoint(x: grid[i].midX, y: grid[i].midY) }
        precondition(span.update(at: center(0), frames: grid, radius: 20, selectMany: true) && span.selected == [0])
        precondition(span.update(at: center(4), frames: grid, radius: 20, selectMany: true) && span.selected == [0, 1, 3, 4])
        precondition(!span.update(at: center(4), frames: grid, radius: 20, selectMany: true), "no redraw without change")
        precondition(span.update(at: center(5), frames: grid, radius: 20, selectMany: false) && span.selected == [5])

        // Editor: split with minimum, splitters, drag clamping, merge closure and magnet.
        precondition(E.split(E.columns(2), index: 0, at: 100, axis: .vertical, minimum: 500) == nil)
        let split = E.split(E.columns(2), index: 1, at: 7_500, axis: .vertical, minimum: 500)!
        precondition(split == [ZoneRect(0, 0, 5_000, 10_000), ZoneRect(5_000, 0, 7_500, 10_000), ZoneRect(7_500, 0, 10_000, 10_000)])
        let quad = E.grid(columns: 2, rows: 2)
        let lines = E.resizers(quad)
        precondition(lines.count == 2, "a straight cross is one vertical and one horizontal splitter: \(lines)")
        let vertical = lines.first { $0.axis == .vertical }!
        precondition(vertical.before.count == 2 && vertical.after.count == 2)
        let dragged = E.drag(quad, resizer: vertical, delta: 1_000, minimum: 500)
        precondition(dragged[0].x1 == 6_000 && dragged[1].x0 == 6_000 && dragged[2].x1 == 6_000)
        precondition(E.drag(quad, resizer: vertical, delta: 9_000, minimum: 500)[1].width == 500, "clamped at the minimum")
        // A T-junction: the right column split horizontally gives a full-height splitter on x and a half splitter on y.
        let tee = E.split(E.columns(2), index: 1, at: 5_000, axis: .horizontal, minimum: 500)!
        precondition(E.resizers(tee).count == 2)
        precondition(E.merge(quad, selection: [0, 1]) == [ZoneRect(0, 0, 10_000, 5_000), ZoneRect(0, 5_000, 5_000, 10_000),
                                                         ZoneRect(5_000, 5_000, 10_000, 10_000)])
        // Merging across an uneven column takes the whole closure.
        let uneven = [ZoneRect(0, 0, 5_000, 5_000), ZoneRect(5_000, 0, 10_000, 10_000), ZoneRect(0, 5_000, 5_000, 10_000)]
        precondition(E.closure([0, 1], zones: uneven)?.members.count == 3)
        // Removing a divider: a full-height line between two columns.
        precondition(E.removeDivider(E.columns(2), resizer: E.resizers(E.columns(2))[0]) == [ZoneRect(0, 0, 10_000, 10_000)])
        // In a 2×2 grid the vertical line merges row by row and the horizontal line survives.
        let quadVertical = E.resizers(quad).first { $0.axis == .vertical }!
        precondition(E.removeDivider(quad, resizer: quadVertical) == [ZoneRect(0, 0, 10_000, 5_000), ZoneRect(0, 5_000, 10_000, 10_000)])
        // At a T-junction, the short horizontal line in the right column goes and the column is whole again.
        let teeHorizontal = E.resizers(tee).first { $0.axis == .horizontal }!
        precondition(E.removeDivider(tee, resizer: teeHorizontal) == E.columns(2))
        // Removing the long line of the T needs the closure: everything merges.
        let teeVertical = E.resizers(tee).first { $0.axis == .vertical }!
        precondition(E.removeDivider(tee, resizer: teeVertical) == [ZoneRect(0, 0, 10_000, 10_000)])
        precondition(E.magnet(5_100, lines: [5_000], low: 0, high: 10_000) == 5_000)
        precondition(E.magnet(3_000, lines: [5_000], low: 0, high: 10_000) == 3_000)
        precondition(E.templates.allSatisfy { E.isValid($0.zones) })
        print("PASS zone model: migration, exact edges, hit test, span, split, splitters, merge closure and magnet")
    }

    @MainActor static func checkDesktops() throws {
        func display(_ id: UInt32) -> DisplayDescriptor {
            .init(displayId: id, uuid: "D\(id)", name: "Screen", vendor: 0, model: 0, serial: 0,
                  frame: .zero, isBuiltin: id == 1, isMain: id == 1)
        }
        let a: [String: Any] = ["ManagedSpaceID": 1, "uuid": "", "type": 0]
        let b: [String: Any] = ["ManagedSpaceID": 8, "uuid": "test", "type": 0]
        let full: [String: Any] = ["ManagedSpaceID": 77, "type": 4]
        let displays = [display(1), display(2)]
        func resolve(_ current: [String: Any]) -> [UInt32: DesktopLayout] {
            DesktopLayout.resolve(displays: displays, monitors: [
                ["Display Identifier": "Main", "Spaces": [a, full, b], "Current Space": current],
                ["Display Identifier": "D2", "Spaces": [a], "Current Space": a]
            ], separate: true)
        }
        let first = resolve(a)[1]!, second = resolve(b)[1]!, other = resolve(a)[2]!
        precondition(first.number == 1 && second.number == 2 && second.spaces.count == 2)
        let presentation = resolve(full)[1]!
        precondition(presentation.current == nil && presentation.isNativeFullscreen && first.key != other.key)
        precondition(presentation.inheritingDesktop(from: second).key == second.key)
        precondition(presentation.inheritingDesktop(from: other).current == nil)
        let panels = PanelManager()
        precondition(panels.updateNativeFullscreen([1: presentation, 2: presentation], preview: true))
        precondition(panels.fullscreenSuppressedDisplayIds == [1, 2])
        precondition(panels.updateNativeFullscreen([1: first], preview: true))
        precondition(panels.fullscreenSuppressedDisplayIds == [2]) // Missing display waits for inventory.
        precondition(panels.updateNativeFullscreen(resolve(full), preview: false))
        precondition(panels.fullscreenSuppressedDisplayIds == [2])
        var library = WorkspaceLibrary()
        library.assign(library.layouts[1].id, to: first.key)
        library.names = [first.key: "Dev"]
        precondition(library.badge(for: first) == "Dev · Sidecar")
        precondition(library.layout(for: other).name == "Halves" && library.layout(for: second).name == "Halves")
        library.assign(library.layouts[1].id, to: other.display)
        let roundtrip = try JSONDecoder().decode(WorkspaceLibrary.self, from: JSONEncoder().encode(library))
        precondition(roundtrip.layout(for: other).name == "Sidecar" && roundtrip.names == library.names)
        library.layouts.removeLast()
        precondition(library.layout(for: first).name == "Halves")
        let slot = WorkspaceSlot(pid: 9, bundleId: "sample", windowId: 1, title: "", frame: .zero, displayUUID: "D1", displayFrame: .zero)
        precondition(WorkspaceLaunch.missing([slot, slot], running: [], displays: ["D1"]) == ["sample"])
        precondition(WorkspaceLaunch.missing([slot], running: ["sample"], displays: ["D1"]).isEmpty)
        precondition(WorkspaceLaunch.missing([slot], running: [], displays: ["D2"]).isEmpty)
        let actual = DesktopLayout.read()
        print("PASS desktop assignments, launch filtering, display fallback. Displays", actual.count,
              "desktop counts", actual.values.map { $0.spaces.count }, "active", actual.values.compactMap { $0.number })
    }

    @MainActor static func checkFullscreen() throws {
        let displays: [UInt32: CGRect] = [
            1: CGRect(x: 0, y: 0, width: 1710, height: 1112),
            2: CGRect(x: -3840, y: 0, width: 3840, height: 2160)
        ]
        typealias Candidate = PanelManager.FullscreenCoverCandidate
        let inset = Candidate(pid: 100, windowId: 7, ownerName: "Firefox", title: "Video", layer: 0,
                              bounds: WindowBounds(x: 0, y: 38, width: 1710, height: 1074))
        let normal = Candidate(pid: 100, windowId: 7, ownerName: "Firefox", layer: 0,
                               bounds: WindowBounds(x: 0, y: 38, width: 1710, height: 1042))
        let max4k = Candidate(pid: 101, windowId: 8, ownerName: "Editor", layer: 0,
                              bounds: WindowBounds(x: -3840, y: 25, width: 3840, height: 2135))
        let player = Candidate(pid: 102, windowId: 9, ownerName: "Safari", layer: 25,
                               bounds: WindowBounds(x: -3840, y: 0, width: 3840, height: 2160))
        func observe(_ candidates: [Candidate], _ confirmed: Set<UInt32> = []) -> PanelManager.FullscreenDisplayObservation {
            PanelManager.fullscreenDisplayObservation(windows: [], candidates: candidates, displayBoundsById: displays,
                currentProcessId: 1, confirmedInsetDisplays: confirmed, protectBrowsers: true)
        }
        precondition(observe([normal, max4k]) == .empty && observe([inset]) == .empty)
        precondition(PanelManager.insetCandidates([normal, inset, player], displays: displays, currentProcessId: 1).keys.sorted() == [1])
        precondition(PanelManager.fullscreenGeometryCandidatePids(candidates: [inset], displayBoundsById: displays, currentProcessId: 1) == [100])
        precondition(observe([inset], [1]).mediaDisplayIds == [1])
        precondition(observe([normal, player]).coveredDisplayIds == [2])
        let browser = Candidate(pid: 104, windowId: 12, ownerName: "Safari", title: "YouTube",
                                layer: 0, bounds: player.bounds)
        let browsing = PanelManager.fullscreenDisplayObservation(
            windows: [], candidates: [inset, browser], displayBoundsById: displays,
            currentProcessId: 1, confirmedInsetDisplays: [1], mediaOnly: true)
        precondition(browsing.mediaDisplayIds.isEmpty && browsing.videoCandidates.count == 2)
        precondition(FullscreenProbe.fillsPlayer(inset.frame, in: inset.frame))
        precondition(!FullscreenProbe.fillsPlayer(inset.frame.insetBy(dx: 0, dy: 50), in: inset.frame))
        let portrait = inset.frame.insetBy(dx: 550, dy: 0)
        let movie = inset.frame.insetBy(dx: 0, dy: 180)
        for clip in [portrait, movie] {
            precondition(FullscreenProbe.isPresentedVideo(clip, container: inset.frame, in: inset.frame))
            precondition(!FullscreenProbe.isPresentedVideo(clip, container: nil, in: inset.frame))
            precondition(!FullscreenProbe.isPresentedVideo(clip.offsetBy(dx: 80, dy: 0), container: inset.frame, in: inset.frame))
        }
        let custom = Candidate(pid: 999, windowId: 85, ownerName: "Custom Player", layer: 0, bounds: player.bounds)
        let unknown = PanelManager.fullscreenDisplayObservation(windows: [], candidates: [custom],
            displayBoundsById: displays, currentProcessId: 1, mediaOnly: true)
        precondition(unknown.videoCandidates[2]?.pid == 999 && unknown.mediaDisplayIds.isEmpty)
        let playing = PanelManager.fullscreenDisplayObservation(
            windows: [], candidates: [inset, player], displayBoundsById: displays,
            currentProcessId: 1, confirmedInsetDisplays: [1], mediaOnly: true)
        precondition(playing.mediaDisplayIds == [2] && playing.videoCandidates.keys.sorted() == [1])
        final class SyntheticVideo: @unchecked Sendable {
            private let lock = NSLock()
            private var playing = true
            func next() -> Bool {
                lock.withLock { defer { playing = false }; return playing }
            }
        }
        let cache = FullscreenProbeCache(video: true) { [state = SyntheticVideo()] _, _ in state.next() }
        let sameWindow = playing.videoCandidates
        func settle() {
            let limit = Date().addingTimeInterval(1)
            while !cache.pending.isEmpty && Date() < limit {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(cache.pending.isEmpty)
        }
        precondition(cache.update(sameWindow).isEmpty)
        settle()
        precondition(cache.update(sameWindow) == [1])
        cache.invalidate(sources: [inset.pid])
        _ = cache.update(sameWindow)
        settle()
        precondition(cache.update(sameWindow).isEmpty)
        let vlc = Candidate(pid: 105, windowId: 13, ownerName: "VLC", layer: 0, bounds: player.bounds)
        let native = PanelManager.fullscreenDisplayObservation(windows: [], candidates: [vlc],
            displayBoundsById: displays, currentProcessId: 1, mediaOnly: true)
        precondition(native.mediaDisplayIds == [2] && native.videoCandidates.isEmpty)
        let video = observe([inset, player], [1])
        let inventory = WindowListStabilizer()
        func row(_ id: UInt32) -> WindowInfo {
            WindowInfo(id: WindowId(id), bundleId: BundleId("demo"), appName: "Editor", title: "",
                isHidden: false, isMinimized: false, monitorId: MonitorId(1), bounds: normal.bounds)
        }
        let suite = "liquidbar-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let desktop = WindowListStabilizer(defaults: defaults)
        desktop.rememberDesktop([row(1),row(2),row(3)], displays: [1], excluding: [], now: 0)
        desktop.noteSpaceChange(now: 1)
        desktop.rememberDesktop([row(9)], displays: [1], excluding: [], now: 1.3)
        _ = desktop.stabilize(observed: [row(9)], now: 1.3)
        for instance in [desktop, WindowListStabilizer(defaults: defaults)] {
            let ids = instance.desktopWindowIds(on: [1]) { display, owners in
                precondition(display == 1 && owners == ["1":"demo","2":"demo","3":"demo"])
                return [row(1), row(2), row(3)]
            }
            precondition(ids == [1,2,3])
            let restored = instance.stabilize(observed: [row(9)], retainingInventoryOnDisplayIds: [1],
                                              existingWindowIds: [1,3,9], now: 2)
            precondition(restored.map { $0.id.raw } == [1,3,9])
            precondition(instance.stabilize(observed: [row(4)], now: 3).count == 1)
        }
        print("PASS fullscreen transition, cold restore, closed window pruning and desktop exit")
        _ = inventory.stabilize(observed: [row(1), row(2)], now: 0)
        let during = inventory.stabilize(observed: [row(2)], retainingInventoryOnDisplayIds: [1], now: 1)
        precondition(during.map { $0.id.raw } == [1,2])
        precondition(inventory.stabilize(observed: [row(2)], now: 2).count == 1)
        precondition(PanelManager.fullscreenSuppressedDisplayIds(observation: video, showBarInFullscreen: true) == [1,2])
        precondition(PanelManager.fullscreenSuppressedDisplayIds(observation: video, showBarInFullscreen: true, revealMedia: true).isEmpty)
        let mixed = PanelManager.FullscreenDisplayObservation(coveredDisplayIds: [1,2], mediaDisplayIds: [2])
        precondition(PanelManager.fullscreenSuppressedDisplayIds(observation: mixed, showBarInFullscreen: false) == [1,2])
        precondition(PanelManager.fullscreenSuppressedDisplayIds(observation: mixed, showBarInFullscreen: true) == [2])
        var config = Config()
        config.showBarInFullscreen = true
        config.revealBarOverFullscreenMedia = true
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(Config.self, from: encoder.encode(config))
        precondition(decoded.revealBarOverFullscreenMedia && decoded.showBarInFullscreen)
        config.revealBarOverFullscreenMedia = false
        config.hideOnlyFullscreenMedia = true
        let mediaConfig = try decoder.decode(Config.self, from: encoder.encode(config))
        precondition(mediaConfig.mediaOnlyFullscreen)
        print("PASS media-only browsing, embedded video, separate Safari player and native player")
        let surfaces = (0..<100).map { i in
            Candidate(pid: pid_t(100 + i % 20), windowId: UInt32(30 + i), ownerName: "Editor",
                      layer: 0, bounds: WindowBounds(x: 30, y: 75, width: 820, height: 600))
        } + [player]
        var samples: [Double] = []
        for _ in 0..<300 {
            let start = CACurrentMediaTime()
            let result = observe(surfaces)
            samples.append(1000 * (CACurrentMediaTime() - start))
            precondition(result.coveredDisplayIds == [2])
        }
        samples.sort()
        print("Fullscreen classifier 101 surfaces, two displays, median/p95 ms", samples[150], samples[285])
        print("PASS full screen, menu inset, 4K maximized, per-display media and edge-reveal policies")
    }

    @MainActor static func main() throws {
        precondition(NSApp == nil)
        let windowless = CommandLine.arguments.contains("--windowless")
        if windowless && !Set(CommandLine.arguments.dropFirst(2)).isSubset(of: ["--windowless", "--impact"]) {
            throw CocoaError(.featureUnsupported)
        }
        if CommandLine.arguments.contains("--switcher-perf") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            try checkSwitcherGrid(URL(fileURLWithPath: CommandLine.arguments[1]))
            return
        }
        if CommandLine.arguments.contains("--finder-inventory") {
            try checkFinderInventory()
            return
        }
        if CommandLine.arguments.contains("--capture-latency") {
            try captureLatency()
            return
        }
        if CommandLine.arguments.contains("--capture-bar") {
            try captureBar()
            return
        }
        checkDisplayScale()
        checkPauseReasons()
        try checkUsageAccuracy()
        try checkFullscreen()
        try checkDesktops()
        try checkWorkspaces()
        checkSnapshots()
        checkFocus()
        checkScheduler()
        checkDelivery()
        checkProgressiveFrames()
        precondition(ProcessUsage.terminalName("??") == nil)
        precondition(ProcessUsage.terminalName("ttys002") == "ttys002")
        precondition(ProcessUsage.terminalName("256/1") == nil)
        precondition(ProcessUsage.terminalName("1/16777216") == nil)
        var terminal = stat()
        if stat("/dev/null", &terminal) == 0 {
            let raw = UInt32(bitPattern: terminal.st_rdev)
            precondition(ProcessUsage.terminalName("\(raw >> 24)/\(raw & 0xffffff)") == "null")
        }
        checkQuietWork()
        checkResizeLatency()
        checkOpeningLatency()
        if CommandLine.arguments.contains("--impact") { measureImpact() }
        precondition(NSApp == nil)
        print("PASS: inventory, focus, thumbnail scheduling, delivery and idle cleanup")
        // End before the optional checks which construct panels and render images.
        if windowless { return }
        if let directory = CommandLine.arguments.dropFirst().first {
            let output = URL(fileURLWithPath: directory)
            try checkClaude(output)
            try checkDrawer(output)
            try checkPins(output)
        }
    }

    // Explicit opt-in only. Read only the installed LiquidBar's narrow panel.
    // No permission requests, window activation, saved images or window titles.
    @MainActor static func captureBar() throws {
        guard CGPreflightScreenCaptureAccess(),
              let bar = NSRunningApplication.runningApplications(withBundleIdentifier: "com.gradigit.LiquidBar").first,
              bar.bundleURL?.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/LiquidBar.app", isDirectory: true).standardizedFileURL,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]],
              let panel = windows.first(where: { item in
                  guard item[kCGWindowOwnerPID as String] as? Int32 == bar.processIdentifier,
                        let bounds = item[kCGWindowBounds as String] as? [String: NSNumber] else { return false }
                  return (bounds["Width"]?.intValue ?? 0) > 500 && (bounds["Height"]?.intValue ?? 999) < 100
              }), let id = panel[kCGWindowNumber as String] as? UInt32 else { throw CocoaError(.fileReadNoPermission) }
        let service = Service()
        service.pruneToLiveWindowIds([id])
        let big = CGSize(width: 462, height: 260)
        let small = CGSize(width: 320, height: 180)
        var times = [Double]()
        var hits = 0
        func fetch(_ size: CGSize, producer: Service.ThumbnailProducer) throws {
            guard !bar.isTerminated else { throw CocoaError(.fileReadUnknown) }
            let before = service.cachedThumbnail(windowId: id, targetSizePoints: size)
            let start = CACurrentMediaTime()
            var fresh = false
            service.captureWindowThumbnail(windowId: id, targetSizePoints: size, screenScale: 2, producer: producer) { image in
                if let image, image !== before {
                    times.append(1000 * (CACurrentMediaTime() - start))
                    fresh = true
                }
            }
            while !fresh && CACurrentMediaTime() - start < 3 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            }
            guard fresh else { throw CocoaError(.fileReadUnknown) }
        }
        for _ in 0..<10 {
            try autoreleasepool {
                if service.cachedThumbnail(windowId: id, targetSizePoints: big) == nil {
                    try fetch(big, producer: .prewarm)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.85))
                try fetch(small, producer: .interactive)
                if service.cachedThumbnail(windowId: id, targetSizePoints: big) != nil { hits += 1 }
            }
        }
        print("Real captures", times.count, "first ms", times[0], "median ms", times.sorted()[times.count / 2],
              "large hits after hover", hits, "of 10")
    }

    // Same limits as captureBar. A new service has no window list, as after 12 idle seconds.
    @MainActor static func captureLatency() throws {
        guard CGPreflightScreenCaptureAccess(),
              let bar = NSRunningApplication.runningApplications(withBundleIdentifier: "com.gradigit.LiquidBar").first,
              let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], 0) as? [[String: Any]] else { throw CocoaError(.fileReadNoPermission) }
        _ = NSScreen.screens.count
        func own(_ visible: Bool) -> UInt32? {
            rows.first { row in
                guard row[kCGWindowOwnerPID as String] as? Int32 == bar.processIdentifier,
                      (row[kCGWindowIsOnscreen as String] as? Bool ?? false) == visible,
                      let bounds = row[kCGWindowBounds as String] as? [String: NSNumber] else { return false }
                return !visible || (bounds["Width"]!.intValue > 500 && bounds["Height"]!.intValue < 100)
            }?[kCGWindowNumber as String] as? UInt32
        }
        guard let id = own(true) else { throw CocoaError(.fileReadUnknown) }
        let size = CGSize(width: 320, height: 180)
        func fetch(_ service: Service, _ id: UInt32) -> (Double, NSImage?) {
            let before = service.cachedThumbnail(windowId: id, targetSizePoints: size)
            let start = CACurrentMediaTime()
            var result: NSImage?, done = false
            service.captureWindowThumbnail(windowId: id, targetSizePoints: size, screenScale: 2, producer: .interactive) {
                if $0 == nil || $0 !== before { result = $0; done = true }
            }
            while !done && CACurrentMediaTime() - start < 15 { RunLoop.current.run(until: Date().addingTimeInterval(0.002)) }
            precondition(done, "No answer")
            return (1000 * (CACurrentMediaTime() - start), result)
        }
        let service = Service()
        service.pruneToLiveWindowIds([id])
        let (cold, first) = fetch(service, id)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let (warm, second) = fetch(service, id)
        guard let first, let second else { throw CocoaError(.fileReadUnknown) }
        print("latency", cold, warm, first.size.width, first.size.height, second.size.width, second.size.height)
        if CommandLine.arguments.contains("--hidden"), let hidden = own(false) {
            let other = Service()
            other.pruneToLiveWindowIds([hidden])
            let (time, image) = fetch(other, hidden)
            print("hidden", time, image.map { "\($0.size.width)x\($0.size.height)" } ?? "none")
        }
    }

    @MainActor static func measureImpact() {
        let service = Service()
        let size = CGSize(width: 320, height: 180)
        let image = NSImage(size: size)
        service.debugCaptureHandler = { _ in preconditionFailure() }
        service.pruneToLiveWindowIds([1])
        service.debugStoreCachedThumbnail(windowId: 1, targetSizePoints: size, image: image)
        var delivered = 0
        let start = clock()
        for _ in 0..<20000 {
            service.captureWindowThumbnail(windowId: 1, targetSizePoints: size, screenScale: 2) {
                if $0 === image { delivered += 1 }
            }
        }
        precondition(delivered == 20000)
        print("Cached delivery CPU us", Double(clock() - start) * 1e6 / Double(CLOCKS_PER_SEC) / Double(delivered))
        func childMS() -> Double {
            var usage = rusage()
            precondition(getrusage(RUSAGE_CHILDREN, &usage) == 0)
            func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
            return ms(usage.ru_utime) + ms(usage.ru_stime)
        }
        let wall = ProcessInfo.processInfo.systemUptime
        let children = childMS()
        let cpu = clock()
        for _ in 0..<5 {
            let result = ProcessUsage.sample()
            precondition(result[.cpu]?.isEmpty == false && result[.ram]?.isEmpty == false)
        }
        print("Rankings mean ms, self CPU / child CPU / wall", Double(clock() - cpu) * 200 / Double(CLOCKS_PER_SEC),
              (childMS() - children) / 5, (ProcessInfo.processInfo.systemUptime - wall) * 200)
    }

    @MainActor static func checkClaude(_ output: URL) throws {
        let base = output.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("usage-profiles/claude")
        let project = base.appendingPathComponent("projects/example")
        for dir in [folder, project] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var names: [String: String] = [:]
        for (index, name) in ["Personal", "Team"].enumerated() {
            let owner = UUID(), session = UUID()
            names[ClaudeUsageProfile.key(owner.uuidString)] = name
            try JSONEncoder().encode(names).write(to: folder.appendingPathComponent("names.json"))
            let file = project.appendingPathComponent(session.uuidString + ".jsonl")
            var data = Data(String(repeating: "{\"type\":\"metadata\"}\n", count: index + 2).utf8)
            data.append(try JSONEncoder().encode(["type": "session-owner","sessionId": session.uuidString,
                                                  "accountUuid": owner.uuidString]))
            data.append(10)
            try data.write(to: file)
            let input = Data("""
            {"session_id":"\(session.uuidString)","transcript_path":"\(file.path)","rate_limits":{"seven_day":{"used_percentage":\(20 + index)}}}
            """.utf8)
            precondition(ClaudeUsageProfile.owner(of: input, settings: base) == owner)
            let result = try CLI.ingestLiveClaudeUsage(input, base: base, settings: base, label: nil)
            precondition(result.snapshot?.profileLabel == name)
            try JSONEncoder().encode(["type": "session-owner", "sessionId": UUID().uuidString,
                                      "accountUuid": owner.uuidString]).write(to: file)
            precondition(ClaudeUsageProfile.owner(of: input, settings: base) == nil)
        }
        let text = UsageProfiles.claudeDetails(in: folder)
        precondition(text == "Personal  7d 80%\nTeam  7d 79%")
        // Exercise the actual puck with the script's isolated configuration.
        if Config.configDirectory.standardizedFileURL.path == output.appendingPathComponent("profile").standardizedFileURL.path {
            let isolated = Config.configDirectory.appendingPathComponent("usage-profiles")
            try FileManager.default.copyItem(at: base.appendingPathComponent("usage-profiles"), to: isolated)
            let config = Config(systemIndicatorClaudeEnabled: true)
            let provider = AIUsageIndicatorProvider()
            provider.apply(config: config)
            let visual = provider.payload(config: config, screenId: nil).visuals[SystemIndicatorMetric.claude.id]
            precondition(visual?.accounts.map(\.name) == ["Personal", "Team"] && visual?.valueText == "79%")
            print("PASS: named account rows present before hover")
        }
        print("PASS: two Claude owners sharing one config, metadata preamble, independent labels and usage")
    }

    static func checkUsageAccuracy() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fiveHour = AIUsageWindow(usedPercent: 80, durationMinutes: 300, resetsAt: now.addingTimeInterval(-60))
        let weekly = AIUsageWindow(usedPercent: 60, durationMinutes: 10_080, resetsAt: now.addingTimeInterval(-3600))
        let live = AIUsageWindow(usedPercent: 30, durationMinutes: 300, resetsAt: now.addingTimeInterval(600))
        precondition(fiveHour.rolledOver(at: now).usedPercent == 0 && fiveHour.rolledOver(at: now).resetsAt == nil)
        let nextWeek = weekly.rolledOver(at: now)
        precondition(nextWeek.usedPercent == 0 && nextWeek.resetsAt == weekly.resetsAt!.addingTimeInterval(7 * 86_400))
        precondition(live.rolledOver(at: now) == live)
        let stale = AIUsageSnapshot(service: .claude, fiveHour: fiveHour, weekly: weekly, fetchedAt: now.addingTimeInterval(-7200))
        precondition(stale.isUsable(at: now), "an elapsed window is full quota, not missing")
        precondition(stale.current(at: now).displayWindow?.remainingPercent == 100)
        precondition(!stale.isUsable(at: now.addingTimeInterval(15 * 86_400)))
        precondition(AIUsageSnapshot(service: .codex, fiveHour: live, weekly: nil, fetchedAt: now).nextReset(after: now)
            == live.resetsAt)

        func line(_ time: String, _ used: Double, type: String = "token_count") -> String {
            #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"\#(type)","rate_limits":{"primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":1800500000},"secondary":{"used_percent":12.5,"window_minutes":300,"resets_at":1800010000}}}}"#
        }
        let tail = [
            "partial\"rate_limits\": {", line("2026-12-15T09:00:00.000Z", 40),
            line("2026-12-15T09:05:00.000Z", 41),
            #"{"timestamp":"2026-12-15T09:06:00.000Z","type":"response_item","payload":{"type":"message","text":"rate_limits"}}"#,
            #"{"timestamp":"2026-12-15T09:07:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_li"#,
        ].joined(separator: "\n")
        guard let parsed = CodexRolloutWatcher.latestSnapshot(inTail: Data(tail.utf8)) else {
            preconditionFailure("rollout rate limits not found")
        }
        precondition(parsed.weekly?.usedPercent == 41 && parsed.fiveHour?.usedPercent == 12.5)
        precondition(abs(parsed.fetchedAt.timeIntervalSince1970 - 1_797_325_500) < 0.01, "\(parsed.fetchedAt)")
        precondition(CodexRolloutWatcher.latestSnapshot(inTail: Data("no limits here".utf8)) == nil)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rollouts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (day, name) in [("2026/12/14", "rollout-a.jsonl"), ("2026/12/15", "rollout-b.jsonl"), ("2026/12/15", "rollout-c.jsonl")] {
            let folder = root.appendingPathComponent(day)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((line("2026-12-15T09:00:00.000Z", 1) + "\n").utf8).write(to: folder.appendingPathComponent(name))
        }
        let older = root.appendingPathComponent("2026/12/15/rollout-b.jsonl").path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: older)
        precondition(CodexRolloutWatcher.newestRollout(in: root)?.lastPathComponent == "rollout-c.jsonl")
        // Start and stop the watcher while files change. Must never touch a freed watcher.
        let liveRollout = root.appendingPathComponent("2026/12/15/rollout-live.jsonl")
        for cycle in 0..<25 {
            var watcher: CodexRolloutWatcher? = CodexRolloutWatcher(sessionsDirectory: root) { _ in }
            watcher?.start()
            try Data((line("2026-12-15T10:00:\(String(format: "%02d", cycle)).000Z", Double(cycle)) + "\n").utf8).write(to: liveRollout)
            RunLoop.current.run(until: Date().addingTimeInterval(0.004))
            watcher?.stop()
            watcher = nil
        }
        print("PASS usage accuracy: reset rollover, stale cutoff, Codex rollout tail parsing and newest session")
    }

    static func checkPauseReasons() {
        let sleep = NSWorkspace.screensDidSleepNotification, session = NSWorkspace.sessionDidResignActiveNotification
        // A missed wake must not keep polling paused once the displays are awake.
        precondition(EventLoop.stillInactive([sleep], displaysAsleep: false, sessionOnConsole: true).isEmpty)
        precondition(EventLoop.stillInactive([sleep], displaysAsleep: true, sessionOnConsole: true) == [sleep])
        precondition(EventLoop.stillInactive([sleep, session], displaysAsleep: false, sessionOnConsole: false) == [session])
        precondition(EventLoop.stillInactive([session], displaysAsleep: true, sessionOnConsole: true).isEmpty)
        print("PASS pause reasons follow the live display and session state")
        precondition(EventLoop.barWindowVanished(baseline: [1, 2], onScreen: [1, 2, 3]) == false)
        precondition(EventLoop.barWindowVanished(baseline: [1, 2], onScreen: [1, 3]))
        precondition(EventLoop.barWindowVanished(baseline: [1], onScreen: nil) == false, "unreadable list never refreshes")
        precondition(EventLoop.barWindowVanished(baseline: [1], onScreen: []) == false, "empty list during a Space switch")
        precondition(EventLoop.onScreenWindowIds() != nil)
        // A later close extends a running watch, never past its cap.
        precondition(abs(EventLoop.extendedCloseWatch(until: 10.5, startedAt: 10, now: 10.3) - 10.8) < 1e-9)
        precondition(abs(EventLoop.extendedCloseWatch(until: 11.9, startedAt: 10, now: 11.8) - 12) < 1e-9)
        precondition(abs(EventLoop.extendedCloseWatch(until: 10.5, startedAt: 10, now: 10.1) - 10.6) < 1e-9)
        print("PASS close watch triggers only when an on-screen bar window disappears")
        let w1 = CGRect(x: 0, y: 30, width: 800, height: 600), w2 = CGRect(x: 900, y: 30, width: 700, height: 500)
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1]) == [2], "closed one of two")
        precondition(EventLoop.closedWindows(bar: [1: w1], remaining: []) == [1], "closed the last window")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1, w2]).isEmpty, "tooltip: nothing closed")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1, w2.offsetBy(dx: 40, dy: 0)]).isEmpty,
                     "a moved window is not a close")
        // An unpaired remaining window (moved, resized, zooming, or not on screen) is
        // uncertain, so it leaves the close to the WindowServer watch.
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1, CGRect(x: 0, y: 0, width: 300, height: 200)]).isEmpty)
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1, CGRect(x: 0, y: 25, width: 1600, height: 1000)]).isEmpty,
                     "zooming (moved and resized) is not a close")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1, w1]).isEmpty,
                     "a window taking another's frame is not a close")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w1, 3: w2], remaining: [w1, w2]).isEmpty,
                     "which of two identical frames closed is unknown")
        precondition(EventLoop.unpairedBarWindows(bar: [1: w1, 2: w1], remaining: [w1]) == [2: w1],
                     "two stacked windows and one remaining are not all accounted for")
        // A window minimizing (still on screen during the genie) pairs; an off-screen one is ignored.
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1], minimized: [w2]).isEmpty,
                     "a minimizing window is not a close")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2], remaining: [w1], minimized: [CGRect(x: 5, y: 5, width: 300, height: 200)]) == [2],
                     "a long-minimized window elsewhere does not hide a close")
        precondition(EventLoop.closedWindows(bar: [2: w2], remaining: [], minimized: [w2]).isEmpty,
                     "a minimized window at the closed window's spot makes the close ambiguous")
        let w3 = CGRect(x: 300, y: 700, width: 500, height: 300)
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2, 3: w3], remaining: [w1], minimized: [w3]) == [2],
                     "a close while another window minimizes still animates")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2, 3: w3], remaining: [], minimized: [w1]).isEmpty,
                     "a stale minimized frame does not bring three missing windows under the limit")
        precondition(EventLoop.unpairedBarWindows(bar: [2: w2], remaining: []) == [2: w2],
                     "minimized windows never make the list look complete")
        let near1 = CGRect(x: 0, y: 30, width: 800, height: 600), near2 = near1.offsetBy(dx: 6, dy: 0)
        precondition(EventLoop.closedWindows(bar: [1: near1, 2: near2], remaining: [near1.offsetBy(dx: 3, dy: 0)]).isEmpty,
                     "a remaining frame close to both windows is ambiguous")
        precondition(EventLoop.closedWindows(bar: [1: w1, 2: w2, 3: w1.offsetBy(dx: 50, dy: 50)], remaining: []).isEmpty,
                     "three at once is not a close")
        print("PASS reported closes identify the closed window, never a moved one")
        // The real WindowServer lookup, read only: it must return the frame of a listed window.
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]],
           let entry = list.first(where: { ($0[kCGWindowLayer as CFString] as? Int) == 0 }),
           let id = (entry[kCGWindowNumber as CFString] as? NSNumber)?.uint32Value,
           let bounds = entry[kCGWindowBounds as CFString] as? NSDictionary {
            let expected = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            precondition(ZoneDragController.windowBounds(id) == expected,
                         "windowBounds(\(id)) = \(String(describing: ZoneDragController.windowBounds(id)))")
            precondition(ZoneDragController.windowBounds(kCGNullWindowID) == nil)
            print("PASS WindowServer bounds lookup returns the live frame")
        } else {
            print("SKIP WindowServer bounds lookup: no on-screen window")
        }
        // An unknown hotkey command is skipped instead of failing the whole config.
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        var base = Config(); base.taskbarPosition = .top
        var object = try! JSONSerialization.jsonObject(with: encoder.encode(base)) as! [String: Any]
        object["window_command_hotkeys"] = [["command": "no_such_command", "shortcut": "ctrl+alt+c"],
                                            ["command": "left_half", "shortcut": "ctrl+alt+left"]]
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let lenient = try! decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: object))
        precondition(lenient.windowCommandHotkeys.map(\.command) == [.leftHalf] && lenient.taskbarPosition == .top)
        print("PASS unknown hotkey entries are skipped, the rest of the config loads")
    }

    static func checkDisplayScale() {
        let config = Config()
        func scale(_ points: CGFloat, _ mm: CGFloat, builtIn: Bool = false, _ c: Config = Config()) -> CGFloat {
            PanelManager.barScale(name: "Display", pointsWide: points, millimetersWide: mm, builtIn: builtIn, config: c)
        }
        precondition(scale(3840, 701) == 1.5, "32 inch 4K native \(scale(3840, 701))")
        precondition(scale(2560, 699) == 1, "27 inch QHD")
        precondition(scale(1920, 527) == 1, "24 inch 1080p")
        precondition(scale(1710, 290, builtIn: true) == 1, "laptop stays at its native size")
        precondition(scale(3840, 0) == 1 && scale(3840, 50) == 1, "missing or bogus EDID size")
        precondition(scale(5120, 300) == 2, "clamped")
        var off = Config(); off.autoScaleBarForDisplay = false
        precondition(scale(3840, 701, off) == 1)
        var named = Config(); named.displayBarScales = [DisplayBarScale(name: "Display", scale: 1.25)]
        precondition(scale(1710, 290, builtIn: true, named) == 1.25, "explicit override wins")
        let big = config.scaledForDisplay(1.5)
        precondition(big.effectiveTaskbarHeight == Int((CGFloat(config.effectiveTaskbarHeight) * 1.5).rounded()))
        precondition(big.fontSize == Int((CGFloat(config.fontSize) * 1.5).rounded()) && big.iconSize > config.iconSize)
        precondition(config.scaledForDisplay(1).taskbarHeight == config.taskbarHeight)
        precondition(big.requiresPanelRebuild(comparedTo: config) && off.requiresPanelRebuild(comparedTo: config))
        // Display names survive the snake_case config round trip.
        var saved = Config()
        saved.displayBarScales = [DisplayBarScale(name: "LG UltraFine", scale: 1.5)]
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reloaded = try! decoder.decode(Config.self, from: encoder.encode(saved))
        precondition(reloaded.barScale(forDisplayNamed: "LG UltraFine") == 1.5, "\(reloaded.displayBarScales)")
        print("PASS display bar scale: 4K 1.5x, QHD and laptop 1x, overrides, bogus sizes and name round trip")
    }

    @MainActor static func checkZoneOverlay() {
        let region = CGRect(x: -1710, y: 38, width: 1710, height: 1042)
        let layout = WorkspaceLibrary().layouts[1]
        let frames = layout.frames(in: region, padded: true)
        let view = ZoneOverlayView(layout: layout, region: region, reduceTransparency: false, reduceMotion: true)
        let lens = view.subviews.compactMap { $0 as? NSGlassEffectView }.first!
        precondition(lens.isHidden)
        for (i, frame) in frames.enumerated() {
            view.select(i)
            precondition(!lens.isHidden && lens.frame == CGRect(x: frame.minX - region.minX,
                y: region.maxY - frame.maxY, width: frame.width, height: frame.height))
        }
        let start = CACurrentMediaTime()
        for index in 0..<300 { view.select(index % 3) }
        let elapsed = (CACurrentMediaTime() - start) * 1000 / 300
        precondition(view.subviews.first === lens)
        view.select(nil)
        precondition(lens.isHidden)
        let solid = ZoneOverlayView(layout: layout, region: region, reduceTransparency: true,
                                    reduceMotion: true, increaseContrast: true)
        solid.select(1)
        func countGlass(_ node: NSView) -> Int {
            (node is NSGlassEffectView ? 1 : 0) + node.subviews.reduce(0) { $0 + countGlass($1) }
        }
        precondition(countGlass(solid) == 0 && countGlass(view) == 4)
        let cells = (0..<100).map { CGRect(x: $0 % 10, y: $0 / 10, width: 1, height: 1) }
        let dense = ZoneOverlayView(layout: ZoneLayout(name: "Grid", cells: cells), region: region,
                                    reduceTransparency: false)
        precondition(countGlass(dense) == 1)
        print("PASS zone glass reuse, exact placement, dense grid, reduced transparency. Offscreen selection ms", elapsed)
    }

    @MainActor static func checkSwitcherGrid(_ output: URL) throws {
        let panel = WindowSwitcherPanel(theme: .dark, glassStyle: .publicClear)
        defer { panel.close() }
        let area = CGRect(x: 0, y: 0, width: 1710, height: 1074)
        var entries = (1...53).map { id in
            WindowSwitcherPanel.Entry(windowId: UInt32(id), title: "Window \(id)", appName: "Example",
                                      icon: nil, thumbnail: nil, isDimmed: false)
        }
        for size in [CGSize(width: 1280, height: 720), area.size, CGSize(width: 1080, height: 1920),
                     CGSize(width: 3440, height: 1400)] {
            let screen = CGRect(origin: CGPoint(x: -size.width, y: 120), size: size)
            for count in [0, 1, 2, 4, 9, 12, 18, 24, 53] {
                let grid = SwitcherGrid(visibleFrame: screen, aspects: Array(repeating: 1.78, count: count))
                precondition(screen.contains(grid.panel) && grid.frames.count == count)
                precondition(grid.panel.width <= size.width * 0.87 && grid.panel.height <= size.height * 0.82)
                if size == area.size && count == 4 {
                    precondition(grid.panel.width < area.width * 0.65 && grid.panel.height < area.height * 0.65)
                    print("Four windows: \(grid.panel.size)")
                }
                let page = CGRect(origin: .zero, size: grid.panel.insetBy(dx: SwitcherGrid.inset, dy: SwitcherGrid.inset).size)
                let visible = grid.frames.filter { page.contains($0) }.count
                precondition(visible <= 24 && visible >= min(count, 12))
                for (index, frame) in grid.frames.enumerated() {
                    precondition(CGRect(origin: .zero, size: grid.documentSize).contains(frame))
                    precondition(!grid.frames.prefix(index).contains { $0.intersects(frame) })
                }
                if count == 53 {
                    print("Grid \(size): \(visible) visible, \(grid.columns) columns")
                    // Compare the bounded lookup with a full scan during partial
                    // scrolling, including subpixel positions and the last page.
                    let bottom = grid.documentSize.height - page.height
                    for y in Array(stride(from: CGFloat.zero, through: bottom, by: 3.5)) + [bottom] {
                        let viewport = page.offsetBy(dx: 0, dy: y)
                        let expected = grid.frames.indices.filter { viewport.intersects(grid.frames[$0]) }
                        precondition(grid.visibleIndices(in: viewport).elementsEqual(expected))
                    }
                }
            }
        }
        let mixed = SwitcherGrid(visibleFrame: area, aspects: Array(repeating: [CGFloat(0.34), 2.35, 2.35], count: 8).flatMap { $0 })
        precondition(mixed.frames.first?.width == SwitcherGrid.minimumWidth)
        for (index, frame) in mixed.frames.enumerated() {
            precondition(frame.maxX <= mixed.documentSize.width && frame.width >= SwitcherGrid.minimumWidth)
            if index % mixed.columns != 0 { precondition(frame.minX - mixed.frames[index - 1].maxX == SwitcherGrid.gap) }
        }
        let shortcut = HotkeyShortcut.parse("cmd+tab")
        func down(active: Bool, visible: Bool, flags: CGEventFlags = .maskCommand) -> HotkeyMonitor.EventTapDecision {
            HotkeyMonitor.eventTapDecision(context: .init(type: .keyDown, keyCode: 125, flags: flags,
                shortcut: shortcut, sessionActive: active), shouldHandleMatchedPress: true, gridVisible: visible)
        }
        precondition(down(active: false, visible: true) == .passThrough)
        precondition(down(active: true, visible: false) == .passThrough)
        precondition(down(active: true, visible: true, flags: [.maskCommand, .maskAlternate]) == .passThrough)
        precondition(down(active: true, visible: true) == .swallowMatchedPress(.init(isReverse: false, arrowKey: 125)))
        entries[1].icon = NSImage(size: CGSize(width: 32, height: 32))
        panel.update(entries: entries, selectedIndex: 1, visibleFrame: area)
        precondition(panel.debugThumbnailImage(windowId: 2) === entries[1].icon)
        let usesGlass = !SystemAccessibilityPreferences.reduceTransparency &&
            ProcessInfo.processInfo.environment["LIQUIDBAR_TEST_SOLID_BACKGROUND"] != "1"
        func checkPills(_ entries: [WindowSwitcherPanel.Entry]) {
            let visible = panel.debugDocumentVisibleRect()
            let expected = entries.compactMap { panel.debugEntryFrame(windowId: $0.windowId) }.filter { visible.intersects($0) }
            let frames = panel.debugPillFrames
            precondition(frames == expected, "Pill layout: \(frames.prefix(2)), expected \(expected.prefix(2)), counts \(frames.count)/\(expected.count)")
            precondition(!panel.debugUsesSharedGlassBackground() && panel.backgroundColor.alphaComponent == 0)
            precondition(!panel.hasShadow && panel.contentView?.layer?.borderWidth == 0)
            precondition(panel.debugRegularGlassCount == (usesGlass ? frames.count : 0))
        }
        let first = panel.debugDocumentVisibleRect()
        checkPills(entries)
        print("Panel \(panel.frame), viewport \(first), regular glass cards \(panel.debugRegularGlassCount)")
        precondition(panel.appearance?.name == .darkAqua)
        for theme in [Theme.light, .system] {
            let themed = WindowSwitcherPanel(theme: theme, glassStyle: .publicClear)
            defer { themed.close() }
            themed.update(entries: Array(entries.prefix(2)), selectedIndex: 0, visibleFrame: area)
            precondition(theme == .light ? themed.appearance?.name == .aqua : themed.appearance == nil)
            precondition(themed.debugRegularGlassCount == (usesGlass ? 2 : 0))
            precondition(themed.debugGridStyle(windowId: 1)?.hasFill == false)
            precondition(themed.debugGridStyle(windowId: 2)?.hasFill == false)
        }
        print("PASS unpainted grid cards in light, dark and system appearances")
        precondition(panel.missingGridThumbnails()?.count == 24 && panel.missingGridThumbnails()?.first == 1)
        precondition(panel.verticalNeighbor(of: 1, direction: 1) == 7)
        guard let initialThumb = panel.debugScrollIndicator else { throw CocoaError(.coderValueNotFound) }
        panel.setSelectedIndex(24)
        precondition(panel.debugScrollIndicator!.minY < initialThumb.minY)
        panel.setSelectedIndex(52)
        let last = panel.debugDocumentVisibleRect()
        checkPills(entries)
        precondition(panel.debugPillCount == 24)
        precondition(panel.debugScrollIndicator!.minY == SwitcherGrid.inset)
        precondition(last.minY > first.minY && last.contains(panel.debugEntryFrame(windowId: 53)!))
        precondition(panel.missingGridThumbnails()?.first == 52 && !panel.missingGridThumbnails()!.contains(0))
        panel.setSelectedIndex(0)
        precondition(panel.debugDocumentVisibleRect() == first && panel.debugScrollIndicator == initialThumb)
        precondition(EventLoop.shouldRunSwitcherThumbnailCapture(sessionIsCurrent: true, panelVisible: true,
            releaseCommitActive: true, layout: .overviewGrid))
        precondition(!EventLoop.shouldRunSwitcherThumbnailCapture(sessionIsCurrent: false, panelVisible: true,
            releaseCommitActive: true, layout: .overviewGrid))

        entries = Array(entries.prefix(12))
        for i in entries.indices {
            let ratio = [1.78, 1.5, 0.72, 2.0, 1.3][i % 5]
            let size = CGSize(width: 260 * ratio, height: 260)
            let image = NSImage(size: size)
            image.lockFocus()
            NSColor(calibratedHue: CGFloat(i) / 12, saturation: 0.56, brightness: 0.62, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor.white.withAlphaComponent(0.5).setFill()
            for y in 1...5 {
                NSRect(x: 18, y: 240 - y * 30, width: Int(size.width) - 36, height: 12).fill()
            }
            image.unlockFocus()
            entries[i].thumbnail = image
            entries[i].icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
            entries[i].aspectRatio = ratio
        }
        entries[0].title = "A very long window title to check that the single-line caption truncates inside its cell"
        let crowded = (0..<37).map { index in
            var entry = entries[index % entries.count]
            entry.windowId = UInt32(index + 1)
            return entry
        }
        if CommandLine.arguments.contains("--switcher-perf") {
            // Time only AppKit preparation. No window enumeration, screen capture,
            // ordering onscreen or bitmap export in the measured intervals.
            let screen = NSScreen.main
            var page = Array(crowded.prefix(24))
            func measure(_ name: String, prepare: () -> Void = {}, body: (Int) -> Void) {
                var samples = [Double]()
                for i in 0..<110 {
                    prepare()
                    let start = CACurrentMediaTime()
                    body(i)
                    panel.contentView?.layoutSubtreeIfNeeded()
                    if i >= 10 { samples.append((CACurrentMediaTime() - start) * 1000) }
                }
                samples.sort()
                print(name, String(format: "median %.4f ms, p95 %.4f ms", samples[49], samples[94]))
            }
            print("Offscreen, 24 cached images, warm panel, screen", screen?.visibleFrame.size ?? .zero)
            measure("Reopen", prepare: {
                panel.releaseRetainedImages()
                page.swapAt(0, 1)
            }) { _ in panel.prewarm(entries: page, selectedIndex: 1, on: screen) }
            panel.update(entries: page, selectedIndex: 0, visibleFrame: area)
            measure("Refresh") { i in panel.update(entries: page, selectedIndex: i % 24, visibleFrame: area) }
            measure("Move") { i in panel.setSelectedIndex(i % 24) }
            panel.update(entries: crowded, selectedIndex: 0, visibleFrame: area)
            let path = [24, 30, 36, 12, 6, 0]
            measure("Scroll one row") { i in panel.setSelectedIndex(path[i % path.count]) }
            precondition(!panel.isVisible)
            return
        }
        func render(_ name: String) throws {
            guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                else { throw CocoaError(.fileWriteUnknown) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
            if name == "switcher-four" {
                // The selected card's light may reach past its edges. Nothing else may.
                let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
                var glow = panel.debugSelectionGlow!.insetBy(dx: -3 * SwitcherGrid.glowRadius, dy: -3 * SwitcherGrid.glowRadius)
                glow.origin.y = view.bounds.height - glow.maxY
                func lit(_ x: Int, _ y: Int) -> Bool { glow.contains(CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)) }
                // After shrinking from 53 windows, no glass may bridge the gap between rows.
                let maxAlpha = stride(from: 0, to: bitmap.pixelsWide, by: 8).filter { !lit($0, bitmap.pixelsHigh / 2) }.map {
                    bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 1
                }.max() ?? 1
                precondition(maxAlpha < 0.05, "Unexpected glass between rows: \(maxAlpha)")
                // Corners outside the glass must remain transparent.
                let inset = Int((SwitcherGrid.inset + 2) * scale)
                for x in [inset, bitmap.pixelsWide - 1 - inset] {
                    for y in [inset, bitmap.pixelsHigh - 1 - inset] where !lit(x, y) {
                        let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1
                        precondition(alpha < 0.05, "Unexpected opacity outside glass at \(x),\(y): \(alpha)")
                    }
                }
            }
        }
        panel.update(entries: Array(entries.prefix(4)), selectedIndex: 2, visibleFrame: area)
        checkPills(Array(entries.prefix(4)))
        let four = entries.prefix(4).compactMap { panel.debugEntryFrame(windowId: $0.windowId) }
        precondition(four.count == 4 && four.allSatisfy { $0.height == four[0].height })
        precondition(four[2].width < four[1].width && four[1].width < four[0].width && four[0].width < four[3].width)
        for i in [0, 2] {
            precondition(four[i].minY == four[i + 1].minY && four[i + 1].minX - four[i].maxX == SwitcherGrid.gap)
            precondition(abs(four[i].minX + four[i + 1].maxX - panel.debugDocumentVisibleRect().width) <= 1)
        }
        print("Uniform height, fitted widths", four.map(\.width))
        try render("switcher-four")
        panel.appearance = NSAppearance(named: .aqua)
        try render("switcher-four-light")
        panel.setSelectedIndex(0)
        precondition(entries.prefix(4).compactMap { panel.debugEntryFrame(windowId: $0.windowId) } == four)
        var resized = Array(entries.prefix(4))
        resized[0].aspectRatio = 0.5
        panel.update(entries: resized, selectedIndex: 0, visibleFrame: area)
        precondition(panel.debugEntryFrame(windowId: resized[0].windowId)!.width == SwitcherGrid.minimumWidth)
        checkPills(resized)
        panel.appearance = NSAppearance(named: .darkAqua)
        precondition(panel.debugScrollIndicator == nil)
        panel.update(entries: entries, selectedIndex: 6, visibleFrame: area)
        precondition(panel.missingGridThumbnails()?.isEmpty == true && panel.debugScrollIndicator == nil)
        checkPills(entries)
        try render("switcher")
        for entry in entries {
            let style = panel.debugGridStyle(windowId: entry.windowId)!
            precondition(style.singleLine && !style.hasFill, "Unexpected caption or fill: \(style)")
            precondition(abs(style.image.width / style.image.height - entry.aspectRatio) < 0.02)
            let cell = panel.debugEntryFrame(windowId: entry.windowId)!
            precondition(abs(style.image.midX - cell.width / 2) <= 1)
            precondition(style.image.minX >= SwitcherGrid.previewInset && cell.height - style.image.maxY >= SwitcherGrid.previewInset)
            precondition(style.outline == CGRect(origin: .zero, size: cell.size))
            let border = panel.debugEntryVisualState(windowId: entry.windowId)!.borderWidth
            precondition(border == (entry.windowId == 7 ? SwitcherGrid.selectionRing : 0))
        }
        // Exercise the full grid with identical synthetic data across designs.
        // Offscreen work excludes the live WindowServer backdrop and GPU.
        let full = Array(crowded.prefix(24))
        panel.update(entries: full, selectedIndex: 0, visibleFrame: area)
        guard let root = panel.contentView, let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds)
            else { throw CocoaError(.fileWriteUnknown) }
        var updates = [Double](), draws = [Double](), moves = [Double]()
        for i in 0..<15 {
            let start = CACurrentMediaTime()
            panel.update(entries: full, selectedIndex: i, visibleFrame: area)
            let updated = CACurrentMediaTime()
            root.cacheDisplay(in: root.bounds, to: pixels)
            let drawn = CACurrentMediaTime()
            for index in 0..<24 { panel.setSelectedIndex(index) }
            let moved = CACurrentMediaTime()
            if i >= 2 {
                updates.append((updated - start) * 1000)
                draws.append((drawn - updated) * 1000)
                moves.append((moved - drawn) * 1000 / 24)
            }
        }
        print("24 previews, median offscreen ms: update \(updates.sorted()[6]), bitmap \(draws.sorted()[6]), move \(moves.sorted()[6])")
        panel.update(entries: crowded, selectedIndex: 10, visibleFrame: area)
        precondition(panel.debugScrollIndicator != nil)
        checkPills(crowded)
        try render("switcher-overflow")
        panel.setSelectedIndex(36)
        checkPills(crowded)
        print("PASS per-window glass, transparent grid, mixed-aspect alignment and reuse over 53 windows")
        precondition(!panel.isVisible)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for style in SwitcherLayoutStyle.allCases {
            let data = try encoder.encode(Config(switcherLayoutStyle: style))
            let restored = try decoder.decode(Config.self, from: data)
            precondition(restored.switcherLayoutStyle == style)
        }
        // Load the actual General tab without showing a window or applying any
        // settings that would affect login items, permissions or the user's profile.
        let settings = SettingsWindowController(configOverride: Config(switcherEnabled: true, switcherLayoutStyle: .heroCarousel))
        defer { settings.close() }
        func layoutPopup(_ view: NSView) -> NSPopUpButton? {
            if let popup = view as? NSPopUpButton,
               popup.itemTitles == SwitcherLayoutStyle.allCases.map({ L10n.tr($0.titleKey) }) { return popup }
            for child in view.subviews {
                if let result = layoutPopup(child) { return result }
            }
            return nil
        }
        guard let tabs = settings.window?.contentViewController as? NSTabViewController,
              let general = tabs.tabViewItems.first?.viewController?.view,
              let popup = layoutPopup(general) else { throw CocoaError(.coderValueNotFound) }
        precondition(popup.isEnabled && popup.titleOfSelectedItem == L10n.tr("Classic Carousel"))
        precondition(popup.action != nil && popup.target === settings && settings.window?.isVisible == false)
        print("PASS General preferences layout picker, saved selection and action")
        let carousel = WindowSwitcherPanel(theme: .dark, glassStyle: .publicClear, layoutStyle: .heroCarousel)
        defer { carousel.close() }
        carousel.prewarm(entries: entries, selectedIndex: 0, on: NSScreen.main)
        precondition(carousel.frame.height == 452 && !carousel.debugUsesSharedGlassBackground())
        precondition(carousel.debugPillCount == 0 && carousel.missingGridThumbnails() == nil)
        precondition(carousel.debugScale(windowId: 1) == 1.07)
        precondition(carousel.debugEntryFrame(windowId: 1)!.width > carousel.debugEntryFrame(windowId: 3)!.width)
        carousel.setSelectedIndex(6)
        let centered = carousel.debugEntryFrame(windowId: 7)!
        let viewport = carousel.debugDocumentVisibleRect()
        precondition(abs(centered.midX - viewport.midX) < 1, "Carousel center: \(centered), viewport \(viewport)")
        precondition(carousel.debugScale(windowId: 1) == 1 && carousel.debugScale(windowId: 7) == 1.07)
        if let root = carousel.contentView, let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("carousel.png"))
        }
        carousel.setSelectedIndex(entries.count - 1)
        precondition(carousel.debugDocumentVisibleRect().contains(carousel.debugEntryFrame(windowId: 12)!))
        carousel.setSelectedIndex(0)
        precondition(carousel.debugDocumentVisibleRect().minX == 0 && !carousel.isVisible)
        print("PASS layout config round trips, classic carousel zoom, centering and endpoints")
        let shelf = WindowSwitcherPanel(theme: .dark, glassStyle: .publicRegular, layoutStyle: .compactShelf)
        defer { shelf.close() }
        shelf.update(entries: entries, selectedIndex: 0)
        shelf.setSelectedIndex(11)
        precondition(shelf.debugDocumentVisibleRect().contains(shelf.debugEntryFrame(windowId: 12)!))
        precondition(shelf.missingGridThumbnails() == nil)
        precondition(shelf.debugUsesSharedGlassBackground() && shelf.debugPillCount == 0)
        print("PASS offscreen switcher layout, vertical traversal, scrolling, visible capture and thumbnail reuse")
    }

    /// Draws bars with pins at either end, and times the layout with and without them.
    @MainActor static func checkPins(_ output: URL) throws {
        let icons = IconCache()
        let sheet = NSImage(size: NSSize(width: 1200, height: 160))
        var rows: [NSBitmapImageRep] = []
        for (side, count, pinned) in [(PinnedAppsSide.left, 4, true), (.right, 4, true), (.left, 14, true), (.left, 4, false)] {
            var config = Config()
            config.pinnedAppsSide = side
            let pins: [TaskbarItem] = !pinned ? [] : [
                .pinnedApp(bundleId: "com.apple.finder", screenId: 1, state: .init(name: "Finder", isRunning: true, badge: "3")),
                .window(id: WindowId(99), bundleId: "com.apple.Safari", title: "Page", appName: "Safari", isHidden: false,
                        isMinimized: false, screenId: 1, pin: .init(name: "Safari", isRunning: true, badge: "99+")),
                .pinnedApp(bundleId: "com.apple.calculator", screenId: 1, state: .init(name: "Calculator", showsLabel: true, badge: "")),
            ]
            let windows = (0..<count).map { index -> TaskbarItem in
                .window(id: WindowId(UInt32(index + 1)), bundleId: "com.apple.TextEdit", title: "Document \(index + 1)",
                        appName: "TextEdit", isHidden: false, isMinimized: false, screenId: 1)
            }
            let items = PinnedAppsComposer.compose(launchers: [], pins: pins, items: windows,
                                                   trailing: [.customText(id: "system.cpu", text: "33%", screenId: 1)], side: side)
            let renderer = NativeBarRenderer()
            renderer.registerPanel(displayId: 1, barWidth: 1200, barHeight: 32, scale: 2)
            renderer.updateItems(items, config: config, iconCache: icons, displayId: 1)
            let view = NativeBarView(frame: NSRect(x: 0, y: 0, width: 1200, height: 32))
            view.configure(scale: 2)
            guard let snapshot = renderer.snapshot(displayId: 1) else { throw CocoaError(.fileReadUnknown) }
            view.applySnapshot(snapshot, fontSize: CGFloat(config.fontSize), barHeight: 32)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileReadUnknown) }
            context.cgContext.setFillColor(NSColor(white: 0.16, alpha: 1).cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 1200, height: 32))
            view.layer?.render(in: context.cgContext)
            // Text fields draw themselves, so they are missing from the layer pass.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            func drawText(in parent: NSView) {
                for child in parent.subviews where !child.isHidden {
                    if let field = child as? NSTextField, let cell = field.cell {
                        context.cgContext.saveGState()
                        let origin = field.convert(NSPoint(x: 0, y: field.isFlipped ? field.bounds.height : 0), to: view)
                        context.cgContext.translateBy(x: origin.x, y: origin.y + (field.isFlipped ? field.bounds.height : 0))
                        if field.isFlipped { context.cgContext.scaleBy(x: 1, y: -1) }
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: field.isFlipped)
                        cell.draw(withFrame: field.bounds, in: field)
                        context.cgContext.restoreGState()
                    }
                    drawText(in: child)
                }
            }
            drawText(in: view)
            NSGraphicsContext.restoreGraphicsState()
            rows.append(bitmap)
            let start = clock()
            for turn in 0..<200 {
                config.maxTitleWidth = 120 + turn % 2
                renderer.updateItems(items, config: config, iconCache: icons, displayId: 1)
            }
            print("Bar layout CPU ms side=\(side) windows=\(count) pins=\(pins.count)",
                  Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC) / 200)
            renderer.shutdown()
        }
        sheet.lockFocus()
        NSColor(white: 0.16, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 160).fill()
        for (index, row) in rows.enumerated() { row.draw(in: NSRect(x: 0, y: 124 - index * 40, width: 1200, height: 32)) }
        sheet.unlockFocus()
        guard let data = sheet.tiffRepresentation, let image = NSBitmapImageRep(data: data) else { throw CocoaError(.fileReadUnknown) }
        try image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("pins.png"))
        print("PASS pins drawn at either end")
    }

    @MainActor static func checkDrawer(_ output: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try checkSwitcherGrid(output)
        checkZoneOverlay()
        let renderer = NativeBarRenderer()
        renderer.registerPanel(displayId: 1, barWidth: 300, barHeight: 32, scale: 2)
        defer { renderer.shutdown() }
        let indicator = TaskbarItem.customText(id: "workspace.1", text: "1/2 · Halves", screenId: 1)
        for icons in [false, true] {
            var cfg = Config()
            cfg.iconsOnly = icons
            renderer.updateItems([indicator], config: cfg, iconCache: IconCache(), displayId: 1)
            guard let badge = renderer.snapshot(displayId: 1)?.items.first else { throw CocoaError(.fileReadUnknown) }
            precondition(badge.title == "1/2 · Halves" && badge.titleRect.width > 48)
        }
        let preview = ZoneDragController.miniature(ZoneLayout(name: "Sidecar", zones: ZoneLayout.sidebar))
        guard let image = preview.tiffRepresentation, let bitmap = NSBitmapImageRep(data: image) else { throw CocoaError(.fileReadUnknown) }
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("sidecar.png"))
        print("PASS desktop badge text, icon-only mode and offscreen layout miniature")
        let rows = ProcessUsage.parse("""
            10 1 4.2 300 ?? /bin/codex
            11 10 106.6 41200 ?? /Applications/Chrome Helper
            12 1 46.5 3200000 ?? /Applications/Firefox
            13 1 19.4 450000 ?? /usr/bin/WindowServer
            14 1 14.7 651233 ?? /Applications/Ghostty
            15 1 8.8 6019 ?? /usr/bin/Long name for a process that would otherwise overflow
            """)
        let session = AgentProcessSession(id: UUID(), service: "Codex", title: "Review dashboard and browser workers")
        let leaders = ProcessUsage.leaders(rows: rows, metric: .cpu, sessions: [10: session]) { _ in nil }
        precondition(leaders.count == 5 && leaders.first?.amount == ProcessUsage.cpuText(110.8))
        precondition(ProcessUsage.cpuText(170.3, cores: 10) == "17.0%" && ProcessUsage.cpuText(100, cores: 10) == "10.0%")
        let ram = ProcessUsage.leaders(rows: rows, metric: .ram) { _ in "Project" }
        precondition(ram.first?.name == "Firefox")
        let cache = PuckLeaders { [.cpu: leaders, .ram: ram] }
        let first = cache.refresh()
        precondition(first != nil && cache.refresh() == first)
        let deadline = Date().addingTimeInterval(1)
        while cache.cached(.cpu).isEmpty && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(cache.cached(.cpu) == leaders && cache.cached(.ram) == ram && cache.refresh() == nil)
        print("PASS: shared CPU and RAM sample, simultaneous requests and repeat hover")
        var visuals: [String: SystemIndicatorVisual] = [:]
        for (metric, value, text) in [(SystemIndicatorMetric.cpu, 38, "38%"), (.gpu, 24, "24%"),
                                     (.ram, 72, "72%"), (.thermal, 54, "54°C"), (.claude, 67, "67%")] {
            visuals[metric.id] = SystemIndicatorVisual(metric: metric, mode: .graph, label: metric.label,
                valueText: text, valuePercent: Float(value), history: [15,21,17,24,42,32,29,53,44,38,31,15,20,35,84,68,74,39,32,26,33,48,Float(value)],
                severity: 0.2, toolTipOverride: metric == .claude ? "Work\nWeekly   67% remaining\n5 hours   88% remaining" : nil)
        }
        let panel = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = MetricDrawer()
        panel.contentView = view
        func render(_ name: String, _ data: MetricDrawerContent, dark: Bool = true) throws {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.setContentSize(data.size)
            view.update(data)
            for side in [Position.top, .bottom, .left, .right] {
                let screen = NSRect(x: -1440, y: 0, width: 1440, height: 900)
                let frame = TaskbarToolTipPanel.frame(size: data.size, anchorRect: NSRect(x: -50, y: 4, width: 44, height: 32),
                                                     screenFrame: screen, position: side)
                precondition(screen.contains(frame))
            }
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
        }
        var cpu = visuals["system.cpu"]!
        let zero = [UInt32](repeating: 0, count: Int(CPU_STATE_MAX))
        var ticks = zero
        ticks[Int(CPU_STATE_USER)] = 24
        ticks[Int(CPU_STATE_NICE)] = 3
        ticks[Int(CPU_STATE_SYSTEM)] = 11
        ticks[Int(CPU_STATE_IDLE)] = 62
        cpu.cpuShare = CPUShare(previous: zero, current: ticks)
        precondition(cpu.cpuShare?.user == 27 && cpu.cpuShare?.system == 11 && cpu.cpuShare?.idle == 62)
        precondition(CPUShare(previous: zero, current: zero) == nil)
        var wrapped = zero
        wrapped[Int(CPU_STATE_USER)] = UInt32.max
        precondition(CPUShare(previous: wrapped, current: zero)?.active == 100)
        precondition(MetricDrawerContent(cpu, visuals: visuals).breakdown.count == 3)
        let bar = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
        bar.configure(scale: 2)
        renderer.updateItems([.customText(id: cpu.metric.id, text: "38%", screenId: 1),
                              .customText(id: "ordinary", text: "Notes", screenId: 1)],
                             config: Config(), iconCache: IconCache(), displayId: 1, systemIndicatorVisuals: visuals)
        guard let snapshot = renderer.snapshot(displayId: 1) else { throw CocoaError(.fileReadUnknown) }
        bar.applySnapshot(snapshot, fontSize: 13, barHeight: 32, systemIndicatorVisuals: visuals)
        let initialLayers = bar.debugRetainedLayerOrder()
        let fixture: [TaskbarItem] = [1, 2].map {
            .window(id: WindowId($0), bundleId: "com.example.fixture", title: "Test", appName: "Example",
                    isHidden: false, isMinimized: false, screenId: 1)
        }
        func layout(_ items: [TaskbarItem], focus: UInt32? = nil, dot: Bool = false,
                    tabbed: Bool = false) -> NativeBarSnapshot {
            var config = Config()
            config.iconsOnly = false
            config.tabbedTaskbarEnabled = tabbed
            config.focusIndicatorStyle = dot ? .dot : .tile
            renderer.updateItems(items, config: config, iconCache: IconCache(), displayId: 1,
                                 focus: FocusInfo(windowId: focus, bundleId: nil, tabGroupId: nil))
            var result = renderer.snapshot(displayId: 1)!
            result.items[0].icon = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
            return result
        }
        let pair = layout(fixture, focus: 1)
        do {
            // Bottom-edge press: delivered straight to the bar, never to window activation.
            let edgeBar = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
            edgeBar.configure(scale: 2)
            edgeBar.applySnapshot(pair, fontSize: 13, barHeight: 32)
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 32),
                                styleMask: .borderless, backing: .buffered, defer: true)
            host.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
            host.contentView!.addSubview(edgeBar)
            var clicked: [Int] = []
            edgeBar.onItemClicked = { index, _ in clicked.append(index) }
            var active = false
            let root = host.contentView!.superview ?? host.contentView!
            func press(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) -> Bool {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                                               timestamp: 0, windowNumber: host.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!
                return LiquidBarPanel.routePrimaryPress(event, root: root, bar: edgeBar, active: &active)
            }
            let target = edgeBar.debugItemRects().first!.midX
            precondition(press(.leftMouseDown, x: target, y: 0.02) && active)
            precondition(press(.leftMouseUp, x: target, y: 0.02) && !active)
            precondition(clicked == [0], "edge click \(clicked)")
            precondition(!press(.leftMouseUp, x: target, y: 0.02) && !press(.leftMouseDragged, x: target, y: 1))
            precondition(!press(.leftMouseDown, x: target, y: 40), "outside the bar stays with AppKit")
            let control = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: target, y: 0.02),
                                             modifierFlags: .control, timestamp: 0, windowNumber: host.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            precondition(!LiquidBarPanel.routePrimaryPress(control, root: root, bar: edgeBar, active: &active) && !active,
                         "control-click keeps AppKit's context menu")
            print("PASS bottom-edge press reaches bar view")
        }
        let single = layout([fixture[1]], focus: 2)
        let unfocused = layout([fixture[1]])
        let dot = layout([fixture[1]], focus: 2, dot: true)
        bar.applySnapshot(pair, fontSize: 13, barHeight: 32)
        precondition(bar.prepareClose(in: [3]) == nil)
        let unchanged = bar.prepareClose(in: [1])!
        unchanged(.balancedSpring)
        precondition(bar.debugRetainedLayerOrder() == initialLayers)
        // Same two-window to one-window reflow in each arm.
        func replay(_ animate: Bool) -> Double {
            let started = clock()
            for _ in 0..<30 {
                bar.applySnapshot(pair, fontSize: 13, barHeight: 32)
                let close = animate ? bar.prepareClose(in: [1]) : nil
                bar.applySnapshot(single, fontSize: 13, barHeight: 32)
                close?(.balancedSpring)
            }
            return Double(clock() - started) * 1000 / Double(CLOCKS_PER_SEC) / 30
        }
        let before = replay(false)
        let animated = (replay(true) + replay(true)) / 2
        // Let the last rapid close finish before timing the unanimated arm.
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        let baseline = (before + replay(false)) / 2
        print("Offscreen snapshot CPU ms baseline", baseline, "with close feedback", animated)
        // Offscreen layers discard animations at commit. Inspect the pending
        // transaction, then commit and verify that its layers are released.
        CATransaction.begin()
        bar.applySnapshot(pair, fontSize: 13, barHeight: 32)
        let close = bar.prepareClose(in: [1])!
        bar.applySnapshot(single, fontSize: 13, barHeight: 32)
        close(.balancedSpring)
        precondition(bar.debugRetainedLayerOrder() == initialLayers + ["close-glint"])
        let root = bar.layer!
        let glint = root.sublayers!.first { $0.name == "close-glint" }!
        precondition(glint.sublayers?.first?.animation(forKey: "gather") != nil,
                     "glint keys \(glint.animationKeys() ?? []) child \(glint.sublayers?.count ?? 0) icon \(pair.items[0].icon != nil) child keys \(glint.sublayers?.first?.animationKeys() ?? [])")
        precondition(glint.animation(forKey: "pinch")?.duration == 0.24)
        let survivor = root.sublayers!.flatMap { $0.sublayers ?? [] }.first { $0.name == "item-window-2" }
        precondition(survivor?.animation(forKey: "close-slide") != nil)
        let label = bar.subviews.flatMap { $0.subviews }.first { !$0.isHidden && $0 is NSTextField }
        precondition(label?.layer?.animation(forKey: "close-slide") != nil)
        func checkFocusMotion(_ snapshot: NativeBarSnapshot) {
            let index = snapshot.decorations.firstIndex { $0.kind == .focus }!
            let plate = root.sublayers![0].sublayers![index]
            guard let itemMove = survivor?.animation(forKey: "close-slide") as? CABasicAnimation,
                  let plateMove = plate.animation(forKey: "close-slide") as? CABasicAnimation,
                  let itemStart = itemMove.fromValue as? CGPoint, let itemEnd = itemMove.toValue as? CGPoint,
                  let plateStart = plateMove.fromValue as? CGPoint, let plateEnd = plateMove.toValue as? CGPoint else {
                preconditionFailure("The focus highlight jumped ahead of the surviving item")
            }
            precondition(itemMove.beginTime == plateMove.beginTime && itemMove.duration == plateMove.duration)
            // The icon tracks the leading edge. The tile and dot track the
            // center, so a widened surviving item has a shorter center path.
            let widthChange = snapshot.items[0].rect.width - pair.items[1].rect.width
            precondition(abs((itemStart.x - itemEnd.x) - (plateStart.x - plateEnd.x) - widthChange / 2) < 1)
            precondition(abs(plateStart.x - pair.items[1].rect.midX) < 1)
            precondition(abs(plateEnd.x - snapshot.items[0].rect.midX) < 1)
            precondition(plate.animation(forKey: "close-focus") != nil)
        }
        checkFocusMotion(single)
        let startTime = survivor!.animation(forKey: "close-slide")!.beginTime
        bar.applySnapshot(unfocused, fontSize: 13, barHeight: 32)
        bar.applySnapshot(dot, fontSize: 13, barHeight: 32)
        checkFocusMotion(dot)
        precondition(survivor!.animation(forKey: "close-slide")!.beginTime == startTime)
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        precondition(bar.debugRetainedLayerOrder() == initialLayers)
        precondition(survivor?.animation(forKey: "close-slide") == nil)
        CATransaction.begin()
        let alreadyFocused = layout(fixture, focus: 2)
        bar.applySnapshot(alreadyFocused, fontSize: 13, barHeight: 32)
        let backgroundClose = bar.prepareClose(in: [1])!
        bar.applySnapshot(single, fontSize: 13, barHeight: 32)
        backgroundClose(.balancedSpring)
        let focusIndex = single.decorations.firstIndex { $0.kind == .focus }!
        let retainedFocus = root.sublayers![0].sublayers![focusIndex]
        precondition(retainedFocus.animation(forKey: "close-slide") != nil)
        precondition(retainedFocus.animation(forKey: "close-focus") == nil)
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))

        CATransaction.begin()
        let tabs = layout(fixture, focus: 1, tabbed: true)
        let expanded = layout([fixture[1]], focus: 2, tabbed: true)
        bar.applySnapshot(tabs, fontSize: 13, barHeight: 32)
        let expand = bar.prepareClose(in: [1])!
        bar.applySnapshot(expanded, fontSize: 13, barHeight: 32)
        expand(.balancedSpring)
        let tileIndex = expanded.decorations.firstIndex { $0.kind == .focus }!
        let tile = root.sublayers![0].sublayers![tileIndex]
        let scale = tile.animation(forKey: "close-width") as? CABasicAnimation
        guard let ratio = (scale?.fromValue as? NSNumber)?.doubleValue else {
            preconditionFailure("Missing focus tile expansion \(tabs.items[1].rect.width) to \(tile.bounds.width)")
        }
        precondition(ratio < 1 && abs(ratio * tile.bounds.width - tabs.items[1].rect.width) < 1)
        precondition(scale?.beginTime == survivor?.animation(forKey: "close-slide")?.beginTime)
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        precondition(tile.animationKeys()?.isEmpty != false)

        func replayOpen(_ animate: Bool) -> Double {
            let started = clock()
            for _ in 0..<30 {
                bar.applySnapshot(single, fontSize: 13, barHeight: 32)
                let open = animate ? bar.prepareOpen(in: [1]) : nil
                bar.applySnapshot(pair, fontSize: 13, barHeight: 32)
                open?(.balancedSpring)
            }
            return Double(clock() - started) * 1000 / Double(CLOCKS_PER_SEC) / 30
        }
        let openBefore = replayOpen(false)
        let openAnimated = (replayOpen(true) + replayOpen(true)) / 2
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.32))
        print("Offscreen opening CPU ms baseline", (openBefore + replayOpen(false)) / 2, "with motion", openAnimated)

        // Open a folder ahead of another window, then deliver focus late.
        CATransaction.begin()
        bar.applySnapshot(single, fontSize: 13, barHeight: 32)
        let open = bar.prepareOpen(in: [1])
        bar.applySnapshot(alreadyFocused, fontSize: 13, barHeight: 32)
        open(.balancedSpring)
        let incoming = root.sublayers!.flatMap { $0.sublayers ?? [] }.first { $0.name == "item-window-1" }!
        let lift = incoming.animation(forKey: "open-lift") as! CABasicAnimation
        precondition(lift.duration == 0.20 && incoming.animation(forKey: "open-fade") != nil)
        precondition((lift.fromValue as! CGPoint).y == (lift.toValue as! CGPoint).y - 5)
        precondition(survivor?.animation(forKey: "close-slide")?.beginTime == lift.beginTime)
        precondition(survivor?.animation(forKey: "open-fade") == nil)
        bar.applySnapshot(pair, fontSize: 13, barHeight: 32)
        let newFocus = root.sublayers![0].sublayers![pair.decorations.firstIndex { $0.kind == .focus }!]
        let newTitle = bar.subviews.flatMap { $0.subviews }.first { !$0.isHidden && $0 is NSTextField }!.layer!
        for part in [newFocus, newTitle, incoming] {
            precondition(part.animation(forKey: "open-lift")?.beginTime == lift.beginTime)
            let fade = part.animation(forKey: "open-fade") as! CABasicAnimation
            precondition(fade.duration == lift.duration && (fade.fromValue as! NSNumber).floatValue > 0)
        }
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.32))
        precondition(incoming.animationKeys()?.isEmpty != false)
        bar.prepareOpen(in: [1])(.balancedSpring)
        precondition(incoming.animation(forKey: "open-lift") == nil)
        print("PASS opening item, neighbor motion, late focus, duplicate suppression and cleanup")
        bar.applySnapshot(snapshot, fontSize: 13, barHeight: 32, systemIndicatorVisuals: visuals)
        do {
            // Quitting an app removes several windows in one refresh. Each animates.
            let three: [TaskbarItem] = [1, 2, 3].map {
                .window(id: WindowId($0), bundleId: "com.example.fixture", title: "Test", appName: "Example",
                        isHidden: false, isMinimized: false, screenId: 1)
            }
            let quitBar = NativeBarView(frame: NSRect(x: 0, y: 0, width: 300, height: 32))
            quitBar.configure(scale: 2)
            let quitLayers = quitBar.debugRetainedLayerOrder()
            CATransaction.begin()
            quitBar.applySnapshot(layout(three, focus: 1), fontSize: 13, barHeight: 32)
            let quit = quitBar.prepareClose(in: [1, 2])!
            quitBar.applySnapshot(layout([three[2]], focus: 3), fontSize: 13, barHeight: 32)
            quit(.balancedSpring)
            precondition(quitBar.debugRetainedLayerOrder() == quitLayers + ["close-glint", "close-glint"],
                         "quit glints \(quitBar.debugRetainedLayerOrder())")
            CATransaction.commit()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            precondition(quitBar.debugRetainedLayerOrder() == quitLayers)
            precondition(!EventLoop.isLiveWindowOwner(getpid(), destroying: [getpid(): 0]))
            precondition(!EventLoop.isLiveWindowOwner(0, destroying: [:]))
            print("PASS multi-window quit animates every closing item")
        }
        print("PASS close feedback, late focus, preserved selection, tab expansion and cleanup")
        bar.setTestHoverIndex(0)
        precondition(bar.debugPendingToolTipIndex == 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        precondition(bar.debugPendingToolTipIndex == nil)
        bar.setTestHoverIndex(1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))
        precondition(bar.debugPendingToolTipIndex == 1)
        bar.setTestHoverIndex(nil)
        precondition(bar.debugPendingToolTipIndex == nil)
        print("PASS: immediate puck dispatch, ordinary tooltip delay, cancellation")
        try render("instant", MetricDrawerContent(cpu, visuals: visuals))
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            let start = clock()
            for _ in 0..<40 { view.cacheDisplay(in: view.bounds, to: bitmap) }
            print("Mean CPU ms per warm offscreen summary draw", Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC) / 40)
        }
        try render("cpu", MetricDrawerContent(cpu, visuals: visuals, leaders: leaders))
        try render("ram", MetricDrawerContent(visuals["system.ram"]!, visuals: visuals, leaders: ram), dark: false)
        try render("agent", MetricDrawerContent(visuals["system.claude"]!, visuals: visuals, profiles: "Personal   5h 42% · 7d 60%"))
        var claude = visuals["system.claude"]!
        claude.toolTipOverride = "Personal\nWeekly: 67% left · resets 12/16/26, 3:00 AM"
        let weekly = AIUsageWindow(usedPercent: 33, durationMinutes: 10080, resetsAt: Date().addingTimeInterval(240000))
        var primary = AIUsageSnapshot(service: .claude, fiveHour: nil, weekly: weekly, fetchedAt: Date())
        var secondary = primary
        secondary.fetchedAt = Date().addingTimeInterval(-90000)
        secondary.weekly?.usedPercent = 58
        claude.accounts = [.init(name: "Personal", reading: primary, named: true),
                           .init(name: "Team", reading: secondary, named: true)]
        let accounts = MetricDrawerContent(claude, visuals: visuals)
        precondition(accounts.lines.isEmpty && accounts.accounts.map(\.name) == ["Personal", "Team"])
        try render("accounts", accounts)
        primary.fiveHour = .init(usedPercent: 18, durationMinutes: 300, resetsAt: Date().addingTimeInterval(3600))
        claude.accounts[0] = .init(name: "Personal", reading: primary, named: true)
        try render("account-windows", MetricDrawerContent(claude, visuals: visuals), dark: false)
        var codex = visuals["system.codex"] ?? claude
        codex.metric = .codex
        codex.label = "Codex"
        codex.accounts = [.init(name: "Codex", reading: secondary, named: true),
                          .init(name: "old", reading: nil, named: true, signedOut: true),
                          .init(name: "work", reading: primary, named: true)]
        let codexRows = MetricDrawerContent(codex, visuals: visuals)
        precondition(codexRows.accounts.map(\.status) == [nil, L10n.tr("Signed out"), nil])
        try render("codex-accounts", codexRows)
        cpu.valueText = "--"
        cpu.valuePercent = nil
        try render("missing", MetricDrawerContent(cpu, visuals: [:]))
        view.update(nil)
        precondition(view.content == nil && !panel.isVisible && !app.isActive)
        print("PASS: hidden metric drawer, process ranking, missing data, placement and dismissal")
    }

    @MainActor static func checkProgressiveFrames() {
        let bar = NSRect(x: 0, y: 0, width: 1200, height: 32)
        precondition(EventLoop.approachingBar(bar, from: .init(x: 50, y: 140), to: .init(x: 45, y: 50)))
        precondition(!EventLoop.approachingBar(bar, from: .init(x: 50, y: 45), to: .init(x: 45, y: 50)))
        let service = Service()
        let big = CGSize(width: 462, height: 260)
        let small = CGSize(width: 320, height: 180)
        service.pruneToLiveWindowIds([7])
        let image = NSImage(size: small)
        service.debugStoreCachedThumbnail(windowId: 7, targetSizePoints: small, image: image)
        precondition(service.firstFrame(windowId: 7, targetSizePoints: big) === image)
        precondition(service.cachedThumbnail(windowId: 7, targetSizePoints: big) == nil)
        precondition(!service.prepareIfMissing(windowId: 7, size: big, scale: 2))
        var calls = 0
        service.debugCaptureHandler = { _ in calls += 1 }
        service.prefetchWindowThumbnail(windowId: 7, targetSizePoints: big, screenScale: 2)
        precondition(calls == 1)
        service.debugStoreCachedThumbnail(windowId: 7, targetSizePoints: big, image: NSImage(size: big))
        func size(_ target: CGSize) -> CGSize {
            service.refreshRequest(.init(key: Service.requestKey(windowId: 7, targetSizePoints: target),
                windowId: 7, targetSizePoints: target, screenScale: 2, producer: .interactive, generation: 0)).targetSizePoints
        }
        precondition(size(small) == big)
        precondition(size(.init(width: 260, height: 250)) == .init(width: 260, height: 250))
        service.pruneToLiveWindowIds([])
        precondition(service.firstFrame(windowId: 7, targetSizePoints: small) == nil)
        let rows = ProcessUsage.parse("10 1 1.0 200 ?? codex         \n11 10 2.0 500 ?? worker      ", compact: true)
        precondition(rows[10]?.agent == "Codex" && rows[11]?.name == "worker")
        let fixture = ProcessUsage.parse("""
        10 1 2.5 500 ?? /opt/claude/versions/2.0
        11 10 7.5 100 ?? /bin/worker
        12 1 10.0 100 ?? /Applications/터미널 도구
        13 13 1.0 30 ?? /bin/cycle
        14 1 4.0 40 ?? /bin/test
        15 1 5.0 50 ?? /bin/WindowServer
        16 1 6.0 60 ?? /bin/other
        """)
        let leaders = ProcessUsage.leaders(rows: fixture, metric: .cpu) { _ in nil }
        precondition(leaders.map(\.score) == [10, 10, 6, 5, 4])
        precondition(leaders[0].name == "Claude #10" && leaders[1].name == "터미널 도구" && leaders[3].name == "WindowServer")
        print("PASS progressive display, independent prewarm, compatible refresh, pruning and compact process names")
    }

    // Opt-in, read-only. Never launch Finder, open folders or log window titles.
    @MainActor static func checkFinderInventory() throws {
        guard AXIsProcessTrusted(), getenv("LIQUIDBAR_DISABLE_AX_QUERIES") == nil,
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        else { throw CocoaError(.fileReadNoPermission) }
        let observer = AXObserverService()
        observer.start { _ in }
        let limit = Date().addingTimeInterval(2)
        while observer.debugFinderNotifications.isEmpty && Date() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let events = observer.debugFinderNotifications
        observer.stop()
        guard !events.isEmpty else { throw CocoaError(.fileReadUnknown) }
        print("Finder registered creation", events.contains(kAXWindowCreatedNotification),
              "focus", events.contains(kAXFocusedWindowChangedNotification),
              "main", events.contains(kAXMainWindowChangedNotification))
        let manager = WindowManager()
        let config = Config()
        let initial = manager.enumerate(config: config)
        let expected = Set(initial.map { $0.id.raw })
        var results = [[Double](), [Double]()]
        for b in [0, 1, 1, 0, 0, 1, 1, 0] {
            let start = CACurrentMediaTime()
            if b == 0 { manager.invalidateEnumerationCaches() }
            else { manager.invalidateCreationSources([finder.processIdentifier]) }
            let windows = manager.enumerate(config: config)
            let ms = (CACurrentMediaTime() - start) * 1000
            results[b].append(ms)
            print("Inventory", b, "ms", ms, "same IDs", Set(windows.map { $0.id.raw }) == expected)
        }
        for group in results {
            let sorted = group.sorted()
            print("Median ms", (sorted[1] + sorted[2]) / 2)
        }
    }

    @MainActor static func checkResizeLatency() {
        let service = AXObserverService()
        let queue = WindowRefreshQueue()
        let reference = WindowRefreshQueue()
        let workspace = WindowRefreshQueue()
        let start = CACurrentMediaTime()
        var oldMS = 0.0
        var elapsed = [Double]()
        reference.schedule(after: 0.02) {
            workspace.schedule(after: 0.03) { oldMS = (CACurrentMediaTime() - start) * 1000 }
        }
        let receive: AXObserverService.EventHandler = { batch in
            precondition(batch.requiresImmediateRefresh)
            queue.schedule(after: batch.requiresImmediateRefresh ? 0 : 0.03) {
                elapsed.append((CACurrentMediaTime() - start) * 1000)
            }
        }
        service.debugEnqueue(.titleChanged, deliver: receive)
        service.debugEnqueue(.windowResized, deliver: receive)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        for _ in 0..<50 { service.debugEnqueue(.windowResized, deliver: receive) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        service.stop()
        precondition(elapsed.count == 1 && elapsed[0] < oldMS)
        let drag = AXObserverService.EventBatch(reasons: [.windowResized], sourcePids: [],
            notifications: [], observedGeometryChangeWhilePrimaryButtonDown: true)
        precondition(!drag.requiresImmediateRefresh)
        print("Synthetic resize queue ms former quiet", oldMS, "current", elapsed[0])
    }

    @MainActor static func checkOpeningLatency() {
        let service = AXObserverService()
        let queue = WindowRefreshQueue()
        let reference = WindowRefreshQueue()
        let referenceWorkspace = WindowRefreshQueue()
        var batches = [Set<AXObserverService.EventReason>]()
        var elapsed = [Double]()
        var oldMS = 0.0
        let start = CACurrentMediaTime()
        // Replay the former quiet 20 + 30 ms path on independent queues.
        reference.schedule(after: 0.02) {
            referenceWorkspace.schedule(after: 0.03) {
                oldMS = (CACurrentMediaTime() - start) * 1000
            }
        }
        let receive: AXObserverService.EventHandler = { batch in
            batches.append(batch.reasons)
            queue.schedule(after: batch.reasons.contains(.windowCreated) ? 0 : 0.03) {
                elapsed.append((CACurrentMediaTime() - start) * 1000)
            }
            queue.schedule(after: 0.03) { preconditionFailure("Late activity postponed creation") }
        }
        service.debugEnqueue(.titleChanged, deliver: receive)
        service.debugEnqueue(.windowCreated, deliver: receive)
        service.debugEnqueue(.windowResized, deliver: receive)
        RunLoop.current.run(until: Date().addingTimeInterval(0.10))
        precondition(batches == [[.titleChanged, .windowCreated, .windowResized]])
        precondition(elapsed.count == 1 && elapsed[0] < oldMS)
        print("Synthetic creation queue ms former quiet", oldMS, "current", elapsed[0])
        // A title waiting behind the 250 ms throttle cannot trap a creation.
        service.debugEnqueue(.titleChanged, deliver: receive)
        for _ in 0..<50 { service.debugEnqueue(.windowCreated, deliver: receive) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        precondition(batches.count == 2 && batches[1] == [.windowCreated, .titleChanged])
        precondition(elapsed.count == 2 && elapsed[1] - elapsed[0] >= 79)
        precondition(AXObserverService.flushDelay(now: 100.01, lastFlushAt: 100, minimumDelay: 0,
                                                  minimumFlushInterval: 0.08) > 0.069)
        service.debugEnqueue(.titleChanged, deliver: receive)
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        precondition(batches.count == 2)
        service.stop()
        queue.schedule(after: 0) { preconditionFailure("Cancelled refresh ran") }
        queue.cancel()
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        precondition(batches.count == 2)
        let finder = AXObserverService()
        var reasons = [AXObserverService.EventBatch]()
        let record: AXObserverService.EventHandler = { reasons.append($0) }
        finder.debugEnqueue(.titleChanged, deliver: record)
        finder.debugEnqueue(.mainWindowChanged, finder: true, deliver: record)
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        finder.debugEnqueue(.windowCreated, finder: true, deliver: record)
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        precondition(reasons.count == 2 && reasons.last?.creationSources == [42])
        let mixed = AXObserverService.EventBatch(reasons: [.windowCreated, .applicationHidden],
                                                 sourcePids: [42], notifications: [])
        precondition(mixed.creationSources == nil && mixed.invalidatesEnumerationCaches)
        finder.stop()
        print("PASS creation priority, Finder focus before creation, batching, title throttling and cancellation")
    }

    @MainActor static func checkQuietWork() {
        for observing in [false, true] {
            for fast in [false, true] {
                for quiet in [0.0, 9.99, 10, 3600] {
                    for drag in [false, true] {
                        let cadence = EventLoop.pollCadence(
                            quietSeconds: quiet, observing: observing, dragging: drag, needsFastTick: fast
                        )
                        let slow = observing && quiet >= 10 && !fast && !drag
                        precondition(cadence.tick == (drag ? 0.1 : slow ? 0.5 : 0.2))
                        precondition(cadence.fallback == (slow ? 2 : 0.8))
                    }
                }
            }
        }
        let service = Service()
        let small = CGSize(width: 180, height: 100)
        let big = CGSize(width: 360, height: 200)
        let wide = CGSize(width: 400, height: 80)
        let now = CFAbsoluteTimeGetCurrent()
        service.pruneToLiveWindowIds(Set(1...10))
        for id: UInt32 in 1...10 {
            let image = NSImage(size: small)
            service.debugStoreCachedThumbnail(windowId: id, targetSizePoints: small, image: image, capturedAt: now - 120)
            service.debugStoreLastGoodThumbnail(windowId: id, image: image, sizePoints: small, capturedAt: now - 120)
            let size = id == 9 ? wide : big
            service.debugStoreLastGoodThumbnail(windowId: id, image: NSImage(size: size), sizePoints: size,
                                                capturedAt: now - (id == 10 ? 130 : 110))
        }
        let before = service.memorySummary()
        service.releaseIdleResources(now: now)
        let after = service.memorySummary()
        precondition(before.cacheEntries == 10 && after.cacheEntries == 0)
        precondition(before.lastGoodEntries == 20 && after.lastGoodEntries == 12)
        precondition(before.lastGoodBytes - after.lastGoodBytes == 8 * 180 * 100 * 16)
        for id: UInt32 in 1...10 {
            precondition(service.cachedThumbnail(windowId: id, targetSizePoints: small)?.size == (id < 9 ? big : small))
        }
        service.releaseIdleResources(now: now + 600)
        precondition(service.memorySummary().lastGoodEntries == 12)
        print("Synthetic last-good bytes: \(before.lastGoodBytes) -> \(after.lastGoodBytes)")
    }

    @MainActor static func checkSnapshots() {
        var inventory: [WindowServerRow]? = [[kCGWindowNumber: NSNumber(value: 1)]]
        let manager = WindowManager(allWindowListProvider: { inventory })
        precondition(manager.existingWindowIds(in: [1, 2]) == [1])
        inventory = [[kCGWindowNumber: NSNumber(value: 2)]]
        precondition(manager.existingWindowIds(in: [1, 2], since: .infinity) == [2])
        inventory = nil
        precondition(manager.existingWindowIds(in: [1, 2], since: .infinity) == nil)
        let store = WindowStateStore()
        let config = Config()
        func window(_ id: UInt32, x: Double = 0) -> WindowInfo {
            WindowInfo(id: WindowId(id), bundleId: BundleId("example.app"), appName: "Example",
                       title: "Document", isHidden: false, isMinimized: false, monitorId: MonitorId(1),
                       bounds: WindowBounds(x: x, width: 600, height: 400))
        }
        let initial = [window(1), window(2), window(3, x: 900)]
        let folder = WindowInfo(id: WindowId(5), bundleId: BundleId("com.apple.finder"), appName: "Finder",
                                title: "Folder", isHidden: false, isMinimized: false,
                                monitorId: MonitorId(1), bounds: initial[0].bounds)
        precondition(EventLoop.needsFinderRetry(previous: [1], current: initial))
        precondition(EventLoop.needsFinderRetry(previous: [5], current: [folder]))
        precondition(!EventLoop.needsFinderRetry(previous: [1], current: initial + [folder]))
        let minimized = WindowInfo(id: WindowId(4), bundleId: BundleId("example.app"), appName: "Example",
                                   title: "Minimized", isHidden: false, isMinimized: true,
                                   monitorId: MonitorId(1), bounds: initial[0].bounds)
        precondition(EventLoop.openingWindows(added: [2, 3, 4], order: [1, 2], windows: initial + [minimized]) == [3])
        precondition(store.update(windows: initial, config: config))
        precondition(store.logicalWindows().map(\.id.raw) == [1, 3])
        let revision = store.revision
        precondition(!store.update(windows: initial, config: config))
        precondition(store.revision == revision)
        var moved = initial
        moved[2] = window(3, x: 950)
        precondition(!store.update(windows: moved, config: config))
        precondition(store.logicalWindows().last?.bounds.x == 950)
        moved[1] = window(2, x: -900)
        precondition(store.update(windows: moved, config: config))
        precondition(store.logicalWindows().count == 3)
        store.reorder(from: 0, to: 3)
        precondition(store.logicalWindows().map(\.id.raw) == [2, 3, 1])
        precondition(store.reorderSubset(orderedWindowIds: [1, 2]))
        precondition(store.getWindows().map(\.id.raw) == [1, 3, 2])
        precondition(store.applyPreferredWindowOrder([3, 2, 1]))
        precondition(store.logicalWindows().map(\.id.raw) == [3, 2, 1])
        precondition(store.update(windows: [], config: config))
        precondition(store.logicalWindows().isEmpty && store.getWindows().isEmpty)
    }

    static func checkFocus() {
        var rows: [WindowServerRow] = [[kCGWindowNumber: 3]]
        for i in 1...100 {
            rows.append([kCGWindowNumber: i, kCGWindowOwnerPID: i < 5 ? 42 : 43,
                         kCGWindowLayer: i == 1 ? 2 : 0,
                         kCGWindowBounds: ["X": 0.0, "Y": 0.0, "Width": 640.0, "Height": 480.0]])
        }
        let all = WindowServerSurface.surfaces(from: rows)
        for id in UInt32(0)...101 {
            precondition(WindowServerSurface.find(id, in: rows) == all.first { $0.windowId == id })
        }
        var calls = 0
        let own = WindowServerSurface.firstNormalWindow(in: rows, ownPid: 42) { calls += 1; return [4] }
        precondition(own?.windowId == 4 && calls == 1)
        precondition(WindowServerSurface.firstNormalWindow(in: rows, ownPid: 42) { [] }?.windowId == 5)
        precondition(WindowServerSurface.firstNormalWindow(in: rows, ownPid: 43) { fatalError() }?.windowId == 2)
    }

    @MainActor static func checkScheduler() {
        let size = CGSize(width: 320, height: 180)
        let producers: [Service.ThumbnailProducer] = [.interactive, .groupPreview, .overflowShelf, .prewarm]
        for offset in 0..<16 {
            var queue = Service.ThumbnailRequestScheduler(maxConcurrentCaptures: 1, maxQueuedRequests: 24)
            var reference: [Service.CaptureRequest] = []
            var key = Service.requestKey(windowId: 1, targetSizePoints: size)
            for i in 1...80 {
                let id = UInt32(i)
                let request = Service.CaptureRequest(
                    key: Service.requestKey(windowId: id, targetSizePoints: size), windowId: id,
                    targetSizePoints: size, screenScale: 2, producer: producers[(i * i + offset * i + offset) % 4],
                    generation: 0
                )
                let result = queue.enqueue(request)
                if i == 1 { precondition(result.dispatch == [request]); continue }
                reference.append(request)
                if reference.count > 24 {
                    let worst = reference.map { Service.ThumbnailRequestScheduler.priority(for: $0.producer) }.max()!
                    let oldest = reference.firstIndex { Service.ThumbnailRequestScheduler.priority(for: $0.producer) == worst }!
                    precondition(result.droppedQueued == [reference.remove(at: oldest)])
                }
            }
            for expected in reference.sorted(by: {
                Service.ThumbnailRequestScheduler.priority(for: $0.producer) <
                    Service.ThumbnailRequestScheduler.priority(for: $1.producer)
            }) {
                precondition(queue.finish(key) == [expected])
                key = expected.key
            }
            precondition(queue.finish(key).isEmpty && queue.inFlightRequestCount == 0)
        }
    }

    @MainActor static func checkDelivery() {
        let service = Service()
        let size = CGSize(width: 320, height: 180)
        let image = NSImage(size: size)
        var dispatched: [Service.CaptureRequest] = []
        service.debugCaptureHandler = { dispatched.append($0) }
        service.pruneToLiveWindowIds([1])
        service.debugScheduleCapture(windowId: 1, targetSizePoints: size, producer: .prewarm) { _ in
            fatalError("A retired consumer received a thumbnail")
        }
        service.pruneToLiveWindowIds([])
        service.pruneToLiveWindowIds([1])
        var delivered = 0
        service.debugScheduleCapture(windowId: 1, targetSizePoints: size, producer: .interactive) {
            precondition($0 === image)
            delivered += 1
        }
        precondition(dispatched.count == 1)
        service.debugFinishRetiredCapture(dispatched[0])
        precondition(dispatched.count == 2 && delivered == 0)
        service.debugCompleteCapture(dispatched[1], image: image)
        precondition(delivered == 1 && service.memorySummary().inFlightRequests == 0)
        service.debugStoreCachedThumbnail(windowId: 1, targetSizePoints: size, image: image)
        service.captureWindowThumbnail(windowId: 1, targetSizePoints: size, screenScale: 2) {
            precondition($0 === image)
            delivered += 1
        }
        precondition(dispatched.count == 2 && delivered == 2)
        precondition(Service.shareableContentLookup(windowInCache: false, contentAge: 0.25,
                     timeSinceFetchFailure: nil, queuedBeforeFetch: true) == .failFast)
        precondition(Service.shareableContentLookup(windowInCache: false, contentAge: 0.25,
                     timeSinceFetchFailure: nil) == .fetchAfter(0.75))
    }
}

private func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint { CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
private func / (lhs: CGPoint, rhs: CGFloat) -> CGPoint { CGPoint(x: lhs.x / rhs, y: lhs.y / rhs) }
