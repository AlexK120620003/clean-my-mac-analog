import Foundation

/// What a local iPhone/iPad backup is, read from the `Info.plist` inside the backup folder.
/// Backup folders are named by device UDID, which tells the user nothing on its own.
public struct IOSBackupInfo: Sendable, Equatable, Hashable {
    public let deviceName: String
    /// Model identifier, e.g. "iPhone16,1".
    public let productType: String?
    /// OS version at backup time, e.g. "18.2".
    public let productVersion: String?
    public let lastBackupDate: Date?

    public init(deviceName: String, productType: String? = nil, productVersion: String? = nil, lastBackupDate: Date? = nil) {
        self.deviceName = deviceName
        self.productType = productType
        self.productVersion = productVersion
        self.lastBackupDate = lastBackupDate
    }

    /// Parses the backup's `Info.plist` (XML or binary). Returns nil when no name is present.
    public init?(plistData: Data) {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = plist as? [String: Any] else { return nil }
        let name = (dict["Device Name"] as? String) ?? (dict["Display Name"] as? String)
        guard let deviceName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !deviceName.isEmpty else { return nil }
        self.init(
            deviceName: deviceName,
            productType: dict["Product Type"] as? String,
            productVersion: dict["Product Version"] as? String,
            lastBackupDate: dict["Last Backup Date"] as? Date
        )
    }

    /// "Alex's iPhone (iOS 18.2)". iPads report "iPadOS" only from 13 on, so the OS name
    /// is derived from the model identifier.
    public var title: String {
        guard let version = productVersion, !version.isEmpty else { return deviceName }
        return "\(deviceName) (\(osName) \(version))"
    }

    private var osName: String {
        guard let type = productType else { return "iOS" }
        if type.hasPrefix("iPad") { return "iPadOS" }
        if type.hasPrefix("Watch") { return "watchOS" }
        return "iOS"
    }
}

/// Extra, per-item details for the System Junk screen that need to read file contents.
/// The macOS implementation lives in CleanMacKit (`MacJunkDetails`).
public protocol JunkDetailsProvider: Sendable {
    /// Info for a backup folder in `~/Library/Application Support/MobileSync/Backup/`.
    func backupInfo(at backupFolder: URL) -> IOSBackupInfo?
    /// Info for a simulator folder in `~/Library/Developer/CoreSimulator/Devices/`.
    func simulatorInfo(at deviceFolder: URL) -> SimulatorDeviceInfo?
}

/// Fixed answers, for demo mode and tests.
public struct StaticJunkDetails: JunkDetailsProvider {
    public let backups: [String: IOSBackupInfo]
    public let simulators: [String: SimulatorDeviceInfo]

    public init(backups: [String: IOSBackupInfo] = [:], simulators: [String: SimulatorDeviceInfo] = [:]) {
        self.backups = backups
        self.simulators = simulators
    }

    public func backupInfo(at backupFolder: URL) -> IOSBackupInfo? {
        backups[backupFolder.path]
    }

    public func simulatorInfo(at deviceFolder: URL) -> SimulatorDeviceInfo? {
        simulators[deviceFolder.path]
    }
}
