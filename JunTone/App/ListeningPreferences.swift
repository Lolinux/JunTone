import Foundation
import Observation

enum DesktopLyricBackground: String, CaseIterable, Codable {
    case graphite, midnight, mist, clear, custom

    var title: String {
        switch self {
        case .graphite: "石墨灰"
        case .midnight: "深海蓝"
        case .mist: "雾白"
        case .clear: "无底色"
        case .custom: "自定"
        }
    }
}

struct DesktopLyricTint: Codable, Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ rgb: UInt32) {
        self.init(red: UInt8(truncatingIfNeeded: rgb >> 16),
                  green: UInt8(truncatingIfNeeded: rgb >> 8), blue: UInt8(truncatingIfNeeded: rgb))
    }

    var components: (red: Double, green: Double, blue: Double) {
        (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
    }

    func prefersDarkText(opacity: Double) -> Bool {
        let rgb = components
        // Use the background over black as the darkest possible composite.
        func linear(_ channel: Double) -> Double {
            let value = channel * opacity
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
        return luminance >= 0.22
    }
}

struct ListeningPreferences: Codable, Equatable {
    enum DesktopLineMode: String, Codable { case single, double }

    static let fontSizes = 14.0...42.0
    static let desktopWidths = 300.0...780.0
    static let defaultDesktopTint = DesktopLyricTint(0x242528)

    var menuLyrics = false
    var desktopLyrics = false
    var desktopLocked = false
    var desktopTransparency = 0.15
    var desktopFontSize = 23.0
    var miniPinned = false
    // Earlier preferences omit these fields and keep their existing visibility and style.
    private var desktopLineModeOverride: DesktopLineMode?
    private var desktopWidthOverride: Double?
    private var desktopBackgroundOverride: DesktopLyricBackground?
    private var desktopTintOverride: DesktopLyricTint?

    var desktopBackground: DesktopLyricBackground {
        get { desktopBackgroundOverride ?? .graphite }
        set { desktopBackgroundOverride = newValue == .graphite ? nil : newValue }
    }

    var desktopCustomTint: DesktopLyricTint {
        get { desktopTintOverride ?? Self.defaultDesktopTint }
        set { desktopTintOverride = newValue == Self.defaultDesktopTint ? nil : newValue }
    }

    var desktopTint: DesktopLyricTint? {
        switch desktopBackground {
        case .graphite: Self.defaultDesktopTint
        case .midnight: DesktopLyricTint(0x152D49)
        case .mist: DesktopLyricTint(0xF0F2F5)
        case .clear: nil
        case .custom: desktopCustomTint
        }
    }

    var desktopLineMode: DesktopLineMode {
        get { desktopLineModeOverride ?? .single }
        set { desktopLineModeOverride = newValue == .single ? nil : newValue }
    }

    var desktopWidth: Double {
        get {
            guard let width = desktopWidthOverride, width.isFinite else { return 420 }
            return min(Self.desktopWidths.upperBound, max(Self.desktopWidths.lowerBound, width))
        }
        set { desktopWidthOverride = newValue.isFinite && newValue != 420 ? newValue : nil }
    }

    var desktopNextFontSize: Double { max(12, desktopFontSize * 0.65) }

    func desktopPanelSize(availableWidth: Double) -> CGSize {
        let width = min(desktopWidth, max(1, availableWidth - 24))
        var textHeight = ceil(desktopFontSize * 1.3)
        if desktopLineMode == .double { textHeight += 2 + ceil(desktopNextFontSize * 1.3) }
        return CGSize(width: width, height: max(38, textHeight + 12))
    }

    var normalized: Self {
        var copy = self
        copy.desktopTransparency = desktopTransparency.isFinite ? min(1, max(0, desktopTransparency)) : 0.15
        copy.desktopFontSize = desktopFontSize.isFinite
            ? min(Self.fontSizes.upperBound, max(Self.fontSizes.lowerBound, desktopFontSize)) : 23
        copy.desktopWidth = desktopWidth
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
        let defaults = ListeningPreferences()
        updated.desktopTransparency = defaults.desktopTransparency
        updated.desktopFontSize = defaults.desktopFontSize
        updated.desktopLineMode = defaults.desktopLineMode
        updated.desktopWidth = defaults.desktopWidth
        updated.desktopBackground = defaults.desktopBackground
        updated.desktopCustomTint = defaults.desktopCustomTint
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
