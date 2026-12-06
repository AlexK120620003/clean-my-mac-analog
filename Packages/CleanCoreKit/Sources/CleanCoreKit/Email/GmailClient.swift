import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends one HTTP request. The macOS layer wraps URLSession; tests use a fake.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Hands out OAuth access tokens. `forceRefresh` after a 401.
public protocol AccessTokenProvider: Sendable {
    func accessToken(forceRefresh: Bool) async throws -> String
}

public enum GmailError: Error, Sendable, Equatable, LocalizedError {
    /// The token was refused even after a refresh: sign in again.
    case unauthorized
    case rateLimited
    /// The start history ID is too old; do a full listing.
    case historyExpired
    case http(status: Int, message: String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Google refused the sign-in. Connect Gmail again."
        case .rateLimited: "Gmail asked to slow down. Try again in a minute."
        case .historyExpired: "The saved scan is too old to update."
        case let .http(status, message): "Gmail answered \(status): \(message)"
        case let .badResponse(detail): "Unexpected answer from Gmail: \(detail)"
        }
    }
}

/// Gmail REST API v1, only the calls Email Cleanup needs (scope `gmail.modify`).
/// https://developers.google.com/workspace/gmail/api/reference/rest
public struct GmailClient: Sendable {
    public static let apiBase = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    public static let batchURL = URL(string: "https://gmail.googleapis.com/batch/gmail/v1")!
    /// Headers fetched with `format=metadata`. Nothing else of a message is read.
    public static let metadataHeaders = ["From", "Subject", "Date", "List-Unsubscribe", "List-Unsubscribe-Post"]
    /// Gmail's batch endpoint takes up to 100 calls; Google recommends 50 to stay under the rate limit.
    public static let batchSize = 50
    /// `messages.batchModify` takes up to 1000 IDs.
    public static let modifyChunk = 1000

    let transport: HTTPTransport
    let tokens: AccessTokenProvider

    public init(transport: HTTPTransport, tokens: AccessTokenProvider) {
        self.transport = transport
        self.tokens = tokens
    }

    // MARK: Plain calls

    public struct Profile: Sendable, Equatable {
        public let email: String
        public let messagesTotal: Int
        public let historyID: String
    }

    public func profile() async throws -> Profile {
        let json = try await getJSON("profile")
        guard let email = json["emailAddress"] as? String else { throw GmailError.badResponse("profile without an address") }
        return Profile(email: email.lowercased(), messagesTotal: json["messagesTotal"] as? Int ?? 0,
                       historyID: Self.string(json["historyId"]) ?? "")
    }

    public struct IDPage: Sendable, Equatable {
        public let ids: [String]
        public let nextPageToken: String?
    }

