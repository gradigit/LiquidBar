import AppKit
import SwiftUI

@MainActor
final class ZoneDragController: NSObject, NSWindowDelegate {
    typealias Snap = (AXUIElement, pid_t, CGRect, CGRect) -> Void
    private let bounds: () -> [CGDirectDisplayID: CGRect]
    private let snap: Snap
    private var monitor: Any?
    private(set) var library: WorkspaceLibrary?
    private(set) var desktops: [CGDirectDisplayID: DesktopLayout] = [:]
    var editAction: (() -> Void)?
    func focusExistingEditor() -> Bool {
        guard let editor, editor.isVisible else { return false }
        NSApp.activate()
        editor.makeKeyAndOrderFront(nil)
        return true
    }
    var onChange: (() -> Void)?
    private(set) var badges: [TaskbarItem] = []

    func refreshDesktops(_ snapshot: [CGDirectDisplayID: DesktopLayout]? = nil) {
        guard enabled else { return }
        var next = snapshot ?? DesktopLayout.read()
        for (id, desktop) in next where desktop.isNativeFullscreen {
            next[id] = desktop.inheritingDesktop(from: desktops[id])
        }
        guard desktops != next else { return }
        if pressed {
            // Mid-drag: keep the drag. The next move rebuilds the overlay for the new layout.
            hideOverlay()
        } else {
            reset()
        }
        desktops = next
        updateBadges()
    }

    private func updateBadges() {
        badges = []
        // Whether they show is the config's show_desktop_badge, applied by the bar.
        guard let library else { return }
        for id in desktops.keys.sorted() {
            guard let desktop = desktops[id] else { continue }
            badges.append(.customText(id: "workspace.\(id)", text: library.badge(for: desktop), screenId: id))
        }
    }

    func apply(_ updated: WorkspaceLibrary) throws {
        try updated.save()
        library = updated
        // Saving never turns zones on. Window commands may have been disabled
        // while an editor was still open.
        guard enabled else { return }
        // Restart the drag monitor without closing a full-screen edit in progress.
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        reset()
        discardOverlays()
        editor?.close()
        editor = nil
        start()
        updateBadges()
        onChange?()
    }

    /// Records a move in the window-command undo history: element, pid, frame before.
    var recordMove: ((AXUIElement, pid_t, CGRect) -> Void)?
    private var editor: NSWindow?
    private var enabled = false

    // MARK: - Drag pipeline
    //
    // Event driven, after FancyZones: every drag event carries the pointer and the
    // modifiers, so nothing polls. The dragged window comes from the WindowServer list
    // (no app IPC). Accessibility is used once, on drop.

    enum DragEvent { case down, dragged, up, flags }

    struct Candidate: Equatable {
        let windowId: CGWindowID
        let pid: pid_t
        /// Window frame when the press began, for undo.
        let original: CGRect
        /// Frame when first seen, to confirm that the window itself moves.
        let seen: CGRect
    }

    private var pressed = false
    private var press: CGPoint = .zero
    private var lastPoint: CGPoint = .zero
    private var flags: NSEvent.ModifierFlags = []
    private var candidate: Candidate?
    private var confirmed = false
    private var nextBoundsCheck: CFTimeInterval = 0
    private var regions: [(id: CGDirectDisplayID, rect: CGRect)] = []
    private var span = ZoneSpan()
    private var active: (display: CGDirectDisplayID, frames: [CGRect], radius: CGFloat)?

    private struct OverlayPanel {
        let key: String
        let panel: NSPanel
        let view: ZoneOverlayView
        let frames: [CGRect]
    }
    /// Built once per display and layout, then only shown or hidden.
    private var overlays: [CGDirectDisplayID: OverlayPanel] = [:]
    private var shownOverlay: CGDirectDisplayID?
    var presentsOverlay = true

    // Injectable for headless replays.
    var windowAt: (CGPoint) -> (id: CGWindowID, pid: pid_t, frame: CGRect)? = { ZoneDragController.windowUnder($0) }
    var boundsOf: (CGWindowID) -> CGRect? = { ZoneDragController.windowBounds($0) }
    var resolveElement: (pid_t, CGWindowID, CGRect) -> AXUIElement? = {
        AccessibilityService.windowElement(pid: $0, windowId: $1, matching: $2)
    }

    init(bounds: @escaping () -> [CGDirectDisplayID: CGRect], snap: @escaping Snap) {
        self.bounds = bounds
        self.snap = snap
    }

