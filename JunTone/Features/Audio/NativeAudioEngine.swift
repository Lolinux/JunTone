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

/// All file decoding, graph control and clocks stay on this actor. Completion
/// callbacks only enqueue work here; they never stop a node on its render thread.
actor NativeAudioEngine: AudioEngine {
    nonisolated static let maximumQueuedBuffers = 3
    private let graph: AVAudioEngine
    private let player: AVAudioPlayerNode
    private var reader: PCMFileReader?
    private var generation = UUID()
    private var state: PlaybackState = .idle
    private var duration: TimeInterval = 0
    private var startFrame: AVAudioFramePosition = 0
    private var frozenPosition: TimeInterval = 0
    private var completedNaturally = false
    private var volume: Float
    // Anonymous counters also permit bounded-read regression checks.
    private(set) var queuedBufferCount = 0
    var decodedFrameCount: AVAudioFramePosition { reader?.decodedFrames ?? 0 }

    init(volume: Float = 0.5) {
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        graph.attach(player)
        self.graph = graph
        self.player = player
        self.volume = volume.isFinite ? min(max(volume, 0), 1) : 0.5
        player.volume = self.volume
    }

    func setVolume(_ value: Float) {
        guard value.isFinite else { return }
        volume = min(max(value, 0), 1)
        player.volume = volume
    }

    func load(_ file: ScopedAudioFile) async throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        clear()
        do {
            let reader = try PCMFileReader(file)
            self.reader = reader
            duration = reader.duration
            if #available(macOS 27.0, *) {
                try graph.connectNode(player, to: graph.mainMixerNode, format: reader.format)
            } else {
                graph.connect(player, to: graph.mainMixerNode, format: reader.format)
            }
            player.volume = volume
            state = .stopped
            try fillBuffers()
            graph.prepare()
            try Task.checkCancellation()
            AppLog.audio.info("Streaming file prepared: decodedFrames=\(reader.decodedFrames) sourceFrames=\(reader.length)")
            return snapshot()
        } catch {
            clear()
            if error is CancellationError { throw error }
            state = .failed
            throw (error as? PlaybackError) ?? PlaybackError.cannotPlay
        }
    }

    func play() throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        guard let reader else { throw PlaybackError.cannotPlay }
        do {
            if state == .ended || frozenPosition >= duration {
                invalidateSchedule()
                startFrame = try reader.seek(to: 0)
                frozenPosition = 0
            }
            completedNaturally = false
            try fillBuffers()
            if !graph.isRunning { try graph.start() }
            try startPlayer()
            state = .playing
            return snapshot()
        } catch {
            clear(); state = .failed
            throw (error as? PlaybackError) ?? PlaybackError.cannotPlay
        }
    }

    func pause() -> PlaybackSnapshot {
        guard !Task.isCancelled else { return snapshot() }
        if state == .playing {
            frozenPosition = position()
            player.pause()
            graph.pause()
            state = .paused
        }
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
        guard let reader else { throw PlaybackError.cannotPlay }
        let target = min(max(0, seconds), duration)
        let wasPlaying = state == .playing
        do {
            invalidateSchedule()
            startFrame = try reader.seek(to: target)
            frozenPosition = Double(startFrame) / reader.format.sampleRate
            completedNaturally = false
            if target >= duration {
                graph.pause()
                state = .ended
            } else {
                try fillBuffers()
                if wasPlaying {
                    if !graph.isRunning { try graph.start() }
                    try startPlayer()
                    state = .playing
                } else {
                    graph.pause()
                    state = .paused
                }
            }
            return snapshot()
        } catch {
            clear(); state = .failed
            throw (error as? PlaybackError) ?? PlaybackError.cannotDecode
        }
    }

    func snapshot() -> PlaybackSnapshot {
        if state == .playing && !graph.isRunning {
            clear(); state = .failed
            AppLog.audio.error("Streaming audio output stopped unexpectedly")
        }
        return PlaybackSnapshot(state: state, position: position(), duration: duration,
                                completedNaturally: completedNaturally, volume: player.volume)
    }

    private func position() -> TimeInterval {
        if state == .ended { return duration }
        guard state == .playing, let reader else { return frozenPosition }
        guard let rendered = player.lastRenderTime, let time = player.playerTime(forNodeTime: rendered),
              time.sampleRate > 0 else { return frozenPosition }
        let seconds = Double(startFrame) / reader.format.sampleRate + Double(max(0, time.sampleTime)) / time.sampleRate
        return min(duration, max(frozenPosition, seconds))
    }

    private func fillBuffers() throws {
        guard let reader else { throw PlaybackError.cannotPlay }
        while queuedBufferCount < Self.maximumQueuedBuffers, let buffer = try reader.readNext() {
            let final = reader.position == reader.length
            let id = generation
            queuedBufferCount += 1
            player.scheduleBuffer(buffer, completionCallbackType: final ? .dataPlayedBack : .dataRendered) { [weak self] _ in
                Task { await self?.bufferFinished(generation: id, final: final) }
            }
        }
    }

    private func bufferFinished(generation id: UUID, final: Bool) {
        guard generation == id, reader != nil, [.playing, .paused, .stopped].contains(state) else { return }
        queuedBufferCount = max(0, queuedBufferCount - 1)
        if final {
            // Only the final dataPlayedBack callback can trigger queue advancement.
            completedNaturally = true
            frozenPosition = duration
            state = .ended
            graph.pause()
        } else {
            guard state != .stopped else { return }
            do { try fillBuffers() }
            catch {
                clear(); state = .failed
                AppLog.audio.error("Streaming audio read failed")
            }
        }
    }

    private func startPlayer() throws {
        if #available(macOS 27.0, *) { try player.playAudio() }
        else { player.play() }
        guard player.isPlaying else { throw PlaybackError.cannotPlay }
    }

    private func invalidateSchedule() {
        generation = UUID() // stop also invokes callbacks for unscheduled buffers.
        player.stop()
        queuedBufferCount = 0
    }

    private func clear() {
        invalidateSchedule()
        graph.stop()
        graph.disconnectNodeOutput(player)
        reader?.close()
        reader = nil
        startFrame = 0
        frozenPosition = 0
        duration = 0
        state = .idle
        completedNaturally = false
    }
}
