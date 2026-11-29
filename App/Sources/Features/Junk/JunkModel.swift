import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// System Junk: the WP0 reference module. Real scan with the JSON rules, review, then removal
/// through SafeRemover (dry run by default). WP1 extends the rules and special cases.
@MainActor
@Observable
final class JunkModel {
    enum Phase: Equatable {
        case idle
        case scanning(ScanProgress?)
        case results
        case failed(String)
    }

    struct Category: Identifiable {
        let id: String              // display group
        let title: String
        let symbol: String
        let reason: String
        let risk: Risk
        let requiresAdmin: Bool
        var items: [ScanItem]
        var size: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    }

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
    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        result = nil
        categories = []
        selection = []
        lastReport = nil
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
        let scanner = RuleScanner(moduleID: .junk, rules: env.rules, fileSystem: env.fileSystem)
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
        let rulesByID = Dictionary(uniqueKeysWithValues: env.rules.map { ($0.id, $0) })
        var order: [String] = []
        var groups: [String: Category] = [:]
        for rule in env.rules where rule.module == .junk {
            let key = rule.displayGroup
            if groups[key] == nil {
                order.append(key)
                groups[key] = Category(id: key, title: key, symbol: rule.symbol ?? "folder", reason: rule.reason,
                                       risk: rule.risk, requiresAdmin: rule.needsAdmin, items: [])
            }
        }
        for item in result.items {
            guard let rule = rulesByID[item.categoryID] else { continue }
            groups[rule.displayGroup]?.items.append(item)
        }
        categories = order.compactMap { key in
            guard var cat = groups[key], !cat.items.isEmpty else { return nil }
            cat.items.sort { $0.sizeBytes > $1.sizeBytes }
            // Conservative category badge: the highest risk among its items.
            let risk = cat.items.map(\.risk).max() ?? cat.risk
            return Category(id: cat.id, title: cat.title, symbol: cat.symbol, reason: cat.reason, risk: risk,
                            requiresAdmin: cat.requiresAdmin, items: cat.items)
        }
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
        if let rule = env.rules.first(where: { $0.id == item.categoryID }),
           rule.paths.contains(where: { !Glob.hasWildcard($0) }) {
            return rule.title
        }
        return item.url.lastPathComponent
    }

    // MARK: Remove

    func removeSelected(app: AppModel) async {
        let items = selectedItems
        guard !items.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let settings = app.settings
        let remover = env.remover(module: .junk, exclusions: settings.exclusions)
        let request = RemoveRequest(items: items, modeOverride: settings.safeItemsDeletePermanently ? nil : .trash, dryRun: settings.dryRun)
        let report = await remover.remove(request)
        lastReport = report

        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        // Drop removed items from the results so the screen reflects reality.
        let removed = Set(report.succeeded)
        selection.subtract(removed)
        categories = categories.compactMap { cat in
            var c = cat
            c.items.removeAll { removed.contains($0.id) }
            return c.items.isEmpty ? nil : c
        }
        let verb = report.mode == .delete ? "Deleted" : "Moved"
        let tail = report.mode == .delete ? "" : " to Trash"
        let trashed = report.trashed
        app.showToast(
            "\(verb) \(count)\(tail), \(size)" + (report.failed.isEmpty ? "" : ", \(report.failed.count) failed"),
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
