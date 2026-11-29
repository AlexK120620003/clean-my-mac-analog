import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

// Privacy (brief 5.14) lives in Features/Privacy (WP8).

/// Brief 5.15. Sample data until WP10 (csrutil, spctl, fdesetup, KnockKnock-style audit).
struct SecurityView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Security", subtitle: "Protection status and everything that persists on this Mac.") {
                SampleDataTag()
                Button { notWiredYet(app, "WP10") } label: { Label("Recheck", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    InfoCallout("This is an audit, not an antivirus. macOS already runs XProtect; this screen shows what is set up to run and whether it is signed.",
                                symbol: Symbol.security)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(SampleData.protection) { p in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: p.ok ? Symbol.checkCircleFill : "exclamationmark.circle.fill")
                                        .foregroundStyle(p.ok ? Palette.riskSafe : Palette.riskReview)
                                    Text(p.name).font(Typo.bodyMedium).lineLimit(1)
                                }
                                Text(p.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
                            .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                        }
                    }
                    PageSectionTitle(title: "Persistence audit", detail: "Auto-starting items, extensions and profiles")
                    VStack(spacing: 0) {
                        TableHeader(columns: [Column("Item"), Column("Kind", 140), Column("Signature", 160), Column("", 110, .trailing)])
                        ForEach(SampleData.persistence) { item in
                            HoverRow(minHeight: 48) {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(item.name)
                                        if item.signature == .unsigned {
                                            Tag(text: "Unsigned", symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
                                        }
                                    }
                                    Text(item.path).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.kind).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 140, alignment: .leading)
                                SignatureLabel(signature: item.signature).frame(width: 160, alignment: .leading)
                                Button("Check online") { notWiredYet(app, "WP10") }
                                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
                                    .help("Looks up the file hash in MalwareBazaar. Only the hash is sent.")
                                    .frame(width: 110, alignment: .trailing)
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
