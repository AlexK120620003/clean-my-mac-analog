import Foundation

/// Stable identifiers of the maintenance tasks (DESIGN_BRIEF.md 5.13). Raw values are stored
/// in the last-run file, keep them stable.
public enum MaintenanceTaskID: String, Sendable, Codable, CaseIterable, Hashable {
    case thinSnapshots = "snapshots"
    case flushDNS = "dns"
    case reindexSpotlight = "spotlight"
    case freePurgeable = "purgeable"
    case freeRAM = "ram"
    case speedUpMail = "mail"
    case resetPermissions = "permissions"
    case periodic
}

/// Static description of a task. Live state (snapshots, last run, recommended) lives in the model.
public struct MaintenanceTask: Identifiable, Sendable, Hashable {
    public let id: MaintenanceTaskID
    public let title: String
    public let summary: String
    public let whenToUse: String
    /// Honest caveat shown in amber, if any.
    public let note: String?
    public let requiresAdmin: Bool
    /// Deletes something (snapshots, the Mail index). These respect the global dry-run switch
    /// and ask for confirmation; harmless tasks like Flush DNS run normally.
    public let removesData: Bool
    /// Bundle ID of an app that must be closed first.
    public let requiresClosedApp: String?

    public init(id: MaintenanceTaskID, title: String, summary: String, whenToUse: String, note: String? = nil,
                requiresAdmin: Bool, removesData: Bool, requiresClosedApp: String? = nil) {
        self.id = id
        self.title = title
        self.summary = summary
        self.whenToUse = whenToUse
        self.note = note
        self.requiresAdmin = requiresAdmin
        self.removesData = removesData
        self.requiresClosedApp = requiresClosedApp
    }

    public static let mailBundleID = "com.apple.mail"

    public static let catalog: [MaintenanceTask] = [
        MaintenanceTask(
            id: .thinSnapshots, title: "Thin Time Machine snapshots",
            summary: "Deletes the local Time Machine snapshots on the startup disk. Backups on your backup disk are not touched.",
            whenToUse: "Disk is almost full and a lot of space shows as purgeable.",
            requiresAdmin: true, removesData: true
        ),
        MaintenanceTask(
            id: .flushDNS, title: "Flush DNS cache",
            summary: "Clears cached DNS lookups so the Mac asks the DNS server again.",
            whenToUse: "A site does not open after a DNS or VPN change.",
            requiresAdmin: true, removesData: false
        ),
        MaintenanceTask(
            id: .reindexSpotlight, title: "Reindex Spotlight",
            summary: "Erases and rebuilds the Spotlight index for the startup disk.",
            whenToUse: "Search misses files you know exist.",
            note: "Indexing takes a while and uses CPU in the background.",
            requiresAdmin: true, removesData: false
        ),
        MaintenanceTask(
            id: .freePurgeable, title: "Free up purgeable space",
            summary: "Asks macOS to reclaim purgeable space now by thinning local snapshots at the highest urgency.",
            whenToUse: "Apps say the disk is full but Finder shows free space.",
            note: "Downloaded iCloud files are handled in Cloud, not here.",
            requiresAdmin: true, removesData: true
        ),
        MaintenanceTask(
            id: .freeRAM, title: "Free up RAM",
            summary: "Purges the file cache from memory.",
            whenToUse: "Rarely useful on modern macOS.",
            note: "Honest note: the cache refills, and apps may get slower for a bit.",
            requiresAdmin: true, removesData: false
        ),
        MaintenanceTask(
            id: .speedUpMail, title: "Speed up Mail",
            summary: "Moves the Mail envelope index to the Trash. Mail rebuilds it on the next launch.",
            whenToUse: "Mail search is slow or broken.",
            note: "Mail must be closed. The first launch after this takes a few minutes.",
            requiresAdmin: false, removesData: true, requiresClosedApp: mailBundleID
        ),
        MaintenanceTask(
            id: .resetPermissions, title: "Reset home folder permissions",
            summary: "Resets ownership and permissions in your home folder to the defaults.",
            whenToUse: "Files in your home folder say you have no access.",
            note: "Can take several minutes on a big home folder.",
            requiresAdmin: true, removesData: false
        ),
        MaintenanceTask(
            id: .periodic, title: "Run periodic scripts",
            summary: "Runs the daily, weekly and monthly BSD maintenance scripts.",
            whenToUse: "Kept for parity; macOS runs these itself.",
            requiresAdmin: true, removesData: false
        ),
    ]

    public static func task(_ id: MaintenanceTaskID) -> MaintenanceTask {
        // The catalog covers every case; the test suite checks it.
        catalog.first { $0.id == id }!
    }
}

/// A local Time Machine snapshot on the startup volume.
public struct LocalSnapshot: Sendable, Hashable, Identifiable {
    /// "2026-11-28-101530", the form tmutil takes for deletion.
    public let dateString: String
    public var id: String { dateString }

    public init?(dateString: String) {
        guard LocalSnapshot.isValidDate(dateString) else { return nil }
        self.dateString = dateString
    }

    /// Local time, as tmutil names snapshots.
    public var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.date(from: dateString)
    }

    /// Exactly `dddd-dd-dd-dddddd`.
    public static func isValidDate(_ s: String) -> Bool {
        let chars = Array(s.utf8)
        guard chars.count == 17 else { return false }
        for (i, c) in chars.enumerated() {
            let isDash = i == 4 || i == 7 || i == 10
            if isDash ? c != UInt8(ascii: "-") : !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) { return false }
        }
        return true
    }

    /// Parses `tmutil listlocalsnapshots /` (names like
    /// `com.apple.TimeMachine.2026-11-28-101530.local`) and `tmutil listlocalsnapshotdates /`
    /// (bare dates). Headers and other snapshots are skipped. Sorted oldest first, no duplicates.
    public static func parse(_ output: String) -> [LocalSnapshot] {
        var seen = Set<String>()
        var result: [LocalSnapshot] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("com.apple.TimeMachine.") { line.removeFirst("com.apple.TimeMachine.".count) }
            if line.hasSuffix(".local") { line.removeLast(".local".count) }
            guard let snapshot = LocalSnapshot(dateString: line), seen.insert(line).inserted else { continue }
            result.append(snapshot)
        }
        return result.sorted { $0.dateString < $1.dateString }
    }
}

/// Which tasks to highlight. Deliberately conservative: only snapshot cleanup, and only when
/// the disk is actually tight.
public enum MaintenanceAdvisor {
    /// Below this share of free space the disk counts as tight.
    public static let tightFreeFraction = 0.15

    public static func recommendations(snapshotCount: Int, volume: VolumeUsage?) -> Set<MaintenanceTaskID> {
        guard let volume, volume.totalBytes > 0 else { return [] }
        let freeFraction = Double(volume.availableBytes) / Double(volume.totalBytes)
        guard freeFraction < tightFreeFraction else { return [] }
        if snapshotCount > 0 { return [.thinSnapshots] }
        if volume.purgeableBytes > 5_000_000_000 { return [.freePurgeable] }
        return []
    }
}
