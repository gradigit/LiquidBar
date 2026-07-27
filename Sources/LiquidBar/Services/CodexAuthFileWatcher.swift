import Darwin
import Foundation

/// Watches Codex authentication metadata without reading credentials.
///
/// Codex writes `auth.json` atomically, so the containing directory is watched
/// and only stat metadata is compared before scheduling a usage refresh.
final class CodexAuthFileWatcher: @unchecked Sendable {
    private struct Signature: Equatable {
        var device: UInt64
        var inode: UInt64
        var size: UInt64
        var modifiedAt: TimeInterval
    }

    private let authFileURL: URL
    private let onChange: @MainActor () -> Void
    private let queue = DispatchQueue(label: "com.gradigit.LiquidBar.codex-auth-watch", qos: .utility)
    private let stateLock = NSLock()
    private var directoryFileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var lastSeenSignature: Signature?
    private var eventGeneration: UInt64 = 0
    private var isRunning = false

    init(
        authFileURL: URL = CodexAuthFileWatcher.defaultAuthFileURL,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.authFileURL = authFileURL
        self.onChange = onChange
        self.lastSeenSignature = Self.signature(of: authFileURL)
    }

    deinit {
        stop()
    }

    func start() {
        let directoryURL = authFileURL.deletingLastPathComponent()
        let fileDescriptor = open(directoryURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .rename, .delete, .attrib, .extend, .link, .revoke],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.handleDirectoryEvent()
        }
        source.setCancelHandler {
            close(fileDescriptor)
        }

        let shouldStart = stateLock.withLock {
            guard self.source == nil else { return false }
            directoryFileDescriptor = fileDescriptor
            self.source = source
            isRunning = true
            return true
        }
        guard shouldStart else {
            source.resume()
            source.cancel()
            return
        }
        source.resume()
    }

    func stop() {
        let sourceToCancel: DispatchSourceFileSystemObject? = stateLock.withLock {
            isRunning = false
            eventGeneration &+= 1
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            let currentSource = source
            source = nil
            if currentSource != nil {
                directoryFileDescriptor = -1
            }
            return currentSource
        }
        if let sourceToCancel {
            sourceToCancel.cancel()
            return
        }

        let fileDescriptor = stateLock.withLock {
            let current = directoryFileDescriptor
            directoryFileDescriptor = -1
            return current
        }
        if fileDescriptor >= 0 {
            close(fileDescriptor)
        }
    }

    private func handleDirectoryEvent() {
        stateLock.withLock {
            guard isRunning else { return }
            eventGeneration &+= 1
            debounceWorkItem?.cancel()
            let generation = eventGeneration
            let workItem = DispatchWorkItem { [weak self] in
                self?.checkForAuthChange(generation: generation)
            }
            debounceWorkItem = workItem
            queue.asyncAfter(deadline: .now() + 0.25, execute: workItem)
        }
    }

    private func checkForAuthChange(generation: UInt64) {
        let signature = Self.signature(of: authFileURL)
        let shouldNotify = stateLock.withLock {
            guard isRunning, generation == eventGeneration else { return false }
            debounceWorkItem = nil
            guard signature != lastSeenSignature else { return false }
            lastSeenSignature = signature
            return true
        }
        guard shouldNotify else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isStillRunning else { return }
            self.onChange()
        }
    }

    private var isStillRunning: Bool {
        stateLock.withLock { isRunning }
    }

    private static var defaultAuthFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("auth.json")
    }

    private static func signature(of url: URL) -> Signature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            return nil
        }
        return Signature(
            device: device.uint64Value,
            inode: inode.uint64Value,
            size: size.uint64Value,
            modifiedAt: modifiedAt.timeIntervalSince1970
        )
    }
}
