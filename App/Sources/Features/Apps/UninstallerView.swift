import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.8. App list + detail drawer with leftovers grouped by location (WP3).
struct UninstallerView: View {
    @Environment(AppModel.self) private var app

    private var model: UninstallerModel { app.uninstaller }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Uninstaller", subtitle: "Remove apps together with their settings, caches and helpers.", meta: meta) {
                    if model.phase.isScanning {
                        Button("Cancel") { model.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
                    } else {
                        Button { model.startScan() } label: { Label(model.apps.isEmpty ? "Scan" : "Rescan", systemImage: Symbol.rescan) }
                            .buttonStyle(CAButtonStyle(.secondary))
                    }
                }
                if app.fullDiskAccess != .granted, !model.inaccessible.isEmpty {
                    PermissionCallout(
                        message: "\(model.inaccessible.count) app data locations were skipped, so some leftovers may be missing.",
                        action: app.openFullDiskAccess
                    )
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                }
                content
            }
            if let pending = model.pending, let report = model.reports[pending.appID] {
                UninstallConfirmDialog(
                    action: pending.action,
                    report: report,
                    items: model.items(for: pending.action, report: report),
                    isRunning: model.isRunning(report.app),
                    dryRun: app.settings.dryRun,
                    onCancel: { model.pending = nil },
                    onConfirm: { Task { await model.perform(pending, app: app) } }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.pending)
        .onAppear {
            if model.phase == .idle { model.startScan() }
        }
    }

    private var meta: String? {
        switch model.phase {
        case .listing: return "Looking for apps…"
        case let .sizing(done, total): return "Measuring \(done) of \(total) apps…"
        case .results:
            guard let date = model.scannedAt else { return nil }
            let total = model.reports.values.reduce(Int64(0)) { $0 + $1.totalBytes }
            return "\(model.apps.count) apps, \(ByteFormat.string(total)) · scanned \(date.formatted(.relative(presentation: .named)))"
                + (app.env.isDemo ? " · demo data" : "")
        default: return nil
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(symbol: Symbol.uninstaller, title: "Not scanned yet", message: "Scan to list your apps and the data they keep in your Library.",
                           actionTitle: "Scan", action: { model.startScan() })
        case .listing:
            ScanProgressPanel(title: "Looking for apps", progress: nil, onCancel: model.cancelScan)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case let .failed(message):
            ErrorStateView(message: message) { model.startScan() }
        case .sizing, .results:
            VStack(spacing: 0) {
                filterBar
                HStack(spacing: 0) {
                    appList
                    if let report = model.selectedReport {
                        AppDetailDrawer(report: report).frame(width: 360)
                    } else if let selected = model.selectedApp {
                        drawerPlaceholder(selected).frame(width: 360)
                    }
                }
            }
        }
    }

    private var filterBar: some View {
        @Bindable var model = app.uninstaller
        return HStack(spacing: 8) {
            FilterField("Search apps", text: $model.search).frame(width: 220)
            FilterMenu("Show", options: UninstallerModel.Filter.allCases.map { ($0, $0.rawValue) }, selection: $model.filter)
            FilterMenu("Sort", options: UninstallerModel.Sort.allCases.map { ($0, $0.rawValue) }, selection: $model.sort)
            Spacer()
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    private var appList: some View {
        VStack(spacing: 0) {
            TableHeader(columns: [Column("App"), Column("Source", 90), Column("Last used", 90), Column("Size", 70, .trailing)])
            let apps = model.visibleApps
            if apps.isEmpty {
                EmptyStateView(symbol: Symbol.search, title: "No apps match", message: "Try another filter or search.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(apps) { a in
                            AppRow(app: a, report: model.reports[a.id], isSelected: a.id == model.selectedAppID,
                                   isRunning: model.isRunning(a), showRealIcon: !self.app.env.isDemo)
                                .onTapGesture { model.select(a) }
                                .accessibleRow(isSelected: a.id == model.selectedAppID) { model.select(a) }
                                .contextMenu {
                                    Button("Reveal in Finder") { Finder.reveal([a.url]) }
                                }
                        }
                    }
                }
            }
        }
        .topHairline()
    }

    private func drawerPlaceholder(_ a: InstalledApp) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Looking for \(a.name)'s data…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }
}

