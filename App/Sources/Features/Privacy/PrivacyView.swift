import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.14: browsers, recent items, saved Wi-Fi networks and app permissions (WP8).
struct PrivacyView: View {
    @Environment(AppModel.self) private var app

    private var model: PrivacyModel { app.privacy }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ModuleHeader("Privacy", subtitle: "Browsing traces, recent items, saved networks and what apps are allowed to access.", meta: meta) {
                    Button { app.refreshSystemState(); Task { await model.reload() } } label: { Label("Rescan", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                        .disabled(model.isLoading)
                }
                if needsFullDiskAccess {
                    PermissionCallout(message: "Browser data, recent items and app permissions stay hidden until CleanAnalog has it.", action: app.openFullDiskAccess)
                        .padding(.horizontal, Space.gutter)
                        .padding(.bottom, 14)
                }
                if !model.hasLoaded {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking for browsers, recent items and permissions…").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content
                }
            }
            if let confirmation = model.confirmation {
                Palette.scrim.ignoresSafeArea().onTapGesture { model.confirmation = nil }
                PrivacyConfirmDialog(confirmation: confirmation, dryRun: app.settings.dryRun)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.confirmation)
        .task {
            app.refreshSystemState()
            await model.loadIfNeeded()
        }
        .task {
            // Keeps "Must be closed" honest while the screen is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await model.refreshRunning()
            }
        }
    }

    private var meta: String? {
        if model.isLoading { return "Scanning…" }
        guard let date = model.lastScan else { return nil }
        return "Scanned \(date.formatted(.relative(presentation: .named)))" + (app.env.isDemo ? " · demo data" : "")
    }

    /// The banner claims "Full Disk Access is off", so it trusts the same probe as Settings and
    /// onboarding. A source that stays unreadable with access granted (the system TCC.db on recent
    /// macOS, a root-owned browser folder) explains itself in its own card instead.
    private var needsFullDiskAccess: Bool {
        guard model.hasLoaded, app.fullDiskAccess != .granted else { return false }
        return model.tcc?.userError == .noAccess || !model.recent.isAccessible || model.browsers.contains { !$0.isAccessible }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                PageSectionTitle(title: "Browsers", detail: "Files go to the Trash. Clearing cookies signs you out of websites.")
                if model.browsers.isEmpty {
                    Text("No supported browser data found.").font(Typo.body).foregroundStyle(Palette.textTertiary).card()
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(model.browsers) { BrowserCard(browser: $0) }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        WiFiSection()
                        RecentItemsCard()
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    PermissionsSection()
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.gutter)
        }
    }
}

// MARK: - Browser card

private struct BrowserCard: View {
    @Environment(AppModel.self) private var app
    let browser: BrowserReport

