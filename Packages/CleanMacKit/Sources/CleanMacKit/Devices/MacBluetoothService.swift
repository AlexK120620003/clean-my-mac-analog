import CleanCoreKit
import Foundation

/// Paired Bluetooth devices with battery levels (AirPods, Magic and third-party mice and
/// keyboards) from `system_profiler SPBluetoothDataType -json`, the same data as
/// System Information. Takes well under a second; call it on demand, not on a timer.
public struct MacBluetoothService: BluetoothService {
    public init() {}

    public func devices() async -> [BluetoothDevice] {
        await Task.detached(priority: .utility) {
            let result = ToolRunner.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], timeout: 20)
            guard result.succeeded else { return [] }
            return BluetoothProfileParser.parse(Data(result.stdout.utf8))
        }.value
    }
}

extension DeviceServices {
    public static func live() -> DeviceServices {
        DeviceServices(power: MacPowerService(), network: MacNetworkStats(), bluetooth: MacBluetoothService())
    }
}
