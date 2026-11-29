import Foundation
import Testing
@testable import CleanCoreKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let gb: Int64 = 1_000_000_000

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private func startup(new: Int, broken: Int = 0, suspicious: Int = 0) -> StartupFinding {
    let json = #"{"total":10,"newCount":\#(new),"brokenCount":\#(broken),"suspiciousCount":\#(suspicious)}"#
    return try! JSONDecoder().decode(StartupFinding.self, from: Data(json.utf8))
}

private func junk(safeBytes: Int64) -> JunkFinding {
    JunkFinding(items: [ScanItem(url: URL(fileURLWithPath: "/u/Library/Caches/a"), sizeBytes: safeBytes, isDirectory: true,
                                 moduleID: .junk, categoryID: "caches", risk: .safe, reason: "test")])
}

@Suite("Health score")
struct HealthScoreTests {
    @Test func healthyMacScoresHundred() {
        let score = HealthScore.compute(HealthInputs(diskFreeBytes: 200 * gb, diskTotalBytes: 500 * gb,
                                                     memoryPressure: .normal, cpuAverage: 0.2, now: now))
        #expect(score.value == 100)
        #expect(score.grade == .good)
        #expect(score.summary == "No problems found")
    }

    @Test func missingReadingsAddNoPenalty() {
        #expect(HealthScore.compute(HealthInputs(now: now)).value == 100)
    }

    @Test func diskLevels() {
        #expect(DiskLevel.of(freeBytes: 100 * gb, totalBytes: 500 * gb) == .ok)
        #expect(DiskLevel.of(freeBytes: 12 * gb, totalBytes: 500 * gb) == .low)       // under 15 GB
        #expect(DiskLevel.of(freeBytes: 40 * gb, totalBytes: 500 * gb) == .low)       // 8 percent
        #expect(DiskLevel.of(freeBytes: 4 * gb, totalBytes: 500 * gb) == .critical)
        #expect(DiskLevel.of(freeBytes: 20 * gb, totalBytes: 500 * gb) == .low)       // 4 percent
        #expect(DiskLevel.of(freeBytes: 8 * gb, totalBytes: 500 * gb) == .critical)   // 1.6 percent
    }

    @Test func penaltiesAddUpAndSortBiggestFirst() {
        let scan = SmartScanSnapshot(startedAt: now.addingTimeInterval(-60), finishedAt: now.addingTimeInterval(-30),
                                     junk: junk(safeBytes: 6 * gb), startup: startup(new: 0, broken: 1))
        let score = HealthScore.compute(HealthInputs(diskFreeBytes: 4 * gb, diskTotalBytes: 500 * gb,
                                                     memoryPressure: .warning, pressureSustained: 300,
                                                     cpuSustained: 600, scan: scan, now: now))
        // 35 disk + 12 memory + 10 cpu + 5 junk + 5 startup
        #expect(score.value == 33)
        #expect(score.grade == .poor)
        #expect(score.factors.first?.id == "disk")
        #expect(score.factors.map(\.id).sorted() == ["cpu", "disk", "junk", "memory", "startup"])
    }

    @Test func shortPressureSpikeDoesNotCount() {
        let score = HealthScore.compute(HealthInputs(memoryPressure: .critical, pressureSustained: 30, now: now))
        #expect(score.value == 100)
    }

    @Test func oldScanIsAFactor() {
        let scan = SmartScanSnapshot(startedAt: now.addingTimeInterval(-20 * 86_400), finishedAt: now.addingTimeInterval(-20 * 86_400))
        let score = HealthScore.compute(HealthInputs(scan: scan, now: now))
        #expect(score.factors.map(\.id) == ["scan"])
    }
}

@Suite("Health alerts")
struct HealthAlertTests {
    @Test func lowDiskAlert() {
        let alerts = HealthAlertRules.active(HealthInputs(diskFreeBytes: 12 * gb, diskTotalBytes: 500 * gb, now: now))
        #expect(alerts.map(\.kind) == [.lowDisk])
        #expect(alerts[0].severity == .warning)
        #expect(alerts[0].detail.contains("2%"))
    }

    @Test func criticalComesFirst() {
        let scan = SmartScanSnapshot(startedAt: now, finishedAt: now.addingTimeInterval(-7_200), startup: startup(new: 1, suspicious: 1))
        let alerts = HealthAlertRules.active(HealthInputs(diskFreeBytes: 3 * gb, diskTotalBytes: 500 * gb, scan: scan, now: now))
        #expect(alerts.map(\.kind) == [.lowDisk, .newStartupItems])
        #expect(alerts[0].severity == .critical)
        #expect(alerts[1].title == "New startup item added")
        #expect(alerts[1].detail == "1 new, 1 unsigned · 2 h ago")
    }

    @Test func sustainedCPUOnly() {
        #expect(HealthAlertRules.active(HealthInputs(cpuAverage: 0.95, cpuSustained: 60, now: now)).isEmpty)
        let alerts = HealthAlertRules.active(HealthInputs(cpuAverage: 0.95, cpuSustained: 600, now: now))
        #expect(alerts.map(\.kind) == [.highCPU])
        #expect(alerts[0].detail == "Above 85% for 10 min at 95%")
    }

