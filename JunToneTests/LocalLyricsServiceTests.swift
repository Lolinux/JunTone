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

    func testOnlineCopySurvivesRestartAndRestoresPriorEditWithoutRemovingExport() async throws {
        let root = try directory(), access = MultiFolderAccess()
        let store = LyricsSettingsStore(url: root.appending(path: "settings.json"))
        let managed = root.appending(path: "online")
        let local = root.appending(path: "song.lrc")
        try write("原版", to: local)
        let song = try request(access, root: root)
        let service = LocalLyricsService(store: store, access: access, onlineDirectory: managed)
        try await service.perform(.saveEdit(song.track.id, edited("先前编辑"), root.appending(path: "edited.lrc")))
        let downloaded = Data("[00:01.00]下载的歌词".utf8)
        try await service.perform(.saveOnline(song.track.id, downloaded))

        let reopened = LocalLyricsService(store: store, access: access, onlineDirectory: managed)
        var result = try await reopened.load(song)
        XCTAssertTrue(result.hasOnline)
        XCTAssertEqual(result.document?.lines.first?.text, "下载的歌词")
        try await reopened.perform(.restoreOriginal(song.track.id))
        result = try await LocalLyricsService(store: store, access: access, onlineDirectory: managed).load(song)
        XCTAssertFalse(result.hasOnline)
        XCTAssertTrue(result.hasSavedOnline)
        XCTAssertTrue(result.hasEdit)
        XCTAssertEqual(result.document?.lines.first?.text, "先前编辑")

        let export = root.appending(path: "download.lrc")
        try await reopened.perform(.exportOnline(song.track.id, export))
        XCTAssertEqual(try Data(contentsOf: export), downloaded)
        do { try await reopened.perform(.exportOnline(song.track.id, local)); XCTFail("Overwrote original lyrics") }
        catch LyricEditError.existing {}
        XCTAssertEqual(try Data(contentsOf: local), Data("原版".utf8))
        XCTAssertEqual(access.starts, access.stops)
    }

    func testFailedOnlineAssociationCleansUpTheNewCopy() async throws {
        let root = try directory()
        let service = LocalLyricsService(store: FailingLyricsStore(), onlineDirectory: root)
        do {
            try await service.perform(.saveOnline("track", Data("[00:03.00]测试歌词".utf8)))
            XCTFail("The settings write should fail")
        } catch CocoaError.fileWriteOutOfSpace {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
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

extension LocalLyricsServiceTests {
    private func edited(_ text: String = "new") -> LyricExport {
        LyricExport(rows: [EditableLyric(id: 0, milliseconds: 1200, text: text)], shift: 100)
    }

    func testEditingAgainThenRestoringReturnsToManualAndPreservesEveryFile() async throws {
        let root = try directory(), access = MultiFolderAccess()
        let store = LyricsSettingsStore(url: root.appending(path: "settings"))
        let service = LocalLyricsService(store: store, access: access)
        let r = try request(access, root: root)
        let original = root.appending(path: "original.lrc")
        try write("manual", to: original)
        try await service.perform(.associate(r.track.id, original))
        let first = root.appending(path: "1.lrc"), second = root.appending(path: "2.lrc")
        try await service.perform(.saveEdit(r.track.id, edited(), first))
        try await service.perform(.saveEdit(r.track.id, edited("second"), second))
        let reopened = LocalLyricsService(store: store, access: access)
        var result = try await reopened.load(r)
        XCTAssertTrue(result.hasEdit)
        XCTAssertEqual(result.document?.lines.first?.text, "second")
        XCTAssertEqual(result.document?.lines.first?.time, 1.3)
        try await reopened.perform(.restoreOriginal(r.track.id))
        result = try await LocalLyricsService(store: store, access: access).load(r)
        XCTAssertFalse(result.hasEdit)
        XCTAssertTrue(result.hasManual)
        XCTAssertEqual(result.document?.lines.first?.text, "manual")
        XCTAssertEqual(try Data(contentsOf: original), Data("manual".utf8))
        XCTAssertEqual(try Data(contentsOf: first), try edited().encoded())
        XCTAssertEqual(try Data(contentsOf: second), try edited("second").encoded())
        XCTAssertEqual(access.starts, access.stops)
    }

    func testOnlyNewLRCFilesCanBeCreatedAndFailedAssociationKeepsOriginal() async throws {
        let root = try directory(), access = MultiFolderAccess()
        let service = LocalLyricsService(store: FailingLyricsStore(), access: access)
        let original = root.appending(path: "song.lrc")
        try write("original", to: original)
        let link = root.appending(path: "link.lrc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        for target in [original, link, root.appending(path: "audio.flac")] {
            do { try await service.perform(.saveEdit("id", edited(), target)); XCTFail("Unexpected write") } catch {}
        }
        XCTAssertEqual(try Data(contentsOf: original), Data("original".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "audio.flac").path))
        let copy = root.appending(path: "new.lrc")
        do { try await service.perform(.saveEdit("id", edited(), copy)); XCTFail("Failure ignored") }
        catch LyricEditError.association {}
        XCTAssertEqual(try Data(contentsOf: copy), try edited().encoded())
        XCTAssertEqual(access.starts, access.stops)
    }

    func testMissingEditStillAllowsRestoreAndOldSettingsDecode() async throws {
        let root = try directory(), access = MultiFolderAccess()
        let store = LyricsSettingsStore(url: root.appending(path: "settings"))
        try write(#"{"version":1,"associations":{}}"#, to: store.url)
        let r = try request(access, root: root)
        try write("sidecar", to: root.appending(path: "song.lrc"))
        let service = LocalLyricsService(store: store, access: access)
        let copy = root.appending(path: "new.lrc")
        try await service.perform(.saveEdit(r.track.id, edited(), copy))
        try FileManager.default.removeItem(at: copy)
        let missing = try await service.load(r)
        XCTAssertTrue(missing.hasEdit)
        XCTAssertNotNil(missing.error)
        try await service.perform(.restoreOriginal(r.track.id))
        let restored = try await service.load(r)
        XCTAssertEqual(restored.document?.lines.first?.text, "sidecar")
    }
}
