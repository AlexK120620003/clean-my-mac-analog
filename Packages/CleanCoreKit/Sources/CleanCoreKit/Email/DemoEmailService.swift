import Foundation

/// A made-up Gmail mailbox for Settings > Advanced > Demo data and screenshots. Actions change it in memory.
public final class DemoEmailService: EmailService, @unchecked Sendable {
    public static let account = "demo.user@gmail.com"
    private let lock = NSLock()
    private var messages: [String: EmailMessage]
    private var drafts: [String: String]

    public init(now: Date = Date()) {
        let built = Self.build(now: now)
        messages = built.messages
        drafts = built.drafts
    }

    public func scan(previous: EmailSnapshot?, limit: Int, progress: @escaping @Sendable (EmailScanProgress) -> Void) async throws -> EmailSnapshot {
        progress(EmailScanProgress(stage: .connecting, snapshot: nil))
        try await Task.sleep(nanoseconds: 300_000_000)
        let (all, draftIDs) = lock.withLock { (messages, drafts) }
        let ids = Array(all.keys).sorted()
        progress(EmailScanProgress(stage: .listing(found: ids.count), snapshot: nil))
        var snapshot = EmailSnapshot(account: Self.account, unsubscribed: previous?.unsubscribed ?? [:])
        snapshot.draftIDs = draftIDs
        let steps = 6
        for step in 1...steps {
            try await Task.sleep(nanoseconds: 180_000_000)
            for id in ids.prefix(ids.count * step / steps) { snapshot.messages[id] = all[id] }
            progress(EmailScanProgress(stage: .fetching(done: snapshot.messages.count, total: ids.count), snapshot: snapshot))
        }
        snapshot.historyID = "demo"
        snapshot.updatedAt = Date()
        return snapshot
    }

    private func update(_ ids: [String], _ change: (inout EmailMessage) -> Void) {
        lock.withLock {
            for id in ids { if var m = messages[id] { change(&m); messages[id] = m } }
        }
    }

    public func archive(_ ids: [String]) async throws { update(ids) { $0.labelIDs.remove(GmailLabel.inbox) } }
    public func moveToInbox(_ ids: [String]) async throws { update(ids) { $0.labelIDs.insert(GmailLabel.inbox) } }
    public func trash(_ ids: [String]) async throws { update(ids) { $0.labelIDs.insert(GmailLabel.trash) } }
    public func untrash(_ ids: [String]) async throws { update(ids) { $0.labelIDs.remove(GmailLabel.trash) } }

    public func deleteDrafts(_ draftIDs: [String]) async throws -> [String] {
        lock.withLock {
            let gone = Set(draftIDs)
            for (message, draft) in drafts where gone.contains(draft) {
                messages[message] = nil
                drafts[message] = nil
            }
        }
        return []
    }

    public func unsubscribeOneClick(_ url: URL) async throws {
        try await Task.sleep(nanoseconds: 150_000_000)
    }

    // MARK: Data

    private struct Sender {
        let name: String
        let email: String
        let count: Int
        let labels: Set<String>
        let unsub: UnsubscribeOptions.Method?
        /// Share of emails opened, 0...1.
        let read: Double
        let size: Int64
        let everyDays: Double
    }

