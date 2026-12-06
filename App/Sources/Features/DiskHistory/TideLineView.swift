import CleanCoreKit
import CleanUI
import SwiftUI

/// Style A, "Tide line": free space as a sea-teal line over the period, a dot on every big
/// change. Picking a dot lists what grew that day; otherwise the list covers the whole period.
struct TideLineView: View {
    @Environment(AppModel.self) private var app
    let timeline: DiskTimeline
    @State private var selectedRow: String?

    private var model: DiskHistoryModel { app.diskHistory }
    private var event: DiskEvent? { model.event(model.selectedEvent) }
    private var comparison: DiskComparison? { event?.comparison ?? (event == nil ? timeline.comparison : nil) }
    private var rows: [DiskChange] { comparison?.rows(limit: 7, home: model.home) ?? [] }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.l) {
                hero
                HStack(alignment: .top, spacing: Space.l) {
                    changesCard
                    HistoryChangeDetail(change: rows.first { $0.id == selectedRow } ?? rows.first, comparison: comparison)
                        .frame(width: 290)
                        .frame(minHeight: 330)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.gutter)
        }
        .scrollIndicators(.never)
        .onChange(of: model.selectedEvent) { selectedRow = nil }
        .onChange(of: timeline.period) { selectedRow = nil }
    }

    // MARK: Hero

    private var hero: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel("Free now")
                CountUpBytes(timeline.endFree).font(Typo.number(40)).foregroundStyle(Palette.textPrimary)
                Text(HistoryFormat.freeChange(timeline))
                    .font(Typo.captionMedium)
                    .foregroundStyle(timeline.freeChange < 0 ? Palette.riskCaution : Palette.accentText)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(timeline.freeChange < 0 ? Palette.riskCautionSoft : Palette.accentSoft, in: Capsule())
                    .padding(.top, 4)
                    .contentTransition(.numericText())
                Text(HistoryFormat.pace(timeline, volume: app.volume?.name ?? "the disk"))
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                if let note = HistoryFormat.purgeableNote(model.live) {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !timeline.events.isEmpty {
                    Text("Click a dot to see that day.").font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
                }
            }
            .frame(width: 210, alignment: .leading)
            FreeSpaceChart(timeline: timeline, selected: model.selectedEvent) { id in
                withAnimation(Motion.highlight) { model.selectedEvent = model.selectedEvent == id ? nil : id }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .frame(height: 260)
        .background(LinearGradient(colors: [Palette.skyTop, Palette.skyBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.cardEdge))
        .revealOnAppear()
    }

    // MARK: Changes

    private var changesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(event.map { HistoryFormat.day($0.day) + ": " + $0.title } ?? "What took the space")
                    .font(Typo.headline).lineLimit(1)
                Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                Spacer(minLength: 0)
                if event != nil {
                    LinkButton("Whole period") { withAnimation(Motion.highlight) { model.selectedEvent = nil } }
                }
            }
            .padding(.horizontal, Space.m)
            .padding(.top, 14)
            .padding(.bottom, 8)
            if rows.isEmpty {
                if comparison != nil {
                    Text("No folder changed by more than 100 MB.").font(Typo.callout).foregroundStyle(Palette.textTertiary)
                        .padding(Space.m).frame(maxWidth: .infinity, alignment: .leading).topHairline()
                } else {
                    HistoryWaitingCard(lastCheck: model.lastFolderCheck).topHairline()
                }
            } else {
                HistoryChangeList(rows: rows, home: model.home, selection: Binding(get: { selectedRow ?? rows.first?.id }, set: { selectedRow = $0 }))
                    .id(event?.id ?? "period-\(timeline.period.days)")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .tideSurface(radius: Radius.card)
    }

    private var subtitle: String {
        if let event {
            return HistoryFormat.signed(event.freeChange) + " free space that day"
        }
        guard let c = comparison else { return "" }
        // A reading at the very end of a day stands for the next morning.
        let from = c.fromDate.addingTimeInterval(1)
        return HistoryFormat.day(max(from, timeline.start)) + " – " + HistoryFormat.day(c.toDate)
    }
}

// MARK: - Chart

/// Fixed-length list of numbers that SwiftUI can animate between (the line morphs when the
/// period changes).
struct SeriesValues: VectorArithmetic {
    var values: [Double]

    static var zero: SeriesValues { SeriesValues(values: []) }

    static func + (a: SeriesValues, b: SeriesValues) -> SeriesValues { combine(a, b, +) }
    static func - (a: SeriesValues, b: SeriesValues) -> SeriesValues { combine(a, b, -) }

    private static func combine(_ a: SeriesValues, _ b: SeriesValues, _ op: (Double, Double) -> Double) -> SeriesValues {
        let n = max(a.values.count, b.values.count)
        return SeriesValues(values: (0..<n).map { i in
            op(i < a.values.count ? a.values[i] : 0, i < b.values.count ? b.values[i] : 0)
        })
    }

    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}

