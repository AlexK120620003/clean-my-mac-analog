import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CleanCoreKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func message(_ id: String, from: String = "news@shop.com", labels: Set<String> = [GmailLabel.inbox],
                     unsub: String? = nil, oneClick: Bool = false, size: Int64 = 1_000, daysAgo: Double = 1) -> EmailMessage {
    EmailMessage(id: id, senderName: "Shop", senderEmail: from, subject: "Hi", date: now.addingTimeInterval(-daysAgo * 86_400),
                 sizeBytes: size, labelIDs: labels, listUnsubscribe: unsub, oneClickPost: oneClick)
}

@Suite("Email headers")
struct EmailHeaderTests {
    @Test func parsesListUnsubscribeWithOneClick() {
        let options = UnsubscribeOptions(header: "<mailto:leave@shop.com?subject=unsub>, <https://shop.com/u?id=1\r\n 2>", oneClickPost: true)
        #expect(options.mailtoURLs.map(\.absoluteString) == ["mailto:leave@shop.com?subject=unsub"])
        #expect(options.webURLs.map(\.absoluteString) == ["https://shop.com/u?id=12"])
        #expect(options.method == .oneClick)
        #expect(options.oneClickURL?.host == "shop.com")
    }

    @Test func oneClickNeedsTheFirstWebLinkToBeHTTPS() {
        let plain = UnsubscribeOptions(header: "<http://shop.com/u>", oneClickPost: true)
        #expect(plain.method == .web)
        #expect(plain.oneClickURL == nil)
        let noPost = UnsubscribeOptions(header: "<https://shop.com/u>", oneClickPost: false)
        #expect(noPost.method == .web)
        let mailOnly = UnsubscribeOptions(header: "<mailto:x@y.com>", oneClickPost: true)
        #expect(mailOnly.method == .mail)
        #expect(UnsubscribeOptions(header: "garbage", oneClickPost: false).isEmpty)
    }

    @Test func parsesFromHeaders() {
        #expect(EmailAddressParser.parse("\"Shop, Inc.\" <News@Shop.com>") == ("Shop, Inc.", "news@shop.com"))
        #expect(EmailAddressParser.parse("news@shop.com") == ("news@shop.com", "news@shop.com"))
        #expect(EmailAddressParser.parse("news@shop.com (Shop)") == ("Shop", "news@shop.com"))
        #expect(EmailAddressParser.parse("<a@b.io>") == ("a@b.io", "a@b.io"))
        #expect(EmailAddressParser.domain(of: "x@mail.shop.co.uk") == "shop.co.uk")
        #expect(EmailAddressParser.domain(of: "x@news.shop.com") == "shop.com")
    }
}

@Suite("Email analysis")
struct EmailAnalysisTests {
    @Test func groupsSubscriptionsBySenderNewestLinkFirst() {
        let messages = [
            message("1", unsub: "<https://shop.com/old>", daysAgo: 10),
            message("2", unsub: "<https://shop.com/new>", oneClick: true, daysAgo: 1),
            message("3", from: "friend@gmail.com"),
            message("4", labels: [GmailLabel.spam], unsub: "<https://shop.com/x>"),
        ]
        let rows = EmailAnalysis.rows(.subscriptions, in: messages, now: now)
        #expect(rows.count == 1)
        #expect(rows[0].messageIDs == ["2", "1"])
        #expect(rows[0].unsubscribe?.oneClickURL?.path == "/new")
    }

    @Test func neverOpenedNeedsThreeUnreadAndNoRead() {
        let unread: Set<String> = [GmailLabel.inbox, GmailLabel.unread]
        let messages = [
            message("a1", from: "a@x.com", labels: unread), message("a2", from: "a@x.com", labels: unread), message("a3", from: "a@x.com", labels: unread),
            message("b1", from: "b@x.com", labels: unread), message("b2", from: "b@x.com", labels: unread), message("b3", from: "b@x.com"),
            message("c1", from: "c@x.com", labels: unread),
        ]
        #expect(EmailAnalysis.rows(.neverOpened, in: messages, now: now).map(\.senderEmail) == ["a@x.com"])
    }

