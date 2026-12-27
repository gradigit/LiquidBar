import AppKit
import Darwin
import Foundation

enum AIUsageService: String, Codable, CaseIterable, Sendable {
    case codex
    case claude

    var metric: SystemIndicatorMetric {
        switch self {
        case .codex: .codex
        case .claude: .claude
        }
    }

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    var appBundleIdentifier: String {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        }
    }
}

struct AIUsageWindow: Codable, Equatable, Sendable {
    var usedPercent: Double
    var durationMinutes: Int
    var resetsAt: Date?

    var remainingPercent: Double {
        100 - usedPercent.clamped(to: 0...100)
    }

    /// A window whose reset time has passed is back to full quota. Weekly limits keep
    /// their weekly cadence. Shorter windows start again with the next request, so their
    /// next reset is unknown until the service reports it.
    func rolledOver(at now: Date) -> AIUsageWindow {
        guard let reset = resetsAt, reset <= now else { return self }
        var copy = self
        copy.usedPercent = 0
        if durationMinutes >= 10_080 {
            let period = TimeInterval(durationMinutes * 60)
            let elapsed = (now.timeIntervalSince(reset) / period).rounded(.down) + 1
            copy.resetsAt = reset.addingTimeInterval(elapsed * period)
        } else {
            copy.resetsAt = nil
        }
        return copy
    }
}

struct AIUsageSnapshot: Codable, Equatable, Sendable {
    var service: AIUsageService
    var fiveHour: AIUsageWindow?
    var weekly: AIUsageWindow?
    var other: AIUsageWindow? = nil
    var fetchedAt: Date
    var profileLabel: String? = nil

    var displayWindow: AIUsageWindow? {
        weekly ?? fiveHour ?? other
    }

    /// Readings older than this may belong to a plan or account that no longer applies.
    static let maximumAge: TimeInterval = 14 * 24 * 60 * 60

    func isUsable(at date: Date) -> Bool {
        displayWindow != nil && date.timeIntervalSince(fetchedAt) <= Self.maximumAge
    }

    /// The reading as of `now`, with every elapsed window reset to full quota.
    func current(at now: Date) -> AIUsageSnapshot {
        var copy = self
        copy.fiveHour = fiveHour?.rolledOver(at: now)
        copy.weekly = weekly?.rolledOver(at: now)
        copy.other = other?.rolledOver(at: now)
        return copy
    }

    /// The next moment a window resets, after which the display must refresh.
    func nextReset(after now: Date) -> Date? {
        [fiveHour, weekly, other].compactMap { $0?.resetsAt }.filter { $0 > now }.min()
    }

    /// Same usage data, ignoring when it was fetched. `fetchedAt` changes on every
    /// Claude status-line refresh, so plain `==` would treat each refresh as a change.
    static func sameUsage(_ lhs: AIUsageSnapshot?, _ rhs: AIUsageSnapshot?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.service == rhs.service
                && lhs.fiveHour == rhs.fiveHour
                && lhs.weekly == rhs.weekly
                && lhs.other == rhs.other
                && lhs.profileLabel == rhs.profileLabel
        default:
            return false
        }
    }
}

enum ClaudeStatusLineUsageParser {
    private struct StatusLinePayload: Decodable {
        struct RateLimits: Decodable {
            struct Window: Decodable {
                let usedPercentage: Double?
                let resetsAt: Double?
            }

            let fiveHour: Window?
            let sevenDay: Window?
        }

        let rateLimits: RateLimits?
    }

    static func parse(_ data: Data, now: Date = Date()) throws -> AIUsageSnapshot? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = try decoder.decode(StatusLinePayload.self, from: data)
        guard let limits = payload.rateLimits else { return nil }

