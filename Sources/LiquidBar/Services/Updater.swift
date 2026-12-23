import Foundation
import AppKit

struct GitHubRelease: Codable, Sendable {
    let tagName: String
    let htmlUrl: String
    let prerelease: Bool
    var assets: [Asset]? = nil

    struct Asset: Codable, Sendable {
        let name: String
        let size: Int
        let digest: String?
        let downloadUrl: String

        enum CodingKeys: String, CodingKey {
            case name, size, digest
            case downloadUrl = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlUrl = "html_url"
        case prerelease, assets
    }
}

/// The archive LiquidBar can install by itself, with GitHub's checksum for it.
struct UpdatePackage: Sendable, Equatable {
    let url: URL
    let sha256: String
}

struct UpdateInfo: Sendable {
    let current: String
    let latest: String
    let url: String
    /// Nil when the release has no installable archive.
    var package: UpdatePackage? = nil
}

enum UpdaterError: Error {
    case untrustedReleaseURL(String)
    case unexpectedResponse(Int)
}

enum Updater {
    static let githubRepo = "gradigit/LiquidBar"
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "2.1.0"
    }

    static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest")!
    }

    static var repositoryURL: URL {
        URL(string: "https://github.com/\(githubRepo)")!
    }

    static func checkForUpdate() async throws -> UpdateInfo? {
        let (data, response) = try await URLSession.shared.data(from: latestReleaseAPIURL)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw UpdaterError.unexpectedResponse(status)
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !release.prerelease else { return nil }
        let remote = release.tagName.hasPrefix("v")
            ? String(release.tagName.dropFirst())
            : release.tagName
        guard versionIsNewer(remote: remote, current: currentVersion) else { return nil }
        guard let releaseURL = trustedReleaseURL(from: release.htmlUrl) else {
            throw UpdaterError.untrustedReleaseURL(release.htmlUrl)
        }
        return UpdateInfo(current: currentVersion, latest: remote, url: releaseURL.absoluteString,
                          package: package(in: release, version: remote))
    }

    /// The release's `LiquidBar-<version>.zip`, from this repository's own
    /// download path and with a SHA-256 to check it against.
    static func package(in release: GitHubRelease, version: String) -> UpdatePackage? {
        let name = "LiquidBar-\(version).zip"
        guard let asset = release.assets?.first(where: { $0.name == name }),
              asset.size > 0, asset.size <= UpdateInstaller.maxDownloadBytes,
              asset.downloadUrl == "https://github.com/\(githubRepo)/releases/download/\(release.tagName)/\(name)",
              let url = URL(string: asset.downloadUrl),
              let digest = asset.digest, digest.hasPrefix("sha256:") else { return nil }
        let sha256 = String(digest.dropFirst("sha256:".count)).lowercased()
        guard sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else { return nil }
        return UpdatePackage(url: url, sha256: sha256)
    }

    /// Whether this copy of LiquidBar can install `update` without the user
    /// downloading and dragging anything.
    static func canInstall(_ update: UpdateInfo) -> Bool {
        update.package != nil && UpdateInstaller.canReplace(Bundle.main.bundleURL)
    }

    @MainActor private static var isInstalling = false

    /// Installs `update`, then quits and opens the new version.
    @MainActor static func install(_ update: UpdateInfo) async throws {
        guard !isInstalling, let package = update.package else { return }
        isInstalling = true
        defer { isInstalling = false }
        let app = Bundle.main.bundleURL
        try await UpdateInstaller.install(package, version: update.latest, over: app)
        try UpdateInstaller.relaunch(app)
    }

    static func installErrorText(_ error: Error) -> String {
        switch error as? UpdateInstallerError {
        case .checksumMismatch, .untrustedSignature, .unexpectedVersion, .unpackFailed:
            return L10n.tr("The download could not be verified, so nothing was changed.")
        case .cannotReplaceApp:
            return L10n.tr("LiquidBar could not replace its app file, so nothing was changed.")
        case .relaunchFailed:
            return L10n.tr("The update is installed. Quit and reopen LiquidBar to use it.")
        case .downloadFailed, nil:
            return L10n.tr("The download failed, so nothing was changed.")
        }
    }

    static func versionIsNewer(remote: String, current: String) -> Bool {
        func parse(_ v: String) -> (Int, Int, Int) {
            let parts = v.split(separator: ".").map { Int($0) ?? 0 }
            return (
                parts.count > 0 ? parts[0] : 0,
                parts.count > 1 ? parts[1] : 0,
                parts.count > 2 ? parts[2] : 0
            )
        }
        let r = parse(remote)
        let c = parse(current)
        return (r.0, r.1, r.2) > (c.0, c.1, c.2)
    }

    static func trustedReleaseURL(from rawURL: String) -> URL? {
        guard let url = URL(string: rawURL),
              url.scheme == "https",
              url.host?.caseInsensitiveCompare("github.com") == .orderedSame else {
            return nil
        }

        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 5,
              !components.contains("."),
              !components.contains(".."),
              components[0].caseInsensitiveCompare("gradigit") == .orderedSame,
              components[1].caseInsensitiveCompare("LiquidBar") == .orderedSame,
              components[2] == "releases",
              components[3] == "tag" else {
            return nil
        }
        return url
    }

    @MainActor
    static func openReleasePage(url: String) {
        guard let u = trustedReleaseURL(from: url) else { return }
        NSWorkspace.shared.open(u)
    }
}
