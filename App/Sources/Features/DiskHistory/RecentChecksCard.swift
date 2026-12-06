import CleanCoreKit
import CleanUI
import SwiftUI

/// What the latest folder checks found, each against the one before: right after deleting
/// something and pressing Check folders, the top row says how much came back and from where,
/// however the files were deleted (Finder, Terminal, another app).
struct RecentChecksCard: View {
    let checks: [DiskComparison]
    let home: String
    @State private var open: Date?
    @State private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.smooth(duration: 0.35)) { collapsed.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Palette.accentText)
                    Text("Since the previous check").font(Typo.bodyMedium)
                    Text(summary).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .padding(.horizontal, Space.m)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !collapsed {
                // Scrolls inside a short card, so the chart below always keeps its room.
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(checks, id: \.toDate) { check in
                            CheckRow(check: check, home: home, expanded: open == check.toDate) {
                                withAnimation(.smooth(duration: 0.35)) { open = open == check.toDate ? nil : check.toDate }
                            }
                            .revealOnAppear(distance: 6)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 230)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
        .tideSurface(radius: Radius.card)
        .onAppear {
            open = checks.first?.toDate
            // An old check is history, not news: start folded so the chart keeps its room.
            collapsed = (checks.first.map { Date().timeIntervalSince($0.toDate) } ?? 0) > 1800
        }
        // A new check opens on top by itself.
        .onChange(of: checks.first?.toDate) { _, newest in
            withAnimation(.smooth(duration: 0.35)) { open = newest; collapsed = false }
        }
    }

    private var summary: String {
        let freed = checks.reduce(Int64(0)) { $0 - $1.freeLost }
        let span = checks.count == 1 ? "1 check" : "\(checks.count) checks"
        return "\(span) in the last day, \(HistoryFormat.signed(freed)) free space in all"
    }
}

private struct CheckRow: View {
    let check: DiskComparison
    let home: String
    let expanded: Bool
    let toggle: () -> Void
    @State private var selection: String?

    private var freed: Int64 { -check.freeLost }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    Text(check.toDate.formatted(date: .omitted, time: .shortened))
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .frame(width: 64, alignment: .leading)
                    Text(HistoryFormat.signed(freed))
                        .font(Typo.number(17))
                        .foregroundStyle(freed > 0 ? Palette.accentText : freed < 0 ? Palette.riskCaution : Palette.textSecondary)
                        .frame(width: 96, alignment: .leading)
                    Text(headline).font(Typo.callout).foregroundStyle(Palette.textSecondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("since " + check.fromDate.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, Space.m)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .topHairline()
            .accessibilityLabel("Check at \(check.toDate.formatted(date: .omitted, time: .shortened)), \(HistoryFormat.signed(freed)) free space")
            if expanded {
                let rows = check.rows(limit: 5, home: home)
                if rows.isEmpty {
                    Text("No folder changed by more than 100 MB.").font(Typo.callout).foregroundStyle(Palette.textTertiary)
                        .padding(.horizontal, Space.m).padding(.vertical, 10).topHairline()
                } else {
                    HistoryChangeList(rows: rows, home: home, selection: $selection)
                        .background(Palette.fillTrack.opacity(0.35))
                }
            }
        }
    }

    /// "Claude virtual machine −12.2 GB · Programs −8 GB", the side that moved free space most.
    private var headline: String {
        let side = (freed >= 0 ? check.shrank : check.grew).sorted { abs($0.bytes) > abs($1.bytes) }
        if side.isEmpty { return abs(freed) < 100_000_000 ? "No noticeable change" : "Not in the measured folders" }
        return side.prefix(3).map { "\($0.name) \(HistoryFormat.signed($0.bytes))" }.joined(separator: " · ")
    }
}
