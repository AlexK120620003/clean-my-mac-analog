import Foundation

// WP9 (Updates): models. Pure logic, builds on Linux. The macOS side (Info.plist, URLSession,
// brew, mas, Software Update preferences) lives in CleanMacKit/Updates behind the protocols
// in Services/UpdateServices.swift. CleanAnalog never installs updates itself: it opens the
// app, the App Store, or runs `brew upgrade` when the user asks.

/// Where the newer version was found. Decides the action button.
public enum UpdateSource: String, Codable, Sendable, CaseIterable, Hashable {
    case sparkle
    case homebrew
    case appStore

    public var title: String {
        switch self {
        case .sparkle: "Sparkle"
        case .homebrew: "Homebrew"
        case .appStore: "App Store"
        }
    }

    public var actionTitle: String {
        switch self {
        case .sparkle: "Open app to update"
        case .homebrew: "Update with Homebrew"
        case .appStore: "Open in App Store"
        }
    }
}

/// What an app's Info.plist (and its preferences) say about Sparkle.
public struct SparkleAppInfo: Sendable, Hashable {
    /// SUFeedURL from Info.plist, or from the app's preferences when it sets the feed at runtime.
    public let feedURL: URL
    /// CFBundleVersion. Sparkle compares the appcast's `sparkle:version` with this.
    public let bundleVersion: String?
    /// CFBundleShortVersionString, the version users see.
    public let shortVersion: String?

    public init(feedURL: URL, bundleVersion: String?, shortVersion: String?) {
        self.feedURL = feedURL
        self.bundleVersion = bundleVersion
        self.shortVersion = shortVersion
    }
}

/// One newer version of an installed app.
public struct AppUpdate: Identifiable, Sendable, Hashable {
    public var id: String { app.id }
    public let app: InstalledApp
    public let installedVersion: String
    public let availableVersion: String
    public let source: UpdateSource
    /// Plain text, shortened. nil when the source has none.
    public let releaseNotes: String?
    /// Full release notes page (Sparkle `releaseNotesLink`, App Store page).
    public let releaseNotesURL: URL?
    /// Homebrew cask token for `brew upgrade --cask`.
    public let caskToken: String?
    /// App Store item ID for `macappstore://apps.apple.com/app/id<ID>`.
    public let appStoreID: Int?

    public init(
        app: InstalledApp,
        installedVersion: String,
        availableVersion: String,
        source: UpdateSource,
        releaseNotes: String? = nil,
        releaseNotesURL: URL? = nil,
        caskToken: String? = nil,
        appStoreID: Int? = nil
    ) {
        self.app = app
        self.installedVersion = installedVersion
        self.availableVersion = availableVersion
        self.source = source
        self.releaseNotes = releaseNotes
        self.releaseNotesURL = releaseNotesURL
        self.caskToken = caskToken
        self.appStoreID = appStoreID
    }
}

/// macOS update status from the Software Update preferences. Read only.
public struct SystemUpdateStatus: Sendable, Hashable {
    /// "27.2", from the running system.
    public let currentVersion: String
    /// Names of pending updates ("macOS Tahoe 27.3"), as of `lastCheck`.
    public let pending: [String]
    /// When macOS last checked for updates. nil when unknown.
    public let lastCheck: Date?

    public init(currentVersion: String, pending: [String], lastCheck: Date?) {
        self.currentVersion = currentVersion
        self.pending = pending
        self.lastCheck = lastCheck
    }

    /// Parses `/Library/Preferences/com.apple.SoftwareUpdate.plist` (already decoded).
    /// `RecommendedUpdates` holds dictionaries with "Display Name" and "Display Version".
    public static func parse(preferences: [String: Any], currentVersion: String) -> SystemUpdateStatus {
        var pending: [String] = []
        for case let update as [String: Any] in preferences["RecommendedUpdates"] as? [Any] ?? [] {
            let name = (update["Display Name"] as? String) ?? (update["Identifier"] as? String) ?? "macOS update"
            if let version = update["Display Version"] as? String, !version.isEmpty, !name.contains(version) {
                pending.append("\(name) \(version)")
            } else {
                pending.append(name)
            }
        }
        let lastCheck = (preferences["LastSuccessfulDate"] as? Date) ?? (preferences["LastFullSuccessfulDate"] as? Date)
        return SystemUpdateStatus(currentVersion: currentVersion, pending: pending, lastCheck: lastCheck)
    }
}

/// A source we could not check, shown as a note instead of "everything is up to date".
public struct UpdateSourceProblem: Sendable, Hashable {
    public let source: UpdateSource
    public let message: String

    public init(source: UpdateSource, message: String) {
        self.source = source
        self.message = message
    }
}

public enum UpdateCheckEvent: Sendable {
    /// `done` of `total` checks finished (one per Sparkle feed or App Store lookup, one for brew, one for mas).
    case progress(done: Int, total: Int)
    case found(AppUpdate)
    case problem(UpdateSourceProblem)
    case finished(UpdateCheckSummary)
}

public struct UpdateCheckSummary: Sendable {
    public let updates: [AppUpdate]
    public let problems: [UpdateSourceProblem]
    /// How many apps each source could check (Sparkle feeds, casks, App Store apps).
    public let checkedCounts: [UpdateSource: Int]
    public let finishedAt: Date

    public init(updates: [AppUpdate], problems: [UpdateSourceProblem], checkedCounts: [UpdateSource: Int], finishedAt: Date) {
        self.updates = updates
        self.problems = problems
        self.checkedCounts = checkedCounts
        self.finishedAt = finishedAt
    }
}
