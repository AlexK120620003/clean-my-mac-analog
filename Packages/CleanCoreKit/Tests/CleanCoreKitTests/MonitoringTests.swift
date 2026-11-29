import Foundation
import Testing
@testable import CleanCoreKit

@Suite("CPU load")
struct CPULoadTests {
    @Test func singleCoreLoad() {
        let a = CPUTicks(user: 100, system: 50, idle: 800, nice: 0)
        let b = CPUTicks(user: 160, system: 70, idle: 900, nice: 20)
        // delta: user 60 + nice 20 = 80, system 20, idle 100, total 200
        let load = CPULoadCalculator.load(from: a, to: b)
        #expect(load.user == 0.4)
        #expect(load.system == 0.1)
        #expect(load.total == 0.5)
    }

    @Test func wrappingCounters() {
        let a = CPUTicks(user: UInt32.max - 9, system: 0, idle: UInt32.max - 9, nice: 0)
        let b = CPUTicks(user: 10, system: 0, idle: 10, nice: 0)
        // 20 ticks of user, 20 of idle across the wrap
        #expect(CPULoadCalculator.load(from: a, to: b).user == 0.5)
    }

    @Test func noTimePassedIsZero() {
        let a = CPUTicks(user: 5, system: 5, idle: 5, nice: 5)
        #expect(CPULoadCalculator.load(from: a, to: a) == .zero)
    }

    @Test func totalWeightsAllCores() {
        let old = [CPUTicks(user: 0, system: 0, idle: 0, nice: 0), CPUTicks(user: 0, system: 0, idle: 0, nice: 0)]
        let new = [CPUTicks(user: 100, system: 0, idle: 0, nice: 0), CPUTicks(user: 0, system: 0, idle: 100, nice: 0)]
        let result = CPULoadCalculator.loads(from: old, to: new)
        #expect(result?.total.user == 0.5)
        #expect(result?.perCore.map(\.total) == [1, 0])
    }

    @Test func coreCountChangeIsRejected() {
        let one = [CPUTicks(user: 0, system: 0, idle: 0, nice: 0)]
        #expect(CPULoadCalculator.loads(from: one, to: one + one) == nil)
    }
}

@Suite("CPU topology")
struct CPUTopologyTests {
    private let m4 = CPUTopology(clusters: [.init(name: "Performance", cores: 4), .init(name: "Efficiency", cores: 6)], slowestFirst: true)
    // M5 Pro as read on Alex's Mac: cpu0-11 are the 12 "Performance" cores, cpu12-17 the 6 "Super" cores.
    private let m5Pro = CPUTopology(clusters: [.init(name: "Super", cores: 6), .init(name: "Performance", cores: 12)], slowestFirst: true)

    @Test func slowestClusterComesFirstInKernelOrder() {
        #expect(m4.label(ofCore: 0) == "E1")
        #expect(m4.label(ofCore: 5) == "E6")
        #expect(m4.label(ofCore: 6) == "P1")
        #expect(m4.label(ofCore: 9) == "P4")
        #expect(m4.isFastest(core: 6))
        #expect(!m4.isFastest(core: 0))
        #expect(m4.displayOrder == [6, 7, 8, 9, 0, 1, 2, 3, 4, 5])
    }

    @Test func m5ProSuperCores() {
        #expect(m5Pro.coreCount == 18)
        #expect(m5Pro.label(ofCore: 0) == "P1")
        #expect(m5Pro.label(ofCore: 12) == "S1")
        #expect(m5Pro.label(ofCore: 17) == "S6")
        #expect(m5Pro.displayOrder.prefix(6) == [12, 13, 14, 15, 16, 17])
        #expect(m5Pro.summary == "6 Super, 12 Performance")
    }

    @Test func intelHasNoPrefix() {
        let t = CPUTopology.uniform(4)
        #expect(t.label(ofCore: 2) == "3")
        #expect(t.summary == "4 cores")
        #expect(t.displayOrder == [0, 1, 2, 3])
    }
}

@Suite("Memory")
struct MemoryTests {
    @Test func activityMonitorBreakdown() {
        let pages = VMPageCounts(free: 100, active: 0, inactive: 0, speculative: 0, wired: 200, compressed: 50,
                                 purgeable: 10, external: 300, internal: 410, pageSize: 16384)
        let m = MemoryBreakdown.from(pages: pages, totalBytes: 16 << 30)
        #expect(m.appBytes == 400 * 16384)
        #expect(m.wiredBytes == 200 * 16384)
        #expect(m.compressedBytes == 50 * 16384)
        #expect(m.cachedBytes == 310 * 16384)
        #expect(m.usedBytes == 650 * 16384)
    }

