import Foundation

// WP4 (Startup Items). Models shared by the Startup Items screen and, later, the Security
// audit (WP10). Pure data, no macOS APIs, so everything here is testable on Linux.

/// Where a startup item comes from. Decides the section, whether it can be toggled and how.
public enum StartupItemKind: String, Codable, Sendable, CaseIterable {
    /// App that opens at login (SMAppService main app or a legacy login item). Background Task Management only.
    case loginItem
    /// `~/Library/LaunchAgents`. Runs in the user's session, toggled without admin.
    case userAgent
    /// `/Library/LaunchAgents`. Runs in every user's session. Toggled per user without admin,
    /// the plist itself belongs to root.
    case globalAgent
    /// `/Library/LaunchDaemons`. Runs as root for the whole system, toggling needs admin.
    case daemon
    /// Agent or daemon embedded in an app bundle and registered through `SMAppService`.
    /// No public API to toggle it for another app, so it is managed in System Settings.
    case appService

    public var section: StartupSection {
        switch self {
        case .loginItem: .loginItems
        case .userAgent, .globalAgent, .appService: .backgroundItems
        case .daemon: .system
        }
    }

    public var displayName: String {
        switch self {
        case .loginItem: "Login item"
        case .userAgent: "User launch agent"
        case .globalAgent: "Launch agent (all users)"
        case .daemon: "Launch daemon"
        case .appService: "App background service"
        }
    }
}

/// The three sections of the screen (brief 5.11).
public enum StartupSection: String, Sendable, CaseIterable {
    case loginItems
    case backgroundItems
    case system
}

/// Result of a code signature check (`SecStaticCode` on macOS).
public enum CodeSignature: String, Codable, Sendable, CaseIterable {
    /// Signed by Apple (part of macOS or an Apple app).
    case apple
    /// Developer ID signed and notarized by Apple.
    case notarized
    /// Developer ID signed, not notarized.
    case developerID
    /// Valid signature from another certificate (Apple Development, Mac App Store, enterprise).
    case signed
    /// Ad hoc signature: no identity behind it.
    case adHoc
    case unsigned
    /// A signature exists but does not validate (modified after signing).
    case invalid
    /// The file is missing or could not be checked.
    case unknown

    public var displayName: String {
        switch self {
        case .apple: "Apple"
        case .notarized: "Signed and notarized"
        case .developerID: "Signed"
        case .signed: "Signed"
        case .adHoc: "Ad hoc signed"
        case .unsigned: "Unsigned"
        case .invalid: "Invalid signature"
        case .unknown: "Not checked"
        }
    }

    /// Worth a second look in the UI and in the security audit.
    public var isSuspicious: Bool {
        switch self {
        case .unsigned, .invalid, .adHoc: true
        default: false
        }
    }
}

/// Signature check output for one file or bundle.
public struct SignatureInfo: Sendable, Hashable, Codable {
    public var signature: CodeSignature
    /// Human name from the leaf certificate, e.g. "Docker Inc".
    public var developer: String?
    public var teamID: String?

    public init(signature: CodeSignature, developer: String? = nil, teamID: String? = nil) {
        self.signature = signature
        self.developer = developer
        self.teamID = teamID
    }

    public static let unknown = SignatureInfo(signature: .unknown)
}

/// Checks code signatures. macOS implementation: `MacCodeSignatureChecker` (Security framework).
public protocol CodeSignatureChecking: Sendable {
    func check(_ url: URL) -> SignatureInfo
}

/// When launchd starts the item, derived from the plist keys.
public enum RunSchedule: Sendable, Hashable, Codable {
    /// `RunAtLoad`: at login for agents, at startup for daemons.
    case atLoad
    /// `KeepAlive`: started at load and restarted when it exits.
    case always
    /// `StartInterval` in seconds.
    case interval(Int)
    /// `StartCalendarInterval`.
    case calendar
    /// Started on demand: `WatchPaths`, `QueueDirectories`, sockets or Mach services.
    case onDemand
    /// Login item apps.
    case atLogin
    case unknown

    public func displayText(for kind: StartupItemKind) -> String {
        switch self {
        case .atLoad: kind == .daemon ? "At startup" : "At login"
        case .always: "Always"
        case let .interval(seconds): RunSchedule.intervalText(seconds)
        case .calendar: "On schedule"
        case .onDemand: "On demand"
        case .atLogin: "At login"
        case .unknown: "Unknown"
        }
    }

    static func intervalText(_ seconds: Int) -> String {
        switch seconds {
        case ..<1: return "On schedule"
        case 3600: return "Every hour"
        case 86400: return "Every day"
        case let s where s % 86400 == 0: return "Every \(s / 86400) days"
        case let s where s % 3600 == 0: return "Every \(s / 3600) hours"
        case let s where s % 60 == 0: return "Every \(s / 60) min"
        default: return "Every \(seconds) s"
        }
    }
}

/// Whether the program an item points to is on disk.
public enum ExecutableState: String, Sendable, Codable {
    case present
    /// The path is absolute and nothing is there: the item fails at every load.
    case missing
    /// Not checked or not checkable (relative command, no permission).
    case unknown
}

