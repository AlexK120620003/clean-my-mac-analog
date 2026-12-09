import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// System Junk (WP1). Real scan with the JSON rules plus `JunkScanner` special cases, review,
/// then removal through SafeRemover (dry run by default). Items already in the Trash are
/// deleted, everything else follows the user's Trash preference (`JunkRemovalPlan`).
@MainActor
@Observable
final class JunkModel {
    enum Phase: Equatable {
        case idle
        case scanning(ScanProgress?)
        case results
        case failed(String)
    }

    /// Category column row. Grouping lives in CleanCoreKit (`JunkCatalog`) so it is unit tested.
    typealias Category = JunkGroup

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var result: ScanResult?
    private(set) var categories: [Category] = []
    var selection: Set<ScanItem.ID> = []
    var activeCategoryID: String?
    var isRemoving = false
    var lastReport: RemoveReport?
    /// The confirmation dialog is open.
    var isConfirming = false
    /// Set when "Run safe actions" is pressed while a scan is still running:
    /// the confirmation opens as soon as results arrive.
    var pendingConfirm = false
    /// Readable names for iOS backups, keyed by item id. Filled after each scan.
    private(set) var backupNames: [ScanItem.ID: IOSBackupInfo] = [:]
    /// Xcode names of simulator folders (which are named by UDID on disk).
    private(set) var simulatorNames: [ScanItem.ID: SimulatorDeviceInfo] = [:]
    /// Rules of the last scan: bundled ones plus the Trash on drives mounted at that moment.
    private(set) var rules: [CleanupRule]
    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
        rules = env.rules
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        rules = env.rules
        phase = .idle
        result = nil
        categories = []
        selection = []
        lastReport = nil
        backupNames = [:]
        simulatorNames = [:]
    }

    var activeCategory: Category? {
        categories.first { $0.id == activeCategoryID } ?? categories.first
    }

    var selectedItems: [ScanItem] {
        categories.flatMap(\.items).filter { selection.contains($0.id) }
    }

    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.sizeBytes } }

    var safeBytes: Int64 {
        categories.flatMap(\.items).filter { $0.risk == .safe }.reduce(0) { $0 + $1.sizeBytes }
    }

    // MARK: Scan

    func startScan(settings: AppSettings) {
        scanTask?.cancel()
        phase = .scanning(nil)
        lastReport = nil
        rules = env.junkRules()
        let scanner = JunkScanner(rules: rules, fileSystem: env.fileSystem)
        let options = ScanOptions(exclusions: settings.exclusions, runningBundleIDs: RunningApps.bundleIdentifiers())
        scanTask = Task { [weak self] in
            do {
                for try await event in scanner.scan(options: options) {
                    guard let self else { return }
                    switch event {
                    case let .progress(progress):
                        self.phase = .scanning(progress)
                    case let .finished(result):
                        self.apply(result)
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

    private func apply(_ result: ScanResult) {
        self.result = result
        categories = JunkCatalog.group(result.items, rules: rules)
        let details = env.junkDetails
        backupNames = Dictionary(uniqueKeysWithValues: result.items
            .filter { $0.categoryID == "ios-backups" }
            .compactMap { item in details.backupInfo(at: item.url).map { (item.id, $0) } })
        simulatorNames = Dictionary(uniqueKeysWithValues: result.items
            .filter { $0.categoryID == SimulatorDeviceInfo.ruleID }
            .compactMap { item in details.simulatorInfo(at: item.url).map { (item.id, $0) } })
        selection = Set(result.items.filter(\.selectedByDefault).map(\.id))
        if activeCategoryID == nil || !categories.contains(where: { $0.id == activeCategoryID }) {
            activeCategoryID = categories.first?.id
        }
        phase = .results
        if pendingConfirm {
            pendingConfirm = false
            selectSafeOnly()
            isConfirming = !selection.isEmpty
        }
    }

    /// "Run safe actions": select Safe items and ask for confirmation (now, or after the scan).
    func requestSafeCleanup() {
        if phase == .results {
            selectSafeOnly()
            isConfirming = !selection.isEmpty
        } else {
            pendingConfirm = true
        }
    }

    // MARK: Selection

    func checkState(for category: Category) -> CheckState {
        let n = category.items.filter { selection.contains($0.id) }.count
        return n == 0 ? .off : n == category.items.count ? .on : .mixed
    }

    func toggle(category: Category) {
        if checkState(for: category) == .on {
            category.items.forEach { selection.remove($0.id) }
        } else {
            category.items.forEach { selection.insert($0.id) }
        }
    }

    func toggle(item: ScanItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func selectSafeOnly() {
        selection = Set(categories.flatMap(\.items).filter { $0.risk == .safe }.map(\.id))
    }

    func displayName(for item: ScanItem) -> String {
        JunkCatalog.displayName(for: item, rule: rules.first { $0.id == item.categoryID }, backup: backupNames[item.id],
                                simulator: simulatorNames[item.id])
    }

    /// "Trash and iOS Backups were skipped." for the Full Disk Access callout.
    var skippedLocationsSentence: String? {
        guard let result else { return nil }
        let titles = JunkCatalog.inaccessibleTitles(result.inaccessible, rules: rules, home: env.fileSystem.homeDirectory.path)
        return JunkCatalog.skippedSentence(titles)
    }

    /// True when the current selection includes something that is deleted rather than trashed.
    func selectionDeletesPermanently(settings: AppSettings) -> Bool {
        JunkRemovalPlan.deletesPermanently(selectedItems, preferTrash: !settings.safeItemsDeletePermanently)
    }

    // MARK: Remove

    func removeSelected(app: AppModel) async {
        let items = selectedItems
        guard !items.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let settings = app.settings
        let remover = env.remover(module: .junk, exclusions: settings.exclusions)
        let report = await JunkRemovalPlan.run(items, preferTrash: !settings.safeItemsDeletePermanently,
                                               dryRun: settings.dryRun, scannedAt: result?.startedAt, remover: remover,
                                               simulators: env.simulatorRemover(exclusions: settings.exclusions))
        lastReport = report

        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        let adminNote = report.skippedNeedsAdmin.isEmpty ? ""
            : ", \(CountFormat.items(report.skippedNeedsAdmin.count)) skipped (need admin rights)"
        if report.dryRun {
            app.showToast("Dry run: \(count) would be removed, \(size)\(adminNote). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        // Drop removed items from the results so the screen and the sidebar reflect reality.
        let removed = Set(report.succeeded)
        selection.subtract(removed)
        categories = categories.compactMap { cat in
            var c = cat
            c.items.removeAll { removed.contains($0.id) }
            return c.items.isEmpty ? nil : c
        }
        if let old = result {
            result = ScanResult(moduleID: old.moduleID, startedAt: old.startedAt, finishedAt: old.finishedAt,
                                items: old.items.filter { !removed.contains($0.id) }, inaccessible: old.inaccessible)
        }
        let trashed = report.trashed
        let verb: String
        switch (report.mode, trashed.isEmpty) {
        case (.delete, _): verb = "Deleted \(count)"
        case (.trash, false) where trashed.count == report.succeeded.count: verb = "Moved \(count) to Trash"
        default: verb = "Removed \(count)"
        }
        app.showToast(
            "\(verb), \(size)\(report.problemsNote)\(adminNote)",
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        let remover = env.remover(module: .junk, exclusions: app.settings.exclusions)
        let failed = remover.restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        startScan(settings: app.settings)
    }
}