        let fiveHour = makeWindow(limits.fiveHour, durationMinutes: 300)
        let weekly = makeWindow(limits.sevenDay, durationMinutes: 10_080)
        guard fiveHour != nil || weekly != nil else { return nil }
        return AIUsageSnapshot(service: .claude, fiveHour: fiveHour, weekly: weekly, fetchedAt: now)
    }

    private static func makeWindow(
        _ source: StatusLinePayload.RateLimits.Window?,
        durationMinutes: Int
    ) -> AIUsageWindow? {
        guard let used = source?.usedPercentage, used.isFinite else { return nil }
        let reset = source?.resetsAt.flatMap { value -> Date? in
            guard value.isFinite, value > 0 else { return nil }
            return Date(timeIntervalSince1970: value)
        }
        return AIUsageWindow(
            usedPercent: used.clamped(to: 0...100),
            durationMinutes: durationMinutes,
            resetsAt: reset
        )
    }
}

enum CodexRateLimitUsageParser {
    private struct Envelope: Decodable {
        struct Result: Decodable {
            struct RateLimits: Decodable {
                struct Window: Decodable {
                    let usedPercent: Double
                    let windowDurationMins: Int
                    let resetsAt: Double?
                }

                let primary: Window?
                let secondary: Window?
            }

            let rateLimits: RateLimits?
        }

        let id: Int?
        let result: Result?
    }

    static func parseResponseLine(_ data: Data, now: Date = Date()) throws -> AIUsageSnapshot? {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.id == 2, let limits = envelope.result?.rateLimits else { return nil }
        let windows = [limits.primary, limits.secondary].compactMap { $0 }.compactMap(makeWindow)
        guard !windows.isEmpty else { return nil }

        let weekly = windows.first(where: { $0.durationMinutes == 10_080 })
        let fiveHour = windows.first(where: { $0.durationMinutes == 300 })
        let other = windows
            .filter { $0.durationMinutes != 10_080 && $0.durationMinutes != 300 }
            .max(by: { $0.durationMinutes < $1.durationMinutes })
        return AIUsageSnapshot(
            service: .codex,
            fiveHour: fiveHour,
            weekly: weekly,
            other: other,
            fetchedAt: now
        )
    }

    private static func makeWindow(_ source: Envelope.Result.RateLimits.Window) -> AIUsageWindow? {
        guard source.usedPercent.isFinite, source.windowDurationMins > 0 else { return nil }
        let reset = source.resetsAt.flatMap { value -> Date? in
            guard value.isFinite, value > 0 else { return nil }
            return Date(timeIntervalSince1970: value)
        }
        return AIUsageWindow(
            usedPercent: source.usedPercent.clamped(to: 0...100),
            durationMinutes: source.windowDurationMins,
            resetsAt: reset
        )
    }
}

enum CodexAccountState: Equatable, Sendable {
    case signedIn
    case signedOut
    case unknown
}

enum CodexAccountStateParser {
    private struct Envelope: Decodable {
        struct Result: Decodable {
            struct Account: Decodable {
                let type: String
            }

            let account: Account?
        }

        let id: Int?
        let result: Result?
    }

    static func parseResponseLine(_ data: Data) throws -> CodexAccountState? {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.id == 3 else { return nil }
        guard let result = envelope.result else { return .unknown }
        return result.account == nil ? .signedOut : .signedIn
    }
}

enum AIUsageCache {
    nonisolated static let didChangeNotification = Notification.Name("com.gradigit.LiquidBar.aiUsageDidChange")

    static func cacheURL(for service: AIUsageService, directory: URL = Config.configDirectory) -> URL {
        directory.appendingPathComponent("ai-usage-\(service.rawValue).json")
    }

    static func read(
        service: AIUsageService,
        directory: URL = Config.configDirectory,
        maxAge: TimeInterval? = nil,
        now: Date = Date()
    ) -> AIUsageSnapshot? {
        let url = cacheURL(for: service, directory: directory)
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(AIUsageSnapshot.self, from: data),
              snapshot.service == service,
              snapshot.isUsable(at: now) else {
            return nil
        }
        if let maxAge, now.timeIntervalSince(snapshot.fetchedAt) > maxAge {
            return nil
        }
        return snapshot.current(at: now)
    }

