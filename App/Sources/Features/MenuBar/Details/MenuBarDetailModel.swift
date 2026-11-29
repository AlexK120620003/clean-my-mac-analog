import AppKit
import CleanCoreKit
import Foundation
import Observation

/// The metrics in the menu bar popover that open a detail panel.
enum DetailPanel: String, CaseIterable, Identifiable {
    case disk, memory, cpu, battery, network, devices, health
    var id: String { rawValue }

    /// Main window screen behind the panel's "Open in CleanAnalog" footer link.
    var screen: SidebarItem {
        switch self {
        case .disk: .spaceMap
        case .memory, .cpu, .battery, .network, .devices: .monitor
        case .health: .overview
        }
    }

    var footerTitle: String {
        switch self {
        case .disk: "Open Space Map"
        case .health: "Open Overview"
        default: "Open Monitor"
        }
    }

    /// Panels with a process list keep the process sampler running while open.
    var needsProcesses: Bool { self == .memory || self == .cpu || self == .battery }
}

/// State of the menu bar detail panels: which one is open, where (companion panel or in place),
/// and the readings that only matter while a panel is open. Readings refresh on their own
/// slow timers only while their panel is visible.
@MainActor
@Observable
final class MenuBarDetailModel {
    enum SpeedTestState: Equatable { case idle, running, failed }

    private(set) var selected: DetailPanel?
    /// True when there was no room for the companion panel and the popover shows the panel itself.
    private(set) var inPlace = false

    // Disk
    private(set) var drive: DriveInfo?
    private(set) var breakdown: DiskBreakdown?
    private(set) var volumes: [MountedVolume] = []
    private(set) var ejecting: String?
    // CPU
    private(set) var chipName: String?
    // Battery
    private(set) var energy: [EnergyReading] = []
    private(set) var energyLoaded = false
    // Network
    private(set) var wifi: WiFiDetails?
    private(set) var addresses = NetworkAddresses()
    private(set) var locationAccess: LocationAccess = .notDetermined
    private(set) var publicIP: String?
    private(set) var publicIPLoading = false
    private(set) var publicIPFailed = false
    private(set) var speedState: SpeedTestState = .idle
    private(set) var lastSpeedTest: SpeedTestResult?
    // Devices
    private(set) var usb: [USBDevice] = []
    private(set) var usbLoaded = false
    // Shared
    /// Row with an open "Quit?" confirmation.
    var confirmQuitPID: Int32?
    /// One line of feedback after an action (quit, eject), shown at the bottom of the panel.
    private(set) var notice: String?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var processesRunning = false
    @ObservationIgnored private let panel = CompanionPanelController()
    @ObservationIgnored weak var popoverWindow: NSWindow?
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var lastDevicesRead: Date?
    private static let speedKey = "menuBar.lastSpeedTest"

    init() {
        if let data = defaults.data(forKey: Self.speedKey) {
            lastSpeedTest = try? JSONDecoder().decode(SpeedTestResult.self, from: data)
        }
    }

    // MARK: Opening and closing

