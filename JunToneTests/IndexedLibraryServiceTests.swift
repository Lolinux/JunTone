import XCTest
@testable import JunTone

final class IndexedLibraryServiceTests: XCTestCase {
    func testBoundedConcurrentScanReportsProgressAndKeepsLibraryOrder() async throws {
        let root = try directory()
        let paths = (0..<12).map { "sample-\($0).flac" }
        let provider = ParallelTestMetadata()
        let progress = RecordedScanProgress()
        let service = IndexedLibraryService(index: SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite")), access: IndexTestAccess(root: root), scanner: IndexTestScanner(paths: paths), metadata: provider)
        let saved = try await service.select(root, progress: { await progress.append($0) })
        XCTAssertEqual(saved.scan.tracks.map(\.relativePath), paths)
        for path in paths { XCTAssertEqual(saved.indexedMetadata?[path]?.title, path) }
        let peak = await provider.peak
        XCTAssertEqual(peak, 4)
        let events = await progress.events
        XCTAssertEqual(events.first, .enumerating)
        XCTAssertEqual(events.last, .saving)
        let completed = events.compactMap { event -> Int? in
            if case .metadata(let count, let total) = event { XCTAssertEqual(total, paths.count); return count }
            return nil
        }
        XCTAssertEqual(completed.first, 0)
        XCTAssertEqual(completed.last, paths.count)
        XCTAssertEqual(completed, completed.sorted())
    }

    func testCancellingParallelScanStopsWorkersAndPreservesIndexAndScope() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await store.replace(indexFixture())
        let provider = ParallelTestMetadata(slow: true)
        let access = IndexTestAccess(root: root)
        let service = IndexedLibraryService(index: store, access: access, scanner: IndexTestScanner(paths: (0..<12).map { "sample-\($0).flac" }), metadata: provider)
        let task = Task { try await service.select(root) }
        await provider.waitForFourWorkers()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled group must not publish") }
        catch { XCTAssertTrue(error is CancellationError) }
        let active = await provider.active
        XCTAssertEqual(active, 0)
        XCTAssertEqual(access.stops, 1)
        let saved = try requireIndexed(try await store.load())
        XCTAssertEqual(saved.indexRevision, original.indexRevision)
        XCTAssertEqual(saved.scan.tracks, original.scan.tracks)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testLegacyMigrationThenRestoreWithoutScanOrMetadataRead() async throws {
        let root = try directory()
        let dbURL = root.appending(path: "index.sqlite")
        let store = SQLiteLibraryIndex(fileURL: dbURL)
        let scanner = IndexTestScanner()
        let service = IndexedLibraryService(index: store, legacy: IndexLegacyBookmark(), access: IndexTestAccess(root: root), scanner: scanner, metadata: IndexTestMetadata())
        let migrated = try requireIndexed(try await service.restore())
        XCTAssertEqual(migrated.scan.audioCount, 2)
        let reopened = IndexedLibraryService(index: SQLiteLibraryIndex(fileURL: dbURL), legacy: IndexLegacyBookmark(fails: true), access: IndexTestAccess(root: root), scanner: IndexTestScanner(fails: true), metadata: IndexTestMetadata(failsAll: true))
        let restored = try requireIndexed(try await reopened.restore())
        XCTAssertEqual(restored.scan.tracks, migrated.scan.tracks)
        XCTAssertEqual(restored.indexedMetadata, migrated.indexedMetadata)
        XCTAssertEqual(restored.indexRevision, migrated.indexRevision)
        XCTAssertTrue(restored.restoredFromIndex)
        let scans = await scanner.calls
        XCTAssertEqual(scans, 1)
    }

    func testRescanReplacesRemovedFilesWithoutDuplicates() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let first = IndexedLibraryService(index: store, access: IndexTestAccess(root: root), scanner: IndexTestScanner(), metadata: IndexTestMetadata())
        _ = try await first.select(root)
        let next = IndexedLibraryService(index: store, access: IndexTestAccess(root: root), scanner: IndexTestScanner(paths: ["one.flac"]), metadata: IndexTestMetadata())
        _ = try await next.rescan()
        _ = try await next.rescan()
        let restored = try requireIndexed(try await store.load())
        XCTAssertEqual(restored.scan.tracks.map(\.relativePath), ["one.flac"])
    }

