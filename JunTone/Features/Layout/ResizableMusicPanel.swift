import SwiftUI

/// Only the narrow left edge captures resize gestures; table/lyrics gestures
/// remain inside their original views. Write preferences once on release.
struct ResizableMusicPanel<Content: View>: View {
    let layout: WorkspaceLayoutModel
    let panel: FloatingMusicPanel
    let availableWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var dragStart: Double?
    @State private var dragWidth: Double?
    @State private var hovering = false

    private var title: String { panel == .queue ? "调整队列宽度" : "调整歌词宽度" }
    private var width: Double {
        dragWidth.map { min($0, max(0, Double(availableWidth))) } ?? layout.value.visibleWidth(for: panel, available: Double(availableWidth))
    }

    var body: some View {
        content()
            .frame(width: width)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)) }
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(.secondary.opacity(hovering || dragStart != nil ? 0.5 : 0.18))
                    .frame(width: 3, height: 30)
                    .frame(width: 12).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { setHover($0) }
                    .onDisappear { setHover(false) }
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { event in
                            if dragStart == nil { dragStart = width }
                            dragWidth = resized((dragStart ?? width) - event.translation.width)
                        }
                        .onEnded { _ in
                            if let dragWidth { layout.setPanelWidth(dragWidth, for: panel) }
                            dragStart = nil; dragWidth = nil
                        })
                    .help("向左或向右拖动以调整宽度")
                    .accessibilityLabel(title)
                    .accessibilityValue("\(Int(width)) 点")
                    .accessibilityAdjustableAction { direction in
                        layout.setPanelWidth(resized(width + (direction == .increment ? 20 : -20)), for: panel)
                    }
            }
            .shadow(color: .black.opacity(0.15), radius: 14, y: 5)
    }

    private func setHover(_ inside: Bool) {
        guard hovering != inside else { return }
        hovering = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }

    private func resized(_ proposed: Double) -> Double {
        min(max(proposed, min(WorkspaceLayout.panelRange.lowerBound, Double(availableWidth))),
            min(WorkspaceLayout.panelRange.upperBound, Double(availableWidth)))
    }
}

/// Overlay one panel at a time without resizing the library.
struct WorkspacePanels: View {
    let workspace: MusicWorkspace

    var body: some View {
        if let panel = workspace.layout.value.panel {
            GeometryReader { geometry in
                ResizableMusicPanel(layout: workspace.layout, panel: panel, availableWidth: max(0, geometry.size.width - 24)) {
                    switch panel {
                    case .lyrics:
                        LyricsPanel(model: workspace.lyrics, playback: workspace.playback, appearance: workspace.appearance,
                                    onlineSettings: workspace.onlineLyricsSettings, onlineService: workspace.onlineLyricsService) {
                            workspace.isLyricsVisible = false
                        }
                    case .queue:
                        PlaybackQueuePanel(model: workspace.playback, library: workspace.library.library, showInfo: workspace.showInfo) {
                            workspace.isQueueVisible = false
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
    }
}