// MARK: - List row

private struct AppRow: View {
    let app: InstalledApp
    let report: AppReport?
    let isSelected: Bool
    let isRunning: Bool
    let showRealIcon: Bool

    var body: some View {
        HoverRow(minHeight: 48, selected: isSelected) {
            AppIconView(app: app, size: 30, showRealIcon: showRealIcon)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(app.name).lineLimit(1)
                    if app.isProtected {
                        Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Palette.textTertiary)
                    }
                    if isRunning {
                        Circle().fill(Palette.riskSafe).frame(width: 6, height: 6).help("Running")
                    }
                }
                Text(app.version.map { "Version \($0)" } ?? app.bundleID).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Tag(text: app.source.title, tint: app.source.tagColor).frame(width: 90, alignment: .leading)
            Text(app.lastUsed.map { RelativeDay.string($0) } ?? "Unknown")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 90, alignment: .leading)
            Group {
                if let report {
                    Text(ByteFormat.string(report.totalBytes)).monospacedDigit()
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 70, alignment: .trailing)
        }
        .font(Typo.body)
    }
}

/// The app's real Finder icon, or an SF Symbol in demo mode (the fake bundles have no icon).
struct AppIconView: View {
    let app: InstalledApp
    let size: CGFloat
    let showRealIcon: Bool

    var body: some View {
        if showRealIcon {
            Image(nsImage: AppIconCache.icon(for: app.url))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: app.isProtected ? "lock.app" : "app")
                .font(.system(size: size * 0.55))
                .foregroundStyle(app.isProtected ? Palette.textTertiary : Palette.viz1)
                .frame(width: size, height: size)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: size * 0.23))
        }
    }
}

@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        if let icon = cache[url.path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = icon
        return icon
    }
}

// MARK: - Detail drawer

private struct AppDetailDrawer: View {
    @Environment(AppModel.self) private var app
    let report: AppReport
    @State private var hovered: ScanItem.ID?

