import CleanCoreKit
import CleanMacKit
import CleanUI
import QuickLook
import SwiftUI

/// Brief 5.7: Downloads, Installers and Mail Attachments in one table. Same layout as the
/// mockup's two tabs; the Mail tab reuses it with the mailbox in the second column.
struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @State private var hovered: DownloadEntry.ID?
    @State private var previewURL: URL?

    private var model: DownloadsModel { app.downloads }

    var body: some View {
        @Bindable var model = model
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Downloads", subtitle: "Files you downloaded, installers for apps you already have, and attachments Mail keeps on this Mac.",
                             meta: meta) {
                    if model.phase == .scanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { model.startScan(settings: app.settings) } label: {
                            Label(model.phase == .idle ? "Scan" : "Rescan", systemImage: Symbol.rescan)
                        }
                        .buttonStyle(CAButtonStyle(.secondary))
                    }
                }
                HStack(spacing: 8) {
                    SegmentedPill([(DownloadsModel.Tab.downloads, "Downloads", nil), (.installers, "Installers", nil),
                                   (.mail, "Mail Attachments", nil)], selection: $model.tab)
                    Spacer()
                    if model.tab == .installers, model.rows.contains(where: { $0.installedApp != nil }) {
                        Button("Select installers of installed apps") { model.selectInstalledInstallers() }
                            .buttonStyle(CAButtonStyle(.secondary, size: .small))
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.s)
                if showMailCallout {
                    PermissionCallout(message: "Mail keeps attachments in a protected folder. Allow Full Disk Access to list them.",
                                      action: app.openFullDiskAccess)
                        .padding(.horizontal, Space.gutter)
                        .padding(.bottom, 14)
                }
                content
            }
            if model.isConfirming {
                ConfirmRemovalDialog(
                    count: model.selectedEntries.count,
                    bytes: model.selectedBytes,
                    rows: confirmRows,
                    dryRun: app.settings.dryRun,
                    dontAskAgain: Binding(get: { app.settings.dontAskForSafe }, set: { app.settings.dontAskForSafe = $0 }),
                    onCancel: { model.isConfirming = false },
                    onConfirm: {
                        model.isConfirming = false
                        Task { await model.removeSelected(app: app) }
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isConfirming)
        .quickLookPreview($previewURL, in: model.rows.map(\.item.url))
        .onAppear {
            if model.phase == .idle { model.startScan(settings: app.settings) }
        }
    }

    // MARK: Header

    private var meta: String? {
        guard model.phase == .results, let at = model.finishedAt else { return model.phase == .scanning ? "Scanning…" : nil }
        let ago = at.formatted(.relative(presentation: .named))
        return "Scanned \(ago) · \(CountFormat.items(model.rows.count)), \(ByteFormat.string(model.bytes(for: model.tab)))"
            + (app.env.isDemo ? " · demo data" : "")
    }

    /// Banner rule: only claim Full Disk Access is off when the Settings probe says so.
    private var showMailCallout: Bool {
        model.tab == .mail && model.phase == .results && model.mailUnreadable && app.fullDiskAccess != .granted
    }

    private var confirmRows: [ConfirmRow] {
        let chosen = model.selectedEntries
        return DownloadEntry.Kind.allCases.compactMap { kind in
            let items = chosen.filter { $0.kind == kind }
            guard !items.isEmpty else { return nil }
            return ConfirmRow(id: kind.rawValue, symbol: symbol(for: kind), title: title(for: kind), count: items.count,
                              bytes: items.reduce(0) { $0 + $1.item.sizeBytes })
        }
    }

    private func symbol(for kind: DownloadEntry.Kind) -> String {
        switch kind {
        case .download: "arrow.down.circle"
        case .installer: "shippingbox"
        case .mailAttachment: "paperclip"
        }
    }

    private func title(for kind: DownloadEntry.Kind) -> String {
        switch kind {
        case .download: "Downloads"
        case .installer: "Installers"
        case .mailAttachment: "Mail attachments"
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(symbol: "arrow.down.circle", title: "Not scanned yet",
                           message: "Look through your Downloads folder and Mail attachments. Nothing is selected or removed without your review.",
                           actionTitle: "Scan", action: { model.startScan(settings: app.settings) })
        case .scanning:
            ScanProgressPanel(title: "Reading Downloads and Mail", progress: nil)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case .results:
            if let empty = emptyState {
                empty.topHairline()
            } else {
                TableHeader(columns: [Column("Name"), Column(secondColumnTitle, 170), Column(model.tab == .mail ? "Received" : "Downloaded", 110),
                                      Column("Size", 80, .trailing)], leadingInset: 15)
                    .topHairline()
                list
                footer
            }
        }
    }

    private var secondColumnTitle: String {
        switch model.tab {
        case .downloads: "Source"
        case .installers: "Already installed"
        case .mail: "Mailbox"
        }
    }

    private var emptyState: EmptyStateView? {
        guard model.rows.isEmpty else { return nil }
        switch model.tab {
        case .downloads, .installers:
            if model.downloadsUnreadable {
                return EmptyStateView(symbol: "lock", title: "Downloads folder is not readable",
                                      message: "Allow CleanAnalog in System Settings > Privacy & Security > Files and Folders, then rescan.",
                                      actionTitle: "Rescan", action: { model.startScan(settings: app.settings) })
            }
            return EmptyStateView(message: model.tab == .downloads ? "Your Downloads folder is empty." : "No .dmg, .pkg or .xip installers in Downloads.")
        case .mail:
            if model.mailUnreadable {
                return EmptyStateView(symbol: "lock", title: "Mail attachments are not readable",
                                      message: "Mail data is protected. Allow Full Disk Access for CleanAnalog, then rescan.",
                                      actionTitle: "Rescan", action: { model.startScan(settings: app.settings) })
            }
            return EmptyStateView(message: "Mail keeps no attachments on this Mac.")
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack(spacing: 10) {
                    CACheckbox(model.checkState) { model.toggleAll() }
                    Text("\(CountFormat.items(model.rows.count)) · \(ByteFormat.string(model.bytes(for: model.tab)))")
                        .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                    Spacer()
                }
                .padding(.horizontal, Space.l)
                .frame(height: 28)
                ForEach(model.rows) { row($0) }
            }
        }
    }

    private func row(_ entry: DownloadEntry) -> some View {
        let selectable = model.isSelectable(entry)
        let selected = model.selection.contains(entry.id)
        return HoverRow(minHeight: 44, selected: selected) {
            CACheckbox(isOn: selected) { model.toggle(entry) }
                .opacity(selectable ? 1 : 0.35)
                .allowsHitTesting(selectable)
            Image(systemName: icon(for: entry)).foregroundStyle(Palette.viz1).frame(width: 20)
            HStack(spacing: 6) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                if !selectable {
                    Tag(text: "Excluded", symbol: "lock").help("Excluded in Settings, so it cannot be removed here.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(entry.item.reason)
            if hovered == entry.id {
                HStack(spacing: 6) {
                    Button { previewURL = entry.item.url } label: { Image(systemName: "eye") }
                        .accessibilityLabel("Quick Look")
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                    Button { Finder.reveal([entry.item.url]) } label: { Image(systemName: Symbol.reveal) }
                        .accessibilityLabel("Reveal in Finder")
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
                .fixedSize()
            }
            secondColumn(entry)
                .font(Typo.caption)
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)
            Text(entry.date.map { RelativeDay.string($0) } ?? "Unknown")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 110, alignment: .leading)
            Text(ByteFormat.string(entry.item.sizeBytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .font(Typo.body)
        .onHover { inside in hovered = inside ? entry.id : (hovered == entry.id ? nil : hovered) }
        .onTapGesture { model.toggle(entry) }
        .contextMenu {
            Button("Quick Look") { previewURL = entry.item.url }
            Button("Reveal in Finder") { Finder.reveal([entry.item.url]) }
        }
    }

    @ViewBuilder
    private func secondColumn(_ entry: DownloadEntry) -> some View {
        switch model.tab {
        case .installers:
            if let installed = entry.installedApp {
                Label(installed, systemImage: "checkmark").labelStyle(TightLabelStyle()).foregroundStyle(Palette.riskSafe)
            } else {
                Text("Not installed").foregroundStyle(Palette.textTertiary)
            }
        case .downloads:
            Text(entry.source ?? "Unknown").foregroundStyle(entry.source == nil ? Palette.textTertiary : Palette.textSecondary)
        case .mail:
            Text(entry.source ?? "Mail").foregroundStyle(Palette.textSecondary)
        }
    }

    private func icon(for entry: DownloadEntry) -> String {
        if entry.kind == .installer { return entry.name.lowercased().hasSuffix(".pkg") ? "shippingbox" : "opticaldiscdrive" }
        if entry.item.isDirectory { return "folder" }
        return LargeFileKind.classify(entry.name).symbol
    }

    private var footer: some View {
        SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(model.selectedEntries.count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(model.selectedBytes)).fontWeight(.medium),
            note: app.settings.dryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings."
                : model.tab == .mail ? "Attachments go to Trash. Quit Mail first."
                : model.tab == .installers ? "Installers for apps you already have are safe to remove. Files go to Trash."
                : "Files go to Trash. Nothing is selected for you: these are your files.",
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button { model.isConfirming = true } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
                .disabled(model.selectedEntries.isEmpty || model.isRemoving)
                .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}
