import XCTest
@testable import JunTone

final class PlaybackSessionStoreTests: XCTestCase {
    private func file() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appending(path: "session.json")
    }
    func testAtomicFileReopensReferencesAndCurrentPositionOnly() async throws {
        let url = try file(), value = sessionFixture()
        let store = PlaybackSessionStore(url: url)
        let missing = try await store.load(); XCTAssertNil(missing)
        try await store.save(value)
        let restored = try await PlaybackSessionStore(url: url).load()
        XCTAssertEqual(restored, value)
        let data = try Data(contentsOf: url), text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("bookmark")); XCTAssertFalse(text.contains("artwork"))
        XCTAssertFalse(text.contains("file://")); XCTAssertFalse(text.contains("/Users/"))
        let empty = PlaybackSession(tracks: [], currentID: nil, position: 0, duration: 0)
        try await store.save(empty)
        let cleared = try await store.load(); XCTAssertEqual(cleared, empty)
    }
    func testFutureVersionIsPreservedEvenWhenAWriteIsAttempted() async throws {
        let url = try file()
        let data = Data("{\"version\":999,\"tracks\":[]}".utf8)
        try data.write(to: url)
        let store = PlaybackSessionStore(url: url)
        do { _ = try await store.load(); XCTFail("Unsupported version") } catch {}
        do { try await store.save(sessionFixture()); XCTFail("Must preserve newer state") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
    func testInvalidPathsDuplicateIDsAndInvalidPositionsAreRejected() throws {
        var values = [PlaybackSession]()
        for path in ["../a.flac","/a.flac","a//b.flac","./a.flac",""] {
            var value = sessionFixture(); value.tracks[0] = LibraryTrack(relativePath: path, sourceID: "source"); values.append(value)
        }
        var duplicate = sessionFixture(); duplicate.tracks.append(duplicate.tracks[0]); values.append(duplicate)
        var unknown = sessionFixture(); unknown.currentID = "missing"; values.append(unknown)
        var unscoped = sessionFixture(); unscoped.tracks[0].sourceID = nil; values.append(unscoped)
        var negative = sessionFixture(); negative.position = -1; values.append(negative)
        var infinite = sessionFixture(); infinite.duration = .infinity; values.append(infinite)
        for value in values { XCTAssertThrowsError(try value.validate()) }
    }
    func testCorruptAndOversizedFilesFailBoundedReads() async throws {
        let url = try file(), store = PlaybackSessionStore(url: url)
        try Data("not json".utf8).write(to: url)
        do { _ = try await store.load(); XCTFail("Invalid JSON") } catch {}
        try Data(repeating: 65, count: PlaybackSession.maximumBytes + 1).write(to: url)
        do { _ = try await store.load(); XCTFail("Bounded input") } catch {}
    }
}

@MainActor
final class PlaybackSessionModelTests: XCTestCase {
    private func settle(_ model: PlaybackModel) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isLoading || model.isCommandRunning)
    }
    func testRestorationDoesNotOpenFilesOrPlayAndResumeSeeksBeforePlay() async throws {
        let engine = ModelTestEngine(), files = SessionFileSpy()
        let model = PlaybackModel(engine: engine, files: files)
        XCTAssertTrue(model.restoreSession(sessionFixture(), in: sessionLibrary()))
        XCTAssertEqual(model.queue.tracks, sessionTracks())
        XCTAssertEqual(model.selectedTrack, sessionTracks()[1])
        XCTAssertEqual(model.snapshot.state, .paused); XCTAssertEqual(model.snapshot.position, 37)
        let opens = await files.opens, plays = await engine.plays
        XCTAssertEqual(opens, 0); XCTAssertEqual(plays, 0)
        model.seek(to: 51)
        XCTAssertEqual(model.snapshot.position, 51)
        let unopened = await files.opens; XCTAssertEqual(unopened, 0)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing); XCTAssertEqual(model.snapshot.position, 51)
        let resumed = await engine.plays; XCTAssertEqual(resumed, 1)
        model.reset(); try await settle(model)
    }
    func testLyricMarkAfterRestoreDoesNotOpenAudioAndPreviewUsesTargetTime() async throws {
        let engine = ModelTestEngine(), files = SessionFileSpy()
        let model = PlaybackModel(engine: engine, files: files)
        XCTAssertTrue(model.restoreSession(sessionFixture(), in: sessionLibrary()))
        let id = try XCTUnwrap(model.selectedTrack?.id)
        model.seek(to: 39.725)
        let position = await model.lyricPosition(for: id)
        XCTAssertEqual(position, 39.725)
        let opens = await files.opens
        XCTAssertEqual(opens, 0)
        model.previewLyric(at: 12.125, for: id)
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(model.snapshot.position, 12.125)
        XCTAssertEqual(model.selectedTrack?.id, id)
        model.reset()
        try await settle(model)
    }
    func testOfflineRestorationRetainsReferencesAndReauthorizationEnablesResume() async throws {
        let files = SessionFileSpy(), engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: files)
        var library = sessionLibrary(); library.folders[0].state = .offline
        XCTAssertTrue(model.restoreSession(sessionFixture(), in: library))
        model.reconcileSources([:]); model.togglePlayback()
        XCTAssertEqual(model.queue.tracks.count, 3); XCTAssertEqual(model.snapshot.position, 37)
        XCTAssertNotNil(model.errorMessage)
        let opens = await files.opens; XCTAssertEqual(opens, 0)
        model.reconcileSources(["source": Data([9])])
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.position, 37)
        let bookmark = await files.lastBookmark; XCTAssertEqual(bookmark, Data([9]))
        model.reset(); try await settle(model)
    }
    func testMissingExcludedCurrentDoesNotChooseAnotherOrAutoPlay() async throws {
        let engine = ModelTestEngine(), model = PlaybackModel(engine: engine, files: SessionFileSpy())
        var library = sessionLibrary(); library.excludedIDs = [sessionTracks()[1].id]
        library.tracks.removeLast()
        XCTAssertTrue(model.restoreSession(sessionFixture(), in: library))
        XCTAssertEqual(model.queue.tracks, [sessionTracks()[0]])
        XCTAssertNil(model.selectedTrack); XCTAssertEqual(model.snapshot.state, .idle)
        let plays = await engine.plays; XCTAssertEqual(plays, 0)
    }
    func testRemovingRestoredCurrentAndEmptyingQueueCannotResurrectIt() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        let ids = model.queue.tracks.map(\.id)
        XCTAssertTrue(model.removeFromQueue([ids[1]], expectedIDs: ids, queueID: model.queueID))
        try await settle(model)
        XCTAssertNil(model.sessionCheckpoint.currentID); XCTAssertEqual(model.sessionCheckpoint.position, 0)
        model.reset(); try await settle(model)
        XCTAssertTrue(model.sessionCheckpoint.tracks.isEmpty)
    }
    func testReorderingRestoredQueueKeepsCurrentAndSavedProgress() {
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        let ids = model.queue.tracks.map(\.id)
        XCTAssertTrue(model.moveQueue(fromOffsets: [1], toOffset: 3, expectedIDs: ids, queueID: model.queueID))
        XCTAssertEqual(model.queue.tracks.map(\.id), [ids[0],ids[2],ids[1]])
        XCTAssertEqual(model.sessionCheckpoint.currentID, ids[1]); XCTAssertEqual(model.snapshot.position, 37)
    }
    func testFailedPreparationCanRetryAtSameSavedPosition() async throws {
        let files = SessionFileSpy(), model = PlaybackModel(engine: ModelTestEngine(), files: files)
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        await files.setFailure(true)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .failed); XCTAssertEqual(model.snapshot.position, 37)
        await files.setFailure(false)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing); XCTAssertEqual(model.snapshot.position, 37)
        model.reset(); try await settle(model)
    }
    func testSourceRemovalPrunesRestoredReferencesWithoutLoadingAudio() {
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        model.reconcileRestoredQueue(in: MusicLibrarySnapshot())
        XCTAssertTrue(model.queue.tracks.isEmpty); XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.position, 0)
    }
    func testNaturalCompletionBeforeOfflineRestoredItemKeepsActualCurrentTrack() async throws {
        let offline = LibraryTrack(relativePath: "offline.flac", sourceID: "offline")
        var library = sessionLibrary()
        library.tracks.append(offline)
        library.folders.append(MusicFolder(id: "offline", name: "Offline", bookmark: Data([2]), revision: "two",
                                          location: "/offline", state: .offline, trackCount: 1))
        let tracks = [sessionTracks()[0], offline, sessionTracks()[1]]
        let saved = PlaybackSession(tracks: tracks, currentID: tracks[0].id, position: 0, duration: 120)
        let engine = ModelTestEngine(), model = PlaybackModel(engine: engine, files: SessionFileSpy())
        XCTAssertTrue(model.restoreSession(saved, in: library))
        model.togglePlayback(); try await settle(model)
        await engine.complete()
        let end = ContinuousClock.now + .seconds(2)
        while model.snapshot.state != .ended && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.snapshot.state, .ended)
        XCTAssertEqual(model.selectedTrack, tracks[0], "No audio was loaded for the offline item")
        XCTAssertEqual(model.sessionCheckpoint.currentID, tracks[0].id)
        XCTAssertEqual(model.queue.tracks, tracks)
        XCTAssertEqual(model.errorMessage, PlaybackError.sourceUnavailable.localizedDescription)
        let plays = await engine.plays; XCTAssertEqual(plays, 1)
        model.reset(); try await settle(model)
    }
    func testStopDuringRestoredAudioLoadingStopsEngineAndPreventsLatePlayback() async throws {
        let engine = ModelTestEngine(delayLoad: true), model = PlaybackModel(engine: engine, files: SessionFileSpy())
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        model.togglePlayback(); await engine.waitForLoad()
        XCTAssertTrue(model.isLoading)
        model.stop(); try await settle(model)
        let stops = await engine.stops
        XCTAssertEqual(stops, 1, "A load in flight must issue an engine stop")
        await engine.finishLoad()
        try await Task.sleep(for: .milliseconds(50))
        let plays = await engine.plays
        XCTAssertEqual(plays, 0); XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertEqual(model.snapshot.position, 0)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing); XCTAssertEqual(model.snapshot.position, 0)
        model.reset(); try await settle(model)
    }
    func testStopBeforeFirstResumeKeepsDeferredAudioAndCanPlayFromStart() async throws {
        let files = SessionFileSpy(), model = PlaybackModel(engine: ModelTestEngine(), files: files)
        _ = model.restoreSession(sessionFixture(), in: sessionLibrary())
        model.stop()
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertEqual(model.snapshot.position, 0); XCTAssertEqual(model.snapshot.duration, 120)
        let opens = await files.opens; XCTAssertEqual(opens, 0)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing); XCTAssertEqual(model.snapshot.position, 0)
        model.reset(); try await settle(model)
    }
}

