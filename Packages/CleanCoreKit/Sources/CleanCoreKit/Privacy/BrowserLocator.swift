import Foundation

/// One kind of data in one browser profile: what goes to the Trash, what is edited in place,
/// and how much there is.
public struct BrowserDataItem: Sendable, Hashable, Identifiable {
    public let browserID: String
    public let profile: String
    public let kind: BrowserDataKind
    /// Existing files and folders that go to the Trash (through SafeRemover).
    public let files: [PrivacyFile]
    /// In-place database edit, when the data shares a file with something worth keeping.
    public let sql: SQLCleanupJob?
    /// Entry count, when it could be read.
    public let count: Int?
    /// Why it is safe (or not) to clear, shown next to the row.
    public let reason: String

    public init(browserID: String, profile: String, kind: BrowserDataKind, files: [PrivacyFile], sql: SQLCleanupJob?, count: Int?, reason: String) {
        self.browserID = browserID
        self.profile = profile
        self.kind = kind
        self.files = files
        self.sql = sql
        self.count = count
        self.reason = reason
    }

    public var id: String { "\(browserID)/\(profile)/\(kind.rawValue)" }
    public var sizeBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }
    public var isEmpty: Bool { files.isEmpty && sql == nil }
}

public struct BrowserProfile: Sendable, Hashable, Identifiable {
    /// Folder name ("Default", "Profile 1", "x7k2p9qa.default-release").
    public let folderName: String
    /// Name to show ("Default", "default-release").
    public let displayName: String
    public let url: URL
    public let items: [BrowserDataItem]

    public var id: String { folderName }
}

/// Everything found for one installed browser.
public struct BrowserReport: Sendable, Hashable, Identifiable {
    public let definition: BrowserDefinition
    public let profiles: [BrowserProfile]
    /// False when macOS hides the data folder (Safari without Full Disk Access).
    public let isAccessible: Bool

    public var id: String { definition.id }

    public func items(_ kind: BrowserDataKind) -> [BrowserDataItem] {
        profiles.flatMap(\.items).filter { $0.kind == kind }
    }

    /// Kinds that have something to clear, in display order.
    public var kinds: [BrowserDataKind] {
        BrowserDataKind.allCases.filter { !items($0).isEmpty }
    }

    public func bytes(_ kind: BrowserDataKind) -> Int64 {
        items(kind).reduce(0) { $0 + $1.sizeBytes }
    }

    /// Sum over profiles; nil when no profile could be counted.
    public func count(_ kind: BrowserDataKind) -> Int? {
        let counts = items(kind).compactMap(\.count)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    /// True when clearing this kind edits a database in place (cannot be undone).
    public func editsInPlace(_ kind: BrowserDataKind) -> Bool {
        items(kind).contains { $0.sql != nil }
    }

    public func reason(_ kind: BrowserDataKind) -> String {
        items(kind).first?.reason ?? ""
    }
}

/// Finds installed browsers, their profiles and the files behind each kind of data.
/// Read-only: sizes come from the file system, counts from `PrivacyDataReader`.
public struct BrowserLocator: Sendable {
    public let fileSystem: FileSystem
    public let reader: PrivacyDataReader
    public let browsers: [BrowserDefinition]

    public init(fileSystem: FileSystem, reader: PrivacyDataReader, browsers: [BrowserDefinition] = BrowserDefinition.all) {
        self.fileSystem = fileSystem
        self.reader = reader
        self.browsers = browsers
    }

    /// Browsers whose data folder exists, in catalog order.
    public func scan() -> [BrowserReport] {
        browsers.compactMap(report(for:))
    }

