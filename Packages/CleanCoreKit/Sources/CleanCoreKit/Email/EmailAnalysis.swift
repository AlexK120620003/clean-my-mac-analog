import Foundation

/// Groups of mail Email Cleanup offers for review (left column of the screen).
public enum EmailCategory: String, CaseIterable, Sendable, Identifiable, Codable {
    /// Senders with an unsubscribe link: newsletters and mailing lists.
    case subscriptions
    /// Senders of three or more emails, none of which was ever opened.
    case neverOpened
    /// Gmail's Promotions tab, older than six months.
    case oldPromotions
    case promotions
    case social
    case updates
    case forums
    /// Everyone, by number of emails.
    case topSenders
    /// Single emails over 5 MB.
    case largeEmails
    case spam
    case drafts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .subscriptions: "Subscriptions"
        case .neverOpened: "Never Opened"
        case .oldPromotions: "Old Promotions"
        case .promotions: "Promotions"
        case .social: "Social"
        case .updates: "Updates"
        case .forums: "Forums"
        case .topSenders: "Top Senders"
        case .largeEmails: "Large Emails"
        case .spam: "Spam"
        case .drafts: "Drafts"
        }
    }

    public var summary: String {
        switch self {
        case .subscriptions: "Newsletters and mailing lists that carry an unsubscribe link. Unsubscribe from the ones you no longer read."
        case .neverOpened: "Senders who mailed you at least three times without you opening a single email."
        case .oldPromotions: "Promotions older than six months. Offers this old have expired."
        case .promotions: "Everything Gmail put in the Promotions tab, by sender."
        case .social: "Notifications from social networks and dating, media and community sites."
        case .updates: "Receipts, bills, statements and other automatic notifications."
        case .forums: "Mailing lists, discussion boards and online groups."
        case .topSenders: "Senders with the most emails in your mailbox."
        case .largeEmails: "Emails over 5 MB, usually because of attachments. Starred emails are left out."
        case .spam: "Emails already in Spam. Gmail deletes them after 30 days anyway."
        case .drafts: "Unsent drafts. Deleting a draft is permanent."
        }
    }

    public var symbol: String {
        switch self {
        case .subscriptions: "newspaper"
        case .neverOpened: "envelope.badge"
        case .oldPromotions: "clock.arrow.circlepath"
        case .promotions: "tag"
        case .social: "person.2"
        case .updates: "info.circle"
        case .forums: "bubble.left.and.bubble.right"
        case .topSenders: "person.crop.rectangle.stack"
        case .largeEmails: "paperclip"
        case .spam: "xmark.bin"
        case .drafts: "doc.text"
        }
    }

    /// Categories listed one email per row instead of one sender per row.
    public var listsMessages: Bool { self == .largeEmails || self == .drafts }

    public static let largeThreshold: Int64 = 5 * 1024 * 1024
    public static let oldPromotionAge: TimeInterval = 182 * 86_400
    public static let neverOpenedMinimum = 3

    /// Does the message belong here (before grouping)? Sent mail and trash never do;
    /// spam only in Spam, drafts only in Drafts.
    public func includes(_ m: EmailMessage, now: Date) -> Bool {
        if m.labelIDs.contains(GmailLabel.trash) { return false }
        switch self {
        case .spam: return m.isSpam
        case .drafts: return m.isDraft
        default: break
        }
        if m.isSpam || m.isDraft || m.isSent { return false }
        switch self {
        case .subscriptions: return m.unsubscribe != nil
        case .neverOpened, .topSenders: return !m.senderEmail.isEmpty
        case .oldPromotions: return m.labelIDs.contains(GmailLabel.promotions) && now.timeIntervalSince(m.date) > Self.oldPromotionAge
        case .promotions: return m.labelIDs.contains(GmailLabel.promotions)
        case .social: return m.labelIDs.contains(GmailLabel.social)
        case .updates: return m.labelIDs.contains(GmailLabel.updates)
        case .forums: return m.labelIDs.contains(GmailLabel.forums)
        case .largeEmails: return m.sizeBytes >= Self.largeThreshold && !m.isStarred
        case .spam, .drafts: return false
        }
    }
}

