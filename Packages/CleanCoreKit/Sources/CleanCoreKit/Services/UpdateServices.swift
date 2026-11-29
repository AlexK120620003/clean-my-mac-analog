import Foundation

// WP9 service contracts. Implementations: CleanMacKit/Updates (real), CleanCoreKit/Updates/UpdatesDemo (demo and tests).

/// Reads SUFeedURL and the bundle versions of an app.
public protocol SparkleInfoReading: Sendable {
    /// nil when the app does not use Sparkle (no feed URL).
    func sparkleInfo(for app: InstalledApp) -> SparkleAppInfo?
}

/// Downloads an appcast or an App Store lookup. Implementations limit size and time.
public protocol FeedFetching: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

/// `brew outdated` and `brew upgrade` for casks.
public protocol HomebrewUpdateService: Sendable {
    var isAvailable: Bool { get }
    /// `brew update`, so `outdated` sees fresh cask data. Failure is not fatal.
    func refresh() async -> CommandResult
    /// Raw `brew outdated --cask --greedy --json=v2` result.
    func outdatedCasks() async -> CommandResult
    /// `brew upgrade --cask <token>`. Homebrew replaces the bundle itself; callers log it.
    func upgrade(cask token: String) async -> CommandResult
}

public enum HomebrewUpdateCommand {
    public static let outdatedArguments = ["outdated", "--cask", "--greedy", "--json=v2"]

    public static func upgrade(cask token: String) -> String { "brew upgrade --cask \(token)" }

    public static func upgradeArguments(cask token: String) -> [String] { ["upgrade", "--cask", token] }
}

/// The `mas` command line tool, when installed.
public protocol MasService: Sendable {
    var isAvailable: Bool { get }
    /// Raw `mas outdated` result.
    func outdated() async -> CommandResult
}

/// macOS update status (read only).
public protocol SystemUpdateStatusReading: Sendable {
    func status() -> SystemUpdateStatus
}

/// Knows whether any app with a bundle ID is installed anywhere (LaunchServices), so data of an
/// app that lives outside /Applications is never called a leftover.
public protocol BundleLocating: Sendable {
    func isInstalled(bundleID: String) -> Bool
}
