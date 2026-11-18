import Foundation
import Observation

enum FloatingMusicPanel: String, Codable, Sendable { case queue, lyrics }

/// Preferences contain presentation only, never songs, bookmarks or playback.
struct WorkspaceLayout: Codable, Equatable, Sendable {
    static let sidebarRange = 160.0...280.0
    static let panelRange = 280.0...640.0
    var version = 1
    var sidebarVisible = true
    var sidebarWidth = 190.0
    var queueWidth = 320.0
    var lyricsWidth = 360.0
    var panel: FloatingMusicPanel?

    func normalized() -> Self {
        var value = self
        value.version = 1
        value.sidebarWidth = Self.clamp(sidebarWidth, to: Self.sidebarRange, fallback: 190)
        value.queueWidth = Self.clamp(queueWidth, to: Self.panelRange, fallback: 320)
        value.lyricsWidth = Self.clamp(lyricsWidth, to: Self.panelRange, fallback: 360)
        return value
    }

    func width(for panel: FloatingMusicPanel) -> Double { panel == .queue ? queueWidth : lyricsWidth }

    func visibleWidth(for panel: FloatingMusicPanel, available: Double) -> Double {
        // Temporary window constraints must not overwrite the user's preference.
        guard available.isFinite else { return width(for: panel) }
        return min(width(for: panel), max(0, available))
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(max(value.rounded(), range.lowerBound), range.upperBound) : fallback
    }
}

@MainActor
struct WorkspaceLayoutPreferences {
    static let key = "workspace.layout.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> WorkspaceLayout {
        guard let data = defaults.data(forKey: Self.key) else { return WorkspaceLayout() }
        do {
            let value = try JSONDecoder().decode(WorkspaceLayout.self, from: data)
            guard value.version == 1 else {
                AppLog.persistence.warning("Unknown layout preference version; using defaults")
                return WorkspaceLayout()
            }
            return value.normalized()
        } catch {
            AppLog.persistence.warning("Invalid layout preferences; using defaults")
            return WorkspaceLayout()
        }
    }

    func save(_ value: WorkspaceLayout) {
        do { defaults.set(try JSONEncoder().encode(value.normalized()), forKey: Self.key) }
        catch { AppLog.persistence.error("Layout preferences could not be encoded") }
    }
}

@MainActor
@Observable
final class WorkspaceLayoutModel {
    private(set) var value: WorkspaceLayout
    @ObservationIgnored private let preferences: WorkspaceLayoutPreferences

    init(preferences: WorkspaceLayoutPreferences = WorkspaceLayoutPreferences()) {
        self.preferences = preferences
        value = preferences.load()
    }

    func setSidebarVisible(_ visible: Bool) { update { $0.sidebarVisible = visible } }
    func setSidebarWidth(_ width: Double) { update { $0.sidebarWidth = width } }
    func setPanel(_ panel: FloatingMusicPanel?) { update { $0.panel = panel } }
    func setPanelWidth(_ width: Double, for panel: FloatingMusicPanel) {
        update { if panel == .queue { $0.queueWidth = width } else { $0.lyricsWidth = width } }
    }
    func reset() { update { $0 = WorkspaceLayout() } }

    private func update(_ change: (inout WorkspaceLayout) -> Void) {
        var next = value
        change(&next)
        next = next.normalized()
        guard next != value else { return }
        value = next
        preferences.save(next)
    }
}
