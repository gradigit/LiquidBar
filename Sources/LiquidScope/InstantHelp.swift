import AppKit
import SwiftUI

/// Hover tips that appear at once and vanish without a fade, for SwiftUI views.
/// Nested tips work: the innermost view the pointer is over wins.
@MainActor
final class HoverTips {
    static let shared = HoverTips()

    private var stack: [(id: UUID, text: String)] = []
    private var monitor: Any?
    /// After a click, a key press or a scroll, the tip stays hidden until the
    /// pointer enters another view.
    private var dismissed = false

    func enter(_ id: UUID, _ text: String) {
        installMonitor()
        stack.removeAll { $0.id == id }
        stack.append((id, text))
        dismissed = false
        TipPanel.shared.show(text)
    }

    func update(_ id: UUID, _ text: String) {
        guard let index = stack.firstIndex(where: { $0.id == id }) else { return }
        stack[index].text = text
        if index == stack.count - 1, !dismissed { TipPanel.shared.update(text) }
    }

    func exit(_ id: UUID) {
        let wasTop = stack.last?.id == id
        stack.removeAll { $0.id == id }
        guard wasTop else { return }
        if let top = stack.last, !dismissed {
            TipPanel.shared.show(top.text)
        } else {
            TipPanel.shared.hide()
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]
        ) { event in
            MainActor.assumeIsolated {
                HoverTips.shared.dismissed = true
                TipPanel.shared.hide()
            }
            return event
        }
    }
}

private struct InstantHelp: ViewModifier {
    let text: String
    @State private var id = UUID()
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                inside = hovering
                if hovering { HoverTips.shared.enter(id, text) } else { HoverTips.shared.exit(id) }
            }
            .onChange(of: text) { _, now in
                if inside { HoverTips.shared.update(id, now) }
            }
            .onDisappear {
                if inside { HoverTips.shared.exit(id) }
                inside = false
            }
            .accessibilityHint(text)
    }
}

extension View {
    /// Like `help(_:)`, but the tip appears the moment the pointer arrives and
    /// disappears the moment it leaves.
    func instantHelp(_ text: String) -> some View {
        modifier(InstantHelp(text: text))
    }
}