    @Test func junkBuildup() {
        let scan = SmartScanSnapshot(startedAt: now, finishedAt: now, junk: junk(safeBytes: 7 * gb))
        let alerts = HealthAlertRules.active(HealthInputs(scan: scan, now: now))
        #expect(alerts.map(\.kind) == [.junkBuildup])
    }
}

@Suite("Alert gate")
struct AlertGateTests {
    let disk = HealthAlert(kind: .lowDisk, severity: .warning, title: "Low", detail: "")
    let diskCritical = HealthAlert(kind: .lowDisk, severity: .critical, title: "Full", detail: "")
    let all = Set(HealthAlertKind.allCases)

    @Test func notifiesOnceWhileActive() {
        var gate = AlertGate()
        #expect(gate.toNotify([disk], enabled: all, now: now).count == 1)
        #expect(gate.toNotify([disk], enabled: all, now: now.addingTimeInterval(60)).isEmpty)
    }

    @Test func respectsCooldownWhenItFlaps() {
        var gate = AlertGate()
        _ = gate.toNotify([disk], enabled: all, now: now)
        _ = gate.toNotify([], enabled: all, now: now.addingTimeInterval(60))
        #expect(gate.toNotify([disk], enabled: all, now: now.addingTimeInterval(120)).isEmpty)
        _ = gate.toNotify([], enabled: all, now: now.addingTimeInterval(180))
        #expect(gate.toNotify([disk], enabled: all, now: now.addingTimeInterval(13 * 3_600)).count == 1)
    }

    @Test func gettingWorseBypassesCooldown() {
        var gate = AlertGate()
        _ = gate.toNotify([disk], enabled: all, now: now)
        #expect(gate.toNotify([diskCritical], enabled: all, now: now.addingTimeInterval(60)).map(\.severity) == [.critical])
    }

    @Test func disabledKindsAreSilent() {
        var gate = AlertGate()
        #expect(gate.toNotify([disk], enabled: [.highCPU], now: now).isEmpty)
    }

    @Test func persistedCooldownSurvivesRestart() {
        var gate = AlertGate()
        _ = gate.toNotify([disk], enabled: all, now: now)
        var restored = AlertGate(storable: gate.storable)
        #expect(restored.toNotify([disk], enabled: all, now: now.addingTimeInterval(3_600)).isEmpty)
    }
}

@Suite("Cleanup schedule")
struct CleanupScheduleTests {
    // 2026-11-30 is a Monday.
    @Test func weeklyNextRun() {
        let schedule = CleanupSchedule(frequency: .weekly, weekday: 2, hour: 10)
        #expect(schedule.nextRun(after: date(2026, 11, 29, 12), calendar: utc) == date(2026, 11, 30, 10))
        #expect(schedule.nextRun(after: date(2026, 11, 30, 10), calendar: utc) == date(2026, 12, 7, 10))
    }

    @Test func dailyNextRun() {
        let schedule = CleanupSchedule(frequency: .daily, hour: 9)
        #expect(schedule.nextRun(after: date(2026, 11, 29, 8), calendar: utc) == date(2026, 11, 29, 9))
        #expect(schedule.nextRun(after: date(2026, 11, 29, 9, 30), calendar: utc) == date(2026, 11, 30, 9))
    }

    @Test func notDueRightAfterEnabling() {
        let schedule = CleanupSchedule(frequency: .weekly, weekday: 2, hour: 10)
        let enabled = date(2026, 11, 29, 12)
        #expect(!schedule.isDue(lastRun: nil, enabledAt: enabled, now: date(2026, 11, 29, 13), calendar: utc))
        #expect(schedule.isDue(lastRun: nil, enabledAt: enabled, now: date(2026, 11, 30, 10, 5), calendar: utc))
    }

    @Test func missedRunCatchesUpOnce() {
        let schedule = CleanupSchedule(frequency: .weekly, weekday: 2, hour: 10)
        let enabled = date(2026, 11, 1, 12)
        // Mac was off on Monday morning: due at the next hourly check.
        #expect(schedule.isDue(lastRun: date(2026, 11, 23, 10, 1), enabledAt: enabled, now: date(2026, 12, 1, 8), calendar: utc))
        // After that run nothing is due until the next Monday.
        #expect(!schedule.isDue(lastRun: date(2026, 12, 1, 8), enabledAt: enabled, now: date(2026, 12, 3, 8), calendar: utc))
    }

    @Test func roundTripAndClamping() {
        let schedule = CleanupSchedule(frequency: .daily, weekday: 9, hour: 30)
        #expect(schedule.weekday == 7 && schedule.hour == 23)
        #expect(CleanupSchedule.decode(schedule.encoded()!) == schedule)
        #expect(CleanupSchedule(frequency: .daily, hour: 7).description(calendar: utc) == "Every day at 07:00")
    }

    @Test func summaryText() {
        let dry = ScheduledCleanupSummary.text(freedBytes: 3 * gb, itemCount: 4, dryRun: true, failed: 0)
        #expect(dry.title.contains("dry run"))
        #expect(ScheduledCleanupSummary.text(freedBytes: 0, itemCount: 0, dryRun: false, failed: 0).body == "Nothing safe to clean this time.")
    }
}
