import SwiftUI

struct DesktopLyricsView: View {
    let playback: PlaybackModel
    let lyrics: LyricsModel
    let preferences: ListeningPreferencesModel
    let appearance: AppearanceModel
    let openSettings: () -> Void

    var body: some View {
        let settings = preferences.value.normalized
        let track = playback.selectedTrack
        let ready = lyrics.request?.track.id == track?.id
        let document = ready ? lyrics.result.document : nil
        let lines = document?.desktopLines(at: playback.snapshot.position) ?? (current: "", next: "")
        let style = appearance.value.lyrics
        let opacity = 1 - settings.desktopTransparency
        let tint = settings.desktopTint
        let background = tint?.color.opacity(opacity) ?? .clear
        let darkInk = tint?.prefersDarkText(opacity: opacity) ?? false
        let ink = darkInk ? Color(white: 0.08) : .white
        let highlight = style.highlight.color(in: darkInk ? .light : .dark, primary: ink)
        let shadow = darkInk ? Color.clear : .black.opacity(0.9)
        VStack(spacing: 2) {
            line(lines.current, size: settings.desktopFontSize, style: style, current: true,
                 ink: highlight, shadow: shadow)
            if settings.desktopLineMode == .double, !lines.next.isEmpty {
                line(lines.next, size: settings.desktopNextFontSize, style: style, current: false,
                     ink: ink.opacity(0.85), shadow: shadow)
            }
        }
        .allowsHitTesting(false)
        .padding(.leading, 12).padding(.trailing, 86)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 13)
                .fill(lines.current.isEmpty ? Color.clear : background)
        }
        .overlay { LyricWindowDrag(locked: settings.desktopLocked).accessibilityHidden(true) }
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                action("歌词设置", icon: "gearshape", perform: openSettings)
                action(settings.desktopLocked ? "解锁歌词位置" : "锁定歌词位置",
                       icon: settings.desktopLocked ? "lock.fill" : "lock.open") {
                    preferences.value.desktopLocked.toggle()
                }
                action("关闭桌面歌词", icon: "xmark") { preferences.value.desktopLyrics = false }
            }
            .foregroundStyle(ink)
            .shadow(color: shadow, radius: 2, y: 1)
            .background(lines.current.isEmpty ? background : Color.clear, in: Capsule())
            .padding(.trailing, 5)
        }
    }

    private func line(_ text: String, size: Double, style: LyricStyle, current: Bool,
                      ink: Color, shadow: Color) -> some View {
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
            .foregroundStyle(ink)
            .lineLimit(1).minimumScaleFactor(0.72)
            .shadow(color: shadow, radius: 2, y: 1)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 11)).frame(width: 24, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

extension DesktopLyricTint {
    var color: Color {
        let rgb = components
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

struct LyricWindowDrag: NSViewRepresentable {
    let locked: Bool
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.locked = locked }

    final class DragView: NSView {
        var locked = false
        private var dragStart: (mouse: NSPoint, frame: NSRect)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard !locked, let window else { return }
            dragStart = (window.convertPoint(toScreen: event.locationInWindow), window.frame)
        }
        override func mouseDragged(with event: NSEvent) {
            guard !locked, let window, let dragStart else { return }
            let mouse = window.convertPoint(toScreen: event.locationInWindow)
            let frame = dragStart.frame.offsetBy(dx: mouse.x - dragStart.mouse.x, dy: mouse.y - dragStart.mouse.y)
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen
            window.setFrameOrigin(window.constrainFrameRect(frame, to: screen).origin)
        }
        override func mouseUp(with event: NSEvent) {
            defer { dragStart = nil }
            guard dragStart != nil, let window, !window.frameAutosaveName.isEmpty else { return }
            window.saveFrame(usingName: window.frameAutosaveName)
        }
    }
}
