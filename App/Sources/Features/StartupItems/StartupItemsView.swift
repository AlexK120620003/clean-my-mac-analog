import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.11. launchd plists, `sfltool dumpbtm` and `SecStaticCode` (WP4).
struct StartupItemsView: View {
    @Environment(AppModel.self) private var app

    private var model: StartupModel { app.startup }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Startup Items", subtitle: "Everything that starts on its own: login items, background agents and system daemons.", meta: meta) {
                Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
                    .disabled(model.isLoading)
                Button { SystemSettings.open(.loginItems) } label: { Label("Login Items settings", systemImage: Symbol.reveal) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        if model.isLoading && !model.hasLoaded {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Reading launchd and checking signatures…").font(Typo.body).foregroundStyle(Palette.textSecondary)
                            }
                            .padding(.top, Space.m)
                        } else {
                            section(.loginItems, "Login Items", "Apps that open when you log in")
                            section(.backgroundItems, "Background Items", "Launch agents that run in your session")
                            section(.system, "System Agents & Daemons", "Run as root for all users, changing them needs admin", admin: true)
                        }
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.vertical, Space.m)
                }
                .topHairline()
                if let selected = model.selected { StartupDrawer(item: selected, model: model).frame(width: 330) }
            }
        }
        .task(id: app.env.isDemo) { await model.loadIfNeeded() }
        .confirmationDialog(
            model.pendingToggle.map { "Turn \($0.enabled ? "on" : "off") \($0.item.name)?" } ?? "",
            isPresented: Binding(get: { model.pendingToggle != nil }, set: { if !$0 { model.pendingToggle = nil } }),
            presenting: model.pendingToggle
        ) { pending in
            Button(pending.enabled ? "Turn On" : "Turn Off") { Task { await model.confirmPendingToggle(app: app) } }
            Button("Cancel", role: .cancel) { model.pendingToggle = nil }
        } message: { pending in
            Text(toggleMessage(pending))
        }
    }

    private func toggleMessage(_ pending: StartupModel.PendingToggle) -> String {
        let command = pending.enabled ? "launchctl enable and load" : "launchctl disable and unload"
        let effect = pending.enabled ? "It starts now and at every login." : "It stops now and does not start at login until you turn it back on."
        let admin = pending.item.requiresAdmin ? " macOS asks for your password." : ""
        return "\(effect) CleanAnalog runs \(command) for \(pending.item.label).\(admin)"
    }

    private var meta: String? {
        guard model.hasLoaded else { return nil }
        let broken = model.brokenCount
        return "\(model.items.count) items" + (broken > 0 ? ", \(broken) broken" : "")
    }

    @ViewBuilder
    private func section(_ section: StartupSection, _ title: String, _ detail: String, admin: Bool = false) -> some View {
        let items = model.items(in: section)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                PageSectionTitle(title: title, detail: detail)
                if admin { AdminTag() }
            }
            if section == .loginItems, !model.btmStatus.isLoaded {
                btmCallout
            }
            if items.isEmpty {
                if section != .loginItems || model.btmStatus.isLoaded {
                    Text("Nothing here.").font(Typo.caption).foregroundStyle(Palette.textTertiary).padding(.vertical, 4)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in row(item) }
                }
                .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                .clipShape(RoundedRectangle(cornerRadius: Radius.card))
            }
        }
    }

    /// macOS keeps login items in the Background Task Management database. Reading it needs
    /// root on current releases, so we say so plainly and offer the password prompt.
    private var btmCallout: some View {
        let text: String = switch model.btmStatus {
        case .failed(let reason): "Could not read the list of login items (\(reason)). Background agents below are complete."
        case .cancelled: "The password prompt was cancelled. Login items stay hidden until you unlock them."
        default: "macOS keeps login items in a database only an administrator can read. Background agents below are complete without it."
        }
        return VStack(alignment: .leading, spacing: 10) {
            InfoCallout(text, symbol: Symbol.admin, tint: Palette.textSecondary, background: Palette.fillTrack)
            HStack(spacing: 8) {
                Button { Task { await model.unlockLoginItems() } } label: { Label("Show login items", systemImage: Symbol.admin) }
                    .buttonStyle(CAButtonStyle(.primary, size: .small))
                    .disabled(model.isLoading)
                Button("Open Login Items settings") { SystemSettings.open(.loginItems) }
                    .buttonStyle(CAButtonStyle(.plain, size: .small))
            }
        }
    }

    private func row(_ item: StartupItem) -> some View {
        HoverRow(minHeight: 52, selected: item.id == model.selectedID) {
            StartupIcon(item: item, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                    if model.newIDs.contains(item.id) { Tag(text: "New", tint: Palette.accentText, background: Palette.accentSoft) }
                    if item.isBroken { Tag(text: "Broken", symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft) }
                    if item.problem != nil { Tag(text: "Unreadable", symbol: Symbol.riskReview, tint: Palette.riskReview, background: Palette.riskReviewSoft) }
                }
                HStack(spacing: 8) {
                    Text(item.developer ?? "Unknown developer").lineLimit(1).truncationMode(.tail)
                    CodeSignatureLabel(signature: item.signature.signature).fixedSize()
                }
                .help("\(item.developer ?? "Unknown developer") · \(item.signature.signature.displayName)")
                .font(Typo.caption)
                .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.runsAtText).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(width: 110, alignment: .leading)
                .help(item.runsAtText)
            trailing(item).frame(width: 160, alignment: .trailing)
        }
        .font(Typo.body)
        .onTapGesture { model.selectedID = item.id }
    }

    @ViewBuilder
    private func trailing(_ item: StartupItem) -> some View {
        if item.managedBySystemSettings {
            Button("Manage in System Settings") { SystemSettings.open(.loginItems) }
                .buttonStyle(.plain).font(Typo.caption).foregroundStyle(Palette.accentText)
                .help(item.allowedInBackground == false ? "Turned off under Allow in the Background" : "Only System Settings can switch this item")
        } else if model.busyIDs.contains(item.id) {
            ProgressView().controlSize(.small)
        } else {
            Toggle("", isOn: Binding(
                get: { item.isActive },
                set: { newValue in model.requestToggle(newValue, item: item, app: app) }
            ))
            .toggleStyle(CAToggleStyle())
            .labelsHidden()
            .disabled(!item.canToggle)
            .help(item.requiresAdmin ? "Asks for your password" : "")
        }
    }
}

