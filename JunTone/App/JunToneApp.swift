import SwiftUI

@main
struct JunToneApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var workspace: MusicWorkspace?
    init() {
        let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
        _workspace = State(initialValue: isTestHost ? nil : MusicWorkspace())
        AppLog.lifecycle.info("JunTone launched")
    }

    var body: some Scene {
        Window("钧天 · JunTone", id: "main") {
            if let workspace { WelcomeView(workspace: workspace).workspaceAppearance(workspace.appearance.value).onAppear { lifecycle.workspace = workspace } }
            else { Color.clear }
        }
        .defaultSize(width: 960, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                if let workspace {
                    Button("导入播放列表…") { PlaylistPanels.importM3U8(workspace.playlists) }
                        .disabled(!workspace.playlists.isLoaded || workspace.playlists.isWorking)
                }
            }
            CommandGroup(after: .sidebar) {
                if let workspace {
                    Button(workspace.isLyricsVisible ? "隐藏歌词" : "显示歌词") { workspace.isLyricsVisible.toggle() }
                    Button(workspace.isQueueVisible ? "隐藏播放队列" : "显示播放队列") { workspace.isQueueVisible.toggle() }
                    Button("收起悬浮面板") { workspace.layout.setPanel(nil) }
                        .keyboardShortcut(.cancelAction)
                        .disabled(workspace.layout.value.panel == nil)
                    Divider()
                    Button("恢复默认布局") { workspace.layout.reset() }
                }
            }
        }
        Settings {
            if let workspace { AppearanceSettings(model: workspace.appearance, output: workspace.output, playback: workspace.playback, equalizer: workspace.equalizer) }
        }
        Window("音乐文件夹", id: "music-folders") {
            if let workspace { MusicFolderManager(workspace: workspace).workspaceAppearance(workspace.appearance.value) }
            else { Color.clear }
        }
        .defaultSize(width: 640, height: 500)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
