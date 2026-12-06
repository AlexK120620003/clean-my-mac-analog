import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1b (after Smart Scan) and 1c (scanning). WP-I1: every card shows real module data
/// through `SmartScanModel`; "Run safe actions" only touches System Junk marked Safe.
struct OverviewView: View {
    @Environment(AppModel.self) private var app

    private var scan: SmartScanModel { app.smartScan }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Overview", subtitle: "Disk usage, findings from the last scan, and live health.", meta: meta) {
                    if scan.isRunning {
                        Button("Cancel") { scan.cancel() }.buttonStyle(CAButtonStyle(.secondary))
                    } else if !scan.hasFindings {
                        Button { scan.start(app: app) } label: { Label("Smart Scan", systemImage: Symbol.smartScan) }
                            .buttonStyle(CAButtonStyle(.primary))
                    } else {
                        Button { scan.start(app: app) } label: { Label("Rescan", systemImage: Symbol.rescan) }
                            .buttonStyle(CAButtonStyle(.secondary))
                    }
                }
                HStack(alignment: .top, spacing: Space.l) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.l) {
                            DiskHero(volume: app.volume, junkBytes: scan.junkFinding?.totalBytes, appsBytes: scan.appBundleBytes,
                                     scanning: scan.status(of: .junk).isRunning, demo: app.env.isDemo)
                            if scan.isRunning {
                                smartScanProgress
                            }
                            if let report = scan.lastReport, !scan.isRunning {
                                ResultSummaryView(report: report, onUndo: nil) { app.selection = .history }
                            }
                            if scan.hasFindings {
                                findings
                            } else if !scan.isRunning {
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
            if scan.isConfirming {
                ConfirmRemovalDialog(
                    count: scan.safeItems.count,
                    bytes: scan.safeBytes,
                    rows: scan.confirmRows(settings: app.settings),
                    dryRun: app.settings.dryRun,
                    deletesPermanently: scan.deletesPermanently(settings: app.settings),
                    dontAskAgain: Binding(get: { app.settings.dontAskForSafe }, set: { app.settings.dontAskForSafe = $0 }),
                    onCancel: { scan.isConfirming = false },
                    onConfirm: { Task { await scan.runSafeActions(app: app) } }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: scan.isConfirming)
        .onAppear { app.stats.start() }
    }

    private var meta: String {
        if scan.isRunning, let started = scan.startedAt {
            return "Started \(started.formatted(date: .omitted, time: .shortened))"
        }
        guard let last = scan.last else { return scan.hasFindings ? "Module scans only" : "Not scanned yet" }
        return "Last Smart Scan " + last.finishedAt.formatted(.relative(presentation: .named)) + (app.env.isDemo ? " · demo data" : "")
    }

    // MARK: Before the first scan

    private var startCard: some View {
        HStack(spacing: Space.m) {
            IconTile(Symbol.smartScan, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("Run a Smart Scan").font(Typo.headline)
                Text(startCardText).font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { scan.start(app: app) } label: { Label("Smart Scan", systemImage: Symbol.smartScan) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
        }
        .card(radius: Radius.hero, padding: 22)
    }

    private var startCardText: String {
        let base = "Looks for junk, large files, unused apps, startup items and maintenance in one pass. Nothing changes until you review it."
        guard let last = scan.last else { return base }
        let when = last.finishedAt.formatted(.relative(presentation: .named))
        return "Last scan \(when): \(last.headline). Run it again to review the details."
    }

    // MARK: Scanning (1c)

    private var smartScanProgress: some View {
        ScanProgressPanel(title: "Smart Scan in progress", progress: scan.progress) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)], alignment: .leading, spacing: 10) {
                ForEach(SmartScanArea.allCases, id: \.self) { area in
                    let status = scan.status(of: area)
                    ScanStepRow(area.title, state: stepState(status), note: stepNote(area, status))
                }
            }
        }
    }

    private func stepState(_ status: SmartScanAreaStatus) -> ScanStepRow.State {
        switch status {
        case .pending: .pending
        case .running: .running
        case .done, .failed: .done
        }
    }

    private func stepNote(_ area: SmartScanArea, _ status: SmartScanAreaStatus) -> String {
        switch status {
        case .failed: return "failed"
        case .done: return scan.cardText(for: area)?.value ?? "done"
        case .pending, .running: return ""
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
                ForEach(SmartScanArea.allCases, id: \.self) { area in
                    FindingCard(symbol: Symbol.module(area.moduleID), title: area.title, text: scan.cardText(for: area),
                                status: scan.status(of: area)) {
                        if let item = SidebarItem(rawValue: area.moduleID.rawValue) { app.selection = item }
                    }
                }
                safeActionsCard
            }
        }
    }

    private var safeActionsCard: some View {
        let bytes = scan.safeBytes
        let ready = scan.status(of: .junk) == .done
        let text: String = {
            if !ready { return "Waiting for System Junk. Only Safe junk is cleaned from here." }
            if bytes == 0 { return "No Safe junk right now. Review the other areas on their screens." }
            let destination = scan.deletesPermanently(settings: app.settings)
                ? "Rebuildable caches are deleted, the rest goes to Trash."
                : "Everything goes to Trash."
            let dry = app.settings.dryRun ? " Dry run is on, so nothing changes." : ""
            return "Cleans \(ByteFormat.string(bytes)) of Safe junk. \(destination) Review and Caution items stay as they are.\(dry)"
        }()
        return VStack(alignment: .leading, spacing: 10) {
            Label("Safe actions only", systemImage: Symbol.checkCircle)
                .labelStyle(TightLabelStyle())
                .font(Typo.caption)
                .foregroundStyle(Palette.accentText)
            Text(text)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Spacer(minLength: 0)
            Button("Run safe actions") {
                scan.requestSafeActions(app: app)
            }
            .buttonStyle(CAButtonStyle(.primary, fullWidth: true))
            .disabled(!ready || bytes == 0 || scan.isRunning || scan.isCleaning)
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
            StatTile(symbol: Symbol.cpu, label: "CPU", value: "\(Int(stats.cpuNow))%", caption: stats.cpuCaption,
                     series: Array(stats.cpu.suffix(14)), color: Palette.accent)
            StatTile(symbol: Symbol.memory, label: "Memory pressure", value: stats.pressure.title,
                     caption: "\(stats.memoryUsedGB.formatted()) of \(Int(stats.memoryTotalGB)) GB used",
                     series: Array(stats.memory.suffix(14)), color: stats.pressure.color)
            StatTile(symbol: Symbol.battery, label: "Battery", value: "\(stats.batteryPercent)%",
                     caption: "Health \(stats.batteryHealth)%, \(stats.batteryCycles) cycles",
                     series: stats.batteryHistory.values, color: Palette.textSecondary)
            StatTile(symbol: Symbol.disk, label: "Disk free", value: free, caption: purgeable,
                     series: app.diskHistory.recentDailyFree(), color: Palette.textSecondary)
                .onTapGesture { app.selection = .diskHistory }
                .help("Open Disk History")
        }
    }
}

