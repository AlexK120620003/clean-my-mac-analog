import AppKit
import CleanUI
import CleanCoreKit
import CleanMacKit
import Foundation
import Observation

/// Email Cleanup: Gmail over the Gmail API (scope `gmail.modify`), with the user's own Google OAuth client.
/// Reads headers only (sender, subject, date, size, labels, List-Unsubscribe), caches them on this Mac,
/// and archives, trashes or unsubscribes in batches. Archive and Trash can be undone; deleting drafts cannot.
@MainActor
@Observable
final class EmailCleanupModel {
    enum Connection: Equatable { case needsClient, signedOut, signingIn, signedIn }

    enum Action: String, Identifiable {
        case archive, trash, unsubscribe, unsubscribeArchive, unsubscribeTrash, deleteDrafts
        var id: String { rawValue }

        var title: String {
            switch self {
            case .archive: "Archive"
            case .trash: "Move to Trash"
            case .unsubscribe: "Unsubscribe"
            case .unsubscribeArchive: "Unsubscribe and Archive"
            case .unsubscribeTrash: "Unsubscribe and Move to Trash"
            case .deleteDrafts: "Delete Drafts"
            }
        }

        var unsubscribes: Bool { self == .unsubscribe || self == .unsubscribeArchive || self == .unsubscribeTrash }
        var trashes: Bool { self == .trash || self == .unsubscribeTrash }
        var archives: Bool { self == .archive || self == .unsubscribeArchive }
    }

    /// Newest messages read per scan. Gmail allows about 50 metadata reads a second, so 25 000 take about 9 minutes the first time.
    static let messageLimit = 25_000
    private static let accountKey = "emailCleanup.account"

    private(set) var env: AppEnvironment
    private(set) var connection: Connection = .needsClient
    private(set) var snapshot: EmailSnapshot?
    private(set) var stage: EmailScanProgress.Stage?
    private(set) var errorMessage: String?
    /// The last failure was an expired sign-in (7-day limit of a Testing project).
    private(set) var signInExpired = false
    var category: EmailCategory = .subscriptions
    var selection: Set<EmailRow.ID> = []
    var filter = ""
    var pendingAction: Action?
    private(set) var isWorking = false
    private(set) var workNote: String?

    /// Fields of the setup form.
    var clientID = ""
    var clientSecret = ""

    private var auth: GoogleAuth
    private var service: EmailService
    private var scanTask: Task<Void, Never>?
    private var rowsCache: [EmailCategory: [EmailRow]] = [:]
    private var lastSave = Date.distantPast

    init(env: AppEnvironment) {
        self.env = env
        let auth = GoogleAuth()
        self.auth = auth
        self.service = env.isDemo ? DemoEmailService() : GmailEmailService.live(auth: auth)
        loadState()
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        auth = GoogleAuth()
        service = env.isDemo ? DemoEmailService() : GmailEmailService.live(auth: auth)
        snapshot = nil
        stage = nil
        errorMessage = nil
        selection = []
        rowsCache = [:]
        loadState()
    }

    private var store: EmailSnapshotStore { EmailSnapshotStore(directory: EmailSnapshotStore.defaultDirectory(home: FileManager.default.homeDirectoryForCurrentUser)) }

    private func loadState() {
        if env.isDemo {
            connection = .signedIn
            return
        }
        if let client = GoogleAuth.storedClient() {
            clientID = client.clientID
            clientSecret = client.clientSecret
            connection = GoogleAuth.hasRefreshToken ? .signedIn : .signedOut
        } else {
            connection = .needsClient
        }
        if let account = UserDefaults.standard.string(forKey: Self.accountKey), let cached = store.load(account: account) {
            setSnapshot(cached)
        }
    }

    // MARK: Derived

    var isScanning: Bool { stage != nil }
    var account: String? { snapshot?.account ?? (env.isDemo ? DemoEmailService.account : UserDefaults.standard.string(forKey: Self.accountKey)) }

    var summary: EmailAnalysis.Summary? { snapshot.map { EmailAnalysis.summary($0.messages.values) } }

    func rows(_ category: EmailCategory) -> [EmailRow] {
        if let cached = rowsCache[category] { return cached }
        let rows = snapshot.map { EmailAnalysis.rows(category, in: $0.messages.values) } ?? []
        rowsCache[category] = rows
        return rows
    }

