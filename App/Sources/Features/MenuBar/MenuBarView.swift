import CleanCoreKit
import CleanUI
import SwiftUI

extension Notification.Name {
    /// Posted when a CleanAnalog notification is clicked; userInfo["screen"] is a SidebarItem raw value.
    static let openScreenRequest = Notification.Name("CleanAnalog.openScreenRequest")
}

/// Status item label. Besides the icon it hosts the handler that opens the main window from a
/// clicked notification, because this view lives as long as the menu bar icon and can use
/// `openWindow` even when the main window is closed.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image)
            .onReceive(NotificationCenter.default.publisher(for: .openScreenRequest)) { note in
                if let raw = note.userInfo?["screen"] as? String, let item = SidebarItem(rawValue: raw) {
                    app.selection = item
                }
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

/// Mockups 1k / 1l: 360 x 480 MenuBarExtra window. WP11: health score, Smart Scan status,
/// real Trash size and the live alert list from `HealthMonitor`.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    private var stats: StatsModel { app.stats }
    private var health: HealthMonitor { app.health }
    private var scan: SmartScanModel { app.smartScan }

    var body: some View {
        VStack(spacing: 0) {
            header

            HStack(spacing: 8) {
                miniChart("CPU", value: Text("\(Int(stats.cpuNow))%"), series: Array(stats.cpu.suffix(18)), color: Palette.accent,
                          range: (0, max(25, stats.cpu.suffix(18).max() ?? 0)))
                miniChart("Memory", value: Text(stats.pressure.title).foregroundColor(stats.pressure.color),
                          series: Array(stats.memory.suffix(18)), color: stats.pressure.color, range: (0, 100))
            }
            .padding(.horizontal, 12)

            VStack(spacing: 0) {
                row(Symbol.disk, "Disk free") {
                    MeterBar(app.volume?.usedFraction ?? 0).frame(width: 70)
                    Text(ByteFormat.string(app.volume?.availableBytes ?? 0)).monospacedDigit().frame(width: 56, alignment: .trailing)
                }
                row(Symbol.trash, "Trash", divider: true) {
                    Text(health.trashBytes.map(ByteFormat.string) ?? "No access")
                        .monospacedDigit().foregroundStyle(Palette.textSecondary)
                        .help(health.trashBytes == nil ? "Reading the Trash needs Full Disk Access" : "")
                    Button("Empty…") { open(.junk) }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
                row(Symbol.battery, "Battery", divider: true) { batteryValue }
                row(Symbol.network, "Network", divider: true) {
                    Label(ByteFormat.rate(stats.downNow * 1e6), systemImage: "arrow.down").labelStyle(TightLabelStyle()).monospacedDigit()
                    Label(ByteFormat.rate(stats.upNow * 1e6), systemImage: "arrow.up").labelStyle(TightLabelStyle()).monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                }
                scanRow
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            alertsSection
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .frame(maxHeight: .infinity, alignment: .top)

            HStack(spacing: 8) {
                Button {
                    open(.overview)
                    scan.start(app: app)
                } label: { Label(scan.isRunning ? "Scanning…" : "Smart Scan", systemImage: Symbol.smartScan) }
                .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
                .disabled(scan.isRunning)
                Button("Open CleanAnalog") { open(nil) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
            }
            .padding(12)
            .topHairline()
        }
        .frame(width: Metrics.menuBarPopover.width, height: Metrics.menuBarPopover.height)
        .background(Palette.surfaceCard)
        .onAppear {
            stats.start()
            app.refreshSystemState()
            health.refresh()
            health.refreshTrash()
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 8) {
            IconTile("sparkles", size: 22)
            Text("CleanAnalog").font(Typo.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                Circle().fill(health.score.grade.color).frame(width: 7, height: 7)
                Text("Health \(health.score.value)").font(Typo.captionMedium.monospacedDigit())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Palette.fillTrack, in: Capsule())
            .help(health.score.summary)
            .accessibilityLabel("Health score \(health.score.value), \(health.score.grade.title). \(health.score.summary)")
            Button { open(.settings) } label: {
                Image(systemName: Symbol.settings).font(.system(size: 14)).foregroundStyle(Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    @ViewBuilder private var batteryValue: some View {
        if let battery = stats.battery {
            Text("\(battery.chargePercent)%").monospacedDigit()
            Text("health \(stats.batteryHealth)%").font(Typo.caption).foregroundStyle(Palette.textTertiary)
        } else {
            Text(stats.batteryChecked ? "No battery" : "…").foregroundStyle(Palette.textTertiary)
        }
    }

    /// Smart Scan status: progress while running, otherwise the last result and its age.
    private var scanRow: some View {
        Button { open(.overview) } label: {
            HStack(spacing: 10) {
                Image(systemName: Symbol.smartScan).font(.system(size: 14)).foregroundStyle(Palette.accent).frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Smart Scan").font(Typo.body).foregroundStyle(Palette.textPrimary)
                    Text(scanDetail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if scan.isRunning {
                    ProgressView(value: scan.progress.fraction).progressViewStyle(.linear).frame(width: 56).tint(Palette.accent)
                } else if let last = scan.last, last.attentionCount > 0 {
                    Text("\(last.attentionCount)")
                        .font(Typo.caption2.monospacedDigit()).foregroundStyle(Palette.accentText)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Palette.accentSoft, in: Capsule())
                        .help("\(last.attentionCount) areas need attention")
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 4)
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .topHairline(Palette.separator)
    }

    private var scanDetail: String {
        if scan.isRunning {
            let done = SmartScanArea.allCases.filter { scan.status(of: $0).isFinished }.count
            return "Scanning, \(done) of \(SmartScanArea.allCases.count) areas"
        }
        guard let last = scan.last else { return "Not run yet" }
        return last.headline + " · " + DurationText.ago(last.finishedAt, now: Date())
    }

    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel("Alerts")
                Spacer()
                if health.alerts.count > 2 {
                    Text("+\(health.alerts.count - 2) more").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(.horizontal, 4)
            if health.alerts.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: Symbol.checkCircle).font(.system(size: 14)).foregroundStyle(Palette.riskSafe).frame(width: 18)
                    Text("All good. Nothing needs your attention.").font(Typo.body).foregroundStyle(Palette.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
            }
            ForEach(health.alerts.prefix(2)) { alert in
                alertRow(alert) { open(alert.kind.screen) }
            }
        }
    }

    // MARK: Helpers

    private func open(_ item: SidebarItem?) {
        if let item { app.selection = item }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func miniChart(_ label: String, value: Text, series: [Double], color: Color, range: (Double, Double)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                Spacer()
                value.font(Typo.bodyMedium.monospacedDigit())
            }
            Sparkline(series, color: color, min: range.0, max: range.1).frame(height: 30)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
    }

    private func row<Trailing: View>(_ symbol: String, _ title: String, divider: Bool = false, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .font(Typo.body)
        .padding(.horizontal, 4)
        .frame(height: 32)
        .topHairline(divider ? Palette.separator : .clear)
    }

    private func alertRow(_ alert: HealthAlert, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: alert.kind.symbol).font(.system(size: 14)).foregroundStyle(alert.severity.tint).frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(alert.title).font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(alert.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(alert.severity.background, in: RoundedRectangle(cornerRadius: Radius.callout))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension HealthScore.Grade {
    var color: Color {
        switch self {
        case .good: Palette.riskSafe
        case .fair: Palette.riskReview
        case .poor: Palette.riskCaution
        }
    }
}

extension HealthAlert.Severity {
    var tint: Color {
        switch self {
        case .critical: Palette.riskCaution
        case .warning: Palette.riskReview
        case .info: Palette.textSecondary
        }
    }

    var background: Color {
        switch self {
        case .critical: Palette.riskCautionSoft
        case .warning: Palette.riskReviewSoft
        case .info: Palette.fillTrack
        }
    }
}
