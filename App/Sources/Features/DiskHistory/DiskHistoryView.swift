import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Disk History: how free space changed over time and which folders took it. Three ways to
/// draw it (Settings > General > Disk History): a tide line chart, a day-by-day chronicle,
/// and a waterfall from "free then" to "free now".
struct DiskHistoryView: View {
    @Environment(AppModel.self) private var app

    private var model: DiskHistoryModel { app.diskHistory }
    private var style: DiskHistoryStyle { app.settings.diskHistoryStyle }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ModuleHeader("Disk History", subtitle: "How free space on \(app.volume?.name ?? "Macintosh HD") changed, and what took it.", meta: meta) {
                SegmentedPill(DiskHistoryPeriod.allCases.map { ($0, $0.title, nil) }, selection: $model.period)
                Button { model.measureFolders() } label: {
                    if model.isMeasuring {
                        HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking folders…") }
                    } else {
                        Label("Check folders", systemImage: Symbol.rescan)
                    }
                }
                .buttonStyle(CAButtonStyle(.secondary))
                .disabled(model.isMeasuring)
                .help("Measures the big folders now, at low priority. CleanAnalog also does this once a day while your Mac is on power.")
            }
            if let timeline = model.timeline, timeline.points.count >= 2 {
                VStack(spacing: Space.s) {
                    if !model.recentChecks.isEmpty {
                        RecentChecksCard(checks: model.recentChecks, home: model.home)
                            .padding(.horizontal, Space.gutter)
                    }
                    if model.isBackfilling {
                        InfoCallout("Reconstructing the last two weeks from when the files on your disk appeared. This takes a minute.", symbol: "clock.arrow.circlepath")
                            .padding(.horizontal, Space.gutter)
                    } else if let until = timeline.estimatedUntil, !app.env.isDemo {
                        InfoCallout(estimatedText(until, partial: timeline.isPartial ? timeline.start : nil), symbol: "clock.arrow.circlepath")
                            .padding(.horizontal, Space.gutter)
                    } else if timeline.isPartial && !app.env.isDemo {
                        InfoCallout(partialText(timeline), symbol: "clock")
                            .padding(.horizontal, Space.gutter)
                    }
                    ZStack {
                        switch style {
                        case .tideLine: TideLineView(timeline: timeline)
                        case .chronicle: ChronicleView(timeline: timeline)
                        case .waterfall: WaterfallView(timeline: timeline)
                        }
                    }
                    .id(style)
                    .transition(.tideScreen)
                }
                .animation(Motion.screen, value: style)
            } else {
                EmptyStateView(symbol: "chart.line.downtrend.xyaxis", title: "History starts now",
                               message: "CleanAnalog checks free space every hour and the big folders once a day while your Mac is on power. Come back tomorrow to see what changed and why.",
                               actionTitle: model.isMeasuring ? nil : "Check folders now", action: { model.measureFolders() })
            }
        }
        .onAppear { model.tick() }
    }

    private var meta: String? {
        if app.env.isDemo { return "Sample data" }
        guard let first = model.firstReading else { return nil }
        var parts = ["Since " + first.formatted(.dateTime.month(.abbreviated).day())]
        if let measured = model.firstMeasured, measured > first {
            parts = ["Measured since " + measured.formatted(.dateTime.month(.abbreviated).day()) + ", estimated before"]
        }
        if let check = model.lastFolderCheck {
            parts.append("folders checked " + check.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private func estimatedText(_ until: Date, partial: Date?) -> String {
        let when = until.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let since = partial.map { " History starts " + $0.formatted(.dateTime.month(.abbreviated).day()) + "." } ?? ""
        return "Until \(when) the history is reconstructed from when the files on your disk appeared (dashed). It can be off both ways: files deleted since and files that grew in place (disk images, databases) are missing, and a replaced file, like an updated app, counts as new.\(since)"
    }

    private func partialText(_ t: DiskTimeline) -> String {
        let since = t.start.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        let folders = model.samples.filter(\.hasFolders).count
        let second = folders < 2 ? " Folder changes appear after the second folder check." : ""
        return "History since \(since). It fills in every hour while CleanAnalog runs, also from the menu bar.\(second)"
    }
}

// MARK: - Shared formatting

enum HistoryFormat {
    static let minus = "\u{2212}"

    /// "+6.0 GB" / "−3.1 GB".
    static func signed(_ bytes: Int64) -> String {
        (bytes > 0 ? "+" : bytes < 0 ? minus : "") + ByteFormat.string(abs(bytes))
    }

    /// Free space change, e.g. "−21.4 GB in 30 days" or "+2 GB since Dec 6".
    static func freeChange(_ t: DiskTimeline) -> String {
        let span = t.isPartial ? "since " + t.start.formatted(.dateTime.month(.abbreviated).day()) : "in " + t.period.title
        return signed(t.freeChange) + " " + span
    }

    static func pace(_ t: DiskTimeline, volume: String) -> String {
        let perDay = t.lossPerDay
        if let days = t.daysUntilFull {
            let when = days > 60 ? "about \(Int((days / 30).rounded())) months" : days > 2 ? "about \(Int(days.rounded())) days" : "a day or two"
            return "About \(ByteFormat.string(Int64(perDay))) a day. At this pace \(volume) is full in \(when)."
        }
        if t.spanDays < 2 { return "The pace shows after two days of history." }
        if perDay < -50_000_000 { return "Free space is growing, about \(ByteFormat.string(Int64(-perDay))) a day." }
        return "Free space is steady."
    }

    /// Finder's "available" also counts purgeable space; say so when it is noticeable.
    static func purgeableNote(_ sample: DiskSample?) -> String? {
        guard let sample, sample.purgeable >= 500_000_000 else { return nil }
        return "Finder shows \(ByteFormat.string(sample.free + sample.purgeable)) available: it adds \(ByteFormat.string(sample.purgeable)) purgeable space macOS can free on its own."
    }

    static func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
    static func weekday(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated)) }

    static func color(for change: DiskChange) -> Color {
        switch change.kind {
        case .unexplained, .notMeasured: Palette.muted
        default: change.bytes >= 0 ? Palette.viz4 : Palette.accent
        }
    }

    static func detail(for change: DiskChange, home: String) -> String {
        switch change.kind {
        case .unexplained: "macOS, local snapshots, purgeable"
        case .notMeasured: "After the last folder check"
        case .merged: change.parts.isEmpty ? "Many small changes" : change.parts.prefix(3).map(\.name).joined(separator: ", ") + (change.parts.count > 3 ? "…" : "")
        default: PathFormat.abbreviated(change.path, home: home)
        }
    }

    /// Explains a row in the detail card.
    static func note(for change: DiskChange, comparison: DiskComparison?) -> String? {
        switch change.kind {
        case .unexplained:
            var text = "Space no folder accounts for: macOS itself, local Time Machine snapshots and purgeable space. macOS manages these and frees them when it needs room."
            if comparison?.estimated == true {
                text += " In the reconstructed part it also holds files deleted since and files that grew in place."
            }
            if let p = comparison?.purgeableChange, abs(p) >= 100_000_000 { text += " Purgeable space changed by \(signed(p))." }
            return text
        case .notMeasured: return "Free space changed after the last folder check. The next check shows where it went."
        case .merged: return "Smaller changes in several folders, added together."
        case .rest: return "Files directly in this folder, or in subfolders too small to list."
        case .item:
            if let before = change.before, let after = change.after {
                return "\(ByteFormat.string(before)) then, \(ByteFormat.string(after)) now."
            }
            if change.before == nil { return change.bytes > 0 ? "New since the earlier check." : nil }
            return change.after == nil ? "Gone or under 100 MB now." : nil
        }
    }
}

