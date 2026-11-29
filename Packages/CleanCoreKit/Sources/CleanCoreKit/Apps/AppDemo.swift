import Foundation

/// Demo apps for the fake home folder (Settings > Advanced > Demo data), tests and `cleanctl --demo`.
/// Matches the Uninstaller sample data from DESIGN_BRIEF.md 5.8.
public enum AppDemo {
    struct DemoApp {
        let path: String
        let meta: AppBundleMetadata
        let bundleSize: Int64
        let appStore: Bool
    }

    static let mb: Int64 = 1_000_000
    static let gb: Int64 = 1_000_000_000

    static func apps(home: String, now: Date) -> [DemoApp] {
        let day: TimeInterval = 86_400
        return [
            DemoApp(path: "/Applications/Visual Studio Code.app",
                    meta: .init(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code", alternateNames: ["Code"], version: "1.106.0",
                                executableName: "Electron", teamID: "UBF8T346G9", lastUsed: now),
                    bundleSize: 612 * mb, appStore: false),
            DemoApp(path: "/Applications/Docker.app",
                    meta: .init(bundleID: "com.docker.docker", name: "Docker", version: "4.50.0", executableName: "Docker",
                                teamID: "9BNSXJN65R", lastUsed: now.addingTimeInterval(-1 * day)),
                    bundleSize: 2_100 * mb, appStore: false),
            DemoApp(path: "/Applications/Figma.app",
                    meta: .init(bundleID: "com.figma.Desktop", name: "Figma", version: "125.10", executableName: "Figma",
                                teamID: "T8RA8NE3B7", lastUsed: now.addingTimeInterval(-3 * day)),
                    bundleSize: 410 * mb, appStore: false),
            DemoApp(path: "/Applications/Telegram.app",
                    meta: .init(bundleID: "ru.keepcoder.Telegram", name: "Telegram", version: "12.1", executableName: "Telegram",
                                teamID: "6N38VWS5BX", lastUsed: now),
                    bundleSize: 180 * mb, appStore: true),
            DemoApp(path: "/Applications/Parallels Desktop.app",
                    meta: .init(bundleID: "com.parallels.desktop.console", name: "Parallels Desktop", version: "26.0",
                                executableName: "prl_client_app", teamID: "4C6364ACXT", lastUsed: now.addingTimeInterval(-200 * day)),
                    bundleSize: 1_200 * mb, appStore: false),
            DemoApp(path: home + "/Applications/Power BI Tools.app",
                    meta: .init(bundleID: "com.example.powerbi-tools", name: "Power BI Tools", version: "2.3",
                                executableName: "PowerBITools", lastUsed: now.addingTimeInterval(-230 * day)),
                    bundleSize: 240 * mb, appStore: false),
            DemoApp(path: "/Applications/Safari.app",
                    meta: .init(bundleID: "com.apple.Safari", name: "Safari", version: "27.2", executableName: "Safari", lastUsed: now,
                                isDeletable: false, isProtected: true),
                    bundleSize: 18 * mb, appStore: false),
            DemoApp(path: "/System/Applications/Mail.app",
                    meta: .init(bundleID: "com.apple.mail", name: "Mail", version: "17.0", executableName: "Mail",
                                lastUsed: now.addingTimeInterval(-2 * day), isDeletable: false, isProtected: true),
                    bundleSize: 32 * mb, appStore: false),
        ]
    }

    /// Adds the demo apps and their leftovers to a fake file system (e.g. `FakeHome.make()`).
    public static func install(into fs: InMemoryFileSystem, now: Date = Date()) {
        let home = fs.homeDirectory.path
        let day: TimeInterval = 86_400
        func file(_ path: String, _ size: Int64, ageDays: Double = 2) {
            let full = path.hasPrefix("~/") ? home + path.dropFirst(1) : path
            fs.addFile(full, size: size, modified: now.addingTimeInterval(-ageDays * day))
        }
        for app in apps(home: home, now: now) {
            file(app.path + "/Contents/MacOS/\(app.meta.executableName ?? "main")", app.bundleSize, ageDays: 30)
            file(app.path + "/Contents/Info.plist", 4_000, ageDays: 30)
            if app.appStore { file(app.path + "/Contents/_MASReceipt/receipt", 6_000, ageDays: 30) }
        }

        // Visual Studio Code (Homebrew cask): bundle ID matches, plus "Code" found by name and by the zap list.
        file("~/Library/Application Support/Code/User/settings.json", 310 * mb)
        file("~/Library/Caches/com.microsoft.VSCode.ShipIt/update.zip", 52 * mb)
        file("~/Library/Preferences/com.microsoft.VSCode.plist", 40_000)
        file("~/Library/Saved Application State/com.microsoft.VSCode.savedState/windows.plist", 17 * mb)

        // Docker: container and group container by ID, privileged helpers by vendor prefix, a folder by name.
        file("~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", 17_600 * mb, ageDays: 1)
        file("~/Library/Group Containers/group.com.docker/settings.json", 380 * mb, ageDays: 1)
        file("/Library/LaunchDaemons/com.docker.vmnetd.plist", 4_000, ageDays: 90)
        file("/Library/PrivilegedHelperTools/com.docker.vmnetd", 4 * mb, ageDays: 90)
        file("~/Library/Application Support/Docker Desktop/window-state.json", 22 * mb)

        // Figma.
        file("~/Library/Application Support/Figma/DesktopProfile/v35/data", 240 * mb, ageDays: 3)
        file("~/Library/Caches/com.figma.Desktop/Cache.db", 20 * mb, ageDays: 3)

        // Telegram (App Store): group container with the team ID prefix.
        file("~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/stable/account/postbox/db", 1_400 * mb, ageDays: 0)

        // Parallels: preferences and a launch agent.
        file("~/Library/Preferences/com.parallels.desktop.console.plist", 30_000, ageDays: 200)
        file("~/Library/LaunchAgents/com.parallels.desktop.launch.plist", 2_000, ageDays: 200)
        file("~/Library/Preferences/ByHost/com.parallels.desktop.console.3F2A1B7C-0000-4E21-9A61-6A8E1D0F55AA.plist", 4_000, ageDays: 200)

        // Leftovers of apps that are no longer installed (for WP9).
        file("~/Library/Application Support/zoom.us/data/zoomus.enc.db", 520 * mb, ageDays: 300)
        file("~/Library/Caches/us.zoom.xos/Cache.db", 140 * mb, ageDays: 300)
        file("~/Library/Preferences/us.zoom.xos.plist", 8_000, ageDays: 300)

        // Shared folders that must not be attributed to a single app.
        file("~/Library/Application Support/Google/Chrome/Default/History", 80 * mb)
        file("~/Library/Preferences/com.apple.finder.plist", 20_000)
    }

