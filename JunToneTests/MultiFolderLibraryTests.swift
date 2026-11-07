import SQLite3
import XCTest
@testable import JunTone

final class MultiFolderLibraryTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }
    private func song(_ root: URL, title: String, name: String = "same.flac") throws {
        try MetadataTestFixtures.writeFLAC(to: root.appending(path: name), tags: ["TITLE": title, "ARTIST": "测试歌手"])
    }
    private func service(_ index: SQLiteLibraryIndex, access: MultiFolderAccess, reader: MultiFolderReader = MultiFolderReader(), volumes: any MountedVolumesProviding = TestVolumes()) -> MusicLibraryService {
        MusicLibraryService(index: index, access: access, metadata: TrackMetadataService(files: PlaybackFileAccess(access: access), reader: reader), legacy: EmptyMultiLegacy(), volumes: volumes)
    }

    func testSameRelativePathsStayDistinctAcrossRootsSearchAndIncrementalUpdates() async throws {
        let a = try directory(), b = try directory(), storage = try directory()
        try song(a, title: "测试甲"); try song(b, title: "测试乙")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess(), reader = MultiFolderReader()
        let service = service(index, access: access, reader: reader)
        let added = try await service.perform(.add([a,b]), progress: nil, changed: nil)
        XCTAssertTrue(added.issues.isEmpty)
        XCTAssertEqual(added.snapshot.folders.count, 2)
        XCTAssertEqual(Set(added.snapshot.tracks.map(\.id)).count, 2)
        XCTAssertEqual(Set(added.snapshot.metadata.values.compactMap(\.title)), ["测试甲", "测试乙"])
        let found = try await index.searchLibrary("cs", revision: added.snapshot.revision)
        XCTAssertEqual(Set(found.map(\.id)), Set(added.snapshot.tracks.map(\.id)))
        let folderA = try XCTUnwrap(added.snapshot.folders.first { $0.location == a.path })
        let folderB = try XCTUnwrap(added.snapshot.folders.first { $0.location == b.path })
        let unchanged = try await service.perform(.update(nil), progress: nil, changed: nil)
        XCTAssertEqual(unchanged.report?.readCount, 0)
        try song(a, title: "更新后的甲")
        let updated = try await service.perform(.update(folderA.id), progress: nil, changed: nil)
        XCTAssertEqual(updated.report?.refreshed, 1)
        XCTAssertEqual(updated.snapshot.folders.first { $0.id == folderB.id }?.revision, folderB.revision)
        XCTAssertEqual(updated.snapshot.metadata[LibraryTrack(relativePath: "same.flac", sourceID: folderB.id).id]?.title, "测试乙")
        let stale = try await index.searchLibrary("测试", revision: added.snapshot.revision)
        XCTAssertTrue(stale.isEmpty)
        let calls = await reader.calls
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(access.starts, access.stops)
    }

    func testMissingRootRetainsCachedSongsWhileOtherRootRemainsPlayable() async throws {
        let a = try directory(), b = try directory(), storage = try directory()
        try song(a, title: "保留甲"); try song(b, title: "正常乙")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess(), reader = MultiFolderReader()
        let service = service(index, access: access, reader: reader)
        let initial = try await service.perform(.add([a,b]), progress: nil, changed: nil)
        let moved = storage.appending(path: "temporarily-offline")
        try FileManager.default.moveItem(at: a, to: moved)
        defer { try? FileManager.default.moveItem(at: moved, to: a) }
        let checked = try await service.perform(.checkAvailability, progress: nil, changed: nil)
        XCTAssertEqual(checked.snapshot.folders.first { $0.location == a.path }?.state, .offline)
        XCTAssertEqual(checked.snapshot.folders.first { $0.location == b.path }?.state, .available)
        XCTAssertEqual(checked.snapshot.tracks, initial.snapshot.tracks)
        XCTAssertEqual(checked.snapshot.metadata, initial.snapshot.metadata)
        XCTAssertEqual(checked.snapshot.playbackBookmarks.count, 1)
        let updated = try await service.perform(.update(nil), progress: nil, changed: nil)
        XCTAssertTrue(updated.skippedUnavailable)
        XCTAssertEqual(updated.snapshot.tracks.count, 2)
        let calls = await reader.calls
        XCTAssertEqual(calls.count, 2)
    }

    func testUnmountedVolumeIsOfflineWithoutResolvingItsBookmark() async throws {
        let root = try directory(), storage = try directory()
        try song(root, title: "外置盘样本")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess()
        let online = service(index, access: access)
        let added = try await online.perform(.add([root]), progress: nil, changed: nil)
        let folder = try XCTUnwrap(added.snapshot.folders.first)
        XCTAssertNotNil(folder.volumeID)
        access.invalidate(folder.bookmark)
        let offline = service(index, access: access, volumes: TestVolumes(online: false))
        let restored = try await offline.perform(.restore, progress: nil, changed: nil)
        XCTAssertEqual(restored.snapshot.folders.first?.state, .offline)
        XCTAssertEqual(restored.snapshot.tracks.count, 1)
    }

    func testReauthorizationKeepsSourceIdentityAndFailurePreservesCachedData() async throws {
        let root = try directory(), storage = try directory()
        try song(root, title: "原来的歌曲")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess()
        let service = service(index, access: access)
        let initial = try await service.perform(.add([root]), progress: nil, changed: nil)
        let folder = try XCTUnwrap(initial.snapshot.folders.first)
        access.invalidate(folder.bookmark)
        let denied = try await service.perform(.checkAvailability, progress: nil, changed: nil)
        XCTAssertEqual(denied.snapshot.folders.first?.state, .needsAuthorization)
        do {
            _ = try await service.perform(.reauthorize(folder.id, storage.appending(path: "missing")), progress: nil, changed: nil)
            XCTFail("Missing replacement")
        } catch {}
        let retained = try await service.snapshot()
        XCTAssertEqual(retained.metadata, initial.snapshot.metadata)
        XCTAssertEqual(retained.folders.first?.bookmark, folder.bookmark)
        let renewed = try await service.perform(.reauthorize(folder.id, root), progress: nil, changed: nil)
        XCTAssertEqual(renewed.snapshot.folders.first?.id, folder.id)
        XCTAssertEqual(renewed.snapshot.folders.first?.state, .available)
        XCTAssertNotEqual(renewed.snapshot.folders.first?.bookmark, folder.bookmark)
        XCTAssertEqual(renewed.snapshot.tracks, initial.snapshot.tracks)
        XCTAssertEqual(renewed.snapshot.metadata, initial.snapshot.metadata)
        XCTAssertEqual(access.starts, access.stops)
    }

    func testDuplicatesAndParentChildOverlapsDoNotScanOrDuplicateSources() async throws {
        let root = try directory(), storage = try directory()
        let child = root.appending(path: "nested")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try song(child, title: "子目录歌曲")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let reader = MultiFolderReader()
        let service = service(index, access: MultiFolderAccess(), reader: reader)
        _ = try await service.perform(.add([root]), progress: nil, changed: nil)
        let result = try await service.perform(.add([root, child, root.deletingLastPathComponent()]), progress: nil, changed: nil)
        XCTAssertEqual(result.issues.count, 3)
        XCTAssertEqual(result.snapshot.folders.count, 1)
        XCTAssertEqual(result.snapshot.tracks.count, 1)
        let calls = await reader.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testRemovingSourceCascadesOnlyItsIndexAndNeverDeletesMusicOrReimportsLegacy() async throws {
        let root = try directory(), storage = try directory()
        try song(root, title: "保留原文件")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess()
        let service = service(index, access: access)
        let added = try await service.perform(.add([root]), progress: nil, changed: nil)
        let id = try XCTUnwrap(added.snapshot.folders.first?.id)
        let removed = try await service.perform(.remove(id), progress: nil, changed: nil)
        XCTAssertTrue(removed.snapshot.folders.isEmpty)
        XCTAssertTrue(removed.snapshot.tracks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appending(path: "same.flac").path))
        let restored = try await service.perform(.restore, progress: nil, changed: nil)
        XCTAssertTrue(restored.snapshot.folders.isEmpty)
        let needsLegacy = try await index.needsLegacyImport()
        XCTAssertFalse(needsLegacy)
    }

    func testBatchCancellationKeepsCompletedFolderAndBalancesAllScopes() async throws {
        let a = try directory(), b = try directory(), storage = try directory()
        try song(a, title: "完成的歌曲"); try song(b, title: "未完成的歌曲", name: "slow.flac")
        let index = SQLiteLibraryIndex(fileURL: storage.appending(path: "library.sqlite"))
        let access = MultiFolderAccess(), reader = MultiFolderReader(slow: true)
        let service = service(index, access: access, reader: reader)
        let task = Task { try await service.perform(.add([a,b]), progress: nil, changed: nil) }
        await reader.waitForSlow()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        let result = try await service.snapshot()
        XCTAssertEqual(result.folders.count, 1)
        XCTAssertEqual(result.metadata.values.first?.title, "完成的歌曲")
        XCTAssertEqual(access.starts, access.stops)
    }

    func testRemovingOneSourceCannotDeleteSameNamedTrackFromAnotherSource() async throws {
        let url = try directory().appending(path: "library.sqlite")
        let a = SQLiteLibraryIndex(fileURL: url, sourceID: "a")
        let b = SQLiteLibraryIndex(fileURL: url, sourceID: "b")
        _ = try await a.replace(indexFixture(paths: ["one.flac"]))
        _ = try await b.replace(indexFixture(paths: ["one.flac"]))
        try await a.removeFolder("a")
        let catalog = try await a.librarySnapshot()
        XCTAssertEqual(catalog.folders.map(\.id), ["b"])
        XCTAssertEqual(catalog.tracks.map(\.id), [LibraryTrack(relativePath: "one.flac", sourceID: "b").id])
        XCTAssertEqual(catalog.metadata.values.first?.title, "第一首")
    }

    func testExplicitRelocationCanClearPreviousVolumeIdentity() async throws {
        let url = try directory().appending(path: "library.sqlite")
        let original = SQLiteLibraryIndex(fileURL: url, sourceID: "a", location: "/old", volumeID: "old-volume")
        _ = try await original.replace(indexFixture(paths: ["one.flac"]))
        let relocated = SQLiteLibraryIndex(fileURL: url, sourceID: "a", location: "/new", volumeID: nil)
        _ = try await relocated.replace(indexFixture(paths: ["one.flac"]))
        let snapshot = try await relocated.librarySnapshot()
        XCTAssertNil(snapshot.folders.first?.volumeID)
        XCTAssertEqual(snapshot.folders.first?.location, "/new")
    }

    func testVersionThreeMigrationPreservesBookmarkMetadataFingerprintsAndSearchKeys() async throws {
        let url = try directory().appending(path: "library.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE library_root(id INTEGER PRIMARY KEY, name TEXT NOT NULL, bookmark BLOB NOT NULL, revision TEXT NOT NULL);
        INSERT INTO library_root VALUES(1,'legacy',X'07','legacy-revision');
        CREATE TABLE tracks(relative_path TEXT PRIMARY KEY,title TEXT,display_title TEXT NOT NULL,artist TEXT,album TEXT,artwork BLOB,warning INTEGER NOT NULL,position INTEGER NOT NULL,title_pinyin TEXT NOT NULL,title_initials TEXT NOT NULL,artist_pinyin TEXT NOT NULL,artist_initials TEXT NOT NULL,file_size INTEGER,modified_at REAL);
        INSERT INTO tracks VALUES('same.flac','保留标题','保留标题','歌手','专辑',X'010203',0,0,'keptkey','kk','gs','gs',123,456.5);
        PRAGMA user_version=3;
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let index = SQLiteLibraryIndex(fileURL: url)
        let restored = try requireIndexed(try await index.load())
        XCTAssertEqual(restored.bookmarkData, Data([7]))
        XCTAssertEqual(restored.indexRevision, "legacy-revision")
        XCTAssertEqual(restored.scan.fingerprints["same.flac"], LibraryFileFingerprint(size: 123, modified: 456.5))
        XCTAssertEqual(restored.indexedMetadata?["same.flac"]?.artwork, Data([1,2,3]))
        let catalog = try await index.librarySnapshot()
        XCTAssertEqual(catalog.folders.map(\.id), ["primary"])
        let found = try await index.searchLibrary("keptkey", revision: catalog.revision)
        XCTAssertEqual(found.map(\.id), ["primary|same.flac"])
    }
}