@MainActor
final class PlaybackSessionControllerTests: XCTestCase {
    private func wait(_ condition: @MainActor () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(3)
        while !(await condition()), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(2)) }
        let result = await condition(); XCTAssertTrue(result)
    }
    func testFlushRestoresPausedAndStoresLatestDeferredSeek() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy()), store = SessionMemoryStore(sessionFixture())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }
        try await wait { controller.isReady }
        model.seek(to: 66)
        await controller.flush()
        let saved = await store.value
        XCTAssertEqual(saved?.position, 66); XCTAssertEqual(saved?.currentID, sessionTracks()[1].id)
        XCTAssertNil(controller.notice)
    }
    func testDelayedRestoreCannotOverwriteAUserStartedQueue() async throws {
        let store = SessionMemoryStore(sessionFixture(), delayed: true)
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }
        try await wait { await store.waiting }
        model.play(sessionTracks()[2], in: [sessionTracks()[2]], bookmarks: ["source": Data([1])])
        await store.release()
        try await wait { controller.isReady && !model.isLoading }
        XCTAssertEqual(model.queue.tracks, [sessionTracks()[2]])
        await controller.flush()
        let saved = await store.value; XCTAssertEqual(saved?.tracks, [sessionTracks()[2]])
    }
    func testCorruptReadIsNotOverwrittenByAnUntouchedQuit() async throws {
        let store = SessionMemoryStore(sessionFixture()); await store.failReads()
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        XCTAssertNotNil(controller.notice)
        await controller.flush()
        let count = await store.writes; XCTAssertEqual(count, 0)
    }
    func testSaveFailureIsVisibleAndDoesNotBreakPlayback() async throws {
        let store = SessionMemoryStore(nil); await store.failWrites()
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        model.play(sessionTracks()[0], in: sessionTracks(), bookmarks: ["source": Data([1])])
        try await wait { !model.isLoading && model.snapshot.state == .playing }
        try await wait { controller.notice != nil }
        XCTAssertEqual(model.queue.tracks.count, 3)
        await controller.flush()
    }
    func testQueueRemovalAndPausedSeekAreCheckpointedWithoutQuit() async throws {
        let store = SessionMemoryStore(sessionFixture())
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        model.seek(to: 77)
        try await wait { await store.value?.position == 77 }
        let ids = model.queue.tracks.map(\.id)
        _ = model.removeFromQueue([ids[0]], expectedIDs: ids, queueID: model.queueID)
        try await wait { await store.value?.tracks.count == 2 }
        await controller.flush()
    }
    func testSerialWriterFinishesWithLatestEditWhenFirstWriteIsDelayed() async throws {
        let store = SessionMemoryStore(sessionFixture(), delayWrite: true)
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        model.seek(to: 40)
        try await wait { await store.writing }
        model.seek(to: 60)
        let ids = model.queue.tracks.map(\.id)
        _ = model.removeFromQueue([ids[0]], expectedIDs: ids, queueID: model.queueID)
        await store.releaseWrite()
        await controller.flush()
        let saved = await store.value, concurrency = await store.maximumConcurrentWrites
        XCTAssertEqual(saved?.position, 60); XCTAssertEqual(saved?.tracks.count, 2)
        XCTAssertEqual(concurrency, 1)
    }
    func testPlayingProgressIsPeriodicallySavedAndFlushPausesEngine() async throws {
        let store = SessionMemoryStore(nil), engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store, interval: .milliseconds(10))
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        model.play(sessionTracks()[1], in: sessionTracks(), bookmarks: ["source": Data([1])])
        try await wait { !model.isLoading && model.snapshot.state == .playing }
        _ = try await engine.seek(to: 45)
        try await wait { await store.value?.position == 45 }
        await controller.flush()
        let snapshot = await engine.snapshot(), saved = await store.value
        XCTAssertEqual(snapshot.state, .paused); XCTAssertEqual(saved?.position, 45)
        XCTAssertEqual(saved?.currentID, sessionTracks()[1].id)
    }
    func testNewPlaybackCanReplaceCorruptSessionAfterWarning() async throws {
        let store = SessionMemoryStore(nil); await store.failReads()
        let model = PlaybackModel(engine: ModelTestEngine(), files: SessionFileSpy())
        let controller = PlaybackSessionController(model: model, store: store)
        controller.restoreIfNeeded { sessionLibrary() }; try await wait { controller.isReady }
        XCTAssertNotNil(controller.notice)
        model.play(sessionTracks()[0], in: sessionTracks(), bookmarks: ["source": Data([1])])
        try await wait { !model.isLoading && model.snapshot.state == .playing }
        await controller.flush()
        let saved = await store.value
        XCTAssertEqual(saved?.currentID, sessionTracks()[0].id); XCTAssertNil(controller.notice)
    }
}

