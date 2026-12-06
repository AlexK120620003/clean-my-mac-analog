import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1i / 1j. CPU, memory, disk and processes are live (WP5); battery, network and
/// Bluetooth devices come from WP12.
struct MonitorView: View {
    @Environment(AppModel.self) private var app
    @State private var showDevices = false

    private var stats: StatsModel { app.stats }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Monitor", subtitle: "Live readings from this Mac, sampled once a second.") {
                HStack(spacing: 6) {
                    Circle().fill(Palette.riskSafe).frame(width: 6, height: 6)
                    Text("Live")
                }
                .font(Typo.caption)
                .foregroundStyle(Palette.textTertiary)
            }
            GeometryReader { geo in
                let col = (geo.size.width - 24) / 3
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        cpuCard.frame(width: col * 2 + 12)
                        memoryCard.frame(width: col)
                    }
                    .frame(height: 212)
                    HStack(spacing: 12) {
                        diskCard.frame(width: col)
                        batteryCard.frame(width: col)
                        networkCard.frame(width: col)
                    }
                    .frame(height: 146)
                    // Own view: it only re-renders when the process list changes (every few
                    // seconds), not on every 1 s sample that redraws the cards above.
                    ProcessTable()
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, 24)
        }
        .onAppear {
            stats.start()
            stats.startProcesses()
            stats.refreshBluetooth()
        }
        .onDisappear { stats.stopProcesses() }
        .task {
            // Free space changes slowly; refresh it while the screen is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                app.refreshSystemState()
            }
        }
    }

    private func cardLabel(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(TightLabelStyle()).font(Typo.caption).foregroundStyle(Palette.textSecondary)
    }

    // MARK: CPU

    private var cpuCard: some View {
        HStack(spacing: Space.l) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    cardLabel("CPU", Symbol.cpu)
                    Text("\(Int(stats.cpuNow.rounded()))%").font(Typo.number(24))
                    Text("User \(Int(stats.cpuUserNow.rounded()))% · System \(Int(stats.cpuSystemNow.rounded()))%")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    Spacer(minLength: 0)
                    if let load = stats.loadAverage {
                        Text(String(format: "Load %.2f", load)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                    }
                }
                CPUHistoryChart(total: stats.cpu, system: stats.cpuSystem)
                    .frame(maxHeight: .infinity)
                HStack {
                    Text("60 s ago")
                    Spacer()
                    Text("100% top · 25% steps")
                    Spacer()
                    Text("now")
                }
                .font(.system(size: 11))
                .foregroundStyle(Palette.textTertiary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Per core").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                HStack(alignment: .bottom, spacing: stats.cores.count > 12 ? 2 : 5) {
                    ForEach(Array(stats.cores.enumerated()), id: \.offset) { i, value in
                        let fastest = i < stats.coreIsFastest.count ? stats.coreIsFastest[i] : true
                        VStack(spacing: 4) {
                            GeometryReader { g in
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 4).fill(Palette.fillTrack)
                                    RoundedRectangle(cornerRadius: 4).fill(fastest ? Palette.accent : Palette.viz3)
                                        .frame(height: g.size.height * min(value, 100) / 100)
                                }
                            }
                            if stats.cores.count <= 12 {
                                Text(i < stats.coreLabels.count ? stats.coreLabels[i] : "")
                                    .font(.system(size: 10)).foregroundStyle(Palette.textTertiary).lineLimit(1).fixedSize()
                            }
                        }
                        .help("\(i < stats.coreLabels.count ? stats.coreLabels[i] : "Core"): \(Int(value.rounded()))%")
                    }
                }
                Text(stats.topology.summary).font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            .frame(width: 186)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, Space.m)
        .frame(maxHeight: .infinity)
        .tideSurface(radius: Radius.hero)
    }

    // MARK: Memory

    private var memoryCard: some View {
        let m = stats.memoryBreakdown
        let gb = { (bytes: Int64) in String(format: "%.1f GB", Double(bytes) / 1_073_741_824) }
        return VStack(alignment: .leading, spacing: 6) {
            cardLabel("Memory pressure", Symbol.memory)
            HStack(alignment: .bottom, spacing: 12) {
                PressureGauge(value: stats.pressureGauge)
                    .frame(width: 120, height: 68)
                    .animation(.easeOut(duration: 0.6), value: stats.pressureGauge)
                VStack(alignment: .leading, spacing: 0) {
                    Text(stats.pressure.title).font(.system(size: 20, weight: .medium)).foregroundStyle(stats.pressure.color)
                    Text("\(stats.memoryUsedGB.formatted()) of \(Int(stats.memoryTotalGB)) GB used")
                        .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                }
            }
            SegmentedBar([
                BarSegment("App", value: Double(m.appBytes), color: Palette.viz1),
                BarSegment("Wired", value: Double(m.wiredBytes), color: Palette.viz3),
                BarSegment("Compressed", value: Double(m.compressedBytes), color: Palette.viz2),
                BarSegment("Cached", value: Double(m.cachedBytes), color: Palette.viz4),
            ], total: Double(max(m.totalBytes, 1)), height: 8).padding(.top, 6)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    memoryLegend("App", gb(m.appBytes), Palette.viz1)
                    memoryLegend("Wired", gb(m.wiredBytes), Palette.viz3)
                }
                GridRow {
                    memoryLegend("Compressed", gb(m.compressedBytes), Palette.viz2)
                    memoryLegend("Cached", gb(m.cachedBytes), Palette.viz4)
                }
            }
            if m.swapUsedBytes > 0 {
                Text("Swap used \(gb(m.swapUsedBytes))").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tideSurface(radius: Radius.hero)
    }

    private func memoryLegend(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(value).monospacedDigit().foregroundStyle(Palette.textPrimary).lineLimit(1).fixedSize()
        }
        .font(Typo.caption)
    }

    // MARK: Disk, battery, network

    private var diskCard: some View {
        let v = app.volume
        let total = Double(v?.totalBytes ?? 1)
        return VStack(alignment: .leading, spacing: 6) {
            cardLabel("Disk", Symbol.disk)
            (Text(ByteFormat.string(v?.availableBytes ?? 0)) + Text(" free of \(ByteFormat.string(v?.totalBytes ?? 0))").font(Typo.body).foregroundColor(Palette.textSecondary))
                .font(Typo.number(24))
            SegmentedBar([
                BarSegment("Used", value: Double(v?.usedBytes ?? 0) - Double(v?.purgeableBytes ?? 0), color: Palette.viz1),
                BarSegment("Purgeable", value: Double(v?.purgeableBytes ?? 0), color: Palette.textTertiary, hatched: true),
            ], total: total, height: 8, gap: 0).padding(.top, 4)
            Spacer()
            HStack {
                Text("\(ByteFormat.string(v?.purgeableBytes ?? 0)) purgeable")
                Spacer()
                Text("R \(ByteFormat.rate(stats.disk.read)) · W \(ByteFormat.rate(stats.disk.written))")
            }
            .lineLimit(1)
            .font(Typo.caption.monospacedDigit())
            .foregroundStyle(Palette.textTertiary)
        }
        .monitorCard()
    }

    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                cardLabel("Battery", Symbol.battery)
                Spacer()
                devicesButton
            }
            if let b = stats.battery {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(b.chargePercent)%").font(Typo.number(24))
                    Text(b.statusLine).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
                .help(b.adapterWatts.map { "\($0) W adapter connected" } ?? "")
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        kv("Health", b.healthPercent.map { "\($0)%" } ?? "n/a")
                            .help(capacityHelp(b))
                        kv("Cycles", b.cycleCount.map(String.init) ?? "n/a")
                            .help(b.designCycleCount.map { "Rated for \($0) cycles" } ?? "")
                    }
                    GridRow {
                        kv("Temperature", b.temperatureCelsius.map { String(format: "%.0f °C", $0) } ?? "n/a")
                        HStack {
                            Text("Condition").foregroundStyle(Palette.textSecondary)
                            Spacer(minLength: 4)
                            if b.condition == .normal {
                                Label("Normal", systemImage: "checkmark").labelStyle(TightLabelStyle())
                                    .foregroundStyle(Palette.riskSafe).fixedSize()
                            } else {
                                Label(b.conditionTitle, systemImage: Symbol.riskCaution).labelStyle(TightLabelStyle())
                                    .foregroundStyle(Palette.riskCaution).lineLimit(1)
                            }
                        }
                    }
                }
                .font(Typo.caption)
                .padding(.top, 4)
            } else if stats.batteryChecked {
                Spacer(minLength: 0)
                Text("This Mac has no battery.").font(Typo.body).foregroundStyle(Palette.textTertiary)
                Spacer(minLength: 0)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .monitorCard()
    }

    private func capacityHelp(_ b: BatteryStatus) -> String {
        guard let full = b.fullChargeCapacityMAh, let design = b.designCapacityMAh else { return "" }
        return "Full charge \(CountFormat.grouped(full)) mAh, design \(CountFormat.grouped(design)) mAh"
    }

    private func kv(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(v).foregroundStyle(Palette.textPrimary).lineLimit(1).fixedSize()
        }
    }

    private var devicesButton: some View {
        let connected = stats.bluetoothDevices.filter(\.isConnected)
        let low = connected.contains { ($0.lowestBattery ?? 100) <= 20 }
        return Button {
            showDevices.toggle()
            if showDevices { stats.refreshBluetooth() }
        } label: {
            HStack(spacing: 4) {
                if low { Image(systemName: "battery.25percent").foregroundStyle(Palette.riskCaution) }
                Text(connected.isEmpty ? "Devices" : "\(connected.count) \(connected.count == 1 ? "device" : "devices")")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(Typo.caption)
            .foregroundStyle(Palette.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Bluetooth devices and their batteries")
        .popover(isPresented: $showDevices, arrowEdge: .bottom) {
            BluetoothDevicesPopover(devices: stats.bluetoothDevices, loading: stats.bluetoothLoading) {
                stats.refreshBluetooth()
            }
            // A popover is its own window: without this it follows the system, not the app's theme.
            .preferredColorScheme(app.settings.theme.colorScheme)
        }
    }

    private var networkCard: some View {
        let n = stats.network
        let peak = max(stats.down.max() ?? 0, stats.up.max() ?? 0, 50_000)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                cardLabel("Network", n?.primary?.kind == .ethernet ? "cable.connector.horizontal" : Symbol.network)
                Spacer()
                Text(n.map { $0.primary?.caption ?? "Offline" } ?? "")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    .help(n?.primary?.ipv4.map { "IPv4 \($0)" } ?? "")
            }
            HStack(spacing: Space.m) {
                Label(ByteFormat.rate(n?.rates.down ?? 0), systemImage: "arrow.down").labelStyle(TightLabelStyle())
                    .font(Typo.number(19)).foregroundStyle(Palette.textPrimary)
                Label(ByteFormat.rate(n?.rates.up ?? 0), systemImage: "arrow.up").labelStyle(TightLabelStyle())
                    .font(Typo.number(19)).foregroundStyle(Palette.textPrimary)
            }
            Spacer(minLength: 0)
            ZStack {
                Sparkline(stats.down, color: Palette.accent, fillOpacity: 0, min: 0, max: peak)
                Sparkline(stats.up, color: Palette.textTertiary, fillOpacity: 0, lineWidth: 1.2, min: 0, max: peak, dashed: true)
            }
            .frame(height: 44)
            .help(n.map { "Since the interfaces came up: \(ByteFormat.string(Int64(clamping: $0.totalReceived))) received, \(ByteFormat.string(Int64(clamping: $0.totalSent))) sent. Last 60 s, same scale for both lines." } ?? "")
        }
        .monitorCard()
    }
}

