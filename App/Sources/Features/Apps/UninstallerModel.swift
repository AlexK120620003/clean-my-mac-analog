import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// WP3 services, registered in `AppEnvironment.apps`.
struct AppsServices: Sendable {
    let reader: AppMetadataReader
    let homebrew: HomebrewService
    let processes: AppProcessControlling

    static func live() -> AppsServices {
        AppsServices(reader: MacAppMetadataReader(), homebrew: MacHomebrewService(), processes: MacAppProcessControl())
    }

    /// Adds the demo apps to the fake home folder and returns stand-ins that only touch it.
    static func demo(_ fake: InMemoryFileSystem) -> AppsServices {
        AppDemo.install(into: fake)
        return AppsServices(reader: AppDemo.reader(home: fake.homeDirectory.path),
                            homebrew: DemoHomebrew(fileSystem: fake),
                            processes: DemoProcessControl())
    }
}

extension AppEnvironment {
    func appScanner() -> AppScanner {
        AppScanner(fileSystem: fileSystem, reader: apps.reader, homebrew: apps.homebrew)
    }

    /// SafeRemover limited to app bundles and the leftover roots.
    func appRemover(exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: fileSystem, operations: operations,
                    policy: appScanner().removalPolicy(exclusions: exclusions), log: log)
    }
}

/// Uninstaller (brief 5.8): inventory, leftovers, uninstall, reset, Homebrew path.
@MainActor
@Observable
final class UninstallerModel {
    enum Phase: Equatable {
        case idle
        case listing
        case sizing(done: Int, total: Int)
        case results
        case failed(String)

        var isScanning: Bool {
            switch self {
            case .listing, .sizing: true
            default: false
            }
        }
    }

    enum Filter: String, CaseIterable {
        case all = "All apps"
        case unused = "Unused 6+ months"
        case large = "Large (1 GB+)"
        case homebrew = "Homebrew"
        case appStore = "App Store"
        case direct = "Direct"
        case apple = "Apple"
    }

    enum Sort: String, CaseIterable {
        case size = "Size"
        case name = "Name"
        case lastUsed = "Last used"
    }

    enum Action: Equatable {
        case uninstall
        case reset
        case homebrew
    }

