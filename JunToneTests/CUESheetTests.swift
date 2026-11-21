import AVFoundation
import SQLite3
import XCTest
@testable import JunTone

final class CUESheetTests: XCTestCase {
    private let audio = "整轨 & 中文.flac"
    private let sheet = "专辑.cue"

    private func cue(firstTitle: String = "黑色天空", secondStart: String = "00:01:01") -> String {
        """
        REM COMMENT "An ordinary single-file CUE"
        PERFORMER "专辑歌手"
        TITLE "分轨专辑"
        FILE "\(audio)" WAVE
          TRACK 01 AUDIO
            TITLE "\(firstTitle)"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "第二首"
            PERFORMER "合作歌手"
            INDEX 00 00:01:00
            INDEX 01 \(secondStart)
        """
    }

    func testUnicodeCUEParsesAtSeventyFiveFramesPerSecondAndRejectsUnsupportedSheets() throws {
        for data in [Data(("\u{feff}" + cue()).utf8), try XCTUnwrap(cue().data(using: .utf16))] {
            let parsed = try CUESheet.parse(data)
            XCTAssertEqual(parsed.audioName, audio)
            XCTAssertEqual(parsed.title, "分轨专辑")
            XCTAssertEqual(parsed.artist, "专辑歌手")
            XCTAssertEqual(parsed.tracks.map(\.number), [1, 2])
            XCTAssertEqual(parsed.tracks.map(\.start), [0, 76])
            XCTAssertEqual(parsed.tracks.last?.artist, "合作歌手")
        }
        for invalid in [
            cue(secondStart: "00:01:75"), cue(secondStart: "00:00:00"),
            cue().replacingOccurrences(of: "INDEX 01 00:01:01", with: ""),
            cue().replacingOccurrences(of: audio, with: "../" + audio),
            cue().replacingOccurrences(of: audio, with: "/tmp/" + audio),
            cue().replacingOccurrences(of: "TRACK 02 AUDIO", with: "TRACK 02 MODE1/2352"),
            cue() + "\nFILE \"another.flac\" WAVE"
        ] {
            XCTAssertThrowsError(try CUESheet.parse(Data(invalid.utf8)))
        }
        XCTAssertThrowsError(try CUESheet.parse(Data(repeating: 65, count: 262_145)))
    }

    func testSplitTrackScanReusesAudioAndUpdatesCUEChanges() async throws {
        let root = try fixture()
        let url = root.appending(path: "index.sqlite")
        let index = SQLiteLibraryIndex(fileURL: url)
        let access = CUEFolderAccess(root: root)
        let provider = CUEMetadataCounter()
        let service = IndexedLibraryService(index: index, access: access, metadata: provider)
        let initial = try await service.select(root)
        let calls = await provider.paths
        XCTAssertEqual(calls, [audio])
        XCTAssertEqual(initial.scan.tracks.map(\.relativePath), [sheet + "/track-1", sheet + "/track-2"])
        XCTAssertEqual(initial.scan.tracks.compactMap { $0.cue?.number }, [1, 2])
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-2"]?.artist, "合作歌手")
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-2"]?.albumArtist, "专辑歌手")
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-2"]?.discNumber, 2)
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-2"]?.trackNumber, 2)
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-1"]?.artist, "专辑歌手")
        XCTAssertEqual(initial.indexedMetadata?[sheet + "/track-1"]?.artwork, Data([1, 2]))

        let reopened = SQLiteLibraryIndex(fileURL: url)
        let library = try await reopened.librarySnapshot()
        let results = try await reopened.searchLibrary("hstk", revision: library.revision)
        XCTAssertEqual(results, [library.tracks[0]])
        XCTAssertEqual(results[0].cue?.end, 76)
        let previous = try await reopened.load()
        XCTAssertEqual(previous?.scan, initial.scan)
        let updated = IndexedLibraryService(index: reopened, access: access, metadata: provider)
        let reused = try await updated.rescan()
        let callsAfterReuse = await provider.paths
        XCTAssertEqual(callsAfterReuse, [audio])
        XCTAssertEqual(reused?.indexRevision, initial.indexRevision)
        XCTAssertEqual(reused?.scanReport?.reused, 2)

        try Data(cue(firstTitle: "更新标题", secondStart: "00:01:02").utf8).write(to: root.appending(path: sheet))
        let changed = try await updated.rescan()
        let callsAfterEdit = await provider.paths
        XCTAssertEqual(callsAfterEdit, [audio, audio])
        XCTAssertEqual(changed?.scan.tracks.map(\.id), initial.scan.tracks.map(\.id))
        XCTAssertEqual(changed?.scan.tracks.first?.cue?.end, 77)
        XCTAssertEqual(changed?.indexedMetadata?[sheet + "/track-1"]?.title, "更新标题")

        try Data(cue(secondStart: "03:00:00").utf8).write(to: root.appending(path: sheet))
        let invalid = try await updated.rescan()
        XCTAssertEqual(invalid?.scan.tracks, [LibraryTrack(relativePath: audio)])
        try FileManager.default.removeItem(at: root.appending(path: sheet))
        let removed = try await updated.rescan()
        XCTAssertEqual(removed?.scan.tracks, [LibraryTrack(relativePath: audio)])
    }

