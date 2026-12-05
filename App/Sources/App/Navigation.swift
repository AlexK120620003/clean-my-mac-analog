import CleanCoreKit
import CleanUI
import SwiftUI

/// Sidebar entries, grouped as in the mockups (CA Sidebar).
enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview, junk, largeFiles, duplicates, downloads, aiClutter, cloud, emailCleanup
    case spaceMap
    case uninstaller, updates, leftovers
    case startupItems, maintenance, monitor, browsers
    case privacy, permissions, security
    case screenCleaning
    case history, settings

    var id: String { rawValue }

    var module: ModuleID { ModuleID(rawValue: rawValue) ?? .overview }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .junk: "System Junk"
        case .largeFiles: "Large & Old Files"
        case .duplicates: "Duplicates"
        case .downloads: "Downloads"
        case .aiClutter: "AI Clutter"
        case .cloud: "Cloud"
        case .emailCleanup: "Email Cleanup"
        case .spaceMap: "Space Map"
        case .uninstaller: "Uninstaller"
        case .updates: "Updates"
        case .leftovers: "Leftovers"
        case .startupItems: "Startup Items"
        case .maintenance: "Maintenance"
        case .monitor: "Monitor"
        case .browsers: "Browsers"
        case .privacy: "Privacy"
        case .permissions: "App Permissions"
        case .security: "Security"
        case .screenCleaning: "Screen Cleaning"
        case .history: "History"
        case .settings: "Settings"
        }
    }

    /// App Permissions and Screen Cleaning have no ModuleID of their own
    /// (App Permissions resets are logged under Privacy).
    var symbol: String {
        switch self {
        case .permissions: "lock.shield"
        case .screenCleaning: "display"
        default: Symbol.module(module)
        }
    }

    static let sections: [(String?, [SidebarItem])] = [
        (nil, [.overview]),
        ("Cleanup", [.junk, .largeFiles, .duplicates, .downloads, .aiClutter, .cloud, .emailCleanup]),
        (nil, [.spaceMap]),
        ("Applications", [.uninstaller, .updates, .leftovers]),
        ("Performance", [.startupItems, .maintenance, .monitor, .browsers]),
        ("Protection", [.privacy, .permissions, .security]),
        ("Tools", [.screenCleaning]),
        (nil, [.history, .settings]),
    ]
}

/// Top-level sections for the Tabs and Dock navigation styles. History, Settings and Screen
/// Cleaning sit apart as utility buttons.
enum NavSection: String, CaseIterable, Identifiable {
    case overview, cleanup, spaceMap, applications, performance, protection

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .cleanup: "Cleanup"
        case .spaceMap: "Space Map"
        case .applications: "Applications"
        case .performance: "Performance"
        case .protection: "Protection"
        }
    }

    /// Short label under dock icons.
    var shortTitle: String {
        switch self {
        case .overview: "Overview"
        case .cleanup: "Cleanup"
        case .spaceMap: "Space"
        case .applications: "Apps"
        case .performance: "Speed"
        case .protection: "Protect"
        }
    }

    var symbol: String {
        switch self {
        case .overview: SidebarItem.overview.symbol
        case .cleanup: "sparkles"
        case .spaceMap: SidebarItem.spaceMap.symbol
        case .applications: "square.stack.3d.up"
        case .performance: "bolt.horizontal"
        case .protection: "lock.shield"
        }
    }

    var items: [SidebarItem] {
        switch self {
        case .overview: [.overview]
        case .cleanup: [.junk, .largeFiles, .duplicates, .downloads, .aiClutter, .cloud, .emailCleanup]
        case .spaceMap: [.spaceMap]
        case .applications: [.uninstaller, .updates, .leftovers]
        case .performance: [.startupItems, .maintenance, .monitor, .browsers]
        case .protection: [.privacy, .permissions, .security]
        }
    }

    static let utilities: [SidebarItem] = [.screenCleaning, .history, .settings]
}

extension SidebarItem {
    var navSection: NavSection? { NavSection.allCases.first { $0.items.contains(self) } }
}

extension AppModel {
    /// Size or count shown next to a module in every navigation style.
    func badge(for item: SidebarItem) -> String? {
        if item == .junk, let result = junk.result {
            return ByteFormat.string(result.totalBytes)
        }
        if item == .maintenance { return maintenance.sidebarBadge }
        if item == .emailCleanup { return emailCleanup.sidebarBadge }
        if item == .updates { return updates.sidebarBadge }
        if item == .leftovers { return leftovers.sidebarBadge }
        if item == .duplicates {
            return duplicates.result != nil && duplicates.wastedBytes > 0 ? ByteFormat.string(duplicates.wastedBytes) : nil
        }
        if item == .startupItems {
            // Real "new since last visit" count once the items were read (Smart Scan or the screen).
            let n = startup.newIDs.count
            return startup.hasLoaded && n > 0 ? "\(n) new" : nil
        }
        // Cloud and Security still show sample data (WP10/WP13), so they get no badge:
        // a fake size in the sidebar would look like a real reading.
        return nil
    }

