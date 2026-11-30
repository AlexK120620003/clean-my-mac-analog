import Foundation

/// Demo data for the Privacy screen (Settings > Advanced > Demo data, `cleanctl --demo`, tests).
/// Matches the sample data of design brief 5.14. Nothing here touches the real Mac.
public enum PrivacyDemo {
    /// Adds browser profiles and recent items lists to the fake home folder.
    public static func install(into fs: InMemoryFileSystem, now: Date = Date()) {
        let home = fs.homeDirectory.path
        let mb: Int64 = 1_000_000
        let kb: Int64 = 1_000
        func file(_ rel: String, _ size: Int64) { fs.addFile(home + "/" + rel, size: size, modified: now.addingTimeInterval(-3_600)) }

        // Google Chrome, two profiles. The cache under ~/Library/Caches comes from FakeHome.
        let chrome = "Library/Application Support/Google/Chrome"
        for profile in ["Default", "Profile 1"] {
            file("\(chrome)/\(profile)/Preferences", 60 * kb)
            file("\(chrome)/\(profile)/History", profile == "Default" ? 48 * mb : 6 * mb)
            file("\(chrome)/\(profile)/Visited Links", 512 * kb)
            file("\(chrome)/\(profile)/Top Sites", 40 * kb)
            file("\(chrome)/\(profile)/Network/Cookies", profile == "Default" ? 3 * mb : 400 * kb)
            file("\(chrome)/\(profile)/Web Data", 2 * mb)
            file("\(chrome)/\(profile)/GPUCache/data_0", 8 * mb)
        }
        file("Library/Caches/Google/Chrome/Profile 1/Cache/Cache_Data/f_000001", 90 * mb)

        // Arc.
        let arc = "Library/Application Support/Arc/User Data/Default"
        file("\(arc)/Preferences", 40 * kb)
        file("\(arc)/History", 22 * mb)
        file("\(arc)/Network/Cookies", 1 * mb)
        file("\(arc)/Web Data", 1 * mb)
        file("Library/Caches/Arc/User Data/Default/Cache/Cache_Data/f_000001", 410 * mb)

        // Firefox.
        let firefox = "Library/Application Support/Firefox/Profiles/x7k2p9qa.default-release"
        file("\(firefox)/prefs.js", 20 * kb)
        file("\(firefox)/places.sqlite", 10 * mb)
        file("\(firefox)/cookies.sqlite", 512 * kb)
        file("\(firefox)/formhistory.sqlite", 256 * kb)
        file("Library/Caches/Firefox/Profiles/x7k2p9qa.default-release/cache2/entries/0A1B", 96 * mb)

        // Safari. ~/Library/Caches/com.apple.Safari comes from FakeHome.
        file("Library/Safari/History.db", 14 * mb)
        file("Library/Safari/Downloads.plist", 120 * kb)
        file("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", 900 * kb)
        file("Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/WebKitCache/blob", 520 * mb)

        // Recent items.
        let lists = "Library/Application Support/com.apple.sharedfilelist"
        for name in ["RecentApplications", "RecentDocuments", "RecentServers"] {
            file("\(lists)/com.apple.LSSharedFileList.\(name).sfl3", 8 * kb)
        }
        for app in ["com.microsoft.Word", "com.apple.Preview", "com.microsoft.VSCode"] {
            file("\(lists)/com.apple.LSSharedFileList.ApplicationRecentDocuments/\(app).sfl3", 4 * kb)
        }
    }

    /// Entry counts from the design brief, matched by file name and query.
    public struct Reader: PrivacyDataReader {
        public init() {}

        public func sqliteCount(database: URL, query: String) -> Int? { nil }
        public func contents(of url: URL) -> Data? { nil }

