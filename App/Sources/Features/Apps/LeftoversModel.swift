import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// Leftovers (brief 5.10): data from apps that are no longer installed. Nothing is pre-selected.
@MainActor
@Observable
final class LeftoversModel {
    enum Phase: Equatable {
        case idle
        case scanning
        case results
    }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var groups: [OrphanGroup] = []
    private(set) var inaccessible: [URL] = []
    private(set) var scannedAt: Date?
    var selection: Set<ScanItem.ID> = []
    var collapsed: Set<String> = []
    var isConfirming = false
    private var task: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        task?.cancel()
        self.env = env
        phase = .idle
        groups = []
        inaccessible = []
        selection = []
        scannedAt = nil
        isConfirming = false
    }

    var totalBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }

    var sidebarBadge: String? {
        guard phase == .results, totalBytes > 0 else { return nil }
        return ByteFormat.string(totalBytes)
    }

    var selectedItems: [ScanItem] { groups.flatMap(\.items).filter { selection.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }

    func scan() {
        task?.cancel()
        phase = .scanning
        let env = self.env
        task = Task { [weak self] in
            let apps = await env.appScanner().installedApps()
            let finder = env.orphanFinder()
            let result = await Task.detached(priority: .userInitiated) { finder.find(installedApps: apps) }.value
            guard let self, !Task.isCancelled else { return }
            self.groups = result.groups
            self.inaccessible = result.inaccessible
            let ids = Set(result.groups.flatMap(\.items).map(\.id))
            self.selection.formIntersection(ids)
            self.scannedAt = result.finishedAt
            self.phase = .results
        }
    }

    // MARK: Selection

    func toggle(_ item: ScanItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func checkState(_ group: OrphanGroup) -> CheckState {
        CheckState(selected: group.items.filter { selection.contains($0.id) }.count, total: group.items.count)
    }

    func toggleGroup(_ group: OrphanGroup) {
        if checkState(group) == .on {
            group.items.forEach { selection.remove($0.id) }
        } else {
            group.items.forEach { selection.insert($0.id) }
        }
    }

    func toggleCollapsed(_ group: OrphanGroup) {
        if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
    }

    // MARK: Removal

    func removeSelected(app: AppModel) async {
        isConfirming = false
        let items = selectedItems
        guard !items.isEmpty else { return }
        let dryRun = app.settings.dryRun
        if !dryRun {
            // launchd forgets an agent before its plist goes to the Trash.
            for item in items where item.categoryID == "orphan.\(LeftoverLocation.launchAgents.rawValue)" {
                await env.apps.processes.unloadLaunchAgent(at: item.url)
            }
        }
        let remover = env.orphanRemover(exclusions: app.settings.exclusions)
        let result = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: dryRun))
        let count = CountFormat.items(result.succeeded.count)
        let size = ByteFormat.about(result.freedBytesEstimated)
        let failed = result.failed.isEmpty ? "" : ", \(result.failed.count) failed"
        if result.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let removed = Set(result.succeeded)
        groups = groups.compactMap { group in
            let kept = group.items.filter { !removed.contains($0.id) }
            return kept.isEmpty ? nil : OrphanGroup(id: group.id, name: group.name, bundleIDs: group.bundleIDs,
                                                    confidence: group.confidence, reason: group.reason, items: kept)
        }
        selection.subtract(removed)
        let trashed = result.trashed
        app.showToast(
            "Moved \(count) to Trash, \(size)\(failed)",
            undo: result.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: result.canUndo ? "Reveal in Trash" : nil,
            secondary: result.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        let failed = env.orphanRemover(exclusions: app.settings.exclusions).restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        scan()
    }
}
