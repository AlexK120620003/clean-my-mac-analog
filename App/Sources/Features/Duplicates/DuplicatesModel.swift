import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// Duplicates and Similar Photos (brief 5.6, WP7). Exact duplicates are found by staged hashing
/// and pre-selected by the keep rule (one copy of every file always stays). Similar photos are
/// only suggested: nothing is selected until the user asks. Removal is Trash only, through
/// `SafeRemover` with the user-files policy, dry run aware, with Undo.
@MainActor
@Observable
final class DuplicatesModel {
    enum Phase: Equatable {
        case idle
        case scanning(DuplicateScanProgress?)
        case results
        case failed(String)

        static func == (a: Phase, b: Phase) -> Bool {
            switch (a, b) {
            case (.idle, .idle), (.results, .results), (.scanning, .scanning): true
            case let (.failed(x), .failed(y)): x == y
            default: false
            }
        }
    }

    enum PhotoPhase: Equatable {
        case idle
        case scanning(SimilarPhotoProgress?)
        case results
        case failed(String)

        static func == (a: PhotoPhase, b: PhotoPhase) -> Bool {
            switch (a, b) {
            case (.idle, .idle), (.results, .results), (.scanning, .scanning): true
            case let (.failed(x), .failed(y)): x == y
            default: false
            }
        }
    }

    private(set) var env: AppEnvironment
    /// Folder both scans look at: home by default, or a folder inside it.
    private(set) var root: String

    // Duplicates
    private(set) var phase: Phase = .idle
    private(set) var result: DuplicateScanResult?
    private(set) var groups: [DuplicateGroup] = []
    /// Copies the removal policy refuses (directly in ~, exclusions): never selectable.
    private(set) var blocked: Set<String> = []
    var selection: Set<String> = []
    var expanded: Set<String> = []
    /// Groups where every copy is inside a project folder are hidden unless asked for: nothing
    /// there is selected for you, and build outputs would bury everything else.
    var showProjectGroups = false
    var rule: KeepRule = .smart {
        didSet { if rule != oldValue { applyRule() } }
    }

    // Similar photos
    private(set) var photoPhase: PhotoPhase = .idle
    private(set) var photoResult: SimilarPhotoResult?
    private(set) var photoGroups: [SimilarPhotoGroup] = []
    var photoSelection: Set<String> = []
    /// Photos the removal policy refuses.
    private(set) var photoBlocked: Set<String> = []
    var level: SimilarityLevel = .balanced {
        didSet { if level != oldValue { regroupPhotos() } }
    }

    var isRemoving = false
    var confirming: Tab?

    enum Tab: Hashable { case duplicates, similar }
    /// Tab the screen shows; survives navigation like the scan results do.
    var tab: Tab = .duplicates

