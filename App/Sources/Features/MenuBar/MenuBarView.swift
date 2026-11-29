import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1k / 1l: 360 x 480 MenuBarExtra window.
struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    private var stats: StatsModel { app.stats }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconTile("sparkles", size: 22)
                Text("CleanAnalog").font(Typo.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                Button { open(.settings) } label: {
                    Image(systemName: Symbol.settings).font(.system(size: 14)).foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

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
                    Text("2.3 GB").monospacedDigit().foregroundStyle(Palette.textSecondary)
                    Button("Empty…") { open(.junk) }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
                row(Symbol.battery, "Battery", divider: true) {
                    Text("\(stats.batteryPercent)%").monospacedDigit()
                    Text("health \(stats.batteryHealth)%").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                row(Symbol.network, "Network", divider: true) {
                    Label(ByteFormat.rate(stats.downNow * 1e6), systemImage: "arrow.down").labelStyle(TightLabelStyle()).monospacedDigit()
                    Label(ByteFormat.rate(stats.upNow * 1e6), systemImage: "arrow.up").labelStyle(TightLabelStyle()).monospacedDigit()
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            VStack(alignment: .leading, spacing: 6) {
                SectionLabel("Alerts").padding(.horizontal, 4)
                alert(Symbol.startupItems, "New startup item added", "com.example.updater, unsigned · 2 h ago", tint: Palette.riskReview, background: Palette.riskReviewSoft) { open(.startupItems) }
                alert("shippingbox", "Docker data grew 6 GB this week", "Now 18 GB in Containers", tint: Palette.textSecondary, background: Palette.fillTrack) { open(.spaceMap) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .frame(maxHeight: .infinity, alignment: .top)

            HStack(spacing: 8) {
                Button {
                    open(.overview)
                    app.junk.startScan(settings: app.settings)
                } label: { Label("Smart Scan", systemImage: Symbol.smartScan) }
                .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
                Button("Open CleanAnalog") { open(nil) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
            }
            .padding(12)
            .topHairline()
        }
        .frame(width: Metrics.menuBarPopover.width, height: Metrics.menuBarPopover.height)
        .background(Palette.surfaceCard)
        .onAppear { stats.start() }
    }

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
            Sparkline(series, color: color, min: range.0, max: range.1).frame(height: 32)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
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
        .frame(height: 34)
        .topHairline(divider ? Palette.separator : .clear)
    }

    private func alert(_ symbol: String, _ title: String, _ detail: String, tint: Color, background: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(tint).frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
                    Text(detail).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(background, in: RoundedRectangle(cornerRadius: Radius.callout))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
