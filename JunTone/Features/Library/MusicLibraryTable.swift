import SwiftUI

/// Native table owns selection and activation, separate from playback identity.
struct MusicLibraryTable: View {
    let rows: [LibraryTableRow]
    let currentTrackID: String?
    let isPlaying: Bool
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

    var body: some View {
        Table(selection: $selection, sortOrder: $sortOrder) {
            TableColumn("标题", value: \.title, comparator: .localizedStandard) { row in
                HStack(spacing: 8) {
                    Group {
                        if row.id == currentTrackID {
                            Image(systemName: isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                                .accessibilityLabel("当前播放歌曲")
                        } else { Color.clear.accessibilityHidden(true) }
                    }.font(.caption).foregroundStyle(Color.accentColor).frame(width: 14)
                    AlbumArtwork(data: row.metadata.artwork, size: 28)
                    Text(row.title).lineLimit(1)
                        .foregroundStyle(row.state.canPlay ? .primary : .secondary)
                    if !row.state.canPlay { Text(row.state.title).font(.caption).foregroundStyle(.secondary) }
                }.padding(.vertical, 4)
            }.width(min: 180, ideal: 260, max: showSource ? 280 : .infinity)
            TableColumn("艺术家", value: \.artist, comparator: .localizedStandard)
                .width(min: 100, ideal: 150, max: showSource ? 180 : .infinity)
            TableColumn("专辑", value: \.album, comparator: .localizedStandard)
                .width(min: 100, ideal: 160, max: showSource ? 200 : .infinity)
            if showSource {
                TableColumn("来源", value: \.source, comparator: .localizedStandard) { row in
                    Text(row.source + (row.state.canPlay ? "" : "（\(row.state.title)）"))
                        .lineLimit(1).help(row.source)
                }.width(min: 100, ideal: 140, max: 160)
            }
        } rows: {
            ForEach(rows) { row in
                TableRow(row).itemProvider {
                    guard !isExcluded, row.state.canPlay else { return nil }
                    let selected = selection.contains(row.id) ? selection : [row.id]
                    let ids = LibraryTableData.playable(rows, selected: selected).map(\.id)
                    guard !ids.isEmpty else { return nil }
                    do {
                        let data = try LibraryQueueDrag(revision: libraryRevision, ids: ids).encoded()
                        let provider = NSItemProvider()
                        provider.registerDataRepresentation(forTypeIdentifier: LibraryQueueDrag.typeIdentifier, visibility: .ownProcess) { completion in
                            completion(data, nil)
                            return nil
                        }
                        return provider
                    } catch { AppLog.audio.error("Could not prepare library drag"); return nil }
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                if isExcluded {
                    Button("恢复到音乐库") { restore(ids) }.disabled(isWorking)
                } else {
                    Button(ids.count > 1 ? "播放所选" : "播放") { activate(ids) }
                        .disabled(LibraryTableData.playable(rows, selected: ids).isEmpty)
                    Button("加入队列") { enqueue(ids) }
                        .disabled(LibraryTableData.playable(rows, selected: ids).isEmpty)
                    Menu("添加到播放列表") {
                        if playlists.isEmpty { Text("先在侧栏新建播放列表") }
                        ForEach(playlists) { playlist in
                            Button(playlist.name) { addToPlaylist(playlist.id, ids) }
                        }
                    }.disabled(playlistWorking || playlists.isEmpty)
                    Divider()
                    Button("从音乐库排除…", role: .destructive) { exclude(ids) }.disabled(isWorking)
                }
            }
        } primaryAction: { ids in
            if !isExcluded { activate(ids) }
        }
        .onDeleteCommand {
            guard !isExcluded, !isWorking, !selection.isEmpty else { return }
            exclude(selection)
        }
        .overlay(alignment: .bottomLeading) {
            if selection.count > 1 {
                Text("已选择 \(selection.count) 首").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule()).padding(10).allowsHitTesting(false)
            }
        }
    }

    private func activate(_ ids: Set<String>) {
        guard let first = LibraryTableData.playable(rows, selected: ids).first else { return }
        play(first.id, ids)
    }
}
