import Foundation
import UniformTypeIdentifiers

/// The drag carries immutable identities, never file URLs or authorization data.
struct QueueDrag: Codable {
    let queueID: UUID
    let order: [String]
    let moving: Set<String>

    func offsets(to destination: Int) -> IndexSet? {
        guard !moving.isEmpty, moving.isSubset(of: Set(order)), Set(order).count == order.count,
              destination >= 0, destination <= order.count else { return nil }
        return IndexSet(order.indices.filter { moving.contains(order[$0]) })
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }
    static func decode(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }
}

/// A library-to-queue copy, in the displayed selection order.
struct LibraryQueueDrag: Codable {
    // Also exported by Resources/Info.plist so AppKit pasteboard items can be
    // recognized by SwiftUI drop destinations through the UTI bridge.
    static let contentType = UTType(exportedAs: "com.juntone.library-queue-tracks", conformingTo: .json)
    static var typeIdentifier: String { contentType.identifier }
    let revision: String
    let ids: [String]

    func tracks(in library: MusicLibrarySnapshot) -> [LibraryTrack]? {
        guard revision == library.revision, !ids.isEmpty, Set(ids).count == ids.count else { return nil }
        let availableSources = Set(library.playbackBookmarks.keys)
        let available = Dictionary(uniqueKeysWithValues: library.tracks.filter {
            !library.excludedIDs.contains($0.id) && $0.sourceID.map { availableSources.contains($0) } == true
        }.map { ($0.id, $0) })
        let tracks = ids.compactMap { available[$0] }
        return tracks.count == ids.count ? tracks : nil
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }
    static func decode(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }
}