    @Test func largeOldPromotionsSpamAndDrafts() {
        let messages = [
            message("big", size: 6_000_000),
            message("bigStar", labels: [GmailLabel.starred], size: 9_000_000),
            message("oldPromo", labels: [GmailLabel.promotions], daysAgo: 400),
            message("newPromo", labels: [GmailLabel.promotions], daysAgo: 3),
            message("spam", labels: [GmailLabel.spam]),
            message("draft", labels: [GmailLabel.draft]),
            message("trashed", labels: [GmailLabel.trash, GmailLabel.promotions], daysAgo: 400),
        ]
        #expect(EmailAnalysis.rows(.largeEmails, in: messages, now: now).map(\.messageIDs) == [["big"]])
        #expect(EmailAnalysis.rows(.oldPromotions, in: messages, now: now).flatMap(\.messageIDs) == ["oldPromo"])
        #expect(EmailAnalysis.rows(.spam, in: messages, now: now).flatMap(\.messageIDs) == ["spam"])
        #expect(EmailAnalysis.rows(.drafts, in: messages, now: now).flatMap(\.messageIDs) == ["draft"])
        #expect(EmailAnalysis.rows(.topSenders, in: messages, now: now).flatMap(\.messageIDs).contains("spam") == false)
    }
}

@Suite("Gmail API")
struct GmailAPITests {
    @Test func buildsAndParsesBatches() throws {
        let body = String(decoding: GmailClient.batchBody([.init(method: "GET", path: "/gmail/v1/users/me/messages/a")], boundary: "B"), as: UTF8.self)
        #expect(body.contains("--B\r\nContent-Type: application/http\r\nContent-ID: <item0>\r\n\r\nGET /gmail/v1/users/me/messages/a HTTP/1.1\r\n"))
        #expect(body.hasSuffix("--B--\r\n"))

        let answer = """
        --batch_x\r
        Content-Type: application/http\r
        Content-ID: <response-item0>\r
        \r
        HTTP/1.1 200 OK\r
        Content-Type: application/json; charset=UTF-8\r
        \r
        {"id":"m1","threadId":"t1","labelIds":["INBOX","UNREAD","CATEGORY_PROMOTIONS"],"sizeEstimate":5120,"internalDate":"1800000000000",\
        "payload":{"headers":[{"name":"From","value":"Shop <news@shop.com>"},{"name":"Subject","value":"Sale"},\
        {"name":"List-Unsubscribe","value":"<https://shop.com/u>"},{"name":"List-Unsubscribe-Post","value":"List-Unsubscribe=One-Click"}]}}\r
        --batch_x\r
        Content-Type: application/http\r
        Content-ID: <response-item1>\r
        \r
        HTTP/1.1 404 Not Found\r
        \r
        {"error":{"code":404}}\r
        --batch_x--\r
        """
        let parts = GmailClient.parseBatch(Data(answer.utf8), boundary: "batch_x")
        #expect(parts["item1"]?.status == 404)
        let json = try #require(parts["item0"]?.json)
        let parsed = try #require(GmailClient.parseMessage(json))
        #expect(parsed.senderEmail == "news@shop.com")
        #expect(parsed.sizeBytes == 5120)
        #expect(parsed.date == now)
        #expect(parsed.isUnread && parsed.isInInbox)
        #expect(parsed.unsubscribe?.method == .oneClick)
        #expect(GmailClient.boundary("multipart/mixed; boundary=batch_x") == "batch_x")
    }

    @Test func parsesHistory() {
        let json: [String: Any] = [
            "historyId": "99",
            "history": [
                ["messagesAdded": [["message": ["id": "n1", "labelIds": ["INBOX"]]]]],
                ["labelsRemoved": [["message": ["id": "o1", "labelIds": ["CATEGORY_UPDATES"]], "labelIds": ["INBOX"]]]],
                ["messagesDeleted": [["message": ["id": "o2"]]]],
            ],
        ]
        let page = GmailClient.parseHistory(json)
        #expect(page.historyID == "99")
        #expect(page.added["n1"] == [GmailLabel.inbox])
        #expect(page.labels["o1"] == ["CATEGORY_UPDATES"])
        #expect(page.deleted == ["o2"])
    }

    @Test func scanListsFetchesAndThenSyncsByHistory() async throws {
        let fake = FakeGmail()
        let service = GmailEmailService(client: GmailClient(transport: fake, tokens: FakeTokens()), web: fake, pace: 0)
        let first = try await service.scan(previous: nil, limit: 1000) { _ in }
        #expect(first.account == "me@gmail.com")
        #expect(Set(first.messages.keys) == ["m1", "m2", "s1"])
        #expect(first.historyID == "100")
        #expect(first.draftIDs == ["m2": "d2"])

        fake.historyMode = true
        let second = try await service.scan(previous: first, limit: 1000) { _ in }
        #expect(second.messages["m1"] == nil)
        #expect(second.messages["m3"] != nil)
        #expect(second.messages["m2"]?.labelIDs == ["DRAFT", "STARRED"])
    }

