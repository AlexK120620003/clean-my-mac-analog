import CleanCoreKit
import Darwin
import Foundation
import IOKit

/// `SystemStatsService` on Mach and sysctl: `host_processor_info` for CPU, `host_statistics64`
/// for memory, `kern.memorystatus_*` for pressure, IOKit block storage statistics for disk I/O.
/// No privileges needed; everything here is readable by a normal user.
public struct MacSystemStats: SystemStatsService {
    public init() {}

    public func snapshots(interval: Duration) -> AsyncStream<SystemSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .utility) {
                var sampler = SystemSampler()
                // Baseline so the first value is a real 250 ms reading, not the average since boot.
                _ = sampler.sample()
                try? await Task.sleep(for: .milliseconds(250))
                while !Task.isCancelled {
                    if let snapshot = sampler.sample() { continuation.yield(snapshot) }
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func cpuTopology() -> CPUTopology {
        let total = Sysctl.int("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount
        let levels = Sysctl.int("hw.nperflevels") ?? 1
        guard levels >= 2 else { return .uniform(total) }
        let clusters = (0..<levels).compactMap { level -> CPUTopology.Cluster? in
            guard let cores = Sysctl.int("hw.perflevel\(level).logicalcpu") else { return nil }
            return CPUTopology.Cluster(name: Sysctl.string("hw.perflevel\(level).name") ?? "", cores: cores)
        }
        guard clusters.reduce(0, { $0 + $1.cores }) == total else { return .uniform(total) }
        return CPUTopology(clusters: clusters, slowestFirst: true)
    }
}

/// Holds the previous counters between samples. Used from one task only.
struct SystemSampler {
    private let host = mach_host_self()
    private var previousTicks: [CPUTicks]?
    private var previousDisk: (counters: ByteCounters, time: Double)?
    private let totalMemory = Int64(clamping: ProcessInfo.processInfo.physicalMemory)

    mutating func sample() -> SystemSnapshot? {
        guard let ticks = Self.cpuTicks(host: host) else { return nil }
        defer { previousTicks = ticks }
        let cpu = previousTicks.flatMap { CPULoadCalculator.loads(from: $0, to: ticks) }

        let memory = MemoryBreakdown.from(pages: Self.pageCounts(host: host) ?? Self.zeroPages,
                                          totalBytes: totalMemory, swapUsedBytes: Self.swapUsed())
        let pressure = SystemSnapshot.MemoryPressure(kernelLevel: Int32(Sysctl.int("kern.memorystatus_vm_pressure_level") ?? 1))
        let available = Int32(Sysctl.int("kern.memorystatus_level") ?? 100)

        let now = ProcessInfo.processInfo.systemUptime
        var disk = ByteRates.zero
        if let counters = DiskCounters.read() {
            if let previous = previousDisk {
                disk = ByteRates.between(previous.counters, counters, seconds: now - previous.time)
            }
            previousDisk = (counters, now)
        }

        var load = [Double](repeating: 0, count: 3)
        let loadCount = getloadavg(&load, 3)

        return SystemSnapshot(
            date: Date(),
            cpuTotal: cpu?.total.total ?? 0,
            cpuUser: cpu?.total.user ?? 0,
            cpuSystem: cpu?.total.system ?? 0,
            perCore: cpu?.perCore.map(\.total) ?? Array(repeating: 0, count: ticks.count),
            memoryUsedBytes: memory.usedBytes,
            memoryTotalBytes: totalMemory,
            memoryPressure: pressure,
            memory: memory,
            memoryPressureGauge: MemoryPressureGauge.value(availablePercent: available, pressure: pressure),
            disk: disk,
            loadAverage: loadCount == 3 ? load : []
        )
    }

    private static let zeroPages = VMPageCounts(free: 0, active: 0, inactive: 0, speculative: 0, wired: 0, compressed: 0,
                                                purgeable: 0, external: 0, internal: 0, pageSize: 0)

    static func cpuTicks(host: host_t) -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            let size = vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(MachTask.current, vm_address_t(UInt(bitPattern: info)), size)
        }
        let stride = Int(CPU_STATE_MAX)
        return (0..<Int(cpuCount)).map { i in
            let base = stride * i
            return CPUTicks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            )
        }
    }

    static func pageCounts(host: host_t) -> VMPageCounts? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        return VMPageCounts(
            free: UInt64(stats.free_count),
            active: UInt64(stats.active_count),
            inactive: UInt64(stats.inactive_count),
            speculative: UInt64(stats.speculative_count),
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count),
            purgeable: UInt64(stats.purgeable_count),
            external: UInt64(stats.external_page_count),
            internal: UInt64(stats.internal_page_count),
            pageSize: UInt64(pageSize)
        )
    }

    static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(clamping: usage.xsu_used)
    }
}

/// Cumulative bytes read and written by every `IOBlockStorageDriver` (internal SSD, external
/// drives, mounted disk images), like the Disk tab of Activity Monitor.
enum DiskCounters {
    static func read() -> ByteCounters? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var total = ByteCounters(read: 0, written: 0)
        while case let driver = IOIteratorNext(iterator), driver != 0 {
            defer { IOObjectRelease(driver) }
            guard let value = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            total.read &+= (value["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            total.written &+= (value["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return total
    }
}

enum Sysctl {
    /// Reads an integer sysctl of any width (4 or 8 bytes).
    static func int(_ name: String) -> Int? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return nil }
        switch size {
        case 4:
            var value: Int32 = 0
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
        case 8:
            var value: Int64 = 0
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
        default:
            return nil
        }
    }
}

extension Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(nullTerminated: buffer)
    }
}

enum MachTask {
    /// `mach_task_self()` is a C macro over a global variable that Swift 6 treats as shared
    /// mutable state. It is written once at process start and never changes.
    static let current: mach_port_t = mach_task_self_
}

extension String {
    /// Decodes a NUL-terminated C buffer filled in by a syscall.
    init(nullTerminated buffer: [CChar]) {
        self = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
