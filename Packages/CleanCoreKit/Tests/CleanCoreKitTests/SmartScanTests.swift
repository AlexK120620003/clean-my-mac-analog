import Foundation
import Testing
@testable import CleanCoreKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

private func junk(_ path: String, _ bytes: Int64, _ risk: Risk, admin: Bool = false) -> ScanItem {
    ScanItem(url: URL(fileURLWithPath: path), sizeBytes: bytes, isDirectory: true, moduleID: .junk,
             categoryID: "test", risk: risk, reason: "test", requiresAdmin: admin)
}

private func large(_ path: String, _ bytes: Int64, lastUsed: Date?) -> ScanItem {
    ScanItem(url: URL(fileURLWithPath: path), sizeBytes: bytes, isDirectory: false, moduleID: .largeFiles,
             categoryID: "Video", risk: .review, reason: "test", lastUsed: lastUsed)
}

private func app(_ name: String, lastUsed: Date?, protected: Bool = false) -> InstalledApp {
    InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name).app"), bundleID: "com.test.\(name)", name: name,
                 source: protected ? .apple : .direct, lastUsed: lastUsed, isProtected: protected)
}

@Suite("Smart Scan safe actions")
struct SmartScanSafeActionsTests {
    @Test func onlySafeJunkWithoutAdminRights() {
        let items = [
            junk("/u/Library/Caches/a", 100, .safe),
            junk("/u/Library/Caches/b", 200, .review),
            junk("/u/Library/Caches/c", 300, .caution),
            junk("/Library/Caches/d", 400, .safe, admin: true),
            ScanItem(url: URL(fileURLWithPath: "/u/Movies/x.mov"), sizeBytes: 500, isDirectory: false, moduleID: .largeFiles,
                     categoryID: "Video", risk: .safe, reason: "test"),
        ]
        let safe = SmartScanSafeActions.items(fromJunk: items)
        #expect(safe.map(\.url.lastPathComponent) == ["a"])
    }

    @Test func safeItemThatIsNotPreselectedStaysOut() {
        let item = ScanItem(url: URL(fileURLWithPath: "/u/Library/Logs/x"), sizeBytes: 1, isDirectory: true, moduleID: .junk,
                            categoryID: "logs", risk: .safe, selectedByDefault: false, reason: "test")
        #expect(SmartScanSafeActions.items(fromJunk: [item]).isEmpty)
    }
}

@Suite("Smart Scan findings")
struct SmartScanFindingTests {
    @Test func junkFindingSplitsSafeFromReview() {
        let finding = JunkFinding(items: [
            junk("/u/a", 3_000_000_000, .safe),
            junk("/u/b", 1_000_000_000, .review),
            junk("/Library/c", 500_000_000, .safe, admin: true),
        ])
        #expect(finding.totalBytes == 4_500_000_000)
        #expect(finding.safeBytes == 3_000_000_000)
        #expect(finding.safeCount == 1)
        #expect(finding.adminOnlyCount == 1)
        #expect(finding.card.value == "3.0 GB")
        #expect(finding.card.detail.contains("4.5 GB found in total"))
    }

    @Test func junkCardWhenNothingIsSafe() {
        let finding = JunkFinding(items: [junk("/u/b", 2_000_000_000, .review)])
        #expect(finding.card.value == "2.0 GB")
        #expect(finding.card.detail.contains("needs your review"))
        #expect(JunkFinding(items: []).card.value == "Clean")
    }

    @Test func largeFilesCountOnlyKnownOldDates() {
        let finding = LargeFilesFinding(items: [
            large("/u/old.mov", 4_000_000_000, lastUsed: daysAgo(400)),
            large("/u/new.mov", 1_000_000_000, lastUsed: daysAgo(3)),
            large("/u/unknown.iso", 2_000_000_000, lastUsed: nil),
        ], now: now)
        #expect(finding.count == 3)
        #expect(finding.bytes == 7_000_000_000)
        #expect(finding.oldCount == 1)
        #expect(finding.oldBytes == 4_000_000_000)
        #expect(finding.card.value == "3 items")
        #expect(finding.card.detail == "About 4.0 GB not opened in 6 months.")
    }