    static func write(_ snapshot: AIUsageSnapshot, directory: URL = Config.configDirectory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        let url = cacheURL(for: snapshot.service, directory: directory)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func remove(service: AIUsageService, directory: URL = Config.configDirectory) {
        try? FileManager.default.removeItem(at: cacheURL(for: service, directory: directory))
    }
}

enum CodexAppServerError: LocalizedError {
    case executableNotFound
    case launchFailed(String)
    case timedOut
    case notAuthenticated
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .executableNotFound: "Codex CLI was not found"
        case .launchFailed(let message): "Codex app-server failed to launch: \(message)"
        case .timedOut: "Codex app-server timed out"
        case .notAuthenticated: "Codex is not signed in"
        case .invalidResponse: "Codex app-server returned no rate-limit data"
        }
    }
}

final class CodexAppServerClient: @unchecked Sendable {
    private let timeout: TimeInterval
    private let workQueue = DispatchQueue(label: "com.gradigit.LiquidBar.codex-usage", qos: .utility)

    init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    func readUsage(home: URL? = nil) async throws -> AIUsageSnapshot {
        let executable = await MainActor.run { Self.resolveExecutable() }
        guard let executable else { throw CodexAppServerError.executableNotFound }

        return try await withCheckedThrowingContinuation { continuation in
            workQueue.async { [timeout] in
                do {
                    continuation.resume(returning: try Self.readUsageBlocking(executable: executable, timeout: timeout, home: home))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor
    private static func resolveExecutable() -> URL? {
        let fileManager = FileManager.default
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AIUsageService.codex.appBundleIdentifier) {
            let embedded = appURL.appendingPathComponent("Contents/Resources/codex")
            if fileManager.isExecutableFile(atPath: embedded.path) { return embedded }
        }

        let homeCandidate = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
        if fileManager.isExecutableFile(atPath: homeCandidate.path) { return homeCandidate }

        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appendingPathComponent("codex")
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    static func readUsageBlocking(executable: URL, timeout: TimeInterval, home: URL?) throws -> AIUsageSnapshot {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let accumulator = CodexResponseAccumulator()
        process.executableURL = executable
        if let home {
            var environment = ProcessInfo.processInfo.environment
            environment["CODEX_HOME"] = home.path
            process.environment = environment
        }
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            accumulator.consume(handle.availableData)
        }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw CodexAppServerError.launchFailed(error.localizedDescription)
        }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            try? writer.close()
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(1)
                while process.isRunning, Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
            process.waitUntilExit()
        }

        let request = """
        {"method":"initialize","id":1,"params":{"clientInfo":{"name":"liquidbar","title":"LiquidBar","version":"1"}}}
        {"method":"initialized"}
        {"method":"account/rateLimits/read","id":2}
        {"method":"account/read","id":3,"params":{"refreshToken":false}}

        """
        try writer.write(contentsOf: Data(request.utf8))

        _ = accumulator.wait(for: 3, timeout: min(timeout, 0.5))
        let initialAccountState = accumulator.response(for: 3)
            .flatMap { try? CodexAccountStateParser.parseResponseLine($0) } ?? .unknown
        let waitResult = initialAccountState == .signedOut
            ? true
            : accumulator.wait(for: 2, timeout: timeout)
        let accountState = accumulator.response(for: 3)
            .flatMap { try? CodexAccountStateParser.parseResponseLine($0) } ?? .unknown
        guard accountState != .signedOut else {
            throw CodexAppServerError.notAuthenticated
        }
        guard waitResult else { throw CodexAppServerError.timedOut }
        guard let response = accumulator.response(for: 2),
              let snapshot = try CodexRateLimitUsageParser.parseResponseLine(response) else {
            throw CodexAppServerError.invalidResponse
        }
        return snapshot
    }
}

private final class CodexResponseAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var storedResponses: [Int: Data] = [:]
    private var reachedEOF = false

    func response(for id: Int) -> Data? {
        lock.withLock { storedResponses[id] }
    }

    func wait(for id: Int, timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + timeout
        while lock.withLock({ storedResponses[id] == nil && !reachedEOF }) {
            guard semaphore.wait(timeout: deadline) == .success else { return false }
        }
        return response(for: id) != nil
    }

    func consume(_ data: Data) {
        guard !data.isEmpty else {
            lock.withLock { reachedEOF = true }
            semaphore.signal()
            return
        }
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = (object["id"] as? NSNumber)?.intValue,
                      id == 2 || id == 3,
                      storedResponses[id] == nil else {
                    continue
                }
                storedResponses[id] = line
                semaphore.signal()
            }
        }
    }
}

