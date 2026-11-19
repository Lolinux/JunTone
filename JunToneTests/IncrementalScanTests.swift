import XCTest
@testable import JunTone

final class IncrementalScanTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ root: URL, _ name: String, title: String) throws {
        try MetadataTestFixtures.writeFLAC(to: root.appending(path: name), tags: ["TITLE": title, "ARTIST": "测试歌手"])
    }

    private func service(_ root: URL, index: SQLiteLibraryIndex, reader: IncrementalReader) -> IndexedLibraryService {
        let access = IncrementalAccess(root: root)
        return IndexedLibraryService(index: index, access: access, metadata: TrackMetadataService(files: PlaybackFileAccess(access: access), reader: reader))
    }

    func testUnchangedRescanAfterReopeningDoesNotReadOrRewriteIndex() async throws {
        let root = try directory()
        for name in ["中文 空格%.flac", "other.flac"] { try write(root, name, title: name) }
        let url = root.appending(path: "index.sqlite")
        let index = SQLiteLibraryIndex(fileURL: url)
        let initialReader = IncrementalReader()
        let initial = try await service(root, index: index, reader: initialReader).select(root)
        XCTAssertEqual(initial.scan.fingerprints.count, 2)
        let bytes = try Data(contentsOf: url)
        let nextReader = IncrementalReader()
        let result = try requireIndexed(try await service(root, index: SQLiteLibraryIndex(fileURL: url), reader: nextReader).rescan())
        let calls = await nextReader.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(result.indexRevision, initial.indexRevision)
        XCTAssertEqual(result.indexedMetadata, initial.indexedMetadata)
        XCTAssertEqual(result.scanReport, LibraryScanReport(added: 0, refreshed: 0, removed: 0, reused: 2))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testAddedChangedRemovedAndReusedFilesHaveCorrectTagsSearchAndProgress() async throws {
        let root = try directory()
        for name in ["one.flac", "keep.flac", "gone.flac"] { try write(root, name, title: "原始标题") }
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let initial = try await service(root, index: index, reader: IncrementalReader()).select(root)
        try write(root, "one.flac", title: "更新后的黑色天空")
        try write(root, "new.flac", title: "新歌曲")
        try FileManager.default.removeItem(at: root.appending(path: "gone.flac"))
        let reader = IncrementalReader()
        let progress = IncrementalProgress()
        let result = try requireIndexed(try await service(root, index: index, reader: reader).rescan(progress: { await progress.append($0) }))
        let calls = await reader.calls
        XCTAssertEqual(Set(calls), ["one.flac", "new.flac"])
        XCTAssertEqual(result.scanReport, LibraryScanReport(added: 1, refreshed: 1, removed: 1, reused: 1))
        XCTAssertEqual(result.scan.tracks.map(\.id), ["keep.flac", "new.flac", "one.flac"])
        XCTAssertEqual(result.indexedMetadata?["keep.flac"], initial.indexedMetadata?["keep.flac"])
        XCTAssertEqual(result.indexedMetadata?["one.flac"]?.title, "更新后的黑色天空")
        let found = try await index.search("hstk", revision: XCTUnwrap(result.indexRevision))
        XCTAssertEqual(found.map(\.id), ["one.flac"])
        let old = try await index.search("", revision: XCTUnwrap(initial.indexRevision))
        XCTAssertTrue(old.isEmpty)
        let events = await progress.events
        XCTAssertTrue(events.contains(.metadata(completed: 0, total: 2)))
        XCTAssertTrue(events.contains(.metadata(completed: 2, total: 2)))
        let reopened = try requireIndexed(try await SQLiteLibraryIndex(fileURL: index.fileURL).load())
        XCTAssertEqual(reopened.scan, result.scan)
    }

    func testSizeChangeWithPreservedModificationTimeStillReadsFile() async throws {
        let root = try directory()
        try write(root, "one.flac", title: "短标题")
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let initial = try await service(root, index: index, reader: IncrementalReader()).select(root)
        let stamp = try XCTUnwrap(initial.scan.fingerprints["one.flac"])
        try write(root, "one.flac", title: "这个标题更长所以文件大小发生变化")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: stamp.modified)], ofItemAtPath: root.appending(path: "one.flac").path)
        let reader = IncrementalReader()
        let result = try requireIndexed(try await service(root, index: index, reader: reader).rescan())
        let calls = await reader.calls
        XCTAssertEqual(calls, ["one.flac"])
        XCTAssertNotEqual(result.scan.fingerprints["one.flac"]?.size, stamp.size)
        XCTAssertEqual(result.indexedMetadata?["one.flac"]?.title, "这个标题更长所以文件大小发生变化")
    }

    func testModificationTimeOnlyChangeTriggersRead() async throws {
        let root = try directory()
        try write(root, "one.flac", title: "同一首歌")
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let initial = try await service(root, index: index, reader: IncrementalReader()).select(root)
        let stamp = try XCTUnwrap(initial.scan.fingerprints["one.flac"])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: stamp.modified + 5)], ofItemAtPath: root.appending(path: "one.flac").path)
        let reader = IncrementalReader()
        let result = try requireIndexed(try await service(root, index: index, reader: reader).rescan())
        let calls = await reader.calls
        XCTAssertEqual(calls, ["one.flac"])
        XCTAssertEqual(result.scan.fingerprints["one.flac"]?.size, stamp.size)
        XCTAssertEqual(result.scanReport?.refreshed, 1)
    }

    func testFailedMetadataIsRetriedButValidMissingTagsAreReused() async throws {
        let root = try directory()
        try Data("not a FLAC".utf8).write(to: root.appending(path: "broken.flac"))
        try MetadataTestFixtures.writeFLAC(to: root.appending(path: "untagged.flac"), tags: [:])
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        _ = try await service(root, index: index, reader: IncrementalReader()).select(root)
        let reader = IncrementalReader()
        let result = try requireIndexed(try await service(root, index: index, reader: reader).rescan())
        let calls = await reader.calls
        XCTAssertEqual(calls, ["broken.flac"])
        XCTAssertEqual(result.indexedMetadata?["broken.flac"]?.hasReadWarning, true)
        XCTAssertEqual(result.indexedMetadata?["untagged.flac"]?.hasReadWarning, false)
        XCTAssertEqual(result.scanReport?.reused, 1)
    }

    func testCancellationRetainsOriginalFingerprintsAndIndex() async throws {
        let root = try directory()
        try write(root, "one.flac", title: "原始标题")
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await service(root, index: index, reader: IncrementalReader()).select(root)
        try write(root, "one.flac", title: "修改后的标题")
        let reader = IncrementalReader(slow: true)
        let service = service(root, index: index, reader: reader)
        let task = Task { try await service.rescan() }
        await reader.waitForRead()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled scan") } catch { XCTAssertTrue(error is CancellationError) }
        let retained = try requireIndexed(try await index.load())
        XCTAssertEqual(retained.scan, original.scan)
        XCTAssertEqual(retained.indexRevision, original.indexRevision)
        XCTAssertEqual(retained.indexedMetadata, original.indexedMetadata)
    }

    func testFileChangingDuringReadDoesNotCommitMismatchedFingerprint() async throws {
        let root = try directory()
        try write(root, "one.flac", title: "原始标题")
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await service(root, index: index, reader: IncrementalReader()).select(root)
        try write(root, "one.flac", title: "已修改的标题")
        do {
            _ = try await service(root, index: index, reader: IncrementalReader(changesFile: true)).rescan()
            XCTFail("Unstable file must not be committed")
        } catch { XCTAssertEqual(error as? LibraryIndexError, .fileChangedDuringScan) }
        let retained = try requireIndexed(try await index.load())
        XCTAssertEqual(retained.scan, original.scan)
        XCTAssertEqual(retained.indexRevision, original.indexRevision)
    }

    func testDifferentRootWithSameNamesAndAttributesNeverReusesOldTags() async throws {
        let first = try directory()
        let second = try directory()
        try write(first, "one.flac", title: "标题甲")
        try write(second, "one.flac", title: "标题乙")
        for root in [first, second] { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1700000000)], ofItemAtPath: root.appending(path: "one.flac").path) }
        let index = SQLiteLibraryIndex(fileURL: first.appending(path: "index.sqlite"))
        let original = try await service(first, index: index, reader: IncrementalReader()).select(first)
        let reader = IncrementalReader()
        let result = try await service(second, index: index, reader: reader).select(second)
        XCTAssertEqual(result.scan.fingerprints, original.scan.fingerprints)
        XCTAssertEqual(result.indexedMetadata?["one.flac"]?.title, "标题乙")
        let calls = await reader.calls
        XCTAssertEqual(calls, ["one.flac"])
    }

    func testMissingBaselineIsReadOnceAndDeletingAllFilesKeepsEmptyLibrary() async throws {
        let root = try directory()
        try write(root, "one.flac", title: "实际标题")
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        var legacy = indexFixture(paths: ["one.flac"])
        legacy.name = root.lastPathComponent
        _ = try await index.replace(legacy)
        let reader = IncrementalReader()
        let service = service(root, index: index, reader: reader)
        let baseline = try requireIndexed(try await service.rescan())
        XCTAssertEqual(baseline.scan.fingerprints.count, 1)
        let unchanged = try requireIndexed(try await service.rescan())
        XCTAssertEqual(unchanged.scanReport?.reused, 1)
        let calls = await reader.calls
        XCTAssertEqual(calls, ["one.flac"])
        try FileManager.default.removeItem(at: root.appending(path: "one.flac"))
        let empty = try requireIndexed(try await service.rescan())
        XCTAssertEqual(empty.scan.audioCount, 0)
        XCTAssertEqual(empty.scanReport?.removed, 1)
        let reopened = try requireIndexed(try await index.load())
        XCTAssertTrue(reopened.scan.tracks.isEmpty)
    }

    func testLegacyAlbumTagsBackfillOnceWithoutChangingTrackIdentity() async throws {
        let root = try directory()
        let song = root.appending(path: "曲目.flac")
        try MetadataTestFixtures.writeFLAC(to: song, tags: ["TITLE": "曲目", "ALBUM": "合辑", "ALBUMARTIST": "群星", "DISCNUMBER": "2", "TRACKNUMBER": "10"])
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        var cached = indexFixture(paths: [song.lastPathComponent])
        let access = IncrementalAccess(root: root)
        cached = LibraryFolderSummary(name: root.lastPathComponent,
                                      scan: FolderScanResult(audioCount: 1, skippedItemCount: 0, tracks: cached.scan.tracks,
                                                             fingerprints: [song.lastPathComponent: try XCTUnwrap(LibraryFileFingerprint.read(song))]),
                                      bookmarkData: try access.createBookmark(for: root),
                                      indexedMetadata: [song.lastPathComponent: TrackMetadata(title: "曲目", album: "合辑")],
                                      pendingAlbumTags: [song.lastPathComponent])
        _ = try await index.replace(cached)
        let reader = IncrementalReader()
        let service = service(root, index: index, reader: reader)
        let restored = try requireIndexed(try await service.restore())
        XCTAssertEqual(restored.pendingAlbumTags, [song.lastPathComponent])
        let upgraded = try requireIndexed(try await service.rescan())
        let reused = try requireIndexed(try await service.rescan())
        let calls = await reader.calls
        XCTAssertEqual(calls, [song.lastPathComponent])
        XCTAssertEqual(upgraded.scanReport?.refreshed, 1)
        XCTAssertEqual(reused.scanReport?.reused, 1)
        XCTAssertEqual(upgraded.scan.tracks, restored.scan.tracks)
        XCTAssertTrue(reused.pendingAlbumTags.isEmpty)
        let tags = reused.indexedMetadata?[song.lastPathComponent]
        XCTAssertEqual(tags?.trackNumber, 10)
        XCTAssertEqual(tags?.discNumber, 2)
        XCTAssertEqual(tags?.albumArtist, "群星")
        let library = try await index.librarySnapshot()
        XCTAssertEqual(library.pendingAlbumTagCount, 0)
        let found = try await index.searchLibrary("合辑", revision: library.revision)
        XCTAssertEqual(found, library.tracks)
    }
}

