import Foundation

/// What an Xcode simulator is, read from the `device.plist` inside its folder in
/// `~/Library/Developer/CoreSimulator/Devices/`. The folders are named by UDID, which tells
/// the user nothing on its own.
public struct SimulatorDeviceInfo: Sendable, Equatable, Hashable {
    /// Rule that lists simulator folders (junk-rules.json).
    public static let ruleID = "xcode-simulator-devices"

    /// Name shown in Xcode, e.g. "iPhone 16 Pro".
    public let name: String
    /// Runtime identifier, e.g. "com.apple.CoreSimulator.SimRuntime.iOS-18-2".
    public let runtime: String?
    /// True when CoreSimulator recorded the device as booted.
    public let isBooted: Bool
    public let lastBooted: Date?

    public init(name: String, runtime: String? = nil, isBooted: Bool = false, lastBooted: Date? = nil) {
        self.name = name
        self.runtime = runtime
        self.isBooted = isBooted
        self.lastBooted = lastBooted
    }

    /// Parses `device.plist` (XML or binary). Returns nil when no name is present.
    public init?(plistData: Data) {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }
        guard let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        self.init(
            name: name,
            runtime: dict["runtime"] as? String,
            isBooted: SimulatorDeviceInfo.integer(dict["state"]) == SimulatorDeviceInfo.bootedState,
            lastBooted: dict["lastBootedAt"] as? Date
        )
    }

    /// CoreSimulator's `state` value for a booted device (1 is shut down).
    static let bootedState = 3

    /// Plist integers arrive as `Int` or as `NSNumber`, depending on the platform.
    private static func integer(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    /// "iOS 18.2" from "com.apple.CoreSimulator.SimRuntime.iOS-18-2". nil when the identifier
    /// does not have that shape.
    public var runtimeName: String? {
        guard let last = runtime?.split(separator: ".").last else { return nil }
        let parts = last.split(separator: "-")
        guard parts.count >= 2, parts.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        let system = parts[0] == "xrOS" ? "visionOS" : String(parts[0])
        return "\(system) \(parts.dropFirst().joined(separator: "."))"
    }

    /// "iPhone 16 Pro (iOS 18.2)", with ", booted" appended while the simulator runs.
    public var title: String {
        let base = runtimeName.map { "\(name) (\($0))" } ?? name
        return isBooted ? "\(base), booted" : base
    }
}
