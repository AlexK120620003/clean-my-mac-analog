import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.8. List + detail drawer. Sample data until WP3 (AppInventoryService, leftover matching).
struct UninstallerView: View {
    enum Filter: String, CaseIterable { case all = "All apps", unused = "Unused 6+ months", large = "Large", homebrew = "Homebrew", appStore = "App Store" }

    @Environment(AppModel.self) private var app
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var selectedID: UUID? = SampleData.apps.first?.id
    @State private var leftoverSelection: Set<UUID> = []

    private var apps: [SampleData.InstalledApp] {
        SampleData.apps.filter { a in
            (search.isEmpty || a.name.localizedCaseInsensitiveContains(search)) && {
                switch filter {
                case .all: true
                case .unused: a.lastUsed < Date().addingTimeInterval(-180 * 86_400)
                case .large: a.appSize + a.dataSize > 1_000_000_000
                case .homebrew: a.source == .homebrew
                case .appStore: a.source == .appStore
                }
            }()
        }
        .sorted { $0.appSize + $0.dataSize > $1.appSize + $1.dataSize }
    }

    private var selected: SampleData.InstalledApp? { SampleData.apps.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Uninstaller", subtitle: "Remove apps together with their settings, caches and helpers.") {
                SampleDataTag()
            }
            HStack(spacing: 8) {
                FilterField("Search apps", text: $search).frame(width: 220)
                FilterMenu("Show", options: Filter.allCases.map { ($0, $0.rawValue) }, selection: $filter)
                Spacer()
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TableHeader(columns: [Column("App"), Column("Source", 90), Column("Last used", 90), Column("Size", 70, .trailing)])
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(apps) { a in
                                HoverRow(minHeight: 48, selected: a.id == selectedID) {
                                    Image(systemName: a.symbol).font(.system(size: 16)).foregroundStyle(a.isSystem ? Palette.textTertiary : Palette.viz1)
                                        .frame(width: 30, height: 30).background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: 7))
                                    VStack(alignment: .leading, spacing: 0) {
                                        HStack(spacing: 6) {
                                            Text(a.name).lineLimit(1)
                                            if a.isSystem { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Palette.textTertiary) }
                                        }
                                        Text("Version \(a.version)").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Tag(text: a.source.rawValue, tint: a.source.tagColor).frame(width: 90, alignment: .leading)
                                    Text(RelativeDay.string(a.lastUsed)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 90, alignment: .leading)
                                    Text(ByteFormat.string(a.appSize + a.dataSize)).monospacedDigit().frame(width: 70, alignment: .trailing)
                                }
                                .font(Typo.body)
                                .onTapGesture {
                                    selectedID = a.id
                                    leftoverSelection = Set(a.leftovers.filter(\.highConfidence).map(\.id))
                                }
                            }
                        }
                    }
                }
                .topHairline()
                if let selected { drawer(selected).frame(width: 340) }
            }
        }
        .onAppear { leftoverSelection = Set(selected?.leftovers.filter(\.highConfidence).map(\.id) ?? []) }
    }

    private func drawer(_ a: SampleData.InstalledApp) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack(spacing: 12) {
                        IconTile(a.symbol, size: 44, tint: Palette.viz1, background: Palette.fillTrack)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name).font(Typo.headline)
                            Text("\(a.version) · \(a.bundleID)").font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1)
                        }
                    }
                    HStack(spacing: Space.l) {
                        kv("App", ByteFormat.string(a.appSize))
                        kv("Data", ByteFormat.string(a.dataSize))
                        kv("Source", a.source.rawValue)
                    }
                    if a.isSystem {
                        InfoCallout("Apple system apps are protected by System Integrity Protection and cannot be removed.", symbol: "lock")
                    } else {
                        Text("Leftovers").font(Typo.bodyMedium)
                        if a.leftovers.isEmpty {
                            Text("No leftovers found.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        }
                        ForEach(a.leftovers) { l in
                            HStack(alignment: .top, spacing: 9) {
                                CACheckbox(isOn: leftoverSelection.contains(l.id)) {
                                    if leftoverSelection.contains(l.id) { leftoverSelection.remove(l.id) } else { leftoverSelection.insert(l.id) }
                                }
                                .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack {
                                        Text(l.location).font(Typo.body)
                                        Spacer()
                                        Text(ByteFormat.string(l.size)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                                    }
                                    Text(l.path).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                                    Text(l.highConfidence ? "High confidence: matches bundle ID" : "Low confidence: matched by name, check first")
                                        .font(.system(size: 11)).foregroundStyle(l.highConfidence ? Palette.riskSafe : Palette.riskReview)
                                }
                            }
                        }
                    }
                }
                .padding(Space.m)
            }
            if !a.isSystem {
                VStack(spacing: 8) {
                    if a.source == .homebrew {
                        Button { notWiredYet(app, "WP3") } label: { Label("Uninstall with Homebrew (recommended)", systemImage: "mug") }
                            .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
                    }
                    HStack(spacing: 8) {
                        Button("Reset") { notWiredYet(app, "WP3") }.buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
                            .help("Keep the app, remove its data")
                        Button { notWiredYet(app, "WP3") } label: { Label("Uninstall", systemImage: Symbol.trash) }
                            .buttonStyle(CAButtonStyle(a.source == .homebrew ? .secondary : .primary, size: .large, fullWidth: true))
                    }
                }
                .padding(Space.s)
                .topHairline()
            }
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }

    private func kv(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            Text(v).font(Typo.bodyMedium.monospacedDigit())
        }
    }
}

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
