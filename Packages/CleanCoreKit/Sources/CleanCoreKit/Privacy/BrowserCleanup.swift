import Foundation

/// Runs in-place database edits. Implemented with SQLite in CleanMacKit.
public protocol SQLiteCleaning: Sendable {
    /// Runs the job's statements in one transaction, skipping statements whose table does not
    /// exist. Throws (and rolls back) on the first failure, e.g. when the browser still holds a lock.
    func run(_ job: SQLCleanupJob) throws
}

/// What clearing a set of browser data items means in practice: files for SafeRemover and
/// database edits for `SQLiteCleaning`.
public struct BrowserCleanupPlan: Sendable {
    public let fileItems: [ScanItem]
    public let sqlJobs: [SQLCleanupJob]

    public init(items: [BrowserDataItem], browserNames: [String: String] = [:]) {
        var files: [ScanItem] = []
        var seen = Set<String>()
        for item in items {
            let name = browserNames[item.browserID] ?? item.browserID
            for file in item.files where seen.insert(file.url.path).inserted {
                files.append(ScanItem(
                    url: file.url, sizeBytes: file.sizeBytes, isDirectory: file.isDirectory,
                    moduleID: .privacy, categoryID: "browser-\(item.kind.rawValue)", risk: item.kind.risk,
                    reason: "\(name) \(item.kind.title.lowercased())", mode: .trash
                ))
            }
        }
        // A database that goes to the Trash anyway needs no editing (Chromium history + downloads).
        let jobs = items.compactMap(\.sql).filter { !seen.contains($0.database.path) }
        var uniqueJobs: [SQLCleanupJob] = []
        for job in jobs where !uniqueJobs.contains(job) { uniqueJobs.append(job) }
        self.fileItems = files
        self.sqlJobs = uniqueJobs
    }

    public var isEmpty: Bool { fileItems.isEmpty && sqlJobs.isEmpty }
    public var bytes: Int64 { fileItems.reduce(0) { $0 + $1.sizeBytes } }

    /// Only the exact files of this plan may be removed.
    public func policy(home: String, exclusions: [String]) -> SafetyPolicy {
        SafetyPolicy(home: home, allowedRoots: [], allowedExactPaths: fileItems.map(\.url.path), userExclusions: exclusions)
    }
}

public struct SQLCleanupFailure: Sendable, Hashable {
    public let job: SQLCleanupJob
    public let message: String

    public init(job: SQLCleanupJob, message: String) {
        self.job = job
        self.message = message
    }
}

public struct BrowserCleanupReport: Sendable {
    public let files: RemoveReport
    public let sqlSucceeded: [SQLCleanupJob]
    public let sqlFailed: [SQLCleanupFailure]
    public let dryRun: Bool

    public var failureCount: Int { files.failed.count + sqlFailed.count }
    public var firstFailureMessage: String? { files.failed.first?.message ?? sqlFailed.first?.message }
}

/// Clears browser data: files through SafeRemover (Trash, Undo), databases in place.
public struct BrowserCleaner: Sendable {
    public let fileSystem: FileSystem
    public let operations: FileOperations
    public let sqlite: SQLiteCleaning
    public let log: OperationLogging?
    public let clock: @Sendable () -> Date

    public init(fileSystem: FileSystem, operations: FileOperations, sqlite: SQLiteCleaning, log: OperationLogging?,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.fileSystem = fileSystem
        self.operations = operations
        self.sqlite = sqlite
        self.log = log
        self.clock = clock
    }

    public func remover(for plan: BrowserCleanupPlan, exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: fileSystem, operations: operations,
                    policy: plan.policy(home: fileSystem.homeDirectory.path, exclusions: exclusions), log: log, clock: clock)
    }

    public func clean(_ plan: BrowserCleanupPlan, dryRun: Bool, exclusions: [String] = []) async -> BrowserCleanupReport {
        let files = await remover(for: plan, exclusions: exclusions)
            .remove(RemoveRequest(items: plan.fileItems, modeOverride: .trash, dryRun: dryRun))

        var succeeded: [SQLCleanupJob] = []
        var failed: [SQLCleanupFailure] = []
        for job in plan.sqlJobs {
            guard fileSystem.exists(job.database) else {
                failed.append(SQLCleanupFailure(job: job, message: "No longer exists"))
                continue
            }
            if dryRun {
                succeeded.append(job)
                continue
            }
            do {
                try sqlite.run(job)
                succeeded.append(job)
            } catch {
                failed.append(SQLCleanupFailure(job: job, message: Self.message(error)))
            }
        }
        if !plan.sqlJobs.isEmpty {
            PrivacyLog.append(to: log, date: clock(), dryRun: dryRun,
                              succeeded: succeeded.map { "\($0.database.path) (\($0.label))" },
                              failed: failed.map { ("\($0.job.database.path) (\($0.job.label))", $0.message) })
        }
        return BrowserCleanupReport(files: files, sqlSucceeded: succeeded, sqlFailed: failed, dryRun: dryRun)
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

/// History entries for Privacy actions that are not file removals (database edits, Wi-Fi,
/// permission resets). File removals are logged by SafeRemover itself.
public enum PrivacyLog {
    public static func append(to log: OperationLogging?, date: Date, dryRun: Bool, succeeded: [String], failed: [(String, String)]) {
        guard let log, !(succeeded.isEmpty && failed.isEmpty) else { return }
        let record = OperationRecord(
            date: date, module: .privacy, mode: .delete, dryRun: dryRun,
            succeededCount: succeeded.count, failedCount: failed.count, skippedCount: 0,
            bytesEstimated: 0, bytesMeasured: nil, paths: succeeded,
            failures: failed.map { RemoveFailure(itemID: ScanItem.makeID(path: $0.0, module: .privacy), path: $0.0, message: $0.1) }
        )
        try? log.append(record)
    }
}
