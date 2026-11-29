import Foundation

// WP-I1 (Overview and Smart Scan). Pure aggregation over the results of the WP1-WP6 modules:
// what each area found, the card texts, and which items "Run safe actions" may touch.
// The app runs the scans; everything here is testable on Linux.

/// One area of a Smart Scan, in the order the Overview shows them.
public enum SmartScanArea: String, CaseIterable, Sendable, Codable, Hashable {
    case junk
    case largeFiles
    case applications
    case startupItems
    case maintenance
    case updates

    public var title: String {
        switch self {
        case .junk: "System Junk"
        case .largeFiles: "Large & Old Files"
        case .applications: "Applications"
        case .startupItems: "Startup Items"
        case .maintenance: "Maintenance"
        case .updates: "App Updates"
        }
    }

    /// Module screen behind the card's "Review" link.
    public var moduleID: ModuleID {
        switch self {
        case .junk: .junk
        case .largeFiles: .largeFiles
        case .applications: .uninstaller
        case .startupItems: .startupItems
        case .maintenance: .maintenance
        case .updates: .updates
        }
    }
}

/// Where an area is in the current run.
public enum SmartScanAreaStatus: Sendable, Equatable {
    case pending
    /// `note` is a short progress text, e.g. "40 of 120 apps".
    case running(note: String?)
    case done
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var isFinished: Bool {
        switch self {
        case .done, .failed: true
        case .pending, .running: false
        }
    }
}

/// Text for one Overview card: a big value and one line of detail.
public struct SmartScanCardText: Sendable, Equatable {
    public let value: String
    public let detail: String

    public init(value: String, detail: String) {
        self.value = value
        self.detail = detail
    }
}

// MARK: - Findings per area

public struct JunkFinding: Sendable, Equatable, Codable {
    public let totalBytes: Int64
    public let itemCount: Int
    /// What "Run safe actions" would clean (see `SmartScanSafeActions`).
    public let safeBytes: Int64
    public let safeCount: Int
    /// Safe items that live in admin-only places. Left for the System Junk screen.
    public let adminOnlyCount: Int

    public init(items: [ScanItem]) {
        let safe = SmartScanSafeActions.items(fromJunk: items)
        totalBytes = items.reduce(0) { $0 + $1.sizeBytes }
        itemCount = items.count
        safeBytes = safe.reduce(0) { $0 + $1.sizeBytes }
        safeCount = safe.count
        adminOnlyCount = items.filter { $0.risk == .safe && $0.requiresAdmin }.count
    }

    public var card: SmartScanCardText {
        if itemCount == 0 { return SmartScanCardText(value: "Clean", detail: "No junk found.") }
        let rest = totalBytes - safeBytes
        let detail: String
        if safeCount == 0 {
            detail = "\(ByteFormat.string(totalBytes)) found, all of it needs your review."
        } else if rest <= 0 {
            detail = "Safe to clean. Caches and logs that rebuild on their own."
        } else {
            detail = "Safe to clean. \(ByteFormat.string(totalBytes)) found in total, the rest needs your review."
        }
        return SmartScanCardText(value: ByteFormat.string(safeCount == 0 ? totalBytes : safeBytes), detail: detail)
    }
}

public struct LargeFilesFinding: Sendable, Equatable, Codable {
    public static let oldAfterDays = 182

    public let count: Int
    public let bytes: Int64
    /// Files not opened for `oldAfterDays` (only files with a known last-opened date count).
    public let oldCount: Int
    public let oldBytes: Int64

    public init(items: [ScanItem], now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.oldAfterDays) * 86_400)
        let old = items.filter { item in item.lastUsed.map { $0 < cutoff } ?? false }
        count = items.count
        bytes = items.reduce(0) { $0 + $1.sizeBytes }
        oldCount = old.count
        oldBytes = old.reduce(0) { $0 + $1.sizeBytes }
    }

    public var card: SmartScanCardText {
        if count == 0 { return SmartScanCardText(value: "None", detail: "No files over 50 MB in your home folder.") }
        let detail = oldCount > 0
            ? "About \(ByteFormat.string(oldBytes)) not opened in 6 months."
            : "\(ByteFormat.string(bytes)) in total, all opened recently."
        return SmartScanCardText(value: CountFormat.items(count), detail: detail)
    }
}

