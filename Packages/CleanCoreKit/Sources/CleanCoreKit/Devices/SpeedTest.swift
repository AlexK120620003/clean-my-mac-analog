import Foundation

/// Result of Apple's `networkQuality -c` (built into macOS 12 and later).
public struct SpeedTestResult: Sendable, Equatable, Codable {
    public enum Responsiveness: String, Sendable, Equatable {
        case low, medium, high

        /// Our own bands for the verdict line, not Apple's published thresholds.
        public init(rpm: Int) {
            switch rpm {
            case ..<300: self = .low
            case ..<1000: self = .medium
            default: self = .high
            }
        }

        public var title: String {
            switch self {
            case .low: "Low responsiveness"
            case .medium: "Medium responsiveness"
            case .high: "High responsiveness"
            }
        }

        public var verdict: String {
            switch self {
            case .low: "Video calls may stutter and pages may feel slow."
            case .medium: "Fine for browsing and most video calls."
            case .high: "Great for video calls."
            }
        }
    }

    /// Bits per second.
    public var downloadBitsPerSecond: Double
    public var uploadBitsPerSecond: Double
    /// Round trips per minute under load; nil when the tool did not report it.
    public var rpm: Int?
    public var testedAt: Date

    public init(downloadBitsPerSecond: Double, uploadBitsPerSecond: Double, rpm: Int?, testedAt: Date) {
        self.downloadBitsPerSecond = downloadBitsPerSecond
        self.uploadBitsPerSecond = uploadBitsPerSecond
        self.rpm = rpm
        self.testedAt = testedAt
    }

    public var downloadMbps: Int { Int((downloadBitsPerSecond / 1_000_000).rounded()) }
    public var uploadMbps: Int { Int((uploadBitsPerSecond / 1_000_000).rounded()) }
    public var responsiveness: Responsiveness? { rpm.map(Responsiveness.init(rpm:)) }

    public static let toolPath = "/usr/bin/networkQuality"
    /// Machine-readable output, upload and download in parallel (the default, about 15 s).
    public static let arguments = ["-c"]

    /// Parses the JSON. Key names changed between macOS releases ("responsiveness" first, then
    /// separate download and upload responsiveness), so several are accepted.
    public static func parse(_ data: Data, testedAt: Date = Date()) -> SpeedTestResult? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? {
            switch json[key] {
            case let v as Double: v
            case let v as Int: Double(v)
            case let v as NSNumber: v.doubleValue
            case let v as String: Double(v)
            default: nil
            }
        }
        guard let down = number("dl_throughput"), let up = number("ul_throughput"), down > 0 || up > 0 else { return nil }
        let rpm: Double? = number("responsiveness")
            ?? number("rpm")
            ?? {
                let parts = [number("dl_responsiveness"), number("ul_responsiveness")].compactMap { $0 }
                return parts.isEmpty ? nil : parts.reduce(0, +) / Double(parts.count)
            }()
        return SpeedTestResult(downloadBitsPerSecond: down, uploadBitsPerSecond: up,
                               rpm: rpm.flatMap { $0 > 0 ? Int($0.rounded()) : nil }, testedAt: testedAt)
    }
}
