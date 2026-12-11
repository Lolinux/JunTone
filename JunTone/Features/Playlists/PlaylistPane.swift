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
                    Text(playlist.name).font(workspace.appearance.value.interface.heading).lineLimit(1)
                    Text("\(playlist.items.count) 首歌曲").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("播放", systemImage: "play.fill") {
                    if let first = rows.first(where: { $0.state.canPlay }) { play(first.id) }
                }.disabled(!rows.contains(where: { $0.state.canPlay }))
                Menu {
                    PlaylistActionItems(playlist: playlist, workspace: workspace, rename: rename, delete: delete)
                } label: { Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("播放列表操作")
                    .disabled(workspace.playlists.isWorking)
            }.padding(20)
            if workspace.playlists.createdID == playlist.id, workspace.playlists.duplicateImports > 0 {
                Text("重复的歌曲路径已合并，保留首次出现的位置。")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            Divider()
            PlaylistTable(playlist: playlist, library: workspace.library.library, model: workspace.playlists,
                          currentID: workspace.playback.selectedTrack?.id, playbackState: workspace.playback.snapshot.state,
                          play: play, enqueue: enqueue,
                          relink: { PlaylistPanels.relink($0, in: playlist, model: workspace.playlists) }, showInfo: workspace.showInfo)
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
        let tracks = PlaylistRow.rows(playlist, in: workspace.library.library).filter { ids.contains($0.id) && $0.state.canPlay }.map(\.track)
        _ = workspace.playback.enqueue(tracks, bookmarks: workspace.library.playbackBookmarks)
        workspace.isQueueVisible = true
    }
}

struct PlaylistActionItems: View {
    let playlist: SavedPlaylist
    let workspace: MusicWorkspace
    let rename: () -> Void
    let delete: () -> Void

    var body: some View {
        Group {
            Button("导出 M3U8…") {
                PlaylistPanels.exportM3U8(playlist, folders: workspace.library.folders, model: workspace.playlists)
            }
            Divider()
            Button("重命名…", action: rename)
            Button("删除播放列表…", role: .destructive, action: delete)
        }
        .disabled(workspace.playlists.isWorking)
    }
}