public struct ApplicationsFinding: Sendable, Equatable, Codable {
    public static let unusedAfterDays = 182

    public let appCount: Int
    /// Removable apps (not Apple's) not opened for `unusedAfterDays`.
    public let unusedCount: Int
    /// App plus its data, for the unused apps.
    public let unusedBytes: Int64
    public let totalBytes: Int64
    /// Removable apps with no last-used date at all (nil in snapshots saved before it existed).
    public let unknownCount: Int?

    /// - Parameter bytes: app plus data size, 0 while unknown.
    public init(apps: [InstalledApp], bytes: (InstalledApp) -> Int64, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.unusedAfterDays) * 86_400)
        let unused = apps.filter { app in !app.isProtected && (app.lastUsed.map { $0 < cutoff } ?? false) }
        appCount = apps.count
        unusedCount = unused.count
        unusedBytes = unused.reduce(0) { $0 + bytes($1) }
        totalBytes = apps.reduce(0) { $0 + bytes($1) }
        unknownCount = apps.filter { !$0.isProtected && $0.lastUsed == nil }.count
    }

    public var card: SmartScanCardText {
        let unknown = unknownCount ?? 0
        if unusedCount == 0 {
            let detail = unknown > 0
                ? "None known to be unused. \(unknown) \(unknown == 1 ? "app has" : "apps have") no last-opened date."
                : "Every app was opened in the last 6 months."
            return SmartScanCardText(value: "\(appCount) apps", detail: detail)
        }
        let size = unusedBytes > 0 ? ", \(ByteFormat.about(unusedBytes)) with their data" : ""
        return SmartScanCardText(value: "\(unusedCount) unused",
                                 detail: "Not opened in 6 months\(size). Out of \(appCount) apps.")
    }
}

public struct StartupFinding: Sendable, Equatable, Codable {
    public let total: Int
    public let newCount: Int
    public let brokenCount: Int
    /// Unsigned, ad hoc or invalid signature, and the program is still there.
    public let suspiciousCount: Int

    public init(items: [StartupItem], newIDs: Set<StartupItem.ID>) {
        total = items.count
        newCount = items.filter { newIDs.contains($0.id) }.count
        brokenCount = items.filter(\.isBroken).count
        suspiciousCount = items.filter { !$0.isBroken && $0.signature.signature.isSuspicious }.count
    }

    public var card: SmartScanCardText {
        var notes: [String] = []
        if brokenCount > 0 { notes.append("\(brokenCount) broken, the program is missing") }
        if suspiciousCount > 0 { notes.append("\(suspiciousCount) without a valid signature") }
        let detail = notes.isEmpty ? "\(total) items start with your Mac, nothing looks off."
            : notes.joined(separator: ", ") + "."
        let value = newCount > 0 ? "\(newCount) new" : "\(total) items"
        return SmartScanCardText(value: value, detail: detail)
    }
}

public struct MaintenanceFinding: Sendable, Equatable, Codable {
    public let recommended: [MaintenanceTaskID]
    public let snapshotCount: Int

    public init(recommended: Set<MaintenanceTaskID>, snapshotCount: Int) {
        // Stable order for the UI and for Codable round trips.
        self.recommended = MaintenanceTaskID.allCases.filter { recommended.contains($0) }
        self.snapshotCount = snapshotCount
    }

    public var card: SmartScanCardText {
        guard let first = recommended.first else {
            return SmartScanCardText(value: "Nothing due", detail: "No task is recommended right now.")
        }
        let detail: String
        switch first {
        case .thinSnapshots:
            detail = "Disk space is tight. Thin \(snapshotCount) local Time Machine \(snapshotCount == 1 ? "snapshot" : "snapshots")."
        case .freePurgeable:
            detail = "Disk space is tight. Ask macOS to free purgeable space."
        default:
            detail = MaintenanceTask.task(first).title + "."
        }
        return SmartScanCardText(value: "\(recommended.count) recommended", detail: detail)
    }
}

