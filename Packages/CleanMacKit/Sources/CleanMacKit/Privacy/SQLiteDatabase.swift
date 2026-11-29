import Foundation
import SQLite3

/// Minimal SQLite wrapper for the Privacy module (browser databases, TCC.db). Not thread-safe;
/// open, use and drop a connection on one thread.
final class SQLiteDatabase {
    enum Mode {
        /// Read-only and `immutable=1`: no locks, so it works while the browser has the file open
        /// (WAL content may be missed, fine for counts).
        case snapshot
        /// Read-write for in-place edits. Fails with "database is locked" while the owner runs.
        case readWrite
    }

    struct Failure: Error, LocalizedError, Equatable {
        let code: Int32
        let message: String
        var errorDescription: String? { message }

        /// SQLITE_AUTH or SQLITE_CANTOPEN / SQLITE_PERM: typically TCC refusing the open.
        var isAccessDenied: Bool {
            code == SQLITE_AUTH || code == SQLITE_PERM || code == SQLITE_CANTOPEN
        }
    }

    private var handle: OpaquePointer?

    init(url: URL, mode: Mode) throws {
        let flags: Int32
        let path: String
        switch mode {
        case .snapshot:
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
            path = Self.immutableURI(url)
        case .readWrite:
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
            path = url.path
        }
        var db: OpaquePointer?
        let status = sqlite3_open_v2(path, &db, flags, nil)
        guard status == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open \(url.lastPathComponent)"
            if let db { sqlite3_close_v2(db) }
            throw Failure(code: status, message: message)
        }
        handle = db
        sqlite3_busy_timeout(db, 2_000)
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    /// "file:///path%20with%20spaces/History?immutable=1".
    static func immutableURI(_ url: URL) -> String {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        return components.string ?? "file:\(url.path)?immutable=1"
    }

    private var errorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"
    }

    private func failure(_ code: Int32) -> Failure {
        Failure(code: code, message: errorMessage)
    }

    /// Runs statements without results.
    func execute(_ sql: String) throws {
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw failure(status) }
    }

    /// Calls `row` for every result row.
    func query(_ sql: String, row: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw failure(prepared) }
        defer { sqlite3_finalize(statement) }
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure(step) }
            try row(statement)
        }
    }

    /// First column of the first row as an integer.
    func scalarInt(_ sql: String) throws -> Int? {
        var value: Int?
        try query(sql) { statement in
            if value == nil, sqlite3_column_type(statement, 0) != SQLITE_NULL {
                value = Int(sqlite3_column_int64(statement, 0))
            }
        }
        return value
    }

    func tableExists(_ name: String) throws -> Bool {
        // Table names come from our own catalog; quote them anyway.
        let quoted = name.replacingOccurrences(of: "'", with: "''")
        return try (scalarInt("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = '\(quoted)'") ?? 0) > 0
    }

    func columns(of table: String) throws -> Set<String> {
        var names = Set<String>()
        let quoted = table.replacingOccurrences(of: "\"", with: "\"\"")
        try query("PRAGMA table_info(\"\(quoted)\")") { statement in
            if let text = sqlite3_column_text(statement, 1) { names.insert(String(cString: text)) }
        }
        return names
    }

    static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL, let text = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: text)
    }

    static func int(_ statement: OpaquePointer, _ column: Int32) -> Int64? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, column)
    }
}
