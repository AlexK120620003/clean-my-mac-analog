import Foundation

/// A paired Bluetooth device as `system_profiler SPBluetoothDataType -json` describes it.
/// Addresses and serial numbers are deliberately not kept.
public struct BluetoothDevice: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case headphones, keyboard, mouse, trackpad, gamepad, speaker, phone, watch, other
    }

    public var name: String
    public var kind: Kind
    public var isConnected: Bool
    /// 0...100 per part. Most devices only have `main`; AirPods report left, right and case.
    public var batteryMain: Int?
    public var batteryLeft: Int?
    public var batteryRight: Int?
    public var batteryCase: Int?

    public init(name: String, kind: Kind, isConnected: Bool, batteryMain: Int? = nil, batteryLeft: Int? = nil,
                batteryRight: Int? = nil, batteryCase: Int? = nil) {
        self.name = name
        self.kind = kind
        self.isConnected = isConnected
        self.batteryMain = batteryMain
        self.batteryLeft = batteryLeft
        self.batteryRight = batteryRight
        self.batteryCase = batteryCase
    }

    public var id: String { "\(name)|\(isConnected)" }

    /// The lowest reading, for a single "needs charging" indicator.
    public var lowestBattery: Int? {
        [batteryMain, batteryLeft, batteryRight].compactMap { $0 }.min()
    }

    /// "L 80% · R 75% · Case 40%" or "100%"; nil when the device reports no battery.
    public var batterySummary: String? {
        var parts: [String] = []
        if let batteryMain { parts.append("\(batteryMain)%") }
        if let batteryLeft { parts.append("L \(batteryLeft)%") }
        if let batteryRight { parts.append("R \(batteryRight)%") }
        if let batteryCase { parts.append("Case \(batteryCase)%") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum BluetoothProfileParser {
    /// Parses the JSON of `system_profiler SPBluetoothDataType -json`. Connected devices come
    /// first, each group in the order macOS lists them.
    public static func parse(_ data: Data) -> [BluetoothDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var connected: [BluetoothDevice] = []
        var other: [BluetoothDevice] = []
        for controller in controllers {
            connected += devices(controller["device_connected"], connected: true)
            other += devices(controller["device_not_connected"], connected: false)
        }
        return connected + other
    }

    /// Each group is an array of single-key dictionaries: `[{"Device name": {...}}]`.
    private static func devices(_ group: Any?, connected: Bool) -> [BluetoothDevice] {
        guard let entries = group as? [[String: Any]] else { return [] }
        return entries.flatMap { entry in
            entry.compactMap { name, value -> BluetoothDevice? in
                let info = value as? [String: Any] ?? [:]
                return BluetoothDevice(
                    name: name.replacingOccurrences(of: "\u{00A0}", with: " "),
                    kind: kind(minorType: info["device_minorType"] as? String, name: name),
                    isConnected: connected,
                    batteryMain: percent(info["device_batteryLevelMain"] ?? info["device_batteryLevel"]),
                    batteryLeft: percent(info["device_batteryLevelLeft"]),
                    batteryRight: percent(info["device_batteryLevelRight"]),
                    batteryCase: percent(info["device_batteryLevelCase"])
                )
            }
        }
    }

    /// "85%" -> 85.
    static func percent(_ value: Any?) -> Int? {
        guard let text = value as? String else { return Loose.int(value) }
        let digits = text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let n = Int(digits), (0...100).contains(n) else { return nil }
        return n
    }

    static func kind(minorType: String?, name: String) -> BluetoothDevice.Kind {
        switch minorType?.lowercased() {
        case "headphones", "headset", "hands-free device": return .headphones
        case "keyboard": return .keyboard
        case "mouse": return .mouse
        case "trackpad": return .trackpad
        case "gamepad", "joystick": return .gamepad
        case "speaker", "loudspeaker", "portable audio": return .speaker
        case "smartphone", "phone", "cellular": return .phone
        case "wristwatch", "watch": return .watch
        default: break
        }
        let lower = name.lowercased()
        if lower.contains("iphone") { return .phone }
        if lower.contains("watch") { return .watch }
        if lower.contains("airpods") || lower.contains("beats") { return .headphones }
        return .other
    }
}
