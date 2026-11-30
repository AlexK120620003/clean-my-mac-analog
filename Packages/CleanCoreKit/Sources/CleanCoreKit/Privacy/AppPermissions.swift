import Foundation

// App Permissions screen: the same TCC decisions as the Privacy screen, grouped by app, with
// filters and a batch reset. Reading and single resets live in TCC.swift.

extension TCCServiceInfo {
    /// Permissions that let an app see or hear you, read every file, or control the Mac.
    public var isSensitive: Bool { Self.sensitiveIDs.contains(id) }

    static let sensitiveIDs: Set<String> = Set([
        "Camera", "Microphone", "ScreenCapture", "SystemPolicyAllFiles", "Accessibility",
        "ListenEvent", "PostEvent", "SystemPolicyAppBundles",
    ].map { TCCServiceInfo.prefix + $0 })
}

extension TCCServiceInfo {
    /// Kept in /Library/Application Support/com.apple.TCC/TCC.db (one list for the whole Mac);
    /// everything else lives in the user's own database.
    public var isSystemWide: Bool { Self.systemWideIDs.contains(id) }

    static let systemWideIDs: Set<String> = Set([
        "ScreenCapture", "SystemPolicyAllFiles", "Accessibility", "ListenEvent", "PostEvent",
        "SystemPolicyAppBundles", "DeveloperTool",
    ].map { TCCServiceInfo.prefix + $0 })
}

extension TCCSnapshot {
    /// Known permissions in a database this read could not open, one per System Settings pane,
    /// so the screen can still link to them. Panes that already show decisions are left out.
    public var hiddenPanes: [TCCServiceInfo] {
        let shown = Set(entries.map(\.service.settingsAnchor))
        var anchors = Set<String>()
        return TCCServiceInfo.known
            .filter { service in
                let error = service.isSystemWide ? systemError : userError
                guard error != nil, !service.settingsAnchor.isEmpty, !shown.contains(service.settingsAnchor) else { return false }
                return anchors.insert(service.settingsAnchor).inserted
            }
            .map { service in
                // Desktop, Documents, Downloads, volumes and cloud files share one pane.
                service.settingsAnchor == "Privacy_FilesAndFolders"
                    ? TCCServiceInfo(id: service.id, title: "Files and Folders", symbol: "folder", settingsAnchor: service.settingsAnchor, order: service.order)
                    : service
            }
    }
}

extension TCCAuthorization {
    /// Allowed or limited: the app can use it right now.
    public var grantsAccess: Bool { self == .allowed || self == .limited }
}

/// Every decision macOS keeps for one app or command line tool.
public struct TCCAppPermissions: Sendable, Identifiable, Hashable {
    /// Bundle identifier or executable path.
    public let client: String
    public let clientIsPath: Bool
    /// Catalog order (Camera first), Automation targets after each other.
    public let entries: [TCCEntry]

    public var id: String { client }

    public init(client: String, clientIsPath: Bool, entries: [TCCEntry]) {
        self.client = client
        self.clientIsPath = clientIsPath
        self.entries = entries.sorted {
            ($0.service.order, $0.service.title, $0.indirectObject ?? "") < ($1.service.order, $1.service.title, $1.indirectObject ?? "")
        }
    }

    /// Decisions that currently grant access.
    public var granted: [TCCEntry] { entries.filter(\.authorization.grantsAccess) }

    /// Sensitive services this app can use, each once, in catalog order.
    public var grantedSensitive: [TCCServiceInfo] {
        var seen = Set<String>()
        return granted.map(\.service).filter { $0.isSensitive && seen.insert($0.id).inserted }
    }

    public var lastModified: Date? { entries.compactMap(\.lastModified).max() }
}

extension TCCSnapshot {
    /// One row per client, sorted by identifier; the screen re-sorts by display name.
    public var apps: [TCCAppPermissions] {
        Dictionary(grouping: entries, by: \.client)
            .map { TCCAppPermissions(client: $0.key, clientIsPath: $0.value.contains(where: \.clientIsPath), entries: $0.value) }
            .sorted { $0.client.localizedCaseInsensitiveCompare($1.client) == .orderedAscending }
    }
}

