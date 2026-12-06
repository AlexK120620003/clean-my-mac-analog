import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Email Cleanup: connect Gmail, then review categories (left) and senders or emails (right),
/// and archive, trash or unsubscribe in bulk. Built from the AI Clutter / System Junk review layout.
struct EmailCleanupView: View {
    @Environment(AppModel.self) private var app
    @State private var hovered: EmailRow.ID?

    private var model: EmailCleanupModel { app.emailCleanup }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ModuleHeader("Email Cleanup", subtitle: "Unsubscribe from newsletters and clear out Gmail clutter.", meta: meta) {
                headerActions
            }
            banners
            content
        }
        .alert(alertTitle, isPresented: Binding(get: { model.pendingAction != nil }, set: { if !$0 { model.pendingAction = nil } }),
               presenting: model.pendingAction) { action in
            Button(action.title, role: action == .deleteDrafts || action.trashes ? .destructive : nil) {
                Task { await model.perform(action, app: app) }
            }
            Button("Cancel", role: .cancel) { model.pendingAction = nil }
        } message: { action in
            Text(model.confirmation(for: action).message + (app.settings.dryRun ? "\n\nDry run is on: nothing will change." : ""))
        }
        .onAppear {
            if model.connection == .signedIn, model.snapshot == nil, !model.isScanning { model.startScan() }
        }
    }

    private var alertTitle: String { model.pendingAction.map { model.confirmation(for: $0).title } ?? "" }

    // MARK: Header

    private var meta: String? {
        if let stage = model.stage { return Self.stageText(stage) }
        guard let snapshot = model.snapshot, let summary = model.summary else { return nil }
        var text = "\(snapshot.account) · \(CountFormat.grouped(summary.messages)) emails, \(ByteFormat.string(summary.bytes))"
        if snapshot.updatedAt > .distantPast { text += " · scanned \(snapshot.updatedAt.formatted(.relative(presentation: .named)))" }
        if app.env.isDemo { text += " · demo data" }
        return text
    }

    static func stageText(_ stage: EmailScanProgress.Stage) -> String {
        switch stage {
        case .connecting: "Connecting to Gmail…"
        case let .listing(found): "Listing emails… \(CountFormat.grouped(found)) found"
        case let .fetching(done, total): total == 0 ? "Up to date" : "Reading headers… \(CountFormat.grouped(done)) of \(CountFormat.grouped(total))"
        }
    }

    @ViewBuilder
    private var headerActions: some View {
        if model.isScanning {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Button("Stop") { model.cancelScan() }.buttonStyle(CAButtonStyle(.secondary))
            }
        } else if model.connection == .signedIn {
            HStack(spacing: 8) {
                Button { model.startScan() } label: { Label(model.snapshot == nil ? "Scan" : "Rescan", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
                if !app.env.isDemo {
                    Menu {
                        if let account = model.account { Text(account) }
                        Button("Disconnect Gmail") { model.disconnect() }
                        Button("Use another Google OAuth client…") { model.editClient() }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Gmail account")
                }
            }
        }
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 8) {
            if let error = model.errorMessage, model.connection != .needsClient {
                InfoCallout(error, symbol: "exclamationmark.triangle", tint: Palette.riskCaution, background: Palette.riskCautionSoft)
            }
            if model.connection == .signedOut, model.snapshot != nil {
                HStack(spacing: 12) {
                    InfoCallout(model.signInExpired
                                ? "Google ends the sign-in every 7 days while your Cloud project is in Testing. Reconnect to scan or clean."
                                : "Gmail is not connected. The list below is from the last scan.",
                                symbol: "person.crop.circle.badge.exclamationmark")
                    Button("Reconnect") { model.connect() }.buttonStyle(CAButtonStyle(.primary))
                }
            }
            if let truncated = model.snapshot?.truncated, truncated, !model.isScanning {
                InfoCallout("Only the newest \(CountFormat.grouped(EmailCleanupModel.messageLimit)) emails were read. Older mail is not in these lists.")
            }
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, model.errorMessage == nil && model.connection != .signedOut && model.snapshot?.truncated != true ? 0 : 14)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.snapshot == nil {
            switch model.connection {
            case .needsClient, .signedOut, .signingIn:
                ScrollView { EmailConnectView().padding(.horizontal, Space.gutter).padding(.bottom, Space.gutter).frame(maxWidth: .infinity, alignment: .leading) }
            case .signedIn:
                if let stage = model.stage {
                    scanCard(stage)
                } else {
                    EmptyStateView(symbol: Symbol.emailCleanup, title: "Not scanned yet",
                                   message: "Read the senders, subjects and labels of your emails to find clutter. Email bodies are never read.",
                                   actionTitle: "Scan Gmail", action: { model.startScan() })
                }
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    categoryColumn.frame(width: 260).trailingHairline()
                    rowColumn
                }
                .topHairline()
                footer
            }
        }
    }

    private func scanCard(_ stage: EmailScanProgress.Stage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scanning Gmail").font(Typo.headline)
            ProgressBar(fraction: {
                if case let .fetching(done, total) = stage, total > 0 { return Double(done) / Double(total) }
                return nil
            }())
            Text(Self.stageText(stage)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            Text("The first scan reads about 50 emails a second, Gmail's limit. Results appear while it runs, and later scans only read what changed.")
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .card()
        .contentColumn()
        .padding(.horizontal, Space.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var categoryColumn: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(EmailCategory.allCases) { category in
                    let rows = model.rows(category)
                    CategoryRow(category: category, rows: rows.count, emails: rows.reduce(0) { $0 + $1.count },
                                isActive: model.category == category) { model.select(category) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var rowColumn: some View {
        @Bindable var model = model
        let rows = model.visibleRows
        let category = model.category
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(category.title).font(Typo.headline)
                    Text("\(CountFormat.grouped(rows.reduce(0) { $0 + $1.count })) emails · \(ByteFormat.string(rows.reduce(0) { $0 + $1.bytes }))")
                        .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
                    Spacer()
                    FilterField(category.listsMessages ? "Filter emails" : "Filter senders", text: $model.filter).frame(width: 200)
                }
                Text(category.summary).font(Typo.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: 560, alignment: .leading)
            }
            .padding(.horizontal, Space.l)
            .padding(.top, Space.m)
            .padding(.bottom, Space.s)

            if rows.isEmpty {
                EmptyStateView(message: model.isScanning ? "Still reading your mailbox…" : "Nothing here. \(category.title) looks clean.")
                    .topHairline()
            } else {
                HStack(spacing: 12) {
                    CACheckbox(model.checkState()) { model.toggleAll() }
                    TableHeader(columns: [Column(category.listsMessages ? "Email" : "Sender"), Column("Emails", 56, .trailing),
                                          Column("Opened", 62, .trailing), Column("Latest", 84), Column("Size", 70, .trailing)])
                        .padding(.horizontal, -Space.l)
                }
                .padding(.horizontal, Space.l)
                .bottomHairline()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            EmailRowView(row: row, isSelected: model.selection.contains(row.id), isHovered: hovered == row.id,
                                         unsubscribed: model.isUnsubscribed(row), isDraft: category == .drafts) { model.toggle(row) }
                                .onHover { inside in hovered = inside ? row.id : (hovered == row.id ? nil : hovered) }
                        }
                    }
                }
            }
        }
    }

    private var footerNote: String {
        if app.settings.dryRun { return "Dry run is on: nothing in Gmail will change. Turn it off in Settings." }
        if let note = model.workNote { return note }
        if model.category == .drafts { return "Deleted drafts cannot be restored." }
        return "Archive and Trash can be undone. Gmail empties its Trash after 30 days."
    }

    private var footer: some View {
        let actions = model.availableActions
        let disabled = model.selectedRows.isEmpty || model.isWorking || model.connection != .signedIn
        let canUnsubscribe = model.selectedRows.contains { $0.unsubscribe != nil && !$0.isMessage }
        return SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.grouped(model.selectedMessageCount)).fontWeight(.medium)
                + Text(" emails from \(model.selectedRows.count) \(model.category.listsMessages ? "rows" : model.selectedRows.count == 1 ? "sender" : "senders"), ")
                + Text(ByteFormat.string(model.selectedBytes)).fontWeight(.medium),
            note: footerNote,
            noteSymbol: app.settings.dryRun ? "eye" : model.isWorking ? "hourglass" : "envelope"
        ) {
            if actions.contains(.unsubscribe) {
                Menu {
                    Button(EmailCleanupModel.Action.unsubscribe.title) { model.request(.unsubscribe, app: app) }
                    Button(EmailCleanupModel.Action.unsubscribeArchive.title) { model.request(.unsubscribeArchive, app: app) }
                    Button(EmailCleanupModel.Action.unsubscribeTrash.title) { model.request(.unsubscribeTrash, app: app) }
                } label: {
                    Text("Unsubscribe")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Palette.fillTrack, in: Capsule())
                .disabled(disabled || !canUnsubscribe)
                .help(canUnsubscribe ? "Stop new emails from the selected senders" : "None of the selected senders has an unsubscribe link")
            }
            if actions.contains(.archive) {
                Button { model.request(.archive, app: app) } label: { Label("Archive", systemImage: "archivebox") }
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .disabled(disabled)
            }
            if actions.contains(.trash) {
                Button { model.request(.trash, app: app) } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(disabled)
            }
            if actions.contains(.deleteDrafts) {
                Button { model.request(.deleteDrafts, app: app) } label: { Label("Delete Drafts", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(disabled)
            }
        }
    }
}

