import Foundation

/// The only code path in the app that removes files (PLAN.md, section 6, "safety layer").
///
/// For every item: policy check (blocklist beats allowlist), existence check, "changed since
/// the scan" check for reviewed files, symlinks are removed as links and never resolved, then
/// Trash or delete. Dry runs produce the same report
/// without touching anything. Every call is written to the operation log.
public struct SafeRemover: Remover {
    public let fileSystem: FileSystem
    public let operations: FileOperations
    public let policy: SafetyPolicy
    public let log: OperationLogging?
    public let clock: @Sendable () -> Date

    public init(
        fileSystem: FileSystem,
        operations: FileOperations,
        policy: SafetyPolicy,
        log: OperationLogging?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileSystem = fileSystem
        self.operations = operations
        self.policy = policy
        self.log = log
        self.clock = clock
    }

    public func remove(_ request: RemoveRequest) async -> RemoveReport {
        let volume = fileSystem.homeDirectory
        let freeBefore = request.dryRun ? nil : operations.volumeAvailableCapacity(for: volume)

        var succeeded: [ScanItem.ID] = []
        var succeededPaths: [String] = []
        var failed: [RemoveFailure] = []
        var skipped: [ScanItem.ID] = []
        var estimated: Int64 = 0
        var modesUsed = Set<RemoveMode>()
        var trashed: [TrashedItem] = []

        for item in request.items {
            let mode = request.modeOverride ?? item.mode
            if item.requiresAdmin {
                // Privileged removal goes through PrivilegedRunner (WP6), never through here.
                skipped.append(item.id)
                continue
            }
            if case let .blocked(reason) = policy.check(item.url, mode: mode) {
                failed.append(RemoveFailure(itemID: item.id, path: item.url.path, message: reason))
                continue
            }
            guard let info = try? fileSystem.info(at: item.url) else {
                failed.append(RemoveFailure(itemID: item.id, path: item.url.path, message: "No longer exists"))
                continue
            }
            if let since = request.unchangedSince, SafeRemover.changedSinceScan(item, info: info, since: since, now: clock()) {
                failed.append(RemoveFailure(itemID: item.id, path: item.url.path, message: RemoveFailure.changedSinceScanMessage))
                continue
            }
            if !request.dryRun {
                do {
                    switch mode {
                    case .trash:
                        if let location = try operations.trashItem(at: item.url) {
                            trashed.append(TrashedItem(itemID: item.id, originalURL: item.url, trashURL: location))
                        }
                    case .delete: try operations.removeItem(at: item.url)
                    }
                } catch {
                    failed.append(RemoveFailure(itemID: item.id, path: item.url.path, message: String(describing: error)))
                    continue
                }
            }
            modesUsed.insert(mode)
            succeeded.append(item.id)
            succeededPaths.append(item.url.path)
            estimated += item.sizeBytes
        }

        // Report "delete" only when every removed item was deleted permanently.
        let reportMode: RemoveMode = modesUsed == [.delete] ? .delete : .trash
        // The free space delta only means something for permanent deletes: the Trash lives on the
        // same volume, so moving items there frees nothing until it is emptied (the delta is ~0).
        var measured: Int64?
        if reportMode == .delete, let before = freeBefore,
           let after = operations.volumeAvailableCapacity(for: volume) {
            measured = max(0, after - before)
        }

        let report = RemoveReport(
            freedBytesEstimated: estimated,
            freedBytesMeasured: measured,
            succeeded: succeeded,
            failed: failed,
            skippedNeedsAdmin: skipped,
            dryRun: request.dryRun,
            mode: reportMode,
            trashed: trashed
        )

        if let log, !request.items.isEmpty {
            let record = OperationRecord(
                date: clock(),
                module: request.items.first?.moduleID ?? .junk,
                mode: reportMode,
                dryRun: request.dryRun,
                succeededCount: succeeded.count,
                failedCount: failed.count,
                skippedCount: skipped.count,
                bytesEstimated: estimated,
                bytesMeasured: measured,
                paths: succeededPaths,
                failures: failed
            )
            try? log.append(record)
        }
        return report
    }

    /// True when a file the user reviewed was modified after the scan, so the size and date they
    /// saw are stale.
    ///
    /// Deliberately narrow, to stay free of false alarms:
    /// - Folders are not checked. Caches and app data change all the time, so a folder that is
    ///   in use would be refused after every rescan.
    /// - Items the scan pre-selects are disposable by definition (live logs, caches), so a change
    ///   does not matter.
    /// - A date in the future says nothing about the scan and is ignored.
    public static func changedSinceScan(_ item: ScanItem, info: FileInfo, since: Date, now: Date) -> Bool {
        guard !item.selectedByDefault, !info.isDirectory || info.isSymlink, let modified = info.modified else { return false }
        return modified > since && modified <= now
    }

    /// Undo for Trash operations: moves items back. Returns the ones that could not be restored.
    public func restore(_ items: [TrashedItem]) -> [TrashedItem] {
        var failed: [TrashedItem] = []
        for item in items {
            // Only restore into places this module was allowed to clean in the first place.
            guard policy.check(item.originalURL, mode: .trash).isAllowed else {
                failed.append(item)
                continue
            }
            do {
                try operations.restoreItem(from: item.trashURL, to: item.originalURL)
            } catch {
                failed.append(item)
            }
        }
        return failed
    }
}
