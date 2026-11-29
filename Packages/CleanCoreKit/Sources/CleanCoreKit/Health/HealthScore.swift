import Foundation

/// Readings the health score and the alerts are computed from (WP11). Everything is optional,
/// so a missing reading (no volume info yet, no Smart Scan run) simply adds no penalty.
public struct HealthInputs: Sendable, Equatable {
    public var diskFreeBytes: Int64?
    public var diskTotalBytes: Int64?
    public var memoryPressure: SystemSnapshot.MemoryPressure?
    /// How long memory pressure has been at least `.warning`, in seconds.
    public var pressureSustained: TimeInterval
    /// Average CPU load over the recent window, 0...1.
    public var cpuAverage: Double?
    /// How long CPU load has been above `HealthThresholds.highCPU`, in seconds.
    public var cpuSustained: TimeInterval
    public var scan: SmartScanSnapshot?
    public var now: Date

    public init(diskFreeBytes: Int64? = nil, diskTotalBytes: Int64? = nil,
                memoryPressure: SystemSnapshot.MemoryPressure? = nil, pressureSustained: TimeInterval = 0,
                cpuAverage: Double? = nil, cpuSustained: TimeInterval = 0,
                scan: SmartScanSnapshot? = nil, now: Date = Date()) {
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = diskTotalBytes
        self.memoryPressure = memoryPressure
        self.pressureSustained = pressureSustained
        self.cpuAverage = cpuAverage
        self.cpuSustained = cpuSustained
        self.scan = scan
        self.now = now
    }

    public var diskFreeFraction: Double? {
        guard let free = diskFreeBytes, let total = diskTotalBytes, total > 0 else { return nil }
        return Double(free) / Double(total)
    }
}

/// Limits shared by the score and the alerts, so "Low disk space" and the score agree.
public struct HealthThresholds: Sendable, Equatable {
    /// Low disk: below this fraction of the volume or below `lowDiskBytes`, whichever comes first.
    public var lowDiskFraction = 0.10
    public var lowDiskBytes: Int64 = 15_000_000_000
    /// Critical disk: below this many bytes or 2 percent.
    public var criticalDiskBytes: Int64 = 5_000_000_000
    public var criticalDiskFraction = 0.02
    /// Memory pressure has to stay at warning or above this long before it counts.
    public var pressureDuration: TimeInterval = 120
    /// CPU above this load for `cpuDuration` counts as high.
    public var highCPU = 0.85
    public var cpuDuration: TimeInterval = 300
    /// Safe junk above this size is worth a reminder.
    public var junkBytes: Int64 = 5_000_000_000
    /// A Smart Scan older than this no longer describes the Mac.
    public var scanMaxAge: TimeInterval = 14 * 86_400

    public init() {}

    public static let standard = HealthThresholds()
}

public enum DiskLevel: Int, Sendable, Comparable {
    case ok, low, critical
    public static func < (a: DiskLevel, b: DiskLevel) -> Bool { a.rawValue < b.rawValue }

    public static func of(freeBytes: Int64, totalBytes: Int64, thresholds t: HealthThresholds = .standard) -> DiskLevel {
        let fraction = totalBytes > 0 ? Double(freeBytes) / Double(totalBytes) : 1
        if freeBytes < t.criticalDiskBytes || fraction < t.criticalDiskFraction { return .critical }
        if freeBytes < t.lowDiskBytes || fraction < t.lowDiskFraction { return .low }
        return .ok
    }
}

/// 0...100 score for the menu bar header. Starts at 100 and subtracts a penalty per problem,
/// so every point lost is explained by a factor the user can act on.
public struct HealthScore: Sendable, Equatable {
    public enum Grade: String, Sendable {
        case good, fair, poor
        public var title: String { rawValue.capitalized }
    }

    public struct Factor: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let penalty: Int
    }

    public let value: Int
    /// Biggest penalty first.
    public let factors: [Factor]

    public var grade: Grade { value >= 80 ? .good : value >= 60 ? .fair : .poor }

    /// One line for a tooltip: "Low disk space (-20), Memory pressure (-12)".
    public var summary: String {
        factors.isEmpty ? "No problems found" : factors.map { "\($0.title) (-\($0.penalty))" }.joined(separator: ", ")
    }

    public static func compute(_ inputs: HealthInputs, thresholds t: HealthThresholds = .standard) -> HealthScore {
        var factors: [Factor] = []

        if let free = inputs.diskFreeBytes, let total = inputs.diskTotalBytes, total > 0 {
            switch DiskLevel.of(freeBytes: free, totalBytes: total, thresholds: t) {
            case .critical: factors.append(Factor(id: "disk", title: "Disk almost full", penalty: 35))
            case .low: factors.append(Factor(id: "disk", title: "Low disk space", penalty: 20))
            case .ok:
                if Double(free) / Double(total) < 0.2 {
                    factors.append(Factor(id: "disk", title: "Disk filling up", penalty: 6))
                }
            }
        }

        switch inputs.memoryPressure {
        case .critical? where inputs.pressureSustained >= t.pressureDuration:
            factors.append(Factor(id: "memory", title: "Critical memory pressure", penalty: 25))
        case .warning? where inputs.pressureSustained >= t.pressureDuration:
            factors.append(Factor(id: "memory", title: "Memory pressure", penalty: 12))
        default: break
        }

        if inputs.cpuSustained >= t.cpuDuration {
            factors.append(Factor(id: "cpu", title: "CPU busy for a while", penalty: 10))
        }

        if let scan = inputs.scan {
            let safe = scan.junk?.safeBytes ?? 0
            if safe >= 2 * t.junkBytes {
                factors.append(Factor(id: "junk", title: "Lots of junk", penalty: 10))
            } else if safe >= t.junkBytes {
                factors.append(Factor(id: "junk", title: "Junk to clean", penalty: 5))
            }
            if let startup = scan.startup, startup.brokenCount + startup.suspiciousCount > 0 {
                factors.append(Factor(id: "startup", title: "Startup items to review", penalty: 5))
            }
            if !(scan.maintenance?.recommended.isEmpty ?? true) {
                factors.append(Factor(id: "maintenance", title: "Maintenance recommended", penalty: 3))
            }
            if inputs.now.timeIntervalSince(scan.finishedAt) > t.scanMaxAge {
                factors.append(Factor(id: "scan", title: "No Smart Scan in 2 weeks", penalty: 4))
            }
        }

        let sorted = factors.sorted { $0.penalty > $1.penalty }
        let total = sorted.reduce(0) { $0 + $1.penalty }
        return HealthScore(value: max(0, 100 - total), factors: sorted)
    }
}

/// How long a condition has held without a break. Feed it one reading per sample.
public struct SustainTracker: Sendable, Equatable {
    public private(set) var since: Date?

    public init() {}

    /// Returns the seconds the condition has been true, 0 when it is false.
    @discardableResult
    public mutating func update(_ condition: Bool, at date: Date) -> TimeInterval {
        guard condition else {
            since = nil
            return 0
        }
        if since == nil { since = date }
        return date.timeIntervalSince(since ?? date)
    }

    public func duration(at date: Date) -> TimeInterval {
        since.map { date.timeIntervalSince($0) } ?? 0
    }
}
