import CleanCoreKit
import Foundation
import IOKit
import IOKit.ps

/// Battery readings from three sources, all readable without privileges:
/// the IOPowerSources API (charge, power source, time estimates, health condition),
/// the `AppleSmartBattery` registry entry (cycles, capacities, adapter) and the SMC
/// (pack temperature, which recent macOS no longer publishes in the registry).
public struct MacPowerService: PowerService {
    public init() {}

    public func battery() -> BatteryStatus? {
        BatteryStatus.parse(registry: Self.registry(), powerSource: Self.internalPowerSource(),
                            sensorTemperature: SMC.batteryTemperature())
    }

    /// Properties of the `AppleSmartBattery` service, nil on Macs without one.
    static func registry() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() as? [String: Any] else { return nil }
        return dictionary
    }

    /// The IOPowerSources description of the internal battery.
    static func internalPowerSource() -> [String: Any]? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any]
            else { continue }
            if description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType { return description }
        }
        return nil
    }
}

/// Minimal read-only client for the System Management Controller, enough for temperature
/// keys. The struct layout matches `SMCParamStruct` used by AppleSMC (80 bytes).
enum SMC {
    /// Average of the battery pack sensors (`TB0T`...`TB3T`), nil if none can be read.
    static func batteryTemperature() -> Double? {
        guard let connection = Connection() else { return nil }
        let values = ["TB0T", "TB1T", "TB2T", "TB3T"].compactMap { connection.readTemperature($0) }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    final class Connection {
        private var connection: io_connect_t = 0

        init?() {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            guard IOServiceOpen(service, MachTask.current, 0, &connection) == KERN_SUCCESS else { return nil }
        }

        deinit { IOServiceClose(connection) }

        // Offsets inside SMCParamStruct.
        private enum Offset {
            static let key = 0
            static let dataSize = 28
            static let dataType = 32
            static let result = 40
            static let command = 42
            static let bytes = 48
        }
        private static let size = 80
        private static let handleEvent: UInt32 = 2
        private static let readKeyInfo: UInt8 = 9
        private static let readBytes: UInt8 = 5

        /// Reads a temperature key in °C. Handles the `flt ` type (Apple Silicon) and
        /// `sp78` (Intel fixed point).
        func readTemperature(_ key: String) -> Double? {
            let code = Self.fourCC(key)
            var request = [UInt8](repeating: 0, count: Self.size)
            Self.put(&request, Offset.key, code)
            request[Offset.command] = Self.readKeyInfo
            guard let info = call(request), info[Offset.result] == 0 else { return nil }
            let dataSize = Self.get(info, Offset.dataSize)
            let dataType = Self.get(info, Offset.dataType)
            guard dataSize > 0, dataSize <= 32 else { return nil }

            request = [UInt8](repeating: 0, count: Self.size)
            Self.put(&request, Offset.key, code)
            Self.put(&request, Offset.dataSize, dataSize)
            request[Offset.command] = Self.readBytes
            guard let reply = call(request), reply[Offset.result] == 0 else { return nil }
            let bytes = Array(reply[Offset.bytes..<(Offset.bytes + Int(dataSize))])

            switch (dataType, dataSize) {
            case (Self.fourCC("flt "), 4):
                let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
                let value = Double(Float(bitPattern: bits))
                return value.isFinite && value > 0 ? value : nil
            case (Self.fourCC("sp78"), 2):
                let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
                let value = Double(raw) / 256
                return value > 0 ? value : nil
            default:
                return nil
            }
        }

        private func call(_ input: [UInt8]) -> [UInt8]? {
            var output = [UInt8](repeating: 0, count: Self.size)
            var outputSize = Self.size
            let result = input.withUnsafeBytes { inPtr in
                output.withUnsafeMutableBytes { outPtr in
                    IOConnectCallStructMethod(connection, Self.handleEvent, inPtr.baseAddress, Self.size,
                                              outPtr.baseAddress, &outputSize)
                }
            }
            return result == KERN_SUCCESS ? output : nil
        }

        static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

        private static func put(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
            for i in 0..<4 { buffer[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) }
        }

        private static func get(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(buffer[offset + $1]) << (8 * UInt32($1)) }
        }
    }
}