    @Test func purgeableLargerThanInternalDoesNotUnderflow() {
        let pages = VMPageCounts(free: 0, active: 0, inactive: 0, speculative: 0, wired: 0, compressed: 0,
                                 purgeable: 20, external: 0, internal: 10, pageSize: 4096)
        #expect(MemoryBreakdown.from(pages: pages, totalBytes: 1 << 30).appBytes == 0)
    }

    @Test func pressureLevels() {
        #expect(SystemSnapshot.MemoryPressure(kernelLevel: 1) == .normal)
        #expect(SystemSnapshot.MemoryPressure(kernelLevel: 2) == .warning)
        #expect(SystemSnapshot.MemoryPressure(kernelLevel: 4) == .critical)
        #expect(SystemSnapshot.MemoryPressure(kernelLevel: 0) == .normal)
    }

    @Test func gaugeStaysInsideItsBand() {
        #expect(MemoryPressureGauge.value(availablePercent: 75, pressure: .normal) == 0.25)
        #expect(MemoryPressureGauge.value(availablePercent: 5, pressure: .normal) == 0.58)
        #expect(MemoryPressureGauge.value(availablePercent: 90, pressure: .warning) == 0.62)
        #expect(MemoryPressureGauge.value(availablePercent: 50, pressure: .critical) == 0.88)
    }
}

@Suite("Rates and history")
struct RateTests {
    @Test func bytesPerSecond() {
        let r = ByteRates.between(ByteCounters(read: 1000, written: 0), ByteCounters(read: 3000, written: 500), seconds: 2)
        #expect(r == ByteRates(read: 1000, written: 250))
    }

    @Test func counterResetGivesZero() {
        let r = ByteRates.between(ByteCounters(read: 5000, written: 5000), ByteCounters(read: 10, written: 6000), seconds: 1)
        #expect(r == ByteRates(read: 0, written: 1000))
    }

    @Test func historyKeepsLatest() {
        var h = MetricHistory(capacity: 3)
        for v in 1...5 { h.append(Double(v)) }
        #expect(h.values == [3, 4, 5])
        #expect(h.last == 5)
    }
}

@Suite("Processes")
struct ProcessTests {
    private func entry(_ pid: Int32, _ name: String, own: Bool = true, cpu: Double? = nil, memory: Int64? = nil) -> ProcessEntry {
        ProcessEntry(pid: pid, name: name, uid: own ? 501 : 0, userName: own ? "alex" : "root", cpu: cpu, memoryBytes: memory,
                     isOwnedByCurrentUser: own)
    }

    @Test func cpuShareBetweenSamples() {
        var tracker = ProcessCPUTracker()
        let a = ProcessCPUTracker.Key(pid: 10, startTime: 1)
        let b = ProcessCPUTracker.Key(pid: 11, startTime: 1)
        #expect(tracker.update([a: 0, b: 0], now: 100).isEmpty)
        // 2 s later: a used 1 s of CPU (50 % of a core), b used 3 s (150 %, multi-threaded)
        let shares = tracker.update([a: 1_000_000_000, b: 3_000_000_000], now: 102)
        #expect(shares[a] == 0.5)
        #expect(shares[b] == 1.5)
    }

    @Test func reusedPidStartsFresh() {
        var tracker = ProcessCPUTracker()
        _ = tracker.update([.init(pid: 10, startTime: 1): 5_000_000_000], now: 0)
        let shares = tracker.update([.init(pid: 10, startTime: 2): 1_000], now: 1)
        #expect(shares.isEmpty)
    }

    @Test func sorting() {
        let items = [entry(2, "b", cpu: 0.1, memory: 300), entry(3, "A", cpu: 0.5, memory: 100), entry(4, "c", cpu: nil, memory: 200)]
        #expect(ProcessSort.cpu.sorted(items).map(\.pid) == [3, 2, 4])
        #expect(ProcessSort.memory.sorted(items).map(\.pid) == [2, 4, 3])
        #expect(ProcessSort.name.sorted(items).map(\.pid) == [3, 2, 4])
    }

    @Test func terminationPolicy() {
        let policy = ProcessTerminationPolicy(currentPID: 500)
        #expect(policy.check(entry(1, "launchd")) == .kernelOrLaunchd)
        #expect(policy.check(entry(500, "CleanAnalog")) == .thisApp)
        #expect(policy.check(entry(90, "loginwindow")) == .protectedSystemProcess("loginwindow"))
        #expect(policy.check(entry(91, "mds", own: false)) == .otherUser("root"))
        #expect(policy.check(entry(92, "Safari")) == nil)
    }

    @Test func protectedByExecutableNameToo() {
        var p = entry(93, "Login Window")
        p.executablePath = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
        #expect(ProcessTerminationPolicy(currentPID: 1).check(p) == .protectedSystemProcess("Login Window"))
    }
}
