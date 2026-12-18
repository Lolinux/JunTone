import Foundation
import SQLite3

protocol LibraryIndexStoring: LibrarySearching {
    func load() async throws -> LibraryFolderSummary?
    func replace(_ summary: LibraryFolderSummary) async throws -> LibraryFolderSummary
    func update(_ summary: LibraryFolderSummary, reusing paths: Set<String>, expectedRevision: String) async throws -> LibraryFolderSummary
    func search(_ query: String, revision: String) async throws -> [LibraryTrack]
}

enum LibraryIndexError: LocalizedError, Equatable {
    case databaseUnavailable, unsupportedVersion, invalidRecord, incompleteScan, fileChangedDuringScan, staleIndex

    var errorDescription: String? {
        switch self {
        case .databaseUnavailable: "无法读取或保存曲库索引，请检查存储空间和权限后重试。"
        case .unsupportedVersion: "此曲库由较新版本创建，请使用对应版本打开，现有数据未修改。"
        case .invalidRecord: "曲库记录无效，本次更新未保存，请重新扫描。"
        case .fileChangedDuringScan: "扫描时有文件发生变化，已保留原有曲库，请再次更新。"
        case .staleIndex: "曲库已发生变化，本次扫描未覆盖新数据，请再次更新。"
        case .incompleteScan: "部分目录未能读取，已保留原有曲库，请检查权限后重试。"
        }
    }
}

