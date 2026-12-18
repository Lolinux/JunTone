import Foundation
import Observation

@MainActor
@Observable
final class PlaybackModel {
    private(set) var queue = PlaybackQueue() {
        didSet { if queue != oldValue { activityRevision &+= 1; sessionChanged?() } }
    }
    private(set) var queueID = UUID()
    var selectedTrack: LibraryTrack? { queue.current }
    var canPlayPrevious: Bool { queue.hasPrevious }
    var canPlayNext: Bool { queue.hasNext }
    var mode: PlaybackMode {
        get { queue.mode }
        set {
            guard queue.mode != newValue else { return }
            queue.setMode(newValue)
            preferences?.mode = newValue
        }
    }
    private(set) var volume: PlaybackVolume
    private(set) var isApplyingVolume = false
    private(set) var snapshot = PlaybackSnapshot() { didSet { if snapshot != oldValue { sessionChanged?() } } }
    private(set) var isLoading = false
    private(set) var isCommandRunning = false
    private(set) var errorMessage: String?
    var canShowProgress: Bool {
        snapshot.duration > 0 && (isLoading || [.playing, .paused, .ended].contains(snapshot.state))
    }
    var canSeek: Bool { !isLoading && !isCommandRunning && canShowProgress }

    @ObservationIgnored var replayGain: ReplayGainModel?
    @ObservationIgnored var sessionChanged: (@MainActor () -> Void)?
    @ObservationIgnored var didStartTrack: (@MainActor (LibraryTrack) -> Void)?
    @ObservationIgnored private(set) var activityRevision: UInt64 = 0
    @ObservationIgnored private var resumePosition: TimeInterval?
    @ObservationIgnored private var restoredQueuePending = false
    @ObservationIgnored private let engine: any AudioEngine
    @ObservationIgnored private let files: any PlaybackFileProviding
    @ObservationIgnored private let preferences: PlaybackModePreferences?
    @ObservationIgnored private let volumePreferences: PlaybackVolumePreferences?
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeRevision: UInt64 = 0
    @ObservationIgnored private var sourceBookmarks: [String: Data] = [:]
    @ObservationIgnored private var bookmark: Data?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var commandID = UUID()

    init(
        engine: any AudioEngine = NativeAudioEngine(),
        files: any PlaybackFileProviding = PlaybackFileAccess(),
        preferences: PlaybackModePreferences? = nil,
        volumePreferences: PlaybackVolumePreferences? = nil,
        initialVolume: PlaybackVolume = PlaybackVolume()
    ) {
        self.engine = engine
        self.files = files
        self.preferences = preferences
        self.volumePreferences = volumePreferences
        volume = volumePreferences?.volume ?? initialVolume
        queue.setMode(preferences?.mode ?? .sequential)
    }

    deinit { operation?.cancel(); ticker?.cancel(); volumeTask?.cancel() }

    var sessionCheckpoint: PlaybackSession {
        PlaybackSession(tracks: queue.tracks.map(\.reference), currentID: selectedTrack?.id,
                        position: selectedTrack == nil ? 0 : snapshot.position,
                        duration: selectedTrack == nil ? 0 : snapshot.duration)
    }

    @discardableResult
    func restoreSession(_ saved: PlaybackSession, in library: MusicLibrarySnapshot) -> Bool {
        guard queue.tracks.isEmpty, snapshot.state == .idle, !isLoading, !isCommandRunning,
              (try? saved.validate()) != nil else { return false }
        let tracks = saved.resolved(in: library)
        var restored = PlaybackQueue(mode: mode)
        _ = restored.insert(tracks, at: 0)
        if let current = tracks.first(where: { $0.id == saved.currentID }) { _ = restored.select(current) }
        queue = restored; queueID = UUID()
        sourceBookmarks = library.playbackBookmarks; bookmark = nil
        restoredQueuePending = true
        resumePosition = selectedTrack == nil ? nil : min(saved.position, saved.duration)
        snapshot = PlaybackSnapshot(state: selectedTrack == nil ? .idle : .paused,
                                    position: resumePosition ?? 0, duration: selectedTrack == nil ? 0 : saved.duration)
        return true
    }

    func reconcileRestoredQueue(in library: MusicLibrarySnapshot) {
        guard restoredQueuePending else { return }
        let known = Set(library.tracks.map(\.id)).subtracting(library.excludedIDs)
        let removed = Set(queue.tracks.map(\.id)).subtracting(known)
        if queue.remove(removed) > 0 {
            queueID = UUID()
            if selectedTrack == nil { resumePosition = nil; snapshot = PlaybackSnapshot() }
        }
        sourceBookmarks = library.playbackBookmarks
    }

