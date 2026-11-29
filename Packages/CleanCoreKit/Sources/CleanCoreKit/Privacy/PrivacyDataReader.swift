import Foundation

/// Reads browser databases and small files for the Privacy screen. The macOS implementation
/// (`MacPrivacyData`, CleanMacKit) uses SQLite; tests and demo mode use stand-ins.
public protocol PrivacyDataReader: Sendable {
    /// Runs a read-only counting query. nil when the database cannot be opened or read
    /// (missing, locked, no Full Disk Access, unknown table).
    func sqliteCount(database: URL, query: String) -> Int?
    /// File contents, nil when unreadable. Only used for small files (plists, cookie stores).
    func contents(of url: URL) -> Data?
    /// Evaluates a count. Has a default implementation; demo readers override it.
    func count(_ spec: PrivacyCount) -> Int?
}

public extension PrivacyDataReader {
    func count(_ spec: PrivacyCount) -> Int? {
        switch spec {
        case let .sqlite(database, query):
            return sqliteCount(database: database, query: query)
        case let .plistArray(file, key):
            return contents(of: file).flatMap { PrivacyParsers.plistArrayCount($0, key: key) }
        case let .binaryCookies(file):
            return contents(of: file).flatMap(PrivacyParsers.binaryCookiesCount)
        case let .sharedFileList(file):
            return contents(of: file).flatMap(PrivacyParsers.sharedFileListCount)
        }
    }
}

/// Reader that never finds anything. For contexts where counts do not matter.
public struct NullPrivacyDataReader: PrivacyDataReader {
    public init() {}
    public func sqliteCount(database: URL, query: String) -> Int? { nil }
    public func contents(of url: URL) -> Data? { nil }
}

/// Pure parsers for the non-SQLite formats.
public enum PrivacyParsers {
    /// Count of `key`'s array in a property list whose root is a dictionary.
    public static func plistArrayCount(_ data: Data, key: String) -> Int? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        return (root[key] as? [Any])?.count
    }

    /// Safari `Cookies.binarycookies`: "cook", page count (UInt32 BE), page sizes (UInt32 BE),
    /// then pages. Each page starts with 0x00000100 and its cookie count (UInt32 LE).
    public static func binaryCookiesCount(_ data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0] == 0x63, bytes[1] == 0x6F, bytes[2] == 0x6F, bytes[3] == 0x6B else { return nil }
        func bigEndian(_ at: Int) -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            return Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        }
        func littleEndian(_ at: Int) -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            return Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
        }
        guard let pages = bigEndian(4), pages >= 0, pages < 100_000 else { return nil }
        var offset = 8 + pages * 4
        var total = 0
        for page in 0..<pages {
            guard let size = bigEndian(8 + page * 4), let count = littleEndian(offset + 4) else { return nil }
            total += count
            offset += size
        }
        return total
    }

    /// Finder / Apple menu recent items lists are keyed archives of `SFLListItem`s. Each item
    /// carries its target as a "Bookmark" blob, so counting dictionaries with that key counts
    /// the items without decoding private classes.
    public static func sharedFileListCount(_ data: Data) -> Int? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let objects = root["$objects"] as? [Any] else { return nil }
        return objects.reduce(0) { count, object in
            guard let dict = object as? [String: Any], dict["Bookmark"] != nil else { return count }
            return count + 1
        }
    }
}
