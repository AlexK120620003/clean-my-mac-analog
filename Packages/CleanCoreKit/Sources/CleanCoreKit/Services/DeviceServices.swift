import Foundation

// WP12 service contracts: battery, network throughput and Bluetooth devices.
// Implementations live in CleanMacKit/Devices.

public protocol PowerService: Sendable {
    /// Current battery reading; nil on Macs without a battery. Cheap, safe to call every few seconds.
    func battery() -> BatteryStatus?
}

public protocol NetworkStatsService: Sendable {
    /// Samples every `interval` until the consumer stops iterating. Sampling runs off the main actor.
    func snapshots(interval: Duration) -> AsyncStream<NetworkSnapshot>
}

public protocol BluetoothService: Sendable {
    /// Paired devices, connected first. Runs `system_profiler`, so call it off the main actor.
    func devices() async -> [BluetoothDevice]
}

/// WP12 services grouped for `AppEnvironment`.
public struct DeviceServices: Sendable {
    public let power: PowerService
    public let network: NetworkStatsService
    public let bluetooth: BluetoothService

    public init(power: PowerService, network: NetworkStatsService, bluetooth: BluetoothService) {
        self.power = power
        self.network = network
        self.bluetooth = bluetooth
    }
}