    func testPartialOrCancelledScanPreservesPreviousIndex() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await store.replace(indexFixture())
        for cancelled in [false, true] {
            let access = IndexTestAccess(root: root)
            let service = IndexedLibraryService(index: store, access: access, scanner: IndexTestScanner(skipped: cancelled ? 0 : 1), metadata: IndexTestMetadata(cancelled: cancelled))
            do { _ = try await service.rescan(); XCTFail("Unfinished rescan must not replace index") }
            catch {
                if cancelled { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? LibraryIndexError, .incompleteScan) }
            }
            let restored = try requireIndexed(try await store.load())
            XCTAssertEqual(restored.indexRevision, original.indexRevision)
            XCTAssertEqual(access.stops, 1)
        }
    }

    func testOneMetadataFailurePersistsFallbackAndOtherTracks() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let service = IndexedLibraryService(index: store, access: IndexTestAccess(root: root), scanner: IndexTestScanner(), metadata: IndexTestMetadata(failFirst: true))
        _ = try await service.select(root)
        let restored = try requireIndexed(try await store.load())
        XCTAssertEqual(restored.scan.audioCount, 2)
        XCTAssertEqual(restored.indexedMetadata?["one.flac"]?.hasReadWarning, true)
        XCTAssertEqual(restored.indexedMetadata?["two.flac"]?.title, "标签 two")
    }

    func testStaleBookmarkRefreshPreservesMetadataWithoutScanning() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await store.replace(indexFixture())
        let access = IndexTestAccess(root: root, stale: true)
        let service = IndexedLibraryService(index: store, access: access, scanner: IndexTestScanner(fails: true), metadata: IndexTestMetadata(failsAll: true))
        let restored = try requireIndexed(try await service.restore())
        XCTAssertEqual(restored.bookmarkData, Data([9]))
        XCTAssertEqual(restored.indexedMetadata, original.indexedMetadata)
        XCTAssertTrue(restored.restoredFromIndex)
        XCTAssertEqual(access.stops, 1)
    }

    func testDeniedRestoreDoesNotDeleteSavedIndex() async throws {
        let root = try directory()
        let store = SQLiteLibraryIndex(fileURL: root.appending(path: "index.sqlite"))
        let original = try await store.replace(indexFixture())
        let access = IndexTestAccess(root: root, allowsAccess: false)
        let service = IndexedLibraryService(index: store, access: access)
        do { _ = try await service.restore(); XCTFail("Denied authorization") }
        catch { XCTAssertEqual(error as? LibraryFolderError, .authorizationInvalid) }
        let retained = try requireIndexed(try await store.load())
        XCTAssertEqual(retained.indexRevision, original.indexRevision)
        XCTAssertEqual(access.stops, 0)
    }
}

private actor RecordedScanProgress {
    private(set) var events: [LibraryScanProgress] = []
    func append(_ progress: LibraryScanProgress) { events.append(progress) }
}

private actor ParallelTestMetadata: TrackMetadataProviding {
    let slow: Bool
    private(set) var active = 0
    private(set) var peak = 0
    private var waiter: CheckedContinuation<Void, Never>?
    init(slow: Bool = false) { self.slow = slow }
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        active += 1
        peak = max(peak, active)
        if active == 4 { waiter?.resume(); waiter = nil }
        defer { active -= 1 }
        try await Task.sleep(for: slow ? .seconds(10) : .milliseconds(track.relativePath == "sample-0.flac" ? 60 : 20))
        return TrackMetadata(title: track.relativePath)
    }
    func waitForFourWorkers() async {
        if active >= 4 { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

private struct IndexLegacyBookmark: FolderBookmarkStoring {
    var fails = false
    func load() throws -> Data? { if fails { throw CocoaError(.fileReadNoPermission) }; return Data([7]) }
    func save(_ data: Data) throws { XCTFail("Indexed service must not write legacy bookmark file") }
}

private actor IndexTestScanner: FolderScanning {
    var paths = ["one.flac", "two.flac"]
    var skipped = 0
    var fails = false
    private(set) var calls = 0
    init(paths: [String] = ["one.flac", "two.flac"], skipped: Int = 0, fails: Bool = false) { self.paths = paths; self.skipped = skipped; self.fails = fails }
    func scan(_ url: URL) async throws -> FolderScanResult {
        calls += 1
        if fails { throw LibraryFolderError.folderUnavailable }
        return FolderScanResult(audioCount: paths.count, skippedItemCount: skipped, tracks: paths.map { LibraryTrack(relativePath: $0) })
    }
}

private struct IndexTestMetadata: TrackMetadataProviding {
    var failsAll = false
    var failFirst = false
    var cancelled = false
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        if cancelled { throw CancellationError() }
        if failsAll || (failFirst && track.relativePath == "one.flac") { throw PlaybackError.cannotDecode }
        return TrackMetadata(title: "标签 \(track.title)", artist: "测试艺术家", album: "测试专辑")
    }
}

private final class IndexTestAccess: FolderAccessProviding, @unchecked Sendable {
    let root: URL
    let stale: Bool
    let allowsAccess: Bool
    private let lock = NSLock()
    private var stopsCount = 0
    var stops: Int { lock.withLock { stopsCount } }
    init(root: URL, stale: Bool = false, allowsAccess: Bool = true) { self.root = root; self.stale = stale; self.allowsAccess = allowsAccess }
    func createBookmark(for url: URL) throws -> Data { Data([9]) }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { ResolvedFolder(url: root, isStale: stale) }
    func startAccess(to url: URL) -> Bool { allowsAccess }
    func stopAccess(to url: URL) { lock.withLock { stopsCount += 1 } }
}
