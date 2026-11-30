import CleanCoreKit
import CleanUI
import SwiftUI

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
