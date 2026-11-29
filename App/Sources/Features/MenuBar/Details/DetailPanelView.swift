import CleanCoreKit
import CleanUI
import SwiftUI

/// Root of a detail panel: picks the panel view for the selected metric and cross-fades when
/// the user switches tiles. Used by the companion window and by the in-place fallback
/// (`back` set, the popover shows the panel with a back chevron).
struct DetailPanelView: View {
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    var body: some View {
        ZStack {
            if let panel = details.selected {
                content(panel)
                    .id(panel)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: details.selected)
        .frame(width: Metrics.detailPanel.width, height: Metrics.detailPanel.height)
        .background(Palette.surfaceCard)
        .clipShape(RoundedRectangle(cornerRadius: back == nil ? Radius.hero : 0))
        .overlay {
            if back == nil {
                RoundedRectangle(cornerRadius: Radius.hero).strokeBorder(Palette.separatorStrong, lineWidth: 0.5)
            }
        }
        .onExitCommand { details.close() }
    }

    @ViewBuilder private func content(_ panel: DetailPanel) -> some View {
        switch panel {
        case .disk: DiskDetailView(back: back)
        case .memory: MemoryDetailView(back: back)
        case .cpu: CPUDetailView(back: back)
        case .battery: BatteryDetailView(back: back)
        case .network: NetworkDetailView(back: back)
        case .devices: DevicesDetailView(back: back)
        case .health: HealthDetailView(back: back)
        }
    }
}

// MARK: - Disk

struct DiskDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    var body: some View {
        let volume = app.volume
        PanelScaffold(panel: .disk, title: volume?.name ?? "Startup disk",
                      subtitle: details.drive.map { $0.summary.isEmpty ? "Startup volume" : $0.summary } ?? "Startup volume",
                      pill: smartPill, back: back) {
            if let volume {
                hero(volume)
                cards(volume)
                otherVolumes
            } else {
                PanelMessage(symbol: "internaldrive", title: "The startup volume is not available",
                             message: "macOS did not report its size, so there is nothing to show rather than a guess.")
            }
        }
    }

    private var smartPill: PanelPill? {
        switch details.drive?.smart {
        case .verified?: PanelPill(text: "Verified", symbol: "checkmark", tone: .safe)
        case .failing?: PanelPill(text: "Drive failing", symbol: "exclamationmark.triangle", tone: .caution)
        default: nil
        }
    }

    private static let categoryColors: [Color] = [Palette.viz1, Palette.viz2, Palette.viz3, Palette.accentTint, Palette.textTertiary]

    private func color(_ slice: DiskBreakdown.Slice, index: Int) -> Color {
        switch slice.role {
        case .category: Self.categoryColors[index % Self.categoryColors.count]
        case .other: Palette.viz4
        case .purgeable: Palette.viz2
        case .free: Palette.separatorStrong
        }
    }

    private func hero(_ volume: VolumeUsage) -> some View {
        let breakdown = details.breakdown ?? DiskBreakdown.make(volume: volume, trees: [], home: "")
        let slices = Array(breakdown.slices.enumerated())
        let total = Double(max(breakdown.totalBytes, 1))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 16) {
                RingGauge(slices.filter { $0.element.role != .free }.map { i, s in
                    RingSegment(s.name, value: Double(s.bytes), color: color(s, index: i), faded: s.role == .purgeable)
                }, total: total) {
                    VStack(spacing: 0) {
                        Text(ByteFormat.string(breakdown.availableBytes)).font(Typo.number(17)).foregroundStyle(Palette.textPrimary)
                        Text("available").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        Text("of \(ByteFormat.string(breakdown.totalBytes))").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                }
                .frame(width: 136, height: 136)
                .accessibilityLabel("\(ByteFormat.string(breakdown.availableBytes)) available of \(ByteFormat.string(breakdown.totalBytes))")

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(slices, id: \.element.id) { i, s in
                        LegendRow(color: color(s, index: i), name: s.name, value: ByteFormat.string(s.bytes), faded: s.role == .purgeable)
                    }
                }
            }
            if let measured = breakdown.measuredAt {
                Text("Folder sizes from the Space Map scan, \(DurationText.ago(measured, now: Date())).")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else {
                Button { details.open(.spaceMap) } label: {
                    Text("Scan in Space Map to split used space by folder")
                        .font(Typo.captionMedium).foregroundStyle(Palette.accentText)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func cards(_ volume: VolumeUsage) -> some View {
        CardPair {
            InfoCard(symbol: "arrow.3.trianglepath", label: "Purgeable", value: ByteFormat.string(volume.purgeableBytes),
                     text: "Space macOS can free on its own, mostly local Time Machine snapshots.",
                     action: (title: "Thin snapshots…", run: { details.open(.maintenance) }))
        } trailing: {
            if let trash = app.health.trashBytes {
                InfoCard(symbol: "trash", label: "Trash", value: ByteFormat.string(trash),
                         text: "Files you already deleted. Emptying asks you to confirm first.",
                         action: (title: "Empty…", run: { details.open(.junk) }))
            } else {
                InfoCard(symbol: "lock", label: "Trash", value: "--",
                         text: "Reading the Trash needs Full Disk Access.",
                         action: (title: "Open Settings…", run: { app.openFullDiskAccess() }))
            }
        }
    }

    private var otherVolumes: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("Other volumes")
            if details.volumes.isEmpty {
                EmptyLine(symbol: "externaldrive", text: "No external drives connected.")
            } else {
                ForEach(details.volumes.prefix(5)) { VolumeRow(volume: $0) }
            }
        }
    }
}

// MARK: - Memory

struct MemoryDetailView: View {
    @Environment(AppModel.self) private var app
    let back: (() -> Void)?

