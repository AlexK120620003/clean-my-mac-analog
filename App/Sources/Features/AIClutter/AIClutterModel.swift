import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// AI Clutter: downloaded models, caches, logs and chats of AI tools (`AIClutterCatalog`).
/// Removal goes to the Trash only through `SafeRemover` with the catalog's own policy,
/// dry run aware, with Undo. Models and chats are never pre-selected.
@MainActor
@Observable
final class AIClutterModel {
    enum Phase: Equatable { case idle, scanning, results }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var result: AIClutterScanResult?
    /// Entries the removal policy would refuse (exclusions in Settings).
    private(set) var blocked: Set<AIClutterEntry.ID> = []
    /// Tools whose app was running at the last scan or removal attempt.
    private(set) var runningToolIDs: Set<String> = []
    var activeToolID: String?
    var selection: Set<AIClutterEntry.ID> = []
    var isConfirming = false
    var isRemoving = false

    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        result = nil
        blocked = []
        runningToolIDs = []
        selection = []
        activeToolID = nil
        isConfirming = false
    }

    // MARK: Derived

    var tools: [AITool] { result?.tools ?? [] }
    var totalBytes: Int64 { result?.totalBytes ?? 0 }

    var activeTool: AITool? { tools.first { $0.id == activeToolID } ?? tools.first }

    func entries(for tool: AITool) -> [AIClutterEntry] { result?.entries(for: tool) ?? [] }
    func bytes(for tool: AITool) -> Int64 { result?.bytes(for: tool) ?? 0 }

    var selectedEntries: [AIClutterEntry] { (result?.entries ?? []).filter { selection.contains($0.id) && !blocked.contains($0.id) } }
    var selectedBytes: Int64 { selectedEntries.reduce(0) { $0 + $1.sizeBytes } }

    func isSelectable(_ entry: AIClutterEntry) -> Bool { !blocked.contains(entry.id) }
    func isRunning(_ tool: AITool) -> Bool { runningToolIDs.contains(tool.id) }

    func checkState(for tool: AITool) -> CheckState {
        let selectable = entries(for: tool).filter(isSelectable)
        let n = selectable.filter { selection.contains($0.id) }.count
        return n == 0 ? .off : n == selectable.count ? .on : .mixed
    }

    func toggle(tool: AITool) {
        let selectable = entries(for: tool).filter(isSelectable)
        if checkState(for: tool) == .on { selectable.forEach { selection.remove($0.id) } } else { selectable.forEach { selection.insert($0.id) } }
    }

    func toggle(_ entry: AIClutterEntry) {
        guard isSelectable(entry) else { return }
        if selection.contains(entry.id) { selection.remove(entry.id) } else { selection.insert(entry.id) }
    }

    /// Caches, logs and old versions everywhere; models and chats stay as they are.
    func selectSafeOnly() {
        selection = Set((result?.entries ?? []).filter { $0.risk == .safe && isSelectable($0) }.map(\.id))
    }

    // MARK: Scan

    func startScan(settings: AppSettings) {
        scanTask?.cancel()
        phase = .scanning
        let env = env
        let exclusions = settings.exclusions
        let running: Set<String> = env.isDemo ? [] : RunningApps.bundleIdentifiers()
        let readData: @Sendable (URL) -> Data? = env.isDemo ? FakeHome.aiClutterReadData(home: env.fileSystem.homeDirectory.path) : MacSmallFileReader.read
        let scanner = AIClutterScanner(fileSystem: env.fileSystem, readData: readData, runningBundleIDs: running)
        scanTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { scanner.scan() }.value
            guard !Task.isCancelled, let self else { return }
            self.apply(result, exclusions: exclusions, running: running)
        }
    }

    private func apply(_ result: AIClutterScanResult, exclusions: [String], running: Set<String>) {
        self.result = result
        let policy = AIClutterCatalog.policy(home: env.fileSystem.homeDirectory.path, exclusions: exclusions)
        blocked = Set(result.entries.filter { entry in entry.items.contains { !policy.check($0.url, mode: .trash).isAllowed } }.map(\.id))
        runningToolIDs = Self.runningTools(running)
        // Safe rows of tools that are not running start selected; models and chats never do.
        selection = Set(result.entries.filter { entry in
            !blocked.contains(entry.id) && entry.items.allSatisfy(\.selectedByDefault)
        }.map(\.id))
        if activeToolID == nil || !result.tools.contains(where: { $0.id == activeToolID }) {
            activeToolID = result.tools.first?.id
        }
        phase = .results
    }

    static func runningTools(_ bundleIDs: Set<String>) -> Set<String> {
        Set(AIClutterCatalog.tools.filter { !Set($0.bundleIDs).isDisjoint(with: bundleIDs) }.map(\.id))
    }

    // MARK: Remove

    private func remover(exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: env.fileSystem, operations: env.operations,
                    policy: AIClutterCatalog.policy(home: env.fileSystem.homeDirectory.path, exclusions: exclusions), log: env.log)
    }

    func removeSelected(app: AppModel) async {
        var chosen = selectedEntries
        guard !chosen.isEmpty else { return }
        let settings = app.settings
        // An app rewrites its caches and models while it runs: skip those rows and say why.
        var skippedTools: [AITool] = []
        if !settings.dryRun, !env.isDemo {
            runningToolIDs = Self.runningTools(RunningApps.bundleIdentifiers())
            skippedTools = AIClutterCatalog.tools.filter { tool in runningToolIDs.contains(tool.id) && chosen.contains { $0.tool.id == tool.id } }
            chosen.removeAll { runningToolIDs.contains($0.tool.id) }
        }
        let quitNote = skippedTools.isEmpty ? "" : "Quit \(Self.names(skippedTools)) first to remove \(skippedTools.count == 1 ? "its" : "their") files."
        guard !chosen.isEmpty else {
            app.showToast(quitNote)
            return
        }
        isRemoving = true
        defer { isRemoving = false }
        let report = await remover(exclusions: settings.exclusions)
            .remove(RemoveRequest(items: chosen.flatMap(\.items), modeOverride: .trash, dryRun: settings.dryRun))

        let count = CountFormat.items(chosen.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let succeeded = Set(report.succeeded)
        let removedEntries = chosen.filter { $0.items.allSatisfy { succeeded.contains($0.id) } }
        selection.subtract(removedEntries.map(\.id))
        if let current = result {
            let gone = Set(removedEntries.map(\.id))
            result = AIClutterScanResult(entries: current.entries.filter { !gone.contains($0.id) },
                                         inaccessible: current.inaccessible, finishedAt: current.finishedAt)
        }
        let trashed = report.trashed
        var text = "Moved \(CountFormat.items(removedEntries.count)) to Trash, \(size)"
        if !report.failed.isEmpty { text += ", \(report.failed.count) files failed" }
        if !quitNote.isEmpty { text += ". " + quitNote }
        app.showToast(
            text,
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        let failed = remover(exclusions: app.settings.exclusions).restore(trashed)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        startScan(settings: app.settings)
    }

    static func names(_ tools: [AITool]) -> String {
        let names = tools.map(\.name)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
