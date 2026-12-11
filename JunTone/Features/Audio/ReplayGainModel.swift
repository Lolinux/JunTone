import Foundation
import Observation

@MainActor @Observable final class ReplayGainModel {
    enum Status: Equatable {
        case idle
        case measuring(Double)
        case applied(ReplayGainResult)
        case unavailable
        case incompleteAlbum
    }

    private static let preference = "playback.replayGainMode"
    private(set) var mode: ReplayGainMode
    private(set) var status = Status.idle
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let engine: NativeAudioEngine
    @ObservationIgnored private let library: () -> MusicLibrarySnapshot
    @ObservationIgnored private let cache: LoudnessCache
    @ObservationIgnored private weak var file: ScopedAudioFile?
    @ObservationIgnored private var track: LibraryTrack?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(engine: NativeAudioEngine, defaults: UserDefaults = .standard, cache: LoudnessCache = LoudnessCache(),
         library: @escaping () -> MusicLibrarySnapshot) {
        self.engine = engine
        self.library = library
        self.defaults = defaults
        self.cache = cache
        mode = ReplayGainMode(rawValue: defaults.string(forKey: Self.preference) ?? "") ?? .off
    }

    deinit { task?.cancel() }

    func select(_ value: ReplayGainMode) {
        guard value != mode else { return }
        mode = value
        defaults.set(value.rawValue, forKey: Self.preference)
        refresh()
    }

    func clear() {
        task?.cancel()
        task = nil
        file = nil
        track = nil
        status = .idle
    }

    func initial(_ track: LibraryTrack, file: ScopedAudioFile) async -> ReplayGainResult? {
        guard mode != .off else { return nil }
        let job = ReplayGainAnalysis(track: track, file: file, library: library(), cache: cache)
        do {
            let result = try await job.resolve(mode, cachedOnly: true)
            return result?.mode == mode ? result : nil
        } catch {
            if !Task.isCancelled { AppLog.audio.warning("Loudness lookup deferred") }
            return nil
        }
    }

    func activate(_ track: LibraryTrack, file: ScopedAudioFile, initial: ReplayGainResult?) {
        self.track = track
        self.file = file
        if let initial, initial.mode == mode { status = .applied(initial) }
        else if initial != nil || mode != .off { refresh() }
    }

    func refresh() {
        task?.cancel()
        status = .idle
        guard let track, let file else { return }
        let job = ReplayGainAnalysis(track: track, file: file, library: library(), cache: cache)
        if mode != .off { status = .measuring(0) }
        task = Task(priority: .utility) { [weak self, mode, engine] in
            guard !Task.isCancelled else { return }
            if mode == .off {
                await engine.applyReplayGain(nil, for: file)
                return
            }
            // Retain the current level until the new mode is ready. Dropping
            // to unity mid-track can cause a sudden jump during an album scan.
            do {
                let result = try await job.resolve(mode, cachedOnly: false) { [weak self] fraction in
                    await self?.updateProgress(fraction)
                }
                try Task.checkCancellation()
                await engine.applyReplayGain(result?.adjustment, for: file)
                try Task.checkCancellation()
                self?.status = result.map(Status.applied) ?? .unavailable
            } catch {
                guard !Task.isCancelled else { return }
                await engine.applyReplayGain(nil, for: file)
                guard !Task.isCancelled else { return }
                self?.status = mode == .album ? .incompleteAlbum : .unavailable
                AppLog.audio.warning("Loudness analysis unavailable, preserving original level")
            }
        }
    }

    private func updateProgress(_ fraction: Double) {
        guard !Task.isCancelled else { return }
        status = .measuring(fraction)
    }
}