    private static let senders: [Sender] = [
        Sender(name: "Daily Deals", email: "deals@news.shopmart.com", count: 412, labels: [GmailLabel.promotions], unsub: .oneClick, read: 0.02, size: 62_000, everyDays: 1),
        Sender(name: "Medium Daily Digest", email: "noreply@medium.com", count: 365, labels: [GmailLabel.updates], unsub: .oneClick, read: 0.08, size: 48_000, everyDays: 1),
        Sender(name: "LinkedIn", email: "messages-noreply@linkedin.com", count: 288, labels: [GmailLabel.social], unsub: .oneClick, read: 0.15, size: 55_000, everyDays: 1.5),
        Sender(name: "Travelzoo", email: "newsletter@travelzoo.com", count: 204, labels: [GmailLabel.promotions], unsub: .web, read: 0, size: 81_000, everyDays: 2),
        Sender(name: "GitHub", email: "notifications@github.com", count: 640, labels: [GmailLabel.updates], unsub: .web, read: 0.6, size: 14_000, everyDays: 0.6),
        Sender(name: "Booking.com", email: "email.campaign@sg.booking.com", count: 156, labels: [GmailLabel.promotions], unsub: .oneClick, read: 0.05, size: 95_000, everyDays: 3),
        Sender(name: "Facebook", email: "notification@facebookmail.com", count: 233, labels: [GmailLabel.social], unsub: .oneClick, read: 0.1, size: 40_000, everyDays: 1.6),
        Sender(name: "Product Hunt Daily", email: "hello@digest.producthunt.com", count: 120, labels: [GmailLabel.promotions], unsub: .oneClick, read: 0, size: 70_000, everyDays: 3),
        Sender(name: "Apple", email: "news@insideapple.apple.com", count: 64, labels: [GmailLabel.promotions], unsub: .web, read: 0.3, size: 180_000, everyDays: 9),
        Sender(name: "Swift Forums", email: "swift@discoursemail.com", count: 190, labels: [GmailLabel.forums], unsub: .mail, read: 0.25, size: 12_000, everyDays: 2),
        Sender(name: "Old Navy", email: "oldnavy@email.oldnavy.com", count: 98, labels: [GmailLabel.promotions], unsub: .oneClick, read: 0, size: 110_000, everyDays: 7),
        Sender(name: "Bank Statements", email: "statements@mybank.com", count: 48, labels: [GmailLabel.updates], unsub: nil, read: 0.9, size: 210_000, everyDays: 30),
        Sender(name: "Nextdoor", email: "no-reply@rs.email.nextdoor.com", count: 87, labels: [GmailLabel.social], unsub: .oneClick, read: 0, size: 38_000, everyDays: 5),
        Sender(name: "Udemy", email: "udemy@email.udemy.com", count: 76, labels: [GmailLabel.promotions], unsub: .web, read: 0, size: 90_000, everyDays: 6),
        Sender(name: "Anna Kovalenko", email: "anna.k@gmail.com", count: 42, labels: [], unsub: nil, read: 1, size: 30_000, everyDays: 12),
        Sender(name: "Figma", email: "announcements@figma.com", count: 36, labels: [GmailLabel.updates], unsub: .oneClick, read: 0.2, size: 75_000, everyDays: 14),
        Sender(name: "Lucky Prize Center", email: "winner@prize-center.biz", count: 58, labels: [GmailLabel.spam], unsub: nil, read: 0, size: 22_000, everyDays: 3),
        Sender(name: "Crypto Signals", email: "alerts@cryptosig.xyz", count: 31, labels: [GmailLabel.spam], unsub: nil, read: 0, size: 18_000, everyDays: 4),
        Sender(name: "Photo Studio", email: "orders@photostudio.ie", count: 9, labels: [], unsub: nil, read: 1, size: 14_000_000, everyDays: 40),
    ]

    private static func build(now: Date) -> (messages: [String: EmailMessage], drafts: [String: String]) {
        var result: [String: EmailMessage] = [:]
        var drafts: [String: String] = [:]
        var rng = SplitMix(seed: 42)
        let subjects = ["Your weekly picks", "Last chance: 40% off", "New sign-in to your account", "Top stories for you",
                        "Invoice for November", "Don't miss out", "Re: project update", "Photos from the shoot"]
        for (s, sender) in senders.enumerated() {
            for i in 0..<sender.count {
                let id = String(format: "demo%02d%05d", s, i)
                var labels = sender.labels
                let isSpam = labels.contains(GmailLabel.spam)
                if !isSpam, Double(rng.next() % 1000) / 1000 >= sender.read { labels.insert(GmailLabel.unread) }
                if !isSpam, i < 120 || rng.next() % 3 == 0 { labels.insert(GmailLabel.inbox) }
                if isSpam { labels.insert(GmailLabel.unread) }
                let age = Double(i) * sender.everyDays * 86_400 + Double(rng.next() % 40_000)
                let header: String? = switch sender.unsub {
                case .oneClick?, .web?: "<https://\(EmailAddressParser.domain(of: sender.email))/unsubscribe?u=\(s)>"
                case .mail?: "<mailto:leave-\(s)@\(EmailAddressParser.domain(of: sender.email))>"
                case nil: nil
                }
                result[id] = EmailMessage(
                    id: id, threadID: id, senderName: sender.name, senderEmail: sender.email,
                    subject: subjects[(s + i) % subjects.count], date: now.addingTimeInterval(-age),
                    sizeBytes: sender.size + Int64(rng.next() % UInt64(max(sender.size / 3, 1))),
                    labelIDs: labels, listUnsubscribe: header, oneClickPost: sender.unsub == .oneClick
                )
            }
        }
        for i in 0..<7 {
            let id = "demodraft\(i)"
            result[id] = EmailMessage(id: id, senderName: "Me", senderEmail: account,
                                      subject: ["Re: dinner on Friday", "Quote request", "", "Feedback on the deck", "Resignation letter (do not send)", "Re: invoice", "Trip ideas"][i],
                                      date: now.addingTimeInterval(-Double(i * 23 + 2) * 86_400), sizeBytes: 4_000 + Int64(i) * 900,
                                      labelIDs: [GmailLabel.draft])
            drafts[id] = "r-demo-\(i)"
        }
        return (result, drafts)
    }
}

/// Small deterministic generator, so demo data looks the same on every launch.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
