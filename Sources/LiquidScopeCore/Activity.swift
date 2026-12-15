import Darwin

/// Runs only for the expanded activity strip, on the inspector's existing cadence.
struct Activity {
    var previous: [UInt32] = []
    var network: [UInt16: Traffic] = [:]
    struct Traffic {
        let received: UInt64
        let sent: UInt64
    }

    mutating func cores() -> [Double?] {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var count: natural_t = 0
        var length: mach_msg_type_number_t = 0
        var data: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &data, &length) == KERN_SUCCESS,
              let data else { previous = []; return [] }
        defer {
            vm_deallocate(mach_task_self_, UInt(bitPattern: data), UInt(length) * UInt(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        guard Int(length) == Int(count) * stride else { previous = []; return [] }
        let current = UnsafeBufferPointer(start: data, count: Int(length)).map { UInt32(bitPattern: $0) }
        defer { previous = current }
        guard current.count == previous.count else { return [] }
        return (0..<Int(count)).map { index -> Double? in
            let offset = index * stride
            var total: UInt64 = 0
            for i in offset..<(offset + stride) { total += UInt64(current[i] &- previous[i]) }
            let idle = offset + Int(CPU_STATE_IDLE)
            return total == 0 ? nil : 100 * (1 - Double(current[idle] &- previous[idle]) / Double(total))
        }
    }

    // Count physical en interfaces only. Adding tunnels would double count VPN traffic.
    mutating func rates(seconds: Double) -> (Double, Double)? {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var bytes = 0
        var current: [UInt16: Traffic] = [:]
        defer { network = current }
        guard sysctl(&query, 6, nil, &bytes, nil, 0) == 0, bytes > 0, bytes < 1048576 else { return nil }
        var buffer = [UInt8](repeating: 0, count: bytes)
        guard sysctl(&query, 6, &buffer, &bytes, nil, 0) == 0 else { return nil }
        buffer.withUnsafeBytes { raw in
            var i = 0
            var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            while bytes - i >= MemoryLayout<if_msghdr>.size {
                let header = raw.loadUnaligned(fromByteOffset: i, as: if_msghdr.self)
                let size = Int(header.ifm_msglen)
                guard size > 0, size <= bytes - i else { break }
                defer { i += size }
                guard Int32(header.ifm_type) == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size,
                      if_indextoname(UInt32(header.ifm_index), &name) != nil,
                      name[0] == 101, name[1] == 110, (48...57).contains(name[2]) else { continue }
                let info = raw.loadUnaligned(fromByteOffset: i, as: if_msghdr2.self).ifm_data
                current[header.ifm_index] = Traffic(received: info.ifi_ibytes, sent: info.ifi_obytes)
            }
        }
        return Self.delta(network, current, seconds: seconds)
    }

    static func delta(_ old: [UInt16: Traffic], _ new: [UInt16: Traffic], seconds: Double) -> (Double, Double)? {
        guard seconds > 0, seconds < 10, !new.isEmpty, old.count == new.count else { return nil }
        var down = 0.0, up = 0.0
        for (key, value) in new {
            guard let before = old[key], value.received >= before.received, value.sent >= before.sent else { return nil }
            down += Double(value.received - before.received)
            up += Double(value.sent - before.sent)
        }
        return (down / seconds, up / seconds)
    }
}
