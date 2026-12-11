import SQLite3
import XCTest
@testable import JunTone

final class LibraryInteractionTests: XCTestCase {
    private func database() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appending(path: "library.sqlite")
    }

    func testExclusionsAreSourceScopedAndSearchableOnlyInRecovery() async throws {
        let url = try database()
        let a = SQLiteLibraryIndex(fileURL: url, sourceID: "a")
        let b = SQLiteLibraryIndex(fileURL: url, sourceID: "b")
        _ = try await a.replace(indexFixture())
        _ = try await b.replace(indexFixture())
        let hidden = LibraryTrack(relativePath: "one.flac", sourceID: "a")
        let before = try await a.librarySnapshot()
        try await a.setExcluded([hidden], excluded: true)
        let after = try await a.librarySnapshot()
        XCTAssertEqual(after.tracks, before.tracks)
        XCTAssertEqual(after.metadata, before.metadata)
        XCTAssertEqual(after.excludedIDs, [hidden.id])
        XCTAssertEqual(after.summary?.scan.tracks.count, 7)
        XCTAssertEqual(after.summary(excluded: true)?.scan.tracks, [hidden])
        XCTAssertEqual(after.folders.map(\.trackCount), [3,4])
        let visible = try await a.searchLibrary("第一首", revision: after.revision)
        let recovery = try await a.searchLibrary("第一首", revision: after.revision, excludedOnly: true)
        XCTAssertEqual(visible.map(\.sourceID), ["b"])
        XCTAssertEqual(recovery, [hidden])
        let stale = try await a.searchLibrary("第一首", revision: before.revision)
        XCTAssertTrue(stale.isEmpty)
        XCTAssertEqual(after.folders[1].revision, before.folders[1].revision)
    }

    func testExclusionsSurviveReopenRefreshAndTemporarilyMissingPaths() async throws {
        let url = try database()
        let index = SQLiteLibraryIndex(fileURL: url)
        _ = try await index.replace(indexFixture())
        let hidden = LibraryTrack(relativePath: "one.flac", sourceID: "primary")
        try await index.setExcluded([hidden], excluded: true)
        // Scoped load must retain all tracks/fingerprints for incremental scans.
        let raw = try requireIndexed(try await index.load())
        XCTAssertEqual(raw.scan.tracks.count, 4)
        _ = try await index.update(raw, reusing: Set(raw.scan.tracks.map(\.id)), expectedRevision: try XCTUnwrap(raw.indexRevision))
        _ = try await index.replace(indexFixture(paths: []))
        _ = try await SQLiteLibraryIndex(fileURL: url).replace(indexFixture())
        let reopened = try await index.librarySnapshot()
        XCTAssertEqual(reopened.excludedIDs, [hidden.id])
        XCTAssertFalse(reopened.summary?.scan.tracks.contains(hidden) ?? true)
        try await index.setExcluded([hidden], excluded: false)
        let restored = try await SQLiteLibraryIndex(fileURL: url).librarySnapshot()
        XCTAssertTrue(restored.excludedIDs.isEmpty)
        XCTAssertEqual(restored.summary?.scan.tracks.count, 4)
    }

    func testBatchExclusionIsAtomicAndDuplicateRequestsDoNotChangeRevision() async throws {
        let index = SQLiteLibraryIndex(fileURL: try database())
        _ = try await index.replace(indexFixture())
        let before = try await index.librarySnapshot()
        do {
            try await index.setExcluded([before.tracks[0], LibraryTrack(relativePath: "../bad", sourceID: "primary")], excluded: true)
            XCTFail("Invalid path must roll back the whole batch")
        } catch { XCTAssertEqual(error as? LibraryIndexError, .invalidRecord) }
        let unchanged = try await index.librarySnapshot()
        XCTAssertEqual(unchanged, before)
        try await index.setExcluded(Array(before.tracks.prefix(2)), excluded: true)
        let hidden = try await index.librarySnapshot()
        try await index.setExcluded(Array(before.tracks.prefix(2)), excluded: true)
        let repeated = try await index.librarySnapshot()
        XCTAssertEqual(repeated, hidden)
    }

    func testRemovingSourceAlsoRemovesItsExclusions() async throws {
        let index = SQLiteLibraryIndex(fileURL: try database(), sourceID: "a")
        _ = try await index.replace(indexFixture())
        let before = try await index.librarySnapshot()
        try await index.setExcluded(before.tracks, excluded: true)
        try await index.removeFolder("a")
        let removed = try await index.librarySnapshot()
        XCTAssertTrue(removed.excludedIDs.isEmpty)
        _ = try await index.replace(indexFixture())
        let readded = try await index.librarySnapshot()
        XCTAssertEqual(readded.summary?.scan.tracks.count, 4)
    }

    func testVersionFourMigrationPreservesAllExistingSourceData() async throws {
        let url = try database()
        let index = SQLiteLibraryIndex(fileURL: url)
        _ = try await index.replace(indexFixture())
        var before = try await index.librarySnapshot()
        before.pendingAlbumTagCount = before.tracks.count
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            DROP TABLE playlist_items; DROP TABLE playlists; DROP TABLE excluded_tracks;
            ALTER TABLE tracks DROP COLUMN album_pinyin;
            ALTER TABLE tracks DROP COLUMN album_initials;
            ALTER TABLE tracks DROP COLUMN album_artist;
            ALTER TABLE tracks DROP COLUMN disc_number;
            ALTER TABLE tracks DROP COLUMN track_number;
            ALTER TABLE tracks DROP COLUMN album_tags_pending;
            DROP TABLE playback_history; ALTER TABLE tracks DROP COLUMN cue;
            PRAGMA user_version=4;
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let after = try await SQLiteLibraryIndex(fileURL: url).librarySnapshot()
        XCTAssertEqual(after, before)
    }

    func testExclusionSurvivesActualIncrementalScanAndReauthorization() async throws {
        let url = try database(), music = url.deletingLastPathComponent().appending(path: "music")
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        for name in ["one", "two"] {
            try MetadataTestFixtures.writeFLAC(to: music.appending(path: name + ".flac"), tags: ["TITLE": name])
        }
        let index = SQLiteLibraryIndex(fileURL: url), access = MultiFolderAccess()
        let service = MusicLibraryService(index: index, access: access, metadata: TrackMetadataService(files: PlaybackFileAccess(access: access)))
        let initial = try await service.perform(.add([music]), progress: nil, changed: nil)
        let track = try XCTUnwrap(initial.snapshot.tracks.first)
        _ = try await service.perform(.setExcluded([track], true), progress: nil, changed: nil)
        let rescanned = try await service.perform(.update(nil), progress: nil, changed: nil)
        XCTAssertEqual(rescanned.report?.readCount, 0)
        XCTAssertEqual(rescanned.report?.reused, 2)
        XCTAssertEqual(rescanned.snapshot.summary?.scan.tracks.count, 1)
        let renewed = try await service.perform(.reauthorize(try XCTUnwrap(track.sourceID), music), progress: nil, changed: nil)
        XCTAssertEqual(renewed.snapshot.summary?.scan.tracks.count, 1)
        XCTAssertEqual(renewed.snapshot.excludedIDs, [track.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: music.appending(path: track.relativePath).path))
        XCTAssertEqual(access.starts, access.stops)
    }

    func testFailedVersionFourMigrationLeavesOldVersionAndSourcesIntact() async throws {
        let url = try database(), index = SQLiteLibraryIndex(fileURL: url)
        _ = try await index.replace(indexFixture())
        let before = try await index.load()
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA user_version=4", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        do { _ = try await index.librarySnapshot(); XCTFail("Conflicting migration table must fail") }
        catch { XCTAssertEqual(error as? LibraryIndexError, .databaseUnavailable) }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        var row: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &row, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(row), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(row,0), 4)
        sqlite3_finalize(row)
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA user_version=11", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let after = try await index.load()
        XCTAssertEqual(after, before)
    }

    func testGlobalNaturalSortingIgnoresFolderInsertionAndHasStableTies() {
        let a = LibraryTrack(relativePath: "z.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "a.flac", sourceID: "b")
        let c = LibraryTrack(relativePath: "c.flac", sourceID: "a")
        let library = MusicLibrarySnapshot(tracks: [a,b,c], metadata: [a.id: TrackMetadata(title: "Track 10"), b.id: TrackMetadata(title: "Track 2"), c.id: TrackMetadata(title: "Track 2")])
        let first = LibraryTableData.rows([a,b,c], in: library, order: [LibraryTableData.titleOrder])
        let second = LibraryTableData.rows([c,a,b], in: library, order: [LibraryTableData.titleOrder])
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(first.last?.id, a.id)
        var descending = LibraryTableData.titleOrder
        descending.order = .reverse
        XCTAssertEqual(LibraryTableData.rows([a,b,c], in: library, order: [descending]).first?.id, a.id)
    }

    func testArtistAndAlbumSortingUseTagsRatherThanFilePaths() {
        let a = LibraryTrack(relativePath: "a.flac"), b = LibraryTrack(relativePath: "z.flac")
        let library = MusicLibrarySnapshot(tracks: [a,b], metadata: [a.id: TrackMetadata(title: "Song", artist: "Z", album: "A"), b.id: TrackMetadata(title: "Song", artist: "A", album: "Z")])
        XCTAssertEqual(LibraryTableData.rows([a,b], in: library, order: [KeyPathComparator(\.artist)]).first?.id, b.id)
        XCTAssertEqual(LibraryTableData.rows([a,b], in: library, order: [KeyPathComparator(\.album)]).first?.id, a.id)
    }

    func testBrowsingCombinesCompilationAcrossSourcesAndSeparatesSameNameAlbums() throws {
        let tracks = (0..<7).map { LibraryTrack(relativePath: "\($0).flac", sourceID: $0.isMultiple(of: 2) ? "a" : "b") }
        let values = [
            TrackMetadata(title: "尾曲", artist: "甲", album: "巡演", albumArtist: "群星", discNumber: 2, trackNumber: 1),
            TrackMetadata(title: "第十曲", artist: "乙", album: "巡演", albumArtist: "群星", trackNumber: 10),
            TrackMetadata(title: "第二曲", artist: "甲", album: "巡演", albumArtist: "群星", discNumber: 1, trackNumber: 2),
            TrackMetadata(title: "序号缺失", artist: "乙", album: "巡演", albumArtist: "群星", discNumber: 2),
            TrackMetadata(artist: "另一位", album: "巡演", trackNumber: 1),
            TrackMetadata(artist: "甲"),
            TrackMetadata(artist: "甲", album: "排除专辑")
        ]
        let library = MusicLibrarySnapshot(tracks: tracks, metadata: Dictionary(uniqueKeysWithValues: zip(tracks.map(\.id), values)), excludedIDs: [tracks[6].id])
        let catalog = try LibraryCatalog(library, source: nil)
        XCTAssertEqual(catalog.albums.count, 2)
        let compilation = try XCTUnwrap(catalog.albums.first { $0.artist == "群星" })
        let albumTracks = tracks.filter { compilation.tracks.contains($0.id) }
        let result = LibraryTableData.rows(albumTracks, in: library, order: [LibraryTableData.sequenceOrder])
        XCTAssertEqual(result.map(\.track), [tracks[2], tracks[1], tracks[0], tracks[3]])
        XCTAssertEqual(result.map(\.sequenceLabel), ["1-2", "10", "2-1", "—"])
        let artist = try XCTUnwrap(catalog.artists.first { $0.name == "甲" })
        XCTAssertEqual(artist.albums, [compilation.id])
        XCTAssertEqual(artist.tracks, [tracks[0].id, tracks[2].id, tracks[5].id])
        let scoped = try LibraryCatalog(library, source: "b")
        XCTAssertEqual(scoped.album(compilation.id)?.tracks, [tracks[1].id, tracks[3].id])
    }

    func testBrowseSearchMatchesPinyinInitialsAndLiteralAlbumOrArtist() throws {
        let track = LibraryTrack(relativePath: "one.flac", sourceID: "a")
        let other = LibraryTrack(relativePath: "two.flac", sourceID: "a")
        let snapshot = MusicLibrarySnapshot(tracks: [track, other], metadata: [
            track.id: TrackMetadata(artist: "周杰伦", album: "七里香", albumArtist: "周杰伦"),
            other.id: TrackMetadata(artist: "其他歌手", album: "符号%_")
        ])
        let catalog = try LibraryCatalog(snapshot, source: nil)
        for input in ["七里香", "QLX", "qī lǐ xiāng", "QILIXIANG", "zjl"] {
            XCTAssertEqual(catalog.albums.filter { $0.matches(LibraryNameQuery(input)) }.map(\.title), ["七里香"], input)
        }
        for input in ["周杰伦", "zhou jie lun", "ＺＪＬ"] {
            XCTAssertEqual(catalog.artists.filter { $0.matches(LibraryNameQuery(input)) }.map(\.name), ["周杰伦"], input)
        }
        XCTAssertEqual(catalog.albums.filter { $0.matches(LibraryNameQuery("%_")) }.map(\.title), ["符号%_"])
        XCTAssertEqual(catalog.albums.filter { $0.matches(LibraryNameQuery("  \t")) }.count, 2)
    }

    func testMissingAlbumFilterUsesTagsAndRespectsSourceAndExclusions() throws {
        let untagged = LibraryTrack(relativePath: "untagged.flac", sourceID: "a")
        let blank = LibraryTrack(relativePath: "blank.flac", sourceID: "a")
        let named = LibraryTrack(relativePath: "named.flac", sourceID: "a")
        let other = LibraryTrack(relativePath: "other.flac", sourceID: "b")
        let excluded = LibraryTrack(relativePath: "excluded.flac", sourceID: "b")
        let snapshot = MusicLibrarySnapshot(tracks: [untagged, blank, named, other, excluded], metadata: [
            blank.id: TrackMetadata(album: " \n", albumArtist: "群星"),
            named.id: TrackMetadata(album: "未知专辑"),
            other.id: TrackMetadata(artist: "艺术家")
        ], excludedIDs: [excluded.id])

        let all = try LibraryCatalog(snapshot, source: nil)
        XCTAssertEqual(all.trackIDs(for: .missing), [untagged.id, blank.id, other.id])
        XCTAssertNil(all.trackIDs(for: .all))
        XCTAssertEqual(all.albums.map(\.title), ["未知专辑"])
        let id = try XCTUnwrap(all.albums.first?.id)
        XCTAssertEqual(all.trackIDs(for: .album(id)), [named.id])

        let scoped = try LibraryCatalog(snapshot, source: "b")
        XCTAssertEqual(scoped.trackIDs(for: .missing), [other.id])
        XCTAssertTrue(scoped.albums.isEmpty)
        XCTAssertEqual(scoped.trackIDs(for: .album(id)), [])
    }

    func testPlaybackUsesDisplayedResultOrderAndSelectedSubsetSkippingOffline() {
        let tracks = (0..<4).map { LibraryTrack(relativePath: "\($0).flac", sourceID: "a") }
        let rows = tracks.enumerated().map { index, track in LibraryTableRow(track: track, metadata: TrackMetadata(), source: "a", state: index == 1 ? .offline : .available) }
        XCTAssertEqual(LibraryTableData.playable(rows), [tracks[0],tracks[2],tracks[3]])
        XCTAssertEqual(LibraryTableData.playable(rows, selected: [tracks[1].id, tracks[3].id, tracks[0].id]), [tracks[0],tracks[3]])
        XCTAssertEqual(LibraryTableData.playable(Array(rows.reversed()), selected: [tracks[3].id,tracks[0].id]), [tracks[3],tracks[0]])
    }
}

