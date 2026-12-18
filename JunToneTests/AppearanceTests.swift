import AppKit
import SwiftUI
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

    func testLyricHighlightsAdaptToCaptionBackgroundAndKeepItsBaseTextColor() {
        XCTAssertEqual(LyricStyle.Highlight.primary.color(in: .dark, primary: .white), .white)
        XCTAssertEqual(LyricStyle.Highlight.primary.color(in: .light, primary: .black), .black)
        XCTAssertEqual(LyricStyle.Highlight.accent.color(in: .dark), .accentColor)
        XCTAssertEqual(LyricStyle.Highlight.orange.color(in: .dark), .orange)
        XCTAssertEqual(LyricStyle.Highlight.teal.color(in: .dark), .mint)
        XCTAssertNotEqual(LyricStyle.Highlight.orange.color(in: .light), .orange)
        XCTAssertNotEqual(LyricStyle.Highlight.teal.color(in: .light), .mint)
    }

    func testLeavingCustomDesktopBackgroundClosesTheNativeColorPanel() async throws {
        let defaults = try store()
        let listening = ListeningPreferencesModel(defaults: defaults)
        listening.value.desktopBackground = .custom
        let model = AppearanceModel(defaults: defaults)
        model.page = .lyrics
        let engine = NativeAudioEngine()
        let settings = AppearanceSettings(model: model,
            output: AudioOutputModel(engine: engine, preferences: OutputPreferences(defaults: defaults)),
            playback: PlaybackModel(engine: engine), equalizer: EqualizerModel(engine: engine, defaults: defaults),
            listening: listening, onlineLyrics: OnlineLyricsSettings(defaults: defaults), recordings: RecordingSettings(defaults: defaults))
        let window = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 500, height: 658),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: settings)
        let panel = NSColorPanel.shared
        defer { panel.orderOut(nil); window.orderOut(nil) }
        window.orderFrontRegardless()
        window.displayIfNeeded()
        panel.orderFrontRegardless()
        XCTAssertTrue(panel.isVisible)

        listening.value.desktopBackground = .mist
        let deadline = ContinuousClock.now + .seconds(1)
        while panel.isVisible && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(panel.isVisible)
    }
}
