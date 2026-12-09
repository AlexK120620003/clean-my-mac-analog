import Foundation

// Shared contract between all packages and feature modules.
// Changes here go through a separate small "contract change" PR (see PLAN.md, section 8).

/// How risky it is to remove an item. Drives pre-selection and the risk badge.
public enum Risk: String, Codable, Sendable, CaseIterable, Comparable {
    /// Regenerated automatically or clearly disposable. Pre-selected.
    case safe
    /// Probably fine to remove, but the user should look first. Not pre-selected.
    case review
    /// Removing may lose data or settings. Not pre-selected, shows warning text.
    case caution

    public var selectedByDefault: Bool { self == .safe }

    private var order: Int {
        switch self {
        case .safe: 0
        case .review: 1
        case .caution: 2
        }
    }

    public static func < (lhs: Risk, rhs: Risk) -> Bool { lhs.order < rhs.order }
}

/// Where removed items go.
public enum RemoveMode: String, Codable, Sendable {
    /// Move to the user's Trash. Default, reversible.
    case trash
    /// Delete permanently. Only for caches that rebuild themselves.
    case delete
}

/// Every feature module of the app. Raw values are stable identifiers (used in logs and rules).
public enum ModuleID: String, Codable, Sendable, CaseIterable, Hashable {
    case overview
    case junk
    case largeFiles
    case duplicates
    case downloads
    case aiClutter
    case cloud
    case emailCleanup
    case spaceMap
    case uninstaller
    case updates
    case leftovers
    case startupItems
    case maintenance
    case monitor
    case browsers
    case privacy
    case security
    case history
    case settings
}

public struct ScanItem: Identifiable, Codable, Sendable, Hashable {
    /// Stable hash of path + module, so selection survives a rescan.
    public let id: String
    public let url: URL
    /// Allocated size on disk (not logical size).
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let moduleID: ModuleID
    /// Rule or category identifier, e.g. "xcode-derived-data".
    public let categoryID: String
    public let risk: Risk
    public let selectedByDefault: Bool
    /// Why this is safe (or not) to remove. Shown in the UI next to each row.
    public let reason: String
    public let lastUsed: Date?
    public let requiresAdmin: Bool
    /// How the rule wants this item removed.
    public let mode: RemoveMode

    public init(
        url: URL,
        sizeBytes: Int64,
        isDirectory: Bool,
        moduleID: ModuleID,
        categoryID: String,
        risk: Risk,
        selectedByDefault: Bool? = nil,
        reason: String,
        lastUsed: Date? = nil,
        requiresAdmin: Bool = false,
        mode: RemoveMode = .trash
    ) {
        self.id = ScanItem.makeID(path: url.path, module: moduleID)
        self.url = url
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.moduleID = moduleID
        self.categoryID = categoryID
        self.risk = risk
        self.selectedByDefault = selectedByDefault ?? risk.selectedByDefault
        self.reason = reason
        self.lastUsed = lastUsed
        self.requiresAdmin = requiresAdmin
        self.mode = mode
    }

    /// FNV-1a 64-bit. Deterministic across launches and platforms (unlike `Hasher`).
    public static func makeID(path: String, module: ModuleID) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(module.rawValue):\(path)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

public struct ScanResult: Sendable {
    public let moduleID: ModuleID
    public let startedAt: Date
    public let finishedAt: Date
    public let items: [ScanItem]
    /// Locations skipped because of missing permissions (shown as "No access", never as empty).
    public let inaccessible: [URL]

    public init(moduleID: ModuleID, startedAt: Date, finishedAt: Date, items: [ScanItem], inaccessible: [URL]) {
        self.moduleID = moduleID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.items = items
        self.inaccessible = inaccessible
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
}

public struct ScanProgress: Sendable, Equatable {
    public let moduleID: ModuleID
    public let currentPath: String
    public let itemsFound: Int
    public let bytesFound: Int64
    /// nil when the total amount of work is unknown (indeterminate progress).
    public let fraction: Double?

    public init(moduleID: ModuleID, currentPath: String, itemsFound: Int, bytesFound: Int64, fraction: Double?) {
        self.moduleID = moduleID
        self.currentPath = currentPath
        self.itemsFound = itemsFound
        self.bytesFound = bytesFound
        self.fraction = fraction
    }
}

public enum ScanEvent: Sendable {
    case progress(ScanProgress)
    case finished(ScanResult)
}

public struct ScanOptions: Sendable {
    /// Extra paths the user never wants touched (from Settings > Exclusions).
    public var exclusions: [String]
    /// Bundle identifiers of currently running apps (rules can skip their caches).
    public var runningBundleIDs: Set<String>
    public var now: Date

