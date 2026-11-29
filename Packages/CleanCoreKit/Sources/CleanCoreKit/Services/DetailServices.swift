import Foundation

// Menu bar detail panels: readings that only matter while a panel is open, so each call is
// on demand. Implementations live in CleanMacKit/Devices/MacDetailServices.swift.

public enum LocationAccess: Sendable, Equatable {
    case notDetermined, denied, granted
}

public protocol DetailReadingService: Sendable {
    /// "Apple M5 Pro". nil when the kernel does not say.
    func chipName() -> String?
    /// Drive behind the startup volume. Runs `diskutil`, call off the main actor.
    func startupDrive() async -> DriveInfo?
    /// External drives, cards and disk images.
    func mountedVolumes() -> [MountedVolume]
    /// Unmounts and ejects. Throws with a message the panel can show.
    func eject(_ volume: MountedVolume) async throws
    /// Devices on USB and Thunderbolt ports. Runs `system_profiler`.
    func usbDevices() async -> [USBDevice]
    /// Per-process power from `top`, largest first. Takes about a second.
    func energy() async -> [EnergyReading]
    /// nil when the Mac has no Wi-Fi interface or Wi-Fi is off.
    func wifi() -> WiFiDetails?
    func addresses() -> NetworkAddresses
    func locationAccess() -> LocationAccess
    /// Asks macOS for Location Services access (needed to read the Wi-Fi name). When it was
    /// already denied this opens System Settings instead.
    @MainActor func requestLocationAccess()
    /// Contacts an outside service; only call when the user asks.
    func publicIP() async -> String?
    /// Runs `networkQuality`. Takes about 15 seconds.
    func speedTest() async -> SpeedTestResult?
}
