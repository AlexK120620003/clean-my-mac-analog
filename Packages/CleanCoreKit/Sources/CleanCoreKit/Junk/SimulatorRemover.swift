import Foundation

/// Deletes Xcode simulators. Abstracted so the removal logic is tested without Xcode.
public protocol SimulatorControlling: Sendable {
    /// Deletes one simulator by UDID. Returns nil on success, otherwise what went wrong.
    func delete(udid: String) async -> String?
}

/// `xcrun simctl delete <udid>`: the supported way. CoreSimulator removes the folder itself and
/// drops the device from its list. Moving the folder away by hand leaves the device listed in
/// Xcode with no data behind it until the CoreSimulator service restarts.
public struct SimctlSimulatorControl: SimulatorControlling {
    public static let xcrunPath = "/usr/bin/xcrun"
    public let runner: ProcessRunning

    public init(runner: ProcessRunning = FoundationProcessRunner()) {
        self.runner = runner
    }

    public func delete(udid: String) async -> String? {
        do {
            let result = try await runner.run(SimctlSimulatorControl.xcrunPath, ["simctl", "delete", udid])
            if result.status == 0 { return nil }
            let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "simctl exited with status \(result.status)" : text
        } catch {
            return "simctl could not be started: \(error)"
        }
    }
}

/// Removes the simulator's folder and nothing else. For demo mode and tests, where there is
/// no CoreSimulator to keep in step.
public struct FolderSimulatorControl: SimulatorControlling {
    public let operations: FileOperations
    public let devicesFolder: String

    public init(operations: FileOperations, home: String) {
        self.operations = operations
        self.devicesFolder = SimulatorRemover.devicesFolder(home: home)
    }

    public func delete(udid: String) async -> String? {
        do {
            try operations.removeItem(at: URL(fileURLWithPath: devicesFolder + "/" + udid, isDirectory: true))
            return nil
        } catch {
            return String(describing: error)
        }
    }
}

/// Removal path for the items of the `xcode-simulator-devices` rule. They never go through
/// `SafeRemover`: a simulator is deleted by Xcode's tool, permanently, with no Trash and no Undo.
/// Same guard rails otherwise: policy check, existence check, dry run, operation log.
public struct SimulatorRemover: Sendable {
    public let control: SimulatorControlling
    public let fileSystem: FileSystem
    public let policy: SafetyPolicy
    public let log: OperationLogging?
    public let clock: @Sendable () -> Date

    public init(
        control: SimulatorControlling,
        fileSystem: FileSystem,
        policy: SafetyPolicy,
        log: OperationLogging?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.control = control
        self.fileSystem = fileSystem
        self.policy = policy
        self.log = log
        self.clock = clock
    }

    public static func devicesFolder(home: String) -> String {
        home + "/Library/Developer/CoreSimulator/Devices"
    }

    /// The UDID when `url` is a folder named like one, directly inside the Devices folder.
    /// Anything else is not a simulator and is never handed to simctl.
    public static func udid(of url: URL, home: String) -> String? {
        var path = url.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let prefix = devicesFolder(home: home) + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let name = String(path.dropFirst(prefix.count))
        guard !name.contains("/"), UUID(uuidString: name) != nil else { return nil }
        return name
    }

    public func remove(_ items: [ScanItem], dryRun: Bool) async -> RemoveReport {
        let home = fileSystem.homeDirectory.path
        var succeeded: [ScanItem.ID] = []
        var succeededPaths: [String] = []
        var failed: [RemoveFailure] = []
        var estimated: Int64 = 0

        for item in items {
            let problem: String?
            if let udid = SimulatorRemover.udid(of: item.url, home: home) {
                if case let .blocked(reason) = policy.check(item.url, mode: .delete) {
                    problem = reason
                } else if !fileSystem.exists(item.url) {
                    problem = "No longer exists"
                } else if dryRun {
                    problem = nil
                } else {
                    problem = await control.delete(udid: udid)
                }
            } else {
                problem = "Not a simulator folder"
            }
            if let problem {
                failed.append(RemoveFailure(itemID: item.id, path: item.url.path, message: problem))
                continue
            }
            succeeded.append(item.id)
            succeededPaths.append(item.url.path)
            estimated += item.sizeBytes
        }

        let report = RemoveReport(
            freedBytesEstimated: estimated,
            freedBytesMeasured: nil,
            succeeded: succeeded,
            failed: failed,
            skippedNeedsAdmin: [],
            dryRun: dryRun,
            mode: .delete
        )
        if let log, !items.isEmpty {
            let record = OperationRecord(
                date: clock(),
                module: .junk,
                mode: .delete,
                dryRun: dryRun,
                succeededCount: succeeded.count,
                failedCount: failed.count,
                skippedCount: 0,
                bytesEstimated: estimated,
                bytesMeasured: nil,
                paths: succeededPaths,
                failures: failed
            )
            try? log.append(record)
        }
        return report
    }
}
