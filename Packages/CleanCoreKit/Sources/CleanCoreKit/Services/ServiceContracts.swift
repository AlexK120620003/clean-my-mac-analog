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

/// Live system metrics. Implemented by WP5 (`SystemStatsService`).
public struct SystemSnapshot: Sendable, Equatable {
    public enum MemoryPressure: String, Sendable { case normal, warning, critical }

    public var date: Date
    public var cpuTotal: Double          // 0...1
    public var cpuUser: Double
    public var cpuSystem: Double
    public var perCore: [Double]
    public var memoryUsedBytes: Int64
    public var memoryTotalBytes: Int64
    public var memoryPressure: MemoryPressure

    public init(date: Date, cpuTotal: Double, cpuUser: Double, cpuSystem: Double, perCore: [Double],
                memoryUsedBytes: Int64, memoryTotalBytes: Int64, memoryPressure: MemoryPressure) {
        self.date = date
        self.cpuTotal = cpuTotal
        self.cpuUser = cpuUser
        self.cpuSystem = cpuSystem
        self.perCore = perCore
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
    }
}

public protocol SystemStatsService: Sendable {
    func snapshots(interval: Duration) -> AsyncStream<SystemSnapshot>
}
