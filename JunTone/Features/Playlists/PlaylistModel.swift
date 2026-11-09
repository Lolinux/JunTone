import Foundation
import Observation

/// Writes are serialized. Publish only committed snapshots; a failed edit keeps
/// the old list and cannot silently diverge from what will restore on restart.
@MainActor
@Observable
final class PlaylistModel {
    private(set) var playlists: [SavedPlaylist] = []
    private(set) var isWorking = false
    private(set) var isLoaded = false
    private(set) var errorMessage: String?
    private(set) var createdID: String?
    @ObservationIgnored private let store: any PlaylistStoring
    @ObservationIgnored private var task: Task<Void, Never>?

    init(store: any PlaylistStoring) { self.store = store }
    deinit { task?.cancel() }

    func restoreIfNeeded() {
        guard !isLoaded, !isWorking else { return }
        run(nil)
    }

    func clearError() { errorMessage = nil }
    func reportIssue(_ message: String) { errorMessage = message }
    func playlist(_ id: String) -> SavedPlaylist? { playlists.first { $0.id == id } }

    func create(_ name: String) {
        let id = UUID().uuidString
        run(.create(id: id, name: name), created: id)
    }
    func rename(_ playlist: SavedPlaylist, to name: String) { run(.rename(id: playlist.id, revision: playlist.revision, name: name)) }
    func delete(_ playlist: SavedPlaylist) { run(.delete(id: playlist.id, revision: playlist.revision)) }
    func insert(_ items: [PlaylistItem], into playlist: SavedPlaylist, at position: Int? = nil) {
        run(.insert(id: playlist.id, revision: playlist.revision, items: items, at: position))
    }
    func remove(_ ids: Set<String>, from playlist: SavedPlaylist) { run(.remove(id: playlist.id, revision: playlist.revision, items: ids)) }
    func reorder(_ order: [String], in playlist: SavedPlaylist) { run(.reorder(id: playlist.id, revision: playlist.revision, order: order)) }

    private func run(_ edit: PlaylistEdit?, created: String? = nil) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        task = Task { [weak self, store] in
            do {
                let saved: [SavedPlaylist]
                if let edit { saved = try await store.editPlaylist(edit) }
                else { saved = try await store.loadPlaylists() }
                guard let self else { return }
                self.playlists = saved
                self.isLoaded = true
                if let created { self.createdID = created }
            } catch {
                guard let self else { return }
                if !(error is CancellationError) {
                    self.errorMessage = (error as? PlaylistError)?.errorDescription ?? "无法保存或读取播放列表，请重试。"
                    AppLog.persistence.error("Playlist operation failed")
                    // Another writer may have committed a newer revision. Reload
                    // it before accepting another edit against the old snapshot.
                    if error as? PlaylistError == .stale {
                        do { self.playlists = try await store.loadPlaylists() }
                        catch { AppLog.persistence.error("Playlist refresh after conflict failed") }
                    }
                }
            }
            self?.isWorking = false
            self?.task = nil
        }
    }
}
