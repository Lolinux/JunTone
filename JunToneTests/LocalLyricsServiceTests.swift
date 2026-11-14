import XCTest
@testable import JunTone

final class LocalLyricsServiceTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func request(_ access: MultiFolderAccess, root: URL, path: String = "song.flac", source: String = "primary", artist: String? = nil) throws -> LyricsRequest {
        LyricsRequest(track: LibraryTrack(relativePath: path, sourceID: source), title: "song", artist: artist, musicBookmark: try access.createBookmark(for: root))
    }
    func testPrecedenceManualSidecarFolderAndRestartPersistence() async throws {
        let root = try directory(), central = try directory(), manual = try directory().appending(path: "chosen.lrc")
        let store = LyricsSettingsStore(url: try directory().appending(path: "Lyrics.json"))
        let access = MultiFolderAccess()
        let service = LocalLyricsService(store: store, access: access)
        let r = try request(access, root: root)
        try write("[00:01]central", to: central.appending(path: "song.lrc"))
        try write("[00:01]sidecar", to: root.appending(path: "song.LRC"))
        try write("[00:01]manual", to: manual)
        try await service.perform(.folder(central))
        var result = try await service.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "sidecar")
        try await service.perform(.associate(r.track.id, manual))
        let restarted = LocalLyricsService(store: store, access: access)
        result = try await restarted.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "manual")
        XCTAssertTrue(result.hasManual)
        XCTAssertEqual(result.folderName, central.lastPathComponent)
        try await restarted.perform(.clearAssociation(r.track.id))
        try FileManager.default.removeItem(at: root.appending(path: "song.LRC"))
        result = try await restarted.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "central")
        XCTAssertEqual(access.starts, access.stops)
    }
    func testAmbiguousDirectoryOffersCandidatesAndSelectionPersists() async throws {
        let root = try directory(), central = try directory(), access = MultiFolderAccess()
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        for artist in ["A", "B"] { try write("[00:01]\(artist)", to: central.appending(path: "\(artist)/song.lrc")) }
        let r = try request(access, root: root)
        try await service.perform(.folder(central))
        var result = try await service.load(r)
        XCTAssertNil(result.document)
        XCTAssertEqual(result.candidates.map(\.relativePath), ["A/song.lrc", "B/song.lrc"])
        try await service.perform(.candidate(r.track.id, "B/song.lrc"))
        result = try await service.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "B")
        XCTAssertTrue(result.hasManual)
    }
    func testArtistMatchPreferredAndCrossSourceAssociationsDoNotCollide() async throws {
        let root = try directory(), central = try directory(), access = MultiFolderAccess()
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        try write("[00:01]wrong", to: central.appending(path: "song.lrc"))
        try write("[00:01]right", to: central.appending(path: "Artist - song.lrc"))
        let r = try request(access, root: root, artist: "Artist")
        try await service.perform(.folder(central))
        var result = try await service.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "right")
        try await service.perform(.associate(r.track.id, central.appending(path: "song.lrc")))
        let other = try request(access, root: root, source: "other", artist: "Artist")
        result = try await service.load(other)
        XCTAssertFalse(result.hasManual)
        XCTAssertEqual(result.document?.lines.first?.text, "right")
    }
    func testMissingManualDoesNotSilentlyUseAnotherSource() async throws {
        let root = try directory(), access = MultiFolderAccess(), file = try directory().appending(path: "file.lrc")
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        let r = try request(access, root: root)
        try write("[00:01]manual", to: file)
        try write("[00:01]auto", to: root.appending(path: "song.lrc"))
        try await service.perform(.associate(r.track.id, file))
        try FileManager.default.removeItem(at: file)
        let result = try await service.load(r)
        XCTAssertTrue(result.hasManual); XCTAssertNotNil(result.error); XCTAssertNil(result.document)
        XCTAssertEqual(access.starts, access.stops)
    }
    func testTraversalSymlinkAndOversizeRejectedWithScopesReleased() async throws {
        let root = try directory(), outside = try directory(), access = MultiFolderAccess()
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        try write("[00:01]outside", to: outside.appending(path: "escape.lrc"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "song.lrc"), withDestinationURL: outside.appending(path: "escape.lrc"))
        var result = try await service.load(request(access, root: root))
        XCTAssertNotNil(result.error); XCTAssertNil(result.document)
        result = try await service.load(request(access, root: root, path: "../song.flac"))
        XCTAssertNotNil(result.error)
        let large = root.appending(path: "large.lrc")
        try Data(repeating: 65, count: LyricsDocument.maximumBytes + 1).write(to: large)
        do { try await service.perform(.associate("id", large)); XCTFail("Oversize accepted") } catch {}
        XCTAssertEqual(access.starts, access.stops)
    }
    func testFolderIndexRefreshAndRemovalPreserveManual() async throws {
        let root = try directory(), central = try directory(), access = MultiFolderAccess()
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        let r = try request(access, root: root)
        try await service.perform(.folder(central))
        var result = try await service.load(r)
        XCTAssertNil(result.document)
        try write("[00:01]added", to: central.appending(path: "song.lrc"))
        result = try await service.load(r)
        XCTAssertNil(result.document, "Cached name index is refreshed explicitly")
        try await service.perform(.refresh)
        result = try await service.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "added")
        try await service.perform(.candidate(r.track.id, "song.lrc"))
        try await service.perform(.folder(nil))
        result = try await service.load(r)
        XCTAssertNil(result.folderName)
        XCTAssertEqual(result.document?.lines.first?.text, "added")
    }
    func testOfflineFolderAndRevokedAuthorizationRecoverAfterReselect() async throws {
        let root = try directory(), central = try directory(), access = MultiFolderAccess()
        let store = LyricsSettingsStore(url: try directory().appending(path: "settings"))
        let service = LocalLyricsService(store: store, access: access)
        let r = try request(access, root: root)
        try write("[00:01]recover", to: central.appending(path: "song.lrc"))
        try await service.perform(.folder(central))
        access.invalidate(try XCTUnwrap(store.load().folder?.bookmark))
        var result = try await service.load(r)
        XCTAssertNotNil(result.error); XCTAssertNotNil(result.folderName)
        try await service.perform(.folder(central))
        result = try await service.load(r)
        XCTAssertEqual(result.document?.lines.first?.text, "recover")
        let moved = central.appendingPathExtension("offline")
        try FileManager.default.moveItem(at: central, to: moved)
        defer { try? FileManager.default.moveItem(at: moved, to: central) }
        result = try await service.load(r)
        XCTAssertNotNil(result.error); XCTAssertNil(result.document)
    }
    func testCorruptSettingsNotOverwrittenAndFailedSaveLeavesStateUnchanged() async throws {
        let url = try directory().appending(path: "settings"), access = MultiFolderAccess(), root = try directory()
        let bytes = Data("bad json".utf8); try bytes.write(to: url)
        let store = LyricsSettingsStore(url: url), service = LocalLyricsService(store: store, access: access)
        do { try await service.perform(.folder(root)); XCTFail("Corrupt settings overwritten") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let failing = LocalLyricsService(store: FailingLyricsStore(), access: access)
        do { try await failing.perform(.folder(root)); XCTFail("Save failure ignored") } catch {}
        let result = try await failing.load(nil)
        XCTAssertNil(result.folderName)
    }
    func testCancelledIndexDoesNotPublishPartialResults() async throws {
        let root = try directory()
        try write("[00:01]sample", to: root.appending(path: "song.lrc"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LyricsFileIndex.build(at: root)
        }
        do { _ = try await task.value; XCTFail("Cancelled scan succeeded") } catch is CancellationError {}
    }
}

private struct FailingLyricsStore: LyricsSettingsStoring {
    func load() throws -> LyricsSettings { LyricsSettings() }
    func save(_ settings: LyricsSettings) throws { throw CocoaError(.fileWriteOutOfSpace) }
}
