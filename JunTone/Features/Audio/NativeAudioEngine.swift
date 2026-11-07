import AVFoundation
import Foundation

enum PlaybackState: String, Sendable {
    case idle = "未播放", playing = "播放中", paused = "已暂停"
    case stopped = "已停止", ended = "播放结束", failed = "播放失败"
}

struct PlaybackSnapshot: Equatable, Sendable {
    var state: PlaybackState = .idle
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var completedNaturally = false
    var volume: Float = 0.5
}

protocol AudioEngine: Sendable {
    func load(_ file: ScopedAudioFile) async throws -> PlaybackSnapshot
    func play() async throws -> PlaybackSnapshot
    func pause() async -> PlaybackSnapshot
    func stop() async -> PlaybackSnapshot
    func unload() async -> PlaybackSnapshot
    func seek(to seconds: TimeInterval) async throws -> PlaybackSnapshot
    func setVolume(_ volume: Float) async
    func snapshot() async -> PlaybackSnapshot
}

/// AVAudioPlayer is confined to this actor, including potentially blocking preparation.
actor NativeAudioEngine: AudioEngine {
    private var player: AVAudioPlayer?
    private var file: ScopedAudioFile?
    private var delegate: PlayerDelegate?
    private var session: UUID?
    private var state: PlaybackState = .idle
    private var duration: TimeInterval = 0
    private var completedNaturally = false
    private var volume: Float

    init(volume: Float = 0.5) { self.volume = volume.isFinite ? min(max(volume, 0), 1) : 0.5 }

    func setVolume(_ value: Float) {
        guard value.isFinite else { return }
        volume = min(max(value, 0), 1)
        player?.volume = volume
    }

    func load(_ file: ScopedAudioFile) async throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        clear()
        let prepared: AVAudioPlayer
        do {
            prepared = try AVAudioPlayer(contentsOf: file.url)
            guard prepared.duration.isFinite, prepared.duration > 0, prepared.prepareToPlay() else {
                throw PlaybackError.cannotDecode
            }
        } catch { throw PlaybackError.cannotDecode }
        try Task.checkCancellation()
        let id = UUID()
        let delegate = PlayerDelegate { [weak self] success in
            await self?.didFinish(session: id, success: success)
        }
        prepared.volume = volume
        prepared.delegate = delegate
        self.player = prepared
        self.file = file
        self.delegate = delegate
        session = id
        duration = prepared.duration
        state = .stopped
        return snapshot()
    }

    func play() throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        guard let player else { throw PlaybackError.cannotPlay }
        if state == .ended || player.currentTime >= duration { player.currentTime = 0 }
        guard player.play() else { clear(); state = .failed; throw PlaybackError.cannotPlay }
        completedNaturally = false
        state = .playing
        return snapshot()
    }

    func pause() -> PlaybackSnapshot {
        guard !Task.isCancelled else { return snapshot() }
        if state == .playing { player?.pause(); state = .paused }
        return snapshot()
    }

    func stop() -> PlaybackSnapshot {
        guard !Task.isCancelled else { return snapshot() }
        let oldDuration = duration
        clear()
        duration = oldDuration
        state = .stopped
        return snapshot()
    }

    func unload() -> PlaybackSnapshot {
        guard !Task.isCancelled else { return snapshot() }
        clear()
        return snapshot()
    }

    func seek(to seconds: TimeInterval) throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        guard seconds.isFinite else { throw PlaybackError.invalidSeek }
        guard let player else { throw PlaybackError.cannotPlay }
        let target = min(max(0, seconds), duration)
        let wasPlaying = state == .playing
        completedNaturally = false
        // Invalidate queued completion callbacks from before this seek.
        let id = UUID()
        let delegate = PlayerDelegate { [weak self] success in
            await self?.didFinish(session: id, success: success)
        }
        session = id
        self.delegate = delegate
        player.delegate = delegate
        player.currentTime = target
        if target >= duration {
            player.pause()
            state = .ended
        } else if wasPlaying {
            guard player.play() else { clear(); state = .failed; throw PlaybackError.cannotPlay }
        } else {
            state = .paused
        }
        return snapshot()
    }

    func snapshot() -> PlaybackSnapshot {
        let position: TimeInterval
        switch state {
        case .ended: position = duration
        case .playing, .paused: position = min(max(0, player?.currentTime ?? 0), duration)
        default: position = 0
        }
        return PlaybackSnapshot(state: state, position: position, duration: duration, completedNaturally: completedNaturally, volume: player?.volume ?? volume)
    }

    private func didFinish(session id: UUID, success: Bool) {
        guard session == id else { return }
        if success { state = .ended; completedNaturally = true }
        else { clear(); state = .failed }
    }

    private func clear() {
        session = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        delegate = nil
        file = nil
        duration = 0
        state = .idle
        completedNaturally = false
    }
}

private final class PlayerDelegate: NSObject, AVAudioPlayerDelegate, Sendable {
    let completion: @Sendable (Bool) async -> Void
    nonisolated init(completion: @escaping @Sendable (Bool) async -> Void) { self.completion = completion }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { await completion(flag) }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { await completion(false) }
    }
}
