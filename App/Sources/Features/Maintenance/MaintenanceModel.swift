import CleanCoreKit
import Foundation
import Observation

/// Maintenance (WP6): task cards, local Time Machine snapshots and the output panel.
/// Lives in AppModel so the output survives navigation and the sidebar badge is known at launch.
@MainActor
@Observable
final class MaintenanceModel {
    enum SnapshotsState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// One block in the output panel.
    struct LogEntry: Identifiable {
        let id = UUID()
        let title: String
        let run: MaintenanceRun
    }

    private(set) var env: AppEnvironment
    private(set) var snapshots: [LocalSnapshot] = []
    private(set) var snapshotsState: SnapshotsState = .idle
    private(set) var running: MaintenanceTaskID?
    private(set) var deletingSnapshot: LocalSnapshot.ID?
    private(set) var lastRuns: [MaintenanceTaskID: Date] = [:]
    private(set) var recommended: Set<MaintenanceTaskID> = []
    private(set) var log: [LogEntry] = []
    /// Confirmation for tasks that remove data.
    var pendingTask: MaintenanceTask?
    var pendingSnapshot: LocalSnapshot?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        self.env = env
        snapshots = []
        snapshotsState = .idle
        running = nil
        deletingSnapshot = nil
        recommended = []
        log = []
        pendingTask = nil
        pendingSnapshot = nil
    }

    var tasks: [MaintenanceTask] { env.maintenance.tasks }
    var isBusy: Bool { running != nil || deletingSnapshot != nil }
    var sidebarBadge: String? { recommended.isEmpty ? nil : "\(recommended.count)" }

    func commandPreview(_ id: MaintenanceTaskID) -> [String] { env.maintenance.commandPreview(for: id) }

    /// Reloads last runs and the snapshot list, then the recommendations.
    func refresh(volume: VolumeUsage?) async {
        lastRuns = env.maintenance.lastRuns()
        snapshotsState = .loading
        let service = env.maintenance
        do {
            snapshots = try await service.localSnapshots()
            snapshotsState = .loaded
        } catch {
            snapshots = []
            snapshotsState = .failed(error.localizedDescription)
        }
        recommended = MaintenanceAdvisor.recommendations(snapshotCount: snapshots.count, volume: volume)
    }

    func run(_ id: MaintenanceTaskID, dryRun: Bool) async {
        guard !isBusy else { return }
        running = id
        defer { running = nil }
        let result = await env.maintenance.run(id, dryRun: dryRun)
        log.append(LogEntry(title: MaintenanceTask.task(id).title, run: result))
        lastRuns = env.maintenance.lastRuns()
    }

    func delete(_ snapshot: LocalSnapshot, dryRun: Bool) async {
        guard !isBusy else { return }
        deletingSnapshot = snapshot.id
        defer { deletingSnapshot = nil }
        let result = await env.maintenance.deleteSnapshot(snapshot, dryRun: dryRun)
        log.append(LogEntry(title: "Delete snapshot \(snapshot.dateString)", run: result))
    }

    func clearLog() { log = [] }

    /// Tasks whose result changes the snapshot list or disk numbers.
    static func affectsDisk(_ id: MaintenanceTaskID) -> Bool {
        id == .thinSnapshots || id == .freePurgeable
    }
}
