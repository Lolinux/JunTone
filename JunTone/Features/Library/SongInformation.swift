import SwiftUI

/// A snapshot of the inspected row, independent of selection, playback and file access.
struct SongInformation: Identifiable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String?
    let artwork: Data?
    let disc: String
    let number: String
    let fileName: String?

    init(track: LibraryTrack, metadata: TrackMetadata, unlinked: Bool = false) {
        id = track.id
        title = metadata.displayTitle(for: track)
        artist = metadata.displayArtist
        album = metadata.displayAlbum
        albumArtist = metadata.albumArtist
        artwork = metadata.artwork
        disc = metadata.discNumber.map(String.init) ?? "—"
        number = metadata.trackNumber.map(String.init) ?? "—"
        // Missing playlist entries and unresolved CUE references use synthetic identifiers.
        if unlinked || (track.cue == nil && CUETrack.isReference(track.relativePath)) {
            fileName = nil
        } else {
            fileName = (track.audioPath as NSString).lastPathComponent
        }
    }

    init(entry: PlaybackHistoryEntry, library: MusicLibrarySnapshot) {
        let track = library.tracks.first { $0.id == entry.track.id } ?? entry.track
        let tags = library.metadata[track.id] ?? TrackMetadata(title: entry.title, artist: entry.artist, album: entry.album)
        self.init(track: track, metadata: tags)
    }
}

struct SongInformationPanel: View {
    let info: SongInformation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("歌曲信息").font(.headline)
                Spacer()
                Button("关闭歌曲信息", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2)
                    .foregroundStyle(.secondary).help("关闭").keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 24) {
                AlbumArtwork(data: info.artwork, size: 176)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                ViewThatFits(in: .vertical) {
                    details.fixedSize(horizontal: false, vertical: true)
                    ScrollView { details }
                }
                .frame(maxWidth: .infinity, minHeight: 176, maxHeight: 320, alignment: .topLeading)
            }
        }
        .padding(24).frame(width: 536)
        .accessibilityIdentifier("song-information")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(info.title).font(.title2.weight(.semibold))
            Text(info.artist).font(.title3).foregroundStyle(.secondary)
            Divider().padding(.vertical, 6)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                field("专辑", info.album)
                if let artist = info.albumArtist { field("专辑艺术家", artist) }
                field("碟号", info.disc)
                field("曲序", info.number)
                if let name = info.fileName { field("文件名", name) }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(verbatim: value).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
    }
}
