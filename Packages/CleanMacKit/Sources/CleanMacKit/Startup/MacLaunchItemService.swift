import CleanCoreKit
import Foundation

/// WP4. Reads launchd plists and the Background Task Management database, toggles agents with
/// `launchctl`. Toggling never deletes anything: `launchctl disable` writes an override that
/// `launchctl enable` removes, so every switch is reversible (PLAN.md, 2.5).
public struct MacLaunchItemService: LaunchItemService {
    public let fileSystem: FileSystem
    public let signatures: CodeSignatureChecking

    public init(fileSystem: FileSystem = MacFileSystem(), signatures: CodeSignatureChecking = MacCodeSignatureChecker()) {
        self.fileSystem = fileSystem
        self.signatures = signatures
    }

    static let launchctl = "/bin/launchctl"
    static let sfltool = "/usr/bin/sfltool"

    private var uid: Int { Int(getuid()) }
    private var userDomain: String { "gui/\(uid)" }

    // MARK: Background Task Management

    public func readBackgroundTasks(admin: Bool) async -> BTMDumpResult {
        let uid = self.uid
        let home = fileSystem.homeDirectory
        return await Task.detached(priority: .userInitiated) { () -> BTMDumpResult in
            guard FileManager.default.isExecutableFile(atPath: Self.sfltool) else {
                return BTMDumpResult(status: .failed("sfltool is not available on this macOS version"), records: [])
            }
            let result = admin
                ? ToolRunner.runAsAdmin("\(Self.sfltool) dumpbtm", prompt: "CleanAnalog wants to read the list of login and background items.", timeout: 180)
                : ToolRunner.run(Self.sfltool, ["dumpbtm"], timeout: 30)
            if admin, ToolRunner.isUserCancel(result) {
                return BTMDumpResult(status: .cancelled, records: [])
            }
            if result.timedOut {
                return BTMDumpResult(status: .failed("sfltool did not answer in time"), records: [])
            }
            let records = BTMDumpParser.relevant(BTMDumpParser.parse(result.stdout), uid: uid, home: home)
            guard !records.isEmpty else {
                let detail = result.message.isEmpty ? "sfltool returned no records" : String(result.message.prefix(200))
                // Without root most macOS releases refuse the dump; with root an empty parse
                // means the output format changed.
                return BTMDumpResult(status: admin ? .failed("Could not read the output of sfltool: \(detail)") : .needsAdmin(detail), records: [])
            }
            return BTMDumpResult(status: .loaded(recordCount: records.count), records: records)
        }.value
    }

    // MARK: Scan

    public func scan(btm: [BTMRecord]) async -> [StartupItem] {
        let domain = userDomain
        let fileSystem = self.fileSystem
        let signatures = self.signatures
        return await Task.detached(priority: .userInitiated) { () -> [StartupItem] in
            let user = ToolRunner.run(Self.launchctl, ["print-disabled", domain], timeout: 10)
            let system = ToolRunner.run(Self.launchctl, ["print-disabled", "system"], timeout: 10)
            let scanner = StartupScanner(
                fileSystem: fileSystem,
                readFile: { try Data(contentsOf: $0) },
                signatures: CachedSignatures(base: signatures)
            )
            return scanner.scan(
                userOverrides: LaunchctlDisabledParser.parse(user.stdout),
                systemOverrides: LaunchctlDisabledParser.parse(system.stdout),
                btm: btm
            )
        }.value
    }

    // MARK: Toggle

    public func setEnabled(_ enabled: Bool, item: StartupItem) async throws {
        guard item.canToggle, let plist = item.plistURL else {
            throw StartupItemError.notToggleable("This item is managed in System Settings > General > Login Items")
        }
        try Self.validate(item, plist: plist)
        let domain = userDomain
        try await Task.detached(priority: .userInitiated) { () throws -> Void in
            switch item.kind {
            case .userAgent, .globalAgent:
                try Self.toggleAgent(enabled, label: item.label, plist: plist, domain: domain)
            case .daemon:
                try Self.toggleDaemon(enabled, label: item.label, plist: plist)
            case .loginItem, .appService:
                throw StartupItemError.notToggleable("This item is managed in System Settings > General > Login Items")
            }
        }.value
    }

