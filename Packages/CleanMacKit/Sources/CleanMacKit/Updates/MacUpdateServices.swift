import AppKit
import CleanCoreKit
import Foundation

// WP9: macOS implementations of the update services (CleanCoreKit/Services/UpdateServices.swift).

/// SUFeedURL and versions from the app's Info.plist. Apps that set the feed at runtime keep it
/// in their preferences, which is read as a fallback.
public struct MacSparkleInfoReader: SparkleInfoReading {
    public init() {}

    public func sparkleInfo(for app: InstalledApp) -> SparkleAppInfo? {
        let plistURL = app.url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let feed = (info["SUFeedURL"] as? String) ?? Self.feedFromPreferences(bundleID: app.bundleID)
        guard let feed, let url = Self.webURL(feed) else { return nil }
        return SparkleAppInfo(feedURL: url, bundleVersion: info["CFBundleVersion"] as? String,
                              shortVersion: info["CFBundleShortVersionString"] as? String)
    }

    static func feedFromPreferences(bundleID: String) -> String? {
        let prefs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(bundleID).plist")
        guard let data = try? Data(contentsOf: prefs),
              let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        return dict["SUFeedURL"] as? String
    }

    static func webURL(_ string: String) -> URL? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}

/// URLSession without cookies or cache. Reads at most `AppcastParser.maxBytes`.
public struct URLSessionFeedFetcher: FeedFetching {
    public enum FetchError: Error {
        case status(Int)
        case tooLarge
    }

    private let session: URLSession

    public init(timeout: TimeInterval = 15) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.httpAdditionalHeaders = ["User-Agent": "CleanAnalog update check"]
        config.httpCookieStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    public func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError.status(http.statusCode)
        }
        guard data.count <= AppcastParser.maxBytes else { throw FetchError.tooLarge }
        return data
    }
}

/// `brew update`, `brew outdated --cask --greedy --json=v2`, `brew upgrade --cask`. No shell;
/// stdin is /dev/null, so a cask that needs sudo fails fast and the UI offers the command.
public struct MacHomebrewUpdates: HomebrewUpdateService {
    public let brewPath: String?

    public init(brewPath: String? = MacHomebrewService.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.brewPath = brewPath
    }

    public var isAvailable: Bool { brewPath != nil }

    public func refresh() async -> CommandResult {
        guard let brewPath else { return Self.missing }
        return await ProcessRunner.run(brewPath, ["update", "--quiet"], timeout: 120)
    }

    public func outdatedCasks() async -> CommandResult {
        guard let brewPath else { return Self.missing }
        return await ProcessRunner.run(brewPath, HomebrewUpdateCommand.outdatedArguments, timeout: 120, separateErrors: true)
    }

    public func upgrade(cask token: String) async -> CommandResult {
        guard let brewPath else { return Self.missing }
        guard HomebrewCaskParser.isValidToken(token) else { return CommandResult(exitCode: 2, output: "Invalid cask name: \(token)") }
        return await ProcessRunner.run(brewPath, HomebrewUpdateCommand.upgradeArguments(cask: token), timeout: 900)
    }

    static let missing = CommandResult(exitCode: 127, output: "Homebrew is not installed.")
}

/// The `mas` CLI (installed with `brew install mas`).
public struct MacMasService: MasService {
    public static let candidatePaths = ["/opt/homebrew/bin/mas", "/usr/local/bin/mas"]
    public let masPath: String?

    public init(masPath: String? = MacMasService.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.masPath = masPath
    }

    public var isAvailable: Bool { masPath != nil }

    public func outdated() async -> CommandResult {
        guard let masPath else { return CommandResult(exitCode: 127, output: "mas is not installed.") }
        return await ProcessRunner.run(masPath, ["outdated"], timeout: 90)
    }
}

/// Reads what macOS itself last found in Software Update. No network, no admin rights.
public struct MacSystemUpdateStatusReader: SystemUpdateStatusReading {
    public static let preferencesPath = "/Library/Preferences/com.apple.SoftwareUpdate.plist"

    public init() {}

    public func status() -> SystemUpdateStatus {
        let current = Self.currentVersion()
        guard let data = FileManager.default.contents(atPath: Self.preferencesPath),
              let prefs = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return SystemUpdateStatus(currentVersion: current, pending: [], lastCheck: nil)
        }
        return SystemUpdateStatus.parse(preferences: prefs, currentVersion: current)
    }

    public static func currentVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }
}

/// LaunchServices: is an app with this bundle ID installed anywhere (outside the Trash)?
public struct MacBundleLocator: BundleLocating {
    public init() {}

    public func isInstalled(bundleID: String) -> Bool {
        let fm = FileManager.default
        let trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path + "/"
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).contains { url in
            !url.path.hasPrefix(trash) && !url.path.contains("/.Trashes/") && fm.fileExists(atPath: url.path)
        }
    }
}

/// Small plist reader for launch agents (WP9 orphan check). Refuses files over 1 MB.
public enum MacSmallFileReader {
    public static let read: @Sendable (URL) -> Data? = { url in
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 1_000_000 else { return nil }
        return try? Data(contentsOf: url)
    }
}

/// Where the Updates screen sends the user. CleanAnalog never installs anything itself.
public enum UpdateLinks {
    public static let softwareUpdate = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!

    public static func appStore(id: Int?) -> URL {
        if let id { return URL(string: "macappstore://apps.apple.com/app/id\(id)")! }
        return URL(string: "macappstore://showUpdatesPage")!
    }

    @MainActor
    public static func openApp(at url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    @MainActor
    public static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Two-letter App Store region for the lookup API.
    public static var storeCountry: String? {
        Locale.current.region?.identifier
    }
}