    public func report(for browser: BrowserDefinition) -> BrowserReport? {
        let root = url(browser.supportPath)
        guard let rootInfo = try? fileSystem.info(at: root), rootInfo.isDirectory else { return nil }
        // Without Full Disk Access macOS shows the folder but refuses to list it (Safari always,
        // other browsers' Application Support folders on recent macOS versions).
        guard (try? fileSystem.contentsOfDirectory(at: root)) != nil else {
            return BrowserReport(definition: browser, profiles: [], isAccessible: false)
        }
        let profiles: [BrowserProfile]
        switch browser.engine {
        case .safari:
            let items = safariItems(browser, root: root)
            profiles = items.isEmpty ? [] : [BrowserProfile(folderName: "Safari", displayName: "Safari", url: root, items: items)]
            return BrowserReport(definition: browser, profiles: profiles, isAccessible: true)
        case .chromium:
            profiles = chromiumProfiles(root).map { folder, url in
                BrowserProfile(folderName: folder, displayName: folder, url: url,
                               items: chromiumItems(browser, profile: url, folder: folder, cacheRoot: browser.cachePath.map(self.url)))
            }
        case .firefox:
            profiles = firefoxProfiles(root).map { folder, url in
                BrowserProfile(folderName: folder, displayName: Self.firefoxDisplayName(folder), url: url,
                               items: firefoxItems(browser, profile: url, folder: folder))
            }
        }
        // A support folder without profiles (only NativeMessagingHosts, say) is not a browser in use.
        let used = profiles.filter { !$0.items.isEmpty }
        return used.isEmpty ? nil : BrowserReport(definition: browser, profiles: used, isAccessible: true)
    }

    // MARK: Chromium

    /// "Default" and "Profile N" folders. Opera keeps a single profile in the root folder.
    func chromiumProfiles(_ root: URL) -> [(String, URL)] {
        let children = (try? fileSystem.contentsOfDirectory(at: root)) ?? []
        let profiles = children.filter { child in
            let name = child.lastPathComponent
            guard name == "Default" || name.hasPrefix("Profile ") else { return false }
            return (try? fileSystem.info(at: child))?.isDirectory == true
        }
        .sorted { Self.profileOrder($0.lastPathComponent) < Self.profileOrder($1.lastPathComponent) }
        .map { ($0.lastPathComponent, $0) }
        if profiles.isEmpty, fileSystem.exists(root.appendingPathComponent("History")) || fileSystem.exists(root.appendingPathComponent("Preferences")) {
            return [("Default", root)]
        }
        return profiles
    }

    /// "Default" first, then "Profile 1", "Profile 2", ... numerically.
    static func profileOrder(_ name: String) -> Int {
        if name == "Default" { return -1 }
        return Int(name.dropFirst("Profile ".count)) ?? Int.max
    }

    static let chromiumHistoryFiles = [
        "History", "History-journal", "Visited Links", "Top Sites", "Top Sites-journal",
        "Shortcuts", "Shortcuts-journal", "Network Action Predictor", "Network Action Predictor-journal",
    ]
    static let chromiumCookieFiles = ["Network/Cookies", "Network/Cookies-journal", "Cookies", "Cookies-journal"]

    func chromiumItems(_ browser: BrowserDefinition, profile: URL, folder: String, cacheRoot: URL?) -> [BrowserDataItem] {
        let name = browser.name
        var items: [BrowserDataItem] = []
        let history = profile.appendingPathComponent("History")

        items.append(item(browser, folder, .history,
                          files: existing(Self.chromiumHistoryFiles.map { profile.appendingPathComponent($0) }),
                          count: .sqlite(database: history, query: "SELECT COUNT(*) FROM urls"),
                          reason: "Visited pages, top sites and address bar suggestions. The downloads list lives in the same file and is cleared too."))

        if fileSystem.exists(history) {
            items.append(item(browser, folder, .downloads, files: [],
                              sql: SQLCleanupJob(database: history, statements: [
                                  SQLStatement("DELETE FROM downloads_url_chains", table: "downloads_url_chains"),
                                  SQLStatement("DELETE FROM downloads_slices", table: "downloads_slices"),
                                  SQLStatement("DELETE FROM downloads", table: "downloads"),
                              ], label: "\(name) downloads list"),
                              count: .sqlite(database: history, query: "SELECT COUNT(*) FROM downloads"),
                              reason: "The list of downloaded files. The files themselves stay where they are."))
        }

        let cookieFiles = existing(Self.chromiumCookieFiles.map { profile.appendingPathComponent($0) })
        let cookieDB = cookieFiles.first { !$0.url.lastPathComponent.hasSuffix("-journal") }?.url
        items.append(item(browser, folder, .cookies, files: cookieFiles,
                          count: cookieDB.map { .sqlite(database: $0, query: "SELECT COUNT(*) FROM cookies") },
                          reason: "Signs you out of every website in \(name)."))

        var cacheCandidates = [profile.appendingPathComponent("GPUCache")]
        if let cacheRoot {
            // Usually the cache mirrors the profile folder ("<cache>/Default"). Opera keeps its single
            // profile in the support folder itself, and its cache directly in the cache folder.
            let profileCache = profile.lastPathComponent == folder ? cacheRoot.appendingPathComponent(folder) : cacheRoot
            cacheCandidates += [profileCache.appendingPathComponent("Cache"), profileCache.appendingPathComponent("Code Cache")]
        }
        items.append(item(browser, folder, .cache, files: existing(cacheCandidates),
                          reason: "Downloaded page resources. \(name) downloads them again when needed."))

        let webData = profile.appendingPathComponent("Web Data")
        if fileSystem.exists(webData) {
            items.append(item(browser, folder, .autofill, files: [],
                              sql: SQLCleanupJob(database: webData, statements: [SQLStatement("DELETE FROM autofill", table: "autofill")],
                                                 label: "\(name) autofill entries"),
                              count: .sqlite(database: webData, query: "SELECT COUNT(*) FROM autofill"),
                              reason: "Text \(name) suggests in form fields. Saved passwords, addresses and cards stay."))
        }
        return items.filter { !$0.isEmpty }
    }

