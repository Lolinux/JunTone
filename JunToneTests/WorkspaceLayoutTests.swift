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

        // The split view may still be collapsed when SwiftUI supplies the new template.
        model.setSidebarVisible(false)
        observer.restoreIfNeeded()
        sidebar.isHidden = true
        model.apply(LayoutPreset.standard.layout)
        observer.restoreIfNeeded()
        sidebar.isHidden = false
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: split)
        for _ in 0..<50 {
            if abs(sidebar.frame.width - 190) < 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sidebar.frame.width, 190, accuracy: 1)
    }
}

extension WorkspaceLayoutTests {
    func testLegacyCombinedLayoutRestoresOnlyLyricsAndPreservesBothWidths() throws {
        let prefs = try preferences()
        let old = #"{"version":1,"sidebarVisible":false,"sidebarWidth":217,"lyricsWidth":411,"queueWidth":350,"panel":"both"}"#
        prefs.defaults.set(Data(old.utf8), forKey: WorkspaceLayoutPreferences.key)
        let model = WorkspaceLayoutModel(preferences: prefs)
        XCTAssertEqual(model.value.panel, .lyrics)
        XCTAssertFalse(model.value.sidebarVisible)
        XCTAssertEqual(model.value.sidebarWidth, 217)
        XCTAssertEqual(model.value.lyricsWidth, 411)
        XCTAssertEqual(model.value.queueWidth, 350)
        model.setPanel(.queue)
        let reopened = WorkspaceLayoutModel(preferences: prefs)
        XCTAssertEqual(reopened.value.panel, .queue)
        XCTAssertEqual(reopened.value.lyricsWidth, 411)
        XCTAssertEqual(reopened.value.queueWidth, 350)
    }