@MainActor
final class AIUsageIndicatorProvider {
    private static let codexRefreshInterval: UInt64 = 10 * 60 * 1_000_000_000
    private static let codexRetryInterval: UInt64 = 2 * 60 * 1_000_000_000
    // Signing in rewrites ~/.codex auth, which the auth watcher turns into an immediate
    // refresh, so polling a signed-out account every 2 minutes only spawns codex for nothing.
    private static let codexSignedOutRetryInterval: UInt64 = 30 * 60 * 1_000_000_000
    nonisolated private static let codexCacheMaxAge: TimeInterval = 30 * 60
    nonisolated private static let claudeFallbackCacheMaxAge: TimeInterval = 6 * 60 * 60

    private let codexClient: CodexAppServerClient
    private var snapshots: [AIUsageService: AIUsageSnapshot] = [:]
    private var claudeProfiles: [UsageProfiles.Account] = []
    /// Accounts in Codex homes besides ~/.codex. These homes can share one sessions folder.
    private var codexProfiles: [UsageProfiles.Account] = []
    private var codexHasProfiles = false
    /// The account whose turn finished last. The tile follows it, like the Claude tile.
    private var codexActive = CodexOwner.main
    private var codexLatestTurn: AIUsageSnapshot?
    private var codexUnmatchedAt = Date.distantPast
    private var codexProfileTask: Task<Void, Never>?
    private var codexHoverObserver: NSObjectProtocol?
    nonisolated static let codexHoverNotification = Notification.Name("com.gradigit.LiquidBar.codexHover")
    private var codexRefreshTask: Task<Void, Never>?
    private var codexImmediateRefreshTask: Task<Void, Never>?
    private var codexAuthFileWatcher: CodexAuthFileWatcher?
    private var codexAuthRevision: UInt64 = 0
    private var codexLastSuccessfulAuthRevision: UInt64 = 0
    private var codexLastFailureWasSignedOut = false
    private var codexRefreshInFlight = false
    private var codexRefreshRequested = false
    private var codexEnabled = false
    private var codexRolloutWatcher: CodexRolloutWatcher?
    /// Rollout records written before the last sign-in change may belong to another account.
    private var codexAuthChangedAt = Date.distantPast
    private var resetTimer: Timer?
    private var cacheObserver: NSObjectProtocol?
    var onChange: (() -> Void)?

    init(codexClient: CodexAppServerClient = CodexAppServerClient()) {
        self.codexClient = codexClient
    }

