import AppKit
import CoreGraphics
@testable import LiquidBar
import Testing

@Suite("Render sync gating")
@MainActor
struct RenderSyncGatingTests {
    private func makeRenderer(displayId: CGDirectDisplayID = 1) -> NativeBarRenderer {
        let renderer = NativeBarRenderer()
        renderer.registerPanel(displayId: displayId, barWidth: 900, barHeight: 32, scale: 2)
        return renderer
    }

    // MARK: - needsLayerSync

    @Test func snapshotChangeRequestsOneApply() {
        let renderer = makeRenderer()
        let items: [TaskbarItem] = [.customText(id: "metric", text: "CPU 42%", screenId: 1)]
        renderer.updateItems(items, config: Config(), iconCache: IconCache(), displayId: 1)

        #expect(renderer.takeNeedsLayerSync(displayId: 1))
        #expect(!renderer.takeNeedsLayerSync(displayId: 1))
        renderer.shutdown()
    }

    @Test func identicalUpdateDoesNotRequestApply() {
        let renderer = makeRenderer()
        let iconCache = IconCache()
        let items: [TaskbarItem] = [.customText(id: "metric", text: "CPU 42%", screenId: 1)]
        renderer.updateItems(items, config: Config(), iconCache: iconCache, displayId: 1)
        renderer.markLayerSynced(displayId: 1)

        renderer.updateItems(items, config: Config(), iconCache: iconCache, displayId: 1)

        #expect(!renderer.takeNeedsLayerSync(displayId: 1))
        renderer.shutdown()
    }

    @Test func hoverAndForceRedrawRequestApply() {
        let renderer = makeRenderer()
        let items: [TaskbarItem] = [
            .customText(id: "a", text: "A", screenId: 1),
            .customText(id: "b", text: "B", screenId: 1),
        ]
        renderer.updateItems(items, config: Config(), iconCache: IconCache(), displayId: 1)
        renderer.markLayerSynced(displayId: 1)

        // The hover highlight is drawn from the hover rect (EventLoop onHoverChanged).
        #expect(renderer.setHoverRect(NSRect(x: 40, y: 0, width: 32, height: 32), for: 1))
        #expect(renderer.takeNeedsLayerSync(displayId: 1))

        renderer.forceRedraw(displayId: 1)
        #expect(renderer.takeNeedsLayerSync(displayId: 1))
        renderer.shutdown()
    }

    @Test func unknownDisplayAlwaysRequestsApply() {
        let renderer = makeRenderer()
        #expect(renderer.takeNeedsLayerSync(displayId: 99))
        renderer.shutdown()
    }

    // MARK: - Decoration diff

    private func decoration(_ kind: NativeDecoration.Kind, width: CGFloat) -> NativeDecoration {
        NativeDecoration(
            kind: kind,
            rect: NSRect(x: 10, y: 4, width: width, height: 3),
            cornerRadius: 1.5,
            color: NSColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1),
            alpha: 0.8
        )
    }

    @Test func onlyChangedDecorationsAreRebuilt() {
        let previous = [
            decoration(.focus, width: 40),
            decoration(.systemMetricTrack, width: 30),
            decoration(.systemMetricFill, width: 12),
        ]
        var next = previous
        next[2] = decoration(.systemMetricFill, width: 13)

        #expect(NativeBarView.changedDecorationIndices(previous: previous, next: next) == [2])
        #expect(NativeBarView.changedDecorationIndices(previous: previous, next: previous).isEmpty)
    }

    @Test func decorationDiffFallsBackToFullRebuildWhenShapeChanges() {
        let previous = [decoration(.focus, width: 40)]
        let next = [decoration(.focus, width: 40), decoration(.badge, width: 8)]

        #expect(!NativeBarView.canDiffDecorations(
            previous: previous, next: next, existingLayerCount: 1, sameLayout: true
        ))
        #expect(!NativeBarView.canDiffDecorations(
            previous: previous, next: previous, existingLayerCount: 1, sameLayout: false
        ))
        #expect(!NativeBarView.canDiffDecorations(
            previous: previous, next: previous, existingLayerCount: 2, sameLayout: true
        ))
        #expect(NativeBarView.canDiffDecorations(
            previous: previous, next: previous, existingLayerCount: 1, sameLayout: true
        ))
    }
}
