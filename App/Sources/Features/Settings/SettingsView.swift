import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.18. General, Cleanup, Exclusions, Permissions, Schedule, Advanced.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(LargeFilesModel.thresholdKey) private var largeFileThreshold = LargeFilesModel.defaultThreshold

    var body: some View {
        @Bindable var settings = app.settings
        VStack(spacing: 0) {
            ModuleHeader("Settings", subtitle: "How CleanAnalog behaves, what it never touches, and what it is allowed to do.")
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    group("General") {
                        LaunchAtLoginRow()
                        ToggleRow("Show menu bar icon", detail: "CPU, memory, disk and quick actions", symbol: "menubar.rectangle", isOn: $settings.showMenuBarIcon)
                        HStack {
                            Image(systemName: "circle.lefthalf.filled").foregroundStyle(Palette.textSecondary).frame(width: 20)
                            Text("Appearance").font(Typo.body)
                            Spacer()
                            SegmentedPill(ThemePreference.allCases.map { ($0, $0.title, nil) }, selection: $settings.theme)
                        }
                        .padding(.vertical, 8)
                        HStack {
                            Image(systemName: settings.navigationStyle.symbol).foregroundStyle(Palette.textSecondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Navigation").font(Typo.body)
                                Text("Sidebar with every module, section tabs on top, or a floating dock").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            }
                            Spacer()
                            SegmentedPill(NavigationStyle.allCases.map { ($0, $0.title, $0.symbol) },
                                          selection: Binding(get: { settings.navigationStyle },
                                                             set: { new in withAnimation(Motion.rebuild) { settings.navigationStyle = new } }))
                        }
                        .padding(.vertical, 8)
                        HStack {
                            Image(systemName: settings.menuBarStyle.symbol).foregroundStyle(Palette.textSecondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Menu bar window").font(Typo.body)
                                Text("Layout of the window under the menu bar icon. Light or dark follows the system.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            }
                            Spacer()
                            SegmentedPill(MenuBarStyle.allCases.map { ($0, $0.title, nil) }, selection: $settings.menuBarStyle)
                        }
                        .padding(.vertical, 8)
                        HStack(alignment: .center) {
                            Image(systemName: "app.badge").foregroundStyle(Palette.textSecondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("App icon").font(Typo.body)
                                Text("Changes the Dock icon right away. Light or dark follows the system.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            }
                            Spacer()
                            AppIconPicker(selection: $settings.appIcon)
                        }
                        .padding(.vertical, 8)
                    }
                    group("Cleanup") {
                        ToggleRow("Dry run", detail: "Cleanups only report what they would do. Recommended until each module is verified.", symbol: "eye", isOn: $settings.dryRun)
                        ToggleRow("Delete rebuildable caches permanently", detail: "Off: everything goes to Trash. On: caches marked \"delete\" in the rules skip the Trash.", symbol: Symbol.trash, isOn: $settings.safeItemsDeletePermanently)
                        ToggleRow("Don't ask again for Safe items", detail: "Skip the confirmation when only Safe items are selected", symbol: Symbol.checkCircle, isOn: $settings.dontAskForSafe)
                        HStack {
                            Image(systemName: Symbol.largeFiles).foregroundStyle(Palette.textSecondary).frame(width: 20)
                            Text("Large file threshold").font(Typo.body)
                            Spacer()
                            FilterMenu("", options: [(50_000_000, "50 MB"), (100_000_000, "100 MB"), (500_000_000, "500 MB"), (1_000_000_000, "1 GB")], selection: $largeFileThreshold)
                                .help("Smallest file Large & Old Files looks for. Applies from the next scan.")
                        }
                        .padding(.vertical, 8)
                    }
                    group("Exclusions", detail: "Paths CleanAnalog never touches, in any module.") {
                        if settings.exclusions.isEmpty {
                            Text("No exclusions yet.").font(Typo.caption).foregroundStyle(Palette.textTertiary).padding(.vertical, 8)
                        }
                        ForEach(settings.exclusions, id: \.self) { path in
                            HStack {
                                Image(systemName: Symbol.folder).foregroundStyle(Palette.textSecondary).frame(width: 20)
                                Text(path).font(Typo.mono)
                                Spacer()
                                Button { settings.exclusions.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                                    .accessibilityLabel("Remove exclusion")
                                    .buttonStyle(.plain).foregroundStyle(Palette.textTertiary)
                            }
                            .padding(.vertical, 6)
                        }
                        Button { addExclusion() } label: { Label("Add folder…", systemImage: "plus") }
                            .buttonStyle(CAButtonStyle(.secondary, size: .small))
                            .padding(.vertical, 6)
                    }
                    group("Permissions") {
                        permissionRow("Full Disk Access", status: app.fullDiskAccess, detail: "Needed for Mail, Safari, the Trash and iOS backups") {
                            app.openFullDiskAccess()
                        }
                        permissionRow("Automation", status: .unknown, detail: "Asked the first time an app needs to be quit") {
                            SystemSettings.open(.automation)
                        }
                        permissionRow("Administrator tasks", status: .unknown, detail: "Uses the standard macOS password prompt per task") {}
                        Button("Show onboarding again") { app.showOnboarding = true }
                            .buttonStyle(CAButtonStyle(.plain, size: .small)).padding(.vertical, 6)
                    }
                    group("Schedule") { ScheduleSettingsRows() }
                    group("Notifications", detail: "Low disk, memory pressure, busy CPU, startup items and junk.") { NotificationSettingsRows() }
                    group("Advanced") {
                        ToggleRow("Demo data", detail: "Use a fake home folder with the design's sample data. Nothing real is scanned or touched.",
                                  symbol: "theatermasks", isOn: Binding(get: { settings.demoData }, set: { settings.demoData = $0; app.reloadEnvironment() }))
                        HStack {
                            Image(systemName: "doc.text").foregroundStyle(Palette.textSecondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Operation log").font(Typo.body)
                                Text("~/Library/Logs/CleanAnalog/operations.jsonl").font(Typo.monoSmall).foregroundStyle(Palette.textTertiary)
                            }
                            Spacer()
                            Button("Open log folder") { openLogFolder() }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                        }
                        .padding(.vertical, 8)
                    }
                    Text("CleanAnalog 0.1.0 · rules v1 · \(app.env.rules.count) cleanup rules")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func group<Content: View>(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PageSectionTitle(title: title, detail: detail)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, Space.m)
                .padding(.vertical, 4)
                .tideSurface(radius: Radius.card)
        }
    }

    private func permissionRow(_ title: String, status: PermissionStatus, detail: String, fix: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: status == .granted ? Symbol.checkCircleFill : status == .denied ? "xmark.circle.fill" : "circle.dotted")
                .foregroundStyle(status == .granted ? Palette.riskSafe : status == .denied ? Palette.riskReview : Palette.textTertiary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.body)
                Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            Spacer()
            if status != .granted {
                Button("Fix…", action: fix).buttonStyle(CAButtonStyle(.secondary, size: .small))
            }
        }
        .padding(.vertical, 8)
    }

    private func addExclusion() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = panel.urls.map { PathFormat.abbreviated($0.path, home: home) }
        app.settings.exclusions = Array(Set(app.settings.exclusions + paths)).sorted()
    }

    private func openLogFolder() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CleanAnalog")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

/// Four icon tiles; the chosen one gets a sliding sea-teal ring.
private struct AppIconPicker: View {
    @Binding var selection: AppIconStyle
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var ring

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AppIconStyle.allCases) { style in
                let on = selection == style
                Button {
                    withAnimation(Motion.highlight) { selection = style }
                } label: {
                    VStack(spacing: 4) {
                        Group {
                            if let image = AppIconController.image(for: style, dark: colorScheme == .dark) {
                                Image(nsImage: image).resizable().interpolation(.high)
                            } else {
                                Image(systemName: "app.dashed").resizable().foregroundStyle(Palette.textTertiary)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .scaleEffect(on ? 1 : 0.92)
                        .padding(4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Palette.accent, lineWidth: 2)
                                    .matchedGeometryEffect(id: "ring", in: ring)
                            }
                        }
                        Text(style.title).font(Typo.caption)
                            .foregroundStyle(on ? Palette.accentText : Palette.textSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(style.title) icon")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
