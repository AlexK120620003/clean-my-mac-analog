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
    /// Trash folders on connected drives, read when a junk scan starts (drives come and go).
    let volumeTrashes: @Sendable () -> [String]
    /// System Junk item details that need file contents (iOS backup names). WP1.
    let junkDetails: JunkDetailsProvider
    /// WP2: directory walker, Space Map tree service (with cache), Spotlight "last opened".
    let disk: DiskServices
    let systemStats: SystemStatsService
    let processes: ProcessService
    /// WP3: app inventory, Homebrew, quitting apps.
    let apps: AppsServices
    /// Root commands from the fixed list in `PrivilegedCommand` (WP6). WP1/WP3/WP4 use this too.
    let privileged: PrivilegedRunner
    let maintenance: MaintenanceService
    /// Startup items: launchd, Background Task Management, signatures. WP4.
    let launchItems: LaunchItemService
    /// Browser databases, TCC.db, Wi-Fi and recent items. WP8.
    let privacy: PrivacyServices
    /// WP9: update sources (Sparkle, Homebrew, App Store) and the orphan search helpers.
    let updates: UpdatesServices
    /// WP7: file contents for duplicate hashing, Vision features for Similar Photos.
    let duplicates: DuplicateServices
    /// Battery, network throughput, Bluetooth devices. WP12.
    let devices: DeviceServices
    /// Downloads screen: where downloaded files came from (kMDItemWhereFroms).
    let downloadSources: DownloadSourceReader
    /// Menu bar detail panels: drive status, volumes, Wi-Fi, speed test, USB, per-process power.
    let details: DetailReadingService
    /// Browsers screen: tabs over Apple Events, helper attribution, Safari extensions.
    let browsers: BrowserAutomation
    /// Cloud screen: iCloud Drive and File Provider folders, downloaded versus cloud-only.
    let cloud: CloudService
    /// Security screen: protection status, system extensions, profiles, cron jobs, file hashes.
    let security: SecurityService
    /// Disk History: free space and folder size samples over time.
    let diskHistory: DiskHistoryStore
    /// True when running against the fake home folder (Settings > Advanced > Demo data).
    let isDemo: Bool

    static func live() -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fileSystem = MacFileSystem(homeDirectory: home)
        let operations = MacFileOperations()
        let log = JSONLOperationLog(fileURL: JSONLOperationLog.defaultURL(home: home))
        let privileged = OsascriptPrivilegedRunner()
        return AppEnvironment(
            fileSystem: fileSystem,
            operations: operations,
            permissions: MacPermissionService(),
            volumes: MacVolumeInfo(),
            log: log,
            rules: (try? JunkRules.bundled()) ?? [],
            volumeTrashes: { MacVolumeTrashes.current() },
            junkDetails: MacJunkDetails(),
            disk: MacDiskServices.live(home: home),
            systemStats: MacSystemStats(),
            processes: MacProcessService(),
            apps: .live(),
            privileged: privileged,
            maintenance: DefaultMaintenanceService(
                runner: privileged,
                processRunner: FoundationProcessRunner(),
                fileSystem: fileSystem,
                operations: operations,
                log: log,
                store: JSONMaintenanceRunStore(fileURL: JSONMaintenanceRunStore.defaultURL(home: home)),
                userID: UInt32(getuid()),
                isAppRunning: { id in await MainActor.run { RunningApps.bundleIdentifiers().contains(id) } }
            ),
            launchItems: MacLaunchItemService(fileSystem: MacFileSystem(homeDirectory: home)),
            privacy: .live(),
            updates: .live(),
            duplicates: MacDuplicateServices.live(),
            devices: .live(),
            downloadSources: MacDownloadSources(),
            details: MacDetailServices(),
            browsers: MacBrowserAutomation(),
            cloud: MacCloudService(home: home),
            security: MacSecurityService(),
            diskHistory: JSONLDiskHistoryStore(fileURL: JSONLDiskHistoryStore.defaultURL(home: home)),
            isDemo: false
        )
    }

    /// Fake home folder with the sample data from the design brief. Nothing real is touched.
    static func demo() -> AppEnvironment {
        let fake = FakeHome.makeWithJunk()
        let duplicateContents = FakeHome.addDuplicates(to: fake)
        let downloadSources = FakeHome.addDownloads(to: fake)
        FakeHome.addAIClutter(to: fake)
        let log = InMemoryOperationLog(records: SampleData.historyRecords)
        // Never executes anything: answers with "[demo] ... (not executed)".
        let privileged = SimulatedPrivilegedRunner(delay: .milliseconds(700))
        return AppEnvironment(
            fileSystem: fake,
            operations: fake,
            permissions: DemoPermissions(),
            volumes: DemoVolumes(),
            log: log,
            rules: (try? JunkRules.bundled(variables: FakeHome.junkVariables)) ?? [],
            volumeTrashes: { [] },
            junkDetails: FakeHome.demoJunkDetails(),
            disk: .inMemory(fake),
            // Demo data only fakes the file system; system readings stay live.
            systemStats: MacSystemStats(),
            processes: MacProcessService(),
            apps: .demo(fake),
            privileged: privileged,
            maintenance: DefaultMaintenanceService(
                runner: privileged,
                processRunner: SimulatedProcessRunner(),
                fileSystem: fake,
                operations: fake,
                log: log,
                store: InMemoryMaintenanceRunStore(runs: [.flushDNS: Date().addingTimeInterval(-21 * 86_400)]),
                userID: 501,
                isAppRunning: { _ in false }
            ),
            launchItems: DemoLaunchItemService(home: fake.homeDirectory.path),
            privacy: .demo(fake),
            updates: .demo(fake),
            duplicates: DuplicateServices(contentReader: duplicateContents, imageFeatures: nil),
            devices: .live(),
            downloadSources: downloadSources,
            details: MacDetailServices(),
            browsers: DemoBrowserAutomation(),
            cloud: DemoCloudService(),
            security: DemoSecurityService(),
            diskHistory: InMemoryDiskHistoryStore(samples: DiskHistoryDemo.samples(home: fake.homeDirectory.path)),
            isDemo: true
        )
    }

    /// Junk rules for a scan right now: the bundled ones plus the Trash on connected drives.
    func junkRules() -> [CleanupRule] {
        JunkRules.withVolumeTrashes(rules, trashFolders: volumeTrashes())
    }

    /// Simulators leave through `xcrun simctl delete`, so Xcode's device list stays in step.
    /// Demo mode only removes the folder from the fake home.
    func simulatorRemover(exclusions: [String]) -> SimulatorRemover {
        let home = fileSystem.homeDirectory.path
        let control: SimulatorControlling = isDemo ? FolderSimulatorControl(operations: operations, home: home) : SimctlSimulatorControl()
        return SimulatorRemover(
            control: control,
            fileSystem: fileSystem,
            policy: .forRules(junkRules().filter { $0.module == .junk }, home: home, exclusions: exclusions),
            log: log
        )
    }

    func remover(module: ModuleID, exclusions: [String]) -> SafeRemover {
        let moduleRules = (module == .junk ? junkRules() : rules).filter { $0.module == module }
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