/// One row of the review list: a sender with all their emails in a category, or a single email.
public struct EmailRow: Sendable, Hashable, Identifiable {
    /// `sender:<email>` or `message:<id>`.
    public let id: String
    public let title: String
    public let subtitle: String
    public let senderEmail: String
    public let messageIDs: [String]
    public let count: Int
    public let unreadCount: Int
    public let inboxCount: Int
    public let starredCount: Int
    public let bytes: Int64
    public let latest: Date
    public let unsubscribe: UnsubscribeOptions?
    public let isMessage: Bool

    public var readFraction: Double { count == 0 ? 0 : Double(count - unreadCount) / Double(count) }
}

public enum EmailAnalysis {
    /// Rows for a category, biggest first (by count for senders, by size for large emails, newest drafts first).
    public static func rows(_ category: EmailCategory, in messages: some Collection<EmailMessage>, now: Date = Date()) -> [EmailRow] {
        let picked = messages.filter { category.includes($0, now: now) }
        if category.listsMessages {
            let rows = picked.map(messageRow)
            return category == .drafts ? rows.sorted { $0.latest > $1.latest } : rows.sorted { $0.bytes > $1.bytes }
        }
        var bySender: [String: [EmailMessage]] = [:]
        for m in picked {
            let key = m.senderEmail.isEmpty ? m.senderName.lowercased() : m.senderEmail
            bySender[key, default: []].append(m)
        }
        var rows = bySender.map { key, list in senderRow(key: key, list) }
        if category == .neverOpened {
            rows.removeAll { $0.count < EmailCategory.neverOpenedMinimum || $0.unreadCount != $0.count }
        }
        rows.sort { ($0.count, $0.bytes, $0.title) > ($1.count, $1.bytes, $1.title) }
        if category == .topSenders { rows = Array(rows.prefix(200)) }
        return rows
    }

    static func senderRow(key: String, _ list: [EmailMessage]) -> EmailRow {
        let sorted = list.sorted { $0.date > $1.date }
        let newest = sorted[0]
        // The newest email names the sender best and carries the current unsubscribe link.
        let name = sorted.first { !$0.senderName.isEmpty && $0.senderName != $0.senderEmail }?.senderName ?? newest.senderName
        return EmailRow(
            id: "sender:\(key)",
            title: name.isEmpty ? (key.isEmpty ? "Unknown sender" : key) : name,
            subtitle: newest.senderEmail,
            senderEmail: newest.senderEmail,
            messageIDs: sorted.map(\.id),
            count: list.count,
            unreadCount: list.count { $0.isUnread },
            inboxCount: list.count { $0.isInInbox },
            starredCount: list.count { $0.isStarred },
            bytes: list.reduce(0) { $0 + $1.sizeBytes },
            latest: newest.date,
            unsubscribe: sorted.lazy.compactMap(\.unsubscribe).first,
            isMessage: false
        )
    }

    static func messageRow(_ m: EmailMessage) -> EmailRow {
        EmailRow(
            id: "message:\(m.id)",
            title: m.subject.isEmpty ? "(no subject)" : m.subject,
            subtitle: m.isDraft ? "Draft" : (m.senderName.isEmpty ? m.senderEmail : m.senderName),
            senderEmail: m.senderEmail,
            messageIDs: [m.id],
            count: 1,
            unreadCount: m.isUnread ? 1 : 0,
            inboxCount: m.isInInbox ? 1 : 0,
            starredCount: m.isStarred ? 1 : 0,
            bytes: m.sizeBytes,
            latest: m.date,
            unsubscribe: m.unsubscribe,
            isMessage: true
        )
    }

    /// Headline numbers for the screen header.
    public struct Summary: Sendable, Equatable {
        public let messages: Int
        public let bytes: Int64
        public let subscriptionSenders: Int
        public let unreadShare: Double
    }

    public static func summary(_ messages: some Collection<EmailMessage>, now: Date = Date()) -> Summary {
        let live = messages.filter { !$0.labelIDs.contains(GmailLabel.trash) }
        let subs = Set(live.filter { EmailCategory.subscriptions.includes($0, now: now) }.map(\.senderEmail))
        let received = live.filter { !$0.isSent && !$0.isDraft }
        let unread = received.count { $0.isUnread }
        return Summary(messages: live.count, bytes: live.reduce(0) { $0 + $1.sizeBytes }, subscriptionSenders: subs.count,
                       unreadShare: received.isEmpty ? 0 : Double(unread) / Double(received.count))
    }
}
