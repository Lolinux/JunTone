import Foundation

struct LyricsLocation: Codable, Equatable, Sendable {
    var name: String
    var bookmark: Data
}

struct SavedOnlineLyrics: Codable, Equatable, Sendable {
    let fileID: UUID
    var active = true
}

struct LyricsSettings: Codable, Equatable, Sendable {
    var version = 1
    var folder: LyricsLocation?
    var associations: [String: LyricsLocation] = [:]
    // An edited copy temporarily takes precedence over the original manual choice.
    var edits: [String: LyricsLocation]?
    var exportedFiles: [String: Set<String>]?
    var onlineFiles: [String: SavedOnlineLyrics]?
}

protocol LyricsSettingsStoring: Sendable {
    func load() throws -> LyricsSettings
    func save(_ settings: LyricsSettings) throws
}

struct LyricsSettingsStore: LyricsSettingsStoring {
    var url = URL.applicationSupportDirectory.appending(path: "JunTone/Lyrics.json")
    func load() throws -> LyricsSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return LyricsSettings() }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 16_777_217) ?? Data()
            guard data.count <= 16_777_216 else { throw LyricsError.settings }
            let settings = try JSONDecoder().decode(LyricsSettings.self, from: data)
            guard settings.version == 1 else { throw LyricsError.settings }
            return settings
        } catch { throw LyricsError.settings }
    }
    func save(_ settings: LyricsSettings) throws {
        let data = try JSONEncoder().encode(settings)
        guard data.count <= 16_777_216 else { throw LyricsError.settings }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

struct LyricsRequest: Equatable, Sendable {
    let track: LibraryTrack
    let title: String
    let artist: String?
    let musicBookmark: Data?
}

struct LyricsCandidate: Equatable, Sendable, Identifiable {
    var id: String { relativePath }
    let relativePath: String
}

struct LyricsLoadResult: Equatable, Sendable {
    var document: LyricsDocument?
    var candidates: [LyricsCandidate] = []
    var source: String?
    var folderName: String?
    var hasManual = false
    var hasEdit = false
    var hasOnline = false
    var hasSavedOnline = false
    var error: String?
}

enum LyricsAction: Sendable {
    case saveEdit(String, LyricExport, URL), restoreOriginal(String)
    case saveOnline(String, Data), exportOnline(String, URL)
    case folder(URL?), associate(String, URL), clearAssociation(String), candidate(String, String), refresh
}

protocol LyricsServing: Sendable {
    func load(_ request: LyricsRequest?) async throws -> LyricsLoadResult
    func perform(_ action: LyricsAction) async throws
}
