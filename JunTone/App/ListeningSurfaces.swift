import AppKit
import Observation
import SwiftUI

@MainActor
final class ListeningSurfaces: NSObject {
    private weak var workspace: MusicWorkspace?
    private weak var mainWindow: NSWindow?
    private var openMainWindow: (() -> Void)?
    private var status: NSStatusItem?
    private var statusCaption = ""
    private let statusPopover = NSPopover()
    private var mini: NSPanel?
    private var desktop: NSPanel?
    private let miniVolume = MiniVolumeWindow()

    init(workspace: MusicWorkspace) { self.workspace = workspace }

    func start(openLibrary: @escaping () -> Void) {
        openMainWindow = openLibrary
        guard status == nil, let workspace else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status = item
        item.autosaveName = "JunTone.Listening"
        if let button = item.button {
            let image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "钧天")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(toggleStatusPopover)
            button.toolTip = "钧天 · 播放控制"
            button.setAccessibilityLabel("钧天")
        }
        statusPopover.behavior = .transient
        statusPopover.contentViewController = NSHostingController(rootView: MenuListeningView(
            playback: workspace.playback, library: workspace.library, lyrics: workspace.lyrics,
            preferences: workspace.listeningPreferences, appearance: workspace.appearance,
            showMini: { [weak self] in self?.showMini() },
            showLibrary: { [weak self] in self?.showLibrary() }
        ))
        observePresentation()
        observeStatusCaption()
    }

    func attachMainWindow(_ window: NSWindow) { mainWindow = window }

    func showMini() {
        guard let workspace else { return }
        statusPopover.performClose(nil)
        guard mainWindow?.attachedSheet == nil else { return }
        let panel: NSPanel
        if let mini { panel = mini }
        else {
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 137),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "迷你播放器"
            panel.identifier = NSUserInterfaceItemIdentifier("JunTone.MiniPlayer")
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(rootView: MiniPlayerView(
                playback: workspace.playback, library: workspace.library, preferences: workspace.listeningPreferences,
                appearance: workspace.appearance,
                openLibrary: { [weak self] in self?.showLibrary() },
                registerVolumeAnchor: { [weak self] in self?.miniVolume.anchor = $0 },
                toggleVolume: { [weak self] in self?.toggleMiniVolume() }
            ))
            panel.center()
            panel.setFrameUsingName("JunTone.MiniPlayer", force: true)
            panel.setFrameAutosaveName("JunTone.MiniPlayer")
            panel.setContentSize(NSSize(width: 370, height: 137))
            mini = panel
        }
        applyMiniLevel(workspace.listeningPreferences.value.miniPinned)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        mainWindow?.orderOut(nil)
    }

    private func toggleMiniVolume() {
        guard let mini, let workspace else { return }
        miniVolume.toggle(parent: mini, playback: workspace.playback, preferences: workspace.listeningPreferences,
                          appearance: workspace.appearance)
    }

    func showLibrary() {
        miniVolume.close()
        statusPopover.performClose(nil)
        if let mainWindow {
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        mini?.orderOut(nil)
        NSApp.activate()
    }

    func reopen() {
        if let mini, mini.isVisible {
            mini.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else {
            showLibrary()
        }
    }

    func close() {
        miniVolume.close()
        statusPopover.close()
        statusPopover.contentViewController = nil
        if let status { NSStatusBar.system.removeStatusItem(status) }
        status = nil
        statusCaption = ""
        mini?.orderOut(nil)
        desktop?.orderOut(nil)
        mini = nil
        desktop = nil
    }

    @objc private func toggleStatusPopover() {
        miniVolume.close()
        if statusPopover.isShown { statusPopover.performClose(nil) }
        else if let button = status?.button {
            NSApp.activate()
            statusPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func observePresentation() {
        guard status != nil, let workspace else { return }
        withObservationTracking {
            let settings = workspace.listeningPreferences.value.normalized
            applyMiniLevel(settings.miniPinned)
            applyDesktop(settings, workspace: workspace)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePresentation() }
        }
    }

    private func applyMiniLevel(_ pinned: Bool) {
        guard let mini else { return }
        mini.isFloatingPanel = pinned
        mini.level = pinned ? .floating : .normal
    }

    private func applyDesktop(_ settings: ListeningPreferences, workspace: MusicWorkspace) {
        guard settings.desktopLyrics else {
            desktop?.orderOut(nil)
            return
        }
        var visibleFrame = (desktop?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 640, height: 480)
        let preferredWidth = 328 + 9 * settings.desktopFontSize
        var size = NSSize(width: min(visibleFrame.width - 24, preferredWidth), height: 30 + settings.desktopFontSize * 3.45)
        let panel: NSPanel
        if let desktop { panel = desktop }
        else {
            panel = NSPanel(contentRect: NSRect(x: visibleFrame.midX - size.width / 2,
                                               y: visibleFrame.minY + 32, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "桌面歌词"
            panel.identifier = NSUserInterfaceItemIdentifier("JunTone.DesktopLyrics")
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let controller = NSHostingController(rootView: DesktopLyricsView(
                playback: workspace.playback, lyrics: workspace.lyrics, preferences: workspace.listeningPreferences,
                appearance: workspace.appearance))
            controller.sizingOptions = []
            panel.contentViewController = controller
            panel.setFrameUsingName("JunTone.DesktopLyrics", force: true)
            panel.setFrameAutosaveName("JunTone.DesktopLyrics")
            if let screen = panel.screen {
                visibleFrame = screen.visibleFrame
                size.width = min(visibleFrame.width - 24, preferredWidth)
            }
            desktop = panel
        }
        panel.isMovable = !settings.desktopLocked
        let currentFrame = panel.frame
        let origin = NSPoint(x: min(visibleFrame.maxX - size.width, max(visibleFrame.minX, currentFrame.minX)),
                             y: min(visibleFrame.maxY - size.height, max(visibleFrame.minY, currentFrame.minY)))
        let frame = NSRect(origin: origin, size: size)
        if frame != currentFrame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func observeStatusCaption() {
        guard let status, let button = status.button, let workspace else { return }
        withObservationTracking {
            let caption: String
            if workspace.listeningPreferences.value.menuLyrics, let track = workspace.playback.selectedTrack {
                let document = workspace.lyrics.request?.track.id == track.id ? workspace.lyrics.result.document : nil
                let lines = ListeningLyricLines(document, at: workspace.playback.snapshot.position)
                let line = lines.current.isEmpty
                    ? ListeningTrack(playback: workspace.playback, library: workspace.library).title : lines.current
                caption = Self.statusText(line, font: button.font ?? .menuBarFont(ofSize: 0))
            } else {
                caption = ""
            }
            if caption != statusCaption {
                statusCaption = caption
                status.length = caption.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
                button.title = caption
                button.imagePosition = caption.isEmpty ? .imageOnly : .imageLeading
                button.setAccessibilityValue(caption)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStatusCaption() }
        }
    }

    static func statusText(_ text: String, font: NSFont) -> String {
        let initial = text.prefix(49)
        let prefix = initial.prefix(48)
        var candidate = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var ellipsis = initial.count > 48 ? "…" : ""
        while !candidate.isEmpty && ((candidate + ellipsis) as NSString).size(withAttributes: [.font: font]).width > 176 {
            candidate.removeLast()
            ellipsis = "…"
        }
        return candidate + ellipsis
    }
}