    public init(exclusions: [String] = [], runningBundleIDs: Set<String> = [], now: Date = Date()) {
        self.exclusions = exclusions
        self.runningBundleIDs = runningBundleIDs
        self.now = now
    }
}

public struct RemoveRequest: Sendable {
    public let items: [ScanItem]
    /// Overrides each item's own mode when set (e.g. user chose "always Trash").
    public let modeOverride: RemoveMode?
    public let dryRun: Bool
    /// When the items were scanned. A file the user picked by hand (not pre-selected by the scan)
    /// that was modified after this moment is kept and reported as changed: what was reviewed is
    /// no longer what is on disk. nil skips the check. See `SafeRemover.changedSinceScan`.
    public let unchangedSince: Date?

    public init(items: [ScanItem], modeOverride: RemoveMode? = .trash, dryRun: Bool, unchangedSince: Date? = nil) {
        self.items = items
        self.modeOverride = modeOverride
        self.dryRun = dryRun
        self.unchangedSince = unchangedSince
    }
}

public struct RemoveFailure: Sendable, Hashable, Codable {
    public let itemID: ScanItem.ID
    public let path: String
    public let message: String

    public init(itemID: ScanItem.ID, path: String, message: String) {
        self.itemID = itemID
        self.path = path
        self.message = message
    }

    /// Message of the failure recorded for a file that was modified after the scan.
    public static let changedSinceScanMessage = "Changed since the scan. Scan again to review it."

    public var isChangedSinceScan: Bool { message == RemoveFailure.changedSinceScanMessage }
}

/// An item moved to the Trash, kept so the operation can be undone.
public struct TrashedItem: Sendable, Hashable, Codable {
    public let itemID: ScanItem.ID
    public let originalURL: URL
    public let trashURL: URL

    public init(itemID: ScanItem.ID, originalURL: URL, trashURL: URL) {
        self.itemID = itemID
        self.originalURL = originalURL
        self.trashURL = trashURL
    }
}

public struct RemoveReport: Sendable {
    public let freedBytesEstimated: Int64
    /// Volume free space delta. nil for dry runs or when it could not be measured.
    public let freedBytesMeasured: Int64?
    public let succeeded: [ScanItem.ID]
    public let failed: [RemoveFailure]
    public let skippedNeedsAdmin: [ScanItem.ID]
    public let dryRun: Bool
    public let mode: RemoveMode
    /// Items that went to the Trash and can be put back (Undo).
    public let trashed: [TrashedItem]

    public init(
        freedBytesEstimated: Int64,
        freedBytesMeasured: Int64?,
        succeeded: [ScanItem.ID],
        failed: [RemoveFailure],
        skippedNeedsAdmin: [ScanItem.ID],
        dryRun: Bool,
        mode: RemoveMode,
        trashed: [TrashedItem] = []
    ) {
        self.freedBytesEstimated = freedBytesEstimated
        self.freedBytesMeasured = freedBytesMeasured
        self.succeeded = succeeded
        self.failed = failed
        self.skippedNeedsAdmin = skippedNeedsAdmin
        self.dryRun = dryRun
        self.mode = mode
        self.trashed = trashed
    }

    public var canUndo: Bool { !dryRun && !trashed.isEmpty }

    /// Items kept because they were modified after the scan (`RemoveRequest.unchangedSince`).
    public var changedSinceScan: [RemoveFailure] { failed.filter { $0.isChangedSinceScan } }

    /// Ending for result messages: ", 2 changed since the scan and were kept, 1 failed".
    /// Empty when nothing went wrong.
    public var problemsNote: String {
        let changed = changedSinceScan.count
        let other = failed.count - changed
        var note = ""
        if changed > 0 { note += ", \(changed) changed since the scan and \(changed == 1 ? "was" : "were") kept" }
        if other > 0 { note += ", \(other) failed" }
        return note
    }

    /// What to show as "freed": the measured delta for permanent deletes when it is positive,
    /// the estimate otherwise (Trash moves free the space only once the Trash is emptied).
    public var freedBytes: Int64 {
        if mode == .delete, let measured = freedBytesMeasured, measured > 0 { return measured }
        return freedBytesEstimated
    }
}

/// Every scanning module conforms to this.
public protocol Scanner: Sendable {
    var moduleID: ModuleID { get }
    func scan(options: ScanOptions) -> AsyncThrowingStream<ScanEvent, Error>
}

/// The single removal entry point. Implemented by `SafeRemover`.
public protocol Remover: Sendable {
    func remove(_ request: RemoveRequest) async -> RemoveReport
}