// MARK: - Disk hero

private struct DiskHero: View {
    let volume: VolumeUsage?
    let junkBytes: Int64?
    /// App bundles, once the Uninstaller has sized them (Smart Scan).
    let appsBytes: Int64?
    let scanning: Bool
    let demo: Bool

    var body: some View {
        let total = Double(volume?.totalBytes ?? 1)
        let segments = makeSegments()
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .center, spacing: 18) {
                ProgressRing(percent: volume?.usedFraction ?? 0, color: ringColor, lineWidth: 10, fontSize: 21)
                    .frame(width: 92, height: 92)
                    .accessibilityLabel("Disk \(Int(((volume?.usedFraction ?? 0) * 100).rounded())) percent used")
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel("Startup disk")
                    Text(volume?.name ?? "Macintosh HD").font(Typo.title2)
                    Text("APFS · \(ByteFormat.string(volume?.totalBytes ?? 0)) · \(ByteFormat.string(volume?.usedBytes ?? 0)) used")
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    CountUpBytes(volume?.availableBytes ?? 0)
                        .font(Typo.number(40))
                        .foregroundStyle(Palette.textPrimary)
                    Text("free · plus \(ByteFormat.about(volume?.purgeableBytes ?? 0)) purgeable")
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            VStack(alignment: .leading, spacing: Space.s) {
                SegmentedBar(segments, total: total)
                FlowLegend(items: segments.map { ($0.color, $0.label, $0.detail, $0.hatched) } + [(Palette.fillTrack, "Free", ByteFormat.string(volume?.availableBytes ?? 0), false)])
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.cardEdge))
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .background(TideBackdrop())
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.cardEdge))
    }

    /// Ring color by how full the disk is: calm teal, then review amber, then caution.
    private var ringColor: Color {
        let used = volume?.usedFraction ?? 0
        return used < 0.8 ? Palette.accent : used < 0.92 ? Palette.riskReview : Palette.riskCaution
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
            // Live: what Smart Scan measured, the rest of the used space stays one segment.
            let apps = Double(appsBytes ?? 0)
            if apps > 0 {
                segs.append(BarSegment("Apps", value: apps, color: Palette.viz1, detail: ByteFormat.string(Int64(apps))))
            }
            let other = max(0, Double(volume.usedBytes) - junk - purgeable - apps)
            segs.append(BarSegment(apps > 0 ? "Other used" : "Used", value: other, color: apps > 0 ? Palette.viz2 : Palette.viz1,
                                   detail: ByteFormat.string(Int64(other))))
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
    let text: SmartScanCardText?
    let status: SmartScanAreaStatus
    let onReview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconTile(symbol)
                Text(title).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
                if status.isRunning { ProgressView().controlSize(.mini) }
            }
            Text(value).font(Typo.number(22)).foregroundStyle(text == nil ? Palette.textTertiary : Palette.textPrimary)
            Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(maxHeight: .infinity, alignment: .topLeading)
            LinkButton("Review", action: onReview)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .tideSurface(radius: Radius.card)
    }

    private var value: String {
        if let text, !status.isRunning { return text.value }
        if case let .running(note) = status { return note ?? "Scanning…" }
        return text?.value ?? "Not scanned"
    }

    private var detail: String {
        if case let .failed(message) = status { return "Scan failed: \(message)" }
        if status.isRunning { return text.map { "Last result: \($0.value)" } ?? "Scanning…" }
        return text?.detail ?? "Not part of a scan yet. Run Smart Scan or open the screen."
    }
}
