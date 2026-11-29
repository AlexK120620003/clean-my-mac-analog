import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

// WP9: Updates (brief 5.9) and Leftovers of removed apps (brief 5.10), on real data.

struct UpdatesView: View {
    @Environment(AppModel.self) private var app
    private var model: UpdatesModel { app.updates }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Updates", subtitle: "Newer versions of your apps. CleanAnalog never updates silently.", meta: meta) {
                    if model.phase.isChecking {
                        Button("Stop") { model.cancel() }.buttonStyle(CAButtonStyle(.secondary))
                    } else {
                        Button { model.check() } label: { Label("Check again", systemImage: Symbol.rescan) }
                            .buttonStyle(CAButtonStyle(.secondary))
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s) {
                        systemRow
                        ForEach(model.problems, id: \.self) { problem in
                            InfoCallout(problem.message, symbol: Symbol.riskCaution, tint: Palette.riskReview, background: Palette.riskReviewSoft)
                        }
                        content
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.gutter)
                }
            }
            if let pending = model.pending {
                HomebrewUpgradeDialog(update: pending, dryRun: app.settings.dryRun,
                                      onCancel: { model.pending = nil },
                                      onConfirm: { Task { await model.upgrade(pending, app: app) } })
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.pending)
        .onAppear {
            if model.phase == .idle { model.check() }
        }
    }

    private var meta: String? {
        switch model.phase {
        case .listing: return "Listing apps…"
        case let .checking(done, total): return "Checking \(done) of \(total)…"
        case .results:
            guard let date = model.checkedAt else { return nil }
            return "\(model.appCount) apps · checked \(date.formatted(.relative(presentation: .named)))"
                + (app.env.isDemo ? " · demo data" : "")
        case .idle: return nil
        }
    }

    private var systemRow: some View {
        let status = model.system
        let pending = status?.pending ?? []
        return HStack(spacing: 10) {
            Image(systemName: "apple.logo").foregroundStyle(Palette.textSecondary)
            if pending.isEmpty {
                Text("macOS \(status?.currentVersion ?? "") is up to date").font(Typo.body)
            } else {
                Text("Software Update has: \(pending.joined(separator: ", "))").font(Typo.body).lineLimit(2)
            }
            Spacer()
            if let date = status?.lastCheck {
                Text("macOS checked \(date.formatted(.relative(presentation: .named)))").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            LinkButton("Software Update") { UpdateLinks.open(UpdateLinks.softwareUpdate) }
        }
        .card(padding: 14)
    }

    @ViewBuilder
    private var content: some View {
        let updates = model.updates
        if model.phase.isChecking {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.phase == .listing ? "Listing installed apps…" : "Checking Sparkle feeds, Homebrew and the App Store…")
                    .font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
            .padding(.vertical, 4)
        }
        ForEach(updates) { update in
            UpdateRow(update: update, isUpgrading: model.upgrading.contains(update.id), showRealIcon: !app.env.isDemo) {
                model.perform(update, app: app)
            }
        }
        if model.phase == .results && updates.isEmpty {
            EmptyStateView(symbol: Symbol.checkCircle, title: "Your apps are up to date", message: checkedSummary)
                .padding(.top, Space.l)
        } else if model.phase == .results {
            Text(checkedSummary).font(Typo.caption).foregroundStyle(Palette.textTertiary).padding(.top, 2)
        }
    }

    private var checkedSummary: String {
        let c = model.checkedCounts
        var parts: [String] = []
        if let n = c[.sparkle] { parts.append("\(n) with Sparkle") }
        if let n = c[.homebrew] { parts.append("\(n) from Homebrew") }
        if let n = c[.appStore] { parts.append("\(n) from the App Store") }
        let checked = parts.isEmpty ? "No app could be checked." : "Checked \(parts.joined(separator: ", "))."
        return checked + " Apps without an update feed are not listed."
    }
}

private struct UpdateRow: View {
    let update: AppUpdate
    let isUpgrading: Bool
    let showRealIcon: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppIconView(app: update.app, size: 36, showRealIcon: showRealIcon)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(update.app.name).font(Typo.bodyMedium)
                    Tag(text: update.source.title)
                }
                HStack(spacing: 6) {
                    Text(update.installedVersion).foregroundStyle(Palette.textTertiary)
                    Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Palette.textTertiary)
                    Text(update.availableVersion).foregroundStyle(Palette.accentText)
                }
                .font(Typo.caption.monospacedDigit())
                if let notes = update.releaseNotes {
                    Text(notes).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(3)
                }
                if let url = update.releaseNotesURL {
                    LinkButton(update.source == .appStore ? "App Store page" : "Release notes") { UpdateLinks.open(url) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isUpgrading {
                ProgressView().controlSize(.small)
                Text("Updating…").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            } else {
                Button(update.source.actionTitle, action: action)
                    .buttonStyle(CAButtonStyle(update.source == .homebrew ? .primary : .secondary))
            }
        }
        .card()
    }
}

