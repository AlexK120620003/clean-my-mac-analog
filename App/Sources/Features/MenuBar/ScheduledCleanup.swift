import CleanCoreKit
import CleanMacKit
import Foundation

/// Headless run started by the launchd agent: `CleanAnalog --scheduled-cleanup` (WP11).
///
/// Exits right away unless the schedule is on and a run is due. A run scans System Junk and
/// removes only what Smart Scan's "Run safe actions" would (`SmartScanSafeActions`), through
/// the same `JunkRemovalPlan` and `SafeRemover` path. Dry run, the Trash preference and
/// Exclusions come from the app's settings, so with dry run on (the default) nothing changes.
enum ScheduledCleanup {
    @MainActor
    static func run() async -> Int32 {
        let defaults = UserDefaults.standard
        let keys = ScheduleModel.Keys.self
        guard defaults.bool(forKey: keys.enabled) else { return 0 }
        let schedule = defaults.data(forKey: keys.schedule).flatMap(CleanupSchedule.decode) ?? .standard
        let enabledAt = defaults.object(forKey: keys.enabledAt) as? Date ?? Date()
        let lastRun = defaults.object(forKey: keys.lastRun) as? Date
        let now = Date()
        // `--force` runs regardless of the schedule, for testing from Terminal.
        let forced = CommandLine.arguments.contains("--force")
        guard forced || schedule.isDue(lastRun: lastRun, enabledAt: enabledAt, now: now) else { return 0 }
        // Never run against the fake home folder, and never twice at once.
        guard !defaults.bool(forKey: "demoData") else { return 0 }
        defaults.set(now, forKey: keys.lastRun)

        let dryRun = defaults.object(forKey: "dryRun") as? Bool ?? true
        let preferTrash = !defaults.bool(forKey: "safeDelete")
        let exclusions = defaults.stringArray(forKey: "exclusions") ?? []

        let env = AppEnvironment.live()
        let scanner = JunkScanner(rules: env.junkRules(), fileSystem: env.fileSystem)
        let options = ScanOptions(exclusions: exclusions, runningBundleIDs: RunningApps.bundleIdentifiers())
        var items: [ScanItem] = []
        do {
            for try await event in scanner.scan(options: options) {
                if case let .finished(result) = event { items = result.items }
            }
        } catch {
            defaults.set("scan failed", forKey: keys.lastResult)
            return 1
        }

        let safe = SmartScanSafeActions.items(fromJunk: items)
        var freed: Int64 = 0
        var succeeded = 0
        var failed = 0
        if !safe.isEmpty {
            let remover = env.remover(module: .junk, exclusions: exclusions)
            let report = await JunkRemovalPlan.run(safe, preferTrash: preferTrash, dryRun: dryRun, remover: remover)
            freed = report.freedBytesEstimated
            succeeded = report.succeeded.count
            failed = report.failed.count
        }
        let summary = ScheduledCleanupSummary.text(freedBytes: freed, itemCount: succeeded, dryRun: dryRun, failed: failed)
        let short = succeeded == 0 ? "nothing to clean"
            : (dryRun ? "dry run, " : "") + ByteFormat.about(freed)
        defaults.set(short, forKey: keys.lastResult)
        await SystemNotifications.post(id: "scheduled-cleanup", title: summary.title, body: summary.body,
                                       screen: SidebarItem.history.rawValue)
        return 0
    }
}
