import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// Space Map (WP2): cached tree on open, progressive rescan, drill-down navigation and a basket
/// of folders and files that go to the Trash together through SafeRemover.
@MainActor
@Observable
final class SpaceMapModel {
    enum Root: Hashable {
        case home
        case startupDisk
        case folder(URL)
    }

    enum Phase: Equatable {
        case idle
        /// Reading the cached tree from disk.
        case loading
        case scanning
        case ready
        case failed(String)
    }

    private(set) var env: AppEnvironment
    private(set) var root: Root = .home
    private(set) var phase: Phase = .idle
    private(set) var tree: DiskTree?
    private(set) var scanProgress: ScanProgress?
    /// Current folder (tree index).
    private(set) var current: DiskTree.Index = 0
    /// Items shown on the map and in the side panel (children of `current`, or the partial level while scanning).
    private(set) var items: [MapItem] = []
    /// Bumped whenever `items` changes; the map's layout cache keys on it.
    private(set) var revision = 0
    private(set) var basket: [DiskTree.Index] = []
    private(set) var isRemoving = false
    var mode: MapMode = .treemap
    var isConfirming = false

    /// Called with every tree a scan finishes (not cached ones). Disk History keeps its folder sizes.
    @ObservationIgnored var onFreshTree: ((DiskTree) -> Void)?
    private var scanTask: Task<Void, Never>?
    private var scanToken: UUID?
    private var policyCache: (exclusions: [String], policy: SafetyPolicy)?
    private let volumeName: String

    init(env: AppEnvironment) {
        self.env = env
        self.volumeName = env.volumes.startupVolume()?.name ?? "Macintosh HD"
    }

    func reset(env: AppEnvironment) {
        cancelScan()
        self.env = env
        policyCache = nil
        root = .home
        clearTree()
        phase = .idle
    }

    // MARK: Root

    var rootURL: URL {
        switch root {
        case .home: env.fileSystem.homeDirectory
        case .startupDisk: URL(fileURLWithPath: "/", isDirectory: true)
        case let .folder(url): url
        }
    }

    var rootTitle: String {
        switch root {
        case .home: "Home"
        case .startupDisk: volumeName
        case let .folder(url): url.lastPathComponent
        }
    }

    var rootSymbol: String {
        switch root {
        case .home: "house"
        case .startupDisk: Symbol.disk
        case .folder: Symbol.folder
        }
    }

    func setRoot(_ newRoot: Root) {
        guard newRoot != root else { return }
        cancelScan()
        root = newRoot
        clearTree()
        phase = .idle
        loadOrScan()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Map Folder"
        panel.message = "Choose a folder to map."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setRoot(.folder(url))
    }

    // MARK: Loading and scanning

    /// First visit: show the cached tree instantly, otherwise scan.
    func appear() {
        guard phase == .idle else { return }
        loadOrScan()
    }

    private func loadOrScan() {
        let service = env.disk.tree
        let url = rootURL
        let wanted = root
        phase = .loading
        Task { [weak self] in
            let cached = await Task.detached(priority: .userInitiated) { service.cachedTree(root: url) }.value
            guard let self, self.root == wanted, self.phase == .loading else { return }
            if let cached {
                self.apply(cached)
                self.isFromCache = true
            } else {
                self.startScan()
            }
        }
    }

