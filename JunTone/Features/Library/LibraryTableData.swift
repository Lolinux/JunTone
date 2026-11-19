import Foundation

struct LibraryTableRow: Identifiable, Equatable, Sendable {
    let track: LibraryTrack
    let metadata: TrackMetadata
    let source: String
    let state: MusicFolderState
    var id: String { track.id }
    var title: String { metadata.displayTitle(for: track) }
    var artist: String { metadata.displayArtist }
    var album: String { metadata.displayAlbum }
    var sequence: LibraryTrackSequence { LibraryTrackSequence(disc: metadata.discNumber ?? 1, track: metadata.trackNumber) }
    var sequenceLabel: String {
        guard let track = metadata.trackNumber else { return "—" }
        if let disc = metadata.discNumber { return "\(disc)-\(track)" }
        return String(track)
    }
}

struct LibraryTrackSequence: Comparable, Sendable {
    let disc: Int
    let track: Int?

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.disc != rhs.disc { return lhs.disc < rhs.disc }
        guard let left = lhs.track else { return false }
        return rhs.track.map { left < $0 } ?? true
    }
}

enum LibraryTableData {
    static let titleOrder = KeyPathComparator(\LibraryTableRow.title, comparator: .localizedStandard)
    static let sequenceOrder = KeyPathComparator(\LibraryTableRow.sequence)

    static func rows(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) -> [LibraryTableRow] {
        unsortedRows(tracks, in: library).sorted(using: comparators(order))
    }

    static func unsortedRows(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot) -> [LibraryTableRow] {
        let folders = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0) })
        return tracks.map { track in
            let folder = track.sourceID.flatMap { folders[$0] }
            return LibraryTableRow(track: track, metadata: library.metadata[track.id] ?? TrackMetadata(), source: folder?.name ?? "未知来源", state: folder?.state ?? .unknown)
        }
    }

    static func comparators(_ order: [KeyPathComparator<LibraryTableRow>]) -> [KeyPathComparator<LibraryTableRow>] {
        // Stable ties make results independent of source insertion or SQL order.
        let titleFallback = order.first?.keyPath == \LibraryTableRow.sequence ? [titleOrder] : []
        return order + titleFallback + [
            KeyPathComparator(\.artist, comparator: .localizedStandard),
            KeyPathComparator(\.album, comparator: .localizedStandard),
            KeyPathComparator(\.source, comparator: .localizedStandard),
            KeyPathComparator(\.id)
        ]
    }

    static func playable(_ rows: [LibraryTableRow], selected: Set<String>? = nil) -> [LibraryTrack] {
        rows.filter { $0.state.canPlay && (selected?.contains($0.id) ?? true) }.map(\.track)
    }
}
