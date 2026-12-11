import SwiftUI

/// Keep the playback ticker in this small view, away from the editable text fields.
struct LyricTransport: View {
    let playback: PlaybackModel
    let trackID: String
    let selection: Int?
    let onMark: (Int, TimeInterval) -> Void
    @State private var scrub: TimeInterval?
    @State private var marking = false

    var body: some View {
        if playback.selectedTrack?.id != trackID {
            Label("播放歌曲已切换。草稿仍属于原歌曲，可继续编辑或另存。", systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
        } else {
            let snapshot = playback.snapshot
            let playing = snapshot.state == .playing
            HStack(spacing: 12) {
                Group {
                    Button("后退 5 秒", systemImage: "gobackward.5") {
                        playback.seek(to: max(0, snapshot.position - 5))
                    }.disabled(!playback.canSeek).help("后退 5 秒")
                    Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                        playback.togglePlayback()
                    }.disabled(playback.isLoading || playback.isCommandRunning).help(playing ? "暂停" : "播放")
                    Button("前进 5 秒", systemImage: "goforward.5") {
                        playback.seek(to: min(snapshot.duration, snapshot.position + 5))
                    }.disabled(!playback.canSeek).help("前进 5 秒")
                }.labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3)
                Text(EditableLyric.timestamp(Int(((scrub ?? snapshot.position) * 1000).rounded())))
                    .font(.system(.caption, design: .monospaced))
                Slider(value: Binding(get: { scrub ?? snapshot.position }, set: { scrub = $0 }),
                       in: 0...max(1, snapshot.duration)) { editing in
                    if !editing, let scrub {
                        playback.seek(to: scrub)
                        self.scrub = nil
                    }
                }.disabled(!playback.canSeek).accessibilityLabel("试听进度")
                Text(PlaybackControls.time(snapshot.duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button {
                    guard let selection else { return }
                    marking = true
                    Task {
                        defer { marking = false }
                        guard let position = await playback.lyricPosition(for: trackID) else { return }
                        onMark(selection, position)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Text("标记时间")
                        Text("⌘↩").foregroundStyle(.secondary)
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(marking || selection == nil || !playback.canSeek || scrub != nil)
                .help("记录当前时间并选中下一行 (⌘↩)")
            }
            if let error = playback.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
        }
    }
}

struct LyricTimestamp: View {
    let row: EditableLyric
    let number: Int
    let draft: LyricDraft
    let select: () -> Void
    @State private var editing = false
    @State private var input = ""
    @State private var invalid = false
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            select()
            input = draft.timeLabel(for: row)
            invalid = false
            editing = true
        } label: {
            Text(row.milliseconds == nil ? "--:--.---" : draft.timeLabel(for: row))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(row.milliseconds == nil ? Color.secondary : Color.accentColor)
                .frame(width: 92, alignment: .trailing).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("编辑第 \(number) 行时间")
        .accessibilityLabel("第 \(number) 行时间")
        .accessibilityValue(row.milliseconds == nil ? "未标记" : draft.timeLabel(for: row))
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("第 \(number) 行时间").font(.headline)
                TextField("00:00.000", text: $input)
                    .monospacedDigit().focused($focused).onSubmit(commit)
                    .accessibilityLabel("分秒和毫秒")
                if invalid {
                    Text(LyricEditError.invalidTime.localizedDescription).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("清除") { input = ""; commit() }
                    Spacer()
                    Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("确定", action: commit).keyboardShortcut(.defaultAction)
                }.controlSize(.small)
            }.padding(14).frame(width: 240).onAppear { focused = true }
                // AppKit may return focus to the first field when the popover closes.
                .onDisappear { select() }
        }
    }

    private func commit() {
        do {
            try draft.setTime(input, for: row.id)
            editing = false
        } catch { invalid = true; focused = true }
    }
}