    func testDecoderUsesExactPCMBoundariesForFirstTrackAndRelativeSeeking() async throws {
        let root = try fixture()
        let access = CUEFolderAccess(root: root)
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let files = PlaybackFileAccess(access: access)
        let summary = try await IndexedLibraryService(index: index, access: access, metadata: TrackMetadataService(files: files)).select(root)
        XCTAssertEqual(summary.scan.tracks.count, 2)
        let first = try await files.open(summary.scan.tracks[0], bookmark: Data([1]))
        let second = try await files.open(summary.scan.tracks[1], bookmark: Data([1]))
        let firstReader = try PCMFileReader(first)
        let secondReader = try PCMFileReader(second)
        let boundary: Int64 = 76 * 588
        XCTAssertEqual(firstReader.length, boundary)
        XCTAssertEqual(secondReader.length, 132_300 - boundary)
        var total: Int64 = 0
        while let buffer = try firstReader.readNext() {
            total += Int64(buffer.frameLength)
            XCTAssertEqual(buffer.floatChannelData![0][Int(buffer.frameLength) - 1], 0.125, accuracy: 0.00001)
        }
        XCTAssertEqual(total, boundary)
        XCTAssertEqual(try secondReader.seek(to: 0.5), 22_050)
        let buffer = try XCTUnwrap(secondReader.readNext())
        XCTAssertEqual(buffer.floatChannelData![0][0], -0.25, accuracy: 0.00001)
        XCTAssertEqual(try secondReader.seek(to: secondReader.duration), secondReader.length)
        XCTAssertNil(try secondReader.readNext())
        XCTAssertEqual(try secondReader.seek(to: 0), 0)
        let replay = try XCTUnwrap(secondReader.readNext())
        withExtendedLifetime(replay) {
            XCTAssertEqual(replay.floatChannelData![0][0], -0.25, accuracy: 0.00001)
        }
    }