    /// One page (up to 500) of message IDs, newest first. Without labels: everything except Spam and Trash.
    public func listMessageIDs(labelID: String? = nil, pageToken: String?) async throws -> IDPage {
        var query = [URLQueryItem(name: "maxResults", value: "500")]
        if let labelID { query.append(URLQueryItem(name: "labelIds", value: labelID)) }
        if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let json = try await getJSON("messages", query: query)
        let ids = (json["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return IDPage(ids: ids, nextPageToken: json["nextPageToken"] as? String)
    }

    /// Draft ID for each draft's message ID.
    public func listDrafts() async throws -> [String: String] {
        var result: [String: String] = [:]
        var token: String?
        repeat {
            var query = [URLQueryItem(name: "maxResults", value: "500")]
            if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
            let json = try await getJSON("drafts", query: query)
            for draft in json["drafts"] as? [[String: Any]] ?? [] {
                if let id = draft["id"] as? String, let message = (draft["message"] as? [String: Any])?["id"] as? String {
                    result[message] = id
                }
            }
            token = json["nextPageToken"] as? String
        } while token != nil
        return result
    }

    public struct HistoryPage: Sendable {
        public var added: [String: Set<String>] = [:]
        public var deleted: Set<String> = []
        /// Current label set of messages whose labels changed (last record wins).
        public var labels: [String: Set<String>] = [:]
        public var nextPageToken: String?
        public var historyID: String?
    }

    /// Changes since `startHistoryID`. Throws `.historyExpired` when Gmail no longer has that point.
    public func history(since startHistoryID: String, pageToken: String?) async throws -> HistoryPage {
        var query = [URLQueryItem(name: "startHistoryId", value: startHistoryID), URLQueryItem(name: "maxResults", value: "500")]
        for type in ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"] {
            query.append(URLQueryItem(name: "historyTypes", value: type))
        }
        if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        let json: [String: Any]
        do {
            json = try await getJSON("history", query: query)
        } catch GmailError.http(status: 404, _) {
            throw GmailError.historyExpired
        }
        return Self.parseHistory(json)
    }

    static func parseHistory(_ json: [String: Any]) -> HistoryPage {
        var page = HistoryPage(nextPageToken: json["nextPageToken"] as? String, historyID: string(json["historyId"]))
        func message(_ entry: Any) -> (String, Set<String>?)? {
            guard let m = (entry as? [String: Any])?["message"] as? [String: Any], let id = m["id"] as? String else { return nil }
            return (id, (m["labelIds"] as? [String]).map(Set.init))
        }
        for record in json["history"] as? [[String: Any]] ?? [] {
            for entry in record["messagesAdded"] as? [Any] ?? [] {
                if let (id, labels) = message(entry) {
                    page.added[id] = labels ?? []
                    page.deleted.remove(id)
                }
            }
            for entry in record["messagesDeleted"] as? [Any] ?? [] {
                if let (id, _) = message(entry) {
                    page.deleted.insert(id)
                    page.added[id] = nil
                    page.labels[id] = nil
                }
            }
            for key in ["labelsAdded", "labelsRemoved"] {
                for entry in record[key] as? [Any] ?? [] {
                    if let (id, labels) = message(entry), let labels { page.labels[id] = labels }
                }
            }
        }
        return page
    }

    // MARK: Batched calls

    public struct MetadataResult: Sendable {
        public var messages: [EmailMessage] = []
        /// Rate-limited inside the batch: ask again later.
        public var retry: [String] = []
        /// Gone (404) or unreadable.
        public var missing: [String] = []
    }

    /// Metadata of up to `batchSize` messages in one HTTP request.
    public func metadata(_ ids: [String]) async throws -> MetadataResult {
        let headers = Self.metadataHeaders.map { "metadataHeaders=\($0)" }.joined(separator: "&")
        let calls = ids.map { BatchCall(method: "GET", path: "/gmail/v1/users/me/messages/\($0)?format=metadata&\(headers)") }
        let answers = try await batch(calls)
        var result = MetadataResult()
        for (id, answer) in zip(ids, answers) {
            switch answer?.status {
            case 200?:
                if let json = answer?.json, let message = Self.parseMessage(json) { result.messages.append(message) } else { result.missing.append(id) }
            case 429?:
                result.retry.append(id)
            case 403? where answer?.isRateLimit == true:
                result.retry.append(id)
            case nil, 500?, 502?, 503?:
                result.retry.append(id)
            default:
                result.missing.append(id)
            }
        }
        return result
    }

    /// Adds and removes labels on up to 1000 messages per call (archive: remove INBOX; trash: add TRASH).
    public func modify(_ ids: [String], add: [String] = [], remove: [String] = []) async throws {
        for chunk in ids.chunked(Self.modifyChunk) {
            let body: [String: Any] = ["ids": Array(chunk), "addLabelIds": add, "removeLabelIds": remove]
            _ = try await call(method: "POST", url: Self.apiBase.appendingPathComponent("messages/batchModify"),
                               body: try JSONSerialization.data(withJSONObject: body))
        }
    }

    /// `messages.trash` one by one in batches. Fallback when batchModify refuses the TRASH label.
    public func trashEach(_ ids: [String]) async throws -> [String] {
        try await perEach(ids) { BatchCall(method: "POST", path: "/gmail/v1/users/me/messages/\($0)/trash") }
    }

    public func untrashEach(_ ids: [String]) async throws -> [String] {
        try await perEach(ids) { BatchCall(method: "POST", path: "/gmail/v1/users/me/messages/\($0)/untrash") }
    }

    /// Permanently deletes drafts. Returns the draft IDs that failed.
    public func deleteDrafts(_ draftIDs: [String]) async throws -> [String] {
        try await perEach(draftIDs) { BatchCall(method: "DELETE", path: "/gmail/v1/users/me/drafts/\($0)") }
    }

    private func perEach(_ ids: [String], _ make: (String) -> BatchCall) async throws -> [String] {
        var failed: [String] = []
        for chunk in ids.chunked(Self.batchSize) {
            let answers = try await batch(chunk.map(make))
            for (id, answer) in zip(chunk, answers) where !(200..<300).contains(answer?.status ?? 0) {
                failed.append(id)
            }
        }
        return failed
    }

    public struct BatchCall: Sendable {
        public let method: String
        public let path: String
        public var body: Data?
    }

    public struct BatchAnswer: Sendable {
        public let status: Int
        public let body: Data

        public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
        var isRateLimit: Bool {
            let text = String(decoding: body, as: UTF8.self)
            return text.contains("rateLimitExceeded") || text.contains("userRateLimitExceeded") || text.contains("RESOURCE_EXHAUSTED")
        }
    }

    /// One multipart/mixed request with several API calls. Answers come back in call order (nil when missing).
    public func batch(_ calls: [BatchCall]) async throws -> [BatchAnswer?] {
        guard !calls.isEmpty else { return [] }
        let boundary = "batch_cleananalog_\(UUID().uuidString)"
        let body = Self.batchBody(calls, boundary: boundary)
        let (data, response) = try await call(method: "POST", url: Self.batchURL, body: body,
                                              contentType: "multipart/mixed; boundary=\(boundary)")
        guard let type = response.value(forHTTPHeaderField: "Content-Type"), let responseBoundary = Self.boundary(type) else {
            throw GmailError.badResponse("batch answer without a boundary")
        }
        let parts = Self.parseBatch(data, boundary: responseBoundary)
        return calls.indices.map { parts["item\($0)"] }
    }

    static func batchBody(_ calls: [BatchCall], boundary: String) -> Data {
        var out = Data()
        func line(_ s: String = "") { out.append(Data((s + "\r\n").utf8)) }
        for (i, call) in calls.enumerated() {
            line("--\(boundary)")
            line("Content-Type: application/http")
            line("Content-ID: <item\(i)>")
            line()
            line("\(call.method) \(call.path) HTTP/1.1")
            if let body = call.body {
                line("Content-Type: application/json")
                line("Content-Length: \(body.count)")
                line()
                out.append(body)
                line()
            } else {
                line()
            }
        }
        line("--\(boundary)--")
        return out
    }

    static func boundary(_ contentType: String) -> String? {
        for piece in contentType.split(separator: ";") {
            let kv = piece.trimmingCharacters(in: .whitespaces)
            if kv.lowercased().hasPrefix("boundary=") {
                return String(kv.dropFirst("boundary=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    /// Answers keyed by Content-ID without the `response-` prefix (`item3`).
    static func parseBatch(_ data: Data, boundary: String) -> [String: BatchAnswer] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var result: [String: BatchAnswer] = [:]
        for part in text.components(separatedBy: "--\(boundary)") {
            // Part headers, blank line, HTTP status line and headers, blank line, body.
            let sections = part.components(separatedBy: "\n\n")
            guard sections.count >= 2 else { continue }
            let outer = sections[0]
            guard let idLine = outer.split(separator: "\n").first(where: { $0.lowercased().hasPrefix("content-id:") }) else { continue }
            var id = idLine.dropFirst("content-id:".count).trimmingCharacters(in: .whitespaces)
            id = id.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            if id.hasPrefix("response-") { id.removeFirst("response-".count) }
            let inner = sections[1]
            guard let statusLine = inner.split(separator: "\n").first, statusLine.hasPrefix("HTTP/") else { continue }
            let pieces = statusLine.split(separator: " ")
            guard pieces.count >= 2, let status = Int(pieces[1]) else { continue }
            let body = sections.dropFirst(2).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            result[id] = BatchAnswer(status: status, body: Data(body.utf8))
        }
        return result
    }

    static func parseMessage(_ json: [String: Any]) -> EmailMessage? {
        guard let id = json["id"] as? String else { return nil }
        var headers: [String: String] = [:]
        for header in ((json["payload"] as? [String: Any])?["headers"] as? [[String: Any]]) ?? [] {
            if let name = header["name"] as? String, let value = header["value"] as? String { headers[name.lowercased()] = value }
        }
        let from = EmailAddressParser.parse(headers["from"] ?? "")
        let millis = Double(string(json["internalDate"]) ?? "") ?? 0
        let size: Int64 = (json["sizeEstimate"] as? Int).map(Int64.init) ?? Int64(string(json["sizeEstimate"]) ?? "") ?? 0
        let post = headers["list-unsubscribe-post"]?.lowercased().replacingOccurrences(of: " ", with: "")
        return EmailMessage(
            id: id,
            threadID: json["threadId"] as? String ?? "",
            senderName: from.name,
            senderEmail: from.email,
            subject: headers["subject"] ?? "",
            date: Date(timeIntervalSince1970: millis / 1000),
            sizeBytes: size,
            labelIDs: Set(json["labelIds"] as? [String] ?? []),
            listUnsubscribe: headers["list-unsubscribe"],
            oneClickPost: post?.contains("list-unsubscribe=one-click") ?? false
        )
    }

    static func string(_ any: Any?) -> String? {
        switch any {
        case let s as String: s
        case let n as Int: String(n)
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }

    // MARK: HTTP

    private func getJSON(_ path: String, query: [URLQueryItem] = []) async throws -> [String: Any] {
        var components = URLComponents(url: Self.apiBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        let (data, _) = try await call(method: "GET", url: components.url!)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw GmailError.badResponse("not JSON")
        }
        return json
    }

    /// Authorized request with one token refresh on 401 and backoff on 429 / 5xx.
    @discardableResult
    func call(method: String, url: URL, body: Data? = nil, contentType: String = "application/json") async throws -> (Data, HTTPURLResponse) {
        var forceRefresh = false
        var attempt = 0
        while true {
            let token = try await tokens.accessToken(forceRefresh: forceRefresh)
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await transport.send(request)
            let status = response.statusCode
            if (200..<300).contains(status) { return (data, response) }
            if status == 401 {
                if forceRefresh { throw GmailError.unauthorized }
                forceRefresh = true
                continue
            }
            let answer = BatchAnswer(status: status, body: data)
            if status == 429 || status >= 500 || (status == 403 && answer.isRateLimit) {
                attempt += 1
                if attempt > 5 { throw status == 429 || status == 403 ? GmailError.rateLimited : GmailError.http(status: status, message: Self.message(data)) }
                try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt))) * 500_000_000)
                continue
            }
            throw GmailError.http(status: status, message: Self.message(data))
        }
    }

    static func message(_ data: Data) -> String {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}

extension Array {
    func chunked(_ size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
    }
}
