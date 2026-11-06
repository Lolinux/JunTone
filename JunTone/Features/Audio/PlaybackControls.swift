import SwiftUI

struct PlaybackControls: View {
    let model: PlaybackModel
    var metadata = TrackMetadata()
    @State private var isScrubbing = false
    @State private var scrubPosition: TimeInterval = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                AlbumArtwork(data: model.selectedTrack == nil ? nil : metadata.artwork, size: 72)
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.selectedTrack.map { metadata.displayTitle(for: $0) } ?? "选择一首歌曲开始播放")
                        .font(.headline).lineLimit(2)
                    if model.selectedTrack != nil {
                        Text("艺术家：\(metadata.displayArtist)").foregroundStyle(.secondary).lineLimit(1)
                        Text("专辑：\(metadata.displayAlbum)").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
            }
            HStack {
                Text(model.isLoading ? "正在加载…" : model.snapshot.state.rawValue)
                    .foregroundStyle(.secondary)
                Picker("播放模式", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
                    ForEach(PlaybackMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.menu).fixedSize()
                .accessibilityLabel("播放模式")
                if let index = model.queue.index {
                    Text("队列 \(index + 1) / \(model.queue.tracks.count)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Text("\(Self.time(isScrubbing ? scrubPosition : model.snapshot.position)) / \(Self.time(model.snapshot.duration))")
                    .monospacedDigit()
                    .accessibilityIdentifier("playback-time")
            }
            Slider(
                value: Binding(get: { isScrubbing ? scrubPosition : model.snapshot.position }, set: { scrubPosition = $0 }),
                in: 0...max(1, model.snapshot.duration),
                onEditingChanged: { editing in
                    if editing { scrubPosition = model.snapshot.position; isScrubbing = true }
                    else { isScrubbing = false; model.seek(to: scrubPosition) }
                }
            )
            .disabled(!model.canSeek)
            .accessibilityLabel("播放进度")
            .accessibilityValue(Self.time(isScrubbing ? scrubPosition : model.snapshot.position))

            HStack(spacing: 16) {
                Button("上一首", systemImage: "backward.end.fill") { model.previous() }
                    .disabled(!model.canPlayPrevious)
                Button(model.snapshot.state == .playing ? "暂停" : "播放", systemImage: model.snapshot.state == .playing ? "pause.fill" : "play.fill") {
                    model.togglePlayback()
                }
                .disabled(model.selectedTrack == nil || model.isLoading || model.isCommandRunning)
                Button("下一首", systemImage: "forward.end.fill") { model.next() }
                    .disabled(!model.canPlayNext)
                Button("停止", systemImage: "stop.fill") { model.stop() }
                    .disabled(model.selectedTrack == nil)
                Spacer()
                Button("后退10秒", systemImage: "gobackward.10") { model.seek(to: model.snapshot.position - 10) }
                    .disabled(!model.canSeek)
                Button("前进10秒", systemImage: "goforward.10") { model.seek(to: model.snapshot.position + 10) }
                    .disabled(!model.canSeek)
            }
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).accessibilityLabel("播放错误：\(error)")
                if model.snapshot.state == .failed && model.canPlayNext {
                    Text("已暂停连续播放，可点击下一首继续。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .onChange(of: model.selectedTrack) { isScrubbing = false }
        .onChange(of: model.snapshot.state) {
            if [.idle, .stopped, .failed].contains(model.snapshot.state) { isScrubbing = false }
        }
    }

    static func time(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(min(max(0, seconds), 359_999)) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
