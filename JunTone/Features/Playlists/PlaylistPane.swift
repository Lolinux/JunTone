import SwiftUI

struct PlaylistPane: View {
    let playlist: SavedPlaylist
    let workspace: MusicWorkspace
    let rename: () -> Void
    let delete: () -> Void
    @State private var rows: [PlaylistRow] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(playlist.name).font(.title2.weight(.semibold)).lineLimit(1)
                    Text("\(playlist.items.count) 首歌曲").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("播放", systemImage: "play.fill") {
                    if let first = rows.first(where: { $0.state.canPlay }) { play(first.id) }
                }.disabled(!rows.contains(where: { $0.state.canPlay }))
                Menu {
                    Button("重命名…", action: rename)
                    Button("删除播放列表…", role: .destructive, action: delete)
                } label: { Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("播放列表操作")
                    .disabled(workspace.playlists.isWorking)
            }.padding(20)
            Divider()
            PlaylistTable(playlist: playlist, library: workspace.library.library, model: workspace.playlists,
                          currentID: workspace.playback.selectedTrack?.id, isPlaying: workspace.playback.snapshot.state == .playing,
                          play: play, enqueue: enqueue)
                .overlay {
                    if playlist.items.isEmpty {
                        ContentUnavailableView("收藏喜欢的歌曲", systemImage: "music.note.list",
                                               description: Text("从音乐库将歌曲拖到左侧列表，或右键添加。"))
                            .allowsHitTesting(false)
                    }
                }
        }
        .onAppear(perform: resolveRows)
        .onChange(of: playlist.revision, resolveRows)
        .onChange(of: workspace.library.revision, resolveRows)
    }

    private func resolveRows() { rows = PlaylistRow.rows(playlist, in: workspace.library.library) }
    private func play(_ id: String) {
        // Resolve again at activation: availability may change while a menu is open.
        let current = PlaylistRow.rows(playlist, in: workspace.library.library)
        guard let tracks = PlaylistRow.playbackTracks(current, startingAt: id), let track = tracks.first(where: { $0.id == id }) else { return }
        workspace.playback.play(track, in: tracks, bookmarks: workspace.library.playbackBookmarks)
    }
    private func enqueue(_ ids: Set<String>) {
        let tracks = PlaylistRow.rows(playlist, in: workspace.library.library).filter { ids.contains($0.id) && $0.state.canPlay }.map(\.item.track)
        _ = workspace.playback.enqueue(tracks, bookmarks: workspace.library.playbackBookmarks)
        workspace.isQueueVisible = true
    }
}
