import CleanCoreKit

/// Icon map from the mockups: Phosphor in the design files, SF Symbol in the app.
public enum Symbol {
    public static let overview = "gauge.with.dots.needle.67percent"
    public static let junk = "sparkles"
    public static let largeFiles = "doc.badge.clock"
    public static let duplicates = "square.on.square"
    public static let downloads = "arrow.down.circle"
    public static let aiClutter = "brain"
    public static let cloud = "icloud"
    public static let spaceMap = "square.grid.2x2"
    public static let uninstaller = "app.dashed"
    public static let updates = "arrow.down.app"
    public static let leftovers = "folder.badge.questionmark"
    public static let startupItems = "power"
    public static let maintenance = "wrench.and.screwdriver"
    public static let monitor = "waveform.path.ecg"
    public static let browsers = "globe"
    public static let emailCleanup = "envelope.badge.shield.half.filled"
    public static let privacy = "hand.raised"
    public static let security = "checkmark.shield"
    public static let history = "clock.arrow.circlepath"
    public static let settings = "gearshape"

    public static let riskSafe = "checkmark"
    public static let riskReview = "eye"
    public static let riskCaution = "exclamationmark.triangle"

    public static let trash = "trash"
    public static let reveal = "arrow.up.forward.square"
    public static let admin = "lock"
    public static let disk = "internaldrive"
    public static let cpu = "cpu"
    public static let memory = "memorychip"
    public static let battery = "battery.75percent"
    public static let network = "wifi"
    public static let basket = "basket"
    public static let rescan = "arrow.clockwise"
    public static let search = "magnifyingglass"
    public static let sidebar = "sidebar.left"
    public static let folder = "folder"
    public static let folders = "folder.fill.badge.plus"
    public static let file = "doc"
    public static let lockedFolder = "lock"
    public static let checkCircle = "checkmark.circle"
    public static let checkCircleFill = "checkmark.circle.fill"
    public static let arrowRight = "arrow.right"
    public static let smartScan = "sparkle"

    public static func module(_ id: ModuleID) -> String {
        switch id {
        case .overview: overview
        case .junk: junk
        case .largeFiles: largeFiles
        case .duplicates: duplicates
        case .downloads: downloads
        case .aiClutter: aiClutter
        case .cloud: cloud
        case .emailCleanup: emailCleanup
        case .spaceMap: spaceMap
        case .uninstaller: uninstaller
        case .updates: updates
        case .leftovers: leftovers
        case .startupItems: startupItems
        case .maintenance: maintenance
        case .monitor: monitor
        case .browsers: browsers
        case .privacy: privacy
        case .security: security
        case .history: history
        case .settings: settings
        }
    }
}
