import Foundation
import SQLite3

extension SQLiteLibraryIndex: PlaybackHistoryStoring {
    static let historyLimit = 1_000

    func createHistoryTable(_ database: OpaquePointer) throws {
        try execute("""
            CREATE TABLE playback_history(
                position INTEGER PRIMARY KEY,
                id TEXT NOT NULL UNIQUE,
                source_id TEXT NOT NULL,
                relative_path TEXT NOT NULL,
                title TEXT NOT NULL,
                artist TEXT,
                album TEXT,
                played_at REAL NOT NULL
            )
            """, database)
    }

    func loadHistory() throws -> [PlaybackHistoryEntry] {
        try withConnection { try readHistory($0) }
    }

    func appendHistory(_ entry: PlaybackHistoryEntry) throws -> [PlaybackHistoryEntry] {
        guard let source = entry.track.sourceID, !source.isEmpty, !source.contains("\0"),
              validPath(entry.track.relativePath), entry.playedAt.timeIntervalSince1970.isFinite else {
            throw LibraryIndexError.invalidRecord
        }
        return try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                try statement("INSERT INTO playback_history(id,source_id,relative_path,title,artist,album,played_at) VALUES(?,?,?,?,?,?,?)", database) { row in
                    try bind(entry.id.uuidString, to: 1, row, database)
                    try bind(source, to: 2, row, database)
                    try bind(entry.track.relativePath, to: 3, row, database)
                    try bind(entry.title, to: 4, row, database)
                    try bind(entry.artist, to: 5, row, database)
                    try bind(entry.album, to: 6, row, database)
                    try check(sqlite3_bind_double(row, 7, entry.playedAt.timeIntervalSince1970), database)
                    try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                }
                try execute("DELETE FROM playback_history WHERE position <= (SELECT position FROM playback_history ORDER BY position DESC LIMIT 1 OFFSET \(Self.historyLimit))", database)
                return try readHistory(database)
            }
        }
    }

    func clearHistory() throws {
        try withConnection { database in try execute("DELETE FROM playback_history", database) }
    }

    private func readHistory(_ database: OpaquePointer) throws -> [PlaybackHistoryEntry] {
        try statement("SELECT id,source_id,relative_path,title,artist,album,played_at FROM playback_history ORDER BY position DESC LIMIT \(Self.historyLimit)", database) { row in
            var entries: [PlaybackHistoryEntry] = []
            while true {
                try Task.checkCancellation()
                let status = sqlite3_step(row)
                if status == SQLITE_DONE { return entries }
                try check(status, expected: SQLITE_ROW, database)
                guard let id = text(row, 0).flatMap(UUID.init(uuidString:)), let source = text(row, 1),
                      let relative = text(row, 2), validPath(relative), let title = text(row, 3) else { throw LibraryIndexError.invalidRecord }
                let timestamp = sqlite3_column_double(row, 6)
                guard timestamp.isFinite else { throw LibraryIndexError.invalidRecord }
                entries.append(PlaybackHistoryEntry(id: id, track: LibraryTrack(relativePath: relative, sourceID: source),
                    title: title, artist: text(row, 4), album: text(row, 5), playedAt: Date(timeIntervalSince1970: timestamp)))
            }
        }
    }
}
