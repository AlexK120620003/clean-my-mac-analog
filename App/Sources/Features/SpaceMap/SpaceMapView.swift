import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Mockups 1g (treemap, hover, basket) and 1h (sunburst), on real data from `DiskTreeService`.
struct SpaceMapView: View {
    @Environment(AppModel.self) private var app
    @State private var hover: Int?
    @State private var dontAskAgain = false

    private var map: SpaceMapModel { app.spaceMap }

    var body: some View {
        @Bindable var bindable = app.spaceMap
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Space Map", subtitle: "What takes up space in \(map.rootTitle). Click a block to go inside.", meta: map.meta) {
                    rootMenu
                    SegmentedPill([(MapMode.treemap, "Treemap", "square.grid.2x2"), (MapMode.sunburst, "Sunburst", "circle.dashed.inset.filled")],
                                  selection: $bindable.mode)
                    scanButton
                }
                .padding(.bottom, -2)
                if showPermissionCallout {
                    PermissionCallout(
                        message: "\(map.inaccessibleCount) \(map.inaccessibleCount == 1 ? "folder" : "folders") could not be read and \(map.inaccessibleCount == 1 ? "is" : "are") shown hatched.",
                        action: app.openFullDiskAccess
                    )
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 12)
                }
                if showRescanCallout {
                    HStack(spacing: 10) {
                        InfoCallout("This map is from an earlier scan, when \(map.inaccessibleCount) \(map.inaccessibleCount == 1 ? "folder was" : "folders were") locked. Full Disk Access is on now, so a rescan can see inside.")
                        Button { map.startScan() } label: { Label("Rescan", systemImage: Symbol.rescan) }
                            .buttonStyle(CAButtonStyle(.primary))
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 12)
                }
                if map.phase == .scanning {
                    progressStrip
                } else {
                    breadcrumbs
                }
                HStack(spacing: 0) {
                    mapArea
                        .padding(.leading, Space.gutter)
                        .padding(.trailing, Space.l)
                        .padding(.top, Space.m)
                        .padding(.bottom, Space.l)
                    sidePanel.frame(width: 300)
                }
                .topHairline()
            }
            if map.isConfirming {
                ConfirmRemovalDialog(
                    count: map.basket.count,
                    bytes: map.basketBytes,
                    rows: map.confirmRows,
                    dryRun: app.settings.dryRun,
                    dontAskAgain: $dontAskAgain,
                    onCancel: { map.isConfirming = false },
                    onConfirm: {
                        map.isConfirming = false
                        Task { await map.removeBasket(app: app) }
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: map.isConfirming)
        .animation(.easeOut(duration: 0.2), value: map.current)
        .onAppear {
            app.refreshSystemState()
            map.appear()
        }
        .onChange(of: map.revision) { hover = nil }
    }

    private var showRescanCallout: Bool {
        app.fullDiskAccess == .granted && map.isFromCache && map.inaccessibleCount > 0 && map.phase == .ready
    }

    private var showPermissionCallout: Bool {
        app.fullDiskAccess != .granted && map.inaccessibleCount > 0 && map.phase == .ready
    }

    // MARK: Header controls

    private var rootMenu: some View {
        Menu {
            Button { map.setRoot(.home) } label: { Label("Home", systemImage: "house") }
            Button { map.setRoot(.startupDisk) } label: { Label(app.volume?.name ?? "Macintosh HD", systemImage: Symbol.disk) }
            Divider()
            Button("Choose Folder…") { map.chooseFolder() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: map.rootSymbol).foregroundStyle(Palette.textSecondary)
                Text(map.rootTitle).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .font(Typo.caption)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(map.phase == .scanning || map.isRemoving)
        .help("What to map")
    }

    @ViewBuilder
    private var scanButton: some View {
        if map.phase == .scanning || map.phase == .loading {
            Button("Cancel") { map.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
        } else {
            Button { map.startScan() } label: {
                Label(map.tree == nil ? "Scan" : "Rescan", systemImage: Symbol.rescan)
            }
            .buttonStyle(CAButtonStyle(.secondary))
            .disabled(map.isRemoving)
        }
    }

    // MARK: Breadcrumbs and progress

    private var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button { map.goUp() } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 28, height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.separatorStrong))
            }
            .buttonStyle(.plain)
            .disabled(map.current == 0 || map.tree == nil)
            .help("Back")
            let crumbs = map.crumbs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(crumbs.enumerated()), id: \.element) { position, index in
                        if position > 0 {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                        }
                        let isLast = position == crumbs.count - 1
                        Button { map.go(to: index) } label: {
                            Label(map.title(of: index), systemImage: position == 0 ? map.rootSymbol : Symbol.folder)
                                .labelStyle(TightLabelStyle())
                                .font(Typo.body)
                                .lineLimit(1)
                                .foregroundStyle(isLast ? Palette.textPrimary : Palette.textSecondary)
                                .padding(.horizontal, 8)
                                .frame(height: 26)
                                .background(isLast ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Spacer(minLength: 8)
            if let node = map.currentNode {
                Text("\(ByteFormat.string(node.size)) · \(CountFormat.items(node.itemCount))")
                    .font(Typo.caption.monospacedDigit())
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize()
            }
        }
        .frame(height: 26)
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    private var progressStrip: some View {
        let progress = map.scanProgress
        return HStack(spacing: Space.s) {
            ProgressBar(fraction: progress?.fraction).frame(width: 160)
            Text(progress?.currentPath ?? map.rootURL.path)
                .font(Typo.monoSmall)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(CountFormat.items(progress?.itemsFound ?? 0)) · \(ByteFormat.string(progress?.bytesFound ?? 0))")
                .font(Typo.caption.monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
                .fixedSize()
        }
        .frame(height: 26)
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    // MARK: Map

    @ViewBuilder
    private var mapArea: some View {
        switch map.phase {
        case let .failed(message):
            ErrorStateView(title: "Could not map \(map.rootTitle)", message: message, retry: { map.startScan() })
        case .idle:
            EmptyStateView(symbol: Symbol.spaceMap, title: "Not mapped yet",
                           message: "Scan to see which folders take up the most space. Nothing is removed without your review.",
                           actionTitle: "Scan", action: { map.startScan() })
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .scanning where map.items.isEmpty:
            VStack(spacing: Space.s) {
                ProgressView().controlSize(.small)
                Text("Measuring \(map.rootTitle)…").font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready where map.items.isEmpty:
            EmptyStateView(symbol: Symbol.folder, title: "This folder is empty",
                           message: "Nothing here takes up space.", actionTitle: map.current == 0 ? nil : "Back", action: map.current == 0 ? nil : { map.goUp() })
        default:
            SpaceMapCanvas(
                items: map.items,
                revision: map.revision,
                mode: map.mode,
                centerTitle: map.current == 0 ? map.rootTitle : map.title(of: map.current),
                centerSize: map.phase == .scanning ? (map.scanProgress?.bytesFound ?? 0) : (map.currentNode?.size ?? 0),
                hover: $hover,
                onClick: { item, parent in
                    hover = nil
                    map.open(item, parent: parent)
                },
                hint: hint
            )
            .contextMenu { contextMenu }
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        if let index = hover, index >= 0, map.phase == .ready {
            if map.canDrill(index) {
                Button("Open") { map.go(to: index) }
            }
            Button("Reveal in Finder") { map.reveal(index) }
            basketMenuButton(index)
        }
    }

    @ViewBuilder
    private func basketMenuButton(_ index: Int) -> some View {
        if map.isInBasket(index) {
            Button("Remove from Basket") { map.removeFromBasket(index) }
        } else {
            Button("Add to Basket") { map.toggleBasket(index, exclusions: app.settings.exclusions) }
                .disabled(map.basketBlockReason(index, exclusions: app.settings.exclusions) != nil)
        }
    }

    private func hint(_ item: MapItem, _ parent: MapItem?) -> String {
        if map.phase == .scanning { return "Still scanning" }
        switch item.kind {
        case .noAccess: return "Grant Full Disk Access to see inside"
        case .smallFiles: return "Files under 512 KB, merged into one block"
        case .package: return "Bundle, shown as one item"
        default: break
        }
        if map.canDrill(item.id) { return "Click to open" }
        if let parent { return "In " + parent.name }
        return item.kind == .file ? "File" : "Empty folder"
    }

    // MARK: Side panel

    private var sidePanel: some View {
        let kids = map.items
        let maxSize = Double(max(kids.first?.size ?? 1, 1))
        let exclusions = app.settings.exclusions
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(map.phase == .scanning ? map.rootTitle : map.title(of: map.current)).font(Typo.bodyMedium).lineLimit(1)
                Text(map.phase == .scanning ? "measured so far" : "by size").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                Spacer()
            }
            .padding(.horizontal, Space.m)
            .padding(.top, 14)
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(kids.enumerated()), id: \.element.id) { position, item in
                        sideRow(item, position: position, maxSize: maxSize, exclusions: exclusions)
                    }
                }
                .padding(.horizontal, 8)
            }
            basketCard
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }

    private func sideRow(_ item: MapItem, position: Int, maxSize: Double, exclusions: [String]) -> some View {
        let inBasket = map.isInBasket(item.id)
        let blocked = inBasket ? nil : map.basketBlockReason(item.id, exclusions: exclusions)
        let highlighted = hover == item.id
        let symbol = switch item.kind {
        case .noAccess: Symbol.lockedFolder
        case .file: Symbol.file
        case .smallFiles: "doc.on.doc"
        case .package: "shippingbox"
        default: Symbol.folder
        }
        return HStack(spacing: 10) {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(Palette.textSecondary).frame(width: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.kind == .noAccess ? "No access" : ByteFormat.string(item.size))
                        .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                .font(Typo.body)
                MeterBar(Double(item.size) / maxSize,
                         color: item.kind == .noAccess ? Palette.textTertiary : MapLayout.baseColor(position, kind: item.kind),
                         height: 3)
            }
            .contentShape(Rectangle())
            .onTapGesture { map.open(item, parent: nil) }
            .accessibleRow { map.open(item, parent: nil) }
            .accessibilityHint(item.kind == .file ? "" : "Opens the folder")
            if item.id >= 0 {
                Button {
                    map.toggleBasket(item.id, exclusions: exclusions)
                } label: {
                    Image(systemName: inBasket ? "checkmark" : blocked == nil ? "plus" : "lock")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(inBasket ? Palette.accentText : blocked == nil ? Palette.textSecondary : Palette.textTertiary)
                        .frame(width: 24, height: 24)
                        .background(inBasket ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Radius.row))
                        .overlay(RoundedRectangle(cornerRadius: Radius.row).strokeBorder(inBasket ? Palette.accent : Palette.separatorStrong))
                }
                .buttonStyle(.plain)
                .disabled(blocked != nil)
                .help(inBasket ? "Remove from basket" : blocked ?? "Add to basket")
                .accessibilityLabel(inBasket ? "Remove \(item.name) from basket" : "Add \(item.name) to basket")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(highlighted ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
        .onHover { inside in
            if inside { hover = item.id } else if hover == item.id { hover = nil }
        }
        .contextMenu {
            if item.id >= 0, map.phase == .ready {
                if map.canDrill(item.id) { Button("Open") { map.go(to: item.id) } }
                Button("Reveal in Finder") { map.reveal(item.id) }
                basketMenuButton(item.id)
            }
        }
    }

    private var basketCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: Symbol.basket).foregroundStyle(Palette.accentText)
                Text("Basket").font(Typo.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                Text(map.basket.isEmpty ? "Empty" : "\(CountFormat.items(map.basket.count)) · \(ByteFormat.string(map.basketBytes))")
                    .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
            }
            if map.basket.isEmpty {
                Text("Add folders or files with + and move them to Trash together.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else {
                ScrollView {
                    WrapLayout(spacing: 5, lineSpacing: 5) {
                        ForEach(map.basket, id: \.self) { index in
                            HStack(spacing: 5) {
                                Text(map.basketName(index)).lineLimit(1)
                                Text(ByteFormat.string(map.basketSize(index))).foregroundStyle(Palette.textTertiary)
                                Button { map.removeFromBasket(index) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.system(size: 11.5))
                            .padding(.leading, 8)
                            .padding(.trailing, 5)
                            .frame(height: 22)
                            .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: Radius.row))
                            .contextMenu { Button("Reveal in Finder") { map.reveal(index) } }
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
            Button {
                map.isConfirming = true
            } label: {
                Label(map.isRemoving ? "Moving to Trash…" : "Move basket to Trash", systemImage: Symbol.trash)
            }
            .buttonStyle(CAButtonStyle(.primary, fullWidth: true))
            .disabled(map.basket.isEmpty || map.isRemoving || map.phase != .ready)
        }
        .padding(Space.s)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.separator))
        .padding(8)
    }
}
