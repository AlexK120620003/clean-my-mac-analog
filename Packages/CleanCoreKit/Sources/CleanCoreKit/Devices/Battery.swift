import Foundation

/// One reading of the internal battery (WP12). Built from the `AppleSmartBattery` registry
/// entry plus the IOPowerSources description, both passed in as plain dictionaries so the
/// parsing is testable on Linux.
public struct BatteryStatus: Sendable, Equatable {
    public enum PowerState: String, Sendable, Equatable {
        /// Running on battery.
        case battery
        case charging
        /// Adapter connected but the battery is held below full (Optimized Charging, a charge
        /// limit, or the battery is too warm).
        case pluggedNotCharging
        /// Adapter connected and the battery is full.
        case charged
    }

    public enum Condition: Sendable, Equatable {
        case normal
        /// macOS says the battery needs service. The text is what macOS reports
        /// ("Service Recommended", "Check Battery", ...).
        case serviceRecommended(String)
    }

    /// 0...100, what the menu bar shows.
    public var chargePercent: Int
    public var state: PowerState
    /// macOS estimate; nil while it is still calculating or when it does not apply.
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    public var cycleCount: Int?
    /// Cycles the battery is rated for (1000 on current MacBooks).
    public var designCycleCount: Int?
    /// Full charge capacity against design capacity, capped at 100 like System Settings.
    public var healthPercent: Int?
    public var fullChargeCapacityMAh: Int?
    public var designCapacityMAh: Int?
    /// Pack temperature in degrees Celsius.
    public var temperatureCelsius: Double?
    public var condition: Condition
    /// Rated power of the connected adapter.
    public var adapterWatts: Int?
    public var lowPowerMode: Bool

    public init(chargePercent: Int, state: PowerState, minutesToEmpty: Int? = nil, minutesToFull: Int? = nil,
                cycleCount: Int? = nil, designCycleCount: Int? = nil, healthPercent: Int? = nil,
                fullChargeCapacityMAh: Int? = nil, designCapacityMAh: Int? = nil, temperatureCelsius: Double? = nil,
                condition: Condition = .normal, adapterWatts: Int? = nil, lowPowerMode: Bool = false) {
        self.chargePercent = chargePercent
        self.state = state
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.healthPercent = healthPercent
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.temperatureCelsius = temperatureCelsius
        self.condition = condition
        self.adapterWatts = adapterWatts
        self.lowPowerMode = lowPowerMode
    }

    public var isOnBattery: Bool { state == .battery }

    /// "On battery · 5:40 left", "Charging · 0:45 to full", "Plugged in · not charging".
    public var statusLine: String {
        switch state {
        case .battery: minutesToEmpty.map { "On battery · \(Self.clock($0)) left" } ?? "On battery"
        case .charging: minutesToFull.map { "Charging · \(Self.clock($0)) to full" } ?? "Charging"
        case .pluggedNotCharging: "Plugged in · not charging"
        case .charged: "Fully charged"
        }
    }

    public var conditionTitle: String {
        switch condition {
        case .normal: "Normal"
        case let .serviceRecommended(text): text
        }
    }

