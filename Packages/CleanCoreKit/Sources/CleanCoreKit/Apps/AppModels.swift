import Foundation

// WP3 (Applications): models for the app inventory and leftover matching.
// Pure logic, builds on Linux. The macOS side (Info.plist, code signature, Spotlight,
// Homebrew, quitting apps) lives in CleanMacKit/Apps behind the protocols in AppServices.swift.

/// Where an app came from. Decides which uninstall path the UI recommends.
public enum AppSource: String, Codable, Sendable, CaseIterable {
    case appStore
    case homebrew
    case direct
    case apple

    public var title: String {
        switch self {
        case .appStore: "App Store"
        case .homebrew: "Homebrew"
        case .direct: "Direct"
        case .apple: "Apple"
        }
    }
}

/// What the metadata reader learned about one bundle (Info.plist, code signature, Spotlight).
public struct AppBundleMetadata: Sendable, Hashable {
    public var bundleID: String
    /// CFBundleDisplayName, then CFBundleName, then the file name without ".app".
    public var name: String
    /// Other names the app goes by: CFBundleName ("Code" for Visual Studio Code), the file name.
    public var alternateNames: [String]
    public var version: String?
    public var executableName: String?
    /// Team identifier from the code signature. Used to match group containers.
    public var teamID: String?
    /// kMDItemLastUsedDate from Spotlight.
    public var lastUsed: Date?
    /// The current user can move the bundle to the Trash without admin rights.
    public var isDeletable: Bool
    /// Lives on the sealed system volume or is otherwise protected by SIP.
    public var isProtected: Bool

    public init(
        bundleID: String,
        name: String,
        alternateNames: [String] = [],
        version: String? = nil,
        executableName: String? = nil,
        teamID: String? = nil,
        lastUsed: Date? = nil,
        isDeletable: Bool = true,
        isProtected: Bool = false
    ) {
        self.bundleID = bundleID
        self.name = name
        self.alternateNames = alternateNames
        self.version = version
        self.executableName = executableName
        self.teamID = teamID
        self.lastUsed = lastUsed
        self.isDeletable = isDeletable
        self.isProtected = isProtected
    }
}

/// An installed Homebrew cask, parsed from `brew info --cask --json=v2 --installed`.
public struct HomebrewCask: Sendable, Hashable, Codable {
    public let token: String
    public let installedVersion: String?
    /// Bundle file names the cask installs, e.g. "Visual Studio Code.app".
    public let appNames: [String]
    /// Paths from the cask's `zap` stanza (trash, delete, rmdir). May contain "~" and globs.
    public let zapPaths: [String]

    public init(token: String, installedVersion: String?, appNames: [String], zapPaths: [String]) {
        self.token = token
        self.installedVersion = installedVersion
        self.appNames = appNames
        self.zapPaths = zapPaths
    }
}

public struct InstalledApp: Identifiable, Sendable, Hashable {
    /// The bundle path. Two copies of one app in different folders are two entries.
    public var id: String { url.path }
    public let url: URL
    public let bundleID: String
    public let name: String
    public let alternateNames: [String]
    public let version: String?
    public let executableName: String?
    public let teamID: String?
    public let source: AppSource
    /// Homebrew cask token when the app was installed with `brew install --cask`.
    public let homebrewCask: HomebrewCask?
    public let lastUsed: Date?
    /// Apple system apps (SIP). Shown, but locked.
    public let isProtected: Bool
    /// Bundle can be moved without admin rights. When false, removal needs PrivilegedRunner (WP6).
    public let isDeletable: Bool

    public init(
        url: URL,
        bundleID: String,
        name: String,
        alternateNames: [String] = [],
        version: String? = nil,
        executableName: String? = nil,
        teamID: String? = nil,
        source: AppSource,
        homebrewCask: HomebrewCask? = nil,
        lastUsed: Date? = nil,
        isProtected: Bool = false,
        isDeletable: Bool = true
    ) {
        self.url = url
        self.bundleID = bundleID
        self.name = name
        self.alternateNames = alternateNames
        self.version = version
        self.executableName = executableName
        self.teamID = teamID
        self.source = source
        self.homebrewCask = homebrewCask
        self.lastUsed = lastUsed
        self.isProtected = isProtected
        self.isDeletable = isDeletable
    }

    public var isHomebrew: Bool { homebrewCask != nil }
}

/// How sure we are that a leftover belongs to the app.
public enum LeftoverConfidence: String, Codable, Sendable, Comparable {
    /// Matches the bundle ID (or the Homebrew zap list). Pre-selected.
    case high
    /// Matches the app name, vendor or team only. Never pre-selected.
    case low

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs == .low && rhs == .high }
}

/// Groups leftovers in the detail drawer (brief 5.8).
public enum LeftoverLocation: String, CaseIterable, Sendable, Codable, Hashable {
    case applicationSupport
    case caches
    case preferences
    case containers
    case groupContainers
    case savedState
    case webData
    case logs
    case launchAgents
    case launchDaemons
    case helpers
    case applicationScripts

