import AppKit
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// WP8 services: SQLite reading and editing, TCC.db, and the process runner for
/// `networksetup` / `tccutil` / `killall`. Registered in `AppEnvironment.privacy`.
struct PrivacyServices: Sendable {
    let reader: PrivacyDataReader
    let sqlite: SQLiteCleaning
    let tcc: TCCDatabaseReading
    let processRunner: ProcessRunning

    static func live() -> PrivacyServices {
        let mac = MacPrivacyData()
        return PrivacyServices(reader: mac, sqlite: mac, tcc: mac, processRunner: FoundationProcessRunner())
    }

    /// Adds browser profiles and recent items to the fake home; nothing real is read or run.
    static func demo(_ fake: InMemoryFileSystem) -> PrivacyServices {
        PrivacyDemo.install(into: fake)
        return PrivacyServices(reader: PrivacyDemo.Reader(), sqlite: PrivacyDemo.SQLiteCleaner(),
                               tcc: PrivacyDemo.TCCReader(), processRunner: PrivacyDemo.ProcessRunner())
    }
}

extension AppEnvironment {
    func browserLocator() -> BrowserLocator {
        BrowserLocator(fileSystem: fileSystem, reader: privacy.reader)
    }

    func browserCleaner() -> BrowserCleaner {
        BrowserCleaner(fileSystem: fileSystem, operations: operations, sqlite: privacy.sqlite, log: log)
    }

    func tccPermissions() -> TCCPermissions {
        TCCPermissions(reader: privacy.tcc, processRunner: privacy.processRunner, privileged: privileged, log: log, home: fileSystem.homeDirectory)
    }

    func wifiNetworks() -> WiFiNetworks {
        WiFiNetworks(processRunner: privacy.processRunner, privileged: privileged, log: log)
    }
}

/// What the confirmation dialog is about.
enum PrivacyConfirmation: Equatable {
    case browser(String)
    case wifi
}

