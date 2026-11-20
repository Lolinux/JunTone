import SwiftUI

struct PlaybackHistoryPane: View {
    let workspace: MusicWorkspace
    @State private var mode: Mode = .recent
    @State private var selection: UUID?
    @State private var confirmsClear = false

    private enum Mode: String, CaseIterable { case recent = "最近播放", all = "全部历史" }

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
        return (mode == .recent ? history.recent : history.entries).map { entry in
            let available = known.contains(entry.track.id) && entry.track.sourceID.map(sources.contains) == true
            return Row(entry: entry, available: available)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("播放历史").font(.title2.weight(.semibold))
                Spacer()
                Button("重播", systemImage: "play.fill") { if let selection { play(selection) } }
                    .disabled(!rows.contains { $0.id == selection && $0.available })
                Button("清空…", systemImage: "trash") { confirmsClear = true }
                    .disabled(history.entries.isEmpty || history.isClearing)
                    .help("清空最近播放和全部历史")
            }.padding(20)
            HStack {
                Picker("显示范围", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text(mode == .recent ? "\(rows.count) 首" : "\(rows.count) 次").foregroundStyle(.secondary).monospacedDigit()
            }.padding(.horizontal, 20).padding(.bottom, 12)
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
                    TableColumn("播放时间") { row in
                        Text(row.entry.playedAt, format: .dateTime.year().month().day().hour().minute().second())
                            .monospacedDigit().lineLimit(1)
                    }.width(min: 135, ideal: 170)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, ids.count == 1, rows.contains(where: { $0.id == id && $0.available }) {
                        Button("重播") { play(id) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, ids.count == 1 { play(id) }
                }
                .accessibilityIdentifier("playback-history")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: mode) { selection = nil }
        .alert("清空播放历史？", isPresented: $confirmsClear) {
            Button("清空记录", role: .destructive) { selection = nil; history.clear() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("最近播放和全部历史会一并清空。")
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