/// WP9: newer versions of installed apps.
public struct UpdatesFinding: Sendable, Equatable, Codable {
    public let count: Int
    public let homebrewCount: Int
    public let sparkleCount: Int
    public let appStoreCount: Int
    /// Sources that could not be checked (feeds down, brew failed).
    public let problemCount: Int

    public init(updates: [AppUpdate], problemCount: Int = 0) {
        count = updates.count
        homebrewCount = updates.filter { $0.source == .homebrew }.count
        sparkleCount = updates.filter { $0.source == .sparkle }.count
        appStoreCount = updates.filter { $0.source == .appStore }.count
        self.problemCount = problemCount
    }

    public var card: SmartScanCardText {
        if count == 0 {
            let note = problemCount > 0 ? " Some sources could not be checked." : ""
            return SmartScanCardText(value: "Up to date", detail: "No newer versions found.\(note)")
        }
        var parts: [String] = []
        if homebrewCount > 0 { parts.append("\(homebrewCount) via Homebrew") }
        if sparkleCount > 0 { parts.append("\(sparkleCount) Sparkle") }
        if appStoreCount > 0 { parts.append("\(appStoreCount) App Store") }
        return SmartScanCardText(value: "\(count) \(count == 1 ? "update" : "updates")", detail: parts.joined(separator: ", ") + ".")
    }
}

// MARK: - Safe actions

/// What "Run safe actions" is allowed to touch: System Junk items marked Safe that need no
/// admin rights. Large files, apps, startup items and maintenance only ever get a "Review" link.
public enum SmartScanSafeActions {
    public static func items(fromJunk items: [ScanItem]) -> [ScanItem] {
        items.filter { $0.moduleID == .junk && $0.risk == .safe && $0.selectedByDefault && !$0.requiresAdmin }
    }
}

// MARK: - Last scan snapshot

/// Summary of the last finished Smart Scan. Persisted so the Overview (and later the menu bar,
/// WP11) can say "last scan yesterday, 4.2 GB safe to clean" after a relaunch.
public struct SmartScanSnapshot: Sendable, Equatable, Codable {
    public let startedAt: Date
    public let finishedAt: Date
    public var junk: JunkFinding?
    public var largeFiles: LargeFilesFinding?
    public var applications: ApplicationsFinding?
    public var startup: StartupFinding?
    public var maintenance: MaintenanceFinding?
    /// WP9. Optional, so snapshots saved before it existed still decode.
    public var updates: UpdatesFinding?

    public init(startedAt: Date, finishedAt: Date, junk: JunkFinding? = nil, largeFiles: LargeFilesFinding? = nil,
                applications: ApplicationsFinding? = nil, startup: StartupFinding? = nil, maintenance: MaintenanceFinding? = nil,
                updates: UpdatesFinding? = nil) {
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.junk = junk
        self.largeFiles = largeFiles
        self.applications = applications
        self.startup = startup
        self.maintenance = maintenance
        self.updates = updates
    }

    public var safeBytes: Int64 { junk?.safeBytes ?? 0 }

    /// Number of areas with something worth a look (for a badge or a notification).
    public var attentionCount: Int {
        var n = 0
        if (junk?.safeCount ?? 0) > 0 { n += 1 }
        if (largeFiles?.oldCount ?? 0) > 0 { n += 1 }
        if (applications?.unusedCount ?? 0) > 0 { n += 1 }
        if let s = startup, s.newCount + s.brokenCount + s.suspiciousCount > 0 { n += 1 }
        if !(maintenance?.recommended.isEmpty ?? true) { n += 1 }
        if (updates?.count ?? 0) > 0 { n += 1 }
        return n
    }

    /// One line, e.g. "4.2 GB safe to clean, 2 more areas to review".
    public var headline: String {
        let others = attentionCount - ((junk?.safeCount ?? 0) > 0 ? 1 : 0)
        let more = others > 0 ? "\(others) \(others == 1 ? "area" : "areas") to review" : nil
        if safeBytes > 0 {
            return "\(ByteFormat.string(safeBytes)) safe to clean" + (more.map { ", \($0)" } ?? "")
        }
        return more ?? "Nothing to clean"
    }

    public static func decode(_ data: Data) -> SmartScanSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SmartScanSnapshot.self, from: data)
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
}
