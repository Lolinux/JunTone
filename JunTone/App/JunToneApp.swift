import SwiftUI

@main
struct JunToneApp: App {
    init() {
        AppLog.lifecycle.info("JunTone launched")
    }

    var body: some Scene {
        Window("钧天 · JunTone", id: "main") {
            WelcomeView()
        }
        .defaultSize(width: 960, height: 640)
        .windowResizability(.contentMinSize)
    }
}
