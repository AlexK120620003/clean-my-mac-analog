import AppKit
import CleanCoreKit
import Foundation
import SQLite3

/// SQLite-backed reading and editing for the Privacy screen (WP8): entry counts in browser
/// databases, in-place cleanup jobs and the `access` table of TCC.db.
public struct MacPrivacyData: PrivacyDataReader, SQLiteCleaning, TCCDatabaseReading {
    /// Small files only: plists and cookie stores. Anything larger is not counted.
    static let maxContentBytes = 64 * 1_024 * 1_024

    public init() {}

    // MARK: PrivacyDataReader

    public func sqliteCount(database: URL, query: String) -> Int? {
        guard FileManager.default.fileExists(atPath: database.path),
              let db = try? SQLiteDatabase(url: database, mode: .snapshot) else { return nil }
        return try? db.scalarInt(query)
    }

    public func contents(of url: URL) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maxContentBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    // MARK: SQLiteCleaning

    public func run(_ job: SQLCleanupJob) throws {
        let db = try SQLiteDatabase(url: job.database, mode: .readWrite)
        // IMMEDIATE takes the write lock up front, so a running browser fails here, not halfway.
        try db.execute("BEGIN IMMEDIATE")
        do {
            for statement in job.statements {
                if try db.tableExists(statement.table) { try db.execute(statement.sql) }
            }
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
        // Deleted rows stay in free pages until the file is rebuilt; VACUUM drops them for real.
        try? db.execute("VACUUM")
    }

    // MARK: TCCDatabaseReading

    public func rows(in database: URL) throws -> [TCCRow] {
        let fd = open(database.path, O_RDONLY)
        if fd < 0 {
            if errno == EPERM || errno == EACCES { throw TCCReadError.noAccess }
            if errno == ENOENT {
                // macOS hides com.apple.TCC itself from processes without Full Disk Access, so a
                // missing file only means "no decisions" when its folder is visible.
                var info = stat()
                if stat(database.deletingLastPathComponent().path, &info) == 0 { return [] }
                throw TCCReadError.noAccess
            }
            throw TCCReadError.unreadable(String(cString: strerror(errno)))
        }
        close(fd)
        do {
            let db = try SQLiteDatabase(url: database, mode: .snapshot)
            let columns = try db.columns(of: "access")
            guard columns.contains("service"), columns.contains("client") else {
                throw TCCReadError.unreadable("Unknown TCC.db layout")
            }
            // auth_value since macOS 11; older databases had a boolean "allowed".
            let auth = columns.contains("auth_value") ? "auth_value" : columns.contains("allowed") ? "allowed * 2" : "1"
            let type = columns.contains("client_type") ? "client_type" : "0"
            let modified = columns.contains("last_modified") ? "last_modified" : "NULL"
            let indirect = columns.contains("indirect_object_identifier") ? "indirect_object_identifier" : "NULL"
            var rows: [TCCRow] = []
            try db.query("SELECT service, client, \(type), \(auth), \(modified), \(indirect) FROM access") { statement in
                guard let service = SQLiteDatabase.text(statement, 0), let client = SQLiteDatabase.text(statement, 1) else { return }
                let target = SQLiteDatabase.text(statement, 5)
                rows.append(TCCRow(
                    service: service, client: client,
                    clientType: Int(SQLiteDatabase.int(statement, 2) ?? 0),
                    authValue: Int(SQLiteDatabase.int(statement, 3) ?? 1),
                    lastModified: SQLiteDatabase.int(statement, 4),
                    // "UNUSED" marks rows without an Automation target.
                    indirectObject: target == "UNUSED" ? nil : target
                ))
            }
            return rows
        } catch let error as TCCReadError {
            throw error
        } catch let error as SQLiteDatabase.Failure {
            throw error.isAccessDenied ? TCCReadError.noAccess : TCCReadError.unreadable(error.message)
        }
    }
}

/// Display names for bundle identifiers and executable paths (TCC clients, recent items lists).
public enum AppNames {
    /// "us.zoom.xos" -> "zoom.us"; nil when no app with that identifier is installed.
    @MainActor
    public static func name(forBundleID bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// "/usr/local/bin/skhd" -> "skhd".
    public static func name(forPath path: String) -> String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }

    @MainActor
    public static func icon(forBundleID bundleID: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