    @Test func unusedAppsSkipAppleAndUnknownDates() {
        let apps = [
            app("Old", lastUsed: daysAgo(300)),
            app("Fresh", lastUsed: daysAgo(1)),
            app("Never", lastUsed: nil),
            app("Chess", lastUsed: daysAgo(900), protected: true),
        ]
        let sizes = ["Old": Int64(2_000_000_000), "Fresh": 100, "Never": 50, "Chess": 10]
        let finding = ApplicationsFinding(apps: apps, bytes: { sizes[$0.name] ?? 0 }, now: now)
        #expect(finding.appCount == 4)
        #expect(finding.unusedCount == 1)
        #expect(finding.unusedBytes == 2_000_000_000)
        #expect(finding.card.value == "1 unused")
        #expect(finding.unknownCount == 1)
        let noneOld = ApplicationsFinding(apps: [apps[1], apps[2]], bytes: { _ in 0 }, now: now)
        #expect(noneOld.card.detail == "None known to be unused. 1 app has no last-opened date.")
    }

    @Test func startupFindingCountsNewBrokenAndSuspicious() {
        let items = [
            StartupItem(name: "Docker", label: "com.docker.helper", kind: .globalAgent, executableState: .present,
                        signature: SignatureInfo(signature: .notarized)),
            StartupItem(name: "Updater", label: "com.example.updater", kind: .userAgent, executableState: .missing,
                        signature: SignatureInfo(signature: .unsigned)),
            StartupItem(name: "Tool", label: "local.tool", kind: .userAgent, executableState: .present,
                        signature: SignatureInfo(signature: .adHoc)),
        ]
        let finding = StartupFinding(items: items, newIDs: [items[1].id, items[2].id])
        #expect(finding.total == 3)
        #expect(finding.newCount == 2)
        #expect(finding.brokenCount == 1)
        // The broken one is counted as broken, not again as suspicious.
        #expect(finding.suspiciousCount == 1)
        #expect(finding.card.value == "2 new")
        #expect(finding.card.detail == "1 broken, the program is missing, 1 without a valid signature.")
    }

    @Test func maintenanceFindingIsOrderedAndDescribesSnapshots() {
        let finding = MaintenanceFinding(recommended: [.freePurgeable, .thinSnapshots], snapshotCount: 6)
        #expect(finding.recommended == [.thinSnapshots, .freePurgeable])
        #expect(finding.card.value == "2 recommended")
        #expect(finding.card.detail.contains("6 local Time Machine snapshots"))
        #expect(MaintenanceFinding(recommended: [], snapshotCount: 0).card.value == "Nothing due")
    }
}

@Suite("Smart Scan snapshot")
struct SmartScanSnapshotTests {
    @Test func headlineAndAttention() {
        var snapshot = SmartScanSnapshot(startedAt: daysAgo(1), finishedAt: daysAgo(1))
        #expect(snapshot.headline == "Nothing to clean")
        #expect(snapshot.attentionCount == 0)

        snapshot.junk = JunkFinding(items: [junk("/u/a", 4_200_000_000, .safe)])
        snapshot.maintenance = MaintenanceFinding(recommended: [.thinSnapshots], snapshotCount: 2)
        snapshot.largeFiles = LargeFilesFinding(items: [large("/u/x", 1, lastUsed: daysAgo(10))], now: now)
        #expect(snapshot.attentionCount == 2)
        #expect(snapshot.headline == "4.2 GB safe to clean, 1 area to review")
    }