/// One row on the Startup Items screen.
public struct StartupItem: Identifiable, Sendable, Hashable {
    /// Stable across scans: kind plus label (or BTM identifier).
    public let id: String
    public var name: String
    /// launchd label or BTM identifier.
    public var label: String
    public var kind: StartupItemKind
    public var plistURL: URL?
    /// Resolved program (or the app for login items).
    public var executableURL: URL?
    public var arguments: [String]
    public var schedule: RunSchedule
    /// launchd state: not disabled by an override or the plist `Disabled` key.
    public var isEnabled: Bool
    /// Background Task Management "Allow in the Background" switch. nil when unknown (no BTM data).
    /// When false, launchd will not start the item whatever `isEnabled` says.
    public var allowedInBackground: Bool?
    public var executableState: ExecutableState
    public var signature: SignatureInfo
    /// Developer name from BTM or the certificate.
    public var developer: String?
    public var bundleIdentifier: String?
    /// App bundle the item belongs to, used for the icon and "Reveal".
    public var appURL: URL?
    /// Plist that could not be parsed; the item is still listed so nothing is hidden.
    public var problem: String?

    public init(
        id: String? = nil,
        name: String,
        label: String,
        kind: StartupItemKind,
        plistURL: URL? = nil,
        executableURL: URL? = nil,
        arguments: [String] = [],
        schedule: RunSchedule = .unknown,
        isEnabled: Bool = true,
        allowedInBackground: Bool? = nil,
        executableState: ExecutableState = .unknown,
        signature: SignatureInfo = .unknown,
        developer: String? = nil,
        bundleIdentifier: String? = nil,
        appURL: URL? = nil,
        problem: String? = nil
    ) {
        self.id = id ?? StartupItem.makeID(kind: kind, label: label)
        self.name = name
        self.label = label
        self.kind = kind
        self.plistURL = plistURL
        self.executableURL = executableURL
        self.arguments = arguments
        self.schedule = schedule
        self.isEnabled = isEnabled
        self.allowedInBackground = allowedInBackground
        self.executableState = executableState
        self.signature = signature
        self.developer = developer
        self.bundleIdentifier = bundleIdentifier
        self.appURL = appURL
        self.problem = problem
    }

    public static func makeID(kind: StartupItemKind, label: String) -> String {
        "\(kind.rawValue):\(label)"
    }

    public var section: StartupSection { kind.section }
    public var isBroken: Bool { executableState == .missing }
    /// Effective state shown by the toggle.
    public var isActive: Bool { isEnabled && allowedInBackground != false }
    public var requiresAdmin: Bool { kind == .daemon }

    /// Items we cannot switch with launchctl: login items, SMAppService items, and anything the
    /// user switched off under "Allow in the Background" (launchctl cannot override that).
    public var managedBySystemSettings: Bool {
        switch kind {
        case .loginItem, .appService: true
        case .userAgent, .globalAgent, .daemon: allowedInBackground == false
        }
    }

    public var canToggle: Bool { !managedBySystemSettings && plistURL != nil && problem == nil }

    /// Only user agents are removable from the app: their plist lives in the home folder.
    /// Everything else belongs to root or to an app bundle.
    public var canRemove: Bool { kind == .userAgent && plistURL != nil }

    public var runsAtText: String { schedule.displayText(for: kind) }
}

/// Outcome of reading the Background Task Management database (`sfltool dumpbtm`).
public enum BTMStatus: Sendable, Equatable {
    /// Not attempted yet.
    case notLoaded
    case loaded(recordCount: Int)
    /// Needs root on this macOS version. The UI offers the admin password prompt.
    case needsAdmin(String)
    /// The tool failed or its output format changed. Never fatal: launchd items still show.
    case failed(String)
    /// The user cancelled the password prompt.
    case cancelled

    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }
}

public struct BTMDumpResult: Sendable {
    public let status: BTMStatus
    public let records: [BTMRecord]

    public init(status: BTMStatus, records: [BTMRecord]) {
        self.status = status
        self.records = records
    }
}

public enum StartupItemError: Error, Equatable, Sendable, CustomStringConvertible {
    case notToggleable(String)
    case commandFailed(String)
    case cancelled
    case invalidItem(String)

    public var description: String {
        switch self {
        case let .notToggleable(reason): reason
        case let .commandFailed(message): message
        case .cancelled: "Cancelled"
        case let .invalidItem(reason): reason
        }
    }
}

/// Startup items service (PLAN.md, WP4). macOS: `MacLaunchItemService`; demo: `DemoLaunchItemService`.
public protocol LaunchItemService: Sendable {
    /// Reads `sfltool dumpbtm`. `admin: true` shows the macOS password prompt. Never throws:
    /// the format is undocumented, so every failure becomes a status the UI can explain.
    func readBackgroundTasks(admin: Bool) async -> BTMDumpResult
    /// launchd plists from the three standard folders, merged with BTM records when given.
    func scan(btm: [BTMRecord]) async -> [StartupItem]
    /// `launchctl disable` + `bootout`, or `enable` + `bootstrap`. Daemons go through the password prompt.
    func setEnabled(_ enabled: Bool, item: StartupItem) async throws
    /// Unloads the item before its plist is moved to the Trash. Errors are ignored by callers.
    func unload(_ item: StartupItem) async throws
}
