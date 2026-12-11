import AVFoundation
import CoreAudio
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
    var sourceInfo: SupportedAudioFormat.Info?
    var outputID: AudioDeviceID?
    var outputRate: Double?
    var outputInterrupted = false
}

protocol AudioEngine: Sendable {
    func load(_ file: ScopedAudioFile, gain: ReplayGainAdjustment?) async throws -> PlaybackSnapshot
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
    private var graph: AVAudioEngine
    private var player: AVAudioPlayerNode
    private var equalizer: EqualizerNode?
    private(set) var equalizerState = EqualizerState()
    private var managedOutput: Bool
    private var device: OutputDevice?
    private var outputID: AudioDeviceID?
    private var outputRate: Double?
    private var interrupted = false
    private var needsRebuild = false
    private var reader: PCMFileReader?
    private weak var activeFile: ScopedAudioFile?
    private(set) var gainProcessor = ReplayGainProcessor()

    func applyReplayGain(_ gain: ReplayGainAdjustment?, for file: ScopedAudioFile) {
        guard !Task.isCancelled, activeFile === file else { return }
        gainProcessor.target = gain?.multiplier ?? 1
    }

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

    init(volume: Float = 0.5, managedOutput: Bool = false) {
        self.managedOutput = managedOutput
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        graph.attach(player)
        self.graph = graph
        self.player = player
        self.volume = volume.isFinite ? min(max(volume, 0), 1) : 0.5
        player.volume = self.volume
    }

    func setEqualizer(_ value: EqualizerState) {
        equalizerState = value
        equalizer?.apply(value)
    }

    func setVolume(_ value: Float) {
        guard value.isFinite else { return }
        volume = min(max(value, 0), 1)
        player.volume = volume
    }

    /// A manual change can continue playback. A hardware event always leaves an
    /// active track paused, even when another device becomes available immediately.
    func changeOutput(to target: OutputDevice?, resume: Bool) throws {
        guard !managedOutput || device != target || needsRebuild else { return }
        let playing = state == .playing
        if playing { frozenPosition = position() }
        managedOutput = true
        device = target
        outputID = nil
        outputRate = nil
        guard let reader else { return }
        if playing { state = .paused }
        if playing && (!resume || target == nil) { interrupted = true }
        invalidateSchedule()
        graph.stop()
        needsRebuild = true
        guard target != nil else { return }
        try rebuild(reader)
        if playing && resume { _ = try play() }
    }

    private var hardwareDeviceID: AudioDeviceID {
        if #available(macOS 27, *) { return graph.outputNode.withAUAudioUnit { $0.deviceID } }
        return graph.outputNode.auAudioUnit.deviceID
    }

    private func connect(_ reader: PCMFileReader) throws {
        if managedOutput {
            guard let device, (try? AudioHardwareDevice(id: device.id).uid) == device.uid else {
                throw PlaybackError.outputUnavailable
            }
            do {
                if #available(macOS 27, *) {
                    try graph.outputNode.withAUAudioUnit { try $0.setDeviceID(device.id) }
                } else {
                    try graph.outputNode.auAudioUnit.setDeviceID(device.id)
                }
            } catch { throw PlaybackError.outputUnavailable }
            guard hardwareDeviceID == device.id else { throw PlaybackError.outputUnavailable }
            outputID = device.id
            outputRate = graph.outputNode.outputFormat(forBus: 0).sampleRate
        }
        let node = EqualizerNode()
        equalizer = node
        try node.connect(player, in: graph, format: reader.format)
        node.apply(equalizerState)
        player.volume = volume
    }

    private func rebuild(_ reader: PCMFileReader) throws {
        // A new graph discards mixer formats negotiated for the previous device.
        equalizer = nil
        graph = AVAudioEngine()
        player = AVAudioPlayerNode()
        graph.attach(player)
        try connect(reader)
        startFrame = try reader.seek(to: frozenPosition)
        if state != .ended { try fillBuffers() }
        graph.prepare()
        needsRebuild = false
    }

    private func ensureOutput(_ reader: PCMFileReader) throws {
        guard !managedOutput || device != nil else { throw PlaybackError.outputUnavailable }
        if needsRebuild { try rebuild(reader) }
    }

    func load(_ file: ScopedAudioFile, gain: ReplayGainAdjustment? = nil) async throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        clear()
        do {
            let reader = try PCMFileReader(file)
            self.reader = reader
            activeFile = file
            gainProcessor.reset(to: gain?.multiplier ?? 1)
            duration = reader.duration
            try connect(reader)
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
        try ensureOutput(reader)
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
        try ensureOutput(reader)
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
        if state == .playing {
            frozenPosition = position()
            if !graph.isRunning || (managedOutput && hardwareDeviceID != outputID) {
                interruptOutput()
            }
        }
        return PlaybackSnapshot(state: state, position: position(), duration: duration,
                                completedNaturally: completedNaturally, volume: player.volume,
                                sourceInfo: reader?.sourceInfo, outputID: outputID, outputRate: outputRate,
                                outputInterrupted: interrupted)
    }

    private func interruptOutput() {
        invalidateSchedule()
        graph.stop()
        state = .paused
        interrupted = true
        outputID = nil
        outputRate = nil
        needsRebuild = true
        AppLog.audio.warning("Audio output interrupted, preserving playback position")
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
            gainProcessor.process(buffer)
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
        if state == .playing && !graph.isRunning {
            interruptOutput()
            return
        }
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
        if managedOutput {
            guard hardwareDeviceID == device?.id else { throw PlaybackError.outputUnavailable }
            outputRate = graph.outputNode.outputFormat(forBus: 0).sampleRate
        }
        interrupted = false
        if #available(macOS 27.0, *) { try player.playAudio() }
        else { player.play() }
        guard player.isPlaying else { throw PlaybackError.cannotPlay }
    }

    private func invalidateSchedule() {
        generation = UUID() // stop also invokes callbacks for unscheduled buffers.
        player.stop()
        equalizer?.reset()
        queuedBufferCount = 0
    }

    private func clear() {
        invalidateSchedule()
        graph.stop()
        graph.disconnectNodeOutput(player)
        equalizer?.detach(from: graph)
        equalizer = nil
        activeFile = nil
        gainProcessor.reset(to: 1)
        reader?.close()
        reader = nil
        outputID = nil
        outputRate = nil
        needsRebuild = false
        interrupted = false
        startFrame = 0
        frozenPosition = 0
        duration = 0
        state = .idle
        completedNaturally = false
    }
}