    func testLegacyCombinedTemplateLoadsAndExportsAsLyricsOnly() throws {
        let prefs = try preferences()
        let old = #"{"version":1,"name":"书房","layout":{"version":1,"sidebarVisible":true,"sidebarWidth":220,"lyricsWidth":420,"queueWidth":320,"panel":"both"}}"#
        prefs.defaults.set(Data("[\(old)]".utf8), forKey: WorkspaceLayoutPreferences.templatesKey)
        let model = WorkspaceLayoutModel(preferences: prefs)
        let saved = try XCTUnwrap(model.templates.first)
        let imported = try LayoutTemplate.decode(Data(old.utf8))
        XCTAssertEqual(imported, saved)
        model.apply(saved)
        XCTAssertEqual(model.value.panel, .lyrics)
        XCTAssertEqual(model.selectedName, "书房")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: imported.encoded()) as? [String: Any])
        let layout = try XCTUnwrap(json["layout"] as? [String: Any])
        XCTAssertEqual(layout["panel"] as? String, "lyrics")
    }

    func testPresetsSwitchWithoutOverwritingSavedSnapshot() throws {
        let prefs = try preferences(), model = WorkspaceLayoutModel(preferences: prefs)
        model.setPanel(.queue)
        model.setPanelWidth(431, for: .queue)
        let snapshot = model.value
        try model.saveTemplate(named: "  书房  ")
        model.apply(LayoutPreset.listening.layout)
        XCTAssertFalse(model.value.sidebarVisible)
        XCTAssertEqual(model.value.panel, .lyrics)
        model.apply(LayoutPreset.organizing.layout)
        XCTAssertTrue(model.value.sidebarVisible)
        XCTAssertEqual(model.value.panel, .queue)
        model.reset()
        XCTAssertEqual(model.value, LayoutPreset.standard.layout)
        let reopened = WorkspaceLayoutModel(preferences: prefs)
        XCTAssertEqual(reopened.templates.map(\.name), ["书房"])
        let saved = try XCTUnwrap(reopened.templates.first)
        reopened.apply(saved.layout)
        XCTAssertEqual(WorkspaceLayoutModel(preferences: prefs).value, snapshot)
        try reopened.deleteTemplate(saved)
        XCTAssertTrue(WorkspaceLayoutModel(preferences: prefs).templates.isEmpty)
        XCTAssertEqual(reopened.value, snapshot)
    }

    func testTemplateNameConflictsAndLimitsDoNotReplaceTemplates() throws {
        let model = WorkspaceLayoutModel(preferences: try preferences())
        try model.saveTemplate(named: "Desk")
        for name in [" desk ", "默认", "专注听歌", "", "  ", "A\nB", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try model.saveTemplate(named: name))
        }
        XCTAssertEqual(model.templates.map(\.name), ["Desk"])
    }

    func testExportImportRoundTripAndDuplicateNameAreNonDestructive() throws {
        let model = WorkspaceLayoutModel(preferences: try preferences())
        model.apply(LayoutPreset.listening.layout)
        model.setPanelWidth(525, for: .lyrics)
        let expected = model.value
        try model.saveTemplate(named: "夜晚")
        let original = try XCTUnwrap(model.templates.first)
        let data = try original.encoded()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "name", "layout"])
        model.reset()
        let imported = try LayoutTemplate.decode(data)
        XCTAssertEqual(imported, original)
        XCTAssertEqual(model.suggestedName(for: imported.name), "夜晚 2")
        XCTAssertEqual(model.value, WorkspaceLayout())
        try model.saveTemplate(named: "夜晚 2", layout: imported.layout)
        XCTAssertEqual(model.value, expected)
        XCTAssertEqual(model.templates.count, 2)
    }

    func testInvalidTemplateFilesAreRejected() throws {
        let template = LayoutTemplate(name: "影院", layout: LayoutPreset.listening.layout)
        let data = try template.encoded()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for invalid in [Data(), Data("{}".utf8), Data(repeating: 32, count: 65537) + data] {
            XCTAssertThrowsError(try LayoutTemplate.decode(invalid))
        }
        for (key, value) in [("version", 2 as Any), ("name", "  " as Any)] {
            var changed = json
            changed[key] = value
            XCTAssertThrowsError(try LayoutTemplate.decode(JSONSerialization.data(withJSONObject: changed)))
        }
        let layout = try XCTUnwrap(json["layout"] as? [String: Any])
        for (key, value) in [("version", 3 as Any), ("panel", "unknown" as Any), ("queueWidth", -1 as Any)] {
            var changed = layout
            changed[key] = value
            json["layout"] = changed
            XCTAssertThrowsError(try LayoutTemplate.decode(JSONSerialization.data(withJSONObject: json)))
        }
    }

    func testCorruptTemplateCollectionCannotBeSilentlyReplaced() throws {
        let prefs = try preferences()
        let bytes = Data("bad".utf8)
        prefs.defaults.set(bytes, forKey: WorkspaceLayoutPreferences.templatesKey)
        let model = WorkspaceLayoutModel(preferences: prefs)
        XCTAssertThrowsError(try model.saveTemplate(named: "书房"))
        XCTAssertEqual(prefs.defaults.data(forKey: WorkspaceLayoutPreferences.templatesKey), bytes)
        XCTAssertTrue(model.templates.isEmpty)
    }
}

extension WorkspaceLayoutTests {
    func testFileRoundTripAndBoundedRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let item = LayoutTemplate(name: "整理 / 书房", layout: LayoutPreset.organizing.layout)
        try item.write(to: url)
        XCTAssertEqual(try LayoutTemplate.read(from: url), item)
        try (item.encoded() + Data(repeating: 32, count: LayoutTemplate.maximumBytes)).write(to: url)
        XCTAssertThrowsError(try LayoutTemplate.read(from: url))
    }
}

extension WorkspaceLayoutTests {
    func testIdenticalTemplatesKeepOneExplicitSelectionAcrossRestart() throws {
        let prefs = try preferences(), model = WorkspaceLayoutModel(preferences: prefs)
        try model.saveTemplate(named: "办公")
        try model.saveTemplate(named: "阅读")
        XCTAssertEqual(model.selectedName, "阅读")
        let reopened = WorkspaceLayoutModel(preferences: prefs)
        XCTAssertEqual(reopened.selectedName, "阅读")
        reopened.apply(try XCTUnwrap(reopened.templates.first))
        XCTAssertEqual(reopened.selectedName, "办公")
        reopened.setSidebarWidth(245)
        XCTAssertNil(reopened.selectedName)
        reopened.reset()
        XCTAssertEqual(reopened.selectedName, "默认")
    }
}
