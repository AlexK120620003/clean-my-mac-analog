import Foundation

/// Turns a selection into `RemoveRequest`s for `SafeRemover`.
///
/// The app normally forces Trash mode ("always Trash" unless the user opted into permanent
/// deletion of rebuildable caches). Items that are already in the Trash are the exception:
/// moving them "to the Trash" does nothing, so they always use their rule's own mode (delete).
public enum JunkRemovalPlan {
    /// Categories whose items always use the rule's own mode, whatever the user's preference.
    public static let ownModeCategories: Set<String> = ["user-trash", JunkRules.volumeTrashRuleID]

    /// Simulators are deleted by Xcode's own tool (`SimulatorRemover`), never as files.
    public static func isSimulator(_ item: ScanItem) -> Bool {
        item.categoryID == SimulatorDeviceInfo.ruleID
    }

    /// Requests for everything `SafeRemover` handles. Simulators are left out.
    /// - Parameter preferTrash: true when everything else should go to the Trash.
    /// - Parameter scannedAt: when the items were scanned (`RemoveRequest.unchangedSince`).
    public static func requests(for items: [ScanItem], preferTrash: Bool, dryRun: Bool, scannedAt: Date? = nil) -> [RemoveRequest] {
        let files = items.filter { !isSimulator($0) }
        let own = files.filter { ownModeCategories.contains($0.categoryID) }
        let rest = files.filter { !ownModeCategories.contains($0.categoryID) }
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
        if isSimulator(item) { return .delete }
        if ownModeCategories.contains(item.categoryID) { return item.mode }
        return preferTrash ? .trash : item.mode
    }

    /// True when at least one item in the selection is deleted permanently.
    public static func deletesPermanently(_ items: [ScanItem], preferTrash: Bool) -> Bool {
        items.contains { effectiveMode(of: $0, preferTrash: preferTrash) == .delete }
    }

    /// Runs every request through the remover, simulators through `simulators`, and merges the
    /// reports into one. Without a simulator remover, simulators are reported as failed.
    public static func run(_ items: [ScanItem], preferTrash: Bool, dryRun: Bool, scannedAt: Date? = nil,
                           remover: Remover, simulators: SimulatorRemover? = nil) async -> RemoveReport {
        var reports: [RemoveReport] = []
        for request in requests(for: items, preferTrash: preferTrash, dryRun: dryRun, scannedAt: scannedAt) {
            reports.append(await remover.remove(request))
        }
        let devices = items.filter(isSimulator)
        if !devices.isEmpty {
            if let simulators {
                reports.append(await simulators.remove(devices, dryRun: dryRun))
            } else {
                let failures = devices.map {
                    RemoveFailure(itemID: $0.id, path: $0.url.path, message: "Simulators are removed through Xcode's simctl, which is not set up here")
                }
                reports.append(RemoveReport(freedBytesEstimated: 0, freedBytesMeasured: nil, succeeded: [], failed: failures,
                                            skippedNeedsAdmin: [], dryRun: dryRun, mode: .trash))
            }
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
