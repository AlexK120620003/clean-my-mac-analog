import Foundation

// MARK: - Privacy commands (WP8)

extension PrivilegedCommand {
    /// `networksetup -removepreferredwirelessnetwork <device> <ssid>`: the Mac forgets a Wi-Fi network.
    public static func removePreferredWirelessNetwork(device: String, ssid: String) throws -> PrivilegedCommand {
        guard WiFiNetworks.isValidDevice(device) else { throw PrivilegedCommandError.invalidArgument("not a network device: \(device)") }
        guard WiFiNetworks.isValidSSID(ssid) else { throw PrivilegedCommandError.invalidArgument("not a Wi-Fi network name") }
        return PrivilegedCommand(.networksetup, ["-removepreferredwirelessnetwork", device, ssid])
    }

    /// `tccutil reset <service> <bundle id>` as root, for decisions stored in the system TCC database.
    public static func resetPermission(service: String, bundleID: String) throws -> PrivilegedCommand {
        guard TCCPermissions.isValidServiceName(service) else { throw PrivilegedCommandError.invalidArgument("not a TCC service: \(service)") }
        guard TCCPermissions.isValidBundleID(bundleID) else { throw PrivilegedCommandError.invalidArgument("not a bundle identifier: \(bundleID)") }
        return PrivilegedCommand(.tccutil, ["reset", service, bundleID])
    }
}