    public var title: String {
        switch self {
        case .applicationSupport: "Application Support"
        case .caches: "Caches"
        case .preferences: "Preferences"
        case .containers: "Containers"
        case .groupContainers: "Group Containers"
        case .savedState: "Saved State"
        case .webData: "Web Data and Cookies"
        case .logs: "Logs"
        case .launchAgents: "Launch Agents"
        case .launchDaemons: "Launch Daemons"
        case .helpers: "Helpers"
        case .applicationScripts: "Application Scripts"
        }
    }

    /// SF Symbol name for the group header.
    public var symbol: String {
        switch self {
        case .applicationSupport: "folder"
        case .caches: "archivebox"
        case .preferences: "slider.horizontal.3"
        case .containers: "shippingbox"
        case .groupContainers: "square.stack.3d.up"
        case .savedState: "macwindow"
        case .webData: "globe"
        case .logs: "doc.text"
        case .launchAgents, .launchDaemons: "power"
        case .helpers: "wrench.and.screwdriver"
        case .applicationScripts: "applescript"
        }
    }

    /// Components keep the app running in the background or extend the system. Reset keeps them,
    /// so a reset app still works; uninstall removes them.
    public var isComponent: Bool {
        switch self {
        case .launchAgents, .launchDaemons, .helpers, .applicationScripts: true
        default: false
        }
    }

    public var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// A folder whose direct children are checked against installed apps.
public struct LeftoverSearchRoot: Sendable, Hashable {
    /// Absolute or "~/" path.
    public let path: String
    public let location: LeftoverLocation
    /// Items under /Library need admin rights to remove.
    public let requiresAdmin: Bool

    public init(_ path: String, _ location: LeftoverLocation, requiresAdmin: Bool = false) {
        self.path = path
        self.location = location
        self.requiresAdmin = requiresAdmin
    }

    /// PLAN.md 2.4: where apps leave data behind.
    public static let standard: [LeftoverSearchRoot] = [
        .init("~/Library/Application Support", .applicationSupport),
        .init("~/Library/Caches", .caches),
        .init("~/Library/Preferences", .preferences),
        .init("~/Library/Preferences/ByHost", .preferences),
        .init("~/Library/Containers", .containers),
        .init("~/Library/Group Containers", .groupContainers),
        .init("~/Library/Saved Application State", .savedState),
        .init("~/Library/HTTPStorages", .webData),
        .init("~/Library/WebKit", .webData),
        .init("~/Library/Cookies", .webData),
        .init("~/Library/Logs", .logs),
        .init("~/Library/LaunchAgents", .launchAgents),
        .init("~/Library/Application Scripts", .applicationScripts),
        .init("/Library/Application Support", .applicationSupport, requiresAdmin: true),
        .init("/Library/Caches", .caches, requiresAdmin: true),
        .init("/Library/Preferences", .preferences, requiresAdmin: true),
        .init("/Library/LaunchAgents", .launchAgents, requiresAdmin: true),
        .init("/Library/LaunchDaemons", .launchDaemons, requiresAdmin: true),
        .init("/Library/PrivilegedHelperTools", .helpers, requiresAdmin: true),
        .init("/Library/Logs", .logs, requiresAdmin: true),
    ]
}

/// One leftover found for an app, before sizing.
public struct LeftoverMatch: Sendable, Hashable {
    public let url: URL
    public let location: LeftoverLocation
    public let confidence: LeftoverConfidence
    /// Shown under the row: why we think this belongs to the app.
    public let reason: String
    public let requiresAdmin: Bool

    public init(url: URL, location: LeftoverLocation, confidence: LeftoverConfidence, reason: String, requiresAdmin: Bool) {
        self.url = url
        self.location = location
        self.confidence = confidence
        self.reason = reason
        self.requiresAdmin = requiresAdmin
    }
}

/// A sized leftover, ready for review and removal.
public struct Leftover: Identifiable, Sendable, Hashable {
    public var id: ScanItem.ID { item.id }
    public let item: ScanItem
    public let location: LeftoverLocation
    public let confidence: LeftoverConfidence

    public init(item: ScanItem, location: LeftoverLocation, confidence: LeftoverConfidence) {
        self.item = item
        self.location = location
        self.confidence = confidence
    }

    public var url: URL { item.url }
    public var sizeBytes: Int64 { item.sizeBytes }
}

/// Everything the uninstaller knows about one app: the bundle as a removable item plus its leftovers.
public struct AppReport: Identifiable, Sendable, Hashable {
    public var id: String { app.id }
    public let app: InstalledApp
    /// The .app bundle itself, as a removable item.
    public let bundleItem: ScanItem
    public let leftovers: [Leftover]

    public init(app: InstalledApp, bundleItem: ScanItem, leftovers: [Leftover]) {
        self.app = app
        self.bundleItem = bundleItem
        self.leftovers = leftovers
    }

    public var appBytes: Int64 { bundleItem.sizeBytes }
    public var dataBytes: Int64 { leftovers.reduce(0) { $0 + $1.sizeBytes } }
    public var totalBytes: Int64 { appBytes + dataBytes }
}
