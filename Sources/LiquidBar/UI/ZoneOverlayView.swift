import AppKit

/// One live backdrop follows the selection. The other zones are static outlines.
@MainActor
final class ZoneOverlayView: NSView {
    private struct Tile {
        let view: NSView
        let badge: NSView?
        let number: NSTextField?
    }

    private var tiles: [Tile] = []
    private let lens: NSGlassEffectView?
    private let contrast: Bool
    private let motion: Bool
    private(set) var selected: [Int] = []
    /// The single selected zone, for callers that never span.
    var selection: Int? { selected.count == 1 ? selected[0] : nil }

    init(layout: ZoneLayout, region: CGRect,
         reduceTransparency: Bool = SystemAccessibilityPreferences.reduceTransparency,
         reduceMotion: Bool = SystemAccessibilityPreferences.reduceMotion,
         increaseContrast: Bool = SystemAccessibilityPreferences.increaseContrast) {
        contrast = increaseContrast
        motion = !reduceMotion
        lens = reduceTransparency ? nil : NSGlassEffectView()
        super.init(frame: CGRect(origin: .zero, size: region.size))
        if let lens {
            lens.style = .clear
            lens.tintColor = NSColor.controlAccentColor.withAlphaComponent(0.16)
            lens.isHidden = true
            addSubview(lens)
        }
        let frames = layout.frames(in: region, padded: true)
        for (index, frame) in frames.enumerated() {
            let local = CGRect(x: frame.minX - region.minX, y: region.maxY - frame.maxY,
                               width: frame.width, height: frame.height)
            let tile = NSView(frame: local)
            tile.wantsLayer = true
            tile.layer?.cornerRadius = Self.radius(local)
            addSubview(tile)
            let badge = makeBadge(in: tile, name: layout.name, number: index + 1,
                                  glass: lens != nil && frames.count <= 8)
            tiles.append(Tile(view: tile, badge: badge?.0, number: badge?.1))
            style(index, selected: false)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic overlay") }

    private static func radius(_ frame: CGRect) -> CGFloat {
        min(26, min(frame.width, frame.height) / 4)
    }

    private func makeBadge(in tile: NSView, name: String, number: Int, glass: Bool) -> (NSView, NSTextField)? {
        let size = tile.bounds.size
        guard size.width >= 54, size.height >= 54 else { return nil }
        let detailed = size.width >= 172 && size.height >= 84
        let width: CGFloat = detailed ? min(188, size.width - 20) : 42
        let height: CGFloat = detailed ? 58 : 42
        let badge = NSView(frame: CGRect(x: ((size.width - width) / 2).rounded(),
                                         y: ((size.height - height) / 2).rounded(), width: width, height: height))
        badge.wantsLayer = true
        tile.addSubview(badge)
        if glass {
            let surface = GlassSurfaceFactory.makeBackground(kind: .overlay, style: .publicRegular,
                reduceTransparency: false, testSolidBackgroundLuma: nil, cornerRadiusOverride: height / 2).view
            surface.frame = badge.bounds
            badge.addSubview(surface)
        } else {
            badge.layer?.cornerRadius = height / 2
            badge.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor
        }
        let numberLabel = NSTextField(labelWithString: String(number))
        numberLabel.alignment = .center
        numberLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        numberLabel.frame = CGRect(x: detailed ? 12 : 4, y: height / 2 - 10, width: 34, height: 20)
        let disk = NSView(frame: CGRect(x: numberLabel.frame.minX, y: height / 2 - 17, width: 34, height: 34))
        disk.wantsLayer = true
        disk.layer?.cornerRadius = 17
        badge.addSubview(disk)
        disk.addSubview(numberLabel)
        numberLabel.frame.origin = CGPoint(x: 0, y: 7)
        if detailed {
            let title = NSTextField(labelWithString: name)
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            title.lineBreakMode = .byTruncatingTail
            title.frame = CGRect(x: 56, y: 29, width: width - 70, height: 19)
            badge.addSubview(title)
            let dimensions = NSTextField(labelWithString: "\(Int(size.width.rounded())) × \(Int(size.height.rounded())) pt")
            dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            dimensions.textColor = contrast ? .labelColor : .secondaryLabelColor
            dimensions.frame = CGRect(x: 56, y: 12, width: width - 66, height: 16)
            badge.addSubview(dimensions)
        }
        return (badge, numberLabel)
    }

    private func style(_ index: Int, selected: Bool) {
        let tile = tiles[index]
        let accent = NSColor.controlAccentColor
        let layer = tile.view.layer
        layer?.borderColor = (selected ? accent : NSColor.white.withAlphaComponent(contrast ? 1 : 0.62)).cgColor
        layer?.borderWidth = (selected ? 2 : 1) + (contrast ? 1 : 0)
        layer?.backgroundColor = (selected ? accent.withAlphaComponent(lens == nil ? 0.25 : 0.10)
                                           : NSColor.black.withAlphaComponent(0.08)).cgColor
        tile.number?.superview?.layer?.backgroundColor = (selected ? accent : NSColor.labelColor.withAlphaComponent(0.09)).cgColor
        tile.number?.textColor = selected ? .white : .labelColor
        tile.badge?.layer?.removeAnimation(forKey: "selection")
        if selected && motion, let badge = tile.badge {
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.94
            pop.toValue = 1
            pop.duration = 0.13
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            badge.layer?.add(pop, forKey: "selection")
        }
    }

    func select(_ index: Int?) {
        select(index.map { [$0] } ?? [])
    }

    /// Highlight `indices`. The lens covers their bounding box: exactly where the window will land.
    func select(_ indices: [Int]) {
        let next = indices.filter(tiles.indices.contains).sorted()
        guard next != selected else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in selected where !next.contains(index) { style(index, selected: false) }
        for index in next where !selected.contains(index) { style(index, selected: true) }
        selected = next
        lens?.isHidden = next.isEmpty
        if let box = next.map({ tiles[$0].view.frame }).reduce(nil, { $0?.union($1) ?? $1 }) {
            lens?.cornerRadius = Self.radius(box)
            lens?.frame = box
        }
        CATransaction.commit()
    }
}
