import SQLite3
import XCTest
@testable import JunTone

final class SQLiteLibraryIndexTests: XCTestCase {
    private func databaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "Library.sqlite")
    }

    func testSnapshotSurvivesNewRepositoryInstance() async throws {
        let url = try databaseURL()
        let index = SQLiteLibraryIndex(fileURL: url)
        let empty = try await index.load()
        XCTAssertNil(empty)
        let input = indexFixture()
        let saved = try await index.replace(input)
        let restored = try requireIndexed(try await SQLiteLibraryIndex(fileURL: url).load())
        XCTAssertEqual(restored.name, input.name)
        XCTAssertEqual(restored.bookmarkData, input.bookmarkData)
        XCTAssertEqual(restored.scan.tracks, input.scan.tracks)
        XCTAssertEqual(restored.indexedMetadata, input.indexedMetadata)
        XCTAssertEqual(restored.indexRevision, saved.indexRevision)
        XCTAssertTrue(restored.restoredFromIndex)
    }

    func testTitleArtistLiteralAndFallbackSearch() async throws {
        let index = SQLiteLibraryIndex(fileURL: try databaseURL())
        let saved = try await index.replace(indexFixture())
        let revision = try XCTUnwrap(saved.indexRevision)
        let cases: [(String, [String])] = [
            ("第一", ["one.flac"]), ("歌手甲", ["one.flac"]),
            (" sAmPle s ", ["two.flac"]), ("%", ["three.flac"]),
            ("_", ["three.flac"]), ("'", ["three.flac"]),
            ("回退", ["中文 空格/回退.flac"]),
            ("未知艺术家", ["two.flac", "中文 空格/回退.flac"]),
            ("' OR 1=1 --", []), ("只在专辑字段", [])
        ]
        for (query, expected) in cases {
            let found = try await index.search(query, revision: revision)
            XCTAssertEqual(found.map(\.relativePath), expected, "Query: \(query)")
        }
        let all = try await index.search("", revision: revision)
        XCTAssertEqual(all.count, 4)
    }

    func testReplacingIndexRemovesDeletedTracksAndRejectsOldSearchContext() async throws {
        let index = SQLiteLibraryIndex(fileURL: try databaseURL())
        let original = try await index.replace(indexFixture())
        var updated = indexFixture(paths: ["one.flac"])
        updated.indexedMetadata = ["one.flac": TrackMetadata(title: "更新标题")]
        let saved = try await index.replace(updated)
        let restored = try requireIndexed(try await index.load())
        XCTAssertEqual(restored.scan.flacCount, 1)
        XCTAssertEqual(restored.indexedMetadata?["one.flac"]?.title, "更新标题")
        let old = try await index.search("", revision: XCTUnwrap(original.indexRevision))
        XCTAssertTrue(old.isEmpty)
        let current = try await index.search("更新", revision: XCTUnwrap(saved.indexRevision))
        XCTAssertEqual(current.map(\.relativePath), ["one.flac"])
    }

    func testDuplicateFailureRollsBackRootAndTrackReplacement() async throws {
        let index = SQLiteLibraryIndex(fileURL: try databaseURL())
        let original = try await index.replace(indexFixture())
        var duplicate = indexFixture(paths: ["one.flac", "one.flac"])
        duplicate.name = "must not be saved"
        do { _ = try await index.replace(duplicate); XCTFail("Duplicate paths must not be accepted") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .databaseUnavailable) }
        let restored = try requireIndexed(try await index.load())
        XCTAssertEqual(restored.name, original.name)
        XCTAssertEqual(restored.indexRevision, original.indexRevision)
        XCTAssertEqual(restored.scan.tracks, original.scan.tracks)
    }

    func testCancellationDoesNotReplaceSavedIndex() async throws {
        let index = SQLiteLibraryIndex(fileURL: try databaseURL())
        let original = try await index.replace(indexFixture())
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await index.replace(indexFixture(paths: ["replacement.flac"]))
        }
        do { _ = try await operation.value; XCTFail("Cancelled update must not commit") }
        catch { XCTAssertTrue(error is CancellationError) }
        let restored = try requireIndexed(try await index.load())
        XCTAssertEqual(restored.indexRevision, original.indexRevision)
    }

    func testInvalidRelativePathDoesNotReplaceSavedIndex() async throws {
        let index = SQLiteLibraryIndex(fileURL: try databaseURL())
        let original = try await index.replace(indexFixture())
        do { _ = try await index.replace(indexFixture(paths: ["../outside.flac"])); XCTFail("Unsafe path") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .invalidRecord) }
        let restored = try requireIndexed(try await index.load())
        XCTAssertEqual(restored.indexRevision, original.indexRevision)
    }

    func testNewerSchemaIsNotDowngraded() async throws {
        let url = try databaseURL()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA user_version=99", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        do { _ = try await SQLiteLibraryIndex(fileURL: url).load(); XCTFail("Newer schema must be preserved") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .unsupportedVersion) }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 99)
        sqlite3_finalize(statement); sqlite3_close(db)
    }

    func testCorruptDatabaseIsReportedWithoutDeletingFile() async throws {
        let url = try databaseURL()
        let data = Data("not a SQLite database".utf8)
        try data.write(to: url)
        do { _ = try await SQLiteLibraryIndex(fileURL: url).load(); XCTFail("Corrupt database") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .databaseUnavailable) }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}

func indexFixture(paths: [String] = ["one.flac", "two.flac", "three.flac", "中文 空格/回退.flac"]) -> LibraryFolderSummary {
    let values: [String: TrackMetadata] = [
        "one.flac": TrackMetadata(title: "第一首", artist: "歌手甲", album: "只在专辑字段", artwork: Data([1, 2, 3])),
        "two.flac": TrackMetadata(title: "Sample SONG"),
        "three.flac": TrackMetadata(title: "50%_ O'Neil", artist: "Mix"),
        "中文 空格/回退.flac": TrackMetadata(hasReadWarning: true)
    ]
    return LibraryFolderSummary(name: "测试目录", scan: FolderScanResult(flacCount: paths.count, skippedItemCount: 0, tracks: paths.map { LibraryTrack(relativePath: $0) }), bookmarkData: Data([7]), indexedMetadata: values)
}

func requireIndexed(_ value: LibraryFolderSummary?, file: StaticString = #filePath, line: UInt = #line) throws -> LibraryFolderSummary {
    try XCTUnwrap(value, file: file, line: line)
}