private actor IncrementalProgress {
    private(set) var events: [LibraryScanProgress] = []
    func append(_ value: LibraryScanProgress) { events.append(value) }
}

private actor IncrementalReader: TrackMetadataReading {
    private let native = NativeTrackMetadataReader()
    private let slow: Bool
    private let changesFile: Bool
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var calls: [String] = []
    init(slow: Bool = false, changesFile: Bool = false) { self.slow = slow; self.changesFile = changesFile }
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata {
        calls.append(file.url.lastPathComponent)
        waiter?.resume(); waiter = nil
        if slow { try await Task.sleep(for: .seconds(10)) }
        let value = try await native.read(file)
        if changesFile {
            let stamp = try XCTUnwrap(try LibraryFileFingerprint.read(file.url))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: stamp.modified + 5)], ofItemAtPath: file.url.path)
        }
        return value
    }
    func waitForRead() async { if calls.isEmpty { await withCheckedContinuation { waiter = $0 } } }
}

private struct IncrementalAccess: FolderAccessProviding {
    let root: URL
    func createBookmark(for url: URL) throws -> Data { Data([1]) }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { ResolvedFolder(url: root, isStale: false) }
    func startAccess(to url: URL) -> Bool { true }
    func stopAccess(to url: URL) {}
}
