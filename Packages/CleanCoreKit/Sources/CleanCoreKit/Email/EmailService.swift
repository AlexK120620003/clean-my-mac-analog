import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where a scan is.
public struct EmailScanProgress: Sendable {
    public enum Stage: Sendable, Equatable {
        case connecting
        /// Listing message IDs; `found` so far.
        case listing(found: Int)
        /// Reading headers of new messages.
        case fetching(done: Int, total: Int)
    }

    public let stage: Stage
    /// The mailbox as far as it is known, so results can be reviewed while the scan goes on.
    public let snapshot: EmailSnapshot?

    public init(stage: Stage, snapshot: EmailSnapshot?) {
        self.stage = stage
        self.snapshot = snapshot
    }
}

/// Everything Email Cleanup asks of a mailbox. Live: Gmail. Demo data: `DemoEmailService`.
public protocol EmailService: Sendable {
    /// Brings `previous` up to date (or builds a snapshot from scratch). Cancellable; `progress` carries
    /// partial snapshots worth saving, so a cancelled scan resumes where it stopped.
    func scan(previous: EmailSnapshot?, limit: Int, progress: @escaping @Sendable (EmailScanProgress) -> Void) async throws -> EmailSnapshot
    func archive(_ ids: [String]) async throws
    func moveToInbox(_ ids: [String]) async throws
    func trash(_ ids: [String]) async throws
    func untrash(_ ids: [String]) async throws
    /// Permanent. Returns the draft IDs that could not be deleted.
    func deleteDrafts(_ draftIDs: [String]) async throws -> [String]
    /// RFC 8058 one-click POST.
    func unsubscribeOneClick(_ url: URL) async throws
}

/// The live Gmail mailbox.
public struct GmailEmailService: EmailService {
    let client: GmailClient
    /// Plain transport for unsubscribe POSTs: no Gmail token, no cookies, redirects not followed.
    let web: HTTPTransport
    /// Seconds a batch of 50 metadata calls must take at least: 50 `messages.get` cost 250 quota units,
    /// the per-user limit per second. Smaller batches wait proportionally less.
    let pace: Double
    /// Seconds to pause after a rate-limited batch (doubled while nothing gets through).
    let retryPause: Double

    public init(client: GmailClient, web: HTTPTransport, pace: Double = 1.0, retryPause: Double = 1.0) {
        self.client = client
        self.web = web
        self.pace = pace
        self.retryPause = retryPause
    }

    public func scan(previous: EmailSnapshot?, limit: Int, progress: @escaping @Sendable (EmailScanProgress) -> Void) async throws -> EmailSnapshot {
        progress(EmailScanProgress(stage: .connecting, snapshot: nil))
        let profile = try await client.profile()
        var snapshot = previous?.account == profile.email ? previous! : EmailSnapshot(account: profile.email)
        var toFetch: [String] = []

        var synced = false
        if let since = snapshot.historyID, !snapshot.truncated {
            do {
                toFetch = try await applyHistory(since: since, to: &snapshot)
                synced = true
            } catch GmailError.historyExpired {
                synced = false
            }
        }
        if !synced {
            toFetch = try await fullListing(into: &snapshot, limit: limit, progress: progress)
        }
        snapshot.draftIDs = try await client.listDrafts()
        // The history point is taken before listing: changes made during the scan come in next time.
        snapshot.historyID = nil
        try await fetch(toFetch, into: &snapshot, progress: progress)
        snapshot.historyID = profile.historyID
        snapshot.updatedAt = Date()
        return snapshot
    }

    /// New and changed messages since the last scan. Returns IDs whose headers are still unknown.
    private func applyHistory(since: String, to snapshot: inout EmailSnapshot) async throws -> [String] {
        var token: String?
        var fetch: Set<String> = []
        repeat {
            try Task.checkCancellation()
            let page = try await client.history(since: since, pageToken: token)
            for id in page.deleted {
                snapshot.messages[id] = nil
                fetch.remove(id)
            }
            for (id, labels) in page.added where !labels.contains(GmailLabel.trash) {
                if snapshot.messages[id] == nil { fetch.insert(id) }
            }
            for (id, labels) in page.labels {
                if labels.contains(GmailLabel.trash) {
                    snapshot.messages[id] = nil
                    fetch.remove(id)
                } else if snapshot.messages[id] != nil {
                    snapshot.messages[id]?.labelIDs = labels
                } else if page.added[id] == nil, !labels.isEmpty {
                    // Back from Trash, or older than the limit: read it now.
                    fetch.insert(id)
                }
            }
            token = page.nextPageToken
        } while token != nil
        return Array(fetch)
    }

    /// Lists IDs (newest first, up to `limit`, plus Spam), drops cached messages that are gone,
    /// and returns the IDs not cached yet.
    private func fullListing(into snapshot: inout EmailSnapshot, limit: Int, progress: @escaping @Sendable (EmailScanProgress) -> Void) async throws -> [String] {
        var ids: [String] = []
        var seen: Set<String> = []
        var truncated = false
        for label in [nil, GmailLabel.spam] as [String?] {
            var token: String?
            repeat {
                try Task.checkCancellation()
                let page = try await client.listMessageIDs(labelID: label, pageToken: token)
                for id in page.ids where seen.insert(id).inserted { ids.append(id) }
                token = page.nextPageToken
                progress(EmailScanProgress(stage: .listing(found: ids.count), snapshot: nil))
                if label == nil, ids.count >= limit {
                    truncated = token != nil || ids.count > limit
                    if ids.count > limit {
                        ids.removeLast(ids.count - limit)
                        seen = Set(ids)
                    }
                    token = nil
                }
            } while token != nil
        }
        snapshot.truncated = truncated
        snapshot.messages = snapshot.messages.filter { seen.contains($0.key) }
        return ids.filter { snapshot.messages[$0] == nil }
    }

