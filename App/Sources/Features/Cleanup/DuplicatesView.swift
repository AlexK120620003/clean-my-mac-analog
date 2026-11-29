import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.6. Sample data until WP7 (staged hashing, Vision feature prints).
struct DuplicatesView: View {
    enum Tab: Hashable { case duplicates, similar }
    enum Rule: String, CaseIterable { case newest = "Keep newest", oldest = "Keep oldest", folder = "Keep in ~/Documents" }

    @Environment(AppModel.self) private var app
    @State private var tab: Tab = .duplicates
    @State private var rule: Rule = .newest
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Duplicates", subtitle: "Identical files in more than one place, and photos that look alike.") {
                SampleDataTag()
                SegmentedPill([(Tab.duplicates, "Duplicates", nil), (Tab.similar, "Similar Photos", nil)], selection: $tab)
            }
            if tab == .duplicates { duplicates } else { similar }
        }
    }

    private var duplicates: some View {
        VStack(spacing: 0) {
            HStack {
                InfoCallout("Your Photos library is managed by Photos and is never scanned here. Photos has its own Duplicates album. APFS clones look like duplicates but removing one frees almost nothing.")
                FilterMenu("Auto-select", options: Rule.allCases.map { ($0, $0.rawValue) }, selection: $rule)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)
            TableHeader(columns: [Column("Group"), Column("Copies", 70, .trailing), Column("Wasted", 80, .trailing)], leadingInset: 18)
                .topHairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(SampleData.duplicates) { group in
                        let open = expanded.contains(group.id)
                        HoverRow(minHeight: 44) {
                            Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Palette.textTertiary).frame(width: 18)
                            Image(systemName: group.symbol).foregroundStyle(Palette.viz1).frame(width: 20)
                            Text(group.name).frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(group.copies.count)").monospacedDigit().frame(width: 70, alignment: .trailing)
                            Text(ByteFormat.string(group.wasted)).monospacedDigit().frame(width: 80, alignment: .trailing)
                        }
                        .font(Typo.body)
                        .onTapGesture { if open { expanded.remove(group.id) } else { expanded.insert(group.id) } }
                        if open {
                            ForEach(Array(group.copies.enumerated()), id: \.offset) { index, copy in
                                let keep = keepIndex(group) == index
                                HStack(spacing: 12) {
                                    Color.clear.frame(width: 18)
                                    CACheckbox(isOn: !keep) {}
                                    Text(copy.path).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                                    if keep { Tag(text: "Keep", tint: Palette.riskSafe, background: Palette.riskSafeSoft) }
                                    Text(copy.date.formatted(date: .abbreviated, time: .omitted)).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(width: 110, alignment: .trailing)
                                }
                                .padding(.horizontal, Space.l)
                                .frame(height: 32)
                                .background(Palette.fillTrack.opacity(0.5))
                                .bottomHairline()
                            }
                        }
                    }
                }
            }
            SelectionFooter(summary: Text("About ") + Text(ByteFormat.string(SampleData.duplicates.reduce(0) { $0 + $1.wasted })).fontWeight(.medium) + Text(" in extra copies"),
                            note: "One copy of every file is always kept.") {
                Button { notWiredYet(app, "WP7") } label: { Label("Move extra copies to Trash", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
            }
        }
    }

    private func keepIndex(_ g: SampleData.DuplicateGroup) -> Int {
        let dates = g.copies.map(\.date)
        switch rule {
        case .newest: return dates.indices.max { dates[$0] < dates[$1] } ?? 0
        case .oldest: return dates.indices.min { dates[$0] < dates[$1] } ?? 0
        case .folder: return g.copies.firstIndex { $0.path.hasPrefix("~/Documents") } ?? 0
        }
    }

    private var similar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                InfoCallout("Similar photos are grouped by how they look, not by bytes. CleanAnalog suggests the sharpest one to keep; you choose.")
                ForEach(0..<2) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        PageSectionTitle(title: group == 0 ? "Sunset at Howth, 4 shots" : "Team photo, 3 shots", detail: group == 0 ? "18 MB" : "11 MB")
                        HStack(spacing: 10) {
                            ForEach(0..<(group == 0 ? 4 : 3), id: \.self) { i in
                                VStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: Radius.button)
                                        .fill(LinearGradient(colors: [Palette.viz3, Palette.viz1.opacity(0.6 + Double(i) * 0.1)], startPoint: .top, endPoint: .bottom))
                                        .overlay(Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Palette.textPrimary.opacity(0.5)))
                                        .overlay(RoundedRectangle(cornerRadius: Radius.button).strokeBorder(i == 1 ? Palette.riskSafe : .clear, lineWidth: 2))
                                        .frame(height: 120)
                                    HStack {
                                        Text("IMG_41\(20 + i).HEIC").font(Typo.caption)
                                        Spacer()
                                        if i == 1 { Tag(text: "Keep best", tint: Palette.riskSafe, background: Palette.riskSafeSoft) }
                                    }
                                }
                            }
                        }
                    }
                    .card()
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.gutter)
        }
    }
}
