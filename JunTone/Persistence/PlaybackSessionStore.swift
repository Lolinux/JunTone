import Foundation

actor PlaybackSessionStore: PlaybackSessionStoring {
    private let url: URL
    init(url: URL = URL.applicationSupportDirectory.appending(path: "JunTone/PlaybackSession.json")) { self.url = url }

    func load() throws -> PlaybackSession? {
        guard let data = try read() else { return nil }
        let session = try JSONDecoder().decode(PlaybackSession.self, from: data)
        try session.validate()
        return session
    }

    func save(_ session: PlaybackSession) throws {
        try Task.checkCancellation()
        try session.validate()
        // An older app must not overwrite a newer app's state, even after a
        // fresh user playback command. Invalid JSON can be replaced only after
        // the controller has observed a new user/session intent.
        struct Header: Decodable { let version: Int }
        if let data = try read(), let header = try? JSONDecoder().decode(Header.self, from: data), header.version != 1 {
            throw PlaybackSessionError.unsupported
        }
        let data = try JSONEncoder().encode(session)
        guard data.count <= PlaybackSession.maximumBytes else { throw PlaybackSessionError.invalid }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }

    private func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: PlaybackSession.maximumBytes + 1) ?? Data()
        guard data.count <= PlaybackSession.maximumBytes else { throw PlaybackSessionError.invalid }
        return data
    }
}