// MARK: - Change row

/// One "what took the space" line: dot, name and path, animated bar, signed size.
struct HistoryChangeRow: View {
    let change: DiskChange
    let maxBytes: Int64
    let home: String
    var selected = false
    var delay: Double = 0
    @State private var appeared = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(HistoryFormat.color(for: change)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(change.name).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(HistoryFormat.detail(for: change, home: home))
                    .font(change.kind == .item || change.kind == .rest ? Typo.monoSmall : Typo.caption)
                    .foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.fillTrack)
                    Group {
                        if change.kind == .unexplained || change.kind == .notMeasured {
                            Hatch(color: Palette.muted, spacing: 3, lineWidth: 1)
                        } else {
                            HistoryFormat.color(for: change)
                        }
                    }
                    .frame(width: geo.size.width * (appeared ? fraction : 0))
                    .clipShape(Capsule())
                }
            }
            .frame(width: 96, height: 6)
            Text(HistoryFormat.signed(change.bytes))
                .font(Typo.bodyMedium.monospacedDigit())
                .foregroundStyle(change.bytes < 0 && change.kind != .unexplained ? Palette.accentText : Palette.textPrimary)
                .frame(width: 76, alignment: .trailing)
        }
        .padding(.horizontal, Space.m)
        .frame(height: 40)
        .background(selected ? Palette.accentSoft : hovering ? Palette.fillTrack : .clear)
        .topHairline()
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.6), value: fraction)
        .onAppear {
            if reduceMotion { appeared = true } else { withAnimation(.smooth(duration: 0.8).delay(delay)) { appeared = true } }
        }
        .accessibilityElement(children: .combine)
    }

    private var fraction: Double {
        maxBytes > 0 ? min(1, Double(abs(change.bytes)) / Double(maxBytes)) : 0
    }
}

