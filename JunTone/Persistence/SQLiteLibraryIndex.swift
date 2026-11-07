import Foundation
import SQLite3

protocol LibraryIndexStoring: Sendable {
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
    let fileURL: URL
    init(fileURL: URL = URL.applicationSupportDirectory.appending(path: "JunTone/Library.sqlite")) {
        self.fileURL = fileURL
    }

    func load() throws -> LibraryFolderSummary? {
        try withConnection { database in
            try transaction(database, begin: "BEGIN") {
                let root: (String, Data, String)? = try statement("SELECT name, bookmark, revision FROM library_root WHERE id = 1", database) { row in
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
                try statement("SELECT relative_path, title, artist, album, artwork, warning, file_size, modified_at FROM tracks ORDER BY position", database) { row in
                    while true {
                        try Task.checkCancellation()
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { break }
                        guard status == SQLITE_ROW else { throw failure(database) }
                        guard let path = text(row, 0), validPath(path) else { throw LibraryIndexError.invalidRecord }
                        tracks.append(LibraryTrack(relativePath: path))
                        if sqlite3_column_type(row, 6) != SQLITE_NULL || sqlite3_column_type(row, 7) != SQLITE_NULL {
                            guard sqlite3_column_type(row, 6) == SQLITE_INTEGER,
                                  [SQLITE_INTEGER, SQLITE_FLOAT].contains(sqlite3_column_type(row, 7)),
                                  let fingerprint = LibraryFileFingerprint(size: sqlite3_column_int64(row, 6), modified: sqlite3_column_double(row, 7)) else { throw LibraryIndexError.invalidRecord }
                            fingerprints[path] = fingerprint
                        }
                        metadata[path] = TrackMetadata(title: text(row, 1), artist: text(row, 2), album: text(row, 3), artwork: blob(row, 4), hasReadWarning: sqlite3_column_int(row, 5) != 0)
                    }
                }
                return LibraryFolderSummary(name: root.0, scan: FolderScanResult(flacCount: tracks.count, skippedItemCount: 0, tracks: tracks, fingerprints: fingerprints), bookmarkData: root.1, indexedMetadata: metadata, indexRevision: root.2, restoredFromIndex: true)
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
              summary.scan.flacCount == summary.scan.tracks.count else { throw LibraryIndexError.invalidRecord }
        let revision = UUID().uuidString
        try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                try Task.checkCancellation()
                var positions: [String: Int64] = [:]
                if let expectedRevision {
                    let current = try statement("SELECT revision FROM library_root WHERE id=1", database) { row -> String? in
                        let status = sqlite3_step(row)
                        if status == SQLITE_DONE { return nil }
                        try check(status, expected: SQLITE_ROW, database)
                        return text(row, 0)
                    }
                    guard current == expectedRevision else { throw LibraryIndexError.staleIndex }
                    try statement("SELECT relative_path, position FROM tracks", database) { row in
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
                    try statement("DELETE FROM tracks WHERE relative_path=?", database) { row in
                        for path in Set(positions.keys).subtracting(incoming) {
                            try Task.checkCancellation()
                            try check(sqlite3_reset(row), database)
                            try bind(path, to: 1, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    }
                    try statement("UPDATE tracks SET position=? WHERE relative_path=?", database) { row in
                        for (position, track) in summary.scan.tracks.enumerated() where reused.contains(track.id) && positions[track.id] != Int64(position) {
                            try Task.checkCancellation()
                            try check(sqlite3_reset(row), database)
                            try check(sqlite3_bind_int64(row, 1, Int64(position)), database)
                            try bind(track.id, to: 2, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    }
                } else { try execute("DELETE FROM tracks", database) }
                try statement("INSERT INTO library_root(id, name, bookmark, revision) VALUES(1, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET name=excluded.name, bookmark=excluded.bookmark, revision=excluded.revision", database) { row in
                    try bind(summary.name, to: 1, row, database)
                    try bind(bookmark, to: 2, row, database)
                    try bind(revision, to: 3, row, database)
                    try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                }
                var keys: [String: RomanizedSearchKey] = [:]
                let conflict = expectedRevision == nil ? "" : " ON CONFLICT(relative_path) DO UPDATE SET title=excluded.title, display_title=excluded.display_title, artist=excluded.artist, album=excluded.album, artwork=excluded.artwork, warning=excluded.warning, position=excluded.position, title_pinyin=excluded.title_pinyin, title_initials=excluded.title_initials, artist_pinyin=excluded.artist_pinyin, artist_initials=excluded.artist_initials, file_size=excluded.file_size, modified_at=excluded.modified_at"
                try statement("INSERT INTO tracks(relative_path, title, display_title, artist, album, artwork, warning, position, title_pinyin, title_initials, artist_pinyin, artist_initials, file_size, modified_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)" + conflict, database) { row in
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
                SELECT relative_path FROM tracks
                WHERE EXISTS(SELECT 1 FROM library_root WHERE id=1 AND revision=?)
                AND (instr(lower(display_title), lower(?)) > 0
                  OR instr(lower(coalesce(artist, '未知艺术家')), lower(?)) > 0
                  OR (?4 <> '' AND (instr(title_pinyin, ?4) > 0 OR instr(title_initials, ?4) > 0
                    OR instr(artist_pinyin, ?4) > 0 OR instr(artist_initials, ?4) > 0)))
                ORDER BY position
                """, database) { row in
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
                    result.append(LibraryTrack(relativePath: path))
                }
                return result
            }
        }
    }

    private func withConnection<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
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
        let version = try statement("PRAGMA user_version", database) { row -> Int32 in
            try check(sqlite3_step(row), expected: SQLITE_ROW, database)
            return sqlite3_column_int(row, 0)
        }
        guard version <= 3 else { throw LibraryIndexError.unsupportedVersion }
        if version == 0 {
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                try execute("CREATE TABLE library_root(id INTEGER PRIMARY KEY CHECK(id=1), name TEXT NOT NULL, bookmark BLOB NOT NULL, revision TEXT NOT NULL)", database)
                try execute("CREATE TABLE tracks(relative_path TEXT PRIMARY KEY, title TEXT, display_title TEXT NOT NULL, artist TEXT, album TEXT, artwork BLOB, warning INTEGER NOT NULL, position INTEGER NOT NULL, title_pinyin TEXT NOT NULL, title_initials TEXT NOT NULL, artist_pinyin TEXT NOT NULL, artist_initials TEXT NOT NULL, file_size INTEGER, modified_at REAL)", database)
                try execute("PRAGMA user_version=3", database)
            }
        } else if version == 1 || version == 2 {
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                if version == 1 { try migrateSearchKeys(database) }
                try execute("ALTER TABLE tracks ADD COLUMN file_size INTEGER", database)
                try execute("ALTER TABLE tracks ADD COLUMN modified_at REAL", database)
                try Task.checkCancellation()
                try execute("PRAGMA user_version=3", database)
            }
        }
        return try body(database)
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


    private func transaction<T>(_ database: OpaquePointer, begin: String, _ body: () throws -> T) throws -> T {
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

    private func statement<T>(_ sql: String, _ database: OpaquePointer, _ body: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        try check(sqlite3_prepare_v2(database, sql, -1, &pointer, nil), database)
        guard let pointer else { throw LibraryIndexError.databaseUnavailable }
        defer { sqlite3_finalize(pointer) }
        return try body(pointer)
    }

    private func execute(_ sql: String, _ database: OpaquePointer) throws { try check(sqlite3_exec(database, sql, nil, nil, nil), database) }
    private func check(_ status: Int32, expected: Int32 = SQLITE_OK, _ database: OpaquePointer) throws {
        guard status == expected else { throw failure(database) }
    }
    private func failure(_ database: OpaquePointer) -> LibraryIndexError {
        AppLog.persistence.error("SQLite index operation failed; code \(sqlite3_errcode(database))")
        return .databaseUnavailable
    }
    private func bind(_ value: String?, to index: Int32, _ row: OpaquePointer, _ database: OpaquePointer) throws {
        guard let value else { return try check(sqlite3_bind_null(row, index), database) }
        guard let length = Int32(exactly: value.utf8.count) else { throw LibraryIndexError.invalidRecord }
        let status = value.withCString { sqlite3_bind_text(row, index, $0, length, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        try check(status, database)
    }
    private func bind(_ value: Data?, to index: Int32, _ row: OpaquePointer, _ database: OpaquePointer) throws {
        guard let value else { return try check(sqlite3_bind_null(row, index), database) }
        if value.isEmpty { return try check(sqlite3_bind_zeroblob(row, index, 0), database) }
        guard let length = Int32(exactly: value.count) else { throw LibraryIndexError.invalidRecord }
        let status = value.withUnsafeBytes { sqlite3_bind_blob(row, index, $0.baseAddress, length, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        try check(status, database)
    }
    private func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(row, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }
    private func blob(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(row, column))
        guard count > 0, let pointer = sqlite3_column_blob(row, column) else { return Data() }
        return Data(bytes: pointer, count: count)
    }
    private func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && !path.contains("\0") && !parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}
