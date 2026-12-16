import Darwin

package struct ListeningPort: Sendable, Hashable {
    package let port: UInt16
    package let pid: Int32
    /// Bound to loopback only, so other devices cannot reach it.
    package let local: Bool
}

package enum ListeningPorts {
    /// TCP ports in the LISTEN state held by these processes. Reads socket
    /// metadata from the kernel only, never any traffic.
    package static func read(_ pids: [Int32]) -> [ListeningPort] {
        var result = Set<ListeningPort>()
        let stride = MemoryLayout<proc_fdinfo>.stride
        var buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
        for pid in pids.prefix(1024) where pid > 1 {
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            let count = min(Int(needed) / stride + 32, 65536)
            if count > buffer.count { buffer = Array(repeating: proc_fdinfo(), count: count) }
            let bytes = buffer.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32(clamping: $0.count))
            }
            guard bytes > 0 else { continue }
            for fd in buffer.prefix(min(Int(bytes) / stride, buffer.count)) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let size = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                      info.psi.soi_kind == Int32(SOCKINFO_TCP),
                      info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
                let endpoint = info.psi.soi_proto.pri_tcp.tcpsi_ini
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: endpoint.insi_lport))
                guard port > 0 else { continue }
                result.insert(ListeningPort(port: port, pid: pid, local: loopback(endpoint)))
            }
        }
        return result.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    private static func loopback(_ endpoint: in_sockinfo) -> Bool {
        if endpoint.insi_vflag & UInt8(INI_IPV4) != 0 && endpoint.insi_vflag & UInt8(INI_IPV6) == 0 {
            let address = UInt32(bigEndian: endpoint.insi_laddr.ina_46.i46a_addr4.s_addr)
            return address >> 24 == 127
        }
        var address = endpoint.insi_laddr.ina_6
        return withUnsafeBytes(of: &address) { bytes in
            bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
        }
    }
}
