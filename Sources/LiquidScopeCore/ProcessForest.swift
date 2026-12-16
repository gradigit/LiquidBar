import Foundation

/// One visible row of the process tree view, in display order.
package struct ForestRow: Sendable {
    /// Subtree totals when the process has readable descendants, otherwise its own values.
    package let sample: Sample
    package let depth: Int
    /// Children shown under this row when expanded (filtered processes are skipped).
    package let visibleChildren: Int
    /// Readable processes a Stop Tree would preview, this process included.
    package let size: Int
    package let expanded: Bool
    /// Topmost process of an agent session along this branch.
    package let sessionRoot: Bool
}

/// Builds the flattened tree in O(n) plus sibling sorts for expanded rows only.
/// Totals always cover the full readable subtree, so they match what Stop Tree targets,
/// even when a filter or search hides some descendants.
package enum ProcessForest {
    private struct Total {
        var cpu = 0.0, cpuKnown = false
        var disk = 0.0, diskKnown = false
        var gpu = 0.0, gpuKnown = false
        var watts = 0.0, wattsKnown = false
        var memory: UInt64 = 0
        var growth: Int64 = 0, growthKnown = false
        var busy: Date?
        var size = 1

        init(_ row: Sample) {
            if let value = row.cpu { cpu = value; cpuKnown = true }
            if let value = row.diskRate { disk = value; diskKnown = true }
            if let value = row.gpuTimePercent { gpu = value; gpuKnown = true }
            if let value = row.watts { watts = value; wattsKnown = true }
            if let value = row.growth { growth = value; growthKnown = true }
            memory = row.memory
            busy = row.lastBusy
        }

        mutating func add(_ other: Total) {
            cpu += other.cpu; cpuKnown = cpuKnown || other.cpuKnown
            disk += other.disk; diskKnown = diskKnown || other.diskKnown
            gpu += other.gpu; gpuKnown = gpuKnown || other.gpuKnown
            watts += other.watts; wattsKnown = wattsKnown || other.wattsKnown
            growth &+= other.growth; growthKnown = growthKnown || other.growthKnown
            memory &+= other.memory
            if let date = other.busy, busy.map({ date > $0 }) ?? true { busy = date }
            size += other.size
        }
    }

    /// - Parameters:
    ///   - visible: rows that pass the current filter and search. Hidden rows still count in totals.
    ///   - names: display names for app bundle processes, keyed by PID.
    ///   - sort: orders sibling indices into the given totals array.
    package static func flatten(_ rows: [Sample], visible: (Sample) -> Bool, expanded: Set<Identity>,
                                expandAll: Bool = false, names: [Int32: String] = [:],
                                sort: (inout [Int], [Sample]) -> Void) -> [ForestRow] {
        let count = rows.count
        guard count > 0 else { return [] }
        var index = [Int32: Int](minimumCapacity: count)
        for (i, row) in rows.enumerated() { index[row.id.pid] = i }
        // Real parent, rejecting recycled PIDs whose process is younger than the child.
        var parent = [Int](repeating: -1, count: count)
        var childCount = [Int](repeating: 0, count: count)
        for i in 0..<count {
            let row = rows[i]
            guard row.parent > 1, let j = index[row.parent], j != i, rows[j].id.birth <= row.id.birth else { continue }
            parent[i] = j
            childCount[j] += 1
        }
        // Compressed child lists: one flat array, no per-node allocation.
        var start = [Int](repeating: 0, count: count + 1)
        for i in 0..<count { start[i + 1] = start[i] + childCount[i] }
        var fill = start
        var children = [Int](repeating: 0, count: start[count])
        for i in 0..<count where parent[i] >= 0 {
            children[fill[parent[i]]] = i
            fill[parent[i]] += 1
        }
        // Pre-order from real roots. Anything unreached sits on a malformed
        // cycle and becomes a root, so every process appears exactly once.
        var order = [Int]()
        order.reserveCapacity(count)
        var reached = [Bool](repeating: false, count: count)
        var stack = [Int]()
        func visit(_ root: Int) {
            stack.append(root)
            reached[root] = true
            while let node = stack.popLast() {
                order.append(node)
                for k in start[node]..<start[node + 1] where !reached[children[k]] {
                    reached[children[k]] = true
                    stack.append(children[k])
                }
            }
        }
        for i in 0..<count where parent[i] < 0 { visit(i) }
        if order.count < count {
            for i in 0..<count where !reached[i] {
                parent[i] = -1
                visit(i)
            }
        }
        var totals = rows.map(Total.init)
        for i in order.reversed() where parent[i] >= 0 { totals[parent[i]].add(totals[i]) }

        let shown = rows.map(visible)
        // Nearest shown ancestor, resolved top-down in pre-order.
        var anchor = [Int](repeating: -1, count: count)
        for i in order {
            let p = parent[i]
            if p >= 0 { anchor[i] = shown[p] ? p : anchor[p] }
        }
        var visibleCount = [Int](repeating: 0, count: count + 1)
        var roots = [Int]()
        for i in order where shown[i] {
            if anchor[i] >= 0 { visibleCount[anchor[i]] += 1 } else { roots.append(i) }
        }
        var visibleStart = [Int](repeating: 0, count: count + 1)
        for i in 0..<count { visibleStart[i + 1] = visibleStart[i] + visibleCount[i] }
        var cursor = visibleStart
        var visibleChildren = [Int](repeating: 0, count: visibleStart[count])
        for i in order where shown[i] && anchor[i] >= 0 {
            visibleChildren[cursor[anchor[i]]] = i
            cursor[anchor[i]] += 1
        }

        // Only shown rows need display values; hidden ones are never read by the sort.
        var display = rows
        for i in 0..<count where shown[i] {
            let row = rows[i]
            let name = names[row.id.pid] ?? row.name
            let total = totals[i]
            guard total.size > 1 || name != row.name else { continue }
            display[i] = Sample(id: row.id, parent: row.parent, name: name, started: row.started,
                                cpu: total.cpuKnown ? total.cpu : nil, memory: total.memory,
                                growth: total.growthKnown ? total.growth : nil,
                                diskRate: total.diskKnown ? total.disk : nil, lastBusy: total.busy,
                                origin: row.origin, conflict: row.conflict, browser: row.browser,
                                gpuTimePercent: total.gpuKnown && total.gpu <= 100 ? total.gpu : nil,
                                watts: total.wattsKnown ? total.watts : nil)
        }

        var result = [ForestRow]()
        result.reserveCapacity(roots.count)
        sort(&roots, display)
        var pending: [(node: Int, depth: Int)] = roots.reversed().map { ($0, 0) }
        var siblings = [Int]()
        while let (node, depth) = pending.popLast() {
            let row = rows[node]
            let kids = visibleStart[node + 1] - visibleStart[node]
            let open = kids > 0 && (expandAll || expanded.contains(row.id))
            let p = parent[node]
            let sessionRoot = row.origin != nil && (p < 0 || rows[p].origin?.session != row.origin?.session)
            result.append(ForestRow(sample: display[node], depth: depth, visibleChildren: kids,
                                    size: totals[node].size, expanded: open, sessionRoot: sessionRoot))
            guard open else { continue }
            siblings.removeAll(keepingCapacity: true)
            siblings.append(contentsOf: visibleChildren[visibleStart[node]..<visibleStart[node + 1]])
            sort(&siblings, display)
            for child in siblings.reversed() { pending.append((child, depth + 1)) }
        }
        return result
    }
}
