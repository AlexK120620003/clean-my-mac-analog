import CleanCoreKit
import CleanUI
import SwiftUI

/// Style B, "Chronicle": the history as a story, newest day first. Each day with a big change
/// is a card that opens to the folders behind it; calm days fold into one quiet line.
struct ChronicleView: View {
    @Environment(AppModel.self) private var app
    let timeline: DiskTimeline
    @State private var expanded: Set<Date> = []
    @State private var bigOnly = false
    @State private var didExpandFirst = false

    private var model: DiskHistoryModel { app.diskHistory }

    private var feed: [DiskFeedEntry] {
        bigOnly ? timeline.feed.filter { if case .event = $0 { true } else { false } } : timeline.feed
    }

    var body: some View {
        VStack(spacing: Space.l) {
            strip
            ScrollView {
                LazyVStack(spacing: 0) {
                    if feed.isEmpty {
                        Text(bigOnly ? "No day changed free space by more than 1 GB." : "No readings in this period yet.")
                            .font(Typo.callout).foregroundStyle(Palette.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    ForEach(Array(feed.enumerated()), id: \.element.id) { index, entry in
                        FeedRow(entry: entry, isLast: index == feed.count - 1, expanded: binding(for: entry), home: model.home)
                            .revealOnAppear(delay: min(Double(index) * 0.06, 0.5), distance: 14)
                    }
                }
                .padding(.bottom, Space.gutter)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, Space.gutter)
        .onAppear(perform: expandNewest)
        .onChange(of: timeline.period) { expandNewest() }
    }

    private func expandNewest() {
        for entry in timeline.feed {
            if case let .event(e) = entry {
                expanded.insert(e.day)
                break
            }
        }
    }

    private func binding(for entry: DiskFeedEntry) -> Binding<Bool> {
        guard case let .event(e) = entry else { return .constant(false) }
        return Binding(get: { expanded.contains(e.day) }, set: { on in
            withAnimation(.smooth(duration: 0.4)) { if on { expanded.insert(e.day) } else { expanded.remove(e.day) } }
        })
    }

    // MARK: Daily bars

    private var strip: some View {
        HStack(alignment: .center, spacing: 26) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel("Free now")
                CountUpBytes(timeline.endFree).font(Typo.number(32)).foregroundStyle(Palette.textPrimary)
                Text(HistoryFormat.freeChange(timeline)).font(Typo.captionMedium)
                    .foregroundStyle(timeline.freeChange < 0 ? Palette.riskCaution : Palette.accentText)
            }
            .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Change per day. Orange went to files, teal came back.").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    SegmentedPill([(false, "Every change", nil), (true, "Big days only", nil)], selection: $bigOnly)
                }
                DailyBars(days: timeline.days, estimatedUntil: timeline.estimatedUntil)
                    .frame(height: 84)
                HStack {
                    Text(HistoryFormat.day(timeline.start))
                    Spacer()
                    Text("Today")
                }
                .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(LinearGradient(colors: [Palette.skyTop, Palette.skyBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.cardEdge))
        .revealOnAppear()
    }
}

/// One bar per day around a middle line: down for space taken, up for space back.
private struct DailyBars: View {
    let days: [DiskDay]
    let estimatedUntil: Date?
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let maxBytes = max(days.compactMap { $0.freeChange.map(abs) }.max() ?? 1, 1_000_000_000)
        GeometryReader { geo in
            let half = geo.size.height / 2
            let gap: CGFloat = days.count > 40 ? 1.5 : 3
            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    let change = day.freeChange ?? 0
                    let h = max(change == 0 ? 0 : 2, CGFloat(Double(abs(change)) / Double(maxBytes)) * (half - 2))
                    ZStack {
                        if change > 0 {
                            UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                                .fill(Palette.accent)
                                .frame(height: h)
                                .scaleEffect(x: 1, y: grown ? 1 : 0, anchor: .bottom)
                                .offset(y: -h / 2)
                        } else if change < 0 {
                            UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                                .fill(day.isEvent ? Palette.viz4 : Palette.viz4.opacity(0.45))
                                .frame(height: h)
                                .scaleEffect(x: 1, y: grown ? 1 : 0, anchor: .top)
                                .offset(y: h / 2)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(estimatedUntil.map { day.day < $0 } ?? false ? 0.55 : 1)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.75).delay(Double(index) * 0.018), value: grown)
                    .help(HistoryFormat.day(day.day) + ": " + (day.freeChange.map(HistoryFormat.signed) ?? "no reading"))
                }
            }
            .overlay { Rectangle().fill(Palette.separatorStrong).frame(height: 1) }
        }
        .onAppear { grown = true }
        .accessibilityElement()
        .accessibilityLabel("Free space change per day")
    }
}

