import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.13. Real commands through `PrivilegedRunner` (WP6): the macOS password prompt,
/// once per task, and only the fixed command list in `PrivilegedCommand`.
struct MaintenanceView: View {
    @Environment(AppModel.self) private var app

    private var model: MaintenanceModel { app.maintenance }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Maintenance", subtitle: "Standard macOS maintenance commands, explained. Run them only when they help.") {
                if app.settings.dryRun {
                    Tag(text: "Dry run on", symbol: "eye", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                        .help("Tasks that delete something only show their commands. Turn dry run off in Settings > Cleanup.")
                }
            }
            HStack(alignment: .top, spacing: Space.l) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(model.tasks) { task in card(task) }
                        }
                        snapshotsSection
                    }
                    .padding(.bottom, Space.gutter)
                }
                if !model.log.isEmpty || model.isBusy { logPanel.frame(width: 320) }
            }
            .padding(.horizontal, Space.gutter)
        }
        .task { await model.refresh(volume: app.volume) }
        .confirmationDialog(
            model.pendingTask.map(confirmTitle) ?? "",
            isPresented: Binding(get: { model.pendingTask != nil }, set: { if !$0 { model.pendingTask = nil } }),
            presenting: model.pendingTask
        ) { task in
            Button(task.id == .speedUpMail ? "Move to Trash" : "Delete", role: .destructive) { perform(task.id) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text(confirmMessage(task))
        }
    }

    // MARK: Cards

    private func card(_ task: MaintenanceTask) -> some View {
        let isRecommended = model.recommended.contains(task.id)
        let blocked = disabledReason(task)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(Self.symbol(task.id))
                Text(task.title).font(Typo.bodyMedium)
                Spacer()
                if isRecommended { Tag(text: "Recommended", tint: Palette.accentText, background: Palette.accentSoft) }
            }
            Text(summary(task)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            (Text("When to use: ").foregroundColor(Palette.textTertiary) + Text(task.whenToUse).foregroundColor(Palette.textSecondary))
                .font(Typo.caption)
            if let note = task.note {
                Text(note).font(.system(size: 11.5)).foregroundStyle(Palette.riskReview)
            }
            Text(model.commandPreview(task.id).joined(separator: "; "))
                .font(Typo.monoSmall)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if task.requiresAdmin { AdminTag() }
                Text("Last run: \(lastRun(task.id))").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                Spacer()
                Button(model.running == task.id ? "Running…" : "Run") { start(task) }
                    .buttonStyle(CAButtonStyle(isRecommended ? .primary : .secondary, size: .small))
                    .disabled(model.isBusy || blocked != nil)
                    .help(blocked ?? "")
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }

    private func summary(_ task: MaintenanceTask) -> String {
        guard task.id == .thinSnapshots, model.snapshotsState == .loaded else { return task.summary }
        let count = model.snapshots.count
        if count == 0 { return "No local Time Machine snapshots on the startup disk right now." }
        var text = "\(count) local snapshot\(count == 1 ? "" : "s")"
        if let purgeable = app.volume?.purgeableBytes, purgeable > 0 {
            text += ", up to \(ByteFormat.string(purgeable)) purgeable"
        }
        return text + ". " + task.summary
    }

    private func disabledReason(_ task: MaintenanceTask) -> String? {
        if task.id == .thinSnapshots, model.snapshotsState == .loaded, model.snapshots.isEmpty {
            return "There are no local snapshots to delete."
        }
        return nil
    }

    private func lastRun(_ id: MaintenanceTaskID) -> String {
        guard let date = model.lastRuns[id] else { return "Never" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    // MARK: Snapshots

    private var snapshotsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PageSectionTitle(title: "Local Time Machine snapshots", detail: "On the startup disk. Backups on your backup disk are not affected.")
                Button { Task { await model.refresh(volume: app.volume) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(CAButtonStyle(.plain, size: .small))
                    .disabled(model.snapshotsState == .loading)
            }
            switch model.snapshotsState {
            case .idle, .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading snapshots…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            case let .failed(message):
                InfoCallout("Could not list snapshots. \(message)", symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
            case .loaded where model.snapshots.isEmpty:
                InfoCallout("No local snapshots. While Time Machine is on, macOS makes one every hour and removes them after 24 hours or when space runs low.")
            case .loaded:
                VStack(spacing: 0) {
                    ForEach(Array(model.snapshots.reversed())) { snapshot in snapshotRow(snapshot) }
                }
                .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                .clipShape(RoundedRectangle(cornerRadius: Radius.card))
            }
        }
        .confirmationDialog(
            "Delete this snapshot?",
            isPresented: Binding(get: { model.pendingSnapshot != nil }, set: { if !$0 { model.pendingSnapshot = nil } }),
            presenting: model.pendingSnapshot
        ) { snapshot in
            Button("Delete", role: .destructive) { deleteSnapshot(snapshot) }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text("The local snapshot from \(snapshotTitle(snapshot)) will be deleted. macOS asks for your password.")
        }
    }

    private func snapshotRow(_ snapshot: LocalSnapshot) -> some View {
        HoverRow(minHeight: 40) {
            Image(systemName: Self.symbol(.thinSnapshots)).font(.system(size: 13)).foregroundStyle(Palette.textTertiary)
            Text(snapshotTitle(snapshot)).font(Typo.body).frame(maxWidth: .infinity, alignment: .leading)
            Text(snapshot.dateString).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).textSelection(.enabled)
            Button(model.deletingSnapshot == snapshot.id ? "Deleting…" : "Delete") {
                if app.settings.dryRun { deleteSnapshot(snapshot) } else { model.pendingSnapshot = snapshot }
            }
            .buttonStyle(CAButtonStyle(.destructive, size: .small))
            .disabled(model.isBusy)
        }
    }

    private func snapshotTitle(_ snapshot: LocalSnapshot) -> String {
        guard let date = snapshot.date else { return snapshot.dateString }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: Output

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Output").font(Typo.bodyMedium)
                Spacer()
                Button("Clear") { model.clearLog() }
                    .buttonStyle(CAButtonStyle(.plain, size: .small))
                    .disabled(model.isBusy)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s) {
                        ForEach(model.log) { entry in logEntry(entry).id(entry.id) }
                        if model.isBusy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Running. Enter your password if macOS asks.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                            }
                            .id("running")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.log.count) {
                    if let last = model.log.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
        }
        .padding(Space.s)
        .background(Palette.backgroundSidebar, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.separator))
        .padding(.bottom, Space.gutter)
    }

    private func logEntry(_ entry: MaintenanceModel.LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title).font(Typo.captionMedium).foregroundStyle(Palette.textPrimary)
            ForEach(Array(entry.run.commands.enumerated()), id: \.offset) { _, line in
                Text("$ " + line).font(Typo.monoSmall).foregroundStyle(Palette.textPrimary)
            }
            if !entry.run.output.isEmpty {
                Text(entry.run.output).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary)
            }
            outcomeLabel(entry.run.outcome)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func outcomeLabel(_ outcome: MaintenanceRun.Outcome) -> some View {
        let (text, symbol, color): (String, String, Color) = switch outcome {
        case .succeeded: ("Done", "checkmark.circle", Palette.riskSafe)
        case .dryRun: ("Dry run, nothing executed", "eye", Palette.riskReview)
        case .cancelled: ("Cancelled", "xmark.circle", Palette.textTertiary)
        case let .blocked(message): (message, "hand.raised", Palette.riskReview)
        case let .failed(message): (message, Symbol.riskCaution, Palette.riskCaution)
        }
        return Label(text, systemImage: symbol).labelStyle(TightLabelStyle()).font(Typo.caption).foregroundStyle(color)
    }

    // MARK: Actions

    private func start(_ task: MaintenanceTask) {
        if task.removesData && !app.settings.dryRun {
            model.pendingTask = task
        } else {
            perform(task.id)
        }
    }

    private func perform(_ id: MaintenanceTaskID) {
        Task {
            await model.run(id, dryRun: app.settings.dryRun)
            if MaintenanceModel.affectsDisk(id) { await refreshDisk() }
        }
    }

    private func deleteSnapshot(_ snapshot: LocalSnapshot) {
        Task {
            await model.delete(snapshot, dryRun: app.settings.dryRun)
            await refreshDisk()
        }
    }

    private func refreshDisk() async {
        app.refreshSystemState()
        await model.refresh(volume: app.volume)
    }

    private func confirmTitle(_ task: MaintenanceTask) -> String {
        switch task.id {
        case .thinSnapshots: "Delete all local snapshots?"
        case .freePurgeable: "Free up purgeable space?"
        case .speedUpMail: "Rebuild the Mail index?"
        default: "\(task.title)?"
        }
    }

    private func confirmMessage(_ task: MaintenanceTask) -> String {
        switch task.id {
        case .thinSnapshots: "Every local Time Machine snapshot on the startup disk is deleted. Backups on your backup disk stay. macOS asks for your password."
        case .freePurgeable: "macOS thins local snapshots until it has reclaimed as much as it can. macOS asks for your password."
        case .speedUpMail: "The Envelope Index files go to the Trash. Mail rebuilds them on the next launch, which takes a few minutes."
        default: task.summary
        }
    }

    static func symbol(_ id: MaintenanceTaskID) -> String {
        switch id {
        case .thinSnapshots: "clock.arrow.2.circlepath"
        case .flushDNS: "network"
        case .reindexSpotlight: "magnifyingglass"
        case .freePurgeable: "internaldrive"
        case .freeRAM: "memorychip"
        case .speedUpMail: "envelope"
        case .resetPermissions: "person.badge.key"
        case .periodic: "calendar.badge.clock"
        }
    }
}
