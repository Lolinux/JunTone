import SwiftUI
import AVFoundation

/// A snapshot of the inspected row, independent of selection, playback and file access.
struct SongInformation: Identifiable {
    let id: String
    let track: LibraryTrack
    let title: String
    let artist: String
    let album: String
    let albumArtist: String?
    let artwork: Data?
    let disc: String
    let number: String
    let fileName: String?

    init(track: LibraryTrack, metadata: TrackMetadata, unlinked: Bool = false) {
        self.track = track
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
    let workspace: MusicWorkspace
    @State private var search: RecordingContext?
    @State private var duration: Double?
    @State private var originalYear: Int?
    @State private var confirming = false
    @State private var restoring = false
    @State private var notice = ""
    private var current: TrackMetadata? { workspace.library.library.metadata[info.id] }
    private var year: Int? { current?.supplement?.year ?? originalYear }
    private var revision: String? { workspace.library.folders.first { $0.id == info.track.sourceID }?.revision }
    private var bookmarks: [String: Data] { workspace.library.playbackBookmarks }
    @State private var source: SupportedAudioFormat.Info?
    @State private var unavailable = false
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
                AlbumArtwork(data: current == nil ? info.artwork : current?.artwork, size: 176)
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                ViewThatFits(in: .vertical) {
                    details.fixedSize(horizontal: false, vertical: true)
                    ScrollView { details }
                }
                .frame(maxWidth: .infinity, minHeight: 176, maxHeight: 320, alignment: .topLeading)
            }
            if let current, let revision, info.fileName != nil {
                Divider()
                HStack {
                    if let extra = current.supplement {
                        Button("恢复原资料…") { confirming = true }
                            .alert("恢复这首歌的原资料？", isPresented: $confirming) {
                                Button("取消", role: .cancel) {}
                                Button("恢复原资料", role: .destructive) { restore(revision) }
                            } message: {
                                Text("将移除曲库中补充的" + extra.fields.joined(separator: "、") + "，重新显示原资料。")
                            }
                    }
                    Text(notice.isEmpty ? (current.supplement?.fields.joined(separator: "、").appending("已补充") ?? "") : notice)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("查找资料…", systemImage: "magnifyingglass") {
                        notice = ""
                        search = RecordingContext(title: current.displayTitle(for: info.track), artist: current.artist,
                            album: current.album, year: year, artwork: current.artwork, duration: duration,
                            revision: revision, supplement: current.supplement)
                    }
                    .buttonStyle(.borderedProminent).disabled(source == nil && !unavailable)
                }.disabled(restoring || workspace.library.isWorking)
            }
        }
        .padding(24).frame(width: 536)
        .sheet(item: $search) { context in
            RecordingPanel(context: context, settings: workspace.recordingSettings) { value in
                try await workspace.library.saveSupplement(value, for: info.track, revision: context.revision, index: workspace.index)
                notice = "资料已保存到曲库"
            }
        }
        .accessibilityIdentifier("song-information")
        .task(id: info.id) {
            source = nil
            unavailable = false
            guard info.fileName != nil, let id = info.track.sourceID, let bookmark = bookmarks[id] else {
                unavailable = true
                return
            }
            do {
                let result = try await PlaybackFileAccess().songDetails(info.track, bookmark: bookmark)
                try Task.checkCancellation()
                duration = result.duration
                originalYear = result.year
                source = result.format
            } catch is CancellationError { return }
            catch { unavailable = true }
        }
    }

    private func restore(_ revision: String) {
        restoring = true
        Task {
            defer { restoring = false }
            do {
                try await workspace.library.saveSupplement(nil, for: info.track, revision: revision, index: workspace.index)
                notice = "已恢复原资料"
            } catch { notice = error.localizedDescription }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(info.title).font(.title2.weight(.semibold))
            Text(info.artist).font(.title3).foregroundStyle(.secondary)
            Divider().padding(.vertical, 6)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                field("专辑", current?.displayAlbum ?? info.album)
                field("发行年份", year.map(String.init) ?? "—")
                if let artist = info.albumArtist { field("专辑艺术家", artist) }
                field("碟号", info.disc)
                field("曲序", info.number)
                if let name = info.fileName { field("文件名", name) }
                if let source {
                    field("音频格式", source.codecName)
                    field("音源规格", [source.sampleRateText, source.depthText, source.channelText].compactMap { $0 }.joined(separator: " · "))
                    if let rate = source.bitRateText { field("平均码率", rate) }
                } else if unavailable { field("音源规格", "暂时无法读取") }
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

extension PlaybackFileAccess {
    func songDetails(_ track: LibraryTrack, bookmark: Data) async throws
        -> (format: SupportedAudioFormat.Info, duration: Double?, year: Int?) {
        let lease = try await open(track, bookmark: bookmark)
        defer { withExtendedLifetime(lease) {} }
        let info = try SupportedAudioFormat.inspect(lease.url, includeTechnicalDetails: true)
        let asset = AVURLAsset(url: lease.url)
        var duration: Double?
        var year: Int?
        if let cue = track.cue {
            let end = cue.end.map { Double($0) / CUETrack.framesPerSecond } ?? cue.sourceDuration
            duration = end - Double(cue.start) / CUETrack.framesPerSecond
        } else {
            do {
                let seconds = try await asset.load(.duration).seconds
                if seconds.isFinite && seconds > 0 && seconds < 86_400 { duration = seconds }
            } catch { try Task.checkCancellation(); AppLog.metadata.warning("Duration unavailable") }
        }
        do {
            for item in try await asset.load(.metadata) {
                let key = (item.key as? String)?.uppercased() ?? ""
                guard item.commonKey == .commonKeyCreationDate || ["DATE","YEAR","TDRC","TYER","©DAY","ICRD"].contains(key) else { continue }
                if let value = try await item.load(.stringValue), let number = Int(value.prefix(4)),
                   (1000...9999).contains(number) { year = number; break }
            }
        } catch { try Task.checkCancellation(); AppLog.metadata.warning("Release year unavailable") }
        return (info, duration, year)
    }
}
