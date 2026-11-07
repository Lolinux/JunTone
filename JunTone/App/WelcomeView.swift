import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @State private var library: LibraryFolderModel
    @State private var playback = PlaybackModel(preferences: PlaybackModePreferences(), volumePreferences: PlaybackVolumePreferences())
    @State private var metadata: TrackMetadataModel
    @State private var search: LibrarySearchModel
    @State private var isChoosingFolder = false
    @FocusState private var isSearchFocused: Bool

    init() {
        let index = SQLiteLibraryIndex()
        let metadataService = TrackMetadataService()
        _library = State(initialValue: LibraryFolderModel(service: IndexedLibraryService(index: index, metadata: metadataService)))
        _metadata = State(initialValue: TrackMetadataModel(service: metadataService))
        _search = State(initialValue: LibrarySearchModel(index: index))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("音乐库").font(.title2.weight(.semibold))
                    if let summary = library.summary {
                        Text(summary.name)
                            .foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("你的音乐，由你定义。").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack {
                    Button(library.summary == nil ? "添加音乐文件夹" : "更换音乐文件夹", systemImage: "folder.badge.plus") {
                        isChoosingFolder = true
                    }
                    if library.summary != nil || library.errorMessage != nil {
                        Button("重新扫描", systemImage: "arrow.clockwise") { library.rescan() }
                    }
                }.disabled(library.isWorking)
            }.padding(20)

            LibraryImportStatusView(model: library)
            if let error = library.errorMessage {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20)
            }
            if metadata.isLoading {
                Text("正在读取歌曲信息…").font(.caption).foregroundStyle(.secondary)
            }
            if metadata.warningCount > 0 {
                Text("部分歌曲信息未能完整读取，已显示可用信息。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let skipped = library.summary?.scan.skippedItemCount, skipped > 0 {
                Text("有 \(skipped) 个项目无法读取，已跳过。 ")
                    .foregroundStyle(.secondary)
            }
            if let summary = library.summary {
                HStack {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("搜索歌曲或艺术家", text: $search.query)
                            .textFieldStyle(.plain).focused($isSearchFocused)
                            .accessibilityLabel("搜索歌曲或艺术家")
                            .help("支持中文、拼音和首字母搜索")
                        if !search.query.isEmpty {
                            Button {
                                search.query = ""
                                isSearchFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(isSearchFocused ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSearchFocused ? 2 : 1)
                    }
                    .frame(maxWidth: 320)
                    Spacer(minLength: 16)
                    Group {
                        if search.isSearching {
                            Text("搜索中…")
                        } else if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("共 \(summary.scan.flacCount) 首")
                        } else {
                            Text("\(search.results.count) / \(summary.scan.flacCount) 首")
                        }
                    }
                    .foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
                .disabled(summary.indexRevision == nil)
            }
            if let error = search.errorMessage {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20)
            }
            Divider()
            Group {
                if let summary = library.summary, !summary.scan.tracks.isEmpty {
                    if search.results.isEmpty {
                        ContentUnavailableView(search.isSearching ? "正在搜索…" : "没有匹配的歌曲", systemImage: "magnifyingglass", description: Text("换个关键词试试，或清除搜索查看全部歌曲。"))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(search.results) { track in
                                    let information = metadata.value(for: track)
                                    Button {
                                        if let bookmark = summary.bookmarkData {
                                            playback.play(track, in: summary.scan.tracks, bookmark: bookmark)
                                        }
                                    } label: {
                                        HStack(spacing: 12) {
                                            AlbumArtwork(data: information.artwork, size: 40)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(information.displayTitle(for: track)).lineLimit(1)
                                                Text(information.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer()
                                            Text(information.displayAlbum).foregroundStyle(.secondary).lineLimit(1)
                                                .frame(width: 160, alignment: .leading)
                                        }
                                        .padding(12)
                                        .contentShape(Rectangle())
                                        .background(playback.selectedTrack == track ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(information.displayTitle(for: track))，艺术家：\(information.displayArtist)，专辑：\(information.displayAlbum)")
                                    .accessibilityValue(information.artwork == nil ? "暂无封面" : "封面已载入")
                                    .disabled(summary.bookmarkData == nil)
                                }
                            }.padding(12)
                        }
                    }
                } else if library.isWorking {
                    ContentUnavailableView(
                        "正在加载音乐库", systemImage: "externaldrive.badge.plus",
                        description: Text("任务进度显示在上方，完成后即可浏览歌曲。")
                    )
                } else {
                    ContentUnavailableView(
                        library.summary == nil ? "添加音乐文件夹" : "没有找到 FLAC 文件",
                        systemImage: "music.note",
                        description: Text("选择本地音乐目录后，点击曲目开始播放。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PlaybackControls(model: playback, metadata: playback.selectedTrack.map { metadata.value(for: $0) } ?? TrackMetadata())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity, alignment: .top)
        .task { library.restoreIfNeeded() }
        .onChange(of: library.summary?.bookmarkData) {
            playback.reset()
            if library.summary == nil { metadata.load(nil) }
        }
        .onChange(of: library.revision) {
            metadata.load(library.summary)
            search.configure(library.summary)
        }
        .onChange(of: library.summary == nil) {
            if library.summary == nil { search.configure(nil) }
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { library.select(url) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { library.pickerFailed() }
            }
        }
    }
}

#Preview { WelcomeView() }
