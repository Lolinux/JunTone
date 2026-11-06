import Foundation

enum PlaybackMode: String, CaseIterable, Identifiable, Sendable {
    case sequential, shuffle, repeatOne, repeatAll

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sequential: "顺序播放"
        case .shuffle: "随机播放"
        case .repeatOne: "单曲循环"
        case .repeatAll: "列表循环"
        }
    }
    var symbol: String {
        switch self {
        case .sequential: "list.bullet"
        case .shuffle: "shuffle"
        case .repeatOne: "repeat.1"
        case .repeatAll: "repeat"
        }
    }
}

/// Only the mode is a preference; the queue, history and position remain in memory.
@MainActor
struct PlaybackModePreferences {
    private let defaults: UserDefaults
    private let key = "playback.mode"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var mode: PlaybackMode {
        get { defaults.string(forKey: key).flatMap(PlaybackMode.init(rawValue:)) ?? .sequential }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }
}
