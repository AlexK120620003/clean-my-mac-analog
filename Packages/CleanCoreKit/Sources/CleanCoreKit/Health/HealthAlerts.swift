import Foundation

public enum HealthAlertKind: String, CaseIterable, Codable, Sendable, Hashable {
    case lowDisk, memoryPressure, highCPU, newStartupItems, junkBuildup

    /// Settings label.
    public var title: String {
        switch self {
        case .lowDisk: "Low disk space"
        case .memoryPressure: "High memory pressure"
        case .highCPU: "CPU busy for a long time"
        case .newStartupItems: "New or broken startup items"
        case .junkBuildup: "Junk piling up"
        }
    }

    /// Minimum time between two notifications of the same kind, unless it gets worse.
    public var cooldown: TimeInterval {
        switch self {
        case .lowDisk: 12 * 3_600
        case .memoryPressure, .highCPU: 3 * 3_600
        case .newStartupItems: 24 * 3_600
        case .junkBuildup: 3 * 86_400
        }
    }
}

public struct HealthAlert: Sendable, Equatable, Identifiable {
    public enum Severity: Int, Sendable, Comparable {
        case info, warning, critical
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public let kind: HealthAlertKind
    public let severity: Severity
    public let title: String
    public let detail: String
    public var id: HealthAlertKind { kind }

    public init(kind: HealthAlertKind, severity: Severity, title: String, detail: String) {
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

/// Turns readings into the list of alerts that are true right now (menu bar "Alerts").
public enum HealthAlertRules {
    public static func active(_ inputs: HealthInputs, thresholds t: HealthThresholds = .standard) -> [HealthAlert] {
        var alerts: [HealthAlert] = []

        if let free = inputs.diskFreeBytes, let total = inputs.diskTotalBytes, total > 0 {
            let level = DiskLevel.of(freeBytes: free, totalBytes: total, thresholds: t)
            if level != .ok {
                let percent = Int((Double(free) / Double(total) * 100).rounded())
                alerts.append(HealthAlert(
                    kind: .lowDisk, severity: level == .critical ? .critical : .warning,
                    title: level == .critical ? "Startup disk almost full" : "Low disk space",
                    detail: "\(ByteFormat.string(free)) free, \(percent)% of the disk"))
            }
        }

        if let pressure = inputs.memoryPressure, pressure != .normal, inputs.pressureSustained >= t.pressureDuration {
            alerts.append(HealthAlert(
                kind: .memoryPressure, severity: pressure == .critical ? .critical : .warning,
                title: pressure == .critical ? "Critical memory pressure" : "High memory pressure",
                detail: "For \(DurationText.short(inputs.pressureSustained)). Quitting heavy apps helps."))
        }

        if inputs.cpuSustained >= t.cpuDuration {
            let load = inputs.cpuAverage.map { " at \(Int(($0 * 100).rounded()))%" } ?? ""
            alerts.append(HealthAlert(
                kind: .highCPU, severity: .warning, title: "CPU busy for a long time",
                detail: "Above \(Int(t.highCPU * 100))% for \(DurationText.short(inputs.cpuSustained))\(load)"))
        }

        if let scan = inputs.scan {
            if let s = scan.startup, s.newCount + s.brokenCount + s.suspiciousCount > 0 {
                var parts: [String] = []
                if s.newCount > 0 { parts.append("\(s.newCount) new") }
                if s.suspiciousCount > 0 { parts.append("\(s.suspiciousCount) unsigned") }
                if s.brokenCount > 0 { parts.append("\(s.brokenCount) broken") }
                alerts.append(HealthAlert(
                    kind: .newStartupItems, severity: s.suspiciousCount > 0 ? .warning : .info,
                    title: s.newCount > 0 ? "New startup item added" : "Startup items to review",
                    detail: parts.joined(separator: ", ") + " · " + DurationText.ago(scan.finishedAt, now: inputs.now)))
            }
            if let junk = scan.junk, junk.safeBytes >= t.junkBytes {
                alerts.append(HealthAlert(
                    kind: .junkBuildup, severity: .info,
                    title: "\(ByteFormat.string(junk.safeBytes)) of junk is safe to clean",
                    detail: "Found by Smart Scan " + DurationText.ago(scan.finishedAt, now: inputs.now)))
            }
        }

        return alerts.sorted { $0.severity > $1.severity }
    }
}

/// Decides which active alerts become a system notification: an alert is posted when it turns on,
/// or when it gets more severe, but never more often than its kind's cooldown. Persist
/// `lastNotified` so restarting the app does not repeat notifications.
public struct AlertGate: Sendable, Equatable {
    public private(set) var lastNotified: [HealthAlertKind: Date]
    private var previous: [HealthAlertKind: HealthAlert.Severity] = [:]

    public init(lastNotified: [HealthAlertKind: Date] = [:]) {
        self.lastNotified = lastNotified
    }

    public mutating func toNotify(_ active: [HealthAlert], enabled: Set<HealthAlertKind>, now: Date) -> [HealthAlert] {
        var result: [HealthAlert] = []
        for alert in active where enabled.contains(alert.kind) {
            let before = previous[alert.kind]
            let isNew = before == nil
            let isWorse = before.map { alert.severity > $0 } ?? false
            guard isNew || isWorse else { continue }
            if !isWorse, let last = lastNotified[alert.kind], now.timeIntervalSince(last) < alert.kind.cooldown { continue }
            lastNotified[alert.kind] = now
            result.append(alert)
        }
        previous = Dictionary(uniqueKeysWithValues: active.map { ($0.kind, $0.severity) })
        return result
    }

    // MARK: Persistence (UserDefaults keeps [String: Date])

    public var storable: [String: Date] {
        Dictionary(uniqueKeysWithValues: lastNotified.map { ($0.key.rawValue, $0.value) })
    }

    public init(storable: [String: Date]) {
        self.init(lastNotified: Dictionary(uniqueKeysWithValues: storable.compactMap { key, date in
            HealthAlertKind(rawValue: key).map { ($0, date) }
        }))
    }
}

/// "5 min", "2 h", "3 d" and "2 h ago" for alert details.
public enum DurationText {
    public static func short(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 90 { return "\(Int(s.rounded())) s" }
        if s < 90 * 60 { return "\(Int((s / 60).rounded())) min" }
        if s < 36 * 3_600 { return "\(Int((s / 3_600).rounded())) h" }
        return "\(Int((s / 86_400).rounded())) d"
    }

    public static func ago(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        return s < 60 ? "just now" : short(s) + " ago"
    }
}
