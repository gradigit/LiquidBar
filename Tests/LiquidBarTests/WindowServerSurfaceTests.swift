import CoreGraphics
import Foundation
import Testing
@testable import LiquidBar

@Suite("WindowServerSurface")
struct WindowServerSurfaceTests {
    @MainActor @Test func frontmostSkipsOwnPanelsMalformedRowsAndOffscreenFallbacks() {
        let manager = WindowManager()
        func row(_ id: Int, pid: Int32 = 42, layer: Int = 0, visible: Bool = true) -> WindowServerRow {
            [kCGWindowOwnerPID: pid, kCGWindowNumber: id, kCGWindowLayer: layer,
             kCGWindowIsOnscreen: visible,
             kCGWindowBounds: ["X": 0.0, "Y": 0.0, "Width": 800.0, "Height": 600.0]]
        }
        let rows: [WindowServerRow] = [row(1, layer: 2), row(2, pid: ProcessInfo.processInfo.processIdentifier),
                    [kCGWindowNumber: 3], row(4, visible: false), row(5), row(6)]
        #expect(manager.frontmostWindowId(in: rows, usingAllFallback: true) == 5)
        #expect(manager.frontmostWindowId(in: rows, usingAllFallback: false) == 4)
    }

    @Test func parsesCommonCGWindowDictionaryTypes() throws {
        let dict: WindowServerRow = [
            kCGWindowOwnerPID as CFString: NSNumber(value: 42),
            kCGWindowNumber as CFString: NSNumber(value: 1001),
            kCGWindowOwnerName as CFString: "Firefox",
            kCGWindowName as CFString: "Bybit API",
            kCGWindowLayer as CFString: NSNumber(value: 0),
            kCGWindowIsOnscreen as CFString: NSNumber(value: true),
            kCGWindowBounds as CFString: [
                "X": 10.0,
                "Y": 20.0,
                "Width": 300.0,
                "Height": 200.0,
            ],
        ]

        let surface = try #require(WindowServerSurface(dict))

        #expect(surface.pid == 42)
        #expect(surface.windowId == 1001)
        #expect(surface.ownerName == "Firefox")
        #expect(surface.title == "Bybit API")
        #expect(surface.layer == 0)
        #expect(surface.isOnscreen)
        #expect(surface.frame == CGRect(x: 10, y: 20, width: 300, height: 200))
        #expect(surface.bounds.width == 300)
    }

    @Test func parsesCoreGraphicsBoundsDictionary() throws {
        let cgBounds = try #require(CGRectCreateDictionaryRepresentation(
            CGRect(x: 1, y: 2, width: 640, height: 480)
        ) as NSDictionary?)
        let dict: WindowServerRow = [
            kCGWindowOwnerPID as CFString: Int32(7),
            kCGWindowNumber as CFString: UInt32(8),
            kCGWindowBounds as CFString: cgBounds,
        ]

        let surface = try #require(WindowServerSurface(dict))

        #expect(surface.pid == 7)
        #expect(surface.windowId == 8)
        #expect(surface.frame == CGRect(x: 1, y: 2, width: 640, height: 480))
        #expect(surface.layer == 0)
        #expect(!surface.isOnscreen)
    }

    @Test func rejectsSurfacesWithoutIdentityOrBounds() {
        let missingWindowId: WindowServerRow = [
            kCGWindowOwnerPID as CFString: Int32(7),
            kCGWindowBounds as CFString: ["X": 0.0, "Y": 0.0, "Width": 1.0, "Height": 1.0],
        ]
        let missingBounds: WindowServerRow = [
            kCGWindowOwnerPID as CFString: Int32(7),
            kCGWindowNumber as CFString: UInt32(8),
        ]

        #expect(WindowServerSurface(missingWindowId) == nil)
        #expect(WindowServerSurface(missingBounds) == nil)
    }
}