extension LibraryInteractionTests {
    func testAlbumWallAndListShareScopedResultsAndUseFirstAvailableArtwork() throws {
        let tracks = (1...5).map { LibraryTrack(relativePath: "\($0).flac", sourceID: "one") }
        let art = Data([4, 9])
        let tags = [
            TrackMetadata(artist: "甲", album: "晴天", albumArtist: "群星"),
            TrackMetadata(artist: "乙", album: "晴天", artwork: art, albumArtist: "群星"),
            TrackMetadata(artist: "丙", album: "晴天"),
            TrackMetadata(artist: "甲", album: "冬日"),
            TrackMetadata(artist: "甲")
        ]
        let catalog = try LibraryCatalog(MusicLibrarySnapshot(tracks: tracks,
            metadata: Dictionary(uniqueKeysWithValues: zip(tracks.map(\.id), tags))), source: nil)
        let artist = try XCTUnwrap(catalog.artists.first { $0.name == "甲" })
        XCTAssertEqual(catalog.browsableAlbums(artist: nil, query: "qt").count, 2)
        let results = catalog.browsableAlbums(artist: artist.id, query: "qingtian")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.artist, "群星")
        XCTAssertEqual(results.first?.artwork, art)
        XCTAssertEqual(results.first?.tracks.count, 2)
        XCTAssertEqual(catalog.browsableAlbums(artist: artist.id, query: "").map(\.id),
                       catalog.albums.filter { artist.albums.contains($0.id) }.map(\.id))
        XCTAssertTrue(catalog.browsableAlbums(artist: LibraryArtistID(name: "missing"), query: "").isEmpty)
        XCTAssertTrue(catalog.browsableAlbums(artist: nil, query: "not-found").isEmpty)
        XCTAssertNil(catalog.browsableAlbums(artist: artist.id, query: "dr").first?.artwork)
    }
}
