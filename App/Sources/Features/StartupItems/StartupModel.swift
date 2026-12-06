import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// State of the Startup Items screen (WP4). Talks only to `LaunchItemService`; plist removal
/// goes through `SafeRemover` like every other deletion in the app.
@MainActor
@Observable
final class StartupModel {
    private(set) var env: AppEnvironment
    private(set) var items: [StartupItem] = []
    private(set) var btmStatus: BTMStatus = .notLoaded
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var busyIDs: Set<StartupItem.ID> = []
    var selectedID: StartupItem.ID?

    /// A switch the user flipped, waiting for confirmation before launchctl runs.
    struct PendingToggle: Identifiable {
        let item: StartupItem
        let enabled: Bool
        var id: String { item.id + (enabled ? ":on" : ":off") }
    }
    var pendingToggle: PendingToggle?

    /// Items that appeared since the previous visit ("New" badge). Computed once per model.
    private(set) var newIDs: Set<StartupItem.ID> = []
    private var btmRecords: [BTMRecord] = []
    private static let knownKey = "startup.knownItemIDs"

    init(env: AppEnvironment) {
        self.env = env
    }

    var selected: StartupItem? { items.first { $0.id == selectedID } }

    func items(in section: StartupSection) -> [StartupItem] {
        items.filter { $0.section == section }
    }

    var brokenCount: Int { items.filter(\.isBroken).count }

    // MARK: Loading

    /// First visit: scans launchd. Login items wait for "Show login items" (`unlockLoginItems`):
    /// asking `sfltool` for them without admin rights does not fail quietly on current macOS, it
    /// puts up a system password dialog that explains nothing, and nobody asked for it.
    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await reload()
    }

    func reset(env: AppEnvironment) {
        self.env = env
        items = []
        btmRecords = []
        btmStatus = .notLoaded
        hasLoaded = false
        selectedID = nil
        newIDs = []
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        items = await env.launchItems.scan(btm: btmRecords)
        hasLoaded = true
        updateNewBadges()
        if let selectedID, !items.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    /// "Show all login items": asks for the admin password once, keeps the records for later refreshes.
    func unlockLoginItems() async {
        isLoading = true
        let dump = await env.launchItems.readBackgroundTasks(admin: true)
        isLoading = false
        apply(dump)
        await reload()
    }

    private func apply(_ dump: BTMDumpResult) {
        // Keep earlier admin records if a later attempt fails or is cancelled.
        if dump.status.isLoaded || btmRecords.isEmpty {
            btmStatus = dump.status
            btmRecords = dump.records
        }
    }

    private func updateNewBadges() {
        let defaults = UserDefaults.standard
        let current = Set(items.map(\.id))
        guard !env.isDemo else {
            newIDs = Set(items.filter { $0.label == "com.example.updater" || $0.label.hasPrefix("com.google") || $0.label == "com.figma.agent" }.map(\.id))
            return
        }
        if let known = defaults.stringArray(forKey: Self.knownKey) {
            newIDs.formUnion(current.subtracting(known))
        }
        // First run ever: everything is the baseline, nothing is "new".
        let merged = Set(defaults.stringArray(forKey: Self.knownKey) ?? []).union(current)
        defaults.set(Array(merged).sorted(), forKey: Self.knownKey)
    }

    // MARK: Actions

    /// Entry point for the row switch. Dry run never touches launchctl; otherwise the user confirms first.
    func requestToggle(_ enabled: Bool, item: StartupItem, app: AppModel) {
        guard !busyIDs.contains(item.id) else { return }
        if app.settings.dryRun {
            app.showToast("Dry run: \(item.name) would be turned \(enabled ? "on" : "off"). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        pendingToggle = PendingToggle(item: item, enabled: enabled)
    }

    func confirmPendingToggle(app: AppModel) async {
        guard let pending = pendingToggle else { return }
        pendingToggle = nil
        await setEnabled(pending.enabled, item: pending.item, app: app)
    }

    /// Runs launchctl. Call only after `requestToggle` was confirmed (or from that toggle's Undo).
    func setEnabled(_ enabled: Bool, item: StartupItem, app: AppModel) async {
        guard !busyIDs.contains(item.id), !app.settings.dryRun else { return }
        busyIDs.insert(item.id)
        defer { busyIDs.remove(item.id) }
        // Optimistic: flip the switch now, put it back if launchctl refuses.
        update(item.id) { $0.isEnabled = enabled }
        do {
            try await env.launchItems.setEnabled(enabled, item: item)
            app.showToast("\(item.name) \(enabled ? "turned on" : "turned off")" + (enabled ? "" : ". It will not start until you turn it back on."),
                          undo: { [weak self] in Task { await self?.setEnabled(!enabled, item: item, app: app) } })
        } catch StartupItemError.cancelled {
            update(item.id) { $0.isEnabled = !enabled }
        } catch {
            update(item.id) { $0.isEnabled = !enabled }
            app.showToast("Could not \(enabled ? "turn on" : "turn off") \(item.name): \(error)")
        }
    }

    /// Moves a user agent's plist to the Trash (after unloading it). Dry run is respected.
    func remove(_ item: StartupItem, app: AppModel) async {
        guard item.canRemove, let plist = item.plistURL else { return }
        let settings = app.settings
        if !settings.dryRun {
            try? await env.launchItems.unload(item)
        }
        let scanItem = ScanItem(
            url: plist, sizeBytes: 0, isDirectory: false, moduleID: .startupItems, categoryID: "launch-agent",
            risk: item.isBroken ? .safe : .review,
            reason: item.isBroken ? "Points to a missing program" : "User launch agent removed from Startup Items"
        )
        let report = await remover(settings: settings).remove(RemoveRequest(items: [scanItem], modeOverride: .trash, dryRun: settings.dryRun))
        if report.dryRun {
            app.showToast("Dry run: \(item.name) would go to Trash. Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        if let failure = report.failed.first {
            app.showToast("Could not remove \(item.name): \(failure.message)")
            return
        }
        selectedID = nil
        let trashed = report.trashed
        app.showToast("Moved \(item.name) to Trash",
                      undo: report.canUndo ? { [weak self] in Task { await self?.undo(trashed, app: app) } } : nil,
                      secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
                      secondary: report.canUndo ? { Finder.revealTrash() } : nil)
        await reload()
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) async {
        let failed = remover(settings: app.settings).restore(trashed)
        app.showToast(failed.isEmpty ? "Restored. It loads again at next login." : "Could not put it back from the Trash")
        await reload()
    }

    /// Only `~/Library/LaunchAgents` is removable from this screen.
    private func remover(settings: AppSettings) -> SafeRemover {
        SafeRemover(
            fileSystem: env.fileSystem,
            operations: env.operations,
            policy: SafetyPolicy(home: env.fileSystem.homeDirectory.path, allowedRoots: ["~/Library/LaunchAgents"], userExclusions: settings.exclusions),
            log: env.log
        )
    }

    private func update(_ id: StartupItem.ID, _ change: (inout StartupItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}