/// Right-hand detail panel (brief, component 13).
private struct StartupDrawer: View {
    @Environment(AppModel.self) private var app
    let item: StartupItem
    let model: StartupModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: 12) {
                StartupIcon(item: item, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(Typo.headline).lineLimit(2)
                    CodeSignatureLabel(signature: item.signature.signature)
                }
                Spacer()
                Button { model.selectedID = nil } label: { Image(systemName: "xmark").foregroundStyle(Palette.textTertiary) }.buttonStyle(.plain)
                    .accessibilityLabel("Close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s) {
                    detail("Kind", item.kind.displayName)
                    detail("Label", item.label)
                    if let plist = item.plistURL { detail("Property list", plist.path) }
                    detail("Executable", (item.executableURL?.path ?? "Not specified") + (item.isBroken ? " (missing)" : ""))
                    if !item.arguments.isEmpty { detail("Arguments", item.arguments.joined(separator: " ")) }
                    detail("Runs", item.runsAtText)
                    if let developer = item.developer { detail("Developer", developer) }
                    if let team = item.signature.teamID { detail("Team ID", team) }
                    if let bundle = item.bundleIdentifier { detail("Bundle ID", bundle) }
                }
            }
            callouts
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button { reveal() } label: { Label("Reveal", systemImage: Symbol.reveal) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large, fullWidth: true))
                    .disabled(revealURL == nil)
                Button { Task { await model.remove(item, app: app) } } label: { Label("Remove", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large, fullWidth: true))
                    .disabled(!item.canRemove)
                    .help(item.canRemove ? "Moves the property list to the Trash" : removeHelp)
            }
        }
        .padding(Space.m)
        .frame(maxHeight: .infinity)
        .background(Palette.backgroundSidebar)
        .leadingHairline()
        .topHairline()
    }

    @ViewBuilder
    private var callouts: some View {
        if item.isBroken {
            InfoCallout("The program this item points to is missing. It fails every time it loads and can be removed safely.",
                        symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
        }
        if let problem = item.problem {
            InfoCallout("\(problem). launchd ignores it as well.", symbol: Symbol.riskReview, tint: Palette.riskReview, background: Palette.riskReviewSoft)
        }
        if item.signature.signature.isSuspicious, !item.isBroken {
            InfoCallout("\(item.signature.signature.displayName): macOS cannot tell who made this program. Keep it only if you know where it came from.",
                        symbol: Symbol.riskReview, tint: Palette.riskReview, background: Palette.riskReviewSoft)
        }
        if item.allowedInBackground == false {
            InfoCallout("Turned off in System Settings > General > Login Items > Allow in the Background. Switch it back on there.",
                        symbol: "info.circle")
        } else if item.kind == .loginItem || item.kind == .appService {
            InfoCallout("Registered by the app through macOS. Only System Settings can switch it, or the app's own settings.",
                        symbol: "info.circle")
        }
    }

    private var removeHelp: String {
        switch item.kind {
        case .loginItem, .appService: "Remove it in System Settings or uninstall the app"
        case .globalAgent, .daemon: "Installed for all users; remove it with the app's uninstaller"
        case .userAgent: "Not available"
        }
    }

    private var revealURL: URL? {
        if let plist = item.plistURL, FileManager.default.fileExists(atPath: plist.path) { return plist }
        if let app = item.appURL, FileManager.default.fileExists(atPath: app.path) { return app }
        return nil
    }

    private func reveal() {
        if let url = revealURL { Finder.reveal([url]) }
    }

    private func detail(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            Text(value).font(Typo.monoSmall).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
        }
    }
}