    public static func reader(home: String = "/Users/alex", now: Date = Date()) -> AppMetadataReader {
        DemoMetadataReader(byPath: Dictionary(uniqueKeysWithValues: apps(home: home, now: now).map { ($0.path, $0.meta) }))
    }

    public static let casks: [HomebrewCask] = [
        HomebrewCask(token: "visual-studio-code", installedVersion: "1.106.0", appNames: ["Visual Studio Code.app"], zapPaths: [
            "~/.vscode",
            "~/Library/Application Support/Code",
            "~/Library/Caches/com.microsoft.VSCode*",
            "~/Library/Preferences/com.microsoft.VSCode.plist",
            "~/Library/Saved Application State/com.microsoft.VSCode.savedState",
        ]),
    ]
}

/// Metadata from a dictionary, keyed by bundle path.
public struct DemoMetadataReader: AppMetadataReader {
    public let byPath: [String: AppBundleMetadata]

    public init(byPath: [String: AppBundleMetadata]) {
        self.byPath = byPath
    }

    public func metadata(forAppAt url: URL) -> AppBundleMetadata? { byPath[url.path] }
}

/// Homebrew stand-in. Uninstall moves the bundle to the fake Trash, so demo mode behaves like the real thing.
public struct DemoHomebrew: HomebrewService {
    public let casks: [HomebrewCask]
    public let fileSystem: InMemoryFileSystem?

    public init(casks: [HomebrewCask] = AppDemo.casks, fileSystem: InMemoryFileSystem? = nil) {
        self.casks = casks
        self.fileSystem = fileSystem
    }

    public var isAvailable: Bool { true }

    public func installedCasks() async -> [HomebrewCask] { casks }

    public func uninstall(cask token: String, zap: Bool) async -> CommandResult {
        guard let cask = casks.first(where: { $0.token == token }) else {
            return CommandResult(exitCode: 1, output: "Error: Cask '\(token)' is not installed.")
        }
        if let fs = fileSystem {
            for name in cask.appNames {
                _ = try? fs.trashItem(at: URL(fileURLWithPath: "/Applications/" + name))
            }
        }
        return CommandResult(exitCode: 0, output: "==> Uninstalling Cask \(token) (demo)")
    }
}

/// Process control stand-in: a set of "running" bundle IDs.
public final class DemoProcessControl: AppProcessControlling, @unchecked Sendable {
    private var running: Set<String>
    private var unloaded: [URL] = []
    private let lock = NSLock()
    /// Apps in this set ignore a normal quit, to exercise the force-quit path.
    private let stubborn: Set<String>

    public init(running: Set<String> = ["com.microsoft.VSCode", "ru.keepcoder.Telegram"], stubborn: Set<String> = []) {
        self.running = running
        self.stubborn = stubborn
    }

    public var unloadedAgents: [URL] { lock.withLock { unloaded } }

    public func isRunning(bundleID: String) async -> Bool {
        lock.withLock { running.contains(bundleID) }
    }

    public func quit(bundleID: String, timeout: Duration) async -> Bool {
        lock.withLock {
            if stubborn.contains(bundleID) { return !running.contains(bundleID) }
            running.remove(bundleID)
            return true
        }
    }

    public func forceQuit(bundleID: String) async -> Bool {
        lock.withLock {
            running.remove(bundleID)
            return true
        }
    }

    public func unloadLaunchAgent(at plist: URL) async {
        lock.withLock { unloaded.append(plist) }
    }
}
