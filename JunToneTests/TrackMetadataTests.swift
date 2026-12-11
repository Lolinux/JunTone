import AVFoundation
import ImageIO
import XCTest
@testable import JunTone

final class TrackMetadataTests: XCTestCase {
    func testIdenticalEmbeddedArtReusesThumbnailButChangedContentDoesNot() {
        var cache = ArtworkThumbnailCache()
        var conversions = 0
        let convert: (Data) -> Data? = { data in conversions += 1; return data }
        XCTAssertEqual(cache.image(from: Data([1]), make: convert), Data([1]))
        XCTAssertEqual(cache.image(from: Data([1]), make: convert), Data([1]))
        XCTAssertEqual(conversions, 1)
        XCTAssertEqual(cache.image(from: Data([2]), make: convert), Data([2]))
        XCTAssertEqual(conversions, 2)
    }

    func testThumbnailCacheHonorsBudgetAndRejectsUnboundedInput() {
        var cache = ArtworkThumbnailCache(maximumEntries: 1, maximumBytes: 2)
        var conversions = 0
        let convert: (Data) -> Data? = { data in conversions += 1; return data }
        _ = cache.image(from: Data([1]), make: convert)
        _ = cache.image(from: Data([2]), make: convert)
        _ = cache.image(from: Data([1]), make: convert)
        XCTAssertEqual(conversions, 3)
        _ = cache.image(from: Data([3, 3, 3]), make: convert)
        _ = cache.image(from: Data([3, 3, 3]), make: convert)
        XCTAssertEqual(conversions, 5, "Oversized output must not be retained")
        XCTAssertNil(cache.image(from: Data(count: 16 * 1024 * 1024 + 1), make: convert))
        XCTAssertEqual(conversions, 5, "Unbounded input must not be hashed or decoded")
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testMissingAndWhitespaceTagsUseFallback() {
        let track = LibraryTrack(relativePath: "子目录/文件名.flac")
        let value = TrackMetadata(title: " \n", artist: "\t", album: "  专辑  ")
        XCTAssertEqual(value.displayTitle(for: track), "文件名")
        XCTAssertEqual(value.displayArtist, "未知艺术家")
        XCTAssertEqual(value.displayAlbum, "专辑")
        XCTAssertNil(value.artwork)
    }

    func testNativeFLACReadsTagsAndDownsampledArtwork() async throws {
        let root = try directory()
        let url = root.appending(path: "fallback.flac")
        try MetadataTestFixtures.writeFLAC(to: url, tags: ["TITLE": " 标题测试 ", "ARTIST": "艺术家测试", "ALBUM": "专辑测试",
            "ALBUMARTIST": "专辑艺术家", "DISCNUMBER": "02/3", "TRACKNUMBER": " 10/12 "], artwork: MetadataTestFixtures.image())
        let asset = AVURLAsset(url: url)
        let common = try await asset.load(.commonMetadata)
        XCTAssertTrue(common.isEmpty, "Fixture must exercise the FLAC raw metadata path")
        let value = try await NativeTrackMetadataReader().read(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        XCTAssertEqual(value.title, "标题测试")
        XCTAssertEqual(value.artist, "艺术家测试")
        XCTAssertEqual(value.album, "专辑测试")
        XCTAssertEqual(value.albumArtist, "专辑艺术家")
        XCTAssertEqual(value.discNumber, 2)
        XCTAssertEqual(value.trackNumber, 10)
        XCTAssertFalse(value.hasReadWarning)
        let data = try XCTUnwrap(value.artwork)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 256)
        XCTAssertEqual(image.height, 128)
    }

    func testNativeUntaggedFLACRemainsPlayableAndUsesPlaceholder() async throws {
        let root = try directory()
        let url = root.appending(path: "untagged.flac")
        try MetadataTestFixtures.writeFLAC(to: url, tags: [:])
        let value = try await NativeTrackMetadataReader().read(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        XCTAssertNil(value.title)
        XCTAssertEqual(value.displayArtist, "未知艺术家")
        XCTAssertEqual(value.displayAlbum, "未知专辑")
        XCTAssertNil(value.artwork)
        XCTAssertFalse(value.hasReadWarning)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        let playing = try await engine.play()
        XCTAssertEqual(playing.state, .playing)
        _ = await engine.stop()
    }

    func testCorruptArtworkDoesNotLoseValidTagsOrPreventPlayback() async throws {
        let root = try directory()
        let url = root.appending(path: "bad-art.flac")
        try MetadataTestFixtures.writeFLAC(to: url, tags: ["TITLE": "保留标题"], artwork: Data("invalid image".utf8))
        let value = try await NativeTrackMetadataReader().read(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        XCTAssertEqual(value.title, "保留标题")
        XCTAssertNil(value.artwork)
        XCTAssertTrue(value.hasReadWarning)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        let playing = try await engine.play()
        XCTAssertEqual(playing.state, .playing)
        _ = await engine.stop()
    }

    func testArtworkRejectsEmptyCorruptAndOversizeInput() {
        XCTAssertNil(ArtworkThumbnail.make(from: Data()))
        XCTAssertNil(ArtworkThumbnail.make(from: Data("invalid".utf8)))
        XCTAssertNil(ArtworkThumbnail.make(from: Data(count: 16 * 1024 * 1024 + 1)))
    }

    func testCacheHitAndFileChangeInvalidationReleaseAccess() async throws {
        let root = try directory()
        let url = root.appending(path: "one.flac")
        try Data([1]).write(to: url)
        let access = RecordingAccess(root: root)
        let reader = CountingMetadataReader()
        let service = TrackMetadataService(files: PlaybackFileAccess(access: access), reader: reader)
        let track = LibraryTrack(relativePath: "one.flac")
        let first = try await service.metadata(for: track, bookmark: Data([1]))
        let cached = try await service.metadata(for: track, bookmark: Data([1]))
        XCTAssertEqual(first, cached)
        let count = await reader.calls
        XCTAssertEqual(count, 1)
        XCTAssertEqual(access.stops, 2)
        try Data([1, 2]).write(to: url)
        let changed = try await service.metadata(for: track, bookmark: Data([1]))
        XCTAssertNotEqual(changed.title, first.title)
        XCTAssertEqual(access.stops, 3)
    }

    func testCacheDoesNotMixBookmarkContexts() async throws {
        let root = try directory()
        try Data().write(to: root.appending(path: "one.flac"))
        let reader = CountingMetadataReader()
        let service = TrackMetadataService(files: PlaybackFileAccess(access: RecordingAccess(root: root)), reader: reader)
        let track = LibraryTrack(relativePath: "one.flac")
        _ = try await service.metadata(for: track, bookmark: Data([1]))
        _ = try await service.metadata(for: track, bookmark: Data([2]))
        let count = await reader.calls
        XCTAssertEqual(count, 2)
    }

    func testCacheEvictsLeastRecentlyUsedEntry() async throws {
        let root = try directory()
        for name in ["one", "two", "three"] { try Data().write(to: root.appending(path: name + ".flac")) }
        let reader = CountingMetadataReader()
        let service = TrackMetadataService(files: PlaybackFileAccess(access: RecordingAccess(root: root)), reader: reader, maximumEntries: 2)
        for name in ["one", "two", "one", "three", "two"] {
            _ = try await service.metadata(for: LibraryTrack(relativePath: name + ".flac"), bookmark: Data())
        }
        let count = await reader.calls
        XCTAssertEqual(count, 4)
    }

    func testCacheDoesNotRetainValuesLargerThanByteLimit() async throws {
        let root = try directory()
        try Data().write(to: root.appending(path: "one.flac"))
        let reader = CountingMetadataReader()
        let service = TrackMetadataService(files: PlaybackFileAccess(access: RecordingAccess(root: root)), reader: reader, maximumBytes: 1)
        for _ in 0..<2 { _ = try await service.metadata(for: LibraryTrack(relativePath: "one.flac"), bookmark: Data()) }
        let count = await reader.calls
        XCTAssertEqual(count, 2)
    }

    func testCacheEvictsWhenCombinedByteBudgetIsExceeded() async throws {
        let root = try directory()
        for name in ["one", "two"] { try Data().write(to: root.appending(path: name + ".flac")) }
        let reader = CountingMetadataReader()
        let service = TrackMetadataService(files: PlaybackFileAccess(access: RecordingAccess(root: root)), reader: reader, maximumEntries: 10, maximumBytes: 12)
        for name in ["one", "two", "one"] {
            _ = try await service.metadata(for: LibraryTrack(relativePath: name + ".flac"), bookmark: Data())
        }
        let count = await reader.calls
        XCTAssertEqual(count, 3)
    }

    func testReaderFailureReleasesFileAccess() async throws {
        let root = try directory()
        try Data().write(to: root.appending(path: "one.flac"))
        let access = RecordingAccess(root: root)
        let service = TrackMetadataService(files: PlaybackFileAccess(access: access), reader: ThrowingMetadataReader())
        do {
            _ = try await service.metadata(for: LibraryTrack(relativePath: "one.flac"), bookmark: Data())
            XCTFail("Read failure must be reported")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        XCTAssertEqual(access.stops, 1)
    }
}

private struct ThrowingMetadataReader: TrackMetadataReading {
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata { throw CocoaError(.fileReadCorruptFile) }
}

private actor CountingMetadataReader: TrackMetadataReading {
    private(set) var calls = 0
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata {
        calls += 1
        return TrackMetadata(title: "读取\(calls)")
    }
}

extension TrackMetadataTests {
    func testSongInformationUsesFilenameWithoutInventingMissingSequence() {
        let track = LibraryTrack(relativePath: "专辑/原名 #1.flac", sourceID: "a")
        let info = SongInformation(track: track, metadata: TrackMetadata())
        XCTAssertEqual(info.title, "原名 #1")
        XCTAssertEqual(info.artist, "未知艺术家")
        XCTAssertEqual(info.album, "未知专辑")
        XCTAssertEqual(info.disc, "—")
        XCTAssertEqual(info.number, "—")
        XCTAssertEqual(info.fileName, "原名 #1.flac")
        XCTAssertNil(info.artwork)
    }

    func testSongInformationForCueUsesTrackTagsAndPhysicalFilename() {
        let cue = CUETrack(audioPath: "合集/整轨.flac", number: 3, start: 75, end: nil,
                           sourceDuration: 60, title: "第三轨", artist: "演唱者", album: "合集", albumArtist: "群星")
        let track = LibraryTrack(relativePath: "合集/整轨.cue/track-3", sourceID: "x", cue: cue)
        let tags = cue.metadata(from: TrackMetadata(title: "整轨", artwork: Data([3]), discNumber: 2))
        let info = SongInformation(track: track, metadata: tags)
        XCTAssertEqual(info.title, "第三轨")
        XCTAssertEqual(info.artist, "演唱者")
        XCTAssertEqual(info.albumArtist, "群星")
        XCTAssertEqual(info.disc, "2")
        XCTAssertEqual(info.number, "3")
        XCTAssertEqual(info.fileName, "整轨.flac")
        XCTAssertEqual(info.artwork, Data([3]))
    }

    func testRecentInformationResolvesBySourceAndFallsBackToSnapshot() {
        let track = LibraryTrack(relativePath: "old.flac", sourceID: "one")
        let entry = PlaybackHistoryEntry(track: track, metadata: TrackMetadata(title: "原名", artist: "原作者"))
        let other = LibraryTrack(relativePath: "old.flac", sourceID: "other")
        var library = MusicLibrarySnapshot(tracks: [other], metadata: [other.id: TrackMetadata(title: "另一首")])
        XCTAssertEqual(SongInformation(entry: entry, library: library).title, "原名")
        library.tracks.append(track)
        library.metadata[track.id] = TrackMetadata(title: "新名", trackNumber: 10)
        let info = SongInformation(entry: entry, library: library)
        XCTAssertEqual(info.title, "新名")
        XCTAssertEqual(info.number, "10")
    }
}