private func sessionTracks() -> [LibraryTrack] { (0..<3).map { LibraryTrack(relativePath: "song\($0).flac", sourceID: "source") } }
private func sessionFixture() -> PlaybackSession { PlaybackSession(tracks: sessionTracks(), currentID: sessionTracks()[1].id, position: 37, duration: 120) }
private func sessionLibrary() -> MusicLibrarySnapshot {
    MusicLibrarySnapshot(folders: [MusicFolder(id: "source", name: "Fixture", bookmark: Data([1]), revision: "one", location: "/fixture", state: .available, trackCount: 3)], tracks: sessionTracks())
}
private actor SessionFileSpy: PlaybackFileProviding {
    private(set) var opens = 0
    private(set) var lastBookmark: Data?
    private var fails = false
    func setFailure(_ value: Bool) { fails = value }
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        opens += 1; lastBookmark = bookmark
        if fails { throw PlaybackError.fileUnavailable }
        return try await ModelTestFiles().open(track, bookmark: bookmark)
    }
}
private actor SessionMemoryStore: PlaybackSessionStoring {
    private(set) var value: PlaybackSession?
    private(set) var writes = 0
    private var readFailure = false, writeFailure = false, delayed: Bool, delayWrite: Bool
    private var gate: CheckedContinuation<Void, Never>?
    private var writeGate: CheckedContinuation<Void, Never>?
    private var concurrentWrites = 0
    private(set) var maximumConcurrentWrites = 0
    var waiting: Bool { gate != nil }
    var writing: Bool { writeGate != nil }
    init(_ value: PlaybackSession?, delayed: Bool = false, delayWrite: Bool = false) {
        self.value = value; self.delayed = delayed; self.delayWrite = delayWrite
    }
    func load() async throws -> PlaybackSession? {
        if readFailure { throw PlaybackSessionError.invalid }
        if delayed { delayed = false; await withCheckedContinuation { gate = $0 } }
        return value
    }
    func save(_ session: PlaybackSession) async throws {
        if writeFailure { throw PlaybackSessionError.invalid }
        concurrentWrites += 1; maximumConcurrentWrites = max(maximumConcurrentWrites, concurrentWrites)
        defer { concurrentWrites -= 1 }
        if delayWrite { delayWrite = false; await withCheckedContinuation { writeGate = $0 } }
        value = session; writes += 1
    }
    func release() { gate?.resume(); gate = nil }
    func releaseWrite() { writeGate?.resume(); writeGate = nil }
    func failReads() { readFailure = true }
    func failWrites() { writeFailure = true }
}
