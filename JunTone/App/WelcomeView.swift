import SwiftUI

struct WelcomeView: View {
    let workspace: MusicWorkspace
    private var library: MusicLibraryModel { workspace.library }
    private var playback: PlaybackModel { workspace.playback }
    @State private var metadata: TrackMetadataModel
    @State private var search: LibrarySearchModel
    @State private var selectedSource: String?
    @Environment(\.openWindow) private var openWindow
    @FocusState private var isSearchFocused: Bool

    init(workspace: MusicWorkspace) {
        self.workspace = workspace
        _metadata = State(initialValue: TrackMetadataModel(service: workspace.metadata))
        _search = State(initialValue: LibrarySearchModel(index: MusicLibrarySearch(index: workspace.index)))
    }

    private var visibleTracks: [LibraryTrack] { search.results.filter { selectedSource == nil || $0.sourceID == selectedSource } }
    private var sourceTracks: [LibraryTrack] { library.library.tracks.filter { selectedSource == nil || $0.sourceID == selectedSource } }
    private var unavailableCount: Int { library.folders.filter { !$0.state.canPlay }.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            LibraryImportStatusView(model: library)
            if library.errorMessage != nil {
                Button("部分文件夹未能更新，查看详情") { manage() }
                    .buttonStyle(.link).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            if metadata.warningCount > 0 {
                Text("部分歌曲信息未能完整读取，已显示可用信息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if library.summary != nil { searchBar }
            if let error = search.errorMessage { Text(error).foregroundStyle(.red).padding(.horizontal, 20) }
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PlaybackControls(model: playback, metadata: playback.selectedTrack.map { metadata.value(for: $0) } ?? TrackMetadata())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity, alignment: .top)
        .task {
            library.restoreIfNeeded()
            metadata.load(library.summary)
            search.configure(library.summary)
        }
        .onChange(of: library.revision) {
            metadata.load(library.summary)
            search.configure(library.summary)
            if let selectedSource, !library.folders.contains(where: { $0.id == selectedSource }) { self.selectedSource = nil }
        }
        .onChange(of: playback.errorMessage) { if playback.errorMessage != nil { library.checkAvailability() } }
    }

    private func sourceName(_ folder: MusicFolder) -> String {
        guard library.folders.filter({ $0.name == folder.name }).count > 1 else { return folder.name }
        return folder.name + " — " + URL(fileURLWithPath: folder.location).deletingLastPathComponent().lastPathComponent
    }

    private func manage(add: Bool = false) {
        workspace.pendingFolderAdd = add
        openWindow(id: "music-folders")
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Menu {
                    Picker("音乐来源", selection: $selectedSource) {
                        Text("全部音乐").tag(String?.none)
                        ForEach(library.folders) { folder in
                            Text(sourceName(folder) + (folder.state.canPlay ? "" : "（\(folder.state.title)）"))
                                .tag(Optional(folder.id))
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Text(library.folders.first(where: { $0.id == selectedSource })?.name ?? "音乐库")
                        .font(.title2.weight(.semibold)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("音乐来源")
                HStack(spacing: 8) {
                    Text(library.folders.isEmpty ? "你的音乐，由你定义。" : "\(library.folders.count) 个音乐文件夹")
                    if unavailableCount > 0 { Button("\(unavailableCount) 个暂不可用") { manage() }.buttonStyle(.link) }
                }.foregroundStyle(.secondary).font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("管理文件夹", systemImage: "folder.badge.gearshape") { manage() }
            Button("更新音乐库", systemImage: "arrow.clockwise") { library.rescan() }
                .labelStyle(.iconOnly).help("更新音乐库").disabled(library.isWorking || library.folders.isEmpty)
        }.padding(20)
    }

    private var searchBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索歌曲或艺术家", text: $search.query)
                    .textFieldStyle(.plain).focused($isSearchFocused)
                    .accessibilityLabel("搜索歌曲或艺术家").help("支持中文、拼音和首字母搜索")
                if !search.query.isEmpty {
                    Button { search.query = ""; isSearchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isSearchFocused ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSearchFocused ? 2 : 1) }
            .frame(maxWidth: 320)
            Spacer(minLength: 16)
            Text(search.isSearching ? "搜索中…" : search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "共 \(sourceTracks.count) 首" : "\(visibleTracks.count) / \(sourceTracks.count) 首")
                .foregroundStyle(.secondary).monospacedDigit()
        }.padding(.horizontal, 20).padding(.bottom, 12)
    }

    @ViewBuilder private var content: some View {
        if library.folders.isEmpty {
            if library.isWorking {
                ContentUnavailableView("正在加载音乐库", systemImage: "music.note", description: Text("完成后即可浏览歌曲。"))
            } else {
                ContentUnavailableView {
                    Label("添加你的音乐", systemImage: "music.note")
                } description: { Text("选择本机或外置磁盘中的音乐文件夹。") }
                actions: { Button("添加音乐文件夹…") { manage(add: true) }.buttonStyle(.borderedProminent) }
            }
        } else if visibleTracks.isEmpty {
            ContentUnavailableView(search.query.isEmpty ? "还没有歌曲" : "没有匹配的歌曲", systemImage: search.query.isEmpty ? "music.note" : "magnifyingglass", description: Text(search.query.isEmpty ? "添加音乐文件夹，或更新现有位置。目前支持 FLAC 歌曲。" : "换个关键词试试，或清除搜索查看全部歌曲。"))
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visibleTracks) { track in
                        let folder = library.folders.first { $0.id == track.sourceID }
                        let information = metadata.value(for: track)
                        Button {
                            let queue = sourceTracks.filter { $0.sourceID.map { library.playbackBookmarks[$0] != nil } ?? false }
                            playback.play(track, in: queue, bookmarks: library.playbackBookmarks)
                        } label: {
                            MusicTrackRow(track: track, information: information, folder: folder, sourceLabel: folder.map(sourceName) ?? "", showSource: selectedSource == nil && library.folders.count > 1, isSelected: playback.selectedTrack == track)
                        }
                        .buttonStyle(.plain).disabled(folder?.state.canPlay != true)
                        .accessibilityLabel("\(information.displayTitle(for: track))，艺术家：\(information.displayArtist)，文件夹：\(folder?.name ?? "")")
                        .accessibilityValue(folder?.state.canPlay == true ? "可播放" : "\(folder?.state.title ?? "暂不可用")，已保留歌曲信息")
                    }
                }.padding(12)
            }
        }
    }
}

private struct MusicTrackRow: View {
    let track: LibraryTrack
    let information: TrackMetadata
    let folder: MusicFolder?
    let sourceLabel: String
    let showSource: Bool
    let isSelected: Bool
    var body: some View {
        HStack(spacing: 12) {
            AlbumArtwork(data: information.artwork, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(information.displayTitle(for: track)).lineLimit(1)
                Text(information.displayArtist + (showSource ? " · \(sourceLabel)" : ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if folder?.state.canPlay != true { Text(folder?.state.title ?? "暂不可用").font(.caption).foregroundStyle(.secondary) }
            Text(information.displayAlbum).foregroundStyle(.secondary).lineLimit(1).frame(width: 160, alignment: .leading)
        }
        .padding(12).contentShape(Rectangle())
        .background(isSelected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
