import Foundation

/// When the background agent runs the safe cleanup (WP11). The launchd agent wakes up every hour
/// and asks `isDue`, so the user can change the day and time without re-registering the agent,
/// and a run missed while the Mac was asleep or off happens at the next wake-up.
public struct CleanupSchedule: Codable, Sendable, Equatable {
    public enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily, weekly
        public var title: String { rawValue.capitalized }
    }

    public var frequency: Frequency
    /// Calendar weekday for weekly runs: 1 = Sunday, 2 = Monday ... 7 = Saturday.
    public var weekday: Int
    /// Hour of day, 0...23.
    public var hour: Int

    public init(frequency: Frequency = .weekly, weekday: Int = 2, hour: Int = 10) {
        self.frequency = frequency
        self.weekday = min(7, max(1, weekday))
        self.hour = min(23, max(0, hour))
    }

    public static let standard = CleanupSchedule()

    /// First scheduled time strictly after `date`.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        var components = DateComponents()
        components.hour = hour
        components.minute = 0
        components.second = 0
        if frequency == .weekly { components.weekday = weekday }
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime, direction: .forward)
    }

    /// True when a scheduled time has passed since the last run (or since the schedule was
    /// turned on, so enabling it never triggers an immediate cleanup).
    public func isDue(lastRun: Date?, enabledAt: Date, now: Date, calendar: Calendar = .current) -> Bool {
        let reference = max(lastRun ?? enabledAt, enabledAt)
        guard let next = nextRun(after: reference, calendar: calendar) else { return false }
        return next <= now
    }

    /// "Every Monday at 10:00" for Settings.
    public func description(calendar: Calendar = .current) -> String {
        let time = String(format: "%02d:00", hour)
        switch frequency {
        case .daily: return "Every day at \(time)"
        case .weekly:
            let names = calendar.weekdaySymbols
            let name = names.indices.contains(weekday - 1) ? names[weekday - 1] : "Monday"
            return "Every \(name) at \(time)"
        }
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decode(_ data: Data) -> CleanupSchedule? { try? JSONDecoder().decode(CleanupSchedule.self, from: data) }
}

/// Text of the notification after a scheduled run.
public enum ScheduledCleanupSummary {
    public static func text(freedBytes: Int64, itemCount: Int, dryRun: Bool, failed: Int) -> (title: String, body: String) {
        if itemCount == 0 {
            return ("Scheduled cleanup", "Nothing safe to clean this time.")
        }
        let size = ByteFormat.about(freedBytes)
        let items = CountFormat.items(itemCount)
        let failures = failed > 0 ? " \(failed) could not be removed." : ""
        if dryRun {
            return ("Scheduled cleanup (dry run)", "\(items) would be removed, \(size). Nothing changed. Turn off dry run in Settings to clean for real.")
        }
        return ("Scheduled cleanup", "Removed \(items), \(size).\(failures)")
    }
}
