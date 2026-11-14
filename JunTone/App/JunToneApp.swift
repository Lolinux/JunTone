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
            if let workspace { WelcomeView(workspace: workspace).onAppear { lifecycle.workspace = workspace } }
            else { Color.clear }
        }
        .defaultSize(width: 960, height: 640)
        .windowResizability(.contentMinSize)
        Window("音乐文件夹", id: "music-folders") {
            if let workspace { MusicFolderManager(workspace: workspace) }
            else { Color.clear }
        }
        .defaultSize(width: 640, height: 500)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
