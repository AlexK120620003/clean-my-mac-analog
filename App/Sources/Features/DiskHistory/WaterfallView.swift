import CleanCoreKit
import CleanUI
import SwiftUI

/// Style C, "Waterfall": free space at the start of the period, one step down for every folder
/// that took space (up for one that gave it back), and free space now. The level drops step by
/// step when the view appears.
struct WaterfallView: View {
    @Environment(AppModel.self) private var app
    let timeline: DiskTimeline
    @State private var selected: String?

    private var model: DiskHistoryModel { app.diskHistory }

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 14) {
                if let c = timeline.comparison {
                    header(c)
                    WaterfallChart(steps: steps(c), selected: selectedID(c)) { id in
                        withAnimation(Motion.highlight) { selected = id }
                    }
                    Text("Orange took space, teal gave it back, striped is macOS, snapshots and purgeable space."
                         + (c.estimated ? " The start is reconstructed from file dates." : ""))
                        .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                } else {
                    HistoryWaitingCard(lastCheck: model.lastFolderCheck)
                    Spacer(minLength: 0)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LinearGradient(colors: [Palette.skyTop, Palette.skyBottom], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.cardEdge))
            .revealOnAppear()

            let c = timeline.comparison
            HistoryChangeDetail(change: c.flatMap { change(for: selectedID($0), in: $0) }, comparison: c)
                .frame(width: 290)
                .revealOnAppear(delay: 0.15)
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.gutter)
        .onChange(of: timeline.period) { selected = nil }
    }

    private func header(_ c: DiskComparison) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(ByteFormat.string(c.fromFree)).font(Typo.number(28))
            Image(systemName: "arrow.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            Text(ByteFormat.string(timeline.endFree)).font(Typo.number(28))
            Text("free").font(Typo.body).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 0)
            let change = timeline.endFree - c.fromFree
            Text(HistoryFormat.signed(change) + " since " + HistoryFormat.day(c.fromDate))
                .font(Typo.captionMedium)
                .foregroundStyle(change < 0 ? Palette.riskCaution : Palette.accentText)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(change < 0 ? Palette.riskCautionSoft : Palette.accentSoft, in: Capsule())
        }
        .foregroundStyle(Palette.textPrimary)
        .contentTransition(.numericText())
    }

    // MARK: Steps

    /// Rows in waterfall order: what took space (biggest first), the unexplained part, what gave
    /// space back, and what changed after the last folder check.
    private func changes(_ c: DiskComparison) -> [DiskChange] {
        let rows = c.rows(limit: 8, home: model.home)
        let took = rows.filter { $0.kind != .unexplained && $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
        let other = rows.filter { $0.kind == .unexplained }
        let gave = rows.filter { $0.kind != .unexplained && $0.bytes <= 0 }.sorted { $0.bytes < $1.bytes }
        var out = took + other + gave
        let since = c.toFree - timeline.endFree
        if abs(since) >= DiskHistoryAnalysis.minDelta {
            out.append(DiskChange(id: "#since", path: "", name: "Since last check", bytes: since, kind: .notMeasured))
        }
        return out
    }

    private func steps(_ c: DiskComparison) -> [WaterfallStep] {
        var level = c.fromFree
        var out = [WaterfallStep(id: "#start", name: "Free " + HistoryFormat.day(c.fromDate), from: nil, to: c.fromFree,
                                 label: ByteFormat.string(c.fromFree), fill: .solid(Palette.accent), change: nil)]
        for change in changes(c) {
            let next = level - change.bytes
            let fill: WaterfallStep.Fill = switch change.kind {
            case .unexplained, .notMeasured: .hatched
            default: change.bytes > 0 ? .solid(Palette.viz4) : .solid(Palette.accent.opacity(0.7))
            }
            out.append(WaterfallStep(id: change.id, name: change.name, from: level, to: next,
                                     label: HistoryFormat.signed(-change.bytes), fill: fill, change: change))
            level = next
        }
        out.append(WaterfallStep(id: "#end", name: "Free now", from: nil, to: timeline.endFree,
                                 label: ByteFormat.string(timeline.endFree), fill: .solid(Palette.accentFill), change: nil))
        return out
    }

    private func selectedID(_ c: DiskComparison) -> String? {
        let all = changes(c)
        if let selected, all.contains(where: { $0.id == selected }) { return selected }
        return all.first?.id
    }

    private func change(for id: String?, in c: DiskComparison) -> DiskChange? {
        changes(c).first { $0.id == id }
    }
}

