import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1i / 1j. Readings are simulated by MockStatsModel until WP5.
struct MonitorView: View {
    @Environment(AppModel.self) private var app
    @State private var hoveredProcess: UUID?

    private var stats: MockStatsModel { app.stats }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Monitor", subtitle: "Live readings from this Mac, sampled once a second.") {
                SampleDataTag()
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
                    processTable
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, 24)
        }
        .onAppear { stats.start() }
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
                    Text("\(Int(stats.cpuNow))%").font(Typo.number(24))
                    Text("User \(Int(stats.cpuNow - stats.cpuSystemNow))% · System \(Int(stats.cpuSystemNow))%")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                ZStack {
                    VStack(spacing: 0) {
                        ForEach(0..<4) { i in
                            Spacer()
                            Rectangle().fill(i == 3 ? Palette.separatorStrong : Palette.separator).frame(height: 1)
                        }
                    }
                    Sparkline(stats.cpuSystem, color: Palette.viz3, fillOpacity: 0.5, lineWidth: 0, min: 0, max: 100)
                    Sparkline(stats.cpu, color: Palette.accent, fillOpacity: 0.16, lineWidth: 1.6, min: 0, max: 100)
                }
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
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(stats.cores.enumerated()), id: \.offset) { i, value in
                        VStack(spacing: 4) {
                            GeometryReader { g in
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 4).fill(Palette.fillTrack)
                                    RoundedRectangle(cornerRadius: 4).fill(i < 4 ? Palette.accent : Palette.viz3)
                                        .frame(height: g.size.height * value / 100)
                                }
                            }
                            Text(i < 4 ? "P\(i + 1)" : "E\(i - 3)").font(.system(size: 10)).foregroundStyle(Palette.textTertiary)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.4), value: stats.cores)
                Text("4 performance, 6 efficiency").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            .frame(width: 186)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, Space.m)
        .frame(maxHeight: .infinity)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.hero))
    }

    // MARK: Memory

    private var memoryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            cardLabel("Memory pressure", Symbol.memory)
            HStack(alignment: .bottom, spacing: 12) {
                PressureGauge(value: 0.32).frame(width: 120, height: 68)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Normal").font(.system(size: 20, weight: .medium))
                    Text("\(stats.memoryUsedGB.formatted()) of \(Int(stats.memoryTotalGB)) GB used").font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                }
            }
            SegmentedBar([
                BarSegment("App", value: 7.1, color: Palette.viz1), BarSegment("Wired", value: 2.6, color: Palette.viz3),
                BarSegment("Compressed", value: 1.3, color: Palette.viz2), BarSegment("Cached", value: 1.4, color: Palette.viz4),
            ], total: 16, height: 8).padding(.top, 6)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    memoryLegend("App", "7.1 GB", Palette.viz1)
                    memoryLegend("Wired", "2.6 GB", Palette.viz3)
                }
                GridRow {
                    memoryLegend("Compressed", "1.3 GB", Palette.viz2)
                    memoryLegend("Cached", "1.4 GB", Palette.viz4)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.hero))
    }

    private func memoryLegend(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(value).foregroundStyle(Palette.textPrimary).lineLimit(1).fixedSize()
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
                Text("R 12 MB/s · W 3 MB/s")
            }
            .lineLimit(1)
            .font(Typo.caption.monospacedDigit())
            .foregroundStyle(Palette.textTertiary)
        }
        .monitorCard()
    }

    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            cardLabel("Battery", Symbol.battery)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(stats.batteryPercent)%").font(Typo.number(24))
                Text("On battery · 5:40 left").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { kv("Health", "\(stats.batteryHealth)%"); kv("Cycles", "\(stats.batteryCycles)") }
                GridRow {
                    kv("Temperature", "31 °C")
                    HStack {
                        Text("Condition").foregroundStyle(Palette.textSecondary)
                        Spacer(minLength: 4)
                        Label("Normal", systemImage: "checkmark").labelStyle(TightLabelStyle()).foregroundStyle(Palette.riskSafe).fixedSize()
                    }
                }
            }
            .font(Typo.caption)
            .padding(.top, 4)
        }
        .monitorCard()
    }

    private func kv(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            Text(v).foregroundStyle(Palette.textPrimary).lineLimit(1).fixedSize()
        }
    }

    private var networkCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                cardLabel("Network", Symbol.network)
                Spacer()
                Text("Wi-Fi · en0").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            HStack(spacing: Space.m) {
                Label(ByteFormat.rate(stats.downNow * 1e6), systemImage: "arrow.down").labelStyle(TightLabelStyle())
                    .font(Typo.number(19)).foregroundStyle(Palette.textPrimary)
                Label(ByteFormat.rate(stats.upNow * 1e6), systemImage: "arrow.up").labelStyle(TightLabelStyle())
                    .font(Typo.number(19)).foregroundStyle(Palette.textPrimary)
            }
            Spacer(minLength: 0)
            ZStack {
                Sparkline(stats.down, color: Palette.accent, fillOpacity: 0, min: 0, max: 5)
                Sparkline(stats.up.map { $0 * 6 }, color: Palette.textTertiary, fillOpacity: 0, lineWidth: 1.2, min: 0, max: 5, dashed: true)
            }
            .frame(height: 44)
        }
        .monitorCard()
    }

    // MARK: Processes

    private var processTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 3) { Text("CPU"); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                    .foregroundStyle(Palette.textSecondary).frame(width: 80, alignment: .trailing)
                Text("Memory").frame(width: 90, alignment: .trailing)
                Text("User").frame(width: 110, alignment: .leading)
                Color.clear.frame(width: 180)
            }
            .font(Typo.caption2)
            .foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 18)
            .frame(height: 34)
            .bottomHairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(SampleData.processes) { p in
                        let hovered = hoveredProcess == p.id
                        HStack(spacing: 12) {
                            HStack(spacing: 9) {
                                Image(systemName: p.symbol).font(.system(size: 15)).foregroundStyle(p.isOwn ? Palette.viz1 : Palette.textTertiary).frame(width: 18)
                                Text(p.name).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "%.1f%%", p.cpu)).monospacedDigit().frame(width: 80, alignment: .trailing)
                            Text(ByteFormat.string(p.memory)).monospacedDigit().foregroundStyle(Palette.textSecondary).frame(width: 90, alignment: .trailing)
                            Text(p.user).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(width: 110, alignment: .leading)
                            HStack(spacing: 6) {
                                Spacer()
                                Button("Quit") { app.showToast("Sample data: quitting processes arrives with WP5.") }
                                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
                                Button("Force Quit") { app.showToast("Sample data: quitting processes arrives with WP5.") }
                                    .buttonStyle(CAButtonStyle(.destructive, size: .small))
                            }
                            .disabled(!p.isOwn)
                            .opacity(hovered ? 1 : 0)
                            .frame(width: 180)
                        }
                        .font(Typo.body)
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(hovered ? Palette.fillTrack : .clear)
                        .bottomHairline()
                        .onHover { inside in hoveredProcess = inside ? p.id : nil }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(Palette.surfaceCard)
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero))
    }
}

private extension View {
    func monitorCard() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.hero))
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
