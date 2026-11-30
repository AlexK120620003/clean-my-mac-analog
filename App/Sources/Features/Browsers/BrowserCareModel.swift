import AppKit
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// One installed browser on the Browsers screen.
struct BrowserCareEntry: Identifiable, Equatable {
    let definition: BrowserDefinition
    let appPath: String
    var extensions: [BrowserExtension]
    /// The profile folder exists but macOS refuses to list it (Full Disk Access).
    var dataUnreadable: Bool
    /// Cache size as the Privacy screen counts it; nil when unreadable.
    var cacheBytes: Int64?

    var id: String { definition.id }
}

/// Tabs of the selected browser, as far as macOS lets us see them.
enum TabsState: Equatable {
    case idle
    case loading
    case loaded([BrowserTab])
    case access(AutomationAccess)
    case failed(String)
}

/// Browsers screen: open tabs (Apple Events), processes and memory, extensions, cache size.
/// Every action that changes something (closing tabs, quitting a process) respects dry run.
@MainActor
@Observable
final class BrowserCareModel {
    enum Section: Hashable { case tabs, processes, extensions }

    private(set) var env: AppEnvironment
    private(set) var browsers: [BrowserCareEntry] = []
    private(set) var usage: [String: BrowserUsage] = [:]
    private(set) var tabs: [String: TabsState] = [:]
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var busy = false
    var selectedID: String? {
        didSet { if selectedID != oldValue { selection = []; Task { await loadTabs(ask: false) } } }
    }
    var section: Section = .tabs
    /// Tab ids picked for closing.
    var selection: Set<BrowserTab.ID> = []
    /// Process waiting for the quit confirmation.
    var pendingQuit: BrowserProcess?

