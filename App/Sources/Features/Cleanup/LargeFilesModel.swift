import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// Large & Old Files (brief 5.5, WP2). Walks the home folder with `LargeFilesScanner`, filters
/// in memory, removes through `SafeRemover` with the user-files policy (Trash only, dry run aware).
/// Nothing is pre-selected: these are the user's own files.
@MainActor
@Observable
final class LargeFilesModel {
    enum Phase: Equatable {
        case idle
        case scanning(ScanProgress?)
        case results
        case failed(String)
    }

    enum Grouping: Hashable { case kind, folder }

    struct Group: Identifiable {
        let id: String
        let title: String
        let items: [ScanItem]
        var size: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var result: ScanResult?
    /// Settings > Cleanup > Large file threshold, in bytes.
    static let thresholdKey = "largeFileThreshold"
    static let defaultThreshold = 50_000_000
    static var threshold: Int64 {
        let stored = UserDefaults.standard.integer(forKey: thresholdKey)
        return Int64(stored > 0 ? stored : defaultThreshold)
    }

    /// All found items (at least the Settings threshold), largest first. Filters apply on top.
    private(set) var items: [ScanItem] = []
    /// Items the removal policy would refuse (directly in ~, Photos libraries, exclusions).
    private(set) var blocked: Set<ScanItem.ID> = []
    var selection: Set<ScanItem.ID> = []
    var isRemoving = false
    var isConfirming = false
    var lastReport: RemoveReport?

    // Filters (brief 5.5).
    var minSize: Int64 = LargeFilesModel.threshold
    /// Months since last opened; 0 means any time.
    var ageMonths = 0
    var kind: LargeFileKind?
    var grouping: Grouping = .kind

    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        result = nil
        items = []
        blocked = []
        selection = []
        lastReport = nil
        isConfirming = false
    }

    var home: String { env.fileSystem.homeDirectory.path }

    // MARK: Derived

    var filteredItems: [ScanItem] {
        let cutoff: Date? = ageMonths > 0 ? Date().addingTimeInterval(-Double(ageMonths) * 30 * 86_400) : nil
        return items.filter { item in
            guard item.sizeBytes >= minSize else { return false }
            if let kind, item.categoryID != kind.rawValue { return false }
            if let cutoff {
                // No date at all: we cannot claim it is old, so it does not pass an age filter.
                guard let used = item.lastUsed, used < cutoff else { return false }
            }
            return true
        }
    }

    var groups: [Group] {
        let visible = filteredItems
        let dict: [String: [ScanItem]]
        switch grouping {
        case .kind:
            dict = Dictionary(grouping: visible) { $0.categoryID }
        case .folder:
            dict = Dictionary(grouping: visible) { folder(of: $0) }
        }
        return dict
            .map { Group(id: $0.key, title: $0.key, items: $0.value.sorted { $0.sizeBytes > $1.sizeBytes }) }
            .sorted { $0.size != $1.size ? $0.size > $1.size : $0.title < $1.title }
    }

    func folder(of item: ScanItem) -> String {
        PathFormat.abbreviated(item.url.deletingLastPathComponent().path, home: home)
    }

    func kind(of item: ScanItem) -> LargeFileKind {
        LargeFileKind(rawValue: item.categoryID) ?? .other
    }

    var selectedItems: [ScanItem] {
        items.filter { selection.contains($0.id) }
    }

    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    func isSelectable(_ item: ScanItem) -> Bool { !blocked.contains(item.id) }

    // MARK: Scan

    func startScan(settings: AppSettings) {
        scanTask?.cancel()
        phase = .scanning(nil)
        lastReport = nil
        let threshold = Self.threshold
        minSize = max(minSize, threshold)
        let scanner = LargeFilesScanner(services: env.disk, home: home, minimumSize: threshold)
        let options = ScanOptions(exclusions: settings.exclusions)
        let exclusions = settings.exclusions
        scanTask = Task { [weak self] in
            do {
                for try await event in scanner.scan(options: options) {
                    guard let self else { return }
                    switch event {
                    case let .progress(progress):
                        self.phase = .scanning(progress)
                    case let .finished(result):
                        self.apply(result, exclusions: exclusions)
                    }
                }
            } catch is CancellationError {
                self?.phase = self?.result == nil ? .idle : .results
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        phase = result == nil ? .idle : .results
    }

    private func apply(_ result: ScanResult, exclusions: [String]) {
        self.result = result
        items = result.items
        let policy = env.userFilesPolicy(exclusions: exclusions)
        blocked = Set(items.filter { !policy.check($0.url, mode: .trash).isAllowed }.map(\.id))
        // Keep the selection across rescans, but only for items that still exist and are allowed.
        let ids = Set(items.map(\.id))
        selection = selection.filter { ids.contains($0) && !blocked.contains($0) }
        phase = .results
    }

    // MARK: Selection

    func toggle(_ item: ScanItem) {
        guard isSelectable(item) else { return }
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func checkState(for group: Group) -> CheckState {
        let selectable = group.items.filter(isSelectable)
        let n = selectable.filter { selection.contains($0.id) }.count
        return n == 0 ? .off : n == selectable.count ? .on : .mixed
    }

    func toggle(group: Group) {
        let selectable = group.items.filter(isSelectable)
        if checkState(for: group) == .on {
            selectable.forEach { selection.remove($0.id) }
        } else {
            selectable.forEach { selection.insert($0.id) }
        }
    }

    // MARK: Remove

    func removeSelected(app: AppModel) async {
        let chosen = selectedItems.filter(isSelectable)
        guard !chosen.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let settings = app.settings
        let remover = env.userFilesRemover(exclusions: settings.exclusions)
        // User files always go to the Trash, whatever the "delete caches permanently" setting says.
        let report = await remover.remove(RemoveRequest(items: chosen, modeOverride: .trash, dryRun: settings.dryRun,
                                                         unchangedSince: result?.startedAt))
        lastReport = report

        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let removed = Set(report.succeeded)
        selection.subtract(removed)
        items.removeAll { removed.contains($0.id) }
        let trashed = report.trashed
        app.showToast(
            "Moved \(count) to Trash, \(size)\(report.problemsNote)",
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        let remover = env.userFilesRemover(exclusions: app.settings.exclusions)
        let failed = remover.restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        startScan(settings: app.settings)
    }
}
