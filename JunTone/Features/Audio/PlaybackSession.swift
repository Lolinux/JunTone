import Foundation

/// References only: no audio, artwork, file URLs or security-scoped bookmarks.
struct PlaybackSession: Codable, Equatable, Sendable {
    static let maximumTracks = 50_000
    static let maximumBytes = 16_777_216
    var version = 1
    var tracks: [LibraryTrack]
    var currentID: String?
    var position: TimeInterval
    var duration: TimeInterval

    func validate() throws {
        guard version == 1 else { throw PlaybackSessionError.unsupported }
        guard tracks.count <= Self.maximumTracks, position.isFinite, duration.isFinite,
              position >= 0, duration >= 0 else { throw PlaybackSessionError.invalid }
        var ids: Set<String> = []
        for track in tracks {
            let parts = track.relativePath.split(separator: "/", omittingEmptySubsequences: false)
            guard let source = track.sourceID, !source.isEmpty, source.utf8.count <= 256, !source.contains("\0"),
                  !track.relativePath.isEmpty, track.relativePath.utf8.count <= 8192, !track.relativePath.contains("\0"),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), ids.insert(track.id).inserted else {
                throw PlaybackSessionError.invalid
            }
        }
        guard currentID.map({ ids.contains($0) }) ?? (position == 0 && duration == 0) else { throw PlaybackSessionError.invalid }
    }

    func resolved(in library: MusicLibrarySnapshot) -> [LibraryTrack] {
        let known = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })
        return tracks.compactMap { library.excludedIDs.contains($0.id) ? nil : known[$0.id] }
    }
}

enum PlaybackSessionError: Error { case invalid, unsupported }

protocol PlaybackSessionStoring: Sendable {
    func load() async throws -> PlaybackSession?
    func save(_ session: PlaybackSession) async throws
}
