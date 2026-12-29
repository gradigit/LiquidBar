// NativeBarView.swift — NSView with native retained layer + mouse events + accessibility
//
// This view hosts a retained Core Animation layer tree and handles mouse
// interaction (click, hover, drag-to-reorder, context menu). It also provides
// NSAccessibility support for VoiceOver.

import AppKit
import QuartzCore

// MARK: - Drag state

private struct DragState {
    let sourceIndex: Int
    let startPoint: NSPoint
    let cursorOffsetInItem: CGFloat
    var isDragging: Bool = false
    var insertionIndex: Int = -1
}

private struct IconLayerRenderIdentity: Equatable {
    let source: ObjectIdentifier
    let widthPointsKey: Int
    let heightPointsKey: Int
    let scaleKey: Int
}

private struct DecorationDepthTokens {
    let fillScale: CGFloat
    let edgeAlpha: CGFloat
    let topHighlightAlpha: CGFloat
    let lowerShadeAlpha: CGFloat
    let shadowAlpha: Float
    let shadowRadius: CGFloat
    let shadowOffsetY: CGFloat
}

enum DragCompletionDecision: Equatable {
    case click(sourceIndex: Int)
    case reorder(from: Int, to: Int, dropIndex: Int?)
    case specialDrop(sourceIndex: Int, dropIndex: Int?)
    case cancel
}

/// Overlay container that never intercepts pointer events.
private final class PassthroughOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class TaskbarTextFieldCell: NSTextFieldCell {
    var usesCompactHorizontalMetrics = false
    var badgeColor: NSColor?

    override func draw(withFrame frame: NSRect, in view: NSView) {
        if let badgeColor {
            badgeColor.setFill()
            NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2).fill()
            drawCenteredDigits(in: frame, flipped: view.isFlipped)
            return
        }
        super.draw(withFrame: frame, in: view)
    }

    /// Text layout leaves room for descenders and side bearings, which puts digits visibly
    /// low and to the right in a small badge. Center the shapes themselves.
    private func drawCenteredDigits(in frame: NSRect, flipped: Bool) {
        guard !stringValue.isEmpty, let font, let context = NSGraphicsContext.current?.cgContext else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: stringValue, attributes: [.font: font, .foregroundColor: NSColor.white]
        ))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: flipped ? -1 : 1)
        context.textPosition = CGPoint(x: frame.midX - ink.midX,
                                       y: frame.midY + (flipped ? font.capHeight : -font.capHeight) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        usesCompactHorizontalMetrics ? rect : super.titleRect(forBounds: rect)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        usesCompactHorizontalMetrics ? rect : super.drawingRect(forBounds: rect)
    }
}

// MARK: - NativeBarView

@MainActor
final class NativeBarView: NSView {
    private let retainedRootLayer = CALayer()
    private let itemContainerLayer = CALayer()
    private let decorationContainerLayer = CALayer()
    private var itemLayerPool: [String: CALayer] = [:]
    private var iconLayerPool: [String: CALayer] = [:]
    private var iconRenderIdentityByKey: [String: IconLayerRenderIdentity] = [:]
    weak var renderer: NativeBarRenderer?
    var displayId: CGDirectDisplayID = 0 {
        didSet {
            // Makes UI automation stable across multi-monitor setups.
            setAccessibilityIdentifier("liquidbar.taskbar.\(displayId)")
        }
    }
    var orientation: Position = .bottom

    // Layout: populated by PanelManager after updateItems
    /// Hit-testing rects (includes Fitts' law extension to screen edges).
    var itemRects: [(bundleId: String, index: Int, rect: NSRect)] = []
    /// Visual rects (no edge-extension). Used for hover highlight alignment and debug dumps.
    var visualItemRects: [NSRect] = []
    var items: [TaskbarItem] = []
    private var tabPickerRequest: Task<Void, Never>?
    /// Used for context menu pin/unpin state (includes apps that are pinned even
    /// when the running window item is shown instead of a dedicated pinned item).
    var pinnedBundleIds: Set<String> = []
    /// Labels have no room on a vertical or icons-only bar.
    var pinLabelsAvailable = true
    var hasSeveralBars = false
    /// IDs of user-defined custom items (config.json). Plugin-provided custom items are read-only.
    var userCustomItemIds: Set<String> = []
    /// User-defined tab groups (for context menu + interactions).
    var tabGroups: [TabGroup] = []
    /// Map of visible windowId -> tabGroupId (if the window belongs to a group).
    var windowIdToTabGroupId: [UInt32: String] = [:]
    /// Feature flag: enable window tab group actions in the UI.
    var windowTabGroupsEnabled: Bool = false

    // Mouse state
    private var hoveredIndex: Int? = nil
    private var lastCursorPosition: NSPoint?
    private var middleClickHoverSuppressionPoint: NSPoint?
    private var dragState: DragState? = nil
    private var dragHoverIndex: Int? = nil
    private var trackingArea: NSTrackingArea?
    private var scrollAccumulator: CGFloat = 0
    private var nativeTextOverlayView: PassthroughOverlayView?
    private var nativeTextLabels: [NSTextField] = []
    /// Decorations currently represented by `decorationContainerLayer.sublayers`, by index.
    private var appliedDecorations: [NativeDecoration] = []
    private var appliedDecorationLayoutKey: DecorationLayoutKey?
    /// Inputs last applied to each label in `nativeTextLabels` (nil = hidden/unset).
    private var nativeTextLabelKeys: [NativeTextLabelKey?] = []
    private var itemToolTipKeyByIndex: [Int: String] = [:]
    private var itemToolTipTextByKey: [String: String] = [:]
    private var systemIndicatorToolTipKeys: Set<String> = []
    private(set) var systemIndicatorToolTipTextByMetricId: [String: String] = [:]
    private var hoverToolTipPanel: TaskbarToolTipPanel?
    /// Items with a hover preview show no label while this returns true.
    var previewsEnabled: () -> Bool = { false }
    private var metricPanel: TaskbarToolTipPanel?
    private var metricVisuals: [String: SystemIndicatorVisual] = [:]
    private var nearResourcePucks = false
    private var hoverToolTipWorkItem: DispatchWorkItem?
    private var detailTask: Task<Void, Never>?
    private var pendingToolTipIndex: Int?
    private var visibleToolTipIndex: Int?
    private var visibleToolTipKey: String?
    private var toolTipTheme: Theme = .system
    private var toolTipGlassStyle: GlassStyle = .publicRegular

    // Callbacks (caller sets these with [weak self])
    var onItemClicked: ((Int, MouseButton) -> Void)?
    var onItemReordered: ((Int, Int) -> Void)?
    var onContextAction: ((Int, ContextAction, String?) -> Void)?
    var onAppContextAction: ((AppContextAction) -> Void)?
    var onHoverChanged: ((Int?) -> Void)?
    /// Cursor position in bar-local native coordinates (origin top-left). `nil` when exited.
    var onCursorMoved: ((NSPoint?) -> Void)?
    var onDragStateChanged: (((sourceIndex: Int, insertionIndex: Int, cursorX: Float, cursorOffsetInItem: Float)?) -> Void)?
    /// Drag-hover index while dragging (used for tab group hover-expand).
    var onDragHoverChanged: ((Int?) -> Void)?
    /// Drag drop hook. Return true if drop is handled and reorder should be skipped.
    var onDragDropped: ((Int, Int?) -> Bool)?
    /// Scroll-wheel steps while the cursor is over the bar. `direction` is +1 (next) or -1 (prev).
    var onScrollStep: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Expose this custom NSView as a first-class AX element so XCUITest can
        // deterministically discover the taskbar by identifier.
        setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    deinit {
        #if DEBUG
        print("[DEINIT] NativeBarView")
        #endif
    }

    // MARK: - Layer Setup

    override func makeBackingLayer() -> CALayer {
        retainedRootLayer
    }

    func configure(scale: CGFloat) {
        wantsLayer = true
        setAccessibilityElement(true)
        retainedRootLayer.isOpaque = false
        retainedRootLayer.backgroundColor = NSColor.clear.cgColor
        retainedRootLayer.masksToBounds = false
        if decorationContainerLayer.superlayer == nil {
            retainedRootLayer.addSublayer(decorationContainerLayer)
        }
        if itemContainerLayer.superlayer == nil {
            retainedRootLayer.addSublayer(itemContainerLayer)
        }
        if decorationContainerLayer.superlayer === retainedRootLayer,
           itemContainerLayer.superlayer === retainedRootLayer {
            retainedRootLayer.insertSublayer(decorationContainerLayer, below: itemContainerLayer)
        }

        ensureNativeTextOverlayView()
        synchronizeLayerScale(scale)
        updateTrackingArea()
    }

    func configureToolTipAppearance(theme: Theme, glassStyle: GlassStyle) {
        hideHoverToolTip()
        hoverToolTipPanel = nil
        metricPanel = nil
        toolTipTheme = theme
        toolTipGlassStyle = glassStyle
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateTrackingArea()
    }

    private func updateTrackingArea() {
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    /// Set when the view was re-parented (e.g. glass rebuild) or resized, so the next
    /// display-link frame re-applies the snapshot even if the renderer's did not change.
    private(set) var needsSnapshotReapply = true

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        needsSnapshotReapply = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size {
            needsSnapshotReapply = true
        }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        retainedRootLayer.frame = bounds
        itemContainerLayer.frame = bounds
        decorationContainerLayer.frame = bounds
        nativeTextOverlayView?.frame = bounds
    }

    /// Recovery hook (Space/occlusion return, unsuppress, reveal). Besides relayout, it
    /// drops the decoration and label diff caches so the next apply recreates every
    /// layer and rewrites every label, as every apply did before diffing existed.
    func refreshRetainedLayers() {
        retainedRootLayer.setNeedsLayout()
        itemContainerLayer.setNeedsLayout()
        decorationContainerLayer.setNeedsDisplay()
        appliedDecorations = []
        appliedDecorationLayoutKey = nil
        nativeTextLabelKeys = Array(repeating: nil, count: nativeTextLabelKeys.count)
        needsSnapshotReapply = true
    }

