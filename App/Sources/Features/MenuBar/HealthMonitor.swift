import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// WP11: background watcher behind the menu bar health score, the Alerts list and the system
/// notifications. Runs for the whole life of the app on its own slow sampler (every 10 s), so
/// it does not depend on the Monitor screen or the popover being open.
@MainActor
@Observable
final class HealthMonitor {
    static let sampleInterval: Duration = .seconds(10)
    static let diskInterval: TimeInterval = 120

    private(set) var score = HealthScore.compute(HealthInputs())
    private(set) var alerts: [HealthAlert] = []
    private(set) var trashBytes: Int64?

    /// Notification preferences (Settings > Notifications).
    var notificationsOn: Bool {
        didSet {
            defaults.set(notificationsOn, forKey: Keys.enabled)
            if notificationsOn { Task { await SystemNotifications.requestAuthorization() } }
        }
    }
    private(set) var enabledKinds: Set<HealthAlertKind>

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var gate: AlertGate
    @ObservationIgnored private var pressure = SustainTracker()
    @ObservationIgnored private var cpu = SustainTracker()
    @ObservationIgnored private var cpuWindow = MetricHistory(capacity: 30)   // 5 min of 10 s samples
    @ObservationIgnored private var lastSnapshot: SystemSnapshot?
    @ObservationIgnored private var volume: VolumeUsage?
    @ObservationIgnored private var volumeReadAt: Date?

    private enum Keys {
        static let enabled = "alerts.enabled"
        static let kinds = "alerts.kinds"
        static let lastNotified = "alerts.lastNotified"
    }

    init() {
        defaults.register(defaults: [Keys.enabled: true])
        notificationsOn = defaults.bool(forKey: Keys.enabled)
        let stored = defaults.stringArray(forKey: Keys.kinds)
        enabledKinds = stored.map { Set($0.compactMap(HealthAlertKind.init(rawValue:))) } ?? Set(HealthAlertKind.allCases)
        gate = AlertGate(storable: defaults.dictionary(forKey: Keys.lastNotified) as? [String: Date] ?? [:])
    }

    func isEnabled(_ kind: HealthAlertKind) -> Bool { enabledKinds.contains(kind) }

    func setEnabled(_ kind: HealthAlertKind, _ on: Bool) {
        if on { enabledKinds.insert(kind) } else { enabledKinds.remove(kind) }
        defaults.set(enabledKinds.map(\.rawValue).sorted(), forKey: Keys.kinds)
    }

    // MARK: Sampling

    func start(app: AppModel) {
        self.app = app
        guard task == nil else { return }
        let stream = app.env.systemStats.snapshots(interval: Self.sampleInterval)
        task = Task { [weak self] in
            for await snapshot in stream {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
        if notificationsOn { Task { await SystemNotifications.requestAuthorization() } }
    }

    /// Re-evaluates now, for example right after a Smart Scan finished or the popover opened.
    func refresh() {
        volumeReadAt = nil
        evaluate(now: Date())
    }

    func refreshTrash() {
        Task.detached(priority: .utility) {
            let bytes = TrashSize.bytes()
            await MainActor.run { [weak self] in self?.trashBytes = bytes }
        }
    }

    private func apply(_ s: SystemSnapshot) {
        lastSnapshot = s
        cpuWindow.append(s.cpuTotal)
        pressure.update(s.memoryPressure != .normal, at: s.date)
        cpu.update(s.cpuTotal >= HealthThresholds.standard.highCPU, at: s.date)
        evaluate(now: s.date)
    }

    private func evaluate(now: Date) {
        guard let app else { return }
        if volumeReadAt.map({ now.timeIntervalSince($0) > Self.diskInterval }) ?? true {
            volume = app.env.volumes.startupVolume()
            volumeReadAt = now
        }
        let thresholds = HealthThresholds.standard
        let window = cpuWindow.values
        let cpuAverage = window.isEmpty ? nil : window.reduce(0, +) / Double(window.count)
        let inputs = HealthInputs(
            diskFreeBytes: volume?.availableBytes, diskTotalBytes: volume?.totalBytes,
            memoryPressure: lastSnapshot?.memoryPressure, pressureSustained: pressure.duration(at: now),
            cpuAverage: cpuAverage, cpuSustained: cpu.duration(at: now),
            scan: app.smartScan.last, now: now)
        score = HealthScore.compute(inputs, thresholds: thresholds)
        let active = HealthAlertRules.active(inputs, thresholds: thresholds)
        if active != alerts { alerts = active }

        // Demo data has a fake disk and scan; never notify about it.
        guard notificationsOn, !app.env.isDemo else { return }
        let fresh = gate.toNotify(active, enabled: enabledKinds, now: now)
        guard !fresh.isEmpty else { return }
        defaults.set(gate.storable, forKey: Keys.lastNotified)
        for alert in fresh {
            Task { await SystemNotifications.post(id: "alert." + alert.kind.rawValue, title: alert.title,
                                                  body: alert.detail, screen: alert.kind.screen.rawValue) }
        }
    }
}

extension HealthAlertKind {
    /// Where clicking the alert (in the popover or the notification) leads.
    var screen: SidebarItem {
        switch self {
        case .lowDisk: .spaceMap
        case .memoryPressure, .highCPU: .monitor
        case .newStartupItems: .startupItems
        case .junkBuildup: .junk
        }
    }

    var symbol: String {
        switch self {
        case .lowDisk: Symbol.disk
        case .memoryPressure: Symbol.memory
        case .highCPU: Symbol.cpu
        case .newStartupItems: Symbol.startupItems
        case .junkBuildup: Symbol.junk
        }
    }
}