    private var model: PrivacyModel { app.privacy }
    private var running: Bool { model.runningBrowsers.contains(browser.id) }
    private var busy: Bool { model.busy.contains(browser.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(browser.definition.symbol, tint: Palette.viz1, background: Palette.fillTrack)
                VStack(alignment: .leading, spacing: 0) {
                    Text(browser.definition.name).font(Typo.bodyMedium)
                    if browser.profiles.count > 1 {
                        Text("\(browser.profiles.count) profiles").font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                    }
                }
                Spacer()
                if running {
                    Text("Must be closed").font(Typo.caption).foregroundStyle(Palette.riskReview)
                    Button("Quit") { Task { await model.quit(browser, app: app) } }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .disabled(busy)
                }
            }
            if !browser.isAccessible {
                Text(app.fullDiskAccess == .granted
                     ? "macOS did not let CleanAnalog read \(browser.definition.name) data. Quit \(browser.definition.name) and rescan."
                     : "macOS hides \(browser.definition.name) data without Full Disk Access.")
                    .font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else if browser.kinds.isEmpty {
                Text("Nothing to clear.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            ForEach(browser.kinds) { kind in
                HStack(spacing: 9) {
                    CACheckbox(isOn: model.isSelected(browser, kind)) { model.toggle(browser, kind) }
                    Image(systemName: kind.symbol).foregroundStyle(Palette.textSecondary).frame(width: 16)
                    Text(kind.title)
                    if kind.risk == .caution {
                        Image(systemName: RiskBadge.symbol(.caution)).font(.system(size: 10)).foregroundStyle(RiskBadge.color(.caution))
                    }
                    Spacer(minLength: 6)
                    Text(detail(kind)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                }
                .font(Typo.body)
                .help(browser.reason(kind) + (browser.editsInPlace(kind) ? " Edited in place, so it cannot be undone." : ""))
                .opacity(running ? 0.45 : 1)
                .disabled(running || busy)
            }
            if !browser.kinds.isEmpty {
                HStack {
                    Button(busy ? "Clearing…" : "Clear selected") { model.confirmation = .browser(browser.id) }
                        .buttonStyle(CAButtonStyle(.primary, size: .small))
                        .disabled(running || busy || model.selectedKinds(browser).isEmpty)
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .card()
    }

    private func detail(_ kind: BrowserDataKind) -> String {
        var parts: [String] = []
        if let count = browser.count(kind), kind != .cache { parts.append("\(CountFormat.grouped(count)) \(kind.unit)") }
        let bytes = browser.bytes(kind)
        if bytes > 0 { parts.append(ByteFormat.string(bytes)) }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }
}

// MARK: - Wi-Fi

private struct WiFiSection: View {
    @Environment(AppModel.self) private var app
    private var model: PrivacyModel { app.privacy }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PageSectionTitle(title: "Saved Wi-Fi networks", detail: "Removing needs admin")
            VStack(spacing: 0) {
                if let wifi = model.wifi {
                    if wifi.networks.isEmpty {
                        Text(wifi.error ?? "No saved networks.")
                            .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, Space.l)
                    }
                    ForEach(wifi.networks) { network in
                        HoverRow(minHeight: 36) {
                            CACheckbox(isOn: model.wifiSelection.contains(network.ssid)) { model.toggleWiFi(network.ssid) }
                            Image(systemName: Symbol.network).foregroundStyle(Palette.textSecondary)
                            Text(network.ssid).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            if network.isCurrent { Tag(text: "Connected", tint: Palette.riskSafe, background: Palette.riskSafeSoft) }
                        }
                        .font(Typo.body)
                        .onTapGesture { model.toggleWiFi(network.ssid) }
                    }
                    if !wifi.networks.isEmpty {
                        HStack {
                            Text("The Mac forgets the network and its password.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            Spacer()
                            Button(model.busy.contains("wifi") ? "Removing…" : "Remove selected") { model.confirmation = .wifi }
                                .buttonStyle(CAButtonStyle(.secondary, size: .small))
                                .disabled(model.wifiSelection.isEmpty || model.busy.contains("wifi"))
                        }
                        .padding(.horizontal, Space.l)
                        .frame(height: 40)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .tideSurface(radius: Radius.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        }
    }
}

// MARK: - Recent items

private struct RecentItemsCard: View {
    @Environment(AppModel.self) private var app
    private var model: PrivacyModel { app.privacy }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "clock").foregroundStyle(Palette.textSecondary)
                Text("Recent items").font(Typo.bodyMedium)
                Spacer()
                Button(model.busy.contains("recent") ? "Clearing…" : "Clear") { Task { await model.clearRecent(app: app) } }
                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
                    .disabled(model.recent.isEmpty || !model.recent.isAccessible || model.busy.contains("recent"))
            }
            Text(summary).font(Typo.caption).foregroundStyle(Palette.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    private var summary: String {
        let recent = model.recent
        if !recent.isAccessible { return "macOS hides the recent items lists without Full Disk Access." }
        if recent.isEmpty { return "No recent items lists. The Apple menu and Finder start empty." }
        let count = recent.totalCount.map { "\(CountFormat.grouped($0)) recent documents, apps and servers" } ?? "Recent documents, apps and servers"
        let apps = recent.appListCount > 0 ? ", plus Open Recent lists of \(recent.appListCount) apps" : ""
        return "\(count) in the Apple menu and Finder\(apps). The lists go to the Trash."
    }
}

// MARK: - App permissions

private struct PermissionsSection: View {
    @Environment(AppModel.self) private var app
    private var model: PrivacyModel { app.privacy }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PageSectionTitle(title: "App permissions", detail: "Read only; reset makes the app ask again")
            VStack(spacing: 0) {
                if let tcc = model.tcc {
                    if tcc.entries.isEmpty {
                        Text(tcc.userError?.localizedDescription ?? "No app has asked for a permission yet.")
                            .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 14)
                    }
                    ForEach(tcc.groups) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: group.service.symbol).foregroundStyle(Palette.textSecondary).frame(width: 18)
                                Text(group.service.title).font(Typo.bodyMedium)
                                Spacer()
                                Button("Open Settings") { model.openSettings(group.service) }.buttonStyle(CAButtonStyle(.plain, size: .small))
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 5, alignment: .leading)], alignment: .leading, spacing: 5) {
                                let titles = chipTitles(group.entries)
                                ForEach(group.entries) { PermissionChip(entry: $0, title: titles[$0.id]) }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .bottomHairline()
                    }
                    if tcc.systemError == .noAccess, tcc.userError == nil {
                        Text(app.fullDiskAccess == .granted
                             ? "macOS keeps the system permission list (Screen Recording, Full Disk Access, Accessibility) private. Check them in System Settings."
                             : "Screen Recording, Full Disk Access and Accessibility need Full Disk Access to show.")
                            .font(Typo.caption).foregroundStyle(Palette.textTertiary)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .tideSurface(radius: Radius.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        }
    }

    /// Two apps can share a name (an app and its helper, "Claude" the app and "claude" the
    /// command line tool). Those chips say which is which; the others keep the plain name.
    private func chipTitles(_ entries: [TCCEntry]) -> [TCCEntry.ID: String] {
        let names = entries.map { model.displayName($0) }
        let counts = Dictionary(grouping: names, by: { $0.lowercased() }).mapValues(\.count)
        var result: [TCCEntry.ID: String] = [:]
        for (entry, name) in zip(entries, names) where (counts[name.lowercased()] ?? 0) > 1 {
            let qualifier = entry.clientIsPath ? "tool" : (entry.client.split(separator: ".").last.map(String.init) ?? entry.client)
            result[entry.id] = "\(name) (\(qualifier))"
        }
        return result
    }
}

private struct PermissionChip: View {
    @Environment(AppModel.self) private var app
    let entry: TCCEntry
    /// Set when another app in the same list has the same name.
    var title: String?

    private var model: PrivacyModel { app.privacy }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(dotColor).frame(width: 6, height: 6)
            Text(title ?? model.displayName(entry)).lineLimit(1).truncationMode(.middle)
            if entry.canReset {
                Button { Task { await model.reset(entry, app: app) } } label: {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .disabled(model.busy.contains(entry.id))
                .help(entry.scope == .system ? "Reset (asks for your administrator password)" : "Reset: the app asks again next time")
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.row))
        .help(helpText)
    }

    private var dotColor: Color {
        switch entry.authorization {
        case .allowed: Palette.riskSafe
        case .limited: Palette.riskReview
        case .denied, .unknown: Palette.textTertiary
        }
    }

    private var helpText: String {
        let state = switch entry.authorization {
        case .allowed: "Allowed"
        case .limited: "Limited"
        case .denied: "Denied"
        case .unknown: "Not decided"
        }
        return "\(state) · \(entry.client)" + (entry.canReset ? "" : " · change it in System Settings")
    }
}

// MARK: - Confirmation

private struct PrivacyConfirmDialog: View {
    @Environment(AppModel.self) private var app
    let confirmation: PrivacyConfirmation
    let dryRun: Bool

    private var model: PrivacyModel { app.privacy }

    var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile(icon, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .medium))
                    Text(message).font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            Image(systemName: row.1).foregroundStyle(Palette.textSecondary).frame(width: 16)
                            Text(row.0).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.2).foregroundStyle(Palette.textTertiary)
                        }
                        .font(.system(size: 12.5).monospacedDigit())
                        .frame(height: 30)
                        .bottomHairline()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            }
            ForEach(Array(notices.enumerated()), id: \.offset) { _, notice in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: notice.1).foregroundStyle(Palette.riskReview)
                    Text(notice.0).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.riskReviewSoft, in: RoundedRectangle(cornerRadius: Radius.callout))
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.confirmation = nil }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(dryRun ? "Run dry run" : confirmTitle) { confirm() }
                    .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var browser: BrowserReport? {
        if case let .browser(id) = confirmation { return model.browser(id) }
        return nil
    }

    private var selectedSSIDs: [String] {
        (model.wifi?.networks.map(\.ssid) ?? []).filter { model.wifiSelection.contains($0) }
    }

    private var icon: String {
        switch confirmation {
        case .browser: browser?.definition.symbol ?? Symbol.privacy
        case .wifi: Symbol.network
        }
    }

    private var title: String {
        switch confirmation {
        case .browser: "Clear \(browser?.definition.name ?? "browser") data?"
        case .wifi: selectedSSIDs.count == 1 ? "Forget \(selectedSSIDs[0])?" : "Forget \(selectedSSIDs.count) Wi-Fi networks?"
        }
    }

    private var confirmTitle: String {
        switch confirmation {
        case .browser: "Clear"
        case .wifi: "Forget"
        }
    }

    private var message: String {
        switch confirmation {
        case .browser:
            guard let browser else { return "" }
            let kinds = model.selectedKinds(browser)
            let files = kinds.contains { kind in browser.items(kind).contains { item in !item.files.isEmpty } }
            return files ? "Files go to the Trash; you can put them back until you empty it." : "The data is removed from the browser's database."
        case .wifi:
            return "The Mac stops joining these networks on its own. To join again you need the password."
        }
    }

    /// (title, symbol, detail)
    private var rows: [(String, String, String)] {
        switch confirmation {
        case .browser:
            guard let browser else { return [] }
            return model.selectedKinds(browser).map { kind in
                let count = browser.count(kind).map { "\(CountFormat.grouped($0)) \(kind.unit)" }
                let bytes = browser.bytes(kind) > 0 ? ByteFormat.string(browser.bytes(kind)) : nil
                return (kind.title, kind.symbol, [count, bytes].compactMap { $0 }.joined(separator: " · "))
            }
        case .wifi:
            return selectedSSIDs.map { ($0, Symbol.network, "") }
        }
    }

    /// (text, symbol)
    private var notices: [(String, String)] {
        var notices: [(String, String)] = []
        switch confirmation {
        case .browser:
            guard let browser else { break }
            let kinds = model.selectedKinds(browser)
            if kinds.contains(.cookies) {
                notices.append(("Clearing cookies signs you out of every website in \(browser.definition.name).", RiskBadge.symbol(.caution)))
            }
            let inPlace = kinds.filter { browser.editsInPlace($0) }
            if !inPlace.isEmpty {
                let names = inPlace.map { $0.title.lowercased() }.joined(separator: ", ")
                notices.append(("\(names.prefix(1).uppercased() + names.dropFirst()) is removed inside the browser's database and cannot be undone.", "exclamationmark.circle"))
            }
        case .wifi:
            notices.append(("macOS will ask for your administrator password.", Symbol.admin))
        }
        if dryRun { notices.append(("Dry run is on, so nothing will change. You get the same report.", "eye")) }
        return notices
    }

    private func confirm() {
        let confirmation = self.confirmation
        model.confirmation = nil
        Task {
            switch confirmation {
            case let .browser(id): await model.clear(id, app: app)
            case .wifi: await model.removeSelectedWiFi(app: app)
            }
        }
    }
}