    func checkpointForTermination() async -> PlaybackSession {
        await operation?.value
        ticker?.cancel(); ticker = nil
        if selectedTrack != nil, resumePosition == nil {
            let id = session
            let value = await engine.pause()
            if session == id, value.duration > 0 { snapshot = value }
        }
        return sessionCheckpoint
    }


    func setVolume(_ level: Double) {
        var updated = volume
        updated.setLevel(level)
        updateVolume(updated)
    }

    func toggleMute() {
        var updated = volume
        updated.toggleMute()
        updateVolume(updated)
    }

    private func updateVolume(_ updated: PlaybackVolume) {
        guard updated != volume else { return }
        volume = updated
        volumePreferences?.volume = updated
        applyVolume()
    }

    /// One writer coalesces slider changes; an older engine write cannot win last.
    private func applyVolume() {
        volumeRevision &+= 1
        guard volumeTask == nil else { return }
        isApplyingVolume = true
        volumeTask = Task { [weak self, engine] in
            while !Task.isCancelled {
                guard let output = self?.volume.output, let revision = self?.volumeRevision else { return }
                await engine.setVolume(output)
                guard let self else { return }
                if self.volumeRevision == revision {
                    self.isApplyingVolume = false
                    self.volumeTask = nil
                    return
                }
            }
        }
    }

    private func flushVolume() async {
        applyVolume()
        await volumeTask?.value
    }

    func play(_ track: LibraryTrack, in tracks: [LibraryTrack]? = nil, bookmark: Data) {
        let candidates = (tracks ?? [track]).filter { track.sourceID == nil || $0.sourceID == track.sourceID }
        guard queue.start(track, in: candidates) else { return }
        queueID = UUID()
        sourceBookmarks = track.sourceID.map { [$0: bookmark] } ?? [:]
        load(track, bookmark: bookmark)
    }

    func play(_ track: LibraryTrack, in tracks: [LibraryTrack], bookmarks: [String: Data]) {
        let available = tracks.filter { $0.sourceID.map { bookmarks[$0] != nil } ?? false }
        guard let source = track.sourceID, let bookmark = bookmarks[source], queue.start(track, in: available) else { return }
        queueID = UUID()
        sourceBookmarks = bookmarks
        load(track, bookmark: bookmark)
    }

    func reconcileSources(_ bookmarks: [String: Data]) {
        sourceBookmarks = bookmarks
        if restoredQueuePending { return }
        if let source = selectedTrack?.sourceID {
            guard let access = bookmarks[source], access == bookmark else { reset(); return }
        }
        let removed = Set(queue.tracks.filter { $0.sourceID.map { bookmarks[$0] == nil } ?? false }.map(\.id))
        if queue.remove(removed) > 0 { queueID = UUID() }
    }

    private func bookmark(for track: LibraryTrack) -> Data? {
        if let source = track.sourceID { return sourceBookmarks[source] }
        return bookmark
    }

    func excludeTracks(_ ids: Set<String>) {
        if let current = selectedTrack, ids.contains(current.id) { reset(); return }
        if queue.remove(ids) > 0 { queueID = UUID() }
    }

    @discardableResult
    func enqueue(_ tracks: [LibraryTrack], at destination: Int? = nil, bookmarks: [String: Data]) -> Int {
        let available = tracks.filter { $0.sourceID.map { bookmarks[$0] != nil } ?? false }
        let count = queue.insert(available, at: destination ?? queue.tracks.count)
        if count > 0 {
            sourceBookmarks.merge(bookmarks) { existing, _ in existing }
            AppLog.audio.info("Queue added: count=\(count)")
        }
        return count
    }

    @discardableResult
    func removeFromQueue(_ ids: Set<String>, expectedIDs: [String], queueID: UUID) -> Bool {
        guard self.queueID == queueID, queue.tracks.map(\.id) == expectedIDs else { return false }
        let removesCurrent = selectedTrack.map { ids.contains($0.id) } ?? false
        let count = queue.remove(ids)
        guard count > 0 else { return false }
        if removesCurrent { stop(clearSelection: true, retainQueue: true) }
        AppLog.audio.info("Queue removed: count=\(count)")
        return true
    }

    /// Moves are synchronous UI edits, never audio commands or new playback sessions.
    @discardableResult
    func moveQueue(fromOffsets offsets: IndexSet, toOffset destination: Int, expectedIDs: [String], queueID: UUID) -> Bool {
        guard self.queueID == queueID, queue.tracks.map(\.id) == expectedIDs else { return false }
        let moved = queue.move(fromOffsets: offsets, toOffset: destination)
        if moved { AppLog.audio.info("Queue reordered: moved=\(offsets.count) destination=\(destination)") }
        return moved
    }

