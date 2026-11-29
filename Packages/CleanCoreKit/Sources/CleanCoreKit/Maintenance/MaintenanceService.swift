import Foundation

/// Result of one maintenance run, shown in the output panel.
public struct MaintenanceRun: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case succeeded
        /// Dry run was on: commands shown, nothing executed.
        case dryRun
        /// The user closed the password prompt.
        case cancelled
        /// Could not start, for example "Quit Mail first".
        case blocked(String)
        case failed(String)
    }

    public let taskID: MaintenanceTaskID
    public let date: Date
    /// Commands in display form, printed as "$ ..." lines.
    public let commands: [String]
    public let output: String
    public let outcome: Outcome

    public init(taskID: MaintenanceTaskID, date: Date, commands: [String], output: String, outcome: Outcome) {
        self.taskID = taskID
        self.date = date
        self.commands = commands
        self.output = output
        self.outcome = outcome
    }

    public var didRun: Bool { outcome == .succeeded }
}

/// Maintenance screen backend (WP6). Owns the task catalog, snapshot listing and execution.
public protocol MaintenanceService: Sendable {
    var tasks: [MaintenanceTask] { get }
    /// Local Time Machine snapshots on the startup volume. Needs no admin rights.
    func localSnapshots() async throws -> [LocalSnapshot]
    /// What a task will run, for the card and the dry-run log.
    func commandPreview(for id: MaintenanceTaskID) -> [String]
    func run(_ id: MaintenanceTaskID, dryRun: Bool) async -> MaintenanceRun
    func deleteSnapshot(_ snapshot: LocalSnapshot, dryRun: Bool) async -> MaintenanceRun
    /// Last successful run of each task.
    func lastRuns() -> [MaintenanceTaskID: Date]
}

// MARK: - Last-run store

public protocol MaintenanceRunStore: Sendable {
    func load() -> [MaintenanceTaskID: Date]
    func record(_ id: MaintenanceTaskID, at date: Date)
}

/// `~/Library/Application Support/CleanAnalog/maintenance.json`: `{"dns": "2026-11-29T14:00:00Z"}`.
public final class JSONMaintenanceRunStore: MaintenanceRunStore, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/CleanAnalog/maintenance.json")
    }

    public func load() -> [MaintenanceTaskID: Date] {
        lock.lock(); defer { lock.unlock() }
        return readUnlocked()
    }

    public func record(_ id: MaintenanceTaskID, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        var all = readUnlocked()
        all[id] = date
        let raw = Dictionary(uniqueKeysWithValues: all.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(raw) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private func readUnlocked() -> [MaintenanceTaskID: Date] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let raw = try? decoder.decode([String: Date].self, from: data) else { return [:] }
        var result: [MaintenanceTaskID: Date] = [:]
        for (key, value) in raw {
            if let id = MaintenanceTaskID(rawValue: key) { result[id] = value }
        }
        return result
    }
}

public final class InMemoryMaintenanceRunStore: MaintenanceRunStore, @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [MaintenanceTaskID: Date]

    public init(runs: [MaintenanceTaskID: Date] = [:]) {
        self.runs = runs
    }

    public func load() -> [MaintenanceTaskID: Date] {
        lock.lock(); defer { lock.unlock() }
        return runs
    }

    public func record(_ id: MaintenanceTaskID, at date: Date) {
        lock.lock(); runs[id] = date; lock.unlock()
    }
}

// MARK: - Default implementation

/// Pure composition of the runner, a process launcher (for the read-only snapshot listing),
/// `SafeRemover` (for the Mail index) and the last-run store. Platform specifics come in as
/// closures, so the whole thing is tested on Linux.
public struct DefaultMaintenanceService: MaintenanceService {
    public static let tmutilPath = "/usr/bin/tmutil"
    /// Envelope Index files of every Mail data version (V10 on macOS 14/15, newer later).
    public static let mailIndexPattern = "~/Library/Mail/V*/MailData/Envelope Index*"
    /// Asked of macOS by "Free up purgeable space": more than any disk has, so tmutil thins
    /// as much as it can.
    public static let purgeableRequestBytes: Int64 = 999_000_000_000_000

    public let runner: PrivilegedRunner
    public let processRunner: ProcessRunning
    public let fileSystem: FileSystem
    public let operations: FileOperations
    public let log: OperationLogging?
    public let store: MaintenanceRunStore
    /// The current user's uid, for "Reset home folder permissions".
    public let userID: UInt32
    public let isAppRunning: @Sendable (String) async -> Bool
    public let clock: @Sendable () -> Date

    public init(
        runner: PrivilegedRunner,
        processRunner: ProcessRunning,
        fileSystem: FileSystem,
        operations: FileOperations,
        log: OperationLogging?,
        store: MaintenanceRunStore,
        userID: UInt32,
        isAppRunning: @escaping @Sendable (String) async -> Bool,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runner = runner
        self.processRunner = processRunner
        self.fileSystem = fileSystem
        self.operations = operations
        self.log = log
        self.store = store
        self.userID = userID
        self.isAppRunning = isAppRunning
        self.clock = clock
    }

