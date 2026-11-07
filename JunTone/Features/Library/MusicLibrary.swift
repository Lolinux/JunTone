import Foundation

enum MusicFolderState: String, Sendable {
    case available, offline, needsAuthorization, updateFailed, unknown
    var title: String {
        switch self {
        case .available: "可用"
        case .offline: "离线"
        case .needsAuthorization: "需要授权"
        case .updateFailed: "更新未完成"
        case .unknown: "正在检查"
        }
    }
    var canPlay: Bool { self == .available || self == .updateFailed }
}

struct MusicFolder: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var bookmark: Data
    var revision: String
    var location: String
    var volumeID: String?
    var state: MusicFolderState
    var trackCount: Int
}

struct MusicLibrarySnapshot: Equatable, Sendable {
    var folders: [MusicFolder] = []
    var tracks: [LibraryTrack] = []
    var metadata: [String: TrackMetadata] = [:]
    var revision: String { folders.map { "\($0.id):\($0.revision)" }.joined(separator: "|") }
    var summary: LibraryFolderSummary? {
        guard !folders.isEmpty else { return nil }
        return LibraryFolderSummary(name: "音乐库", scan: FolderScanResult(flacCount: tracks.count, skippedItemCount: 0, tracks: tracks), indexedMetadata: metadata, indexRevision: revision)
    }
    var playbackBookmarks: [String: Data] {
        Dictionary(uniqueKeysWithValues: folders.filter { $0.state.canPlay }.map { ($0.id, $0.bookmark) })
    }
}

protocol LibrarySearching: Sendable {
    func search(_ query: String, revision: String) async throws -> [LibraryTrack]
}

struct MusicLibrarySearch: LibrarySearching {
    let index: SQLiteLibraryIndex
    func search(_ query: String, revision: String) async throws -> [LibraryTrack] { try await index.searchLibrary(query, revision: revision) }
}

enum MusicLibraryAction: Sendable {
    case restore, checkAvailability, add([URL]), update(String?), remove(String), reauthorize(String, URL)
}

struct MusicLibraryResult: Sendable {
    var snapshot: MusicLibrarySnapshot
    var issues: [String] = []
    var report: LibraryScanReport?
    var skippedUnavailable = false
}

protocol MusicLibraryServing: Sendable {
    func snapshot() async throws -> MusicLibrarySnapshot
    func perform(_ action: MusicLibraryAction, progress: LibraryProgressHandler?, changed: (@Sendable (MusicLibrarySnapshot) async -> Void)?) async throws -> MusicLibraryResult
}
