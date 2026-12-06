import AppKit
import CleanCoreKit
import Foundation

/// Full Disk Access probe. There is no API to ask for FDA, so we try to read a file that
/// TCC protects and send the user to System Settings when that fails.
public struct MacPermissionService: PermissionService {
    public init() {}

    /// Files readable only with Full Disk Access. The first one that exists decides.
    private var probes: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
            home.appendingPathComponent("Library/Safari/Bookmarks.plist"),
            home.appendingPathComponent("Library/Containers/com.apple.stocks"),
            URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db"),
        ]
    }

    public func fullDiskAccess() -> PermissionStatus {
        for probe in probes where FileManager.default.fileExists(atPath: probe.path) {
            let fd = open(probe.path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return .granted
            }
            if errno == EPERM || errno == EACCES { return .denied }
        }
        return .unknown
    }

    public func openFullDiskAccessSettings() {
        SystemSettings.open(.fullDiskAccess)
    }
}

/// Deep links into System Settings used across modules.
public enum SystemSettings {
    public enum Pane: String {
        case fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        case automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case privacy = "x-apple.systempreferences:com.apple.preference.security"
        case notifications = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case firewall = "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"
        case fileVault = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?FileVault"
        case gatekeeper = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Security"
        case softwareUpdate = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    }

    public static func open(_ pane: Pane) {
        if let url = URL(string: pane.rawValue) {
            NSWorkspace.shared.open(url)
        }
    }
}

public enum Finder {
    public static func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    public static func revealTrash() {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        NSWorkspace.shared.open(trash)
    }
}
