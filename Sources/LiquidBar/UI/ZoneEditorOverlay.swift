import AppKit
import SwiftUI

/// Full-screen zone editor on the display itself, after the FancyZones grid editor.
/// Hover shows a split line (Shift flips it) and a click adds that divider. Dragging a
/// divider moves it; its × button, a double-click or Delete removes it. Dragging across
/// zones merges them. Windows on the display follow as ghosts and, with live snapping
/// on, move into their zone after every edit. Each display can use its own layout.
@MainActor
final class ZoneEditorSession: NSObject, NSWindowDelegate {
    @Observable final class State {
        var name: String
        var gap: Int
        var sensitivity: Int
        var liveSnap = true
        var canUndo = false
        var windowCount = 0
        var displayTitle = ""
        var sharedWith: [String] = []
        var layoutChoices: [(id: UUID, name: String)] = []
        var currentId: UUID
        init(_ layout: ZoneLayout) {
            name = layout.name; gap = layout.gap; sensitivity = layout.sensitivity; currentId = layout.id
        }
    }

    /// The display being edited, for the palette and the per-display assignment.
    struct DisplayContext {
        var title: String
        /// Names of other displays currently using a layout.
        var usage: (UUID) -> [String]
        var others: [ZoneLayout]
        var identify: () -> Void
    }

    struct TrackedWindow {
        let windowId: CGWindowID
        let pid: pid_t
        let original: CGRect
        let icon: NSImage?
        var zone: ZoneRect
        var element: AXUIElement?
        var placed: CGRect?
    }

    let region: CGRect
    let state: State
    private(set) var layout: ZoneLayout
    private(set) var windows: [TrackedWindow] = []
    private var history: [[ZoneRect]] = []
    private var panel: EditorPanel?
    private var palette: NSPanel?
    private var view: ZoneEditorView?
    typealias Moved = (element: AXUIElement, pid: pid_t, original: CGRect)
    private let onSave: (ZoneLayout, [Moved]) -> Void
    private let onClose: () -> Void
    private var context: DisplayContext?
    private var original: ZoneLayout

    init(layout: ZoneLayout, region: CGRect, display: DisplayContext? = nil,
         onSave: @escaping (ZoneLayout, [Moved]) -> Void, onClose: @escaping () -> Void) {
        self.layout = layout
        self.original = layout
        self.region = region
        self.state = State(layout)
        self.context = display
        self.onSave = onSave
        self.onClose = onClose
        super.init()
        if let display {
            state.displayTitle = display.title
            state.sharedWith = display.usage(layout.id)
            state.layoutChoices = ([layout] + display.others).map { ($0.id, $0.name) }
        }
    }

    /// Edit another saved layout on this display. Unsaved changes to the current one are dropped.
    func switchLayout(_ id: UUID) {
        guard id != layout.id, let next = context?.others.first(where: { $0.id == id }) ?? (original.id == id ? original : nil)
        else { return }
        if let index = context?.others.firstIndex(where: { $0.id == id }) {
            context?.others[index] = original
        }
        original = next
        load(next)
    }

    /// Start a new layout for this display from the current zones, so other displays keep theirs.
    func newLayoutForDisplay() {
        var copy = ZoneLayout(name: L10n.tr("%@ Zones", state.displayTitle.isEmpty ? L10n.tr("Display") : state.displayTitle),
                              zones: layout.zones, gap: state.gap, sensitivity: state.sensitivity)
        copy.name = String(copy.name.prefix(40))
        context?.others.append(original)
        original = copy
        load(copy)
    }

    private func load(_ next: ZoneLayout) {
        reassign(from: layout.zones, to: next.zones)
        layout = next
        history = []
        state.canUndo = false
        state.name = next.name
        state.gap = next.gap
        state.sensitivity = next.sensitivity
        state.currentId = next.id
        if let context {
            state.layoutChoices = ([next] + context.others).map { ($0.id, $0.name) }
            state.sharedWith = context.usage(next.id)
        }
        view?.reload(animated: true)
        if state.liveSnap { snapWindows() }
    }

    func identify() { context?.identify() }

