import Foundation
import Observation

struct PlaybackHistoryEntry: Identifiable, Equatable, Sendable {
    var id = UUID()
    let track: LibraryTrack
    let title: String
    let artist: String?
    let album: String?
    var playedAt = Date()

    init(track: LibraryTrack, metadata: TrackMetadata) {
        self.track = track
        title = metadata.displayTitle(for: track)
        artist = metadata.artist
        album = metadata.album
    }

    init(id: UUID, track: LibraryTrack, title: String, artist: String?, album: String?, playedAt: Date) {
        self.id = id
        self.track = track
        self.title = title
        self.artist = artist
        self.album = album
        self.playedAt = playedAt
    }
}

protocol PlaybackHistoryStoring: Sendable {
    func loadHistory() async throws -> [PlaybackHistoryEntry]
    func appendHistory(_ entry: PlaybackHistoryEntry) async throws -> [PlaybackHistoryEntry]
    func clearHistory() async throws
}

@MainActor
@Observable
final class PlaybackHistoryModel {
    private(set) var entries: [PlaybackHistoryEntry] = []
    private(set) var isLoaded = false
    private(set) var isClearing = false
    private(set) var errorMessage: String?
    var recent: [PlaybackHistoryEntry] {
        var seen: Set<String> = []
        return entries.filter { seen.insert($0.track.id).inserted }
    }

    private enum Change { case load, append(PlaybackHistoryEntry), clear }
    @ObservationIgnored private let store: any PlaybackHistoryStoring
    @ObservationIgnored private var pending: [Change] = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(store: any PlaybackHistoryStoring) { self.store = store }

    func restoreIfNeeded() {
        guard !isLoaded, worker == nil else { return }
        enqueue(.load)
    }

    func record(_ track: LibraryTrack, metadata: TrackMetadata) {
        guard track.sourceID != nil else { return }
        enqueue(.append(PlaybackHistoryEntry(track: track, metadata: metadata)))
    }

    func entry(_ id: UUID) -> PlaybackHistoryEntry? { entries.first { $0.id == id } }

    func clear() {
        guard !isClearing else { return }
        isClearing = true
        enqueue(.clear)
    }

    func flush() async { await worker?.value }

    private func enqueue(_ change: Change) {
        pending.append(change)
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        while !pending.isEmpty {
            let change = pending.removeFirst()
            do {
                switch change {
                case .load: entries = try await store.loadHistory()
                case .append(let entry): entries = try await store.appendHistory(entry)
                case .clear: try await store.clearHistory(); entries = []
                }
                isLoaded = true
                errorMessage = nil
            } catch {
                if case .clear = change { errorMessage = "清空失败，请重试。" }
                else { errorMessage = "无法读取或保存最近播放。" }
                AppLog.persistence.error("Playback history operation failed")
            }
            if case .clear = change { isClearing = false }
        }
        worker = nil
    }
}
