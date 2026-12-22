import AppKit
import CryptoKit
import Security

enum UpdateInstallerError: Error, Equatable {
    case cannotReplaceApp
    case downloadFailed
    case checksumMismatch
    case unpackFailed
    case untrustedSignature
    case unexpectedVersion
    /// The update is in place, but LiquidBar could not reopen itself.
    case relaunchFailed
}

/// Replaces the running app with a verified release.
///
/// Every release is signed with one self-signed certificate, so macOS sees an
/// update as the same app and keeps its privacy permissions. An update is only
/// installed over an app signed that way: a development or ad-hoc build would
/// change identity and lose its permissions, so it opens the release page.
enum UpdateInstaller {
    static let bundleIdentifier = "com.gradigit.LiquidBar"
    /// SHA-1 of the release certificate, as code requirements spell it.
    /// `scripts/build_release_app.sh` refuses to sign a release with another one.
    static let releaseCertificate = "D07D3875C3A0BD3DD9E5E668AAE7B16BF2058839"
    static let releaseRequirement =
        "identifier \"\(bundleIdentifier)\" and certificate leaf = H\"\(releaseCertificate)\""
    static let maxDownloadBytes = 200_000_000

    // MARK: - Checks

    /// Whether `app` can be swapped in place: signed as a release, and in a
    /// folder this user can write to, not a disk image or a translocated copy.
    static func canReplace(_ app: URL, requirement: String = releaseRequirement) -> Bool {
        let path = app.path
        let files = FileManager.default
        guard app.pathExtension == "app", app.resolvingSymlinksInPath().path == app.standardizedFileURL.path,
              !path.contains("/AppTranslocation/"),
              files.isWritableFile(atPath: path),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path) else { return false }
        return satisfies(app, requirement: requirement)
    }

    /// Checks every file in the bundle, nested code included, against its seal
    /// and the signer against `requirement`.
    static func satisfies(_ app: URL, requirement: String) -> Bool {
        var code: SecStaticCode?
        var parsed: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
              let parsed else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        return SecStaticCodeCheckValidity(code, flags, parsed) == errSecSuccess
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Install

    /// Downloads, verifies and installs `package` over `app`. The caller relaunches.
    static func install(_ package: UpdatePackage, version: String, over app: URL) async throws {
        guard canReplace(app) else { throw UpdateInstallerError.cannotReplaceApp }
        let (file, response) = try await URLSession.shared.download(from: package.url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateInstallerError.downloadFailed }
        try await Task.detached(priority: .userInitiated) {
            try installArchive(file, sha256: package.sha256, version: version, over: app)
        }.value
    }

    /// Verifies the archive's checksum, then the unpacked app's signature and
    /// version, and only then swaps the two bundles in one step. The old app goes
    /// to the Trash. Any failure leaves the installed app as it was.
    static func installArchive(
        _ archive: URL, sha256 expected: String, version: String, over app: URL,
        requirement: String = releaseRequirement,
        discardOldApp: (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws {
        guard try sha256(of: archive) == expected.lowercased() else { throw UpdateInstallerError.checksumMismatch }
        let files = FileManager.default
        // On the app's own volume, so the swap is a rename.
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: staging) }

        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", archive.path, staging.path]
        unpack.standardOutput = FileHandle.nullDevice
        unpack.standardError = FileHandle.nullDevice
        try unpack.run()
        unpack.waitUntilExit()
        let staged = staging.appendingPathComponent("LiquidBar.app", isDirectory: true)
        guard unpack.terminationStatus == 0, files.fileExists(atPath: staged.path) else {
            throw UpdateInstallerError.unpackFailed
        }
        guard satisfies(staged, requirement: requirement) else { throw UpdateInstallerError.untrustedSignature }
        // A genuine but older release must not pass as the new one.
        guard self.version(of: staged) == version else { throw UpdateInstallerError.unexpectedVersion }

        guard swap(staged, app) else { throw UpdateInstallerError.cannotReplaceApp }
        guard satisfies(app, requirement: requirement) else {
            _ = swap(staged, app)
            throw UpdateInstallerError.untrustedSignature
        }
        discardOldApp(staged)
    }

    /// Read from disk: `Bundle` caches the replaced app's values.
    static func version(of app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return values["CFBundleShortVersionString"] as? String
    }

    private static func swap(_ a: URL, _ b: URL) -> Bool {
        renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
    }

    /// Quits this app and opens the one now at `app`.
    @MainActor static func relaunch(_ app: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path is an argument, never script text.
        helper.arguments = ["-c", """
        n=0; while kill -0 "$1" 2>/dev/null && [ $n -lt 150 ]; do sleep 0.2; n=$((n+1)); done; exec /usr/bin/open "$2"
        """, "liquidbar-relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        guard (try? helper.run()) != nil else { throw UpdateInstallerError.relaunchFailed }
        NSApp.terminate(nil)
    }
}

/// Clears privacy permissions that belong to a previous build of LiquidBar.
///
/// When an update changes the signing identity, macOS keeps showing the old
/// permission as on while refusing it, and may not ask again. That happens once
/// for everyone moving from an ad-hoc release. Only permissions that are not
/// working are cleared, so macOS can ask afresh.
enum StalePermissions {
    static let identityKey = "signingIdentity.v1"

    static func servicesToReset(
        current: String, previous: String?, granted: [(service: String, granted: Bool)]
    ) -> [String] {
        guard current != previous else { return [] }
        return granted.filter { !$0.granted }.map(\.service)
    }

    @MainActor static func clearAfterIdentityChange(defaults: UserDefaults = .standard) {
        guard Bundle.main.bundleIdentifier == UpdateInstaller.bundleIdentifier,
              let current = signingIdentity(of: Bundle.main.bundleURL) else { return }
        let previous = defaults.string(forKey: identityKey)
        guard current != previous else { return }
        for service in servicesToReset(current: current, previous: previous, granted: [
            ("Accessibility", AXIsProcessTrusted()),
            ("ScreenCapture", CGPreflightScreenCaptureAccess()),
            ("ListenEvent", CGPreflightListenEventAccess()),
        ]) {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, UpdateInstaller.bundleIdentifier]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            guard (try? reset.run()) != nil else { continue }
            reset.waitUntilExit()
            Log.app.notice("Cleared a stale \(service, privacy: .public) permission, status=\(reset.terminationStatus)")
        }
        defaults.set(current, forKey: identityKey)
    }

    /// The designated requirement: what macOS remembers a permission by.
    static func signingIdentity(of app: URL) -> String? {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return nil }
        return text as String?
    }
}
