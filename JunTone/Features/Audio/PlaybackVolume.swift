import Foundation

/// A muted volume retains the last audible level so unmuting never loses it.
struct PlaybackVolume: Equatable, Sendable {
    private(set) var level: Double
    private(set) var isMuted: Bool

    init(level: Double = 0.5, isMuted: Bool = false) {
        let normalized = level.isFinite ? min(max(level, 0), 1) : 0.5
        self.level = normalized > 0 ? normalized : 0.5
        self.isMuted = isMuted || normalized == 0
    }

    var sliderValue: Double { isMuted ? 0 : level }
    var output: Float { Float(sliderValue) }
    var percent: Int { Int((sliderValue * 100).rounded()) }
    var symbol: String {
        if isMuted { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    mutating func setLevel(_ value: Double) {
        guard value.isFinite else { return }
        let normalized = min(max(value, 0), 1)
        isMuted = normalized == 0
        if normalized > 0 { level = normalized }
    }

    mutating func toggleMute() { isMuted.toggle() }
}

@MainActor
struct PlaybackVolumePreferences {
    private let defaults: UserDefaults
    private let key = "playback.volume"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var volume: PlaybackVolume {
        get {
            guard let saved = defaults.dictionary(forKey: key),
                  let level = saved["level"] as? Double,
                  let isMuted = saved["muted"] as? Bool else { return PlaybackVolume() }
            return PlaybackVolume(level: level, isMuted: isMuted)
        }
        nonmutating set { defaults.set(["level": newValue.level, "muted": newValue.isMuted], forKey: key) }
    }
}