    @Test func roundTripsThroughJSON() throws {
        let snapshot = SmartScanSnapshot(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), finishedAt: Date(timeIntervalSince1970: 1_800_000_060),
            junk: JunkFinding(items: [junk("/u/a", 10, .safe)]),
            startup: StartupFinding(items: [], newIDs: []),
            maintenance: MaintenanceFinding(recommended: [.thinSnapshots], snapshotCount: 1)
        )
        let data = try #require(snapshot.encoded())
        #expect(SmartScanSnapshot.decode(data) == snapshot)
        #expect(SmartScanSnapshot.decode(Data("not json".utf8)) == nil)
    }
}

@Suite("Operation history")
struct OperationHistoryTests {
    private func record(_ module: ModuleID, daysAgo d: Double, bytes: Int64, measured: Int64? = nil, dryRun: Bool = false,
                        failed: Int = 0, skipped: Int = 0, mode: RemoveMode = .trash) -> OperationRecord {
        OperationRecord(date: daysAgo(d), module: module, mode: mode, dryRun: dryRun, succeededCount: 1,
                        failedCount: failed, skippedCount: skipped, bytesEstimated: bytes, bytesMeasured: measured,
                        paths: [], failures: [])
    }

    @Test func filterByModuleAndDryRun() {
        let records = [
            record(.junk, daysAgo: 3, bytes: 1),
            record(.junk, daysAgo: 1, bytes: 2, dryRun: true),
            record(.largeFiles, daysAgo: 2, bytes: 3),
        ]
        #expect(OperationHistory.filter(records).map(\.bytesEstimated) == [2, 3, 1])
        #expect(OperationHistory.filter(records, module: .junk).count == 2)
        #expect(OperationHistory.filter(records, module: .junk, includeDryRuns: false).map(\.bytesEstimated) == [1])
        #expect(OperationHistory.modules(in: records) == [.junk, .largeFiles])
    }

    @Test func totalsPreferMeasuredAndSkipDryRuns() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let records = [
            record(.junk, daysAgo: 1, bytes: 100, measured: 90, mode: .delete),
            record(.junk, daysAgo: 2, bytes: 50, dryRun: true),
            record(.largeFiles, daysAgo: 10, bytes: 30),
            record(.junk, daysAgo: 400, bytes: 1_000),
        ]
        let totals = OperationHistory.totals(records, now: now, weeks: 3, calendar: calendar)
        #expect(totals.allTime == 1_120)
        #expect(totals.operations == 3)
        #expect(totals.dryRuns == 1)
        #expect(totals.dryRunBytes == 50)
        #expect(totals.weekly == [0, 30, 90])
    }

    @Test func trashMovesCountTheirEstimate() {
        // First real cleanup on Alex's Mac: 41 items to the Trash, volume delta 0, History said "0 bytes".
        #expect(OperationHistory.freedBytes(record(.junk, daysAgo: 0, bytes: 3_000, measured: 0)) == 3_000)
        #expect(OperationHistory.freedBytes(record(.junk, daysAgo: 0, bytes: 3_000, measured: 0, mode: .delete)) == 3_000)
        #expect(OperationHistory.freedBytes(record(.junk, daysAgo: 0, bytes: 3_000, measured: 2_900, mode: .delete)) == 2_900)
        #expect(OperationHistory.totals([record(.junk, daysAgo: 0, bytes: 3_000, measured: 0)], now: now).allTime == 3_000)
    }

    @Test func destinationAndStatus() {
        #expect(OperationHistory.destination(record(.junk, daysAgo: 0, bytes: 0, dryRun: true)) == "Dry run")
        #expect(OperationHistory.destination(record(.junk, daysAgo: 0, bytes: 0)) == "Trash")
        #expect(OperationHistory.destination(record(.maintenance, daysAgo: 0, bytes: 0)) == "Commands")
        #expect(OperationHistory.status(record(.junk, daysAgo: 0, bytes: 0, failed: 2, skipped: 1)) == .failed(2))
        #expect(OperationHistory.status(record(.junk, daysAgo: 0, bytes: 0, skipped: 1)) == .skipped(1))
        #expect(OperationHistory.status(record(.junk, daysAgo: 0, bytes: 0)) == .done)
    }
}
