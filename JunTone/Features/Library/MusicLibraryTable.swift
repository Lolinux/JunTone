import SwiftUI

/// Native table owns selection and activation, separate from playback identity.
struct MusicLibraryTable: View {
    let rows: [LibraryTableRow]
    let currentTrackID: String?
    let playbackState: PlaybackState
    let isExcluded: Bool
    let isWorking: Bool
    let showSource: Bool
    let libraryRevision: String
    @Binding var selection: Set<String>
    @Binding var sortOrder: [KeyPathComparator<LibraryTableRow>]
    let play: (String, Set<String>) -> Void
    let enqueue: (Set<String>) -> Void
    let exclude: (Set<String>) -> Void
    let restore: (Set<String>) -> Void
    let playlists: [SavedPlaylist]
    let playlistWorking: Bool
    let addToPlaylist: (String, Set<String>) -> Void
    var isPreparing = false
    var showSequence = false
    var showInfo: ((SongInformation) -> Void)?

    var body: some View {
        MusicLibraryNativeTable(parent: self)
        .overlay(alignment: .bottomLeading) {
            if selection.count > 1 {
                Text("已选择 \(selection.count) 首").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule()).padding(10).allowsHitTesting(false)
            }
        }
    }

}