    // MARK: Firefox

    func firefoxProfiles(_ root: URL) -> [(String, URL)] {
        let children = (try? fileSystem.contentsOfDirectory(at: root)) ?? []
        return children.filter { child in
            guard (try? fileSystem.info(at: child))?.isDirectory == true else { return false }
            return ["places.sqlite", "cookies.sqlite", "prefs.js"].contains { fileSystem.exists(child.appendingPathComponent($0)) }
        }
        .map { ($0.lastPathComponent, $0) }
        .sorted { $0.0 < $1.0 }
    }

    /// "x7k2p9qa.default-release" -> "default-release".
    public static func firefoxDisplayName(_ folder: String) -> String {
        guard let dot = folder.firstIndex(of: "."), folder.index(after: dot) < folder.endIndex else { return folder }
        return String(folder[folder.index(after: dot)...])
    }

    /// Clears visits but keeps bookmarks: Firefox stores both in `places.sqlite`.
    public static let firefoxHistoryStatements = [
        SQLStatement("DELETE FROM moz_historyvisits", table: "moz_historyvisits"),
        SQLStatement("DELETE FROM moz_historyvisits_extra", table: "moz_historyvisits_extra"),
        SQLStatement("DELETE FROM moz_inputhistory", table: "moz_inputhistory"),
        SQLStatement("DELETE FROM moz_places_metadata", table: "moz_places_metadata"),
        // Annotations of pages that are not bookmarks hold the downloads list.
        SQLStatement("DELETE FROM moz_annos WHERE place_id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk NOT NULL)", table: "moz_annos"),
        SQLStatement("DELETE FROM moz_places WHERE id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk NOT NULL) AND id NOT IN (SELECT place_id FROM moz_keywords)", table: "moz_places"),
        SQLStatement("UPDATE moz_places SET visit_count = 0, last_visit_date = NULL", table: "moz_places"),
        SQLStatement("DELETE FROM moz_places_extra WHERE place_id NOT IN (SELECT id FROM moz_places)", table: "moz_places_extra"),
        // Origins feed address bar autofill; drop the ones no remaining page uses.
        SQLStatement("DELETE FROM moz_origins WHERE id NOT IN (SELECT origin_id FROM moz_places)", table: "moz_origins"),
    ]

