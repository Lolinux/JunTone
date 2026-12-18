import Foundation
import SQLite3

struct SongSupplement: Equatable, Sendable {
    var album: String?
    var year: Int?
    var artwork: Data?

    var fields: [String] {
        [album == nil ? nil : "专辑", year == nil ? nil : "发行年份", artwork == nil ? nil : "封面"].compactMap { $0 }
    }

    func applying(to original: TrackMetadata) -> TrackMetadata {
        TrackMetadata(title: original.title, artist: original.artist, album: album ?? original.album,
                      artwork: artwork ?? original.artwork, hasReadWarning: original.hasReadWarning,
                      albumArtist: original.albumArtist, discNumber: original.discNumber, trackNumber: original.trackNumber,
                      supplement: self)
    }
}

extension SQLiteLibraryIndex {
    func createSongSupplements(_ db: OpaquePointer) throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS song_supplements(
              source_id TEXT NOT NULL, relative_path TEXT NOT NULL,
              album TEXT, year INTEGER, artwork BLOB, pinyin TEXT, initials TEXT,
              PRIMARY KEY(source_id, relative_path),
              FOREIGN KEY(source_id, relative_path) REFERENCES tracks(source_id, relative_path) ON DELETE CASCADE
            );
            CREATE TRIGGER IF NOT EXISTS invalidate_song_supplement
            AFTER UPDATE OF file_size, modified_at, title, artist ON tracks
            WHEN OLD.file_size IS NOT NEW.file_size OR OLD.modified_at IS NOT NEW.modified_at
                 OR OLD.title IS NOT NEW.title OR OLD.artist IS NOT NEW.artist
            BEGIN
              DELETE FROM song_supplements WHERE source_id=OLD.source_id AND relative_path=OLD.relative_path;
            END;
            """, db)
    }

    /// Read back only the changed row. The scan cache always contains file tags alone.
    func saveSupplement(_ value: SongSupplement?, track: LibraryTrack,
                        revision: String) throws -> (String, TrackMetadata) {
        guard let source = track.sourceID else { throw LibraryIndexError.invalidRecord }
        let next = UUID().uuidString
        let key = value?.album.map(RomanizedSearchKey.init)
        return try withConnection { db in
            try transaction(db, begin: "BEGIN IMMEDIATE") {
                try statement("UPDATE library_root SET revision=? WHERE id=? AND revision=?", db) { row in
                    try bind(next, to: 1, row, db)
                    try bind(source, to: 2, row, db)
                    try bind(revision, to: 3, row, db)
                    try check(sqlite3_step(row), expected: SQLITE_DONE, db)
                    guard sqlite3_changes(db) == 1 else { throw LibraryIndexError.staleIndex }
                }
                let raw = try statement("""
                    SELECT title,artist,album,artwork,warning,album_artist,disc_number,track_number
                    FROM tracks WHERE source_id=? AND relative_path=?
                    """, db) { row in
                    try bind(source, to: 1, row, db)
                    try bind(track.relativePath, to: 2, row, db)
                    guard sqlite3_step(row) == SQLITE_ROW else { throw LibraryIndexError.staleIndex }
                    return trackMetadata(row, startingAt: 0, albumFields: 5)
                }
                if let value {
                    guard !value.fields.isEmpty, (value.album?.utf8.count ?? 0) <= 1024,
                          (value.artwork?.count ?? 0) <= 1024 * 1024,
                          (1000...9999).contains(value.year ?? 1000) else { throw LibraryIndexError.invalidRecord }
                    try statement("""
                        INSERT OR REPLACE INTO song_supplements
                        (source_id,relative_path,album,year,artwork,pinyin,initials) VALUES (?,?,?,?,?,?,?)
                        """, db) { row in
                        try bind(source, to: 1, row, db)
                        try bind(track.relativePath, to: 2, row, db)
                        try bind(value.album, to: 3, row, db)
                        try bindNumber(value.year, to: 4, row, db)
                        try bind(value.artwork, to: 5, row, db)
                        try bind(key?.full, to: 6, row, db)
                        try bind(key?.initials, to: 7, row, db)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, db)
                    }
                } else {
                    try statement("DELETE FROM song_supplements WHERE source_id=? AND relative_path=?", db) { row in
                        try bind(source, to: 1, row, db)
                        try bind(track.relativePath, to: 2, row, db)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, db)
                    }
                }
                try Task.checkCancellation()
                return (next, value?.applying(to: raw) ?? raw)
            }
        }
    }
}
