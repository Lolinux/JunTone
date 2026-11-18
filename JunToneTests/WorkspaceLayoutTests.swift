import AppKit
import XCTest
@testable import JunTone

@MainActor
final class WorkspaceLayoutTests: XCTestCase {
    private func preferences() throws -> WorkspaceLayoutPreferences {
        let name = "JunToneTests.Layout.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return WorkspaceLayoutPreferences(defaults: defaults)
    }

    func testAbsentPreferencesUseOriginalLayoutWithoutWriting() throws {
        let preferences = try preferences()
        let model = WorkspaceLayoutModel(preferences: preferences)
        XCTAssertEqual(model.value, WorkspaceLayout())
        XCTAssertNil(preferences.defaults.data(forKey: WorkspaceLayoutPreferences.key))
    }

    func testPanelVisibilityIsExclusiveAndRestoresAfterReopening() throws {
        let preferences = try preferences(), first = WorkspaceLayoutModel(preferences: preferences)
        first.setPanel(.lyrics)
        XCTAssertEqual(WorkspaceLayoutModel(preferences: preferences).value.panel, .lyrics)
        first.setPanel(.queue)
        XCTAssertEqual(WorkspaceLayoutModel(preferences: preferences).value.panel, .queue)
        first.setPanel(nil)
        XCTAssertNil(WorkspaceLayoutModel(preferences: preferences).value.panel)
    }

    func testIndependentPanelWidthsSurviveSwitchingAndReopening() throws {
        let preferences = try preferences(), model = WorkspaceLayoutModel(preferences: preferences)
        model.setPanelWidth(460, for: .lyrics)
        model.setPanelWidth(410, for: .queue)
        model.setPanel(.lyrics); model.setPanel(.queue)
        let reopened = WorkspaceLayoutModel(preferences: preferences)
        XCTAssertEqual(reopened.value.lyricsWidth, 460)
        XCTAssertEqual(reopened.value.queueWidth, 410)
        XCTAssertEqual(reopened.value.panel, .queue)
    }

    func testHiddenSidebarRetainsWidthOnReopening() throws {
        let preferences = try preferences(), model = WorkspaceLayoutModel(preferences: preferences)
        model.setSidebarWidth(241)
        model.setSidebarVisible(false)
        let reopened = WorkspaceLayoutModel(preferences: preferences)
        XCTAssertFalse(reopened.value.sidebarVisible)
        XCTAssertEqual(reopened.value.sidebarWidth, 241)
        reopened.setSidebarVisible(true)
        XCTAssertEqual(preferences.load().sidebarWidth, 241)
        XCTAssertTrue(preferences.load().sidebarVisible)
    }

    func testSizesRejectNonFiniteValuesAndClampUnreasonableSavedValues() throws {
        let preferences = try preferences()
        var invalid = WorkspaceLayout()
        invalid.sidebarWidth = 30_000; invalid.queueWidth = -100; invalid.lyricsWidth = 9_000
        preferences.save(invalid)
        let reopened = WorkspaceLayoutModel(preferences: preferences)
        XCTAssertEqual(reopened.value.sidebarWidth, 280)
        XCTAssertEqual(reopened.value.queueWidth, 280)
        XCTAssertEqual(reopened.value.lyricsWidth, 640)
        reopened.setSidebarWidth(.nan)
        reopened.setPanelWidth(.infinity, for: .lyrics)
        reopened.setPanelWidth(-.infinity, for: .queue)
        XCTAssertEqual(reopened.value.sidebarWidth, 190)
        XCTAssertEqual(reopened.value.lyricsWidth, 360)
        XCTAssertEqual(reopened.value.queueWidth, 320)
    }

    func testWindowConstraintDoesNotOverwritePreferredPanelWidth() throws {
        let preferences = try preferences(), model = WorkspaceLayoutModel(preferences: preferences)
        model.setPanelWidth(600, for: .lyrics)
        XCTAssertEqual(model.value.visibleWidth(for: .lyrics, available: 330), 330)
        XCTAssertEqual(model.value.visibleWidth(for: .lyrics, available: -10), 0)
        XCTAssertEqual(model.value.visibleWidth(for: .lyrics, available: 900), 600)
        XCTAssertEqual(preferences.load().lyricsWidth, 600)
    }

    func testInvalidAndFuturePreferencesFallBackWithoutAutomaticOverwrite() throws {
        let preferences = try preferences()
        var future = WorkspaceLayout(); future.version = 50
        for data in [Data("invalid".utf8), try JSONEncoder().encode(future)] {
            preferences.defaults.set(data, forKey: WorkspaceLayoutPreferences.key)
            XCTAssertEqual(WorkspaceLayoutModel(preferences: preferences).value, WorkspaceLayout())
            XCTAssertEqual(preferences.defaults.data(forKey: WorkspaceLayoutPreferences.key), data)
        }
    }

    func testResetRestoresLayoutWithoutChangingOtherPreferences() throws {
        let preferences = try preferences(), model = WorkspaceLayoutModel(preferences: preferences)
        preferences.defaults.set("repeatAll", forKey: "playback.mode")
        model.setSidebarWidth(250); model.setSidebarVisible(false)
        model.setPanelWidth(580, for: .lyrics); model.setPanel(.lyrics)
        model.reset()
        XCTAssertEqual(WorkspaceLayoutModel(preferences: preferences).value, WorkspaceLayout())
        XCTAssertEqual(preferences.defaults.string(forKey: "playback.mode"), "repeatAll")
    }

    func testNativeSidebarRestoresPreferredDividerWithoutSavingConstraintChanges() async throws {
        let preferences = try preferences(), model = WorkspaceLayoutModel(preferences: preferences)
        model.setSidebarWidth(240)
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        split.isVertical = true
        split.arrangesAllSubviews = false
        // macOS split views can contain decoration views before the panes.
        split.addSubview(NSView(frame: .zero))
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: 190, height: 500))
        let detail = NSView(frame: NSRect(x: 191, y: 0, width: 709, height: 500))
        split.addArrangedSubview(sidebar); split.addArrangedSubview(detail)
        let observer = NativeSidebarLayoutObserver.Observer(layout: model)
        sidebar.addSubview(observer)
        let window = NSWindow(contentRect: split.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = split
        defer { window.close() }
        for _ in 0..<50 {
            if abs(sidebar.frame.width - 240) < 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sidebar.frame.width, 240, accuracy: 1)
        split.setPosition(200, ofDividerAt: 0)
        XCTAssertEqual(preferences.load().sidebarWidth, 240)
        model.setSidebarVisible(false); observer.restoreIfNeeded()
        model.setSidebarVisible(true); observer.restoreIfNeeded()
        for _ in 0..<50 {
            if abs(sidebar.frame.width - 240) < 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sidebar.frame.width, 240, accuracy: 1)
    }
}
