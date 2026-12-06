import AppKit
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// Security screen: protection status read from macOS, and the persistence audit built from
/// Startup Items, system extensions, configuration profiles, browser extensions and cron.
/// Read-only: the only action is looking a program's hash up online.
@MainActor
@Observable
final class SecurityModel {
    private(set) var env: AppEnvironment
    private(set) var checks: [ProtectionCheck] = []
    /// System extensions, profiles, browser extensions and cron jobs. Startup items are added
    /// from the Startup Items model each time, so unlocking login items there shows up here too.
    private(set) var other: [PersistenceEntry] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var checkedAt: Date?
    /// Entries whose file is being hashed for the online lookup.
    private(set) var hashing: Set<PersistenceEntry.ID> = []
    var onlyConcerns = false

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        self.env = env
        checks = []
        other = []
        hasLoaded = false
        checkedAt = nil
        hashing = []
    }

    func entries(startup: StartupModel) -> [PersistenceEntry] {
        let home = env.fileSystem.homeDirectory.path
        return PersistenceAudit.sorted(startup.items.map { PersistenceAudit.entry(for: $0, home: home) } + other)
    }

    func concerns(in entries: [PersistenceEntry]) -> Int {
        entries.filter(\.needsAttention).count + checks.filter { $0.state == .off }.count
    }

    func loadIfNeeded(startup: StartupModel) async {
        guard !hasLoaded, !isLoading else { return }
        await reload(startup: startup, rescanStartup: false)
    }

    func reload(startup: StartupModel, rescanStartup: Bool = true) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let env = self.env
        async let system = Task.detached(priority: .userInitiated) { () -> ([ProtectionCheck], [PersistenceEntry]) in
            var other = env.security.otherPersistence()
            // Browser extensions, as the Browsers screen lists them.
            let locator = env.browserLocator()
            let reader = BrowserExtensionReader(locator: locator)
            for definition in BrowserDefinition.all where env.browsers.appPath(bundleID: definition.bundleID) != nil {
                let extensions = definition.engine == .safari ? env.browsers.safariExtensions() : reader.extensions(for: definition)
                other += PersistenceAudit.entries(for: extensions, browserName: definition.name)
            }
            return (env.security.protection(), other)
        }.value
        if rescanStartup, startup.hasLoaded { await startup.reload() } else { await startup.loadIfNeeded() }
        let (checks, other) = await system
        self.checks = checks
        self.other = other
        checkedAt = Date()
        hasLoaded = true
    }

    /// Opens the VirusTotal page for the program's SHA-256. The file itself never leaves the Mac.
    func checkOnline(_ entry: PersistenceEntry, app: AppModel) async {
        guard let file = entry.fileURL, !hashing.contains(entry.id) else { return }
        guard !env.isDemo else {
            app.showToast("Demo data: nothing was looked up.")
            return
        }
        hashing.insert(entry.id)
        let service = env.security
        let hash = await Task.detached(priority: .userInitiated) { service.sha256(of: file) }.value
        hashing.remove(entry.id)
        guard let hash, let url = URL(string: "https://www.virustotal.com/gui/file/\(hash)") else {
            app.showToast("Could not read \(file.lastPathComponent) to compute its hash.")
            return
        }
        NSWorkspace.shared.open(url)
        app.showToast("Opened VirusTotal for \(entry.name). Only the file's SHA-256 was sent.")
    }
}
