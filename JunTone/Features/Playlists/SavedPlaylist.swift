import Foundation

struct PlaylistItem: Identifiable, Equatable, Sendable {
    let track: LibraryTrack
    let title: String?
    let artist: String?
    let album: String?
    let sourceName: String
    var pathHint: String? = nil
    var isUnlinked = false
    var id: String { track.id }

    static func capture(_ track: LibraryTrack, in library: MusicLibrarySnapshot) -> Self {
        let metadata = library.metadata[track.id] ?? TrackMetadata()
        let folder = library.folders.first { $0.id == track.sourceID }
        return Self(track: track.reference, title: metadata.title, artist: metadata.artist, album: metadata.album,
                    sourceName: folder?.name ?? "未知来源",
                    pathHint: folder.flatMap { PlaylistM3U8.localPath(root: $0.location, relative: track.relativePath) })
    }
}

struct SavedPlaylist: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var revision: String
    var items: [PlaylistItem] = []

    static func normalizedName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, !name.contains("\0"),
              name.rangeOfCharacter(from: .newlines) == nil else { throw PlaylistError.invalidName }
        return name
    }

    static func uniqueName(_ raw: String, existing: [String]) throws -> String {
        let name = try normalizedName(raw)
        guard !existing.contains(where: { $0.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) else { throw PlaylistError.duplicateName }
        return name
    }

    /// Destination is an insertion boundary in the original array, like AppKit.
    func moving(_ ids: Set<String>, to destination: Int) -> [String]? {
        let order = items.map(\.id)
        guard !ids.isEmpty, ids.isSubset(of: Set(order)), (0...order.count).contains(destination) else { return nil }
        let moving = order.filter { ids.contains($0) }
        var remaining = order.filter { !ids.contains($0) }
        let adjusted = destination - order.prefix(destination).filter { ids.contains($0) }.count
        remaining.insert(contentsOf: moving, at: adjusted)
        return remaining == order ? nil : remaining
    }
}

enum PlaylistError: LocalizedError, Equatable {
    case invalidName, duplicateName, stale, invalidItems
    var errorDescription: String? {
        switch self {
        case .invalidName: "请输入 1–100 个字的播放列表名称。"
        case .duplicateName: "已有同名播放列表，请换一个名称。"
        case .stale: "播放列表已发生变化，请重试。"
        case .invalidItems: "部分歌曲已不在音乐库中，请重新选择。"
        }
    }
}

enum PlaylistEdit: Sendable {
    case create(id: String, name: String)
    case rename(id: String, revision: String, name: String)
    case delete(id: String, revision: String)
    case insert(id: String, revision: String, items: [PlaylistItem], at: Int?)
    case remove(id: String, revision: String, items: Set<String>)
    case reorder(id: String, revision: String, order: [String])
    case importM3U8(id: String, name: String, entries: [PlaylistImportEntry])
    case relink(id: String, revision: String, item: String, path: String)
}

protocol PlaylistStoring: Sendable {
    func loadPlaylists() async throws -> [SavedPlaylist]
    func editPlaylist(_ edit: PlaylistEdit) async throws -> [SavedPlaylist]
}

enum PlaylistItemState: Equatable {
    case available, offline, needsAuthorization, checking, excluded, missing, sourceRemoved, unlinked
    var title: String? {
        switch self {
        case .available: nil
        case .offline: "来源离线"
        case .needsAuthorization: "需要授权"
        case .checking: "正在检查来源"
        case .excluded: "已从音乐库排除"
        case .missing, .unlinked: "未找到歌曲"
        case .sourceRemoved: "来源已移除"
        }
    }
    var canPlay: Bool { self == .available }
    var canRelink: Bool { self == .missing || self == .sourceRemoved || self == .unlinked }
}

struct PlaylistRow: Identifiable {
    let item: PlaylistItem
    let track: LibraryTrack
    let metadata: TrackMetadata
    let sourceName: String
    let state: PlaylistItemState
    var id: String { item.id }

    static func rows(_ playlist: SavedPlaylist, in library: MusicLibrarySnapshot) -> [Self] {
        let folders = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0) })
        let known = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })
        return playlist.items.map { item in
            let folder = item.track.sourceID.flatMap { folders[$0] }
            let state: PlaylistItemState
            if item.isUnlinked { state = .unlinked }
            else if folder == nil { state = .sourceRemoved }
            else if library.excludedIDs.contains(item.id) { state = .excluded }
            else if known[item.id] == nil { state = .missing }
            else {
                switch folder!.state {
                case .available, .updateFailed: state = .available
                case .offline: state = .offline
                case .needsAuthorization: state = .needsAuthorization
                case .unknown: state = .checking
                }
            }
            return Self(item: item, track: known[item.id] ?? item.track,
                        metadata: library.metadata[item.id] ?? TrackMetadata(title: item.title, artist: item.artist, album: item.album),
                        sourceName: folder?.name ?? item.sourceName, state: state)
        }
    }

    static func playbackTracks(_ rows: [Self], startingAt id: String) -> [LibraryTrack]? {
        guard rows.contains(where: { $0.id == id && $0.state.canPlay }) else { return nil }
        return rows.filter { $0.state.canPlay }.map(\.track)
    }
}
