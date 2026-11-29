import AppKit
import CleanCoreKit
import Darwin
import Foundation

/// `ProcessService` on libproc.
///
/// macOS only lets a normal user read CPU time and memory of their own processes
/// (`proc_pid_rusage` returns EPERM for root and system daemons). For those we fall back to
/// `/bin/ps`, which is setuid root and reports a decaying %CPU and resident size, so the list
/// still shows every process with a number. Own processes get exact footprint and CPU.
public final class MacProcessService: ProcessService, @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = ProcessCPUTracker()
    private var userNames: [uid_t: String] = [:]
    /// Path and display name per pid; reused while the short command name stays the same.
    private var identities: [pid_t: (comm: String, path: String?, name: String)] = [:]
    /// `ps` output reused for a few seconds: its %CPU is a decaying average anyway.
    private var psCache: (time: TimeInterval, stats: [pid_t: (cpu: Double, rss: Int64)])?
    private let timebase: (numer: UInt64, denom: UInt64)
    private let currentUID = getuid()
    private let policy = ProcessTerminationPolicy(currentPID: getpid())

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }

    public func processes() -> [ProcessEntry] {
        lock.lock()
        defer { lock.unlock() }

        let apps = Self.runningApps()
        var rows: [ProcessEntry] = []
        var times: [ProcessCPUTracker.Key: UInt64] = [:]
        var keys: [Int32: ProcessCPUTracker.Key] = [:]
        var needsFallback: [Int32] = []
        var seen: [pid_t: (comm: String, path: String?, name: String)] = [:]

        for pid in Self.allPIDs() where pid > 0 {
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { continue }
            let uid = info.pbsi_uid
            let app = apps[pid]
            let comm = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let identity: (comm: String, path: String?, name: String)
            if let cached = identities[pid], cached.comm == comm {
                identity = cached
            } else {
                let path = Self.path(of: pid)
                identity = (comm, path, Self.name(of: pid, comm: comm, path: path))
            }
            seen[pid] = identity
            let path = identity.path
            let name = app?.name ?? identity.name

            var memory: Int64?
            if let usage = Self.rusage(pid) {
                let key = ProcessCPUTracker.Key(pid: pid, startTime: usage.ri_proc_start_abstime)
                times[key] = (usage.ri_user_time &+ usage.ri_system_time) &* timebase.numer / timebase.denom
                keys[pid] = key
                memory = Int64(clamping: usage.ri_phys_footprint)
            } else {
                needsFallback.append(pid)
            }

            rows.append(ProcessEntry(
                pid: pid, name: name, executablePath: path, appBundlePath: app?.bundlePath, uid: uid,
                userName: userName(uid), cpu: nil, memoryBytes: memory, isOwnedByCurrentUser: uid == currentUID
            ))
        }

        identities = seen
        let now = ProcessInfo.processInfo.systemUptime
        let shares = tracker.update(times, now: now)
        var fallback: [pid_t: (cpu: Double, rss: Int64)] = [:]
        if !needsFallback.isEmpty {
            if let cache = psCache, now - cache.time < 5 {
                fallback = cache.stats
            } else {
                fallback = Self.psStats()
                psCache = (now, fallback)
            }
        }
        for i in rows.indices {
            let pid = rows[i].pid
            if let key = keys[pid] {
                rows[i].cpu = shares[key]
            } else if let ps = fallback[pid] {
                rows[i].cpu = ps.cpu
                rows[i].memoryBytes = ps.rss
            }
        }
        return rows
    }

    public func terminate(_ process: ProcessEntry, force: Bool) throws {
        if let refusal = policy.check(process) { throw TerminationError.refused(refusal) }
        if let app = NSRunningApplication(processIdentifier: process.pid) {
            // Apps get a normal Quit so they can ask to save documents.
            let sent = force ? app.forceTerminate() : app.terminate()
            if sent { return }
            if app.isTerminated { throw TerminationError.noSuchProcess }
        }
        guard kill(process.pid, force ? SIGKILL : SIGTERM) == 0 else {
            switch errno {
            case ESRCH: throw TerminationError.noSuchProcess
            case EPERM: throw TerminationError.notPermitted
            default: throw TerminationError.failed(errno)
            }
        }
    }

    // MARK: - libproc helpers

    private static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    private static func rusage(_ pid: pid_t) -> rusage_info_v2? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? usage : nil
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(nullTerminated: buffer)
    }

    private static func name(of pid: pid_t, comm: String, path: String?) -> String {
        // proc_name gives up to 32 characters, pbsi_comm only 16; the path has the full name.
        if let path, !path.isEmpty { return (path as NSString).lastPathComponent }
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { return String(nullTerminated: buffer) }
        return comm
    }

    private func userName(_ uid: uid_t) -> String {
        if let cached = userNames[uid] { return cached }
        var name = "\(uid)"
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1024)
        if getpwuid_r(uid, &pwd, &buffer, buffer.count, &result) == 0, result != nil, let pwName = pwd.pw_name {
            name = String(cString: pwName)
        }
        userNames[uid] = name
        return name
    }

    private struct AppInfo {
        let name: String
        let bundlePath: String?
    }

    /// GUI apps by pid. NSWorkspace is thread-safe for reading `runningApplications`.
    private static func runningApps() -> [pid_t: AppInfo] {
        var result: [pid_t: AppInfo] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy != .prohibited {
            result[app.processIdentifier] = AppInfo(name: app.localizedName ?? app.bundleIdentifier ?? "App", bundlePath: app.bundleURL?.path)
        }
        return result
    }

    /// `ps -A -o pid=,%cpu=,rss=`: %CPU is a share of one core (100 = one full core), rss in KiB.
    private static func psStats() -> [pid_t: (cpu: Double, rss: Int64)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pid=,%cpu=,rss="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var result: [pid_t: (Double, Int64)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = pid_t(parts[0]),
                  let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")), let rss = Int64(parts[2]) else { continue }
            result[pid] = (cpu / 100, rss * 1024)
        }
        return result
    }
}
