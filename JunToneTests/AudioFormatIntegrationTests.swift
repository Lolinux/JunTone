import AVFoundation
import XCTest
@testable import JunTone

final class AudioFormatIntegrationTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }
    private func importLibrary(_ root: URL, storage: URL, access: MultiFolderAccess) -> (SQLiteLibraryIndex, MusicLibraryService) {
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let service = MusicLibraryService(index: index, access: access,
            metadata: TrackMetadataService(files: PlaybackFileAccess(access: access)), legacy: NoFormatLegacy())
        return (index, service)
    }
    func testMixedLibraryPersistsSearchesAndReusesUnchangedFilesAndLists() async throws {
        let root = try directory(), storage = try directory(), access = MultiFolderAccess()
        for kind in AudioFormatFixtures.Kind.allCases { _ = try await AudioFormatFixtures.write(kind, in: root) }
        let (index, service) = importLibrary(root, storage: storage, access: access)
        let first = try await service.perform(.add([root]), progress: nil, changed: nil)
        XCTAssertTrue(first.issues.isEmpty); XCTAssertEqual(first.snapshot.tracks.count, 7)
        XCTAssertTrue(first.snapshot.metadata.values.allSatisfy { !$0.hasReadWarning })
        let found = try await index.searchLibrary("测试艺术家", revision: first.snapshot.revision)
        XCTAssertGreaterThanOrEqual(found.count, 5)
        let update = try await service.perform(.update(nil), progress: nil, changed: nil)
        XCTAssertEqual(update.report?.readCount, 0); XCTAssertEqual(update.report?.reused, 7)
        XCTAssertEqual(update.snapshot, first.snapshot)
        let reopened = try await SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite")).librarySnapshot()
        XCTAssertEqual(reopened, first.snapshot)
        var lists = try await index.editPlaylist(.create(id: "mixed", name: "混合格式"))
        lists = try await index.editPlaylist(.insert(id: "mixed", revision: lists[0].revision,
            items: reopened.tracks.reversed().map { PlaylistItem.capture($0, in: reopened) }, at: nil))
        let saved = try await SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite")).loadPlaylists()
        XCTAssertEqual(saved, lists); XCTAssertEqual(saved[0].items.map(\.track), reopened.tracks.reversed())
        XCTAssertEqual(access.starts, access.stops)
    }
    func testInvalidAndMislabelledFilesKeepValidImportsAndOnlyRetryWarnings() async throws {
        let root = try directory(), storage = try directory(), access = MultiFolderAccess()
        let wave = try await AudioFormatFixtures.write(.wav16, in: root)
        _ = try await AudioFormatFixtures.write(.aac, in: root)
        try Data("broken".utf8).write(to: root.appending(path: "broken.mp3"))
        try FileManager.default.copyItem(at: wave, to: root.appending(path: "mislabelled.m4a"))
        let (_, service) = importLibrary(root, storage: storage, access: access)
        let first = try await service.perform(.add([root]), progress: nil, changed: nil)
        XCTAssertTrue(first.issues.isEmpty); XCTAssertEqual(first.snapshot.tracks.count, 4)
        let warnings = Set(first.snapshot.metadata.filter { $0.value.hasReadWarning }.map(\.key))
        XCTAssertEqual(warnings.count, 2)
        XCTAssertTrue(first.snapshot.tracks.filter { warnings.contains($0.id) }.allSatisfy { ["broken.mp3", "mislabelled.m4a"].contains($0.relativePath) })
        let update = try await service.perform(.update(nil), progress: nil, changed: nil)
        XCTAssertEqual(update.report?.readCount, 2); XCTAssertEqual(update.report?.reused, 2)
        XCTAssertEqual(access.starts, access.stops)
    }
    @MainActor
    func testNativeControlsAndNaturalCompletionAcrossAllFormats() async throws {
        let root = try directory()
        var urls: [URL] = []
        for kind in AudioFormatFixtures.Kind.allCases { urls.append(try await AudioFormatFixtures.write(kind, in: root)) }
        let access = RecordingAccess(root: root), engine = NativeAudioEngine(volume: 0)
        for url in urls {
            let loaded = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
            _ = try await engine.play(); try await Task.sleep(for: .milliseconds(60))
            let paused = await engine.pause(); try await Task.sleep(for: .milliseconds(30))
            let frozen = await engine.snapshot(); XCTAssertEqual(paused.position, frozen.position, accuracy: 0.001)
            let seek = try await engine.seek(to: loaded.duration / 2)
            XCTAssertEqual(seek.state, .paused)
            let playing = try await engine.play(); XCTAssertEqual(playing.state, .playing)
            // Wait for actual rendering, not a fixed 40ms device-latency guess.
            // The very short FLAC can already have ended by the first callback.
            let deadline = ContinuousClock.now + .seconds(2)
            var resumed = await engine.snapshot()
            while resumed.position <= seek.position && resumed.state == .playing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                resumed = await engine.snapshot()
            }
            XCTAssertTrue([.playing, .ended].contains(resumed.state))
            XCTAssertGreaterThan(resumed.position, seek.position)
            let stopped = await engine.stop(); XCTAssertEqual(stopped.position, 0)
        }
        let tracks = urls.map { LibraryTrack(relativePath: $0.lastPathComponent) }
        let files = PlaybackFileAccess(access: RecordingAccess(root: root))
        let model = PlaybackModel(engine: engine, files: files, initialVolume: PlaybackVolume(isMuted: true))
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await wait { !model.isLoading }
        for i in tracks.indices {
            XCTAssertEqual(model.selectedTrack, tracks[i]); XCTAssertEqual(model.snapshot.state, .playing)
            model.seek(to: max(0, model.snapshot.duration - 0.08))
            if i + 1 < tracks.count { try await wait { model.selectedTrack == tracks[i + 1] && !model.isLoading } }
            else { try await wait { model.snapshot.state == .ended } }
        }
        XCTAssertTrue(model.snapshot.completedNaturally); XCTAssertNil(model.errorMessage)
        model.reset(); try await wait { !model.isCommandRunning }
    }
    @MainActor
    func testNativeMixedSessionRestoresPausedAndContinuesMP3ThenALAC() async throws {
        let root = try directory(), storage = try directory(), access = MultiFolderAccess()
        var urls: [URL] = []
        for kind in [AudioFormatFixtures.Kind.wav24, .aac, .mp3VBR, .alac] { urls.append(try await AudioFormatFixtures.write(kind, in: root)) }
        let (_, service) = importLibrary(root, storage: storage, access: access)
        let library = try await service.perform(.add([root]), progress: nil, changed: nil).snapshot
        let ordered = try urls.map { url in try XCTUnwrap(library.tracks.first { $0.relativePath == url.lastPathComponent }) }
        let engine = NativeAudioEngine(volume: 0)
        let model = PlaybackModel(engine: engine, files: PlaybackFileAccess(access: access), initialVolume: PlaybackVolume(isMuted: true))
        model.play(ordered[2], in: ordered, bookmarks: library.playbackBookmarks)
        try await wait { !model.isLoading }; model.togglePlayback(); try await wait { !model.isCommandRunning }
        model.seek(to: 0.75); try await wait { !model.isCommandRunning }
        let value = await model.checkpointForTermination()
        let store = PlaybackSessionStore(url: storage.appending(path: "session.json")); try await store.save(value)
        model.reset(); try await wait { !model.isCommandRunning }
        let stored = try await store.load()
        let reopened = try XCTUnwrap(stored)
        XCTAssertTrue(model.restoreSession(reopened, in: library)); XCTAssertEqual(model.snapshot.state, .paused)
        let frames = await engine.decodedFrameCount; XCTAssertEqual(frames, 0)
        model.togglePlayback(); try await wait { !model.isLoading }
        XCTAssertEqual(model.selectedTrack, ordered[2]); XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertGreaterThanOrEqual(model.snapshot.position, 0.74)
        model.next(); try await wait { !model.isLoading }
        XCTAssertEqual(model.selectedTrack, ordered[3]); XCTAssertEqual(model.snapshot.state, .playing)
        model.reset(); try await wait { !model.isCommandRunning }
        XCTAssertEqual(access.starts, access.stops)
    }
    @MainActor private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}
private struct NoFormatLegacy: FolderBookmarkStoring {
    func load() throws -> Data? { nil }
    func save(_ data: Data) throws { throw LibraryFolderError.bookmarkSaveFailed }
}
