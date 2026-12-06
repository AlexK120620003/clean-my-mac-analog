import Foundation

// WP-I1: numbers and filters behind the History screen (brief 5.17), on top of the
// operation log every cleanup writes. Pure functions so they are tested on Linux.

public enum OperationHistory {
    /// Bytes an operation freed (or will free once the Trash is emptied).
    /// Trash operations count their estimate: the volume delta is ~0 until the Trash is emptied,
    /// and records written before that was understood carry a measured 0.
    /// Deletes use the volume delta when it is positive; APFS snapshots or purgeable space can
    /// hide the delta, so 0 falls back to the estimate too.
    public static func freedBytes(_ record: OperationRecord) -> Int64 {
        if record.mode == .delete, let measured = record.bytesMeasured, measured > 0 { return measured }
        return record.bytesEstimated
    }

    /// Newest first, optionally one module, optionally without dry runs.
    public static func filter(_ records: [OperationRecord], module: ModuleID? = nil, includeDryRuns: Bool = true) -> [OperationRecord] {
        records
            .filter { (module == nil || $0.module == module) && (includeDryRuns || !$0.dryRun) }
            .sorted { $0.date > $1.date }
    }

    /// Modules that appear in the log, in sidebar order.
    public static func modules(in records: [OperationRecord]) -> [ModuleID] {
        let present = Set(records.map(\.module))
        return ModuleID.allCases.filter { present.contains($0) }
    }

    public struct Totals: Sendable, Equatable {
        public let thisMonth: Int64
        public let allTime: Int64
        /// Real (not dry run) operations.
        public let operations: Int
        public let dryRuns: Int
        /// What the dry runs would have freed, all time.
        public let dryRunBytes: Int64
        /// Freed per week, oldest first; the last entry is the current week (the 7 days up to `now`).
        public let weekly: [Int64]
    }

    public static func totals(_ records: [OperationRecord], now: Date = Date(), weeks: Int = 8,
                              calendar: Calendar = .current) -> Totals {
        let real = records.filter { !$0.dryRun }
        let dry = records.filter(\.dryRun)
        let month = calendar.dateInterval(of: .month, for: now)
        let thisMonth = real.filter { month?.contains($0.date) ?? false }.reduce(0) { $0 + freedBytes($1) }
        let weekly: [Int64] = (0..<max(weeks, 0)).reversed().map { w in
            let end = now.addingTimeInterval(-Double(w) * 7 * 86_400)
            let start = end.addingTimeInterval(-7 * 86_400)
            // The current week includes `now` itself.
            return real.filter { $0.date > start && $0.date <= end }.reduce(0) { $0 + freedBytes($1) }
        }
        return Totals(
            thisMonth: thisMonth,
            allTime: real.reduce(0) { $0 + freedBytes($1) },
            operations: real.count,
            dryRuns: dry.count,
            dryRunBytes: dry.reduce(0) { $0 + $1.bytesEstimated },
            weekly: weekly
        )
    }

    /// "Trash", "Deleted", "Dry run", "Commands" (maintenance runs log commands, not paths) or
    /// "Cloud only" (a removed download: the file itself stays in the cloud).
    public static func destination(_ record: OperationRecord) -> String {
        if record.dryRun { return "Dry run" }
        if record.module == .maintenance { return "Commands" }
        if record.module == .cloud { return "Cloud only" }
        return record.mode == .trash ? "Trash" : "Deleted"
    }

    public enum Status: Sendable, Equatable {
        case done
        case skipped(Int)
        case failed(Int)
    }

    public static func status(_ record: OperationRecord) -> Status {
        if record.failedCount > 0 { return .failed(record.failedCount) }
        if record.skippedCount > 0 { return .skipped(record.skippedCount) }
        return .done
    }
}
