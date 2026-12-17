import Foundation
import Testing
@testable import LiquidBar

@Suite("Settings help")
struct SettingsHelpTests {
    private func table(_ name: String, _ localization: String) throws -> [String: String] {
        let main = try #require(L10n.resourceURL(forLocalization: localization))
        let url = main.deletingLastPathComponent().appendingPathComponent(name + ".strings")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        return try #require(plist as? [String: String])
    }

    @Test func helpTablesMatchAndCoverEveryText() throws {
        let english = try table(SettingsHelp.table, "en")
        let korean = try table(SettingsHelp.table, "ko")
        #expect(Set(english.keys) == Set(korean.keys))
        #expect(korean.values.allSatisfy { !$0.isEmpty })
        for text in Array(SettingsHelp.tips.values) + SettingsHelp.tabs {
            #expect(english[text] == text)
            #expect(korean[text] != nil && korean[text] != text)
        }
        #expect(SettingsHelp.tabs.count == 6)
    }

    @Test func everyTippedSettingIsARealInterfaceString() throws {
        let interface = try table("Localizable", "en")
        for label in SettingsHelp.tips.keys {
            #expect(interface[label] != nil, "no interface string for \(label)")
        }
    }

    @Test func koreanHelpResolves() {
        let tip = SettingsHelp.tips["Launch at login"]!
        #expect(L10n.tr(tip, table: SettingsHelp.table) == tip)
        #expect(L10n.tr("Clear glass", localeIdentifier: "ko") == "투명")
        #expect(L10n.tr("Clear", localeIdentifier: "ko") != L10n.tr("Clear glass", localeIdentifier: "ko"))
    }

    @Test func desktopBadgeIsOffByDefault() throws {
        #expect(Config().showDesktopBadge == false)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let legacy = try decoder.decode(Config.self, from: Data(try JSONEncoder.liquidBarConfigData(Config())))
        #expect(legacy.showDesktopBadge == false)
    }
}

private extension JSONEncoder {
    /// A config file written before show_desktop_badge existed.
    static func liquidBarConfigData(_ config: Config) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var object = try #require(try JSONSerialization.jsonObject(with: encoder.encode(config)) as? [String: Any])
        object.removeValue(forKey: "show_desktop_badge")
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test @MainActor func settingsTooltipsAppearAtOnceAndRestoreTheUsualDelay() throws {
        let normal = try #require(SettingsHelp.currentToolTipDelay)
        SettingsHelp.useQuickToolTips(true)
        #expect(SettingsHelp.currentToolTipDelay == SettingsHelp.quickToolTipDelay)
        SettingsHelp.useQuickToolTips(true)
        SettingsHelp.useQuickToolTips(false)
        #expect(SettingsHelp.currentToolTipDelay == normal)
    }
}
