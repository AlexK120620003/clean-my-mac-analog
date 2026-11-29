import CleanCoreKit
import CleanMacKit
import Foundation

/// Service registry. Each work package registers its service here with one line,
/// views only talk to these protocols (PLAN.md, section 6: "UI never touches the file system").
struct AppEnvironment: Sendable {
    let fileSystem: FileSystem
    let operations: FileOperations
    let permissions: PermissionService
    let volumes: VolumeInfoService
    let log: OperationLogging
    let rules: [CleanupRule]
    /// System Junk item details that need file contents (iOS backup names). WP1.
    let junkDetails: JunkDetailsProvider
    /// WP2: directory walker, Space Map tree service (with cache), Spotlight "last opened".
    let disk: DiskServices
    let systemStats: SystemStatsService
    let processes: ProcessService
    /// WP3: app inventory, Homebrew, quitting apps.
    let apps: AppsServices
    /// Startup items: launchd, Background Task Management, signatures. WP4.
    let launchItems: LaunchItemService
    /// True when running against the fake home folder (Settings > Advanced > Demo data).
    let isDemo: Bool

    static func live() -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AppEnvironment(
            fileSystem: MacFileSystem(homeDirectory: home),
            operations: MacFileOperations(),
            permissions: MacPermissionService(),
            volumes: MacVolumeInfo(),
            log: JSONLOperationLog(fileURL: JSONLOperationLog.defaultURL(home: home)),
            rules: (try? JunkRules.bundled()) ?? [],
            junkDetails: MacJunkDetails(),
            disk: MacDiskServices.live(home: home),
            systemStats: MacSystemStats(),
            processes: MacProcessService(),
            apps: .live(),
            launchItems: MacLaunchItemService(fileSystem: MacFileSystem(homeDirectory: home)),
            isDemo: false
        )
    }

    /// Fake home folder with the sample data from the design brief. Nothing real is touched.
    static func demo() -> AppEnvironment {
        let fake = FakeHome.makeWithJunk()
        return AppEnvironment(
            fileSystem: fake,
            operations: fake,
            permissions: DemoPermissions(),
            volumes: DemoVolumes(),
            log: InMemoryOperationLog(records: SampleData.historyRecords),
            rules: (try? JunkRules.bundled(variables: FakeHome.junkVariables)) ?? [],
            junkDetails: FakeHome.demoJunkDetails(),
            disk: .inMemory(fake),
            // Demo data only fakes the file system; system readings stay live.
            systemStats: MacSystemStats(),
            processes: MacProcessService(),
            apps: .demo(fake),
            launchItems: DemoLaunchItemService(home: fake.homeDirectory.path),
            isDemo: true
        )
    }

    func remover(module: ModuleID, exclusions: [String]) -> SafeRemover {
        let moduleRules = rules.filter { $0.module == module }
        return SafeRemover(
            fileSystem: fileSystem,
            operations: operations,
            policy: .forRules(moduleRules, home: fileSystem.homeDirectory.path, exclusions: exclusions),
            log: log
        )
    }
}

private struct DemoPermissions: PermissionService {
    func fullDiskAccess() -> PermissionStatus { .denied }
    func openFullDiskAccessSettings() { SystemSettings.open(.fullDiskAccess) }
}

private struct DemoVolumes: VolumeInfoService {
    func startupVolume() -> VolumeUsage? {
        VolumeUsage(name: "Macintosh HD", totalBytes: 494_000_000_000, availableBytes: 103_000_000_000, purgeableBytes: 14_000_000_000)
    }
}
