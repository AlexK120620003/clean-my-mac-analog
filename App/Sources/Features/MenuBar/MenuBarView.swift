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
        Image(nsImage: MenuBarIcon.image(for: app.settings.appIcon))
            .onReceive(NotificationCenter.default.publisher(for: .openScreenRequest)) { note in
                if let raw = note.userInfo?["screen"] as? String, let item = SidebarItem(rawValue: raw) {
                    app.selection = item
                }
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
    }
}

/// Mockups 1k / 1l: 360 x 520 MenuBarExtra window. WP11: health score, Smart Scan status,
/// real Trash size and the live alert list from `HealthMonitor`. Every metric opens a detail
/// panel ("CA Panel" mockups): a companion window on the left, or in place when there is no room.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    @Environment(\.openWindow) private var openWindow

    private var stats: StatsModel { app.stats }
    private var health: HealthMonitor { app.health }
    private var scan: SmartScanModel { app.smartScan }

    var body: some View {
        ZStack {
            if details.inPlace, details.selected != nil {
                DetailPanelView(back: { details.close() })
                    .transition(.opacity)
            } else {
                popover
            }
        }
        // Each layout is as tall as its content; a detail panel shown in place keeps the full height.
        .frame(width: Metrics.menuBarPopover.width, height: details.inPlace && details.selected != nil ? Metrics.menuBarPopover.height : nil)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Motion.rebuild, value: style)
        .background(Palette.surfaceCard)
        .background(WindowReader { details.popoverWindow = $0 })
        .onAppear {
            stats.start()
            app.refreshSystemState()
            health.refresh()
            health.refreshTrash()
            details.popoverOpened(app: app)
        }
        .onDisappear { details.close() }
        .onExitCommand { details.close() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            // The popover closes when it loses key status; take the companion panel with it.
            if let window = note.object as? NSWindow, window === details.popoverWindow { details.close() }
        }
    }

    private var style: MenuBarStyle { app.settings.menuBarStyle }

    @ViewBuilder private var popover: some View {
        switch style {
        case .classic: classic
        case .tide: tide
        case .tiles: tiles
        case .compact: compact
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
            header

            HStack(spacing: 8) {
                miniChart(.cpu, "CPU", value: Text("\(Int(stats.cpuNow))%"), series: Array(stats.cpu.suffix(18)), color: Palette.accent,
                          range: (0, max(25, stats.cpu.suffix(18).max() ?? 0)))
                miniChart(.memory, "Memory", value: Text(stats.pressure.title).foregroundColor(stats.pressure.color),
                          series: Array(stats.memory.suffix(18)), color: stats.pressure.color, range: (0, 100))
            }
            .padding(.horizontal, 12)

            VStack(spacing: 0) {
                row(.disk, Symbol.disk, app.volume?.name ?? "Disk free") {
                    MeterBar(app.volume?.usedFraction ?? 0).frame(width: 58)
                    Text(ByteFormat.string(availableBytes)).monospacedDigit().frame(width: 64, alignment: .trailing)
                        .help("Available, including space macOS can purge")
                }
                trashRow
                row(.battery, Symbol.battery, stats.battery == nil && stats.batteryChecked ? "Power adapter" : "Battery", divider: true) {
                    batteryValue
                }
                row(.network, Symbol.network, networkName, divider: true) {
                    Label(ByteFormat.rate(stats.downNow * 1e6), systemImage: "arrow.down").labelStyle(TightLabelStyle()).monospacedDigit()
                    Label(ByteFormat.rate(stats.upNow * 1e6), systemImage: "arrow.up").labelStyle(TightLabelStyle()).monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                }
                devicesRow
                scanRow
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            alertsSection
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 10)

            footer
        }
    }

    /// Smart Scan and Open, shared by every layout.
    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                open(.overview)
                scan.start(app: app)
            } label: { Label(scan.isRunning ? "Scanning…" : "Smart Scan", systemImage: Symbol.smartScan) }
            .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
            .disabled(scan.isRunning)
            Button { open(nil) } label: { Text("Open App").lineLimit(1) }
                .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
                .help("Open CleanAnalog")
        }
        .padding(12)
        .topHairline()
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 8) {
            BrandTile(size: 22, style: app.settings.appIcon)
            Text("CleanAnalog").font(Typo.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
            Button { details.toggle(.health, app: app) } label: {
                HStack(spacing: 5) {
                    Circle().fill(health.score.grade.color).frame(width: 7, height: 7)
                    Text("Health \(health.score.value)").font(Typo.captionMedium.monospacedDigit())
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(details.selected == .health ? Palette.accentSoft : Palette.fillTrack, in: Capsule())
                .overlay { if details.selected == .health { Capsule().strokeBorder(Palette.accent, lineWidth: 1.5) } }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(health.score.summary)
            .accessibilityLabel("Health score \(health.score.value), \(health.score.grade.title). Open the Health panel")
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
            Text(batteryState(battery)).font(Typo.caption).foregroundStyle(Palette.textTertiary)
        } else if !stats.batteryChecked {
            Text("…").foregroundStyle(Palette.textTertiary)
        }
    }

    private func batteryState(_ b: BatteryStatus) -> String {
        switch b.state {
        case .battery: "on battery"
        case .charging: "charging"
        case .pluggedNotCharging: "not charging"
        case .charged: "charged"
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

    private func miniChart(_ panel: DetailPanel, _ label: String, value: Text, series: [Double], color: Color,
                           range: (Double, Double)) -> some View {
        let selected = details.selected == panel
        return Button { details.toggle(panel, app: app) } label: {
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
            .background(selected ? Palette.accentSoft : Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.callout).strokeBorder(Palette.accent, lineWidth: 1.5) }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.callout))
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.callout))
        .accessibilityLabel("\(label), open the \(label) panel")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A metric row that opens its detail panel; selected rows get the accent outline.
    private func row<Trailing: View>(_ panel: DetailPanel, _ symbol: String, _ title: String, divider: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        let selected = details.selected == panel
        return Button { details.toggle(panel, app: app) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
                Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                trailing()
                chevron
            }
            .font(Typo.body)
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 4)
            .frame(height: 32)
            .background(selected ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.button).strokeBorder(Palette.accent, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.button))
        .topHairline(divider && !selected ? Palette.separator : .clear)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary)
    }

    /// Trash belongs to the Disk panel; its Empty… button keeps opening the cleanup screen.
    private var trashRow: some View {
        HStack(spacing: 6) {
            Button { details.toggle(.disk, app: app) } label: {
                HStack(spacing: 10) {
                    Image(systemName: Symbol.trash).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
                    Text("Trash").frame(maxWidth: .infinity, alignment: .leading)
                    Text(health.trashBytes.map(ByteFormat.string) ?? "No access")
                        .monospacedDigit().foregroundStyle(Palette.textSecondary)
                        .help(health.trashBytes == nil ? "Reading the Trash needs Full Disk Access" : "")
                }
                .font(Typo.body)
                .foregroundStyle(Palette.textPrimary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Empty…") { open(.junk) }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                .disabled(health.trashBytes == 0)
                .help(health.trashBytes == 0 ? "The Trash is empty" : "Opens System Junk, where emptying asks you to confirm")
        }
        .padding(.horizontal, 4)
        .frame(height: 32)
        .topHairline(Palette.separator)
    }

    /// New tile: up to two connected device names with their battery, and a count.
    private var devicesRow: some View {
        let selected = details.selected == .devices
        let connected = stats.bluetoothDevices.filter(\.isConnected)
        let named = connected.sorted { ($0.lowestBattery != nil ? 0 : 1) < ($1.lowestBattery != nil ? 0 : 1) }.prefix(2)
            .map { d in d.lowestBattery.map { "\(d.name) \($0) %" } ?? d.name }
        let drives = details.volumes.filter { $0.kind != .diskImage }.count
        let count = connected.count + drives
        return Button { details.toggle(.devices, app: app) } label: {
            HStack(spacing: 10) {
                Image(systemName: "cable.connector.horizontal").font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Connected Devices").font(Typo.body).foregroundStyle(Palette.textPrimary)
                    Text(named.isEmpty ? (count == 0 ? "Nothing connected" : "\(drives) drive\(drives == 1 ? "" : "s")") : named.joined(separator: " · "))
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if count > 0 {
                    Text("\(count)").font(Typo.callout.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                }
                chevron
            }
            .padding(.horizontal, 4)
            .frame(height: 40)
            .background(selected ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.button).strokeBorder(Palette.accent, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.button))
        .topHairline(selected ? .clear : Palette.separator)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var networkName: String {
        if let primary = stats.network?.primary {
            if primary.kind == .wifi, let ssid = details.wifi?.ssid, !ssid.isEmpty { return ssid }
            return primary.kind == .wifi ? "Wi-Fi" : primary.displayName
        }
        return stats.network == nil ? "Network" : "Not connected"
    }

    /// Free space plus purgeable, what Finder calls "available".
    private var availableBytes: Int64 {
        guard let volume = app.volume else { return 0 }
        return volume.availableBytes + volume.purgeableBytes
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

// MARK: - Alternative layouts (Settings > General > Menu bar window)

extension MenuBarView {
    /// Tide: a sky-and-waves hero with free space and the health ring, then the usual rows.
    fileprivate var tide: some View {
        VStack(spacing: 0) {
            header
            Button { details.toggle(.disk, app: app) } label: {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.volume?.name ?? "Disk").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        CountUpBytes(availableBytes).font(Typo.number(30)).foregroundStyle(Palette.textPrimary)
                        Text("available").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    healthRing(size: 66, lineWidth: 7, fontSize: 19)
                }
                .padding(.horizontal, 16)
                .frame(height: 112)
                .background(TideBackdrop(showSun: false))
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.cardEdge))
                .contentShape(RoundedRectangle(cornerRadius: Radius.card))
            }
            .buttonStyle(TileButtonStyle(cornerRadius: Radius.card))
            .padding(.horizontal, 12)
            .revealOnAppear(distance: 6)

            HStack(spacing: 8) {
                miniChart(.cpu, "CPU", value: Text("\(Int(stats.cpuNow))%"), series: Array(stats.cpu.suffix(18)), color: Palette.accent,
                          range: (0, max(25, stats.cpu.suffix(18).max() ?? 0)))
                miniChart(.memory, "Memory", value: Text(stats.pressure.title).foregroundColor(stats.pressure.color),
                          series: Array(stats.memory.suffix(18)), color: stats.pressure.color, range: (0, 100))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            VStack(spacing: 0) {
                trashRow
                row(.battery, Symbol.battery, stats.battery == nil && stats.batteryChecked ? "Power adapter" : "Battery", divider: true) {
                    batteryValue
                }
                row(.network, Symbol.network, networkName, divider: true) {
                    Label(ByteFormat.rate(stats.downNow * 1e6), systemImage: "arrow.down").labelStyle(TightLabelStyle()).monospacedDigit()
                }
                devicesRow
                scanRow
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 8)

            footer
        }
    }

    /// Tiles: every metric as a Control Center style tile, two per row.
    fileprivate var tiles: some View {
        VStack(spacing: 0) {
            header
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                tile(.cpu, "cpu", "CPU", "\(Int(stats.cpuNow))%")
                tile(.memory, "memorychip", "Memory", stats.pressure.title, tint: stats.pressure.color)
                tile(.disk, Symbol.disk, app.volume?.name ?? "Disk", ByteFormat.string(availableBytes) + " free")
                tile(.disk, Symbol.trash, "Trash", health.trashBytes.map(ByteFormat.string) ?? "No access")
                tile(.battery, Symbol.battery, "Battery", stats.battery.map { "\($0.chargePercent)%" } ?? (stats.batteryChecked ? "Adapter" : "…"))
                tile(.network, Symbol.network, networkName, "↓ " + ByteFormat.rate(stats.downNow * 1e6))
                tile(.devices, "cable.connector.horizontal", "Devices", devicesSummary)
                scanTile
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)

            if let alert = health.alerts.first {
                alertRow(alert) { open(alert.kind.screen) }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            Color.clear.frame(height: 12)
            footer
        }
    }

    /// Compact: the health ring, one line of status and three numbers.
    fileprivate var compact: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 14) {
                healthRing(size: 58, lineWidth: 6, fontSize: 17)
                VStack(alignment: .leading, spacing: 2) {
                    Text(health.alerts.isEmpty ? "Your Mac is in good shape" : "\(health.alerts.count) thing\(health.alerts.count == 1 ? "" : "s") to look at")
                        .font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
                    Text(scanDetail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            HStack(spacing: 8) {
                chip(.cpu, "CPU", "\(Int(stats.cpuNow))%")
                chip(.memory, "Memory", stats.pressure.title, tint: stats.pressure.color)
                chip(.disk, "Free", ByteFormat.string(availableBytes))
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if let alert = health.alerts.first {
                alertRow(alert) { open(alert.kind.screen) }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            Color.clear.frame(height: 12)
            footer
        }
    }

    // MARK: Pieces

    private func healthRing(size: CGFloat, lineWidth: CGFloat, fontSize: CGFloat) -> some View {
        Button { details.toggle(.health, app: app) } label: {
            ProgressRing(Double(health.score.value) / 100, color: health.score.grade.color, lineWidth: lineWidth) {
                Text("\(health.score.value)").font(Typo.number(fontSize)).foregroundStyle(Palette.textPrimary)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(health.score.summary)
        .accessibilityLabel("Health score \(health.score.value), \(health.score.grade.title). Open the Health panel")
    }

    private var devicesSummary: String {
        let connected = stats.bluetoothDevices.filter(\.isConnected).count
        let drives = details.volumes.filter { $0.kind != .diskImage }.count
        let count = connected + drives
        return count == 0 ? "None" : "\(count) connected"
    }

    private func tile(_ panel: DetailPanel, _ symbol: String, _ title: String, _ value: String, tint: Color = Palette.textPrimary) -> some View {
        let selected = details.selected == panel
        return Button { details.toggle(panel, app: app) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(selected ? Palette.onAccent : Palette.accentText)
                    .frame(width: 30, height: 30)
                    .background(selected ? Palette.accentFill : Palette.accentSoft, in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    Text(value).font(Typo.bodyMedium.monospacedDigit()).foregroundStyle(tint).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout, style: .continuous))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.callout).strokeBorder(Palette.accent, lineWidth: 1.5) }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.callout))
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.callout))
        .accessibilityLabel("\(title), \(value)")
    }

    private var scanTile: some View {
        Button { open(.overview) } label: {
            HStack(spacing: 10) {
                Image(systemName: Symbol.smartScan).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.onAccent)
                    .frame(width: 30, height: 30)
                    .background(Palette.accentFill, in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text("Smart Scan").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Text(scan.isRunning ? "Scanning…" : scan.last.map { $0.attentionCount > 0 ? "\($0.attentionCount) to review" : "All clear" } ?? "Not run yet")
                        .font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: Radius.callout, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.callout))
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.callout))
    }

    private func chip(_ panel: DetailPanel, _ title: String, _ value: String, tint: Color = Palette.textPrimary) -> some View {
        let selected = details.selected == panel
        return Button { details.toggle(panel, app: app) } label: {
            VStack(spacing: 2) {
                Text(value).font(Typo.number(15)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.8)
                Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(selected ? Palette.accentSoft : Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout, style: .continuous))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: Radius.callout).strokeBorder(Palette.accent, lineWidth: 1.5) }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.callout))
        }
        .buttonStyle(TileButtonStyle(cornerRadius: Radius.callout))
        .accessibilityLabel("\(title), \(value)")
    }
}

/// Hover and pressed feedback for popover tiles (the selected state is drawn by the tile).
struct TileButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    configuration.isPressed ? Palette.accentTint : hovering ? Palette.fillTrack : .clear,
                    in: RoundedRectangle(cornerRadius: cornerRadius)
                )
                .onHover { hovering = $0 }
        }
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
