import Foundation

/// Page counters from `host_statistics64(HOST_VM_INFO64)` (`vm_statistics64`).
public struct VMPageCounts: Sendable, Equatable {
    public var free: UInt64
    public var active: UInt64
    public var inactive: UInt64
    public var speculative: UInt64
    public var wired: UInt64
    /// Pages held by the compressor (`compressor_page_count`), i.e. physical memory it uses.
    public var compressed: UInt64
    public var purgeable: UInt64
    /// File-backed pages (`external_page_count`).
    public var external: UInt64
    /// Anonymous pages (`internal_page_count`).
    public var `internal`: UInt64
    public var pageSize: UInt64

    public init(free: UInt64, active: UInt64, inactive: UInt64, speculative: UInt64, wired: UInt64, compressed: UInt64,
                purgeable: UInt64, external: UInt64, internal: UInt64, pageSize: UInt64) {
        self.free = free
        self.active = active
        self.inactive = inactive
        self.speculative = speculative
        self.wired = wired
        self.compressed = compressed
        self.purgeable = purgeable
        self.external = external
        self.internal = `internal`
        self.pageSize = pageSize
    }
}

/// Memory split the way Activity Monitor shows it.
public struct MemoryBreakdown: Sendable, Equatable {
    public var totalBytes: Int64
    /// Anonymous memory of apps minus purgeable ("App Memory").
    public var appBytes: Int64
    public var wiredBytes: Int64
    /// Physical memory occupied by the compressor.
    public var compressedBytes: Int64
    /// File cache plus purgeable: reclaimable on demand ("Cached Files").
    public var cachedBytes: Int64
    public var swapUsedBytes: Int64

    public init(totalBytes: Int64, appBytes: Int64, wiredBytes: Int64, compressedBytes: Int64, cachedBytes: Int64, swapUsedBytes: Int64 = 0) {
        self.totalBytes = totalBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.swapUsedBytes = swapUsedBytes
    }

    /// "Memory Used" in Activity Monitor: app + wired + compressed.
    public var usedBytes: Int64 { min(totalBytes, appBytes + wiredBytes + compressedBytes) }
    public var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }

    public static func from(pages p: VMPageCounts, totalBytes: Int64, swapUsedBytes: Int64 = 0) -> MemoryBreakdown {
        func bytes(_ pages: UInt64) -> Int64 { Int64(clamping: pages &* p.pageSize) }
        let app = p.internal > p.purgeable ? p.internal - p.purgeable : 0
        return MemoryBreakdown(
            totalBytes: totalBytes,
            appBytes: bytes(app),
            wiredBytes: bytes(p.wired),
            compressedBytes: bytes(p.compressed),
            cachedBytes: bytes(p.external + p.purgeable),
            swapUsedBytes: swapUsedBytes
        )
    }

    public static let empty = MemoryBreakdown(totalBytes: 0, appBytes: 0, wiredBytes: 0, compressedBytes: 0, cachedBytes: 0)
}

public extension SystemSnapshot.MemoryPressure {
    /// Maps `kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical).
    init(kernelLevel: Int32) {
        switch kernelLevel {
        case 4...: self = .critical
        case 2...: self = .warning
        default: self = .normal
        }
    }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "High"
        }
    }
}

public enum MemoryPressureGauge {
    /// Needle position 0...1 from `kern.memorystatus_level` (percent of memory still available),
    /// kept inside the band of the kernel's pressure level so needle and label never disagree.
    public static func value(availablePercent: Int32, pressure: SystemSnapshot.MemoryPressure) -> Double {
        let raw = 1 - Double(min(max(availablePercent, 0), 100)) / 100
        switch pressure {
        case .normal: return min(raw, 0.58)
        case .warning: return min(max(raw, 0.62), 0.84)
        case .critical: return max(raw, 0.88)
        }
    }
}