/// State of the Privacy screen (brief 5.14). Everything destructive respects dry run.
@MainActor
@Observable
final class PrivacyModel {
    private(set) var env: AppEnvironment
    private(set) var browsers: [BrowserReport] = []
    private(set) var recent = RecentItemsSummary(lists: [])
    private(set) var tcc: TCCSnapshot?
    private(set) var wifi: WiFiListing?
    private(set) var runningBrowsers: Set<String> = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var lastScan: Date?
    private(set) var busy: Set<String> = []
    /// "<browser id>/<kind>".
    var selection: Set<String> = []
    var wifiSelection: Set<String> = []
    var confirmation: PrivacyConfirmation?
    private var appNames: [String: String] = [:]

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        self.env = env
        browsers = []
        recent = RecentItemsSummary(lists: [])
        tcc = nil
        wifi = nil
        selection = []
        wifiSelection = []
        hasLoaded = false
        lastScan = nil
        confirmation = nil
    }

    // MARK: Loading

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await reload()
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        let env = self.env
        // File system walks and SQLite reads stay off the main actor.
        let (browsers, recent, tcc) = await Task.detached(priority: .userInitiated) {
            (env.browserLocator().scan(),
             RecentItemsLocator(fileSystem: env.fileSystem, reader: env.privacy.reader).scan(),
             env.tccPermissions().snapshot())
        }.value
        let firstLoad = !hasLoaded
        self.browsers = browsers
        self.recent = recent
        self.tcc = tcc
        resolveNames()
        let valid = Set(browsers.flatMap { b in b.kinds.map { key(b.id, $0) } })
        if firstLoad {
            // Safe kinds (caches) start selected, like everywhere else in the app.
            selection = Set(browsers.flatMap { b in b.kinds.filter { $0.risk.selectedByDefault }.map { key(b.id, $0) } })
        } else {
            selection.formIntersection(valid)
        }
        hasLoaded = true
        lastScan = Date()
        await refreshRunning()
        wifi = await env.wifiNetworks().listing()
        wifiSelection.formIntersection(Set(wifi?.networks.map(\.ssid) ?? []))
    }

    func refreshRunning() async {
        var running = Set<String>()
        for browser in browsers {
            if await env.apps.processes.isRunning(bundleID: browser.definition.bundleID) { running.insert(browser.id) }
        }
        if running != runningBrowsers { runningBrowsers = running }
    }

    // MARK: Browsers

    func key(_ browserID: String, _ kind: BrowserDataKind) -> String { "\(browserID)/\(kind.rawValue)" }

    func isSelected(_ browser: BrowserReport, _ kind: BrowserDataKind) -> Bool {
        selection.contains(key(browser.id, kind))
    }

    func toggle(_ browser: BrowserReport, _ kind: BrowserDataKind) {
        let k = key(browser.id, kind)
        if selection.contains(k) { selection.remove(k) } else { selection.insert(k) }
    }

    func selectedKinds(_ browser: BrowserReport) -> [BrowserDataKind] {
        browser.kinds.filter { isSelected(browser, $0) }
    }

    func browser(_ id: String) -> BrowserReport? {
        browsers.first { $0.id == id }
    }

    func quit(_ browser: BrowserReport, app: AppModel) async {
        busy.insert(browser.id)
        defer { busy.remove(browser.id) }
        let gone = await env.apps.processes.quit(bundleID: browser.definition.bundleID, timeout: .seconds(10))
        await refreshRunning()
        if !gone { app.showToast("\(browser.definition.name) did not quit. Close it yourself and try again.") }
    }

    func clear(_ browserID: String, app: AppModel) async {
        guard let browser = browser(browserID) else { return }
        await refreshRunning()
        guard !runningBrowsers.contains(browserID) else {
            app.showToast("Quit \(browser.definition.name) first. Its files are in use while it runs.")
            return
        }
        let kinds = selectedKinds(browser)
        let items = kinds.flatMap { browser.items($0) }
        let plan = BrowserCleanupPlan(items: items, browserNames: [browser.id: browser.definition.name])
        guard !plan.isEmpty else { return }
        busy.insert(browserID)
        let settings = app.settings
        let cleaner = env.browserCleaner()
        let report = await cleaner.clean(plan, dryRun: settings.dryRun, exclusions: settings.exclusions)
        busy.remove(browserID)
        let what = kinds.map { $0.title.lowercased() }.joined(separator: ", ")
        if report.dryRun {
            app.showToast("Dry run: \(browser.definition.name) \(what) would be cleared. Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        if let failure = report.firstFailureMessage {
            app.showToast("\(browser.definition.name): \(report.failureCount) of \(plan.fileItems.count + plan.sqlJobs.count) could not be cleared. \(failure)")
        } else {
            let trashed = report.files.trashed
            let remover = cleaner.remover(for: plan, exclusions: settings.exclusions)
            var undo: (() -> Void)?
            if report.files.canUndo {
                undo = { [weak self] in
                    let failed = remover.restore(trashed)
                    app.showToast(failed.isEmpty ? "Restored from the Trash" : "Could not put \(failed.count) items back")
                    Task { await self?.reload() }
                }
            }
            app.showToast("Cleared \(what) in \(browser.definition.name)", undo: undo)
        }
        for kind in kinds { selection.remove(key(browserID, kind)) }
        await reload()
    }

    // MARK: Recent items

    func clearRecent(app: AppModel) async {
        let summary = recent
        guard !summary.isEmpty else { return }
        busy.insert("recent")
        defer { busy.remove("recent") }
        let settings = app.settings
        let remover = SafeRemover(fileSystem: env.fileSystem, operations: env.operations,
                                  policy: summary.policy(home: env.fileSystem.homeDirectory.path, exclusions: settings.exclusions), log: env.log)
        let report = await remover.remove(RemoveRequest(items: summary.scanItems, modeOverride: .trash, dryRun: settings.dryRun))
        if report.dryRun {
            app.showToast("Dry run: \(summary.lists.count) recent items lists would go to the Trash. Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        // Restart the list daemon so it does not write its in-memory copy back.
        if !report.succeeded.isEmpty, !env.isDemo {
            _ = try? await env.privacy.processRunner.run(RecentItemsLocator.restartDaemon.executable, RecentItemsLocator.restartDaemon.arguments)
        }
        if let failure = report.failed.first {
            app.showToast("Could not clear \(report.failed.count) lists: \(failure.message)")
        } else {
            let trashed = report.trashed
            var undo: (() -> Void)?
            if report.canUndo {
                undo = { [weak self] in
                    let failed = remover.restore(trashed)
                    app.showToast(failed.isEmpty ? "Recent items lists restored. They show up after you log out and back in." : "Could not put them back")
                    Task { await self?.reload() }
                }
            }
            app.showToast("Cleared recent items", undo: undo)
        }
        await reload()
    }

    // MARK: Wi-Fi

    func toggleWiFi(_ ssid: String) {
        if wifiSelection.contains(ssid) { wifiSelection.remove(ssid) } else { wifiSelection.insert(ssid) }
    }

    func removeSelectedWiFi(app: AppModel) async {
        guard let device = wifi?.device else { return }
        let ssids = (wifi?.networks.map(\.ssid) ?? []).filter { wifiSelection.contains($0) }
        guard !ssids.isEmpty else { return }
        busy.insert("wifi")
        defer { busy.remove("wifi") }
        do {
            let outcome = try await env.wifiNetworks().remove(ssids, device: device, dryRun: app.settings.dryRun)
            if outcome.dryRun {
                app.showToast("Dry run: would run \(outcome.commands.joined(separator: "; ")). Nothing changed.",
                              secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
                return
            }
            app.showToast(ssids.count == 1 ? "Forgot \(ssids[0])" : "Forgot \(ssids.count) Wi-Fi networks")
            wifiSelection = []
        } catch WiFiError.cancelled {
            return
        } catch {
            app.showToast("Could not forget the networks: \(error.localizedDescription)")
        }
        wifi = await env.wifiNetworks().listing()
    }

    // MARK: Permissions

    func reset(_ entry: TCCEntry, app: AppModel) async {
        busy.insert(entry.id)
        defer { busy.remove(entry.id) }
        let name = displayName(entry)
        do {
            let outcome = try await env.tccPermissions().reset(entry, dryRun: app.settings.dryRun)
            if outcome.dryRun {
                app.showToast("Dry run: would run \(outcome.commands.joined(separator: "; ")). Nothing changed.",
                              secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
                return
            }
            app.showToast("Reset \(entry.service.title) for \(name). It asks again next time it needs it.")
        } catch TCCResetError.cancelled {
            return
        } catch {
            app.showToast("Could not reset \(entry.service.title) for \(name): \(error.localizedDescription)")
        }
        let env = self.env
        tcc = await Task.detached { env.tccPermissions().snapshot() }.value
        resolveNames()
    }

    func displayName(_ entry: TCCEntry) -> String {
        let client = entry.clientIsPath ? AppNames.name(forPath: entry.client) : (appNames[entry.client] ?? entry.client)
        guard let target = entry.indirectObject else { return client }
        return "\(client) → \(appNames[target] ?? target)"
    }

    func appName(_ bundleID: String) -> String {
        appNames[bundleID] ?? bundleID
    }

    private func resolveNames() {
        var ids = Set<String>()
        for entry in tcc?.entries ?? [] {
            if !entry.clientIsPath { ids.insert(entry.client) }
            if let target = entry.indirectObject { ids.insert(target) }
        }
        for list in recent.lists { if let id = list.bundleID { ids.insert(id) } }
        for id in ids where appNames[id] == nil {
            if let name = env.isDemo ? Self.demoNames[id] : AppNames.name(forBundleID: id) { appNames[id] = name }
        }
    }

    static let demoNames: [String: String] = [
        "us.zoom.xos": "zoom.us", "ru.keepcoder.Telegram": "Telegram", "com.google.Chrome": "Google Chrome",
        "com.docker.docker": "Docker", "com.apple.Terminal": "Terminal", "com.apple.systemevents": "System Events",
        "com.figma.Desktop": "Figma", "pl.maketheweb.cleanshotx": "CleanShot X", "com.microsoft.VSCode": "Visual Studio Code",
        "com.raycast.macos": "Raycast", "com.knollsoft.Rectangle": "Rectangle", "com.microsoft.Word": "Microsoft Word",
        "com.apple.Preview": "Preview",
    ]

    // MARK: Summary

    var selectedBrowserBytes: Int64 {
        browsers.reduce(0) { total, b in total + selectedKinds(b).reduce(0) { $0 + b.bytes($1) } }
    }

    func openSettings(_ service: TCCServiceInfo) {
        if let url = URL(string: service.settingsURL) { NSWorkspace.shared.open(url) }
    }
}
