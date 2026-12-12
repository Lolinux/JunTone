import SwiftUI

struct DesktopLyricsView: View {
    let playback: PlaybackModel
    let lyrics: LyricsModel
    let preferences: ListeningPreferencesModel
    let appearance: AppearanceModel

    var body: some View {
        let settings = preferences.value.normalized
        let track = playback.selectedTrack
        let ready = lyrics.request?.track.id == track?.id
        let document = ready ? lyrics.result.document : nil
        let lines = ListeningLyricLines(document, at: playback.snapshot.position)
        let style = appearance.value.lyrics
        let main = message(lines, document: document, loading: !ready || lyrics.isLoading)
        VStack(spacing: 2) {
            line(main, size: settings.desktopFontSize, style: style, current: true)
            line(lines.next.isEmpty ? " " : lines.next, size: max(12, settings.desktopFontSize * 0.65), style: style, current: false)
        }
        .allowsHitTesting(false)
        .padding(.horizontal, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 13)
                .fill(Color(red: 0.06, green: 0.11, blue: 0.18).opacity(1 - settings.desktopTransparency))
        }
        .background { LyricWindowDrag(locked: settings.desktopLocked) }
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 0) {
                action(settings.desktopLocked ? "解锁歌词位置" : "锁定歌词位置",
                       icon: settings.desktopLocked ? "lock.fill" : "lock.open") {
                    preferences.value.desktopLocked.toggle()
                }
                action("关闭桌面歌词", icon: "xmark") { preferences.value.desktopLyrics = false }
            }
            .padding(5)
        }
    }

    private func message(_ lines: ListeningLyricLines, document: LyricsDocument?, loading: Bool) -> String {
        guard playback.selectedTrack != nil else { return "播放歌曲后显示歌词" }
        if loading { return "正在读取歌词…" }
        guard let doc = document else { return "这首歌没有可显示的歌词" }
        if !lines.current.isEmpty { return lines.current }
        return doc.activeIndex(at: playback.snapshot.position) == nil ? "前奏" : "间奏"
    }

    private func line(_ text: String, size: Double, style: LyricStyle, current: Bool) -> some View {
        let weight: Font.Weight = switch style.weight {
        case .regular: current ? .semibold : .regular
        case .medium: .medium
        case .bold: .bold
        }
        let font: Font = switch style.face {
        case .system: .system(size: size, weight: weight)
        case .song: .custom("STSongti-SC", fixedSize: size).weight(weight)
        case .kai: .custom("STKaitiSC", fixedSize: size).weight(weight)
        }
        return Text(verbatim: text).font(font)
            .foregroundStyle(current ? Color.white : Color(white: 0.88))
            .multilineTextAlignment(.center).lineLimit(2)
            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 12)).frame(width: 27, height: 26)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 2, y: 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

private struct LyricWindowDrag: NSViewRepresentable {
    let locked: Bool
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.locked = locked }

    final class DragView: NSView {
        var locked = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard !locked else { return }
            window?.performDrag(with: event)
        }
    }
}