/// Process list of the Monitor screen.
private struct ProcessTable: View {
    @Environment(AppModel.self) private var app
    @State private var hoveredProcess: Int32?
    @State private var forceQuitCandidate: ProcessEntry?

    private var stats: StatsModel { app.stats }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                sortHeader("Process", .name, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                sortHeader("CPU", .cpu, alignment: .trailing).frame(width: 80, alignment: .trailing)
                sortHeader("Memory", .memory, alignment: .trailing).frame(width: 90, alignment: .trailing)
                Text("User").frame(width: 110, alignment: .leading)
                Text(stats.processes.isEmpty ? "" : "\(stats.processes.count) processes")
                    .frame(width: 180, alignment: .trailing)
            }
            .font(Typo.caption2)
            .foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 18)
            .frame(height: 34)
            .bottomHairline()
            if stats.processes.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(stats.processes) { p in processRow(p) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Palette.surfaceCard)
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero))
        .confirmationDialog(
            "Force quit \(forceQuitCandidate?.name ?? "")?",
            isPresented: Binding(get: { forceQuitCandidate != nil }, set: { if !$0 { forceQuitCandidate = nil } }),
            presenting: forceQuitCandidate
        ) { process in
            Button("Force Quit", role: .destructive) { quit(process, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Unsaved changes in this process will be lost.")
        }
    }

    private func sortHeader(_ title: String, _ sort: ProcessSort, alignment: HorizontalAlignment) -> some View {
        Button {
            stats.processSort = sort
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if stats.processSort == sort {
                    Image(systemName: sort == .name ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(stats.processSort == sort ? Palette.textSecondary : Palette.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func processRow(_ p: ProcessEntry) -> some View {
        let hovered = hoveredProcess == p.pid
        let refusal = stats.canTerminate(p)
        return HStack(spacing: 12) {
            HStack(spacing: 9) {
                processIcon(p).frame(width: 18, height: 18)
                Text(p.name).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(p.executablePath ?? p.name)
            Text(p.cpu.map { String(format: "%.1f%%", $0 * 100) } ?? "…")
                .monospacedDigit().frame(width: 80, alignment: .trailing)
            Text(p.memoryBytes.map(ByteFormat.string) ?? "n/a")
                .monospacedDigit().foregroundStyle(Palette.textSecondary).frame(width: 90, alignment: .trailing)
            Text(p.userName).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1).frame(width: 110, alignment: .leading)
            HStack(spacing: 6) {
                Spacer()
                Button("Quit") { quit(p, force: false) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
                Button("Force Quit") { forceQuitCandidate = p }
                    .buttonStyle(CAButtonStyle(.destructive, size: .small))
            }
            .disabled(refusal != nil)
            .help(refusal?.description ?? "")
            .opacity(hovered ? (refusal == nil ? 1 : 0.4) : 0)
            .frame(width: 180)
        }
        .font(Typo.body)
        .padding(.horizontal, 18)
        .frame(height: 36)
        .background(hovered ? Palette.fillTrack : .clear)
        .bottomHairline()
        .onHover { inside in
            if inside { hoveredProcess = p.pid } else if hoveredProcess == p.pid { hoveredProcess = nil }
        }
    }

    @ViewBuilder
    private func processIcon(_ p: ProcessEntry) -> some View {
        if let icon = stats.icon(for: p) {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            Image(systemName: p.isOwnedByCurrentUser ? "terminal" : "gearshape.fill")
                .font(.system(size: 13))
                .foregroundStyle(Palette.textTertiary)
        }
    }

    private func quit(_ p: ProcessEntry, force: Bool) {
        do {
            try stats.terminate(p, force: force)
            app.showToast(force ? "Force quit \(p.name)." : (p.isApp ? "Asked \(p.name) to quit." : "Sent quit to \(p.name)."))
        } catch {
            app.showToast(error.description)
        }
    }
}

/// Paired Bluetooth devices, connected first, with battery levels where the device reports them.
private struct BluetoothDevicesPopover: View {
    let devices: [BluetoothDevice]
    let loading: Bool
    let refresh: () -> Void

    var body: some View {
        let connected = devices.filter(\.isConnected)
        let other = devices.filter { !$0.isConnected }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Bluetooth devices").font(Typo.bodyMedium)
                Spacer()
                if loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(action: refresh) { Image(systemName: Symbol.rescan) }
                        .buttonStyle(.plain).foregroundStyle(Palette.textSecondary).help("Refresh")
                }
            }
            if devices.isEmpty {
                Text(loading ? "Reading devices…" : "No paired devices.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            if !connected.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(connected) { row($0) }
                }
            }
            if !other.isEmpty {
                Text("Not connected").font(Typo.caption2).foregroundStyle(Palette.textTertiary).padding(.top, 2)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(other) { row($0) }
                }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
    }

    private func row(_ d: BluetoothDevice) -> some View {
        HStack(spacing: 9) {
            Image(systemName: Self.symbol(d.kind)).frame(width: 18)
                .foregroundStyle(d.isConnected ? Palette.textSecondary : Palette.textTertiary)
            Text(d.name).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(d.isConnected ? Palette.textPrimary : Palette.textTertiary)
            Spacer(minLength: 8)
            if let summary = d.batterySummary {
                Text(summary).monospacedDigit().lineLimit(1).fixedSize()
                    .foregroundStyle((d.lowestBattery ?? 100) <= 20 ? Palette.riskCaution : Palette.textSecondary)
            } else if d.isConnected {
                Text("no battery data").font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1).fixedSize()
                    .help("This device does not report its battery level to macOS. Its own app may show it.")
            }
        }
        .font(Typo.body)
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

/// Stacked system + user area with the total on top, newest sample at the right edge.
/// Drawn with Canvas: Swift Charts rebuilt ~180 marks every second, which kept the app busy.
private struct CPUHistoryChart: View {
    let total: [Double]
    let system: [Double]

    var body: some View {
        let n = min(total.count, system.count)
        let t = Array(total.suffix(n)), s = Array(system.suffix(n))
        Canvas { ctx, size in
            let slots = CGFloat(StatsModel.historyLength - 1)
            func x(_ i: Int) -> CGFloat { size.width - CGFloat(n - 1 - i) / slots * size.width }
            func y(_ v: Double) -> CGFloat { size.height - CGFloat(min(max(v, 0), 100)) / 100 * size.height }

            for level in [25.0, 50, 75, 100] {
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y(level)))
                grid.addLine(to: CGPoint(x: size.width, y: y(level)))
                ctx.stroke(grid, with: .color(Palette.separator), lineWidth: 1)
            }
            if n >= 2 {
                func area(_ top: (Int) -> Double, _ bottom: (Int) -> Double) -> Path {
                    var p = Path()
                    p.move(to: CGPoint(x: x(0), y: y(top(0))))
                    for i in 1..<n { p.addLine(to: CGPoint(x: x(i), y: y(top(i)))) }
                    for i in stride(from: n - 1, through: 0, by: -1) { p.addLine(to: CGPoint(x: x(i), y: y(bottom(i)))) }
                    p.closeSubpath()
                    return p
                }
                let totals = (0..<n).map { max(t[$0], s[$0]) }
                ctx.fill(area({ totals[$0] }, { s[$0] }), with: .color(Palette.accent.opacity(0.16)))
                ctx.fill(area({ s[$0] }, { _ in 0 }), with: .color(Palette.viz3.opacity(0.5)))
                var line = Path()
                line.move(to: CGPoint(x: x(0), y: y(totals[0])))
                for i in 1..<n { line.addLine(to: CGPoint(x: x(i), y: y(totals[i]))) }
                ctx.stroke(line, with: .color(Palette.accent), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            }
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 0.5))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            ctx.stroke(base, with: .color(Palette.separatorStrong), lineWidth: 1)
        }
    }
}

private extension View {
    func monitorCard() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tideSurface(radius: Radius.hero)
    }
}

extension SystemSnapshot.MemoryPressure {
    /// Same green / yellow / red as the gauge bands.
    var color: Color {
        switch self {
        case .normal: Palette.riskSafe
        case .warning: Palette.riskReview
        case .critical: Palette.riskCaution
        }
    }
}

/// Green / yellow / red half gauge with a needle (0 = left, 1 = right).
struct PressureGauge: View {
    let value: Double

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height - 6)
            let r = min(size.width / 2 - 10, size.height - 12)
            func arc(_ from: Double, _ to: Double, _ color: Color) {
                var p = Path()
                p.addArc(center: center, radius: r, startAngle: .degrees(180 + from * 180), endAngle: .degrees(180 + to * 180), clockwise: false)
                ctx.stroke(p, with: .color(color), lineWidth: 9)
            }
            arc(0, 0.59, Palette.riskSafe)
            arc(0.61, 0.85, Palette.riskReview)
            arc(0.87, 1, Palette.riskCaution)
            let angle = Double.pi * (1 - value)
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: CGPoint(x: center.x + 40 * cos(angle), y: center.y - 40 * sin(angle)))
            ctx.stroke(needle, with: .color(Palette.textPrimary), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)), with: .color(Palette.textPrimary))
        }
    }
}