        public func count(_ spec: PrivacyCount) -> Int? {
            switch spec {
            case let .sqlite(database, query):
                let path = database.path
                let profile1 = path.contains("/Profile 1/")
                if path.contains("/Google/Chrome/") {
                    if query.contains("urls") { return profile1 ? 3_204 : 42_118 }
                    if query.contains("downloads") { return profile1 ? 31 : 640 }
                    if query.contains("cookies") { return profile1 ? 188 : 2_906 }
                    if query.contains("autofill") { return profile1 ? 12 : 214 }
                }
                if path.contains("/Arc/") {
                    if query.contains("urls") { return 9_880 }
                    if query.contains("downloads") { return 120 }
                    if query.contains("cookies") { return 812 }
                    if query.contains("autofill") { return 40 }
                }
                if path.contains("/Firefox/") {
                    if query.contains("moz_places") { return 2_210 }
                    if query.contains("moz_cookies") { return 320 }
                    if query.contains("moz_formhistory") { return 12 }
                }
                if path.hasSuffix("Safari/History.db") { return 18_402 }
                return nil
            case .plistArray: return 312
            case .binaryCookies: return 1_214
            case let .sharedFileList(file):
                if file.path.contains("ApplicationRecentDocuments") { return 10 }
                return file.lastPathComponent.contains("RecentServers") ? 2 : 20
            }
        }
    }

    /// Never edits anything; remembers what it was asked to do.
    public final class SQLiteCleaner: SQLiteCleaning, @unchecked Sendable {
        private let lock = NSLock()
        private var _jobs: [SQLCleanupJob] = []
        public var failWith: String?

        public init(failWith: String? = nil) {
            self.failWith = failWith
        }

        public var jobs: [SQLCleanupJob] { lock.withLock { _jobs } }

        public func run(_ job: SQLCleanupJob) throws {
            try lock.withLock {
                if let failWith { throw TCCReadError.unreadable(failWith) }
                _jobs.append(job)
            }
        }
    }

    /// TCC rows for both databases, like a typical developer Mac.
    public struct TCCReader: TCCDatabaseReading {
        public let failSystem: Bool

        public init(failSystem: Bool = false) {
            self.failSystem = failSystem
        }

        public func rows(in database: URL) throws -> [TCCRow] {
            func row(_ service: String, _ client: String, _ auth: Int = 2, path: Bool = false, target: String? = nil) -> TCCRow {
                TCCRow(service: "kTCCService" + service, client: client, clientType: path ? 1 : 0, authValue: auth,
                       lastModified: 1_764_000_000, indirectObject: target)
            }
            if database.path.hasPrefix("/Library/") {
                if failSystem { throw TCCReadError.noAccess }
                return [
                    row("ScreenCapture", "us.zoom.xos"), row("ScreenCapture", "com.figma.Desktop"), row("ScreenCapture", "pl.maketheweb.cleanshotx"),
                    row("SystemPolicyAllFiles", "com.apple.Terminal"), row("SystemPolicyAllFiles", "com.microsoft.VSCode"),
                    row("Accessibility", "com.raycast.macos"), row("Accessibility", "com.knollsoft.Rectangle"),
                    row("Accessibility", "/usr/local/bin/skhd", path: true),
                ]
            }
            return [
                row("Camera", "us.zoom.xos"), row("Camera", "ru.keepcoder.Telegram"), row("Camera", "com.google.Chrome", 0),
                row("Microphone", "us.zoom.xos"), row("Microphone", "ru.keepcoder.Telegram"), row("Microphone", "com.google.Chrome"),
                row("Microphone", "com.docker.docker", 0),
                row("AppleEvents", "com.apple.Terminal", target: "com.apple.systemevents"),
                // An app that was removed but whose decision macOS still keeps.
                row("Microphone", "com.skype.skype"),
            ]
        }
    }

    /// Answers `networksetup`, `tccutil` and `killall` like a Mac with six saved networks.
    public struct ProcessRunner: ProcessRunning {
        public static let networks = ["Home-5G", "Dublin Airport Free WiFi", "Starbucks", "Hotel Riverside", "eduroam", "Office-Guest"]

        public init() {}

        public func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
            guard executable == WiFiNetworks.networksetupPath else { return ProcessResult(status: 0, output: "") }
            switch arguments.first {
            case "-listallhardwareports":
                return ProcessResult(status: 0, output: "\nHardware Port: Ethernet\nDevice: en1\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 00:00:00:00:00:00\n")
            case "-listpreferredwirelessnetworks":
                return ProcessResult(status: 0, output: "Preferred networks on en0:\n" + Self.networks.map { "\t" + $0 }.joined(separator: "\n") + "\n")
            case "-getairportnetwork":
                return ProcessResult(status: 0, output: "Current Wi-Fi Network: Home-5G\n")
            default:
                return ProcessResult(status: 0, output: "")
            }
        }
    }
}
