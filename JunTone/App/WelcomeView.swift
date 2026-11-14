import SwiftUI

struct WelcomeView: View {
    let workspace: MusicWorkspace
    private var library: MusicLibraryModel { workspace.library }
    private var playback: PlaybackModel { workspace.playback }
    @State private var metadata: TrackMetadataModel
    @State private var search: LibrarySearchModel
    @State private var excludedSearch: LibrarySearchModel
    @State private var destination: MusicDestination? = .library
    @State private var playlistEditor: PlaylistEditor?
    @State private var pendingPlaylistDeletion: SavedPlaylist?
    @State private var selectedSource: String?
    @State private var selectedTracks: Set<String> = []
    @State private var sortOrder = [LibraryTableData.titleOrder]
    @State private var showExcluded = false
    @State private var showSourceColumn = false
    @State private var pendingExclusion: [LibraryTrack] = []
    @State private var rowModel = LibraryRowsModel()
    private var rows: [LibraryTableRow] { rowModel.rows }
    @Environment(\.openWindow) private var openWindow
    @FocusState private var isSearchFocused: Bool

    init(workspace: MusicWorkspace) {
        self.workspace = workspace
        _metadata = State(initialValue: TrackMetadataModel(service: workspace.metadata))
        _search = State(initialValue: LibrarySearchModel(index: MusicLibrarySearch(index: workspace.index)))
        _excludedSearch = State(initialValue: LibrarySearchModel(index: MusicLibrarySearch(index: workspace.index, excludedOnly: true)))
    }