    /// Batch sizes for reading headers. Gmail runs the calls of one batch in parallel, and a batch of 50
    /// usually trips the per-user concurrency limit (429 "Too many concurrent requests") for part of it.
    /// So start small, halve on a rate limit, grow while batches come back clean.
    static let startBatch = 20
    static let minBatch = 5
    /// A message rate-limited this many times is counted as unreadable so the scan always ends.
    static let maxAttempts = 8

    private func fetch(_ ids: [String], into snapshot: inout EmailSnapshot, progress: @escaping @Sendable (EmailScanProgress) -> Void) async throws {
        var queue = ids[...]
        var attempts: [String: Int] = [:]
        var done = 0
        var size = Self.startBatch
        var backoff = 0.0
        let total = ids.count
        progress(EmailScanProgress(stage: .fetching(done: 0, total: total), snapshot: snapshot))
        while !queue.isEmpty {
            try Task.checkCancellation()
            let started = Date()
            let chunk = Array(queue.prefix(size))
            queue = queue.dropFirst(chunk.count)
            let result = try await client.metadata(chunk)
            for message in result.messages where !message.labelIDs.contains(GmailLabel.trash) {
                snapshot.messages[message.id] = message
            }
            done += result.messages.count + result.missing.count
            var retry: [String] = []
            for id in result.retry {
                attempts[id, default: 0] += 1
                if attempts[id]! >= Self.maxAttempts { done += 1 } else { retry.append(id) }
            }
            if retry.isEmpty {
                backoff = 0
                size = min(size + 5, GmailClient.batchSize)
            } else {
                // Retried first, so the progress count keeps moving in order.
                queue = retry[...] + queue
                size = max(size / 2, Self.minBatch)
                // Part of the batch went through: a short pause is enough. Nothing went through: back off harder.
                backoff = result.messages.isEmpty && result.missing.isEmpty ? min(max(backoff * 2, 2 * retryPause), 16 * retryPause) : retryPause
            }
            progress(EmailScanProgress(stage: .fetching(done: done, total: total), snapshot: snapshot))
            // `pace` is the time a full batch of 50 needs to stay under 250 quota units a second.
            let minimum = pace * Double(chunk.count) / Double(GmailClient.batchSize)
            let wait = max(minimum - Date().timeIntervalSince(started), 0) + backoff
            if wait > 0, !queue.isEmpty { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
    }

    public func archive(_ ids: [String]) async throws {
        try await client.modify(ids, remove: [GmailLabel.inbox])
    }

    public func moveToInbox(_ ids: [String]) async throws {
        try await client.modify(ids, add: [GmailLabel.inbox])
    }

    public func trash(_ ids: [String]) async throws {
        do {
            try await client.modify(ids, add: [GmailLabel.trash])
        } catch GmailError.http(status: 400, _) {
            // Some accounts refuse TRASH in batchModify: fall back to messages.trash.
            let failed = try await client.trashEach(ids)
            if !failed.isEmpty { throw GmailError.http(status: 400, message: "\(failed.count) emails could not be moved to Trash") }
        }
    }

    public func untrash(_ ids: [String]) async throws {
        let failed = try await client.untrashEach(ids)
        if !failed.isEmpty { throw GmailError.http(status: 400, message: "\(failed.count) emails could not be restored") }
    }

    public func deleteDrafts(_ draftIDs: [String]) async throws -> [String] {
        try await client.deleteDrafts(draftIDs)
    }

    public func unsubscribeOneClick(_ url: URL) async throws {
        try await Self.postOneClick(url, transport: web)
    }

    /// `POST` with body `List-Unsubscribe=One-Click`. A redirect counts as accepted (RFC 8058 senders often answer 302).
    public static func postOneClick(_ url: URL, transport: HTTPTransport) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        let (data, response) = try await transport.send(request)
        guard (200..<400).contains(response.statusCode) else {
            throw GmailError.http(status: response.statusCode, message: GmailClient.message(data))
        }
    }
}

/// Saves snapshots as JSON in `~/Library/Application Support/CleanAnalog/Email`, readable by the user only.
public struct EmailSnapshotStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func defaultDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/CleanAnalog/Email")
    }

    func url(for account: String) -> URL {
        let safe = account.lowercased().map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "@" || $0 == "-" ? $0 : "_" }
        return directory.appendingPathComponent(String(safe) + ".json")
    }

    public func load(account: String) -> EmailSnapshot? {
        guard let data = try? Data(contentsOf: url(for: account)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(EmailSnapshot.self, from: data)
    }

    public func save(_ snapshot: EmailSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(snapshot)
        let target = url(for: snapshot.account)
        try data.write(to: target, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    public func delete(account: String) {
        try? FileManager.default.removeItem(at: url(for: account))
    }
}