    struct PendingAction: Equatable {
        let action: Action
        let appID: String
    }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var apps: [InstalledApp] = []
    private(set) var reports: [String: AppReport] = [:]
    private(set) var inaccessible: [URL] = []
    private(set) var scannedAt: Date?
    /// Bundle IDs known to be running (refreshed when an app is selected).
    private(set) var running: Set<String> = []
    var selectedAppID: String?
    /// Selected leftovers per app.
    var selection: [String: Set<ScanItem.ID>] = [:]
    var filter: Filter = .all
    var sort: Sort = .size
    var search = ""
    /// Confirmation dialog.
    var pending: PendingAction?
    /// Status line while quitting the app or running brew.
    private(set) var busy: String?
    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        apps = []
        reports = [:]
        selection = [:]
        inaccessible = []
        selectedAppID = nil
        pending = nil
    }

    // MARK: Derived

    var visibleApps: [InstalledApp] {
        let sixMonthsAgo = Date().addingTimeInterval(-182 * 86_400)
        let filtered = apps.filter { a in
            guard search.isEmpty || a.name.localizedCaseInsensitiveContains(search) || a.bundleID.localizedCaseInsensitiveContains(search) else {
                return false
            }
            switch filter {
            case .all: return true
            case .unused: return !a.isProtected && (a.lastUsed.map { $0 < sixMonthsAgo } ?? false)
            case .large: return totalBytes(a) >= 1_000_000_000
            case .homebrew: return a.source == .homebrew
            case .appStore: return a.source == .appStore
            case .direct: return a.source == .direct
            case .apple: return a.source == .apple
            }
        }
        return filtered.sorted { lhs, rhs in
            switch sort {
            case .size:
                let l = totalBytes(lhs), r = totalBytes(rhs)
                return l != r ? l > r : lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .name:
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            case .lastUsed:
                return (lhs.lastUsed ?? .distantPast) > (rhs.lastUsed ?? .distantPast)
            }
        }
    }

    var selectedApp: InstalledApp? { apps.first { $0.id == selectedAppID } }
    var selectedReport: AppReport? { selectedAppID.flatMap { reports[$0] } }

    func totalBytes(_ app: InstalledApp) -> Int64 { reports[app.id]?.totalBytes ?? 0 }

    func isRunning(_ app: InstalledApp) -> Bool { running.contains(app.bundleID) }

    func selectedLeftovers(_ report: AppReport) -> [Leftover] {
        let chosen = selection[report.id] ?? []
        return report.leftovers.filter { chosen.contains($0.id) }
    }

    func items(for action: Action, report: AppReport) -> [ScanItem] {
        switch action {
        case .uninstall: AppRemovalPlan.items(for: report, selected: selection[report.id] ?? [], kind: .uninstall)
        case .reset: AppRemovalPlan.items(for: report, selected: selection[report.id] ?? [], kind: .reset)
        case .homebrew: [report.bundleItem]
        }
    }

    struct LeftoverGroup: Identifiable {
        let location: LeftoverLocation
        let leftovers: [Leftover]
        var id: LeftoverLocation { location }
    }

    /// Leftovers grouped by location, in the order of `LeftoverLocation`.
    func groups(_ report: AppReport) -> [LeftoverGroup] {
        Dictionary(grouping: report.leftovers, by: \.location)
            .sorted { $0.key.order < $1.key.order }
            .map { LeftoverGroup(location: $0.key, leftovers: $0.value) }
    }

    // MARK: Scan

    func startScan() {
        scanTask?.cancel()
        phase = .listing
        let scanner = env.appScanner()
        let previousSelection = selection
        let previouslyKnown = reports.mapValues { Set($0.leftovers.map(\.id)) }
        scanTask = Task { [weak self] in
            var fresh: [String: AppReport] = [:]
            do {
                for try await event in scanner.scan() {
                    guard let self else { return }
                    switch event {
                    case let .listed(apps):
                        self.apps = apps
                        self.phase = .sizing(done: 0, total: apps.count)
                        if self.selectedAppID == nil || !apps.contains(where: { $0.id == self.selectedAppID }) {
                            self.selectedAppID = nil
                        }
                    case let .report(report):
                        fresh[report.id] = report
                        // Keep the user's choices across a rescan; defaults for anything new.
                        let ids = Set(report.leftovers.map(\.id))
                        let defaults = Set(report.leftovers.filter(\.item.selectedByDefault).map(\.id))
                        if let kept = previousSelection[report.id] {
                            let known = previouslyKnown[report.id] ?? []
                            self.selection[report.id] = kept.intersection(ids).union(defaults.subtracting(known))
                        } else {
                            self.selection[report.id] = defaults
                        }
                        self.reports[report.id] = report
                        self.phase = .sizing(done: fresh.count, total: self.apps.count)
                    case let .finished(inaccessible):
                        self.reports = fresh
                        self.inaccessible = inaccessible
                        self.scannedAt = Date()
                        self.phase = .results
                        if self.selectedAppID == nil { self.selectedAppID = self.visibleApps.first { !$0.isProtected }?.id }
                        self.refreshRunning()
                    }
                }
            } catch is CancellationError {
                self?.phase = .results
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        phase = apps.isEmpty ? .idle : .results
    }

    func select(_ app: InstalledApp) {
        selectedAppID = app.id
        refreshRunning()
    }

    func refreshRunning() {
        guard let app = selectedApp else { return }
        let processes = env.apps.processes
        let bundleID = app.bundleID
        Task { [weak self] in
            let isRunning = await processes.isRunning(bundleID: bundleID)
            guard let self else { return }
            if isRunning { self.running.insert(bundleID) } else { self.running.remove(bundleID) }
        }
    }

    // MARK: Selection

    func isSelected(_ leftover: Leftover, in report: AppReport) -> Bool {
        selection[report.id]?.contains(leftover.id) ?? false
    }

    func toggle(_ leftover: Leftover, in report: AppReport) {
        var set = selection[report.id] ?? []
        if set.contains(leftover.id) { set.remove(leftover.id) } else { set.insert(leftover.id) }
        selection[report.id] = set
    }

    func checkState(_ leftovers: [Leftover], in report: AppReport) -> CheckState {
        let set = selection[report.id] ?? []
        let n = leftovers.filter { set.contains($0.id) }.count
        return n == 0 ? .off : n == leftovers.count ? .on : .mixed
    }

    func toggleGroup(_ leftovers: [Leftover], in report: AppReport) {
        var set = selection[report.id] ?? []
        if checkState(leftovers, in: report) == .on {
            leftovers.forEach { set.remove($0.id) }
        } else {
            leftovers.forEach { set.insert($0.id) }
        }
        selection[report.id] = set
    }

    // MARK: Actions

    func request(_ action: Action) {
        guard let id = selectedAppID else { return }
        refreshRunning()
        pending = PendingAction(action: action, appID: id)
    }

    func perform(_ pending: PendingAction, app: AppModel) async {
        self.pending = nil
        guard let report = reports[pending.appID], !report.app.isProtected else { return }
        defer { busy = nil }
        if pending.action == .homebrew {
            await uninstallWithHomebrew(report, app: app)
            return
        }
        let items = items(for: pending.action, report: report)
        guard !items.isEmpty else { return }
        let settings = app.settings

        if !settings.dryRun {
            guard await quitIfRunning(report.app, app: app) else { return }
            for plist in AppRemovalPlan.launchAgentsToUnload(in: items) {
                await env.apps.processes.unloadLaunchAgent(at: plist)
            }
        }
        busy = settings.dryRun ? nil : "Moving \(report.app.name) to the Trash…"
        let remover = env.appRemover(exclusions: settings.exclusions)
        let result = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: settings.dryRun))

        let count = CountFormat.items(result.succeeded.count)
        let size = ByteFormat.about(result.freedBytesEstimated)
        let skipped = result.skippedNeedsAdmin.isEmpty ? "" :
            ", \(result.skippedNeedsAdmin.count) in /Library skipped (need admin rights)"
        let failed = result.failed.isEmpty ? "" : ", \(result.failed.count) failed"
        if result.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size)\(skipped). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        applyRemoval(Set(result.succeeded), from: report)
        let verb = pending.action == .reset ? "Reset \(report.app.name): moved" : "Moved"
        let trashed = result.trashed
        app.showToast(
            "\(verb) \(count) to Trash, \(size)\(skipped)\(failed)",
            undo: result.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: result.canUndo ? "Reveal in Trash" : nil,
            secondary: result.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    /// The app is asked to quit first (like Cmd-Q). If it refuses, nothing is removed.
    private func quitIfRunning(_ target: InstalledApp, app: AppModel) async -> Bool {
        let processes = env.apps.processes
        guard await processes.isRunning(bundleID: target.bundleID) else { return true }
        busy = "Quitting \(target.name)…"
        if await processes.quit(bundleID: target.bundleID, timeout: .seconds(10)) {
            running.remove(target.bundleID)
            return true
        }
        let bundleID = target.bundleID
        app.showToast("\(target.name) did not quit, so nothing was removed. Save your work there and try again, or force quit it.",
                      secondaryTitle: "Force quit", secondary: { [weak self] in
                          Task {
                              let gone = await processes.forceQuit(bundleID: bundleID)
                              if gone { self?.running.remove(bundleID) }
                          }
                      })
        return false
    }

    private func uninstallWithHomebrew(_ report: AppReport, app: AppModel) async {
        guard let cask = report.app.homebrewCask else { return }
        let command = HomebrewCommand.uninstall(cask: cask.token, zap: true)
        let dryRun = app.settings.dryRun
        if dryRun {
            log(report, dryRun: true, failure: nil)
            app.showToast("Dry run: would run \(command). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        guard await quitIfRunning(report.app, app: app) else { return }
        busy = "Running \(command)…"
        let result = await env.apps.homebrew.uninstall(cask: cask.token, zap: true)
        if result.succeeded {
            log(report, dryRun: false, failure: nil)
            apps.removeAll { $0.id == report.id }
            reports[report.id] = nil
            selectedAppID = visibleApps.first { !$0.isProtected }?.id
            app.showToast("Uninstalled \(report.app.name) with Homebrew, \(ByteFormat.about(report.totalBytes)).",
                          secondaryTitle: "Reveal in Trash", secondary: { Finder.revealTrash() })
        } else {
            let reason = Self.lastLine(result.output)
            log(report, dryRun: false, failure: reason)
            app.showToast("Homebrew could not uninstall \(report.app.name): \(reason)",
                          secondaryTitle: "Copy command", secondary: {
                              NSPasteboard.general.clearContents()
                              NSPasteboard.general.setString(command, forType: .string)
                          })
        }
    }

    /// Homebrew removes files itself, so its runs are logged here instead of by SafeRemover.
    private func log(_ report: AppReport, dryRun: Bool, failure: String?) {
        let item = report.bundleItem
        let record = OperationRecord(
            date: Date(),
            module: .uninstaller,
            mode: .delete,
            dryRun: dryRun,
            succeededCount: failure == nil ? 1 : 0,
            failedCount: failure == nil ? 0 : 1,
            skippedCount: 0,
            bytesEstimated: failure == nil ? report.totalBytes : 0,
            bytesMeasured: nil,
            paths: failure == nil ? [item.url.path] : [],
            failures: failure.map { [RemoveFailure(itemID: item.id, path: item.url.path, message: "brew: \($0)")] } ?? []
        )
        try? env.log.append(record)
    }

    private func applyRemoval(_ removed: Set<ScanItem.ID>, from report: AppReport) {
        if removed.contains(report.bundleItem.id) {
            apps.removeAll { $0.id == report.id }
            reports[report.id] = nil
            selection[report.id] = nil
            selectedAppID = visibleApps.first { !$0.isProtected }?.id
            return
        }
        let kept = report.leftovers.filter { !removed.contains($0.id) }
        reports[report.id] = AppReport(app: report.app, bundleItem: report.bundleItem, leftovers: kept)
        selection[report.id]?.subtract(removed)
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        let failed = env.appRemover(exclusions: app.settings.exclusions).restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        startScan()
    }

    static func lastLine(_ output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = lines.last { $0.hasPrefix("Error") } ?? lines.last ?? "unknown error"
        return String(line.prefix(200))
    }
}