    private var stats: StatsModel { app.stats }

    var body: some View {
        PanelScaffold(panel: .memory, title: "Memory", subtitle: subtitle, pill: stats.snapshot == nil ? nil : pressurePill, back: back) {
            if stats.snapshot == nil {
                LoadingRows()
            } else {
                hero
                CardPair {
                    InfoCard(symbol: "gauge.with.dots.needle.33percent", label: "Pressure",
                             value: "\(Int((stats.pressureGauge * 100).rounded())) %", text: pressureText) {
                        Sparkline(stats.memory, color: stats.pressure.color, min: 0, max: 100).frame(height: 22)
                            .accessibilityHidden(true)
                    }
                } trailing: {
                    InfoCard(symbol: "arrow.up.arrow.down", label: "Swap", value: ByteFormat.string(stats.memoryBreakdown.swapUsedBytes),
                             text: "Memory temporarily written to disk. Small numbers are normal.")
                }
                ConsumerList(title: "Top consumers", rows: topRows)
                Text("macOS manages memory well on its own. Quitting heavy apps is the only real fix.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private var subtitle: String {
        #if arch(arm64)
        "\(Int(stats.memoryTotalGB)) GB unified memory"
        #else
        "\(Int(stats.memoryTotalGB)) GB memory"
        #endif
    }

    private var pressurePill: PanelPill {
        switch stats.pressure {
        case .normal: PanelPill(text: "Normal", symbol: "checkmark", tone: .safe)
        case .warning: PanelPill(text: "Elevated", symbol: "exclamationmark.circle", tone: .review)
        case .critical: PanelPill(text: "High", symbol: "exclamationmark.triangle", tone: .caution)
        }
    }

    private var pressureText: String {
        switch stats.pressure {
        case .normal: "Last 60 s of memory use. Your Mac has room for more apps."
        case .warning: "macOS is compressing memory to keep up. Quitting a heavy app helps."
        case .critical: "Apps are being slowed down. Quit something you are not using."
        }
    }

    private var hero: some View {
        let m = stats.memoryBreakdown
        let total = Double(max(m.totalBytes, 1))
        let free = max(0, m.totalBytes - m.usedBytes - m.cachedBytes)
        let parts: [(String, Int64, Color)] = [
            ("App memory", m.appBytes, Palette.viz1), ("Wired", m.wiredBytes, Palette.viz3),
            ("Compressed", m.compressedBytes, Palette.viz2), ("Cached files", m.cachedBytes, Palette.viz4),
        ]
        return HStack(spacing: 16) {
            RingGauge(parts.map { RingSegment($0.0, value: Double($0.1), color: $0.2) }, total: total) {
                VStack(spacing: 0) {
                    Text(ByteFormat.memory(m.usedBytes)).font(Typo.number(17)).foregroundStyle(Palette.textPrimary)
                    Text("used").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Text("of \(Int(stats.memoryTotalGB)) GB").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            .frame(width: 136, height: 136)
            .accessibilityLabel("\(ByteFormat.memory(m.usedBytes)) used of \(Int(stats.memoryTotalGB)) GB")
            VStack(alignment: .leading, spacing: 5) {
                ForEach(parts, id: \.0) { LegendRow(color: $0.2, name: $0.0, value: ByteFormat.memory($0.1)) }
                LegendRow(color: Palette.separatorStrong, name: "Free", value: ByteFormat.memory(free))
            }
        }
    }

    private var topRows: [ConsumerList.Row] {
        stats.processes
            .filter { ($0.memoryBytes ?? 0) > 0 }
            .sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
            .prefix(5)
            .map { ConsumerList.Row(process: $0, name: $0.name, value: ByteFormat.memory($0.memoryBytes ?? 0)) }
    }
}

extension ByteFormat {
    /// Binary gigabytes like Activity Monitor (64 GB of RAM reads 64, not 68.7).
    static func memory(_ bytes: Int64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        if gib >= 1 { return String(format: "%.1f GB", gib) }
        return "\(Int((Double(bytes) / 1_048_576).rounded())) MB"
    }
}

/// "Top consumers" section with up to five rows.
struct ConsumerList: View {
    struct Row: Identifiable {
        let process: ProcessEntry?
        let name: String
        let value: String
        var id: String { process.map { "\($0.pid)" } ?? name }
    }

    let title: String
    let rows: [Row]
    var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SectionLabel(title)
            if rows.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Reading processes…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(rows) { ConsumerRow(process: $0.process, name: $0.name, value: $0.value) }
            }
        }
    }
}

// MARK: - CPU

struct CPUDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let back: (() -> Void)?

    private var stats: StatsModel { app.stats }

    var body: some View {
        PanelScaffold(panel: .cpu, title: details.chipName ?? "Processor", subtitle: subtitle,
                      pill: stats.snapshot == nil ? nil : PanelPill(text: "\(Int(stats.cpuNow.rounded())) % load", symbol: "cpu", tone: .neutral),
                      back: back) {
            if stats.snapshot == nil {
                LoadingRows()
            } else {
                hero
                clusters
                CardPair {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    InfoCard(symbol: "clock.arrow.circlepath", label: "Uptime", value: DurationText.short(uptime),
                             text: uptime > 7 * 86_400 ? "Restarting once a week or two keeps things fresh." : "Time since the last restart.")
                } trailing: {
                    let load = stats.snapshot?.loadAverage ?? []
                    InfoCard(symbol: "chart.line.uptrend.xyaxis", label: "Load average",
                             value: load.first.map { String(format: "%.1f", $0) } ?? "--",
                             text: load.count == 3 ? String(format: "1 / 5 / 15 min: %.1f / %.1f / %.1f", load[0], load[1], load[2])
                                 : "Processes waiting for a core, averaged.")
                }
                ConsumerList(title: "Top consumers", rows: topRows)
                Text("CleanAnalog does not read the CPU temperature, so there is no made-up number here.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private var subtitle: String {
        let t = stats.topology
        return t.clusters.count > 1 ? "\(t.coreCount) cores: \(t.summary)" : t.summary
    }

    private var hero: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 3) {
                CPUAreaChart(total: stats.cpu, system: stats.cpuSystem)
                    .frame(height: 100)
                    .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.row))
                    .accessibilityHidden(true)
                HStack {
                    Text("60 s ago")
                    Spacer()
                    Text("now")
                }
                .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
            }
            VStack(alignment: .leading, spacing: 8) {
                value(stats.cpuUserNow, "User", Palette.viz1)
                value(stats.cpuSystemNow, "System", Palette.viz2)
                value(max(0, 100 - stats.cpuNow), "Idle", Palette.separatorStrong)
            }
            .frame(width: 82, alignment: .leading)
        }
    }