    public func unload(_ item: StartupItem) async throws {
        guard item.kind == .userAgent || item.kind == .globalAgent else {
            throw StartupItemError.notToggleable("Only launch agents can be unloaded here")
        }
        guard Self.isValidLabel(item.label) else { throw StartupItemError.invalidItem("Unexpected label") }
        let target = "\(userDomain)/\(item.label)"
        await Task.detached { _ = ToolRunner.run(Self.launchctl, ["bootout", target], timeout: 15) }.value
    }

    /// Agents live in the user's GUI domain: no admin needed, even for /Library/LaunchAgents
    /// (the override is per user).
    static func toggleAgent(_ enabled: Bool, label: String, plist: URL, domain: String) throws {
        let target = "\(domain)/\(label)"
        if enabled {
            let enable = ToolRunner.run(launchctl, ["enable", target], timeout: 15)
            guard enable.succeeded else { throw StartupItemError.commandFailed("launchctl enable failed: \(enable.message)") }
            // Load it now so RunAtLoad/KeepAlive agents start. Fails harmlessly when already loaded;
            // in any case launchd loads it at the next login.
            _ = ToolRunner.run(launchctl, ["bootstrap", domain, plist.path], timeout: 15)
        } else {
            // Stop it now (fails harmlessly when not loaded), then keep it from loading again.
            _ = ToolRunner.run(launchctl, ["bootout", target], timeout: 15)
            let disable = ToolRunner.run(launchctl, ["disable", target], timeout: 15)
            guard disable.succeeded else { throw StartupItemError.commandFailed("launchctl disable failed: \(disable.message)") }
        }
    }

    /// Daemons live in the system domain and need root: one password prompt per switch.
    static func toggleDaemon(_ enabled: Bool, label: String, plist: URL) throws {
        let target = "system/\(label)"
        let command = enabled
            ? "\(launchctl) enable \(target) && { \(launchctl) bootstrap system '\(plist.path)' 2>/dev/null; true; }"
            : "\(launchctl) bootout \(target) 2>/dev/null; \(launchctl) disable \(target)"
        let verb = enabled ? "turn on" : "turn off"
        let result = ToolRunner.runAsAdmin(command, prompt: "CleanAnalog wants to \(verb) the background service \(label).")
        if ToolRunner.isUserCancel(result) { throw StartupItemError.cancelled }
        guard result.succeeded else { throw StartupItemError.commandFailed(result.message) }
    }

    // MARK: Validation

    /// Labels and paths end up in launchctl arguments and, for daemons, in a root shell command.
    /// Only plain reverse-DNS labels and plists in the expected folder are accepted.
    static func validate(_ item: StartupItem, plist: URL) throws {
        guard isValidLabel(item.label) else {
            throw StartupItemError.invalidItem("The label \"\(item.label)\" has characters CleanAnalog does not pass to launchctl")
        }
        let path = plist.standardizedFileURL.path
        let folder = plist.standardizedFileURL.deletingLastPathComponent().path
        switch item.kind {
        case .daemon:
            guard folder == "/Library/LaunchDaemons", isSafeFileName(plist.lastPathComponent) else {
                throw StartupItemError.invalidItem("Unexpected daemon location: \(path)")
            }
        case .globalAgent:
            guard folder == "/Library/LaunchAgents" else { throw StartupItemError.invalidItem("Unexpected agent location: \(path)") }
        case .userAgent:
            guard folder.hasSuffix("/Library/LaunchAgents") else { throw StartupItemError.invalidItem("Unexpected agent location: \(path)") }
        case .loginItem, .appService:
            throw StartupItemError.notToggleable("Managed in System Settings")
        }
    }

    static func isValidLabel(_ label: String) -> Bool {
        !label.isEmpty && label.count <= 255 && label.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
    }

    static func isSafeFileName(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z0-9][A-Za-z0-9._ -]*\\.plist$", options: .regularExpression) != nil
    }
}

/// Many plists point into the same app bundle; check each bundle once per scan.
private final class CachedSignatures: CodeSignatureChecking, @unchecked Sendable {
    private let base: CodeSignatureChecking
    private let lock = NSLock()
    private var cache: [String: SignatureInfo] = [:]

    init(base: CodeSignatureChecking) { self.base = base }

    func check(_ url: URL) -> SignatureInfo {
        lock.lock()
        if let hit = cache[url.path] { lock.unlock(); return hit }
        lock.unlock()
        let info = base.check(url)
        lock.lock(); cache[url.path] = info; lock.unlock()
        return info
    }
}
