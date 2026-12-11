import XCTest
@testable import JunTone

final class EmbeddedLyricsTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func audio(_ tags: [String: String], in root: URL) throws {
        try MetadataTestFixtures.writeFLAC(to: root.appending(path: "song.flac"), tags: tags)
    }
    private func request(_ root: URL, access: MultiFolderAccess) throws -> LyricsRequest {
        LyricsRequest(track: LibraryTrack(relativePath: "song.flac", sourceID: "test"), title: "song", artist: nil, musicBookmark: try access.createBookmark(for: root))
    }
    private func read(_ root: URL, access: MultiFolderAccess) async throws -> LyricsDocument? {
        let r = try request(root, access: access)
        let file = try await PlaybackFileAccess(access: access).open(r.track, bookmark: r.musicBookmark!)
        return try await NativeEmbeddedLyricsReader().read(file)
    }
    func testAllFourSourcesShortCircuitInConfirmedOrder() async throws {
        let root = try directory(), folder = try directory(), manual = try directory().appending(path: "chosen.lrc")
        let access = MultiFolderAccess()
        try audio(["LYRICS": "[00:01]embedded"], in: root)
        try Data("[00:01]sidecar".utf8).write(to: root.appending(path: "song.lrc"))
        try Data("[00:01]folder".utf8).write(to: folder.appending(path: "song.lrc"))
        try Data("[00:01]manual".utf8).write(to: manual)
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access)
        let r = try request(root, access: access)
        try await service.perform(.folder(folder))
        try await service.perform(.associate(r.track.id, manual))
        var result = try await service.load(r)
        XCTAssertEqual(result.source, "手动关联"); XCTAssertEqual(result.document?.lines.first?.text, "manual")
        try await service.perform(.clearAssociation(r.track.id))
        result = try await service.load(r)
        XCTAssertEqual(result.source, "同目录歌词"); XCTAssertEqual(result.document?.lines.first?.text, "sidecar")
        try FileManager.default.removeItem(at: root.appending(path: "song.lrc"))
        result = try await service.load(r)
        XCTAssertEqual(result.source, "歌词文件夹"); XCTAssertEqual(result.document?.lines.first?.text, "folder")
        try await service.perform(.folder(nil))
        result = try await service.load(r)
        XCTAssertEqual(result.source, "内嵌歌词"); XCTAssertEqual(result.document?.lines.first?.text, "embedded")
        XCTAssertNil(result.error)
        XCTAssertEqual(access.starts, access.stops)
    }
    func testAmbiguousDirectoryDoesNotBypassUserChoiceWithEmbedded() async throws {
        let root = try directory(), folder = try directory(), access = MultiFolderAccess(), spy = EmbeddedSpy()
        try audio(["LYRICS": "[00:00]embedded"], in: root)
        for name in ["A", "B"] {
            let d = folder.appending(path: name)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("[00:00]candidate".utf8).write(to: d.appending(path: "song.lrc"))
        }
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access, embedded: spy)
        try await service.perform(.folder(folder))
        let result = try await service.load(request(root, access: access))
        XCTAssertEqual(result.candidates.count, 2); XCTAssertNil(result.document)
        let calls = await spy.calls; XCTAssertEqual(calls, 0)
    }
    func testMissingManualDoesNotFallBackToEmbedded() async throws {
        let root = try directory(), access = MultiFolderAccess(), spy = EmbeddedSpy()
        try audio(["LYRICS": "[00:00]embedded"], in: root)
        let manual = root.appending(path: "chosen.lrc")
        try Data("[00:00]manual".utf8).write(to: manual)
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access, embedded: spy)
        let r = try request(root, access: access)
        try await service.perform(.associate(r.track.id, manual))
        try FileManager.default.removeItem(at: manual)
        let result = try await service.load(r)
        XCTAssertTrue(result.hasManual); XCTAssertNil(result.document); XCTAssertNotNil(result.error)
        let calls = await spy.calls; XCTAssertEqual(calls, 0)
    }
    func testNativePlainLyricsAreShownWithoutTimeline() async throws {
        let root = try directory(), access = MultiFolderAccess()
        try audio(["LYRICIST": "A writer", "LYRICS": "原创测试第一行\n原创测试第二行"], in: root)
        let document = try await read(root, access: access)
        XCTAssertEqual(document?.lines.map(\.text), ["原创测试第一行", "原创测试第二行"])
        XCTAssertEqual(document?.isTimed, false)
        XCTAssertEqual(access.starts, access.stops)
    }
    func testNativeTimedFieldPreferredOverPlainAndEmptyTags() async throws {
        let root = try directory(), access = MultiFolderAccess()
        try audio(["LYRICS": "plain", "SYNCEDLYRICS": "[00:01.50]timed", "UNSYNCEDLYRICS": "   "], in: root)
        let document = try await read(root, access: access)
        XCTAssertEqual(document?.isTimed, true)
        XCTAssertEqual(document?.lines.first?.time, 1.5)
        XCTAssertEqual(document?.lines.first?.text, "timed")
    }
    func testNativeLyricistIsNotLyricsAndCancellationPropagates() async throws {
        let root = try directory(), access = MultiFolderAccess()
        try audio(["LYRICIST": "Only a writer", "TITLE": "fixture"], in: root)
        let document = try await read(root, access: access)
        XCTAssertNil(document)
        let r = try request(root, access: access)
        let file = try await PlaybackFileAccess(access: access).open(r.track, bookmark: r.musicBookmark!)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NativeEmbeddedLyricsReader().read(file)
        }
        do { _ = try await task.value; XCTFail("Cancelled read succeeded") } catch is CancellationError {}
    }
    func testOversizeEmbeddedLyricsRejectedAndScopeReleased() async throws {
        let root = try directory(), access = MultiFolderAccess()
        try audio(["LYRICS": String(repeating: "x", count: LyricsDocument.maximumBytes + 1)], in: root)
        do { _ = try await read(root, access: access); XCTFail("Oversize text accepted") } catch {}
        XCTAssertEqual(access.starts, access.stops)
    }
    func testCancelledServiceRejectsLateEmbeddedResultAndReleasesLease() async throws {
        let root = try directory(), access = MultiFolderAccess(), reader = SuspendedEmbeddedReader()
        try audio(["LYRICS": "[00:00]fixture"], in: root)
        let service = LocalLyricsService(store: LyricsSettingsStore(url: try directory().appending(path: "settings")), access: access, embedded: reader)
        let r = try request(root, access: access)
        let task = Task { try await service.load(r) }
        await reader.waitForRead()
        XCTAssertEqual(access.starts - access.stops, 1, "Audio scope must survive the asynchronous read")
        task.cancel()
        try await reader.finish()
        do { _ = try await task.value; XCTFail("Late cancelled lyrics were published") } catch is CancellationError {}
        XCTAssertEqual(access.starts, access.stops)
    }
}