    private func value(_ percent: Double, _ label: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(String(format: "%.1f %%", percent)).font(Typo.number(14)).foregroundStyle(Palette.textPrimary)
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
                Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Average load per cluster; `stats.cores` is in display order, fastest cluster first.
    private var clusters: some View {
        let t = stats.topology
        var start = 0
        let rows: [(String, Double)] = t.clusters.map { cluster in
            let slice = stats.cores.dropFirst(start).prefix(cluster.cores)
            start += cluster.cores
            let average = slice.isEmpty ? 0 : slice.reduce(0, +) / Double(slice.count)
            let name = cluster.name.isEmpty ? "All cores" : "\(cluster.name) cores"
            return ("\(name) (\(cluster.cores))", average)
        }
        return VStack(spacing: 6) {
            ForEach(rows, id: \.0) { name, load in
                HStack(spacing: 10) {
                    Text(name).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 150, alignment: .leading)
                    MeterBar(load / 100, color: Palette.viz1, height: 4)
                    Text("\(Int(load.rounded())) %").font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textPrimary)
                        .frame(width: 36, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var topRows: [ConsumerList.Row] {
        stats.processes
            .filter { ($0.cpu ?? 0) > 0.001 }
            .sorted { ($0.cpu ?? 0) > ($1.cpu ?? 0) }
            .prefix(5)
            .map { ConsumerList.Row(process: $0, name: $0.name, value: String(format: "%.1f %%", ($0.cpu ?? 0) * 100)) }
    }
}

/// System load stacked under user load for the last minute, newest sample on the right.
struct CPUAreaChart: View {
    let total: [Double]
    let system: [Double]

    var body: some View {
        let n = min(total.count, system.count)
        let t = Array(total.suffix(n)), s = Array(system.suffix(n))
        Canvas { ctx, size in
            guard n > 1 else { return }
            let slots = CGFloat(max(StatsModel.historyLength - 1, 1))
            let peak = max(25, (t.max() ?? 0) * 1.15)
            func x(_ i: Int) -> CGFloat { size.width - CGFloat(n - 1 - i) / slots * size.width }
            func y(_ v: Double) -> CGFloat { size.height - CGFloat(min(max(v, 0), peak) / peak) * (size.height - 4) }
            func area(_ values: [Double]) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: x(0), y: size.height))
                for i in 0..<n { p.addLine(to: CGPoint(x: x(i), y: y(values[i]))) }
                p.addLine(to: CGPoint(x: x(n - 1), y: size.height))
                p.closeSubpath()
                return p
            }
            ctx.fill(area(t), with: .color(Palette.viz1.opacity(0.35)))
            ctx.fill(area(s), with: .color(Palette.viz2.opacity(0.55)))
            var line = Path()
            for i in 0..<n {
                let point = CGPoint(x: x(i), y: y(t[i]))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            ctx.stroke(line, with: .color(Palette.viz1), lineWidth: 1.5)
        }
    }
}
