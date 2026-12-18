import Foundation
import Observation

@MainActor
@Observable
final class MusicLibraryModel: LibraryImportPresenting {
    private(set) var library = MusicLibrarySnapshot()
    var summary: LibraryFolderSummary? { library.summary }
    var folders: [MusicFolder] { library.folders }
    var playbackBookmarks: [String: Data] { library.playbackBookmarks }
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    private(set) var revision = 0
    private(set) var activity: LibraryImportActivity?
    private(set) var workingSourceID: String?
    var isCancelling: Bool { activity?.state == .cancelling }
    var canCancel: Bool { isWorking && activity?.state == .running && activity?.progress != .saving }

    @ObservationIgnored private let service: any MusicLibraryServing
    @ObservationIgnored private let sourcesChanged: (@MainActor ([String: Data]) -> Void)?
    @ObservationIgnored private let tracksExcluded: (@MainActor (Set<String>) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var didRestore = false
    @ObservationIgnored private var pendingAvailabilityCheck = false
    @ObservationIgnored private var isCheckingAvailability = false
    @ObservationIgnored private var pendingAction: MusicLibraryAction?

    init(service: any MusicLibraryServing, sourcesChanged: (@MainActor ([String: Data]) -> Void)? = nil, tracksExcluded: (@MainActor (Set<String>) -> Void)? = nil) {
        self.service = service
        self.sourcesChanged = sourcesChanged
        self.tracksExcluded = tracksExcluded
    }
    deinit { task?.cancel() }

    func restoreIfNeeded() { guard !didRestore else { return }; didRestore = true; perform(.restore) }
    func add(_ urls: [URL]) { perform(.add(urls)) }
    func rescan(_ id: String? = nil) { perform(.update(id)) }
    func remove(_ id: String) { perform(.remove(id)) }
    func reauthorize(_ id: String, url: URL) { perform(.reauthorize(id, url)) }
    func setExcluded(_ tracks: [LibraryTrack], _ excluded: Bool) { perform(.setExcluded(tracks, excluded)) }
    func checkAvailability() {
        if isWorking { pendingAvailabilityCheck = true; return }
        perform(.checkAvailability)
    }
    func pickerFailed() { errorMessage = "无法打开文件夹选择窗口，请重试。" }
    func cancel() { guard canCancel else { return }; activity?.state = .cancelling; task?.cancel() }
    func dismissActivity() { guard !isWorking else { return }; activity = nil; errorMessage = nil }

    func saveSupplement(_ value: SongSupplement?, for track: LibraryTrack, revision expected: String,
                        index: SQLiteLibraryIndex) async throws {
        guard !isWorking, let position = folders.firstIndex(where: { $0.id == track.sourceID }),
              folders[position].revision == expected else { throw LibraryIndexError.staleIndex }
        isWorking = true
        defer {
            isWorking = false
            if pendingAvailabilityCheck { pendingAvailabilityCheck = false; checkAvailability() }
        }
        let (next, updated) = try await index.saveSupplement(value, track: track, revision: expected)
        var snapshot = library
        snapshot.metadata[track.id] = updated
        snapshot.folders[position].revision = next
        library = snapshot
        revision &+= 1
    }

    private func publish(_ snapshot: MusicLibrarySnapshot) {
        // Source revisions cover indexed metadata; compare small identity/state
        // fields before assigning the observable snapshot (which includes artwork).
        guard library.folders != snapshot.folders || library.tracks != snapshot.tracks ||
              library.excludedIDs != snapshot.excludedIDs else { return }
        let previous = library.playbackBookmarks
        library = snapshot
        revision &+= 1
        if previous != snapshot.playbackBookmarks { sourcesChanged?(snapshot.playbackBookmarks) }
        tracksExcluded?(snapshot.excludedIDs)
    }

    private func perform(_ action: MusicLibraryAction) {
        guard !isWorking else {
            if isCheckingAvailability { pendingAction = action }
            return
        }
        if case .checkAvailability = action { isCheckingAvailability = true } else { isCheckingAvailability = false }
        requestID = UUID()
        let id = requestID
        isWorking = true
        let operation: LibraryImportActivity.Operation?
        switch action {
        case .restore: operation = .restore
        case .add: operation = .select
        case .update(let source): operation = .rescan; workingSourceID = source
        case .reauthorize(let source, _): operation = .rescan; workingSourceID = source
        case .remove(let source): operation = nil; workingSourceID = source; activity = nil
        case .setExcluded: operation = nil; activity = nil
        case .checkAvailability: operation = nil
        }
        if let operation { activity = LibraryImportActivity(operation: operation, progress: operation == .restore ? .restoring : .enumerating) }
        if case .checkAvailability = action {} else { errorMessage = nil }
        task = Task { [weak self, service] in
            do {
                let result = try await service.perform(action, progress: { [weak self] progress in
                    await self?.report(progress, id: id)
                }, changed: { [weak self] snapshot in
                    await self?.accept(snapshot, id: id)
                })
                guard let self, self.requestID == id else { return }
                self.publish(result.snapshot)
                if operation != nil {
                    self.activity?.scanReport = result.report
                    self.activity?.state = result.issues.isEmpty ? .completed : .failed
                    if case .reauthorize = action {
                        self.activity?.scanReport = nil
                        self.activity?.resultTitle = "文件夹已重新连接"
                    }
                    if result.skippedUnavailable {
                        self.activity?.resultTitle = result.snapshot.folders.contains(where: { $0.state.canPlay }) ? "可用文件夹已更新" : "没有可用的音乐文件夹"
                        self.activity?.notice = "离线或未授权文件夹的歌曲信息已保留。"
                    }
                }
                if !result.issues.isEmpty { self.errorMessage = result.issues.prefix(3).joined(separator: "\n") + (result.issues.count > 3 ? "\n还有其他文件夹未能添加或更新。" : "") }
                if case .restore = action { self.activity = nil }
            } catch {
                guard let self, self.requestID == id else { return }
                // A batch commits one completed folder at a time. Read the committed
                // result in a fresh read-only task even when this operation was cancelled.
                do { self.publish(try await Task.detached { try await service.snapshot() }.value) }
                catch { self.errorMessage = error.localizedDescription }
                if error is CancellationError { self.activity?.state = .cancelled }
                else { self.activity?.state = .failed; self.errorMessage = error.localizedDescription; AppLog.library.error("Music folder operation failed") }
            }
            guard let self, self.requestID == id else { return }
            self.isWorking = false
            self.workingSourceID = nil
            self.task = nil
            self.isCheckingAvailability = false
            if let next = self.pendingAction { self.pendingAction = nil; self.perform(next) }
            else if self.pendingAvailabilityCheck { self.pendingAvailabilityCheck = false; self.checkAvailability() }
        }
    }

    private func accept(_ snapshot: MusicLibrarySnapshot, id: UUID) {
        guard requestID == id else { return }; publish(snapshot)
    }

    private func report(_ progress: LibraryScanProgress, id: UUID) {
        guard requestID == id, isWorking, !isCancelling else { return }
        if case .folder(let name) = progress { activity?.sourceName = name }
        activity?.progress = progress
    }
}
