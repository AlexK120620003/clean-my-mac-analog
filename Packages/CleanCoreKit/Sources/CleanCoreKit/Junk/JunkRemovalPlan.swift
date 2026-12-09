import Foundation

/// Turns a selection into `RemoveRequest`s for `SafeRemover`.
///
/// The app normally forces Trash mode ("always Trash" unless the user opted into permanent
/// deletion of rebuildable caches). Items that are already in the Trash are the exception:
/// moving them "to the Trash" does nothing, so they always use their rule's own mode (delete).
public enum JunkRemovalPlan {
    /// Categories whose items always use the rule's own mode, whatever the user's preference.
    public static let ownModeCategories: Set<String> = ["user-trash", JunkRules.volumeTrashRuleID]

    /// - Parameter preferTrash: true when everything else should go to the Trash.
    /// - Parameter scannedAt: when the items were scanned (`RemoveRequest.unchangedSince`).
    public static func requests(for items: [ScanItem], preferTrash: Bool, dryRun: Bool, scannedAt: Date? = nil) -> [RemoveRequest] {
        let own = items.filter { ownModeCategories.contains($0.categoryID) }
        let rest = items.filter { !ownModeCategories.contains($0.categoryID) }
        var requests: [RemoveRequest] = []
        if !rest.isEmpty {
            requests.append(RemoveRequest(items: rest, modeOverride: preferTrash ? .trash : nil, dryRun: dryRun, unchangedSince: scannedAt))
        }
        if !own.isEmpty {
            requests.append(RemoveRequest(items: own, modeOverride: nil, dryRun: dryRun, unchangedSince: scannedAt))
        }
        return requests
    }

    /// The mode each item will actually be removed with.
    public static func effectiveMode(of item: ScanItem, preferTrash: Bool) -> RemoveMode {
        if ownModeCategories.contains(item.categoryID) { return item.mode }
        return preferTrash ? .trash : item.mode
    }

    /// True when at least one item in the selection is deleted permanently.
    public static func deletesPermanently(_ items: [ScanItem], preferTrash: Bool) -> Bool {
        items.contains { effectiveMode(of: $0, preferTrash: preferTrash) == .delete }
    }

    /// Runs every request through the remover and merges the reports into one.
    public static func run(_ items: [ScanItem], preferTrash: Bool, dryRun: Bool, scannedAt: Date? = nil,
                           remover: Remover) async -> RemoveReport {
        var reports: [RemoveReport] = []
        for request in requests(for: items, preferTrash: preferTrash, dryRun: dryRun, scannedAt: scannedAt) {
            reports.append(await remover.remove(request))
        }
        return merge(reports, dryRun: dryRun)
    }

    public static func merge(_ reports: [RemoveReport], dryRun: Bool) -> RemoveReport {
        let measured = reports.compactMap(\.freedBytesMeasured)
        // Same convention as SafeRemover: "delete" only when everything was deleted.
        let allDeleted = !reports.isEmpty && reports.allSatisfy { $0.mode == .delete || $0.succeeded.isEmpty }
            && reports.contains { $0.mode == .delete && !$0.succeeded.isEmpty }
        return RemoveReport(
            freedBytesEstimated: reports.reduce(0) { $0 + $1.freedBytesEstimated },
            // A measured total only makes sense when every part was a permanent delete.
            freedBytesMeasured: allDeleted && !measured.isEmpty ? measured.reduce(0, +) : nil,
            succeeded: reports.flatMap(\.succeeded),
            failed: reports.flatMap(\.failed),
            skippedNeedsAdmin: reports.flatMap(\.skippedNeedsAdmin),
            dryRun: dryRun,
            mode: allDeleted ? .delete : .trash,
            trashed: reports.flatMap(\.trashed)
        )
    }
}
