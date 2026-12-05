import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// AI Clutter: tools on the left (like System Junk categories), their models, caches, logs
/// and chats on the right. No mockup: built from the System Junk review layout and tokens.
struct AIClutterView: View {
    @Environment(AppModel.self) private var app
    @State private var hovered: AIClutterEntry.ID?

    private var model: AIClutterModel { app.aiClutter }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("AI Clutter", subtitle: "Local models, caches, logs and chats left by AI apps and tools.", meta: meta) {
                    if model.phase == .scanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { model.startScan(settings: app.settings) } label: {
                            Label(model.phase == .idle ? "Scan" : "Rescan", systemImage: Symbol.rescan)
                        }
                        .buttonStyle(CAButtonStyle(.secondary))
                    }
                }
                if showPermissionCallout {
                    PermissionCallout(message: "Some AI apps keep their data in protected folders. Allow Full Disk Access to include them.",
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
        .onAppear {
            if model.phase == .idle { model.startScan(settings: app.settings) }
        }
    }

    // MARK: Header

    private var meta: String? {
        guard model.phase == .results, let result = model.result else { return model.phase == .scanning ? "Scanning…" : nil }
        let ago = result.finishedAt.formatted(.relative(presentation: .named))
        return "Scanned \(ago) · \(ByteFormat.string(result.totalBytes)) in \(model.tools.count) \(model.tools.count == 1 ? "tool" : "tools")"
            + (app.env.isDemo ? " · demo data" : "")
    }

    /// Banner rule: only claim Full Disk Access is off when the Settings probe says so.
    private var showPermissionCallout: Bool {
        model.phase == .results && !(model.result?.inaccessible.isEmpty ?? true) && app.fullDiskAccess != .granted
    }

    private var confirmRows: [ConfirmRow] {
        let chosen = model.selectedEntries
        return model.tools.compactMap { tool in
            let rows = chosen.filter { $0.tool.id == tool.id }
            guard !rows.isEmpty else { return nil }
            return ConfirmRow(id: tool.id, symbol: tool.symbol, title: tool.name, count: rows.count,
                              bytes: rows.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(symbol: Symbol.aiClutter, title: "Not scanned yet",
                           message: "Look for models, caches and logs of AI tools. Models and chats are never selected for you.",
                           actionTitle: "Scan", action: { model.startScan(settings: app.settings) })
        case .scanning:
            ScanProgressPanel(title: "Looking for AI tools", progress: nil)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case .results:
            if model.tools.isEmpty {
                EmptyStateView(message: "No models, caches or logs from known AI tools were found. Checked: "
                               + AIClutterCatalog.tools.map(\.name).joined(separator: ", ") + ".")
                    .topHairline()
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        toolColumn.frame(width: 300).trailingHairline()
                        entryColumn
                    }
                    .topHairline()
                    footer
                }
            }
        }
    }

    private var toolColumn: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(model.tools) { tool in
                    ToolRow(tool: tool, count: model.entries(for: tool).count, bytes: model.bytes(for: tool),
                            running: model.isRunning(tool), state: model.checkState(for: tool),
                            isActive: tool.id == model.activeTool?.id,
                            onSelect: { model.activeToolID = tool.id }, onToggle: { model.toggle(tool: tool) })
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var entryColumn: some View {
        if let tool = model.activeTool {
            let entries = model.entries(for: tool)
            // A kind tag only helps when a tool mixes kinds (Claude Code: chats, logs, versions).
            let mixedKinds = Set(entries.map(\.kind)).count > 1
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(tool.name).font(Typo.headline)
                        Text("\(ByteFormat.string(model.bytes(for: tool))) · \(CountFormat.items(entries.count))")
                            .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                        Spacer()
                        if model.isRunning(tool) {
                            Tag(text: "\(tool.name) is open", symbol: "exclamationmark.circle", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                                .help("Quit \(tool.name) before removing its files. Rows of a running app are skipped.")
                        }
                    }
                    Text(tool.summary).font(Typo.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: 560, alignment: .leading)
                }
                .padding(.horizontal, Space.l)
                .padding(.top, Space.m)
                .padding(.bottom, Space.s)

                TableHeader(columns: [Column("Name and location"), Column("Modified", 92), Column("Size", 70, .trailing), Column("Risk", 80, .trailing)],
                            leadingInset: 15)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            EntryRow(entry: entry, home: app.env.fileSystem.homeDirectory.path, showsKind: mixedKinds,
                                     isSelected: model.selection.contains(entry.id), isSelectable: model.isSelectable(entry),
                                     isHovered: hovered == entry.id,
                                     onToggle: { model.toggle(entry) },
                                     onReveal: { Finder.reveal(Self.revealURLs(entry)) })
                                .onHover { inside in hovered = inside ? entry.id : (hovered == entry.id ? nil : hovered) }
                        }
                    }
                }
            }
        }
    }

    /// An Ollama model is a manifest plus blobs: reveal the manifest, not dozens of hashes.
    static func revealURLs(_ entry: AIClutterEntry) -> [URL] {
        entry.kind == .model ? Array(entry.urls.prefix(1)) : entry.urls
    }

    private var footerNote: String {
        if app.settings.dryRun { return "Dry run is on: nothing will be changed. Turn it off in Settings." }
        if model.selectedEntries.contains(where: { $0.kind == .model }) {
            return "Items go to Trash. Models free their space only after you empty the Trash."
        }
        return "Items go to Trash. You can restore them until Trash is emptied."
    }

    private var footer: some View {
        SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(model.selectedEntries.count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(model.selectedBytes)).fontWeight(.medium),
            note: footerNote,
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button("Select Safe only") { model.selectSafeOnly() }
                .buttonStyle(CAButtonStyle(.secondary, size: .large))
            Button {
                if app.settings.dontAskForSafe, model.selectedEntries.allSatisfy({ $0.risk == .safe }) {
                    Task { await model.removeSelected(app: app) }
                } else {
                    model.isConfirming = true
                }
            } label: {
                Label("Move to Trash", systemImage: Symbol.trash)
            }
            .buttonStyle(CAButtonStyle(.primary, size: .large))
            .disabled(model.selectedEntries.isEmpty || model.isRemoving)
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}

