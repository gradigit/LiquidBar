import CoreServices
import Foundation
import Synchronization

/// Codex records the account's current rate limits in each session's rollout file
/// on every turn. Reading the newest record keeps the indicator current without
/// starting `codex app-server`. FSEvents wakes us only when Codex writes.
final class CodexRolloutWatcher: @unchecked Sendable {
    typealias Handler = @MainActor (AIUsageSnapshot) -> Void

    private let sessionsDirectory: URL
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.gradigit.LiquidBar.codex-rollout", qos: .utility)
    private static let queueKey = DispatchSpecificKey<Bool>()
    private var stream: FSEventStreamRef?

    /// Enough for several turns of tool output after the last rate-limit record.
    nonisolated static let tailBytes = 256 * 1024

    init(sessionsDirectory: URL = CodexRolloutWatcher.defaultSessionsDirectory, handler: @escaping Handler) {
        self.sessionsDirectory = sessionsDirectory
        self.handler = handler
        queue.setSpecific(key: Self.queueKey, value: true)
    }

    deinit { stop() }

    static var defaultSessionsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<CodexRolloutWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handle(Array(list.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagIgnoreSelf)
        guard let created = FSEventStreamCreate(
            nil, callback, &context, [sessionsDirectory.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags
        ) else { return }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        // Pick up the newest turn written before LiquidBar started.
        queue.async { [weak self] in
            guard let self, let newest = Self.newestRollout(in: self.sessionsDirectory) else { return }
            self.read(newest)
        }
    }

    /// Waits for a callback already running on `queue`, so none can touch this
    /// watcher after its owner releases it.
    func stop() {
        guard let stream else { return }
        self.stream = nil
        let teardown = {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        // Already on the queue (a final release inside a callback): no callback can
        // be running concurrently, and waiting on the queue would deadlock.
        if DispatchQueue.getSpecific(key: Self.queueKey) == true { teardown() } else { queue.sync(execute: teardown) }
    }

    private func handle(_ paths: [String]) {
        let rollouts = paths.filter { $0.hasSuffix(".jsonl") && ($0 as NSString).lastPathComponent.hasPrefix("rollout-") }
        let newest = rollouts.max { Self.modified($0) < Self.modified($1) }
        guard let newest else { return }
        read(URL(fileURLWithPath: newest))
    }

    private func read(_ url: URL) {
        guard let snapshot = Self.latestSnapshot(in: url) else { return }
        let handler = handler
        DispatchQueue.main.async { MainActor.assumeIsolated { handler(snapshot) } }
    }

    private static func modified(_ path: String) -> TimeInterval {
        var info = stat()
        guard stat(path, &info) == 0 else { return 0 }
        return TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
    }

    /// Sessions are stored as sessions/YYYY/MM/DD/rollout-*.jsonl. Only the newest day matters.
    static func newestRollout(in sessions: URL) -> URL? {
        let fm = FileManager.default
        func newestChild(_ url: URL) -> URL? {
            ((try? fm.contentsOfDirectory(atPath: url.path)) ?? [])
                .filter { $0.allSatisfy(\.isNumber) }.max().map { url.appendingPathComponent($0) }
        }
        guard let year = newestChild(sessions), let month = newestChild(year), let day = newestChild(month) else {
            return nil
        }
        let files = ((try? fm.contentsOfDirectory(atPath: day.path)) ?? [])
            .filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }
            .map { day.appendingPathComponent($0) }
        return files.max { modified($0.path) < modified($1.path) }
    }

    static func latestSnapshot(in url: URL) -> AIUsageSnapshot? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return nil }
        return latestSnapshot(inTail: data)
    }

    private struct Record: Decodable {
        struct Payload: Decodable {
            struct Limits: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double
                    let windowMinutes: Int
                    let resetsAt: Double?
                }
                let primary: Window?
                let secondary: Window?
            }
            let type: String
            let rateLimits: Limits?
        }
        let timestamp: String
        let payload: Payload
    }

    // ISO8601DateFormatter builds its parser lazily. Keep one configured
    // instance, including when more than one watcher reads concurrently.
    private static let timestamps = Mutex({
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }())

    /// Newest complete `token_count` record with rate limits in a chunk of JSON lines.
    static func latestSnapshot(inTail data: Data) -> AIUsageSnapshot? {
        let marker = Data("\"rate_limits\"".utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // Find candidates backwards, instead of splitting every line of a
        // 256 KiB tail. The marker can also occur in unrelated JSON or
        // an incomplete write. Validate the entire line, then skip it.
        let newline = Data([10])
        var end = data.endIndex
        while let markerRange = data.range(of: marker, options: .backwards, in: data.startIndex..<end) {
            let start = data.range(of: newline, options: .backwards,
                                   in: data.startIndex..<markerRange.lowerBound)?.upperBound ?? data.startIndex
            let stop = data.range(of: newline, in: markerRange.upperBound..<end)?.lowerBound ?? end
            end = start
            guard let record = try? decoder.decode(Record.self, from: data[start..<stop]),
                  record.payload.type == "token_count", let limits = record.payload.rateLimits,
                  let fetchedAt = timestamps.withLock({ $0.date(from: record.timestamp) }) else { continue }
            let windows = [limits.primary, limits.secondary].compactMap { $0 }.compactMap { window -> AIUsageWindow? in
                guard window.usedPercent.isFinite, window.windowMinutes > 0 else { return nil }
                let reset = window.resetsAt.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                return AIUsageWindow(usedPercent: window.usedPercent.clamped(to: 0...100),
                                     durationMinutes: window.windowMinutes, resetsAt: reset)
            }
            guard !windows.isEmpty else { continue }
            return AIUsageSnapshot(
                service: .codex,
                fiveHour: windows.first { $0.durationMinutes == 300 },
                weekly: windows.first { $0.durationMinutes == 10_080 },
                other: windows.filter { $0.durationMinutes != 300 && $0.durationMinutes != 10_080 }
                    .max { $0.durationMinutes < $1.durationMinutes },
                fetchedAt: fetchedAt
            )
        }
        return nil
    }
}
