import CleanCoreKit
@testable import CleanMacKit
import Foundation
import Testing

@Suite("MacPrivacyData")
struct MacPrivacyDataTests {
    /// A folder with spaces in its name, like "Application Support".
    func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("privacy test \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func makeDatabase(_ url: URL, _ sql: String) throws {
        let db = try SQLiteDatabase(url: url, mode: .readWrite)
        try db.execute(sql)
    }

    @Test func countsInAPathWithSpaces() throws {
        let folder = try makeFolder()
        let history = folder.appendingPathComponent("History")
        // readWrite does not create files; SQLite needs CREATE, so make an empty file first.
        FileManager.default.createFile(atPath: history.path, contents: nil)
        try makeDatabase(history, """
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT);
            INSERT INTO urls (url) VALUES ('https://a'), ('https://b'), ('https://c');
            """)
        #expect(MacPrivacyData().sqliteCount(database: history, query: "SELECT COUNT(*) FROM urls") == 3)
        #expect(MacPrivacyData().sqliteCount(database: history, query: "SELECT COUNT(*) FROM nope") == nil)
        #expect(MacPrivacyData().sqliteCount(database: folder.appendingPathComponent("missing"), query: "SELECT 1") == nil)
    }

    @Test func cleanupJobSkipsMissingTablesAndKeepsOthers() throws {
        let folder = try makeFolder()
        let places = folder.appendingPathComponent("places.sqlite")
        FileManager.default.createFile(atPath: places.path, contents: nil)
        try makeDatabase(places, """
            CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER, last_visit_date INTEGER, origin_id INTEGER);
            CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, place_id INTEGER);
            CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, fk INTEGER);
            CREATE TABLE moz_keywords (id INTEGER PRIMARY KEY, place_id INTEGER);
            CREATE TABLE moz_origins (id INTEGER PRIMARY KEY, host TEXT);
            INSERT INTO moz_origins VALUES (1, 'kept.example'), (2, 'gone.example');
            INSERT INTO moz_places VALUES (1, 'https://kept.example', 5, 100, 1), (2, 'https://gone.example', 9, 200, 2);
            INSERT INTO moz_historyvisits (place_id) VALUES (1), (2), (2);
            INSERT INTO moz_bookmarks (fk) VALUES (1);
            """)
        let job = SQLCleanupJob(database: places, statements: BrowserLocator.firefoxHistoryStatements, label: "Firefox history")
        try MacPrivacyData().run(job)

        let db = try SQLiteDatabase(url: places, mode: .snapshot)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM moz_historyvisits") == 0)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM moz_places") == 1)
        #expect(try db.scalarInt("SELECT visit_count FROM moz_places WHERE id = 1") == 0)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM moz_bookmarks") == 1)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM moz_origins") == 1)
    }

    @Test func failedStatementRollsBack() throws {
        let folder = try makeFolder()
        let file = folder.appendingPathComponent("Web Data")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        try makeDatabase(file, "CREATE TABLE autofill (name TEXT); INSERT INTO autofill VALUES ('a');")
        let job = SQLCleanupJob(database: file, statements: [
            SQLStatement("DELETE FROM autofill", table: "autofill"),
            SQLStatement("DELETE FROM autofill WHERE missing_column = 1", table: "autofill"),
        ], label: "test")
        #expect(throws: (any Error).self) { try MacPrivacyData().run(job) }
        let db = try SQLiteDatabase(url: file, mode: .snapshot)
        #expect(try db.scalarInt("SELECT COUNT(*) FROM autofill") == 1)
    }

    @Test func readsTCCAccessTable() throws {
        let folder = try makeFolder()
        let tcc = folder.appendingPathComponent("TCC.db")
        FileManager.default.createFile(atPath: tcc.path, contents: nil)
        try makeDatabase(tcc, """
            CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, auth_reason INTEGER,
                                 indirect_object_identifier TEXT, last_modified INTEGER);
            INSERT INTO access VALUES ('kTCCServiceCamera', 'us.zoom.xos', 0, 2, 2, 'UNUSED', 1764000000);
            INSERT INTO access VALUES ('kTCCServiceAppleEvents', 'com.apple.Terminal', 0, 0, 2, 'com.apple.systemevents', 1764000000);
            INSERT INTO access VALUES ('kTCCServiceAccessibility', '/usr/local/bin/skhd', 1, 2, 2, 'UNUSED', 0);
            """)
        let rows = try MacPrivacyData().rows(in: tcc)
        #expect(rows.count == 3)
        #expect(rows[0].indirectObject == nil)
        #expect(rows[1].indirectObject == "com.apple.systemevents")
        #expect(rows[1].authValue == 0)
        #expect(rows[2].clientType == 1)
        #expect(try MacPrivacyData().rows(in: folder.appendingPathComponent("absent.db")).isEmpty)
    }

    @Test func immutableURIEscapesSpaces() {
        let uri = SQLiteDatabase.immutableURI(URL(fileURLWithPath: "/Users/a/Library/Application Support/x/History"))
        #expect(uri.hasPrefix("file:"))
        #expect(uri.contains("Application%20Support"))
        #expect(uri.hasSuffix("?immutable=1"))
    }
}