// MARK: - Rows

private struct ToolRow: View {
    let tool: AITool
    let count: Int
    let bytes: Int64
    let running: Bool
    let state: CheckState
    let isActive: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            CACheckbox(state, action: onToggle)
            Image(systemName: tool.symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(tool.name).font(Typo.body).lineLimit(1)
                HStack(spacing: 6) {
                    Text(CountFormat.items(count))
                    if running { Text("· open").foregroundStyle(Palette.riskReview) }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ByteFormat.string(bytes)).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Palette.textSecondary)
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

private struct EntryRow: View {
    let entry: AIClutterEntry
    let home: String
    let showsKind: Bool
    let isSelected: Bool
    let isSelectable: Bool
    let isHovered: Bool
    let onToggle: () -> Void
    let onReveal: () -> Void

    @ViewBuilder
    private func titleLine(withDetail: Bool, nameFixed: Bool) -> some View {
        HStack(spacing: 6) {
            if nameFixed {
                Text(entry.title).font(Typo.body).lineLimit(1).fixedSize()
            } else {
                Text(entry.title).font(Typo.body).lineLimit(1).truncationMode(.middle)
            }
            if showsKind { Tag(text: entry.kind.title) }
            if withDetail, let detail = entry.detail { Tag(text: detail) }
            if !isSelectable { Tag(text: "Excluded", symbol: "lock").help("Excluded in Settings, so it cannot be removed here.") }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            CACheckbox(isOn: isSelected, action: onToggle)
                .opacity(isSelectable ? 1 : 0.35)
                .allowsHitTesting(isSelectable)
            HStack(spacing: 10) {
                Image(systemName: entry.kind.symbol)
                    .font(.system(size: 17))
                    .foregroundStyle(Palette.viz1)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    // The model name matters most: when the tags leave no room for it, the detail tag
                    // moves under the title instead of squeezing the name to "lla…est".
                    ViewThatFits(in: .horizontal) {
                        titleLine(withDetail: true, nameFixed: true)
                        VStack(alignment: .leading, spacing: 2) {
                            titleLine(withDetail: false, nameFixed: true)
                            if let detail = entry.detail { Tag(text: detail) }
                        }
                        titleLine(withDetail: true, nameFixed: false)
                    }
                    Text(entry.reason).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Text(location).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(entry.reason)
                if isHovered {
                    Button(action: onReveal) { Label("Reveal in Finder", systemImage: Symbol.reveal) }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.modified.map { RelativeDay.string($0) } ?? "Unknown")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 92, alignment: .leading)
            Text(ByteFormat.string(entry.sizeBytes)).font(Typo.body.monospacedDigit()).frame(width: 70, alignment: .trailing)
            RiskBadge(entry.risk).frame(width: 80, alignment: .trailing)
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

    /// One path, or "3 folders in ~/Library/Application Support/Claude" for combined rows.
    private var location: String {
        let paths = entry.urls.map(\.path)
        if paths.count == 1, let only = paths.first {
            return PathFormat.abbreviated(entry.kind == .model ? only : URL(fileURLWithPath: only).deletingLastPathComponent().path, home: home)
        }
        var common = paths.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().pathComponents } ?? []
        for path in paths.dropFirst() {
            let parts = URL(fileURLWithPath: path).deletingLastPathComponent().pathComponents
            common = Array(zip(common, parts).prefix { $0 == $1 }.map(\.0))
        }
        let folder = common.count > 1 ? NSString.path(withComponents: common) : "/"
        let noun = entry.kind == .model ? "files" : "items"
        return "\(paths.count) \(noun) in \(PathFormat.abbreviated(folder, home: home))"
    }
}