final class MultiFolderAccess: FolderAccessProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var locations: [Data: URL] = [:]
    private var invalid: Set<Data> = []
    private var startCount = 0, stopCount = 0
    var starts: Int { lock.withLock { startCount } }
    var stops: Int { lock.withLock { stopCount } }
    func invalidate(_ bookmark: Data) { lock.withLock { _ = invalid.insert(bookmark) } }
    func createBookmark(for url: URL) throws -> Data {
        lock.withLock { let data = Data(UUID().uuidString.utf8); locations[data] = url; return data }
    }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder {
        try lock.withLock {
            guard !invalid.contains(data), let url = locations[data] else { throw CocoaError(.fileReadNoPermission) }
            return ResolvedFolder(url: url, isStale: false)
        }
    }
    func startAccess(to url: URL) -> Bool { lock.withLock { startCount += 1 }; return true }
    func stopAccess(to url: URL) { lock.withLock { stopCount += 1 } }
}

private struct EmptyMultiLegacy: FolderBookmarkStoring {
    func load() throws -> Data? { XCTFail("A removed library must never be reimported from legacy data"); return nil }
    func save(_ data: Data) throws { XCTFail("Legacy store is read-only") }
}
private struct TestVolumes: MountedVolumesProviding {
    var online = true
    func contains(_ id: String) -> Bool { online }
}
private actor MultiFolderReader: TrackMetadataReading {
    private let native = NativeTrackMetadataReader()
    private let slow: Bool
    private var waiter: CheckedContinuation<Void, Never>?
    private var isSlow = false
    private(set) var calls: [String] = []
    init(slow: Bool = false) { self.slow = slow }
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata {
        calls.append(file.url.path)
        if slow && file.url.lastPathComponent == "slow.flac" {
            isSlow = true; waiter?.resume(); waiter = nil
            try await Task.sleep(for: .seconds(10))
        }
        return try await native.read(file)
    }
    func waitForSlow() async { if !isSlow { await withCheckedContinuation { waiter = $0 } } }
}