struct WaterfallStep: Identifiable, Equatable {
    enum Fill: Equatable {
        case solid(Color)
        case hatched
    }

    let id: String
    let name: String
    /// Level before the step; nil for the start and end columns, which rise from the axis.
    let from: Int64?
    let to: Int64
    let label: String
    let fill: Fill
    let change: DiskChange?

    var isColumn: Bool { from == nil }
    var top: Int64 { max(from ?? to, to) }
    var bottom: Int64? { from.map { min($0, to) } }
}

/// The steps, a dashed water line between them, values above and names below.
private struct WaterfallChart: View {
    let steps: [WaterfallStep]
    let selected: String?
    let onSelect: (String) -> Void
    @State private var poured = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let labelSpace: CGFloat = 22
    private let nameSpace: CGFloat = 44

    var body: some View {
        let levels = steps.flatMap { [$0.to] + ($0.from.map { [$0] } ?? []) }
        let minLevel = Double(levels.min() ?? 0), maxLevel = Double(levels.max() ?? 1)
        let range = max(maxLevel - minLevel, 1_000_000_000)
        let floorStep = 5_000_000_000.0
        let lo = max(0, ((minLevel - range * 0.25) / floorStep).rounded(.down) * floorStep)
        let hi = maxLevel + range * 0.06
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                let plotHeight = geo.size.height - labelSpace - nameSpace
                let colWidth = geo.size.width / CGFloat(max(steps.count, 1))
                let barWidth = min(40, colWidth * 0.62)
                let y: (Int64) -> CGFloat = { v in labelSpace + CGFloat((hi - Double(v)) / (hi - lo)) * plotHeight }
                ZStack(alignment: .topLeading) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        let x = colWidth * (CGFloat(index) + 0.5)
                        let top = y(step.top)
                        let bottom = step.bottom.map(y) ?? (labelSpace + plotHeight)
                        let height = max(2, bottom - top)
                        let isSelected = step.id == selected
                        let delay = reduceMotion ? 0 : 0.15 + Double(index) * 0.16
                        // Water line to the next step.
                        if index < steps.count - 1 {
                            Path { p in
                                p.move(to: CGPoint(x: x + barWidth / 2, y: y(step.to)))
                                p.addLine(to: CGPoint(x: x + colWidth - barWidth / 2, y: y(step.to)))
                            }
                            .stroke(Palette.textTertiary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .opacity(poured ? 1 : 0)
                            .animation(.easeOut(duration: 0.3).delay(delay + 0.3), value: poured)
                        }
                        Button { if step.change != nil { onSelect(step.id) } } label: {
                            bar(step)
                                .frame(width: barWidth, height: height)
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.textPrimary, lineWidth: 2)
                                    }
                                }
                                .scaleEffect(x: 1, y: poured ? 1 : 0.001, anchor: (step.from ?? 0) > step.to ? .top : .bottom)
                                .animation(.smooth(duration: 0.55).delay(delay), value: poured)
                        }
                        .buttonStyle(.plain)
                        .disabled(step.change == nil)
                        .opacity(step.change == nil || isSelected || selected == nil ? 1 : 0.72)
                        .position(x: x, y: top + height / 2)
                        .help(step.name + ": " + step.label)
                        .accessibilityLabel("\(step.name), \(step.label)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])

                        Text(step.label)
                            .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(step.change.map { $0.bytes < 0 && $0.kind != .unexplained } ?? false ? Palette.accentText : Palette.textPrimary)
                            .fixedSize()
                            .position(x: x, y: top - 11)
                            .opacity(poured ? 1 : 0)
                            .animation(.easeOut(duration: 0.3).delay(delay + 0.25), value: poured)
                        Text(step.name)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(width: colWidth - 4, height: nameSpace - 8, alignment: .top)
                            .position(x: x, y: geo.size.height - nameSpace / 2 + 4)
                    }
                }
                .animation(.smooth(duration: 0.7), value: steps)
            }
            Text("Axis starts at \(ByteFormat.string(Int64(lo))).").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
        }
        .frame(minHeight: 340, maxHeight: .infinity)
        .onAppear { poured = true }
    }

    @ViewBuilder
    private func bar(_ step: WaterfallStep) -> some View {
        switch step.fill {
        case let .solid(color):
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color)
        case .hatched:
            Hatch(color: Palette.muted, spacing: 4, lineWidth: 2)
                .background(Palette.muted.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
