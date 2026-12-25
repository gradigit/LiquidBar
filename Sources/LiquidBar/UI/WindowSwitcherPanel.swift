import AppKit
import QuartzCore

@MainActor
final class WindowSwitcherPanel: NSPanel {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    private static let shelfSize = CGSize(width: 170, height: 156)
    private static let shelfSpacing: CGFloat = 10

    struct Entry: Sendable {
        var windowId: UInt32
        var title: String
        var appName: String
        var icon: NSImage?
        var thumbnail: NSImage?
        var aspectRatio: CGFloat
        var isDimmed: Bool

        init(
            windowId: UInt32,
            title: String,
            appName: String,
            icon: NSImage?,
            thumbnail: NSImage?,
            aspectRatio: CGFloat = Self.fallbackAspectRatio,
            isDimmed: Bool
        ) {
            self.windowId = windowId
            self.title = title
            self.appName = appName
            self.icon = icon
            self.thumbnail = thumbnail
            self.aspectRatio = Self.normalizedAspectRatio(aspectRatio)
            self.isDimmed = isDimmed
        }

        fileprivate static let fallbackAspectRatio: CGFloat = 16.0 / 9.0

        fileprivate static func normalizedAspectRatio(_ aspectRatio: CGFloat) -> CGFloat {
            guard aspectRatio.isFinite, aspectRatio > 0 else { return fallbackAspectRatio }
            return min(2.35, max(0.34, aspectRatio))
        }
    }

    // The original horizontal carousel reserves enough headroom for the
    // selected card to grow without reflowing its neighbors.
    private enum Carousel {
        static let thumbnailHeight: CGFloat = 260
        static let inset: CGFloat = 14
        static let cardHeight: CGFloat = 344
        static let documentHeight: CGFloat = 420
        static let padding: CGFloat = 26
        static let spacing: CGFloat = 24
        static let zoom: CGFloat = 1.07

        static func width(_ aspect: CGFloat) -> CGFloat {
            min(560, max(82, thumbnailHeight * Entry.normalizedAspectRatio(aspect))) + 2 * inset
        }
    }

    private final class EntryView: NSView {
        let windowId: UInt32
        private let grid: Bool
        private let carouselGlass: NSGlassEffectView?
        private let iconView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")
        private let subtitleLabel = NSTextField(labelWithString: "")
        private let thumbnailView = NSImageView()
        private let hoverLayer = CALayer()
        private let selectionLayer = CALayer()
        private var trackingArea: NSTrackingArea?
        private var aspectRatio = Entry.fallbackAspectRatio
        private var selected = false
        private var hovered = false
        var onClick: ((UInt32) -> Void)?

