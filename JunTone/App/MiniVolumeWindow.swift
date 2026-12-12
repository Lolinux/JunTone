import AppKit
import SwiftUI

struct MiniVolumeAnchor: NSViewRepresentable {
    let register: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        register(view)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { register(view) }
}

struct MiniVolumePosition {
    let frame: NSRect
    let above: Bool
    let tipX: CGFloat

    init(anchor: NSRect, parent: NSRect, screen: NSRect, size: NSSize, vertical: Bool) {
        let gap: CGFloat = 3
        let edge: CGFloat = 5
        let alignedX = vertical ? anchor.midX - size.width / 2 : anchor.maxX - size.width
        let x = max(screen.minX + edge, min(alignedX, screen.maxX - edge - size.width))
        let belowY = parent.minY - gap - size.height
        above = belowY < screen.minY + edge
        let y = above ? min(parent.maxY + gap, screen.maxY - edge - size.height) : belowY
        frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        tipX = max(10, min(anchor.midX - x, size.width - 10))
    }
}

@MainActor
final class MiniVolumeWindow: NSObject {
    weak var anchor: NSView?
    private var panel: NSPanel?
    private var monitor: Any?

    func toggle(parent: NSPanel, playback: PlaybackModel, preferences: ListeningPreferencesModel,
                appearance: AppearanceModel) {
        if panel != nil { close(); return }
        guard let anchor, anchor.window === parent, let screen = parent.screen else { return }
        let vertical = preferences.value.volumeLayout == .vertical
        let position = MiniVolumePosition(anchor: parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)),
                                          parent: parent.frame, screen: screen.visibleFrame,
                                          size: NSSize(width: vertical ? 59 : 202, height: vertical ? 150 : 48),
                                          vertical: vertical)
        let panel = VolumePanel(contentRect: position.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.title = "音量"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let host = NSHostingController(rootView: VolumeCard(position: position, playback: playback,
                                                            preferences: preferences, appearance: appearance))
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setFrame(position.frame, display: false)
        self.panel = panel
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSWindow.willCloseNotification, object: parent)
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSWindow.didMoveNotification, object: parent)
        NotificationCenter.default.addObserver(self, selector: #selector(dismiss),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    let parent = panel.parent
                    self.close()
                    parent?.makeKey()
                    return nil
                }
                return event
            }
            if event.window !== panel {
                if event.type == .leftMouseDown, let anchor = self.anchor, anchor.window === event.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                self.close()
            }
            return event
        }
    }

    @objc private func dismiss() { close() }

    func close() {
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let panel else { return }
        self.panel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private final class VolumePanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
}

private struct VolumeCard: View {
    let position: MiniVolumePosition
    let playback: PlaybackModel
    let preferences: ListeningPreferencesModel
    let appearance: AppearanceModel

    var body: some View {
        MiniVolumePopover(playback: playback, preferences: preferences)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .padding(position.above ? .bottom : .top, 6)
            .overlay(alignment: position.above ? .bottomLeading : .topLeading) {
                Triangle().fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: 12, height: 7)
                    .rotationEffect(.degrees(position.above ? 180 : 0))
                    .offset(x: position.tipX - 6)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .workspaceAppearance(appearance.value)
    }

    private struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}