/// The rows of a comparison with tap-to-select, used by Tide line and Chronicle.
struct HistoryChangeList: View {
    let rows: [DiskChange]
    let home: String
    @Binding var selection: String?

    var body: some View {
        let maxBytes = rows.map { abs($0.bytes) }.max() ?? 1
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                HistoryChangeRow(change: row, maxBytes: maxBytes, home: home, selected: selection == row.id, delay: 0.1 + Double(index) * 0.05)
                    .onTapGesture { withAnimation(Motion.highlight) { selection = row.id } }
                    .revealOnAppear(delay: Double(index) * 0.04, distance: 6)
            }
        }
    }
}

// MARK: - Detail card

/// What one change is made of, with the way to go and look at it.
struct HistoryChangeDetail: View {
    @Environment(AppModel.self) private var app
    let change: DiskChange?
    let comparison: DiskComparison?

    private var home: String { app.diskHistory.home }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Selected")
            if let change {
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.name).font(Typo.headline).foregroundStyle(Palette.textPrimary)
                    Text(HistoryFormat.detail(for: change, home: home))
                        .font(change.kind == .item || change.kind == .rest ? Typo.monoSmall : Typo.caption)
                        .foregroundStyle(Palette.textTertiary).lineLimit(2).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Text(HistoryFormat.signed(change.bytes))
                    .font(Typo.number(28))
                    .foregroundStyle(change.bytes > 0 && change.kind != .unexplained ? Palette.riskCaution : change.bytes < 0 ? Palette.accentText : Palette.textPrimary)
                    .contentTransition(.numericText())
                if let note = HistoryFormat.note(for: change, comparison: comparison) {
                    Text(note).font(Typo.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if !change.parts.isEmpty {
                    SectionLabel(change.kind == .merged ? "Made of" : "Inside").padding(.top, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(change.parts.enumerated()), id: \.element.id) { index, part in
                            HStack(spacing: 8) {
                                Text(part.name).font(Typo.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(HistoryFormat.signed(part.bytes)).font(Typo.captionMedium.monospacedDigit())
                                    .foregroundStyle(part.bytes < 0 ? Palette.accentText : Palette.textPrimary)
                            }
                            .frame(minHeight: 30)
                            .topHairline()
                            .revealOnAppear(delay: 0.05 + Double(index) * 0.05, distance: 4)
                        }
                    }
                }
                Spacer(minLength: 0)
                if change.kind == .item || change.kind == .rest {
                    Text("Sizes are space used on disk, like Get Info's \"on disk\". Finder's Size column can show more for sparse files such as simulators and disk images.")
                        .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if change.kind == .item || change.kind == .rest, !change.path.isEmpty {
                    VStack(spacing: 8) {
                        Button("Show in Space Map") { showInSpaceMap(change.path) }
                            .buttonStyle(CAButtonStyle(.primary, size: .small, fullWidth: true))
                        Button("Reveal in Finder") { reveal(change.path) }
                            .buttonStyle(CAButtonStyle(.secondary, size: .small, fullWidth: true))
                    }
                } else if change.kind == .unexplained {
                    Button("Open Maintenance") { app.selection = .maintenance }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small, fullWidth: true))
                        .help("Local Time Machine snapshots and purgeable space can be thinned there.")
                }
            } else {
                Text("Pick a row to see what it is made of.").font(Typo.callout).foregroundStyle(Palette.textTertiary)
                Spacer(minLength: 0)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tideSurface(radius: Radius.card)
        .id(change?.id)
        .transition(.opacity)
    }

    /// The nearest folder that still exists (a file's folder, or a parent of something deleted).
    private func existingFolder(_ path: String) -> URL? {
        var url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue, !PackageKinds.isPackage(url.lastPathComponent) {
                return url
            }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private func showInSpaceMap(_ path: String) {
        guard let folder = existingFolder(path) else { return }
        if folder.path == home { app.spaceMap.setRoot(.home) } else { app.spaceMap.setRoot(.folder(folder)) }
        app.selection = .spaceMap
    }

    private func reveal(_ path: String) {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        Finder.reveal([url])
    }
}

/// Card with a short message where a comparison is not available yet.
struct HistoryWaitingCard: View {
    let lastCheck: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            IconTile("clock.arrow.circlepath", size: 32)
            Text("Waiting for the next folder check").font(Typo.headline)
            Text(message).font(Typo.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var message: String {
        let base = "CleanAnalog sees how free space changed, but needs two folder checks to say which folders took it."
        guard let lastCheck else { return base + " The first check runs while your Mac is on power, or press Check folders." }
        return base + " Last check " + lastCheck.formatted(.relative(presentation: .named)) + "."
    }
}
