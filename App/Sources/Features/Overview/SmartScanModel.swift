import CleanCoreKit
import CleanUI
import Foundation
import Observation

/// Smart Scan (WP-I1): one button that runs the WP1-WP6 scans together.
///
/// It drives the existing feature models instead of keeping its own copy of the results, so a
/// card's "Review" link lands on a screen that is already filled, and cleaning on a module
/// screen updates the Overview too. The only thing it can remove itself is System Junk marked
/// Safe (`SmartScanSafeActions`), through the same JunkModel path, so dry run, the Trash
/// preference, the log and Undo behave exactly as on the System Junk screen.
@MainActor
@Observable
final class SmartScanModel {
    private let junk: JunkModel
    private let largeFiles: LargeFilesModel
    private let uninstaller: UninstallerModel
    private let startup: StartupModel
    private let maintenance: MaintenanceModel
    private let updates: UpdatesModel

    private(set) var isRunning = false
    private(set) var startedAt: Date?
    /// Summary of the last finished run. Persisted, except with demo data.
    private(set) var last: SmartScanSnapshot?
    /// "Run safe actions" confirmation is open.
    var isConfirming = false
    private(set) var isCleaning = false
    /// Report of the last "Run safe actions", shown on the Overview until the next scan.
    private(set) var lastReport: RemoveReport?

    /// Startup and Maintenance have no scan phase of their own to watch.
    private var pendingAreas: Set<SmartScanArea> = []
    private var persists: Bool
    private var runTask: Task<Void, Never>?
    private static let lastKey = "smartScan.last"

    init(junk: JunkModel, largeFiles: LargeFilesModel, uninstaller: UninstallerModel,
         startup: StartupModel, maintenance: MaintenanceModel, updates: UpdatesModel, persists: Bool) {
        self.junk = junk
        self.largeFiles = largeFiles
        self.uninstaller = uninstaller
        self.startup = startup
        self.maintenance = maintenance
        self.updates = updates
        self.persists = persists
        if persists {
            last = UserDefaults.standard.data(forKey: Self.lastKey).flatMap(SmartScanSnapshot.decode)
        }
    }

    /// After switching demo data on or off. The feature models are reset by AppModel.
    func reset(persists: Bool) {
        runTask?.cancel()
        self.persists = persists
        isRunning = false
        startedAt = nil
        pendingAreas = []
        isConfirming = false
        lastReport = nil
        last = persists ? UserDefaults.standard.data(forKey: Self.lastKey).flatMap(SmartScanSnapshot.decode) : nil
    }

    // MARK: Run

