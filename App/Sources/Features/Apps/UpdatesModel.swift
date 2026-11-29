import AppKit
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// WP9 services: update sources and the orphan search helpers.
struct UpdatesServices: Sendable {
    let sparkle: SparkleInfoReading
    let fetcher: FeedFetching
    let homebrew: HomebrewUpdateService
    let mas: MasService?
    let system: SystemUpdateStatusReading
    let locator: BundleLocating?
    /// Reads launch agent plists for the orphan search.
    let readData: @Sendable (URL) -> Data?
    let osVersion: String
    let country: String?

    static func live() -> UpdatesServices {
        UpdatesServices(sparkle: MacSparkleInfoReader(), fetcher: URLSessionFeedFetcher(), homebrew: MacHomebrewUpdates(),
                        mas: MacMasService(), system: MacSystemUpdateStatusReader(), locator: MacBundleLocator(),
                        readData: MacSmallFileReader.read, osVersion: MacSystemUpdateStatusReader.currentVersion(),
                        country: UpdateLinks.storeCountry)
    }

    /// Adds the demo leftovers to the fake home folder and returns stand-ins that never touch the network.
    static func demo(_ fake: InMemoryFileSystem) -> UpdatesServices {
        OrphanDemo.install(into: fake)
        return UpdatesServices(sparkle: DemoSparkleReader(), fetcher: DemoFeedFetcher(), homebrew: DemoHomebrewUpdates(), mas: nil,
                               system: DemoSystemUpdateStatus(), locator: DemoBundleLocator(),
                               readData: OrphanDemo.readData(home: fake.homeDirectory.path), osVersion: "27.2", country: "ie")
    }
}

extension AppEnvironment {
    func updateChecker() -> UpdateChecker {
        UpdateChecker(sparkle: updates.sparkle, fetcher: updates.fetcher, homebrew: updates.homebrew, mas: updates.mas,
                      osVersion: updates.osVersion, country: updates.country)
    }

    func orphanFinder() -> OrphanFinder {
        OrphanFinder(fileSystem: fileSystem, locator: updates.locator, readData: updates.readData)
    }

    /// SafeRemover limited to the user's Library folders the orphan search looks in.
    func orphanRemover(exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: fileSystem, operations: operations, policy: orphanFinder().removalPolicy(exclusions: exclusions), log: log)
    }
}

/// Updates (brief 5.9): newer versions from Sparkle, Homebrew and the App Store.
@MainActor
@Observable
final class UpdatesModel {
    enum Phase: Equatable {
        case idle
        case listing
        case checking(done: Int, total: Int)
        case results

        var isChecking: Bool {
            switch self {
            case .listing, .checking: true
            default: false
            }
        }
    }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var updatesByID: [String: AppUpdate] = [:]
    private(set) var problems: [UpdateSourceProblem] = []
    private(set) var checkedCounts: [UpdateSource: Int] = [:]
    private(set) var appCount = 0
    private(set) var checkedAt: Date?
    private(set) var system: SystemUpdateStatus?
    /// App IDs with a `brew upgrade` running.
    private(set) var upgrading: Set<String> = []
    /// Homebrew upgrade waiting for confirmation.
    var pending: AppUpdate?
    private var task: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        task?.cancel()
        self.env = env
        phase = .idle
        updatesByID = [:]
        problems = []
        checkedCounts = [:]
        checkedAt = nil
        system = nil
        pending = nil
    }

    var updates: [AppUpdate] {
        updatesByID.values.sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
    }

    var sidebarBadge: String? {
        updatesByID.isEmpty ? nil : "\(updatesByID.count)"
    }

    func check() {
        task?.cancel()
        phase = .listing
        problems = []
        let env = self.env
        system = env.updates.system.status()
        task = Task { [weak self] in
            let apps = await env.appScanner().installedApps()
            guard let self, !Task.isCancelled else { return }
            self.appCount = apps.count
            var fresh: [String: AppUpdate] = [:]
            // A re-check keeps the previous list (and the sidebar badge) until it finishes;
            // only the first check fills the list as results come in.
            let live = self.checkedAt == nil
            for await event in env.updateChecker().check(apps: apps) {
                switch event {
                case let .progress(done, total):
                    self.phase = .checking(done: done, total: total)
                case let .found(update):
                    fresh[update.id] = update
                    if live { self.updatesByID[update.id] = update }
                case let .problem(problem):
                    self.problems.append(problem)
                case let .finished(summary):
                    self.updatesByID = fresh
                    self.checkedCounts = summary.checkedCounts
                    self.checkedAt = summary.finishedAt
                }
            }
            self.phase = .results
        }
    }

    func cancel() {
        task?.cancel()
        phase = checkedAt == nil && updatesByID.isEmpty ? .idle : .results
    }

    // MARK: Actions

    func perform(_ update: AppUpdate, app: AppModel) {
        switch update.source {
        case .sparkle:
            UpdateLinks.openApp(at: update.app.url)
            app.showToast("Opened \(update.app.name). Use its Check for Updates command to install \(update.availableVersion).")
        case .appStore:
            UpdateLinks.open(UpdateLinks.appStore(id: update.appStoreID))
        case .homebrew:
            pending = update
        }
    }

    func upgrade(_ update: AppUpdate, app: AppModel) async {
        pending = nil
        guard let token = update.caskToken else { return }
        let command = HomebrewUpdateCommand.upgrade(cask: token)
        if app.settings.dryRun {
            log(update, dryRun: true, failure: nil)
            app.showToast("Dry run: would run \(command). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        upgrading.insert(update.id)
        defer { upgrading.remove(update.id) }
        // Homebrew replaces the bundle, so the app is asked to quit first, like the Uninstaller does.
        let processes = env.apps.processes
        if await processes.isRunning(bundleID: update.app.bundleID) {
            guard await processes.quit(bundleID: update.app.bundleID, timeout: .seconds(10)) else {
                app.showToast("\(update.app.name) did not quit, so it was not updated. Save your work there and try again.")
                return
            }
        }
        let result = await env.updates.homebrew.upgrade(cask: token)
        if result.succeeded {
            log(update, dryRun: false, failure: nil)
            updatesByID[update.id] = nil
            app.showToast("Updated \(update.app.name) to \(update.availableVersion) with Homebrew.",
                          secondaryTitle: "Open \(update.app.name)", secondary: { UpdateLinks.openApp(at: update.app.url) })
        } else {
            let reason = UninstallerModel.lastLine(result.output)
            log(update, dryRun: false, failure: reason)
            app.showToast("Homebrew could not update \(update.app.name): \(reason)",
                          secondaryTitle: "Copy command", secondary: {
                              NSPasteboard.general.clearContents()
                              NSPasteboard.general.setString(command, forType: .string)
                          })
        }
    }

    /// Homebrew replaces files itself, so upgrades are logged here for History.
    private func log(_ update: AppUpdate, dryRun: Bool, failure: String?) {
        let path = update.app.url.path
        let record = OperationRecord(
            date: Date(), module: .updates, mode: .delete, dryRun: dryRun,
            succeededCount: failure == nil ? 1 : 0, failedCount: failure == nil ? 0 : 1, skippedCount: 0,
            bytesEstimated: 0, bytesMeasured: nil, paths: [path],
            failures: failure.map { [RemoveFailure(itemID: update.id, path: path, message: "brew upgrade: \($0)")] } ?? []
        )
        try? env.log.append(record)
    }
}