/// A timeline row: date, a dot on the rail, and an event card or a quiet line.
private struct FeedRow: View {
    let entry: DiskFeedEntry
    let isLast: Bool
    @Binding var expanded: Bool
    let home: String

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing, spacing: 1) {
                switch entry {
                case let .event(e):
                    Text(HistoryFormat.weekday(e.day)).font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                    Text(HistoryFormat.day(e.day)).font(Typo.captionMedium).foregroundStyle(Palette.textPrimary)
                case let .quiet(_, to, _, _, _, _):
                    Text(HistoryFormat.day(to)).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            .frame(width: 62, alignment: .trailing)
            .padding(.top, isEvent ? 14 : 12)
            ZStack(alignment: .top) {
                Rectangle().fill(Palette.separator).frame(width: 2).frame(maxHeight: .infinity)
                    .padding(.bottom, isLast ? 20 : 0)
                Circle().fill(dotColor).frame(width: isEvent ? 14 : 8, height: isEvent ? 14 : 8)
                    .overlay(Circle().strokeBorder(Palette.backgroundPrimary, lineWidth: 3).padding(-3))
                    .padding(.top, isEvent ? 18 : 16)
            }
            .frame(width: 34)
            content
        }
    }

    private var isEvent: Bool { if case .event = entry { true } else { false } }

    private var dotColor: Color {
        switch entry {
        case let .event(e): e.freeChange < 0 ? Palette.riskCaution : Palette.accent
        case .quiet: Palette.muted
        }
    }

    @ViewBuilder
    private var content: some View {
        switch entry {
        case let .event(e):
            EventCard(event: e, expanded: $expanded, home: home)
                .padding(.vertical, 6)
        case let .quiet(from, to, days, change, note, estimated):
            let range = from == to ? HistoryFormat.day(from) : HistoryFormat.day(from) + " – " + HistoryFormat.day(to)
            (Text("\(days) quiet \(days == 1 ? "day" : "days"), \(range) · ") + Text(HistoryFormat.signed(change)).monospacedDigit()
                + Text(note.map { ", \($0)" } ?? "") + Text(estimated ? " (estimated)" : ""))
                .font(Typo.callout)
                .foregroundStyle(Palette.textTertiary)
                .padding(.top, 12).padding(.bottom, 12).padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct EventCard: View {
    let event: DiskEvent
    @Binding var expanded: Bool
    let home: String
    @State private var selectedRow: String?

    private var rows: [DiskChange] { event.comparison?.rows(limit: 6, home: home) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 12) {
                    Text(HistoryFormat.signed(event.freeChange))
                        .font(Typo.number(20))
                        .foregroundStyle(event.freeChange < 0 ? Palette.riskCaution : Palette.accentText)
                        .frame(width: 96, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(event.title).font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
                            if event.estimated {
                                Tag(text: "Estimated", symbol: "clock.arrow.circlepath")
                                    .help("Reconstructed from when the files appeared on the disk")
                            }
                        }
                        Text(summary).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(HistoryFormat.day(event.day)), \(HistoryFormat.signed(event.freeChange)), \(event.title)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text(event.comparison == nil
                             ? "No folder check before and after this change, so CleanAnalog can't tell which folders it was."
                             : "No folder changed by more than 100 MB. See Not explained in the other views.")
                            .font(Typo.callout).foregroundStyle(Palette.textTertiary)
                            .padding(Space.m).topHairline()
                    } else {
                        HistoryChangeList(rows: rows, home: home, selection: $selectedRow)
                    }
                    if let c = event.comparison {
                        Text("Folders compared: \(c.fromDate.formatted(date: .abbreviated, time: .shortened)) and \(c.toDate.formatted(date: .abbreviated, time: .shortened))."
                             + (event.cleanups.isEmpty ? "" : " CleanAnalog ran a cleanup that day."))
                            .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            .padding(.horizontal, Space.m).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .topHairline()
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
        .tideSurface(radius: Radius.card)
    }

    private var summary: String {
        let top = (event.freeChange < 0 ? event.comparison?.grew : event.comparison?.shrank) ?? []
        if top.isEmpty { return event.cleanups.isEmpty ? "Folders not compared" : "Cleanup with CleanAnalog" }
        return top.prefix(3).map { "\($0.name) \(HistoryFormat.signed($0.bytes))" }.joined(separator: " · ")
    }
}