    func start(app: AppModel) {
        guard !isRunning else { return }
        runTask?.cancel()
        isRunning = true
        startedAt = Date()
        lastReport = nil
        isConfirming = false
        pendingAreas = [.startupItems, .maintenance]
        app.refreshSystemState()

        let settings = app.settings
        junk.startScan(settings: settings)
        largeFiles.startScan(settings: settings)
        uninstaller.startScan()
        updates.check()

        let startup = self.startup
        let maintenance = self.maintenance
        let volume = app.volume
        Task { [weak self] in
            // First visit reads Background Task Management too, like the Startup Items screen.
            await startup.reload(readBTM: !startup.hasLoaded)
            self?.pendingAreas.remove(.startupItems)
        }
        Task { [weak self] in
            await maintenance.refresh(volume: volume)
            self?.pendingAreas.remove(.maintenance)
        }
        runTask = Task { [weak self] in
            // The feature models run their own tasks; wait until all of them settle.
            while let self, !Task.isCancelled, self.anyAreaBusy {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let self, !Task.isCancelled else { return }
            self.finish(app: app)
        }
    }

    func cancel() {
        runTask?.cancel()
        junk.cancelScan()
        largeFiles.cancelScan()
        uninstaller.cancelScan()
        updates.cancel()
        pendingAreas = []
        isRunning = false
    }

    private var anyAreaBusy: Bool {
        !pendingAreas.isEmpty || SmartScanArea.allCases.contains { status(of: $0).isRunning }
    }

    private func finish(app: AppModel) {
        isRunning = false
        app.refreshSystemState()
        guard let startedAt else { return }
        save(snapshot(startedAt: startedAt, finishedAt: Date()))
    }

    private func save(_ snapshot: SmartScanSnapshot) {
        last = snapshot
        guard persists, let data = snapshot.encoded() else { return }
        UserDefaults.standard.set(data, forKey: Self.lastKey)
    }

    // MARK: Area state

    func status(of area: SmartScanArea) -> SmartScanAreaStatus {
        switch area {
        case .junk:
            switch junk.phase {
            case let .scanning(p): return .running(note: p.map { ByteFormat.string($0.bytesFound) })
            case .results: return .done
            case let .failed(message): return .failed(message)
            case .idle: return .pending
            }
        case .largeFiles:
            switch largeFiles.phase {
            case let .scanning(p): return .running(note: p.map { "\(CountFormat.items($0.itemsFound))" })
            case .results: return .done
            case let .failed(message): return .failed(message)
            case .idle: return .pending
            }
        case .applications:
            switch uninstaller.phase {
            case .listing: return .running(note: "listing")
            case let .sizing(done, total): return .running(note: "\(done) of \(total) apps")
            case .results: return .done
            case let .failed(message): return .failed(message)
            case .idle: return .pending
            }
        case .startupItems:
            if startup.isLoading || pendingAreas.contains(.startupItems) { return .running(note: nil) }
            return startup.hasLoaded ? .done : .pending
        case .maintenance:
            if pendingAreas.contains(.maintenance) { return .running(note: nil) }
            switch maintenance.snapshotsState {
            case .loading: return .running(note: nil)
            // Recommendations still come out when the snapshot list fails (tmutil can be refused).
            case .loaded, .failed: return .done
            case .idle: return .pending
            }
        case .updates:
            switch updates.phase {
            case .listing: return .running(note: nil)
            case let .checking(done, total): return .running(note: "\(done) of \(total)")
            case .results: return .done
            case .idle: return .pending
            }
        }
    }

    /// Combined progress for the scanning panel: areas done, the path being walked, counters.
    var progress: ScanProgress {
        let done = SmartScanArea.allCases.filter { status(of: $0).isFinished }.count
        var path = "Preparing…"
        var items = 0
        var bytes: Int64 = 0
        if case let .scanning(p) = junk.phase, let p {
            path = p.currentPath
            items += p.itemsFound
            bytes += p.bytesFound
        } else if let result = junk.result {
            items += result.items.count
            bytes += result.totalBytes
        }
        if case let .scanning(p) = largeFiles.phase, let p {
            if !junk.phase.isScanning { path = p.currentPath }
            items += p.itemsFound
            bytes += p.bytesFound
        } else if largeFiles.result != nil {
            items += largeFiles.items.count
            bytes += largeFiles.totalBytes
        }
        if !junk.phase.isScanning, !largeFiles.phase.isScanning, case let .sizing(n, total) = uninstaller.phase {
            path = "Sizing apps and their data, \(n) of \(total)"
        }
        return ScanProgress(moduleID: .overview, currentPath: path, itemsFound: items, bytesFound: bytes,
                            fraction: Double(done) / Double(SmartScanArea.allCases.count))
    }

    // MARK: Findings (live, from the feature models)

    var junkFinding: JunkFinding? { junk.result.map { JunkFinding(items: $0.items) } }

    var largeFilesFinding: LargeFilesFinding? {
        largeFiles.result == nil ? nil : LargeFilesFinding(items: largeFiles.items)
    }

    var applicationsFinding: ApplicationsFinding? {
        guard uninstaller.scannedAt != nil else { return nil }
        let model = uninstaller
        return ApplicationsFinding(apps: model.apps, bytes: { model.totalBytes($0) })
    }

    var startupFinding: StartupFinding? {
        startup.hasLoaded ? StartupFinding(items: startup.items, newIDs: startup.newIDs) : nil
    }

    var maintenanceFinding: MaintenanceFinding? {
        switch maintenance.snapshotsState {
        case .loaded, .failed: MaintenanceFinding(recommended: maintenance.recommended, snapshotCount: maintenance.snapshots.count)
        case .idle, .loading: nil
        }
    }

    var updatesFinding: UpdatesFinding? {
        guard updates.checkedAt != nil, !updates.phase.isChecking else { return nil }
        return UpdatesFinding(updates: updates.updates, problemCount: updates.problems.count)
    }

    func cardText(for area: SmartScanArea) -> SmartScanCardText? {
        switch area {
        case .junk: junkFinding?.card
        case .largeFiles: largeFilesFinding?.card
        case .applications: applicationsFinding?.card
        case .startupItems: startupFinding?.card
        case .maintenance: maintenanceFinding?.card
        case .updates: updatesFinding?.card
        }
    }

    /// True once a scan in this session filled at least one of the scanned areas.
    /// Maintenance is left out: it refreshes on its own at launch.
    var hasFindings: Bool {
        junk.result != nil || largeFiles.result != nil || uninstaller.scannedAt != nil || startup.hasLoaded
            || updates.checkedAt != nil
    }

    /// Apps size (bundles only) for the disk bar, once the Uninstaller has sized them.
    var appBundleBytes: Int64? {
        guard uninstaller.scannedAt != nil else { return nil }
        return uninstaller.reports.values.reduce(0) { $0 + $1.appBytes }
    }

    // MARK: Safe actions

    var safeItems: [ScanItem] {
        junk.result.map { SmartScanSafeActions.items(fromJunk: $0.items) } ?? []
    }

    var safeBytes: Int64 { safeItems.reduce(0) { $0 + $1.sizeBytes } }

    /// Opens the confirmation, or runs straight away when "Don't ask again for Safe items" is on.
    func requestSafeActions(app: AppModel) {
        guard !safeItems.isEmpty, !isRunning, !isCleaning else { return }
        if app.settings.dontAskForSafe {
            Task { await runSafeActions(app: app) }
        } else {
            isConfirming = true
        }
    }

    func runSafeActions(app: AppModel) async {
        isConfirming = false
        let items = safeItems
        guard !items.isEmpty, !isCleaning else { return }
        isCleaning = true
        defer { isCleaning = false }
        // Same path as the System Junk screen: Trash preference, dry run, log, toast with Undo.
        junk.selection = Set(items.map(\.id))
        await junk.removeSelected(app: app)
        lastReport = junk.lastReport
        app.refreshSystemState()
        if let last, let junkFinding {
            var updated = last
            updated.junk = junkFinding
            save(updated)
        }
    }

    /// Per-category rows for the confirmation dialog, same shape as on the System Junk screen.
    func confirmRows(settings: AppSettings) -> [ConfirmRow] {
        let ids = Set(safeItems.map(\.id))
        let preferTrash = !settings.safeItemsDeletePermanently
        return junk.categories.compactMap { category in
            let chosen = category.items.filter { ids.contains($0.id) }
            guard !chosen.isEmpty else { return nil }
            let deletes = chosen.contains { JunkRemovalPlan.effectiveMode(of: $0, preferTrash: preferTrash) == .delete }
            return ConfirmRow(id: category.id, symbol: category.symbol,
                              title: deletes ? "\(category.title) · deleted permanently" : category.title,
                              count: chosen.count, bytes: chosen.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    func deletesPermanently(settings: AppSettings) -> Bool {
        JunkRemovalPlan.deletesPermanently(safeItems, preferTrash: !settings.safeItemsDeletePermanently)
    }

    private func snapshot(startedAt: Date, finishedAt: Date) -> SmartScanSnapshot {
        SmartScanSnapshot(startedAt: startedAt, finishedAt: finishedAt, junk: junkFinding, largeFiles: largeFilesFinding,
                          applications: applicationsFinding, startup: startupFinding, maintenance: maintenanceFinding,
                          updates: updatesFinding)
    }
}

private extension JunkModel.Phase {
    var isScanning: Bool {
        if case .scanning = self { return true }
        return false
    }
}

private extension LargeFilesModel.Phase {
    var isScanning: Bool {
        if case .scanning = self { return true }
        return false
    }
}
