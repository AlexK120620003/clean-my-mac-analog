import AppKit
import CleanCoreKit
import CoreLocation
import CoreWLAN
import DiskArbitration
import Foundation
import SystemConfiguration

/// Readings behind the menu bar detail panels. Everything here is on demand: the panels call
/// it while they are open and never on a background timer.
public struct MacDetailServices: DetailReadingService {
    public init() {}

    public func chipName() -> String? {
        Sysctl.string("machdep.cpu.brand_string")?.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Disk

    public func startupDrive() async -> DriveInfo? {
        await Task.detached(priority: .utility) {
            let result = ToolRunner.run("/usr/sbin/diskutil", ["info", "-plist", "/"], timeout: 15)
            guard result.succeeded else { return nil }
            return DriveInfo.parse(plistData: Data(result.stdout.utf8))
        }.value
    }

    public func mountedVolumes() -> [MountedVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey,
                                      .volumeIsRootFileSystemKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url -> MountedVolume? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let ejectable = v.volumeIsEjectable ?? false
            guard MountedVolume.isUserVisible(path: url.path, isRoot: v.volumeIsRootFileSystem ?? false,
                                              isInternal: v.volumeIsInternal, isEjectable: ejectable,
                                              isRemovable: v.volumeIsRemovable ?? false) else { return nil }
            let kind: MountedVolume.Kind
            if v.volumeIsLocal == false {
                kind = .network
            } else if Self.deviceModel(of: url) == "Disk Image" {
                kind = .diskImage
            } else if v.volumeIsInternal == false || v.volumeIsRemovable == true {
                kind = .externalDrive
            } else {
                kind = .other
            }
            return MountedVolume(name: v.volumeName ?? url.lastPathComponent, path: url.path, kind: kind,
                                 totalBytes: Int64(v.volumeTotalCapacity ?? 0),
                                 availableBytes: Int64(v.volumeAvailableCapacity ?? 0),
                                 isEjectable: ejectable || v.volumeIsLocal == false)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func eject(_ volume: MountedVolume) async throws {
        let url = URL(fileURLWithPath: volume.path, isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        }.value
    }

    /// DiskArbitration's device model: "Disk Image" for mounted .dmg files.
    private static func deviceModel(of url: URL) -> String? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let description = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        return (description[kDADiskDescriptionDeviceModelKey as String] as? String)?.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Devices and processes

    public func usbDevices() async -> [USBDevice] {
        await Task.detached(priority: .utility) {
            for type in USBProfileParser.dataTypes {
                let result = ToolRunner.run("/usr/sbin/system_profiler", [type, "-json"], timeout: 20)
                guard result.succeeded else { continue }
                let devices = USBProfileParser.parse(Data(result.stdout.utf8))
                if !devices.isEmpty { return devices }
            }
            return []
        }.value
    }

    public func energy() async -> [EnergyReading] {
        await Task.detached(priority: .utility) {
            let result = ToolRunner.run("/usr/bin/top", TopPowerParser.arguments, timeout: 10)
            guard result.succeeded else { return [] }
            return TopPowerParser.parse(result.stdout)
        }.value
    }

    // MARK: Network

    public func wifi() -> WiFiDetails? {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn(),
              let channel = interface.wlanChannel() else { return nil }
        let band: String? = switch channel.channelBand {
        case .band2GHz: "2.4 GHz"
        case .band5GHz: "5 GHz"
        case .band6GHz: "6 GHz"
        default: nil
        }
        let rate = interface.transmitRate()
        return WiFiDetails(ssid: interface.ssid(), security: Self.security(interface.security().rawValue), band: band,
                           rssi: interface.rssiValue() == 0 ? nil : interface.rssiValue(),
                           transmitRate: rate > 0 ? rate : nil)
    }

    /// CWSecurity raw values (CoreWLAN/CoreWLANTypes.h), matched by number so renamed Swift
    /// case names across SDKs cannot break the build.
    static func security(_ raw: Int) -> WiFiDetails.Security? {
        switch raw {
        case 0: .open
        case 1, 6: .wep
        case 2, 3: .wpaPersonal
        case 4, 5: .wpa2Personal
        case 7, 8: .wpaEnterprise
        case 9, 10: .wpa2Enterprise
        case 11, 13: .wpa3Personal
        case 12: .wpa3Enterprise
        case 14, 15: .other   // OWE ("Enhanced Open") is encrypted
        default: nil
        }
    }

    public func addresses() -> NetworkAddresses {
        var router: String?
        if let store = SCDynamicStoreCreate(nil, "CleanAnalog" as CFString, nil, nil),
           let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] {
            router = value["Router"] as? String
        }
        let local = NetworkSampler.primaryInterfaceName().flatMap(NetworkSampler.ipv4Address(of:))
        return NetworkAddresses(localIPv4: local, router: router)
    }

    public func locationAccess() -> LocationAccess {
        switch CLLocationManager().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        default: .granted
        }
    }

    @MainActor public func requestLocationAccess() {
        if LocationPrompt.manager.authorizationStatus == .notDetermined {
            LocationPrompt.manager.requestWhenInUseAuthorization()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    public func publicIP() async -> String? {
        guard let url = URL(string: "https://api.ipify.org") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("CleanAnalog", forHTTPHeaderField: "User-Agent")
        guard let reply = try? await URLSession.shared.data(for: request),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: reply.0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 45,
              text.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        return text
    }

    public func speedTest() async -> SpeedTestResult? {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.isExecutableFile(atPath: SpeedTestResult.toolPath) else { return nil }
            let result = ToolRunner.run(SpeedTestResult.toolPath, SpeedTestResult.arguments, timeout: 90)
            guard result.succeeded else { return nil }
            return SpeedTestResult.parse(Data(result.stdout.utf8))
        }.value
    }
}

/// Keeps the manager alive while macOS shows its permission prompt.
@MainActor
private enum LocationPrompt {
    static let manager = CLLocationManager()
}
