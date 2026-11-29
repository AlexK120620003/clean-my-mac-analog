import Foundation

// WP8: which browsers we know, where they keep their data and what each kind of data means.
// Paths follow PLAN.md 2.8. Everything here is pure data; discovery lives in BrowserLocator.

/// Browser families share one on-disk layout each.
public enum BrowserEngine: String, Sendable, Codable, Hashable {
    /// Chrome, Edge, Brave, Arc, Vivaldi, Opera, Chromium: SQLite files inside each profile folder.
    case chromium
    /// `places.sqlite`, `cookies.sqlite`, `formhistory.sqlite` inside each profile folder.
    case firefox
    /// `~/Library/Safari`, readable only with Full Disk Access.
    case safari
}

public struct BrowserDefinition: Sendable, Hashable, Identifiable {
    /// Stable identifier, e.g. "chrome".
    public let id: String
    public let name: String
    public let bundleID: String
    public let engine: BrowserEngine
    /// Folder that holds the profiles, "~"-relative.
    public let supportPath: String
    /// Folder that holds per-profile caches, "~"-relative. Chromium and Firefox keep the HTTP
    /// cache outside the profile, under `~/Library/Caches`.
    public let cachePath: String?
    public let symbol: String

    public init(id: String, name: String, bundleID: String, engine: BrowserEngine, supportPath: String, cachePath: String?, symbol: String) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.engine = engine
        self.supportPath = supportPath
        self.cachePath = cachePath
        self.symbol = symbol
    }

    public static let safari = BrowserDefinition(
        id: "safari", name: "Safari", bundleID: "com.apple.Safari", engine: .safari,
        supportPath: "~/Library/Safari", cachePath: "~/Library/Caches/com.apple.Safari", symbol: "safari"
    )

    public static let firefox = BrowserDefinition(
        id: "firefox", name: "Firefox", bundleID: "org.mozilla.firefox", engine: .firefox,
        supportPath: "~/Library/Application Support/Firefox/Profiles", cachePath: "~/Library/Caches/Firefox/Profiles", symbol: "flame"
    )

    private static func chromium(_ id: String, _ name: String, _ bundleID: String, _ folder: String, cache: String? = nil, symbol: String = "globe") -> BrowserDefinition {
        BrowserDefinition(id: id, name: name, bundleID: bundleID, engine: .chromium,
                          supportPath: "~/Library/Application Support/" + folder,
                          cachePath: "~/Library/Caches/" + (cache ?? folder), symbol: symbol)
    }

    /// Every browser the Privacy screen looks for, in display order.
    public static let all: [BrowserDefinition] = [
        .safari,
        chromium("chrome", "Google Chrome", "com.google.Chrome", "Google/Chrome"),
        chromium("arc", "Arc", "company.thebrowser.Browser", "Arc/User Data", symbol: "globe.europe.africa"),
        chromium("dia", "Dia", "company.thebrowser.dia", "Dia/User Data", symbol: "globe.europe.africa"),
        chromium("brave", "Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser", symbol: "shield.lefthalf.filled"),
        chromium("edge", "Microsoft Edge", "com.microsoft.edgemac", "Microsoft Edge", symbol: "globe.americas"),
        chromium("vivaldi", "Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
        chromium("opera", "Opera", "com.operasoftware.Opera", "com.operasoftware.Opera"),
        chromium("chromium", "Chromium", "org.chromium.Chromium", "Chromium"),
        .firefox,
    ]
}

/// The kinds of browsing data the screen offers. Not every engine has every kind.
public enum BrowserDataKind: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case history
    case downloads
    case cookies
    case cache
    case autofill

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .history: "History"
        case .downloads: "Downloads list"
        case .cookies: "Cookies"
        case .cache: "Cache"
        case .autofill: "Autofill form entries"
        }
    }

    /// Noun for the entry count ("42,118 pages").
    public var unit: String {
        switch self {
        case .history: "pages"
        case .downloads: "entries"
        case .cookies: "cookies"
        case .cache: "files"
        case .autofill: "entries"
        }
    }

    public var symbol: String {
        switch self {
        case .history: "clock.arrow.circlepath"
        case .downloads: "arrow.down.circle"
        case .cookies: "person.crop.circle.badge.checkmark"
        case .cache: "internaldrive"
        case .autofill: "character.cursor.ibeam"
        }
    }

    /// Cache rebuilds itself (Safe, pre-selected). Cookies sign you out of every site (Caution).
    public var risk: Risk {
        switch self {
        case .cache: .safe
        case .cookies: .caution
        case .history, .downloads, .autofill: .review
        }
    }

    public var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// A file or folder that goes to the Trash when its kind is cleared.
public struct PrivacyFile: Sendable, Hashable {
    public let url: URL
    public let sizeBytes: Int64
    public let isDirectory: Bool

    public init(url: URL, sizeBytes: Int64, isDirectory: Bool) {
        self.url = url
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
    }
}

/// One statement of an in-place database edit. Skipped when `table` does not exist, because
/// browser schemas differ between versions.
public struct SQLStatement: Sendable, Hashable {
    public let sql: String
    public let table: String

    public init(_ sql: String, table: String) {
        self.sql = sql
        self.table = table
    }
}

/// Edits a browser database in place (used where the data shares a file with something the
/// user wants to keep: Firefox history lives next to bookmarks, Chromium autofill next to cards).
/// Runs in one transaction. Cannot be undone, so the UI says so.
public struct SQLCleanupJob: Sendable, Hashable {
    public let database: URL
    public let statements: [SQLStatement]
    /// For the log and error messages, e.g. "Firefox history".
    public let label: String

    public init(database: URL, statements: [SQLStatement], label: String) {
        self.database = database
        self.statements = statements
        self.label = label
    }
}

/// How to count the entries behind one kind of data. Counts are informational only.
public enum PrivacyCount: Sendable, Hashable {
    /// `SELECT COUNT(*)` against a SQLite file, opened read-only.
    case sqlite(database: URL, query: String)
    /// Number of elements in a top-level array of a property list (Safari Downloads.plist).
    case plistArray(file: URL, key: String)
    /// Safari `Cookies.binarycookies`.
    case binaryCookies(file: URL)
    /// A Finder / Apple menu recent items list (`.sfl3`, `.sfl2`).
    case sharedFileList(file: URL)
}
