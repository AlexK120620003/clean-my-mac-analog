import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Mockups 1d (results), 1e (confirm with admin warning, FDA missing), 1f (done + toast).
struct JunkView: View {
    @Environment(AppModel.self) private var app
    @State private var filter = ""
    @State private var hoveredItem: ScanItem.ID?

    private var junk: JunkModel { app.junk }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("System Junk", subtitle: "Caches, logs and build output that apps and tools regenerate on their own.", meta: meta) {
                    headerActions
                }
                if showPermissionCallout {
                    PermissionCallout(
                        message: junk.skippedLocationsSentence ?? "Some locations were skipped.",
                        action: app.openFullDiskAccess
                    )
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                }
                content
            }
            if junk.isConfirming {
                ConfirmRemovalDialog(
                    count: junk.selectedItems.count,
                    bytes: junk.selectedBytes,
                    rows: confirmRows,
                    dryRun: app.settings.dryRun,
                    deletesPermanently: junk.selectionDeletesPermanently(settings: app.settings),
                    needsAdmin: junk.selectedItems.contains { $0.requiresAdmin },
                    dontAskAgain: Binding(get: { app.settings.dontAskForSafe }, set: { app.settings.dontAskForSafe = $0 }),
                    onCancel: { junk.isConfirming = false },
                    onConfirm: {
                        junk.isConfirming = false
                        Task { await junk.removeSelected(app: app) }
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: junk.isConfirming)
        .onAppear {
            if junk.phase == .idle { junk.startScan(settings: app.settings) }
        }
    }

    private var meta: String? {
        switch junk.phase {
        case .results:
            guard let result = junk.result else { return nil }
            let ago = result.finishedAt.formatted(.relative(presentation: .named))
            return "Scanned \(ago) · \(ByteFormat.string(result.totalBytes)) found" + (app.env.isDemo ? " · demo data" : "")
        case .scanning: return "Scanning…"
        default: return nil
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        if case .scanning = junk.phase {
            Button("Cancel") { junk.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
        } else {
            Button { junk.startScan(settings: app.settings) } label: {
                Label(junk.result == nil ? "Scan" : "Rescan", systemImage: Symbol.rescan)
            }
            .buttonStyle(CAButtonStyle(.secondary))
        }
    }

    private var confirmRows: [ConfirmRow] {
        junk.categories.compactMap { cat in
            let chosen = cat.items.filter { junk.selection.contains($0.id) }
            guard !chosen.isEmpty else { return nil }
            let preferTrash = !app.settings.safeItemsDeletePermanently
            let deletes = chosen.contains { JunkRemovalPlan.effectiveMode(of: $0, preferTrash: preferTrash) == .delete }
            return ConfirmRow(id: cat.id, symbol: cat.symbol, title: deletes ? "\(cat.title) · deleted permanently" : cat.title, count: chosen.count,
                              bytes: chosen.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    private var showPermissionCallout: Bool {
        app.fullDiskAccess != .granted && !(junk.result?.inaccessible.isEmpty ?? true)
    }

    @ViewBuilder
    private var content: some View {
        switch junk.phase {
        case .idle:
            EmptyStateView(symbol: Symbol.junk, title: "Not scanned yet", message: "Scan to find caches, logs and build output. Nothing is removed without your review.",
                           actionTitle: "Scan", action: { junk.startScan(settings: app.settings) })
        case let .scanning(progress):
            ScanProgressPanel(title: "Scanning for junk", progress: progress, onCancel: junk.cancelScan)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case let .failed(message):
            ErrorStateView(message: message) { junk.startScan(settings: app.settings) }
        case .results:
            if junk.categories.isEmpty {
                EmptyStateView(message: "No caches, logs or build output worth removing were found.")
            } else {
                review
            }
        }
    }

    // MARK: Review layout

    private var review: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                categoryColumn
                    .frame(width: 336)
                    .trailingHairline()
                itemColumn
            }
            .topHairline()
            footer
        }
    }

    private var categoryColumn: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(junk.categories) { cat in
                    CategoryRow(
                        category: cat,
                        state: junk.checkState(for: cat),
                        isActive: cat.id == junk.activeCategory?.id,
                        onSelect: { junk.activeCategoryID = cat.id },
                        onToggle: { junk.toggle(category: cat) }
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var itemColumn: some View {
        if let cat = junk.activeCategory {
            let items = cat.items.filter { filter.isEmpty || junk.displayName(for: $0).localizedCaseInsensitiveContains(filter) || $0.url.path.localizedCaseInsensitiveContains(filter) }
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(cat.title).font(Typo.headline)
                        Text("\(ByteFormat.string(cat.size)) · \(CountFormat.items(cat.items.count))")
                            .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                        Spacer()
                        FilterField(text: $filter).frame(width: 180)
                    }
                    Text(cat.reason).font(Typo.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: 560, alignment: .leading)
                }
                .padding(.horizontal, Space.l)
                .padding(.top, Space.m)
                .padding(.bottom, Space.s)

                ItemTableHeader()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            ItemRow(
                                item: item,
                                name: junk.displayName(for: item),
                                home: app.env.fileSystem.homeDirectory.path,
                                isSelected: junk.selection.contains(item.id),
                                isHovered: hoveredItem == item.id,
                                onToggle: { junk.toggle(item: item) },
                                onReveal: { Finder.reveal([item.url]) }
                            )
                            .onHover { inside in hoveredItem = inside ? item.id : (hoveredItem == item.id ? nil : hoveredItem) }
                        }
                    }
                }
            }
        }
    }

    /// "Empty Trash" when only Trash items are selected, otherwise the usual "Move to Trash".
    private var primaryActionTitle: String {
        let items = junk.selectedItems
        if !items.isEmpty, items.allSatisfy({ JunkRemovalPlan.ownModeCategories.contains($0.categoryID) }) { return "Empty Trash" }
        return app.settings.safeItemsDeletePermanently ? "Clean Up" : "Move to Trash"
    }

    private var footerNote: String {
        if app.settings.dryRun { return "Dry run is on: nothing will be changed. Turn it off in Settings." }
        let items = junk.selectedItems
        var parts: [String] = []
        if junk.selectionDeletesPermanently(settings: app.settings) {
            parts.append(app.settings.safeItemsDeletePermanently
                ? "Rebuildable caches and Trash contents are deleted permanently, the rest goes to Trash."
                : "Trash contents are deleted permanently, everything else goes to Trash.")
        } else {
            parts.append("Items go to Trash. You can restore them until Trash is emptied.")
        }
        let admin = items.filter(\.requiresAdmin).count
        if admin > 0 { parts.append("\(CountFormat.items(admin)) need admin rights and are skipped for now.") }
        return parts.joined(separator: " ")
    }

    private var footer: some View {
        SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(junk.selectedItems.count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(junk.selectedBytes)).fontWeight(.medium),
            note: footerNote,
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button("Select Safe only") { junk.selectSafeOnly() }
                .buttonStyle(CAButtonStyle(.secondary, size: .large))
            Button {
                if app.settings.dontAskForSafe, junk.selectedItems.allSatisfy({ $0.risk == .safe }) {
                    Task { await junk.removeSelected(app: app) }
                } else {
                    junk.isConfirming = true
                }
            } label: {
                Label(primaryActionTitle, systemImage: Symbol.trash)
            }
            .buttonStyle(CAButtonStyle(.primary, size: .large))
            .disabled(junk.selection.isEmpty || junk.isRemoving)
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}