        init(windowId: UInt32, style: SwitcherLayoutStyle) {
            self.windowId = windowId
            grid = style == .overviewGrid
            let carousel = style == .heroCarousel
            carouselGlass = carousel ? NSGlassEffectView() : nil
            super.init(frame: .zero)

            wantsLayer = true
            let root: NSView
            if let glass = carouselGlass {
                layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                root = NSView()
                root.wantsLayer = true
                glass.style = .regular
                glass.contentView = root
                glass.translatesAutoresizingMaskIntoConstraints = false
                addSubview(glass)
                NSLayoutConstraint.activate([
                    glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                    glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                    glass.topAnchor.constraint(equalTo: topAnchor),
                    glass.bottomAnchor.constraint(equalTo: bottomAnchor),
                ])
            } else {
                root = self
            }
            if grid {
                selectionLayer.cornerRadius = SwitcherGrid.glassRadius
                selectionLayer.cornerCurve = .continuous
            } else {
                layer?.shadowColor = NSColor.black.cgColor
                layer?.shadowOffset = CGSize(width: 0, height: -8)
                layer?.cornerRadius = 12
                hoverLayer.cornerRadius = 12
                hoverLayer.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
                hoverLayer.opacity = 0
                root.layer?.addSublayer(hoverLayer)
                selectionLayer.cornerRadius = 12
                selectionLayer.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            }
            selectionLayer.opacity = 0
            root.layer?.addSublayer(selectionLayer)

            thumbnailView.translatesAutoresizingMaskIntoConstraints = grid
            thumbnailView.imageAlignment = .alignCenter
            thumbnailView.imageScaling = .scaleProportionallyUpOrDown
            thumbnailView.wantsLayer = true
            thumbnailView.layer?.cornerRadius = grid ? SwitcherGrid.previewRadius : 8
            thumbnailView.layer?.masksToBounds = true
            if !grid { thumbnailView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor }
            root.addSubview(thumbnailView)

            iconView.translatesAutoresizingMaskIntoConstraints = grid
            iconView.imageAlignment = .alignCenter
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.wantsLayer = true
            iconView.layer?.cornerRadius = 6
            iconView.layer?.masksToBounds = true
            root.addSubview(iconView)

            titleLabel.translatesAutoresizingMaskIntoConstraints = grid
            titleLabel.font = .systemFont(ofSize: carousel ? 15 : 13, weight: .semibold)
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.maximumNumberOfLines = 1
            if grid { titleLabel.usesSingleLineMode = true }
            titleLabel.isBezeled = false
            titleLabel.drawsBackground = false
            titleLabel.isEditable = false
            titleLabel.isSelectable = false
            titleLabel.textColor = carousel ? .white : .labelColor
            root.addSubview(titleLabel)

            // Grid images and one-line captions are fitted manually in layout().
            // Both horizontal layouts use a two-line footer.
            guard !grid else { return }
            subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
            subtitleLabel.font = .systemFont(ofSize: carousel ? 12 : 11, weight: .regular)
            subtitleLabel.lineBreakMode = .byTruncatingTail
            subtitleLabel.maximumNumberOfLines = 1
            subtitleLabel.isBezeled = false
            subtitleLabel.drawsBackground = false
            subtitleLabel.isEditable = false
            subtitleLabel.isSelectable = false
            subtitleLabel.textColor = .secondaryLabelColor
            root.addSubview(subtitleLabel)

            if carousel {
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.58)
                shadow.shadowBlurRadius = 4
                shadow.shadowOffset = CGSize(width: 0, height: -1)
                titleLabel.shadow = shadow
                subtitleLabel.shadow = shadow
                subtitleLabel.textColor = NSColor.white.withAlphaComponent(0.78)
            }
            let inset: CGFloat = carousel ? Carousel.inset : 10
            let iconSize: CGFloat = carousel ? 28 : 20
            let gap: CGFloat = carousel ? 10 : 8
            let footer: CGFloat = carousel ? Carousel.cardHeight - Carousel.thumbnailHeight : 64
            NSLayoutConstraint.activate([
                thumbnailView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
                thumbnailView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
                thumbnailView.topAnchor.constraint(equalTo: root.topAnchor, constant: inset),
                thumbnailView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: inset - footer),
                iconView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset + 2),
                iconView.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: gap),
                iconView.widthAnchor.constraint(equalToConstant: iconSize),
                iconView.heightAnchor.constraint(equalToConstant: iconSize),
                titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
                titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -(inset + 2)),
                titleLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: gap),

                subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
                subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
                subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) not implemented")
        }

        override func layout() {
            super.layout()
            guard grid else {
                hoverLayer.frame = bounds
                selectionLayer.frame = bounds
                return
            }

            // The ring frames the whole glass card, so narrow windows and icon
            // fallbacks are marked as clearly as wide previews.
            if selectionLayer.frame != bounds {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                selectionLayer.frame = bounds
                CATransaction.commit()
            }

            // Fit the actual image, including narrow windows and icon fallbacks.
            let size = thumbnailView.image?.size ?? .zero
            let ratio = size.width > 0 && size.height > 0 ? size.width / size.height : aspectRatio
            let iconOnly = needsThumbnail || thumbnailView.image === iconView.image
            let maxHeight = max(1, bounds.height - SwitcherGrid.footer)
            let maxWidth = max(1, bounds.width - 2 * SwitcherGrid.previewInset)
            let height = min(maxHeight, maxWidth / ratio, iconOnly ? 96 : maxHeight)
            let width = height * ratio
            let previewBottom = SwitcherGrid.footer - SwitcherGrid.previewInset
            let imageFrame = CGRect(x: round((bounds.width - width) / 2),
                                    y: previewBottom + round((maxHeight - height) / 2),
                                    width: round(width), height: round(height))
            if thumbnailView.frame != imageFrame { thumbnailView.frame = imageFrame }

            let iconWidth: CGFloat = iconView.image == nil ? 0 : 20
            let spacing: CGFloat = iconWidth == 0 ? 0 : 6
            // Leave room for the text cell's leading and trailing padding.
            let titleWidth = min(ceil(titleLabel.intrinsicContentSize.width) + 8, max(0, maxWidth - iconWidth - spacing))
            let x = round((bounds.width - titleWidth - spacing - iconWidth) / 2)
            let y = previewBottom - 30
            iconView.frame = CGRect(x: x, y: y, width: iconWidth, height: 20)
            titleLabel.frame = CGRect(x: x + iconWidth + spacing, y: y + 1, width: titleWidth, height: 18)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // inVisibleRect tracks resizing and scrolling automatically.
            guard trackingArea == nil else { return }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            trackingArea = area
            addTrackingArea(area)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseEntered(with event: NSEvent) {
            setHovered(true, animated: true)
        }

        override func mouseExited(with event: NSEvent) {
            setHovered(false, animated: true)
        }

        override func mouseDown(with event: NSEvent) {
            onClick?(windowId)
        }

        func update(entry: Entry, selected: Bool) {
            if iconView.image !== entry.icon {
                iconView.image = entry.icon
                if grid { needsLayout = true }
            }
            updateThumbnail(entry.thumbnail)
            if needsThumbnail && grid { thumbnailView.image = entry.icon }
            if titleLabel.stringValue != entry.title {
                titleLabel.stringValue = entry.title
                if grid { needsLayout = true }
            }
            if grid {
                if aspectRatio != entry.aspectRatio {
                    aspectRatio = entry.aspectRatio
                    needsLayout = true
                }
            } else if subtitleLabel.stringValue != entry.appName {
                subtitleLabel.stringValue = entry.appName
            }
            let alpha: CGFloat = entry.isDimmed ? 0.58 : 1.0
            if grid {
                // Dim the content, not the ring: a minimized window is still
                // clearly marked when selected.
                for view in [thumbnailView, iconView, titleLabel] where view.alphaValue != alpha {
                    view.alphaValue = alpha
                }
            } else if alphaValue != alpha {
                alphaValue = alpha
            }
            if !grid || self.selected != selected {
                self.selected = selected
                updateChrome(animated: false)
            }
        }

        func updateThumbnail(_ image: NSImage?) {
            guard let image else { return }
            needsThumbnail = false
            guard thumbnailView.image !== image else { return }
            thumbnailView.image = image
            if grid { needsLayout = true }
        }

        func clearRetainedImages() {
            needsThumbnail = true
            thumbnailView.image = nil
            iconView.image = nil
        }

        func setSelected(_ selected: Bool) {
            self.selected = selected
            updateChrome(animated: true)
        }

        private func setHovered(_ hovered: Bool, animated: Bool) {
            self.hovered = hovered
            updateChrome(animated: animated)
        }

        private func updateChrome(animated: Bool) {
            if grid {
                // Selection must track the key press: no implicit fade.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                selectionLayer.borderColor = NSColor.controlAccentColor.cgColor
                selectionLayer.borderWidth = selected ? SwitcherGrid.selectionRing : 0
                selectionLayer.opacity = selected ? 1 : 0
                CATransaction.commit()
                titleLabel.textColor = hovered && !selected ? .controlAccentColor : .labelColor
                return
            }
            let borderAlpha: CGFloat
            if let glass = carouselGlass {
                let radius: CGFloat = selected ? 26 : 24
                glass.cornerRadius = radius
                layer?.cornerRadius = radius
                hoverLayer.cornerRadius = radius
                selectionLayer.cornerRadius = radius
                thumbnailView.layer?.cornerRadius = selected ? 18 : 16
                let alpha: CGFloat = selected ? (hovered ? 0.12 : 0.075) : (hovered ? 0.052 : 0.018)
                glass.tintColor = NSColor.white.withAlphaComponent(alpha)
                borderAlpha = selected ? (hovered ? 0.78 : 0.66) : (hovered ? 0.48 : 0.22)
                let scale: CGFloat = selected ? Carousel.zoom : 1
                if let layer, layer.transform.m11 != scale {
                    let transform = CATransform3DMakeScale(scale, scale, 1)
                    if animated && !SystemAccessibilityPreferences.reduceMotion {
                        let anim = CABasicAnimation(keyPath: "transform")
                        anim.fromValue = layer.presentation()?.transform ?? layer.transform
                        anim.toValue = transform
                        anim.duration = 0.15
                        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        layer.add(anim, forKey: "liquidbar.switcher.cardScale")
                    }
                    layer.transform = transform
                    layer.zPosition = selected ? 10 : 0
                }
            } else {
                let tintAlpha: CGFloat = selected ? 0.24 : hovered ? 0.13 : 0.045
                layer?.backgroundColor = NSColor.white.withAlphaComponent(tintAlpha).cgColor
                borderAlpha = selected ? 0.78 : hovered ? 0.32 : 0.11
            }
            let borderWidth: CGFloat = selected ? 1.35 : hovered ? 0.95 : 0.6
            let selectionOpacity: Float = selected ? 1 : 0
            let hoverOpacity: Float = hovered ? (selected ? 0.10 : 0.20) : 0
            if animated && !SystemAccessibilityPreferences.reduceMotion {
                animateOpacity(layer: selectionLayer, to: selectionOpacity)
                animateOpacity(layer: hoverLayer, to: hoverOpacity)
            }
            layer?.borderColor = NSColor.white.withAlphaComponent(borderAlpha).cgColor
            layer?.borderWidth = borderWidth
            layer?.shadowOpacity = selected ? 0.24 : (hovered ? 0.16 : 0.08)
            layer?.shadowRadius = selected ? 24 : (hovered ? 20 : 14)
            selectionLayer.opacity = selectionOpacity
            hoverLayer.opacity = hoverOpacity
        }

        private func animateOpacity(layer: CALayer, to targetOpacity: Float) {
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = layer.presentation()?.opacity ?? layer.opacity
            anim.toValue = targetOpacity
            anim.duration = 0.14
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "opacity")
        }

        #if DEBUG
        func debugSetHovered(_ hovered: Bool) {
            setHovered(hovered, animated: false)
        }

        func debugVisualState() -> (borderWidth: CGFloat, selectionOpacity: Float, hoverOpacity: Float) {
            return (
                grid ? selectionLayer.borderWidth : (layer?.borderWidth ?? 0),
                selectionLayer.opacity,
                hoverLayer.opacity
            )
        }

        func debugGridStyle() -> (image: CGRect, outline: CGRect, hasFill: Bool, singleLine: Bool) {
            let filled = [layer, thumbnailView.layer, selectionLayer].contains {
                ($0?.backgroundColor?.alpha ?? 0) > 0
            }
            return (thumbnailView.frame, selectionLayer.frame, filled,
                    subtitleLabel.superview == nil && titleLabel.maximumNumberOfLines == 1)
        }

        func debugThumbnailImage() -> NSImage? {
            thumbnailView.image
        }

        func debugLabelsDrawBackground() -> Bool {
            titleLabel.drawsBackground || subtitleLabel.drawsBackground || titleLabel.isBezeled || subtitleLabel.isBezeled
        }

        #endif

        private(set) var needsThumbnail = true
    }

    private let glassStyle: GlassStyle
    let layoutStyle: SwitcherLayoutStyle
    private var panelInset: CGFloat {
        switch layoutStyle {
        case .overviewGrid: SwitcherGrid.inset
        case .heroCarousel: 16
        case .compactShelf: 12
        }
    }
    private var grid: SwitcherGrid?
    var onGridScroll: (() -> Void)?
    private var animationProfile: AnimationProfile = .balancedSpring
    private let effectContainer: NSView
    private let effectContentView = NSView()
    private let scrollView = NSScrollView()
    private let scrollIndicator = NSView()
    private let glowHost = NSView()
    private let glowLayer = CALayer()
    private let documentView = Document()
    private var usesSharedGlassBackground = false
    private let pillContainer = NSGlassEffectContainerView()
    private let pillContent = Document()
    private var pillViews: [NSView] = []
    private var visiblePillIndices: Range<Int>?
    private var entryViews: [UInt32: EntryView] = [:]
    private var orderedWindowIds: [UInt32] = []
    private var selectedIndex: Int = 0
    private var visibilityToken: UInt64 = 0
    private var scrollDisplayLink: CADisplayLink?
    private var scrollAnimation: ScrollAnimationState?
    private var pendingSpringScrollTarget: NSPoint?
    private var springScrollDispatchScheduled = false
    var onEntryClick: ((UInt32) -> Void)?

    private struct ScrollAnimationState {
        var kind: String
        var targetOrigin: NSPoint
        var currentX: CGFloat
        var velocityX: CGFloat
        var startedAt: CFTimeInterval
        var lastTimestamp: CFTimeInterval
        var lastFrameTimestamp: CFTimeInterval?
        var frameIntervalsMs: [Double]
        var retargetCount: Int
        var distancePoints: CGFloat
        var drivesScroll: Bool
        var deadline: CFTimeInterval?
    }

    init(theme: Theme, glassStyle: GlassStyle, layoutStyle: SwitcherLayoutStyle = .overviewGrid) {
        self.glassStyle = glassStyle
        self.layoutStyle = layoutStyle
        self.effectContainer = NSView()
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setFrame(NSRect(x: 0, y: 0, width: 880, height: 180), display: false)

        isOpaque = false
        backgroundColor = layoutStyle == .overviewGrid ? .clear : NSColor.white.withAlphaComponent(0.001)
        hasShadow = layoutStyle == .compactShelf
        isMovable = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        switch theme {
        case .system:
            appearance = nil
        case .light:
            appearance = NSAppearance(named: .aqua)
        case .dark:
            appearance = NSAppearance(named: .darkAqua)
        }

        setupUI()
    }

    static func aspectRatio(for bounds: WindowBounds) -> CGFloat {
        guard bounds.width > 1, bounds.height > 1 else { return Entry.fallbackAspectRatio }
        return Entry.normalizedAspectRatio(CGFloat(bounds.width / bounds.height))
    }

    static func thumbnailTargetSize(
        layoutStyle: SwitcherLayoutStyle,
        selected: Bool,
        aspectRatio: CGFloat = Entry.fallbackAspectRatio
    ) -> CGSize {
        if layoutStyle == .compactShelf { return CGSize(width: 150, height: 92) }
        if layoutStyle == .heroCarousel {
            let scale = selected ? Carousel.zoom : 1
            return CGSize(width: Carousel.width(aspectRatio) * scale - 2 * Carousel.inset,
                          height: Carousel.thumbnailHeight * scale)
        }
        // Keep prewarm and first-frame cache lookups independent of the display.
        let height: CGFloat = selected ? 278 : 260
        return CGSize(width: min(560, height * Entry.normalizedAspectRatio(aspectRatio)), height: height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    func setAnimationProfile(_ profile: AnimationProfile) {
        animationProfile = profile
    }

    func update(entries: [Entry], selectedIndex: Int, ensureSelectedVisible: Bool = true,
                visibleFrame: CGRect? = nil) {
        self.selectedIndex = min(max(selectedIndex, 0), max(entries.count - 1, 0))
        if !orderedWindowIds.elementsEqual(entries, by: { $0 == $1.windowId }) {
            orderedWindowIds = entries.map(\.windowId)
            let live = Set(orderedWindowIds)
            for (id, view) in entryViews where !live.contains(id) {
                view.removeFromSuperview()
                entryViews.removeValue(forKey: id)
            }
        }

        if layoutStyle == .overviewGrid {
            let area = visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
            // Window bounds are known before capture. Never reflow when the
            // thumbnail arrives or the keyboard selection changes.
            if grid?.visibleFrame != area || grid?.aspects.elementsEqual(entries, by: { $0 == $1.aspectRatio }) != true {
                let layout = SwitcherGrid(visibleFrame: area, aspects: entries.map(\.aspectRatio))
                grid = layout
                visiblePillIndices = nil
                if frame != layout.panel { setFrame(layout.panel, display: false) }
                documentView.setFrameSize(layout.documentSize)
            }
        } else if layoutStyle == .heroCarousel {
            let width = entries.reduce(2 * Carousel.padding) { $0 + Carousel.width($1.aspectRatio) }
                + CGFloat(max(0, entries.count - 1)) * Carousel.spacing
            documentView.setFrameSize(CGSize(width: width, height: Carousel.documentHeight))
        } else {
            let width = CGFloat(entries.count) * (Self.shelfSize.width + Self.shelfSpacing) - Self.shelfSpacing
            documentView.setFrameSize(CGSize(width: max(0, width), height: Self.shelfSize.height))
        }

        var carouselX = Carousel.padding
        for (index, entry) in entries.enumerated() {
            let view = entryViews[entry.windowId] ?? EntryView(windowId: entry.windowId, style: layoutStyle)
            let card: CGRect
            if let grid {
                card = grid.frames[index]
            } else if layoutStyle == .heroCarousel {
                card = CGRect(x: carouselX, y: (Carousel.documentHeight - Carousel.cardHeight) / 2,
                              width: Carousel.width(entry.aspectRatio), height: Carousel.cardHeight)
                carouselX = card.maxX + Carousel.spacing
            } else {
                let x = CGFloat(index) * (Self.shelfSize.width + Self.shelfSpacing)
                card = CGRect(origin: CGPoint(x: x, y: 0), size: Self.shelfSize)
            }
            if view.frame != card { view.frame = card }
            if view.superview == nil {
                view.onClick = { [weak self] id in self?.onEntryClick?(id) }
                entryViews[entry.windowId] = view
                documentView.addSubview(view)
            }
            view.update(entry: entry, selected: index == self.selectedIndex)
        }
        effectContainer.setAccessibilityLabel("Window Switcher \(self.selectedIndex + 1) of \(max(entries.count, 1))")
        if ensureSelectedVisible {
            ensureSelectedEntryVisible(index: self.selectedIndex, animated: false)
        }
        if entries.isEmpty { glowLayer.isHidden = true }
    }

    func verticalNeighbor(of index: Int, direction: Int) -> Int? {
        grid?.verticalNeighbor(of: index, direction: direction)
    }

    // Only request holes in the visible grid. Cached images and quick switches
    // need no extra ScreenCaptureKit work while the modifier is held.
    func missingGridThumbnails() -> [Int]? {
        guard let grid else { return nil }
        let visible = scrollView.documentVisibleRect
        let missing = grid.visibleIndices(in: visible).filter { index in
            visible.contains(CGPoint(x: grid.frames[index].midX, y: grid.frames[index].midY)) &&
                entryViews[orderedWindowIds[index]]?.needsThumbnail == true
        }
        return Array(missing.sorted { abs($0 - selectedIndex) < abs($1 - selectedIndex) }.prefix(SwitcherGrid.maxVisible))
    }

    @objc private func gridScrolled() {
        updateVisiblePills()
        updateScrollIndicator()
        updateSelectionGlow(animated: false)
        if isVisible { onGridScroll?() }
    }

    // One accent light sits behind the glass and moves to the selected card.
    // It lives outside the scroll view so the edge cards' glow is not clipped.
    private func updateSelectionGlow(animated: Bool) {
        guard let grid, grid.frames.indices.contains(selectedIndex) else {
            glowLayer.isHidden = true
            return
        }
        let card = grid.frames[selectedIndex].intersection(scrollView.documentVisibleRect)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        glowLayer.isHidden = card.isEmpty
        guard !card.isEmpty else { return }
        let frame = glowHost.convert(card, from: documentView)
        glowLayer.shadowColor = NSColor.controlAccentColor.cgColor
        guard glowLayer.frame != frame else { return }
        if glowLayer.bounds.size != frame.size {
            let radius = min(SwitcherGrid.glassRadius, frame.width / 2, frame.height / 2)
            glowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size),
                                         cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        glowLayer.frame = frame
        if animated && isVisible && !SystemAccessibilityPreferences.reduceMotion {
            // A short bloom on arrival. The position itself never lags.
            let bloom = CABasicAnimation(keyPath: "shadowOpacity")
            bloom.fromValue = 0.35
            bloom.toValue = glowLayer.shadowOpacity
            bloom.duration = 0.16
            bloom.timingFunction = CAMediaTimingFunction(name: .easeOut)
            glowLayer.add(bloom, forKey: "liquidbar.switcher.glow")
        }
    }

    // Reuse a batch of backgrounds underneath the interactive entries. Only
    // intersecting rows (including partial rows during scrolling) need glass.
    private func updateVisiblePills() {
        guard let grid else { return }
        let visible = scrollView.documentVisibleRect
        guard !visible.isEmpty else { return }
        let indices = grid.visibleIndices(in: visible)
        guard indices != visiblePillIndices else { return }
        visiblePillIndices = indices
        let frames = grid.frames[indices]
        // A hidden NSGlassEffectView can still contribute to its container's
        // composite. Detach surplus views when the viewport shrinks.
        for pill in pillViews.dropFirst(frames.count) where pill.superview != nil {
            pill.removeFromSuperview()
        }
        guard let first = frames.first, let last = frames.last else { return }
        let region = CGRect(x: 0, y: first.minY, width: grid.documentSize.width,
                            height: last.maxY - first.minY)
        if pillContainer.frame != region { pillContainer.frame = region }
        for (index, rect) in frames.enumerated() {
            if index == pillViews.count { pillViews.append(makeGlassBackground(radius: SwitcherGrid.glassRadius)) }
            let pill = pillViews[index]
            let frame = rect.offsetBy(dx: -region.minX, dy: -region.minY)
            if pill.frame != frame { pill.frame = frame }
            if pill.superview == nil { pillContent.addSubview(pill) }
        }
    }

    // Keep the position visible even when macOS hides overlay scrollers.
    private func updateScrollIndicator() {
        let visible = scrollView.documentVisibleRect
        let total = documentView.bounds.height
        guard visible.height > 0, total > visible.height else {
            scrollIndicator.isHidden = true
            return
        }
        let track = scrollView.frame
        let length = max(24, round(track.height * visible.height / total))
        let progress = min(1, max(0, visible.minY / (total - visible.height)))
        // The document is flipped, the surrounding panel is not.
        let y = track.maxY - length - round(progress * (track.height - length))
        scrollIndicator.frame = CGRect(x: track.maxX + 6, y: y, width: 4, height: length)
        scrollIndicator.isHidden = false
    }

    func updateThumbnail(windowId: UInt32, image: NSImage?) {
        entryViews[windowId]?.updateThumbnail(image)
    }

    func setSelectedIndex(_ index: Int) {
        guard !orderedWindowIds.isEmpty else { return }
        let bounded = min(max(index, 0), orderedWindowIds.count - 1)
        let previous = selectedIndex
        selectedIndex = bounded
        if previous != bounded {
            entryViews[orderedWindowIds[previous]]?.setSelected(false)
            entryViews[orderedWindowIds[bounded]]?.setSelected(true)
        }
        effectContainer.setAccessibilityLabel("Window Switcher \(bounded + 1) of \(orderedWindowIds.count)")
        ensureSelectedEntryVisible(index: bounded, animated: true)
    }

    func prewarm(entries: [Entry], selectedIndex: Int, on screen: NSScreen?) {
        guard !isVisible else { return }
        update(entries: entries, selectedIndex: selectedIndex, ensureSelectedVisible: false, visibleFrame: screen?.visibleFrame)
        prepareFrame(on: screen)
    }

    func show(on screen: NSScreen?) {
        visibilityToken &+= 1
        let tuning = animationProfile.overlayTuning
        prepareFrame(on: screen)

        let reduceMotion = SystemAccessibilityPreferences.reduceMotion
        if reduceMotion {
            alphaValue = 1
            effectContainer.layer?.removeAllAnimations()
            effectContainer.layer?.transform = CATransform3DIdentity
            orderFrontRegardless()
            return
        }

        if !isVisible {
            alphaValue = 0
            if let layer = effectContainer.layer {
                layer.removeAllAnimations()
                layer.transform = CATransform3DMakeScale(tuning.initialScale, tuning.initialScale, 1)
            }

            orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = tuning.fadeInDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }

            if let layer = effectContainer.layer {
                let spring = CASpringAnimation(keyPath: "transform")
                spring.mass = 1
                spring.stiffness = tuning.springStiffness
                spring.damping = tuning.springDamping
                spring.initialVelocity = 0
                spring.fromValue = layer.transform
                spring.toValue = CATransform3DIdentity
                spring.duration = min(0.30, spring.settlingDuration)
                spring.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.transform = CATransform3DIdentity
                layer.add(spring, forKey: "liquidbar.switcher.springIn")
            }
        } else {
            effectContainer.layer?.removeAnimation(forKey: "liquidbar.switcher.scaleOut")
            alphaValue = 1
            effectContainer.layer?.transform = CATransform3DIdentity
            orderFrontRegardless()
        }
    }

    private func prepareFrame(on screen: NSScreen?) {
        let target = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = target?.visibleFrame ?? NSRect(x: 200, y: 200, width: 1200, height: 800)

        if grid != nil {
            if scrollView.contentView.bounds.origin != .zero {
                scrollView.contentView.scroll(to: .zero)
            }
            ensureSelectedEntryVisible(index: selectedIndex, animated: false)
            return
        }
        let carousel = layoutStyle == .heroCarousel
        let limit = carousel ? min(2200, visibleFrame.width * 0.96) : 1100
        let width = min(limit, visibleFrame.width - 30, max(carousel ? 980 : 420, documentView.frame.width + panelInset * 2))
        let height = documentView.frame.height + panelInset * 2

        let targetFrame = NSRect(x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2,
                                 width: width, height: height)
        if frame != targetFrame { setFrame(targetFrame, display: false) }
        ensureSelectedEntryVisible(index: selectedIndex, animated: false)
    }

    func hide() {
        visibilityToken &+= 1
        let token = visibilityToken

        guard isVisible else {
            releaseRetainedImages()
            return
        }
        pendingSpringScrollTarget = nil
        springScrollDispatchScheduled = false
        finishScrollAnimationForExpectedCancellation()
        if SystemAccessibilityPreferences.reduceMotion {
            orderOut(nil)
            releaseRetainedImages()
            return
        }

        let tuning = animationProfile.overlayTuning
        if let layer = effectContainer.layer {
            layer.removeAnimation(forKey: "liquidbar.switcher.springIn")
            let fromT = layer.presentation()?.transform ?? layer.transform
            let toT = CATransform3DMakeScale(tuning.hideScale, tuning.hideScale, 1)
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = fromT
            anim.toValue = toT
            anim.duration = tuning.fadeOutDuration
            anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.transform = toT
            layer.add(anim, forKey: "liquidbar.switcher.scaleOut")
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = tuning.fadeOutDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.visibilityToken == token else { return }
                self.orderOut(nil)
                self.alphaValue = 0
                self.effectContainer.layer?.transform = CATransform3DIdentity
                self.releaseRetainedImages()
            }
        }
    }

    func releaseRetainedImages() {
        for view in entryViews.values {
            view.clearRetainedImages()
        }
    }

    // MARK: - UI

    private func setupUI() {
        contentView = effectContainer
        effectContainer.wantsLayer = true
        if layoutStyle == .compactShelf {
            effectContainer.layer?.cornerRadius = GlassTokens.overlayCornerRadius
            effectContainer.layer?.masksToBounds = true
            effectContainer.layer?.borderWidth = 0.75
            effectContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        }
        effectContainer.setAccessibilityIdentifier("liquidbar.overlay.switcher")
        effectContentView.translatesAutoresizingMaskIntoConstraints = false
        effectContainer.addSubview(effectContentView)
        NSLayoutConstraint.activate([
            effectContentView.leadingAnchor.constraint(equalTo: effectContainer.leadingAnchor),
            effectContentView.trailingAnchor.constraint(equalTo: effectContainer.trailingAnchor),
            effectContentView.topAnchor.constraint(equalTo: effectContainer.topAnchor),
            effectContentView.bottomAnchor.constraint(equalTo: effectContainer.bottomAnchor),
        ])

        if layoutStyle == .overviewGrid {
            glowHost.wantsLayer = true
            glowHost.frame = effectContentView.bounds
            glowHost.autoresizingMask = [.width, .height]
            glowLayer.shadowOffset = .zero
            glowLayer.shadowRadius = SwitcherGrid.glowRadius
            glowLayer.shadowOpacity = 1
            glowLayer.isHidden = true
            glowHost.layer?.addSublayer(glowLayer)
            effectContentView.addSubview(glowHost)

            // Zero spacing batches drawing without merging neighboring pills.
            pillContainer.spacing = 0
            pillContainer.contentView = pillContent
            documentView.addSubview(pillContainer)
        } else if layoutStyle == .compactShelf {
            installShelfBackground()
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.wantsLayer = true
        effectContentView.addSubview(scrollView)

        if layoutStyle == .overviewGrid {
            scrollIndicator.wantsLayer = true
            scrollIndicator.layer?.cornerRadius = 2
            scrollIndicator.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.38).cgColor
            scrollIndicator.isHidden = true
            effectContentView.addSubview(scrollIndicator)
            scrollView.horizontalScrollElasticity = .none
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(gridScrolled),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }
        documentView.wantsLayer = true
        scrollView.documentView = documentView

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: effectContentView.leadingAnchor, constant: panelInset),
            scrollView.trailingAnchor.constraint(equalTo: effectContentView.trailingAnchor, constant: -panelInset),
            scrollView.topAnchor.constraint(equalTo: effectContentView.topAnchor, constant: panelInset),
            scrollView.bottomAnchor.constraint(equalTo: effectContentView.bottomAnchor, constant: -panelInset),
        ])
    }

    // Read the test override once per panel, not once per glass surface.
    private lazy var testLuma: CGFloat? = {
        let env = ProcessInfo.processInfo.environment
        guard env["LIQUIDBAR_TEST_SOLID_BACKGROUND"] == "1" else { return nil }
        let luma = Double(env["LIQUIDBAR_TEST_SOLID_BG_LUMA"] ?? "") ?? 0.12
        return CGFloat(max(0.0, min(1.0, luma)))
    }()

    private func makeGlassBackground(radius: CGFloat) -> NSView {
        let view = GlassSurfaceFactory.makeBackground(
            kind: .preview,
            style: layoutStyle == .overviewGrid ? .publicRegular : glassStyle,
            reduceTransparency: SystemAccessibilityPreferences.reduceTransparency,
            testSolidBackgroundLuma: testLuma,
            cornerRadiusOverride: radius
        ).view
        #if compiler(>=6.4)
        if #available(macOS 27, *), layoutStyle == .overviewGrid, let glass = view as? NSGlassEffectView {
            glass.effectIsInteractive = !SystemAccessibilityPreferences.reduceMotion
        }
        #endif
        return view
    }

    private func installShelfBackground() {
        let bg = makeGlassBackground(radius: GlassTokens.overlayCornerRadius)
        usesSharedGlassBackground = true
        bg.translatesAutoresizingMaskIntoConstraints = false
        effectContentView.addSubview(bg)
        NSLayoutConstraint.activate([
            bg.leadingAnchor.constraint(equalTo: effectContentView.leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: effectContentView.trailingAnchor),
            bg.topAnchor.constraint(equalTo: effectContentView.topAnchor),
            bg.bottomAnchor.constraint(equalTo: effectContentView.bottomAnchor),
        ])
    }

    private func ensureSelectedEntryVisible(index: Int, animated: Bool) {
        guard orderedWindowIds.indices.contains(index),
              let view = entryViews[orderedWindowIds[index]],
              let document = scrollView.documentView else {
            return
        }

        if !animated { contentView?.layoutSubtreeIfNeeded() }
        if let grid {
            let target = grid.frames[index]
            if !scrollView.documentVisibleRect.contains(target) {
                document.scrollToVisible(target)
            }
            if !animated {
                updateVisiblePills()
                updateScrollIndicator()
            }
            updateSelectionGlow(animated: animated)
            return
        }
        let target = view.frame.insetBy(dx: -10, dy: 0)
        let visible = scrollView.documentVisibleRect
        guard visible.width > 0, document.bounds.width > visible.width else { return }
        let comfortInset = min(80, max(0, visible.width * 0.18))
        let comfortVisible = visible.insetBy(dx: comfortInset, dy: 0)
        guard layoutStyle == .heroCarousel || target.minX < comfortVisible.minX || target.maxX > comfortVisible.maxX else { return }
        var targetX = target.midX - visible.width / 2
        let maxX = max(0, document.bounds.width - visible.width)
        targetX = min(max(0, targetX), maxX)
        guard abs(targetX - visible.origin.x) > 0.5 else { return }

        scrollToSelectedTarget(x: targetX, y: visible.origin.y, animated: animated)
    }

    private func scrollToSelectedTarget(x targetX: CGFloat, y: CGFloat, animated: Bool) {
        let clipView = scrollView.contentView
        let targetOrigin = NSPoint(x: targetX, y: y)
        clipView.layer?.removeAnimation(forKey: "liquidbar.switcher.clipScroll")

        if animated && isVisible && !SystemAccessibilityPreferences.reduceMotion {
            if !Self.usesLegacySwitcherScrollAnimation {
                scheduleSpringScrollAnimation(to: targetOrigin)
                return
            }
            startLegacyScrollProbe(to: targetOrigin)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.21
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.88, 0.20, 1.0)
                context.allowsImplicitAnimation = true
                clipView.animator().setBoundsOrigin(targetOrigin)
            } completionHandler: { [weak self, weak clipView] in
                MainActor.assumeIsolated {
                    guard let self, let clipView else { return }
                    self.scrollView.reflectScrolledClipView(clipView)
                }
            }
        } else {
            pendingSpringScrollTarget = nil
            springScrollDispatchScheduled = false
            finishScrollAnimation(success: false)
            clipView.scroll(to: targetOrigin)
        }
        scrollView.reflectScrolledClipView(clipView)
    }

    private func scheduleSpringScrollAnimation(to targetOrigin: NSPoint) {
        pendingSpringScrollTarget = targetOrigin
        guard !springScrollDispatchScheduled else { return }
        springScrollDispatchScheduled = true
        let token = visibilityToken

        Task { @MainActor [weak self] in
            guard let self, self.visibilityToken == token else { return }
            self.springScrollDispatchScheduled = false
            guard self.isVisible, let targetOrigin = self.pendingSpringScrollTarget else {
                self.pendingSpringScrollTarget = nil
                return
            }
            self.pendingSpringScrollTarget = nil
            if Self.usesDisplayLinkSpringScrollAnimation {
                self.startSpringScrollAnimation(to: targetOrigin)
            } else if Self.usesAppKitClipScrollAnimation {
                self.startAppKitClipScrollAnimation(to: targetOrigin)
            } else {
                self.startTransformScrollAnimation(to: targetOrigin)
            }
        }
    }

    private func startTransformScrollAnimation(to targetOrigin: NSPoint) {
        guard let layer = documentView.layer else {
            startAppKitClipScrollAnimation(to: targetOrigin)
            return
        }

        let now = CACurrentMediaTime()
        let clipView = scrollView.contentView
        let currentOrigin = clipView.bounds.origin
        let presentationTranslation = layer.presentation()?.transform.m41 ?? layer.transform.m41
        let initialTranslation = targetOrigin.x - currentOrigin.x + presentationTranslation
        let distance = abs(targetOrigin.x - currentOrigin.x)

        finishScrollAnimationForExpectedCancellation()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipView.scroll(to: targetOrigin)
        scrollView.reflectScrolledClipView(clipView)
        layer.rasterizationScale = backingScaleFactor
        layer.shouldRasterize = true
        layer.transform = CATransform3DMakeTranslation(initialTranslation, 0, 0)
        CATransaction.commit()

        scrollAnimation = ScrollAnimationState(
            kind: "transform_scroll",
            targetOrigin: targetOrigin,
            currentX: targetOrigin.x,
            velocityX: 0,
            startedAt: now,
            lastTimestamp: now,
            lastFrameTimestamp: nil,
            frameIntervalsMs: [],
            retargetCount: 0,
            distancePoints: distance,
            drivesScroll: false,
            deadline: nil
        )
        ensureScrollDisplayLink()

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = layer.transform
        anim.toValue = CATransform3DIdentity
        anim.duration = 0.11
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 0.88, 0.18, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let state = self.scrollAnimation,
                      state.kind == "transform_scroll",
                      abs(state.startedAt - now) < 0.0001 else {
                    return
                }
                self.documentView.layer?.transform = CATransform3DIdentity
                self.finishScrollAnimation(success: true)
            }
        }
        layer.transform = CATransform3DIdentity
        layer.add(anim, forKey: "liquidbar.switcher.documentTranslate")
        CATransaction.commit()
    }

    private func startAppKitClipScrollAnimation(to targetOrigin: NSPoint) {
        let now = CACurrentMediaTime()
        let clipView = scrollView.contentView
        finishScrollAnimation(success: false)
        let currentX = clipView.bounds.origin.x
        scrollAnimation = ScrollAnimationState(
            kind: "system_scroll",
            targetOrigin: targetOrigin,
            currentX: currentX,
            velocityX: 0,
            startedAt: now,
            lastTimestamp: now,
            lastFrameTimestamp: nil,
            frameIntervalsMs: [],
            retargetCount: 0,
            distancePoints: abs(targetOrigin.x - currentX),
            drivesScroll: false,
            deadline: nil
        )
        ensureScrollDisplayLink()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 0.90, 0.18, 1.0)
            context.allowsImplicitAnimation = true
            clipView.animator().setBoundsOrigin(targetOrigin)
        } completionHandler: { [weak self, weak clipView] in
            MainActor.assumeIsolated {
                guard let self, let clipView else { return }
                self.scrollView.reflectScrolledClipView(clipView)
                guard let state = self.scrollAnimation,
                      state.kind == "system_scroll",
                      abs(state.startedAt - now) < 0.0001 else {
                    return
                }
                self.finishScrollAnimation(success: true)
            }
        }
    }

    private func startLegacyScrollProbe(to targetOrigin: NSPoint) {
        let now = CACurrentMediaTime()
        let currentX = scrollView.contentView.bounds.origin.x
        if var state = scrollAnimation, state.kind == "legacy_scroll", !state.drivesScroll {
            state.targetOrigin = targetOrigin
            state.retargetCount += 1
            state.distancePoints += abs(targetOrigin.x - currentX)
            state.deadline = now + 0.24
            scrollAnimation = state
            ensureScrollDisplayLink()
            return
        }

        finishScrollAnimation(success: false)
        scrollAnimation = ScrollAnimationState(
            kind: "legacy_scroll",
            targetOrigin: targetOrigin,
            currentX: currentX,
            velocityX: 0,
            startedAt: now,
            lastTimestamp: now,
            lastFrameTimestamp: nil,
            frameIntervalsMs: [],
            retargetCount: 0,
            distancePoints: abs(targetOrigin.x - currentX),
            drivesScroll: false,
            deadline: now + 0.24
        )
        ensureScrollDisplayLink()
    }

    private func startSpringScrollAnimation(to targetOrigin: NSPoint) {
        let now = CACurrentMediaTime()
        let clipView = scrollView.contentView
        if var state = scrollAnimation, state.drivesScroll {
            state.targetOrigin = targetOrigin
            state.retargetCount += 1
            state.distancePoints += abs(targetOrigin.x - state.currentX)
            state.deadline = nil
            scrollAnimation = state
            ensureScrollDisplayLink()
            return
        }

        finishScrollAnimation(success: false)
        let currentX = clipView.bounds.origin.x
        scrollAnimation = ScrollAnimationState(
            kind: "spring_scroll",
            targetOrigin: targetOrigin,
            currentX: currentX,
            velocityX: 0,
            startedAt: now,
            lastTimestamp: now,
            lastFrameTimestamp: nil,
            frameIntervalsMs: [],
            retargetCount: 0,
            distancePoints: abs(targetOrigin.x - currentX),
            drivesScroll: true,
            deadline: nil
        )
        ensureScrollDisplayLink()
    }

    private func ensureScrollDisplayLink() {
        guard scrollDisplayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(handleScrollDisplayLink(_:)))
        if #available(macOS 14.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        scrollDisplayLink = link
    }

    @objc private func handleScrollDisplayLink(_ displayLink: CADisplayLink) {
        guard var state = scrollAnimation else {
            scrollDisplayLink?.invalidate()
            scrollDisplayLink = nil
            return
        }

        let now = displayLink.targetTimestamp > 0 ? displayLink.targetTimestamp : CACurrentMediaTime()
        if let lastFrame = state.lastFrameTimestamp {
            state.frameIntervalsMs.append(max(0, (now - lastFrame) * 1000.0))
            if state.frameIntervalsMs.count > 240 {
                state.frameIntervalsMs.removeFirst(state.frameIntervalsMs.count - 240)
            }
        }
        state.lastFrameTimestamp = now

        if !state.drivesScroll {
            scrollAnimation = state
            if let deadline = state.deadline, CACurrentMediaTime() >= deadline {
                finishScrollAnimation(success: true)
            }
            return
        }

        let rawDelta = max(0.001, now - state.lastTimestamp)
        let dt = min(rawDelta, 1.0 / 30.0)
        state.lastTimestamp = now

        // High-damping spring: fast magnetic travel with little overshoot.
        let angularFrequency: CGFloat = 38.0
        let dampingRatio: CGFloat = 0.92
        let displacement = state.targetOrigin.x - state.currentX
        let acceleration = angularFrequency * angularFrequency * displacement
            - 2 * dampingRatio * angularFrequency * state.velocityX
        state.velocityX += acceleration * CGFloat(dt)
        state.currentX += state.velocityX * CGFloat(dt)

        let clipView = scrollView.contentView
        clipView.scroll(to: NSPoint(x: state.currentX, y: state.targetOrigin.y))
        scrollView.reflectScrolledClipView(clipView)

        let remaining = abs(state.targetOrigin.x - state.currentX)
        if remaining < 0.75, abs(state.velocityX) < 18.0 {
            clipView.scroll(to: state.targetOrigin)
            scrollView.reflectScrolledClipView(clipView)
            scrollAnimation = state
            finishScrollAnimation(success: true)
        } else {
            scrollAnimation = state
        }
    }

    private func finishScrollAnimation(success: Bool) {
        guard let state = scrollAnimation else { return }
        scrollAnimation = nil
        scrollDisplayLink?.invalidate()
        scrollDisplayLink = nil
        documentView.layer?.removeAnimation(forKey: "liquidbar.switcher.documentTranslate")
        documentView.layer?.transform = CATransform3DIdentity
        documentView.layer?.shouldRasterize = false

        PerformanceMonitor.shared.recordSwitcherAnimation(
            kind: state.kind,
            durationMs: (CACurrentMediaTime() - state.startedAt) * 1000.0,
            frameCount: state.frameIntervalsMs.count,
            frameP50Ms: Self.percentile(state.frameIntervalsMs, p: 0.50),
            frameP95Ms: Self.percentile(state.frameIntervalsMs, p: 0.95),
            frameMaxMs: state.frameIntervalsMs.max(),
            retargetCount: state.retargetCount,
            distancePoints: Double(state.distancePoints),
            success: success
        )
    }

    private func finishScrollAnimationForExpectedCancellation() {
        guard let state = scrollAnimation else { return }
        let hasFrameSample = !state.frameIntervalsMs.isEmpty
        let isNativeProbe = state.kind == "legacy_scroll" || state.kind == "system_scroll"
        finishScrollAnimation(success: hasFrameSample || isNativeProbe)
    }

    private static var usesLegacySwitcherScrollAnimation: Bool {
        let env = ProcessInfo.processInfo.environment
        if envBool("LIQUIDBAR_DISABLE_SWITCHER_SPRING_SCROLL") {
            return true
        }
        let mode = env["LIQUIDBAR_SWITCHER_SCROLL_ANIMATION"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let mode, !mode.isEmpty else { return false }
        return mode == "legacy" || mode == "native" || mode == "native_scroll"
    }

    private static var usesDisplayLinkSpringScrollAnimation: Bool {
        let mode = ProcessInfo.processInfo.environment["LIQUIDBAR_SWITCHER_SCROLL_ANIMATION"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let mode, !mode.isEmpty else { return true }
        return mode == "displaylink_spring" || mode == "spring_displaylink" || mode == "manual_spring"
    }

    private static var usesAppKitClipScrollAnimation: Bool {
        let mode = ProcessInfo.processInfo.environment["LIQUIDBAR_SWITCHER_SCROLL_ANIMATION"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mode == "appkit_scroll" || mode == "system_scroll" || mode == "clip_scroll"
    }

    private static func envBool(_ key: String) -> Bool {
        guard let raw = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        switch raw.lowercased() {
        case "1", "true", "yes", "y", "on":
            return true
        default:
            return false
        }
    }

    private static func percentile(_ values: [Double], p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count - 1) * p).rounded(.toNearestOrAwayFromZero))
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    #if DEBUG
    func debugOrderedWindowIds() -> [UInt32] {
        orderedWindowIds
    }

    func debugDocumentVisibleRect() -> NSRect {
        contentView?.layoutSubtreeIfNeeded()
        effectContainer.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.documentView?.layoutSubtreeIfNeeded()
        return scrollView.documentVisibleRect
    }

    func debugEntryFrame(windowId: UInt32) -> NSRect? {
        contentView?.layoutSubtreeIfNeeded()
        effectContainer.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.documentView?.layoutSubtreeIfNeeded()
        guard let view = entryViews[windowId],
              let document = scrollView.documentView else {
            return nil
        }
        return view.convert(view.bounds, to: document)
    }

    func debugGridStyle(windowId: UInt32) -> (image: CGRect, outline: CGRect, hasFill: Bool, singleLine: Bool)? {
        entryViews[windowId]?.debugGridStyle()
    }

    /// The glow's frame in panel coordinates, or nil when it is hidden.
    var debugSelectionGlow: CGRect? { glowLayer.isHidden ? nil : glowLayer.frame }

    var debugScrollIndicator: CGRect? {
        scrollIndicator.isHidden ? nil : scrollIndicator.frame
    }

    func debugHasHorizontalScroller() -> Bool {
        scrollView.hasHorizontalScroller
    }

    func debugClickEntry(windowId: UInt32) {
        entryViews[windowId]?.onClick?(windowId)
    }

    func debugSetHovered(windowId: UInt32, hovered: Bool) {
        entryViews[windowId]?.debugSetHovered(hovered)
    }

    func debugEntryVisualState(windowId: UInt32) -> (borderWidth: CGFloat, selectionOpacity: Float, hoverOpacity: Float)? {
        entryViews[windowId]?.debugVisualState()
    }

    func debugEntryViewObjectIdentifier(windowId: UInt32) -> ObjectIdentifier? {
        guard let view = entryViews[windowId] else { return nil }
        return ObjectIdentifier(view)
    }

    var debugPillFrames: [CGRect] {
        pillContent.subviews.map { $0.convert($0.bounds, to: documentView) }
    }

    var debugPillCount: Int { pillViews.count }

    var debugRegularGlassCount: Int {
        pillContent.subviews.compactMap { $0 as? NSGlassEffectView }.filter {
            $0.style == .regular && $0.tintColor == nil
        }.count
    }

    func debugScale(windowId: UInt32) -> CGFloat? { entryViews[windowId]?.layer?.transform.m11 }

    func debugUsesSharedGlassBackground() -> Bool {
        usesSharedGlassBackground
    }

    func debugLabelsDrawBackground(windowId: UInt32) -> Bool {
        entryViews[windowId]?.debugLabelsDrawBackground() ?? true
    }

    func debugThumbnailImage(windowId: UInt32) -> NSImage? {
        entryViews[windowId]?.debugThumbnailImage()
    }

    func debugUsesHiddenTitleChrome() -> Bool {
        let buttonsHidden = [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].allSatisfy { standardWindowButton($0)?.isHidden ?? true }

        return titleVisibility == .hidden
            && titlebarAppearsTransparent
            && buttonsHidden
    }

    #endif
}
