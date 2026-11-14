import OSLog

enum AppLog {
    static let lifecycle = Logger(subsystem: "com.juntone.app", category: "lifecycle")
    static let library = Logger(subsystem: "com.juntone.app", category: "library")
    static let audio = Logger(subsystem: "com.juntone.app", category: "audio")
    static let metadata = Logger(subsystem: "com.juntone.app", category: "metadata")
    static let persistence = Logger(subsystem: "com.juntone.app", category: "persistence")
    static let lyrics = Logger(subsystem: "com.juntone.app", category: "lyrics")
}
