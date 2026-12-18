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
        settings.value.desktopWidth = 520
        settings.value.desktopLineMode = .double
        settings.value.desktopBackground = .custom
        settings.value.desktopCustomTint = DesktopLyricTint(0xBA85C1)
        settings.value.miniPinned = true
        XCTAssertEqual(ListeningPreferencesModel(defaults: defaults).value, settings.value)
    }

    @MainActor func testRestoredStyleKeepsUsableBounds() throws {
        let suite = "ListeningPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ListeningPreferencesModel(defaults: defaults)
        settings.value.desktopTransparency = -5
        settings.value.desktopFontSize = 900
        settings.value.desktopWidth = 900
        let restored = ListeningPreferencesModel(defaults: defaults)
        XCTAssertEqual(restored.value.desktopTransparency, 0)
        XCTAssertEqual(restored.value.desktopFontSize, 42)
        XCTAssertEqual(restored.value.desktopWidth, 780)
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
        settings.value.desktopWidth = 520
        settings.value.desktopLineMode = .double
        settings.value.desktopBackground = .clear
        settings.value.desktopCustomTint = DesktopLyricTint(0xBA85C1)
        settings.resetDesktopStyle()
        XCTAssertTrue(settings.value.desktopLyrics)
        XCTAssertTrue(settings.value.desktopLocked)
        XCTAssertEqual(settings.value.desktopTransparency, 0.15)
        XCTAssertEqual(settings.value.desktopFontSize, 23)
        XCTAssertEqual(settings.value.desktopLineMode, .single)
        XCTAssertEqual(settings.value.desktopWidth, 420)
        XCTAssertEqual(settings.value.desktopBackground, .graphite)
        XCTAssertEqual(settings.value.desktopCustomTint, ListeningPreferences.defaultDesktopTint)
    }

    func testExistingPreferencesOpenInCompactModeKeepingPreviousValues() throws {
        let data = Data("""
            {"menuLyrics":true,"desktopLyrics":true,"desktopLocked":true,
             "desktopTransparency":0.5,"desktopFontSize":18,"miniPinned":true}
            """.utf8)
        let migrated = try JSONDecoder().decode(ListeningPreferences.self, from: data)
        XCTAssertTrue(migrated.desktopLocked)
        XCTAssertTrue(migrated.miniPinned)
        XCTAssertEqual(migrated.desktopTransparency, 0.5)
        XCTAssertEqual(migrated.desktopFontSize, 18)
        XCTAssertEqual(migrated.desktopWidth, 420)
        XCTAssertEqual(migrated.desktopLineMode, .single)
        XCTAssertEqual(migrated.desktopBackground, .graphite)
        XCTAssertEqual(migrated.desktopTint, ListeningPreferences.defaultDesktopTint)
        XCTAssertEqual(migrated.desktopPanelSize(availableWidth: 410), CGSize(width: 386, height: 38))
        var double = migrated
        double.desktopLineMode = .double
        XCTAssertGreaterThan(double.desktopPanelSize(availableWidth: 410).height, 38)
    }

    func testDesktopBackgroundCanBeRemovedAndRetainsItsCustomColor() {
        var settings = ListeningPreferences()
        settings.desktopBackground = .custom
        let custom = DesktopLyricTint(0xC8EAFF)
        settings.desktopCustomTint = custom
        XCTAssertEqual(settings.desktopTint, custom)
        XCTAssertTrue(custom.prefersDarkText(opacity: 0.85))
        XCTAssertFalse(custom.prefersDarkText(opacity: 0.25))
        XCTAssertFalse(ListeningPreferences.defaultDesktopTint.prefersDarkText(opacity: 1))
        settings.desktopBackground = .clear
        XCTAssertNil(settings.desktopTint)
        settings.desktopBackground = .custom
        XCTAssertEqual(settings.desktopTint, custom)
    }

    func testDesktopUsesActualLyricsAcrossBlanksAndSeeks() throws {
        let document = try LyricsDocument.parse(Data("[00:03]第一句\n[00:03]译文\n[00:05]\n[00:09]\n[00:12]第二句\n[00:15]第三句".utf8))
        XCTAssertEqual(document.desktopLines(at: 1).current, "")
        XCTAssertEqual(document.desktopLines(at: 1).next, "")
        XCTAssertEqual(document.desktopLines(at: 9).current, "第一句 译文")
        XCTAssertEqual(document.desktopLines(at: 9).next, "第二句")
        XCTAssertEqual(document.desktopLines(at: 12).current, "第二句")
        XCTAssertEqual(document.desktopLines(at: 15).next, "")
        XCTAssertEqual(document.desktopLines(at: 4).current, "第一句 译文")
        let plain = try LyricsDocument.parse(Data("第一段\n\n第二段".utf8))
        XCTAssertEqual(plain.desktopLines(at: 4).next, "第二段")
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

    func testMenuBarKeepsPreviousLyricThroughBlankIntervalsAndRespectsBackwardSeek() throws {
        let doc = try LyricsDocument.parse(Data("[00:03]第一句\n[00:05]\n[00:20]\n[00:30]第二句".utf8))
        XCTAssertNil(doc.menuBarLine(at: 2))
        XCTAssertEqual(doc.menuBarLine(at: 6), "第一句")
        XCTAssertEqual(doc.menuBarLine(at: 29), "第一句")
        XCTAssertEqual(doc.menuBarLine(at: 30), "第二句")
        XCTAssertNil(doc.menuBarLine(at: 1))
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

    func testVolumeOpensOnTheRightAndFlipsAtTheScreenEdge() {
        let screen = NSRect(x: 0, y: 24, width: 900, height: 700)
        let center = NSRect(x: 460, y: 300, width: 370, height: 135)
        let anchor = NSRect(x: 785, y: 310, width: 30, height: 28)
        let size = NSSize(width: 58, height: 114)
        let right = MiniVolumePosition(anchor: anchor, parent: center, screen: screen, size: size)
        XCTAssertTrue(right.onRight)
        XCTAssertEqual(right.frame.minX, center.maxX + 5)
        XCTAssertEqual(right.frame.maxY - right.tipY, anchor.midY)
        XCTAssertTrue(screen.contains(right.frame))

        let nearRight = center.offsetBy(dx: 53, dy: -270)
        let nearBottomAnchor = anchor.offsetBy(dx: 53, dy: -270)
        let left = MiniVolumePosition(anchor: nearBottomAnchor, parent: nearRight, screen: screen, size: size)
        XCTAssertFalse(left.onRight)
        XCTAssertEqual(left.frame.maxX, nearRight.minX - 5)
        XCTAssertEqual(left.frame.minY, screen.minY + 5)
        XCTAssertEqual(left.frame.maxY - left.tipY, nearBottomAnchor.midY)
        XCTAssertTrue(screen.contains(left.frame))
    }

    @MainActor func testDesktopLyricsDragMovesAnUnlockedPanelOnly() throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let window = NSPanel(contentRect: NSRect(x: screen.midX - 175, y: screen.midY - 50, width: 350, height: 100),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let drag = LyricWindowDrag.DragView(frame: NSRect(origin: .zero, size: window.frame.size))
        window.contentView = drag
        let origin = window.frame.origin
        func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        drag.mouseDown(with: try mouse(.leftMouseDown, x: 30, y: 30))
        drag.mouseDragged(with: try mouse(.leftMouseDragged, x: 65, y: 47))
        drag.mouseUp(with: try mouse(.leftMouseUp, x: 30, y: 30))
        XCTAssertEqual(window.frame.origin.x, origin.x + 35, accuracy: 0.5)
        XCTAssertEqual(window.frame.origin.y, origin.y + 17, accuracy: 0.5)

        let moved = window.frame.origin
        drag.locked = true
        drag.mouseDown(with: try mouse(.leftMouseDown, x: 30, y: 30))
        drag.mouseDragged(with: try mouse(.leftMouseDragged, x: 65, y: 47))
        drag.mouseUp(with: try mouse(.leftMouseUp, x: 65, y: 47))
        XCTAssertEqual(window.frame.origin, moved)
    }
}
