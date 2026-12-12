import AppKit
import XCTest
@testable import JunTone

final class ListeningPreferencesTests: XCTestCase {
    @MainActor func testListeningOptionsSurviveANewModel() throws {
        let suite = "ListeningPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ListeningPreferencesModel(defaults: defaults)
        XCTAssertFalse(settings.value.menuLyrics)
        XCTAssertFalse(settings.value.desktopLyrics)
        settings.value.menuLyrics = true
        settings.value.desktopLyrics = true
        settings.value.desktopLocked = true
        settings.value.desktopTransparency = 1
        settings.value.desktopFontSize = 36
        settings.value.miniPinned = true
        settings.value.volumeLayout = .vertical
        XCTAssertEqual(ListeningPreferencesModel(defaults: defaults).value, settings.value)
    }

    @MainActor func testRestoredStyleKeepsUsableBounds() throws {
        let suite = "ListeningPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ListeningPreferencesModel(defaults: defaults)
        settings.value.desktopTransparency = -5
        settings.value.desktopFontSize = 900
        let restored = ListeningPreferencesModel(defaults: defaults)
        XCTAssertEqual(restored.value.desktopTransparency, 0)
        XCTAssertEqual(restored.value.desktopFontSize, 42)
    }

    @MainActor func testResetStyleKeepsTheDesktopWindowOpenAndLocked() throws {
        let suite = "ListeningPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ListeningPreferencesModel(defaults: defaults)
        settings.value.desktopLyrics = true
        settings.value.desktopLocked = true
        settings.value.desktopTransparency = 0.8
        settings.value.desktopFontSize = 32
        settings.resetDesktopStyle()
        XCTAssertTrue(settings.value.desktopLyrics)
        XCTAssertTrue(settings.value.desktopLocked)
        XCTAssertEqual(settings.value.desktopTransparency, 0.15)
        XCTAssertEqual(settings.value.desktopFontSize, 23)
    }

    func testTimedLyricsUpdateAcrossSeeksAndHonorBlankIntervals() throws {
        let doc = try LyricsDocument.parse(Data("[00:03]第一句\n[00:05]\n[00:09]第二句\n[00:12]结束".utf8))
        XCTAssertEqual(ListeningLyricLines(doc, at: 1).next, "第一句")
        XCTAssertEqual(ListeningLyricLines(doc, at: 5).current, "")
        XCTAssertEqual(ListeningLyricLines(doc, at: 8).next, "第二句")
        XCTAssertEqual(ListeningLyricLines(doc, at: 9).current, "第二句")
        XCTAssertEqual(ListeningLyricLines(doc, at: 3).current, "第一句")
        XCTAssertEqual(ListeningLyricLines(doc, at: 14).next, "")
    }

    func testPlainLyricsStayReadableWithoutInventingTiming() throws {
        let doc = try LyricsDocument.parse(Data("先显示一句\n再显示一句".utf8))
        let lines = ListeningLyricLines(doc, at: 60)
        XCTAssertEqual(lines.current, "先显示一句")
        XCTAssertEqual(lines.next, "再显示一句")
        XCTAssertEqual(lines, ListeningLyricLines(doc, at: 0))
    }

    @MainActor func testMenuBarCaptionFitsAndFlattensMultilineLyrics() {
        let font = NSFont.menuBarFont(ofSize: 0)
        XCTAssertEqual(ListeningSurfaces.statusText("第一句\n译文", font: font), "第一句 译文")
        let long = ListeningSurfaces.statusText(String(repeating: "🎶这是一句歌词", count: 25), font: font)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertLessThanOrEqual((long as NSString).size(withAttributes: [.font: font]).width, 176)
    }

    func testVolumeFloatsOutsidePlayerAtEitherScreenEdge() {
        let screen = NSRect(x: 0, y: 24, width: 900, height: 700)
        let center = NSRect(x: 460, y: 300, width: 370, height: 135)
        let anchor = NSRect(x: 785, y: 310, width: 30, height: 28)
        let below = MiniVolumePosition(anchor: anchor, parent: center, screen: screen,
                                       size: NSSize(width: 202, height: 48), vertical: false)
        XCTAssertFalse(below.above)
        XCTAssertLessThan(below.frame.maxY, center.minY)
        XCTAssertEqual(below.frame.minX + below.tipX, anchor.midX)

        let nearBottom = center.offsetBy(dx: 0, dy: -265)
        let above = MiniVolumePosition(anchor: anchor.offsetBy(dx: 0, dy: -265), parent: nearBottom,
                                       screen: screen, size: NSSize(width: 59, height: 150), vertical: true)
        XCTAssertTrue(above.above)
        XCTAssertGreaterThan(above.frame.minY, nearBottom.maxY)
        XCTAssertTrue(screen.contains(above.frame))
    }
}
