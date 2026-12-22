import Testing
@testable import LiquidBar

@Suite("Hover labels")
struct HoverLabelTests {
    @Test func onlyItemsWithoutAPreviewKeepTheirLabel() {
        let previewed: [TaskbarItem] = [
            .window(id: WindowId(1), bundleId: "a", title: "A", appName: "A", isHidden: false, isMinimized: true, screenId: 1),
            .appGroup(bundleId: "a", appName: "A", windowCount: 2, windows: [WindowId(1), WindowId(2)],
                      isHidden: false, isMinimized: false, screenId: 1),
            .tabGroup(id: "t", representativeBundleId: "a", name: "T", emoji: nil, windowCount: 1,
                      isHidden: false, isMinimized: false, screenId: 1),
            .windowOverflow(windows: [WindowId(1)], screenId: 1),
        ]
        let labelled: [TaskbarItem] = [
            .pinnedApp(bundleId: "a", screenId: 1), .launcher(screenId: 1), .customText(id: "cpu", text: "5%"),
        ]
        for item in previewed { #expect(item.hasHoverPreview) }
        for item in labelled { #expect(!item.hasHoverPreview) }
    }
}