    private var usageTask: Task<Void, Never>?
    private var viewers = 0

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        self.env = env
        browsers = []
        usage = [:]
        tabs = [:]
        selection = []
        hasLoaded = false
        selectedID = nil
    }

    var selected: BrowserCareEntry? { browsers.first { $0.id == selectedID } ?? browsers.first }

    func usage(of entry: BrowserCareEntry) -> BrowserUsage { usage[entry.id] ?? BrowserUsage(processes: []) }

    func tabsState(of entry: BrowserCareEntry) -> TabsState { tabs[entry.id] ?? .idle }

    func loadedTabs(of entry: BrowserCareEntry) -> [BrowserTab] {
        if case .loaded(let list) = tabsState(of: entry) { return list }
        return []
    }

    // MARK: Loading

    func appear() {
        viewers += 1
        if !hasLoaded { Task { await reload() } }
        guard usageTask == nil else { return }
        usageTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshUsage()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func disappear() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        usageTask?.cancel()
        usageTask = nil
    }

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let env = self.env
        let found = await Task.detached(priority: .userInitiated) { () -> [BrowserCareEntry] in
            let locator = env.browserLocator()
            let reader = BrowserExtensionReader(locator: locator)
            let safariExtensions = env.browsers.safariExtensions()
            return BrowserDefinition.all.compactMap { definition in
                guard let path = env.browsers.appPath(bundleID: definition.bundleID) else { return nil }
                let report = locator.report(for: definition)
                let extensions = definition.engine == .safari ? safariExtensions : reader.extensions(for: definition)
                return BrowserCareEntry(definition: definition, appPath: path, extensions: extensions,
                                        dataUnreadable: report?.isAccessible == false,
                                        cacheBytes: report.flatMap { $0.isAccessible ? $0.bytes(.cache) : nil })
            }
        }.value
        browsers = found
        if selectedID == nil || !found.contains(where: { $0.id == selectedID }) {
            // Start with a running browser if there is one.
            selectedID = found.first { !env.browsers.runningPIDs(bundleID: $0.definition.bundleID).isEmpty }?.id ?? found.first?.id
        }
        hasLoaded = true
        await refreshUsage()
        await loadTabs(ask: false)
    }

    func refreshUsage() async {
        let env = self.env
        let entries = browsers
        guard !entries.isEmpty else { return }
        let result = await Task.detached(priority: .utility) { () -> [String: BrowserUsage] in
            let all = env.processes.processes()
            var result: [String: BrowserUsage] = [:]
            for entry in entries {
                let pids = Set(env.browsers.runningPIDs(bundleID: entry.definition.bundleID))
                guard !pids.isEmpty else { result[entry.id] = BrowserUsage(processes: []); continue }
                // Only Safari's helpers live outside its bundle; skip the lookup for the others.
                let responsible: (Int32) -> Int32? = entry.definition.engine == .safari ? { env.browsers.responsiblePID($0) } : { _ in nil }
                result[entry.id] = BrowserProcessMatcher.usage(appPath: entry.appPath, mainPIDs: pids, processes: all, responsiblePID: responsible)
            }
            return result
        }.value
        let wasRunning = selected.map { usage[$0.id]?.isRunning ?? false }
        usage = result
        // The browser was started or quit since the last look: read its tabs again.
        if let entry = selected, let wasRunning, wasRunning != (result[entry.id]?.isRunning ?? false) {
            await loadTabs(ask: false)
        }
    }

    // MARK: Tabs

    /// Reads the selected browser's tabs. `ask` shows the macOS Automation prompt if needed;
    /// without it, an undecided permission just shows the "Allow" card.
    func loadTabs(ask: Bool) async {
        guard let entry = selected else { return }
        let definition = entry.definition
        guard TabScripting.of(definition) != nil else {
            tabs[entry.id] = .access(.unsupported)
            return
        }
        if case .loaded = tabsState(of: entry) {} else { tabs[entry.id] = .loading }
        let automation = env.browsers
        let state = await Task.detached(priority: .userInitiated) { () -> TabsState in
            let access = automation.access(bundleID: definition.bundleID, ask: ask)
            guard access == .allowed else { return .access(access) }
            do {
                return .loaded(try automation.tabs(definition))
            } catch let error as BrowserTabError {
                switch error {
                case .notAllowed: return .access(.denied)
                case .notRunning: return .access(.notRunning)
                case .unsupported: return .access(.unsupported)
                case .failed(let message): return .failed(message)
                }
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
        tabs[entry.id] = state
        if case .loaded(let list) = state {
            selection.formIntersection(Set(list.map(\.id)))
        } else {
            selection = []
        }
    }

    func toggle(_ tab: BrowserTab) {
        if selection.contains(tab.id) { selection.remove(tab.id) } else { selection.insert(tab.id) }
    }

    func selectDuplicates() {
        guard let entry = selected else { return }
        selection = Set(TabAnalysis.duplicates(loadedTabs(of: entry)).map(\.id))
    }

    func selectSite(_ host: String) {
        guard let entry = selected else { return }
        selection = Set(loadedTabs(of: entry).filter { $0.host == host }.map(\.id))
    }

    func closeSelected(app: AppModel) async {
        guard let entry = selected else { return }
        let chosen = loadedTabs(of: entry).filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let name = entry.definition.name
        let count = chosen.count == 1 ? "1 tab" : "\(chosen.count) tabs"
        if app.settings.dryRun {
            app.showToast("Dry run: would close \(count) in \(name). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        busy = true
        let automation = env.browsers
        let definition = entry.definition
        let outcome = await Task.detached { () -> Result<Int, BrowserTabError> in
            do { return .success(try automation.close(chosen, in: definition)) } catch let error as BrowserTabError {
                return .failure(error)
            } catch {
                return .failure(.failed(error.localizedDescription))
            }
        }.value
        busy = false
        switch outcome {
        case .success(let closed):
            let reopenable = chosen.filter { !$0.isInternal }.map(\.url)
            selection = []
            app.showToast(closed == chosen.count ? "Closed \(count) in \(name)" : "Closed \(closed) of \(chosen.count) tabs in \(name)",
                          undo: reopenable.isEmpty ? nil : { [weak self] in self?.reopen(reopenable, in: entry, app: app) })
        case .failure(let error):
            app.showToast("Could not close tabs: \(error.description)")
        }
        await loadTabs(ask: false)
    }

    private func reopen(_ urls: [String], in entry: BrowserCareEntry, app: AppModel) {
        env.browsers.reopen(urls, in: entry.definition)
        app.showToast(urls.count == 1 ? "Opened the page again" : "Opened \(urls.count) pages again")
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            await loadTabs(ask: false)
        }
    }

    func openAutomationSettings() {
        SystemSettings.open(.automation)
    }

    // MARK: Processes

    func requestQuit(_ process: BrowserProcess) {
        pendingQuit = process
    }

    func quit(_ process: BrowserProcess, app: AppModel) async {
        pendingQuit = nil
        guard let entry = selected else { return }
        let name = process.kind == .main ? entry.definition.name : process.entry.name
        if app.settings.dryRun {
            app.showToast("Dry run: would quit \(name). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        if process.kind == .main {
            busy = true
            let gone = await env.apps.processes.quit(bundleID: entry.definition.bundleID, timeout: .seconds(10))
            busy = false
            app.showToast(gone ? "Quit \(name)" : "\(name) did not quit. It may be asking to save something.")
        } else {
            do {
                try env.processes.terminate(process.entry, force: false)
                app.showToast("Quit \(name)")
            } catch let error as TerminationError {
                app.showToast(error.description)
            } catch {
                app.showToast("Could not quit \(name).")
            }
        }
        try? await Task.sleep(for: .seconds(1))
        await refreshUsage()
    }

    // MARK: Extensions

    func openExtensionsPage(app: AppModel) async {
        guard let entry = selected else { return }
        let automation = env.browsers
        let definition = entry.definition
        let error = await Task.detached { () -> BrowserTabError? in
            do { try automation.openExtensionsPage(definition); return nil } catch let error as BrowserTabError {
                return error
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
        if let error { app.showToast("Could not open the extensions page: \(error.description)") }
    }
}
