import Foundation

/// One row of the Monitor process list.
public struct ProcessEntry: Sendable, Identifiable, Equatable {
    public let pid: Int32
    public var id: Int32 { pid }
    /// App name for GUI apps, executable name otherwise.
    public var name: String
    public var executablePath: String?
    /// Set for GUI apps (`NSRunningApplication`): used for the icon and for a graceful quit.
    public var appBundlePath: String?
    public var uid: UInt32
    public var userName: String
    /// Share of one core over the last interval (1.0 = 100 %, can exceed 1 like Activity Monitor).
    /// nil when the kernel does not let this user read it.
    public var cpu: Double?
    /// Physical footprint ("Memory" in Activity Monitor). nil when unreadable.
    public var memoryBytes: Int64?
    public var isOwnedByCurrentUser: Bool

    public init(pid: Int32, name: String, executablePath: String? = nil, appBundlePath: String? = nil, uid: UInt32,
                userName: String, cpu: Double?, memoryBytes: Int64?, isOwnedByCurrentUser: Bool) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.appBundlePath = appBundlePath
        self.uid = uid
        self.userName = userName
        self.cpu = cpu
        self.memoryBytes = memoryBytes
        self.isOwnedByCurrentUser = isOwnedByCurrentUser
    }

    public var isApp: Bool { appBundlePath != nil }
}

/// Turns cumulative CPU time per process into a share of one core between two refreshes.
/// Keyed by pid plus start time so a reused pid does not inherit the old process's counters.
public struct ProcessCPUTracker: Sendable {
    public struct Key: Hashable, Sendable {
        public let pid: Int32
        public let startTime: UInt64
        public init(pid: Int32, startTime: UInt64) {
            self.pid = pid
            self.startTime = startTime
        }
    }

    private var previous: [Key: UInt64] = [:]
    private var previousTime: Double?

    public init() {}

    /// Feed one full sample (`cpuNanoseconds` = user + system time since start) taken at
    /// `now` seconds (any monotonic clock). Returns the share of a core per key; keys seen for
    /// the first time are missing from the result.
    public mutating func update(_ sample: [Key: UInt64], now: Double) -> [Key: Double] {
        defer {
            previous = sample
            previousTime = now
        }
        guard let last = previousTime, now > last else { return [:] }
        let elapsedNs = (now - last) * 1e9
        var result: [Key: Double] = [:]
        result.reserveCapacity(sample.count)
        for (key, ns) in sample {
            guard let before = previous[key] else { continue }
            result[key] = ns >= before ? Double(ns - before) / elapsedNs : 0
        }
        return result
    }
}

public enum ProcessSort: String, Sendable, CaseIterable {
    case cpu, memory, name

    public func sorted(_ items: [ProcessEntry]) -> [ProcessEntry] {
        switch self {
        case .cpu:
            items.sorted { ($0.cpu ?? -1, $0.memoryBytes ?? -1) > ($1.cpu ?? -1, $1.memoryBytes ?? -1) }
        case .memory:
            items.sorted { ($0.memoryBytes ?? -1) > ($1.memoryBytes ?? -1) }
        case .name:
            items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
}

/// Why a quit request was refused before anything was sent to the process.
public enum TerminationRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    case kernelOrLaunchd
    case thisApp
    case otherUser(String)
    case protectedSystemProcess(String)

    public var description: String {
        switch self {
        case .kernelOrLaunchd: "The kernel and launchd cannot be quit."
        case .thisApp: "CleanAnalog will not quit itself from the process list."
        case .otherUser(let user): "This process belongs to \(user). Only your own processes can be quit."
        case .protectedSystemProcess(let name): "\(name) keeps your session running. Quitting it would log you out or freeze the screen."
        }
    }
}

public enum TerminationError: Error, Equatable, Sendable, CustomStringConvertible {
    case refused(TerminationRefusal)
    case notPermitted
    case noSuchProcess
    case failed(Int32)

    public var description: String {
        switch self {
        case .refused(let reason): reason.description
        case .notPermitted: "macOS did not allow quitting this process."
        case .noSuchProcess: "The process has already quit."
        case .failed(let code): "Quitting failed (error \(code))."
        }
    }
}

/// Safety rules checked before sending any signal. Pure, so it is unit tested on Linux.
public struct ProcessTerminationPolicy: Sendable {
    /// Own-user processes whose death ends the login session or breaks the UI.
    public static let protectedNames: Set<String> = [
        "loginwindow", "WindowServer", "launchd", "kernel_task", "logd", "UserEventAgent",
        "coreservicesd", "securityd", "opendirectoryd", "lsd", "trustd", "secd",
    ]

    public let currentPID: Int32

    public init(currentPID: Int32) {
        self.currentPID = currentPID
    }

    public func check(_ process: ProcessEntry) -> TerminationRefusal? {
        if process.pid <= 1 { return .kernelOrLaunchd }
        if process.pid == currentPID { return .thisApp }
        if Self.protectedNames.contains(process.name) || Self.protectedNames.contains(executableName(process)) {
            return .protectedSystemProcess(process.name)
        }
        if !process.isOwnedByCurrentUser { return .otherUser(process.userName) }
        return nil
    }

    private func executableName(_ p: ProcessEntry) -> String {
        guard let path = p.executablePath else { return p.name }
        return (path as NSString).lastPathComponent
    }
}
