import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// App Permissions: which apps may use the camera, microphone, screen, files and other
/// protected data (TCC), by app or by permission. Read-only view of macOS's decisions; changes
/// go through System Settings, reset makes an app ask again.
struct AppPermissionsView: View {
    @Environment(AppModel.self) private var app

    private var model: AppPermissionsModel { app.permissions }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("App Permissions", subtitle: "What each app is allowed to use, and where to change it.", meta: meta) {
                    Button { model.openPrivacySettings() } label: { Label("Privacy & Security", systemImage: Symbol.reveal) }
                        .buttonStyle(CAButtonStyle(.secondary))
                    Button { app.refreshSystemState(); Task { await model.reload() } } label: { Label("Rescan", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                        .disabled(model.isLoading || model.isResetting)
                }
                if needsFullDiskAccess {
                    PermissionCallout(message: "macOS hides the permission lists until CleanAnalog has it.", action: app.openFullDiskAccess)
                        .padding(.horizontal, Space.gutter)
                        .padding(.bottom, 14)
                } else if let hiddenText {
                    InfoCallout(hiddenText)
                        .padding(.horizontal, Space.gutter)
                        .padding(.bottom, 14)
                }
                content
            }
            if let request = model.pending {
                PermissionResetDialog(request: request, dryRun: app.settings.dryRun)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.pending)
        .task {
            app.refreshSystemState()
            await model.loadIfNeeded()
        }
    }

    private var meta: String? {
        if model.isLoading { return "Reading…" }
        guard let date = model.lastScan, model.snapshot != nil else { return nil }
        return "\(model.allApps.count) apps, \(model.grantedCount) with access · read \(date.formatted(.relative(presentation: .named)))"
            + (app.env.isDemo ? " · demo data" : "")
    }

    /// Banner rule: only claim Full Disk Access is off when the Settings probe says so.
    private var needsFullDiskAccess: Bool {
        guard let snapshot = model.snapshot, app.fullDiskAccess != .granted else { return false }
        return snapshot.needsFullDiskAccess
    }

