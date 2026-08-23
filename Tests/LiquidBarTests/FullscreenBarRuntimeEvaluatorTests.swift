import CoreGraphics
import Testing
@testable import LiquidBar

@Suite
struct FullscreenBarRuntimeEvaluatorTests {
    @Test func edgeHoverStartsRevealWindow() {
        let until = FullscreenBarRuntimeEvaluator.updatedRevealUntil(
            currentRevealUntil: 0,
            now: 10,
            edgeHover: true,
            hoveringRevealedBar: false,
            hasAnchoredOverlay: false
        )

        #expect(until == 10 + FullscreenBarRuntimeEvaluator.revealDuration)
        #expect(FullscreenBarRuntimeEvaluator.isRevealed(now: 10.5, revealUntil: until))
    }

    @Test func revealedBarStaysOpenWhileHovered() {
        let until = FullscreenBarRuntimeEvaluator.updatedRevealUntil(
            currentRevealUntil: 10.2,
            now: 10.1,
            edgeHover: false,
            hoveringRevealedBar: true,
            hasAnchoredOverlay: false
        )

        #expect(until == 10.1 + FullscreenBarRuntimeEvaluator.revealDuration)
    }

    @Test func inactivePointerDoesNotExtendRevealWindow() {
        let until = FullscreenBarRuntimeEvaluator.updatedRevealUntil(
            currentRevealUntil: 10.2,
            now: 10.1,
            edgeHover: false,
            hoveringRevealedBar: false,
            hasAnchoredOverlay: false
        )

        #expect(until == 10.2)
        #expect(!FullscreenBarRuntimeEvaluator.isRevealed(now: 10.3, revealUntil: until))
    }

    @Test func detectsEveryConfiguredScreenEdge() {
        let frame = CGRect(x: 100, y: 200, width: 800, height: 600)

        #expect(FullscreenBarRuntimeEvaluator.isPointAtEdge(
            CGPoint(x: 500, y: 800), screenFrame: frame, position: .top
        ))
        #expect(FullscreenBarRuntimeEvaluator.isPointAtEdge(
            CGPoint(x: 500, y: 200), screenFrame: frame, position: .bottom
        ))
        #expect(FullscreenBarRuntimeEvaluator.isPointAtEdge(
            CGPoint(x: 100, y: 500), screenFrame: frame, position: .left
        ))
        #expect(FullscreenBarRuntimeEvaluator.isPointAtEdge(
            CGPoint(x: 900, y: 500), screenFrame: frame, position: .right
        ))
        #expect(!FullscreenBarRuntimeEvaluator.isPointAtEdge(
            CGPoint(x: 500, y: 500), screenFrame: frame, position: .bottom
        ))
    }
}
