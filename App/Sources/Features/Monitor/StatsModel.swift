import AppKit
import CleanCoreKit
import Foundation
import Observation

/// Live readings for Monitor, Overview and the menu bar. Samples `SystemStatsService` once a
/// second (off the main actor) and keeps a 60 s history. The process list is only refreshed
/// while the Monitor screen is visible, because walking every process costs more than the rest.
@MainActor
@Observable
final class StatsModel {
    static let historyLength = 60

    let topology: CPUTopology
    private(set) var snapshot: SystemSnapshot?
    private(set) var cpuHistory = MetricHistory(capacity: historyLength)        // total %, 0...100
    private(set) var cpuSystemHistory = MetricHistory(capacity: historyLength)  // system %, 0...100
    private(set) var memoryHistory = MetricHistory(capacity: historyLength)     // used %, 0...100
    /// Per-core load in percent, in `topology.displayOrder` (fastest cluster first).
    private(set) var cores: [Double]

    // Network and battery belong to WP12. Until then they stay simulated so the cards keep
    // their layout; the UI marks them as sample data.
    private(set) var down: [Double] = []   // MB/s
    private(set) var up: [Double] = []
    let batteryPercent = 82
    let batteryHealth = 87
    let batteryCycles = 412
    @ObservationIgnored private var generator = SeededRandom(seed: 42)

    // Processes
    private(set) var processes: [ProcessEntry] = []
    var processSort: ProcessSort = .cpu {
        didSet { processes = processSort.sorted(processes) }
    }

    private let service: SystemStatsService
    private let processService: ProcessService
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var processViewers = 0
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    init(service: SystemStatsService, processes: ProcessService) {
        self.service = service
        self.processService = processes
        topology = service.cpuTopology()
        cores = Array(repeating: 0, count: topology.coreCount)
        var seededDown: [Double] = []
        var seededUp: [Double] = []
        for i in 0..<40 {
            let wave: Double = 2.2 + sin(Double(i) / 4)
            let noiseDown: Double = (generator.next() - 0.5) * 1.6
            let noiseUp: Double = (generator.next() - 0.5) * 0.15
            seededDown.append(max(0.2, wave + noiseDown))
            seededUp.append(max(0.02, 0.2 + noiseUp))
        }
        down = seededDown
        up = seededUp
    }

    // MARK: Sampling

    /// Starts the 1 s system sampler. Safe to call from every view's onAppear.
    func start() {
        guard samplingTask == nil else { return }
        let stream = service.snapshots(interval: .seconds(1))
        samplingTask = Task { [weak self] in
            for await snapshot in stream {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
    }

    func stop() {
        samplingTask?.cancel()
        samplingTask = nil
    }

    private func apply(_ s: SystemSnapshot) {
        snapshot = s
        cpuHistory.append(s.cpuTotal * 100)
        cpuSystemHistory.append(s.cpuSystem * 100)
        memoryHistory.append(s.memory.usedFraction * 100)
        cores = topology.displayOrder.map { $0 < s.perCore.count ? s.perCore[$0] * 100 : 0 }
        tickSimulatedNetwork()
    }

    private func tickSimulatedNetwork() {
        func push(_ a: inout [Double], _ v: Double) {
            if !a.isEmpty { a.removeFirst() }
            a.append(v)
        }
        let lastDown: Double = down.last ?? 2
        let lastUp: Double = up.last ?? 0.2
        let stepDown: Double = (generator.next() - 0.5) * 1.2
        let stepUp: Double = (generator.next() - 0.5) * 0.12
        push(&down, max(0.2, lastDown + stepDown))
        push(&up, max(0.02, lastUp + stepUp))
    }

    // MARK: Readings used by Overview and the menu bar

    var cpu: [Double] { cpuHistory.values }
    var cpuSystem: [Double] { cpuSystemHistory.values }
    var memory: [Double] { memoryHistory.values }
    var cpuNow: Double { cpuHistory.last }
    var cpuSystemNow: Double { cpuSystemHistory.last }
    var cpuUserNow: Double { max(0, cpuNow - cpuSystemNow) }
    var coreLabels: [String] { topology.displayOrder.map(topology.label(ofCore:)) }
    var coreIsFastest: [Bool] { topology.displayOrder.map { topology.isFastest(core: $0) } }

    var memoryBreakdown: MemoryBreakdown { snapshot?.memory ?? .empty }
    var pressure: SystemSnapshot.MemoryPressure { snapshot?.memoryPressure ?? .normal }
    var pressureGauge: Double { snapshot?.memoryPressureGauge ?? 0 }
    /// Binary gigabytes like Activity Monitor (16 GB of RAM = 16), one decimal.
    var memoryUsedGB: Double { ((Double(memoryBreakdown.usedBytes) / 1_073_741_824) * 10).rounded() / 10 }
    var memoryTotalGB: Double { (Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded() }
    var loadAverage: Double? { snapshot?.loadAverage.first }
    var disk: ByteRates { snapshot?.disk ?? .zero }
    /// "10 cores, load 2.4" for the Overview tile.
    var cpuCaption: String {
        "\(topology.coreCount) cores" + (loadAverage.map { String(format: ", load %.1f", $0) } ?? "")
    }

    var downNow: Double { down.last ?? 0 }
    var upNow: Double { up.last ?? 0 }

    // MARK: Processes

    /// Call from the Monitor screen's onAppear; balanced by `stopProcesses()`.
    func startProcesses() {
        processViewers += 1
        guard processTask == nil else { return }
        let service = processService
        processTask = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                let list = await Task.detached(priority: .utility) { service.processes() }.value
                guard let self, !Task.isCancelled else { return }
                self.processes = self.processSort.sorted(list)
                // CPU needs two readings, so the second one comes quickly.
                try? await Task.sleep(for: .seconds(first ? 1 : 2))
                first = false
            }
        }
    }

    func stopProcesses() {
        processViewers = max(0, processViewers - 1)
        guard processViewers == 0 else { return }
        processTask?.cancel()
        processTask = nil
    }

    func canTerminate(_ process: ProcessEntry) -> TerminationRefusal? {
        ProcessTerminationPolicy(currentPID: getpid()).check(process)
    }

    /// Quits or force quits; the row disappears on the next refresh.
    func terminate(_ process: ProcessEntry, force: Bool) throws(TerminationError) {
        do {
            try processService.terminate(process, force: force)
        } catch let error as TerminationError {
            throw error
        } catch {
            throw .failed(-1)
        }
    }

    /// App icon for GUI apps, nil for plain processes. Cached, not observed.
    func icon(for process: ProcessEntry) -> NSImage? {
        guard let path = process.appBundlePath else { return nil }
        if let cached = icons[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons[path] = image
        return image
    }
}

/// Deterministic generator for the simulated network readings (stable screenshots).
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 11) / Double(1 << 53)
    }
}
