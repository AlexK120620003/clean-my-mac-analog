import CleanCoreKit
import CleanUI
import SwiftUI

// MARK: - Battery

struct BatteryDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    private var stats: StatsModel { app.stats }

    var body: some View {
        if !stats.batteryChecked {
            PanelScaffold(panel: .battery, title: "Battery", subtitle: "Starting the sampler", back: back) { LoadingRows() }
        } else if let battery = stats.battery {
            PanelScaffold(panel: .battery, title: "Battery", subtitle: subtitle(battery), pill: pill(battery), back: back) {
                hero(battery)
                cards(battery)
                ConsumerList(title: "Top energy users", rows: energyRows)
                Text("Power is the relative number top reports, close to Energy Impact in Activity Monitor. It is not watts.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
        } else {
            PanelScaffold(panel: .battery, title: "Power adapter", subtitle: "No built-in battery", back: back) {
                PanelMessage(symbol: "powerplug", title: "This Mac has no battery",
                             message: "It runs on a power adapter, so there is nothing to report here.",
                             footnote: "The popover shows Power adapter instead of a charge level.")
            }
        }
    }

    private func subtitle(_ b: BatteryStatus) -> String {
        if case let .serviceRecommended(text) = b.condition { return "Built-in battery, \(text.lowercased())" }
        return b.healthPercent.map { "Built-in battery, \($0) % health" } ?? "Built-in battery"
    }

    private func pill(_ b: BatteryStatus) -> PanelPill {
        switch b.state {
        case .charging: PanelPill(text: "Charging", symbol: "bolt.fill", tone: .safe)
        case .pluggedNotCharging: PanelPill(text: "Not charging", symbol: "powerplug", tone: .neutral)
        case .charged: PanelPill(text: "Charged", symbol: "checkmark", tone: .safe)
        case .battery:
            PanelPill(text: b.minutesToEmpty.map { "On battery · \(BatteryStatus.clock($0)) left" } ?? "On battery",
                      symbol: "battery.75percent", tone: b.chargePercent <= 20 ? .caution : .neutral)
        }
    }

    private func hero(_ b: BatteryStatus) -> some View {
        let low = b.chargePercent <= 20 && b.isOnBattery
        return HStack(spacing: 16) {
            RingGauge([RingSegment("charge", value: Double(b.chargePercent), color: low ? Palette.riskCaution : Palette.accent)], total: 100) {
                VStack(spacing: 0) {
                    Text("\(b.chargePercent) %").font(Typo.number(20)).foregroundStyle(Palette.textPrimary)
                    Text("charge").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(width: 124, height: 124)
            .accessibilityLabel("Charge \(b.chargePercent) percent")
            VStack(alignment: .leading, spacing: 7) {
                fact("powerplug", b.statusLine)
                if let cycles = b.cycleCount {
                    fact("arrow.triangle.2.circlepath", b.designCycleCount.map { "\(cycles) of \($0) charge cycles" } ?? "\(cycles) charge cycles")
                }
                if let watts = b.adapterWatts { fact("bolt", "\(watts) W adapter") }
                if b.lowPowerMode { fact("leaf", "Low Power Mode is on") }
                if b.state == .pluggedNotCharging {
                    Text("macOS may be holding the charge to slow battery wear.")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(TightLabelStyle())
            .font(Typo.caption).foregroundStyle(Palette.textSecondary)
            .lineLimit(2)
    }

    @ViewBuilder private func cards(_ b: BatteryStatus) -> some View {
        let health = InfoCard(symbol: "heart", label: "Health", value: b.healthPercent.map { "\($0) %" } ?? "--",
                              text: healthText(b), valueColor: (b.healthPercent ?? 100) < 80 ? Palette.riskReview : Palette.textPrimary)
        if let t = b.temperatureCelsius {
            CardPair {
                health
            } trailing: {
                InfoCard(symbol: "thermometer.medium", label: "Temperature", value: String(format: "%.0f °C", t),
                         text: t < 35 ? "Within the normal range." : t < 45 ? "Warm. Normal under load or while charging."
                             : "Hot. Let it cool down before heavy work.",
                         valueColor: t < 45 ? Palette.textPrimary : Palette.riskCaution)
            }
        } else {
            health
        }
    }

    private func healthText(_ b: BatteryStatus) -> String {
        if case let .serviceRecommended(text) = b.condition { return "macOS says: \(text)." }
        return "Maximum capacity compared to new. Service recommended below 80 %."
    }

    private var energyRows: [ConsumerList.Row] {
        let byPID = Dictionary(stats.processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        return details.energy.prefix(5).map { reading in
            let process = byPID[reading.pid]
            return ConsumerList.Row(process: process, name: process?.name ?? reading.command, value: String(format: "%.1f", reading.power))
        }
    }
}

// MARK: - Network

struct NetworkDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    private var stats: StatsModel { app.stats }

    var body: some View {
        if let snapshot = stats.network {
            if let primary = snapshot.primary {
                connected(snapshot, primary)
            } else {
                PanelScaffold(panel: .network, title: "Network", subtitle: "Not connected", back: back) {
                    PanelMessage(symbol: "wifi.slash", title: "Not connected",
                                 message: "No Wi-Fi or Ethernet link right now, so there is nothing to measure.")
                }
            }
        } else {
            PanelScaffold(panel: .network, title: "Network", subtitle: "Starting the sampler", back: back) { LoadingRows() }
        }
    }

    private func connected(_ n: NetworkSnapshot, _ primary: NetworkInterfaceInfo) -> some View {
        let wifi = primary.kind == .wifi ? details.wifi : nil
        let nameHidden = primary.kind == .wifi && wifi?.ssid == nil && details.locationAccess != .granted
        let model = details
        var showName: (title: String, action: () -> Void)?
        if nameHidden { showName = (title: "Show network name", action: { model.requestLocation() }) }
        return PanelScaffold(panel: .network, title: title(primary, wifi), subtitle: subtitle(primary, wifi),
                             pill: pill(wifi), back: back, headerAction: showName) {
            if nameHidden {
                Text("macOS hides the Wi-Fi name until CleanAnalog has Location Services access. Nothing else uses your location.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CardPair {
                InfoCard(symbol: "arrow.down", label: "Download", value: ByteFormat.rate(n.rates.down),
                         text: "\(ByteFormat.string(Int64(clamping: n.totalReceived))) since the link came up") {
                    Sparkline(stats.down, color: Palette.viz1, min: 0).frame(height: 24).accessibilityHidden(true)
                }
            } trailing: {
                InfoCard(symbol: "arrow.up", label: "Upload", value: ByteFormat.rate(n.rates.up),
                         text: "\(ByteFormat.string(Int64(clamping: n.totalSent))) since the link came up") {
                    Sparkline(stats.up, color: Palette.viz2, min: 0).frame(height: 24).accessibilityHidden(true)
                }
            }
            addresses(primary)
            speedTest
        }
    }

    private func title(_ primary: NetworkInterfaceInfo, _ wifi: WiFiDetails?) -> String {
        if let ssid = wifi?.ssid, !ssid.isEmpty { return ssid }
        return primary.kind == .wifi ? "Wi-Fi" : primary.displayName
    }

    private func subtitle(_ primary: NetworkInterfaceInfo, _ wifi: WiFiDetails?) -> String {
        guard primary.kind == .wifi else { return primary.caption }
        var parts = ["Wi-Fi"]
        if let band = wifi?.band { parts.append(band) }
        if let signal = wifi?.signalTitle { parts.append("\(signal.lowercased()) signal") }
        return parts.joined(separator: ", ")
    }

    private func pill(_ wifi: WiFiDetails?) -> PanelPill? {
        guard let security = wifi?.security else { return nil }
        return security.isWeak
            ? PanelPill(text: security.title, symbol: "lock.open", tone: .caution)
            : PanelPill(text: security.title, symbol: "lock", tone: .safe)
    }

    private func addresses(_ primary: NetworkInterfaceInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Local IP") { mono(details.addresses.localIPv4 ?? primary.ipv4 ?? "--") }
            row("Router") { mono(details.addresses.router ?? "--") }
            row("Public IP") {
                if let ip = details.publicIP {
                    mono(ip)
                } else if details.publicIPLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    if details.publicIPFailed {
                        Text("not available").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                    Button("Show") { details.revealPublicIP() }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            }
            Text("Showing the public IP asks an outside service (ipify.org), so it stays hidden until you ask.")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private func row<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 8) {
            Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 8)
            value()
        }
        .frame(height: 28)
        .bottomHairline()
    }

    private func mono(_ text: String) -> some View {
        Text(text).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
    }

    private var speedTest: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Speed test")
            if details.speedState == .running {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Measuring download and upload…").font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
                        Text("Keep other downloads paused for a clean reading.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
            } else if let result = details.lastSpeedTest {
                HStack(spacing: 8) {
                    figure("\(result.downloadMbps)", "Mbps down")
                    figure("\(result.uploadMbps)", "Mbps up")
                    if let rpm = result.rpm { figure(CountFormat.grouped(rpm), "RPM") }
                }
                if let r = result.responsiveness {
                    Text("\(r.title). \(r.verdict)").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                HStack {
                    Text("Tested \(DurationText.ago(result.testedAt, now: Date()))").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    Spacer()
                    Button("Test again") { details.runSpeedTest() }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            } else {
                Button { details.runSpeedTest() } label: { Label("Test speed", systemImage: "speedometer") }
                    .buttonStyle(CAButtonStyle(.primary, size: .small))
                Text("Uses Apple's built-in networkQuality test. Takes about 15 s.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            if details.speedState == .failed {
                Text("The test did not finish. Check the connection and try again.")
                    .font(Typo.caption).foregroundStyle(Palette.riskReview)
            }
        }
    }

    private func figure(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(Typo.number(17)).foregroundStyle(Palette.textPrimary)
            Text(unit).font(Typo.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Connected Devices

struct DevicesDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    private var bluetooth: [BluetoothDevice] { app.stats.bluetoothDevices.filter(\.isConnected) }
    private var drives: [MountedVolume] { details.volumes.filter { $0.kind != .diskImage } }

    var body: some View {
        PanelScaffold(panel: .devices, title: "Connected Devices", subtitle: subtitle, pill: pill, back: back) {
            section("Bluetooth") {
                if bluetooth.isEmpty {
                    if app.stats.bluetoothLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("Reading devices…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        }
                    } else {
                        EmptyLine(symbol: "dot.radiowaves.left.and.right", text: "No Bluetooth devices connected.")
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(bluetooth) { BluetoothCard(device: $0) }
                    }
                }
            }
            section("External drives") {
                if drives.isEmpty {
                    EmptyLine(symbol: "externaldrive", text: "When connected, external drives will appear here.")
                } else {
                    ForEach(drives) { VolumeRow(volume: $0) }
                }
            }
            section("Other USB devices") {
                if !details.usbLoaded {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("Reading USB devices…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                } else if details.usb.isEmpty {
                    EmptyLine(symbol: "cable.connector", text: "Nothing else is plugged in.")
                } else {
                    ForEach(details.usb.prefix(6)) { device in
                        HStack(spacing: 9) {
                            Image(systemName: "cable.connector").font(.system(size: 12)).foregroundStyle(Palette.textSecondary).frame(width: 18)
                            Text(device.name).font(Typo.callout).foregroundStyle(Palette.textPrimary).lineLimit(1)
                            Spacer(minLength: 6)
                            if let maker = device.manufacturer {
                                Text(maker).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                            }
                        }
                        .frame(height: 26)
                    }
                }
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = ["\(bluetooth.count) Bluetooth"]
        parts.append(drives.count == 1 ? "1 drive" : "\(drives.count) drives")
        if details.usbLoaded { parts.append("\(details.usb.count) USB") }
        return parts.joined(separator: ", ")
    }

    private var pill: PanelPill? {
        let withBattery = bluetooth.filter { $0.lowestBattery != nil }
        if withBattery.contains(where: { ($0.lowestBattery ?? 100) <= 20 }) {
            return PanelPill(text: "Low battery", symbol: "battery.25percent", tone: .caution)
        }
        return withBattery.isEmpty ? nil : PanelPill(text: "\(withBattery.count) with battery", symbol: "battery.75percent", tone: .neutral)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(title)
            content()
        }
    }
}

/// One connected Bluetooth device: type icon, name, battery per part or "No battery data".
struct BluetoothCard: View {
    let device: BluetoothDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Self.symbol(device.kind)).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                Text(device.name).font(Typo.callout).foregroundStyle(Palette.textPrimary).lineLimit(1).truncationMode(.middle)
            }
            Text("Bluetooth · \(device.kind == .other ? "device" : device.kind.rawValue)")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            let cells = batteryCells
            if cells.isEmpty {
                Text("No battery data").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else {
                ForEach(cells, id: \.0) { label, percent in
                    HStack(spacing: 6) {
                        if !label.isEmpty {
                            Text(label).font(Typo.caption2).foregroundStyle(Palette.textTertiary).frame(width: 28, alignment: .leading)
                        }
                        MeterBar(Double(percent) / 100, color: percent <= 20 ? Palette.riskCaution : Palette.viz1, height: 3)
                        Text("\(percent) %").font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
        .accessibilityElement(children: .combine)
    }

    private var batteryCells: [(String, Int)] {
        var cells: [(String, Int)] = []
        if let v = device.batteryMain { cells.append(("", v)) }
        if let v = device.batteryLeft { cells.append(("L", v)) }
        if let v = device.batteryRight { cells.append(("R", v)) }
        if let v = device.batteryCase { cells.append(("Case", v)) }
        return cells
    }

    static func symbol(_ kind: BluetoothDevice.Kind) -> String {
        switch kind {
        case .headphones: "headphones"
        case .keyboard: "keyboard"
        case .mouse: "computermouse"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .gamepad: "gamecontroller"
        case .speaker: "hifispeaker"
        case .phone: "iphone"
        case .watch: "applewatch"
        case .other: "dot.radiowaves.left.and.right"
        }
    }
}

// MARK: - Health

struct HealthDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    private enum Target { case panel(DetailPanel), screen(SidebarItem) }

    /// Every check the score makes, in a fixed order, with where its row leads.
    private typealias Check = (id: String, title: String, symbol: String, needsScan: Bool, target: Target)

    private static let checks: [Check] = [
        ("disk", "Disk space", "internaldrive", false, .panel(.disk)),
        ("memory", "Memory pressure", "memorychip", false, .panel(.memory)),
        ("cpu", "CPU load", "cpu", false, .panel(.cpu)),
        ("junk", "Junk", "sparkles", true, .screen(.junk)),
        ("startup", "Startup items", "power", true, .screen(.startupItems)),
        ("maintenance", "Maintenance", "wrench.and.screwdriver", true, .screen(.maintenance)),
        ("scan", "Smart Scan", "sparkle", true, .screen(.overview)),
    ]

    var body: some View {
        let score = app.health.score
        PanelScaffold(panel: .health, title: "Health score", subtitle: "CleanAnalog's own heuristic", back: back) {
            HStack(spacing: 16) {
                RingGauge([RingSegment("score", value: Double(score.value), color: score.grade.color)], total: 100) {
                    VStack(spacing: 0) {
                        Text("\(score.value)").font(Typo.number(24)).foregroundStyle(Palette.textPrimary)
                        Text("of 100").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(width: 112, height: 112)
                .accessibilityLabel("Health score \(score.value) of 100, \(score.grade.title)")
                VStack(alignment: .leading, spacing: 8) {
                    PanelPill(text: score.grade.title, symbol: score.grade == .good ? "checkmark" : "exclamationmark.circle",
                              tone: score.grade == .good ? .safe : score.grade == .fair ? .review : .caution)
                    Text("Not a number macOS reports. The score starts at 100 and each problem below takes points off.")
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("What takes points off")
                ForEach(Self.checks, id: \.id) { check in
                    checkRow(check, factor: score.factors.first { $0.id == check.id })
                }
            }
        }
    }

    private func checkRow(_ check: Check, factor: HealthScore.Factor?) -> some View {
        let unscanned = check.needsScan && app.smartScan.last == nil
        let status: String = factor?.title ?? (unscanned ? "Not scanned yet" : "OK")
        let points: String = factor.map { "-\($0.penalty)" } ?? (unscanned ? "--" : "0")
        let tint: Color = factor == nil ? (unscanned ? Palette.textTertiary : Palette.riskSafe)
            : (factor!.penalty >= 15 ? Palette.riskCaution : Palette.riskReview)
        return Button {
            switch check.target {
            case let .panel(panel): details.toggle(panel, app: app)
            case let .screen(screen): details.open(screen)
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: check.symbol).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).frame(width: 18)
                Text(check.title).font(Typo.callout).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: 6)
                Image(systemName: factor == nil && !unscanned ? "checkmark" : unscanned ? "minus" : "exclamationmark.circle")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(status).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                Text(points).font(Typo.caption.monospacedDigit()).foregroundStyle(tint).frame(width: 26, alignment: .trailing)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(check.title): \(status)")
    }
}