/// Connections and statements remain local to synchronous actor operations.
actor SQLiteLibraryIndex: LibraryIndexStoring {
    private static let currentSchemaVersion: Int32 = 12
    let fileURL: URL
    let sourceID: String
    private let sourceLocation: String
    private let sourceVolumeID: String?
    init(fileURL: URL = URL.applicationSupportDirectory.appending(path: "JunTone/Library.sqlite"), sourceID: String = "primary", location: String = "", volumeID: String? = nil) {
        self.fileURL = fileURL
        self.sourceID = sourceID
        sourceLocation = location
        sourceVolumeID = volumeID
    }

    func load() throws -> LibraryFolderSummary? {
        try withConnection { database in
            try transaction(database, begin: "BEGIN") {
                let root: (String, Data, String)? = try statement("SELECT name, bookmark, revision FROM library_root WHERE id = ?", database) { row in
                    try bind(sourceID, to: 1, row, database)
                    switch sqlite3_step(row) {
                    case SQLITE_DONE: return nil
                    case SQLITE_ROW:
                        guard let name = text(row, 0), let bookmark = blob(row, 1), let revision = text(row, 2) else { throw LibraryIndexError.invalidRecord }
                        return (name, bookmark, revision)
                    default: throw failure(database)
                    }
                }
                guard let root else { return nil }
                var tracks: [LibraryTrack] = []
                var metadata: [String: TrackMetadata] = [:]
                var fingerprints: [String: LibraryFileFingerprint] = [:]
                var pendingAlbumTags: Set<String> = []
                try statement("SELECT relative_path, title, artist, album, artwork, warning, file_size, modified_at, album_artist, disc_number, track_number, album_tags_pending, cue FROM tracks WHERE source_id=? ORDER BY position", database) { row in
                    try bind(sourceID, to: 1, row, database)
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW else { throw failure(database) }
                        guard let path = text(row, 0), validPath(path) else { throw LibraryIndexError.invalidRecord }
                        tracks.append(try indexedTrack(path, cue: blob(row, 12)))
                        if sqlite3_column_type(row, 6) != SQLITE_NULL || sqlite3_column_type(row, 7) != SQLITE_NULL {
                            guard sqlite3_column_type(row, 6) == SQLITE_INTEGER,
                                  [SQLITE_INTEGER, SQLITE_FLOAT].contains(sqlite3_column_type(row, 7)),
                                  let fingerprint = LibraryFileFingerprint(size: sqlite3_column_int64(row, 6), modified: sqlite3_column_double(row, 7)) else { throw LibraryIndexError.invalidRecord }
                            fingerprints[path] = fingerprint
                        }
                        metadata[path] = trackMetadata(row, startingAt: 1, albumFields: 8)
                        if sqlite3_column_int(row, 11) != 0 { pendingAlbumTags.insert(path) }
                    }
                }
                return LibraryFolderSummary(name: root.0, scan: FolderScanResult(audioCount: tracks.count, skippedItemCount: 0, tracks: tracks, fingerprints: fingerprints), bookmarkData: root.1, indexedMetadata: metadata, indexRevision: root.2, restoredFromIndex: true, pendingAlbumTags: pendingAlbumTags)
            }
        }
    }

    func replace(_ summary: LibraryFolderSummary) throws -> LibraryFolderSummary {
        try write(summary, reusing: [], expectedRevision: nil)
    }

    func update(_ summary: LibraryFolderSummary, reusing paths: Set<String>, expectedRevision: String) throws -> LibraryFolderSummary {
        try write(summary, reusing: paths, expectedRevision: expectedRevision)
    }

    private func write(_ summary: LibraryFolderSummary, reusing reused: Set<String>, expectedRevision: String?) throws -> LibraryFolderSummary {
        guard let bookmark = summary.bookmarkData, !bookmark.isEmpty, summary.scan.skippedItemCount == 0,
              summary.scan.audioCount == summary.scan.tracks.count else { throw LibraryIndexError.invalidRecord }
        let revision = UUID().uuidString
        try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                try Task.checkCancellation()
                var positions: [String: Int64] = [:]
                if let expectedRevision {
                    let current = try statement("SELECT revision FROM library_root WHERE id=?", database) { row -> String? in
                        try bind(sourceID, to: 1, row, database)
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { return nil }
                        try check(status, expected: SQLITE_ROW, database)
                        return text(row, 0)
                    }
                    guard current == expectedRevision else { throw LibraryIndexError.staleIndex }
                    try statement("SELECT relative_path, position FROM tracks WHERE source_id=?", database) { row in
                        try bind(sourceID, to: 1, row, database)
                        while true {
                            try Task.checkCancellation()
                            let status = sqlite3_step(row)
                            if status == SQLITE_DONE { break }
                            guard status == SQLITE_ROW, let path = text(row, 0) else { throw failure(database) }
                            positions[path] = sqlite3_column_int64(row, 1)
                        }
                    }
                    let incoming = Set(summary.scan.tracks.map(\.id))
                    guard incoming.count == summary.scan.tracks.count, reused.isSubset(of: incoming), reused.isSubset(of: Set(positions.keys)) else { throw LibraryIndexError.invalidRecord }
                    try statement("DELETE FROM tracks WHERE relative_path=? AND source_id=?", database) { row in
                        for path in Set(positions.keys).subtracting(incoming) {
                            try Task.checkCancellation()
                            try check(sqlite3_reset(row), database)
                            try bind(path, to: 1, row, database)
                            try bind(sourceID, to: 2, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    }
                    try statement("UPDATE tracks SET position=? WHERE relative_path=? AND source_id=?", database) { row in
                        for (position, track) in summary.scan.tracks.enumerated() where reused.contains(track.id) && positions[track.id] != Int64(position) {
                            try Task.checkCancellation()
                            try check(sqlite3_reset(row), database)
                            try check(sqlite3_bind_int64(row, 1, Int64(position)), database)
                            try bind(track.id, to: 2, row, database)
                            try bind(sourceID, to: 3, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    }
                } else {
                    try statement("DELETE FROM tracks WHERE source_id=?", database) { row in
                        try bind(sourceID, to: 1, row, database)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                    }
                }
                try statement("INSERT INTO library_root(id, name, bookmark, revision, location, volume_id, status, position) VALUES(?, ?, ?, ?, ?, ?, 'available', (SELECT coalesce(max(position), -1)+1 FROM library_root)) ON CONFLICT(id) DO UPDATE SET name=excluded.name, bookmark=excluded.bookmark, revision=excluded.revision, location=CASE WHEN excluded.location<>'' THEN excluded.location ELSE library_root.location END, volume_id=CASE WHEN excluded.location<>'' THEN excluded.volume_id ELSE coalesce(excluded.volume_id, library_root.volume_id) END, status='available'", database) { row in
                    try bind(sourceID, to: 1, row, database)
                    try bind(summary.name, to: 2, row, database)
                    try bind(bookmark, to: 3, row, database)
                    try bind(revision, to: 4, row, database)
                    try bind(sourceLocation, to: 5, row, database)
                    try bind(sourceVolumeID, to: 6, row, database)
                    try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                }
                var keys: [String: RomanizedSearchKey] = [:]
                let conflict = expectedRevision == nil ? "" : " ON CONFLICT(source_id, relative_path) DO UPDATE SET title=excluded.title, display_title=excluded.display_title, artist=excluded.artist, album=excluded.album, artwork=excluded.artwork, warning=excluded.warning, position=excluded.position, title_pinyin=excluded.title_pinyin, title_initials=excluded.title_initials, artist_pinyin=excluded.artist_pinyin, artist_initials=excluded.artist_initials, file_size=excluded.file_size, modified_at=excluded.modified_at, album_artist=excluded.album_artist, disc_number=excluded.disc_number, track_number=excluded.track_number, album_tags_pending=excluded.album_tags_pending, album_pinyin=excluded.album_pinyin, album_initials=excluded.album_initials, cue=excluded.cue"
                try statement("INSERT INTO tracks(relative_path, title, display_title, artist, album, artwork, warning, position, title_pinyin, title_initials, artist_pinyin, artist_initials, file_size, modified_at, source_id, album_artist, disc_number, track_number, album_tags_pending, album_pinyin, album_initials, cue) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)" + conflict, database) { row in
                    for (position, track) in summary.scan.tracks.enumerated() {
                        try Task.checkCancellation()
                        guard validPath(track.relativePath) else { throw LibraryIndexError.invalidRecord }
                        if reused.contains(track.id) { continue }
                        let value = summary.indexedMetadata?[track.id] ?? TrackMetadata(hasReadWarning: true)
                        try check(sqlite3_reset(row), database)
                        try check(sqlite3_clear_bindings(row), database)
                        try bind(track.relativePath, to: 1, row, database)
                        try bind(value.title, to: 2, row, database)
                        try bind(value.displayTitle(for: track), to: 3, row, database)
                        try bind(value.artist, to: 4, row, database)
                        try bind(value.album, to: 5, row, database)
                        try bind(value.artwork, to: 6, row, database)
                        try check(sqlite3_bind_int(row, 7, value.hasReadWarning ? 1 : 0), database)
                        try check(sqlite3_bind_int64(row, 8, Int64(position)), database)
                        let title = searchKey(value.displayTitle(for: track), cache: &keys)
                        let artist = searchKey(value.displayArtist, cache: &keys)
                        try bind(title.full, to: 9, row, database)
                        try bind(title.initials, to: 10, row, database)
                        try bind(artist.full, to: 11, row, database)
                        try bind(artist.initials, to: 12, row, database)
                        if let fingerprint = summary.scan.fingerprints[track.id] {
                            try check(sqlite3_bind_int64(row, 13, fingerprint.size), database)
                            try check(sqlite3_bind_double(row, 14, fingerprint.modified), database)
                        }
                        try bind(sourceID, to: 15, row, database)
                        try bind(value.albumArtist, to: 16, row, database)
                        try bindNumber(value.discNumber, to: 17, row, database)
                        try bindNumber(value.trackNumber, to: 18, row, database)
                        try check(sqlite3_bind_int(row, 19, summary.pendingAlbumTags.contains(track.id) ? 1 : 0), database)
                        let album = searchKey(value.album ?? "", cache: &keys)
                        try bind(album.full, to: 20, row, database)
                        try bind(album.initials, to: 21, row, database)
                        if let cue = track.cue {
                            guard cue.isValid, cue.matchesReference(track.relativePath) else { throw LibraryIndexError.invalidRecord }
                            try bind(JSONEncoder().encode(cue), to: 22, row, database)
                        } else if CUETrack.isReference(track.relativePath) {
                            throw LibraryIndexError.invalidRecord
                        }
                        try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                    }
                }
                try Task.checkCancellation()
            }
        }
        var saved = summary
        saved.indexRevision = revision
        saved.restoredFromIndex = false
        return saved
    }

    func search(_ query: String, revision: String) throws -> [LibraryTrack] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try withConnection { database in
            try statement("""
                SELECT relative_path, cue FROM tracks
                WHERE source_id=?5 AND EXISTS(SELECT 1 FROM library_root WHERE id=?5 AND revision=?1)
                AND (instr(lower(display_title), lower(?2)) > 0
                  OR instr(lower(coalesce(artist, '未知艺术家')), lower(?3)) > 0
                  OR (?4 <> '' AND (instr(title_pinyin, ?4) > 0 OR instr(title_initials, ?4) > 0
                    OR instr(artist_pinyin, ?4) > 0 OR instr(artist_initials, ?4) > 0)))
                ORDER BY position
                """, database) { row in
                try bind(sourceID, to: 5, row, database)
                try bind(revision, to: 1, row, database)
                try bind(query, to: 2, row, database)
                try bind(query, to: 3, row, database)
                try bind(RomanizedSearchKey.query(query), to: 4, row, database)
                var result: [LibraryTrack] = []
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(row)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, let path = text(row, 0), validPath(path) else { throw failure(database) }
                    result.append(try indexedTrack(path, cue: blob(row, 1)))
                }
                return result
            }
        }
    }

    func librarySnapshot() throws -> MusicLibrarySnapshot {
        try withConnection { database in
            try transaction(database, begin: "BEGIN") {
                var result = MusicLibrarySnapshot()
                try statement("SELECT id,name,bookmark,revision,location,volume_id,status,(SELECT count(*) FROM tracks t WHERE source_id=library_root.id AND NOT EXISTS(SELECT 1 FROM excluded_tracks e WHERE e.source_id=t.source_id AND e.relative_path=t.relative_path)) FROM library_root ORDER BY position,id", database) { row in
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, let id = text(row,0), let name = text(row,1), let bookmark = blob(row,2), let revision = text(row,3), let location = text(row,4), let state = text(row,6).flatMap(MusicFolderState.init(rawValue:)) else { throw LibraryIndexError.invalidRecord }
                        result.folders.append(MusicFolder(id: id, name: name, bookmark: bookmark, revision: revision, location: location, volumeID: text(row,5), state: state, trackCount: Int(sqlite3_column_int64(row,7))))
                    }
                }
                try statement("SELECT t.relative_path,t.source_id,t.title,t.artist,t.album,t.artwork,t.warning,t.album_artist,t.disc_number,t.track_number,t.album_tags_pending,t.cue,s.album,s.year,s.artwork,s.source_id FROM tracks t JOIN library_root r ON t.source_id=r.id LEFT JOIN song_supplements s ON s.source_id=t.source_id AND s.relative_path=t.relative_path ORDER BY r.position,r.id,t.position", database) { row in
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, let path = text(row,0), validPath(path), let source = text(row,1) else { throw LibraryIndexError.invalidRecord }
                        let track = try indexedTrack(path, source: source, cue: blob(row, 11))
                        result.tracks.append(track)
                        let raw = trackMetadata(row, startingAt: 2, albumFields: 7)
                        if sqlite3_column_type(row, 15) == SQLITE_NULL {
                            result.metadata[track.id] = raw
                        } else {
                            let extra = SongSupplement(album: text(row, 12), year: positiveInteger(row, 13), artwork: blob(row, 14))
                            result.metadata[track.id] = extra.applying(to: raw)
                        }
                        if sqlite3_column_int(row, 10) != 0 { result.pendingAlbumTagCount += 1 }
                    }
                }
                try statement("SELECT source_id,relative_path FROM excluded_tracks", database) { row in
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, let source = text(row,0), let path = text(row,1), validPath(path) else { throw LibraryIndexError.invalidRecord }
                        result.excludedIDs.insert(LibraryTrack(relativePath: path, sourceID: source).id)
                    }
                }
                return result
            }
        }
    }

    func searchLibrary(_ query: String, revision: String, excludedOnly: Bool = false) throws -> [LibraryTrack] {
        try withConnection { database in
            try transaction(database, begin: "BEGIN") {
                var tokens: [String] = []
                try statement("SELECT id,revision FROM library_root ORDER BY position,id", database) { row in
                    while true {
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, let id = text(row,0), let revision = text(row,1) else { throw failure(database) }
                        tokens.append("\(id):\(revision)")
                    }
                }
                guard tokens.joined(separator: "|") == revision else { return [] }
                return try statement("""
                    SELECT t.relative_path, t.source_id, t.cue FROM tracks t JOIN library_root r ON t.source_id=r.id
                    LEFT JOIN song_supplements s ON s.source_id=t.source_id AND s.relative_path=t.relative_path
                    WHERE (instr(lower(display_title), lower(?1)) > 0
                        OR instr(lower(coalesce(artist, '未知艺术家')), lower(?1)) > 0
                        OR instr(lower(coalesce(s.album, t.album, '')), lower(?1)) > 0
                        OR (?2 <> '' AND (instr(title_pinyin, ?2) > 0 OR instr(title_initials, ?2) > 0
                            OR instr(artist_pinyin, ?2) > 0 OR instr(artist_initials, ?2) > 0
                            OR instr(coalesce(s.pinyin,t.album_pinyin), ?2) > 0 OR instr(coalesce(s.initials,t.album_initials), ?2) > 0)))
                    AND EXISTS(SELECT 1 FROM excluded_tracks e WHERE e.source_id=t.source_id AND e.relative_path=t.relative_path)=?3
                    ORDER BY r.position, r.id, t.position
                    """, database) { row in
                    try bind(query.trimmingCharacters(in: .whitespacesAndNewlines), to: 1, row, database)
                    try bind(RomanizedSearchKey.query(query), to: 2, row, database)
                    try check(sqlite3_bind_int(row, 3, excludedOnly ? 1 : 0), database)
                    var tracks: [LibraryTrack] = []
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW, let path = text(row,0), validPath(path), let source = text(row,1) else { throw failure(database) }
                        tracks.append(try indexedTrack(path, source: source, cue: blob(row, 2)))
                    }
                    return tracks
                }
            }
        }
    }

    func setFolderDetails(_ id: String, state: MusicFolderState, location: String? = nil, volumeID: String? = nil) throws {
        try withConnection { database in
            try statement("UPDATE library_root SET status=?,location=coalesce(?,location),volume_id=coalesce(?,volume_id) WHERE id=? AND (status<>? OR (?2 IS NOT NULL AND location<>?2) OR (?3 IS NOT NULL AND coalesce(volume_id,'')<>?3))", database) { row in
                try bind(state.rawValue, to: 1, row, database)
                try bind(location, to: 2, row, database)
                try bind(volumeID, to: 3, row, database)
                try bind(id, to: 4, row, database)
                try bind(state.rawValue, to: 5, row, database)
                try check(sqlite3_step(row), expected: SQLITE_DONE, database)
            }
        }
    }

    func removeFolder(_ id: String) throws {
        try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                try statement("DELETE FROM library_root WHERE id=?", database) { row in
                    try bind(id, to: 1, row, database)
                    try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                }
                try execute("UPDATE library_state SET legacy_checked=1 WHERE id=1", database)
                try Task.checkCancellation()
            }
        }
    }

    /// Exclusions outlive track refresh/deletion, but belong to a source. Only
    /// existing tracks can be excluded; clearing a source cascades its exclusions.
    func setExcluded(_ tracks: [LibraryTrack], excluded: Bool) throws {
        try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                var changedSources: Set<String> = []
                for track in tracks {
                    try Task.checkCancellation()
                    guard let source = track.sourceID, validPath(track.relativePath) else { throw LibraryIndexError.invalidRecord }
                    let sql = excluded
                        ? "INSERT OR IGNORE INTO excluded_tracks SELECT source_id,relative_path FROM tracks WHERE source_id=? AND relative_path=?"
                        : "DELETE FROM excluded_tracks WHERE source_id=? AND relative_path=?"
                    try statement(sql, database) { row in
                        try bind(source, to: 1, row, database)
                        try bind(track.relativePath, to: 2, row, database)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                    }
                    if sqlite3_changes(database) > 0 { changedSources.insert(source) }
                }
                for source in changedSources {
                    try statement("UPDATE library_root SET revision=? WHERE id=?", database) { row in
                        try bind(UUID().uuidString, to: 1, row, database)
                        try bind(source, to: 2, row, database)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                    }
                }
                try Task.checkCancellation()
            }
        }
    }

    func needsLegacyImport() throws -> Bool {
        try withConnection { database in
            try statement("SELECT legacy_checked FROM library_state WHERE id=1", database) { row in
                try check(sqlite3_step(row), expected: SQLITE_ROW, database)
                return sqlite3_column_int(row,0) == 0
            }
        }
    }
    func markLegacyImported() throws { try withConnection { try execute("UPDATE library_state SET legacy_checked=1 WHERE id=1", $0) } }

    func withConnection<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        do { try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { throw LibraryIndexError.databaseUnavailable }
        var pointer: OpaquePointer?
        let status = sqlite3_open_v2(fileURL.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let database = pointer else {
            if let pointer { sqlite3_close(pointer) }
            throw LibraryIndexError.databaseUnavailable
        }
        defer { sqlite3_close(database) }
        try check(sqlite3_busy_timeout(database, 2000), database)
        try execute("PRAGMA foreign_keys=ON", database)
        let version = try schemaVersion(database)
        guard version <= Self.currentSchemaVersion else { throw LibraryIndexError.unsupportedVersion }
        if version < Self.currentSchemaVersion {
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                // A second index actor may have migrated while we waited for the lock.
                let current = try schemaVersion(database)
                guard current <= Self.currentSchemaVersion else { throw LibraryIndexError.unsupportedVersion }
                if current < Self.currentSchemaVersion { try migrate(database, from: current) }
            }
        }
        return try body(database)
    }

    private func schemaVersion(_ database: OpaquePointer) throws -> Int32 {
        try statement("PRAGMA user_version", database) { row in
            try check(sqlite3_step(row), expected: SQLITE_ROW, database)
            return sqlite3_column_int(row, 0)
        }
    }

    private func migrate(_ database: OpaquePointer, from version: Int32) throws {
        if version == 0 {
            try createSourceTables(database)
            try execute("CREATE TABLE library_state(id INTEGER PRIMARY KEY CHECK(id=1), legacy_checked INTEGER NOT NULL)", database)
            try execute("INSERT INTO library_state VALUES(1, 0)", database)
        } else if version < 4 {
            if version == 1 { try migrateSearchKeys(database) }
            if version <= 2 {
                try execute("ALTER TABLE tracks ADD COLUMN file_size INTEGER", database)
                try execute("ALTER TABLE tracks ADD COLUMN modified_at REAL", database)
            }
            try execute("ALTER TABLE tracks RENAME TO tracks_legacy", database)
            try execute("ALTER TABLE library_root RENAME TO library_root_legacy", database)
            try createSourceTables(database)
            try execute("INSERT INTO library_root(id,name,bookmark,revision,location,status,position) SELECT 'primary',name,bookmark,revision,'','unknown',0 FROM library_root_legacy", database)
            try execute("INSERT INTO tracks SELECT relative_path,title,display_title,artist,album,artwork,warning,position,title_pinyin,title_initials,artist_pinyin,artist_initials,file_size,modified_at,'primary' FROM tracks_legacy", database)
            try execute("DROP TABLE tracks_legacy", database)
            try execute("DROP TABLE library_root_legacy", database)
            try execute("CREATE TABLE library_state(id INTEGER PRIMARY KEY CHECK(id=1), legacy_checked INTEGER NOT NULL)", database)
            try execute("INSERT INTO library_state VALUES(1, 1)", database)
        }
        if version < 5 { try createExclusionTable(database) }
        if version < 6 { try createPlaylistTables(database) }
        if version < 7 {
            try execute("ALTER TABLE tracks ADD COLUMN album_artist TEXT", database)
            try execute("ALTER TABLE tracks ADD COLUMN disc_number INTEGER", database)
            try execute("ALTER TABLE tracks ADD COLUMN track_number INTEGER", database)
            try execute("ALTER TABLE tracks ADD COLUMN album_tags_pending INTEGER NOT NULL DEFAULT 1", database)
        }
        if version < 8 { try migrateAlbumSearchKeys(database) }
        if version < 9 { try migratePlaylistPaths(database) }
        if version < 10 { try createHistoryTable(database) }
        if version < 12 { try createSongSupplements(database) }
        if version < 11 { try execute("ALTER TABLE tracks ADD COLUMN cue BLOB", database) }
        try Task.checkCancellation()
        try execute("PRAGMA user_version=\(Self.currentSchemaVersion)", database)
    }

    private func indexedTrack(_ path: String, source: String? = nil, cue data: Data?) throws -> LibraryTrack {
        guard let data else { return LibraryTrack(relativePath: path, sourceID: source) }
        guard let cue = try? JSONDecoder().decode(CUETrack.self, from: data),
              cue.isValid, cue.matchesReference(path) else { throw LibraryIndexError.invalidRecord }
        return LibraryTrack(relativePath: path, sourceID: source, cue: cue)
    }

    private func migrateAlbumSearchKeys(_ database: OpaquePointer) throws {
        try execute("ALTER TABLE tracks ADD COLUMN album_pinyin TEXT NOT NULL DEFAULT ''", database)
        try execute("ALTER TABLE tracks ADD COLUMN album_initials TEXT NOT NULL DEFAULT ''", database)
        var albums: [(rowID: Int64, title: String)] = []
        try statement("SELECT rowid, album FROM tracks WHERE album IS NOT NULL", database) { row in
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let title = text(row, 1) else { throw failure(database) }
                albums.append((sqlite3_column_int64(row, 0), title))
            }
        }
        var keys: [String: RomanizedSearchKey] = [:]
        try statement("UPDATE tracks SET album_pinyin=?, album_initials=? WHERE rowid=?", database) { row in
            for album in albums {
                try Task.checkCancellation()
                let key = searchKey(album.title, cache: &keys)
                try check(sqlite3_reset(row), database)
                try bind(key.full, to: 1, row, database)
                try bind(key.initials, to: 2, row, database)
                try check(sqlite3_bind_int64(row, 3, album.rowID), database)
                try check(sqlite3_step(row), expected: SQLITE_DONE, database)
            }
        }
    }

    func trackMetadata(_ row: OpaquePointer, startingAt column: Int32, albumFields: Int32) -> TrackMetadata {
        TrackMetadata(title: text(row, column), artist: text(row, column + 1), album: text(row, column + 2),
                      artwork: blob(row, column + 3), hasReadWarning: sqlite3_column_int(row, column + 4) != 0,
                      albumArtist: text(row, albumFields), discNumber: positiveInteger(row, albumFields + 1),
                      trackNumber: positiveInteger(row, albumFields + 2))
    }

    private func positiveInteger(_ row: OpaquePointer, _ column: Int32) -> Int? {
        guard sqlite3_column_type(row, column) == SQLITE_INTEGER else { return nil }
        let value = sqlite3_column_int64(row, column)
        return value > 0 ? Int(exactly: value) : nil
    }

    func bindNumber(_ value: Int?, to column: Int32, _ row: OpaquePointer, _ database: OpaquePointer) throws {
        if let value { try check(sqlite3_bind_int64(row, column, Int64(value)), database) }
        else { try check(sqlite3_bind_null(row, column), database) }
    }

    private func createExclusionTable(_ database: OpaquePointer) throws {
        try execute("CREATE TABLE excluded_tracks(source_id TEXT NOT NULL, relative_path TEXT NOT NULL, PRIMARY KEY(source_id,relative_path), FOREIGN KEY(source_id) REFERENCES library_root(id) ON DELETE CASCADE)", database)
    }

    private func createSourceTables(_ database: OpaquePointer) throws {
        try execute("CREATE TABLE library_root(id TEXT PRIMARY KEY, name TEXT NOT NULL, bookmark BLOB NOT NULL, revision TEXT NOT NULL, location TEXT NOT NULL DEFAULT '', volume_id TEXT, status TEXT NOT NULL DEFAULT 'unknown', position INTEGER NOT NULL DEFAULT 0)", database)
        try execute("CREATE TABLE tracks(relative_path TEXT NOT NULL, title TEXT, display_title TEXT NOT NULL, artist TEXT, album TEXT, artwork BLOB, warning INTEGER NOT NULL, position INTEGER NOT NULL, title_pinyin TEXT NOT NULL, title_initials TEXT NOT NULL, artist_pinyin TEXT NOT NULL, artist_initials TEXT NOT NULL, file_size INTEGER, modified_at REAL, source_id TEXT NOT NULL, PRIMARY KEY(source_id,relative_path), FOREIGN KEY(source_id) REFERENCES library_root(id) ON DELETE CASCADE)", database)
    }

    private func searchKey(_ text: String, cache: inout [String: RomanizedSearchKey]) -> RomanizedSearchKey {
        if let key = cache[text] { return key }
        let key = RomanizedSearchKey(text)
        cache[text] = key
        return key
    }

    private func migrateSearchKeys(_ database: OpaquePointer) throws {
        for column in ["title_pinyin", "title_initials", "artist_pinyin", "artist_initials"] {
            try execute("ALTER TABLE tracks ADD COLUMN \(column) TEXT NOT NULL DEFAULT ''", database)
        }
        var fields: [(String, String, String)] = []
        try statement("SELECT relative_path, display_title, coalesce(artist, '未知艺术家') FROM tracks", database) { row in
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW, let path = text(row, 0), let title = text(row, 1), let artist = text(row, 2) else { throw failure(database) }
                fields.append((path, title, artist))
            }
        }
        var keys: [String: RomanizedSearchKey] = [:]
        try statement("UPDATE tracks SET title_pinyin=?, title_initials=?, artist_pinyin=?, artist_initials=? WHERE relative_path=?", database) { row in
            for (path, title, artist) in fields {
                try Task.checkCancellation()
                let titleKey = searchKey(title, cache: &keys)
                let artistKey = searchKey(artist, cache: &keys)
                try check(sqlite3_reset(row), database)
                try check(sqlite3_clear_bindings(row), database)
                try bind(titleKey.full, to: 1, row, database)
                try bind(titleKey.initials, to: 2, row, database)
                try bind(artistKey.full, to: 3, row, database)
                try bind(artistKey.initials, to: 4, row, database)
                try bind(path, to: 5, row, database)
                try check(sqlite3_step(row), expected: SQLITE_DONE, database)
            }
        }
        try Task.checkCancellation()
    }


    func transaction<T>(_ database: OpaquePointer, begin: String, _ body: () throws -> T) throws -> T {
        try execute(begin, database)
        do {
            let result = try body()
            try execute("COMMIT", database)
            return result
        } catch {
            if sqlite3_exec(database, "ROLLBACK", nil, nil, nil) != SQLITE_OK { AppLog.persistence.error("Index rollback failed; connection will close") }
            throw error
        }
    }

    func statement<T>(_ sql: String, _ database: OpaquePointer, _ body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        try check(sqlite3_prepare_v2(database, sql, -1, &pointer, nil), database)
        guard let pointer else { throw LibraryIndexError.databaseUnavailable }
        defer { sqlite3_finalize(pointer) }
        return try body(pointer)
    }

    func execute(_ sql: String, _ database: OpaquePointer) throws { try check(sqlite3_exec(database, sql, nil, nil, nil), database) }
    func check(_ status: Int32, expected: Int32 = SQLITE_OK, _ database: OpaquePointer) throws {
        guard status == expected else { throw failure(database) }
    }
    func failure(_ database: OpaquePointer) -> LibraryIndexError {
        AppLog.persistence.error("SQLite index operation failed; code \(sqlite3_errcode(database))")
        return .databaseUnavailable
    }
    func bind(_ value: String?, to index: Int32, _ row: OpaquePointer, _ database: OpaquePointer) throws {
        guard let value else { return try check(sqlite3_bind_null(row, index), database) }
        guard let length = Int32(exactly: value.utf8.count) else { throw LibraryIndexError.invalidRecord }
        let status = value.withCString { sqlite3_bind_text(row, index, $0, length, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        try check(status, database)
    }
    func bind(_ value: Data?, to index: Int32, _ row: OpaquePointer, _ database: OpaquePointer) throws {
        guard let value else { return try check(sqlite3_bind_null(row, index), database) }
        if value.isEmpty { return try check(sqlite3_bind_zeroblob(row, index, 0), database) }
        guard let length = Int32(exactly: value.count) else { throw LibraryIndexError.invalidRecord }
        let status = value.withUnsafeBytes { sqlite3_bind_blob(row, index, $0.baseAddress, length, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        try check(status, database)
    }
    func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(row, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }
    func blob(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count > 0, let pointer = sqlite3_column_blob(row, column) else { return Data() }
        return Data(bytes: pointer, count: count)
    }
    func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && !path.contains("\0") && !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}