    public var tasks: [MaintenanceTask] { MaintenanceTask.catalog }

    public func lastRuns() -> [MaintenanceTaskID: Date] { store.load() }

    public func localSnapshots() async throws -> [LocalSnapshot] {
        let result = try await processRunner.run(Self.tmutilPath, ["listlocalsnapshots", "/"])
        guard result.status == 0 else {
            throw PrivilegedRunnerError.failed(status: Int(result.status), output: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return LocalSnapshot.parse(result.output)
    }

    /// Privileged commands for a task. Empty for tasks that do not need root.
    public func commands(for id: MaintenanceTaskID) throws -> [PrivilegedCommand] {
        switch id {
        case .thinSnapshots: return [.deleteAllLocalSnapshots]
        case .flushDNS: return [.flushDirectoryCache, .restartMDNSResponder]
        case .reindexSpotlight: return [.reindexSpotlight]
        case .freePurgeable:
            let thin = try PrivilegedCommand.thinLocalSnapshots(bytes: Self.purgeableRequestBytes, urgency: 4)
            return [thin]
        case .freeRAM: return [.purgeMemory]
        case .speedUpMail: return []
        case .resetPermissions:
            let reset = try PrivilegedCommand.resetUserPermissions(uid: userID)
            return [reset]
        case .periodic: return [.periodicAll]
        }
    }

    public func commandPreview(for id: MaintenanceTaskID) -> [String] {
        if id == .speedUpMail { return ["move \(Self.mailIndexPattern) to Trash"] }
        return ((try? commands(for: id)) ?? []).map(\.description)
    }

    public func run(_ id: MaintenanceTaskID, dryRun: Bool) async -> MaintenanceRun {
        let task = MaintenanceTask.task(id)
        if let bundleID = task.requiresClosedApp, await isAppRunning(bundleID) {
            return finish(id, commands: commandPreview(for: id), output: "", outcome: .blocked("Quit \(Self.appName(bundleID)) first."))
        }
        if id == .speedUpMail { return await rebuildMailIndex(dryRun: dryRun) }

        let commands: [PrivilegedCommand]
        do {
            commands = try self.commands(for: id)
        } catch {
            return finish(id, commands: [], output: "", outcome: .failed(error.localizedDescription))
        }
        // Dry run means nothing runs at all, including tasks that delete nothing (DNS, Spotlight, RAM).
        return await execute(id, commands: commands, prompt: Self.prompt(for: id), dryRun: dryRun)
    }

    public func deleteSnapshot(_ snapshot: LocalSnapshot, dryRun: Bool) async -> MaintenanceRun {
        do {
            let command = try PrivilegedCommand.deleteLocalSnapshot(date: snapshot.dateString)
            return await execute(.thinSnapshots, commands: [command],
                                 prompt: "CleanAnalog wants to delete the Time Machine snapshot from \(snapshot.dateString).",
                                 dryRun: dryRun, recordLastRun: false)
        } catch {
            return finish(.thinSnapshots, commands: [], output: "", outcome: .failed(error.localizedDescription))
        }
    }

    // MARK: Internals

    private func execute(_ id: MaintenanceTaskID, commands: [PrivilegedCommand], prompt: String,
                         dryRun: Bool, recordLastRun: Bool = true) async -> MaintenanceRun {
        let lines = commands.map(\.description)
        if dryRun {
            return finish(id, commands: lines, output: "Dry run is on (Settings > Cleanup). Nothing was executed.", outcome: .dryRun)
        }
        do {
            let output = try await runner.run(commands, prompt: prompt)
            let run = finish(id, commands: lines, output: output.text, outcome: .succeeded, recordLastRun: recordLastRun)
            if MaintenanceTask.task(id).removesData { appendLog(commands: lines, failure: nil) }
            return run
        } catch PrivilegedRunnerError.cancelled {
            return finish(id, commands: lines, output: "", outcome: .cancelled)
        } catch PrivilegedRunnerError.failed(let status, let output) {
            if MaintenanceTask.task(id).removesData { appendLog(commands: lines, failure: output) }
            return finish(id, commands: lines, output: output, outcome: .failed("Exit code \(status)"))
        } catch {
            return finish(id, commands: lines, output: "", outcome: .failed(error.localizedDescription))
        }
    }

    /// Envelope Index goes to the Trash through SafeRemover (reversible, logged, dry-run aware).
    private func rebuildMailIndex(dryRun: Bool) async -> MaintenanceRun {
        let home = fileSystem.homeDirectory.path
        let pattern = home + String(Self.mailIndexPattern.dropFirst())
        let expansion = Glob.expand(pattern, in: fileSystem)
        let lines = commandPreview(for: .speedUpMail)
        if expansion.matches.isEmpty {
            let outcome: MaintenanceRun.Outcome = expansion.inaccessible.isEmpty
                ? .blocked("No Mail index found. Mail may not be set up on this Mac.")
                : .blocked("Mail data is protected. Give CleanAnalog Full Disk Access first.")
            return finish(.speedUpMail, commands: lines, output: "", outcome: outcome)
        }
        let items = expansion.matches.map { url in
            ScanItem(url: url, sizeBytes: (try? fileSystem.allocatedSizeRecursive(at: url)) ?? 0, isDirectory: false,
                     moduleID: .maintenance, categoryID: "mail-envelope-index", risk: .review,
                     reason: "Mail rebuilds its envelope index on the next launch.", mode: .trash)
        }
        let mailRoots = Set(expansion.matches.map { $0.deletingLastPathComponent().path })
        let policy = SafetyPolicy(home: home, allowedRoots: Array(mailRoots), allowsUserContent: true)
        let remover = SafeRemover(fileSystem: fileSystem, operations: operations, policy: policy, log: log, clock: clock)
        let report = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: dryRun))
        let moved = items.filter { report.succeeded.contains($0.id) }.map(\.url.path)
        var output = moved.map { (dryRun ? "Would move to Trash: " : "Moved to Trash: ") + $0 }
        output += report.failed.map { "Failed: \($0.path): \($0.message)" }
        if dryRun {
            output.append("Dry run is on (Settings > Cleanup). Nothing was moved.")
            return finish(.speedUpMail, commands: lines, output: output.joined(separator: "\n"), outcome: .dryRun)
        }
        if report.failed.isEmpty {
            output.append("Open Mail to rebuild the index.")
            return finish(.speedUpMail, commands: lines, output: output.joined(separator: "\n"), outcome: .succeeded)
        }
        return finish(.speedUpMail, commands: lines, output: output.joined(separator: "\n"),
                      outcome: .failed("\(report.failed.count) item(s) could not be moved"))
    }