    /// Remove a divider (FancyZones has no direct delete; this merges across the line).
    func removeDivider(_ resizer: ZoneEditing.Resizer) {
        commit(ZoneEditing.removeDivider(layout.zones, resizer: resizer))
    }

    /// Minimum zone size: 100 pt plus both gutters, as in FancyZones.
    func minimum(_ axis: ZoneEditing.Axis) -> Int {
        let length = axis == .vertical ? region.width : region.height
        let points = min(length / 3, 100 + 2 * CGFloat(state.gap))
        return max(1, Int((points / max(1, length) * CGFloat(ZoneRect.full)).rounded(.up)))
    }

    func show(windows candidates: [(id: CGWindowID, pid: pid_t, frame: CGRect)]) {
        windows = candidates.compactMap { window in
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            guard region.contains(center), let zone = zone(containing: center) else { return nil }
            return TrackedWindow(windowId: window.id, pid: window.pid, original: window.frame,
                                 icon: NSRunningApplication(processIdentifier: window.pid)?.icon, zone: zone)
        }
        state.windowCount = windows.count
        let primary = NSScreen.screens.first?.frame.maxY ?? region.maxY
        let frame = CGRect(x: region.minX, y: primary - region.maxY, width: region.width, height: region.height)
        let panel = EditorPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        let view = ZoneEditorView(session: self, size: region.size)
        panel.contentView = view
        panel.acceptsMouseMovedEvents = true
        self.panel = panel
        self.view = view
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        showPalette(above: frame)
        view.reload(animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func showPalette(above frame: CGRect) {
        let content = ZoneEditorPalette(state: state, templates: ZoneEditing.templates.map(\.name),
            apply: { [weak self] in self?.applyTemplate($0) },
            switchLayout: { [weak self] in self?.switchLayout($0) },
            newLayout: { [weak self] in self?.newLayoutForDisplay() },
            identify: { [weak self] in self?.identify() },
            undo: { [weak self] in self?.undo() },
            changed: { [weak self] in self?.settingsChanged() },
            cancel: { [weak self] in self?.cancel() },
            save: { [weak self] in self?.save() })
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize
        let glass = NSGlassEffectView(frame: CGRect(origin: .zero, size: size))
        glass.cornerRadius = 22
        glass.contentView = hosting
        let palette = EditorPanel(contentRect: CGRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 24,
                                                      width: size.width, height: size.height),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        palette.isOpaque = false
        palette.backgroundColor = .clear
        palette.level = .floating
        palette.hasShadow = true
        palette.isReleasedWhenClosed = false
        palette.isMovableByWindowBackground = true
        palette.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        palette.contentView = glass
        panel?.addChildWindow(palette, ordered: .above)
        self.palette = palette
    }

    // MARK: Editing

    func zone(containing point: CGPoint) -> ZoneRect? {
        let frames = ZoneGeometry.frames(layout.zones, in: region, spacing: 0)
        return frames.firstIndex { $0.contains(point) }.map { layout.zones[$0] }
    }

    func commit(_ zones: [ZoneRect]) {
        guard zones != layout.zones, ZoneEditing.isValid(zones) else { return }
        history.append(layout.zones)
        if history.count > 64 { history.removeFirst() }
        reassign(from: layout.zones, to: zones)
        layout.zones = zones
        state.canUndo = true
        view?.reload(animated: true)
        if state.liveSnap { snapWindows() }
    }

    /// Show a border drag without committing it.
    func preview(_ zones: [ZoneRect]) {
        view?.preview(zones)
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        reassign(from: layout.zones, to: previous)
        layout.zones = previous
        state.canUndo = !history.isEmpty
        view?.reload(animated: true)
        if state.liveSnap { snapWindows() }
    }

    func applyTemplate(_ name: String) {
        guard let template = ZoneEditing.templates.first(where: { $0.name == name }) else { return }
        commit(template.zones)
    }

    func settingsChanged() {
        state.gap = min(32, max(0, state.gap))
        state.sensitivity = min(60, max(0, state.sensitivity))
        view?.reload(animated: false)
        if state.liveSnap { snapWindows() }
    }

    /// Each window keeps the new zone that overlaps its old zone most.
    private func reassign(from old: [ZoneRect], to new: [ZoneRect]) {
        for i in windows.indices {
            let previous = windows[i].zone
            if let best = new.max(by: { $0.overlapArea(previous) < $1.overlapArea(previous) }),
               best.overlapArea(previous) > 0 {
                windows[i].zone = best
            }
        }
        _ = old
    }

    func target(for window: TrackedWindow) -> CGRect {
        ZoneGeometry.frames([window.zone], in: region, spacing: CGFloat(state.gap))[0]
    }

    private func snapWindows() {
        for i in windows.indices {
            let goal = target(for: windows[i])
            guard windows[i].placed.map({ !AccessibilityService.framesAreClose($0, goal, tolerance: 1) }) ?? true else { continue }
            if windows[i].element == nil {
                let current = ZoneDragController.windowBounds(windows[i].windowId) ?? windows[i].original
                windows[i].element = AccessibilityService.windowElement(pid: windows[i].pid, windowId: windows[i].windowId,
                                                                              matching: current)
            }
            guard let element = windows[i].element else { continue }
            windows[i].placed = AccessibilityService.setAXFrameForCommand(element, pid: windows[i].pid, frame: goal,
                                                                           within: region) ?? goal
        }
    }

    func save() {
        layout.name = state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? layout.name : state.name
        layout.gap = state.gap
        layout.sensitivity = state.sensitivity
        // With live snapping off the user chose to keep windows where they are.
        if state.liveSnap { snapWindows() }
        let moved = movedWindows()
        let result = layout
        close()
        onSave(result, moved)
    }

    /// Windows this session moved, with their frames from before the edit, for undo.
    func movedWindows() -> [Moved] {
        windows.compactMap { window in
            guard let element = window.element, let placed = window.placed,
                  !AccessibilityService.framesAreClose(placed, window.original, tolerance: 1) else { return nil }
            return (element, window.pid, window.original)
        }
    }

    func cancel() {
        // Put back anything live snapping moved.
        for window in windows where window.placed != nil {
            if let element = window.element {
                AccessibilityService.setAXFrameForCommand(element, pid: window.pid, frame: window.original)
            }
        }
        close()
    }

    /// The display was unplugged or rearranged. Close without moving windows back to
    /// where that display used to be.
    @objc private func screensChanged() {
        guard panel != nil, !Self.isOnDisplay(region, displays: DisplayNumbering.currentDisplays().map(\.frame)) else { return }
        close()
    }

    nonisolated static func isOnDisplay(_ region: CGRect, displays: [CGRect]) -> Bool {
        displays.contains { $0.insetBy(dx: -1, dy: -1).contains(region) }
    }

    private func close() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if let palette { panel?.removeChildWindow(palette); palette.orderOut(nil) }
        panel?.orderOut(nil)
        palette = nil
        panel = nil
        view = nil
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) {
        view?.clearHover()
    }
}

/// Borderless panels must opt in to key status for Esc and Return.
final class EditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct ZoneEditorPalette: View {
    @Bindable var state: ZoneEditorSession.State
    let templates: [String]
    let apply: (String) -> Void
    let switchLayout: (UUID) -> Void
    let newLayout: () -> Void
    let identify: () -> Void
    let undo: () -> Void
    let changed: () -> Void
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !state.displayTitle.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "display").foregroundStyle(.tint)
                    Text(state.displayTitle).font(.subheadline.weight(.semibold))
                    Button(L10n.tr("Identify"), action: identify).controlSize(.small)
                    Menu(L10n.tr("Layout for This Display")) {
                        ForEach(state.layoutChoices, id: \.id) { choice in
                            Button(choice.name) { switchLayout(choice.id) }
                                .disabled(choice.id == state.currentId)
                        }
                        Divider()
                        Button(L10n.tr("New Layout for This Display"), action: newLayout)
                    }.controlSize(.small).fixedSize()
                    if !state.sharedWith.isEmpty {
                        Text(L10n.tr("Also used on %@", state.sharedWith.joined(separator: ", ")))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "rectangle.split.3x1").foregroundStyle(.tint)
                TextField(L10n.tr("Layout name"), text: $state.name).textFieldStyle(.plain).font(.headline).frame(width: 170)
                Menu(L10n.tr("Templates")) {
                    ForEach(templates, id: \.self) { name in Button(L10n.tr(name)) { apply(name) } }
                }.fixedSize()
                Button(L10n.tr("Undo"), systemImage: "arrow.uturn.backward", action: undo)
                    .labelStyle(.iconOnly).disabled(!state.canUndo).keyboardShortcut("z", modifiers: .command)
                Divider().frame(height: 18)
                Button(L10n.tr("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save"), action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            HStack(spacing: 14) {
                Stepper(L10n.tr("Gap %d pt", state.gap), value: $state.gap, in: 0...32, step: 2).fixedSize()
                    .onChange(of: state.gap) { changed() }
                Stepper(L10n.tr("Span distance %d pt", state.sensitivity), value: $state.sensitivity, in: 0...60, step: 5).fixedSize()
                    .onChange(of: state.sensitivity) { changed() }
                Toggle(L10n.tr("Snap %d windows live", state.windowCount), isOn: $state.liveSnap).fixedSize()
                    .onChange(of: state.liveSnap) { changed() }
            }.font(.callout).monospacedDigit()
            Text(L10n.tr("Click to add a divider · Shift for horizontal · drag a divider to move it · × or double-click to delete it · drag across zones to merge"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}

/// Layer-backed editor surface. Flipped, so local coordinates match the zone model.
@MainActor
final class ZoneEditorView: NSView {
    private unowned let session: ZoneEditorSession
    private var zoneLayers: [CALayer] = []
    private var ghostLayers: [CALayer] = []
    private var handleLayers: [CALayer] = []
    private let splitLine = CAShapeLayer()
    private let mergeLayer = CALayer()
    /// × on the hovered divider; clicking it removes the divider.
    private let deleteButton = CALayer()
    private let deleteGlyph = CAShapeLayer()
    private var deleteHot = false
    private var resizers: [ZoneEditing.Resizer] = []
    private var hoverResizer: Int?
    private var dragging: (resizer: ZoneEditing.Resizer, start: CGPoint, zones: [ZoneRect])?
    private var pressZone: Int?
    private var pressPoint: CGPoint?
    private var mergeSelection: [Int] = []
    private var shown: [ZoneRect] = []
    private var tracking: NSTrackingArea?

    init(session: ZoneEditorSession, size: CGSize) {
        self.session = session
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        splitLine.strokeColor = NSColor.white.cgColor
        splitLine.lineWidth = 2
        splitLine.lineDashPattern = [8, 6]
        splitLine.isHidden = true
        mergeLayer.borderColor = NSColor.controlAccentColor.cgColor
        mergeLayer.borderWidth = 3
        mergeLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        mergeLayer.isHidden = true
        deleteButton.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
        deleteButton.cornerRadius = 13
        deleteButton.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        deleteButton.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        deleteButton.borderWidth = 1.5
        deleteButton.shadowOpacity = 0.4
        deleteButton.shadowRadius = 4
        deleteButton.shadowOffset = .zero
        let glyph = CGMutablePath()
        glyph.move(to: CGPoint(x: 8.5, y: 8.5)); glyph.addLine(to: CGPoint(x: 17.5, y: 17.5))
        glyph.move(to: CGPoint(x: 17.5, y: 8.5)); glyph.addLine(to: CGPoint(x: 8.5, y: 17.5))
        deleteGlyph.path = glyph
        deleteGlyph.strokeColor = NSColor.white.cgColor
        deleteGlyph.lineWidth = 2
        deleteGlyph.lineCap = .round
        deleteGlyph.frame = deleteButton.bounds
        deleteButton.addSublayer(deleteGlyph)
        deleteButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic editor") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private var region: CGRect { CGRect(origin: .zero, size: bounds.size) }
    private var gap: CGFloat { CGFloat(session.state.gap) }

    func reload(animated: Bool) {
        resizers = ZoneEditing.resizers(session.layout.zones)
        draw(session.layout.zones, animated: animated)
    }

    func preview(_ zones: [ZoneRect]) {
        draw(zones, animated: false)
    }

    private func draw(_ zones: [ZoneRect], animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || SystemAccessibilityPreferences.reduceMotion)
        CATransaction.setAnimationDuration(0.18)
        let frames = ZoneGeometry.frames(zones, in: region, spacing: gap)
        if zones.count != shown.count || zoneLayers.count != zones.count { rebuildZoneLayers(count: zones.count) }
        shown = zones
        for (i, frame) in frames.enumerated() {
            let tile = zoneLayers[i]
            tile.frame = frame
            tile.cornerRadius = min(18, min(frame.width, frame.height) / 6)
            if let label = tile.sublayers?.first as? CATextLayer {
                label.string = "\(i + 1)\n\(Int(frame.width)) × \(Int(frame.height))"
                label.frame = CGRect(x: 0, y: frame.height / 2 - 26, width: frame.width, height: 52)
            }
        }
        layoutGhosts(zones)
        layoutHandles(zones)
        CATransaction.commit()
    }

    private func rebuildZoneLayers(count: Int) {
        zoneLayers.forEach { $0.removeFromSuperlayer() }
        zoneLayers = (0..<count).map { _ in
            let tile = CALayer()
            tile.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            tile.borderColor = NSColor.white.withAlphaComponent(0.75).cgColor
            tile.borderWidth = 1.5
            let label = CATextLayer()
            label.alignmentMode = .center
            label.fontSize = 17
            label.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
            label.foregroundColor = NSColor.white.cgColor
            label.contentsScale = window?.backingScaleFactor ?? 2
            tile.addSublayer(label)
            layer?.addSublayer(tile)
            return tile
        }
        ghostLayers.forEach { layer?.addSublayer($0) }
        handleLayers.forEach { layer?.addSublayer($0) }
        layer?.addSublayer(mergeLayer)
        layer?.addSublayer(splitLine)
        layer?.addSublayer(deleteButton)
    }

    private func layoutGhosts(_ zones: [ZoneRect]) {
        let windows = session.windows
        while ghostLayers.count < windows.count {
            let ghost = CALayer()
            ghost.borderColor = NSColor.white.withAlphaComponent(0.5).cgColor
            ghost.borderWidth = 1
            ghost.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
            let icon = CALayer()
            icon.contentsGravity = .resizeAspect
            ghost.addSublayer(icon)
            layer?.insertSublayer(ghost, below: mergeLayer.superlayer == nil ? nil : mergeLayer)
            ghostLayers.append(ghost)
        }
        // A preview drag shows zones before they are committed. Follow the zone
        // that overlaps each window's zone most.
        for (i, window) in windows.enumerated() {
            let zone = zones.max { $0.overlapArea(window.zone) < $1.overlapArea(window.zone) } ?? window.zone
            let frame = ZoneGeometry.frames([zone], in: region, spacing: gap)[0].insetBy(dx: 10, dy: 10)
            let ghost = ghostLayers[i]
            ghost.frame = frame
            ghost.cornerRadius = 12
            let side = min(64, min(frame.width, frame.height) / 3)
            if let icon = ghost.sublayers?.first {
                icon.contents = window.icon
                icon.frame = CGRect(x: frame.width - side - 10, y: 10, width: side, height: side)
            }
        }
    }

    private func layoutHandles(_ zones: [ZoneRect]) {
        let current = ZoneEditing.resizers(zones)
        while handleLayers.count < current.count {
            let handle = CALayer()
            handle.backgroundColor = NSColor.white.cgColor
            handle.shadowOpacity = 0.35
            handle.shadowRadius = 3
            handle.shadowOffset = .zero
            layer?.addSublayer(handle)
            handleLayers.append(handle)
        }
        for (i, handle) in handleLayers.enumerated() {
            guard i < current.count else { handle.isHidden = true; continue }
            handle.isHidden = false
            let rect = handleRect(current[i])
            handle.frame = rect
            handle.cornerRadius = min(rect.width, rect.height) / 2
            handle.opacity = hoverResizer == i || dragging?.resizer == current[i] ? 1 : 0.7
        }
        // The × sits on the hovered divider, just past its handle, so it stays inside the hover area.
        if let index = hoverResizer, dragging == nil, index < current.count, current == resizers {
            deleteButton.position = CGPoint(x: deleteRect(current[index]).midX, y: deleteRect(current[index]).midY)
            deleteButton.backgroundColor = (deleteHot ? NSColor.systemRed : NSColor.black.withAlphaComponent(0.72)).cgColor
            deleteButton.isHidden = false
        } else {
            deleteButton.isHidden = true
        }
    }

    private func deleteRect(_ resizer: ZoneEditing.Resizer) -> CGRect {
        let handle = handleRect(resizer)
        let size: CGFloat = 26
        if resizer.axis == .vertical {
            return CGRect(x: handle.midX - size / 2, y: handle.minY - size - 10, width: size, height: size)
        }
        return CGRect(x: handle.minX - size - 10, y: handle.midY - size / 2, width: size, height: size)
    }

    private func handleRect(_ resizer: ZoneEditing.Resizer, hit: Bool = false) -> CGRect {
        let thickness: CGFloat = hit ? 16 : 6
        if resizer.axis == .vertical {
            let x = ZoneGeometry.position(resizer.position, start: 0, length: bounds.width)
            let y0 = ZoneGeometry.position(resizer.start, start: 0, length: bounds.height)
            let y1 = ZoneGeometry.position(resizer.end, start: 0, length: bounds.height)
            let length = hit ? y1 - y0 : min(80, (y1 - y0) / 3)
            return CGRect(x: x - thickness / 2, y: (y0 + y1) / 2 - length / 2, width: thickness, height: length)
        }
        let y = ZoneGeometry.position(resizer.position, start: 0, length: bounds.height)
        let x0 = ZoneGeometry.position(resizer.start, start: 0, length: bounds.width)
        let x1 = ZoneGeometry.position(resizer.end, start: 0, length: bounds.width)
        let length = hit ? x1 - x0 : min(80, (x1 - x0) / 3)
        return CGRect(x: (x0 + x1) / 2 - length / 2, y: y - thickness / 2, width: length, height: thickness)
    }

    private func units(_ point: CGPoint) -> (x: Int, y: Int) {
        (Int((point.x / max(1, bounds.width) * CGFloat(ZoneRect.full)).rounded()),
         Int((point.y / max(1, bounds.height) * CGFloat(ZoneRect.full)).rounded()))
    }

    private func zoneIndex(at point: CGPoint) -> Int? {
        let unit = units(point)
        return session.layout.zones.firstIndex { $0.x0 <= unit.x && unit.x < $0.x1 && $0.y0 <= unit.y && unit.y < $0.y1 }
    }

    func clearHover() {
        splitLine.isHidden = true
        deleteButton.isHidden = true
        deleteHot = false
        hoverResizer = nil
    }

    // MARK: Pointer

    private var splitAxis: ZoneEditing.Axis {
        NSEvent.modifierFlags.contains(.shift) ? .horizontal : .vertical
    }

    private func splitPosition(at point: CGPoint, in zone: ZoneRect) -> Int {
        let unit = units(point)
        let zones = session.layout.zones
        if splitAxis == .vertical {
            let lines = zones.flatMap { [$0.x0, $0.x1] }
            return ZoneEditing.magnet(unit.x, lines: lines, low: zone.x0, high: zone.x1)
        }
        let lines = zones.flatMap { [$0.y0, $0.y1] }
        return ZoneEditing.magnet(unit.y, lines: lines, low: zone.y0, high: zone.y1)
    }

    private func updateHover(_ point: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Keep the hovered divider while the pointer is on its × button.
        if let index = hoverResizer, index < resizers.count, deleteRect(resizers[index]).insetBy(dx: -4, dy: -4).contains(point) {
            deleteHot = true
        } else {
            deleteHot = false
            hoverResizer = resizers.firstIndex { handleRect($0, hit: true).contains(point) }
        }
        layoutHandles(session.layout.zones)
        if deleteHot { NSCursor.pointingHand.set() }
        else if hoverResizer != nil { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        if !deleteHot, let resizer = hoverResizer.map({ resizers[$0] }), resizer.axis == .horizontal { NSCursor.resizeUpDown.set() }
        guard hoverResizer == nil, let index = zoneIndex(at: point) else { splitLine.isHidden = true; return }
        let zone = session.layout.zones[index]
        let position = splitPosition(at: point, in: zone)
        let path = CGMutablePath()
        if splitAxis == .vertical {
            let x = ZoneGeometry.position(position, start: 0, length: bounds.width)
            path.move(to: CGPoint(x: x, y: ZoneGeometry.position(zone.y0, start: 0, length: bounds.height) + gap))
            path.addLine(to: CGPoint(x: x, y: ZoneGeometry.position(zone.y1, start: 0, length: bounds.height) - gap))
        } else {
            let y = ZoneGeometry.position(position, start: 0, length: bounds.height)
            path.move(to: CGPoint(x: ZoneGeometry.position(zone.x0, start: 0, length: bounds.width) + gap, y: y))
            path.addLine(to: CGPoint(x: ZoneGeometry.position(zone.x1, start: 0, length: bounds.width) - gap, y: y))
        }
        splitLine.path = path
        let allowed = ZoneEditing.split(session.layout.zones, index: index, at: position, axis: splitAxis,
                                         minimum: session.minimum(splitAxis)) != nil
        splitLine.strokeColor = (allowed ? NSColor.white : NSColor.systemRed).cgColor
        splitLine.isHidden = false
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        guard let window else { return }
        updateHover(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = hoverResizer, index < resizers.count, deleteHot || event.clickCount == 2 {
            let resizer = resizers[index]
            clearHover()
            session.removeDivider(resizer)
            updateHover(point)
            return
        }
        if let index = hoverResizer {
            dragging = (resizers[index], point, session.layout.zones)
            splitLine.isHidden = true
            return
        }
        pressZone = zoneIndex(at: point)
        pressPoint = point
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let drag = dragging {
            let delta = drag.resizer.axis == .vertical
                ? Int(((point.x - drag.start.x) / bounds.width * CGFloat(ZoneRect.full)).rounded())
                : Int(((point.y - drag.start.y) / bounds.height * CGFloat(ZoneRect.full)).rounded())
            let moved = ZoneEditing.drag(drag.zones, resizer: drag.resizer, delta: delta,
                                         minimum: session.minimum(drag.resizer.axis))
            session.preview(moved)
            return
        }
        guard let start = pressZone, let pressPoint,
              hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 6 else { return }
        splitLine.isHidden = true
        let current = zoneIndex(at: point) ?? start
        guard let closure = ZoneEditing.closure([start, current], zones: session.layout.zones) else { return }
        mergeSelection = closure.members
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mergeLayer.frame = ZoneGeometry.frames([closure.box], in: region, spacing: gap)[0]
        mergeLayer.cornerRadius = 18
        mergeLayer.isHidden = closure.members.count < 2
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        defer {
            dragging = nil
            pressZone = nil
            pressPoint = nil
            mergeSelection = []
            mergeLayer.isHidden = true
            updateHover(point)
        }
        if let drag = dragging {
            let delta = drag.resizer.axis == .vertical
                ? Int(((point.x - drag.start.x) / bounds.width * CGFloat(ZoneRect.full)).rounded())
                : Int(((point.y - drag.start.y) / bounds.height * CGFloat(ZoneRect.full)).rounded())
            session.commit(ZoneEditing.drag(drag.zones, resizer: drag.resizer, delta: delta,
                                            minimum: session.minimum(drag.resizer.axis)))
            return
        }
        if mergeSelection.count > 1 {
            session.commit(ZoneEditing.merge(session.layout.zones, selection: mergeSelection))
            return
        }
        guard let index = pressZone, let pressPoint, hypot(point.x - pressPoint.x, point.y - pressPoint.y) <= 6
        else { return }
        let zone = session.layout.zones[index]
        if let split = ZoneEditing.split(session.layout.zones, index: index, at: splitPosition(at: point, in: zone),
                                         axis: splitAxis, minimum: session.minimum(splitAxis)) {
            session.commit(split)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: session.cancel()                 // Esc
        case 36, 76: session.save()               // Return, Enter
        case 51, 117:                             // Delete, Forward Delete on the hovered divider
            if let index = hoverResizer, index < resizers.count {
                let resizer = resizers[index]
                clearHover()
                session.removeDivider(resizer)
                if let window { updateHover(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
            }
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" {
                session.undo()
            } else {
                super.keyDown(with: event)
            }
        }
    }
}
