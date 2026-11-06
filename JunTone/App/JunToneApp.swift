import SwiftUI

@main
struct JunToneApp: App {
    private let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
    init() {
        AppLog.lifecycle.info("JunTone launched")
    }

    var body: some Scene {
        Window("钧天 · JunTone", id: "main") {
            if isTestHost { Color.clear }
            else { WelcomeView() }
        }
        .defaultSize(width: 960, height: 640)
        .windowResizability(.contentMinSize)
    }
}
