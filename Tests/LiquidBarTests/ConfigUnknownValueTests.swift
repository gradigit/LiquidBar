import Foundation
import Testing
@testable import LiquidBar

@Suite("Config with values from another version")
struct ConfigUnknownValueTests {
    private func decode(_ object: [String: Any]) throws -> Config {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Config.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func encoded(_ config: Config) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try #require(try JSONSerialization.jsonObject(with: encoder.encode(config)) as? [String: Any])
    }

    /// The grid became the default in v2.1.0. Earlier versions saved the carousel on
    /// first launch, and updating must not change anyone's switcher.
    @Test func aSavedCarouselOutlivesTheGridDefault() throws {
        var object = try encoded(Config())
        #expect(try decode(object).switcherLayoutStyle == .overviewGrid)
        object["switcher_layout_style"] = "hero_carousel"
        #expect(try decode(object).switcherLayoutStyle == .heroCarousel)
    }

    @Test func anUnknownOptionKeepsEveryOtherSetting() throws {
        var config = Config()
        config.showDesktopBadge = true
        config.groupByApp = false
        var object = try encoded(config)
        // Written by a newer build with a switcher style this version lacks.
        object["switcher_layout_style"] = "a_later_layout"
        object["bar_style"] = 42

        let loaded = try decode(object)
        #expect(loaded.switcherLayoutStyle == Config().switcherLayoutStyle)
        #expect(loaded.barStyle == Config().barStyle)
        #expect(loaded.showDesktopBadge)
        #expect(!loaded.groupByApp)
        #expect(loaded.windowCommandHotkeys == config.windowCommandHotkeys)
    }
}
