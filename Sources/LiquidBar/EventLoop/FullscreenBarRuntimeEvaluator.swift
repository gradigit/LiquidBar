import CoreGraphics
import Foundation

enum FullscreenBarRuntimeEvaluator {
    static let revealDuration: CFAbsoluteTime = 0.70
    static let edgeInset: CGFloat = 2.0

    static func updatedRevealUntil(
        currentRevealUntil: CFAbsoluteTime,
        now: CFAbsoluteTime,
        edgeHover: Bool,
        hoveringRevealedBar: Bool,
        hasAnchoredOverlay: Bool
    ) -> CFAbsoluteTime {
        guard edgeHover || hoveringRevealedBar || hasAnchoredOverlay else {
            return currentRevealUntil
        }
        return max(currentRevealUntil, now + revealDuration)
    }

    static func isRevealed(now: CFAbsoluteTime, revealUntil: CFAbsoluteTime) -> Bool {
        now <= revealUntil
    }

    static func isPointAtEdge(
        _ point: CGPoint,
        screenFrame: CGRect,
        position: Position,
        inset: CGFloat = edgeInset
    ) -> Bool {
        guard screenFrame.insetBy(dx: -1, dy: -1).contains(point) else { return false }

        switch position {
        case .top:
            return point.y >= screenFrame.maxY - inset
        case .bottom:
            return point.y <= screenFrame.minY + inset
        case .left:
            return point.x <= screenFrame.minX + inset
        case .right:
            return point.x >= screenFrame.maxX - inset
        }
    }
}