    /// 340 -> "5:40".
    public static func clock(_ minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    // MARK: Parsing

    /// Builds a status from the raw dictionaries.
    /// - Parameters:
    ///   - registry: properties of the `AppleSmartBattery` IORegistry entry. On Apple Silicon
    ///     with recent macOS the capacities live only in its `BatteryData` sub-dictionary.
    ///   - powerSource: the `IOPSGetPowerSourceDescription` dictionary of the internal battery.
    ///   - sensorTemperature: battery temperature from the SMC, preferred when present because
    ///     recent macOS no longer publishes `Temperature` in the registry.
    /// - Returns: nil when neither source says a battery is installed (desktop Macs).
    public static func parse(registry: [String: Any]?, powerSource: [String: Any]?, sensorTemperature: Double? = nil) -> BatteryStatus? {
        let reg = registry ?? [:]
        let ps = powerSource ?? [:]
        let data = reg["BatteryData"] as? [String: Any] ?? [:]
        let installed = Loose.bool(reg["BatteryInstalled"]) ?? (registry != nil)
        let present = Loose.bool(ps[PSKey.isPresent]) ?? (powerSource != nil)
        guard installed || present, registry != nil || powerSource != nil else { return nil }

        // Charge. IOPS reports Current/Max Capacity as a percentage pair on every Mac.
        let charge: Int
        if let current = Loose.int(ps[PSKey.currentCapacity]), let max = Loose.int(ps[PSKey.maxCapacity]), max > 0 {
            charge = percent(current, of: max)
        } else if let current = Loose.int(reg["CurrentCapacity"]), let max = Loose.int(reg["MaxCapacity"]), max > 0 {
            charge = percent(current, of: max)
        } else {
            charge = 0
        }

        // State.
        let onAC: Bool = {
            if let source = ps[PSKey.powerSourceState] as? String { return source == PSKey.acPower }
            return Loose.bool(reg["ExternalConnected"]) ?? false
        }()
        let charging = Loose.bool(ps[PSKey.isCharging]) ?? Loose.bool(reg["IsCharging"]) ?? false
        let charged = Loose.bool(ps[PSKey.isCharged]) ?? Loose.bool(reg["FullyCharged"]) ?? false
        let state: PowerState
        if !onAC {
            state = .battery
        } else if charging {
            state = .charging
        } else if charged || charge >= 100 {
            state = .charged
        } else {
            state = .pluggedNotCharging
        }

        // Time estimates: IOPS uses -1 for "calculating", the registry 65535.
        func minutes(_ value: Any?) -> Int? {
            guard let m = Loose.int(value), m > 0, m < 65535 else { return nil }
            return m
        }
        let toEmpty = state == .battery ? (minutes(ps[PSKey.timeToEmpty]) ?? minutes(reg["AvgTimeToEmpty"])) : nil
        let toFull = state == .charging ? (minutes(ps[PSKey.timeToFull]) ?? minutes(reg["AvgTimeToFull"])) : nil

        // Health. Apple Silicon: MaxCapacity is 100 (a percentage) and the mAh figures are the
        // AppleRaw* keys. Intel: MaxCapacity itself is in mAh.
        func capacity(_ key: String) -> Int? { Loose.int(reg[key]) ?? Loose.int(data[key]) }
        let design = capacity("DesignCapacity").flatMap { $0 > 0 ? $0 : nil }
        var full = capacity("AppleRawMaxCapacity")
        if full == nil, let max = Loose.int(reg["MaxCapacity"]), max > 100 { full = max }
        if full == nil { full = capacity("FullChargeCapacity") }
        let health: Int? = {
            guard let full, let design, full > 0 else { return nil }
            return min(100, percent(full, of: design))
        }()

        // Temperature: SMC sensor, else the registry value in hundredths of a degree.
        var temperature = sensorTemperature.flatMap { plausibleTemperature($0) }
        if temperature == nil {
            for key in ["Temperature", "VirtualTemperature"] {
                if let raw = Loose.int(reg[key]) ?? Loose.int(data[key]), let t = plausibleTemperature(Double(raw) / 100) {
                    temperature = t
                    break
                }
            }
        }

        // Condition.
        var condition = Condition.normal
        if let text = ps[PSKey.healthCondition] as? String, !text.isEmpty {
            condition = .serviceRecommended(text)
        } else if let health = ps[PSKey.health] as? String, health != "Good", !health.isEmpty {
            condition = .serviceRecommended(health == "Poor" || health == "Fair" ? "Service Recommended" : health)
        } else if let failure = Loose.int(reg["PermanentFailureStatus"]), failure != 0 {
            condition = .serviceRecommended("Service Recommended")
        }

        let adapter = (reg["AdapterDetails"] as? [String: Any]).flatMap { Loose.int($0["Watts"]) }.flatMap { $0 > 0 ? $0 : nil }

        return BatteryStatus(
            chargePercent: charge,
            state: state,
            minutesToEmpty: toEmpty,
            minutesToFull: toFull,
            cycleCount: Loose.int(reg["CycleCount"]) ?? Loose.int(data["CycleCount"]),
            designCycleCount: Loose.int(reg["DesignCycleCount9C"]) ?? Loose.int(ps["DesignCycleCount"]),
            healthPercent: health,
            fullChargeCapacityMAh: full,
            designCapacityMAh: design,
            temperatureCelsius: temperature,
            condition: condition,
            adapterWatts: onAC ? adapter : nil,
            lowPowerMode: Loose.bool(ps[PSKey.lowPowerMode]) ?? false
        )
    }

    /// Keys of the IOPowerSources description (`IOPSKeys.h`), spelled out so this compiles on Linux.
    enum PSKey {
        static let isPresent = "Is Present"
        static let currentCapacity = "Current Capacity"
        static let maxCapacity = "Max Capacity"
        static let powerSourceState = "Power Source State"
        static let acPower = "AC Power"
        static let isCharging = "Is Charging"
        static let isCharged = "Is Charged"
        static let timeToEmpty = "Time to Empty"
        static let timeToFull = "Time to Full Charge"
        static let health = "BatteryHealth"
        static let healthCondition = "BatteryHealthCondition"
        static let lowPowerMode = "LPM Active"
    }

    private static func percent(_ value: Int, of total: Int) -> Int {
        Int((Double(value) * 100 / Double(total)).rounded())
    }

    private static func plausibleTemperature(_ celsius: Double) -> Double? {
        (celsius > -20 && celsius < 100) ? celsius : nil
    }
}

/// Loose value decoding: IOKit hands back NSNumber, tests pass plain Swift values.
enum Loose {
    static func int(_ value: Any?) -> Int? {
        switch value {
        case let v as Int: v
        case let v as Int64: Int(clamping: v)
        case let v as UInt64: Int(truncatingIfNeeded: v)  // signed values stored as UInt64 (Amperage)
        case let v as Int32: Int(v)
        case let v as UInt32: Int(v)
        case let v as Double: v.isFinite ? Int(exactly: v.rounded()) : nil
        case let v as NSNumber: v.intValue
        case let v as Bool: v ? 1 : 0
        case let v as String: Int(v)
        default: nil
        }
    }

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let v as Bool: v
        case let v as Int: v != 0
        case let v as NSNumber: v.boolValue
        default: nil
        }
    }
}
