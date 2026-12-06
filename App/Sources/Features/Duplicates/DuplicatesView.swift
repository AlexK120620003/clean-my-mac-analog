import CleanCoreKit
import CleanMacKit
import CleanUI
import QuickLook
import SwiftUI

/// Brief 5.6: identical files in more than one place, and photos that look alike.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var app
    /// Kept in the model, so leaving the screen and coming back shows the same tab.
    private var tab: DuplicatesModel.Tab {
        get { model.tab }
        nonmutating set { model.tab = newValue }
    }
    @State private var previewURL: URL?
    @State private var previewList: [URL] = []

    private var model: DuplicatesModel { app.duplicates }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Duplicates", subtitle: "Identical files, and photos that look alike.", meta: meta) {
                    headerActions
                    SegmentedPill([(DuplicatesModel.Tab.duplicates, "Duplicates", nil), (.similar, "Similar Photos", nil)],
                                  selection: Binding(get: { model.tab }, set: { model.tab = $0 }))
                }
                if showPermissionCallout {
                    PermissionCallout(
                        message: "\(CountFormat.items(inaccessibleCount)) folders could not be read, so files in them are not compared.",
                        action: app.openFullDiskAccess
                    )
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                }
                if tab == .duplicates {
                    DuplicateGroupsSection(preview: preview)
                } else {
                    SimilarPhotosSection(preview: preview)
                }
            }
            if let confirming = model.confirming {
                confirmDialog(confirming).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.confirming)
        .quickLookPreview($previewURL, in: previewList)
        .onAppear {
            // Debug/screenshot helper: `--args -startScreen duplicates -duplicatesTab similar`.
            if UserDefaults.standard.string(forKey: "duplicatesTab") == "similar", model.photoPhase == .idle {
                tab = .similar
                model.startPhotoScan(settings: app.settings)
            }
            if model.phase == .idle { model.startScan(settings: app.settings) }
        }
    }

    private func preview(_ url: URL, in list: [URL]) {
        previewList = list
        previewURL = url
    }

    // MARK: Header

    private var meta: String? {
        switch tab {
        case .duplicates:
            switch model.phase {
            case .results:
                guard let result = model.result else { return nil }
                let ago = result.finishedAt.formatted(.relative(presentation: .named))
                return "Scanned \(ago)" + (app.env.isDemo ? " · demo data" : "")
            case .scanning: return "Scanning…"
            default: return nil
            }
        case .similar:
            switch model.photoPhase {
            case .results:
                guard let result = model.photoResult else { return nil }
                let ago = result.finishedAt.formatted(.relative(presentation: .named))
                return "Scanned \(ago) · \(CountFormat.grouped(result.photosAnalyzed)) photos"
            case .scanning: return "Analysing photos…"
            default: return nil
            }
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        Menu {
            Button("Choose Folder…") { model.chooseRoot(settings: app.settings) }
            if model.root != model.home {
                Button("Home Folder") { model.resetRoot(settings: app.settings) }
            }
        } label: {
            Label(model.rootTitle, systemImage: "folder")
        }
        .menuStyle(.button)
        .buttonStyle(CAButtonStyle(.secondary))
        .fixedSize()
        .help("Folder to look in")

        if isScanning {
            // The progress panel below has the Cancel button.
            ProgressView().controlSize(.small)
        } else if tab == .duplicates || model.similarAvailable {
            Button {
                tab == .duplicates ? model.startScan(settings: app.settings) : model.startPhotoScan(settings: app.settings)
            } label: {
                Label(hasResult ? "Rescan" : "Scan", systemImage: Symbol.rescan)
            }
            .buttonStyle(CAButtonStyle(.secondary))
        }
    }

    private var isScanning: Bool {
        if tab == .duplicates, case .scanning = model.phase { return true }
        if tab == .similar, case .scanning = model.photoPhase { return true }
        return false
    }

    private var hasResult: Bool { tab == .duplicates ? model.result != nil : model.photoResult != nil }

    private var inaccessibleCount: Int {
        tab == .duplicates ? model.result?.inaccessible.count ?? 0 : model.photoResult?.inaccessible.count ?? 0
    }

    private var showPermissionCallout: Bool {
        app.fullDiskAccess != .granted && inaccessibleCount > 0
    }

    // MARK: Confirm

    private func confirmDialog(_ which: DuplicatesModel.Tab) -> some View {
        let count = which == .duplicates ? model.selection.subtracting(model.blocked).count : model.selectedPhotos.count
        let bytes = which == .duplicates ? model.selectedBytes : model.selectedPhotoBytes
        let row = which == .duplicates
            ? ConfirmRow(id: "dup", symbol: Symbol.duplicates, title: "Extra copies of identical files", count: count, bytes: bytes)
            : ConfirmRow(id: "photo", symbol: "photo.on.rectangle", title: "Similar photos", count: count, bytes: bytes)
        return ConfirmRemovalDialog(
            count: count,
            bytes: bytes,
            rows: [row],
            dryRun: app.settings.dryRun,
            dontAskAgain: Binding(get: { app.settings.dontAskForSafe }, set: { app.settings.dontAskForSafe = $0 }),
            onCancel: { model.confirming = nil },
            onConfirm: {
                model.confirming = nil
                Task {
                    if which == .duplicates { await model.removeSelected(app: app) } else { await model.removeSelectedPhotos(app: app) }
                }
            }
        )
    }
}

