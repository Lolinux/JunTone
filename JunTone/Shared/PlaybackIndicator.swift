/// A current song can be stopped, ended or failed as well as paused. Preserve
/// that distinction across all list presentations and accessibility labels.
struct PlaybackIndicator: Equatable, Sendable {
    let state: PlaybackState
    var symbol: String {
        switch state {
        case .playing: "speaker.wave.2.fill"
        case .paused: "pause.fill"
        case .stopped: "stop.fill"
        case .ended: "checkmark"
        case .failed: "exclamationmark.triangle.fill"
        case .idle: "music.note"
        }
    }
    var label: String { "当前歌曲，\(state.rawValue)" }
}