/// The line (or the area under it) through `values`, each 0 (top) to 1 (bottom).
struct SeriesShape: Shape {
    var values: SeriesValues
    var closed: Bool

    var animatableData: SeriesValues {
        get { values }
        set { values = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let v = values.values
        guard v.count > 1 else { return p }
        let step = rect.width / CGFloat(v.count - 1)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * v[0]))
        for i in 1..<v.count {
            p.addLine(to: CGPoint(x: rect.minX + step * CGFloat(i), y: rect.minY + rect.height * v[i]))
        }
        if closed {
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY + 8))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY + 8))
            p.closeSubpath()
        }
        return p
    }
}

/// Free space over the period with event dots, date axis and the top and bottom values.
struct FreeSpaceChart: View {
    let timeline: DiskTimeline
    let selected: String?
    let onSelect: (String) -> Void
    @State private var reveal: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let samples = 96
    static let trailingRoom: CGFloat = 44
    private let topInset: CGFloat = 26
    private let bottomInset: CGFloat = 8

    var body: some View {
        let scale = ChartScale(timeline: timeline, count: Self.samples)
        VStack(spacing: 6) {
            GeometryReader { geo in
                // Room on the right for the size labels and for event labels near "now".
                let plot = CGRect(x: 0, y: topInset, width: geo.size.width - Self.trailingRoom, height: geo.size.height - topInset - bottomInset)
                ZStack(alignment: .topLeading) {
                    gridLine(at: plot.minY)
                    gridLine(at: plot.maxY)
                    axisLabel(scale.hiLabel).position(x: geo.size.width - 28, y: plot.minY - 10)
                    let xe = timeline.estimatedUntil.map { scale.x($0) } ?? 0
                    ZStack(alignment: .topLeading) {
                        let area = SeriesShape(values: scale.ys, closed: true)
                            .fill(LinearGradient(colors: [Palette.accent.opacity(0.38), Palette.accent.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                        // Reconstructed part: fainter fill and a dashed line.
                        area.opacity(0.45).mask(alignment: .leading) { Self.band(plot.width * xe) }
                        area.mask(alignment: .trailing) { Self.band(plot.width * (1 - xe)) }
                        SeriesShape(values: scale.ys, closed: false)
                            .stroke(Palette.accent.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [5, 4]))
                            .mask(alignment: .leading) { Self.band(plot.width * xe) }
                        SeriesShape(values: scale.ys, closed: false)
                            .stroke(Palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .mask(alignment: .trailing) { Self.band(plot.width * (1 - xe)) }
                    }
                    .frame(width: plot.width, height: plot.height)
                    // Mask before moving down: a mask after the offset keeps the old frame and
                    // would cut off the bottom of the chart.
                    .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * reveal).padding(.bottom, -bottomInset - 2) }
                    .offset(y: plot.minY)

                    if let until = timeline.estimatedUntil, scale.x(until) > 0.16 {
                        let xe = scale.x(until) * plot.width
                        Path { p in
                            p.move(to: CGPoint(x: xe, y: plot.minY))
                            p.addLine(to: CGPoint(x: xe, y: plot.maxY))
                        }
                        .stroke(Palette.textTertiary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        Text("Estimated from file dates").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                            .fixedSize()
                            .position(x: xe / 2, y: plot.minY - 10)
                    }
                    if ByteFormat.string(scale.loLabel) != ByteFormat.string(scale.hiLabel) {
                        axisLabel(scale.loLabel).position(x: geo.size.width - 28, y: plot.maxY + 2)
                    }
                    if let selected, let event = timeline.events.first(where: { $0.id == selected }) {
                        Rectangle()
                            .fill(Palette.riskCaution.opacity(0.45))
                            .frame(width: 1.5, height: geo.size.height)
                            .position(x: scale.x(event.time) * plot.width, y: geo.size.height / 2)
                    }
                    ForEach(Array(timeline.events.enumerated()), id: \.element.id) { index, event in
                        EventDot(event: event, showLabel: scale.labelled.contains(event.id), selected: selected == event.id,
                                 delay: reduceMotion ? 0 : 0.5 + Double(scale.x(event.time)) * 1.1) { onSelect(event.id) }
                            .position(x: scale.x(event.time) * plot.width, y: plot.minY + scale.y(at: event.time) * plot.height)
                            .zIndex(selected == event.id ? 2 : 1)
                            .accessibilitySortPriority(Double(-index))
                    }
                }
                .animation(.smooth(duration: 0.8), value: scale.ys)
            }
            HStack {
                ForEach(Array(scale.axis.enumerated()), id: \.offset) { _, date in
                    Text(scale.short ? date.formatted(date: .omitted, time: .shortened) : HistoryFormat.day(date))
                    if date != scale.axis.last { Spacer(minLength: 0) }
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.textTertiary)
            .padding(.trailing, Self.trailingRoom)
        }
        .onAppear {
            if reduceMotion { reveal = 1 } else { withAnimation(.easeOut(duration: 1.4)) { reveal = 1 } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Free space chart")
    }

    /// A mask band of the given width, tall enough for the area's overshoot below the plot.
    static func band(_ width: CGFloat) -> some View {
        Rectangle().frame(width: max(0, width)).padding(.bottom, -12)
    }

    private func axisLabel(_ bytes: Int64) -> some View {
        Text(ByteFormat.string(bytes)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textTertiary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Palette.skyBottom.opacity(0.85), in: Capsule())
    }

    private func gridLine(at y: CGFloat) -> some View {
        Path { p in
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: 2000, y: y))
        }
        .stroke(Palette.separator, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }
}

/// Maps dates and free bytes of a timeline onto the chart.
private struct ChartScale {
    let start: Date
    let end: Date
    let lo: Double
    let hi: Double
    let ys: SeriesValues
    let axis: [Date]
    let hiLabel: Int64
    let loLabel: Int64
    /// Events that get a size label (the biggest few, so labels don't pile up).
    let labelled: Set<String>
    /// Under a day and a half of history: the axis shows times, not dates.
    let short: Bool
    private let points: [DiskHistoryPoint]

    init(timeline: DiskTimeline, count: Int) {
        start = timeline.start
        end = max(timeline.end, timeline.start.addingTimeInterval(600))
        points = timeline.points
        let values = timeline.points.map { Double($0.free) }
        let minV = values.min() ?? 0, maxV = values.max() ?? 1
        let pad = max((maxV - minV) * 0.12, 500_000_000)
        lo = minV - pad
        hi = maxV + pad
        hiLabel = Int64(maxV)
        loLabel = Int64(minV)
        let span = end.timeIntervalSince(start)
        let st = start
        let lo = lo, hi = hi, pts = points
        ys = SeriesValues(values: (0..<count).map { i in
            let t = st.addingTimeInterval(span * Double(i) / Double(count - 1))
            return (hi - Self.value(pts, at: t)) / (hi - lo)
        })
        axis = (0..<4).map { st.addingTimeInterval(span * Double($0) / 3) }
        short = span < 36 * 3600
        labelled = Set(timeline.events.sorted { abs($0.freeChange) > abs($1.freeChange) }.prefix(5).map(\.id))
    }

    func x(_ date: Date) -> CGFloat {
        CGFloat(min(1, max(0, date.timeIntervalSince(start) / end.timeIntervalSince(start))))
    }

    func y(at date: Date) -> CGFloat {
        CGFloat((hi - Self.value(points, at: date)) / (hi - lo))
    }

    /// Linear between readings, flat before the first and after the last.
    static func value(_ points: [DiskHistoryPoint], at t: Date) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if t <= first.date { return Double(first.free) }
        if t >= last.date { return Double(last.free) }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].date <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let f = t.timeIntervalSince(a.date) / max(b.date.timeIntervalSince(a.date), 1)
        return Double(a.free) + (Double(b.free) - Double(a.free)) * f
    }
}

/// A dot on the line: red ring for space taken, teal for space back. Pops in after the line draws.
private struct EventDot: View {
    let event: DiskEvent
    let showLabel: Bool
    let selected: Bool
    let delay: Double
    let action: () -> Void
    @State private var shown = false
    @State private var hovering = false

    private var color: Color { event.freeChange < 0 ? Palette.riskCaution : Palette.accentText }

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Palette.surfaceCard)
                .overlay(Circle().strokeBorder(color, style: StrokeStyle(lineWidth: 3, dash: event.estimated ? [3, 2] : [])))
                .frame(width: selected ? 18 : hovering ? 16 : 13, height: selected ? 18 : hovering ? 16 : 13)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) {
            if showLabel || selected || hovering {
                Text(HistoryFormat.signed(event.freeChange))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Palette.surfaceCard, in: Capsule())
                    .shadow(color: Palette.cardShadow, radius: 4, y: 1)
                    .fixedSize()
                    .offset(y: -18)
                    .transition(.opacity)
            }
        }
        .scaleEffect(shown ? 1 : 0.01)
        .onHover { hovering = $0 }
        .animation(Motion.highlight, value: selected)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onAppear { withAnimation(.spring(response: 0.4, dampingFraction: 0.55).delay(delay)) { shown = true } }
        .help(HistoryFormat.day(event.day) + ": " + event.title + (event.estimated ? " (estimated)" : ""))
        .accessibilityLabel("\(HistoryFormat.day(event.day)), \(HistoryFormat.signed(event.freeChange)), \(event.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
