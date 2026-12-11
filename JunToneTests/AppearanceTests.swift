import XCTest
@testable import JunTone

@MainActor
final class AppearanceTests: XCTestCase {
    private func store() throws -> UserDefaults {
        let name = "JunToneTests.Appearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testPreferencesRestoreBothSectionsAndResetIndependently() throws {
        let defaults = try store()
        let model = AppearanceModel(defaults: defaults)
        XCTAssertEqual(model.value.interface.rowHeight, 44)
        XCTAssertNil(defaults.data(forKey: AppearanceModel.key))
        model.value.theme = .dark
        model.value.interface.size = .large
        model.value.interface.density = .compact
        model.value.lyrics = LyricStyle(face: .song, size: 23, weight: .bold, spacing: 9,
                                        alignment: .center, highlight: .orange, hideBlanks: false)
        let reopened = AppearanceModel(defaults: defaults)
        XCTAssertEqual(reopened.value, model.value)
        reopened.reset(.interface)
        XCTAssertEqual(reopened.value.theme, .system)
        XCTAssertEqual(reopened.value.interface, InterfaceStyle())
        XCTAssertEqual(reopened.value.lyrics, model.value.lyrics)
        reopened.reset(.lyrics)
        XCTAssertEqual(AppearanceModel(defaults: defaults).value, AppearancePreferences())
    }

    func testDamagedSettingsFallBackWithoutOverwritingAndSizesAreBounded() throws {
        let defaults = try store()
        let bad = Data("invalid".utf8)
        defaults.set(bad, forKey: AppearanceModel.key)
        let model = AppearanceModel(defaults: defaults)
        XCTAssertEqual(model.value, AppearancePreferences())
        XCTAssertEqual(defaults.data(forKey: AppearanceModel.key), bad)
        var value = model.value
        value.lyrics.size = 1000
        value.lyrics.spacing = -1
        defaults.set(try JSONEncoder().encode(value), forKey: AppearanceModel.key)
        let style = AppearanceModel(defaults: defaults).value.lyrics
        XCTAssertEqual(style.size, LyricStyle.sizes.upperBound)
        XCTAssertEqual(style.spacing, LyricStyle.spacings.lowerBound)
    }

    func testEveryDensityFitsTwoLinesAndGrowsWithSize() {
        for size in InterfaceStyle.Size.allCases {
            let heights = InterfaceStyle.Density.allCases.map { InterfaceStyle(size: size, density: $0).rowHeight }
            XCTAssertLessThan(heights[0], heights[1])
            XCTAssertLessThan(heights[1], heights[2])
            XCTAssertGreaterThanOrEqual(heights[0], size.points * 2.5 + 4)
        }
    }
}
