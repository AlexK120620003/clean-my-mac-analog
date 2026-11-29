import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1b (after Smart Scan) and 1c (scanning).
struct OverviewView: View {
    @Environment(AppModel.self) private var app

    private var junk: JunkModel { app.junk }
    private var isScanning: Bool { if case .scanning = junk.phase { true } else { false } }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Overview", subtitle: "Disk usage, findings from the last scan, and live health.", meta: meta) {
                if isScanning {
                    Button("Cancel") { junk.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
                } else if junk.result == nil {
                    Button { junk.startScan(settings: app.settings) } label: { Label("Smart Scan", systemImage: Symbol.smartScan) }
                        .buttonStyle(CAButtonStyle(.primary))
                } else {
                    Button { junk.startScan(settings: app.settings) } label: { Label("Rescan", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                }
            }
            HStack(alignment: .top, spacing: Space.l) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        DiskHero(volume: app.volume, junkBytes: junk.result?.totalBytes, scanning: isScanning, demo: app.env.isDemo)
                        if isScanning {
                            smartScanProgress
                        } else if junk.result != nil {
                            findings
                        } else {
                            startCard
                        }
                    }
                }
                .scrollIndicators(.never)
                healthStrip.frame(width: 236)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.gutter)
        }
        .onAppear { app.stats.start() }
    }

    private var meta: String {
        if isScanning { return "Started \(Date().formatted(date: .omitted, time: .shortened))" }
        guard let finished = junk.result?.finishedAt else { return "Not scanned yet" }
        return "Last scan " + finished.formatted(.relative(presentation: .named))
    }

    // MARK: Before the first scan

    private var startCard: some View {
        HStack(spacing: Space.m) {
            IconTile(Symbol.smartScan, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("Run a Smart Scan").font(Typo.headline)
                Text("Looks for junk, large files, startup items, updates and maintenance in one pass. Nothing changes until you review it.")
                    .font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { junk.startScan(settings: app.settings) } label: { Label("Smart Scan", systemImage: Symbol.smartScan) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
        }
        .card(radius: Radius.hero, padding: 22)
    }

    // MARK: Scanning (1c)

    private var smartScanProgress: some View {
        let progress: ScanProgress? = { if case let .scanning(p) = junk.phase { return p } else { return nil } }()
        let areas = ["User caches", "System caches", "Logs", "Developer caches", "Large & old files", "Startup items", "App updates", "Maintenance"]
        let done = Int((progress?.fraction ?? 0) * Double(areas.count))
        return ScanProgressPanel(title: "Smart Scan in progress", progress: progress) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)], alignment: .leading, spacing: 10) {
                ForEach(Array(areas.enumerated()), id: \.offset) { index, area in
                    ScanStepRow(area, state: index < done ? .done : index == done ? .running : .pending, note: index < done ? "done" : "")
                }
            }
        }
    }

    // MARK: Results (1b)

    private var findings: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Found in the last scan").font(Typo.headline)
                Text("Nothing changes until you review it.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                let total = junk.result?.totalBytes ?? 0
                FindingCard(symbol: Symbol.junk, title: "System Junk", value: ByteFormat.string(junk.safeBytes),
                            detail: "Safe to clean. \(ByteFormat.string(total)) found in total, the rest needs your review.") { app.selection = .junk }
                FindingCard(symbol: Symbol.largeFiles, title: "Large & Old Files", value: "23 items",
                            detail: "About 11.6 GB not opened in 6 months.", sample: true) { app.selection = .largeFiles }
                FindingCard(symbol: Symbol.startupItems, title: "Startup Items", value: "3 new",
                            detail: "One unsigned, its target is missing.", sample: true) { app.selection = .startupItems }
                FindingCard(symbol: "arrow.up.circle", title: "Updates", value: "4 available",
                            detail: "2 via Homebrew, 1 Sparkle, 1 App Store.", sample: true) { app.selection = .updates }
                FindingCard(symbol: Symbol.maintenance, title: "Maintenance", value: "1 recommended",
                            detail: "Thin 6 local Time Machine snapshots, about 21 GB.", sample: true) { app.selection = .maintenance }
                safeActionsCard
            }
        }
    }

    private var safeActionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Safe actions only", systemImage: Symbol.checkCircle)
                .labelStyle(TightLabelStyle())
                .font(Typo.caption)
                .foregroundStyle(Palette.accentText)
            Text("Moves \(ByteFormat.string(junk.safeBytes)) of Safe junk to Trash. Review and Caution items stay as they are.")
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .frame(maxHeight: .infinity, alignment: .topLeading)
            Button("Run safe actions") {
                junk.requestSafeCleanup()
                app.selection = .junk
            }
            .buttonStyle(CAButtonStyle(.primary, fullWidth: true))
            .disabled(junk.safeBytes == 0)
        }
        .padding(Space.m)
        .frame(minHeight: 132)
        .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.accent))
    }

    // MARK: Live health strip

    private var healthStrip: some View {
        let stats = app.stats
        let free = app.volume.map { ByteFormat.string($0.availableBytes) } ?? "n/a"
        let purgeable = app.volume.map { ByteFormat.string($0.purgeableBytes) + " purgeable" } ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Live health", dot: Palette.riskSafe).padding(.top, 2)
            StatTile(symbol: Symbol.cpu, label: "CPU", value: "\(Int(stats.cpuNow))%", caption: "10 cores, load 2.4",
                     series: Array(stats.cpu.suffix(14)), color: Palette.accent)
            StatTile(symbol: Symbol.memory, label: "Memory pressure", value: "Normal",
                     caption: "\(stats.memoryUsedGB.formatted()) of \(Int(stats.memoryTotalGB)) GB used",
                     series: Array(stats.memory.suffix(14)), color: Palette.riskSafe)
            StatTile(symbol: Symbol.battery, label: "Battery", value: "\(stats.batteryPercent)%",
                     caption: "Health \(stats.batteryHealth)%, \(stats.batteryCycles) cycles",
                     series: [96, 95, 93, 92, 91, 89, 88, 87, 86, 85, 84, 83, 83, 82], color: Palette.textSecondary)
            StatTile(symbol: Symbol.disk, label: "Disk free", value: free, caption: purgeable,
                     series: [118, 116, 115, 112, 113, 110, 108, 109, 106, 105, 104, 104, 103, 103], color: Palette.textSecondary)
            Text("CPU, memory and battery are simulated until the Monitor module ships.")
                .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
        }
    }
}

