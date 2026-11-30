import AppKit
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// A reset waiting for the user's confirmation.
struct PermissionResetRequest: Equatable, Identifiable {
    let id = UUID()
    /// "zoom.us" or "Camera": what the dialog is about.
    let subject: String
    let entries: [TCCEntry]

    var needsAdmin: Bool { entries.contains { $0.scope == .system } }
}

/// State of the App Permissions screen: TCC decisions by app or by permission. Reading needs
/// Full Disk Access; changing a decision happens in System Settings, and reset (tccutil) makes
/// the app ask again. Everything that runs respects dry run.
@MainActor
@Observable
final class AppPermissionsModel {
    enum Mode: Hashable {
        case apps
        case services
    }

    private(set) var env: AppEnvironment
    private(set) var snapshot: TCCSnapshot?
    private(set) var isLoading = false
    private(set) var lastScan: Date?
    private(set) var isResetting = false
    var mode: Mode = .apps
    var query = AppPermissionsQuery()
    var selectedClient: String?
    var selectedService: String?
    var pending: PermissionResetRequest?

    private var names: [String: String] = [:]
    private var appURLs: [String: URL] = [:]

    init(env: AppEnvironment) {
        self.env = env
        // Screenshot helper, like `-startScreen`: `--args -startScreen permissions -permissionsMode services`.
        if UserDefaults.standard.string(forKey: "permissionsMode") == "services" { mode = .services }
    }

    func reset(env: AppEnvironment) {
        self.env = env
        snapshot = nil
        lastScan = nil
        selectedClient = nil
        selectedService = nil
        pending = nil
        names = [:]
        appURLs = [:]
    }

    // MARK: Loading

    var hasLoaded: Bool { snapshot != nil }

    func loadIfNeeded() async {
        guard snapshot == nil, !isLoading else { return }
        await reload()
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        let env = self.env
        let snapshot = await Task.detached(priority: .userInitiated) { env.tccPermissions().snapshot() }.value
        self.snapshot = snapshot
        resolveNames(snapshot)
        lastScan = Date()
        if let client = selectedClient, !snapshot.entries.contains(where: { $0.client == client }) { selectedClient = nil }
        if selectedClient == nil { selectedClient = visibleApps.first?.client }
        if selectedService == nil { selectedService = snapshot.groups.first?.service.id }
    }

    // MARK: Lists

    var allApps: [TCCAppPermissions] { snapshot?.apps ?? [] }

    var visibleApps: [TCCAppPermissions] {
        query.apply(allApps, name: { self.name(for: $0) }, isInstalled: { self.isInstalled($0) })
    }

    var visibleServices: [TCCGroup] {
        let needle = query.search.trimmingCharacters(in: .whitespaces)
        return (snapshot?.groups ?? []).filter { group in
            needle.isEmpty || group.service.title.localizedCaseInsensitiveContains(needle)
                || group.entries.contains { displayName($0).localizedCaseInsensitiveContains(needle) }
        }
    }

    /// Panes macOS kept from us, so the screen can still open them.
    var visibleHiddenPanes: [TCCServiceInfo] {
        let needle = query.search.trimmingCharacters(in: .whitespaces)
        return (snapshot?.hiddenPanes ?? []).filter { needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle) }
    }

    var selectedApp: TCCAppPermissions? {
        guard let selectedClient else { return nil }
        return allApps.first { $0.client == selectedClient }
    }

    var selectedGroup: TCCGroup? {
        guard let selectedService else { return nil }
        return snapshot?.groups.first { $0.service.id == selectedService }
    }

    var grantedCount: Int { allApps.filter { !$0.granted.isEmpty }.count }

    var notInstalledCount: Int { allApps.filter { !isInstalled($0) }.count }

    // MARK: Names, icons, installed check

    func name(for app: TCCAppPermissions) -> String { clientName(app.client, isPath: app.clientIsPath) }

    func clientName(_ client: String, isPath: Bool) -> String {
        isPath ? AppNames.name(forPath: client) : (names[client] ?? client)
    }

    /// "Terminal → System Events" for Automation, the app name otherwise.
    func displayName(_ entry: TCCEntry) -> String {
        let client = clientName(entry.client, isPath: entry.clientIsPath)
        guard let target = entry.indirectObject else { return client }
        return "\(client) → \(names[target] ?? target)"
    }

    func targetName(_ entry: TCCEntry) -> String? {
        entry.indirectObject.map { names[$0] ?? $0 }
    }

    /// Path clients count as installed while the file exists; bundle identifiers while Launch
    /// Services can find an app for them.
    func isInstalled(_ app: TCCAppPermissions) -> Bool {
        isInstalled(client: app.client, isPath: app.clientIsPath)
    }

    func isInstalled(client: String, isPath: Bool) -> Bool {
        if isPath { return env.isDemo || FileManager.default.fileExists(atPath: client) }
        return names[client] != nil
    }

    /// The app's bundle (or the tool's executable) for icons and Reveal in Finder.
    func location(of app: TCCAppPermissions) -> URL? {
        guard !env.isDemo else { return nil }
        if app.clientIsPath { return FileManager.default.fileExists(atPath: app.client) ? URL(fileURLWithPath: app.client) : nil }
        return appURLs[app.client]
    }

    /// tccutil only knows installed apps ("No such bundle identifier" otherwise).
    func canReset(_ entry: TCCEntry) -> Bool {
        entry.canReset && isInstalled(client: entry.client, isPath: entry.clientIsPath)
    }

    private func resolveNames(_ snapshot: TCCSnapshot) {
        var ids = Set<String>()
        for entry in snapshot.entries {
            if !entry.clientIsPath { ids.insert(entry.client) }
            if let target = entry.indirectObject { ids.insert(target) }
        }
        for id in ids where names[id] == nil {
            if env.isDemo {
                if let name = PrivacyModel.demoNames[id] { names[id] = name }
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                appURLs[id] = url
                names[id] = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            }
        }
    }

    // MARK: Actions

    func requestReset(_ entries: [TCCEntry], subject: String) {
        let resettable = entries.filter { canReset($0) }
        guard !resettable.isEmpty else { return }
        pending = PermissionResetRequest(subject: subject, entries: resettable)
    }

    func confirmReset(app: AppModel) async {
        guard let request = pending else { return }
        pending = nil
        isResetting = true
        defer { isResetting = false }
        do {
            let outcome = try await env.tccPermissions().reset(request.entries, dryRun: app.settings.dryRun)
            if outcome.dryRun {
                app.showToast("Dry run: would run \(outcome.commands.joined(separator: "; ")). Nothing changed.",
                              secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
                return
            }
            if let failure = outcome.failed.first {
                let done = outcome.reset.isEmpty ? "" : "Reset \(outcome.reset.count), "
                app.showToast("\(done)could not reset \(failure.entry.service.title) for \(displayName(failure.entry)): \(failure.message)")
            } else {
                app.showToast(outcome.reset.count == 1
                    ? "Reset \(outcome.reset[0].service.title) for \(displayName(outcome.reset[0])). It asks again next time."
                    : "Reset \(outcome.reset.count) permissions for \(request.subject). Apps ask again next time.")
            }
        } catch TCCResetError.cancelled {
            return
        } catch {
            app.showToast("Could not reset: \(error.localizedDescription)")
        }
        await reload()
    }

    func openSettings(_ service: TCCServiceInfo) {
        if let url = URL(string: service.settingsURL) { NSWorkspace.shared.open(url) }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") { NSWorkspace.shared.open(url) }
    }

    func reveal(_ app: TCCAppPermissions) {
        guard let url = location(of: app) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