    /// Settings > Exclusions at the time of the last scan, for the removal policy.
    private var exclusions: [String] = []
    private var scanTask: Task<Void, Never>?
    private var photoTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
        // Debug/screenshot helper: `--args -duplicatesRoot /some/folder`. Removal stays limited
        // to home by the user-files policy whatever the scanned folder is.
        self.root = UserDefaults.standard.string(forKey: "duplicatesRoot").map(DiskPath.normalize)
            ?? env.fileSystem.homeDirectory.path
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        photoTask?.cancel()
        self.env = env
        root = env.fileSystem.homeDirectory.path
        phase = .idle
        result = nil
        groups = []
        blocked = []
        selection = []
        expanded = []
        photoPhase = .idle
        photoResult = nil
        photoGroups = []
        photoSelection = []
        confirming = nil
    }

    var home: String { DiskPath.normalize(env.fileSystem.homeDirectory.path) }
    var similarAvailable: Bool { env.duplicates.imageFeatures != nil }
    var rootTitle: String { root == home ? "Home folder" : PathFormat.abbreviated(root, home: home) }

    // MARK: Derived (duplicates)

    var visibleGroups: [DuplicateGroup] {
        showProjectGroups ? groups : groups.filter { !$0.files.allSatisfy(\.inCodeProject) }
    }

    var projectOnlyGroupCount: Int { groups.filter { $0.files.allSatisfy(\.inCodeProject) }.count }

    var wastedBytes: Int64 { visibleGroups.reduce(0) { $0 + $1.wastedBytes } }

    var selectedFiles: [DuplicateFile] {
        groups.flatMap(\.files).filter { selection.contains($0.path) }
    }

    var selectedBytes: Int64 { selectedFiles.reduce(0) { $0 + $1.allocatedSize } }

    func keeperIndex(_ group: DuplicateGroup) -> Int {
        DuplicateSelection.keeperIndex(in: group, rule: rule, home: home)
    }

    func isSelectable(_ file: DuplicateFile) -> Bool { !blocked.contains(file.path) }

    /// "On" means every copy but one is selected, the most a group can have.
    func checkState(for group: DuplicateGroup) -> CheckState {
        let n = group.files.filter { selection.contains($0.path) }.count
        return n == 0 ? .off : n >= group.files.count - 1 ? .on : .mixed
    }

    // MARK: Scan (duplicates)

    func startScan(settings: AppSettings) {
        scanTask?.cancel()
        phase = .scanning(nil)
        let scanner = DuplicateScanner(disk: env.disk, reader: env.duplicates.contentReader, home: home)
        let options = DuplicateScanOptions(root: root, exclusions: settings.exclusions)
        let exclusions = settings.exclusions
        self.exclusions = exclusions
        scanTask = Task { [weak self] in
            do {
                for try await event in scanner.scan(options: options) {
                    guard let self else { return }
                    switch event {
                    case let .progress(progress): self.phase = .scanning(progress)
                    case let .finished(result): self.apply(result, exclusions: exclusions)
                    }
                }
            } catch is CancellationError {
                self?.phase = self?.result == nil ? .idle : .results
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        phase = result == nil ? .idle : .results
    }

    private func apply(_ result: DuplicateScanResult, exclusions: [String]) {
        self.result = result
        groups = result.groups
        let policy = env.userFilesPolicy(exclusions: exclusions)
        blocked = Set(groups.flatMap(\.files).filter { !policy.check($0.url, mode: .trash).isAllowed }.map(\.path))
        applyRule()
        phase = .results
    }

    /// Re-selects every group from the current keep rule. Manual changes are replaced.
    func applyRule() {
        selection = DuplicateSelection.autoSelect(groups, rule: rule, home: home) { [blocked] in !blocked.contains($0.path) }
    }

    // MARK: Selection (duplicates)

    /// Returns false when the change would select every copy of a group.
    @discardableResult
    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) -> Bool {
        guard isSelectable(file) else { return false }
        if selection.contains(file.path) {
            selection.remove(file.path)
            return true
        }
        let others = group.files.filter { $0.path != file.path }
        guard others.contains(where: { !selection.contains($0.path) }) else { return false }
        selection.insert(file.path)
        return true
    }

    /// Group checkbox: on selects every copy but the keeper, off clears the group.
    func toggle(group: DuplicateGroup) {
        if checkState(for: group) == .off {
            let keeper = keeperIndex(group)
            for (i, file) in group.files.enumerated() where i != keeper && isSelectable(file) {
                selection.insert(file.path)
            }
        } else {
            group.files.forEach { selection.remove($0.path) }
        }
    }

    func toggleExpanded(_ group: DuplicateGroup) {
        if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
    }

    // MARK: Folders

    /// "Scan folder…": any folder inside home. Both tabs rescan.
    func chooseRoot(settings: AppSettings) {
        guard let url = Self.pickFolder(prompt: "Scan Folder", message: "Choose a folder in your home folder to look for duplicates in.",
                                       start: URL(fileURLWithPath: root)) else { return }
        let path = DiskPath.normalize(url.path)
        guard DiskPath.isInside(path, home) else { return }
        setRoot(path, settings: settings)
    }

    func resetRoot(settings: AppSettings) { setRoot(home, settings: settings) }

    private func setRoot(_ path: String, settings: AppSettings) {
        guard path != root else { return }
        root = path
        result = nil
        groups = []
        selection = []
        photoResult = nil
        photoGroups = []
        photoSelection = []
        photoPhase = .idle
        startScan(settings: settings)
    }

    /// "Keep in folder…" rule.
    func chooseKeepFolder() {
        guard let url = Self.pickFolder(prompt: "Keep Copies Here", message: "Copies inside this folder are kept, the others are selected.",
                                       start: URL(fileURLWithPath: home)) else { return }
        rule = .inFolder(DiskPath.normalize(url.path))
    }

    private static func pickFolder(prompt: String, message: String, start: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = prompt
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    // MARK: Similar photos

    var selectedPhotos: [SimilarPhoto] {
        photoGroups.flatMap(\.photos).filter { photoSelection.contains($0.path) }
    }

    var selectedPhotoBytes: Int64 { selectedPhotos.reduce(0) { $0 + $1.allocatedSize } }

    var photoExtraBytes: Int64 { photoGroups.reduce(0) { $0 + $1.extraBytes } }

    func startPhotoScan(settings: AppSettings) {
        guard let extractor = env.duplicates.imageFeatures else { return }
        photoTask?.cancel()
        photoPhase = .scanning(nil)
        let scanner = SimilarPhotoScanner(
            duplicates: DuplicateScanner(disk: env.disk, reader: env.duplicates.contentReader, home: home),
            extractor: extractor
        )
        let options = DuplicateScanOptions(root: root, minimumSize: 50_000, exclusions: settings.exclusions)
        exclusions = settings.exclusions
        let level = self.level
        photoTask = Task { [weak self] in
            do {
                for try await event in scanner.scan(options: options, level: level) {
                    guard let self else { return }
                    switch event {
                    case let .progress(progress): self.photoPhase = .scanning(progress)
                    case let .finished(result):
                        self.photoResult = result
                        self.setPhotoGroups(result.groups)
                        self.photoPhase = .results
                    }
                }
            } catch is CancellationError {
                self?.photoPhase = self?.photoResult == nil ? .idle : .results
            } catch {
                self?.photoPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelPhotoScan() {
        photoTask?.cancel()
        photoPhase = photoResult == nil ? .idle : .results
    }

    /// Changing the level regroups the analysed photos; no new analysis.
    private func regroupPhotos() {
        guard let inputs = photoResult?.inputs else { return }
        let threshold = level.threshold
        Task { [weak self] in
            let groups = await Task.detached(priority: .userInitiated) {
                SimilarPhotoGrouper.group(inputs, threshold: threshold)
            }.value
            self?.setPhotoGroups(groups)
        }
    }

    private func setPhotoGroups(_ groups: [SimilarPhotoGroup]) {
        let policy = env.userFilesPolicy(exclusions: exclusions)
        photoGroups = groups
        let photos = groups.flatMap(\.photos)
        photoBlocked = Set(photos.filter { !policy.check($0.url, mode: .trash).isAllowed }.map(\.path))
        let paths = Set(photos.map(\.path))
        photoSelection = photoSelection.filter { paths.contains($0) && !photoBlocked.contains($0) }
    }

    @discardableResult
    func togglePhoto(_ photo: SimilarPhoto, in group: SimilarPhotoGroup) -> Bool {
        guard !photoBlocked.contains(photo.path) else { return false }
        if photoSelection.contains(photo.path) {
            photoSelection.remove(photo.path)
            return true
        }
        let othersUnselected = group.photos.contains { $0.path != photo.path && !photoSelection.contains($0.path) }
        guard othersUnselected else { return false }
        photoSelection.insert(photo.path)
        return true
    }

    func selectAllButBest(_ group: SimilarPhotoGroup) {
        for (i, photo) in group.photos.enumerated() {
            if i == group.bestIndex || photoBlocked.contains(photo.path) {
                photoSelection.remove(photo.path)
            } else {
                photoSelection.insert(photo.path)
            }
        }
    }

    func selectAllButBestEverywhere() {
        photoGroups.forEach(selectAllButBest)
    }

    // MARK: Remove

    func removeSelected(app: AppModel) async {
        guard !selection.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let groups = self.groups
        let chosen = selection.subtracting(blocked)
        let reader = env.duplicates.contentReader
        let home = self.home
        // Re-checks every group on disk: the kept copy must still be there, unchanged.
        let plan = await Task.detached(priority: .userInitiated) {
            DuplicateRemovalPlan.make(groups: groups, selection: chosen, reader: reader, home: home)
        }.value
        await remove(plan.items, skipped: plan.skipped.count, app: app, tab: .duplicates)
    }

    func removeSelectedPhotos(app: AppModel) async {
        guard !photoSelection.isEmpty else { return }
        isRemoving = true
        defer { isRemoving = false }
        let plan = SimilarPhotoRemoval.items(groups: photoGroups, selection: photoSelection.subtracting(photoBlocked), home: home)
        await remove(plan.items, skipped: plan.skippedGroups, app: app, tab: .similar)
    }

    private func remove(_ items: [ScanItem], skipped: Int, app: AppModel, tab: Tab) async {
        let settings = app.settings
        guard !items.isEmpty else {
            app.showToast(skipped > 0 ? "Nothing removed: the files changed since the scan. Rescan and try again." : "Nothing to remove")
            return
        }
        let remover = env.userFilesRemover(exclusions: settings.exclusions)
        let report = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: settings.dryRun))
        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        let skippedNote = skipped > 0 ? ", \(skipped) skipped (changed since the scan)" : ""
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size)\(skippedNote). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let removedIDs = Set(report.succeeded)
        let removedPaths = Set(items.filter { removedIDs.contains($0.id) }.map(\.url.path))
        dropRemoved(removedPaths)
        let trashed = report.trashed
        app.showToast(
            "Moved \(count) to Trash, \(size)" + (report.failed.isEmpty ? "" : ", \(report.failed.count) failed") + skippedNote,
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, app: app, tab: tab) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    /// Removed files leave their groups; a group with one file left is no longer a duplicate.
    private func dropRemoved(_ paths: Set<String>) {
        selection.subtract(paths)
        photoSelection.subtract(paths)
        groups = groups.compactMap { group in
            var g = group
            g.files.removeAll { paths.contains($0.path) }
            return g.files.count > 1 ? g : nil
        }
        photoGroups = photoGroups.compactMap { group in
            let best = group.best.path
            var g = group
            g.photos.removeAll { paths.contains($0.path) }
            guard g.photos.count > 1 else { return nil }
            g.bestIndex = g.photos.firstIndex { $0.path == best } ?? SimilarPhotoGrouper.bestIndex(g.photos)
            return g
        }
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel, tab: Tab) {
        let remover = env.userFilesRemover(exclusions: app.settings.exclusions)
        let failed = remover.restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        switch tab {
        case .duplicates: startScan(settings: app.settings)
        case .similar: startPhotoScan(settings: app.settings)
        }
    }
}
