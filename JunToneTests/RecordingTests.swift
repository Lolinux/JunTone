import SQLite3
import XCTest
@testable import JunTone

@MainActor
final class RecordingTests: XCTestCase {
    private let sample = RecordingContext(title: "潮汐来信 (feat. 歌手乙)", artist: "序岸", album: "海面留声",
                                          year: nil, artwork: nil, duration: 227, revision: "1", supplement: nil)
    private static let response = Data(#"""
    {"recordings":[
     {"id":"00000000-0000-4000-8000-000000000001","title":"潮汐來信","length":227100,
      "artist-credit":[{"name":"序岸"}],"releases":[
        {"title":"潮汐来信","date":"2020-05-01","status":"Official","release-group":{"id":"00000000-0000-4000-8000-000000000011","title":"潮汐来信"}},
        {"title":"海面留声","date":"2026","status":"Official","release-group":{"id":"00000000-0000-4000-8000-000000000012","title":"海面留聲"}},
        {"title":"海面留声","date":"2024-03","status":"Official","release-group":{"id":"00000000-0000-4000-8000-000000000012","title":"海面留聲"}},
        {"title":"海面留声","date":"2000","status":"Bootleg","release-group":{"id":"00000000-0000-4000-8000-000000000012","title":"海面留聲"}}]},
     {"id":"00000000-0000-4000-8000-000000000002","title":"潮汐来信","length":260000,
      "artist-credit":[{"name":"另一个人"}],"releases":[
        {"title":"同名","status":"Official","release-group":{"id":"00000000-0000-4000-8000-000000000013","title":"同名"}}]},
     {"id":"00000000-0000-4000-8000-000000000003","title":"潮汐来信","video":true,"releases":[
        {"title":"MV","status":"Official","release-group":{"id":"00000000-0000-4000-8000-000000000014","title":"MV"}}]}
    ]}
    """#.utf8)

    func testDatesAreGroupedPerRecordingAndEdition() throws {
        let list = try RecordingMatch.parse(Self.response, for: sample)
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(list.first?.year, 2024)
        XCTAssertEqual(list.first?.warnings, [])
        XCTAssertEqual(list[1].year, 2020)
        XCTAssertEqual(list[1].warnings, ["专辑不同"])
        XCTAssertNil(list.last?.year)
        XCTAssertTrue(list[2].warnings.contains("艺术家不同"))
        XCTAssertTrue(list[2].warnings.contains("时长相差 33 秒"))
        XCTAssertTrue(try RecordingMatch.parse(Data(#"{"recordings":[]}"#.utf8), for: sample).isEmpty)
    }

    func testCloseDurationStillShowsDifferenceAndConflictsClearSuggestions() throws {
        let local = RecordingContext(title: sample.title, artist: sample.artist, album: sample.album,
                                     year: nil, artwork: nil, duration: 229, revision: "1", supplement: nil)
        let matches = try RecordingMatch.parse(Self.response, for: local)
        let best = try XCTUnwrap(matches.first)
        XCTAssertTrue(best.comparisonHint.contains("时长相差 2 秒"))
        let first = RecordingSelection.suggested(for: best, context: local, hasCover: false)
        XCTAssertTrue(first.year)
        XCTAssertFalse(first.album)
        XCTAssertFalse(first.artwork)
        XCTAssertEqual(RecordingSelection.suggested(for: best, context: local, hasCover: true).count, 2)
        for other in matches.dropFirst() {
            XCTAssertEqual(RecordingSelection.suggested(for: other, context: local, hasCover: true).count, 0)
        }
    }

    func testBusyServiceRetriesAndPreservesPlusInSearch() async throws {
        let counter = Counter()
        let response = Self.response
        let service = RecordingService { request in
            await counter.add()
            let first = await counter.value == 1
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(url.absoluteString.contains("A%2BB"))
            return (response, HTTPURLResponse(url: url, statusCode: first ? 503 : 200,
                                              httpVersion: nil, headerFields: ["Retry-After": "1"])!)
        }
        let matches = try await service.search("A+B", artist: "", context: sample,
                                               preferences: RecordingPreferences(enabled: true))
        XCTAssertEqual(matches.count, 3)
        let count = await counter.value
        XCTAssertEqual(count, 2)
    }

    func testSelectionOnlyAppliesCheckedValues() throws {
        let match = try XCTUnwrap(RecordingMatch.parse(Self.response, for: sample).first)
        let old = SongSupplement(album: "原专辑", artwork: Data([2]))
        let result = RecordingSelection(year: true).merging(match, artwork: Data([3]), into: old)
        XCTAssertEqual(result, SongSupplement(album: "原专辑", year: 2024, artwork: Data([2])))
        let next = RecordingSelection(artwork: true).merging(match, artwork: Data([4]), into: result)
        XCTAssertEqual(next, SongSupplement(album: "原专辑", year: 2024, artwork: Data([4])))
    }

    func testPreferencesAndQuery() throws {
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let model = RecordingSettings(defaults: defaults)
        XCTAssertFalse(model.value.enabled)
        model.value.music = "https://example.org/prefix"
        model.value.covers = "http://127.0.0.1:8090"
        XCTAssertEqual(RecordingSettings(defaults: defaults).value, model.value)
        XCTAssertNotNil(RecordingPreferences.endpoint(model.value.covers))
        for address in ["https://user:pass@example.org","http://example.org","file:///tmp","https://example.org?x=1"] {
            XCTAssertNil(RecordingPreferences.endpoint(address))
        }
        let query = try RecordingText.query(title: sample.title, artist: "序岸,歌手乙")
        XCTAssertTrue(query.contains("潮汐來信"))
        XCTAssertFalse(query.contains("feat"))
        XCTAssertFalse(query.contains("歌手乙"))
        XCTAssertThrowsError(try RecordingText.query(title: "  ", artist: ""))
        XCTAssertTrue(try RecordingText.query(title: #"a"b"#, artist: "").contains(#"a\"b"#))
    }

    func testOptInCacheAndCustomServiceIsolation() async throws {
        let response = Self.response
        let counter = Counter()
        let service = RecordingService { request in
            await counter.add()
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/prefix/ws/2/recording")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "User-Agent"))
            return (response, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        var prefs = RecordingPreferences(music: "https://first.example.org/prefix")
        do {
            _ = try await service.search("潮汐来信", artist: "序岸", context: sample, preferences: prefs)
            XCTFail("Unexpected network access")
        } catch { XCTAssertEqual(error as? RecordingError, .disabled) }
        prefs.enabled = true
        for _ in 0..<2 {
            let result = try await service.search("潮汐来信", artist: "序岸", context: sample, preferences: prefs)
            XCTAssertEqual(result.count, 3)
        }
        prefs.music = "https://second.example.org/prefix"
        _ = try await service.search("潮汐来信", artist: "序岸", context: sample, preferences: prefs)
        let count = await counter.value
        XCTAssertEqual(count, 2)
    }

    func testCoverFailureDoesNotReturnInvalidImage() async throws {
        for status in [200, 404, 429] {
            let service = RecordingService { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, "images.example.org")
                XCTAssertTrue(url.path.hasSuffix("/front-250"))
                return (Data([0]), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            do {
                _ = try await service.artwork(UUID(), preferences: RecordingPreferences(enabled: true, covers: "https://images.example.org"))
                XCTFail("Unexpected image")
            } catch {
                XCTAssertEqual(error as? RecordingError, status == 404 ? .noArtwork : status == 429 ? .busy : .invalid)
            }
        }
    }

    func testMigrationRescanSearchAndRestore() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Library.sqlite")
        let index = SQLiteLibraryIndex(fileURL: url)
        let raw = indexFixture()
        _ = try await index.replace(raw)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER invalidate_song_supplement; DROP TABLE song_supplements; PRAGMA user_version=11", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let before = try await index.librarySnapshot()
        let track = try XCTUnwrap(before.tracks.first)
        let original = before.metadata[track.id]
        let rev = try XCTUnwrap(before.folders.first?.revision)
        let extra = SongSupplement(album: "海面留声", year: 2024, artwork: Data([9,8]))
        let (next, updated) = try await index.saveSupplement(extra, track: track, revision: rev)
        XCTAssertEqual(updated.album, extra.album)
        XCTAssertEqual(updated.artwork, extra.artwork)
        do {
            _ = try await index.saveSupplement(nil, track: track, revision: rev)
            XCTFail("Stale edit")
        } catch { XCTAssertEqual(error as? LibraryIndexError, .staleIndex) }
        let cold = SQLiteLibraryIndex(fileURL: url)
        let loaded = try await cold.load()
        XCTAssertEqual(loaded?.indexedMetadata?[track.relativePath], original)
        _ = try await cold.update(raw, reusing: Set(raw.scan.tracks.map(\.id)), expectedRevision: next)
        let after = try await cold.librarySnapshot()
        XCTAssertEqual(after.metadata[track.id], updated)
        for query in ["海面留声", "hmls", "haimianliusheng"] {
            let result = try await cold.searchLibrary(query, revision: after.revision)
            XCTAssertEqual(result, [track])
        }
        let old = try await cold.searchLibrary("只在专辑字段", revision: after.revision)
        XCTAssertTrue(old.isEmpty)
        let (_, restored) = try await cold.saveSupplement(nil, track: track, revision: after.folders[0].revision)
        XCTAssertEqual(restored, original)
        let final = try await cold.librarySnapshot()
        XCTAssertEqual(final.metadata, before.metadata)
        let found = try await cold.searchLibrary("只在专辑字段", revision: final.revision)
        XCTAssertEqual(found, [track])
    }

    func testReplacementFileDoesNotInheritOldDetails() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "Library.sqlite"))
        var raw = indexFixture(paths: ["one.flac"])
        _ = try await index.replace(raw)
        let before = try await index.librarySnapshot()
        let track = before.tracks[0]
        let (next, _) = try await index.saveSupplement(SongSupplement(year: 2024), track: track, revision: before.folders[0].revision)
        raw.indexedMetadata?[track.relativePath] = TrackMetadata(title: "另一首歌")
        _ = try await index.update(raw, reusing: [], expectedRevision: next)
        let after = try await index.librarySnapshot()
        XCTAssertNil(after.metadata[track.id]?.supplement)
    }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}
