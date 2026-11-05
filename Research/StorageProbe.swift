import Foundation
import SQLite3

struct StorageFailure: Error {
    let message: String
}

/// Validate system SQLite without choosing or implementing the application's schema.
@main
struct StorageProbe {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw StorageFailure(message: "Provide a scratch database path")
        }
        let path = CommandLine.arguments[1]
        // Unique database per run; no deletion of a user's existing database.
        let url = URL(fileURLWithPath: path).appendingPathComponent("probe-\(UUID().uuidString).sqlite")
        try insertAndCheck(at: url.path)
        try reopenAndCheck(at: url.path)
        print("PASS SQLite \(String(cString: sqlite3_libversion())): transaction, uniqueness, Chinese search, close/reopen")
    }

    static func open(_ path: String) throws -> OpaquePointer {
        var database: OpaquePointer?
        let result = sqlite3_open(path, &database)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw StorageFailure(message: "sqlite3_open failed (\(result))")
        }
        return database
    }

    static func execute(_ sql: String, in database: OpaquePointer) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw StorageFailure(message: String(cString: sqlite3_errmsg(database)))
        }
    }

    static func insertAndCheck(at path: String) throws {
        let database = try open(path)
        defer { sqlite3_close(database) }
        try execute("CREATE TABLE tracks (path TEXT PRIMARY KEY, title TEXT NOT NULL)", in: database)
        try execute("BEGIN IMMEDIATE", in: database)
        do {
            try execute("INSERT INTO tracks VALUES ('音乐/空 格 & 曲目.flac', '钧天测试')", in: database)
            try execute("COMMIT", in: database)
        } catch {
            try? execute("ROLLBACK", in: database)
            throw error
        }
        let duplicate = sqlite3_exec(database, "INSERT INTO tracks VALUES ('音乐/空 格 & 曲目.flac', '重复')", nil, nil, nil)
        guard duplicate == SQLITE_CONSTRAINT else {
            throw StorageFailure(message: "Duplicate path was not rejected")
        }
    }

    static func reopenAndCheck(at path: String) throws {
        let database = try open(path)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT count(*) FROM tracks WHERE title LIKE '%钧天%'", -1, &statement, nil) == SQLITE_OK else {
            throw StorageFailure(message: "Cannot prepare Chinese search")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_int(statement, 0) == 1 else {
            throw StorageFailure(message: "Reopened database lost its row")
        }
    }
}