    private var model: UninstallerModel { app.uninstaller }
    private var target: InstalledApp { report.app }
    private var homebrewReady: Bool { target.isHomebrew && app.env.apps.homebrew.isAvailable }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    header
                    HStack(spacing: Space.l) {
                        kv("App", ByteFormat.string(report.appBytes))
                        kv("Data", ByteFormat.string(report.dataBytes))
                        kv("Source", target.source.title)
                    }
                    if target.isProtected {
                        InfoCallout("Apple system apps are protected by System Integrity Protection and cannot be removed.", symbol: "lock")
                    } else {
                        notices
                        leftovers
                    }
                }
                .padding(Space.m)
            }
            if !target.isProtected { actions }
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppIconView(app: target, size: 44, showRealIcon: !app.env.isDemo)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(target.name).font(Typo.headline).lineLimit(1)
                    if model.isRunning(target) {
                        Tag(text: "Running", tint: Palette.riskSafe, background: Palette.riskSafeSoft)
                    }
                }
                Text([target.version, target.bundleID].compactMap { $0 }.joined(separator: " · "))
                    .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if !target.isDeletable {
            InfoCallout("An administrator owns this app (usually a .pkg install). Moving it needs admin rights, which arrive with the admin runner. You can still reset it.",
                        symbol: Symbol.admin, tint: Palette.riskReview, background: Palette.riskReviewSoft)
        }
        if homebrewReady {
            InfoCallout("Installed with Homebrew. Uninstalling through brew also runs the cask's own cleanup list and keeps Homebrew's records right.",
                        symbol: "mug")
        }
    }

    @ViewBuilder
    private var leftovers: some View {
        HStack {
            Text("Leftovers").font(Typo.bodyMedium)
            Spacer()
            let chosen = model.selectedLeftovers(report)
            Text("\(chosen.count) of \(report.leftovers.count) selected")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        if report.leftovers.isEmpty {
            Text("No leftovers found.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        ForEach(model.groups(report)) { group in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    CACheckbox(model.checkState(group.leftovers, in: report)) { model.toggleGroup(group.leftovers, in: report) }
                    Image(systemName: group.location.symbol).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).frame(width: 16)
                    Text(group.location.title).font(Typo.captionMedium)
                    Spacer()
                    Text(ByteFormat.string(group.leftovers.reduce(0) { $0 + $1.sizeBytes }))
                        .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                ForEach(group.leftovers) { leftover in
                    leftoverRow(leftover)
                }
            }
        }
    }

    private func leftoverRow(_ l: Leftover) -> some View {
        HStack(alignment: .top, spacing: 9) {
            CACheckbox(isOn: model.isSelected(l, in: report)) { model.toggle(l, in: report) }
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(l.url.lastPathComponent).font(Typo.body).lineLimit(1).truncationMode(.middle)
                    if l.item.requiresAdmin { Image(systemName: Symbol.admin).font(.system(size: 10)).foregroundStyle(Palette.riskReview).help("In /Library: needs admin rights, skipped for now") }
                    Spacer()
                    Text(ByteFormat.string(l.sizeBytes)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                Text(PathFormat.abbreviated(l.url.deletingLastPathComponent().path, home: app.env.fileSystem.homeDirectory.path))
                    .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                Text((l.confidence == .high ? "High confidence: " : "Low confidence: ") + l.item.reason)
                    .font(.system(size: 11)).foregroundStyle(l.confidence == .high ? Palette.riskSafe : Palette.riskReview)
                    .lineLimit(2)
            }
        }
        .padding(.leading, 24)
        .padding(.vertical, 3)
        .background(hovered == l.id ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.row))
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? l.id : (hovered == l.id ? nil : hovered) }
        .contextMenu {
            Button("Reveal in Finder") { Finder.reveal([l.url]) }
            Button(model.isSelected(l, in: report) ? "Deselect" : "Select") { model.toggle(l, in: report) }
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if homebrewReady {
                Button { model.request(.homebrew) } label: { Label("Uninstall with Homebrew (recommended)", systemImage: "mug") }
                    .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
            }
            HStack(spacing: 8) {
                Button("Reset") { model.request(.reset) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
                    .disabled(model.items(for: .reset, report: report).isEmpty)
                    .help("Keep the app, move its data to the Trash")
                Button { model.request(.uninstall) } label: { Label("Uninstall", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(homebrewReady ? .secondary : .primary, size: .large, fullWidth: true))
                    .disabled(!target.isDeletable)
                    .help(target.isDeletable ? "Move the app and the selected leftovers to the Trash" : "Needs admin rights")
            }
            .disabled(model.busy != nil)
            Text(app.settings.dryRun ? "Dry run is on: nothing will be changed." : "Everything goes to the Trash, so you can put it back.")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        .padding(Space.s)
        .topHairline()
    }

    private func kv(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            Text(v).font(Typo.bodyMedium.monospacedDigit())
        }
    }
}

// MARK: - Confirmation

private struct UninstallConfirmDialog: View {
    let action: UninstallerModel.Action
    let report: AppReport
    let items: [ScanItem]
    let isRunning: Bool
    let dryRun: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var name: String { report.app.name }
    private var adminItems: [ScanItem] { items.filter(\.requiresAdmin) }
    private var bytes: Int64 { action == .homebrew ? report.totalBytes : items.filter { !$0.requiresAdmin }.reduce(0) { $0 + $1.sizeBytes } }

    private var title: String {
        let prefix = dryRun ? "Simulate: " : ""
        switch action {
        case .uninstall: return prefix + "Uninstall \(name)?"
        case .reset: return prefix + "Reset \(name)?"
        case .homebrew: return prefix + "Uninstall \(name) with Homebrew?"
        }
    }

