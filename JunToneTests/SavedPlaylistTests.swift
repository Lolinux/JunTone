import SQLite3
import XCTest
@testable import JunTone

final class SavedPlaylistTests: XCTestCase {
    private func database() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appending(path: "Library.sqlite")
    }
    private func fixture() async throws -> (SQLiteLibraryIndex, MusicLibrarySnapshot) {
        let index = SQLiteLibraryIndex(fileURL: try database())
        _ = try await index.replace(indexFixture(paths: ["a.flac", "b.flac", "c.flac", "d.flac"]))
        return (index, try await index.librarySnapshot())
    }
    private func created(_ index: SQLiteLibraryIndex, name: String = "通勤") async throws -> SavedPlaylist {
        let saved = try await index.editPlaylist(.create(id: UUID().uuidString, name: name))
        return try XCTUnwrap(saved.last)
    }
    private func sql(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    func testM3U8DecodesRelativeAbsoluteAndForeignReferencesWithoutOpeningThem() throws {
        let base = URL(fileURLWithPath: "/test/播放列表", isDirectory: true)
        let text = "\u{feff}#EXTM3U\r\n#EXTINF:-1,带逗号,的标题\r\n./# 中文.flac\r\nfile:///test/Other%20Music/a.flac\r\nC:\\Music\\old.flac\r\nhttps://example.invalid/audio.flac\r\n"
        let entries = try PlaylistM3U8.decode(Data(text.utf8), relativeTo: base)
        XCTAssertEqual(entries.map(\.path), ["/test/播放列表/# 中文.flac", "/test/Other Music/a.flac", "C:\\Music\\old.flac", "https://example.invalid/audio.flac"])
        XCTAssertEqual(entries[0].title, "带逗号,的标题")
        XCTAssertThrowsError(try PlaylistM3U8.decode(Data("#EXTM3U\n#EXT-X-TARGETDURATION:5\nsegment.ts".utf8), relativeTo: base)) {
            XCTAssertEqual($0 as? PlaylistTransferError, .streamManifest)
        }
        XCTAssertThrowsError(try PlaylistM3U8.decode(Data([0xff]), relativeTo: base))
    }

    @MainActor
    func testHistoryMigratesFromV9KeepsRepeatedPlaysAndClearsBeforeLaterStarts() async throws {
        let url = try database()
        let index = SQLiteLibraryIndex(fileURL: url)
        _ = try await index.replace(indexFixture(paths: ["a.flac", "b.flac"]))
        let library = try await index.librarySnapshot()
        let list = try await index.editPlaylist(.create(id: "kept", name: "仍保留"))[0]
        let a = library.tracks[0], b = library.tracks[1]
        let saved = try await index.editPlaylist(.insert(id: list.id, revision: list.revision,
                                                         items: [PlaylistItem.capture(a, in: library)], at: nil))
        try sql(url, "DROP TABLE playback_history; ALTER TABLE tracks DROP COLUMN cue; PRAGMA user_version=9;")
        let migrated = SQLiteLibraryIndex(fileURL: url)
        let model = PlaybackHistoryModel(store: migrated)
        model.restoreIfNeeded()
        model.record(a, metadata: TrackMetadata(title: "首次"))
        model.record(b, metadata: TrackMetadata(title: "中间"))
        model.record(a, metadata: TrackMetadata(title: "重播"))
        await model.flush()
        XCTAssertTrue(model.isLoaded)
        XCTAssertEqual(model.entries.map(\.title), ["重播", "中间", "首次"])
        XCTAssertEqual(model.recent.map(\.title), ["重播", "中间"])
        let reopened = SQLiteLibraryIndex(fileURL: url)
        let restored = try await reopened.loadHistory()
        XCTAssertEqual(restored.map(\.id), model.entries.map(\.id))
        XCTAssertEqual(restored.map(\.track), [a, b, a])

        model.record(a, metadata: TrackMetadata(title: "清空之前"))
        model.clear()
        model.record(b, metadata: TrackMetadata(title: "清空之后"))
        await model.flush()
        XCTAssertFalse(model.isClearing)
        XCTAssertEqual(model.entries.map(\.title), ["清空之后"])
        model.clear()
        await model.flush()
        let empty = try await reopened.loadHistory()
        let stillSaved = try await reopened.loadPlaylists()
        let stillIndexed = try await reopened.librarySnapshot()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(model.recent.isEmpty)
        XCTAssertEqual(stillSaved, saved)
        XCTAssertEqual(stillIndexed, library)
    }

    func testM3U8RoundTripPreservesOrderAndRelinksMovedFileInPlace() async throws {
        let url = try database()
        let root = url.deletingLastPathComponent().appending(path: "音乐", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["首曲.flac", "# 中间.flac", "尾曲.flac"] {
            try MetadataTestFixtures.writeFLAC(to: root.appending(path: name), tags: ["TITLE": name])
        }
        let index = SQLiteLibraryIndex(fileURL: url)
        let access = MultiFolderAccess()
        let service = MusicLibraryService(index: index, access: access, metadata: TrackMetadataService(files: PlaybackFileAccess(access: access)))
        let library = try await service.perform(.add([root]), progress: nil, changed: nil).snapshot
        let paths = ["首曲.flac", "# 中间.flac", "尾曲.flac"]
        let items = try paths.map { name in
            PlaylistItem.capture(try XCTUnwrap(library.tracks.first { $0.relativePath == name }), in: library)
        }
        let original = try await created(index, name: "固定顺序")
        let lists = try await index.editPlaylist(.insert(id: original.id, revision: original.revision, items: items, at: nil))
        let exchange = PlaylistFileExchange()
        let exported = root.appending(path: "固定顺序.m3u8")
        try await exchange.write(lists[0], folders: library.folders, to: exported)
        XCTAssertTrue(try String(contentsOf: exported, encoding: .utf8).contains("./# 中间.flac"))
        let entries = try await exchange.read(exported)
        let imported = try await index.editPlaylist(.importM3U8(id: "import", name: original.name, entries: entries + [entries[0]]))
        XCTAssertEqual(imported[1].name, "固定顺序 (2)")
        XCTAssertEqual(imported[1].items.map(\.id), items.map(\.id))

        let moved = root.appending(path: "重命名.flac")
        try FileManager.default.moveItem(at: root.appending(path: paths[1]), to: moved)
        let scanned = try await service.perform(.update(nil), progress: nil, changed: nil).snapshot
        XCTAssertEqual(PlaylistRow.rows(imported[1], in: scanned).map(\.state), [.available, .missing, .available])

        let unresolved = try await index.editPlaylist(.importM3U8(id: "missing", name: "缺失", entries: entries))[2]
        XCTAssertEqual(PlaylistRow.rows(unresolved, in: scanned).map(\.state), [.available, .unlinked, .available])
        XCTAssertEqual(unresolved.items[1].pathHint, entries[1].path)
        let reencoded = try PlaylistM3U8.encode(unresolved, folders: scanned.folders, relativeTo: root)
        XCTAssertEqual(try PlaylistM3U8.decode(reencoded, relativeTo: root).map(\.path), entries.map(\.path))

        do {
            _ = try await index.editPlaylist(.relink(id: "missing", revision: unresolved.revision, item: unresolved.items[1].id, path: entries[0].path))
            XCTFail("Replacement already in the list")
        } catch { XCTAssertEqual(error as? PlaylistTransferError, .alreadyInList) }

        for list in [imported[1], unresolved] {
            _ = try await index.editPlaylist(.relink(id: list.id, revision: list.revision, item: list.items[1].id, path: moved.path))
        }
        let reopened = try await SQLiteLibraryIndex(fileURL: url).loadPlaylists()
        let expected = [paths[0], moved.lastPathComponent, paths[2]]
        XCTAssertEqual(reopened[1].items.map(\.track.relativePath), expected)
        XCTAssertEqual(reopened[2].items.map(\.track.relativePath), expected)
        XCTAssertEqual(reopened[0].items.map(\.track.relativePath), paths)
    }

    private let stripAlbumColumns = """
        ALTER TABLE tracks DROP COLUMN album_pinyin;
        ALTER TABLE tracks DROP COLUMN album_initials;
        ALTER TABLE tracks DROP COLUMN album_artist;
        ALTER TABLE tracks DROP COLUMN disc_number;
        ALTER TABLE tracks DROP COLUMN track_number;
        ALTER TABLE tracks DROP COLUMN album_tags_pending;
        """

    func testVersionSixMigrationKeepsPlaylistItemsAndExclusions() async throws {
        let (index, library) = try await fixture()
        let url = await index.fileURL
        let list = try await created(index)
        let beforeLists = try await index.editPlaylist(.insert(id: list.id, revision: list.revision,
            items: library.tracks.reversed().map { PlaylistItem.capture($0, in: library) }, at: nil))
        try await index.setExcluded([library.tracks[0]], excluded: true)
        var before = try await index.librarySnapshot()
        try sql(url, stripAlbumColumns + " ALTER TABLE playlist_items DROP COLUMN path_hint; ALTER TABLE playlist_items DROP COLUMN unlinked; DROP TABLE playback_history; ALTER TABLE tracks DROP COLUMN cue; PRAGMA user_version=6;")
        let reopened = SQLiteLibraryIndex(fileURL: url)
        let after = try await reopened.librarySnapshot()
        before.pendingAlbumTagCount = before.tracks.count
        XCTAssertEqual(after, before)
        let afterLists = try await reopened.loadPlaylists()
        XCTAssertEqual(afterLists, beforeLists)
        let catalog = try LibraryCatalog(after, source: nil)
        XCTAssertFalse(catalog.albums.contains { $0.tracks.contains(library.tracks[0].id) })
    }

    func testVersionFiveMigrationPreservesFullLibraryAndExclusions() async throws {
        let (index, library) = try await fixture()
        let url = await index.fileURL
        try await index.setExcluded([library.tracks[0]], excluded: true)
        var before = try await index.librarySnapshot()
        before.pendingAlbumTagCount = before.tracks.count
        try sql(url, stripAlbumColumns + " DROP TABLE playlist_items; DROP TABLE playlists; DROP TABLE playback_history; ALTER TABLE tracks DROP COLUMN cue; PRAGMA user_version=5")
        let reopened = SQLiteLibraryIndex(fileURL: url)
        let lists = try await reopened.loadPlaylists()
        let after = try await reopened.librarySnapshot()
        XCTAssertTrue(lists.isEmpty)
        XCTAssertEqual(after, before)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var row: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &row, nil), SQLITE_OK)
        defer { sqlite3_finalize(row) }
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(row, 0), 11)
    }

    func testFailedMigrationRollsBackBothNewSchemaAndOldLibrary() async throws {
        let (index, _) = try await fixture()
        let url = await index.fileURL
        var before = try await index.librarySnapshot()
        before.pendingAlbumTagCount = before.tracks.count
        try sql(url, stripAlbumColumns + " DROP TABLE playlists; DROP TABLE playback_history; ALTER TABLE tracks DROP COLUMN cue; PRAGMA user_version=5")
        do { _ = try await index.loadPlaylists(); XCTFail("Conflicting second table") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .databaseUnavailable) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        var row: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT (SELECT user_version FROM pragma_user_version), (SELECT count(*) FROM sqlite_master WHERE name='playlists')", -1, &row, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(row,0), 5)
        XCTAssertEqual(sqlite3_column_int(row,1), 0)
        sqlite3_finalize(row); sqlite3_close(db)
        try sql(url, "DROP TABLE playlist_items")
        let after = try await index.librarySnapshot()
        XCTAssertEqual(after, before)
    }

    func testCreateRenameDeleteAndReopenPreserveUnrelatedData() async throws {
        let (index, before) = try await fixture()
        let url = await index.fileURL
        let list = try await created(index)
        let first = try await index.editPlaylist(.rename(id: list.id, revision: list.revision, name: "  晚间 ' \" 音乐  "))
        XCTAssertEqual(first[0].name, "晚间 ' \" 音乐")
        XCTAssertNotEqual(first[0].revision, list.revision)
        let reopened = try await SQLiteLibraryIndex(fileURL: url).loadPlaylists()
        XCTAssertEqual(reopened, first)
        let deleted = try await index.editPlaylist(.delete(id: first[0].id, revision: first[0].revision))
        XCTAssertTrue(deleted.isEmpty)
        let after = try await index.librarySnapshot()
        XCTAssertEqual(after, before)
    }

    func testDeletingFilledListCascadesOnlyItsOwnItems() async throws {
        let (index, library) = try await fixture()
        let url = await index.fileURL
        let first = try await created(index, name: "one")
        let second = try await created(index, name: "two")
        let items = library.tracks.prefix(2).map { PlaylistItem.capture($0, in: library) }
        let a = try await index.editPlaylist(.insert(id: first.id, revision: first.revision, items: items, at: nil)).first { $0.id == first.id }!
        let b = try await index.editPlaylist(.insert(id: second.id, revision: second.revision, items: items, at: nil)).first { $0.id == second.id }!
        let saved = try await index.editPlaylist(.delete(id: a.id, revision: a.revision))
        XCTAssertEqual(saved, [b])
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var row: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT count(*) FROM playlist_items", -1, &row, nil), SQLITE_OK)
        defer { sqlite3_finalize(row) }
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(row,0), 2)
    }

    func testNamesRejectEmptyTooLongNulAndDuplicateWhileAllowingSelfRename() async throws {
        let (index, _) = try await fixture()
        let list = try await created(index, name: "Music")
        for name in [" ", String(repeating: "歌", count: 101), "a\0b", "a\nb"] {
            do { _ = try await index.editPlaylist(.create(id: UUID().uuidString, name: name)); XCTFail(name) }
            catch { XCTAssertEqual(error as? PlaylistError, .invalidName) }
        }
        do { _ = try await index.editPlaylist(.create(id: UUID().uuidString, name: " music ")); XCTFail("duplicate") }
        catch { XCTAssertEqual(error as? PlaylistError, .duplicateName) }
        let unchanged = try await index.editPlaylist(.rename(id: list.id, revision: list.revision, name: "Music"))
        XCTAssertEqual(unchanged, [list])
    }

    func testAppendDeduplicatesAndInsertsAtGapWithStableCrossSourceIdentity() async throws {
        let (index, library) = try await fixture()
        let url = await index.fileURL
        let second = SQLiteLibraryIndex(fileURL: url, sourceID: "second")
        _ = try await second.replace(indexFixture(paths: ["a.flac"]))
        let full = try await index.librarySnapshot()
        let list = try await created(index)
        let items = library.tracks.prefix(2).map { PlaylistItem.capture($0, in: full) }
        let one = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: items + items, at: nil))[0]
        XCTAssertEqual(one.items, items)
        let other = try XCTUnwrap(full.tracks.first { $0.sourceID == "second" })
        let two = try await index.editPlaylist(.insert(id: list.id, revision: one.revision, items: [PlaylistItem.capture(other, in: full)], at: 1))[0]
        XCTAssertEqual(two.items.map(\.id), [items[0].id, other.id, items[1].id])
        let duplicate = try await index.editPlaylist(.insert(id: list.id, revision: two.revision, items: items, at: nil))[0]
        XCTAssertEqual(duplicate, two)
        let reopened = try await SQLiteLibraryIndex(fileURL: url).loadPlaylists()
        XCTAssertEqual(reopened, [two])
    }

    func testReorderAndBatchRemovePersistWithNoLibraryMutation() async throws {
        let (index, library) = try await fixture()
        let url = await index.fileURL
        let list = try await created(index)
        let filled = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: library.tracks.map { PlaylistItem.capture($0, in: library) }, at: nil))[0]
        let order = [filled.items[2].id, filled.items[0].id, filled.items[3].id, filled.items[1].id]
        let moved = try await index.editPlaylist(.reorder(id: list.id, revision: filled.revision, order: order))[0]
        let remaining = try await index.editPlaylist(.remove(id: list.id, revision: moved.revision, items: [order[0],order[2]]))[0]
        XCTAssertEqual(remaining.items.map(\.id), [order[1],order[3]])
        let reopened = try await SQLiteLibraryIndex(fileURL: url).loadPlaylists()
        XCTAssertEqual(reopened, [remaining])
        let after = try await index.librarySnapshot()
        XCTAssertEqual(after, library)
    }

    func testInvalidInsertAndOrderRollbackWholeOperation() async throws {
        let (index, library) = try await fixture()
        let list = try await created(index)
        let item = PlaylistItem.capture(library.tracks[0], in: library)
        let bad = PlaylistItem(track: LibraryTrack(relativePath: "../bad.flac", sourceID: "primary"), title: nil, artist: nil, album: nil, sourceName: "test")
        for edit in [PlaylistEdit.insert(id: list.id, revision: list.revision, items: [item,bad], at: nil),
                     .insert(id: list.id, revision: list.revision, items: [item], at: 99),
                     .reorder(id: list.id, revision: list.revision, order: [item.id])] {
            do { _ = try await index.editPlaylist(edit); XCTFail("invalid edit") } catch {}
            let saved = try await index.loadPlaylists()
            XCTAssertEqual(saved, [list])
        }
    }

    func testStaleEditsCannotOverwriteOrDeleteLatestList() async throws {
        let (index, library) = try await fixture()
        let list = try await created(index)
        let latest = try await index.editPlaylist(.rename(id: list.id, revision: list.revision, name: "新版"))
        let edits: [PlaylistEdit] = [.delete(id: list.id, revision: list.revision), .rename(id: list.id, revision: list.revision, name: "旧版"),
            .insert(id: list.id, revision: list.revision, items: [PlaylistItem.capture(library.tracks[0], in: library)], at: nil),
            .remove(id: list.id, revision: list.revision, items: []), .reorder(id: list.id, revision: list.revision, order: [])]
        for edit in edits {
            do { _ = try await index.editPlaylist(edit); XCTFail("stale edit") }
            catch { XCTAssertEqual(error as? PlaylistError, .stale) }
        }
        let saved = try await index.loadPlaylists()
        XCTAssertEqual(saved, latest)
    }

    func testRescanExclusionAndSourceRemovalKeepSavedItemsAndFallbackLabels() async throws {
        let (index, library) = try await fixture()
        let list = try await created(index)
        let items = library.tracks.map { PlaylistItem.capture($0, in: library) }
        let filled = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: items, at: nil))[0]
        try await index.setExcluded([library.tracks[0]], excluded: true)
        var current = try await index.librarySnapshot()
        XCTAssertEqual(PlaylistRow.rows(filled, in: current)[0].state, .excluded)
        _ = try await index.replace(indexFixture(paths: ["a.flac"]))
        current = try await index.librarySnapshot()
        XCTAssertEqual(PlaylistRow.rows(filled, in: current)[1].state, .missing)
        try await index.removeFolder("primary")
        let saved = try await index.loadPlaylists()
        XCTAssertEqual(saved, [filled])
        let removed = try await index.librarySnapshot()
        let rows = PlaylistRow.rows(filled, in: removed)
        XCTAssertTrue(rows.allSatisfy { $0.state == .sourceRemoved })
        XCTAssertEqual(rows[0].metadata.title, items[0].title)
    }

    func testExcludedOrMissingTracksCannotBeNewlyInserted() async throws {
        let (index, library) = try await fixture()
        let list = try await created(index)
        try await index.setExcluded([library.tracks[0]], excluded: true)
        do { _ = try await index.editPlaylist(.insert(id: list.id, revision: list.revision, items: [PlaylistItem.capture(library.tracks[0], in: library)], at: nil)); XCTFail("excluded") }
        catch { XCTAssertEqual(error as? PlaylistError, .invalidItems) }
        let saved = try await index.loadPlaylists()
        XCTAssertEqual(saved, [list])
    }

    func testCancelledEditDoesNotChangeSavedRevision() async throws {
        let (index, _) = try await fixture()
        let list = try await created(index)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await index.editPlaylist(.delete(id: list.id, revision: list.revision))
        }
        do { _ = try await task.value; XCTFail("cancelled edit") }
        catch { XCTAssertTrue(error is CancellationError) }
        let saved = try await index.loadPlaylists()
        XCTAssertEqual(saved, [list])
    }

    func testNoncontiguousMovesUseOriginalInsertionBoundaryAndPreserveRelativeOrder() {
        let items = (0..<5).map { PlaylistItem(track: LibraryTrack(relativePath: "\($0).flac", sourceID: "a"), title: nil, artist: nil, album: nil, sourceName: "a") }
        let list = SavedPlaylist(id: "p", name: "p", revision: "r", items: items)
        XCTAssertEqual(list.moving([items[1].id,items[3].id], to: 5), [items[0].id,items[2].id,items[4].id,items[1].id,items[3].id])
        XCTAssertNil(list.moving([items[1].id], to: 2))
        XCTAssertNil(list.moving([], to: 0))
        XCTAssertNil(list.moving(["unknown"], to: 0))
        XCTAssertNil(list.moving([items[0].id], to: -1))
    }

    func testOfflineAndAuthorizationTransitionsKeepOrderAndOnlySkipUnplayableRows() {
        let tracks = ["a.flac","b.flac"].map { LibraryTrack(relativePath: $0, sourceID: $0) }
        var library = MusicLibrarySnapshot(folders: tracks.map { MusicFolder(id: $0.sourceID!, name: "来源", bookmark: Data([1]), revision: "r", location: "", state: .available, trackCount: 1) }, tracks: tracks)
        let list = SavedPlaylist(id: "p", name: "p", revision: "r", items: tracks.map { PlaylistItem.capture($0, in: library) })
        library.folders[0].state = .offline
        var rows = PlaylistRow.rows(list, in: library)
        XCTAssertEqual(rows.map(\.id), tracks.map(\.id))
        XCTAssertEqual(rows[0].state, .offline)
        XCTAssertNil(PlaylistRow.playbackTracks(rows, startingAt: tracks[0].id))
        XCTAssertEqual(PlaylistRow.playbackTracks(rows, startingAt: tracks[1].id), [tracks[1]])
        library.folders[0].state = .needsAuthorization
        XCTAssertEqual(PlaylistRow.rows(list, in: library)[0].state, .needsAuthorization)
        library.folders[0].state = .available
        rows = PlaylistRow.rows(list, in: library)
        XCTAssertEqual(PlaylistRow.playbackTracks(rows, startingAt: tracks[0].id), tracks)
    }
}