    func playQueuedTrack(_ id: String) {
        guard let track = queue.tracks.first(where: { $0.id == id }) else { return }
        guard let bookmark = bookmark(for: track) else { errorMessage = PlaybackError.sourceUnavailable.localizedDescription; return }
        guard queue.select(track) else { return }
        load(track, bookmark: bookmark)
    }

    func next() {
        var updated = queue
        guard updated.next(), let track = updated.current else { return }
        guard let bookmark = bookmark(for: track) else { errorMessage = PlaybackError.sourceUnavailable.localizedDescription; return }
        queue = updated; load(track, bookmark: bookmark)
    }

    func previous() {
        var updated = queue
        guard updated.previous(), let track = updated.current else { return }
        guard let bookmark = bookmark(for: track) else { errorMessage = PlaybackError.sourceUnavailable.localizedDescription; return }
        queue = updated; load(track, bookmark: bookmark)
    }

    private func load(_ track: LibraryTrack, bookmark: Data, startingAt: TimeInterval? = nil) {
        let resumeDuration = startingAt == nil ? 0 : snapshot.duration
        resumePosition = startingAt; restoredQueuePending = startingAt != nil
        let started = ProcessInfo.processInfo.systemUptime
        invalidate()
        let id = session
        self.bookmark = bookmark
        snapshot = PlaybackSnapshot(position: startingAt ?? 0, duration: resumeDuration)
        isLoading = true
        errorMessage = nil
        operation = Task { [weak self, engine, files] in
            do {
                try Task.checkCancellation()
                _ = await engine.unload()
                let file = try await files.open(track, bookmark: bookmark)
                try Task.checkCancellation()
                let gain = await self?.replayGain?.initial(track, file: file)
                try Task.checkCancellation()
                let loaded = try await engine.load(file, gain: gain?.adjustment)
                if let startingAt { _ = try await engine.seek(to: min(startingAt, loaded.duration)) }
                try Task.checkCancellation()
                guard let self, self.session == id else { return }
                await self.flushVolume()
                try Task.checkCancellation()
                let result = try await engine.play()
                guard self.session == id else { return }
                self.snapshot = result
                self.replayGain?.activate(track, file: file, initial: gain)
                if result.state == .playing { self.didStartTrack?(track) }
                self.resumePosition = nil; self.restoredQueuePending = false
                self.isLoading = false
                self.operation = nil
                self.startPolling(session: id)
                let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
                AppLog.audio.info("Queue track playback started: milliseconds=\(milliseconds)")
            } catch {
                guard let self, self.session == id else { return }
                self.isLoading = false
                self.operation = nil
                if !(error is CancellationError) {
                    self.snapshot = PlaybackSnapshot(state: .failed, position: startingAt ?? 0, duration: resumeDuration)
                    self.errorMessage = (error as? PlaybackError)?.localizedDescription ?? PlaybackError.cannotPlay.localizedDescription
                    AppLog.audio.error("Queue track loading or playback failed")
                }
            }
        }
    }

    func togglePlayback() {
        guard !isLoading && !isCommandRunning else { return }
        if let position = resumePosition, let selectedTrack {
            guard let access = bookmark(for: selectedTrack) else { errorMessage = PlaybackError.sourceUnavailable.localizedDescription; return }
            load(selectedTrack, bookmark: access, startingAt: position)
            return
        }
        if selectedTrack == nil, let first = queue.tracks.first {
            playQueuedTrack(first.id)
            return
        }
        if [.stopped, .idle, .failed].contains(snapshot.state) {
            if let selectedTrack, let bookmark = bookmark(for: selectedTrack) { load(selectedTrack, bookmark: bookmark) }
        } else if snapshot.state == .playing {
            command(.pause)
        } else {
            command(.resume)
        }
    }

    /// Read the renderer at the keypress, independently of the 200 ms display ticker.
    func lyricPosition(for trackID: String) async -> TimeInterval? {
        guard selectedTrack?.id == trackID, canSeek else { return nil }
        if let resumePosition { return resumePosition }
        let token = session, command = commandID
        let value = await engine.snapshot()
        guard !Task.isCancelled, session == token, commandID == command, selectedTrack?.id == trackID,
              canSeek, [.playing, .paused, .ended].contains(value.state), !value.completedNaturally,
              value.position.isFinite, value.position >= 0, value.position <= value.duration else { return nil }
        return value.position
    }

