import CleanCoreKit
import Foundation

// Sample data from DESIGN_BRIEF.md (section 6) and the mockups, used by demo data mode.

private let G: Int64 = 1_000_000_000
private let M: Int64 = 1_000_000
private func gb(_ v: Double) -> Int64 { Int64(v * 1e9) }
private func daysAgo(_ d: Double) -> Date { Date().addingTimeInterval(-d * 86_400) }

enum SampleData {
    // MARK: History

    static let historyRecords: [OperationRecord] = [
        .init(date: daysAgo(0.02), module: .junk, mode: .trash, dryRun: false, succeededCount: 1284, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(9.6), bytesMeasured: gb(9.1), paths: ["~/Library/Caches/com.spotify.client", "~/Library/Developer/Xcode/DerivedData/CleanAnalog-gfhdkqzbx", "~/.npm/_cacache"], failures: []),
        .init(date: daysAgo(3), module: .uninstaller, mode: .trash, dryRun: false, succeededCount: 6, failedCount: 0, skippedCount: 1,
              bytesEstimated: 920 * M, bytesMeasured: 900 * M, paths: ["/Applications/Zoom.app", "~/Library/Application Support/zoom.us"], failures: []),
        .init(date: daysAgo(9), module: .largeFiles, mode: .trash, dryRun: false, succeededCount: 3, failedCount: 1, skippedCount: 0,
              bytesEstimated: gb(6.8), bytesMeasured: gb(6.7), paths: ["~/Movies/old-capture.mov", "~/Downloads/macOS-installer.dmg"],
              failures: [RemoveFailure(itemID: "x", path: "~/Downloads/locked.dmg", message: "File is in use")]),
        .init(date: daysAgo(21), module: .junk, mode: .delete, dryRun: false, succeededCount: 412, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(4.1), bytesMeasured: gb(3.8), paths: ["~/Library/Developer/Xcode/DerivedData"], failures: []),
        .init(date: daysAgo(34), module: .junk, mode: .trash, dryRun: true, succeededCount: 98, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(1.2), bytesMeasured: nil, paths: ["~/Library/Logs"], failures: []),
    ]

    // MARK: Monitor (WP5)

    struct ProcessRow: Identifiable {
        let id = UUID()
        let name: String
        let cpu: Double
        let memory: Int64
        let user: String
        let symbol: String
        var isOwn: Bool { user == "alex" }
    }

    static let processes: [ProcessRow] = [
        .init(name: "Docker Desktop", cpu: 9.2, memory: gb(3.1), user: "alex", symbol: "shippingbox.fill"),
        .init(name: "WindowServer", cpu: 3.4, memory: 640 * M, user: "_windowserver", symbol: "display"),
        .init(name: "Xcode", cpu: 3.1, memory: gb(2.4), user: "alex", symbol: "hammer.fill"),
        .init(name: "Safari", cpu: 2.8, memory: gb(1.6), user: "alex", symbol: "safari.fill"),
        .init(name: "Figma", cpu: 2.2, memory: gb(1.2), user: "alex", symbol: "pencil.and.outline"),
        .init(name: "kernel_task", cpu: 1.9, memory: gb(3.2), user: "root", symbol: "gearshape.fill"),
        .init(name: "Telegram", cpu: 0.8, memory: 420 * M, user: "alex", symbol: "paperplane.fill"),
    ]
}