/// Search and filter for the app list. Names and the installed check come from the caller
/// (NSWorkspace on a Mac, a fixed table in demo mode).
public struct AppPermissionsQuery: Sendable, Equatable {
    public enum Filter: String, CaseIterable, Sendable {
        case all = "All"
        case granted = "Allowed"
        case sensitive = "Camera, mic, screen…"
        case notInstalled = "Not installed"
    }

    public var search: String
    public var filter: Filter

    public init(search: String = "", filter: Filter = .all) {
        self.search = search
        self.filter = filter
    }

    public func apply(_ apps: [TCCAppPermissions], name: (TCCAppPermissions) -> String,
                      isInstalled: (TCCAppPermissions) -> Bool) -> [TCCAppPermissions] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return apps
            .filter { app in
                switch filter {
                case .all: true
                case .granted: !app.granted.isEmpty
                case .sensitive: !app.grantedSensitive.isEmpty
                case .notInstalled: !isInstalled(app)
                }
            }
            .filter { app in
                needle.isEmpty
                    || name(app).localizedCaseInsensitiveContains(needle)
                    || app.client.localizedCaseInsensitiveContains(needle)
                    || app.entries.contains { $0.service.title.localizedCaseInsensitiveContains(needle) }
            }
            // Installed apps first, by name; removed apps (often bare identifiers) after them.
            .map { (app: $0, gone: !isInstalled($0), name: name($0)) }
            .sorted { $0.gone != $1.gone ? !$0.gone : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { $0.app }
    }
}

/// Result of resetting several decisions at once.
public struct TCCBatchResetOutcome: Sendable {
    /// Human-readable commands that ran (or would run in a dry run).
    public let commands: [String]
    public let dryRun: Bool
    /// Entries whose reset succeeded.
    public let reset: [TCCEntry]
    /// Entries that failed, with the reason.
    public let failed: [(entry: TCCEntry, message: String)]
}

extension TCCPermissions {
    /// One `tccutil reset` per (scope, service, app): Automation decisions for several targets
    /// reset together, so they collapse into one command.
    public static func resetPlan(_ entries: [TCCEntry]) -> [TCCEntry] {
        var seen = Set<String>()
        return entries.filter(\.canReset).filter { seen.insert("\($0.scope.rawValue)|\($0.service.resetName)|\($0.client)").inserted }
    }

    /// Resets several decisions so the apps ask again. System-wide ones go first in a single
    /// password prompt; if that prompt is cancelled nothing else runs. User decisions run one
    /// by one and a failure does not stop the rest.
    public func reset(_ entries: [TCCEntry], dryRun: Bool) async throws -> TCCBatchResetOutcome {
        let plan = Self.resetPlan(entries)
        let commands = plan.map { "tccutil reset \($0.service.resetName) \($0.client)" }
        let logLine = { (entry: TCCEntry) in "tcc: \(entry.service.resetName) \(entry.client)" }
        if dryRun {
            PrivacyLog.append(to: log, date: clock(), dryRun: true, succeeded: plan.map(logLine), failed: [])
            return TCCBatchResetOutcome(commands: commands, dryRun: true, reset: [], failed: [])
        }
        var done: [TCCEntry] = []
        var failed: [(entry: TCCEntry, message: String)] = []

        let system = plan.filter { $0.scope == .system }
        if !system.isEmpty {
            do {
                let batch = try system.map { try PrivilegedCommand.resetPermission(service: $0.service.resetName, bundleID: $0.client) }
                let what = system.count == 1 ? "the \(system[0].service.title) permission of \(system[0].client)" : "\(system.count) app permissions"
                _ = try await privileged.run(batch, prompt: "CleanAnalog wants to reset \(what).")
                done += system
            } catch PrivilegedRunnerError.cancelled {
                throw TCCResetError.cancelled
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                failed += system.map { ($0, message) }
            }
        }

        for entry in plan where entry.scope == .user {
            do {
                let result = try await processRunner.run(Self.tccutilPath, ["reset", entry.service.resetName, entry.client])
                if result.status == 0 {
                    done.append(entry)
                } else {
                    failed.append((entry, result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            } catch {
                failed.append((entry, (error as? LocalizedError)?.errorDescription ?? String(describing: error)))
            }
        }

        PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: done.map(logLine),
                          failed: failed.map { (logLine($0.entry), $0.message) })
        return TCCBatchResetOutcome(commands: commands, dryRun: false, reset: done, failed: failed)
    }
}