private actor EmbeddedSpy: EmbeddedLyricsReading {
    private(set) var calls = 0
    func read(_ file: ScopedAudioFile) async throws -> LyricsDocument? {
        calls += 1
        return try .parse(Data("[00:00]embedded".utf8))
    }
}

private actor SuspendedEmbeddedReader: EmbeddedLyricsReading {
    private var pending: CheckedContinuation<LyricsDocument?, Never>?
    private var started: CheckedContinuation<Void, Never>?
    func read(_ file: ScopedAudioFile) async throws -> LyricsDocument? {
        await withCheckedContinuation { pending = $0; started?.resume(); started = nil }
    }
    func waitForRead() async {
        if pending != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish() throws {
        let document = try LyricsDocument.parse(Data("[00:00]late".utf8))
        pending?.resume(returning: document); pending = nil
    }
}

extension EmbeddedLyricsTests {
    func testRestoreEmbeddedEvenWhenExportedCopyWouldMatchByFilename() async throws {
        let root = try directory(), central = try directory(), access = MultiFolderAccess()
        try audio(["LYRICS": "[00:01]original"], in: root)
        let audioURL = root.appending(path: "song.flac")
        let bytes = try Data(contentsOf: audioURL)
        let store = LyricsSettingsStore(url: root.appending(path: "settings"))
        let service = LocalLyricsService(store: store, access: access)
        let r = try request(root, access: access)
        try await service.perform(.folder(central))
        let export = LyricExport(rows: [EditableLyric(id: 0, milliseconds: 1000, text: "edited")], shift: 200)
        for folder in [central, root] {
            try await service.perform(.saveEdit(r.track.id, export, folder.appending(path: "song.lrc")))
        }
        let restarted = LocalLyricsService(store: store, access: access)
        let loaded = try await restarted.load(r)
        XCTAssertEqual(loaded.document?.lines.first?.time, 1.2)
        try await restarted.perform(.restoreOriginal(r.track.id))
        let restored = try await LocalLyricsService(store: store, access: access).load(r)
        XCTAssertEqual(restored.source, "内嵌歌词")
        XCTAssertEqual(restored.document?.lines.first?.text, "original")
        XCTAssertEqual(try Data(contentsOf: audioURL), bytes)
        for folder in [central, root] {
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "song.lrc")), try export.encoded())
        }
    }
}
