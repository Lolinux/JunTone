import SwiftUI

struct PlaybackControls: View {
    let model: PlaybackModel
    let output: AudioOutputModel
    let openAudioSettings: (AppearanceModel.Page) -> Void
    var metadata = TrackMetadata()
    var isQueueVisible = false
    var toggleQueue: (() -> Void)?
    var isLyricsVisible = false
    var toggleLyrics: (() -> Void)?
    var sessionNotice: String?
    @Environment(\.interfaceStyle) private var style
    let showInfo: (SongInformation) -> Void
    @State private var isScrubbing = false
    @State private var scrubPosition: TimeInterval = 0

    private var playLabel: String { model.snapshot.state == .playing ? "暂停" : "播放" }
    private var canTogglePlayback: Bool { !model.queue.tracks.isEmpty && !model.isLoading && !model.isCommandRunning }
    private var position: TimeInterval { isScrubbing ? scrubPosition : model.snapshot.position }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 24) {
                trackInformation
                    .frame(maxWidth: .infinity, alignment: .leading)
                transportControls
                HStack(spacing: 12) {
                    iconButton("停止", symbol: "stop.fill", enabled: model.selectedTrack != nil) { model.stop() }
                    modeMenu
                    if let toggleQueue {
                        Button(action: toggleQueue) {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.system(size: 16)).frame(width: 32, height: 32)
                                .foregroundStyle(isQueueVisible ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.borderless).help(isQueueVisible ? "隐藏播放队列" : "显示播放队列")
                        .accessibilityLabel("播放队列").accessibilityValue(isQueueVisible ? "已展开" : "已收起")
                    }
                    PlaybackVolumeControl(model: model, output: output, openAudioSettings: openAudioSettings)
                    if let toggleLyrics {
                        Button(action: toggleLyrics) {
                            Image(systemName: "quote.bubble").font(.system(size: 16))
                                .frame(width: 32, height: 32)
                                .foregroundStyle(isLyricsVisible ? Color.accentColor : Color.primary)
                        }.buttonStyle(.borderless).help(isLyricsVisible ? "隐藏歌词" : "显示歌词")
                            .accessibilityLabel("歌词").accessibilityValue(isLyricsVisible ? "已展开" : "已收起")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Text(Self.time(position))
                    .frame(minWidth: 36, alignment: .trailing)
                Slider(
                    value: Binding(get: { position }, set: { scrubPosition = $0 }),
                    in: 0...max(1, model.snapshot.duration),
                    onEditingChanged: { editing in
                        if editing { scrubPosition = model.snapshot.position; isScrubbing = true }
                        else { isScrubbing = false; model.seek(to: scrubPosition) }
                    }
                )
                .disabled(!model.canSeek)
                .accessibilityLabel("播放进度")
                .accessibilityValue(Self.time(position))
                Text(Self.time(model.snapshot.duration))
                    .frame(minWidth: 36, alignment: .leading)
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("playback-time")

            if let sessionNotice {
                Text(sessionNotice).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let warning = output.warning {
                Text(warning).font(.caption).foregroundStyle(.secondary)
            } else if model.snapshot.outputInterrupted && model.errorMessage == nil {
                Text("音频输出已变化，点播放继续。").font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.errorMessage, output.warning == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text(error).foregroundStyle(.red).accessibilityLabel("播放错误：\(error)")
                    if model.snapshot.state == .failed && model.canPlayNext {
                        Text("可切换下一首，或重新选择歌曲。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .onChange(of: model.selectedTrack) { isScrubbing = false }
        .onChange(of: model.snapshot.state) {
            if [.idle, .stopped, .failed].contains(model.snapshot.state) { isScrubbing = false }
        }
    }

    private var trackInformation: some View {
        HStack(spacing: 12) {
            if let track = model.selectedTrack {
                Button { showInfo(SongInformation(track: track, metadata: metadata)) } label: {
                    AlbumArtwork(data: metadata.artwork, size: 48)
                }
                .buttonStyle(.plain).help("歌曲信息").accessibilityLabel("查看当前歌曲信息")
            } else {
                AlbumArtwork(data: nil, size: 48)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.selectedTrack.map { metadata.displayTitle(for: $0) } ?? "尚未播放")
                    .font(style.body.weight(.semibold)).lineLimit(1)
                if model.isLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在加载…")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(model.selectedTrack == nil ? "选择歌曲，开始聆听" : "\(metadata.displayArtist) · \(metadata.displayAlbum)")
                        .font(style.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .help(model.selectedTrack == nil ? "选择歌曲，开始聆听" : "\(metadata.displayArtist) · \(metadata.displayAlbum)")
    }

    private var transportControls: some View {
        HStack(spacing: 12) {
            iconButton("后退 10 秒", symbol: "gobackward.10", enabled: model.canSeek) {
                model.seek(to: model.snapshot.position - 10)
            }
            iconButton("上一首", symbol: "backward.end.fill", enabled: model.canPlayPrevious) { model.previous() }
            Button { model.togglePlayback() } label: {
                Image(systemName: model.snapshot.state == .playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white)
                    .background(.tint, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canTogglePlayback)
            .opacity(canTogglePlayback ? 1 : 0.4)
            .help(playLabel).accessibilityLabel(playLabel)
            iconButton("下一首", symbol: "forward.end.fill", enabled: model.canPlayNext) { model.next() }
            iconButton("前进 10 秒", symbol: "goforward.10", enabled: model.canSeek) {
                model.seek(to: model.snapshot.position + 10)
            }
        }
    }

    private var modeMenu: some View {
        Menu {
            Picker("播放模式", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
                ForEach(PlaybackMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("播放模式", systemImage: model.mode.symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 16))
                .frame(width: 32, height: 32)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("播放模式：\(model.mode.title)")
        .accessibilityLabel("播放模式")
        .accessibilityValue(model.mode.title)
    }

    private func iconButton(_ title: String, symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(!enabled)
        .help(title).accessibilityLabel(title)
    }

    static func time(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(0, seconds), 359_999)) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
