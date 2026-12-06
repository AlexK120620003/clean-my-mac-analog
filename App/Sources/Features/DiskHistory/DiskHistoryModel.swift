import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// Records free space every hour and the big folders about once a day, and turns the history
/// into the timeline the Disk History screen draws. Lives for the whole app, so recording does
/// not depend on the screen being open.
@MainActor
@Observable
final class DiskHistoryModel {
    private(set) var env: AppEnvironment
    private(set) var samples: [DiskSample] = []
    private(set) var timeline: DiskTimeline?
    /// The reading taken at the last tick, shown as "now".
    private(set) var live: DiskSample?
    private(set) var isMeasuring = false
    var period: DiskHistoryPeriod = .month {
        didSet {
            guard period != oldValue else { return }
            selectedEvent = nil
            rebuild()
        }
    }
    /// Tide line and Chronicle: the event (day) the user picked.
    var selectedEvent: Date?

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var measureTask: Task<Void, Never>?
    @ObservationIgnored private var cleanups: [OperationRecord] = []
    @ObservationIgnored private var started = false

    static let tickInterval: Duration = .seconds(600)

    init(env: AppEnvironment) {
        self.env = env
    }

    var home: String { env.fileSystem.homeDirectory.path }

    func reset(env: AppEnvironment) {
        measureTask?.cancel()
        isMeasuring = false
        self.env = env
        selectedEvent = nil
        reload()
        tick()
    }

    // MARK: Recording

    func start() {
        guard !started else { return }
        started = true
        if !env.isDemo {
            // Keep the file small: thin out old samples once per launch.
            let store = env.diskHistory
            let all = store.load()
            let pruned = DiskHistoryPolicy.prune(all, now: Date())
            if pruned.count < all.count { store.replaceAll(pruned) }
        }
        reload()
        tick()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                self?.tick()
            }
        }
    }

    /// Takes a free-space reading if one is due, and starts a folder check if one is due.
    func tick() {
        guard let volume = env.volumes.startupVolume() else { return }
        let now = Date()
        let reading = DiskSample(volume: volume, date: now)
        live = reading
        if !env.isDemo, DiskHistoryPolicy.needsFreeSample(last: samples.last?.date, now: now) {
            env.diskHistory.append(reading)
            samples.append(reading)
        }
        if !env.isDemo, !isMeasuring {
            let battery = env.devices.power.battery()
            let onBattery = (battery?.isOnBattery ?? false) || (battery?.lowPowerMode ?? false)
                || ProcessInfo.processInfo.isLowPowerModeEnabled
            if DiskHistoryPolicy.needsFolderCheck(lastFolder: samples.last(where: \.hasFolders), freeNow: volume.availableBytes,
                                                  onBattery: onBattery, now: now) {
                measureFolders()
                return
            }
        }
        rebuild()
    }

    /// Walks the home folder, /Applications and /Library at low priority and stores the sizes
    /// of everything over 100 MB. Takes a minute or two; the screen keeps working meanwhile.
    func measureFolders() {
        guard !isMeasuring else { return }
        if env.isDemo {
            // Demo data is made up; pretend a check ran so the button does something visible.
            isMeasuring = true
            measureTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.2))
                self?.isMeasuring = false
            }
            return
        }
        isMeasuring = true
        let disk = env.disk
        let volumes = env.volumes
        let roots = FolderSizes.defaultRoots(home: home)
        let store = env.diskHistory
        measureTask = Task { [weak self] in
            let sample: DiskSample? = await Task.detached(priority: .background) {
                var trees: [DiskTree] = []
                for root in roots {
                    if Task.isCancelled { return nil }
                    var options = disk.walkOptions(root)
                    options.packagesAsFiles = true
                    options.parallelDepth = 2
                    options.expectedBytes = nil
                    guard let summary = try? await DiskWalker(reader: disk.reader, options: options).walk(root) else { continue }
                    trees.append(DiskTree(summary: summary))
                }
                guard !trees.isEmpty, !Task.isCancelled, let volume = volumes.startupVolume() else { return nil }
                return FolderSizes.sample(trees: trees, volume: volume, source: "walk")
            }.value
            guard let self else { return }
            self.isMeasuring = false
            guard let sample, !Task.isCancelled else { return }
            store.append(sample)
            self.samples.append(sample)
            self.live = sample
            self.rebuild()
        }
    }

    /// A Space Map scan of the home folder or the whole disk already has every folder size:
    /// keep them as a folder sample for free.
    func record(spaceMapTree tree: DiskTree) {
        guard !env.isDemo, tree.rootPath == home || tree.rootPath == "/", let volume = env.volumes.startupVolume() else { return }
        if let last = samples.last(where: \.hasFolders), Date().timeIntervalSince(last.date) < 1800 { return }
        let sample = FolderSizes.sample(trees: [tree], volume: volume, source: "spaceMap")
        env.diskHistory.append(sample)
        samples.append(sample)
        rebuild()
    }

    // MARK: Reading

    func reload() {
        samples = env.diskHistory.load()
        cleanups = (try? env.log.readAll()) ?? []
        rebuild()
    }

    func rebuild() {
        let live = env.isDemo ? nil : live
        timeline = DiskHistoryAnalysis.timeline(samples, period: period, live: live, cleanups: cleanups, home: home)
        if let selectedEvent, !(timeline?.events.contains { $0.day == selectedEvent } ?? false) { self.selectedEvent = nil }
    }

    var freeNow: Int64 { timeline?.endFree ?? live?.free ?? env.volumes.startupVolume()?.availableBytes ?? 0 }

    var lastFolderCheck: Date? { samples.last(where: \.hasFolders)?.date }

    var firstReading: Date? { samples.first?.date }

    /// Free space at the end of each of the last `days` days, in bytes (Overview tile).
    func recentDailyFree(days: Int = 14) -> [Double] {
        let calendar = Calendar.current
        var out: [Double] = []
        for offset in stride(from: days - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: Date())),
                  let end = calendar.date(byAdding: .day, value: 1, to: day),
                  let sample = samples.last(where: { $0.date < end }) else { continue }
            out.append(Double(sample.free))
        }
        if let live { out.append(Double(live.free)) }
        return out.count >= 2 ? out : []
    }

    func event(_ day: Date?) -> DiskEvent? {
        guard let day else { return nil }
        return timeline?.events.first { $0.day == day }
    }
}