    /// Popover appeared: cheap readings for the Connected Devices tile. Bluetooth runs
    /// `system_profiler`, so it is re-read at most once a minute.
    func popoverOpened(app: AppModel) {
        self.app = app
        volumes = app.env.details.mountedVolumes()
        if lastDevicesRead.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            lastDevicesRead = Date()
            app.stats.refreshBluetooth()
        }
    }

    /// Click on a popover tile: opens its panel, switches to it, or closes it when already open.
    func toggle(_ target: DetailPanel, app: AppModel) {
        if selected == target {
            close()
            return
        }
        self.app = app
        let switching = selected != nil
        confirmQuitPID = nil
        notice = nil
        setProcessSampling(target.needsProcesses)
        selected = target
        if !switching {
            inPlace = !panel.show(model: self, app: app, next: popoverWindow)
        }
        startRefreshing(target)
    }

    /// Same tile again, Esc, the back chevron, or the popover closing.
    func close() {
        guard selected != nil else { return }
        refreshTask?.cancel()
        refreshTask = nil
        setProcessSampling(false)
        panel.hide()
        selected = nil
        inPlace = false
        confirmQuitPID = nil
        notice = nil
    }

    /// Footer link and in-panel links into the main window.
    func open(_ screen: SidebarItem) {
        close()
        NotificationCenter.default.post(name: .openScreenRequest, object: nil, userInfo: ["screen": screen.rawValue])
    }

    func show(_ message: String) {
        notice = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.notice == message { self?.notice = nil }
        }
    }

    private func setProcessSampling(_ on: Bool) {
        guard let stats = app?.stats, on != processesRunning else { return }
        processesRunning = on
        if on { stats.startProcesses() } else { stats.stopProcesses() }
    }

    // MARK: Refreshing

    private func startRefreshing(_ target: DetailPanel) {
        refreshTask?.cancel()
        guard let app else { return }
        let details = app.env.details
        refreshTask = Task { [weak self] in
            switch target {
            case .disk:
                app.refreshSystemState()
                app.health.refreshTrash()
                await self?.loadBreakdown(app: app)
                if self?.drive == nil { self?.drive = await details.startupDrive() }
                while !Task.isCancelled {
                    self?.volumes = details.mountedVolumes()
                    try? await Task.sleep(for: .seconds(5))
                }
            case .cpu:
                if self?.chipName == nil { self?.chipName = details.chipName() }
            case .memory, .health:
                app.health.refresh()
            case .battery:
                while !Task.isCancelled {
                    let readings = await details.energy()
                    guard let self, !Task.isCancelled else { return }
                    self.energy = readings
                    self.energyLoaded = true
                    try? await Task.sleep(for: .seconds(4))
                }
            case .network:
                while !Task.isCancelled {
                    guard let self else { return }
                    self.locationAccess = details.locationAccess()
                    self.wifi = await Task.detached(priority: .utility) { details.wifi() }.value
                    self.addresses = await Task.detached(priority: .utility) { details.addresses() }.value
                    try? await Task.sleep(for: .seconds(5))
                }
            case .devices:
                app.stats.refreshBluetooth()
                async let usbList = details.usbDevices()
                self?.volumes = details.mountedVolumes()
                let list = await usbList
                self?.usb = list
                self?.usbLoaded = true
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    self?.volumes = details.mountedVolumes()
                }
            }
        }
    }

    /// Ring categories: live volume numbers plus folder sizes from the last Space Map scans.
    private func loadBreakdown(app: AppModel) async {
        guard let volume = app.volume else { return }
        let service = app.env.disk.tree
        let home = app.env.fileSystem.homeDirectory
        let trees = await Task.detached(priority: .utility) {
            [service.cachedTree(root: URL(fileURLWithPath: "/", isDirectory: true)), service.cachedTree(root: home)].compactMap { $0 }
        }.value
        breakdown = DiskBreakdown.make(volume: volume, trees: trees, home: home.path)
    }

    // MARK: Actions

    func eject(_ volume: MountedVolume) {
        guard let app, ejecting == nil else { return }
        ejecting = volume.id
        let details = app.env.details
        Task { [weak self] in
            do {
                try await details.eject(volume)
                self?.show("Ejected \(volume.name).")
            } catch {
                self?.show("Could not eject \(volume.name): \(error.localizedDescription)")
            }
            self?.ejecting = nil
            self?.volumes = details.mountedVolumes()
        }
    }

    func quit(_ process: ProcessEntry) {
        guard let stats = app?.stats else { return }
        confirmQuitPID = nil
        do {
            try stats.terminate(process, force: false)
            show(process.isApp ? "Asked \(process.name) to quit." : "Sent quit to \(process.name).")
        } catch {
            show(error.description)
        }
    }

    func requestLocation() {
        app?.env.details.requestLocationAccess()
    }

    func revealPublicIP() {
        guard let app, !publicIPLoading else { return }
        publicIPLoading = true
        publicIPFailed = false
        let details = app.env.details
        Task { [weak self] in
            let ip = await details.publicIP()
            self?.publicIP = ip
            self?.publicIPFailed = ip == nil
            self?.publicIPLoading = false
        }
    }

    func runSpeedTest() {
        guard let app, speedState != .running else { return }
        speedState = .running
        let details = app.env.details
        Task { [weak self] in
            let result = await details.speedTest()
            guard let self else { return }
            if let result {
                self.lastSpeedTest = result
                self.speedState = .idle
                if let data = try? JSONEncoder().encode(result) { self.defaults.set(data, forKey: Self.speedKey) }
            } else {
                self.speedState = .failed
            }
        }
    }
}
