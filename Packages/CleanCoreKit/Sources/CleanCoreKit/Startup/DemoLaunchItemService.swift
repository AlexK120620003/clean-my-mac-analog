import Foundation

/// Startup items from the design brief for demo mode (Settings > Advanced > Demo data).
/// Toggles change in-memory state only; nothing on the Mac is touched.
public final class DemoLaunchItemService: LaunchItemService, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [StartupItem]

    public init(home: String = "/Users/demo") {
        items = DemoLaunchItemService.sample(home: home)
    }

    public func readBackgroundTasks(admin: Bool) async -> BTMDumpResult {
        BTMDumpResult(status: .loaded(recordCount: 2), records: [])
    }

    public func scan(btm: [BTMRecord]) async -> [StartupItem] {
        lock.withLock { items }
    }

    public func setEnabled(_ enabled: Bool, item: StartupItem) async throws {
        guard item.canToggle else { throw StartupItemError.notToggleable("Managed in System Settings") }
        lock.withLock {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].isEnabled = enabled
            }
        }
    }

    public func unload(_ item: StartupItem) async throws {}

    static func sample(home: String) -> [StartupItem] {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path.replacingOccurrences(of: "~", with: home)) }
        let notarized = { (dev: String, team: String) in SignatureInfo(signature: .notarized, developer: dev, teamID: team) }
        return [
            StartupItem(name: "Docker Desktop", label: "com.docker.docker", kind: .loginItem,
                        executableURL: url("/Applications/Docker.app"), schedule: .atLogin, allowedInBackground: true,
                        executableState: .present, signature: notarized("Docker Inc", "9BNSXJN65R"), developer: "Docker Inc",
                        bundleIdentifier: "com.docker.docker", appURL: url("/Applications/Docker.app")),
            StartupItem(name: "Telegram", label: "ru.keepcoder.Telegram", kind: .loginItem,
                        executableURL: url("/Applications/Telegram.app"), schedule: .atLogin, allowedInBackground: true,
                        executableState: .present, signature: notarized("Telegram FZ-LLC", "6N38VWS5BX"), developer: "Telegram FZ-LLC",
                        bundleIdentifier: "ru.keepcoder.Telegram", appURL: url("/Applications/Telegram.app")),
            StartupItem(name: "Google Updater", label: "com.google.GoogleUpdater.wake", kind: .userAgent,
                        plistURL: url("~/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist"),
                        executableURL: url("~/Library/Application Support/Google/GoogleUpdater/Current/GoogleUpdater.app/Contents/MacOS/GoogleUpdater"),
                        arguments: ["--wake-all"], schedule: .interval(3600), allowedInBackground: true, executableState: .present,
                        signature: SignatureInfo(signature: .developerID, developer: "Google LLC", teamID: "EQHXZ8M8AV"), developer: "Google LLC"),
            StartupItem(name: "com.example.updater", label: "com.example.updater", kind: .userAgent,
                        plistURL: url("~/Library/LaunchAgents/com.example.updater.plist"),
                        executableURL: url("~/Library/Application Support/ExampleUpdater/updater"),
                        arguments: ["--daemon"], schedule: .always, executableState: .missing,
                        signature: SignatureInfo(signature: .unsigned)),
            StartupItem(name: "Figma Agent", label: "com.figma.agent", kind: .userAgent,
                        plistURL: url("~/Library/LaunchAgents/com.figma.agent.plist"),
                        executableURL: url("~/Library/Application Support/Figma/FigmaAgent.app/Contents/MacOS/figma_agent"),
                        schedule: .atLoad, isEnabled: false, allowedInBackground: true, executableState: .present,
                        signature: notarized("Figma, Inc.", "T8RA8NE3B7"), developer: "Figma, Inc.",
                        appURL: url("~/Library/Application Support/Figma/FigmaAgent.app")),
            StartupItem(name: "com.docker.vmnetd", label: "com.docker.vmnetd", kind: .daemon,
                        plistURL: url("/Library/LaunchDaemons/com.docker.vmnetd.plist"),
                        executableURL: url("/Library/PrivilegedHelperTools/com.docker.vmnetd"),
                        schedule: .always, allowedInBackground: true, executableState: .present,
                        signature: notarized("Docker Inc", "9BNSXJN65R"), developer: "Docker Inc"),
            StartupItem(name: "com.parallels.desktop.launchdaemon", label: "com.parallels.desktop.launchdaemon", kind: .daemon,
                        plistURL: url("/Library/LaunchDaemons/com.parallels.desktop.launchdaemon.plist"),
                        executableURL: url("/Library/PrivilegedHelperTools/com.parallels.desktop.launchdaemon"),
                        arguments: ["--launchd"], schedule: .always, allowedInBackground: true, executableState: .present,
                        signature: notarized("Parallels International GmbH", "4C6364ACXT"), developer: "Parallels International GmbH"),
        ]
    }
}