    @MainActor
    func testSavedListNaturalAdvanceAndSessionRestoreUsePersistedCUEBoundaries() async throws {
        let root = try fixture()
        let access = CUEFolderAccess(root: root)
        let files = PlaybackFileAccess(access: access)
        let url = root.appending(path: "index.sqlite")
        let index = SQLiteLibraryIndex(fileURL: url)
        _ = try await IndexedLibraryService(index: index, access: access, metadata: TrackMetadataService(files: files)).select(root)
        let library = try await index.librarySnapshot()
        let list = try await index.editPlaylist(.create(id: "cue", name: "两首"))[0]
        let items = library.tracks.map { PlaylistItem.capture($0, in: library) }
        _ = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: items, at: nil))
        let reopened = SQLiteLibraryIndex(fileURL: url)
        let saved = try await reopened.loadPlaylists()[0]
        XCTAssertEqual(saved.items, items)
        XCTAssertThrowsError(try PlaylistM3U8.encode(saved, folders: library.folders, relativeTo: root)) {
            XCTAssertEqual($0 as? PlaylistTransferError, .cueTrack(1))
        }
        let tracks = try XCTUnwrap(PlaylistRow.playbackTracks(PlaylistRow.rows(saved, in: library), startingAt: items[0].id))
        XCTAssertEqual(tracks, library.tracks)
        let model = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: files)
        model.play(tracks[0], in: tracks, bookmarks: library.playbackBookmarks)
        try await wait { model.selectedTrack == tracks[0] && model.snapshot.state == .playing }
        XCTAssertEqual(model.snapshot.duration, 76.0 / 75.0, accuracy: 0.0001)
        try await wait { model.selectedTrack == tracks[1] && model.snapshot.state == .playing && !model.isLoading }
        XCTAssertEqual(model.snapshot.duration, 3 - 76.0 / 75.0, accuracy: 0.0001)
        model.togglePlayback()
        try await wait { model.snapshot.state == .paused && !model.isCommandRunning }
        model.seek(to: 0.75)
        try await wait { !model.isCommandRunning }
        let session = model.sessionCheckpoint
        XCTAssertEqual(session.position, 0.75, accuracy: 0.001)
        XCTAssertEqual(session.tracks, tracks.map(\.reference))
        let storeURL = root.appending(path: "session.json")
        try await PlaybackSessionStore(url: storeURL).save(session)
        let restoredValue = try await PlaybackSessionStore(url: storeURL).load()
        let recoveredLibrary = try await reopened.librarySnapshot()
        let restored = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: files)
        XCTAssertTrue(restored.restoreSession(try XCTUnwrap(restoredValue), in: recoveredLibrary))
        XCTAssertEqual(restored.selectedTrack, tracks[1])
        XCTAssertEqual(restored.snapshot.state, .paused)
        XCTAssertEqual(restored.snapshot.position, 0.75, accuracy: 0.001)
        restored.togglePlayback()
        try await wait { restored.snapshot.state == .playing && !restored.isLoading }
        XCTAssertEqual(restored.snapshot.position, 0.75, accuracy: 0.10)
        restored.reset()
        model.reset()
        try await wait { !restored.isCommandRunning && !model.isCommandRunning }
    }

    func testV10MigrationPreservesExistingListsExclusionsAndRecentPlays() async throws {
        let root = try fixture()
        let url = root.appending(path: "index.sqlite")
        let index = SQLiteLibraryIndex(fileURL: url)
        try FileManager.default.removeItem(at: root.appending(path: sheet))
        let access = CUEFolderAccess(root: root)
        _ = try await IndexedLibraryService(index: index, access: access, metadata: TrackMetadataService(files: PlaybackFileAccess(access: access))).select(root)
        let library = try await index.librarySnapshot()
        let track = try XCTUnwrap(library.tracks.first)
        let list = try await index.editPlaylist(.create(id: "old", name: "原列表"))[0]
        let originalLists = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: [PlaylistItem.capture(track, in: library)], at: nil))
        let history = try await index.appendHistory(PlaybackHistoryEntry(track: track, metadata: TrackMetadata(title: "既有播放")))
        try await index.setExcluded([track], excluded: true)
        let before = try await index.librarySnapshot()
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "ALTER TABLE tracks DROP COLUMN cue; PRAGMA user_version=10", nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
        let migrated = SQLiteLibraryIndex(fileURL: url)
        let after = try await migrated.librarySnapshot()
        let migratedLists = try await migrated.loadPlaylists()
        let migratedHistory = try await migrated.loadHistory()
        XCTAssertEqual(before, after)
        XCTAssertEqual(migratedLists, originalLists)
        XCTAssertEqual(migratedHistory, history)
    }

    @MainActor private func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        if !predicate() { throw TestError.timedOut }
    }

    private enum TestError: Error { case timedOut }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 132_300))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(buffer.frameLength) { samples[frame] = frame < 76 * 588 ? 0.125 : -0.25 }
        let output = try AVAudioFile(forWriting: root.appending(path: audio),
                                     settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100,
                                                AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16],
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        try output.write(from: buffer)
        try Data(cue().utf8).write(to: root.appending(path: sheet))
        return root
    }
}

private struct CUEFolderAccess: FolderAccessProviding {
    let root: URL
    func createBookmark(for url: URL) throws -> Data { Data([1]) }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { ResolvedFolder(url: root, isStale: false) }
    func startAccess(to url: URL) -> Bool { true }
    func stopAccess(to url: URL) {}
}

private actor CUEMetadataCounter: TrackMetadataProviding {
    private(set) var paths: [String] = []
    func metadata(for track: LibraryTrack, bookmark: Data) -> TrackMetadata {
        paths.append(track.relativePath)
        return TrackMetadata(title: "整轨标签", artist: "原艺术家", artwork: Data([1, 2]), discNumber: 2)
    }
}