    /// The first badge among a section's modules (Cleanup shows the junk size).
    func badge(for section: NavSection) -> String? {
        section.items.lazy.compactMap { self.badge(for: $0) }.first
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebarVisible = true

    private var style: NavigationStyle { model.settings.navigationStyle }

    var body: some View {
        @Bindable var model = model
        chrome
            .background(TideWindowBackground())
            .ignoresSafeArea()
            .animation(Motion.screen, value: model.selection)
            .environment(\.centersContentColumn, style != .sidebar)
            .animation(Motion.rebuild, value: style)
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    ToastView(toast.text, undo: toast.undo.map { undo in { model.toast = nil; undo() } },
                              secondaryTitle: toast.secondaryTitle, secondary: toast.secondary)
                        .padding(.bottom, style == .dock ? 150 : 76)
                        .padding(.leading, style == .sidebar && sidebarVisible ? Metrics.sidebarWidth : 0)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.toast?.id)
            .sheet(isPresented: $model.showOnboarding) {
                OnboardingView()
                    .environment(model)
                    .preferredColorScheme(model.settings.theme.colorScheme)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshSystemState()
            }
    }

    /// One layout for all three styles, so switching only moves the chrome: the sidebar slides in
    /// from the left, tabs drop from the top, the dock rises from the bottom, and the screen in
    /// the middle keeps its identity and reflows with a short "rebuild" pulse.
    private var chrome: some View {
        VStack(spacing: 0) {
            if style == .tabs {
                TopTabsBar()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if style == .dock {
                // Room for the traffic lights: the window has no title bar.
                Color.clear.frame(height: 30)
            }
            HStack(spacing: 0) {
                if style == .sidebar && sidebarVisible {
                    SidebarView(sidebarVisible: $sidebarVisible)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                ZStack(alignment: .topLeading) {
                    animatedDetail
                        .rebuildPulse(trigger: style)
                    if style == .sidebar && !sidebarVisible {
                        Button { withAnimation(.easeOut(duration: 0.2)) { sidebarVisible = true } } label: {
                            Image(systemName: Symbol.sidebar).font(.system(size: 15)).foregroundStyle(Palette.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 84)
                        .padding(.top, 18)
                    }
                }
            }
            if style == .dock {
                DockBar()
                    .padding(.top, 6)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// The selected screen, cross-fading and rising slightly when the selection changes.
    private var animatedDetail: some View {
        ZStack {
            detail
                .id(model.selection)
                .transition(.tideScreen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .overview: OverviewView()
        case .junk: JunkView()
        case .largeFiles: LargeFilesView()
        case .duplicates: DuplicatesView()
        case .downloads: DownloadsView()
        case .aiClutter: AIClutterView()
        case .cloud: CloudView()
        case .emailCleanup: EmailCleanupView()
        case .spaceMap: SpaceMapView()
        case .uninstaller: UninstallerView()
        case .updates: UpdatesView()
        case .leftovers: LeftoversView()
        case .startupItems: StartupItemsView()
        case .maintenance: MaintenanceView()
        case .monitor: MonitorView()
        case .browsers: BrowserCareView()
        case .privacy: PrivacyView()
        case .permissions: AppPermissionsView()
        case .security: SecurityView()
        case .screenCleaning: ScreenCleaningView()
        case .history: HistoryView()
        case .settings: SettingsView()
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var sidebarVisible: Bool
    @Namespace private var highlight

    var body: some View {
        VStack(spacing: 0) {
            // 52 pt title area: the window's traffic lights sit here (hidden title bar).
            HStack(spacing: 8) {
                Spacer().frame(width: 62)
                TideEmblem(size: 20).help("CleanAnalog")
                Spacer()
                Button { withAnimation(.easeOut(duration: 0.2)) { sidebarVisible = false } } label: {
                    Image(systemName: Symbol.sidebar).font(.system(size: 15)).foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Hide sidebar")
            }
            .padding(.horizontal, 18)
            .frame(height: 52)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(SidebarItem.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 1) {
                            if let title = section.0 {
                                Text(title.uppercased())
                                    .font(Typo.caption2)
                                    .tracking(0.8)
                                    .foregroundStyle(Palette.textTertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 2)
                                    .padding(.bottom, 4)
                            }
                            ForEach(section.1) { item in
                                SidebarRow(item: item, isActive: model.selection == item, badge: model.badge(for: item), highlight: highlight) {
                                    model.selection = item
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            }

            diskMeter
        }
        .frame(width: Metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(Palette.backgroundSidebar)
        .trailingHairline()
    }

    private var diskMeter: some View {
        let volume = model.volume
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: Symbol.disk).font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                Text(volume?.name ?? "Macintosh HD").frame(maxWidth: .infinity, alignment: .leading)
                Text("\(ByteFormat.string(volume?.availableBytes ?? 0)) free")
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
            }
            .font(Typo.caption)
            .foregroundStyle(Palette.textPrimary)
            MeterBar(volume?.usedFraction ?? 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .tideSurface(radius: Radius.card)
        .padding(10)
    }
}

private struct SidebarRow: View {
    let item: SidebarItem
    let isActive: Bool
    let badge: String?
    let highlight: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(isActive ? Palette.accentText : Palette.textSecondary)
                    .frame(width: 18)
                Text(item.title)
                    .font(isActive ? Typo.bodyMedium : Typo.body)
                    .foregroundStyle(isActive ? Palette.accentText : Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge {
                    Text(badge)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isActive ? Palette.accentText : Palette.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                if isActive {
                    Capsule().fill(Palette.accentSoft).matchedGeometryEffect(id: "active", in: highlight)
                } else if hovering {
                    Capsule().fill(Palette.fillTrack)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Small tag in module headers for screens that still show sample data.
struct SampleDataTag: View {
    var body: some View {
        Text("Sample data")
            .font(Typo.caption2)
            .foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .overlay(Capsule().strokeBorder(Palette.separatorStrong))
            .help("This screen shows sample data until its work package is built.")
    }
}
