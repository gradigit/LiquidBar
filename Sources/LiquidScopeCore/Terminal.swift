import Darwin

/// A process and its ancestors, each with its controlling TTY. The chain
/// continues past processes of other users, such as the root-owned `login`
/// that terminals start shells with, which the per-user inventory never lists.
package struct TerminalLocation: Sendable, Equatable {
    package struct Link: Sendable, Equatable {
        package let pid: Int32
        package let tty: String?
    }
    /// The process itself first, then its parent, up to but excluding launchd.
    package let chain: [Link]
    package var tty: String? { chain.first?.tty }
    package var ancestors: [Int32] { chain.dropFirst().map(\.pid) }

    /// The TTY of the tab that `host` (a terminal app in the chain) opened:
    /// its direct child's terminal. Agents that host their own pseudo
    /// terminals below that tab still resolve to the visible tab.
    package func tty(below host: Int32) -> String? {
        guard let index = chain.firstIndex(where: { $0.pid == host }), index > 0 else { return nil }
        return chain[index - 1].tty
    }
}

package enum TerminalLookup {
    private static func info(_ pid: Int32) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var entry = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &entry, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.stride,
              entry.kp_proc.p_pid == pid else { return nil }
        return entry
    }

    /// Device path such as `/dev/ttys003`, or nil without a controlling terminal.
    static func path(_ device: dev_t) -> String? {
        guard device != -1, let name = devname(device, S_IFCHR) else { return nil }
        let text = String(cString: name)
        guard text.hasPrefix("tty"), text.utf8.count <= 32 else { return nil }
        return "/dev/" + text
    }

    package static func locate(_ id: Identity) -> TerminalLocation? {
        guard Reading.read(id.pid)?.id == id, let entry = info(id.pid) else { return nil }
        var chain = [TerminalLocation.Link(pid: id.pid, tty: path(entry.kp_eproc.e_tdev))]
        var parent = entry.kp_eproc.e_ppid
        while parent > 1, chain.count < 64, !chain.contains(where: { $0.pid == parent }) {
            guard let next = info(parent) else { break }
            chain.append(.init(pid: parent, tty: path(next.kp_eproc.e_tdev)))
            parent = next.kp_eproc.e_ppid
        }
        // A recycled PID would carry a different birth time.
        guard Reading.read(id.pid)?.id == id else { return nil }
        return TerminalLocation(chain: chain)
    }
}
