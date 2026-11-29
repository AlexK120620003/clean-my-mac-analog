import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.7. Sample data until WP2/WP13 (kMDItemWhereFroms, installer matching).
struct DownloadsView: View {
    enum Tab: Hashable { case downloads, installers }

    @Environment(AppModel.self) private var app
    @State private var tab: Tab = .downloads
    @State private var selection: Set<UUID> = []

    private var rows: [SampleData.Download] { tab == .downloads ? SampleData.downloads : SampleData.installers }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Downloads & Installers", subtitle: "Files you downloaded, and installers for apps you already have.") {
                SampleDataTag()
                SegmentedPill([(Tab.downloads, "Downloads", nil), (Tab.installers, "Installers", nil)], selection: $tab)
            }
            TableHeader(columns: [Column("Name"), Column(tab == .downloads ? "Source" : "Already installed", 170), Column("Downloaded", 110), Column("Size", 80, .trailing)], leadingInset: 15)
                .topHairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { d in
                        HoverRow(minHeight: 44, selected: selection.contains(d.id)) {
                            CACheckbox(isOn: selection.contains(d.id)) { toggle(d.id) }
                            Image(systemName: d.symbol).foregroundStyle(Palette.viz1).frame(width: 20)
                            Text(d.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Group {
                                if tab == .installers {
                                    if let app = d.installedApp {
                                        Label(app, systemImage: "checkmark").labelStyle(TightLabelStyle()).foregroundStyle(Palette.riskSafe)
                                    } else {
                                        Text("Not installed").foregroundStyle(Palette.textTertiary)
                                    }
                                } else {
                                    Text(d.source).foregroundStyle(Palette.textSecondary)
                                }
                            }
                            .font(Typo.caption)
                            .frame(width: 170, alignment: .leading)
                            Text(RelativeDay.string(d.date)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 110, alignment: .leading)
                            Text(ByteFormat.string(d.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
                        }
                        .font(Typo.body)
                        .onTapGesture { toggle(d.id) }
                    }
                }
            }
            SelectionFooter(summary: Text("Selected ") + Text(CountFormat.items(selection.count)).fontWeight(.medium),
                            note: tab == .installers ? "Installers for apps you already have are safe to remove." : "Files go to Trash.") {
                Button { notWiredYet(app, "WP13") } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(selection.isEmpty)
            }
        }
    }

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }
}

/// Brief 5.16. Sample data until WP13 (brctl evict, File Provider).
struct CloudView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Cloud", subtitle: "Cloud folders on this Mac: how much is downloaded locally versus kept in the cloud.") {
                SampleDataTag()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(SampleData.cloudFolders) { f in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    IconTile(f.symbol)
                                    Text(f.name).font(Typo.bodyMedium)
                                    Spacer()
                                    Text(f.status).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(ByteFormat.string(f.local)).font(Typo.number(22))
                                    Text("on this Mac of \(ByteFormat.string(f.cloud)) in the cloud").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                                }
                                MeterBar(Double(f.local) / Double(f.cloud), height: 6)
                            }
                            .card()
                        }
                    }
                    PageSectionTitle(title: "Large files downloaded locally", detail: "Removing the download keeps the file in the cloud.")
                    VStack(spacing: 0) {
                        ForEach(Array(SampleData.cloudLargeLocal.enumerated()), id: \.offset) { _, item in
                            HoverRow(minHeight: 44) {
                                Image(systemName: "icloud.and.arrow.down").foregroundStyle(Palette.viz1).frame(width: 20)
                                Text(item.name).frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.provider).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(width: 120, alignment: .leading)
                                Text(ByteFormat.string(item.size)).monospacedDigit().frame(width: 70, alignment: .trailing)
                                Button("Remove download") { notWiredYet(app, "WP13") }
                                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
                            }
                            .font(Typo.body)
                        }
                    }
                    .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.gutter)
            }
        }
    }
}
