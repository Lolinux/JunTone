import Foundation
import Observation

struct ListeningPreferences: Codable, Equatable {
    static let fontSizes = 14.0...42.0

    enum VolumeLayout: String, Codable, CaseIterable, Identifiable {
        case horizontal, vertical
        var id: Self { self }
        var title: String { self == .horizontal ? "横向" : "纵向" }
    }

    var menuLyrics = false
    var desktopLyrics = false
    var desktopLocked = false
    var desktopTransparency = 0.15
    var desktopFontSize = 23.0
    var miniPinned = false
    var volumeLayout = VolumeLayout.horizontal

    var normalized: Self {
        var copy = self
        copy.desktopTransparency = desktopTransparency.isFinite ? min(1, max(0, desktopTransparency)) : 0.15
        copy.desktopFontSize = desktopFontSize.isFinite
            ? min(Self.fontSizes.upperBound, max(Self.fontSizes.lowerBound, desktopFontSize)) : 23
        return copy
    }
}

@MainActor
@Observable
final class ListeningPreferencesModel {
    private static let key = "JunTone.ListeningPreferences.v1"
    private let defaults: UserDefaults

    var value: ListeningPreferences {
        didSet {
            guard oldValue != value else { return }
            do {
                defaults.set(try JSONEncoder().encode(value.normalized), forKey: Self.key)
            } catch {
                AppLog.persistence.error("Listening preferences could not be encoded")
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            do {
                value = try JSONDecoder().decode(ListeningPreferences.self, from: data).normalized
            } catch {
                value = ListeningPreferences()
                AppLog.persistence.warning("Listening preferences could not be read")
            }
        } else {
            value = ListeningPreferences()
        }
    }

    func resetDesktopStyle() {
        var updated = value
        updated.desktopTransparency = ListeningPreferences().desktopTransparency
        updated.desktopFontSize = ListeningPreferences().desktopFontSize
        value = updated
    }
}

struct ListeningLyricLines: Equatable {
    let current: String
    let next: String

    init(_ document: LyricsDocument?, at position: TimeInterval) {
        guard let document else { current = ""; next = ""; return }
        if document.isTimed {
            let active = document.activeIndex(at: position)
            current = active.map { document.lines[$0].text } ?? ""
            let following = (active ?? -1) + 1
            next = document.lines.indices.contains(following) ? document.lines[following].text : ""
        } else {
            current = document.lines.first?.text ?? ""
            next = document.lines.dropFirst().first?.text ?? ""
        }
    }
}
