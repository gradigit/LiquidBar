import CoreGraphics
import Darwin
import Foundation

// Keep the dictionaries returned by Core Graphics intact. Bridging to
// [[CFString: Any]] eagerly copies every key, even for ID-only lookups.
typealias WindowServerRow = NSDictionary

struct WindowServerSurface: Equatable, Sendable {
    let pid: pid_t
    let windowId: UInt32
    let ownerName: String
    let title: String
    let layer: Int
    let frame: CGRect
    let isOnscreen: Bool

    init(
        pid: pid_t,
        windowId: UInt32,
        frame: CGRect,
        title: String = "",
        ownerName: String = "",
        layer: Int = 0,
        isOnscreen: Bool = false
    ) {
        self.pid = pid
        self.windowId = windowId
        self.ownerName = ownerName
        self.title = title
        self.layer = layer
        self.frame = frame
        self.isOnscreen = isOnscreen
    }

    static func rows(_ options: CGWindowListOption, relativeTo id: CGWindowID = kCGNullWindowID) -> [WindowServerRow]? {
        CGWindowListCopyWindowInfo(options, id) as? [WindowServerRow]
    }

    static func normalLayer(_ dict: WindowServerRow) -> Self? {
        guard (parseInt(dict.object(forKey: kCGWindowLayer)) ?? 0) == 0 else { return nil }
        return Self(dict, layer: 0)
    }

    init?(_ dict: WindowServerRow) {
        self.init(dict, layer: Self.parseInt(dict.object(forKey: kCGWindowLayer)) ?? 0)
    }

    private init?(_ dict: WindowServerRow, layer: Int) {
        guard let pid = Self.parsePid(dict.object(forKey: kCGWindowOwnerPID)),
              let windowId = WindowNumber.parse(dict.object(forKey: kCGWindowNumber)),
              let frame = Self.parseFrame(dict.object(forKey: kCGWindowBounds)) else {
            return nil
        }

        self.pid = pid
        self.windowId = windowId
        ownerName = dict.object(forKey: kCGWindowOwnerName) as? String ?? ""
        title = dict.object(forKey: kCGWindowName) as? String ?? ""
        self.layer = layer
        self.frame = frame
        isOnscreen = Self.parseBool(dict.object(forKey: kCGWindowIsOnscreen)) ?? false
    }

    var bounds: WindowBounds {
        WindowBounds(
            x: frame.origin.x,
            y: frame.origin.y,
            width: frame.width,
            height: frame.height
        )
    }

    static func surfaces(from windowList: [WindowServerRow]) -> [WindowServerSurface] {
        windowList.compactMap(Self.init)
    }

    static func firstNormalWindow(in rows: [WindowServerRow], ownPid: pid_t,
                                  ownWindows: () -> Set<UInt32>) -> Self? {
        var allowed: Set<UInt32>?
        for row in rows {
            guard let surface = normalLayer(row) else { continue }
            if surface.pid == ownPid {
                if allowed == nil { allowed = ownWindows() }
                guard allowed?.contains(surface.windowId) == true else { continue }
            }
            return surface
        }
        return nil
    }

    static func find(_ id: UInt32, in rows: [WindowServerRow]) -> Self? {
        for row in rows where WindowNumber.parse(row.object(forKey: kCGWindowNumber)) == id {
            if let surface = Self(row) { return surface }
        }
        return nil
    }

    static func parsePid(_ value: Any?) -> pid_t? {
        // The normal WindowServer value is already boxed. Keep the signed
        // clamping and unsigned fallback for out-of-range inputs.
        if let number = value as? NSNumber, let pid = pid_t(exactly: number.intValue) { return pid }
        if let pid = value as? Int { return pid_t(clamping: pid) }
        if let pid = value as? Int64 { return pid_t(clamping: pid) }
        if let pid = value as? NSNumber { return pid.int32Value }
        return nil
    }

    static func parseInt(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    static func parseBool(_ value: Any?) -> Bool? {
        if let v = value as? Bool { return v }
        if let v = value as? Int { return v != 0 }
        if let v = value as? NSNumber { return v.boolValue }
        return nil
    }

    static func parseFrame(_ value: Any?) -> CGRect? {
        if let dict = value as? NSDictionary {
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(dict, &rect) else { return nil }
            return rect
        }

        if let dict = value as? [String: Double] {
            return CGRect(
                x: dict["X"] ?? 0,
                y: dict["Y"] ?? 0,
                width: dict["Width"] ?? 0,
                height: dict["Height"] ?? 0
            )
        }

        if let dict = value as? [String: Any] {
            return CGRect(
                x: numericDouble(dict["X"]) ?? 0,
                y: numericDouble(dict["Y"]) ?? 0,
                width: numericDouble(dict["Width"]) ?? 0,
                height: numericDouble(dict["Height"]) ?? 0
            )
        }

        return nil
    }

    private static func numericDouble(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? CGFloat { return Double(value) }
        if let value = value as? Int { return Double(value) }
        if let value = value as? Int64 { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }
}