    func previewLyric(at seconds: TimeInterval, for trackID: String) {
        guard selectedTrack?.id == trackID, canSeek, seconds.isFinite,
              seconds >= 0, seconds < snapshot.duration else { return }
        if resumePosition != nil {
            seek(to: seconds)
            togglePlayback()
        } else {
            activityRevision &+= 1
            command(.preview(seconds))
        }
    }

    func seek(to seconds: TimeInterval) {
        guard canSeek else { return }
        activityRevision &+= 1
        if resumePosition != nil {
            guard seconds.isFinite else { errorMessage = PlaybackError.invalidSeek.localizedDescription; return }
            let position = min(max(0, seconds), snapshot.duration)
            resumePosition = position; snapshot.position = position; snapshot.completedNaturally = false
            return
        }
        command(.seek(seconds))
    }

    func stop() { stop(clearSelection: false) }
    func reset() { stop(clearSelection: true) }

    private func invalidate() {
        replayGain?.clear()
        activityRevision &+= 1
        operation?.cancel()
        ticker?.cancel()
        operation = nil
        ticker = nil
        session = UUID()
        commandID = UUID()
        isLoading = false
        isCommandRunning = false
    }

    private func stop(clearSelection: Bool, retainQueue: Bool = false) {
        if !clearSelection, resumePosition != nil, !isLoading {
            invalidate()
            resumePosition = 0
            snapshot = PlaybackSnapshot(state: .stopped, duration: snapshot.duration)
            errorMessage = nil
            return
        }
        resumePosition = nil; restoredQueuePending = false
        invalidate()
        let id = session
        if clearSelection {
            if !retainQueue { queue = PlaybackQueue(mode: mode); queueID = UUID(); bookmark = nil }
        }
        snapshot = PlaybackSnapshot(state: clearSelection ? .idle : .stopped, duration: clearSelection ? 0 : snapshot.duration)
        errorMessage = nil
        isCommandRunning = true
        operation = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            let result = clearSelection ? await engine.unload() : await engine.stop()
            guard let self, self.session == id else { return }
            self.snapshot = result
            self.isCommandRunning = false
            self.operation = nil
        }
    }

    private enum Command { case pause, resume, seek(TimeInterval), preview(TimeInterval) }

    private func command(_ command: Command) {
        let id = session
        let replay = snapshot.state == .ended ? selectedTrack : nil
        commandID = UUID()
        let commandID = commandID
        isCommandRunning = true
        operation = Task { [weak self, engine] in
            do {
                try Task.checkCancellation()
                let result: PlaybackSnapshot
                switch command {
                case .pause: result = await engine.pause()
                case .resume: result = try await engine.play()
                case .seek(let seconds): result = try await engine.seek(to: seconds)
                case .preview(let seconds):
                    let moved = try await engine.seek(to: seconds)
                    try Task.checkCancellation()
                    if moved.state == .paused { result = try await engine.play() }
                    else { result = moved }
                }
                guard let self, self.session == id, self.commandID == commandID else { return }
                self.snapshot = result
                if case .resume = command, result.state == .playing, let replay { self.didStartTrack?(replay) }
                self.isCommandRunning = false
                self.operation = nil
                self.errorMessage = nil
                if result.state == .playing { self.startPolling(session: id) }
            } catch {
                guard let self, self.session == id, self.commandID == commandID else { return }
                self.isCommandRunning = false
                self.operation = nil
                self.errorMessage = (error as? PlaybackError)?.localizedDescription ?? PlaybackError.cannotPlay.localizedDescription
                AppLog.audio.error("Playback control failed")
            }
        }
    }

    private func startPolling(session id: UUID) {
        ticker?.cancel()
        ticker = Task { [weak self, engine] in
            while !Task.isCancelled {
                guard let commandID = self?.commandID else { return }
                let result = await engine.snapshot()
                guard !Task.isCancelled, let self, self.session == id else { return }
                if self.commandID == commandID && !self.isCommandRunning {
                    self.snapshot = result
                    if result.state == .failed && self.errorMessage == nil {
                        self.errorMessage = PlaybackError.cannotDecode.localizedDescription
                    }
                    if result.state == .ended && result.completedNaturally {
                        // Replacing the session cancels this ticker; consume completion only once.
                        var updated = self.queue
                        if updated.advanceAfterCompletion(), let track = updated.current {
                            guard let bookmark = self.bookmark(for: track) else {
                                self.errorMessage = PlaybackError.sourceUnavailable.localizedDescription
                                return
                            }
                            self.queue = updated
                            self.load(track, bookmark: bookmark)
                        }
                        return
                    }
                    if result.state == .failed { self.replayGain?.clear(); return }
                }
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
        }
    }
}
