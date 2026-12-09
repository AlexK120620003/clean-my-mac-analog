import CleanCoreKit
import Foundation

/// Reads item details for System Junk from the real disk. Read-only.
public struct MacJunkDetails: JunkDetailsProvider {
    public init() {}

    public func backupInfo(at backupFolder: URL) -> IOSBackupInfo? {
        // Needs Full Disk Access; without it the read fails and the UI shows the folder name.
        let plist = backupFolder.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist, options: [.mappedIfSafe]) else { return nil }
        return IOSBackupInfo(plistData: data)
    }

    public func simulatorInfo(at deviceFolder: URL) -> SimulatorDeviceInfo? {
        let plist = deviceFolder.appendingPathComponent("device.plist")
        guard let data = try? Data(contentsOf: plist, options: [.mappedIfSafe]) else { return nil }
        return SimulatorDeviceInfo(plistData: data)
    }
}