// MARK: - Disk hero

private struct DiskHero: View {
    let volume: VolumeUsage?
    let junkBytes: Int64?
    let scanning: Bool
    let demo: Bool

    var body: some View {
        let total = Double(volume?.totalBytes ?? 1)
        let segments = makeSegments()
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .bottom, spacing: 14) {
                IconTile(Symbol.disk, size: 40, tint: Palette.textSecondary, background: Palette.fillTrack)
                VStack(alignment: .leading, spacing: 0) {
                    Text(volume?.name ?? "Macintosh HD").font(Typo.headline)
                    Text("APFS · \(ByteFormat.string(volume?.totalBytes ?? 0)) · \(ByteFormat.string(volume?.usedBytes ?? 0)) used")
                        .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    (Text(ByteFormat.string(volume?.availableBytes ?? 0)) + Text(" free").font(Typo.headline).foregroundColor(Palette.textSecondary))
                        .font(Typo.number(28))
                    Text("plus \(ByteFormat.about(volume?.purgeableBytes ?? 0)) purgeable").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            SegmentedBar(segments, total: total)
            FlowLegend(items: segments.map { ($0.color, $0.label, $0.detail, $0.hatched) } + [(Palette.fillTrack, "Free", ByteFormat.string(volume?.availableBytes ?? 0), false)])
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.hero))
    }

    private func makeSegments() -> [BarSegment] {
        guard let volume else { return [] }
        let junk = Double(junkBytes ?? 0)
        let purgeable = Double(volume.purgeableBytes)
        let junkLabel = scanning ? "Junk, scanning" : "Junk found"
        let junkDetail = scanning ? "…" : ByteFormat.string(Int64(junk))
        var segs: [BarSegment] = []
        if demo {
            // Category breakdown needs the Space Map walker (WP2); the demo shows the design's numbers.
            for (label, gb, color) in [("Apps", 58.0, Palette.viz1), ("Documents", 111, Palette.viz2), ("Developer", 104, Palette.viz3), ("System", 44, Palette.viz4)] {
                segs.append(BarSegment(label, value: gb * 1e9, color: color, detail: "\(Int(gb)) GB"))
            }
        } else {
            let other = max(0, Double(volume.usedBytes) - junk - purgeable)
            segs.append(BarSegment("Used", value: other, color: Palette.viz1, detail: ByteFormat.string(Int64(other))))
        }
        if junkBytes != nil || scanning {
            segs.append(BarSegment(junkLabel, value: junk, color: Palette.riskReview, hatched: scanning, detail: junkDetail))
        }
        segs.append(BarSegment("Purgeable", value: purgeable, color: Palette.textTertiary, hatched: true, detail: ByteFormat.string(Int64(purgeable))))
        return segs
    }
}

/// Legend that wraps onto several lines.
private struct FlowLegend: View {
    let items: [(Color, String, String, Bool)]

    var body: some View {
        WrapLayout(spacing: 18, lineSpacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                LegendItem(color: item.0, label: item.1, value: item.2, hatched: item.3)
            }
        }
    }
}

/// Simple flow layout for legends and tag lists.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private struct FindingCard: View {
    let symbol: String
    let title: String
    let value: String
    let detail: String
    var sample = false
    let onReview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconTile(symbol)
                Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                if sample {
                    Spacer()
                    Text("sample").font(.system(size: 10)).foregroundStyle(Palette.textTertiary)
                }
            }
            Text(value).font(Typo.number(22))
            Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(maxHeight: .infinity, alignment: .topLeading)
            LinkButton("Review", action: onReview)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }
}
