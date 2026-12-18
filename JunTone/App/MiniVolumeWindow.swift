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
    let onRight: Bool
    let tipY: CGFloat

    init(anchor: NSRect, parent: NSRect, screen: NSRect, size: NSSize) {
        let gap: CGFloat = 5
        let edge: CGFloat = 5
        let rightX = parent.maxX + gap
        let leftX = parent.minX - gap - size.width
        let rightRoom = screen.maxX - edge - rightX
        let leftRoom = parent.minX - gap - screen.minX - edge
        onRight = rightRoom >= size.width || rightRoom >= leftRoom
        let x = max(screen.minX + edge, min(onRight ? rightX : leftX, screen.maxX - edge - size.width))
        let y = max(screen.minY + edge, min(anchor.midY - size.height / 2, screen.maxY - edge - size.height))
        frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        tipY = max(12, min(frame.maxY - anchor.midY, size.height - 12))
    }
}

@MainActor
final class MiniVolumeWindow: NSObject {
    weak var anchor: NSView?
    private var panel: NSPanel?
    private var monitor: Any?

    func toggle(parent: NSPanel, playback: PlaybackModel, appearance: AppearanceModel) {
        if panel != nil { close(); return }
        guard let anchor, anchor.window === parent, let screen = parent.screen else { return }
        let position = MiniVolumePosition(anchor: parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)),
                                          parent: parent.frame, screen: screen.visibleFrame,
                                          size: NSSize(width: 58, height: 114))
        let panel = VolumePanel(contentRect: position.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.title = "音量"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let host = NSHostingController(rootView: VolumeCard(position: position, playback: playback, appearance: appearance))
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
    let appearance: AppearanceModel

    var body: some View {
        MiniVolumePopover(playback: playback)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .padding(position.onRight ? .leading : .trailing, 5)
            .overlay(alignment: position.onRight ? .topLeading : .topTrailing) {
                Pointer().fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: 6, height: 10)
                    .scaleEffect(x: position.onRight ? 1 : -1, y: 1)
                    .offset(y: position.tipY - 5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .workspaceAppearance(appearance.value)
    }

    private struct Pointer: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}
