import CleanCoreKit
import CleanMacKit
import Observation
import SwiftUI

enum ThemePreference: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The Dock icon (Settings > General > App icon). Each has a light and a dark drawing that follow
/// the system appearance. The bundle icon in Finder and Launchpad stays `broom`.
enum AppIconStyle: String, CaseIterable, Identifiable {
    case broom, disk, mac, whirlpool
    var id: String { rawValue }
    var title: String {
        switch self {
        case .broom: "Broom"
        case .disk: "Disk"
        case .mac: "Mac"
        case .whirlpool: "Whirlpool"
        }
    }
}

/// Layout of the menu bar window (Settings > General > Menu bar window). Every layout follows
/// the system's light or dark appearance, like the menu bar itself.
enum MenuBarStyle: String, CaseIterable, Identifiable {
    case classic, tide, tiles, compact
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: "Classic"
        case .tide: "Tide"
        case .tiles: "Tiles"
        case .compact: "Compact"
        }
    }
    var symbol: String {
        switch self {
        case .classic: "list.bullet.rectangle"
        case .tide: "water.waves"
        case .tiles: "square.grid.2x2"
        case .compact: "rectangle.compress.vertical"
        }
    }
}

/// How the module menu is shown (Settings > General > Navigation).
enum NavigationStyle: String, CaseIterable, Identifiable {
    case sidebar, tabs, dock
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .tabs: "Tabs"
        case .dock: "Dock"
        }
    }
    var symbol: String {
        switch self {
        case .sidebar: "sidebar.left"
        case .tabs: "menubar.rectangle"
        case .dock: "dock.rectangle"
        }
    }
}

/// How the Disk History screen draws the history (Settings > General > Disk History).
enum DiskHistoryStyle: String, CaseIterable, Identifiable {
    case tideLine, chronicle, waterfall
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tideLine: "Tide line"
        case .chronicle: "Chronicle"
        case .waterfall: "Waterfall"
        }
    }
    var symbol: String {
        switch self {
        case .tideLine: "chart.line.downtrend.xyaxis"
        case .chronicle: "list.bullet.below.rectangle"
        case .waterfall: "chart.bar.xaxis"
        }
    }
}

