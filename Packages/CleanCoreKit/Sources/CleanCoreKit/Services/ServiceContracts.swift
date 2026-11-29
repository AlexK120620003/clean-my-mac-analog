import Foundation

// Service contracts owned by the work packages (PLAN.md, section 8). WP0 defines the
// shapes; each package fills in the implementation in CleanMacKit.

public enum PermissionStatus: String, Sendable, Codable {
    case granted
    case denied
    case unknown
}

public protocol PermissionService: Sendable {
    /// Probed by reading a TCC-protected file. Cannot be requested programmatically.
    func fullDiskAccess() -> PermissionStatus
    /// Opens System Settings > Privacy & Security > Full Disk Access.
    func openFullDiskAccessSettings()
}

public struct VolumeUsage: Sendable, Equatable {
    public let name: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    /// "Available for important usage" minus plain available; space macOS can reclaim.
    public let purgeableBytes: Int64

    public init(name: String, totalBytes: Int64, availableBytes: Int64, purgeableBytes: Int64) {
        self.name = name
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.purgeableBytes = purgeableBytes
    }

    public var usedBytes: Int64 { totalBytes - availableBytes }
    public var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
}

public protocol VolumeInfoService: Sendable {
    func startupVolume() -> VolumeUsage?
}

/// Live system metrics. Implemented by WP5 (`MacSystemStats`).
public struct SystemSnapshot: Sendable, Equatable {
    public enum MemoryPressure: String, Sendable { case normal, warning, critical }

    public var date: Date
    public var cpuTotal: Double          // 0...1
    public var cpuUser: Double
    public var cpuSystem: Double
    public var perCore: [Double]         // 0...1, kernel core order (see CPUTopology)
    public var memoryUsedBytes: Int64
    public var memoryTotalBytes: Int64
    public var memoryPressure: MemoryPressure
    // WP5 additions (all defaulted, so existing call sites keep compiling).
    /// App / wired / compressed / cached split and swap.
    public var memory: MemoryBreakdown
    /// Needle position for the pressure gauge, 0...1.
    public var memoryPressureGauge: Double
    /// Disk throughput summed over all block storage drivers, bytes per second.
    public var disk: ByteRates
    /// 1, 5 and 15 minute load averages.
    public var loadAverage: [Double]

    public init(date: Date, cpuTotal: Double, cpuUser: Double, cpuSystem: Double, perCore: [Double],
                memoryUsedBytes: Int64, memoryTotalBytes: Int64, memoryPressure: MemoryPressure,
                memory: MemoryBreakdown = .empty, memoryPressureGauge: Double = 0, disk: ByteRates = .zero,
                loadAverage: [Double] = []) {
        self.date = date
        self.cpuTotal = cpuTotal
        self.cpuUser = cpuUser
        self.cpuSystem = cpuSystem
        self.perCore = perCore
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
        self.memory = memory
        self.memoryPressureGauge = memoryPressureGauge
        self.disk = disk
        self.loadAverage = loadAverage
    }
}

public protocol SystemStatsService: Sendable {
    /// Samples every `interval` until the consumer stops iterating. Sampling runs off the main actor.
    func snapshots(interval: Duration) -> AsyncStream<SystemSnapshot>
    /// Core layout, for labelling per-core bars. Static for the life of the process.
    func cpuTopology() -> CPUTopology
}
