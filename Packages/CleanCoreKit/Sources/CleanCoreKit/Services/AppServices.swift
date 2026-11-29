import Foundation

// WP3 service contracts. Implementations: CleanMacKit/Apps (real), CleanCoreKit/Apps/AppDemo (demo and tests).

/// Lists installed apps. `AppScanner` implements it; WP9 (Updates, Leftovers of removed apps) reads it.
public protocol AppInventoryService: Sendable {
    func installedApps() async -> [InstalledApp]
}

/// Reads what the file system API cannot: Info.plist, code signature, Spotlight, permissions.
public protocol AppMetadataReader: Sendable {
    /// nil when the bundle has no readable Info.plist or no bundle identifier.
    func metadata(forAppAt url: URL) -> AppBundleMetadata?
}

/// Result of running an external command (brew, launchctl).
public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let output: String

    public init(exitCode: Int32, output: String) {
        self.exitCode = exitCode
        self.output = output
    }

    public var succeeded: Bool { exitCode == 0 }
}

public protocol HomebrewService: Sendable {
    /// False when brew is not installed. The UI then hides the Homebrew path.
    var isAvailable: Bool { get }
    func installedCasks() async -> [HomebrewCask]
    /// `brew uninstall --cask [--zap] <token>`. Homebrew removes the files itself, so this is the
    /// one removal path that does not go through SafeRemover; callers log it explicitly.
    func uninstall(cask token: String, zap: Bool) async -> CommandResult
}

public enum HomebrewCommand {
    /// The exact command line, shown in dry run and offered for copying when brew needs a terminal.
    public static func uninstall(cask token: String, zap: Bool) -> String {
        "brew uninstall --cask \(zap ? "--zap " : "")\(token)"
    }

    /// Arguments for Process, without the brew executable.
    public static func uninstallArguments(cask token: String, zap: Bool) -> [String] {
        ["uninstall", "--cask"] + (zap ? ["--zap"] : []) + [token]
    }
}

/// Quits apps before their files are moved, and unloads launch agents.
public protocol AppProcessControlling: Sendable {
    func isRunning(bundleID: String) async -> Bool
    /// Asks the app to quit (like Cmd-Q) and waits up to `timeout`. True when it is gone.
    func quit(bundleID: String, timeout: Duration) async -> Bool
    /// Force quit. True when it is gone.
    func forceQuit(bundleID: String) async -> Bool
    /// `launchctl bootout gui/<uid> <plist>` for a user launch agent, so launchd forgets it
    /// before the plist goes to the Trash. Errors are ignored (the agent may not be loaded).
    func unloadLaunchAgent(at plist: URL) async
}