/// User settings persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var dryRun: Bool { didSet { defaults.set(dryRun, forKey: "dryRun") } }
    var demoData: Bool { didSet { defaults.set(demoData, forKey: "demoData") } }
    var theme: ThemePreference { didSet { defaults.set(theme.rawValue, forKey: "theme") } }
    var navigationStyle: NavigationStyle { didSet { defaults.set(navigationStyle.rawValue, forKey: "navigationStyle") } }
    var menuBarStyle: MenuBarStyle { didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") } }
    var diskHistoryStyle: DiskHistoryStyle { didSet { defaults.set(diskHistoryStyle.rawValue, forKey: "diskHistoryStyle") } }
    var appIcon: AppIconStyle {
        didSet {
            defaults.set(appIcon.rawValue, forKey: AppIconController.defaultsKey)
            AppIconController.shared.apply()
        }
    }
    var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboardingDone") } }
    var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    var dontAskForSafe: Bool { didSet { defaults.set(dontAskForSafe, forKey: "dontAskForSafe") } }
    var safeItemsDeletePermanently: Bool { didSet { defaults.set(safeItemsDeletePermanently, forKey: "safeDelete") } }
    var exclusions: [String] { didSet { defaults.set(exclusions, forKey: "exclusions") } }

    init() {
        defaults.register(defaults: [
            // Safety first: WP0 ships with dry-run on until each module is verified on a real Mac.
            "dryRun": true, "demoData": false, "theme": ThemePreference.system.rawValue,
            "onboardingDone": false, "showMenuBarIcon": true, "dontAskForSafe": false, "safeDelete": false,
        ])
        dryRun = defaults.bool(forKey: "dryRun")
        demoData = defaults.bool(forKey: "demoData")
        theme = ThemePreference(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        navigationStyle = NavigationStyle(rawValue: defaults.string(forKey: "navigationStyle") ?? "") ?? .sidebar
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .classic
        diskHistoryStyle = DiskHistoryStyle(rawValue: defaults.string(forKey: "diskHistoryStyle") ?? "") ?? .tideLine
        appIcon = AppIconStyle(rawValue: defaults.string(forKey: AppIconController.defaultsKey) ?? "") ?? .broom
        onboardingDone = defaults.bool(forKey: "onboardingDone")
        showMenuBarIcon = defaults.bool(forKey: "showMenuBarIcon")
        dontAskForSafe = defaults.bool(forKey: "dontAskForSafe")
        safeItemsDeletePermanently = defaults.bool(forKey: "safeDelete")
        exclusions = defaults.stringArray(forKey: "exclusions") ?? []
    }
}

struct ToastMessage: Identifiable {
    let id = UUID()
    let text: String
    let undo: (() -> Void)?
    let secondaryTitle: String?
    let secondary: (() -> Void)?
}

/// App-wide state: navigation, services, shared readings.
@MainActor
@Observable
final class AppModel {
    let settings = AppSettings()
    private(set) var env: AppEnvironment
    var selection: SidebarItem = .overview
    var fullDiskAccess: PermissionStatus = .unknown
    var volume: VolumeUsage?
    var toast: ToastMessage?
    var showOnboarding = false

    /// Feature models that outlive their views (scan results survive navigation).
    let junk: JunkModel
    let spaceMap: SpaceMapModel
    let largeFiles: LargeFilesModel
    let downloads: DownloadsModel
    let aiClutter: AIClutterModel
    let uninstaller: UninstallerModel
    let stats: StatsModel
    let maintenance: MaintenanceModel
    let startup: StartupModel
    let privacy: PrivacyModel
    let permissions: AppPermissionsModel
    let updates: UpdatesModel
    let leftovers: LeftoversModel
    let duplicates: DuplicatesModel
    let browserCare: BrowserCareModel
    let cloud: CloudModel
    let security: SecurityModel
    /// Gmail: senders, subscriptions and clutter over the Gmail API.
    let emailCleanup: EmailCleanupModel
    /// Free space over time and the folders that took it.
    let diskHistory: DiskHistoryModel
    /// WP-I1: runs the module scans above together for the Overview.
    let smartScan: SmartScanModel
    /// WP11: health score, alerts and notifications; scheduled cleanup and launch at login.
    let health = HealthMonitor()
    let schedule = ScheduleModel()
    /// Menu bar detail panels (Disk, Memory, CPU, Battery, Network, Devices, Health).
    let menuBarDetails = MenuBarDetailModel()
    /// Tools: black overlay with keyboard and trackpad locked for wiping them.
    let screenCleaning = ScreenCleaningModel()

    init() {
        let settings = self.settings
        let env = settings.demoData ? AppEnvironment.demo() : AppEnvironment.live()
        self.env = env
        self.junk = JunkModel(env: env)
        self.spaceMap = SpaceMapModel(env: env)
        self.largeFiles = LargeFilesModel(env: env)
        self.downloads = DownloadsModel(env: env)
        self.aiClutter = AIClutterModel(env: env)
        self.uninstaller = UninstallerModel(env: env)
        self.stats = StatsModel(service: env.systemStats, processes: env.processes, devices: env.devices)
        self.maintenance = MaintenanceModel(env: env)
        self.startup = StartupModel(env: env)
        self.privacy = PrivacyModel(env: env)
        self.permissions = AppPermissionsModel(env: env)
        self.updates = UpdatesModel(env: env)
        self.leftovers = LeftoversModel(env: env)
        self.duplicates = DuplicatesModel(env: env)
        self.browserCare = BrowserCareModel(env: env)
        self.cloud = CloudModel(env: env)
        self.security = SecurityModel(env: env)
        self.emailCleanup = EmailCleanupModel(env: env)
        self.diskHistory = DiskHistoryModel(env: env)
        self.smartScan = SmartScanModel(junk: junk, largeFiles: largeFiles, uninstaller: uninstaller,
                                        startup: startup, maintenance: maintenance, updates: updates, persists: !env.isDemo)
        self.showOnboarding = !settings.onboardingDone
        // Debug/screenshot helper: `open CleanAnalog.app --args -startScreen junk -autoScan YES`.
        if let start = UserDefaults.standard.string(forKey: "startScreen"), let item = SidebarItem(rawValue: start) {
            selection = item
        }
        refreshSystemState()
        refreshMaintenance()
        if UserDefaults.standard.bool(forKey: "autoScan") {
            junk.startScan(settings: settings)
            junk.pendingConfirm = UserDefaults.standard.bool(forKey: "openConfirm")
        }
        if UserDefaults.standard.bool(forKey: "autoSmartScan") { smartScan.start(app: self) }
        health.start(app: self)
        diskHistory.start()
        spaceMap.onFreshTree = { [weak diskHistory] tree in diskHistory?.record(spaceMapTree: tree) }
    }

    func refreshSystemState() {
        fullDiskAccess = env.permissions.fullDiskAccess()
        volume = env.volumes.startupVolume()
    }

    /// Rebuilds services after switching demo data on or off.
    func reloadEnvironment() {
        env = settings.demoData ? .demo() : .live()
        junk.reset(env: env)
        spaceMap.reset(env: env)
        largeFiles.reset(env: env)
        downloads.reset(env: env)
        aiClutter.reset(env: env)
        uninstaller.reset(env: env)
        maintenance.reset(env: env)
        startup.reset(env: env)
        privacy.reset(env: env)
        permissions.reset(env: env)
        updates.reset(env: env)
        leftovers.reset(env: env)
        duplicates.reset(env: env)
        browserCare.reset(env: env)
        cloud.reset(env: env)
        security.reset(env: env)
        emailCleanup.reset(env: env)
        diskHistory.reset(env: env)
        smartScan.reset(persists: !env.isDemo)
        refreshSystemState()
        refreshMaintenance()
    }

    /// Snapshot list and recommendations behind the Maintenance badge.
    func refreshMaintenance() {
        Task { await maintenance.refresh(volume: volume) }
    }

    func showToast(_ text: String, undo: (() -> Void)? = nil, secondaryTitle: String? = nil, secondary: (() -> Void)? = nil) {
        let message = ToastMessage(text: text, undo: undo, secondaryTitle: secondaryTitle, secondary: secondary)
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if toast?.id == message.id { toast = nil }
        }
    }

    func openFullDiskAccess() {
        env.permissions.openFullDiskAccessSettings()
    }
}
