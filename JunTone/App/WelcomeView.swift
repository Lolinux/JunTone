import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @State private var library = LibraryFolderModel()
    @State private var playback = PlaybackModel()
    @State private var metadata = TrackMetadataModel()
    @State private var isChoosingFolder = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("钧天 · JunTone").font(.title2.weight(.medium))
                    if let summary = library.summary {
                        Text("\(summary.name) · \(summary.scan.flacCount) 个 FLAC 文件")
                            .foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("你的音乐，由你定义。").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if library.isWorking {
                    ProgressView().controlSize(.small)
                    Button("取消扫描") { library.cancel() }
                }
                HStack {
                    Button(library.summary == nil ? "添加音乐文件夹" : "更换音乐文件夹", systemImage: "folder.badge.plus") {
                        isChoosingFolder = true
                    }
                    if library.summary != nil || library.errorMessage != nil {
                        Button("重新扫描", systemImage: "arrow.clockwise") { library.restore() }
                    }
                }.disabled(library.isWorking)
            }.padding(20)

            if let error = library.errorMessage {
                Text(error).foregroundStyle(.red).padding(.horizontal, 20)
            }
            if let status = library.statusMessage {
                Text(status).foregroundStyle(.secondary)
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
            Divider()
            if let summary = library.summary, !summary.scan.tracks.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(summary.scan.tracks) { track in
                            let information = metadata.value(for: track)
                            Button {
                                if let bookmark = summary.bookmarkData { playback.play(track, bookmark: bookmark) }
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
                            .disabled(library.isWorking || summary.bookmarkData == nil)
                        }
                    }.padding(12)
                }
            } else {
                ContentUnavailableView(
                    library.summary == nil ? "添加音乐文件夹" : "没有找到 FLAC 文件",
                    systemImage: "music.note",
                    description: Text("选择本地音乐目录后，点击曲目开始播放。")
                )
            }
            Divider()
            PlaybackControls(model: playback, metadata: playback.selectedTrack.map { metadata.value(for: $0) } ?? TrackMetadata())
        }
        .frame(minWidth: 760, minHeight: 520)
        .task { library.restoreIfNeeded() }
        .onChange(of: library.summary) {
            playback.reset()
            if library.summary == nil { metadata.load(nil) }
        }
        .onChange(of: library.revision) { metadata.load(library.summary) }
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
