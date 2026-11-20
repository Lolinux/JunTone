import AppKit
import UniformTypeIdentifiers

@MainActor
enum PlaylistPanels {
    static func importM3U8(_ model: PlaylistModel) {
        let panel = NSOpenPanel()
        panel.title = "导入播放列表"
        panel.prompt = "导入"
        panel.allowedContentTypes = ["m3u8", "m3u"].compactMap { UTType(filenameExtension: $0) }
        present(panel, selection: model.importM3U8)
    }

    static func exportM3U8(_ playlist: SavedPlaylist, folders: [MusicFolder], model: PlaylistModel) {
        let panel = NSSavePanel()
        panel.title = "导出播放列表"
        panel.prompt = "导出"
        panel.nameFieldStringValue = playlist.name.replacingOccurrences(of: "/", with: "-") + ".m3u8"
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u8") ?? .plainText]
        present(panel) { model.exportM3U8(playlist, folders: folders, to: $0) }
    }

    static func relink(_ item: String, in playlist: SavedPlaylist, model: PlaylistModel) {
        let panel = NSOpenPanel()
        panel.title = "重新关联歌曲"
        panel.message = "请选择已在音乐库中的音频文件。文件移动后，请先更新音乐库。"
        panel.prompt = "重新关联"
        panel.allowedContentTypes = SupportedAudioFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
        present(panel) { model.relink(item, in: playlist, to: $0) }
    }

    private static func present(_ panel: NSSavePanel, selection: @escaping @MainActor (URL) -> Void) {
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url { selection(url) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }
}
