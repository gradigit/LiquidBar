import CoreGraphics
import Foundation

/// Row-major MRU order in a flipped document. The selection never changes card geometry.
struct SwitcherGrid {
    static let inset: CGFloat = 18
    static let gap: CGFloat = 12
    static let previewInset: CGFloat = 7
    static let previewRadius = GlassTokens.previewCornerRadius
    static let glassRadius = previewRadius + previewInset
    static let footer: CGFloat = 44
    static let selectionRing: CGFloat = 3
    static let glowRadius: CGFloat = 8 // Fades out within the panel inset.
    static let minimumWidth: CGFloat = 144 // Room for an app icon and a truncated title.
    static let maxVisible = 24 // One bounded foreground thumbnail queue.

    let panel: CGRect
    let documentSize: CGSize
    let frames: [CGRect]
    let visibleFrame: CGRect
    let aspects: [CGFloat]
    private let strideY: CGFloat
    let columns: Int

    init(visibleFrame: CGRect, aspects: [CGFloat]) {
        self.aspects = aspects
        let windowCount = aspects.count
        self.visibleFrame = visibleFrame
        let gap = Self.gap
        let margin = 2 * Self.inset
        let width = max(1, floor(visibleFrame.width * 0.87) - margin)
        let height = max(1, floor(visibleFrame.height * 0.82) - margin)
        let maxColumns = max(1, Int((width + gap) / (190 + gap)))
        let maxRows = max(1, Int((height + gap) / (140 + gap)))
        let count = min(max(1, windowCount), Self.maxVisible, maxColumns * maxRows)

        // Choose the largest typical preview that fits the whole set. On overflow
        // prefer complete rows so the first page stays within the capture budget.
        // A fixed reference aspect keeps the number of columns stable on
        // reordering. Use actual window proportions for individual widths.
        let aspect: CGFloat = 5.0 / 3.0
        // Small sets grow one row or column at a time, up to the display budget.
        let preferredHeight = min(300, max(180, floor(visibleFrame.height * 0.21)))
        var best = (columns: 1, rows: 1, capacity: 0, score: CGFloat.zero)
        for cols in 1...min(count, maxColumns) {
            let rows = min(maxRows, Self.maxVisible / cols, (count + cols - 1) / cols)
            let cardWidth = (width + gap) / CGFloat(cols) - gap
            let cardHeight = (height + gap) / CGFloat(rows) - gap
            let preview = min(preferredHeight, (cardWidth - 2 * Self.previewInset) / aspect, cardHeight - Self.footer)
            let capacity = min(count, cols * rows)
            if capacity > best.capacity ||
                (capacity == best.capacity && (preview > best.score || (preview == best.score && rows < best.rows))) {
                best = (cols, rows, capacity, preview)
            }
        }
        let cols = best.columns
        columns = cols
        let rows = best.rows
        let cardHeight = min(preferredHeight + Self.footer, floor((height + gap) / CGFloat(rows)) - gap)
        strideY = cardHeight + gap
        let h = CGFloat(rows) * strideY - gap
        let totalRows = max(rows, (windowCount + cols - 1) / cols)
        let widths = aspects.map {
            min(width, max(Self.minimumWidth, round((cardHeight - Self.footer) * $0) + 2 * Self.previewInset))
        }
        var cards: [CGRect] = []
        cards.reserveCapacity(windowCount)
        var w: CGFloat = 0
        for start in stride(from: 0, to: windowCount, by: cols) {
            let row = widths[start..<min(start + cols, windowCount)]
            let gaps = CGFloat(row.count - 1) * gap
            let natural = row.reduce(0, +) + gaps
            w = max(w, min(width, natural))

            // Preserve narrow windows at their natural width. Only cap the
            // widest ones when the row would exceed the display budget.
            var cap = width
            if natural > width {
                var remaining = width - gaps
                for (i, ideal) in row.sorted().enumerated() {
                    cap = remaining / CGFloat(row.count - i)
                    if ideal >= cap { break }
                    remaining -= ideal
                }
            }
            let y = CGFloat(start / cols) * strideY
            var x: CGFloat = 0
            for ideal in row {
                let next = x + min(ideal, cap)
                cards.append(CGRect(x: round(x), y: y, width: round(next) - round(x), height: cardHeight))
                x = next + gap
            }
        }
        // Center complete and partial rows independently, keeping all gaps equal.
        for start in stride(from: 0, to: cards.count, by: cols) {
            let end = min(start + cols, cards.count)
            let offset = floor((w - cards[end - 1].maxX) / 2)
            for i in start..<end { cards[i].origin.x += offset }
        }
        frames = cards
        documentSize = CGSize(width: w, height: CGFloat(totalRows) * strideY - gap)
        panel = CGRect(x: floor(visibleFrame.midX - (w + margin) / 2),
                       y: floor(visibleFrame.midY - (h + margin) / 2),
                       width: w + margin, height: h + margin)
    }

    /// The height in pixels each preview needs to look sharp on whichever screen the grid opens.
    static func previewPixelHeights(aspects: [CGFloat], screens: [(visibleFrame: CGRect, scale: CGFloat)]) -> [CGFloat] {
        var heights = [CGFloat](repeating: 0, count: aspects.count)
        for screen in screens {
            let grid = SwitcherGrid(visibleFrame: screen.visibleFrame, aspects: aspects)
            for (index, frame) in grid.frames.enumerated() {
                let height = min(frame.height - footer, (frame.width - 2 * previewInset) / aspects[index])
                heights[index] = max(heights[index], ceil(height * screen.scale))
            }
        }
        return heights
    }

    /// The grid scrolls vertically only. Include partial rows, accounting for
    /// pixel rounding and the transparent gap at the bottom of each row.
    func visibleIndices(in viewport: CGRect) -> Range<Int> {
        guard !viewport.isEmpty else { return 0..<0 }
        var start = max(0, Int(viewport.minY / strideY) - 1) * columns
        while start < frames.count && frames[start].maxY <= viewport.minY { start += columns }
        var end = start
        while end < frames.count && frames[end].minY < viewport.maxY { end += columns }
        return min(start, frames.count)..<min(end, frames.count)
    }

    func verticalNeighbor(of index: Int, direction: Int) -> Int {
        guard frames.indices.contains(index) else { return index }
        let rows = (frames.count + columns - 1) / columns
        let row = (index / columns + direction + rows) % rows
        let candidates = row * columns..<min((row + 1) * columns, frames.count)
        return candidates.min { abs(frames[$0].midX - frames[index].midX) < abs(frames[$1].midX - frames[index].midX) } ?? index
    }
}
