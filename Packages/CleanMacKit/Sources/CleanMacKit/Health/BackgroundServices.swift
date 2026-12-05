import Foundation
import ServiceManagement
import UserNotifications

/// State of a login item or launch agent registered through `SMAppService` (WP11).
public enum BackgroundServiceStatus: Sendable, Equatable {
    case off
    case on
    /// Registered, but the user has to allow it in System Settings > General > Login Items.
    case needsApproval
    /// The plist is missing from the app bundle (for example `swift run` without a bundle).
    case unavailable

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .on
        case .requiresApproval: self = .needsApproval
        case .notFound: self = .unavailable
        case .notRegistered: self = .off
        @unknown default: self = .off
        }
    }
}

/// "Launch at login" (the app itself) and the scheduled cleanup agent.
///
/// The agent's plist ships inside the app at `Contents/Library/LaunchAgents/<label>.plist`
/// (`App/LaunchAgents`, copied by scripts/build-app.sh and by the XcodeGen project). It starts
/// `CleanAnalog --scheduled-cleanup` every hour; that process decides whether a run is due.
public enum BackgroundServices {
    public static let cleanupAgentLabel = "dev.alex.CleanAnalog.cleanup"
    public static let cleanupArgument = "--scheduled-cleanup"

    private static var agent: SMAppService { .agent(plistName: cleanupAgentLabel + ".plist") }

    /// SMAppService only works from a real .app bundle.
    public static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    public static var launchAtLogin: BackgroundServiceStatus {
        guard isBundled else { return .unavailable }
        return registrable(SMAppService.mainApp.status)
    }

    /// Inside a bundle that has the service, macOS reports `.notFound` until the first `register()`
    /// (seen for `mainApp` on macOS 14+), so treat it as "off" there instead of disabling the switch.
    static func registrable(_ status: SMAppService.Status) -> BackgroundServiceStatus {
        status == .notFound ? .off : BackgroundServiceStatus(status)
    }

    public static func setLaunchAtLogin(_ on: Bool) throws {
        guard isBundled else { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    public static var cleanupAgent: BackgroundServiceStatus {
        guard isBundled else { return .unavailable }
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/\(cleanupAgentLabel).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return .unavailable }
        return registrable(agent.status)
    }

    public static func setCleanupAgent(_ on: Bool) throws {
        guard cleanupAgent != .unavailable else { return }
        if on { try agent.register() } else { try agent.unregister() }
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// macOS notifications for alerts and the scheduled cleanup. Does nothing outside an .app bundle,
/// where `UNUserNotificationCenter` would crash.
public enum SystemNotifications {
    /// userInfo key holding the screen to open when the notification is clicked.
    public static let screenKey = "screen"

    public static var isAvailable: Bool { BackgroundServices.isBundled && Bundle.main.bundleIdentifier != nil }

    /// Asks once; later calls return the stored answer without a prompt.
    @discardableResult
    public static func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    public static func isAuthorized() async -> Bool {
        guard isAvailable else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    /// Posts right away. The same `id` replaces an earlier notification instead of stacking.
    public static func post(id: String, title: String, body: String, screen: String?) async {
        guard isAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let screen { content.userInfo = [screenKey: screen] }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

/// Size of the user's Trash for the menu bar. nil when it cannot be read (no Full Disk Access).
public enum TrashSize {
    public static func bytes(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int64? {
        let trash = home.appendingPathComponent(".Trash")
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) != nil else { return nil }
        guard let walker = FileManager.default.enumerator(at: trash, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return nil }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
