import OSLog

enum AppLog {
    static let lifecycle = Logger(subsystem: "com.juntone.app", category: "lifecycle")
    static let library = Logger(subsystem: "com.juntone.app", category: "library")
}
