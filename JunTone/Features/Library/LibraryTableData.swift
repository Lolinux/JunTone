import Foundation

struct LibraryTableRow: Identifiable, Equatable {
    let track: LibraryTrack
    let metadata: TrackMetadata
    let source: String
    let state: MusicFolderState
    var id: String { track.id }
    var title: String { metadata.displayTitle(for: track) }
    var artist: String { metadata.displayArtist }
    var album: String { metadata.displayAlbum }
}

enum LibraryTableData {
    static let titleOrder = KeyPathComparator(\LibraryTableRow.title, comparator: .localizedStandard)

    static func rows(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) -> [LibraryTableRow] {
        let folders = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0) })
        let rows = tracks.map { track in
            let folder = track.sourceID.flatMap { folders[$0] }
            return LibraryTableRow(track: track, metadata: library.metadata[track.id] ?? TrackMetadata(), source: folder?.name ?? "未知来源", state: folder?.state ?? .unknown)
        }
        // Stable ties make results independent of source insertion or SQL order.
        return rows.sorted(using: order + [
            KeyPathComparator(\.artist, comparator: .localizedStandard),
            KeyPathComparator(\.album, comparator: .localizedStandard),
            KeyPathComparator(\.source, comparator: .localizedStandard),
            KeyPathComparator(\.id)
        ])
    }

    static func playable(_ rows: [LibraryTableRow], selected: Set<String>? = nil) -> [LibraryTrack] {
        rows.filter { $0.state.canPlay && (selected?.contains($0.id) ?? true) }.map(\.track)
    }
}
