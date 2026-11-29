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

    // Battery, network and Bluetooth (WP12).
    private(set) var battery: BatteryStatus?
    /// False until the first battery reading, so the UI can tell "loading" from "no battery".
    private(set) var batteryChecked = false
    private(set) var batteryHistory = MetricHistory(capacity: 14)   // charge %, one point per minute
    private(set) var network: NetworkSnapshot?
    private(set) var downHistory = MetricHistory(capacity: historyLength)  // bytes/s
    private(set) var upHistory = MetricHistory(capacity: historyLength)
    private(set) var bluetoothDevices: [BluetoothDevice] = []
    private(set) var bluetoothLoading = false

    // Processes
    private(set) var processes: [ProcessEntry] = []
    var processSort: ProcessSort = .cpu {
        didSet { processes = processSort.sorted(processes) }
    }

    private let service: SystemStatsService
    private let processService: ProcessService
    private let devices: DeviceServices
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var batteryTask: Task<Void, Never>?
    @ObservationIgnored private var lastBatteryHistoryPoint: Date?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var processViewers = 0
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    init(service: SystemStatsService, processes: ProcessService, devices: DeviceServices) {
        self.service = service
        self.processService = processes
        self.devices = devices
        topology = service.cpuTopology()
        cores = Array(repeating: 0, count: topology.coreCount)
    }

    // MARK: Sampling

    /// Starts the 1 s system and network samplers and the battery poll. Safe to call from
    /// every view's onAppear.
    func start() {
        guard samplingTask == nil else { return }
        let stream = service.snapshots(interval: .seconds(1))
        samplingTask = Task { [weak self] in
            for await snapshot in stream {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
        let networkStream = devices.network.snapshots(interval: .seconds(1))
        networkTask = Task { [weak self] in
            for await snapshot in networkStream {
                guard let self else { return }
                self.apply(snapshot)
            }
        }
        let power = devices.power
        batteryTask = Task { [weak self] in
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { power.battery() }.value
                guard let self, !Task.isCancelled else { return }
                self.apply(reading)
                // Charge, time left and temperature change slowly.
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func stop() {
        samplingTask?.cancel()
        samplingTask = nil
        networkTask?.cancel()
        networkTask = nil
        batteryTask?.cancel()
        batteryTask = nil
    }

    private func apply(_ s: SystemSnapshot) {
        snapshot = s
        cpuHistory.append(s.cpuTotal * 100)
        cpuSystemHistory.append(s.cpuSystem * 100)
        memoryHistory.append(s.memory.usedFraction * 100)
        cores = topology.displayOrder.map { $0 < s.perCore.count ? s.perCore[$0] * 100 : 0 }
    }

    private func apply(_ n: NetworkSnapshot) {
        network = n
        downHistory.append(n.rates.down)
        upHistory.append(n.rates.up)
    }

    private func apply(_ reading: BatteryStatus?) {
        battery = reading
        batteryChecked = true
        guard let reading else { return }
        let now = Date()
        if lastBatteryHistoryPoint.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            lastBatteryHistoryPoint = now
            batteryHistory.append(Double(reading.chargePercent))
        }
    }

    /// Re-reads paired Bluetooth devices. Called when Monitor opens and from its devices popover.
    func refreshBluetooth() {
        guard !bluetoothLoading else { return }
        bluetoothLoading = true
        let service = devices.bluetooth
        Task { [weak self] in
            let list = await service.devices()
            guard let self else { return }
            self.bluetoothDevices = list
            self.bluetoothLoading = false
        }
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

    // Battery and network for Overview and the menu bar. The Int forms read 0 until the
    // first reading (and on Macs without a battery); check `battery` for nil where it matters.
    var batteryPercent: Int { battery?.chargePercent ?? 0 }
    var batteryHealth: Int { battery?.healthPercent ?? 0 }
    var batteryCycles: Int { battery?.cycleCount ?? 0 }
    /// Download and upload speed in MB/s (callers multiply by 1e6 for `ByteFormat.rate`).
    var downNow: Double { (network?.rates.down ?? 0) / 1e6 }
    var upNow: Double { (network?.rates.up ?? 0) / 1e6 }
    var down: [Double] { downHistory.values }
    var up: [Double] { upHistory.values }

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
                try? await Task.sleep(for: .seconds(first ? 1 : 3))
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