/// App icon when the item belongs to an app, otherwise a symbol for its kind.
private struct StartupIcon: View {
    let item: StartupItem
    let size: CGFloat

    var body: some View {
        if let app = item.appURL, Self.hasIcon(app) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size * 0.5))
                .foregroundStyle(item.isBroken ? Palette.riskCaution : Palette.viz1)
                .frame(width: size, height: size)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: size * 0.23))
        }
    }

    /// Helper apps often ship without an icon, and Finder then draws a blank square.
    @MainActor private static var iconCache: [String: Bool] = [:]

    @MainActor static func hasIcon(_ app: URL) -> Bool {
        if let cached = iconCache[app.path] { return cached }
        let info = Bundle(url: app)?.infoDictionary ?? [:]
        let declared = ["CFBundleIconFile", "CFBundleIconName", "CFBundleIcons"].contains { key in
            (info[key] as? String).map { !$0.isEmpty } ?? (info[key] != nil)
        }
        iconCache[app.path] = declared
        return declared
    }

    private var symbol: String {
        if item.isBroken { return "questionmark.app" }
        switch item.kind {
        case .loginItem: return "app"
        case .userAgent, .globalAgent, .appService: return "gearshape.2"
        case .daemon: return "server.rack"
        }
    }
}

/// Signature status from `SecStaticCode` (shared with the Security screen once WP10 adopts it).
struct CodeSignatureLabel: View {
    let signature: CodeSignature

    var body: some View {
        let (symbol, color): (String, Color) = switch signature {
        case .apple, .notarized: ("checkmark.seal", Palette.riskSafe)
        case .developerID, .signed: ("checkmark", Palette.textSecondary)
        case .adHoc, .unsigned, .invalid: ("exclamationmark.triangle", Palette.riskCaution)
        case .unknown: ("questionmark.circle", Palette.textTertiary)
        }
        Label(signature.displayName, systemImage: symbol)
            .labelStyle(TightLabelStyle())
            .font(Typo.caption)
            .foregroundStyle(color)
    }
}