// MARK: - Duplicates tab

private struct DuplicateGroupsSection: View {
    @Environment(AppModel.self) private var app
    let preview: (URL, [URL]) -> Void
    @State private var hovered: String?

    private var model: DuplicatesModel { app.duplicates }

    var body: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(symbol: Symbol.duplicates, title: "Not scanned yet",
                           message: "Look for identical files in your home folder. One copy of every file is always kept.",
                           actionTitle: "Scan", action: { model.startScan(settings: app.settings) })
        case let .scanning(progress):
            DuplicateProgressPanel(
                title: "Looking for duplicates",
                path: progress?.currentPath,
                primary: (CountFormat.grouped(progress?.filesSeen ?? 0), "files seen"),
                detail: progress?.detail ?? "Walking folders",
                fraction: progress?.fraction,
                onCancel: model.cancelScan
            )
            .padding(.horizontal, Space.gutter)
            .frame(maxHeight: .infinity, alignment: .top)
        case let .failed(message):
            ErrorStateView(message: message) { model.startScan(settings: app.settings) }
        case .results:
            results
        }
    }

    private var ruleBinding: Binding<KeepRule> {
        Binding(get: { model.rule }, set: { value in
            if value == .inFolder("") { model.chooseKeepFolder() } else { model.rule = value }
        })
    }

    private var ruleOptions: [(KeepRule, String)] {
        var options: [(KeepRule, String)] = [(.smart, KeepRule.smart.title), (.newest, KeepRule.newest.title), (.oldest, KeepRule.oldest.title)]
        if case .inFolder = model.rule { options.append((model.rule, model.rule.title)) }
        options.append((.inFolder(""), "Keep in folder…"))
        return options
    }

    private var results: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                InfoCallout("Photos libraries are managed by Photos and never scanned here; Photos has its own Duplicates album. APFS clones look like duplicates, but removing one frees almost nothing.")
                FilterMenu("Auto-select", options: ruleOptions, selection: ruleBinding)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)

            if model.projectOnlyGroupCount > 0 {
                HStack {
                    Toggle(isOn: Binding(get: { model.showProjectGroups }, set: { model.showProjectGroups = $0 })) {
                        Text("Show \(CountFormat.grouped(model.projectOnlyGroupCount)) groups found only inside project folders (git, databases)")
                            .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                    .toggleStyle(CAToggleStyle())
                    Spacer()
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.s)
            }
            if model.visibleGroups.isEmpty {
                EmptyStateView(title: "No duplicates found",
                               message: "No identical files of 100 KB or more in \(model.root == model.home ? "your home folder, outside Library" : model.rootTitle).")
                    .topHairline()
            } else {
                TableHeader(columns: [Column("Group"), Column("Copies", 70, .trailing), Column("Extra space", 90, .trailing)], leadingInset: 18)
                    .topHairline()
                list
            }
            footer
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.visibleGroups) { group in
                    groupRow(group)
                    if model.expanded.contains(group.id) {
                        let keeper = model.keeperIndex(group)
                        ForEach(Array(group.files.enumerated()), id: \.element.path) { index, file in
                            copyRow(file, group: group, isKeeper: index == keeper)
                        }
                    }
                }
            }
        }
    }

    private func groupRow(_ group: DuplicateGroup) -> some View {
        let open = model.expanded.contains(group.id)
        return HoverRow(minHeight: 44, selected: model.checkState(for: group) != .off) {
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.textTertiary).frame(width: 12)
            CACheckbox(model.checkState(for: group)) { model.toggle(group: group) }
            Image(systemName: symbol(for: group.displayName)).foregroundStyle(Palette.viz1).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.displayName).lineLimit(1).truncationMode(.middle)
                Text("\(ByteFormat.string(group.files.first?.allocatedSize ?? 0)) each")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(group.files.count)").monospacedDigit().frame(width: 70, alignment: .trailing)
            Text(ByteFormat.string(group.wastedBytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
        .font(Typo.body)
        .contentShape(Rectangle())
        .onTapGesture { model.toggleExpanded(group) }
    }

    private func copyRow(_ file: DuplicateFile, group: DuplicateGroup, isKeeper: Bool) -> some View {
        let selected = model.selection.contains(file.path)
        let selectable = model.isSelectable(file)
        return HStack(spacing: 12) {
            Color.clear.frame(width: 30)
            CACheckbox(isOn: selected) { toggle(file, group) }
                .opacity(selectable ? 1 : 0.35)
                .allowsHitTesting(selectable)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(Typo.caption).lineLimit(1).truncationMode(.middle)
                Text(PathFormat.abbreviated(file.folder, home: model.home))
                    .font(Typo.monoSmall).foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hovered == file.path {
                HStack(spacing: 6) {
                    Button { preview(file.url, group.files.map(\.url)) } label: { Image(systemName: "eye") }
                        .accessibilityLabel("Quick Look")
                        .buttonStyle(CAButtonStyle(.secondary, size: .small)).help("Quick Look")
                    Button { Finder.reveal([file.url]) } label: { Image(systemName: Symbol.reveal) }
                        .accessibilityLabel("Reveal in Finder")
                        .buttonStyle(CAButtonStyle(.secondary, size: .small)).help("Reveal in Finder")
                }
                .fixedSize()
            }
            if file.inCodeProject {
                Tag(text: "Project folder", symbol: "chevron.left.forwardslash.chevron.right")
                    .help("This copy is inside a git, hg or svn working copy or a PostgreSQL data folder. It is never selected for you: removing it could break the project.")
            }
            if !selectable {
                Tag(text: "Protected", symbol: "lock").help("This location is protected from removal (home folder root or an exclusion).")
            } else if isKeeper && !selected {
                Tag(text: "Keep", tint: Palette.riskSafe, background: Palette.riskSafeSoft)
            }
            Text(file.modified.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, Space.l)
        .frame(height: 40)
        .background(Palette.fillTrack.opacity(selected ? 0.9 : 0.5))
        .bottomHairline()
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside ? file.path : (hovered == file.path ? nil : hovered) }
        .onTapGesture { toggle(file, group) }
        .contextMenu {
            Button("Quick Look") { preview(file.url, group.files.map(\.url)) }
            Button("Reveal in Finder") { Finder.reveal([file.url]) }
        }
    }

    private func toggle(_ file: DuplicateFile, _ group: DuplicateGroup) {
        if !model.toggle(file, in: group), model.isSelectable(file) {
            app.showToast("One copy of every file is always kept. Deselect another copy first.")
        }
    }

    private var footer: some View {
        let count = model.selection.subtracting(model.blocked).count
        return SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(model.selectedBytes)).fontWeight(.medium)
                + Text(" of ") + Text(ByteFormat.string(model.wastedBytes)).fontWeight(.medium) + Text(" in extra copies"),
            note: app.settings.dryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings."
                : "One copy of every file is always kept. Extra copies go to Trash.",
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button { model.confirming = .duplicates } label: { Label("Move extra copies to Trash", systemImage: Symbol.trash) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
                .disabled(count == 0 || model.isRemoving || model.phase != .results)
                .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    private func symbol(for name: String) -> String {
        if PhotoKinds.isPhoto(name) { return "photo" }
        return LargeFileKind.classify(name).symbol
    }
}

// MARK: - Progress

/// Same look as `ScanProgressPanel`, with counters that fit hashing (files, stage) instead of bytes found.
struct DuplicateProgressPanel: View {
    let title: String
    let path: String?
    let primary: (String, String)
    let detail: String
    let fraction: Double?
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: Space.m) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Typo.headline)
                    Text(PathFormat.middleTruncated(path ?? "Preparing…", max: 74))
                        .font(Typo.mono).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(primary.0).font(Typo.number(22)).contentTransition(.numericText())
                    Text(primary.1).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                Button("Cancel", action: onCancel).buttonStyle(CAButtonStyle(.secondary))
            }
            ProgressBar(fraction: fraction)
            Text(detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .padding(22)
        .tideSurface(radius: Radius.hero)
    }
}
