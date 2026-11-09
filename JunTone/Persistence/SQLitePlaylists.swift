import Foundation
import SQLite3

/// Same actor/connection policy as the library, with a separate transaction and
/// revision for each saved list. Items deliberately have no source/track FK:
/// rescans, missing files and removed sources must not erase a saved selection.
extension SQLiteLibraryIndex: PlaylistStoring {
    func createPlaylistTables(_ database: OpaquePointer) throws {
        try execute("CREATE TABLE playlists(id TEXT PRIMARY KEY, name TEXT NOT NULL, revision TEXT NOT NULL, position INTEGER NOT NULL)", database)
        try execute("CREATE TABLE playlist_items(playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE, position INTEGER NOT NULL, source_id TEXT NOT NULL, relative_path TEXT NOT NULL, title TEXT, artist TEXT, album TEXT, source_name TEXT NOT NULL, PRIMARY KEY(playlist_id,source_id,relative_path), UNIQUE(playlist_id,position))", database)
    }

    func loadPlaylists() throws -> [SavedPlaylist] {
        try withConnection { database in
            try transaction(database, begin: "BEGIN") { try readPlaylists(database) }
        }
    }

    func editPlaylist(_ edit: PlaylistEdit) throws -> [SavedPlaylist] {
        try withConnection { database in
            try transaction(database, begin: "BEGIN IMMEDIATE") {
                let lists = try readPlaylists(database)
                switch edit {
                case let .create(id, rawName):
                    let name = try checkedPlaylistName(rawName, lists: lists)
                    guard !id.isEmpty, !id.contains("\0"), !lists.contains(where: { $0.id == id }) else { throw PlaylistError.stale }
                    try statement("INSERT INTO playlists VALUES(?,?,?,(SELECT coalesce(max(position),-1)+1 FROM playlists))", database) { row in
                        try bind(id, to: 1, row, database)
                        try bind(name, to: 2, row, database)
                        try bind(UUID().uuidString, to: 3, row, database)
                        try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                    }
                default:
                    let identity: (String, String)
                    switch edit {
                    case let .rename(id, revision, _), let .delete(id, revision), let .insert(id, revision, _, _),
                         let .remove(id, revision, _), let .reorder(id, revision, _): identity = (id, revision)
                    case .create: throw PlaylistError.stale
                    }
                    guard var list = lists.first(where: { $0.id == identity.0 }), list.revision == identity.1 else { throw PlaylistError.stale }
                    let old = list
                    switch edit {
                    case let .rename(_, _, name): list.name = try checkedPlaylistName(name, lists: lists, except: list.id)
                    case .delete:
                        try statement("DELETE FROM playlists WHERE id=?", database) { row in
                            try bind(list.id, to: 1, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    case let .insert(_, _, incoming, at):
                        let position = at ?? list.items.count
                        guard !incoming.isEmpty, (0...list.items.count).contains(position) else { throw PlaylistError.invalidItems }
                        try validatePlaylistItems(incoming, database)
                        var seen = Set(list.items.map(\.id))
                        let additions = incoming.filter { seen.insert($0.id).inserted }
                        list.items.insert(contentsOf: additions, at: position)
                    case let .remove(_, _, ids):
                        guard ids.isSubset(of: Set(list.items.map(\.id))) else { throw PlaylistError.stale }
                        list.items.removeAll { ids.contains($0.id) }
                    case let .reorder(_, _, order):
                        let indexed = Dictionary(uniqueKeysWithValues: list.items.map { ($0.id, $0) })
                        guard order.count == list.items.count, Set(order) == Set(indexed.keys) else { throw PlaylistError.stale }
                        list.items = order.compactMap { indexed[$0] }
                    case .create: throw PlaylistError.stale
                    }
                    if list != old {
                        if list.items != old.items { try writePlaylistItems(list, database) }
                        try statement("UPDATE playlists SET name=?,revision=? WHERE id=?", database) { row in
                            try bind(list.name, to: 1, row, database)
                            try bind(UUID().uuidString, to: 2, row, database)
                            try bind(list.id, to: 3, row, database)
                            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
                        }
                    }
                }
                try Task.checkCancellation()
                return try readPlaylists(database)
            }
        }
    }

    private func checkedPlaylistName(_ name: String, lists: [SavedPlaylist], except id: String? = nil) throws -> String {
        try SavedPlaylist.uniqueName(name, existing: lists.filter { $0.id != id }.map(\.name))
    }

    private func validatePlaylistItems(_ items: [PlaylistItem], _ database: OpaquePointer) throws {
        try statement("SELECT 1 FROM tracks t WHERE source_id=? AND relative_path=? AND NOT EXISTS(SELECT 1 FROM excluded_tracks e WHERE e.source_id=t.source_id AND e.relative_path=t.relative_path)", database) { row in
            for item in items {
                try Task.checkCancellation()
                guard let source = item.track.sourceID, validPath(item.track.relativePath) else { throw PlaylistError.invalidItems }
                try check(sqlite3_reset(row), database)
                try bind(source, to: 1, row, database)
                try bind(item.track.relativePath, to: 2, row, database)
                let result = sqlite3_step(row)
                guard result == SQLITE_ROW else {
                    if result == SQLITE_DONE { throw PlaylistError.invalidItems }
                    throw failure(database)
                }
            }
        }
    }

    private func readPlaylists(_ database: OpaquePointer) throws -> [SavedPlaylist] {
        var lists: [SavedPlaylist] = []
        try statement("SELECT id,name,revision FROM playlists ORDER BY position,id", database) { row in
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(row)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw failure(database) }
                guard let id = text(row,0), let name = text(row,1), let revision = text(row,2) else { throw LibraryIndexError.invalidRecord }
                lists.append(SavedPlaylist(id: id, name: name, revision: revision))
            }
        }
        let positions = Dictionary(uniqueKeysWithValues: lists.enumerated().map { ($0.element.id, $0.offset) })
        try statement("SELECT playlist_id,source_id,relative_path,title,artist,album,source_name FROM playlist_items ORDER BY playlist_id,position", database) { row in
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(row)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw failure(database) }
                guard let id = text(row,0), let position = positions[id], let source = text(row,1),
                      let path = text(row,2), validPath(path), let sourceName = text(row,6) else { throw LibraryIndexError.invalidRecord }
                lists[position].items.append(PlaylistItem(track: LibraryTrack(relativePath: path, sourceID: source), title: text(row,3), artist: text(row,4), album: text(row,5), sourceName: sourceName))
            }
        }
        return lists
    }

    private func writePlaylistItems(_ list: SavedPlaylist, _ database: OpaquePointer) throws {
        try statement("DELETE FROM playlist_items WHERE playlist_id=?", database) { row in
            try bind(list.id, to: 1, row, database)
            try check(sqlite3_step(row), expected: SQLITE_DONE, database)
        }
        try statement("INSERT INTO playlist_items VALUES(?,?,?,?,?,?,?,?)", database) { row in
            for (position, item) in list.items.enumerated() {
                try Task.checkCancellation()
                guard let source = item.track.sourceID, validPath(item.track.relativePath) else { throw PlaylistError.invalidItems }
                try check(sqlite3_reset(row), database)
                try check(sqlite3_clear_bindings(row), database)
                try bind(list.id, to: 1, row, database)
                try check(sqlite3_bind_int64(row, 2, Int64(position)), database)
                try bind(source, to: 3, row, database)
                try bind(item.track.relativePath, to: 4, row, database)
                try bind(item.title, to: 5, row, database)
                try bind(item.artist, to: 6, row, database)
                try bind(item.album, to: 7, row, database)
                try bind(item.sourceName, to: 8, row, database)
                try check(sqlite3_step(row), expected: SQLITE_DONE, database)
            }
        }
    }
}