    func start() {
        enabled = true
        if library == nil { library = try? WorkspaceLibrary.load() }
        refreshDesktops()
        guard monitor == nil, library?.enabled == true else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]
        ) { [weak self] event in
            let kind: DragEvent = switch event.type {
            case .leftMouseDown: .down
            case .leftMouseDragged: .dragged
            case .leftMouseUp: .up
            default: .flags
            }
            let point = event.cgEvent?.location
            let modifiers = event.modifierFlags
            MainActor.assumeIsolated { self?.handle(kind, at: point, flags: modifiers) }
        }
    }

    func stop() {
        enabled = false
        desktops.removeAll()
        badges.removeAll()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        reset()
        discardOverlays()
        editor?.close()
        editor = nil
        // Disabling zones also abandons a full-screen edit and puts windows back.
        zoneEditor?.cancel()
        zoneEditor = nil
    }

    func handle(_ kind: DragEvent, at location: CGPoint?, flags modifiers: NSEvent.ModifierFlags) {
        flags = modifiers
        switch kind {
        case .down:
            reset()
            pressed = true
            press = location ?? pointer
            lastPoint = press
        case .dragged:
            if !pressed {
                // The press began before the monitor saw it. Treat this as the start.
                pressed = true
                press = location ?? pointer
            }
            lastPoint = location ?? pointer
            update()
        case .flags:
            if pressed { update() }
        case .up:
            guard pressed else { return }
            finish(at: location ?? pointer)
        }
    }

    private var pointer: CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
    }

    /// Called from the bar tick. Seeds a drag whose press the monitor missed.
    func recoverMissedStart() {
        guard enabled, library?.enabled == true, !pressed, MouseTracker.isPrimaryButtonDown,
              NSEvent.modifierFlags.contains(.shift), !MouseTracker.isDragging else { return }
        pressed = true
        press = pointer
        lastPoint = press
    }

    private func update() {
        guard let library, enabled || !presentsOverlay else { return }
        let point = lastPoint
        let shift = flags.contains(.shift)
        if candidate == nil {
            guard shift, max(abs(point.x - press.x), abs(point.y - press.y)) >= 3,
                  let window = windowAt(point) else { return }
            // The window has followed the pointer since the press.
            let original = window.frame.offsetBy(dx: press.x - point.x, dy: press.y - point.y)
            candidate = Candidate(windowId: window.id, pid: window.pid, original: original, seen: window.frame)
            return
        }
        guard let candidate else { return }
        if !confirmed {
            let now = CACurrentMediaTime()
            guard now >= nextBoundsCheck else { return }
            nextBoundsCheck = now + 0.008
            // Text selection or a resize keeps the window still or changes its size.
            guard let current = boundsOf(candidate.windowId) else { return }
            guard Self.moved(candidate.seen, current) else {
                // A window macOS had tiled returns to its old size as the drag starts. Watch
                // from the new size: a resize keeps changing it, so it is never confirmed.
                if abs(candidate.seen.width - current.width) > 2 || abs(candidate.seen.height - current.height) > 2 {
                    self.candidate = Candidate(windowId: candidate.windowId, pid: candidate.pid,
                                               original: candidate.original, seen: current)
                }
                return
            }
            confirmed = true
            regions = placementRegions()
        }
        guard shift, let region = regions.first(where: { $0.rect.contains(point) }) else {
            hideOverlay()
            return
        }
        let layout = library.layout(for: desktops[region.id])
        if active?.display != region.id {
            span.clear()
            let frames = layout.frames(in: region.rect, padded: true)
            active = (region.id, frames, CGFloat(layout.sensitivity))
            showOverlay(layout, display: region.id, region: region.rect)
        }
        guard let active else { return }
        if span.update(at: point, frames: active.frames, radius: active.radius,
                       selectMany: flags.contains(.control)) {
            overlays[region.id]?.view.select(span.selected)
        }
    }

    private func finish(at point: CGPoint) {
        lastPoint = point
        if confirmed { update() }
        let session = candidate
        let selection = span.selected
        let frames = active?.frames ?? []
        let shift = flags.contains(.shift)
        let wasConfirmed = confirmed
        reset()
        guard shift, wasConfirmed, let session,
              let target = ZoneGeometry.union(selection, frames: frames),
              let current = boundsOf(session.windowId) ?? Optional(session.seen),
              let element = resolveElement(session.pid, session.windowId, current) else { return }
        snap(element, session.pid, session.original, target)
    }

    private func reset() {
        pressed = false
        candidate = nil
        confirmed = false
        nextBoundsCheck = 0
        regions = []
        span.clear()
        active = nil
        hideOverlay()
    }

    private func hideOverlay() {
        if let shownOverlay { overlays[shownOverlay]?.panel.orderOut(nil) }
        shownOverlay = nil
        active = nil
        span.clear()
    }

    private func discardOverlays() {
        for overlay in overlays.values { overlay.panel.orderOut(nil) }
        overlays.removeAll()
        shownOverlay = nil
    }

    private func showOverlay(_ layout: ZoneLayout, display: CGDirectDisplayID, region: CGRect) {
        if let shownOverlay, shownOverlay != display { overlays[shownOverlay]?.panel.orderOut(nil) }
        shownOverlay = display
        guard presentsOverlay else { return }
        let key = "\(layout.id)|\(layout.zones)|\(layout.gap)|\(region)"
        if overlays[display]?.key != key {
            overlays[display]?.panel.orderOut(nil)
            overlays[display] = makeOverlay(layout, region: region, key: key)
        }
        overlays[display]?.view.select([Int]())
        overlays[display]?.panel.orderFrontRegardless()
    }

    private func makeOverlay(_ layout: ZoneLayout, region: CGRect, key: String) -> OverlayPanel {
        let rect = CGRect(x: region.minX, y: CGDisplayBounds(CGMainDisplayID()).height - region.maxY,
                          width: region.width, height: region.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = NSColor.white.withAlphaComponent(0.001)
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        let view = ZoneOverlayView(layout: layout, region: region)
        panel.contentView = view
        return OverlayPanel(key: key, panel: panel, view: view, frames: layout.frames(in: region, padded: true))
    }

    // Require a moving window, not just a moving pointer (text selection, file drag or resize).
    nonisolated static func moved(_ before: CGRect, _ now: CGRect) -> Bool {
        abs(before.width - now.width) <= 2 && abs(before.height - now.height) <= 2
            && max(abs(before.minX - now.minX), abs(before.minY - now.minY)) >= 3
    }

    /// Frontmost ordinary window under a point, from the WindowServer list.
    nonisolated static func windowUnder(_ point: CGPoint) -> (id: CGWindowID, pid: pid_t, frame: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] else { return nil }
        return windowUnder(point, in: list, ownPid: getpid())
    }

    nonisolated static func windowUnder(_ point: CGPoint, in list: [[CFString: Any]], ownPid: pid_t)
        -> (id: CGWindowID, pid: pid_t, frame: CGRect)? {
        for dict in list {
            guard let surface = WindowServerSurface.normalLayer(dict), surface.pid != ownPid,
                  surface.frame.contains(point) else { continue }
            return (surface.windowId, surface.pid, surface.frame)
        }
        return nil
    }

    /// One window's current frame from the WindowServer list. No app IPC.
    nonisolated static func windowBounds(_ id: CGWindowID) -> CGRect? {
        guard id != kCGNullWindowID,
              let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]],
              let entry = list.first(where: { ($0[kCGWindowNumber as CFString] as? NSNumber)?.uint32Value == id }),
              let bounds = entry[kCGWindowBounds as CFString] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    #if DEBUG
    var isActive: Bool { enabled }
    var testRegion: CGRect?
    func useLibrary(_ library: WorkspaceLibrary) { self.library = library }
    #endif

    private func placementRegions() -> [(id: CGDirectDisplayID, rect: CGRect)] {
        #if DEBUG
        if let testRegion { return [(1, testRegion)] }
        #endif
        let placement = bounds()
        return DisplayNumbering.currentDisplays().compactMap {
            guard let rect = placement[$0.displayId] ?? AccessibilityService.visibleBoundsForCommand(displayId: $0.displayId) else { return nil }
            return ($0.displayId, rect)
        }
    }

    private var zoneEditor: ZoneEditorSession?

    /// The display under the pointer. Matches the whole display, so a click in
    /// the menu bar counts for the display that owns that menu bar.
    private var displayUnderPointer: CGDirectDisplayID? {
        let point = pointer
        return DisplayNumbering.currentDisplays().first { $0.frame.contains(point) }?.displayId
    }

    /// Edit the layout of the current desktop on the display under the pointer.
    func editCurrentDisplay() {
        if focusExistingEditor() { return }
        guard enabled, let library else { return }
        refreshDesktops()
        let display = displayUnderPointer
        editOnDisplay(library.layout(for: display.flatMap { desktops[$0] }).id, display: display)
    }

    /// Edit a layout full screen on `display`, or on the display under the pointer.
    func editOnDisplay(_ layoutId: UUID, display: CGDirectDisplayID? = nil) {
        guard enabled, zoneEditor == nil, let library,
              let layout = library.layouts.first(where: { $0.id == layoutId }) else { return }
        editor?.close()
        reset()
        let target = display ?? displayUnderPointer
        let regions = placementRegions()
        guard let region = regions.first(where: { $0.id == target }) ?? regions.first else { return }
        refreshDesktops()
        let identity = Self.displayIdentity()
        let desktopsNow = desktops
        let context = ZoneEditorSession.DisplayContext(
            title: identity.titles[region.id] ?? "",
            usage: { id in
                identity.order.compactMap { other in
                    guard other != region.id, library.layout(for: desktopsNow[other]).id == id else { return nil }
                    return identity.titles[other]
                }
            },
            others: library.layouts.filter { $0.id != layout.id },
            identify: { DisplayIdentifyOverlay.shared.show(numbers: identity.numbers, names: identity.names) })
        let session = ZoneEditorSession(layout: layout, region: region.rect, display: context, onSave: { [weak self] edited, moved in
            guard let self else { return }
            for move in moved { self.recordMove?(move.element, move.pid, move.original) }
            guard var updated = self.library else { return }
            if let index = updated.layouts.firstIndex(where: { $0.id == edited.id }) {
                updated.layouts[index] = edited
            } else {
                updated.layouts.append(edited)
            }
            // The saved layout becomes this display's layout. A desktop that has its own
            // assignment keeps it at the desktop level.
            if let desktop = self.desktops[region.id] {
                let key = updated.assignments?[desktop.key] != nil ? desktop.key : desktop.display
                updated.assign(edited.id, to: key)
            }
            try? self.apply(updated)
        }, onClose: { [weak self] in self?.zoneEditor = nil })
        zoneEditor = session
        NSApp.activate()
        session.show(windows: Self.windows(in: region.rect))
        // Like FancyZones, show which display is which when more than one is connected.
        if identity.order.count > 1 {
            DisplayIdentifyOverlay.shared.show(numbers: identity.numbers, names: identity.names, duration: 2)
        }
    }

    /// Display numbers (as set in Settings) and titles such as "Display 2 · Studio Display".
    static func displayIdentity() -> (order: [CGDirectDisplayID], numbers: [CGDirectDisplayID: Int],
                                       names: [CGDirectDisplayID: String], titles: [CGDirectDisplayID: String]) {
        let displays = DisplayNumbering.currentDisplays()
        let numbers = DisplayNumbering.resolveNumbers(displays: displays, assignments: Config.load().displayNumberAssignments)
        var names: [CGDirectDisplayID: String] = [:], titles: [CGDirectDisplayID: String] = [:]
        for display in displays {
            names[display.displayId] = display.name
            titles[display.displayId] = numbers[display.displayId].map { L10n.tr("Display %d", $0) + " · " + display.name } ?? display.name
        }
        let order = displays.map(\.displayId).sorted { (numbers[$0] ?? 99) < (numbers[$1] ?? 99) }
        return (order, numbers, names, titles)
    }

    /// Ordinary windows whose center is on the region, front to back.
    nonisolated static func windows(in region: CGRect) -> [(id: CGWindowID, pid: pid_t, frame: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[CFString: Any]] else { return [] }
        let own = getpid()
        return list.compactMap { dict in
            guard let surface = WindowServerSurface.normalLayer(dict), surface.pid != own,
                  surface.frame.width >= 120, surface.frame.height >= 80,
                  region.contains(CGPoint(x: surface.frame.midX, y: surface.frame.midY)) else { return nil }
            return (surface.windowId, surface.pid, surface.frame)
        }
    }

    func windowWillClose(_ notification: Notification) {
        editor = nil
    }

    func showEditor(restore: @escaping ([WorkspaceSlot]) -> String) {
        guard enabled, let library else {
            let alert = NSAlert()
            alert.messageText = L10n.tr("Enable window commands and check workspaces.json.")
            alert.runModal()
            return
        }
        if focusExistingEditor() { return }
        let view = WorkspaceEditor(library: library, save: { [weak self] updated in
            var clean = updated
            clean.assignments = updated.assignments?.filter { pair in updated.layouts.contains { $0.id == pair.value } }
            try self?.apply(clean)
        }, restore: restore, cancel: { [weak self] in self?.editor?.close() },
           editOnDisplay: { [weak self] updated, id, display in
            // Keep sheet changes, then edit full screen.
            var clean = updated
            clean.assignments = updated.assignments?.filter { pair in updated.layouts.contains { $0.id == pair.value } }
            guard (try? self?.apply(clean)) != nil else { return }
            self?.editOnDisplay(id, display: display)
        })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = L10n.tr("Workspaces & Zones")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        editor = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
