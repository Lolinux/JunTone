import SwiftUI

struct PlaybackHistoryPane: View {
    let workspace: MusicWorkspace
    @State private var selection: UUID?
    @State private var confirmsClear = false

    private struct Row: Identifiable {
        let entry: PlaybackHistoryEntry
        let available: Bool
        var id: UUID { entry.id }
    }

    private var history: PlaybackHistoryModel { workspace.history }
    private var rows: [Row] {
        let library = workspace.library.library
        let known = Set(library.tracks.map(\.id)).subtracting(library.excludedIDs)
        let sources = Set(library.folders.filter { $0.state.canPlay }.map(\.id))
        return history.recent.map { entry in
            let available = known.contains(entry.track.id) && entry.track.sourceID.map(sources.contains) == true
            return Row(entry: entry, available: available)
        }
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近播放").font(workspace.appearance.value.interface.heading)
                    if !rows.isEmpty {
                        Text("\(rows.count) 首").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer()
                Button("重播", systemImage: "play.fill") { if let selection { play(selection) } }
                    .disabled(!rows.contains { $0.id == selection && $0.available })
                Button("清空…", systemImage: "trash") { confirmsClear = true }
                    .disabled(rows.isEmpty || history.isClearing)
                    .help("清空最近播放")
            }.padding(20)
            if let message = history.errorMessage {
                HStack {
                    Text(message).foregroundStyle(.secondary)
                    if !history.isLoaded { Button("重试") { history.restoreIfNeeded() }.buttonStyle(.link) }
                    Spacer()
                }.padding(.horizontal, 20).padding(.bottom, 10)
            }
            Divider()
            if rows.isEmpty {
                if !history.isLoaded && history.errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("暂无播放记录", systemImage: "clock", description: Text("播放过的歌曲会出现在这里。"))
                }
            } else {
                Table(rows, selection: $selection) {
                    TableColumn("歌曲") { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.entry.title).lineLimit(1)
                            if !row.available { Text("暂不可播放").font(.caption).foregroundStyle(.secondary) }
                        }
                    }.width(min: 120, ideal: 250)
                    TableColumn("艺术家") { row in Text(row.entry.artist ?? "未知艺术家").lineLimit(1) }
                        .width(min: 90, ideal: 135)
                    TableColumn("专辑") { row in Text(row.entry.album ?? "未知专辑").lineLimit(1) }
                        .width(min: 90, ideal: 135)
                    TableColumn("最近播放时间") { row in
                        Text(row.entry.playedAt, format: .dateTime.year().month().day().hour().minute().second())
                            .monospacedDigit().lineLimit(1)
                    }.width(min: 135, ideal: 170)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, ids.count == 1, let row = rows.first(where: { $0.id == id }) {
                        if row.available { Button("重播") { play(id) } }
                        Button("歌曲信息…") {
                            workspace.showInfo(SongInformation(entry: row.entry, library: workspace.library.library))
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, ids.count == 1 { play(id) }
                }
                .environment(\.defaultMinListRowHeight, workspace.appearance.value.interface.rowHeight)
                .accessibilityIdentifier("playback-history")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .alert("清空最近播放？", isPresented: $confirmsClear) {
            Button("清空记录", role: .destructive) { selection = nil; history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除这台 Mac 上的播放记录。")
        }
    }

    private func play(_ id: UUID) {
        guard let entry = history.entry(id) else { return }
        let library = workspace.library.library
        guard !library.excludedIDs.contains(entry.track.id),
              let track = library.tracks.first(where: { $0.id == entry.track.id }) else { return }
        workspace.playback.play(track, in: [track], bookmarks: library.playbackBookmarks)
    }
}
