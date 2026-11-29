import CleanCoreKit
import Foundation

// Sample data from DESIGN_BRIEF.md (section 6) and the mockups. Each work package replaces
// its part with a real service; until then the screen shows a "Sample data" tag.

private let G: Int64 = 1_000_000_000
private let M: Int64 = 1_000_000
private func gb(_ v: Double) -> Int64 { Int64(v * 1e9) }
private func daysAgo(_ d: Double) -> Date { Date().addingTimeInterval(-d * 86_400) }

enum SampleData {
    static let sidebarBadges: [SidebarItem: String] = [
        .largeFiles: "11.6 GB", .duplicates: "1.8 GB", .downloads: "7.4 GB",
        .updates: "4", .leftovers: "1.1 GB", .startupItems: "3 new", .maintenance: "1",
    ]

    // MARK: Large & Old Files (WP2)

    struct LargeFile: Identifiable, Hashable {
        enum Kind: String, CaseIterable { case video = "Video", archive = "Archive", diskImage = "Disk image", document = "Document", other = "Other" }
        let id = UUID()
        let name: String
        let folder: String
        let size: Int64
        let lastOpened: Date
        let kind: Kind
        var symbol: String {
            switch kind {
            case .video: "film"
            case .archive: "doc.zipper"
            case .diskImage: "opticaldiscdrive"
            case .document: "doc.text"
            case .other: "doc"
            }
        }
    }

    static let largeFiles: [LargeFile] = [
        .init(name: "Screen Recording 2026-03-11.mov", folder: "~/Movies/Screen Recordings", size: gb(4.2), lastOpened: daysAgo(262), kind: .video),
        .init(name: "Windows 11 setup.mov", folder: "~/Movies", size: gb(2.4), lastOpened: daysAgo(400), kind: .video),
        .init(name: "ubuntu-24.04-desktop-arm64.iso", folder: "~/Downloads", size: gb(3.1), lastOpened: daysAgo(190), kind: .diskImage),
        .init(name: "Xcode_26.1.xip", folder: "~/Downloads/Installers", size: gb(1.6), lastOpened: daysAgo(80), kind: .archive),
        .init(name: "Power BI export.pbix", folder: "~/Documents/Power BI", size: 890 * M, lastOpened: daysAgo(210), kind: .document),
        .init(name: "photos-backup-2025.zip", folder: "~/Documents/Archive", size: 760 * M, lastOpened: daysAgo(330), kind: .archive),
        .init(name: "conference-talk.key", folder: "~/Documents", size: 310 * M, lastOpened: daysAgo(150), kind: .document),
        .init(name: "Diploma_draft_final_v7.docx", folder: "~/Documents/Diploma", size: 54 * M, lastOpened: daysAgo(40), kind: .document),
        .init(name: "model-weights.safetensors", folder: "~/Developer/ml-sandbox", size: gb(1.1), lastOpened: daysAgo(95), kind: .other),
    ]

    // MARK: Duplicates (WP7)

    struct DuplicateGroup: Identifiable {
        let id = UUID()
        let name: String
        let symbol: String
        let size: Int64
        let copies: [(path: String, date: Date)]
        var wasted: Int64 { size * Int64(copies.count - 1) }
    }

    static let duplicates: [DuplicateGroup] = [
        .init(name: "IMG_4120.HEIC", symbol: "photo", size: 4 * M, copies: [("~/Pictures/Export", daysAgo(90)), ("~/Downloads", daysAgo(88)), ("~/Desktop/To sort", daysAgo(30))]),
        .init(name: "ubuntu-24.04-desktop-arm64.iso", symbol: "opticaldiscdrive", size: gb(3.1) / 4, copies: [("~/Downloads", daysAgo(190)), ("~/Developer/vm-images", daysAgo(185))]),
        .init(name: "Diploma_draft_final_v7.docx", symbol: "doc.text", size: 54 * M, copies: [("~/Documents/Diploma", daysAgo(40)), ("~/Desktop", daysAgo(41)), ("~/Downloads", daysAgo(41))]),
        .init(name: "brand-assets.zip", symbol: "doc.zipper", size: 420 * M, copies: [("~/Downloads", daysAgo(200)), ("~/Documents/Archive", daysAgo(199))]),
        .init(name: "invoice-2026-10.pdf", symbol: "doc.richtext", size: 2 * M, copies: [("~/Downloads", daysAgo(50)), ("~/Documents/Finance", daysAgo(49))]),
    ]

