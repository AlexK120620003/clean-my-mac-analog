import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.11. Sample data until WP4 (launchd plists, sfltool dumpbtm, SecStaticCode).
struct StartupItemsView: View {
    @Environment(AppModel.self) private var app
    @State private var login = SampleData.loginItems
    @State private var background = SampleData.backgroundItems
    @State private var system = SampleData.systemItems
    @State private var selectedID: UUID?

    private var all: [SampleData.StartupItem] { login + background + system }
    private var selected: SampleData.StartupItem? { all.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Startup Items", subtitle: "Everything that starts on its own: login items, background agents and system daemons.") {
                SampleDataTag()
                Button { SystemSettings.open(.loginItems) } label: { Label("Login Items settings", systemImage: Symbol.reveal) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        section("Login Items", "Apps that open when you log in", $login)
                        section("Background Items", "User launch agents in ~/Library/LaunchAgents", $background)
                        section("System Agents & Daemons", "Run for all users, changing them needs admin", $system, admin: true)
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.vertical, Space.m)
                }
                .topHairline()
                if let selected { drawer(selected).frame(width: 330) }
            }
        }
    }

    private func section(_ title: String, _ detail: String, _ items: Binding<[SampleData.StartupItem]>, admin: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PageSectionTitle(title: title, detail: detail)
                if admin { AdminTag() }
            }
            VStack(spacing: 0) {
                ForEach(items) { $item in
                    HoverRow(minHeight: 52, selected: item.id == selectedID) {
                        Image(systemName: item.symbol).font(.system(size: 15)).foregroundStyle(Palette.viz1)
                            .frame(width: 30, height: 30).background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.name).lineLimit(1)
                                if item.isNew { Tag(text: "New", tint: Palette.accentText, background: Palette.accentSoft) }
                                if item.broken { Tag(text: "Broken", symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft) }
                            }
                            HStack(spacing: 8) {
                                Text(item.developer)
                                SignatureLabel(signature: item.signature)
                            }
                            .font(Typo.caption)
                            .foregroundStyle(Palette.textTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.runsAt).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 90, alignment: .leading)
                        if item.managedBySystemSettings {
                            Button("Manage in System Settings") { SystemSettings.open(.loginItems) }
                                .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.accentText).frame(width: 160, alignment: .trailing)
                        } else {
                            Toggle("", isOn: $item.enabled).toggleStyle(CAToggleStyle()).labelsHidden().frame(width: 160, alignment: .trailing)
                        }
                    }
                    .font(Typo.body)
                    .onTapGesture { selectedID = item.id }
                }
            }
            .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        }
    }

    private func drawer(_ item: SampleData.StartupItem) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: 12) {
                IconTile(item.symbol, size: 40, tint: Palette.viz1, background: Palette.fillTrack)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(Typo.headline)
                    SignatureLabel(signature: item.signature)
                }
                Spacer()
                Button { selectedID = nil } label: { Image(systemName: "xmark").foregroundStyle(Palette.textTertiary) }.buttonStyle(.plain)
            }
            detail("Label", item.label)
            detail("Property list", item.plistPath)
            detail("Executable", item.executable)
            detail("Arguments", item.arguments.isEmpty ? "None" : item.arguments.joined(separator: " "))
            detail("Runs", item.runsAt)
            if item.broken {
                InfoCallout("The executable this item points to is missing. It fails at every login and can be removed safely.",
                            symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
            }
            Spacer()
            HStack(spacing: 8) {
                Button { notWiredYet(app, "WP4") } label: { Label("Reveal", systemImage: Symbol.reveal) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
                Button { notWiredYet(app, "WP4") } label: { Label("Remove", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
                    .disabled(item.managedBySystemSettings)
            }
        }
        .padding(Space.m)
        .frame(maxHeight: .infinity)
        .background(Palette.backgroundSidebar)
        .leadingHairline()
        .topHairline()
    }

    private func detail(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            Text(v).font(Typo.monoSmall).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
        }
    }
}
