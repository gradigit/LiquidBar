import Foundation
import os

enum L10n {
    private static let tableName = "Localizable"
    nonisolated(unsafe) private static var languageOverride = OSAllocatedUnfairLock<String?>(initialState: nil)

    #if SWIFT_PACKAGE
    private static let resourceBundle: Bundle = {
        // A packaged AppKit executable carries the SwiftPM bundle under Contents/Resources.
        if let url = Bundle.main.url(forResource: "LiquidBar_LiquidBar", withExtension: "bundle"),
           let packaged = Bundle(url: url) {
            return packaged
        }
        return Bundle.module
    }()
    #else
    private static let resourceBundle = Bundle.main
    #endif

    static func tr(_ key: String, _ arguments: CVarArg...) -> String {
        localizedString(forKey: key, localeIdentifier: nil, arguments: arguments)
    }

    /// A string from another table, such as `SettingsHelp`.
    static func tr(_ key: String, table: String) -> String {
        localizedString(forKey: key, localeIdentifier: nil, arguments: [], table: table)
    }

    static func tr(_ key: String, localeIdentifier: String, _ arguments: CVarArg...) -> String {
        localizedString(forKey: key, localeIdentifier: localeIdentifier, arguments: arguments)
    }

    static func resourceURL(forLocalization localization: String) -> URL? {
        localizedBundle(localeIdentifier: localization)?.url(forResource: tableName, withExtension: "strings")
    }

    static func applyAppLanguage(_ language: AppLanguage) {
        languageOverride.withLock {
            $0 = language.localeIdentifier
        }
    }

    private static func localizedString(
        forKey key: String,
        localeIdentifier: String?,
        arguments: [CVarArg],
        table: String = tableName
    ) -> String {
        let effectiveLocaleIdentifier = localeIdentifier ?? languageOverride.withLock { $0 }
        let bundle = effectiveLocaleIdentifier.flatMap(localizedBundle(localeIdentifier:)) ?? resourceBundle
        let format = bundle.localizedString(forKey: key, value: nil, table: table)
        let value = format == key && bundle !== englishBundle ? englishFallback(forKey: key, table: table) : format
        guard !arguments.isEmpty else { return value }
        let locale = effectiveLocaleIdentifier.map(Locale.init(identifier:)) ?? Locale.current
        return String(format: value, locale: locale, arguments: arguments)
    }

    // Packaged localizations are immutable. Keep the cache bounded to the
    // supported overrides, and still read the selected language on each call.
    private static let englishBundle = resolveBundle(localeIdentifier: "en")
    private static let koreanBundle = resolveBundle(localeIdentifier: "ko")

    private static func englishFallback(forKey key: String, table: String = tableName) -> String {
        englishBundle?.localizedString(forKey: key, value: key, table: table) ?? key
    }

    private static func localizedBundle(localeIdentifier: String) -> Bundle? {
        switch localeIdentifier {
        case "en": return englishBundle
        case "ko": return koreanBundle
        default: return resolveBundle(localeIdentifier: localeIdentifier)
        }
    }

    private static func resolveBundle(localeIdentifier: String) -> Bundle? {
        for identifier in localeCandidates(for: localeIdentifier) {
            if let path = resourceBundle.path(forResource: identifier, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return nil
    }

    private static func localeCandidates(for localeIdentifier: String) -> [String] {
        let normalized = localeIdentifier.replacingOccurrences(of: "_", with: "-")
        let language = normalized.split(separator: "-").first.map(String.init)
        return [normalized, language].compactMap { $0 }.uniquedPreservingOrder()
    }
}

private extension Array where Element: Hashable {
    func uniquedPreservingOrder() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