    // MARK: Downloads & Installers (WP2/WP13)

    struct Download: Identifiable {
        let id = UUID()
        let name: String
        let source: String
        let date: Date
        let size: Int64
        let installedApp: String?
        let symbol: String
    }

    static let downloads: [Download] = [
        .init(name: "ubuntu-24.04-desktop-arm64.iso", source: "ubuntu.com", date: daysAgo(190), size: gb(3.1), installedApp: nil, symbol: "opticaldiscdrive"),
        .init(name: "Screenshot bundle.zip", source: "drive.google.com", date: daysAgo(12), size: 640 * M, installedApp: nil, symbol: "doc.zipper"),
        .init(name: "Statement_October.pdf", source: "mail.google.com", date: daysAgo(28), size: 3 * M, installedApp: nil, symbol: "doc.richtext"),
        .init(name: "dataset-sample.csv", source: "kaggle.com", date: daysAgo(64), size: 420 * M, installedApp: nil, symbol: "tablecells"),
    ]

    static let installers: [Download] = [
        .init(name: "Docker.dmg", source: "docker.com", date: daysAgo(70), size: 760 * M, installedApp: "Docker 4.50", symbol: "opticaldiscdrive"),
        .init(name: "Figma-125.10.dmg", source: "figma.com", date: daysAgo(30), size: 310 * M, installedApp: "Figma 125.10", symbol: "opticaldiscdrive"),
        .init(name: "Parallels Desktop.dmg", source: "parallels.com", date: daysAgo(120), size: 420 * M, installedApp: "Parallels Desktop 26", symbol: "opticaldiscdrive"),
        .init(name: "PowerBI-Tools.pkg", source: "microsoft.com", date: daysAgo(200), size: 180 * M, installedApp: nil, symbol: "shippingbox"),
        .init(name: "Xcode_26.1.xip", source: "developer.apple.com", date: daysAgo(80), size: gb(1.6), installedApp: "Xcode 27.2 (newer)", symbol: "doc.zipper"),
    ]

    // MARK: Cloud (WP13)

    struct CloudFolder: Identifiable {
        let id = UUID()
        let name: String
        let symbol: String
        let local: Int64
        let cloud: Int64
        let status: String
    }

    static let cloudFolders: [CloudFolder] = [
        .init(name: "iCloud Drive", symbol: "icloud", local: gb(18.2), cloud: gb(46), status: "Optimize Mac Storage on"),
        .init(name: "Google Drive", symbol: "externaldrive.connected.to.line.below", local: gb(6.4), cloud: gb(31), status: "Streaming"),
        .init(name: "OneDrive", symbol: "cloud", local: gb(2.1), cloud: gb(9.8), status: "Files On-Demand"),
        .init(name: "Dropbox", symbol: "shippingbox", local: gb(0.9), cloud: gb(4.2), status: "Online-only by default"),
    ]

    static let cloudLargeLocal: [(name: String, provider: String, size: Int64)] = [
        ("Thesis recordings", "iCloud Drive", gb(5.6)),
        ("Design archive 2024", "Google Drive", gb(3.2)),
        ("Photos export.zip", "iCloud Drive", gb(2.4)),
        ("Team handbook videos", "OneDrive", gb(1.1)),
    ]

    // MARK: Applications (WP3)

    enum AppSource: String { case appStore = "App Store", homebrew = "Homebrew", direct = "Direct", apple = "Apple" }

    struct Leftover: Identifiable {
        let id = UUID()
        let location: String
        let path: String
        let size: Int64
        let highConfidence: Bool
    }

    struct InstalledApp: Identifiable {
        let id = UUID()
        let name: String
        let bundleID: String
        let version: String
        let source: AppSource
        let appSize: Int64
        let dataSize: Int64
        let lastUsed: Date
        let symbol: String
        let leftovers: [Leftover]
        var isSystem: Bool { source == .apple }
    }