    func start(config: Config) {
        if cacheObserver == nil {
            cacheObserver = DistributedNotificationCenter.default().addObserver(
                forName: AIUsageCache.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadCachedSnapshot(for: .claude)
                }
            }
        }
        if codexHoverObserver == nil {
            codexHoverObserver = NotificationCenter.default.addObserver(
                forName: Self.codexHoverNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshCodexProfiles() }
            }
        }
        apply(config: config)
    }

    func stop() {
        codexEnabled = false
        codexProfileTask?.cancel()
        codexProfileTask = nil
        if let codexHoverObserver { NotificationCenter.default.removeObserver(codexHoverObserver) }
        codexHoverObserver = nil
        codexRefreshTask?.cancel()
        codexRefreshTask = nil
        codexImmediateRefreshTask?.cancel()
        codexImmediateRefreshTask = nil
        codexAuthFileWatcher?.stop()
        codexAuthFileWatcher = nil
        codexRolloutWatcher?.stop()
        codexRolloutWatcher = nil
        resetTimer?.invalidate()
        resetTimer = nil
        codexRefreshRequested = false
        if let cacheObserver {
            DistributedNotificationCenter.default().removeObserver(cacheObserver)
            self.cacheObserver = nil
        }
        onChange = nil
    }

    func apply(config: Config) {
        codexEnabled = config.systemIndicatorCodexEnabled
        if config.systemIndicatorCodexEnabled {
            reloadCachedSnapshot(for: .codex, notify: false)
            codexHasProfiles = !UsageProfiles.codexHomes(in: FileManager.default.homeDirectoryForCurrentUser).isEmpty
            refreshCodexProfiles()
            startCodexAuthFileWatcherIfNeeded()
            startCodexRolloutWatcherIfNeeded()
            startCodexRefreshLoopIfNeeded()
        } else {
            codexRolloutWatcher?.stop()
            codexRolloutWatcher = nil
            codexRefreshTask?.cancel()
            codexRefreshTask = nil
            codexImmediateRefreshTask?.cancel()
            codexImmediateRefreshTask = nil
            codexAuthFileWatcher?.stop()
            codexAuthFileWatcher = nil
            codexRefreshRequested = false
            codexProfileTask?.cancel()
            codexProfileTask = nil
            codexProfiles = []
            codexActive = .main
            codexLatestTurn = nil
            snapshots.removeValue(forKey: .codex)
        }

        if config.systemIndicatorClaudeEnabled {
            reloadCachedSnapshot(for: .claude, notify: false)
        } else {
            snapshots.removeValue(forKey: .claude)
        }
        scheduleResetRefresh()
    }

    private func startCodexRolloutWatcherIfNeeded() {
        guard codexRolloutWatcher == nil else { return }
        let watcher = CodexRolloutWatcher { [weak self] snapshot in
            self?.acceptRolloutSnapshot(snapshot)
        }
        codexRolloutWatcher = watcher
        watcher.start()
    }

    enum CodexOwner: Equatable {
        case main
        case profile(String)
    }

    /// Which account a finished turn belongs to. Turns do not name their account, but each
    /// account's quota window resets at its own moment. Nil when no known window matches.
    static func codexOwner(of turn: AIUsageSnapshot, main: AIUsageSnapshot?,
                           profiles: [UsageProfiles.Account]) -> CodexOwner? {
        guard let window = turn.displayWindow, let reset = window.resetsAt else { return nil }
        let known: [(CodexOwner, AIUsageSnapshot?)] = [(.main, main)] + profiles.map { (.profile($0.name), $0.reading) }
        let distances = known.compactMap { owner, reading -> (CodexOwner, TimeInterval)? in
            guard let other = reading?.displayWindow, other.durationMinutes == window.durationMinutes,
                  let date = other.resetsAt else { return nil }
            return (owner, abs(date.timeIntervalSince(reset)))
        }.filter { $0.1 <= 120 }.sorted { $0.1 < $1.1 }
        guard let best = distances.first, distances.count == 1 || distances[1].1 > best.1 else { return nil }
        return best.0
    }

    func acceptRolloutSnapshot(_ snapshot: AIUsageSnapshot) {
        guard codexHasProfiles else { acceptMainTurn(snapshot); return }
        guard codexEnabled, snapshot.isUsable(at: Date()),
              snapshot.fetchedAt > codexLatestTurn?.fetchedAt ?? .distantPast else { return }
        codexLatestTurn = snapshot
        if !applyLatestCodexTurn() {
            // A new window or a new sign-in. Ask the accounts instead of guessing.
            let now = Date()
            guard now.timeIntervalSince(codexUnmatchedAt) >= 60 else { return }
            codexUnmatchedAt = now
            refreshCodexProfiles(maxAge: 60)
            scheduleImmediateCodexRefresh()
        }
    }

    /// True when the newest turn was matched to an account.
    @discardableResult private func applyLatestCodexTurn() -> Bool {
        guard let turn = codexLatestTurn,
              let owner = Self.codexOwner(of: turn, main: snapshots[.codex], profiles: codexProfiles) else { return false }
        let moved = owner != codexActive
        codexActive = owner
        switch owner {
        case .main:
            acceptMainTurn(turn)
        case .profile(let name):
            if let index = codexProfiles.firstIndex(where: { $0.name == name }),
               turn.fetchedAt > codexProfiles[index].reading?.fetchedAt ?? .distantPast {
                var reading = turn
                reading.profileLabel = name
                let changed = !AIUsageSnapshot.sameUsage(codexProfiles[index].reading, reading)
                codexProfiles[index] = .init(name: name, reading: reading, named: true)
                if changed, !moved { onChange?() }
                scheduleResetRefresh()
            }
        }
        if moved { onChange?() }
        return true
    }

    private func refreshCodexProfiles(maxAge: TimeInterval = 300) {
        guard codexEnabled, codexHasProfiles, codexProfileTask == nil else { return }
        codexProfileTask = Task { [weak self] in
            let accounts = await UsageProfiles.shared.codexAccounts(maxAge: maxAge)
            guard !Task.isCancelled, let self else { return }
            self.codexProfileTask = nil
            let merged = Self.mergeCodexProfiles(self.codexProfiles, accounts)
            guard merged != self.codexProfiles else { return }
            self.codexProfiles = merged
            self.applyLatestCodexTurn()
            self.onChange?()
            self.scheduleResetRefresh()
        }
    }

    /// Keeps a newer finished turn, and the last reading when a query failed.
    static func mergeCodexProfiles(_ old: [UsageProfiles.Account],
                                   _ new: [UsageProfiles.Account]) -> [UsageProfiles.Account] {
        new.map { account in
            guard !account.signedOut, let kept = old.first(where: { $0.name == account.name }), let reading = kept.reading,
                  reading.fetchedAt > account.reading?.fetchedAt ?? .distantPast else { return account }
            return kept
        }
    }

    /// Keep whichever reading is newest: a finished Codex turn or an app-server poll.
    private func acceptMainTurn(_ snapshot: AIUsageSnapshot) {
        guard codexEnabled, snapshot.fetchedAt > codexAuthChangedAt,
              snapshot.fetchedAt > snapshots[.codex]?.fetchedAt ?? .distantPast,
              snapshot.isUsable(at: Date()) else { return }
        let changed = !AIUsageSnapshot.sameUsage(snapshots[.codex], snapshot)
        snapshots[.codex] = snapshot
        try? AIUsageCache.write(snapshot)
        if changed { onChange?() }
        scheduleResetRefresh()
    }

    /// Redraw when the next quota window resets, so it shows full quota on time.
    private func scheduleResetRefresh() {
        resetTimer?.invalidate()
        resetTimer = nil
        let now = Date()
        let readings = Array(snapshots.values) + (claudeProfiles + codexProfiles).compactMap(\.reading)
        guard let next = readings.compactMap({ $0.nextReset(after: now) }).min() else { return }
        let timer = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.snapshots[.claude] != nil { self.reloadCachedSnapshot(for: .claude, notify: false) }
                self.onChange?()
                self.scheduleResetRefresh()
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    func payload(config: Config, screenId: UInt32?) -> SystemIndicatorPayload {
        let codex = Self.codexDisplay(main: snapshots[.codex], profiles: codexProfiles, active: codexActive,
                                      mainSignedOut: codexLastFailureWasSignedOut)
        var shown = snapshots
        shown[.codex] = codex.tile
        var result = Self.makePayload(config: config, snapshots: shown, screenId: screenId)
        result.visuals[SystemIndicatorMetric.codex.id]?.accounts = codex.accounts
        result.visuals[SystemIndicatorMetric.claude.id]?.accounts = claudeProfiles
        return result
    }

    /// The tile's reading and the hover rows. Without extra homes there are no rows and the
    /// plain single-account hover stays.
    static func codexDisplay(main: AIUsageSnapshot?, profiles: [UsageProfiles.Account], active: CodexOwner,
                             mainSignedOut: Bool, now: Date = Date())
        -> (tile: AIUsageSnapshot?, accounts: [UsageProfiles.Account]) {
        guard !profiles.isEmpty else { return (main, []) }
        let first = UsageProfiles.Account(name: AIUsageService.codex.displayName, reading: main, named: true,
                                          signedOut: main == nil && mainSignedOut)
        let accounts = ([first] + profiles).map { account in
            UsageProfiles.Account(name: account.name,
                                  reading: account.reading.flatMap { $0.isUsable(at: now) ? $0.current(at: now) : nil },
                                  named: true, signedOut: account.signedOut)
        }
        var tile = accounts[0].reading
        if case .profile(let name) = active, let reading = accounts.dropFirst().first(where: { $0.name == name })?.reading {
            tile = reading
        }
        return (tile ?? accounts.compactMap(\.reading).max { $0.fetchedAt < $1.fetchedAt }, accounts)
    }

    static func makePayload(
        config: Config,
        snapshots: [AIUsageService: AIUsageSnapshot],
        screenId: UInt32?
    ) -> SystemIndicatorPayload {
        guard config.systemIndicatorsEnabled else { return SystemIndicatorPayload(items: [], visuals: [:]) }
        let enabled: [AIUsageService] = [
            config.systemIndicatorCodexEnabled ? .codex : nil,
            config.systemIndicatorClaudeEnabled ? .claude : nil,
        ].compactMap { $0 }

        var items: [TaskbarItem] = []
        var visuals: [String: SystemIndicatorVisual] = [:]
        for service in enabled {
            // A service that has never reported usage (not installed, never signed in) shows
            // no tile, so the default-on tiles stay out of the way for people without it.
            guard let recorded = snapshots[service] else { continue }
            let now = Date()
            let snapshot = recorded.isUsable(at: now) ? recorded.current(at: now) : nil
            let remaining = snapshot?.displayWindow?.remainingPercent
            let text = Self.taskbarPercent(
                remaining,
                preset: config.systemIndicatorChipPreset
            )
            items.append(.customText(id: service.metric.id, text: text, screenId: screenId))
            visuals[service.metric.id] = SystemIndicatorVisual(
                metric: service.metric,
                mode: .percentage,
                label: service.displayName,
                valueText: Self.formattedPercent(remaining),
                valuePercent: remaining.map(Float.init),
                history: [],
                severity: Float(1 - (remaining ?? 100) / 100),
                iconKey: service.appBundleIdentifier,
                iconPresentation: .inline,
                toolTipOverride: Self.toolTip(service: service, snapshot: snapshot)
            )
        }
        return SystemIndicatorPayload(items: items, visuals: visuals)
    }

    private static func taskbarPercent(
        _ value: Double?,
        preset: SystemIndicatorChipPreset
    ) -> String {
        switch preset {
        case .micro:
            return ""
        case .full, .compact, .dense:
            return formattedPercent(value)
        }
    }

    private func startCodexRefreshLoopIfNeeded() {
        guard codexRefreshTask == nil else { return }
        codexRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let succeeded = await self.refreshCodex()
                let interval: UInt64
                if succeeded {
                    interval = Self.codexRefreshInterval
                } else if self.codexLastFailureWasSignedOut {
                    interval = Self.codexSignedOutRetryInterval
                } else {
                    interval = Self.codexRetryInterval
                }
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    private func startCodexAuthFileWatcherIfNeeded() {
        guard codexAuthFileWatcher == nil else { return }
        let watcher = CodexAuthFileWatcher { [weak self] in
            self?.handleCodexAuthChange()
        }
        codexAuthFileWatcher = watcher
        watcher.start()
    }

    private func handleCodexAuthChange() {
        guard codexEnabled else { return }
        codexAuthRevision &+= 1
        codexAuthChangedAt = Date()
        clearCodexSnapshot()
        scheduleImmediateCodexRefresh()
    }

    private func scheduleImmediateCodexRefresh() {
        guard codexEnabled else { return }
        codexImmediateRefreshTask?.cancel()
        codexImmediateRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            _ = await self.refreshCodex()
        }
    }

    private func refreshCodex() async -> Bool {
        guard codexEnabled, !Task.isCancelled else { return false }
        guard !codexRefreshInFlight else {
            codexRefreshRequested = true
            return true
        }
        codexRefreshInFlight = true
        let authRevision = codexAuthRevision
        defer {
            codexRefreshInFlight = false
            if codexRefreshRequested, codexEnabled {
                codexRefreshRequested = false
                scheduleImmediateCodexRefresh()
            }
        }

        do {
            let snapshot = try await codexClient.readUsage()
            guard codexEnabled, !Task.isCancelled else { return false }
            guard authRevision == codexAuthRevision else {
                codexRefreshRequested = true
                return false
            }
            codexLastSuccessfulAuthRevision = authRevision
            codexLastFailureWasSignedOut = false
            // A turn that finished while the app-server was starting can be newer.
            if snapshot.fetchedAt >= snapshots[.codex]?.fetchedAt ?? .distantPast {
                snapshots[.codex] = snapshot
                try? AIUsageCache.write(snapshot)
                applyLatestCodexTurn()
                onChange?()
                scheduleResetRefresh()
            }
            return true
        } catch {
            guard codexEnabled, !Task.isCancelled else { return false }
            if case CodexAppServerError.notAuthenticated = error {
                codexLastFailureWasSignedOut = true
                clearCodexSnapshot()
            } else {
                codexLastFailureWasSignedOut = false
                if codexLastSuccessfulAuthRevision != codexAuthRevision {
                    clearCodexSnapshot()
                }
            }
            return false
        }
    }

    private func clearCodexSnapshot() {
        let hadSnapshot = snapshots.removeValue(forKey: .codex) != nil
        AIUsageCache.remove(service: .codex)
        if hadSnapshot {
            onChange?()
        }
    }

    private func reloadCachedSnapshot(for service: AIUsageService, notify: Bool = true) {
        let previous = snapshots[service]
        let priorProfiles = claudeProfiles
        snapshots[service] = Self.readCachedSnapshot(for: service)
        if service == .claude {
            let folder = Config.configDirectory.appendingPathComponent("usage-profiles/claude")
            claudeProfiles = UsageProfiles.accounts(in: folder)
            let named = claudeProfiles.filter(\.named)
            if !named.isEmpty {
                // The old shared tile can contain a different account's last update.
                snapshots[service] = named.compactMap(\.reading).max { $0.fetchedAt < $1.fetchedAt }
            }
        }
        if notify, priorProfiles != claudeProfiles || !AIUsageSnapshot.sameUsage(previous, snapshots[service]) {
            onChange?()
            scheduleResetRefresh()
        }
    }

    nonisolated static func readCachedSnapshot(
        for service: AIUsageService,
        directory: URL = Config.configDirectory,
        now: Date = Date()
    ) -> AIUsageSnapshot? {
        switch service {
        case .codex:
            return AIUsageCache.read(
                service: service,
                directory: directory,
                maxAge: codexCacheMaxAge,
                now: now
            )
        case .claude:
            guard let snapshot = AIUsageCache.read(
                service: service,
                directory: directory,
                now: now
            ) else {
                return nil
            }
            if snapshot.displayWindow?.resetsAt != nil {
                return snapshot
            }
            return now.timeIntervalSince(snapshot.fetchedAt) <= claudeFallbackCacheMaxAge
                ? snapshot
                : nil
        }
    }

    private static func formattedPercent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return "\(Int(value.rounded()).clamped(to: 0...100))%"
    }

    private static func toolTip(service: AIUsageService, snapshot: AIUsageSnapshot?) -> String {
        guard let snapshot else {
            return L10n.tr("%@ usage is unavailable. Click to open %@.", service.displayName, service.displayName)
        }

        var lines = [snapshot.profileLabel ?? service.displayName]
        if let weekly = snapshot.weekly {
            lines.append(windowToolTip(label: L10n.tr("Weekly"), window: weekly))
        }
        if let fiveHour = snapshot.fiveHour, fiveHour != snapshot.weekly {
            lines.append(windowToolTip(label: L10n.tr("5 hours"), window: fiveHour))
        }
        if let other = snapshot.other {
            lines.append(windowToolTip(label: durationLabel(minutes: other.durationMinutes), window: other))
        }
        return lines.joined(separator: "\n")
    }

    private static func durationLabel(minutes: Int) -> String {
        if minutes.isMultiple(of: 1_440) {
            return L10n.tr("%d days", minutes / 1_440)
        }
        if minutes.isMultiple(of: 60) {
            return L10n.tr("%d hours", minutes / 60)
        }
        return L10n.tr("%d minutes", minutes)
    }

    private static func windowToolTip(label: String, window: AIUsageWindow) -> String {
        let remaining = formattedPercent(window.remainingPercent)
        guard let reset = window.resetsAt else {
            return L10n.tr("%@: %@ left", label, remaining)
        }
        let resetText = DateFormatter.localizedString(from: reset, dateStyle: .short, timeStyle: .short)
        return L10n.tr("%@: %@ left · resets %@", label, remaining, resetText)
    }
}
