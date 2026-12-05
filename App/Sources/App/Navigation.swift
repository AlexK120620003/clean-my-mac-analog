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

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebarVisible = true

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            if sidebarVisible {
                SidebarView(sidebarVisible: $sidebarVisible)
                    .transition(.move(edge: .leading))
            }
            ZStack(alignment: .topLeading) {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !sidebarVisible {
                    Button { withAnimation(.easeOut(duration: 0.2)) { sidebarVisible = true } } label: {
                        Image(systemName: Symbol.sidebar).font(.system(size: 15)).foregroundStyle(Palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 84)
                    .padding(.top, 18)
                }
            }
        }
        .background(Palette.backgroundPrimary)
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast.text, undo: toast.undo.map { undo in { model.toast = nil; undo() } },
                          secondaryTitle: toast.secondaryTitle, secondary: toast.secondary)
                    .padding(.bottom, 76)
                    .padding(.leading, sidebarVisible ? Metrics.sidebarWidth : 0)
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

    var body: some View {
        VStack(spacing: 0) {
            // 52 pt title area: the window's traffic lights sit here (hidden title bar).
            HStack {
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
                                Text(title)
                                    .font(Typo.caption2)
                                    .foregroundStyle(Palette.textTertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 2)
                                    .padding(.bottom, 4)
                            }
                            ForEach(section.1) { item in
                                SidebarRow(item: item, isActive: model.selection == item, badge: badge(for: item)) {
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

    private func badge(for item: SidebarItem) -> String? {
        if item == .junk, let result = model.junk.result {
            return ByteFormat.string(result.totalBytes)
        }
        if item == .maintenance { return model.maintenance.sidebarBadge }
        if item == .emailCleanup { return model.emailCleanup.sidebarBadge }
        if item == .updates { return model.updates.sidebarBadge }
        if item == .leftovers { return model.leftovers.sidebarBadge }
        if item == .duplicates {
            return model.duplicates.result != nil && model.duplicates.wastedBytes > 0 ? ByteFormat.string(model.duplicates.wastedBytes) : nil
        }
        if item == .startupItems {
            // Real "new since last visit" count once the items were read (Smart Scan or the screen).
            let n = model.startup.newIDs.count
            return model.startup.hasLoaded && n > 0 ? "\(n) new" : nil
        }
        // Cloud and Security still show sample data (WP10/WP13), so they get no badge:
        // a fake size in the sidebar would look like a real reading.
        return nil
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
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
        .padding(10)
    }
}

private struct SidebarRow: View {
    let item: SidebarItem
    let isActive: Bool
    let badge: String?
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
                    .font(Typo.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge {
                    Text(badge)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isActive ? Palette.accentText : Palette.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isActive ? Palette.accentSoft : hovering ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.row))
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
            .overlay(RoundedRectangle(cornerRadius: Radius.row).strokeBorder(Palette.separatorStrong))
            .help("This screen shows sample data until its work package is built.")
    }
}
