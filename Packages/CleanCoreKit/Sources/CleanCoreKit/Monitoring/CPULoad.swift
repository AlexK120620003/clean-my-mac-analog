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

/// Core layout. On Apple Silicon `hw.perflevel0` is the performance cluster and `hw.perflevel1`
/// the efficiency cluster. Intel Macs report a single level, so everything counts as performance.
public struct CPUTopology: Sendable, Equatable {
    public var performanceCores: Int
    public var efficiencyCores: Int
    /// True when the kernel numbers efficiency cores first (Apple Silicon: cpu0... are E cores).
    public var efficiencyFirst: Bool

    public init(performanceCores: Int, efficiencyCores: Int, efficiencyFirst: Bool) {
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.efficiencyFirst = efficiencyFirst
    }

    public var coreCount: Int { performanceCores + efficiencyCores }

    public static func uniform(_ cores: Int) -> CPUTopology {
        CPUTopology(performanceCores: cores, efficiencyCores: 0, efficiencyFirst: false)
    }

    public enum Kind: Sendable, Equatable { case performance, efficiency }

    /// Kind of the core at kernel index `index`.
    public func kind(ofCore index: Int) -> Kind {
        guard efficiencyCores > 0 else { return .performance }
        if efficiencyFirst { return index < efficiencyCores ? .efficiency : .performance }
        return index < performanceCores ? .performance : .efficiency
    }

    /// Short label like "P1" or "E3", numbered within each cluster.
    public func label(ofCore index: Int) -> String {
        let kind = kind(ofCore: index)
        let firstOfKind: Int
        switch (kind, efficiencyFirst) {
        case (.efficiency, true), (.performance, false): firstOfKind = 0
        case (.performance, true): firstOfKind = efficiencyCores
        case (.efficiency, false): firstOfKind = performanceCores
        }
        let prefix = efficiencyCores == 0 ? "" : (kind == .performance ? "P" : "E")
        return "\(prefix)\(index - firstOfKind + 1)"
    }

    /// Kernel indices ordered for display: performance cores first, then efficiency cores.
    public var displayOrder: [Int] {
        let all = Array(0..<coreCount)
        return all.filter { kind(ofCore: $0) == .performance } + all.filter { kind(ofCore: $0) == .efficiency }
    }

    public var summary: String {
        efficiencyCores == 0 ? "\(performanceCores) cores" : "\(performanceCores) performance, \(efficiencyCores) efficiency"
    }
}
