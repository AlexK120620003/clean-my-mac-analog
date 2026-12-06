import CleanCoreKit
import CleanMacKit
import CleanUI
import QuickLook
import SwiftUI

/// Brief 5.5: big files in the home folder (outside ~/Library), filtered by size, last opened
/// and kind. Space or the eye button previews with Quick Look. Removal goes to the Trash only.
struct LargeFilesView: View {
    @Environment(AppModel.self) private var app
    @State private var hoveredItem: ScanItem.ID?
    /// Row the keyboard acts on (Space = Quick Look, arrows move).
    @State private var focusedItem: ScanItem.ID?
    @State private var previewURL: URL?
    @FocusState private var listFocused: Bool

    private var model: LargeFilesModel { app.largeFiles }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Large & Old Files", subtitle: "Big files in your home folder, with when you last opened them. Press Space to preview.", meta: meta) {
                    headerActions
                }
                if showPermissionCallout {
                    PermissionCallout(
                        message: "\(CountFormat.items(model.result?.inaccessible.count ?? 0)) folders could not be read, so files in them are not listed.",
                        action: app.openFullDiskAccess
                    )
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                }
                content
            }
            if model.isConfirming {
                ConfirmRemovalDialog(
                    count: model.selectedItems.count,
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
        .quickLookPreview($previewURL, in: visibleItems.map(\.url))
        .onAppear {
            if model.phase == .idle { model.startScan(settings: app.settings) }
        }
    }

    // MARK: Header

    private var meta: String? {
        switch model.phase {
        case .results:
            guard let result = model.result else { return nil }
            let ago = result.finishedAt.formatted(.relative(presentation: .named))
            return "Scanned \(ago) · \(CountFormat.items(model.items.count)), \(ByteFormat.string(model.totalBytes))"
                + (app.env.isDemo ? " · demo data" : "")
        case .scanning: return "Scanning…"
        default: return nil
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        if case .scanning = model.phase {
            Button("Cancel") { model.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
        } else {
            Button { model.startScan(settings: app.settings) } label: {
                Label(model.result == nil ? "Scan" : "Rescan", systemImage: Symbol.rescan)
            }
            .buttonStyle(CAButtonStyle(.secondary))
        }
    }

    private var showPermissionCallout: Bool {
        app.fullDiskAccess != .granted && !(model.result?.inaccessible.isEmpty ?? true)
    }

    private var confirmRows: [ConfirmRow] {
        let chosen = model.selectedItems
        let byKind = Dictionary(grouping: chosen) { model.kind(of: $0) }
        return LargeFileKind.allCases.compactMap { kind in
            guard let items = byKind[kind], !items.isEmpty else { return nil }
            return ConfirmRow(id: kind.rawValue, symbol: kind.symbol, title: kind.rawValue, count: items.count,
                              bytes: items.reduce(0) { $0 + $1.sizeBytes })
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(symbol: Symbol.largeFiles, title: "Not scanned yet",
                           message: "Scan your home folder for big files. Nothing is selected or removed without your review.",
                           actionTitle: "Scan", action: { model.startScan(settings: app.settings) })
        case let .scanning(progress):
            ScanProgressPanel(title: "Looking for large files", progress: progress, onCancel: model.cancelScan)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case let .failed(message):
            ErrorStateView(message: message) { model.startScan(settings: app.settings) }
        case .results:
            results
        }
    }

    private var results: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                FilterMenu("Size", options: sizeOptions, selection: $model.minSize)
                FilterMenu("Last opened", options: [(0, "Any date"), (3, "3+ months ago"), (6, "6+ months ago"), (12, "1+ year ago")],
                           selection: $model.ageMonths)
                FilterMenu("Kind", options: [(LargeFileKind?.none, "All kinds")] + LargeFileKind.allCases.map { (Optional($0), $0.rawValue) },
                           selection: $model.kind)
                Label("Library and hidden folders are skipped", systemImage: "info.circle")
                    .labelStyle(TightLabelStyle())
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    .help("Not searched: ~/Library and folders whose name starts with a dot (.venv, .cache, .next, also inside node_modules). Tools manage those files. Space Map shows what they hold.")
                Spacer()
                SegmentedPill([(LargeFilesModel.Grouping.kind, "By kind", nil), (.folder, "By folder", nil)], selection: $model.grouping)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)

            if model.items.isEmpty {
                EmptyStateView(message: "No files of 50 MB or more in your home folder, outside Library and hidden folders.")
                    .topHairline()
            } else if model.groups.isEmpty {
                EmptyStateView(symbol: Symbol.search, title: "No files match these filters",
                               message: "Try a smaller size or a shorter time since last opened.",
                               actionTitle: "Reset filters", action: resetFilters)
                    .topHairline()
            } else {
                TableHeader(columns: [Column("Name and folder"), Column("Last opened", 110), Column("Size", 80, .trailing)], leadingInset: 15)
                    .topHairline()
                list
            }
            footer
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(model.groups) { group in
                        Section {
                            ForEach(group.items) { item in row(item).id(item.id) }
                        } header: {
                            groupHeader(group)
                        }
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(.space) {
                togglePreview()
                return .handled
            }
            .onKeyPress(.downArrow) {
                moveFocus(by: 1, proxy: proxy)
                return .handled
            }
            .onKeyPress(.upArrow) {
                moveFocus(by: -1, proxy: proxy)
                return .handled
            }
            .onAppear { listFocused = true }
        }
    }

    private func groupHeader(_ group: LargeFilesModel.Group) -> some View {
        HStack(spacing: 10) {
            CACheckbox(model.checkState(for: group)) { model.toggle(group: group) }
            Text("\(group.title) · \(CountFormat.items(group.items.count)) · \(ByteFormat.string(group.size))")
                .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, Space.l)
        .frame(height: 28)
        .background(Palette.backgroundPrimary)
    }

    private func row(_ item: ScanItem) -> some View {
        let selectable = model.isSelectable(item)
        let selected = model.selection.contains(item.id)
        let hovered = hoveredItem == item.id
        let focused = focusedItem == item.id && listFocused
        let kind = model.kind(of: item)
        return HoverRow(minHeight: 48, selected: selected) {
            CACheckbox(isOn: selected) { select(item) }
                .opacity(selectable ? 1 : 0.35)
                .allowsHitTesting(selectable)
            Image(systemName: item.isDirectory ? "shippingbox" : kind.symbol)
                .font(.system(size: 18)).foregroundStyle(Palette.viz1).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    if !selectable {
                        Tag(text: "Protected", symbol: "lock").help("This location is protected from removal (home folder root, Photos library or an exclusion).")
                    }
                }
                Text(model.folder(of: item)).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hovered {
                HStack(spacing: 6) {
                    Button { preview(item) } label: { Image(systemName: "eye") }
                        .accessibilityLabel("Quick Look")
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .help("Quick Look (Space)")
                    Button { Finder.reveal([item.url]) } label: { Label("Reveal in Finder", systemImage: Symbol.reveal) }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
                .fixedSize()
            }
            Text(item.lastUsed.map { RelativeDay.string($0) } ?? "Unknown")
                .font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 110, alignment: .leading)
                .help(item.reason)
            Text(ByteFormat.string(item.sizeBytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .font(Typo.body)
        .overlay(alignment: .leading) {
            if focused { Palette.accent.frame(width: 2) }
        }
        .onHover { inside in hoveredItem = inside ? item.id : (hoveredItem == item.id ? nil : hoveredItem) }
        .onTapGesture { select(item) }
        .contextMenu {
            Button("Quick Look") { preview(item) }
            Button("Reveal in Finder") { Finder.reveal([item.url]) }
            if selectable {
                Button(selected ? "Deselect" : "Select") { model.toggle(item) }
            }
        }
    }

    private var footer: some View {
        SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(model.selection.count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(model.selectedBytes)).fontWeight(.medium),
            note: app.settings.dryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings."
                : "Files go to Trash. Nothing is selected for you: these are your files.",
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button { model.isConfirming = true } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
                .disabled(model.selection.isEmpty || model.isRemoving || model.phase != .results)
                .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    // MARK: Actions

    /// Items in on-screen order (groups, then rows), for Quick Look paging and arrow keys.
    private var visibleItems: [ScanItem] {
        model.groups.flatMap(\.items)
    }

    private func select(_ item: ScanItem) {
        focusedItem = item.id
        listFocused = true
        model.toggle(item)
    }

    private func preview(_ item: ScanItem) {
        focusedItem = item.id
        previewURL = item.url
    }

    private func togglePreview() {
        if previewURL != nil {
            previewURL = nil
            return
        }
        let id = focusedItem ?? hoveredItem ?? visibleItems.first?.id
        if let item = visibleItems.first(where: { $0.id == id }) {
            preview(item)
        }
    }

    private func moveFocus(by delta: Int, proxy: ScrollViewProxy) {
        let items = visibleItems
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == focusedItem }
        let next = current.map { min(max($0 + delta, 0), items.count - 1) } ?? 0
        focusedItem = items[next].id
        proxy.scrollTo(items[next].id)
        // Keep an open Quick Look panel in sync with the focused row.
        if previewURL != nil { previewURL = items[next].url }
    }

    /// Sizes from the Settings threshold up; smaller files are not part of the scan.
    private var sizeOptions: [(Int64, String)] {
        let threshold = LargeFilesModel.threshold
        let all: [(Int64, String)] = [(50_000_000, "50 MB+"), (100_000_000, "100 MB+"), (500_000_000, "500 MB+"), (1_000_000_000, "1 GB+")]
        let kept = all.filter { $0.0 >= threshold }
        return kept.first?.0 == threshold ? kept : [(threshold, ByteFormat.string(threshold) + "+")] + kept
    }

    private func resetFilters() {
        model.minSize = LargeFilesModel.threshold
        model.ageMonths = 0
        model.kind = nil
    }
}
