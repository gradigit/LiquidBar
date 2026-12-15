import Foundation
#if !SCOPE_UI_CHECK
import LiquidScopeCore
#endif

extension Sample {
    var sessionText: String { conflict ? "Conflicting IDs" : origin?.displayName ?? "" }
}

enum ProcessColumn: String, CaseIterable {
    case name = "Process", pid = "PID", cpu = "CPU", gpu = "GPU time", memory = "Memory"
    case disk = "Disk I/O", session = "Session", activity = "Activity"

    var numeric: Bool { self == .cpu || self == .gpu || self == .memory || self == .disk || self == .pid }

    func sort(_ indices: inout [Int], source: [Sample], direction: SortOrder) {
        let ascending = direction == .forward
        func compare<T: Comparable>(_ a: T, _ b: T, _ lhs: Int, _ rhs: Int) -> Bool {
            if a == b { return source[lhs].id.pid < source[rhs].id.pid }
            return ascending ? a < b : a > b
        }
        func numeric(_ a: Double?, _ b: Double?, _ lhs: Int, _ rhs: Int) -> Bool {
            if (a == nil) != (b == nil) { return b == nil }
            return compare(a ?? 0, b ?? 0, lhs, rhs)
        }
        switch self {
        case .cpu: indices.sort { numeric(source[$0].cpu, source[$1].cpu, $0, $1) }
        case .gpu: indices.sort { numeric(source[$0].gpuTimePercent, source[$1].gpuTimePercent, $0, $1) }
        case .memory: indices.sort { compare(source[$0].memory, source[$1].memory, $0, $1) }
        case .disk: indices.sort { numeric(source[$0].diskRate, source[$1].diskRate, $0, $1) }
        case .pid: indices.sort { compare(source[$0].id.pid, source[$1].id.pid, $0, $1) }
        case .session where source.first?.appProcessCount != nil:
            indices.sort { compare(source[$0].appProcessCount ?? 0, source[$1].appProcessCount ?? 0, $0, $1) }
        case .name, .session, .activity:
            // Key only the rows being ordered: tree mode sorts small sibling
            // groups against the whole snapshot.
            var keyed = indices.map { index -> (Int, String) in
                let row = source[index]
                let key = switch self {
                case .name: row.name.lowercased()
                case .session: row.sessionText.lowercased()
                default: row.activity
                }
                return (index, key)
            }
            keyed.sort {
                if $0.1.isEmpty != $1.1.isEmpty { return $1.1.isEmpty }
                return compare($0.1, $1.1, $0.0, $1.0)
            }
            indices = keyed.map(\.0)
        }
    }
}
