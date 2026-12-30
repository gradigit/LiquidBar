import AppKit
import Testing
@testable import LiquidBar

@Suite
struct LiquidBarPanelCollectionBehaviorTests {
    @Test func taskbarDoesNotOptIntoFullscreenAuxiliarySpaces() {
        let taskbar = LiquidBarPanel.taskbarCollectionBehavior()
        let cornerFill = LiquidBarPanel.cornerFillCollectionBehavior()

        #expect(taskbar.contains(.canJoinAllSpaces))
        #expect(taskbar.contains(.stationary))
        #expect(taskbar.contains(.ignoresCycle))
        #expect(!taskbar.contains(.canJoinAllApplications))
        #expect(!taskbar.contains(.fullScreenAuxiliary))
        #expect(cornerFill == taskbar)
    }

    @Test func taskbarCanOptIntoFullscreenAuxiliarySpaces() {
        let taskbar = LiquidBarPanel.taskbarCollectionBehavior(showInFullscreen: true)
        let cornerFill = LiquidBarPanel.cornerFillCollectionBehavior(showInFullscreen: true)

        #expect(taskbar.contains(.canJoinAllSpaces))
        #expect(taskbar.contains(.stationary))
        #expect(taskbar.contains(.ignoresCycle))
        #expect(taskbar.contains(.canJoinAllApplications))
        #expect(taskbar.contains(.fullScreenAuxiliary))
        #expect(cornerFill == taskbar)
    }

    @Test func barsStayAboveWindowsAndBelowFloatingPanelsAndMenus() {
        let level = LiquidBarPanel.panelWindowLevel()
        #expect(level > .normal)
        #expect(level < .floating)
        #expect(level < .popUpMenu)
    }

    @Test func barsBesideAVisibleDockStayAboveIt() {
        let level = LiquidBarPanel.panelWindowLevel(besideVisibleDock: true)
        #expect(level.rawValue > Int(CGWindowLevelForKey(.dockWindow)))
        #expect(level < .mainMenu)

        let screen = NSRect(x: 100, y: 50, width: 1440, height: 900)
        func dock(_ position: Position, _ visible: NSRect) -> Bool {
            LiquidBarPanel.hasVisibleDock(at: position, screenFrame: screen, visibleFrame: visible)
        }
        let bottomDock = NSRect(x: 100, y: 120, width: 1440, height: 800)
        #expect(dock(.bottom, bottomDock))
        #expect(!dock(.left, bottomDock) && !dock(.right, bottomDock) && !dock(.top, bottomDock))
        #expect(dock(.left, NSRect(x: 170, y: 50, width: 1370, height: 870)))
        #expect(dock(.right, NSRect(x: 100, y: 50, width: 1370, height: 870)))
        #expect(!dock(.bottom, NSRect(x: 100, y: 54, width: 1440, height: 866)), "auto-hidden Dock")
    }

    @MainActor
    @Test func fullscreenPolicySurvivesPanelPositionUpdates() throws {
        let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
        let panel = LiquidBarPanel(
            screen: screen,
            displayId: 1,
            barHeight: 32,
            position: .bottom,
            barStyle: .flush,
            theme: .system,
            glassStyle: .publicRegular,
            showInFullscreen: true
        )
        defer {
            panel.cleanup()
            panel.close()
        }

        panel.updatePosition(
            screen: screen,
            barHeight: 32,
            position: .right,
            barStyle: .flush,
            theme: .system
        )

        #expect(panel.level < .mainMenu)
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func flushBarsUseBorderlessHostForEveryPosition() {
        for position in [Position.top, .bottom, .left, .right] {
            let style = LiquidBarPanel.panelStyleMask(position: position, barStyle: .flush)
            #expect(style == [.nonactivatingPanel])
            #expect(style.contains(.nonactivatingPanel))
            #expect(!style.contains(.titled))
            #expect(!style.contains(.fullSizeContentView))
        }
    }

    @Test func floatingBarsKeepTitledHostForGlassCompatibility() {
        let style = LiquidBarPanel.panelStyleMask(position: .bottom, barStyle: .floating)

        #expect(style.contains(.titled))
        #expect(style.contains(.fullSizeContentView))
        #expect(style.contains(.nonactivatingPanel))
    }

    @Test func borderlessBottomFlushDoesNotOverscanOuterDesktopEdges() {
        let geometry = LiquidBarPanel.computeGeometry(
            screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 870),
            globalFrame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            barHeight: 32,
            position: .bottom,
            barStyle: .flush
        )

        #expect(geometry.frame == NSRect(x: 0, y: 0, width: 1440, height: 32))
        #expect(geometry.contentInsetLeft == 0)
        #expect(geometry.contentInsetRight == 0)
    }

    @Test func borderlessTopFlushUsesVisibleTopWithoutHorizontalOverscan() {
        let geometry = LiquidBarPanel.computeGeometry(
            screenFrame: NSRect(x: -1440, y: 0, width: 1440, height: 900),
            visibleFrame: NSRect(x: -1440, y: 0, width: 1440, height: 870),
            globalFrame: NSRect(x: -1440, y: 0, width: 2880, height: 900),
            barHeight: 32,
            position: .top,
            barStyle: .flush
        )

        #expect(geometry.frame == NSRect(x: -1440, y: 838, width: 1440, height: 32))
        #expect(geometry.contentInsetLeft == 0)
        #expect(geometry.contentInsetRight == 0)
    }
}