    private var message: String {
        // Dry run: say what would happen, not what happens.
        if dryRun {
            switch action {
            case .uninstall:
                return "Dry run: nothing will change. Without it, the app and \(CountFormat.items(items.count - 1)) of its data, about \(ByteFormat.string(bytes)), would go to the Trash."
            case .reset:
                return "Dry run: nothing will change. Without it, \(CountFormat.items(items.count)) of \(name)'s data, about \(ByteFormat.string(bytes)), would go to the Trash and the app would start fresh."
            case .homebrew:
                return "Dry run: nothing will change. Without it, Homebrew would delete the app and move the files its cask lists to the Trash."
            }
        }
        switch action {
        case .uninstall:
            return "The app and \(CountFormat.items(items.count - 1)) of its data, about \(ByteFormat.string(bytes)), go to the Trash. You can put them back until you empty it."
        case .reset:
            return "\(CountFormat.items(items.count)) of \(name)'s data, about \(ByteFormat.string(bytes)), go to the Trash. The app stays and starts fresh next time."
        case .homebrew:
            return "Homebrew deletes the app and moves the files its cask lists to the Trash. The app itself cannot be restored with Undo."
        }
    }

    private var rows: [ConfirmRow] {
        guard action != .homebrew else { return [] }
        var rows: [ConfirmRow] = []
        if let bundle = items.first(where: { $0.id == report.bundleItem.id }) {
            rows.append(ConfirmRow(id: "app", symbol: Symbol.uninstaller, title: "\(name).app", count: 1, bytes: bundle.sizeBytes))
        }
        let leftovers = report.leftovers.filter { l in items.contains { $0.id == l.id } }
        for (location, group) in Dictionary(grouping: leftovers, by: \.location).sorted(by: { $0.key.order < $1.key.order }) {
            rows.append(ConfirmRow(id: location.rawValue, symbol: location.symbol, title: location.title, count: group.count,
                                   bytes: group.reduce(0) { $0 + $1.sizeBytes }))
        }
        return rows
    }

    var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile(action == .homebrew ? "mug" : Symbol.trash, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .medium))
                    Text(message).font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if action == .homebrew, let cask = report.app.homebrewCask {
                Text(HomebrewCommand.uninstall(cask: cask.token, zap: true))
                    .font(Typo.mono)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows.prefix(7)) { row in
                        HStack(spacing: 8) {
                            Image(systemName: row.symbol).foregroundStyle(Palette.textSecondary).frame(width: 16)
                            Text(row.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(CountFormat.items(row.count)).foregroundStyle(Palette.textTertiary)
                            Text(ByteFormat.string(row.bytes)).frame(width: 64, alignment: .trailing)
                        }
                        .font(.system(size: 12.5).monospacedDigit())
                        .frame(height: 30)
                        .bottomHairline()
                    }
                    if rows.count > 7 {
                        Text("and \(rows.count - 7) more").font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(height: 26)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            }
            if isRunning, !dryRun {
                notice("\(name) is running. It will be asked to quit first; if it does not, nothing is removed.", symbol: "power")
            }
            if !adminItems.isEmpty, action != .homebrew {
                notice("\(CountFormat.items(adminItems.count)) in /Library need administrator rights. They are skipped for now and stay where they are.",
                       symbol: Symbol.admin)
            }
            if dryRun {
                notice("Dry run is on, so nothing will change. You get the same report.", symbol: "eye")
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(action: onConfirm) {
                    Text(dryRun ? "Run dry run" : action == .reset ? "Reset" : "Uninstall")
                }
                .buttonStyle(CAButtonStyle(action == .reset || dryRun ? .primaryFilled : .destructive, size: .large))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func notice(_ text: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Palette.riskReview)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.riskReviewSoft, in: RoundedRectangle(cornerRadius: Radius.callout))
    }
}

extension AppSource {
    var tagColor: Color {
        switch self {
        case .homebrew: Palette.riskSafe
        case .appStore: Palette.accentText
        case .direct: Palette.textSecondary
        case .apple: Palette.textTertiary
        }
    }
}
