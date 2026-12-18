import SwiftUI

struct InterfaceStyle: Codable, Equatable, Sendable {
    enum Size: String, Codable, CaseIterable {
        case small, standard, large
        var points: CGFloat {
            switch self { case .small: 12; case .standard: 13; case .large: 16 }
        }
    }
    enum Density: String, Codable, CaseIterable { case compact, standard, spacious }
    var size: Size = .standard
    var density: Density = .standard

    var rowHeight: CGFloat {
        let base: CGFloat = switch density { case .compact: 38; case .standard: 44; case .spacious: 54 }
        return base + max(0, size.points - 13) * 3
    }
    var queueHeight: CGFloat { rowHeight + 6 }
    var body: Font { .system(size: size.points) }
    var caption: Font { .system(size: size.points - 2) }
    var heading: Font { .system(size: size.points + 3, weight: .semibold) }
}

extension EnvironmentValues {
    @Entry var interfaceStyle = InterfaceStyle()
}

struct LyricStyle: Equatable, Codable, Sendable {
    enum Face: String, Codable { case system, song, kai }
    enum Weight: String, Codable { case regular, medium, bold }
    enum Placement: String, Codable { case leading, center, trailing }
    enum Highlight: String, Codable {
        case accent, primary, orange, teal

        func color(in scheme: ColorScheme, primary: Color = .primary) -> Color {
            switch self {
            case .accent: .accentColor
            case .primary: primary
            case .orange: scheme == .dark ? .orange : Color(red: 0.72, green: 0.29, blue: 0.02)
            case .teal: scheme == .dark ? .mint : Color(red: 0, green: 0.42, blue: 0.39)
            }
        }
    }
    static let sizes = 13...32
    static let spacings = 4...28
    var face: Face = .system
    var size = 17
    var weight: Weight = .regular
    var spacing = 14
    var alignment: Placement = .leading
    var highlight: Highlight = .accent
    var hideBlanks = true
}

struct AppearancePreferences: Codable, Equatable {
    enum Theme: String, Codable {
        case system, light, dark
        var colorScheme: ColorScheme? {
            switch self { case .system: nil; case .light: .light; case .dark: .dark }
        }
    }
    var theme: Theme = .system
    var interface = InterfaceStyle()
    var lyrics = LyricStyle()
}

@MainActor @Observable
final class AppearanceModel {
    enum Page { case interface, lyrics, audio, equalizer, online }
    static let key = "workspace.appearance.v1"
    private let defaults: UserDefaults
    var page: Page = .interface
    var value: AppearancePreferences {
        didSet {
            guard value != oldValue else { return }
            do { defaults.set(try JSONEncoder().encode(value), forKey: Self.key) }
            catch { AppLog.persistence.error("Appearance preferences could not be encoded") }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved = AppearancePreferences()
        if let data = defaults.data(forKey: Self.key) {
            do {
                saved = try JSONDecoder().decode(AppearancePreferences.self, from: data)
                saved.lyrics.size = min(max(saved.lyrics.size, LyricStyle.sizes.lowerBound), LyricStyle.sizes.upperBound)
                saved.lyrics.spacing = min(max(saved.lyrics.spacing, LyricStyle.spacings.lowerBound), LyricStyle.spacings.upperBound)
            } catch { AppLog.persistence.warning("Invalid appearance preferences; using defaults") }
        }
        value = saved
    }

    func reset(_ page: Page) {
        switch page {
        case .interface:
            var reset = AppearancePreferences()
            reset.lyrics = value.lyrics
            value = reset
        case .lyrics: value.lyrics = LyricStyle()
        case .audio, .equalizer, .online: break // Output preferences are stored separately.
        }
    }
}

extension View {
    func workspaceAppearance(_ preferences: AppearancePreferences) -> some View {
        self.environment(\.interfaceStyle, preferences.interface)
            .font(preferences.interface.body)
            .preferredColorScheme(preferences.theme.colorScheme)
    }
}