    func startScan() {
        isFromCache = false
        scanTask?.cancel()
        let token = UUID()
        scanToken = token
        phase = .scanning
        scanProgress = nil
        setItems([])
        let stream = env.disk.tree.scan(root: rootURL)
        scanTask = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self, self.scanToken == token else { return }
                    switch event {
                    case let .progress(progress):
                        self.scanProgress = progress.progress
                        self.setPartial(progress.finishedTopLevel)
                    case let .finished(tree):
                        self.apply(tree)
                        self.onFreshTree?(tree)
                    }
                }
                // The stream can end without a result when it was cancelled.
                guard let self, self.scanToken == token, self.phase == .scanning else { return }
                self.endScanWithoutResult()
            } catch {
                guard let self, self.scanToken == token else { return }
                if error is CancellationError {
                    self.endScanWithoutResult()
                } else {
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        guard phase == .scanning || phase == .loading else { return }
        scanToken = nil
        endScanWithoutResult()
    }

    private func endScanWithoutResult() {
        scanToken = nil
        scanProgress = nil
        phase = tree == nil ? .idle : .ready
        refreshItems()
    }

    private func apply(_ newTree: DiskTree) {
        // Keep the user's place and basket when the same paths still exist.
        let currentPath = tree.map { $0.path(of: current) }
        let basketPaths = tree.map { t in basket.map { t.path(of: $0) } } ?? []
        tree = newTree
        current = currentPath.flatMap { newTree.index(ofPath: $0) } ?? 0
        if newTree[current].kind != .directory { current = 0 }
        basket = basketPaths.compactMap { newTree.index(ofPath: $0) }.filter { newTree[$0].kind != .removed }
        scanToken = nil
        scanProgress = nil
        phase = .ready
        refreshItems()
    }

    private func clearTree() {
        tree = nil
        current = 0
        basket = []
        scanProgress = nil
        setItems([])
    }

    // MARK: Items

    private func setItems(_ newItems: [MapItem]) {
        items = newItems
        revision += 1
    }

    private func setPartial(_ nodes: [WalkedNode]) {
        let sorted = nodes.sorted { $0.size > $1.size }
        let total = Double(sorted.reduce(0) { $0 + $1.size })
        let mapped = sorted.enumerated().map { offset, node in
            MapItem(id: -(offset + 1), name: node.name, kind: node.kind, size: node.size,
                    weight: Self.weight(size: node.size, kind: node.kind, total: total),
                    itemCount: node.itemCount, modified: node.modified, children: [])
        }
        // Avoid relayout when nothing changed between two progress ticks.
        if mapped.map(\.size) != items.map(\.size) || mapped.count != items.count {
            setItems(mapped)
        }
    }

    private func refreshItems() {
        guard let tree else { setItems([]); return }
        setItems(Self.mapItems(tree, parent: current, depth: 2))
    }

    private static func mapItems(_ tree: DiskTree, parent: DiskTree.Index, depth: Int) -> [MapItem] {
        let kids = tree.children(of: parent)
        let total = Double(kids.reduce(Int64(0)) { $0 + tree[$1].size })
        let limit = depth == 2 ? MapLayout.topLimit : MapLayout.innerLimit
        return kids.prefix(limit).map { index in
            let node = tree[index]
            let children = depth > 1 && node.kind == .directory ? mapItems(tree, parent: index, depth: depth - 1) : []
            return MapItem(id: index, name: node.name, kind: node.kind, size: node.size,
                           weight: weight(size: node.size, kind: node.kind, total: total),
                           itemCount: node.itemCount, modified: node.modified, children: children)
        }
    }

    /// "No access" folders have size 0 but must still be visible as a hatched block.
    private static func weight(size: Int64, kind: DiskNodeKind, total: Double) -> Double {
        guard kind == .noAccess else { return Double(size) }
        return max(Double(size), total > 0 ? total * 0.015 : 1)
    }

    // MARK: Navigation

    var currentNode: DiskTree.Node? { tree?[current] }

    var crumbs: [DiskTree.Index] { tree?.ancestry(of: current) ?? [] }

    func title(of index: DiskTree.Index) -> String {
        index == 0 ? rootTitle : tree?[index].name ?? ""
    }

    /// Opens a block: a folder directly, or for a file the folder it sits in.
    func open(_ item: MapItem, parent: MapItem?) {
        guard phase == .ready else { return }
        if item.isDrillable || canDrill(item.id) {
            go(to: item.id)
        } else if let parent, canDrill(parent.id) {
            go(to: parent.id)
        }
    }

    func canDrill(_ index: DiskTree.Index) -> Bool {
        guard let tree, index >= 0, index < tree.nodes.count else { return false }
        return tree[index].kind == .directory && !tree.children(of: index).isEmpty
    }

    func go(to index: DiskTree.Index) {
        guard let tree, index >= 0, index < tree.nodes.count, tree[index].kind == .directory else { return }
        current = index
        refreshItems()
    }

    func goUp() {
        guard let parent = tree?.parent(of: current) else { return }
        go(to: parent)
    }

    func url(of index: DiskTree.Index) -> URL? {
        guard let tree, index >= 0 else { return nil }
        return URL(fileURLWithPath: tree.path(of: index), isDirectory: tree[index].isDirectoryLike)
    }

    func reveal(_ index: DiskTree.Index) {
        guard let url = url(of: index) else { return }
        Finder.reveal([url])
    }

    // MARK: Basket

    private func policy(exclusions: [String]) -> SafetyPolicy {
        if let cached = policyCache, cached.exclusions == exclusions { return cached.policy }
        let policy = env.userFilesPolicy(exclusions: exclusions)
        policyCache = (exclusions, policy)
        return policy
    }

    /// nil when the item may go to the basket, otherwise why not (shown as help text).
    func basketBlockReason(_ index: DiskTree.Index, exclusions: [String]) -> String? {
        guard let tree, phase == .ready, index > 0, index < tree.nodes.count else { return "Still scanning" }
        switch tree[index].kind {
        case .noAccess: return "No access. Grant Full Disk Access to see inside"
        case .smallFiles: return "Many small files. Open the folder to pick them"
        case .removed: return "Already removed"
        default: break
        }
        guard let url = url(of: index) else { return "Unknown location" }
        if case let .blocked(reason) = policy(exclusions: exclusions).check(url, mode: .trash) {
            return "Protected: \(reason)"
        }
        return nil
    }

    func isInBasket(_ index: DiskTree.Index) -> Bool { basket.contains(index) }

    func toggleBasket(_ index: DiskTree.Index, exclusions: [String]) {
        if let pos = basket.firstIndex(of: index) {
            basket.remove(at: pos)
            return
        }
        guard let tree, basketBlockReason(index, exclusions: exclusions) == nil else { return }
        // A folder already in the basket covers everything inside it.
        let ancestors = Set(tree.ancestry(of: index).dropLast())
        guard basket.allSatisfy({ !ancestors.contains($0) }) else { return }
        basket.removeAll { tree.ancestry(of: $0).contains(index) }
        basket.append(index)
    }

    func removeFromBasket(_ index: DiskTree.Index) {
        basket.removeAll { $0 == index }
    }

    var basketBytes: Int64 {
        guard let tree else { return 0 }
        return basket.reduce(0) { $0 + tree[$1].size }
    }

    func basketName(_ index: DiskTree.Index) -> String { tree?[index].name ?? "" }
    func basketSize(_ index: DiskTree.Index) -> Int64 { tree?[index].size ?? 0 }

    var confirmRows: [ConfirmRow] {
        guard let tree else { return [] }
        return basket.map { index in
            let node = tree[index]
            return ConfirmRow(id: String(index), symbol: node.isDirectoryLike ? Symbol.folder : Symbol.file,
                              title: node.name, count: max(1, node.itemCount), bytes: node.size)
        }
    }

    func removeBasket(app: AppModel) async {
        guard let before = tree, !basket.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let settings = app.settings
        var indexByID: [ScanItem.ID: DiskTree.Index] = [:]
        let items: [ScanItem] = basket.map { index in
            let node = before[index]
            let item = ScanItem(
                url: URL(fileURLWithPath: before.path(of: index), isDirectory: node.isDirectoryLike),
                sizeBytes: node.size,
                isDirectory: node.isDirectoryLike,
                moduleID: .spaceMap,
                categoryID: node.isDirectoryLike ? "folder" : "file",
                risk: .review,
                selectedByDefault: false,
                reason: "Added to the basket on the Space Map",
                lastUsed: node.modified,
                mode: .trash
            )
            indexByID[item.id] = index
            return item
        }
        let remover = env.userFilesRemover(exclusions: settings.exclusions)
        let report = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: settings.dryRun,
                                                         unchangedSince: before.scannedAt))

        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let removed = report.succeeded.compactMap { indexByID[$0] }
        if !removed.isEmpty, var updated = tree {
            updated.markRemoved(removed)
            // Stay inside the map: if the open folder was removed, go to its nearest surviving parent.
            if let survivor = updated.ancestry(of: current).reversed().first(where: { idx in
                !updated.ancestry(of: idx).contains { updated[$0].kind == .removed }
            }) {
                current = survivor
            } else {
                current = 0
            }
            tree = updated
            basket.removeAll { removed.contains($0) }
            refreshItems()
            persist(updated)
        }
        let trashed = report.trashed
        app.showToast(
            "Moved \(count) to Trash, \(size)\(report.problemsNote)",
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, restoring: before, app: app) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func undo(_ trashed: [TrashedItem], restoring before: DiskTree, app: AppModel) {
        let remover = env.userFilesRemover(exclusions: app.settings.exclusions)
        let failed = remover.restore(trashed)
        if failed.isEmpty {
            app.showToast("Restored \(CountFormat.items(trashed.count)) from Trash")
            // Everything is back where it was: the map before removal is accurate again.
            if tree?.rootPath == before.rootPath {
                apply(before)
                persist(before)
            }
        } else {
            app.showToast("Restored \(trashed.count - failed.count), \(failed.count) could not be put back. Rescanning.")
            startScan()
        }
    }

    private func persist(_ tree: DiskTree) {
        let service = env.disk.tree
        Task.detached(priority: .utility) { service.store(tree) }
    }

    // MARK: Header text

    var meta: String? {
        switch phase {
        case .ready:
            guard let tree else { return nil }
            let ago = tree.scannedAt.formatted(.relative(presentation: .named))
            return "Scanned \(ago) · \(ByteFormat.string(tree.totalSize))" + (env.isDemo ? " · demo data" : "")
        case .scanning: return "Scanning…"
        case .loading: return "Loading…"
        default: return nil
        }
    }

    var inaccessibleCount: Int { tree?.inaccessible.count ?? 0 }

    /// The tree on screen was read from the cache, not scanned in this session.
    private(set) var isFromCache = false
}
