import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.14. Sample data until WP8 (browser SQLite, TCC read-only, tccutil reset).
struct PrivacyView: View {
    @Environment(AppModel.self) private var app
    @State private var checked: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Privacy", subtitle: "Browsing traces, recent items, saved networks and what apps are allowed to access.") {
                SampleDataTag()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    PageSectionTitle(title: "Browsers", detail: "Clearing cookies signs you out of websites.")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(SampleData.browsers) { browser in browserCard(browser) }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            PageSectionTitle(title: "Saved Wi-Fi networks", detail: "Removing needs admin")
                            VStack(spacing: 0) {
                                ForEach(SampleData.wifiNetworks, id: \.self) { name in
                                    HoverRow(minHeight: 36) {
                                        Image(systemName: Symbol.network).foregroundStyle(Palette.textSecondary)
                                        Text(name).frame(maxWidth: .infinity, alignment: .leading)
                                        Button("Remove") { notWiredYet(app, "WP8") }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                                    }
                                    .font(Typo.body)
                                }
                            }
                            .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: "clock").foregroundStyle(Palette.textSecondary)
                                    Text("Recent items").font(Typo.bodyMedium)
                                    Spacer()
                                    Button("Clear") { notWiredYet(app, "WP8") }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                                }
                                Text("212 recent documents, apps and servers in the Apple menu and Finder.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            }
                            .card()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            PageSectionTitle(title: "App permissions", detail: "Read only; reset asks the app again")
                            VStack(spacing: 0) {
                                ForEach(SampleData.appPermissions, id: \.type) { perm in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Image(systemName: perm.symbol).foregroundStyle(Palette.textSecondary).frame(width: 18)
                                            Text(perm.type).font(Typo.bodyMedium)
                                            Spacer()
                                            Button("Open Settings") { SystemSettings.open(.privacy) }.buttonStyle(CAButtonStyle(.plain, size: .small))
                                        }
                                        WrapLayout(spacing: 5, lineSpacing: 5) {
                                            ForEach(perm.apps, id: \.self) { name in
                                                HStack(spacing: 4) {
                                                    Text(name)
                                                    Button { notWiredYet(app, "WP8") } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 9)) }
                                                        .buttonStyle(.plain).help("Reset permission")
                                                }
                                                .font(.system(size: 11.5))
                                                .padding(.horizontal, 8)
                                                .frame(height: 22)
                                                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.row))
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .bottomHairline()
                                }
                            }
                            .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                        }
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.gutter)
            }
        }
    }

    private func browserCard(_ b: SampleData.BrowserData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(b.symbol, tint: Palette.viz1, background: Palette.fillTrack)
                Text(b.name).font(Typo.bodyMedium)
                Spacer()
                if b.running {
                    Text("Must be closed").font(Typo.caption).foregroundStyle(Palette.riskReview)
                    Button("Quit \(b.name)") { notWiredYet(app, "WP8") }.buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            }
            ForEach(b.types, id: \.name) { t in
                let key = b.name + t.name
                HStack(spacing: 9) {
                    CACheckbox(isOn: checked.contains(key)) { if checked.contains(key) { checked.remove(key) } else { checked.insert(key) } }
                    Text(t.name).frame(maxWidth: .infinity, alignment: .leading)
                    Text(t.detail).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                }
                .font(Typo.body)
                .opacity(b.running ? 0.45 : 1)
                .disabled(b.running)
            }
            Button("Clear selected") { notWiredYet(app, "WP8") }
                .buttonStyle(CAButtonStyle(.primary, size: .small))
                .disabled(b.running || !b.types.contains { checked.contains(b.name + $0.name) })
                .padding(.top, 2)
        }
        .card()
    }
}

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