// MARK: - Connect

/// First run: how to make a Google OAuth client, the two fields, and the Connect button.
private struct EmailConnectView: View {
    @Environment(AppModel.self) private var app
    private var model: EmailCleanupModel { app.emailCleanup }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .top, spacing: 14) {
                IconTile(Symbol.emailCleanup, size: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect your Gmail account").font(Typo.title2)
                    Text("CleanAnalog reads only senders, subjects, dates, sizes, labels and unsubscribe links. Email bodies and attachments are never downloaded, and nothing leaves this Mac except the calls to Google.")
                        .font(Typo.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.connection == .needsClient {
                setupSteps
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Client ID (…apps.googleusercontent.com)", text: $model.clientID)
                    SecureField("Client secret", text: $model.clientSecret)
                }
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 520)
                if let error = model.errorMessage {
                    InfoCallout(error, symbol: "exclamationmark.triangle", tint: Palette.riskCaution, background: Palette.riskCautionSoft)
                        .frame(maxWidth: 520, alignment: .leading)
                }
                Button { model.saveClientAndConnect() } label: { Label("Save and Connect Gmail", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(model.clientID.isEmpty || model.clientSecret.isEmpty)
            } else {
                Text("Your browser opens Google's sign-in. Choose the account, tick the Gmail box, and press Continue. Google may warn that the app is unverified: it is your own client, so press Continue there too.")
                    .font(Typo.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: 560, alignment: .leading)
                HStack(spacing: 10) {
                    if model.connection == .signingIn {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the browser…").font(Typo.callout).foregroundStyle(Palette.textSecondary)
                        Button("Cancel") { model.cancelSignIn() }.buttonStyle(CAButtonStyle(.secondary))
                    } else {
                        Button { model.connect() } label: { Label("Connect Gmail", systemImage: "arrow.up.forward.app") }
                            .buttonStyle(CAButtonStyle(.primary, size: .large))
                        Button("Change client ID") { model.editClient() }.buttonStyle(CAButtonStyle(.secondary, size: .large))
                    }
                }
                InfoCallout("While your Google Cloud project stays in Testing, Google ends the sign-in after 7 days. Press Reconnect then; the scan results stay.")
                    .frame(maxWidth: 560, alignment: .leading)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .card(radius: Radius.hero, padding: Space.l)
        .contentColumn()
    }

    private var setupSteps: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("One-time setup in Google Cloud (about 5 minutes)")
            step(1, "Open console.cloud.google.com, create a project (any name), and enable the Gmail API for it.",
                 link: ("Enable Gmail API", "https://console.cloud.google.com/apis/library/gmail.googleapis.com"))
            step(2, "Google Auth Platform › Branding: app name CleanAnalog, your email. Audience: External, then add your Gmail address under Test users.",
                 link: ("Open Google Auth Platform", "https://console.cloud.google.com/auth/overview"))
            step(3, "Data Access › Add or remove scopes: add …/auth/gmail.modify.",
                 link: ("Open Data Access", "https://console.cloud.google.com/auth/scopes"))
            step(4, "Clients › Create client › Application type Desktop app. Copy the Client ID and Client secret into the fields below.",
                 link: ("Open Clients", "https://console.cloud.google.com/auth/clients"))
        }
    }

    private func step(_ n: Int, _ text: String, link: (String, String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(Typo.captionMedium).foregroundStyle(Palette.accentText)
                .frame(width: 20, height: 20).background(Palette.accentSoft, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(Typo.callout).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                LinkButton(link.0) { if let url = URL(string: link.1) { NSWorkspace.shared.open(url) } }
            }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

// MARK: - Rows

private struct CategoryRow: View {
    let category: EmailCategory
    let rows: Int
    let emails: Int
    let isActive: Bool
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: category.symbol).font(.system(size: 14)).foregroundStyle(isActive ? Palette.accentText : Palette.textSecondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(category.title).font(Typo.body).lineLimit(1)
                Text(category.listsMessages ? "\(CountFormat.grouped(emails)) emails" : "\(CountFormat.grouped(rows)) senders · \(CountFormat.grouped(emails)) emails")
                    .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 40)
        .background(isActive ? Palette.accentSoft : hovering ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibleRow(isSelected: isActive, action: onSelect)
        .onHover { hovering = $0 }
    }
}

private struct EmailRowView: View {
    let row: EmailRow
    let isSelected: Bool
    let isHovered: Bool
    let unsubscribed: Bool
    var isDraft = false
    let onToggle: () -> Void

    /// A sender's initial. A message row is titled by its subject ("RE: …", "(no subject)"),
    /// so its letter comes from the sender line instead; a draft gets a pencil.
    private var initial: String {
        let source = row.isMessage ? (row.subtitle.isEmpty ? row.senderEmail : row.subtitle) : row.title
        return source.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "@"
    }

    /// "Opened" is a share for a sender and a plain yes or no for one email; a draft was never received.
    private var openedText: String {
        if isDraft || row.count == 0 { return "–" }
        if row.isMessage { return row.unreadCount > 0 ? "No" : "Yes" }
        return "\(Int((row.readFraction * 100).rounded()))%"
    }

    var body: some View {
        HStack(spacing: 12) {
            CACheckbox(isOn: isSelected, action: onToggle)
            HStack(spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.title).font(Typo.body).lineLimit(1).truncationMode(.tail)
                        if unsubscribed {
                            Tag(text: "Unsubscribed", symbol: "checkmark", tint: Palette.riskSafe, background: Palette.riskSafeSoft)
                        } else if !row.isMessage, let method = row.unsubscribe?.method {
                            Tag(text: method == .oneClick ? "One-click unsubscribe" : method == .web ? "Unsubscribe page" : "Unsubscribe by email")
                                .help(method == .oneClick ? "CleanAnalog unsubscribes for you." : "Your browser or Mail opens to finish unsubscribing.")
                        }
                        if row.starredCount > 0 { Tag(text: "\(row.starredCount) starred", symbol: "star") }
                    }
                    Text(row.isMessage ? row.subtitle : row.senderEmail).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(CountFormat.grouped(row.count)).font(Typo.body.monospacedDigit()).frame(width: 56, alignment: .trailing)
            Text(openedText)
                .font(Typo.caption.monospacedDigit())
                .foregroundStyle(!isDraft && row.readFraction < 0.1 ? Palette.riskReview : Palette.textSecondary)
                .frame(width: 62, alignment: .trailing)
            Text(RelativeDay.string(row.latest)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 84, alignment: .leading)
            Text(ByteFormat.string(row.bytes)).font(Typo.body.monospacedDigit()).frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, 7)
        .frame(minHeight: 52)
        .background(isSelected ? Palette.accentSoft.opacity(0.6) : isHovered ? Palette.fillTrack : .clear)
        .bottomHairline()
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .accessibleRow(isSelected: isSelected, action: onToggle)
    }

    private var avatar: some View {
        Group {
            if isDraft {
                Image(systemName: "pencil").font(.system(size: 12, weight: .semibold))
            } else {
                Text(initial).font(.system(size: 13, weight: .semibold))
            }
        }
        .foregroundStyle(Palette.accentText)
        .frame(width: 28, height: 28)
        .background(Palette.accentSoft, in: Circle())
    }
}
