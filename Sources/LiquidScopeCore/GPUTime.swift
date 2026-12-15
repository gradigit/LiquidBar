import Foundation
import IOKit

/// Best-effort Apple Silicon counters. A client can have several queues.
/// GPU time can overlap, so never treat it as a fraction of total device load.
struct GPUTime {
    struct Reading {
        let pid: Int32
        let counters: [UInt64]
    }

    private var previous: [UInt64: Reading] = [:]
    private var last = DispatchTime.now().uptimeNanoseconds

    mutating func sample() -> [Int32: Double] {
        let current = Self.read()
        let now = DispatchTime.now().uptimeNanoseconds
        defer { previous = current; last = now }
        return Self.rates(previous, current, elapsed: now &- last)
    }

    static func rates(_ old: [UInt64: Reading], _ current: [UInt64: Reading], elapsed: UInt64) -> [Int32: Double] {
        guard elapsed > 0, elapsed < 10_000_000_000 else { return [:] }
        var totals: [Int32: Double] = [:]
        var invalid = Set<Int32>()
        for (id, prior) in old where current[id]?.pid != prior.pid { invalid.insert(prior.pid) }
        for (id, row) in current {
            guard let prior = old[id], prior.pid == row.pid, prior.counters.count == row.counters.count else {
                invalid.insert(row.pid)
                continue
            }
            for (a, b) in zip(prior.counters, row.counters) {
                guard b >= a else { invalid.insert(row.pid); break }
                totals[row.pid, default: 0] += 100 * Double(b - a) / Double(elapsed)
            }
        }
        return totals.filter { !invalid.contains($0.key) && $0.value <= 100 }
    }

    static func read() -> [UInt64: Reading] {
        var result: [UInt64: Reading] = [:]
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &devices) == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(devices) }
        while true {
            let device = IOIteratorNext(devices)
            guard device != 0 else { break }
            defer { IOObjectRelease(device) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while true {
                let client = IOIteratorNext(clients)
                guard client != 0 else { break }
                defer { IOObjectRelease(client) }
                var id: UInt64 = 0
                guard let rows = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, nil, 0)?
                        .takeRetainedValue() as? [[String: Any]], !rows.isEmpty,
                      let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, nil, 0)?
                        .takeRetainedValue() as? String, creator.hasPrefix("pid "),
                      let pid = Int32(creator.dropFirst(4).prefix(while: \.isNumber)), pid > 0,
                      IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS else { continue }
                let counters = rows.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
                if counters.count == rows.count { result[id] = Reading(pid: pid, counters: counters) }
            }
        }
        return result
    }
}
