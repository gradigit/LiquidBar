import Foundation
import Testing
@testable import LiquidBar

@Suite("Update installer")
struct UpdateInstallerTests {
    private static let requirement = "identifier \"com.example.LiquidBarUpdateTest\""

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func makeApp(in folder: URL, version: String, identifier: String = "com.example.LiquidBarUpdateTest") throws -> URL {
        let app = folder.appendingPathComponent("LiquidBar.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: contents.appendingPathComponent("MacOS/LiquidBar"))
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "LiquidBar",
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return app
    }

    /// An installed 1.0.0 and an archive of the update, in a folder removed afterwards.
    private func withUpdate(
        version: String = "1.1.0", identifier: String = "com.example.LiquidBarUpdateTest",
        tamper: Bool = false, _ body: (_ app: URL, _ archive: URL) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LiquidBarUpdate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("installed"), built = root.appendingPathComponent("built")
        let app = try makeApp(in: installed, version: "1.0.0")
        let update = try makeApp(in: built, version: version, identifier: identifier)
        if tamper {
            try Data("changed".utf8).write(to: update.appendingPathComponent("Contents/added.txt"))
        }
        let archive = root.appendingPathComponent("update.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", update.path, archive.path])
        try body(app, archive)
    }

    private func install(_ archive: URL, over app: URL, sha256: String? = nil) throws {
        try UpdateInstaller.installArchive(
            archive, sha256: sha256 ?? UpdateInstaller.sha256(of: archive), version: "1.1.0", over: app,
            requirement: Self.requirement, discardOldApp: { _ in })
    }

    @Test func aVerifiedUpdateReplacesTheApp() throws {
        try withUpdate { app, archive in
            #expect(UpdateInstaller.canReplace(app, requirement: Self.requirement))
            try install(archive, over: app)
            #expect(UpdateInstaller.version(of: app) == "1.1.0")
            #expect(UpdateInstaller.satisfies(app, requirement: Self.requirement))
        }
    }

    @Test func aRejectedUpdateLeavesTheAppAlone() throws {
        try withUpdate { app, archive in
            #expect(throws: UpdateInstallerError.checksumMismatch) {
                try install(archive, over: app, sha256: String(repeating: "0", count: 64))
            }
            #expect(UpdateInstaller.version(of: app) == "1.0.0")
        }
        try withUpdate(tamper: true) { app, archive in
            #expect(throws: UpdateInstallerError.untrustedSignature) { try install(archive, over: app) }
            #expect(UpdateInstaller.version(of: app) == "1.0.0")
        }
        try withUpdate(identifier: "com.example.SomeoneElse") { app, archive in
            #expect(throws: UpdateInstallerError.untrustedSignature) { try install(archive, over: app) }
            #expect(UpdateInstaller.version(of: app) == "1.0.0")
        }
        // Genuine, but an older release offered as the new one.
        try withUpdate(version: "0.9.0") { app, archive in
            #expect(throws: UpdateInstallerError.unexpectedVersion) { try install(archive, over: app) }
            #expect(UpdateInstaller.version(of: app) == "1.0.0")
        }
    }

    @Test func onlyACopySignedAsAReleaseUpdatesItself() throws {
        try withUpdate { app, _ in
            #expect(!UpdateInstaller.canReplace(app))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.deletingLastPathComponent().path)
            #expect(!UpdateInstaller.canReplace(app, requirement: Self.requirement))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.deletingLastPathComponent().path)
        }
    }

    @Test func onlyThisRepositorysCheckedArchiveIsInstallable() throws {
        let sha = String(repeating: "a", count: 64)
        let good = "https://github.com/gradigit/LiquidBar/releases/download/v9.1.0/LiquidBar-9.1.0.zip"
        func package(url: String, digest: String?, name: String = "LiquidBar-9.1.0.zip", size: Int = 8_000_000) -> UpdatePackage? {
            let asset = GitHubRelease.Asset(name: name, size: size, digest: digest, downloadUrl: url)
            return Updater.package(in: GitHubRelease(tagName: "v9.1.0", htmlUrl: "", prerelease: false, assets: [asset]), version: "9.1.0")
        }
        #expect(package(url: good, digest: "sha256:\(sha)")?.sha256 == sha)
        #expect(package(url: good, digest: nil) == nil)
        #expect(package(url: good, digest: "sha256:abc") == nil)
        #expect(package(url: good, digest: "sha256:\(sha)", size: 900_000_000) == nil)
        #expect(package(url: "https://example.com/LiquidBar-9.1.0.zip", digest: "sha256:\(sha)") == nil)
        #expect(package(url: good, digest: "sha256:\(sha)", name: "LiquidBar-9.1.0.dmg") == nil)
    }

    @Test func releaseResponsesDecodeWithAndWithoutAssets() throws {
        let bare = #"{"tag_name":"v2.0.2","html_url":"https://github.com/gradigit/LiquidBar/releases/tag/v2.0.2","prerelease":false}"#
        #expect(try JSONDecoder().decode(GitHubRelease.self, from: Data(bare.utf8)).assets == nil)
        let full = #"{"tag_name":"v2.0.3","html_url":"x","prerelease":false,"assets":[{"name":"a.zip","size":1,"digest":null,"browser_download_url":"y"}]}"#
        #expect(try JSONDecoder().decode(GitHubRelease.self, from: Data(full.utf8)).assets?.count == 1)
    }

    @Test func onlyPermissionsThatStoppedWorkingAreCleared() {
        let granted = [("Accessibility", false), ("ScreenCapture", true), ("ListenEvent", false)]
            .map { (service: $0.0, granted: $0.1) }
        #expect(StalePermissions.servicesToReset(current: "new", previous: "old", granted: granted) == ["Accessibility", "ListenEvent"])
        #expect(StalePermissions.servicesToReset(current: "new", previous: nil, granted: granted) == ["Accessibility", "ListenEvent"])
        #expect(StalePermissions.servicesToReset(current: "same", previous: "same", granted: granted).isEmpty)
    }

    @Test func onlyAFailedRelaunchSaysTheUpdateIsInstalled() {
        let unchanged: [UpdateInstallerError] = [.cannotReplaceApp, .downloadFailed, .checksumMismatch,
                                                 .unpackFailed, .untrustedSignature, .unexpectedVersion]
        let installed = Updater.installErrorText(UpdateInstallerError.relaunchFailed)
        for error in unchanged { #expect(Updater.installErrorText(error) != installed) }
    }
}