    @Test func rateLimitedBatchesShrinkAndEveryMessageIsRead() async throws {
        let fake = FakeGmail()
        fake.inbox = (0..<300).map { "m\($0)" }
        fake.concurrencyLimit = 8
        let service = GmailEmailService(client: GmailClient(transport: fake, tokens: FakeTokens()), web: fake, pace: 0, retryPause: 0)
        let snapshot = try await service.scan(previous: nil, limit: 1000) { _ in }
        #expect(snapshot.messages.count == 301)
        // After the first rate-limited batch, batches settle at or below the limit instead of staying at 20+.
        #expect(fake.batchSizes.first == 20)
        #expect(fake.batchSizes.suffix(10).allSatisfy { $0 <= 10 })
    }

    @Test func oneClickPostsTheFormBody() async throws {
        let fake = FakeGmail()
        try await GmailEmailService.postOneClick(URL(string: "https://shop.com/u")!, transport: fake)
        let sent = try #require(fake.requests.last)
        #expect(sent.httpMethod == "POST")
        #expect(String(decoding: sent.httpBody ?? Data(), as: UTF8.self) == "List-Unsubscribe=One-Click")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil)
    }
}

private struct FakeTokens: AccessTokenProvider {
    func accessToken(forceRefresh: Bool) async throws -> String { "token" }
}

private final class FakeGmail: HTTPTransport, @unchecked Sendable {
    var historyMode = false
    var inbox = ["m1", "m2"]
    /// Batch calls past this many answer 429, like Gmail's per-user concurrency limit.
    var concurrencyLimit = Int.max
    var batchSizes: [Int] = []
    var requests: [URLRequest] = []
    private let lock = NSLock()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let url = request.url!
        let path = url.path
        var headers = ["Content-Type": "application/json"]
        var body: Any = [String: Any]()
        if path.hasSuffix("/profile") {
            body = ["emailAddress": "Me@gmail.com", "messagesTotal": 3, "historyId": "100"]
        } else if path.hasSuffix("/messages") {
            let spam = url.query?.contains("labelIds=SPAM") == true
            body = ["messages": (spam ? ["s1"] : inbox).map { ["id": $0] }]
        } else if path.hasSuffix("/drafts") {
            body = ["drafts": [["id": "d2", "message": ["id": "m2"]]]]
        } else if path.hasSuffix("/history") {
            body = ["historyId": "120", "history": [
                ["messagesDeleted": [["message": ["id": "m1"]]]],
                ["messagesAdded": [["message": ["id": "m3", "labelIds": ["INBOX"]]]]],
                ["labelsAdded": [["message": ["id": "m2", "labelIds": ["DRAFT", "STARRED"]]]]],
            ]]
        } else if path.hasSuffix("/batch/gmail/v1") {
            let text = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            let ids = text.components(separatedBy: "/messages/").dropFirst().map { String($0.prefix { $0 != "?" && $0 != " " }) }
            lock.withLock { batchSizes.append(ids.count) }
            var out = ""
            for (i, id) in ids.enumerated() {
                if i >= concurrencyLimit {
                    out += "--resp\r\nContent-Type: application/http\r\nContent-ID: <response-item\(i)>\r\n\r\nHTTP/1.1 429 Too Many Requests\r\n\r\n"
                    out += "{\"error\":{\"code\":429,\"message\":\"Too many concurrent requests for user\",\"status\":\"RESOURCE_EXHAUSTED\"}}\r\n"
                    continue
                }
                let labels = id == "s1" ? "[\"SPAM\"]" : id == "m2" ? "[\"DRAFT\"]" : "[\"INBOX\"]"
                out += "--resp\r\nContent-Type: application/http\r\nContent-ID: <response-item\(i)>\r\n\r\nHTTP/1.1 200 OK\r\n\r\n"
                out += "{\"id\":\"\(id)\",\"labelIds\":\(labels),\"sizeEstimate\":100,\"internalDate\":\"1800000000000\",\"payload\":{\"headers\":[{\"name\":\"From\",\"value\":\"a@b.com\"}]}}\r\n"
            }
            out += "--resp--\r\n"
            headers["Content-Type"] = "multipart/mixed; boundary=resp"
            return (Data(out.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
        } else if path == "/u" {
            return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let data = try JSONSerialization.data(withJSONObject: body)
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
    }
}
