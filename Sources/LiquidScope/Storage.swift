import SwiftUI

func capacityText(_ value: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
}

struct VolumeSpace: Sendable {
    let name: String
    let total: UInt64
    let free: UInt64
    var used: UInt64 { total - min(total, free) }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static func read(_ url: URL) -> Self? {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                              .volumeNameKey, .volumeIsLocalKey]),
              values.volumeIsLocal == true,
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
              total > 0, free >= 0, free <= total else { return nil }
        return Self(name: values.volumeName ?? "Home volume", total: UInt64(total), free: UInt64(free))
    }
}

struct FolderUsage: Identifiable {
    let title: String
    let icon: String
    let url: URL
    var size: UInt64?
    var id: URL { url }
}

@MainActor
final class StorageModel: ObservableObject {
    @Published private(set) var volume: VolumeSpace?
    @Published private(set) var updated: Date?
    @Published private(set) var folders: [FolderUsage] = []
    @Published private(set) var scanning: String?
    @Published private(set) var status = "Check common build, cache and agent folders on this Mac."
    private var job: Process?
    private var preparation: Task<Void, Never>?
    private var pending: [FolderUsage] = []
    private var completed = 0
    private var refreshID = UUID()
    private var refreshing = false
    private let home: URL
    private let isPreview: Bool

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, preview: VolumeSpace? = nil,
         folders: [FolderUsage] = []) {
        self.home = home
        self.isPreview = preview != nil
        self.volume = preview
        self.folders = folders
        if preview != nil { status = "Example results · Estimated space on disk" }
    }

    func refresh(periodic: Bool = false) async {
        guard !isPreview, !(periodic && refreshing) else { return }
        refreshing = true
        let id = UUID()
        refreshID = id
        let result = await Task.detached(priority: .utility) { [home] in VolumeSpace.read(home) }.value
        guard refreshID == id else { return }
        refreshing = false
        guard !Task.isCancelled else { return }
        volume = result
        updated = Date()
    }

    func scan() {
        let locations = [
            ("Xcode Derived Data", "hammer", "Library/Developer/Xcode/DerivedData"),
            ("Xcode Archives", "archivebox", "Library/Developer/Xcode/Archives"),
            ("Simulators", "iphone", "Library/Developer/CoreSimulator/Devices"),
            ("Playwright browsers", "globe", "Library/Caches/ms-playwright"),
            ("Homebrew cache", "shippingbox", "Library/Caches/Homebrew"),
            ("npm cache", "shippingbox", ".npm/_cacache"),
            ("Rust registry", "gearshape.2", ".cargo/registry"),
            ("Codex sessions", "terminal", ".codex/sessions"),
            ("Claude projects", "terminal", ".claude/projects")
        ]
        scan(locations.map { FolderUsage(title: $0.0, icon: $0.1, url: home.appendingPathComponent($0.2)) })
    }

    func scan(_ locations: [FolderUsage]) {
        guard scanning == nil, !isPreview else { return }
        folders = []
        completed = 0
        scanning = "Checking local folders…"
        preparation = Task {
            let local = await Task.detached(priority: .background) { [home] in
                locations.filter { folder in
                    let url = folder.url
                    guard url.path.hasPrefix(home.path + "/"),
                          url.resolvingSymlinksInPath().path == url.path,
                          let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey])
                    else { return false }
                    return values.isDirectory == true && values.volumeIsLocal == true
                }
            }.value
            guard !Task.isCancelled else { return }
            preparation = nil
            pending = local
            advance()
        }
    }

    func cancel() {
        guard scanning != nil else { return }
        preparation?.cancel()
        preparation = nil
        let running = job
        job = nil
        pending.removeAll()
        scanning = nil
        if let running, running.isRunning { running.terminate() }
        status = "Stopped · \(folders.count) folders checked"
    }

    private func advance() {
        guard !pending.isEmpty else {
            scanning = nil
            status = folders.isEmpty ? "No readable folders found." :
                "\(folders.count) folders checked · Missing or unreadable folders skipped"
            return
        }
        let folder = pending.removeFirst()
        scanning = folder.title
        status = "Checking \(completed + 1) of \(completed + pending.count + 1)"
        completed += 1
        let task = Process()
        job = task
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        task.arguments = ["-skxP", folder.url.path]
        task.qualityOfService = .background
        task.environment = ["LC_ALL": "C"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] process in
            // Summary mode emits one line. A partial result after a permission
            // error is deliberately not presented as a complete folder size.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let kib = String(decoding: data.prefix(24), as: UTF8.self).prefix(while: \.isNumber)
            let count = UInt64(kib)
            Task { @MainActor in
                guard let self, self.job === process else { return }
                self.job = nil
                if process.terminationStatus == 0, let count, count <= UInt64.max / 1024 {
                    var result = folder
                    result.size = count * 1024
                    self.folders.append(result)
                    self.folders.sort { ($0.size ?? 0) > ($1.size ?? 0) }
                }
                self.advance()
            }
        }
        do { try task.run() } catch {
            job = nil
            pending.removeAll()
            scanning = nil
            status = "Couldn’t start the disk usage check."
        }
    }
}