    private var activeSearch: LibrarySearchModel { showExcluded ? excludedSearch : search }
    private var visibleTracks: [LibraryTrack] { activeSearch.results.filter { selectedSource == nil || $0.sourceID == selectedSource } }
    private var sourceTracks: [LibraryTrack] { library.library.tracks.filter { library.library.excludedIDs.contains($0.id) == showExcluded && (selectedSource == nil || $0.sourceID == selectedSource) } }
    private var unavailableCount: Int { library.folders.filter { !$0.state.canPlay }.count }
    private var lyricsRequest: LyricsRequest? {
        guard let track = playback.selectedTrack else { return nil }
        let tags = library.library.metadata[track.id] ?? TrackMetadata()
        return LyricsRequest(track: track, title: tags.displayTitle(for: track), artist: tags.artist,
                             musicBookmark: track.sourceID.flatMap { library.playbackBookmarks[$0] })
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationSplitView {
                PlaylistSidebar(workspace: workspace, selection: $destination, create: newPlaylist,
                                rename: { playlistEditor = .rename($0) }, delete: { pendingPlaylistDeletion = $0 })
            } detail: {
                Group {
                    if case let .playlist(id) = destination, let playlist = workspace.playlists.playlist(id) {
                        PlaylistPane(playlist: playlist, workspace: workspace,
                                     rename: { playlistEditor = .rename(playlist) }, delete: { pendingPlaylistDeletion = playlist })
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        libraryPane.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Group {
                        if workspace.isLyricsVisible {
                            LyricsPanel(model: workspace.lyrics, playback: playback) { workspace.isLyricsVisible = false }
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)) }
                                .shadow(color: .black.opacity(0.15), radius: 14, y: 5).padding(12)
                                .transition(.opacity)
                        } else if workspace.isQueueVisible {
                            PlaybackQueuePanel(model: playback, library: library.library) { workspace.isQueueVisible = false }
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)) }
                                .shadow(color: .black.opacity(0.15), radius: 14, y: 5)
                                .padding(12)
                                .transition(.opacity)
                        }
                    }.animation(.easeOut(duration: 0.14), value: workspace.isQueueVisible)
                }
            }.navigationSplitViewStyle(.balanced)
            Divider()
            PlaybackControls(model: playback, metadata: playback.selectedTrack.map { metadata.value(for: $0) } ?? TrackMetadata(), isQueueVisible: workspace.isQueueVisible, toggleQueue: { workspace.isQueueVisible.toggle() }, isLyricsVisible: workspace.isLyricsVisible, toggleLyrics: { workspace.isLyricsVisible.toggle() }, sessionNotice: workspace.playbackSession.notice)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity, alignment: .top)
        .task {
            library.restoreIfNeeded()
            workspace.playlists.restoreIfNeeded()
            configureLibrary()
        }
        .onChange(of: library.isWorking) { workspace.restorePlaybackIfReady() }
        .onChange(of: library.revision) {
            configureLibrary()
            if let selectedSource, !library.folders.contains(where: { $0.id == selectedSource }) { self.selectedSource = nil }
        }
        .onChange(of: workspace.playlists.createdID) {
            if let id = workspace.playlists.createdID { destination = .playlist(id) }
        }
        .onChange(of: workspace.playlists.playlists) {
            if case let .playlist(id) = destination, workspace.playlists.playlist(id) == nil { destination = .library }
        }
        .sheet(item: $playlistEditor) { editor in
            PlaylistNameSheet(title: editor.playlist == nil ? "新建播放列表" : "重命名播放列表", initialName: editor.playlist?.name ?? suggestedPlaylistName,
                              existingNames: workspace.playlists.playlists.filter { $0.id != editor.playlist?.id }.map(\.name)) { name in
                if let playlist = editor.playlist { workspace.playlists.rename(playlist, to: name) }
                else { workspace.playlists.create(name) }
            }
        }
        .alert("删除播放列表？", isPresented: Binding(get: { pendingPlaylistDeletion != nil }, set: { if !$0 { pendingPlaylistDeletion = nil } })) {
            Button("删除", role: .destructive) {
                if let playlist = pendingPlaylistDeletion { workspace.playlists.delete(playlist) }
                pendingPlaylistDeletion = nil
            }
            Button("取消", role: .cancel) { pendingPlaylistDeletion = nil }
        } message: {
            Text("“\(pendingPlaylistDeletion?.name ?? "")”及其歌曲顺序将被删除。音乐库和原文件保留。")
        }
        .alert("播放列表操作未完成", isPresented: Binding(get: { workspace.playlists.errorMessage != nil }, set: { if !$0 { workspace.playlists.clearError() } })) {
            Button("好") { workspace.playlists.clearError() }
        } message: { Text(workspace.playlists.errorMessage ?? "") }
        .onChange(of: rowModel.resultRevision) { selectedTracks.formIntersection(rows.map(\.id)) }
        .onChange(of: activeSearch.results) { rebuildRows() }
        .onChange(of: sortOrder) { rebuildRows() }
        .onChange(of: selectedSource) { selectedTracks = []; rebuildRows() }
        .onChange(of: showExcluded) {
            let query = showExcluded ? search.query : excludedSearch.query
            activeSearch.query = query
            selectedTracks = []
            rebuildRows()
        }
        .confirmationDialog("从音乐库排除所选的 \(pendingExclusion.count) 首歌曲？", isPresented: Binding(get: { !pendingExclusion.isEmpty }, set: { if !$0 { pendingExclusion = [] } }), titleVisibility: .visible) {
            Button("排除歌曲", role: .destructive) { library.setExcluded(pendingExclusion, true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("原文件不会删除，更新曲库后也不会重新加入。可在“已排除的歌曲”中恢复。")
        }
        .onChange(of: playback.errorMessage) { if playback.errorMessage != nil { library.checkAvailability() } }
        .onChange(of: lyricsRequest) { if workspace.isLyricsVisible { workspace.lyrics.configure(lyricsRequest) } }
        .onChange(of: workspace.isLyricsVisible) {
            if workspace.isLyricsVisible { workspace.isQueueVisible = false; workspace.lyrics.configure(lyricsRequest) }
        }
        .onChange(of: workspace.isQueueVisible) { if workspace.isQueueVisible { workspace.isLyricsVisible = false } }
        .onExitCommand { workspace.isQueueVisible = false; workspace.isLyricsVisible = false }
    }

    private var libraryPane: some View {
        VStack(spacing: 0) {
            header
            LibraryImportStatusView(model: library)
            if library.errorMessage != nil {
                Button("操作未完成，查看详情") { manage() }
                    .buttonStyle(.link).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            if metadata.warningCount > 0 {
                Text("部分歌曲信息未能完整读取，已显示可用信息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if showExcluded {
                HStack {
                    Text("已排除的歌曲").font(.headline)
                    Text("原文件保留，可选择歌曲恢复。").foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Button("返回音乐库") { showExcluded = false }
                }.padding(.horizontal, 20).padding(.bottom, 12)
            }
            if library.summary != nil { searchBar }
            if let error = activeSearch.errorMessage ?? rowModel.errorMessage { Text(error).foregroundStyle(.red).padding(.horizontal, 20) }
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func configureLibrary() {
        workspace.restorePlaybackIfReady()
        metadata.load(library.summary)
        search.configure(library.summary)
        excludedSearch.configure(library.library.summary(excluded: true))
        rebuildRows()
    }

    private func rebuildRows() {
        rowModel.update(visibleTracks, in: library.library, order: sortOrder)
    }

    private func play(_ id: String, selected: Set<String>) {
        let tracks = LibraryTableData.playable(rows, selected: selected)
        guard let track = tracks.first(where: { $0.id == id }) else { return }
        playback.play(track, in: tracks, bookmarks: library.playbackBookmarks)
    }

    private var suggestedPlaylistName: String {
        let names = workspace.playlists.playlists.map(\.name)
        var name = "新播放列表", number = 2
        while (try? SavedPlaylist.uniqueName(name, existing: names)) == nil {
            name = "新播放列表 \(number)"
            number += 1
        }
        return name
    }

    private func newPlaylist() { playlistEditor = .create }

    private func addToPlaylist(_ id: String, selected: Set<String>) {
        guard let playlist = workspace.playlists.playlist(id) else { return }
        let tracks = rows.filter { selected.contains($0.id) }.map(\.track)
        workspace.playlists.insert(tracks.map { PlaylistItem.capture($0, in: library.library) }, into: playlist)
    }

    private func enqueue(_ ids: Set<String>) {
        let tracks = LibraryTableData.playable(rows, selected: ids)
        _ = playback.enqueue(tracks, bookmarks: library.playbackBookmarks)
        workspace.isQueueVisible = true
    }

    private func exclude(_ ids: Set<String>) {
        pendingExclusion = rows.filter { ids.contains($0.id) }.map(\.track)
    }

    private func restore(_ ids: Set<String>) {
        library.setExcluded(rows.filter { ids.contains($0.id) }.map(\.track), false)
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
            Menu {
                Button("已排除的歌曲") { showExcluded = true }
                Divider()
                Toggle("显示来源列", isOn: $showSourceColumn)
            } label: { Label("更多", systemImage: "ellipsis").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多曲库操作")
        }.padding(20)
    }

    private var searchBar: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索歌曲或艺术家", text: Binding(get: { activeSearch.query }, set: { activeSearch.query = $0 }))
                    .textFieldStyle(.plain).focused($isSearchFocused)
                    .accessibilityLabel("搜索歌曲或艺术家").help("支持中文、拼音和首字母搜索")
                if !activeSearch.query.isEmpty {
                    Button { activeSearch.query = ""; isSearchFocused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isSearchFocused ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSearchFocused ? 2 : 1) }
            .frame(maxWidth: 320)
            Spacer(minLength: 16)
            if rowModel.isPreparing {
                ProgressView().controlSize(.small).help("正在整理歌曲列表")
            }
            Text(activeSearch.isSearching ? "搜索中…" : activeSearch.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "共 \(sourceTracks.count) 首" : "\(visibleTracks.count) / \(sourceTracks.count) 首")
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
            let isFiltering = !activeSearch.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ContentUnavailableView(isFiltering ? "没有匹配的歌曲" : (showExcluded ? "没有已排除的歌曲" : "还没有歌曲"), systemImage: showExcluded && !isFiltering ? "checkmark.circle" : "magnifyingglass", description: Text(isFiltering ? "换个关键词试试，或清除搜索。" : (showExcluded ? "排除的歌曲可以在这里恢复到音乐库。" : "添加音乐文件夹，或更新现有位置。")))
        } else {
            MusicLibraryTable(rows: rows, currentTrackID: playback.selectedTrack?.id, isPlaying: playback.snapshot.state == .playing, isExcluded: showExcluded, isWorking: library.isWorking, showSource: showSourceColumn, libraryRevision: library.library.revision, selection: $selectedTracks, sortOrder: $sortOrder, play: play, enqueue: enqueue, exclude: exclude, restore: restore, playlists: workspace.playlists.playlists, playlistWorking: workspace.playlists.isWorking, addToPlaylist: addToPlaylist, isPreparing: rowModel.isPreparing)
        }
    }
}

private enum PlaylistEditor: Identifiable {
    case create, rename(SavedPlaylist)
    var id: String { playlist?.id ?? "create" }
    var playlist: SavedPlaylist? { if case let .rename(value) = self { value } else { nil } }
}