    static let apps: [InstalledApp] = [
        .init(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode", version: "1.106", source: .homebrew, appSize: 612 * M, dataSize: 380 * M, lastUsed: Date(), symbol: "chevron.left.forwardslash.chevron.right", leftovers: [
            .init(location: "Application Support", path: "~/Library/Application Support/Code", size: 310 * M, highConfidence: true),
            .init(location: "Caches", path: "~/Library/Caches/com.microsoft.VSCode.ShipIt", size: 52 * M, highConfidence: true),
            .init(location: "Preferences", path: "~/Library/Preferences/com.microsoft.VSCode.plist", size: 1 * M, highConfidence: true),
            .init(location: "Saved Application State", path: "~/Library/Saved Application State/com.microsoft.VSCode.savedState", size: 17 * M, highConfidence: true),
        ]),
        .init(name: "Docker", bundleID: "com.docker.docker", version: "4.50", source: .direct, appSize: gb(2.1), dataSize: gb(18), lastUsed: daysAgo(1), symbol: "shippingbox", leftovers: [
            .init(location: "Containers", path: "~/Library/Containers/com.docker.docker", size: gb(17.6), highConfidence: true),
            .init(location: "Group Containers", path: "~/Library/Group Containers/group.com.docker", size: 380 * M, highConfidence: true),
            .init(location: "Launch Agents", path: "/Library/LaunchDaemons/com.docker.vmnetd.plist", size: 1 * M, highConfidence: true),
            .init(location: "Helpers", path: "/Library/PrivilegedHelperTools/com.docker.vmnetd", size: 4 * M, highConfidence: true),
            .init(location: "Application Support", path: "~/Library/Application Support/Docker Desktop", size: 22 * M, highConfidence: false),
        ]),
        .init(name: "Figma", bundleID: "com.figma.Desktop", version: "125.10", source: .direct, appSize: 410 * M, dataSize: 260 * M, lastUsed: daysAgo(3), symbol: "pencil.and.outline", leftovers: [
            .init(location: "Application Support", path: "~/Library/Application Support/Figma", size: 240 * M, highConfidence: true),
            .init(location: "Caches", path: "~/Library/Caches/com.figma.Desktop", size: 20 * M, highConfidence: true),
        ]),
        .init(name: "Telegram", bundleID: "ru.keepcoder.Telegram", version: "12.1", source: .appStore, appSize: 180 * M, dataSize: gb(1.4), lastUsed: Date(), symbol: "paperplane", leftovers: [
            .init(location: "Group Containers", path: "~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram", size: gb(1.4), highConfidence: true),
        ]),
        .init(name: "Parallels Desktop", bundleID: "com.parallels.desktop.console", version: "26", source: .direct, appSize: gb(1.2), dataSize: gb(64), lastUsed: daysAgo(200), symbol: "pause.rectangle", leftovers: [
            .init(location: "Virtual machines", path: "~/Parallels/Windows 11.pvm", size: gb(64), highConfidence: false),
            .init(location: "Preferences", path: "~/Library/Preferences/com.parallels.desktop.console.plist", size: 1 * M, highConfidence: true),
        ]),
        .init(name: "Power BI Tools", bundleID: "com.example.powerbi-tools", version: "2.3", source: .direct, appSize: 240 * M, dataSize: 90 * M, lastUsed: daysAgo(230), symbol: "chart.bar", leftovers: []),
        .init(name: "Safari", bundleID: "com.apple.Safari", version: "27.2", source: .apple, appSize: 18 * M, dataSize: 0, lastUsed: Date(), symbol: "safari", leftovers: []),
        .init(name: "Mail", bundleID: "com.apple.mail", version: "17.0", source: .apple, appSize: 32 * M, dataSize: 0, lastUsed: daysAgo(2), symbol: "envelope", leftovers: []),
    ]

    struct AppUpdate: Identifiable {
        let id = UUID()
        let name: String
        let symbol: String
        let installed: String
        let available: String
        let source: String
        let notes: String
    }

    static let updates: [AppUpdate] = [
        .init(name: "Visual Studio Code", symbol: "chevron.left.forwardslash.chevron.right", installed: "1.106.0", available: "1.107.1", source: "Homebrew", notes: "Agent sessions view, faster terminal rendering, bug fixes."),
        .init(name: "Docker", symbol: "shippingbox", installed: "4.50.0", available: "4.52.0", source: "Homebrew", notes: "Compose watch improvements and security fixes."),
        .init(name: "Figma", symbol: "pencil.and.outline", installed: "125.10", available: "126.2", source: "Sparkle", notes: "Variables in prototypes, performance improvements."),
        .init(name: "Telegram", symbol: "paperplane", installed: "12.1", available: "12.2", source: "App Store", notes: "Shared folders and minor fixes."),
    ]

    struct OrphanGroup: Identifiable {
        let id = UUID()
        let app: String
        let highConfidence: Bool
        let items: [(path: String, size: Int64)]
        var size: Int64 { items.reduce(0) { $0 + $1.size } }
    }

    static let orphans: [OrphanGroup] = [
        .init(app: "Zoom", highConfidence: true, items: [("~/Library/Application Support/zoom.us", 520 * M), ("~/Library/Caches/us.zoom.xos", 140 * M), ("~/Library/Preferences/us.zoom.xos.plist", 1 * M)]),
        .init(app: "Spotify (old install)", highConfidence: true, items: [("~/Library/Application Support/Spotify/PersistentCache", 260 * M)]),
        .init(app: "Probably Sketch", highConfidence: false, items: [("~/Library/Application Support/com.bohemiancoding.sketch3", 120 * M), ("~/Library/Group Containers/sketch.shared", 40 * M)]),
        .init(app: "Unknown (com.example.updater)", highConfidence: false, items: [("~/Library/Preferences/com.example.updater.plist", 2 * M)]),
    ]

    // MARK: Startup items (WP4)

    enum Signature: String { case notarized = "Signed and notarized", signed = "Signed", unsigned = "Unsigned" }

    struct StartupItem: Identifiable {
        let id = UUID()
        let name: String
        let developer: String
        let label: String
        let symbol: String
        let signature: Signature
        let runsAt: String
        var enabled: Bool
        let broken: Bool
        let isNew: Bool
        let managedBySystemSettings: Bool
        let plistPath: String
        let executable: String
        let arguments: [String]
    }

    static let loginItems: [StartupItem] = [
        .init(name: "Docker Desktop", developer: "Docker Inc", label: "com.docker.helper", symbol: "shippingbox", signature: .notarized, runsAt: "At login", enabled: true, broken: false, isNew: false, managedBySystemSettings: true, plistPath: "Background Task Management", executable: "/Applications/Docker.app/Contents/MacOS/Docker", arguments: []),
        .init(name: "Telegram", developer: "Telegram FZ-LLC", label: "ru.keepcoder.Telegram", symbol: "paperplane", signature: .notarized, runsAt: "At login", enabled: true, broken: false, isNew: false, managedBySystemSettings: true, plistPath: "Background Task Management", executable: "/Applications/Telegram.app", arguments: []),
    ]

    static let backgroundItems: [StartupItem] = [
        .init(name: "Google Updater", developer: "Google LLC", label: "com.google.GoogleUpdater.wake", symbol: "arrow.triangle.2.circlepath", signature: .signed, runsAt: "Every hour", enabled: true, broken: false, isNew: true, managedBySystemSettings: false, plistPath: "~/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist", executable: "~/Library/Application Support/Google/GoogleUpdater/Current/GoogleUpdater.app", arguments: ["--wake-all"]),
        .init(name: "com.example.updater", developer: "Unknown", label: "com.example.updater", symbol: "questionmark.app", signature: .unsigned, runsAt: "Always", enabled: true, broken: true, isNew: true, managedBySystemSettings: false, plistPath: "~/Library/LaunchAgents/com.example.updater.plist", executable: "~/Library/Application Support/ExampleUpdater/updater (missing)", arguments: ["--daemon"]),
        .init(name: "Figma Agent", developer: "Figma, Inc.", label: "com.figma.agent", symbol: "pencil.and.outline", signature: .notarized, runsAt: "At login", enabled: false, broken: false, isNew: true, managedBySystemSettings: false, plistPath: "~/Library/LaunchAgents/com.figma.agent.plist", executable: "~/Library/Application Support/Figma/FigmaAgent.app", arguments: []),
    ]

    static let systemItems: [StartupItem] = [
        .init(name: "Docker vmnetd", developer: "Docker Inc", label: "com.docker.vmnetd", symbol: "network", signature: .notarized, runsAt: "Always", enabled: true, broken: false, isNew: false, managedBySystemSettings: false, plistPath: "/Library/LaunchDaemons/com.docker.vmnetd.plist", executable: "/Library/PrivilegedHelperTools/com.docker.vmnetd", arguments: []),
        .init(name: "Parallels service", developer: "Parallels International", label: "com.parallels.desktop.launchdaemon", symbol: "pause.rectangle", signature: .notarized, runsAt: "Always", enabled: true, broken: false, isNew: false, managedBySystemSettings: false, plistPath: "/Library/LaunchDaemons/com.parallels.desktop.launchdaemon.plist", executable: "/Library/PrivilegedHelperTools/com.parallels.desktop.launchdaemon", arguments: ["--launchd"]),
    ]

    // MARK: Maintenance (WP6)

    struct MaintenanceTask: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let description: String
        let whenToUse: String
        let requiresAdmin: Bool
        let lastRun: String
        let recommended: Bool
        let note: String?
        let command: String
    }

    static let maintenance: [MaintenanceTask] = [
        .init(id: "snapshots", title: "Thin Time Machine snapshots", symbol: "clock.arrow.2.circlepath", description: "Removes local Time Machine snapshots. 6 snapshots, about 21 GB.", whenToUse: "Disk is almost full and purgeable space is large.", requiresAdmin: true, lastRun: "Never", recommended: true, note: nil, command: "tmutil thinlocalsnapshots / 21000000000 4"),
        .init(id: "dns", title: "Flush DNS cache", symbol: "network", description: "Clears cached DNS lookups.", whenToUse: "A site does not open after a DNS change.", requiresAdmin: true, lastRun: "3 weeks ago", recommended: false, note: nil, command: "dscacheutil -flushcache; killall -HUP mDNSResponder"),
        .init(id: "spotlight", title: "Reindex Spotlight", symbol: "magnifyingglass", description: "Rebuilds the Spotlight index for the startup disk.", whenToUse: "Search misses files you know exist.", requiresAdmin: true, lastRun: "Never", recommended: false, note: "Indexing takes a while and uses CPU.", command: "mdutil -E /"),
        .init(id: "purgeable", title: "Free up purgeable space", symbol: "internaldrive", description: "Thins snapshots and evicts downloaded iCloud files.", whenToUse: "Apps say the disk is full but Finder shows free space.", requiresAdmin: true, lastRun: "Never", recommended: false, note: nil, command: "tmutil thinlocalsnapshots / 999999999999 4"),
        .init(id: "ram", title: "Free up RAM", symbol: "memorychip", description: "Purges the file cache.", whenToUse: "Rarely useful on modern macOS.", requiresAdmin: true, lastRun: "Never", recommended: false, note: "Honest note: the cache refills, and apps may get slower for a bit.", command: "purge"),
        .init(id: "mail", title: "Speed up Mail", symbol: "envelope", description: "Rebuilds the Mail envelope index. Mail must be closed.", whenToUse: "Mail search is slow or broken.", requiresAdmin: false, lastRun: "Never", recommended: false, note: nil, command: "rm ~/Library/Mail/V10/MailData/Envelope Index*"),
        .init(id: "permissions", title: "Reset home folder permissions", symbol: "person.badge.key", description: "Resets ownership and permissions in your home folder.", whenToUse: "Files in your home folder say you have no access.", requiresAdmin: true, lastRun: "Never", recommended: false, note: nil, command: "diskutil resetUserPermissions / $(id -u)"),
        .init(id: "periodic", title: "Run periodic scripts", symbol: "calendar.badge.clock", description: "Runs the daily, weekly and monthly maintenance scripts.", whenToUse: "Kept for parity; macOS runs these itself.", requiresAdmin: true, lastRun: "Never", recommended: false, note: nil, command: "periodic daily weekly monthly"),
    ]

    // MARK: Privacy (WP8)

    struct BrowserData: Identifiable {
        let id = UUID()
        let name: String
        let symbol: String
        let running: Bool
        let types: [(name: String, detail: String)]
    }

    static let browsers: [BrowserData] = [
        .init(name: "Safari", symbol: "safari", running: true, types: [("History", "18,402 visits"), ("Cookies", "1,214 sites"), ("Cache", "640 MB"), ("Downloads list", "312 entries"), ("Autofill", "88 entries")]),
        .init(name: "Google Chrome", symbol: "globe", running: false, types: [("History", "42,118 visits"), ("Cookies", "2,906 sites"), ("Cache", "1.2 GB"), ("Downloads list", "640 entries"), ("Autofill", "214 entries")]),
        .init(name: "Arc", symbol: "globe.europe.africa", running: false, types: [("History", "9,880 visits"), ("Cookies", "812 sites"), ("Cache", "410 MB"), ("Downloads list", "120 entries"), ("Autofill", "40 entries")]),
        .init(name: "Firefox", symbol: "flame", running: false, types: [("History", "2,210 visits"), ("Cookies", "320 sites"), ("Cache", "96 MB"), ("Downloads list", "44 entries"), ("Autofill", "12 entries")]),
    ]

    static let wifiNetworks = ["Home-5G", "Dublin Airport Free WiFi", "Starbucks", "Hotel Riverside", "eduroam", "Office-Guest"]

    static let appPermissions: [(type: String, symbol: String, apps: [String])] = [
        ("Camera", "camera", ["Zoom", "Telegram", "Google Chrome"]),
        ("Microphone", "mic", ["Zoom", "Telegram", "Google Chrome", "Docker"]),
        ("Screen Recording", "rectangle.dashed.badge.record", ["Zoom", "Figma", "CleanShot X"]),
        ("Full Disk Access", "externaldrive.badge.checkmark", ["Terminal", "Visual Studio Code"]),
        ("Accessibility", "accessibility", ["Raycast", "Rectangle", "Docker"]),
    ]

    // MARK: Security (WP10)

    struct ProtectionStatus: Identifiable {
        let id = UUID()
        let name: String
        let ok: Bool
        let detail: String
    }

    static let protection: [ProtectionStatus] = [
        .init(name: "System Integrity Protection", ok: true, detail: "Enabled. Protects system files from modification."),
        .init(name: "Gatekeeper", ok: true, detail: "App Store and identified developers."),
        .init(name: "FileVault", ok: true, detail: "Startup disk is encrypted."),
        .init(name: "Firewall", ok: false, detail: "Off. Turn it on if you use public networks."),
        .init(name: "XProtect", ok: true, detail: "Version 5312, updated 2 days ago."),
        .init(name: "Automatic security updates", ok: true, detail: "Security responses and system files install automatically."),
    ]

    struct PersistenceItem: Identifiable {
        let id = UUID()
        let name: String
        let kind: String
        let path: String
        let signature: Signature
    }

    static let persistence: [PersistenceItem] = [
        .init(name: "com.example.updater", kind: "Launch agent", path: "~/Library/LaunchAgents/com.example.updater.plist", signature: .unsigned),
        .init(name: "Google Updater", kind: "Launch agent", path: "~/Library/LaunchAgents/com.google.GoogleUpdater.wake.plist", signature: .signed),
        .init(name: "Docker vmnetd", kind: "Launch daemon", path: "/Library/LaunchDaemons/com.docker.vmnetd.plist", signature: .notarized),
        .init(name: "Parallels networking", kind: "System extension", path: "com.parallels.desktop.networkextension", signature: .notarized),
        .init(name: "1Password", kind: "Browser extension", path: "Chrome · aeblfdkhhhdcdjpifhhbdiojplfjncoa", signature: .signed),
        .init(name: "Work Wi-Fi", kind: "Configuration profile", path: "com.example.wifi.profile", signature: .signed),
    ]

    // MARK: History

    static let historyRecords: [OperationRecord] = [
        .init(date: daysAgo(0.02), module: .junk, mode: .trash, dryRun: false, succeededCount: 1284, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(9.6), bytesMeasured: gb(9.1), paths: ["~/Library/Caches/com.spotify.client", "~/Library/Developer/Xcode/DerivedData/CleanAnalog-gfhdkqzbx", "~/.npm/_cacache"], failures: []),
        .init(date: daysAgo(3), module: .uninstaller, mode: .trash, dryRun: false, succeededCount: 6, failedCount: 0, skippedCount: 1,
              bytesEstimated: 920 * M, bytesMeasured: 900 * M, paths: ["/Applications/Zoom.app", "~/Library/Application Support/zoom.us"], failures: []),
        .init(date: daysAgo(9), module: .largeFiles, mode: .trash, dryRun: false, succeededCount: 3, failedCount: 1, skippedCount: 0,
              bytesEstimated: gb(6.8), bytesMeasured: gb(6.7), paths: ["~/Movies/old-capture.mov", "~/Downloads/macOS-installer.dmg"],
              failures: [RemoveFailure(itemID: "x", path: "~/Downloads/locked.dmg", message: "File is in use")]),
        .init(date: daysAgo(21), module: .junk, mode: .delete, dryRun: false, succeededCount: 412, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(4.1), bytesMeasured: gb(3.8), paths: ["~/Library/Developer/Xcode/DerivedData"], failures: []),
        .init(date: daysAgo(34), module: .junk, mode: .trash, dryRun: true, succeededCount: 98, failedCount: 0, skippedCount: 0,
              bytesEstimated: gb(1.2), bytesMeasured: nil, paths: ["~/Library/Logs"], failures: []),
    ]

    // MARK: Space Map (WP2)

    static let diskTree: DiskNode = {
        func n(_ name: String, _ gb: Double, _ items: Int, _ kids: [DiskNode] = [], locked: Bool = false, file: Bool = false, note: String? = nil) -> DiskNode {
            DiskNode(name: name, size: Int64(gb * 1e9), itemCount: items, children: kids, isLocked: locked, isFile: file, note: note)
        }
        return n("alex", 347, 1_284_112, [
            n("Library", 142, 612_400, [n("Application Support", 46, 98_210), n("Containers", 38, 201_338), n("Developer", 28, 188_020),
                                         n("Group Containers", 11, 40_221), n("Caches", 9, 62_118), n("Mail", 6, 0, locked: true), n("Other", 4, 22_493)]),
            n("Parallels", 64, 3, [n("Windows 11.pvm", 64, 3, file: true)]),
            n("Developer", 48, 402_331, [n("ml-sandbox", 21, 88_120), n("telemetry-api", 14, 210_554), n("cleananalog", 6, 61_200), n("rust-cli", 4, 39_012), n("Other", 3, 3_445)]),
            n("Documents", 31, 18_233, [n("Archive", 14, 9_120), n("Power BI", 9, 211), n("Diploma", 2, 88), n("Other", 6, 8_814)]),
            n("Movies", 22, 61, [n("Screen Recordings", 18, 42), n("Other", 4, 19)]),
            n("Downloads", 18, 1_320, [n("Other", 8.9, 1_301), n("Installers", 6, 18), n("ubuntu-24.04-desktop-arm64.iso", 3.1, 1, file: true)]),
            n("Pictures", 12, 41_200, [n("Photos Library", 11, 41_012, file: true, note: "Managed by Photos"), n("Other", 1, 188)]),
            n("Desktop", 6, 512),
            n("Music", 4, 2_210),
        ])
    }()

    // MARK: Monitor (WP5)

    struct ProcessRow: Identifiable {
        let id = UUID()
        let name: String
        let cpu: Double
        let memory: Int64
        let user: String
        let symbol: String
        var isOwn: Bool { user == "alex" }
    }

    static let processes: [ProcessRow] = [
        .init(name: "Docker Desktop", cpu: 9.2, memory: gb(3.1), user: "alex", symbol: "shippingbox.fill"),
        .init(name: "WindowServer", cpu: 3.4, memory: 640 * M, user: "_windowserver", symbol: "display"),
        .init(name: "Xcode", cpu: 3.1, memory: gb(2.4), user: "alex", symbol: "hammer.fill"),
        .init(name: "Safari", cpu: 2.8, memory: gb(1.6), user: "alex", symbol: "safari.fill"),
        .init(name: "Figma", cpu: 2.2, memory: gb(1.2), user: "alex", symbol: "pencil.and.outline"),
        .init(name: "kernel_task", cpu: 1.9, memory: gb(3.2), user: "root", symbol: "gearshape.fill"),
        .init(name: "Telegram", cpu: 0.8, memory: 420 * M, user: "alex", symbol: "paperplane.fill"),
    ]
}

/// Space Map tree node. WP2 replaces the sample tree with `DiskTreeService` output.
struct DiskNode: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let size: Int64
    let itemCount: Int
    let children: [DiskNode]
    let isLocked: Bool
    let isFile: Bool
    let note: String?

    var canDrill: Bool { !children.isEmpty && !isLocked }
    var sortedChildren: [DiskNode] { children.sorted { $0.size > $1.size } }
}