    func firefoxItems(_ browser: BrowserDefinition, profile: URL, folder: String) -> [BrowserDataItem] {
        var items: [BrowserDataItem] = []
        let places = profile.appendingPathComponent("places.sqlite")
        if fileSystem.exists(places) {
            items.append(item(browser, folder, .history, files: [],
                              sql: SQLCleanupJob(database: places, statements: Self.firefoxHistoryStatements, label: "Firefox history"),
                              count: .sqlite(database: places, query: "SELECT COUNT(*) FROM moz_places WHERE visit_count > 0"),
                              reason: "Visited pages and the downloads list. Bookmarks stay: they share the file, so it is edited in place."))
        }
        let cookies = profile.appendingPathComponent("cookies.sqlite")
        items.append(item(browser, folder, .cookies,
                          files: existing(["cookies.sqlite", "cookies.sqlite-wal", "cookies.sqlite-shm"].map { profile.appendingPathComponent($0) }),
                          count: .sqlite(database: cookies, query: "SELECT COUNT(*) FROM moz_cookies"),
                          reason: "Signs you out of every website in Firefox."))
        if let cachePath = browser.cachePath {
            let cache = url(cachePath).appendingPathComponent(folder)
            items.append(item(browser, folder, .cache,
                              files: existing(["cache2", "startupCache", "thumbnails"].map { cache.appendingPathComponent($0) }),
                              reason: "Downloaded page resources. Firefox downloads them again when needed."))
        }
        let forms = profile.appendingPathComponent("formhistory.sqlite")
        items.append(item(browser, folder, .autofill,
                          files: existing(["formhistory.sqlite", "formhistory.sqlite-wal", "formhistory.sqlite-shm"].map { profile.appendingPathComponent($0) }),
                          count: .sqlite(database: forms, query: "SELECT COUNT(*) FROM moz_formhistory"),
                          reason: "Text Firefox suggests in form fields. Saved passwords stay."))
        return items.filter { !$0.isEmpty }
    }

    // MARK: Safari

    static let safariContainer = "~/Library/Containers/com.apple.Safari/Data/Library"

    func safariItems(_ browser: BrowserDefinition, root: URL) -> [BrowserDataItem] {
        let folder = "Safari"
        let container = url(Self.safariContainer)
        var items: [BrowserDataItem] = []
        let history = root.appendingPathComponent("History.db")
        items.append(item(browser, folder, .history,
                          files: existing(["History.db", "History.db-wal", "History.db-shm", "History.db-lock", "RecentlyClosedTabs.plist"].map { root.appendingPathComponent($0) }),
                          count: .sqlite(database: history, query: "SELECT COUNT(*) FROM history_items"),
                          reason: "Visited pages. With Safari in iCloud, other devices can sync it back; Safari > Clear History clears it everywhere."))
        let downloads = root.appendingPathComponent("Downloads.plist")
        items.append(item(browser, folder, .downloads, files: existing([downloads]),
                          count: .plistArray(file: downloads, key: "DownloadHistory"),
                          reason: "The list of downloaded files. The files themselves stay where they are."))
        let cookies = container.appendingPathComponent("Cookies/Cookies.binarycookies")
        items.append(item(browser, folder, .cookies, files: existing([cookies]),
                          count: .binaryCookies(file: cookies),
                          reason: "Signs you out of every website in Safari."))
        var caches: [URL] = []
        if let cachePath = browser.cachePath { caches.append(url(cachePath)) }
        caches.append(container.appendingPathComponent("Caches/com.apple.Safari"))
        items.append(item(browser, folder, .cache, files: existing(caches),
                          reason: "Downloaded page resources. Safari downloads them again when needed."))
        return items.filter { !$0.isEmpty }
    }

    // MARK: Helpers

    private func item(_ browser: BrowserDefinition, _ folder: String, _ kind: BrowserDataKind, files: [PrivacyFile],
                      sql: SQLCleanupJob? = nil, count: PrivacyCount? = nil, reason: String) -> BrowserDataItem {
        // Only count what is actually there; an empty item is dropped by the caller.
        let hasData = !files.isEmpty || sql != nil
        return BrowserDataItem(browserID: browser.id, profile: folder, kind: kind, files: files, sql: sql,
                               count: hasData ? count.flatMap { reader.count($0) } : nil, reason: reason)
    }

    private func existing(_ urls: [URL]) -> [PrivacyFile] {
        urls.compactMap { url in
            guard let info = try? fileSystem.info(at: url), !info.isSymlink else { return nil }
            let size = info.isDirectory ? ((try? fileSystem.allocatedSizeRecursive(at: url)) ?? info.allocatedSize) : info.allocatedSize
            return PrivacyFile(url: url, sizeBytes: size, isDirectory: info.isDirectory)
        }
    }

    private func url(_ path: String) -> URL {
        URL(fileURLWithPath: fileSystem.expandTilde(path))
    }
}
