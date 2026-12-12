import SwiftUI

struct ListeningTrack {
    let track: LibraryTrack?
    let tags: TrackMetadata

    @MainActor init(playback: PlaybackModel, library: MusicLibraryModel) {
        track = playback.selectedTrack
        tags = track.flatMap { library.library.metadata[$0.id] } ?? TrackMetadata()
    }

    var title: String { track.map { tags.displayTitle(for: $0) } ?? "尚未播放" }
}

struct CompactTransport: View {
    let playback: PlaybackModel

    var body: some View {
        HStack(spacing: 6) {
            control("上一首", symbol: "backward.end.fill", action: .previous)
            let playing = playback.snapshot.state == .playing
            let enabled = SystemPlaybackAction.toggle.isAvailable(on: playback)
            Button { SystemPlaybackAction.toggle.perform(on: playback) } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(.white)
                    .background(.tint, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            .accessibilityLabel(playing ? "暂停" : "播放")
            .help(playing ? "暂停" : "播放")
            control("下一首", symbol: "forward.end.fill", action: .next)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("播放控制")
    }

    private func control(_ name: String, symbol: String, action: SystemPlaybackAction) -> some View {
        Button { action.perform(on: playback) } label: {
            Image(systemName: symbol).frame(width: 30, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!action.isAvailable(on: playback))
        .accessibilityLabel(name).help(name)
    }
}

struct MiniPlayerView: View {
    let playback: PlaybackModel
    let library: MusicLibraryModel
    let preferences: ListeningPreferencesModel
    let appearance: AppearanceModel
    let openLibrary: () -> Void
    let registerVolumeAnchor: (NSView) -> Void
    let toggleVolume: () -> Void
    @State private var scrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var scrubTrack: String?

    var body: some View {
        let track = ListeningTrack(playback: playback, library: library)
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Spacer()
                Button {
                    preferences.value.miniPinned.toggle()
                } label: {
                    Image(systemName: preferences.value.miniPinned ? "pin.fill" : "pin")
                        .foregroundStyle(preferences.value.miniPinned ? Color.accentColor : .primary)
                        .frame(width: 26, height: 26)
                }
                .help(preferences.value.miniPinned ? "取消置顶" : "窗口置顶")
                .accessibilityLabel("窗口置顶")
                .accessibilityValue(preferences.value.miniPinned ? "已开启" : "已关闭")
                Button(action: openLibrary) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 26, height: 26)
                }
                .help("返回音乐库").accessibilityLabel("返回音乐库")
            }
            .buttonStyle(.borderless)
            .overlay {
                Text("迷你播放器").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            HStack(spacing: 10) {
                AlbumArtwork(data: track.tags.artwork, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: track.title).font(.headline).lineLimit(1)
                    Text(verbatim: track.track == nil ? "打开音乐库选择歌曲" :
                        playback.isLoading ? "正在加载…" : track.tags.displayArtist)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(track.title)
                CompactTransport(playback: playback)
            }
            HStack(spacing: 8) {
                Text(PlaybackControls.time(displayedPosition)).frame(minWidth: 28, alignment: .leading)
                Slider(value: Binding(get: { displayedPosition }, set: adjustPosition),
                       in: 0...max(1, playback.snapshot.duration), onEditingChanged: editProgress)
                    .disabled(!playback.canSeek).accessibilityLabel("播放进度")
                    .accessibilityValue(PlaybackControls.time(displayedPosition))
                Text(PlaybackControls.time(playback.snapshot.duration)).frame(minWidth: 28, alignment: .trailing)
                Button(action: toggleVolume) {
                    Image(systemName: playback.volume.symbol)
                        .font(.system(size: 15)).frame(width: 30, height: 28)
                }
                .buttonStyle(.borderless)
                .contextMenu {
                    Picker("音量滑块方向", selection: Binding(
                        get: { preferences.value.volumeLayout },
                        set: { preferences.value.volumeLayout = $0 }
                    )) {
                        ForEach(ListeningPreferences.VolumeLayout.allCases) { layout in
                            Text(layout.title).tag(layout)
                        }
                    }
                }
                .accessibilityLabel("音量")
                .accessibilityValue("\(playback.volume.percent)%")
                .help("音量")
                .background { MiniVolumeAnchor(register: registerVolumeAnchor).allowsHitTesting(false) }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            if let message = playback.errorMessage {
                Text(verbatim: message).font(.caption).foregroundStyle(.red)
                    .lineLimit(1).help(message)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(minWidth: 350)
        .workspaceAppearance(appearance.value)
        .onChange(of: playback.selectedTrack?.id) { scrubbing = false; scrubTrack = nil }
        .onChange(of: playback.canSeek) { if !playback.canSeek { scrubbing = false; scrubTrack = nil } }
    }

    private var displayedPosition: Double {
        let position = scrubbing ? scrubPosition : playback.snapshot.position
        return min(max(0, position), max(1, playback.snapshot.duration))
    }
    private func adjustPosition(_ position: Double) {
        if scrubbing { scrubPosition = position }
        else { playback.seek(to: position) }
    }
    private func editProgress(_ editing: Bool) {
        if editing {
            scrubPosition = playback.snapshot.position
            scrubTrack = playback.selectedTrack?.id
            scrubbing = true
        } else if scrubbing {
            scrubbing = false
            if scrubTrack == playback.selectedTrack?.id { playback.seek(to: scrubPosition) }
            scrubTrack = nil
        }
    }
}

struct MiniVolumePopover: View {
    let playback: PlaybackModel
    let preferences: ListeningPreferencesModel

    private var slider: some View {
        Slider(value: Binding(get: { playback.volume.sliderValue },
                              set: { playback.setVolume(($0 * 100).rounded() / 100) }), in: 0...1)
            .labelsHidden().accessibilityLabel("音量调节")
            .accessibilityValue("\(playback.volume.percent)%")
    }
    var body: some View {
        let vertical = preferences.value.volumeLayout == .vertical
        let value = Text("\(playback.volume.percent)%").monospacedDigit()
        Group {
            if vertical {
                VStack(spacing: 8) {
                    Text("音量")
                    slider.frame(width: 96).rotationEffect(.degrees(-90))
                        .frame(width: 24, height: 96)
                    value
                }
            } else {
                HStack(spacing: 10) { Text("音量"); slider.frame(width: 112); value }
            }
        }
        .font(.caption).padding(10)
    }
}

struct MenuListeningView: View {
    let playback: PlaybackModel
    let library: MusicLibraryModel
    let lyrics: LyricsModel
    let preferences: ListeningPreferencesModel
    let appearance: AppearanceModel
    let showMini: () -> Void
    let showLibrary: () -> Void

    var body: some View {
        let track = ListeningTrack(playback: playback, library: library)
        let ready = lyrics.request?.track.id == track.track?.id
        let document = ready ? lyrics.result.document : nil
        let lines = ListeningLyricLines(document, at: playback.snapshot.position)
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: track.track == nil ? track.title : track.title + " · " + track.tags.displayArtist)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if preferences.value.menuLyrics && track.track != nil {
                Text(verbatim: caption(lines, document: document, loading: !ready || lyrics.isLoading))
                    .font(.callout.weight(.semibold))
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CompactTransport(playback: playback).frame(maxWidth: .infinity)
            Divider()
            command("显示迷你播放器", icon: "rectangle.on.rectangle", action: showMini)
            command("打开音乐库", icon: "arrow.up.left.and.arrow.down.right", action: showLibrary)
            Divider()
            command("菜单栏歌词", icon: "menubar.rectangle", selected: preferences.value.menuLyrics) {
                preferences.value.menuLyrics.toggle()
            }
            command("桌面歌词", icon: "quote.bubble", selected: preferences.value.desktopLyrics) {
                preferences.value.desktopLyrics.toggle()
            }
        }
        .padding(12).frame(width: 280)
        .preferredColorScheme(appearance.value.theme.colorScheme)
    }

    private func caption(_ lines: ListeningLyricLines, document: LyricsDocument?, loading: Bool) -> String {
        if loading { return "正在读取歌词…" }
        if let doc = document {
            if !lines.current.isEmpty { return lines.current }
            return doc.activeIndex(at: playback.snapshot.position) == nil ? "前奏" : "间奏"
        }
        return "这首歌没有可显示的歌词"
    }
    private func command(_ text: String, icon: String, selected: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(text, systemImage: icon)
                Spacer()
                if selected == true { Image(systemName: "checkmark").imageScale(.small).accessibilityHidden(true) }
            }
            .frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected.map { $0 ? "已开启" : "已关闭" } ?? "")
    }
}
