import Foundation

/// Cumulative byte counters (disk reads and writes since boot).
public struct ByteCounters: Sendable, Equatable {
    public var read: UInt64
    public var written: UInt64

    public init(read: UInt64, written: UInt64) {
        self.read = read
        self.written = written
    }
}

/// Bytes per second over an interval.
public struct ByteRates: Sendable, Equatable {
    public var read: Double
    public var written: Double

    public init(read: Double, written: Double) {
        self.read = read
        self.written = written
    }

    public static let zero = ByteRates(read: 0, written: 0)

    /// Rate between two readings. A counter that went backwards (drive ejected, counter reset)
    /// gives 0 instead of a huge bogus number.
    public static func between(_ old: ByteCounters, _ new: ByteCounters, seconds: Double) -> ByteRates {
        guard seconds > 0 else { return .zero }
        func rate(_ a: UInt64, _ b: UInt64) -> Double { b >= a ? Double(b - a) / seconds : 0 }
        return ByteRates(read: rate(old.read, new.read), written: rate(old.written, new.written))
    }
}

/// Fixed-size history of the latest values, oldest first.
public struct MetricHistory: Sendable, Equatable {
    public let capacity: Int
    public private(set) var values: [Double] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        values.reserveCapacity(self.capacity)
    }

    public mutating func append(_ value: Double) {
        if values.count == capacity { values.removeFirst() }
        values.append(value)
    }

    public var last: Double { values.last ?? 0 }
}
