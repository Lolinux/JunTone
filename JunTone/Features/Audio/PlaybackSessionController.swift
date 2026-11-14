import Foundation
import Observation

/// One serial writer coalesces checkpoints; only a settled model is persisted.
@MainActor
@Observable
final class PlaybackSessionController {
    private(set) var isReady = false
    private(set) var notice: String?
    @ObservationIgnored private let model: PlaybackModel
    @ObservationIgnored private let store: any PlaybackSessionStoring
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var terminating = false
    @ObservationIgnored private var readRevision: UInt64 = 0
    @ObservationIgnored private var writeBlocked = false
    @ObservationIgnored private var desired: PlaybackSession?
    @ObservationIgnored private var saved: PlaybackSession?
    @ObservationIgnored private var lastAttempt: ContinuousClock.Instant?
    @ObservationIgnored private var lastRevision: UInt64 = 0
    @ObservationIgnored private var lastState: PlaybackState?

    init(model: PlaybackModel, store: any PlaybackSessionStoring = PlaybackSessionStore(), interval: Duration = .seconds(2)) {
        self.model = model; self.store = store; self.interval = interval
        model.sessionChanged = { [weak self] in self?.scheduleCapture() }
    }
    deinit { restoreTask?.cancel(); captureTask?.cancel(); writer?.cancel() }

    func restoreIfNeeded(library: @escaping @MainActor () -> MusicLibrarySnapshot) {
        guard !started else { if isReady { model.reconcileRestoredQueue(in: library()) }; return }
        started = true; readRevision = model.activityRevision
        let revision = readRevision
        restoreTask = Task { [weak self, store] in
            do {
                let value = try await store.load()
                guard let self, !Task.isCancelled else { return }
                self.saved = value
                if self.model.activityRevision == revision, let value {
                    _ = self.model.restoreSession(value, in: library())
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.notice = "上次的播放状态未能恢复。你仍可选择歌曲播放。"
                self.writeBlocked = true
                AppLog.persistence.error("Playback session restore failed")
            }
            guard let self else { return }
            self.isReady = true; self.restoreTask = nil
            self.scheduleCapture()
        }
    }

    private func scheduleCapture() {
        guard isReady, !terminating, captureTask == nil else { return }
        captureTask = Task { [weak self] in
            while let model = self?.model, model.isLoading || model.isCommandRunning {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.captureTask = nil
            self.capture()
        }
    }

    private func capture() {
        guard canWrite else { return }
        let state = model.snapshot.state, revision = model.activityRevision
        let force = state != .playing || state != lastState || revision != lastRevision
        lastState = state; lastRevision = revision
        guard force || lastAttempt.map({ $0.duration(to: .now) >= interval }) ?? true else { return }
        let value = model.sessionCheckpoint
        guard value != saved, value != desired else { return }
        lastAttempt = .now
        desired = value
        startWriter()
    }

    private var canWrite: Bool {
        if writeBlocked, model.activityRevision != readRevision { writeBlocked = false }
        return !writeBlocked
    }

    private func startWriter() {
        guard writer == nil else { return }
        writer = Task { [weak self, store] in
            while let value = self?.desired {
                self?.desired = nil
                do {
                    try await store.save(value)
                    self?.saved = value; self?.notice = nil
                } catch {
                    self?.notice = "播放进度未能保存，退出后可能无法接着听。"
                    AppLog.persistence.error("Playback session save failed")
                }
            }
            self?.writer = nil
        }
    }

    /// Called by the normal application termination delegate, which waits for
    /// this operation before replying to AppKit. No fire-and-forget quit write.
    func flush() async {
        terminating = true
        captureTask?.cancel(); captureTask = nil
        await restoreTask?.value
        guard isReady, canWrite else { return }
        desired = await model.checkpointForTermination()
        startWriter()
        await writer?.value
    }
}
