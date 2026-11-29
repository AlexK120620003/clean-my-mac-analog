import Foundation

/// Raw per-core tick counters as reported by `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`.
/// The kernel keeps them as 32-bit counters, so they wrap; deltas use wrapping arithmetic.
public struct CPUTicks: Sendable, Equatable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// CPU usage over an interval as fractions of the available time (0...1).
public struct CPULoad: Sendable, Equatable {
    public var user: Double
    public var system: Double

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }

    public var total: Double { min(1, user + system) }
    public static let zero = CPULoad(user: 0, system: 0)
}

public enum CPULoadCalculator {
    /// Load of one core between two readings. `nice` counts as user time, like Activity Monitor.
    public static func load(from old: CPUTicks, to new: CPUTicks) -> CPULoad {
        let d = delta(old, new)
        let total = d.user + d.system + d.idle + d.nice
        guard total > 0 else { return .zero }
        return CPULoad(user: Double(d.user + d.nice) / Double(total), system: Double(d.system) / Double(total))
    }

    /// Per-core loads plus the machine-wide load (sum of all cores' deltas).
    /// Returns nil when the core count changed between readings.
    public static func loads(from old: [CPUTicks], to new: [CPUTicks]) -> (total: CPULoad, perCore: [CPULoad])? {
        guard old.count == new.count, !new.isEmpty else { return nil }
        var user: UInt64 = 0, system: UInt64 = 0, all: UInt64 = 0
        var perCore: [CPULoad] = []
        perCore.reserveCapacity(new.count)
        for (a, b) in zip(old, new) {
            let d = delta(a, b)
            user += d.user + d.nice
            system += d.system
            all += d.user + d.system + d.idle + d.nice
            perCore.append(load(from: a, to: b))
        }
        guard all > 0 else { return (.zero, perCore) }
        return (CPULoad(user: Double(user) / Double(all), system: Double(system) / Double(all)), perCore)
    }

    private static func delta(_ a: CPUTicks, _ b: CPUTicks) -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        (UInt64(b.user &- a.user), UInt64(b.system &- a.system), UInt64(b.idle &- a.idle), UInt64(b.nice &- a.nice))
    }
}

/// Core layout by cluster. `hw.perflevel0` is the fastest cluster, higher levels are slower.
/// Names come from the kernel: "Performance" / "Efficiency" on M1 to M4, "Super" / "Performance"
/// on M5 Pro. Apple Silicon numbers the slowest cluster first (cpu0 is in the last perflevel;
/// checked in the IODeviceTree on an M5 Pro). Intel Macs report one level.
public struct CPUTopology: Sendable, Equatable {
    public struct Cluster: Sendable, Equatable {
        public var name: String
        public var cores: Int
        public init(name: String, cores: Int) {
            self.name = name
            self.cores = cores
        }
        /// One-letter prefix for core labels ("S1", "P3", "E2"); empty for an unnamed cluster.
        public var letter: String { name.first.map { String($0).uppercased() } ?? "" }
    }

    /// Fastest first (perflevel0 first).
    public var clusters: [Cluster]
    /// True when kernel core indices start with the slowest cluster.
    public var slowestFirst: Bool

    public init(clusters: [Cluster], slowestFirst: Bool) {
        self.clusters = clusters.filter { $0.cores > 0 }
        self.slowestFirst = slowestFirst
    }

    public static func uniform(_ cores: Int) -> CPUTopology {
        CPUTopology(clusters: [Cluster(name: "", cores: cores)], slowestFirst: false)
    }

    public var coreCount: Int { clusters.reduce(0) { $0 + $1.cores } }

    /// Clusters in kernel index order.
    private var kernelOrder: [Int] {
        let indices = Array(clusters.indices)
        return slowestFirst ? indices.reversed() : indices
    }

    /// Index into `clusters` for the core at kernel index `core`, and its position inside the cluster.
    public func cluster(ofCore core: Int) -> (cluster: Int, position: Int) {
        var start = 0
        for c in kernelOrder {
            if core < start + clusters[c].cores { return (c, core - start) }
            start += clusters[c].cores
        }
        return (max(clusters.count - 1, 0), max(core - start, 0))
    }

    /// True for cores of the fastest cluster (drawn in the accent color).
    public func isFastest(core: Int) -> Bool { cluster(ofCore: core).cluster == 0 }

    /// Short label like "S1" or "E3", numbered within each cluster; plain numbers on Intel.
    public func label(ofCore core: Int) -> String {
        guard !clusters.isEmpty else { return "\(core + 1)" }
        let (c, position) = cluster(ofCore: core)
        let prefix = clusters.count > 1 ? clusters[c].letter : ""
        return "\(prefix)\(position + 1)"
    }

    /// Kernel indices ordered for display: fastest cluster first.
    public var displayOrder: [Int] {
        let all = Array(0..<coreCount)
        return clusters.indices.flatMap { c in all.filter { cluster(ofCore: $0).cluster == c } }
    }

    /// "6 Super, 12 Performance" or "8 cores".
    public var summary: String {
        guard clusters.count > 1 else { return "\(coreCount) cores" }
        return clusters.map { "\($0.cores) \($0.name.isEmpty ? "cores" : $0.name.lowercased())" }.joined(separator: ", ")
    }
}