    var visibleRows: [EmailRow] {
        let all = rows(category)
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return all }
        return all.filter { $0.title.lowercased().contains(needle) || $0.senderEmail.contains(needle) }
    }

    var selectedRows: [EmailRow] { rows(category).filter { selection.contains($0.id) } }
    var selectedMessageCount: Int { selectedRows.reduce(0) { $0 + $1.count } }
    var selectedBytes: Int64 { selectedRows.reduce(0) { $0 + $1.bytes } }

    func isUnsubscribed(_ row: EmailRow) -> Bool { !row.isMessage && snapshot?.unsubscribed[row.senderEmail] != nil }

    var sidebarBadge: String? {
        guard let n = snapshot.map({ _ in rows(.subscriptions).filter { !isUnsubscribed($0) }.count }), n > 0 else { return nil }
        return "\(n)"
    }

    /// Actions that make sense for the current category and selection.
    var availableActions: [Action] {
        if category == .drafts { return [.deleteDrafts] }
        if category == .spam || category.listsMessages { return [.archive, .trash] }
        return [.unsubscribe, .unsubscribeArchive, .unsubscribeTrash, .archive, .trash]
    }

    func checkState() -> CheckState {
        let visible = visibleRows
        let n = visible.filter { selection.contains($0.id) }.count
        return n == 0 ? .off : n == visible.count ? .on : .mixed
    }

    func toggleAll() {
        let visible = visibleRows.map(\.id)
        if checkState() == .on { selection.subtract(visible) } else { selection.formUnion(visible) }
    }

    func toggle(_ row: EmailRow) {
        if selection.contains(row.id) { selection.remove(row.id) } else { selection.insert(row.id) }
    }

    func select(_ category: EmailCategory) {
        guard category != self.category else { return }
        self.category = category
        selection = []
        filter = ""
    }

    private func setSnapshot(_ new: EmailSnapshot?) {
        snapshot = new
        rowsCache = [:]
        selection.formIntersection(Set(rows(category).map(\.id)))
    }

    // MARK: Connect

    func saveClientAndConnect() {
        let client = GoogleOAuthClient(clientID: clientID, clientSecret: clientSecret)
        guard client.looksValid else {
            errorMessage = "The client ID ends with .apps.googleusercontent.com, and the secret is next to it in Google Cloud."
            return
        }
        GoogleAuth.saveClient(client)
        connection = .signedOut
        connect()
    }

    func connect() {
        guard !env.isDemo else { return }
        errorMessage = nil
        connection = .signingIn
        Task {
            do {
                try await auth.signIn()
                connection = .signedIn
                signInExpired = false
                startScan()
            } catch {
                connection = GoogleAuth.storedClient() == nil ? .needsClient : .signedOut
                if (error as? GoogleAuthError) != .cancelled { errorMessage = error.localizedDescription }
            }
        }
    }

    func cancelSignIn() {
        // The browser flow times out by itself; this just returns the screen to the connect state.
        connection = .signedOut
    }

    /// Forgets the token (revoked at Google) and the cached headers.
    func disconnect() {
        scanTask?.cancel()
        stage = nil
        if let account { store.delete(account: account) }
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
        setSnapshot(nil)
        Task { await auth.signOut() }
        connection = env.isDemo ? .signedIn : .signedOut
    }

    /// Back to the setup form to change the OAuth client.
    func editClient() {
        disconnect()
        EmailKeychain.delete("oauth-client")
        connection = .needsClient
    }

    // MARK: Scan

    func startScan() {
        guard connection == .signedIn, !isScanning else { return }
        errorMessage = nil
        stage = .connecting
        let service = service
        let previous = snapshot
        let isDemo = env.isDemo
        let sink: @Sendable (EmailScanProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.progress(progress) }
        }
        scanTask = Task { [weak self] in
            do {
                let result = try await service.scan(previous: previous, limit: Self.messageLimit, progress: sink)
                guard let self, !Task.isCancelled else { return }
                var merged = result
                merged.unsubscribed.merge(self.snapshot?.unsubscribed ?? [:]) { a, _ in a }
                self.setSnapshot(merged)
                self.stage = nil
                if !isDemo { self.persist(force: true) }
            } catch {
                guard let self else { return }
                self.stage = nil
                if Task.isCancelled || error is CancellationError { self.persist(force: true); return }
                self.fail(error)
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        stage = nil
        persist(force: true)
    }

    private func progress(_ progress: EmailScanProgress) {
        guard isScanning else { return }
        stage = progress.stage
        if var partial = progress.snapshot {
            partial.unsubscribed.merge(snapshot?.unsubscribed ?? [:]) { a, _ in a }
            setSnapshot(partial)
            persist(force: false)
        }
    }

    private func persist(force: Bool) {
        guard !env.isDemo, let snapshot, force || Date().timeIntervalSince(lastSave) > 10 else { return }
        lastSave = Date()
        UserDefaults.standard.set(snapshot.account, forKey: Self.accountKey)
        try? store.save(snapshot)
    }

    private func fail(_ error: Error) {
        if let auth = error as? GoogleAuthError, auth == .signInExpired || auth == .notSignedIn {
            signInExpired = auth == .signInExpired
            connection = .signedOut
        } else if (error as? GmailError) == .unauthorized {
            signInExpired = true
            connection = .signedOut
        }
        errorMessage = error.localizedDescription
    }

    // MARK: Actions

    func request(_ action: Action, app: AppModel) {
        guard !selectedRows.isEmpty, !isWorking else { return }
        // Archive only moves mail out of the Inbox and has Undo: no question first.
        if action == .archive { Task { await perform(.archive, app: app) } } else { pendingAction = action }
    }

    /// Text for the confirmation dialog.
    func confirmation(for action: Action) -> (title: String, message: String) {
        let rows = selectedRows
        let emails = CountFormat.grouped(rows.reduce(0) { $0 + $1.count })
        let senders = rows.count == 1 ? rows[0].title : "\(rows.count) senders"
        let unsub = rows.filter { $0.unsubscribe != nil }
        let manual = unsub.filter { $0.unsubscribe?.method != .oneClick }.count
        let manualNote = manual == 0 ? "" : " \(manual) of them need one more step in your browser or Mail, which opens for you."
        let noLink = rows.count - unsub.count
        let noLinkNote = noLink == 0 ? "" : " \(noLink) without an unsubscribe link will be skipped."
        switch action {
        case .archive:
            return ("Archive \(emails) emails?", "They leave the Inbox and stay in All Mail.")
        case .trash:
            return ("Move \(emails) emails to Trash?", "Gmail empties its Trash after 30 days. Until then you can restore them.")
        case .unsubscribe:
            return ("Unsubscribe from \(senders)?", "You will stop getting new emails from them. Emails you already have stay where they are." + manualNote + noLinkNote)
        case .unsubscribeArchive:
            return ("Unsubscribe from \(senders) and archive \(emails) emails?", "New emails stop, and the ones you have leave the Inbox." + manualNote + noLinkNote)
        case .unsubscribeTrash:
            return ("Unsubscribe from \(senders) and move \(emails) emails to Trash?", "New emails stop, and the ones you have go to Gmail's Trash for 30 days." + manualNote + noLinkNote)
        case .deleteDrafts:
            return ("Delete \(emails) drafts?", "Drafts are deleted for good and cannot be restored.")
        }
    }

    func perform(_ action: Action, app: AppModel) async {
        pendingAction = nil
        let rows = selectedRows
        guard !rows.isEmpty, let snapshot else { return }
        let ids = rows.flatMap(\.messageIDs)
        let dryRun = app.settings.dryRun

        if dryRun {
            log(action, rows: rows, dryRun: true, failures: [])
            app.showToast("Dry run: would \(action.title.lowercased()) \(describe(rows)). Nothing changed.",
                           secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }

        isWorking = true
        defer { isWorking = false; workNote = nil }
        var failures: [String] = []
        var unsubscribed: [String] = []
        var opened: [URL] = []

        if action.unsubscribes {
            let targets = rows.filter { $0.unsubscribe != nil && !$0.isMessage }
            for (i, row) in targets.enumerated() {
                workNote = "Unsubscribing \(i + 1) of \(targets.count)…"
                guard let options = row.unsubscribe else { continue }
                switch options.method {
                case .oneClick:
                    do {
                        try await service.unsubscribeOneClick(options.oneClickURL!)
                        unsubscribed.append(row.senderEmail)
                    } catch {
                        // The page link usually still works: open it for the user.
                        if let web = options.webURLs.first { opened.append(web) } else { failures.append("\(row.title): \(error.localizedDescription)") }
                    }
                case .web:
                    if let url = options.webURLs.first { opened.append(url); unsubscribed.append(row.senderEmail) }
                case .mail:
                    if let url = options.mailtoURLs.first { opened.append(url); unsubscribed.append(row.senderEmail) }
                }
            }
        }

        var undo: (() -> Void)?
        do {
            if action.archives {
                let inbox = ids.filter { snapshot.messages[$0]?.isInInbox == true }
                workNote = "Archiving \(CountFormat.grouped(inbox.count)) emails…"
                try await service.archive(inbox)
                update(inbox) { $0.labelIDs.remove(GmailLabel.inbox) }
                undo = { [weak self] in self?.undoArchive(inbox, app: app) }
            } else if action.trashes {
                workNote = "Moving \(CountFormat.grouped(ids.count)) emails to Trash…"
                try await service.trash(ids)
                update(ids) { $0.labelIDs.insert(GmailLabel.trash) }
                undo = { [weak self] in self?.undoTrash(ids, app: app) }
            } else if action == .deleteDrafts {
                workNote = "Deleting drafts…"
                let draftIDs = ids.compactMap { snapshot.draftIDs[$0] }
                let failed = Set(try await service.deleteDrafts(draftIDs))
                let deleted = ids.filter { snapshot.draftIDs[$0].map { !failed.contains($0) } ?? false }
                update(deleted) { $0.labelIDs.insert(GmailLabel.trash) }
                if !failed.isEmpty { failures.append("\(failed.count) drafts could not be deleted") }
            }
        } catch {
            failures.append(error.localizedDescription)
            fail(error)
        }

        if !unsubscribed.isEmpty {
            var updated = self.snapshot ?? snapshot
            for sender in unsubscribed { updated.unsubscribed[sender] = Date() }
            setSnapshot(updated)
        }
        persist(force: true)
        selection = []
        log(action, rows: rows, dryRun: false, failures: failures)
        for url in opened.prefix(10) { NSWorkspace.shared.open(url) }

        var text = done(action, rows: rows)
        if !opened.isEmpty { text += ". Finish \(opened.count == 1 ? "1 unsubscribe" : "\(opened.count) unsubscribes") in the opened \(opened.contains { $0.scheme == "mailto" } ? "windows" : "tabs")" }
        if opened.count > 10 { text += " (first 10 opened)" }
        if !failures.isEmpty { text += ". \(failures.count) failed: \(failures[0])" }
        app.showToast(text, undo: failures.isEmpty ? undo : nil)
    }

    private func update(_ ids: [String], _ change: (inout EmailMessage) -> Void) {
        guard var updated = snapshot else { return }
        for id in ids { if var m = updated.messages[id] { change(&m); updated.messages[id] = m } }
        setSnapshot(updated)
    }

    private func undoArchive(_ ids: [String], app: AppModel) {
        Task {
            do {
                try await service.moveToInbox(ids)
                update(ids) { $0.labelIDs.insert(GmailLabel.inbox) }
                persist(force: true)
                app.showToast("Moved \(CountFormat.grouped(ids.count)) emails back to the Inbox")
            } catch { fail(error) }
        }
    }

    private func undoTrash(_ ids: [String], app: AppModel) {
        Task {
            workNote = "Restoring…"
            isWorking = true
            defer { isWorking = false; workNote = nil }
            do {
                try await service.untrash(ids)
                update(ids) { $0.labelIDs.remove(GmailLabel.trash) }
                persist(force: true)
                app.showToast("Restored \(CountFormat.grouped(ids.count)) emails from Trash")
            } catch { fail(error) }
        }
    }

    private func describe(_ rows: [EmailRow]) -> String {
        let emails = rows.reduce(0) { $0 + $1.count }
        return rows.allSatisfy(\.isMessage) ? "\(CountFormat.grouped(emails)) emails"
            : "\(CountFormat.grouped(emails)) emails from \(rows.count == 1 ? rows[0].title : "\(rows.count) senders")"
    }

    private func done(_ action: Action, rows: [EmailRow]) -> String {
        switch action {
        case .archive: "Archived \(describe(rows))"
        case .trash: "Moved \(describe(rows)) to Trash"
        case .unsubscribe: "Unsubscribed from \(rows.count == 1 ? rows[0].title : "\(rows.count) senders")"
        case .unsubscribeArchive: "Unsubscribed and archived \(describe(rows))"
        case .unsubscribeTrash: "Unsubscribed and moved \(describe(rows)) to Trash"
        case .deleteDrafts: "Deleted \(CountFormat.grouped(rows.count)) drafts"
        }
    }

    /// One History line per action. "Paths" name senders, since emails have no file path.
    private func log(_ action: Action, rows: [EmailRow], dryRun: Bool, failures: [String]) {
        let emails = rows.reduce(0) { $0 + $1.count }
        let record = OperationRecord(
            date: Date(), module: .emailCleanup, mode: action == .deleteDrafts ? .delete : .trash, dryRun: dryRun,
            succeededCount: failures.isEmpty ? emails : 0, failedCount: failures.isEmpty ? 0 : emails, skippedCount: 0,
            bytesEstimated: rows.reduce(0) { $0 + $1.bytes }, bytesMeasured: nil,
            paths: rows.prefix(200).map { "Gmail · \(action.title) · \($0.isMessage ? $0.title : $0.senderEmail) (\($0.count))" },
            failures: failures.map { RemoveFailure(itemID: action.rawValue, path: "Gmail", message: $0) }
        )
        try? env.log.append(record)
    }
}