    func applySnapshot(
        _ snapshot: NativeBarSnapshot,
        fontSize: CGFloat,
        barHeight: CGFloat,
        systemIndicatorVisuals: [String: SystemIndicatorVisual] = [:],
        sharedIndicatorToolTips: [String: String]? = nil
    ) {
        let backingScale = currentBackingScale()
        synchronizeLayerScale(backingScale)
        needsSnapshotReapply = false

        itemRects = snapshot.hitRects
        visualItemRects = snapshot.visualRects
        items = snapshot.items.map(\.item)
        updateItemToolTips(
            snapshot: snapshot,
            visuals: systemIndicatorVisuals,
            sharedIndicatorToolTips: sharedIndicatorToolTips
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSubtreeIfNeeded()

        var activeKeys: Set<String> = []
        for presentation in snapshot.items {
            let key = presentation.identity
            activeKeys.insert(key)

            let container = itemLayerPool[key] ?? makeItemContainerLayer(key: key)
            container.isHidden = false
            container.opacity = presentation.alpha
            container.frame = pixelAlignedRect(viewRect(fromTopLeft: presentation.rect), scale: backingScale)
            container.cornerRadius = CGFloat(presentation.cornerRadius)
            container.backgroundColor = presentation.backgroundColor?.cgColor

            let iconLayer = iconLayerPool[key] ?? makeIconLayer(key: key, parent: container)
            iconLayer.isHidden = presentation.icon == nil
            if let icon = presentation.icon {
                let rawIconFrame = container.boundsForTopLeftRect(presentation.iconRect, in: presentation.rect)
                let iconFrame = pixelAlignedRect(rawIconFrame, scale: backingScale)
                let identity = iconRenderIdentity(
                    for: icon,
                    targetSize: iconFrame.size,
                    scale: backingScale
                )
                if iconRenderIdentityByKey[key] != identity || iconLayer.contents == nil {
                    iconLayer.contents = icon
                    iconRenderIdentityByKey[key] = identity
                }
            } else {
                iconLayer.contents = nil
                iconRenderIdentityByKey.removeValue(forKey: key)
            }
            iconLayer.opacity = presentation.iconOpacity
            iconLayer.frame = pixelAlignedRect(
                container.boundsForTopLeftRect(presentation.iconRect, in: presentation.rect),
                scale: backingScale
            )

        }

        pruneInactiveItemLayers(activeKeys: activeKeys)

        applyDecorations(snapshot.decorations, scale: backingScale)

        CATransaction.commit()

        // No refreshRetainedLayers() here: frames were just set explicitly, and a
        // setNeedsDisplay on the empty decoration container only costs a display pass.
        // Space/occlusion recovery still calls it directly.
        updateNativeTextItems(snapshot.nativeTextItems, fontSize: fontSize, barHeight: barHeight)
        // A late focus notification can replace the decoration layer or change
        // tab widths during reflow. Join the same timeline without restarting it.
        if let itemMotion { syncItemMotion(itemMotion) }
    }

    private func updateItemToolTips(
        snapshot: NativeBarSnapshot,
        visuals: [String: SystemIndicatorVisual],
        sharedIndicatorToolTips: [String: String]?
    ) {
        var textByMetricId: [String: String] = [:]
        var textByKey: [String: String] = [:]
        var systemKeys: Set<String> = []
        var keyByIndex: [Int: String] = [:]

        for (index, presentation) in snapshot.items.enumerated() {
            let key = presentation.identity
            let text: String
            if case .customText(let id, _, _) = presentation.item,
               let visual = visuals[id] {
                text = sharedIndicatorToolTips?[id] ?? visual.toolTipText
                textByMetricId[id] = text
                systemKeys.insert(key)
            } else {
                text = presentation.item.displayTitle(iconsOnly: false)
            }

            guard !text.isEmpty else { continue }
            textByKey[key] = text
            keyByIndex[index] = key
        }

        metricVisuals = visuals
        systemIndicatorToolTipTextByMetricId = textByMetricId
        itemToolTipTextByKey = textByKey
        systemIndicatorToolTipKeys = systemKeys
        itemToolTipKeyByIndex = keyByIndex
        refreshVisibleHoverToolTip()
    }

    private func setHoveredIndex(_ index: Int?) {
        guard hoveredIndex != index else { return }
        hoveredIndex = index
        onHoverChanged?(index)
        scheduleHoverToolTip(for: index)
    }

    private func scheduleHoverToolTip(for index: Int?) {
        hideHoverToolTip()

        guard let index,
              itemToolTipKeyByIndex[index] != nil,
              !(items.indices.contains(index) && items[index].hasHoverPreview && previewsEnabled()) else { return }

        pendingToolTipIndex = index
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.showHoverToolTip(for: index)
            }
        }
        hoverToolTipWorkItem = workItem
        if visual(at: index) != nil || items.indices.contains(index) && items[index].isPin {
            // Next turn lets layout settle and cancels an exit in the same event.
            DispatchQueue.main.async(execute: workItem)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
        }
    }

    private func visual(at index: Int) -> SystemIndicatorVisual? {
        guard items.indices.contains(index), case .customText(let id, _, _) = items[index] else { return nil }
        return metricVisuals[id]
    }

    func approachingWindow(at point: NSPoint) -> WindowId? {
        guard let window, window.isVisible, !window.ignoresMouseEvents else { return nil }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let projected = NSPoint(x: max(bounds.minX + 1, min(local.x, bounds.maxX - 1)),
                                y: max(bounds.minY + 1, min(local.y, bounds.maxY - 1)))
        guard let index = indexForPoint(projected), items.indices.contains(index),
              case .window(let id, _, _, _, false, false, _, _) = items[index] else { return nil }
        return id
    }

    func prepareResourceHover(at point: NSPoint) {
        guard let window, window.isVisible, !window.ignoresMouseEvents,
              window.frame.insetBy(dx: -115, dy: -115).contains(point) else {
            nearResourcePucks = false
            return
        }
        let close = items.indices.contains { index in
            guard let metric = visual(at: index)?.metric, metric == .cpu || metric == .ram,
                  let rect = screenRectForVisualItem(at: index) else { return false }
            return rect.insetBy(dx: -115, dy: -115).contains(point)
        }
        if close && !nearResourcePucks { PuckLeaders.shared.refresh() }
        nearResourcePucks = close
    }

    private func showHoverToolTip(for index: Int) {
        hoverToolTipWorkItem = nil
        pendingToolTipIndex = nil
        if let metric = visual(at: index)?.metric, metric == .cpu || metric == .ram,
           hoveredIndex == index, window?.isVisible == true {
            // Overlap a cold inventory with first-time glass panel creation.
            PuckLeaders.shared.refresh()
        }
        drawHoverToolTip(for: index)
        guard visibleToolTipIndex == index, items.indices.contains(index),
              case .customText(let id, _, _) = items[index],
              let metric = SystemIndicatorMetric.allCases.first(where: { $0.id == id }),
              [.cpu, .ram, .codex].contains(metric) else { return }
        if metric == .codex {
            // The rows are already showing. A newer reading redraws them through the visuals.
            NotificationCenter.default.post(name: AIUsageIndicatorProvider.codexHoverNotification, object: nil)
            return
        }
        let key = visibleToolTipKey
        detailTask = Task { [weak self] in
            repeat {
                guard self?.window?.isVisible == true else { self?.hideHoverToolTip(); return }
                await PuckLeaders.shared.refresh()?.value
                guard !Task.isCancelled, self?.visibleToolTipKey == key else { return }
                guard self?.window?.isVisible == true else { self?.hideHoverToolTip(); return }
                self?.drawHoverToolTip(for: index)
                try? await Task.sleep(for: .seconds(3))
            } while !Task.isCancelled
        }
    }

    private func drawHoverToolTip(for index: Int) {
        guard hoveredIndex == index,
              let key = itemToolTipKeyByIndex[index],
              let text = itemToolTipTextByKey[key],
              let anchorRect = screenRectForVisualItem(at: index),
              let parentWindow = window, parentWindow.isVisible,
              let screen = parentWindow.screen else { return }

        let panel: TaskbarToolTipPanel
        var dashboard: MetricDrawerContent?
        if let visual = visual(at: index) {
            dashboard = MetricDrawerContent(visual, visuals: metricVisuals,
                                           leaders: PuckLeaders.shared.cached(visual.metric))
            panel = metricPanel ?? TaskbarToolTipPanel(theme: toolTipTheme, glassStyle: toolTipGlassStyle, dashboard: true)
            metricPanel = panel
        } else if let existing = hoverToolTipPanel {
            panel = existing
        } else {
            panel = TaskbarToolTipPanel(theme: toolTipTheme, glassStyle: toolTipGlassStyle)
            hoverToolTipPanel = panel
        }
        panel.show(
            text: text,
            dashboard: dashboard,
            anchorRect: anchorRect,
            on: screen,
            position: orientation,
            parentWindow: parentWindow
        )
        visibleToolTipIndex = index
        visibleToolTipKey = key
    }

    private func refreshVisibleHoverToolTip() {
        guard let index = visibleToolTipIndex,
              let key = itemToolTipKeyByIndex[index],
              itemToolTipTextByKey[key] != nil else {
            if visibleToolTipIndex != nil { hideHoverToolTip() }
            return
        }
        if visibleToolTipKey != key || (metricPanel?.isVisible == true) != (visual(at: index) != nil) {
            scheduleHoverToolTip(for: index)
        } else if visual(at: index) != nil {
            drawHoverToolTip(for: index)
        }
    }

    private func hideHoverToolTip() {
        detailTask?.cancel()
        detailTask = nil
        hoverToolTipWorkItem?.cancel()
        hoverToolTipWorkItem = nil
        pendingToolTipIndex = nil
        visibleToolTipIndex = nil
        visibleToolTipKey = nil
        hoverToolTipPanel?.hide()
        metricPanel?.hide()
    }

    private func makeItemContainerLayer(key: String) -> CALayer {
        let layer = CALayer()
        layer.name = "item-\(key)"
        layer.masksToBounds = false
        configureLayerQuality(layer, scale: retainedRootLayer.contentsScale)
        itemContainerLayer.addSublayer(layer)
        itemLayerPool[key] = layer
        return layer
    }

    private func makeIconLayer(key: String, parent: CALayer) -> CALayer {
        let layer = CALayer()
        layer.name = "icon-\(key)"
        layer.contentsGravity = .resizeAspect
        configureIconLayerQuality(layer, scale: retainedRootLayer.contentsScale)
        parent.addSublayer(layer)
        iconLayerPool[key] = layer
        return layer
    }

    private func pruneInactiveItemLayers(activeKeys: Set<String>) {
        let staleKeys = itemLayerPool.keys.filter { !activeKeys.contains($0) }
        for key in staleKeys {
            iconLayerPool.removeValue(forKey: key)?.removeFromSuperlayer()
            itemLayerPool.removeValue(forKey: key)?.removeFromSuperlayer()
            iconRenderIdentityByKey.removeValue(forKey: key)
        }
    }

    func debugLayerPoolCounts() -> (items: Int, icons: Int) {
        (itemLayerPool.count, iconLayerPool.count)
    }

    func debugLayerScales() -> (root: CGFloat, item: [CGFloat], icon: [CGFloat], text: [CGFloat]) {
        (
            retainedRootLayer.contentsScale,
            itemLayerPool.values.map(\.contentsScale),
            iconLayerPool.values.map(\.contentsScale),
            nativeTextLabels.compactMap { $0.layer?.contentsScale }
        )
    }

    func debugIconLayerFrames() -> [NSRect] {
        iconLayerPool.values.filter { !$0.isHidden }.map(\.frame)
    }

    func debugIconLayerContentTypes() -> [String] {
        iconLayerPool.values.filter { !$0.isHidden }.map { layer in
            guard let contents = layer.contents else { return "nil" }
            return String(describing: type(of: contents))
        }
    }

    func debugDecorationLayerSublayerNames() -> [[String]] {
        decorationContainerLayer.sublayers?.map { decorationLayer in
            recursiveLayerNames(in: decorationLayer)
        } ?? []
    }

    func debugRetainedLayerOrder() -> [String] {
        retainedRootLayer.sublayers?.compactMap { layer in
            if layer === decorationContainerLayer { return "decorations" }
            if layer === itemContainerLayer { return "items" }
            return layer.name
        } ?? []
    }

    private func recursiveLayerNames(in layer: CALayer) -> [String] {
        (layer.sublayers ?? []).flatMap { sublayer in
            [sublayer.name].compactMap { $0 } + recursiveLayerNames(in: sublayer)
        }
    }

    /// Rebuilds only decoration layers whose decoration changed. Recreating every
    /// layer (shadows, gradients) on each apply made WindowServer re-render them all
    /// and recomposite the full bar width under the glass.
    private func applyDecorations(_ decorations: [NativeDecoration], scale: CGFloat) {
        let layoutKey = DecorationLayoutKey(
            scale: scale,
            boundsHeight: bounds.height,
            appearanceName: effectiveAppearance.name,
            increaseContrast: SystemAccessibilityPreferences.increaseContrast
        )
        let existing = decorationContainerLayer.sublayers ?? []
        let canDiff = Self.canDiffDecorations(
            previous: appliedDecorations,
            next: decorations,
            existingLayerCount: existing.count,
            sameLayout: layoutKey == appliedDecorationLayoutKey
        )

        if canDiff {
            for index in Self.changedDecorationIndices(previous: appliedDecorations, next: decorations) {
                decorationContainerLayer.replaceSublayer(
                    existing[index],
                    with: makeDecorationLayer(decorations[index], scale: scale)
                )
            }
        } else {
            existing.forEach { $0.removeFromSuperlayer() }
            for decoration in decorations {
                decorationContainerLayer.addSublayer(makeDecorationLayer(decoration, scale: scale))
            }
        }
        appliedDecorations = decorations
        appliedDecorationLayoutKey = layoutKey
    }

    private struct DecorationLayoutKey: Equatable {
        let scale: CGFloat
        let boundsHeight: CGFloat
        // Dynamic system colors compare equal across light/dark but resolve differently.
        let appearanceName: NSAppearance.Name
        // decorationDepthTokens reads Increase Contrast directly.
        let increaseContrast: Bool
    }

    nonisolated static func canDiffDecorations(
        previous: [NativeDecoration],
        next: [NativeDecoration],
        existingLayerCount: Int,
        sameLayout: Bool
    ) -> Bool {
        sameLayout && previous.count == next.count && existingLayerCount == next.count
    }

    nonisolated static func changedDecorationIndices(
        previous: [NativeDecoration],
        next: [NativeDecoration]
    ) -> [Int] {
        guard previous.count == next.count else { return Array(next.indices) }
        return next.indices.filter { previous[$0] != next[$0] }
    }

    private func makeDecorationLayer(_ decoration: NativeDecoration, scale: CGFloat) -> CALayer {
        if shouldUseLayeredGlass(for: decoration) {
            return makeLayeredGlassDecorationLayer(decoration, scale: scale)
        }

        let layer = CALayer()
        layer.frame = pixelAlignedRect(viewRect(fromTopLeft: decoration.rect), scale: scale)
        layer.cornerRadius = CGFloat(decoration.cornerRadius)
        layer.backgroundColor = decoration.color.withAlphaComponent(CGFloat(decoration.alpha)).cgColor
        layer.opacity = 1
        configureLayerQuality(layer, scale: scale)
        return layer
    }

    private func shouldUseLayeredGlass(for decoration: NativeDecoration) -> Bool {
        guard decoration.usesLayeredGlass else { return false }
        switch decoration.kind {
        case .hover, .focus, .badge, .pluginState, .stackPlate, .systemMetricShell:
            return decoration.rect.width >= 4 && decoration.rect.height >= 4
        case .pin, .separator, .dragShadow, .systemMetricTrack, .systemMetricFill, .systemMetricGraph:
            return false
        }
    }

    private func makeLayeredGlassDecorationLayer(_ decoration: NativeDecoration, scale: CGFloat) -> CALayer {
        let frame = pixelAlignedRect(viewRect(fromTopLeft: decoration.rect), scale: scale)
        let radius = CGFloat(decoration.cornerRadius)
        let tokens = decorationDepthTokens(for: decoration)

        let container = CALayer()
        container.name = "glass-\(decoration.kind)"
        container.frame = frame
        container.cornerRadius = radius
        container.masksToBounds = false
        container.opacity = 1
        configureLayerQuality(container, scale: scale)

        if tokens.shadowAlpha > 0 {
            container.shadowColor = NSColor.black.cgColor
            container.shadowOpacity = tokens.shadowAlpha
            container.shadowRadius = tokens.shadowRadius
            container.shadowOffset = CGSize(width: 0, height: tokens.shadowOffsetY)
            container.shadowPath = CGPath(
                roundedRect: container.bounds,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
        }

        let base = CALayer()
        base.name = "glass-fill"
        base.frame = container.bounds
        base.cornerRadius = radius
        base.masksToBounds = true
        base.backgroundColor = decoration.color
            .withAlphaComponent(CGFloat(decoration.alpha) * tokens.fillScale)
            .cgColor
        base.borderWidth = max(0.5, 1.0 / max(scale, 1.0))
        base.borderColor = NSColor.white.withAlphaComponent(tokens.edgeAlpha).cgColor
        configureLayerQuality(base, scale: scale)
        container.addSublayer(base)

        let topHighlight = CAGradientLayer()
        topHighlight.name = "glass-top-highlight"
        topHighlight.frame = CGRect(
            x: 1 / max(scale, 1),
            y: container.bounds.height * 0.52,
            width: max(0, container.bounds.width - 2 / max(scale, 1)),
            height: max(1, container.bounds.height * 0.48)
        )
        topHighlight.cornerRadius = max(0, radius - 1)
        topHighlight.masksToBounds = true
        topHighlight.colors = [
            NSColor.white.withAlphaComponent(tokens.topHighlightAlpha).cgColor,
            NSColor.white.withAlphaComponent(tokens.topHighlightAlpha * 0.22).cgColor,
            NSColor.clear.cgColor,
        ]
        topHighlight.locations = [0, 0.42, 1]
        topHighlight.startPoint = CGPoint(x: 0.5, y: 1)
        topHighlight.endPoint = CGPoint(x: 0.5, y: 0)
        configureLayerQuality(topHighlight, scale: scale)
        base.addSublayer(topHighlight)

        let lowerShade = CAGradientLayer()
        lowerShade.name = "glass-lower-shade"
        lowerShade.frame = CGRect(
            x: 0,
            y: 0,
            width: container.bounds.width,
            height: max(1, container.bounds.height * 0.50)
        )
        lowerShade.colors = [
            NSColor.black.withAlphaComponent(tokens.lowerShadeAlpha).cgColor,
            NSColor.clear.cgColor,
        ]
        lowerShade.locations = [0, 1]
        lowerShade.startPoint = CGPoint(x: 0.5, y: 0)
        lowerShade.endPoint = CGPoint(x: 0.5, y: 1)
        configureLayerQuality(lowerShade, scale: scale)
        base.addSublayer(lowerShade)

        if decoration.visualDepth == .rich && decoration.rect.width > 12 && decoration.rect.height > 8 {
            let specular = CALayer()
            specular.name = "glass-specular-edge"
            specular.frame = CGRect(
                x: max(2, container.bounds.width * 0.10),
                y: container.bounds.height - max(1, 1.5 / max(scale, 1)) - 2 / max(scale, 1),
                width: container.bounds.width * 0.58,
                height: max(1, 1.5 / max(scale, 1))
            )
            specular.cornerRadius = specular.frame.height / 2
            specular.backgroundColor = NSColor.white.withAlphaComponent(tokens.topHighlightAlpha * 0.86).cgColor
            configureLayerQuality(specular, scale: scale)
            base.addSublayer(specular)
        }

        return container
    }

    private func decorationDepthTokens(for decoration: NativeDecoration) -> DecorationDepthTokens {
        let depth = CGFloat(decoration.visualDepth.floatValue)
        let contrastBoost: CGFloat = SystemAccessibilityPreferences.increaseContrast ? 0.08 : 0
        let shadowScale: Float = SystemAccessibilityPreferences.increaseContrast ? 0.65 : 1.0

        switch decoration.kind {
        case .focus:
            return DecorationDepthTokens(
                fillScale: 0.72 + depth * 0.22,
                edgeAlpha: 0.20 + depth * 0.16 + contrastBoost,
                topHighlightAlpha: 0.24 + depth * 0.20 + contrastBoost,
                lowerShadeAlpha: 0.06 + depth * 0.08,
                shadowAlpha: Float(0.05 + depth * 0.08) * shadowScale,
                shadowRadius: 3 + depth * 5,
                shadowOffsetY: -0.5
            )
        case .pluginState:
            return DecorationDepthTokens(
                fillScale: 0.76 + depth * 0.20,
                edgeAlpha: 0.16 + depth * 0.14 + contrastBoost,
                topHighlightAlpha: 0.18 + depth * 0.18 + contrastBoost,
                lowerShadeAlpha: 0.05 + depth * 0.07,
                shadowAlpha: Float(0.03 + depth * 0.05) * shadowScale,
                shadowRadius: 2 + depth * 4,
                shadowOffsetY: -0.4
            )
        case .badge:
            return DecorationDepthTokens(
                fillScale: 0.82 + depth * 0.16,
                edgeAlpha: 0.18 + depth * 0.16 + contrastBoost,
                topHighlightAlpha: 0.22 + depth * 0.18 + contrastBoost,
                lowerShadeAlpha: 0.06 + depth * 0.07,
                shadowAlpha: Float(0.02 + depth * 0.04) * shadowScale,
                shadowRadius: 1.5 + depth * 3,
                shadowOffsetY: -0.3
            )
        case .hover, .stackPlate:
            fallthrough
        default:
            return DecorationDepthTokens(
                fillScale: 0.66 + depth * 0.20,
                edgeAlpha: 0.13 + depth * 0.14 + contrastBoost,
                topHighlightAlpha: 0.18 + depth * 0.18 + contrastBoost,
                lowerShadeAlpha: 0.04 + depth * 0.08,
                shadowAlpha: Float(0.02 + depth * 0.06) * shadowScale,
                shadowRadius: 2 + depth * 5,
                shadowOffsetY: -0.4
            )
        }
    }

    private func currentBackingScale() -> CGFloat {
        max(1.0, window?.backingScaleFactor ?? retainedRootLayer.contentsScale)
    }

    private func synchronizeLayerScale(_ scale: CGFloat) {
        let scale = max(1.0, scale)
        configureLayerQuality(retainedRootLayer, scale: scale)
        configureLayerQuality(itemContainerLayer, scale: scale)
        configureLayerQuality(decorationContainerLayer, scale: scale)
        nativeTextOverlayView?.layer?.contentsScale = scale
        nativeTextOverlayView?.layer?.rasterizationScale = scale

        for layer in itemLayerPool.values {
            configureLayerQuality(layer, scale: scale)
        }
        for layer in iconLayerPool.values {
            configureIconLayerQuality(layer, scale: scale)
        }
        for label in nativeTextLabels {
            configureTextLabelQuality(label, scale: scale)
        }
    }

    private func configureLayerQuality(_ layer: CALayer, scale: CGFloat) {
        layer.contentsScale = scale
        layer.rasterizationScale = scale
        layer.allowsEdgeAntialiasing = true
    }

    private func configureIconLayerQuality(_ layer: CALayer, scale: CGFloat) {
        configureLayerQuality(layer, scale: scale)
        layer.magnificationFilter = .linear
        layer.minificationFilter = .trilinear
        layer.minificationFilterBias = 0
    }

    private func configureTextLabelQuality(_ label: NSTextField, scale: CGFloat) {
        label.wantsLayer = true
        label.layer?.contentsScale = scale
        label.layer?.rasterizationScale = scale
        label.layer?.allowsEdgeAntialiasing = true
    }

    private func pixelAlignedRect(_ rect: NSRect, scale: CGFloat) -> NSRect {
        let scale = max(1.0, scale)
        let minX = (rect.minX * scale).rounded() / scale
        let minY = (rect.minY * scale).rounded() / scale
        let maxX = (rect.maxX * scale).rounded() / scale
        let maxY = (rect.maxY * scale).rounded() / scale
        return NSRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    private func iconRenderIdentity(
        for image: NSImage,
        targetSize: NSSize,
        scale: CGFloat
    ) -> IconLayerRenderIdentity {
        IconLayerRenderIdentity(
            source: ObjectIdentifier(image),
            widthPointsKey: Int((targetSize.width * 1000).rounded()),
            heightPointsKey: Int((targetSize.height * 1000).rounded()),
            scaleKey: Int((scale * 1000).rounded())
        )
    }

    private func viewRect(fromTopLeft rect: NSRect) -> NSRect {
        NSRect(
            x: rect.minX,
            y: bounds.height - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    // MARK: - Native Text Overlay

    private func ensureNativeTextOverlayView() {
        if nativeTextOverlayView != nil { return }
        let overlay = PassthroughOverlayView(frame: bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(overlay)
        nativeTextOverlayView = overlay
    }

    private func makeNativeTextLabel() -> NSTextField {
        let label = NSTextField(frame: .zero)
        label.cell = TaskbarTextFieldCell(textCell: "")
        label.backgroundColor = .clear
        label.isBordered = false
        label.isBezeled = false
        label.isSelectable = false
        label.wantsLayer = true
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        label.cell?.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        return label
    }

    func updateNativeTextItems(
        _ items: [NativeTextOverlayItem],
        fontSize: CGFloat,
        barHeight: CGFloat
    ) {
        ensureNativeTextOverlayView()
        guard let overlay = nativeTextOverlayView else { return }

        while nativeTextLabels.count < items.count {
            let label = makeNativeTextLabel()
            nativeTextLabels.append(label)
            overlay.addSubview(label)
        }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let tabularDigitFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        let backingScale = currentBackingScale()
        if nativeTextLabelKeys.count < nativeTextLabels.count {
            nativeTextLabelKeys.append(
                contentsOf: Array(repeating: nil, count: nativeTextLabels.count - nativeTextLabelKeys.count)
            )
        }

        for (idx, item) in items.enumerated() {
            let label = nativeTextLabels[idx]
            // Each NSTextField setter below marks the label for redraw even when the
            // value is unchanged; skip labels whose inputs are all the same.
            let key = NativeTextLabelKey(
                item: item,
                fontSize: fontSize,
                barHeight: barHeight,
                backingScale: backingScale,
                boundsHeight: bounds.height
            )
            if nativeTextLabelKeys[idx] == key, !label.isHidden {
                continue
            }
            nativeTextLabelKeys[idx] = key
            configureTextLabelQuality(label, scale: backingScale)
            label.isHidden = false
            label.font = item.badgeFontSize.map { .monospacedDigitSystemFont(ofSize: $0, weight: .semibold) }
                ?? (item.usesTabularDigits ? tabularDigitFont : font)
            (label.cell as? TaskbarTextFieldCell)?.usesCompactHorizontalMetrics =
                item.usesCompactHorizontalMetrics
            let lineBreakMode: NSLineBreakMode = item.usesCompactHorizontalMetrics
                ? .byClipping
                : .byTruncatingTail
            label.lineBreakMode = lineBreakMode
            label.cell?.lineBreakMode = lineBreakMode
            label.alignment = item.usesTabularDigits ? .center : .natural
            label.cell?.alignment = label.alignment
            label.textColor = NSColor.white.withAlphaComponent(item.isDimmed ? 0.45 : 0.9)
            label.stringValue = item.title
            let measuredHeight = ceil(label.intrinsicContentSize.height)
            let isBadge = item.badgeFontSize != nil
            let lineHeight = isBadge ? CGFloat(item.slotHeight ?? 0) : max(1, measuredHeight)
            (label.cell as? TaskbarTextFieldCell)?.badgeColor = isBadge ? .systemRed : nil
            let y: CGFloat = {
                if let nativeY = item.nativeY, let slotHeight = item.slotHeight {
                    // Vertical sidebar path:
                    // renderer provides top-left (native top-left space) slot bounds per item.
                    // Convert to NSView bottom-left coordinates and center text per row.
                    let top = CGFloat(nativeY) + (CGFloat(slotHeight) - lineHeight) / 2.0
                    let viewY = bounds.height - top - lineHeight
                    return (viewY * backingScale).rounded() / backingScale
                }

                // Horizontal path: center within bar height.
                let centeredY = (barHeight - lineHeight) / 2.0
                return (centeredY * backingScale).rounded() / backingScale
            }()
            let x = (CGFloat(item.x) * backingScale).rounded() / backingScale
            let width = (max(0, CGFloat(item.maxWidth)) * backingScale).rounded() / backingScale
            label.frame = NSRect(
                x: x,
                y: y,
                width: width,
                height: lineHeight
            )
        }

        if nativeTextLabels.count > items.count {
            for idx in items.count..<nativeTextLabels.count where !nativeTextLabels[idx].isHidden {
                nativeTextLabels[idx].isHidden = true
                nativeTextLabels[idx].stringValue = ""
                nativeTextLabelKeys[idx] = nil
            }
        }
    }

    /// Every input that affects how a native text label is configured.
    private struct NativeTextLabelKey: Equatable {
        let itemIndex: Int
        let title: String
        let x: Float
        let maxWidth: Float
        let isDimmed: Bool
        let usesTabularDigits: Bool
        let usesCompactHorizontalMetrics: Bool
        let nativeY: Float?
        let badgeFontSize: CGFloat?
        let slotHeight: Float?
        let fontSize: CGFloat
        let barHeight: CGFloat
        let backingScale: CGFloat
        let boundsHeight: CGFloat

        init(
            item: NativeTextOverlayItem,
            fontSize: CGFloat,
            barHeight: CGFloat,
            backingScale: CGFloat,
            boundsHeight: CGFloat
        ) {
            itemIndex = item.itemIndex
            title = item.title
            x = item.x
            maxWidth = item.maxWidth
            isDimmed = item.isDimmed
            usesTabularDigits = item.usesTabularDigits
            usesCompactHorizontalMetrics = item.usesCompactHorizontalMetrics
            nativeY = item.nativeY
            badgeFontSize = item.badgeFontSize
            slotHeight = item.slotHeight
            self.fontSize = fontSize
            self.barHeight = barHeight
            self.backingScale = backingScale
            self.boundsHeight = boundsHeight
        }
    }

    // MARK: - Hit Testing

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func indexForPoint(_ point: NSPoint) -> Int? {
        // NSView coordinates: origin at bottom-left
        // Our rects are in native/top-left coords, so flip Y
        let flippedY = bounds.height - point.y
        let testPoint = NSPoint(x: point.x, y: flippedY)

        for item in itemRects {
            if item.rect.contains(testPoint) {
                return item.index
            }
        }

        for (idx, rect) in visualItemRects.enumerated() where rect.contains(testPoint) {
            return idx
        }
        return nil
    }

    private func dragIndexForPoint(_ point: NSPoint) -> Int? {
        let flippedY = bounds.height - point.y
        let testPoint = NSPoint(x: point.x, y: flippedY)

        for (idx, rect) in visualItemRects.enumerated() where rect.contains(testPoint) {
            return idx
        }
        for item in itemRects where item.rect.contains(testPoint) {
            return item.index
        }
        return nil
    }

    private func dragRects() -> [(index: Int, rect: NSRect)] {
        if !visualItemRects.isEmpty {
            return visualItemRects.enumerated().map { (index: $0.offset, rect: $0.element) }
        }
        return itemRects.map { (index: $0.index, rect: $0.rect) }
    }

    private func dragPrimaryCoordinate(point: NSPoint, flippedY: CGFloat) -> CGFloat {
        orientation.isVertical ? flippedY : point.x
    }

    private func insertionIndexForDrag(primaryCoordinate: CGFloat, source: Int? = nil) -> Int {
        let rects = dragRects()
        var insertAt = rects.count
        for item in rects {
            let mid = orientation.isVertical ? item.rect.midY : item.rect.midX
            if primaryCoordinate < mid {
                insertAt = item.index
                break
            }
        }
        if let source, let lane = NativeBarRenderer.dragLane(of: source, items: items) {
            return min(max(insertAt, lane.lowerBound), lane.upperBound)
        }
        return insertAt
    }

    private func dragLaneRect() -> NSRect? {
        let rects = dragRects().map(\.rect)
        guard var union = rects.first else { return nil }
        for rect in rects.dropFirst() {
            union = union.union(rect)
        }
        return union
    }

    private func isPointInsideDragLane(_ point: NSPoint) -> Bool {
        guard let laneRect = dragLaneRect() else { return false }
        let flippedY = bounds.height - point.y
        let testPoint = NSPoint(x: point.x, y: flippedY)
        // The reorder lane is intentionally unbounded along the bar's primary
        // axis. This lets a release beyond either screen edge commit to the
        // first/last slot while a perpendicular drag away from the bar still
        // cancels the reorder.
        if orientation.isVertical {
            return (laneRect.minX...laneRect.maxX).contains(testPoint.x)
        }
        return (laneRect.minY...laneRect.maxY).contains(testPoint.y)
    }

    nonisolated static func shouldBeginDrag(
        startPoint: NSPoint,
        currentPoint: NSPoint,
        threshold: CGFloat = CGFloat(LayoutConstants.dragThreshold)
    ) -> Bool {
        let dx = currentPoint.x - startPoint.x
        let dy = currentPoint.y - startPoint.y
        let dist = sqrt(dx * dx + dy * dy)
        return dist >= threshold
    }

    nonisolated static func resolveDragCompletionDecision(
        sourceIndex: Int,
        isDragging: Bool,
        isInsideReorderLane: Bool,
        dropIndex: Int?,
        finalInsertionIndex: Int?,
        specialDropHandled: Bool
    ) -> DragCompletionDecision {
        guard sourceIndex >= 0 else { return .cancel }
        guard isDragging else { return .click(sourceIndex: sourceIndex) }
        if specialDropHandled {
            return .specialDrop(sourceIndex: sourceIndex, dropIndex: dropIndex)
        }
        guard isInsideReorderLane else { return .cancel }
        guard let finalInsertionIndex, finalInsertionIndex >= 0 else { return .cancel }
        guard finalInsertionIndex != sourceIndex, finalInsertionIndex != sourceIndex + 1 else {
            return .cancel
        }
        return .reorder(from: sourceIndex, to: finalInsertionIndex, dropIndex: dropIndex)
    }

    // Internal test hook (top-left item coordinates).
    func debugItemRects() -> [NSRect] { dragRects().map(\.rect) }

    // Internal test hook (uses view coordinates).
    func debugInsertionIndexForDrag(at point: NSPoint) -> Int {
        let flippedY = bounds.height - point.y
        let primary = dragPrimaryCoordinate(point: point, flippedY: flippedY)
        return insertionIndexForDrag(primaryCoordinate: primary)
    }

    // Internal test hook (uses view coordinates).
    func debugIndexForPoint(_ point: NSPoint) -> Int? {
        indexForPoint(point)
    }

    // Internal test hook (uses view coordinates).
    func debugIsPointInsideDragLane(_ point: NSPoint) -> Bool {
        isPointInsideDragLane(point)
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        tabPickerRequest?.cancel()
        hideHoverToolTip()
        let point = convert(event.locationInWindow, from: nil)
        let index = dragIndexForPoint(point)
        Log.ui.notice("Bar mouseDown display=\(self.displayId) x=\(point.x, format: .fixed(precision: 2)) y=\(point.y, format: .fixed(precision: 3)) boundsH=\(self.bounds.height, format: .fixed(precision: 1)) index=\(index.map(String.init) ?? "nil", privacy: .public) clicks=\(event.clickCount)")
        guard let index else { return }

        // Record potential drag start
        let itemRect = dragRects().first { $0.index == index }?.rect ?? .zero
        let flippedY = bounds.height - point.y
        let offsetInItem: CGFloat = orientation.isVertical
            ? (flippedY - itemRect.minY)
            : (point.x - itemRect.minX)

        dragState = DragState(
            sourceIndex: index,
            startPoint: NSPoint(x: point.x, y: flippedY),
            cursorOffsetInItem: offsetInItem
        )
    }

    override func mouseDragged(with event: NSEvent) {
        guard var state = dragState else { return }
        guard items.indices.contains(state.sourceIndex), items[state.sourceIndex].supportsTaskbarDrag else { return }
        let point = convert(event.locationInWindow, from: nil)
        let flippedY = bounds.height - point.y

        if !state.isDragging {
            if !Self.shouldBeginDrag(
                startPoint: state.startPoint,
                currentPoint: NSPoint(x: point.x, y: flippedY)
            ) {
                return
            }
            state.isDragging = true
            // Clear hover when drag starts
            onHoverChanged?(nil)
            dragHoverIndex = nil
            onDragHoverChanged?(nil)
        }

        // Compute insertion index on the primary axis (x for horizontal, y for vertical).
        let cursorPrimary = dragPrimaryCoordinate(point: point, flippedY: flippedY)
        let insertAt = insertionIndexForDrag(primaryCoordinate: cursorPrimary, source: state.sourceIndex)

        state.insertionIndex = insertAt
        dragState = state

        // Track hover target while dragging (separate from normal hover highlight).
        let hover = dragIndexForPoint(point)
        if hover != dragHoverIndex {
            dragHoverIndex = hover
            onDragHoverChanged?(hover)
        }

        // Fire every frame for smooth cursor tracking
        onDragStateChanged?((
            sourceIndex: state.sourceIndex,
            insertionIndex: insertAt,
            cursorX: Float(cursorPrimary),
            cursorOffsetInItem: Float(state.cursorOffsetInItem)
        ))
    }

    override func mouseUp(with event: NSEvent) {
        // Update cursor position for invalidateHover() after reorder
        lastCursorPosition = convert(event.locationInWindow, from: nil)
        Log.ui.notice("Bar mouseUp display=\(self.displayId) y=\(Double(self.lastCursorPosition?.y ?? -1), format: .fixed(precision: 3)) source=\(self.dragState.map { String($0.sourceIndex) } ?? "nil", privacy: .public) dragging=\(self.dragState?.isDragging == true)")

        if let state = dragState, state.isDragging {
            let dropPoint = lastCursorPosition ?? .zero
            let dropIndex = dragIndexForPoint(dropPoint)
            let flippedY = bounds.height - dropPoint.y
            let finalInsertionIndex = insertionIndexForDrag(
                primaryCoordinate: dragPrimaryCoordinate(point: dropPoint, flippedY: flippedY),
                source: state.sourceIndex
            )
            let decision = Self.resolveDragCompletionDecision(
                sourceIndex: state.sourceIndex,
                isDragging: state.isDragging,
                isInsideReorderLane: isPointInsideDragLane(dropPoint),
                dropIndex: dropIndex,
                finalInsertionIndex: finalInsertionIndex,
                specialDropHandled: onDragDropped?(state.sourceIndex, dropIndex) == true
            )

            if case .specialDrop = decision {
                onDragStateChanged?(nil)
                dragHoverIndex = nil
                onDragHoverChanged?(nil)
                dragState = nil
                return
            }

            if case .reorder(let from, let to, _) = decision {
                onItemReordered?(from, to)
            }

            // Then clear drag visual (endDrag is a no-op if cancelDrag already ran)
            onDragStateChanged?(nil)
            dragHoverIndex = nil
            onDragHoverChanged?(nil)
        } else if let state = dragState {
            // Simple click (no drag)
            if event.modifierFlags.contains(.option), items.indices.contains(state.sourceIndex),
               !Self.terminalWindowIds(items[state.sourceIndex]).isEmpty {
                showTerminalTabs(for: items[state.sourceIndex])
            } else {
                onItemClicked?(state.sourceIndex, .left)
            }
        }

        dragState = nil
    }

    // Only retain a weak handle so rapid closes can replace the previous glint.
    private var closeGlints: [CALayer] = []

    private struct ItemMotion {
        let frames: [String: CGRect]
        let previousFocus: String?
        var entering: Set<String> = []
        let start: CFTimeInterval
        let duration: CFTimeInterval
        var curve = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.24, 1)
    }
    private var itemMotion: ItemMotion?

    private func windowKey(at index: Int?) -> String? {
        if let index, items.indices.contains(index), let pin = items[index].pinIdentity { return pin }
        guard let index, items.indices.contains(index),
              case .window(let id, _, _, _, _, _, _, _) = items[index] else { return nil }
        return "window-\(id.raw)"
    }

    static var itemMotionEnabled: Bool {
        !SystemAccessibilityPreferences.reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func closingWindow(in ids: Set<UInt32>) -> UInt32? {
        for case .window(let id, _, _, _, _, _, _, _) in items where ids.contains(id.raw) {
            return id.raw
        }
        return nil
    }

    private func motionFrames() -> [String: CGRect] {
        itemLayerPool.mapValues { layer in
            itemMotion == nil ? layer.frame : (layer.presentation()?.frame ?? layer.frame)
        }
    }

    func prepareOpen(in ids: Set<UInt32>) -> (AnimationProfile) -> Void {
        let oldFrames = motionFrames()
        let previousFocus = windowKey(at: appliedDecorations.first { $0.kind == .focus }?.itemIndex)
        return { [weak self] profile in
            guard let self else { return }
            let entering = Set(ids.compactMap { id -> String? in
                let key = "window-\(id)"
                guard oldFrames[key] == nil, let layer = self.itemLayerPool[key],
                      layer.frame.intersects(self.bounds) else { return nil }
                return key
            })
            guard !entering.isEmpty else { return }
            let duration: Double = switch profile {
            case .snappyMinimal: 0.14
            case .balancedSpring: 0.20
            case .richExpressive: 0.26
            }
            let start = CACurrentMediaTime()
            let motion = ItemMotion(frames: oldFrames, previousFocus: previousFocus,
                                    entering: entering, start: start, duration: duration,
                                    curve: CAMediaTimingFunction(controlPoints: 0.18, 0.78, 0.24, 1))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.itemMotion = motion
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    if self?.itemMotion?.start == start { self?.itemMotion = nil }
                }
            }
            self.syncItemMotion(motion)
            CATransaction.commit()
        }
    }

    // Carry the source icon and geometry across the synchronous reflow. All
    // hit testing uses the new layout immediately. Never capture window pixels.
    func prepareClose(in ids: Set<UInt32>) -> ((AnimationProfile) -> Void)? {
        // Quitting an app removes all of its windows at once. Animate each one
        // (bounded) under a single neighbour motion.
        var keys: [String] = []
        for case .window(let id, _, _, _, _, _, _, _) in items where ids.contains(id.raw) {
            let key = "window-\(id.raw)"
            guard let container = itemLayerPool[key], container.frame.intersects(bounds) else { continue }
            keys.append(key)
            if keys.count == Self.maxSimultaneousCloses { break }
        }
        guard !keys.isEmpty else { return nil }
        let previousFocus = windowKey(at: appliedDecorations.first { $0.kind == .focus }?.itemIndex)
        let oldFrames = motionFrames()
        let closing = keys.map { (key: $0, frame: oldFrames[$0] ?? itemLayerPool[$0]!.frame, icon: iconLayerPool[$0]) }
        return { [weak self] profile in
            guard let self else { return }
            let gone = closing.filter { self.itemLayerPool[$0.key] == nil }
            guard !gone.isEmpty else { return }
            self.playCloseFeedback(gone.map { ($0.frame, $0.icon) }, oldFrames: oldFrames,
                                   previousFocus: previousFocus, profile: profile)
        }
    }

    static let maxSimultaneousCloses = 8

    private func playCloseFeedback(_ closing: [(rect: CGRect, icon: CALayer?)],
                                   oldFrames: [String: CGRect], previousFocus: String?, profile: AnimationProfile) {
        let duration: Double = switch profile {
        case .snappyMinimal: 0.17
        case .balancedSpring: 0.24
        case .richExpressive: 0.30
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for glint in closeGlints { glint.removeFromSuperlayer() }
        closeGlints.removeAll()
        let start = CACurrentMediaTime()
        var rims: [CALayer] = []
        for (rect, icon) in closing {
            let frame = rect.intersection(bounds).insetBy(dx: 1, dy: 1)
            guard frame.width >= 6, frame.height >= 6 else { continue }
            rims.append(addCloseGlint(in: frame, icon: icon, start: start, duration: duration))
        }
        closeGlints = rims
        let motion = ItemMotion(frames: oldFrames, previousFocus: previousFocus,
                                 start: start, duration: duration)
        itemMotion = motion
        syncItemMotion(motion)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                if self?.itemMotion?.start == start { self?.itemMotion = nil }
                for rim in rims { rim.removeFromSuperlayer() }
            }
        }
        CATransaction.commit()
    }

    private func addCloseGlint(in frame: CGRect, icon: CALayer?, start: CFTimeInterval, duration: Double) -> CALayer {
        let rim = CAGradientLayer()
        rim.name = "close-glint"
        rim.frame = frame
        rim.contentsScale = retainedRootLayer.contentsScale
        rim.cornerRadius = min(frame.width, frame.height) * 0.46
        rim.borderWidth = 1 / max(1, rim.contentsScale)
        rim.borderColor = NSColor.white.withAlphaComponent(0.52).cgColor
        rim.startPoint = CGPoint(x: 0.15, y: 1)
        rim.endPoint = CGPoint(x: 0.85, y: 0)
        rim.backgroundColor = NSColor(white: 0.13, alpha: SystemAccessibilityPreferences.reduceTransparency ? 1 : 0.84).cgColor
        rim.colors = [0.54, 0.18, 0.07, 0.30].map { NSColor.white.withAlphaComponent($0).cgColor }
        rim.locations = [0, 0.27, 0.65, 1]
        rim.opacity = 0
        retainedRootLayer.addSublayer(rim)

        // Pruning detached this layer from its old item. Reuse its rendered
        // contents and let the icon travel toward the middle of the capsule.
        if let icon, icon.superlayer == nil, !icon.isHidden {
            let travel = CABasicAnimation(keyPath: "position")
            travel.fromValue = icon.position
            icon.position = CGPoint(x: rim.bounds.midX, y: rim.bounds.midY)
            travel.toValue = icon.position
            travel.duration = duration
            travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            rim.addSublayer(icon)
            icon.add(travel, forKey: "gather")
        }

        let pinch = CABasicAnimation(keyPath: "transform")
        pinch.fromValue = CATransform3DIdentity
        let vertical = orientation.isVertical
        pinch.toValue = CATransform3DMakeScale(vertical ? 0.55 : 0.14, vertical ? 0.14 : 0.55, 1)
        pinch.timingFunction = CAMediaTimingFunction(controlPoints: 0.48, 0.0, 0.34, 1)
        pinch.duration = duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
        pinch.beginTime = start
        fade.beginTime = start
        rim.add(pinch, forKey: "pinch")
        rim.add(fade, forKey: "fade")
        return rim
    }

    private func syncItemMotion(_ motion: ItemMotion) {
        guard CACurrentMediaTime() < motion.start + motion.duration else { return }

        func animate(_ layer: CALayer, _ key: String, _ path: String, from: Any, to: Any) {
            let animation = CABasicAnimation(keyPath: path)
            animation.fromValue = from
            animation.toValue = to
            animation.beginTime = motion.start
            animation.duration = motion.duration
            animation.timingFunction = motion.curve
            layer.add(animation, forKey: key)
        }

        func slide(_ layer: CALayer, key: String?, focus: Bool = false) {
            // AppKit reuses label layers by index. Never let an entrance
            // animation follow the label into a different window's slot.
            if let key, motion.entering.contains(key) {
                layer.removeAnimation(forKey: "close-slide")
                if focus {
                    layer.removeAnimation(forKey: "close-focus")
                    layer.removeAnimation(forKey: "close-width")
                }
                var origin = layer.position
                switch orientation {
                case .bottom: origin.y -= 5
                case .top: origin.y += 5
                case .left: origin.x -= 5
                case .right: origin.x += 5
                }
                animate(layer, "open-lift", "position", from: origin, to: layer.position)
                // Keep the original fade alive across focus-only rebuilds so
                // replacing position animations cannot finish the transaction early.
                if layer.animation(forKey: "open-fade")?.beginTime != motion.start {
                    animate(layer, "open-fade", "opacity", from: layer.opacity * 0.25, to: layer.opacity)
                }
                return
            }
            layer.removeAnimation(forKey: "open-lift")
            layer.removeAnimation(forKey: "open-fade")
            guard let key, let old = motion.frames[key], let frame = itemLayerPool[key]?.frame else {
                layer.removeAnimation(forKey: "close-slide")
                return
            }
            // Titles and icons use the leading edge. The focus tile spans the
            // whole slot, and the dot sits at its center even as tabs expand.
            let dx = focus && !orientation.isVertical ? old.midX - frame.midX : old.minX - frame.minX
            let dy = old.minY - frame.minY
            if abs(dx) + abs(dy) > 0.5 {
                animate(layer, "close-slide", "position",
                        from: CGPoint(x: layer.position.x + dx, y: layer.position.y + dy), to: layer.position)
            } else {
                layer.removeAnimation(forKey: "close-slide")
            }
            guard focus else { return }
            if !orientation.isVertical, frame.width > 0, abs(layer.bounds.width - frame.width) < 1,
               abs(old.width - frame.width) > 0.5 {
                animate(layer, "close-width", "transform.scale.x", from: old.width / frame.width, to: 1)
            } else {
                layer.removeAnimation(forKey: "close-width")
            }
            if key != motion.previousFocus {
                animate(layer, "close-focus", "opacity", from: 0, to: layer.opacity)
            } else {
                layer.removeAnimation(forKey: "close-focus")
            }
        }

        for (key, layer) in itemLayerPool where key.hasPrefix("window-") {
            slide(layer, key: key)
        }
        for (label, identity) in zip(nativeTextLabels, nativeTextLabelKeys) where !label.isHidden {
            if let layer = label.layer { slide(layer, key: windowKey(at: identity?.itemIndex)) }
        }
        for (decoration, layer) in zip(appliedDecorations, decorationContainerLayer.sublayers ?? [])
            where decoration.kind == .focus {
            slide(layer, key: windowKey(at: decoration.itemIndex), focus: true)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = indexForPoint(point) else { return }
        // Clear the old hover plate before the close callback synchronously
        // reflows the bar. Keep hover suppressed until the pointer actually
        // moves so the next item cannot flash or reopen a preview underneath it.
        if items.indices.contains(index), case .window = items[index] {
            middleClickHoverSuppressionPoint = point
        } else {
            middleClickHoverSuppressionPoint = nil
        }
        setHoveredIndex(nil)
        onItemClicked?(index, .middle)
    }

    override func otherMouseUp(with _: NSEvent) {
        // Middle-click is intentionally handled on button-down.
    }

    override func scrollWheel(with event: NSEvent) {
        // Keep this local to the bar: no global event taps or Input Monitoring required.
        let deltaY = event.scrollingDeltaY
        guard deltaY != 0 else { return }

        scrollAccumulator += deltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 12.0 : 1.0

        while abs(scrollAccumulator) >= threshold {
            // macOS: scroll up is positive deltaY. Map to "previous" by default.
            let direction = scrollAccumulator > 0 ? -1 : 1
            onScrollStep?(direction)
            scrollAccumulator -= threshold * (scrollAccumulator > 0 ? 1 : -1)
        }

        if event.phase == .ended || event.phase == .cancelled {
            scrollAccumulator = 0
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        lastCursorPosition = point

        // Convert to our render coordinate space (origin top-left).
        let nativePoint = NSPoint(x: point.x, y: bounds.height - point.y)
        onCursorMoved?(nativePoint)

        if let suppressionPoint = middleClickHoverSuppressionPoint {
            let dx = point.x - suppressionPoint.x
            let dy = point.y - suppressionPoint.y
            if (dx * dx) + (dy * dy) <= 1 {
                setHoveredIndex(nil)
                return
            }
            middleClickHoverSuppressionPoint = nil
        }

        let index = indexForPoint(point)

        setHoveredIndex(index)
    }

    override func mouseExited(with event: NSEvent) {
        clearBarHover()
    }

    func clearBarHover() {
        middleClickHoverSuppressionPoint = nil
        lastCursorPosition = nil
        onCursorMoved?(nil)
        setHoveredIndex(nil)
    }

    /// Re-evaluate hover state using the last known cursor position.
    /// Call after item rects change (window close, reorder, etc.) to clear stale hover.
    func invalidateHover() {
        guard middleClickHoverSuppressionPoint == nil else {
            setHoveredIndex(nil)
            return
        }
        guard let point = lastCursorPosition else {
            setHoveredIndex(nil)
            return
        }
        let newIndex = indexForPoint(point)
        setHoveredIndex(newIndex)
    }

    /// Screen-space rect for the given visual item index (matches what we draw, not hit rects).
    func screenRectForVisualItem(at index: Int) -> NSRect? {
        guard index >= 0, index < visualItemRects.count else { return nil }
        guard let window = self.window else { return nil }

        // visualItemRects are in native top-left coordinates. Convert to view coords.
        let rect = visualItemRects[index]
        let viewRect = NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        let windowRect = convert(viewRect, to: nil)
        return window.convertToScreen(windowRect)
    }

    // MARK: - Context Menu

    @objc private func openDesktopLayout(_ item: NSMenuItem) {
        onItemClicked?(item.tag, .left)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        tabPickerRequest?.cancel()
        hideHoverToolTip()
        let point = convert(event.locationInWindow, from: nil)
        guard let index = indexForPoint(point) else { return makeAppContextMenu() }

        let menu = NSMenu()

        guard index < items.count else { return makeAppContextMenu() }
        let item = items[index]

        if !Self.terminalWindowIds(item).isEmpty {
            let tabs = menu.addItem(withTitle: L10n.tr("Choose Terminal Tab…"), action: #selector(contextTerminalTabs(_:)), keyEquivalent: "")
            tabs.target = self
            tabs.representedObject = item
            menu.addItem(.separator())
        }

        switch item {
        case .customSpacer(let id, _, _):
            if userCustomItemIds.contains(id) {
                let edit = NSMenuItem(title: L10n.tr("Edit Spacer…"), action: #selector(contextEditCustomItem(_:)), keyEquivalent: "")
                edit.target = self
                edit.tag = index
                edit.representedObject = id
                menu.addItem(edit)

                let delete = NSMenuItem(title: L10n.tr("Delete Spacer"), action: #selector(contextDeleteCustomItem(_:)), keyEquivalent: "")
                delete.target = self
                delete.tag = index
                delete.representedObject = id
                menu.addItem(delete)
            } else {
                let info = NSMenuItem(title: L10n.tr("Provided by plugin"), action: nil, keyEquivalent: "")
                info.isEnabled = false
                menu.addItem(info)
            }
            appendAppContextItems(to: menu)
            return menu

        case .customText(let id, _, _):
            if id.hasPrefix("workspace.") {
                let open = menu.addItem(withTitle: "Choose Desktop Layout…", action: #selector(openDesktopLayout(_:)), keyEquivalent: "")
                open.target = self
                open.tag = index
            } else if userCustomItemIds.contains(id) {
                let edit = NSMenuItem(title: L10n.tr("Edit Label…"), action: #selector(contextEditCustomItem(_:)), keyEquivalent: "")
                edit.target = self
                edit.tag = index
                edit.representedObject = id
                menu.addItem(edit)

                let delete = NSMenuItem(title: L10n.tr("Delete Label"), action: #selector(contextDeleteCustomItem(_:)), keyEquivalent: "")
                delete.target = self
                delete.tag = index
                delete.representedObject = id
                menu.addItem(delete)
            } else {
                let info = NSMenuItem(title: L10n.tr("Provided by plugin"), action: nil, keyEquivalent: "")
                info.isEnabled = false
                menu.addItem(info)
            }
            appendAppContextItems(to: menu)
            return menu

        case .customLink(let id, _, _, _, _):
            let open = NSMenuItem(title: L10n.tr("Open Link"), action: #selector(contextOpenCustomItem(_:)), keyEquivalent: "")
            open.target = self
            open.tag = index
            open.representedObject = id
            menu.addItem(open)

            if userCustomItemIds.contains(id) {
                menu.addItem(.separator())

                let edit = NSMenuItem(title: L10n.tr("Edit Link…"), action: #selector(contextEditCustomItem(_:)), keyEquivalent: "")
                edit.target = self
                edit.tag = index
                edit.representedObject = id
                menu.addItem(edit)

                let delete = NSMenuItem(title: L10n.tr("Delete Link"), action: #selector(contextDeleteCustomItem(_:)), keyEquivalent: "")
                delete.target = self
                delete.tag = index
                delete.representedObject = id
                menu.addItem(delete)
            } else {
                menu.addItem(.separator())
                let info = NSMenuItem(title: L10n.tr("Provided by plugin"), action: nil, keyEquivalent: "")
                info.isEnabled = false
                menu.addItem(info)
            }
            appendAppContextItems(to: menu)
            return menu

        case .customFolder(let id, _, _, _, _):
            let open = NSMenuItem(title: L10n.tr("Open Folder"), action: #selector(contextOpenCustomItem(_:)), keyEquivalent: "")
            open.target = self
            open.tag = index
            open.representedObject = id
            menu.addItem(open)

            if userCustomItemIds.contains(id) {
                menu.addItem(.separator())

                let edit = NSMenuItem(title: L10n.tr("Edit Folder…"), action: #selector(contextEditCustomItem(_:)), keyEquivalent: "")
                edit.target = self
                edit.tag = index
                edit.representedObject = id
                menu.addItem(edit)

                let delete = NSMenuItem(title: L10n.tr("Delete Folder"), action: #selector(contextDeleteCustomItem(_:)), keyEquivalent: "")
                delete.target = self
                delete.tag = index
                delete.representedObject = id
                menu.addItem(delete)
            } else {
                menu.addItem(.separator())
                let info = NSMenuItem(title: L10n.tr("Provided by plugin"), action: nil, keyEquivalent: "")
                info.isEnabled = false
                menu.addItem(info)
            }
            appendAppContextItems(to: menu)
            return menu

        case .tabGroup(let groupId, _, _, _, _, _, _, _):
            let rename = NSMenuItem(title: L10n.tr("Rename Tab Group…"), action: #selector(contextRenameTabGroup(_:)), keyEquivalent: "")
            rename.target = self
            rename.tag = index
            rename.representedObject = groupId
            menu.addItem(rename)

            menu.addItem(makeColorMenu(
                title: L10n.tr("Color Tab Group"),
                index: index,
                setAction: #selector(contextSetTabGroupColor(_:)),
                resetTitle: L10n.tr("Clear Tab Group Color"),
                resetAction: #selector(contextSetTabGroupColor(_:))
            ))

            let delete = NSMenuItem(title: L10n.tr("Delete Tab Group"), action: #selector(contextDeleteTabGroup(_:)), keyEquivalent: "")
            delete.target = self
            delete.tag = index
            delete.representedObject = groupId
            menu.addItem(delete)

            appendAppContextItems(to: menu)
            return menu

        case .launcher:
            return makeAppContextMenu()

        case .windowOverflow:
            return makeAppContextMenu()

        case .pinnedApp(_, _, let pin):
            addPinItems(pin, index: index, to: menu)
            appendAppContextItems(to: menu)
            return menu

        case .pluginTile:
            return makeAppContextMenu()

        case .window(let id, _, _, _, _, _, _, _):
            let rename = NSMenuItem(title: L10n.tr("Rename Window…"), action: #selector(contextRenameWindow(_:)), keyEquivalent: "")
            rename.target = self
            rename.tag = index
            menu.addItem(rename)

            menu.addItem(makeColorMenu(
                title: L10n.tr("Color Window"),
                index: index,
                setAction: #selector(contextSetWindowColor(_:)),
                resetTitle: L10n.tr("Clear Window Color"),
                resetAction: #selector(contextResetWindowColor(_:))
            ))

            let resetTitle = NSMenuItem(title: L10n.tr("Reset Window Title"), action: #selector(contextResetWindowTitle(_:)), keyEquivalent: "")
            resetTitle.target = self
            resetTitle.tag = index
            menu.addItem(resetTitle)

            menu.addItem(.separator())

            let closeItem = NSMenuItem(title: L10n.tr("Close Window"), action: #selector(contextClose(_:)), keyEquivalent: "")
            closeItem.target = self
            closeItem.tag = index
            menu.addItem(closeItem)

            menu.addItem(.separator())

            // Pin/unpin
            if let pin = item.pin {
                addPinItems(pin, index: index, to: menu)
            } else if pinnedBundleIds.contains(item.bundleId) {
                let unpinItem = NSMenuItem(title: L10n.tr("Unpin from Taskbar"), action: #selector(contextUnpin(_:)), keyEquivalent: "")
                unpinItem.target = self
                unpinItem.tag = index
                menu.addItem(unpinItem)
            } else {
                let pinItem = NSMenuItem(title: L10n.tr("Pin to Taskbar"), action: #selector(contextPin(_:)), keyEquivalent: "")
                pinItem.target = self
                pinItem.tag = index
                menu.addItem(pinItem)
            }

            let hideItem = NSMenuItem(title: L10n.tr("Hide from Taskbar"), action: #selector(contextBlacklist(_:)), keyEquivalent: "")
            hideItem.target = self
            hideItem.tag = index
            menu.addItem(hideItem)

            if windowTabGroupsEnabled {
                menu.addItem(.separator())

                let createGroup = NSMenuItem(title: L10n.tr("Create Tab Group…"), action: #selector(contextCreateTabGroup(_:)), keyEquivalent: "")
                createGroup.target = self
                createGroup.tag = index
                menu.addItem(createGroup)

                if let existingGroupId = windowIdToTabGroupId[id.raw] {
                    let remove = NSMenuItem(title: L10n.tr("Remove from Tab Group"), action: #selector(contextRemoveFromTabGroup(_:)), keyEquivalent: "")
                    remove.target = self
                    remove.tag = index
                    remove.representedObject = existingGroupId
                    menu.addItem(remove)
                }

                if !tabGroups.isEmpty {
                    let addItem = NSMenuItem(title: L10n.tr("Add to Tab Group"), action: nil, keyEquivalent: "")
                    let addSub = NSMenu()
                    for group in tabGroups {
                        let titlePrefix = (group.emoji?.isEmpty == false) ? "\(group.emoji!) " : ""
                        let gItem = NSMenuItem(title: "\(titlePrefix)\(group.name)", action: #selector(contextAddToTabGroup(_:)), keyEquivalent: "")
                        gItem.target = self
                        gItem.tag = index
                        gItem.representedObject = group.id
                        addSub.addItem(gItem)
                    }
                    addItem.submenu = addSub
                    menu.addItem(addItem)
                }
            }

            appendAppContextItems(to: menu)
            return menu

        default:
            // For pinned apps and app-group items, keep the existing menu actions for now.
            break
        }

        // Check if bundle is pinned in the current Space.
        if let pin = item.pin {
            addPinItems(pin, index: index, to: menu)
        } else if pinnedBundleIds.contains(item.bundleId) {
            let unpinItem = NSMenuItem(title: L10n.tr("Unpin from Taskbar"), action: #selector(contextUnpin(_:)), keyEquivalent: "")
            unpinItem.target = self
            unpinItem.tag = index
            menu.addItem(unpinItem)
        } else {
            let pinItem = NSMenuItem(title: L10n.tr("Pin to Taskbar"), action: #selector(contextPin(_:)), keyEquivalent: "")
            pinItem.target = self
            pinItem.tag = index
            menu.addItem(pinItem)
        }

        let hideItem = NSMenuItem(title: L10n.tr("Hide from Taskbar"), action: #selector(contextBlacklist(_:)), keyEquivalent: "")
        hideItem.target = self
        hideItem.tag = index
        menu.addItem(hideItem)

        appendAppContextItems(to: menu)
        return menu
    }

    private func addPinItems(_ pin: PinState, index: Int, to menu: NSMenu) {
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let entry = NSMenuItem(title: L10n.tr(title), action: action, keyEquivalent: "")
            entry.target = self
            entry.tag = index
            entry.state = checked ? .on : .off
            menu.addItem(entry)
        }
        if pinLabelsAvailable { add("Show Label", #selector(contextTogglePinLabel(_:)), checked: pin.showsLabel) }
        if hasSeveralBars || pin.isOnAllDisplays {
            add("Show on All Displays", #selector(contextTogglePinDisplays(_:)), checked: pin.isOnAllDisplays)
        }
        add("Unpin from Taskbar", #selector(contextUnpin(_:)))
    }

    static func terminalWindowIds(_ item: TaskbarItem) -> [WindowId] {
        guard ["com.mitchellh.ghostty", "com.apple.Terminal"].contains(item.bundleId) else { return [] }
        switch item {
        case .window(let id, _, _, _, _, _, _, _): return [id]
        case .appGroup(_, _, _, let windows, _, _, _, _): return windows
        default: return []
        }
    }

    @objc private func contextTerminalTabs(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? TaskbarItem else { return }
        showTerminalTabs(for: item)
    }

    private func showTerminalTabs(for item: TaskbarItem) {
        tabPickerRequest?.cancel()
        let windowIds = Self.terminalWindowIds(item)
        let bundle = item.bundleId
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let point = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        tabPickerRequest = Task { [weak self] in
            let groups = await Task.detached(priority: .userInitiated) {
                windowIds.map { AccessibilityService.terminalTabs(windowId: $0.raw, bundle: bundle) }
            }.value
            guard !Task.isCancelled, let self, self.window?.isVisible == true,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmostPID,
                  self.items.contains(where: { Self.terminalWindowIds($0) == windowIds && $0.bundleId == bundle }) else { return }
            let menu = NSMenu()
            for tabs in groups where !tabs.isEmpty {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                for (index, tab) in tabs.enumerated() {
                    let title = tab.title.isEmpty ? L10n.tr("Tab %d", index + 1) : tab.title
                    let row = menu.addItem(withTitle: title, action: #selector(chooseTerminalTab(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = tab
                    row.state = tab.selected ? .on : .off
                }
            }
            if menu.items.isEmpty {
                menu.addItem(withTitle: AXIsProcessTrusted() ? L10n.tr("No accessible tabs in this window")
                             : L10n.tr("Allow Accessibility to choose tabs"), action: nil, keyEquivalent: "")
            }
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    @objc private func chooseTerminalTab(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? AccessibilityService.TerminalTab else { return }
        Task {
            let success = await Task.detached(priority: .userInitiated) { AccessibilityService.selectTerminalTab(tab) }.value
            if !success { NSSound.beep() }
        }
    }

    private func makeColorMenu(
        title: String,
        index: Int,
        setAction: Selector,
        resetTitle: String,
        resetAction: Selector
    ) -> NSMenuItem {
        let colorItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for entry in PresentationColorPalette.entries {
            let item = NSMenuItem(title: L10n.tr(entry.name), action: setAction, keyEquivalent: "")
            item.target = self
            item.tag = index
            item.representedObject = entry.hex
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let clear = NSMenuItem(title: resetTitle, action: resetAction, keyEquivalent: "")
        clear.target = self
        clear.tag = index
        submenu.addItem(clear)
        colorItem.submenu = submenu
        return colorItem
    }

    private func makeAppContextMenu() -> NSMenu {
        let menu = NSMenu()
        appendAppContextItems(to: menu, includeSeparator: false)
        return menu
    }

    private func appendAppContextItems(to menu: NSMenu, includeSeparator: Bool = true) {
        if includeSeparator, !menu.items.isEmpty {
            menu.addItem(.separator())
        }

        let preferences = NSMenuItem(title: L10n.tr("Preferences…"), action: #selector(contextOpenPreferences(_:)), keyEquivalent: ",")
        preferences.target = self
        preferences.keyEquivalentModifierMask = .command
        menu.addItem(preferences)

        let reload = NSMenuItem(title: L10n.tr("Reload config.json"), action: #selector(contextReloadConfig(_:)), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: L10n.tr("Quit LiquidBar"), action: #selector(contextQuit(_:)), keyEquivalent: "q")
        quit.target = self
        quit.keyEquivalentModifierMask = .command
        menu.addItem(quit)
    }

    @objc private func contextOpenPreferences(_ sender: NSMenuItem) {
        onAppContextAction?(.openPreferences)
    }

    @objc private func contextReloadConfig(_ sender: NSMenuItem) {
        onAppContextAction?(.reloadConfig)
    }

    @objc private func contextQuit(_ sender: NSMenuItem) {
        onAppContextAction?(.quit)
    }

    @objc private func contextClose(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .close, nil)
    }

    @objc private func contextPin(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .pin, nil)
    }

    @objc private func contextUnpin(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .unpin, nil)
    }

    @objc private func contextTogglePinLabel(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .togglePinLabel, nil)
    }

    @objc private func contextTogglePinDisplays(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .togglePinOnAllDisplays, nil)
    }

    @objc private func contextBlacklist(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .blacklist, nil)
    }

    @objc private func contextRenameWindow(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .renameWindow, nil)
    }

    @objc private func contextSetWindowColor(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .setWindowColor, sender.representedObject as? String)
    }

    @objc private func contextResetWindowTitle(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .resetWindowTitle, nil)
    }

    @objc private func contextResetWindowColor(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .resetWindowColor, nil)
    }

    @objc private func contextCreateTabGroup(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .createTabGroup, nil)
    }

    @objc private func contextAddToTabGroup(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .addToTabGroup, sender.representedObject as? String)
    }

    @objc private func contextRemoveFromTabGroup(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .removeFromTabGroup, sender.representedObject as? String)
    }

    @objc private func contextRenameTabGroup(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .renameTabGroup, sender.representedObject as? String)
    }

    @objc private func contextDeleteTabGroup(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .deleteTabGroup, sender.representedObject as? String)
    }

    @objc private func contextSetTabGroupColor(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .setTabGroupColor, sender.representedObject as? String)
    }

    @objc private func contextOpenCustomItem(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .openCustomItem, sender.representedObject as? String)
    }

    @objc private func contextEditCustomItem(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .editCustomItem, sender.representedObject as? String)
    }

    @objc private func contextDeleteCustomItem(_ sender: NSMenuItem) {
        onContextAction?(sender.tag, .deleteCustomItem, sender.representedObject as? String)
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .list
    }

    override func accessibilityLabel() -> String? {
        "Taskbar"
    }

    /// Item elements, kept alive and reused per identifier. Elements created per query and
    /// released right away cannot be read by assistive apps (role and frame come back empty).
    private var accessibilityItemElements: [String: NSAccessibilityElement] = [:]

    override func accessibilityChildren() -> [Any]? {
        var live: [String: NSAccessibilityElement] = [:]
        let children: [NSAccessibilityElement] = items.enumerated().map { (i, item) in
            let key = accessibilityIdentifierForItem(item, index: i)
            let element = live[key] ?? accessibilityItemElements[key] ?? NSAccessibilityElement()
            live[key] = element
            element.setAccessibilityRole(.button)
            let accessibilityLabel: String = {
                guard case .customText(let id, _, _) = item,
                      let toolTip = systemIndicatorToolTipTextByMetricId[id] else {
                    return item.displayTitle(iconsOnly: false)
                }
                return toolTip
            }()
            element.setAccessibilityLabel(accessibilityLabel)
            element.setAccessibilityParent(self)
            element.setAccessibilityIdentifier(accessibilityIdentifierForItem(item, index: i))

            if i < itemRects.count {
                let rect = itemRects[i].rect
                // Convert to screen coordinates
                if let window = self.window {
                    let viewRect = NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
                    let windowRect = convert(viewRect, to: nil)
                    let screenRect = window.convertToScreen(windowRect)
                    element.setAccessibilityFrame(screenRect)
                }
            }

            return element
        }
        accessibilityItemElements = live
        return children
    }

    override func accessibilityChildrenInNavigationOrder() -> [any NSAccessibilityElementProtocol]? {
        let children = accessibilityChildren() ?? []
        return children.compactMap { $0 as? any NSAccessibilityElementProtocol }
    }

    private func accessibilityIdentifierForItem(_ item: TaskbarItem, index: Int) -> String {
        switch item {
        case .window(let id, _, _, _, _, _, _, _):
            return "liquidbar.item.window.\(id.raw)"
        case .appGroup(let bundleId, _, _, _, _, _, _, _):
            return "liquidbar.item.group.\(bundleId)"
        case .windowOverflow:
            return "liquidbar.item.window-overflow"
        case .pinnedApp(let bundleId, _, _):
            return "liquidbar.item.pinned.\(bundleId)"
        case .launcher:
            return "liquidbar.item.launcher"
        case .pluginTile(let id, _, _, _, _, _):
            return "liquidbar.item.plugin.\(id)"
        case .tabGroup(let id, _, _, _, _, _, _, _):
            return "liquidbar.item.tabgroup.\(id)"
        case .customSpacer(let id, _, _):
            return "liquidbar.item.custom.spacer.\(id)"
        case .customText(let id, _, _):
            return "liquidbar.item.custom.text.\(id)"
        case .customLink(let id, _, _, _, _):
            return "liquidbar.item.custom.link.\(id)"
        case .customFolder(let id, _, _, _, _):
            return "liquidbar.item.custom.folder.\(id)"
        }
    }

    #if DEBUG
    var debugSystemIndicatorToolTipTexts: [String: String] {
        systemIndicatorToolTipTextByMetricId
    }

    var debugSystemIndicatorToolTipRegistrationCount: Int {
        itemToolTipKeyByIndex.values.filter { systemIndicatorToolTipKeys.contains($0) }.count
    }

    var debugItemToolTipTexts: [String: String] {
        itemToolTipTextByKey
    }

    var debugItemToolTipRegistrationCount: Int {
        itemToolTipKeyByIndex.count
    }

    var debugPendingToolTipIndex: Int? {
        pendingToolTipIndex
    }

    var debugNativeTextAlignments: [NSTextAlignment] {
        nativeTextLabels.filter { !$0.isHidden }.map(\.alignment)
    }

    var debugNativeTextLineBreakModes: [NSLineBreakMode] {
        nativeTextLabels.filter { !$0.isHidden }.map(\.lineBreakMode)
    }

    var debugNativeTextUsesCompactHorizontalMetrics: [Bool] {
        nativeTextLabels
            .filter { !$0.isHidden }
            .map { ($0.cell as? TaskbarTextFieldCell)?.usesCompactHorizontalMetrics ?? false }
    }

    /// UI-test hook: force hover state deterministically (without mouse motion).
    func setTestHoverIndex(_ index: Int?) {
        setHoveredIndex(index)
    }
    #endif
}

private extension CALayer {
    func boundsForTopLeftRect(_ childRect: NSRect, in parentRect: NSRect) -> NSRect {
        guard !childRect.isEmpty else { return .zero }
        return NSRect(
            x: childRect.minX - parentRect.minX,
            y: parentRect.maxY - childRect.maxY,
            width: childRect.width,
            height: childRect.height
        )
    }
}
