import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.9. Sample data until WP9 (Sparkle appcasts, brew outdated, mas).
struct UpdatesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Updates", subtitle: "Newer versions of your apps. CleanAnalog never updates silently.") {
                SampleDataTag()
                Button { notWiredYet(app, "WP9") } label: { Label("Check again", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(spacing: 10) {
                        Image(systemName: "apple.logo").foregroundStyle(Palette.textSecondary)
                        Text("macOS 27.2 is up to date").font(Typo.body)
                        Spacer()
                        Text("Checked today, 9:41").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                    .card(padding: 14)
                    ForEach(SampleData.updates) { u in
                        HStack(alignment: .top, spacing: 12) {
                            IconTile(u.symbol, size: 36, tint: Palette.viz1, background: Palette.fillTrack)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(u.name).font(Typo.bodyMedium)
                                    Tag(text: u.source)
                                }
                                HStack(spacing: 6) {
                                    Text(u.installed).foregroundStyle(Palette.textTertiary)
                                    Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Palette.textTertiary)
                                    Text(u.available).foregroundStyle(Palette.accentText)
                                }
                                .font(Typo.caption.monospacedDigit())
                                Text(u.notes).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Button(u.source == "Homebrew" ? "Update with Homebrew" : u.source == "App Store" ? "Open in App Store" : "Open app to update") {
                                notWiredYet(app, "WP9")
                            }
                            .buttonStyle(CAButtonStyle(u.source == "Homebrew" ? .primary : .secondary))
                        }
                        .card()
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.gutter)
            }
        }
    }
}

/// Brief 5.10. Sample data until WP9 (orphan matching with confidence).
struct LeftoversView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Leftovers", subtitle: "Data from apps that are no longer installed.") {
                SampleDataTag()
            }
            InfoCallout("Matching is a guess. Shared frameworks and group containers can look orphaned while another app still uses them, so nothing is selected for you.",
                        symbol: Symbol.riskCaution, tint: Palette.riskReview, background: Palette.riskReviewSoft)
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.s)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(SampleData.orphans) { g in
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 10) {
                                Image(systemName: Symbol.leftovers).foregroundStyle(Palette.textSecondary)
                                Text(g.app).font(Typo.bodyMedium)
                                Tag(text: g.highConfidence ? "High confidence" : "Low confidence",
                                    tint: g.highConfidence ? Palette.riskSafe : Palette.riskReview,
                                    background: g.highConfidence ? Palette.riskSafeSoft : Palette.riskReviewSoft)
                                Spacer()
                                Text(ByteFormat.string(g.size)).font(Typo.body.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                            }
                            .padding(.bottom, 8)
                            ForEach(g.items, id: \.path) { item in
                                HStack(spacing: 10) {
                                    CACheckbox(isOn: selection.contains(item.path)) {
                                        if selection.contains(item.path) { selection.remove(item.path) } else { selection.insert(item.path) }
                                    }
                                    Text(item.path).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(ByteFormat.string(item.size)).font(Typo.caption.monospacedDigit())
                                }
                                .frame(height: 28)
                                .topHairline()
                            }
                        }
                        .card()
                    }
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.m)
            }
            SelectionFooter(summary: Text("Selected ") + Text(CountFormat.items(selection.count)).fontWeight(.medium), note: "Leftovers go to Trash.") {
                Button { notWiredYet(app, "WP9") } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(selection.isEmpty)
            }
        }
    }
}