// MARK: - Rows

private struct CategoryRow: View {
    let category: JunkModel.Category
    let state: CheckState
    let isActive: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            CACheckbox(state, action: onToggle)
            Image(systemName: category.symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(category.title).font(Typo.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(CountFormat.items(category.items.count))
                    if category.requiresAdmin {
                        Label("admin", systemImage: Symbol.admin).labelStyle(TightLabelStyle())
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ByteFormat.string(category.size)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Palette.textSecondary)
            RiskBadge(category.risk).frame(width: 68, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 40)
        .background(isActive ? Palette.accentSoft : hovering ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibleRow(isSelected: isActive, action: onSelect)
        .onHover { hovering = $0 }
    }
}

private struct ItemTableHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: 15)
            Text("Name and location").frame(maxWidth: .infinity, alignment: .leading)
            Text("Last used").frame(width: 92, alignment: .leading)
            Text("Size").frame(width: 70, alignment: .trailing)
            Text("Risk").frame(width: 80, alignment: .trailing)
        }
        .font(Typo.caption2)
        .foregroundStyle(Palette.textTertiary)
        .padding(.horizontal, Space.l)
        .frame(height: 28)
        .bottomHairline()
    }
}

private struct ItemRow: View {
    let item: ScanItem
    let name: String
    let home: String
    let isSelected: Bool
    let isHovered: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CACheckbox(isOn: isSelected, action: onToggle)
            HStack(spacing: 10) {
                Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.viz1)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Typo.body).lineLimit(1)
                    Text(item.reason).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Text(PathFormat.abbreviated(item.url.deletingLastPathComponent().path, home: home))
                        .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isHovered {
                    Button(action: onReveal) { Label("Reveal in Finder", systemImage: Symbol.reveal) }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.lastUsed.map { RelativeDay.string($0) } ?? "Unknown")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 92, alignment: .leading)
            Text(ByteFormat.string(item.sizeBytes)).font(Typo.body.monospacedDigit()).frame(width: 70, alignment: .trailing)
            RiskBadge(item.risk).frame(width: 80, alignment: .trailing)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, 9)
        .frame(minHeight: 62)
        .background(isHovered ? Palette.fillTrack : .clear)
        .bottomHairline()
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .accessibleRow(isSelected: isSelected, action: onToggle)
        .contextMenu {
            Button("Reveal in Finder", action: onReveal)
            Button(isSelected ? "Deselect" : "Select", action: onToggle)
        }
    }
}

enum RelativeDay {
    static func string(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: date), to: Calendar.current.startOfDay(for: Date())).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2..<14: return "\(days) days ago"
        case 14..<60: return "\(days / 7) weeks ago"
        case 60..<365: return "\(days / 30) months ago"
        default: return days < 730 ? "1 year ago" : "\(days / 365) years ago"
        }
    }
}
