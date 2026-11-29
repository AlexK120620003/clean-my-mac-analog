import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// Settings > Schedule and "Launch at login" (WP11). The schedule lives in UserDefaults, which the
/// hourly `--scheduled-cleanup` process reads too (same bundle identifier, same defaults domain).
@MainActor
@Observable
final class ScheduleModel {
    enum Keys {
        static let enabled = "schedule.enabled"
        static let enabledAt = "schedule.enabledAt"
        static let schedule = "schedule.value"
        static let lastRun = "schedule.lastRun"
        static let lastResult = "schedule.lastResult"
    }

    private(set) var isEnabled: Bool
    private(set) var schedule: CleanupSchedule
    private(set) var lastRun: Date?
    private(set) var lastResult: String?
    private(set) var agentStatus: BackgroundServiceStatus = .off
    private(set) var loginStatus: BackgroundServiceStatus = .off
    private(set) var error: String?

    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        isEnabled = defaults.bool(forKey: Keys.enabled)
        schedule = defaults.data(forKey: Keys.schedule).flatMap(CleanupSchedule.decode) ?? .standard
        reload()
    }

    /// Re-reads what the background process may have written and the SMAppService states.
    func reload() {
        lastRun = defaults.object(forKey: Keys.lastRun) as? Date
        lastResult = defaults.string(forKey: Keys.lastResult)
        agentStatus = BackgroundServices.cleanupAgent
        loginStatus = BackgroundServices.launchAtLogin
    }

    var launchAtLogin: Bool { loginStatus == .on || loginStatus == .needsApproval }

    func setLaunchAtLogin(_ on: Bool) {
        error = nil
        do { try BackgroundServices.setLaunchAtLogin(on) } catch { self.error = error.localizedDescription }
        reload()
    }

    func setEnabled(_ on: Bool) {
        error = nil
        do {
            try BackgroundServices.setCleanupAgent(on)
        } catch {
            self.error = error.localizedDescription
            // Turning off still clears our flag, so the agent stays idle even if launchd keeps it.
            if on { reload(); return }
        }
        isEnabled = on
        defaults.set(on, forKey: Keys.enabled)
        if on { defaults.set(Date(), forKey: Keys.enabledAt) }
        if on { Task { await SystemNotifications.requestAuthorization() } }
        reload()
    }

    func update(_ change: (inout CleanupSchedule) -> Void) {
        var copy = schedule
        change(&copy)
        schedule = copy
        defaults.set(copy.encoded(), forKey: Keys.schedule)
    }

    var nextRun: Date? {
        guard isEnabled else { return nil }
        let reference = max(lastRun ?? .distantPast, defaults.object(forKey: Keys.enabledAt) as? Date ?? Date())
        return schedule.nextRun(after: reference)
    }

    var statusText: String {
        switch agentStatus {
        case .unavailable: "Not available in this copy of CleanAnalog: its background helper is missing or not signed."
        case .needsApproval: "Allow CleanAnalog in System Settings > General > Login Items."
        case .on, .off:
            if let next = nextRun {
                "Next run " + next.formatted(date: .abbreviated, time: .shortened)
                    + (lastResult.map { ". Last: \($0)" } ?? "")
            } else {
                lastResult.map { "Last: \($0)" } ?? "Safe junk only. Dry run applies."
            }
        }
    }
}