    private func finish(_ id: MaintenanceTaskID, commands: [String], output: String,
                        outcome: MaintenanceRun.Outcome, recordLastRun: Bool = true) -> MaintenanceRun {
        let now = clock()
        if outcome == .succeeded, recordLastRun { store.record(id, at: now) }
        return MaintenanceRun(taskID: id, date: now, commands: commands, output: output, outcome: outcome)
    }

    /// Data-removing tasks also go to History, like any cleanup.
    private func appendLog(commands: [String], failure: String?) {
        let record = OperationRecord(
            date: clock(), module: .maintenance, mode: .delete, dryRun: false,
            succeededCount: failure == nil ? 1 : 0, failedCount: failure == nil ? 0 : 1, skippedCount: 0,
            bytesEstimated: 0, bytesMeasured: nil, paths: commands,
            failures: failure.map { [RemoveFailure(itemID: "maintenance", path: commands.joined(separator: " && "), message: $0)] } ?? []
        )
        try? log?.append(record)
    }

    static func prompt(for id: MaintenanceTaskID) -> String {
        switch id {
        case .thinSnapshots: "CleanAnalog wants to delete local Time Machine snapshots."
        case .flushDNS: "CleanAnalog wants to flush the DNS cache."
        case .reindexSpotlight: "CleanAnalog wants to rebuild the Spotlight index."
        case .freePurgeable: "CleanAnalog wants to free up purgeable space."
        case .freeRAM: "CleanAnalog wants to purge the memory cache."
        case .speedUpMail: "CleanAnalog wants to rebuild the Mail index."
        case .resetPermissions: "CleanAnalog wants to reset permissions in your home folder."
        case .periodic: "CleanAnalog wants to run the periodic maintenance scripts."
        }
    }

    static func appName(_ bundleID: String) -> String {
        bundleID == MaintenanceTask.mailBundleID ? "Mail" : bundleID
    }
}

// MARK: - Demo

/// Fake `tmutil` for demo mode and tests: answers the listing with six snapshots.
public struct SimulatedProcessRunner: ProcessRunning {
    public let snapshotListing: String

    public init(snapshotListing: String = SimulatedProcessRunner.demoListing) {
        self.snapshotListing = snapshotListing
    }

    public static let demoListing = """
    Snapshots for disk /:
    com.apple.TimeMachine.2026-11-24-091512.local
    com.apple.TimeMachine.2026-11-25-101204.local
    com.apple.TimeMachine.2026-11-26-111833.local
    com.apple.TimeMachine.2026-11-27-120045.local
    com.apple.TimeMachine.2026-11-28-130410.local
    com.apple.TimeMachine.2026-11-29-090102.local
    """

    public func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        if executable == DefaultMaintenanceService.tmutilPath, arguments.first == "listlocalsnapshots" {
            return ProcessResult(status: 0, output: snapshotListing)
        }
        return ProcessResult(status: 0, output: "")
    }
}