private struct HomebrewUpgradeDialog: View {
    let update: AppUpdate
    let dryRun: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile("mug", size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Update \(update.app.name) to \(update.availableVersion)?").font(.system(size: 16, weight: .medium))
                    Text("Homebrew downloads the new version and replaces the app. If \(update.app.name) is running, it is asked to quit first.")
                        .font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(HomebrewUpdateCommand.upgrade(cask: update.caskToken ?? ""))
                .font(Typo.mono)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            if dryRun {
                InfoCallout("Dry run is on, so nothing will change.", symbol: "eye")
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(dryRun ? "Run dry run" : "Update", action: onConfirm)
                    .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Leftovers

struct LeftoversView: View {
    @Environment(AppModel.self) private var app
    private var model: LeftoversModel { app.leftovers }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Leftovers", subtitle: "Data from apps that are no longer installed.", meta: meta) {
                    Button { model.scan() } label: { Label("Scan again", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                        .disabled(model.phase == .scanning)
                }
                InfoCallout("Matching is a guess. Shared frameworks and group containers can look orphaned while another app still uses them, so nothing is selected for you.",
                            symbol: Symbol.riskCaution, tint: Palette.riskReview, background: Palette.riskReviewSoft)
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.s)
                if !model.inaccessible.isEmpty && app.fullDiskAccess != .granted {
                    InfoCallout("\(model.inaccessible.count) Library folders could not be read. Grant Full Disk Access to include them.", symbol: Symbol.admin)
                        .padding(.horizontal, Space.gutter)
                        .padding(.bottom, Space.s)
                }
                content
                SelectionFooter(summary: Text("Selected ") + Text(CountFormat.items(model.selection.count)).fontWeight(.medium)
                                    + Text(model.selection.isEmpty ? "" : ", \(ByteFormat.string(model.selectedBytes))"),
                                note: app.settings.dryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings." : "Leftovers go to Trash.",
                                noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash) {
                    Button { model.isConfirming = true } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                        .buttonStyle(CAButtonStyle(.primary, size: .large))
                        .disabled(model.selection.isEmpty)
                }
            }
            if model.isConfirming {
                LeftoversConfirmDialog(
                    count: model.selectedItems.count,
                    bytes: model.selectedBytes,
                    rows: confirmRows,
                    dryRun: app.settings.dryRun,
                    onCancel: { model.isConfirming = false },
                    onConfirm: { Task { await model.removeSelected(app: app) } }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isConfirming)
        .onAppear {
            if model.phase == .idle { model.scan() }
        }
    }

    private var meta: String? {
        switch model.phase {
        case .scanning: return "Looking for leftovers…"
        case .results:
            guard let date = model.scannedAt else { return nil }
            return "\(model.groups.count) apps, \(ByteFormat.string(model.totalBytes)) · scanned \(date.formatted(.relative(presentation: .named)))"
                + (app.env.isDemo ? " · demo data" : "")
        case .idle: return nil
        }
    }

    private var confirmRows: [ConfirmRow] {
        let selected = model.selection
        return model.groups.compactMap { group in
            let items = group.items.filter { selected.contains($0.id) }
            guard !items.isEmpty else { return nil }
            return ConfirmRow(id: group.id, symbol: Symbol.leftovers, title: group.name, count: items.count,
                              bytes: items.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .scanning:
            ScanProgressPanel(title: "Looking for leftovers of removed apps", progress: nil)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case .results where model.groups.isEmpty:
            EmptyStateView(title: "No leftovers found", message: "Nothing in your Library points to an app that is no longer installed.")
                .frame(maxHeight: .infinity)
        case .results:
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(model.groups) { group in
                        OrphanGroupCard(group: group)
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.m)
            }
        }
    }
}

private struct OrphanGroupCard: View {
    @Environment(AppModel.self) private var app
    let group: OrphanGroup
    private var model: LeftoversModel { app.leftovers }

    var body: some View {
        let home = app.env.fileSystem.homeDirectory.path
        let isCollapsed = model.collapsed.contains(group.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                CACheckbox(model.checkState(group)) { model.toggleGroup(group) }
                Button { model.toggleCollapsed(group) } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary).frame(width: 12)
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(group.confidence == .high ? group.name : "Probably \(group.name)").font(Typo.bodyMedium)
                        Tag(text: group.confidence == .high ? "High confidence" : "Low confidence",
                            tint: group.confidence == .high ? Palette.riskSafe : Palette.riskReview,
                            background: group.confidence == .high ? Palette.riskSafeSoft : Palette.riskReviewSoft)
                    }
                    Text("\(group.bundleIDs.joined(separator: ", ")) · \(group.reason)")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(ByteFormat.string(group.totalBytes)).font(Typo.body.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            }
            .padding(.bottom, isCollapsed ? 0 : 8)
            if !isCollapsed {
                ForEach(group.items) { item in
                    HStack(spacing: 10) {
                        CACheckbox(isOn: model.selection.contains(item.id)) { model.toggle(item) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(PathFormat.abbreviated(item.url.path, home: home)).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary)
                                .lineLimit(1).truncationMode(.middle)
                            Text(item.reason + (item.lastUsed.map { " · changed \($0.formatted(.relative(presentation: .named)))" } ?? ""))
                                .font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { Finder.reveal([item.url]) } label: { Image(systemName: Symbol.reveal) }
                            .accessibilityLabel("Reveal in Finder")
                            .buttonStyle(.plain).foregroundStyle(Palette.textTertiary).help("Reveal in Finder")
                            .disabled(app.env.isDemo)
                        Text(ByteFormat.string(item.sizeBytes)).font(Typo.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
                    }
                    .padding(.vertical, 5)
                    .topHairline()
                }
            }
        }
        .card()
    }
}

private struct LeftoversConfirmDialog: View {
    let count: Int
    let bytes: Int64
    let rows: [ConfirmRow]
    let dryRun: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile(Symbol.trash, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(dryRun ? "Simulate moving \(CountFormat.items(count)) to Trash?" : "Move \(CountFormat.items(count)) to Trash?")
                        .font(.system(size: 16, weight: .medium))
                    Text("About \(ByteFormat.string(bytes)) from \(rows.count == 1 ? "1 app" : "\(rows.count) apps"). Restore from Trash any time before you empty it.")
                        .font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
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
            if dryRun {
                InfoCallout("Dry run is on, so nothing will change. You get the same report.", symbol: "eye")
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(dryRun ? "Run dry run" : "Move to Trash", action: onConfirm)
                    .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