    /// What macOS kept from us even with access granted (macOS 27 hides the user's own list).
    private var hiddenText: String? {
        guard let snapshot = model.snapshot else { return nil }
        let user = snapshot.userError != nil
        let system = snapshot.systemError != nil
        if user && system { return "macOS keeps the permission lists private on this Mac. Open each one from By permission." }
        if user {
            return "macOS keeps your account's permissions (Camera, Microphone, Photos, Files and Folders and others) private, "
                + "so only system-wide ones are listed. Open the others from By permission."
        }
        if system {
            return "macOS keeps the system-wide list (Screen Recording, Full Disk Access, Accessibility) private. Open it from By permission."
        }
        return nil
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = model.snapshot {
            if snapshot.entries.isEmpty && snapshot.hiddenPanes.isEmpty {
                EmptyStateView(symbol: snapshot.userError == nil ? Symbol.checkCircle : "lock",
                               title: snapshot.userError == nil ? "No permissions yet" : "Permissions are not readable",
                               message: snapshot.userError == nil ? "No app has asked for a protected permission on this Mac."
                                   : "Allow Full Disk Access for CleanAnalog, then rescan.",
                               actionTitle: "Rescan", action: { Task { await model.reload() } })
                    .topHairline()
            } else {
                VStack(spacing: 0) {
                    filterBar
                    HStack(spacing: 0) {
                        switch model.mode {
                        case .apps:
                            appList
                            if let selected = model.selectedApp {
                                AppPermissionsDrawer(permissions: selected).frame(width: 360)
                            }
                        case .services:
                            serviceList
                            if let group = model.selectedGroup {
                                ServicePermissionsDrawer(group: group).frame(width: 360)
                            }
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Reading app permissions…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var filterBar: some View {
        @Bindable var model = app.permissions
        return HStack(spacing: 8) {
            SegmentedPill([(AppPermissionsModel.Mode.apps, "By app", nil), (.services, "By permission", nil)], selection: $model.mode)
            FilterField(model.mode == .apps ? "Search apps or permissions" : "Search permissions or apps", text: $model.query.search)
                .frame(width: 220)
            if model.mode == .apps {
                FilterMenu("Show", options: AppPermissionsQuery.Filter.allCases.map { ($0, $0.rawValue) }, selection: $model.query.filter)
            }
            Spacer()
            if model.isResetting {
                ProgressView().controlSize(.small)
                Text("Resetting…").font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    // MARK: By app

    private var appList: some View {
        VStack(spacing: 0) {
            TableHeader(columns: [Column("App"), Column("Can use", 150), Column("Allowed", 64, .trailing)])
            let apps = model.visibleApps
            if apps.isEmpty {
                EmptyStateView(symbol: Symbol.search, title: "No apps match", message: "Try another filter or search.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(apps) { permissions in
                            let selected = permissions.client == model.selectedClient
                            HoverRow(minHeight: 46, selected: selected) { appRow(permissions) }
                                .onTapGesture { model.selectedClient = permissions.client }
                                .accessibleRow(isSelected: selected) { model.selectedClient = permissions.client }
                        }
                    }
                }
            }
        }
        .topHairline()
    }

    @ViewBuilder
    private func appRow(_ permissions: TCCAppPermissions) -> some View {
        ClientIcon(permissions: permissions, size: 28)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(model.name(for: permissions)).font(Typo.body).lineLimit(1)
                if !model.isInstalled(permissions) {
                    Tag(text: "Not installed", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                } else if permissions.clientIsPath {
                    Tag(text: "Command line tool")
                }
            }
            Text(permissions.client).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 6) {
            ForEach(permissions.grantedSensitive.prefix(6)) { service in
                Image(systemName: service.symbol).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).help(service.title)
            }
        }
        .frame(width: 150, alignment: .leading)
        Text("\(permissions.granted.count) of \(permissions.entries.count)")
            .font(Typo.caption.monospacedDigit())
            .foregroundStyle(permissions.granted.isEmpty ? Palette.textTertiary : Palette.textSecondary)
            .frame(width: 64, alignment: .trailing)
    }

    // MARK: By permission

    private var serviceList: some View {
        VStack(spacing: 0) {
            TableHeader(columns: [Column("Permission"), Column("Apps allowed", 100, .trailing)])
            let groups = model.visibleServices
            let hidden = model.visibleHiddenPanes
            if groups.isEmpty && hidden.isEmpty {
                EmptyStateView(symbol: Symbol.search, title: "Nothing matches", message: "Try another search.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(groups) { group in
                            let selected = group.service.id == model.selectedService
                            HoverRow(minHeight: 40, selected: selected) {
                                Image(systemName: group.service.symbol).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).frame(width: 22)
                                HStack(spacing: 6) {
                                    Text(group.service.title).font(Typo.body).lineLimit(1)
                                    if group.service.isSensitive {
                                        Tag(text: "Sensitive", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                let allowed = Set(group.entries.filter(\.authorization.grantsAccess).map(\.client)).count
                                Text("\(allowed) of \(Set(group.entries.map(\.client)).count)")
                                    .font(Typo.caption.monospacedDigit())
                                    .foregroundStyle(allowed == 0 ? Palette.textTertiary : Palette.textSecondary)
                                    .frame(width: 100, alignment: .trailing)
                            }
                            .onTapGesture { model.selectedService = group.service.id }
                            .accessibleRow(isSelected: selected) { model.selectedService = group.service.id }
                        }
                        if !hidden.isEmpty {
                            Text("Not readable here · opens in System Settings")
                                .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Space.l)
                                .frame(height: 28)
                                .bottomHairline()
                            ForEach(hidden) { service in
                                HoverRow(minHeight: 36) {
                                    Image(systemName: service.symbol).font(.system(size: 14)).foregroundStyle(Palette.textTertiary).frame(width: 22)
                                    Text(service.title).font(Typo.body).foregroundStyle(Palette.textSecondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: Symbol.reveal).font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                                }
                                .onTapGesture { model.openSettings(service) }
                                .accessibleRow { model.openSettings(service) }
                                .help("Open \(service.title) in System Settings")
                            }
                        }
                    }
                }
            }
        }
        .topHairline()
    }
}

// MARK: - App drawer

private struct AppPermissionsDrawer: View {
    @Environment(AppModel.self) private var app
    let permissions: TCCAppPermissions

    private var model: AppPermissionsModel { app.permissions }
    private var installed: Bool { model.isInstalled(permissions) }
    private var resettable: [TCCEntry] { permissions.entries.filter { model.canReset($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    header
                    notices
                    VStack(spacing: 0) {
                        ForEach(permissions.entries) { entry in
                            PermissionEntryRow(entry: entry, title: entryTitle(entry), symbol: entry.service.symbol, showAppIcon: false)
                        }
                    }
                    .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                    if let date = permissions.lastModified {
                        Text("Last changed \(date.formatted(date: .abbreviated, time: .omitted))")
                            .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                    }
                }
                .padding(Space.m)
            }
            actions
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }

    private var header: some View {
        HStack(spacing: 12) {
            ClientIcon(permissions: permissions, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name(for: permissions)).font(Typo.headline).lineLimit(1)
                Text(permissions.client)
                    .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if !installed {
            InfoCallout("This app is no longer on this Mac, but macOS still keeps its decisions. Reset only works for installed apps; remove the entry in System Settings with the minus button.",
                        symbol: "questionmark.app", tint: Palette.riskReview, background: Palette.riskReviewSoft)
        } else if permissions.clientIsPath {
            InfoCallout("A command line tool. macOS can only reset apps by their identifier, so change this one in System Settings.",
                        symbol: "terminal")
        }
    }

    private func entryTitle(_ entry: TCCEntry) -> String {
        guard let target = model.targetName(entry) else { return entry.service.title }
        return "\(entry.service.title): \(target)"
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if model.location(of: permissions) != nil {
                Button("Show in Finder") { model.reveal(permissions) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            Spacer()
            Button(resettable.count == permissions.entries.count ? "Reset all…" : "Reset \(resettable.count)…") {
                model.requestReset(resettable, subject: model.name(for: permissions))
            }
            .buttonStyle(CAButtonStyle(.secondary))
            .disabled(resettable.isEmpty || model.isResetting)
            .help("Forget these decisions so the app asks again")
        }
        .padding(Space.m)
        .topHairline()
    }
}

// MARK: - Permission drawer

private struct ServicePermissionsDrawer: View {
    @Environment(AppModel.self) private var app
    let group: TCCGroup

    private var model: AppPermissionsModel { app.permissions }
    private var resettable: [TCCEntry] { group.entries.filter { model.canReset($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack(spacing: 12) {
                        IconTile(group.service.symbol, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.service.title).font(Typo.headline)
                            Text(group.entries.contains { $0.scope == .system } ? "System-wide permission" : "Your account")
                                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(group.entries) { entry in
                            PermissionEntryRow(entry: entry, title: model.displayName(entry), symbol: nil, showAppIcon: true)
                        }
                    }
                    .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                }
                .padding(Space.m)
            }
            HStack(spacing: 8) {
                Button("Open in System Settings") { model.openSettings(group.service) }
                    .buttonStyle(CAButtonStyle(.secondary))
                Spacer()
                Button("Reset all…") { model.requestReset(resettable, subject: group.service.title) }
                    .buttonStyle(CAButtonStyle(.secondary))
                    .disabled(resettable.isEmpty || model.isResetting)
            }
            .padding(Space.m)
            .topHairline()
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }
}

// MARK: - Rows

private struct PermissionEntryRow: View {
    @Environment(AppModel.self) private var app
    let entry: TCCEntry
    let title: String
    let symbol: String?
    let showAppIcon: Bool

    private var model: AppPermissionsModel { app.permissions }

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).frame(width: 18)
            } else if showAppIcon, let permissions = model.allApps.first(where: { $0.client == entry.client }) {
                ClientIcon(permissions: permissions, size: 18)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                // The permission drawer says it once in its header.
                if entry.scope == .system, !showAppIcon {
                    Text("System-wide").font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AuthorizationBadge(authorization: entry.authorization)
            Button { model.openSettings(entry.service) } label: {
                Image(systemName: Symbol.reveal).font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
            .help("Change in System Settings")
            .accessibilityLabel("Open \(entry.service.title) in System Settings")
            Button { model.requestReset([entry], subject: model.displayName(entry)) } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
            .disabled(!model.canReset(entry) || model.isResetting)
            .opacity(model.canReset(entry) ? 1 : 0.3)
            .help(resetHelp)
            .accessibilityLabel("Reset \(entry.service.title)")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .bottomHairline()
    }

    private var resetHelp: String {
        if entry.clientIsPath { return "Command line tools are changed in System Settings" }
        if !model.canReset(entry) { return "Only installed apps can be reset" }
        return entry.scope == .system ? "Reset (asks for your administrator password)" : "Reset: the app asks again next time"
    }
}

private struct AuthorizationBadge: View {
    let authorization: TCCAuthorization

    var body: some View {
        let (text, tint, background): (String, Color, Color) = switch authorization {
        case .allowed: ("Allowed", Palette.riskSafe, Palette.riskSafeSoft)
        case .limited: ("Limited", Palette.riskReview, Palette.riskReviewSoft)
        case .denied: ("Denied", Palette.textSecondary, Palette.fillTrack)
        case .unknown: ("Not decided", Palette.textTertiary, Palette.fillTrack)
        }
        Tag(text: text, tint: tint, background: background)
    }
}

/// The app's Finder icon, or a symbol for tools, missing apps and demo data.
private struct ClientIcon: View {
    @Environment(AppModel.self) private var app
    let permissions: TCCAppPermissions
    let size: CGFloat

    var body: some View {
        if let url = app.permissions.location(of: permissions), !permissions.clientIsPath {
            Image(nsImage: AppIconCache.icon(for: url))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: permissions.clientIsPath ? "terminal" : app.permissions.isInstalled(permissions) ? "app" : "questionmark.app.dashed")
                .font(.system(size: size * 0.5))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: size, height: size)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: size * 0.23))
        }
    }
}

// MARK: - Confirmation

private struct PermissionResetDialog: View {
    @Environment(AppModel.self) private var app
    let request: PermissionResetRequest
    let dryRun: Bool

    private var model: AppPermissionsModel { app.permissions }
    private var plan: [TCCEntry] { TCCPermissions.resetPlan(request.entries) }

    var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile("arrow.counterclockwise", size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.count == 1 ? "Reset this permission?" : "Reset \(plan.count) permissions?").font(.system(size: 16, weight: .medium))
                    Text("macOS forgets what you allowed or denied for \(request.subject). The app asks again the next time it needs it.")
                        .font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(plan.prefix(8)) { entry in
                    HStack(spacing: 8) {
                        Image(systemName: entry.service.symbol).foregroundStyle(Palette.textSecondary).frame(width: 16)
                        Text(entry.service.title).lineLimit(1)
                        Text(model.clientName(entry.client, isPath: entry.clientIsPath))
                            .foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.system(size: 12.5))
                    .frame(height: 30)
                    .bottomHairline()
                }
                if plan.count > 8 {
                    Text("and \(plan.count - 8) more").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 28)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            ForEach(notices, id: \.self) { notice in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(Palette.riskReview)
                    Text(notice).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.riskReviewSoft, in: RoundedRectangle(cornerRadius: Radius.callout))
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.pending = nil }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(dryRun ? "Run dry run" : "Reset") { Task { await model.confirmReset(app: app) } }
                    .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var notices: [String] {
        var list: [String] = []
        if request.needsAdmin { list.append("System-wide permissions need your administrator password.") }
        if plan.contains(where: { $0.authorization.grantsAccess }) {
            list.append("An app that is open may keep access until you quit it.")
        }
        return list
    }
}
